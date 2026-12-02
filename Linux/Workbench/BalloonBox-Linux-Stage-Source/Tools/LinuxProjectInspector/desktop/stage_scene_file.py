"""Filename and Save As options for the independent static scene formats."""
from pathlib import Path

from PyQt5.QtCore import Qt
from PyQt5.QtWidgets import (
    QCheckBox, QDialog, QDialogButtonBox, QFileDialog, QHBoxLayout, QLabel, QListWidget, QListWidgetItem, QPushButton,
    QVBoxLayout,
)


STAGE_SUFFIXES = (".bbstage", ".bbstagegz")
NATIVE_PROJECT_SUFFIXES = (".bbproj", ".bbprojgz")
STAGE_FILTER = "静态场景 (*.bbstage *.bbstagegz)"


class StageSaveDialog(QFileDialog):
    def __init__(self, stage, title, path):
        super().__init__(stage, title, str(path or "静态场景.bbstage"), STAGE_FILTER)
        self.setOption(QFileDialog.DontUseNativeDialog)
        # The typed name and the final suffix can differ. The workbench
        # confirms replacing the final destination, not this display name.
        self.setOption(QFileDialog.DontConfirmOverwrite)
        self.setAcceptMode(QFileDialog.AcceptSave)
        self.compress = QCheckBox("使用 gzip 压缩场景", self)
        self.compress.setToolTip("写为 .bbstagegz。无损，只改变文件封装，不改场景、背景原文件或外链。")
        self.compress.setChecked(bool(path and path.suffix.lower() == STAGE_SUFFIXES[1]))
        self.compress.toggled.connect(self.apply_extension)
        self.apply_extension()
        pane = self.layout()
        pane.addWidget(self.compress, pane.rowCount(), 0, 1, pane.columnCount())
        self.preview = QCheckBox("包含视口快照（供只读预览）", self)
        self.preview.setChecked(stage.include_viewport_preview)
        self.preview.setToolTip("保存当前完整画幅的缩小预览，也在本机桌面缩略图缓存生成小图。"
                                "若画面仍在刷新，只保存场景，不使用旧画面。"
                                "快照会显示可见背景，但不是原照片，不含拍摄 EXIF、HDR 或深度。")
        pane.addWidget(self.preview, pane.rowCount(), 0, 1, pane.columnCount())

    def output_suffix(self):
        return STAGE_SUFFIXES[int(self.compress.isChecked())]

    def destination(self, file):
        path, suffix = Path(file), self.output_suffix()
        if path.suffix.lower() == suffix:
            return path
        if path.suffix.lower() in STAGE_SUFFIXES:
            return path.with_suffix(suffix)
        return path.with_name(path.name + suffix)

    def apply_extension(self):
        self.setDefaultSuffix(self.output_suffix()[1:])
        if files := self.selectedFiles():
            path = Path(files[0])
            if not path.is_dir() and (target := self.destination(path)) != path:
                self.selectFile(str(target))


class ScenerySelectionDialog(QDialog):
    def __init__(self, stage, sources, name, *, check_all=False):
        super().__init__(stage)
        self.setWindowTitle("从场景挑选部分物体")
        self.resize(490, 390)
        layout = QVBoxLayout(self)
        if len(sources) == 1:
            source = QLabel(sources[0][0].name)
            source.setTextFormat(Qt.PlainText)
            layout.addWidget(source)
        note = QLabel("只复制勾选物体的原摆位、锚点和姿势；当前机位、灯光与背景不变。")
        note.setWordWrap(True)
        layout.addWidget(note)
        self.list = QListWidget()
        self.list.setAccessibleName("源场景物体")
        for group, (path, document) in enumerate(sources):
            if len(sources) > 1:
                caption = QListWidgetItem(path.name)
                caption.setFlags(Qt.NoItemFlags)
                caption.setToolTip(str(path))
                self.list.addItem(caption)
            selected = set(document.get("selectedObjectIds") or ()) or {document.get("selection")}
            for index, item in enumerate(document["objects"], 1):
                xyz = " / ".join(f"{1000*p:.1f}" for p in item["translationM"])
                hidden = "（已隐藏）" if item.get("hidden") else ""
                row = QListWidgetItem(f"{index} · {name(item)}{hidden}   ·   XYZ {xyz} mm")
                row.setData(Qt.UserRole, (group, item["id"]))
                row.setCheckState(Qt.Checked if check_all or item["id"] in selected else Qt.Unchecked)
                row.setToolTip(Path(item["asset"]).name)
                self.list.addItem(row)
        layout.addWidget(self.list)
        bulk = QHBoxLayout()
        for label, state in (("全选", Qt.Checked), ("清空", Qt.Unchecked)):
            button = QPushButton(label)
            button.setAutoDefault(False)
            button.clicked.connect(lambda _, value=state: self.set_all(value))
            bulk.addWidget(button)
        bulk.addStretch(1)
        layout.addLayout(bulk)
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        self.apply = buttons.button(QDialogButtonBox.Ok)
        self.apply.setText("导入所选")
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        layout.addWidget(buttons)
        self.list.itemChanged.connect(self.refresh)
        self.refresh()

    def chosen(self):
        return {self.list.item(i).data(Qt.UserRole) for i in range(self.list.count())
                if self.list.item(i).data(Qt.UserRole) is not None and self.list.item(i).checkState() == Qt.Checked}

    def set_all(self, state):
        previous = self.list.blockSignals(True)
        for i in range(self.list.count()):
            row = self.list.item(i)
            if row.data(Qt.UserRole) is not None:
                row.setCheckState(state)
        self.list.blockSignals(previous)
        self.refresh()

    def refresh(self):
        self.apply.setEnabled(bool(self.chosen()))
