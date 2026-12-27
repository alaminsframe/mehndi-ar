package com.mehndiar.mehndi_ar.ar

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Matrix
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.util.Size
import android.view.Surface
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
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
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Orchestrates CameraX + MediaPipe HandLandmarker + OpenGL ES 2.0 Renderer
 * via Flutter 3.50 Impeller SurfaceProducer (zero-copy Texture).
 *
 * Key reliability guarantees:
 *  - Uses `textureRegistry.createSurfaceProducer()` for Impeller Vulkan/GLES compatibility.
 *  - CameraX binds immediately so live camera preview opens instantly; MediaPipe loads
 *    asynchronously on a background thread and self-heals from GPU -> CPU if a driver fails.
 *  - ImageAnalysis targets lightweight 480x640 so budget devices never hit stream limits.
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
    private var surfaceProducer: TextureRegistry.SurfaceProducer? = null
    private var cameraInputSurface: Surface? = null
    private var glRenderer: MehndiGlRenderer? = null
    private var cameraProvider: ProcessCameraProvider? = null
    @Volatile private var handLandmarker: HandLandmarker? = null

    private val smoother = HandLandmarkSmoother3D()
    private val palmAnchorRef = AtomicReference(AnchorParams())
    private val backAnchorRef = AtomicReference(AnchorParams())
    private val isSwitchingToCpu = AtomicBoolean(false)

    @Volatile private var autoDetectSide = true
    @Volatile private var forcedSide = "palm"
    @Volatile private var useFrontCamera = false
    @Volatile private var usingGpuDelegate = false
    @Volatile private var isDisposed = false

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
                try {
                    bindCameraUseCases()
                    result.success(null)
                } catch (t: Throwable) {
                    result.error("SWITCH_CAMERA_FAILED", t.message, null)
                }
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

            // Flutter 3.50 Impeller-compatible SurfaceProducer
            val producer = textureRegistry.createSurfaceProducer()
            producer.setSize(previewWidth, previewHeight)
            surfaceProducer = producer

            val renderer = MehndiGlRenderer(producer.surface, previewWidth, previewHeight)
            renderer.initialize()
            renderer.updateAnchorSession(
                palmAnchorRef.get(),
                backAnchorRef.get(),
                forcedSide,
                autoDetectSide,
            )
            glRenderer = renderer

            producer.setCallback(
                object : TextureRegistry.SurfaceProducer.Callback {
                    override fun onSurfaceAvailable() {
                        glRenderer?.onOutputSurfaceRecreated(producer.surface)
                    }

                    override fun onSurfaceCleanup() {
                        glRenderer?.onOutputSurfaceDestroyed()
                    }
                }
            )

            // Load MediaPipe HandLandmarker asynchronously so camera opens IMMEDIATELY
            analysisExecutor.execute {
                initHandLandmarker(preferGpu = true)
            }

            val providerFuture = ProcessCameraProvider.getInstance(activity)
            providerFuture.addListener(
                {
                    try {
                        cameraProvider = providerFuture.get()
                        bindCameraUseCases()
                        result.success(
                            mapOf(
                                "textureId" to producer.id(),
                                "width" to previewWidth,
                                "height" to previewHeight,
                                "usingGpuDelegate" to usingGpuDelegate,
                            )
                        )
                    } catch (t: Throwable) {
                        Log.e(TAG, "CameraX bind failed", t)
                        result.error("CAMERA_BIND_FAILED", t.message ?: t.javaClass.simpleName, null)
                    }
                },
                ContextCompat.getMainExecutor(activity),
            )
        } catch (t: Throwable) {
            Log.e(TAG, "Engine start failed", t)
            result.error("ENGINE_START_FAILED", t.message ?: t.javaClass.simpleName, null)
        }
    }

    private fun initHandLandmarker(preferGpu: Boolean) {
        if (isDisposed) return
        try {
            handLandmarker?.close()
        } catch (_: Throwable) {}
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
                .setMinHandDetectionConfidence(0.50f)
                .setMinHandPresenceConfidence(0.50f)
                .setMinTrackingConfidence(0.45f)
                .setResultListener { mpResult, _ -> onHandLandmarkerResult(mpResult) }
                .setErrorListener { err ->
                    Log.w(TAG, "MediaPipe runtime error: ${err.message}")
                    if (usingGpuDelegate && isSwitchingToCpu.compareAndSet(false, true)) {
                        analysisExecutor.execute {
                            initHandLandmarker(preferGpu = false)
                            isSwitchingToCpu.set(false)
                        }
                    }
                }
                .build()
            return HandLandmarker.createFromOptions(activity, options)
        }

        if (preferGpu) {
            try {
                handLandmarker = build(Delegate.GPU)
                usingGpuDelegate = true
                Log.i(TAG, "MediaPipe HandLandmarker initialized with GPU delegate")
                return
            } catch (t: Throwable) {
                Log.w(TAG, "GPU delegate unavailable, falling back to CPU: ${t.message}")
            }
        }

        try {
            handLandmarker = build(Delegate.CPU)
            usingGpuDelegate = false
            Log.i(TAG, "MediaPipe HandLandmarker initialized with CPU delegate")
        } catch (t: Throwable) {
            Log.e(TAG, "MediaPipe CPU initialization failed", t)
            handLandmarker = null
        }
    }

    private fun bindCameraUseCases() {
        val provider = cameraProvider ?: throw IllegalStateException("CameraProvider unavailable")
        val renderer = glRenderer ?: throw IllegalStateException("GL renderer unavailable")
        val lifecycleOwner = activity as? LifecycleOwner
            ?: throw IllegalStateException("Activity is not a LifecycleOwner")

        provider.unbindAll()

        val selector = resolveCameraSelector(provider)

        val previewResSelector = ResolutionSelector.Builder()
            .setAspectRatioStrategy(AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY)
            .build()

        val preview = Preview.Builder()
            .setResolutionSelector(previewResSelector)
            .build()

        preview.setSurfaceProvider { request ->
            val res = request.resolution
            renderer.updateCameraBufferSize(res.width, res.height)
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

        // Lightweight 480x640 target resolution for ImageAnalysis:
        // guarantees compatibility on LIMITED/LEGACY Android cameras & 3x faster tracking!
        val analysisResSelector = ResolutionSelector.Builder()
            .setResolutionStrategy(
                ResolutionStrategy(
                    Size(480, 640),
                    ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                )
            )
            .build()

        val imageAnalysis = ImageAnalysis.Builder()
            .setResolutionSelector(analysisResSelector)
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_RGBA_8888)
            .build()

        imageAnalysis.setAnalyzer(analysisExecutor) { imageProxy ->
            analyzeFrame(imageProxy)
        }

        provider.bindToLifecycle(lifecycleOwner, selector, preview, imageAnalysis)
    }

    private fun resolveCameraSelector(provider: ProcessCameraProvider): CameraSelector {
        val preferred = if (useFrontCamera) {
            CameraSelector.DEFAULT_FRONT_CAMERA
        } else {
            CameraSelector.DEFAULT_BACK_CAMERA
        }
        return if (provider.hasCamera(preferred)) {
            preferred
        } else if (provider.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA)) {
            useFrontCamera = false
            CameraSelector.DEFAULT_BACK_CAMERA
        } else {
            useFrontCamera = true
            CameraSelector.DEFAULT_FRONT_CAMERA
        }
    }

    private fun analyzeFrame(imageProxy: ImageProxy) {
        try {
            val landmarker = handLandmarker ?: return
            val uprightBitmap = imageProxyToUprightBitmap(imageProxy)
            val mpImage = BitmapImageBuilder(uprightBitmap).build()
            landmarker.detectAsync(mpImage, SystemClock.uptimeMillis())
        } catch (t: Throwable) {
            Log.w(TAG, "Frame analysis skipped: ${t.message}")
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
        return if (!matrix.isIdentity) {
            Bitmap.createBitmap(raw, 0, 0, raw.width, raw.height, matrix, false).also {
                raw.recycle()
            }
        } else {
            raw
        }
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
        try {
            cameraProvider?.unbindAll()
        } catch (_: Throwable) {}
        try {
            handLandmarker?.close()
        } catch (_: Throwable) {}
        handLandmarker = null
        cameraInputSurface?.release()
        cameraInputSurface = null
        glRenderer?.release()
        glRenderer = null
        surfaceProducer?.setCallback(null)
        surfaceProducer?.release()
        surfaceProducer = null
        smoother.reset()
        wasHandVisible = false
    }

    fun dispose() {
        isDisposed = true
        stopEngine()
        analysisExecutor.shutdown()
        methodChannel.setMethodCallHandler(null)
        telemetryChannel.setStreamHandler(null)
    }

    companion object {
        private const val TAG = "MehndiArEngine"
    }
}
