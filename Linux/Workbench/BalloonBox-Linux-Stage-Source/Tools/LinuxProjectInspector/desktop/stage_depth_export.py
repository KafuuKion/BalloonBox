"""Delegate only the authored-depth HDR photo workflow, not the stage render."""
import hashlib
import json
import os
from pathlib import Path
import signal

from PyQt5.QtCore import QObject, QProcess, QTemporaryDir, Qt
from PyQt5.QtWidgets import (QCheckBox, QComboBox, QDialog, QDialogButtonBox, QFileDialog,
                             QFormLayout, QLabel, QMessageBox, QProgressDialog, QSpinBox)
from stage_capture_metadata import (CaptureMetadataOption, capture_environment, capture_png_destination,
                                    destination_version)


def linked_inputs(link, item):
    source, record = link.verified_paths(item, pin=True)
    if record is None:
        return source, None, None, 1
    layer = None
    edit = json.loads(record.read_text(encoding="utf8"))
    authored = edit.get("projection")
    if authored:
        name, _ = QFileDialog.getOpenFileName(
            link.stage, f"定位记录中的原投影：{authored['sourceNameHint']}",
            str(Path(item["depthEdit"]["asset"]).parent), "透明投影 PNG (*.png)")
        if not name:
            return None
        layer = Path(name).absolute()
        with layer.open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != authored["pngSHA256"]:
                raise ValueError("所选 PNG 不是记录中的原投影。")
    return source, record, layer, edit.get("displayOrientation")


def stop_photo_process(process):
    if process.state() != QProcess.NotRunning:
        pid = int(process.processId())
        # Let the companion's shell/Python temporary-file handlers unwind.
        def stop_group(sig):
            if pid > 0:
                try:
                    os.killpg(pid, sig)
                    return
                except ProcessLookupError:
                    pass
            process.kill()
        stop_group(signal.SIGINT)
        if not process.waitForFinished(1500):
            stop_group(signal.SIGKILL)
            process.waitForFinished()


class DepthPhotoExport(QObject):
    def __init__(self, link):
        super().__init__(link)
        self.link = link
        self.stage = link.stage
        self.job = self.progress = None

    def launch(self, process, temporary, launcher, command, kind):
        self.job = process, temporary
        self.action.setEnabled(False)
        progress = self.progress = QProgressDialog(
            f"正在导出{kind}；仍可编辑场景。", "取消导出", 0, 0, self.stage)
        progress.setWindowTitle("独立照片导出")
        progress.setWindowModality(Qt.NonModal)
        progress.setAttribute(Qt.WA_ShowWithoutActivating)
        progress.setAutoClose(False)
        progress.setAutoReset(False)
        progress.setMinimumDuration(350)
        progress.canceled.connect(self.cancel)
        progress.setValue(0)
        # The launcher can spawn Swift and the encoder. Stop only this
        # export's group, not the editor, another job, or its input files.
        process.start("setsid", [launcher, *command])
        self.stage.report(f"正在导出{kind}，可继续编辑或取消导出。")

    def release(self):
        if self.job is None:
            return False
        (process, temporary), self.job = self.job, None
        progress, self.progress = self.progress, None
        process.blockSignals(True)
        stop_photo_process(process)
        process.deleteLater()
        progress.reset()
        progress.deleteLater()
        temporary.remove()
        self.describe(self.link.current())
        return True

    def cancel(self):
        if self.release():
            self.stage.report("已取消独立照片导出；未写入成片，也未更改导出偏好。")

    def close(self):
        self.release()


