import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/config/backend_config.dart';
import '../core/math/hand_mesh_topology.dart';
import '../core/models/mehndi_design.dart';

/// Scalable Design Repository managing:
///  1. Bundled lightweight default Mehndi designs (`assets/designs/*.png`)
///  2. User-uploaded & auto-converted 3D Mehndi textures stored locally
///  3. Free-tier Cloudflare R2 + Cloudflare Worker remote catalog (`.glb` + textures)
///     with transparent local disk caching for instant offline reloads.
class DesignRepository {
  static const _customDesignsKey = 'mehndi_ar_custom_designs_v1';
  static const _cachedRemoteCatalogKey = 'mehndi_ar_r2_catalog_cache_v1';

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
    final remoteCached = await _loadCachedRemoteDesigns();
    return _mergeDesigns(custom: custom, remote: remoteCached);
  }

  /// Fetches the live catalog (`/api/catalog`) from the Cloudflare R2 Worker backend,
  /// updates the local metadata cache, and returns the merged design list.
  Future<List<MehndiDesign>?> syncRemoteCatalogFromR2() async {
    final uri = BackendConfig.catalogUri;
    if (uri == null) return null;

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(uri);
      final resp = await req.close().timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) return null;

      final body = await resp.transform(utf8.decoder).join();
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final rawList = (decoded['designs'] as List<dynamic>?) ?? const [];

      final remoteDesigns = <MehndiDesign>[];
      for (final item in rawList) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        final id = map['id'] as String?;
        final textureUrl = map['textureUrl'] as String?;
        if (id == null || textureUrl == null) continue;

        remoteDesigns.add(
          MehndiDesign(
            id: id,
            name: (map['name'] as String?) ?? id,
            nameBn: (map['nameBn'] as String?) ?? (map['name'] as String?) ?? id,
            category: MehndiCategory.values.firstWhere(
              (c) => c.name == map['category'],
              orElse: () => MehndiCategory.bridal,
            ),
            source: MehndiDesignSource.remoteCdn,
            path: textureUrl,
            glbUrl: map['glbUrl'] as String?,
            recommendedSide:
                HandSurfaceSide.fromId(map['recommendedSide'] as String?),
          ),
        );
      }

      if (remoteDesigns.isNotEmpty) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          _cachedRemoteCatalogKey,
          jsonEncode(remoteDesigns.map((d) => d.toJson()).toList()),
        );
      }

      final custom = await loadCustomDesigns();
      return _mergeDesigns(custom: custom, remote: remoteDesigns);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  List<MehndiDesign> _mergeDesigns({
    required List<MehndiDesign> custom,
    required List<MehndiDesign> remote,
  }) {
    final seen = <String>{};
    final out = <MehndiDesign>[];
    for (final d in [...custom, ...remote, ...bundledDesigns]) {
      if (seen.add(d.id)) {
        out.add(d);
      }
    }
    return out;
  }

  Future<List<MehndiDesign>> _loadCachedRemoteDesigns() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cachedRemoteCatalogKey);
      if (raw == null || raw.isEmpty) return [];
      return (jsonDecode(raw) as List<dynamic>)
          .map((e) => MehndiDesign.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return [];
    }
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

  /// Loads raw PNG bytes of any MehndiDesign (bundled asset, local custom file,
  /// or Cloudflare R2 remote texture with local disk cache) for GPU upload.
  Future<Uint8List> loadDesignPngBytes(MehndiDesign design) async {
    switch (design.source) {
      case MehndiDesignSource.bundledAsset:
        final data = await rootBundle.load(design.path);
        return data.buffer.asUint8List();
      case MehndiDesignSource.localConvertedFile:
        return File(design.path).readAsBytes();
      case MehndiDesignSource.remoteCdn:
        return _fetchOrReadCachedR2Bytes(design.id, design.path);
    }
  }

  Future<Uint8List> _fetchOrReadCachedR2Bytes(String id, String url) async {
    final dir = await getApplicationDocumentsDirectory();
    final cacheDir = Directory('${dir.path}/r2_texture_cache');
    if (!cacheDir.existsSync()) {
      cacheDir.createSync(recursive: true);
    }
    final cacheFile = File('${cacheDir.path}/$id.png');
    if (cacheFile.existsSync()) {
      return cacheFile.readAsBytes();
    }

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse(url));
      final resp = await req.close().timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) {
        throw HttpException('R2 asset HTTP ${resp.statusCode}');
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in resp) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      await cacheFile.writeAsBytes(bytes, flush: true);
      return bytes;
    } catch (_) {
      // Fallback to bundled copy if offline & matching ID exists
      final fallback = bundledDesigns.where((b) => b.id == id).firstOrNull;
      if (fallback != null) {
        final data = await rootBundle.load(fallback.path);
        return data.buffer.asUint8List();
      }
      rethrow;
    } finally {
      client.close(force: true);
    }
  }
}
