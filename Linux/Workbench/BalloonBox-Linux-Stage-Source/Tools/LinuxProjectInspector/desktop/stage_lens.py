"""Lens-only history edits; the orbit and independent zoom keep their values."""
import math
import sys
from pathlib import Path

from PyQt5.QtCore import Qt, QPointF, pyqtSignal
from PyQt5.QtGui import QColor, QPainter, QPen, QPixmap
from PyQt5.QtWidgets import (QActionGroup, QCheckBox, QComboBox, QDialog, QDialogButtonBox,
                             QDoubleSpinBox, QFileDialog, QFormLayout, QInputDialog, QLabel,
                             QMessageBox, QScrollArea, QUndoCommand)

from stage_camera import central_focus_distance, depth_at, lens_angle, lens_configuration
from stage_scene_file import STAGE_FILTER
from stage_vrm_photo_focus import portrait_interval, portrait_samples


class DepthSampleImage(QLabel):
    sampled = pyqtSignal(QPointF)

    def __init__(self, frame):
        super().__init__()
        display = QPixmap.fromImage(frame)
        self.setAccessibleName("用于取焦内距离的场景画面")
        self.setPixmap(display)
        self.setFixedSize(display.size())
        self.setCursor(Qt.CrossCursor)
        self.samples = []

    def mousePressEvent(self, event):
        if event.button() == Qt.LeftButton:
            self.sampled.emit(event.localPos())
        else:
            super().mousePressEvent(event)

    def paintEvent(self, event):
        super().paintEvent(event)
        painter = QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        for point, _ in self.samples:
            for color, width in ((QColor("#212121"), 4), (QColor("#f8d454"), 2)):
                painter.setPen(QPen(color, width))
                painter.drawEllipse(point, 6, 6)


class FocusDistancePicker(QDialog):
    def __init__(self, owner, view, frame, *, field_curvature=0, current_bounds=None):
        super().__init__(owner)
        self.stage = owner.stage
        self.view, self.field_curvature = view, field_curvature
        self.current_bounds = current_bounds or {}
        self.waiting = False
        self.closed = False
        self.finished.connect(self.close_picker)
        self.setWindowTitle("从画面选焦内范围")
        form = QFormLayout(self)
        self.note = QLabel()
        self.note.setWordWrap(True)
        form.addRow(self.note)
        self.mode = QComboBox()
        self.mode.addItem("两点设定清晰范围", 2)
        self.mode.addItem("单点设定清晰平面", 1)
        if self.current_bounds:
            self.mode.addItem("单点只设清晰近界", "nearM")
            self.mode.addItem("单点只设清晰远界", "farM")
        form.addRow("取焦方式", self.mode)
        self.picture = DepthSampleImage(frame)
        self.picture.sampled.connect(self.sample)
        # Keep single-pixel features pickable; scroll rather than downsample
        # the actual viewport frame and skip some of its source pixels.
        scroll = QScrollArea()
        scroll.setWidget(self.picture)
        scroll.setMinimumSize(min(self.picture.width() + 20, 660), min(self.picture.height() + 20, 560))
        form.addRow(scroll)
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        self.apply = buttons.button(QDialogButtonBox.Ok)
        self.apply.setText("采用这两处距离")
        self.reset_button = buttons.addButton("重选两点", QDialogButtonBox.ResetRole)
        self.reset_button.clicked.connect(self.reset)
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        form.addRow(buttons)
        self.mode.currentIndexChanged.connect(lambda _: self.reset())
        self.reset()

    def close_picker(self):
        self.closed = True

    def reset(self):
        self.picture.samples.clear()
        self.picture.update()
        self.apply.setEnabled(False)
        self.reset_button.setEnabled(False)
        mode = self.mode.currentData()
        if mode == 2:
            self.apply.setText("采用这两处距离")
            note = "点两个真实三维表面，不限顺序；也可两次点同一处。"
        elif mode == 1:
            self.apply.setText("采用该点的对焦平面")
            note = "点一个真实三维表面，把该距离同时用作清晰近界和远界。"
        else:
            bound, other = ("近界", "远界") if mode == "nearM" else ("远界", "近界")
            kept = self.current_bounds["farM" if mode == "nearM" else "nearM"]
            self.apply.setText(f"采用该点的清晰{bound}")
            note = f"点一个真实三维表面设定清晰{bound}；保留现在的{other} {kept:.6f} m。"
        self.reset_button.setText("重选两点" if mode == 2 else "重选取焦点")
        note += "可滚动查看完整画面。照片是背景，不能当三维距离取样。"
        if self.field_curvature:
            note += " 当前像场有弯曲；将选点的实际距离换算为镜头中央的焦内设置。"
        self.note.setText(note)

    def sample(self, point):
        mode = self.mode.currentData()
        count = 2 if mode == 2 else 1
        if self.waiting or len(self.picture.samples) == count:
            return
        width, height = self.view["view"]
        x = min(width - 1, int(point.x() * width / self.picture.width()))
        y = min(height - 1, int(point.y() * height / self.picture.height()))
        self.waiting = True
        self.mode.setEnabled(False)
        self.reset_button.setEnabled(False)
        self.note.setText("正在读取该像素所见的原网格表面…")

        def received(metres, error):
            self.waiting = False
            if self.closed:
                return
            self.mode.setEnabled(True)
            if metres is not None and self.field_curvature:
                metres = central_focus_distance(self.view, (x, y), metres, self.field_curvature)
                if metres is None or not math.isfinite(metres):
                    metres, error = None, "当前像场在此处无法对应正向中央焦内距离。可换选点或调整像场弯曲。"
            if metres is None:
                self.note.setText(error or "这里没有可取样的三维表面，请选模型上的一点。")
            else:
                self.picture.samples.append((point, metres))
                self.picture.update()
                if len(self.picture.samples) < count:
                    self.note.setText(f"已取 {metres:.4f} m，请再选另一处。")
                else:
                    bounds = self.focus_values()
                    near, far = (bounds[key] if key in bounds else self.current_bounds[key]
                                 for key in ("nearM", "farM"))
                    if near > far:
                        self.note.setText("此点与保留的另一界会让近界超过远界。可重选或切换取焦方式。")
                    elif mode == 1:
                        self.note.setText(f"清晰平面 {near:.4f} m。可采用或重选。")
                    else:
                        self.note.setText(f"近界 {near:.6f} m，远界 {far:.6f} m。可采用或重选。")
                    self.apply.setEnabled(near <= far)
            self.reset_button.setEnabled(bool(self.picture.samples))

        self.stage.sample_camera_depth(self.view, (x, y), received)

    def focus_values(self):
        mode = self.mode.currentData()
        if mode in ("nearM", "farM"):
            return {mode: self.picture.samples[0][1]}
        depths = [depth for _, depth in self.picture.samples]
        near, far = sorted(depths) if mode == 2 else depths * 2
        return {"nearM": near, "farM": far}


