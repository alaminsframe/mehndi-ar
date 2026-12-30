import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../core/models/mehndi_design.dart';
import '../../../core/theme/app_theme.dart';

class DesignCarousel extends StatelessWidget {
  const DesignCarousel({
    super.key,
    required this.designs,
    required this.selectedDesignId,
    required this.selectedCategory,
    required this.onSelectCategory,
    required this.onSelectDesign,
    required this.onUploadTap,
    required this.onDeleteCustom,
  });

  final List<MehndiDesign> designs;
  final String? selectedDesignId;
  final MehndiCategory selectedCategory;
  final ValueChanged<MehndiCategory> onSelectCategory;
  final ValueChanged<MehndiDesign> onSelectDesign;
  final VoidCallback onUploadTap;
  final ValueChanged<MehndiDesign> onDeleteCustom;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Category filter pills
        SizedBox(
          height: 32,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: MehndiCategory.values.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              final cat = MehndiCategory.values[index];
              final selected = cat == selectedCategory;
              return GestureDetector(
                onTap: () => onSelectCategory(cat),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(
                    color: selected
                        ? MehndiTheme.antiqueGold
                        : Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Center(
                    child: Text(
                      cat.labelBn,
                      style: TextStyle(
                        color: selected
                            ? MehndiTheme.bgObsidian
                            : MehndiTheme.warmCream,
                        fontSize: 12,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 12),

        // Horizontal Design Cards + Leading "Upload Image -> 3D" Card
        SizedBox(
          height: 94,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: designs.length + 1,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              if (index == 0) {
                return _Upload3DCard(onTap: onUploadTap);
              }
              final design = designs[index - 1];
              final isSelected = design.id == selectedDesignId;
              return _DesignThumbnailCard(
                design: design,
                isSelected: isSelected,
                onTap: () => onSelectDesign(design),
                onLongPress: design.isCustom
                    ? () => onDeleteCustom(design)
                    : null,
              );
            },
          ),
        ),
      ],
    );
  }
}

class _Upload3DCard extends StatelessWidget {
  const _Upload3DCard({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 78,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF4A1D12), Color(0xFF2B110B)],
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: MehndiTheme.antiqueGold.withValues(alpha: 0.75),
            width: 1.4,
          ),
        ),
        child: const Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.add_photo_alternate_rounded,
              color: MehndiTheme.antiqueGold,
              size: 28,
            ),
            SizedBox(height: 5),
            Text(
              'ছবি দিন\n(অটো 3D)',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: MehndiTheme.warmCream,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DesignThumbnailCard extends StatelessWidget {
  const _DesignThumbnailCard({
    required this.design,
    required this.isSelected,
    required this.onTap,
    this.onLongPress,
  });

  final MehndiDesign design;
  final bool isSelected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final ImageProvider provider = switch (design.source) {
      MehndiDesignSource.bundledAsset => AssetImage(design.path),
      MehndiDesignSource.remoteCdn => NetworkImage(design.path),
      MehndiDesignSource.localConvertedFile => FileImage(File(design.path)),
    };

    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: 78,
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: isSelected
              ? MehndiTheme.antiqueGold.withValues(alpha: 0.22)
              : const Color(0xFF281B17),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: isSelected
                ? MehndiTheme.antiqueGold
                : Colors.white.withValues(alpha: 0.12),
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Column(
          children: [
            Expanded(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: const Color(0xFFE6C8B0),
                  borderRadius: BorderRadius.circular(12),
                ),
                padding: const EdgeInsets.all(4),
                child: Image(
                  image: provider,
                  fit: BoxFit.contain,
                ),
              ),
            ),
            const SizedBox(height: 5),
            Text(
              design.nameBn,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: isSelected
                    ? MehndiTheme.antiqueGold
                    : MehndiTheme.warmCream,
                fontSize: 10.5,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
