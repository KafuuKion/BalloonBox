#!/usr/bin/env python3
"""Generate matching world-space and head-centered SpringBone VRM fixtures."""

import argparse
import hashlib
from pathlib import Path
import struct
import sys

sys.dont_write_bytecode = True
from make_look_at_fixtures import add_accessor, add_vectors
from make_photo_fixtures import encode, photo_geometry


def add_hair(document, binary):
    vrm = document["extensions"]["VRMC_vrm"]
    head = vrm["humanoid"]["humanBones"]["head"]["node"]
    nodes = document["nodes"]
    skin = document["skins"][0]
    matrix = struct.Struct("<16f")
    previous_accessor = document["accessors"][skin["inverseBindMatrices"]]
    view = document["bufferViews"][previous_accessor["bufferView"]]
    offset = view["byteOffset"]
    inverse_binds = binary[offset:offset + view["byteLength"]]
    head_bind = matrix.unpack_from(inverse_binds, matrix.size * skin["joints"].index(head))
    pivot = tuple(-value for value in head_bind[12:15])

    parent = head
    chain = []
    slots = []
    positions = []
    for name, translation in (("HairRoot", (.92, 1.35, .13)), ("HairMid", (.30, 0, 0)), ("HairTail", (.28, 0, 0))):
        node = len(nodes)
        nodes[parent].setdefault("children", []).append(node)
        nodes.append({"name": name, "translation": translation})
        chain.append(node)
        parent = node
        pivot = tuple(a + b for a, b in zip(pivot, translation, strict=True))
        x, y, z = pivot
        positions.extend(((x, y - .05, z), (x, y + .05, z)))
        if name != "HairTail":
            slots.append(len(skin["joints"]))
            skin["joints"].append(node)
            # The source head and hair joints have translation-only rest transforms.
            inverse_binds.extend(matrix.pack(*head_bind[:12], -x, -y, -z, 1))
    skin["inverseBindMatrices"] = add_accessor(document, binary, 5126, "MAT4", len(skin["joints"]), inverse_binds)

    root, middle = slots
    joint_bytes = bytes([value for joint in (root, root, middle, middle, middle, middle) for value in (joint, 0, 0, 0)])
    triangle_indices = (0, 2, 1, 1, 2, 3, 2, 4, 3, 3, 4, 5)
    material = len(document["materials"])
    document["materials"].append({"name": "Hair", "doubleSided": True,
                                  "pbrMetallicRoughness": {"baseColorFactor": [1, .55, .06, 1], "metallicFactor": 0}})
    count = len(positions)
    document["meshes"][0]["primitives"].append({
        "attributes": {
            "POSITION": add_vectors(document, binary, positions),
            "JOINTS_0": add_accessor(document, binary, 5121, "VEC4", count, joint_bytes, target=34962),
            "WEIGHTS_0": add_accessor(document, binary, 5121, "VEC4", count,
                                      bytes([255, 0, 0, 0] * count), target=34962, normalized=True),
        },
        "indices": add_accessor(document, binary, 5121, "SCALAR", len(triangle_indices), bytes(triangle_indices),
                                target=34963, min=[0], max=[count - 1]),
        "material": material,
        "targets": [{"POSITION": add_accessor(document, binary, 5126, "VEC3", count, min=[0, 0, 0], max=[0, 0, 0])}],
    })
    return head, chain


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    document, binary = photo_geometry()
    head, chain = add_hair(document, binary)
    document["buffers"][0]["byteLength"] = len(binary)
    document["extensions"]["VRMC_vrm"]["meta"]["name"] = "BalloonBox Spring Hair"
    joints = [{"node": node, "stiffness": 1.4, "gravityPower": .85,
               "gravityDir": [0, -1, 0], "dragForce": .28} for node in chain[:-1]]
    joints.append({"node": chain[-1]})
    spring = {"name": "Hair", "joints": joints}
    document["extensionsUsed"].append("VRMC_springBone")
    document["extensions"]["VRMC_springBone"] = {"specVersion": "1.0", "springs": [spring]}

    for label in ("world", "centered"):
        if label == "centered":
            spring["center"] = head
        data = encode(document, binary)
        path = output / f"spring-{label}.vrm"
        path.write_bytes(data)
        print(f"{path} ({len(data)} bytes) SHA-256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    main()
