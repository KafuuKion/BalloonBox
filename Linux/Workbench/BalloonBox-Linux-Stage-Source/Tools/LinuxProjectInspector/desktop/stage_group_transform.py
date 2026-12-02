"""Rigid placement edits on the actual world pivots of a selected group."""
import math

from stage_camera import film_basis, screen_axis_translation, screen_translation


def group_centre(objects, pivots):
    world = [(item["translationM"], pivots[item["id"]]) for item in objects if item["id"] in pivots]
    return [math.fsum(move[axis] + pivot[axis] for move, pivot in world) / len(world) for axis in range(3)]


def axis_rotation(axis, angle):
    c, s = math.cos(angle), math.sin(angle)
    if axis == 0:
        return ((1., 0., 0.), (0., c, -s), (0., s, c))
    if axis == 1:
        return ((c, 0., s), (0., 1., 0.), (-s, 0., c))
    return ((c, -s, 0.), (s, c, 0.), (0., 0., 1.))


def mat_vec(m, vector):
    return [sum(a * b for a, b in zip(row, vector)) for row in m]


def mat_mul(a, b):
    columns = tuple(zip(*b))
    return tuple(tuple(sum(x*y for x, y in zip(row, col)) for col in columns) for row in a)


def stage_orientation(degrees):
    x, y, z = map(math.radians, degrees)
    # The actual VTK placement performs Y, then X, then Z.
    return mat_mul(mat_mul(axis_rotation(2, z), axis_rotation(0, x)), axis_rotation(1, y))


def stage_angles(matrix):
    side = math.hypot(matrix[2][0], matrix[2][2])
    x = math.atan2(matrix[2][1], side)
    if side > 1e-12:
        y = math.atan2(-matrix[2][0], matrix[2][2])
        z = math.atan2(-matrix[0][1], matrix[1][1])
    else:
        # At the Euler singularity only the combined Y/Z angle is visible.
        y, z = 0., math.atan2(matrix[1][0], matrix[0][0])
    return list(map(math.degrees, (x, y, z)))


class GroupGesture:
    def __init__(self, snapshot, pivots, selected, *, rotation, axis, direction=None, pivot_override=None):
        self.snapshot, self.selected = snapshot, selected
        self.target_ids = set(pivots)
        self.centre = group_centre(snapshot[0], pivots)
        self.rotation, self.axis = rotation, axis
        self.direction, self.pivot_override = direction, pivot_override
        if pivot_override is not None:
            self.centre = pivot_override
        self.active = False
        self.original = {}
        for item in snapshot[0]:
            if item["id"] in pivots:
                pivot = pivots[item["id"]]
                move, degrees = item["translationM"], item["rotationDegrees"]
                world = [a+b for a,b in zip(pivot, move)]
                orientation = stage_orientation(degrees) if self.rotation else None
                self.original[item["id"]] = move, degrees, world, orientation

    def apply(self, objects, value):
        delta = math.remainder(value, 360.) if self.rotation else value / 1000
        rotation = None
        if self.rotation and delta:
            angle = math.radians(delta)
            rotation = turn_about(self.direction, angle) if self.direction is not None else axis_rotation(self.axis, angle)
        self.apply_delta(objects, delta, rotation)

    def apply_delta(self, objects, delta, rotation):
        previous, self.active = self.active, bool(delta)
        if not (self.active or previous):
            return
        for item in objects:
            if item["id"] not in self.target_ids:
                continue
            move, degrees, world, old_rotation = self.original[item["id"]]
            if rotation:
                if len(self.target_ids) > 1 or self.pivot_override is not None:
                    offset = [a - b for a, b in zip(world, self.centre)]
                    orbit = mat_vec(rotation, offset)
                    item["translationM"] = [p + (b-a) if b != a else p for p, a, b in zip(move, offset, orbit)]
                item["rotationDegrees"] = stage_angles(mat_mul(rotation, old_rotation))
            else:
                item["translationM"] = list(move)
                if self.rotation:
                    item["rotationDegrees"] = list(degrees)
                elif self.direction is not None:
                    item["translationM"] = [position + component * delta for position, component in zip(move, self.direction)]
                else:
                    item["translationM"][self.axis] += delta


class PlaneMove:
    """Place a selection in the camera plane or along a scene axis."""

    rotation = False
    transform = "translationM"

    def __init__(self, snapshot, selected, pivots, camera, width, height, origin):
        self.snapshot, self.selected, self.target_ids = snapshot, selected, set(pivots)
        self.center = group_centre(snapshot[0], pivots)
        self.camera, self.width, self.height = camera, width, height
        self.origin = self.pointer = origin
        self.axis = None
        self.positions = {item["id"]: item["translationM"] for item in snapshot[0] if item["id"] in pivots}
        self.shift, self.touched = [0., 0., 0.], False

    @property
    def active(self):
        return any(self.shift)

    def constrain(self, axis):
        if self.axis == axis:
            self.axis = None
        elif self.axis_translation(0., 0., axis) is None:
            return False
        else:
            self.axis = axis
        return True

    def axis_translation(self, dx, dy, axis):
        return screen_axis_translation(self.camera, self.width, self.height, dx, dy, self.center, axis)

    def place(self, objects, point):
        self.pointer = point
        if self.origin is None:
            self.origin = point
            return False
        dx, dy = (value - origin for value, origin in zip(point, self.origin))
        if self.axis is None:
            shift = screen_translation(self.camera, self.width, self.height, dx, dy, world=self.center)
        else:
            distance = self.axis_translation(dx, dy, self.axis)
            shift = [0., 0., 0.]
            shift[self.axis] = self.shift[self.axis] if distance is None else distance
        if shift == self.shift:
            return False
        self.shift, self.touched = shift, True
        for item in objects:
            if item["id"] in self.positions:
                item["translationM"] = [a + b if b else a for a, b in zip(self.positions[item["id"]], shift)]
        return True

def turn_about(unit, angle):
    """Right-handed world rotation around the current camera's unit normal."""
    x, y, z = unit
    c, s = math.cos(angle), math.sin(angle)
    k = 1 - c
    return ((c + x*x*k, x*y*k - z*s, x*z*k + y*s),
            (y*x*k + z*s, c + y*y*k, y*z*k - x*s),
            (z*x*k - y*s, z*y*k + x*s, c + z*z*k))


class ViewportTurn(GroupGesture):
    """Drive an exact scene rotation from the cursor angle around the projected pivot."""

    transform = "rotationDegrees"

    def __init__(self, snapshot, selected, pivots, camera, centre, origin):
        super().__init__(snapshot, pivots, selected, rotation=True, axis=None)
        self.view_normal = film_basis(camera)[0]
        self.centre_pixel = centre
        self.pointer = origin
        self.origin = self.azimuth(origin)
        self.applied = None
        self.touched = False

    def azimuth(self, point):
        if point is not None:
            x, y = point[0] - self.centre_pixel[0], self.centre_pixel[1] - point[1]
            if x or y:
                return math.atan2(y, x)

    def constrain(self, axis):
        self.axis = None if axis == self.axis else axis
        return True

    def place(self, objects, point):
        self.pointer = point
        angle = self.azimuth(point)
        if angle is None:
            return False
        if self.origin is None:
            self.origin = angle
            return False
        delta = math.remainder(angle - self.origin, math.tau)
        change = (self.axis, delta) if delta else None
        if change == self.applied:
            return False
        self.applied, self.touched = change, True
        rotation = None
        if delta:
            rotation = turn_about(self.view_normal, delta) if self.axis is None else axis_rotation(self.axis, delta)
        self.apply_delta(objects, delta, rotation)
        return True
