#!/usr/bin/python3
"""Read-only preview for native project archives and Linux stage snapshots."""
import argparse
import json
import os
from pathlib import Path
import sys

from PyQt5.QtCore import QDir, QProcess, QSize, Qt, QTemporaryDir, QTimer
from PyQt5.QtGui import QColorSpace, QIcon, QImage, QImageReader, QPixmap
from PyQt5.QtWidgets import (
    QAction, QApplication, QDialog, QDialogButtonBox, QFileDialog, QHeaderView, QLabel, QMainWindow, QPushButton, QScrollArea,
    QSizePolicy, QStackedWidget, QTreeWidget, QTreeWidgetItem, QVBoxLayout, QWidget,
)


from stage_portable import publish_folder
from stage_scene_file import NATIVE_PROJECT_SUFFIXES, STAGE_SUFFIXES


SOURCES = {
    1: "保存时的 3D 视口",
    2: "保存时的摄影预览",
    3: "保存时的摄影预览（景深计算中）",
    4: "保存时显示的上一张摄影预览",
    5: "保存时的 Linux 场景视口",
}
ORIGINAL_PREVIEW_SUFFIXES = (".png", ".jpg", ".jpeg", ".heic", ".heif")


class PreviewPane(QScrollArea):
    def __init__(self):
        super().__init__()
        self.original = None
        self.fit = True
        self.label = QLabel()
        self.label.setAlignment(Qt.AlignCenter)
        self.label.setAccessibleName("保存的场景快照")
        self.setAlignment(Qt.AlignCenter)
        self.setWidget(self.label)
        self.setFrameShape(QScrollArea.NoFrame)
        self.setBackgroundRole(self.palette().Base)
        self.viewport().setAutoFillBackground(True)
        self.label.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Ignored)

    def show_image(self, image):
        self.original = QPixmap.fromImage(image)
        self.refresh_size()
        self.horizontalScrollBar().setValue(0)
        self.verticalScrollBar().setValue(0)

    def refresh_size(self):
        if self.original is None:
            return
        frame = self.viewport().size()
        ratio = self.devicePixelRatioF()
        available = QSize(max(1, int(frame.width() * ratio)), max(1, int(frame.height() * ratio)))
        pixmap = self.original
        if self.fit and (pixmap.width() > available.width() or pixmap.height() > available.height()):
            pixmap = pixmap.scaled(available, Qt.KeepAspectRatio, Qt.SmoothTransformation)
        pixmap.setDevicePixelRatio(ratio)
        self.label.setPixmap(pixmap)
        self.label.resize(
            max(1, round(pixmap.width() / ratio)),
            max(1, round(pixmap.height() / ratio)),
        )

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self.refresh_size()


