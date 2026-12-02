"""Capture original object rasters and representable PSD masks on one camera grid."""
from itertools import combinations, product
import json

import numpy as np
from vtkmodules.util.numpy_support import vtk_to_numpy
from vtkmodules.vtkCommonCore import mutable
from vtkmodules.vtkRenderingCore import vtkWindowToImageFilter


def capture_psd(surface, folder, ordered, width, height, *, trim=False, optics=None, registered=False,
                preserve_scene=False, selected_export=False, metric_depth=False):
    def read(reader, components):
        reader.Modified()
        reader.Update()
        cells = vtk_to_numpy(reader.GetOutput().GetPointData().GetScalars())
        return cells.reshape(height, width, components)[::-1]

    def raster():
        surface.window.Render()
        return read(surface.image, 4).copy(), read(depth, 1)[:, :, 0].copy()

    depth = vtkWindowToImageFilter()
    depth.SetInput(surface.window)
    depth.ReadFrontBufferOff()
    depth.ShouldRerenderOff()
    depth.SetInputBufferTypeToZBuffer()
    renderer = surface.renderer
    overlays = [r for r in surface.window.GetRenderers() if r != renderer]
    background, alpha = renderer.GetBackground(), renderer.GetBackgroundAlpha()
    scene_groups = [surface.instances[item["id"]].group for item in ordered]
    subjects = {item["id"] for item in ordered}
    offstage = [instance.group for key, instance in surface.instances.items() if key not in subjects]
    visible_offstage = [group for group in offstage if group.GetVisibility()]
    camera = renderer.GetActiveCamera()
    controls = (surface.highlight, *surface.mouth_actors)
    draw_state = [(r, r.GetDraw()) for r in overlays]
    visibility = [(a, a.GetVisibility()) for a in (*scene_groups, *offstage, *controls)]
    try:
        for overlay in overlays:
            overlay.DrawOff()  # An empty overlay still clears the ordinary framebuffer Z.
        for prop in (*offstage, *controls):
            prop.VisibilityOff()
        renderer.SetBackground(0, 0, 0)
        renderer.SetBackgroundAlpha(0)
        surface.image.SetInputBufferTypeToRGBA()
        rear_depths = {}

        def rear_depth(layer):
            index, _, _, support = layer
            if index not in rear_depths:
                show(scene_groups, [index])
                reverse = blend_depth(scene_groups[index].GetParts(), raster, reverse=True)
                if not np.array_equal(reverse < 1, support):
                    raise ValueError("半透明物体的前后深度与真实轮廓不符，未写出 PSD。")
                rear_depths[index] = reverse
            return rear_depths[index]

        preserve_scene = preserve_scene and bool(visible_offstage)
        captured_blends = capture_blends(scene_groups, raster)
        if registered and captured_blends:
            raise ValueError("登记分层 PSD 只支持所选物体的不透明可见表面；"
                             "可用普通分层 PSD 导出其支持的半透明场景。")
        blends = order_blends(captured_blends, scene_groups, camera, rear_depth)
        indices = {entry[0] for entry, _ in blends}
        opaque = [index for index in range(len(ordered)) if index not in indices]
        transmission = None
        if preserve_scene:
            translucent = [group for group in visible_offstage
                           if any(part.GetVisibility() and part.HasTranslucentPolygonalGeometry()
                                  for part in group.GetParts())]
            if translucent:
                # A depth-separated omitted alpha layer attenuates an opaque
                # selected source without donating any of its own colour. This
                # is the same whole-layer order required by visible PNG.
                show(scene_groups, opaque)
                _, selected_z = raster()
                support = selected_z < 1
                selected_distance = depth_plane(camera, selected_z, support, axial=True)
                for (_, _, _, layer_support), _ in blends:
                    support |= layer_support
                show(scene_groups, [])
                joint_front, mixed_coverage, joint_needed = [], None, False

                def inseparable():
                    return ValueError("未选半透明物体与所选部分交错或不能确切分离；"
                                      "可改用隔离导出，或调整物体前后位置。")

                for group in translucent:
                    group.VisibilityOn()
                    rgba, z = raster()
                    group.VisibilityOff()
                    layer_alpha = rgba[:, :, 3]
                    overlap = support & ((layer_alpha != 0) | (z < 1))
                    if not overlap.any():
                        continue
                    first, last = camera_interval(group, camera)
                    behind = overlap & (selected_distance < first)
                    front = overlap & (selected_distance > last)
                    if (blends or np.any(overlap & ~(behind | front))
                            or np.any(rgba[:, :, :3][overlap] > layer_alpha[overlap, None])):
                        raise inseparable()
                    if front.any():
                        if transmission is None:
                            transmission = np.full(support.shape, 255, np.uint8)
                        overlaps_front = bool(np.any(transmission[front] != 255))
                        if behind.any():
                            # This source cannot be included in a single front
                            # render: on other selected rays it is behind.
                            if overlaps_front:
                                raise inseparable()
                            mixed_coverage = front if mixed_coverage is None else (mixed_coverage | front)
                        else:
                            if mixed_coverage is not None and np.any(front & mixed_coverage):
                                raise inseparable()
                            joint_front.append(group)
                            joint_needed |= overlaps_front
                        transmission[front] = 255 - layer_alpha[front]
                if joint_needed:
                    # Let the original renderer blend the omitted front
                    # geometry once; independently rounded alphas need not
                    # reproduce the true transmission of several surfaces.
                    for group in joint_front:
                        group.VisibilityOn()
                    joint, _ = raster()
                    for group in joint_front:
                        group.VisibilityOff()
                    screen = support if mixed_coverage is None else support & ~mixed_coverage
                    transmission[screen] = 255 - joint[:, :, 3][screen]
                visible_offstage = [group for group in visible_offstage if group not in translucent]
        show(scene_groups, opaque)
        if preserve_scene:
            for group in visible_offstage:
                group.VisibilityOn()
        merged, scene_z = raster()
        reject_partial(merged)
        hit = scene_z < 1
        owners = None
        if preserve_scene:
            from stage_occlusion_aa import opaque_actor_pass
            if (captured := opaque_actor_pass(surface)) is None:
                raise ValueError("无法分离场景遮挡的原物体；请使用隔离导出。")
            ids, actors = captured
            # Actor IDs disambiguate fully coincident copies with equal color and depth.
            by_actor = {group: index + 1 for index, group in enumerate((*scene_groups, *offstage))}
            owners = np.zeros(hit.shape, dtype=np.int32)
            ids = ids[::-1]
            for packed, actor in actors.items():
                if index := by_actor.get(actor):
                    owners[ids == packed] = index
            if not np.array_equal(owners != 0, hit):
                raise ValueError("物体归属未能与真实场景首击对齐；请使用隔离导出。")
            for group in offstage:
                group.VisibilityOff()
        # A photographic subpixel ray owns one original layer or no layer.
        # The original actor IDs are required for the grouped editable masks.
        edge = layer_edges = selected_rays = None
        selected_seams = (selected_export and not registered and not preserve_scene
                          and not blends and len(opaque) > 1)
        if selected_seams:
            from stage_occlusion_aa import overlapping_groups
            selected_seams = bool(overlapping_groups(surface, scene_groups))
        if (registered or selected_seams) and hit.any() and not camera.GetParallelProjection():
            from stage_photo_capture import silhouette_samples

            def owner_at(y, x):
                from stage_occlusion_aa import opaque_actor_pass
                captured = opaque_actor_pass(surface)
                if captured is None:
                    return None
                ids, actors = captured
                observed = ids[::-1][y, x]
                by_actor = {group: index + 1 for index, group in enumerate(scene_groups)}
                result = np.zeros(len(x), dtype="<u4")
                for packed, actor in actors.items():
                    if index := by_actor.get(actor):
                        result[observed == packed] = index
                return result

            near, far = camera.GetClippingRange()
            grouped = len(opaque) > 1
            rays = silhouette_samples(surface, camera, read, surface.image, depth, hit, near, far,
                                      grouped=grouped, owner_at=owner_at if grouped else None,
                                      internal_only=selected_seams)
            if grouped:
                rays, ray_owners = rays
                if selected_seams:
                    # Only resolve opaque, fully occupied internal seams.
                    # Keep the true center hit, exterior alpha and camera Z.
                    internal = (hit.flat[rays[:, 0]] & (ray_owners != 0).all(axis=1)
                                & (ray_owners != ray_owners[:, :1]).any(axis=1))
                    rays, ray_owners = rays[internal], ray_owners[internal]
                    if len(rays):
                        # Sparse native pixel followed by four RGBA8/owner pairs.
                        selected_rays = rays.copy()
                        selected_rays[:, 2::2] = ray_owners
                if len(rays):
                    if registered:
                        ray_owners.tofile(folder / "layer-silhouette-owners.u32")
                    layer_edges = {index: rays[(ray_owners == index + 1).any(axis=1), 0] for index in opaque}
            elif len(rays):
                edge = rays[:, 0]
            if registered and len(rays):
                rays.tofile(folder / "silhouette-samples.bin")
        layers, bounds, claimed = [], [], np.zeros(hit.shape, dtype=bool)
        whole_behind = {} if preserve_scene else {layer[0]: (True, False) for layer, _ in blends}
        for index in opaque:
            show(scene_groups, [index])
            rgba, z = raster()
            reject_partial(rgba)
            solid = rgba[:, :, 3] != 0
            for (other, _, other_z, support), _ in blends:
                if other in whole_behind and whole_behind[other][0]:
                    overlap = solid & support
                    if overlap.any():
                        whole_behind[other] = (bool(np.all(z[overlap] < other_z[overlap])), True)
            # Same EGL camera, clipping range, lights and original mesh. The
            # merged color disambiguates coincident depths from different actors.
            visible = solid & hit & (z == scene_z) & ~claimed & (rgba == merged).all(axis=2)
            if owners is not None:
                visible &= owners == index + 1
            claimed |= visible
            support = layer_edges[index] if layer_edges is not None else edge
            if support is not None:
                solid.flat[support] = True
            bounds.append(write_layer(folder, layers, ordered[index]["name"], rgba, solid, visible,
                                      transmission=transmission))
        expected = merged[:, :, 3] != 0
        if owners is not None:
            expected &= (owners > 0) & (owners <= len(scene_groups))
        if not np.array_equal(claimed, expected):
            raise ValueError("这个场景的颜色与真实首击遮挡无法拆成精确图层，未写出 PSD。")
        # Keep the proven back-to-front blend order. A prefix behind every
        # overlapping exported opaque layer needs no duplicate foreground
        # matte: normal layer order conceals it and hiding the front reveals it.
        below = set()
        pending = []
        for (index, _, _, _), _ in blends:
            possible, overlaps = whole_behind.get(index, (False, False))
            if not possible:
                break
            pending.append(index)
            if overlaps:
                below.update(pending)
                pending.clear()
        for layer, (_, furthest) in blends:
            index, rgba, z, support = layer
            if index in below:
                bounds.append(write_layer(folder, layers, ordered[index]["name"], rgba, support, support,
                                          premultiplied=True))
                layers[-1]["belowOpaque"] = True
                continue
            occluded = opaque_occlusion(z, support, scene_z, hit, furthest,
                                        camera, lambda: rear_depth(layer))
            bounds.append(write_layer(folder, layers, ordered[index]["name"], rgba, support, support & ~occluded,
                                      premultiplied=True))
            if owners is not None:
                z[occluded] = 1  # Do not export selected depth hidden behind an unselected prop.
        if owners is not None:
            # Keep the original opaque depth until every selected blend has
            # its mask, then remove all unselected color and depth.
            merged[~claimed] = 0
            if transmission is not None:
                merged[:, :, 3] = np.minimum(merged[:, :, 3], transmission)
                claimed = claimed & (transmission != 0)
                merged[~claimed] = 0
            scene_z[~claimed] = 1
        for (_, _, z, _), _ in blends:
            np.minimum(scene_z, z, out=scene_z)
        depth_map = depth_plane(camera, scene_z, scene_z < 1)
        metric = depth_plane(camera, scene_z, scene_z < 1, axial=True) if metric_depth else None
        if registered:
            if not hit.any():
                raise ValueError("所选物体不在已登记视角的画幅内。")
            depth_plane(camera, scene_z, hit, axial=True).tofile(folder / "camera-z.f32")
        if optics is not None:
            show(scene_groups, range(len(scene_groups)))
            optics().tofile(folder / "lens.rgba")
        native_width, native_height = width, height
        left, top = 0, 0
        if trim:
            left, top, right, bottom = crop_layers(layers, bounds)
            merged = merged[top:bottom, left:right]
            depth_map = depth_map[top:bottom, left:right]
            if metric is not None:
                metric = metric[top:bottom, left:right]
            width, height = right - left, bottom - top
        if selected_rays is not None:
            y, x = np.divmod(selected_rays[:, 0], native_width)
            selected_rays[:, 0] = (y - top) * width + (x - left)
            selected_rays.tofile(folder / "selected-layer-rays.bin")
        merged.tofile(folder / "scene.rgba")
        depth_map.tofile(folder / "depth.f32")
        if metric is not None:
            metric.tofile(folder / "depth-metres.f32")
        frame = dict(width=width, height=height, layers=layers)
        if trim:
            frame.update(sourceWidth=native_width, sourceHeight=native_height, cropLeft=left, cropTop=top)
        (folder / "frame.json").write_text(json.dumps(frame, ensure_ascii=False))
    finally:
        for group, visible in visibility:
            group.SetVisibility(visible)
        for overlay, enabled in draw_state:
            overlay.SetDraw(enabled)
        renderer.SetBackground(*background)
        renderer.SetBackgroundAlpha(alpha)
        surface.image.SetInputBufferTypeToRGB()


