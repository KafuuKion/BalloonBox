#!/usr/bin/python3
"""Isolated Qt window for the existing BalloonBox Swift HEIC depth editor."""
import argparse
import base64
from hashlib import file_digest, sha256
import json
import os
from pathlib import Path
import sys

from PyQt5.QtCore import (QEvent, QFileSystemWatcher, QIODevice, QPoint, QPointF, QProcess, QRect, QRectF, QSaveFile,
                          QSettings, QSize, Qt, QTemporaryDir, QTimer, pyqtSignal)
from PyQt5.QtGui import QColor, QColorSpace, QImage, QImageWriter, QKeySequence, QPainter, QPen, QPolygonF, QTransform
from PyQt5.QtWidgets import (
    QApplication, QCheckBox, QComboBox, QDialog, QDialogButtonBox, QFileDialog, QHBoxLayout, QInputDialog, QLabel,
    QListWidget, QMainWindow, QMessageBox, QPushButton,
    QSpinBox, QVBoxLayout, QWidget,
)


TWO_SAMPLE_TOOLS = ("gradient", "offset")


class PhotoPane(QWidget):
    gesture = pyqtSignal(str, object)
    viewport_changed = pyqtSignal(float, QPointF)
    sample_hovered = pyqtSignal(object)

    def __init__(self, is_photo):
        super().__init__()
        self.is_photo = is_photo
        self.image = QImage()
        self.highlight = QImage()
        self.composite = None
        self.show_composite = False
        self.show_edits_over_composite = False
        self.depth_size = self.detail_size = QSize()
        self.zoom, self.center, self.pan_from = 1.0, QPointF(.5, .5), None
        self.setToolTip("两图可直接取样和涂改。滚轮缩放；按中键拖动查看相邻区域。")
        self.tool = "pick"
        self.painting = False
        self.hover_cell = None
        self.radius = 8
        self.selection_vertices = ()
        self.selection_closed = False
        self.gradient_start = None
        self.setMouseTracking(True)
        self.setMinimumSize(235, 300)

    def fit_size(self):
        return self.image.size().scaled(self.size(), Qt.KeepAspectRatio)

    def view_size(self, zoom):
        return self.fit_size() * zoom

    def clamped_center(self, center, size):
        width, height = min(.5, self.width() / (2 * size.width())), min(.5, self.height() / (2 * size.height()))
        return QPointF(min(1 - width, max(width, center.x())), min(1 - height, max(height, center.y())))

    def frame(self):
        size = self.view_size(self.zoom)
        if size.isEmpty() or self.zoom == 1:
            return QRect((self.width() - size.width()) // 2, (self.height() - size.height()) // 2,
                         size.width(), size.height())
        center = self.clamped_center(self.center, size)
        return QRect(round(self.width() / 2 - center.x() * size.width()),
                     round(self.height() / 2 - center.y() * size.height()), size.width(), size.height())

    def set_view(self, zoom, center):
        self.zoom, self.center = zoom, center
        self.update()

    def zoom_at(self, factor, point=None):
        fit, box = self.fit_size(), self.frame()
        if self.depth_size.isEmpty() or fit.isEmpty() or self.painting:
            return False
        # The original photo, not the reduced disparity map, sets the detail scale.
        maximum = max(1., self.detail_size.width() / fit.width())
        zoom = min(maximum, max(1., self.zoom * factor))
        if zoom == self.zoom:
            return False
        if point is None or not box.contains(point):
            point = box.intersected(self.rect()).center()
        size = self.view_size(zoom)
        x, y = point.x() + .5, point.y() + .5
        center = QPointF((x - box.x()) / box.width() + (self.width() / 2 - x) / size.width(),
                         (y - box.y()) / box.height() + (self.height() / 2 - y) / size.height())
        self.viewport_changed.emit(zoom, self.clamped_center(center, size))
        return True

    def wheelEvent(self, event):
        steps = event.angleDelta().y() / 120
        if steps and self.zoom_at(1.25 ** steps, event.pos()):
            box = self.frame()
            self.sample_hovered.emit(self.cell_for_point(event.pos(), box) if box.contains(event.pos()) else None)
            event.accept()
        else:
            super().wheelEvent(event)

    def point_for_cell(self, x, y):
        box = self.frame()
        return QPoint(box.x() + round((x + .5) * box.width() / self.depth_size.width() - .5),
                      box.y() + round((y + .5) * box.height() / self.depth_size.height() - .5))

    def cell_for_point(self, point, box):
        w, h = self.depth_size.width(), self.depth_size.height()
        x = (2 * (point.x() - box.x()) + 1) * w // (2 * box.width())
        y = (2 * (point.y() - box.y()) + 1) * h // (2 * box.height())
        return min(w - 1, max(0, x)), min(h - 1, max(0, y))

    def paintEvent(self, event):
        p = QPainter(self)
        p.fillRect(self.rect(), QColor("#171a20"))
        if self.image.isNull():
            return
        p.setRenderHint(QPainter.SmoothPixmapTransform, self.is_photo or self.zoom == 1)
        box = self.frame()
        p.drawImage(box, self.image)
        if self.show_composite and self.composite is not None:
            x, y, layer = self.composite
            sx, sy = box.width() / self.depth_size.width(), box.height() / self.depth_size.height()
            target = QRectF(box.x() + x*sx, box.y() + y*sy, layer.width()*sx, layer.height()*sy)
            p.setRenderHint(QPainter.SmoothPixmapTransform, False)
            p.drawImage(target, layer)
        if (not self.show_composite or self.show_edits_over_composite) and not self.highlight.isNull():
            p.setRenderHint(QPainter.SmoothPixmapTransform, False)
            p.setOpacity(.72)
            p.drawImage(box, self.highlight)
            p.setOpacity(1)
        if self.selection_vertices and not self.depth_size.isEmpty():
            sx, sy = box.width() / self.depth_size.width(), box.height() / self.depth_size.height()
            outline = QPolygonF([QPointF(box.x() + (x + .5) * sx, box.y() + (y + .5) * sy)
                                 for x, y in self.selection_vertices])
            p.setRenderHint(QPainter.Antialiasing, True)
            p.setPen(QPen(QColor("#171a20"), 3))
            (p.drawPolygon if self.selection_closed else p.drawPolyline)(outline)
            p.setPen(QPen(QColor("#fff299"), 1, Qt.DashLine))
            (p.drawPolygon if self.selection_closed else p.drawPolyline)(outline)
            if not self.selection_closed:
                p.setPen(QPen(QColor("#fff299"), 4))
                p.drawPoints(outline)
        if self.gradient_start is not None:
            marker = self.point_for_cell(*self.gradient_start)
            p.setRenderHint(QPainter.Antialiasing, True)
            for color, width in (("#171a20", 4), ("#a8f4ee", 2)):
                p.setPen(QPen(QColor(color), width))
                p.drawEllipse(marker, 6, 6)
        brush = self.brush_outline()
        if brush is not None:
            p.setRenderHint(QPainter.Antialiasing, True)
            p.setPen(QPen(QColor("#ffe289"), 1.7))
            (p.drawRect if self.radius == 0 else p.drawEllipse)(brush)

    def brush_outline(self):
        if self.tool not in ("brush", "island", "restore") or self.hover_cell is None or self.depth_size.isEmpty():
            return None
        box = self.frame()
        x, y = self.hover_cell
        sx, sy = box.width() / self.depth_size.width(), box.height() / self.depth_size.height()
        cx, cy = box.x() + (x + .5) * sx, box.y() + (y + .5) * sy
        # A thin stroke marks a real disparity sample, not a zero-size cursor.
        rx, ry = ((sx / 2, sy / 2) if self.radius == 0 else (self.radius * sx, self.radius * sy))
        return QRectF(cx - rx, cy - ry, 2 * rx, 2 * ry)

    def set_hover(self, cell):
        if cell == self.hover_cell:
            return
        before = self.brush_outline()
        self.hover_cell = cell
        for outline in (before, self.brush_outline()):
            if outline is not None:
                self.update(outline.adjusted(-2, -2, 2, 2).toAlignedRect())

    def leaveEvent(self, event):
        self.sample_hovered.emit(None)

    def mousePressEvent(self, event):
        point, box = event.pos(), self.frame()
        if self.depth_size.isEmpty() or not box.contains(point) or self.painting:
            return
        if event.button() == Qt.MiddleButton and self.zoom > 1:
            self.pan_from = point
            self.sample_hovered.emit(None)
            self.setCursor(Qt.ClosedHandCursor)
            event.accept()
            return
        if self.pan_from is not None:
            return
        cell = self.cell_for_point(point, box)
        self.sample_hovered.emit(cell)
        if event.button() == Qt.LeftButton and self.tool == "placement":
            if self.is_photo:
                self.gesture.emit("placement", cell)
        elif self.tool == "polygon":
            if event.button() == Qt.LeftButton:
                self.gesture.emit("selection-vertex", cell)
        elif self.tool in TWO_SAMPLE_TOOLS:
            if event.button() == Qt.LeftButton:
                self.gesture.emit(self.tool, cell)
        elif event.button() == Qt.RightButton or event.button() == Qt.LeftButton and self.tool == "pick":
            self.gesture.emit("pick", cell)
        elif event.button() == Qt.LeftButton and self.tool == "island":
            self.gesture.emit("island", cell)
        elif event.button() == Qt.LeftButton and self.tool in ("brush", "restore"):
            self.painting = True
            self.gesture.emit("begin", cell)

    def mouseDoubleClickEvent(self, event):
        box = self.frame()
        if (self.tool == "polygon" and event.button() == Qt.LeftButton and not self.depth_size.isEmpty()
                and box.contains(event.pos())):
            self.gesture.emit("selection-close", self.cell_for_point(event.pos(), box))
        else:
            super().mouseDoubleClickEvent(event)

    def mouseMoveEvent(self, event):
        if self.pan_from is not None:
            self.pan_to(event.pos())
            return
        box, point = self.frame(), event.pos()
        if self.depth_size.isEmpty():
            return
        if self.painting:
            cell = self.stroke_cell(point)
            self.sample_hovered.emit(cell)
            self.gesture.emit("move", cell)
        else:
            self.sample_hovered.emit(self.cell_for_point(point, box) if box.contains(point) else None)

    def stroke_cell(self, point):
        box = self.frame()
        if box.contains(point) and self.rect().contains(point):
            return self.cell_for_point(point, box)

    def pan_to(self, point):
        delta = point - self.pan_from
        self.pan_from = point
        size = self.view_size(self.zoom)
        center = self.clamped_center(self.center, size) - QPointF(delta.x() / size.width(), delta.y() / size.height())
        self.viewport_changed.emit(self.zoom, self.clamped_center(center, size))

    def mouseReleaseEvent(self, event):
        if event.button() == Qt.MiddleButton and self.pan_from is not None:
            self.pan_to(event.pos())
            self.pan_from = None
            self.setCursor(Qt.CrossCursor)
            box = self.frame()
            self.sample_hovered.emit(self.cell_for_point(event.pos(), box) if box.contains(event.pos()) else None)
            return
        if event.button() != Qt.LeftButton or not self.painting:
            return
        self.painting = False
        if not self.depth_size.isEmpty():
            self.gesture.emit("end", self.stroke_cell(event.pos()))
        self.update()


