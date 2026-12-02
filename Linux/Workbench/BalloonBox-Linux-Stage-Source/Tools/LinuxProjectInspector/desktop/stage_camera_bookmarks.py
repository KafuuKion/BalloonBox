"""Name camera positions and optionally output framings within this document."""
from copy import deepcopy
from pathlib import Path
from unicodedata import normalize

from PyQt5.QtCore import Qt
from PyQt5.QtWidgets import (QCheckBox, QComboBox, QDialog, QDialogButtonBox, QFileDialog, QFormLayout,
                             QHBoxLayout, QInputDialog, QLabel, QLineEdit, QListWidget, QListWidgetItem,
                             QMessageBox, QPushButton, QUndoCommand, QVBoxLayout)

from stage_capture_metadata import CaptureMetadataOption, PNG_COMPRESSION, raster_quality_field
from stage_scene_file import STAGE_FILTER


def bookmark_name_key(name):
    # Match Swift String identity without changing what the user sees.
    return normalize("NFC", name)


class CameraBatchDialog(QDialog):
    def __init__(self, stage, cameras, frames, *, background, metadata_available,
                 heic_available=False, directory=None):
        super().__init__(stage)
        self.setWindowTitle("按保存机位批量导出场景照片")
        layout = QVBoxLayout(self)
        note = QLabel("为勾选的每个机位写一张完整场景照片，使用各自的画幅和镜头。"
                      "不会切换当前编辑机位；已有同名文件会保留。")
        note.setWordWrap(True)
        layout.addWidget(note)
        name = Path(background["asset"]).name if background is not None else "无"
        self.background_label = QLabel(f"本批背景：{name}")
        self.background_label.setTextFormat(Qt.PlainText)
        self.background_label.setWordWrap(True)
        layout.addWidget(self.background_label)
        self.cameras = camera_batch_list(self, cameras, frames)
        layout.addWidget(self.cameras)
        options = QFormLayout()
        self.output_format = QComboBox(self)
        self.output_format.setAccessibleName("机位成片格式")
        self.output_format.addItem("PNG（无损，可保留透明）", "png")
        self.output_format.addItem("JPEG（SDR，不含 HDR 或深度）", "jpeg")
        if heic_available:
            self.output_format.addItem("HEIC（SDR，不含 HDR 或深度）", "heic")
        options.addRow("成片格式", self.output_format)
        self.png_compression = QComboBox(self)
        self.png_compression.setAccessibleName("PNG 压缩（无损）")
        self.png_compression.setToolTip("压缩不改变成片的像素或透明度。")
        for key, (label, _) in PNG_COMPRESSION.items():
            self.png_compression.addItem(label, key)
        self.png_compression.setCurrentIndex(self.png_compression.findData(stage.png_compression()))
        png_label = QLabel(self.png_compression.accessibleName(), self)
        png_label.setBuddy(self.png_compression)
        options.addRow(png_label, self.png_compression)
        self.quality = {}
        for encoding in ("jpeg", "heic") if heic_available else ("jpeg",):
            field = raster_quality_field(stage, self, heic=encoding == "heic")
            label = QLabel(field.accessibleName(), self)
            label.setBuddy(field)
            options.addRow(label, field)
            self.quality[encoding] = label, field
        self.directory = directory
        folder = QHBoxLayout()
        self.folder_path = QLineEdit(str(directory) if directory is not None else "")
        self.folder_path.setReadOnly(True)
        self.folder_path.setAccessibleName("本批成片的输出文件夹")
        self.folder_path.setPlaceholderText("尚未选择输出文件夹")
        folder.addWidget(self.folder_path, 1)
        self.browse = QPushButton("选择文件夹…")
        self.browse.setAutoDefault(False)
        self.browse.clicked.connect(self.choose_directory)
        folder.addWidget(self.browse)
        options.addRow("输出文件夹", folder)
        layout.addLayout(options)

        def show_quality():
            chosen = self.output_format.currentData()
            png_label.setVisible(chosen == "png")
            self.png_compression.setVisible(chosen == "png")
            for encoding, (label, field) in self.quality.items():
                label.setVisible(encoding == chosen)
                field.setVisible(encoding == chosen)

        self.output_format.currentIndexChanged.connect(show_quality)
        show_quality()
        self.exif = CaptureMetadataOption(stage, self, available=metadata_available)
        if background is not None:
            layout.addWidget(self.exif)
        else:
            self.exif.hide()
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        self.confirm = buttons.button(QDialogButtonBox.Ok)
        self.confirm.setText("导出所选照片")
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        layout.addWidget(buttons)
        self.cameras.itemChanged.connect(self.refresh)
        self.refresh()
        self.resize(465, 330)

    def chosen(self):
        return checked_camera_indices(self.cameras)

    def selected_quality(self):
        row = self.quality.get(self.output_format.currentData())
        return row[1].value() if row else None

    def choose_directory(self):
        path = QFileDialog.getExistingDirectory(
            self, "选择机位成片文件夹", str(self.directory) if self.directory is not None else "")
        if path:
            self.directory = Path(path)
            self.folder_path.setText(path)
            self.refresh()

    def refresh(self):
        self.confirm.setEnabled(self.directory is not None and bool(self.chosen()))


