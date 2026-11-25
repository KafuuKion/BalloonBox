#!/usr/bin/env python3
"""Generate original VRM 1.0 and 0.x inputs for the product photography check."""

import argparse
import hashlib
import json
from pathlib import Path
import struct
import sys

sys.dont_write_bytecode = True
from make_fixture import align4, build_glb


def photo_geometry():
    source = build_glb()
    json_size = struct.unpack_from("<I", source, 12)[0]
    document = json.loads(source[20:20 + json_size])
    binary = bytearray(source[28 + json_size:])
    mesh = document["meshes"][0]
    mesh["name"] = "PhotoPortrait"
    document["materials"] = []

    def material(name, color):
        materials = document["materials"]
        materials.append({"name": name, "doubleSided": True,
                          "pbrMetallicRoughness": {"baseColorFactor": color, "metallicFactor": 0}})
        return len(materials) - 1

    def view(raw, target=None):
        align4(binary)
        properties = {"buffer": 0, "byteOffset": len(binary), "byteLength": len(raw)}
        if target is not None:
            properties["target"] = target
        binary.extend(raw)
        views = document["bufferViews"]
        views.append(properties)
        return len(views) - 1

    def accessor(component, kind, count, **properties):
        accessors = document["accessors"]
        accessors.append({"componentType": component, "type": kind, "count": count, **properties})
        return len(accessors) - 1

    def vectors(values):
        return struct.pack(f"<{3 * len(values)}f", *(component for point in values for component in point))

    def add_primitive(vertices, indices, joint, tint, mouth_start=None):
        count = len(vertices)
        axes = tuple(zip(*vertices, strict=True))
        positions = accessor(5126, "VEC3", count, bufferView=view(vectors(vertices), 34962),
                             min=list(map(min, axes)), max=list(map(max, axes)))
        joints = accessor(5121, "VEC4", count, bufferView=view(bytes([joint, 0, 0, 0]) * count, 34962))
        weights = accessor(5121, "VEC4", count, normalized=True,
                           bufferView=view(bytes([255, 0, 0, 0]) * count, 34962))
        triangles = accessor(5123, "SCALAR", len(indices),
                             bufferView=view(struct.pack(f"<{len(indices)}H", *indices), 34963),
                             min=[min(indices)], max=[max(indices)])
        delta = {"min": [0, 0, 0], "max": [0, 0, 0]}
        if mouth_start is not None:
            delta["min"] = [0, -0.10, 0]
            delta["sparse"] = {
                "count": 2,
                "indices": {"bufferView": view(bytes([mouth_start, mouth_start + 1])), "componentType": 5121},
                "values": {"bufferView": view(vectors([(0, -0.10, 0)] * 2))},
            }
        morph = accessor(5126, "VEC3", count, **delta)
        mesh["primitives"].append({"attributes": {"POSITION": positions, "JOINTS_0": joints, "WEIGHTS_0": weights},
                                   "indices": triangles, "material": tint, "targets": [{"POSITION": morph}]})

    mesh["primitives"][0]["material"] = material("Moving arm", [0.30, 0.27, 0.95, 1])
    joint_slots = {node: slot for slot, node in enumerate(document["skins"][0]["joints"])}
    add_primitive([(0.50, 0.80, 0), (1.35, 0.80, 0), (1.53, 1.63, 0), (1.39, 1.84, 0),
                   (1.11, 1.84, 0), (0.64, 1.57, 0)],
                  [0, 1, 2, 0, 2, 3, 0, 3, 4, 0, 4, 5], joint_slots[3],
                  material("Shoulders", [0.12, 0.36, 0.84, 1]))
    add_primitive([(1.07, 1.91, 0.05), (1.44, 1.91, 0.05), (1.62, 2.10, 0.05), (1.65, 2.40, 0.05),
                   (1.47, 2.60, 0.05), (1.04, 2.60, 0.05), (0.86, 2.40, 0.05), (0.89, 2.10, 0.05)],
                  [i for edge in range(1, 7) for i in (0, edge, edge + 1)], joint_slots[5],
                  material("Face", [0.14, 0.68, 1, 1]))
    feature_rects = [(1.01, 2.30, 1.11, 2.40), (1.38, 2.30, 1.48, 2.40), (1.11, 2.12, 1.40, 2.18)]
    features = [(x, y, 0.08) for left, bottom, right, top in feature_rects
                for x, y in ((left, bottom), (right, bottom), (right, top), (left, top))]
    add_primitive(features, [base + i for base in (0, 4, 8) for i in (0, 1, 2, 0, 2, 3)], joint_slots[5],
                  material("Eyes and mouth", [0.03, 0.04, 0.36, 1]), mouth_start=8)
    document["buffers"][0]["byteLength"] = len(binary)
    document["extensions"]["VRMC_vrm"]["meta"]["name"] = "BalloonBox Photo Portrait"
    return document, binary


def set_legacy_extension(document):
    version_one = document["extensions"].pop("VRMC_vrm")
    bones = version_one["humanoid"]["humanBones"]
    # VRM 0.x faces -Z. Rotate the common scene root around Y so its joints
    # and skinned geometry line up with 1.0 after the importer converts axes.
    document["nodes"][0]["rotation"] = [0, 1, 0, 0]
    document["extensionsUsed"] = ["VRM"]
    document["extensions"]["VRM"] = {
        "specVersion": "0.0",
        "meta": {"title": version_one["meta"]["name"], "version": "1.0", "author": "BalloonBox",
                 "allowedUserName": "Everyone", "licenseName": "Other",
                 "otherLicenseUrl": version_one["meta"]["licenseUrl"]},
        "humanoid": {"humanBones": [{"bone": name, **bone, "useDefaultValues": True}
                                    for name, bone in bones.items()]},
        "blendShapeMaster": {"blendShapeGroups": [{"name": "Joy", "presetName": "joy", "isBinary": False,
                                                     "binds": [{"mesh": 0, "index": 0, "weight": 100}]}]},
    }


def encode(document, binary):
    json_chunk = bytearray(json.dumps(document, separators=(",", ":")).encode())
    json_chunk.extend(b" " * (-len(json_chunk) % 4))
    align4(binary)
    return (struct.pack("<4sII", b"glTF", 2, 28 + len(json_chunk) + len(binary))
            + struct.pack("<I4s", len(json_chunk), b"JSON") + json_chunk
            + struct.pack("<I4s", len(binary), b"BIN\x00") + binary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    document, binary = photo_geometry()
    for version in (1, 0):
        if version == 0:
            set_legacy_extension(document)
        path = output / f"pose-{version}.vrm"
        data = encode(document, binary)
        path.write_bytes(data)
        print(f"{path} ({len(data)} bytes) SHA-256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
