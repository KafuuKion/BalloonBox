#!/usr/bin/env python3
"""Generate original VRM 1.0 inputs for the normal-map checks: a 0.8 m panel with four domes in its normal map.

Writes `bump.vrm` (tangents derived from the texture coordinates) and `bump-tangent.vrm` (the same panel with
an authored TANGENT attribute) to the output directory. With the key light from the upper left, each dome reads
light on its upper-left side and dark on its lower right, in every renderer.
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
DOMES = [(64, 64), (192, 64), (64, 192), (192, 192)]
RADIUS = 48


def normal_map_png():
    """Tangent-space normals, OpenGL convention: x to the right, y to the top of the image."""
    rows = bytearray()
    for row in range(SIZE):
        rows.append(0)
        for column in range(SIZE):
            normal = (0.0, 0.0, 1.0)
            for cx, cy in DOMES:
                dx, dy = column + 0.5 - cx, cy - (row + 0.5)
                if dx * dx + dy * dy < RADIUS * RADIUS:
                    normal = (dx / RADIUS, dy / RADIUS, math.sqrt(RADIUS * RADIUS - dx * dx - dy * dy) / RADIUS)
            rows.extend(round((component + 1) / 2 * 255) for component in normal)

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(bytes(rows), 9))
            + chunk(b"IEND", b""))


def panel(with_tangents):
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
    if with_tangents:
        # The bitangent cross(N, T) * w = +Y points to the top of the image, where v decreases, as glTF has it.
        attributes["TANGENT"] = accessor(5126, "VEC4", 4, bufferView=view(floats([(1, 0, 0, 1)] * 4), 34962))
    indices = [0, 1, 2, 0, 2, 3]
    triangles = accessor(5123, "SCALAR", 6, bufferView=view(struct.pack("<6H", *indices), 34963), min=[0], max=[3])
    still = accessor(5126, "VEC3", 4, bufferView=view(floats([(0, 0, 0)] * 4), 34962), min=[0, 0, 0], max=[0, 0, 0])

    image = view(normal_map_png())
    document["images"] = [{"bufferView": image, "mimeType": "image/png"}]
    document["samplers"] = [{"magFilter": 9729, "minFilter": 9729, "wrapS": 33071, "wrapT": 33071}]
    document["textures"] = [{"source": 0, "sampler": 0}]
    document["materials"] = [{"name": "Domes", "pbrMetallicRoughness": {"baseColorFactor": [0.8, 0.8, 0.8, 1],
                                                                        "metallicFactor": 0},
                              "normalTexture": {"index": 0, "scale": 1}}]
    mesh = document["meshes"][0]
    mesh["name"] = "NormalMapPanel"
    mesh["primitives"] = [{"attributes": attributes, "indices": triangles, "material": 0,
                           "targets": [{"POSITION": still}], "mode": 4}]
    document["buffers"][0]["byteLength"] = len(binary)
    document["extensions"]["VRMC_vrm"]["meta"]["name"] = "BalloonBox Normal Map Panel"
    return document, binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    for name, with_tangents in (("bump", False), ("bump-tangent", True)):
        data = encode(*panel(with_tangents))
        path = output / f"{name}.vrm"
        path.write_bytes(data)
        print(f"{path} ({len(data)} bytes) SHA-256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
