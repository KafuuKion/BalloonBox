"""Retain the unchanged scene of opaque subjects, with or without photo alpha."""
from vtkmodules.vtkCommonCore import VTK_UNSIGNED_CHAR
from vtkmodules.vtkRenderingCore import vtkActor
from vtkmodules.vtkRenderingOpenGL2 import vtkOpenGLFramebufferObject


_GL_READ_FRAMEBUFFER = 0x8CA8
_GL_DRAW_FRAMEBUFFER = 0x8CA9
_GL_COLOR_DEPTH = 0x4000 | 0x0100
_GL_NEAREST = 0x2600


class SelectionRaster:
    def __init__(self, stage, overlay):
        self.stage, self.overlay = stage, overlay
        self.buffer = None
        self.size = None
        self.key = None

        # Same geometry/style, while the normal renderer's actor stays in its
        # original position/order for moving objects, photographs and exports.
        self.outline = vtkActor()
        self.outline.SetMapper(stage.highlight.GetMapper())
        self.outline.SetProperty(stage.highlight.GetProperty())
        self.outline.VisibilityOff()
        overlay.AddActor(self.outline)

    def blit(self, source, target, width, height):
        state = self.stage.window.GetState()
        state.PushFramebufferBindings()
        try:
            source.Bind(_GL_READ_FRAMEBUFFER)
            target.Bind(_GL_DRAW_FRAMEBUFFER)
            state.vtkglBlitFramebuffer(0, 0, width, height, 0, 0, width, height, _GL_COLOR_DEPTH, _GL_NEAREST)
        finally:
            state.PopFramebufferBindings()

    def retain(self, width, height):
        window = self.stage.window
        if self.buffer is None or self.size != (width, height):
            buf = vtkOpenGLFramebufferObject()
            state = window.GetState()
            state.PushFramebufferBindings()
            try:
                buf.SetContext(window)
                if not buf.PopulateFramebuffer(width, height, True, 1, VTK_UNSIGNED_CHAR, True,
                                               window.GetRenderBufferTargetDepthSize(), 0):
                    return False
            finally:
                state.PopFramebufferBindings()
            self.buffer, self.size = buf, (width, height)
        self.blit(window.GetRenderFramebuffer(), self.buffer, width, height)
        return True

    def draw(self, key, size, prime, normal_draw):
        reuse = self.key is not None and key == self.key
        if not (reuse or prime):
            return normal_draw()
        stage, overlay = self.stage, self.overlay
        renderer, window = stage.renderer, stage.window
        visible, draw_scene, preserve_depth = (stage.highlight.GetVisibility(), renderer.GetDraw(),
                                                overlay.GetPreserveDepthBuffer())
        completed = False

        def copy_layer(*_):
            nonlocal completed
            if reuse:
                self.blit(self.buffer, window.GetRenderFramebuffer(), *size)
                completed = True
            else:
                completed = self.retain(*size)

        stage.highlight.VisibilityOff()
        self.outline.SetVisibility(visible)
        overlay.PreserveDepthBufferOn()
        observed = overlay if reuse else renderer
        observer = observed.AddObserver("StartEvent" if reuse else "EndEvent", copy_layer)
        if reuse:
            renderer.DrawOff()
        try:
            image = normal_draw()
        finally:
            observed.RemoveObserver(observer)
            self.outline.VisibilityOff()
            stage.highlight.SetVisibility(visible)
            overlay.SetPreserveDepthBuffer(preserve_depth)
            renderer.SetDraw(draw_scene)
        self.key = key if completed else None
        return image if completed else normal_draw()
