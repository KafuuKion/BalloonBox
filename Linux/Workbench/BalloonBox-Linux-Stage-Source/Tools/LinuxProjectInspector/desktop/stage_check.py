"""Native mesh diagnostics without blocking the static editor."""
import json
from pathlib import Path

from PyQt5.QtCore import QObject, QProcess, pyqtSignal

from stage_worker import stop_stage_worker


class StageCheck(QObject):
    changed = pyqtSignal()

    def __init__(self, parent, render_python):
        super().__init__(parent)
        self.render_python = render_python
        self.process = self.worker = None
        self.obsolete = False
        self.release_after_check = False
        self.retiring = set()
        self.signature = None
        self.hits = set()
        self.crossings = []
        self.touches = []
        self.enclosures = []
        self.unresolved = []
        self.open_mouth = set()
        self.bounds = {}
        self.contact_points = {}
        self.enclosure_mode = False
        self.automatic = False
        self.focus = None
        self.message = ""

    @staticmethod
    def pose(records):
        def mesh_pose(record):
            pose = record.get("portablePose") or {}
            joints = tuple(sorted((key, tuple(value)) for key, value in pose.get("jointLocalRotation", {}).items()))
            weights = pose.get("meshExpressions") if pose else record.get("expressionWeights")
            return joints, tuple(sorted((weights or {}).items())), tuple(pose.get("hipsTranslationM") or ())

        return tuple((r["id"], r["asset"], tuple(r["translationM"]), tuple(r["rotationDegrees"]),
                      r.get("uniformScale", 1.0), mesh_pose(r))
                     for r in records)

    def pose_changed(self, records):
        if self.signature is None:
            return
        updated = self.pose(records)
        if updated == self.signature:
            return
        if not self.automatic:
            self.clear(keep_idle_worker=self.process is None)
            return
        # Previously checked pairs are still valid when neither member moved.
        # An interrupted focus must be retried after the next edit commits.
        old, new = ({row[0]: row[1:] for row in pose} for pose in (self.signature, updated))
        moved = {key for key in old.keys() | new.keys() if old.get(key) != new.get(key)}
        self.signature = updated
        interrupted = self.focus if self.process is not None else None
        if interrupted:
            # Ignore the old answer without discarding the warm worker
            # and exact geometry indices. The queued focus is checked
            # after this answer drains.
            self.obsolete = True
        previous = len(self.crossings) + len(self.touches)
        self.forget_pairs(moved)
        if interrupted or len(self.crossings) + len(self.touches) != previous:
            self.message = self.automatic_status(pending=bool(len(records) > 1 and moved & new.keys()))
            self.changed.emit()
        # A transient placement may clear a valid pair, then return exactly
        # to its start without a history edit. The gesture still owes that
        # check; an interrupted query is not the only pending work.
        return moved.intersection(new) | (interrupted or set())

    def forget_pairs(self, keys):
        self.crossings = [pair for pair in self.crossings if keys.isdisjoint(pair)]
        self.touches = [pair for pair in self.touches if keys.isdisjoint(pair)]
        self.hits = {key for pair in self.crossings for key in pair}
        located = self.hits | {key for pair in self.touches for key in pair}
        self.bounds = {key: self.bounds[key] for key in located}
        self.contact_points = {pair: point for pair, point in self.contact_points.items() if keys.isdisjoint(pair)}

    def automatic_status(self, *, pending=False):
        if self.crossings or self.touches:
            checked = []
            if self.crossings:
                checked.append(f"已确认相交 {len(self.crossings)} 对")
            if self.touches:
                checked.append(f"仅接触 {len(self.touches)} 对")
            if pending:
                checked.append("修改后的物体待检查")
            return "摆位后检查：" + " · ".join(checked)
        return ("摆位后检查：修改后的物体待检查" if pending else
                "摆位后检查：本次未检出表面相交")

    def stop_process(self):
        process, self.process = self.process, None
        self.obsolete = False
        if process is not None:
            self.retiring.add(process)
            if self.worker is process:
                self.worker = None  # Discard a running obsolete answer, not the idle warm worker.
            stop_stage_worker(process)
        return process

    def release_idle_worker(self):
        if self.worker is not None:
            idle, self.worker = self.worker, None
            self.retiring.add(idle)
            idle.closeWriteChannel()

    def retire_worker(self):
        if self.worker is not None and self.worker is self.process:
            self.release_after_check = True
        else:
            self.release_idle_worker()

    def clear(self, *, keep_idle_worker=False):
        self.stop_process()
        self.release_after_check = False
        if not keep_idle_worker:
            self.release_idle_worker()
        self.signature = None
        self.automatic = False
        self.focus = None
        self.hits.clear()
        self.crossings.clear()
        self.touches.clear()
        self.enclosures.clear()
        self.unresolved.clear()
        self.open_mouth.clear()
        self.bounds.clear()
        self.contact_points.clear()
        self.message = ""
        self.changed.emit()

    def start(self, records, *, enclosure=False, focus=None):
        if self.process is not None:
            self.clear()
            return
        self.signature = self.pose(records)
        if focus is not None and self.automatic:
            self.forget_pairs(focus)
        else:
            self.hits.clear()
            self.crossings.clear()
            self.touches.clear()
            self.enclosures.clear()
            self.unresolved.clear()
            self.open_mouth.clear()
            self.bounds.clear()
            self.contact_points.clear()
        self.enclosure_mode = enclosure
        self.automatic = focus is not None
        self.focus = focus
        self.message = ("摆位后检查：正在核对场景摆位…" if self.automatic else
                        "正在检查闭合网格包覆…" if enclosure else "正在检查网格表面…")
        command = [str(Path(__file__).with_name("stage_intersections.py"))]
        if self.automatic or self.worker is not None:
            # Reuse only geometry owned by an existing automatic worker.
            # A manual check still includes every pair and computes its own result.
            self.start_worker(command, {"objects": records, "focus": sorted(focus) if focus is not None else None,
                                        "enclosure": enclosure})
            self.changed.emit()
            return
        process = QProcess(self)
        self.process = process

        def send():
            if self.process is not process:
                stop_stage_worker(process)
                return
            process.write(json.dumps(records).encode())
            process.closeWriteChannel()

        process.started.connect(send)
        process.finished.connect(lambda code, _: self.finished(process, code))
        process.errorOccurred.connect(lambda error: self.finished(process, 1) if error == QProcess.FailedToStart else None)
        if enclosure:
            command.append("--enclosure")
        process.start("setsid", [self.render_python, *command])
        self.changed.emit()

    def start_worker(self, command, request):
        payload = (json.dumps(request) + "\n").encode()
        if self.worker is not None:
            self.process = self.worker
            self.process.write(payload)
            return
        worker = self.worker = self.process = QProcess(self)
        pending = bytearray()

        def receive():
            pending.extend(bytes(worker.readAllStandardOutput()))
            if self.process is worker and b"\n" in pending:
                line, _, rest = pending.partition(b"\n")
                pending[:] = rest
                self.accept(worker, line)

        def stopped():
            self.retiring.discard(worker)
            if self.worker is worker:
                self.worker = None
            self.accept(worker, b"")
            worker.deleteLater()

        worker.readyReadStandardOutput.connect(receive)
        worker.started.connect(lambda: worker.write(payload))
        worker.finished.connect(stopped)
        worker.errorOccurred.connect(lambda error: stopped() if error == QProcess.FailedToStart else None)
        worker.start("setsid", [self.render_python, *command, "--stream"])

    def finished(self, process, code):
        self.retiring.discard(process)
        self.accept(process, bytes(process.readAllStandardOutput()) if not code else b"")
        process.deleteLater()

    def accept(self, process, payload):
        if self.process is process:
            self.process = None
            if self.release_after_check:
                self.release_after_check = False
                self.release_idle_worker()
            if self.obsolete:
                self.obsolete = False
                self.changed.emit()
                return
            try:
                result = json.loads(payload)
                self.hits.update(result["hits"])
                self.crossings.extend(result["crossings"])
                self.touches.extend(result["touches"])
                self.bounds.update(result["bounds"])
                self.contact_points.update((tuple(entry["ids"]), entry["worldM"])
                                           for entry in result.get("contactPoints", ()))
                if self.automatic:
                    self.message = self.automatic_status()
                elif "enclosures" in result:
                    self.enclosures = result["enclosures"]
                    self.unresolved = result["unresolved"]
                    self.open_mouth = {tuple(pair) for pair in result["openMouth"]}
                    self.message = (f"包覆：{len(self.enclosures)} 对 · "
                                    f"表面相交：{len(self.hits)} 件 · 未判：{len(self.unresolved)} 对")
                else:
                    self.message = f"表面相交：{len(self.hits)} 个物体" if self.hits else "未检出表面相交"
                if not self.automatic and self.touches:
                    self.message += f" · 仅接触 {len(self.touches)} 对"
                if result["skipped"]:
                    self.message += f" · {len(result['skipped'])} 件未检查"
            except (ValueError, KeyError):
                self.message = "无法完成包覆检查" if self.enclosure_mode else "无法完成表面检查"
            self.changed.emit()

    def close(self):
        self.clear()
        for process in tuple(self.retiring):
            process.waitForFinished()
