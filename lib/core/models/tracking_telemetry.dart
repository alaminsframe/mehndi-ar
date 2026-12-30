import 'package:flutter/foundation.dart';

import '../math/hand_mesh_topology.dart';

enum TrackingPhase {
  /// Waiting for the user to place a hand in front of the camera.
  searching,
  /// Hand is actively tracked in 3D and Mehndi is conformally mapped.
  tracking,
  /// Hand left the camera frame; Hand-Local UV Anchor stays persisted in memory
  /// and will instantly re-lock as soon as the hand re-enters the frame.
  anchorPreservedOutOfFrame,
  /// Running in interactive 3D studio preview (when camera is unavailable/toggled off).
  studioPreview,
}

@immutable
class TrackingTelemetry {
  const TrackingTelemetry({
    this.phase = TrackingPhase.searching,
    this.detectedHandedness,
    this.detectedSide,
    this.fps = 0.0,
    this.confidence = 0.0,
    this.reacquisitionCount = 0,
    this.usingGpuDelegate = false,
    this.trackerStatus = 'ready',
    this.trackerError,
  });

  final TrackingPhase phase;
  final HandednessType? detectedHandedness;
  final HandSurfaceSide? detectedSide;
  final double fps;
  final double confidence;
  /// Increments every time the hand exits the frame and seamlessly re-locks.
  final int reacquisitionCount;
  final bool usingGpuDelegate;
  /// `loading`, `ready`, or `error` from native MediaPipe hand landmarker.
  final String trackerStatus;
  final String? trackerError;

  bool get isHandVisible => phase == TrackingPhase.tracking;

  factory TrackingTelemetry.fromNativeEvent(Map<dynamic, dynamic> map) {
    final phaseStr = map['phase'] as String? ?? 'searching';
    final phase = switch (phaseStr) {
      'tracking' => TrackingPhase.tracking,
      'anchor_preserved' => TrackingPhase.anchorPreservedOutOfFrame,
      'studio_preview' => TrackingPhase.studioPreview,
      _ => TrackingPhase.searching,
    };
    return TrackingTelemetry(
      phase: phase,
      detectedHandedness: map['handedness'] != null
          ? HandednessType.fromId(map['handedness'] as String?)
          : null,
      detectedSide: map['side'] != null
          ? HandSurfaceSide.fromId(map['side'] as String?)
          : null,
      fps: (map['fps'] as num?)?.toDouble() ?? 0.0,
      confidence: (map['confidence'] as num?)?.toDouble() ?? 0.0,
      reacquisitionCount: (map['reacquisitionCount'] as num?)?.toInt() ?? 0,
      usingGpuDelegate: (map['usingGpuDelegate'] as bool?) ?? false,
      trackerStatus: (map['trackerStatus'] as String?) ?? 'ready',
      trackerError: map['trackerError'] as String?,
    );
  }
}
