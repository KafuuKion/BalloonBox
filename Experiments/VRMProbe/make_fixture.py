#!/usr/bin/env python3
"""Build a tiny deterministic VRM 1.0 GLB fixture for BX-07 parser probes."""

from __future__ import annotations

import json
import struct
import sys
from pathlib import Path


def align4(data: bytearray) -> None:
    while len(data) % 4:
        data.append(0)


def build_glb() -> bytes:
    binary = bytearray()
    views: list[dict] = []
    accessors: list[dict] = []

    def add_data(raw: bytes, *, target: int | None = None) -> int:
        align4(binary)
        offset = len(binary)
        binary.extend(raw)
        view = {"buffer": 0, "byteOffset": offset, "byteLength": len(raw)}
        if target is not None:
            view["target"] = target
        views.append(view)
        return len(views) - 1

    def accessor(view: int, component: int, count: int, kind: str,
                 *, minimum: list[float] | None = None,
                 maximum: list[float] | None = None) -> int:
        value = {"bufferView": view, "componentType": component,
                 "count": count, "type": kind}
        if minimum is not None:
            value["min"] = minimum
        if maximum is not None:
            value["max"] = maximum
        accessors.append(value)
        return len(accessors) - 1

    positions = [(1, 1, 0), (1, 2, 0), (2, 1, 0)]
    pos_bytes = struct.pack("<9f", *(v for p in positions for v in p))
    pos_view = add_data(pos_bytes, target=34962)
    pos_accessor = accessor(pos_view, 5126, 3, "VEC3",
                            minimum=[1, 1, 0], maximum=[2, 2, 0])

    # All vertices are fully weighted to leftUpperArm, joint slot 0.
    joint_view = add_data(bytes([0, 0, 0, 0] * 3), target=34962)
    joint_accessor = accessor(joint_view, 5121, 3, "VEC4")
    weight_view = add_data(struct.pack("<12f", *(1.0 if i % 4 == 0 else 0.0
                                                  for i in range(12))), target=34962)
    weight_accessor = accessor(weight_view, 5126, 3, "VEC4")

    index_view = add_data(struct.pack("<3H", 0, 1, 2), target=34963)
    index_accessor = accessor(index_view, 5123, 3, "SCALAR", minimum=[0], maximum=[2])

    # Dense morph: only v0 moves by +0.5 on Z.
    morph_view = add_data(struct.pack("<9f", 0, 0, 0.5, 0, 0, 0, 0, 0, 0), target=34962)
    morph_accessor = accessor(morph_view, 5126, 3, "VEC3",
                              minimum=[0, 0, 0], maximum=[0, 0, 0.5])

    # One inverse bind matrix per skin joint. Nodes use translation only, so
    # each inverse bind is the inverse of its accumulated world translation.
    nodes = [
        {"name": "Root", "children": [1, 10]},
        {"name": "Hips", "translation": [0, 0.6, 0], "children": [2, 11, 14]},
        {"name": "Spine", "translation": [0, 0.2, 0], "children": [3]},
        {"name": "Chest", "translation": [0, 0.1, 0], "children": [4, 6, 8]},
        {"name": "Neck", "translation": [0, 0.15, 0], "children": [5]},
        {"name": "Head", "translation": [0, 0.15, 0]},
        {"name": "LeftShoulder", "translation": [0.12, 0.1, 0], "children": [7]},
        {"name": "LeftUpperArm", "translation": [-0.12, 0, 0], "children": [16]},
        {"name": "RightShoulder", "translation": [-0.12, 0.1, 0], "children": [9]},
        {"name": "RightUpperArm", "translation": [0.12, 0, 0], "children": [17]},
        {"name": "Mesh", "mesh": 0, "skin": 0},
        {"name": "LeftUpperLeg", "translation": [0.1, -0.1, 0], "children": [12]},
        {"name": "LeftLowerLeg", "translation": [0, -0.4, 0], "children": [13]},
        {"name": "LeftFoot", "translation": [0, -0.4, 0]},
        {"name": "RightUpperLeg", "translation": [-0.1, -0.1, 0], "children": [15]},
        {"name": "RightLowerLeg", "translation": [0, -0.4, 0], "children": [20]},
        {"name": "LeftLowerArm", "translation": [0.25, 0, 0], "children": [18]},
        {"name": "RightLowerArm", "translation": [-0.25, 0, 0], "children": [19]},
        {"name": "LeftHand", "translation": [0.2, 0, 0]},
        {"name": "RightHand", "translation": [-0.2, 0, 0]},
        {"name": "RightFoot", "translation": [0, -0.4, 0]},
    ]

    joint_nodes = [7, 1, 2, 3, 4, 5, 6, 8, 9, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20]
    world = [(0.0, 0.0, 0.0) for _ in nodes]

    def accumulate(node: int, parent: tuple[float, float, float]) -> None:
        t = nodes[node].get("translation", [0, 0, 0])
        world[node] = (parent[0] + t[0], parent[1] + t[1], parent[2] + t[2])
        for child in nodes[node].get("children", []):
            accumulate(child, world[node])

    accumulate(0, (0.0, 0.0, 0.0))
    matrices = []
    for node in joint_nodes:
        m = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        m[12], m[13], m[14] = -world[node][0], -world[node][1], -world[node][2]
        matrices.extend(m)
    ibm_view = add_data(struct.pack(f"<{len(matrices)}f", *matrices))
    ibm_accessor = accessor(ibm_view, 5126, len(joint_nodes), "MAT4")

    humanoid_bones = {
        "hips": 1, "spine": 2, "chest": 3, "neck": 4, "head": 5,
        "leftShoulder": 6, "leftUpperArm": 7, "leftLowerArm": 16, "leftHand": 18,
        "rightShoulder": 8, "rightUpperArm": 9, "rightLowerArm": 17, "rightHand": 19,
        "leftUpperLeg": 11, "leftLowerLeg": 12, "leftFoot": 13,
        "rightUpperLeg": 14, "rightLowerLeg": 15, "rightFoot": 20,
    }
    vrm = {
        "specVersion": "1.0",
        "meta": {
            "name": "BX-07 Probe",
            "version": "1.0",
            "authors": ["BalloonBox"],
            "licenseUrl": "https://vrm.dev/licenses/1.0/",
            "avatarPermission": "everyone",
            "allowExcessivelyViolentUsage": False,
            "allowExcessivelySexualUsage": False,
            "commercialUsage": "personalNonProfit",
            "creditNotation": "required",
            "modification": "allowModificationRedistribution",
        },
        "humanoid": {"humanBones": {
            name: {"node": node} for name, node in humanoid_bones.items()
        }},
        "expressions": {"preset": {
            "happy": {"morphTargetBinds": [{"node": 10, "index": 0, "weight": 1.0}]}
        }},
    }

    document = {
        "asset": {"version": "2.0", "generator": "BalloonBox BX-07 fixture"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": nodes,
        "meshes": [{"name": "ProbeTriangle", "weights": [0.0], "primitives": [{
            "attributes": {"POSITION": pos_accessor, "JOINTS_0": joint_accessor,
                           "WEIGHTS_0": weight_accessor},
            "indices": index_accessor,
            "targets": [{"POSITION": morph_accessor}],
            "mode": 4,
        }], "extras": {"targetNames": ["happy"]}}],
        "skins": [{"name": "ProbeSkin", "inverseBindMatrices": ibm_accessor,
                   "skeleton": 1, "joints": joint_nodes}],
        "buffers": [{"byteLength": len(binary)}],
        "bufferViews": views,
        "accessors": accessors,
        "extensionsUsed": ["VRMC_vrm"],
        "extensions": {"VRMC_vrm": vrm},
    }

    json_chunk = json.dumps(document, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    json_chunk += b" " * ((-len(json_chunk)) % 4)
    align4(binary)
    total_length = 12 + 8 + len(json_chunk) + 8 + len(binary)
    return (struct.pack("<III", 0x46546C67, 2, total_length)
            + struct.pack("<I4s", len(json_chunk), b"JSON") + json_chunk
            + struct.pack("<I4s", len(binary), b"BIN\x00") + binary)


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {Path(sys.argv[0]).name} OUTPUT.vrm", file=sys.stderr)
        return 2
    output = Path(sys.argv[1])
    payload = build_glb()
    output.write_bytes(payload)
    print(f"wrote {output} ({len(payload)} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
