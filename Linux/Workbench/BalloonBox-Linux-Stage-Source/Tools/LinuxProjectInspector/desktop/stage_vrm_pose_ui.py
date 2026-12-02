"""Resolve exact actors or deliberately transfer supported VRM semantics."""
import json
import os
import shutil
from pathlib import Path

from PyQt5.QtCore import QIODevice, QSaveFile, Qt
from PyQt5.QtWidgets import QCheckBox, QFileDialog, QInputDialog, QMessageBox
from stage_portable import reserve_folder
from stage_anchor import portable_anchor, validate_portable_anchor
from stage_vrm_actor_choice import PoseActorChoiceDialog
from stage_vrm_pose import ENV, SUFFIX
from stage_vrm_native_pose import POSE_FILTER, read_pose, resolve_native_pose
from stage_vrm_pose_transfer import BASIS, Rig, capture_transfer, transfer_to


def restore_actor(actor, pose, *, live_expression):
    restored = dict(actor)
    if live_expression:
        restored.pop("portablePose", None)
        if weights := pose.get("meshExpressions"):
            restored["expressionWeights"] = weights
        else:
            restored.pop("expressionWeights", None)
    else:
        restored["portablePose"] = pose
        restored.pop("expressionWeights", None)
    return restored


def anchor_only(pose):
    return (pose.get("restoreActorRest") is not True and "actorAnchor" in pose and pose.get("version") == 1
            and pose.get("jointLocalRotation") == {} and "hipsTranslationM" not in pose and not pose.get("meshExpressions"))


def selected_pose(stage, *, include_rest=False):
    return actor_pose(stage, stage.selected_object(), include_rest=include_rest)


def actor_pose(stage, actor, *, include_rest=False):
    if actor is None or Path(actor["asset"]).suffix.lower() != ".vrm":
        return None
    row = stage.rows.get(actor["id"], {})
    identity = row.get("sourceSHA256")
    if not identity or stage.import_batch is not None:
        return None
    if saved := actor.get("portablePose"):
        # The renderer samples this authored snapshot directly; face edits from
        # before its application are not visible and must not leak into it.
        joints = saved["jointLocalRotation"]
        hips = saved.get("hipsTranslationM")
        expressions = saved.get("meshExpressions") or {}
    else:
        joints = {}
        hips = None
        expressions = actor.get("expressionWeights", {})
    anchor = portable_anchor(actor, row["proxy"]["pivot"]) if "proxy" in row else None
    at_rest = not (joints or expressions or hips is not None)
    if not (include_rest or not at_rest or anchor):
        return None
    return actor, {
        "version": 2 if expressions else 1,
        "modelSHA256": identity,
        "requestedInstance": actor["id"],
        "jointLocalRotation": joints,
        **({"hipsTranslationM": hips} if hips is not None else {}),
        **({"meshExpressions": expressions} if expressions else {}),
        **({"actorAnchor": anchor} if anchor is not None else {}),
        **({"restoreActorRest": True} if include_rest and at_rest else {}),
    }


def save_selected(stage):
    current = selected_pose(stage, include_rest=True)
    if current is None:
        return
    actor, pose = current
    ordinal = stage.objects.index(actor) + 1
    folder = stage.path.parent if stage.path else Path.home()
    name = f"{Path(actor['asset']).stem} - {ordinal}{SUFFIX}"
    dialog = QFileDialog(stage, "保存所选人物的姿势、表情和已绑定锚点", str(folder / name),
                         "便携 VRM 姿势 (*.vrm-pose.json)")
    dialog.setOption(QFileDialog.DontUseNativeDialog)
    dialog.setAcceptMode(QFileDialog.AcceptSave)
    dialog.setDefaultSuffix(SUFFIX.lstrip("."))
    save_anchor_only = None
    if pose.get("restoreActorRest") and "actorAnchor" in pose:
        save_anchor_only = QCheckBox("仅保存锚点（不覆盖姿势和表情）", dialog)
        pane = dialog.layout()
        pane.addWidget(save_anchor_only, pane.rowCount(), 0, 1, pane.columnCount())
    if not dialog.exec():
        return
    if save_anchor_only is not None and save_anchor_only.isChecked():
        del pose["restoreActorRest"]
    path = Path(dialog.selectedFiles()[0])
    if not path.name.endswith(SUFFIX):
        stage.report("请使用 .vrm-pose.json；这不是原生 .bbpose。")
        return
    pose = transferable_pose(actor, pose)
    content = pose_bytes(pose)
    target = QSaveFile(str(path))
    if not target.open(QIODevice.WriteOnly) or target.write(content) != len(content) or not target.commit():
        stage.report(f"未保存人物姿势：{target.errorString()}")
        return
    with_anchor = "，含演员锚点" if "actorAnchor" in pose else ""
    description = "所选人物的锚点（不含姿势覆盖）" if anchor_only(pose) else f"所选人物的姿势与表情{with_anchor}"
    stage.report(f"已保存{description}：{path.name}。未修改场景或原模型。")


def pose_bytes(pose):
    return (json.dumps(pose, ensure_ascii=False, indent=2) + "\n").encode("utf-8")