def focus_settings(camera):
    distance = depth_at(camera) if camera.get("fitSpanM") else 1.0
    return distance, camera.get("focusRange", {
        "enabled": False, "nearM": distance, "farM": distance, "fNumber": 2.8,
    })


class FocusRangeDialog(QDialog):
    def __init__(self, stage):
        super().__init__(stage)
        self.stage = stage
        self.setWindowTitle("手动焦内范围与光圈")
        camera = stage.camera
        distance, config = focus_settings(camera)
        self.active = QCheckBox("在场景 PNG / JPEG 成片启用")
        self.active.setChecked(config["enabled"])
        form = QFormLayout(self)
        form.addRow(self.active)
        self.values, self.measured_values = {}, {}
        for key, label in (("nearM", "清晰近界（离镜头）"), ("farM", "清晰远界（离镜头）"), ("fNumber", "光圈 f/")):
            field = QDoubleSpinBox()
            field.setDecimals(3 if key == "fNumber" else 6)
            field.setRange(0.001, sys.float_info.max)
            if key != "fNumber":
                field.setSuffix(" m")
            self.values[key] = field
            self.set_focus_value(key, config[key])
            form.addRow(label, field)
        buttons = QDialogButtonBox()
        self.sample_range = buttons.addButton("从画面选焦内范围…", QDialogButtonBox.ActionRole)
        self.sample_range.setEnabled(bool(stage.objects and camera.get("focalLengthMM"))
                                     and (stage.inspection_camera is None or stage.composition_monitor is not None))
        if stage.composition_monitor is not None:
            self.sample_range.setToolTip("从正在监看的摄影构图取实际网格距离，不使用主窗的摆位角度。")
        elif stage.inspection_camera is not None:
            self.sample_range.setToolTip("返回摄影机位后可按原摄影距离取样。")
        self.sample_range.clicked.connect(self.pick_range)
        form.addRow(buttons)
        selected = stage.selected_ids()
        self.portrait_actors = {actor["id"] for actor in stage.objects
                                if actor["id"] in selected and actor["asset"].lower().endswith(".vrm")}
        self.sample_portrait = buttons.addButton("从所选演员眼部取焦…", QDialogButtonBox.ActionRole)
        self.sample_portrait.setEnabled(bool(self.portrait_actors and camera.get("focalLengthMM")
                                             and camera.get("fitSpanM") and camera["focusM"] is not None
                                             and stage.import_batch is None))
        self.sample_portrait.setToolTip("按实际成片机位取所选 VRM 演员现在眼部方向的可见三维表面，"
                                       "只建议摄影焦内近远界；不移动镜头或人物、不自动跟焦。")
        self.sample_portrait.clicked.connect(self.pick_portrait)
        self.portrait_note = QLabel()
        self.portrait_note.setWordWrap(True)
        self.portrait_note.hide()
        form.addRow(self.portrait_note)
        self.finished.connect(self.close_portrait)
        self.portrait_closed = self.portrait_waiting = False
        self.shape = QComboBox()
        self.shape.addItem("圆形（默认）", None)
        self.shape.addItem("六边形", "hexagon")
        self.shape.setCurrentIndex(max(0, self.shape.findData(config.get("apertureShape"))))
        self.shape.setToolTip("六边形在六等面积的实际孔径区取样，成片比默认圆形更慢。")
        form.addRow("光圈形状", self.shape)
        self.rotation = QDoubleSpinBox()
        self.rotation.setDecimals(1)
        self.rotation.setRange(-180, 180)
        self.rotation.setWrapping(True)
        self.rotation.setSuffix("°")
        self.rotation.setValue(config.get("apertureRotationDegrees", 0))
        self.rotation.setToolTip("从画面横向逆时针转动整个六边形孔径，不旋转镜头或照片。")
        self.shape.currentIndexChanged.connect(
            lambda _: self.rotation.setEnabled(self.shape.currentData() == "hexagon"))
        self.rotation.setEnabled(self.shape.currentData() == "hexagon")
        form.addRow("六边形光圈方向", self.rotation)
        self.highlight_gain = QDoubleSpinBox(decimals=2, suffix="×")
        self.highlight_gain.setRange(1, sys.float_info.max)
        self.highlight_gain.setSingleStep(.25)
        self.highlight_gain.setValue(config.get("highlightGain", 1))
        self.highlight_gain.setToolTip("1× 不调整。只增强焦外光线中仍有亮度余量的高光；焦内曝光不变，不能恢复 SDR 已剪白的细节。")
        form.addRow("焦外高光增益", self.highlight_gain)
        self.soft_edge = QDoubleSpinBox(decimals=0, suffix="%")
        self.soft_edge.setRange(0, 100)
        self.soft_edge.setSingleStep(5)
        self.soft_edge.setValue(100 * config.get("apertureSoftEdge", 0))
        self.soft_edge.setToolTip("越靠光圈边缘的光线越淡，归一总亮度。0% 保留原样；启用时圆形光圈加密取样，渲染较慢。")
        form.addRow("焦外柔边", self.soft_edge)
        self.aperture_clipping = QDoubleSpinBox(decimals=0, suffix="%")
        self.aperture_clipping.setRange(0, 100)
        self.aperture_clipping.setSingleStep(5)
        self.aperture_clipping.setValue(100 * config.get("apertureClipping", 0))
        self.aperture_clipping.setToolTip("模拟镜筒遮挡斜射光线，让边缘焦外轮廓成猫眼；补偿通光量，不添加整画暗角。0% 保留原样。")
        form.addRow("焦外口径蚀（猫眼）", self.aperture_clipping)
        self.double_outline = QDoubleSpinBox(decimals=0, suffix="%")
        self.double_outline.setRange(0, 100)
        self.double_outline.setSingleStep(5)
        self.double_outline.setValue(100 * config.get("apertureDoubleOutline", 0))
        self.double_outline.setToolTip("强调真实孔径外缘光线，让细长焦外物体出现两道轮廓；不是锐化。可与柔边和口径蚀一同调整。")
        form.addRow("焦外二线性（双边）", self.double_outline)
        self.field_curvature = QDoubleSpinBox(decimals=3, suffix=" D")
        self.field_curvature.setRange(-sys.float_info.max, sys.float_info.max)
        self.field_curvature.setSingleStep(.05)
        self.field_curvature.setValue(config.get("fieldCurvature", 0))
        self.field_curvature.setToolTip("画幅边角焦内范围的屈光度偏移；正值向近、负值向远，中心原焦内范围不变。0 D 为平坦像场。")
        form.addRow("像场弯曲", self.field_curvature)
        self.field_rotation = QDoubleSpinBox(decimals=1, suffix="°")
        self.field_rotation.setRange(-sys.float_info.max, sys.float_info.max)
        self.field_rotation.setSingleStep(5)
        self.field_rotation.setValue(config.get("fieldBokehRotation", 0))
        self.field_rotation.setToolTip("角落附加旋转量；离光轴越远旋转越多，中心仍用原光圈方向。旋转对圆形无可见效果。")
        self.shape.currentIndexChanged.connect(
            lambda _: self.field_rotation.setEnabled(self.shape.currentData() == "hexagon"))
        self.field_rotation.setEnabled(self.shape.currentData() == "hexagon")
        form.addRow("焦外场旋转（六边形）", self.field_rotation)
        tip = QLabel(f"中央取景点约 {distance:.3f} m。两界相同是单焦面。仅虚化当前三维场景，不改变二维背景。"
                     "正交编辑保留这些设置，只有透视镜头应用到成片。")
        tip.setWordWrap(True)
        form.addRow(tip)
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        preview = buttons.addButton("预览此设置", QDialogButtonBox.ActionRole)
        preview.setToolTip("按成片画幅试拍场景 PNG / JPEG 的 SDR 景深；本次试拍不应用设置，不修改照片或工程。")
        preview.clicked.connect(lambda: stage.preview_scene_lens(focus=self.config(), owner=self))
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        form.addRow(buttons)

        def validate():
            valid = not self.portrait_waiting and self.focus_value("nearM") <= self.focus_value("farM")
            buttons.button(QDialogButtonBox.Ok).setEnabled(valid)
            preview.setEnabled(valid and bool(stage.objects and camera.get("focalLengthMM")))

        self.validate = validate
        for field in self.values.values():
            field.valueChanged.connect(validate)
        validate()

    def set_focus_value(self, key, value, *, exact=True):
        field = self.values[key]
        field.setValue(value)
        shown = field.value()
        self.measured_values[key] = (value if exact else shown, shown)

    def focus_value(self, key):
        # A readout is rounded only for presentation; untouched numbers
        # remain exactly those picked from the mesh or saved in the project.
        actual, displayed = self.measured_values[key]
        value = self.values[key].value()
        return actual if value == displayed else value

    def pick_range(self):
        stage = self.stage
        if stage.composition_monitor is not None:
            sample = stage.composition_monitor.focus_sample_frame()
        elif (view := stage.focus_pick_view()) is not None:
            sample = (view, stage.last_frame)
        else:
            sample = None
        if sample is None:
            self.sample_range.setText("等待画面 · 重新取样…")
            return
        self.sample_range.setText("从画面选焦内范围…")
        picker = FocusDistancePicker(self, *sample, field_curvature=self.field_curvature.value(),
                                     current_bounds={key: self.focus_value(key) for key in ("nearM", "farM")})
        if picker.exec():
            bounds = picker.focus_values()
            if len(bounds) == 2 and bounds["nearM"] != bounds["farM"]:
                # Preserve the existing millimetre margin for a distinct two-point range.
                self.set_focus_value("nearM", math.floor(bounds["nearM"] * 1000) / 1000, exact=False)
                self.set_focus_value("farM", math.ceil(bounds["farM"] * 1000) / 1000, exact=False)
            else:
                for key, distance in bounds.items():
                    self.set_focus_value(key, distance)
            self.validate()
        picker.deleteLater()

    def close_portrait(self):
        self.portrait_closed = True

    def pick_portrait(self):
        view = self.stage.picking_view(photography=True)
        requests = portrait_samples(self.stage, view, self.portrait_actors)
        self.portrait_note.show()
        if not requests:
            self.portrait_note.setText("成片画幅内没有可取样的作者眼骨。可先构图，或用原手动方式设置焦内范围。")
            return
        self.sample_portrait.setEnabled(False)
        self.sample_range_enabled = self.sample_range.isEnabled()
        self.sample_range.setEnabled(False)
        self.set_portrait_waiting(True)
        self.portrait_note.setText("正在按原摄影镜头读取眼部的可见原网格…")

        def received(result):
            if self.portrait_closed:
                return  # Discard a late read when the dialog was closed.
            self.sample_portrait.setEnabled(True)
            self.sample_range.setEnabled(self.sample_range_enabled)
            self.set_portrait_waiting(False)
            if error := result.get("error"):
                self.portrait_note.setText(error)
                return
            actors, distances = portrait_interval(view, requests, result["surfaces"], self.field_curvature.value())
            if not distances:
                self.portrait_note.setText("眼部未命中所选演员的可用表面，可能被挡住或当前像场不适用；保留原范围。")
                return
            near, far = min(distances), max(distances)
            self.set_focus_value("nearM", math.floor(near * 1000) / 1000, exact=False)
            self.set_focus_value("farM", math.ceil(far * 1000) / 1000, exact=False)
            self.validate()
            skipped = len(self.portrait_actors) - len(actors)
            note = f"已从 {len(actors)} 位演员取到 {len(distances)} 处表面。"
            if skipped:
                note += f"另外 {skipped} 位未纳入范围。"
            self.portrait_note.setText(note + "可继续微调，确认后才保存。")

        self.stage.sample_portrait_surfaces(view, [pixel for _, pixel in requests], received)

    def set_portrait_waiting(self, waiting):
        self.portrait_waiting = waiting
        for key in ("nearM", "farM"):
            self.values[key].setEnabled(not waiting)
        self.validate()

    def config(self):
        config = {"enabled": self.active.isChecked(), **{key: self.focus_value(key) for key in self.values}}
        if self.shape.currentData():
            config["apertureShape"] = self.shape.currentData()
        if self.rotation.value():
            config["apertureRotationDegrees"] = self.rotation.value()
        if self.highlight_gain.value() > 1:
            config["highlightGain"] = self.highlight_gain.value()
        if self.soft_edge.value():
            config["apertureSoftEdge"] = self.soft_edge.value() / 100
        if self.aperture_clipping.value():
            config["apertureClipping"] = self.aperture_clipping.value() / 100
        if self.double_outline.value():
            config["apertureDoubleOutline"] = self.double_outline.value() / 100
        if self.field_curvature.value():
            config["fieldCurvature"] = self.field_curvature.value()
        if self.field_rotation.value():
            config["fieldBokehRotation"] = self.field_rotation.value()
        return config


