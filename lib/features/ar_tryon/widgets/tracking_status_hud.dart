import 'package:material_ui/material_ui.dart';

import '../../../core/math/hand_mesh_topology.dart';
import '../../../core/models/tracking_telemetry.dart';
import '../../../core/theme/app_theme.dart';

class TrackingStatusHud extends StatelessWidget {
  const TrackingStatusHud({
    super.key,
    required this.telemetry,
    required this.isAnchorLocked,
    required this.displayedSide,
  });

  final TrackingTelemetry telemetry;
  final bool isAnchorLocked;
  final HandSurfaceSide displayedSide;

  @override
  Widget build(BuildContext context) {
    final (Color dotColor, String label) = _resolveStatus();

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: MehndiTheme.surfaceGlass,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: dotColor.withValues(alpha: 0.45),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: dotColor.withValues(alpha: 0.65),
                  blurRadius: 6,
                ),
              ],
            ),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: MehndiTheme.warmCream,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (isAnchorLocked) ...[
            const SizedBox(width: 5),
            const Icon(
              Icons.lock_rounded,
              size: 12,
              color: MehndiTheme.antiqueGold,
            ),
          ],
        ],
      ),
    );
  }

  (Color, String) _resolveStatus() {
    final sideText = displayedSide == HandSurfaceSide.palm ? 'তালু' : 'পিঠ';

    if (telemetry.trackerStatus == 'error') {
      return (
        Colors.redAccent,
        'এরর: ${telemetry.trackerError ?? 'মডেল লোড হয়নি'}',
      );
    }
    if (telemetry.trackerStatus == 'loading') {
      return (MehndiTheme.antiqueGold, 'মডেল লোড হচ্ছে...');
    }

    switch (telemetry.phase) {
      case TrackingPhase.tracking:
        final fpsPart = telemetry.fps > 1 ? ' • ${telemetry.fps.round()} FPS' : '';
        return (MehndiTheme.successJade, 'হাত লকড • $sideText$fpsPart');
      case TrackingPhase.anchorPreservedOutOfFrame:
        return (MehndiTheme.antiqueGold, 'পজিশন সেভ আছে');
      case TrackingPhase.searching:
      case TrackingPhase.studioPreview:
        return (Colors.orangeAccent, 'হাত ফ্রেমে ধরুন');
    }
  }
}
