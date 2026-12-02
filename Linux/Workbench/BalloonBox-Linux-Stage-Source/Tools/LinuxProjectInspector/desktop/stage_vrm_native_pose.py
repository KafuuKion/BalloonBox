"""Bridge explicit manual edits from the native app into the portable actor pipeline."""
import json
from math import cos, isfinite, radians, sin
from pathlib import Path

from stage_vrm_pose import SUFFIX
from stage_vrm_pose_transfer import IDENTITY, mul, unit


NATIVE_SUFFIXES = (".bbpose", ".balloonbox-pose.json")
POSE_FILTER = "VRM 姿势 (*.vrm-pose.json *.bbpose *.balloonbox-pose.json)"


def is_native_pose(path):
    return Path(path).name.lower().endswith(NATIVE_SUFFIXES)


def is_pose_path(path):
    return Path(path).name.endswith(SUFFIX) or is_native_pose(path)


def native_local_rotation(degrees):
    # Same joint-local manual Euler order as the native workspaceOrientation
    # in Sources/BalloonBox/PhotoProjection.swift: qZ * qY * qX.
    x, y, z = (radians(angle) / 2 for angle in degrees)
    return mul(mul((0, 0, sin(z), cos(z)), (0, sin(y), 0, cos(y))), (sin(x), 0, 0, cos(x)))


def read_pose(path):
    if not is_pose_path(path):
        raise ValueError("请选择便携 .vrm-pose.json 或 BalloonBox 的 .bbpose。")
    data = json.loads(path.read_text())
    if not is_native_pose(path):
        return data
    if not isinstance(data, dict) or type(data.get("version")) is not int:
        raise ValueError(f"{path.name} 不是有效的 BalloonBox 姿势。")
    version, playback = data["version"], data.get("playback")
    identity = data.get("modelSHA256")
    attachments = []
    if version == 2:
        # The original native fields are deliberately not transformed into a
        # Linux anchor or solver state. Only the explicitly confirmed manual
        # fields are portable, and are still tied to the original actor.
        if not isinstance(playback, dict) or not isinstance(playback.get("anchors"), list):
            raise ValueError(f"{path.name} 缺少原生姿势附件结构。")
        source = playback.get("modelSHA256")
        if not isinstance(source, str) or (identity is not None and
                (not isinstance(identity, str) or identity.lower() != source.lower())):
            raise ValueError(f"{path.name} 的原生姿势来源不一致。")
        identity = source
        if playback.get("spring") is not None:
            attachments.append("发束状态")
        if playback["anchors"]:
            attachments.append("表面锚点")
        if not attachments:
            raise ValueError(f"{path.name} 缺少 v2 发束或锚点附件。")
    elif version != 1 or playback is not None:
        raise ValueError(f"{path.name} 不属于已支持的原生 v1／v2 姿势。")
    angles, expressions = data.get("angles"), data.get("expressions")
    valid_angles = (isinstance(angles, dict) and all(
        key and isinstance(value, list) and len(value) == 3
        and all(type(angle) in (int, float) and isfinite(angle) for angle in value)
        for key, value in angles.items()))
    valid_expressions = (isinstance(expressions, dict) and all(
        key and type(value) in (int, float) and 0 <= value <= 1 for key, value in expressions.items()))
    valid_source = identity is None or (isinstance(identity, str) and len(identity) == 64 and
                                        all(ch in "0123456789abcdefABCDEF" for ch in identity))
    if not (valid_angles and valid_expressions and valid_source):
        raise ValueError(f"{path.name} 的手调骨骼、表情或模型指纹无效。")
    return {"version": 2 if expressions else 1,
            "modelSHA256": identity.lower() if identity else None,
            "nativeJointDeltas": {key: native_local_rotation(value) for key, value in angles.items()},
            **({"meshExpressions": expressions} if expressions else {}),
            **({"unboundNativePose": True} if identity is None else {}),
            **({"manualOnlyAttachments": attachments} if attachments else {})}


def resolve_native_pose(pose, rig):
    """Use the original model's rest basis before entering the portable pipeline."""
    deltas = pose["nativeJointDeltas"]
    rotations = {}
    for name, delta in deltas.items():
        if name not in rig.bones:
            raise ValueError(f"原人物没有姿势中指定的关节「{name}」。")
        local = rig.nodes[rig.bones[name]]
        if "matrix" in local:
            raise ValueError(f"作者关节「{name}」的局部矩阵不能在此独立姿势管线中改写。")
        # Native inserts the edit after the authored rest rotation. The
        # portable sampler instead expects the resulting glTF xyzw value.
        rotations[name] = list(unit(mul(unit(local.get("rotation", IDENTITY)), delta)))
    weights = {rig.native_expression_labels.get(key, key): weight
               for key, weight in (pose.get("meshExpressions") or {}).items()}
    return {**{key: value for key, value in pose.items() if key not in ("nativeJointDeltas", "meshExpressions")},
            "jointLocalRotation": rotations, **({"meshExpressions": weights} if weights else {})}