class LensEdit(QUndoCommand):
    def __init__(self, stage, before, after):
        mm, photo = after
        label = "切回正交" if mm is None else f"{'按照片取景' if photo else '焦段'} {mm:g} mm"
        super().__init__(label)
        self.stage, self.before, self.after = stage, before, after

    def apply(self, config):
        mm, photo = config
        if photo is None:
            self.stage.camera.pop("exifPhotoPixels", None)
        else:
            self.stage.camera["exifPhotoPixels"] = list(photo)
        if mm is None:
            self.stage.camera.pop("focalLengthMM", None)
        else:
            self.stage.camera["focalLengthMM"] = mm
        self.stage.changed()
        self.stage.render_soon()

    def redo(self):
        self.apply(self.after)

    def undo(self):
        self.apply(self.before)


class StageLens:
    def __init__(self, stage, menu):
        self.stage = stage
        self.summary = menu.addAction("")
        self.summary.setEnabled(False)
        menu.addSeparator()
        group = QActionGroup(menu)
        self.actions = {}
        for focal in (None, 24.0, 35.0, 50.0, 85.0, 135.0):
            label = "正交（不用镜头）" if focal is None else f"{focal:g} mm"
            action = menu.addAction(label)
            action.setCheckable(True)
            group.addAction(action)
            action.triggered.connect(lambda _, mm=focal: self.change(mm))
            self.actions[focal] = action
        menu.addAction("手动焦段…", self.choose)
        self.match_photo = menu.addAction("采用当前原背景的 EXIF 焦段", stage.background.match_current_lens)
        self.match_photo.setToolTip("只匹配摄影镜头和原照片比例。保留背景、手修深度与已登记机位，可单独撤回。")
        roll = menu.addAction("旋转摄影画幅…", self.choose_roll)
        roll.setToolTip("围绕镜头光轴旋转三维构图，不动相机位置、模型或平面背景。")
        menu.addAction("摄影画幅回正", lambda: self.stage.set_camera_roll(0))
        menu.addAction("手动焦内范围与光圈…", self.choose_focus)
        reuse = menu.addAction("从静态场景带入光圈与焦外设置…", self.choose_source_focus)
        reuse.setToolTip("读取已有场景的镜头效果，无需打开来源或切换当前机位。默认保留当前焦内距离。")
        menu.aboutToShow.connect(self.refresh)

    def choose_roll(self):
        angle, accepted = QInputDialog.getDouble(self.stage, "旋转摄影画幅",
                                                  "角度（°；正值在成片中顺时针，0 回正）",
                                                  self.stage.camera.get("rollDegrees", 0), -180, 180, 1)
        if accepted:
            self.stage.set_camera_roll(angle)

    def choose_focus(self):
        options = FocusRangeDialog(self.stage)
        accepted = options.exec()
        self.stage.framing.close_owner_optical_preview(options)
        if accepted:
            self.stage.set_focus_range(options.config())

    def choose_source_focus(self):
        stage = self.stage
        home = str(stage.path.parent) if stage.path else ""
        filename, _ = QFileDialog.getOpenFileName(stage, "选择保存镜头效果的静态场景", home, STAGE_FILTER)
        if not filename or (source := stage.read_stage(Path(filename))) is None:
            return
        if not (incoming := source["camera"].get("focusRange")):
            stage.report("来源没有保存的光圈与焦外设置；当前场景未改变。")
            return

        name = Path(filename).name
        shape = "六边形" if incoming.get("apertureShape") == "hexagon" else "圆形"
        state = "启用" if incoming["enabled"] else "停用"
        dialog = QMessageBox(QMessageBox.Question, "带入光圈与焦外设置",
                             f"{name} · f/{incoming['fNumber']:g} · {shape} · 景深{state}",
                             QMessageBox.Open | QMessageBox.Cancel, stage)
        dialog.setTextFormat(Qt.PlainText)
        dialog.setInformativeText("默认只带入光圈、焦外效果及景深启停，保留当前摄影机位、焦段、照片和画幅。"
                                  "可一次撤回。")
        distance = QCheckBox(f"同时带入来源焦内距离（{incoming['nearM']:g}–{incoming['farM']:g} m）", dialog)
        dialog.setCheckBox(distance)
        dialog.button(QMessageBox.Open).setText("带入设置")
        dialog.setDefaultButton(QMessageBox.Cancel)
        if dialog.exec() != QMessageBox.Open:
            return
        result = dict(incoming)
        if not distance.isChecked():
            _, current = focus_settings(stage.camera)
            result.update(nearM=current["nearM"], farM=current["farM"])
        stage.set_focus_range(result)

    def refresh(self):
        self.match_photo.setEnabled(self.stage.background.can_match_current_lens())
        mm, photo = lens_configuration(self.stage.camera)
        _, aspect = self.stage.framing.preview_geometry()
        angle = lens_angle(self.stage.camera, *aspect)
        description = "正交" if mm is None else f"{mm:g} mm 等效 · 横向视场 {angle:.1f}°"
        if roll := self.stage.camera.get("rollDegrees"):
            description += f" · 画幅角度 {roll:g}°"
        focus = self.stage.camera.get("focusRange") or {}
        if focus.get("enabled"):
            description += (" · 已保留焦内参数（正交不虚化）" if mm is None else
                            f" · 成片清晰 {focus['nearM']:g}–{focus['farM']:g} m · f/{focus['fNumber']:g}")
            if mm is not None and focus.get("apertureShape") == "hexagon":
                description += f" · 六边形光圈 {focus.get('apertureRotationDegrees', 0):g}°"
        basis = "（按照片比例与画幅裁切）" if photo else "（36 mm 横向基准）"
        self.summary.setText(description + basis)
        for focal, action in self.actions.items():
            action.setChecked(not photo and mm == focal)

    def choose(self):
        mm, ok = QInputDialog.getDouble(self.stage, "手动等效焦段", "焦段（mm，36 mm 横向参考）",
                                        self.stage.camera.get("focalLengthMM", 35.0), .01, sys.float_info.max, 2)
        if ok:
            self.change(mm)

    def change(self, mm, *, photo=None):
        previous = lens_configuration(self.stage.camera)
        next_lens = (mm, tuple(photo) if photo is not None else None)
        if previous != next_lens:
            # Photo-derived framing changes the shot, not a temporary
            # editing view, whether or not the monitor happens to be open.
            if photo is None and self.stage.composition_monitor is None:
                self.stage.leave_axis_view()
            self.stage.finish_for_view_change()
            self.stage.history.push(LensEdit(self.stage, previous, next_lens))
            self.stage.history_actions()
