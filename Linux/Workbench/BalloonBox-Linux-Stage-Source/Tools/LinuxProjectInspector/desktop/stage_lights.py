"""An independent set of stage lights, edited on the existing undo stack."""
from copy import deepcopy
from itertools import count
from pathlib import Path
import sys
import uuid

from PyQt5.QtCore import QSignalBlocker, Qt
from PyQt5.QtGui import QColor, QIcon, QPixmap
from PyQt5.QtWidgets import (
    QCheckBox, QColorDialog, QComboBox, QDialog, QDialogButtonBox, QDoubleSpinBox, QFileDialog, QFormLayout,
    QHBoxLayout, QLabel, QListWidget, QListWidgetItem, QPushButton, QUndoCommand, QVBoxLayout, QWidget,
)

from stage_camera import film_basis
from stage_environment import EnvironmentPanel
from stage_scene_file import STAGE_FILTER


class LightEdit(QUndoCommand):
    def __init__(self, panel, label, before, after):
        super().__init__(label)
        self.panel, self.before, self.after = panel, before, after

    def redo(self):
        self.panel.apply(self.after)

    def undo(self):
        self.panel.apply(self.before)


class LightingRigEdit(QUndoCommand):
    def __init__(self, panel, before, after):
        super().__init__("复用场景灯光设置")
        self.panel, self.before, self.after = panel, deepcopy(before), deepcopy(after)

    def apply(self, state):
        direct, studio, environment = state
        self.panel.restore(direct)
        self.panel.restore_studio(studio)
        self.panel.environment.restore(environment)
        self.panel.stage.changed()
        self.panel.stage.render_soon()

    def redo(self):
        self.apply(self.after)

    def undo(self):
        self.apply(self.before)


class LightingRigDialog(QDialog):
    def __init__(self, panel, filename, source):
        super().__init__(panel.stage)
        self.setWindowTitle("复用场景灯组")
        layout = QVBoxLayout(self)
        title = QLabel(filename)
        title.setTextFormat(Qt.PlainText)
        layout.addWidget(title)
        description = QLabel("选择要复用的整个布光或个别设置；当前背景、镜头和物体不会改变。")
        description.setWordWrap(True)
        layout.addWidget(description)
        lamps = source.get("lights") or []
        self.direct = QComboBox()
        self.direct.setAccessibleName("场景灯处理方式")
        self.direct.addItem("保留当前场景灯", "keep")
        if lamps:
            self.direct.addItem(f"追加来源 {len(lamps)} 盏灯", "append")
            self.direct.setCurrentIndex(1)
        if panel.lights:
            self.direct.addItem(f"替换为来源的 {len(lamps)} 盏灯" if lamps else "移除当前场景灯（来源无场景灯）",
                                "replace")
        layout.addWidget(self.direct)
        self.studio = QCheckBox("采用来源的默认棚灯（开启）" if source.get("studioLights", True) else
                               "采用来源的默认棚灯（关闭）")
        layout.addWidget(self.studio)
        incoming = source.get("environmentLight")
        self.environment = QCheckBox("采用来源的 HDR 全景环境光" if incoming else
                                    "移除当前 HDR 环境光（来源未使用全景）")
        self.environment.setEnabled(incoming is not None or panel.environment.value is not None)
        if incoming:
            panorama = QLabel(f"{Path(incoming['asset']).name} · {incoming['yawDegrees']:g}°"
                              + ("" if incoming["enabled"] else " · 已停用"))
            panorama.setTextFormat(Qt.PlainText)
            layout.addWidget(panorama)
        layout.addWidget(self.environment)
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        self.confirm = buttons.button(QDialogButtonBox.Ok)
        self.confirm.setText("应用所选灯光")
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        layout.addWidget(buttons)
        self.direct.currentIndexChanged.connect(self.refresh)
        self.studio.toggled.connect(self.refresh)
        self.environment.toggled.connect(self.refresh)
        self.refresh()

    def refresh(self):
        self.confirm.setEnabled(self.direct.currentData() != "keep" or self.studio.isChecked()
                                or self.environment.isChecked())


class StudioLightsEdit(QUndoCommand):
    def __init__(self, panel, enabled):
        super().__init__("启用默认棚灯" if enabled else "关闭默认棚灯")
        self.panel, self.enabled = panel, enabled

    def apply(self, enabled):
        self.panel.restore_studio(enabled)
        self.panel.stage.changed()
        self.panel.stage.render_soon()

    def redo(self):
        self.apply(self.enabled)

    def undo(self):
        self.apply(not self.enabled)