class EmbeddedOriginalPreview(QDialog):
    """Show a verified archived original separately from any scene snapshot."""

    def __init__(self, viewer, record):
        super().__init__(viewer)
        source, filename, identity = record
        self.setWindowTitle("内嵌原片 · 只读 SDR 预览")
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.resize(750, 620)
        self.pane = PreviewPane()
        self.pane.label.setAccessibleName("内嵌原片")
        self.detail = QLabel(f"{filename} · 正在核对内嵌原片…")
        self.detail.setTextFormat(Qt.PlainText)
        self.detail.setWordWrap(True)
        layout = QVBoxLayout(self)
        layout.addWidget(self.detail)
        layout.addWidget(self.pane)

        suffix = Path(filename).suffix.lower()
        self.is_heif = suffix in (".heic", ".heif")
        self.folder = QTemporaryDir(QDir.temp().filePath("balloonbox-original-preview-XXXXXX"))
        self.input = self.folder.filePath("embedded" + suffix)
        self.output = self.folder.filePath("picture.png")
        self.reading_original = True
        self.process = QProcess(self)
        self.process.finished.connect(self.loaded)
        self.process.errorOccurred.connect(self.process_error)
        if self.folder.isValid():
            self.process.start(str(viewer.inspector), [str(source.absolute()), "--original", self.input, identity])
        else:
            self.explain("无法创建内嵌原片预览的临时目录。")

    def explain(self, message):
        self.detail.setText(message)
        self.folder.remove()

    def process_error(self, error):
        if error == QProcess.FailedToStart:
            self.explain("无法启动项目读取工具。" if self.reading_original
                         else "无法启动 heif-convert；仍可逐字节另存内嵌原片。")

    def loaded(self, code, status):
        self.process.readAllStandardOutput()
        detail = bytes(self.process.readAllStandardError()).decode(errors="replace").strip()
        if code or status != QProcess.NormalExit:
            self.explain((detail.removeprefix("balloonbox-project: ") or "无法核对内嵌原片；未读取外链。")
                         if self.reading_original else "无法生成原片 SDR 预览；仍可逐字节另存原片。")
            return
        if self.reading_original and self.is_heif:
            self.reading_original = False
            self.process.start("heif-convert", ["--quiet", "--codec-threads", "2", "--tile-threads", "2",
                                                self.input, self.output])
            return
        reader = QImageReader(self.output if self.is_heif else self.input)
        reader.setAutoTransform(not self.is_heif)  # libheif already applies its display transform.
        image = reader.read()
        if image.isNull():
            self.explain("无法显示内嵌原片；仍可逐字节另存原片。")
            return
        if image.colorSpace().isValid():
            image = image.convertedToColorSpace(QColorSpace(QColorSpace.SRgb))
        self.pane.show_image(image)
        self.explain(f"内嵌原片 · {image.width()} × {image.height()} · SDR 查看（不是场景快照）")

    def closeEvent(self, event):
        if self.process.state() != QProcess.NotRunning:
            self.process.blockSignals(True)
            self.process.kill()
            self.process.waitForFinished()
        self.folder.remove()
        super().closeEvent(event)


def project_icon():
    # Template already shared byte-for-byte by the two native projects.
    resources = Path(__file__).resolve().parents[6] / "Sources/BalloonBox/Resources"
    icon = QIcon(str(resources / "MenuBarIcon.png"))
    icon.addFile(str(resources / "MenuBarIcon@2x.png"))
    return icon


class SavedPhysicsPreview(QDialog):
    def __init__(self, viewer, state):
        super().__init__(viewer)
        self.setWindowTitle("保存的物理状态 · 只读")
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.resize(675, 420)
        layout = QVBoxLayout(self)
        pause = self.saved_flag(state.get("paused"), "已暂停", "未暂停")
        checkpoint = "已保存" if state["checkpointSaved"] else "未记录"
        self.summary = self.note(f"存档中的全局物理：{pause}　·　物理检查点：{checkpoint}")
        layout.addWidget(self.summary)
        layout.addWidget(self.note("全局暂停、单件固定和表面锚点是独立状态。"
                                   "下列信息来自文件，不运行物理，也不读取外部模型。"))
        items = QTreeWidget(self)
        items.setAccessibleName("存档中各物体的物理状态")
        items.setHeaderLabels(["物体", "单件固定", "导入表面锚", "局部施力"])
        items.setRootIsDecorated(False)
        items.setAlternatingRowColors(True)
        items.header().setSectionResizeMode(QHeaderView.ResizeToContents)
        items.header().setStretchLastSection(True)
        for item in state["bodies"]:
            fixed = self.saved_flag(item.get("fixed"), "已固定", "未固定")
            anchor = ("未保存" if item.get("anchorSaved") is False else
                      self.saved_flag(item.get("anchorEnabled"), "已启用", "已停用"))
            force = self.saved_flag(item.get("forceSaved"), "已保存", "未保存")
            if item.get("forceSaved") is True:
                if shape := item.get("footprintShape"):
                    force += " · " + {"ellipse": "椭圆", "rectangle": "矩形"}.get(shape, shape)
                if (area := item.get("footprintSquareMetres")) is not None:
                    force += f" · {area*1e6:.2f} mm²"
                if (axis := item.get("localDirection")) is not None:
                    force += " · 局部方向 (" + ", ".join(f"{value:.3g}" for value in axis) + ")"
            items.addTopLevelItem(QTreeWidgetItem([item["name"], fixed, anchor, force]))
        layout.addWidget(items)
        pairs = state.get("heldContacts")
        summary = ("未记录" if pairs is None else "无" if not pairs else "、".join(
            (item.get("subject") or "未匹配物体") + " / " + (item.get("prop") or "未匹配道具") for item in pairs))
        self.contacts = self.note(f"已保存的 Round 持续接触记录：{summary}。这不是穿模或「是否能继续物理」的判定。")
        layout.addWidget(self.contacts)
        controls = QDialogButtonBox(QDialogButtonBox.Close, self)
        controls.rejected.connect(self.close)
        layout.addWidget(controls)

    @staticmethod
    def saved_flag(value, yes, no):
        return yes if value is True else no if value is False else "未记录"

    @staticmethod
    def note(text):
        label = QLabel(text)
        label.setTextFormat(Qt.PlainText)
        label.setWordWrap(True)
        label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        return label


