import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/math/hand_mesh_topology.dart';
import '../../core/models/hand_anchor_state.dart';
import '../../core/models/mehndi_design.dart';
import '../../core/models/tracking_telemetry.dart';
import '../../services/anchor_persistence_service.dart';
import '../../services/ar_engine_bridge.dart';
import '../../services/design_repository.dart';

/// Two-stage reactive controller following AR Virtual Try-On HCI research
/// (Task Separation: Design Studio Selection -> Focused Live 3D AR Camera):
///  - Stage 1 (Design Studio): Browse designs, preview stain colors, upload &
///    auto-convert Pinterest/gallery images to 3D textures (zero camera battery drain).
///  - Stage 2 (Live 3D AR Camera): Opened directly by the bottom Camera CTA;
///    runs CameraX + MediaPipe CPU XNNPACK + OpenGL GPU VBO renderer with
///    haptic lock-on feedback and Persistent Hand-Local UV Anchoring.
class ArTryOnController extends ChangeNotifier {
  ArTryOnController({
    ArEngineBridge? arBridge,
    DesignRepository? designRepository,
    AnchorPersistenceService? persistenceService,
  })  : _arBridge = arBridge ?? ArEngineBridge(),
        _designRepository = designRepository ?? DesignRepository(),
        _persistenceService = persistenceService ?? AnchorPersistenceService();

  final ArEngineBridge _arBridge;
  final DesignRepository _designRepository;
  final AnchorPersistenceService _persistenceService;

  StreamSubscription<TrackingTelemetry>? _telemetrySub;
  Timer? _persistDebounce;

  bool _isInitializing = true;
  bool _isOpeningCamera = false;
  bool _isCameraActive = false;
  bool _cameraPermanentlyDenied = false;
  String? _cameraErrorMessage;
  bool _useFrontCamera = false;
  bool _showMeshWireframe = false;
  bool _wasHandTracked = false;

  NativeArSessionInfo? _nativeSession;
  TrackingTelemetry _telemetry = const TrackingTelemetry();
  HandAnchorSession _anchorSession = HandAnchorSession.initial;
  List<MehndiDesign> _designs = DesignRepository.bundledDesigns;
  MehndiCategory _selectedCategory = MehndiCategory.all;
  String? _lastSnapshotPath;

  final Map<String, Uint8List> _designBytesCache = {};

  bool get isInitializing => _isInitializing;
  bool get isOpeningCamera => _isOpeningCamera;
  bool get isCameraActive => _isCameraActive && _nativeSession != null;
  bool get cameraPermanentlyDenied => _cameraPermanentlyDenied;
  String? get cameraErrorMessage => _cameraErrorMessage;
  bool get useFrontCamera => _useFrontCamera;
  bool get showMeshWireframe => _showMeshWireframe;
  NativeArSessionInfo? get nativeSession => _nativeSession;
  TrackingTelemetry get telemetry => _telemetry;
  HandAnchorSession get anchorSession => _anchorSession;
  List<MehndiDesign> get allDesigns => _designs;
  MehndiCategory get selectedCategory => _selectedCategory;
  String? get lastSnapshotPath => _lastSnapshotPath;

  List<MehndiDesign> get filteredDesigns {
    if (_selectedCategory == MehndiCategory.all) return _designs;
    return _designs.where((d) => d.category == _selectedCategory).toList();
  }

  HandSurfaceSide get displayedSide {
    if (isCameraActive &&
        _anchorSession.autoDetectSide &&
        _telemetry.detectedSide != null) {
      return _telemetry.detectedSide!;
    }
    return _anchorSession.activeEditSide;
  }

  HandSideAnchor get activeAnchor => _anchorSession.anchorFor(displayedSide);

  MehndiDesign? designById(String? id) {
    if (id == null) return null;
    for (final d in _designs) {
      if (d.id == id) return d;
    }
    return null;
  }

  MehndiDesign? get activeDesign => designById(activeAnchor.designId);

