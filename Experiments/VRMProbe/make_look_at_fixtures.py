#!/usr/bin/env python3
"""Generate original bone and expression LookAt fixtures for VRM 0.x and 1.0."""

import argparse
import hashlib
from pathlib import Path
import struct
import sys

sys.dont_write_bytecode = True
from make_fixture import align4
from make_photo_fixtures import encode, photo_geometry, set_legacy_extension


LOOK_OFFSET = (1.245, 1.15, 0)
LINEAR_CURVE = [0, 0, 1, 1, 1, 1, 1, 1]
BONE_RANGES = {"HorizontalInner": 10, "HorizontalOuter": 30, "VerticalDown": 8, "VerticalUp": 20}
EXPRESSION_RANGES = {"HorizontalInner": .25, "HorizontalOuter": .8, "VerticalDown": .4, "VerticalUp": .6}
DIRECTIONS = {
    "lookLeft": (.08, 0, 0),
    "lookRight": (-.06, 0, 0),
    "lookUp": (0, .10, 0),
    "lookDown": (0, -.04, 0),
}


def add_accessor(document, binary, component, kind, count, payload=None, *, target=None, **properties):
    if payload is not None:
        align4(binary)
        views = document["bufferViews"]
        view = {"buffer": 0, "byteOffset": len(binary), "byteLength": len(payload)}
        if target is not None:
            view["target"] = target
        properties["bufferView"] = len(views)
        views.append(view)
        binary.extend(payload)
    accessors = document["accessors"]
    accessors.append({"componentType": component, "type": kind, "count": count, **properties})
    return len(accessors) - 1


def add_vectors(document, binary, values):
    raw = struct.pack(f"<{3 * len(values)}f", *(value for point in values for value in point))
    axes = tuple(zip(*values, strict=True))
    return add_accessor(document, binary, 5126, "VEC3", len(values), raw, target=34962,
                        min=list(map(min, axes)), max=list(map(max, axes)))


def add_eyes(document, binary):
    nodes = document["nodes"]
    primitives = document["meshes"][0]["primitives"]
    bones = document["extensions"]["VRMC_vrm"]["humanoid"]["humanBones"]
    head = bones["head"]["node"]
    skin = document["skins"][0]
    matrix = struct.Struct("<16f")
    old_accessor = document["accessors"][skin["inverseBindMatrices"]]
    old_view = document["bufferViews"][old_accessor["bufferView"]]
    offset = old_view["byteOffset"]
    inverse_binds = binary[offset:offset + old_view["byteLength"]]
    head_bind = matrix.unpack_from(inverse_binds, matrix.size * skin["joints"].index(head))
    zero_morph = add_accessor(document, binary, 5126, "VEC3", 3, min=[0, 0, 0], max=[0, 0, 0])
    weights = add_accessor(document, binary, 5121, "VEC4", 3, bytes([255, 0, 0, 0] * 3), target=34962,
                           normalized=True)
    pupils = [
        ("leftEye", (1.43, 1.15, .08), [.10, .90, .15, 1]),
        ("rightEye", (1.06, 1.15, .08), [1, .85, .10, 1]),
    ]
    for name, local, color in pupils:
        node = len(nodes)
        nodes[head].setdefault("children", []).append(node)
        nodes.append({"name": name, "translation": list(local)})
        bones[name] = {"node": node}

        slot = len(skin["joints"])
        skin["joints"].append(node)
        joints = add_accessor(document, binary, 5121, "VEC4", 3, bytes([slot, 0, 0, 0] * 3), target=34962)
        # The source sample has translation-only rest joints. Invert the new eye translations.
        pivot = tuple(local[i] - head_bind[12 + i] for i in range(3))
        x, y, z = pivot
        inverse_binds.extend(matrix.pack(*head_bind[:12], -x, -y, -z, 1))
        positions = add_vectors(document, binary, [(x, y, z + .12), (x + .035, y + .05, z + .12),
                                                    (x - .035, y + .05, z + .12)])
        materials = document["materials"]
        material = len(materials)
        materials.append({"name": name, "doubleSided": True, "pbrMetallicRoughness": {"baseColorFactor": color}})
        primitives.append({"attributes": {"POSITION": positions, "JOINTS_0": joints, "WEIGHTS_0": weights},
                           "material": material, "targets": [{"POSITION": zero_morph}]})
    skin["inverseBindMatrices"] = add_accessor(document, binary, 5126, "MAT4", len(skin["joints"]), inverse_binds)


def add_gaze_morphs(document, binary):
    mesh = document["meshes"][0]
    pupils = mesh["primitives"][-2:]
    for name, delta in DIRECTIONS.items():
        mesh["extras"]["targetNames"].append(name)
        mesh["weights"].append(0)
        moved = add_vectors(document, binary, [delta] * 3)
        for primitive in pupils:
            primitive["targets"].append({"POSITION": moved})
    for primitive in mesh["primitives"][:-2]:
        count = document["accessors"][primitive["attributes"]["POSITION"]]["count"]
        zero = add_accessor(document, binary, 5126, "VEC3", count, min=[0, 0, 0], max=[0, 0, 0])
        primitive["targets"].extend({"POSITION": zero} for _ in DIRECTIONS)


def add_modern_look_at(document, mode, ranges):
    vrm = document["extensions"]["VRMC_vrm"]
    vrm["lookAt"] = {"type": mode, "offsetFromHeadBone": LOOK_OFFSET,
                     **{f"rangeMap{name}": {"inputMaxValue": 45, "outputScale": value}
                        for name, value in ranges.items()}}
    if mode == "expression":
        presets = vrm["expressions"]["preset"]
        for index, name in enumerate(DIRECTIONS, start=1):
            presets[name] = {"morphTargetBinds": [{"node": 10, "index": index, "weight": 1}]}
        presets["happy"]["overrideLookAt"] = "blend"


def add_legacy_look_at(document, mode, ranges):
    set_legacy_extension(document)
    vrm = document["extensions"]["VRM"]
    vrm["firstPerson"] = {"firstPersonBone": 5, "firstPersonBoneOffset": dict(zip("xyz", LOOK_OFFSET, strict=True)),
                          "lookAtTypeName": "Bone" if mode == "bone" else "BlendShape",
                          **{f"lookAt{name}": {"curve": LINEAR_CURVE, "xRange": 45, "yRange": value}
                             for name, value in ranges.items()}}
    if mode == "expression":
        groups = vrm["blendShapeMaster"]["blendShapeGroups"]
        for index, name in enumerate(DIRECTIONS, start=1):
            groups.append({"name": name, "presetName": name.lower(),
                           "binds": [{"mesh": 0, "index": index, "weight": 100}]})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    for mode, ranges in (("bone", BONE_RANGES), ("expression", EXPRESSION_RANGES)):
        document, binary = photo_geometry()
        add_eyes(document, binary)
        if mode == "expression":
            add_gaze_morphs(document, binary)
        document["buffers"][0]["byteLength"] = len(binary)
        document["extensions"]["VRMC_vrm"]["meta"]["name"] = f"BalloonBox LookAt {mode}"
        add_modern_look_at(document, mode, ranges)
        for version in (1, 0):
            if version == 0:
                add_legacy_look_at(document, mode, ranges)
            data = encode(document, binary)
            path = output / f"look-{mode}-{version}.vrm"
            path.write_bytes(data)
            print(f"{path} ({len(data)} bytes) SHA-256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