class DepthHistoryDialog(QDialog):
    def __init__(self, owner):
        super().__init__(owner)
        self.owner, self.entries, self.index, self.ready, self.start = owner, None, None, False, 0
        self.setWindowTitle("深度编辑历史")
        self.setWindowModality(Qt.NonModal)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.resize(340, 400)
        layout = QVBoxLayout(self)
        note = QLabel("选择一步并跳转。撤回到较早步骤后，继续涂改会建立新分支并清除原重做。")
        note.setWordWrap(True)
        layout.addWidget(note)
        self.status = QLabel()
        layout.addWidget(self.status)
        self.list = QListWidget()
        self.list.setAccessibleName("深度编辑历史步骤")
        self.list.itemActivated.connect(lambda _: self.go())
        layout.addWidget(self.list, 1)
        buttons = QDialogButtonBox(QDialogButtonBox.Close)
        self.jump = buttons.addButton("跳到此步", QDialogButtonBox.ActionRole)
        self.jump.clicked.connect(self.go)
        self.list.currentRowChanged.connect(self.refresh_action)
        buttons.rejected.connect(self.close)
        layout.addWidget(buttons)

    def sync(self, entries, start, current, ready):
        self.ready, self.start = ready, start
        index = current - start
        earliest = f"最早可退 · 已应用前 {start} 笔" if start else "原照片深度"
        visible = [earliest, *(f"{i} · {title}" for i, title in enumerate(entries, start + 1))]
        if visible != self.entries or index != self.index:
            self.entries, self.index = visible, index
            for i, title in enumerate(visible):
                if i == self.list.count():
                    self.list.addItem("")
                self.list.item(i).setText(("● " if i == index else "    ") + title)
            while self.list.count() > len(visible):
                self.list.takeItem(self.list.count() - 1)
            self.list.setCurrentRow(index)
            self.status.setText(f"当前：第 {current} 步 · 可返回第 {start} 步")
        self.refresh_action()

    def refresh_action(self):
        self.jump.setEnabled(self.ready and self.list.currentRow() >= 0 and self.list.currentRow() != self.index)

    def go(self):
        if self.jump.isEnabled():
            self.owner.jump_history(self.start + self.list.currentRow())


