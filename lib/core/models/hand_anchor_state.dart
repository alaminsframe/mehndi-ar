import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../math/hand_mesh_topology.dart';

/// Realistic Henna stain presets applied inside the GPU skin-blending shader.
enum HennaStainPreset {
  deepMaroon('গাঢ় খয়েরি', Color(0xFF4A130B), 0.92),
  bridalDark('ব্রাইডাল ডার্ক', Color(0xFF2E0B07), 0.96),
  freshRed('তাজা লালচে', Color(0xFF7D2312), 0.88),
  organicBrown('ন্যাচারাল ব্রাউন', Color(0xFF5D2712), 0.86),
  blackHenna('ব্ল্যাক হেনা', Color(0xFF1A1412), 0.94),
  whiteHenna('হোয়াইট হেনা', Color(0xFFF3ECE4), 0.85);

  const HennaStainPreset(this.labelBn, this.color, this.defaultOpacity);
  final String labelBn;
  final Color color;
  final double defaultOpacity;

  bool get isLightInk => this == HennaStainPreset.whiteHenna;
}

/// Persistent Hand-Local UV Anchor configuration for ONE side of the hand
/// (Palm or Back of Hand).
///
/// Stored strictly in canonical Hand-Local UV space so that when the hand leaves
/// the camera frame and returns later, the design re-locks to the exact same
/// position, scale, rotation, and stain intensity on the user's hand.
@immutable
class HandSideAnchor {
  const HandSideAnchor({
    required this.designId,
    this.offsetU = 0.0,
    this.offsetV = 0.0,
    this.scale = 1.0,
    this.rotationRad = 0.0,
    this.opacity = 0.90,
    this.skinBlendStrength = 0.85,
    this.stainPreset = HennaStainPreset.deepMaroon,
    this.mirrorHorizontal = false,
  });

  final String? designId;
  final double offsetU;
  final double offsetV;
  final double scale;
  final double rotationRad;
  final double opacity;
  final double skinBlendStrength;
  final HennaStainPreset stainPreset;
  final bool mirrorHorizontal;

  bool get hasDesign => designId != null && designId!.isNotEmpty;

  HandSideAnchor copyWith({
    String? designId,
    bool clearDesign = false,
    double? offsetU,
    double? offsetV,
    double? scale,
    double? rotationRad,
    double? opacity,
    double? skinBlendStrength,
    HennaStainPreset? stainPreset,
    bool? mirrorHorizontal,
  }) {
    return HandSideAnchor(
      designId: clearDesign ? null : (designId ?? this.designId),
      offsetU: (offsetU ?? this.offsetU).clamp(-0.45, 0.45),
      offsetV: (offsetV ?? this.offsetV).clamp(-0.45, 0.45),
      scale: (scale ?? this.scale).clamp(0.45, 2.2),
      rotationRad: rotationRad ?? this.rotationRad,
      opacity: (opacity ?? this.opacity).clamp(0.15, 1.0),
      skinBlendStrength: (skinBlendStrength ?? this.skinBlendStrength).clamp(0.0, 1.0),
      stainPreset: stainPreset ?? this.stainPreset,
      mirrorHorizontal: mirrorHorizontal ?? this.mirrorHorizontal,
    );
  }

  /// Resets position/scale/rotation back to canonical fit while preserving design & stain.
  HandSideAnchor resetTransform() => copyWith(
        offsetU: 0.0,
        offsetV: 0.0,
        scale: 1.0,
        rotationRad: 0.0,
      );

  Map<String, dynamic> toNativeMap() => {
        'designId': designId ?? '',
        'offsetU': offsetU,
        'offsetV': offsetV,
        'scale': scale,
        'rotationRad': rotationRad,
        'opacity': opacity,
        'skinBlendStrength': skinBlendStrength,
        'stainR': (stainPreset.color.r * 255.0).round() / 255.0,
        'stainG': (stainPreset.color.g * 255.0).round() / 255.0,
        'stainB': (stainPreset.color.b * 255.0).round() / 255.0,
        'isLightInk': stainPreset.isLightInk,
        'mirrorHorizontal': mirrorHorizontal,
      };

  Map<String, dynamic> toJson() => {
        'designId': designId,
        'offsetU': offsetU,
        'offsetV': offsetV,
        'scale': scale,
        'rotationRad': rotationRad,
        'opacity': opacity,
        'skinBlendStrength': skinBlendStrength,
        'stainPreset': stainPreset.name,
        'mirrorHorizontal': mirrorHorizontal,
      };

