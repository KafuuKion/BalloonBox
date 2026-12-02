"""A visual guide from the still camera's actual central depth, not a blur preview."""
import base64
import zlib

import numpy as np
from vtkmodules.util.numpy_support import vtk_to_numpy
from vtkmodules.vtkCommonCore import vtkFloatArray

from stage_focus_capture import field_slopes


def focus_guide_frame(surface, width, height, optics, *, capture_color=None):
    overlay = surface.mouth_overlay
    old_overlay = overlay.GetDraw()
    blending = [part for item in surface.instances.values() if item.group.GetVisibility()
                for part in item.group.GetParts() if part.GetVisibility() and part.HasTranslucentPolygonalGeometry()]

    def read_color(refresh=False):
        if refresh:
            surface.image.Modified()
            surface.image.Update()
        colors = surface.image.GetOutput().GetPointData().GetScalars()
        return vtk_to_numpy(colors).reshape(height, width, 4)

    def draw():
        color = (capture_color or surface.raster)()
        if blending:
            presented = read_color().copy()
            try:
                for part in blending:
                    part.VisibilityOff()
                surface.window.Render()
                opaque = read_color(refresh=True)
                reliable = (opaque[..., 3] == 255) & np.all(presented == opaque, axis=2)
            finally:
                for part in blending:
                    part.VisibilityOn()
        else:
            reliable = read_color()[..., 3] == 255

        depth_buffer = vtkFloatArray()
        if not surface.window.GetZbufferData(0, 0, width - 1, height - 1, depth_buffer):
            return color, None
        z = vtk_to_numpy(depth_buffer).reshape(height, width)
        camera = surface.renderer.GetActiveCamera()
        lo, hi = camera.GetClippingRange()
        inverse = (1 - z) / lo + z / hi
        # The central ray's curved-field term, matching the existing optical
        # model's inverse-distance slabs, not the shape or strength of bokeh.
        shift = 0
        if power := optics.get("fieldCurvature", 0):
            projection = camera.GetProjectionTransformMatrix(width / height, -1, 1)
            x, y = field_slopes(projection, width, height)
            radius2 = x[None, :] ** 2 + y[:, None] ** 2
            edge = float(radius2.max())
            if edge:
                shift = radius2 * (power / edge)
        kinds = np.zeros(z.shape, dtype=np.uint8)
        hits = reliable & np.isfinite(z) & (z < 1)
        kinds[hits] = 2
        kinds[hits & (inverse > 1 / optics["nearM"] + shift)] = 1
        kinds[hits & (inverse < 1 / optics["farM"] + shift)] = 3
        return color, base64.b64encode(zlib.compress(kinds[::-1].tobytes(), level=1)).decode("ascii")

    try:
        overlay.DrawOff()  # Even an empty upper renderer clears the scene depth.
        return surface.transparent_raster(draw)
    finally:
        overlay.SetDraw(old_overlay)
