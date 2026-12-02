"""Viewport-only keys using the same camera operations and history as the mouse."""
from copy import deepcopy

from PyQt5.QtCore import Qt


KEY_HINTS = (
    "Shift+方向键：环绕视角",
    "Ctrl+Shift+方向键：平移视角",
    "+ / −：缩放视角",
    "小键盘 1／3／7：正／侧／俯视；Ctrl 反向；Esc 返回摄影机位",
)
ARROWS = {Qt.Key_Left: (-1, 0), Qt.Key_Right: (1, 0),
          Qt.Key_Up: (0, -1), Qt.Key_Down: (0, 1)}


AXIS_VIEWS = {
    (Qt.Key_1, False): ("正视（+Z）", (0, 0)),
    (Qt.Key_3, False): ("右视（+X）", (90, 0)),
    (Qt.Key_7, False): ("俯视（+Y）", (0, 90)),
    (Qt.Key_1, True): ("后视（−Z）", (180, 0)),
    (Qt.Key_3, True): ("左视（−X）", (270, 0)),
    (Qt.Key_7, True): ("仰视（−Y）", (0, -90)),
}


class KeyboardCamera:
    def __init__(self, viewport):
        self.viewport = viewport
        self.stage = viewport.owner
        self.before = None
        self.gesture = None

    def press(self, event):
        key = event.key()
        modifiers = event.modifiers()
        if modifiers in (Qt.KeypadModifier, Qt.KeypadModifier | Qt.ControlModifier):
            axis = AXIS_VIEWS.get((key, bool(modifiers & Qt.ControlModifier)))
            if axis is not None:
                if not event.isAutoRepeat():
                    self.stage.choose_axis_view(*axis)
                return True
        mods = int(modifiers) & ~int(Qt.KeypadModifier)
        if key in ARROWS and mods == Qt.ShiftModifier:
            title = "环绕视角"
            dx, dy = ARROWS[key]
            move, args = self.stage.rotate_by, (dx * 10, -dy * 10)
        elif key in ARROWS and mods == int(Qt.ControlModifier | Qt.ShiftModifier):
            title = "平移视角"
            dx, dy = ARROWS[key]
            move, args = self.stage.pan_by, (dx * 24, dy * 24)
        elif ((key == Qt.Key_Plus and mods in (Qt.NoModifier, Qt.ShiftModifier))
              or (key in (Qt.Key_Equal, Qt.Key_Minus) and mods == Qt.NoModifier)):
            title = "缩放视角"
            move, args = self.stage.zoom_by, (-1 if key == Qt.Key_Minus else 1,)
        else:
            return False

        gesture = (key, title)
        if self.gesture != gesture:
            # A mouse/focus/history boundary may already have ended a held key.
            # Don't start a new history action until its next actual press.
            if event.isAutoRepeat():
                return True
            self.finish()
            self.viewport.finish_wheel()
            self.stage.flush_transform()
            self.gesture, self.before = gesture, deepcopy(self.stage.editing_camera)
            self.stage.history_actions()
        # Like a mouse gesture, a key press directly controls the live view.
        move(*args, direct_camera=True)
        return True

    def release(self, event):
        if self.gesture is None or event.key() != self.gesture[0]:
            return False
        if not event.isAutoRepeat():
            self.finish()
        return True

    def finish(self):
        if self.gesture is not None:
            _, title = self.gesture
            before = self.before
            restore_mesh = self.viewport.needs_original_camera_frame()
            self.gesture = self.before = None
            self.stage.record_camera(title, before)
            if restore_mesh:
                self.stage.render_soon(direct_camera=True)
