"""Qt delivery of real stage frames to the restored original Swift PSD writer."""
from dataclasses import dataclass, field
import errno
import json
import os
from pathlib import Path
from shutil import copyfile, rmtree
import subprocess
from tempfile import TemporaryDirectory

from PyQt5.QtCore import QProcess, Qt, QUrl
from PyQt5.QtGui import QColorSpace, QDesktopServices, QImage
from PyQt5.QtWidgets import (
    QApplication, QCheckBox, QDialog, QDialogButtonBox, QFileDialog, QLabel, QListWidget,
    QProgressDialog, QPushButton, QVBoxLayout,
)

from stage_background import CENTER_CROP, cover, crop_position, open_picture
from stage_capture_metadata import CaptureMetadataOption, follow_scene_capture_background
from stage_depth_link import heif_source
from stage_jpeg_exif import available as exif_available, rendered_tiff_exif
from stage_raster_png import separate_raster_jobs, unoccupied_raster
from stage_worker import stop_stage_worker


def destination_stamp(path):
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def save_new_file(result, path):
    # Link a complete file into the chosen name atomically without replacing
    # a file another application created. Stage on the new volume if needed.
    try:
        os.link(result, path)
    except OSError as error:
        if error.errno != errno.EXDEV:
            raise
        with TemporaryDirectory(dir=path.parent, prefix=".bb-stage-psd-") as scratch:
            copy = Path(scratch) / "result.psd"
            copyfile(result, copy)
            os.link(copy, path)


def linear_profile(folder):
    profile = QColorSpace(QColorSpace.DisplayP3).withTransferFunction(QColorSpace.TransferFunction.Linear)
    (folder / "linear-p3.icc").write_bytes(bytes(profile.iccProfile()))
    return profile


@dataclass
class SeparatePSD:
    jobs: list
    view: dict
    reserved: set
    source: str
    total: int
    index: int = 0
    written: list = field(default_factory=list)
    failures: list = field(default_factory=list)
    retry_jobs: list = field(default_factory=list)
    skipped: list = field(default_factory=list)
    skipping: bool = False


class SeparatePSDProgress(QDialog):
    def __init__(self, parent, skip, cancel):
        super().__init__(parent)
        self.setWindowTitle("逐件导出分层 PSD")
        self.setAttribute(Qt.WA_ShowWithoutActivating)
        layout = QVBoxLayout(self)
        self.label = QLabel()
        self.label.setTextFormat(Qt.PlainText)
        self.label.setWordWrap(True)
        layout.addWidget(self.label)
        buttons = QDialogButtonBox(QDialogButtonBox.Cancel)
        buttons.button(QDialogButtonBox.Cancel).setText("取消剩余")
        self.skip = QPushButton("跳过当前物体")
        buttons.addButton(self.skip, QDialogButtonBox.ActionRole)
        self.skip.clicked.connect(skip)
        buttons.rejected.connect(self.reject)
        self.rejected.connect(cancel)
        layout.addWidget(buttons)


