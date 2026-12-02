"""Manual photo-space registration and HDR export of original geometry."""
from copy import deepcopy
from dataclasses import dataclass
import json
import os
import subprocess
import sys
from pathlib import Path

from PyQt5.QtCore import QObject, QProcess, QSignalBlocker, QTemporaryDir, QTimer, Qt, QUrl
from PyQt5.QtGui import QDesktopServices, QImage, QPainter, QPixmap, QTransform
from PyQt5.QtWidgets import (QComboBox, QDialog, QDialogButtonBox, QFileDialog, QFormLayout,
                             QHBoxLayout, QLabel, QProgressDialog, QPushButton, QSpinBox, QWidget)

from stage_depth_export import HEICOptions, stop_photo_process
from stage_camera import REFERENCE_GATE_MM, photo_horizontal_gate
from stage_capture_metadata import capture_environment, capture_jpeg_destination, capture_png_destination, new_heic_destination, raster_quality_field
from stage_portable import publish_folder
from stage_jpeg_exif import available as exif_available
from stage_photo_monitor import PhotoMonitor
from stage_photo_reference import PhotoReferenceGrid, ReferencePhoto, RegisteredFocusPicker
from stage_lens import focus_settings
from stage_worker import stop_stage_worker
from stage_raster_png import separate_raster_jobs, unoccupied_raster



@dataclass(frozen=True)
class RegisteredDelivery:
    label: str
    paths: tuple[Path, ...]


def publish_registered_file(output, destination):
    # An occupied name may have appeared while the exposure was encoding.
    # Keep both files just as separate stage exports do; never re-render.
    candidate = destination
    while True:
        try:
            os.link(output, candidate)
            return candidate
        except FileExistsError:
            candidate = unoccupied_raster(destination)

def depth_registration(item):
    depth = item.get("depthEdit")
    return (depth.get("registration") if depth else item.get("originalDepthRegistration")) or {}


def matching_registration(item, orientation):
    depth = item.get("depthEdit")
    saved = depth_registration(item)
    if (saved.get("photoSHA256"), saved.get("depthRecordSHA256"), saved.get("orientation")) == (
            item["sourceSHA256"], depth["sourceSHA256"] if depth else None, orientation):
        return saved
    return {}


def saved_references(item, orientation):
    saved = matching_registration(item, orientation)
    return {key: saved[key] for key in ("near", "far") if saved.get(key) is not None}


def complete_registration(saved):
    return (bool(saved.get("calibration") and saved.get("near") and saved.get("far"))
            and saved["near"]["code"] > saved["far"]["code"])


def photo_camera(view, size, equivalent_focal_mm):
    # EXIF gives a rounded 35 mm equivalent, not principal point, calibrated
    # distortion or extrinsic pose. Keep the chosen virtual camera pose.
    target_horizontal_gate = photo_horizontal_gate(size, size)
    camera = dict(view)
    if equivalent_focal_mm is not None:
        camera.update(focalLengthMM=equivalent_focal_mm * REFERENCE_GATE_MM / target_horizontal_gate, zoom=1)
    # The registered camera already encodes its own fixed photo gate. Do not
    # also inherit the editable camera's format-dependent EXIF crop.
    camera.pop("exifPhotoPixels", None)
    # Original-photo registration still uses the oriented photo's axes.
    # Independent creative roll only affects ordinary scene photography.
    camera.pop("rollDegrees", None)
    return camera


