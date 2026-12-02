"""Screen-picked pose handles; camera projection matches the native stage."""
from dataclasses import dataclass
import math

from PyQt5.QtCore import QPointF, Qt
from PyQt5.QtGui import QColor, QMatrix4x4, QPainter, QPainterPath, QPen, QVector3D

from stage_proxy import project_to_stage
from stage_camera import depth_at, film_basis, vertical_half_span

AXES = (QVector3D(1, 0, 0), QVector3D(0, 1, 0), QVector3D(0, 0, 1))
TINTS = ("#ff665d", "#7bd856", "#68aeff")
RING_STEPS = 48
HANDLE_LINE_WIDTH = 2


def dot(a, b):
    return a.x() * b.x() + a.y() * b.y()


def cross(a, b):
    return a.x() * b.y() - a.y() * b.x()


@dataclass
class Handle:
    key: str
    axis: int
    centre: QPointF
    points: tuple
    direction: QPointF
    other: QPointF | None = None
    unit: tuple[float, float, float] | None = None
    perspective: tuple[float, float, float] | None = None


def handles(size, camera, item, pivot, mode, *, local_axes=None, rotation_pivot=None):
    if size.isEmpty() or camera["focusM"] is None or camera["fitSpanM"] is None:
        return []
    project, _ = project_to_stage(size, camera)
    centre_world = QVector3D(*pivot) + QVector3D(*item["translationM"])
    centre = project(centre_world)
    if centre is None:
        return []
    world = (centre_world.x(), centre_world.y(), centre_world.z())
    scale = vertical_half_span(camera, size.width(), size.height(), world)
    metres_per_pixel = 2 * scale / size.height()
    turn_world = QVector3D(*rotation_pivot) if rotation_pivot is not None else centre_world
    turn_centre = centre if rotation_pivot is None else project(turn_world)
    turn_scale = (vertical_half_span(camera, size.width(), size.height(), rotation_pivot) * 2 / size.height()
                  if rotation_pivot is not None and turn_centre is not None else metres_per_pixel)
    handles = []
    perspective = mode in ("move", "both") and camera.get("focalLengthMM") is not None
    back, depth = (film_basis(camera)[0], depth_at(camera, world)) if perspective else (None, None)
    x, _, z = item["rotationDegrees"]
    for axis, default_unit in enumerate(AXES):
        world_axis = tuple(local_axes[axis]) if local_axes is not None else None
        unit = QVector3D(*world_axis) if world_axis is not None else default_unit
        if mode in ("move", "both"):
            length = 44 * metres_per_pixel
            tip = project(centre_world + length * unit)
            if tip is not None and dot(tip - centre, tip - centre) > 9:
                projection = None
                if back is not None:
                    axial = sum(a * b for a, b in zip(back, world_axis or (unit.x(), unit.y(), unit.z())))
                    projection = (depth, axial, length)
                handles.append(Handle("translationM", axis, centre, (centre, tip), (tip - centre) / length,
                                      unit=world_axis, perspective=projection))
        if mode in ("rotate", "both") and turn_centre is not None:
            # Euler angles in vtkProp3D are Rz Rx Ry. Match the actual rotation
            # axis of the editable component, not a false world-axis rotation.
            basis = QMatrix4x4()
            if axis < 2:
                basis.rotate(z, 0, 0, 1)
            if axis == 1:
                basis.rotate(x, 1, 0, 0)
            axes = ((axis + 1) % 3, (axis + 2) % 3)
            plane = ([QVector3D(*local_axes[i]) for i in axes] if local_axes is not None else
                     [basis.mapVector(AXES[i]) for i in axes])
            first, second = [project(turn_world + (61 * turn_scale) * direction) for direction in plane]
            if first is None or second is None:
                continue
            u, v = first - turn_centre, second - turn_centre
            ring = tuple(turn_centre + math.cos(theta) * u + math.sin(theta) * v
                         for theta in (math.tau * j / RING_STEPS for j in range(RING_STEPS + 1)))
            handles.append(Handle("rotationDegrees", axis, turn_centre, ring, u, v, world_axis))
    return handles


def paint_handles(widget, handles, active):
    if not handles:
        return
    painter = QPainter(widget)
    painter.setRenderHint(QPainter.Antialiasing)
    for handle in sorted(handles, key=lambda h: h.key != "rotationDegrees"):
        color = QColor(TINTS[handle.axis])
        if active == (handle.key, handle.axis):
            color = color.lighter(145)
        path = QPainterPath(handle.points[0])
        for point in handle.points[1:]:
            path.lineTo(point)
        # Dark edge keeps the same handle readable over dark and light assets.
        painter.setPen(QPen(QColor("#19212a"), 4, Qt.SolidLine, Qt.RoundCap))
        painter.drawPath(path)
        painter.setPen(QPen(color, HANDLE_LINE_WIDTH, Qt.SolidLine, Qt.RoundCap))
        painter.drawPath(path)
        if handle.key == "translationM":
            tip = handle.points[-1]
            painter.setBrush(color)
            painter.drawEllipse(tip, 4, 4)
            painter.drawText(tip + QPointF(5, -5), ("局" if handle.unit is not None else "") + "XYZ"[handle.axis])
    painter.end()


