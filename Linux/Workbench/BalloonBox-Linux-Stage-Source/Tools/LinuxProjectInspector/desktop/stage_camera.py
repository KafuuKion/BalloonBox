"""Camera projection shared by native scene rendering and editing overlays."""
from itertools import product
import math

REFERENCE_GATE_MM = 36.0
FIT_HALF_SPAN = 0.57


def view_basis(angles):
    yaw, pitch = map(math.radians, angles)
    sy, cy, sp, cp = math.sin(yaw), math.cos(yaw), math.sin(pitch), math.cos(pitch)
    return (sy * cp, sp, cy * cp), (cy, 0, -sy), (-sy * sp, cp, -cy * sp)


def film_basis(camera):
    back, right, up = view_basis(camera["angles"])
    roll = math.radians(camera.get("rollDegrees", 0))
    if not roll:
        return back, right, up
    c, s = math.cos(roll), math.sin(roll)
    # Positive values rotate the scene clockwise in the resulting frame.
    return (back, tuple(c*r + s*u for r, u in zip(right, up)),
            tuple(-s*r + c*u for r, u in zip(right, up)))


def orbit_focus(camera, angles, pivot):
    """Rotate the camera's eye and sight line together around a world point."""
    old_basis, new_basis = film_basis(camera), film_basis({**camera, "angles": angles})
    relative = [a - b for a, b in zip(camera["focusM"], pivot)]
    offset = [sum(a * b for a, b in zip(relative, axis)) for axis in old_basis]
    return [p + sum(value * axis[i] for value, axis in zip(offset, new_basis))
            for i, p in enumerate(pivot)]


def parallel_scale(camera, width, height):
    return camera["fitSpanM"] * FIT_HALF_SPAN / camera["zoom"] * max(1.0, height / width)


def photo_horizontal_gate(photo, frame):
    """35mm equivalent diagonal and the centred cover crop of the photo."""
    pw, ph = photo
    fw, fh = frame
    return math.hypot(REFERENCE_GATE_MM, 24) * min(pw, ph * (fw / fh)) / math.hypot(pw, ph)


def lens_configuration(camera):
    photo = camera.get("exifPhotoPixels")
    return camera.get("focalLengthMM"), tuple(photo) if photo else None


def lens_angle(camera, width, height):
    focal, photo = lens_configuration(camera)
    if focal is None:
        return None
    gate = photo_horizontal_gate(photo, (width, height)) if photo else REFERENCE_GATE_MM
    half = math.atan((gate / 2) / focal / camera["zoom"])
    # Match vtkCamera's supported (not a creative or product) angle range.
    return max(1e-8, min(179.0, math.degrees(2 * half)))


def fit_scene_bounds(camera, bounds, width, height):
    center = [(bounds[i] + bounds[i + 1]) / 2 for i in (0, 2, 4)]
    span = math.hypot(*(bounds[i + 1] - bounds[i] for i in (0, 2, 4)))
    angle = lens_angle(camera, width, height)
    if angle is not None:
        back, right, up = film_basis(camera)
        # Keep the orthographic fit's breathing room. For a perspective
        # lens, dolly back far enough for all original bounds corners at
        # their own depths and for this horizontal/vertical film gate.
        gate = math.tan(math.radians(angle / 2)) * (0.5 / FIT_HALF_SPAN)
        for point in product(bounds[:2], bounds[2:4], bounds[4:6]):
            delta = tuple(p - c for p, c in zip(point, center))
            z, x, y = (sum(a * b for a, b in zip(delta, axis)) for axis in (back, right, up))
            distance = z + max(abs(x), abs(y) * (width / height)) / gate
            span = max(span, distance / 2)  # depth_at places the camera at twice the fit span.
    return center, span


def depth_at(camera, world=None):
    distance = 2 * camera["fitSpanM"]
    if world is not None:
        back, _, _ = view_basis(camera["angles"])
        distance -= sum((p - c) * d for p, c, d in zip(world, camera["focusM"], back))
    return distance


