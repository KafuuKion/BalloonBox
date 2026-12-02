"""Source-verified SDR backdrop and pixel compositing for the static stage."""
import base64
from copy import deepcopy
import hashlib
from importlib.util import find_spec
import json
import math
from pathlib import Path
from shutil import copyfile, which

from PyQt5.QtCore import QObject, QBuffer, QIODevice, QProcess, QRect, QRectF, QTemporaryDir, Qt, pyqtSignal
from PyQt5.QtGui import QColorSpace, QImage, QImageReader, QPainter, QPixmap, QTransform
from PyQt5.QtWidgets import (QCheckBox, QDialog, QDialogButtonBox, QFileDialog, QFormLayout,
                             QLabel, QMessageBox, QSlider, QUndoCommand)
from stage_depth_link import DepthLink, file_hash, heif_source
from stage_background_light import BackgroundLightDialog, reference_color
from stage_hdr_preview import StageHDRPreview
from stage_camera import lens_configuration
from stage_jpeg_exif import plain_equivalent_focal_length
from stage_scene_file import STAGE_FILTER


PHOTO_SUFFIXES = (".png", ".jpg", ".jpeg", ".heic", ".heif")


def verified_embedded_photo(item):
    try:
        original = base64.b64decode(item["embeddedPhoto"], validate=True)
    except (ValueError, TypeError) as error:
        raise ValueError("内嵌背景原文件无法读取，请重联同一张原图。") from error
    if not original or hashlib.sha256(original).hexdigest() != item["sourceSHA256"]:
        raise ValueError("内嵌背景与保存的原图指纹不符，请重联同一张原图。")
    return original


def open_picture(path, expected=None):
    raw = path.read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    if expected is not None and digest != expected:
        raise ValueError("文件不是保存时的原背景图")
    buffer = QBuffer()
    buffer.setData(raw)
    buffer.open(QIODevice.ReadOnly)
    reader = QImageReader(buffer)
    reader.setDecideFormatFromContent(True)
    reader.setAutoTransform(True)
    if bytes(reader.format()).lower() not in (b"png", b"jpeg", b"jpg"):
        raise ValueError("当前只支持实际 PNG 或 JPEG 背景")
    image = reader.read()
    if image.isNull():
        raise ValueError("无法解码这张背景图")
    return image, digest


def prepare_picture(image):
    """Keep the display raster and only a flag for the original's PSD gamut."""
    space = image.colorSpace()
    wide_gamut = space.isValid() and space.primaries() != QColorSpace.Primaries.SRgb
    return srgb(image), wide_gamut


def srgb(image):
    if image.colorSpace().isValid():
        return image.convertedToColorSpace(QColorSpace(QColorSpace.SRgb))
    return image


def front_layer(data):
    image = QImage.fromData(base64.b64decode(data), "PNG")
    if not image.hasAlphaChannel():
        raise ValueError("渲染器未返回透明画布。")
    image = image.convertToFormat(QImage.Format_RGBA8888)
    image.reinterpretAsFormat(QImage.Format_RGBA8888_Premultiplied)
    return image


CENTER_CROP = (0.5, 0.5)


def crop_position(reference):
    return tuple((reference or {}).get("cropPosition") or CENTER_CROP)


def cover(photo, width, height, aspect, *, format=QImage.Format_RGBA8888_Premultiplied,
          position=CENTER_CROP):
    fit = max(aspect[0] / photo.width(), aspect[1] / photo.height())
    sw, sh = aspect[0] / fit, aspect[1] / fit
    src = QRectF(max(0, photo.width() - sw) * position[0],
                 max(0, photo.height() - sh) * position[1], sw, sh)
    result = QImage(width, height, format)
    result.fill(Qt.transparent)
    painter = QPainter(result)
    painter.setRenderHint(QPainter.SmoothPixmapTransform)
    painter.drawImage(QRectF(0, 0, width, height), photo, src)
    painter.end()
    return result


def over(back, layer):
    canvas = QImage(back)
    painter = QPainter(canvas)
    painter.drawImage(0, 0, layer)
    painter.end()
    return canvas


def same_background_source(first, second):
    return (first is not None and second is not None
            and all(first[key] == second[key] for key in ("asset", "sourceSHA256")))


class PhotoFramingDialog(QDialog):
    def __init__(self, source):
        super().__init__(source.stage)
        self.setWindowTitle("调整背景图取景")
        self.photo = source.hdr.image()
        self.aspect = source.stage.framing.resolution(editor=True)
        fg = source.stage.last_foreground
        self.foreground = (fg if fg is not None and source.stage.presented_view
                           and tuple(source.stage.presented_view["aspect"]) == self.aspect else None)
        scale = min(510 / self.aspect[0], 360 / self.aspect[1])
        self.frame_size = tuple(max(1, round(n * scale)) for n in self.aspect)
        self.picture = QLabel()
        self.picture.setAlignment(Qt.AlignCenter)
        self.picture.setAccessibleName("背景取景预览")
        layout = QFormLayout(self)
        layout.addRow(self.picture)
        info = QLabel("只移动画幅内的背景，不改变物体、镜头或原照片。"
                      "原照片深度登记仍使用原画幅。")
        info.setWordWrap(True)
        layout.addRow(info)
        self.fields = []
        sw, sh = self.photo.width(), self.photo.height()
        w, h = self.aspect
        for label, original, available in zip(("左右构图", "上下构图"),
                                              crop_position(source.reference),
                                              (sw * h > sh * w, sw * h < sh * w)):
            field = QSlider(Qt.Horizontal)
            field.setAccessibleName(label)
            field.setRange(0, 100)
            field.setValue(round(100 * original))
            field.setEnabled(available)
            field.valueChanged.connect(self.draw)
            self.fields.append(field)
            layout.addRow(label, field)
        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel | QDialogButtonBox.Reset)
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        buttons.button(QDialogButtonBox.Reset).clicked.connect(self.center)
        layout.addRow(buttons)
        self.draw()

    def position(self):
        return tuple(field.value() / 100 for field in self.fields)

    def center(self):
        for field in self.fields:
            field.setValue(50)

    def draw(self):
        backdrop = cover(self.photo, *self.frame_size, self.aspect, position=self.position())
        if self.foreground is not None:
            foreground = self.foreground.scaled(*self.frame_size, Qt.IgnoreAspectRatio, Qt.SmoothTransformation)
            backdrop = over(backdrop, foreground)
        self.picture.setPixmap(QPixmap.fromImage(backdrop))


