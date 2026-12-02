"""A live view of the ordinary still camera while the editor uses its own view."""
from base64 import b64decode
from copy import deepcopy
import json
from pathlib import Path
import zlib

from PyQt5.QtCore import QProcess, QRectF, QSize, QTimer, Qt
from PyQt5.QtGui import QColor, QImage, QPainter, QPixmap
from PyQt5.QtWidgets import QCheckBox, QDialog, QLabel, QPushButton, QVBoxLayout

from stage_background import cover, crop_position, over
from stage_preview_pixels import PreviewPixels
from stage_worker import stop_stage_worker


def focus_colors(data, width, height):
    raw = zlib.decompress(b64decode(data))
    band = QImage(raw, width, height, width, QImage.Format_Indexed8)
    band.setColorTable([0, QColor(255, 163, 54, 126).rgba(), QColor(70, 218, 157, 122).rgba(),
                        QColor(81, 155, 255, 126).rgba()])
    return band.convertToFormat(QImage.Format_RGBA8888_Premultiplied)


class CompositionPicture(QLabel):
    """Fit the saved film rectangle without resizing the native sampling image."""
    aspect = None

    def sizeHint(self):
        return QSize(500, 420)

    def minimumSizeHint(self):
        return QSize(0, 0)

    def set_frame(self, image, aspect):
        self.aspect = aspect
        self.setPixmap(QPixmap.fromImage(image))

    def paintEvent(self, event):
        image = self.pixmap()
        if image is None or image.isNull():
            return
        area = QRectF(self.contentsRect())
        width, height = self.aspect
        scale = min(area.width() / width, area.height() / height)
        width, height = width * scale, height * scale
        painter = QPainter(self)
        painter.setRenderHint(QPainter.SmoothPixmapTransform)
        painter.drawPixmap(QRectF(area.center().x() - width / 2, area.center().y() - height / 2, width, height),
                           image, QRectF(image.rect()))