def reject_partial(rgba):
    if has_partial(rgba):
        raise ValueError("不透明场景面未能可靠分离；未写出 PSD。")


def has_partial(rgba):
    alpha = rgba[:, :, 3]
    return ((alpha != 0) & (alpha != 255)).any()


def show(groups, visible):
    for i, group in enumerate(groups):
        group.SetVisibility(i in visible)


def write_layer(folder, layers, name, rgba, support, visible, *, premultiplied=False, transmission=None):
    ys, xs = np.nonzero(support)
    top, bottom = (int(ys[0]), int(ys[-1]) + 1) if len(ys) else (0, 1)
    left, right = (int(xs.min()), int(xs.max()) + 1) if len(xs) else (0, 1)
    box = np.s_[top:bottom, left:right]
    index = len(layers)
    rgba[box].tofile(folder / f"object-{index}.rgba")
    mask = (visible[box].astype(np.uint8) * 255 if transmission is None
            else np.where(visible[box], transmission[box], np.uint8(0)))
    mask.tofile(folder / f"object-{index}.mask")
    layers.append(dict(name=name, left=left, top=top, right=right, bottom=bottom, premultiplied=premultiplied))
    return (left, top, right, bottom) if len(ys) else None


def crop_layers(layers, bounds):
    visible = [rect for rect in bounds if rect is not None]
    if not visible:
        raise ValueError("所选物体都不在当前画幅内；可改用整画幅保留空图层。")
    left, top, right, bottom = (min(rect[index] for rect in visible) if index < 2
                                else max(rect[index] for rect in visible) for index in range(4))
    for layer, rect in zip(layers, bounds):
        if rect is None:
            # Keep every selected object's own layer. An off-frame object
            # gets a single empty pixel, independent of the actual trim.
            layer.update(left=0, top=0, right=1, bottom=1)
        else:
            x0, y0, x1, y1 = rect
            layer.update(left=x0-left, top=y0-top, right=x1-left, bottom=y1-top)
    return left, top, right, bottom


