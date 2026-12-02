"""Explicit two-point translation on actual rendered mesh surfaces."""
from copy import deepcopy
from dataclasses import dataclass

from PyQt5.QtCore import QPointF, Qt
from PyQt5.QtGui import QColor, QPainter, QPen, QVector3D
from PyQt5.QtWidgets import QAction

from stage_proxy import project_to_stage


@dataclass
class SurfaceMove:
    selection: frozenset
    targets: frozenset
    poses: list
    source_m: list | None = None
    waiting: bool = False


class SurfaceSnap:
    def __init__(self, stage):
        self.stage = stage
        self.move = None
        self.action = QAction("两点对齐到表面", stage, checkable=True)
        self.action.setToolTip("先点所选物体的可见网格，再点另一物体的可见网格；只平移可见且已载入的选件，Esc 取消。")
        self.action.toggled.connect(self.toggle)

    def signature(self, ids):
        return self.stage.render_objects([item for item in self.stage.objects if item["id"] in ids])

    def toggle(self, enabled):
        stage = self.stage
        if not enabled:
            self.move = None
            stage.viewport.scene_press = None
            stage.viewport.unsetCursor()
            stage.viewport.update()
            return
        selected = frozenset(stage.selected_ids())
        actual = {item["id"] for item in stage.visible_objects(stage.local_object_ids)
                  if stage.rows.get(item["id"], {}).get("proxy")}
        targets = selected & actual
        if not targets or not actual.difference(targets):
            self.cancel()
            stage.report("请选择需要移动的已加载物体，并让另一件原网格显示在视口内。")
            return
        stage.viewport.finish_handle()
        stage.viewport.finish_anchor()
        stage.viewport.finish_camera()
        stage.flush_transform()
        stage.surface_anchor.setChecked(False)
        stage.discard_viewport_picks()
        self.move = SurfaceMove(selected, targets, deepcopy(self.signature(targets)))
        stage.viewport.setFocus(Qt.ShortcutFocusReason)
        stage.viewport.setCursor(Qt.CrossCursor)
        excluded = " 隐藏或未载入的选件保持原位。" if selected != targets else ""
        stage.report("两点对齐：先点所选物体的可见原网格，按 Esc 取消。" + excluded)

    def cancel(self):
        self.action.setChecked(False)

    def selection_changed(self):
        if self.move and self.stage.selected_ids() != self.move.selection:
            self.cancel()

    def pick(self, view, pixel):
        stage, move = self.stage, self.move
        if move is None or move.waiting:
            return
        move.waiting = True

        def received(result):
            if self.move is not move:
                return
            move.waiting = False
            if stage.selected_ids() != move.selection or self.signature(move.targets) != move.poses:
                self.cancel()
                stage.report("所选物体已改变，未执行两点对齐。")
                return
            if error := result.get("error"):
                stage.report(error)
                return
            hit, world = result.get("pickedObject"), result.get("pickedWorldM")
            if move.source_m is None:
                if world is None or hit not in move.targets:
                    stage.report("第一点应在所选物体的可见原网格上。")
                    return
                move.source_m = world
                stage.viewport.update()
                stage.report("已标记第一点。再点另一物体的可见原网格；可以转动视角，按 Esc 取消。")
                return
            if world is None or hit in move.targets:
                stage.report("第二点应在另一物体的可见原网格上；孔洞不会命中。")
                return
            delta = [target - source for target, source in zip(world, move.source_m)]
            before = stage.object_state()
            self.cancel()
            for item in stage.objects:
                if item["id"] in move.targets:
                    item["translationM"] = [value + offset for value, offset in zip(item["translationM"], delta)]
            stage.record("两点对齐到表面", before, stage.object_state(),
                         selections=(move.selection, move.selection))
            stage.report("已对齐两个原网格点；只平移所选，可一次撤回。")

        stage.queue_viewport_pick(view, pixel, extend=False, anchor=None, receive=received)

    def paint(self, viewport, camera):
        if self.move is None or self.move.source_m is None or camera["focusM"] is None or camera["fitSpanM"] is None:
            return
        canvas = viewport.frame_rect()
        if canvas.isEmpty():
            return
        project, _ = project_to_stage(canvas, camera)
        point = project(QVector3D(*self.move.source_m))
        if point is None or not canvas.contains(point):
            return
        painter = QPainter(viewport)
        painter.setClipRect(canvas)
        painter.setRenderHint(QPainter.Antialiasing)
        painter.setPen(QPen(QColor("#7cf2c9"), 2))
        painter.drawEllipse(point, 5, 5)
        painter.drawText(point + QPointF(10, -5), "对齐起点")
        painter.end()
