"""Place temporary viewport handles on the current real humanoid pivots."""
from math import hypot
from PyQt5.QtCore import QPointF, QSignalBlocker, Qt
from PyQt5.QtGui import QColor, QMatrix4x4, QPainter, QPainterPath, QPen, QQuaternion, QVector3D
from PyQt5.QtWidgets import QComboBox, QPushButton

from stage_proxy import project_to_stage, stage_transform
from stage_vrm_pose_authoring import authored_bone_groups, choose_local_pose
from stage_vrm_pose_transfer import IDENTITY, Rig
from stage_vrm_pose_ui import pose_tool_available


def joint_matrices(rig, bones, overrides, hips=None):
    authored_quaternions = {rig.bones[key]: q for key, q in overrides.items() if key in rig.bones}
    matrices = {}

    def matrix(index):
        if index not in matrices:
            node = rig.nodes[index]  # Editable bones already have an authored TRS chain.
            x, y, z, w = authored_quaternions.get(index, node.get("rotation", IDENTITY))
            local = QMatrix4x4()
            translation = hips if hips is not None and index == rig.bones.get("hips") else node.get("translation", (0, 0, 0))
            local.translate(*translation)
            local.rotate(QQuaternion(w, x, y, z))
            local.scale(*node.get("scale", (1, 1, 1)))
            parent = rig.parents.get(index)
            matrices[index] = local if parent is None else matrix(parent) * local
        return matrices[index]

    return {key: matrix(rig.bones[key]) for key in bones}


def joint_positions(rig, bones, overrides, hips=None):
    return {key: matrix.map(QVector3D()) for key, matrix in joint_matrices(rig, bones, overrides, hips).items()}


class BonePicker:
    def __init__(self, stage):
        self.stage = stage
        self.subject = self.identity = self.rig = self.current_pose = self.positions = None
        self.bones, self.regions = {}, {}
        self.region = QComboBox()
        self.region.setAccessibleName("视口骨骼区域")
        self.region.setToolTip("只显示所选骨区，避免不同关节的标记叠在一起。")
        self.region.hide()
        self.region.currentIndexChanged.connect(self.region_changed)
        self.button = QPushButton("在视口选骨")
        self.button.setCheckable(True)
        self.button.hide()
        self.button.setToolTip("只标记当前演员的可编辑关节；单击标记进入局部骨姿编辑。")
        self.button.toggled.connect(self.toggle)

    def refresh(self, actor, is_vrm, available):
        self.button.setVisible(is_vrm)
        self.button.setEnabled(available and is_vrm)
        if self.subject is not None and (not available or not is_vrm or self.subject != actor["id"]
                                         or self.identity != self.stage.expected_source(actor)):
            self.button.setChecked(False)

    def toggle(self, on):
        stage = self.stage
        if on:
            actor = stage.selected_object()
            if not actor or not pose_tool_available(stage):
                self.button.setChecked(False)
                return
            try:
                self.identity = stage.expected_source(actor)
                self.rig = Rig(actor["asset"], self.identity)
                groups = list(authored_bone_groups(self.rig))
                self.regions = {region: {key: label for key, label, _ in bones}
                                for region, _, bones in groups}
                if not self.regions:
                    raise ValueError("没有可编辑的局部人体关节。")
            except (KeyError, OSError, TypeError, ValueError) as error:
                stage.report(f"未显示关节：{error}")
                self.button.setChecked(False)
                return
            self.subject = actor["id"]
            with QSignalBlocker(self.region):
                self.region.clear()
                for region, title, _ in groups:
                    self.region.addItem(f"选骨区域：{title}", region)
            self.region.setVisible(len(self.regions) > 1)
            self.region_changed()
            stage.report("先选骨区，再点击当前演员的真实关节标记，可打开该关节的局部骨姿。")
        else:
            self.subject = self.identity = self.rig = self.current_pose = self.positions = None
            self.bones, self.regions = {}, {}
            self.region.hide()
            stage.viewport.update()

    def region_changed(self):
        self.bones = self.regions.get(self.region.currentData(), {})
        self.current_pose = self.positions = None
        self.stage.viewport.update()

    def projected(self):
        stage = self.stage
        view = stage.presented_view
        if (self.subject is None or stage.import_batch is not None or not view or not stage.readback_aligned
                or stage.presented_revision != stage.layout_revision or view["camera"] != stage.editing_camera):
            return {}
        item = next((item for item in stage.visible_view(view)["objects"] if item["id"] == self.subject), None)
        proxy = stage.rows.get(self.subject, {}).get("proxy")
        canvas = stage.framing.canvas(view["aspect"])
        if not item or not proxy or canvas.isEmpty():
            return {}
        pose = item.get("portablePose") or {}
        key = pose.get("jointLocalRotation", {}), pose.get("hipsTranslationM")
        if key != self.current_pose:
            self.positions = joint_positions(self.rig, self.bones, *key)
            self.current_pose = key
        project, _ = project_to_stage(canvas, view["camera"])
        into_stage = stage_transform(proxy["pivot"], item)
        points = {key: project(into_stage.map(point)) for key, point in self.positions.items()}
        return {key: point for key, point in points.items() if point is not None and canvas.contains(point)}

    def hit(self, point):
        nearest = None
        distance = 9.0  # Logical pixels: a small click target on each actual pivot.
        for key, center in self.projected().items():
            delta = center - point
            new = hypot(delta.x(), delta.y())
            if new < distance:
                nearest, distance = key, new
        return nearest

    def edit(self, key, subject):
        if self.subject == subject == self.stage.selection and key in self.bones:
            choose_local_pose(self.stage, key, self.rig)

    def paint(self, viewport):
        points = self.projected()
        if not points:
            return
        painter = QPainter(viewport)
        painter.setRenderHint(QPainter.Antialiasing)
        painter.setPen(QPen(QColor("#18353b"), 2))
        painter.setBrush(QColor("#74e7bf"))
        for point in points.values():
            painter.drawEllipse(point, 5.5, 5.5)
        canvas = viewport.frame_rect()
        painter.setClipRect(canvas)
        labels = {
            "upper": ("head", "leftLowerArm", "rightLowerArm"),
            "torso": ("hips", "chest"),
            "legs": ("leftLowerLeg", "rightLowerLeg", "leftFoot", "rightFoot"),
        }
        for key in labels.get(self.region.currentData(), ()):
            if key in points:
                point, label = points[key], self.bones[key]
                width = painter.fontMetrics().horizontalAdvance(label)
                x = point.x() + 8 if point.x() + width + 11 < canvas.right() else point.x() - width - 8
                text = QPainterPath()
                text.addText(QPointF(x, max(canvas.top() + painter.fontMetrics().ascent() + 2, point.y() - 6)),
                             painter.font(), label)
                painter.strokePath(text, QPen(QColor("#18353b"), 3, Qt.SolidLine, Qt.RoundCap, Qt.RoundJoin))
                painter.fillPath(text, QColor("#b2ffea"))
        painter.end()
