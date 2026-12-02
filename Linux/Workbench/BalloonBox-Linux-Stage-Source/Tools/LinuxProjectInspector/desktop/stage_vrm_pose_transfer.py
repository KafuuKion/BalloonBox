"""Retarget only VRM humanoid rotations and declared preset mesh morphs."""
import hashlib
import json
from math import hypot, isfinite
from pathlib import Path
import struct

BASIS = "normalized-vrm1"
IDENTITY = (0, 0, 0, 1)
# The two VRM versions use opposite model-space forward directions. The
# coordinates, rest transforms and aliases are those of the VRM specification.
LEGACY_TO_CANONICAL = (0, 1, 0, 0)
BONES = {"hips", "spine", "chest", "upperChest", "neck", "head", "jaw"}
BONES.update(side + part for side in ("left", "right")
             for part in ("UpperLeg", "LowerLeg", "Foot", "Toes", "Shoulder",
                          "UpperArm", "LowerArm", "Hand", "Eye",
                          "ThumbMetacarpal", "ThumbProximal", "ThumbDistal"))
BONES.update(side + finger + joint for side in ("left", "right")
             for finger in ("Index", "Middle", "Ring", "Little")
             for joint in ("Proximal", "Intermediate", "Distal"))
PRESETS_0 = {"joy": "happy", "angry": "angry", "sorrow": "sad", "fun": "relaxed",
             "a": "aa", "i": "ih", "u": "ou", "e": "ee", "o": "oh",
             "blink": "blink", "blink_l": "blinkLeft", "blink_r": "blinkRight",
             "lookup": "lookUp", "lookdown": "lookDown", "lookleft": "lookLeft", "lookright": "lookRight",
             "neutral": "neutral"}
PRESETS_1 = {*PRESETS_0.values(), "surprised"}


def mul(a, b):
    x, y, z, w = a
    p, q, r, s = b
    return (w*p + x*s + y*r - z*q, w*q + y*s + z*p - x*r,
            w*r + z*s + x*q - y*p, w*s - x*p - y*q - z*r)


def inv(q):
    return (-q[0], -q[1], -q[2], q[3])


def unit(q):
    if not isinstance(q, (list, tuple)) or len(q) != 4:
        raise ValueError("不是有效的旋转。")
    norm = hypot(*q)
    if not norm or not isfinite(norm):
        raise ValueError("不是有效的旋转。")
    return tuple(a / norm for a in q)


def canonical_bone(key, legacy):
    if legacy and key.endswith("ThumbProximal"):
        return key.replace("ThumbProximal", "ThumbMetacarpal")
    if legacy and key.endswith("ThumbIntermediate"):
        return key.replace("ThumbIntermediate", "ThumbProximal")
    return key


def joint_rest(nodes, parents, index, *, legacy=False):
    chain = []
    cursor = index
    while cursor is not None:
        if cursor in chain or not 0 <= cursor < len(nodes) or "matrix" in nodes[cursor]:
            raise ValueError("没有可用的静止旋转。")
        chain.append(cursor)
        cursor = parents.get(cursor)
    world = LEGACY_TO_CANONICAL if legacy else IDENTITY
    for node in reversed(chain):
        world = mul(world, unit(nodes[node].get("rotation", IDENTITY)))
    return unit(nodes[index].get("rotation", IDENTITY)), unit(world)


def normalized_rotation(local, world, rotation):
    return unit(mul(mul(mul(world, inv(local)), unit(rotation)), inv(world)))


