"""Named local shortcuts to the real portable VRM pose pipeline."""
from pathlib import Path

from PyQt5.QtCore import Qt
from PyQt5.QtWidgets import (QDialog, QDialogButtonBox, QHBoxLayout, QInputDialog,
                             QLabel, QListWidget, QPushButton, QVBoxLayout)

from stage_vrm_pose_ui import plan_pose_request, pose_tool_available, selected_pose, transferable_pose


SETTING = "vrmPoseLibrary/entries"


class PoseLibraryDialog(QDialog):
    def __init__(self, stage, actor):
        super().__init__(stage)
        self.setWindowTitle("本机人物姿势库")
        self.stage, self.actor = stage, actor
        self.entries = stage.preferences.value(SETTING, {})
        label = actor.get("displayName") or Path(actor["asset"]).name
        self.target = QLabel(f"应用到当前演员：{label}")
        self.target.setTextFormat(Qt.PlainText)
        self.target.setWordWrap(True)
        self.list = QListWidget()
        self.list.setAccessibleName("已命名的人物姿势")
        self.notice = QLabel("保存在当前 Linux 账户，可在不同场景复用。不复制原模型或动作。")
        self.notice.setTextFormat(Qt.PlainText)
        self.notice.setWordWrap(True)
        self.save = QPushButton("保存当前姿势…")
        self.save.clicked.connect(self.capture)
        self.copy = QPushButton("复制")
        self.copy.clicked.connect(self.duplicate)
        self.rename = QPushButton("重命名…")
        self.rename.clicked.connect(self.rename_pose)
        self.apply = QPushButton("应用到当前演员")
        self.apply.clicked.connect(self.accept)
        self.list.itemDoubleClicked.connect(lambda _: self.accept())
        self.list.currentItemChanged.connect(self.update_actions)
        controls = QHBoxLayout()
        for widget in (self.save, self.copy, self.rename):
            controls.addWidget(widget)
        buttons = QDialogButtonBox(QDialogButtonBox.Close)
        buttons.addButton(self.apply, QDialogButtonBox.AcceptRole)
        buttons.rejected.connect(self.reject)
        layout = QVBoxLayout(self)
        for widget in (self.target, self.list, self.notice):
            layout.addWidget(widget)
        layout.addLayout(controls)
        layout.addWidget(buttons)
        self.refresh()
        self.resize(420, 310)

    def selected_name(self):
        item = self.list.currentItem()
        return item.text() if item is not None else None

    def refresh(self, name=None):
        self.list.clear()
        names = sorted(self.entries, key=str.casefold)
        self.list.addItems(names)
        if names:
            self.list.setCurrentRow(names.index(name) if name is not None else 0)
        self.update_actions()

    def update_actions(self, *_):
        selected = self.selected_name() is not None
        for widget in (self.copy, self.rename, self.apply):
            widget.setEnabled(selected)

    def ask_name(self, title, existing=""):
        name, ok = QInputDialog.getText(self, title, "姿势名称：", text=existing)
        if not ok or not (name := name.strip()) or name == existing:
            return None
        if name in self.entries:
            self.notice.setText(f"已有「{name}」，请使用其他名称；现有姿势未覆盖。")
            return None
        return name

    def store(self, name):
        self.stage.preferences.setValue(SETTING, self.entries)
        self.stage.preferences.sync()
        self.refresh(name)
        self.notice.setText(f"已保存「{name}」。当前场景未修改。")

    def capture(self):
        current = selected_pose(self.stage, include_rest=True)
        if not current or current[0]["id"] != self.actor["id"]:
            self.notice.setText("当前人物尚未就绪，未记录姿势。")
            return
        if name := self.ask_name("保存当前姿势到本机列表"):
            actor, pose = current
            self.entries[name] = transferable_pose(actor, pose)
            self.store(name)

    def duplicate(self):
        if name := self.selected_name():
            base = duplicate = f"{name} 副本"
            number = 2
            while duplicate in self.entries:
                duplicate = f"{base} {number}"
                number += 1
            self.entries[duplicate] = self.entries[name]
            self.store(duplicate)

    def rename_pose(self):
        if (old := self.selected_name()) and (name := self.ask_name("重命名姿势", old)):
            self.entries[name] = self.entries.pop(old)
            self.store(name)

    def accept(self):
        if self.selected_name():
            super().accept()


def open_pose_library(stage):
    current = selected_pose(stage, include_rest=True)
    if not current:
        stage.report("先选中原模型已载入的人物。")
        return
    actor, _ = current
    dialog = PoseLibraryDialog(stage, actor)
    if not dialog.exec() or not pose_tool_available(stage):
        return
    name = dialog.selected_name()
    folder = stage.path.parent if stage.path else Path(actor["asset"]).parent
    if request := plan_pose_request(stage, [(name, folder, dialog.entries[name])], stage.objects, target_id=actor["id"]):
        request["poseTitle"] = f"应用命名姿势：{name}"
        stage.begin_asset_lookup(request, "正在核对人物原件和命名姿势；当前摆位暂不改动。")