class SeparatePSDReceipt(QDialog):
    def __init__(self, stage, restart):
        super().__init__(stage)
        self.setWindowTitle("逐件 PSD · 导出结果")
        self.setAttribute(Qt.WA_ShowWithoutActivating)
        self.resize(460, 290)
        layout = QVBoxLayout(self)
        self.summary = QLabel()
        self.summary.setTextFormat(Qt.PlainText)
        self.summary.setWordWrap(True)
        layout.addWidget(self.summary)
        self.files = QListWidget()
        layout.addWidget(self.files)
        buttons = QDialogButtonBox(QDialogButtonBox.Close)
        self.copy_paths = QPushButton("复制已保存文件路径")
        self.open_file = QPushButton("打开所选 PSD")
        self.open_folder = QPushButton("打开所在文件夹")
        self.retry = QPushButton("仅重试未完成项…")
        buttons.addButton(self.copy_paths, QDialogButtonBox.ActionRole)
        buttons.addButton(self.open_file, QDialogButtonBox.ActionRole)
        buttons.addButton(self.retry, QDialogButtonBox.ActionRole)
        buttons.addButton(self.open_folder, QDialogButtonBox.ActionRole)
        buttons.rejected.connect(self.reject)
        layout.addWidget(buttons)
        self.paths = ()
        self.copy_paths.clicked.connect(lambda: QApplication.clipboard().setText(
            "\n".join(map(str, self.paths))))

        def open_output(as_folder=False):
            row = self.files.currentRow()
            if row < 0 or row >= len(self.paths):
                return
            path = self.paths[row].parent if as_folder else self.paths[row]
            if not path.exists() or not QDesktopServices.openUrl(QUrl.fromLocalFile(str(path))):
                stage.report(f"无法打开：{path}")

        def select_output(row):
            self.open_file.setEnabled(row >= 0)
            self.open_folder.setEnabled(row >= 0)

        self.files.currentRowChanged.connect(select_output)
        self.files.itemDoubleClicked.connect(lambda _item: open_output())
        self.open_file.clicked.connect(lambda: open_output())
        self.open_folder.clicked.connect(lambda: open_output(True))
        self.retry.clicked.connect(lambda: restart(self.batch))
        select_output(-1)

    def show_files(self, summary, batch):
        self.batch = batch
        self.paths = tuple(batch.written)
        self.summary.setText(f"{summary}\n来源场景：{batch.source}")
        self.copy_paths.setEnabled(bool(self.paths))
        self.retry.setVisible(bool(batch.retry_jobs))
        self.retry.setEnabled(True)
        self.retry.setToolTip("沿用原批次的场景、镜头、画幅和选项。已保存的文件不覆盖。")
        self.files.clear()
        for row, path in enumerate(self.paths):
            self.files.addItem(path.name)
            self.files.item(row).setToolTip(str(path))
        self.files.setCurrentRow(0)
        self.show()


