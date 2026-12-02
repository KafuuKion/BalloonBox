"""Static triangle-surface intersections for the native VTK stage."""
from itertools import combinations
import json
import math
from pathlib import Path
import sys

import numpy as np
from vtkmodules.util.numpy_support import numpy_to_vtk, numpy_to_vtkIdTypeArray, vtk_to_numpy
from vtkmodules.vtkCommonCore import vtkIdList, vtkPoints
from vtkmodules.vtkCommonDataModel import vtkCellArray, vtkPolyData, vtkStaticCellLocator
from vtkmodules.vtkCommonMath import vtkMatrix4x4
from vtkmodules.vtkCommonTransforms import vtkTransform
from vtkmodules.vtkFiltersCore import vtkAppendPolyData, vtkTriangleFilter
from vtkmodules.vtkFiltersGeneral import vtkTransformPolyDataFilter
from vtkmodules.vtkFiltersModeling import vtkCollisionDetectionFilter


def surface_mesh(group):
    meshes = []
    parts = group.GetParts()
    for i in range(parts.GetNumberOfItems()):
        actor = parts.GetItemAsObject(i)
        data = actor.GetMapper().GetInput()
        if not isinstance(data, vtkPolyData) or not (data.GetNumberOfPolys() or data.GetNumberOfStrips()):
            continue
        # Keep only geometry, not rendering arrays, materials or textures.
        mesh = vtkPolyData()
        mesh.CopyStructure(data)
        if mesh.GetPolys().IsHomogeneous() != 3 or mesh.GetNumberOfStrips() or mesh.GetNumberOfVerts() or mesh.GetNumberOfLines():
            triangles = vtkTriangleFilter()
            triangles.SetInputData(mesh)
            triangles.PassVertsOff()
            triangles.PassLinesOff()
            triangles.Update()
            mesh = triangles.GetOutput()
        if not actor.GetMatrix().IsIdentity():
            transform = vtkTransform()
            transform.SetMatrix(actor.GetMatrix())
            local = vtkTransformPolyDataFilter()
            local.SetTransform(transform)
            local.SetInputData(mesh)
            local.Update()
            mesh = local.GetOutput()
        meshes.append(mesh)
    if len(meshes) < 2:
        return meshes[0] if meshes else vtkPolyData()
    combined = vtkAppendPolyData()
    for mesh in meshes:
        combined.AddInputData(mesh)
    combined.Update()
    return combined.GetOutput()


def boxes_overlap(a, b):
    return all(a[i] <= b[i + 1] and b[i] <= a[i + 1] for i in (0, 2, 4))


def shares_separating_plane(a, b):
    # After the exact source triangles hit, coincident outside support
    # planes prove contact only: everything is on opposite sides. Equality
    # here is geometric, not a distance tolerance for actual overlap.
    return any(a[i + 1] == b[i] or b[i + 1] == a[i] for i in (0, 2, 4))


def relative_matrix(source, target):
    relative = vtkMatrix4x4()
    vtkMatrix4x4.Invert(target, relative)
    vtkMatrix4x4.Multiply4x4(relative, source, relative)
    return relative


def local_bounds(bounds, source, target):
    relative = relative_matrix(source, target)
    corners = (relative.MultiplyPoint((x, y, z, 1))[:3]
               for x in bounds[:2] for y in bounds[2:4] for z in bounds[4:])
    axes = list(zip(*corners))
    magnitude = max(abs(value) for value in (*bounds, *source.GetData(), *target.GetData()))
    rounding = 8 * math.ulp(magnitude)  # Only a conservative box, not a contact tolerance.
    return tuple(edge for axis in axes for edge in (min(axis) - rounding, max(axis) + rounding))