def central_focus_distance(view, pixel, distance, curvature):
    if not curvature:
        return distance
    # Same sensor-radius-to-corner normalization as optical CurvedField (for the
    # output's film gate, not the rounded edit preview raster). Convert the
    # photographed surface distance into the central setting of that field.
    width, height = view["view"]
    frame_w, frame_h = view["aspect"]
    x = (pixel[0] + .5) / width - .5
    y = ((pixel[1] + .5) / height - .5) * frame_h / frame_w
    edge = ((frame_w - 1) ** 2 + (frame_h - 1) ** 2) / (4 * frame_w ** 2)
    if not edge:
        return distance
    central_power = 1 / distance - curvature * (x * x + y * y) / edge
    if central_power > 0:
        return 1 / central_power


def vertical_half_span(camera, width, height, world=None):
    angle = lens_angle(camera, width, height)
    if angle is None:
        return parallel_scale(camera, width, height)
    return depth_at(camera, world) * math.tan(math.radians(angle / 2)) * height / width


def screen_translation(camera, width, height, dx, dy, *, world=None):
    _, right, up = film_basis(camera)
    metres_per_pixel = 2 * vertical_half_span(camera, width, height, world) / height
    return [metres_per_pixel * (dx * x - dy * y) for x, y in zip(right, up)]


def screen_axis_translation(camera, width, height, dx, dy, world, axis):
    """Project the cursor shift onto the world axis through the starting point."""
    back, right, up = film_basis(camera)
    x, y, axial = right[axis], -up[axis], 0.
    depth = depth_at(camera, world)
    if camera.get("focalLengthMM") is not None:
        if depth <= 0:
            return None
        # Perspective divides by the eye distance, which changes along the
        # line. At an off-centre pivot a depth axis can still move on screen.
        offset = [p - c for p, c in zip(world, camera["focusM"])]
        axial = back[axis]
        x += axial * sum(a * b for a, b in zip(offset, right)) / depth
        y -= axial * sum(a * b for a, b in zip(offset, up)) / depth
    if math.hypot(x, y) <= math.ulp(1.):
        return None  # The selected line projects to a single point.
    metres_per_pixel = 2 * vertical_half_span(camera, width, height, world) / height
    shift = metres_per_pixel * (dx*x + dy*y) / (x*x + y*y)
    # Undo the projection's perspective denominator. Past the vanishing
    # point there is no finite position in front of the camera for this ray.
    if axial:
        projected_depth = depth + axial * shift
        if projected_depth <= 0:
            return None
        shift *= depth / projected_depth
    return shift if math.isfinite(shift) else None


def panned_focus(camera, width, height, dx, dy):
    return [p - d for p, d in zip(camera["focusM"], screen_translation(camera, width, height, dx, dy))]


def photo_frame_translation(camera, width, height, points):
    """Nearest in-plane shift that fits the supplied object corners.

    A lateral shift doesn't change any point's perspective depth. Thus each
    corner imposes a simple horizontal and vertical interval for the same move.
    None means the current depth can't fit these bounds, even with a shift.
    """
    back, right, up = film_basis(camera)
    angle = lens_angle(camera, width, height)
    slope = math.tan(math.radians(angle / 2)) if angle is not None else None
    if slope is None:
        hy = parallel_scale(camera, width, height)
        half = (hy * width / height, hy)
    low, high = [-math.inf] * 2, [math.inf] * 2
    origin = camera["focusM"]
    camera_depth = depth_at(camera)
    rounding = 0.
    for point in points:
        diff = [a - b for a, b in zip(point, origin)]
        if slope is not None:
            z = camera_depth - sum(a * b for a, b in zip(diff, back))
            if z <= 0:
                return None
            half = (slope * z, slope * z * height / width)
        # A move may land exactly on the analytical boundary. Ignore only
        # floating-point roundoff in rechecking it, not spatial/visual margins.
        rounding = max(rounding, *(math.ulp(a) for a in (*point, *origin, *half)))
        for axis, vector in enumerate((right, up)):
            centre = sum(a * b for a, b in zip(diff, vector))
            low[axis] = max(low[axis], -half[axis] - centre)
            high[axis] = min(high[axis], half[axis] - centre)
    rounding *= 8  # Cover the preceding differences, dot products and shift.
    if any(a > b + rounding for a, b in zip(low, high)):
        return None
    dx, dy = (0. if lo <= rounding and hi >= -rounding else min(hi, max(lo, 0.))
              for lo, hi in zip(low, high))
    return [dx * r + dy * u for r, u in zip(right, up)]
