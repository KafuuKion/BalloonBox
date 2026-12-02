"""Editable mouse gestures shared by the live stage and its navigation menu."""
import json

from PyQt5.QtCore import Qt
from PyQt5.QtWidgets import QComboBox, QDialog, QDialogButtonBox, QFormLayout, QLabel


PROFILES = {"blender": "Blender（默认）", "maya": "Maya 风格", "custom": "自定义"}
SIDE_CHOICES = {"mouse4": "Mouse4（默认）", "mouse5": "Mouse5", "off": "关闭备用侧键"}
ACTIONS = {"orbit": "环绕", "pan": "平移", "zoom": "推拉"}
Z_AXES = {"vertical": "上下", "horizontal": "左右"}

BUTTONS = {
    "middle": ("中键", (Qt.MiddleButton,)),
    "mouse4": ("Mouse4", (Qt.BackButton,)),
    "mouse5": ("Mouse5", (Qt.ForwardButton,)),
    "middle4": ("中键 / Mouse4", (Qt.MiddleButton, Qt.BackButton)),
    "middle5": ("中键 / Mouse5", (Qt.MiddleButton, Qt.ForwardButton)),
}
MODIFIERS = {"": Qt.NoModifier, "Shift+": Qt.ShiftModifier, "Ctrl+": Qt.ControlModifier, "Alt+": Qt.AltModifier,
             "Ctrl+Shift+": Qt.ControlModifier | Qt.ShiftModifier, "Alt+Shift+": Qt.AltModifier | Qt.ShiftModifier,
             "Ctrl+Alt+": Qt.ControlModifier | Qt.AltModifier,
             "Ctrl+Alt+Shift+": Qt.ControlModifier | Qt.AltModifier | Qt.ShiftModifier}
GESTURES = {prefix + key: (prefix + label, buttons, mask) for prefix, mask in MODIFIERS.items()
            for key, (label, buttons) in BUTTONS.items()}
# Retain the modified Maya gestures without offering bare or Ctrl+left/right.
GESTURES.update({
    "Alt+left": ("Alt+左键", (Qt.LeftButton,), Qt.AltModifier),
    "Alt+right": ("Alt+右键", (Qt.RightButton,), Qt.AltModifier),
})


def preset(profile, side):
    middle = {"mouse4": "middle4", "mouse5": "middle5", "off": "middle"}[side]
    if profile == "maya":
        return {"orbit": "Alt+left", "pan": "Alt+" + middle, "zoom": "Alt+right", "zoomAxis": "horizontal"}
    return {"orbit": middle, "pan": "Shift+" + middle, "zoom": "Ctrl+" + middle, "zoomAxis": "vertical"}


def collision(binds):
    used = {}
    for action, label in ACTIONS.items():
        if not (gesture := binds[action]):
            continue
        text, buttons, modifiers = GESTURES[gesture]
        for button in buttons:
            identity = button, int(modifiers)
            if identity in used:
                return f"{used[identity]}与{label}使用了同一手势（{text}）。请改其中一项。"
            used[identity] = label
    return ""


def stored_custom(preferences):
    try:
        binds = json.loads(preferences.value("navigation_custom", "", type=str))
        if (isinstance(binds, dict) and all(binds[a] == "" or binds[a] in GESTURES for a in ACTIONS)
                and binds["zoomAxis"] in Z_AXES and not collision(binds)):
            return binds
    except (KeyError, TypeError, ValueError):
        pass
    return None


def action_for(binds, button, modifiers):
    for action in ACTIONS:
        if (gesture := binds[action]):
            _, buttons, mask = GESTURES[gesture]
            if modifiers == mask and button in buttons:
                return "zoom-" + binds["zoomAxis"] if action == "zoom" else action
    return None


def summary(binds):
    rows = []
    for action, label in ACTIONS.items():
        if (gesture := binds[action]):
            axis = "（" + Z_AXES[binds["zoomAxis"]] + "）" if action == "zoom" else ""
            rows.append(f"{GESTURES[gesture][0]} {label}{axis}")
    return " · ".join([*rows, "滚轮缩放"])


class MouseNavigationDialog(QDialog):
    def __init__(self, stage, current, source):
        super().__init__(stage)
        self.setWindowTitle("自定义鼠标视角手势")
        form = QFormLayout(self)
        form.addRow(QLabel(f"从「{source}」开始。选择手势不会改变左键选择、加选或轴柄。"))
        self.fields = {}
        for key, label in ACTIONS.items():
            combo = self.fields[key] = QComboBox()
            combo.addItem("未绑定", "")
            for gesture, (name, _, _) in GESTURES.items():
                combo.addItem(name, gesture)
            combo.setCurrentIndex(combo.findData(current[key]))
            form.addRow(label, combo)
        self.axis = QComboBox()
        for key, label in Z_AXES.items():
            self.axis.addItem(label, key)
        self.axis.setCurrentIndex(self.axis.findData(current["zoomAxis"]))
        form.addRow("推拉方向", self.axis)
        self.warning = QLabel()
        self.warning.setWordWrap(True)
        form.addRow(self.warning)
        self.buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        self.buttons.button(QDialogButtonBox.Ok).setText("应用")
        self.buttons.accepted.connect(self.accept)
        self.buttons.rejected.connect(self.reject)
        form.addRow(self.buttons)
        for combo in self.fields.values():
            combo.currentIndexChanged.connect(self.update_conflict)
        self.update_conflict()

    def bindings(self):
        return {**{key: combo.currentData() for key, combo in self.fields.items()},
                "zoomAxis": self.axis.currentData()}

    def update_conflict(self):
        problem = collision(self.bindings())
        self.warning.setText(problem)
        self.warning.setVisible(bool(problem))
        self.buttons.button(QDialogButtonBox.Ok).setEnabled(not problem)
        self.axis.setEnabled(bool(self.fields["zoom"].currentData()))