class StageLights(QWidget):
    def __init__(self, stage):
        super().__init__()
        self.stage = stage
        self.lights, self.selection = [], None
        self.preview_light = self.point_draft = None
        self.studio = QCheckBox("使用默认棚灯")
        self.studio.setToolTip("独立于场景中的自设灯。关闭后可仅用自设灯照亮物体；原背景不变。")
        self.restore_studio(True)
        self.studio.toggled.connect(self.choose_studio)
        self.list = QListWidget()
        self.list.setAccessibleName("场景灯光")
        self.list.currentItemChanged.connect(self.select)
        self.add = QPushButton("添加点光源")
        self.add.clicked.connect(self.add_light)
        self.add_directional = QPushButton("添加方向光")
        self.add_directional.clicked.connect(self.add_directional_light)
        self.remove = QPushButton("移除所选灯")
        self.remove.clicked.connect(self.remove_light)
        toolbar = QHBoxLayout()
        toolbar.addWidget(self.add)
        toolbar.addWidget(self.add_directional)
        self.enabled = QCheckBox("启用")
        self.enabled.toggled.connect(lambda enabled: self.edit("灯光启用状态", enabled=enabled))
        self.color = QPushButton("更改色调…")
        self.color.clicked.connect(self.choose_color)
        self.intensity = self.field(0.0, 0.1)
        self.intensity.setToolTip("相对亮度，不是摄影测光单位")
        self.intensity.valueChanged.connect(lambda value: self.edit("灯光强度", intensity=value))
        self.position = [self.field(-sys.float_info.max, 10, " mm") for _ in range(3)]
        form = QFormLayout()
        form.addRow(self.enabled)
        form.addRow("强度", self.intensity)
        form.addRow("色调", self.color)
        for axis, field in enumerate(self.position):
            form.addRow(f"{'XYZ'[axis]} 位置", field)
            field.valueChanged.connect(lambda value, axis=axis: self.edit_position(axis, value))
        self.direction = [self.field(-limit, 5, "°") for limit in (180, 90)]
        for axis, (field, limit, label) in enumerate(zip(self.direction, (180, 90), ("水平方向", "垂直方向"))):
            field.setMaximum(limit)
            field.valueChanged.connect(lambda value, axis=axis: self.edit_direction(axis, value))
            form.addRow(label, field)
        self.direction[0].setWrapping(True)
        self.direction[0].setToolTip("不随相机转动：0° 从 +Z 来，90° 从 +X 来。")
        self.direction[1].setToolTip("0° 水平，90° 从正上方来。方向光不因物体离灯更远而变暗。")
        self.vector_form = form
        layout = QVBoxLayout(self)
        layout.addWidget(self.studio)
        layout.addLayout(toolbar)
        self.reuse = QPushButton("从场景复用灯组…")
        self.reuse.setToolTip("从另一份静态场景取场景灯，也可带入其棚灯和 HDR 全景，不切换模型、镜头或背景。")
        self.reuse.clicked.connect(self.choose_rig)
        layout.addWidget(self.reuse)
        layout.addWidget(self.list, 1)
        layout.addWidget(self.remove)
        self.place_point = QPushButton("在视口摆放点光源", checkable=True)
        self.place_point.setToolTip("拖动灯位标记，或点按画幅指定新位置；保持相机空间的深度。"
                                    "可环绕从另一侧摆放；Esc 取消本次拖动并退出。")
        self.place_point.toggled.connect(self.toggle_point_placement)
        self.place_point.hide()  # Available only when a point lamp is selected.
        layout.addWidget(self.place_point)
        layout.addLayout(form)
        self.environment = EnvironmentPanel(stage)
        layout.addWidget(self.environment)
        self.refresh()

    @staticmethod
    def field(minimum, step, suffix=""):
        field = QDoubleSpinBox(decimals=3, suffix=suffix)
        field.setRange(minimum, sys.float_info.max)
        field.setSingleStep(step)
        field.setKeyboardTracking(False)
        return field

    def selected(self):
        return next((p for p in self.lights if p["id"] == self.selection), None)

    def state(self):
        return deepcopy((self.lights, self.selection))

    def restore_studio(self, enabled):
        self.studio_enabled = enabled
        with QSignalBlocker(self.studio):
            self.studio.setChecked(enabled)

    def choose_studio(self, enabled):
        if self.studio_enabled != enabled:
            self.stage.history.push(StudioLightsEdit(self, enabled))
            self.stage.history_actions()

    def restore(self, state):
        self.lights, self.selection = deepcopy(state)
        self.refresh()

    def apply(self, state):
        self.restore(state)
        self.stage.changed()
        self.stage.render_soon()

    def record(self, name, after):
        before = self.state()
        if before != after:
            self.stage.history.push(LightEdit(self, name, before, after))
            self.stage.history_actions()

    def refresh(self):
        with QSignalBlocker(self.list):
            self.list.clear()
            for light in self.lights:
                row = QListWidgetItem(light["name"] + ("" if light["enabled"] else "（停用）"))
                row.setToolTip("方向光" if "directionAngles" in light else "点光源")
                row.setData(Qt.UserRole, light["id"])
                self.list.addItem(row)
                if light["id"] == self.selection:
                    self.list.setCurrentItem(row)
        self.refresh_fields()

    def refresh_fields(self):
        light = self.selected()
        for widget in (self.remove, self.enabled, self.color, self.intensity, *self.position, *self.direction):
            widget.setEnabled(light is not None)
        point = light is not None and "directionAngles" not in light
        if not point and self.place_point.isChecked():
            self.place_point.setChecked(False)
        self.place_point.setEnabled(point)
        self.place_point.setVisible(point)
        if light is None:
            self.color.setIcon(QIcon())
        else:
            swatch = QPixmap(14, 14)
            swatch.fill(QColor.fromRgbF(*light["rgb"]))
            self.color.setIcon(QIcon(swatch))
        with QSignalBlocker(self.enabled):
            self.enabled.setChecked(bool(light and light["enabled"]))
        angles = light.get("directionAngles") if light else None
        for fields, show in ((self.position, angles is None), (self.direction, angles is not None)):
            for field in fields:
                field.setVisible(show)
                self.vector_form.labelForField(field).setVisible(show)
        if angles is not None:
            for widget, value in zip(self.direction, angles):
                with QSignalBlocker(widget):
                    widget.setValue(value)
        values = [0, 0, 0] if light is None else [x * 1000 for x in self.point_position(light)]
        values.append(0 if light is None else light["intensity"])
        for widget, value in zip([*self.position, self.intensity], values):
            with QSignalBlocker(widget):
                widget.setValue(value)

    def select(self, current, _):
        self.selection = current.data(Qt.UserRole) if current else None
        self.refresh_fields()
        self.stage.changed()
        if self.place_point.isChecked():
            self.stage.viewport.update()

    def toggle_point_placement(self, active):
        self.stage.viewport.update()
        if active:
            self.stage.report("拖动点光源标记，或点按画幅放置。灯的深度不变；Esc 可退出。")

    def point_position(self, light):
        if self.point_draft and self.point_draft[0] == light["id"]:
            return self.point_draft[1]
        return light["positionM"]

    def set_point_draft(self, identity, position):
        light = self.selected()
        if light is None or light["id"] != identity or position == self.point_position(light):
            return False
        self.point_draft = identity, position
        for field, value in zip(self.position, position):
            with QSignalBlocker(field):
                field.setValue(value * 1000)
        return True

    def clear_point_draft(self):
        if self.point_draft is not None:
            self.point_draft = None
            self.refresh_fields()

    def light_for_preview(self, *, include_audition=True):
        lamps = self.lights
        if self.point_draft is not None:
            identity, position = self.point_draft
            lamps = [{**lamp, "positionM": position} if lamp["id"] == identity else lamp for lamp in lamps]
        return lamps + [self.preview_light] if include_audition and self.preview_light else lamps

    def show_preview(self, light):
        if self.preview_light != light:
            self.preview_light = light
            self.stage.render_soon()

    @staticmethod
    def default_point_position(camera):
        focus, span = camera.get("focusM") or [0, 0, 0], camera.get("fitSpanM") or 1
        back, right, up = film_basis(camera)
        return [p + span * (.8 * b + .27 * r + .36 * u)
                for p, b, r, u in zip(focus, back, right, up)]

    def default_light(self, prefix="点光源"):
        names = {light["name"] for light in self.lights}
        name = next(f"{prefix} {i}" for i in count(1) if f"{prefix} {i}" not in names)
        key = str(uuid.uuid4()).upper()
        return {"id": key, "name": name, "enabled": True, "intensity": 0.75,
                "rgb": [1.0, 1.0, 1.0], "positionM": self.default_point_position(self.stage.camera)}

    def add_light(self):
        light = self.default_light()
        self.record("添加点光源", (self.lights + [light], light["id"]))

    def add_directional_light(self):
        light = self.default_light("方向光")
        yaw, pitch = self.stage.camera["angles"]
        light["directionAngles"] = [(yaw + 35 + 180) % 360 - 180, min(90, pitch + 25)]
        light["positionM"] = [0, 0, 0]  # A directional source has no scene position.
        self.record("添加方向光", (self.lights + [light], light["id"]))

    def choose_rig(self):
        folder = str(self.stage.path.parent) if self.stage.path else ""
        path, _ = QFileDialog.getOpenFileName(self.stage, "选灯光所在的静态场景", folder, STAGE_FILTER)
        if not path:
            return
        source = self.stage.read_stage(Path(path))
        if source is None:
            return
        dialog = LightingRigDialog(self, Path(path).name, source)
        if not dialog.exec():
            return
        try:
            after = self.source_rig(source, dialog.direct.currentData(), dialog.studio.isChecked(),
                                    dialog.environment.isChecked())
        except (OSError, ValueError) as error:
            self.stage.report(f"未应用灯光：{error}；可先恢复原全景，或取消勾选环境光后只复用所需灯光。")
            return
        self.stage.finish_for_view_change()
        if self.apply_source_rig(after):
            self.stage.report("已应用选中的场景灯光，可一次撤回。物体、原背景和摄影机位不变。")

    def source_rig(self, source, mode, studio, environment):
        backdrop = source.get("environmentLight") if environment else self.environment.value
        if environment and backdrop is not None:
            if self.environment.fingerprint(backdrop["asset"]) != backdrop["sourceSHA256"]:
                raise ValueError("来源环境全景不是保存时的原文件。")
        studio_setting = source.get("studioLights", True) if studio else self.studio_enabled
        lamps = self.state()
        if mode != "keep":
            lamps = self.imported_lamps(source.get("lights") or [], source.get("lightSelection"), replace=mode == "replace")
        return lamps, studio_setting, backdrop

    def rig_state(self):
        return self.state(), self.studio_enabled, self.environment.value

    def apply_source_rig(self, after):
        before = self.rig_state()
        if before != after:
            self.stage.history.push(LightingRigEdit(self, before, after))
            self.stage.history_actions()
            return True
        return False

    def imported_lamps(self, lamps, source_selected, *, replace):
        kept = [] if replace else list(self.lights)
        occupied = {light["name"] for light in kept}
        source_id, incoming = {}, []
        for light in lamps:
            name = light["name"]
            if name in occupied:
                name = next(f"{name} ({i})" for i in count(2) if f"{name} ({i})" not in occupied)
            occupied.add(name)
            key = source_id[light["id"]] = str(uuid.uuid4()).upper()
            incoming.append({**light, "id": key, "name": name})
        selection = (self.selection if self.selection is not None and not replace else
                     source_id.get(source_selected, incoming[0]["id"] if incoming else None))
        return kept + incoming, selection

    def remove_light(self):
        if self.selection is not None:
            kept = [light for light in self.lights if light["id"] != self.selection]
            self.record("移除灯光", (kept, kept[-1]["id"] if kept else None))

    def edit(self, label, **fields):
        if self.selection is not None:
            after = [{**light, **fields} if light["id"] == self.selection else light for light in self.lights]
            self.record(label, (after, self.selection))

    def edit_position(self, axis, mm):
        light = self.selected()
        if light is not None:
            position = list(light["positionM"])
            position[axis] = mm / 1000
            self.edit(f"灯光 {'XYZ'[axis]} 位置", positionM=position)

    def edit_direction(self, axis, degrees):
        light = self.selected()
        if light is not None and "directionAngles" in light:
            angles = list(light["directionAngles"])
            angles[axis] = degrees
            self.edit(f"灯光{'水平' if axis == 0 else '垂直'}方向", directionAngles=angles)

    def choose_color(self):
        light = self.selected()
        if light is not None:
            color = QColorDialog.getColor(QColor.fromRgbF(*light["rgb"]), self, "灯光色调")
            if color.isValid():
                self.edit("灯光色调", rgb=list(color.getRgbF()[:3]))
