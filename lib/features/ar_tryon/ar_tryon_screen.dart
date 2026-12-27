import 'package:material_ui/material_ui.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/math/hand_mesh_topology.dart';
import '../../core/models/mehndi_design.dart';
import '../../core/theme/app_theme.dart';
import '../image_converter/custom_design_sheet.dart';
import 'ar_tryon_controller.dart';
import 'widgets/adjustment_drawer.dart';
import 'widgets/design_carousel.dart';
import 'widgets/interactive_hand_preview.dart';
import 'widgets/tracking_status_hud.dart';

class ArTryOnScreen extends StatefulWidget {
  const ArTryOnScreen({super.key, this.controller});
  final ArTryOnController? controller;

  @override
  State<ArTryOnScreen> createState() => _ArTryOnScreenState();
}

class _ArTryOnScreenState extends State<ArTryOnScreen> {
  late final ArTryOnController _controller;
  late final bool _ownsController;
  final ImagePicker _picker = ImagePicker();

  double _lastScale = 1.0;
  double _lastRotation = 0.0;
  Offset? _lastFocalPoint;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? ArTryOnController();
    _controller.initialize();
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  void _onScaleStart(ScaleStartDetails details) {
    _lastScale = 1.0;
    _lastRotation = 0.0;
    _lastFocalPoint = details.focalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails details, Size viewportSize) {
    if (_controller.anchorSession.isAnchorLocked) return;
    final prevFocal = _lastFocalPoint ?? details.focalPoint;
    final delta = details.focalPoint - prevFocal;
    _lastFocalPoint = details.focalPoint;

    final scaleDelta = _lastScale > 0 ? (details.scale / _lastScale) : 1.0;
    _lastScale = details.scale;

    final rotDelta = details.rotation - _lastRotation;
    _lastRotation = details.rotation;

    final refDim = viewportSize.shortestSide.clamp(240.0, 900.0);
    _controller.applyGestureDelta(
      deltaU: delta.dx / refDim,
      deltaV: delta.dy / refDim,
      scaleFactor: scaleDelta.clamp(0.85, 1.15),
      deltaRotationRad: rotDelta,
    );
  }

