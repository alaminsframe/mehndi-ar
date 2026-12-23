import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/math/hand_mesh_topology.dart';
import '../core/models/mehndi_design.dart';

/// Scalable Design Repository managing:
///  1. Bundled lightweight default Mehndi designs (`assets/designs/*.png`)
///  2. User-uploaded & auto-converted 3D Mehndi textures stored locally
///  3. Future Remote CDN design packs (drop-in manifest hook without app updates)
class DesignRepository {
  static const _customDesignsKey = 'mehndi_ar_custom_designs_v1';

  static const List<MehndiDesign> bundledDesigns = [
    MehndiDesign(
      id: 'royal_mandala',
      name: 'Royal Mandala',
      nameBn: 'রয়্যাল মন্ডলা',
      category: MehndiCategory.bridal,
      source: MehndiDesignSource.bundledAsset,
      path: 'assets/designs/royal_mandala.png',
      recommendedSide: HandSurfaceSide.palm,
    ),
    MehndiDesign(
      id: 'arabic_vine',
      name: 'Arabic Vine',
      nameBn: 'অ্যারাবিক লতা',
      category: MehndiCategory.arabic,
      source: MehndiDesignSource.bundledAsset,
      path: 'assets/designs/arabic_vine.png',
      recommendedSide: HandSurfaceSide.palm,
    ),
    MehndiDesign(
      id: 'lotus_palm',
      name: 'Sacred Lotus',
      nameBn: 'পদ্ম ফুল',
      category: MehndiCategory.bridal,
      source: MehndiDesignSource.bundledAsset,
      path: 'assets/designs/lotus_palm.png',
      recommendedSide: HandSurfaceSide.palm,
    ),
    MehndiDesign(
      id: 'floral_backhand',
      name: 'Haath Phool',
      nameBn: 'হাতফুল (পিঠ)',
      category: MehndiCategory.backHand,
      source: MehndiDesignSource.bundledAsset,
      path: 'assets/designs/floral_backhand.png',
      recommendedSide: HandSurfaceSide.back,
    ),
    MehndiDesign(
      id: 'minimal_rings',
      name: 'Minimalist Chic',
      nameBn: 'মিনিমাল ডিজাইন',
      category: MehndiCategory.minimal,
      source: MehndiDesignSource.bundledAsset,
      path: 'assets/designs/minimal_rings.png',
      recommendedSide: HandSurfaceSide.back,
    ),
    MehndiDesign(
      id: 'bridal_jaali',
      name: 'Bridal Jaali',
      nameBn: 'ব্রাইডাল জালি',
      category: MehndiCategory.bridal,
      source: MehndiDesignSource.bundledAsset,
      path: 'assets/designs/bridal_jaali.png',
      recommendedSide: HandSurfaceSide.palm,
    ),
  ];

  Future<List<MehndiDesign>> loadAllDesigns() async {
    final custom = await loadCustomDesigns();
    return [...custom, ...bundledDesigns];
  }

  Future<List<MehndiDesign>> loadCustomDesigns() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_customDesignsKey);
      if (raw == null || raw.isEmpty) return [];
      final list = (jsonDecode(raw) as List<dynamic>)
          .map((e) => MehndiDesign.fromJson(Map<String, dynamic>.from(e as Map)))
          .where((d) => File(d.path).existsSync())
          .toList();
      return list;
    } catch (_) {
      return [];
    }
  }

  Future<MehndiDesign> saveConvertedCustomDesign({
    required Uint8List pngBytes,
    required String displayNameBn,
    HandSurfaceSide recommendedSide = HandSurfaceSide.palm,
  }) async {
    final dir = await getApplicationDocumentsDirectory();
    final designsDir = Directory('${dir.path}/custom_mehndi_designs');
    if (!designsDir.existsSync()) {
      designsDir.createSync(recursive: true);
    }

    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final id = 'custom_$timestamp';
    final filePath = '${designsDir.path}/$id.png';
    await File(filePath).writeAsBytes(pngBytes, flush: true);

    final design = MehndiDesign(
      id: id,
      name: 'Custom #$timestamp',
      nameBn: displayNameBn,
      category: MehndiCategory.custom,
      source: MehndiDesignSource.localConvertedFile,
      path: filePath,
      recommendedSide: recommendedSide,
      createdAtMillis: timestamp,
    );

    final existing = await loadCustomDesigns();
    final updated = [design, ...existing];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _customDesignsKey,
      jsonEncode(updated.map((d) => d.toJson()).toList()),
    );
    return design;
  }

  Future<void> deleteCustomDesign(String designId) async {
    final existing = await loadCustomDesigns();
    final target = existing.where((d) => d.id == designId).firstOrNull;
    if (target != null) {
      final file = File(target.path);
      if (file.existsSync()) {
        await file.delete();
      }
    }
    final remaining = existing.where((d) => d.id != designId).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _customDesignsKey,
      jsonEncode(remaining.map((d) => d.toJson()).toList()),
    );
  }

  /// Loads raw PNG bytes of any MehndiDesign so they can be uploaded directly
  /// into Android OpenGL ES 3.0 or iOS Metal GPU texture memory.
  Future<Uint8List> loadDesignPngBytes(MehndiDesign design) async {
    switch (design.source) {
      case MehndiDesignSource.bundledAsset:
        final data = await rootBundle.load(design.path);
        return data.buffer.asUint8List();
      case MehndiDesignSource.localConvertedFile:
        return File(design.path).readAsBytes();
      case MehndiDesignSource.remoteCdn:
        throw UnsupportedError('Remote CDN loader can be plugged in via http cache.');
    }
  }
}
