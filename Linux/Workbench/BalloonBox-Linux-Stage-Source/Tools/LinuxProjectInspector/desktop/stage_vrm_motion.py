"""Read declared VRMA humanoid rotations and supported facial presets."""
from bisect import bisect_right
from dataclasses import dataclass
import json
from math import acos, isfinite, sin
import struct

import numpy as np

from stage_vrm_pose_transfer import BONES, IDENTITY, inv, joint_rest, mul, normalized_rotation, unit

SIGNED_OR_UNSIGNED = {5120: ("b", 127), 5121: ("B", 255), 5122: ("h", 32767), 5123: ("H", 65535)}
GAZE_PRESETS = {"lookUp", "lookDown", "lookLeft", "lookRight"}
MOTION_FRAME_FIELDS = ("motionFrame", "secondaryMotionFrame")


def motion_frames(actor):
    frames = {}
    for field in MOTION_FRAME_FIELDS:
        if frame := actor.get(field):
            frames.setdefault(frame["effect"], frame)
    return frames


def motion_fields(actor, latest):
    other = next((frame for effect, frame in motion_frames(actor).items() if effect != latest["effect"]), None)
    return dict(zip(MOTION_FRAME_FIELDS, (latest, other)))


def apply_motion_fields(actor, fields):
    for field in MOTION_FRAME_FIELDS:
        if frame := fields.get(field):
            actor[field] = frame
        else:
            actor.pop(field, None)


def segment(times, t, mode):
    first = bisect_right(times, t) - 1
    at = min(max(first, 0), len(times) - 1)
    if first < 0 or at == len(times) - 1 or mode == "STEP" or times[at] == t:
        return at, None, None
    span = times[at + 1] - times[at]
    return at, (t - times[at]) / span, span


def hermite(a, b, outgoing, incoming, u, span):
    u2, u3 = u * u, u * u * u
    return ((2*u3-3*u2+1)*a + (u3-2*u2+u)*span*outgoing
            + (-2*u3+3*u2)*b + (u3-u2)*span*incoming)


