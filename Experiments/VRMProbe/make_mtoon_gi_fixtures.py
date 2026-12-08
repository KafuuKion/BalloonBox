#!/usr/bin/env python3
"""Generate original VRM 1.0 and 0.x inputs contrasting MToon GI equalization and light-colour attenuation.

Writes to the output directory:
- `gi-0.vrm`: VRM 1.0 MToon sphere with `giEqualizationFactor` = 0.0 (directional GI gradient across normals).
- `gi-1.vrm`: VRM 1.0 MToon sphere with `giEqualizationFactor` = 1.0 (uniform equalized GI across normals).
- `gi-legacy-0.vrm`: VRM 0.x MToon sphere with `_IndirectLightIntensity` = 1.0 (migrates to `giEqualization` = 0.0).
- `gi-legacy-1.vrm`: VRM 0.x MToon sphere with `_IndirectLightIntensity` = 0.0 (migrates to `giEqualization` = 1.0).
- `atten-0.vrm`: VRM 0.x MToon sphere with `_LightColorAttenuation` = 0.0 (coloured lights tint the surface).
- `atten-1.vrm`: VRM 0.x MToon sphere with `_LightColorAttenuation` = 1.0 (lights desaturated toward luminance).

This script only writes test inputs; nothing here is compiled into the app.
"""

import argparse
import hashlib
import json
import math
from pathlib import Path
import struct
import sys

sys.dont_write_bytecode = True
from make_fixture import align4, build_glb
from make_photo_fixtures import encode, set_legacy_extension


def srgb_to_linear(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def sphere_mesh(center=(0.0, 1.2, 0.0), radius=0.45, rings=18, sectors=28):
    positions, normals, uvs, indices = [], [], [], []
    cx, cy, cz = center
    for r in range(rings + 1):
        phi = math.pi * r / rings
        y = math.cos(phi)
        sin_phi = math.sin(phi)
        v = r / rings
        for s in range(sectors + 1):
            theta = 2.0 * math.pi * s / sectors
            x = sin_phi * math.sin(theta)
            z = sin_phi * math.cos(theta)
            positions.append((cx + radius * x, cy + radius * y, cz + radius * z))
            normals.append((x, y, z))
            uvs.append((s / sectors, v))
    stride = sectors + 1
    for r in range(rings):
        for s in range(sectors):
            a = r * stride + s
            b = a + stride
            if r > 0:
                indices.extend((a, b, a + 1))
            if r < rings - 1:
                indices.extend((a + 1, b, b + 1))
    return positions, normals, uvs, indices


def modern_sphere(gi_equalization):
    source = build_glb()
    json_size = struct.unpack_from("<I", source, 12)[0]
    document = json.loads(source[20:20 + json_size])
    binary = bytearray(source[28 + json_size:])

    def view(raw, target=None):
        align4(binary)
        properties = {"buffer": 0, "byteOffset": len(binary), "byteLength": len(raw)}
        if target is not None:
            properties["target"] = target
        binary.extend(raw)
        document["bufferViews"].append(properties)
        return len(document["bufferViews"]) - 1

    def accessor(component, kind, count, **properties):
        document["accessors"].append({"componentType": component, "type": kind, "count": count, **properties})
        return len(document["accessors"]) - 1

    def floats(values):
        return struct.pack(f"<{sum(len(v) for v in values)}f", *(c for v in values for c in v))

    positions, normals, uvs, indices = sphere_mesh()
    count = len(positions)
    axes = tuple(zip(*positions, strict=True))
    attributes = {
        "POSITION": accessor(5126, "VEC3", count, bufferView=view(floats(positions), 34962),
                             min=list(map(min, axes)), max=list(map(max, axes))),
        "NORMAL": accessor(5126, "VEC3", count, bufferView=view(floats(normals), 34962)),
        "TEXCOORD_0": accessor(5126, "VEC2", count, bufferView=view(floats(uvs), 34962)),
        "JOINTS_0": accessor(5121, "VEC4", count, bufferView=view(bytes([1, 0, 0, 0]) * count, 34962)),
        "WEIGHTS_0": accessor(5121, "VEC4", count, normalized=True, bufferView=view(bytes([255, 0, 0, 0]) * count, 34962)),
    }
    triangles = accessor(5123, "SCALAR", len(indices),
                         bufferView=view(struct.pack(f"<{len(indices)}H", *indices), 34963),
                         min=[0], max=[count - 1])
    still = accessor(5126, "VEC3", count, bufferView=view(floats([(0.0, 0.0, 0.0)] * count), 34962),
                     min=[0, 0, 0], max=[0, 0, 0])

    shade_srgb = (0.35, 0.4, 0.5)
    toon = {
        "specVersion": "1.0",
        "shadeColorFactor": [round(srgb_to_linear(c), 6) for c in shade_srgb],
        "shadingShiftFactor": -0.15,
        "shadingToonyFactor": 0.85,
        "giEqualizationFactor": gi_equalization,
    }
    document["extensionsUsed"] = [*document.get("extensionsUsed", []), "VRMC_materials_mtoon"]
    document["materials"] = [{
        "name": "MToonGI",
        "pbrMetallicRoughness": {"baseColorFactor": [0.85, 0.85, 0.85, 1.0], "metallicFactor": 0},
        "extensions": {"VRMC_materials_mtoon": toon},
    }]
    mesh = document["meshes"][0]
    mesh["name"] = "GISphere"
    mesh["primitives"] = [{
        "attributes": attributes, "indices": triangles, "material": 0,
        "targets": [{"POSITION": still}], "mode": 4,
    }]
    document["buffers"][0]["byteLength"] = len(binary)
    document["extensions"]["VRMC_vrm"]["meta"]["name"] = "BalloonBox MToon GI Sphere"
    return document, binary


def legacy_sphere(indirect_intensity, light_color_attenuation):
    document, binary = modern_sphere(gi_equalization=1.0 - indirect_intensity)
    document["materials"][0].pop("extensions")
    document["extensionsUsed"] = [name for name in document.get("extensionsUsed", []) if name != "VRMC_materials_mtoon"]
    set_legacy_extension(document)
    document["extensions"]["VRM"]["materialProperties"] = [{
        "name": "MToonGI",
        "shader": "VRM/MToon",
        "renderQueue": 2000,
        "floatProperties": {
            "_ShadeShift": 0.0,
            "_ShadeToony": 0.7,
            "_IndirectLightIntensity": indirect_intensity,
            "_LightColorAttenuation": light_color_attenuation,
            "_Cutoff": 0.5,
        },
        "vectorProperties": {
            "_Color": [0.85, 0.85, 0.85, 1.0],
            "_ShadeColor": [0.35, 0.4, 0.5, 1.0],
        },
        "textureProperties": {},
        "keywordMap": {},
        "tagMap": {"RenderType": "Opaque"},
    }]
    return document, binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    fixtures = (
        ("gi-0", lambda: modern_sphere(0.0)),
        ("gi-1", lambda: modern_sphere(1.0)),
        ("gi-legacy-0", lambda: legacy_sphere(1.0, 0.0)),
        ("gi-legacy-1", lambda: legacy_sphere(0.0, 0.0)),
        ("atten-0", lambda: legacy_sphere(0.0, 0.0)),
        ("atten-1", lambda: legacy_sphere(0.0, 1.0)),
    )
    for name, make in fixtures:
        data = encode(*make())
        path = output / f"{name}.vrm"
        path.write_bytes(data)
        print(f"{path} ({len(data)} bytes) SHA-256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
