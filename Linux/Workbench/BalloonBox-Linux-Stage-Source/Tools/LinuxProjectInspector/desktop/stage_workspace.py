"""Manage reusable dock layouts and allow a static scene to remember its own."""
from copy import deepcopy
from dataclasses import dataclass

from PyQt5 import sip
from PyQt5.QtCore import QByteArray, QTimer, Qt
from PyQt5.QtWidgets import (QAction, QApplication, QDialog, QDialogButtonBox, QDockWidget, QFrame, QHBoxLayout,
                             QInputDialog, QLabel, QListWidget, QMenu, QPushButton, QScrollArea, QSizePolicy,
                             QToolButton, QUndoCommand, QVBoxLayout, QWidget)


@dataclass
class WindowLayoutState:
    layout: QByteArray
    startup_isolated: bool


class WorkspaceLayoutEdit(QUndoCommand):
    def __init__(self, workspace, label, before, after):
        super().__init__(label)
        self.workspace, self.before, self.after = workspace, before, after
        self.already_applied = True

    def redo(self):
        if self.already_applied:
            self.already_applied = False
        else:
            self.workspace.restore_window_layout(self.after)

    def undo(self):
        self.workspace.restore_window_layout(self.before)


class ProjectWorkspaceEdit(QUndoCommand):
    def __init__(self, workspace, state):
        super().__init__("记录场景的工作区布局" if state is not None else "取消场景的工作区布局")
        self.workspace = workspace
        self.before, self.after = workspace.project_state, state

    def apply(self, state):
        self.workspace.set_project_state(state)
        self.workspace.stage.changed()

    def redo(self):
        self.apply(self.after)

    def undo(self):
        self.apply(self.before)


class ProjectEditingViewEdit(QUndoCommand):
    def __init__(self, workspace, state):
        super().__init__("记录此场景的摆位视角" if state is not None else "取消记录此场景的摆位视角")
        self.workspace = workspace
        self.before = deepcopy(workspace.project_editing_view)
        self.after = deepcopy(state)

    def apply(self, state):
        self.workspace.set_project_editing_view(state)
        self.workspace.stage.changed()

    def redo(self):
        self.apply(self.after)

    def undo(self):
        self.apply(self.before)


class NamedWorkspaceDialog(QDialog):
    def __init__(self, stage, layouts):
        super().__init__(stage)
        self.original = layouts
        self.layouts = dict(layouts)
        self.setWindowTitle("管理命名布局")
        layout = QVBoxLayout(self)
        note = QLabel("只管理此工作台的命名布局，不改变当前分栏或场景中保存的布局。")
        note.setWordWrap(True)
        layout.addWidget(note)
        self.names = QListWidget()
        self.names.setAccessibleName("已保存的工作台布局")
        layout.addWidget(self.names)
        actions = QHBoxLayout()
        self.rename = QPushButton("重命名…")
        self.rename.clicked.connect(self.rename_current)
        self.remove = QPushButton("移除命名布局")
        self.remove.clicked.connect(self.remove_current)
        for action in (self.rename, self.remove):
            action.setAutoDefault(False)
            actions.addWidget(action)
        actions.addStretch()
        layout.addLayout(actions)
        self.note = QLabel()
        self.note.setWordWrap(True)
        layout.addWidget(self.note)
        buttons = QDialogButtonBox(QDialogButtonBox.Save | QDialogButtonBox.Cancel)
        self.save = buttons.button(QDialogButtonBox.Save)
        self.save.setText("保存变更")
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        layout.addWidget(buttons)
        self.names.currentItemChanged.connect(self.update_controls)
        self.populate()

    def populate(self, selected=None, index=0):
        self.names.clear()
        names = sorted(self.layouts)
        self.names.addItems(names)
        if names:
            self.names.setCurrentRow(names.index(selected) if selected in self.layouts else min(index, len(names) - 1))
        self.update_controls()
        self.save.setEnabled(self.layouts != self.original)

    def update_controls(self):
        chosen = self.names.currentItem() is not None
        self.rename.setEnabled(chosen)
        self.remove.setEnabled(chosen)

    def rename_current(self):
        old = self.names.currentItem().text()
        name, confirmed = QInputDialog.getText(self, "重命名工作区布局", "新名称：", text=old)
        if not confirmed or not (name := name.strip()) or name == old:
            return
        if name in self.layouts:
            self.note.setText("已有同名布局。请另取名称，原布局未改。")
            return
        self.layouts[name] = self.layouts.pop(old)
        self.note.clear()
        self.populate(selected=name)

    def remove_current(self):
        index = self.names.currentRow()
        del self.layouts[self.names.currentItem().text()]
        self.note.setText("保存变更后移除命名项；取消可保留。")
        self.populate(index=index)


