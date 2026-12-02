"""Reuse genuine rendered pixels while an affine view change awaits EGL."""
from itertools import product
import math

from PyQt5.QtCore import QPointF, QRectF
from PyQt5.QtGui import QVector3D

from stage_camera import film_basis, lens_angle, vertical_half_span
from stage_proxy import project_to_stage, stage_transform


def pixels_available(canvas, previous, rows):
    # Moving away from the old frame edges is valid only when no geometry
    # could be newly revealed. Check the previous projected bounds.
    usable = canvas.adjusted(3, 3, -3, -3)
    project, _ = project_to_stage(canvas, previous["camera"])
    for obj in previous["objects"]:
        proxy = rows.get(obj["id"], {}).get("proxy")
        if proxy is None:
            return False
        matrix = stage_transform(proxy["pivot"], obj)
        b = proxy["bounds"]
        for corner in product(b[:2], b[2:4], b[4:6]):
            point = project(matrix.map(QVector3D(*corner)))
            if point is None or not usable.contains(point):
                return False
    return True


def reproject_rect(canvas, proposed, previous, rows):
    if canvas.isEmpty() or previous is None:
        return None
    # The existing rendered pixels can still respond to a safe affine
    # camera change while the editor switches its mesh quality underneath.
    if any(proposed[k] != previous[k] for k in proposed
           if k not in ("camera", "previewMeshes", "previewMeshActors")):
        return None
    old, cur = previous["camera"], proposed["camera"]
    projection = ("angles", "rollDegrees", "fitSpanM", "focalLengthMM", "exifPhotoPixels")
    if old == cur or any(old.get(k) != cur.get(k) for k in projection):
        return None
    origin, focus = old.get("focusM"), cur.get("focusM")
    if origin is None or focus is None or not cur.get("fitSpanM"):
        return None

    aspect = proposed["aspect"]
    angle = lens_angle(cur, *aspect)
    if angle is not None:
        if origin != focus:  # A perspective pan moves different depths differently.
            return None
        ratio = math.tan(math.radians(lens_angle(old, *aspect) / 2)) / math.tan(math.radians(angle / 2))
        delta = QPointF()
    else:
        ratio = cur["zoom"] / old["zoom"]
        _, right, up = film_basis(cur)
        shift = [p - c for p, c in zip(origin, focus)]
        density = canvas.height() / (2 * vertical_half_span(cur, canvas.width(), canvas.height()))
        delta = QPointF(density * sum(a*b for a,b in zip(shift, right)),
                        -density * sum(a*b for a,b in zip(shift, up)))

    W, H = canvas.width() * ratio, canvas.height() * ratio
    centre = canvas.center() + delta
    result = QRectF(centre.x() - W / 2, centre.y() - H / 2, W, H)
    if result.contains(canvas) or pixels_available(canvas, previous, rows):
        return result
    return None
