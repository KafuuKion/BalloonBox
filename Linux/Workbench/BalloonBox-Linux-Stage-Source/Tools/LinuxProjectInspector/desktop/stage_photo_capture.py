"""Capture original selected actors together on one virtual photo camera grid."""
import json
import numpy as np
from vtkmodules.util.numpy_support import vtk_to_numpy
from vtkmodules.vtkCommonCore import vtkUnsignedCharArray
from vtkmodules.vtkCommonDataModel import vtkDataObject
from vtkmodules.vtkRenderingCore import vtkWindowToImageFilter
from vtkmodules.vtkRenderingOpenGL2 import vtkOpenGLHardwareSelector


def touching_actors(surface, area, x0, y0, image_height):
    """Find two distinct visible native actors on opposite sides of an edge."""
    height, width = area.shape
    bottom = image_height - y0 - height
    bounds = (x0, bottom, x0 + width - 1, bottom + height - 1)
    selector = vtkOpenGLHardwareSelector()
    selector.SetRenderer(surface.renderer)
    selector.SetFieldAssociation(vtkDataObject.FIELD_ASSOCIATION_CELLS)
    selector.SetActorPassOnly(True)
    selector.SetArea(*bounds)
    rgba = vtkUnsignedCharArray()
    if not (selector.CaptureBuffers() and surface.window.GetRGBACharPixelData(*bounds, 0, rgba)):
        return None
    # The actual actor pass draws nonzero IDs instead of shaded colours.
    # Trust it only when it covers the exact same pixels as the normal ray.
    ids = vtk_to_numpy(rgba).reshape(height, width, 4)[::-1, :, :3]
    if not np.array_equal(np.any(ids, axis=2), area):
        return None

    edge = np.zeros_like(area)
    for first, second in ((np.s_[:, :-1], np.s_[:, 1:]), (np.s_[:-1, :], np.s_[1:, :]),
                          (np.s_[:-1, :-1], np.s_[1:, 1:]), (np.s_[1:, :-1], np.s_[:-1, 1:])):
        different = area[first] & area[second] & np.any(ids[first] != ids[second], axis=2)
        edge[first] |= different
        edge[second] |= different
    return edge


def silhouette_samples(surface, camera, read, rgba_filter, depth_filter, hit, near, far, *,
                       grouped=False, owner_at=None, internal_only=False):
    """Record real subpixel rays at opaque silhouettes and between actors."""
    height, width = hit.shape
    yy, xx = np.flatnonzero(hit.any(axis=1)), np.flatnonzero(hit.any(axis=0))
    y0, y1 = max(0, int(yy[0]) - 1), min(height, int(yy[-1]) + 2)
    x0, x1 = max(0, int(xx[0]) - 1), min(width, int(xx[-1]) + 2)
    area = hit[y0:y1, x0:x1]
    padded = np.pad(area, 1, mode="edge")
    any_hit, all_hit = np.zeros_like(area), np.ones_like(area)
    for dy in range(3):
        for dx in range(3):
            adjacent = padded[dy:dy + area.shape[0], dx:dx + area.shape[1]]
            any_hit |= adjacent
            all_hit &= adjacent
    outer = any_hit & ~all_hit
    internal = touching_actors(surface, area, x0, y0, height) if grouped else None
    if internal_only:
        candidates = np.zeros_like(outer) if internal is None else internal
    else:
        candidates = outer if internal is None else outer | internal
    y, x = np.where(candidates)
    inside = internal[y, x] if internal is not None else None
    y, x = y + y0, x + x0
    samples = np.zeros((len(x), 9), dtype="<u4")
    owners = np.zeros((len(x), 4), dtype="<u4") if owner_at is not None else None
    if not len(x):
        return (samples, owners) if owners is not None else samples
    samples[:, 0] = y * width + x
    counts, valid = np.zeros(len(x), dtype=np.uint8), np.ones(len(x), dtype=bool)
    center = camera.GetWindowCenter()
    try:
        for n, (dx, dy) in enumerate(((-.25, -.25), (.25, -.25), (-.25, .25), (.25, .25))):
            camera.SetWindowCenter(center[0] + 2 * dx / width, center[1] + 2 * dy / height)
            surface.window.Render()
            rgba = read(rgba_filter, 4)[y, x]
            depth = read(depth_filter, 1)[y, x, 0]
            covered = depth < 1
            valid &= (rgba[:, 3] == np.where(covered, 255, 0))
            counts += covered
            z = np.zeros(len(x), dtype="<f4")
            z[covered] = near * far / (far - depth[covered] * (far - near))
            samples[:, 1 + n * 2] = rgba.view("<u4").ravel()
            samples[:, 2 + n * 2] = z.view("<u4")
            if owners is not None:
                owned = owner_at(y, x)
                if owned is None:
                    valid[:] = False
                    break
                valid &= (owned != 0) == covered
                owners[:, n] = owned
    finally:
        camera.SetWindowCenter(*center)
    changed = counts != np.where(hit[y, x], 4, 0)
    if inside is not None:
        changed |= inside
    keep = valid & changed
    return (samples[keep], owners[keep]) if owners is not None else samples[keep]


