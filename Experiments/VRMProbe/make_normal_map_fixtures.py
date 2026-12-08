#!/usr/bin/env python3
"""Generate original VRM 1.0 inputs for the normal-map checks: a 0.8 m panel with four domes in its normal map.

Writes to the output directory:
- `bump.vrm`: tangents derived from the texture coordinates;
- `bump-tangent.vrm`: the same panel with an authored TANGENT attribute (w = +1);
- `bump-mtoon.vrm`: the 1.0 panel as an MToon material, the baseline for the 0.x file;
- `bump-legacy.vrm`: VRM 0.x MToon with `_BumpMap` and `_BumpScale` and no glTF `normalTexture`;
- `pose-tilt-x/` and `pose-tilt-y/` (`pose-1.vrm`, `pose-0.vrm`): the `--offscreen-vrm-photo-check` fixtures with a constant
  tilt normal map on the moving arm, for the skinned tangent check;
- `bump-transform.vrm`: the 1.0 panel with `KHR_texture_transform` (scale 2, rotation 90 degrees, repeat wrap) on
  the normal texture. The domes are round, so tangents derived from the transformed UVs keep each dome lit from the
  upper left; tangents that ignored the transform would light it from 90 degrees off.
With the key light from the upper left, each dome reads light on its upper-left side and dark on its lower right,
in every renderer.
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
from make_photo_fixtures import encode, photo_geometry, set_legacy_extension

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


def panel(with_tangents=False, toon=False, transform=False):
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
    wrap = 10497 if transform else 33071
    document["samplers"] = [{"magFilter": 9729, "minFilter": 9729, "wrapS": wrap, "wrapT": wrap}]
    document["textures"] = [{"source": 0, "sampler": 0}]
    normal = {"index": 0, "scale": 1}
    material = {"name": "Domes", "pbrMetallicRoughness": {"baseColorFactor": [0.8, 0.8, 0.8, 1], "metallicFactor": 0},
                "normalTexture": normal}
    used = list(document.get("extensionsUsed", []))
    if transform:
        normal["extensions"] = {"KHR_texture_transform": {"scale": [2, 2], "rotation": math.pi / 2}}
        used.append("KHR_texture_transform")
    if toon:
        material["extensions"] = {"VRMC_materials_mtoon": {"specVersion": "1.0", "shadeColorFactor": [0.214] * 3,
                                                           "shadingToonyFactor": 0.825, "shadingShiftFactor": -0.475}}
        used.append("VRMC_materials_mtoon")
    document["extensionsUsed"] = used
    document["materials"] = [material]
    mesh = document["meshes"][0]
    mesh["name"] = "NormalMapPanel"
    mesh["primitives"] = [{"attributes": attributes, "indices": triangles, "material": 0,
                           "targets": [{"POSITION": still}], "mode": 4}]
    document["buffers"][0]["byteLength"] = len(binary)
    document["extensions"]["VRMC_vrm"]["meta"]["name"] = "BalloonBox Normal Map Panel"
    return document, binary


def legacy_panel():
    """VRM 0.x (shade limit 0.3, toony 0.5 migrate to the 1.0 shift -0.475, toony 0.825 and sRGB 0.5 to linear 0.214
    in `bump-mtoon.vrm`, so both should render alike): the normal map only through MToon's `_BumpMap` and `_BumpScale`, not the glTF `normalTexture`."""
    document, binary = panel(toon=True)
    document["materials"][0].pop("normalTexture")
    document["materials"][0].pop("extensions")
    document["extensionsUsed"] = [name for name in document.get("extensionsUsed", []) if name != "VRMC_materials_mtoon"]
    set_legacy_extension(document)
    document["extensions"]["VRM"]["materialProperties"] = [{
        "name": "Domes", "shader": "VRM/MToon", "renderQueue": 2000,
        "floatProperties": {"_BumpScale": 1, "_ShadeShift": 0.3, "_ShadeToony": 0.5, "_Cutoff": 0.5},
        "vectorProperties": {"_Color": [0.8, 0.8, 0.8, 1], "_ShadeColor": [0.5, 0.5, 0.5, 1]},
        "textureProperties": {"_BumpMap": 0},
        "keywordMap": {"_NORMALMAP": True},
        "tagMap": {"RenderType": "Opaque"},
    }]
    return document, binary


