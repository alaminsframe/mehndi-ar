"""Generates spec-compliant glTF 2.0 binary (.glb) 3D anatomical Hand UV Mesh
models + Cloudflare R2 asset bundle (designs + catalog.json)."""
import json
import math
import os
import shutil
import struct

ROOT = "/home/antigravity/mehndi_ar"
R2_DIR = os.path.join(ROOT, "backend", "r2-assets")
MODELS_DIR = os.path.join(R2_DIR, "models")
DESIGNS_DIR = os.path.join(R2_DIR, "designs")
os.makedirs(MODELS_DIR, exist_ok=True)
os.makedirs(DESIGNS_DIR, exist_ok=True)

# Canonical 21 landmarks matching HandMeshTopology & HandMeshBuilder
LANDMARKS_UV = [
    (0.50, 0.86, 0.00),  # 0 WRIST
    (0.30, 0.78, 0.01),  # 1 THUMB_CMC
    (0.20, 0.68, 0.02),  # 2 THUMB_MCP
    (0.13, 0.56, 0.02),  # 3 THUMB_IP
    (0.09, 0.45, 0.01),  # 4 THUMB_TIP
    (0.34, 0.48, 0.02),  # 5 INDEX_MCP
    (0.32, 0.34, 0.02),  # 6 INDEX_PIP
    (0.31, 0.22, 0.01),  # 7 INDEX_DIP
    (0.30, 0.12, 0.00),  # 8 INDEX_TIP
    (0.48, 0.45, 0.03),  # 9 MIDDLE_MCP
    (0.48, 0.29, 0.02),  # 10 MIDDLE_PIP
    (0.48, 0.17, 0.01),  # 11 MIDDLE_DIP
    (0.48, 0.06, 0.00),  # 12 MIDDLE_TIP
    (0.62, 0.47, 0.02),  # 13 RING_MCP
    (0.63, 0.32, 0.02),  # 14 RING_PIP
    (0.64, 0.20, 0.01),  # 15 RING_DIP
    (0.65, 0.10, 0.00),  # 16 RING_TIP
    (0.74, 0.52, 0.01),  # 17 PINKY_MCP
    (0.77, 0.39, 0.01),  # 18 PINKY_PIP
    (0.79, 0.29, 0.00),  # 19 PINKY_DIP
    (0.81, 0.20, 0.00),  # 20 PINKY_TIP
]

FINGERS = [
    ([1, 2, 3, 4], 0.048),
    ([5, 6, 7, 8], 0.042),
    ([9, 10, 11, 12], 0.044),
    ([13, 14, 15, 16], 0.041),
    ([17, 18, 19, 20], 0.034),
]


def build_3d_hand_mesh():
    positions = []
    normals = []
    uvs = []
    indices = []

    def add_vert(u, v, z_bulge):
        # Map canonical UV into centered right-handed 3D meter-ish coordinates
        x = (u - 0.50) * 1.0
        y = (0.50 - v) * 1.25
        z = z_bulge
        idx = len(positions)
        positions.append((x, y, z))
        normals.append((0.0, 0.0, 1.0))
        uvs.append((u, v))
        return idx

    # Palm radial mesh with subtle 3D dome curvature
    cx, cy = 0.50, 0.66
    c_idx = add_vert(cx, cy, 0.045)
    ring = [
        (0.35, 0.87, 0.015),
        (0.30, 0.78, 0.020),
        (0.22, 0.68, 0.018),
        (0.34, 0.48, 0.025),
        (0.48, 0.45, 0.030),
        (0.62, 0.47, 0.025),
        (0.74, 0.52, 0.018),
        (0.76, 0.70, 0.015),
        (0.65, 0.87, 0.015),
    ]
    mid_ring = [add_vert((cx + u) * 0.5, (cy + v) * 0.5, 0.036) for u, v, _ in ring]
    out_ring = [add_vert(u, v, z) for u, v, z in ring]
    n = len(ring)
    for i in range(n):
        nxt = (i + 1) % n
        indices.extend([c_idx, mid_ring[i], mid_ring[nxt]])
        indices.extend([mid_ring[i], out_ring[i], out_ring[nxt]])
        indices.extend([mid_ring[i], out_ring[nxt], mid_ring[nxt]])

    # Wrist cuff extension
    fl = add_vert(0.36, 0.97, 0.005)
    fr = add_vert(0.64, 0.97, 0.005)
    indices.extend([out_ring[0], fl, fr, out_ring[0], fr, out_ring[-1]])

    # 3D Cylindrical curved ribbons for all 5 fingers
    for chain, base_hw in FINGERS:
        for seg in range(len(chain) - 1):
            ua, va, za = LANDMARKS_UV[chain[seg]]
            ub, vb, zb = LANDMARKS_UV[chain[seg + 1]]
            dx, dy = ub - ua, vb - va
            length = max(1e-4, math.hypot(dx, dy))
            nx, ny = -dy / length, dx / length
            hw_a = base_hw * (1.0 - seg * 0.14)
            hw_b = base_hw * (1.0 - (seg + 1) * 0.16)

            a_l = add_vert(ua - nx * hw_a, va - ny * hw_a, za)
            a_c = add_vert(ua, va, za + 0.022)
            a_r = add_vert(ua + nx * hw_a, va + ny * hw_a, za)
            b_l = add_vert(ub - nx * hw_b, vb - ny * hw_b, zb)
            b_c = add_vert(ub, vb, zb + 0.018)
            b_r = add_vert(ub + nx * hw_b, vb + ny * hw_b, zb)

            indices.extend([a_l, b_l, b_c, a_l, b_c, a_c])
            indices.extend([a_c, b_c, b_r, a_c, b_r, a_r])

    return positions, normals, uvs, indices


