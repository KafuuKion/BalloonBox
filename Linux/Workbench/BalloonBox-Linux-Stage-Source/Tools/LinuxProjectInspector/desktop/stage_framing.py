"""One composition, an onscreen sample size, and an explicit output raster."""
import json
import os
from pathlib import Path
from typing import NamedTuple

from PyQt5.QtCore import QProcess, QRectF, QSizeF, Qt
from PyQt5.QtGui import QBrush, QColor, QPainter, QPixmap
from PyQt5.QtWidgets import (QDialog, QDialogButtonBox, QFormLayout, QLabel, QMenu, QSpinBox,
                             QToolButton, QUndoCommand, QVBoxLayout, QWidget)
from stage_background import CENTER_CROP
from stage_lens import StageLens
from stage_raster_png import trim_alpha
from stage_worker import stop_stage_worker
from stage_camera_bookmarks import CameraBookmarks


class ResolutionDialog(QDialog):
    def __init__(self, parent, resolution):
        super().__init__(parent)
        self.setWindowTitle("手动分辨率")
        fields = QFormLayout(self)
        self.inputs = []
        for label, value in zip(("宽度（像素）", "高度（像素）"), resolution):
            field = QSpinBox()
            field.setRange(1, 2 ** 31 - 1)
            field.setValue(value)
            self.inputs.append(field)
            fields.addRow(label, field)
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        fields.addRow(buttons)

    def resolution(self):
        return tuple(field.value() for field in self.inputs)


class FrameResolutionEdit(QUndoCommand):
    def __init__(self, framing, before, after):
        super().__init__("恢复自动画幅" if after is None else "设置画幅分辨率")
        self.framing, self.before, self.after = framing, before, after

    def redo(self):
        self.framing.apply_resolution(self.after)

    def undo(self):
        self.framing.apply_resolution(self.before)


class SelectionPNGPreview(NamedTuple):
    ids: list
    trim: bool
    camera: str
    preserve_scene: bool = False


class OpticalStill(QWidget):
    def __init__(self, image, parent, *, transparent=False):
        super().__init__(parent)
        self.image = image
        self.checker = None
        if transparent:
            texture = QPixmap(16, 16)
            texture.fill(QColor("#494d55"))
            painter = QPainter(texture)
            other = QColor("#676d78")
            painter.fillRect(8, 0, 8, 8, other)
            painter.fillRect(0, 8, 8, 8, other)
            painter.end()
            self.checker = QBrush(texture)

    def paintEvent(self, event):
        painter = QPainter(self)
        painter.setRenderHint(QPainter.SmoothPixmapTransform)
        scale = min(self.width() / self.image.width(), self.height() / self.image.height())
        width, height = self.image.width() * scale, self.image.height() * scale
        area = QRectF((self.width() - width) / 2, (self.height() - height) / 2, width, height)
        if self.checker is not None:
            painter.fillRect(area, self.checker)
        painter.drawImage(area, self.image)