def save_cast_poses(stage, records, name):
    folder = stage.path.parent if stage.path else Path.home()
    parent = QFileDialog.getExistingDirectory(stage, "批量保存所选人物姿势 · 选文件夹", str(folder))
    if not parent:
        return
    destination = None
    try:
        destination = reserve_folder(Path(parent), "所选人物姿势")
        for index, (actor, pose) in enumerate(records, 1):
            # Individually readable, independently named and safe for same-name actors.
            path = destination / f"{index:02d} - {name(actor)}{SUFFIX}"
            with path.open("xb") as output:
                output.write(pose_bytes(transferable_pose(actor, pose)))
    except OSError as error:
        if destination is not None:
            shutil.rmtree(destination, ignore_errors=True)  # Only the new unsuccessful export.
        stage.report(f"未保存这批人物姿势：{error}")
        return
    stage.report(f"已保存 {len(records)} 位人物的独立姿势记录：{destination}。未修改场景或原模型。")


def transferable_pose(actor, pose):
    if not anchor_only(pose) and (pose["jointLocalRotation"] or pose.get("meshExpressions")):
        try:
            return {**pose, "humanoidTransfer": capture_transfer(Rig(actor["asset"], pose["modelSHA256"]), pose)}
        except (OSError, KeyError, TypeError, ValueError):
            pass  # An exact-source record is still usable without retarget metadata.
    return pose


def pose_tool_available(stage):
    if not os.environ.get(ENV):
        stage.report(f"未连接独立 VRM 恢复工具；用 {ENV} 指定启动器。")
        return False
    return True


def choose_group(stage, files=None):
    if stage.import_batch is not None:
        stage.report("当前模型操作尚未完成。")
        return
    if not pose_tool_available(stage):
        return
    if files is None:
        files, _ = QFileDialog.getOpenFileNames(stage, "恢复 VRM 姿势与表情", "", POSE_FILTER)
    if not files:
        return
    if request := pose_request(stage, files, stage.objects):
        stage.begin_asset_lookup(request, "正在读取作者姿势；当前摆位暂不改动。")


def pose_request(stage, files, objects):
    def read_files():
        for file in files:
            path = Path(file)
            yield path.name, path.parent, read_pose(path)

    return plan_pose_request(stage, read_files(), objects)


def plan_pose_request(stage, sources, objects, *, target_id=None):
    candidates = [obj for obj in objects if (target_id is None or obj["id"] == target_id)
                  and Path(obj["asset"]).suffix.lower() == ".vrm" and Path(obj["asset"]).is_file()]
    jobs, selected, replaced = [], set(), []
    planned = []

    def name(obj):
        return f"{objects.index(obj) + 1} · {obj.get('displayName') or Path(obj['asset']).name}"

    def append_exact(match, pose, label, *, confirm=False):
        # Do not silently treat a native adapter or a library capture as an
        # actor. Target identity is rechecked by the existing render worker.
        selected.add(match["id"])
        anchor = validate_portable_anchor(pose["actorAnchor"]) if "actorAnchor" in pose else None
        if anchor_only(pose):
            replaced.append(f"{name(match)} ← {label}（仅锚点，保留姿势与表情）")
            jobs.append({**stage.with_source_identity(match),
                         "anchorOnly": True, "restoredActorAnchor": anchor})
            return
        if "nativeJointDeltas" in pose:
            pose = resolve_native_pose(pose, Rig(match["asset"], pose["modelSHA256"]))
        manual_only = pose.get("manualOnlyAttachments", [])
        restore_rest = pose.get("restoreActorRest") is True
        pose = {key: value for key, value in pose.items()
                if key not in ("humanoidTransfer", "actorAnchor", "unboundNativePose", "manualOnlyAttachments",
                               "restoreActorRest")}
        prior = match.get("portablePose")
        expressions = match.get("expressionWeights")
        if manual_only:
            replaced.append(f"{name(match)} ← {label}（仅应用骨骼和表情，不恢复附件中的"
                            + "、".join(manual_only) + "；场景现有锚点不改）")
        elif restore_rest and (prior or expressions):
            replaced.append(f"{name(match)} ← {label}（恢复默认姿势和表情" + ("，含锚点）" if anchor else "）"))
        elif confirm or anchor is not None or (prior and prior != pose) or (expressions and
                (pose.get("jointLocalRotation") or expressions != pose.get("meshExpressions"))):
            replaced.append(f"{name(match)} ← {label}" + ("（包含锚点）" if anchor else ""))
        jobs.append({**stage.with_source_identity(match), "portablePose": pose,
                     **({"restoredActorAnchor": anchor} if anchor is not None else {})})

    try:
        for label, directory, pose in sources:
            matches = [obj for obj in candidates if pose["modelSHA256"] and
                       stage.expected_source(obj) == pose["modelSHA256"]]
            exact = next((obj for obj in matches if obj["id"] == pose.get("requestedInstance")), None)
            if exact is not None:
                if exact["id"] in selected:
                    raise ValueError(f"{label} 与另一份记录指定了同一演员。")
                selected.add(exact["id"])
            planned.append((label, directory, pose, matches, exact))

        # Resolve every exact/source match before offering any cross-source target.
        unmatched = []
        for label, directory, pose, matches, match in planned:
            if match is None:
                matches = [obj for obj in matches if obj["id"] not in selected]
                if not matches:
                    unmatched.append((label, directory, pose))
                    continue
                if len(matches) == 1:
                    match = matches[0]
                else:
                    chooser = PoseActorChoiceDialog(stage, label, matches, objects)
                    if not chooser.exec() or (match := chooser.chosen()) is None:
                        stage.report("已取消恢复；本批次未改动场景。")
                        return
            append_exact(match, pose, label)
        for label, directory, pose in unmatched:
            if anchor_only(pose):
                raise ValueError(f"{label} 只含原模型锚点，但没有可用的同源演员。")
            available = [obj for obj in candidates if obj["id"] not in selected and stage.expected_source(obj)]
            if not available:
                raise ValueError(f"{label} 没有尚未分配的可用 VRM 演员。")
            if pose.get("unboundNativePose"):
                match = choose_actor(stage, f"{label} 没有保存原人物指纹。请选择原人物的实例；"
                                     "手调骨姿按该人物的作者局部轴解释，不做跨模型转换。",
                                     available, name, "指定旧姿势的原人物")
                if match is None:
                    return
                append_exact(match, {**pose, "modelSHA256": stage.expected_source(match)}, label, confirm=True)
                continue
            match = choose_actor(stage, f"{label}：未找到同源演员。可选其他人物，仅传递共有动作与表情。",
                                 available, name, "选择要应用到的人物")
            if match is None:
                return
            record = cross_source_pose(stage, label, directory, pose, match, name(match))
            if record is None:
                return
            selected.add(match["id"])
            jobs.append({**stage.with_source_identity(match), "portablePose": record})
    except (ValueError, KeyError, TypeError, OSError, OverflowError) as error:
        stage.report(f"未恢复 VRM 姿势：{error}")
        return
    if replaced:
        confirmation = QMessageBox(
            QMessageBox.Question, "确认应用所选人物姿势？",
            "按下列条目应用；标注「仅锚点」时保留当前姿势和表情。可一次撤回，原模型不改。\n\n" + "\n".join(replaced),
            QMessageBox.Yes | QMessageBox.Cancel, stage)
        confirmation.setTextFormat(Qt.PlainText)
        confirmation.setDefaultButton(QMessageBox.Cancel)
        if confirmation.exec() != QMessageBox.Yes:
            stage.report("已取消替换；本批次未改动场景。")
            return
    actors = [{"id": item["id"], "source": item["asset"]} for item in candidates]
    return {"poses": jobs, "actors": actors}



