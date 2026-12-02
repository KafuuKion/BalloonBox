"""Edit an actor's declared humanoid joints through the portable sampler."""
from pathlib import Path
import sys

from PyQt5.QtCore import Qt
from PyQt5.QtGui import QQuaternion
from PyQt5.QtWidgets import QComboBox, QDialog, QDialogButtonBox, QDoubleSpinBox, QFormLayout, QLabel

from stage_vrm_motion import apply_motion_fields, motion_fields
from stage_vrm_pose_transfer import Rig, inv, mul, unit
from stage_vrm_pose_ui import pose_tool_available, restore_actor


# Stable user-facing regions, with canonical names mapped back to each
# avatar's authored names (especially the VRM 0.x thumb naming).
ARM_AND_HEAD = (
    ("head", "头"), ("neck", "颈"),
    ("leftShoulder", "左肩"), ("leftUpperArm", "左上臂"), ("leftLowerArm", "左小臂"), ("leftHand", "左腕"),
    ("rightShoulder", "右肩"), ("rightUpperArm", "右上臂"), ("rightLowerArm", "右小臂"), ("rightHand", "右腕"),
    ("leftEye", "左眼"), ("rightEye", "右眼"), ("jaw", "下颌"),
)
BODY = (("hips", "骨盆"), ("spine", "脊柱"), ("chest", "胸椎"), ("upperChest", "上胸椎"))
LEGS = tuple((side + key, text + label)
             for side, text in (("left", "左"), ("right", "右"))
             for key, label in (("UpperLeg", "大腿"), ("LowerLeg", "小腿"), ("Foot", "足"), ("Toes", "脚趾")))


def hand_bones(side, text):
    fingers = (("Thumb", "拇"), ("Index", "食"), ("Middle", "中"), ("Ring", "无名"), ("Little", "小"))
    for finger, label in fingers:
        names = ("Metacarpal", "Proximal", "Distal") if finger == "Thumb" else ("Proximal", "Intermediate", "Distal")
        for name, part in zip(names, ("根节", "中节", "末节")):
            yield side + finger + name, f"{text}{label}指{part}"


REGIONS = (
    ("upper", "头、臂和腕", ARM_AND_HEAD),
    ("torso", "骨盆与躯干", BODY),
    ("legs", "腿与脚", LEGS),
    ("leftHand", "左手手指", tuple(hand_bones("left", "左"))),
    ("rightHand", "右手手指", tuple(hand_bones("right", "右"))),
)


def authored_bone_groups(rig):
    for region, title, definitions in REGIONS:
        bones = []
        for canonical, label in definitions:
            key = rig.authored.get(canonical)
            if key is not None:
                try:
                    bones.append((key, label, rig.basis(key)[0]))
                except (ValueError, TypeError, IndexError):
                    continue  # No usable authored local transform.
        if bones:
            yield region, title, bones


