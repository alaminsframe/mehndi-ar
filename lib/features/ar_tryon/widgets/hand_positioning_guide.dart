import 'package:material_ui/material_ui.dart';

import '../../../core/models/tracking_telemetry.dart';
import '../../../core/theme/app_theme.dart';
import 'interactive_hand_preview.dart';

/// Research-backed AR Onboarding & Spatial Guidance overlay (Flow Theory):
/// Displays a calm, breathing translucent hand silhouette in the center of the
/// live camera while searching for the user's hand, then dissolves smoothly
/// the millisecond 3D hand tracking locks on.
class HandPositioningGuide extends StatefulWidget {
  const HandPositioningGuide({
    super.key,
    required this.telemetry,
  });

  final TrackingTelemetry telemetry;

  @override
  State<HandPositioningGuide> createState() => _HandPositioningGuideState();
}

class _HandPositioningGuideState extends State<HandPositioningGuide>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isVisible = widget.telemetry.phase != TrackingPhase.tracking;
    final isPreserved =
        widget.telemetry.phase == TrackingPhase.anchorPreservedOutOfFrame;

    return IgnorePointer(
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOut,
        opacity: isVisible ? 1.0 : 0.0,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedBuilder(
                animation: _pulse,
                builder: (context, _) {
                  final glow = 0.28 + _pulse.value * 0.34;
                  return CustomPaint(
                    size: const Size(210, 250),
                    painter: _HandOutlineGuidePainter(
                      strokeColor: MehndiTheme.antiqueGold.withValues(alpha: glow),
                    ),
                  );
                },
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.58),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: MehndiTheme.antiqueGold.withValues(alpha: 0.35),
                  ),
                ),
                child: Text(
                  widget.telemetry.trackerStatus == 'loading'
                      ? '৩ডি হ্যান্ড মডেল প্রস্তুত হচ্ছে...'
                      : (isPreserved
                          ? 'পজিশন সেভ আছে — হাত সামনে আনলেই বসে যাবে'
                          : 'আপনার হাতটি ফ্রেমের ভেতর মেলে ধরুন'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: MehndiTheme.warmCream,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HandOutlineGuidePainter extends CustomPainter {
  _HandOutlineGuidePainter({required this.strokeColor});
  final Color strokeColor;

  @override
  void paint(Canvas canvas, Size size) {
    final path = buildCanonicalHandPath(size);
    final fillPaint = Paint()
      ..color = strokeColor.withValues(alpha: 0.06)
      ..style = PaintingStyle.fill;
    final strokePaint = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    canvas.drawPath(path, fillPaint);
    canvas.drawPath(path, strokePaint);
  }

  @override
  bool shouldRepaint(covariant _HandOutlineGuidePainter oldDelegate) =>
      oldDelegate.strokeColor != strokeColor;
}
