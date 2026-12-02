"""Qt's immediate, read-only outline of the model's latest requested pose."""
from itertools import product
import math

from PyQt5.QtCore import QPointF, QRectF, Qt
from PyQt5.QtGui import QColor, QMatrix4x4, QPainter, QPen, QRegion, QVector3D
from stage_camera import depth_at, film_basis, lens_angle, vertical_half_span


def stage_transform(pivot, item):
    move = QVector3D(*item["translationM"])
    centre = QVector3D(*pivot)
    x, y, z = item["rotationDegrees"]
    matrix = QMatrix4x4()
    matrix.translate(centre + move)
    # vtkProp3D in the stage applies Y then X then Z to a vertex.
    matrix.rotate(z, 0, 0, 1)
    matrix.rotate(x, 1, 0, 0)
    matrix.rotate(y, 0, 1, 0)
    matrix.scale(item.get("uniformScale", 1.0))
    matrix.translate(-centre)
    return matrix


def stage_world_bounds(pivot, item, local_bounds):
    matrix = stage_transform(pivot, item)
    corners = [matrix.map(QVector3D(*point))
               for point in product(local_bounds[:2], local_bounds[2:4], local_bounds[4:])]
    axes = ([getattr(point, key)() for point in corners] for key in ("x", "y", "z"))
    return [edge for values in axes for edge in (min(values), max(values))]


def project_to_stage(canvas, camera, *, aspect=None):
    width, height = canvas.width(), canvas.height()
    origin = canvas.center()
    camera_back, camera_right, camera_up = film_basis(camera)
    centre = QVector3D(*camera["focusM"])
    back, right, up = QVector3D(*camera_back), QVector3D(*camera_right), QVector3D(*camera_up)
    scale = vertical_half_span(camera, width, height)
    angle = lens_angle(camera, *(aspect or (width, height)))
    focus_depth = depth_at(camera)
    factor = width / (2 * math.tan(math.radians(angle / 2))) if angle is not None else None
    ortho_density = height / (2 * scale)

    def project(world):
        diff = world - centre
        density = ortho_density
        if factor is not None:
            depth = focus_depth - QVector3D.dotProduct(diff, back)
            if depth <= 0:
                return None
            density = factor / depth
        return QPointF(origin.x() + density * QVector3D.dotProduct(diff, right),
                       origin.y() - density * QVector3D.dotProduct(diff, up))

    return project, scale


def draw_box(painter, bounds, project):
    corners = [project(pt) for pt in product(bounds[:2], bounds[2:4], bounds[4:])]
    if painter is not None:
        for index in range(8):
            for bit in (1, 2, 4):
                if not index & bit and corners[index] is not None and corners[index | bit] is not None:
                    painter.drawLine(corners[index], corners[index | bit])
    return corners


def draw_intersections(widget, view, rows, ids, tint="#ff6f76", contact=None):
    camera, size = view["camera"], widget.frame_rect()
    if not ids or size.isEmpty() or camera["focusM"] is None or camera["fitSpanM"] is None:
        return
    project, _ = project_to_stage(size, camera)
    painter = QPainter(widget)
    painter.setRenderHint(QPainter.Antialiasing)
    painter.setPen(QPen(QColor(tint), 2, Qt.DashLine))
    for item in view["objects"]:
        proxy = rows.get(item["id"], {}).get("proxy")
        if item["id"] in ids and proxy:
            matrix = stage_transform(proxy["pivot"], item)
            draw_box(painter, proxy["bounds"], lambda pt: project(matrix.map(QVector3D(*pt))))
    if contact is not None:
        marker = project(QVector3D(*contact))
        if marker is not None and QRectF(size).contains(marker):
            painter.setClipRect(size)
            for color, width in (("#171a20", 5), ("#ffdc65", 3)):
                painter.setPen(QPen(QColor(color), width))
                painter.drawEllipse(marker, 6, 6)
                for arm in (QPointF(10, 0), QPointF(0, 10)):
                    painter.drawLine(marker - arm, marker + arm)
    painter.end()


def draw_observation_point(widget, camera, world):
    canvas = widget.frame_rect()
    if canvas.isEmpty():
        return
    project, _ = project_to_stage(canvas, camera)
    point = project(QVector3D(*world))
    if point is None or not canvas.contains(point):
        return
    painter = QPainter(widget)
    painter.setClipRect(canvas)
    painter.setRenderHint(QPainter.Antialiasing)
    painter.setPen(QPen(QColor("#8bcdf3"), 2))
    painter.drawEllipse(point, 5, 5)
    painter.drawLine(point - QPointF(8, 0), point + QPointF(8, 0))
    painter.drawLine(point - QPointF(0, 8), point + QPointF(0, 8))
    painter.end()


def draw_pose_proxy(widget, view, rows, *, damage_only=False):
    damage = QRegion()
    camera, size = view["camera"], widget.frame_rect()
    if size.isEmpty() or camera["focusM"] is None or camera["fitSpanM"] is None:
        return damage
    candidates = [item for item in view["objects"]
                  if not view["selection"] or item["id"] == view["selection"]]
    visible = [(item, rows[item["id"]]["proxy"]) for item in candidates
               if item["id"] in rows and "proxy" in rows[item["id"]]]
    if not visible:
        return damage
    project, scale = project_to_stage(size, camera)
    painter = None if damage_only else QPainter(widget)
    if painter is not None:
        painter.setRenderHint(QPainter.Antialiasing)
        tint = QColor("#74e7ff")
        painter.setPen(QPen(tint, 1.4, Qt.DashLine))
    for item, proxy in visible:
        matrix = stage_transform(proxy["pivot"], item)

        def at(source):
            return project(matrix.map(QVector3D(*source)))

        if view["section"] == "mouth" and proxy["mouth"]:
            origin, inward = proxy["mouth"]
            point = at(origin)
            line_end = at(tuple(x + direction * scale * 0.20 for x, direction in zip(origin, inward)))
            if point is not None and line_end is not None:
                if painter is not None:
                    painter.drawLine(point, line_end)
                    painter.drawEllipse(point, 3.5, 3.5)
                box = QRectF(point, line_end).normalized()
                damage += QRegion(box.adjusted(-5, -5, 5, 5).toAlignedRect())
        else:
            bounds = proxy["parts"].get(view["section"] or "", proxy["bounds"])
            corners = [p for p in draw_box(painter, bounds, at) if p is not None]
            if corners:
                x, y = zip(*((p.x(), p.y()) for p in corners))
                box = QRectF(QPointF(min(x), min(y)), QPointF(max(x), max(y)))
                damage += QRegion(box.adjusted(-2, -2, 2, 2).toAlignedRect())
    text = "快速摆位预览"
    if painter is not None:
        painter.setPen(tint)
        painter.drawText(QPointF(14, 24), text)
        painter.end()
    damage += QRegion(widget.fontMetrics().boundingRect(text).translated(14, 24).adjusted(-2, -2, 2, 2))
    return damage
