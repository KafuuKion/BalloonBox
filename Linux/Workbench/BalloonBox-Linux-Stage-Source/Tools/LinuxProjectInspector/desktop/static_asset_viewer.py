#!/usr/bin/python3
"""Read-only Linux desktop view for static balloon geometry and a verified mouth anchor."""
import argparse
import base64
import json
import math
import os
from pathlib import Path
import sys

from PyQt5.QtCore import QIODevice, QProcess, QSaveFile, Qt, QTimer
from PyQt5.QtGui import QColor, QImage, QImageReader, QPainter, QPixmap
from PyQt5.QtWidgets import QAction, QApplication, QFileDialog, QLabel, QMainWindow, QMenu, QToolButton

VIEW_METADATA_KEY = "BalloonBoxStaticView"


class Viewport(QLabel):
    def __init__(self, owner):
        super().__init__()
        self.owner = owner
        self.setAlignment(Qt.AlignCenter)
        self.setTextFormat(Qt.PlainText)
        self.setStyleSheet("QLabel { background: #242e3a; color: #e9edf1; }")
        self.setFocusPolicy(Qt.StrongFocus)
        self.point = None

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self.owner.render_soon()

    def mousePressEvent(self, event):
        if event.button() == Qt.LeftButton:
            self.point = event.pos()
            self.setCursor(Qt.ClosedHandCursor)
            event.accept()

    def mouseMoveEvent(self, event):
        if self.point is None:
            return
        delta = event.pos() - self.point
        self.point = event.pos()
        self.owner.rotate_by(-delta.x() * 0.42, delta.y() * 0.42)
        event.accept()

    def mouseReleaseEvent(self, event):
        self.point = None
        self.unsetCursor()

    def wheelEvent(self, event):
        self.owner.zoom_by(event.angleDelta().y() / 120)
        event.accept()


