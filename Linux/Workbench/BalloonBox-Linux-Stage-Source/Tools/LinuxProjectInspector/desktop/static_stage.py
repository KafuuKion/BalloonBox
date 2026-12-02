#!/usr/bin/python3
"""BalloonBox Linux static staging workspace, independent of production projects."""
import argparse
from collections import defaultdict, deque
from copy import deepcopy
from dataclasses import dataclass, field
import json
import math
import os
import stat
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import uuid

from PyQt5.QtCore import QBuffer, QByteArray, QEvent, QIODevice, QItemSelectionModel, QMimeData, QPoint, QPointF, QProcess, QRectF, QSaveFile, QSettings, QSignalBlocker, Qt, QTimer, QUrl, pyqtSignal
from PyQt5.QtGui import QColor, QContextMenuEvent, QCursor, QDesktopServices, QImage, QKeySequence, QPainter, QPixmap, QPolygonF, QRegion, QVector3D
from PyQt5.QtWidgets import (
    QAbstractItemView, QAbstractSpinBox, QAction, QActionGroup, QApplication, QCheckBox, QComboBox, QDialog, QDialogButtonBox, QDockWidget, QDoubleSpinBox, QFileDialog, QFormLayout, QInputDialog, QLabel, QLineEdit, QListWidget,
    QListWidgetItem, QMainWindow, QMenu, QMessageBox, QProgressDialog, QPushButton, QSpinBox, QToolButton, QUndoCommand, QUndoStack,
    QVBoxLayout, QWidget,
)
from balloonbox_preview import ProjectPreview, project_icon
from static_asset_viewer import Viewport
from stage_proxy import draw_intersections, draw_observation_point, draw_pose_proxy, project_to_stage, stage_world_bounds
from stage_desktop_thumbnail import update_desktop_thumbnail
from stage_appearance import MaterialDialog
from stage_builtin_props import PRESETS, original_path, restore_builtin_paths
from stage_camera import fit_scene_bounds, orbit_focus, panned_focus, parallel_scale, screen_translation, vertical_half_span, view_basis
import stage_anchor
from stage_selection_sets import SelectionSets
from stage_workspace import StageWorkspace, WindowLayoutState
from stage_gizmo import HandleDrag, handles, paint_handles, pick
from stage_group_transform import GroupGesture, PlaneMove, ViewportTurn, group_centre, mat_vec, stage_orientation
from stage_history import StageHistory
from stage_scene_file import (NATIVE_PROJECT_SUFFIXES, STAGE_FILTER, STAGE_SUFFIXES, ScenerySelectionDialog,
                              StageSaveDialog)
from stage_keyboard_camera import AXIS_VIEWS, KEY_HINTS, KeyboardCamera
from stage_mouse_navigation import (PROFILES as NAVIGATION_PROFILES, SIDE_CHOICES, MouseNavigationDialog,
                                    action_for, preset, stored_custom, summary as navigation_summary)
from stage_lights import StageLights
from stage_scene_reuse import choose_scene_reuse
from stage_light_placement import LightPlacement
from stage_check import StageCheck
from stage_background import PHOTO_SUFFIXES, StageBackground
from stage_background import crop_position
from stage_depth_link import DEPTH_EDIT_SUFFIX
from stage_framing import SelectionPNGPreview, StageFraming
from stage_composition_monitor import CompositionMonitor
from stage_jpeg_exif import available as exif_available
from stage_capture_metadata import (CaptureMetadataOption, PNG_COMPRESSION, PNG_COMPRESSION_KEY,
                                    SCENE_HEIC_QUALITY_KEY, capture_raster_destination, confirm_raster_file,
                                    follow_scene_capture_background)
from stage_reproject import reproject_rect
from stage_lod import StageLOD
from stage_preview_pixels import PreviewPixels
from stage_expressions import StageExpressions
from stage_vrm_native_pose import is_pose_path
from stage_vrm_pose_library import open_pose_library
from stage_vrm_pose_ui import (actor_pose, choose_group, pose_request, pose_tool_available, restore_actor,
                               save_cast_poses, save_selected, selected_pose)
from stage_vrm_pose_authoring import choose_local_pose
from stage_vrm_bone_picker import BonePicker
from stage_vrm_gaze import choose_gaze
from stage_vrm_motion import MOTION_FRAME_FIELDS, apply_motion_fields, motion_frames
from stage_vrm_motion_ui import choose_cast_motion, choose_motion_frame, selected_cast
from stage_psd import StagePSD
from stage_surface_snap import SurfaceSnap
from stage_camera_bookmarks import CameraBatchDialog, SelectionCameraBatchDialog
from stage_raster_png import scene_png_image, separate_raster_jobs
from stage_portable import publish_folder
from stage_worker import start_stage_renderer, stop_stage_worker
from stage_raster_export import StageRasterExport
from stage_photo_workflow import StagePhotoCapture, RegisteredDelivery

FORMAT = "balloonbox-linux-static-stage/2"
RECENT_SCENE_KEY = "workspace/lastActiveScene"
OBJECT_CLIPBOARD_MIME = "application/x-balloonbox-stage-objects+json"
OBJECT_CLIPBOARD_FORMAT = "balloonbox-linux-stage-objects/1"
IDLE_RENDER_MS = 18
ZOOM_PIXELS_PER_STEP = 25
STAGE_MODEL_SUFFIXES = (".glb", ".gltf", ".usdz", ".vrm")
STAGE_MODELS = "GLB、glTF、VRM 或静态网格 USDZ (*.glb *.gltf *.vrm *.usdz)"

def stage_file_state(path):
    try:
        info = path.lstat()
    except OSError:
        return None
    if stat.S_ISREG(info.st_mode):
        return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns
    return None


def default_camera():
    return {"angles": [18.0, 12.0], "zoom": 1.0, "focusM": None, "fitSpanM": None}

def object_name(item):
    return item.get("displayName") or Path(item["asset"]).name


def png_label(label, fallback):
    # Treat a scene label as one basename, never as part of a directory.
    return label.translate({ord("/"): "／", ord("\\"): "＼", 0: None}).strip() or fallback


def object_png_stem(item):
    return png_label(item.get("displayName") or "", Path(item["asset"]).stem)


def stage_tool():
    build = Path(__file__).resolve().parents[1] / ".build"
    return next((exe for mode in ("release", "debug")
                 if (exe := build / mode / "balloonbox-stage").is_file()), build / "release" / "balloonbox-stage")


def stage_input_kind(path):
    if path.suffix.lower() in STAGE_SUFFIXES:
        return "scene"
    if path.suffix.lower() in NATIVE_PROJECT_SUFFIXES:
        return "project-preview"
    if path.suffix.lower() in PHOTO_SUFFIXES:
        return "photo"
    if path.name.lower().endswith(DEPTH_EDIT_SUFFIX):
        return "depth"
    if is_pose_path(path):
        return "pose"
    if path.suffix.lower() == ".vrma":
        return "motion"
    return "model" if path.suffix.lower() in STAGE_MODEL_SUFFIXES else None


def accepts_stage_inputs(paths):
    kinds = [stage_input_kind(path) for path in paths]
    if any(kind in ("photo", "depth", "motion", "project-preview") for kind in kinds):
        return len(paths) == 1
    if "scene" in kinds:
        return (all(kind == "scene" for kind in kinds)
                or kinds.count("scene") == 1 and all(kind in ("scene", "model", "pose") for kind in kinds))
    return "model" in kinds or "pose" in kinds


class StageViewport(Viewport):
    def __init__(self, owner):
        super().__init__(owner)
        # Pointer focus is given explicitly below. Qt's automatic ClickFocus
        # would submit a pending number before a navigation press reaches us.
        self.setFocusPolicy(Qt.TabFocus)
        self.navigation_drag = self.navigation_frame = None
        self.handle_drag = None
        self.group_gesture = self.placement = None
        self.anchor_drag = self.scene_press = None
        self.bone_press = None
        self.pose_proxy_damage = QRegion()
        self.painted_controls = QRegion()
        self.gizmo_projection = None
        self.painted_pick_image = None
        self.setAcceptDrops(True)
        self.navigation_before = self.wheel_before = None
        self.keyboard_camera = KeyboardCamera(self)
        self.light_placement = LightPlacement(self)

    def navigation_action(self, button, modifiers):
        return action_for(self.owner.mouse_navigation(), button, modifiers)

    def scene_text_has_focus(self):
        focused = QApplication.focusWidget()
        return isinstance(focused, (QAbstractSpinBox, QLineEdit)) and self.owner.isAncestorOf(focused)

    def frame_rect(self):
        framing = self.owner.framing
        return framing.canvas(framing.resolution(editor=True))

    def resizeEvent(self, event):
        # The fit may only move the canvas within its margins. Recenter the
        # current frame immediately without asking EGL to draw the same raster.
        QLabel.resizeEvent(self, event)
        before, after = event.oldSize(), event.size()
        framing = self.owner.framing
        if before.isEmpty() or framing.resolution(before) != framing.resolution(after):
            self.owner.update_composition_monitor()
        if before.isEmpty() or framing.preview_geometry(before, editor=True) != framing.preview_geometry(after, editor=True):
            self.owner.render_soon()
        else:
            self.update()

    def group_pivots(self):
        selected = self.owner.selected_ids()
        if len(selected) < 2:
            return {}
        pivots = {item["id"]: proxy["pivot"] for item in self.owner.visible_objects()
                  if item["id"] in selected
                  and (proxy := self.owner.rows.get(item["id"], {}).get("proxy")) is not None}
        return pivots if len(pivots) >= 2 else {}

    def gizmo(self, view=None, pivots=None):
        if view is None:
            view = self.owner.view_request(editor=True)
        item = self.owner.selected_object()
        proxy = self.owner.rows.get(view["selection"], {}).get("proxy")
        if self.owner.import_batch is not None:
            return []
        mode = ("rotate" if self.placement is not None and self.placement.rotation else
                "both" if self.owner.combined_handles else self.owner.handle_mode)
        axes = (tuple(zip(*stage_orientation(item["rotationDegrees"])))
                if item and self.owner.local_handle_axes else None)
        rotation_pivot = None
        if pivots is None:
            pivots = self.group_pivots()
        if pivots:
            item = {"translationM": (0., 0., 0.), "rotationDegrees": (0., 0., 0.)}
            pivot = group_centre(self.owner.objects, pivots)
        elif not item or item.get("hidden") or not proxy:
            return []
        else:
            pivot = proxy["pivot"]
            if axes and item.get("anchor", {}).get("enabled"):
                rotation_pivot = tuple(stage_anchor.world_point(item, pivot))
        frame, camera = self.frame_rect(), view["camera"]
        key = frame, tuple(pivot), tuple(item["translationM"]), tuple(item["rotationDegrees"]), mode, axes, rotation_pivot
        if self.gizmo_projection is not None:
            old_key, old_camera, projected = self.gizmo_projection
            if key == old_key and camera == old_camera:
                return projected
        # Damage calculation, painting and picking use the same projection.
        # The camera and live transform are edited in place between events.
        projected = handles(frame, camera, item, pivot, mode, local_axes=axes, rotation_pivot=rotation_pivot)
        self.gizmo_projection = key, deepcopy(camera), projected
        return projected

    def anchor_marker(self):
        item, proxy = self.owner.anchor_subject()
        if item and not item.get("hidden") and item.get("anchor") and proxy:
            return stage_anchor.project_anchor(self.frame_rect(), self.owner.editing_camera, item, proxy["pivot"])
        return None

    def begin_placement(self, *, from_menu=False, rotate=False):
        stage = self.owner
        if stage.import_batch is not None or self.placement is not None:
            return
        if stage.pending_viewport_selection() is not None:
            stage.report("正在确认刚点选的物体；选区更新后可移动或旋转。")
            return
        stage.finish_for_view_change()
        stage.surface_snap.cancel()
        stage.surface_anchor.setChecked(False)
        self.light_placement.exit()
        stage.discard_viewport_picks()
        selected = stage.selected_ids()
        pivots = {item["id"]: stage.rows[item["id"]]["proxy"]["pivot"]
                  for item in stage.visible_objects(selected)
                  if "proxy" in stage.rows.get(item["id"], {})}
        camera, canvas = stage.editing_camera, self.frame_rect()
        if not pivots or canvas.isEmpty() or camera.get("focusM") is None or not camera.get("fitSpanM"):
            stage.report("请先选取至少一个已载入且可见的物体。")
            return
        cursor = self.mapFromGlobal(QCursor.pos())
        origin = (cursor.x(), cursor.y()) if not from_menu and canvas.contains(cursor) else None
        snapshot = stage.object_state()
        if rotate:
            project, _ = project_to_stage(canvas, camera)
            centre = project(QVector3D(*group_centre(snapshot[0], pivots)))
            if centre is None:
                stage.report("选区中心不在当前相机前，可先聚焦物体再旋转。")
                return
            self.placement = ViewportTurn(snapshot, selected, pivots, camera, (centre.x(), centre.y()), origin)
        else:
            self.placement = PlaneMove(snapshot, selected, pivots, deepcopy(camera),
                                       canvas.width(), canvas.height(), origin)
        move = self.placement
        move.previous_tracking = self.hasMouseTracking()
        self.setFocus(Qt.ShortcutFocusReason)
        self.setMouseTracking(True)
        self.setCursor(Qt.ClosedHandCursor)
        self.report_placement()
        self.update()

    def report_placement(self):
        move = self.placement
        action = "旋转" if move.rotation else "移动"
        mode = (("绕视线旋转" if move.rotation else "视口平面移动") if move.axis is None else
                f"{'绕' if move.rotation else '沿'}场景 {'XYZ'[move.axis]} 轴{action}")
        self.owner.report(f"{mode}：X/Y/Z 限定或解除该轴，左键或回车确认，Esc 取消。")

    def move_placement(self, point):
        move, stage = self.placement, self.owner
        if move.origin is None and not self.frame_rect().contains(point):
            return
        if not move.place(stage.objects, (point.x(), point.y())):
            return
        active = stage.selected_object()
        if active and active["id"] in move.target_ids:
            fields = ("rotationDegrees", "translationM") if move.rotation else ("translationM",)
            for key in fields:
                scale = 1000 if key == "translationM" else 1
                for axis in range(3):
                    field = stage.fields[key, axis]
                    with QSignalBlocker(field):
                        field.setValue(scale * active[key][axis])
        stage.changed()
        stage.history_actions()
        stage.render_soon()

    def finish_placement(self, *, cancel=False):
        restore_mesh = self.object_preview_needs_restore()
        move, self.placement = self.placement, None
        stage = self.owner
        label = "视口旋转摆位" if move.rotation else "视口平面移动"
        self.setMouseTracking(move.previous_tracking)
        self.unsetCursor()
        if move.active:
            if cancel:
                stage.apply_objects(move.snapshot, stage.objects, selected_ids=move.selected)
            else:
                stage.record(label, move.snapshot, stage.object_state(),
                             selections=(move.selected, move.selected), already_applied=True)
        if move.touched:
            stage.queue_surface_follow(move.target_ids)
        if restore_mesh:
            stage.render_soon(direct_camera=True)
        stage.history_actions()
        self.update()
        stage.report(f"已取消{label}。" if cancel else
                     f"已确认{label}。" if move.active else "物体摆位未改动。")

    def moves_scene_object(self):
        if self.handle_drag is not None or self.placement is not None and self.placement.active:
            return True
        if self.anchor_drag is None:
            return False
        item = self.owner.selected_object()
        return bool(item and item.get("anchor", {}).get("enabled"))

    def mousePressEvent(self, event):
        if self.placement is not None:
            if event.button() == Qt.LeftButton and event.modifiers() == Qt.NoModifier:
                self.move_placement(event.localPos())
                self.finish_placement()
            event.accept()
            return
        if (self.navigation_drag is not None or self.handle_drag is not None or self.anchor_drag is not None
                or self.bone_press is not None or self.light_placement.drag is not None):
            event.ignore()
            return
        action = self.navigation_action(event.button(), event.modifiers())
        keep_text_focus = action is not None and self.scene_text_has_focus()
        if not keep_text_focus:
            self.setFocus(Qt.MouseFocusReason)
        self.keyboard_camera.finish()
        self.finish_wheel()
        if event.button() == Qt.LeftButton and event.modifiers() == Qt.NoModifier:
            if ((self.owner.surface_anchor_target is not None or self.owner.surface_snap.move is not None)
                    and self.frame_rect().contains(event.localPos())):
                self.scene_press = event.pos()
                event.accept()
                return
            if self.light_placement.press(event.localPos()):
                event.accept()
                return
            if bone := self.owner.bone_picker.hit(event.localPos()):
                self.bone_press = bone, self.owner.selection, event.pos()
                event.accept()
                return
            point = self.anchor_marker()
            if point is not None and (point - event.localPos()).manhattanLength() <= 14:
                self.owner.discard_viewport_picks()
                self.owner.flush_transform()
                self.anchor_drag = (self.owner.object_state(), self.owner.selected_ids(), event.localPos())
                self.owner.history_actions()
                self.setCursor(Qt.ClosedHandCursor)
                event.accept()
                return
            pivots = self.group_pivots()
            gizmos = self.gizmo(pivots=pivots)
            picked, angle = pick(gizmos, event.localPos())
            if picked:
                self.owner.discard_viewport_picks()
                self.owner.flush_transform()
                self.remember_motion_controls(gizmos, point)
                initial = 0.
                if pivots or picked.unit is not None:
                    selected = self.owner.selected_ids()
                    rotating = picked.key == "rotationDegrees"
                    anchor = None
                    if not pivots:
                        item = self.owner.selected_object()
                        pivot = self.owner.rows[item["id"]]["proxy"]["pivot"]
                        pivots = {item["id"]: pivot}
                        if rotating and item.get("anchor", {}).get("enabled"):
                            anchor = stage_anchor.world_point(item, pivot)
                    self.group_gesture = GroupGesture(self.owner.object_state(), pivots, selected,
                        rotation=rotating, axis=picked.axis, direction=picked.unit, pivot_override=anchor)
                    prefix = "沿主选物体局部轴" if picked.unit is not None else "整体摆位"
                    self.owner.report(f"{prefix}：{len(pivots)} 个已载入物体，按 Esc 可取消。")
                else:
                    initial = self.owner.selected_object()[picked.key][picked.axis]
                    initial *= 1000 if picked.key == "translationM" else 1
                    if len(self.owner.selected_ids()) > 1:
                        self.owner.report("选区只有主选模型已载入，此时手柄只移动该模型。")
                self.handle_drag = HandleDrag(picked, initial, event.localPos(), angle)
                self.setCursor(Qt.ClosedHandCursor)
                self.update()
                event.accept()
                return
        if action is None:
            if (event.button() == Qt.LeftButton and event.modifiers() in (Qt.NoModifier, Qt.ControlModifier)
                    and self.frame_rect().contains(event.localPos())):
                self.scene_press = event.pos()
                event.accept()
            else:
                event.ignore()
            return
        self.scene_press = None
        if not keep_text_focus:
            self.owner.flush_transform()
        self.navigation_before = deepcopy(self.owner.editing_camera)
        self.navigation_frame = self.owner.camera_drag_frame()
        self.navigation_drag = (event.button(), action)
        if keep_text_focus:
            QApplication.instance().installEventFilter(self)
        self.point = event.pos()
        self.owner.history_actions()
        self.setCursor(Qt.ClosedHandCursor if action in ("pan", "orbit") else Qt.SizeAllCursor)
        event.accept()

    def moved_bound_anchor(self):
        if self.anchor_drag is None:
            return None
        (objects, primary), _, _ = self.anchor_drag
        item = self.owner.selected_object()
        if not item or primary != item["id"] or not item.get("anchor", {}).get("enabled"):
            return None
        # Only geometry actually changed by the gesture merits the Motion mesh.
        if any(obj["id"] == primary and obj["translationM"] != item["translationM"] for obj in objects):
            return primary
        return None

    def drag_anchor_to(self, position):
        before, selected, previous = self.anchor_drag
        if position == previous:
            return
        self.anchor_drag = before, selected, position
        delta = position - previous
        self.owner.drag_anchor(delta.x(), delta.y())

    def drag_handle_to(self, position):
        drag = self.handle_drag
        if position == drag.previous:
            return
        before = drag.value
        value = drag.update(position)
        if value == before:
            # Moving across a constrained handle advances its pointer, not
            # the pose. Don't occupy the renderer ahead of a real move.
            return
        key, axis = drag.handle.key, drag.handle.axis
        if group := self.group_gesture:
            group.apply(self.owner.objects, value)
            item = self.owner.selected_object()
            changes = (self.owner.fields if group.rotation else
                       {(key, n): self.owner.fields[key, n]
                        for n in (range(3) if group.direction is not None else (axis,))})
            for (field_key, field_axis), field in changes.items():
                if item is not None:
                    with QSignalBlocker(field):
                        field.setValue(item[field_key][field_axis] * (1000 if field_key == "translationM" else 1))
            self.owner.changed()
            self.owner.history_actions()
            self.owner.render_soon()
            return
        self.owner.transform(key, axis, value)
        field = self.owner.fields[key, axis]
        with QSignalBlocker(field):
            field.setValue(value)

    def navigate_to(self, position):
        if position == self.point:
            return
        _, action = self.navigation_drag
        delta = position - self.point
        self.point = position
        if action == "orbit":
            self.owner.rotate_by(-delta.x() * 0.42, delta.y() * 0.42, direct_camera=True)
        elif action == "pan":
            self.owner.pan_by(delta.x(), delta.y(), direct_camera=True)
        else:
            distance = delta.x() if action == "zoom-horizontal" else -delta.y()
            self.owner.zoom_by(distance / ZOOM_PIXELS_PER_STEP, direct_camera=True)

    def mouseMoveEvent(self, event):
        if self.placement is not None:
            self.move_placement(event.localPos())
            event.accept()
            return
        if self.light_placement.drag is not None:
            if event.buttons() & Qt.LeftButton:
                self.light_placement.move(event.localPos())
            else:
                self.light_placement.finish()
            event.accept()
            return
        if self.bone_press is not None:
            event.accept()
            return
        if self.scene_press is not None:
            if (event.pos() - self.scene_press).manhattanLength() >= QApplication.startDragDistance():
                self.scene_press = None
            event.accept()
            return
        if self.anchor_drag is not None:
            if event.buttons() & Qt.LeftButton:
                self.drag_anchor_to(event.localPos())
                event.accept()
            else:
                self.finish_anchor()
                event.ignore()
            return
        if self.handle_drag is not None:
            if event.buttons() & Qt.LeftButton:
                self.drag_handle_to(event.localPos())
                event.accept()
            else:
                self.finish_handle()
                event.ignore()
            return
        if self.navigation_drag is None:
            event.ignore()
            return
        button, _ = self.navigation_drag
        if not event.buttons() & button:
            self.end_navigation()
            event.ignore()
            return
        self.navigate_to(event.pos())
        event.accept()

    def needs_original_camera_frame(self):
        return self.owner.lod.motion_camera() and any(
            view and view["previewMeshes"] for view in (self.owner.sent_view, self.owner.presented_view))

    def end_navigation(self):
        QApplication.instance().removeEventFilter(self)
        restore_mesh = self.needs_original_camera_frame()
        before, self.navigation_before = self.navigation_before, None
        drag, self.navigation_drag = self.navigation_drag, None
        self.navigation_frame = None
        self.point = None
        if self.owner.surface_snap.move is not None:
            self.setCursor(Qt.CrossCursor)
        else:
            self.unsetCursor()
        if before is not None:
            titles = {"pan": "平移视角", "orbit": "环绕视角"}
            self.owner.record_camera(titles.get(drag[1], "缩放视角"), before)
        if restore_mesh:
            self.owner.render_soon(direct_camera=True)

    def cancel_navigation(self):
        QApplication.instance().removeEventFilter(self)
        before, self.navigation_before = self.navigation_before, None
        frame, self.navigation_frame = self.navigation_frame, None
        self.navigation_drag = self.point = None
        if self.owner.surface_snap.move is not None:
            self.setCursor(Qt.CrossCursor)
        else:
            self.unsetCursor()
        if before is not None:
            self.owner.restore_canceled_camera_drag(before, frame)

    def finish_wheel(self):
        if self.wheel_before is not None:
            restore_mesh = self.needs_original_camera_frame()
            before, self.wheel_before = self.wheel_before, None
            self.owner.record_camera("缩放视角", before)
            if restore_mesh:
                self.owner.render_soon(direct_camera=True)

    def finish_camera(self):
        self.keyboard_camera.finish()
        if self.navigation_drag is not None:
            self.end_navigation()
        self.finish_wheel()

    def eventFilter(self, receiver, event):
        # While a navigation gesture leaves focus in a text field, only
        # Escape goes to the gesture. Undo/redo still belong to the field.
        if (event.type() == QEvent.KeyPress and event.key() == Qt.Key_Escape
                and self.navigation_drag is not None and isinstance(receiver, QWidget) and receiver.window() is self.owner):
            self.cancel_navigation()
            return True
        return super().eventFilter(receiver, event)

    def contextMenuEvent(self, event):
        if (event.reason() == QContextMenuEvent.Mouse and event.modifiers() == Qt.NoModifier
                and self.navigation_drag is None and self.handle_drag is None and self.anchor_drag is None
                and self.light_placement.drag is None and self.placement is None and self.owner.surface_snap.move is None
                and self.owner.surface_anchor_target is None):
            self.owner.observe_surface_at(event.pos(), event.globalPos())
            event.accept()
        else:
            event.ignore()

    def keyPressEvent(self, event):
        if self.placement is not None:
            if event.key() in (Qt.Key_Escape, Qt.Key_Return, Qt.Key_Enter):
                self.finish_placement(cancel=event.key() == Qt.Key_Escape)
                event.accept()
                return
            axes = (Qt.Key_X, Qt.Key_Y, Qt.Key_Z)
            if event.key() in axes and event.modifiers() == Qt.NoModifier:
                if not event.isAutoRepeat():
                    axis = axes.index(event.key())
                    if self.placement.constrain(axis):
                        if self.placement.pointer is not None:
                            self.move_placement(QPointF(*self.placement.pointer))
                        self.report_placement()
                        self.update()
                    else:
                        self.owner.report(f"此轴从当前角度投影为一点，不能由鼠标指定距离。"
                                          "可选择其它轴，或用检查器输入数值。")
                event.accept()
                return
        if event.key() in (Qt.Key_G, Qt.Key_R) and event.modifiers() == Qt.NoModifier and not event.isAutoRepeat():
            self.begin_placement(rotate=event.key() == Qt.Key_R)
            event.accept()
            return
        if event.key() == Qt.Key_Escape and self.navigation_drag is not None:
            self.cancel_navigation()
            event.accept()
            return
        if event.key() == Qt.Key_Escape and self.light_placement.drag is not None:
            self.light_placement.exit()
            event.accept()
            return
        if self.light_placement.drag is not None:
            event.ignore()
            return
        # A new scene starts in the viewport. Use the same object clipboard
        # as the list, without stealing standard text keys from edit fields.
        if not event.isAutoRepeat() and self.owner.import_batch is None:
            if event.matches(QKeySequence.Copy) and self.owner.selected_ids():
                self.owner.copy_objects_to_clipboard()
                event.accept()
                return
            if event.matches(QKeySequence.Paste) and self.owner.objects_list.has_copied_objects():
                self.owner.paste_objects_from_clipboard()
                event.accept()
                return
        if (event.key() == Qt.Key_Period and event.modifiers() in (Qt.NoModifier, Qt.KeypadModifier)
                and not event.isAutoRepeat()):
            self.owner.fit_selected()
            event.accept()
            return
        if event.key() == Qt.Key_Escape and (self.handle_drag is not None or self.anchor_drag is not None):
            self.cancel_object_drag()
            event.accept()
            return
        if (event.key() == Qt.Key_Slash and event.modifiers() in (Qt.NoModifier, Qt.KeypadModifier)
                and not event.isAutoRepeat()):
            self.owner.toggle_local_view()
            event.accept()
            return
        if event.key() == Qt.Key_Escape and self.owner.surface_snap.move is not None:
            self.owner.surface_snap.cancel()
            self.owner.report("已取消两点对齐；摆位未变。")
            event.accept()
            return
        if event.key() == Qt.Key_Escape and self.owner.surface_anchor_target is not None:
            self.scene_press = None
            self.owner.surface_anchor.setChecked(False)
            event.accept()
            return
        if event.key() == Qt.Key_Escape and self.light_placement.active() is not None:
            self.light_placement.exit()
            event.accept()
            return
        if event.key() == Qt.Key_Escape and self.owner.cancel_model_import():
            event.accept()
            return
        if event.key() == Qt.Key_Escape and self.owner.leave_axis_view():
            event.accept()
            return
        if (event.key() == Qt.Key_Delete and event.modifiers() in (Qt.NoModifier, Qt.KeypadModifier)
                and self.owner.pending_viewport_selection() is not None):
            # With an empty previous selection the Delete QAction is disabled,
            # but this click can still become an editable selection.
            if not event.isAutoRepeat():
                self.owner.remove_selected()
            event.accept()
            return
        # Like pointer navigation, keep camera keys from changing the view
        # that an active modal object placement was calculated against.
        if (self.placement is None and self.navigation_drag is None and self.handle_drag is None
                and self.anchor_drag is None and self.bone_press is None
                and self.keyboard_camera.press(event)):
            event.accept()
            return
        super().keyPressEvent(event)

    def keyReleaseEvent(self, event):
        if self.keyboard_camera.release(event):
            event.accept()
            return
        super().keyReleaseEvent(event)

    def focusOutEvent(self, event):
        self.light_placement.finish()
        self.scene_press = None
        self.bone_press = None
        self.finish_camera()
        if self.group_gesture is not None or self.placement is not None:
            self.finish_handle()
        self.finish_anchor()
        super().focusOutEvent(event)

    def cancel_object_drag(self):
        stage = self.owner
        selection, before = stage.selected_ids(), None
        restore_proxy = (self.handle_drag is not None or self.anchor_drag is not None) and self.object_preview_needs_restore()
        if self.anchor_drag is not None:
            before, selection, _ = self.anchor_drag
        elif self.group_gesture is not None:
            before, selection = self.group_gesture.snapshot, self.group_gesture.selected
        elif stage.transform_draft is not None:
            _, before, selection = stage.transform_draft
            stage.transform_draft = None

        self.handle_drag = self.group_gesture = self.anchor_drag = None
        self.unsetCursor()
        if before is not None and (stage.objects, stage.selection) != before:
            # The same restoration as Undo, but an unconfirmed gesture has
            # no edit to put in history. An anchor-only change stays off EGL.
            stage.apply_objects(before, stage.objects, selected_ids=selection)
        else:
            self.update()
        if restore_proxy:
            stage.render_soon(direct_camera=True)
        stage.history_actions()
        stage.report("已取消本次摆位，回到手势前的位置。")

    def object_preview_needs_restore(self):
        return any(view and view.get("previewMeshActors")
                   for view in (self.owner.sent_view, self.owner.presented_view))

    def finish_handle(self):
        if self.placement is not None:
            self.finish_placement()
        if self.handle_drag is None:
            return
        restore_mesh = self.object_preview_needs_restore()
        self.handle_drag = None
        group, self.group_gesture = self.group_gesture, None
        if group and group.active:
            title = (("绕局部轴旋转" if group.rotation else "沿局部轴移动") if group.direction is not None
                     else ("整体旋转物体" if group.rotation else "整体移动物体"))
            self.owner.record(title, group.snapshot, self.owner.object_state(),
                              selections=(group.selected, group.selected), already_applied=True)
            self.owner.queue_surface_follow(group.target_ids)
        self.owner.finish_transform()
        self.owner.queue_surface_follow()
        self.unsetCursor()
        self.update()
        if restore_mesh:
            self.owner.render_soon()  # Different quality, not a repeated frame.

    def finish_anchor(self):
        if self.anchor_drag is not None:
            restore_mesh = self.object_preview_needs_restore()
            moved = self.moved_bound_anchor()
            before, selected, _ = self.anchor_drag
            self.anchor_drag = None
            after = self.owner.object_state()
            # The live drag already applied the pose and requested its frame.
            # Record it without applying it a second time on mouse release.
            self.owner.record("移动锚点", before, after, selections=(selected, selected), already_applied=True)
            if before != after:
                self.owner.show_details()
            self.owner.queue_surface_follow({moved} if moved else ())
            self.unsetCursor()
            self.update()
            if restore_mesh:
                self.owner.render_soon(direct_camera=True)

    def mouseReleaseEvent(self, event):
        if self.light_placement.drag is not None and event.button() == Qt.LeftButton:
            self.light_placement.move(event.localPos())
            self.light_placement.finish()
            event.accept()
            return
        if self.bone_press is not None and event.button() == Qt.LeftButton:
            (bone, subject, pressed), self.bone_press = self.bone_press, None
            if (event.pos() - pressed).manhattanLength() < QApplication.startDragDistance():
                QTimer.singleShot(0, lambda: self.owner.bone_picker.edit(bone, subject))
            event.accept()
            return
        pressed, self.scene_press = self.scene_press, None
        if pressed is not None and event.button() == Qt.LeftButton:
            if (event.pos() - pressed).manhattanLength() < QApplication.startDragDistance():
                self.owner.pick_at(event.localPos(), event.modifiers() == Qt.ControlModifier)
            event.accept()
        # A compressed move stream need not have delivered the button-up
        # coordinate. Apply it before committing the gesture/history boundary.
        elif self.anchor_drag is not None and event.button() == Qt.LeftButton:
            self.drag_anchor_to(event.localPos())
            self.finish_anchor()
            event.accept()
        elif self.handle_drag is not None and event.button() == Qt.LeftButton:
            self.drag_handle_to(event.localPos())
            self.finish_handle()
            event.accept()
        elif self.navigation_drag is not None and event.button() == self.navigation_drag[0]:
            self.navigate_to(event.pos())
            self.end_navigation()
            event.accept()
        else:
            event.ignore()

    def wheelEvent(self, event):
        if self.placement is not None:
            event.accept()
            return
        if (self.handle_drag is not None or self.anchor_drag is not None or self.navigation_drag is not None
                or self.light_placement.drag is not None):
            event.accept()
            return
        self.keyboard_camera.finish()
        pixels, phase = event.pixelDelta(), event.phase()
        # Precision scrolling may supply only logical pixels; if the platform
        # also reports wheel angles, do not apply both representations.
        step = event.angleDelta().y() / 120 if pixels.isNull() else pixels.y() / ZOOM_PIXELS_PER_STEP
        if phase in (Qt.ScrollBegin, Qt.NoScrollPhase):
            self.finish_wheel()
        if step:
            if self.wheel_before is None:
                # A wheel over the view can zoom while the inspector retains
                # focus. It must not interpret typing the user hasn't submitted.
                if not self.scene_text_has_focus():
                    self.owner.flush_transform()
                self.wheel_before = deepcopy(self.owner.editing_camera)
                self.owner.history_actions()
            self.owner.zoom_by(step, direct_camera=True)
        if phase in (Qt.ScrollEnd, Qt.NoScrollPhase):
            self.finish_wheel()
        event.accept()

    def controls_area(self, gizmos, anchor, anchored):
        damage = QRegion()
        metrics = self.fontMetrics()

        def text_at(position, text):
            box = QRectF(metrics.boundingRect(text)).translated(position)
            return box.adjusted(-2, -2, 2, 2).toAlignedRect()

        if gizmos:
            points = QPolygonF([p for handle in gizmos for p in handle.points])
            damage += points.boundingRect().adjusted(-6, -6, 6, 6).toAlignedRect()
            for handle in gizmos:
                if handle.key == "translationM":
                    damage += text_at(handle.points[-1] + QPointF(5, -5), "XYZ"[handle.axis])
        if anchor is not None:
            damage += QRectF(anchor.x() - 10, anchor.y() - 10, 20, 20).toAlignedRect()
            damage += text_at(anchor + QPointF(13, 4), "锚点 · 固定" if anchored else "锚点 · 停用")
        return damage

    def remember_motion_controls(self, gizmos, point):
        anchored = point is not None and self.owner.selected_object()["anchor"]["enabled"]
        self.painted_controls = self.controls_area(gizmos, point, anchored)

    def repaint_motion_feedback(self):
        stage = self.owner
        presented = stage.presented_view
        if (self.handle_drag is None and self.placement is None or not presented or stage.presented_revision != stage.layout_revision
                or not stage.readback_aligned or stage.check_edit_pair or stage.surface_check.hits
                or stage.bone_picker.subject is not None):
            self.update()
            return
        current = stage.view_request(editor=True)
        if any(current[key] != presented[key] for key in
               ("camera", "aspect", "view", "selection", "section", "lights", "studioLights", "environmentLight",
                "transparentPreview", "visibleObjectIds")):
            self.update()
            return
        point = self.anchor_marker()
        active = stage.selected_object()
        anchored = active.get("anchor", {}).get("enabled") if active else False
        # The last rendered image and photo remain under these overlays.
        # Their own changed regions will arrive independently from EGL.
        damage = self.controls_area(self.gizmo(current), point, anchored)
        damage += draw_pose_proxy(self, self.motion_overlay(stage.visible_view(current)), stage.rows, damage_only=True)
        self.update(self.painted_controls | self.pose_proxy_damage | damage)

    def present_native_damage(self, dirty):
        if dirty is None or not self.moves_scene_object():
            self.update()
            return
        presented = self.owner.presented_view
        canvas = self.owner.framing.canvas(presented["aspect"])
        width, height = presented["view"]
        sx, sy = canvas.width() / width, canvas.height() / height
        # Native damage is in source pixels. Include Qt's bilinear filter
        # footprint and the old read-only pose overlay, including its label.
        damage = QRegion(self.pose_proxy_damage)
        for x, y, w, h in dirty:
            box = QRectF(canvas.left() + (x - 1) * sx, canvas.top() + (y - 1) * sy,
                         (w + 2) * sx, (h + 2) * sy)
            damage += QRegion(box.toAlignedRect())
        if not damage.isEmpty():
            self.update(damage)

    def motion_overlay(self, view):
        group = self.group_gesture or self.placement
        if group is None:
            return view
        return {**view, "selection": None, "section": None,
                "objects": [obj for obj in view["objects"] if obj["id"] in group.target_ids]}

    def paintEvent(self, event):
        current = self.owner.view_request(editor=True)
        presented = self.owner.presented_view
        visible = self.owner.visible_view(current)
        projected = None
        if self.owner.last_frame is None:
            super().paintEvent(event)
        else:
            painter = QPainter(self)
            painter.fillRect(self.rect(), QColor("#121921"))
            painter.setRenderHint(QPainter.SmoothPixmapTransform)
            # A new aspect must not squeeze the last native image.
            canvas = self.owner.framing.canvas(presented["aspect"] if presented else None)
            if self.owner.presented_revision == self.owner.layout_revision:
                projected = reproject_rect(canvas, visible, self.owner.visible_view(presented), self.owner.rows)
            if projected is None:
                painter.drawImage(canvas, self.owner.last_frame)
            else:
                # The photo stays fixed in the picture plane. Rendered object
                # pixels alone move, until the queued full-quality frame arrives.
                painter.setClipRect(canvas)
                if self.owner.last_backdrop is not None:
                    backdrop = self.owner.last_backdrop
                    foreground = self.owner.projected_foreground()
                    painter.drawPixmap(canvas, backdrop, QRectF(backdrop.rect()))
                    painter.drawPixmap(projected, foreground, QRectF(foreground.rect()))
                else:
                    painter.fillRect(canvas, self.owner.last_frame.pixelColor(0, 0))
                    painter.drawImage(projected, self.owner.last_frame)
            painter.end()
            # Mouse hits belong to the actual raster and destination rectangle
            # drawn here, not whichever scene the renderer is about to display.
            self.painted_pick_image = ((presented, canvas, projected if projected is not None else canvas)
                                      if presented is not None else None)
        self.pose_proxy_damage = QRegion()
        if projected is None and presented is not None and any(
                current[k] != presented[k] for k in current if k not in
                ("lights", "studioLights", "environmentLight", "transparentPreview", "previewMeshes", "previewMeshActors")):
            self.pose_proxy_damage = draw_pose_proxy(self, self.motion_overlay(visible), self.owner.rows)
        pair = self.owner.located_pair
        if pair is None:
            if self.owner.check_edit_pair:
                # Keep the two editing targets visible, without retaining a
                # contact marker or a claim about the old geometry.
                draw_intersections(self, visible, self.owner.rows, self.owner.check_edit_pair, "#9baec2")
            else:
                draw_intersections(self, visible, self.owner.rows, self.owner.surface_check.hits)
        else:
            keys, tint = pair
            draw_intersections(self, visible, self.owner.rows, keys, tint,
                               self.owner.surface_check.contact_points.get(keys))
        active = self.handle_drag.handle if self.handle_drag else None
        selected_handle = (active.key, active.axis) if active else None
        if self.placement is not None and self.placement.axis is not None:
            selected_handle = (self.placement.transform, self.placement.axis)
        gizmos = self.gizmo(current)
        paint_handles(self, gizmos, selected_handle)
        point = self.anchor_marker()
        anchored = point is not None and self.owner.selected_object()["anchor"]["enabled"]
        if point is not None:
            stage_anchor.draw_anchor(self, point, anchored)
        if self.handle_drag is not None or self.placement is not None:
            self.painted_controls = self.controls_area(gizmos, point, anchored)
        self.owner.bone_picker.paint(self)
        if self.owner.observation_pivot_m is not None:
            draw_observation_point(self, current["camera"], self.owner.observation_pivot_m)
        self.owner.surface_snap.paint(self, current["camera"])
        self.light_placement.paint(current["camera"])



