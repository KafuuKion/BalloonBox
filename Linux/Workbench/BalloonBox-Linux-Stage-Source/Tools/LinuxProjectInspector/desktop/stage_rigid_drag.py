"""Update the moving region of an exact stage frame."""
from itertools import product
from math import ceil, floor

import numpy as np
from vtkmodules.util.numpy_support import vtk_to_numpy
from vtkmodules.vtkCommonCore import vtkFloatArray, vtkUnsignedCharArray
from vtkmodules.vtkRenderingCore import vtkWindowToImageFilter


def moving_subjects(command):
    if group := command.get("movingRigidIds"):
        return tuple(group)
    if single := command.get("movingRigid"):
        return (single,)
    return ()


def projected_tiles_overlap(a, b):
    return bool(a and b and max(a[0], b[0]) < min(a[2], b[2])
                and max(a[1], b[1]) < min(a[3], b[3]))


class RigidDrag:
    def __init__(self, surface):
        self.surface = surface
        self.depth_reader = vtkWindowToImageFilter()
        self.depth_reader.SetInput(surface.window)
        self.depth_reader.ReadFrontBufferOff()
        self.depth_reader.ShouldRerenderOff()
        self.depth_reader.SetInputBufferTypeToZBuffer()
        self.active_color = vtkUnsignedCharArray()
        self.active_depth = vtkFloatArray()
        self.reset()

    def reset(self):
        self.key = self.static = self.alternate_quality = None
        self.opaque = False
        self.active_lod = None
        self.full_rendered()

    def full_rendered(self):
        # A normal render replaces the shared frame, not the static cache.
        self.previous = None

    def cache_key(self, command, camera, moving, scene):
        # Only stationary geometry contributes to the retained layer. The
        # dragged object's edit proxy may be replaced by full quality on release.
        subjects = [{k: v for k, v in obj.items()
                     if obj["id"] not in moving or k not in ("translationM", "rotationDegrees")}
                    for obj in command["objects"]]
        stationary_meshes = tuple((key, item.display_lod) for key, item in scene.items() if key not in moving)
        view = (moving, command.get("selection"), subjects, camera, command["view"], command.get("aspect"),
                command.get("lights"), command.get("studioLights", True),
                command.get("environmentLight") if not self.surface.environment_error else None,
                command.get("transparentPreview"), command.get("editorSimpleShading", False))
        return view, stationary_meshes

    def preview(self, command, camera, scene):
        moving = moving_subjects(command)
        selected = command.get("selection")
        subjects = moving or tuple(command.get("groupSelection") or [selected])
        if (selected not in subjects or any(subject not in scene for subject in subjects) or len(scene) <= len(subjects)
                or command.get("section") == "mouth" or (moving != subjects and self.static is None)):
            self.reset()
            return None
        key = self.cache_key(command, camera, subjects, scene)
        if moving != subjects:
            self.alternate_quality = None
            # The normal full frame still runs. Only the same scene's immutable
            # stationary pixels survive; its shared damage base never does.
            if key != self.key:
                self.reset()
            else:
                self.full_rendered()
            return None

        key_changed = key != self.key
        if key_changed:
            # One alternate stationary buffer lasts only for this same
            # view and moving group. A different temporary shading/mesh
            # quality must never use another raster, but returning to its exact
            # key can reuse the immutable original geometry and lighting.
            if self.key is not None and self.key[0][:-1] == key[0][:-1]:
                old = self.alternate_quality
                self.alternate_quality = (self.key, self.static)
                self.static = old[1] if old is not None and old[0] == key else None
            else:
                self.static = self.alternate_quality = None
            self.key = key
            self.full_rendered()
        active_lod = tuple(scene[subject].display_lod for subject in subjects)
        if key_changed or self.active_lod != active_lod:
            self.active_lod = active_lod
            opaque = not any(part.HasTranslucentPolygonalGeometry()
                             for unit in scene.values() for part in unit.group.GetParts())
            if opaque != self.opaque:
                self.static = None
                self.full_rendered()
            self.opaque = opaque
        if not self.opaque and any(part.HasTranslucentPolygonalGeometry()
                                   for subject in subjects for part in scene[subject].group.GetParts()):
            return None  # Keep translucent moving geometry on the complete renderer.
        if self.static is None:
            prepared = self.surface.stationary_seed.take(command, camera, scene, color_only=not self.opaque)
            if prepared is not None:
                self.static, self.previous = prepared
            elif key_changed:
                # Without a proven existing base, keep the original renderer
                # for the first step. If the user keeps moving, render the
                # stationary subjects once even when real projections overlap.
                return None

        s = self.surface
        renderer = s.renderer
        fitted = renderer.GetActiveCamera()
        near, far = fitted.GetClippingRange()
        overlays = [(r, r.GetDraw()) for r in s.window.GetRenderers() if r != renderer]
        states = [(item.group, item.group.GetVisibility()) for item in scene.values()]
        highlight = s.highlight.GetVisibility()
        color, alpha = renderer.GetBackground(), renderer.GetBackgroundAlpha()
        try:
            for overlay, _ in overlays:
                overlay.DrawOff()
            if command.get("transparentPreview"):
                renderer.SetBackground(0, 0, 0)
                renderer.SetBackgroundAlpha(0)
            s.image.SetInputBufferTypeToRGBA()
            active = tuple(scene[subject].group for subject in subjects)
            width, height = command["view"]
            tile, nearest_z = self.moving_tile(active, highlight, width, height)

            def front_of_stationary(min_depth):
                # A native opaque fragment in front of every stationary part
                # replaces its pixel regardless of the saved crystal alpha.
                # Do not reproduce blending or guess at clipped/AA edges.
                from stage_psd_capture import camera_interval

                foreground = active + ((s.highlight,) if highlight else ())
                return (nearest_z is not None and not s.window.GetMultiSamples() and not renderer.GetUseFXAA()
                        and all(camera_interval(group, fitted)[1] < min_depth for group in foreground))

            if self.static is None:
                if not self.opaque:
                    # A drag can begin already in front of the crystal. That
                    # previous color frame cannot be used to see behind the rod.
                    # Build that one stationary layer only for a useful pose.
                    from stage_psd_capture import camera_interval

                    layout = s.stationary_seed.layout(command, scene, subjects, ())
                    if layout is None:
                        return None
                    _, areas, groups, _ = layout
                    intervals = [camera_interval(group, fitted) for group in groups]
                    extent = (min(a for a, _ in intervals), max(b for _, b in intervals))
                    if (not near <= extent[0] <= extent[1] <= far
                            or any(projected_tiles_overlap(tile, area) for area in areas)
                            and not front_of_stationary(extent[0])):
                        return None
                for group in active:
                    group.VisibilityOff()
                s.highlight.VisibilityOff()
                if self.opaque:
                    base, z_static = self.raster(width, height, fitted)
                    hits = np.isfinite(z_static)
                    extent = (z_static[hits].min(), z_static[hits].max()) if hits.any() else (near, far)
                    stationary = z_static
                else:
                    base = self.read_color((0, 0, width, height))
                    if base is None:
                        return None
                    base, stationary = base.copy(), areas
                if not command.get("transparentPreview"):
                    base[:, :, 3] = 255
                self.static = base, stationary, extent
            base, stationary, extent = self.static
            if not (near <= extent[0] and extent[1] <= far):
                self.reset()
                return None  # A clipping-plane change can invalidate cached stationary pixels.
            for group, _ in states:
                group.SetVisibility(group in active)
            s.highlight.SetVisibility(highlight)
            front_coverage = not self.opaque and any(projected_tiles_overlap(tile, area) for area in stationary)
            if front_coverage and not front_of_stationary(extent[0]):
                return None
            if self.opaque and tile and nearest_z is not None:
                # If even the conservative bounding tile (including selection
                # lines) is strictly behind cached opaque depth, no active
                # fragment can affect it. A visible or ambiguous pixel still
                # takes the original exact geometry pass.
                closest = float(camera_depth(fitted, np.array([nearest_z], dtype=np.float64))[0])
                guard = 16 * np.finfo(stationary.dtype).eps * max(1., abs(closest), abs(far))
                if np.max(stationary[tile_slice(tile)]) < closest - guard:
                    tile = ()
            if tile:
                box = tile_slice(tile)
                live = self.read_color(tile)
                if live is None:
                    return None
                if self.opaque or front_coverage:
                    z_live = self.read_depth(tile, fitted)
                    if z_live is None:
                        return None
                if self.opaque:
                    still = stationary[box]
                    ties = (z_live == still) & np.isfinite(z_live)
                    if ties.any() and np.any(live[ties] != base[box][ties]):
                        return None  # The original renderer decides genuinely equal depths.
            old_tile = self.previous
            frame = s.preview.raster_buffer(width, height)
            if old_tile is None:
                np.copyto(frame, base)
            elif self.previous:
                old = tile_slice(self.previous)
                np.copyto(frame[old], base[old])
            if tile:
                if not command.get("transparentPreview"):
                    live[:, :, 3] = 255
                if self.opaque:
                    np.copyto(frame[box], live, where=(z_live < still)[:, :, None])
                elif front_coverage:
                    np.copyto(frame[box], live, where=np.isfinite(z_live)[:, :, None])
                else:
                    frame[box] = live  # Stationary artwork is proven outside this tile.
            self.previous = tile
            if old_tile is None:
                return [width, height], None
            # Present both the restored old area and the newly drawn area,
            # in Qt top-left order. No changes is different from a full frame.
            dirty = [(l, height-t, r-l, t-b) for l, b, r, t in changed_tiles(old_tile, tile)]
            return [width, height], dirty
        finally:
            for group, visible in states:
                group.SetVisibility(visible)
            for overlay, drawn in overlays:
                overlay.SetDraw(drawn)
            s.highlight.SetVisibility(highlight)
            renderer.SetBackground(*color)
            renderer.SetBackgroundAlpha(alpha)
            s.image.SetInputBufferTypeToRGB()

    def moving_tile(self, active, highlight, width, height):
        s = self.surface
        parts = tuple(group.GetBounds() for group in active)
        if highlight:
            parts += (s.outline.GetBounds(),)
        line = max((max(part.GetProperty().GetLineWidth(), part.GetProperty().GetPointSize())
                    for group in active for part in group.GetParts()), default=0)
        if highlight:
            line = max(line, s.highlight.GetProperty().GetLineWidth())
        return self.projected_tile(parts, width, height, ceil(line / 2) + 1)

    def projected_tile(self, parts, width, height, pad):
        s = self.surface
        pixels, depths = [], []
        for b in parts:
            for corner in product(b[:2], b[2:4], b[4:6]):
                s.renderer.SetWorldPoint(*corner, 1)
                s.renderer.WorldToDisplay()
                x, y, z = s.renderer.GetDisplayPoint()
                if not 0 <= z <= 1:
                    # A clipped bounding box is not necessarily projectable by its corners.
                    return (0, 0, width, height), None
                pixels.append((x, y))
                depths.append(z)
        xs, ys = zip(*pixels)
        box = (max(0, floor(min(xs)) - pad), max(0, floor(min(ys)) - pad),
               min(width, ceil(max(xs)) + pad), min(height, ceil(max(ys)) + pad))
        return (box, min(depths)) if box[0] < box[2] and box[1] < box[3] else ((), None)

    def read_color(self, tile):
        win = self.surface.window
        left, bottom, right, top = tile
        win.Render()
        if win.GetRGBACharPixelData(left, bottom, right - 1, top - 1, 0, self.active_color):
            return vtk_to_numpy(self.active_color).reshape(top - bottom, right - left, 4)

    def read_depth(self, tile, camera):
        win = self.surface.window
        left, bottom, right, top = tile
        if win.GetZbufferData(left, bottom, right - 1, top - 1, self.active_depth):
            depth = vtk_to_numpy(self.active_depth).reshape(top - bottom, right - left)
            return camera_depth(camera, depth)

    def raster(self, width, height, camera):
        surface = self.surface
        surface.window.Render()
        surface.image.Modified()
        surface.image.Update()
        self.depth_reader.Modified()
        self.depth_reader.Update()
        rgba = vtk_to_numpy(surface.image.GetOutput().GetPointData().GetScalars()).reshape(height, width, 4)
        z = vtk_to_numpy(self.depth_reader.GetOutput().GetPointData().GetScalars()).reshape(height, width)
        return rgba.copy(), camera_depth(camera, z)


def camera_depth(camera, z, stored_clipping=None):
    near, far = camera.GetClippingRange() if stored_clipping is None else stored_clipping
    distance = (near + z * (far - near) if camera.GetParallelProjection()
                else near * far / (far - z * (far - near)))
    distance[z == 1] = np.inf
    return distance


def changed_tiles(old, new):
    if not old or not new or old == new:
        return (old or new,) if old or new else ()
    l, b, r, t = old
    x, y, u, v = new
    if max(l, x) < min(r, u) and max(b, y) < min(t, v):
        return ((min(l, x), min(b, y), max(r, u), max(t, v)),)
    return old, new


def tile_slice(tile):
    left, bottom, right, top = tile
    return np.s_[bottom:top, left:right]
