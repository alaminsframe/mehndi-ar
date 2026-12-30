import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../core/math/hand_mesh_topology.dart';
import '../../../core/models/hand_anchor_state.dart';
import '../../../core/models/mehndi_design.dart';

/// Luxury 3D-lit Hand Studio Preview Card used in Stage 1 (Design Studio Home)
/// so users can clearly inspect designs, stain colors, and Palm/Back placement
/// before tapping the bottom Camera button for live 3D AR try-on.
class InteractiveHandPreview extends StatelessWidget {
  const InteractiveHandPreview({
    super.key,
    required this.design,
    required this.anchor,
    required this.side,
  });

  final MehndiDesign? design;
  final HandSideAnchor anchor;
  final HandSurfaceSide side;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxH = constraints.maxHeight.isFinite ? constraints.maxHeight : 320.0;
        final maxW = constraints.maxWidth.isFinite ? constraints.maxWidth : 300.0;
        final canvasHeight = (maxH * 0.92).clamp(180.0, 340.0);
        final canvasWidth = (canvasHeight / 1.12).clamp(160.0, maxW * 0.92);

        return Center(
          child: SizedBox(
            width: canvasWidth,
            height: canvasHeight,
            child: ClipPath(
              clipper: _AnatomicalHandClipper(
                isBack: side == HandSurfaceSide.back,
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CustomPaint(
                    painter: _RealisticSkinHandPainter(
                      isBack: side == HandSurfaceSide.back,
                    ),
                  ),
                  if (design != null)
                    _AnchoredMehndiLayer(
                      design: design!,
                      anchor: anchor,
                      canvasSize: canvasWidth,
                    ),
                  IgnorePointer(
                    child: CustomPaint(
                      painter: _HandSpecularOverlayPainter(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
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
    final ImageProvider provider = switch (design.source) {
      MehndiDesignSource.bundledAsset => AssetImage(design.path),
      MehndiDesignSource.remoteCdn => NetworkImage(design.path),
      MehndiDesignSource.localConvertedFile => FileImage(File(design.path)),
    };

    final dx = anchor.offsetU * canvasSize;
    final dy = anchor.offsetV * canvasSize;

    return Transform(
      alignment: const Alignment(0.0, 0.32),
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

  final path = Path();
  path.moveTo(w * 0.34, h * 0.99);
  path.lineTo(w * 0.32, h * 0.84);
  path.quadraticBezierTo(w * 0.20, h * 0.72, w * 0.09, h * 0.50);
  path.quadraticBezierTo(w * 0.04, h * 0.42, w * 0.13, h * 0.41);
  path.quadraticBezierTo(w * 0.22, h * 0.50, w * 0.28, h * 0.54);

  path.lineTo(w * 0.26, h * 0.13);
  path.quadraticBezierTo(w * 0.30, h * 0.05, w * 0.35, h * 0.13);
  path.lineTo(w * 0.39, h * 0.44);

  path.lineTo(w * 0.43, h * 0.07);
  path.quadraticBezierTo(w * 0.48, h * 0.00, w * 0.53, h * 0.07);
  path.lineTo(w * 0.55, h * 0.44);

  path.lineTo(w * 0.60, h * 0.11);
  path.quadraticBezierTo(w * 0.65, h * 0.04, w * 0.69, h * 0.12);
  path.lineTo(w * 0.68, h * 0.47);

  path.lineTo(w * 0.76, h * 0.21);
  path.quadraticBezierTo(w * 0.81, h * 0.14, w * 0.85, h * 0.23);
  path.lineTo(w * 0.78, h * 0.63);

  path.quadraticBezierTo(w * 0.76, h * 0.78, w * 0.67, h * 0.86);
  path.lineTo(w * 0.66, h * 0.99);
  path.close();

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

    if (!isBack) {
      final creasePaint = Paint()
        ..color = const Color(0x286E3E23)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round;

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
        Color(0x14FFFFFF),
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
