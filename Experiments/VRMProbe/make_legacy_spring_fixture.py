#!/usr/bin/env python3
"""Generate a branching VRM 0.x spring fixture and matching control files."""

from pathlib import Path
import sys

sys.dont_write_bytecode = True
from make_photo_fixtures import encode, photo_geometry, set_legacy_extension
from make_spring_bone_fixture import add_hair


output = Path(sys.argv[1])
output.mkdir(parents=True, exist_ok=True)
document, binary = photo_geometry()
head, (root, _, _) = add_hair(document, binary)
nodes = document["nodes"]
nodes[root]["children"].append(len(nodes))
nodes.append({"name": "HairBranch", "translation": [0, .22, 0]})
accessory = len(nodes)
nodes[head]["children"].append(accessory)
nodes.append({"name": "Accessory", "translation": [.25, .1, -.2], "rotation": [0, 0, .6, .8]})
document["buffers"][0]["byteLength"] = len(binary)
set_legacy_extension(document)
vrm = document["extensions"]["VRM"]
hair = {"bones": [root], "center": 0, "colliderGroups": [1, 1], "stiffiness": 1.4,
        "gravityPower": .85, "gravityDir": {"y": -1}, "dragForce": .28, "hitRadius": .025}
vrm["secondaryAnimation"] = {
    "boneGroups": [hair, {"bones": [accessory], "center": -1, "gravityPower": .8, "gravityDir": {"z": 1}}],
    "colliderGroups": [{"node": head, "colliders": []}, {"node": head, "colliders": [
        {"offset": {"x": 1.22, "y": 1.35, "z": -.17}, "radius": .1},
    ]}],
}
for name, groups in (("contact", [1, 1]), ("control", []), ("invalid", [2])):
    hair["colliderGroups"] = groups
    (output / f"legacy-{name}.vrm").write_bytes(encode(document, binary))
hair["center"] = nodes[root]["children"][0]
hair["colliderGroups"] = []
(output / "legacy-descendant-center.vrm").write_bytes(encode(document, binary))
vrm.pop("secondaryAnimation")
(output / "legacy-absent.vrm").write_bytes(encode(document, binary))