class PhotoFramingEdit(QUndoCommand):
    def __init__(self, source, after):
        super().__init__("调整背景图取景")
        self.source, self.before, self.after = source, crop_position(source.reference), after

    def redo(self):
        self.source.apply_crop(self.after)

    def undo(self):
        self.source.apply_crop(self.before)


class BackgroundEdit(QUndoCommand):
    def __init__(self, source, label, after, prepared):
        super().__init__(label)
        self.source, self.before, self.after = source, deepcopy(source.reference), after
        self.prepared = prepared

    def keep_saved_storage(self, leaving):
        current = self.source.reference
        if not same_background_source(current, leaving):
            return
        earlier, saved = leaving.get("embeddedPhoto"), current.get("embeddedPhoto")
        correction = current.get("depthEdit") or {}
        retained = correction.get("retainedRecord")
        # Saving changes storage, not which photo or depth edit is visible.
        # Carry the photo embedding choice and the exact saved sparse bytes
        # through history without copying them to a different source/version.
        for side in ("before", "after"):
            reference = getattr(self, side)
            if reference is None or reference["sourceSHA256"] != leaving["sourceSHA256"]:
                continue
            updated = dict(reference)
            # An exact original also belongs to an earlier path of the same
            # photo. Disabling embedding at the new path does not establish
            # that the old path has an external copy of its own.
            if (earlier != saved and reference.get("embeddedPhoto") == earlier
                    and (saved is not None or same_background_source(reference, leaving))):
                if saved is None:
                    updated.pop("embeddedPhoto", None)
                else:
                    updated["embeddedPhoto"] = saved
            linked = reference.get("depthEdit")
            if (retained and linked and linked["sourceSHA256"] == correction["sourceSHA256"]
                    and not linked.get("retainedRecord")):
                updated["depthEdit"] = {**linked, "retainedRecord": retained}
            if updated != reference:
                setattr(self, side, updated)

    def redo(self):
        self.keep_saved_storage(self.before)
        self.source.apply(self.after, self.prepared)
        self.prepared = None  # History retains the source reference, not a full decoded image.

    def undo(self):
        self.keep_saved_storage(self.after)
        self.source.apply(self.before)


