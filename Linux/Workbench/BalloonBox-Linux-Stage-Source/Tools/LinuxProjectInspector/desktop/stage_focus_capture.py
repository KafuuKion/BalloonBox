"""Finite-aperture SDR scene capture with a user-selected sharp depth interval.

Each perspective pupil sample has a near-ray segment, a central in-focus
segment, and a far-ray segment. VTK clips the original geometry into those
segments and resolves visibility for each; no blur is inferred from a single Z map.
"""
import base64
import math

import numpy as np
from vtkmodules.util.numpy_support import numpy_to_vtk, vtk_to_numpy
from vtkmodules.vtkCommonDataModel import vtkImageData
from vtkmodules.vtkIOImage import vtkPNGWriter

from stage_field_focus import CurvedField


def polygon_pupils(pupil, rotation_degrees=0):
    per_sector = 16
    # Six equal-area triangles about the optical axis. The square-root map
    # samples a triangle by area rather than biasing it toward the center.
    # The denser six-sided sampling reduces isolated glare dots from a 13-ray pupil.
    offsets = []
    rotation = math.radians(rotation_degrees)
    golden = (math.sqrt(5) - 1) / 2
    for side in range(6):
        start, end = side * math.tau / 6 + rotation, (side + 1) * math.tau / 6 + rotation
        x0, y0, x1, y1 = math.cos(start), math.sin(start), math.cos(end), math.sin(end)
        for index in range(per_sector):
            radius = pupil * math.sqrt((index + .5) / per_sector)
            along = (.5 + index * golden) % 1
            offsets.append((radius * ((1 - along) * x0 + along * x1),
                            radius * ((1 - along) * y0 + along * y1)))
    return offsets

def dense_circle_pupils(pupil, count=96):
    # Stratify radius by disc area before apodization, avoiding a handful
    # of conspicuously bright copies when softening a small defocused feature.
    golden = (math.sqrt(5) - 1) / 2
    return [(pupil * math.sqrt((i + .5) / count) * math.cos(i * golden * math.tau),
             pupil * math.sqrt((i + .5) / count) * math.sin(i * golden * math.tau))
            for i in range(count)]


def radial_pupil_weights(pupils, pupil, softness, outline, hexagon, rotation_degrees):
    # Relative distance from the optical axis to the actual pupil boundary
    # in each ray's direction. Use the hexagon's edge, not its enclosing disc.
    half_sector = math.pi / 6
    rotation = math.radians(rotation_degrees)
    rim = math.cos(half_sector)
    weights = []
    for x, y in pupils:
        at = math.hypot(x, y) / pupil
        if hexagon:
            phase = (math.atan2(y, x) - rotation) % (2 * half_sector) - half_sector
            at *= math.cos(phase) / rim
        transmission = 1 - softness * math.sin(at * math.pi / 2) ** 2
        if outline:
            # A unit-area-average r^10 rim term. The optional soft edge
            # and the mechanical stop remain separate optical transmissions.
            transmission *= (1 - outline) + outline * 6 * at**10
        weights.append(transmission)
    # Compensate total transmitted light; the control changes the blur
    # profile, not the nominal exposure, and occlusion still resolves per ray.
    norm = sum(weights)
    return [w / norm for w in weights]


BARREL_RADIUS = 1.06
BARREL_EDGE_RAMP = 32


def field_slopes(projection, width, height):
    # Recover the original chief ray's lateral slopes in camera space.
    def slopes(size, axis):
        ndc = (np.arange(size, dtype=np.float32) + .5) * (2 / size) - 1
        return (ndc + projection.GetElement(axis, 2)) / projection.GetElement(axis, axis)

    return slopes(width, 0), slopes(height, 1)


def barrel_projection(projection, width, height, amount):
    x, y = field_slopes(projection, width, height)
    corner = math.hypot(np.max(np.abs(x)), np.max(np.abs(y)))
    # Relative creative depth of a mechanical baffle inside the lens barrel.
    # At very wide FOVs keep part of the pupil open. This is not a measured lens profile.
    distance = amount * min(2.5, .96 / corner) if corner else 0
    return x * distance, y * distance


