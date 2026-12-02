"""Optional static containment by actual closed surfaces, not gas or contact physics."""
from itertools import combinations

import numpy as np
from vtkmodules.util.numpy_support import numpy_to_vtk, vtk_to_numpy
from vtkmodules.vtkCommonCore import vtkPoints
from vtkmodules.vtkCommonDataModel import vtkPolyData
from vtkmodules.vtkFiltersCore import vtkCleanPolyData, vtkPolyDataConnectivityFilter
from vtkmodules.vtkFiltersModeling import vtkSelectEnclosedPoints

from stage_intersections import boxes_overlap, relative_matrix


def closed_boundary(mesh):
    # UV/material seams can duplicate identical positions. Weld only equal
    # coordinates; do not fill real holes or alter any original surface.
    clean = vtkCleanPolyData()
    clean.SetTolerance(0)
    clean.ConvertPolysToLinesOff()
    clean.ConvertLinesToPointsOff()
    clean.SetInputData(mesh)
    clean.Update()
    boundary = clean.GetOutput()
    if (boundary.GetNumberOfPolys() != mesh.GetNumberOfPolys()
            or not vtkSelectEnclosedPoints.IsSurfaceClosed(boundary)):
        return None
    connected = vtkPolyDataConnectivityFilter()
    connected.SetInputData(boundary)
    connected.SetExtractionModeToAllRegions()
    connected.Update()
    regions = connected.GetNumberOfExtractedRegions()
    if regions < 2:
        return boundary if regions else None
    # A disconnected source such as the two pads can still describe actual
    # closed solids. Prove the components disjoint before passing their union
    # to the same triangle parity test. Nested or potentially intersecting
    # shells aren't silently reinterpreted as a union.
    connected.ColorRegionsOn()
    connected.Update()
    colored = connected.GetOutput()
    points = vtk_to_numpy(colored.GetPoints().GetData())
    region_ids = vtk_to_numpy(colored.GetPointData().GetArray("RegionId"))
    low, high = np.full((regions, 3), np.inf), np.full((regions, 3), -np.inf)
    np.minimum.at(low, region_ids, points)
    np.maximum.at(high, region_ids, points)
    boxes = np.stack((low, high), axis=2).reshape(regions, 6)
    return None if any(boxes_overlap(a, b) for a, b in combinations(boxes, 2)) else boundary


def relation(child, outer, index, boundaries):
    inner_mesh = index.source(child).mesh
    outer_mesh = index.source(outer).mesh
    coords = vtk_to_numpy(inner_mesh.GetPoints().GetData())
    vertices = vtk_to_numpy(inner_mesh.GetPolys().GetConnectivityArray())
    used = coords[np.unique(vertices)]  # Ignore unreferenced source vertices.
    pose = relative_matrix(child.group.GetMatrix(), outer.group.GetMatrix())
    matrix = np.asarray(pose.GetData()).reshape(4, 4)
    local = used @ matrix[:3, :3].T + matrix[:3, 3]
    bounds = np.asarray(outer_mesh.GetBounds()).reshape(3, 2)
    minima, maxima = local.min(axis=0), local.max(axis=0)
    if np.any(minima < bounds[:, 0]) or np.any(maxima > bounds[:, 1]):
        return "outside"  # Necessary bound only; never infers inside.
    if np.any(minima == bounds[:, 0]) or np.any(maxima == bounds[:, 1]):
        return "unknown"  # No strict containment proved at a supporting plane.
    if outer.mouth is not None:
        # The material can be watertight while the gas path is open. An
        # authored mouth role is not an authored sealed chamber.
        return "open"
    identity = index.shape_key(outer)
    if identity not in boundaries:
        boundaries[identity] = closed_boundary(outer_mesh)
    boundary = boundaries[identity]
    if boundary is None:
        return "unknown"
    points = vtkPoints()
    points.SetData(numpy_to_vtk(local, deep=True))
    targets = vtkPolyData()
    targets.SetPoints(points)
    query = vtkSelectEnclosedPoints()
    query.SetTolerance(0)
    query.SetInputData(targets)
    query.SetSurfaceData(boundary)
    query.Update()
    mask = query.GetOutput().GetPointData().GetArray("SelectedPoints")
    if mask is None:
        return "unknown"
    inside = vtk_to_numpy(mask)
    if inside.all():
        return "inside"
    return "unknown" if inside.any() else "outside"


def enclosure_report(index, instances):
    hits, crossings, touches, enclosures, unresolved, open_mouth = set(), [], [], [], [], []
    boundaries = {}
    for a, b, relation_result in index.inspect_pairs(instances):
        if relation_result == "touch":
            touches.append([a, b])
            continue  # Opposite sides of a true supporting plane cannot enclose.
        if relation_result == "crossing":
            hits.update((a, b))
            crossings.append([a, b])
            continue
        directions = [(child, outer, relation(instances[child], instances[outer], index, boundaries))
                      for child, outer in ((a, b), (b, a))]
        contained = [(child, outer) for child, outer, state in directions if state == "inside"]
        if len(contained) == 1:
            child, outer = contained[0]
            enclosures.append({"inside": child, "outer": outer})
        elif contained or any(state in ("unknown", "open") for _, _, state in directions):
            unresolved.append([a, b])
            if any(state == "open" for _, _, state in directions):
                open_mouth.append([a, b])
    return {"hits": sorted(hits), "crossings": crossings, "touches": touches, "enclosures": enclosures,
            "unresolved": unresolved, "openMouth": open_mouth}
