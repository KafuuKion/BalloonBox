"""Name and recall an object's working selection without parenting or moving it."""
from copy import deepcopy
from functools import partial

from PyQt5.QtWidgets import QInputDialog, QMenu, QToolButton, QUndoCommand


class SelectionSetEdit(QUndoCommand):
    def __init__(self, control, label, updated):
        super().__init__(label)
        self.control = control
        self.before, self.after = deepcopy(control.items), deepcopy(updated)

    def apply(self, items):
        self.control.restore(items)
        self.control.stage.changed()

    def redo(self):
        self.apply(self.after)

    def undo(self):
        self.apply(self.before)


class SelectionSets(QToolButton):
    def __init__(self, stage):
        super().__init__(stage)
        self.stage, self.items = stage, []
        self.setText("对象选集")
        self.setToolTip("保存并重用当前对象多选。选集不改变物体的摆位、父子关系、可见性或原件。")
        self.setPopupMode(QToolButton.InstantPopup)
        menu = QMenu(self)
        self.create_action = menu.addAction("保存当前选择为选集…", self.create)
        menu.addSeparator()
        self.recall_menu = menu.addMenu("选中")
        self.replace_menu = menu.addMenu("用当前选择更新")
        self.rename_menu = menu.addMenu("重命名")
        self.remove_menu = menu.addMenu("移除选集")
        menu.aboutToShow.connect(self.refresh)
        self.setMenu(menu)

    def restore(self, items):
        self.items = deepcopy(items)

    def current(self):
        selection = self.stage.selected_ids()
        members = [item["id"] for item in self.stage.objects if item["id"] in selection]
        primary = self.stage.selection if self.stage.selection in members else next(iter(members), None)
        return {"objectIds": members, "primary": primary}

    def members(self, row):
        # Not a visibility override. Keep deleted IDs so ordinary undo can
        # restore them, and do not select hidden members for editing.
        visible = {item["id"] for item in self.stage.visible_objects()}
        return [key for key in row["objectIds"] if key in visible]

    def refresh(self):
        ready = self.stage.import_batch is None
        can_capture = ready and bool(self.stage.selected_ids())
        self.create_action.setEnabled(can_capture)
        for menu in (self.recall_menu, self.replace_menu, self.rename_menu, self.remove_menu):
            menu.clear()
            menu.setEnabled(ready and bool(self.items))
        self.replace_menu.setEnabled(can_capture and bool(self.items))
        for index, row in enumerate(self.items):
            name = row["name"].replace("&", "&&")
            count, total = len(self.members(row)), len(row["objectIds"])
            action = self.recall_menu.addAction(f"{name} · {count}/{total}", partial(self.recall, index))
            action.setEnabled(count > 0)
            self.replace_menu.addAction(name, partial(self.replace, index))
            self.rename_menu.addAction(name, partial(self.rename, index))
            self.remove_menu.addAction(name, partial(self.remove, index))

    def record(self, title, items):
        if items == self.items:
            return
        self.stage.history.push(SelectionSetEdit(self, title, items))
        self.stage.history_actions()

    def ask_name(self, old=""):
        name, ok = QInputDialog.getText(self.stage, "对象选集", "选集名称", text=old)
        name = name.strip()
        if not ok or not name:
            return None
        if any(row["name"] != old and row["name"].casefold() == name.casefold() for row in self.items):
            self.stage.report("已有同名选集；没有改变原选集。")
            return None
        return name

    def create(self):
        self.stage.finish_for_view_change()
        current = self.current()
        if current["objectIds"] and (name := self.ask_name()):
            self.record("保存对象选集", self.items + [{"name": name, **current}])

    def replace(self, index):
        self.stage.finish_for_view_change()
        current = self.current()
        if current["objectIds"]:
            self.change(index, {**self.items[index], **current}, "更新对象选集")

    def rename(self, index):
        self.stage.finish_for_view_change()
        current = self.items[index]
        if name := self.ask_name(current["name"]):
            self.change(index, {**current, "name": name}, "重命名对象选集")

    def change(self, index, item, title):
        self.record(title, self.items[:index] + [item] + self.items[index+1:])

    def remove(self, index):
        self.stage.finish_for_view_change()
        self.record("移除对象选集", self.items[:index] + self.items[index+1:])

    def recall(self, index):
        self.stage.finish_for_view_change()
        row = self.items[index]
        members = self.members(row)
        if not members:
            return
        primary = row.get("primary") if row.get("primary") in members else members[0]
        if self.stage.local_object_ids is not None and not set(members) <= self.stage.local_object_ids:
            self.stage.set_local_view(None)
        self.stage.apply_object_selection(set(members), primary)
        unavailable = len(row["objectIds"]) - len(members)
        suffix = f"；另有 {unavailable} 项隐藏或已移除" if unavailable else ""
        self.stage.report(f"「{row['name']}」已选中 {len(members)} 个物体{suffix}。")
