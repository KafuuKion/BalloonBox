"""Edit the selected character's author-defined facial morphs."""
from PyQt5.QtCore import QSignalBlocker
from PyQt5.QtWidgets import QComboBox, QDoubleSpinBox, QFormLayout, QGroupBox
from stage_vrm_pose_authoring import record_actor_pose
from stage_vrm_pose_ui import pose_tool_available


class StageExpressions(QGroupBox):
    def __init__(self, stage):
        super().__init__("人物表情（网格）", stage)
        self.stage = stage
        self.names = []
        self.shown_weight = 0.
        self.choose = QComboBox()
        self.choose.setAccessibleName("模型表情")
        self.weight = QDoubleSpinBox(suffix="%", decimals=1, maximum=100)
        self.weight.setKeyboardTracking(False)
        self.weight.setSingleStep(5)
        self.weight.setAccessibleName("表情强度")
        layout = QFormLayout(self)
        layout.addRow(self.choose)
        layout.addRow("强度", self.weight)
        self.choose.currentTextChanged.connect(self.read_weight)
        self.weight.editingFinished.connect(self.apply_weight)
        self.hide()

    def refresh(self, names, available):
        if self.names != names:
            prior = self.choose.currentText()
            self.names = names
            with QSignalBlocker(self.choose):
                self.choose.clear()
                self.choose.addItems(names)
                if prior in names:
                    self.choose.setCurrentText(prior)
        self.setVisible(bool(names))
        self.setEnabled(available)
        self.read_weight()

    def read_weight(self):
        item = self.stage.selected_object()
        name = self.choose.currentText()
        pose = item.get("portablePose") if item is not None else None
        weights = pose.get("meshExpressions") if pose is not None else (item or {}).get("expressionWeights")
        with QSignalBlocker(self.weight):
            self.weight.setValue(100 * (weights or {}).get(name, 0))
            self.shown_weight = self.weight.value()

    def apply_weight(self):
        value = self.weight.value()
        name = self.choose.currentText()
        if not self.isEnabled() or not name or value == self.shown_weight:
            return
        self.stage.flush_transform()
        item = self.stage.selected_object()
        if item is None:
            return
        if pose := item.get("portablePose"):
            if not pose_tool_available(self.stage):
                self.read_weight()
                return
            weights = dict(pose.get("meshExpressions") or {})
            if value:
                weights[name] = value / 100
            else:
                weights.pop(name, None)
            # The visible geometry is already sampled and skinned. Resample
            # that exact actor rather than adding a second, live morph layer.
            record_actor_pose(self.stage, item, pose["modelSHA256"], pose["jointLocalRotation"],
                              weights, f"表情：{name}")
            return
        before = self.stage.object_state()
        weights = item.setdefault("expressionWeights", {})
        if value:
            weights[name] = value / 100
        else:
            weights.pop(name, None)
            if not weights:
                item.pop("expressionWeights", None)
        self.stage.record(f"表情：{name}", before, self.stage.object_state())
