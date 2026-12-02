"""Pick photo-relative depths on the same oriented grid used to compose."""
from base64 import b64decode
import json
import math

from PyQt5.QtCore import QObject, QPointF, QProcess, Qt, pyqtSignal
from PyQt5.QtGui import QColor, QPainter, QPen, QPixmap, QTransform
from PyQt5.QtWidgets import QComboBox, QDialog, QDialogButtonBox, QLabel, QScrollArea, QVBoxLayout

from stage_camera import central_focus_distance


class PhotoReferenceGrid(QObject):
    ready = pyqtSignal(object)
    unavailable = pyqtSignal()

    def __init__(self, parent, worker, source, record, orientation):
        super().__init__(parent)
        self.worker, self.source, self.record, self.orientation = worker, source, record, orientation
        self.depth = self.original = self.job = None
        self.original_missing = False

    def load(self, original=False):
        if not self.worker or self.job is not None:
            return
        self.job = process = QProcess(self)
        args = [str(self.source), str(self.orientation)]
        if not original and self.record is not None:
            args.append(str(self.record))

        def finished(code, status):
            if process is not self.job:
                return
            self.job = None
            process.deleteLater()
            try:
                if code or status != QProcess.NormalExit:
                    raise ValueError()
                info = json.loads(bytes(process.readAllStandardOutput()))
                shape = (info["width"], info["height"])
                data = b64decode(info["after"])
                mask = b64decode(info["mask"])
                if (info["op"] != "open" or info["orientation"] != self.orientation
                        or len(data) != shape[0]*shape[1] or len(mask) not in (0, len(data))):
                    raise ValueError()
                if original:
                    if shape != self.depth[0]:
                        raise ValueError()
                    self.original = data
                else:
                    self.depth = shape, data, mask
                self.ready.emit(self.depth[0])
            except (ValueError, KeyError, TypeError):
                if original:
                    self.original_missing = True
                    self.ready.emit(self.depth[0])
                else:
                    self.unavailable.emit()

        process.started.connect(process.closeWriteChannel)
        process.finished.connect(finished)
        process.errorOccurred.connect(lambda error: finished(1, QProcess.CrashExit)
                                      if error == QProcess.FailedToStart else None)
        process.start(self.worker, args)

    def sample(self, x, y):
        (width, _), data, mask = self.depth
        index = y*width+x
        value = data[index]
        if not mask or not mask[index]:
            return value, value
        if self.original is None:
            if not self.original_missing:
                self.load(original=True)
            return None, value
        return self.original[index], value

    def close(self):
        if self.job is not None:
            process, self.job = self.job, None
            process.kill()
            process.waitForFinished()
            process.deleteLater()


