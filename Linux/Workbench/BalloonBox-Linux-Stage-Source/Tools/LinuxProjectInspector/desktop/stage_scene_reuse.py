"""Reuse chosen parts of one saved stage as one editing operation."""
from copy import deepcopy
from pathlib import Path
import uuid

from PyQt5.QtCore import Qt
from PyQt5.QtWidgets import (QCheckBox, QComboBox, QDialog, QDialogButtonBox, QFileDialog, QFormLayout,
                             QLabel, QListWidget, QListWidgetItem, QTabWidget, QVBoxLayout, QWidget)

from stage_camera_bookmarks import framing_description
from stage_scene_file import STAGE_FILTER


class SceneReuseDialog(QDialog):
    def __init__(self, stage, path, source, object_name, stored_views, last_view):
        super().__init__(stage)
        self.setWindowTitle("从静态场景联合复用")
        self.resize(520, 390)
        layout = QVBoxLayout(self)
        label = QLabel(path.name)
        label.setTextFormat(Qt.PlainText)
        layout.addWidget(label)
        note = QLabel("勾选需要的部分，可一次撤回。不会打开来源项目或切换当前摄影机位、固定画幅和工作区。")
        note.setWordWrap(True)
        layout.addWidget(note)
        tabs = QTabWidget()
        layout.addWidget(tabs)
        self.objects = QListWidget()
        self.objects.setAccessibleName("来源物体")
        for item in source["objects"]:
            self.row(self.objects, object_name(item), item["id"], checked=True)
        tabs.addTab(self.objects, "物体与摆位")
        self.views = QListWidget()
        self.views.setAccessibleName("来源摄影机位")
        for view in stored_views + ([last_view] if last_view is not None else []):
            self.row(self.views, f"{view['name']} · {framing_description(view)}", view)
        tabs.addTab(self.views, "保存机位")
        self.photo = QComboBox()
        self.photo.addItem("保持当前背景", "keep")
        if reference := source.get("background"):
            self.photo.addItem(f"原背景：{Path(reference['asset']).name}", "photo")
            if reference.get("depthEdit") or reference.get("originalDepthRegistration"):
                self.photo.addItem("原背景、同源深度及照片登记", "depth")
        self.lighting = QCheckBox("使用来源完整灯光（替换场景灯、棚灯和全景）")
        self.lighting.setToolTip("只换灯光，不使用来源的相机或照片。")
        panel = QWidget()
        form = QFormLayout(panel)
        form.addRow("背景", self.photo)
        form.addRow(self.lighting)
        tabs.addTab(panel, "背景与灯光")
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        self.confirm = buttons.button(QDialogButtonBox.Ok)
        self.confirm.setText("应用所选内容")
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        layout.addWidget(buttons)
        self.objects.itemChanged.connect(self.update_confirm)
        self.views.itemChanged.connect(self.update_confirm)
        self.photo.currentIndexChanged.connect(self.update_confirm)
        self.lighting.toggled.connect(self.update_confirm)
        self.update_confirm()

    @staticmethod
    def row(widget, text, value, *, checked=False):
        row = QListWidgetItem(text)
        row.setData(Qt.UserRole, value)
        row.setCheckState(Qt.Checked if checked else Qt.Unchecked)
        widget.addItem(row)

    @staticmethod
    def selected(widget):
        return [row.data(Qt.UserRole) for index in range(widget.count())
                if (row := widget.item(index)).checkState() == Qt.Checked]

    def update_confirm(self):
        self.confirm.setEnabled(bool(self.selected(self.objects) or self.selected(self.views)
                                     or self.photo.currentData() != "keep" or self.lighting.isChecked()))


def choose_scene_reuse(stage, object_name):
    if stage.import_batch is not None:
        stage.report("请等当前模型导入完成后再复用场景。")
        return
    home = str(stage.path.parent) if stage.path else ""
    filename, _ = QFileDialog.getOpenFileName(stage, "选择要联合复用的静态场景", home, STAGE_FILTER)
    if not filename or (source := stage.read_stage(Path(filename))) is None:
        return
    bookmarks = stage.framing.camera_bookmarks
    stored, last = bookmarks.available_source_views(source, filename)
    options = SceneReuseDialog(stage, Path(filename), source, object_name, stored, last)
    if not options.exec():
        return
    objects = set(options.selected(options.objects))
    views = options.selected(options.views)
    lighting = options.lighting.isChecked()
    photo = options.photo.currentData()
    background = deepcopy(source["background"]) if photo != "keep" else None
    if photo == "photo":
        background.pop("depthEdit", None)
        background.pop("originalDepthRegistration", None)

    def commit(prepared=None):
        if stage.import_batch is not None:
            stage.report("此时正在添加模型；这次联合复用未改变场景。")
            return
        try:
            rig = stage.lights.source_rig(source, "replace", True, True) if lighting else None
        except (OSError, ValueError) as error:
            stage.report(f"未联合复用：{error} 当前场景未改。也可不选完整灯光。")
            return
        stage.finish_for_view_change()
        additions = bookmarks.source_additions(views)
        change_lighting = rig is not None and rig != stage.lights.rig_state()
        change_photo = background is not None and background != stage.background.reference
        if not (objects or additions or change_lighting or change_photo):
            stage.report("所选内容已存在；无需改动当前场景。")
            return
        stage.history.beginMacro("从静态场景联合复用")
        try:
            if objects:
                ids = {item_id: str(uuid.uuid4()).upper() for item_id in objects}
                incoming = [stage.new_instance(item, ids[item["id"]]) for item in source["objects"] if item["id"] in ids]
                stage.append_scenery(incoming, ids.get(source.get("selection"), incoming[0]["id"]))
            if additions:
                bookmarks.record("导入摄影机位", bookmarks.items + additions)
            if change_lighting:
                stage.lights.apply_source_rig(rig)
            if change_photo:
                stage.background.record("带入原背景与深度", background, prepared)
        finally:
            stage.history.endMacro()
        stage.history_actions()
        stage.report("已联合复用所选部分，可一次撤回；当前摄影机位未切换。")

    if background is not None and background != stage.background.reference:
        stage.background.prepare_stage_background(background, commit)
    else:
        commit()
