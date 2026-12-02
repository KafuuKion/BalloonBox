"""Set an actor's authored eye bones for a still, preserving the rest of the pose."""
from math import atan2, degrees, hypot

from PyQt5.QtGui import QMatrix4x4, QQuaternion, QVector3D
from PyQt5.QtWidgets import QComboBox, QDialog, QDialogButtonBox, QFormLayout, QLabel

from stage_camera import depth_at, view_basis
from stage_proxy import stage_transform
from stage_vrm_bone_picker import joint_matrices
from stage_vrm_motion import hermite
from stage_vrm_motion_ui import actor_label
from stage_vrm_pose_authoring import record_actor_pose
from stage_vrm_pose_transfer import Rig, inv, joint_rest, mul, unit
from stage_vrm_pose_ui import pose_tool_available


def rest(rig, key):
    # LookAt uses the actual glTF rest space; the portable motion retargeter's
    # extra canonical VRM 0.x rotation is deliberately not applied here.
    return joint_rest(rig.nodes, rig.parents, rig.bones[key])


def qt_quaternion(value):
    x, y, z, w = value
    return QQuaternion(w, x, y, z)


def mapped_angle(data, name, angle, legacy):
    prefix = "lookAt" if legacy else "rangeMap"
    bounds = data.get(prefix + name) or {}
    limit = bounds.get("xRange" if legacy else "inputMaxValue", 90)
    output = bounds.get("yRange" if legacy else "outputScale", 10)
    t = min(1., abs(angle) / limit) if limit > 0 else float(angle != 0)
    if legacy and (curve := bounds.get("curve")):
        # Legacy authored Unity AnimationCurve keys: t, value, incoming,
        # outgoing. VRM 1.0 uses the linear range map from the same source.
        keys = list(zip(*(iter(curve),) * 4))
        if t <= keys[0][0]:
            t = keys[0][1]
        else:
            for (a, x, _, dx), (b, y, dy, _) in zip(keys, keys[1:]):
                if t <= b:
                    span = b - a
                    t = hermite(x, y, dx, dy, (t - a) / span, span)
                    break
            else:
                t = keys[-1][1]
    return t * output


def authored_eye_gaze(rig, actor, pivot, joints, world_target):
    data = rig.look_at
    if not isinstance(data, dict):
        raise ValueError("此演员没有受支持的作者眼骨视线设置；未改变姿势。")
    kind = data.get("lookAtTypeName" if rig.legacy else "type", "Bone" if rig.legacy else "bone")
    if kind != ("Bone" if rig.legacy else "bone"):
        raise ValueError("此演员没有受支持的作者眼骨视线设置；未改变姿势。")
    head, *eyes = ("head", "leftEye", "rightEye")
    if any(key not in rig.bones for key in (head, *eyes)):
        raise ValueError("此演员未声明完整的头部和眼骨；未改变姿势。")
    _, head_rest = rest(rig, head)
    into_actor, _ = stage_transform(pivot, actor).inverted()
    hips = (actor.get("portablePose") or {}).get("hipsTranslationM")
    current = QMatrix4x4(joint_matrices(rig, (head,), joints, hips)[head])
    # Legacy firstPersonBoneOffset is for the HMD, not the head LookAt origin.
    offset = (0, 0, 0) if rig.legacy else data.get("offsetFromHeadBone", (0, .06, 0))
    current.translate(*offset)
    current.rotate(qt_quaternion(inv(head_rest)))
    into_look_space, usable = current.inverted()
    if not usable:
        raise ValueError("此演员的当前头部变换无法用于视线定格。")
    direction = into_look_space.map(into_actor.map(world_target))
    x, y, z = direction.x(), direction.y(), direction.z()
    if not any((x, y, z)):
        raise ValueError("视线目标与头部重合；可改选镜头或另一位演员。")
    yaw = degrees(atan2(x, abs(z) if rig.legacy else z))
    pitch = degrees(atan2(-y, hypot(x, z)))
    edits = dict(joints)
    for eye in eyes:
        leftward = yaw > 0
        horizontal = "HorizontalOuter" if leftward == (eye == "leftEye") else "HorizontalInner"
        vertical = "VerticalDown" if pitch > 0 else "VerticalUp"
        dy = mapped_angle(data, horizontal, yaw, rig.legacy) * (1 if leftward else -1)
        dx = mapped_angle(data, vertical, pitch, rig.legacy) * (1 if pitch > 0 else -1)
        delta = QQuaternion.fromAxisAndAngle(0, 1, 0, dy) * QQuaternion.fromAxisAndAngle(1, 0, 0, dx)
        local, world = rest(rig, eye)
        q = (delta.x(), delta.y(), delta.z(), delta.scalar())
        edits[eye] = list(unit(mul(mul(mul(local, inv(world)), q), world)))
    return edits


