"""Inspect real motion through time and keep one displayed pose for a still image."""
import base64
from copy import deepcopy
from dataclasses import dataclass
from hashlib import sha256
import json
from pathlib import Path
import struct

from PyQt5.QtCore import QElapsedTimer, QProcess, QSignalBlocker, Qt, QTimer
from PyQt5.QtGui import QImage, QPixmap
from PyQt5.QtWidgets import (
    QComboBox, QDialog, QDialogButtonBox, QDoubleSpinBox, QFileDialog, QFormLayout, QHBoxLayout, QInputDialog, QLabel, QPushButton, QSlider,
)

from stage_background import cover, crop_position, front_layer, over
from stage_vrm_motion import apply_motion_fields, motion_fields, motion_frames, read_motion
from stage_vrm_pose_authoring import record_actor_pose
from stage_vrm_pose_transfer import Rig
from stage_vrm_pose_ui import choose_actor, pose_tool_available
from stage_worker import start_stage_renderer, stop_stage_worker


def actor_label(stage, actor):
    ordinal = stage.objects.index(actor) + 1
    return f"{ordinal} · {actor.get('displayName') or Path(actor['asset']).stem}"


def motion_pose(actor, identity, rotations, expressions, hips):
    return {"version": 2 if expressions else 1, "modelSHA256": identity,
            "requestedInstance": actor["id"], "jointLocalRotation": rotations,
            **({"hipsTranslationM": hips} if hips is not None else {}),
            **({"meshExpressions": expressions} if expressions else {})}