class RegistrationOptions(QDialog):
    def __init__(self, stage, photo, folder, capture, orientation, *, heic_available=False,
                 depth_inputs=None, saved=None, preview_tool=None, fixed=False, subjects=1, focal_mm=None):
        super().__init__(stage)
        self.reference_only = folder is None
        self.setWindowTitle("调整已登记照片的近远参考" if self.reference_only else
                            f"在原照片画幅中摆放 {subjects} 件所选物体" if subjects > 1
                            else "在原照片画幅中摆放所选物体")
        self.encoding = "png"
        self.foreground_only = capture.get("foregroundDepthRange") is not None
        self.reference = None
        self.anchor_samples = dict(saved or {})
        self.target = "far" if "near" in self.anchor_samples and "far" not in self.anchor_samples else "near"
        self.preview_tool = preview_tool
        self.preview_inputs = (depth_inputs[1], depth_inputs[2] or "-", folder) if depth_inputs and not self.reference_only else None
        self.preview_job = None
        self.preview_result = self.preview_failed = None
        self.preview_error = ""
        self.preview_timer = QTimer(self, singleShot=True, interval=120)
        self.preview_timer.timeout.connect(self.start_depth_preview)
        self.finished.connect(self.close_depth_preview)
        form = QFormLayout(self)
        if orientation == 6:
            photo = photo.transformed(QTransform().rotate(90), Qt.SmoothTransformation)
        plate = photo.scaled(425, 365, Qt.KeepAspectRatio, Qt.SmoothTransformation)
        self.clean_plate = plate.copy()
        self.clean_photo = QPixmap.fromImage(self.clean_plate)
        if not self.reference_only:
            origin = Path(folder) / "model.rgba"
            width, height = capture["width"], capture["height"]
            raster = QImage(origin.read_bytes(), width, height, width*4, QImage.Format_RGBA8888_Premultiplied)
            view = raster.scaled(plate.width(), plate.height(), Qt.IgnoreAspectRatio, Qt.SmoothTransformation)
            self.position_overlay = self.overlay_pixmap(view)
        self.picture = ReferencePhoto(self.clean_photo if self.reference_only else self.position_overlay)
        self.picture.sampled.connect(self.take_sample)
        form.addRow(self.picture)
        if not self.reference_only:
            self.preview_mode = QComboBox()
            self.preview_mode.addItem("放置示意（无遮挡）", "position")
            self.preview_mode.addItem("只看原照片", "photo")
            if self.preview_tool and self.preview_inputs:
                self.preview_mode.addItem("按照片深度看遮挡", "depth")
            form.addRow("预览", self.preview_mode)
            self.preview_note = QLabel()
            self.preview_note.setWordWrap(True)
            form.addRow(self.preview_note)
        lens_note = (f"根据原照片 EXIF {focal_mm:g} mm 等效焦距取景。" if focal_mm is not None else
                     "原照片缺少等效焦距，沿用当前取景。")
        note = QLabel(lens_note + "实际位置和方向由虚拟台架决定。\n"
                      "在照片上选两个对应的景深位置；这里是相对视差，不是实际距离。"
                      "保留参考或导出会记在当前场景；取消不保存。"
                      "只加入本次物体，不叠加记录引用的旧投影。")
        if self.reference_only:
            note.setText("在原照片上点取新的近端和远端。保留现有机位及参考距离，只更新两点的照片视差。"
                         "取消不修改场景，也不用重新拍摄。")
        elif fixed:
            review = "请为缺少的参考重新点取当前照片视差。\n" if len(self.anchor_samples) < 2 else ""
            note.setText("使用已保存的摄影机位和近远参考距离，不随物体或编辑视角重新缩放。\n"
                         + review + note.text())
        else:
            distance_note = ("半透明物体仅用整个物体的前后距离边界，不把它当逐像素首击。"
                             if self.foreground_only else "用所选物体的实际首击距离建立摄影参考。")
            note.setText("本次从主编辑视口取方向和位置。" + distance_note + "\n" + note.text())
        if self.foreground_only:
            note.setText(note.text() + "\n此物体有实际半透明颜色，但没有可用于普通登记成片的逐像素首击。"
                         "如能确认与照片的前后，可输出透明物体层或 SDR JPEG；没有可用于带深度 HDR 或分层 PSD 的逐像素首击。")
        if depth_inputs and depth_inputs[2] is None:
            note.setText(note.text() + "\n使用原照片自带深度，不生成修正文件。")
        note.setWordWrap(True)
        form.addRow(note)
        self.pick_hint = QLabel("等待照片深度，可先手动填写。")
        self.pick_hint.setWordWrap(True)
        form.addRow(self.pick_hint)
        self.near, self.far = QSpinBox(), QSpinBox()
        self.pick_buttons, self.depth_text = {}, {}
        for key, field, headline in (("near", self.near, "近端"), ("far", self.far, "远端")):
            field.setRange(-1, 255)
            field.setSpecialValueText("请取样")
            field.setValue(-1)
            controls = QWidget()
            row = QHBoxLayout(controls)
            row.setContentsMargins(0, 0, 0, 0)
            pick = QPushButton("点选" + headline)
            pick.setEnabled(False)
            pick.clicked.connect(lambda _, which=key: self.choose_target(which))
            self.pick_buttons[key] = pick
            readout = QLabel()
            self.depth_text[key] = readout
            row.addWidget(pick)
            row.addWidget(field)
            row.addWidget(readout, 1)
            distance = capture["nearest" if key == "near" else "farthest"] * 1000
            form.addRow(f"{'距离边界' if self.foreground_only else '参考'}{headline} {distance:.1f} mm", controls)
            field.valueChanged.connect(lambda _, which=key: self.manual_code(which))
        self.fields = {"near": self.near, "far": self.far}
        for key, sample in self.anchor_samples.items():
            with QSignalBlocker(self.fields[key]):
                self.fields[key].setValue(sample["code"])
            self.describe_sample(key)
        edit = QWidget()
        actions = QHBoxLayout(edit)
        actions.setContentsMargins(0, 0, 0, 0)
        self.keep = QPushButton("保留参考并返回")
        self.keep.setAutoDefault(False)
        self.keep.clicked.connect(self.keep_references)
        self.clear = QPushButton("清除参考")
        self.clear.setAutoDefault(False)
        self.clear.clicked.connect(self.clear_references)
        actions.addWidget(self.keep)
        actions.addWidget(self.clear)
        actions.addStretch(1)
        form.addRow(edit)
        if self.reference_only:
            buttons = QDialogButtonBox(QDialogButtonBox.Cancel)
            buttons.rejected.connect(self.reject)
            form.addRow(buttons)
        else:
            buttons = QDialogButtonBox(QDialogButtonBox.Save | QDialogButtonBox.Cancel)
            self.save = buttons.button(QDialogButtonBox.Save)
            self.save.setText("导出 HDR PNG…")
            self.heic = buttons.addButton("导出 HEIC（保留深度）…", QDialogButtonBox.ActionRole)
            self.heic.setVisible(heic_available)
            self.heic.clicked.connect(self.choose_heic)
            self.jpeg = buttons.addButton("导出 SDR JPEG…", QDialogButtonBox.ActionRole)
            self.jpeg.clicked.connect(self.choose_jpeg)
            self.pair = QPushButton("同时导出 HEIC + JPEG…")
            self.pair.setAutoDefault(False)
            form.addRow(self.pair)
            self.pair.setVisible(heic_available)
            self.pair.setToolTip("只拍一次，输出保有深度的 HDR HEIC 和同一摆位的 SDR JPEG。")
            self.pair.clicked.connect(self.choose_pair)
            self.foreground = buttons.addButton("导出透明物体 PNG…", QDialogButtonBox.ActionRole)
            self.foreground.setToolTip("只写入所选物体在原照片深度中实际可见的颜色和透明度。")
            self.foreground.clicked.connect(self.choose_foreground)
            self.psd = buttons.addButton("导出分层 PSD…", QDialogButtonBox.ActionRole)
            self.psd.setToolTip("按这次机位和近远参考，用原照片深度给各物体保留可编辑遮挡蒙版。")
            self.psd.clicked.connect(self.choose_psd)
            buttons.accepted.connect(self.accept)
            buttons.rejected.connect(self.reject)
            form.addRow(buttons)
            self.preview_mode.currentIndexChanged.connect(self.refresh_depth_preview)
        self.update_save()
        if depth_inputs and depth_inputs[0]:
            self.reference = PhotoReferenceGrid(self, *depth_inputs, orientation)
            self.reference.ready.connect(self.grid_ready)
            self.reference.unavailable.connect(self.no_grid)
            self.finished.connect(self.reference.close)
            self.reference.load()
        else:
            self.no_grid()

    def overlay_pixmap(self, overlay):
        plate = self.clean_plate.copy()
        painter = QPainter(plate)
        painter.drawImage(0, 0, overlay)
        painter.end()
        return QPixmap.fromImage(plate)

    def requested_depth_preview(self):
        if self.preview_mode.currentData() != "depth" or self.far.value() < 0 or self.near.value() <= self.far.value():
            return None
        return self.near.value(), self.far.value()

    def refresh_depth_preview(self):
        self.preview_timer.stop()
        mode = self.preview_mode.currentData()
        choice = self.requested_depth_preview()
        codes = self.near.value(), self.far.value()
        impossible = (self.foreground_only and codes == self.preview_failed and "交错" in self.preview_error)
        self.foreground.setEnabled(codes[0] > codes[1] >= 0 and not impossible)
        self.jpeg.setEnabled(codes[0] > codes[1] >= 0 and not impossible)
        if mode == "photo":
            self.picture.setPixmap(self.clean_photo)
            self.preview_note.clear()
        elif choice and self.preview_result and choice == self.preview_result[0]:
            self.picture.setPixmap(self.preview_result[1])
            self.preview_note.setText("这一位置的透明层顺序可确认；交错不明的位置不会假装可预览。"
                                      if self.foreground_only else
                                      "预览按实际深度判断遮挡。这里只用于构图，HDR 色彩及分辨率以成片为准。")
        else:
            self.picture.setPixmap(self.position_overlay)
            if mode != "depth":
                self.preview_note.clear()
            elif choice is None:
                self.preview_note.setText("选定近、远参考后显示照片遮挡；当前只显示放置位置。")
            elif self.preview_failed and choice == self.preview_failed:
                self.preview_note.setText(self.preview_error or "当前无法读取遮挡预览，仍可使用放置示意。")
            else:
                self.preview_note.setText("正在计算照片遮挡；当前只显示放置位置。")
                self.preview_timer.start()

    def start_depth_preview(self):
        choice = self.requested_depth_preview()
        if not choice or self.preview_job is not None:
            return
        command, flags = self.preview_tool
        width, height = self.clean_plate.width(), self.clean_plate.height()
        process = self.preview_job = QProcess(self)

        def finish(code, status):
            if self.preview_job is not process:
                return
            self.preview_job = None
            rgba = bytes(process.readAllStandardOutput())
            detail = bytes(process.readAllStandardError()).decode(errors="replace").strip()
            process.deleteLater()
            if code == 0 and status == QProcess.NormalExit and len(rgba) == width * height * 4:
                overlay = QImage(rgba, width, height, width * 4, QImage.Format_RGBA8888_Premultiplied)
                self.preview_result = choice, self.overlay_pixmap(overlay)
                self.preview_failed = None
            else:
                self.preview_failed = choice
                self.preview_error = detail if self.foreground_only else ""
            self.refresh_depth_preview()

        process.finished.connect(finish)
        process.errorOccurred.connect(lambda error: finish(1, QProcess.CrashExit)
                                      if error == QProcess.FailedToStart else None)
        process.start(command, [*flags, "registered-occlusion-preview",
                                *map(str, (*self.preview_inputs, *choice, width, height))])

    def close_depth_preview(self):
        self.preview_timer.stop()
        if self.preview_job is not None:
            process, self.preview_job = self.preview_job, None
            process.kill()
            process.waitForFinished()
            process.deleteLater()

    def no_grid(self):
        self.pick_hint.setText("当前无法读取照片视差；可手填近、远相对视差。")

    def grid_ready(self, shape):
        if self.picture.grid_size is None:
            self.picture.set_grid(shape)
            for button in self.pick_buttons.values():
                button.setEnabled(True)
            self.choose_target(self.target)
        for key, sample in self.anchor_samples.items():
            if "x" in sample and "y" in sample:
                x, y = sample["x"], sample["y"]
                if 0 <= x < shape[0] and 0 <= y < shape[1]:
                    self.picture.marks[key] = (x, y)
                    if "originalCode" not in sample:
                        self.show_sample(key)
        self.picture.update()

    def keep_references(self):
        self.encoding = "references"
        self.accept()

    def clear_references(self):
        for field in self.fields.values():
            field.setValue(-1)
        self.choose_target("near")

    def choose_target(self, key):
        self.target = key
        self.pick_hint.setText("在照片上点击近处参考点。" if key == "near" else "在照片上点击远处参考点。")

    def manual_code(self, key):
        self.picture.marks.pop(key, None)
        value = self.fields[key].value()
        if value < 0:
            self.anchor_samples.pop(key, None)
        else:
            self.anchor_samples[key] = {"code": value}
        self.describe_sample(key)
        self.picture.update()
        self.update_save()

    def take_sample(self, x, y):
        key = self.target
        self.picture.marks[key] = (x, y)
        value = self.show_sample(key)
        field = self.fields[key]
        with QSignalBlocker(field):
            field.setValue(value)
        self.picture.update()
        self.update_save()
        if key == "near" and "far" not in self.picture.marks and self.far.value() < 0:
            self.choose_target("far")

    def show_sample(self, key):
        x, y = self.picture.marks[key]
        original, value = self.reference.sample(x, y)
        self.anchor_samples[key] = {"x": x, "y": y, "code": value}
        if original is not None:
            self.anchor_samples[key]["originalCode"] = original
        self.describe_sample(key)
        return value

    def describe_sample(self, key):
        sample = self.anchor_samples.get(key) or {}
        if "x" not in sample or "y" not in sample:
            self.depth_text[key].clear()
            return
        x, y, value = sample["x"], sample["y"], sample["code"]
        original = sample.get("originalCode")
        if original is None:
            status = "原值暂不可读" if self.reference and self.reference.original_missing else "查原值"
            text = f"当前 {value} · {status}"
        elif original != value:
            text = f"原 {original} → 当前 {value}"
        else:
            text = f"{value}，未修"
        self.depth_text[key].setText(f"({x}, {y}) · {text}")

    def choose_heic(self):
        self.encoding = "heic"
        self.accept()

    def choose_jpeg(self):
        self.encoding = "jpeg"
        self.accept()

    def choose_pair(self):
        self.encoding = "pair"
        self.accept()

    def choose_foreground(self):
        self.encoding = "foreground"
        self.accept()

    def choose_psd(self):
        self.encoding = "psd"
        self.accept()

    def update_save(self):
        if self.reference_only:
            return
        ready = self.far.value() >= 0 and self.near.value() > self.far.value()
        layered = ready and not self.foreground_only
        self.save.setEnabled(layered)
        self.heic.setEnabled(layered)
        self.pair.setEnabled(layered and not self.pair.isHidden())
        self.psd.setEnabled(layered and not self.parent().psd.busy)
        self.refresh_depth_preview()