def tilt_png(normal):
    """A 4 x 4 normal map with one constant tangent-space normal everywhere."""
    pixel = bytes(round((component + 1) / 2 * 255) for component in normal)
    rows = b"".join(b"\x00" + pixel * 4 for _ in range(4))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 4, 4, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def pose_fixture(normal, version):
    """The `--offscreen-vrm-photo-check` pose fixture with a constant-tilt normal map on the moving arm triangle.

    The check turns the arm 90 degrees counterclockwise about Z (its first vertex goes from (-0.25, -0.70) to
    (-1.25, 0.30)), so skinned tangents make a tilt toward +X (the arm's tangent) lean toward +Y afterwards. A
    fixture with the tilt toward +Y in the rest pose is therefore the reference for the posed arm of the +X one.
    """
    document, binary = photo_geometry()
    mesh = document["meshes"][0]

    def view(raw, target=None):
        align4(binary)
        properties = {"buffer": 0, "byteOffset": len(binary), "byteLength": len(raw)}
        if target is not None:
            properties["target"] = target
        binary.extend(raw)
        document["bufferViews"].append(properties)
        return len(document["bufferViews"]) - 1

    def accessor(component, kind, count, bufferView):
        document["accessors"].append({"componentType": component, "type": kind, "count": count, "bufferView": bufferView})
        return len(document["accessors"]) - 1

    attributes = mesh["primitives"][0]["attributes"]
    attributes["NORMAL"] = accessor(5126, "VEC3", 3, view(struct.pack("<9f", 0, 0, 1, 0, 0, 1, 0, 0, 1), 34962))
    attributes["TEXCOORD_0"] = accessor(5126, "VEC2", 3, view(struct.pack("<6f", 0, 1, 0, 0, 1, 1), 34962))
    document["images"] = [{"bufferView": view(tilt_png(normal)), "mimeType": "image/png"}]
    document["samplers"] = [{"magFilter": 9729, "minFilter": 9729, "wrapS": 33071, "wrapT": 33071}]
    document["textures"] = [{"source": 0, "sampler": 0}]
    document["materials"][mesh["primitives"][0]["material"]]["normalTexture"] = {"index": 0, "scale": 1}
    document["buffers"][0]["byteLength"] = len(binary)
    if version == 0:
        set_legacy_extension(document)
    return document, binary


def emissive_pose_fixture(version):
    """The `--offscreen-vrm-photo-check` pose fixture with an orange `emissiveFactor` on its plain, opaque, double-sided
    material and nothing else: the kind of material the photo path once drew as a plain colour, dropping the glow."""
    document, binary = photo_geometry()
    mesh = document["meshes"][0]
    document["materials"][mesh["primitives"][0]["material"]]["emissiveFactor"] = [0.5, 0.2, 0.0]
    if version == 0:
        set_legacy_extension(document)
    return document, binary


def plain_emissive_panel():
    """A plain opaque double-sided panel with only `emissiveFactor` and no normal map or textures."""
    document, binary = panel()
    material = document["materials"][0]
    material.pop("normalTexture")
    material["doubleSided"] = True
    material["emissiveFactor"] = [0.5, 0.2, 0.0]
    return document, binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    # Pose fixtures for `--offscreen-vrm-photo-check <dir>`: a tilt toward +X (tangent) and one toward +Y (bitangent).
    for folder, normal in (("pose-tilt-x", (0.6, 0, 0.8)), ("pose-tilt-y", (0, 0.6, 0.8))):
        (output / folder).mkdir(exist_ok=True)
        for version in (1, 0):
            data = encode(*pose_fixture(normal, version))
            (output / folder / f"pose-{version}.vrm").write_bytes(data)
    (output / "pose-emissive").mkdir(exist_ok=True)
    for version in (1, 0):
        (output / "pose-emissive" / f"pose-{version}.vrm").write_bytes(encode(*emissive_pose_fixture(version)))
    variants = (("bump", panel()), ("bump-tangent", panel(with_tangents=True)), ("bump-mtoon", panel(toon=True)),
                ("bump-legacy", legacy_panel()), ("bump-transform", panel(transform=True)),
                ("plain-emissive", plain_emissive_panel()))
    for name, content in variants:
        data = encode(*content)
        path = output / f"{name}.vrm"
        path.write_bytes(data)
        print(f"{path} ({len(data)} bytes) SHA-256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
