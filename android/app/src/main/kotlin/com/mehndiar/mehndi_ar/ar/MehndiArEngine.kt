package com.mehndiar.mehndi_ar.ar

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Matrix
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import com.google.mediapipe.framework.image.BitmapImageBuilder
import com.google.mediapipe.tasks.core.BaseOptions
import com.google.mediapipe.tasks.core.Delegate
import com.google.mediapipe.tasks.vision.core.RunningMode
import com.google.mediapipe.tasks.vision.handlandmarker.HandLandmarker
import com.google.mediapipe.tasks.vision.handlandmarker.HandLandmarkerResult
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference

/**
 * Orchestrates CameraX + MediaPipe HandLandmarker + OpenGL ES 3.0 Renderer
 * and exposes a lightweight Flutter Platform Channel interface.
 *
 * Persistent Hand-Local Anchoring:
 *  - When the hand exits the camera frame, the user's calibrated palm & back UV
 *    anchors remain preserved in memory.
 *  - As soon as the hand re-enters the camera view, tracking re-locks seamlessly
 *    and restores the exact design placement without drift.
 */
class MehndiArEngine(
    private val activity: Activity,
    private val textureRegistry: TextureRegistry,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    private val methodChannel = MethodChannel(messenger, "com.mehndiar/ar_engine")
    private val telemetryChannel = EventChannel(messenger, "com.mehndiar/ar_telemetry")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val analysisExecutor = Executors.newSingleThreadExecutor()

    private var eventSink: EventChannel.EventSink? = null
    private var textureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var outputSurface: Surface? = null
    private var cameraInputSurface: Surface? = null
    private var glRenderer: MehndiGlRenderer? = null
    private var cameraProvider: ProcessCameraProvider? = null
    private var handLandmarker: HandLandmarker? = null

    private val smoother = HandLandmarkSmoother3D()
    private val palmAnchorRef = AtomicReference(AnchorParams())
    private val backAnchorRef = AtomicReference(AnchorParams())

    @Volatile private var autoDetectSide = true
    @Volatile private var forcedSide = "palm"
    @Volatile private var useFrontCamera = false
    @Volatile private var usingGpuDelegate = true

    // Persistent hand-absence / re-acquisition tracking
    @Volatile private var everTrackedHand = false
    @Volatile private var wasHandVisible = false
    @Volatile private var lastHandSeenMs = 0L
    @Volatile private var reacquisitionCount = 0
    @Volatile private var lastTelemetrySentMs = 0L
    @Volatile private var fpsFrameCount = 0
    @Volatile private var fpsWindowStartMs = SystemClock.uptimeMillis()
    @Volatile private var currentFps = 0.0

    private val previewWidth = 720
    private val previewHeight = 1280

    init {
        methodChannel.setMethodCallHandler(this)
        telemetryChannel.setStreamHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startEngine" -> {
                useFrontCamera = call.argument<Boolean>("useFrontCamera") ?: false
                startEngine(result)
            }
            "stopEngine" -> {
                stopEngine()
                result.success(null)
            }
            "switchCamera" -> {
                useFrontCamera = call.argument<Boolean>("useFrontCamera") ?: false
                glRenderer?.setFrontCamera(useFrontCamera)
                bindCameraUseCases()
                result.success(null)
            }
            "uploadDesignTexture" -> {
                val side = call.argument<String>("side") ?: "palm"
                val bytes = call.argument<ByteArray>("pngBytes")
                if (bytes != null) {
                    glRenderer?.uploadDesignTexture(side, bytes)
                }
                result.success(null)
            }
            "syncAnchorSession" -> {
                @Suppress("UNCHECKED_CAST")
                val palmMap = call.argument<Map<String, Any?>>("palm")
                @Suppress("UNCHECKED_CAST")
                val backMap = call.argument<Map<String, Any?>>("back")
                val editSide = call.argument<String>("activeEditSide") ?: "palm"
                val autoDetect = call.argument<Boolean>("autoDetectSide") ?: true

                val palm = parseAnchor(palmMap)
                val back = parseAnchor(backMap)
                palmAnchorRef.set(palm)
                backAnchorRef.set(back)
                forcedSide = editSide
                autoDetectSide = autoDetect
                glRenderer?.updateAnchorSession(palm, back, editSide, autoDetect)
                result.success(null)
            }
            "captureSnapshot" -> {
                analysisExecutor.execute {
                    val png = glRenderer?.captureSnapshotPng()
                    mainHandler.post { result.success(png) }
                }
            }
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun startEngine(result: MethodChannel.Result) {
        try {
            stopEngine()

            val entry = textureRegistry.createSurfaceTexture()
            entry.surfaceTexture().setDefaultBufferSize(previewWidth, previewHeight)
            val surface = Surface(entry.surfaceTexture())
            textureEntry = entry
            outputSurface = surface

            val renderer = MehndiGlRenderer(surface, previewWidth, previewHeight)
            renderer.initialize()
            renderer.setFrontCamera(useFrontCamera)
            renderer.updateAnchorSession(
                palmAnchorRef.get(),
                backAnchorRef.get(),
                forcedSide,
                autoDetectSide,
            )
            glRenderer = renderer

            initHandLandmarker()

            val providerFuture = ProcessCameraProvider.getInstance(activity)
            providerFuture.addListener(
                {
                    try {
                        cameraProvider = providerFuture.get()
                        bindCameraUseCases()
                        result.success(
                            mapOf(
                                "textureId" to entry.id(),
                                "width" to previewWidth,
                                "height" to previewHeight,
                                "usingGpuDelegate" to usingGpuDelegate,
                            )
                        )
                    } catch (e: Exception) {
                        result.error("CAMERA_BIND_FAILED", e.message, null)
                    }
                },
                ContextCompat.getMainExecutor(activity),
            )
        } catch (e: Exception) {
            result.error("ENGINE_START_FAILED", e.message, null)
        }
    }

    private fun initHandLandmarker() {
        handLandmarker?.close()
        handLandmarker = null

        fun build(delegate: Delegate): HandLandmarker {
            val baseOptions = BaseOptions.builder()
                .setModelAssetPath("hand_landmarker.task")
                .setDelegate(delegate)
                .build()
            val options = HandLandmarker.HandLandmarkerOptions.builder()
                .setBaseOptions(baseOptions)
                .setRunningMode(RunningMode.LIVE_STREAM)
                .setNumHands(1)
                .setMinHandDetectionConfidence(0.55f)
                .setMinHandPresenceConfidence(0.55f)
                .setMinTrackingConfidence(0.50f)
                .setResultListener { mpResult, _ -> onHandLandmarkerResult(mpResult) }
                .setErrorListener { /* non-fatal frame drop */ }
                .build()
            return HandLandmarker.createFromOptions(activity, options)
        }

        try {
            handLandmarker = build(Delegate.GPU)
            usingGpuDelegate = true
        } catch (_: Throwable) {
            // Automatic fallback to CPU delegate for budget / older Android GPUs
            handLandmarker = build(Delegate.CPU)
            usingGpuDelegate = false
        }
    }

    private fun bindCameraUseCases() {
        val provider = cameraProvider ?: return
        val renderer = glRenderer ?: return
        val lifecycleOwner = activity as? LifecycleOwner ?: return

        provider.unbindAll()

        val selector = if (useFrontCamera) {
            CameraSelector.DEFAULT_FRONT_CAMERA
        } else {
            CameraSelector.DEFAULT_BACK_CAMERA
        }

        val resSelector = ResolutionSelector.Builder()
            .setAspectRatioStrategy(AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY)
            .build()

        val preview = Preview.Builder()
            .setResolutionSelector(resSelector)
            .build()

        preview.setSurfaceProvider { request ->
            cameraInputSurface?.release()
            val surface = Surface(renderer.getCameraSurfaceTexture())
            cameraInputSurface = surface
            request.provideSurface(surface, ContextCompat.getMainExecutor(activity)) {
                surface.release()
                if (cameraInputSurface === surface) {
                    cameraInputSurface = null
                }
            }
        }

        val imageAnalysis = ImageAnalysis.Builder()
            .setResolutionSelector(resSelector)
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_RGBA_8888)
            .build()

        imageAnalysis.setAnalyzer(analysisExecutor) { imageProxy ->
            analyzeFrame(imageProxy)
        }

        provider.bindToLifecycle(lifecycleOwner, selector, preview, imageAnalysis)
    }

    private fun analyzeFrame(imageProxy: ImageProxy) {
        try {
            val landmarker = handLandmarker ?: return
            val uprightBitmap = imageProxyToUprightBitmap(imageProxy)
            val mpImage = BitmapImageBuilder(uprightBitmap).build()
            landmarker.detectAsync(mpImage, SystemClock.uptimeMillis())
        } catch (_: Throwable) {
            // Never crash camera pipeline on single frame glitch
        } finally {
            imageProxy.close()
        }
    }

    private fun imageProxyToUprightBitmap(proxy: ImageProxy): Bitmap {
        val raw = proxy.toBitmap()
        val rot = proxy.imageInfo.rotationDegrees
        val matrix = Matrix()
        if (rot != 0) matrix.postRotate(rot.toFloat())
        if (useFrontCamera) {
            matrix.postScale(-1f, 1f, raw.width / 2f, raw.height / 2f)
        }
        val transformed = if (!matrix.isIdentity) {
            Bitmap.createBitmap(raw, 0, 0, raw.width, raw.height, matrix, false).also {
                raw.recycle()
            }
        } else {
            raw
        }
        return transformed
    }

    private fun onHandLandmarkerResult(result: HandLandmarkerResult) {
        val nowMs = SystemClock.uptimeMillis()
        fpsFrameCount++
        val elapsedMs = nowMs - fpsWindowStartMs
        if (elapsedMs >= 500L) {
            currentFps = fpsFrameCount * 1000.0 / elapsedMs
            fpsFrameCount = 0
            fpsWindowStartMs = nowMs
        }

        val hands = result.landmarks()
        if (hands.isNotEmpty() && hands[0].size == 21) {
            val raw = hands[0].map { Vec3f(it.x(), it.y(), it.z()) }
            val smoothed = smoother.smooth(raw, nowMs / 1000.0)

            val handedness = result.handednesses()
                .firstOrNull()
                ?.firstOrNull()
                ?.categoryName()
                ?.lowercase() ?: "right"
            val confidence = result.handednesses()
                .firstOrNull()
                ?.firstOrNull()
                ?.score() ?: 0.9f

            val detectedSide = HandMeshBuilder.detectSurfaceSide(
                landmarks = smoothed,
                handedness = handedness,
                isMirroredFrontCamera = useFrontCamera,
            )
            val activeSide = if (autoDetectSide) detectedSide else forcedSide
            val anchor = if (activeSide == "back") backAnchorRef.get() else palmAnchorRef.get()

            val mesh = HandMeshBuilder.buildMesh(
                landmarks = smoothed,
                handedness = handedness,
                surfaceSide = detectedSide,
                anchor = anchor,
            )

            if (!wasHandVisible && everTrackedHand) {
                reacquisitionCount++
            }
            everTrackedHand = true
            wasHandVisible = true
            lastHandSeenMs = nowMs

            glRenderer?.updateHandMesh(mesh, handPresent = true)
            emitTelemetry(
                phase = "tracking",
                handedness = handedness,
                side = detectedSide,
                confidence = confidence.toDouble(),
                nowMs = nowMs,
            )
        } else {
            // Grace window (180ms) prevents flicker during brief fast hand motion
            val absentMs = nowMs - lastHandSeenMs
            if (absentMs > 180L) {
                wasHandVisible = false
                glRenderer?.updateHandMesh(null, handPresent = false)
                emitTelemetry(
                    phase = if (everTrackedHand) "anchor_preserved" else "searching",
                    handedness = null,
                    side = null,
                    confidence = 0.0,
                    nowMs = nowMs,
                )
            }
        }
    }

    private fun emitTelemetry(
        phase: String,
        handedness: String?,
        side: String?,
        confidence: Double,
        nowMs: Long,
    ) {
        if (nowMs - lastTelemetrySentMs < 120L) return
        lastTelemetrySentMs = nowMs
        val payload = hashMapOf<String, Any?>(
            "phase" to phase,
            "handedness" to handedness,
            "side" to side,
            "fps" to currentFps,
            "confidence" to confidence,
            "reacquisitionCount" to reacquisitionCount,
            "usingGpuDelegate" to usingGpuDelegate,
        )
        mainHandler.post { eventSink?.success(payload) }
    }

    private fun parseAnchor(map: Map<String, Any?>?): AnchorParams {
        if (map == null) return AnchorParams()
        return AnchorParams(
            designId = (map["designId"] as? String) ?: "",
            offsetU = (map["offsetU"] as? Number)?.toFloat() ?: 0f,
            offsetV = (map["offsetV"] as? Number)?.toFloat() ?: 0f,
            scale = (map["scale"] as? Number)?.toFloat() ?: 1f,
            rotationRad = (map["rotationRad"] as? Number)?.toFloat() ?: 0f,
            opacity = (map["opacity"] as? Number)?.toFloat() ?: 0.90f,
            skinBlendStrength = (map["skinBlendStrength"] as? Number)?.toFloat() ?: 0.85f,
            stainR = (map["stainR"] as? Number)?.toFloat() ?: 0.29f,
            stainG = (map["stainG"] as? Number)?.toFloat() ?: 0.075f,
            stainB = (map["stainB"] as? Number)?.toFloat() ?: 0.043f,
            isLightInk = (map["isLightInk"] as? Boolean) ?: false,
            mirrorHorizontal = (map["mirrorHorizontal"] as? Boolean) ?: false,
        )
    }

    fun stopEngine() {
        cameraProvider?.unbindAll()
        handLandmarker?.close()
        handLandmarker = null
        cameraInputSurface?.release()
        cameraInputSurface = null
        glRenderer?.release()
        glRenderer = null
        outputSurface?.release()
        outputSurface = null
        textureEntry?.release()
        textureEntry = null
        smoother.reset()
        wasHandVisible = false
    }

    fun dispose() {
        stopEngine()
        analysisExecutor.shutdown()
        methodChannel.setMethodCallHandler(null)
        telemetryChannel.setStreamHandler(null)
    }
}
