import 'package:material_ui/material_ui.dart';

import '../../../core/math/hand_mesh_topology.dart';
import '../../../core/models/hand_anchor_state.dart';
import '../../../core/theme/app_theme.dart';
import '../ar_tryon_controller.dart';

class AdjustmentDrawerSheet extends StatelessWidget {
  const AdjustmentDrawerSheet({super.key, required this.controller});
  final ArTryOnController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final session = controller.anchorSession;
        final anchor = controller.activeAnchor;
        final side = controller.displayedSide;

        return Container(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          decoration: const BoxDecoration(
            color: MehndiTheme.surfaceCard,
            borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
          ),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'মেহেদি কাস্টমাইজ (${side == HandSurfaceSide.palm ? 'তালু' : 'হাতের পিঠ'})',
                        style: const TextStyle(
                          color: MehndiTheme.warmCream,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      TextButton.icon(
                        onPressed: controller.resetActiveAnchorTransform,
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: const Text('রিসেট'),
                        style: TextButton.styleFrom(
                          foregroundColor: MehndiTheme.antiqueGold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // Henna Stain Color Presets
                  const Text(
                    'মেহেদির রঙ (Stain Preset)',
                    style: TextStyle(
                      color: MehndiTheme.mutedSand,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 62,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: HennaStainPreset.values.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (context, index) {
                        final preset = HennaStainPreset.values[index];
                        final selected = anchor.stainPreset == preset;
                        return GestureDetector(
                          onTap: () => controller.setStainPreset(preset),
                          child: Column(
                            children: [
                              Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  color: preset.color,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: selected
                                        ? MehndiTheme.antiqueGold
                                        : Colors.white24,
                                    width: selected ? 2.5 : 1,
                                  ),
                                ),
                                child: selected
                                    ? Icon(
                                        Icons.check_rounded,
                                        size: 18,
                                        color: preset.isLightInk
                                            ? MehndiTheme.bgObsidian
                                            : Colors.white,
                                      )
                                    : null,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                preset.labelBn,
                                style: TextStyle(
                                  color: selected
                                      ? MehndiTheme.antiqueGold
                                      : MehndiTheme.mutedSand,
                                  fontSize: 10,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),

                  const SizedBox(height: 14),
                  _LabeledSlider(
                    label: 'গাঢ়ত্ব (Opacity)',
                    value: anchor.opacity,
                    min: 0.25,
                    max: 1.0,
                    onChanged: controller.setOpacity,
                  ),
                  _LabeledSlider(
                    label: 'স্কিন ব্লেন্ডিং (রিয়ালিস্টিক ফিল)',
                    value: anchor.skinBlendStrength,
                    min: 0.2,
                    max: 1.0,
                    onChanged: controller.setSkinBlendStrength,
                  ),

                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          activeThumbColor: MehndiTheme.antiqueGold,
                          title: const Text(
                            'তালু / পিঠ অটো চিনবে',
                            style: TextStyle(
                              color: MehndiTheme.warmCream,
                              fontSize: 13,
                            ),
                          ),
                          value: session.autoDetectSide,
                          onChanged: controller.setAutoDetectSide,
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: controller.toggleMirrorHorizontal,
                        icon: const Icon(Icons.flip_rounded, size: 16),
                        label: const Text('ফ্লিপ'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: MehndiTheme.antiqueGold,
                          side: const BorderSide(color: Colors.white24),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ],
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

class _LabeledSlider extends StatelessWidget {
  const _LabeledSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: const TextStyle(
                color: MehndiTheme.mutedSand,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              '${(value * 100).round()}%',
              style: const TextStyle(
                color: MehndiTheme.antiqueGold,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