class DepthWindow(QMainWindow):
    def __init__(self, worker, capture=False, rotate_right=False, apply_to_stage=None):
        super().__init__()
        self.worker = str(worker)
        self.preferences = QSettings("BalloonBox", "Linux Photo Depth Editor")
        self.capture = capture
        self.apply_to_stage = apply_to_stage
        self.apply_watch = self.pending_apply = None
        self.default_orientation = 6 if rotate_right else 1
        self.last = {}
        self.setWindowTitle("BalloonBox · 照片深度编辑[*]")
        self.resize(860, 670)
        main = QWidget()
        self.setCentralWidget(main)
        layout = QVBoxLayout(main)
        toolbar = QHBoxLayout()
        self.open_button = QPushButton("打开 HEIC…")
        self.reopen_button = QPushButton("打开编辑记录…")
        self.save_button = QPushButton("保存编辑记录…")
        self.pick_button = QPushButton("取样")
        self.brush_button = QPushButton("连续圆刷")
        self.restore_button = QPushButton("恢复原深度")
        self.restore_button.setToolTip("刷过的位置各自恢复到原照片的深度，可整笔撤回，不需要取样。")
        self.selection_button = QPushButton("多边形选区")
        self.selection_button.setToolTip("依次点边界，双击结束；两侧同步。按 Esc 取消绘制或清除已完成选区。")
        self.gradient_button = QPushButton("两点深度渐变")
        self.gradient_button.setToolTip("完成多边形选区后，从照片或视差图选择两个已有深度；"
                                        "只填选区，端点可取在选区外。Esc 取消。")
        self.offset_button = QPushButton("对齐选区深度（保留起伏）")
        self.offset_button.setToolTip("先点选区内要对齐的位置，再点参考深度。只整体调近或调远，不填平已有起伏。"
                                      "超过视差编码范围的样点会截断。")
        self.island_button = QPushButton("修小岛")
        self.island_button.setToolTip("吸取深度后，点击半径内封闭的相连深度小岛，不修贯穿边缘。")
        self.strength = QSpinBox()
        self.strength.setPrefix("强度 ")
        self.strength.setSuffix("%")
        self.strength.setRange(1,100)
        self.strength.setValue(100)
        self.radius = QSpinBox()
        self.radius.setPrefix("半径 ")
        self.radius.setSuffix(" px")
        self.radius.setRange(0, 100)
        self.radius.setSpecialValueText("单格")
        self.radius.setValue(8)
        self.radius.setToolTip("以原深度图样点为单位。单格只修指向的原样点；拖动成一格宽的路径。")
        self.undo_button = QPushButton("撤回")
        self.redo_button = QPushButton("重做")
        self.readout = QLabel("打开带辅助深度的 HEIC。")
        self.readout.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.readout.setFixedHeight(max(27, self.readout.sizeHint().height()))
        for w in (self.open_button, self.reopen_button, self.save_button, self.pick_button, self.brush_button, self.restore_button,
                  self.island_button, self.selection_button, self.radius, self.strength, self.undo_button, self.redo_button):
            toolbar.addWidget(w)
        self.apply_button = QPushButton("保存并应用到当前场景…")
        self.apply_button.setToolTip("另存一份深度修正，并在原场景验证后关联。普通保存不会应用。")
        self.apply_button.setVisible(bool(self.apply_to_stage))
        self.apply_button.clicked.connect(lambda: self.save(apply=True))
        toolbar.addStretch()
        layout.addLayout(toolbar)
        if self.apply_to_stage:
            layout.addWidget(self.apply_button, alignment=Qt.AlignLeft)
        modelbar = QHBoxLayout()
        self.model_button = QPushButton("导入透明投影…")
        self.place_button = QPushButton("点按摆放投影")
        self.distance = QSpinBox()
        self.distance.setRange(0, 255)
        self.distance.setValue(160)
        self.distance.setPrefix("相对前后 ")
        self.distance.setKeyboardTracking(False)
        self.distance.setToolTip("相对这张照片，数值越大越靠近，不是物理距离")
        self.show_preview = QCheckBox("遮挡预览")
        self.show_depth_edits = QCheckBox("标记已改深度")
        self.show_depth_edits.setToolTip("在遮挡预览上用青色标出当前与源深度不同的位置；不写进照片或遮挡结果。")
        self.preview_quality = QComboBox()
        self.preview_quality.addItems(["快速 · 直接遮挡", "质量 · 修正照片边缘与可信深度斜面"])
        self.preview_quality.setToolTip("两档使用相同尺寸、构图和深度；质量档仅修正可信的颜色边缘和连续深度斜面，不覆盖人工深度")
        self.preview_quality.currentIndexChanged.connect(self.change_quality)
        self.model_status = QLabel("")
        self.save_placement = QCheckBox("保存投影摆放")
        self.save_placement.toggled.connect(self.update_modified)
        for w in (self.model_button, self.place_button, self.distance, self.show_preview, self.show_depth_edits, self.preview_quality, self.save_placement, self.model_status):
            modelbar.addWidget(w)
        modelbar.addStretch()
        layout.addLayout(modelbar)
        self.model_button.clicked.connect(self.choose_projection)
        self.place_button.clicked.connect(self.place_projection)
        self.distance.valueChanged.connect(self.reposition)
        self.show_preview.toggled.connect(self.show_or_hide_model)
        self.show_depth_edits.toggled.connect(self.toggle_depth_marks)
        self.model_width = self.model_height = 0
        self.saved_projection = self.selected_projection = None
        pair = QHBoxLayout()
        self.photo, self.depth = PhotoPane(True), PhotoPane(False)
        self.panes = (self.photo, self.depth)
        self.photo_title = QLabel("照片 · 青色为已改区域")
        for title, widget in ((self.photo_title, self.photo), (QLabel("相对视差 · 亮处较近 · 可直接涂改"), self.depth)):
            col = QVBoxLayout()
            col.addWidget(title)
            col.addWidget(widget, 1)
            pair.addLayout(col, 1)
        layout.addLayout(pair, 1)
        viewbar = QHBoxLayout()
        self.fit_button = QPushButton("适合窗口")
        self.fit_button.clicked.connect(self.fit_views)
        self.zoom_label = QLabel("100%")
        self.zoom_label.setToolTip("相对于适合窗口的倍率。")
        viewbar.addWidget(self.fit_button)
        viewbar.addWidget(self.gradient_button)
        self.gradient_button.clicked.connect(self.select_gradient)
        viewbar.addWidget(self.offset_button)
        self.offset_button.clicked.connect(self.select_offset)
        viewbar.addWidget(self.zoom_label)
        viewbar.addWidget(QLabel("滚轮缩放 · 中键拖动 · 两图同步"), 1)
        layout.addLayout(viewbar)
        layout.addWidget(self.readout)
        for pane in self.panes:
            pane.viewport_changed.connect(self.set_viewport)
            pane.sample_hovered.connect(self.set_hover)
            pane.gesture.connect(self.gesture)
        self.open_button.clicked.connect(self.choose)
        self.reopen_button.clicked.connect(self.reopen)
        self.save_button.clicked.connect(self.save)
        self.pick_button.clicked.connect(self.select_pick)
        self.brush_button.clicked.connect(self.select_brush)
        self.restore_button.clicked.connect(lambda: self.select_tool("restore"))
        self.selection_button.clicked.connect(self.begin_selection)
        self.island_button.clicked.connect(self.select_island)
        self.undo_button.clicked.connect(self.undo)
        self.redo_button.clicked.connect(self.redo)
        file_menu = self.menuBar().addMenu("文件")
        self.export_disparity_action = file_menu.addAction("导出当前相对视差 PNG…", self.export_disparity)
        self.export_disparity_action.setToolTip("以原辅助深度的像素尺寸导出当前原始或修正后的相对视差；不含照片或米制距离。")
        edit_menu = self.menuBar().addMenu("编辑")
        self.undo_action = edit_menu.addAction("撤回", self.undo)
        self.undo_action.setShortcuts(QKeySequence.Undo)
        self.redo_action = edit_menu.addAction("重做", self.redo)
        self.redo_action.setShortcuts(QKeySequence.Redo)
        self.history_action = edit_menu.addAction("深度编辑历史…", self.show_history)
        edit_menu.addAction("深度历史保留步数…", self.choose_history_limit)
        edit_menu.addSeparator()
        self.clear_selection_action = edit_menu.addAction("取消绘制或清除选区", self.clear_selection, QKeySequence("Esc"))
        view_menu = self.menuBar().addMenu("视图")
        view_menu.addAction("放大", lambda: self.photo.zoom_at(1.25), QKeySequence.ZoomIn)
        view_menu.addAction("缩小", lambda: self.photo.zoom_at(1 / 1.25), QKeySequence.ZoomOut)
        view_menu.addAction("适合窗口", self.fit_views, QKeySequence("Ctrl+0"))
        self.radius.valueChanged.connect(self.radius_changed)
        self.editor = self.convert = self.temp = self.record_check = None
        self.source_photo = None
        self.depth_size = QSize()
        self.sample, self.waiting, self.undo_depth, self.redo_depth = None, False, 0, 0
        self.history_titles, self.history_dialog, self.history_start = [], None, 0
        self.stroke_live = self.stroke_released = False
        self.stroke_break = False
        self.stroke_queue = []
        self.selection = self.selection_draft = None
        self.selection_return_tool = self.gradient_return_tool = "pick"
        self.gradient_start = None
        self.raw_buffer = bytearray()
        self.reset_save_state()
        self.select_pick()
        self.fit_views()
        self.update_buttons()

    def event(self, event):
        if event.type() == QEvent.WindowDeactivate:
            self.finish_pointer_edit()
        return super().event(event)

    def finish_pointer_edit(self):
        for pane in self.panes:
            pane.painting = False
        if self.stroke_live and not self.stroke_released:
            # The mouse release may be delivered elsewhere. Commit only
            # the samples already received, including any waiting to send.
            self.stroke_released = True
            self.flush_stroke()

    def reset_save_state(self):
        self.saved_step = 0
        self.active_projection = self.saved_placement = None
        self.active_request = self.pending_leave = self.after_save = None
        self.update_modified()

    def placement_for_record(self):
        return self.active_projection if self.save_placement.isChecked() else None

    def update_modified(self):
        self.setWindowModified(self.undo_depth != self.saved_step
                               or self.placement_for_record() != self.saved_placement)

    def remember_saved(self):
        self.saved_step = self.undo_depth
        self.saved_placement = self.placement_for_record()
        self.update_modified()

    def can_write_record(self):
        return (not self.depth_size.isEmpty() and not self.waiting and not self.stroke_live
                and self.editor is not None and self.editor.state() == QProcess.Running)

    def finish_leaving(self):
        if not self.waiting and not self.stroke_live and self.pending_leave is not None:
            proceed, self.pending_leave = self.pending_leave, None
            QTimer.singleShot(0, proceed)

    def confirm_leaving(self, proceed):
        if self.stroke_live or (self.waiting and self.active_request is not None):
            self.pending_leave = proceed
            self.finish_pointer_edit()
            return False
        if not self.isWindowModified():
            return True
        question = QMessageBox(QMessageBox.Warning, "保留未保存的深度编辑？",
                               "深度修正或要保存的投影摆放已更改。可先保存编辑记录，原照片不会改变。",
                               QMessageBox.Save | QMessageBox.Discard | QMessageBox.Cancel, self)
        question.setDefaultButton(QMessageBox.Cancel)
        question.button(QMessageBox.Save).setEnabled(self.can_write_record())
        result = question.exec()
        if result == QMessageBox.Save:
            self.save(on_saved=proceed)
        return result == QMessageBox.Discard

    def replace_document(self, *arguments):
        if self.confirm_leaving(lambda: self.replace_document(*arguments)):
            self.open_photo(*arguments)

    def set_hover(self, cell):
        for pane in self.panes:
            pane.set_hover(cell)

    def set_viewport(self, zoom, center):
        if any(pane.painting for pane in self.panes):
            return
        for pane in self.panes:
            if zoom == 1 and pane.pan_from is not None:
                pane.pan_from = None
                pane.setCursor(Qt.CrossCursor)
            pane.set_view(zoom, center)
        self.fit_button.setEnabled(zoom != 1)
        self.zoom_label.setText(f"{zoom:.0%}")

    def fit_views(self):
        self.set_viewport(1., QPointF(.5, .5))

    def update_buttons(self):
        ready = not self.depth_size.isEmpty() and not self.photo.image.isNull()
        for pane in self.panes:
            pane.depth_size = self.depth_size if ready else QSize()
            pane.detail_size = self.photo.image.size()
        enabled = ready and self.editor is not None and self.editor.state() == QProcess.Running and not self.waiting and not self.stroke_live
        self.selection_button.setEnabled(enabled)
        self.clear_selection_action.setEnabled(enabled and (self.selection is not None or self.selection_draft is not None))
        # A click during the draft must stay a vertex, never a brush or source pick.
        enabled = enabled and self.selection_draft is None
        self.pick_button.setEnabled(enabled)
        self.gradient_button.setEnabled(enabled and self.selection is not None)
        self.offset_button.setEnabled(enabled and self.selection is not None)
        self.save_button.setEnabled(enabled)
        self.export_disparity_action.setEnabled(ready and not self.waiting and not self.stroke_live)
        self.apply_button.setEnabled(enabled and self.apply_watch is None)
        self.brush_button.setEnabled(enabled and self.sample is not None)
        self.restore_button.setEnabled(enabled)
        self.island_button.setEnabled(enabled and self.sample is not None)
        self.strength.setEnabled(enabled and self.sample is not None and self.photo.tool == "island")
        self.radius.setEnabled(enabled and (self.sample is not None or self.photo.tool == "restore"))
        self.undo_button.setEnabled(enabled and self.undo_depth > self.history_start)
        self.undo_action.setEnabled(self.undo_button.isEnabled())
        self.redo_button.setEnabled(enabled and self.redo_depth > 0)
        self.redo_action.setEnabled(self.redo_button.isEnabled())
        self.history_action.setEnabled(ready)
        if self.history_dialog is not None:
            self.history_dialog.sync(self.history_titles, self.history_start, self.undo_depth, enabled)
        self.model_button.setEnabled(enabled)
        has_model = self.model_width > 0
        self.place_button.setEnabled(enabled and has_model)
        self.distance.setEnabled(enabled and has_model)
        self.show_preview.setEnabled(ready and has_model)
        self.show_depth_edits.setEnabled(ready and has_model and self.show_preview.isChecked())
        self.preview_quality.setEnabled(enabled and has_model)
        self.save_placement.setEnabled(enabled and (has_model or self.saved_projection is not None))
        self.model_button.setText("定位已保存投影…" if self.saved_projection else "导入透明投影…")

    def radius_changed(self, value):
        for pane in self.panes:
            pane.radius = value
            pane.update()

    def select_tool(self, tool):
        self.radius.setMinimum(1 if tool == "island" else 0)
        if tool not in TWO_SAMPLE_TOOLS:
            self.set_gradient_start(None)
        for pane in self.panes:
            pane.tool = tool
            pane.setCursor(Qt.CrossCursor)
            pane.update()
        self.pick_button.setDefault(tool == "pick")
        self.brush_button.setDefault(tool == "brush")
        self.island_button.setDefault(tool == "island")
        self.restore_button.setDefault(tool == "restore")
        self.update_buttons()

    def select_pick(self):
        self.select_tool("pick")

    def select_brush(self):
        self.select_tool("brush")

    def select_island(self):
        self.select_tool("island")

    def select_gradient(self):
        self.select_two_sample_tool("gradient", "在任一图选择第一个已有视差的样点；两点连线决定渐变方向。")

    def select_offset(self):
        self.select_two_sample_tool("offset", "先点选区内要对齐的点，再点参考深度。选区内其它点保持相对起伏。")

    def select_two_sample_tool(self, tool, hint):
        if self.photo.tool == tool:
            self.cancel_two_sample_tool()
            return
        if self.photo.tool not in TWO_SAMPLE_TOOLS:
            self.gradient_return_tool = self.photo.tool
        self.set_gradient_start(None)
        self.select_tool(tool)
        self.readout.setText(hint)

    def set_gradient_start(self, point):
        if self.gradient_start != point:
            self.gradient_start = point
            for pane in self.panes:
                pane.gradient_start = point
                pane.update()

    def cancel_two_sample_tool(self):
        self.select_tool(self.gradient_return_tool)
        self.readout.setText("已取消，保留原选区与当前深度。")

    def show_selection(self):
        points = self.selection if self.selection_draft is None else self.selection_draft
        for pane in self.panes:
            pane.selection_vertices = tuple(points or ())
            pane.selection_closed = self.selection_draft is None
            pane.update()

    def begin_selection(self):
        if self.selection_draft is not None:
            self.clear_selection()
            return
        self.selection_draft = []
        self.selection_return_tool = self.gradient_return_tool if self.photo.tool in TWO_SAMPLE_TOOLS else self.photo.tool
        self.select_tool("polygon")
        self.selection_button.setText("取消绘制选区")
        self.show_selection()
        self.readout.setText("在任一图点下边界，双击最后一点结束；按 Esc 取消绘制。")

    def clear_selection(self):
        if self.photo.tool in TWO_SAMPLE_TOOLS:
            self.cancel_two_sample_tool()
            return
        if self.selection_draft is not None:
            self.selection_draft = None
            self.selection_button.setText("多边形选区")
            self.select_tool(self.selection_return_tool)
            self.readout.setText("已取消绘制。")
        else:
            self.selection = None
            self.readout.setText("已清除选区，深度值不变。")
        self.show_selection()
        self.update_buttons()

    def selection_payload(self):
        if self.selection is None:
            return {}
        return {"clipPolygon": [{"x": x, "y": y} for x, y in self.selection]}
        self.readout.setText("单击深度小岛；右键可重新取样。半径限定查找范围。")

    def choose_projection(self):
        if self.saved_projection:
            caption = f"定位原始投影：{self.saved_projection['sourceNameHint']}"
        else:
            caption = "为当前照片添加投影"
        name, _ = QFileDialog.getOpenFileName(self, caption, "", "透明投影 PNG (*.png)")
        if name:
            self.open_projection(name, self.saved_projection)

    def maybe_relink_projection(self):
        if self.selected_projection and self.saved_projection and not self.photo.image.isNull():
            self.selected_projection, name = None, self.selected_projection
            self.open_projection(name, self.saved_projection)

    @staticmethod
    def write_rgba(image, file):
        image = image.convertToFormat(QImage.Format_RGBA8888)
        Path(file).write_bytes(image.constBits().asstring(image.sizeInBytes()))

    def open_projection(self, file, saved=None):
        file = Path(file)
        try:
            original = file.read_bytes()
        except OSError:
            self.readout.setText("无法打开所选投影；可稍后重新定位。")
            return
        identity = sha256(original).hexdigest()
        if saved and identity != saved["pngSHA256"]:
            self.readout.setText("所选 PNG 不是原始投影；笔迹仍可使用。")
            return
        layer = QImage.fromData(original, "PNG")
        if layer.isNull() or not layer.hasAlphaChannel():
            self.readout.setText("请选择带透明区域的 PNG 投影。")
            return
        dimensions = self.depth_size
        fraction = 160 / 576  # Initial framing, not a world scale.
        size = round(min(dimensions.width(), dimensions.height()) * fraction)
        layer = layer.scaled(size, size, Qt.KeepAspectRatio, Qt.SmoothTransformation)
        photo = self.photo.image.scaled(dimensions, Qt.IgnoreAspectRatio, Qt.SmoothTransformation)
        color = layer.colorSpace()
        if color.isValid():
            layer = layer.convertedToColorSpace(QColorSpace(QColorSpace.SRgb))
        plate_file, layer_file = self.temp.filePath("preview-plate.rgba"), self.temp.filePath("model-layer.rgba")
        self.write_rgba(photo, plate_file)
        self.write_rgba(layer, layer_file)
        self.model_width, self.model_height = layer.width(), layer.height()
        if saved:
            self.model_x, self.model_y = saved["x"], saved["y"]
            self.distance.blockSignals(True)
            self.distance.setValue(saved["relativeDisparityCode"])
            self.distance.blockSignals(False)
        else:
            self.model_x = (dimensions.width()-self.model_width)//2
            self.model_y = (dimensions.height()-self.model_height)//2
        self.show_preview.setChecked(True)
        self.save_placement.setChecked(True)
        self.saved_projection = None
        self.send(dict(op="projection", photoPath=plate_file, modelPath=layer_file, modelWidth=layer.width(),
                       modelHeight=layer.height(), x=self.model_x, y=self.model_y, placement=self.distance.value(),
                       pngSHA256=identity,pngNameHint=file.name))

    def show_or_hide_model(self, checked):
        self.photo.show_composite = checked
        self.toggle_depth_marks(self.show_depth_edits.isChecked())
        self.update_buttons()

    def toggle_depth_marks(self, checked):
        # This is screen-only: no Swift message, worker re-render, or file write.
        self.photo.show_edits_over_composite = checked
        if self.photo.show_composite:
            self.photo_title.setText("摄影遮挡预览 · 青色为已改深度" if checked else "摄影遮挡预览")
        else:
            self.photo_title.setText("照片 · 青色为已改深度")
        self.photo.update()

    def place_projection(self):
        self.select_tool("placement")
        self.readout.setText("在照片中点按投影中心，不改变深度图。")

    def reposition(self, _=None):
        if self.model_width:
            self.send(dict(op="projection-position", x=self.model_x, y=self.model_y, placement=self.distance.value()))

    def change_quality(self, index):
        self.send(dict(op="preview-quality", guided=index==1))

    def apply_composite(self, view):
        patch = view.get("patch")
        self.model_status.setText(f"可见 {view.get('visible',0)} · 被遮住 {view.get('occluded',0)}")
        self.photo.composite = None
        if patch:
            pixels = base64.b64decode(patch["rgba"])
            layer = QImage(pixels, patch["width"], patch["height"], 4*patch["width"], QImage.Format_RGBA8888).copy()
            self.photo.composite = (patch["x"], patch["y"], layer)
        self.photo.update()

    def choose(self):
        name, _ = QFileDialog.getOpenFileName(self, "导入照片深度", "", "HEIC 图像 (*.heic *.HEIC *.heif *.HEIF)")
        if name:
            self.replace_document(name)

    def export_disparity(self):
        if not self.export_disparity_action.isEnabled():
            return
        # Freeze the current history position, not the cyan overlay, resized
        # display or any projection. The pane stores the actual byte codes.
        image = self.depth.image.convertToFormat(QImage.Format_Grayscale8)
        default = self.source_photo.with_name(self.source_photo.stem + "-relative-disparity.png")
        dialog = QFileDialog(self, "导出当前相对视差 PNG", str(default.parent), "PNG 图像 (*.png)")
        dialog.setAcceptMode(QFileDialog.AcceptSave)
        dialog.setDefaultSuffix("png")
        dialog.selectFile(default.name)
        if not dialog.exec():
            return
        path = Path(dialog.selectedFiles()[0])
        if path.suffix.lower() != ".png":
            self.readout.setText("请为相对视差图使用 .png 文件名。")
            return
        output = QSaveFile(str(path))
        if not output.open(QIODevice.WriteOnly):
            self.readout.setText(f"无法导出相对视差图：{output.errorString()}")
            return
        writer = QImageWriter(output, b"PNG")
        writer.setText("Description", "BalloonBox relative disparity, 8-bit samples in editor orientation. "
                       "Higher codes are nearer; values are not metric distances.")
        if not writer.write(image):
            output.cancelWriting()
            self.readout.setText(f"无法导出相对视差图：{writer.errorString()}")
            return
        if not output.commit():
            self.readout.setText(f"无法导出相对视差图：{output.errorString()}")
            return
        self.readout.setText(f"已导出 {image.width()} × {image.height()} 相对视差图：{path.name}")

    def save(self, *, apply=False, on_saved=None):
        enabled = ((self.apply_button if apply else self.save_button).isEnabled()
                   if on_saved is None else self.can_write_record())
        if not enabled:
            return
        title = "另存深度修正并应用" if apply else "保存照片深度编辑"
        options = QFileDialog.DontConfirmOverwrite if apply else QFileDialog.Options()
        path, _ = QFileDialog.getSaveFileName(self, title, "", "深度编辑记录 (*.depth-edit.json)", options=options)
        if not path:
            return
        if not path.endswith(".depth-edit.json"):
            path += ".depth-edit.json"
        if apply:
            target = Path(path).absolute()
            if target.exists():
                self.readout.setText("请选择新的文件名，保留既有修正以便场景撤回。")
                return
            work = QTemporaryDir(str(target.parent / ".bb-depth-new-XXXXXX"))
            if not work.isValid():
                self.readout.setText("无法在所选位置保存深度修正。")
                return
            path = work.filePath("saved.depth-edit.json")
            self.pending_apply = work, path, target
        if self.send(dict(op="save", destination=path, includeProjection=self.save_placement.isChecked())):
            self.after_save = on_saved

    def apply_saved_record(self):
        work, path, target = self.pending_apply
        self.pending_apply = None
        try:
            os.link(path, target)  # Never overwrite a file that an Undo entry may still reference.
        except OSError as error:
            self.readout.setText(f"未保存也未应用修正：{error.strerror or error}")
            return False
        finally:
            work.remove()
        folder = Path(self.apply_to_stage)
        fallback = "记录已保存；原场景已关闭或背景已切换，未应用。可手动导入。"
        watcher = self.apply_watch = QFileSystemWatcher([str(folder)], self)
        receipt = folder / "response.json"

        def finish(message):
            if self.apply_watch is watcher:
                self.apply_watch = None
                watcher.deleteLater()
                self.readout.setText(message)
                self.update_buttons()

        def response(_):
            if not folder.is_dir():
                finish(fallback)
            elif receipt.is_file():
                try:
                    message = json.loads(receipt.read_text())["message"]
                    receipt.unlink()
                except (OSError, KeyError, TypeError, ValueError):
                    message = fallback
                finish(message)

        if not watcher.directories():
            finish(fallback)
            return True  # The record is already saved, even if the scene is gone.
        watcher.directoryChanged.connect(response)
        request = QSaveFile(str(folder / "request.json"))
        data = (json.dumps({"record": str(target)}) + "\n").encode()
        self.readout.setText("记录已保存，等待原场景验证…")
        if not (request.open(QIODevice.WriteOnly) and request.write(data) == len(data) and request.commit()):
            finish(fallback)
        return True

    @staticmethod
    def matches_record_photo(source, identity):
        try:
            with Path(source).open("rb") as original:
                return file_digest(original, "sha256").hexdigest() == identity
        except OSError:
            return False

    def reopen(self):
        if self.record_check is not None:
            return
        record, _ = QFileDialog.getOpenFileName(self, "打开照片深度编辑", "", "深度编辑记录 (*.depth-edit.json)")
        if not record:
            return
        try:
            record_info = json.loads(Path(record).read_text(encoding="utf8"))
            identity = record_info["sourceIdentity"]["heicSHA256"]
            hint = record_info.get("sourceNameHint", "")
        except (OSError, ValueError, KeyError, TypeError):
            self.readout.setText("无法打开这份深度笔刷记录；当前编辑保留。")
            return
        source = self.source_photo
        if (source is None or self.depth_size.isEmpty()
                or not self.matches_record_photo(source, identity)):
            # The hint is display-only; even a renamed original can be selected.
            source, _ = QFileDialog.getOpenFileName(self, f"定位原始照片：{hint}", str(Path(record).parent),
                                                   "HEIC 图像 (*.heic *.HEIC *.heif *.HEIF)")
            if not source:
                return
            if not self.matches_record_photo(source, identity):
                self.readout.setText("所选文件不是这份深度记录使用的原始 HEIC；当前编辑保留。")
                return
        self.check_record(source, record)

    def check_record(self, source, record):
        # A matching HEIC fingerprint alone does not promise that the record
        # can replay. Keep the current worker and its undo history untouched
        # until Swift has actually opened this source and restored the strokes.
        process = self.record_check = QProcess(self)
        self.reopen_button.setEnabled(False)
        self.readout.setText("正在读取所选深度修正；当前编辑保留。")

        def finished(code, status):
            if self.record_check is not process:
                return
            self.record_check = None
            self.reopen_button.setEnabled(True)
            try:
                report = json.loads(bytes(process.readAllStandardOutput()))
            except (ValueError, TypeError):
                report = {}
            process.deleteLater()
            if (code or status != QProcess.NormalExit or not isinstance(report, dict)
                    or report.get("op") != "open"):
                detail = report.get("error") if isinstance(report, dict) else None
                self.readout.setText((detail or "无法恢复所选深度修正。") + " 当前编辑保留。")
                return
            projection = report.get("projection")
            name = None
            if projection:
                caption = f"定位原始投影（可跳过）：{projection.get('sourceNameHint', '')}"
                name, _ = QFileDialog.getOpenFileName(self, caption, "", "透明投影 PNG (*.png)")
            self.replace_document(source, record, name)

        process.started.connect(process.closeWriteChannel)
        process.finished.connect(finished)
        process.errorOccurred.connect(lambda error: finished(1, QProcess.CrashExit)
                                       if error == QProcess.FailedToStart else None)
        process.start(self.worker, [str(source), str(self.default_orientation), record])

    def stop(self):
        self.pending_apply = None
        for child in (self.editor, self.convert, self.record_check):
            if child is not None:
                child.blockSignals(True)
                if child.state() != QProcess.NotRunning:
                    child.kill()
                    child.waitForFinished(2000)
                child.deleteLater()
        self.editor = self.convert = self.temp = self.record_check = None
        self.reopen_button.setEnabled(True)

    def fail(self, msg):
        self.pending_apply = self.active_request = self.after_save = None
        self.waiting = self.stroke_live = self.stroke_released = False
        self.stroke_queue.clear()
        self.readout.setText(msg)
        self.update_buttons()
        self.finish_leaving()

    def open_photo(self, name, record=None, projection=None):
        self.stop()
        self.source_photo = Path(name)
        self.raw_buffer.clear()
        self.raw_photo = None
        self.orientation = None
        self.stroke_live = self.stroke_released = False
        self.selection = self.selection_draft = None
        self.undo_depth = self.redo_depth = self.history_start = 0
        self.reset_save_state()
        self.history_titles = []
        self.selection_button.setText("多边形选区")
        self.show_selection()
        for pane in self.panes:
            pane.painting = False
            pane.hover_cell = None
            pane.pan_from = None
            pane.unsetCursor()
        self.fit_views()
        self.photo.composite = None
        self.model_width = self.model_height = 0
        self.selected_projection = projection
        self.saved_projection = None
        self.save_placement.setChecked(False)
        self.show_preview.setChecked(False)
        self.preview_quality.blockSignals(True)
        self.preview_quality.setCurrentIndex(0)
        self.preview_quality.blockSignals(False)
        self.model_status.clear()
        self.stroke_queue.clear()
        self.photo.image = self.photo.highlight = self.depth.image = QImage()
        self.photo.update()
        self.depth.update()
        self.depth_size = QSize()
        self.sample, self.waiting, self.undo_depth, self.redo_depth = None, True, 0, 0
        self.select_pick()
        self.readout.setText("正在读取照片和视差…")
        self.temp = QTemporaryDir(str(Path(self.worker).parent / "photo-depth-preview-XXXXXX"))
        preview = self.temp.filePath("preview.png")
        self.editor = QProcess(self)
        self.editor.readyReadStandardOutput.connect(self.consume)
        self.editor.finished.connect(lambda code, _: self.worker_finished(code))
        self.editor.errorOccurred.connect(self.process_error)
        arguments = [str(name), str(self.default_orientation)]
        if limit := self.history_limit():
            arguments[:0] = ["--undo-limit", str(limit)]
        if record:
            arguments.append(str(record))
        self.editor.start(self.worker, arguments)
        self.convert = QProcess(self)
        self.convert.finished.connect(lambda code, _: self.image_ready(code, preview))
        self.convert.errorOccurred.connect(self.process_error)
        self.convert.start("heif-convert", ["--quiet", "--codec-threads", "2", "--tile-threads", "2", str(name), preview])
        self.update_buttons()

    def process_error(self, _):
        process = self.sender()
        self.fail(process.errorString() if process else "无法启动照片编辑进程。")

    def worker_finished(self, code):
        if self.waiting and not self.raw_buffer:
            self.fail("深度编辑已结束，请重新打开照片。" if code else "深度编辑已结束。")

    def image_ready(self, code, file):
        image = QImage(file)
        if code or image.isNull():
            self.fail("未能打开这张 HEIC 的可编辑预览。")
            return
        cs = image.colorSpace()
        if cs.isValid():
            image = image.convertedToColorSpace(QColorSpace(QColorSpace.SRgb))
        self.raw_photo = image
        self.display_photo()
        self.maybe_relink_projection()
        self.update_buttons()

    def display_photo(self):
        if self.raw_photo is None or self.orientation is None:
            return
        image = self.raw_photo
        if self.orientation == 6:
            image = image.transformed(QTransform().rotate(90))
        self.photo.image = image
        self.photo.update()

    def send(self, message):
        if self.waiting or not self.editor or self.editor.state() != QProcess.Running:
            return
        self.waiting = True
        self.active_request = message
        self.editor.write(json.dumps(message).encode() + b"\n")
        self.update_buttons()
        return True

    def history_limit(self):
        return self.preferences.value("history/undoLimit", 0, type=int)

    def choose_history_limit(self):
        limit, accepted = QInputDialog.getInt(
            self, "保留深度历史步数", "0 表示不限。下次打开照片时生效；已应用笔迹及保存记录不会丢失。",
            self.history_limit(), 0, 2**31-1)
        if accepted:
            self.preferences.setValue("history/undoLimit", limit)
            self.preferences.sync()
            self.statusBar().showMessage("已记住深度历史步数，下次打开照片时生效。", 5000)

    def show_history(self):
        if self.history_dialog is None:
            dialog = self.history_dialog = DepthHistoryDialog(self)
            dialog.finished.connect(self.close_history)
            self.update_buttons()
            dialog.show()
        self.history_dialog.raise_()

    def close_history(self):
        self.history_dialog = None

    def jump_history(self, index):
        if (self.history_start <= index <= self.undo_depth + self.redo_depth
                and index != self.undo_depth and not self.waiting and not self.stroke_live):
            self.send({"op": "history", "historyIndex": index})

    def undo(self):
        if self.undo_depth > self.history_start and not self.stroke_live:
            self.send({"op": "undo"})

    def redo(self):
        if self.redo_depth and not self.stroke_live:
            self.send({"op": "redo"})

    def gesture(self, op, cell):
        if op in ("selection-vertex", "selection-close") and self.selection_draft is not None:
            points = self.selection_draft
            if not points or points[-1] != cell:
                points.append(cell)
            self.show_selection()
            if op == "selection-close":
                area = sum(x1 * y2 - x2 * y1 for (x1, y1), (x2, y2) in zip(points, points[1:] + points[:1]))
                if not area:
                    self.readout.setText("选区需要至少三个不共线的边界点。")
                    return
                self.selection = tuple(points)
                self.selection_draft = None
                self.selection_button.setText("多边形选区")
                self.select_tool(self.selection_return_tool)
                self.show_selection()
                self.readout.setText("已限定编辑范围。取样点仍可在选区外；按 Esc 清除选区。")
        elif op in TWO_SAMPLE_TOOLS and self.selection is not None and not self.waiting:
            start = self.gradient_start
            if start is None:
                self.set_gradient_start(cell)
                self.readout.setText("已标记第一点；再点参考深度，Esc 取消。" if op == "offset"
                                     else "已标记第一点；点第二个不同位置即可填渐变，Esc 取消。")
            elif start != cell:
                self.select_tool(self.gradient_return_tool)
                self.send(dict(op=op, points=[start, cell], **self.selection_payload()))
        elif op == "placement" and not self.waiting and not self.stroke_live:
            self.model_x = cell[0]-self.model_width//2
            self.model_y = cell[1]-self.model_height//2
            self.reposition()
            self.select_brush() if self.sample is not None else self.select_pick()
        elif op == "pick" and not self.stroke_live:
            self.send({"op": "pick", "x": cell[0], "y": cell[1]})
        elif op == "island" and self.sample is not None and not self.waiting and not self.stroke_live:
            self.send(dict(op=op,x=cell[0],y=cell[1],radius=self.radius.value(),strength=self.strength.value(),
                           **self.selection_payload()))
        elif (op == "begin" and (self.photo.tool == "restore" or self.sample is not None)
              and not self.waiting and not self.stroke_live):
            self.stroke_live, self.stroke_released, self.stroke_break = True, False, False
            self.shipped_point = cell
            self.send(dict(op="begin", x=cell[0], y=cell[1], radius=self.radius.value(),
                           restoreOriginal=self.photo.tool == "restore", **self.selection_payload()))
        elif op in ("move", "end") and self.stroke_live and not self.stroke_released:
            if cell is None:
                self.stroke_break = True
            else:
                last = self.stroke_queue[-1][0] if self.stroke_queue else self.shipped_point
                if self.stroke_break or cell != last:
                    self.stroke_queue.append((cell, self.stroke_break))
                self.stroke_break = False
            if op == "end":
                self.stroke_released = True
            self.flush_stroke()

    def flush_stroke(self):
        if self.waiting or not self.stroke_live:
            return
        if self.stroke_queue:
            self.shipped_point = self.stroke_queue[-1][0]
            points = [point for point, _ in self.stroke_queue]
            breaks = [i for i, (_, starts_segment) in enumerate(self.stroke_queue) if starts_segment]
            self.send(dict(op="move", points=points, pathBreaks=breaks))
            self.stroke_queue = []
        elif self.stroke_released:
            self.send(dict(op="end"))

    @staticmethod
    def depth_image(raw, w, h):
        return QImage(raw, w, h, w, QImage.Format_Grayscale8).copy()

    def consume(self):
        self.raw_buffer.extend(bytes(self.editor.readAllStandardOutput()))
        while b"\n" in self.raw_buffer:
            line, _, self.raw_buffer = self.raw_buffer.partition(b"\n")
            self.update_view(json.loads(line))

    def tile_tint(self, encoded_mask, w, h):
        mask = self.depth_image(base64.b64decode(encoded_mask), w, h)
        tint = QImage(w, h, QImage.Format_ARGB32)
        tint.fill(QColor("#32ffd5"))
        tint.setAlphaChannel(mask)
        return tint

    def apply_tiles(self, tiles):
        if not tiles:
            return
        depth = QPainter(self.depth.image)
        overlay = QPainter(self.photo.highlight)
        overlay.setCompositionMode(QPainter.CompositionMode_Source)
        for t in tiles:
            x, y = t["x"], t["y"]
            w, h = t["width"], t["height"]
            depth.drawImage(x, y, self.depth_image(base64.b64decode(t["after"]), w, h))
            overlay.drawImage(x, y, self.tile_tint(t["mask"], w, h))
        overlay.end()
        depth.end()
        self.photo.update()
        self.depth.update()

    def update_view(self, response):
        self.waiting = False
        request, self.active_request = self.active_request, None
        if "error" in response:
            self.fail(response["error"])
            return
        if self.capture:
            self.last = response
        op = response["op"]
        if (op in ("end", "island", *TWO_SAMPLE_TOOLS) and response.get("changed")
                and self.saved_step is not None and self.undo_depth < self.saved_step):
            self.saved_step = None  # An edit replaced the branch that held the saved state.
        if "undoDepth" in response:
            self.undo_depth = response["undoDepth"]
            self.redo_depth = response.get("redoDepth", 0)
            self.history_start = response.get("historyStart", 0)
        if "historyTitles" in response:
            self.history_titles = response["historyTitles"]
        if "composite" in response:
            self.apply_composite(response["composite"])
        if op in ("projection", "projection-position", "preview-quality"):
            if op in ("projection", "projection-position"):
                identity = request.get("pngSHA256") or self.active_projection[0]
                self.active_projection = (identity, request["x"], request["y"], request["placement"])
            self.readout.setText("投影已更新。取样并涂改视差可更新遮挡。")
        elif op == "save":
            applying = self.pending_apply is not None
            completed = self.apply_saved_record() if applying else True
            if completed:
                self.remember_saved()
                if self.after_save is not None:
                    self.pending_leave = self.after_save
                if not applying:
                    self.readout.setText(f"已保存 {response['count']} 笔深度编辑 · 记录不包含原照片")
            self.after_save = None
        elif op == "pick":
            self.sample = response["sample"]
            if self.photo.tool not in ("island", "restore"):
                self.select_brush()
            self.readout.setText(f"已吸取相对视差 {self.sample} · 可使用圆刷或修小岛")
        elif op == "island-not-applied":
            messages = {"unbounded":"相连深度延伸出半径，不自动修改。可改半径或直接用圆刷。",
                        "weak":"当前强度不足以改变原深度样点。可提高强度。",
                        "no-match":"这里已编辑或和取样深度相同，无需自动替换。"}
            self.readout.setText(messages.get(response["reason"],"未更改深度。"))
        elif op == "open":
            w, h = response["width"], response["height"]
            self.depth_size = QSize(w, h)
            self.depth.image = self.depth_image(base64.b64decode(response["after"]), w, h).convertToFormat(QImage.Format_RGB32)
            self.photo.highlight = QImage(w, h, QImage.Format_ARGB32_Premultiplied)
            self.photo.highlight.fill(Qt.transparent)
            self.orientation = response["orientation"]
            self.saved_projection = response.get("projection")
            entry = self.saved_projection
            self.active_projection = (entry["pngSHA256"], entry["x"], entry["y"], entry["relativeDisparityCode"]) if entry else None
            self.save_placement.setChecked(entry is not None)
            self.remember_saved()
            if response["mask"]:
                self.photo.highlight = self.tile_tint(response["mask"], w, h).convertToFormat(QImage.Format_ARGB32_Premultiplied)
            self.display_photo()
            if self.undo_depth:
                self.readout.setText(f"已恢复 {self.undo_depth} 笔深度编辑 · 可继续涂改或撤销")
            else:
                self.readout.setText("点击任一图取样；右键可重新取样。编辑不会改写原照片。")
            if self.saved_projection:
                self.readout.setText("已恢复深度记录；可定位原投影恢复遮挡预览。")
            self.maybe_relink_projection()
            self.photo.update()
            self.depth.update()
            self.primary_dimensions = (response["primaryWidth"], response["primaryHeight"])
            self.radius.setMaximum(max(w, h))
        else:
            self.apply_tiles(response["tiles"])
            if op == "end":
                self.stroke_live = self.stroke_released = False
                if "undoDepth" not in response:
                    self.undo_depth += int(response["changed"] > 0)
                action = "恢复原深度" if self.photo.tool == "restore" else "涂改"
                self.readout.setText(f"本笔{action} {response['changed']} 个样点 · 原照片未修改")
            elif op == "island":
                if "undoDepth" not in response:
                    self.undo_depth += 1
                self.readout.setText(f"已修正 {response['changed']} 个相连样点 · 可一步撤销")
            elif op in TWO_SAMPLE_TOOLS:
                a, b = response["samples"]
                action = f"选区视差 {b - a:+d}" if op == "offset" else f"相对视差 {a} → {b}"
                self.readout.setText(f"{action}，更改 {response['changed']} 个样点 · 原照片未修改")
            elif op == "undo":
                if "undoDepth" not in response:
                    self.undo_depth -= int(response["changed"] > 0)
                self.readout.setText(f"已撤回 {response['changed']} 个样点")
            elif op == "redo":
                self.readout.setText(f"已重做 {response['changed']} 个样点")
            elif op == "history":
                self.readout.setText(f"已跳到第 {self.undo_depth} 步 · 原照片未修改")
            self.flush_stroke()
        self.update_modified()
        self.update_buttons()
        self.finish_leaving()

    def closeEvent(self, event):
        if self.confirm_leaving(self.close):
            self.stop()
            super().closeEvent(event)
        else:
            event.ignore()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("source", nargs="?")
    parser.add_argument("--rotate-right", action="store_true", help="首次打开时转 90° 显示；重开记录跟随原保存朝向")
    parser.add_argument("--record", type=Path, help="跟所选 HEIC 一起恢复编辑记录")
    parser.add_argument("--projection", type=Path, help="跟重开记录一起定位原投影，确切来源需匹配")
    parser.add_argument("--worker", type=Path, default=Path(__file__).resolve().parents[1] / "tmp/photo-depth")
    args = parser.parse_args()
    app = QApplication(sys.argv[:1])
    route = os.environ.get("BB_STAGE_DEPTH_APPLY")
    view = DepthWindow(args.worker, rotate_right=args.rotate_right, apply_to_stage=route)
    view.show()
    if args.source:
        view.open_photo(args.source, args.record, args.projection)
    return app.exec_()


if __name__ == "__main__":
    raise SystemExit(main())