class MotionFrameDialog(QDialog):
    def __init__(self, stage, actor, identity, rig, clips, previous=None, *, can_relink_only=False):
        super().__init__(stage)
        self.relink_only = False
        self.stage, self.actor, self.identity, self.rig = stage, actor, identity, rig
        self.process = None
        self.renderer_ready = self.preview_closed = False
        self.buffer = b""
        self.rendering = self.requested = self.displayed = None
        self.rendering_pose = self.displayed_pose = None
        self.clock = QElapsedTimer()
        self.play_timer = QTimer(self, interval=33)
        self.play_timer.timeout.connect(self.advance)
        prior = actor.get("portablePose")
        self.initial = (prior or {}).get("jointLocalRotation", {})
        self.hips = (prior or {}).get("hipsTranslationM")
        self.expressions = ((prior.get("meshExpressions") if prior else actor.get("expressionWeights")) or {})
        self.view = deepcopy(stage.view_request(preview_lights=False))
        background = stage.background.hdr.image() if self.view["transparentPreview"] else None
        aspect = self.view["aspect"]
        scale = min(540/aspect[0], 325/aspect[1])
        self.size = [max(1, round(value*scale)) for value in aspect]
        self.backdrop = (cover(background, *self.size, aspect, position=crop_position(stage.background.reference))
                         if background is not None else None)
        self.view.update(view=self.size, selection=None, section=None, previewMeshes={}, previewMeshActors=None,
                         objects=[stage.with_source_identity(item) for item in self.view["objects"]])
        self.setWindowTitle(f"动作定格 · {actor_label(stage, actor)}")
        form = QFormLayout(self)
        self.intro = note = QLabel("可定格本演员的骨骼与动作骨盆位移，或只定格动作实际带的预设网格表情。"
                      "拖动时间条或播放可查看实时完成的实际取样；不会把整段动作写入场景。"
                      "其他已设姿势、表情、位置和锚点不改。")
        note.setWordWrap(True)
        form.addRow(note)
        self.clip, self.effect, self.time = QComboBox(), QComboBox(), QDoubleSpinBox(decimals=4, suffix=" s")
        self.time.setKeyboardTracking(False)
        self.time.setSingleStep(1/30)
        for clip in clips:
            self.clip.addItem(clip.name, clip)
        self.clip.currentIndexChanged.connect(self.update_clip)
        self.update_clip()
        if previous is not None:
            index = next((i for i, clip in enumerate(clips) if clip.source_index == previous["clipIndex"]), -1)
            if index < 0:
                raise ValueError("原片段不再可用；已定格姿势保持原样。")
            self.clip.setCurrentIndex(index)
            mode = self.effect.findData(previous["effect"])
            if mode < 0:
                raise ValueError("原片段的定格范围不再可用；已定格姿势保持原样。")
            self.effect.setCurrentIndex(mode)
            self.time.setValue(previous["timeS"])
        form.addRow("动作", self.clip)
        form.addRow("定格范围", self.effect)
        form.addRow("时刻", self.time)
        self.timeline = QSlider(Qt.Horizontal)
        self.timeline.setAccessibleName("VRM 动作时间条")
        self.timeline.setRange(0, 10000)
        self.timeline.valueChanged.connect(self.seek_slider)
        self.time.valueChanged.connect(self.seek_time)
        self.clip.currentIndexChanged.connect(self.reset_preview_context)
        self.effect.currentIndexChanged.connect(self.reset_preview_context)
        form.addRow("时间条", self.timeline)
        self.play = QPushButton("播放预览", checkable=True)
        self.play.toggled.connect(self.toggle_playback)
        self.speed = QComboBox()
        self.speed.setAccessibleName("动作预览速度")
        for label, rate in (("1×", 1.), ("½×", .5), ("¼×", .25)):
            self.speed.addItem(label, rate)
        self.preview = QPushButton("预览这一刻")
        self.preview.clicked.connect(self.request_preview)
        controls = QHBoxLayout()
        for widget in (self.play, self.speed, self.preview):
            controls.addWidget(widget)
        form.addRow(controls)
        self.sync_timeline()
        self.caption = QLabel("尚未预览。预览与取消均不改变原场景。")
        self.caption.setWordWrap(True)
        form.addRow(self.caption)
        self.picture = QLabel()
        self.picture.setAccessibleName("动作时刻的真实场景预览")
        self.picture.setAlignment(Qt.AlignCenter)
        self.picture.setFixedSize(*self.size)
        form.addRow(self.picture)
        buttons = QDialogButtonBox(QDialogButtonBox.Apply | QDialogButtonBox.Cancel)
        self.freeze = buttons.button(QDialogButtonBox.Apply)
        self.freeze.setText("固定成摄影姿势")
        self.freeze.clicked.connect(self.freeze_current)
        if can_relink_only:
            self.keep_pose = buttons.addButton("只重联，保留当前姿势", QDialogButtonBox.ActionRole)
            self.keep_pose.clicked.connect(self.keep_current_pose)
        buttons.rejected.connect(self.reject)
        form.addRow(buttons)
        self.finished.connect(self.detach_preview)

    def keep_current_pose(self):
        self.relink_only = True
        self.accept()

    def update_clip(self):
        current = self.clip.currentData()
        former = self.effect.currentData()
        with QSignalBlocker(self.effect), QSignalBlocker(self.time):
            self.effect.clear()
            if current.rotations or current.hip:
                self.effect.addItem("骨骼（含原动作骨盆位移）" if current.hip else "只骨骼", "bones")
            if current.expressions:
                self.effect.addItem("只表情", "face")
            if (choice := self.effect.findData(former)) >= 0:
                self.effect.setCurrentIndex(choice)
            self.time.setRange(current.start, current.end)
            self.time.setValue(current.start)

    def sample_at(self, current, effect, seconds):
        t = min(max(seconds, current.start), current.end)
        if effect == "face":
            return self.initial, {**self.expressions, **current.faces(t)}, self.hips
        hips = current.hip.translation(t) if current.hip is not None else self.hips
        return {**self.initial, **current.joints(self.rig, t)}, self.expressions, hips

    def sample(self):
        self.time.interpretText()
        return self.sample_at(*self.preview_key())

    def preview_key(self):
        return self.clip.currentData(), self.effect.currentData(), self.time.value()

    def sync_timeline(self):
        lo, hi = self.time.minimum(), self.time.maximum()
        self.timeline.setEnabled(hi > lo)
        self.play.setEnabled(hi > lo)
        with QSignalBlocker(self.timeline):
            self.timeline.setValue(round((self.time.value() - lo) / (hi - lo) * self.timeline.maximum()) if hi > lo else 0)

    def set_time(self, seconds):
        with QSignalBlocker(self.time):
            self.time.setValue(seconds)
        self.sync_timeline()

    def seek_slider(self, value):
        self.pause()
        lo, hi = self.time.minimum(), self.time.maximum()
        self.set_time(lo + (hi - lo) * value / self.timeline.maximum())
        self.request_preview()

    def seek_time(self):
        self.pause()
        self.sync_timeline()
        self.request_preview()

    def reset_preview_context(self):
        self.pause()
        self.sync_timeline()
        self.displayed = self.displayed_pose = None
        self.picture.clear()
        self.caption.setText("选择时间预览新片段或定格范围。")

    def toggle_playback(self, playing):
        if not playing:
            self.pause(use_displayed=True)
            return
        self.play.setText("暂停预览")
        self.speed.setEnabled(False)
        if self.time.value() >= self.time.maximum():
            self.set_time(self.time.minimum())
        self.play_start = self.time.value()
        self.clock.invalidate()
        if self.displayed == self.preview_key():
            self.clock.start()
            self.play_timer.start()
        else:
            self.request_preview()

    def pause(self, *, use_displayed=False):
        self.play_timer.stop()
        self.clock.invalidate()
        self.requested = None
        with QSignalBlocker(self.play):
            self.play.setChecked(False)
        self.play.setText("播放预览")
        self.speed.setEnabled(True)
        if use_displayed and self.displayed is not None and self.displayed[:2] == self.preview_key()[:2]:
            self.set_time(self.displayed[2])

    def advance(self):
        seconds = min(self.play_start + self.clock.elapsed() / 1000 * self.speed.currentData(), self.time.maximum())
        self.set_time(seconds)
        self.request_preview()
        if self.time.value() == self.time.maximum():
            self.play_timer.stop()  # Finish the actual last sample before stopping.

    def freeze_current(self):
        if self.play.isChecked():
            self.pause(use_displayed=True)  # Keep the picture the user actually sees, not a queued pose.
        self.accept()

    def request_preview(self):
        if self.preview_closed:
            return
        key = self.preview_key()
        if self.rendering == key:
            self.requested = None  # The hand moved back to the frame already being rendered.
            return
        if self.rendering is None and self.displayed == key:
            return
        self.requested = key
        if self.process is None:
            self.open_renderer()
        if self.displayed is None:
            self.caption.setText("正在渲染实际动作取样…")
        self.send_preview()

    def open_renderer(self):
        self.renderer_ready = False
        self.buffer = b""
        process = self.process = QProcess(self.stage)
        process.readyReadStandardOutput.connect(lambda: self.renderer_output(process))

        def stopped(code, status=None):
            if self.process is process:
                self.process = self.rendering = self.requested = None
                self.pause()
                self.caption.setText("预览渲染器没有完成，可再次预览。")
            process.deleteLater()

        process.finished.connect(stopped)
        process.errorOccurred.connect(lambda error: stopped(1) if error == QProcess.FailedToStart else None)
        start_stage_renderer(process, self.stage.render_python)

    def preview_poses(self, key):
        edits, expressions, hips = self.sample_at(*key)
        return {self.actor["id"]: motion_pose(self.actor, self.identity, edits, expressions, hips)}

    def send_preview(self):
        if not self.renderer_ready or self.rendering is not None or self.requested is None:
            return
        key, self.requested = self.requested, None
        if key == self.displayed:
            return
        try:
            poses = self.preview_poses(key)
        except (TypeError, ValueError) as error:
            self.pause()
            self.caption.setText(f"未预览：{error}")
            return
        if poses == self.displayed_pose:
            # Authored tracks may hold an exact pose across different times.
            # Do not recapture if every affected actor is visually unchanged.
            self.show_timestamp(key)
            return
        command = {**self.view, "motionPreview": True, "objects": [
            {**object, "portablePose": poses[object["id"]]} if object["id"] in poses else object
            for object in self.view["objects"]
        ]}
        self.rendering, self.rendering_pose = key, poses
        self.process.write((json.dumps(command) + "\n").encode())

    def renderer_output(self, process):
        if self.process is not process:
            return
        chunks = (self.buffer + bytes(process.readAllStandardOutput())).split(b"\n")
        self.buffer = chunks.pop()
        for line in chunks:
            try:
                result = json.loads(line)
                if result.get("ready"):
                    self.renderer_ready = True
                else:
                    self.present_preview(result)
            except (KeyError, ValueError) as error:
                self.rendering = None
                self.pause()
                self.caption.setText(f"未预览：{error}")
            self.send_preview()

    def present_preview(self, result):
        key, self.rendering = self.rendering, None
        pose, self.rendering_pose = self.rendering_pose, None
        active = self.preview_key()
        if key is None or key[:2] != active[:2]:
            return
        if key != active and (not self.play.isChecked() or not self.clock.isValid()):
            return  # Seeking and starting/pausing never revive an older selection.
        rows = result.get("rows", {})
        error = result.get("error") or result.get("environmentError") or next((rows.get(actor, {}).get("error") for actor in pose
                                             if rows.get(actor, {}).get("error")), None)
        if error:
            raise ValueError(error)
        if self.backdrop is not None:
            image = over(self.backdrop, front_layer(result["frame_png"]))
        else:
            image = QImage.fromData(base64.b64decode(result["frame_png"]), "PNG")
        if image.isNull():
            raise ValueError("预览渲染器没有返回可显示的画面。")
        self.picture.setPixmap(QPixmap.fromImage(image))
        self.displayed_pose = pose
        self.show_timestamp(key)

    def show_timestamp(self, key):
        self.displayed = key
        self.caption.setText(f"真实预览：{key[0].name} · {self.effect.currentText()} · {key[2]:.4f} s")
        if self.play.isChecked():
            if key[2] == self.time.maximum():
                self.pause()
            elif not self.clock.isValid():
                self.clock.start()
                self.play_timer.start()

    def detach_preview(self):
        self.preview_closed = True
        self.pause()
        process, self.process = self.process, None
        if process is not None:
            process.blockSignals(True)
            if process.state() != QProcess.NotRunning:
                stop_stage_worker(process)
                process.waitForFinished()
            process.deleteLater()