def camera_batch_list(parent, cameras, frames):
    listing = QListWidget(parent)
    listing.setAccessibleName("要导出的保存机位")
    for camera, frame in zip(cameras, frames):
        if frame is None:
            row = QListWidgetItem(f"{camera['name']} · 自动画幅未就绪")
            row.setToolTip("原背景就绪后重新打开导出对话框，或选择已设固定画幅的机位。")
            row.setFlags(Qt.NoItemFlags)
        else:
            width, height = frame["view"]
            row = QListWidgetItem(f"{camera['name']} · {width} × {height}")
            row.setCheckState(Qt.Checked)
        listing.addItem(row)
    return listing


def checked_camera_indices(listing):
    return [index for index in range(listing.count())
            if listing.item(index).checkState() == Qt.Checked]


class SelectionCameraBatchDialog(QDialog):
    def __init__(self, stage, cameras, frames, subject_count):
        super().__init__(stage)
        self.setWindowTitle("按保存机位批量导出所选透明 PNG")
        layout = QVBoxLayout(self)
        note = QLabel(f"每个勾选机位合并导出所选的 {subject_count} 件物体，使用该机位的画幅和镜头。"
                      "背景和未选物体不写入；已有同名文件保留。")
        note.setWordWrap(True)
        layout.addWidget(note)
        self.cameras = camera_batch_list(self, cameras, frames)
        layout.addWidget(self.cameras)
        self.trim = QCheckBox("裁到物体（不勾选时保留各机位整画幅）")
        layout.addWidget(self.trim)
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        confirm = buttons.button(QDialogButtonBox.Ok)
        confirm.setText("选择导出文件夹…")
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        layout.addWidget(buttons)
        self.cameras.itemChanged.connect(lambda: confirm.setEnabled(bool(self.chosen())))
        self.resize(465, 330)

    def chosen(self):
        return checked_camera_indices(self.cameras)


def framing_description(row):
    framing = row.get("outputFraming")
    if framing is None:
        return "只恢复机位，保持当前画幅"
    if pixels := framing.get("framePixels"):
        return f"固定画幅 {pixels[0]} × {pixels[1]}"
    return "自动画幅（随当前原背景或窗口）"


class CameraImportDialog(QDialog):
    def __init__(self, stage, filename, stored, current):
        super().__init__(stage)
        self.setWindowTitle("从静态场景导入摄影机位")
        self.resize(480, 330)
        layout = QVBoxLayout(self)
        source = QLabel(filename)
        source.setTextFormat(Qt.PlainText)
        layout.addWidget(source)
        note = QLabel("把选中的机位加入此场景，可再切换。保留来源坐标与机位画幅；"
                      "不替换正在使用的机位、物体、背景或照片深度登记。重名时保留原机位。")
        note.setWordWrap(True)
        layout.addWidget(note)
        self.cameras = QListWidget()
        self.cameras.setAccessibleName("来源摄影机位")
        for row in stored + ([current] if current else []):
            display = QListWidgetItem(f"{row['name']} · {framing_description(row)}")
            display.setData(Qt.UserRole, row)
            display.setCheckState(Qt.Unchecked if stored and row is current else Qt.Checked)
            self.cameras.addItem(display)
        layout.addWidget(self.cameras)
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        self.confirm = buttons.button(QDialogButtonBox.Ok)
        self.confirm.setText("加入所选机位")
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        layout.addWidget(buttons)
        self.cameras.itemChanged.connect(lambda: self.confirm.setEnabled(bool(self.chosen())))

    def chosen(self):
        return [row.data(Qt.UserRole) for index in range(self.cameras.count())
                if (row := self.cameras.item(index)).checkState() == Qt.Checked]