def choose_actor(stage, prompt, actors, name, title):
    labels = [name(obj) for obj in actors]
    initial = next((i for i, obj in enumerate(actors) if obj["id"] == stage.selection), 0)
    label, accepted = QInputDialog.getItem(stage, title, prompt, labels, initial, False)
    if not accepted:
        stage.report("已取消恢复；本批次未改动场景。")
        return None
    return actors[labels.index(label)]


def cross_source_pose(stage, pose_name, directory, pose, actor, label):
    transfer = pose.get("humanoidTransfer")
    if not isinstance(transfer, dict) or transfer.get("basis") != BASIS:
        # Old exact snapshots carry local rotations, not the source's rest
        # bases. The original model supplies those without being imported.
        source, _ = QFileDialog.getOpenFileName(
            stage, "旧姿势：选原人物 VRM 以读取关节方向（不导入场景）", str(directory), "VRM 模型 (*.vrm)")
        if not source:
            stage.report("已取消恢复；本批次未改动场景。")
            return None
        rig = Rig(source, pose["modelSHA256"])
        if "nativeJointDeltas" in pose:
            pose = resolve_native_pose(pose, rig)
        transfer = capture_transfer(rig, pose)
    result, joints, morphs, skipped = transfer_to(actor, stage.expected_source(actor), pose, transfer)
    if not (joints or morphs):
        raise ValueError(f"{pose_name} 与 {label} 没有可用的共有动作或预设表情；未映射："
                         + "、".join(skipped))
    attachments = pose.get("manualOnlyAttachments", [])
    native_note = ("不恢复原生姿势附件中的" + "、".join(attachments) + "。\n" if attachments else "")
    confirmation = QMessageBox(
        QMessageBox.Question, "应用共有 VRM 姿势",
        f"{pose_name} → {label}\n\n"
        f"人体关节：{'、'.join(joints) or '无'}\n预设表情：{'、'.join(morphs) or '无'}\n"
        f"未映射：{'、'.join(skipped) or '无'}\n\n"
        f"{native_note}"
        "只替换列出的关节和表情。其余现有动作、表情、锚点、头发和原模型不改；可一次撤回。",
        QMessageBox.Yes | QMessageBox.Cancel, stage)
    confirmation.setTextFormat(Qt.PlainText)
    confirmation.setDefaultButton(QMessageBox.Cancel)
    if confirmation.exec() != QMessageBox.Yes:
        stage.report("已取消恢复；本批次未改动场景。")
        return None
    return result