  Future<void> initialize() async {
    _isInitializing = true;
    notifyListeners();

    _designs = await _designRepository.loadAllDesigns();
    _anchorSession = await _persistenceService.loadSession();

    if (_anchorSession.palmAnchor.hasDesign &&
        designById(_anchorSession.palmAnchor.designId) == null) {
      _anchorSession = _anchorSession.copyWith(
        palmAnchor: _anchorSession.palmAnchor.copyWith(designId: 'royal_mandala'),
      );
    }
    if (_anchorSession.backAnchor.hasDesign &&
        designById(_anchorSession.backAnchor.designId) == null) {
      _anchorSession = _anchorSession.copyWith(
        backAnchor: _anchorSession.backAnchor.copyWith(designId: 'floral_backhand'),
      );
    }

    _isInitializing = false;
    notifyListeners();

    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      unawaited(_refreshRemoteR2Catalog());
    }
  }

  Future<void> _refreshRemoteR2Catalog() async {
    final synced = await _designRepository.syncRemoteCatalogFromR2();
    if (synced != null && synced.isNotEmpty) {
      _designs = synced;
      notifyListeners();
    }
  }

  /// Triggered when the user taps the bottom "ক্যামেরায় হাতে দেখুন" button
  /// after choosing a design in Stage 1.
  Future<bool> openLiveCamera() async {
    if (_isOpeningCamera) return false;
    _isOpeningCamera = true;
    _cameraErrorMessage = null;
    notifyListeners();

    try {
      if (Platform.environment.containsKey('FLUTTER_TEST')) {
        _cameraErrorMessage = 'টেস্ট এনভায়রনমেন্টে ক্যামেরা অনুপলব্ধ।';
        return false;
      }

      var status = await Permission.camera.status;
      if (!status.isGranted) {
        status = await Permission.camera.request();
      }
      _cameraPermanentlyDenied = status.isPermanentlyDenied;

      if (!status.isGranted) {
        _cameraErrorMessage = _cameraPermanentlyDenied
            ? 'ক্যামেরা পারমিশন বন্ধ করা আছে। সেটিংস থেকে Camera অনুমতি দিন।'
            : 'হাতে ৩ডি মেহেদি দেখতে ক্যামেরা অনুমতি দিন।';
        return false;
      }

      final startResult = await _arBridge.startEngine(
        useFrontCamera: _useFrontCamera,
      );
      if (!startResult.isSuccess || startResult.session == null) {
        _cameraErrorMessage =
            'ক্যামেরা চালু হয়নি (${startResult.errorCode ?? 'ERROR'}): ${startResult.errorMessage ?? ''}';
        return false;
      }

      _nativeSession = startResult.session;
      _isCameraActive = true;
      _wasHandTracked = false;
      _telemetry = const TrackingTelemetry(
        phase: TrackingPhase.searching,
        trackerStatus: 'loading',
      );

      _telemetrySub?.cancel();
      _telemetrySub = _arBridge.telemetryStream().listen((event) {
        final nowTracked = event.phase == TrackingPhase.tracking;
        if (nowTracked && !_wasHandTracked) {
          // Multimodal tactile confirmation when 3D Mehndi locks onto hand
          unawaited(HapticFeedback.mediumImpact());
        }
        _wasHandTracked = nowTracked;
        _telemetry = event;
        notifyListeners();
      });

      await _syncBothTexturesToGpu();
      await _arBridge.syncAnchorSession(_anchorSession);
      if (_showMeshWireframe) {
        await _arBridge.setShowMeshWireframe(true);
      }
      return true;
    } catch (e) {
      _cameraErrorMessage = 'ক্যামেরা চালু করতে সমস্যা হয়েছে: $e';
      return false;
    } finally {
      _isOpeningCamera = false;
      notifyListeners();
    }
  }

  /// Exits Live 3D AR Camera cleanly, releasing camera hardware to save battery.
  Future<void> closeLiveCamera() async {
    _isCameraActive = false;
    _wasHandTracked = false;
    _telemetrySub?.cancel();
    _telemetrySub = null;
    _nativeSession = null;
    notifyListeners();
    await _arBridge.stopEngine();
  }

  Future<void> openCameraSettingsAndRetry() async {
    if (_cameraPermanentlyDenied) {
      await openAppSettings();
    }
    await openLiveCamera();
  }

  void dismissCameraError() {
    _cameraErrorMessage = null;
    notifyListeners();
  }

  void setCategory(MehndiCategory category) {
    if (_selectedCategory == category) return;
    _selectedCategory = category;
    unawaited(HapticFeedback.selectionClick());
    notifyListeners();
  }

  Future<void> toggleMeshWireframe() async {
    _showMeshWireframe = !_showMeshWireframe;
    unawaited(HapticFeedback.selectionClick());
    notifyListeners();
    if (_nativeSession != null) {
      await _arBridge.setShowMeshWireframe(_showMeshWireframe);
    }
  }

  Future<void> switchCamera() async {
    _useFrontCamera = !_useFrontCamera;
    unawaited(HapticFeedback.selectionClick());
    notifyListeners();
    if (_nativeSession != null) {
      await _arBridge.switchCamera(useFrontCamera: _useFrontCamera);
    }
  }

  Future<void> selectDesign(MehndiDesign design) async {
    final targetSide = displayedSide;
    final current = _anchorSession.anchorFor(targetSide);
    final updated = current.copyWith(designId: design.id);
    unawaited(HapticFeedback.selectionClick());
    _updateAnchorSession(_anchorSession.updateAnchor(targetSide, updated));
    await _uploadSingleTextureToGpu(targetSide, design);
  }

  Future<void> addAndApplyCustomDesign({
    required Uint8List convertedPngBytes,
    required String displayNameBn,
  }) async {
    final targetSide = displayedSide;
    final design = await _designRepository.saveConvertedCustomDesign(
      pngBytes: convertedPngBytes,
      displayNameBn: displayNameBn,
      recommendedSide: targetSide,
    );
    _designBytesCache[design.id] = convertedPngBytes;
    _designs = [design, ..._designs];
    _selectedCategory = MehndiCategory.all;
    await selectDesign(design);
  }

  Future<void> deleteCustomDesign(MehndiDesign design) async {
    if (!design.isCustom) return;
    await _designRepository.deleteCustomDesign(design.id);
    _designBytesCache.remove(design.id);
    _designs = _designs.where((d) => d.id != design.id).toList();

    var next = _anchorSession;
    if (next.palmAnchor.designId == design.id) {
      next = next.copyWith(
        palmAnchor: next.palmAnchor.copyWith(designId: 'royal_mandala'),
      );
    }
    if (next.backAnchor.designId == design.id) {
      next = next.copyWith(
        backAnchor: next.backAnchor.copyWith(designId: 'floral_backhand'),
      );
    }
    _updateAnchorSession(next);
    await _syncBothTexturesToGpu();
  }

  void setActiveEditSide(HandSurfaceSide side) {
    unawaited(HapticFeedback.selectionClick());
    _updateAnchorSession(_anchorSession.copyWith(activeEditSide: side));
  }

  void toggleAnchorLock() {
    unawaited(HapticFeedback.lightImpact());
    _updateAnchorSession(
      _anchorSession.copyWith(isAnchorLocked: !_anchorSession.isAnchorLocked),
    );
  }

  void setAutoDetectSide(bool enabled) {
    _updateAnchorSession(_anchorSession.copyWith(autoDetectSide: enabled));
  }

  void applyGestureDelta({
    double deltaU = 0.0,
    double deltaV = 0.0,
    double scaleFactor = 1.0,
    double deltaRotationRad = 0.0,
  }) {
    if (_anchorSession.isAnchorLocked) return;
    final side = displayedSide;
    final current = _anchorSession.anchorFor(side);
    final updated = current.copyWith(
      offsetU: current.offsetU + deltaU,
      offsetV: current.offsetV + deltaV,
      scale: current.scale * scaleFactor,
      rotationRad: current.rotationRad + deltaRotationRad,
    );
    _updateAnchorSession(_anchorSession.updateAnchor(side, updated));
  }

  void setStainPreset(HennaStainPreset preset) {
    unawaited(HapticFeedback.selectionClick());
    final side = displayedSide;
    final current = _anchorSession.anchorFor(side);
    _updateAnchorSession(
      _anchorSession.updateAnchor(
        side,
        current.copyWith(
          stainPreset: preset,
          opacity: preset.defaultOpacity,
        ),
      ),
    );
  }

  void setOpacity(double value) {
    final side = displayedSide;
    final current = _anchorSession.anchorFor(side);
    _updateAnchorSession(
      _anchorSession.updateAnchor(side, current.copyWith(opacity: value)),
    );
  }

  void setSkinBlendStrength(double value) {
    final side = displayedSide;
    final current = _anchorSession.anchorFor(side);
    _updateAnchorSession(
      _anchorSession.updateAnchor(
        side,
        current.copyWith(skinBlendStrength: value),
      ),
    );
  }

  void toggleMirrorHorizontal() {
    unawaited(HapticFeedback.selectionClick());
    final side = displayedSide;
    final current = _anchorSession.anchorFor(side);
    _updateAnchorSession(
      _anchorSession.updateAnchor(
        side,
        current.copyWith(mirrorHorizontal: !current.mirrorHorizontal),
      ),
    );
  }

  void resetActiveAnchorTransform() {
    unawaited(HapticFeedback.lightImpact());
    final side = displayedSide;
    final current = _anchorSession.anchorFor(side);
    _updateAnchorSession(
      _anchorSession.updateAnchor(side, current.resetTransform()),
    );
  }

  Future<String?> captureAndSaveSnapshot() async {
    if (!isCameraActive) return null;
    unawaited(HapticFeedback.heavyImpact());
    final bytes = await _arBridge.captureSnapshot();
    if (bytes == null || bytes.isEmpty) return null;
    final dir = await getApplicationDocumentsDirectory();
    final outDir = Directory('${dir.path}/mehndi_snapshots');
    if (!outDir.existsSync()) outDir.createSync(recursive: true);
    final path =
        '${outDir.path}/mehndi_${DateTime.now().millisecondsSinceEpoch}.png';
    await File(path).writeAsBytes(bytes, flush: true);
    _lastSnapshotPath = path;
    notifyListeners();
    return path;
  }

  void _updateAnchorSession(HandAnchorSession next) {
    _anchorSession = next;
    notifyListeners();
    if (_nativeSession != null) {
      unawaited(_arBridge.syncAnchorSession(next));
    }
    _persistDebounce?.cancel();
    _persistDebounce = Timer(const Duration(milliseconds: 250), () {
      unawaited(_persistenceService.saveSession(_anchorSession));
    });
  }

  Future<void> _syncBothTexturesToGpu() async {
    final palm = designById(_anchorSession.palmAnchor.designId);
    if (palm != null) {
      await _uploadSingleTextureToGpu(HandSurfaceSide.palm, palm);
    }
    final back = designById(_anchorSession.backAnchor.designId);
    if (back != null) {
      await _uploadSingleTextureToGpu(HandSurfaceSide.back, back);
    }
  }

  Future<void> _uploadSingleTextureToGpu(
    HandSurfaceSide side,
    MehndiDesign design,
  ) async {
    if (_nativeSession == null) return;
    final bytes = _designBytesCache[design.id] ??
        await _designRepository.loadDesignPngBytes(design);
    _designBytesCache[design.id] = bytes;
    await _arBridge.uploadDesignTexture(side: side, pngBytes: bytes);
  }

  @override
  void dispose() {
    _persistDebounce?.cancel();
    _telemetrySub?.cancel();
    unawaited(_arBridge.stopEngine());
    super.dispose();
  }
}