class CameraBookmarkEdit(QUndoCommand):
    def __init__(self, bookmarks, title, after):
        super().__init__(title)
        self.bookmarks = bookmarks
        self.before, self.after = deepcopy(bookmarks.items), deepcopy(after)

    def redo(self):
        self.bookmarks.restore(self.after)
        self.bookmarks.stage.changed()

    def undo(self):
        self.bookmarks.restore(self.before)
        self.bookmarks.stage.changed()


class CameraBookmarks:
    def __init__(self, stage, menu):
        self.stage, self.items = stage, []
        self.save = menu.addAction("保存当前机位…", lambda: self.capture(False))
        self.save.setToolTip("只记录视角、焦段与光圈。调用时沿用当前输出画幅。")
        self.save_framed = menu.addAction("保存当前机位和画幅…", lambda: self.capture(True))
        self.save_framed.setToolTip("可一次恢复视角、焦段、光圈及当前固定画幅／自动模式。照片深度参考、灯光和布局不变。")
        self.save_selection = menu.addAction("从所选物体取景并保存机位…", lambda: self.capture(True, selected=True))
        self.save_selection.setToolTip("使用已载入可见所选物体和当前摄影镜头另存一张固定机位；不切换当前取景。")
        menu.addAction("从静态场景导入机位…", self.import_from_scene)
        self.views = menu.addMenu("切换到")
        self.rename = menu.addMenu("重命名机位")
        self.delete = menu.addMenu("删除机位")
        menu.aboutToShow.connect(self.refresh)

    def restore(self, items):
        self.items = deepcopy(items)

    def can_capture(self):
        c = self.stage.camera
        return c.get("focusM") is not None and c.get("fitSpanM") is not None

    def refresh(self):
        self.save.setEnabled(self.can_capture())
        self.save_framed.setEnabled(self.save.isEnabled())
        stage = self.stage
        self.save_selection.setEnabled(stage.import_batch is None
                                       and not stage.selected_framing_waits_for_photo(stage.camera)
                                       and any(not item.get("hidden") for item, _ in stage.loaded_selected()))
        for submenu in self.views, self.rename, self.delete:
            submenu.clear()
            submenu.setEnabled(bool(self.items))
        for row in self.items:
            name = row["name"]
            # Ampersands in user names are text, not Qt mnemonic shortcuts.
            label = name.replace("&", "&&")
            action = self.views.addAction(label)
            action.setToolTip(framing_description(row))
            action.triggered.connect(lambda _, item=row: self.stage.recall_camera(
                item["name"], item["camera"], item.get("outputFraming")))
            action = self.rename.addAction(label)
            action.triggered.connect(lambda _, chosen=name: self.rename_camera(chosen))
            self.delete.addAction(label, lambda chosen=name: self.remove(chosen))

    def record(self, title, items):
        self.stage.history.push(CameraBookmarkEdit(self, title, items))
        self.stage.history_actions()

    @staticmethod
    def available_source_views(source, filename):
        stored = source.get("cameraBookmarks") or []
        camera = source["camera"]
        current = None
        if camera.get("focusM") is not None and camera.get("fitSpanM") is not None:
            current = {"name": f"{Path(filename).stem} · 保存时机位", "camera": camera,
                       "outputFraming": {"framePixels": source["framePixels"]} if source.get("framePixels") else {}}
        return stored, current

    def import_from_scene(self):
        stage = self.stage
        filename, _ = QFileDialog.getOpenFileName(stage, "选择来源静态场景", str(stage.path.parent) if stage.path else "",
                                                  STAGE_FILTER)
        if not filename or (source := stage.read_stage(Path(filename))) is None:
            return
        stored, current = self.available_source_views(source, filename)
        if not stored and current is None:
            stage.report("来源场景没有可用摄影机位，当前场景未改变。")
            return
        chooser = CameraImportDialog(stage, Path(filename).name, stored, current)
        if not chooser.exec():
            return
        imported = self.source_additions(chooser.chosen())
        if not imported:
            stage.report("已包含所选摄影机位，当前场景未改变。")
            return
        self.record(f"导入 {len(imported)} 个摄影机位", self.items + imported)
        stage.report(f"已加入 {len(imported)} 个摄影机位；可一次撤回。当前机位未切换。")

    def source_additions(self, chosen):
        reserved = {bookmark_name_key(row["name"]) for row in chosen}
        known = {bookmark_name_key(row["name"]): row for row in self.items}
        imported = []
        for row in chosen:
            base = name = row["name"]
            key = bookmark_name_key(name)
            number = 1
            while key in known and known[key] != {**row, "name": known[key]["name"]}:
                number += 1
                name = f"{base} {number}"
                key = bookmark_name_key(name)
                while key in reserved:
                    number += 1
                    name = f"{base} {number}"
                    key = bookmark_name_key(name)
            if key not in known:
                added = {**row, "name": name}
                known[key] = added
                imported.append(added)
        return imported

    def capture(self, include_framing=False, *, selected=False):
        stage = self.stage
        if selected:
            if stage.import_batch is not None or stage.selected_framing_waits_for_photo(stage.camera):
                return
            stage.finish_for_view_change()
            camera = stage.selected_camera_target(stage.camera)
            if camera is None:
                return
        else:
            if not self.can_capture():
                return
            stage.viewport.finish_camera()
            camera = stage.camera
        camera = deepcopy(camera)
        pixels = stage.framing.target
        title = ("从所选物体取景并保存机位" if selected else
                 "保存摄影机位和画幅" if include_framing else "保存摄影机位")
        name, accepted = QInputDialog.getText(stage, title, "机位名称")
        name = name.strip()
        if not accepted or not name:
            return
        row = {"name": name, "camera": camera}
        if include_framing:
            row["outputFraming"] = {} if pixels is None else {"framePixels": list(pixels)}
        after = list(self.items)
        key = bookmark_name_key(name)
        for i, old in enumerate(after):
            if bookmark_name_key(old["name"]) == key:
                name = row["name"] = old["name"]
                if row == old:
                    return
                scope = ("当前机位和画幅" if include_framing else
                         "当前机位（不含画幅）" if "outputFraming" in old else "当前机位")
                if QMessageBox.question(stage, "更新同名机位", f"以{scope}替换「{name}」？可撤回。",
                                        QMessageBox.Yes | QMessageBox.Cancel, QMessageBox.Cancel) != QMessageBox.Yes:
                    return
                after[i] = row
                self.record(f"更新机位：{name}", after)
                return
        self.record(f"保存机位：{name}", [*after, row])

    def rename_camera(self, name):
        stage = self.stage
        title, accepted = QInputDialog.getText(stage, "重命名摄影机位", "新名称（不改变镜头和画幅）：", text=name)
        title = title.strip()
        if not accepted or not title or title == name:
            return
        before = self.items
        if not any(row["name"] == name for row in before):
            return
        # The Swift project codec compares names with Unicode equivalence.
        key = bookmark_name_key(title)
        if any(row["name"] != name and bookmark_name_key(row["name"]) == key for row in before):
            stage.report(f"已有同名机位「{title}」，原有机位均未改。")
            return
        after = [{**row, "name": title} if row["name"] == name else row for row in before]
        self.record(f"重命名机位：{name} → {title}", after)
        stage.report(f"已将机位「{name}」改名为「{title}」；镜头和画幅不变，可撤回。")

    def remove(self, name):
        after = [row for row in self.items if row["name"] != name]
        if after != self.items:
            self.record(f"删除机位：{name}", after)