class StaticAssetViewer(QMainWindow):
    def __init__(self, render_python):
        super().__init__()
        self.render_python = render_python
        self.asset = None
        self.sidecar = None
        self.reference = None
        self.reference_mouth = None
        self.frame_state = None
        self.render_request = None
        self.yaw, self.pitch, self.zoom = 18.0, 12.0, 1.0
        self.metadata = None
        self.in_flight = False
        self.pending = False
        self.buffer = b""
        self.last_frame = None
        self.emit_error = False
        self.stderr = ""
        self.setWindowTitle("BalloonBox · 静态模型")
        self.resize(860, 680)

        self.loader = QProcess(self)
        self.loader.readyReadStandardOutput.connect(self.read_result)
        self.loader.readyReadStandardError.connect(self.read_stderr)
        self.loader.errorOccurred.connect(self.process_error)
        self.loader.finished.connect(self.finish)

        self.timer = QTimer(self, singleShot=True, interval=16)
        self.timer.timeout.connect(self.render)
        self.view = Viewport(self)
        self.view.setText("打开 GLB，查看静态形态、尺寸和气嘴。")
        self.setCentralWidget(self.view)

        controls = self.addToolBar("静态模型")
        controls.setMovable(False)
        controls.setToolButtonStyle(Qt.ToolButtonTextOnly)
        self.control(controls, "打开 GLB…", self.choose_asset, "Ctrl+O")
        self.anchor_file = self.control(controls, "气嘴记录…", self.choose_anchor)
        self.anchor_file.setEnabled(False)
        controls.addSeparator()
        self.control(controls, "初始视角", self.reset_view, "F")
        self.control(controls, "正面", lambda: self.look(0, 0), "1")
        self.control(controls, "侧面", lambda: self.look(90, 0), "3")
        self.control(controls, "气嘴下方", lambda: self.look(0, -82), "7")
        self.mark = QAction("显示气嘴锚", self, checkable=True, checked=True)
        self.mark.setEnabled(False)
        self.mark.toggled.connect(self.render_soon)
        controls.addAction(self.mark)
        comparison = QMenu(self)
        self.add_reference = comparison.addAction("加入对照…", self.choose_reference)
        self.add_reference.setEnabled(False)
        self.remove_reference = comparison.addAction("移除对照", self.clear_reference)
        self.remove_reference.setEnabled(False)
        reference_mouth = comparison.addAction("对照件气嘴记录…", self.choose_reference_mouth)
        reference_mouth.setEnabled(False)
        self.reference_mouth_action = reference_mouth
        self.align = comparison.addAction("按真嘴位置对齐")
        self.align.setCheckable(True)
        self.align.setEnabled(False)
        self.align.toggled.connect(self.render_soon)
        self.toolbar_menu(controls, "同尺度对照", comparison)
        view_menu = QMenu(self)
        view_menu.addAction("保存取景 PNG…", self.choose_save_view)
        view_menu.addAction("读取取景参数…", self.choose_restore_view)
        self.toolbar_menu(controls, "取景", view_menu)
        self.statusBar().showMessage("拖动旋转，滚轮缩放。仅静态预览。")

    def control(self, toolbar, label, action, shortcut=None):
        item = QAction(label, self)
        item.triggered.connect(action)
        if shortcut:
            item.setShortcut(shortcut)
        toolbar.addAction(item)
        return item

    def toolbar_menu(self, toolbar, label, menu):
        button = QToolButton(toolbar)
        button.setText(label)
        button.setMenu(menu)
        button.setPopupMode(QToolButton.InstantPopup)
        toolbar.addWidget(button)

    def choose_asset(self):
        path, _ = QFileDialog.getOpenFileName(self, "打开 GLB", "", "GLB 模型 (*.glb)")
        if path:
            self.open_asset(Path(path))

    def choose_anchor(self):
        path, _ = QFileDialog.getOpenFileName(self, "选择匹配的原始气嘴记录", "", "JSON 记录 (*.json)")
        if path and self.asset:
            self.open_asset(self.asset, Path(path), self.reference, self.reference_mouth, keep_camera=True)

    def choose_reference(self):
        path, _ = QFileDialog.getOpenFileName(self, "加入同尺度对照", "", "GLB 模型 (*.glb)")
        if path and self.asset:
            self.open_asset(self.asset, self.sidecar, Path(path), keep_camera=True)

    def choose_reference_mouth(self):
        path, _ = QFileDialog.getOpenFileName(self, "选择对照件气嘴记录", "", "JSON 记录 (*.json)")
        if path and self.asset and self.reference:
            self.open_asset(self.asset, self.sidecar, self.reference, Path(path), keep_camera=True)

    def clear_reference(self):
        if self.asset:
            self.open_asset(self.asset, self.sidecar, keep_camera=True)

    def choose_save_view(self):
        if self.last_frame is None:
            self.statusBar().showMessage("等待一张可保存的渲染帧。")
            return
        dialog = QFileDialog(self, "保存当前取景", "BalloonBox-View.png", "PNG 图像 (*.png)")
        dialog.setAcceptMode(QFileDialog.AcceptSave)
        dialog.setDefaultSuffix("png")
        if dialog.exec():
            path = Path(dialog.selectedFiles()[0])
            if self.save_view(path):
                self.statusBar().showMessage(f"已保存取景 PNG：{path.name}")
            else:
                self.statusBar().showMessage("未能写入所选的 PNG，不影响原资产。")

    def save_view(self, path):
        if self.last_frame is None or self.frame_state is None:
            return False
        image = self.last_frame.copy()
        images = [self.asset.name]
        if self.reference is not None and self.metadata.get("reference") is not None:
            images.append(self.reference.name)
        data = {"format": 1, "assets": images, "camera": self.frame_state}
        image.setText(VIEW_METADATA_KEY, json.dumps(data, ensure_ascii=True))
        output = QSaveFile(str(path))
        return output.open(QIODevice.WriteOnly) and image.save(output, "PNG") and output.commit()

    def choose_restore_view(self):
        if self.metadata is None:
            self.statusBar().showMessage("请先打开要应用此取景的 GLB。")
            return
        path, _ = QFileDialog.getOpenFileName(self, "读取取景 PNG 的镜头参数", "", "PNG 图像 (*.png)")
        if path and not self.restore_view(Path(path)):
            self.statusBar().showMessage("该 PNG 没有可用的 BalloonBox 取景参数。")

    def restore_view(self, path):
        reader = QImageReader(str(path))
        try:
            metadata = json.loads(reader.text(VIEW_METADATA_KEY))
            if metadata["format"] != 1:
                return False
            state = metadata["camera"]
            yaw, pitch = map(float, state["angles"])
            zoom = float(state["zoom"])
            if zoom <= 0 or not all(map(math.isfinite, (yaw, pitch, zoom))):
                return False
        except (TypeError, ValueError, KeyError):
            return False
        self.zoom = zoom
        self.mark.setChecked(bool(state.get("mark", True)))
        self.align.setChecked(bool(state.get("align", False)))
        self.look(yaw, pitch)
        return True

    def open_asset(self, asset, sidecar=None, reference=None, reference_mouth=None, keep_camera=False):
        self.stop()
        self.metadata = None
        self.last_frame = None
        self.frame_state = None
        self.asset, self.sidecar = asset, sidecar
        self.reference, self.reference_mouth = reference, reference_mouth
        if not keep_camera:
            self.yaw, self.pitch, self.zoom = 18.0, 12.0, 1.0
            self.align.setChecked(False)
        self.buffer = b""
        self.pending = self.in_flight = False
        self.emit_error = False
        self.stderr = ""
        self.anchor_file.setEnabled(True)
        self.add_reference.setEnabled(True)
        self.remove_reference.setEnabled(reference is not None)
        self.reference_mouth_action.setEnabled(reference is not None)
        self.align.setEnabled(False)
        self.mark.setEnabled(False)
        self.setWindowTitle(f"{asset.name} · BalloonBox 静态模型")
        self.view.setText("正在载入原网格…")
        script = Path(__file__).with_name("static_asset_renderer.py")
        argv = ["-u", str(script), str(asset.absolute())]
        if sidecar:
            argv += ["--mouth", str(sidecar.absolute())]
        if reference:
            argv += ["--reference", str(reference.absolute())]
        if reference_mouth:
            argv += ["--reference-mouth", str(reference_mouth.absolute())]
        self.loader.start(self.render_python, argv)

    def read_result(self):
        self.buffer += bytes(self.loader.readAllStandardOutput())
        while b"\n" in self.buffer:
            raw, self.buffer = self.buffer.split(b"\n", 1)
            try:
                self.receive(json.loads(raw))
            except (ValueError, TypeError, KeyError):
                self.error("渲染器未返回可读取的帧。")

    def receive(self, data):
        if "error" in data:
            self.error(data["error"])
        elif "bounds_m" in data:
            self.metadata = data
            other = data.get("reference")
            has_left_mouth = data["mouth_m"] is not None
            has_right_mouth = other is not None and other["mouth_m"] is not None
            self.mark.setEnabled(has_left_mouth or has_right_mouth)
            self.align.setEnabled(has_left_mouth and has_right_mouth)
            size = " × ".join(f"{metres * 1000:.2f}" for metres in data["bounds_m"])
            mouth = data["mouth_m"]
            if mouth is not None:
                position = ", ".join(f"{metres * 1000:.2f}" for metres in mouth)
                anchor = f"气嘴 ({position}) mm，入颈 {data['mouth_axis']}"
            elif data.get("mouth_warning"):
                anchor = "气嘴记录无法确认，模型照常显示"
            else:
                anchor = "未加载经核对的气嘴记录"
            if other is not None:
                right = " × ".join(f"{metres * 1000:.2f}" for metres in other["bounds_m"])
                footer = f"同尺度 X/Y/Z：左 {size} mm    ·    右 {right} mm"
                right_mouth = other["mouth_m"]
                right_anchor = "未确认气嘴"
                if right_mouth is not None:
                    right_location = ", ".join(f"{metres * 1000:.2f}" for metres in right_mouth)
                    right_anchor = f"气嘴 ({right_location}) mm，入颈 {other['mouth_axis']}"
                tooltip = f"左：{self.asset.name}（{anchor}）\n右：{self.reference.name}（{right_anchor}）"
            else:
                footer = f"原尺度 X/Y/Z：{size} mm    ·    {anchor}"
                tooltip = data.get("reference_warning") or data.get("mouth_warning") or ""
            if data.get("reference_warning"):
                footer += " · 未打开对照件"
            self.statusBar().setToolTip(tooltip)
            self.statusBar().showMessage(footer)
            self.render()
        else:
            self.in_flight = False
            frame = QImage.fromData(base64.b64decode(data["frame_png"]), "PNG")
            if not frame.isNull() and data.get("reference_png"):
                other = QImage.fromData(base64.b64decode(data["reference_png"]), "PNG")
                if not other.isNull():
                    paired = QImage(frame.width() + other.width() + 1, frame.height(), QImage.Format_RGB32)
                    painter = QPainter(paired)
                    painter.drawImage(0, 0, frame)
                    painter.fillRect(frame.width(), 0, 1, frame.height(), QColor("#637186"))
                    painter.drawImage(frame.width() + 1, 0, other)
                    painter.end()
                    frame = paired
            if frame.isNull():
                self.error("静态帧无法解码。")
                return
            self.frame_state = self.render_request
            self.last_frame = frame
            self.view.setPixmap(QPixmap.fromImage(frame))
            if self.pending:
                self.render()

    def read_stderr(self):
        self.stderr += bytes(self.loader.readAllStandardError()).decode(errors="replace")

    def process_error(self, error):
        if error == QProcess.FailedToStart:
            self.error("无法启动 VTK 渲染器。请指定一个支持 EGL 的 VTK Python 环境。")

    def finish(self, code, status):
        if not self.emit_error and code:
            self.error("VTK 渲染器停止。需要支持 EGL 的 VTK 9.4 或更新版本。")

    def error(self, message):
        self.emit_error = True
        self.view.setText(message)
        self.statusBar().showMessage("未改动原资产。")
        self.metadata = None
        self.pending = self.in_flight = False

    def rotate_by(self, yaw, pitch):
        self.look(self.yaw + yaw, self.pitch + pitch)

    def look(self, yaw, pitch):
        self.yaw, self.pitch = yaw % 360.0, max(-89.0, min(89.0, pitch))
        self.render_soon()

    def zoom_by(self, step):
        self.zoom *= 1.14 ** step
        self.render_soon()

    def reset_view(self):
        self.zoom = 1.0
        self.look(18.0, 12.0)

    def render_soon(self):
        self.timer.start()

    def render(self):
        if self.metadata is None or self.loader.state() != QProcess.Running:
            return
        if self.in_flight:
            self.pending = True
            return
        size = self.view.size()
        if size.isEmpty():
            return
        self.in_flight, self.pending = True, False
        self.render_request = {
            "view": [size.width(), size.height()], "angles": [self.yaw, self.pitch],
            "zoom": self.zoom, "mark": self.mark.isChecked(), "align": self.align.isEnabled() and self.align.isChecked(),
        }
        self.loader.write((json.dumps(self.render_request) + "\n").encode())

    def stop(self):
        if self.loader.state() != QProcess.NotRunning:
            self.loader.kill()
            self.loader.waitForFinished()

    def closeEvent(self, event):
        self.stop()
        super().closeEvent(event)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("asset", type=Path, nargs="?")
    parser.add_argument("--mouth", type=Path)
    parser.add_argument("--reference", type=Path)
    parser.add_argument("--reference-mouth", type=Path)
    parser.add_argument("--render-python", default=os.getenv("BB_VTK_PYTHON", sys.executable))
    args = parser.parse_args()
    app = QApplication([])
    app.setApplicationName("BalloonBox 静态模型")
    window = StaticAssetViewer(args.render_python)
    window.show()
    if args.asset:
        QTimer.singleShot(0, lambda: window.open_asset(args.asset, args.mouth, args.reference, args.reference_mouth))
    return app.exec()


if __name__ == "__main__":
    raise SystemExit(main())