class StageWorkspace(QToolButton):
    def __init__(self, stage, viewport, object_list, properties, history, lights, preferences):
        super().__init__(stage)
        self.stage, self.preferences = stage, preferences
        viewport.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Ignored)
        stage.setCentralWidget(viewport)
        stage.setDockNestingEnabled(True)
        object_panel = QWidget()
        object_layout = QVBoxLayout(object_panel)
        object_layout.setContentsMargins(0, 0, 0, 0)
        object_layout.setSpacing(2)
        object_layout.addWidget(stage.selection_sets)
        object_layout.addWidget(object_list, 1)
        self.objects = self.dock("场景物体", "stageObjects", object_panel)
        property_scroll = QScrollArea()
        property_scroll.setFrameShape(QFrame.NoFrame)
        property_scroll.setWidgetResizable(True)
        property_scroll.setWidget(properties)
        self.properties = self.dock("物体属性", "stageProperties", property_scroll)
        stage.splitDockWidget(self.objects, self.properties, Qt.Vertical)
        stage.resizeDocks([self.objects, self.properties], [190, 390], Qt.Vertical)
        stage.resizeDocks([self.objects], [245], Qt.Horizontal)
        self.history = self.dock("历史记录", "stageHistory", history, Qt.BottomDockWidgetArea)
        self.history.hide()
        self.lights = self.dock("灯光", "stageLights", lights, Qt.RightDockWidgetArea)
        self.lights.hide()
        self.default_state = stage.saveState(1)
        self.focus_before = self.project_state = None
        self.startup_isolated = False
        self.startup_seen = None
        self.focus_docks = (self.objects, self.properties, self.history, self.lights)
        self.focus_panes = (
            (viewport, viewport), (self.objects, object_list),
            (self.properties, stage.fields["translationM", 0]),
            (self.history, history.view), (self.lights, lights.studio),
        )
        self.last_pane_focus = {}
        for control, title in ((viewport, "三维编辑视口"), (object_list, "场景物体列表"),
                               (property_scroll, "物体属性"), (history.view, "场景操作历史"),
                               (lights.list, "场景灯光列表")):
            if not control.accessibleName():
                control.setAccessibleName(title)
        for panel in self.focus_docks:
            panel.visibilityChanged.connect(lambda shown, d=panel: self.panel_requested(d) if shown else None)

        self.setText("工作区")
        self.setToolButtonStyle(Qt.ToolButtonTextOnly)
        self.setPopupMode(QToolButton.InstantPopup)
        menu = QMenu(self)
        menu.addAction("摆位 · 默认布局", lambda: self.apply_layout(self.default_state, "默认布局"))
        self.focus_action = QAction("专注视图 · 只显示视口", self, checkable=True)
        self.focus_action.setShortcut("Ctrl+Space")
        self.focus_action.triggered.connect(self.toggle_focus_view)
        stage.addAction(self.focus_action)
        menu.addAction(self.focus_action)
        for words, key, direction in (("下一个可见工作区区域", "F6", 1),
                                      ("上一个可见工作区区域", "Shift+F6", -1)):
            action = menu.addAction(words)
            action.setShortcut(key)
            action.triggered.connect(lambda _, step=direction: self.cycle_focus(step))
            stage.addAction(action)
        menu.addSeparator()
        self.panel_actions = {}
        for panel in self.focus_docks:
            actual = panel.toggleViewAction()
            action = self.panel_actions[panel] = QAction(actual.text(), self, checkable=True)
            action.setChecked(actual.isChecked())
            actual.changed.connect(lambda source=actual, target=action: target.setChecked(source.isChecked()))
            action.triggered.connect(lambda visible, target=panel: self.toggle_panel(target, visible))
            menu.addAction(action)
        menu.addSeparator()
        self.saved = menu.addMenu("命名布局")
        self.quick_layout_action = menu.addAction("快速选择命名布局…", self.choose_named)
        self.quick_layout_action.setShortcut("F8")
        self.quick_layout_action.setToolTip("只切换当前文稿的分栏，不改变摆位视角或摄影监看。")
        stage.addAction(self.quick_layout_action)
        menu.addAction("将当前布局保存为…", self.name_layout)
        self.manage_named = menu.addAction("管理命名布局…", self.manage_layouts)
        startup = menu.addAction("将当前分栏设为启动布局", self.choose_startup_layout)
        startup.setToolTip("固定启动时的分栏。之后切换命名布局不会覆盖它。")
        self.follow_recent = menu.addAction("启动时跟随最近布局", self.follow_recent_layout)
        self.follow_recent.setToolTip("取消固定的启动布局，不改变当前分栏。")
        self.project = menu.addMenu("此场景的布局")
        self.capture_project = self.project.addAction("记录当前分栏并随场景保存")
        self.capture_project.triggered.connect(self.capture_project_layout)
        self.recall_project = self.project.addAction("恢复此场景记录的分栏")
        self.recall_project.triggered.connect(lambda: self.apply_layout(self.project_state, "此场景", scene=True))
        self.clear_project = self.project.addAction("取消随场景保存布局")
        self.clear_project.triggered.connect(lambda: self.edit_project_layout(None))
        self.set_project_state(None)
        editing_view = menu.addMenu("此场景的摆位视角")
        self.capture_editing = editing_view.addAction("记录当前摆位视角与监看", self.capture_project_editing_view)
        self.capture_editing.setToolTip("供下次打开恢复；只记录独立摆位视角和普通摄影监看的开关，不改成片。")
        editing_view.setToolTipsVisible(True)
        self.recall_editing = editing_view.addAction("恢复记录的摆位视角", self.recall_project_editing_view)
        self.clear_editing = editing_view.addAction("取消随场景记录摆位视角",
                                                   lambda: self.edit_project_editing_view(None))
        editing_view.aboutToShow.connect(lambda: self.capture_editing.setEnabled(stage.inspection_camera is not None))
        self.set_project_editing_view(None)
        menu.aboutToShow.connect(self.populate_saved_menu)
        self.setMenu(menu)
        self.populate_saved_menu()

    def dock(self, title, object_name, widget, area=Qt.LeftDockWidgetArea):
        panel = QDockWidget(title, self.stage)
        panel.setObjectName(object_name)
        panel.setFeatures(QDockWidget.DockWidgetClosable | QDockWidget.DockWidgetMovable)
        panel.setWidget(widget)
        self.stage.addDockWidget(area, panel)
        return panel

    def cycle_focus(self, step):
        # Tab traverses controls inside a region. F6 moves between the
        # currently visible regions without opening or moving any dock.
        panes = [(pane, entry) for pane, entry in self.focus_panes
                 if pane.isVisible() and not pane.visibleRegion().isEmpty()]
        if not panes:
            return

        focused = self.stage.focusWidget()
        index = next((i for i, (pane, _) in enumerate(panes)
                      if focused is not None and (pane is focused or pane.isAncestorOf(focused))), None)
        if index is None:
            next_index = 0 if step > 0 else len(panes) - 1
        else:
            self.last_pane_focus[panes[index][0]] = focused
            next_index = (index + step) % len(panes)
        pane, first = panes[next_index]
        fallback = pane.widget() if isinstance(pane, QDockWidget) else pane
        for target in (self.last_pane_focus.get(pane), first, fallback):
            if target is self.stage.lights.list and self.stage.lights.selection is None:
                continue  # Qt would select the first lamp merely on focus.
            if (target is not None and not sip.isdeleted(target) and target.isVisible()
                    and target.isEnabled() and target.focusPolicy() != Qt.NoFocus
                    and not target.visibleRegion().isEmpty()):
                target.setFocus(Qt.ShortcutFocusReason)
                return

    def toggle_focus_view(self, focus):
        if not focus:
            self.leave_focus_view()
            return
        previous = QApplication.focusWidget()
        self.focus_before = (self.stage.saveState(1), previous)
        self.focus_action.setText("退出专注视图 · 恢复面板")
        for panel in self.focus_docks:
            panel.hide()
        self.stage.centralWidget().setFocus(Qt.ShortcutFocusReason)

    def clear_focus_view(self):
        previous, self.focus_before = self.focus_before, None
        self.focus_action.setChecked(False)
        self.focus_action.setText("专注视图 · 只显示视口")
        return previous

    def leave_focus_view(self, requested_panel=None):
        previous = self.clear_focus_view()
        if previous is None:
            return
        state, widget = previous
        self.stage.restoreState(state, 1)
        if requested_panel is not None:
            requested_panel.show()
            requested_panel.raise_()
        elif widget is not None and not sip.isdeleted(widget) and widget.isVisible():
            widget.setFocus(Qt.ShortcutFocusReason)

    def panel_requested(self, panel):
        # Wait for Qt to finish the dock toggle before restoring its saved layout.
        before = self.focus_before
        if before is not None:
            QTimer.singleShot(0, lambda: self.leave_focus_view(panel)
                              if self.focus_before is before and panel.isVisible() else None)

    def effective_layout(self):
        return self.focus_before[0] if self.focus_before is not None else self.stage.saveState(1)

    def restore_layout(self, state):
        self.clear_focus_view()
        return self.stage.restoreState(state, 1)

    def window_layout(self):
        return WindowLayoutState(self.effective_layout(), self.startup_isolated)

    def project_private_layout(self):
        return self.startup_isolated or self.project_state is not None

    def startup_layout(self):
        return self.preferences.value("workspace/startupLayout") or self.preferences.value("workspace/recent") or self.default_state

    def transferable_window_layout(self):
        # A new, unrelated scene can inherit an ordinary desk, not another
        # project's private dock choices. Undo uses window_layout() instead.
        if self.project_private_layout():
            return WindowLayoutState(self.startup_layout(), startup_isolated=False)
        return self.window_layout()

    def restore_window_layout(self, state):
        if self.restore_layout(state.layout):
            self.startup_isolated = state.startup_isolated

    def set_project_state(self, state):
        self.project_state = state
        self.recall_project.setEnabled(state is not None)
        self.clear_project.setEnabled(state is not None)

    def capture_project_layout(self):
        self.edit_project_layout(self.effective_layout())

    def edit_project_layout(self, state):
        # Qt's binary dock state starts with NUL. Compare Python bytes, not Qt's
        # QByteArray-to-None comparison, which treats it as an empty C string.
        before = bytes(self.project_state) if self.project_state is not None else None
        after = bytes(state) if state is not None else None
        if before == after:
            return
        self.stage.viewport.finish_camera()
        self.stage.flush_transform()
        self.stage.history.push(ProjectWorkspaceEdit(self, state))
        self.stage.history_actions()

    def project_layout_data(self):
        if self.project_state is not None:
            return bytes(self.project_state.toBase64()).decode("ascii")

    def install_project_layout(self, data, *, captured=None, keep_current=False):
        private_before = self.project_private_layout()
        self.set_project_state(QByteArray.fromBase64(data.encode("ascii")) if data else None)
        if keep_current:
            self.startup_isolated |= private_before
        elif captured is not None:
            self.restore_window_layout(captured)
        elif self.project_state is not None:
            self.restore_window_layout(WindowLayoutState(self.project_state, startup_isolated=True))
        elif private_before:
            self.restore_window_layout(WindowLayoutState(self.startup_layout(), startup_isolated=False))

    def set_project_editing_view(self, view):
        self.project_editing_view = deepcopy(view)
        self.recall_editing.setEnabled(view is not None)
        self.clear_editing.setEnabled(view is not None)

    def capture_project_editing_view(self):
        stage = self.stage
        stage.finish_for_view_change()
        if stage.inspection_camera is not None:
            monitor = stage.composition_monitor
            self.edit_project_editing_view({"camera": stage.inspection_camera, "showMonitor": monitor is not None,
                                            "focusGuide": bool(monitor and monitor.focus_switch.isChecked())})

    def edit_project_editing_view(self, view):
        if view != self.project_editing_view:
            self.stage.history.push(ProjectEditingViewEdit(self, view))
            self.stage.history_actions()

    def recall_project_editing_view(self):
        if self.project_editing_view is not None:
            self.stage.finish_for_view_change()
            self.stage.restore_project_editing_view(self.project_editing_view)

    def apply_layout(self, state, name, *, scene=False):
        self.stage.viewport.finish_camera()
        self.stage.flush_transform()
        # Focus view is temporary; Undo returns to the real desk beneath it.
        before = self.window_layout()
        self.restore_layout(state)
        self.record_layout_change(before, f"切换工作区布局：{name}", scene=scene)

    def record_layout_change(self, before, label, *, scene=False):
        after = self.stage.saveState(1)
        if before.layout != after:
            self.startup_isolated |= scene
            self.stage.history.push(WorkspaceLayoutEdit(self, label, before,
                                                        WindowLayoutState(after, self.startup_isolated)))
            self.stage.history_actions()

    def toggle_panel(self, panel, visible):
        # Only an explicit menu/toolbar command enters document history;
        # Qt restoreState and temporary Focus View still do not.
        self.stage.finish_for_view_change()
        before = self.window_layout()
        if self.focus_before is not None:
            self.leave_focus_view(panel if visible else None)
        panel.setVisible(visible)
        self.record_layout_change(before, f"{'显示' if visible else '隐藏'}工作区的{panel.windowTitle()}")

    def name_layout(self):
        name, ok = QInputDialog.getText(self.stage, "保存工作区布局", "布局名称（同名会更新已有布局）：")
        if not ok or not (name := name.strip()):
            return
        layouts = self.preferences.value("workspace/named", {})
        layouts[name] = self.effective_layout()
        self.store_named(layouts)

    def store_named(self, layouts):
        self.preferences.setValue("workspace/named", layouts)
        self.preferences.sync()
        self.populate_saved_menu()

    def manage_layouts(self):
        dialog = NamedWorkspaceDialog(self.stage, self.preferences.value("workspace/named", {}))
        if dialog.exec() and dialog.layouts != dialog.original:
            self.store_named(dialog.layouts)

    def choose_named(self):
        layouts = self.preferences.value("workspace/named", {})
        active = QApplication.activeWindow()
        owner = active if active is self.stage.composition_monitor else self.stage
        if not layouts:
            self.stage.report("尚无命名布局；先从「工作区」保存当前分栏。")
            return
        name, accepted = QInputDialog.getItem(owner, "快速选择命名布局", "当前文稿的分栏：",
                                              sorted(layouts), editable=False)
        if accepted:
            self.apply_layout(layouts[name], name)

    def populate_saved_menu(self):
        self.saved.clear()
        for name, state in sorted(self.preferences.value("workspace/named", {}).items()):
            self.saved.addAction(name, lambda _=False, value=state, title=name: self.apply_layout(value, title))
        available = bool(self.saved.actions())
        self.saved.setEnabled(available)
        self.manage_named.setEnabled(available)
        self.follow_recent.setEnabled(self.preferences.contains("workspace/startupLayout"))

    def restore_recent(self):
        geometry = self.preferences.value("workspace/geometry")
        if geometry:
            self.stage.restoreGeometry(geometry)
        state = self.preferences.value("workspace/recent")
        self.startup_seen = bytes(state) if state is not None else None
        startup = self.preferences.value("workspace/startupLayout", state)
        if startup:
            self.stage.restoreState(startup, 1)

    def choose_startup_layout(self):
        self.preferences.setValue("workspace/startupLayout", self.effective_layout())
        self.preferences.sync()
        self.follow_recent.setEnabled(True)
        self.stage.report("已固定为启动布局；正常切换分栏不会覆盖。")

    def follow_recent_layout(self):
        self.preferences.remove("workspace/startupLayout")
        self.preferences.sync()
        self.follow_recent.setEnabled(False)
        self.stage.report("下次启动时会恢复最近布局；当前分栏不变。")

    def remember_recent(self):
        self.preferences.setValue("workspace/geometry", self.stage.saveGeometry())
        self.preferences.sync()
        state = self.preferences.value("workspace/recent")
        current = bytes(state) if state is not None else None
        # A project may first record its own layout in an ordinary window.
        # Do not promote it (or a layout borrowed from a project) on close.
        if not self.startup_isolated and self.project_state is None and current == self.startup_seen:
            self.preferences.setValue("workspace/recent", self.effective_layout())
            self.preferences.sync()