class StagePSD:
    def __init__(self, stage):
        self.stage = stage
        self.process = self.progress = self.batch_renderer = None
        self.hdr_backdrop = self.photo_disparity = False
        self.working = self.publish = None
        self.registration = self.remember = None
        self.batch = self.batch_receipt = None
        self.canceled = False

    @property
    def busy(self):
        return self.working is not None

    def selected_frame_ready(self, bookmark):
        stage = self.stage
        if not stage.framing.unresolved_photo_frame(bookmark):
            return True
        stage.report("原背景还在载入，等自动画幅就绪后再导出所选 PSD。"
                     if stage.background.converter is not None else
                     "原背景的自动画幅未恢复；请重联原背景，或为本次所用机位选择固定画幅，再导出所选 PSD。")
        return False

    @staticmethod
    def camera_depth_option(dialog):
        option = QCheckBox("附米制相机深度（Float32）", dialog)
        option.setToolTip("另加一个隐藏深度层，数值为沿相机方向的米数，0 表示无物体。"
                          "不取代近白相对深度或实拍视差；相同机位的逐件文件可直接比较。")
        pane = dialog.layout()
        pane.addWidget(option, pane.rowCount(), 0, 1, pane.columnCount())
        return option

    def choose_separate(self, subjects, trim, *, bookmark=None):
        """One explicit destination and one snapshot, with independent PSD files."""
        if self.busy or not self.selected_frame_ready(bookmark):
            return
        stage = self.stage
        title = "逐件导出分层 PSD · " + ("裁到物体" if trim else "整画幅")
        directory = str(stage.path.parent) if stage.path else ""
        dialog = QFileDialog(stage, title, directory)
        dialog.setOption(QFileDialog.DontUseNativeDialog)
        dialog.setOption(QFileDialog.ShowDirsOnly)
        dialog.setFileMode(QFileDialog.Directory)
        dialog.setLabelText(QFileDialog.Accept, "导出到此文件夹")
        pane = dialog.layout()
        note = QLabel("每件物体单独写成一个 PSD，含原像素层、可编辑蒙版和隐藏相机深度。"
                      "不含背景或 EXIF；已有文件不覆盖。取消时已完成的文件保留。", dialog)
        note.setWordWrap(True)
        pane.addWidget(note, pane.rowCount(), 0, 1, pane.columnCount())
        occlusion = QCheckBox("保留场景遮挡（不含未选颜色）", dialog)
        occlusion.setToolTip("其他物体只参与计算遮挡，不写入它们的颜色或深度；"
                             "半透明挡件明确在所选不透明部分前方时只写透过率；交错时可用默认的隔离导出。")
        pane.addWidget(occlusion, pane.rowCount(), 0, 1, pane.columnCount())
        metric_depth = self.camera_depth_option(dialog)
        if not dialog.exec():
            return
        target = Path(dialog.selectedFiles()[0]).absolute()
        stage.finish_for_view_change()
        if not self.selected_frame_ready(bookmark):
            return
        view = stage.export_view(bookmark=bookmark)
        included = {item["id"] for item in view["objects"]}
        subjects = [(key, stem, label) for key, stem, label in subjects if key in included]
        if not subjects:
            return
        view.update(trimPSD=trim, psdLayerNames={key: label for key, _, label in subjects},
                    preservePSDSceneOcclusion=occlusion.isChecked(), metricPSDDepth=metric_depth.isChecked())
        self.begin_batch(target, [(key, f"{stem}.psd") for key, stem, _ in subjects], view,
                         source=str(stage.path) if stage.path else "未保存场景")

    def retry_batch(self, batch):
        if self.busy or not batch.retry_jobs:
            return
        previous = batch.jobs[0][0].parent
        stage = self.stage
        dialog = QFileDialog(stage, "仅重试未完成的 PSD · 选择文件夹", str(previous))
        dialog.setOption(QFileDialog.DontUseNativeDialog)
        dialog.setOption(QFileDialog.ShowDirsOnly)
        dialog.setFileMode(QFileDialog.Directory)
        dialog.setLabelText(QFileDialog.Accept, "重试到此文件夹")
        note = QLabel("沿用原批次的场景、镜头、画幅和选项，只重试未完成项。"
                      "已有文件不覆盖。", dialog)
        note.setWordWrap(True)
        pane = dialog.layout()
        pane.addWidget(note, pane.rowCount(), 0, 1, pane.columnCount())
        if dialog.exec() and not self.busy:
            self.begin_batch(Path(dialog.selectedFiles()[0]).absolute(), batch.retry_jobs, batch.view,
                             source=batch.source, previous=batch)

    def begin_batch(self, target, subjects, view, *, source, previous=None):
        natural = {key: target / name for key, name in subjects}
        try:
            jobs = separate_raster_jobs([(path, key) for key, path in natural.items()])
            self.working = TemporaryDirectory(prefix="bb-stage-psd-")
            self.publish = TemporaryDirectory(dir=target, prefix=".bb-stage-psd-")
        except OSError as error:
            self.reset()
            self.stage.report(f"无法准备逐件导出：{error}")
            return
        self.batch = SeparatePSD([(path, key, natural[key]) for path, key in jobs], view,
                                 set(natural.values()) | {path for path, _ in jobs}, source,
                                 previous.total if previous else len(jobs))
        if previous:
            self.batch.written = previous.written.copy()
            self.batch.skipped = previous.skipped.copy()
        if self.batch_receipt is not None:
            self.batch_receipt.hide()
        self.start_batch_item()

    def start_batch_item(self):
        batch = self.batch
        frame = Path(self.working.name) / "current"
        # A batch only holds one raw full-resolution capture at a time.
        if batch.index == len(batch.jobs):
            return self.finish_batch()
        try:
            if frame.exists():
                rmtree(frame)
            frame.mkdir()
            linear_profile(frame)
        except OSError as error:
            return self.finish_batch(problem=str(error))
        _, key, _ = batch.jobs[batch.index]
        request = {**batch.view, "psdObjectIds": [key], "capturePSD": str(frame)}
        self.capture_batch_item(request)

    def capture_batch_item(self, request):
        self.show_phase("正在逐物体渲染 PSD 原层与遮挡…")
        payload = (json.dumps(request) + "\n").encode()
        if self.batch_renderer is not None:
            self.batch_renderer.write(payload)
            return
        process = self.batch_renderer = QProcess(self.stage)
        renderer = Path(__file__).with_name("static_stage_renderer.py")

        def started():
            if self.canceled:
                stop_stage_worker(process)
            else:
                process.write(payload)

        def received():
            if self.batch_renderer is not process:
                return
            while process.canReadLine():
                try:
                    result = json.loads(bytes(process.readLine()))
                    if result.get("ready"):
                        continue
                    if self.canceled or self.batch.skipping:
                        return
                    if not result.get("psdCapture"):
                        raise ValueError(result.get("error", "PSD 渲染器没有返回图层。"))
                    self.start_batch_writer()
                except (OSError, ValueError, KeyError) as error:
                    self.failed(str(error))
                return  # The next capture waits for the writer and publication.

        def ended():
            if self.batch_renderer is not process:
                return
            self.batch_renderer = None
            reason = bytes(process.readAllStandardError()).decode(errors="replace").strip() or process.errorString()
            process.deleteLater()
            if self.process is None:
                if self.batch.skipping and not self.canceled:
                    self.finished_batch_item(skipped=True)
                else:
                    self.finish_batch(canceled=self.canceled, problem=None if self.canceled else reason)

        process.started.connect(started)
        process.readyReadStandardOutput.connect(received)
        process.finished.connect(ended)
        process.errorOccurred.connect(lambda error: ended() if error == QProcess.FailedToStart else None)
        # Keep the confirmed scene warm, but never submit to the editor renderer.
        process.start("setsid", ["nice", "-n", "5", self.stage.render_python, "-u", str(renderer)])

    def skip_batch_item(self):
        batch = self.batch
        process = self.process or self.batch_renderer
        if batch is None or batch.skipping or self.canceled or process is None:
            return
        batch.skipping = True
        self.show_phase("正在跳过当前物体，不写入此文件…")
        stop_stage_worker(process)

    def finished_batch_item(self, error=None, *, skipped=False, published=None):
        batch = self.batch
        path, key, natural = batch.jobs[batch.index]
        if skipped:
            batch.skipped.append(path.name)
        elif error is not None:
            batch.failures.append(f"「{path.name}」：{error}")
            batch.retry_jobs.append((key, natural.name))
        else:
            batch.written.append(published)
        batch.skipping = False
        batch.index += 1
        self.start_batch_item()

    def finish_batch(self, *, canceled=False, problem=None):
        batch = self.batch
        message = "已取消逐件导出" if canceled else "逐件 PSD 导出结束"
        message += f"；已保存 {len(batch.written)} / {batch.total} 个文件。"
        if problem:
            message += f"{problem}。"
            batch.retry_jobs.extend((key, natural.name) for _, key, natural in batch.jobs[batch.index:])
        if batch.skipped:
            message += "已跳过：" + "、".join(batch.skipped) + "。"
        if batch.failures:
            message += "未完成：" + "；".join(batch.failures) + "。"
        self.reset()
        self.stage.report(message)
        if batch.written or batch.retry_jobs:
            if self.batch_receipt is None:
                self.batch_receipt = SeparatePSDReceipt(self.stage, self.retry_batch)
            self.batch_receipt.show_files(message, batch)

    def failed(self, reason):
        if self.batch is not None:
            self.finished_batch_item(reason)
        else:
            self.reset()
            self.stage.report(f"未导出 PSD：{reason}")

    def choose(self, *, object_ids=None, trim=False, name="场景", registration=None,
               frozen_view=None, after_written=None, bookmark=None):
        stage = self.stage
        if self.busy:
            return
        scene = object_ids is None or registration is not None
        if not scene and not self.selected_frame_ready(bookmark):
            return
        if scene and stage.background.problem:
            stage.refresh_background_warning()
            return
        title = ("按已登记视角导出分层 PSD" if registration else
                 "导出分层 PSD" if scene else "导出所选物体的分层 PSD")
        dialog = QFileDialog(stage, title, name + ".psd", "Photoshop 图像 (*.psd)")
        dialog.setOption(QFileDialog.DontUseNativeDialog)
        dialog.setAcceptMode(QFileDialog.AcceptSave)
        dialog.setDefaultSuffix("psd")
        reference = stage.background.reference if scene else None
        exif = None
        optics = visible_only = None
        pane = dialog.layout()

        def hdr_reader(item):
            return (stage.background.depth.command("BB_REGISTERED_PHOTO_EXPORT")
                    if item and heif_source(item["asset"]) else None)

        if scene:
            metadata_reader = stage.background.depth.command("BB_CAPTURE_EXIF")
            can_copy_exif = bool(registration and exif_available(reference, metadata_reader))
            exif = CaptureMetadataOption(stage, dialog, available=can_copy_exif)
            if registration and reference and not can_copy_exif:
                exif.setToolTip("需要 Pillow，HEIC 背景还需要启用已构建的摄影伴侣。")
            pane.addWidget(exif, pane.rowCount(), 0, 1, pane.columnCount())
            if not registration:
                photo_note = QLabel(dialog)
                photo_note.setWordWrap(True)
                pane.addWidget(photo_note, pane.rowCount(), 0, 1, pane.columnCount())

                def describe_photo(item):
                    heif = bool(item and heif_source(item["asset"]))
                    photo_note.setVisible(heif)
                    photo_note.setText("已核实的 Apple 增益原图保留 HDR；兼容的照片相对视差另存隐藏图层，"
                                       "不等于场景相机距离。"
                                       if hdr_reader(item) else "未启用摄影伴侣，HEIF 背景将用 SDR，不含照片深度。")

                follow_scene_capture_background(stage, dialog, exif, lambda item: exif_available(item, metadata_reader),
                                                describe=describe_photo)
            camera = stage.camera
            if (not registration and stage.objects and camera.get("focalLengthMM")
                    and (camera.get("focusRange") or {}).get("enabled")):
                optics = QCheckBox("包含虚拟物体的镜头效果", dialog)
                optics.setChecked(True)
                optics.setToolTip("用当前镜头完成真实出片，背景及深度不变。锐利物体原层和蒙版保留、初始隐藏；"
                                 "关闭效果层并显示原层，即可继续编辑。")
                pane.addWidget(optics, pane.rowCount(), 0, 1, pane.columnCount())
        else:
            note = QLabel("所选物体各占一层，保留它们之间的遮挡蒙版和相机深度。"
                          "不写出未选物体、背景照片或其 EXIF；其余部分为透明。", dialog)
            note.setWordWrap(True)
            pane.addWidget(note, pane.rowCount(), 0, 1, pane.columnCount())
            if stage.visible_objects({item["id"] for item in stage.objects}.difference(object_ids)):
                visible_only = QCheckBox("保留场景遮挡（不含未选颜色）", dialog)
                visible_only.setToolTip("未选物体只参与计算遮挡，不写它们的颜色或深度。所选物体保留原层和可编辑蒙版。"
                                        "所选半透明物体须能保真排出前后图层；未选半透明层明确在前方时只写合成后的透过率；交错时可改用隔离导出。")
                pane.addWidget(visible_only, pane.rowCount(), 0, 1, pane.columnCount())
        if registration:
            note = QLabel("原照片 HDR 与相对视差、所选不透明物体及可编辑遮挡蒙版。"
                          "使用已登记的摄影视角和原画幅，不使用编辑窗口的画幅或镜头虚化。", dialog)
            note.setWordWrap(True)
            pane.addWidget(note, pane.rowCount(), 0, 1, pane.columnCount())
        metric_depth = self.camera_depth_option(dialog)
        if not dialog.exec():
            return
        # Ordinary stills use the scene at confirmation, not the background
        # that happened to be available when the file chooser opened.
        if scene and not registration:
            if stage.background.problem:
                stage.refresh_background_warning()
                return
            reference = stage.background.reference
        if not scene and not self.selected_frame_ready(bookmark):
            return
        hdr_tool = hdr_reader(reference) if scene and not registration else None
        choice = exif.selection() if exif is not None else None
        use_optics = optics is not None and optics.isChecked()
        target = Path(dialog.selectedFiles()[0]).absolute()
        if target.suffix.lower() != ".psd":
            stage.report("分层文件名必须以 .psd 结尾。")
            return
        try:
            target_stamp = destination_stamp(target)
        except OSError as error:
            stage.report(f"未能检查 PSD 的保存位置：{error}")
            return
        view = (dict(frozen_view) if frozen_view is not None else
                stage.export_view(scene_optics=use_optics, bookmark=bookmark))
        if registration:
            launcher, flags, source, repair, size, saved = registration
            calibration = saved["calibration"]
            view.update(view=list(size), aspect=list(size), camera=calibration["camera"],
                        objects=[item for item in view["objects"] if item["id"] in object_ids])
        metadata = None
        if choice is not None and choice.value:
            try:
                original = {**reference, "asset": str(source if registration else stage.background.source_path(reference))}
                metadata = rendered_tiff_exif(original, metadata_reader, *view["view"])
            except (OSError, ValueError, SyntaxError, TypeError, subprocess.CalledProcessError) as error:
                detail = "原背景的拍摄 EXIF 无法读取" if isinstance(error, subprocess.CalledProcessError) else str(error)
                stage.report(f"未导出 PSD：{detail}。也可关闭 EXIF 后再导出。")
                return
        try:
            self.working = TemporaryDirectory(prefix="bb-stage-psd-")
            self.publish = TemporaryDirectory(dir=target.parent, prefix=".bb-stage-psd-")
            directory = Path(self.working.name)
            self.target, self.target_stamp = target, target_stamp
            def output_written():
                if choice is not None:
                    choice.remember()
                return after_written() if after_written is not None else ""

            self.remember = output_written
            profile = linear_profile(directory)
            if scene and not registration and stage.background.image is not None and not hdr_tool:
                width, height = view["view"]
                write_backdrop(stage.background, directory, profile, width, height, view["aspect"])
            if metadata is not None:
                (directory / "capture-exif.tiff").write_bytes(metadata)
            subjects = ({item["id"] for item in view["objects"]} if object_ids is None else set(object_ids))
            labels = (view.pop("psdLayerNames") if frozen_view is not None else
                      {item["id"]: item["displayName"] for item in stage.objects
                       if item["id"] in subjects and item.get("displayName")})
            request = {**view, "capturePSD": str(directory), "psdLayerNames": labels,
                       "metricPSDDepth": metric_depth.isChecked()}
            if object_ids is not None:
                request.update(psdObjectIds=object_ids, trimPSD=trim)
                if visible_only is not None and visible_only.isChecked():
                    request["preservePSDSceneOcclusion"] = True
            if registration:
                (directory / "capture.json").write_text(json.dumps(
                    dict(width=size[0], height=size[1], nearest=calibration["nearestM"],
                         farthest=calibration["farthestM"], fixedDepthCalibration=True,
                         singleOpaqueSubject=len(subjects) == 1)))
                request["photoRegisteredPSD"] = True
                self.registration = (launcher, flags, source, repair, reference["sourceSHA256"],
                                     saved["near"]["code"], saved["far"]["code"])
                self.ready_to_capture(request)
                return
            if hdr_tool:
                source = stage.background.source_path(reference)
                linked = reference.get("depthEdit")
                repair = stage.background.depth.record_path(linked, pin=True) if linked else None
                self.prepare_photo(hdr_tool, source, reference["sourceSHA256"], request,
                                   stage.background.image, repair, crop_position(reference))
                return
        except (OSError, ValueError) as error:
            self.reset()
            stage.report(f"无法准备 PSD 输出：{error}")
            return
        self.ready_to_capture(request)

    def run_phase(self, executable, arguments, message, completed, *, request=None):
        """One background process at a time. Cancellation covers renderer and encoders."""
        self.process = process = QProcess(self.stage)
        if request is not None:
            payload = (json.dumps(request) + "\n").encode()

            def started():
                if self.canceled:
                    stop_stage_worker(process)
                    return
                process.write(payload)
                process.closeWriteChannel()

            process.started.connect(started)

        def finished(code, status):
            if self.process is not process:
                return
            self.process = None
            stderr = bytes(process.readAllStandardError()).decode(errors="replace").strip()
            stdout = bytes(process.readAllStandardOutput())
            reason = stderr or process.errorString()
            process.deleteLater()
            if self.canceled:
                if self.batch is not None:
                    self.finish_batch(canceled=True)
                else:
                    self.reset()
                    self.stage.report("已取消 PSD 导出；目标文件未改动。")
            elif self.batch is not None and self.batch.skipping:
                self.finished_batch_item(skipped=True)
            elif code or status != QProcess.NormalExit:
                self.failed(reason)
            else:
                try:
                    completed(stdout)
                except (OSError, ValueError, KeyError) as error:
                    self.failed(str(error))

        self.show_phase(message)
        process.finished.connect(finished)
        process.errorOccurred.connect(lambda error: finished(1, QProcess.CrashExit)
                                      if error == QProcess.FailedToStart else None)
        # The export never participates in the viewport's command queue. Give
        # the native editor preference when both EGL workers need CPU time.
        process.start("setsid", ["nice", "-n", "5", executable, *arguments])

    def show_phase(self, message):
        if batch := self.batch:
            path, _, _ = batch.jobs[batch.index]
            message += f" · {batch.index + 1} / {len(batch.jobs)}\n{path.name}"
            if self.progress is None:
                self.progress = SeparatePSDProgress(self.stage, self.skip_batch_item, self.cancel)
            self.progress.label.setText(message)
            self.progress.skip.setEnabled(not batch.skipping)
            self.progress.show()
            self.stage.report(message)
            return
        if self.progress is None:
            progress = self.progress = QProgressDialog(message, "取消导出", 0, 0, self.stage)
            progress.setWindowTitle("导出分层 PSD")
            progress.setWindowModality(Qt.NonModal)
            progress.setAttribute(Qt.WA_ShowWithoutActivating)
            progress.setAutoClose(False)
            progress.setAutoReset(False)
            progress.setMinimumDuration(350)
            progress.canceled.connect(self.cancel)
            progress.setValue(0)
        else:
            self.progress.setLabelText(message)
        self.stage.report(message)

    def prepare_photo(self, tool, source, digest, request, fallback, repair, position=CENTER_CROP):
        directory = Path(request["capturePSD"])

        def finished(_):
            self.hdr_backdrop = (directory / "backdrop-linear-p3.rgbf32").is_file()
            self.photo_disparity = any((directory / name).is_file() for name in (
                "photo-relative-disparity.u8", "photo-relative-disparity-edited.u8"))
            if not self.hdr_backdrop and fallback is not None:
                write_sdr_backdrop(fallback, directory, *request["view"], request["aspect"], position=position)
            self.ready_to_capture(request)

        args = ["prepare-psd-photo", str(source), digest, str(directory),
                *map(str, request["view"]), str(repair) if repair else "-"]
        if position != CENTER_CROP:
            args.extend(map(str, position))
        self.run_phase(tool, args,
                       "正在读取原照片的 HDR 与相对视差，仍可编辑场景…", finished)

    def ready_to_capture(self, request):
        renderer = Path(__file__).with_name("static_stage_renderer.py")
        message = ("正在渲染 PSD 原层、遮挡与当前镜头效果…" if request.get("sceneOptics")
                   else "正在逐物体渲染 PSD 原层与遮挡…")

        def rendered(stdout):
            lines = stdout.splitlines()
            if not lines:
                raise ValueError("PSD 渲染器没有返回图层。")
            result = json.loads(lines[-1])
            if not result.get("psdCapture"):
                raise ValueError(result.get("error", "PSD 渲染器没有返回图层。"))
            if self.registration is not None:
                self.prepare_registered()
            else:
                self.start_writer()

        self.run_phase(self.stage.render_python, ["-u", str(renderer)], message, rendered, request=request)

    def prepare_registered(self):
        launcher, flags, source, repair, identity, near, far = self.registration

        def finished(_):
            self.hdr_backdrop = self.photo_disparity = True
            self.start_writer()

        self.run_phase(launcher, [*flags, "prepare-registered-psd", str(source), identity,
                                  str(repair) if repair else "-", self.working.name, str(near), str(far)],
                       "正在将原照片 HDR 与遮挡应用于各物体的可编辑蒙版…", finished)

    def try_publish(self, result):
        original = self.target
        if self.target_stamp is None:
            try:
                save_new_file(result, original)
                return original
            except FileExistsError:
                pass
        elif self.target_stamp == destination_stamp(original):
            os.replace(result, original)  # The user confirmed replacement for this file.
            return original

        if self.progress is not None:
            self.progress.hide()
        suggested = original.with_stem(original.stem + " - 新成片")
        note = "目标在渲染期间已变化，未覆盖任何文件。成片已完成，另存不必重渲染。"
        while True:
            dialog = QFileDialog(self.stage, "PSD 已渲染 · 选择新的保存位置", str(suggested), "Photoshop 图像 (*.psd)")
            dialog.setOption(QFileDialog.DontUseNativeDialog)
            dialog.setOption(QFileDialog.DontConfirmOverwrite)
            dialog.setAcceptMode(QFileDialog.AcceptSave)
            dialog.setDefaultSuffix("psd")
            info = QLabel(note, dialog)
            info.setWordWrap(True)
            pane = dialog.layout()
            pane.addWidget(info, pane.rowCount(), 0, 1, pane.columnCount())
            if not dialog.exec():
                return None
            chosen = Path(dialog.selectedFiles()[0]).absolute()
            if chosen.suffix.lower() != ".psd":
                note = "分层文件名必须以 .psd 结尾。请重新选择，不必重渲染。"
                continue
            try:
                save_new_file(result, chosen)
                return chosen
            except FileExistsError:
                note = f"「{chosen.name}」已存在，未覆盖。请另取文件名。"
                suggested = chosen

    def start_writer(self):
        result = Path(self.publish.name) / "result.psd"

        def written(_):
            target = self.try_publish(result)
            if target is None:
                self.stage.report("已取消另存 PSD；所有目标文件均未改动。")
                self.reset()
                return
            note = self.remember() if self.remember is not None else ""
            extras = ((" · 已登记照片遮挡" if self.registration else "") +
                      (" · 原背景 HDR" if self.hdr_backdrop else "") +
                      (" · 照片相对视差" if self.photo_disparity else ""))
            self.stage.report(f"已导出 {target.name} · 分层 PSD{extras}" + note)
            self.reset()

        self.run_phase(str(self.stage.codec), ["write-psd", self.working.name, str(result)],
                       "正在写入 Float32 分层 PSD…", written)

    def start_batch_writer(self):
        result = Path(self.publish.name) / "result.psd"
        result.unlink(missing_ok=True)
        frame = Path(self.working.name) / "current"

        def written(_):
            batch = self.batch
            path, _, natural = batch.jobs[batch.index]
            while True:
                try:
                    save_new_file(result, path)
                    break
                except FileExistsError:
                    path = unoccupied_raster(natural, batch.reserved)
            batch.reserved.add(path)
            self.finished_batch_item(published=path)

        self.run_phase(str(self.stage.codec), ["write-psd", str(frame), str(result)],
                       "正在写入逐件 Float32 分层 PSD…", written)

    def cancel(self):
        if (process := self.process or self.batch_renderer) is not None:
            self.canceled = True
            stop_stage_worker(process)

    def reset(self):
        renderer, self.batch_renderer = self.batch_renderer, None
        if renderer is not None:
            renderer.blockSignals(True)
            stop_stage_worker(renderer)
            renderer.waitForFinished()
            renderer.deleteLater()
        self.registration = self.remember = None
        self.batch = None
        self.canceled = self.hdr_backdrop = self.photo_disparity = False
        progress, self.progress = self.progress, None
        if progress is not None:
            progress.hide()
            progress.deleteLater()
        for directory in (self.working, self.publish):
            if directory is not None:
                directory.cleanup()
        self.working = self.publish = None

    def close(self):
        if self.process is not None:
            process, self.process = self.process, None
            process.blockSignals(True)
            stop_stage_worker(process)
            process.waitForFinished()
            process.deleteLater()
        self.reset()

