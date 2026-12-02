"""Use a verified Radiance panorama as real linear input to EGL's PBR lighting."""
import math
from pathlib import Path

from vtkmodules.vtkIOImage import vtkHDRReader
from vtkmodules.vtkImagingCore import vtkImageShiftScale
from vtkmodules.vtkRenderingCore import vtkTexture


class SceneEnvironment:
    def __init__(self, renderer):
        self.renderer = renderer
        self.texture = self.identity = self.yaw = self.source_pixels = self.exposure = None
        self.enabled = False

    def illuminate(self, enabled):
        if enabled != self.enabled:
            self.renderer.SetUseImageBasedLighting(enabled)
            self.enabled = enabled

    def apply(self, record, fingerprint):
        if not record:
            self.illuminate(False)
            if self.texture is not None:
                self.renderer.SetEnvironmentTexture(None, False)
                self.texture = self.identity = self.yaw = self.source_pixels = self.exposure = None
            return None
        if not record["enabled"]:
            self.illuminate(False)
            return None
        source = Path(record["asset"])
        try:
            if fingerprint(source) != record["sourceSHA256"]:
                raise ValueError("不是场景记录的原全景。")
            identity = source, record["sourceSHA256"]
            if self.identity != identity:
                reader = vtkHDRReader()
                if not reader.CanReadFile(str(source)):
                    raise ValueError("无法读取 Radiance HDR 全景。")
                reader.SetFileName(str(source))
                reader.Update()
                picture = reader.GetOutput()
                if not picture.GetNumberOfPoints() or picture.GetPointData().GetScalars() is None:
                    raise ValueError("原全景没有可读取的像素。")
                self.source_pixels, self.identity, self.exposure = picture, identity, None
            exposure = record.get("exposureEV", 0)
            if self.exposure != exposure:
                pixels = self.source_pixels
                if exposure:
                    # Apply radiance gain before the same PBR irradiance and
                    # specular filtering, not to the photographed background
                    # or the displayed/encoded image.
                    gain = vtkImageShiftScale()
                    gain.SetInputData(pixels)
                    gain.SetScale(2. ** exposure)
                    gain.SetOutputScalarTypeToFloat()
                    gain.ClampOverflowOn()
                    gain.Update()
                    pixels = gain.GetOutput()
                # VTK's diffuse spherical harmonics track the image mtime,
                # not the new texture. This also refreshes them on undo to 0 EV.
                pixels.Modified()
                texture = vtkTexture()
                texture.SetInputData(pixels)
                texture.InterpolateOn()
                texture.MipmapOn()
                self.renderer.SetEnvironmentTexture(texture, False)  # Input is linear, not sRGB.
                self.texture, self.exposure = texture, exposure
            if self.yaw != record["yawDegrees"]:
                angle = math.radians(record["yawDegrees"])
                self.renderer.SetEnvironmentUp(0, 1, 0)
                self.renderer.SetEnvironmentRight(math.cos(angle), 0, -math.sin(angle))
                self.yaw = record["yawDegrees"]
            self.illuminate(True)
        except (OSError, ValueError, OverflowError, RuntimeError) as error:
            self.illuminate(False)
            return f"{source.name}：{error}"
        return None
