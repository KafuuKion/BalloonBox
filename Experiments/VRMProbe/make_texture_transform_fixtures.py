#!/usr/bin/env python3
"""Generate original VRM 1.0 inputs for the glTF KHR_texture_transform checks.

Writes `transform.vrm` to the output directory: a 0.8 m MToon panel whose base colour is an 8 x 8 checkerboard (one red
corner cell, top-left in the image) with `KHR_texture_transform` scale (2, 2) and rotation 90 degrees (pi / 2).
With the repeat sampler the board shows twice across and down, turned a quarter turn, so the red cell lands in a
different corner of each repeat. `transform-none.vrm` is the same panel without the extension. This script only writes
test inputs; nothing here is compiled into the app.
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


def checker_png():
    """A 256 px checkerboard of 8 x 8 cells, with a red cell in the top-left corner so a turn shows."""
    rows = bytearray()
    for row in range(SIZE):
        rows.append(0)
        for column in range(SIZE):
            cell_x, cell_y = column * 8 // SIZE, row * 8 // SIZE
            if (cell_x, cell_y) == (0, 0):
                rows.extend((230, 40, 40))
            elif (cell_x + cell_y) % 2:
                rows.extend((235, 235, 235))
            else:
                rows.extend((30, 40, 90))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(bytes(rows), 9))
            + chunk(b"IEND", b""))


def panel(with_transform):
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

    toon = {"specVersion": "1.0", "shadeColorFactor": [0.5, 0.5, 0.5], "shadingToonyFactor": 0.95,
            "shadingShiftFactor": -0.45}
    image = view(checker_png())
    document["images"] = [{"bufferView": image, "mimeType": "image/png"}]
    document["samplers"] = [{"magFilter": 9728, "minFilter": 9728, "wrapS": 10497, "wrapT": 10497}]
    document["textures"] = [{"source": 0, "sampler": 0}]
    base = {"index": 0}
    extensionsUsed = [*document.get("extensionsUsed", []), "VRMC_materials_mtoon"]
    if with_transform:
        base["extensions"] = {"KHR_texture_transform": {"scale": [2, 2], "rotation": math.pi / 2}}
        extensionsUsed.append("KHR_texture_transform")
    document["extensionsUsed"] = extensionsUsed
    document["materials"] = [{"name": "Transform", "pbrMetallicRoughness": {"baseColorTexture": base, "metallicFactor": 0},
                              "extensions": {"VRMC_materials_mtoon": toon}}]
    mesh = document["meshes"][0]
    mesh["name"] = "TransformPanel"
    mesh["primitives"] = [{"attributes": attributes, "indices": triangles, "material": 0,
                           "targets": [{"POSITION": still}], "mode": 4}]
    document["buffers"][0]["byteLength"] = len(binary)
    document["extensions"]["VRMC_vrm"]["meta"]["name"] = "BalloonBox Texture Transform Panel"
    return document, binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    for name, with_transform in (("transform", True), ("transform-none", False)):
        data = encode(*panel(with_transform))
        path = output / f"{name}.vrm"
        path.write_bytes(data)
        print(f"{path} ({len(data)} bytes) SHA-256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
