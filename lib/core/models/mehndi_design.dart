import 'package:flutter/foundation.dart';

import '../math/hand_mesh_topology.dart';

enum MehndiCategory {
  all('সব ডিজাইন'),
  bridal('ব্রাইডাল'),
  arabic('অ্যারাবিক'),
  minimal('মিনিমাল'),
  backHand('হাতের পিঠ'),
  custom('আমার ডিজাইন');

  const MehndiCategory(this.labelBn);
  final String labelBn;
}

enum MehndiDesignSource {
  bundledAsset,
  localConvertedFile,
  remoteCdn,
}

@immutable
class MehndiDesign {
  const MehndiDesign({
    required this.id,
    required this.name,
    required this.nameBn,
    required this.category,
    required this.source,
    required this.path,
    this.glbUrl,
    this.recommendedSide = HandSurfaceSide.palm,
    this.createdAtMillis,
  });

  final String id;
  final String name;
  final String nameBn;
  final MehndiCategory category;
  final MehndiDesignSource source;
  /// Asset path (for bundledAsset), local file path (for localConvertedFile),
  /// or HTTPS URL served from Cloudflare R2 Worker (for remoteCdn).
  final String path;
  /// Optional 3D glTF 2.0 (.glb) hand model URL hosted in Cloudflare R2.
  final String? glbUrl;
  final HandSurfaceSide recommendedSide;
  final int? createdAtMillis;

  bool get isCustom => source == MehndiDesignSource.localConvertedFile;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'nameBn': nameBn,
        'category': category.name,
        'source': source.name,
        'path': path,
        'glbUrl': glbUrl,
        'recommendedSide': recommendedSide.id,
        'createdAtMillis': createdAtMillis,
      };

  factory MehndiDesign.fromJson(Map<String, dynamic> json) {
    return MehndiDesign(
      id: json['id'] as String,
      name: json['name'] as String,
      nameBn: (json['nameBn'] as String?) ?? (json['name'] as String),
      category: MehndiCategory.values.firstWhere(
        (c) => c.name == json['category'],
        orElse: () => MehndiCategory.custom,
      ),
      source: MehndiDesignSource.values.firstWhere(
        (s) => s.name == json['source'],
        orElse: () => MehndiDesignSource.localConvertedFile,
      ),
      path: json['path'] as String,
      glbUrl: json['glbUrl'] as String?,
      recommendedSide: HandSurfaceSide.fromId(json['recommendedSide'] as String?),
      createdAtMillis: json['createdAtMillis'] as int?,
    );
  }
}