class StagePhotoCapture(QObject):
    def __init__(self, stage):
        super().__init__(stage)
        self.stage = stage
        self.capturing = self.capture_process = self.capture_progress = self.job = self.monitor = None
        self.export_progress = self.export_cleanup = None
        self.verified_photo = None
        self.foreground_batch = None
        self.last_delivery = None

    def add_menu(self, menu):
        self.action = menu.addAction("拍摄所选物体到原照片…", self.choose)
        self.delivery_menu = menu.addMenu("最近登记成片")
        self.set_last_delivery(None)
        self.monitor_action = menu.addAction("监看所选物体的已登记照片机位…", self.choose_monitor)
        self.monitor_action.setToolTip("用已保留的摄影近远参考显示真实照片遮挡；不改编辑镜头，可继续摆位。")
        self.psd_action = menu.addAction("按已登记视角导出所选物体分层 PSD…", self.choose_psd)
        self.psd_action.setToolTip("先在「拍摄所选物体到原照片」中保留摄影近远参考。"
                                   "以原照片深度遮挡不透明物体，分别写入物体、蒙版和深度。")
        self.edit_reference_action = menu.addAction("调整已登记照片的近远参考…", self.edit_references)
        self.edit_reference_action.setToolTip("在同一原照片上重取近远参考，不重拍物体，不改变机位。")
        self.recalibrate = menu.addAction("用当前视角重新登记摄影参考…", lambda: self.choose(reset=True))
        self.recalibrate.setToolTip("采用主编辑视口的方向和位置，以及所选物体的近远距离。"
                                    "不替换普通摄影机位；取消后仍使用旧摄影参考。")
        self.pick_focus_action = menu.addAction("从已登记照片取焦…", self.choose_photo_focus)
        self.pick_focus_action.setToolTip("按实际照片深度为普通摄影取清晰范围，并采用原登记机位。"
                                          "保留现有光圈与其他焦外参数，可撤回。")
        menu.aboutToShow.connect(self.describe)


    def set_last_delivery(self, delivery):
        self.last_delivery = delivery
        menu = self.delivery_menu
        menu.clear()
        menu.menuAction().setEnabled(delivery is not None)
        menu.menuAction().setToolTip(delivery.label if delivery else "这次打开后，当前场景还没有成功导出的登记成片。")
        if delivery is None:
            return

        def open_output(path, *, directory=False):
            if not path.is_file():
                self.stage.report(f"成片已移动或删除：{path}")
                return
            target = path.parent if directory else path
            if not QDesktopServices.openUrl(QUrl.fromLocalFile(str(target))):
                self.stage.report(f"无法打开：{target}")

        for path in delivery.paths:
            action = menu.addAction("打开 " + path.name.replace("&", "&&"),
                                    lambda checked=False, p=path: open_output(p))
            action.setToolTip(str(path))
        folder = menu.addAction("打开成片所在文件夹", lambda: open_output(delivery.paths[0], directory=True))
        folder.setToolTip(str(delivery.paths[0].parent))

    def remember_delivery(self, owner, label, *paths):
        if owner is self.stage.raster_document:
            self.set_last_delivery(RegisteredDelivery(label, paths))

    def describe(self):
        current = self.stage.background.depth.current() or {}
        selected = self.stage.selected_ids()
        photo_available = (bool(current and self.stage.background.depth.configured_tool("BB_REGISTERED_PHOTO_EXPORT")[0])
                           and not self.stage.background.depth.missing_record()
                           and not (self.capturing or self.job or self.foreground_batch))
        available = photo_available and bool(selected)
        self.edit_reference_action.setEnabled(
            photo_available and bool(self.stage.background.image and depth_registration(current).get("calibration")))
        self.action.setEnabled(available)
        self.recalibrate.setEnabled(available and bool(depth_registration(current).get("calibration")))
        registered = complete_registration(depth_registration(current))
        self.pick_focus_action.setEnabled(photo_available and registered
                                         and bool(self.stage.background.depth.command("BB_DEPTH_WORKER")))
        self.monitor_action.setEnabled(available and registered)
        self.psd_action.setEnabled(available and not self.stage.psd.busy and registered)
        if self.monitor is not None:
            self.monitor.capture_subjects_button.setEnabled(photo_available and registered)

    def choose_photo_focus(self):
        stage, link = self.stage, self.stage.background.depth
        item = link.current()
        if item is None or self.capturing or self.job or self.foreground_batch:
            return
        try:
            source, record, orientation, size, registration, unchanged = self.monitor_inputs(item)
            worker = link.command("BB_DEPTH_WORKER")
            if not worker:
                raise ValueError("请先启用已构建的照片深度工具。")
            camera = deepcopy(registration["calibration"]["camera"])
            _, optics = focus_settings(stage.camera)
            optics = deepcopy(optics)
            picker = RegisteredFocusPicker(stage, stage.background.hdr.image(), size, (worker, source, record),
                                           orientation, registration, optics.get("fieldCurvature", 0))
            if not picker.exec():
                return
            if not unchanged():
                raise ValueError("照片或关联深度在点选期间已切换；普通摄影未改。")
            link.verify_capture_inputs(item, source, record)
            near, far = picker.focus_values()
            camera["focusRange"] = {**optics, "enabled": True, "nearM": near, "farM": far}
            w, h = stage.framing.resolution()
            output = None if size[0]*h == size[1]*w else {"framePixels": size}
            stage.recall_camera("按已登记照片取焦", camera, output_framing=output)
            stage.report("已将照片取焦应用到普通摄影；可撤回。登记机位、参考和 HDR 成片不受影响。")
        except (OSError, ValueError, KeyError) as error:
            stage.report(f"未应用照片取焦：{error}")

    def edit_references(self):
        link = self.stage.background.depth
        item = link.current()
        if item is None or self.capturing or self.job or self.stage.background.image is None:
            return
        try:
            source, record, direction, _, _ = self.verified_geometry(item, pin=True)
            calibration = matching_registration(item, direction).get("calibration")
            if not calibration:
                raise ValueError("请先建立原照片的摄影机位与近远参考。")
            distances = {"nearest": calibration["nearestM"], "farthest": calibration["farthestM"]}
            depth_inputs = link.command("BB_DEPTH_WORKER"), source, record
            options = RegistrationOptions(self.stage, self.stage.background.hdr.image(), None, distances, direction,
                                          depth_inputs=depth_inputs, saved=saved_references(item, direction),
                                          fixed=True)
            if options.exec():
                self.store_references(item, direction, options.anchor_samples, calibration)
        except (OSError, ValueError, KeyError) as error:
            self.stage.report(f"未更新照片近远参考：{error}")

    def close_monitor(self):
        if self.monitor is not None:
            self.monitor.close()

    def verified_geometry(self, item, *, pin=False):
        link = self.stage.background.depth
        source, record = link.verified_paths(item, pin=pin)
        launcher, flags = link.configured_tool("BB_REGISTERED_PHOTO_EXPORT")
        if not launcher:
            raise ValueError("请先启用已构建的摄影伴侣。")
        key = (item["sourceSHA256"], (item.get("depthEdit") or {}).get("sourceSHA256"), launcher, *flags)
        if self.verified_photo is None or self.verified_photo[0] != key:
            result = subprocess.run([launcher, *flags, "registered-photo-info", str(source), key[0],
                                     str(record) if record else "-"], capture_output=True)
            if result.returncode:
                detail = result.stderr.decode(errors="replace").strip()
                raise ValueError(detail or "未能核实原照片和关联视差。")
            self.verified_photo = (key, json.loads(result.stdout))
        meta = self.verified_photo[1]
        return source, record, meta["orientation"], (meta["width"], meta["height"]), meta.get("equivalentFocalLengthMM")

    def fixed_light_view(self):
        # Only reuse an actual registration; ordinary/backdrop-only photos
        # retain the existing editable camera reference.
        item = self.stage.background.depth.current()
        if not item or not depth_registration(item).get("calibration"):
            return None
        try:
            _, _, orientation, size, _ = self.verified_geometry(item)
            registration = matching_registration(item, orientation)
            if complete_registration(registration):
                return orientation, size, registration["calibration"]["camera"]
        except (OSError, ValueError, KeyError):
            pass  # It's still possible to pick lighting in the ordinary frame.
        return None

    def monitor_inputs(self, item):
        link = self.stage.background.depth
        source, record, orientation, size, _ = self.verified_geometry(item, pin=True)
        saved = deepcopy(matching_registration(item, orientation))
        if not complete_registration(saved):
            raise ValueError("请先保留该照片和深度版本的摄影近远参考。")

        def context(reference):
            if reference:
                return (reference["asset"], (reference.get("depthEdit") or {}).get("asset"),
                        matching_registration(reference, orientation))

        expected = context(item)
        def valid():
            return context(link.current()) == expected
        return source, record, orientation, size, saved, valid

    def update_monitor(self):
        if (monitor := self.monitor) is None:
            return
        if not monitor.context_valid():
            item = self.stage.background.depth.current()
            saved = matching_registration(item, monitor.orientation) if item else {}
            if (not complete_registration(saved) or saved["photoSHA256"] != monitor.registration["photoSHA256"]
                    or saved["calibration"] != monitor.registration["calibration"]):
                monitor.close()
                return
            try:
                source, record, orientation, size, saved, valid = self.monitor_inputs(item)
            except (OSError, ValueError, KeyError):
                monitor.close()
                return
            if orientation != monitor.orientation:
                monitor.close()
                return
            monitor.replace_registration(source, record, saved, valid)
        monitor.scene_changed()

    def choose_monitor(self):
        stage = self.stage
        link = stage.background.depth
        item = link.current()
        ids = stage.selected_ids()
        if not ids or item is None:
            return
        if not stage.visible_objects(ids):
            stage.report("请先显示所选物体，再开启固定机位监看。")
            return
        try:
            launcher, flags = link.configured_tool("BB_REGISTERED_PHOTO_EXPORT")
            if not launcher:
                raise ValueError("请先启用已构建的摄影伴侣。")
            source, record, orientation, size, saved, valid_context = self.monitor_inputs(item)

            self.close_monitor()
            monitor = self.monitor = PhotoMonitor(stage, ids, size, orientation, stage.background.hdr.image(),
                                                  source, record, saved, launcher, flags, valid_context)
            monitor.setAttribute(Qt.WA_DeleteOnClose)
            monitor.finished.connect(lambda _: setattr(self, "monitor", None))
            monitor.show()
            monitor.scene_changed()
        except (OSError, ValueError, KeyError) as error:
            stage.report(f"无法打开固定机位监看：{error}")

    def choose_psd(self):
        stage = self.stage
        link = stage.background.depth
        item = link.current()
        selected = stage.selected_ids()
        if not item or not selected or stage.psd.busy:
            return
        ids = [entry["id"] for entry in stage.visible_objects(selected)]
        if not ids:
            stage.report("请先显示所选物体，再导出登记分层 PSD。")
            return
        try:
            launcher, flags = link.configured_tool("BB_REGISTERED_PHOTO_EXPORT")
            if not launcher:
                raise ValueError("需要启用已构建的摄影伴侣。")
            source, record, direction, size, _ = self.verified_geometry(item, pin=True)
            registration = matching_registration(item, direction)
            if not complete_registration(registration):
                raise ValueError("请先补齐并保留该照片和深度版本的摄影近远参考。")
            stage.psd.choose(object_ids=ids, name=stage.background.photo_destination(item, "-registered").name,
                             registration=(launcher, flags, source, record, size, registration))
        except (OSError, ValueError, KeyError) as error:
            stage.report(f"未导出登记分层 PSD：{error}")

    def choose(self, *, reset=False, subject_ids=None):
        link = self.stage.background.depth
        item = link.current()
        included = self.stage.selected_ids() if subject_ids is None else subject_ids
        if not item or not included or self.capturing or self.job or self.foreground_batch:
            return
        selected = [entry["id"] for entry in self.stage.visible_objects(included)]
        if not selected:
            self.stage.report("请先显示所选物体，再拍摄到原照片。")
            return
        launcher, arguments = link.configured_tool("BB_REGISTERED_PHOTO_EXPORT")
        if not launcher:
            self.stage.report("未安装登记摄影伴侣；原照片导出仍可用。")
            return
        try:
            source, record, direction, size, focal_mm = self.verified_geometry(item, pin=True)
            folder = QTemporaryDir()
            if not folder.isValid():
                raise ValueError("无法写入摄影临时目录。")
            view = self.stage.export_view()
            calibration = None if reset else matching_registration(item, direction).get("calibration")
            # The ordinary export view uses the saved photography camera.
            # A new registration explicitly starts from the main editing view,
            # even when an independent composition monitor is open.
            camera = calibration["camera"] if calibration else photo_camera(self.stage.editing_camera, size, focal_mm)
            view.update(view=list(size), aspect=list(size), camera=deepcopy(camera),
                        capturePhotoActor={"ids": selected, "folder": folder.path(),
                                           "foregroundRange": True},
                        psdLayerNames={item["id"]: item["displayName"] for item in self.stage.objects
                                       if item["id"] in selected and item.get("displayName")})
            intent = (view, folder, item, source, record, direction, self.stage.background.image,
                      launcher, arguments, calibration, focal_mm)
            self.start_capture(intent)
            self.stage.report(f"正在以原照片画幅捕捉 {len(selected)} 件物体和可用深度；仍可编辑场景。")
        except (OSError, ValueError, KeyError, AttributeError) as error:
            self.stage.report(f"未捕捉摄影物体：{error}")

    def add_foreground_exports(self, menu, subjects):
        item = self.stage.background.depth.current()
        if not item or not complete_registration(depth_registration(item)) or not subjects:
            return
        if not self.stage.background.depth.configured_tool("BB_REGISTERED_PHOTO_EXPORT")[0]:
            return
        submenu = menu.addMenu("按已登记原照片深度导出透明 PNG")
        submenu.setEnabled(not (self.capturing or self.job or self.foreground_batch))
        submenu.setToolTipsVisible(True)
        for caption, trim in (("原照片整画幅", False), ("裁到可见内容", True)):
            label = f"逐件导出 {len(subjects)} 个 PNG" if len(subjects) > 1 else "导出物体 PNG"
            action = submenu.addAction(f"{label} · {caption}…")
            action.setToolTip("每件独立应用同一原照片的深度遮挡，不写入其他物体、原照片或 EXIF。")
            action.triggered.connect(lambda _, crop=trim: self.choose_foreground_batch(subjects, crop))

    def choose_foreground_batch(self, subjects, trim):
        if self.capturing or self.job or self.foreground_batch:
            return
        stage, link = self.stage, self.stage.background.depth
        item = link.current()
        if item is None:
            return
        try:
            launcher, flags = link.configured_tool("BB_REGISTERED_PHOTO_EXPORT")
            source, record, direction, size, focal_mm = self.verified_geometry(item, pin=True)
            saved = matching_registration(item, direction)
            if not launcher or not complete_registration(saved):
                raise ValueError("请先保存当前照片和深度版本的摄影近远参考。")
            stage.finish_for_view_change()
            view = stage.export_view()
            visible_ids = {obj["id"] for obj in view["objects"]}
            subjects = [(key, name) for key, name in subjects if key in visible_ids]
            if not subjects:
                return
            start = str(stage.path.parent) if stage.path else ""
            compression, remember = stage.png_compression(), None
            if len(subjects) == 1:
                key, name = subjects[0]
                dest, options = capture_png_destination(
                    stage, "保存按原照片深度遮挡的透明 PNG",
                    str(Path(start) / f"{name}.png"), confirm_overwrite=False, foreground=True, new_name=True,
                    fixed_crop=trim)
                if not dest:
                    return
                compression, remember = options.compression, options.remember
                jobs = [(Path(dest).absolute(), key)]
            else:
                prefix = "裁到照片中可见内容" if trim else "原照片整画幅"
                directory = QFileDialog.getExistingDirectory(stage, f"逐件导出透明 PNG · {prefix}", start,
                    QFileDialog.ShowDirsOnly | QFileDialog.DontUseNativeDialog)
                if not directory:
                    return
                jobs = separate_raster_jobs([(Path(directory) / f"{name}.png", key) for key, name in subjects])
            calibration = saved["calibration"]
            view.update(view=list(size), aspect=list(size), camera=deepcopy(calibration["camera"]))
            self.foreground_batch = dict(jobs=jobs, names=dict(subjects), index=0, written=[], failed=[],
                                         trim=trim, compression=compression, item=item, source=source,
                                         record=record, direction=direction, launcher=launcher, flags=flags,
                                         calibration=calibration, near=saved["near"]["code"], far=saved["far"]["code"],
                                         focal=focal_mm, view=view, remember=remember)
            self.next_foreground_item()
        except (OSError, ValueError, KeyError) as error:
            stage.report(f"未导出按原照片遮挡的 PNG：{error}")

    def next_foreground_item(self):
        batch = self.foreground_batch
        if batch is None:
            return
        if self.stage.background.depth.current() is not batch["item"]:
            self.finish_foreground_batch("原照片或深度参考已切换")
            return
        if batch["index"] == len(batch["jobs"]):
            self.finish_foreground_batch()
            return
        dest, key = batch["jobs"][batch["index"]]
        folder = QTemporaryDir()
        if not folder.isValid():
            self.finish_foreground_batch("无法写入摄影临时目录")
            return
        view = {**batch["view"], "capturePhotoActor": {"ids": [key], "folder": folder.path(),
                                                       "foregroundRange": True}}
        intent = (view, folder, batch["item"], batch["source"], batch["record"], batch["direction"],
                  None, batch["launcher"], batch["flags"], batch["calibration"], batch["focal"])

        def captured(outcome, _):
            try:
                if not outcome.get("photoCapture"):
                    raise ValueError(outcome.get("error", "未取得该物体的真实位置与深度。"))
                manifest = Path(folder.filePath("capture.json"))
                capture = json.loads(manifest.read_text())
                reference = batch["calibration"]
                capture.update(actorNearest=capture["nearest"], actorFarthest=capture["farthest"],
                               nearest=reference["nearestM"], farthest=reference["farthestM"],
                               fixedDepthCalibration=True)
                manifest.write_text(json.dumps(capture))
                self.export(folder, batch["item"], batch["source"], batch["record"], dest,
                            batch["launcher"], batch["flags"], batch["near"], batch["far"], None, False,
                            batch["compression"], foreground=batch["trim"], remember=batch["remember"],
                            done=lambda error: self.foreground_item_done(dest, key, error))
            except (OSError, ValueError, KeyError) as error:
                folder.remove()
                self.foreground_item_done(dest, key, str(error))

        self.start_capture(intent, on_capture=captured)
        self.stage.report(f"正在按原照片深度导出 {batch['index'] + 1} / {len(batch['jobs'])}：{batch['names'][key]}。")

    def foreground_item_done(self, dest, key, error):
        batch = self.foreground_batch
        if batch is None:
            return
        if error:
            batch["failed"].append(f"{batch['names'][key]}：{error}")
        else:
            batch["written"].append(dest.name)
        batch["index"] += 1
        QTimer.singleShot(0, self.next_foreground_item)

    def finish_foreground_batch(self, reason=None):
        batch, self.foreground_batch = self.foreground_batch, None
        if batch is None:
            return
        message = f"已保存 {len(batch['written'])} / {len(batch['jobs'])} 个按原照片遮挡的透明 PNG。"
        if batch["written"]:
            message += " " + "、".join(batch["written"]) + "。"
        if reason:
            message += f" {reason}；已保存的文件保留。"
        if batch["failed"]:
            message += " 未导出：" + "；".join(batch["failed"])
        self.stage.report(message)
        self.describe()

    def start_capture(self, intent, *, on_capture=None):
        self.capturing = intent
        progress = self.capture_progress = QProgressDialog(
            "正在按拍摄时的摆位捕捉原尺寸几何与深度。", "取消拍摄", 0, 0, self.stage)
        progress.setWindowTitle("拍摄所选物体到原照片")
        progress.setWindowModality(Qt.NonModal)
        progress.setAttribute(Qt.WA_ShowWithoutActivating)
        progress.setMinimumDuration(500)
        progress.canceled.connect(self.cancel_capture)
        progress.setValue(0)
        process = self.capture_process = QProcess(self)

        def started():
            process.write((json.dumps(intent[0]) + "\n").encode())
            process.closeWriteChannel()

        def finished(code, status):
            if self.capture_process is not process:
                return
            try:
                if code or status != QProcess.NormalExit:
                    detail = bytes(process.readAllStandardError()).decode(errors="replace").strip()
                    raise ValueError(detail.splitlines()[-1] if detail else process.errorString())
                outcome = json.loads(bytes(process.readAllStandardOutput()).splitlines()[-1])
            except (ValueError, IndexError) as error:
                outcome = {"error": str(error)}
            self.release_capture_worker()
            if self.stage.background.depth.current() is intent[2]:
                (on_capture or self.finish_capture)(outcome, intent)
            else:
                intent[1].remove()
                if self.foreground_batch:
                    self.finish_foreground_batch("原照片或深度参考已切换")
                else:
                    self.stage.report("照片或深度参考已切换；已丢弃旧拍摄。")

        process.started.connect(started)
        process.finished.connect(finished)
        process.errorOccurred.connect(lambda error: finished(1, QProcess.CrashExit)
                                      if error == QProcess.FailedToStart else None)
        renderer = Path(__file__).with_name("static_stage_renderer.py")
        process.start("setsid", ["nice", "-n", "5", self.stage.render_python, "-u", str(renderer)])
        self.describe()

    def release_capture_worker(self):
        process, self.capture_process = self.capture_process, None
        progress, self.capture_progress = self.capture_progress, None
        self.capturing = None
        if progress is not None:
            progress.reset()
            progress.deleteLater()
        if process is not None:
            process.blockSignals(True)
            if process.state() != QProcess.NotRunning:
                stop_stage_worker(process)
                process.waitForFinished()
            process.deleteLater()
        self.describe()

    def cancel_capture(self, *, report=True):
        if self.capturing is not None:
            folder = self.capturing[1]
            self.release_capture_worker()
            folder.remove()
            if self.foreground_batch:
                self.finish_foreground_batch("已取消拍摄" if report else "摄影已停止")
            elif report:
                self.stage.report("已取消拍摄；原照片、深度参考和当前摆位均未修改。")

    def cancel_if_context_changed(self):
        if self.capturing is not None and self.stage.background.depth.current() is not self.capturing[2]:
            self.cancel_capture(report=False)

    def finish_capture(self, outcome, intent):
        view, folder, item, source, record, direction, photo, launcher, arguments, fixed, focal_mm = intent
        try:
            if not outcome.get("photoCapture"):
                raise ValueError(outcome.get("error", "未收到摄影首击结果。"))
            manifest = Path(folder.filePath("capture.json"))
            capture = json.loads(manifest.read_text())
            camera = {key: outcome["projectionCamera"][key]
                      for key in ("angles", "focusM", "fitSpanM", "zoom", "focalLengthMM")}
            calibration = fixed or {"nearestM": capture["nearest"], "farthestM": capture["farthest"], "camera": camera}
            # Both the live matte and final exporter read the same transient
            # calibration. Keep independent bounds for the captured selection.
            capture.update(actorNearest=capture["nearest"], actorFarthest=capture["farthest"],
                           nearest=calibration["nearestM"], farthest=calibration["farthestM"],
                           fixedDepthCalibration=True)
            manifest.write_text(json.dumps(capture))
            heic_tool = self.stage.background.depth.configured_tool("BB_REGISTERED_HEIC_EXPORT")
            worker = self.stage.background.depth.command("BB_DEPTH_WORKER")
            options = RegistrationOptions(self.stage, photo, folder.path(), capture, direction,
                                          heic_available=bool(heic_tool[0]), depth_inputs=(worker, source, record),
                                          saved=saved_references(item, direction), preview_tool=(launcher, arguments),
                                          fixed=bool(fixed), subjects=len(view["capturePhotoActor"]["ids"]), focal_mm=focal_mm)
            if not options.exec():
                return
            suffix = options.encoding
            if suffix == "references":
                self.store_references(item, direction, options.anchor_samples, calibration)
                return
            if suffix == "psd":
                self.export_layered_psd(view, item, source, record, direction, calibration, options,
                                        launcher, arguments)
                return
            if suffix == "pair":
                self.choose_pair_output(folder, item, source, record, direction, calibration, options,
                                        launcher, arguments, heic_tool)
                return
            foreground = suffix == "foreground"
            if foreground:
                suffix = "png"
            label = ("透明物体 PNG" if foreground else "SDR JPEG" if suffix == "jpeg" else "HDR " + suffix.upper())
            profile = png_options = jpeg = None
            title = f"保存带所选物体和深度的 {label}"
            suggested = str(self.stage.background.photo_destination(item, f"-actor-hdr.{suffix}"))
            if foreground:
                filename, png_options = capture_png_destination(
                    self.stage, "保存仅含物体的透明 PNG（已应用照片遮挡）",
                    str(self.stage.background.photo_destination(item, "-visible-objects.png")),
                    confirm_overwrite=False, foreground=True, new_name=True)
            elif suffix == "jpeg":
                metadata_reader = self.stage.background.depth.command("BB_CAPTURE_EXIF")
                filename, quality, exif = capture_jpeg_destination(
                    self.stage, "保存已登记摄影 JPEG（SDR）",
                    str(self.stage.background.photo_destination(item, "-actor-sdr.jpg")),
                    note="按原照片画幅与当前已登记的近远深度合成。"
                         "遮挡已写入成片；JPEG 不含 HDR 或可编辑深度。",
                    available=exif_available(item, metadata_reader), confirm_overwrite=False, new_name=True)
                if filename:
                    jpeg = (quality, exif, metadata_reader)
            elif suffix == "heic":
                profile = HEICOptions(self.stage, False, direction, scene_actor=True, original_depth=record is None,
                                      allow_sdr=True)
                if not profile.exec():
                    return
                if profile.active == "sdr-depth":
                    title = "保存带深度的 SDR HEIC"
                    suggested = str(self.stage.background.photo_destination(item, "-actor-sdr.heic"))
                filename = new_heic_destination(self.stage, title, suggested)
            else:
                filename, png_options = capture_png_destination(self.stage, title, suggested, confirm_overwrite=False, new_name=True)
            if not filename:
                return
            dest = Path(filename).absolute()
            allowed = (".jpg", ".jpeg") if jpeg else (f".{suffix}",)
            if not dest.suffix:
                dest = dest.with_suffix(allowed[0])
            if dest.suffix.lower() not in allowed or dest.exists() or dest.is_symlink():
                raise ValueError(f"请为 {label} 选择一个新的文件名。")
            remember = None
            if jpeg:
                heic, include_exif, compression = None, False, None
            elif profile is not None:
                choice, remember = profile.choice()
                heic, include_exif, compression = (*heic_tool, choice), choice[2] == "on", None
            else:
                heic = None
                include_exif, compression = png_options.capture.value is True, png_options.compression
                remember = png_options.remember
            self.export(folder, item, source, record, dest, launcher, arguments,
                        options.near.value(), options.far.value(), heic, include_exif, compression,
                        jpeg=jpeg, foreground=png_options.crop if foreground else None,
                        references=(direction, deepcopy(options.anchor_samples), calibration),
                        remember=remember)
        except (OSError, ValueError, KeyError) as error:
            self.stage.report(f"未输出登记摄影：{error}")
        finally:
            if self.job is None:
                folder.remove()

    def choose_pair_output(self, folder, item, source, record, direction, calibration, options,
                           launcher, arguments, heic_tool):
        stage = self.stage
        owner = stage.raster_document
        reader = stage.background.depth.command("BB_CAPTURE_EXIF")
        dialog = HEICOptions(stage, False, direction, scene_actor=True, original_depth=record is None)
        dialog.setWindowTitle("同一拍摄：HDR HEIC + SDR JPEG")
        quality = raster_quality_field(stage, dialog)
        dialog.layout().insertRow(dialog.layout().rowCount() - 1, "SDR JPEG 画质", quality)
        dialog.exif.setToolTip("同时控制这一对文件。只复制拍摄 EXIF，不复制源 XMP。")
        if not exif_available(item, reader):
            dialog.exif.setChecked(False)
            dialog.exif.setEnabled(False)
            dialog.exif.setToolTip("当前无法为两种文件同时读取拍摄 EXIF。")
        if not dialog.exec():
            return
        out = QFileDialog.getExistingDirectory(stage, "选择保存 HDR 与 JPEG 配对文件夹的位置",
            str(stage.background.photo_destination(item, ".heic").parent),
            QFileDialog.ShowDirsOnly | QFileDialog.DontUseNativeDialog)
        if not out:
            return
        destination = QTemporaryDir(str(Path(out).absolute() / ".bb-registered-pair-XXXXXX"))
        if not destination.isValid():
            raise ValueError("无法在所选位置准备成片。")
        format_args, remember = dialog.choice()
        jpeg_quality = quality.value()
        safe_name = stage.background.photo_destination(item, "-摄影双格式.heic").stem
        task = dict(output=destination.path(), capture=folder.path(), source=str(source), record=str(record or "-"),
                    identity=item["sourceSHA256"], compose=[launcher, *arguments], heic=[heic_tool[0], *heic_tool[1]],
                    heicFormat=format_args, jpegQuality=jpeg_quality,
                    exifReader=reader if format_args[2] == "on" else "",
                    near=options.near.value(), far=options.far.value())
        samples = deepcopy(options.anchor_samples)
        self.job = process = QProcess(self)
        self.export_cleanup = (folder, destination)
        progress = self.export_progress = QProgressDialog(
            "同一拍摄正在导出有深度的 HDR HEIC 与 SDR JPEG；完成后一起出现。", "取消导出", 0, 0, stage)
        progress.setWindowTitle("登记摄影 · 双格式")
        progress.setWindowModality(Qt.NonModal)
        progress.setAttribute(Qt.WA_ShowWithoutActivating)
        progress.setMinimumDuration(500)
        progress.canceled.connect(self.cancel_export)
        progress.setValue(0)
        env = capture_environment(format_args[2] == "on")
        # The private HDR mother is not distributed, and the user's public
        # PNG compression preference need not slow this internal transfer.
        env.insert("BB_EXPORT_PNG_COMPRESSION", "fast")
        env.insert("XDG_CONFIG_HOME", folder.filePath("preferences"))
        env.insert("TMPDIR", folder.path())
        process.setProcessEnvironment(env)

        def done(code, status):
            if self.job is not process:
                return
            try:
                if code or status != QProcess.NormalExit:
                    err = bytes(process.readAllStandardError()).decode(errors="replace").strip()
                    raise ValueError(err.splitlines()[-1] if err else process.errorString())
                result = json.loads(bytes(process.readAllStandardOutput()))
                link = stage.background.depth
                link.verify_capture_inputs(item, source, record)
                visible = publish_folder(Path(destination.path()), safe_name)
                remember()
                stage.preferences.setValue("jpeg/quality", jpeg_quality)
                note = ""
                if link.current() is item:
                    try:
                        self.store_references(item, direction, samples, calibration)
                    except (OSError, ValueError):
                        note = " 原照片或深度参考已变，未更新场景参考。"
                w, h = result["frame"]
                dw, dh = result["depth"]
                self.remember_delivery(owner, "HDR HEIC + SDR JPEG", visible / "HDR.heic", visible / "SDR.jpg")
                stage.report(f"已发布同一拍摄的 HDR.heic 与 SDR.jpg：{w} × {h}，HEIC 深度 {dw} × {dh}。\n{visible}" + note)
            except (OSError, ValueError, KeyError, IndexError) as error:
                stage.report(f"未发布双格式成片：{error}")
            finally:
                self.release_export_worker()

        def send():
            process.write(json.dumps(task).encode())
            process.closeWriteChannel()

        process.started.connect(send)
        process.finished.connect(done)
        process.errorOccurred.connect(lambda error: done(1, QProcess.CrashExit)
                                      if error == QProcess.FailedToStart else None)
        worker = Path(__file__).with_name("stage_registered_pair.py")
        process.start("setsid", [sys.executable, str(worker)])
        self.describe()

    def export_layered_psd(self, view, item, source, record, direction, calibration, options, launcher, arguments):
        # The editor can still move objects while the first registered
        # preview arrives. The PSD must use that same exposure, not a later
        # scene, so pass the already frozen pose/selection/lights and labels.
        subjects = view["capturePhotoActor"]["ids"]
        frozen = {key: value for key, value in view.items() if key != "capturePhotoActor"}
        samples = deepcopy(options.anchor_samples)
        saved = {"calibration": calibration,
                 "near": {"code": options.near.value()}, "far": {"code": options.far.value()}}
        link = self.stage.background.depth

        def after_written():
            if link.current() is not item:
                return " 原照片或深度已切换，未更新场景参考。"
            try:
                self.store_references(item, direction, samples, calibration)
                return ""
            except (OSError, ValueError):
                return " 已保存 PSD；未更新场景参考。"

        self.stage.psd.choose(object_ids=subjects, name=self.stage.background.photo_destination(item, "-registered").name,
                              registration=(launcher, arguments, source, record, tuple(view["view"]), saved),
                              frozen_view=frozen, after_written=after_written)

    def store_references(self, item, direction, samples, calibration):
        link = self.stage.background.depth
        if link.current() is not item:
            raise ValueError("场景或原照片已切换，未保存这次参考。")
        link.verified_paths(item)
        updated = dict(item)
        depth = item.get("depthEdit")
        target, field = (dict(depth), "registration") if depth else (updated, "originalDepthRegistration")
        if samples:
            target[field] = {"photoSHA256": item["sourceSHA256"], "orientation": direction, **samples}
            if depth:
                target[field]["depthRecordSHA256"] = depth["sourceSHA256"]
            near, far = samples.get("near"), samples.get("far")
            old_calibration = matching_registration(item, direction).get("calibration")
            if (old_calibration == calibration or
                    (near is not None and far is not None and near["code"] > far["code"]
                     and 0 < calibration["nearestM"] < calibration["farthestM"])):
                target[field]["calibration"] = calibration
        else:
            target.pop(field, None)
        if depth:
            updated["depthEdit"] = target
        if updated != item:
            self.stage.background.record("保留摄影近远参考" if samples else "清除摄影近远参考", updated)

    def export(self, folder, item, source, record, dest, launcher, arguments, near, far, heic, include_exif,
               png_compression=None, *, jpeg=None, foreground=None, references=None, remember=None, done=None):
        owner = self.stage.raster_document
        delivery = QTemporaryDir(str(dest.parent / ".bb-registered-photo-XXXXXX"))
        if not delivery.isValid():
            raise ValueError("无法在成片目标处写入。")
        raw_foreground = foreground is not None
        depth_sdr = bool(heic and heic[2][0] == "sdr-depth")
        frame = Path(folder.filePath("visible.rgba") if raw_foreground else
                     folder.filePath("rendered-sdr.ppm") if jpeg else
                     delivery.path() if depth_sdr else delivery.filePath("actor.png"))
        output = Path(delivery.filePath("actor.png" if raw_foreground else "actor.jpg" if jpeg else
                                       "actor.heic")) if raw_foreground or jpeg or heic else frame
        record_argument = str(record) if record else "-"
        self.job = process = QProcess(self)
        self.export_cleanup = (folder, delivery)
        progress = self.export_progress = QProgressDialog(
            "正在按原照片深度取得可见的物体。" if raw_foreground else
            "正在将所选物体与原照片的深度合成。", "取消导出", 0, 0, self.stage)
        progress.setWindowTitle("登记摄影导出")
        progress.setWindowModality(Qt.NonModal)
        progress.setAttribute(Qt.WA_ShowWithoutActivating)
        progress.setMinimumDuration(500)
        progress.canceled.connect(self.cancel_export)
        progress.setValue(0)
        self.action.setEnabled(False)
        env = capture_environment(include_exif, png_compression=png_compression)
        env.insert("XDG_CONFIG_HOME", delivery.filePath("preferences"))
        env.insert("TMPDIR", delivery.path())
        process.setProcessEnvironment(env)
        scene = None

        def finish(code, status):
            nonlocal scene
            if self.job is not process:
                return
            error_message = None
            try:
                if code or status != QProcess.NormalExit:
                    detail = bytes(process.readAllStandardError()).decode(errors="replace").strip()
                    raise ValueError(detail.splitlines()[-1] if detail else process.errorString())
                message = bytes(process.readAllStandardOutput())
                last = json.loads(message.splitlines()[-1]) if scene is None or heic or raw_foreground else None
                if scene is None:
                    scene = last
                    if raw_foreground:
                        encoder = str(Path(__file__).with_name("stage_registered_foreground.py"))
                        width, height = scene["publicFrame"]
                        process.start("setsid", [sys.executable, encoder, str(frame), str(output), str(width),
                                                 str(height), "crop" if foreground else "full", png_compression])
                        progress.setLabelText("正在保存仅含物体的透明 PNG；不写原照片或 EXIF。")
                        return
                    if jpeg:
                        quality, exif, reader = jpeg
                        encoder = str(Path(__file__).with_name("stage_registered_jpeg.py"))
                        process.start("setsid", [sys.executable, encoder, str(frame), str(output), str(quality),
                                                 reader if exif.value else "", str(source), item["sourceSHA256"]])
                        progress.setLabelText("已完成深度遮挡；正在编码同一画幅的 SDR JPEG。")
                        return
                    folder.remove()  # Raw camera pixels and Z are not needed for encoding.
                    if heic:
                        tool, flags, (profile, quality, exif) = heic
                        handoff = "--registered-sdr-bundle" if depth_sdr else "--registered-frame"
                        process.start("setsid", [tool, *flags, str(source), record_argument, str(output),
                                      handoff, str(frame), "--profile", profile,
                                      "--quality", quality, "--exif", exif])
                        progress.setLabelText("已完成深度遮挡；正在编码同一画幅与深度的 HEIC。")
                        return
                width, height = (last if raw_foreground else scene)["publicFrame"]
                if heic and last["nativeColor"][:2] != [width, height]:
                    raise ValueError("HEIC 画幅与刚刚合成的照片不一致。")
                link = self.stage.background.depth
                if done is not None and link.current() is not item:
                    raise ValueError("原照片或深度参考已切换。")
                link.verify_capture_inputs(item, source, record)
                published = publish_registered_file(output, dest) if done is None else dest
                if done is not None:
                    os.link(output, dest)
                if jpeg:
                    self.stage.preferences.setValue("jpeg/quality", jpeg[0])
                    jpeg[1].remember()
                elif remember is not None:
                    remember()
                # Publish reference edits only after the file is written, and
                # never transfer them to a different scene or depth revision.
                note = ""
                if references is not None and self.stage.background.depth.current() is item:
                    try:
                        self.store_references(item, *references)
                    except (OSError, ValueError):
                        note = " 原照片或深度参考已变，未更新场景参考。"
                label = "SDR JPEG" if jpeg else "SDR HEIC（保留深度）" if depth_sdr else "HDR HEIC" if heic else "HDR PNG"
                prefix = "已导出仅含物体的透明 PNG" if raw_foreground else f"已导出带物体的 {label}"
                if done is None:
                    self.remember_delivery(owner, "透明物体 PNG" if raw_foreground else label, published)
                if published != dest:
                    note += " 原文件名在导出时已被占用，成片另存并保留原文件。"
                self.stage.report(f"{prefix}：{width} × {height}；"
                                  f"照片真实深度遮挡 {scene['sceneHidden']:,} 个物体像素。" + note +
                                  f"\n{published}")
            except (OSError, ValueError, KeyError, IndexError) as error:
                error_message = str(error)
                self.stage.report(f"未输出登记摄影：{error}")
            self.release_export_worker()
            if done is not None:
                done(error_message)

        process.finished.connect(finish)
        process.errorOccurred.connect(lambda error: finish(1, QProcess.CrashExit)
                                      if error == QProcess.FailedToStart else None)
        verb = ("write-registered-foreground" if raw_foreground else "write-registered-sdr" if jpeg else
                "stage-registered-sdr-depth" if depth_sdr else "write-registered")
        process.start("setsid", [launcher, *arguments, verb, str(source), record_argument,
                                 str(frame), folder.path(), str(near), str(far)])
        self.stage.report("正在将登记的所选物体与原照片深度合成。")

    def release_export_worker(self):
        process, self.job = self.job, None
        progress, self.export_progress = self.export_progress, None
        folders, self.export_cleanup = self.export_cleanup, None
        if process is not None:
            process.blockSignals(True)
            stop_photo_process(process)
            process.deleteLater()
        if progress is not None:
            progress.reset()
            progress.deleteLater()
        if folders is not None:
            for directory in folders:
                directory.remove()
        self.describe()

    def cancel_export(self, *, report=True):
        if self.job is not None:
            self.release_export_worker()
            if self.foreground_batch:
                self.finish_foreground_batch("已取消导出" if report else "摄影已停止")
            elif report:
                self.stage.report("已取消登记摄影导出；未写成片、未修改场景参考或导出选项。")

    def close(self):
        self.cancel_capture(report=False)
        self.cancel_export(report=False)
        self.foreground_batch = None