class LocalPoseDialog(QDialog):
    def __init__(self, stage, actor, rig, joints, initial_bone=None):
        super().__init__(stage)
        ordinal = stage.objects.index(actor) + 1
        self.setWindowTitle(f"编辑局部骨姿 · {ordinal} · {Path(actor['asset']).stem}")
        self.original = joints
        self.edits, self.rest, self.euler, self.active = {}, {}, {}, None
        self.bone = QComboBox()
        self.bone.setAccessibleName("作者人体骨骼")
        for _, title, bones in authored_bone_groups(rig):
            if self.bone.count():
                self.bone.insertSeparator(self.bone.count())
            for key, label, rest in bones:
                self.rest[key] = rest
                self.bone.addItem(label, key)
                self.bone.setItemData(self.bone.count() - 1, title, Qt.ToolTipRole)
        if initial_bone is not None:
            self.bone.setCurrentIndex(self.bone.findData(initial_bone))
        form = QFormLayout(self)
        hint = QLabel("以作者静止姿态为零，沿各骨骼的局部轴旋转。先选择部位，可在一次应用中调整多个；"
                      "只调整所选演员，不改变摆位、表情或锚点。")
        hint.setWordWrap(True)
        form.addRow(hint)
        form.addRow("关节", self.bone)
        self.angles = []
        for axis in "XYZ":
            field = QDoubleSpinBox(decimals=2, suffix="°")
            field.setRange(-sys.float_info.max, sys.float_info.max)
            field.setKeyboardTracking(False)
            form.addRow(f"局部 {axis}", field)
            self.angles.append(field)
        self.bone.currentIndexChanged.connect(self.read_bone)
        self.read_bone()
        buttons = QDialogButtonBox(QDialogButtonBox.Apply | QDialogButtonBox.Cancel)
        self.apply = buttons.button(QDialogButtonBox.Apply)
        self.apply.setText("应用到所选演员")
        self.apply.clicked.connect(self.accept)
        buttons.rejected.connect(self.reject)
        form.addRow(buttons)

    def remember(self):
        if self.active is None:
            return
        for field in self.angles:
            field.interpretText()
        values = tuple(field.value() for field in self.angles)
        if values == self.baseline:
            self.edits.pop(self.active, None)
        else:
            self.edits[self.active] = values

    def read_bone(self):
        self.remember()
        key = self.active = self.bone.currentData()
        if key is None:
            return
        # Keep untouched imported quaternions verbatim; Euler angles are only
        # the UI representation of the delta relative to the authored basis.
        x, y, z, w = unit(mul(inv(self.rest[key]), self.original.get(key, self.rest[key])))
        vector = QQuaternion(w, x, y, z).toEulerAngles()
        angles = (vector.x(), vector.y(), vector.z())
        for field, value in zip(self.angles, angles):
            field.setValue(value)
        self.baseline = tuple(field.value() for field in self.angles)
        self.euler[key] = angles, self.baseline
        if key in self.edits:
            for field, value in zip(self.angles, self.edits[key]):
                field.setValue(value)

    def authored_joints(self):
        self.remember()
        result = dict(self.original)
        for key, angles in self.edits.items():
            if not any(angle % 360 for angle in angles):
                result.pop(key, None)  # Use the unchanged author's rest node.
                continue
            original, shown = self.euler[key]
            periodic = [(raw if entered == prior else entered) % 360
                        for raw, prior, entered in zip(original, shown, angles)]
            q = QQuaternion.fromEulerAngles(*periodic)
            result[key] = list(unit(mul(self.rest[key], (q.x(), q.y(), q.z(), q.scalar()))))
        return result


def choose_local_pose(stage, initial_bone=None, rig=None):
    if stage.import_batch is not None or not pose_tool_available(stage):
        return
    stage.flush_transform()
    actor = stage.selected_object()
    if not actor or Path(actor["asset"]).suffix.lower() != ".vrm":
        return
    identity = stage.expected_source(actor)
    prior = actor.get("portablePose")
    joints = (prior or {}).get("jointLocalRotation", {})
    expressions = ((prior.get("meshExpressions") if prior else actor.get("expressionWeights")) or {})
    try:
        rig = rig or Rig(actor["asset"], identity)
        dialog = LocalPoseDialog(stage, actor, rig, joints, initial_bone)
    except (KeyError, OSError, TypeError, ValueError) as error:
        stage.report(f"未打开人物骨姿：{error}")
        return
    if not dialog.rest:
        stage.report("此作者 VRM 没有可用的局部人体关节。")
        return
    if not dialog.exec():
        return
    edits = dialog.authored_joints()
    if edits == joints:
        return
    record_actor_pose(stage, actor, identity, edits, expressions, "编辑所选人物骨姿")


_KEEP_HIPS = object()


def record_actor_pose(stage, actor, identity, edits, expressions, title, *, motion_frame=None, hips=_KEEP_HIPS):
    if hips is _KEEP_HIPS:
        hips = (actor.get("portablePose") or {}).get("hipsTranslationM")
    pose = {"version": 2 if expressions else 1, "modelSHA256": identity,
            "requestedInstance": actor["id"], "jointLocalRotation": edits,
            **({"hipsTranslationM": hips} if hips is not None else {}),
            **({"meshExpressions": expressions} if expressions else {})}
    fields = motion_fields(actor, motion_frame) if motion_frame is not None else {}
    if not edits and not expressions and hips is None:
        # An empty portable record is deliberately invalid. Restoring the
        # original model already gives the correct no-override result.
        target = restore_actor(actor, pose, live_expression=True)
        if fields:
            apply_motion_fields(target, fields)
        after = [target if item["id"] == actor["id"] else item for item in stage.objects]
        stage.record(title, stage.object_state(), (after, stage.selection))
        return
    stage.begin_asset_lookup(
        {"actors": [{"id": actor["id"], "source": actor["asset"]}],
         "poses": [{**stage.with_source_identity(actor), "portablePose": pose,
                    **fields}], "poseTitle": title},
        "正在采样所选演员的姿势与表情；其它演员不变。")