class StageTransformField(QDoubleSpinBox):
    hold_draft = False

    def focusOutEvent(self, event):
        if self.hold_draft:
            # The replacement question temporarily takes focus. Do not
            # interpret the line text or flush its own Undo at that point.
            QWidget.focusOutEvent(self, event)
        else:
            super().focusOutEvent(event)


class StageObjectList(QListWidget):
    keyboard_context_requested = pyqtSignal()
    clipboard_copy_requested = pyqtSignal()
    clipboard_paste_requested = pyqtSignal()

    def keyboard_context(self, event):
        if event.type() == QEvent.ContextMenu and event.reason() == QContextMenuEvent.Keyboard:
            self.keyboard_context_requested.emit()
            event.accept()
            return True
        return False

    def event(self, event):
        # Ctrl+Space is Qt's keyboard add/remove on the focused object.
        # The window's focus-view shortcut still applies outside this list.
        if (event.type() == QEvent.ShortcutOverride and event.key() == Qt.Key_Space
                and event.modifiers() == Qt.ControlModifier):
            event.accept()
            return True
        return self.keyboard_context(event) or super().event(event)

    def viewportEvent(self, event):
        return self.keyboard_context(event) or super().viewportEvent(event)

    def keyPressEvent(self, event):
        if not event.isAutoRepeat():
            if event.matches(QKeySequence.Copy) and self.selectedItems():
                self.clipboard_copy_requested.emit()
                event.accept()
                return
            if event.matches(QKeySequence.Paste) and self.has_copied_objects():
                self.clipboard_paste_requested.emit()
                event.accept()
                return
        if ((event.key(), event.modifiers()) in ((Qt.Key_Menu, Qt.NoModifier), (Qt.Key_F10, Qt.ShiftModifier))
                and not event.isAutoRepeat()):
            self.keyboard_context_requested.emit()
            event.accept()
        else:
            super().keyPressEvent(event)

    @staticmethod
    def has_copied_objects():
        mime = QApplication.clipboard().mimeData()
        return mime is not None and mime.hasFormat(OBJECT_CLIPBOARD_MIME)

    def mousePressEvent(self, event):
        if event.button() == Qt.RightButton:
            event.accept()  # Context operations target their row, not the current selection.
        else:
            super().mousePressEvent(event)

    def mouseReleaseEvent(self, event):
        if event.button() == Qt.RightButton:
            event.accept()
        else:
            super().mouseReleaseEvent(event)


class GroupTranslationDialog(QDialog):
    def __init__(self, stage, count, *, copy_instances=False):
        super().__init__(stage)
        self.setWindowTitle("复制为独立实例" if copy_instances else "按数值整体平移")
        form = QFormLayout(self)
        if copy_instances:
            hint = (f"复制所选 {count} 个物体，保留组内摆位、材质、姿势和锚点。"
                    "沿场景 XYZ 偏移副本和它们的锚点；三轴留零可在原位复制。"
                    "原来的物体与模型文件保持不动。")
        else:
            hint = (f"沿场景 XYZ 平移所选 {count} 个物体。输入移动量，不是新的绝对坐标。"
                    "组内间距和旋转保持不变。")
        note = QLabel(hint)
        note.setWordWrap(True)
        form.addRow(note)
        self.fields = []
        for axis in "XYZ":
            field = QDoubleSpinBox(decimals=2, singleStep=5.0, suffix=" mm")
            field.setRange(-sys.float_info.max, sys.float_info.max)
            field.setKeyboardTracking(False)
            field.setAccessibleName(f"{axis} 平移量")
            self.fields.append(field)
            form.addRow(f"{axis} 平移量", field)
        options = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        options.button(QDialogButtonBox.Ok).setText("创建副本" if copy_instances else "整体平移")
        options.accepted.connect(self.accept)
        options.rejected.connect(self.reject)
        form.addRow(options)

    def delta(self):
        for field in self.fields:
            field.interpretText()
        return [field.value() / 1000 for field in self.fields]


class ObjectEdit(QUndoCommand):
    def __init__(self, stage, description, before, after, selections, *, already_applied=False, restore_part=None):
        super().__init__(description)
        self.stage, self.before, self.after = stage, before, after
        self.selected_before, self.selected_after = selections
        self.already_applied = already_applied
        self.restore_part = restore_part

    def redo(self):
        if self.already_applied:
            # QUndoStack.push calls redo immediately. A live transform has
            # already updated the same object and requested its real frame.
            self.already_applied = False
            return
        self.stage.apply_objects(self.after, self.before[0], selected_ids=self.selected_after)

    def undo(self):
        self.stage.apply_objects(self.before, self.after[0], selected_ids=self.selected_before,
                                 restore_part=self.restore_part)


class CameraEdit(QUndoCommand):
    def __init__(self, stage, title, before, after, *, output_framing=None):
        super().__init__(title)
        self.stage, self.before, self.after = stage, deepcopy(before), deepcopy(after)
        self.include_framing = output_framing is not None
        self.before_frame = stage.framing.target
        pixels = (output_framing or {}).get("framePixels")
        self.after_frame = tuple(pixels) if pixels is not None else None

    def apply(self, camera, frame):
        change_frame = self.include_framing and self.stage.framing.target != frame
        if self.stage.camera != camera or change_frame:
            self.stage.camera = deepcopy(camera)
            if change_frame:
                self.stage.framing.target = frame
                self.stage.framing.describe()
            if self.stage.composition_monitor is None:
                self.stage.layout_revision += 1
            self.stage.changed()
            if self.stage.composition_monitor is None:
                self.stage.render_soon()

    def redo(self):
        self.apply(self.after, self.after_frame)

    def undo(self):
        self.apply(self.before, self.before_frame)


@dataclass
class CameraDragFrame:
    view: dict
    composed: QImage
    foreground: QImage | None
    backdrop: QPixmap | None
    plate: QImage | None
    source_key: tuple[int, tuple[float, float]] | None


@dataclass
class PreviewAfterSave:
    file_state: tuple
    document: dict
    view: dict
    backdrop_key: tuple[int, tuple[float, float]] | None


@dataclass
class TemporaryStageView:
    camera: dict | None
    monitor_geometry: QByteArray | None = None
    focus_guide: bool = False
    observation_pivot: tuple | None = None
    local_object_ids: frozenset | None = None
    editor_frame_target: tuple | None = None


@dataclass
class StageSnapshot:
    document: dict
    path: Path | None
    clean_document: dict | None = None
    dirty: bool = False
    selection_ids: set | None = None
    section: str | None = None
    known_sources: dict = field(default_factory=dict)
    saved_file: tuple | None = None
    workspace_state: WindowLayoutState | None = None
    temporary_view: TemporaryStageView | None = None
    last_raster_output: Path | None = None
    last_registered_delivery: RegisteredDelivery | None = None


class StageReplacement(QUndoCommand):
    def __init__(self, stage, incoming):
        super().__init__("替换静态场景")
        self.stage, self.incoming = stage, incoming
        self.first = True

    def redo(self):
        self.previous = self.stage.stage_snapshot()
        self.stage.install_stage(self.incoming, fresh=self.first)
        self.first = False

    def undo(self):
        self.incoming = self.stage.stage_snapshot()
        self.stage.install_stage(self.previous)


