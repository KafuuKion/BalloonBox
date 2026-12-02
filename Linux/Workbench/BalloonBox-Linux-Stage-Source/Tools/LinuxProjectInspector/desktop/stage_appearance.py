"""Non-destructive PBR factors for a static object instance."""
from pathlib import Path

from PyQt5.QtCore import Qt, pyqtSignal
from PyQt5.QtGui import QColor
from PyQt5.QtWidgets import (QCheckBox, QColorDialog, QComboBox, QDialog, QDialogButtonBox,
                             QDoubleSpinBox, QFileDialog, QFormLayout, QInputDialog, QLabel, QMessageBox, QPushButton)

from stage_scene_file import STAGE_FILTER


class MaterialDialog(QDialog):
    draft_changed = pyqtSignal()
    fields = ("rgb", "metallic", "roughness")

    def __init__(self, parent, materials, overrides, section, other_overrides=(), *, source_identity=None):
        super().__init__(parent)
        self.materials = {material["appearanceSlot"]: material for material in materials}
        self.overrides = overrides.copy()
        self.other_overrides = other_overrides
        self.source_identity = source_identity
        self.touched = {}
        form = QFormLayout(self)
        if other_overrides:
            self.setWindowTitle(f"编辑 {1 + len(other_overrides)} 个同源实例的材质")
            message = QLabel("显示主选值。只将本次调整、同步或恢复的参数用于这些实例；其它参数及异源物体不变。"
                             "原模型、纹理和透明度不变。")
        else:
            self.setWindowTitle("编辑此物体的材质")
            message = QLabel("只改变此场景里的当前实例。原模型、纹理和透明度不变。")
        message.setWordWrap(True)
        form.addRow(message)
        if source_identity is not None:
            reuse = QPushButton("从已保存场景带入同源材质…")
            reuse.setAutoDefault(False)
            reuse.setToolTip("只带入同一原模型的材质参数，不加入物体或载入来源场景。")
            reuse.clicked.connect(self.reuse_saved_appearance)
            form.addRow(reuse)
            self.reuse_note = QLabel()
            self.reuse_note.setTextFormat(Qt.PlainText)
            self.reuse_note.setWordWrap(True)
            self.reuse_note.hide()
            form.addRow(self.reuse_note)
        self.slots = QComboBox()
        for key, material in self.materials.items():
            self.slots.addItem(material["name"], key)
            if section is not None and material.get("key") == section:
                self.slots.setCurrentIndex(self.slots.count() - 1)
        form.addRow("材质槽", self.slots)
        self.color = QPushButton()
        self.color.clicked.connect(self.choose_color)
        form.addRow("基色", self.color)
        self.numeric = {}
        for field, label in (("metallic", "金属度"), ("roughness", "粗糙度")):
            spin = QDoubleSpinBox()
            spin.setRange(0, 1)  # Normalized PBR factor, not a product quality limit.
            spin.setDecimals(4)
            spin.setSingleStep(0.05)
            spin.setKeyboardTracking(False)
            spin.valueChanged.connect(lambda value, field=field: self.change(field, value))
            self.numeric[field] = spin
            form.addRow(label, spin)
        self.reset = QPushButton("恢复此材质槽的原作参数")
        self.reset.clicked.connect(self.reset_slot)
        form.addRow(self.reset)
        if other_overrides:
            sync = QPushButton("同步此材质槽的全部主选参数")
            sync.clicked.connect(self.sync_slot)
            form.addRow(sync)
        self.preview = QCheckBox("在主视口试看本次调整")
        self.preview.setChecked(True)
        self.preview.setToolTip("用当前实际灯光试看；取消或关闭试看不会改场景。"
                                "保存、摄影监看和成片都不使用未确认材质。")
        self.preview.toggled.connect(lambda _: self.draft_changed.emit())
        form.addRow(self.preview)
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        form.addRow(buttons)
        self.slots.currentIndexChanged.connect(self.refresh)
        self.refresh()

    def reuse_saved_appearance(self):
        stage = self.parent()
        path, _ = QFileDialog.getOpenFileName(
            self, "选择材质所在的静态场景", str(stage.path.parent) if stage.path else "", STAGE_FILTER,
        )
        if not path:
            return
        path = Path(path)
        source = stage.read_stage(path)
        if source is None:
            QMessageBox.information(self, "无法读取场景材质", "来源场景无法打开，当前材质未改。")
            return
        choices = {}
        for index, item in enumerate(source["objects"], 1):
            if item.get("sourceSHA256") != self.source_identity:
                continue
            name = item.get("displayName") or Path(item["asset"]).stem
            recipe = item.get("materialOverrides", {})
            hint = f"{len(recipe)} 个已调材质槽" if recipe else "未调整，使用原作参数"
            choices[f"{index} · {name} · {hint}"] = recipe, item["id"]
        if not choices:
            QMessageBox.information(self, "没有可复用的同源材质",
                                    "来源场景没有记录同一原模型的实例，当前材质未改。")
            return
        default = next((i for i, (_, source_id) in enumerate(choices.values())
                        if source_id == source.get("selection")), 0)
        prompt = "采用哪一个同源实例的材质？将替换可编辑材质槽的基色、金属度及粗糙度；取消外层编辑可放弃。"
        label, accepted = QInputDialog.getItem(self, "选择来源实例", prompt, list(choices), default, False)
        if not accepted:
            return
        recipe, _ = choices[label]
        for key in self.materials:
            fields = {field: recipe[key][field] for field in self.fields if field in recipe.get(key, {})}
            if fields:
                self.overrides[key] = fields
            else:
                self.overrides.pop(key, None)
            self.touched[key] = set(self.fields)
        self.reuse_note.setText(f"已采用「{path.name}」的 {label}。还可微调，确认后才应用。")
        self.reuse_note.show()
        self.refresh()
        self.draft_changed.emit()

    def refresh(self):
        key = self.slots.currentData()
        values = {**self.materials[key], **self.overrides.get(key, {})}
        self.rgb = values["rgb"]
        self.color.setText(QColor.fromRgbF(*self.rgb).name().upper())
        for field, spin in self.numeric.items():
            muted = spin.blockSignals(True)
            spin.setValue(values[field])
            spin.blockSignals(muted)
        self.update_reset()

    def update_reset(self):
        key = self.slots.currentData()
        edited = self.touched.get(key, set())
        self.reset.setEnabled(key in self.overrides
            or any(set(values.get(key, {})) - edited for values in self.other_overrides))

    def choose_color(self):
        value = QColorDialog.getColor(QColor.fromRgbF(*self.rgb), self, "选择基色")
        if value.isValid() and value.name().upper() != self.color.text():
            self.change("rgb", list(value.getRgbF()[:3]))
            self.refresh()

    def change(self, field, value):
        key = self.slots.currentData()
        self.touched.setdefault(key, set()).add(field)
        revised = self.overrides.get(key, {}).copy()
        if value == self.materials[key][field]:
            revised.pop(field, None)
        else:
            revised[field] = value
        if revised:
            self.overrides[key] = revised
        else:
            self.overrides.pop(key, None)
        self.update_reset()
        self.draft_changed.emit()

    def sync_slot(self):
        self.touched[self.slots.currentData()] = set(self.fields)
        self.update_reset()
        self.draft_changed.emit()

    def reset_slot(self):
        self.overrides.pop(self.slots.currentData(), None)
        self.sync_slot()
        self.refresh()

    def apply_to(self, existing):
        """Only explicit field edits (or the explicit reset of a slot) leave the dialog."""
        for key, fields in self.touched.items():
            values = self.overrides.get(key, {})
            revised = existing.get(key, {}).copy()
            for field in fields:
                if field in values:
                    revised[field] = values[field]
                else:
                    revised.pop(field, None)
            if revised:
                existing[key] = revised
            else:
                existing.pop(key, None)