def capture_photo_actor(surface, object_ids, folder, width, height, *, preview_calibration=None,
                        foreground_range=False):
    ids = {object_ids} if isinstance(object_ids, str) else set(object_ids)
    if missing := ids.difference(surface.instances):
        raise ValueError(f"找不到 {len(missing)} 件待摄影的原物体，请先重联。")
    selected = [instance for key, instance in surface.instances.items() if key in ids]
    if not selected and preview_calibration is None:
        raise ValueError("未选择待摄影的物体。")
    blending = [part for instance in selected for part in instance.group.GetParts()
                if part.GetVisibility() and part.HasTranslucentPolygonalGeometry()]
    renderer = surface.renderer
    camera = renderer.GetActiveCamera()
    if camera.GetParallelProjection():
        raise ValueError("照片登记使用透视相机，不使用正交编辑视图。")

    others = [inst.group for key, inst in surface.instances.items() if key not in ids]
    props = [*others, surface.highlight, *surface.mouth_actors]
    overlays = [(r, r.GetDraw()) for r in surface.window.GetRenderers() if r != renderer]
    original = [(actor, actor.GetVisibility()) for actor in props]
    background, alpha = renderer.GetBackground(), renderer.GetBackgroundAlpha()
    original_clip = camera.GetClippingRange()
    rgba_filter = surface.image
    depth_filter = vtkWindowToImageFilter()
    depth_filter.SetInput(surface.window)
    depth_filter.ReadFrontBufferOff()
    depth_filter.ShouldRerenderOff()
    depth_filter.SetInputBufferTypeToZBuffer()

    def read(reader, components):
        reader.Modified()
        reader.Update()
        return vtk_to_numpy(reader.GetOutput().GetPointData().GetScalars()).reshape(height, width, components)[::-1]

    try:
        for actor in props:
            actor.VisibilityOff()
        for overlay, _ in overlays:
            overlay.DrawOff()  # Even an empty overlay clears the real scene Z.
        if len(selected) > 1:
            # The same subjects must yield identical Z when the editor's
            # primary selection or a nonparticipating actor changes.
            renderer.ResetCameraClippingRange()
        near, far = camera.GetClippingRange()
        renderer.SetBackground(0, 0, 0)
        renderer.SetBackgroundAlpha(0)
        rgba_filter.SetInputBufferTypeToRGBA()
        surface.window.Render()
        color = read(rgba_filter, 4)
        z = read(depth_filter, 1)[:, :, 0]
        if len(selected) > 1 and blending:
            # One camera Z cannot encode partially transmitting foreground
            # and background colors separately. Do not drop an object that
            # actually contributes to this image. A BLEND part that is off
            # frame or fully occluded need not block the other subjects.
            rendered_color, rendered_depth = color.copy(), z.copy()
            try:
                for part in blending:
                    part.VisibilityOff()
                surface.window.Render()
                if not (np.array_equal(rendered_color, read(rgba_filter, 4))
                        and np.array_equal(rendered_depth, read(depth_filter, 1)[:, :, 0])):
                    raise ValueError("这组物体有实际可见的半透明颜色，无法和照片用同一处首击深度合成；"
                                     "可改选不透明物体一起拍，或分别查看原摄影结果。")
            finally:
                for part in blending:
                    part.VisibilityOn()
            color, z = rendered_color, rendered_depth
        mask, hit = color[:, :, 3] != 0, z < 1
        if not mask.any() and preview_calibration is None:
            raise ValueError("所选物体不在照片取景内。")
        envelope = None
        if np.any(hit != mask):
            if not (foreground_range and len(selected) == 1 and blending and
                    np.all(color[:, :, :3] <= color[:, :, 3:4])):
                raise ValueError("这个材质未能同时取得颜色和真实首击深度；普通透明 PNG 不受影响。")
            # The selected original is still a meaningful premultiplied
            # capture. Bound all its contributing surfaces without claiming
            # the ordinary EGL Z buffer measured the translucent fragments.
            from stage_psd_capture import camera_interval
            first, last = camera_interval(selected[0].group, camera)
            first, last = max(near, first), min(far, last)
            if not 0 < first <= last:
                raise ValueError("无法确定受裁切的半透明物体的有效距离范围。")
            envelope = {"nearest": first, "farthest": last}
        color.tofile(folder / "model.rgba")
        if envelope is None:
            distance = np.zeros(z.shape, dtype="<f4")
            distance[hit] = near * far / (far - z[hit] * (far - near))
            distance.tofile(folder / "camera-z.f32")
        opaque = not blending
        # Keep the unshifted first hits authoritative for the native disparity.
        # The optional file is sorted: pixel index, then four RGBA8/Float32 rays.
        outline = folder / "silhouette-samples.bin"
        outline.unlink(missing_ok=True)
        count = 0
        if preview_calibration is None and opaque and np.all(color[hit, 3] == 255):
            edges = silhouette_samples(surface, camera, read, rgba_filter, depth_filter, hit, near, far,
                                       grouped=len(selected) > 1)
            count = len(edges)
            if count:
                edges.tofile(outline)
        fingerprint = ({"sourceSHA256": selected[0].source_sha256} if len(selected) == 1 else
                       {"sourceSHA256s": [instance.source_sha256 for instance in selected]})
        if envelope is not None:
            calibrated = dict(**envelope, foregroundDepthRange=envelope)
            if preview_calibration is not None:
                calibrated.update(nearest=preview_calibration["nearestM"], farthest=preview_calibration["farthestM"],
                                  fixedDepthCalibration=True)
        else:
            calibrated = (dict(nearest=float(distance[hit].min()), farthest=float(distance.max()))
                          if preview_calibration is None else
                          dict(nearest=preview_calibration["nearestM"], farthest=preview_calibration["farthestM"],
                               fixedDepthCalibration=True))
        if preview_calibration is not None and envelope is None:
            rows, columns = np.flatnonzero(hit.any(axis=1)), np.flatnonzero(hit.any(axis=0))
            calibrated["previewCoverage"] = dict(
                x0=int(columns[0]), y0=int(rows[0]), x1=int(columns[-1])+1, y1=int(rows[-1])+1
            ) if len(rows) else dict(x0=0, y0=0, x1=0, y1=0)
        (folder / "capture.json").write_text(json.dumps(
            dict(width=width, height=height, foreground=int((mask if envelope is not None else hit).sum()),
                 silhouetteSamples=count, **calibrated, **fingerprint)))
    finally:
        rgba_filter.SetInputBufferTypeToRGB()
        renderer.SetBackground(*background)
        renderer.SetBackgroundAlpha(alpha)
        if len(selected) > 1:
            camera.SetClippingRange(*original_clip)
        for actor, was_visible in original:
            actor.SetVisibility(was_visible)
        for overlay, was_enabled in overlays:
            overlay.SetDraw(was_enabled)
