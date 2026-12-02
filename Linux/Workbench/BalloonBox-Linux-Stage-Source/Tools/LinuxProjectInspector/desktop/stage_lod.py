"""Native edit-quality menu; slow topology prep does not block the renderer."""
from itertools import product
import json
import os
import signal
from pathlib import Path
from tempfile import TemporaryDirectory

from PyQt5.QtCore import QObject, QProcess, QRectF, QStandardPaths
from PyQt5.QtGui import QKeySequence, QVector3D
from PyQt5.QtWidgets import QActionGroup

from stage_camera import depth_at
from stage_proxy import project_to_stage, stage_transform


PROFILES = {
    "full": ("完整 · 原网格 / 原材质", "每件都用原始网格、材质、灯光和透明度。"),
    "shading": ("简化着色 · 保留原网格", "编辑视口只用相机灯，以简化着色显示合适的静态表面；保留原网格与覆盖。不改场景灯光、材质、摄影监看或成片。"),
    "light": ("轻量几何 · 保留原材质", "支持的物体用较轻网格；材质、灯光和透明度不变。"),
    "motion_fast": ("快速操作 · 停止后完整", "导航时用轻量网格。用轻量网格移动物体时临时简化照明（包括被透明物体遮挡时）；停止后恢复原网格、材质和灯光。"),
    "motion": ("导航时轻量 · 停止后完整", "物体手柄、已绑定锚点和视口平面移动可简化正在移动的物体和挡在前方的透明物体；按键、触控板滚动和鼠标拖动编辑视角可简化当前场景。操作结束恢复原网格，材质和灯光不变。"),
}