class ReferencePhoto(QLabel):
    sampled = pyqtSignal(int, int)

    def __init__(self, pixmap):
        super().__init__()
        self.setPixmap(pixmap)
        self.setFixedSize(pixmap.size())
        self.marks = {}
        self.grid_size = None

    def set_grid(self, shape):
        self.grid_size = shape
        self.setCursor(Qt.CrossCursor)

    def mousePressEvent(self, event):
        if event.button() == Qt.LeftButton and self.grid_size and self.rect().contains(event.pos()):
            w, h = self.grid_size
            p = event.pos()
            self.sampled.emit(p.x()*w//self.width(), p.y()*h//self.height())
            event.accept()
        else:
            super().mousePressEvent(event)

    def paintEvent(self, event):
        super().paintEvent(event)
        if not self.grid_size:
            return
        painter = QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        w, h = self.grid_size
        def point(x, y):
            return QPointF((x+0.5)*self.width()/w, (y+0.5)*self.height()/h)
        if "caster" in self.marks and "shadow" in self.marks:
            p1, p2 = point(*self.marks["caster"]), point(*self.marks["shadow"])
            painter.setPen(QPen(QColor("#131921"), 5))
            painter.drawLine(p1, p2)
            painter.setPen(QPen(QColor("#90e4ef"), 2, Qt.DashLine))
            painter.drawLine(p1, p2)
        for key, (x, y) in self.marks.items():
            center = point(x, y)
            color = QColor("#62ecff" if key in ("near", "caster", "color") else "#ffc370")
            painter.setPen(QPen(QColor(16, 21, 28), 4))
            painter.drawEllipse(center, 8, 8)
            painter.setPen(QPen(color, 2))
            painter.drawEllipse(center, 8, 8)
            mark = QPointF(min(center.x()+11, self.width()-20), max(center.y()-9, 15))
            painter.setPen(QPen(QColor(16, 21, 28), 3))
            painter.setBrush(QColor(16, 21, 28))
            painter.drawRoundedRect(int(mark.x())-2, int(mark.y())-13, 19, 17, 3, 3)
            painter.setPen(QPen(color))
            painter.drawText(mark, {"near": "近", "far": "远", "light": "灯", "caster": "物", "shadow": "影", "color": "色"}[key])
        painter.end()


class RegisteredFocusPicker(QDialog):
    """Choose ordinary-camera focus from the actual registered photo's grid."""

    def __init__(self, stage, photo, native, depth_inputs, orientation, registration, curvature):
        super().__init__(stage)
        self.setWindowTitle("从已登记照片取焦")
        self.native, self.registration, self.curvature = native, registration, curvature
        self.samples = []
        layout = QVBoxLayout(self)
        context = QLabel("从这张原照片（如已有同源修正则取修正后的深度）选择焦内近远界。"
                         "采用后，普通摄影切到已登记的机位和同一画幅比例。"
                         "照片深度按这套虚拟机位的近远参考换算；不改变原照片、照片遮挡或登记 HDR。")
        context.setWordWrap(True)
        layout.addWidget(context)
        self.mode = QComboBox()
        self.mode.addItem("两点取焦内范围", 2)
        self.mode.addItem("一点取焦内平面", 1)
        self.mode.currentIndexChanged.connect(self.clear)
        layout.addWidget(self.mode)
        self.photo = photo.transformed(QTransform().rotate(90), Qt.SmoothTransformation) if orientation == 6 else photo
        self.picture = ReferencePhoto(QPixmap.fromImage(self.photo.scaled(440, 500, Qt.KeepAspectRatio,
                                                                         Qt.SmoothTransformation)))
        self.picture.setAccessibleName("用于实拍取焦的原照片")
        self.picture.sampled.connect(self.take_point)
        scroll = QScrollArea()
        scroll.setAlignment(Qt.AlignCenter)
        scroll.setWidget(self.picture)
        scroll.setMinimumSize(430, 360)
        layout.addWidget(scroll, 1)
        self.status = QLabel("正在读取已登记的照片深度…")
        self.status.setWordWrap(True)
        layout.addWidget(self.status)
        controls = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        self.apply = controls.button(QDialogButtonBox.Ok)
        self.apply.setText("采用机位和焦内范围")
        self.apply.setEnabled(False)
        self.reset = controls.addButton("重新取点", QDialogButtonBox.ResetRole)
        self.reset.setEnabled(False)
        self.reset.clicked.connect(self.clear)
        controls.accepted.connect(self.accept)
        controls.rejected.connect(self.reject)
        layout.addWidget(controls)
        self.reference = PhotoReferenceGrid(self, *depth_inputs, orientation)
        self.reference.ready.connect(self.use_grid)
        self.reference.unavailable.connect(lambda: self.status.setText("无法读取与这张原照片相符的深度。"))
        self.finished.connect(self.reference.close)
        self.resize(640, 690)
        self.reference.load()

    def use_grid(self, shape):
        if self.picture.grid_size is None:
            pixmap = QPixmap.fromImage(self.photo.scaled(*shape, Qt.IgnoreAspectRatio, Qt.SmoothTransformation))
            self.picture.setPixmap(pixmap)
            self.picture.setFixedSize(pixmap.size())
            self.picture.set_grid(shape)
            self.clear()

    def clear(self):
        self.samples.clear()
        self.picture.marks.clear()
        self.picture.update()
        self.apply.setEnabled(False)
        self.reset.setEnabled(False)
        self.status.setText("点一个真实照片深度格取得对焦平面。" if self.mode.currentData() == 1
                            else "点照片上两处希望清晰的位置，不限顺序。")

    def take_point(self, x, y):
        if len(self.samples) >= self.mode.currentData():
            return
        # Invert the same relative-disparity mapping as RegisteredPhoto:
        # it is linear in inverse distance, not in distance.
        width, height = self.picture.grid_size
        code = self.reference.depth[1][y*width+x]
        reference = self.registration
        saved = reference["calibration"]
        a, b = reference["near"]["code"], reference["far"]["code"]
        low, high = 1/saved["farthestM"], 1/saved["nearestM"]
        inverse = low + (code-b)/(a-b)*(high-low)
        distance = 1/inverse if inverse > 0 else None
        if distance is not None and self.curvature:
            pw, ph = self.native
            pixel = ((x+.5)*pw/width-.5, (y+.5)*ph/height-.5)
            distance = central_focus_distance({"view": self.native, "aspect": self.native}, pixel, distance,
                                              self.curvature)
        if distance is None or not math.isfinite(distance):
            self.status.setText("这个深度格在现有参考下不能换算成正向焦内距离；请换一个点。")
            return
        self.samples.append((distance, x, y, code))
        self.samples.sort()
        self.picture.marks = {label: (xx, yy) for label, (_, xx, yy, _) in zip(("near", "far"), self.samples)}
        self.picture.update()
        near, far = self.focus_values()
        ready = len(self.samples) == self.mode.currentData()
        if ready:
            curvature = "（已按当前像场弯曲换算）" if self.curvature else ""
            self.status.setText(f"近界 {near:.6f} m，远界 {far:.6f} m{curvature}。可采用或重选。")
        else:
            self.status.setText(f"已取第一处 {near:.6f} m，请再点另一处。")
        self.apply.setEnabled(ready)
        self.reset.setEnabled(True)

    def focus_values(self):
        return self.samples[0][0], self.samples[-1][0]
