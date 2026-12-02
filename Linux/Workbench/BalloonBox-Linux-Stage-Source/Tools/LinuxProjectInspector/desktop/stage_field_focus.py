"""A spatially curved focal surface for the real stage pupil views.

Each offset view resolves visible geometry using curved fragment-depth slabs.
The later lookup is a film-coordinate transform of that one view, not a
screen-space depth-of-field filter of a finished image.
"""
from contextlib import contextmanager
import math

import numpy as np
from vtkmodules.vtkRenderingOpenGL2 import vtkTextureObject


MARKER = "//VTK::Clip::Impl"
CLIP_FRAGMENT = """
//VTK::Clip::Impl
vec2 viewChiefBB = (gl_FragCoord.xy - bbCurvedSensor.xy) / bbCurvedSensor.zw;
vec2 pupilWarpBB = bbCurvedWarp.xy;
float radiusSquaredBB = dot(viewChiefBB, viewChiefBB);
float rootTermBB = 1.0 - 2.0 * dot(viewChiefBB, pupilWarpBB);
float discBB = rootTermBB * rootTermBB - 4.0 * dot(pupilWarpBB, pupilWarpBB) * radiusSquaredBB;
if (discBB <= 0.0) discard;
float curvedFocusBB = bbCurvedWarp.z * 2.0 * radiusSquaredBB / (rootTermBB + sqrt(discBB));
float invDepthBB = mix(1.0 / bbCurvedDepth.x, 1.0 / bbCurvedDepth.y, gl_FragCoord.z);
float invNearBB = bbCurvedDepth.z + curvedFocusBB;
float invFarBB = bbCurvedDepth.w + curvedFocusBB;
bool originallyNearBB = invDepthBB > invNearBB;
bool originallyFarBB = invDepthBB < invFarBB;
float slabBB = bbCurvedWarp.w;
if ((slabBB == 0.0 && (originallyNearBB || originallyFarBB))
    || (slabBB == 1.0 && !originallyNearBB)
    || (slabBB == 2.0 && !originallyFarBB)) discard;
"""


class CurvedField:
    def __init__(self, surface, projection, width, height, power, pupil, near, far, clips):
        self.surface = surface
        self.window = surface.window
        self.camera = surface.renderer.GetActiveCamera()
        self.width, self.height = width, height
        self.angle = self.camera.GetViewAngle()
        sx, sy = projection.GetElement(0, 0), projection.GetElement(1, 1)
        px, py = width * sx / 2, height * sy / 2
        cx, cy = projection.GetElement(0, 2) * width / 2, projection.GetElement(1, 2) * height / 2
        ax = (np.arange(width, dtype=np.float32) + .5 - width / 2 + cx) / px
        ay = (np.arange(height, dtype=np.float32) + .5 - height / 2 + cy) / py
        radius2 = ax[None, :] ** 2 + ay[:, None] ** 2
        edge = float(radius2.max())
        warp_limit = 2 * pupil * abs(power) / math.sqrt(edge)
        if not warp_limit < 1:
            raise ValueError("像场弯曲与当前光圈令射线相互折叠；请减小弯曲或收小光圈。")
        self.field = power / edge
        self.deflection = radius2 * self.field
        pad_x = math.ceil(px * pupil * abs(power)) + 2
        pad_y = math.ceil(py * pupil * abs(power)) + 2
        self.pad_x, self.pad_y = pad_x, pad_y
        sw, sh = width + 2 * pad_x, height + 2 * pad_y
        self.source_width, self.source_height = sw, sh
        self.lens_scale = width / sw, height / sh
        # The nonlinear film map must stay one-to-one on the entire rendered frame.
        if 2 * pupil * abs(self.field) * math.hypot(
                float(np.max(np.abs(ax))) + pad_x / px,
                float(np.max(np.abs(ay))) + pad_y / py) >= 1:
            raise ValueError("像场弯曲与当前光圈令射线相互折叠；请减小弯曲或收小光圈。")
        if not self.window.GetInitialized():
            self.window.Initialize()
        egl_limit = vtkTextureObject.GetMaximumTextureSize(self.window)
        if egl_limit > 0 and max(sw, sh) > egl_limit:
            raise ValueError("像场弯曲所需的成片边缘余量超过当前 EGL 设备。")
        self.sensor = sw / 2 - cx, sh / 2 - cy, px, py
        self.depth = (*clips, 1 / near, 1 / far)
        self.x = np.arange(width, dtype=np.float32)[None, :] + pad_x
        self.y = np.arange(height, dtype=np.float32)[:, None] + pad_y

    @contextmanager
    def use(self):
        self.uniforms = []
        replacements = []
        try:
            self.window.SetSize(self.source_width, self.source_height)
            self.camera.SetViewAngle(math.degrees(2 * math.atan(
                math.tan(math.radians(self.angle / 2)) / self.lens_scale[0])))
            for instance in self.surface.instances.values():
                for actor in instance.group.GetParts():
                    shader = actor.GetShaderProperty()
                    values = shader.GetFragmentCustomUniforms()
                    values.SetUniform4f("bbCurvedSensor", self.sensor)
                    values.SetUniform4f("bbCurvedDepth", self.depth)
                    values.SetUniform4f("bbCurvedWarp", (0., 0., self.field, 0.))
                    shader.AddFragmentShaderReplacement(MARKER, True, CLIP_FRAGMENT, False)
                    self.uniforms.append(values)
                    replacements.append((shader, values))
            yield
        finally:
            for shader, values in replacements:
                shader.ClearFragmentShaderReplacement(MARKER, True)
                for uniform in ("bbCurvedSensor", "bbCurvedDepth", "bbCurvedWarp"):
                    values.RemoveUniform(uniform)
            self.camera.SetViewAngle(self.angle)
            self.window.SetSize(self.width, self.height)

    def pass_depth(self, px, py, slab):
        warp = px * self.field, py * self.field, self.field, float(slab)
        for values in self.uniforms:
            values.SetUniform4f("bbCurvedWarp", warp)

    def remap(self, rgba, px, py):
        if not (px or py):
            return rgba[self.pad_y:self.pad_y + self.height, self.pad_x:self.pad_x + self.width]
        dx = self.x - (px * self.sensor[2]) * self.deflection
        dy = self.y - (py * self.sensor[3]) * self.deflection
        ix, iy = dx.astype(np.int32), dy.astype(np.int32)
        fx, fy = (dx - ix)[..., None].astype(np.float32), (dy - iy)[..., None].astype(np.float32)
        left = rgba[iy, ix] * (1 - fx) + rgba[iy, ix + 1] * fx
        right = rgba[iy + 1, ix] * (1 - fx) + rgba[iy + 1, ix + 1] * fx
        return left * (1 - fy) + right * fy