class DepthPNGExport(DepthPhotoExport):
    def add_menu(self, menu):
        self.action = menu.addAction("导出修正后的 HDR 背景／摄影合成 PNG…", self.choose)
        self.action.setToolTip("照片及记录内的原投影。不包含台架的物体、灯光、镜头或画幅。")

    def describe(self, item):
        self.action.setEnabled(item is not None and not self.link.missing_record() and self.job is None)
        self.action.setText("导出修正后的 HDR 背景／摄影合成 PNG…" if item and item.get("depthEdit")
                            else "导出保留原深度的 HDR PNG…")

    def choose(self):
        item = self.link.current()
        if self.job is not None or not item or self.link.missing_record():
            return
        launcher, arguments = self.link.configured_tool("BB_DEPTH_HDR_EXPORT")
        if not launcher:
            self.stage.report("请用 BB_DEPTH_HDR_EXPORT 指定独立 HDR 照片工具；静态场景仍可导出 SDR。")
            return
        try:
            inputs = linked_inputs(self.link, item)
        except (OSError, ValueError, KeyError, AttributeError) as error:
            self.stage.report(f"未导出 HDR 照片：{error}")
            return
        if not inputs:
            return
        source, record, layer, _ = inputs
        kind = "HDR 摄影合成" if layer else "修正深度的 HDR 背景" if record else "保留原深度的 HDR 背景"
        name, options = capture_png_destination(
            self.stage, f"导出{kind}（不含台架场景）",
            str(self.link.background.photo_destination(item, "-depth-hdr.png")), confirm_overwrite=False)
        if not name:
            return
        destination = Path(name).absolute()
        if not destination.suffix:
            destination = destination.with_suffix(".png")
        try:
            if (destination.suffix.lower() != ".png"
                    or (layer and destination.resolve() == layer.resolve())):
                raise ValueError("请选择新的 PNG 成片路径，不能覆盖原投影。")
            # Bind any explicit replacement to the file it was approved for.
            version = destination_version(destination)
            if version is not None and QMessageBox.question(
                    self.stage, "替换现有 PNG？", f"要用这次成片替换「{destination.name}」吗？",
                    QMessageBox.Yes | QMessageBox.Cancel, QMessageBox.Cancel) != QMessageBox.Yes:
                return
            self.start(launcher, arguments, source, record, layer, destination, kind, item, options, version)
        except (OSError, ValueError) as error:
            self.stage.report(f"未导出 HDR 照片：{error}")

    def start(self, launcher, arguments, source, record, layer, destination, kind, expected, options, version):
        # Publish only a successfully completed result; use the chosen volume.
        temporary = QTemporaryDir(str(destination.parent / ".bb-depth-hdr-XXXXXX"))
        if not temporary.isValid():
            self.stage.report("无法写入所选导出目录。")
            return
        output = Path(temporary.filePath("export.png"))
        process = QProcess(self)
        process.setProcessEnvironment(capture_environment(
            options.capture.value is True, png_compression=options.compression))

        def finish(code, status):
            if self.job is None or self.job[0] is not process:
                return
            try:
                if code or status != QProcess.NormalExit:
                    message = bytes(process.readAllStandardError()).decode(errors="replace").strip()
                    raise ValueError(message.splitlines()[-1] if message else "独立 HDR 照片工具未完成。")
                report = json.loads(bytes(process.readAllStandardOutput()).splitlines()[-1])
                if not report.get("publicFrame"):
                    raise ValueError("独立 HDR 照片工具没有返回成片。")
                width, height = report["publicFrame"]
                self.link.verify_capture_inputs(expected, source, record)
                if version is None:
                    try:
                        os.link(output, destination)
                    except FileExistsError:
                        raise ValueError("目标在导出时出现，原文件已保留；请选择另一个文件名。") from None
                elif destination_version(destination) != version:
                    raise ValueError("目标在导出时变化，原文件已保留；请重新选择文件。")
                else:
                    os.replace(output, destination)
                options.remember()
                self.stage.report(f"已导出{kind}：{destination.name}，{width} × {height}；不含台架场景。")
            except (OSError, ValueError, IndexError, KeyError, TypeError, AttributeError) as error:
                self.stage.report(f"HDR 照片未写入：{error}")
            finally:
                self.release()

        command = [*arguments, str(source), str(record) if record else "-", str(output)]
        if layer:
            command.extend(["--projection", str(layer)])
        process.finished.connect(finish)
        process.errorOccurred.connect(lambda error: finish(1, QProcess.CrashExit)
                                      if error == QProcess.FailedToStart else None)
        self.launch(process, temporary, launcher, command, kind)


