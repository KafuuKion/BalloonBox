"""Static anchor presentation; shares the pose and projection of the asset."""
import math
import sys
from PyQt5.QtCore import QPointF, Qt
from PyQt5.QtGui import QColor, QPainter, QPen, QPolygonF, QVector3D
from PyQt5.QtWidgets import QDialog, QDialogButtonBox, QDoubleSpinBox, QFormLayout, QLabel

from stage_group_transform import mat_vec, stage_orientation
from stage_proxy import project_to_stage, stage_transform


def coordinates(vector):
    return [vector.x(), vector.y(), vector.z()]


def world_point(item, pivot):
    anchor = item["anchor"]
    if anchor["enabled"]:
        return coordinates(stage_transform(pivot, item).map(QVector3D(*anchor["pointM"])))
    return anchor["pointM"]


def set_enabled(item, pivot, enabled):
    point = world_point(item, pivot)
    if enabled:
        inverse, _ = stage_transform(pivot, item).inverted()
        point = coordinates(inverse.map(QVector3D(*point)))
    item["anchor"] = {"enabled": enabled, "pointM": point}


def translate_anchor(item, delta):
    anchor = item["anchor"]
    target, key = (item, "translationM") if anchor["enabled"] else (anchor, "pointM")
    target[key] = [value + change for value, change in zip(target[key], delta)]


def rotate_about_bound_anchor(item, pivot, degrees):
    scale = item.get("uniformScale", 1.0)
    local = [(p - c) * scale for p, c in zip(item["anchor"]["pointM"], pivot)]
    before = mat_vec(stage_orientation(item["rotationDegrees"]), local)
    after = mat_vec(stage_orientation(degrees), local)
    item["translationM"] = [t + (a - b) for t, a, b in zip(item["translationM"], before, after)]
    item["rotationDegrees"] = degrees


class AnchorRotationDialog(QDialog):
    def __init__(self, stage, degrees):
        super().__init__(stage)
        self.setWindowTitle("绕启用的锚点旋转")
        self.original = list(degrees)
        layout = QFormLayout(self)
        hint = QLabel("输入物体的新角度。会补偿位移，让已绑定的表面点仍在原场景位置；相机不变。")
        hint.setWordWrap(True)
        layout.addRow(hint)
        self.fields = []
        for axis, angle in zip("XYZ", degrees):
            field = QDoubleSpinBox(decimals=3, suffix="°")
            field.setRange(-sys.float_info.max, sys.float_info.max)
            field.setValue(angle)
            field.setSingleStep(1)
            field.setKeyboardTracking(False)
            layout.addRow(f"{axis} 旋转", field)
            self.fields.append(field)
        self.initial = [field.value() for field in self.fields]
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        layout.addRow(buttons)

    def degrees(self):
        for field in self.fields:
            field.interpretText()
        return [field.value() if field.value() != initial else original
                for field, initial, original in zip(self.fields, self.initial, self.original)]


class AnchorPositionDialog(QDialog):
    def __init__(self, stage, position, bound):
        super().__init__(stage)
        self.position = position
        self.setWindowTitle("精确设置锚点位置")
        layout = QFormLayout(self)
        hint = QLabel("当前锚点已启用。更改场景坐标将同时平移物体，不改变其旋转。" if bound
                      else "当前锚点已停用。更改场景坐标只移动锚点，不移动物体。")
        hint.setWordWrap(True)
        layout.addRow(hint)
        self.fields = []
        for axis, metres in zip("XYZ", position):
            field = QDoubleSpinBox(decimals=3, suffix=" mm")
            field.setRange(-sys.float_info.max, sys.float_info.max)
            field.setValue(1000 * metres)
            field.setSingleStep(1)
            field.setKeyboardTracking(False)
            layout.addRow(f"场景 {axis}", field)
            self.fields.append(field)
        self.initial = [field.value() for field in self.fields]
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        layout.addRow(buttons)

    def offset(self):
        # Keep untouched coordinates exactly, even when their readout is rounded.
        for field in self.fields:
            field.interpretText()
        return [(field.value() / 1000 - prior) if field.value() != initial else 0.
                for field, initial, prior in zip(self.fields, self.initial, self.position)]


def portable_anchor(item, pivot):
    """Export both enabled and parked points in the original VRM's asset space."""
    if anchor := item.get("anchor"):
        point = anchor["pointM"]
        if not anchor["enabled"]:
            inverse, _ = stage_transform(pivot, item).inverted()
            point = coordinates(inverse.map(QVector3D(*point)))
        return {"enabled": anchor["enabled"], "localPointM": list(point)}
    return None


def validate_portable_anchor(anchor):
    point = anchor.get("localPointM") if isinstance(anchor, dict) else None
    if (not isinstance(point, list) or len(point) != 3
            or not all(type(x) in (int, float) and math.isfinite(x) for x in point)
            or type(anchor.get("enabled")) is not bool):
        raise ValueError("便携姿势的锚点不是有效的物体局部坐标。")
    return {"enabled": anchor["enabled"], "localPointM": point}


def restored_anchor(item, pivot, portable):
    point = portable["localPointM"]
    if not portable["enabled"]:
        point = coordinates(stage_transform(pivot, item).map(QVector3D(*point)))
    return {"enabled": portable["enabled"], "pointM": list(point)}


def project_anchor(size, camera, item, pivot):
    if size.isEmpty() or camera["focusM"] is None or camera["fitSpanM"] is None:
        return None
    project, _ = project_to_stage(size, camera)
    return project(QVector3D(*world_point(item, pivot)))


def draw_anchor(widget, point, enabled):
    painter = QPainter(widget)
    painter.setRenderHint(QPainter.Antialiasing)
    tint = QColor("#efd0ff")
    painter.setPen(QPen(tint, 2, Qt.SolidLine if enabled else Qt.DashLine))
    painter.setBrush(QColor("#794992") if enabled else QColor("#1e2634"))
    rhombus = [point + QPointF(x, y) for x, y in ((0, -8), (8, 0), (0, 8), (-8, 0))]
    painter.drawPolygon(QPolygonF(rhombus))
    painter.drawText(point + QPointF(13, 4), "锚点 · 固定" if enabled else "锚点 · 停用")
    painter.end()
