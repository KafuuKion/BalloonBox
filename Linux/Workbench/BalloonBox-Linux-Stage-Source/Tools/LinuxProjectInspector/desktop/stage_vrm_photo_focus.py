"""Sample the real photographed surface at the selected posed VRM eyes."""
import math

from PyQt5.QtCore import QRectF

from stage_camera import central_focus_distance
from stage_proxy import project_to_stage, stage_transform
from stage_vrm_bone_picker import joint_positions
from stage_vrm_pose_transfer import Rig, joint_rest


def portrait_samples(stage, view, actor_ids):
    width, height = view["view"]
    canvas = QRectF(0, 0, width, height)
    project, _ = project_to_stage(canvas, view["camera"], aspect=view["aspect"])
    requests = []
    for actor in stage.objects:
        key = actor["id"]
        if key not in actor_ids or not (proxy := stage.rows.get(key, {}).get("proxy")):
            continue
        try:
            rig = Rig(actor["asset"], stage.expected_source(actor))
            eyes = [eye for eye in ("leftEye", "rightEye") if eye in rig.bones]
            for eye in eyes:
                joint_rest(rig.nodes, rig.parents, rig.bones[eye])
            pose = (actor.get("portablePose") or {}).get("jointLocalRotation", {})
            points = joint_positions(rig, eyes, pose)
        except (KeyError, OSError, TypeError, ValueError, IndexError):
            continue
        into_world = stage_transform(proxy["pivot"], actor)
        for position in points.values():
            point = project(into_world.map(position))
            if point is not None and 0 <= point.x() < width and 0 <= point.y() < height:
                requests.append((key, (int(point.x()), int(point.y()))))
    return requests


def portrait_interval(view, requests, hits, curvature):
    used, distances = set(), []
    for (identity, pixel), hit in zip(requests, hits):
        if identity != hit.get("pickedObject"):
            continue  # Do not focus on a prop or different actor in front.
        distance = central_focus_distance(view, pixel, hit["pickedCameraDepthM"], curvature)
        if distance is not None and math.isfinite(distance):
            used.add(identity)
            distances.append(distance)
    return used, distances