  factory HandSideAnchor.fromJson(Map<String, dynamic> json) {
    return HandSideAnchor(
      designId: json['designId'] as String?,
      offsetU: (json['offsetU'] as num?)?.toDouble() ?? 0.0,
      offsetV: (json['offsetV'] as num?)?.toDouble() ?? 0.0,
      scale: (json['scale'] as num?)?.toDouble() ?? 1.0,
      rotationRad: (json['rotationRad'] as num?)?.toDouble() ?? 0.0,
      opacity: (json['opacity'] as num?)?.toDouble() ?? 0.90,
      skinBlendStrength: (json['skinBlendStrength'] as num?)?.toDouble() ?? 0.85,
      stainPreset: HennaStainPreset.values.firstWhere(
        (p) => p.name == json['stainPreset'],
        orElse: () => HennaStainPreset.deepMaroon,
      ),
      mirrorHorizontal: (json['mirrorHorizontal'] as bool?) ?? false,
    );
  }
}

/// Complete Persistent Anchor Session supporting independent designs on both
/// Palm and Back of Hand, plus anchor-lock behavior across hand exit/re-entry.
@immutable
class HandAnchorSession {
  const HandAnchorSession({
    required this.palmAnchor,
    required this.backAnchor,
    this.activeEditSide = HandSurfaceSide.palm,
    this.isAnchorLocked = true,
    this.autoDetectSide = true,
  });

  final HandSideAnchor palmAnchor;
  final HandSideAnchor backAnchor;
  final HandSurfaceSide activeEditSide;
  /// When locked, accidental drag/pinch gestures won't move the anchored Mehndi.
  final bool isAnchorLocked;
  /// Automatically switches displayed Mehndi when user flips between Palm and Back.
  final bool autoDetectSide;

  HandSideAnchor anchorFor(HandSurfaceSide side) =>
      side == HandSurfaceSide.palm ? palmAnchor : backAnchor;

  HandSideAnchor get currentAnchor => anchorFor(activeEditSide);

  HandAnchorSession updateAnchor(HandSurfaceSide side, HandSideAnchor anchor) {
    return side == HandSurfaceSide.palm
        ? copyWith(palmAnchor: anchor)
        : copyWith(backAnchor: anchor);
  }

  HandAnchorSession copyWith({
    HandSideAnchor? palmAnchor,
    HandSideAnchor? backAnchor,
    HandSurfaceSide? activeEditSide,
    bool? isAnchorLocked,
    bool? autoDetectSide,
  }) {
    return HandAnchorSession(
      palmAnchor: palmAnchor ?? this.palmAnchor,
      backAnchor: backAnchor ?? this.backAnchor,
      activeEditSide: activeEditSide ?? this.activeEditSide,
      isAnchorLocked: isAnchorLocked ?? this.isAnchorLocked,
      autoDetectSide: autoDetectSide ?? this.autoDetectSide,
    );
  }

  Map<String, dynamic> toJson() => {
        'palmAnchor': palmAnchor.toJson(),
        'backAnchor': backAnchor.toJson(),
        'activeEditSide': activeEditSide.id,
        'isAnchorLocked': isAnchorLocked,
        'autoDetectSide': autoDetectSide,
      };

  factory HandAnchorSession.fromJson(Map<String, dynamic> json) {
    return HandAnchorSession(
      palmAnchor: HandSideAnchor.fromJson(
        Map<String, dynamic>.from(json['palmAnchor'] as Map),
      ),
      backAnchor: HandSideAnchor.fromJson(
        Map<String, dynamic>.from(json['backAnchor'] as Map),
      ),
      activeEditSide: HandSurfaceSide.fromId(json['activeEditSide'] as String?),
      isAnchorLocked: (json['isAnchorLocked'] as bool?) ?? true,
      autoDetectSide: (json['autoDetectSide'] as bool?) ?? true,
    );
  }

  static const HandAnchorSession initial = HandAnchorSession(
    palmAnchor: HandSideAnchor(designId: 'royal_mandala'),
    backAnchor: HandSideAnchor(designId: 'floral_backhand'),
    activeEditSide: HandSurfaceSide.palm,
    isAnchorLocked: false,
    autoDetectSide: true,
  );
}