class StageWindow(QMainWindow):
    other_windows = set()

    def __init__(self, render_python, codec):
        super().__init__()
        self.codec = codec
        self.render_python = render_python
        self.preferences = QSettings("BalloonBox", "Linux Static Stage")
        self.handle_mode = "move"
        self.local_handle_axes = self.preferences.value("local_handle_axes", False, type=bool)
        self.combined_handles = self.preferences.value("combined_handles", False, type=bool)
        self.navigation_profile = self.preferences.value("navigation_profile", "blender", type=str)
        self.side_button = self.preferences.value("side_button", "mouse4", type=str)
        self.custom_navigation = stored_custom(self.preferences)
        if self.navigation_profile not in NAVIGATION_PROFILES or (
                self.navigation_profile == "custom" and self.custom_navigation is None):
            self.navigation_profile = "blender"
        if self.side_button not in SIDE_CHOICES:
            self.side_button = "mouse4"
        self.objects, self.selection, self.camera = [], None, default_camera()
        self.material_preview = {}
        self.inspection_camera = self.composition_monitor = self.observation_pivot_m = None
        self.surface_anchor_target = None
        self.local_object_ids = None
        self.section = None
        self.rows, self.buffer, self.stderr = {}, b"", ""
        self.known_sources = {}
        self.verify_model_sources = False
        self.ready = self.in_flight = self.pending = False
        self.layout_revision = 0
        self.sent_revision = 0
        self.dirty = self.include_viewport_preview = False
        self.preview_after_save = {}
        self.close_after_preview = False
        self.saved_preview = None
        self.raster_document, self.last_raster_output = object(), None
        self.path = None
        self.saved_file = None
        self.last_frame = self.last_foreground = self.last_backdrop = self.last_backdrop_source = None
        self.last_foreground_pixmap = None
        self.readback_aligned = False
        self.presented_revision = None
        self.presented_clip_range = None
        self.sent_view = None
        self.viewport_picks, self.sent_pick = deque(), None
        self.pending_selection_save = self.pending_selection_remove = None
        self.presented_view = None
        self.clean_document = None
        self.transform_draft = None
        self.history = QUndoStack(self)
        self.surface_check = StageCheck(self, render_python)
        self.surface_badges = {}
        self.located_pair = self.check_return_view = None
        self.check_edit_pair = ()
        self.check_revealed_ids = frozenset()
        self.check_save_frame = None
        self.surface_follow_timer = QTimer(self, singleShot=True, interval=250)
        self.surface_follow_timer.timeout.connect(self.run_surface_follow)
        self.surface_focus = set()
        self.history_panel = StageHistory(self)
        self.lights = StageLights(self)
        self.background = StageBackground(self)
        self.photo_capture = StagePhotoCapture(self)
        self.lod = StageLOD(self, render_python)
        self.preview_pixels = PreviewPixels()
        self.import_batch = None
        self.folder_search = None
        self.psd = StagePSD(self)
        self.raster_export = StageRasterExport(self)
        self.resize(1080, 700)
        self.title()

        self.timer = QTimer(self, singleShot=True, interval=IDLE_RENDER_MS)
        self.timer.timeout.connect(self.render)
        self.viewport = StageViewport(self)
        self.surface_snap = SurfaceSnap(self)
        self.framing = StageFraming(self, render_python, scene_png_image)
        self.viewport.setText("拖入 GLB、glTF、VRM 或静态网格 USDZ 添加物体；拖入 .bbstage 或 .bbstagegz 打开场景。"
                              "\n原生 .bbproj 或 .bbprojgz 只读预览，不替换当前场景。")
        self.objects_list = StageObjectList()
        self.objects_list.setAcceptDrops(True)
        self.objects_list.viewport().setAcceptDrops(True)
        self.objects_list.setSelectionMode(QAbstractItemView.ExtendedSelection)
        self.objects_list.setToolTip("Ctrl 或 Shift 多选。可右键，或 Shift+F10／菜单键打开实际选区的导出菜单。Ctrl+方向键只移动列表焦点，"
                                     "空格选择焦点中的物体，Ctrl+空格增减焦点物体。普通位置、旋转和部件字段作用于主物体；整体平移可以移动全部所选。")
        self.objects_list.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.objects_list.setTextElideMode(Qt.ElideMiddle)
        self.objects_list.itemSelectionChanged.connect(self.select_rows)
        self.objects_list.setContextMenuPolicy(Qt.CustomContextMenu)
        self.objects_list.customContextMenuRequested.connect(self.object_menu)
        self.objects_list.keyboard_context_requested.connect(self.object_keyboard_menu)
        self.objects_list.clipboard_copy_requested.connect(self.copy_objects_to_clipboard)
        self.objects_list.clipboard_paste_requested.connect(self.paste_objects_from_clipboard)
        self.fields = {}
        form = QFormLayout()
        for key, caption, suffix, step in (("translationM", "位移", " mm", 5),
                                            ("rotationDegrees", "旋转", "°", 1)):
            for index, name in enumerate("XYZ"):
                field = StageTransformField(decimals=2, suffix=suffix)
                field.setAccessibleName(f"物体 {name} {caption}（{'毫米' if key == 'translationM' else '度'}）")
                field.setRange(-sys.float_info.max, sys.float_info.max)
                field.setFixedWidth(145)
                field.setSingleStep(step)
                field.setKeyboardTracking(False)
                field.valueChanged.connect(lambda value, k=key, i=index: self.transform(k, i, value))
                field.editingFinished.connect(self.finish_transform)
                self.fields[key, index] = field
                form.addRow(f"{name} {caption}", field)
        self.sections = QComboBox()
        self.section_choices = None
        self.sections.setAccessibleName("物体部件")
        self.sections.currentIndexChanged.connect(self.select_section)
        self.materials = QLabel("选择一个物体以查看原材质。")
        self.materials.setTextFormat(Qt.PlainText)
        self.materials.setWordWrap(True)
        self.materials.setMinimumHeight(self.materials.fontMetrics().lineSpacing() * 3)
        panel = QWidget()
        layout = QVBoxLayout(panel)
        layout.addLayout(form)
        self.resize_model = QPushButton("等比调整尺寸…")
        self.resize_model.setToolTip("以原模型大小为 100%。有启用锚点时保留锚点，否则保留物体中心。只改变静态摆位。")
        self.resize_model.clicked.connect(self.choose_object_scale)
        layout.addWidget(self.resize_model)
        self.group_translate = QPushButton("按数值整体平移所选…")
        self.group_translate.setToolTip("上面的位置是主选物体的绝对坐标。此按钮对整组选区施加同一 XYZ 偏移。")
        self.group_translate.hide()
        self.group_translate.clicked.connect(self.choose_group_translation)
        layout.addWidget(self.group_translate)
        layout.addWidget(self.sections)
        self.create_anchor = QPushButton("从真实气嘴创建锚点")
        self.create_anchor.clicked.connect(lambda: self.bind_anchor(at_mouth=True))
        layout.addWidget(self.create_anchor)
        self.center_anchor = QPushButton("从物体中心创建锚点")
        self.center_anchor.setToolTip("适用于普通道具。停用锚点后可单独拖动标记，再启用绑定到新位置。")
        self.center_anchor.clicked.connect(lambda: self.bind_anchor())
        layout.addWidget(self.center_anchor)
        self.surface_anchor = QPushButton("从可见表面点取锚点")
        self.surface_anchor.setCheckable(True)
        self.surface_anchor.setToolTip("在当前物体的可见原网格上点取；Esc 取消。")
        self.surface_anchor.toggled.connect(self.surface_anchor_mode)
        layout.addWidget(self.surface_anchor)
        self.enable_anchor = QCheckBox("启用锚点")
        self.enable_anchor.setToolTip("启用时拖动锚点会带动物体；停用时可单独摆放锚点")
        self.enable_anchor.toggled.connect(self.toggle_anchor)
        layout.addWidget(self.enable_anchor)
        self.anchor_position = QPushButton("精确设置锚点位置…")
        self.anchor_position.clicked.connect(self.choose_anchor_position)
        self.anchor_position.hide()
        layout.addWidget(self.anchor_position)
        self.anchor_rotation = QPushButton("绕启用的锚点旋转…")
        self.anchor_rotation.setToolTip("保留锚点在场景中的原位置；旋转和补偿位移一次撤回。普通旋转手柄不变。")
        self.anchor_rotation.clicked.connect(self.choose_anchor_rotation)
        self.anchor_rotation.hide()
        layout.addWidget(self.anchor_rotation)
        self.remove_anchor_button = QPushButton("移除锚点")
        self.remove_anchor_button.setToolTip("只移除当前物体的锚点，不改变物体摆位；可撤回。")
        self.remove_anchor_button.clicked.connect(self.remove_anchor)
        self.remove_anchor_button.hide()
        layout.addWidget(self.remove_anchor_button)
        self.expressions = StageExpressions(self)
        layout.addWidget(self.expressions)
        self.edit_pose = QPushButton("编辑人物局部骨姿…")
        self.edit_pose.clicked.connect(lambda: choose_local_pose(self))
        self.edit_pose.hide()
        layout.addWidget(self.edit_pose)
        self.bone_picker = BonePicker(self)
        layout.addWidget(self.bone_picker.button)
        layout.addWidget(self.bone_picker.region)
        self.freeze_motion = QPushButton("从 VRM 动作定格…")
        self.freeze_motion.clicked.connect(lambda: choose_motion_frame(self))
        self.freeze_motion.hide()
        layout.addWidget(self.freeze_motion)
        self.freeze_cast = QPushButton("同步定格所选 VRM…")
        self.freeze_cast.setToolTip("让所选的多位已载入 VRM 用同一动作、同一摄影时刻。"
                                   "保留各自原摆位和未被动作使用的状态。")
        self.freeze_cast.hide()
        self.freeze_cast.clicked.connect(lambda: choose_cast_motion(self))
        layout.addWidget(self.freeze_cast)
        self.gaze = QPushButton("定格眼睛视线…")
        self.gaze.hide()
        self.gaze.clicked.connect(lambda: choose_gaze(self))
        layout.addWidget(self.gaze)
        self.revisit_motion = QPushButton("重访已用动作…")
        self.revisit_motion.setToolTip("从原动作的已存时刻继续；动作文件失链时，场景仍保留当前定格。")
        self.revisit_motion.clicked.connect(lambda: choose_motion_frame(self, revisit=True))
        self.revisit_motion.hide()
        layout.addWidget(self.revisit_motion)
        self.save_pose = QPushButton("保存所选人物姿势与表情…")
        self.save_pose.setToolTip("保存当前可见的作者骨骼、网格表情和该演员的锚点；不包含发束物理或原模型。")
        self.save_pose.clicked.connect(self.choose_save_pose)
        layout.addWidget(self.save_pose)
        self.pose_library = QPushButton("人物姿势库…")
        self.pose_library.setToolTip("保存具名姿势，应用到当前人物；不修改原模型或其它演员。")
        self.pose_library.clicked.connect(lambda: open_pose_library(self))
        self.pose_library.hide()
        layout.addWidget(self.pose_library)
        layout.addWidget(self.materials)
        self.edit_material = QPushButton("编辑此物体的材质…")
        self.edit_material.hide()
        self.edit_material.clicked.connect(self.choose_material)
        layout.addWidget(self.edit_material)
        self.relink_button = QPushButton("重联原模型…")
        self.relink_button.clicked.connect(lambda: self.choose_relink())
        self.relink_button.hide()
        layout.addWidget(self.relink_button)
        self.relink_group = QPushButton()
        self.relink_group.setToolTip("只重联同一原件的失链实例；可用实例、位姿和锚点不变。")
        self.relink_group.clicked.connect(lambda: self.choose_relink(all_missing=True))
        self.relink_group.hide()
        layout.addWidget(self.relink_group)
        self.relink_batch = QPushButton("重联多个缺失原模型…")
        self.relink_batch.setToolTip("可一次选多个改名或迁址的原文件，按原件内容匹配；不替换可用模型。")
        self.relink_batch.clicked.connect(self.choose_relink_batch)
        self.relink_batch.hide()
        layout.addWidget(self.relink_batch)
        self.relink_folder = QPushButton("从文件夹查找缺失原模型…")
        self.relink_folder.setToolTip("在选定文件夹及其子文件夹内按原件内容查找，可一次撤回。")
        self.relink_folder.clicked.connect(self.choose_relink_folder)
        self.relink_folder.hide()
        layout.addWidget(self.relink_folder)
        layout.addStretch()
        self.toolbar = self.addToolBar("静态场景")
        self.toolbar.setObjectName("stageToolbar")
        self.toolbar.setMovable(False)
        new_scene = self.action("新建静态场景", self.new_scene, "Ctrl+N")
        new_scene.setToolTip("在独立窗口开始新场景；当前文件、未保存摆位和历史都保留。")
        self.action("打开场景…", self.choose_open, "Ctrl+O")
        self.reopen_action = self.action("重新打开最近使用的场景", self.reopen_recent_scene)
        self.refresh_recent_scene()
        self.reload_action = self.action("重新载入当前场景", self.reload_current, "Ctrl+R")
        self.reload_action.setToolTip("重新读取磁盘上的版本。未保存更改或可重做操作会先提示。")
        self.action("保存场景", self.request_current_save, "Ctrl+S")
        self.action("另存场景…", self.request_save_as, "Ctrl+Shift+S")
        backup = self.action("保存场景副本…", self.request_save_copy)
        backup.setToolTip("备份当前摆位和摄影设置，不切换正在编辑的场景或清除撤回。"
                          "外部模型仍引用原文件。")
        preview = self.action("只读项目预览", self.open_saved_preview)
        preview.setToolTip("读取磁盘上的已保存快照，不运行场景模型，不更改任何项目。")
        self.portable_action = self.action("导出可携场景…", self.choose_portable)
        self.portable_action.setToolTip("复制场景和原模型、原照片等素材，不切换当前场景。分享前请留意原片包含拍摄信息。")
        recover = self.action("从文件夹恢复场景原件…", self.choose_scene_resource_folder)
        recover.setToolTip("一次查找失链模型、原背景、深度修正和全景环境光。按原内容匹配，不覆盖当前可用资源。")
        self.portable_job = self.cancel_portable = None
        file_group_end = self.toolbar.addSeparator()
        self.cancel_import_button = QToolButton(self)
        self.cancel_import_button.setText("取消模型导入")
        self.cancel_import_button.setToolTip("当前原件读取结束后不再读取本批其余件，也不往场景添加任何件。")
        self.cancel_import_button.clicked.connect(self.cancel_model_import)
        self.statusBar().addPermanentWidget(self.cancel_import_button)
        self.undo_action = self.action("撤回", self.undo, "Ctrl+Z")
        self.redo_action = self.action("重做", self.redo)
        self.redo_action.setShortcuts(["Ctrl+Shift+Z", "Ctrl+Y"])
        self.history.canUndoChanged.connect(self.history_actions)
        self.history.canRedoChanged.connect(self.history_actions)
        self.history_actions()
        undo_group_end = self.toolbar.addSeparator()
        self.action("添加模型…", self.choose_asset)
        self.preset_shapes = QToolButton(self)
        self.preset_shapes.setText("预设物体")
        self.preset_shapes.setToolTip("添加原始 100 mm 的基本网格；可移动、旋转或按场景需要调整尺寸。")
        self.preset_shapes.setPopupMode(QToolButton.InstantPopup)
        geometry = QMenu(self.preset_shapes)
        for key, title in PRESETS.items():
            option = geometry.addAction(title + " · 100 mm")
            option.triggered.connect(lambda _, shape=key: self.insert_builtin_prop(shape))
        geometry.aboutToShow.connect(lambda: [action.setEnabled(self.import_batch is None) for action in geometry.actions()])
        self.preset_shapes.setMenu(geometry)
        self.toolbar.addWidget(self.preset_shapes)
        self.import_scenery = QAction("从场景导入物体与摆位…", self)
        self.import_scenery.triggered.connect(self.choose_scenery)
        self.import_scenery.setToolTip("可选一份或多份来源场景，一次加入其物体与摆位。也可按来源挑选部分。")
        self.scenery_button = QToolButton(self)
        self.scenery_button.setDefaultAction(self.import_scenery)
        self.scenery_button.setToolButtonStyle(Qt.ToolButtonTextOnly)
        self.scenery_button.setPopupMode(QToolButton.MenuButtonPopup)
        scenery_menu = QMenu(self.scenery_button)
        scenery_menu.addAction("从场景挑选部分物体…", lambda: self.choose_scenery(subset=True))
        scenery_menu.addAction("从场景联合复用…", lambda: choose_scene_reuse(self, object_name))
        clipboard_paste = scenery_menu.addAction("粘贴场景物体", lambda: self.paste_objects_from_clipboard())
        scenery_menu.aboutToShow.connect(lambda: clipboard_paste.setEnabled(
            self.import_batch is None and self.objects_list.has_copied_objects()))
        self.scenery_button.setMenu(scenery_menu)
        self.toolbar.addWidget(self.scenery_button)
        self.action("恢复 VRM 姿势与表情…", lambda: choose_group(self))
        self.duplicates = QAction("允许重复为独立实例", self, checkable=True)
        self.duplicates.setToolTip("默认同一份原模型只导入一次；勾选后可另加独立实例。")
        self.toolbar.addAction(self.duplicates)
        self.remove_action = self.action("移除所选物体", self.remove_selected)
        self.remove_action.setShortcut("Delete")
        self.remove_action.setShortcutContext(Qt.WidgetWithChildrenShortcut)
        self.remove_action.setAutoRepeat(False)  # A held key must not delete the next auto-selected object.
        self.objects_list.addAction(self.remove_action)
        self.viewport.addAction(self.remove_action)
        self.action("适合所有物体", self.fit, "F")
        self.setup_navigation_menu()
        self.selection_sets = SelectionSets(self)
        self.workspace = StageWorkspace(self, self.viewport, self.objects_list, panel, self.history_panel, self.lights, self.preferences)
        self.toolbar.insertWidget(file_group_end, self.workspace)
        self.toolbar.insertAction(undo_group_end, self.workspace.panel_actions[self.workspace.history])
        self.toolbar.insertAction(file_group_end, self.workspace.panel_actions[self.workspace.lights])
        self.setup_gizmo_menu(file_group_end)
        self.toolbar.insertWidget(file_group_end, self.framing)
        self.check_surfaces = QAction("检查相交", self)
        self.check_surfaces.setToolTip("检查当前静态摆位的对象表面，不阻止编辑或撤回")
        self.check_surfaces.triggered.connect(self.inspect_surfaces)
        self.toolbar.insertAction(file_group_end, self.check_surfaces)
        self.surface_follow = QAction("摆位后自动检查", self, checkable=True)
        self.surface_follow.setToolTip("打开或恢复场景后检查当前摆位，后续只检查刚移动或旋转的物体；不阻止编辑。")
        self.surface_follow.toggled.connect(self.toggle_surface_follow)
        self.toolbar.insertAction(file_group_end, self.surface_follow)
        self.check_enclosures = QAction("检查完全包覆", self)
        self.check_enclosures.setToolTip("仅诊断装入单一闭合网格，不推断气室或限制摆位")
        self.check_enclosures.triggered.connect(lambda: self.inspect_surfaces(enclosure=True))
        self.toolbar.insertAction(file_group_end, self.check_enclosures)
        self.check_status = QLabel("正在检查网格表面…")
        self.check_status.setFixedHeight(self.check_status.sizeHint().height())
        self.check_status.clear()
        self.statusBar().addPermanentWidget(self.check_status)
        self.check_locations = QToolButton(self)
        self.check_locations.setText("定位检查结果")
        self.check_locations.setFocusPolicy(Qt.StrongFocus)
        self.check_locations.setToolTip("Ctrl+Shift+L：打开检查结果。定位可查看实际交点，并临时显示该组隐藏物体；摄影不受影响。"
                                        "Ctrl+Shift+E 选择要编辑的物体；Esc 返回检查前视图。")
        self.check_locations.setPopupMode(QToolButton.InstantPopup)
        self.check_locations.setMenu(QMenu(self.check_locations))
        self.statusBar().addPermanentWidget(self.check_locations)
        self.check_locations.hide()
        self.open_check_results = self.check_shortcut("打开检查结果", "Ctrl+Shift+L", self.open_check_menu)
        self.edit_check_actor = self.check_shortcut("编辑这组物体", "Ctrl+Shift+E", self.choose_check_actor)
        self.check_pair_edit = QToolButton(self)
        self.check_pair_edit.setDefaultAction(self.edit_check_actor)
        self.check_pair_edit.setToolTip("Ctrl+Shift+E 可选择这组的另一物体。中性色边框只标识编辑对象，不是相交结论。")
        self.statusBar().addPermanentWidget(self.check_pair_edit)
        self.check_pair_edit.hide()
        self.background_warning = QLabel("⚠ 背景图未载入")
        self.background_warning.setFixedHeight(self.background_warning.sizeHint().height())
        self.background_warning.clear()
        self.background_warning.setMaximumWidth(290)
        self.statusBar().addPermanentWidget(self.background_warning)
        self.background_recover = QToolButton()
        self.background_recover.clicked.connect(self.background.recover)
        self.statusBar().addPermanentWidget(self.background_recover)
        self.background_recover.hide()
        self.background_original_depth = QToolButton(self)
        self.background_original_depth.setText("改用原深度")
        self.background_original_depth.setToolTip("取消关联当前修正，改用原照深度；不删除修正文件，可以撤回。")
        self.background_original_depth.clicked.connect(self.background.depth.unlink)
        self.statusBar().addPermanentWidget(self.background_original_depth)
        self.background_original_depth.hide()
        self.exit_local_view = QToolButton(self)
        self.exit_local_view.setText("局部视图 · 退出")
        self.exit_local_view.setToolTip("只影响编辑视口。场景、保存和成片保留全部模型。")
        self.exit_local_view.clicked.connect(self.toggle_local_view)
        self.statusBar().addPermanentWidget(self.exit_local_view)
        self.exit_local_view.hide()
        self.exit_inspection = QToolButton()
        self.exit_inspection.setText("正交摆位 · 返回摄影机位")
        self.exit_inspection.clicked.connect(self.leave_axis_view)
        self.statusBar().addPermanentWidget(self.exit_inspection)
        self.exit_inspection.hide()
        self.surface_check.changed.connect(self.refresh_surface_check)
        self.workspace.restore_recent()

        self.loader = QProcess(self)
        self.loader.readyReadStandardOutput.connect(self.read_result)
        self.loader.readyReadStandardError.connect(self.read_stderr)
        self.loader.errorOccurred.connect(lambda _: self.stage_renderer_stopped("无法启动 VTK EGL 渲染器。"))
        self.loader.finished.connect(lambda code, _: self.stage_renderer_stopped(
            "渲染器已停止。已保存的场景未改动。" if code else None))
        start_stage_renderer(self.loader, render_python, self.preview_pixels.file.name)
        self.refresh_list()
        self.statusBar().showMessage("独立 .bbstage · 米制静态摆位 · 不修改原模型")

        # Qt routes a filesystem drag to the nearest accepting widget. The
        # main window covers passive panels; Qt editors with their own drop
        # handlers (e.g. a number field's line edit) need the same file route.
        self.setAcceptDrops(True)
        QApplication.instance().installEventFilter(self)

    def eventFilter(self, receiver, event):
        kind = event.type()
        if (kind not in (QEvent.DragEnter, QEvent.DragMove, QEvent.Drop)
                or not isinstance(receiver, QWidget)):
            return super().eventFilter(receiver, event)
        root = receiver.window()
        if root is not self and (not isinstance(root, QDockWidget) or root.parentWidget() is not self):
            return super().eventFilter(receiver, event)
        mime = event.mimeData()
        if not mime.hasUrls():
            return super().eventFilter(receiver, event)
        paths = [Path(url.toLocalFile()) for url in mime.urls() if url.isLocalFile()]
        if not paths:
            return super().eventFilter(receiver, event)
        if len(paths) != len(mime.urls()) or not accepts_stage_inputs(paths) or not event.possibleActions() & Qt.CopyAction:
            if kind == QEvent.DragEnter:
                self.report("可将多份静态场景分别打开；仅一份场景可同带模型或姿势。"
                            "背景、深度修正、VRM 动作及原生项目只读预览请单独拖入。")
            event.ignore()
            return True  # Never paste a file URL in an editing field.
        event.setDropAction(Qt.CopyAction)
        event.accept()
        if kind == QEvent.Drop:
            # Complete the native drop before showing a replacement or actor
            # chooser; dialogs keep their normal local drag behaviour.
            target = self.missing_model_drop_target(receiver, event, paths)
            if target is None:
                QTimer.singleShot(0, lambda: self.open_inputs(paths, from_drop=True))
            else:
                QTimer.singleShot(0, lambda: self.relink_dropped_model(target, paths[0]))
        return True

    def is_missing_model(self, item):
        return bool(self.rows.get(item["id"], {}).get("error") or not Path(item["asset"]).is_file())

    def missing_model_drop_target(self, receiver, event, paths):
        viewport = self.objects_list.viewport()
        if (receiver not in (self.objects_list, viewport) or len(paths) != 1
                or stage_input_kind(paths[0]) != "model"):
            return None
        point = event.pos() if receiver is viewport else viewport.mapFrom(receiver, event.pos())
        row = self.objects_list.itemAt(point)
        if row is not None:
            identity = row.data(Qt.UserRole)
            return next((item for item in self.objects if item["id"] == identity and self.is_missing_model(item)), None)
        return None

    def relink_dropped_model(self, target, source):
        if self.import_batch is not None:
            self.report("当前正在读取另一批原件，完成后可继续重联。")
            return
        if not any(item is target for item in self.objects) or not self.is_missing_model(target):
            self.report("该物体的原件位置已变化，没有重联。")
            return
        identity = self.expected_source(target)
        if not identity:
            self.report("旧档没有原件指纹，不能用拖入的模型猜测替换。")
            return
        self.relink_from_path(identity, [target["id"]], source)

    def setup_gizmo_menu(self, before):
        button = QToolButton(self)
        button.setText("操作手柄")
        button.setToolButtonStyle(Qt.ToolButtonTextOnly)
        button.setPopupMode(QToolButton.InstantPopup)
        button.setToolTip("左键拖手柄摆位；多选共用同一中心，检查器仍编辑主选。视角继续用原导航键位。")
        menu = QMenu(button)
        modes = QActionGroup(menu)
        for key, label in (("move", "移动手柄"), ("rotate", "旋转手柄")):
            action = menu.addAction(label)
            action.setCheckable(True)
            action.setChecked(key == self.handle_mode)
            action.triggered.connect(lambda _, mode=key: self.set_handle_mode(mode))
            modes.addAction(action)
        menu.addSeparator()
        combine = menu.addAction("同时显示移动和旋转手柄")
        combine.setCheckable(True)
        combine.setChecked(self.combined_handles)
        modes.setEnabled(not self.combined_handles)
        combine.toggled.connect(lambda checked: modes.setEnabled(not checked))
        combine.toggled.connect(self.set_combined_handles)
        menu.addSeparator()
        self.local_axes_action = menu.addAction("使用物体局部轴")
        self.local_axes_action.setCheckable(True)
        self.local_axes_action.setChecked(self.local_handle_axes)
        self.local_axes_action.setToolTip("移动和旋转手柄跟随主选物体的真实姿态。多选作为一组；检查器的数值坐标不变。")
        self.local_axes_action.toggled.connect(self.set_local_handle_axes)
        menu.addSeparator()
        menu.addAction("视口平面移动（G）", lambda: self.viewport.begin_placement(from_menu=True))
        menu.addAction("视口旋转摆位（R）", lambda: self.viewport.begin_placement(from_menu=True, rotate=True))
        menu.addAction(self.surface_snap.action)
        button.setMenu(menu)
        self.toolbar.insertWidget(before, button)
        self.gizmo_button = button

    def add_png_compression_menu(self, parent):
        menu = parent.addMenu("PNG 压缩（无损）")
        group = QActionGroup(menu)
        actions = {}
        for key, (label, _) in PNG_COMPRESSION.items():
            action = menu.addAction(label)
            action.setCheckable(True)
            action.triggered.connect(lambda _, setting=key: self.preferences.setValue(PNG_COMPRESSION_KEY, setting))
            group.addAction(action)
            actions[key] = action
        menu.aboutToShow.connect(lambda: actions[self.png_compression()].setChecked(True))

    def png_compression(self):
        value = self.preferences.value(PNG_COMPRESSION_KEY, "balanced", type=str)
        return value if value in PNG_COMPRESSION else "balanced"

    def set_handle_mode(self, mode):
        self.viewport.finish_handle()
        self.handle_mode = mode
        self.viewport.update()

    def set_local_handle_axes(self, enabled):
        self.viewport.finish_handle()
        self.local_handle_axes = enabled
        self.preferences.setValue("local_handle_axes", enabled)
        self.preferences.sync()
        self.viewport.update()

    def set_combined_handles(self, enabled):
        self.viewport.finish_handle()
        self.combined_handles = enabled
        self.preferences.setValue("combined_handles", enabled)
        self.preferences.sync()
        self.viewport.update()

    def setup_navigation_menu(self):
        menu = QMenu(self)
        self.frame_selected_action = menu.addAction("聚焦所选物体（小数点）", self.fit_selected)
        menu.aboutToShow.connect(self.describe_frame_selected)
        self.background.picture_changed.connect(self.describe_frame_selected)
        self.local_view = menu.addAction("仅查看所选（/）", self.toggle_local_view)
        self.local_view.setCheckable(True)
        self.local_view.setToolTip("只在编辑视口临时隔离所选物体，不改机位、存档或成片。")
        menu.aboutToShow.connect(
            lambda: self.local_view.setEnabled(self.local_object_ids is not None or bool(self.selected_ids())))
        menu.addSeparator()
        split = menu.addAction("独立摆位并监看摄影机位…", self.begin_composition_monitor)
        split.setToolTip("在主视口独立环绕、缩放及摆位；浮窗继续显示真实摄影机位和画幅。")
        axes = menu.addMenu("正交摆位视图")
        axes.setToolTipsVisible(True)
        for (key, opposite), (label, angles) in AXIS_VIEWS.items():
            action = axes.addAction(label)
            action.setToolTip("临时查看和摆位，不会更改保存的摄影机位或成片。"
                              f"聚焦视口时：{'Ctrl+' if opposite else ''}小键盘 {key - Qt.Key_0}")
            action.triggered.connect(lambda _, title=label, value=angles: self.choose_axis_view(title, value))
        axes.addSeparator()
        self.exit_axis_action = axes.addAction("返回摄影机位", self.leave_axis_view)
        self.exit_axis_action.setEnabled(False)
        profiles = menu.addMenu("操作方式")
        self.navigation_actions = self.navigation_choices(profiles, "navigation_profile", NAVIGATION_PROFILES)
        self.navigation_actions["custom"].setEnabled(self.custom_navigation is not None)
        profiles.addSeparator()
        profiles.addAction("自定义手势…", self.edit_navigation)
        self.navigation_choices(menu.addMenu("预设的中键备用侧键"), "side_button", SIDE_CHOICES)
        keyboard = menu.addMenu("键盘（聚焦视口时）")
        for hint in KEY_HINTS:
            keyboard.addAction(hint).setEnabled(False)
        self.navigation_button = QToolButton()
        self.navigation_button.setText("视角导航")
        self.navigation_button.setPopupMode(QToolButton.InstantPopup)
        self.navigation_button.setMenu(menu)
        self.toolbar.addWidget(self.navigation_button)
        self.update_navigation_hint()

    def navigation_choices(self, menu, preference, options):
        choices = QActionGroup(menu)
        actions = {}
        for key, label in options.items():
            action = menu.addAction(label)
            action.setCheckable(True)
            action.setChecked(getattr(self, preference) == key)
            choices.addAction(action)
            actions[key] = action
            action.triggered.connect(lambda _, value=key: self.set_navigation_option(preference, value))
        return actions

    def mouse_navigation(self):
        return (self.custom_navigation if self.navigation_profile == "custom"
                else preset(self.navigation_profile, self.side_button))

    def edit_navigation(self):
        dialog = MouseNavigationDialog(self, self.mouse_navigation(), NAVIGATION_PROFILES[self.navigation_profile])
        if not dialog.exec():
            return
        self.custom_navigation = dialog.bindings()
        self.preferences.setValue("navigation_custom", json.dumps(self.custom_navigation))
        self.navigation_actions["custom"].setEnabled(True)
        self.navigation_actions["custom"].setChecked(True)
        self.set_navigation_option("navigation_profile", "custom")

    def set_navigation_option(self, preference, value):
        setattr(self, preference, value)
        self.preferences.setValue(preference, value)
        self.preferences.sync()
        self.viewport.end_navigation()
        self.update_navigation_hint()

    def update_navigation_hint(self):
        hint = navigation_summary(self.mouse_navigation())
        self.navigation_button.setToolTip(hint + "\n左键选择物体；Ctrl+左键增减选区。"
                                              + "\n右键原网格可对选区或命中物体操作，也可设置临时观察中心。"
                                              + "\n聚焦视口后：" + " · ".join(KEY_HINTS))

    def action(self, name, slot, shortcut=None):
        action = QAction(name, self)
        if shortcut:
            action.setShortcut(shortcut)
        action.triggered.connect(slot)
        self.toolbar.addAction(action)
        return action

    def changeEvent(self, event):
        super().changeEvent(event)
        if event.type() == QEvent.ActivationChange and self.isActiveWindow() and hasattr(self, "reopen_action"):
            self.remember_active_scene()

    def refresh_recent_scene(self):
        path = self.preferences.value(RECENT_SCENE_KEY, "", type=str)
        self.reopen_action.setEnabled(bool(path))
        hint = "重新打开项目已保存的摆位、机位和分栏。不替换其他场景。"
        self.reopen_action.setToolTip(f"{hint}\n{path}" if path else hint)

    def remember_active_scene(self):
        if self.path is not None and self.isActiveWindow():
            path = str(self.path.absolute())
            if self.preferences.value(RECENT_SCENE_KEY, "", type=str) != path:
                self.preferences.setValue(RECENT_SCENE_KEY, path)
                self.preferences.sync()
        self.refresh_recent_scene()

    def reopen_recent_scene(self):
        path = self.preferences.value(RECENT_SCENE_KEY, "", type=str)
        if not path:
            return
        source = Path(path)
        if not source.is_file():
            if not self.activate_open_scene(source):
                self.report(f"最近使用的场景已不在原位置：{source}。请用「打开场景」选择现在的位置。")
            return
        self.open_independent_scenes([source])

    def title(self):
        filename = self.path.name if self.path else "未命名场景"
        self.setWindowTitle(f"{filename}{' *' if self.dirty else ''} · BalloonBox 静态摆位")

    def report(self, text):
        self.statusBar().setToolTip(text)
        self.statusBar().showMessage(text)

    def reset_raster_document(self, last_path):
        self.raster_document = object()
        self.set_last_raster_output(last_path)

    def set_last_raster_output(self, path):
        self.last_raster_output = path
        action = self.framing.recent_raster_output
        action.setEnabled(path is not None)
        action.setText("最近普通成片：" + path.name.replace("&", "&&") if path else "最近普通成片")
        action.setToolTip(str(path) if path else "本次打开后还没有成功导出的普通图片。")

    def remember_raster_output(self, document, path):
        if document is self.raster_document:
            self.set_last_raster_output(path.absolute())

    def reveal_last_raster_output(self):
        path = self.last_raster_output
        if path is None:
            return
        if not path.is_file():
            self.report(f"最近普通成片已移动或删除：{path}")
        elif QDesktopServices.openUrl(QUrl.fromLocalFile(str(path.parent))):
            self.report(f"最近普通成片：{path}")
        else:
            self.report(f"无法打开文件夹；最近普通成片：{path}")

    def changed(self):
        # New editing means a previous request to close no longer applies.
        self.close_after_preview = False
        # The primary selection is saved for inspection, like the rest of the
        # working selection. Picking a different object alone is not a scene edit.
        self.dirty = self.clean_document is None or self.document() != {
            **self.clean_document, "selection": self.selection}
        self.title()
        self.update_composition_monitor()
        self.photo_capture.cancel_if_context_changed()
        self.photo_capture.update_monitor()

    def relink_directory(self, asset, fallback_asset=None):
        # If the original folder moved, start at the current scene rather than
        # Qt's last used or working directory. Photos may supply a nearby fallback.
        for path in (asset, self.path, fallback_asset):
            if path is not None and (parent := Path(path).parent).is_dir():
                return str(parent)
        return ""

    def expected_source(self, item):
        return item.get("sourceSHA256") or self.known_sources.get((item["id"], item["asset"]))

    def with_source_identity(self, item):
        identity = self.expected_source(item)
        return {**item, "sourceSHA256": identity} if identity else item

    def document(self, *, include_identities=False):
        objects = [self.with_source_identity(item) for item in self.objects] if include_identities else self.objects
        layout = self.workspace.project_layout_data()
        edit_view = self.workspace.project_editing_view
        return {"format": FORMAT, "objects": objects, "selection": self.selection, "camera": self.camera,
                "lights": self.lights.lights, "lightSelection": self.lights.selection,
                **({"selectionSets": self.selection_sets.items} if self.selection_sets.items else {}),
                **({"studioLights": False} if not self.lights.studio_enabled else {}),
                **({"environmentLight": self.lights.environment.value} if self.lights.environment.value else {}),
                "background": self.background.reference,
                **({"hdrPreviewEnabled": False} if not self.background.hdr.enabled else {}),
                **({"workspaceLayout": layout} if layout is not None else {}),
                **({"projectEditingView": edit_view} if edit_view is not None else {}),
                **({"includeViewportPreview": True} if self.include_viewport_preview else {}),
                "framePixels": list(self.framing.target) if self.framing.target is not None else None,
                **({"cameraBookmarks": self.framing.camera_bookmarks.items} if self.framing.camera_bookmarks.items else {})}

    def saved_working_selection(self):
        # Capture inspection state on Save without making selection a scene edit.
        selected = self.selected_ids()
        return {"selectedObjectIds": [item["id"] for item in self.objects if item["id"] in selected],
                **({"selectedPart": self.section} if self.selection and self.section is not None else {})}

    def object_state(self):
        return deepcopy((self.objects, self.selection))

    def apply_objects(self, state, previous, *, selected_ids=None, restore_part=None):
        previous_selection, previous_part = self.selection, self.section
        self.objects, self.selection = deepcopy(state)
        if (self.local_object_ids is not None and
                (self.selection is not None and self.selection not in self.local_object_ids
                 or not any(item["id"] in self.local_object_ids for item in self.objects))):
            self.set_local_view(None)
        selection_changed = previous_selection != self.selection
        visibility_changed = self.visibility_scope(previous) != self.visibility_scope(self.objects)
        if visibility_changed:
            self.surface_snap.cancel()
            self.discard_viewport_picks()
        if restore_part is not None:
            # Object history restores the inspection of its original primary.
            self.section = restore_part
        elif selection_changed:
            self.section = None
        needs_native_frame = (selection_changed or previous_part != self.section or visibility_changed or
                              self.render_objects(previous) != self.render_objects(self.objects))
        if needs_native_frame:
            self.layout_revision += 1
        self.changed()
        self.refresh_list(preserve_selection=not selection_changed, selected_ids=selected_ids)
        if needs_native_frame:
            # Import/relink and document history install exact asset identities here.
            self.lod.request_missing(early_selection=True)
            self.render_soon()
        else:
            # Static anchors and display names do not change the native scene.
            self.viewport.update()
        if self.surface_follow.isChecked():
            before = {key: rest for key, *rest in StageCheck.pose(previous)}
            self.queue_surface_follow({key for key, *rest in StageCheck.pose(self.objects) if before.get(key) != rest})

    def record(self, title, before, after, *, selections=None, already_applied=False, restore_part=None):
        if before != after:
            # Ordinary edits change no selection. Keep the whole working group
            # with the edit, not just its primary; selection itself is not history.
            if selections is None:
                picked = self.selected_ids()
                selections = (picked, picked)
            self.history.push(ObjectEdit(self, title, before, after, selections, already_applied=already_applied,
                                         restore_part=restore_part))
        self.history_actions()

    def history_actions(self):
        importing = self.import_batch is not None
        self.cancel_import_button.setVisible(importing and "modelItems" in self.import_batch)
        self.reload_action.setEnabled(self.path is not None and not importing)
        self.history_panel.setEnabled(not importing)
        editing = (self.transform_draft is not None or self.viewport.navigation_before is not None
                   or self.viewport.wheel_before is not None or self.viewport.keyboard_camera.before is not None
                   or self.viewport.light_placement.drag is not None
                   or self.viewport.anchor_drag is not None
                   or bool(self.viewport.group_gesture and self.viewport.group_gesture.active)
                   or bool(self.viewport.placement and self.viewport.placement.active))
        self.undo_action.setEnabled(not importing and (editing or self.history.canUndo()))
        self.redo_action.setEnabled(not importing and not editing and self.history.canRedo())
        self.undo_action.setToolTip(f"撤回{self.history.undoText()}" if self.history.undoText() else "撤回")
        self.redo_action.setToolTip(f"重做{self.history.redoText()}" if self.history.redoText() else "重做")

    def focused_transform(self):
        focused = self.focusWidget()
        return next((field for field in self.fields.values()
                     if focused is not None and (focused is field or field.isAncestorOf(focused))), None)

    def flush_transform(self):
        field = self.focused_transform()
        if field is not None and not field.hold_draft:
            field.interpretText()
        self.finish_transform()

    def finish_scene_edits(self):
        # Commit what is already visible before testing dirty state or
        # serializing the scene. A point-light drag lives outside document().
        self.viewport.light_placement.finish()
        self.viewport.finish_handle()
        self.viewport.finish_anchor()
        self.viewport.finish_camera()
        self.flush_transform()

    def undo(self):
        if self.import_batch is None:
            if self.viewport.anchor_drag is not None:
                # Undo an unconfirmed anchor drag without truncating Redo or
                # walking back the previous edit when the marker hasn't moved.
                self.viewport.cancel_object_drag()
                return
            self.finish_scene_edits()
            self.history.undo()

    def redo(self):
        if self.import_batch is None:
            self.finish_scene_edits()
            self.history.redo()

    def selected_object(self):
        return next((item for item in self.objects if item["id"] == self.selection), None)

    def anchor_subject(self):
        item = self.selected_object()
        proxy = self.rows.get(self.selection, {}).get("proxy") if self.import_batch is None else None
        return item, proxy

    def record_anchor_edit(self, title, before):
        picked = self.selected_ids()
        self.record(title, before, self.object_state(), selections=(picked, picked))

    def bind_anchor(self, *, at_mouth=False):
        self.flush_transform()
        item, proxy = self.anchor_subject()
        if not item or item.get("anchor") or not proxy:
            return
        if at_mouth and not proxy.get("mouth"):
            return
        point = proxy["mouth"][0] if at_mouth else proxy["pivot"]
        title = "从真实气嘴创建锚点" if at_mouth else "从物体中心创建锚点"
        before = self.object_state()
        item["anchor"] = {"enabled": True, "pointM": list(point)}
        self.record_anchor_edit(title, before)

    @staticmethod
    def surface_anchor_subject(item):
        if item is not None:
            return item["id"], (item.get("anchor") or {}).get("enabled")

    def surface_anchor_mode(self, enabled):
        if enabled:
            self.surface_snap.cancel()
        self.discard_viewport_picks()
        subject = self.surface_anchor_subject(self.selected_object()) if enabled else None
        self.surface_anchor_target = subject
        if subject is None:
            self.viewport.unsetCursor()
            return
        self.viewport.setFocus(Qt.ShortcutFocusReason)
        self.viewport.setCursor(Qt.CrossCursor)
        bound = subject[1]
        if bound is None:
            self.report("在当前物体的可见表面点取锚点，按 Esc 退出。")
        else:
            operation = "会同时移动物体" if bound else "只移动停用锚点"
            self.report(f"点击可见原网格，{operation}；按 Esc 退出。")

    def apply_surface_anchor(self, target, result):
        item, proxy = self.anchor_subject()
        if self.surface_anchor_target != target or self.surface_anchor_subject(item) != target or not proxy:
            return
        subject, bound = target
        if bound is None:
            point = result.get("pickedSurface")
            if result.get("pickedObject") != subject or point is None:
                self.report("未命中当前物体的可见原网格；请选择未被遮挡的表面。")
                return
        else:
            point = result.get("pickedWorldM")
            if point is None:
                self.report("未命中可见原网格；锚点和物体未移动。")
                return
        self.surface_anchor.setChecked(False)
        before = self.object_state()
        if bound is None:
            item["anchor"] = {"enabled": True, "pointM": point}
            title = "从可见表面创建锚点"
        elif bound:
            origin = stage_anchor.world_point(item, proxy["pivot"])
            stage_anchor.translate_anchor(item, [value - old for value, old in zip(point, origin)])
            title = "把启用的锚点与物体移到表面"
        else:
            item["anchor"]["pointM"] = point
            title = "只把停用锚点移到表面"
        self.record_anchor_edit(title, before)
        self.report(f"已{title}；可一次撤回。")

    def toggle_anchor(self, enabled):
        self.viewport.finish_anchor()
        self.flush_transform()
        item, proxy = self.anchor_subject()
        if item and proxy and item.get("anchor") and item["anchor"]["enabled"] != enabled:
            before = self.object_state()
            stage_anchor.set_enabled(item, proxy["pivot"], enabled)
            self.record_anchor_edit("启用锚点" if enabled else "停用锚点", before)

    def choose_anchor_position(self):
        self.viewport.finish_anchor()
        self.flush_transform()
        item, proxy = self.anchor_subject()
        if not item or not proxy or not item.get("anchor"):
            return
        dialog = stage_anchor.AnchorPositionDialog(
            self, stage_anchor.world_point(item, proxy["pivot"]), item["anchor"]["enabled"])
        if not dialog.exec():
            return
        delta = dialog.offset()
        if any(delta):
            before = self.object_state()
            stage_anchor.translate_anchor(item, delta)
            self.record_anchor_edit("精确设置锚点位置", before)

    def choose_anchor_rotation(self):
        self.finish_for_view_change()
        item, proxy = self.anchor_subject()
        if (item is None or proxy is None or len(self.selected_ids()) != 1
                or not item.get("anchor", {}).get("enabled")):
            return
        dialog = stage_anchor.AnchorRotationDialog(self, item["rotationDegrees"])
        if not dialog.exec() or (degrees := dialog.degrees()) == item["rotationDegrees"]:
            return
        before = self.object_state()
        objects, primary = deepcopy(before)
        subject = next(row for row in objects if row["id"] == primary)
        stage_anchor.rotate_about_bound_anchor(subject, proxy["pivot"], degrees)
        self.record("绕启用的锚点旋转", before, (objects, primary))

    def remove_anchor(self):
        if self.import_batch is not None:
            return
        self.viewport.finish_anchor()
        self.flush_transform()
        item = self.selected_object()
        if item and item.get("anchor"):
            before = self.object_state()
            del item["anchor"]
            self.record_anchor_edit("移除锚点", before)

    def drag_anchor(self, dx, dy):
        item, proxy = self.anchor_subject()
        if not (dx or dy) or not item or not proxy or not item.get("anchor"):
            return
        size = self.viewport.frame_rect()
        camera = self.editing_camera
        if size.isEmpty() or camera["focusM"] is None or camera["fitSpanM"] is None:
            return
        delta = screen_translation(camera, size.width(), size.height(), dx, dy,
                                   world=stage_anchor.world_point(item, proxy["pivot"]))
        stage_anchor.translate_anchor(item, delta)
        self.changed()
        if item["anchor"]["enabled"]:
            self.render_soon()
        else:
            self.viewport.update()  # Detached movement does not change the native scene.

    def selected_ids(self):
        return {row.data(Qt.UserRole) for row in self.objects_list.selectedItems()}

    @property
    def editing_camera(self):
        return self.inspection_camera if self.inspection_camera is not None else self.camera

    def install_inspection_camera(self, camera, *, observation_pivot=None):
        self.inspection_camera, self.observation_pivot_m = camera, observation_pivot
        self.refresh_inspection_controls()
        self.discard_viewport_picks()
        self.layout_revision += 1

    def refresh_inspection_controls(self):
        self.exit_axis_action.setEnabled(self.inspection_camera is not None)
        returning = self.check_return_view is not None
        self.exit_axis_action.setText("返回检查前视图" if returning else "返回摄影机位")
        label = ("检查视角 · 返回原视图" if returning else
                 ("表面环绕" if self.observation_pivot_m is not None else
                  "独立摆位" if self.composition_monitor is not None else "正交摆位") + " · 返回摄影机位")
        self.exit_inspection.setText(label)
        self.exit_inspection.setVisible(self.inspection_camera is not None)

    def finish_for_view_change(self):
        self.viewport.light_placement.finish()
        self.viewport.finish_handle()
        self.viewport.finish_anchor()
        self.viewport.finish_camera()
        self.flush_transform()

    def camera_drag_frame(self):
        if self.last_frame is None or not self.readback_aligned or self.presented_revision != self.layout_revision:
            return None
        if self.presented_view != self.view_request(editor=True):
            return None
        # Qt images share their current pixels until written, so this holds
        # just one real initial frame without a copy or a second readback.
        return CameraDragFrame(self.presented_view, QImage(self.last_frame),
                               QImage(self.last_foreground) if self.last_foreground is not None else None,
                               self.last_backdrop, self.last_backdrop_source, self.saved_preview_backdrop())

    def restore_canceled_camera_drag(self, camera, frame):
        if self.inspection_camera is not None:
            self.install_inspection_camera(camera, observation_pivot=self.observation_pivot_m)
        else:
            self.camera = camera
            self.discard_viewport_picks()
            self.layout_revision += 1
            self.changed()
        if (frame is not None and frame.view == self.view_request(editor=True)
                and frame.source_key == self.saved_preview_backdrop()):
            self.last_frame, self.last_foreground = frame.composed, frame.foreground
            self.last_backdrop, self.last_backdrop_source = frame.backdrop, frame.plate
            self.last_foreground_pixmap = None
            self.presented_view, self.presented_revision = frame.view, self.layout_revision
            # The renderer may still be on the canceled angle. The restored
            # Qt frame isn't a valid base for a partial native readback.
            self.readback_aligned = False
        self.render_soon(direct_camera=True)

    def choose_axis_view(self, label, angles):
        self.finish_for_view_change()
        source = self.editing_camera
        target = {**source, "angles": list(angles), "focalLengthMM": None, "exifPhotoPixels": None}
        target.pop("rollDegrees", None)
        # Detached placement can also have a perspective camera. Match its
        # focus-plane scale only when switching projection, not between axes.
        if source.get("focalLengthMM") is not None and source.get("fitSpanM"):
            width, height = self.framing.resolution(editor=True)
            target["zoom"] *= parallel_scale(target, width, height) / vertical_half_span(source, width, height)
        if self.inspection_camera != target:
            self.install_inspection_camera(target)
            self.report(f"{label} · 正交摆位。Esc 返回摄影机位；不会改变成片。")
            self.render_soon(direct_camera=True)

    def update_composition_monitor(self):
        if self.composition_monitor is not None:
            self.composition_monitor.scene_changed()

    def begin_composition_monitor(self):
        if self.composition_monitor is not None:
            self.composition_monitor.raise_()
            return
        if self.import_batch is not None or self.camera.get("focusM") is None or not self.camera.get("fitSpanM"):
            self.report("等当前场景完成取景后，即可打开摄影构图监看。")
            return
        self.finish_for_view_change()
        self.open_composition_monitor(deepcopy(self.editing_camera), self.framing.target,
                                      observation_pivot=self.observation_pivot_m)
        self.report("正在独立摆位：环绕或推拉只改变主视口。Esc 返回摄影机位。")

    def open_composition_monitor(self, edit_camera, editor_frame_target, *, geometry=None, focus_guide=False,
                                 observation_pivot=None):
        monitor = self.composition_monitor = CompositionMonitor(self, editor_frame_target)
        monitor.addAction(self.workspace.quick_layout_action)
        monitor.finished.connect(self.composition_monitor_closed)
        if self.inspection_camera == edit_camera and self.observation_pivot_m == observation_pivot:
            # Opening the second camera does not invalidate the existing
            # main-viewport frame or its native picking coordinates.
            self.refresh_inspection_controls()
        else:
            self.install_inspection_camera(edit_camera, observation_pivot=observation_pivot)
        if geometry is not None:
            monitor.restoreGeometry(geometry)
        monitor.focus_switch.setChecked(focus_guide)
        monitor.show()
        self.update_composition_monitor()
        self.viewport.setFocus()

    def temporary_view_state(self):
        # A diagnostic view is transient; preserve the edit view it would
        # return to, not the camera framing a stale collision result.
        camera, local, pivot = self.check_return_view or (
            self.inspection_camera, self.local_object_ids, self.observation_pivot_m)
        if camera is not None or local is not None:
            monitor = self.composition_monitor
            return TemporaryStageView(deepcopy(camera),
                                      monitor.saveGeometry() if monitor is not None else None,
                                      bool(monitor and monitor.focus_switch.isChecked()),
                                      tuple(pivot) if pivot is not None else None,
                                      frozenset(local) if local is not None else None,
                                      monitor.editor_frame_target if monitor is not None else None)

    def restore_temporary_view(self, snapshot):
        if snapshot is not None:
            if snapshot.local_object_ids is not None:
                self.set_local_view(set(snapshot.local_object_ids))
            if snapshot.camera is None:
                return
            camera = deepcopy(snapshot.camera)
            if snapshot.monitor_geometry is None:
                self.install_inspection_camera(camera, observation_pivot=snapshot.observation_pivot)
            else:
                self.open_composition_monitor(camera, snapshot.editor_frame_target, geometry=snapshot.monitor_geometry,
                                              focus_guide=snapshot.focus_guide,
                                              observation_pivot=snapshot.observation_pivot)

    def restore_project_editing_view(self, state):
        if self.check_return_view is not None:
            # Explicit recall replaces the diagnostic camera. Keep its
            # pre-check isolation, but don't let Esc revive the older camera.
            self.leave_check_focus()
        camera = deepcopy(state["camera"])
        monitor = self.composition_monitor
        if state["showMonitor"]:
            if monitor is None:
                self.open_composition_monitor(camera, self.framing.target, focus_guide=state["focusGuide"])
            else:
                self.install_inspection_camera(camera)
                monitor.focus_switch.setChecked(state["focusGuide"])
                self.update_composition_monitor()
        else:
            self.close_composition_monitor()
            self.install_inspection_camera(camera)
        self.render_soon(direct_camera=True)

    def close_composition_monitor(self):
        monitor, self.composition_monitor = self.composition_monitor, None
        if monitor is not None:
            monitor.close()

    def composition_monitor_closed(self):
        if self.composition_monitor is not None:
            self.composition_monitor = None
            if self.check_return_view is not None:
                self.check_return_view = None, self.check_return_view[1], None
                self.discard_viewport_picks()
                self.layout_revision += 1
                self.render_soon(direct_camera=True)
            else:
                self.leave_axis_view()

    def leave_check_focus(self):
        camera, local, pivot = self.check_return_view
        self.check_return_view = self.located_pair = None
        self.check_revealed_ids = frozenset()
        self.check_save_frame = None
        self.set_check_edit_pair(())
        self.set_local_view((local & {item["id"] for item in self.objects} or None) if local else None)
        self.refresh_list()
        return camera, pivot

    def leave_axis_view(self):
        if self.check_return_view is not None:
            self.finish_for_view_change()
            camera, pivot = self.leave_check_focus()
            self.install_inspection_camera(camera, observation_pivot=pivot)
            self.report("已返回检查前视图，摆位保留。")
            self.render_soon(direct_camera=True)
            return True
        if self.inspection_camera is None:
            return False
        self.finish_for_view_change()
        self.close_composition_monitor()
        self.install_inspection_camera(None)
        self.report("已返回摄影机位，场景摆位保留。")
        self.render_soon(direct_camera=True)
        return True

    def set_local_view(self, object_ids):
        if self.local_object_ids == object_ids:
            return
        self.surface_snap.cancel()
        self.local_object_ids = object_ids
        self.local_view.setChecked(object_ids is not None)
        self.exit_local_view.setVisible(object_ids is not None)
        self.discard_viewport_picks()
        self.layout_revision += 1

    def toggle_local_view(self):
        if self.local_object_ids is None:
            targets = self.selected_ids()
            if not targets:
                self.local_view.setChecked(False)
                self.report("先从场景选取要单独查看的物体。")
                return
        else:
            targets = None
        self.viewport.finish_camera()
        self.viewport.finish_anchor()
        self.viewport.finish_handle()
        self.flush_transform()
        self.set_local_view(targets)
        self.refresh_list()
        self.report("局部视图：仅显示所选。按 / 或点「退出」查看全场。" if targets else "已恢复全场视图。")
        self.render_soon(direct_camera=True)

    def object_badges(self):
        check = self.surface_check
        badges = {key: ("? ", "这对物体包覆未判：不能确认单一闭合边界或内外关系")
                  for pair in check.unresolved for key in pair}
        if check.enclosures:
            names = {item["id"]: object_name(item) for item in self.objects}
            enclosed_by = defaultdict(list)
            for item in check.enclosures:
                enclosed_by[item["inside"]].append(names.get(item["outer"], ""))
            for key, parents in enclosed_by.items():
                badges[key] = ("⊂ ", f"被 {'、'.join(parents)} 的闭合网格包覆；仅作静态诊断")
        badges.update((key, ("⚠ ", "与其他物体的网格表面相交")) for key in check.hits)
        return badges

    def update_object_label(self, row, item, badge):
        key = item["id"]
        error = self.rows.get(key, {}).get("error")
        prefix, note = badge or ("", error or item["asset"])
        if item.get("hidden"):
            prefix = "◌ " + prefix
            note += "\n已隐藏：不参与视口、摄影或导出；原摆位与静态检查仍保留。"
        elif self.local_object_ids is not None and key not in self.local_object_ids:
            prefix = "◌ " + prefix
            note += "\n当前局部视图未显示；从这里选择可恢复全场。"
        row.setText(prefix + object_name(item) + ("（缺失）" if error else ""))
        if error and self.expected_source(item):
            note += "\n可把迁址的同一原件拖到此行以重联。"
        row.setToolTip(note)

    def refresh_surface_badges(self):
        previous, self.surface_badges = self.surface_badges, self.object_badges()
        changed = {key for key in previous.keys() | self.surface_badges.keys()
                   if previous.get(key) != self.surface_badges.get(key)}
        if not changed:
            return
        # The asynchronous diagnosis owns badges, not selection, view scroll
        # or an inspector edit the user has not yet committed.
        listing = self.objects_list
        for index, item in enumerate(self.objects):
            key = item["id"]
            if key in changed and (row := listing.item(index)) is not None and row.data(Qt.UserRole) == key:
                self.update_object_label(row, item, self.surface_badges.get(key))

    def refresh_list(self, *, preserve_selection=True, selected_ids=None, refresh_pose=True):
        listing = self.objects_list
        focused = listing.currentItem() if preserve_selection and selected_ids is None and listing.hasFocus() else None
        focused_id = focused.data(Qt.UserRole) if focused is not None else None
        if selected_ids is None:
            selected_ids = self.selected_ids() if preserve_selection else {self.selection}
        first = listing.itemAt(1, 1)
        first_id = first.data(Qt.UserRole) if first else None
        offset = listing.visualItemRect(first).top() if first else 0
        keys = {item["id"] for item in self.objects}
        self.surface_badges = self.object_badges()
        existing = {listing.item(i).data(Qt.UserRole): listing.item(i) for i in range(listing.count())}
        with QSignalBlocker(listing):
            for key in existing.keys() - keys:
                listing.takeItem(listing.row(existing.pop(key)))
            for index, item in enumerate(self.objects):
                key = item["id"]
                row = existing.get(key)
                if row is None:
                    row = existing[key] = QListWidgetItem()
                    row.setData(Qt.UserRole, key)
                    listing.insertItem(index, row)
                elif (old := listing.row(row)) != index:
                    listing.insertItem(index, listing.takeItem(old))
                self.update_object_label(row, item, self.surface_badges.get(key))
                row.setSelected(key in selected_ids)
            if (current := existing.get(focused_id, existing.get(self.selection))) is not listing.currentItem():
                listing.setCurrentItem(current, QItemSelectionModel.NoUpdate)
            if (anchor := existing.get(first_id)) is not None:
                listing.scrollToItem(anchor, QAbstractItemView.PositionAtTop)
                if offset and listing.verticalScrollMode() == QAbstractItemView.ScrollPerPixel:
                    bar = listing.verticalScrollBar()
                    bar.setValue(bar.value() - offset)
        self.show_details(refresh_pose=refresh_pose)

    def update_rendered_details(self, previous):
        if previous.keys() != self.rows.keys():
            return self.refresh_list(refresh_pose=False)
        for object_id, row in self.rows.items():
            before = previous[object_id]
            if before.keys() != row.keys() or any(before[key] != value for key, value in row.items() if key != "mouth"):
                return self.refresh_list(refresh_pose=False)
        if self.section == "mouth":
            mouth = self.rows.get(self.selection, {}).get("mouth")
            if mouth and mouth != previous.get(self.selection, {}).get("mouth"):
                self.show_mouth(mouth)

    def select_rows(self):
        self.surface_snap.selection_changed()
        # Ctrl+arrows move Qt's current row without changing the selection.
        # Don't use that focus-only movement as the inspector's edit target.
        self.finish_selection_actions()
        self.viewport_picks.clear()
        current = self.objects_list.currentItem()
        if current is None or not current.isSelected():
            selected = self.objects_list.selectedItems()
            current = next((row for row in selected if row.data(Qt.UserRole) == self.selection),
                           selected[-1] if selected else None)
        selected_id = current.data(Qt.UserRole) if current else None
        if self.selection == selected_id:
            # Adding or removing a secondary actor does not change the native
            # scene or its primary outline, but it changes the editable group.
            self.update_selection_controls(self.rows.get(selected_id, {}))
            self.viewport.update()
            return
        self.viewport.finish_anchor()
        self.finish_transform()
        self.section = None
        self.selection = selected_id
        self.lod.request_missing(early_selection=True)
        self.changed()
        if self.local_object_ids is not None and selected_id is not None and selected_id not in self.local_object_ids:
            self.set_local_view(None)
            self.refresh_list()
        else:
            self.show_details()
        self.render_soon()

    def object_keyboard_menu(self):
        listing = self.objects_list
        selected = listing.selectedItems()
        row = next((item for item in selected if item.data(Qt.UserRole) == self.selection),
                   selected[0] if selected else listing.currentItem())
        if row is not None:
            listing.scrollToItem(row)
            self.object_menu(listing.visualItemRect(row).center())

    def object_menu(self, point):
        row = self.objects_list.itemAt(point)
        if not row:
            return
        menu = QMenu(self.objects_list)
        self.populate_object_menu(menu, row.data(Qt.UserRole))
        menu.exec_(self.objects_list.viewport().mapToGlobal(point))
        menu.deleteLater()

    def populate_object_menu(self, menu, object_id):
        targets = self.selected_ids()
        if object_id not in targets:
            targets = {object_id}
        objects = self.visible_objects(targets)
        can_export = (any(self.rows.get(item["id"], {}).get("materials") for item in objects)
                      and self.import_batch is None and not self.raster_export.busy and not self.psd.busy)
        choices = (("导出透明 PNG", False),) if len(objects) <= 1 else (
            (f"合并导出 {len(objects)} 件", False), (f"逐件导出 {len(objects)} 个 PNG", True))
        menu.setToolTipsVisible(True)
        for label, separate in choices:
            for caption, trim in (("当前画幅", False), ("裁到物体", True)):
                action = menu.addAction(f"{label} · {caption}…")
                action.setToolTip("隔离所选物体；当前机位启用的镜头效果会写入透明 PNG。")
                action.setEnabled(can_export)
                action.triggered.connect(lambda _, crop=trim, split=separate: self.choose_object_png(objects, crop, split))
        preview = menu.addMenu("预览所选透明 PNG")
        preview.setEnabled(can_export)
        self.add_selection_png_previews(preview, objects)
        bookmarks = self.framing.camera_bookmarks.items
        if bookmarks:
            other_view = menu.addMenu("使用保存机位导出透明 PNG")
            other_view.setEnabled(can_export)
            other_view.setToolTipsVisible(True)
            if len(bookmarks) > 1:
                multiple = other_view.addAction("按保存机位批量导出所选透明 PNG…")
                multiple.setToolTip("每个勾选机位输出一张隔离的所选组合；不切换当前机位。")
                multiple.triggered.connect(lambda: self.choose_selection_camera_batch(objects))
                other_view.addSeparator()
            for bookmark in bookmarks:
                camera_menu = other_view.addMenu(bookmark["name"].replace("&", "&&"))
                camera_menu.setToolTipsVisible(True)
                self.add_selection_png_previews(camera_menu.addMenu("预览"), objects, bookmark=bookmark)
                for label, separate in choices:
                    for caption, trim in (("整画幅", False), ("裁到物体", True)):
                        action = camera_menu.addAction(f"{label} · {caption}…")
                        action.setToolTip("保留该机位启用的镜头效果；不切换当前机位、画幅或历史。")
                        action.triggered.connect(lambda _, shot=bookmark, crop=trim, split=separate:
                                                 self.choose_object_png(objects, crop, split, bookmark=shot))
                self.add_visible_selection_png_exports(camera_menu, objects, choices, can_export, bookmark=bookmark)
        self.add_visible_selection_png_exports(menu, objects, choices, can_export)
        if can_export:
            self.photo_capture.add_foreground_exports(
                menu, [(entry["id"], object_png_stem(entry)) for entry in objects])
        selected_psd = menu.addMenu("所选物体分层 PSD")
        selected_psd.setEnabled(can_export)
        self.add_selected_psd_exports(selected_psd, objects)
        if bookmarks:
            saved_psd = selected_psd.addMenu("使用保存机位")
            for bookmark in bookmarks:
                camera_menu = saved_psd.addMenu(bookmark["name"].replace("&", "&&"))
                self.add_selected_psd_exports(camera_menu, objects, bookmark=bookmark)
        if len(objects) < len(targets):
            menu.addAction("导出不包含已隐藏物体").setEnabled(False)
        self.add_png_compression_menu(menu)
        menu.addSeparator()
        if len(targets) > 1:
            for enabled, verb in ((True, "启用"), (False, "停用")):
                count = len(self.group_anchor_candidates(targets, enabled))
                label = f"批量{verb}现有锚点"
                action = menu.addAction(f"{label}（{count} 件）" if count else label)
                action.setEnabled(bool(count) and self.import_batch is None)
                action.setToolTip("只切换所选、已载入物体各自的现有锚点，保留各点场景位置。"
                                  "无锚点的物体不变，也不改变摆位或物理状态。")
                action.triggered.connect(lambda _, value=enabled: self.set_group_anchors(targets, value))
        portable = menu.addAction("导出此物体为可携布景…" if len(targets) == 1 else "导出所选为可携布景…")
        portable.setEnabled(self.import_batch is None and self.portable_job is None)
        portable.triggered.connect(lambda: self.choose_portable(object_ids=targets, primary=object_id))
        menu.addSeparator()
        hide = menu.addAction("隐藏于场景与摄影", lambda: self.set_object_hidden(targets, True))
        hide.setToolTip("保留物体、姿势和静态摆位检查；在场景和导出中暂不显示，可一次撤回。")
        hide.setEnabled(bool(objects) and self.import_batch is None)
        show = menu.addAction("在场景与摄影中显示", lambda: self.set_object_hidden(targets, False))
        show.setEnabled(len(objects) < len(targets) and self.import_batch is None)
        duplicate = menu.addAction("复制为独立实例…")
        duplicate.setEnabled(self.import_batch is None)
        duplicate.triggered.connect(lambda: self.choose_duplicate_objects(targets, object_id))
        if (count := len(self.visible_same_source_ids(object_id))) > 1:
            related = menu.addAction(f"选择同源可见实例（{count} 件）")
            related.setEnabled(self.import_batch is None)
            related.setToolTip("用载入的原模型内容查找，不按文件名。只选择当前可见实例，以此物体为主选。")
            related.triggered.connect(lambda: self.select_same_source_instances(object_id))
        self.add_open_scene_copy_menu(menu, targets, object_id)
        clipboard_copy = menu.addAction("复制场景物体（Ctrl+C）")
        clipboard_copy.setEnabled(self.import_batch is None)
        clipboard_copy.triggered.connect(lambda: self.copy_objects_to_clipboard(targets, object_id))
        if len(targets) == 1:
            replace = menu.addAction("更换此物体的模型…")
            replace.setEnabled(self.import_batch is None and bool(self.rows.get(object_id, {}).get("proxy")))
            replace.setToolTip("用另一份原模型替换此物体，保留世界中心、旋转和锚点。"
                               "旧源的材质覆盖和人物姿势不套到新模型；可以一次撤回。")
            replace.triggered.connect(lambda: self.choose_replacement_model(object_id))
        rename = menu.addAction("重命名此物体…")
        rename.setEnabled(self.import_batch is None)
        rename.triggered.connect(lambda: self.choose_object_name(object_id))
        remove = menu.addAction(f"移除 {len(targets)} 个物体" if len(targets) > 1 else "移除此物体")
        remove.setEnabled(self.import_batch is None)
        remove.triggered.connect(lambda: self.remove_objects(targets))

    def choose_object_scale(self):
        item = self.selected_object()
        proxy = self.rows.get(item["id"], {}).get("proxy") if item else None
        if self.import_batch is not None or not proxy:
            return
        self.finish_for_view_change()
        previous = item.get("uniformScale", 1.0)
        text, accepted = QInputDialog.getText(self, "等比调整物体尺寸",
            "输入相对于原模型的百分比（原大小 100）。保持启用锚点，否则保持物体中心：",
            text=f"{previous * 100:.12g}")
        if not accepted:
            return
        try:
            factor = float(text.strip().removesuffix("%")) / 100
            if not (math.isfinite(factor) and factor > 0):
                raise ValueError
        except ValueError:
            self.report("请输入大于零的有效百分比，当前尺寸未改变。")
            return
        if factor == previous:
            return
        resized = dict(item)
        if factor == 1.0:
            resized.pop("uniformScale", None)
        else:
            resized["uniformScale"] = factor
        if (anchor := item.get("anchor")) and anchor["enabled"]:
            local = [p - a for p, a in zip(anchor["pointM"], proxy["pivot"])]
            radial = mat_vec(stage_orientation(item["rotationDegrees"]), local)
            resized["translationM"] = [t + (previous - factor) * a for t, a in zip(item["translationM"], radial)]
        after = [resized if obj["id"] == item["id"] else obj for obj in self.objects]
        selected = self.selected_ids()
        self.record("等比调整物体尺寸", self.object_state(), (after, self.selection), selections=(selected, selected))

    def choose_replacement_model(self, identity):
        if self.import_batch is not None:
            return
        item = next((obj for obj in self.objects if obj["id"] == identity), None)
        proxy = self.rows.get(identity, {}).get("proxy")
        if item is None or not proxy:
            return
        self.finish_for_view_change()
        path, _ = QFileDialog.getOpenFileName(
            self, "选新模型以替换此物体", self.relink_directory(item["asset"]), STAGE_MODELS)
        if not path:
            return
        # Use the existing staged loader and only publish once the selected
        # source has actually loaded. Unlike relink this permits new bytes.
        self.begin_asset_lookup({"replaceModel": identity, "oldPivot": proxy["pivot"],
                                 "duplicates": True, "existing": [],
                                 "candidates": [{"id": identity, "asset": str(Path(path).absolute())}]},
                                "正在读取替换模型，当前摆位不动。")

    def finish_model_replacement(self, batch, response, failed):
        identity = batch["replaceModel"]
        old = next((item for item in self.objects if item["id"] == identity), None)
        if not response or old is None:
            message = "未更换物体：" + ("；".join(failed) if failed else "原物体不在场景内。")
            return False, message
        new, = response
        if new["sourceSHA256"] == self.expected_source(old):
            return False, "选中了同一份原模型，当前场景未改变；迁址请使用重联。"
        old_pivot, new_pivot = batch["oldPivot"], new["pivot"]
        record = {key: value for key, value in old.items()
                  if key not in ("materialOverrides", "portablePose", "expressionWeights", "builtinProp", *MOTION_FRAME_FIELDS)}
        record.update(asset=new["asset"], sourceSHA256=new["sourceSHA256"],
                      translationM=[p + a - b for p, a, b in zip(old["translationM"], old_pivot, new_pivot)])
        if anchor := old.get("anchor"):
            # Restore the same world anchor using the *new* source's pivot;
            # the original asset-local point need not have a counterpart.
            record["anchor"] = {"enabled": False, "pointM": stage_anchor.world_point(old, old_pivot)}
            if anchor["enabled"]:
                stage_anchor.set_enabled(record, new_pivot, True)
        selected = self.selected_ids()
        after = [record if obj["id"] == identity else obj for obj in self.objects]
        self.record("更换物体模型", self.object_state(), (after, self.selection), selections=(selected, selected))
        return True, f"已更换为 {Path(new['asset']).name}，世界摆位和锚点保留，可一次撤回。"

    def visible_same_source_ids(self, object_id):
        identity = self.rows.get(object_id, {}).get("sourceSHA256")
        if not identity:
            return set()
        visible = {item["id"] for item in self.visible_objects(self.local_object_ids)
                   if self.expected_source(item) == identity
                   and self.rows.get(item["id"], {}).get("sourceSHA256") == identity}
        return visible if object_id in visible else set()

    def select_same_source_instances(self, object_id):
        if self.import_batch is not None:
            return
        subjects = self.visible_same_source_ids(object_id)
        if len(subjects) < 2:
            return
        self.finish_for_view_change()
        self.discard_viewport_picks()
        self.apply_object_selection(subjects, object_id)
        self.report(f"已选择 {len(subjects)} 个使用同一原模型的可见实例。")

    def add_visible_selection_png_exports(self, menu, objects, choices, enabled, *, bookmark=None):
        visible = menu.addMenu("只导出在场景中可见的部分")
        visible.setEnabled(enabled)
        visible.setToolTipsVisible(True)
        self.add_selection_png_previews(visible.addMenu("预览可见透明 PNG"), objects,
                                        bookmark=bookmark, preserve_scene=True)
        visible.addSeparator()
        frame = "整画幅" if bookmark is not None else "当前画幅"
        for label, separate in choices:
            for caption, trim in ((frame, False), ("裁到可见内容", True)):
                action = visible.addAction(f"{label} · {caption}…")
                action.setToolTip("保留三维场景遮挡后的颜色和透明度，不写入未选物体的颜色或背景原照；不带镜头虚化。")
                action.triggered.connect(lambda _, crop=trim, split=separate:
                                         self.choose_object_png(objects, crop, split, preserve_scene=True,
                                                                bookmark=bookmark))

    def add_selection_png_previews(self, menu, objects, *, bookmark=None, preserve_scene=False):
        menu.setToolTipsVisible(True)
        cropped = "裁到可见内容" if preserve_scene else "裁到物体"
        for title, trim in (("整画幅", False), (cropped, True)):
            action = menu.addAction(f"{title}…")
            action.setToolTip("预览所选物体经过三维遮挡后的颜色和透明度。"
                              "不含未选物体的颜色、背景原照或镜头虚化，不写文件。"
                              if preserve_scene else
                              "预览隔离导出的单张透明 PNG，合并所选物体并保留该机位的成片镜头设置。不写文件。")
            action.triggered.connect(lambda _, crop=trim: self.preview_selection_png(
                objects, crop, bookmark=bookmark, preserve_scene=preserve_scene))

    def add_selected_psd_exports(self, menu, objects, *, bookmark=None):
        ids = [item["id"] for item in objects]
        name = object_png_stem(objects[0]) if len(objects) == 1 else "所选物体"
        if bookmark is not None:
            shot = png_label(bookmark["name"], "机位")
            name = f"{name} - {shot}"
            menu.setToolTipsVisible(True)
        frame = "整画幅" if bookmark is not None else "当前画幅"
        note = "使用保存机位和其画幅，不切换当前机位或写入操作历史。"
        for caption, trim in ((frame, False), ("裁到物体", True)):
            action = menu.addAction(f"{caption}…")
            if bookmark is not None:
                action.setToolTip(note)
            action.triggered.connect(lambda _, crop=trim:
                                     self.psd.choose(object_ids=ids, trim=crop, name=name, bookmark=bookmark))
        if len(objects) > 1:
            menu.addSeparator()
            subjects = [(item["id"], object_png_stem(item), item.get("displayName") or Path(item["asset"]).stem)
                        for item in objects]
            for caption, trim in (("整画幅", False), ("裁到物体", True)):
                action = menu.addAction(f"逐件导出 {len(objects)} 个 PSD · {caption}…")
                if bookmark is not None:
                    action.setToolTip(note)
                action.triggered.connect(lambda _, crop=trim: self.psd.choose_separate(subjects, crop, bookmark=bookmark))

    def copy_objects_to_clipboard(self, targets=None, primary=None):
        if self.import_batch is not None:
            return
        self.finish_for_view_change()
        targets = self.selected_ids() if targets is None else targets
        objects = [self.with_source_identity(item) for item in self.objects if item["id"] in targets]
        if not objects:
            return
        first = objects[0]["id"]
        primary = primary if primary in targets else self.selection if self.selection in targets else first
        mime = QMimeData()
        mime.setData(OBJECT_CLIPBOARD_MIME, json.dumps({"format": OBJECT_CLIPBOARD_FORMAT,
                     "objects": objects, "selection": primary}).encode())
        QApplication.clipboard().setMimeData(mime)
        self.report(f"已复制 {len(objects)} 个物体的当前摆位与原件引用。切换场景后可粘贴。")

    def paste_objects_from_clipboard(self):
        if self.import_batch is not None or not self.objects_list.has_copied_objects():
            return
        mime = QApplication.clipboard().mimeData()
        try:
            checked = subprocess.run([str(self.codec), "clipboard-objects"],
                                     input=bytes(mime.data(OBJECT_CLIPBOARD_MIME)),
                                     capture_output=True, check=True)
            payload = json.loads(checked.stdout)
        except (OSError, ValueError, subprocess.CalledProcessError):
            self.report("无法读取剪贴板中的场景物体。请使用同版工作台复制，当前场景未改变。")
            return
        originals = payload["objects"]
        restore_builtin_paths(originals)
        ids = {item["id"]: str(uuid.uuid4()).upper() for item in originals}
        copies = [self.new_instance(item, ids[item["id"]]) for item in originals]
        self.finish_for_view_change()
        self.append_scenery(copies, ids.get(payload.get("selection"), copies[0]["id"]), title="粘贴场景物体")
        self.report(f"已粘贴 {len(copies)} 个独立物体，可一次撤回；失链原件仍可重联。")

    def other_open_scenes(self):
        return sorted((window for window in QApplication.topLevelWidgets()
                       if isinstance(window, StageWindow) and window is not self and window.isVisible()),
                      key=lambda window: (window.windowTitle(), str(window.path or "")))

    def add_open_scene_copy_menu(self, menu, objects, primary):
        peers = self.other_open_scenes()
        if not peers:
            return
        destination = menu.addMenu("把所选物体复制到打开的场景")
        destination.setEnabled(self.import_batch is None)
        destination.setToolTipsVisible(True)
        for index, window in enumerate(peers, 1):
            action = destination.addAction(f"{index}. {window.windowTitle().replace('&', '&&')}")
            action.setEnabled(window.import_batch is None)
            action.setToolTip((f"{window.path}\n" if window.path else "") +
                              "只加入当前摆位与物体，不保存来源，不覆盖目标的机位、灯光或原照片。")
            action.triggered.connect(lambda _, target=window: self.copy_to_open_scene(target, objects, primary))

    def copy_to_open_scene(self, target, objects, primary):
        if self.import_batch is not None or target.import_batch is not None:
            return
        self.finish_for_view_change()
        originals = [item for item in self.objects if item["id"] in objects]
        if not originals:
            return
        ids = {item["id"]: str(uuid.uuid4()).upper() for item in originals}
        copies = [self.new_instance(self.with_source_identity(item), ids[item["id"]]) for item in originals]
        target.finish_for_view_change()
        target.append_scenery(copies, ids.get(primary, copies[0]["id"]), title="从打开的场景复制物体")
        target.report(f"已加入 {len(copies)} 个独立物体，可一次撤回；未写源场景或原模型文件。")
        if target.isMinimized():
            target.showNormal()
        target.raise_()
        target.activateWindow()

    def group_anchor_candidates(self, targets, enabled):
        candidates = []
        for item in self.objects:
            if item["id"] not in targets or not (anchor := item.get("anchor")) or anchor["enabled"] == enabled:
                continue
            if proxy := self.rows.get(item["id"], {}).get("proxy"):
                candidates.append((item, proxy["pivot"]))
        return candidates

    def set_group_anchors(self, targets, enabled):
        if self.import_batch is not None:
            return
        self.viewport.finish_anchor()
        self.flush_transform()
        changes = self.group_anchor_candidates(targets, enabled)
        if not changes:
            return
        before, picked = self.object_state(), self.selected_ids()
        for item, pivot in changes:
            stage_anchor.set_enabled(item, pivot, enabled)
        title = f"{'启用' if enabled else '停用'} {len(changes)} 个现有锚点"
        self.record(title, before, self.object_state(), selections=(picked, picked))
        self.report(f"已{title}；锚点的场景位置和物体摆位不变，可一次撤回。")

    def set_object_hidden(self, targets, hidden):
        if self.import_batch is not None:
            return
        self.finish_for_view_change()
        before = self.object_state()
        objects, primary = deepcopy(before)
        count = 0
        for item in objects:
            if item["id"] in targets and bool(item.get("hidden")) != hidden:
                if hidden:
                    item["hidden"] = True
                else:
                    item.pop("hidden", None)
                count += 1
        if count:
            picked = self.selected_ids()
            self.record(f"{'隐藏' if hidden else '显示'} {count} 个场景物体", before, (objects, primary),
                        selections=(picked, picked))

    @staticmethod
    def new_instance(item, identity):
        copy = {**deepcopy(item), "id": identity}
        if pose := copy.get("portablePose"):
            pose["requestedInstance"] = identity
        return copy

    def choose_duplicate_objects(self, targets, primary):
        originals = [item for item in self.objects if item["id"] in targets]
        if self.import_batch is not None or not originals:
            return
        self.finish_for_view_change()
        dialog = GroupTranslationDialog(self, len(originals), copy_instances=True)
        if not dialog.exec():
            return
        delta = dialog.delta()
        ids = {item["id"]: str(uuid.uuid4()).upper() for item in originals}
        names = {object_name(item) for item in self.objects}
        clones = []
        for item in originals:
            clone = self.new_instance(self.with_source_identity(item), ids[item["id"]])
            base = f"{object_name(item)} 副本"
            number, name = 1, base
            while name in names:
                number += 1
                name = f"{base} {number}"
            names.add(name)
            clone["displayName"] = name
            if any(delta):
                clone["translationM"] = [value + shift if shift else value
                                         for value, shift in zip(clone["translationM"], delta)]
                if (anchor := clone.get("anchor")) and not anchor["enabled"]:
                    # This is a duplicate of the whole setup. Offset the
                    # new detached world-space marker, not the old marker.
                    stage_anchor.translate_anchor(clone, delta)
            clones.append(clone)
        self.record(f"复制 {len(clones)} 个独立实例", self.object_state(),
                    (self.objects + clones, ids.get(primary, clones[0]["id"])),
                    selections=(self.selected_ids(), set(ids.values())), restore_part=self.section)
        self.report(f"已创建 {len(clones)} 个独立实例；原件保持不动，可一次撤回。")

    def choose_object_name(self, object_id):
        self.flush_transform()
        item = next((obj for obj in self.objects if obj["id"] == object_id), None)
        if item is None:
            return
        name, accepted = QInputDialog.getText(self, "重命名场景物体", "显示名称（留空恢复原文件名）：",
                                              text=object_name(item))
        if not accepted:
            return
        name = name.strip()
        name = name if name and name != Path(item["asset"]).name else None
        if name == item.get("displayName"):
            return
        if name is None:
            updated = {key: value for key, value in item.items() if key != "displayName"}
        else:
            updated = {**item, "displayName": name}
        after = [updated if obj["id"] == object_id else obj for obj in self.objects]
        picked = self.selected_ids()
        self.record("重命名物体", self.object_state(), (after, self.selection), selections=(picked, picked))

    def refresh_photo_presentation(self):
        # Recompose the already-received native object layer, not a second
        # EGL frame. Nothing in the photo/project or export path changes.
        self.background.preview_cache = None
        if self.composition_monitor is not None:
            self.composition_monitor.refresh_photo_presentation()
        if self.photo_capture.monitor is not None:
            self.photo_capture.monitor.refresh_photo_presentation(self.background.hdr.image())
        # An earlier object layer can still be displayed while the new
        # background is loading or has failed. It has no current plate to recolor.
        if (self.last_foreground is None or self.presented_view is None
                or self.background.hdr.image() is None):
            return
        self.last_frame = self.background.compose_preview(self.last_foreground, self.presented_view["aspect"])
        self.last_backdrop_source = self.background.preview_cache[1]
        self.last_backdrop = QPixmap.fromImage(self.last_backdrop_source)
        self.viewport.update()

    def projected_foreground(self):
        if self.last_foreground_pixmap is None:
            self.last_foreground_pixmap = QPixmap.fromImage(self.last_foreground)
        return self.last_foreground_pixmap

    def refresh_background_warning(self):
        route = self.background.recovery()
        warning = self.background.problem
        title = "⚠ 背景图未载入" if warning else ""
        item = self.background.reference or {}
        edit = item.get("depthEdit")
        locations = []
        if route == "photo":
            path = Path(item["asset"])
            title = f"⚠ 原背景图：{path.name}"
            warning = warning or f"找不到原背景图「{path.name}」。重联同一原片可恢复深度及参考。"
            locations.append(f"原背景图：{path}")
            if edit and not Path(edit["asset"]).is_file():
                locations.append(f"深度修正也失链：{edit['asset']}")
        elif route == "depth":
            path = Path(edit["asset"])
            title = f"⚠ 深度修正失链：{path.name}"
            if path.is_file():
                warning = f"「{path.name}」不是保存时的原深度修正，或无法读取。请重联原修正，或改用原照片深度（可撤回）。"
            else:
                warning = f"找不到深度修正「{path.name}」。重联该文件，或改用原照片深度（可撤回）。"
            locations.append(f"原深度修正：{path}")
        label = self.background_warning
        label.setText(label.fontMetrics().elidedText(title, Qt.ElideMiddle, label.maximumWidth()))
        label.setToolTip("\n".join(part for part in (warning, *locations) if part))
        self.background_recover.setText("重联原背景…" if route == "photo" else "重联原深度修正…")
        self.background_recover.setVisible(route is not None)
        self.background_original_depth.setVisible(route == "depth")
        if warning:
            self.report(warning)
        return route

    def choose_scene_png(self):
        if self.background.problem:
            self.refresh_background_warning()
            return
        self.choose_object_png(self.visible_objects(), False, False, scene=True)

    def preview_scene_lens(self, *, focus=None, owner=None):
        if self.raster_export.busy or self.psd.busy or self.import_batch is not None:
            return
        if self.background.problem:
            self.refresh_background_warning()
            return
        if focus is None:
            focus = self.camera.get("focusRange")
        if not (self.objects and focus and self.camera.get("focalLengthMM")):
            return
        view = self.export_view()
        view["sceneOptics"] = deepcopy(focus)
        self.framing.request_optical_preview(view, self.background.image, owner=owner,
                                             position=crop_position(self.background.reference))

    def selection_png_frame_ready(self, bookmark):
        if not self.framing.unresolved_photo_frame(bookmark):
            return True
        self.report("原背景还在载入，自动画幅就绪后即可预览或导出所选物体的 PNG。"
                    if self.background.converter is not None else
                    "原背景的自动画幅未恢复；请重联原背景，或为本次所用机位选择固定画幅，再预览或导出 PNG。")
        return False

    def preview_selection_png(self, objects, trim, *, bookmark=None, preserve_scene=False):
        if (self.raster_export.busy or self.psd.busy or self.import_batch is not None or not objects
                or not self.selection_png_frame_ready(bookmark)):
            return
        ids = [item["id"] for item in objects]
        view = self.export_view(scene_optics=not preserve_scene, bookmark=bookmark)
        view = self.selection_png_view(view, set(ids), preserve_scene)
        camera = bookmark["name"] if bookmark is not None else "当前机位"
        self.framing.request_optical_preview(
            view, None, selected=SelectionPNGPreview(ids, trim, camera, preserve_scene))

    def choose_selection_camera_batch(self, objects):
        if self.raster_export.busy or self.psd.busy or self.import_batch is not None:
            return
        books = deepcopy(self.framing.camera_bookmarks.items)
        if not books or not objects:
            return
        self.finish_for_view_change()
        base = self.export_view()
        visible = {item["id"] for item in base["objects"]}
        subjects = [item for item in objects if item["id"] in visible]
        if not subjects:
            return
        ids = [item["id"] for item in subjects]
        frames = [None if self.framing.unresolved_photo_frame(bookmark) else
                  self.raster_frame(base, scene_optics=True, bookmark=bookmark) for bookmark in books]
        if not any(frame is not None for frame in frames):
            self.selection_png_frame_ready(books[0])
            return
        folder = str(self.path.parent) if self.path else ""
        compression = PNG_COMPRESSION[self.png_compression()][1]
        dialog = SelectionCameraBatchDialog(self, books, frames, len(ids))
        if not dialog.exec() or not (selected := dialog.chosen()):
            return
        trim = dialog.trim.isChecked()
        directory = QFileDialog.getExistingDirectory(self, "选择所选物体机位的导出文件夹", folder)
        if not directory:
            return
        subject = object_png_stem(subjects[0]) if len(subjects) == 1 else "所选物体"
        jobs = separate_raster_jobs([
            (Path(directory) / f"{png_label(books[index]['name'], '机位')} - {subject}.png", ids)
            for index in selected
        ])
        self.raster_export.start(base, jobs, trim, True, compression,
                                 views=[frames[index] for index in selected])

    def choose_camera_batch_photos(self):
        books = self.framing.camera_bookmarks.items
        if not books or self.raster_export.busy or self.psd.busy or self.import_batch is not None:
            return
        if self.background.problem:
            self.refresh_background_warning()
            return
        base = self.export_view()
        frames = [self.raster_frame(base, scene_optics=True, bookmark=bookmark) for bookmark in books]
        # The advertised frames, original pixels and EXIF all belong to this
        # same batch; a different background can finish decoding in the dialog.
        backdrop = QImage(self.background.image) if self.background.image is not None else None
        source = deepcopy(self.background.reference)
        reader = self.background.depth.command("BB_CAPTURE_EXIF")
        encoder = self.scene_heic_encoder()
        directory = next((path.parent for path in (self.last_raster_output, self.path)
                          if path is not None and path.parent.is_dir()), None)
        dialog = CameraBatchDialog(self, books, frames, background=source, metadata_available=exif_available(source, reader),
                                   heic_available=encoder is not None, directory=directory)
        if not dialog.exec():
            return
        selected = dialog.chosen()
        directory = dialog.directory
        if not selected or directory is None:
            return
        encoding = dialog.output_format.currentData()
        png = dialog.png_compression.currentData() if encoding == "png" else None
        quality = dialog.selected_quality()
        choice = dialog.exif.selection()
        ids = [item["id"] for item in base["objects"]]
        suffix = {"jpeg": "jpg", "heic": "heic", "png": "png"}[encoding]
        jobs = separate_raster_jobs([(directory / f"{png_label(books[index]['name'], '机位')}.{suffix}", ids)
                                     for index in selected])
        compression = PNG_COMPRESSION[png][1] if png is not None else -1

        def remember():
            if png is not None:
                self.preferences.setValue(PNG_COMPRESSION_KEY, png)
            elif encoding == "jpeg":
                self.preferences.setValue("jpeg/quality", quality)
            elif encoding == "heic":
                self.preferences.setValue(SCENE_HEIC_QUALITY_KEY, quality)
            choice.remember()

        self.start_scene_raster(base, jobs, choice, reader, compression=compression,
                                jpeg_quality=quality if encoding == "jpeg" else None,
                                heic=(encoder, quality) if encoding == "heic" else None,
                                remember=remember, views=[frames[index] for index in selected],
                                background_snapshot=(backdrop, source))

    def scene_heic_encoder(self):
        encoder = self.background.depth.command("BB_SCENE_HEIC")
        if encoder and (Path(encoder).parent / "libheif-x265.so").is_file():
            return encoder
        return None

    def choose_scene_heic(self):
        encoder = self.scene_heic_encoder()
        if encoder is None:
            self.report("请先构建并启用当前摄影伴侣，再导出普通 HEIC。")
            return
        self.choose_scene_lossy(encoder=encoder)

    def choose_scene_jpeg(self):
        self.choose_scene_lossy()

    def choose_scene_lossy(self, *, encoder=None):
        if self.raster_export.busy:
            return
        if self.background.problem:
            self.refresh_background_warning()
            return
        metadata_reader = self.background.depth.command("BB_CAPTURE_EXIF")
        heic = encoder is not None
        label, suffix = ("HEIC", "heic") if heic else ("JPEG", "jpg")
        note = f"使用当前背景与场景底色填充透明区域；需要透明请使用 PNG。\n此 {label} 不含 HDR 或辅助深度。"
        if heic:
            note += "如需按原照片深度遮挡并保留 HDR，请使用原照片登记摄影。"
        path, quality_value, choice = capture_raster_destination(
            self, f"导出场景 {label}（SDR）", f"场景.{suffix}", note=note,
            available=False, heic=heic, confirm_overwrite=False,
            scene_metadata=lambda ref: exif_available(ref, metadata_reader))
        if not path:
            return
        path = Path(path)
        if path.suffix.lower() not in ((".heic",) if heic else (".jpg", ".jpeg")):
            self.report("HEIC 导出文件名必须以 .heic 结尾。" if heic else "JPEG 导出文件名必须以 .jpg 或 .jpeg 结尾。")
            return
        view = self.export_view(scene_optics=True)
        jobs = [(path, [item["id"] for item in view["objects"]])]
        backdrop = self.scene_raster_background()
        approved, expected_file = confirm_raster_file(self, path)
        if not approved:
            return

        def remember():
            self.preferences.setValue(SCENE_HEIC_QUALITY_KEY if heic else "jpeg/quality", quality_value)
            choice.remember()

        self.start_scene_raster(view, jobs, choice, metadata_reader, remember=remember,
                                jpeg_quality=None if heic else quality_value,
                                heic=(encoder, quality_value) if heic else None,
                                background_snapshot=backdrop, expected_file=expected_file)

    def choose_object_png(self, objects, trim, separate, *, scene=False, preserve_scene=False, bookmark=None):
        if self.raster_export.busy or (not scene and not self.selection_png_frame_ready(bookmark)):
            return
        choice = metadata_reader = expected_file = None
        if separate:
            directory = QFileDialog.getExistingDirectory(self, "选择逐件导出的目标文件夹")
            if not directory:
                return
            jobs = separate_raster_jobs([(Path(directory) / f"{object_png_stem(item)}.png", [item["id"]])
                                      for item in objects])
        else:
            name = "场景" if scene else (object_png_stem(objects[0]) if len(objects) == 1 else "所选物体")
            caption = "导出场景 PNG" if scene else "导出物体透明 PNG"
            dialog = QFileDialog(self, caption, name + ".png", "PNG 图像 (*.png)")
            dialog.setAcceptMode(QFileDialog.AcceptSave)
            dialog.setDefaultSuffix("png")
            dialog.setOption(QFileDialog.DontConfirmOverwrite)
            if scene:
                dialog.setOption(QFileDialog.DontUseNativeDialog)
                metadata_reader = self.background.depth.command("BB_CAPTURE_EXIF")
                exif = CaptureMetadataOption(self, dialog, available=False)
                follow_scene_capture_background(self, dialog, exif,
                                                lambda ref: exif_available(ref, metadata_reader))
                pane = dialog.layout()
                pane.addWidget(exif, pane.rowCount(), 0, 1, pane.columnCount())
            if not dialog.exec():
                return
            if scene:
                choice = exif.selection()
            path = Path(dialog.selectedFiles()[0])
            if path.suffix.lower() != ".png":
                self.report("导出文件名必须以 .png 结尾。")
                return
            jobs = [(path, [item["id"] for item in objects])]
        # Isolated PNGs use the selected camera's actual pupil samples on
        # the selected geometry. Scene-visibility mattes are a different
        # export: they do not track unselected occluders across those rays.
        view = self.export_view(scene_optics=not preserve_scene, bookmark=bookmark)
        compression = PNG_COMPRESSION[self.png_compression()][1]
        backdrop = self.scene_raster_background() if scene else None
        if not separate:
            approved, expected_file = confirm_raster_file(self, jobs[0][0])
            if not approved:
                return
        if scene:
            self.start_scene_raster(view, jobs, choice, metadata_reader, compression=compression,
                                    remember=choice.remember if choice is not None else None,
                                    background_snapshot=backdrop, expected_file=expected_file)
        else:
            view = self.selection_png_view(view, {key for _, ids in jobs for key in ids}, preserve_scene)
            self.raster_export.start(view, jobs, trim, separate, compression, expected_file=expected_file)

    def selection_png_view(self, view, targets, preserve_scene):
        if preserve_scene:
            return {**view, "preserveSceneOcclusion": True}
        return self.isolated_png_view(view, targets)

    def isolated_png_view(self, view, targets):
        # If the complete original raster is current, reuse its actual native
        # clipping range. Off-scope actors otherwise have to establish it again.
        drawn = self.presented_view
        clip = self.presented_clip_range
        if (not drawn or clip is None or not self.readback_aligned or self.presented_revision != self.layout_revision
                or drawn["transparentPreview"] or drawn["visibleObjectIds"] is not None
                or drawn["previewMeshes"] or any(drawn[key] != view[key]
                                                for key in ("view", "aspect", "camera", "selection", "section"))
                or [self.with_source_identity(item) for item in drawn["objects"]] != view["objects"]
                or any(not self.rows.get(item["id"], {}).get("materials") for item in drawn["objects"])):
            return view
        subjects = [item for item in view["objects"] if item["id"] in targets]
        if len(subjects) == len(view["objects"]):
            return view
        return {**view, "objects": subjects, "isolatedPNGClip": clip}

    def scene_raster_background(self):
        photo = self.background.image
        return (QImage(photo) if photo is not None else None, deepcopy(self.background.reference))

    def start_scene_raster(self, view, jobs, choice, metadata_reader, *, compression=-1,
                           jpeg_quality=None, heic=None, remember=None, views=None,
                           background_snapshot=None, expected_file=None):
        backdrop, source = (background_snapshot if background_snapshot is not None
                            else (self.background.image, self.background.reference))
        reference = None
        if choice is not None and choice.value and source is not None:
            try:
                reference = {"asset": str(self.background.source_path(source)), "sourceSHA256": source["sourceSHA256"]}
            except (OSError, ValueError) as error:
                self.report(f"未导出场景：{error}。也可关闭 EXIF 后再导出。")
                return
        self.raster_export.start(view, jobs, False, views is not None, compression, scene=True,
                                 backdrop=backdrop, position=crop_position(source), jpeg_quality=jpeg_quality, heic=heic,
                                 reference=reference, metadata_reader=metadata_reader, remember=remember,
                                 views=views, expected_file=expected_file)

    def raster_frame(self, view, *, scene_optics, bookmark):
        camera, aspect = view["camera"], view["aspect"]
        if bookmark is not None:
            camera = deepcopy(bookmark["camera"])
            if (framing := bookmark.get("outputFraming")) is not None:
                aspect = list(framing.get("framePixels") or self.framing.automatic_resolution())
        frame = {"camera": camera, "aspect": aspect, "view": aspect[:]}
        focus = camera.get("focusRange") or {}
        if scene_optics and focus.get("enabled") and camera.get("focalLengthMM"):
            frame["sceneOptics"] = focus
        return frame

    def export_view(self, *, scene_optics=False, bookmark=None):
        view = deepcopy(self.visible_view(self.view_request(preview_lights=False)))
        view["visibleObjectIds"] = None  # Only included subjects are loaded by export workers.
        view.update(self.raster_frame(view, scene_optics=scene_optics, bookmark=bookmark))
        view["previewMeshes"] = {}
        view["objects"] = [self.with_source_identity(row) for row in view["objects"]]
        return view

    def show_details(self, *, refresh_pose=True):
        item = self.selected_object()
        self.remove_action.setEnabled(item is not None and self.import_batch is None)
        if refresh_pose:
            for (key, index), field in self.fields.items():
                with QSignalBlocker(field):
                    field.setEnabled(item is not None)
                    units = 1000.0 if key == "translationM" else 1.0
                    field.setValue(item[key][index] * units if item else 0)
        info = self.rows.get(item["id"], {}) if item else {}
        missing = bool(info.get("error"))
        factor = item.get("uniformScale", 1.0) if item else 1.0
        self.resize_model.setText(f"等比调整尺寸（{100 * factor:g}%）…")
        self.resize_model.setEnabled(bool(info.get("proxy")) and self.import_batch is None)
        identity = self.expected_source(item) if item else None
        self.relink_button.setVisible(missing)
        self.relink_button.setEnabled(missing and bool(identity) and self.import_batch is None)
        self.relink_button.setToolTip("可直接把改名或迁址的同一原件拖到物体列表的失链行。"
                                      if identity else "旧档没有原件指纹，不能按名称猜测替换")
        related = self.missing_source_ids(identity) if missing and identity else []
        self.relink_group.setVisible(len(related) > 1)
        self.relink_group.setEnabled(len(related) > 1 and self.import_batch is None)
        if len(related) > 1:
            self.relink_group.setText(f"重联同源的 {len(related)} 个失链实例…")
        missing_originals = missing and len({row["sourceSHA256"] for row in self.missing_model_sources()}) > 1
        self.relink_batch.setVisible(missing_originals)
        self.relink_batch.setEnabled(missing_originals and self.import_batch is None)
        can_relink_from_folder = bool(missing and self.missing_model_sources())
        self.relink_folder.setVisible(can_relink_from_folder)
        self.relink_folder.setEnabled(can_relink_from_folder and self.import_batch is None)
        materials = info.get("materials", [])
        named = [material for material in materials if "key" in material]
        choices = [("整个物体", None)] + [(material["name"], material["key"]) for material in named]
        if "mouth" in info:
            choices.append(("真实气嘴", "mouth"))
        with QSignalBlocker(self.sections):
            if choices != self.section_choices:
                self.sections.clear()
                for label, key in choices:
                    self.sections.addItem(label, key)
                self.section_choices = choices
            self.sections.setCurrentIndex(max(0, self.sections.findData(self.section)))
        anchor = item.get("anchor") if item else None
        available = bool(info.get("proxy")) and self.import_batch is None
        self.create_anchor.setVisible(bool(not anchor and available and "mouth" in info))
        self.center_anchor.setVisible(bool(not anchor and available))
        if self.surface_anchor_target is not None and (
                not available or item.get("hidden") or self.surface_anchor_target != self.surface_anchor_subject(item)):
            self.surface_anchor.setChecked(False)
        self.surface_anchor.setText("将锚点移到可见表面" if anchor else "从可见表面点取锚点")
        self.surface_anchor.setVisible(bool(available and not item.get("hidden")))
        self.enable_anchor.setVisible(bool(anchor))
        self.enable_anchor.setEnabled(available)
        self.anchor_position.setVisible(bool(anchor))
        self.anchor_position.setEnabled(available)
        self.anchor_rotation.setVisible(bool(anchor and anchor["enabled"] and available))
        self.remove_anchor_button.setVisible(bool(anchor))
        self.remove_anchor_button.setEnabled(self.import_batch is None)
        self.expressions.refresh(info.get("expressions", []), available)
        is_vrm = bool(item and Path(item["asset"]).suffix.lower() == ".vrm")
        self.edit_pose.setVisible(is_vrm)
        self.edit_pose.setEnabled(available and is_vrm)
        self.bone_picker.refresh(item, is_vrm, available and not item.get("hidden"))
        self.freeze_motion.setVisible(is_vrm)
        self.freeze_motion.setEnabled(available and is_vrm)
        self.gaze.setVisible(is_vrm)
        self.gaze.setEnabled(available and is_vrm)
        can_revisit = bool(is_vrm and motion_frames(item))
        self.revisit_motion.setVisible(can_revisit)
        self.revisit_motion.setEnabled(available and can_revisit)
        self.pose_library.setVisible(is_vrm)
        self.pose_library.setEnabled(available and selected_pose(self, include_rest=True) is not None)
        with QSignalBlocker(self.enable_anchor):
            self.enable_anchor.setChecked(bool(anchor and anchor["enabled"]))
        self.sections.setVisible(bool(named))
        self.update_selection_controls(info)
        if item is None:
            self.materials.setText("选择一个物体以查看原材质。")
        elif missing:
            suffix = "" if identity else "\n旧档没有原件指纹，不能核对重联。"
            self.materials.setText(info["error"] + "。保留此物体的摆位。" + suffix)
        elif self.section == "mouth" and "mouth" in info:
            self.show_mouth(info["mouth"])
        elif materials:
            if self.section:
                materials = [m for m in materials if m.get("key") == self.section] or materials
            bounds = info.get("proxy", {}).get("bounds")
            title = "当前姿势尺寸（XYZ） " if item.get("portablePose") else "原模型尺寸（XYZ） "
            lines = ([title + " × ".join(f"{1000 * (b - a):.2f}"
                       for a, b in zip(bounds[::2], bounds[1::2])) + " mm"] if bounds else [])
            if item.get("portablePose"):
                lines.insert(0, "已恢复作者姿势与表情快照")
            for i, material in enumerate(materials, 1):
                label = material.get("name", f"材质槽 {i}")
                if "face_count" in material:
                    label += f" · {material['face_count']:,} 面"
                overrides = item.get("materialOverrides", {}).get(material.get("appearanceSlot"))
                if overrides:
                    material = {**material, **overrides}
                    label += " · 场景已调整"
                color = "/".join(f"{v:.2f}" for v in material["rgb"])
                lines.append(f"{label} · RGB {color}\n金属度 {material['metallic']:.2f} · 粗糙度 {material['roughness']:.2f}")
            self.materials.setText("\n".join(lines))
        else:
            self.materials.setText("正在读入原材质…")

    def update_selection_controls(self, info):
        count = len(self.selected_ids())
        idle = self.import_batch is None
        self.group_translate.setVisible(count > 1)
        self.group_translate.setEnabled(idle and count > 1)
        self.anchor_rotation.setEnabled(idle and count == 1)
        cast = selected_cast(self) if count > 1 else []
        self.freeze_cast.setVisible(len(cast) > 1)
        self.freeze_cast.setEnabled(idle and len(cast) > 1
                                    and all(self.rows.get(actor["id"], {}).get("sourceSHA256") for actor in cast))
        records = self.cast_pose_records(cast)
        is_vrm = bool((item := self.selected_object()) and Path(item["asset"]).suffix.lower() == ".vrm")
        batch = len(records) > 1
        self.save_pose.setVisible(is_vrm or batch)
        self.save_pose.setEnabled(idle and (batch or selected_pose(self, include_rest=True) is not None))
        self.save_pose.setText(f"批量保存 {len(records)} 位人物姿势…" if batch else "保存所选人物姿势与表情…")
        self.save_pose.setToolTip(
            "每位已载入的所选 VRM 单独保存其当前包括默认姿势；不复制模型或发束物理。"
            if batch else "保存当前可见的作者骨骼、网格表情和该演员的锚点；不包含发束物理或原模型。")
        editable = any("appearanceSlot" in row for row in info.get("materials", ()))
        self.edit_material.setVisible(editable)
        self.edit_material.setEnabled(editable and bool(info.get("proxy")) and idle)
        if editable:
            subjects = self.material_edit_subjects()
            if len(subjects) > 1:
                self.edit_material.setText(f"编辑 {len(subjects)} 个同源实例的材质…")
                self.edit_material.setToolTip("只同步这次调整的参数，不改异源物体或未调整的参数。")
            else:
                self.edit_material.setText("编辑主选物体的材质…" if count > 1 else "编辑此物体的材质…")
                self.edit_material.setToolTip("只改变主选物体；其它物体不变。" if count > 1 else "")

    def cast_pose_records(self, cast):
        return [record for actor in cast if (record := actor_pose(self, actor, include_rest=True))] if len(cast) > 1 else []

    def choose_save_pose(self):
        records = self.cast_pose_records(selected_cast(self))
        if len(records) > 1:
            save_cast_poses(self, records, object_png_stem)
        else:
            save_selected(self)

    def material_edit_subjects(self):
        primary = self.selected_object()
        if primary is None:
            return set()
        subjects = {primary["id"]}
        selected = self.selected_ids()
        if primary["id"] not in selected or len(selected) == 1:
            return subjects
        identity = self.rows.get(primary["id"], {}).get("sourceSHA256")
        if identity and identity == self.expected_source(primary):
            # Slot identifiers belong to the exact authored model. A similarly
            # named material in an unrelated asset is not the same slot.
            subjects.update(item["id"] for item in self.objects if item["id"] in selected
                            and self.expected_source(item) == identity
                            and self.rows.get(item["id"], {}).get("sourceSHA256") == identity)
        return subjects

    def choose_group_translation(self):
        targets = self.selected_ids()
        if len(targets) < 2 or self.import_batch is not None:
            return
        self.finish_for_view_change()
        before = self.object_state()
        dialog = GroupTranslationDialog(self, len(targets))
        if not dialog.exec() or not any(delta := dialog.delta()):
            return
        objects, primary = deepcopy(before)
        for item in objects:
            if item["id"] in targets:
                item["translationM"] = [value + shift if shift else value
                                        for value, shift in zip(item["translationM"], delta)]
        self.record(f"整体平移 {len(targets)} 个物体", before, (objects, primary),
                    selections=(targets, targets))

    def choose_material(self):
        item = self.selected_object()
        materials = [row for row in self.rows.get(self.selection, {}).get("materials", ())
                     if "appearanceSlot" in row]
        if item is None or not materials or self.import_batch is not None:
            return
        self.finish_for_view_change()
        before = self.object_state()
        source_objects = self.objects
        subjects = self.material_edit_subjects()
        selected = self.selected_ids()
        previous = item.get("materialOverrides", {})
        other = [row.get("materialOverrides", {}) for row in self.objects
                 if row["id"] in subjects and row["id"] != item["id"]]
        identity = self.rows[item["id"]].get("sourceSHA256")
        dialog = MaterialDialog(self, materials, previous, self.section, other,
                                source_identity=identity if identity == self.expected_source(item) else None)
        def revised_materials():
            result = {}
            for current in before[0]:
                if current["id"] in subjects:
                    original = current.get("materialOverrides", {})
                    revised = original.copy()
                    dialog.apply_to(revised)
                    if revised != original:
                        result[current["id"]] = revised
            return result

        def preview():
            if self.objects is source_objects:
                self.show_material_preview(revised_materials() if dialog.preview.isChecked() else {})

        dialog.draft_changed.connect(preview)
        try:
            accepted = dialog.exec_() == dialog.Accepted
        finally:
            self.show_material_preview({})
        if not accepted or self.objects is not source_objects:
            return
        changes = revised_materials()
        if not changes:
            return
        objects, primary = before
        revised = [self.with_material_overrides(current, changes) for current in objects]
        title = f"编辑 {len(subjects)} 个同源实例的材质" if other else "编辑物体材质"
        self.record(title, before, (revised, primary), selections=(selected, selected))

    @staticmethod
    def with_material_overrides(item, overrides):
        if item["id"] not in overrides:
            return item
        item = dict(item)
        if revised := overrides[item["id"]]:
            item["materialOverrides"] = revised
        else:
            item.pop("materialOverrides", None)
        return item

    def show_material_preview(self, overrides):
        if self.material_preview != overrides:
            self.material_preview = overrides
            self.render_soon()

    def show_mouth(self, mouth):
        coords = ", ".join(f"{1000 * p:.2f}" for p in mouth["position_m"])
        inward = ", ".join(f"{v:.3g}" for v in mouth["inward"])
        self.materials.setText(f"真实气嘴 · ({coords}) mm\n入颈方向 ({inward})")

    def select_section(self):
        if self.section == self.sections.currentData():
            return
        self.section = self.sections.currentData()
        self.layout_revision += 1
        self.show_details()
        self.render_soon()

    def transform(self, key, axis, value):
        item = self.selected_object()
        if item is None:
            return
        identity = (item["id"], key, axis)
        if self.transform_draft is not None and self.transform_draft[0] != identity:
            self.finish_transform()
            item = self.selected_object()
        if self.transform_draft is None:
            self.transform_draft = (identity, self.object_state(), self.selected_ids())
        item[key][axis] = value / 1000.0 if key == "translationM" else value
        if self.editing_camera["focusM"] is None:
            self.layout_revision += 1  # A fit from before the move no longer applies.
        self.changed()
        self.history_actions()
        self.render_soon()

    def finish_transform(self):
        if self.transform_draft is None:
            return
        (identity, key, axis), before, picked = self.transform_draft
        self.transform_draft = None
        action = "位移" if key == "translationM" else "旋转"
        after = self.object_state()
        self.record(f"{'XYZ'[axis]} {action}", before, after, selections=(picked, picked), already_applied=True)
        if before != after:
            self.queue_surface_follow({identity})

    def choose_asset(self):
        paths, _ = QFileDialog.getOpenFileNames(self, "添加静态模型", "", STAGE_MODELS)
        if paths:
            self.begin_import([Path(path) for path in paths])

    def choose_scenery(self, *, subset=False):
        if self.import_batch is not None:
            self.report("正在导入上一批模型，完成后可再加入布景。")
            return
        folder = str(self.path.parent) if self.path else ""
        paths, _ = QFileDialog.getOpenFileNames(self, "选择物体与摆位所在的静态场景", folder, STAGE_FILTER)
        if not paths:
            return
        sources = []
        for filename in paths:
            path = Path(filename)
            document = self.read_stage(path)
            if document is None:
                self.report(f"打不开 {path.name}；未加入这批布景。")
                return
            if document["objects"]:
                sources.append((path, {key: document[key] for key in ("objects", "selection", "selectedObjectIds")
                                       if key in document}))
        if not sources:
            self.report("所选场景内没有物体；当前场景未改变。")
            return
        chosen = None
        if subset or len(sources) > 1:
            dialog = ScenerySelectionDialog(self, sources, object_name, check_all=not subset)
            if not dialog.exec():
                return
            chosen = dialog.chosen()
        new = []
        primary = None
        for group, (_, document) in enumerate(sources):
            objects = [item for item in document["objects"] if chosen is None or (group, item["id"]) in chosen]
            if not objects:
                continue
            ids = {item["id"]: str(uuid.uuid4()).upper() for item in objects}
            new.extend(self.new_instance(item, ids[item["id"]]) for item in objects)
            if primary is None:
                primary = ids.get(document.get("selection"), ids[objects[0]["id"]])
        if new:
            self.finish_for_view_change()
            self.append_scenery(new, primary)
            self.report(f"已加入 {len(new)} 个独立物体及原摆位，可一次撤回。失链原件可按物体重联。")

    def append_scenery(self, objects, primary, *, title="从场景导入物体与摆位"):
        # A new window may already have drawn its blank default view. Fit
        # first content like ordinary file import, not instead of a saved shot.
        fitting = self.first_import_needs_fit()
        if fitting:
            self.history.beginMacro(title)
        self.record(title, self.object_state(), (self.objects + objects, primary),
                    selections=(self.selected_ids(), {item["id"] for item in objects}), restore_part=self.section)
        if fitting:
            self.fit()
            self.history.endMacro()
            self.history_actions()

    @staticmethod
    def new_records(sources):
        return [{"id": str(uuid.uuid4()).upper(), "asset": str(source.absolute()),
                 "translationM": [0.0, 0.0, 0.0], "rotationDegrees": [0.0, 0.0, 0.0]}
                for source in sources]

    def insert_builtin_prop(self, tag):
        if self.import_batch is not None:
            return
        self.finish_for_view_change()
        camera = self.editing_camera
        focus, span = camera.get("focusM"), camera.get("fitSpanM")
        row, = self.new_records([original_path(tag)])
        row.update(builtinProp=tag, displayName=PRESETS[tag])
        if self.objects and focus is not None and span:
            # Start halfway between the eye and the current focus, rather
            # than at a distant world origin or inside the focused object.
            back, _, _ = view_basis(camera["angles"])
            row["translationM"] = [p + span * axis for p, axis in zip(focus, back)]
        self.begin_asset_lookup({"duplicates": True, "existing": [], "candidates": [row],
                                 "modelItems": {"added": [], "skipped": []}},
                                "正在将预设物体放入当前构图…")

    def begin_import(self, sources, *, poses=()):
        if self.import_batch is not None:
            self.report("正在导入上一批模型，完成后可继续拖入。")
            return
        if poses and not pose_tool_available(self):
            return
        existing = [{"asset": item["asset"], "sourceSHA256": self.expected_source(item)} for item in self.objects]
        batch = {"duplicates": self.duplicates.isChecked(), "existing": existing,
                 "candidates": self.new_records(sources), "dropPoses": [str(path) for path in poses]}
        if not poses:
            batch["modelItems"] = {"added": [], "skipped": []}
        self.begin_asset_lookup(batch, f"正在读取 {len(sources)} 个文件；现有场景保持不动。")

    def cancel_model_import(self):
        if self.import_batch is None or "modelItems" not in self.import_batch:
            return False
        self.import_failed("已取消这批模型导入，当前场景和历史保持原样。")
        self.render_soon()
        return True

    def missing_source_ids(self, identity):
        return [item["id"] for item in self.objects
                if self.rows.get(item["id"], {}).get("error") and self.expected_source(item) == identity]

    def known_model_sources(self):
        return [{**item, "sourceSHA256": identity} for item in self.objects
                if (identity := self.expected_source(item))]

    def missing_model_sources(self, *, check_paths=False):
        return [item for item in self.known_model_sources()
                if (self.rows.get(item["id"], {}).get("error")
                    or check_paths and not os.path.isfile(item["asset"]))]

    def choose_relink_batch(self):
        if self.import_batch is not None:
            return
        missing = self.missing_model_sources()
        if not missing:
            return
        paths, _ = QFileDialog.getOpenFileNames(self, "选择已迁址的原模型", self.relink_directory(missing[0]["asset"]),
                                                STAGE_MODELS)
        if paths:
            self.begin_asset_lookup(
                {"relink": [item["id"] for item in missing], "duplicates": True, "candidates": missing,
                 "relocatedSources": [str(Path(path).absolute()) for path in paths]},
                "正在按原件内容重联多个模型；不改位姿或可用实例。")

    def choose_scene_resource_folder(self):
        if self.import_batch is not None:
            return
        # The live mesh can still be correct when its linked path is missing
        # or now points at a different model. Check links in the search worker,
        # not by hashing on the editor event loop or by trusting a warm row.
        models = [{**item, "unavailable": bool(self.rows.get(item["id"], {}).get("error"))}
                  for item in self.known_model_sources()]
        resources = []
        if photo := self.background.reference:
            fields = {key: photo[key] for key in ("asset", "sourceSHA256")}
            if not photo.get("embeddedPhoto") and self.background.recovery() == "photo":
                resources.append({"id": "photo", **fields})
            if linked := photo.get("depthEdit"):
                try:
                    self.background.depth.record_path(linked)
                except (OSError, ValueError):
                    resources.append({"id": "depth", "asset": linked["asset"], "sourceSHA256": linked["sourceSHA256"],
                                      "photoSHA256": photo["sourceSHA256"]})
        environment = self.lights.environment
        if (record := environment.value) and (environment.error or not Path(record["asset"]).is_file()):
            resources.append({"id": "environment", "asset": record["asset"], "sourceSHA256": record["sourceSHA256"]})
        for actor in self.objects:
            identity = self.expected_source(actor)
            for field in MOTION_FRAME_FIELDS:
                if (frame := actor.get(field)) and frame["actorSHA256"] == identity:
                    resources.append({"id": f"{actor['id']}:{field}", "actorId": actor["id"], "motionField": field,
                                      "frame": frame, "asset": frame["asset"], "sourceSHA256": frame["sourceSHA256"],
                                      "label": f"{object_name(actor)} · {'骨骼动作' if frame['effect'] == 'bones' else '表情动作'}"})
        if not models and not resources:
            self.report("当前没有可按原件指纹从文件夹恢复的模型、原背景、深度修正、全景环境光或已用 VRM 动作。")
            return
        folder = QFileDialog.getExistingDirectory(
            self, "选择迁移场景原件所在的文件夹", self.relink_directory((resources or models)[0]["asset"]))
        if folder:
            self.begin_folder_lookup(folder, models, resources=resources)

    def choose_relink_folder(self):
        if self.import_batch is not None or not (missing := self.missing_model_sources()):
            return
        folder = QFileDialog.getExistingDirectory(self, "选择包含迁移原件的文件夹",
                                                  self.relink_directory(missing[0]["asset"]))
        if folder:
            self.begin_folder_lookup(folder, missing)

    def begin_folder_lookup(self, folder, objects, resources=None):
        if self.folder_search is not None:
            self.report("正在查找上一批原件；可以继续编辑当前场景。")
            return
        process = self.folder_search = QProcess(self)
        request = {"relocatedFolder": str(Path(folder).absolute()), "candidates": objects,
                   **({"sceneResources": resources} if resources is not None else {})}

        def started():
            process.write(json.dumps(request).encode())
            process.closeWriteChannel()

        def finished(code, status):
            if self.folder_search is not process:
                return
            if save := self.pending_folder_save():
                request["saveWhenImported"] = save
            self.folder_search = None
            try:
                if code or status != QProcess.NormalExit:
                    raise ValueError(process.errorString())
                result = json.loads(bytes(process.readAllStandardOutput()))
            except ValueError as error:
                self.report_import(request, f"未能查找文件夹中的原件：{error} 当前场景未改。", committed=False)
                return
            finally:
                process.deleteLater()
            # Edits or Undo may have changed targets while the folder was read.
            prior = {item["id"]: (item["asset"], item["sourceSHA256"]) for item in objects}
            invalid = set(result["unavailableModelIds"])
            sources = (self.known_model_sources() if resources is not None
                       else self.missing_model_sources(check_paths=True))
            current = [item for item in sources if item["id"] in invalid
                       and prior.get(item["id"]) == (item["asset"], item["sourceSHA256"])]
            if not current and not resources:
                self.report_import(request, "查找结束；没有仍需恢复的场景原件。", committed=False)
                return
            self.begin_asset_lookup({**request, "candidates": current, "relink": [item["id"] for item in current],
                                     "duplicates": True, "folderMatches": result["matches"]},
                                    "正在核验找到的原件，暂不改动场景。")

        process.started.connect(started)
        process.finished.connect(finished)
        process.errorOccurred.connect(lambda error: finished(1, QProcess.CrashExit)
                                      if error == QProcess.FailedToStart else None)
        process.start("nice", ["-n", "5", sys.executable, str(Path(__file__).with_name("stage_folder_relink.py"))])
        self.report("正在后台查找原件；可继续摆位，也可撤回此前的工作。")

    def cancel_folder_lookup(self):
        process, self.folder_search = self.folder_search, None
        if process is not None:
            process.blockSignals(True)
            process.kill()
            process.waitForFinished()
            process.deleteLater()

    def choose_relink(self, *, all_missing=False):
        prior = self.selected_object()
        identity = self.expected_source(prior) if prior else None
        if not identity or self.import_batch is not None:
            return
        related = self.missing_source_ids(identity)
        if prior["id"] not in related:
            return
        targets = related if all_missing else [prior["id"]]
        title = "定位这些失链实例共用的原模型" if len(targets) > 1 else "定位这个物体的原模型"
        source, _ = QFileDialog.getOpenFileName(self, title,
                                                self.relink_directory(prior["asset"]), STAGE_MODELS)
        if source:
            self.relink_from_path(identity, targets, source)

    def relink_from_path(self, identity, targets, source):
        path = str(Path(source).absolute())
        candidates = [{**item, "asset": path, "sourceSHA256": identity}
                      for item in self.objects if item["id"] in targets]
        self.begin_asset_lookup({"relink": targets, "duplicates": True, "candidates": candidates},
                                "正在核对原件；位姿和选择保持不动。")

    def begin_asset_lookup(self, batch, message):
        if self.folder_search is not None:
            self.report("正在查找场景原件；已查找完后可导入其他模型或姿势。")
            return
        self.flush_transform()
        self.import_batch = {"transaction": str(uuid.uuid4()), **batch}
        self.history_actions()
        self.show_details()
        self.report(message)
        if self.ready:
            self.send_import()

    def send_import(self):
        batch = self.import_batch
        if "modelItems" in batch:
            parts = batch["modelItems"]
            candidate = len(parts["added"]) + len(parts["skipped"])
            # One file is in flight; cancellation can just discard its reply
            # and leave any later files unread. This uses the existing renderer.
            batch = {key: value for key, value in batch.items() if key != "modelItems"}
            batch.update(candidates=batch["candidates"][candidate:candidate + 1], keepPrepared=candidate > 0)
        if "saveWhenImported" in batch:
            batch = {key: value for key, value in batch.items() if key != "saveWhenImported"}
        self.loader.write((json.dumps({"import": batch}) + "\n").encode())

    def import_failed(self, message):
        batch = self.import_batch
        self.import_batch = None
        self.history_actions()
        self.show_details()
        self.report_import(batch, message, committed=False)

    def report_import(self, batch, message, *, committed):
        save = (batch or {}).get("saveWhenImported")
        if save is None:
            self.report(message)
        elif not committed:
            self.report(f"{message} 等待中的保存未写入文件。")
        else:
            self.report(message)
            if save == "copy":
                written = self.choose_save_copy()
            else:
                written = self.choose_save() if save == "as" else self.save_current()
            if written:
                self.report(f"{self.statusBar().currentMessage()} {message}")

    def finish_scene_resource_folder(self, batch, result, added, failed):
        requested = {item["id"]: item for item in batch["sceneResources"]}
        recovered = result.get("resources", {})
        names = {"photo": "原背景", "depth": "深度修正", "environment": "全景环境光"}
        failed.extend(f"{requested[key].get('label') or names[key]}：{reason}"
                      for key, reason in result.get("skippedResources", {}).items())
        before = self.object_state()
        reference = deepcopy(self.background.reference)
        environment = deepcopy(self.lights.environment.value)
        paths = {item["id"]: {key: item[key] for key in ("asset", "sourceSHA256")} for item in added}
        objects = {item["id"]: {**item, **paths.get(item["id"], {})} for item in self.objects}
        found, motion_links = [], 0
        for key, path in recovered.items():
            expected = requested[key]
            if field := expected.get("motionField"):
                actor = objects.get(expected["actorId"])
                if actor is not None and actor.get(field) == expected["frame"]:
                    actor[field] = {**actor[field], "asset": path}
                    motion_links += 1
                else:
                    failed.append(f"{expected['label']}：查找期间当前动作已改变")
                continue
            current = {"photo": reference, "depth": (reference or {}).get("depthEdit"),
                       "environment": environment}[key]
            if (not current or current["asset"] != expected["asset"] or current["sourceSHA256"] != expected["sourceSHA256"]
                    or (key == "depth" and reference["sourceSHA256"] != expected["photoSHA256"])
                    or (key == "photo" and current.get("embeddedPhoto"))):
                failed.append(f"{names[key]}：查找期间当前资源或链接已改变")
                continue
            current["asset"] = path
            found.append(names[key])

        objects = list(objects.values())
        if added:
            found.insert(0, f"{len(added)} 个物体")
        if motion_links:
            found.append(f"{motion_links} 条动作引用")
        committed = objects != self.objects or bool(found)
        if committed:
            self.history.beginMacro("从文件夹恢复场景原件")
            if objects != self.objects:
                selected = self.selected_ids()
                self.record("重联模型及动作原件", before, (objects, self.selection), selections=(selected, selected))
            if reference != self.background.reference:
                self.background.record("重联照片资源", reference)
            if environment != self.lights.environment.value:
                self.lights.environment.record("重联原全景环境光", environment)
            self.history.endMacro()
        report = ("已恢复" + "、".join(found) + "；可一次撤回。" if found else "未恢复场景原件。")
        if failed:
            report += "未恢复：" + "；".join(failed)
        self.history_actions()
        self.show_details()
        self.render_soon()
        self.report_import(batch, report, committed=committed)

    def finish_import(self, result):
        if self.import_batch is None or result["transaction"] != self.import_batch["transaction"]:
            return
        batch = self.import_batch
        if "modelItems" in batch:
            parts = batch["modelItems"]
            for kind in ("added", "skipped"):
                parts[kind].extend(result[kind])
            if len(parts["added"]) + len(parts["skipped"]) < len(batch["candidates"]):
                if self.pending and self.presented_view is not None and not self.viewport.size().isEmpty():
                    # Give the existing scene one real frame at the file boundary.
                    # Do not publish the prepared models or make continued input
                    # postpone the rest of the import indefinitely.
                    batch["viewBetweenModels"] = True
                    self.render()
                else:
                    self.send_import()
                return
            result = parts
        self.flush_transform()
        if "poses" in batch:
            self.import_batch = None
            self.finish_pose_import(batch, result)
            return
        relink = batch.get("relink")
        relocated_folder = "relocatedFolder" in batch
        candidates = {item["id"]: item for item in batch["candidates"]}
        added = []
        for matched in result["added"]:
            prior = candidates[matched["id"]]
            added.append({**prior, "asset": matched.get("asset", prior["asset"]), "sourceSHA256": matched["sourceSHA256"]})
        failed = [f"{Path(candidates[row['id']]['asset']).name}：{row['reason']}" for row in result["skipped"]]
        if files := batch.get("dropPoses"):
            # Stay in the same import while the chooser is up; a pending
            # frame would discard the renderer's prepared but unpublished models.
            request = pose_request(self, files, self.objects + added)
            if self.import_batch is not batch:
                return
            if request is not None:
                if "saveWhenImported" in batch:
                    request["saveWhenImported"] = batch["saveWhenImported"]
                self.begin_asset_lookup({**request, "staged": {"added": added, "failed": failed}},
                                        "正在核对模型与姿势；本批次尚未改动场景。")
            else:
                self.import_batch = None
                self.history_actions()
                self.show_details()
                self.render_soon()
                self.report_import(batch, self.statusBar().currentMessage(), committed=False)
            return
        self.import_batch = None
        if "replaceModel" in batch:
            committed, report = self.finish_model_replacement(batch, result["added"], failed)
            self.history_actions()
            self.show_details()
            self.render_soon()
            self.report_import(batch, report, committed=committed)
            return
        if "sceneResources" in batch:
            self.finish_scene_resource_folder(batch, result, added, failed)
            return
        if added and relink:
            ready = {item["id"]: item for item in added}
            before = self.object_state()
            objects = [{**item, "asset": match["asset"], "sourceSHA256": match["sourceSHA256"]}
                       if (match := ready.get(item["id"])) else item for item in self.objects]
            title = ("从文件夹重联原模型" if relocated_folder else
                     "重联多个原模型" if batch.get("relocatedSources") else
                     "重联同源失链实例" if len(ready) > 1 else "重联原模型")
            current_selection = self.selected_ids()
            self.record(title, before, (objects, self.selection), selections=(current_selection, current_selection))
        elif added:
            self.commit_import(added)
        if relink:
            if not added:
                report = "未重联：" + "；".join(failed)
            elif failed:
                report = f"已重联 {len(added)} 个，未重联 {len(failed)} 个：" + "；".join(failed)
            elif relocated_folder or batch.get("relocatedSources"):
                report = f"已重联 {len(added)} 个实例，位姿、锚点和选择保持原样。"
            elif len(relink) > 1:
                report = f"已重联 {len(relink)} 个同源实例，位姿、锚点和选择保持原样。"
            else:
                report = "已重联原模型，位姿和选择保持原样。"
        else:
            report = f"已导入 {len(added)} 件"
            if failed:
                report += f"；未导入 {len(failed)} 件： " + "；".join(failed)
        self.history_actions()
        self.show_details()
        self.render_soon()
        self.report_import(batch, report, committed=bool(added))

    def finish_pose_import(self, batch, result):
        staged = batch.get("staged")
        committed = False
        if "poseError" in result:
            kind = "整批未导入" if staged is not None else "未恢复 VRM 姿势"
            report = f"{kind}：{result['poseError']}"
        else:
            imported = staged["added"] if staged is not None else []
            edits = {job["id"]: job for job in batch["poses"] if job["id"] in result["posed"]}
            faces = set(result["liveFaces"])
            pivots = result["poseAnchorPivots"]

            def restore(item):
                key = item["id"]
                if (job := edits.get(key)) is None:
                    return item
                restored = (dict(item) if job.get("anchorOnly") else
                            restore_actor(item, job["portablePose"], live_expression=key in faces))
                if any(field in job for field in MOTION_FRAME_FIELDS):
                    apply_motion_fields(restored, job)
                if key in pivots:
                    restored["anchor"] = stage_anchor.restored_anchor(item, pivots[key], job["restoredActorAnchor"])
                return restored

            after = [restore(item) for item in self.objects + imported]
            committed = after != self.objects
            only_anchors = bool(edits) and all(job.get("anchorOnly") for job in edits.values())
            title = batch.get("poseTitle") or ("导入模型和姿势" if staged is not None else
                    "恢复人物锚点" if only_anchors else "恢复 VRM 姿势与表情")
            fitting = bool(imported and self.first_import_needs_fit())
            if fitting:
                self.history.beginMacro(title)
            primary = imported[-1]["id"] if imported else self.selection
            selected = self.selected_ids()
            self.record(title, self.object_state(), (after, primary),
                        selections=(selected, {primary} if imported else selected))
            if fitting:
                self.fit()
                self.history.endMacro()
            if batch.get("poseTitle"):
                report = f"已{batch['poseTitle']}，可一次撤回。"
            elif staged is not None:
                report = f"已添加 {len(imported)} 件模型并恢复 {len(edits)} 位演员，可一次撤回。"
            elif only_anchors:
                report = f"只恢复 {len(edits)} 位演员的锚点；现有姿势和表情不变。"
            else:
                report = f"已恢复 {len(edits)} 位演员的快照，可一次撤回。"
            if staged and staged["failed"]:
                report += " 未导入模型：" + "；".join(staged["failed"])
        self.history_actions()
        self.show_details()
        self.render_soon()
        self.report_import(batch, report, committed=committed)

    def add_asset(self, source):
        return self.add_assets([source])[-1]

    def add_assets(self, sources):
        self.flush_transform()
        records = self.new_records(sources)
        self.commit_import(records)
        return [item["id"] for item in records]

    def first_import_needs_fit(self):
        # An empty saved scene can be a deliberately framed template, not an
        # untitled canvas requesting an automatic camera on the first import.
        original_camera = (self.clean_document or {}).get("camera", {})
        return not self.objects and (self.path is None or original_camera.get("focusM") is None)

    def commit_import(self, new):
        before = self.object_state()
        primary = new[-1]["id"]
        fitting = self.first_import_needs_fit()
        if fitting:
            self.history.beginMacro("添加物体")
        self.record("添加物体", before, (self.objects + new, primary),
                    selections=(self.selected_ids(), {item["id"] for item in new}))
        if fitting:
            self.fit()
            self.history.endMacro()
            self.history_actions()

    def remove_selected(self):
        if self.import_batch is not None:
            return
        if not self.objects_list.hasFocus() and (context := self.pending_viewport_selection()) is not None:
            if self.pending_selection_remove is None:
                self.pending_selection_remove = context, None
                self.report("正在确认刚点选的物体；随后移除所选物体。")
            return
        self.remove_objects(self.selected_ids())

    def remove_objects(self, targets):
        if self.import_batch is not None or not targets:
            return
        self.viewport.finish_anchor()
        self.viewport.finish_handle()
        self.flush_transform()
        remaining = [item for item in self.objects if item["id"] not in targets]
        removed = len(self.objects) - len(remaining)
        if not removed:
            return
        selected = self.selected_ids()
        after_selected = selected - targets
        primary = self.selection
        if primary in targets:
            primary = next((item["id"] for item in remaining if item["id"] in after_selected), None)
            if primary is None and remaining:
                # An automatic fallback should not cancel an explicit local
                # view while another visible actor remains in that scope.
                fallback = remaining
                if self.local_object_ids is not None:
                    fallback = self.visible_objects(self.local_object_ids - targets) or remaining
                eligible = {item["id"] for item in fallback}
                prior_row = next(i for i, item in enumerate(self.objects) if item["id"] == self.selection)
                primary = next((item["id"] for item in self.objects[prior_row + 1:] if item["id"] in eligible),
                               fallback[-1]["id"])
        if primary is not None:
            after_selected.add(primary)
        name = "移除物体" if removed == 1 else f"移除 {removed} 个物体"
        self.record(name, self.object_state(), (remaining, primary), selections=(selected, after_selected),
                    restore_part=self.section if primary != self.selection else None)

    def set_camera_roll(self, angle):
        self.finish_for_view_change()
        angle = -180 if angle == 180 else angle
        if angle == self.camera.get("rollDegrees", 0):
            return
        target = dict(self.camera)
        if angle:
            target["rollDegrees"] = angle
        else:
            target.pop("rollDegrees", None)
        self.history.push(CameraEdit(self, "旋转摄影画幅", self.camera, target))
        self.history_actions()

    def set_focus_range(self, options):
        self.viewport.finish_camera()
        self.flush_transform()
        before = self.camera
        if before.get("focusRange") != options:
            self.history.push(CameraEdit(self, "手动焦内范围与光圈", before, {**before, "focusRange": options}))
            self.history_actions()

    def recall_camera(self, name, camera, output_framing=None):
        if self.composition_monitor is None:
            self.leave_axis_view()
        self.viewport.finish_handle()
        self.viewport.finish_anchor()
        self.viewport.finish_camera()
        self.flush_transform()
        edit = CameraEdit(self, f"切换机位：{name}", self.camera, camera, output_framing=output_framing)
        if self.camera != camera or edit.include_framing and edit.before_frame != edit.after_frame:
            self.history.push(edit)
            self.history_actions()

    def record_camera(self, title, before):
        if self.inspection_camera is None and before != self.camera:
            self.history.push(CameraEdit(self, title, before, self.camera))
        self.history_actions()

    def fit(self):
        self.viewport.finish_camera()
        self.flush_transform()
        target = {**self.editing_camera, "focusM": None, "fitSpanM": None, "zoom": 1.0}
        label = "适合当前可见物体" if self.local_object_ids is not None else "适合所有物体"
        self.fit_view_camera(label, target)

    def fit_view_camera(self, label, target):
        if target == self.editing_camera:
            return
        if self.inspection_camera is not None:
            self.install_inspection_camera(target)
            self.render_soon(direct_camera=True)
        else:
            self.history.push(CameraEdit(self, label, self.camera, target))
            self.history_actions()

    def loaded_selected(self):
        selected = self.selected_ids()
        return [(item, proxy) for item in self.objects if item["id"] in selected
                and (proxy := self.rows.get(item["id"], {}).get("proxy")) is not None]

    def selected_framing_waits_for_photo(self, camera=None):
        editor = camera is None
        camera = self.editing_camera if editor else camera
        return camera.get("focalLengthMM") is not None and self.framing.awaiting_photo_frame(editor=editor)

    def describe_frame_selected(self):
        waiting = self.selected_framing_waits_for_photo()
        self.frame_selected_action.setEnabled(not waiting and bool(self.loaded_selected()))
        self.frame_selected_action.setToolTip(
            "等待原背景确定自动画幅，再按真实画幅聚焦。" if waiting else
            "将视口取景对准已载入的选中物体，不改焦段、焦内距离或输出画幅大小。")

    def fit_selected(self):
        if self.import_batch is not None:
            return
        if self.selected_framing_waits_for_photo():
            self.report("原背景还在载入；待自动画幅就绪后再聚焦所选物体。")
            return
        self.viewport.finish_handle()
        self.viewport.finish_anchor()
        self.viewport.finish_camera()
        self.flush_transform()
        target = self.selected_camera_target(self.editing_camera, editor=True)
        if target is not None:
            self.fit_view_camera("聚焦所选物体", target)

    def selected_camera_target(self, camera, *, editor=False):
        subjects = [(item, proxy) for item, proxy in self.loaded_selected() if not item.get("hidden")]
        if not subjects:
            self.report("请先选取在场景中显示且已载入的物体再聚焦。")
            return None
        bounds = [stage_world_bounds(proxy["pivot"], item, proxy["bounds"]) for item, proxy in subjects]
        combined = [(min if edge % 2 == 0 else max)(box[edge] for box in bounds) for edge in range(6)]
        target = {**camera, "zoom": 1.0}
        centre, span = fit_scene_bounds(target, combined, *self.framing.resolution(editor=editor))
        if span == 0:
            return None
        return {**target, "focusM": centre, "fitSpanM": span}

    def rotate_by(self, yaw, pitch, *, direct_camera=False):
        if not (yaw or pitch):
            return
        camera = self.editing_camera
        angles = camera["angles"]
        # At an exact overhead view, turning left/right rotates the sheet
        # without jumping a degree away from the world axis.
        limit = 90 if self.inspection_camera is not None else 89
        next_angles = [(angles[0] + yaw) % 360, max(-limit, min(limit, angles[1] + pitch))]
        if next_angles == angles:
            return
        if self.observation_pivot_m is not None:
            camera["focusM"] = orbit_focus(camera, next_angles, self.observation_pivot_m)
        camera["angles"] = next_angles
        self.camera_motion(direct_camera)

    def pan_by(self, dx, dy, *, direct_camera=False):
        size = self.viewport.frame_rect()
        camera = self.editing_camera
        if not (dx or dy) or size.isEmpty() or camera.get("focusM") is None:
            return
        camera["focusM"] = panned_focus(camera, size.width(), size.height(), dx, dy)
        self.camera_motion(direct_camera)

    def zoom_by(self, step, *, direct_camera=False):
        if not step:
            return
        self.editing_camera["zoom"] *= 1.14 ** step
        self.camera_motion(direct_camera)

    def camera_motion(self, direct_camera):
        if self.inspection_camera is None:
            self.changed()
        self.render_soon(direct_camera=direct_camera)

    def inspect_surfaces(self, *, enclosure=False):
        self.surface_follow_timer.stop()
        self.surface_focus.clear()
        self.surface_check.start(self.check_records(), enclosure=enclosure)

    def check_records(self):
        return deepcopy([self.with_source_identity(item) for item in self.render_objects(self.objects)])

    def toggle_surface_follow(self, enabled):
        if enabled:
            # There is no automatic baseline yet. An unrelated primary
            # selection must not hide an already intersecting pair elsewhere.
            self.queue_surface_follow(item["id"] for item in self.objects)
        else:
            self.surface_follow_timer.stop()
            self.surface_focus.clear()
            if self.surface_check.automatic:
                self.surface_check.clear()
            else:
                self.surface_check.retire_worker()

    def queue_surface_follow(self, changed=()):
        if not self.surface_follow.isChecked():
            return
        self.surface_focus.update(changed)
        self.surface_focus.intersection_update(item["id"] for item in self.objects)
        if self.surface_focus and len(self.objects) > 1:
            self.surface_follow_timer.start()

    def run_surface_follow(self):
        if (self.transform_draft or self.viewport.handle_drag or self.viewport.anchor_drag
                or self.viewport.placement or self.import_batch is not None):
            return  # The next committed edit schedules it; never check in the middle of a gesture.
        if self.surface_check.process is not None:
            return  # Keep the requested baseline until the manual check is done.
        focus = self.surface_focus.intersection(item["id"] for item in self.objects)
        self.surface_focus.clear()
        if focus and len(self.objects) > 1:
            self.surface_check.start(self.check_records(), focus=focus)

    def refresh_surface_check(self):
        running = self.surface_check.process is not None
        enclosure = self.surface_check.enclosure_mode
        self.check_surfaces.setText("取消检查" if running and not enclosure else "检查相交")
        self.check_enclosures.setText("取消包覆检查" if running and enclosure else "检查完全包覆")
        self.check_surfaces.setEnabled(not running or not enclosure)
        self.check_enclosures.setEnabled(not running or enclosure)
        self.check_status.setText(self.surface_check.message)
        # Automatic checks can update other pairs without invalidating this
        # exact diagnostic. Keep its highlight and edit entry in that case.
        located = self.update_check_locations()
        if self.check_edit_pair:
            available = {item["id"] for item in self.objects}
            self.set_check_edit_pair(tuple(key for key in self.check_edit_pair if key in available))
        if self.located_pair not in located:
            self.located_pair = next((match for match in located if
                                      set(match[0]) == set(self.check_edit_pair)), None)
        self.refresh_surface_badges()
        self.viewport.update()
        if not running and self.surface_focus and not self.surface_follow_timer.isActive():
            self.queue_surface_follow()

    def update_check_locations(self):
        check = self.surface_check
        menu = self.check_locations.menu()
        menu.clear()
        names = {obj["id"]: self.check_actor_name(i, obj) for i, obj in enumerate(self.objects)}
        located = set()

        def add(label, a, b, tint, separator=" ↔ "):
            located.add(((a, b), tint))
            action = menu.addAction(f"{label}｜{names[a]}{separator}{names[b]}")
            action.triggered.connect(lambda _: self.locate_check_pair((a, b), tint))

        for a, b in check.crossings:
            add("表面相交", a, b, "#ff6f76")
        for a, b in check.touches:
            add("仅接触 · 未穿入", a, b, "#bdc9d6")
        for pair in check.enclosures:
            add("闭合网格包覆 · 内 → 外", pair["inside"], pair["outer"], "#74e7ff", " → ")
        for a, b in check.unresolved:
            label = "未判包覆（气嘴有开口）" if (a, b) in check.open_mouth else "未判包覆（无明确闭合内外）"
            add(label, a, b, "#ffc368")
        available = bool(menu.actions())
        self.check_locations.setVisible(available)
        self.open_check_results.setEnabled(available)
        return located

    @staticmethod
    def check_actor_name(index, obj):
        return f"{index + 1} · {object_name(obj)}".replace("&", "&&")

    def check_shortcut(self, name, shortcut, callback):
        action = QAction(name, self)
        action.setShortcut(shortcut)
        action.setEnabled(False)
        action.triggered.connect(callback)
        self.addAction(action)
        return action

    def open_check_menu(self):
        self.flush_transform()
        if self.check_locations.isVisible():
            self.check_locations.showMenu()

    def set_check_edit_pair(self, keys):
        self.check_edit_pair = keys
        self.edit_check_actor.setEnabled(bool(keys))
        self.check_pair_edit.setVisible(bool(keys))

    def choose_check_actor(self):
        self.flush_transform()
        if not self.check_edit_pair or self.import_batch is not None:
            return
        keys = self.check_edit_pair
        menu = QMenu(self.check_pair_edit)
        rows = {}
        preferred = None
        for index, obj in enumerate(self.objects):
            if obj["id"] in keys:
                action = menu.addAction(self.check_actor_name(index, obj))
                rows[action] = index
                if obj["id"] == self.selection:
                    preferred = action
        origin = self.check_pair_edit.mapToGlobal(QPoint(0, self.check_pair_edit.height()))
        chosen = menu.exec_(origin, preferred)
        if chosen in rows:
            self.objects_list.setCurrentRow(rows[chosen], QItemSelectionModel.ClearAndSelect)
            properties = self.workspace.properties
            properties.show()
            properties.raise_()
            field = self.fields["translationM", 0]
            properties.widget().ensureWidgetVisible(field)
            field.setFocus(Qt.ShortcutFocusReason)
            field.selectAll()
        menu.deleteLater()

    def locate_check_pair(self, keys, tint):
        self.finish_for_view_change()
        measured = self.surface_check.bounds
        if not all(key in measured for key in keys):
            return
        a, b = (measured[key] for key in keys)
        low = [min(a[i], b[i]) for i in (0, 2, 4)]
        high = [max(a[i], b[i]) for i in (1, 3, 5)]
        span = math.dist(low, high)
        if span == 0:
            return
        if self.check_return_view is None:
            if self.viewport_frame_for_save() is not None:
                self.check_save_frame = QImage(self.last_frame), self.presented_view, self.saved_preview_backdrop()
            self.check_return_view = (deepcopy(self.inspection_camera), self.local_object_ids,
                                      deepcopy(self.observation_pivot_m))
        if self.local_object_ids is not None and not self.local_object_ids.issuperset(keys):
            self.set_local_view(None)
            self.refresh_list()
            self.render_soon()
        center = [(lo + hi) / 2 for lo, hi in zip(low, high)]
        target = {**self.editing_camera, "focusM": center, "fitSpanM": span, "zoom": 1.0}
        if target.get("focalLengthMM") is not None:
            width, height = self.framing.resolution(editor=True)
            back, _, _ = view_basis(target["angles"])
            nearest = [c + axis * span / 2 for c, axis in zip(center, back)]
            # Fit even a telephoto view without changing its selected lens.
            target["zoom"] = min(1.0, vertical_half_span(target, width, height, nearest)
                                 / parallel_scale(target, width, height))
        # Borrow only this pair for visual diagnosis, never for scene output.
        self.check_revealed_ids = frozenset(item["id"] for item in self.objects
                                          if item["id"] in keys and item.get("hidden"))
        self.located_pair = (keys, tint)
        self.set_check_edit_pair(keys)
        self.install_inspection_camera(target)
        message = "检查视角。"
        if contact := self.surface_check.contact_points.get(keys):
            coordinates = " / ".join(f"{1000 * value:.2f}" for value in contact)
            message = f"原三角面交点（XYZ mm）：{coordinates}。"
        if self.check_revealed_ids:
            message += "仅在检查视角显示相关隐藏物体，摄影不变。"
        self.report(message + "Esc 返回检查前视图。")
        self.render_soon(direct_camera=True)

    def render_soon(self, *, direct_camera=False):
        affected = self.surface_check.pose_changed(self.objects)
        if affected:
            self.surface_focus.update(affected)
        self.viewport.repaint_motion_feedback()
        # Do not restart a deadline on every mouse event. Keep one render in
        # flight and replace only the queued view with the newest input.
        if self.in_flight or self.import_batch is not None:
            self.pending = True
        elif direct_camera or self.viewport.moves_scene_object():
            # Direct pointer camera and rigid object gestures skip the ordinary
            # UI debounce; a busy worker still takes only the newest view.
            if not self.timer.isActive() or self.timer.interval() != 0:
                self.timer.start(0)
        elif not self.timer.isActive():
            self.timer.start(IDLE_RENDER_MS)

    def visible_objects(self, ids=None):
        return [item for item in self.objects if not item.get("hidden") and (ids is None or item["id"] in ids)]

    @staticmethod
    def visibility_scope(objects, local_ids=None, *, reveal=()):
        if local_ids is None and not any(item.get("hidden") for item in objects):
            return None
        return sorted(item["id"] for item in objects if (not item.get("hidden") or item["id"] in reveal)
                      and (local_ids is None or item["id"] in local_ids))

    @staticmethod
    def render_objects(objects):
        editor_only = ("anchor", "displayName", "hidden")
        return [{k: v for k, v in item.items() if k not in editor_only}
                if any(field in item for field in editor_only) else item
                for item in objects]

    def view_request(self, *, preview_lights=True, editor=False, preview_materials=True):
        objects = self.render_objects(self.objects)
        if editor and preview_materials and self.material_preview:
            objects = [self.with_material_overrides(item, self.material_preview) for item in objects]
        preview, resolution = self.framing.preview_geometry(editor=editor)
        meshes, mesh_targets = self.lod.preview()
        return {"view": list(preview), "aspect": list(resolution),
                "objects": objects, "selection": self.selection, "section": self.section,
                "camera": self.editing_camera if editor else self.camera,
                "lights": self.lights.light_for_preview() if preview_lights else self.lights.lights,
                "studioLights": self.lights.studio_enabled, "environmentLight": self.lights.environment.value,
                "transparentPreview": self.background.image is not None,
                "previewMeshes": meshes, "previewMeshActors": mesh_targets,
                "visibleObjectIds": self.visibility_scope(self.objects, self.local_object_ids if editor else None,
                                                         reveal=self.check_revealed_ids if editor else ())}

    @staticmethod
    def visible_view(view):
        if view is None or (visible := view.get("visibleObjectIds")) is None:
            return view
        return {**view, "objects": [item for item in view["objects"] if item["id"] in visible]}

    def picking_view(self, *, photography=False, fixed_frame=None):
        view = self.view_request(editor=not photography)
        result = {key: view[key] for key in ("view", "aspect", "objects", "camera",
                                             "previewMeshes", "previewMeshActors", "visibleObjectIds")}
        if photography:
            result.update(photography=True, previewMeshes={}, previewMeshActors=None)
            if fixed_frame is not None:
                result.update(view=fixed_frame, fixedPhotoFrame=True)
        return result

    def current_picking_view(self, view):
        return self.picking_view(photography=view.get("photography", False),
                                 fixed_frame=view["view"] if view.get("fixedPhotoFrame") else None)

    def focus_pick_view(self):
        view = self.picking_view()
        if (self.last_frame is not None and self.presented_view is not None
                and all(self.presented_view.get(key) == value for key, value in view.items())):
            return deepcopy(view)
        return None

    def sample_camera_depth(self, view, pixel, receive):
        photography = view.get("photography", False)

        def sampled(result):
            surface = result["surfaces"][0] if photography and result.get("surfaces") else result
            receive(surface.get("pickedCameraDepthM"), result.get("error"))

        self.queue_viewport_pick(view, [pixel] if photography else pixel, extend=False, anchor=None, receive=sampled)

    def sample_portrait_surfaces(self, view, pixels, receive):
        self.queue_viewport_pick(view, pixels, extend=False, anchor=None, receive=receive)

    def discard_viewport_picks(self):
        self.finish_selection_actions()
        self.viewport_picks.clear()
        if self.sent_pick is not None:
            # A later direct manipulation targets its visible handle, not the
            # object from an earlier click. Still consume the worker reply.
            _, *request = self.sent_pick
            self.sent_pick = (None, *request)

    def viewport_pixel(self, view, point, *, canvas=None):
        if canvas is None:
            canvas = self.framing.canvas(view["aspect"])
        if not canvas.contains(point):
            return None
        width, height = view["view"]
        return (min(width - 1, int((point.x() - canvas.x()) * width / canvas.width())),
                min(height - 1, int((point.y() - canvas.y()) * height / canvas.height())))

    def observe_surface_at(self, point, global_point):
        if self.import_batch is not None:
            return
        view = self.focus_pick_view()
        if view is None:
            self.report("等当前视图显示后，再从可见原网格选观察中心。")
            return
        pixel = self.viewport_pixel(view, point)
        if pixel is None:
            return
        revision = self.layout_revision

        def receive(result):
            world, object_id = result.get("pickedWorldM"), result.get("pickedObject")
            records = {item["id"]: item for item in self.visible_objects(self.local_object_ids)}
            stack = [key for key in result.get("pickedStack", []) if key in records]
            if object_id is None and not stack:
                self.report(result.get("error") or "此处没有可作为观察中心的原网格。")
                return
            menu = QMenu(self.viewport)

            def current():
                if revision == self.layout_revision and view == self.focus_pick_view():
                    return True
                self.report("视图已变化，请从当前可见原网格重新选择。")
                return False

            if world is not None:
                action = menu.addAction("以此处为观察中心")

                def activate():
                    if not current():
                        return
                    self.finish_for_view_change()
                    self.install_inspection_camera(deepcopy(self.editing_camera), observation_pivot=world)
                    self.report("表面环绕：转动视角保持此点的画面位置。Esc 返回摄影机位。")
                    self.render_soon(direct_camera=True)

                action.triggered.connect(activate)
            if len(stack) > 1:
                choices = menu.addMenu("选择此处叠放的物体（从前到后）")
                choices.setToolTipsVisible(True)

                def choose(key):
                    if current():
                        self.apply_object_selection({key}, key)
                        self.report(f"已选中 {object_name(records[key])}；场景和隐藏状态未变。")

                for index, key in enumerate(stack, 1):
                    obj = records[key]
                    title = object_name(obj).replace("&", "&&")
                    entry = choices.addAction(f"{index}. {title}")
                    entry.triggered.connect(lambda _, key=key: choose(key))
                    entry.setToolTip(Path(obj["asset"]).name)
            if (target := object_id or (stack[0] if stack else None)) is not None:
                if menu.actions():
                    menu.addSeparator()
                self.populate_object_menu(menu, target)
            menu.aboutToHide.connect(menu.deleteLater)
            menu.popup(global_point)

        self.queue_viewport_pick(view, pixel, extend=False, anchor=None, receive=receive, stack=True)

    def pick_at(self, point, extend):
        if self.import_batch is not None or self.presented_view is None:
            return
        alignment = self.surface_snap.move is not None
        anchor = self.surface_anchor_target if not extend else None
        if alignment or anchor is not None:
            view = self.focus_pick_view() if alignment else self.picking_view()
            if view is None:
                self.report("等当前视图显示后，再从可见原网格点取。")
                return
            pixel = self.viewport_pixel(view, point)
            if pixel is not None:
                if alignment and not extend:
                    self.surface_snap.pick(view, pixel)
                elif not alignment:
                    self.queue_viewport_pick(view, pixel, extend=extend, anchor=anchor)
            return

        painted = self.viewport.painted_pick_image
        if painted is None:
            return
        presented, clip, image = painted
        if not clip.contains(point):
            return
        current = self.picking_view()
        view = {key: presented[key] for key in current}
        pixel = self.viewport_pixel(view, point, canvas=image)
        # A shrunken affine preview may show empty margins around the image.
        # Those are visibly empty, without a matching source raster pixel.
        if pixel is None:
            if not extend:
                self.discard_viewport_picks()
                self.apply_viewport_pick(None, False)
            return
        self.queue_viewport_pick(view, pixel, extend=extend, anchor=None, expected=current)

    def queue_viewport_pick(self, view, pixel, *, extend, anchor, receive=None, expected=None, stack=False):
        frozen = deepcopy(view)
        context = deepcopy(expected) if expected is not None and expected != view else frozen
        if stack:
            frozen = {**frozen, "pickStack": True}
        self.viewport_picks.append((self.layout_revision, frozen, context, pixel, extend, anchor, receive))
        if not self.in_flight:
            self.render()

    def apply_viewport_pick(self, object_id, extend):
        selected = self.selected_ids()
        primary = self.selection
        if not extend:
            selected, primary = ({object_id} if object_id else set()), object_id
        elif object_id is None:
            return
        elif object_id in selected:
            selected.remove(object_id)
            if primary == object_id:
                primary = next((item["id"] for item in self.objects if item["id"] in selected), None)
        else:
            selected.add(object_id)
            primary = object_id
        self.apply_object_selection(selected, primary)

    def apply_object_selection(self, selected, primary):
        if (selected, primary) == (self.selected_ids(), self.selection):
            return
        if primary != self.selection:
            self.section = None
        self.selection = primary
        self.lod.request_missing(early_selection=True)
        self.changed()
        self.refresh_list(selected_ids=selected)
        self.render_soon()

    def render(self):
        if not self.ready:
            return
        between_models = self.import_batch is not None and self.import_batch.get("viewBetweenModels")
        if self.in_flight or self.import_batch is not None and not between_models:
            self.pending = True
            return
        while self.viewport_picks and not between_models:
            revision, view, context, pixel, extend, anchor, receive = self.viewport_picks.popleft()
            if (revision != self.layout_revision or context != self.current_picking_view(context)
                    or (anchor is not None and anchor != self.surface_anchor_target)):
                self.finish_selection_actions(context)
                if receive is not None:
                    receive({"error": "画面已变化，请从当前画面重新取样。"})
                continue
            self.sent_pick = (revision, context, extend, self.selection, self.selected_ids(), anchor, receive)
            work = {**view, "objects": [self.with_source_identity(item) for item in view["objects"]],
                    "lights": self.lights.light_for_preview(), "studioLights": self.lights.studio_enabled,
                    "environmentLight": self.lights.environment.value, "pickAt": pixel}
            if view.get("photography"):
                work["pickSurfaces"] = work.pop("pickAt")
            elif anchor is not None or receive is not None:
                work.update(pickSurface=True, previewMeshes={})
            self.in_flight = True
            self.loader.write((json.dumps(work) + "\n").encode())
            return
        size = self.viewport.size()
        if size.isEmpty():
            return
        self.sent_view = deepcopy(self.view_request(editor=True))
        self.preview_pixels.prepare(*self.sent_view["view"])
        self.sent_revision = self.layout_revision
        self.in_flight, self.pending = True, False
        work = {**self.sent_view, "objects": [self.with_source_identity(item) for item in self.sent_view["objects"]],
                "rememberSingleRemoval": True}
        if self.lod.simplify_for_view(self.sent_view):
            work["editorSimpleShading"] = True
        if self.lod.geometry_profile == "motion" and self.lod.enabled and not self.viewport.moves_scene_object():
            # Retain a small native depth read from an already requested still
            # editor frame; never queue a second draw or touch photography.
            work["warmStationaryDepth"] = True
        if between_models:
            work["retainPreparedImports"] = True
        if self.verify_model_sources:
            work["verifyModelSources"] = True
            self.verify_model_sources = False
        if group := self.viewport.group_gesture or self.viewport.placement:
            if len(group.target_ids) == 1:
                work["movingRigid"] = next(iter(group.target_ids))
            else:
                work["movingRigidIds"] = sorted(group.target_ids)
        else:
            selected = self.selected_ids()
            if len(selected) > 1:
                work["groupSelection"] = sorted(selected)
            if self.viewport.moves_scene_object():
                work["movingRigid"] = self.selection
        self.lod.yield_to_render(True)
        self.loader.write((json.dumps(work) + "\n").encode())

    def read_result(self):
        self.buffer += bytes(self.loader.readAllStandardOutput())
        while b"\n" in self.buffer:
            line, self.buffer = self.buffer.split(b"\n", 1)
            try:
                self.receive(json.loads(line))
            except (ValueError, TypeError, KeyError):
                self.report("无法读取渲染结果。")

    def stage_renderer_stopped(self, reason):
        self.finish_selection_actions()
        if reason:
            self.import_failed(reason)
        if self.close_after_preview:
            self.preview_after_save.clear()
            QTimer.singleShot(0, self.close_after_saved_preview)

    def read_stderr(self):
        self.stderr = bytes(self.loader.readAllStandardError()).decode(errors="replace")

    def receive(self, outcome):
        if outcome.get("ready"):
            self.ready = True
            if self.import_batch is not None:
                self.send_import()
            else:
                self.render()
            return
        if "import_result" in outcome:
            self.finish_import(outcome["import_result"])
            return
        self.in_flight = False
        if self.sent_pick is not None:
            revision, context, extend, primary, selected, anchor, receive = self.sent_pick
            self.sent_pick = None
            valid_selection = False
            if (revision == self.layout_revision and context == self.current_picking_view(context)
                    and (primary, selected) == (self.selection, self.selected_ids())
                    and (anchor is None or anchor == self.surface_anchor_target)):
                if receive is not None:
                    receive(outcome)
                elif "error" in outcome:
                    self.report(outcome["error"])
                elif anchor is None:
                    identity = outcome["pickedObject"]
                    if identity is None or any(item["id"] == identity for item in self.visible_view(context)["objects"]):
                        self.apply_viewport_pick(identity, extend)
                        valid_selection = True
                else:
                    self.apply_surface_anchor(anchor, outcome)
            elif receive is not None:
                receive({"error": "画面已变化，请从当前画面重新取样。"})
            self.finish_selection_actions(context, accepted=valid_selection)
        elif "error" in outcome:
            self.readback_aligned = False
            self.report(outcome["error"])
            self.complete_preview_close()
        elif self.sent_revision == self.layout_revision:
            first_scene_frame = self.presented_view is None
            bases_match = self.readback_aligned and self.presented_revision == self.sent_revision
            dirty = outcome.get("previewDirty") if bases_match else None
            transparent = self.sent_view["transparentPreview"]
            previous = self.last_foreground if transparent else self.last_frame
            preview = self.preview_pixels.image(*outcome["frame_shared"], transparent, previous, dirty)
            if transparent:
                image = self.background.compose_preview(preview, self.sent_view["aspect"], self.last_frame, dirty)
                self.last_foreground = preview
                plate = self.background.preview_cache[1]
                if plate is not self.last_backdrop_source:
                    self.last_backdrop = QPixmap.fromImage(plate)
                    self.last_backdrop_source = plate
            else:
                self.last_foreground = self.last_backdrop = self.last_backdrop_source = None
                image = preview
            self.last_foreground_pixmap = None
            self.readback_aligned = True
            self.presented_revision = self.sent_revision
            self.presented_view = {**self.sent_view, "camera": outcome["camera"]}
            self.presented_clip_range = outcome.get("clipRange")
            self.last_frame = image
            self.viewport.present_native_damage(dirty)
            previous = self.rows
            self.rows = outcome["rows"]
            for item in self.sent_view["objects"]:
                identity = self.rows.get(item["id"], {}).get("sourceSHA256")
                if identity:
                    self.known_sources[item["id"], item["asset"]] = identity
            active = self.editing_camera
            if active.get("focusM") is None:
                for key in ("focusM", "fitSpanM"):
                    active[key] = outcome["camera"][key]
            self.update_rendered_details(previous)
            env = self.lights.environment
            if self.sent_view.get("environmentLight") == env.value and outcome.get("environmentError") != env.error:
                env.feedback(outcome.get("environmentError"))
            self.finish_previews_after_save()
            if first_scene_frame and self.surface_follow.isChecked():
                # Restored placement only: wait until the scene has drawn its original geometry.
                available = {identity for identity, row in self.rows.items() if not row.get("error")}
                if len(available) > 1:
                    self.queue_surface_follow(available)
            self.lod.request_missing()
        else:
            self.readback_aligned = False  # The next partial frame no longer has our presented base.
        if self.import_batch is not None and self.import_batch.pop("viewBetweenModels", False):
            self.send_import()
        elif self.pending or self.viewport_picks:
            self.render()
        self.lod.yield_to_render(self.in_flight)

    def codec_call(self, operation, path, document=None):
        reply = subprocess.run([str(self.codec), operation, str(path)],
                               input=(json.dumps(document).encode() if document is not None else b""),
                               capture_output=True, check=True)
        return json.loads(reply.stdout) if operation == "open" else reply.stdout

    def read_stage(self, path):
        try:
            document = self.codec_call("open", path)
            restore_builtin_paths(document["objects"])
            return document
        except (OSError, ValueError, subprocess.CalledProcessError):
            self.report("打不开该静态场景，或 Swift 场景工具尚未构建。当前场景保留。")
            return None

    def read_stage_snapshot(self, path, *, reuse=None):
        state = stage_file_state(path)
        if reuse is not None and state is not None and reuse.saved_file == state:
            return reuse
        document = self.read_stage(path)
        if document is None:
            return None
        if stage_file_state(path) != state:
            self.report(f"读取期间「{path.name}」已变化。当前场景保留，可重新打开。")
            return None
        return StageSnapshot(document, path, saved_file=state)

    def stage_snapshot(self):
        return StageSnapshot(deepcopy(self.document()), self.path, deepcopy(self.clean_document),
                             self.dirty, self.selected_ids(), self.section, dict(self.known_sources), self.saved_file,
                             self.workspace.window_layout(), temporary_view=self.temporary_view_state(),
                             last_raster_output=self.last_raster_output,
                             last_registered_delivery=self.photo_capture.last_delivery)

    def install_stage(self, snapshot, *, fresh=False, keep_workspace=False):
        self.finish_selection_actions()
        self.cancel_folder_lookup()
        self.close_after_preview = False
        self.preview_after_save.clear()
        self.material_preview = {}
        self.close_composition_monitor()
        self.check_return_view = self.located_pair = None
        self.set_check_edit_pair(())
        self.check_revealed_ids = frozenset()
        self.check_save_frame = None
        self.photo_capture.close_monitor()
        self.photo_capture.cancel_capture(report=False)
        self.viewport.light_placement.exit()
        if self.inspection_camera is not None:
            self.install_inspection_camera(None)
        self.surface_snap.cancel()
        self.framing.discard_optical_preview()
        self.background.depth.invalidate_editor_application()
        self.set_local_view(None)
        document = deepcopy(snapshot.document)
        self.include_viewport_preview = bool(document.get("includeViewportPreview"))
        self.layout_revision += 1
        self.import_batch = None
        self.surface_follow_timer.stop()
        self.surface_focus.clear()
        if self.surface_check.signature is not None or self.surface_check.worker is not None:
            self.surface_check.clear()
        self.presented_view = None
        self.viewport.painted_pick_image = None
        self.objects, self.selection, self.camera = document["objects"], document.get("selection"), document["camera"]
        self.framing.camera_bookmarks.restore(document.get("cameraBookmarks") or [])
        self.selection_sets.restore(document.get("selectionSets") or [])
        pixels = document.get("framePixels")
        self.framing.target = tuple(pixels) if pixels is not None else None
        self.lights.restore((document.get("lights") or [], document.get("lightSelection")))
        self.lights.restore_studio(document.get("studioLights", True))
        self.lights.environment.restore(document.get("environmentLight"))
        self.background.hdr.restore(document.get("hdrPreviewEnabled", True))
        self.background.restore(document.get("background"), verify_source=True)
        self.refresh_background_warning()
        self.section = document.get("selectedPart") if fresh and self.selection else snapshot.section
        self.rows = {}
        self.known_sources = dict(snapshot.known_sources)
        self.lod.request_missing(early_selection=True)
        self.verify_model_sources = True  # A preserved renderer may hold a different revision of a model.
        self.transform_draft = None
        self.path, self.dirty = snapshot.path, snapshot.dirty
        if not keep_workspace:
            self.reset_raster_document(snapshot.last_raster_output)
            self.photo_capture.set_last_delivery(snapshot.last_registered_delivery)
        self.saved_file = snapshot.saved_file
        self.remember_active_scene()
        self.workspace.install_project_layout(document.get("workspaceLayout"), captured=snapshot.workspace_state,
                                              keep_current=keep_workspace)
        self.workspace.set_project_editing_view(document.get("projectEditingView"))
        self.clean_document = deepcopy(self.document() if fresh else snapshot.clean_document)
        if fresh and snapshot.path is not None:
            update_desktop_thumbnail(snapshot.path, document.get("viewportPreviewPNG"))
        selected_ids = snapshot.selection_ids
        if selected_ids is None and "selectedObjectIds" in document:
            selected_ids = set(document["selectedObjectIds"])
        if fresh and (saved_edit_view := self.workspace.project_editing_view) is not None:
            self.restore_project_editing_view(saved_edit_view)
        else:
            self.restore_temporary_view(snapshot.temporary_view)
        self.refresh_list(preserve_selection=False, selected_ids=selected_ids)
        self.history_actions()
        self.title()
        self.render_soon()

    def open_stage(self, path):
        if (snapshot := self.read_stage_snapshot(path)) is None:
            return False
        self.install_opened_stage(snapshot)
        return True

    def install_opened_stage(self, snapshot, *, keep_workspace=False):
        self.history.clear()
        self.history_panel.reset_limit()
        self.install_stage(snapshot, fresh=True, keep_workspace=keep_workspace)

    def current_stage_file(self, path):
        if self.path is None:
            return False
        if self.path.absolute() == path.absolute():
            return True
        try:
            return self.path.samefile(path)
        except OSError:
            return False

    def replace_dropped_stage(self, path, *, has_additions=False):
        if self.import_batch is not None:
            self.report("请在当前模型导入完成后再替换场景。")
            return False
        if self.current_stage_file(path):
            self.report("这是已打开的场景；保留当前摆位和历史。")
            return True
        preview = self.read_stage_snapshot(path)
        if preview is None:
            return False
        inspector = self.focused_transform()
        if inspector is not None:
            inspector.hold_draft = True
        try:
            allowed = self.may_replace(dropped=path, has_additions=has_additions)
            # Another window or our own Save As may publish a different version
            # while this modal question is waiting. Load what the path now names.
            confirmed = self.read_stage_snapshot(path, reuse=preview) if allowed else None
        finally:
            if inspector is not None:
                inspector.hold_draft = False
        if confirmed is None:
            if inspector is not None:
                self.activateWindow()
                inspector.setFocus(Qt.OtherFocusReason)
            return False
        self.history.push(StageReplacement(self, confirmed))
        self.history_actions()
        note = " 已采用确认时的磁盘版本。" if confirmed.saved_file != preview.saved_file else ""
        self.report(f"已打开 {path.name}；可撤回本次场景替换。" + note)
        return True

    def stage_content_for_selection_save(self):
        return {key: value for key, value in self.document().items() if key != "selection"}

    def pending_folder_save(self):
        if self.folder_search is not None:
            return self.folder_search.property("saveWhenImported")

    def save_after_asset_change(self, mode):
        if self.folder_search is not None:
            self.folder_search.setProperty("saveWhenImported", mode)
            self.report("正在查找场景原件；核对并应用后保存场景。")
            return True
        batch = self.import_batch
        if batch is None or not ("modelItems" in batch or batch.get("dropPoses") or "staged" in batch or "relink" in batch):
            return False
        # The staged originals are not in document() until the transaction's
        # one undo entry commits. Don't write the previous version first.
        batch["saveWhenImported"] = mode
        action = "恢复场景原件" if "relink" in batch else "本批模型导入"
        self.report(f"正在完成{action}；随后保存场景。")
        return True

    def request_save_as(self):
        if not self.save_after_asset_change("as"):
            self.choose_save()

    def request_save_copy(self):
        if not self.save_after_asset_change("copy"):
            self.choose_save_copy()

    def request_current_save(self):
        if self.save_after_asset_change("current"):
            return
        context = self.pending_viewport_selection()
        if context is not None and self.path is not None:
            self.finish_scene_edits()
            save = context, self.path, deepcopy(self.stage_content_for_selection_save())
            self.pending_selection_save = save
            remove = self.pending_selection_remove
            if remove is not None and remove[0] is context:
                # This Save came after Delete. Don't publish its pre-delete snapshot.
                self.pending_selection_remove = context, save
                self.pending_selection_save = None
                self.report("正在确认点选与移除；随后保存场景。")
            else:
                self.report("正在确认刚点选的物体；随后保存场景。")
            return
        self.save_current()

    def pending_viewport_selection(self):
        # Surface tools aren't selections. Bind the command to the last
        # ordinary click already made, not to a later click or an older group.
        context = next((context for _, _, context, _, _, anchor, read in reversed(self.viewport_picks)
                        if anchor is None and read is None), None)
        if context is None and self.sent_pick is not None:
            revision, picking, _, _, _, anchor, read = self.sent_pick
            if revision is not None and anchor is None and read is None:
                context = picking
        return context

    def finish_selection_actions(self, context=None, *, accepted=False):
        self.finish_selection_save(context, accepted=accepted)
        pending = self.pending_selection_remove
        if pending is None or context is not None and context is not pending[0]:
            return
        self.pending_selection_remove = None
        _, save = pending
        if not accepted or self.import_batch is not None:
            self.report("未确认要移除的物体；场景保持原样。" + ("等待中的保存未写入。" if save else ""))
            return
        target = self.selected_ids()
        can_save = save is not None and self.can_finish_selection_save(save)
        if target:
            self.remove_objects(target)
            self.report(f"已移除 {len(target)} 个点选物体；可一次撤回。")
        else:
            self.report("未点中要移除的物体；场景保持原样。")
        if can_save:
            self.save_current()
        elif save is not None:
            self.report("场景已变化；等待中的保存未写入，请重新保存。")

    def can_finish_selection_save(self, pending):
        return self.path == pending[1] and pending[2] == self.stage_content_for_selection_save()

    def finish_selection_save(self, context=None, *, accepted=False):
        pending = self.pending_selection_save
        if pending is None or context is not None and context is not pending[0]:
            return
        self.pending_selection_save = None
        if accepted and self.can_finish_selection_save(pending):
            self.save_current()
        else:
            self.report("点选期间场景或选区已变化；没有写入文件，请重新保存。")

    def save_current(self):
        if self.path is not None:
            current = stage_file_state(self.path)
            if (current is not None and current == self.saved_file and os.access(self.path, os.W_OK)
                    and os.access(self.path.parent, os.W_OK)):
                return self.save_stage(self.path, expected_file=current)
            return self.choose_save(title="当前文件已移动、被更改或不可写 · 选择保存位置")
        return self.choose_save()

    def open_saved_preview(self):
        self.show_project_preview(self.path)

    def show_project_preview(self, path):
        if self.saved_preview is None:
            self.saved_preview = ProjectPreview(
                self.codec.with_name("balloonbox-project"), open_scene_window=self.open_scene_window,
            )
        self.saved_preview.show()
        self.saved_preview.raise_()
        if path is not None:
            self.saved_preview.open_project(path)

    def saved_preview_backdrop(self):
        image = self.background.hdr.image()
        return (image.cacheKey(), crop_position(self.background.reference)) if image is not None else None

    def viewport_frame_for_save(self):
        view = self.view_request(preview_lights=False, editor=True, preview_materials=False)
        if self.check_revealed_ids:
            # A diagnostic can borrow a hidden actor without authoring it.
            # Use the real pre-check image only while it still depicts this scene.
            if self.check_save_frame is None:
                return None
            image, before, backdrop = self.check_save_frame
            camera, local, _ = self.check_return_view
            view.update(camera=self.camera if camera is None else camera,
                        visibleObjectIds=self.visibility_scope(self.objects, local))
            return image if view == before and backdrop == self.saved_preview_backdrop() else None
        frame = self.last_frame
        presented = self.presented_view
        if (frame is None or presented is None or not self.readback_aligned
                or self.presented_revision != self.layout_revision):
            return None
        if any(view[key] != presented.get(key) for key in view):
            return None
        if self.background.reference and (self.background.image is None or self.background.preview_cache is None
                or self.background.preview_cache[1] is not self.last_backdrop_source):
            return None
        return frame

    def viewport_preview_png(self):
        frame = self.viewport_frame_for_save()
        if frame is None:
            return None
        # A small viewport derivative, not a new export of the original photo.
        # Keeping the same aspect matters more than the thumbnail's size.
        if max(frame.width(), frame.height()) > 1024:
            frame = frame.scaled(1024, 1024, Qt.KeepAspectRatio, Qt.SmoothTransformation)
        output = QBuffer()
        if not output.open(QIODevice.WriteOnly) or not frame.save(output, "PNG"):
            return None
        return bytes(output.data().toBase64()).decode("ascii")

    def write_stage_file(self, path, document, expected_file=None):
        encoded = self.codec_call("encode", path, document)
        if expected_file is None:
            # Publish a completed new project without replacing a file created
            # by another window or application after the Save As dialog.
            pending = path.with_name(".bbstage-write-" + uuid.uuid4().hex)
            target = pending.open("xb")
            try:
                with target:
                    target.write(encoded)
                os.link(pending, path)
            except FileExistsError:
                return False
            finally:
                pending.unlink()
            return True
        target = QSaveFile(str(path))
        if not target.open(QIODevice.WriteOnly) or target.write(encoded) != len(encoded):
            raise OSError("Unable to write project")
        if stage_file_state(path) != expected_file:
            target.cancelWriting()
            return False
        if not target.commit():
            raise OSError("Unable to replace project")
        return True

    def finish_previews_after_save(self):
        if not self.preview_after_save:
            return
        view = self.view_request(preview_lights=False, editor=True, preview_materials=False)
        backdrop = self.saved_preview_backdrop()
        png = None
        for path, request in list(self.preview_after_save.items()):
            if (view != request.view or backdrop != request.backdrop_key
                    or stage_file_state(path) != request.file_state):
                self.preview_after_save.pop(path)
                if path == self.path and self.saved_file == request.file_state:
                    self.report(f"{path.name} 的画面或磁盘文件已变化，本次不补写视口快照。")
                continue  # Never patch a different scene, new save or an outside edit.
            if png is None:
                png = self.viewport_preview_png()
            if png is None:
                continue
            self.preview_after_save.pop(path)
            document = {**request.document, "viewportPreviewPNG": png}
            try:
                if not self.write_stage_file(path, document, request.file_state):
                    continue
            except (OSError, ValueError, subprocess.CalledProcessError):
                self.report(f"{path.name} 的场景已保存；本次未能补写视口快照。")
                continue
            if path == self.path and self.saved_file == request.file_state:
                self.saved_file = stage_file_state(path)
            update_desktop_thumbnail(path, png)
            self.report(f"{path.name} 已加入本次视口快照。")
        self.complete_preview_close()

    def complete_preview_close(self):
        if self.close_after_preview and (not self.preview_after_save
                                         or not (self.in_flight or self.pending or self.timer.isActive())):
            # No more relevant native frames are coming. If this pose could not produce
            # a preview, keep the already published project without one.
            self.preview_after_save.clear()
            QTimer.singleShot(0, self.close_after_saved_preview)

    def close_after_saved_preview(self):
        if self.close_after_preview and not self.preview_after_save:
            self.close_after_preview = False
            self.close()

    def save_stage(self, path, *, embed_background=None, include_preview=None, expected_file=None, as_copy=False):
        self.finish_scene_edits()
        deferred_preview = None
        try:
            document = self.document(include_identities=True)
            document["background"] = self.background.serializable(document["background"], embed_background)
            include_preview = self.include_viewport_preview if include_preview is None else include_preview
            if include_preview:
                document["includeViewportPreview"] = True
                if viewport_png := self.viewport_preview_png():
                    document["viewportPreviewPNG"] = viewport_png
                elif (not self.check_revealed_ids and (self.timer.isActive() or self.in_flight or self.pending)
                        and not (self.background.reference and self.background.image is None)):
                    view = self.view_request(preview_lights=False, editor=True, preview_materials=False)
                    deferred_preview = deepcopy(view), self.saved_preview_backdrop()
            else:
                document.pop("includeViewportPreview", None)
            document.update(self.saved_working_selection())
            if not self.write_stage_file(path, document, expected_file):
                self.report(f"「{path.name}」在保存期间被创建或更改，未覆盖。当前摆位仍保留，可另存。")
                return False
        except ValueError as error:
            self.report(f"未写入 {path.name}：{error}")
            return False
        except (OSError, subprocess.CalledProcessError):
            self.report(f"无法写入 {path.name}。原模型和既有项目文件未改动。")
            return False
        file_state = stage_file_state(path)
        self.preview_after_save.pop(path, None)
        if deferred_preview is not None and file_state is not None:
            view, backdrop = deferred_preview
            self.preview_after_save[path] = PreviewAfterSave(file_state, deepcopy(document), view, backdrop)
        update_desktop_thumbnail(path, document.get("viewportPreviewPNG"))
        snapshot_note = (" · 已含视口快照" if "viewportPreviewPNG" in document else
                         " · 等本次画面完成后写入视口快照" if path in self.preview_after_save else
                         " · 此次未写快照；退出检查视图后可再保存" if include_preview and self.check_revealed_ids else
                         " · 暂无当前画面快照，可在画面更新后再保存" if include_preview else "")
        if as_copy:
            self.report(f"已另存副本 {path.name}，当前场景仍保留{snapshot_note}。")
            return True
        self.background.reference = document["background"]
        self.include_viewport_preview = include_preview
        self.path, self.dirty = path, False
        self.saved_file = file_state
        self.remember_active_scene()
        self.clean_document = deepcopy(self.document())
        self.title()
        self.history_actions()
        note = " · 已内嵌背景原文件" if (document["background"] or {}).get("embeddedPhoto") else ""
        self.report(f"已保存 {path.name}：{len(self.objects)} 个场景引用{note}{snapshot_note}。")
        return True

    def choose_portable(self, *, object_ids=None, primary=None):
        if self.portable_job is not None:
            return
        scenery = object_ids is not None
        title = ("导出所选为可携布景 · 不包含背景照片或灯光" if scenery else
                 "导出可携场景 · 选文件夹（会复制原照及拍摄信息）")
        parent = QFileDialog.getExistingDirectory(self, title, str(self.path.parent if self.path else Path.home()))
        if not parent:
            return
        self.finish_scene_edits()
        if scenery:
            objects = [self.with_source_identity(item) for item in self.objects if item["id"] in object_ids]
            if not objects:
                return
            selected = [item["id"] for item in objects]
            selection = self.selection if self.selection in selected else primary
            # Take only the selected actors and the current view, never copy the
            # full document (it may contain an embedded original and repairs).
            document = deepcopy({"format": FORMAT, "objects": objects, "selection": selection,
                                 "selectedObjectIds": selected, "camera": self.camera,
                                 "framePixels": self.framing.target})
        else:
            document = deepcopy(self.document(include_identities=True))
            document.update(self.saved_working_selection())
        if background := document.get("background"):
            try:
                photo = self.background.source_path(background)
                depth = self.background.depth.record_path(background["depthEdit"]) if background.get("depthEdit") else None
            except (OSError, ValueError) as error:
                self.report(f"未能导出可携场景：{error}")
                return
            background["resolvedOriginal"] = str(photo)
            background.pop("embeddedPhoto", None)
            if depth is not None:
                background["depthEdit"]["resolvedOriginal"] = str(depth)
                background["depthEdit"].pop("retainedRecord", None)
        name = self.path.stem if self.path else "静态场景"
        if scenery:
            name += " - 所选布景"
        result_label = "可携布景" if scenery else "可携场景"
        # The editor owns its private folder, including cleanup if a Slicer
        # launcher, worker or encoder must be stopped before completion.
        try:
            working = TemporaryDirectory(dir=parent, prefix=".bbstage-portable-", ignore_cleanup_errors=True)
        except OSError as error:
            self.report(f"未能导出{result_label}：{error}")
            return
        canceled = False
        progress = QProgressDialog("正在复制场景原件，可继续编辑当前场景。", "取消导出", 0, 0, self)
        progress.setWindowModality(Qt.NonModal)
        progress.setAutoClose(False)
        progress.setAutoReset(False)
        progress.setMinimumDuration(600)
        job = QProcess(self)
        self.portable_job = job
        self.portable_action.setEnabled(False)
        payload = json.dumps(document).encode()

        def cancel():
            nonlocal canceled
            canceled = True
            stop_stage_worker(job)

        self.cancel_portable = cancel
        progress.canceled.connect(cancel)

        def send_snapshot():
            if canceled:
                stop_stage_worker(job)
            else:
                job.write(payload)
                job.closeWriteChannel()

        def finished():
            if self.portable_job is not job:
                return
            self.portable_job = self.cancel_portable = None
            self.portable_action.setEnabled(True)
            progress.reset()
            progress.deleteLater()
            try:
                if canceled:
                    self.report(f"已取消导出{result_label}；没有发布副本。")
                    return
                try:
                    result = json.loads(bytes(job.readAllStandardOutput()))
                except ValueError:
                    raise ValueError("导出中断或无法启动复制工具。") from None
                if error := result.get("error"):
                    raise ValueError(error)
                if job.exitStatus() != QProcess.NormalExit or job.exitCode() or not (filename := result.get("filename")):
                    raise ValueError("复制未完成，未发布可携副本。")
                # All file references are relative within staging. Publish
                # this complete tree from the Qt callback, never from the worker.
                path = publish_folder(Path(working.name), name + " - 可携副本") / filename
                message = f"已导出{result_label}：{path}。移动或分享整个文件夹。"
                if missing := result.get("missingMotion"):
                    names = "、".join(missing)
                    message += f"定格已保留；未找到匹配的动作原件 {names}。以后可从「重访已用动作」重联。"
                self.report(message)
            except (OSError, ValueError) as error:
                self.report(f"未能导出{result_label}：{error}")
            finally:
                working.cleanup()
                job.deleteLater()

        job.started.connect(send_snapshot)
        job.finished.connect(finished)
        job.errorOccurred.connect(lambda error: finished() if error == QProcess.FailedToStart else None)
        worker = Path(__file__).with_name("stage_portable.py")
        job.start("setsid", [self.render_python, str(worker), working.name, name, str(self.codec)])
        progress.setValue(0)

    def open_inputs(self, paths, *, from_drop=False):
        paths = [path.absolute() for path in paths]
        # Multiple saved scenes always open independently. The drag-to-replace
        # confirmation still applies to a single scene or scene plus additions.
        if len(paths) > 1 and all(stage_input_kind(path) == "scene" for path in paths):
            self.open_independent_scenes(paths)
            return
        if not accepts_stage_inputs(paths):
            self.report("可打开一个 .bbstage 或 .bbstagegz 连同 GLB、glTF、VRM、静态 USDZ 和姿势（便携或原生手调 v1）；背景、深度修正或 VRM 动作请单独打开。"
                        "原生 .bbproj 或 .bbprojgz 请单独打开，只读查看快照。")
            return
        scene = next((path for path in paths if stage_input_kind(path) == "scene"), None)
        if scene is not None:
            paths.remove(scene)
            opened = (self.replace_dropped_stage(scene, has_additions=bool(paths))
                      if from_drop else self.open_stage(scene))
            if not opened or not paths:
                return
        kind = stage_input_kind(paths[0])
        if kind == "project-preview":
            self.show_project_preview(paths[0])
        elif kind == "photo":
            self.background.choose_dropped_photo(paths[0])
        elif kind == "depth":
            self.background.depth.import_record(paths[0])
        elif kind == "motion":
            preview = choose_cast_motion if len(selected_cast(self)) > 1 else choose_motion_frame
            preview(self, dropped=paths[0])
        else:
            poses = [path for path in paths if stage_input_kind(path) == "pose"]
            if len(poses) == len(paths):
                choose_group(self, poses)
            elif poses:
                self.begin_import([path for path in paths if path not in poses], poses=poses)
            else:
                self.begin_import(paths)

    @staticmethod
    def scene_windows_for(path):
        return [window for window in QApplication.topLevelWidgets()
                if isinstance(window, StageWindow) and (window.isVisible() or window.isMinimized())
                and window.current_stage_file(path)]

    def activate_open_scene(self, path):
        windows = self.scene_windows_for(path)
        if not windows:
            return False
        if self in windows:
            window = self
        elif len(windows) == 1:
            window = windows[0]
        else:
            # Explicit scene replacement can leave more than one live version.
            # Do not select an arbitrary edit or load yet another disk copy.
            self.report("该场景已在多个工作台窗口打开；请切换到所需窗口。当前摆位未替换。")
            return True
        if window.isMinimized():
            window.showNormal()
        window.raise_()
        window.activateWindow()
        window.report("已切换到正在编辑此场景的窗口。未重新载入，保留摆位和历史。")
        return True

    def new_scene(self):
        self.open_scene_window()

    def open_independent_scenes(self, paths):
        fallback = self.workspace.transferable_window_layout()
        failed = []
        for path in paths:
            if self.path is None and not self.dirty:
                opened = self.activate_open_scene(path) or self.open_stage(path)
            else:
                opened = self.open_scene_window(path, layout=fallback)
            if not opened:
                failed.append(path.name)
        if failed:
            active = QApplication.activeWindow()
            receiver = active if isinstance(active, StageWindow) else self
            receiver.report("未能打开：" + "、".join(failed) + "。其他已打开场景保持独立。")

    def open_scene_window(self, path=None, *, layout=None):
        snapshot = None
        if path is not None:
            if self.activate_open_scene(path):
                return True
            if (snapshot := self.read_stage_snapshot(path)) is None:
                return False
        window = StageWindow(self.render_python, self.codec)
        window.setAttribute(Qt.WA_DeleteOnClose)
        # Keep a top-level window alive independently of the document that
        # created it. Only the workspace arrangement is copied.
        StageWindow.other_windows.add(window)
        window.destroyed.connect(lambda _, current=window: StageWindow.other_windows.discard(current))
        window.workspace.restore_window_layout(self.workspace.transferable_window_layout() if layout is None else layout)
        window.show()
        window.activateWindow()
        window.viewport.setFocus(Qt.ShortcutFocusReason)
        if snapshot is not None:
            window.install_opened_stage(snapshot)
        return True

    def choose_open(self):
        path, _ = QFileDialog.getOpenFileName(self, "打开 BalloonBox 静态场景", "", STAGE_FILTER)
        if not path:
            return
        path = Path(path)
        if self.current_stage_file(path):
            self.report("该场景已打开；保留当前摆位和历史。要读取磁盘版本，请用「重新载入当前场景」。")
        elif not self.activate_open_scene(path) and self.may_replace():
            self.open_stage(path)

    def reload_current(self):
        if self.path is None or self.import_batch is not None:
            return False
        if self.pending_folder_save():
            self.report("正在核对场景原件，待保存结束后可重新载入。")
            return False
        original = self.path
        preview = self.read_stage_snapshot(original)
        if preview is None:
            return False
        self.finish_scene_edits()

        warning = []
        if self.dirty:
            warning.append("当前场景有未保存的更改。保存副本可保留当前构图和深度修正。")
        if self.history.canRedo():
            warning.append("重新载入会清除可重做的操作；场景副本只保存当前状态，不包含操作历史。")
        if warning:
            prompt = QMessageBox(QMessageBox.Question, "重新载入当前场景？", "\n".join(warning),
                                 QMessageBox.Cancel, self)
            copy = prompt.addButton("保存副本并重新载入…", QMessageBox.AcceptRole)
            reload = prompt.addButton("重新载入", QMessageBox.DestructiveRole)
            prompt.setDefaultButton(QMessageBox.Cancel)

            def decide():
                prompt.exec()
                if prompt.clickedButton() is copy:
                    return self.choose_save_copy()
                return prompt.clickedButton() is reload

            if not self.background.depth.confirm_scene_exit(decide):
                return False
        if (confirmed := self.read_stage_snapshot(original, reuse=preview)) is None:
            return False
        self.install_opened_stage(confirmed, keep_workspace=True)
        note = " 已采用确认时的磁盘版本。" if confirmed.saved_file != preview.saved_file else ""
        self.report(f"已从磁盘重新载入 {original.name}。" + note)
        return True

    def choose_save_copy(self):
        return self.choose_save(title="保存当前场景副本", as_copy=True)

    def choose_save(self, *, title="保存独立静态场景", as_copy=False):
        initial = self.path
        if as_copy and initial is not None:
            initial = initial.with_name(initial.stem + " 副本" + initial.suffix)
        dialog = StageSaveDialog(self, title, initial)
        background = self.background.reference
        include = QCheckBox("内嵌背景原文件（保留原 HDR、深度和 EXIF）", dialog)
        include.setEnabled(background is not None)
        include.setChecked(bool((background or {}).get("embeddedPhoto")))
        include.setToolTip("背景随本静态场景文件移动。原文件不改；出片是否包含 EXIF 仍由导出开关决定。")
        pane = dialog.layout()
        pane.addWidget(include, pane.rowCount(), 0, 1, pane.columnCount())
        if not dialog.exec():
            return False
        path, embedded = dialog.destination(dialog.selectedFiles()[0]), include.isChecked()
        if as_copy and self.current_stage_file(path):
            self.report("请为副本选择不同文件名；当前场景和原磁盘版本均保留。")
            return False
        if self.save_destination_open_elsewhere(path):
            return False
        expected_file = stage_file_state(path)
        if expected_file is not None:
            replace = QMessageBox.question(self, "替换已有场景", f"要替换已有文件「{path.name}」吗？",
                                           QMessageBox.Yes | QMessageBox.Cancel, QMessageBox.Cancel)
            if replace != QMessageBox.Yes or self.save_destination_open_elsewhere(path):
                return False
        return self.save_stage(path, embed_background=embedded, include_preview=dialog.preview.isChecked(),
                               expected_file=expected_file, as_copy=as_copy)

    def save_destination_open_elsewhere(self, path):
        if any(window is not self for window in self.scene_windows_for(path)):
            self.report(f"「{path.name}」已在另一工作台窗口打开。请另选文件名，或切换到该窗口保存。")
            return True
        return False

    def may_replace(self, *, dropped=None, has_additions=False):
        if self.pending_folder_save() or (self.import_batch is not None and "saveWhenImported" in self.import_batch):
            self.report("正在完成场景原件导入或恢复并保存。请稍候。")
            return False
        self.finish_scene_edits()
        message = "要保存当前摆位吗？"
        title = "静态场景未保存"
        if dropped is not None:
            title = "替换静态场景"
            replacement = (f"打开此场景并替换当前摆位？\n{dropped}\n\n"
                           f"当前：{self.path or '未命名场景'}\n替换后可撤回。")
            if has_additions:
                replacement += "\n同批模型和姿势只处理到打开后的场景。取消替换将跳过这些文件。"
            if not self.dirty:
                return self.background.depth.confirm_scene_exit(lambda: QMessageBox.question(
                    self, title, replacement, QMessageBox.Yes | QMessageBox.Cancel,
                    QMessageBox.Cancel) == QMessageBox.Yes)
            message = replacement + "\n\n要先保存当前未保存的摆位吗？"
        elif not self.dirty:
            return self.background.depth.confirm_scene_exit(lambda: True)

        def decide():
            choice = QMessageBox.question(self, title, message,
                                          QMessageBox.Save | QMessageBox.Discard | QMessageBox.Cancel)
            return choice == QMessageBox.Discard or (choice == QMessageBox.Save and self.save_current())

        return self.background.depth.confirm_scene_exit(decide)

    def closeEvent(self, event):
        remove = self.pending_selection_remove
        if self.pending_selection_save is not None or (remove is not None and remove[1] is not None):
            event.ignore()
            self.report("正在确认刚点选的物体并保存；完成后可关闭场景。")
            return
        exports = [export.progress for export in (self.raster_export, self.psd) if export.busy]
        if self.photo_capture.job is not None:
            exports.append(self.photo_capture.export_progress)
        depth = self.background.depth
        exports.extend(export.progress for export in (depth.hdr, depth.heic) if export.job is not None)
        if exports:
            # Closing the editor isn't consent to cancel an already confirmed
            # file. Keep the existing progress/cancel control available.
            event.ignore()
            for progress in exports:
                if progress is not None:
                    progress.show()
            self.report("正在导出成片；完成后可关闭窗口，也可在进度窗取消导出。")
            return
        if not self.may_replace():
            event.ignore()
            return
        if self.close_after_preview:
            # A second explicit close skips the optional preview only.
            self.close_after_preview = False
            self.preview_after_save.clear()
        elif self.preview_after_save and self.loader.state() != QProcess.NotRunning:
            event.ignore()
            self.close_after_preview = True
            self.report("场景已保存；正在等当前视口快照，完成后关闭。再次关闭可跳过快照。")
            return
        self.cancel_folder_lookup()
        if self.portable_job is not None:
            job = self.portable_job
            self.cancel_portable()
            job.waitForFinished()
        self.workspace.remember_recent()
        if self.saved_preview is not None:
            self.saved_preview.close()
        self.framing.discard_optical_preview(wait=True)
        self.close_composition_monitor()
        self.photo_capture.close_monitor()
        self.photo_capture.close()
        self.raster_export.close()
        self.background.close()
        self.surface_follow_timer.stop()
        self.surface_check.close()
        if self.loader.state() != QProcess.NotRunning:
            # The close has been accepted (including any requested saved
            # preview). Discard unneeded work in this window's renderer only.
            self.loader.blockSignals(True)
            stop_stage_worker(self.loader)
            self.loader.waitForFinished()
        self.psd.close()
        self.lod.close()
        self.timer.stop()
        self.preview_pixels.close()
        QApplication.instance().removeEventFilter(self)
        super().closeEvent(event)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", type=Path, nargs="*")
    parser.add_argument("--render-python", default=os.getenv("BB_VTK_PYTHON", sys.executable))
    parser.add_argument("--codec", type=Path, default=stage_tool())
    args = parser.parse_args()
    app = QApplication([])
    app.setApplicationName("BalloonBox 静态摆位")
    app.setDesktopFileName("com.balloonbox.LinuxStage")
    icon = project_icon()
    if not icon.isNull():
        app.setWindowIcon(icon)
    window = StageWindow(args.render_python, args.codec)
    window.show()
    if args.files:
        QTimer.singleShot(0, lambda: window.open_inputs(args.files))
    return app.exec()


if __name__ == "__main__":
    raise SystemExit(main())