def camera_eye(camera):
    if camera.get("focusM") is None or camera.get("fitSpanM") is None:
        raise ValueError("请先让摄影镜头完成取景。")
    back, _, _ = view_basis(camera["angles"])
    return QVector3D(*(a + depth_at(camera) * b for a, b in zip(camera["focusM"], back)))


class GazeTargetDialog(QDialog):
    def __init__(self, stage, actor, others):
        super().__init__(stage)
        self.setWindowTitle(f"定格眼睛视线 · {actor_label(stage, actor)}")
        form = QFormLayout(self)
        note = QLabel("只调整此演员的作者眼骨，保留全部其它姿势及表情。"
                      "使用现在镜头或另一演员头部的位置；后续移动不会自动转眼。")
        note.setWordWrap(True)
        form.addRow(note)
        self.target = QComboBox()
        self.target.setAccessibleName("摄影视线目标")
        self.target.addItem("当前摄影镜头", None)
        for other in others:
            self.target.addItem("看向演员：" + actor_label(stage, other), other["id"])
        form.addRow("目标", self.target)
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        buttons.button(QDialogButtonBox.Ok).setText("定格视线")
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        form.addRow(buttons)


def choose_gaze(stage):
    actor = stage.selected_object()
    if (actor is None or stage.import_batch is not None or not pose_tool_available(stage)
            or not (proxy := stage.rows.get(actor["id"], {}).get("proxy"))):
        return
    stage.finish_for_view_change()
    identity = stage.expected_source(actor)
    others = [item for item in stage.objects if item["id"] != actor["id"]
              and item["asset"].lower().endswith(".vrm")
              and stage.rows.get(item["id"], {}).get("sourceSHA256")]
    try:
        rig = Rig(actor["asset"], identity)
        dialog = GazeTargetDialog(stage, actor, others)
        if not dialog.exec():
            return
        target_id = dialog.target.currentData()
        if target_id is None:
            point = camera_eye(stage.camera)  # Not the temporary orthographic editing view.
        else:
            other = next(item for item in others if item["id"] == target_id)
            other_rig = Rig(other["asset"], stage.expected_source(other))
            other_pose = other.get("portablePose") or {}
            other_joints = other_pose.get("jointLocalRotation", {})
            rest(other_rig, "head")  # Verify the declared head's actual authored transform.
            head = joint_matrices(other_rig, ("head",), other_joints, other_pose.get("hipsTranslationM"))["head"].map(QVector3D())
            point = stage_transform(stage.rows[target_id]["proxy"]["pivot"], other).map(head)
        pose = actor.get("portablePose")
        joints = (pose or {}).get("jointLocalRotation", {})
        expressions = ((pose or {}).get("meshExpressions") if pose else actor.get("expressionWeights")) or {}
        edits = authored_eye_gaze(rig, actor, proxy["pivot"], joints, point)
        if edits != joints:
            record_actor_pose(stage, actor, identity, edits, expressions, "定格演员的摄影视线")
    except (AttributeError, KeyError, IndexError, TypeError, OSError, ValueError) as error:
        stage.report(f"未定格视线：{error}")
