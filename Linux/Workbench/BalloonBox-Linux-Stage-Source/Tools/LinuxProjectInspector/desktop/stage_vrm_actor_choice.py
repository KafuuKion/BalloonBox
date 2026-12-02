"""Disambiguate same-source pose targets without moving the actual selection."""
from pathlib import Path

from PyQt5.QtCore import QRectF, Qt, pyqtSignal
from PyQt5.QtGui import QColor, QPainter, QPen, QPixmap, QVector3D
from PyQt5.QtWidgets import QDialog, QDialogButtonBox, QHeaderView, QLabel, QTreeWidget, QTreeWidgetItem, QVBoxLayout

from stage_proxy import project_to_stage, stage_world_bounds


class ActorLocations(QLabel):
    picked = pyqtSignal(str)
    overlap = pyqtSignal()

    def __init__(self, frame, view, rows, actors, numbers):
        super().__init__()
        self.setAccessibleName("通过真实场景位置辨认姿势目标")
        self.numbers, self.markers, self.active = numbers, {}, None
        self.frame_present = frame is not None and not frame.isNull() and view is not None
        if not self.frame_present:
            self.hide()
            return
        pixmap = QPixmap.fromImage(frame.scaled(640, 400, Qt.KeepAspectRatio, Qt.SmoothTransformation))
        self.setPixmap(pixmap)
        self.setFixedSize(pixmap.size())
        camera = view["camera"]
        project, _ = project_to_stage(self.rect(), camera, aspect=view["aspect"])
        presented = {item["id"]: item for item in view["objects"]}
        for actor in actors:
            key = actor["id"]
            drawn, proxy = presented.get(key), rows.get(key, {}).get("proxy")
            if drawn is None or proxy is None:
                continue
            # Label only locations the displayed frame actually represents.
            if any(actor.get(k) != drawn.get(k) for k in ("translationM", "rotationDegrees", "uniformScale")):
                continue
            x0, x1, y0, y1, z0, z1 = stage_world_bounds(proxy["pivot"], drawn, proxy["bounds"])
            point = project(QVector3D((x0+x1)/2, (y0+y1)/2, (z0+z1)/2))
            if point is not None and QRectF(self.rect()).contains(point):
                self.markers[key] = point
        if self.markers:
            self.setCursor(Qt.PointingHandCursor)
        else:
            self.hide()

    def paintEvent(self, event):
        super().paintEvent(event)
        painter = QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        for key, center in self.markers.items():
            badge = QRectF(center.x() - 12, center.y() - 12, 24, 24)
            painter.setPen(QPen(QColor("#161a21"), 2))
            painter.setBrush(QColor("#ffe2a0" if key == self.active else "#b0e7fb"))
            painter.drawEllipse(badge)
            painter.setPen(QColor("#141925"))
            painter.drawText(badge, Qt.AlignCenter, str(self.numbers[key]))

    def mousePressEvent(self, event):
        if event.button() == Qt.LeftButton:
            ids = [key for key, point in self.markers.items() if (point-event.localPos()).manhattanLength() <= 14]
            if len(ids) == 1:
                self.picked.emit(ids[0])
            elif ids:
                self.overlap.emit()
            event.accept()
        else:
            super().mousePressEvent(event)


class PoseActorChoiceDialog(QDialog):
    def __init__(self, stage, filename, actors, scene_objects):
        super().__init__(stage)
        self.setWindowTitle("选择姿势对应的演员")
        self.actors = {actor["id"]: actor for actor in actors}
        self.chosen_id = None
        numbers = {actor["id"]: scene_objects.index(actor)+1 for actor in actors}
        layout = QVBoxLayout(self)
        note = QLabel(f"{filename}\n多位演员使用同一份原模型；点击画面编号或在列表里明确选择，不会切换编辑选区。")
        note.setTextFormat(Qt.PlainText)
        note.setWordWrap(True)
        layout.addWidget(note)
        self.picture = ActorLocations(stage.last_frame, stage.visible_view(stage.presented_view), stage.rows, actors, numbers)
        self.markers = self.picture.markers
        layout.addWidget(self.picture, 0, Qt.AlignHCenter)
        self.listing = QTreeWidget()
        self.listing.setAccessibleName("候选演员及其场景位移")
        self.listing.setRootIsDecorated(False)
        self.listing.setHeaderLabels(["场景编号", "演员", "场景位移 X / Y / Z（米）"])
        self.listing.header().setSectionResizeMode(QHeaderView.ResizeToContents)
        self.listing.setMaximumHeight(175)
        self.rows = {}
        for key, actor in self.actors.items():
            number = str(numbers[key])
            label = actor.get("displayName") or Path(actor["asset"]).name
            coordinates = " / ".join(f"{value:.4g}" for value in actor["translationM"])
            row = QTreeWidgetItem([number, label, coordinates])
            row.setData(0, Qt.UserRole, key)
            self.listing.addTopLevelItem(row)
            self.rows[key] = row
        layout.addWidget(self.listing)
        self.status = QLabel("尚未选定演员。"
                             if self.markers else "没有当前可标注的画面；请用列表中的场景编号和位置辨认。")
        self.status.setWordWrap(True)
        layout.addWidget(self.status)
        controls = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        self.accept_button = controls.button(QDialogButtonBox.Ok)
        self.accept_button.setText("选择此演员")
        self.accept_button.setEnabled(False)
        controls.button(QDialogButtonBox.Cancel).setFocus(Qt.OtherFocusReason)
        controls.accepted.connect(self.accept)
        controls.rejected.connect(self.reject)
        layout.addWidget(controls)
        self.picture.picked.connect(lambda key: self.choose_row(self.rows[key]))
        self.picture.overlap.connect(lambda: self.status.setText("画面上编号重叠，请在列表里按位置选择。"))
        self.listing.itemClicked.connect(lambda row, _: self.choose_row(row))
        self.listing.itemActivated.connect(self.activate_row)
        self.resize(680, self.sizeHint().height())

    def activate_row(self, row, _column):
        self.choose_row(row)
        self.accept_button.setFocus(Qt.OtherFocusReason)

    def choose_row(self, row):
        self.listing.setCurrentItem(row)
        self.chosen_id = row.data(0, Qt.UserRole)
        self.accept_button.setEnabled(True)
        self.picture.active = self.chosen_id
        self.picture.update()
        self.status.setText(f"暂选 {row.text(0)} · {row.text(1)}；确认后才应用姿势。")

    def chosen(self):
        return self.actors.get(self.chosen_id)
