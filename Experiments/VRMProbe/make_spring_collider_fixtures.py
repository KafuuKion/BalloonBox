#!/usr/bin/env python3
"""Generate matching VRM 1.0 spring collider and unassigned control fixtures."""

import argparse
import hashlib
from pathlib import Path
import struct
import sys

sys.dont_write_bytecode = True
from make_look_at_fixtures import add_accessor, add_vectors
from make_photo_fixtures import encode, photo_geometry


def add_strands(document, binary, head):
    nodes = document["nodes"]
    skin = document["skins"][0]
    matrix = struct.Struct("<16f")
    old_accessor = document["accessors"][skin["inverseBindMatrices"]]
    old_view = document["bufferViews"][old_accessor["bufferView"]]
    offset = old_view["byteOffset"]
    inverse_binds = binary[offset:offset + old_view["byteLength"]]
    head_bind = matrix.unpack_from(inverse_binds, matrix.size * skin["joints"].index(head))

    # Keep all vertices in a row equidistant from its pivot, so the posed
    # midpoint is the segment root (row 0) or a solver tail (rows 1 and 2).
    count = 6
    triangles = bytes([0, 2, 1, 1, 2, 3, 2, 4, 3, 3, 4, 5])
    indices = add_accessor(document, binary, 5121, "SCALAR", len(triangles), triangles,
                           target=34963, min=[0], max=[count - 1])
    weights = add_accessor(document, binary, 5121, "VEC4", count, bytes([255, 0, 0, 0] * count),
                           target=34962, normalized=True)
    zero_morph = add_accessor(document, binary, 5126, "VEC3", count, min=[0, 0, 0], max=[0, 0, 0])
    strands = [
        ("Sphere", 1.35, .13, [1, .55, .06, 1]),
        ("Capsule", 1.08, .17, [.94, .13, .73, 1]),
        ("Unassigned", .82, .21, [.54, .91, .14, 1]),
    ]
    springs = []
    for name, local_y, z, color in strands:
        parent = head
        pivot = tuple(-value for value in head_bind[12:15])
        chain = []
        slots = []
        points = []
        for label, translation in (("Root", (.92, local_y, z)), ("Mid", (.30, 0, 0)), ("Tail", (.28, 0, 0))):
            node = len(nodes)
            nodes[parent].setdefault("children", []).append(node)
            nodes.append({"name": name + label, "translation": translation})
            chain.append(node)
            parent = node
            pivot = tuple(a + b for a, b in zip(pivot, translation, strict=True))
            x, y, z = pivot
            points.extend(((x, y - .04, z), (x, y + .04, z)))
            if label != "Tail":
                slots.append(len(skin["joints"]))
                skin["joints"].append(node)
                # The source head and test strands use translation-only rest transforms.
                inverse_binds.extend(matrix.pack(*head_bind[:12], -x, -y, -z, 1))

        first, second = slots
        joint_data = bytes(value for slot in (first, first, second, second, second, second) for value in (slot, 0, 0, 0))
        material = len(document["materials"])
        document["materials"].append({"name": name + " hair", "doubleSided": True,
                                      "pbrMetallicRoughness": {"baseColorFactor": color, "metallicFactor": 0}})
        document["meshes"][0]["primitives"].append({
            "attributes": {"POSITION": add_vectors(document, binary, points),
                           "JOINTS_0": add_accessor(document, binary, 5121, "VEC4", count, joint_data, target=34962),
                           "WEIGHTS_0": weights},
            "indices": indices,
            "material": material,
            "targets": [{"POSITION": zero_morph}],
        })
        joints = [{"node": node, "hitRadius": .018, "stiffness": 1.4, "gravityPower": .85,
                   "gravityDir": [0, -1, 0], "dragForce": .28} for node in chain[:-1]]
        joints.append({"node": chain[-1]})
        springs.append({"name": name, "joints": joints})

    skin["inverseBindMatrices"] = add_accessor(document, binary, 5126, "MAT4", len(skin["joints"]), inverse_binds)
    return springs


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    document, binary = photo_geometry()
    avatar = document["extensions"]["VRMC_vrm"]
    avatar["meta"]["name"] = "BalloonBox Spring Collider Hair"
    head = avatar["humanoid"]["humanBones"]["head"]["node"]
    springs = add_strands(document, binary, head)
    document["buffers"][0]["byteLength"] = len(binary)
    document["extensionsUsed"].append("VRMC_springBone")
    document["extensions"]["VRMC_springBone"] = {
        "specVersion": "1.0",
        "colliders": [
            {"node": head, "shape": {"sphere": {"offset": [1.19, 1.21, .13], "radius": .08}}},
            {"node": head, "shape": {"capsule": {"offset": [1.19, .94, .06], "tail": [1.19, .94, .28], "radius": .08}}},
            {"node": head, "shape": {"sphere": {"offset": [1.19, .68, .21], "radius": .08}}},
        ],
        "colliderGroups": [{"name": name, "colliders": [index]}
                           for index, name in enumerate(("Sphere", "Capsule", "Unused decoy"))],
        "springs": springs,
    }
    for label in ("spring-collider-control", "spring-colliders"):
        if label == "spring-colliders":
            springs[0]["colliderGroups"] = [0]
            springs[1]["colliderGroups"] = [1]
        data = encode(document, binary)
        path = output / f"{label}.vrm"
        path.write_bytes(data)
        print(f"{path} ({len(data)} bytes) SHA-256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