def barrel_transmission(px, py, stop):
    sx, sy = stop
    # Projected forward barrel with a little clearance about the axial pupil.
    # A narrow antialiasing transition stabilizes partial rim samples.
    distance2 = (sx[None, :] + px) ** 2 + (sy[:, None] + py) ** 2
    return np.clip((BARREL_RADIUS ** 2 - distance2) * BARREL_EDGE_RAMP + .5, 0, 1)


class FieldAperture:
    """Rotate a hexagon's transmitted pupil rays by the local chief-ray angle."""
    rim = math.cos(math.pi / 6)
    area_in_disc = 3 * math.sqrt(3) / (2 * math.pi)

    def __init__(self, projection, width, height, base_angle, corner_angle, softness, outline):
        x, y = field_slopes(projection, width, height)
        distance2 = x[None, :] ** 2 + y[:, None] ** 2
        turn = (distance2 / distance2.max()).astype(np.float64) * corner_angle
        # Keep the well-sampled legacy hexagon unchanged about the axis.
        # Tiny rotations below the quadrature's angular precision blend into
        # the enclosing-disc integration across a continuous transition.
        fade = np.clip((np.abs(turn) - .6) / 2.4, 0, 1)
        fade *= fade * (3 - 2 * fade)
        fade = fade.astype(np.float32)
        self.fixed = 1 - fade
        self.varying = fade / self.area_in_disc
        theta = np.deg2rad(base_angle + turn)
        self.cosine = np.cos(theta).astype(np.float32)
        self.sine = np.sin(theta).astype(np.float32)
        self.softness, self.outline = softness, outline

    def transmission(self, px, py):
        u = px * self.cosine + py * self.sine
        v = py * self.cosine - px * self.sine
        radius = np.maximum(np.abs(v), np.abs(u) * self.rim + np.abs(v) * .5) / self.rim
        gate = np.clip((1 - radius) * 48 + .5, 0, 1)
        if self.softness:
            gate *= 1 - self.softness * np.sin(radius * (math.pi / 2)) ** 2
        if self.outline:
            gate *= 1 - self.outline + self.outline * 6 * radius**10
        return gate * self.varying


# Every original readback channel is one premultiplied byte and has one
# alpha byte. Evaluate the exact prior sRGB transform once for those pairs.
_BYTE_LEVELS = np.arange(256, dtype=np.float32) / 255
_BYTE_ALPHA = _BYTE_LEVELS[:, None]
_BYTE_STRAIGHT = np.divide(_BYTE_LEVELS[None, :], _BYTE_ALPHA,
                          out=np.zeros((256, 256), dtype=np.float32), where=_BYTE_ALPHA > 0)
np.minimum(_BYTE_STRAIGHT, 1, out=_BYTE_STRAIGHT)
_BYTE_LINEAR = np.where(_BYTE_STRAIGHT <= 0.04045, _BYTE_STRAIGHT / 12.92,
                        ((_BYTE_STRAIGHT + 0.055) / 1.055) ** 2.4)
_BYTE_PREMULT_LINEAR = _BYTE_LINEAR * _BYTE_ALPHA
del _BYTE_STRAIGHT, _BYTE_ALPHA


def boost_highlights(linear, gain):
    # A soft knee in display-referred linear luminance before pupil averaging.
    # Cap scale at available RGB headroom without changing hue or opacity.
    luminance = linear[..., :1] * .2126 + linear[..., 1:2] * .7152 + linear[..., 2:3] * .0722
    knee = np.clip((luminance - .35) / .50, 0, 1)
    response = knee * knee * (3 - 2 * knee)
    peak = linear.max(axis=-1, keepdims=True)
    limit = np.divide(1, peak, out=np.ones_like(peak), where=peak > 0)
    linear *= np.minimum(1 + gain * response, limit)


