import 'dart:io';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/math/hand_mesh_topology.dart';
import '../../core/models/hand_anchor_state.dart';
import '../../core/models/mehndi_design.dart';
import '../../core/theme/app_theme.dart';
import '../image_converter/custom_design_sheet.dart';
import 'ar_tryon_controller.dart';
import 'widgets/adjustment_drawer.dart';
import 'widgets/design_carousel.dart';
import 'widgets/hand_positioning_guide.dart';
import 'widgets/interactive_hand_preview.dart';
import 'widgets/tracking_status_hud.dart';

/// Professional 2-Stage AR Virtual Try-On experience:
///  - Stage 1 (Design Studio): Select a Mehndi design (or upload any image to
///    auto-convert to 3D), preview stain presets & Palm/Back fit, then tap the
///    primary bottom Camera button ("ক্যামেরায় হাতে দেখুন").
///  - Stage 2 (Live 3D AR Camera): Uncluttered fullscreen CameraX + MediaPipe +
///    OpenGL VBO live try-on with animated hand guide, direct pinch/drag/rotate
///    anchoring, quick design switcher, and clearly labeled photo capture.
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
                content: Text('"$nameBn" ৩ডি মেহেদি হিসেবে প্রস্তুত!'),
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
          content: Text('হাতের ছবি সেভ করা হয়েছে!'),
          duration: Duration(seconds: 2),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('ছবি তোলা যায়নি, আরেকবার চেষ্টা করুন।'),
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
        if (_controller.isInitializing) {
          return const Scaffold(
            backgroundColor: MehndiTheme.bgObsidian,
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(color: MehndiTheme.antiqueGold),
                  SizedBox(height: 14),
                  Text(
                    'মেহেদি AR প্রস্তুত হচ্ছে...',
                    style: TextStyle(color: MehndiTheme.warmCream),
                  ),
                ],
              ),
            ),
          );
        }

        return PopScope(
          canPop: !_controller.isCameraActive,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _controller.isCameraActive) {
              _controller.closeLiveCamera();
            }
          },
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 260),
            child: _controller.isCameraActive
                ? _buildLiveArCameraStage(context)
                : _buildDesignStudioStage(context),
          ),
        );
      },
    );
  }

  // =========================================================================
  // STAGE 1: LUXURY DESIGN STUDIO HOME (Select Design -> Tap Camera CTA)
  // =========================================================================
  Widget _buildDesignStudioStage(BuildContext context) {
    final side = _controller.displayedSide;
    final anchor = _controller.activeAnchor;
    final design = _controller.activeDesign;

    return Scaffold(
      key: const ValueKey('stage_studio'),
      backgroundColor: MehndiTheme.bgObsidian,
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0xFF211410),
              Color(0xFF140D0B),
              Color(0xFF0E0907),
            ],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              // 1. Clean Luxury Header (NO confusing video icon!)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 8),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xFFE3B76B), Color(0xFF9C662B)],
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.auto_awesome_rounded,
                        color: MehndiTheme.bgObsidian,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 11),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'মেহেদি AR',
                            style: TextStyle(
                              color: MehndiTheme.warmCream,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.2,
                            ),
                          ),
                          Text(
                            'ডিজাইন বাছাই করে নিচের ক্যামেরায় হাতে দেখুন',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: MehndiTheme.mutedSand,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _SideTogglePill(
                      activeSide: side,
                      onSelect: _controller.setActiveEditSide,
                    ),
                  ],
                ),
              ),

              // Inline Camera Error Banner (only if permission denied / hardware issue)
              if (_controller.cameraErrorMessage != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF341812),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: MehndiTheme.antiqueGold.withValues(alpha: 0.55),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.info_outline_rounded,
                          color: MehndiTheme.antiqueGold,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _controller.cameraErrorMessage!,
                            style: const TextStyle(
                              color: MehndiTheme.warmCream,
                              fontSize: 11.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: _controller.openCameraSettingsAndRetry,
                          style: TextButton.styleFrom(
                            foregroundColor: MehndiTheme.antiqueGold,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: Size.zero,
                          ),
                          child: Text(
                            _controller.cameraPermanentlyDenied
                                ? 'সেটিংস'
                                : 'আবার চেষ্টা',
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

              // 2. Hero 3D-Lit Hand Preview Card
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                  child: Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(28),
                      gradient: const RadialGradient(
                        center: Alignment(0, -0.15),
                        radius: 1.0,
                        colors: [
                          Color(0xFF31201A),
                          Color(0xFF1A110E),
                        ],
                      ),
                      border: Border.all(
                        color: MehndiTheme.antiqueGold.withValues(alpha: 0.18),
                      ),
                    ),
                    child: Stack(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 36, 12, 48),
                          child: InteractiveHandPreview(
                            design: design,
                            anchor: anchor,
                            side: side,
                          ),
                        ),
                        // Top-left selected design pill
                        if (design != null)
                          Positioned(
                            top: 12,
                            left: 14,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.42),
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(color: Colors.white12),
                              ),
                              child: Text(
                                '${design.nameBn} • ${side == HandSurfaceSide.palm ? 'তালু' : 'হাতের পিঠ'}',
                                style: const TextStyle(
                                  color: MehndiTheme.warmCream,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        // Quick Stain Color Dots along bottom of Preview Card
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 10,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: HennaStainPreset.values.map((preset) {
                              final selected = anchor.stainPreset == preset;
                              return GestureDetector(
                                onTap: () => _controller.setStainPreset(preset),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  margin:
                                      const EdgeInsets.symmetric(horizontal: 5),
                                  width: selected ? 28 : 22,
                                  height: selected ? 28 : 22,
                                  decoration: BoxDecoration(
                                    color: preset.color,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: selected
                                          ? MehndiTheme.antiqueGold
                                          : Colors.white30,
                                      width: selected ? 2.4 : 1.2,
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // 3. Thumb-Zone Design Carousel
              DesignCarousel(
                designs: _controller.filteredDesigns,
                selectedDesignId: anchor.designId,
                selectedCategory: _controller.selectedCategory,
                onSelectCategory: _controller.setCategory,
                onSelectDesign: _controller.selectDesign,
                onUploadTap: _handleUploadImage,
                onDeleteCustom: _confirmDeleteCustom,
              ),

              const SizedBox(height: 14),

              // 4. Primary Bottom Action Bar — Clear Camera Try-On CTA!
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
                child: Row(
                  children: [
                    _StudioSideButton(
                      icon: Icons.tune_rounded,
                      label: 'কাস্টমাইজ',
                      onTap: _openAdjustmentDrawer,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: GestureDetector(
                        onTap: _controller.isOpeningCamera
                            ? null
                            : _controller.openLiveCamera,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          height: 56,
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              colors: [
                                Color(0xFFE5BA6F),
                                Color(0xFFC58A3C),
                              ],
                            ),
                            borderRadius: BorderRadius.circular(28),
                            boxShadow: [
                              BoxShadow(
                                color: MehndiTheme.antiqueGold
                                    .withValues(alpha: 0.32),
                                blurRadius: 18,
                                offset: const Offset(0, 6),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (_controller.isOpeningCamera)
                                const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.4,
                                    color: MehndiTheme.bgObsidian,
                                  ),
                                )
                              else
                                const Icon(
                                  Icons.camera_alt_rounded,
                                  color: MehndiTheme.bgObsidian,
                                  size: 22,
                                ),
                              const SizedBox(width: 9),
                              Text(
                                _controller.isOpeningCamera
                                    ? 'ক্যামেরা খুলছে...'
                                    : 'ক্যামেরায় হাতে দেখুন',
                                style: const TextStyle(
                                  color: MehndiTheme.bgObsidian,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    _StudioSideButton(
                      icon: Icons.add_photo_alternate_rounded,
                      label: 'অটো 3D',
                      onTap: _handleUploadImage,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // =========================================================================
  // STAGE 2: UNCLUTTERED FULLSCREEN LIVE 3D AR CAMERA
  // =========================================================================
  Widget _buildLiveArCameraStage(BuildContext context) {
    final session = _controller.anchorSession;
    final side = _controller.displayedSide;
    final nativeInfo = _controller.nativeSession!;

    return Scaffold(
      key: const ValueKey('stage_camera'),
      backgroundColor: Colors.black,
      body: LayoutBuilder(
        builder: (context, constraints) {
          return Stack(
            fit: StackFit.expand,
            children: [
              // 1. Fullscreen Zero-Copy Native AR Camera + 3D Hand Mehndi Texture
              GestureDetector(
                onScaleStart: _onScaleStart,
                onScaleUpdate: (d) => _onScaleUpdate(d, constraints.biggest),
                child: FittedBox(
                  fit: BoxFit.cover,
                  clipBehavior: Clip.hardEdge,
                  child: SizedBox(
                    width: nativeInfo.previewWidth.toDouble(),
                    height: nativeInfo.previewHeight.toDouble(),
                    child: Texture(textureId: nativeInfo.textureId),
                  ),
                ),
              ),

              // 2. Research-Backed Animated Hand Guide (auto-hides once hand locks!)
              HandPositioningGuide(telemetry: _controller.telemetry),

              // Light top & bottom gradient scrims (keeps >80% camera clear!)
              IgnorePointer(
                child: Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0x99000000),
                        Colors.transparent,
                        Colors.transparent,
                        Color(0xCC120C0A),
                      ],
                      stops: [0.0, 0.18, 0.72, 1.0],
                    ),
                  ),
                ),
              ),

              // 3. Minimal Top AR Bar (Back to Designs + Status + Mesh + Flip)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        // Back to Design Studio
                        Material(
                          color: MehndiTheme.surfaceGlass,
                          borderRadius: BorderRadius.circular(22),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(22),
                            onTap: _controller.closeLiveCamera,
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.arrow_back_ios_new_rounded,
                                    size: 15,
                                    color: MehndiTheme.warmCream,
                                  ),
                                  SizedBox(width: 4),
                                  Text(
                                    'ডিজাইন',
                                    style: TextStyle(
                                      color: MehndiTheme.warmCream,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Center(
                            child: TrackingStatusHud(
                              telemetry: _controller.telemetry,
                              isAnchorLocked: session.isAnchorLocked,
                              displayedSide: side,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _GlassIconButton(
                          icon: _controller.showMeshWireframe
                              ? Icons.grid_on_rounded
                              : Icons.grid_off_rounded,
                          tooltip: '৩ডি মেশ গাইড',
                          isActive: _controller.showMeshWireframe,
                          onTap: _controller.toggleMeshWireframe,
                        ),
                        const SizedBox(width: 6),
                        _GlassIconButton(
                          icon: Icons.cameraswitch_rounded,
                          tooltip: 'ক্যামেরা ফ্লিপ',
                          onTap: _controller.switchCamera,
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // 4. Compact Bottom AR Controls (Quick Live Switcher + Capture + Lock)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Slim Quick Design Switcher inside Live Camera
                        SizedBox(
                          height: 62,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            itemCount: _controller.allDesigns.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 10),
                            itemBuilder: (context, idx) {
                              final d = _controller.allDesigns[idx];
                              final selected =
                                  d.id == _controller.activeAnchor.designId;
                              final ImageProvider provider = switch (d.source) {
                                MehndiDesignSource.bundledAsset =>
                                  AssetImage(d.path),
                                MehndiDesignSource.remoteCdn =>
                                  NetworkImage(d.path),
                                MehndiDesignSource.localConvertedFile =>
                                  FileImage(File(d.path)),
                              };
                              return GestureDetector(
                                onTap: () => _controller.selectDesign(d),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  width: 58,
                                  padding: const EdgeInsets.all(5),
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? MehndiTheme.antiqueGold
                                            .withValues(alpha: 0.30)
                                        : MehndiTheme.surfaceGlass,
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: selected
                                          ? MehndiTheme.antiqueGold
                                          : Colors.white24,
                                      width: selected ? 2 : 1,
                                    ),
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(10),
                                    child: Container(
                                      color: const Color(0xFFE6C8B0),
                                      padding: const EdgeInsets.all(2),
                                      child: Image(
                                        image: provider,
                                        fit: BoxFit.contain,
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(height: 12),

                        // Ergonomic Single-Row AR Dock
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  _AnchorLockChip(
                                    isLocked: session.isAnchorLocked,
                                    onToggle: _controller.toggleAnchorLock,
                                  ),
                                  const SizedBox(width: 8),
                                  _GlassIconButton(
                                    icon: Icons.flip_camera_android_rounded,
                                    tooltip: side == HandSurfaceSide.palm
                                        ? 'হাতের পিঠ দেখুন'
                                        : 'হাতের তালু দেখুন',
                                    onTap: () => _controller.setActiveEditSide(
                                      side == HandSurfaceSide.palm
                                          ? HandSurfaceSide.back
                                          : HandSurfaceSide.palm,
                                    ),
                                  ),
                                ],
                              ),

                              // Clearly Labeled Photo Capture Button
                              GestureDetector(
                                onTap: _handleCaptureSnapshot,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 58,
                                      height: 58,
                                      padding: const EdgeInsets.all(3.5),
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: MehndiTheme.antiqueGold,
                                          width: 2.8,
                                        ),
                                      ),
                                      child: Container(
                                        decoration: const BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: MehndiTheme.warmCream,
                                        ),
                                        child: const Icon(
                                          Icons.camera_rounded,
                                          color: MehndiTheme.bgObsidian,
                                          size: 24,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    const Text(
                                      'ছবি তুলুন',
                                      style: TextStyle(
                                        color: MehndiTheme.warmCream,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                              Row(
                                children: [
                                  _GlassIconButton(
                                    icon: Icons.center_focus_strong_rounded,
                                    tooltip: 'অটো ফিট',
                                    onTap:
                                        _controller.resetActiveAnchorTransform,
                                  ),
                                  const SizedBox(width: 8),
                                  _GlassIconButton(
                                    icon: Icons.tune_rounded,
                                    tooltip: 'রঙ ও অ্যাডজাস্ট',
                                    onTap: _openAdjustmentDrawer,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.isActive = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool isActive;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: isActive
            ? MehndiTheme.antiqueGold.withValues(alpha: 0.28)
            : MehndiTheme.surfaceGlass,
        shape: CircleBorder(
          side: BorderSide(
            color: isActive ? MehndiTheme.antiqueGold : Colors.white12,
          ),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Icon(
              icon,
              size: 19,
              color: isActive ? MehndiTheme.antiqueGold : MehndiTheme.warmCream,
            ),
          ),
        ),
      ),
    );
  }
}

class _StudioSideButton extends StatelessWidget {
  const _StudioSideButton({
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
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: MehndiTheme.surfaceCard,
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
        color: MehndiTheme.surfaceCard,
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
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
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

class _AnchorLockChip extends StatelessWidget {
  const _AnchorLockChip({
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
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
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
              size: 15,
              color:
                  isLocked ? MehndiTheme.antiqueGold : MehndiTheme.warmCream,
            ),
            const SizedBox(width: 5),
            Text(
              isLocked ? 'লকড' : 'অ্যাডজাস্ট',
              style: TextStyle(
                color:
                    isLocked ? MehndiTheme.antiqueGold : MehndiTheme.warmCream,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
