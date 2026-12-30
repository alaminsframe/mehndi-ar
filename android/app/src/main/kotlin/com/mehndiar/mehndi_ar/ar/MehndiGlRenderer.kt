package com.mehndiar.mehndi_ar.ar

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.SurfaceTexture
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.opengl.GLUtils
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Zero-copy OpenGL ES 2.0 Renderer writing directly into a Flutter Impeller
 * SurfaceProducer Surface using dedicated GPU VBOs (GL_ARRAY_BUFFER) so
 * interleaved vertex attribute offsets work identically on every Android GPU.
 *
 * Pass 1: Renders CameraX external OES texture directly on GPU (zero CPU copy).
 * Pass 2: Renders the deformable 3D Hand Mesh with a live Skin-Blending Shader.
 * Pass 3 (optional): Draws antique-gold 3D hand wireframe guide when toggled on.
 */
class MehndiGlRenderer(
    initialOutputSurface: Surface,
    private val outputWidth: Int,
    private val outputHeight: Int,
) {
    private val glThread = HandlerThread("MehndiGlRenderThread").apply { start() }
    private val glHandler = Handler(glThread.looper)
    private val released = AtomicBoolean(false)

    private var currentOutputSurface: Surface = initialOutputSurface
    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglConfig: EGLConfig? = null
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE

    private var cameraProgram = 0
    private var mehndiProgram = 0
    private var wireProgram = 0
    private var cameraOesTexId = 0
    private var palmDesignTexId = 0
    private var backDesignTexId = 0
    private var quadVboId = 0
    private var meshVboId = 0

    // Cached attribute & uniform locations
    private var camPosLoc = -1
    private var camUvLoc = -1
    private var camTexLoc = -1
    private var camMatLoc = -1

    private var mehndiPosLoc = -1
    private var mehndiUvLoc = -1
    private var mehndiFalloffLoc = -1
    private var mehndiCamTexLoc = -1
    private var mehndiDesignTexLoc = -1
    private var mehndiMatLoc = -1
    private var mehndiStainLoc = -1
    private var mehndiOpacityLoc = -1
    private var mehndiBlendLoc = -1
    private var mehndiLightInkLoc = -1

    private var wirePosLoc = -1
    private var wireColorLoc = -1

    @Volatile
    private var cameraSurfaceTexture: SurfaceTexture? = null
    private val cameraTexMatrix = FloatArray(16).apply {
        android.opengl.Matrix.setIdentityM(this, 0)
    }

    @Volatile private var cachedPalmBytes: ByteArray? = null
    @Volatile private var cachedBackBytes: ByteArray? = null

    private val quadVertices = floatArrayOf(
        -1f, -1f, 0f, 0f,
         1f, -1f, 1f, 0f,
        -1f,  1f, 0f, 1f,
         1f,  1f, 1f, 1f,
    )

    private var meshFloatBuffer: FloatBuffer = ByteBuffer.allocateDirect(400 * 5 * 4)
        .order(ByteOrder.nativeOrder())
        .asFloatBuffer()

    // Live state updated safely across threads
    private val latestMesh = AtomicReference<HandMeshPacket?>(null)
    private val palmAnchor = AtomicReference(AnchorParams(designId = "royal_mandala"))
    private val backAnchor = AtomicReference(AnchorParams(designId = "floral_backhand"))
    @Volatile private var autoDetectSide = true
    @Volatile private var forcedSide = "palm"
    @Volatile private var presenceAlpha = 0f
    @Volatile private var targetPresenceAlpha = 0f
    @Volatile private var hasFrame = false
    @Volatile private var showMeshWireframe = false

    fun initialize(): SurfaceTexture {
        val latch = CountDownLatch(1)
        var createdSt: SurfaceTexture? = null
        var initError: Throwable? = null

        glHandler.post {
            try {
                initEgl()
                initGlResources()
                val st = SurfaceTexture(cameraOesTexId).apply {
                    setDefaultBufferSize(outputWidth, outputHeight)
                    setOnFrameAvailableListener(
                        {
                            if (!released.get()) {
                                drawFrame(consumeCamera = true)
                            }
                        },
                        glHandler,
                    )
                }
                cameraSurfaceTexture = st
                createdSt = st
            } catch (t: Throwable) {
                Log.e(TAG, "OpenGL initialization failed", t)
                initError = t
            } finally {
                latch.countDown()
            }
        }

        if (!latch.await(5, TimeUnit.SECONDS)) {
            throw IllegalStateException("Timed out initializing OpenGL renderer")
        }
        initError?.let { throw IllegalStateException("OpenGL init failed: ${it.message}", it) }
        return createdSt ?: throw IllegalStateException("Failed to create camera SurfaceTexture")
    }

    fun getCameraSurfaceTexture(): SurfaceTexture {
        return cameraSurfaceTexture
            ?: throw IllegalStateException("Camera SurfaceTexture not initialized")
    }

    fun updateCameraBufferSize(width: Int, height: Int) {
        if (released.get() || width <= 0 || height <= 0) return
        glHandler.post {
            try {
                cameraSurfaceTexture?.setDefaultBufferSize(width, height)
            } catch (t: Throwable) {
                Log.w(TAG, "Could not update camera buffer size: ${t.message}")
            }
        }
    }

    fun setShowMeshWireframe(enabled: Boolean) {
        showMeshWireframe = enabled
    }

    fun onOutputSurfaceDestroyed() {
        if (released.get()) return
        val latch = CountDownLatch(1)
        glHandler.post {
            try {
                if (eglDisplay != EGL14.EGL_NO_DISPLAY && eglSurface != EGL14.EGL_NO_SURFACE) {
                    EGL14.eglMakeCurrent(
                        eglDisplay,
                        EGL14.EGL_NO_SURFACE,
                        EGL14.EGL_NO_SURFACE,
                        EGL14.EGL_NO_CONTEXT,
                    )
                    EGL14.eglDestroySurface(eglDisplay, eglSurface)
                    eglSurface = EGL14.EGL_NO_SURFACE
                }
            } finally {
                latch.countDown()
            }
        }
        latch.await(1, TimeUnit.SECONDS)
    }

    fun onOutputSurfaceRecreated(newSurface: Surface) {
        if (released.get()) return
        glHandler.post {
            try {
                currentOutputSurface = newSurface
                val cfg = eglConfig ?: return@post
                if (eglDisplay == EGL14.EGL_NO_DISPLAY || eglContext == EGL14.EGL_NO_CONTEXT) return@post
                if (eglSurface != EGL14.EGL_NO_SURFACE) {
                    EGL14.eglDestroySurface(eglDisplay, eglSurface)
                }
                val surfaceAttribs = intArrayOf(EGL14.EGL_NONE)
                eglSurface = EGL14.eglCreateWindowSurface(eglDisplay, cfg, newSurface, surfaceAttribs, 0)
                if (eglSurface != EGL14.EGL_NO_SURFACE) {
                    EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)
                    GLES20.glViewport(0, 0, outputWidth, outputHeight)
                    cachedPalmBytes?.let { uploadTextureOnGlThread("palm", it) }
                    cachedBackBytes?.let { uploadTextureOnGlThread("back", it) }
                }
            } catch (t: Throwable) {
                Log.e(TAG, "Failed recreating EGL window surface", t)
            }
        }
    }

    fun updateHandMesh(packet: HandMeshPacket?, handPresent: Boolean) {
        if (packet != null) {
            latestMesh.set(packet)
        }
        targetPresenceAlpha = if (handPresent) 1f else 0f
    }

    fun updateAnchorSession(
        palm: AnchorParams,
        back: AnchorParams,
        activeEditSide: String,
        autoDetect: Boolean,
    ) {
        palmAnchor.set(palm)
        backAnchor.set(back)
        forcedSide = activeEditSide
        autoDetectSide = autoDetect
    }

    fun uploadDesignTexture(side: String, pngBytes: ByteArray) {
        if (side == "back") {
            cachedBackBytes = pngBytes
        } else {
            cachedPalmBytes = pngBytes
        }
        if (released.get()) return
        glHandler.post {
            uploadTextureOnGlThread(side, pngBytes)
        }
    }

    private fun uploadTextureOnGlThread(side: String, pngBytes: ByteArray) {
        if (eglSurface == EGL14.EGL_NO_SURFACE || eglContext == EGL14.EGL_NO_CONTEXT) return
        ensureEglCurrent()
        // Standard premultiplied ARGB_8888 works reliably across 100% of Android GLUtils drivers
        val bitmap = BitmapFactory.decodeByteArray(pngBytes, 0, pngBytes.size) ?: return
        val texId = if (side == "back") backDesignTexId else palmDesignTexId
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texId)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, bitmap, 0)
        bitmap.recycle()
    }

    private fun ensureEglCurrent() {
        if (eglDisplay != EGL14.EGL_NO_DISPLAY &&
            eglSurface != EGL14.EGL_NO_SURFACE &&
            eglContext != EGL14.EGL_NO_CONTEXT
        ) {
            if (EGL14.eglGetCurrentContext() != eglContext ||
                EGL14.eglGetCurrentSurface(EGL14.EGL_DRAW) != eglSurface
            ) {
                EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)
            }
        }
    }

    fun captureSnapshotPng(): ByteArray? {
        if (released.get() || !hasFrame) return null
        val latch = CountDownLatch(1)
        var result: ByteArray? = null
        glHandler.post {
            try {
                if (eglSurface == EGL14.EGL_NO_SURFACE) return@post
                drawFrame(consumeCamera = false)
                val buf = ByteBuffer.allocateDirect(outputWidth * outputHeight * 4)
                    .order(ByteOrder.nativeOrder())
                GLES20.glReadPixels(
                    0, 0, outputWidth, outputHeight,
                    GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, buf,
                )
                buf.rewind()
                val raw = Bitmap.createBitmap(outputWidth, outputHeight, Bitmap.Config.ARGB_8888)
                raw.copyPixelsFromBuffer(buf)
                val matrix = android.graphics.Matrix().apply { preScale(1f, -1f) }
                val upright = Bitmap.createBitmap(raw, 0, 0, outputWidth, outputHeight, matrix, false)
                raw.recycle()
                val out = ByteArrayOutputStream()
                upright.compress(Bitmap.CompressFormat.PNG, 95, out)
                upright.recycle()
                result = out.toByteArray()
            } catch (t: Throwable) {
                Log.w(TAG, "Snapshot capture failed: ${t.message}")
                result = null
            } finally {
                latch.countDown()
            }
        }
        latch.await(2, TimeUnit.SECONDS)
        return result
    }

    fun release() {
        if (!released.compareAndSet(false, true)) return
        val latch = CountDownLatch(1)
        glHandler.post {
            try {
                cameraSurfaceTexture?.setOnFrameAvailableListener(null)
                cameraSurfaceTexture?.release()
                cameraSurfaceTexture = null
                if (cameraProgram != 0) GLES20.glDeleteProgram(cameraProgram)
                if (mehndiProgram != 0) GLES20.glDeleteProgram(mehndiProgram)
                if (wireProgram != 0) GLES20.glDeleteProgram(wireProgram)
                val bufs = intArrayOf(quadVboId, meshVboId)
                GLES20.glDeleteBuffers(bufs.size, bufs, 0)
                val textures = intArrayOf(cameraOesTexId, palmDesignTexId, backDesignTexId)
                GLES20.glDeleteTextures(textures.size, textures, 0)
                if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
                    EGL14.eglMakeCurrent(
                        eglDisplay,
                        EGL14.EGL_NO_SURFACE,
                        EGL14.EGL_NO_SURFACE,
                        EGL14.EGL_NO_CONTEXT,
                    )
                    if (eglSurface != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(eglDisplay, eglSurface)
                    if (eglContext != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(eglDisplay, eglContext)
                    EGL14.eglTerminate(eglDisplay)
                }
            } finally {
                latch.countDown()
            }
        }
        latch.await(2, TimeUnit.SECONDS)
        glThread.quitSafely()
    }

    private fun initEgl() {
        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (eglDisplay == EGL14.EGL_NO_DISPLAY) throw IllegalStateException("EGL_NO_DISPLAY")
        val version = IntArray(2)
        if (!EGL14.eglInitialize(eglDisplay, version, 0, version, 1)) {
            throw IllegalStateException("eglInitialize failed: 0x${Integer.toHexString(EGL14.eglGetError())}")
        }

        val attribList = intArrayOf(
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val numConfigs = IntArray(1)
        if (!EGL14.eglChooseConfig(eglDisplay, attribList, 0, configs, 0, 1, numConfigs, 0) || numConfigs[0] <= 0) {
            throw IllegalStateException("No matching EGL ES2 config")
        }
        val config = configs[0] ?: throw IllegalStateException("Null EGLConfig")
        eglConfig = config

        val ctxAttribs = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
        eglContext = EGL14.eglCreateContext(eglDisplay, config, EGL14.EGL_NO_CONTEXT, ctxAttribs, 0)
        if (eglContext == EGL14.EGL_NO_CONTEXT) {
            throw IllegalStateException("eglCreateContext failed: 0x${Integer.toHexString(EGL14.eglGetError())}")
        }

        val surfaceAttribs = intArrayOf(EGL14.EGL_NONE)
        eglSurface = EGL14.eglCreateWindowSurface(eglDisplay, config, currentOutputSurface, surfaceAttribs, 0)
        if (eglSurface == EGL14.EGL_NO_SURFACE) {
            throw IllegalStateException("eglCreateWindowSurface failed: 0x${Integer.toHexString(EGL14.eglGetError())}")
        }
        if (!EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)) {
            throw IllegalStateException("eglMakeCurrent failed: 0x${Integer.toHexString(EGL14.eglGetError())}")
        }
        GLES20.glViewport(0, 0, outputWidth, outputHeight)
    }

    private fun initGlResources() {
        cameraProgram = buildProgram(CAMERA_VERTEX_SHADER, CAMERA_FRAGMENT_SHADER)
        camPosLoc = GLES20.glGetAttribLocation(cameraProgram, "aPos")
        camUvLoc = GLES20.glGetAttribLocation(cameraProgram, "aUv")
        camTexLoc = GLES20.glGetUniformLocation(cameraProgram, "uCameraTex")
        camMatLoc = GLES20.glGetUniformLocation(cameraProgram, "uTexMatrix")

        mehndiProgram = buildProgram(MEHNDI_VERTEX_SHADER, MEHNDI_FRAGMENT_SHADER)
        mehndiPosLoc = GLES20.glGetAttribLocation(mehndiProgram, "aPos")
        mehndiUvLoc = GLES20.glGetAttribLocation(mehndiProgram, "aMehndiUv")
        mehndiFalloffLoc = GLES20.glGetAttribLocation(mehndiProgram, "aEdgeFalloff")
        mehndiCamTexLoc = GLES20.glGetUniformLocation(mehndiProgram, "uCameraTex")
        mehndiDesignTexLoc = GLES20.glGetUniformLocation(mehndiProgram, "uMehndiTex")
        mehndiMatLoc = GLES20.glGetUniformLocation(mehndiProgram, "uTexMatrix")
        mehndiStainLoc = GLES20.glGetUniformLocation(mehndiProgram, "uStainColor")
        mehndiOpacityLoc = GLES20.glGetUniformLocation(mehndiProgram, "uOpacity")
        mehndiBlendLoc = GLES20.glGetUniformLocation(mehndiProgram, "uBlendStrength")
        mehndiLightInkLoc = GLES20.glGetUniformLocation(mehndiProgram, "uIsLightInk")

        wireProgram = buildProgram(WIRE_VERTEX_SHADER, WIRE_FRAGMENT_SHADER)
        wirePosLoc = GLES20.glGetAttribLocation(wireProgram, "aPos")
        wireColorLoc = GLES20.glGetUniformLocation(wireProgram, "uColor")

        // Create GPU VBOs (immune to JNI FloatBuffer offset aliasing bugs)
        val bufs = IntArray(2)
        GLES20.glGenBuffers(2, bufs, 0)
        quadVboId = bufs[0]
        meshVboId = bufs[1]

        val quadBuf = ByteBuffer.allocateDirect(quadVertices.size * 4)
            .order(ByteOrder.nativeOrder())
            .asFloatBuffer()
            .apply {
                put(quadVertices)
                position(0)
            }
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, quadVboId)
        GLES20.glBufferData(
            GLES20.GL_ARRAY_BUFFER,
            quadVertices.size * 4,
            quadBuf,
            GLES20.GL_STATIC_DRAW,
        )
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)

        val texIds = IntArray(3)
        GLES20.glGenTextures(3, texIds, 0)
        cameraOesTexId = texIds[0]
        palmDesignTexId = texIds[1]
        backDesignTexId = texIds[2]

        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, cameraOesTexId)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)

        val empty = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888)
        for (id in intArrayOf(palmDesignTexId, backDesignTexId)) {
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, id)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
            GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
            GLUtils.texImage2D(GLES20.GL_TEXTURE_2D, 0, empty, 0)
        }
        empty.recycle()
    }

    private fun drawFrame(consumeCamera: Boolean = true) {
        if (eglSurface == EGL14.EGL_NO_SURFACE) return
        ensureEglCurrent()
        val st = cameraSurfaceTexture ?: return
        if (consumeCamera) {
            try {
                st.updateTexImage()
                st.getTransformMatrix(cameraTexMatrix)
                hasFrame = true
            } catch (t: Throwable) {
                Log.w(TAG, "updateTexImage skipped: ${t.message}")
                return
            }
        }

        val fadeRate = if (targetPresenceAlpha > presenceAlpha) 0.50f else 0.22f
        presenceAlpha += (targetPresenceAlpha - presenceAlpha) * fadeRate

        GLES20.glViewport(0, 0, outputWidth, outputHeight)
        GLES20.glClearColor(0f, 0f, 0f, 1f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        GLES20.glDisable(GLES20.GL_CULL_FACE)
        GLES20.glDisable(GLES20.GL_DEPTH_TEST)
        GLES20.glDisable(GLES20.GL_BLEND)

        // PASS 1: Fullscreen Camera Feed via static GPU VBO
        GLES20.glUseProgram(cameraProgram)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, cameraOesTexId)
        GLES20.glUniform1i(camTexLoc, 0)
        GLES20.glUniformMatrix4fv(camMatLoc, 1, false, cameraTexMatrix, 0)

        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, quadVboId)
        GLES20.glEnableVertexAttribArray(camPosLoc)
        GLES20.glVertexAttribPointer(camPosLoc, 2, GLES20.GL_FLOAT, false, 16, 0)
        GLES20.glEnableVertexAttribArray(camUvLoc)
        GLES20.glVertexAttribPointer(camUvLoc, 2, GLES20.GL_FLOAT, false, 16, 8)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GLES20.glDisableVertexAttribArray(camPosLoc)
        GLES20.glDisableVertexAttribArray(camUvLoc)

        // PASS 2: 3D Conformal Mehndi Mesh via dynamic GPU VBO
        val mesh = latestMesh.get()
        if (mesh != null && mesh.vertexCount > 0 && presenceAlpha > 0.01f) {
            val activeSide = if (autoDetectSide) mesh.side else forcedSide
            val anchor = if (activeSide == "back") backAnchor.get() else palmAnchor.get()
            val designTexId = if (activeSide == "back") backDesignTexId else palmDesignTexId

            if (meshFloatBuffer.capacity() < mesh.vertexData.size) {
                meshFloatBuffer = ByteBuffer.allocateDirect(mesh.vertexData.size * 4)
                    .order(ByteOrder.nativeOrder())
                    .asFloatBuffer()
            }
            meshFloatBuffer.clear()
            meshFloatBuffer.put(mesh.vertexData)
            meshFloatBuffer.position(0)

            val byteSize = mesh.vertexData.size * 4
            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, meshVboId)
            GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, byteSize, meshFloatBuffer, GLES20.GL_STREAM_DRAW)

            val stride = 5 * 4

            if (anchor.designId.isNotEmpty()) {
                GLES20.glEnable(GLES20.GL_BLEND)
                GLES20.glBlendFunc(GLES20.GL_SRC_ALPHA, GLES20.GL_ONE_MINUS_SRC_ALPHA)

                GLES20.glUseProgram(mehndiProgram)

                GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
                GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, cameraOesTexId)
                GLES20.glUniform1i(mehndiCamTexLoc, 0)

                GLES20.glActiveTexture(GLES20.GL_TEXTURE1)
                GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, designTexId)
                GLES20.glUniform1i(mehndiDesignTexLoc, 1)

                GLES20.glUniformMatrix4fv(mehndiMatLoc, 1, false, cameraTexMatrix, 0)
                GLES20.glUniform3f(mehndiStainLoc, anchor.stainR, anchor.stainG, anchor.stainB)
                GLES20.glUniform1f(mehndiOpacityLoc, anchor.opacity * presenceAlpha)
                GLES20.glUniform1f(mehndiBlendLoc, anchor.skinBlendStrength)
                GLES20.glUniform1f(mehndiLightInkLoc, if (anchor.isLightInk) 1f else 0f)

                GLES20.glEnableVertexAttribArray(mehndiPosLoc)
                GLES20.glVertexAttribPointer(mehndiPosLoc, 2, GLES20.GL_FLOAT, false, stride, 0)

                GLES20.glEnableVertexAttribArray(mehndiUvLoc)
                GLES20.glVertexAttribPointer(mehndiUvLoc, 2, GLES20.GL_FLOAT, false, stride, 8)

                GLES20.glEnableVertexAttribArray(mehndiFalloffLoc)
                GLES20.glVertexAttribPointer(mehndiFalloffLoc, 1, GLES20.GL_FLOAT, false, stride, 16)

                GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, mesh.vertexCount)

                GLES20.glDisableVertexAttribArray(mehndiPosLoc)
                GLES20.glDisableVertexAttribArray(mehndiUvLoc)
                GLES20.glDisableVertexAttribArray(mehndiFalloffLoc)
            }

            // PASS 3 (Optional): Subtle Gold 3D Hand Mesh Wireframe visualizer
            if (showMeshWireframe) {
                GLES20.glEnable(GLES20.GL_BLEND)
                GLES20.glBlendFunc(GLES20.GL_SRC_ALPHA, GLES20.GL_ONE_MINUS_SRC_ALPHA)
                GLES20.glUseProgram(wireProgram)
                GLES20.glUniform4f(wireColorLoc, 0.90f, 0.72f, 0.38f, 0.65f * presenceAlpha)
                GLES20.glLineWidth(2.5f)
                GLES20.glEnableVertexAttribArray(wirePosLoc)
                GLES20.glVertexAttribPointer(wirePosLoc, 2, GLES20.GL_FLOAT, false, stride, 0)
                GLES20.glDrawArrays(GLES20.GL_LINES, 0, mesh.vertexCount)
                GLES20.glDisableVertexAttribArray(wirePosLoc)
            }
        }

        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        EGL14.eglSwapBuffers(eglDisplay, eglSurface)
    }

    private fun buildProgram(vs: String, fs: String): Int {
        val vShader = compileShader(GLES20.GL_VERTEX_SHADER, vs)
        val fShader = compileShader(GLES20.GL_FRAGMENT_SHADER, fs)
        val prog = GLES20.glCreateProgram()
        GLES20.glAttachShader(prog, vShader)
        GLES20.glAttachShader(prog, fShader)
        GLES20.glLinkProgram(prog)
        val linkStatus = IntArray(1)
        GLES20.glGetProgramiv(prog, GLES20.GL_LINK_STATUS, linkStatus, 0)
        GLES20.glDeleteShader(vShader)
        GLES20.glDeleteShader(fShader)
        if (linkStatus[0] == 0) {
            val log = GLES20.glGetProgramInfoLog(prog)
            GLES20.glDeleteProgram(prog)
            throw IllegalStateException("GL program link failed: $log")
        }
        return prog
    }

    private fun compileShader(type: Int, src: String): Int {
        val shader = GLES20.glCreateShader(type)
        GLES20.glShaderSource(shader, src)
        GLES20.glCompileShader(shader)
        val status = IntArray(1)
        GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, status, 0)
        if (status[0] == 0) {
            val log = GLES20.glGetShaderInfoLog(shader)
            GLES20.glDeleteShader(shader)
            throw IllegalStateException("GL shader compile failed: $log")
        }
        return shader
    }

    companion object {
        private const val TAG = "MehndiGlRenderer"

        private const val CAMERA_VERTEX_SHADER = """
attribute vec2 aPos;
attribute vec2 aUv;
uniform mat4 uTexMatrix;
varying vec2 vCamUv;
void main() {
    gl_Position = vec4(aPos, 0.0, 1.0);
    vCamUv = (uTexMatrix * vec4(aUv, 0.0, 1.0)).xy;
}
"""

        private const val CAMERA_FRAGMENT_SHADER = """
#extension GL_OES_EGL_image_external : require
precision mediump float;
varying vec2 vCamUv;
uniform samplerExternalOES uCameraTex;
void main() {
    gl_FragColor = texture2D(uCameraTex, vCamUv);
}
"""

        private const val MEHNDI_VERTEX_SHADER = """
attribute vec2 aPos;
attribute vec2 aMehndiUv;
attribute float aEdgeFalloff;
uniform mat4 uTexMatrix;
varying vec2 vMehndiUv;
varying vec2 vCamUv;
varying float vEdgeFalloff;
void main() {
    gl_Position = vec4(aPos, 0.0, 1.0);
    vMehndiUv = aMehndiUv;
    vEdgeFalloff = aEdgeFalloff;
    vec2 screenUv = aPos * 0.5 + 0.5;
    vCamUv = (uTexMatrix * vec4(screenUv, 0.0, 1.0)).xy;
}
"""

        private const val MEHNDI_FRAGMENT_SHADER = """
#extension GL_OES_EGL_image_external : require
precision mediump float;
varying vec2 vMehndiUv;
varying vec2 vCamUv;
varying float vEdgeFalloff;
uniform samplerExternalOES uCameraTex;
uniform sampler2D uMehndiTex;
uniform vec3 uStainColor;
uniform float uOpacity;
uniform float uBlendStrength;
uniform float uIsLightInk;

void main() {
    if (vMehndiUv.x < 0.0 || vMehndiUv.x > 1.0 || vMehndiUv.y < 0.0 || vMehndiUv.y > 1.0) {
        discard;
    }
    vec4 tex = texture2D(uMehndiTex, vMehndiUv);
    float mask = tex.a * smoothstep(0.05, 0.45, vEdgeFalloff) * uOpacity;
    if (mask < 0.01) {
        discard;
    }

    vec3 skin = texture2D(uCameraTex, vCamUv).rgb;
    float skinLuma = dot(skin, vec3(0.299, 0.587, 0.114));

    vec3 resultColor;
    if (uIsLightInk > 0.5) {
        float lighting = clamp(skinLuma * 1.15 + 0.25, 0.55, 1.05);
        resultColor = mix(skin, uStainColor * lighting, clamp(uBlendStrength + 0.1, 0.0, 1.0));
    } else {
        vec3 multiplied = skin * mix(vec3(1.0), uStainColor * 1.45, uBlendStrength);
        vec3 deepInk = mix(uStainColor * (0.45 + 0.75 * skinLuma), multiplied, 0.55);
        resultColor = deepInk;
    }

    gl_FragColor = vec4(resultColor, mask);
}
"""

        private const val WIRE_VERTEX_SHADER = """
attribute vec2 aPos;
void main() {
    gl_Position = vec4(aPos, 0.0, 1.0);
}
"""

        private const val WIRE_FRAGMENT_SHADER = """
precision mediump float;
uniform vec4 uColor;
void main() {
    gl_FragColor = uColor;
}
"""
    }
}
