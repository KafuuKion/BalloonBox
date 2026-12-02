"""Render a read-only GLB through VTK EGL; communicate with the Qt viewer on stdio."""
import argparse
import base64
import hashlib
import json
import math
from pathlib import Path
import struct
import sys

from vtkmodules.vtkFiltersSources import vtkLineSource, vtkSphereSource
from vtkmodules.vtkIOImage import vtkPNGWriter
from vtkmodules.vtkIOImport import vtkGLTFImporter
from vtkmodules.vtkRenderingCore import vtkActor, vtkLightKit, vtkPolyDataMapper, vtkRenderer, vtkWindowToImageFilter
from vtkmodules.vtkRenderingOpenGL2 import vtkEGLRenderWindow


def emit(**data):
    print(json.dumps(data), flush=True)


AXES = {symbol + name: tuple(sign if i == n else 0.0 for i in range(3))
        for n, name in enumerate("XYZ") for symbol, sign in [("+", 1.0), ("-", -1.0)]}


def transform_vertex(node, value, vector):
    """Apply one glTF node's affine transform to a point or displacement."""
    if (matrix := node.get("matrix")) is not None:
        coeff = (*value, 0.0 if vector else 1.0)
        return tuple(sum(matrix[i + 4 * j] * x for j, x in enumerate(coeff)) for i in range(3))
    x, y, z = (a * b for a, b in zip(value, node.get("scale", (1, 1, 1))))
    a, b, c, w = node.get("rotation", (0, 0, 0, 1))
    # q rotates v by v + w * (2 q.xyz × v) + q.xyz × (2 q.xyz × v).
    m, n, o = (2 * (b * z - c * y), 2 * (c * x - a * z), 2 * (a * y - b * x))
    result = (x + w * m + b * o - c * n,
              y + w * n + c * m - a * o,
              z + w * o + a * n - b * m)
    return result if vector else tuple(a + b for a, b in zip(result, node.get("translation", (0, 0, 0))))


def glb_document(asset):
    """Read the metadata chunk only; the native importer owns the actual mesh."""
    with asset.open("rb") as stream:
        magic, version, size = struct.unpack("<4sII", stream.read(12))
        length, kind = struct.unpack("<I4s", stream.read(8))
        if magic != b"glTF" or version != 2 or kind != b"JSON" or length > size - 20:
            return None
        return json.loads(stream.read(length))


def embedded_mouth(asset):
    """Find a unique explicitly directed marker in the active glTF scene."""
    try:
        document = json.loads(asset.read_text()) if asset.suffix.lower() == ".gltf" else glb_document(asset)
        return mouth_from_document(document)
    except (OSError, ValueError, TypeError, AttributeError, KeyError, IndexError, struct.error):
        return None  # Optional metadata cannot make a valid model fail import.


def mouth_from_document(document):
    if not document:
        return None
    nodes = document.get("nodes", [])
    scenes = document.get("scenes", [])
    if not scenes:
        return None
    stack = [(i, ()) for i in scenes[document.get("scene", 0)].get("nodes", [])]
    matches = []
    while stack:
        index, path = stack.pop()
        if index in path:
            continue
        path += (index,)
        node = nodes[index]
        stack.extend((child, path) for child in node.get("children", []))
        if node.get("name") != "MouthAnchor":
            continue
        extras = node.get("extras")
        if not isinstance(extras, dict):
            continue
        inward = extras.get("inwardDirection")
        if inward is None:
            inward = AXES.get(extras.get("axis_into_neck"))
        if not isinstance(inward, (tuple, list)) or len(inward) != 3:
            continue
        if not all(type(value) in (int, float) and math.isfinite(value) for value in inward):
            continue
        origin, direction = (0.0, 0.0, 0.0), tuple(inward)
        for parent in reversed(path):
            origin = transform_vertex(nodes[parent], origin, False)
            direction = transform_vertex(nodes[parent], direction, True)
        norm = math.hypot(*direction)
        if norm > 0 and math.isfinite(norm) and all(map(math.isfinite, origin)):
            direction = tuple(value / norm for value in direction)
            label = next((name for name, axial in AXES.items() if axial == direction),
                         "(" + ", ".join(f"{value:.3f}" for value in direction) + ")")
            matches.append((origin, label, direction))
    # Do not guess which part to mark when several bound anchors exist.
    return matches[0] if len(matches) == 1 else None