class ProjectPreview(QMainWindow):
    def __init__(self, inspector, *, open_scene_window=None):
        super().__init__()
        self.inspector = inspector
        self.open_scene_window = open_scene_window
        self.editable_stage = None
        self.pending = self.original_copy = self.original_preview = self.queued_project = None
        self.setAcceptDrops(True)
        self.photo_record = None
        self.native_project = self.native_handoff = None
        self.saved_physics = self.physics_window = None
        self.last_directory = ""
        self.setWindowTitle("BalloonBox · 项目预览")
        icon = project_icon()
        if not icon.isNull():
            self.setWindowIcon(icon)
        self.resize(850, 680)
        self.setMinimumSize(470, 340)

        self.open_action = QAction("打开项目…", self)
        self.open_action.setShortcut("Ctrl+O")
        self.open_action.triggered.connect(self.choose)

        self.fit_action = QAction("适合窗口", self, checkable=True, checked=True)
        self.fit_action.setShortcut("F")
        self.fit_action.toggled.connect(self.set_fit)
        self.fit_action.setEnabled(False)

        toolbar = self.addToolBar("项目预览")
        toolbar.setMovable(False)
        toolbar.setToolButtonStyle(Qt.ToolButtonTextOnly)
        toolbar.addAction(self.open_action)
        static_action = QAction("打开静态 GLB…", self)
        static_action.triggered.connect(self.choose_static)
        toolbar.addAction(static_action)
        stage_action = QAction("新建摆位场景", self)
        stage_action.triggered.connect(self.open_static_stage)
        toolbar.addAction(stage_action)
        self.edit_scene_action = QAction("在工作台中打开此场景", self)
        self.edit_scene_action.setToolTip(
            "同一次运行已打开时切到正在编辑的窗口；否则在新窗口打开，不替换当前场景。"
            if open_scene_window is not None else
            "在新工作台窗口打开已保存的 Linux 场景，不替换已在编辑的场景。")
        self.edit_scene_action.setEnabled(False)
        self.edit_scene_action.triggered.connect(self.edit_scene)
        toolbar.addAction(self.edit_scene_action)
        toolbar.addSeparator()
        toolbar.addAction(self.fit_action)
        self.photo_action = QAction("另存内嵌原片…", self)
        self.photo_action.setEnabled(False)
        self.photo_action.setToolTip("原照片逐字节另存，含原 HDR、辅助深度与 EXIF（可能有地点）；"
                                     "不会改写项目或覆盖已有文件。")
        self.photo_action.triggered.connect(self.choose_original)
        toolbar.addAction(self.photo_action)
        self.view_original_action = QAction("查看内嵌原片…", self)
        self.view_original_action.setEnabled(False)
        self.view_original_action.setToolTip("单独查看原片的 SDR 影像，不读取外链，也不替代场景快照。")
        self.view_original_action.triggered.connect(self.view_original)
        toolbar.addAction(self.view_original_action)
        self.handoff_action = QAction("打包原生项目与外部原件…", self)
        self.handoff_action.setEnabled(False)
        self.handoff_action.setToolTip("原项目不改写；保存的物理和原片完整保留，外部原件按 SHA-256 查找。"
                                       "包可能含原照片或项目私有信息。Linux 不运行其中的物理。")
        self.handoff_action.triggered.connect(self.choose_native_handoff)
        toolbar.addAction(self.handoff_action)

        self.physics_action = QAction("查看保存的物理状态…", self)
        self.physics_action.setEnabled(False)
        self.physics_action.setToolTip("只读查看此原生存档的暂停、固定、表面锚点、局部作用与已保存接触。")
        self.physics_action.triggered.connect(self.view_saved_physics)
        toolbar.addAction(self.physics_action)

        blank = QWidget()
        blank_layout = QVBoxLayout(blank)
        blank_layout.setContentsMargins(36, 24, 36, 24)
        blank_layout.addStretch()
        self.heading = QLabel()
        self.heading.setTextFormat(Qt.PlainText)
        self.heading.setAlignment(Qt.AlignCenter)
        font = self.heading.font()
        font.setPointSize(font.pointSize() + 7)
        font.setBold(True)
        self.heading.setFont(font)
        blank_layout.addWidget(self.heading)
        self.details = QLabel()
        self.details.setTextFormat(Qt.PlainText)
        self.details.setAlignment(Qt.AlignCenter)
        self.details.setWordWrap(True)
        blank_layout.addWidget(self.details)
        self.blank_physics_button = QPushButton("查看保存的物理状态…", blank)
        self.blank_physics_button.clicked.connect(self.view_saved_physics)
        blank_layout.addWidget(self.blank_physics_button, alignment=Qt.AlignHCenter)
        blank_layout.addStretch()

        self.pages = QStackedWidget()
        self.pane = PreviewPane()
        self.pages.addWidget(blank)
        self.pages.addWidget(self.pane)
        self.setCentralWidget(self.pages)
        self.statusBar().setSizeGripEnabled(True)
        self.photo_note = QLabel()
        self.photo_note.setTextFormat(Qt.PlainText)
        self.statusBar().addPermanentWidget(self.photo_note)
        self.placeholder("打开 BalloonBox 项目", "查看 .bbproj、.bbprojgz、.bbstage 或 .bbstagegz 保存时的场景快照。")

        self.loader = QProcess(self)
        self.loader.finished.connect(self.loaded)
        self.loader.errorOccurred.connect(self.process_error)

    def placeholder(self, title, message, status="只读预览"):
        self.fit_action.setEnabled(False)
        self.pane.original = None
        self.pane.label.clear()
        self.heading.setText(title)
        self.details.setText(message)
        self.blank_physics_button.setVisible(self.saved_physics is not None)
        self.pages.setCurrentIndex(0)
        self.statusBar().showMessage(status)

    def set_fit(self, fit):
        self.pane.fit = fit
        self.fit_action.setText("适合窗口" if fit else "原始像素")
        self.pane.refresh_size()

    def choose(self):
        path, _ = QFileDialog.getOpenFileName(
            self, "打开 BalloonBox 项目", self.last_directory,
            "BalloonBox 项目与静态场景 (*.bbproj *.bbprojgz *.bbstage *.bbstagegz);;所有文件 (*)",
        )
        if path:
            self.open_project(Path(path))

    def choose_static(self):
        path, _ = QFileDialog.getOpenFileName(self, "另开静态模型", self.last_directory, "GLB 模型 (*.glb)")
        if path:
            script = Path(__file__).with_name("static_asset_viewer.py")
            started, _ = QProcess.startDetached(sys.executable, [str(script), path])
            if not started:
                self.statusBar().showMessage("无法打开静态模型查看器。")

    def open_static_stage(self):
        self.start_workbench()

    def edit_scene(self):
        if self.editable_stage is not None:
            self.start_workbench(self.editable_stage)

    def start_workbench(self, path=None):
        if self.open_scene_window is not None:
            self.open_scene_window(path)
            return
        launcher = Path(__file__).resolve().parents[4] / "launch-workbench-files.sh"
        arguments = [str(path)] if path is not None else []
        started, _ = QProcess.startDetached(str(launcher), arguments, str(launcher.parent))
        if not started:
            self.statusBar().showMessage("无法启动静态摆位工作区。")

    @staticmethod
    def dropped_project(event):
        urls = event.mimeData().urls()
        if len(urls) == 1 and urls[0].isLocalFile() and event.possibleActions() & Qt.CopyAction:
            path = Path(urls[0].toLocalFile())
            if path.suffix.lower() in NATIVE_PROJECT_SUFFIXES + STAGE_SUFFIXES:
                event.setDropAction(Qt.CopyAction)
                event.accept()
                return path
        event.ignore()
        return None

    def dragEnterEvent(self, event):
        self.dropped_project(event)

    def dragMoveEvent(self, event):
        self.dropped_project(event)

    def dropEvent(self, event):
        if path := self.dropped_project(event):
            QTimer.singleShot(0, lambda: self.open_project(path) if self.isVisible() else None)

    def open_project(self, path):
        if self.physics_window is not None:
            self.physics_window.close()
        self.saved_physics = None
        self.physics_action.setEnabled(False)
        if self.original_preview is not None:
            self.original_preview.close()
        self.view_original_action.setEnabled(False)
        self.editable_stage = None
        self.edit_scene_action.setEnabled(False)
        self.native_project = None
        self.handoff_action.setEnabled(False)
        self.setWindowTitle(f"{path.name} · BalloonBox 项目预览")
        if self.loader.state() != QProcess.NotRunning:
            self.queued_project = path
            self.placeholder("正在读取选择的项目快照", path.name)
            return
        self.queued_project = None
        self.photo_record = None
        self.photo_action.setEnabled(False)
        self.photo_note.clear()
        self.placeholder("正在读取保存的快照", path.name)
        self.last_directory = str(path.absolute().parent)
        scratch = QTemporaryDir(QDir.temp().filePath("balloonbox-preview-XXXXXX"))
        if not scratch.isValid():
            self.placeholder("无法读取项目", "无法创建本次预览所需的临时目录。")
            return
        target = Path(scratch.path()) / "preview.png"
        self.pending = (path, target, scratch)
        self.open_action.setEnabled(False)
        self.loader.start(str(self.inspector), [str(path.absolute()), "--preview-if-present", str(target.absolute())])

    def release(self):
        current, self.pending = self.pending, None
        self.open_action.setEnabled(True)
        return current

    def loaded(self, exit_code, exit_status):
        current = self.release()
        if current is None:
            return
        path, target, scratch = current
        output = bytes(self.loader.readAllStandardOutput())
        detail = bytes(self.loader.readAllStandardError()).decode(errors="replace").strip()
        detail = detail.removeprefix("balloonbox-project: ")
        try:
            if self.queued_project is not None:
                self.open_project(self.queued_project)
                return
            if exit_status != QProcess.NormalExit or exit_code != 0:
                self.placeholder("无法打开项目", detail or "项目不能读取，或文件已损坏。", path.name)
                return
            info = json.loads(output)
            self.describe_photo(path, info)
            self.saved_physics = info.get("savedPhysics")
            self.physics_action.setEnabled(self.saved_physics is not None)
            is_stage = info.get("format") in ("bbstage", "bbstagegz")
            if info.get("format") in ("bbproj", "bbprojgz"):
                self.native_project = path.absolute()
                self.handoff_action.setEnabled(self.native_handoff is None)
            if is_stage:
                self.editable_stage = path.absolute()
                self.edit_scene_action.setEnabled(True)
            header = info.get("preview")
            if header is None:
                hint = ("在 Linux 工作台「另存场景」勾选「包含视口快照」，待画面稳定后保存。"
                        if is_stage else "可以在 BalloonBox 保存含场景快照的项目后再查看。")
                if self.view_original_action.isEnabled():
                    hint += "\n也可用工具栏「查看内嵌原片」单独查看照片。"
                if self.saved_physics is not None:
                    hint += "\n可从工具栏查看文件保存的物理状态，无需场景快照。"
                if self.native_project is not None:
                    hint += "\n没有快照也可原样打包原生项目和外部原件，保留保存时的物理状态。"
                self.placeholder("此项目没有已保存快照", hint, path.name)
                return
            image = QImage(str(target), "PNG")
            if image.isNull() or [image.width(), image.height()] != [header["width"], header["height"]]:
                self.placeholder("无法显示快照", "项目中的 PNG 预览损坏。原项目未改动。", path.name)
                return
            self.pages.setCurrentIndex(1)
            self.pane.show_image(image)
            self.fit_action.setEnabled(True)
            source = SOURCES.get(header["source"], "保存时的快照")
            self.statusBar().showMessage(f"{path.name}   ·   {source}   ·   {image.width()} × {image.height()}   ·   SDR")
        except (ValueError, KeyError, TypeError):
            self.placeholder("无法打开项目", "读取工具未返回可识别的项目信息。", path.name)
        finally:
            scratch.remove()

    def view_saved_physics(self):
        if self.physics_window is None and self.saved_physics is not None:
            pane = self.physics_window = SavedPhysicsPreview(self, self.saved_physics)
            pane.finished.connect(lambda _: setattr(self, "physics_window", None))
            pane.show()
        elif self.physics_window is not None:
            self.physics_window.raise_()
            self.physics_window.activateWindow()

    def describe_photo(self, path, info):
        photo = info.get("photo") or {}
        embedded = info.get("embeddedOriginal")
        filename = Path(photo.get("filename") or "背景原片").name
        identity = photo.get("sha256")
        if embedded and isinstance(identity, str) and len(identity) == 64:
            self.photo_record = path, filename, identity
            self.photo_note.setText(f"内嵌原片：{filename}")
        elif embedded:
            self.photo_note.setText("原片已内嵌，但缺少可核对的指纹")
        elif photo:
            self.photo_note.setText(f"外部背景引用：{filename}（只读，不访问）")
        else:
            self.photo_note.clear()
        self.photo_action.setEnabled(self.photo_record is not None and self.original_copy is None)
        self.view_original_action.setEnabled(
            self.photo_record is not None and Path(filename).suffix.lower() in ORIGINAL_PREVIEW_SUFFIXES)

    def view_original(self):
        if self.original_preview is None and self.photo_record is not None:
            preview = self.original_preview = EmbeddedOriginalPreview(self, self.photo_record)
            preview.finished.connect(self.release_original_preview)
            preview.show()
        elif self.original_preview is not None:
            self.original_preview.raise_()
            self.original_preview.activateWindow()

    def release_original_preview(self):
        self.original_preview = None

    def choose_original(self):
        if self.photo_record is None or self.original_copy is not None:
            return
        source, filename, identity = self.photo_record
        suffix = Path(filename).suffix
        filter_text = f"原照片 (*{suffix})" if suffix else "原照片 (*)"
        name, _ = QFileDialog.getSaveFileName(
            self, "另存内嵌原片（原 EXIF、HDR、深度均保留）", str(source.absolute().parent / filename),
            filter_text, options=QFileDialog.DontConfirmOverwrite,
        )
        if not name:
            return
        destination = Path(name).absolute()
        if destination.exists() or destination.is_symlink():
            self.statusBar().showMessage("目标文件已存在，未覆盖。请选不同名称。")
            return
        folder = QTemporaryDir(str(destination.parent / ".bb-original-copy-XXXXXX"))
        if not folder.isValid():
            self.statusBar().showMessage("无法准备原片写入；项目和现有文件未改。")
            return
        staged = Path(folder.filePath("verified-original"))
        proc = QProcess(self)
        self.original_copy = proc, folder
        self.photo_action.setEnabled(False)
        self.statusBar().showMessage("正在核对原片并另存；项目保持只读。")

        def complete(code, status=QProcess.NormalExit):
            if self.original_copy is None or self.original_copy[0] is not proc:
                return
            self.original_copy = None
            try:
                if code or status != QProcess.NormalExit:
                    detail = bytes(proc.readAllStandardError()).decode(errors="replace").strip()
                    raise ValueError(detail.removeprefix("balloonbox-project: ") or "未能取回内嵌原片。")
                os.link(staged, destination)
                self.statusBar().showMessage(f"已另存原片：{destination.name}；项目未改。")
            except FileExistsError:
                self.statusBar().showMessage("目标文件已存在，未覆盖。请选不同名称。")
            except (OSError, ValueError) as error:
                self.statusBar().showMessage(f"未另存原片：{error}")
            finally:
                folder.remove()
                proc.deleteLater()
                self.photo_action.setEnabled(self.photo_record is not None)

        proc.finished.connect(complete)
        proc.errorOccurred.connect(lambda error: complete(1) if error == QProcess.FailedToStart else None)
        proc.start(str(self.inspector), [str(source.absolute()), "--original", str(staged), identity])

    def choose_native_handoff(self):
        if self.native_project is None or self.native_handoff is not None:
            return
        project = self.native_project
        root = str(project.parent)
        sources = QFileDialog.getExistingDirectory(self, "选含外部原件的文件夹（搜索子目录）", root)
        if not sources:
            return
        output = QFileDialog.getExistingDirectory(self, "选交接包的输出文件夹", root)
        if not output:
            return
        temporary = QTemporaryDir(str(Path(output) / ".bb-native-handoff-XXXXXX"))
        if not temporary.isValid():
            self.statusBar().showMessage("输出位置无法写入；原项目未改动。")
            return
        staged = Path(temporary.path())
        process = QProcess(self)
        self.native_handoff = process, temporary
        self.handoff_action.setEnabled(False)
        self.statusBar().showMessage("正在保留原项目并按 SHA-256 搜寻外部原件…")

        def finished(code, status):
            if self.native_handoff is None or self.native_handoff[0] is not process:
                return
            self.native_handoff = None
            try:
                if code or status != QProcess.NormalExit:
                    detail = bytes(process.readAllStandardError()).decode(errors="replace").strip()
                    raise ValueError(detail or "未能读取原项目。")
                outcome = json.loads(bytes(process.readAllStandardOutput()))
                published = publish_folder(staged, project.stem + " - 原项目交接")
                self.statusBar().showMessage(f"已打包 {outcome['count']} 个外部原件：{published.name}。原生项目未改动。")
            except (OSError, ValueError, KeyError) as error:
                self.statusBar().showMessage(f"未发布交接包：{error}")
            finally:
                temporary.remove()
                process.deleteLater()
                self.handoff_action.setEnabled(self.native_project is not None)

        process.finished.connect(finished)
        process.errorOccurred.connect(lambda error: finished(1, QProcess.CrashExit)
                                       if error == QProcess.FailedToStart else None)
        worker = Path(__file__).with_name("stage_native_handoff.py")
        process.start(sys.executable, ["-B", str(worker), str(self.inspector), str(project), sources, str(staged)])

    def process_error(self, error):
        if error != QProcess.FailedToStart:
            return
        self.queued_project = None
        current = self.release()
        if current:
            current[2].remove()
        self.placeholder(
            "项目读取工具未就绪",
            "请先构建 balloonbox-project；此窗口不会改写真项目或尝试自行猜读文件。",
        )

    def closeEvent(self, event):
        self.queued_project = None
        if self.original_preview is not None:
            self.original_preview.close()
        if self.original_copy is not None:
            (proc, folder), self.original_copy = self.original_copy, None
            proc.blockSignals(True)
            proc.kill()
            proc.waitForFinished()
            proc.deleteLater()
            folder.remove()
            self.photo_action.setEnabled(self.photo_record is not None)
        if self.native_handoff is not None:
            (process, temporary), self.native_handoff = self.native_handoff, None
            process.blockSignals(True)
            process.kill()
            process.waitForFinished()
            process.deleteLater()
            temporary.remove()
        if self.loader.state() != QProcess.NotRunning:
            self.loader.kill()
            self.loader.waitForFinished()
        super().closeEvent(event)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path, nargs="?")
    parser.add_argument("--inspector", type=Path)
    args = parser.parse_args()
    source = Path(__file__).resolve().parents[1] / ".build"
    inspector = args.inspector or next(
        (candidate for mode in ("release", "debug")
         if (candidate := source / mode / "balloonbox-project").is_file()),
        source / "release" / "balloonbox-project",
    )
    QApplication.setAttribute(Qt.AA_EnableHighDpiScaling)
    QApplication.setAttribute(Qt.AA_UseHighDpiPixmaps)
    app = QApplication([])
    app.setApplicationName("BalloonBox 项目预览")
    app.setDesktopFileName("com.balloonbox.ProjectPreview")
    window = ProjectPreview(inspector)
    window.show()
    if args.project:
        QTimer.singleShot(0, lambda: window.open_project(args.project))
    return app.exec()


if __name__ == "__main__":
    raise SystemExit(main())
