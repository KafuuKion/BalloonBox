#!/usr/bin/env python3
"""Generate original VRM 1.0 inputs for the MToon shading-shift texture checks.

Writes `shift.vrm` to the output directory: a 0.8 m MToon panel (light base colour, dark blue shade colour) whose
`shadingShiftTexture` is a ramp along u plus two bands along v in the red channel (green is the inverse, so a reader
that takes the wrong channel shows). The panel is flat, so without the texture its shade is one value; with
`shadingShiftFactor` 0 and `scale` -2 the light/shade boundary follows the texture instead (shifted =
illumination - 2 r; the key light gives illumination near 0.9, so the boundary runs near r = 0.45). A second file, `shift-none.vrm`, is the same panel without the texture (factor -0.45).
VRM 0.x `_ShadingGradeTexture` has no confirmed conversion (UniVRM's migration does not carry it), so no 0.x file.
This script only writes test inputs; nothing here is compiled into the app.
"""

import argparse
import hashlib
import json
import math
from pathlib import Path
import struct
import sys
import zlib

sys.dont_write_bytecode = True
from make_fixture import align4, build_glb
from make_photo_fixtures import encode

SIZE = 256


def shift_map_png():
    """Red: 0.5 u + 0.5 (0.5 + 0.5 sin(4 pi v)); green: its inverse; blue: 0."""
    rows = bytearray()
    for row in range(SIZE):
        rows.append(0)
        v = (row + 0.5) / SIZE
        for column in range(SIZE):
            u = (column + 0.5) / SIZE
            red = 0.5 * u + 0.5 * (0.5 + 0.5 * math.sin(4 * math.pi * v))
            rows.extend((round(red * 255), round((1 - red) * 255), 0))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(bytes(rows), 9))
            + chunk(b"IEND", b""))

def panel(with_texture):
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

    # The panel faces +Z, VRM 1.0's front, in front of the probe skeleton, weighted to the hips (joint slot 1).
    corners = [(-0.4, 0.8, 0.05), (0.4, 0.8, 0.05), (0.4, 1.6, 0.05), (-0.4, 1.6, 0.05)]
    uvs = [(0, 1), (1, 1), (1, 0), (0, 0)]
    axes = tuple(zip(*corners, strict=True))
    attributes = {
        "POSITION": accessor(5126, "VEC3", 4, bufferView=view(floats(corners), 34962),
                             min=list(map(min, axes)), max=list(map(max, axes))),
        "NORMAL": accessor(5126, "VEC3", 4, bufferView=view(floats([(0, 0, 1)] * 4), 34962)),
        "TEXCOORD_0": accessor(5126, "VEC2", 4, bufferView=view(floats(uvs), 34962)),
        "JOINTS_0": accessor(5121, "VEC4", 4, bufferView=view(bytes([1, 0, 0, 0]) * 4, 34962)),
        "WEIGHTS_0": accessor(5121, "VEC4", 4, normalized=True, bufferView=view(bytes([255, 0, 0, 0]) * 4, 34962)),
    }
    indices = [0, 1, 2, 0, 2, 3]
    triangles = accessor(5123, "SCALAR", 6, bufferView=view(struct.pack("<6H", *indices), 34963), min=[0], max=[3])
    still = accessor(5126, "VEC3", 4, bufferView=view(floats([(0, 0, 0)] * 4), 34962), min=[0, 0, 0], max=[0, 0, 0])

    toon = {"specVersion": "1.0", "shadeColorFactor": [0.08, 0.1, 0.4], "shadingToonyFactor": 0.95,
            "shadingShiftFactor": 0 if with_texture else -0.45}
    if with_texture:
        image = view(shift_map_png())
        document["images"] = [{"bufferView": image, "mimeType": "image/png"}]
        document["samplers"] = [{"magFilter": 9729, "minFilter": 9729, "wrapS": 33071, "wrapT": 33071}]
        document["textures"] = [{"source": 0, "sampler": 0}]
        toon["shadingShiftTexture"] = {"index": 0, "scale": -2}
    document["extensionsUsed"] = [*document.get("extensionsUsed", []), "VRMC_materials_mtoon"]
    document["materials"] = [{"name": "Shift", "pbrMetallicRoughness": {"baseColorFactor": [0.9, 0.85, 0.8, 1],
                                                                        "metallicFactor": 0},
                              "extensions": {"VRMC_materials_mtoon": toon}}]
    mesh = document["meshes"][0]
    mesh["name"] = "ShiftPanel"
    mesh["primitives"] = [{"attributes": attributes, "indices": triangles, "material": 0,
                           "targets": [{"POSITION": still}], "mode": 4}]
    document["buffers"][0]["byteLength"] = len(binary)
    document["extensions"]["VRMC_vrm"]["meta"]["name"] = "BalloonBox Shading Shift Panel"
    return document, binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    for name, with_texture in (("shift", True), ("shift-none", False)):
        data = encode(*panel(with_texture))
        path = output / f"{name}.vrm"
        path.write_bytes(data)
        print(f"{path} ({len(data)} bytes) SHA-256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