def write_backdrop(background, directory, profile, width, height, aspect):
    if background.wide_gamut:
        item = background.reference
        source, _ = open_picture(background.source_path(item), item["sourceSHA256"])
        # Do not route a wide-gamut original through the editor's SDR sRGB
        # image. Convert at 16 bits before the same original-frame crop.
        transparent = source.hasAlphaChannel()
        source_format = QImage.Format_RGBA64 if transparent else QImage.Format_RGBX64
        paint_format = QImage.Format_RGBA64_Premultiplied if transparent else QImage.Format_RGBX64
        source = source.convertToFormat(source_format).convertedToColorSpace(profile)
        image = cover(source, width, height, aspect, format=paint_format,
                      position=crop_position(item)).convertToFormat(source_format)
        filename = "backdrop-linear-p3.rgba16" if transparent else "backdrop-linear-p3.rgbx16"
        write_backdrop_pixels(directory / filename, image)
    else:
        write_sdr_backdrop(background.image, directory, width, height, aspect,
                           position=crop_position(background.reference))


def write_sdr_backdrop(image, directory, width, height, aspect, *, position=CENTER_CROP):
    rendered = cover(image, width, height, aspect, position=position).convertToFormat(QImage.Format_RGBA8888)
    write_backdrop_pixels(directory / "backdrop.rgba", rendered)


def write_backdrop_pixels(path, image):
    pixels = image.constBits()
    pixels.setsize(image.sizeInBytes())
    with path.open("wb") as stream:
        stream.write(memoryview(pixels))