class HEICOptions(QDialog):
    def __init__(self, stage, has_projection, orientation, *, scene_actor=False, original_depth=False, allow_sdr=False):
        super().__init__(stage)
        self.setWindowTitle("导出保留深度的 HEIC" if allow_sdr else
                            "导出保留原深度的 HDR HEIC" if original_depth else "导出带修正深度的 HDR HEIC")
        self.settings = stage.preferences
        # Keep the output choice independent from ordinary background exports.
        previous_profile = "heic/registeredProfile" if scene_actor else "heic/profile"
        self.profile_key = "heic/registeredDepthColorProfile" if allow_sdr else previous_profile
        self.profile = QComboBox()
        self.profile.addItem("Display P3 / PQ · 10 位 4:4:4", "p3-444")
        self.profile.addItem("Main 10 设备候选 · BT.2020 / PQ · 10 位 4:2:0", "main10")
        if allow_sdr:
            self.profile.addItem("SDR sRGB · 8 位 · 保留深度", "sdr-depth")
        self.quality = QSpinBox()
        self.quality.setRange(0, 100)
        self.quality.setSuffix("%")
        self.lossless = QCheckBox("保留 10 位颜色码")
        self.lossless.setChecked(self.settings.value("heic/p3Lossless", True, type=bool))
        self.exif = CaptureMetadataOption(stage, self)
        self.profile_note = QLabel()
        self.qualities = {name: self.settings.value(f"heic/{name}Quality", 97, type=int)
                          for name in ("p3-444", "main10", "sdr-depth")}
        self.active = None

        form = QFormLayout(self)
        subject = "原背景与该记录的原投影" if has_projection else "原背景照片"
        scope = f"{subject}，不包含静态台架场景。" if not scene_actor else "原背景和已登记的所选物体。"
        frame = ("按原照实际画幅导出" if original_depth else
                 "按记录顺时针旋转 90°，以实际画幅导出" if orientation == 6 else "按记录的实际画幅导出")
        depth = "原照片深度" if original_depth else "修正深度"
        if scene_actor:
            depth += "和可见物体的深度"
        note = QLabel(f"{frame}{scope}\n"
                      f"各档均保留{depth}；不会修改 HDR 原片。尚未验证 Apple 照片或 iPhone 景深锁屏。")
        note.setWordWrap(True)
        form.addRow(note)
        form.addRow("主图格式", self.profile)
        form.addRow(self.profile_note)
        form.addRow(self.lossless)
        form.addRow("颜色画质", self.quality)
        form.addRow(self.exif)
        buttons = QDialogButtonBox(QDialogButtonBox.Save | QDialogButtonBox.Cancel)
        buttons.button(QDialogButtonBox.Save).setText("选择保存位置…")
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        form.addRow(buttons)
        choice = self.profile.findData(self.settings.value(self.profile_key, self.settings.value(previous_profile, "p3-444")))
        self.profile.setCurrentIndex(max(choice, 0))
        self.profile.currentIndexChanged.connect(self.update_profile)
        self.lossless.toggled.connect(self.update_quality)
        self.update_profile()

    def update_profile(self):
        if self.active:
            self.qualities[self.active] = self.quality.value()
        self.active = self.profile.currentData()
        self.quality.setValue(self.qualities[self.active])
        self.lossless.setVisible(self.active == "p3-444")
        self.profile_note.setText("保码不代表源照片的增益图被复制。"
                                  if self.active == "p3-444"
                                  else "使用真实 SDR 原底色和已登记遮挡；深度保持无损。"
                                  if self.active == "sdr-depth"
                                  else "转换至 BT.2020 并降低色度采样；颜色不无损。")
        self.update_quality()

    def update_quality(self):
        self.quality.setEnabled(self.active != "p3-444" or not self.lossless.isChecked())

    def choice(self):
        active, lossless, exif = self.active, self.lossless.isChecked(), self.exif.selection()
        quality, settings, profile_key = self.quality.value(), self.settings, self.profile_key
        keep_codes = active == "p3-444" and lossless

        def remember():
            # Other exports may finish while this job runs. Save only the
            # controls actually used, not the dialog's inactive profile values.
            if not keep_codes:
                settings.setValue(f"heic/{active}Quality", quality)
            if active == "p3-444":
                settings.setValue("heic/p3Lossless", lossless)
            settings.setValue(profile_key, active)
            exif.remember()

        return (active, "lossless" if keep_codes else str(quality), "on" if exif.value else "off"), remember

    def selection(self):
        arguments, remember = self.choice()
        remember()
        return arguments