@dataclass
class CastMotionClip:
    name: str
    start: float
    end: float
    rotations: bool
    hip: bool
    expressions: bool
    source_index: int
    members: dict


def cast_clips(per_actor):
    indices = set.intersection(*(set(clips) for clips in per_actor.values()))
    result = []
    for index in sorted(indices):
        members = {key: clips[index] for key, clips in per_actor.items()}
        tracks = tuple(members.values())
        rotations = all(clip.rotations or clip.hip is not None for clip in tracks)
        hip = any(clip.hip is not None for clip in tracks)
        expressions = all(clip.expressions for clip in tracks)
        if rotations or expressions:
            # All actors refer to the same source clip and time. Each track
            # already holds its actual authored endpoint outside its keys.
            result.append(CastMotionClip(tracks[0].name, min(clip.start for clip in tracks),
                                         max(clip.end for clip in tracks), rotations, hip, expressions, index, members))
    return result


class CastMotionDialog(MotionFrameDialog):
    def __init__(self, stage, actors, clips):
        self.cast = actors
        lead, identity, rig = actors[0]
        super().__init__(stage, lead, identity, rig, clips)
        self.setWindowTitle(f"同步动作定格 · {len(actors)} 位演员")
        self.intro.setText("同一动作时刻，按每位演员各自的骨骼或作者表情取样。"
                           "只改变以下演员的定格姿势；各自的位置、锚点和不在本动作中的调整保持。\n"
                           + "、".join(actor_label(stage, actor) for actor, _, _ in actors))
        self.freeze.setText(f"同时定格 {len(actors)} 位演员")

    def preview_poses(self, key):
        clip, effect, seconds = key
        results = {}
        for actor, identity, rig in self.cast:
            prior = actor.get("portablePose")
            rotations = (prior or {}).get("jointLocalRotation", {})
            hips = (prior or {}).get("hipsTranslationM")
            expressions = ((prior.get("meshExpressions") if prior else actor.get("expressionWeights")) or {})
            key = actor["id"]
            source = clip.members[key]
            if effect == "face":
                expressions = {**expressions, **source.faces(seconds)}
            else:
                rotations = {**rotations, **source.joints(rig, seconds)}
                if source.hip is not None:
                    hips = source.hip.translation(seconds)
            results[key] = motion_pose(actor, identity, rotations, expressions, hips)
        return results