def write_glb(out_path, texture_png_path=None):
    positions, normals, uvs, indices = build_3d_hand_mesh()

    pos_bytes = b"".join(struct.pack("<3f", *p) for p in positions)
    nrm_bytes = b"".join(struct.pack("<3f", *n) for n in normals)
    uv_bytes = b"".join(struct.pack("<2f", *t) for t in uvs)
    idx_bytes = b"".join(struct.pack("<H", i) for i in indices)
    if len(idx_bytes) % 4 != 0:
        idx_bytes += b"\x00" * (4 - (len(idx_bytes) % 4))

    tex_bytes = b""
    if texture_png_path and os.path.exists(texture_png_path):
        with open(texture_png_path, "rb") as f:
            tex_bytes = f.read()
        if len(tex_bytes) % 4 != 0:
            tex_bytes += b"\x00" * (4 - (len(tex_bytes) % 4))

    bin_blob = pos_bytes + nrm_bytes + uv_bytes + idx_bytes + tex_bytes

    off_pos = 0
    off_nrm = off_pos + len(pos_bytes)
    off_uv = off_nrm + len(nrm_bytes)
    off_idx = off_uv + len(uv_bytes)
    off_tex = off_idx + len(idx_bytes)

    min_p = [min(p[k] for p in positions) for k in range(3)]
    max_p = [max(p[k] for p in positions) for k in range(3)]

    buffer_views = [
        {"buffer": 0, "byteOffset": off_pos, "byteLength": len(pos_bytes), "target": 34962},
        {"buffer": 0, "byteOffset": off_nrm, "byteLength": len(nrm_bytes), "target": 34962},
        {"buffer": 0, "byteOffset": off_uv, "byteLength": len(uv_bytes), "target": 34962},
        {"buffer": 0, "byteOffset": off_idx, "byteLength": len(indices) * 2, "target": 34963},
    ]

    material = {
        "name": "MehndiHandMaterial",
        "doubleSided": True,
        "alphaMode": "BLEND" if tex_bytes else "OPAQUE",
        "pbrMetallicRoughness": {
            "baseColorFactor": [1.0, 1.0, 1.0, 1.0] if tex_bytes else [0.85, 0.65, 0.52, 1.0],
            "metallicFactor": 0.0,
            "roughnessFactor": 0.85,
        },
    }

    gltf = {
        "asset": {"version": "2.0", "generator": "MehndiAR-GLB-Builder/1.0"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0, "name": "CanonicalMehndiHand3D"}],
        "meshes": [
            {
                "name": "MehndiHandMesh",
                "primitives": [
                    {
                        "attributes": {"POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2},
                        "indices": 3,
                        "material": 0,
                    }
                ],
            }
        ],
        "materials": [material],
        "buffers": [{"byteLength": len(bin_blob)}],
        "bufferViews": buffer_views,
        "accessors": [
            {
                "bufferView": 0,
                "componentType": 5126,
                "count": len(positions),
                "type": "VEC3",
                "min": min_p,
                "max": max_p,
            },
            {
                "bufferView": 1,
                "componentType": 5126,
                "count": len(normals),
                "type": "VEC3",
            },
            {
                "bufferView": 2,
                "componentType": 5126,
                "count": len(uvs),
                "type": "VEC2",
            },
            {
                "bufferView": 3,
                "componentType": 5123,
                "count": len(indices),
                "type": "SCALAR",
            },
        ],
    }

    if tex_bytes:
        buffer_views.append(
            {"buffer": 0, "byteOffset": off_tex, "byteLength": len(tex_bytes)}
        )
        gltf["images"] = [{"bufferView": 4, "mimeType": "image/png"}]
        gltf["samplers"] = [{"magFilter": 9729, "minFilter": 9987, "wrapS": 33071, "wrapT": 33071}]
        gltf["textures"] = [{"sampler": 0, "source": 0}]
        material["pbrMetallicRoughness"]["baseColorTexture"] = {"index": 0}

    json_bytes = json.dumps(gltf, separators=(",", ":")).encode("utf-8")
    if len(json_bytes) % 4 != 0:
        json_bytes += b" " * (4 - (len(json_bytes) % 4))

    total_length = 12 + 8 + len(json_bytes) + 8 + len(bin_blob)
    header = struct.pack("<4sII", b"glTF", 2, total_length)
    json_chunk = struct.pack("<I4s", len(json_bytes), b"JSON") + json_bytes
    bin_chunk = struct.pack("<I4s", len(bin_blob), b"BIN\x00") + bin_blob

    with open(out_path, "wb") as f:
        f.write(header + json_chunk + bin_chunk)
    print(f"Wrote {out_path} ({total_length // 1024} KB)")


