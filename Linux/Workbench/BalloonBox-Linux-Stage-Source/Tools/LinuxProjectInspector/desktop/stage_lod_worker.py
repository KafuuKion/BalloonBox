"""Make optional topology-preserving viewport meshes in session temp storage."""
import argparse
import json
import os
from pathlib import Path
import sys

from vtkmodules.vtkCommonCore import vtkVersion
from vtkmodules.vtkFiltersCore import vtkDecimatePro, vtkQuadricDecimation
from vtkmodules.vtkIOXML import vtkXMLPolyDataWriter

from stage_motion_cache import cached_motion, remember_motion, shareable_motion_source, working_set


def motion_geometry(actor, data):
    # Fast handle editing is opt-in. Keep existing proxies for texture/alpha
    # cases where the approximation could alter authored seam or coverage.
    if actor.HasTranslucentPolygonalGeometry() or actor.GetTexture() or data.GetPointData().GetTCoords():
        return None
    reducer = vtkQuadricDecimation()
    if not hasattr(reducer, "MapPointDataOn"):
        return None
    reducer.SetInputData(data)
    reducer.VolumePreservationOn()
    reducer.WeighBoundaryConstraintsByLengthOn()
    reducer.MapPointDataOn()
    # A percentage alone leaves dense opaque surfaces expensive to orbit.
    # Target a smaller drag mesh, but retain a proportional floor for very
    # dense parts. This never changes the original mapper used after release.
    dense_reduction = 1 - 18_000 / data.GetNumberOfPolys()
    reducer.SetTargetReduction(max(.94, min(.985, dense_reduction)))
    reducer.Update()
    reduced = reducer.GetOutput()
    if (not 0 < reduced.GetNumberOfPolys() < data.GetNumberOfPolys()
            or (data.GetPointData().GetNormals() and not reduced.GetPointData().GetNormals())):
        return None
    return reduced


def regular_geometry(data):
    decimate = vtkDecimatePro()
    decimate.SetInputData(data)
    decimate.PreserveTopologyOn()
    decimate.SplittingOff()
    decimate.BoundaryVertexDeletionOff()
    decimate.SetTargetReduction(.8)
    decimate.Update()
    return decimate.GetOutput()


def bake_geometry(instance, directory, profile="light"):
    files = []
    parts = instance.group.GetParts()
    collars = [actor for name, actor in instance.parts.items() if name in ("EditableRoll", "Roll_and_Entry")]
    for i in range(parts.GetNumberOfItems()):
        actor = parts.GetItemAsObject(i)
        data = actor.GetMapper().GetInput()
        output = None
        # Keep identified rolled mouths at their full original resolution.
        if actor not in collars and data.GetPolys().IsHomogeneous() == 3:
            reduced = motion_geometry(actor, data) if profile == "motion" else None
            if reduced is None:
                reduced = regular_geometry(data)
            if 0 < reduced.GetNumberOfPolys() < data.GetNumberOfPolys():
                path = directory / f"{instance.source_sha256}-{profile}-{i}.vtp"
                writer = vtkXMLPolyDataWriter()
                writer.SetFileName(str(path))
                writer.SetInputData(reduced)
                if writer.Write():
                    output = str(path)
        files.append(output)
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("profile", nargs="?", default="light", choices=("light", "motion"))
    parser.add_argument("--background", action="store_true")
    parser.add_argument("--cache", type=Path)
    args = parser.parse_args()
    if args.background:
        os.nice(8)
    from static_stage_renderer import StageSurface
    stage = StageSurface()
    result = {}
    # Bump the preparation revision if reduction or preserved roles change.
    job = json.load(sys.stdin)
    cache = (working_set(args.cache, f"motion-2-vtk-{vtkVersion.GetVTKVersion()}", set(job["sceneSources"]))
             if args.cache and args.profile == "motion" else None)
    for item in job["assets"]:
        key = item["sourceSHA256"]
        try:
            path = Path(item["asset"])
            identity = stage.asset_identity(path)
            if identity != key:
                raise ValueError("原模型已经变化，未使用旧代理。")
            entry = cache / identity if cache is not None and shareable_motion_source(path) else None
            reused = cached_motion(entry, args.directory, identity) if entry is not None else None
            if reused is not None:
                result[key] = reused
                continue
            source = stage.load_instance(path, key, fingerprint=identity)
            baked = bake_geometry(source, args.directory, args.profile)
            result[key] = remember_motion(entry, baked) if entry is not None else baked
        except (OSError, ValueError, RuntimeError):
            result[key] = []  # The original stays usable for this source.
    print(json.dumps(result))

if __name__ == "__main__":
    main()