def pick(handles, position):
    tips = [(dot(position - h.points[-1], position - h.points[-1]), h)
            for h in handles if h.key == "translationM"]
    if tips:
        error, handle = min(tips, key=lambda tip: tip[0])
        if error <= 25:
            return handle, 0
    pick_radius = 8
    best = (True, pick_radius ** 2, None, 0)
    for handle in handles:
        if handle.key == "rotationDegrees":
            offset = position - handle.centre
            u, v = handle.direction, handle.other
            # The projected ring is centre + cos(t)*u + sin(t)*v.
            # Reject only outside its conservative screen box plus the
            # existing segment tolerance; nearby hits still use real segments.
            if (abs(offset.x()) > abs(u.x()) + abs(v.x()) + pick_radius
                    or abs(offset.y()) > abs(u.y()) + abs(v.y()) + pick_radius
                    or dot(offset, offset) < 18 ** 2):
                continue
        for i, (a, b) in enumerate(zip(handle.points, handle.points[1:])):
            if handle.key == "translationM":
                a = a + .42 * (b - a)
            segment = b - a
            squared_length = dot(segment, segment)
            if squared_length < 1:
                continue
            fraction = min(1, max(0, dot(position - a, segment) / squared_length))
            diff = position - (a + fraction * segment)
            error = dot(diff, diff)
            # Rotation rings are painted behind the move shaft. Inside the
            # actual colored line, an edge-on ring cannot steal that click.
            on_shaft = handle.key == "translationM" and error <= (HANDLE_LINE_WIDTH / 2) ** 2
            rank = (not on_shaft, error)
            if rank < best[:2]:
                best = (*rank, handle, (i + fraction) * math.tau / RING_STEPS)
    return best[2], best[3]


class HandleDrag:
    def __init__(self, handle, initial, position, angle):
        self.handle, self.value = handle, initial
        self.start, self.initial = position, initial
        self.previous = position
        self.angle = angle
        u, v = handle.direction, handle.other
        self.orbit_on_ring = v is not None and abs(cross(u, v)) > .12 * (dot(u, u) + dot(v, v))
        if self.orbit_on_ring:
            self.angle = self.ring_angle(position)
        self.tangent = -math.sin(angle) * u + math.cos(angle) * v if v is not None else u
        if handle.perspective is not None:
            depth, axial, length = handle.perspective
            shaft = handle.points[-1] - handle.centre
            fraction = max(0., min(1., dot(position - handle.centre, shaft) / dot(shaft, shaft)))
            # A handle resizes in world units as its centre changes eye
            # depth. Keep the fraction of the drawn shaft actually grabbed,
            # rather than making every click behave as if it were at the tip.
            self.tangent = self.tangent * (1 - (1 - fraction) * axial * length / depth)
        if v is not None and not self.orbit_on_ring:
            # Edge-on rotation is a relative drag. The true tangent near
            # a tip of the flattened ring can be almost zero; it still
            # gives direction, but must not set angular sensitivity.
            uu, vv = dot(u, u), dot(v, v)
            radius = math.sqrt((uu + vv + math.hypot(uu - vv, 2 * dot(u, v))) / 2)
            direction = self.tangent if dot(self.tangent, self.tangent) else (u if uu >= vv else v)
            self.tangent = direction * (radius / math.sqrt(dot(direction, direction)))

    def ring_angle(self, point):
        u, v = self.handle.direction, self.handle.other
        relative = point - self.handle.centre
        det = cross(u, v)
        return math.atan2(cross(u, relative) / det, cross(relative, v) / det)

    def update(self, position):
        if self.handle.perspective is not None:
            depth, axial, _ = self.handle.perspective
            apparent = dot(position - self.start, self.tangent) / dot(self.tangent, self.tangent)
            projected_depth = depth + axial * apparent
            # Invert perspective at the pressed pose, as for keyboard axis
            # placement. There is no point in front of the eye past the
            # vanishing point; leave the last valid pose visible there.
            if projected_depth > 0:
                self.value = self.initial + 1000 * apparent * depth / projected_depth
            self.previous = position
            return self.value
        if self.orbit_on_ring:
            angle = self.ring_angle(position)
            delta = math.degrees(math.remainder(angle - self.angle, math.tau))
            self.angle = angle
        else:
            delta = dot(position - self.previous, self.tangent) / dot(self.tangent, self.tangent)
            delta *= 1000 if self.handle.key == "translationM" else 180 / math.pi
        self.previous = position
        self.value += delta
        return self.value