class IndexedSurface:
    def __init__(self, mesh):
        self.mesh = mesh
        self.locator = None

    def nearby(self, bounds):
        mesh_bounds = self.mesh.GetBounds()
        if not boxes_overlap(mesh_bounds, bounds):
            return None
        if all(bounds[i] <= mesh_bounds[i] and bounds[i+1] >= mesh_bounds[i+1] for i in (0, 2, 4)):
            return self.mesh  # No part of the original surface could be excluded.
        if self.locator is None:
            self.locator = vtkStaticCellLocator()
            self.locator.SetDataSet(self.mesh)
            self.locator.BuildLocator()
        ids = vtkIdList()
        self.locator.FindCellsWithinBounds(bounds, ids)
        count = ids.GetNumberOfIds()
        if not count:
            return None
        if count == self.mesh.GetNumberOfPolys():
            return self.mesh
        # Retain the exact original vertices and triangles from the locator's
        # conservative candidates, changing only the local vertex numbering.
        cells = vtk_to_numpy(self.mesh.GetPolys().GetConnectivityArray()).reshape(-1, 3)
        selected = cells[np.fromiter((ids.GetId(i) for i in range(count)), np.int64, count)].ravel()
        vertices, compact = np.unique(selected, return_inverse=True)
        points = vtkPoints()
        points.SetData(numpy_to_vtk(vtk_to_numpy(self.mesh.GetPoints().GetData())[vertices], deep=True))
        polygons = vtkCellArray()
        offsets = np.arange(0, 3 * (count + 1), 3, dtype=np.int64)
        polygons.SetData(numpy_to_vtkIdTypeArray(offsets, deep=True),
                         numpy_to_vtkIdTypeArray(compact.astype(np.int64, copy=False), deep=True))
        patch = vtkPolyData()
        patch.SetPoints(points)
        patch.SetPolys(polygons)
        return patch


class SurfaceIntersections:
    def __init__(self):
        self.filter = vtkCollisionDetectionFilter()
        self.filter.SetCollisionModeToFirstContact()
        self.filter.SetBoxTolerance(0)
        self.filter.SetCellTolerance(0)
        self.sources = {}
        self.previous_auto_pairs = {}

    @staticmethod
    def shape_key(item):
        if pose := item.portable_pose:
            return item.source_sha256, json.dumps(pose, sort_keys=True, separators=(",", ":"))
        if item.avatar is not None and item.avatar.applied:
            return item.source_sha256, tuple(sorted(item.avatar.applied.items()))
        return item.source_sha256

    def source(self, item):
        key = self.shape_key(item)
        if key not in self.sources:
            mesh = surface_mesh(item.group)
            if item.avatar is not None and mesh.GetPoints() is not None:
                # Live facial morphs update vertex arrays in place. A second
                # instance may still use the index for the older expression.
                points = vtkPoints()
                points.DeepCopy(mesh.GetPoints())
                mesh.SetPoints(points)
            self.sources[key] = IndexedSurface(mesh)
        return self.sources[key]

    def inspect_pairs(self, instances, focus=None, reusable=()):
        self.contact_points = {}
        previous, self.previous_auto_pairs = self.previous_auto_pairs, {}
        bounds = {key: item.group.GetBounds() for key, item in instances.items()}
        shapes = {key: self.shape_key(instances[key]) for key in reusable}
        for a, b in combinations(instances, 2):
            if focus is not None and a not in focus and b not in focus:
                continue
            if not boxes_overlap(bounds[a], bounds[b]):
                continue
            items = instances[a], instances[b]
            poses = tuple(item.group.GetMatrix() for item in items)
            revision = None
            if focus is not None and a in reusable and b in reusable:
                # Keep only the preceding automatic query, and only for
                # verified self-contained sources at these exact matrices.
                revision = (a, b, *((shapes[key], tuple(pose.GetData()))
                                    for key, pose in zip((a, b), poses)))
                if revision in previous:
                    relation, point = self.previous_auto_pairs[revision] = previous[revision]
                    if point is not None:
                        self.contact_points[a, b] = point
                    yield a, b, relation
                    continue
            pair = [(self.source(item), pose) for item, pose in zip(items, poses)]
            (small, small_pose), (large, large_pose) = sorted(pair, key=lambda p: p[0].mesh.GetNumberOfPolys())
            if not small.mesh.GetNumberOfPolys():
                continue
            local = local_bounds(small.mesh.GetBounds(), small_pose, large_pose)
            nearby = large.nearby(local)
            if nearby is None:
                yield a, b, None
                continue
            self.filter.SetInputData(0, small.mesh)
            self.filter.SetInputData(1, nearby)
            self.filter.SetMatrix(0, small_pose)
            self.filter.SetMatrix(1, large_pose)
            self.filter.Update()
            relation = point = None
            if self.filter.GetNumberOfContacts():
                relation = "touch" if shares_separating_plane(bounds[a], bounds[b]) else "crossing"
                # VTK already emits the first tested triangle intersection
                # in world coordinates. No second traversal or new tolerance.
                contacts = self.filter.GetContactsOutput()
                if contacts.GetNumberOfPoints():
                    point = self.contact_points[a, b] = contacts.GetPoint(0)
            if revision is not None:
                self.previous_auto_pairs[revision] = relation, point
            yield a, b, relation