def main():
    # 1. Copy high-res built-in designs into R2 upload bundle
    designs_meta = [
        ("royal_mandala", "Royal Mandala", "রয়্যাল মন্ডলা", "bridal", "palm", "royal_mandala.png"),
        ("arabic_vine", "Arabic Vine", "অ্যারাবিক লতা", "arabic", "palm", "arabic_vine.png"),
        ("lotus_palm", "Sacred Lotus", "পদ্ম ফুল", "bridal", "palm", "lotus_palm.png"),
        ("floral_backhand", "Haath Phool", "হাতফুল (পিঠ)", "backHand", "back", "floral_backhand.png"),
        ("minimal_rings", "Minimalist Chic", "মিনিমাল ডিজাইন", "minimal", "back", "minimal_rings.png"),
        ("bridal_jaali", "Bridal Jaali", "ব্রাইডাল জালি", "bridal", "palm", "bridal_jaali.png"),
    ]

    catalog_designs = []
    for did, name, name_bn, cat, side, fname in designs_meta:
        src = os.path.join(ROOT, "assets", "designs", fname)
        dst = os.path.join(DESIGNS_DIR, fname)
        shutil.copy2(src, dst)
        catalog_designs.append({
            "id": did,
            "name": name,
            "nameBn": name_bn,
            "category": cat,
            "recommendedSide": side,
            "textureKey": f"designs/{fname}",
            "glbKey": f"models/{did}_hand.glb",
        })

    # 2. Build base 3D Hand Mesh .glb + per-design textured .glb files for R2!
    write_glb(os.path.join(MODELS_DIR, "mehndi_hand_base.glb"))
    for did, _, _, _, _, fname in designs_meta:
        write_glb(
            os.path.join(MODELS_DIR, f"{did}_hand.glb"),
            texture_png_path=os.path.join(DESIGNS_DIR, fname),
        )

    catalog = {
        "version": 1,
        "baseModelGlbKey": "models/mehndi_hand_base.glb",
        "designs": catalog_designs,
    }
    catalog_path = os.path.join(R2_DIR, "catalog.json")
    with open(catalog_path, "w", encoding="utf-8") as f:
        json.dump(catalog, f, ensure_ascii=False, indent=2)
    print(f"Wrote {catalog_path}")


if __name__ == "__main__":
    main()
