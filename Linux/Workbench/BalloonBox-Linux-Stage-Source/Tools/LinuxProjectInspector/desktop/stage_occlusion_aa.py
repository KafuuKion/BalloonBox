"""Native coverage resolve at opaque inter-object edges of ordinary stills."""
import base64
from itertools import combinations, product
from math import isfinite

import numpy as np
from vtkmodules.util.numpy_support import numpy_to_vtk, vtk_to_numpy
from vtkmodules.vtkCommonDataModel import vtkImageData
from vtkmodules.vtkRenderingCore import vtkWindowToImageFilter


def projected_boxes(surface, groups):
    """Conservative projected bounds. A box crossing the perspective eye uses the whole frame."""
    renderer = surface.renderer
    width, height = surface.window.GetSize()
    camera = renderer.GetActiveCamera()
    position, forward = camera.GetPosition(), camera.GetDirectionOfProjection()
    near, far = camera.GetClippingRange()
    boxes = []
    for group in groups:
        bounds = group.GetBounds()
        corners = tuple(product(bounds[:2], bounds[2:4], bounds[4:6]))
        distances = [sum((p - eye) * axis for p, eye, axis in zip(corner, position, forward))
                     for corner in corners]
        if max(distances) < near or min(distances) > far:
            boxes.append((0, 0, 0, 0))
            continue
        if min(distances) <= 0 and not camera.GetParallelProjection():
            # Projection across the eye is not bounded by projected corners.
            boxes.append((0, 0, width, height))
            continue
        points = []
        for corner in corners:
            renderer.SetWorldPoint(*corner, 1)
            renderer.WorldToDisplay()
            x, y, _ = renderer.GetDisplayPoint()
            if not (isfinite(x) and isfinite(y)):
                break
            points.append((x, y))
        if len(points) != 8:
            boxes.append((0, 0, width, height))
            continue
        xx, yy = zip(*points)
        # Include one pixel of subpixel coverage on each edge.
        boxes.append((max(0, min(xx)-1), max(0, min(yy)-1),
                      min(width, max(xx)+1), min(height, max(yy)+1)))

    return boxes


def overlapping_groups(surface, groups):
    boxes = projected_boxes(surface, groups)
    return [group for i, (group, a) in enumerate(zip(groups, boxes))
            if any(j != i and max(a[0], b[0]) < min(a[2], b[2]) and max(a[1], b[1]) < min(a[3], b[3])
                   for j, b in enumerate(boxes))]


def png_from_premultiplied(surface, pixels):
    width, height = surface.window.GetSize()
    image = vtkImageData()
    image.SetDimensions(width, height, 1)
    image.GetPointData().SetScalars(numpy_to_vtk(pixels.reshape(-1, 4)))
    try:
        surface.writer.SetInputData(image)
        surface.writer.Write()
        return base64.b64encode(memoryview(surface.writer.GetResult())).decode("ascii")
    finally:
        surface.writer.SetInputConnection(surface.image.GetOutputPort())


def visible_through_layers(surface, selected, occluders, raster, coincident=()):
    from stage_psd_capture import camera_interval, show

    groups = (*selected, *occluders)
    camera = surface.renderer.GetActiveCamera()
    opaque, blends = [], []
    for i, group in enumerate(groups):
        if not any(part.HasTranslucentPolygonalGeometry() for part in group.GetParts()):
            opaque.append(i)
            continue
        show(groups, [i])
        rgba, _ = raster()
        support = rgba[:, :, 3] != 0
        if not support.any():
            continue
        if np.any(rgba[:, :, :3] > rgba[:, :, 3:4]):
            raise ValueError("当前材质无法分离颜色和覆盖；仍可使用隔离导出。")
        first, last = camera_interval(group, camera)
        blends.append((first, last, i, rgba, support))

    for (near_a, far_a, _, _, support_a), (near_b, far_b, _, _, support_b) in combinations(blends, 2):
        if not (far_a < near_b or far_b < near_a) and np.any(support_a & support_b):
            raise ValueError("无法分离相互交错的半透明可见部分；仍可使用隔离导出。")
    show(groups, opaque)
    solid, solid_z = raster()
    # Depth and color cannot tell apart exact overlapping source copies.
    # Read opaque ownership before hiding the omitted actors, as in pure opaque export.
    omitted = coincident_owners(surface, coincident) if coincident else None
    show(groups, [i for i in opaque if i < len(selected)])
    chosen, chosen_z = raster()
    if any(not np.array_equal(z < 1, rgba[:, :, 3] == 255) or
           np.any((rgba[:, :, 3] != 0) & (rgba[:, :, 3] != 255))
           for rgba, z in ((solid, solid_z), (chosen, chosen_z))):
        raise ValueError("无法分离当前物体的真实覆盖；仍可使用隔离导出。")
    owns = (chosen_z < 1) & (chosen_z == solid_z) & (chosen == solid).all(axis=2)
    if omitted is not None:
        owns &= ~omitted
    visible = np.where(owns[:, :, None], chosen, 0).astype(np.float32)
    opaque_hit = solid_z < 1
    near, far = camera.GetClippingRange()
    opaque_distance = (near + solid_z * (far - near) if camera.GetParallelProjection()
                       else near * far / (far - solid_z * (far - near)))
    for layer_near, layer_far, index, rgba, support in sorted(blends, key=lambda layer: layer[0], reverse=True):
        # An isolated translucent object may include multiple fragments along
        # one ray. Accept only order that holds for its whole depth range.
        blocked = opaque_hit & (opaque_distance < layer_near)
        if np.any(opaque_hit & support & ~blocked & (opaque_distance <= layer_far)):
            raise ValueError("半透明层与不透明表面的前后无法完整分离；仍可使用隔离导出。")
        contribution = np.where(blocked[:, :, None], 0, rgba)
        transmission = 1 - contribution[:, :, 3:4].astype(np.float32) / 255
        visible *= transmission
        if index < len(selected):
            visible += contribution
    return png_from_premultiplied(surface, np.clip(np.rint(visible), 0, 255).astype(np.uint8))


