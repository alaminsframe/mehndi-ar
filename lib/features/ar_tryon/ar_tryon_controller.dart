import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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

/// Reactive controller coordinating:
///  - Native GPU AR Engine lifecycle & zero-copy Flutter Texture
///  - Persistent Hand-Local UV Anchors (Palm & Back of Hand)
///  - Design library (bundled + custom user-converted 3D Mehndi textures)
///  - Direct pinch/drag/rotate calibration gestures & studio preview fallback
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
  bool _cameraPermissionGranted = false;
  bool _cameraPermanentlyDenied = false;
  String? _cameraErrorMessage;
  bool _useFrontCamera = false;
  bool _studioPreviewMode = false;
  bool _studioHandPresent = true;
  NativeArSessionInfo? _nativeSession;
  TrackingTelemetry _telemetry = const TrackingTelemetry();
  HandAnchorSession _anchorSession = HandAnchorSession.initial;
  List<MehndiDesign> _designs = DesignRepository.bundledDesigns;
  MehndiCategory _selectedCategory = MehndiCategory.all;
  String? _lastSnapshotPath;

  // Cached PNG bytes for instant preview & native GPU texture upload
  final Map<String, Uint8List> _designBytesCache = {};

  bool get isInitializing => _isInitializing;
  bool get cameraPermissionGranted => _cameraPermissionGranted;
  bool get cameraPermanentlyDenied => _cameraPermanentlyDenied;
  String? get cameraErrorMessage => _cameraErrorMessage;
  bool get useFrontCamera => _useFrontCamera;
  bool get isStudioPreviewMode => _studioPreviewMode || _nativeSession == null;
  bool get studioHandPresent => _studioHandPresent;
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
    if (!isStudioPreviewMode &&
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

    // Ensure saved design IDs still exist (e.g., if a custom design was deleted)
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

    await _startNativeCameraIfPermitted();

    _isInitializing = false;
    notifyListeners();
  }

  Future<void> _startNativeCameraIfPermitted() async {
    _cameraErrorMessage = null;
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      _cameraPermissionGranted = false;
      _studioPreviewMode = true;
      _telemetry = const TrackingTelemetry(phase: TrackingPhase.studioPreview);
      return;
    }

    try {
      var status = await Permission.camera.status;
      if (!status.isGranted) {
        status = await Permission.camera.request();
      }
      _cameraPermissionGranted = status.isGranted;
      _cameraPermanentlyDenied = status.isPermanentlyDenied;
    } catch (e) {
      _cameraPermissionGranted = false;
      _cameraErrorMessage = 'ক্যামেরা পারমিশন চেক করা যায়নি: $e';
    }

    if (!_cameraPermissionGranted) {
      _studioPreviewMode = true;
      _telemetry = const TrackingTelemetry(phase: TrackingPhase.studioPreview);
      return;
    }

    final startResult = await _arBridge.startEngine(
      useFrontCamera: _useFrontCamera,
    );
    if (!startResult.isSuccess || startResult.session == null) {
      _studioPreviewMode = true;
      _cameraErrorMessage =
          '${startResult.errorCode ?? 'ERROR'}: ${startResult.errorMessage ?? 'ক্যামেরা চালু করা যায়নি'}';
      _telemetry = const TrackingTelemetry(phase: TrackingPhase.studioPreview);
      return;
    }

    _nativeSession = startResult.session;
    _studioPreviewMode = false;
    _cameraErrorMessage = null;
    _telemetry = const TrackingTelemetry(phase: TrackingPhase.searching);

    _telemetrySub?.cancel();
    _telemetrySub = _arBridge.telemetryStream().listen((event) {
      _telemetry = event;
      notifyListeners();
    });

    await _syncBothTexturesToGpu();
    await _arBridge.syncAnchorSession(_anchorSession);
  }

  Future<void> retryCameraPermission() async {
    if (_cameraPermanentlyDenied) {
      await openAppSettings();
    }
    await _startNativeCameraIfPermitted();
    notifyListeners();
  }

  void setCategory(MehndiCategory category) {
    if (_selectedCategory == category) return;
    _selectedCategory = category;
    notifyListeners();
  }

  void toggleStudioPreview() {
    if (_nativeSession == null) {
      _studioPreviewMode = true;
      notifyListeners();
      return;
    }
    _studioPreviewMode = !_studioPreviewMode;
    notifyListeners();
  }

  /// Simulates removing the hand from camera view and bringing it back in Studio Mode
  /// so users can preview the Persistent Hand-Local UV Anchor lock behavior.
  void toggleStudioHandPresence() {
    _studioHandPresent = !_studioHandPresent;
    notifyListeners();
  }

  Future<void> switchCamera() async {
    _useFrontCamera = !_useFrontCamera;
    notifyListeners();
    if (_nativeSession != null) {
      await _arBridge.switchCamera(useFrontCamera: _useFrontCamera);
    }
  }

  Future<void> selectDesign(MehndiDesign design) async {
    final targetSide = _anchorSession.activeEditSide;
    final current = _anchorSession.anchorFor(targetSide);
    final updated = current.copyWith(designId: design.id);
    _updateAnchorSession(_anchorSession.updateAnchor(targetSide, updated));
    await _uploadSingleTextureToGpu(targetSide, design);
  }

  Future<void> addAndApplyCustomDesign({
    required Uint8List convertedPngBytes,
    required String displayNameBn,
  }) async {
    final targetSide = _anchorSession.activeEditSide;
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
    _updateAnchorSession(_anchorSession.copyWith(activeEditSide: side));
  }

  void toggleAnchorLock() {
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
    final side = displayedSide;
    final current = _anchorSession.anchorFor(side);
    _updateAnchorSession(
      _anchorSession.updateAnchor(side, current.resetTransform()),
    );
  }

  Future<String?> captureAndSaveSnapshot() async {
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
