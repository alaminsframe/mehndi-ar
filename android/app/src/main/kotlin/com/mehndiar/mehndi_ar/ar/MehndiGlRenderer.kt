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
import android.opengl.GLES30
import android.opengl.GLUtils
import android.os.Handler
import android.os.HandlerThread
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
 * Zero-copy OpenGL ES 3.0 Renderer writing directly into a Flutter Texture Surface.
 *
 * Pass 1: Renders CameraX external OES texture directly on GPU (zero CPU frame copy).
 * Pass 2: Renders the deformable 3D Hand Mesh with a custom GLSL Skin-Blending Shader
 *         that samples BOTH live camera skin pixels and the Mehndi alpha texture to
 *         produce realistic, crease-preserving Henna staining.
 */
class MehndiGlRenderer(
    private val outputSurface: Surface,
    private val outputWidth: Int,
    private val outputHeight: Int,
) {
    private val glThread = HandlerThread("MehndiGlRenderThread").apply { start() }
    private val glHandler = Handler(glThread.looper)
    private val released = AtomicBoolean(false)

    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE

    private var cameraProgram = 0
    private var mehndiProgram = 0
    private var cameraOesTexId = 0
    private var palmDesignTexId = 0
    private var backDesignTexId = 0

    @Volatile
    private var cameraSurfaceTexture: SurfaceTexture? = null
    private val cameraTexMatrix = FloatArray(16)

    // Pre-allocated fullscreen quad: ndcX, ndcY, texU, texV
    private val quadBuffer: FloatBuffer = ByteBuffer.allocateDirect(4 * 4 * 4)
        .order(ByteOrder.nativeOrder())
        .asFloatBuffer()
        .apply {
            put(
                floatArrayOf(
                    -1f, -1f, 0f, 0f,
                     1f, -1f, 1f, 0f,
                    -1f,  1f, 0f, 1f,
                     1f,  1f, 1f, 1f,
                )
            )
            position(0)
        }

    private var meshBuffer: FloatBuffer = ByteBuffer.allocateDirect(400 * 5 * 4)
        .order(ByteOrder.nativeOrder())
        .asFloatBuffer()

    // Live state updated safely across threads
    private val latestMesh = AtomicReference<HandMeshPacket?>(null)
    private val palmAnchor = AtomicReference(AnchorParams())
    private val backAnchor = AtomicReference(AnchorParams())
    @Volatile
    private var autoDetectSide = true
    @Volatile
    private var forcedSide = "palm"
    @Volatile
    private var presenceAlpha = 0f
    @Volatile
    private var targetPresenceAlpha = 0f
    @Volatile
    private var isFrontCamera = false

    fun initialize(): SurfaceTexture {
        val latch = CountDownLatch(1)
        var createdSt: SurfaceTexture? = null
        glHandler.post {
            initEgl()
            initGlProgramsAndTextures()
            val st = SurfaceTexture(cameraOesTexId).apply {
                setDefaultBufferSize(outputWidth, outputHeight)
                setOnFrameAvailableListener {
                    if (!released.get()) {
                        glHandler.post { drawFrame() }
                    }
                }
            }
            cameraSurfaceTexture = st
            createdSt = st
            latch.countDown()
        }
        latch.await(3, TimeUnit.SECONDS)
        return createdSt ?: throw IllegalStateException("Failed to initialize OpenGL SurfaceTexture")
    }

    fun getCameraSurfaceTexture(): SurfaceTexture {
        return cameraSurfaceTexture
            ?: throw IllegalStateException("SurfaceTexture not initialized")
    }

    fun setFrontCamera(front: Boolean) {
        isFrontCamera = front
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
        if (released.get()) return
        glHandler.post {
            val bitmap = BitmapFactory.decodeByteArray(pngBytes, 0, pngBytes.size) ?: return@post
            val texId = if (side == "back") backDesignTexId else palmDesignTexId
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texId)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR_MIPMAP_LINEAR)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
            GLUtils.texImage2D(GLES30.GL_TEXTURE_2D, 0, bitmap, 0)
            GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)
            bitmap.recycle()
        }
    }

    fun captureSnapshotPng(): ByteArray? {
        if (released.get()) return null
        val latch = CountDownLatch(1)
        var result: ByteArray? = null
        glHandler.post {
            try {
                drawFrame(consumeCamera = false)
                val buf = ByteBuffer.allocateDirect(outputWidth * outputHeight * 4)
                    .order(ByteOrder.nativeOrder())
                GLES30.glReadPixels(
                    0, 0, outputWidth, outputHeight,
                    GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, buf,
                )
                buf.rewind()
                val raw = Bitmap.createBitmap(outputWidth, outputHeight, Bitmap.Config.ARGB_8888)
                raw.copyPixelsFromBuffer(buf)
                // Flip vertically because OpenGL origin is bottom-left
                val matrix = android.graphics.Matrix().apply { preScale(1f, -1f) }
                val upright = Bitmap.createBitmap(raw, 0, 0, outputWidth, outputHeight, matrix, false)
                raw.recycle()
                val out = ByteArrayOutputStream()
                upright.compress(Bitmap.CompressFormat.PNG, 95, out)
                upright.recycle()
                result = out.toByteArray()
            } catch (_: Throwable) {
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
                if (cameraProgram != 0) GLES30.glDeleteProgram(cameraProgram)
                if (mehndiProgram != 0) GLES30.glDeleteProgram(mehndiProgram)
                val textures = intArrayOf(cameraOesTexId, palmDesignTexId, backDesignTexId)
                GLES30.glDeleteTextures(textures.size, textures, 0)
                if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
                    EGL14.eglMakeCurrent(eglDisplay, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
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
        val version = IntArray(2)
        EGL14.eglInitialize(eglDisplay, version, 0, version, 1)

        val attribList = intArrayOf(
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, 0x00000040, // EGL_OPENGL_ES3_BIT_KHR
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val numConfigs = IntArray(1)
        EGL14.eglChooseConfig(eglDisplay, attribList, 0, configs, 0, 1, numConfigs, 0)
        val config = configs[0] ?: throw IllegalStateException("No matching EGLConfig")

        val ctxAttribs = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE)
        eglContext = EGL14.eglCreateContext(eglDisplay, config, EGL14.EGL_NO_CONTEXT, ctxAttribs, 0)
        val surfaceAttribs = intArrayOf(EGL14.EGL_NONE)
        eglSurface = EGL14.eglCreateWindowSurface(eglDisplay, config, outputSurface, surfaceAttribs, 0)
        EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)
        GLES30.glViewport(0, 0, outputWidth, outputHeight)
    }

    private fun initGlProgramsAndTextures() {
        cameraProgram = buildProgram(CAMERA_VERTEX_SHADER, CAMERA_FRAGMENT_SHADER)
        mehndiProgram = buildProgram(MEHNDI_VERTEX_SHADER, MEHNDI_FRAGMENT_SHADER)

        val texIds = IntArray(3)
        GLES30.glGenTextures(3, texIds, 0)
        cameraOesTexId = texIds[0]
        palmDesignTexId = texIds[1]
        backDesignTexId = texIds[2]

        GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, cameraOesTexId)
        GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)

        // Initialize empty 1x1 transparent textures until Flutter uploads designs
        val empty = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888)
        for (id in intArrayOf(palmDesignTexId, backDesignTexId)) {
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
            GLUtils.texImage2D(GLES30.GL_TEXTURE_2D, 0, empty, 0)
        }
        empty.recycle()
    }

    private fun drawFrame(consumeCamera: Boolean = true) {
        val st = cameraSurfaceTexture ?: return
        if (consumeCamera) {
            st.updateTexImage()
            st.getTransformMatrix(cameraTexMatrix)
        }

        // Smooth fade-in / fade-out when hand appears or exits the frame
        val fadeRate = if (targetPresenceAlpha > presenceAlpha) 0.35f else 0.18f
        presenceAlpha += (targetPresenceAlpha - presenceAlpha) * fadeRate

        GLES30.glViewport(0, 0, outputWidth, outputHeight)
        GLES30.glClearColor(0f, 0f, 0f, 1f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
        GLES30.glDisable(GLES30.GL_BLEND)

        // PASS 1: Fullscreen Camera Feed
        GLES30.glUseProgram(cameraProgram)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, cameraOesTexId)
        GLES30.glUniform1i(GLES30.glGetUniformLocation(cameraProgram, "uCameraTex"), 0)
        GLES30.glUniformMatrix4fv(
            GLES30.glGetUniformLocation(cameraProgram, "uTexMatrix"),
            1, false, cameraTexMatrix, 0,
        )
        GLES30.glUniform1f(
            GLES30.glGetUniformLocation(cameraProgram, "uMirrorX"),
            if (isFrontCamera) 1f else 0f,
        )

        quadBuffer.position(0)
        GLES30.glEnableVertexAttribArray(0)
        GLES30.glVertexAttribPointer(0, 2, GLES30.GL_FLOAT, false, 16, quadBuffer)
        quadBuffer.position(2)
        GLES30.glEnableVertexAttribArray(1)
        GLES30.glVertexAttribPointer(1, 2, GLES30.GL_FLOAT, false, 16, quadBuffer)
        GLES30.glDrawArrays(GLES30.GL_TRIANGLE_STRIP, 0, 4)

        // PASS 2: 3D Conformal Mehndi Mesh with Live Skin-Blending Shader
        val mesh = latestMesh.get()
        if (mesh != null && mesh.vertexCount > 0 && presenceAlpha > 0.01f) {
            val activeSide = if (autoDetectSide) mesh.side else forcedSide
            val anchor = if (activeSide == "back") backAnchor.get() else palmAnchor.get()
            val designTexId = if (activeSide == "back") backDesignTexId else palmDesignTexId

            if (anchor.designId.isNotEmpty()) {
                if (meshBuffer.capacity() < mesh.vertexData.size) {
                    meshBuffer = ByteBuffer.allocateDirect(mesh.vertexData.size * 4)
                        .order(ByteOrder.nativeOrder())
                        .asFloatBuffer()
                }
                meshBuffer.clear()
                meshBuffer.put(mesh.vertexData)
                meshBuffer.position(0)

                GLES30.glEnable(GLES30.GL_BLEND)
                GLES30.glBlendFunc(GLES30.GL_SRC_ALPHA, GLES30.GL_ONE_MINUS_SRC_ALPHA)

                GLES30.glUseProgram(mehndiProgram)

                GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
                GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, cameraOesTexId)
                GLES30.glUniform1i(GLES30.glGetUniformLocation(mehndiProgram, "uCameraTex"), 0)

                GLES30.glActiveTexture(GLES30.GL_TEXTURE1)
                GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, designTexId)
                GLES30.glUniform1i(GLES30.glGetUniformLocation(mehndiProgram, "uMehndiTex"), 1)

                GLES30.glUniformMatrix4fv(
                    GLES30.glGetUniformLocation(mehndiProgram, "uTexMatrix"),
                    1, false, cameraTexMatrix, 0,
                )
                GLES30.glUniform1f(
                    GLES30.glGetUniformLocation(mehndiProgram, "uMirrorX"),
                    if (isFrontCamera) 1f else 0f,
                )
                GLES30.glUniform3f(
                    GLES30.glGetUniformLocation(mehndiProgram, "uStainColor"),
                    anchor.stainR, anchor.stainG, anchor.stainB,
                )
                GLES30.glUniform1f(
                    GLES30.glGetUniformLocation(mehndiProgram, "uOpacity"),
                    anchor.opacity * presenceAlpha,
                )
                GLES30.glUniform1f(
                    GLES30.glGetUniformLocation(mehndiProgram, "uBlendStrength"),
                    anchor.skinBlendStrength,
                )
                GLES30.glUniform1f(
                    GLES30.glGetUniformLocation(mehndiProgram, "uIsLightInk"),
                    if (anchor.isLightInk) 1f else 0f,
                )

                val stride = 5 * 4
                meshBuffer.position(0)
                GLES30.glEnableVertexAttribArray(0)
                GLES30.glVertexAttribPointer(0, 2, GLES30.GL_FLOAT, false, stride, meshBuffer)

                meshBuffer.position(2)
                GLES30.glEnableVertexAttribArray(1)
                GLES30.glVertexAttribPointer(1, 2, GLES30.GL_FLOAT, false, stride, meshBuffer)

                meshBuffer.position(4)
                GLES30.glEnableVertexAttribArray(2)
                GLES30.glVertexAttribPointer(2, 1, GLES30.GL_FLOAT, false, stride, meshBuffer)

                GLES30.glDrawArrays(GLES30.GL_TRIANGLES, 0, mesh.vertexCount)
                GLES30.glDisableVertexAttribArray(2)
            }
        }

        EGL14.eglSwapBuffers(eglDisplay, eglSurface)
    }

    private fun buildProgram(vs: String, fs: String): Int {
        val vShader = compileShader(GLES30.GL_VERTEX_SHADER, vs)
        val fShader = compileShader(GLES30.GL_FRAGMENT_SHADER, fs)
        val prog = GLES30.glCreateProgram()
        GLES30.glAttachShader(prog, vShader)
        GLES30.glAttachShader(prog, fShader)
        GLES30.glLinkProgram(prog)
        GLES30.glDeleteShader(vShader)
        GLES30.glDeleteShader(fShader)
        return prog
    }

    private fun compileShader(type: Int, src: String): Int {
        val shader = GLES30.glCreateShader(type)
        GLES30.glShaderSource(shader, src)
        GLES30.glCompileShader(shader)
        return shader
    }

    companion object {
        private const val CAMERA_VERTEX_SHADER = """#version 300 es
layout(location = 0) in vec2 aPos;
layout(location = 1) in vec2 aUv;
uniform mat4 uTexMatrix;
uniform float uMirrorX;
out vec2 vCamUv;
void main() {
    gl_Position = vec4(aPos, 0.0, 1.0);
    vec2 uv = vec2(uMirrorX > 0.5 ? (1.0 - aUv.x) : aUv.x, aUv.y);
    vCamUv = (uTexMatrix * vec4(uv, 0.0, 1.0)).xy;
}
"""

        private const val CAMERA_FRAGMENT_SHADER = """#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision mediump float;
in vec2 vCamUv;
uniform samplerExternalOES uCameraTex;
out vec4 fragColor;
void main() {
    fragColor = texture(uCameraTex, vCamUv);
}
"""

        private const val MEHNDI_VERTEX_SHADER = """#version 300 es
layout(location = 0) in vec2 aPos;
layout(location = 1) in vec2 aMehndiUv;
layout(location = 2) in float aEdgeFalloff;
uniform mat4 uTexMatrix;
uniform float uMirrorX;
out vec2 vMehndiUv;
out vec2 vCamUv;
out float vEdgeFalloff;
void main() {
    gl_Position = vec4(aPos, 0.0, 1.0);
    vMehndiUv = aMehndiUv;
    vEdgeFalloff = aEdgeFalloff;
    vec2 screenUv = aPos * 0.5 + 0.5;
    vec2 camIn = vec2(uMirrorX > 0.5 ? (1.0 - screenUv.x) : screenUv.x, screenUv.y);
    vCamUv = (uTexMatrix * vec4(camIn, 0.0, 1.0)).xy;
}
"""

        private const val MEHNDI_FRAGMENT_SHADER = """#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision mediump float;
in vec2 vMehndiUv;
in vec2 vCamUv;
in float vEdgeFalloff;
uniform samplerExternalOES uCameraTex;
uniform sampler2D uMehndiTex;
uniform vec3 uStainColor;
uniform float uOpacity;
uniform float uBlendStrength;
uniform float uIsLightInk;
out vec4 fragColor;

void main() {
    if (vMehndiUv.x < 0.0 || vMehndiUv.x > 1.0 || vMehndiUv.y < 0.0 || vMehndiUv.y > 1.0) {
        discard;
    }
    vec4 tex = texture(uMehndiTex, vMehndiUv);
    float mask = tex.a * smoothstep(0.05, 0.45, vEdgeFalloff) * uOpacity;
    if (mask < 0.01) {
        discard;
    }

    vec3 skin = texture(uCameraTex, vCamUv).rgb;
    float skinLuma = dot(skin, vec3(0.299, 0.587, 0.114));

    vec3 resultColor;
    if (uIsLightInk > 0.5) {
        // White henna: soft opaque matte paste modulated by natural hand lighting
        float lighting = clamp(skinLuma * 1.15 + 0.25, 0.55, 1.05);
        resultColor = mix(skin, uStainColor * lighting, clamp(uBlendStrength + 0.1, 0.0, 1.0));
    } else {
        // Realistic organic henna stain: Multiply + skin-crease luminance preservation
        vec3 multiplied = skin * mix(vec3(1.0), uStainColor * 1.45, uBlendStrength);
        vec3 deepInk = mix(uStainColor * (0.45 + 0.75 * skinLuma), multiplied, 0.55);
        resultColor = deepInk;
    }

    fragColor = vec4(resultColor, mask);
}
"""
    }
}
