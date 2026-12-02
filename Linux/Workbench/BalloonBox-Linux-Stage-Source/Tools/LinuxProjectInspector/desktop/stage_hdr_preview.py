"""Two presentations of one verified source, independent of export pixels."""
from pathlib import Path
from PyQt5.QtCore import QObject, QProcess, QSignalBlocker, QTemporaryDir
from PyQt5.QtGui import QColorSpace, QImage
from PyQt5.QtWidgets import QUndoCommand


class PhotoPresentationEdit(QUndoCommand):
    def __init__(self, preview, enabled):
        super().__init__("开启 HDR 高光预览" if enabled else "关闭 HDR 高光预览")
        self.preview, self.before, self.after = preview, preview.enabled, enabled

    def apply(self, enabled):
        self.preview.restore(enabled)
        self.preview.stage.refresh_photo_presentation()
        self.preview.stage.changed()

    def redo(self):
        self.apply(self.after)

    def undo(self):
        self.apply(self.before)


class StageHDRPreview(QObject):
    def __init__(self, background):
        super().__init__(background)
        self.background = background
        self.stage = background.stage
        self.enabled = True
        self.process = self.temporary = self.pair = None
        self.action = None

    def add_menu(self, menu):
        self.action = menu.addAction("HDR 高光预览（映射到 SDR）")
        self.action.setCheckable(True)
        self.action.setChecked(self.enabled)
        self.action.toggled.connect(self.change)
        self.describe()

    def describe(self):
        self.action.setEnabled(self.pair is not None)
        self.action.setToolTip(
            "比较原 SDR 底图与原 HDR 增益的 SDR 显示；开关随当前场景保存，可撤回。"
            "不改原图、深度或导出。"
            if self.pair else "需要带已核实增益的 Apple HEIC 和配套摄影工具。")

    def restore(self, enabled):
        self.enabled = enabled
        if self.action is not None:
            with QSignalBlocker(self.action):
                self.action.setChecked(enabled)

    def change(self, enabled):
        if self.enabled != enabled:
            self.stage.history.push(PhotoPresentationEdit(self, enabled))
            self.stage.history_actions()

    def image(self):
        return self.pair[int(self.enabled)] if self.pair else self.background.image

    def load(self):
        item = self.background.reference
        image = self.background.image
        companion = self.background.depth.command("BB_REGISTERED_PHOTO_EXPORT")
        if not (item and image is not None and companion and
                Path(item["asset"]).suffix.lower() in (".heic", ".heif")):
            return
        try:
            source = self.background.source_path(item)
        except (OSError, ValueError):
            return
        self.temporary = temporary = QTemporaryDir()
        self.process = process = QProcess(self)
        screen = self.stage.screen()
        width, height = self.stage.framing.preview_pixels()
        if screen is not None:
            ratio = screen.devicePixelRatio()
            width = max(width, round(screen.size().width() * ratio))
            height = max(height, round(screen.size().height() * ratio))

        def finish(ok):
            if process is not self.process:
                return
            self.process = self.temporary = None
            if ok:
                panes = tuple(QImage(temporary.filePath(name)) for name in ("base-sdr.ppm", "gain-sdr.ppm"))
                if not any(pane.isNull() for pane in panes):
                    # The Swift panes carry SDR transfer in the verified source
                    # Display P3 gamut. Convert to the stage's SDR display space.
                    display = []
                    for pane in panes:
                        pane.setColorSpace(QColorSpace(QColorSpace.DisplayP3))
                        display.append(pane.convertedToColorSpace(QColorSpace(QColorSpace.SRgb)))
                    self.pair = tuple(display)
                    self.stage.refresh_photo_presentation()
            temporary.remove()
            process.deleteLater()
            self.describe()

        process.finished.connect(lambda code, _: finish(code == 0))
        process.errorOccurred.connect(lambda error: finish(False) if error == QProcess.FailedToStart else None)
        process.start(companion, ["preview-compare", str(source), item["sourceSHA256"],
                                  temporary.path(), str(width), str(height)])

    def reset(self):
        process, temporary = self.process, self.temporary
        self.process = self.temporary = self.pair = None
        if process is not None:
            process.kill()
            process.waitForFinished()
            process.deleteLater()
        if temporary is not None:
            temporary.remove()
        if self.action is not None:
            self.describe()