@dataclass
class RotationTrack:
    times: tuple
    samples: tuple
    interpolation: str
    rest: tuple
    target: str

    def rotation(self, t):
        at, u, span = segment(self.times, t, self.interpolation)
        stride = 3 if self.interpolation == "CUBICSPLINE" else 1
        a = self.samples[at * stride + stride // 2]
        if u is None:
            return unit(a)
        b = self.samples[(at + 1) * stride + stride // 2]
        if stride == 3:
            left, right = self.samples[3 * at + 2], self.samples[3 * (at + 1)]
            return unit([hermite(p, q, r, s, u, span) for p, q, r, s in zip(a, b, left, right)])
        a, b = unit(a), unit(b)
        cos = sum(x*y for x, y in zip(a, b))
        if cos < 0:
            b, cos = tuple(-v for v in b), -cos
        if cos >= 1:
            return a
        angle = acos(cos)
        weights = sin((1-u)*angle), sin(u*angle)
        return unit([weights[0]*x + weights[1]*y for x, y in zip(a, b)])


@dataclass
class ExpressionTrack:
    times: tuple
    values: tuple
    interpolation: str
    target: str

    def weight(self, t):
        at, u, span = segment(self.times, t, self.interpolation)
        if self.interpolation == "CUBICSPLINE":
            x = self.values[3*at + 1]
            if u is not None:
                left, incoming = self.values[3*at + 2:3*at + 4]
                x = hermite(x, self.values[3*at + 4], left, incoming, u, span)
        else:
            x = self.values[at]
            if u is not None:
                x += u * (self.values[at + 1] - x)
        if not isfinite(x):
            raise ValueError("表情轨的权重不是有效的数字。")
        return min(max(x, 0.0), 1.0)


def node_matrix(node):
    if "matrix" in node:
        return np.asarray(node["matrix"], dtype=float).reshape(4, 4).T
    q = unit(node.get("rotation", IDENTITY))
    col = [mul(mul(q, (*axis, 0)), inv(q))[:3] for axis in np.eye(3)]
    matrix = np.eye(4)
    matrix[:3, :3] = np.asarray(col).T * node.get("scale", (1, 1, 1))
    matrix[:3, 3] = node.get("translation", (0, 0, 0))
    return matrix


def parent_matrix(nodes, parents, child):
    chain = []
    cursor = parents.get(child)
    while cursor is not None:
        if cursor in chain:
            raise ValueError("VRM 骨盆的父级层级循环。")
        chain.append(cursor)
        cursor = parents.get(cursor)
    matrix = np.eye(4)
    for index in reversed(chain):
        matrix = matrix @ node_matrix(nodes[index])
    return matrix


@dataclass
class HipTrack:
    times: tuple
    samples: tuple
    interpolation: str
    rest_local: np.ndarray
    source_linear: np.ndarray
    target_local: np.ndarray
    to_target_scaled: np.ndarray

    def translation(self, t):
        at, u, span = segment(self.times, t, self.interpolation)
        stride = 3 if self.interpolation == "CUBICSPLINE" else 1
        a = self.samples[at * stride + stride // 2]
        if u is not None:
            b = self.samples[(at + 1) * stride + stride // 2]
            if stride == 3:
                left, right = self.samples[3*at+2], self.samples[3*at+3]
                a = tuple(hermite(p, q, r, s, u, span) for p,q,r,s in zip(a,b,left,right))
            else:
                a = tuple(x + u * (y - x) for x,y in zip(a,b))
        delta = self.source_linear @ (np.asarray(a) - self.rest_local)
        return (self.target_local + self.to_target_scaled @ delta).tolist()


def hip_basis(nodes, parents, index, rig):
    src_parent = parent_matrix(nodes, parents, index)
    src_rest = node_matrix(nodes[index])[:, 3]
    dst_index = rig.bones["hips"]
    dst_parent = parent_matrix(rig.nodes, rig.parents, dst_index)
    if rig.legacy:
        dst_parent = np.diag((-1, 1, -1, 1)) @ dst_parent
    dst_rest = node_matrix(rig.nodes[dst_index])[:, 3]
    src_height, dst_height = (src_parent @ src_rest)[1], (dst_parent @ dst_rest)[1]
    # The VRMA reference expresses root movement relative to the T-pose;
    # scale to the actual target skeleton height, not any workspace coordinate.
    if not np.isfinite([src_height, dst_height]).all() or not src_height or not dst_height:
        raise ValueError("此动作或演员没有可用于骨盆位移的静止高度。")
    try:
        inverse = np.linalg.inv(dst_parent[:3, :3])
    except np.linalg.LinAlgError as error:
        raise ValueError("无法转换演员骨盆的作者轴。") from error
    return src_rest[:3], src_parent[:3, :3], dst_rest[:3], inverse * (dst_height / src_height)


@dataclass
class MotionClip:
    name: str
    start: float
    end: float
    rotations: list
    expressions: list
    source_index: int
    hip: HipTrack | None = None

    def joints(self, rig, time):
        return {t.target: list(rig.local(t.target, normalized_rotation(*t.rest, t.rotation(time))))
                for t in self.rotations}

    def faces(self, time):
        return {t.target: t.weight(time) for t in self.expressions}


def read_motion(path, rig, *, data=None):
    data = path.read_bytes() if data is None else data
    magic, version, size, length, block = struct.unpack_from("<5I", data)
    if (magic, version, size, block) != (0x46546c67, 2, len(data), 0x4e4f534a):
        raise ValueError("不是 glTF 2.0 二进制 VRMA。")
    split = 20 + length
    doc = json.loads(data[20:split])
    size, block = struct.unpack_from("<2I", data, split)
    if block != 0x004e4942 or split + 8 + size > len(data):
        raise ValueError("VRMA 没有可读的内嵌动作数据。")
    binary = memoryview(data)[split + 8:split + 8 + size]
    extension = doc["extensions"]["VRMC_vrm_animation"]
    if extension["specVersion"] != "1.0":
        raise ValueError("只读取标准 VRMC_vrm_animation 1.0。")
    nodes = doc["nodes"]
    parents = {kid: i for i, node in enumerate(nodes) for kid in node.get("children", [])}
    bones = {bone["node"]: name for name, bone in extension.get("humanoid", {}).get("humanBones", {}).items()}
    targets = {preset: name for name, preset in rig.presets.items() if preset not in GAZE_PRESETS}
    look_at = extension.get("lookAt", {}).get("node")
    expressions = {
        item["node"]: targets[preset]
        for preset, item in extension.get("expressions", {}).get("preset", {}).items()
        if preset in targets and item["node"] not in bones and item["node"] != look_at
    }
    cache = {}

    def accessor(index, width):
        if index not in cache:
            row = doc["accessors"][index]
            shape = {1: "SCALAR", 3: "VEC3", 4: "VEC4"}[width]
            comp = row["componentType"]
            quantized = SIGNED_OR_UNSIGNED.get(comp) if width == 4 and row.get("normalized") else None
            if (row["type"] != shape or (comp != 5126 and quantized is None)
                    or "sparse" in row or row["count"] <= 0):
                raise ValueError(f"当前不能读取这个 VRMA {shape} 关键帧数组。")
            view = doc["bufferViews"][row["bufferView"]]
            if view["buffer"] or "uri" in doc["buffers"][0]:
                raise ValueError("此工作流只读取内嵌的动作数据。")
            a, b = view.get("byteOffset", 0), view.get("byteOffset", 0) + view["byteLength"]
            char, denominator = quantized or ("f", None)
            sample = struct.Struct("<" + width * char)
            step = view.get("byteStride", sample.size)
            start = row.get("byteOffset", 0) + a
            end = start + (row["count"] - 1) * step + sample.size
            if not (0 <= a <= start <= end <= b <= len(binary)) or step < sample.size:
                raise ValueError("VRMA 关键帧偏移不完整。")
            samples = tuple(sample.unpack_from(binary, start + i * step) for i in range(row["count"]))
            cache[index] = (tuple(tuple(max(v / denominator, -1.0) for v in row) for row in samples)
                            if denominator is not None else samples)
        if len(cache[index][0]) != width:
            raise ValueError("VRMA 关键帧通道类型不一致。")
        return cache[index]

    result = []
    for n, clip in enumerate(doc["animations"], 1):
        tracks, faces = {}, {}
        hip = None
        for channel in clip["channels"]:
            node = channel["target"].get("node")
            semantic = bones.get(node)
            kind = channel["target"]["path"]
            if kind == "translation" and semantic == "hips" and "hips" in rig.bones:
                target, width = "hips", 3
            elif kind == "translation" and node in expressions:
                target, width = expressions[node], 3
            elif kind == "rotation" and semantic in BONES and semantic in rig.authored:
                target, width = rig.authored[semantic], 4
                try:
                    rest = joint_rest(nodes, parents, node)
                    rig.basis(target)
                except ValueError:
                    continue
            else:
                continue
            sampler = clip["samplers"][channel["sampler"]]
            times = tuple(v[0] for v in accessor(sampler["input"], 1))
            if not all(map(isfinite, times)) or any(a >= b for a, b in zip(times, times[1:])):
                raise ValueError("VRMA 的关键时刻无效。")
            samples = accessor(sampler["output"], width)
            mode = sampler.get("interpolation", "LINEAR")
            if mode not in ("STEP", "LINEAR", "CUBICSPLINE") or len(samples) != len(times) * (3 if mode == "CUBICSPLINE" else 1):
                raise ValueError("VRMA 的关键帧插值数据不匹配。")
            if width == 3 and target == "hips" and semantic == "hips":
                if not all(isfinite(value) for sample in samples for value in sample):
                    raise ValueError("动作骨盆位移包含无效数字。")
                try:
                    hip = HipTrack(times, samples, mode, *hip_basis(nodes, parents, node, rig))
                except (KeyError, IndexError, TypeError, ValueError):
                    pass  # An unsupported pelvis basis does not discard actual rotation or expression tracks.
            elif width == 3:
                faces[target] = ExpressionTrack(times, tuple(row[0] for row in samples), mode, target)
            else:
                tracks[target] = RotationTrack(times, samples, mode, rest, target)
        usable = [*tracks.values(), *faces.values(), *([hip] if hip is not None else [])]
        if usable:
            lo = min(track.times[0] for track in usable)
            hi = max(track.times[-1] for track in usable)
            result.append(MotionClip(clip.get("name") or f"动作 {n}", lo, hi, list(tracks.values()),
                                     list(faces.values()), n - 1, hip))
    if not result:
        raise ValueError("动作与这个演员没有可匹配的人体旋转或预设网格表情。")
    return result
