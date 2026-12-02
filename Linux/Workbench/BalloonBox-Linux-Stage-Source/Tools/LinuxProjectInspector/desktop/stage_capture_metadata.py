"""Shared Linux photo-export options and save destinations."""
from dataclasses import dataclass
from pathlib import Path
import stat

from PyQt5.QtCore import QProcessEnvironment, QSettings, Qt
from PyQt5.QtWidgets import QCheckBox, QComboBox, QFileDialog, QLabel, QMessageBox, QSpinBox

CAPTURE_EXIF_KEY = "export/includesBackgroundExif"
SCENE_HEIC_QUALITY_KEY = "heic/sceneSDRQuality"
PNG_COMPRESSION_KEY = "png_compression"
# Qt's PNG writer uses a 0–100 compression scale. Leave the middle setting
# at the toolkit default to retain the existing speed/size trade-off.
PNG_COMPRESSION = {"fast": ("快速保存", 35), "balanced": ("平衡（默认）", -1), "small": ("更小文件", 100)}


def destination_version(path):
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(info.st_mode):
        raise ValueError("目标不是普通文件，请选用另一个文件名。")
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns


def confirm_raster_file(stage, path):
    try:
        version = destination_version(path)
    except (OSError, ValueError) as error:
        stage.report(f"未导出：{error}")
        return False, None
    if version is None:
        return True, None
    response = QMessageBox.question(stage, "替换现有成片？", f"要替换「{path.name}」吗？",
                                    QMessageBox.Yes | QMessageBox.Cancel, QMessageBox.Cancel)
    return response == QMessageBox.Yes, version


@dataclass(frozen=True)
class CaptureMetadataChoice:
    """Store the selection independently of its dialog-owned checkbox."""
    settings: QSettings
    value: bool | None

    def remember(self):
        if self.value is not None:
            self.settings.setValue(CAPTURE_EXIF_KEY, self.value)
        return self.value is True


class CaptureMetadataOption(QCheckBox):
    def __init__(self, stage, parent=None, *, available=True):
        super().__init__("包含原背景的拍摄 EXIF（可能含位置）", parent or stage)
        self.settings = stage.preferences
        self.setEnabled(available)
        self.setChecked(available and self.settings.value(CAPTURE_EXIF_KEY, True, type=bool))

    def selection(self):
        return CaptureMetadataChoice(self.settings, self.isChecked() if self.isEnabled() else None)

    def remember(self):
        return self.selection().remember()


def follow_scene_capture_background(stage, dialog, exif, can_copy, *, describe=None):
    """Ordinary stills use the scene at confirmation, even if a photo finishes importing."""
    background = stage.background
    label = QLabel(dialog)
    label.setTextFormat(Qt.PlainText)
    label.setWordWrap(True)
    pane = dialog.layout()
    pane.addWidget(label, pane.rowCount(), 0, 1, pane.columnCount())
    pref = exif.settings.value(CAPTURE_EXIF_KEY, True, type=bool)

    def refresh():
        nonlocal pref
        if exif.isEnabled():
            pref = exif.isChecked()
        reference = background.reference if background.image is not None else None
        available = can_copy(reference)
        exif.setEnabled(available)
        exif.setChecked(available and pref)
        shown = Path(reference["asset"]).name if reference else "无"
        label.setText(f"当前成片背景：{shown}")
        exif.setToolTip("仅复制当前成片背景的原拍摄信息。" if available else
                        "未载入可读取拍摄信息的原背景。")
        if describe is not None:
            describe(reference)

    background.picture_changed.connect(refresh)
    dialog.finished.connect(lambda _: background.picture_changed.disconnect(refresh))
    refresh()


@dataclass(frozen=True)
class CapturePNGChoice:
    capture: CaptureMetadataChoice
    compression: str
    crop: bool = False

    def remember(self):
        self.capture.settings.setValue(PNG_COMPRESSION_KEY, self.compression)
        return self.capture.remember(), self.compression


class NewPhotoDestination(QFileDialog):
    """Let the user correct a filename before discarding an existing exposure."""
    def __init__(self, stage, title, filename, name_filter, suffixes):
        super().__init__(stage, title, filename, name_filter)
        self.suffixes = suffixes
        self.setOption(QFileDialog.DontUseNativeDialog)
        self.message = QLabel(self)
        self.message.setWordWrap(True)
        form = self.layout()
        form.addWidget(self.message, form.rowCount(), 0, 1, form.columnCount())
        self.message.hide()

    def accept(self):
        files = self.selectedFiles()
        path = Path(files[0]) if files else None
        if path is not None and not path.is_dir():
            if path.exists() or path.is_symlink():
                self.message.setText("同名文件已存在；原文件不会被覆盖。请在这里换一个名字。")
            elif path.suffix.lower() not in self.suffixes:
                self.message.setText("请使用此格式的文件后缀：" + "、".join(self.suffixes) + "。")
            else:
                return super().accept()
            self.message.show()
            return
        return super().accept()


