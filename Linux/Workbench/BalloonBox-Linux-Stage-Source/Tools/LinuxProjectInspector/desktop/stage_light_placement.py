"""Directly place a real point lamp in the same projection as the viewport."""
from copy import deepcopy
from dataclasses import dataclass

from PyQt5.QtCore import QPointF, QRectF, Qt
from PyQt5.QtGui import QColor, QPainter, QPen, QVector3D

from stage_camera import screen_translation
from stage_proxy import project_to_stage


@dataclass
class LightDrag:
    light: dict
    camera: dict
    canvas: QRectF
    pointer_origin: QPointF


class LightPlacement:
    def __init__(self, viewport):
        self.viewport = viewport
        self.stage = viewport.owner
        self.lights = self.stage.lights
        self.drag = None

    def active(self):
        lamp = self.lights.selected()
        return (lamp if lamp and self.lights.isVisible() and self.lights.place_point.isChecked()
                and "directionAngles" not in lamp else None)

    def projection(self, camera, canvas, position):
        if canvas.isEmpty() or camera.get("focusM") is None or not camera.get("fitSpanM"):
            return None
        project, _ = project_to_stage(canvas, camera)
        return project(QVector3D(*position))

    def press(self, pointer):
        lamp = self.active()
        canvas = self.viewport.frame_rect()
        if lamp is None or not canvas.contains(pointer):
            return False
        camera = deepcopy(self.stage.editing_camera)
        target = self.projection(camera, canvas, lamp["positionM"])
        if target is None:
            self.stage.report("点光源当前在镜头后方或视角尚未就绪。可环绕场景或在灯光面板中调整位置。")
            return True
        self.stage.discard_viewport_picks()
        self.stage.flush_transform()
        # Grabbing the visible marker keeps its pointer offset. Clicking
        # elsewhere deliberately places the lamp on the same depth plane.
        origin = pointer if (pointer - target).manhattanLength() <= 14 else target
        self.drag = LightDrag(lamp, camera, canvas, origin)
        self.stage.history_actions()
        self.viewport.setCursor(Qt.ClosedHandCursor)
        self.move(pointer)
        return True

    def move(self, pointer):
        drag = self.drag
        delta = pointer - drag.pointer_origin
        xyz = drag.light["positionM"]
        moved = screen_translation(drag.camera, drag.canvas.width(), drag.canvas.height(),
                                   delta.x(), delta.y(), world=xyz)
        position = [value + shift for value, shift in zip(xyz, moved)]
        if self.lights.set_point_draft(drag.light["id"], position):
            self.stage.render_soon(direct_camera=True)
            self.stage.update_composition_monitor()
            self.stage.photo_capture.update_monitor()

    def finish(self, *, cancel=False):
        if self.drag is None:
            return
        lamp = self.drag.light
        draft = self.lights.point_draft
        self.drag = None
        self.lights.clear_point_draft()
        self.viewport.unsetCursor()
        if draft is not None:
            self.viewport.update()
            if not cancel and self.lights.selection == lamp["id"] and draft[1] != lamp["positionM"]:
                self.lights.edit("移动点光源", positionM=draft[1])
            else:
                self.stage.render_soon(direct_camera=True)
                self.stage.update_composition_monitor()
                self.stage.photo_capture.update_monitor()
        self.stage.history_actions()

    def exit(self):
        self.finish(cancel=True)
        self.lights.place_point.setChecked(False)

    def paint(self, camera):
        lamp = self.active()
        if lamp is None:
            return
        canvas = self.viewport.frame_rect()
        draft = self.lights.point_draft
        position = draft[1] if draft is not None else lamp["positionM"]
        point = self.projection(camera, canvas, position)
        if point is None or not canvas.contains(point):
            return
        painter = QPainter(self.viewport)
        painter.setRenderHint(QPainter.Antialiasing)
        painter.setClipRect(canvas)
        color = QColor("#ffc866" if lamp["enabled"] else "#a9b3c2")
        painter.setPen(QPen(QColor("#1c2430"), 4))
        painter.drawEllipse(point, 9, 9)
        painter.setPen(QPen(color, 2))
        painter.setBrush(QColor("#1c2430"))
        painter.drawEllipse(point, 8, 8)
        painter.setBrush(color)
        painter.drawEllipse(point, 3, 3)
        painter.end()
