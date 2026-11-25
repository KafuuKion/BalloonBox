#!/usr/bin/env python3
"""Generate a VRM 1.0 reference for glTF texture, alpha and vertex color."""

import argparse
import hashlib
import json
from pathlib import Path
import struct
import sys
import zlib

sys.dont_write_bytecode = True
from make_fixture import align4, build_glb
from make_look_at_fixtures import add_accessor, add_vectors
from make_photo_fixtures import encode


def rgba_png():
    def chunk(kind, payload):
        return (struct.pack(">I", len(payload)) + kind + payload
                + struct.pack(">I", zlib.crc32(kind + payload)))

    # PNG scanlines start at the upper left, matching glTF TEXCOORD_0 here.
    rows = bytes([0, 244, 80, 24, 0, 16, 176, 240, 64,
                  0, 12, 72, 240, 128, 236, 45, 170, 255])
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">2I5B", 2, 2, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def material_reference():
    source = build_glb()
    json_length = struct.unpack_from("<I", source, 12)[0]
    document = json.loads(source[20:20 + json_length])

    document.pop("skins")
    document["nodes"][10].pop("skin")
    document["nodes"][10]["name"] = "Material planes"
    avatar = document["extensions"]["VRMC_vrm"]
    avatar.pop("expressions")
    avatar["meta"]["name"] = "BalloonBox material reference"
    document["accessors"] = []
    document["bufferViews"] = []
    binary = bytearray()
    png = rgba_png()
    document["bufferViews"].append({"buffer": 0, "byteOffset": 0, "byteLength": len(png)})
    binary.extend(png)
    document["images"] = [{"bufferView": 0, "mimeType": "image/png"}]
    document["samplers"] = [{"magFilter": 9728, "minFilter": 9728, "wrapS": 33071, "wrapT": 33071}]
    document["textures"] = [{"sampler": 0, "source": 0}]

    indices = add_accessor(document, binary, 5121, "SCALAR", 6, bytes([0, 2, 1, 0, 3, 2]),
                           target=34963, min=[0], max=[3])
    uv = add_accessor(document, binary, 5126, "VEC2", 4, struct.pack("<8f", 0, 0, 1, 0, 1, 1, 0, 1),
                      target=34962)
    tint = add_accessor(document, binary, 5121, "VEC4", 4, bytes([255, 128, 64, 255] * 4),
                        normalized=True, target=34962)
    document["materials"] = []
    primitives = []

    def quad(name, mode, center_x, z, half_width, half_height, factor, *, textured=False, colors=False):
        top, bottom = 1.10 + half_height, 1.10 - half_height
        left, right = center_x - half_width, center_x + half_width
        position = add_vectors(document, binary, [(left, top, z), (right, top, z), (right, bottom, z), (left, bottom, z)])
        attributes = {"POSITION": position}
        pbr = {"baseColorFactor": factor, "metallicFactor": 0}
        if textured:
            pbr["baseColorTexture"] = {"index": 0}
            attributes["TEXCOORD_0"] = uv
        if colors:
            attributes["COLOR_0"] = tint
        material = {"name": name, "doubleSided": True, "alphaMode": mode, "pbrMetallicRoughness": pbr}
        if mode == "MASK":
            material["alphaCutoff"] = .5
        primitives.append({"attributes": attributes, "indices": indices, "material": len(document["materials"])})
        document["materials"].append(material)

    identity = [1, 1, 1, 1]
    quad("Opaque rear board", "OPAQUE", 0, -.15, 1.75, .40, [.10, .72, .20, 1])
    quad("Texture opaque", "OPAQUE", -1.35, .15, .36, .36, identity, textured=True)
    quad("Texture mask", "MASK", -.45, .15, .36, .36, identity, textured=True)
    quad("Texture blend", "BLEND", .45, .15, .36, .36, identity, textured=True)
    quad("Color multiplier", "OPAQUE", 1.35, .15, .36, .36, [.50, .80, 1, 1], textured=True, colors=True)

    document["meshes"] = [{"name": "Material planes", "primitives": primitives}]
    align4(binary)
    document["buffers"] = [{"byteLength": len(binary)}]
    return encode(document, binary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    path = output / "material-1.vrm"
    payload = material_reference()
    path.write_bytes(payload)
    print(f"{path} ({len(payload)} bytes) SHA-256 {hashlib.sha256(payload).hexdigest()}")


if __name__ == "__main__":
    main()
