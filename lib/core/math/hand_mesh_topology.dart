import 'dart:math' as math;

import 'one_euro_filter.dart';

/// Identifies which side of the hand is currently facing the camera.
enum HandSurfaceSide {
  palm,
  back;

  String get id => name;

  static HandSurfaceSide fromId(String? value) {
    return value == 'back' ? HandSurfaceSide.back : HandSurfaceSide.palm;
  }
}

/// Identifies left vs right hand detected by MediaPipe HandLandmarker.
enum HandednessType {
  left,
  right;

  String get id => name;

  static HandednessType fromId(String? value) {
    return value?.toLowerCase() == 'left'
        ? HandednessType.left
        : HandednessType.right;
  }
}

/// Single vertex in the deformable 3D Hand Mesh with canonical UV coordinates
/// and surface normal curvature weight for realistic skin-conforming shading.
class HandMeshVertex {
  const HandMeshVertex({
    required this.position,
    required this.u,
    required this.v,
    required this.edgeFalloff,
  });

  final Vec3 position;
  final double u;
  final double v;
  /// 1.0 at center of palm/finger ridge, 0.0 at outer silhouette for feathered blending.
  final double edgeFalloff;
}

/// Shared Canonical Hand UV Topology & Orientation Math.
/// Matches the exact UV layout used by:
///  - Built-in Mehndi assets (`assets/designs/*.png`)
///  - On-device Image-to-3D-Mehndi Converter
///  - Android OpenGL ES 3.0 Renderer
///  - iOS Metal Renderer
class HandMeshTopology {
  const HandMeshTopology._();

  /// Canonical UV anchor positions for all 21 MediaPipe landmarks (Right Palm basis).
  /// U ∈ [0, 1] left-to-right, V ∈ [0, 1] top (fingertips) to bottom (wrist).
  static const List<(double u, double v)> canonicalLandmarkUVs = [
    (0.50, 0.86), // 0: WRIST
    (0.30, 0.78), // 1: THUMB_CMC
    (0.20, 0.68), // 2: THUMB_MCP
    (0.13, 0.56), // 3: THUMB_IP
    (0.09, 0.45), // 4: THUMB_TIP
    (0.34, 0.48), // 5: INDEX_MCP
    (0.32, 0.34), // 6: INDEX_PIP
    (0.31, 0.22), // 7: INDEX_DIP
    (0.30, 0.12), // 8: INDEX_TIP
    (0.48, 0.45), // 9: MIDDLE_MCP
    (0.48, 0.29), // 10: MIDDLE_PIP
    (0.48, 0.17), // 11: MIDDLE_DIP
    (0.48, 0.06), // 12: MIDDLE_TIP
    (0.62, 0.47), // 13: RING_MCP
    (0.63, 0.32), // 14: RING_PIP
    (0.64, 0.20), // 15: RING_DIP
    (0.65, 0.10), // 16: RING_TIP
    (0.74, 0.52), // 17: PINKY_MCP
    (0.77, 0.39), // 18: PINKY_PIP
    (0.79, 0.29), // 19: PINKY_DIP
    (0.81, 0.20), // 20: PINKY_TIP
  ];

  /// Computes the 3D surface normal of the palm plane using Wrist (0),
  /// Index MCP (5), and Pinky MCP (17).
  static Vec3 computePalmNormal(List<Vec3> landmarks) {
    assert(landmarks.length == 21);
    final wrist = landmarks[0];
    final indexMcp = landmarks[5];
    final pinkyMcp = landmarks[17];
    final v1 = indexMcp - wrist;
    final v2 = pinkyMcp - wrist;
    return v1.cross(v2).normalized();
  }

  /// Determines whether the palm or back of the hand is facing the camera.
  /// Works reliably across both Left and Right hands and front/rear cameras.
  static HandSurfaceSide detectHandSurfaceSide({
    required List<Vec3> landmarks,
    required HandednessType handedness,
    bool isMirroredFrontCamera = false,
  }) {
    final normal = computePalmNormal(landmarks);
    // In screen image space (x right, y down):
    // For a Right hand facing palm-to-camera (thumb left, pinky right),
    // (index - wrist) x (pinky - wrist) has z > 0.
    // Flip sign for Left hand and mirrored front camera.
    var zScore = normal.z;
    if (handedness == HandednessType.left) {
      zScore = -zScore;
    }
    if (isMirroredFrontCamera) {
      zScore = -zScore;
    }
    return zScore > 0 ? HandSurfaceSide.palm : HandSurfaceSide.back;
  }

  /// Transforms a canonical UV point using user's locked Hand-Local Anchor
  /// transform (offset, scale, rotation, optional horizontal mirror).
  /// Because this operates strictly in Hand-Local UV Space, removing the hand
  /// from camera view and bringing it back later restores the EXACT placement.
  static (double u, double v) applyAnchorUvTransform({
    required double u,
    required double v,
    required double offsetU,
    required double offsetV,
    required double scale,
    required double rotationRad,
    bool mirrorHorizontal = false,
  }) {
    final safeScale = scale.clamp(0.25, 3.0);
    // Pivot around palm center (0.50, 0.66) so scaling & rotating feels anchored
    const pivotU = 0.50;
    const pivotV = 0.66;

    var du = (mirrorHorizontal ? (1.0 - u) : u) - pivotU - offsetU;
    var dv = v - pivotV - offsetV;

    final cosR = math.cos(-rotationRad);
    final sinR = math.sin(-rotationRad);
    final ru = (du * cosR - dv * sinR) / safeScale;
    final rv = (du * sinR + dv * cosR) / safeScale;

    return (ru + pivotU, rv + pivotV);
  }

  /// Builds a lightweight canonical palm+finger reference mesh from 21 landmarks
  /// (used for validation, preview rendering, and parity testing against native shaders).
  static List<HandMeshVertex> buildReferenceVertices(List<Vec3> landmarks) {
    assert(landmarks.length == 21);
    final vertices = <HandMeshVertex>[];

    // 1. All 21 anatomical landmark vertices
    for (var i = 0; i < 21; i++) {
      final uv = canonicalLandmarkUVs[i];
      vertices.add(
        HandMeshVertex(
          position: landmarks[i],
          u: uv.$1,
          v: uv.$2,
          edgeFalloff: (i == 0 || i == 5 || i == 9 || i == 13 || i == 17) ? 0.95 : 0.85,
        ),
      );
    }

    // 2. Palm center centroid (index 21) for radial mandala curvature
    final palmCenter = (landmarks[0] +
            landmarks[5] +
            landmarks[9] +
            landmarks[13] +
            landmarks[17]) *
        0.2;
    vertices.add(
      HandMeshVertex(
        position: palmCenter,
        u: 0.50,
        v: 0.66,
        edgeFalloff: 1.0,
      ),
    );

    // 3. Wrist-forearm extension point (index 22) for bridal wrist cuff continuity
    final palmAxis = landmarks[0] - landmarks[9];
    final forearmPoint = landmarks[0] + palmAxis * 0.32;
    vertices.add(
      HandMeshVertex(
        position: forearmPoint,
        u: 0.50,
        v: 0.96,
        edgeFalloff: 0.45,
      ),
    );

    return vertices;
  }
}
