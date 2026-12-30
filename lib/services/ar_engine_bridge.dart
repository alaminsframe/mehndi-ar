import 'dart:async';

import 'package:flutter/services.dart';

import '../core/math/hand_mesh_topology.dart';
import '../core/models/hand_anchor_state.dart';
import '../core/models/tracking_telemetry.dart';

/// Session info returned by the native GPU AR Engine when initialized.
class NativeArSessionInfo {
  const NativeArSessionInfo({
    required this.textureId,
    required this.previewWidth,
    required this.previewHeight,
    required this.usingGpuDelegate,
  });

  final int textureId;
  final int previewWidth;
  final int previewHeight;
  final bool usingGpuDelegate;
}

class ArEngineStartResult {
  const ArEngineStartResult({
    this.session,
    this.errorCode,
    this.errorMessage,
  });

  final NativeArSessionInfo? session;
  final String? errorCode;
  final String? errorMessage;

  bool get isSuccess => session != null;
}

/// Zero-copy Platform Channel Bridge to:
///  - Android: CameraX + MediaPipe HandLandmarker + OpenGL ES 2.0 Impeller SurfaceProducer
///  - iOS: AVFoundation + Vision/MediaPipe + Metal Flutter Texture
class ArEngineBridge {
  static const MethodChannel _methodChannel =
      MethodChannel('com.mehndiar/ar_engine');
  static const EventChannel _telemetryChannel =
      EventChannel('com.mehndiar/ar_telemetry');

  Stream<TrackingTelemetry>? _telemetryStream;

  /// Starts native camera + MediaPipe 3D hand landmarker + GPU renderer
  /// outputting directly to a Flutter `Texture(textureId: ...)`.
  Future<ArEngineStartResult> startEngine({bool useFrontCamera = false}) async {
    try {
      final result = await _methodChannel.invokeMapMethod<String, dynamic>(
        'startEngine',
        {'useFrontCamera': useFrontCamera},
      );
      if (result == null) {
        return const ArEngineStartResult(
          errorCode: 'EMPTY_RESPONSE',
          errorMessage: 'Native AR engine returned empty response.',
        );
      }
      final textureId = (result['textureId'] as num?)?.toInt();
      if (textureId == null || textureId < 0) {
        return const ArEngineStartResult(
          errorCode: 'INVALID_TEXTURE',
          errorMessage: 'Native AR engine returned an invalid textureId.',
        );
      }
      return ArEngineStartResult(
        session: NativeArSessionInfo(
          textureId: textureId,
          previewWidth: (result['width'] as num?)?.toInt() ?? 720,
          previewHeight: (result['height'] as num?)?.toInt() ?? 1280,
          usingGpuDelegate: (result['usingGpuDelegate'] as bool?) ?? true,
        ),
      );
    } on MissingPluginException catch (e) {
      return ArEngineStartResult(
        errorCode: 'MISSING_PLUGIN',
        errorMessage: e.message ?? 'Native AR channel not registered.',
      );
    } on PlatformException catch (e) {
      return ArEngineStartResult(
        errorCode: e.code,
        errorMessage: e.message ?? e.code,
      );
    } catch (e) {
      return ArEngineStartResult(
        errorCode: 'UNKNOWN',
        errorMessage: e.toString(),
      );
    }
  }

  Future<void> stopEngine() async {
    try {
      await _methodChannel.invokeMethod<void>('stopEngine');
    } catch (_) {}
  }

  Future<void> switchCamera({required bool useFrontCamera}) async {
    try {
      await _methodChannel.invokeMethod<void>(
        'switchCamera',
        {'useFrontCamera': useFrontCamera},
      );
    } catch (_) {}
  }

  Future<void> setShowMeshWireframe(bool enabled) async {
    try {
      await _methodChannel.invokeMethod<void>(
        'setShowMeshWireframe',
        {'enabled': enabled},
      );
    } catch (_) {}
  }

  /// Uploads transparent RGBA Mehndi texture bytes directly to GPU texture memory
  /// for the specified hand side (`palm` or `back`).
  Future<void> uploadDesignTexture({
    required HandSurfaceSide side,
    required Uint8List pngBytes,
  }) async {
    try {
      await _methodChannel.invokeMethod<void>(
        'uploadDesignTexture',
        {
          'side': side.id,
          'pngBytes': pngBytes,
        },
      );
    } catch (_) {}
  }

  /// Pushes the persistent Hand-Local UV Anchor transform, stain color, and
  /// blending parameters to the native GPU shader with sub-millisecond latency.
  Future<void> syncAnchorSession(HandAnchorSession session) async {
    try {
      await _methodChannel.invokeMethod<void>(
        'syncAnchorSession',
        {
          'palm': session.palmAnchor.toNativeMap(),
          'back': session.backAnchor.toNativeMap(),
          'activeEditSide': session.activeEditSide.id,
          'autoDetectSide': session.autoDetectSide,
          'isAnchorLocked': session.isAnchorLocked,
        },
      );
    } catch (_) {}
  }

  /// Captures a high-resolution composite snapshot (camera + 3D Mehndi overlay)
  /// directly from the native GPU framebuffer and returns PNG bytes.
  Future<Uint8List?> captureSnapshot() async {
    try {
      return await _methodChannel.invokeMethod<Uint8List>('captureSnapshot');
    } catch (_) {
      return null;
    }
  }

  /// Streams real-time tracking status (tracking, anchor preserved out-of-frame,
  /// handedness, palm/back side, FPS, re-acquisition count).
  Stream<TrackingTelemetry> telemetryStream() {
    _telemetryStream ??= _telemetryChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) => TrackingTelemetry.fromNativeEvent(event as Map))
        .handleError((_) {});
    return _telemetryStream!;
  }
}