class Rig:
    def __init__(self, path, identity):
        with Path(path).open("rb") as stream:
            if not identity or hashlib.file_digest(stream, "sha256").hexdigest() != identity:
                raise ValueError("所选 VRM 不是姿势记录对应的原模型，或目标原模型已变化。")
            stream.seek(0)
            head = stream.read(20)
            if len(head) != 20:
                raise ValueError("缺少 VRM 人体声明。")
            magic, version, _, length, chunk = struct.unpack("<5I", head)
            if (magic, version, chunk) != (0x46546C67, 2, 0x4E4F534A):
                raise ValueError("缺少 VRM 人体声明。")
            data = json.loads(stream.read(length))
        ext = data["extensions"]
        self.legacy = "VRMC_vrm" not in ext
        if self.legacy:
            model = ext["VRM"]
            self.bones = {bone["bone"]: bone["node"] for bone in model["humanoid"]["humanBones"]}
            groups = model.get("blendShapeMaster", {}).get("blendShapeGroups", [])
            self.native_expression_labels = {}
            for group in groups:
                if group.get("binds") and (label := group.get("name")):
                    preset = group.get("presetName")
                    # Native uses the declared VRM 0.x preset key; the
                    # portable renderer uses this same group's authored name.
                    key = preset if preset and preset.lower() != "unknown" else label
                    self.native_expression_labels[key] = label
            pairs = [(g["name"], PRESETS_0.get(g.get("presetName"))) for g in groups if g.get("binds")]
        else:
            model = ext["VRMC_vrm"]
            self.native_expression_labels = {}
            self.bones = {name: bone["node"] for name, bone in model["humanoid"]["humanBones"].items()}
            pairs = [(name, name) for name, expr in model.get("expressions", {}).get("preset", {}).items()
                     if name in PRESETS_1 and expr.get("morphTargetBinds")]
        self.look_at = model.get("firstPerson" if self.legacy else "lookAt")
        self.presets = {label: role for label, role in pairs if role and sum(x == role for _, x in pairs) == 1}
        self.nodes = data["nodes"]
        self.parents = {child: i for i, node in enumerate(self.nodes) for child in node.get("children", ())}
        self.authored = {canonical_bone(key, self.legacy): key for key in self.bones}

    def basis(self, key):
        return joint_rest(self.nodes, self.parents, self.bones[key], legacy=self.legacy)

    def normalized(self, key, local_rotation):
        # VRM Animation: rest world W and local L.
        local, world = self.basis(key)
        return normalized_rotation(local, world, local_rotation)

    def local(self, key, rotation):
        local, world = self.basis(key)
        return unit(mul(mul(mul(local, inv(world)), unit(rotation)), world))


def capture_transfer(rig, pose):
    angles = {}
    for key, rotation in pose.get("jointLocalRotation", {}).items():
        canonical = canonical_bone(key, rig.legacy)
        if canonical in BONES and key in rig.bones:
            try:
                angles[key] = [canonical, rig.normalized(key, rotation)]
            except (TypeError, ValueError):
                pass
    return {"basis": BASIS, "joints": angles,
            "presets": {label: rig.presets[label] for label in (pose.get("meshExpressions") or {})
                        if label in rig.presets}}


def transfer_to(actor, identity, pose, transfer):
    rig = Rig(actor["asset"], identity)
    prior = actor.get("portablePose") or {}
    joints = dict(prior.get("jointLocalRotation", {}))
    expressions = dict(prior.get("meshExpressions") or actor.get("expressionWeights") or {})
    mapped_joints, mapped_presets, skipped = [], [], (["骨盆位移"] if "hipsTranslationM" in pose else [])
    for label in pose.get("jointLocalRotation", {}):
        try:
            canonical, value = transfer.get("joints", {})[label]
            if canonical not in BONES:
                raise ValueError("不是人体关节。")
            key = rig.authored[canonical]
            joints[key] = rig.local(key, value)
            mapped_joints.append(label if key == label else f"{label} → {key}")
        except (KeyError, TypeError, ValueError):
            skipped.append(label)
    target_presets = {role: name for name, role in rig.presets.items()}
    for label, value in (pose.get("meshExpressions") or {}).items():
        preset = transfer.get("presets", {}).get(label)
        if preset in target_presets and type(value) in (int, float) and 0 <= value <= 1:
            name = target_presets[preset]
            expressions[name] = value
            mapped_presets.append(label if name == label else f"{label} → {name}")
        else:
            skipped.append(label)
    record = {"version": 2 if expressions else 1, "modelSHA256": identity,
              "requestedInstance": actor["id"], "jointLocalRotation": joints,
              **({"hipsTranslationM": prior["hipsTranslationM"]} if "hipsTranslationM" in prior else {}),
              **({"meshExpressions": expressions} if expressions else {})}
    return record, mapped_joints, mapped_presets, skipped
