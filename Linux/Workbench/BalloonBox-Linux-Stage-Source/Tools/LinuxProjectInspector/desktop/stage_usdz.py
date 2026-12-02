"""Use the composed static polygon meshes of a USDZ as a stage asset."""
import math
from pathlib import Path

import numpy as np
from pxr import Ar, Gf, Tf, Usd, UsdGeom, UsdShade
from vtkmodules.util.numpy_support import numpy_to_vtk, numpy_to_vtkIdTypeArray
from vtkmodules.vtkCommonCore import vtkPoints
from vtkmodules.vtkCommonDataModel import vtkCellArray, vtkPolyData
from vtkmodules.vtkRenderingCore import vtkActor, vtkPolyDataMapper, vtkRenderer

from static_usdz import S as NOTES_A_SOURCE, StaticUsdScene, matrix4


def open_usdz(path, identity):
    if identity == NOTES_A_SOURCE:
        return StaticUsdScene(path, balloon_only=True)
    try:
        return StaticUsdAsset(path)
    except Tf.ErrorException as error:
        raise ValueError("OpenUSD 无法打开此 USDZ") from error


def uses_packaged_layers(stage, path):
    # A matching USDZ hash only proves the composed mesh when no used layer
    # lives outside the package. Unresolved composition also takes the existing
    # importer so adding a missing dependency does not reuse an incomplete mesh.
    if stage.GetCompositionErrors():
        return False
    package = Path(path).resolve()
    session = stage.GetSessionLayer()
    for layer in stage.GetUsedLayers():
        if layer == session:
            continue
        resolved = layer.realPath
        if Ar.IsPackageRelativePath(resolved):
            resolved, _ = Ar.SplitPackageRelativePathOuter(resolved)
        if not resolved or Path(resolved).resolve() != package:
            return False
    return True


def constant_primvar(prim, key, fallback):
    value = UsdGeom.PrimvarsAPI(prim).FindPrimvarWithInheritance(key)
    if not value or not value.HasValue():
        return fallback
    values = value.ComputeFlattened()
    if value.GetInterpolation() != UsdGeom.Tokens.constant or values is None or len(values) != 1:
        raise ValueError(f"{prim.GetName()} 的 {key} 不是当前支持的常量")
    return values[0]


def surface(prim):
    bound, _ = UsdShade.MaterialBindingAPI(prim).ComputeBoundMaterial()
    if not bound:
        return {"actual_binding": None,
                "actual_diffuse": list(constant_primvar(prim, "displayColor", (.18, .18, .18))),
                "opacity": float(constant_primvar(prim, "displayOpacity", 1)),
                "metallic": 0., "roughness": .5}
    shader, _, _ = bound.ComputeSurfaceSource()
    if not shader or shader.GetIdAttr().Get() != "UsdPreviewSurface":
        raise ValueError(f"{bound.GetPrim().GetName()} 不是受支持的静态 UsdPreviewSurface")
    if any(item.HasConnectedSource() for item in shader.GetInputs()):
        raise ValueError(f"{bound.GetPrim().GetName()} 使用当前不支持的纹理或材质节点")

    def authored(key, fallback):
        item = shader.GetInput(key)
        value = item.Get() if item else None
        return fallback if value is None else value

    if authored("opacityThreshold", 0) or authored("useSpecularWorkflow", 0):
        raise ValueError(f"{bound.GetPrim().GetName()} 使用当前不支持的裁切或镜面材质设置")
    return {"actual_binding": str(bound.GetPath()),
            "actual_diffuse": list(authored("diffuseColor", (.18, .18, .18))),
            "opacity": float(authored("opacity", 1)),
            "metallic": float(authored("metallic", 0)),
            "roughness": float(authored("roughness", .5))}


def authored_mouth(prim, cache, units):
    if prim.GetName() != "MouthAnchor" or not prim.IsA(UsdGeom.Xform):
        return None
    tag = prim.GetAttribute("balloonbox:intoBodyDirection")
    direction = tag.Get() if tag else None
    if not isinstance(direction, (Gf.Vec3d, Gf.Vec3f, Gf.Vec3h)):
        return None
    transform = cache.GetLocalToWorldTransform(prim) * units
    point = tuple(transform.Transform(Gf.Vec3d(0)))
    axis = tuple(transform.TransformDir(Gf.Vec3d(*direction)))
    length = math.hypot(*axis)
    if not length or not math.isfinite(length) or not all(map(math.isfinite, point)):
        return None
    return point, "USD authored", tuple(value / length for value in axis)