def capture_focus(surface, camera, options, right, up, width, height, *, rgba_pixels=False):
    near, far, f_number = (options[key] for key in ("nearM", "farM", "fNumber"))
    gain = min(options.get("highlightGain", 1) - 1, np.finfo(np.float32).max)
    pupil = camera["focalLengthMM"] / (2000.0 * f_number)
    vtk_camera = surface.renderer.GetActiveCamera()
    position, target, center, clips = (vtk_camera.GetPosition(), vtk_camera.GetFocalPoint(),
                                       vtk_camera.GetWindowCenter(), vtk_camera.GetClippingRange())
    projection = vtk_camera.GetProjectionTransformMatrix(width / height, -1, 1)
    sx, sy = projection.GetElement(0, 0), projection.GetElement(1, 1)
    lo, hi = clips
    power = options.get("fieldCurvature", 0)

    def read_rgba(w, h):
        surface.window.Render()
        surface.image.Modified()
        surface.image.Update()
        values = vtk_to_numpy(surface.image.GetOutput().GetPointData().GetScalars())
        return values.reshape(h, w, 4)

    if not power and near <= lo and far >= hi:
        if rgba_pixels:
            return surface.transparent_raster(lambda: read_rgba(width, height)[::-1].copy())
        return surface.transparent_raster()
    middle_clip = max(lo, near), min(hi, far)
    near_clip = lo, min(hi, near)
    far_clip = max(lo, far), hi

    curvature = CurvedField(surface, projection, width, height, power, pupil, near, far, clips) if power else None
    src_w, src_h = (curvature.source_width, curvature.source_height) if curvature else (width, height)

    def layer(defocused):
        codes = read_rgba(src_w, src_h)
        opacity, colors = codes[..., 3:4], codes[..., :3]
        rgba = np.empty(codes.shape, dtype=np.float32)
        rgba[..., 3:4] = _BYTE_LEVELS[opacity]
        if defocused and gain > 0:
            linear = _BYTE_LINEAR[opacity, colors]
            boost_highlights(linear, gain)
            rgba[..., :3] = linear * rgba[..., 3:4]
        else:
            rgba[..., :3] = _BYTE_PREMULT_LINEAR[opacity, colors]
        return rgba

    def sample(px, py, reference, interval, slab=0):
        shift = tuple(x * px + y * py for x, y in zip(right, up))
        vtk_camera.SetPosition(*(x + y for x, y in zip(position, shift)))
        vtk_camera.SetFocalPoint(*(x + y for x, y in zip(target, shift)))
        cx, cy = center[0] - sx * px / reference, center[1] - sy * py / reference
        if curvature:
            x_scale, y_scale = curvature.lens_scale
            vtk_camera.SetWindowCenter(cx * x_scale, cy * y_scale)
            vtk_camera.SetClippingRange(*clips)
            curvature.pass_depth(px, py, slab)
            return curvature.remap(layer(slab != 0), px, py)
        vtk_camera.SetWindowCenter(cx, cy)
        vtk_camera.SetClippingRange(*interval)
        return layer(slab != 0)

    def over(behind, front):
        return behind * (1 - front[..., 3:4]) + front

    # One center and two concentric stratified rings. Aperture diameter is
    # determined by the selected f-number, not a screen-space blur radius.
    pupils = [(0, 0)]
    for count, radius, phase in ((4, .45, .125), (8, .84, .0)):
        for i in range(count):
            angle = math.tau * (i / count + phase)
            pupils.append((pupil * radius * math.cos(angle), pupil * radius * math.sin(angle)))
    hexagon = options.get("apertureShape") == "hexagon"
    rotation = options.get("apertureRotationDegrees", 0)
    softness = options.get("apertureSoftEdge", 0)
    outline = options.get("apertureDoubleOutline", 0)
    twist = options.get("fieldBokehRotation", 0)
    barrel = options.get("apertureClipping", 0)
    stop = barrel_projection(projection, width, height, barrel) if barrel and pupil else None
    dense_mix = None
    if hexagon:
        pupils = polygon_pupils(pupil, rotation)
    elif softness or outline:
        pupils = dense_circle_pupils(pupil)
    elif stop is not None:
        # Keep the identical circular axial rendering. Densify quadrature only
        # near the clipping zone; both sets still traverse the geometric stop.
        stop_x, stop_y = stop
        field = np.hypot(stop_x[None, :], stop_y[:, None])
        clear_axis = math.sqrt(BARREL_RADIUS ** 2 - .5 / BARREL_EDGE_RAMP) - 1
        mix = np.clip((field - clear_axis) / .18, 0, 1)
        if np.any(mix):
            mix *= mix * (3 - 2 * mix)
            coarse_count = len(pupils)
            dense = dense_circle_pupils(pupil)
            coarse_mix, dense_mix = 1 - mix, mix * (coarse_count / len(dense))
            pupils.extend(dense)
    weights = (radial_pupil_weights(pupils, pupil, softness, outline, hexagon, rotation)
               if (softness or outline) and pupil else None)

    field_aperture = None
    if hexagon and twist and pupil:
        field_aperture = FieldAperture(projection, width, height, rotation, twist, softness, outline)
        fixed_count = len(pupils)
        total_disk = 192
        disk_scale = (fixed_count if weights is None else 1) / total_disk
        pupils.extend(dense_circle_pupils(pupil, total_disk))

    def render():
        zero = np.zeros((height, width, 4), dtype=np.float32)
        middle = sample(0, 0, near, middle_clip) if curvature or middle_clip[0] < middle_clip[1] else zero
        total = np.zeros_like(zero)
        throughput = np.zeros((height, width), dtype=np.float32) if stop is not None or field_aperture else None
        for index, (px, py) in enumerate(pupils):
            rear = sample(px, py, far, far_clip, slab=2) if curvature or far_clip[0] < far_clip[1] else zero
            current = over(rear, middle)
            if curvature or near_clip[0] < near_clip[1]:
                current = over(current, sample(px, py, near, near_clip, slab=1))
            if field_aperture:
                if index < fixed_count:
                    transmission = field_aperture.fixed * (weights[index] if weights is not None else 1)
                else:
                    transmission = field_aperture.transmission(px / pupil, py / pupil) * disk_scale
                if stop is not None:
                    transmission *= barrel_transmission(px / pupil, py / pupil, stop)
                total += current * transmission[..., None]
                throughput += transmission
            elif stop is not None:
                transmission = barrel_transmission(px / pupil, py / pupil, stop)
                if weights is not None:
                    transmission *= weights[index]
                if dense_mix is not None:
                    transmission *= coarse_mix if index < coarse_count else dense_mix
                total += current * transmission[..., None]
                throughput += transmission
            else:
                total += current if weights is None else current * weights[index]
        if throughput is not None:
            if field_aperture and weights is not None and stop is None:
                throughput[field_aperture.fixed == 1] = 1
            return total / throughput[..., None]
        return total / len(pupils) if weights is None else total

    try:
        if curvature:
            with curvature.use():
                out = surface.transparent_raster(render)
        else:
            out = surface.transparent_raster(render)
    finally:
        vtk_camera.SetPosition(*position)
        vtk_camera.SetFocalPoint(*target)
        vtk_camera.SetWindowCenter(*center)
        vtk_camera.SetClippingRange(*clips)
    opacity = out[..., 3:4]
    linear = np.divide(out[..., :3], opacity, out=np.zeros_like(out[..., :3]), where=opacity > 0)
    color = np.where(linear <= 0.0031308, linear * 12.92, 1.055 * np.maximum(linear, 0) ** (1 / 2.4) - 0.055)
    out[..., :3] = color * opacity  # Stage's normal intermediate PNG is premultiplied sRGB.
    data = np.round(np.clip(out, 0, 1) * 255).astype(np.uint8)
    if rgba_pixels:
        return data[::-1]  # PSD consumes top-left order; the VTK PNG writer flips itself.
    image = vtkImageData()
    image.SetDimensions(width, height, 1)
    image.GetPointData().SetScalars(numpy_to_vtk(data.reshape(-1, 4), deep=True))
    writer = vtkPNGWriter()
    writer.SetInputData(image)
    writer.SetCompressionLevel(1)
    writer.WriteToMemoryOn()
    writer.Write()
    return base64.b64encode(memoryview(writer.GetResult())).decode("ascii")
