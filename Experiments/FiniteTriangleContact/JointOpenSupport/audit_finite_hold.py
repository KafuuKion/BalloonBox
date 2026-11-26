"""Independent facet clipping and finite contact-distance witnesses for the two held states."""
import json
from pathlib import Path
import sys

import numpy as np


def clip(polygon, half_size, skip_axis=None):
    for axis in range(3):
        if axis == skip_axis:
            continue
        for sign in (-1, 1):
            clipped = []
            for a, b in zip(polygon, polygon[1:] + polygon[:1]):
                da = sign * a[axis] - half_size[axis]
                db = sign * b[axis] - half_size[axis]
                if da <= 0:
                    clipped.append(a)
                if da * db < 0:
                    point = a + (da / (da - db)) * (b - a)
                    point[axis] = sign * half_size[axis]
                    clipped.append(point)
            polygon = clipped
            if not polygon:
                return []
    return polygon


def rotation(q):
    x, y, z, w = q
    return np.array([[1-2*(y*y+z*z), 2*(x*y-z*w), 2*(x*z+y*w)],
                     [2*(x*y+z*w), 1-2*(x*x+z*z), 2*(y*z-x*w)],
                     [2*(x*z-y*w), 2*(y*z+x*w), 1-2*(x*x+y*y)]])


def audit(points, faces, center, quaternion, half_size):
    triangles = ((points.astype("f8") - center) @ rotation(quaternion))[faces]
    lower, upper = triangles.min(axis=1), triangles.max(axis=1)
    candidates = np.flatnonzero(((lower <= half_size) & (upper >= -half_size)).all(axis=1))
    interior = []
    for i in candidates:
        poly = clip(list(triangles[i]), half_size)
        if poly and np.all(abs(np.mean(poly, axis=0)) < half_size):
            interior.append(int(i))

    # Points in the finite facet prism project onto the actual rectangle.
    # The search band only locates a witness; it does not affect the intersection test.
    scale = np.float32(abs(points).max() + abs(center).max())
    band = np.spacing(scale)
    near = np.flatnonzero(((lower <= half_size + band) & (upper >= -half_size - band)).all(axis=1))
    nearest = None
    for i in near:
        for axis in range(3):
            poly = clip(list(triangles[i]), half_size, skip_axis=axis)
            for vertex in poly:
                gap = abs(abs(vertex[axis]) - half_size[axis])
                if nearest is None or gap < nearest[0]:
                    nearest = (float(gap), int(i), axis)
    return {"interiorFaceCount": len(interior), "interiorFaces": interior,
            "finiteFaceDistanceUpperBoundMetres": None if nearest is None else nearest[0],
            "witnessDonutFace": None if nearest is None else nearest[1]}


def main(folder):
    rest = np.fromfile(folder/"points.bin", "<f4").reshape(-1, 3)
    faces = np.fromfile(folder/"faces.bin", "<u4").reshape(-1, 3)
    fixture = Path(__file__).resolve().parent
    pad = json.loads((fixture/"pad-mesh.json").read_text())
    half_size = np.asarray(pad["positions"], dtype="f4").max(axis=0).astype("f8")
    from reconstruct_hold_geometry import reconstructed_positions
    old = json.loads((fixture/"held-state.json").read_text())
    result = []
    for phase in (5, 9):
        state = json.loads((folder/f"hold-{phase}.json").read_text())
        edits = np.array(state["positions"])
        actual = rest.copy()
        actual[edits[:, 0].astype(int)] = edits[:, 1:]
        _, baseline = reconstructed_positions(rest.astype("f8"), old[phase],
                                               0.75 * float(np.float32(min(pad["size"]))))
        report = {"phase": phase}
        for name, points in (("before", baseline.astype("f4")), ("after", actual)):
            report[name] = [audit(points, faces, np.array(c), q, half_size)
                            for c, q in zip(state["padCenters"], state["padRotations"])]
        assert all(p["interiorFaceCount"] for p in report["before"])
        assert all(p["interiorFaceCount"] == 0 and p["finiteFaceDistanceUpperBoundMetres"] is not None
                   for p in report["after"])
        result.append(report)
    (folder/"finite-audit.json").write_text(json.dumps(result, indent=2)+"\n")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
