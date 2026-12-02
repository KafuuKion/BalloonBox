"""The actual stage undo stack, shown and navigable as a native Qt history."""
from PyQt5.QtWidgets import QHBoxLayout, QInputDialog, QLabel, QPushButton, QUndoView, QVBoxLayout, QWidget


class HistoryView(QUndoView):
    def __init__(self, stage):
        super().__init__(stage.history)
        self.stage = stage
        self.setEmptyLabel("可回到的最早状态")
        self.setToolTip("选择一步，直接回到该状态；也可选择后续步骤重做。")

    def finish_current_edit(self):
        self.stage.viewport.finish_anchor()
        self.stage.viewport.finish_handle()
        self.stage.viewport.finish_camera()
        self.stage.flush_transform()

    def mousePressEvent(self, event):
        self.finish_current_edit()
        super().mousePressEvent(event)

    def keyPressEvent(self, event):
        self.finish_current_edit()
        super().keyPressEvent(event)


class StageHistory(QWidget):
    setting = "history/undoLimit"

    def __init__(self, stage):
        super().__init__()
        self.stage = stage
        self.reset_limit()
        self.view = HistoryView(stage)
        self.step = QLabel()
        options = QPushButton("保留步数…")
        options.clicked.connect(self.choose_limit)
        header = QHBoxLayout()
        header.addWidget(self.step, 1)
        header.addWidget(options)
        layout = QVBoxLayout(self)
        layout.addLayout(header)
        layout.addWidget(self.view, 1)
        stage.history.indexChanged.connect(self.update_step)
        self.update_step()

    def update_step(self):
        stack = self.view.stack()
        if stack is None:
            return
        self.step.setText(f"当前第 {stack.index()} 步 · 共保留 {stack.count()} 步")

    def configured_limit(self):
        return self.stage.preferences.value(self.setting, 0, type=int)

    def reset_limit(self):
        # Qt sets its retention limit only on an empty stack.
        self.stage.history.setUndoLimit(self.configured_limit())

    def choose_limit(self):
        limit, ok = QInputDialog.getInt(
            self, "保留可撤回步数", "0 表示不限。已有的历史会保留，下次打开场景时应用新设置。",
            self.configured_limit(), 0, 2 ** 31 - 1)
        if not ok:
            return
        self.stage.preferences.setValue(self.setting, limit)
        self.stage.preferences.sync()
        if self.stage.history.count() == 0:
            self.reset_limit()
        else:
            self.stage.report("已记住保留步数；下次打开场景时生效。当前历史未改变。")