  Future<void> _handleUploadImage() async {
    try {
      final picked = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1600,
        maxHeight: 1600,
      );
      if (picked == null || !mounted) return;
      final bytes = await picked.readAsBytes();
      if (!mounted) return;

      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => CustomDesignConverterSheet(
          sourceBytes: bytes,
          onApplyConverted: (pngBytes, nameBn) async {
            await _controller.addAndApplyCustomDesign(
              convertedPngBytes: pngBytes,
              displayNameBn: nameBn,
            );
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('"$nameBn" ৩ডি মেহেদি হিসেবে হাতে সেট হয়েছে!'),
              ),
            );
          },
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('ছবি লোড করা যায়নি: $e')),
      );
    }
  }

  Future<void> _handleCaptureSnapshot() async {
    final path = await _controller.captureAndSaveSnapshot();
    if (!mounted) return;
    if (path != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('ছবি সেভ হয়েছে!'),
          duration: Duration(seconds: 2),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('লাইভ ক্যামেরা মোডে ফটো ক্যাপচার কাজ করবে।'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _confirmDeleteCustom(MehndiDesign design) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: MehndiTheme.surfaceCard,
        title: const Text('ডিজাইন মুছবেন?'),
        content: Text('"${design.nameBn}" আপনার তালিকা থেকে মুছে ফেলা হবে।'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('না'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: MehndiTheme.hennaPrimary,
            ),
            child: const Text('মুছে ফেলুন'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _controller.deleteCustomDesign(design);
    }
  }

  void _openAdjustmentDrawer() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => AdjustmentDrawerSheet(controller: _controller),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final session = _controller.anchorSession;
        final side = _controller.displayedSide;
        final isStudio = _controller.isStudioPreviewMode;
        final nativeInfo = _controller.nativeSession;

        return Scaffold(
          backgroundColor: MehndiTheme.bgObsidian,
          body: LayoutBuilder(
            builder: (context, constraints) {
              return Stack(
                fit: StackFit.expand,
                children: [
                  // 1. Fullscreen Zero-Copy Native AR Texture OR Interactive 3D Studio Preview
                  GestureDetector(
                    onScaleStart: _onScaleStart,
                    onScaleUpdate: (d) =>
                        _onScaleUpdate(d, constraints.biggest),
                    child: isStudio || nativeInfo == null
                        ? InteractiveHandPreview(
                            design: _controller.activeDesign,
                            anchor: _controller.activeAnchor,
                            side: side,
                            handPresent: _controller.studioHandPresent,
                            onToggleHandPresence:
                                _controller.toggleStudioHandPresence,
                          )
                        : FittedBox(
                            fit: BoxFit.cover,
                            clipBehavior: Clip.hardEdge,
                            child: SizedBox(
                              width: nativeInfo.previewWidth.toDouble(),
                              height: nativeInfo.previewHeight.toDouble(),
                              child: Texture(textureId: nativeInfo.textureId),
                            ),
                          ),
                  ),

                  // Subtle top/bottom gradient scrims for legible controls
                  IgnorePointer(
                    child: Container(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0xAA000000),
                            Colors.transparent,
                            Colors.transparent,
                            Color(0xDD120C0A),
                          ],
                          stops: [0.0, 0.22, 0.62, 1.0],
                        ),
                      ),
                    ),
                  ),

                  // 2. Top HUD Bar
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: TrackingStatusHud(
                                  telemetry: _controller.telemetry,
                                  isStudioPreview: isStudio,
                                  studioHandPresent:
                                      _controller.studioHandPresent,
                                  isAnchorLocked: session.isAnchorLocked,
                                  displayedSide: side,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (!isStudio)
                              _GlassIconButton(
                                icon: Icons.cameraswitch_rounded,
                                tooltip: 'ক্যামেরা ফ্লিপ',
                                onTap: _controller.switchCamera,
                              ),
                            const SizedBox(width: 8),
                            _GlassIconButton(
                              icon: isStudio
                                  ? Icons.videocam_rounded
                                  : Icons.pan_tool_alt_rounded,
                              tooltip: isStudio
                                  ? 'লাইভ ক্যামেরা'
                                  : '৩ডি স্টুডিও প্রিভিউ',
                              onTap: () {
                                if (isStudio && nativeInfo == null) {
                                  _controller.retryCameraPermission();
                                } else {
                                  _controller.toggleStudioPreview();
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  // 2b. Clear Action Banner if Live Camera didn't start (permission or device error)
                  if (!_controller.isInitializing && nativeInfo == null)
                    Positioned(
                      top: MediaQuery.of(context).padding.top + 64,
                      left: 16,
                      right: 16,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: MehndiTheme.surfaceGlass,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: MehndiTheme.antiqueGold.withValues(alpha: 0.55),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.videocam_off_rounded,
                              color: MehndiTheme.antiqueGold,
                              size: 20,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                _controller.cameraErrorMessage ??
                                    (_controller.cameraPermanentlyDenied
                                        ? 'লাইভ ৩ডি ক্যামেরা চালাতে সেটিংস থেকে Camera অনুমতি দিন।'
                                        : 'লাইভ ৩ডি ক্যামেরা চালাতে ক্যামেরা অনুমতি দিন।'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: MehndiTheme.warmCream,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: _controller.retryCameraPermission,
                              style: FilledButton.styleFrom(
                                backgroundColor: MehndiTheme.antiqueGold,
                                foregroundColor: MehndiTheme.bgObsidian,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: Text(
                                _controller.cameraPermanentlyDenied
                                    ? 'সেটিংস'
                                    : 'চালু করুন',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                  // 3. Palm / Back Switcher + Persistent Anchor Lock Pill
                  Positioned(
                    left: 16,
                    bottom: 248,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _SideTogglePill(
                          activeSide: side,
                          onSelect: _controller.setActiveEditSide,
                        ),
                        const SizedBox(height: 8),
                        _AnchorLockPill(
                          isLocked: session.isAnchorLocked,
                          onToggle: _controller.toggleAnchorLock,
                        ),
                      ],
                    ),
                  ),

                  // 4. Bottom Design Carousel & Action Dock
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            DesignCarousel(
                              designs: _controller.filteredDesigns,
                              selectedDesignId:
                                  _controller.activeAnchor.designId,
                              selectedCategory: _controller.selectedCategory,
                              onSelectCategory: _controller.setCategory,
                              onSelectDesign: _controller.selectDesign,
                              onUploadTap: _handleUploadImage,
                              onDeleteCustom: _confirmDeleteCustom,
                            ),
                            const SizedBox(height: 14),
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 24),
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  _DockActionButton(
                                    icon: Icons.tune_rounded,
                                    label: 'রঙ ও অ্যাডজাস্ট',
                                    onTap: _openAdjustmentDrawer,
                                  ),
                                  // Capture shutter button
                                  GestureDetector(
                                    onTap: _handleCaptureSnapshot,
                                    child: Container(
                                      width: 62,
                                      height: 62,
                                      padding: const EdgeInsets.all(4),
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: MehndiTheme.antiqueGold,
                                          width: 3,
                                        ),
                                      ),
                                      child: Container(
                                        decoration: const BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: MehndiTheme.warmCream,
                                        ),
                                        child: const Icon(
                                          Icons.camera_alt_rounded,
                                          color: MehndiTheme.bgObsidian,
                                          size: 26,
                                        ),
                                      ),
                                    ),
                                  ),
                                  _DockActionButton(
                                    icon: Icons.center_focus_strong_rounded,
                                    label: 'অটো ফিট',
                                    onTap: () {
                                      _controller.resetActiveAnchorTransform();
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        const SnackBar(
                                          content: Text(
                                            'ডিজাইন হাতের সাথে অটো-ফিট করা হয়েছে।',
                                          ),
                                          duration: Duration(seconds: 1),
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  if (_controller.isInitializing)
                    Container(
                      color: MehndiTheme.bgObsidian,
                      child: const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(
                              color: MehndiTheme.antiqueGold,
                            ),
                            SizedBox(height: 14),
                            Text(
                              '৩ডি মেহেদি ইঞ্জিন চালু হচ্ছে...',
                              style: TextStyle(color: MehndiTheme.warmCream),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}

class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: MehndiTheme.surfaceGlass,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Icon(icon, size: 20, color: MehndiTheme.warmCream),
          ),
        ),
      ),
    );
  }
}

class _SideTogglePill extends StatelessWidget {
  const _SideTogglePill({
    required this.activeSide,
    required this.onSelect,
  });

  final HandSurfaceSide activeSide;
  final ValueChanged<HandSurfaceSide> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: MehndiTheme.surfaceGlass,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _segment('তালু', HandSurfaceSide.palm),
          _segment('পিঠ', HandSurfaceSide.back),
        ],
      ),
    );
  }

  Widget _segment(String label, HandSurfaceSide side) {
    final selected = activeSide == side;
    return GestureDetector(
      onTap: () => onSelect(side),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? MehndiTheme.antiqueGold : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? MehndiTheme.bgObsidian : MehndiTheme.warmCream,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _AnchorLockPill extends StatelessWidget {
  const _AnchorLockPill({
    required this.isLocked,
    required this.onToggle,
  });

  final bool isLocked;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onToggle,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: isLocked
              ? MehndiTheme.antiqueGold.withValues(alpha: 0.24)
              : MehndiTheme.surfaceGlass,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: isLocked ? MehndiTheme.antiqueGold : Colors.white12,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isLocked ? Icons.lock_rounded : Icons.lock_open_rounded,
              size: 14,
              color:
                  isLocked ? MehndiTheme.antiqueGold : MehndiTheme.warmCream,
            ),
            const SizedBox(width: 6),
            Text(
              isLocked ? 'পজিশন লকড' : 'ড্র্যাগ/জুম চালু',
              style: TextStyle(
                color:
                    isLocked ? MehndiTheme.antiqueGold : MehndiTheme.warmCream,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DockActionButton extends StatelessWidget {
  const _DockActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: MehndiTheme.surfaceGlass,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white12),
            ),
            child: Icon(icon, color: MehndiTheme.warmCream, size: 20),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(
              color: MehndiTheme.mutedSand,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