def material_sections(mesh, face_count, faces):
    prim = mesh.GetPrim()
    bindings = UsdShade.MaterialBindingAPI(prim)
    subsets = bindings.GetMaterialBindSubsets()
    if not subsets:
        return [(prim, faces)]
    if bindings.GetMaterialBindSubsetsFamilyType() not in (UsdGeom.Tokens.nonOverlapping, UsdGeom.Tokens.partition):
        raise ValueError(f"{prim.GetName()} 的面材质分区未声明互不重叠")
    valid, reason = UsdGeom.Subset.ValidateFamily(
        mesh, UsdGeom.Tokens.face, UsdShade.Tokens.materialBind)
    if not valid:
        raise ValueError(f"{prim.GetName()} 的面材质分区不完整或重叠：{reason}")

    visible = np.zeros(face_count, dtype=bool)
    visible[faces] = True
    sections = []
    for subset in subsets:
        indices = np.asarray(subset.GetIndicesAttr().Get(), dtype=np.int64)
        selected = indices[visible[indices]]
        if selected.size:
            sections.append((subset.GetPrim(), selected))
        visible[indices] = False
    remaining = np.flatnonzero(visible)
    if remaining.size:
        sections.append((prim, remaining))
    return sections


def section_polygons(counts, offsets, connectivity, faces, left):
    widths = counts[faces]
    if len(widths) and widths.min() == widths.max():
        length = widths[0]
        indices = connectivity[offsets[faces, None] + np.arange(length)]
        if left:
            indices = indices[:, ::-1]
        return length * np.arange(len(faces) + 1, dtype=np.int64), indices.ravel()
    polygons = [connectivity[offsets[i]:offsets[i+1]][::-1 if left else 1] for i in faces]
    return np.r_[0, np.cumsum(widths, dtype=np.int64)], (
        np.concatenate(polygons) if polygons else np.array([], dtype=np.int64))


