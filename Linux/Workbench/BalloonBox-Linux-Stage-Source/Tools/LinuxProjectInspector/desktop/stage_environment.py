"""The named scene backdrop is independent of this optional PBR light source."""
from copy import deepcopy
from hashlib import file_digest
from pathlib import Path

from PyQt5.QtCore import QSignalBlocker
from PyQt5.QtWidgets import (QCheckBox, QDoubleSpinBox, QFileDialog, QFormLayout,
                             QGroupBox, QHBoxLayout, QLabel, QPushButton, QUndoCommand)


class EnvironmentEdit(QUndoCommand):
    def __init__(self, panel, label, after):
        super().__init__(label)
        self.panel, self.before, self.after = panel, deepcopy(panel.value), deepcopy(after)

    def apply(self, value):
        self.panel.restore(value)
        self.panel.stage.changed()
        self.panel.stage.render_soon()

    def redo(self):
        self.apply(self.after)

    def undo(self):
        self.apply(self.before)


class EnvironmentPanel(QGroupBox):
    def __init__(self, stage):
        super().__init__("实拍 HDR 全景环境光")
        self.stage = stage
        self.value = self.error = None
        self.active = QCheckBox("启用环境光")
        self.active.toggled.connect(lambda enabled: self.edit("切换全景环境光", enabled=enabled))
        self.yaw = QDoubleSpinBox(decimals=1, suffix="°", minimum=-180, maximum=180, singleStep=5,
                                 keyboardTracking=False, wrapping=True)
        self.yaw.setToolTip("绕场景的 Y 轴转动全景来光与反射；背景照片、相机和其他灯不转动。")
        self.yaw.valueChanged.connect(lambda yaw: self.edit("调整环境来光方向", yawDegrees=yaw))
        self.exposure = QDoubleSpinBox(decimals=2, suffix=" EV", minimum=-30, maximum=30, singleStep=.25,
                                      keyboardTracking=False)
        self.exposure.setToolTip("只调整全景光。每加一档，输入光辐射量加倍；不调整照片、相机曝光或其它灯。")
        self.exposure.valueChanged.connect(self.set_exposure)
        self.source = QLabel("未选择 HDR 全景")
        self.source.setWordWrap(True)
        self.pick = QPushButton("导入 HDR 全景…")
        self.pick.clicked.connect(lambda: self.choose(relink=False))
        self.relink = QPushButton("重联原全景…")
        self.relink.clicked.connect(lambda: self.choose(relink=True))
        self.remove = QPushButton("移除")
        self.remove.clicked.connect(lambda: self.record("移除全景环境光", None))
        controls = QHBoxLayout()
        controls.addWidget(self.pick)
        controls.addWidget(self.relink)
        controls.addWidget(self.remove)
        form = QFormLayout(self)
        form.addRow(self.source)
        form.addRow(controls)
        form.addRow(self.active)
        form.addRow("环境水平方向", self.yaw)
        form.addRow("环境光曝光", self.exposure)
        self.setToolTip("使用完整球面展开的 Radiance .hdr 为受光的三维材质提供环境光及反射，"
                        "不把普通平面照片当全景，不替换背景或添加接触阴影。")
        self.restore(None)

    def restore(self, value):
        self.value, self.error = deepcopy(value), None
        for widget, setter, current in (
                (self.active, self.active.setChecked, bool(value and value["enabled"])),
                (self.yaw, self.yaw.setValue, value["yawDegrees"] if value else 0),
                (self.exposure, self.exposure.setValue, value.get("exposureEV", 0) if value else 0)):
            widget.setEnabled(value is not None)
            with QSignalBlocker(widget):
                setter(current)
        self.pick.setText("更换 HDR 全景…" if value else "导入 HDR 全景…")
        self.remove.setEnabled(value is not None)
        self.feedback(None)

    def feedback(self, message):
        self.error = message
        if not self.value:
            self.source.setText("未选择 HDR 全景")
        else:
            self.source.setText(message or Path(self.value["asset"]).name)
        self.relink.setVisible(self.value is not None)

    def edit(self, label, **fields):
        if self.value:
            self.record(label, {**self.value, **fields})

    def set_exposure(self, stops):
        if self.value:
            value = dict(self.value)
            if stops:
                value["exposureEV"] = stops
            else:
                value.pop("exposureEV", None)
            self.record("调整全景环境光曝光", value)

    def record(self, label, value):
        if value != self.value:
            self.stage.history.push(EnvironmentEdit(self, label, value))
            self.stage.history_actions()

    @staticmethod
    def fingerprint(path):
        with Path(path).open("rb") as file:
            if file.readline(128).strip() not in (b"#?RADIANCE", b"#?RGBE"):
                raise ValueError("请选择 Radiance HDR 全景原件。")
            file.seek(0)
            return file_digest(file, "sha256").hexdigest()

    def choose(self, *, relink):
        prior = self.value
        folder = self.stage.relink_directory(prior["asset"] if prior else None)
        path, _ = QFileDialog.getOpenFileName(self.stage, "重联原 HDR 全景" if relink else "导入 HDR 全景环境光",
                                             folder, "Radiance HDR 全景 (*.hdr)")
        if not path:
            return
        path = Path(path).absolute()
        try:
            fingerprint = self.fingerprint(path)
            if relink and (prior is None or fingerprint != prior["sourceSHA256"]):
                raise ValueError("所选文件不是同一份全景原件。")
        except (OSError, ValueError) as error:
            self.stage.report(f"未更改环境光：{error}")
            return
        if relink:
            self.record("重联原全景环境光", {**prior, "asset": str(path)})
        else:
            self.record("导入全景环境光", dict(asset=str(path), sourceSHA256=fingerprint, enabled=True, yawDegrees=0))
