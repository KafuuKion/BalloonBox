"""Pass one preview frame from EGL to Qt without encoding it as a PNG."""
import mmap
import tempfile


class PreviewPixels:
    def __init__(self):
        self.file = tempfile.NamedTemporaryFile(prefix="bb-stage-preview-")
        self.mapping = None

    def prepare(self, width, height):
        size = width * height * 4
        if self.mapping is not None and len(self.mapping) == size:
            return
        if self.mapping is not None:
            self.mapping.close()
        self.file.truncate(size)
        self.mapping = mmap.mmap(self.file.fileno(), size, access=mmap.ACCESS_READ)

    def image(self, width, height, transparent, previous=None, dirty=None):
        from PyQt5.QtCore import QRect
        from PyQt5.QtGui import QImage, QPainter
        pixel_format = QImage.Format_RGBA8888_Premultiplied if transparent else QImage.Format_RGBX8888
        shared = QImage(self.mapping, width, height, width * 4, pixel_format)
        # The other process writes a new frame after this receive. Keep an
        # owned image, using only the changed regions when its base matches.
        if (dirty is None or previous is None or previous.size() != shared.size()
                or previous.format() != pixel_format):
            return shared.copy()
        if dirty:
            painter = QPainter(previous)
            painter.setCompositionMode(QPainter.CompositionMode_Source)
            for bounds in dirty:
                rect = QRect(*bounds)
                painter.drawImage(rect, shared, rect)
            painter.end()
        return previous

    def close(self):
        if self.mapping is not None:
            self.mapping.close()
        self.file.close()


class PreviewReadback:
    def __init__(self, path):
        self.file = open(path, "r+b")
        self.mapping = None

    def publish(self, surface, transparent, *, direct_rgba=False):
        from vtkmodules.util.numpy_support import vtk_to_numpy

        window = surface.window
        window.Render()
        if direct_rgba:
            # A full opaque drag only needs color from the just-drawn back
            # buffer, not vtkWindowToImageFilter's intermediate vtkImageData.
            from vtkmodules.vtkCommonCore import vtkUnsignedCharArray

            width, height = window.GetSize()
            rgba = vtkUnsignedCharArray()
            if window.GetRGBACharPixelData(0, 0, width - 1, height - 1, 0, rgba):
                return self.publish_raster(vtk_to_numpy(rgba).reshape(height, width, 4), transparent)
        # Fall back to the same frame; never submit another render to fetch it.
        surface.image.Modified()
        surface.image.Update()
        pixels = surface.image.GetOutput()
        width, height, _ = pixels.GetDimensions()
        source = vtk_to_numpy(pixels.GetPointData().GetScalars()).reshape(height, width, 4)
        return self.publish_raster(source, transparent)

    def publish_raster(self, source, transparent):
        import numpy as np

        height, width, _ = source.shape
        into = self.raster_buffer(width, height)
        np.copyto(into, source)
        if not transparent:
            into[:, :, 3] = 255
        return [width, height]

    def raster_buffer(self, width, height):
        import numpy as np

        size = width * height * 4
        if self.mapping is None or len(self.mapping) != size:
            if self.mapping is not None:
                self.mapping.close()
            self.mapping = mmap.mmap(self.file.fileno(), size, access=mmap.ACCESS_WRITE)
        # All render operations use OpenGL's row order; Qt reads from the top.
        return np.ndarray((height, width, 4), dtype=np.uint8, buffer=self.mapping)[::-1]