class StaticUsdAsset:
    def __init__(self, path):
        stage = Usd.Stage.Open(str(path))
        if not stage:
            raise ValueError("无法读取 USDZ 场景")
        metres_per_unit = UsdGeom.GetStageMetersPerUnit(stage)
        if not math.isfinite(metres_per_unit) or metres_per_unit <= 0:
            raise ValueError("USDZ 没有有效的长度单位")
        units = Gf.Matrix4d(1).SetScale(metres_per_unit)
        if UsdGeom.GetStageUpAxis(stage) == UsdGeom.Tokens.z:
            units *= Gf.Matrix4d(1).SetRotate(Gf.Rotation(Gf.Vec3d(1, 0, 0), -90))
        cache = UsdGeom.XformCache()
        self.renderer = vtkRenderer()
        self.actors, self.materials, self.mouth = {}, {}, None
        mouths = []
        for prim in Usd.PrimRange.Stage(stage, Usd.TraverseInstanceProxies()):
            if (mouth := authored_mouth(prim, cache, units)) is not None:
                mouths.append(mouth)
            if not (prim.IsA(UsdGeom.Gprim) or prim.IsA(UsdGeom.PointInstancer)):
                continue
            drawable = UsdGeom.Imageable(prim)
            if (drawable.ComputeVisibility() == UsdGeom.Tokens.invisible
                    or drawable.ComputePurpose() not in (UsdGeom.Tokens.default_, UsdGeom.Tokens.render)):
                continue
            if not prim.IsA(UsdGeom.Mesh):
                raise ValueError(f"{prim.GetName()} 不是静态多边形网格；请先转为网格")
            world = cache.GetLocalToWorldTransform(prim) * units
            self.add_mesh(UsdGeom.Mesh(prim), matrix4(np.asarray(world)))
        if not self.actors:
            raise ValueError("USDZ 没有可显示的静态多边形网格")
        if len(mouths) == 1:
            self.mouth = mouths[0]
        self.reusable_mesh = uses_packaged_layers(stage, path)

    def add_mesh(self, mesh, matrix):
        prim = mesh.GetPrim()
        name = prim.GetName()
        if mesh.GetSubdivisionSchemeAttr().Get() != UsdGeom.Tokens.none:
            raise ValueError(f"{name} 使用未展开的曲面细分；请先转为多边形网格")
        coords = mesh.GetPointsAttr().Get()
        counts, indices = mesh.GetFaceVertexCountsAttr().Get(), mesh.GetFaceVertexIndicesAttr().Get()
        if not (coords and counts and indices):
            raise ValueError(f"{name} 没有静态默认网格")
        if min(counts) < 3 or not UsdGeom.Mesh.ValidateTopology(indices, counts, len(coords))[0]:
            raise ValueError(f"{name} 的多边形数据不完整")
        normals = mesh.GetNormalsAttr().Get()
        if normals and mesh.GetNormalsInterpolation() not in (UsdGeom.Tokens.vertex, UsdGeom.Tokens.varying):
            raise ValueError(f"{name} 使用当前不支持的逐角或逐面法线")
        if normals and len(normals) != len(coords):
            raise ValueError(f"{name} 的顶点法线与顶点数量不符")
        coords = np.asarray(coords)
        normals = np.asarray(normals) if normals else None
        counts = np.asarray(counts, dtype=np.int64)
        offsets = np.r_[0, np.cumsum(counts, dtype=np.int64)]
        connectivity = np.asarray(indices, dtype=np.int64)
        left = mesh.GetOrientationAttr().Get() == UsdGeom.Tokens.leftHanded
        faces = np.arange(len(counts), dtype=np.int64)
        holes = mesh.GetHoleIndicesAttr().Get()
        if holes:
            faces = np.setdiff1d(faces, np.asarray(holes, dtype=np.int64))
        for section, selected in material_sections(mesh, len(counts), faces):
            if not selected.size:
                continue
            if section == prim and len(selected) == len(counts) and not left:
                self.add_part(section, mesh, matrix, coords, normals, offsets, connectivity)
                continue
            start, vertices = section_polygons(counts, offsets, connectivity, selected, left)
            if section == prim and len(selected) == len(faces):
                self.add_part(section, mesh, matrix, coords, normals, start, vertices)
                continue
            # Do not give VTK the entire mesh's point bounds for a small
            # material section. Keep authored positions, normals and winding.
            used = np.zeros(len(coords), dtype=bool)
            used[vertices] = True
            local = np.cumsum(used, dtype=np.int64) - 1
            self.add_part(section, mesh, matrix, coords[used], normals[used] if normals is not None else None,
                          start, local[vertices])

    def add_part(self, section, mesh, matrix, coords, normals, offsets, connectivity):
        points = vtkPoints()
        points.SetData(numpy_to_vtk(coords, deep=True))
        cells = vtkCellArray()
        cells.SetData(numpy_to_vtkIdTypeArray(offsets, deep=True), numpy_to_vtkIdTypeArray(connectivity, deep=True))
        data = vtkPolyData()
        data.SetPoints(points)
        data.SetPolys(cells)
        if normals is not None:
            data.GetPointData().SetNormals(numpy_to_vtk(normals, deep=True))
        mapper = vtkPolyDataMapper()
        mapper.SetInputData(data)
        mapper.ScalarVisibilityOff()
        actor = vtkActor()
        actor.SetMapper(mapper)
        actor.SetUserMatrix(matrix)
        authored = surface(section)
        prop = actor.GetProperty()
        prop.SetInterpolationToPBR()
        prop.SetColor(*authored["actual_diffuse"])
        prop.SetMetallic(authored["metallic"])
        prop.SetRoughness(authored["roughness"])
        prop.SetOpacity(authored["opacity"])
        prop.SetBackfaceCulling(not mesh.GetDoubleSidedAttr().Get())
        key = str(section.GetPath())
        self.renderer.AddActor(actor)
        self.actors[key] = {"actor": actor, "data": data, "name": section.GetName()}
        self.materials[key] = authored