def selected_cast(stage):
    selection = stage.selected_ids()
    return [actor for actor in stage.objects if actor["id"] in selection
            and Path(actor["asset"]).suffix.lower() == ".vrm"]


def choose_cast_motion(stage, *, dropped=None):
    if stage.import_batch is not None:
        if dropped is not None:
            stage.report("当前模型操作尚未完成；请在完成后再拖入动作。")
        return
    cast = selected_cast(stage)
    if len(cast) < 2 or not pose_tool_available(stage):
        return
    stage.finish_for_view_change()
    try:
        if not (chosen := motion_input(stage, None, dropped=dropped)):
            return
        path, data, motion_identity = chosen
        actors, per_actor, reuse = [], {}, {}
        for actor in cast:
            ident = stage.expected_source(actor)
            key = actor["asset"], ident
            try:
                if key not in reuse:
                    rig = Rig(actor["asset"], ident)
                    reuse[key] = rig, {clip.source_index: clip for clip in read_motion(path, rig, data=data)}
                rig, clip_map = reuse[key]
            except (KeyError, IndexError, OSError, TypeError, ValueError, struct.error) as error:
                raise ValueError(f"{actor_label(stage, actor)}：{error}") from error
            actors.append((actor, ident, rig))
            per_actor[actor["id"]] = clip_map
        if not (clips := cast_clips(per_actor)):
            raise ValueError("没有所有选中演员都能取样的同一骨骼或表情片段；可分别为演员定格。")
        dialog = CastMotionDialog(stage, actors, clips)
        if not dialog.exec():
            return
        dialog.time.interpretText()
        key = dialog.preview_key()
        clip, effect, seconds = key
        samples = dialog.preview_poses(key)
        poses = []
        for actor, ident, _ in actors:
            ref = {"asset": str(path), "sourceSHA256": motion_identity, "actorSHA256": ident,
                   "clipIndex": clip.source_index, "timeS": seconds, "effect": effect}
            poses.append({**stage.with_source_identity(actor), "portablePose": samples[actor["id"]],
                          **motion_fields(actor, ref)})
        stage.begin_asset_lookup(
            {"actors": [{"id": actor["id"], "source": actor["asset"]} for actor, _, _ in actors],
             "poses": poses, "poseTitle": f"同步定格 {len(actors)} 位演员的摄影姿势"},
            "正在核对并采样整组演员；完成前不改变场景。")
    except (KeyError, IndexError, OSError, TypeError, ValueError, struct.error) as error:
        stage.report(f"未同步定格演员：{error}")