def mouth_for_asset(asset, sidecar):
    if sidecar is None:
        return embedded_mouth(asset)
    raw = json.loads(sidecar.read_text())
    with asset.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    if digest not in {raw.get(key) for key in ("source_sha256", "export_sha256")}:
        raise ValueError("气嘴锚点不对应这个 GLB。请选该资产的原始锚点记录。")
    position = tuple(float(value) for value in raw["anchor_m"])
    axis = raw["axis_into_neck"]
    if len(position) != 3 or not all(map(math.isfinite, position)) or axis not in AXES:
        raise ValueError("无法读取锚点位置或入颈方向。")
    return position, axis, AXES[axis]


def colored_actor(source, color):
    mapper = vtkPolyDataMapper()
    mapper.SetInputConnection(source.GetOutputPort())
    actor = vtkActor()
    actor.SetMapper(mapper)
    actor.GetProperty().SetColor(color)
    actor.GetProperty().SetAmbient(1.0)
    actor.GetProperty().SetDiffuse(0.0)
    return actor


def open_glb(window, asset):
    importer = vtkGLTFImporter()
    importer.SetFileName(str(asset))
    importer.SetRenderWindow(window)
    importer.SetCamera(-1)
    if not importer.Update():
        raise ValueError(f"无法读取该 {asset.suffix[1:].upper()}。")
    collection = importer.GetImportedActors()
    if not collection.GetNumberOfItems():
        raise ValueError(f"该 {asset.suffix[1:].upper()} 没有可显示的网格。")
    return importer, [collection.GetItemAsObject(i) for i in range(collection.GetNumberOfItems())]


class EGLSurface:
    def __init__(self):
        self.window = vtkEGLRenderWindow()
        self.window.SetOffScreenRendering(True)
        self.window.SetMultiSamples(0)
        self.renderer = vtkRenderer()
        self.renderer.SetBackground(0.14, 0.18, 0.23)
        self.window.AddRenderer(self.renderer)
        light = vtkLightKit()
        light.AddLightsToRenderer(self.renderer)
        self.image = vtkWindowToImageFilter()
        self.image.SetInput(self.window)
        self.image.ReadFrontBufferOff()
        self.image.ShouldRerenderOff()
        self.writer = vtkPNGWriter()
        self.writer.WriteToMemoryOn()
        self.writer.SetCompressionLevel(1)
        self.writer.SetInputConnection(self.image.GetOutputPort())

    def raster(self):
        self.window.Render()
        self.image.Modified()
        self.writer.Write()
        return base64.b64encode(memoryview(self.writer.GetResult())).decode("ascii")


