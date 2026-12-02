"""Link saved depth edits to the current source without writing that photo."""
from base64 import b64decode, b64encode
from copy import deepcopy
import hashlib
import json
import os
from pathlib import Path
from shutil import which

from PyQt5.QtCore import QFileSystemWatcher, QIODevice, QObject, QProcess, QProcessEnvironment, QSaveFile, QTemporaryDir, QTimer
from PyQt5.QtWidgets import QFileDialog
from stage_depth_export import DepthHEICExport, DepthPNGExport


DEPTH_EDIT_SUFFIX = ".depth-edit.json"


def file_hash(path):
    with Path(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def heif_source(path):
    return Path(path).suffix.lower() in (".heic", ".heif")


def transfer_photo_references(photo, prior, new_identity, grid):
    """Carry only measured points still backed by this exact photo and raster."""
    previous = prior.get("registration") if prior else photo.get("originalDepthRegistration")
    if not previous:
        return None, ""
    if ((previous.get("photoSHA256"), previous.get("depthRecordSHA256"), previous.get("orientation"))
            != (photo["sourceSHA256"], prior.get("sourceSHA256"), grid.get("orientation"))):
        return None, "此版本的来源或取向与旧参考不同，请重新登记。"

    updated = {"photoSHA256": photo["sourceSHA256"], "orientation": grid["orientation"]}
    if new_identity is not None:
        updated["depthRecordSHA256"] = new_identity
    try:
        width, height = grid["width"], grid["height"]
        disparity = b64decode(grid["after"], validate=True)
        if len(disparity) != width * height:
            raise ValueError("wrong grid size")
    except (KeyError, TypeError, ValueError):
        return None, "未读到可核对的照片视差，请重新登记。"

    needs_review = []
    for key, title in (("near", "近端"), ("far", "远端")):
        sample = previous.get(key)
        if sample is None:
            continue
        x, y = sample.get("x"), sample.get("y")
        if (x is not None and y is not None and 0 <= x < width and 0 <= y < height
                and disparity[y * width + x] == sample["code"]):
            updated[key] = sample
        else:
            needs_review.append(title)

    # A repaired disparity does not move the saved virtual camera. Incomplete
    # reference pairs may guide re-picking, but must never enable export.
    if previous.get("calibration"):
        updated["calibration"] = previous["calibration"]
    if not any(field in updated for field in ("near", "far", "calibration")):
        updated = None
    if needs_review:
        return updated, f"请重新点取{'和'.join(needs_review)}参考，其他可核实参考保留。"
    if updated is not None:
        return updated, "已保留可核实的摄影参考。"
    return None, ""


class DepthLink(QObject):
    def __init__(self, background):
        super().__init__(background)
        self.background = background
        self.stage = background.stage
        self.validator = None
        self.apply_watch = self.apply_dir = None
        self.editor_apply = None
        self.deciding_scene_exit = False
        self.record_versions, self.record_dir = {}, None
        self.hdr = DepthPNGExport(self)
        self.heic = DepthHEICExport(self)

    def command(self, setting):
        value = os.environ.get(setting)
        return which(value) if value else None

    def configured_tool(self, setting):
        value = os.environ.get(setting)
        script = Path(value).expanduser() if value else None
        if script and script.suffix == ".sh" and script.is_file():
            return which("bash"), [str(script.resolve())]
        return self.command(setting), []

    def external_matches(self, linked):
        try:
            return file_hash(linked["asset"]) == linked["sourceSHA256"]
        except OSError:
            return False

    def using_held_record(self, linked):
        return (linked["sourceSHA256"] in self.record_versions or linked.get("retainedRecord")) and not self.external_matches(linked)

    def keep_record(self, identity, data):
        if self.record_dir is None:
            self.record_dir = QTemporaryDir()
        if not self.record_dir.isValid():
            raise OSError("无法保留此次拍摄或场景撤回所需的深度记录。")
        saved = Path(self.record_dir.filePath(identity + DEPTH_EDIT_SUFFIX))
        saved.write_bytes(data)
        self.record_versions[identity] = saved
        return saved

    def retained_path(self, linked):
        identity = linked["sourceSHA256"]
        if version := self.record_versions.get(identity):
            return version
        if encoded := linked.get("retainedRecord"):
            try:
                data = b64decode(encoded, validate=True)
            except (ValueError, TypeError):
                pass
            else:
                if hashlib.sha256(data).hexdigest() == identity:
                    return self.keep_record(identity, data)
        return None

    def record_path(self, linked, *, pin=False):
        if version := self.retained_path(linked):
            return version
        path = Path(linked["asset"])
        identity = linked["sourceSHA256"]
        if pin:
            data = path.read_bytes()
            if hashlib.sha256(data).hexdigest() == identity:
                return self.keep_record(identity, data)
        elif self.external_matches(linked):
            return path
        raise ValueError("深度记录在外部改变了；重新导入后才使用。")

    def verified_paths(self, item, *, pin=False):
        photo = self.background.source_path(item)
        if file_hash(photo) != item["sourceSHA256"]:
            raise ValueError("背景原文件已变化，请重联原背景。")
        record = item.get("depthEdit")
        return photo, self.record_path(record, pin=pin) if record else None

    def verify_capture_inputs(self, item, photo, record):
        # Verify the bytes this particular job used, not the current linked path.
        if file_hash(photo) != item["sourceSHA256"]:
            raise ValueError("背景原文件已变化。")
        if record is not None and file_hash(record) != item["depthEdit"]["sourceSHA256"]:
            raise ValueError("本次拍摄保留的深度记录已变化。")

    def serializable(self, item, *, carry_record=False):
        linked = item.get("depthEdit") if item else None
        if not linked or linked.get("retainedRecord"):
            return item
        identity = linked["sourceSHA256"]
        held = self.record_versions.get(identity)
        if not carry_record and not (held and not self.external_matches(linked)):
            return item
        # A scene save owns the exact sparse correction that determines its
        # occlusion, regardless of whether it embeds the photograph itself.
        # Reading it into the project does not need a second temporary file.
        for path in (held, Path(linked["asset"])):
            if path is None:
                continue
            try:
                data = path.read_bytes()
            except OSError:
                continue
            if hashlib.sha256(data).hexdigest() == identity:
                blob = b64encode(data).decode("ascii")
                return {**item, "depthEdit": {**linked, "retainedRecord": blob}}
        return item  # A missing or changed correction must not stop saving the scene.

    def current(self):
        item = self.background.reference
        return item if item and self.background.image is not None and heif_source(item["asset"]) else None

    def missing_record(self):
        item = self.current()
        linked = item.get("depthEdit") if item else None
        if not linked:
            return False
        try:
            self.record_path(linked)
        except (OSError, ValueError):
            return True
        return False

    def add_menu(self, menu):
        menu.addSeparator()
        self.summary = menu.addAction("")
        self.summary.setEnabled(False)
        self.open_action = menu.addAction("在独立窗编辑原照片深度…", self.open_editor)
        self.open_original_action = menu.addAction("从原照片深度新开编辑…", lambda: self.open_editor(original=True))
        self.open_original_action.setToolTip("不带入现有修正；只有在深度窗选择「保存并应用」才会替换场景当前关联。")
        self.open_original_action.setVisible(False)
        self.import_action = menu.addAction("导入同源深度修正…", self.choose_record)
        self.relink_action = menu.addAction("重联原深度修正…", lambda: self.choose_record(relink=True))
        self.save_retained_action = menu.addAction("另存保留的深度修正原文件…", self.save_retained_record)
        self.save_retained_action.setToolTip("原样取回记录，不包含照片，不修改或自动重联场景。")
        self.unlink_action = menu.addAction("改用原照片深度（取消关联修正）", self.unlink)
        self.hdr.add_menu(menu)
        self.heic.add_menu(menu)
        self.stage.photo_capture.add_menu(menu)
        menu.aboutToShow.connect(self.describe)

    def describe(self):
        item = self.current()
        linked = item.get("depthEdit") if item else None
        stored = (self.background.reference or {}).get("depthEdit")
        can_save = stored and (stored.get("retainedRecord") or stored["sourceSHA256"] in self.record_versions)
        missing = self.missing_record()
        name = f"深度修正：{Path(stored['asset']).name}" if stored else "深度：使用原照片"
        held = linked and not missing and self.using_held_record(linked)
        status = (" · 已失链" if missing else " · 保留的旧版本" if held else
                  " · 照片暂不可用" if stored and item is None else "")
        self.summary.setText(name + status)
        self.open_action.setEnabled(item is not None and not missing)
        self.open_original_action.setVisible(bool(stored))
        self.open_original_action.setEnabled(item is not None and bool(linked))
        self.import_action.setEnabled(item is not None and self.validator is None)
        self.relink_action.setEnabled(bool(linked) and self.validator is None)
        self.save_retained_action.setEnabled(bool(can_save))
        self.unlink_action.setEnabled(bool(linked) and self.validator is None)
        self.hdr.describe(None if missing else item)
        self.heic.describe(None if missing else item)

    def save_retained_record(self):
        linked = (self.background.reference or {}).get("depthEdit")
        if not linked:
            return
        try:
            path = self.retained_path(linked)
            if path is None:
                raise ValueError("未找到已保留且匹配原指纹的修正版本。")
            content = path.read_bytes()
            if hashlib.sha256(content).hexdigest() != linked["sourceSHA256"]:
                raise ValueError("已保留的修正无法按原指纹读取。")
        except (OSError, ValueError) as error:
            self.stage.report(f"未另存深度修正：{error}")
            return
        name = Path(linked["asset"]).name
        suggested = name.removesuffix(DEPTH_EDIT_SUFFIX) + "-恢复" + DEPTH_EDIT_SUFFIX
        directory = self.stage.path.parent if self.stage.path else Path(linked["asset"]).parent
        dialog = QFileDialog(self.stage, "另存保留的深度修正原文件", str(directory / suggested),
                             "深度编辑记录 (*.depth-edit.json)")
        dialog.setOption(QFileDialog.DontUseNativeDialog)
        dialog.setOption(QFileDialog.DontConfirmOverwrite)
        dialog.setAcceptMode(QFileDialog.AcceptSave)
        dialog.setDefaultSuffix(DEPTH_EDIT_SUFFIX.lstrip("."))
        if not dialog.exec():
            return
        target = Path(dialog.selectedFiles()[0])
        if not target.name.endswith(DEPTH_EDIT_SUFFIX):
            self.stage.report("请保留 .depth-edit.json 扩展名。")
            return
        created = False
        try:
            with target.open("xb") as stream:
                created = True
                stream.write(content)
        except FileExistsError:
            self.stage.report("已存在同名文件；没有覆盖。请另选文件名。")
            return
        except OSError as error:
            if created:
                try:
                    target.unlink()
                except OSError:
                    pass
            self.stage.report(f"未另存深度修正：{error}")
            return
        self.stage.report(f"已另存原深度修正：{target.name}；当前场景未修改。")

    def open_editor(self, *, original=False):
        item = self.current()
        if not item:
            return
        launcher, arguments = self.configured_tool("BB_DEPTH_EDITOR")
        if not launcher:
            self.stage.report("请设置独立深度窗的 BB_DEPTH_EDITOR；原背景不变。")
            return
        try:
            # Start an independent edit of this same source without removing
            # or changing the stage's current correction.
            source = {**item, "depthEdit": None} if original else item
            photo, record = self.verified_paths(source, pin=True)
        except (OSError, ValueError) as error:
            self.stage.report(f"未打开深度窗：{error} 原背景不变。")
            return
        arguments.append(str(photo))
        if worker := self.command("BB_DEPTH_WORKER"):
            arguments.extend(["--worker", worker])
        if record:
            arguments.extend(["--record", str(record)])
        # Keep the editor independent so it can still save when this scene closes.
        # The trusted launcher comes only from the existing environment setting.
        folder = QTemporaryDir()
        watcher = QFileSystemWatcher([folder.path()], self) if folder.isValid() else None
        bridged = bool(watcher and watcher.directories())
        process = QProcess()
        process.setProgram(launcher)
        process.setArguments(arguments)
        environment = QProcessEnvironment.systemEnvironment()
        environment.remove("BB_STAGE_DEPTH_APPLY")
        if bridged:
            environment.insert("BB_STAGE_DEPTH_APPLY", folder.path())
        process.setProcessEnvironment(environment)
        started, _ = process.startDetached()
        if started:
            self.invalidate_editor_application()
        if started and bridged:
            self.apply_dir, self.apply_watch = folder, watcher
            watcher.directoryChanged.connect(lambda _: self.receive_editor(folder))
            self.receive_editor(folder)
        elif watcher:
            watcher.deleteLater()
        if not started:
            self.stage.report("未能启动独立深度窗，当前背景不变。")
            return
        state = ("已从原深度打开独立深度窗；场景目前的修正仍保留。"
                 if original else "已打开独立深度窗。")
        self.stage.report(state + ("支持时可选择「保存并应用到当前场景」。普通保存不会应用。"
                                  if bridged else "可保存后回场景导入。"))

    def receive_editor(self, folder):
        if folder is not self.apply_dir:
            return
        request = Path(folder.filePath("request.json"))
        if not request.is_file():
            return

        def reply(message):
            if folder is self.apply_dir:
                target = QSaveFile(folder.filePath("response.json"))
                data = (json.dumps({"message": message}, ensure_ascii=False) + "\n").encode()
                if target.open(QIODevice.WriteOnly) and target.write(data) == len(data):
                    target.commit()

        try:
            request_data = request.read_text()
            request.unlink()
            path = Path(json.loads(request_data)["record"])
        except (OSError, KeyError, TypeError, ValueError):
            reply("记录已保存；未收到可应用的深度记录位置。")
            return
        self.import_record(path, editor_context=folder, reply=reply)

    def confirm_scene_exit(self, decide):
        # Qt's modal prompt still dispatches a finished validation signal.
        # Keep that editor application out of the scene until the decision.
        if self.deciding_scene_exit:
            return False
        self.deciding_scene_exit = True
        leaving = False
        try:
            leaving = decide()
            return leaving
        finally:
            self.deciding_scene_exit = False
            if pending := self.editor_apply:
                if leaving:
                    self.editor_apply = None
                    pending["reject"]("原场景已确认关闭或替换；未应用深度修正，可手动导入。")
                elif pending["ready"] is not None:
                    QTimer.singleShot(0, pending["ready"])

    def discard_obsolete_validation(self):
        # A new background history state supersedes this read, even when the
        # HEIC path is unchanged. Do not occupy the next state's import slot.
        process, self.validator = self.validator, None
        pending, self.editor_apply = self.editor_apply, None
        if pending is not None:
            pending["reject"]("原场景的照片或深度已切换；未应用深度修正，可手动导入。",
                              stage_notice=False)
        if process is not None:
            if process.state() == QProcess.NotRunning:
                process.deleteLater()
            else:
                process.finished.connect(process.deleteLater)
                process.kill()

    def invalidate_editor_application(self):
        pending, self.editor_apply = self.editor_apply, None
        if pending is not None and self.validator is pending.get("process"):
            self.discard_obsolete_validation()
        folder, self.apply_dir = self.apply_dir, None
        watcher, self.apply_watch = self.apply_watch, None
        if watcher:
            watcher.deleteLater()
        if folder:
            folder.remove()

    def record_context(self):
        if self.validator is not None:
            self.stage.report("正在验证上一份深度修正，当前背景不变。")
            return
        if not (item := self.current()):
            self.stage.report("请先打开这份修正所对应的原 HEIC 背景。")
            return
        if not (worker := self.command("BB_DEPTH_WORKER")):
            self.stage.report("请设置照片深度工具的 BB_DEPTH_WORKER，才能验证原件和修正。")
            return
        return item, item.get("depthEdit") or {}, worker

    def choose_record(self, *, relink=False):
        context = self.record_context()
        if context is None:
            return
        item, linked, _ = context
        if relink and not linked:
            return
        if relink:
            label = "重联保存时的原深度修正"
            directory = self.background.relink_directory(linked["asset"])
        else:
            label = "为原背景导入深度修正"
            directory = str(self.background.photo_destination(item, "").parent)
        path, _ = QFileDialog.getOpenFileName(self.stage, label, directory,
                                              "深度编辑记录 (*.depth-edit.json)")
        if path:
            self.import_record(Path(path), relink=relink)

    def read_grid(self, worker, arguments, receive):
        self.validator = process = QProcess(self)

        def finish(exit_code):
            if self.validator is not process:
                return
            self.validator = None
            data = bytes(process.readAllStandardOutput())
            process.deleteLater()
            try:
                report = json.loads(data) if data else {}
                if exit_code or report.get("op") != "open":
                    raise ValueError(report.get("error", "独立深度工具无法读取所选视差。"))
            except (ValueError, AttributeError) as error:
                receive(None, error)
            else:
                receive(report, None)

        process.started.connect(process.closeWriteChannel)
        process.finished.connect(lambda code, _: finish(code))
        process.errorOccurred.connect(lambda error: finish(1) if error == QProcess.FailedToStart else None)
        process.start(worker, arguments)

    def import_record(self, path, *, relink=False, editor_context=None, reply=None):
        def rejected(message, *, stage_notice=True):
            if stage_notice:
                self.stage.report(message)
            if reply:
                reply("记录已保存；" + message)

        if editor_context is not None and self.stage.close_after_preview:
            rejected("原场景即将关闭；未应用深度修正，可手动导入。")
            return
        context = self.record_context()
        if context is None:
            if reply:
                reply("记录已保存；当前场景未应用。可回场景手动导入。")
            return
        item, linked, worker = context
        if relink and not linked:
            return
        path = path.absolute()
        try:
            photo = self.background.source_path(item)
            if file_hash(photo) != item["sourceSHA256"]:
                raise ValueError("原背景已被替换，请重联原文件。")
            record = {"asset": str(path), "sourceSHA256": file_hash(path)}
        except (OSError, ValueError) as error:
            rejected(f"未导入深度修正：{error}")
            return
        if relink and linked["sourceSHA256"] != record["sourceSHA256"]:
            self.stage.report("选择的不是保存时的原深度修正，近远参考未动。"
                              "要使用新版，选择「导入同源深度修正」。")
            return
        if linked.get("sourceSHA256") == record["sourceSHA256"]:
            if linked.get("asset") == record["asset"]:
                self.stage.report("当前已关联此深度修正。")
                if reply:
                    reply("记录已保存；当前场景已关联这份修正。")
                return
            if linked.get("registration"):
                record["registration"] = linked["registration"]
        expected_photo, scene = deepcopy(item), self.stage.path
        editor_apply = None
        if editor_context is not None:
            editor_apply = self.editor_apply = {"reject": rejected, "ready": None}

        def finish(report, error):
            if editor_apply is not None:
                if self.editor_apply is not editor_apply:
                    return
                if self.deciding_scene_exit:
                    editor_apply["ready"] = lambda: finish(report, error)
                    return
                self.editor_apply = None
            try:
                if error is not None:
                    raise error
                if (self.current() != expected_photo or self.stage.path != scene
                        or (editor_context is not None and editor_context is not self.apply_dir)):
                    raise ValueError("验证期间场景或原背景已切换。")
                data = path.read_bytes()
                identity = record["sourceSHA256"]
                if (hashlib.sha256(data).hexdigest() != identity
                        or file_hash(photo) != item["sourceSHA256"]):
                    raise ValueError("验证期间原背景或记录改变了。")
                # Once applied, this sparse version is a real undo target,
                # even if no capture has opened to hold its bytes yet.
                if identity not in self.record_versions:
                    self.keep_record(identity, data)
            except (OSError, ValueError, AttributeError) as error:
                rejected(f"未导入深度修正：{error} 原背景不变。")
                return
            reference_note = ""
            if record["sourceSHA256"] != linked.get("sourceSHA256"):
                preserved, reference_note = transfer_photo_references(
                    expected_photo, linked, record["sourceSHA256"], report)
                if preserved is not None:
                    record["registration"] = preserved
            self.background.record("重联原深度修正" if relink else "导入深度修正",
                                   {**expected_photo, "depthEdit": record})
            if reference_note:
                self.stage.report(f"已应用深度修正。{reference_note}")
            if reply:
                reply("已保存并应用到当前场景。可在场景中撤回；原照片不变。" + reference_note)

        self.read_grid(worker, [str(photo), "1", str(path)], finish)
        if editor_apply is not None:
            editor_apply["process"] = self.validator
        self.stage.report("正在用原 HEIC 验证修正；现在仍显示原背景。")

    def unlink(self):
        item = self.current()
        if self.validator is not None or not item or not (linked := item.get("depthEdit")):
            return
        original = {key: value for key, value in item.items() if key != "depthEdit"}

        def apply(note=""):
            self.background.record("改用原照片深度", original)
            if note:
                self.stage.report(f"已改用原照片深度。{note}")

        if original.get("originalDepthRegistration") or not linked.get("registration"):
            apply()
            return
        fallback = "无法核对原深度上的摄影参考；请重新登记。"
        if not (worker := self.command("BB_DEPTH_WORKER")):
            apply(fallback)
            return
        try:
            photo = self.background.source_path(item)
            if file_hash(photo) != item["sourceSHA256"]:
                raise ValueError("原照片已变化")
        except (OSError, ValueError):
            apply(fallback)
            return
        expected, scene = deepcopy(item), self.stage.path

        def finish(grid, error):
            if self.current() != expected or self.stage.path != scene:
                return  # Another scene or photo took over during the read.
            try:
                valid = error is None and file_hash(photo) == expected["sourceSHA256"]
            except OSError:
                valid = False
            if not valid:
                apply(fallback)
                return
            registration, note = transfer_photo_references(expected, linked, None, grid)
            if registration is not None:
                original["originalDepthRegistration"] = registration
            apply(note)

        # Original photo capture works in orientation 1. An edited record
        # in another orientation cannot supply anchor pixels for that frame.
        self.read_grid(worker, [str(photo), "1"], finish)
        self.stage.report("正在核对原照片上的摄影参考；暂时仍用当前修正。")

    def close(self):
        self.invalidate_editor_application()
        self.hdr.close()
        self.heic.close()
        if self.record_dir is not None:
            self.record_dir.remove()
        process, self.validator = self.validator, None
        if process:
            process.kill()
            process.waitForFinished()
            process.deleteLater()