def motion_input(stage, previous, *, dropped=None):
    if previous is not None:
        original = Path(previous["asset"])
        try:
            data = original.read_bytes()
        except OSError:
            pass
        else:
            if sha256(data).hexdigest() == previous["sourceSHA256"]:
                return original, data, previous["sourceSHA256"]
        title = "重联原 VRM 动作（取消则保持当前定格）"
        folder = stage.relink_directory(original)
    else:
        title, folder = "选 VRM 动作", ""
    path = dropped
    if path is None:
        filename, _ = QFileDialog.getOpenFileName(stage, title, folder, "VRM 动作 (*.vrma)")
        if not filename:
            return None
        path = Path(filename).absolute()
    data = path.read_bytes()
    digest = sha256(data).hexdigest()
    if previous is not None and digest != previous["sourceSHA256"]:
        raise ValueError("所选文件不是原动作，已定格姿势保持原样。")
    return path, data, digest


def revisit_frame(stage, actor):
    frames = motion_frames(actor)
    if len(frames) < 2:
        return next(iter(frames.values()), None)
    choices = {
        f"{'骨骼' if effect == 'bones' else '表情'} · {Path(frame['asset']).name} · {frame['timeS']:.4f} s": frame
        for effect, frame in frames.items()
    }
    selected, accepted = QInputDialog.getItem(stage, "重访已用动作", "选择要继续编辑的定格来源：",
                                               list(choices), 0, False)
    return choices[selected] if accepted else None