def photo_save_dialog(stage, title, filename, name_filter, suffixes, *, new_name, confirm_overwrite):
    dialog = (NewPhotoDestination(stage, title, filename, name_filter, suffixes) if new_name
              else QFileDialog(stage, title, filename, name_filter))
    dialog.setOption(QFileDialog.DontUseNativeDialog)
    dialog.setOption(QFileDialog.DontConfirmOverwrite, new_name or not confirm_overwrite)
    dialog.setAcceptMode(QFileDialog.AcceptSave)
    dialog.setDefaultSuffix(suffixes[0][1:])
    return dialog


def new_heic_destination(stage, title, filename):
    dialog = photo_save_dialog(stage, title, filename, "HEIC 图像 (*.heic)", (".heic",),
                               new_name=True, confirm_overwrite=False)
    return dialog.selectedFiles()[0] if dialog.exec() else ""


def capture_png_destination(stage, title, filename, *, confirm_overwrite=True, foreground=False, new_name=False,
                            fixed_crop=None):
    dialog = photo_save_dialog(stage, title, filename, "PNG 图像 (*.png)", (".png",),
                               new_name=new_name, confirm_overwrite=confirm_overwrite)
    exif = CaptureMetadataOption(stage, dialog, available=not foreground)
    compression = QComboBox(dialog)
    compression.setAccessibleName("PNG 压缩（无损）")
    compression.setToolTip("压缩不改变物体色彩或透明度。" if foreground else
                           "三档保持完全相同的 HDR 色彩、增益与深度；只影响保存时间和文件大小。")
    for key, (label, _) in PNG_COMPRESSION.items():
        compression.addItem(label, key)
    compression.setCurrentIndex(compression.findData(stage.png_compression()))
    pane = dialog.layout()
    pane.addWidget(QLabel("PNG 压缩（无损）", dialog), pane.rowCount(), 0)
    pane.addWidget(compression, pane.rowCount() - 1, 1)
    crop = QCheckBox("裁到实际可见的物体（取消勾选保留原照片整幅）", dialog)
    if foreground:
        exif.hide()
        crop.setChecked(fixed_crop is True)
        crop.setVisible(fixed_crop is None)
        if fixed_crop is None:
            pane.addWidget(crop, pane.rowCount(), 0, 1, pane.columnCount())
    else:
        crop.hide()
        pane.addWidget(exif, pane.rowCount(), 0, 1, pane.columnCount())
    if not dialog.exec():
        return "", None
    return dialog.selectedFiles()[0], CapturePNGChoice(exif.selection(), compression.currentData(),
                                                       foreground and crop.isChecked())


def raster_quality_field(stage, parent, *, heic=False):
    quality = QSpinBox(parent)
    quality.setAccessibleName("HEIC 画质" if heic else "JPEG 画质")
    quality.setRange(0, 100)
    quality.setSuffix("%")
    quality.setValue(stage.preferences.value(SCENE_HEIC_QUALITY_KEY if heic else "jpeg/quality", 90, type=int))
    return quality


def capture_jpeg_destination(stage, title, filename, *, note, available, confirm_overwrite=True, new_name=False):
    return capture_raster_destination(stage, title, filename, note=note, available=available,
                                      confirm_overwrite=confirm_overwrite, new_name=new_name)


def capture_raster_destination(stage, title, filename, *, note, available, confirm_overwrite=True, heic=False,
                               scene_metadata=None, new_name=False):
    name_filter = "HEIC 图像 (*.heic)" if heic else "JPEG 图像 (*.jpg *.jpeg)"
    dialog = photo_save_dialog(stage, title, filename, name_filter, (".heic",) if heic else (".jpg", ".jpeg"),
                               new_name=new_name, confirm_overwrite=confirm_overwrite)
    text = QLabel(note, dialog)
    text.setWordWrap(True)
    quality = raster_quality_field(stage, dialog, heic=heic)
    exif = CaptureMetadataOption(stage, dialog, available=available)
    if not available and stage.background.reference:
        exif.setToolTip("需要 Pillow，HEIC 背景还需要启用已构建的摄影伴侣。")
    pane = dialog.layout()
    pane.addWidget(text, pane.rowCount(), 0, 1, pane.columnCount())
    if scene_metadata is not None:
        follow_scene_capture_background(stage, dialog, exif, scene_metadata)
    pane.addWidget(QLabel(quality.accessibleName(), dialog), pane.rowCount(), 0)
    pane.addWidget(quality, pane.rowCount() - 1, 1)
    pane.addWidget(exif, pane.rowCount(), 0, 1, pane.columnCount())
    if not dialog.exec():
        return "", None, None
    return dialog.selectedFiles()[0], quality.value(), exif.selection()


def capture_environment(include, *, png_compression=None):
    environment = QProcessEnvironment.systemEnvironment()
    environment.insert("BB_EXPORT_CAPTURE_EXIF", "on" if include else "off")
    if png_compression is not None:
        environment.insert("BB_EXPORT_PNG_COMPRESSION", png_compression)
    else:
        environment.remove("BB_EXPORT_PNG_COMPRESSION")
    return environment
