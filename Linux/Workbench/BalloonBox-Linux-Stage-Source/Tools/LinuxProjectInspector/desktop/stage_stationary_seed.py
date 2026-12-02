"""Reuse the last exact native frame to start a rigid drag without another full draw."""
from math import ceil

import numpy as np
from vtkmodules.util.numpy_support import vtk_to_numpy
from vtkmodules.vtkCommonCore import vtkFloatArray

from stage_rigid_drag import camera_depth, moving_subjects, projected_tiles_overlap, tile_slice


class StationarySeed:
    def __init__(self, rigid):
        self.rigid, self.surface = rigid, rigid.surface
        self.previous = None

    def clear(self):
        self.previous = None

    def key(self, command, camera, subjects, scene):
        # The previous moving shape is conservatively bounded below; its
        # edit proxy cannot invalidate an unchanged stationary surface.
        return self.rigid.cache_key(command, camera, subjects, scene)

    def layout(self, command, scene, subjects, bounds):
        stage=self.surface
        width, height=command["view"]

        def stroke(groups):
            return max((max(part.GetProperty().GetLineWidth(), part.GetProperty().GetPointSize())
                        for group in groups for part in group.GetParts()), default=0)

        def tile(bounds, line):
            return self.rigid.projected_tile((bounds,), width, height, ceil(line / 2) + 1)[0]

        active = tuple(scene[subject].group for subject in subjects)
        old_line = max(stroke(active), stage.highlight.GetProperty().GetLineWidth())
        old_tiles = tuple(box for part in bounds if (box := tile(part, old_line)))
        groups = [item.group for ident, item in scene.items() if ident not in subjects]
        stationary = tuple(box for group in groups if (box := tile(group.GetBounds(), stroke((group,)))))
        if not stationary or any(projected_tiles_overlap(box, region) for box in stationary for region in old_tiles):
            return None  # A real individual projection may cover stationary geometry.
        rect = tuple(fn(box[i] for box in stationary) for i, fn in enumerate((min, min, max, max)))
        return old_tiles, stationary, groups, rect

    def read_depth(self, rect):
        left, bottom, right, top = rect
        array = vtkFloatArray()
        if self.surface.window.GetZbufferData(left, bottom, right-1, top-1, array):
            return vtk_to_numpy(array).reshape(top-bottom, right-left).copy()
        return None

    def remember(self, command, camera, scene):
        """Remember the old posed bounds only after a complete frame was published."""
        self.clear()
        stage = self.surface
        subjects = moving_subjects(command) or tuple(command.get("groupSelection") or [command.get("selection")])
        # A photo uses a transparent raster behind the models, not
        # necessarily transparent models. RigidDrag tests actual opacity.
        if (command.get("section") is not None
                or len(scene) <= len(subjects) or len(command["objects"]) != len(scene)
                or any(subject not in scene for subject in subjects)):
            return
        bounds = tuple(scene[subject].group.GetBounds() for subject in subjects)
        if stage.highlight.GetVisibility():
            bounds += (stage.outline.GetBounds(),)
        clip = stage.renderer.GetActiveCamera().GetClippingRange()
        prepared = None
        if command.get("warmStationaryDepth") and not moving_subjects(command):
            layout = self.layout(command, scene, subjects, bounds)
            if layout is not None:
                old_tiles, _, _, rect = layout
                area = lambda box: (box[2] - box[0]) * (box[3] - box[1])
                # Cache the smaller still part during this native frame. A
                # large collective stationary region stays an on-demand read.
                if old_tiles and area(rect) < max(map(area, old_tiles)):
                    if (raw := self.read_depth(rect)) is not None:
                        prepared = rect, raw
        self.previous = self.key(command, camera, subjects, scene), clip, bounds, prepared

    def take(self, command, camera, scene, *, color_only=False):
        previous, self.previous = self.previous, None
        subjects = moving_subjects(command)
        if previous is None or command.get("section") is not None or previous[0] != self.key(command, camera, subjects, scene):
            return None
        stage = self.surface
        width, height = command["view"]

        # Certify each previous moving piece separately, not their union.
        layout = self.layout(command, scene, subjects, previous[2])
        if layout is None:
            return None
        old_tiles, stationary, groups, rect = layout
        fitted = stage.renderer.GetActiveCamera()
        old_clip = previous[1]
        intervals = ()
        if color_only or old_clip != fitted.GetClippingRange():
            # Z in the previous framebuffer uses its original near/far.
            # Only reuse it if the old frame contained all the stationary
            # geometry; widening a clip must not reveal a previously cut part.
            from stage_psd_capture import camera_interval
            intervals = tuple(camera_interval(group, fitted) for group in groups)
            if any(not (old_clip[0] <= near and far <= old_clip[1]) for near, far in intervals):
                return None
        published = stage.preview.raster_buffer(width, height)
        background = next((published[y, x] for x, y in ((0, 0), (width-1, 0), (0, height-1), (width-1, height-1))
                           if not any(projected_tiles_overlap((x, y, x+1, y+1), box) for box in (*stationary, *old_tiles))), None)
        if old_tiles and background is None:
            return None
        damage = (() if not old_tiles else
                  tuple((min if i < 2 else max)(box[i] for box in old_tiles) for i in range(4)))
        if color_only:
            colors = published.copy()
            for region in old_tiles:
                colors[tile_slice(region)] = background
            extent = (min(near for near, _ in intervals), max(far for _, far in intervals))
            return (colors, stationary, extent), damage
        # Read depth only under the certified stationary footprint.
        # The shared image, camera, native scale and resulting frame are
        # unchanged; pixels outside these bounds are truly background.
        left, bottom, right, top = rect
        prepared = previous[3]
        block = prepared[1] if prepared is not None and prepared[0] == rect else self.read_depth(rect)
        if block is None:
            return None
        depths = np.full((height, width), np.inf, dtype=block.dtype)
        stationary_area = depths[bottom:top, left:right]
        stationary_area[:] = camera_depth(fitted, block, old_clip)
        colors = published.copy()
        for region in old_tiles:
            box = tile_slice(region)
            colors[box] = background
            depths[box] = np.inf
        hits = np.isfinite(stationary_area)
        if not hits.any():
            return None  # Missing or empty native depth is not a stationary layer.
        return (colors, depths, (stationary_area[hits].min(), stationary_area[hits].max())), damage