class StaticScene(EGLSurface):
    def __init__(self, asset, sidecar):
        super().__init__()
        self.importer, _ = open_glb(self.window, asset)
        bounds = self.renderer.ComputeVisiblePropBounds()
        self.bounds = bounds
        self.span = tuple(bounds[i + 1] - bounds[i] for i in (0, 2, 4))
        self.center = tuple((bounds[i] + bounds[i + 1]) * 0.5 for i in (0, 2, 4))
        self.diagonal = math.hypot(*self.span)
        if not math.isfinite(self.diagonal) or self.diagonal <= 0:
            raise ValueError("无法从网格确定原始尺寸。")
        self.mouth_warning = None
        try:
            self.mouth = mouth_for_asset(asset, sidecar)
        except (OSError, KeyError, TypeError, ValueError, IndexError, struct.error) as error:
            self.mouth = None
            self.mouth_warning = str(error)
        self.markers = []
        self.dot = None
        if self.mouth:
            origin, _, direction = self.mouth
            self.dot = vtkSphereSource()
            self.dot.SetCenter(origin)
            self.dot.SetThetaResolution(16)
            self.dot.SetPhiResolution(16)
            self.markers.append(colored_actor(self.dot, (1.0, 0.62, 0.20)))
            line = vtkLineSource()
            line.SetPoint1(origin)
            line.SetPoint2(tuple(x + self.diagonal * 0.16 * d for x, d in zip(origin, direction)))
            shaft = colored_actor(line, (1.0, 0.62, 0.20))
            shaft.GetProperty().SetLineWidth(3.0)
            self.markers.append(shaft)
            overlay = vtkRenderer()
            self.window.SetNumberOfLayers(2)
            overlay.SetLayer(1)
            overlay.SetInteractive(False)
            overlay.SetActiveCamera(self.renderer.GetActiveCamera())
            self.window.AddRenderer(overlay)
            for actor in self.markers:
                overlay.AddActor(actor)

    def describe(self):
        return {"bounds_m": self.span, "mouth_m": self.mouth[0] if self.mouth else None,
                "mouth_axis": self.mouth[1] if self.mouth else None, "mouth_warning": self.mouth_warning}

    def frame(self, state, diagonal=None, focus=None):
        diagonal = self.diagonal if diagonal is None else diagonal
        focus = self.center if focus is None else focus
        width, height = state["view"]
        self.window.SetSize(width, height)
        yaw, pitch = map(math.radians, state["angles"])
        zoom = state["zoom"]
        for actor in self.markers:
            actor.SetVisibility(state["mark"])
        direction = (math.sin(yaw) * math.cos(pitch), math.sin(pitch), math.cos(yaw) * math.cos(pitch))
        camera = self.renderer.GetActiveCamera()
        camera.ParallelProjectionOn()
        camera.SetViewUp(0.0, 1.0, 0.0)
        camera.SetFocalPoint(focus)
        camera.SetPosition(tuple(x + diagonal * 2 * d for x, d in zip(focus, direction)))
        scale = diagonal * 0.57 / zoom * max(1.0, height / width)
        camera.SetParallelScale(scale)
        if self.dot is not None:
            # Same screen-sized dot for a readable annotation at any common metre scale.
            self.dot.SetRadius(9 * scale / height)
        self.renderer.ResetCameraClippingRange()
        return self.raster()


def paired_frames(source, reference, state):
    width, height = state["view"]
    pane_width = max(1, (width - 1) // 2)
    state = {**state, "view": [pane_width, height]}
    diagonal = max(source.diagonal, reference.diagonal)
    centers = [source.center, reference.center]
    if state.get("align") and source.mouth and reference.mouth:
        # Express both exact meshes relative to their mouth in the camera, not by editing mesh transforms.
        bounds = [tuple(v - scene.mouth[0][i // 2] for i, v in enumerate(scene.bounds))
                  for scene in (source, reference)]
        lower = [min(bounds[0][i], bounds[1][i]) for i in (0, 2, 4)]
        upper = [max(bounds[0][i], bounds[1][i]) for i in (1, 3, 5)]
        shared_center = tuple((a + b) / 2 for a, b in zip(lower, upper))
        diagonal = math.hypot(*(b - a for a, b in zip(lower, upper)))
        centers = [tuple(a + b for a, b in zip(scene.mouth[0], shared_center))
                   for scene in (source, reference)]
    return {"frame_png": source.frame(state, diagonal, centers[0]),
            "reference_png": reference.frame(state, diagonal, centers[1])}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("asset", type=Path)
    parser.add_argument("--mouth", type=Path)
    parser.add_argument("--reference", type=Path)
    parser.add_argument("--reference-mouth", type=Path)
    args = parser.parse_args()
    try:
        scene = StaticScene(args.asset, args.mouth)
        reference = None
        reference_warning = None
        if args.reference:
            try:
                reference = StaticScene(args.reference, args.reference_mouth)
            except (OSError, KeyError, TypeError, ValueError, RuntimeError) as error:
                reference_warning = str(error)
        emit(**scene.describe(), reference=reference.describe() if reference else None,
             reference_warning=reference_warning)
        for command in sys.stdin:
            try:
                state = json.loads(command)
                if reference is None:
                    emit(frame_png=scene.frame(state))
                else:
                    emit(**paired_frames(scene, reference, state))
            except (KeyError, TypeError, ValueError, RuntimeError) as error:
                emit(error=str(error))
    except (OSError, KeyError, TypeError, ValueError, RuntimeError) as error:
        emit(error=str(error))
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