def capture_blends(groups, raster):
    result = []
    for index, group in enumerate(groups):
        actors = [part for part in group.GetParts() if part.HasTranslucentPolygonalGeometry()]
        if not actors:
            continue
        show(groups, [index])
        rgba, _ = raster()
        if not has_partial(rgba):
            continue
        if (rgba[:, :, :3] > rgba[:, :, 3:4]).any():
            raise ValueError("渲染器没有为这个半透明物体提供可分离的颜色和透明度；未写出 PSD。")
        z = blend_depth(actors, raster)
        support = rgba[:, :, 3] != 0
        if not np.array_equal(z < 1, support):
            raise ValueError("半透明物体的原层和真实首击深度没有同样的轮廓；未写出 PSD。")
        result.append((index, rgba, z, support))
    return result


def order_blends(blends, groups, camera, rear_depth):
    # Keep the previous far-to-near preference for layers that have no shared
    # pixels. Only real layered interactions need a fixed dependency.
    intervals = sorted(((layer, camera_interval(groups[layer[0]], camera)) for layer in blends),
                       key=lambda v: v[1][0], reverse=True)
    requires = {layer[0]: set() for layer, _ in intervals}

    def entirely_before(front, back, overlap):
        if not np.all(front[2][overlap] < back[2][overlap]):
            return False   # Not even the first hits agree globally.
        # Compare in the reversed device depth domain. The nearest
        # representable boundary remains a tie, not a separable layer.
        boundary = np.nextafter(1 - back[2][overlap], np.float32(np.inf))
        return np.all(rear_depth(front)[overlap] > boundary)

    for (a, (near_a, far_a)), (b, (near_b, far_b)) in combinations(intervals, 2):
        if far_a < near_b:
            front, back = a, b
        elif far_b < near_a:
            front, back = b, a
        else:
            overlap = a[3] & b[3]
            if not overlap.any():
                continue
            if entirely_before(a, b, overlap):
                front, back = a, b
            elif entirely_before(b, a, overlap):
                front, back = b, a
            else:
                raise ValueError("重叠的半透明物体在同一画幅内交错，无法保真拆成固定前后图层；未写出 PSD。")
        requires[front[0]].add(back[0])

    ordered = []
    waiting = intervals[:]
    while waiting:
        for i, (layer, _) in enumerate(waiting):
            key = layer[0]
            if not requires[key]:
                ordered.append(waiting.pop(i))
                for dependencies in requires.values():
                    dependencies.discard(key)
                break
        else:
            raise ValueError("半透明物体的遮挡形成循环，无法排成固定前后图层；未写出 PSD。")
    return ordered


