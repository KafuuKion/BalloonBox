"""Photograph-backed lighting references, not single-view light calibration."""
from math import hypot
from statistics import median

from PyQt5.QtCore import QRect, Qt, pyqtSignal
from PyQt5.QtGui import QColor, QImage, QPixmap
from PyQt5.QtWidgets import QCheckBox, QComboBox, QDialog, QDialogButtonBox, QHBoxLayout, QLabel, QPushButton, QVBoxLayout
from stage_camera import film_basis, screen_translation, view_basis
from stage_photo_reference import ReferencePhoto


def reference_color(photo):
    sample=photo.scaled(96,96,Qt.KeepAspectRatio,Qt.SmoothTransformation).convertToFormat(QImage.Format_RGBA8888)
    ptr=sample.constBits()
    ptr.setsize(sample.sizeInBytes())
    data=memoryview(ptr)
    linear=[v/12.92 if v<=0.04045 else ((v+0.055)/1.055)**2.4 for v in (x/255 for x in range(256))]
    bright=[]
    for y in range(sample.height()):
        for x in range(sample.width()):
            i=y*sample.bytesPerLine()+x*4
            r,g,b,a=data[i:i+4]
            if a!=255 or max(r,g,b)==255:
                continue
            r,g,b=linear[r],linear[g],linear[b]
            strength=.2126*r+.7152*g+.0722*b
            if strength:
                top=max(r,g,b)
                bright.append((strength,(r/top,g/top,b/top)))
    if not bright:
        return None
    bright.sort(key=lambda pair:pair[0])
    # Broad highlight tone, not one bright pixel or a guessed source location.
    upper=bright[len(bright)*3//4:]
    values=[median(rgb[c] for _,rgb in upper) for c in range(3)]
    peak=max(values)
    return [value/peak for value in values] if peak else None


def reference_position(camera, aspect, point, position):
    width, height = aspect
    focus = camera.get("focusM") or [0, 0, 0]
    camera = {**camera, "focusM": focus, "fitSpanM": camera.get("fitSpanM") or 1}
    back, _, _ = view_basis(camera["angles"])
    original = [p - c for p, c in zip(position, focus)]
    # Use the clicked bearing in the current view but keep the default
    # light's hemisphere and distance. The photo supplies no metric depth here.
    front = sum(p * b for p, b in zip(original, back))
    offset = screen_translation(camera, width, height,
                                (point[0] - .5) * width, (point[1] - .5) * height)
    vector = [d + front * b for d, b in zip(offset, back)]
    distance = hypot(*original) / hypot(*vector)
    return [c + d * distance for c, d in zip(focus, vector)]


def shadow_bearing_position(camera, aspect, caster, tip, position):
    """Keep default distance and out-of-image bearing; use the opposite screen shadow."""
    focus = camera.get("focusM") or [0, 0, 0]
    back, right, up = film_basis(camera)
    dx = (caster[0] - tip[0]) * aspect[0]
    dy = (tip[1] - caster[1]) * aspect[1]
    length = hypot(dx, dy)
    if length == 0:
        return None
    original = [p-c for p,c in zip(position, focus)]
    def component(axis):
        return sum(p*v for p,v in zip(original, axis))
    axial = component(back)
    planar = hypot(component(right), component(up))
    return [c + axial*b + planar*(dx*r + dy*u)/length
            for c,b,r,u in zip(focus, back, right, up)]


class BackgroundLightDialog(QDialog):
    preview_changed = pyqtSignal(object)

    def __init__(self, stage, candidate, references, *, suggested_color):
        super().__init__(stage)
        self.base_light, self.references = candidate, references
        self.candidate = self.light = candidate
        plate = references[0][1]
        self.suggested_color = suggested_color
        self.local_color = None
        self.setWindowTitle("背景灯光参考")
        layout = QVBoxLayout(self)
        note = QLabel("可直接点取画面来光方向，或用可见投影估计画面方向。"
                      "阴影只能给出图像上的线索，不会猜测真实三维灯位、距离或测光。")
        note.setWordWrap(True)
        layout.addWidget(note)
        self.reference = QComboBox()
        self.reference.setAccessibleName("照片灯光参考机位")
        self.reference.setToolTip("已登记照片机位不随编辑相机和输出裁切变化；切换参考后请重新点选。")
        self.reference.addItems([label for label, *_ in references])
        self.reference.setVisible(len(references) > 1)
        layout.addWidget(self.reference)
        self.direction_method = QComboBox()
        self.direction_method.setAccessibleName("背景图光向参考方式")
        self.direction_method.addItem("直接点选来光方向", "direct")
        self.direction_method.addItem("用投影推断来光方向（两点）", "shadow")
        layout.addWidget(self.direction_method)
        self.picture = ReferencePhoto(QPixmap.fromImage(plate))
        self.picture.setAccessibleName("从背景照片点取灯光方向或局部光色")
        self.picture.set_grid((plate.width(), plate.height()))
        self.picture.sampled.connect(self.choose_reference)
        layout.addWidget(self.picture, 0, Qt.AlignHCenter)
        self.direction = QLabel("未点选方向，使用普通点光源的默认灯位。")
        self.direction.setWordWrap(True)
        layout.addWidget(self.direction)
        self.clear = QPushButton("清除方向参考")
        self.clear.setEnabled(False)
        self.clear.clicked.connect(self.clear_reference)
        layout.addWidget(self.clear, 0, Qt.AlignLeft)
        color_actions = QHBoxLayout()
        self.color_sample = QPushButton("从照片取局部光色", checkable=True)
        self.color_sample.setToolTip("只改变色调参考，不改变已选灯向或强度。")
        self.color_sample.toggled.connect(lambda _: self.update_swatch())
        self.clear_color = QPushButton("恢复整体建议色")
        self.clear_color.clicked.connect(self.clear_local_color)
        color_actions.addWidget(self.color_sample)
        color_actions.addWidget(self.clear_color)
        color_actions.addStretch(1)
        layout.addLayout(color_actions)
        self.swatch = QLabel()
        self.swatch.setWordWrap(True)
        layout.addWidget(self.swatch)
        self.preview = QCheckBox("在工作台临时预览（不写入场景或出片）")
        self.preview.setEnabled(suggested_color)
        self.preview.toggled.connect(self.update_preview)
        layout.addWidget(self.preview)
        buttons = QDialogButtonBox(QDialogButtonBox.Cancel)
        self.use = buttons.addButton("加入可编辑点光源", QDialogButtonBox.AcceptRole)
        self.use.setEnabled(suggested_color)
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        layout.addWidget(buttons)
        self.reference.currentIndexChanged.connect(self.choose_frame)
        self.direction_method.currentIndexChanged.connect(self.clear_reference)
        self.choose_frame(0)

    def choose_frame(self, index):
        _, plate, self.color_plate, self.aspect, camera, position = self.references[index]
        self.camera = dict(camera)
        self.candidate = {**self.base_light, "positionM": position}
        self.picture.setPixmap(QPixmap.fromImage(plate))
        self.picture.setFixedSize(plate.size())
        self.picture.set_grid((plate.width(), plate.height()))
        self.local_color = None
        self.picture.marks.clear()
        self.color_sample.setChecked(False)
        self.update_swatch()
        self.clear_reference()

    def selected_rgb(self):
        return self.local_color if self.local_color is not None else self.candidate["rgb"]

    def update_swatch(self):
        if self.color_sample.isChecked():
            text = "点选照片中的小区域。建议选受光的中性色表面；这不是推算绝对亮度。"
        elif self.local_color is not None:
            text = "局部光色参考 · 已采样原照片；仅参考色调，不改变方向和强度。"
        elif self.suggested_color:
            text = "整体光色参考 · 较亮且未剪裁像素；受表面颜色与白平衡影响。"
        else:
            text = "无整体光色样本，也可试取局部；否则使用中性色。"
        color = QColor.fromRgbF(*self.selected_rgb())
        ink = "white" if color.lightnessF() < .45 else "black"
        self.swatch.setText(text)
        self.swatch.setStyleSheet(f"background-color:{color.name()}; color:{ink}; padding:6px")
        self.clear_color.setEnabled(self.local_color is not None)

    def apply_rgb(self):
        self.light = {**self.light, "rgb": self.selected_rgb()}
        self.update_swatch()
        self.picture.update()
        self.refresh_actions()

    def clear_local_color(self):
        self.local_color = None
        self.picture.marks.pop("color", None)
        self.color_sample.setChecked(False)
        self.apply_rgb()

    def pick_color(self, x, y):
        plate = self.color_plate
        radius = max(1, min(plate.width(), plate.height()) // 24)
        area = QRect(x-radius, y-radius, 2*radius+1, 2*radius+1).intersected(plate.rect())
        if (rgb := reference_color(plate.copy(area))) is None:
            self.swatch.setText("该区域没有可用光色；原颜色保持。请尝试另一处受光表面。")
            return
        self.local_color = rgb
        self.picture.marks["color"] = (x, y)
        self.color_sample.setChecked(False)
        self.apply_rgb()

    def refresh_actions(self):
        marks = self.picture.marks
        shadow = self.direction_method.currentData() == "shadow"
        direction_marked = ("shadow" if shadow else "light") in marks
        color = self.suggested_color or self.local_color is not None
        ready = direction_marked or color and not shadow
        self.preview.setEnabled(ready)
        self.use.setEnabled(ready)
        self.update_preview()

    def choose_reference(self, x, y):
        if self.color_sample.isChecked():
            self.pick_color(x, y)
            return
        w, h = self.picture.grid_size
        if self.direction_method.currentData() == "shadow":
            marks = self.picture.marks
            if "caster" not in marks or "shadow" in marks:
                self.clear_reference()
                marks["caster"] = (x, y)
                self.picture.update()
                self.clear.setEnabled(True)
                self.direction.setText("已标记物体与阴影相接处。现在点投影的末端。")
                return
            sx, sy = marks["caster"]
            position = shadow_bearing_position(self.camera, self.aspect,
                ((sx + .5)/w, (sy + .5)/h), ((x + .5)/w, (y + .5)/h), self.candidate["positionM"])
            if position is None:
                self.direction.setText("投影末端应与物体接触点不同，请重新点末端。")
                return
            marks["shadow"] = (x, y)
            self.direction.setText("来光的画面方向与投影相反。默认灯距与强度保留，可在灯光面板继续调节。")
        else:
            position = reference_position(self.camera, self.aspect, ((x + .5) / w, (y + .5) / h),
                                          self.candidate["positionM"])
            self.picture.marks["light"] = (x, y)
            self.direction.setText("来光方向使用照片标记，保留默认灯距和强度。")
        self.picture.update()
        self.light = {**self.candidate, "positionM": position, "rgb": self.selected_rgb()}
        self.clear.setEnabled(True)
        self.refresh_actions()

    def clear_reference(self):
        for mark in ("light", "caster", "shadow"):
            self.picture.marks.pop(mark, None)
        self.picture.update()
        self.light = {**self.candidate, "rgb": self.selected_rgb()}
        shadow = self.direction_method.currentData() == "shadow"
        self.direction.setText("先点物体与其投影相接的位置，再点投影的末端。" if shadow else
                               "未点选方向，使用普通点光源的默认灯位。")
        self.clear.setEnabled(False)
        self.refresh_actions()

    def update_preview(self):
        self.preview_changed.emit(self.light if self.preview.isEnabled() and self.preview.isChecked() else None)