def choose_motion_frame(stage, *, revisit=False, dropped=None):
    if stage.import_batch is not None:
        if dropped is not None:
            stage.report("当前模型操作尚未完成；请在完成后再拖入动作。")
        return
    if not pose_tool_available(stage):
        return
    stage.flush_transform()
    actor = stage.selected_object()
    if dropped is not None:
        actors = [item for item in stage.objects if Path(item["asset"]).suffix.lower() == ".vrm"
                  and stage.rows.get(item["id"], {}).get("sourceSHA256")]
        if not actors:
            stage.report("当前没有可用的 VRM 演员。请先导入或重联原模型，再拖入动作。")
            return
        if actor not in actors:
            actor = actors[0] if len(actors) == 1 else choose_actor(
                stage, f"{dropped.name}：选择要试拍动作的演员；确认定格后才修改姿势。",
                actors, lambda item: actor_label(stage, item), "选择动作演员")
    if not actor or Path(actor["asset"]).suffix.lower() != ".vrm":
        return
    identity = stage.expected_source(actor)
    previous = revisit_frame(stage, actor) if revisit else None
    if revisit and previous is None:
        return
    if previous is not None and previous["actorSHA256"] != identity:
        stage.report("该动作引用不属于此原人物，已定格姿势保持原样。")
        return
    try:
        selected = motion_input(stage, previous, dropped=dropped)
        if selected is None:
            return
        path, data, digest = selected
        rig = Rig(actor["asset"], identity)
        clips = read_motion(path, rig, data=data)
        moved = previous is not None and path != Path(previous["asset"])
        dialog = MotionFrameDialog(stage, actor, identity, rig, clips, previous, can_relink_only=moved)
        if not dialog.exec():
            return
        if dialog.relink_only:
            edits, expressions, hips = dialog.initial, dialog.expressions, dialog.hips
            reference = {**previous, "asset": str(path)}
        else:
            edits, expressions, hips = dialog.sample()
            reference = {"asset": str(path), "sourceSHA256": digest, "actorSHA256": identity,
                         "clipIndex": dialog.clip.currentData().source_index, "timeS": dialog.time.value(),
                         "effect": dialog.effect.currentData()}
    except (KeyError, IndexError, OSError, TypeError, ValueError, struct.error) as error:
        stage.report(f"未固定动作帧：{error}")
        return
    if edits != dialog.initial or expressions != dialog.expressions or hips != dialog.hips:
        title = "固定摄影表情帧" if dialog.effect.currentData() == "face" else "固定摄影动作帧"
        record_actor_pose(stage, actor, identity, edits, expressions, title, motion_frame=reference, hips=hips)
    elif reference != motion_frames(actor).get(reference["effect"]):
        # A confirmed source move need not resample a pose that is already on
        # the actor. Treat it as an ordinary undoable reference edit.
        target = dict(actor)
        apply_motion_fields(target, motion_fields(actor, reference))
        after = [target if item["id"] == actor["id"] else item for item in stage.objects]
        title = "重联原 VRM 动作" if dialog.relink_only else "记录已用 VRM 动作"
        stage.record(title, stage.object_state(), (after, stage.selection))