def opaque_occlusion(front, support, opaque, opaque_hit, furthest, camera, rear_depth):
    overlap = support & opaque_hit
    blocked = overlap & (opaque < front)
    unresolved = overlap & ~blocked
    if unresolved.any():
        # The whole-object upper depth bound still makes the simple case cheap.
        near, far = camera.GetClippingRange()
        limit = ((furthest-near)/(far-near) if camera.GetParallelProjection()
                 else (far-near*far/furthest)/(far-near))
        if np.any(unresolved & (opaque <= limit)):
            # Reversed depth kept the farthest accepted alpha fragment.
            # A near opaque hit may hide a whole transparent slice, but
            # one mask cannot recreate an opaque surface cutting that slice.
            back = np.nextafter(1 - rear_depth(), np.float32(np.inf))
            if np.any(unresolved & (opaque <= back)):
                raise ValueError("不透明表面位于有些像素的半透明片元之间；单一物体层和蒙版不能保真，未写出 PSD。")
    return blocked


def blend_depth(actors, raster, *, reverse=False):
    # The normal GL blend pass does not write depth. In a disposable depth
    # draw, keep the authored color/alpha shader and discard only zero-alpha
    # fragments before making it write depth. Restore all actor settings.
    marker = "//VTK::Picking::Impl"
    shader_settings = []
    fragment_depth = "gl_FragDepth = 1.0 - gl_FragCoord.z;\n" if reverse else ""
    try:
        for actor in actors:
            shader = actor.GetShaderProperty()
            for i in range(shader.GetNumberOfShaderReplacements()):
                name, first, replacement, all_occurrences = mutable(""), mutable(False), mutable(""), mutable(False)
                shader.GetNthShaderReplacement(i, name, first, replacement, all_occurrences)
                if shader.GetNthShaderReplacementTypeAsString(i) == "Fragment" and name == marker and first:
                    raise ValueError("当前材质占用了半透明深度通道；未写出 PSD。")
            shader_settings.append((actor, shader, actor.GetForceOpaque()))
            actor.ForceOpaqueOn()
            shader.AddFragmentShaderReplacement(marker, True, f"if (gl_FragData[0].a <= 0.0) discard;\n{fragment_depth}{marker}", False)
        return raster()[1]
    finally:
        for actor, shader, original in shader_settings:
            actor.SetForceOpaque(original)
            shader.ClearFragmentShaderReplacement(marker, True)


def camera_interval(group, camera):
    origin = camera.GetPosition()
    direction = camera.GetDirectionOfProjection()
    box = group.GetBounds()
    corners = (sum((p - o) * d for p, o, d in zip(point, origin, direction))
               for point in product(box[:2], box[2:4], box[4:6]))
    depths = tuple(corners)
    return min(depths), max(depths)


def depth_plane(camera, z, hit, *, axial=False):
    """Positive camera-z, normally displayed as nearest/hit; 0 is no geometry."""
    value = np.zeros(z.shape, dtype="<f4")
    if hit.any():
        near, far = camera.GetClippingRange()
        raw = z[hit]
        distance = (near + raw * (far - near) if camera.GetParallelProjection()
                    else near * far / (far - raw * (far - near)))
        value[hit] = distance if axial else distance.min() / distance
    return value