class StageFraming(QToolButton):
    def __init__(self, stage, render_python, compose_png):
        super().__init__(stage)
        self.stage = stage
        self.render_python, self.compose_png = render_python, compose_png
        self.optical_job = self.optical_request = self.optical_progress = None
        self.target = None
        self.setText("画幅")
        self.setToolButtonStyle(Qt.ToolButtonTextOnly)
        self.setPopupMode(QToolButton.InstantPopup)
        menu = QMenu(self)
        self.summary = menu.addAction("")
        self.summary.setEnabled(False)
        menu.addSeparator()
        menu.addAction("手动分辨率…", self.choose_resolution)
        self.apply_window = menu.addAction("应用窗口尺寸", self.apply_window_size)
        self.automatic = menu.addAction("恢复自动画幅", lambda: self.set_resolution(None))
        self.automatic.setToolTip("有背景时跟随原图的实际显示尺寸；没有背景时跟随视口的实际像素。")
        menu.addSeparator()
        lens_menu = menu.addMenu("镜头")
        self.lens = StageLens(stage, lens_menu)
        self.optical_preview = lens_menu.addAction("预览当前光圈效果…", stage.preview_scene_lens)
        self.optical_preview.setToolTip("使用与 SDR 成片相同的光路和画幅，不写入文件。可取消或再次选择以替换预览。")
        lens_menu.aboutToShow.connect(self.describe)
        self.optical_window = None
        self.camera_bookmarks = CameraBookmarks(stage, lens_menu.addMenu("摄影机位"))
        stage.lod.attach(menu.addMenu("编辑预览质量"))
        stage.background.add_menu(menu.addMenu("背景图"))
        stage.add_png_compression_menu(menu)
        self.export = menu.addAction("导出场景 PNG…", stage.choose_scene_png)
        self.batch_photos = menu.addAction("按保存机位批量导出场景照片…", stage.choose_camera_batch_photos)
        self.batch_photos.setToolTip("同一布景，按选中的保存机位分别输出完整画幅。")
        self.jpeg_export = menu.addAction("导出场景 JPEG（SDR）…", stage.choose_scene_jpeg)
        self.jpeg_export.setToolTip("当前画幅的 SDR 成片；量化画质独立记忆，透明区使用场景底色。")
        self.heic_export = menu.addAction("导出场景 HEIC（SDR）…", stage.choose_scene_heic)
        self.recent_raster_output = menu.addAction("最近普通成片", stage.reveal_last_raster_output)
        self.recent_raster_output.setToolTip("打开最近成功导出的普通图片所在文件夹。")
        self.recent_raster_output.setEnabled(False)
        self.psd_export = menu.addAction("导出分层 PSD…", stage.psd.choose)
        self.psd_export.setToolTip("逐物体原层、可编辑遮挡蒙版、背景及深度；重叠半透明物体只有能排出固定前后层时才可导出。")
        menu.aboutToShow.connect(self.describe)
        self.setMenu(menu)
        stage.background.picture_changed.connect(self.describe_frame)

    def pixels(self, width, height):
        scale = self.stage.viewport.devicePixelRatioF()
        size = QSizeF(width * scale, height * scale).toSize()
        return max(1, size.width()), max(1, size.height())

    def available_pixels(self, size=None):
        if size is None:
            size = self.stage.viewport.size()
        return self.pixels(size.width(), size.height())

    def frame_target(self, *, editor=False):
        monitor = self.stage.composition_monitor if editor else None
        return monitor.editor_frame_target if monitor is not None else self.target

    def resolution(self, size=None, *, editor=False):
        target = self.frame_target(editor=editor)
        return target if target is not None else self.automatic_resolution(size)

    def automatic_resolution(self, size=None):
        # Auto follows the oriented original, not the first viewport size
        # observed before the asynchronously decoded photo was ready.
        photo = self.stage.background.image
        if photo is not None and not photo.isNull():
            return photo.width(), photo.height()
        return self.available_pixels(size)

    def canvas(self, resolution=None, *, size=None):
        if size is None:
            size = self.stage.viewport.size()
        w, h = self.resolution(size) if resolution is None else resolution
        if (w, h) == self.available_pixels(size):
            return QRectF(0, 0, size.width(), size.height())
        scale = min(size.width() / w, size.height() / h)
        fw, fh = w * scale, h * scale
        return QRectF((size.width() - fw) / 2, (size.height() - fh) / 2, fw, fh)

    def preview_pixels(self, resolution=None, *, size=None):
        box = self.canvas(resolution, size=size)
        return self.pixels(box.width(), box.height())

    def preview_geometry(self, size=None, *, editor=False):
        resolution = self.resolution(size, editor=editor)
        return self.preview_pixels(resolution, size=size), resolution

    def unresolved_photo_frame(self, bookmark=None, *, editor=False):
        target = self.frame_target(editor=editor)
        if bookmark is not None and (framing := bookmark.get("outputFraming")) is not None:
            target = framing.get("framePixels")
        background = self.stage.background
        return target is None and background.reference is not None and background.image is None

    def awaiting_photo_frame(self, *, editor=False):
        return self.unresolved_photo_frame(editor=editor) and self.stage.background.converter is not None

    def photo_frame_hint(self, waiting):
        return ("原背景还在载入；待自动画幅就绪后可应用窗口尺寸。" if waiting else
                "原背景画幅未恢复；请重联或移除原背景，再应用窗口尺寸。")

    def apply_window_size(self):
        if self.unresolved_photo_frame(editor=True):
            self.describe_frame()
            self.stage.report(self.photo_frame_hint(self.awaiting_photo_frame(editor=True)))
            return
        pixels, _ = self.preview_geometry(editor=True)
        self.set_resolution(pixels)

    def describe_frame(self):
        unresolved = self.unresolved_photo_frame()
        waiting = self.awaiting_photo_frame()
        if unresolved:
            self.summary.setText("自动 · 正在读取原背景画幅" if waiting else "自动 · 原背景画幅未恢复")
        else:
            width, height = self.resolution()
            (pw, ph), _ = self.preview_geometry(editor=True)
            mode = "自动" if self.target is None else "固定"
            self.summary.setText(f"{mode} · 导出 {width} × {height} px · 预览采样 {pw} × {ph} px")
        edit_unresolved = self.unresolved_photo_frame(editor=True)
        self.apply_window.setEnabled(not edit_unresolved)
        self.apply_window.setToolTip(self.photo_frame_hint(self.awaiting_photo_frame(editor=True)) if edit_unresolved else
                                     "采用当前预览中实际画面的像素尺寸；不含面板或画幅周围的空边。")
        self.automatic.setEnabled(self.target is not None)

    def describe(self):
        self.describe_frame()
        available = bool(self.stage.objects or self.stage.background.reference)
        idle = (not self.stage.raster_export.busy
                and not self.stage.psd.busy and self.stage.import_batch is None)
        self.export.setEnabled(available and idle)
        self.batch_photos.setEnabled(available and idle and bool(self.camera_bookmarks.items))
        self.jpeg_export.setEnabled(available and idle)
        heic = self.stage.scene_heic_encoder()
        self.heic_export.setEnabled(available and idle and heic is not None)
        self.heic_export.setToolTip("普通取景的 sRGB 成片；不含 HDR 增益或辅助深度。" if heic else
                                    "需要构建并启用当前摄影伴侣。")
        self.psd_export.setEnabled(available and idle)
        camera = self.stage.camera
        self.optical_preview.setEnabled(idle and bool(
            self.stage.objects and camera.get("focalLengthMM") and camera.get("focusRange")))

    def request_optical_preview(self, view, backdrop, *, owner=None, selected=None, position=CENTER_CROP):
        # A preview is an independent snapshot, never a save job or a viewport
        # render. Rapid replacements keep only the latest not-yet-started request.
        owner = self.stage if owner is None else owner
        self.optical_request = (view, backdrop, owner, selected, position)
        if self.optical_window is not None:
            self.optical_window.close()
        if self.optical_progress is not None and self.optical_progress.parentWidget() is not owner:
            self.close_optical_progress()
        if self.optical_progress is None:
            dialog = QDialog(owner)
            self.optical_progress = dialog
            dialog.setAttribute(Qt.WA_DeleteOnClose)
            layout = QVBoxLayout(dialog)
            hint = QLabel("正在按成片画幅渲染。可以继续编辑，也可取消这次预览。", dialog)
            hint.setWordWrap(True)
            layout.addWidget(hint)
            buttons = QDialogButtonBox(QDialogButtonBox.Cancel, dialog)
            buttons.rejected.connect(dialog.reject)
            layout.addWidget(buttons)
            dialog.finished.connect(lambda _: self.cancel_optical_preview()
                                    if self.optical_progress is dialog else None)
            dialog.show()
        self.optical_progress.setWindowTitle("正在渲染所选透明 PNG 预览" if selected else "正在渲染摄影镜头预览（SDR）")
        if self.optical_job is None:
            self.start_optical_preview()
        else:
            stop_stage_worker(self.optical_job)
        self.stage.report("正在预览所选透明 PNG…" if selected else "正在使用成片光路渲染摄影预览…")

    def start_optical_preview(self):
        request = self.optical_request
        view, backdrop, owner, selected, position = request
        process = self.optical_job = QProcess(self)
        renderer = Path(__file__).with_name("static_stage_renderer.py")
        work = {**view, "exportObjectsPNG": selected.ids if selected else [item["id"] for item in view["objects"]]}

        def started():
            if self.optical_request is request:
                process.write((json.dumps(work) + "\n").encode())
                process.closeWriteChannel()
            else:
                stop_stage_worker(process)  # Canceled/replaced while starting.

        def finished(code):
            if self.optical_job is not process:
                return
            self.optical_job = None
            process.deleteLater()
            if self.optical_request is not request:
                if self.optical_request is not None:
                    self.start_optical_preview()
                return
            self.optical_request = None
            self.close_optical_progress()
            try:
                if code:
                    raise ValueError("摄影预览渲染器已停止。")
                reply = bytes(process.readAllStandardOutput()).rstrip().rsplit(b"\n", 1)[-1]
                image = self.compose_png(json.loads(reply), backdrop, position)
                if selected and selected.trim:
                    image = trim_alpha(image)
                    if image is None:
                        raise ValueError("所选物体在当前画幅没有可见内容。")
            except (KeyError, TypeError, ValueError) as error:
                kind = "所选透明 PNG" if selected else "摄影镜头"
                self.stage.report(f"未能预览{kind}：{error}")
            else:
                self.show_optical_preview(image, view, owner, selected)
                self.stage.report(("所选透明 PNG 预览" if selected else "摄影镜头预览") + "已完成；未写入文件。")

        process.started.connect(started)
        process.finished.connect(lambda code, status: finished(code or status))
        process.errorOccurred.connect(lambda error: finished(1) if error == QProcess.FailedToStart else None)
        process.start("setsid", [self.render_python, "-u", str(renderer)])

    def close_optical_progress(self):
        dialog, self.optical_progress = self.optical_progress, None
        if dialog is not None:
            dialog.close()

    def cancel_optical_preview(self, *, quiet=False, wait=False):
        request = self.optical_request
        self.optical_request = None
        self.close_optical_progress()
        if self.optical_job is not None:
            process = self.optical_job
            stop_stage_worker(process)
            if wait:
                process.waitForFinished()
        if request is not None and not quiet:
            kind = "所选透明 PNG 预览" if request[3] else "摄影镜头预览"
            self.stage.report(f"已取消{kind}；未写入文件。")

    def discard_optical_preview(self, *, wait=False):
        self.cancel_optical_preview(quiet=True, wait=wait)
        if self.optical_window is not None:
            self.optical_window.close()

    def close_owner_optical_preview(self, owner):
        if self.optical_request is not None and self.optical_request[2] is owner:
            self.cancel_optical_preview()
        if self.optical_window is not None and self.optical_window.parentWidget() is owner:
            self.optical_window.close()

    def show_optical_preview(self, image, view, owner, selected=None):
        if self.optical_window is not None:
            self.optical_window.close()
        dialog = QDialog(owner)
        dialog.setAttribute(Qt.WA_DeleteOnClose)
        dialog.setWindowTitle("所选物体 · 透明 PNG 预览" if selected else "摄影镜头预览（SDR）")
        self.optical_window = dialog
        dialog.finished.connect(lambda _: self.clear_optical_preview(dialog))
        focus = view.get("sceneOptics")
        preview_size = f"{image.width()} × {image.height()} px"
        if selected:
            mode = "保留三维场景遮挡" if selected.preserve_scene else "隔离"
            cropped = "裁到可见内容" if selected.preserve_scene else "裁到物体"
            scope = cropped if selected.trim else "整画幅"
            state = f"{selected.camera} · {len(selected.ids)} 件 · {mode} · {scope} · {preview_size}"
        else:
            export_state = ("试拍，设置未应用" if owner is not self.stage else
                            "成片启用" if focus["enabled"] else "本次仅预览，成片未启用")
            state = f"{preview_size} · {export_state}"
        if focus is not None:
            state += f" · 清晰 {focus['nearM']:g}–{focus['farM']:g} m · f/{focus['fNumber']:g}"
            if selected and focus.get("apertureShape") == "hexagon":
                state += f" · 六边形 {focus.get('apertureRotationDegrees', 0):g}°"
        info = QLabel(state, dialog)
        info.setTextFormat(Qt.PlainText)
        info.setWordWrap(True)
        pane = QVBoxLayout(dialog)
        pane.addWidget(info)
        pane.addWidget(OpticalStill(image, dialog, transparent=bool(selected)), 1)
        buttons = QDialogButtonBox(QDialogButtonBox.Close, dialog)
        buttons.rejected.connect(dialog.close)
        pane.addWidget(buttons)
        dialog.resize(880, 660)
        dialog.show()

    def clear_optical_preview(self, dialog):
        if self.optical_window is dialog:
            self.optical_window = None

    def set_resolution(self, resolution):
        if resolution is not None:
            resolution = tuple(resolution)
        if resolution == self.target:
            return
        stage = self.stage
        stage.viewport.finish_handle()
        stage.viewport.finish_anchor()
        stage.viewport.finish_camera()
        stage.flush_transform()
        stage.history.push(FrameResolutionEdit(self, self.target, resolution))
        stage.history_actions()

    def apply_resolution(self, resolution):
        self.target = resolution
        stage = self.stage
        if stage.composition_monitor is None:
            stage.layout_revision += 1
        stage.changed()
        if stage.composition_monitor is None:
            stage.render_soon()
        self.describe()

    def choose_resolution(self):
        dialog = ResolutionDialog(self.stage, self.resolution())
        if dialog.exec():
            self.set_resolution(dialog.resolution())