class StageLOD(QObject):
    def __init__(self, stage, render_python):
        super().__init__(stage)
        self.stage, self.render_python = stage, render_python
        saved = stage.preferences.value("editor/previewQuality", "full", type=str)
        self.profile = saved if saved in PROFILES else "full"
        self.review = False
        self.process = self.directory = None
        self.scratch_unavailable = False
        self.background = self.paused = False
        self.prepared = {"light": {}, "motion": {}}

    @property
    def geometry_profile(self):
        return "motion" if self.profile == "motion_fast" else self.profile

    @property
    def enabled(self):
        return self.geometry_profile in self.prepared and not self.review

    @property
    def simple_shading(self):
        return self.profile == "shading" and not self.review

    def simplify_for_view(self, view):
        if self.simple_shading:
            return True
        if self.profile != "motion_fast" or self.review or self.motion_camera():
            return False
        subjects = self.moving_targets()
        preview_actors = view.get("previewMeshActors")
        # In the opt-in quick profile, use simple lighting for the same
        # active placement as the temporary mesh. Both revert at release.
        return bool(subjects and preview_actors)

    def attach(self, menu):
        self.summary = menu.addAction("")
        self.summary.setEnabled(False)
        self.frame_summary = menu.addAction("")
        self.frame_summary.setEnabled(False)
        menu.addSeparator()
        group = QActionGroup(menu)
        self.actions = {}
        for profile, (label, detail) in PROFILES.items():
            action = menu.addAction(label)
            action.setCheckable(True)
            action.setToolTip(detail + " 不改变画幅或导出质量。")
            action.triggered.connect(lambda _, value=profile: self.choose(value))
            group.addAction(action)
            self.actions[profile] = action
        menu.addSeparator()
        self.check_original = menu.addAction("临时检查完整原稿")
        self.check_original.setCheckable(True)
        self.check_original.setShortcut(QKeySequence("Ctrl+Shift+I"))
        self.check_original.setToolTip("再按一次回到所选编辑档。不改画幅，也不改下次启动的选择。")
        self.check_original.triggered.connect(self.review_original)
        self.stage.addAction(self.check_original)
        menu.aboutToShow.connect(self.describe)
        self.describe()

    def describe(self):
        self.actions[self.profile].setChecked(True)
        self.check_original.setEnabled(self.profile != "full")
        self.check_original.setChecked(self.review)
        if self.review:
            status = "临时使用原网格及原材质 · 常用档不变"
        elif self.profile == "full":
            status = "已选完整 · 使用原网格及原材质"
        elif self.profile == "shading":
            status = "编辑视口仅用相机灯 · 保留原网格 · 摄影使用原材质与灯光"
        elif self.scratch_unavailable:
            status = "无法准备轻量网格 · 正在用原网格编辑；可重选此档重试"
        elif self.process is not None:
            status = "正在准备轻量网格… 仍可继续编辑"
        elif self.profile == "motion_fast":
            status = "使用轻量网格拖动时简化照明 · 停止后原稿"
        elif self.profile == "motion":
            status = "物体手柄、已绑定锚点、视口平移、按键、触控板及拖动视角可用轻量网格 · 停止后原稿"
        else:
            meshes, _ = self.preview()
            count = sum(self.stage.expected_source(item) in meshes for item in self.stage.objects)
            status = (f"轻量几何 {count} 件 · 原网格 {len(self.stage.objects) - count} 件"
                      if self.stage.objects else "已选轻量几何 · 导入物体后生效")
        self.summary.setText(status)
        if hasattr(self.stage, "framing"):
            w, h = self.stage.framing.resolution()
            (pw, ph), _ = self.stage.framing.preview_geometry(editor=True)
            self.frame_summary.setText(f"编辑 {pw} × {ph} · 出片 {w} × {h}（始终原网格及原材质）")

    def displayed_quality(self):
        return self.simple_shading, self.preview()

    def choose(self, profile):
        previous = self.displayed_quality()
        if isinstance(profile, bool):  # Existing internal callers use on/off.
            profile = "light" if profile else "full"
        self.profile, self.review = profile, False
        self.scratch_unavailable = False
        self.stage.preferences.setValue("editor/previewQuality", profile)
        self.stage.preferences.sync()
        self.request_missing()
        self.describe()
        # A Motion profile at rest, or a proxy not yet ready, can use the
        # exact same editor raster. Keep the preference without another draw.
        if previous != self.displayed_quality():
            self.stage.render_soon()

    def review_original(self, enabled):
        previous = self.displayed_quality()
        self.review = enabled
        self.request_missing()
        self.describe()
        if previous != self.displayed_quality():
            self.stage.render_soon()

    def profile_geometry(self):
        return self.prepared.get(self.geometry_profile, {})

    def motion_camera(self):
        view = self.stage.viewport
        camera = self.stage.editing_camera
        return (self.enabled and self.geometry_profile == "motion" and any(
            before is not None and before != camera
            for before in (view.navigation_before, view.wheel_before, view.keyboard_camera.before)
        ))

    def moving_targets(self):
        view = self.stage.viewport
        group, placement = view.group_gesture, view.placement
        if group is not None and group.active:
            return group.target_ids
        if placement is not None and placement.active:
            return placement.target_ids
        if view.handle_drag is not None and self.stage.transform_draft is not None:
            return {self.stage.selection}
        if anchor := view.moved_bound_anchor():
            return {anchor}
        return None

    def preview(self):
        if not self.enabled:
            return {}, None
        targets = None
        if self.geometry_profile == "motion" and not self.motion_camera():
            targets = self.moving_targets()
            if not targets:
                return {}, None

        prepared = self.profile_geometry()
        if targets:
            targets = targets | self.motion_foreground(targets, prepared)
        meshes = {key: prepared[key] for item in self.stage.objects
                  if (targets is None or item["id"] in targets)
                  and (key := self.stage.expected_source(item)) in prepared and any(prepared[key])}
        # Same-source duplicates can occupy different roles. Limit Motion by
        # instance, never just by the shared source and its prepared mesh.
        return meshes, sorted(targets) if meshes and targets else None

    def motion_foreground(self, targets, prepared):
        stage = self.stage
        visible = stage.visible_objects(stage.local_object_ids)

        def translucent(item):
            return any(part.get("opacity", 1) < 1 for part in stage.rows.get(item["id"], {}).get("materials", ()))

        candidates = [item for item in visible if item["id"] not in targets
                      and prepared.get(stage.expected_source(item)) and translucent(item)]
        if not candidates:
            return set()
        movers = [item for item in visible if item["id"] in targets]
        if not movers or any(translucent(item) for item in movers):
            return set()
        camera, canvas = stage.editing_camera, stage.viewport.frame_rect()
        if not camera.get("fitSpanM") or camera.get("focusM") is None or canvas.isEmpty():
            return set()
        project, _ = project_to_stage(canvas, camera)

        def footprint(item):
            proxy = stage.rows.get(item["id"], {}).get("proxy")
            if proxy is None:
                return None
            matrix = stage_transform(proxy["pivot"], item)
            box = proxy["bounds"]
            world = [matrix.map(QVector3D(*point)) for point in product(box[:2], box[2:4], box[4:])]
            depths = [depth_at(camera, (p.x(), p.y(), p.z())) for p in world]
            corners = [project(p) for p in world]
            if not all(p is not None for p in corners):
                return None
            xs, ys = zip(*((p.x(), p.y()) for p in corners))
            rect = QRectF(min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys))
            return rect.intersected(canvas), min(depths), max(depths)

        moving = [value for item in movers if (value := footprint(item)) is not None]
        return {item["id"] for item in candidates if (value := footprint(item)) is not None
                and any(value[1] <= far and rect.intersects(value[0]) for rect, _, far in moving)}

    def request_missing(self, *, early_selection=False):
        if not self.enabled or self.process is not None or self.scratch_unavailable:
            return
        profile = self.geometry_profile
        # These entry points can run before the first native image. Prepare
        # only a known selected source; painting still owns the render budget.
        if early_selection and (profile != "motion" or self.stage.import_batch is not None):
            return
        prepared = self.prepared[profile]
        pending = {}
        selected = self.stage.selected_object()
        opportunistic = False
        candidates = self.stage.objects
        if profile == "motion":
            selected_key = self.stage.expected_source(selected) if selected else None
            needs_selected = (selected_key and selected_key not in prepared
                              and Path(selected["asset"]).suffix.lower() != ".vrm")
            if needs_selected:
                candidates = [selected]
            elif early_selection:
                return
            else:
                # In the explicitly chosen Motion profile, prepare the next
                # real scene source only between interactive frames. A new
                # selection can then move without waiting for a separate bake.
                if (self.stage.in_flight or self.stage.pending or self.stage.import_batch is not None
                        or self.stage.viewport.moves_scene_object() or self.motion_camera()):
                    return
                opportunistic = True
                candidates = [item for item in candidates if "sourceSHA256" in self.stage.rows.get(item["id"], {})]
        for item in candidates:
            if item is None:
                continue
            # A reduced rest mesh cannot reproduce a character's skin/morph indexing.
            if Path(item["asset"]).suffix.lower() == ".vrm":
                continue
            key = self.stage.expected_source(item)
            if key and key not in prepared:
                pending[key] = {"asset": item["asset"], "sourceSHA256": key}
                if opportunistic:
                    break  # At most one background source per process.
        if not pending:
            return
        if self.directory is None:
            try:
                self.directory = TemporaryDirectory(prefix="balloonbox-edit-mesh-")
            except OSError:
                # Proxy preparation is optional; don't retry allocation on
                # each presented frame while its temporary storage is unavailable.
                self.scratch_unavailable = True
                self.stage.report("无法创建轻量网格的临时目录。继续使用原网格；重新选择编辑档可重试。")
                return
        process = QProcess(self)
        self.process = process
        self.background, self.paused = opportunistic or early_selection, False

        def send():
            job = {"assets": list(pending.values())}
            if profile == "motion":
                job["sceneSources"] = sorted({key for item in self.stage.objects
                                              if (key := self.stage.expected_source(item))})
            process.write(json.dumps(job).encode())
            process.closeWriteChannel()
            self.yield_to_render(self.stage.in_flight)

        process.started.connect(send)
        process.finished.connect(lambda code, _: self.finish(process, profile, pending, code))
        process.errorOccurred.connect(lambda error: self.finish(process, profile, pending, 1) if error == QProcess.FailedToStart else None)
        worker = Path(__file__).with_name("stage_lod_worker.py")
        args = [str(worker), self.directory.name, profile]
        if self.background:
            args.append("--background")
        if profile == "motion":
            base = QStandardPaths.writableLocation(QStandardPaths.GenericCacheLocation)
            if base:
                args.extend(("--cache", str(Path(base) / "balloonbox" / "linux-motion-proxies")))
        process.start(self.render_python, args)
        self.describe()

    def yield_to_render(self, drawing):
        # Linux only: nice alone still lets mesh baking compete with software
        # rasterization. Suspend only our optional prefetch child for a live frame.
        if not self.background or self.paused == drawing or self.process is None:
            return
        pid = self.process.processId()
        if pid:
            try:
                os.kill(pid, signal.SIGSTOP if drawing else signal.SIGCONT)
            except ProcessLookupError:
                return  # The QProcess finished signal handles normal exit.
            self.paused = drawing

    def finish(self, process, profile, pending, code):
        if self.process is process:
            self.process = None
            self.background = self.paused = False
            result = {}
            if not code:
                try:
                    result = json.loads(bytes(process.readAllStandardOutput()))
                except ValueError:
                    pass
            self.prepared[profile].update({key: result.get(key, []) for key in pending})
            self.describe()
            if self.enabled and self.profile == profile == "light":
                self.stage.render_soon()
            # Finishing Motion prep does not change a still frame. The next
            # actual transform uses the ready mesh, with no idle redraw.
            self.request_missing()
        process.deleteLater()

    def close(self):
        process, self.process = self.process, None
        if process is not None:
            process.kill()
            process.waitForFinished()
        if self.directory is not None:
            self.directory.cleanup()
