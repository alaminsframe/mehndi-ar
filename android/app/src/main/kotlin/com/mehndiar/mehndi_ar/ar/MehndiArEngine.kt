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
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.max

/**
 * Orchestrates CameraX + MediaPipe HandLandmarker (CPU XNNPACK VIDEO mode for
 * 100% Android chipset reliability) + OpenGL ES 2.0 Renderer via Flutter Impeller
 * SurfaceProducer.
 *
 * Key reliability guarantees:
 *  - Matching 4:3 aspect ratio on BOTH Preview & ImageAnalysis so MediaPipe hand
 *    coordinates align pixel-for-pixel with the displayed camera feed.
 *  - Synchronous `RunningMode.VIDEO` on the dedicated `analysisExecutor` eliminates
 *    async GPU delegate deadlocks & silent drops on MediaTek/Exynos/Adreno phones.
 *  - Streams live tracker diagnostics (`trackerStatus`, `fps`, `phase`) to Flutter HUD.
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
    private val palmAnchorRef = AtomicReference(AnchorParams(designId = "royal_mandala"))
    private val backAnchorRef = AtomicReference(AnchorParams(designId = "floral_backhand"))

    @Volatile private var autoDetectSide = true
    @Volatile private var forcedSide = "palm"
    @Volatile private var useFrontCamera = false
    @Volatile private var isDisposed = false
    @Volatile private var trackerStatus = "loading"
    @Volatile private var trackerError: String? = null

    // Persistent hand-absence / re-acquisition tracking
    @Volatile private var everTrackedHand = false
    @Volatile private var wasHandVisible = false
    @Volatile private var lastHandSeenMs = 0L
    @Volatile private var lastVideoTimestampMs = 0L
    @Volatile private var reacquisitionCount = 0
    @Volatile private var lastTelemetrySentMs = 0L
    @Volatile private var fpsFrameCount = 0
    @Volatile private var fpsWindowStartMs = SystemClock.uptimeMillis()
    @Volatile private var currentFps = 0.0

    // Match 3:4 portrait aspect ratio (720x960) to 4:3 camera sensor for exact alignment
    private val previewWidth = 720
    private val previewHeight = 960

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
            "setShowMeshWireframe" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                glRenderer?.setShowMeshWireframe(enabled)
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

            // Initialize MediaPipe HandLandmarker with reliable CPU XNNPACK VIDEO mode
            trackerStatus = "loading"
            trackerError = null
            analysisExecutor.execute {
                initHandLandmarker()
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
                                "usingGpuDelegate" to false,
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

    private fun initHandLandmarker() {
        if (isDisposed) return
        try {
            handLandmarker?.close()
        } catch (_: Throwable) {}
        handLandmarker = null

        try {
            val baseOptions = BaseOptions.builder()
                .setModelAssetPath("hand_landmarker.task")
                .setDelegate(Delegate.CPU)
                .build()
            val options = HandLandmarker.HandLandmarkerOptions.builder()
                .setBaseOptions(baseOptions)
                .setRunningMode(RunningMode.VIDEO)
                .setNumHands(1)
                .setMinHandDetectionConfidence(0.35f)
                .setMinHandPresenceConfidence(0.35f)
                .setMinTrackingConfidence(0.35f)
                .build()
            handLandmarker = HandLandmarker.createFromOptions(activity, options)
            trackerStatus = "ready"
            trackerError = null
            Log.i(TAG, "MediaPipe HandLandmarker initialized (CPU XNNPACK VIDEO mode)")
            emitTelemetry(
                phase = "searching",
                handedness = null,
                side = null,
                confidence = 0.0,
                nowMs = SystemClock.uptimeMillis(),
                force = true,
            )
        } catch (t: Throwable) {
            Log.e(TAG, "MediaPipe initialization failed", t)
            handLandmarker = null
            trackerStatus = "error"
            trackerError = "${t.javaClass.simpleName}: ${t.message}"
            emitTelemetry(
                phase = "searching",
                handedness = null,
                side = null,
                confidence = 0.0,
                nowMs = SystemClock.uptimeMillis(),
                force = true,
            )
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
            .setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
            .build()

        val preview = Preview.Builder()
            .setTargetRotation(Surface.ROTATION_0)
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

        val analysisResSelector = ResolutionSelector.Builder()
            .setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
            .setResolutionStrategy(
                ResolutionStrategy(
                    Size(480, 640),
                    ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                )
            )
            .build()

        val imageAnalysis = ImageAnalysis.Builder()
            .setTargetRotation(Surface.ROTATION_0)
            .setResolutionSelector(analysisResSelector)
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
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
            val tsMs = max(lastVideoTimestampMs + 1L, SystemClock.uptimeMillis())
            lastVideoTimestampMs = tsMs

            val result = landmarker.detectForVideo(mpImage, tsMs)
            uprightBitmap.recycle()
            onHandLandmarkerResult(result)
        } catch (t: Throwable) {
            Log.w(TAG, "Frame analysis error: ${t.message}")
            trackerError = "Frame: ${t.javaClass.simpleName}: ${t.message}"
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
        val argb = if (raw.config != Bitmap.Config.ARGB_8888) {
            raw.copy(Bitmap.Config.ARGB_8888, false).also { raw.recycle() }
        } else {
            raw
        }
        return if (!matrix.isIdentity) {
            Bitmap.createBitmap(argb, 0, 0, argb.width, argb.height, matrix, false).also {
                argb.recycle()
            }
        } else {
            argb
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
            trackerError = null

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
        force: Boolean = false,
    ) {
        if (!force && (nowMs - lastTelemetrySentMs < 120L)) return
        lastTelemetrySentMs = nowMs
        val payload = hashMapOf<String, Any?>(
            "phase" to phase,
            "handedness" to handedness,
            "side" to side,
            "fps" to currentFps,
            "confidence" to confidence,
            "reacquisitionCount" to reacquisitionCount,
            "usingGpuDelegate" to false,
            "trackerStatus" to trackerStatus,
            "trackerError" to trackerError,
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