def opaque_actor_pass(surface):
    from vtkmodules.vtkCommonDataModel import vtkDataObject
    from vtkmodules.vtkIOImage import vtkImageImport
    from vtkmodules.vtkRenderingOpenGL2 import vtkOpenGLHardwareSelector

    # Read the opaque actor pass while foreground geometry is still present.
    # Equal source color and depth alone cannot distinguish coincident copies.
    width, height = surface.window.GetSize()
    selector = vtkOpenGLHardwareSelector()
    selector.SetRenderer(surface.renderer)
    selector.SetFieldAssociation(vtkDataObject.FIELD_ASSOCIATION_CELLS)
    selector.SetActorPassOnly(True)
    selector.SetArea(0, 0, width - 1, height - 1)
    try:
        if not selector.CaptureBuffers():
            return None
        reader = vtkImageImport()
        reader.SetDataScalarTypeToUnsignedChar()
        reader.SetNumberOfScalarComponents(3)
        reader.SetDataExtent(0, width - 1, 0, height - 1, 0, 0)
        reader.SetWholeExtent(reader.GetDataExtent())
        reader.SetImportVoidPointer(selector.GetRawPixelBuffer(selector.ACTOR_PASS), 1)
        reader.Update()
        rgb = vtk_to_numpy(reader.GetOutput().GetPointData().GetScalars()).reshape(height, width, 3)
        # VTK reserves black for no hit and packs the actor ID + 1 little-endian.
        ids = rgb[:, :, 0].astype(np.uint32) | (rgb[:, :, 1].astype(np.uint32) << 8) | (
            rgb[:, :, 2].astype(np.uint32) << 16)
        actors = {int(value): selector.GetPropFromID(int(value) - 1) for value in np.unique(ids) if value}
        return ids, actors
    finally:
        selector.ClearBuffers()


def coincident_owners(surface, competing):
    captured = opaque_actor_pass(surface)
    if captured is None:
        return None
    ids, actors = captured
    return np.isin(ids, [value for value, actor in actors.items() if actor in competing])


def resolve_visible_opaque_edges(surface, selected, layer, scene_hit, center_selected, read, depth):
    from stage_photo_capture import silhouette_samples

    # Use only actual selected first hits. An omitted actor contributes
    # coverage, never its RGB, even when both are in the same output pixel.
    def owner_at(y, x):
        captured = opaque_actor_pass(surface)
        if captured is None:
            return None
        ids, actors = captured
        observed = ids[::-1][y, x]
        chosen = np.isin(observed, [value for value, actor in actors.items() if actor in selected])
        return np.where(observed == 0, 0, np.where(chosen, 1, 2))

    camera = surface.renderer.GetActiveCamera()
    near, far = camera.GetClippingRange()
    samples, owners = silhouette_samples(surface, camera, lambda reader, n: read(reader, n)[::-1],
                                         surface.image, depth, scene_hit[::-1], near, far, grouped=True,
                                         owner_at=owner_at, internal_only=True)
    if not len(samples):
        return
    height, width = scene_hit.shape
    y, x = np.divmod(samples[:, 0], width)
    y = height - 1 - y  # The native PNG raster is bottom-up.
    sample_selected = owners == 1
    was_selected = center_selected[y, x]
    was_omitted = scene_hit[y, x] & ~was_selected
    boundary = ((sample_selected.any(axis=1) | was_selected)
                & ((owners == 2).any(axis=1) | was_omitted))
    rays = samples[boundary, 1::2].copy().view(np.uint8).reshape(-1, 4, 4)
    contribution = np.where(sample_selected[boundary, :, None], rays, 0)
    layer[y[boundary], x[boundary]] = np.rint(contribution.mean(axis=1)).astype(np.uint8)


