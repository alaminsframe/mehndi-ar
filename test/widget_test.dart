import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mehndi_ar/app.dart';
import 'package:mehndi_ar/core/math/hand_mesh_topology.dart';
import 'package:mehndi_ar/core/math/one_euro_filter.dart';
import 'package:mehndi_ar/core/models/hand_anchor_state.dart';
import 'package:mehndi_ar/services/image_to_mehndi_converter.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<Vec3> _canonicalTestLandmarks({bool flipHorizontally = false}) {
  return HandMeshTopology.canonicalLandmarkUVs.map((uv) {
    final x = flipHorizontally ? (1.0 - uv.$1) : uv.$1;
    return Vec3(x, uv.$2, 0.0);
  }).toList();
}

void main() {
  group('OneEuroFilter & HandLandmarkSmoother', () {
    test('reduces high-frequency hand jitter while tracking real motion', () {
      final filter = OneEuroFilter(minCutoff: 1.2, beta: 0.015);
      final outputs = <double>[];
      // Simulate steady hand at 0.50 with ±0.02 camera noise at 60 FPS
      for (var i = 0; i < 60; i++) {
        final noise = (i.isEven ? 0.02 : -0.02);
        outputs.add(filter.filter(0.50 + noise, i / 60.0));
      }
      final tail = outputs.sublist(30);
      final maxDeviation =
          tail.map((v) => (v - 0.50).abs()).reduce(math.max);
      expect(maxDeviation, lessThan(0.01));
    });

    test('smooths all 21 landmarks without NaN', () {
      final smoother = HandLandmarkSmoother();
      final lm = _canonicalTestLandmarks();
      final smoothed = smoother.smooth(lm, 0.016);
      expect(smoothed.length, 21);
      for (final p in smoothed) {
        expect(p.x.isFinite, isTrue);
        expect(p.y.isFinite, isTrue);
        expect(p.z.isFinite, isTrue);
      }
    });
  });

  group('HandMeshTopology & Persistent Hand-Local UV Anchoring', () {
    test('detects Palm vs Back of Hand accurately for Right & Left hands', () {
      final rightPalm = _canonicalTestLandmarks(flipHorizontally: false);
      final rightBack = _canonicalTestLandmarks(flipHorizontally: true);

      expect(
        HandMeshTopology.detectHandSurfaceSide(
          landmarks: rightPalm,
          handedness: HandednessType.right,
        ),
        HandSurfaceSide.palm,
      );
      expect(
        HandMeshTopology.detectHandSurfaceSide(
          landmarks: rightBack,
          handedness: HandednessType.right,
        ),
        HandSurfaceSide.back,
      );
      expect(
        HandMeshTopology.detectHandSurfaceSide(
          landmarks: rightBack,
          handedness: HandednessType.left,
        ),
        HandSurfaceSide.palm,
      );
    });

    test('Hand-Local UV transform preserves palm pivot under scale & rotation', () {
      final (u, v) = HandMeshTopology.applyAnchorUvTransform(
        u: 0.50,
        v: 0.66,
        offsetU: 0.0,
        offsetV: 0.0,
        scale: 1.5,
        rotationRad: math.pi / 4,
      );
      expect(u, closeTo(0.50, 1e-6));
      expect(v, closeTo(0.66, 1e-6));
    });

    test('HandAnchorSession round-trips cleanly through JSON persistence', () {
      const original = HandAnchorSession(
        palmAnchor: HandSideAnchor(
          designId: 'arabic_vine',
          offsetU: 0.08,
          offsetV: -0.05,
          scale: 1.18,
          rotationRad: 0.25,
          opacity: 0.94,
          stainPreset: HennaStainPreset.bridalDark,
        ),
        backAnchor: HandSideAnchor(
          designId: 'floral_backhand',
          offsetU: -0.04,
          offsetV: 0.02,
          scale: 0.92,
          stainPreset: HennaStainPreset.whiteHenna,
        ),
        activeEditSide: HandSurfaceSide.back,
        isAnchorLocked: true,
        autoDetectSide: true,
      );

      final restored = HandAnchorSession.fromJson(original.toJson());
      expect(restored.palmAnchor.designId, 'arabic_vine');
      expect(restored.palmAnchor.offsetU, closeTo(0.08, 1e-6));
      expect(restored.palmAnchor.stainPreset, HennaStainPreset.bridalDark);
      expect(restored.backAnchor.designId, 'floral_backhand');
      expect(restored.backAnchor.stainPreset, HennaStainPreset.whiteHenna);
      expect(restored.isAnchorLocked, isTrue);
      expect(restored.activeEditSide, HandSurfaceSide.back);
    });
  });

  group('ImageToMehndiConverter (Auto 3D Texture Extraction)', () {
    test('extracts clean white-background Pinterest sketch into transparent PNG', () {
      final sketch = img.Image(width: 256, height: 256, numChannels: 3);
      img.fill(sketch, color: img.ColorRgb8(250, 248, 244));
      // Draw bold henna mandala ring in center
      img.drawCircle(
        sketch,
        x: 128,
        y: 128,
        radius: 64,
        color: img.ColorRgb8(45, 16, 12),
      );
      img.fillCircle(
        sketch,
        x: 128,
        y: 128,
        radius: 18,
        color: img.ColorRgb8(45, 16, 12),
      );

      final inputBytes = Uint8List.fromList(img.encodePng(sketch));
      final res = ImageToMehndiConverter.convertSync(
        inputBytes,
        options: const MehndiConversionOptions(outputSize: 256),
      );

      expect(res.detectedMode, MehndiExtractionMode.cleanBackground);
      expect(res.coverageRatio, greaterThan(0.02));
      expect(res.coverageRatio, lessThan(0.65));

      final out = img.decodePng(res.pngBytes)!;
      // Corner must be completely transparent
      expect(out.getPixel(4, 4).a, equals(0));
      // Center mandala dot must be opaque
      expect(out.getPixel(128, 138).a, greaterThan(180));
    });

    test('extracts Mehndi pattern from a warm skin-tone hand photo', () {
      final photo = img.Image(width: 256, height: 256, numChannels: 3);
      // Warm human skin tone background
      img.fill(photo, color: img.ColorRgb8(205, 152, 120));
      // Draw dark reddish-brown henna floral strokes on skin
      for (var r = 46; r <= 54; r++) {
        img.drawCircle(
          photo,
          x: 128,
          y: 128,
          radius: r,
          color: img.ColorRgb8(68, 24, 16),
        );
      }
      img.fillCircle(
        photo,
        x: 128,
        y: 128,
        radius: 16,
        color: img.ColorRgb8(68, 24, 16),
      );

      final inputBytes = Uint8List.fromList(img.encodePng(photo));
      final res = ImageToMehndiConverter.convertSync(
        inputBytes,
        options: const MehndiConversionOptions(outputSize: 256),
      );

      expect(res.detectedMode, MehndiExtractionMode.handPhoto);
      expect(res.coverageRatio, greaterThan(0.01));

      final out = img.decodePng(res.pngBytes)!;
      expect(out.getPixel(4, 4).a, equals(0));
    });
  });

  group('ArTryOnScreen Widget Smoke Test', () {
    testWidgets('renders Stage 1 Design Studio with primary Camera Try-On CTA',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(const MehndiArApp());
      await tester.pumpAndSettle();

      expect(find.text('মেহেদি AR'), findsOneWidget);
      expect(find.text('ক্যামেরায় হাতে দেখুন'), findsOneWidget);
      expect(find.text('ছবি দিন\n(অটো 3D)'), findsOneWidget);
      expect(find.text('তালু'), findsOneWidget);
      expect(find.text('পিঠ'), findsOneWidget);
      expect(find.text('কাস্টমাইজ'), findsOneWidget);
    });
  });
}