class ProjectSurfaces:
    def __init__(self, *, retain=False):
        # Even when retained, this native geometry belongs to the independent
        # checker, never to a thread of the interactive renderer.
        from static_stage_renderer import StageSurface
        self.stage = StageSurface()
        self.check = SurfaceIntersections()
        self.packaged = {} if retain else None

    def inspect(self, request, *, enclosure=False):
        if isinstance(request, dict):
            records = request["objects"]
            focus = set(keys) if (keys := request.get("focus")) is not None else None
            enclosure = request.get("enclosure", enclosure)
        else:
            records, focus = request, None
        previous, instances, skipped = self.stage.instances, {}, []
        self.stage.instances = instances
        packaged = {}
        reusable = set()
        for record in records:
            key, path = record["id"], Path(record["asset"])
            try:
                digest = self.stage.asset_identity(path)
                expected = record.get("sourceSHA256")
                if expected and digest != expected:
                    raise ValueError("原件指纹已变化")
                source = (path, digest)
                if self.packaged is not None and source not in packaged:
                    portable = self.packaged.get(source)
                    if portable is None:
                        from stage_portable import check_self_contained
                        try:
                            check_self_contained(path)
                        except (OSError, ValueError, RuntimeError, ImportError):
                            portable = False  # Fall back to fresh originals for linked packages.
                        else:
                            portable = True
                    packaged[source] = portable
                item = previous.get(key)
                pose = record.get("portablePose")
                if (not packaged.get(source) or item is None or item.path != path
                        or item.source_sha256 != digest or item.portable_pose != pose):
                    item = self.stage.load_instance(path, expected, fingerprint=digest, pose=pose)
                if item.avatar is not None:
                    item.avatar.apply(record.get("expressionWeights", {}))
            except (ValueError, OSError, RuntimeError):
                skipped.append(path.name)
                continue
            item.group.SetPosition(record["translationM"])
            item.group.SetOrientation(record["rotationDegrees"])
            item.group.SetScale(*(record.get("uniformScale", 1.0),) * 3)
            instances[key] = item
            if packaged.get(source):
                reusable.add(key)

        if self.packaged is not None:
            self.packaged = packaged
        active = {self.check.shape_key(instances[key]) for key in reusable}
        self.check.sources = {key: index for key, index in self.check.sources.items() if key in active}
        if enclosure:
            from stage_enclosure import enclosure_report
            result = enclosure_report(self.check, instances)
        else:
            crossings, touches = [], []
            for a, b, relation in self.check.inspect_pairs(instances, focus, reusable):
                if relation == "crossing":
                    crossings.append([a, b])
                elif relation == "touch":
                    touches.append([a, b])
            result = {"hits": sorted({key for pair in crossings for key in pair}),
                      "crossings": crossings, "touches": touches}
        located = set(result["hits"])
        located.update(key for pair in result["touches"] for key in pair)
        located.update(key for pair in result.get("unresolved", ()) for key in pair)
        located.update(key for pair in result.get("enclosures", ()) for key in pair.values())
        result["contactPoints"] = [{"ids": keys, "worldM": point} for keys, point in self.check.contact_points.items()]
        bounds = {key: list(instances[key].group.GetBounds()) for key in located}
        return {**result, "bounds": bounds, "skipped": skipped}


def main():
    stream = "--stream" in sys.argv[1:]
    state = ProjectSurfaces(retain=stream)
    if stream:
        for line in sys.stdin:
            print(json.dumps(state.inspect(json.loads(line))), flush=True)
    else:
        print(json.dumps(state.inspect(json.load(sys.stdin), enclosure="--enclosure" in sys.argv[1:])))


if __name__ == "__main__":
    main()