class CompositionMonitor(QDialog):
    def __init__(self, stage, editor_frame_target):
        super().__init__(stage)
        self.stage = stage
        self.editor_frame_target = editor_frame_target
        self.process = self.desired = self.in_flight = self.presented = None
        self.captured = None
        self.foreground = self.focus_overlay = None
        self.pixels = PreviewPixels()
        self.backdrop_cache = None
        self.worker_ready = False
        self.buffer = b""
        self.setWindowTitle("摄影构图 · 独立摆位")
        self.setWindowModality(Qt.NonModal)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.picture = CompositionPicture()
        self.picture.setAccessibleName("摄影机位的当前构图")
        self.focus_switch = QCheckBox("标记焦内范围")
        self.focus_switch.setToolTip("用实际摄影机位可见的实网格判断近／焦内／远；不改变成片也不估计虚化强度。"
                                     "原照片和有可见半透明贡献的像素不标记。")
        self.focus_switch.toggled.connect(self.scene_changed)
        self.note = QLabel()
        self.note.setWordWrap(True)
        close = QPushButton("返回摄影机位")
        close.clicked.connect(self.return_to_editor)
        layout = QVBoxLayout(self)
        layout.addWidget(self.picture, 1)
        layout.addWidget(self.focus_switch)
        layout.addWidget(self.note)
        layout.addWidget(close)
        self.timer = QTimer(self, interval=90, singleShot=True)
        self.timer.timeout.connect(self.submit)
        self.finished.connect(self.release)

    def return_to_editor(self):
        # The non-modal monitor is its own window. Returning explicitly
        # belongs to this document, not whichever window was active before.
        stage = self.stage
        self.close()
        stage.activateWindow()
        stage.viewport.setFocus(Qt.ShortcutFocusReason)

    def keyPressEvent(self, event):
        if event.key() == Qt.Key_Escape and event.modifiers() == Qt.NoModifier:
            self.return_to_editor()
            event.accept()
        else:
            super().keyPressEvent(event)

    def scene_changed(self):
        stage = self.stage
        if stage.import_batch is not None or (stage.background.reference and stage.background.image is None):
            self.desired = None
            self.focus_switch.setEnabled(False)
            self.draw_preview()
            self.note.setText("正在等待场景原件；暂显示上一张。")
            return
        # The independent film renderer needs no inspector rows or pick
        # targets for hidden subjects. Exclude them before comparing requests.
        view = stage.visible_view(stage.view_request(preview_lights=False))
        # A directly dragged scene lamp is live in both cameras. Background
        # lighting auditions, unlike that gesture, stay in the editor alone.
        view["lights"] = stage.lights.light_for_preview(include_audition=False)
        camera = dict(view["camera"])
        focus = camera.pop("focusRange", None)
        available = bool(camera.get("focalLengthMM") and focus and focus.get("enabled"))
        self.focus_switch.setEnabled(available)
        view["camera"] = camera
        if available and self.focus_switch.isChecked():
            view["focusGuide"] = {key: focus[key] for key in ("nearM", "farM", "fieldCurvature") if key in focus}
        aspect = view["aspect"]
        scale = min(1., 500 / aspect[0], 420 / aspect[1])
        picture = stage.background.image
        view.update(view=[max(1, round(n * scale)) for n in aspect], selection=None, section=None,
                    previewMeshes={}, previewMeshActors=None, visibleObjectIds=None, transparentPreview=True,
                    compositionPreview=True)
        view["objects"] = [stage.with_source_identity(obj) for obj in view["objects"]]
        image_key = picture.cacheKey() if picture is not None else None
        position = crop_position(stage.background.reference)
        if self.desired is not None and (view, image_key, position) == (*self.desired[:2], self.desired[3]):
            return
        self.desired = deepcopy(view), image_key, picture, position
        if self.can_present_capture(self.desired):
            self.present(self.desired)
            return
        if self.focus_overlay is not None:
            self.draw_preview()  # Suppress a guide that no longer describes this aperture setting.
        self.note.setText("正在更新摄影构图；暂显示上一张。" if self.presented is not None
                          else "正在按摄影机位渲染当前场景…")
        if not self.timer.isActive():
            self.timer.start()

    def can_present_capture(self, request):
        if self.captured is None or self.captured[1] != request[1]:
            return False
        rendered, wanted = self.captured[0], request[0]
        guide = wanted.get("focusGuide")
        # The guide is derived from the same raster, not part of its color.
        return ((guide is None or guide == rendered.get("focusGuide"))
                and {k: v for k, v in rendered.items() if k != "focusGuide"}
                == {k: v for k, v in wanted.items() if k != "focusGuide"})

    def present(self, request):
        self.presented = request
        self.draw_preview()
        width, height = request[0]["aspect"]
        if request[0].get("focusGuide"):
            hint = ("琥珀：偏近 · 绿色：焦内 · 蓝色：偏远。只是可见表面的标记，不是成片虚化。"
                    if self.focus_overlay is not None else "未读到可用的实网格深度。")
        else:
            hint = "SDR 构图预览，不施加镜头虚化。在主窗口环绕不会改变这个机位。"
        self.note.setText(f"摄影画幅 {width} × {height} · {hint}")

    def focus_sample_frame(self):
        if self.presented is None or self.presented is not self.desired:
            return None
        picture = self.picture.pixmap()
        if picture is not None:
            # Pick the actual rendered film pixel, at this monitor's size.
            # The main window has a different temporary placement camera.
            view = self.stage.picking_view(photography=True, fixed_frame=self.presented[0]["view"])
            return deepcopy(view), picture.toImage()

    def start_worker(self):
        process = self.process = QProcess(self)
        self.buffer, self.worker_ready = b"", False
        process.readyReadStandardOutput.connect(lambda: self.read_worker(process))

        def stopped(*_):
            if self.process is process:
                self.process = self.in_flight = None
                self.note.setText("摄影构图渲染器停止；可关闭后重新打开。")
            process.deleteLater()

        process.finished.connect(stopped)
        process.errorOccurred.connect(lambda error: stopped() if error == QProcess.FailedToStart else None)
        worker = Path(__file__).with_name("static_stage_renderer.py")
        process.start("setsid", ["nice", "-n", "5", self.stage.render_python, "-u", str(worker),
                                  self.pixels.file.name])

    def submit(self):
        if self.in_flight is not None or self.desired is None or self.desired is self.presented:
            return
        if self.process is None:
            self.start_worker()
        if self.worker_ready:
            self.in_flight = self.desired
            self.pixels.prepare(*self.in_flight[0]["view"])
            self.process.write((json.dumps(self.in_flight[0]) + "\n").encode())

    def read_worker(self, process):
        if self.process is not process:
            return
        lines = (self.buffer + bytes(process.readAllStandardOutput())).split(b"\n")
        self.buffer = lines.pop()
        for line in lines:
            try:
                result = json.loads(line)
            except ValueError:
                continue  # The renderer protocol is one JSON response per line.
            if result.get("ready"):
                self.worker_ready = True
                self.submit()
                continue
            completed, self.in_flight = self.in_flight, None
            if completed is None or self.desired is None:
                continue
            if completed is not self.desired and self.presented is self.desired:
                continue  # A guide toggle/restored scene already supplied the current frame.
            view = completed[0]
            try:
                if error := result.get("error") or result.get("environmentError"):
                    raise ValueError(error)
                foreground = self.pixels.image(*result["frame_shared"], True)
                guide = result.get("focusGuide") if view.get("focusGuide") else None
                overlay = focus_colors(guide, foreground.width(), foreground.height()) if guide else None
            except (KeyError, ValueError, zlib.error) as error:
                self.note.setText(f"未能预览摄影构图：{error}")
            else:
                self.captured = completed
                self.foreground, self.focus_overlay = foreground, overlay
                self.present(self.desired if self.can_present_capture(self.desired) else completed)
            if completed is not self.desired and self.presented is not self.desired:
                # New edits may arrive faster than rendering. Show the most
                # recent complete frame and then take only the newest work.
                self.note.setText("正在更新摄影构图；暂显示最近完成的画面。")
                self.submit()

    def draw_preview(self):
        if self.foreground is None or self.presented is None:
            return
        view, _, backdrop, position = self.presented
        stage_background = self.stage.background
        if backdrop is not None and backdrop is stage_background.image:
            # Only substitute the displayed version of this exact same photo.
            backdrop = stage_background.hdr.image()
        image = self.foreground
        if backdrop is not None:
            key = backdrop.cacheKey(), image.width(), image.height(), tuple(view["aspect"]), position
            if self.backdrop_cache is None or self.backdrop_cache[0] != key:
                self.backdrop_cache = key, cover(backdrop, *key[1:3], key[3], position=position)
            image = over(self.backdrop_cache[1], image)
        guide = view.get("focusGuide")
        if (self.focus_overlay is not None and self.focus_switch.isChecked() and guide is not None
                and self.desired is not None and self.desired[0].get("focusGuide") == guide):
            image = over(image, self.focus_overlay)
        self.picture.set_frame(image, view["aspect"])

    def refresh_photo_presentation(self):
        if self.presented and self.presented[2] is self.stage.background.image:
            self.draw_preview()

    def release(self):
        self.timer.stop()
        process, self.process = self.process, None
        if process is not None:
            process.blockSignals(True)
            if process.state() != QProcess.NotRunning:
                stop_stage_worker(process)
                process.waitForFinished()
            process.deleteLater()
        self.pixels.close()