class DepthHEICExport(DepthPhotoExport):
    def add_menu(self, menu):
        self.action = menu.addAction("导出带修正深度的 HDR HEIC…", self.choose)
        self.action.setToolTip("原照片和记录中的原投影；不包含静态台架场景。")

    def describe(self, item):
        self.action.setEnabled(item is not None and not self.link.missing_record() and self.job is None)
        self.action.setText("导出带修正深度的 HDR HEIC…" if item and item.get("depthEdit")
                            else "导出保留原深度的 HDR HEIC…")

    def choose(self):
        item = self.link.current()
        if self.job is not None or not item or self.link.missing_record():
            return
        launcher, arguments = self.link.configured_tool("BB_DEPTH_HEIC_EXPORT")
        if not launcher:
            self.stage.report("未配置 HEIC 照片导出工具；PNG 和静态场景导出仍可用。")
            return
        try:
            inputs = linked_inputs(self.link, item)
            if not inputs:
                return
            source, record, layer, orientation = inputs
            options = HEICOptions(self.stage, bool(layer), orientation, original_depth=record is None)
            if not options.exec():
                return
            name, _ = QFileDialog.getSaveFileName(
                self.stage, options.windowTitle(), str(self.link.background.photo_destination(item, "-depth-hdr.heic")),
                "HDR HEIC 图像 (*.heic)", options=QFileDialog.DontConfirmOverwrite)
            if not name:
                return
            destination = Path(name).absolute()
            if not destination.suffix:
                destination = destination.with_suffix(".heic")
            if destination.suffix.lower() != ".heic":
                raise ValueError("成片需使用 .heic 扩展名。")
            if destination.exists() or destination.is_symlink():
                raise ValueError("该文件已经存在；请选择新的文件名，不覆盖已有文件。")
            self.start(launcher, arguments, source, record, layer, destination, options.choice(), item)
        except (OSError, ValueError, KeyError, AttributeError) as error:
            self.stage.report(f"未导出 HDR HEIC：{error}")

    def start(self, launcher, arguments, source, record, layer, destination, options, expected):
        temporary = QTemporaryDir(str(destination.parent / ".bb-depth-heic-XXXXXX"))
        if not temporary.isValid():
            raise ValueError("无法写入所选导出目录。")
        output = Path(temporary.filePath("export.heic"))
        # The companion CLI also remembers flags. Give this job its own settings
        # so concurrent windows or standalone CLI use cannot change its choices.
        (profile, quality, exif), remember = options
        env = capture_environment(exif == "on")
        env.insert("XDG_CONFIG_HOME", temporary.filePath("preferences"))
        env.insert("TMPDIR", temporary.path())
        process = QProcess(self)
        process.setProcessEnvironment(env)
        title = "Main 10" if profile == "main10" else "P3/PQ 4:4:4"

        def finish(code, status):
            if self.job is None or self.job[0] is not process:
                return
            try:
                if code or status != QProcess.NormalExit:
                    message = bytes(process.readAllStandardError()).decode(errors="replace").strip()
                    reason = message.splitlines()[-1] if message else process.errorString()
                    if reason == "AssertionError":
                        reason = "配套 HEIC 导出器未支持这份照片或深度记录的画幅；仍可尝试 HDR PNG。"
                    raise ValueError(reason)
                report = json.loads(bytes(process.readAllStandardOutput()).splitlines()[-1])
                width, height, _ = report["nativeColor"]
                dw, dh, _ = report["nativeDepth"]
                self.link.verify_capture_inputs(expected, source, record)
                os.link(output, destination)  # Same volume; never replace an existing or racing result.
                remember()
                summary = (f"已导出 HDR HEIC：{destination.name}，{title}，{width} × {height}；"
                           f"深度 {dw} × {dh}。不含台架场景。")
                self.stage.report(summary)
            except (OSError, ValueError, IndexError, KeyError, TypeError) as error:
                self.stage.report(f"HDR HEIC 未写入：{error}")
            finally:
                self.release()

        command = [*arguments, str(source), str(record) if record else "-", str(output), "--profile", profile,
                   "--quality", quality, "--exif", exif]
        if layer:
            command.extend(["--projection", str(layer)])
        process.finished.connect(finish)
        process.errorOccurred.connect(lambda error: finish(1, QProcess.CrashExit)
                                      if error == QProcess.FailedToStart else None)
        self.launch(process, temporary, launcher, command, f"{title} HDR HEIC")
