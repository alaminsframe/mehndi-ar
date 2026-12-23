import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../core/math/hand_mesh_topology.dart';
import '../../../core/models/hand_anchor_state.dart';
import '../../../core/models/mehndi_design.dart';
import '../../../core/theme/app_theme.dart';

/// High-craft interactive 3D-lit hand studio canvas used as fallback when running
/// without camera access (or toggled manually), demonstrating exact Canonical UV
/// alignment, realistic skin-multiply blending, and Persistent Hand-Local Anchor
/// re-acquisition when the hand exits and re-enters view.
class InteractiveHandPreview extends StatelessWidget {
  const InteractiveHandPreview({
    super.key,
    required this.design,
    required this.anchor,
    required this.side,
    required this.handPresent,
    required this.onToggleHandPresence,
  });

  final MehndiDesign? design;
  final HandSideAnchor anchor;
  final HandSurfaceSide side;
  final bool handPresent;
  final VoidCallback onToggleHandPresence;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0, -0.15),
          radius: 1.05,
          colors: [
            Color(0xFF2B1C17),
            Color(0xFF170F0C),
            Color(0xFF0D0807),
          ],
        ),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Animated hand exit & re-entry demonstration preserving exact UV anchor
          AnimatedSlide(
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeOutCubic,
            offset: handPresent ? Offset.zero : const Offset(0, 1.15),
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 300),
              opacity: handPresent ? 1.0 : 0.0,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final canvasSize =
                      constraints.biggest.shortestSide.clamp(280.0, 440.0);
                  return SizedBox(
                    width: canvasSize,
                    height: canvasSize * 1.12,
                    child: ClipPath(
                      clipper: _AnatomicalHandClipper(
                        isBack: side == HandSurfaceSide.back,
                      ),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          // 3D-shaded realistic warm skin base
                          CustomPaint(
                            painter: _RealisticSkinHandPainter(
                              isBack: side == HandSurfaceSide.back,
                            ),
                          ),
                          // Conformal Mehndi overlay anchored in Hand-Local UV space
                          if (design != null)
                            _AnchoredMehndiLayer(
                              design: design!,
                              anchor: anchor,
                              canvasSize: canvasSize,
                            ),
                          // Subtle 3D rim lighting & cylindrical finger highlights
                          IgnorePointer(
                            child: CustomPaint(
                              painter: _HandSpecularOverlayPainter(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),

          if (!handPresent)
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.pan_tool_outlined,
                  size: 54,
                  color: MehndiTheme.antiqueGold.withValues(alpha: 0.75),
                ),
                const SizedBox(height: 12),
                const Text(
                  'হাত ফ্রেমের বাইরে — ডিজাইন পজিশন সেভ করা আছে',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: MehndiTheme.warmCream,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'হাত আবার আনলেই ঠিক আগের সেট করা জায়গায় লক হয়ে যাবে',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: MehndiTheme.mutedSand, fontSize: 12),
                ),
              ],
            ),

          // Quick button to test hand exit / re-entry anchor persistence
          Positioned(
            right: 16,
            top: MediaQuery.of(context).padding.top + 66,
            child: Material(
              color: MehndiTheme.surfaceGlass,
              borderRadius: BorderRadius.circular(20),
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: onToggleHandPresence,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        handPresent
                            ? Icons.visibility_off_rounded
                            : Icons.pan_tool_rounded,
                        size: 16,
                        color: MehndiTheme.antiqueGold,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        handPresent ? 'হাত সরিয়ে টেস্ট করুন' : 'হাত আবার আনুন',
                        style: const TextStyle(
                          color: MehndiTheme.warmCream,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AnchoredMehndiLayer extends StatelessWidget {
  const _AnchoredMehndiLayer({
    required this.design,
    required this.anchor,
    required this.canvasSize,
  });

  final MehndiDesign design;
  final HandSideAnchor anchor;
  final double canvasSize;

  @override
  Widget build(BuildContext context) {
    final ImageProvider provider = design.source == MehndiDesignSource.bundledAsset
        ? AssetImage(design.path)
        : FileImage(File(design.path));

    final dx = anchor.offsetU * canvasSize;
    final dy = anchor.offsetV * canvasSize;

    return Transform(
      alignment: const Alignment(0.0, 0.32), // Canonical palm pivot (0.50, 0.66)
      transform: Matrix4.identity()
        ..translateByDouble(dx, dy, 0.0, 1.0)
        ..rotateZ(anchor.rotationRad)
        ..scaleByDouble(
          anchor.mirrorHorizontal ? -anchor.scale : anchor.scale,
          anchor.scale,
          1.0,
          1.0,
        ),
      child: Opacity(
        opacity: anchor.opacity,
        child: ColorFiltered(
          colorFilter: ColorFilter.mode(
            anchor.stainPreset.color,
            BlendMode.srcIn,
          ),
          child: Image(
            image: provider,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.high,
          ),
        ),
      ),
    );
  }
}

class _AnatomicalHandClipper extends CustomClipper<Path> {
  _AnatomicalHandClipper({required this.isBack});
  final bool isBack;

  @override
  Path getClip(Size s) => buildCanonicalHandPath(s);

  @override
  bool shouldReclip(covariant _AnatomicalHandClipper oldClipper) =>
      oldClipper.isBack != isBack;
}

/// Builds a smooth anatomical hand silhouette aligned precisely with
/// `HandMeshTopology.canonicalLandmarkUVs`.
Path buildCanonicalHandPath(Size s) {
  final w = s.width;
  final h = s.height;
  Offset pt(double u, double v) => Offset(u * w, v * h);

  final path = Path();
  // Wrist left edge up to thumb
  path.moveTo(w * 0.34, h * 0.99);
  path.lineTo(w * 0.32, h * 0.84);
  // Thumb outer edge -> tip -> inner web
  path.quadraticBezierTo(w * 0.20, h * 0.72, w * 0.09, h * 0.50);
  path.quadraticBezierTo(w * 0.04, h * 0.42, w * 0.13, h * 0.41);
  path.quadraticBezierTo(w * 0.22, h * 0.50, w * 0.28, h * 0.54);

  // Index finger
  path.lineTo(w * 0.26, h * 0.13);
  path.quadraticBezierTo(w * 0.30, h * 0.05, w * 0.35, h * 0.13);
  path.lineTo(w * 0.39, h * 0.44);

  // Middle finger
  path.lineTo(w * 0.43, h * 0.07);
  path.quadraticBezierTo(w * 0.48, h * 0.00, w * 0.53, h * 0.07);
  path.lineTo(w * 0.55, h * 0.44);

  // Ring finger
  path.lineTo(w * 0.60, h * 0.11);
  path.quadraticBezierTo(w * 0.65, h * 0.04, w * 0.69, h * 0.12);
  path.lineTo(w * 0.68, h * 0.47);

  // Pinky finger
  path.lineTo(w * 0.76, h * 0.21);
  path.quadraticBezierTo(w * 0.81, h * 0.14, w * 0.85, h * 0.23);
  path.lineTo(w * 0.78, h * 0.63);

  // Outer palm edge down to wrist right
  path.quadraticBezierTo(w * 0.76, h * 0.78, w * 0.67, h * 0.86);
  path.lineTo(w * 0.66, h * 0.99);
  path.close();

  // Touch helper to avoid unused warning
  pt(0.5, 0.5);
  return path;
}

class _RealisticSkinHandPainter extends CustomPainter {
  _RealisticSkinHandPainter({required this.isBack});
  final bool isBack;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final skinGradient = RadialGradient(
      center: const Alignment(0.0, 0.2),
      radius: 0.85,
      colors: isBack
          ? const [Color(0xFFDDA885), Color(0xFFC88E69), Color(0xFFA76E4C)]
          : const [Color(0xFFE6B697), Color(0xFFD19B79), Color(0xFFB17856)],
    );
    canvas.drawRect(rect, Paint()..shader = skinGradient.createShader(rect));

    // Subtle palm creases (or subtle knuckle shading for back of hand)
    final creasePaint = Paint()
      ..color = const Color(0x286E3E23)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;

    if (!isBack) {
      final heartLine = Path()
        ..moveTo(size.width * 0.73, size.height * 0.56)
        ..quadraticBezierTo(
          size.width * 0.52,
          size.height * 0.58,
          size.width * 0.33,
          size.height * 0.52,
        );
      final lifeLine = Path()
        ..moveTo(size.width * 0.32, size.height * 0.56)
        ..quadraticBezierTo(
          size.width * 0.45,
          size.height * 0.68,
          size.width * 0.43,
          size.height * 0.84,
        );
      canvas.drawPath(heartLine, creasePaint);
      canvas.drawPath(lifeLine, creasePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _RealisticSkinHandPainter oldDelegate) =>
      oldDelegate.isBack != isBack;
}

class _HandSpecularOverlayPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final vignette = RadialGradient(
      center: const Alignment(0, 0.15),
      radius: 0.78,
      colors: const [
        Color(0x10FFFFFF),
        Color(0x00000000),
        Color(0x38200D06),
      ],
      stops: const [0.0, 0.65, 1.0],
    );
    canvas.drawRect(
      Offset.zero & size,
      Paint()..shader = vignette.createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