def visible_selection_png(surface, selected, occluders, coincident=()):
    """Keep selected contributions, not the color of unselected occluders."""
    if not occluders:
        return still_opaque_occlusion(surface, selected)
    has_blend = any(part.HasTranslucentPolygonalGeometry() for group in (*selected, *occluders)
                    for part in group.GetParts())
    width, height = surface.window.GetSize()
    depth = vtkWindowToImageFilter()
    depth.SetInput(surface.window)
    depth.ReadFrontBufferOff()
    depth.ShouldRerenderOff()
    depth.SetInputBufferTypeToZBuffer()

    def read(reader, channels):
        reader.Modified()
        reader.Update()
        return vtk_to_numpy(reader.GetOutput().GetPointData().GetScalars()).reshape(height, width, channels).copy()

    def raster():
        surface.window.Render()
        return read(surface.image, 4), read(depth, 1)[:, :, 0]

    overlays = [(r, r.GetDraw()) for r in surface.window.GetRenderers() if r != surface.renderer]
    actors = (*selected, *occluders) if has_blend else occluders
    visibility = [(group, group.GetVisibility()) for group in actors]
    try:
        for layer, _ in overlays:
            layer.DrawOff()  # An empty overlay still clears the primary Z.
        def capture():
            if has_blend:
                return visible_through_layers(surface, selected, occluders, raster, coincident)
            scene, scene_z = raster()
            omitted = coincident_owners(surface, coincident) if coincident else None
            for group, _ in visibility:
                group.VisibilityOff()
            layer, selected_z = raster()
            owns = ((selected_z < 1) & (selected_z == scene_z)
                    & (layer[:, :, 3] != 0) & (layer == scene).all(axis=2))
            if omitted is not None:
                owns &= ~omitted
            layer[~owns] = 0
            scene_hit = scene_z < 1
            if owns.any() and (scene_hit & ~owns).any():
                for group, was_visible in visibility:
                    group.SetVisibility(was_visible)
                resolve_visible_opaque_edges(surface, selected, layer, scene_hit, owns, read, depth)
            return png_from_premultiplied(surface, layer)
        return surface.transparent_raster(capture)
    finally:
        for group, was_visible in visibility:
            group.SetVisibility(was_visible)
        for renderer, drawing in overlays:
            renderer.SetDraw(drawing)


def still_opaque_occlusion(surface, groups):
    solids, blends = [], []
    for group in groups:
        (blends if any(part.HasTranslucentPolygonalGeometry() for part in group.GetParts())
         else solids).append(group)
    if len(solids) < 2:
        return surface.transparent_raster()
    overlap = overlapping_groups(surface, solids)
    if len(overlap) < 2:
        return surface.transparent_raster()

    window = surface.window
    width, height = window.GetSize()
    samples = window.GetMultiSamples()
    blend_boxes = [box for box in projected_boxes(surface, blends)
                   if box[0] < box[2] and box[1] < box[3]]

    def raster():
        window.Render()
        surface.image.Modified()
        surface.image.Update()
        plane = surface.image.GetOutput().GetPointData().GetScalars()
        return vtk_to_numpy(plane).reshape(height, width, 4).copy()

    def encode(pixels):
        return png_from_premultiplied(surface, pixels)

    def composite():
        try:
            # Leave translucent colours and their existing compositing untouched.
            # The independent opaque pass is applicable only outside every
            # blend's conservative footprint and where the original ray agrees.
            original = raster() if blend_boxes else None
            for group in blends:
                group.VisibilityOff()
            base = raster()
            if original is None:
                # A fully off-frame blend does not contribute to any ray; use
                # the normal opaque raster, not a different blend resolve.
                original = base
            window.SetMultiSamples(4)
            resolved = raster()
            shared_solid = (base[..., 3] == 255) & (resolved[..., 3] == 255)
            different = np.any(base != resolved, axis=-1) & shared_solid
            if blend_boxes:
                different &= np.all(base == original, axis=-1)
                # Both the projection and native PNG raster run bottom-up.
                for x0, y0, x1, y1 in blend_boxes:
                    different[int(y0):int(np.ceil(y1)), int(x0):int(np.ceil(x1))] = False
            if not different.any():
                return encode(original)
            # Look only at changed, fully opaque pixels. Isolated exact
            # coverage identifies the narrow object-to-object edge. An
            # unchanged front layer can already hide the partial rear layer.
            seen = np.zeros(int(different.sum()), dtype=bool)
            shared, partial, single = seen.copy(), seen.copy(), seen.copy()
            resolved_changed = resolved[different]
            for group in overlap:
                for obj in groups:
                    obj.SetVisibility(obj is group)
                isolated = raster()[different]
                alpha = isolated[:, 3]
                covered = alpha > 0
                shared |= seen & covered
                seen |= covered
                partial |= covered & (alpha < 255)
                single |= (alpha == 255) & np.all(isolated == resolved_changed, axis=-1)
            use = shared & partial & ~single
            original[different] = np.where(use[:, None], resolved_changed, original[different])
            return encode(original)
        finally:
            window.SetMultiSamples(samples)
            for group, was_visible in visibility:
                group.SetVisibility(was_visible)

    visibility = [(group, group.GetVisibility()) for group in groups]
    return surface.transparent_raster(composite)
