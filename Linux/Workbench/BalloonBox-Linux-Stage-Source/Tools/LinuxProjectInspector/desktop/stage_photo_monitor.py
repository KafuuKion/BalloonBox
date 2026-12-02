"""Fixed-camera photography preview, independent of the editing renderer."""
from copy import deepcopy
from itertools import product
import json
from pathlib import Path

from PyQt5.QtCore import QProcess, QRect, QSignalBlocker, QTemporaryDir, QTimer, Qt
from PyQt5.QtGui import QColor, QImage, QPainter, QPixmap, QTransform
from PyQt5.QtWidgets import QComboBox, QDialog, QLabel, QMenu, QPushButton, QShortcut, QSizePolicy, QSlider, QToolButton, QVBoxLayout

from stage_background import over
from stage_camera import photo_frame_translation
from stage_group_transform import mat_vec, stage_orientation
from stage_worker import start_stage_renderer, stop_stage_worker


def monitor_raster(native, room):
    """Fit the original aspect, rounding only the short edge to a native pixel."""
    w, h = native
    width, height = room
    if min(width, height) <= 0:
        return None
    if w >= h:
        long = min(w, width, max(1, height * w // h))
        return long, max(1, (2 * h * long + w) // (2 * w))
    long = min(h, height, max(1, width * h // w))
    return max(1, (2 * w * long + h) // (2 * h)), long


class PhotoCanvas(QLabel):
    def __init__(self):
        super().__init__()
        self.frame = None
        self.setAlignment(Qt.AlignCenter)
        self.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Ignored)
        self.setMinimumSize(32, 32)

    def set_frame(self, image):
        self.frame = QPixmap.fromImage(image) if image is not None else None
        self.fit_frame()

    def fit_frame(self):
        if self.frame is None:
            self.clear()
        elif not self.size().isEmpty():
            self.setPixmap(self.frame.scaled(self.size(), Qt.KeepAspectRatio, Qt.SmoothTransformation))

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self.fit_frame()


class PhotoMonitor(QDialog):
    def __init__(self, stage, ids, native, orientation, photo, source, record,
                 registration, launcher, flags, context_valid):
        super().__init__(stage)
        self.stage, self.ids, self.native = stage, set(ids), native
        self.folder = QTemporaryDir()
        if not self.folder.isValid():
            raise ValueError("无法准备固定机位监看所需的临时目录。")
        # This is editor monitor sampling, never the actual photo gate.
        self.size_pixels = width, height = monitor_raster(native, tuple(max(1, value // 8) for value in native))
        self.orientation = orientation
        self.photo = self.oriented_plate(photo)
        self.plate = self.preview_plate()
        self.overlays = ()
        self.flags = flags
        self.set_registration(source, record, registration, context_valid)
        self.launcher = launcher
        self.worker = self.composer = None
        self.worker_ready = self.reading_frame = False
        self.buffer = b""
        self.composer_buffer = bytearray()
        self.in_flight = self.pending = self.scene_key = self.presented_key = None
        self.composite = self.original = None
        self.source_available = True
        self.timer = QTimer(self, interval=80, singleShot=True)
        self.timer.timeout.connect(self.submit)

        self.setWindowTitle("固定机位 · 已登记照片遮挡")
        self.setWindowModality(Qt.NonModal)
        layout = QVBoxLayout(self)
        self.picture = PhotoCanvas()
        self.picture.setAccessibleName("固定机位下原照片与所监看物体")
        self.picture.set_frame(self.plate)
        layout.addWidget(self.picture, 1)
        self.resize_timer = QTimer(self, interval=160, singleShot=True)
        self.resize_timer.timeout.connect(self.resize_preview)
        self.mode = QComboBox()
        self.mode.setAccessibleName("深度遮挡对照模式")
        self.mode.addItem("修正后", "edited")
        self.mode.addItem("原深度", "original")
        self.mode.addItem("分屏对照：左原深度／右修正后", "split")
        self.mode.setEnabled(False)
        layout.addWidget(self.mode)
        self.divider = QSlider(Qt.Horizontal)
        self.divider.setAccessibleName("拖动原深度与修正深度的分界线")
        self.divider.setRange(0, width)
        self.divider.setValue(width // 2)
        self.divider.hide()
        layout.addWidget(self.divider)
        self.mode.currentIndexChanged.connect(self.show_comparison)
        self.divider.valueChanged.connect(self.show_comparison)
        self.mode.setVisible(self.compare_depth)
        self.status = QLabel("使用原摄影机位。可在工作区继续摆位。")
        self.status.setWordWrap(True)
        layout.addWidget(self.status)
        subjects = QToolButton()
        subjects.setText("监看物体")
        subjects.setToolTip("只改变这个窗口监看的物体；不改原照片、机位、深度参考或工作区选择。")
        menu = QMenu(subjects)
        self.replace_subjects = menu.addAction("改用工作区选中的可见物体")
        self.replace_subjects.triggered.connect(lambda: self.use_selection(add=False))
        self.add_subjects = menu.addAction("加入工作区选中的可见物体")
        self.add_subjects.triggered.connect(lambda: self.use_selection(add=True))
        subjects.setMenu(menu)
        subjects.setPopupMode(QToolButton.InstantPopup)
        layout.addWidget(subjects)
        self.capture_subjects_button = QPushButton("拍摄这些监看物体…")
        self.capture_subjects_button.setToolTip("按当前固定摄影机位拍摄本窗口中的可见物体，"
                                               "不采用工作区后来切换的选区。")
        self.capture_subjects_button.clicked.connect(self.capture_subjects)
        layout.addWidget(self.capture_subjects_button)
        self.move_into_frame = QPushButton("将监看物体移入画幅")
        self.move_into_frame.setToolTip("只沿照片平面平移此监看中的物体，保持它们的相对摆位、"
                                        "拍摄距离和原登记机位。可一次撤回。")
        self.move_into_frame.clicked.connect(self.return_subjects)
        layout.addWidget(self.move_into_frame)
        self.edit_shortcuts = []
        for action, callback in ((stage.undo_action, stage.undo), (stage.redo_action, stage.redo)):
            for keys in action.shortcuts():
                shortcut = QShortcut(keys, self)
                shortcut.activated.connect(callback)
                self.edit_shortcuts.append(shortcut)
        refresh = QPushButton("更新监看")
        refresh.clicked.connect(lambda: self.scene_changed(force=True))
        layout.addWidget(refresh)
        self.finished.connect(self.release)
        hints = layout.sizeHint()
        self.resize(max(hints.width(), width + layout.contentsMargins().left() + layout.contentsMargins().right()),
                    max(hints.height(), height + hints.height() - self.picture.minimumHeight()))

    def resizeEvent(self, event):
        super().resizeEvent(event)
        # Status lines may resize the canvas within a window; only a real
        # window resize should enqueue new sampling.
        if hasattr(self, "resize_timer"):
            self.resize_timer.start()

    def resize_preview(self):
        factor = self.picture.devicePixelRatioF()
        pixels = monitor_raster(self.native, (round(self.picture.width() * factor),
                                              round(self.picture.height() * factor)))
        if pixels is None or pixels == self.size_pixels or not self.context_valid():
            return
        # The canvas already scales the last completed frame. Restart only
        # the owned work after resizing settles; never relabel that old raster
        # as a response for the new sampling grid.
        fraction = self.divider.value() / self.size_pixels[0]
        self.stop_jobs()
        self.pending = self.in_flight = self.scene_key = self.presented_key = None
        self.size_pixels = pixels
        self.composer_args[-2:] = map(str, pixels)
        self.plate = self.preview_plate()
        self.overlays = ()
        self.composite = self.original = None
        with QSignalBlocker(self.divider):
            self.divider.setRange(0, pixels[0])
            self.divider.setValue(round(fraction * pixels[0]))
        self.scene_changed(force=True)

    def set_registration(self, source, record, registration, context_valid):
        self.registration, self.context_valid = registration, context_valid
        self.compare_depth = record is not None
        mode = "registered-occlusion-monitor-pair" if self.compare_depth else "registered-occlusion-monitor"
        self.composer_args = [*self.flags, mode, str(source), str(record or "-"), self.folder.path(),
                              str(registration["near"]["code"]), str(registration["far"]["code"]),
                              *map(str, self.size_pixels)]

    def replace_registration(self, source, record, registration, context_valid):
        self.stop_jobs()
        self.in_flight = self.pending = self.scene_key = self.presented_key = None
        self.overlays = ()
        self.composite = self.original = None
        self.source_available = True
        self.set_registration(source, record, registration, context_valid)
        self.mode.setVisible(self.compare_depth)
        self.mode.setEnabled(False)
        self.divider.hide()
        self.picture.set_frame(self.plate)

    def oriented_plate(self, photo):
        return photo.transformed(QTransform().rotate(90), Qt.SmoothTransformation) if self.orientation == 6 else photo

    def preview_plate(self):
        return self.photo.scaled(*self.size_pixels, Qt.IgnoreAspectRatio, Qt.SmoothTransformation)

    def refresh_photo_presentation(self, photo):
        if photo is None or not self.context_valid():
            return
        self.photo = self.oriented_plate(photo)
        self.plate = self.preview_plate()
        if not self.source_available:
            return  # A different display treatment does not verify the original.
        if self.composite is None:
            self.picture.set_frame(self.plate)
        else:
            self.draw_overlays()

    def draw_overlays(self):
        self.composite = over(self.plate, self.overlays[0]) if self.overlays else self.plate
        if self.compare_depth:
            self.original = over(self.plate, self.overlays[1]) if self.overlays else self.plate
        self.show_comparison()

    def scene_changed(self, *, force=False):
        if not self.context_valid():
            self.close()  # Never leave the old photo on screen as a new context's matte.
            return
        stage = self.stage
        objects = [stage.with_source_identity(item) for item in stage.render_objects(stage.visible_objects(self.ids))]
        # A dragged point lamp is a real camera-light edit, unlike the
        # temporary background-light audition in the editor.
        lamps = stage.lights.light_for_preview(include_audition=False)
        key = deepcopy((objects, lamps, stage.lights.studio_enabled,
                        stage.lights.environment.value))
        if key == self.scene_key and not force:
            return
        self.scene_key, self.pending = key, key
        if not objects:
            # Hiding the last subject is already a complete frame.
            self.submit()
            return
        if self.source_available:
            self.status.setText("正在更新固定机位；暂显示最近完成画面。" if self.composite is not None
                                else "正在渲染固定机位下的真实物体及照片遮挡…")
        if not self.timer.isActive():
            self.timer.start()

    def use_selection(self, *, add):
        stage = self.stage
        selected = {item["id"] for item in stage.visible_objects(stage.selected_ids())}
        if not selected:
            self.status.setText("工作区未选择可见物体，监看保持不变。")
            return
        subjects = self.ids | selected if add else selected
        if subjects == self.ids:
            self.status.setText("已在监看这些物体。")
            return
        self.ids = subjects
        self.scene_changed()

    def capture_subjects(self):
        if self.context_valid():
            self.stage.photo_capture.choose(subject_ids=self.ids)
        else:
            self.close()

    def return_subjects(self):
        stage = self.stage
        if not self.context_valid() or stage.import_batch is not None:
            return
        stage.viewport.finish_handle()
        stage.viewport.finish_anchor()
        stage.viewport.finish_camera()
        stage.flush_transform()
        before = stage.object_state()
        objects, primary = deepcopy(before)
        subjects = [item for item in objects if item["id"] in self.ids and not item.get("hidden")]
        if not subjects:
            self.status.setText("当前没有仍在场景中的监看物体。")
            return
        corners = []
        for item in subjects:
            proxy = stage.rows.get(item["id"], {}).get("proxy")
            if proxy is None:
                self.status.setText("请先载入监看中的原模型，再移入画幅。")
                return
            pivot, bounds = proxy["pivot"], proxy["bounds"]
            rotation = stage_orientation(item["rotationDegrees"])
            scale = item.get("uniformScale", 1.0)
            for point in product(bounds[:2], bounds[2:4], bounds[4:]):
                # Same scale-about-pivot as the renderer, in the solver's
                # double precision coordinates so a fit is a stable no-op.
                local = mat_vec(rotation, [(a - b) * scale for a, b in zip(point, pivot)])
                corners.append([a + b + c for a, b, c in zip(local, pivot, item["translationM"])])
        camera = self.registration["calibration"]["camera"]
        delta = photo_frame_translation(camera, *self.native, corners)
        if delta is None:
            self.status.setText("保持当前距离时，无法仅靠平移让这些物体的边界进入固定画幅。"
                                "请在工作区调整距离，或分别摆位。")
        elif not any(delta):
            self.status.setText("监看物体已经在画幅内。仍可能被照片中的实物遮挡。")
        else:
            for item in subjects:
                item["translationM"] = [a + b for a, b in zip(item["translationM"], delta)]
            selected = stage.selected_ids()
            stage.record("将监看物体移入原照片画幅", before, (objects, primary),
                         selections=(selected, selected))

    def start_worker(self):
        self.worker_ready = False
        self.buffer = b""
        worker = self.worker = QProcess(self)
        worker.readyReadStandardOutput.connect(lambda: self.worker_output(worker))

        def stopped(*_):
            if self.worker is worker:
                self.worker = None
                self.in_flight = None
                self.pending = None
                self.status.setText("固定机位渲染器停止。可点「更新监看」重试。")
            worker.deleteLater()

        worker.finished.connect(stopped)
        worker.errorOccurred.connect(lambda error: stopped() if error == QProcess.FailedToStart else None)
        start_stage_renderer(worker, self.stage.render_python)

    def present_empty_scene(self, key):
        self.presented_key = key
        self.overlays = ()
        if self.source_available:
            self.draw_overlays()
            self.status.setText("监看物体已全部隐藏或移除；显示原照片。")

    def submit(self):
        if self.pending is None:
            return
        if not self.context_valid():
            self.close()
            return
        if not self.pending[0]:
            key, self.pending = self.pending, None
            self.present_empty_scene(key)
            return
        if self.in_flight is not None:
            return
        if self.worker is None:
            self.start_worker()
        if not self.worker_ready:
            return
        objects, lights, studio, environment = self.in_flight = self.pending
        self.pending = None
        calibration = self.registration["calibration"]
        capture = {"ids": [item["id"] for item in objects], "folder": self.folder.path(),
                   "previewCalibration": calibration, "foregroundRange": True}
        # Sample four actual camera rays per monitor pixel in one render.
        # The old 1:1 capture gave the compositor the same ray four times;
        # thin silhouettes and their intersections with the photo blinked.
        # Never render the monitor at more than the native export resolution.
        samples = tuple(2 * value for value in self.size_pixels)
        if any(sample > native for sample, native in zip(samples, self.native)):
            samples = self.size_pixels
        request = {"objects": objects, "lights": lights, "studioLights": studio, "environmentLight": environment,
                   "camera": calibration["camera"], "aspect": self.native, "view": samples,
                   "capturePhotoActor": capture}
        self.worker.write((json.dumps(request) + "\n").encode())

    def worker_output(self, worker):
        if self.worker is not worker:
            return
        lines = (self.buffer + bytes(worker.readAllStandardOutput())).split(b"\n")
        self.buffer = lines.pop()
        for line in lines:
            try:
                response = json.loads(line)
                if response.get("ready"):
                    self.worker_ready = True
                    self.submit()
                elif response.get("photoCapture"):
                    self.compose()
                else:
                    raise ValueError(response.get("error", "渲染器未返回摄影颜色和首击深度。"))
            except (TypeError, ValueError) as error:
                self.failed(str(error))

    def compose(self):
        if self.composer is not None:
            self.composer.write(b"render\n")
            return
        self.reading_frame = False
        self.composer_buffer.clear()
        process = self.composer = QProcess(self)
        process.readyReadStandardOutput.connect(lambda: self.read_composer(process))

        def stopped(*_):
            if self.composer is process:
                self.composer = None
                error = bytes(process.readAllStandardError()).decode(errors="replace").strip()
                self.failed(error or "请重新构建支持连续固定机位监看的摄影伴侣。")
            process.deleteLater()

        process.finished.connect(stopped)
        process.errorOccurred.connect(lambda error: stopped() if error == QProcess.FailedToStart else None)
        process.start("setsid", [self.launcher, *self.composer_args, "--stream"])

    def read_composer(self, process):
        if self.composer is not process:
            return
        self.composer_buffer.extend(bytes(process.readAllStandardOutput()))
        width, height = self.size_pixels
        raster_bytes = width * height * 4
        frame_bytes = raster_bytes * (2 if self.compare_depth else 1)
        while True:
            if self.reading_frame:
                if len(self.composer_buffer) < frame_bytes:
                    return
                raw = self.composer_buffer[:frame_bytes]
                del self.composer_buffer[:frame_bytes]
                self.reading_frame = False
                self.publish_composite(raw, raster_bytes)
                return
            split = self.composer_buffer.find(b"\n")
            if split < 0:
                return
            line = self.composer_buffer[:split]
            del self.composer_buffer[:split + 1]
            if line == b"ready":
                process.write(b"render\n")
            elif line == b"frame":
                self.reading_frame = True
            elif line == b"source-unavailable":
                self.source_available = False
                self.overlays = ()
                self.composite = self.original = self.presented_key = None
                self.mode.setEnabled(False)
                self.divider.hide()
                self.picture.set_frame(None)
                self.failed("无法核对原照片；已隐藏旧照片与遮挡。恢复或重联同一原片后再更新。")
                return
            elif line.startswith(b"error "):
                self.failed(line[6:].decode(errors="replace"))
                return

    def publish_composite(self, raw, raster_bytes):
        if not self.context_valid():
            self.close()
            return
        was_available = self.source_available
        self.source_available = True
        completed, self.in_flight = self.in_flight, None
        if not self.scene_key[0]:
            # A response for a previously visible subject must not replace the plate.
            if not was_available:
                self.present_empty_scene(self.scene_key)
            return
        width, height = self.size_pixels
        self.overlays = tuple(QImage(bytes(raw[at:at + raster_bytes]), width, height, width * 4,
                                     QImage.Format_RGBA8888_Premultiplied).copy()
                              for at in range(0, len(raw), raster_bytes))
        if self.compare_depth:
            self.mode.setEnabled(True)
        self.draw_overlays()
        self.presented_key = completed
        if self.pending is None:
            self.status.setText("已更新 · 使用原摄影机位，无损保留原深度。仅为 SDR 构图预览。")
        self.submit()

    def show_comparison(self):
        if self.composite is None:
            return
        image = self.composite
        if self.original is not None:
            mode = self.mode.currentData()
            self.divider.setVisible(mode == "split")
            if mode == "original":
                image = self.original
            elif mode == "split":
                x = self.divider.value()
                if x == image.width():
                    image = self.original
                elif x > 0:
                    image = image.copy()
                    region = QRect(0, 0, x, image.height())
                    painter = QPainter(image)
                    painter.drawImage(region, self.original, region)
                    painter.setPen(QColor("#E8E8E8"))
                    painter.drawLine(x, 0, x, image.height())
                    painter.end()
        self.picture.set_frame(image)

    def failed(self, detail):
        self.in_flight = None
        self.status.setText(f"未更新固定机位：{detail}")
        self.submit()

    def stop_jobs(self):
        self.timer.stop()
        for process in (self.worker, self.composer):
            if process is not None:
                process.blockSignals(True)
                if process.state() != QProcess.NotRunning:
                    stop_stage_worker(process)
                    process.waitForFinished()
                process.deleteLater()
        self.worker = self.composer = None

    def release(self):
        self.resize_timer.stop()
        self.stop_jobs()
        self.folder.remove()