class StageBackground(QObject):
    picture_changed = pyqtSignal()

    def __init__(self, stage):
        super().__init__(stage)
        self.stage = stage
        self.reference = self.image = self.preview_cache = None
        self.import_context = object()
        self.wide_gamut = False
        self.problem = ""
        self.converter = None
        self.embedded_dir, self.embedded_paths = None, {}
        self.depth = DepthLink(self)
        self.hdr = StageHDRPreview(self)

    def source_path(self, item, *, verify_embedded=False):
        """Resolve the original input without substituting a rendered preview."""
        logical = Path(item["asset"])
        encoded = item.get("embeddedPhoto")
        if encoded is None:
            return logical
        identity = item["sourceSHA256"]
        key = identity, logical.name
        cached = self.embedded_paths.get(key)
        if cached is not None and not verify_embedded:
            return cached
        original = verified_embedded_photo(item)
        if cached is not None:
            return cached
        if self.embedded_dir is None:
            self.embedded_dir = QTemporaryDir()
        if not self.embedded_dir.isValid():
            raise OSError("无法准备内嵌背景的临时原文件。")
        folder = Path(self.embedded_dir.filePath(identity))
        folder.mkdir(mode=0o700, exist_ok=True)
        path = folder / logical.name
        path.write_bytes(original)
        self.embedded_paths[key] = path
        return path

    def photo_destination(self, item, suffix):
        logical = Path(item["asset"])
        folder = self.stage.path.parent if item.get("embeddedPhoto") and self.stage.path else logical.parent
        if not folder.is_dir():
            folder = Path.home()
        return folder / (logical.stem + suffix)

    def photo_metadata_reference(self):
        item = self.reference
        return {**item, "asset": str(self.source_path(item))} if item is not None else None

    def serializable(self, item, embed):
        if not item:
            return item
        result = dict(item)
        if embed:
            original = self.source_path(item).read_bytes()
            if hashlib.sha256(original).hexdigest() != item["sourceSHA256"]:
                raise ValueError("背景原文件已变化；请先重联同一张原图。")
            result["embeddedPhoto"] = base64.b64encode(original).decode("ascii")
        elif result.get("embeddedPhoto") and embed is False:
            if not self.depth.external_matches(item):
                raise ValueError("内嵌仍是唯一可用的原图。请先重联同一张外部原片，再取消内嵌。")
            result.pop("embeddedPhoto")
        return self.depth.serializable(result, carry_record=True)

    def add_menu(self, menu):
        self.summary = menu.addAction("")
        self.summary.setEnabled(False)
        menu.addSeparator()
        self.import_photo = menu.addAction("导入 PNG / JPEG / HEIC 背景…", self.choose)
        self.import_stage = menu.addAction("从静态场景带入原背景与深度…", self.choose_stage_background)
        self.import_open_scene = menu.addMenu("从打开的场景带入原背景与深度")
        self.import_open_scene.setToolTipsVisible(True)
        self.import_native = menu.addAction("从 BalloonBox 项目带入内嵌原背景…", self.choose_native_background)
        self.relink = menu.addAction("重联原背景图…", lambda: self.choose(relink=True))
        self.extract_original = menu.addAction("另存内嵌背景原文件…", self.save_original)
        self.crop = menu.addAction("调整背景图取景…", self.choose_crop)
        self.remove = menu.addAction("移除背景图", lambda: self.record("移除背景图", None))
        self.light_hint = menu.addAction("从背景参考灯光…", self.suggest_light)
        self.hdr.add_menu(menu)
        self.depth.add_menu(menu)
        menu.aboutToShow.connect(self.describe)

    def describe(self):
        name = Path(self.reference["asset"]).name if self.reference else "无背景图"
        if self.reference and self.reference.get("embeddedPhoto"):
            name += " · 已内嵌原图"
        self.summary.setText(f"{name} · {self.problem}" if self.problem else name)
        self.relink.setEnabled(bool(self.reference))
        self.extract_original.setEnabled(bool(self.reference and self.reference.get("embeddedPhoto")))
        self.remove.setEnabled(bool(self.reference))
        photo = self.image
        frame = self.stage.framing.resolution(editor=True)
        self.crop.setEnabled(photo is not None and (photo.width() * frame[1] != photo.height() * frame[0]
                                                  or crop_position(self.reference) != CENTER_CROP))
        self.light_hint.setEnabled(self.image is not None)
        self.refresh_open_scenes()
        self.import_photo.setText("替换背景图（不沿用旧深度或参考）…" if self.reference
                                  else "导入 PNG / JPEG / HEIC 背景…")
        self.stage.refresh_background_warning()

    def refresh_open_scenes(self):
        menu = self.import_open_scene
        menu.clear()
        sources = [scene for scene in self.stage.other_open_scenes() if scene.background.reference]
        menu.setEnabled(bool(sources))
        for index, scene in enumerate(sources, 1):
            action = menu.addAction(f"{index}. {scene.windowTitle().replace('&', '&&')}")
            image = Path(scene.background.reference["asset"]).name
            action.setToolTip(f"{scene.path or '未保存场景'}\n当前照片：{image}（包括未保存的更改）")
            action.triggered.connect(lambda _, window=scene: self.choose_open_scene_background(window))

    def choose_open_scene_background(self, window):
        source = window.background
        if not (item := source.reference):
            self.stage.report("这份打开的场景已无背景；当前场景未改变。")
            return
        try:
            # A sparse version already held by the source also travels when
            # its external correction is gone. Never copy decoded pixels.
            reference = source.depth.serializable(deepcopy(item))
        except OSError as error:
            self.stage.report(f"未带入打开场景的背景：{error} 当前背景未改。")
            return
        self.confirm_scene_background(reference, str(window.path) if window.path else window.windowTitle())

    def save_original(self):
        item = self.reference
        if not item or not item.get("embeddedPhoto"):
            return
        logical = Path(item["asset"])
        suffix = logical.suffix
        default = self.photo_destination(item, suffix)
        dialog = QFileDialog(self.stage, "另存内嵌背景原文件", str(default),
                             f"原格式 (*{suffix} *{suffix.lower()})")
        dialog.setOption(QFileDialog.DontUseNativeDialog)
        dialog.setOption(QFileDialog.DontConfirmOverwrite)
        dialog.setAcceptMode(QFileDialog.AcceptSave)
        dialog.setDefaultSuffix(suffix.lstrip("."))
        note = QLabel("包含原有 HDR、深度及拍摄信息（可能含位置）；与成片的 EXIF 开关无关。"
                      "不会替换背景或修改场景。", dialog)
        note.setWordWrap(True)
        pane = dialog.layout()
        pane.addWidget(note, pane.rowCount(), 0, 1, pane.columnCount())
        if not dialog.exec():
            return
        target = Path(dialog.selectedFiles()[0])
        if target.suffix.lower() != suffix.lower():
            self.stage.report(f"另存原图请保留原扩展名 {suffix}。")
            return
        created = False
        try:
            # Saving the embedded original doesn't need the renderer's
            # temporary source file or a second disk copy of the same bytes.
            original = verified_embedded_photo(item)
            # Exclusive creation also protects dangling symlinks and files
            # created while the chooser was open, without requiring hardlinks.
            with target.open("xb") as stream:
                created = True
                stream.write(original)
        except FileExistsError:
            self.stage.report("已有同名文件，请另选文件名；没有覆盖原文件。")
            return
        except (OSError, ValueError) as error:
            if created:
                try:
                    target.unlink()
                except OSError:
                    pass
            self.stage.report(f"未另存原背景：{error}")
            return
        self.stage.report(f"已另存原背景：{target.name}。可选择重联；当前场景未修改。")

    def choose_crop(self):
        if self.image is None:
            return
        source = self.reference["sourceSHA256"]
        dialog = PhotoFramingDialog(self)
        if (dialog.exec() and self.reference and self.reference["sourceSHA256"] == source
                and dialog.position() != crop_position(self.reference)):
            self.stage.history.push(PhotoFramingEdit(self, dialog.position()))
            self.stage.history_actions()

    def apply_crop(self, position):
        self.reference = dict(self.reference)
        if position == CENTER_CROP:
            self.reference.pop("cropPosition", None)
        else:
            self.reference["cropPosition"] = list(position)
        self.stage.layout_revision += 1
        self.stage.changed()
        self.stage.render_soon()

    def suggest_light(self):
        photo = self.image
        if photo is None:
            return
        rgb = reference_color(photo)
        panel = self.stage.lights
        candidate = panel.default_light("背景参考光")
        if rgb is not None:
            candidate["rgb"] = rgb
        photo_view = self.hdr.image()
        aspect = self.stage.framing.resolution(editor=True)

        def reference(label, image, sample, size, camera, position=CENTER_CROP):
            scale = min(430 / size[0], 325 / size[1])
            width, height = (max(1, round(value * scale)) for value in size)
            plate = cover(image, width, height, size, position=position)
            colors = plate if sample is image else cover(sample, width, height, size, position=position)
            return label, plate, colors, size, camera, panel.default_point_position(camera)

        live = reference("当前编辑画幅", photo_view, photo, aspect, self.stage.editing_camera, crop_position(self.reference))
        references = [live]
        if fixed := self.stage.photo_capture.fixed_light_view():
            orientation, size, camera = fixed
            photo_colors = photo
            if orientation == 6:
                turn = QTransform().rotate(90)
                photo_view = photo_view.transformed(turn, Qt.SmoothTransformation)
                photo_colors = photo.transformed(turn, Qt.SmoothTransformation)
            references.insert(0, reference("已登记照片机位", photo_view, photo_colors, size, camera))
        dialog = BackgroundLightDialog(self.stage, candidate, references, suggested_color=rgb is not None)
        dialog.preview_changed.connect(panel.show_preview)
        try:
            accepted = dialog.exec()
        finally:
            panel.show_preview(None)
        if accepted and self.image is photo:
            lights, _ = panel.state()
            panel.record("加入背景参考光", (lights + [dialog.light], dialog.light["id"]))
            self.stage.report("已加入可编辑的背景参考灯；原手调灯保留。可调整灯位、色调和强度。")

    def recovery(self):
        if self.reference and self.converter is None:
            if ((self.problem and self.image is None)
                    or (not self.reference.get("embeddedPhoto") and not Path(self.reference["asset"]).is_file())):
                return "photo"
        if self.depth.missing_record():
            return "depth"
        return None

    def recover(self):
        route = self.recovery()
        if route == "photo":
            self.choose(relink=True)
        elif route == "depth":
            self.depth.choose_record(relink=True)

    def relink_directory(self, asset):
        return self.stage.relink_directory(asset, (self.reference or {}).get("asset"))

    def choose(self, *, relink=False):
        label = ("重联同一张原图" if relink else "替换背景图（不沿用旧深度或参考）"
                 if self.reference else "导入 2D 背景图")
        previous = str(Path(self.reference["asset"]).parent) if self.reference else ""
        formats = "图像 (*.png *.jpg *.jpeg *.heic *.heif *.HEIC *.HEIF)"
        match_lens = False
        if relink:
            path, _ = QFileDialog.getOpenFileName(
                self.stage, label, self.relink_directory(self.reference["asset"]), formats)
        else:
            dialog = QFileDialog(self.stage, label, previous, formats)
            dialog.setOption(QFileDialog.DontUseNativeDialog)
            dialog.setFileMode(QFileDialog.ExistingFile)
            lens = self.exif_lens_option(dialog)
            pane = dialog.layout()
            pane.addWidget(lens, pane.rowCount(), 0, 1, pane.columnCount())
            path = dialog.selectedFiles()[0] if dialog.exec() else ""
            match_lens = lens.isChecked()
        if path:
            self.import_photo_file(Path(path), relink=relink, match_lens=match_lens)

    def choose_stage_background(self):
        stage = self.stage
        start = str(stage.path.parent) if stage.path else ""
        filename, _ = QFileDialog.getOpenFileName(stage, "选择原背景所在的静态场景", start, STAGE_FILTER)
        if not filename or (source := stage.read_stage(Path(filename))) is None:
            return
        if not (reference := source.get("background")):
            stage.report("来源场景没有背景图；当前场景未改变。")
            return
        self.confirm_scene_background(reference)

    def confirm_scene_background(self, reference, origin=None):
        image = Path(reference["asset"]).name
        caption = image if origin is None else f"{image}\n来源场景：{origin}"
        dialog = QMessageBox(QMessageBox.Question, "带入静态场景的原背景", caption,
                             QMessageBox.Open | QMessageBox.Cancel, self.stage)
        dialog.setTextFormat(Qt.PlainText)
        dialog.setDefaultButton(QMessageBox.Cancel)
        dialog.setInformativeText("替换当前背景，保留当前摄影机位与画幅设置，不导入来源物体或灯光。"
                                  "照片原件保留原格式；选中的登记保留来源坐标。可一次撤回。")
        depth = bool(reference.get("depthEdit") or reference.get("originalDepthRegistration"))
        include_depth = QCheckBox("同时带入原照片的手修深度及已保存登记", dialog)
        include_depth.setEnabled(depth)
        include_depth.setChecked(depth)
        dialog.setCheckBox(include_depth)
        if dialog.exec() != QMessageBox.Open:
            return
        if not include_depth.isChecked():
            reference.pop("depthEdit", None)
            reference.pop("originalDepthRegistration", None)
        self.import_stage_background(reference)

    def import_stage_background(self, reference):
        def commit(prepared):
            self.record("从静态场景带入背景与深度", reference, prepared)
            self.stage.report("已带入原背景与选中的深度资料；当前摄影机位不变，可一次撤回。")

        self.prepare_stage_background(reference, commit)

    def prepare_stage_background(self, reference, complete):
        stage = self.stage
        context = self.import_context

        def fail(error):
            stage.report(f"未带入静态场景的背景：{error} 当前背景未改。")

        def loaded(photo, _, error, *, wide_gamut=False):
            if self.import_context is not context:
                return  # A scene or background was installed while this import ran.
            if error is not None:
                fail(error)
                return
            complete((photo, wide_gamut))

        try:
            photo, correction = self.depth.verified_paths(reference, pin=True)
        except (OSError, ValueError) as error:
            fail(error)
            return

        def decode():
            if heif_source(photo):
                self.decode_heif(photo, reference["sourceSHA256"], loaded)
            else:
                try:
                    picture, digest = open_picture(photo, reference["sourceSHA256"])
                except (OSError, ValueError) as error:
                    loaded(None, None, error)
                    return
                image, wide_gamut = prepare_picture(picture)
                loaded(image, digest, None, wide_gamut=wide_gamut)

        if correction is None:
            decode()
            return
        if self.depth.validator is not None:
            fail("上一份深度修正仍在核对。")
            return
        if not (worker := self.depth.command("BB_DEPTH_WORKER")):
            fail("需要启用独立深度工具才能带入手修；也可不勾选深度，只带入原背景。")
            return

        def verified(_, error):
            if self.import_context is not context:
                return
            if error is not None:
                fail(error)
            else:
                decode()

        self.depth.read_grid(worker, [str(photo), "1", str(correction)], verified)
        stage.report("正在用来源原片核对手修深度；当前场景可继续使用。")

    def choose_native_background(self):
        start = str(self.stage.path.parent) if self.stage.path else ""
        filename, _ = QFileDialog.getOpenFileName(self.stage, "选择带有内嵌照片的 BalloonBox 项目", start,
                                                   "BalloonBox 项目 (*.bbproj *.bbprojgz)")
        if not filename:
            return
        project = Path(filename).absolute()
        self.cancel_decode()
        temporary = QTemporaryDir()
        if not temporary.isValid():
            self.stage.report("不能准备内嵌原图的私有临时目录；当前背景未改。")
            return
        extracted = Path(temporary.filePath("original"))
        self.converter = process = QProcess(self)

        def finished(code, status):
            if self.converter is not process:
                return
            self.converter = None
            try:
                if code or status != QProcess.NormalExit:
                    message = bytes(process.readAllStandardError()).decode(errors="replace").strip()
                    raise ValueError(message or process.errorString())
                record = json.loads(bytes(process.readAllStandardOutput()))
                self.confirm_native_background(project, temporary, extracted, record)
            except (OSError, ValueError, KeyError) as error:
                temporary.remove()
                self.stage.report(f"未带入内嵌背景：{error}")
            finally:
                process.deleteLater()

        process.finished.connect(finished)
        process.errorOccurred.connect(lambda error: finished(1, QProcess.CrashExit)
                                      if error == QProcess.FailedToStart else None)
        process.start(str(self.stage.codec.with_name("balloonbox-project")),
                      [str(project), "--transfer-background", str(extracted)])
        self.stage.report("正在核对项目内嵌原片；当前摆位可继续使用。")

    def confirm_native_background(self, project, temporary, extracted, record):
        name, identity = record["filename"], record["sourceSHA256"]
        if Path(name).suffix.lower() not in PHOTO_SUFFIXES:
            raise ValueError("此内嵌原片格式不在当前背景解码器的支持范围。")
        dialog = QMessageBox(QMessageBox.Question, "带入内嵌原背景", name,
                             QMessageBox.Open | QMessageBox.Cancel, self.stage)
        dialog.setTextFormat(Qt.PlainText)
        dialog.setInformativeText("带入原照片本身（保留自带 HDR、深度和 EXIF）。不导入原项目的物体、灯光、"
                                  "深度修正、对齐比例或物理状态；不读取 macOS 外部书签。可撤回。")
        dialog.setDefaultButton(QMessageBox.Cancel)
        camera = record.get("camera")
        include_view = QCheckBox("同时采用原项目的照片取景姿态和已保存焦段（可单独撤回）", dialog)
        include_view.setEnabled(camera is not None)
        include_view.setChecked(camera is not None)
        dialog.setCheckBox(include_view)
        if dialog.exec() != QMessageBox.Open:
            temporary.remove()
            return
        apply_camera = include_view.isChecked()
        saved_camera = deepcopy(self.stage.camera)
        # This is a display name inside an attached file, not a path to read.
        reference = {"asset": str(project / name), "sourceSHA256": identity,
                     "embeddedPhoto": base64.b64encode(extracted.read_bytes()).decode("ascii")}

        def loaded(photo, _, error, *, wide_gamut=False):
            temporary.remove()
            if error:
                self.stage.report(f"未带入内嵌背景：{error}")
                return
            self.record("带入项目内嵌原背景", reference, (photo, wide_gamut))
            if apply_camera and self.stage.camera == saved_camera:
                target = {**saved_camera, "focusM": camera["focus"],
                          "angles": [math.degrees(camera["yaw"]), math.degrees(camera["tilt"])],
                          "fitSpanM": camera["distance"] / 2, "zoom": 1.0}
                if focal := camera.get("equivalentFocalLengthMM"):
                    target["focalLengthMM"] = focal
                    target["exifPhotoPixels"] = [photo.width(), photo.height()]
                self.stage.recall_camera("原项目的照片取景", target)
            self.stage.report("已带入项目内嵌原背景；不改变原项目文件。")

        if heif_source(name):
            self.decode_heif(extracted, identity, loaded)
        else:
            photo, digest = open_picture(extracted, identity)
            image, wide_gamut = prepare_picture(photo)
            loaded(image, digest, None, wide_gamut=wide_gamut)

    def can_read_lens(self, path=None):
        return bool(self.depth.command("BB_DEPTH_WORKER") or
                    find_spec("PIL") and (path is None or not heif_source(path)))

    def can_match_current_lens(self):
        return bool(self.reference and self.image is not None and self.converter is None
                    and self.can_read_lens(self.reference["asset"]))

    def match_current_lens(self):
        if not self.can_match_current_lens():
            return
        item, photo = self.reference, self.image
        previous = lens_configuration(self.stage.camera)

        def exact_original():
            if file_hash(source) != identity:
                raise ValueError("当前背景原件已变化；请先重联同一张原照片。")

        try:
            source, identity = self.source_path(item), item["sourceSHA256"]
            exact_original()
        except (OSError, ValueError) as error:
            self.stage.report(f"未按背景焦段取景：{error}")
            return

        def apply(mm):
            if self.reference is not item or self.image is not photo:
                return
            if lens_configuration(self.stage.camera) != previous:
                self.stage.report("读取期间镜头已由你调整，保留当前焦段。")
                return
            if mm is None:
                self.stage.report("原照片没有可用的 EXIF 等效焦段，镜头保持原样。")
                return
            try:
                exact_original()
            except (OSError, ValueError) as error:
                self.stage.report(f"未按背景焦段取景：{error}")
                return
            pixels = (photo.width(), photo.height())
            if previous == (mm, pixels):
                self.stage.report(f"摄影镜头已按原背景取景（{mm:g} mm 等效）。")
                return
            self.stage.framing.lens.change(mm, photo=pixels)
            self.stage.report(f"已按原背景取景（{mm:g} mm 等效）；可单独撤回，原照与深度不变。")

        self.stage.report("正在读取当前原背景的 EXIF 焦段；可继续编辑。")
        self.read_lens(source, identity, apply)

    def exif_lens_option(self, dialog, path=None):
        lens = QCheckBox("采用原照片 EXIF 中的等效焦段", dialog)
        worker = self.depth.command("BB_DEPTH_WORKER")
        available = self.can_read_lens(path)
        lens.setEnabled(available)
        lens.setChecked(available)
        if available:
            note = "使用等效焦段和照片比例匹配画幅中的实际取景，不改视角方向、缩放或照片。可单独撤回。"
            if not worker:
                note += "当前支持 JPEG / PNG；HEIC 焦段需要摄影伴侣。"
        else:
            note = "没有可用的 EXIF 读取工具；仍可正常导入照片。"
        lens.setToolTip(note)
        return lens

    def choose_dropped_photo(self, path):
        title = "替换背景图" if self.reference else "导入 2D 背景图"
        dialog = QMessageBox(QMessageBox.Question, title, path.name,
                             QMessageBox.Open | QMessageBox.Cancel, self.stage)
        dialog.setTextFormat(Qt.PlainText)
        if self.reference:
            dialog.setInformativeText("不会沿用旧深度或摄影参考。撤回可恢复当前背景。")
        dialog.setDefaultButton(QMessageBox.Open)
        lens = self.exif_lens_option(dialog, path)
        dialog.setCheckBox(lens)
        if dialog.exec() == QMessageBox.Open:
            self.import_photo_file(path, match_lens=lens.isChecked())

    def import_photo_file(self, path, *, relink=False, match_lens=False):
        path = path.absolute()
        # An explicitly chosen original supersedes an older scene import,
        # even while that import is still verifying its depth correction.
        self.import_context = object()
        self.cancel_decode()
        lens_before = lens_configuration(self.stage.camera)
        original = deepcopy(self.reference) if relink else None

        def loaded(photo, digest, error, *, wide_gamut=False):
            if error:
                hint = "。如需使用不同照片，请选「替换背景图」。" if relink else ""
                self.stage.report(f"背景未变更：{error}{hint}")
                return
            reference = {**(original or {}), "asset": str(path), "sourceSHA256": digest}
            if original and original.get("embeddedPhoto"):
                try:
                    raw = path.read_bytes()
                    if hashlib.sha256(raw).hexdigest() != digest:
                        raise ValueError("原图在读取期间变化。")
                except (OSError, ValueError) as error:
                    self.stage.report(f"背景未变更：{error}")
                    return
                reference["embeddedPhoto"] = base64.b64encode(raw).decode("ascii")

            def commit(mm=None):
                self.record("重联背景图" if relink else "导入背景图", reference, (photo, wide_gamut))
                # Background import and focal length are separate undo actions.
                # Do not override a manual focal edit made while import was running.
                if mm is not None and lens_configuration(self.stage.camera) == lens_before:
                    self.stage.framing.lens.change(mm, photo=(photo.width(), photo.height()))

            if match_lens:
                self.read_lens(path, digest, commit)
            else:
                commit()

        expected = original["sourceSHA256"] if original else None
        if heif_source(path):
            self.stage.report("正在读取原 HEIC 的 SDR 预览，当前场景继续可用。")
            self.decode_heif(path, expected, loaded)
            return
        try:
            photo, digest = open_picture(path, expected)
        except (OSError, ValueError) as error:
            loaded(None, None, str(error))
            return
        preview, wide_gamut = prepare_picture(photo)
        loaded(preview, digest, None, wide_gamut=wide_gamut)

    def read_lens(self, path, digest, complete):
        worker = self.depth.command("BB_DEPTH_WORKER")
        if not worker:
            try:
                mm = plain_equivalent_focal_length(path, digest)
            except (OSError, ValueError, SyntaxError, TypeError):
                mm = None  # Optional capture metadata never blocks importing the photo.
            complete(mm)
            return
        self.converter = process = QProcess(self)

        def finish(ok):
            if process is not self.converter:
                return
            self.converter = None
            mm = None
            if ok:
                try:
                    candidate = json.loads(bytes(process.readAllStandardOutput())).get("equivalentFocalLengthMM")
                    if type(candidate) in (int, float) and math.isfinite(candidate) and candidate > 0:
                        mm = float(candidate)
                except (AttributeError, ValueError, TypeError):
                    pass  # No readable focal metadata must not block the photo.
            process.deleteLater()
            complete(mm)

        process.finished.connect(lambda code, _: finish(code == 0))
        process.errorOccurred.connect(lambda error: finish(False) if error == QProcess.FailedToStart else None)
        process.start(worker, ["--photo-lens", str(path)])

    def decode_heif(self, path, expected, complete):
        self.cancel_decode()
        temporary = QTemporaryDir()
        if not temporary.isValid():
            complete(None, None, "无法准备原 HEIC 的临时预览。")
            return
        staged = Path(temporary.filePath("original.heic"))
        try:
            # Decode the same bytes whose identity is verified, not a mutable
            # external pathname that can temporarily name a different photo.
            copyfile(path, staged)
            digest = file_hash(staged)
        except OSError:
            complete(None, None, f"无法读取或准备 {path.name}")
            return
        if expected is not None and digest != expected:
            complete(None, None, "文件不是保存时的原背景图")
            return
        output = temporary.filePath("background.png")
        self.converter = process = QProcess(self)
        mode = "probe" if which("ffprobe") and which("ffmpeg") else "sdrraster"

        def finish(ok):
            if process is not self.converter:
                return
            self.converter = None
            image = QImage(output) if ok else QImage()
            temporary.remove()
            process.deleteLater()
            if image.isNull():
                message = ("无法将该 HEIC 的 PQ 高光映射到 SDR；需要启用 zscale 的 FFmpeg。"
                           if mode == "pq" else "无法生成 HEIC 的 SDR 预览；请检查 heif-convert。")
                complete(None, None, message)
                return
            try:
                matches = file_hash(path) == digest
            except OSError:
                matches = False
            if not matches:
                complete(None, None, "原背景在读取期间失链或已变化，请重联原照片。")
                return
            complete(srgb(image), digest, None)

        def start_preview(index=None):
            nonlocal mode
            if index is None:
                mode = "sdrraster"
                process.start("heif-convert", ["--quiet", "--codec-threads", "2", "--tile-threads", "2",
                                               str(staged), output])
                return
            mode = "pq"
            # Work at the stored dimensions but only in the display proxy.
            # Decode the main image, not its grayscale depth item. The source
            # and any future HDR exports stay outside this colour transform.
            transform = ("zscale=transfer=linear:npl=203,format=gbrpf32le,"
                         "zscale=primaries=bt709,tonemap=mobius:param=0.25:desat=2,"
                         "zscale=transfer=iec61966-2-1,format=rgb24")
            process.start("ffmpeg", ["-nostdin", "-v", "error", "-threads", "2", "-filter_threads", "2",
                                     "-i", str(staged), "-map", f"0:{index}", "-frames:v", "1", "-vf", transform,
                                     "-threads", "2", output])

        def process_finished(code, _):
            if process is not self.converter:
                return
            if mode != "probe":
                finish(code == 0)
                return
            try:
                streams = json.loads(bytes(process.readAllStandardOutput()))["streams"] if code == 0 else []
            except (ValueError, KeyError):
                streams = []
            # Prefer the explicitly marked primary item; with exactly one
            # image no item selection is needed. Never tone-map an auxiliary.
            videos = [entry for entry in streams if entry.get("codec_type") == "video"]
            primary = next((entry for entry in videos if entry.get("disposition", {}).get("default")), None)
            if primary is None and len(videos) == 1:
                primary = videos[0]
            index = primary["index"] if primary and primary.get("color_transfer") == "smpte2084" else None
            start_preview(index)

        def failed(error):
            if process is self.converter and error == QProcess.FailedToStart:
                if mode == "probe":
                    start_preview()
                else:
                    finish(False)

        process.finished.connect(process_finished)
        process.errorOccurred.connect(failed)
        if mode == "probe":
            process.start("ffprobe", ["-v", "error", "-show_entries",
                                      "stream=index,codec_type,color_transfer:stream_disposition=default",
                                      "-of", "json", str(staged)])
        else:
            start_preview()

    def cancel_decode(self):
        process, self.converter = self.converter, None
        if process:
            process.kill()
            process.deleteLater()

    def record(self, label, reference, prepared=None):
        if self.reference != reference:
            self.stage.history.push(BackgroundEdit(self, label, reference, prepared))
            self.stage.history_actions()
        elif prepared is not None:
            self.apply(reference, prepared)

    def restore(self, reference, prepared=None, *, verify_source=False):
        # Restore also installs a fresh editing context on a same-path reload.
        # Merely saving or renaming the active scene doesn't call restore.
        self.import_context = object()
        self.depth.discard_obsolete_validation()
        self.cancel_decode()
        same = same_background_source(self.reference, reference)
        if not same:
            self.depth.invalidate_editor_application()
        if same and prepared is None and self.image is not None:
            # A scene opened from disk can keep the same declared reference
            # while the linked file was moved or replaced. A genuine embedded
            # copy instead follows its own saved bytes, not the display path.
            embedded = reference.get("embeddedPhoto")
            unchanged = (not verify_source
                         or (self.depth.external_matches(reference) if embedded is None
                             else embedded == self.reference.get("embeddedPhoto")))
            if unchanged:
                self.reference = deepcopy(reference)
                return
        self.hdr.reset()
        self.reference, self.preview_cache = deepcopy(reference), None
        self.image, self.wide_gamut = prepared if prepared is not None else (None, False)
        self.problem = ""
        if reference and self.image is None:
            try:
                path = self.source_path(reference, verify_embedded=verify_source)
            except (OSError, ValueError) as error:
                self.problem = str(error)
                return
            if heif_source(path):
                self.problem = "正在载入原 HEIC 背景"

                def loaded(photo, _, error):
                    self.image, self.problem = photo, error or ""
                    self.picture_changed.emit()
                    self.hdr.load()
                    self.stage.layout_revision += 1
                    self.stage.refresh_background_warning()
                    self.stage.update_composition_monitor()
                    self.stage.render_soon()

                self.decode_heif(path, reference["sourceSHA256"], loaded)
                return
            try:
                source, _ = open_picture(path, reference["sourceSHA256"])
                self.image, self.wide_gamut = prepare_picture(source)
            except OSError:
                self.problem = f"背景图失链：找不到或无法读取 {path.name}"
            except ValueError as error:
                self.problem = f"背景图未载入：{path.name}（{error}）"

        else:
            self.hdr.load()

    def apply(self, reference, prepared=None):
        prior_image, prior_ref = self.image, self.reference
        self.restore(reference, prepared)
        if prior_image is not None and self.image is prior_image:
            if self.stage.refresh_background_warning() == "depth":
                self.stage.changed()
                return
            name = reference.get("depthEdit")
            previous_edit = (prior_ref or {}).get("depthEdit") or {}
            original_refs = reference.get("originalDepthRegistration")
            if not name and not previous_edit and original_refs != (prior_ref or {}).get("originalDepthRegistration"):
                self.stage.report("原照片深度的近远参考已保留。" if original_refs else "原照片深度的近远参考已清除。")
            elif name and previous_edit.get("sourceSHA256") == name.get("sourceSHA256") and previous_edit.get("asset") == name["asset"]:
                self.stage.report("摄影近远参考已保留。" if name.get("registration") else "摄影近远参考已清除。")
            else:
                self.stage.report(f"已关联深度修正：{Path(name['asset']).name}；原背景不变。" if name else
                                  "已改用原照片深度；修正文件未删除，可撤回。")
            self.stage.changed()
            return
        self.picture_changed.emit()
        self.stage.layout_revision += 1
        self.stage.refresh_background_warning()
        if not self.problem and not self.depth.missing_record():
            if reference and prior_ref and (reference["sourceSHA256"] != prior_ref["sourceSHA256"]
                                            or (prior_ref.get("depthEdit") and not reference.get("depthEdit"))):
                self.stage.report(f"已替换背景图：{Path(reference['asset']).name}。未沿用旧深度或摄影参考。")
            else:
                self.stage.report(f"背景图：{Path(reference['asset']).name}" if reference else "未使用背景图")
        self.stage.changed()
        self.stage.render_soon()

    def close(self):
        self.cancel_decode()
        self.hdr.reset()
        self.depth.close()
        if self.embedded_dir is not None:
            self.embedded_dir.remove()

    def compose_preview(self, layer, aspect, previous=None, dirty=None):
        position = crop_position(self.reference)
        key = layer.width(), layer.height(), *aspect, position
        if self.preview_cache is None or self.preview_cache[0] != key:
            self.preview_cache = (key, cover(self.hdr.image(), layer.width(), layer.height(), aspect,
                                             position=position))
            previous = None
        plate = self.preview_cache[1]
        if dirty is None or previous is None or previous.size() != plate.size():
            return over(plate, layer)
        if dirty:
            painter = QPainter(previous)
            for rect in dirty:
                box = QRect(*rect)
                painter.setCompositionMode(QPainter.CompositionMode_Source)
                painter.drawImage(box, plate, box)
                painter.setCompositionMode(QPainter.CompositionMode_SourceOver)
                painter.drawImage(box, layer, box)
            painter.end()
        return previous
