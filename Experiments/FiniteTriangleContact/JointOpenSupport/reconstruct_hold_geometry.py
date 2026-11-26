"""Reconstruct the two saved terminal membrane surfaces without time-stepping."""
import argparse
import hashlib
import json
from pathlib import Path

import numpy as np


def fingerprint(path):
    return {"path": str(path), "sha256": hashlib.file_digest(path.open("rb"), "sha256").hexdigest()}


def pad_pose(centers, index):
    scene_origin = np.array([0, 1.15, 0], dtype=np.float32)
    origin = (np.array(centers[index], dtype=np.float32) + scene_origin).astype(float) - scene_origin
    # Reproduce the Float32 angle and quaternion calculation before using Double
    # for the normalized rotation. NumPy and simd are allowed to round trig
    # differently. The measured crossing margins are much larger than this.
    angle = np.float32(index * 100) * (np.float32(np.pi) / np.float32(180))
    sine = float(np.sin(angle * np.float32(0.5)))
    cosine = float(np.cos(angle * np.float32(0.5)))
    norm_squared = sine * sine + cosine * cosine
    c = (cosine * cosine - sine * sine) / norm_squared
    s = (2 * sine * cosine) / norm_squared
    return origin, np.array([[c, 0, s], [0, 1, 0], [-s, 0, c]])


def reconstructed_positions(points, saved, radius):
    axes = np.array(saved["normals"])
    anchors = np.array(saved["anchors"])
    amplitudes = np.array(saved["localDisplacement"])
    offsets = (points[None] - anchors[:, None]) / radius
    weights = np.maximum(0, 1 - np.sum(offsets ** 2, axis=2)) ** 2
    demands = amplitudes[:, None] * weights
    a, b = demands
    n1, n2 = axes / np.linalg.norm(axes, axis=1)[:, None]
    projection = n1 @ n2
    cross = np.cross(n1, n2)
    sine = np.linalg.norm(cross)
    tangent = np.cross(cross / sine, n1)
    roundoff = 8 * np.spacing(1.0) * np.maximum(a, b)
    solo_first = a[:, None] * n1
    solo_second = b[:, None] * n2
    both = solo_first + ((b - projection * a) / sine)[:, None] * tangent
    displacement = np.where(
        (a * projection + roundoff >= b)[:, None],
        solo_first,
        np.where((b * projection + roundoff >= a)[:, None], solo_second, both),
    )
    local = (points[None] + demands[:, :, None] * axes[:, None]).astype(np.float32)
    combined = (points + displacement).astype(np.float32)
    return local.astype(float), combined.astype(float)


def unit_normal(triangle):
    cross = np.cross(triangle[1] - triangle[0], triangle[2] - triangle[0])
    return cross / np.linalg.norm(cross)


def triangle_plane_section(triangle, signed_distances, axis):
    intersections = []
    for a, b in [(0, 1), (1, 2), (2, 0)]:
        da, db = signed_distances[[a, b]]
        if da * db < 0:
            point = triangle[a] + (da / (da - db)) * (triangle[b] - triangle[a])
            intersections.append((float(point @ axis), point))
    return sorted(intersections, key=lambda pair: pair[0])


def oriented_edge_distances(point, triangle, normal):
    distance = []
    for a, b in [(0, 1), (1, 2), (2, 0)]:
        edge = triangle[b] - triangle[a]
        distance.append(np.cross(edge, point - triangle[a]) @ normal / np.linalg.norm(edge))
    return np.array(distance)


def measure_crossing(membrane, pad, threshold):
    pad_normal = unit_normal(pad)
    membrane_normal = unit_normal(membrane)
    membrane_distances = (membrane - pad[0]) @ pad_normal
    pad_distances = (pad - membrane[0]) @ membrane_normal
    assert min(membrane_distances) < -threshold < threshold < max(membrane_distances)
    assert min(pad_distances) < -threshold < threshold < max(pad_distances)
    axis = np.cross(pad_normal, membrane_normal)
    axis /= np.linalg.norm(axis)
    membrane_section = triangle_plane_section(membrane, membrane_distances, axis)
    pad_section = triangle_plane_section(pad, pad_distances, axis)
    start = max(membrane_section[0], pad_section[0], key=lambda pair: pair[0])
    end = min(membrane_section[1], pad_section[1], key=lambda pair: pair[0])
    length = end[0] - start[0]
    assert length > threshold
    midpoint = (start[1] + end[1]) / 2
    return {
        "membraneVertexDistancesToOrientedPadPlaneMicrometres": (membrane_distances * 1e6).tolist(),
        "padVertexDistancesToOrientedMembranePlaneMicrometres": (pad_distances * 1e6).tolist(),
        "intersectionLengthMicrometres": length * 1e6,
        "intersectionLengthAbovePlacementToleranceMicrometres": (length - threshold) * 1e6,
        "intersectionMidpointInPadLocalMetres": midpoint.tolist(),
        "midpointDistancesToMembraneTriangleEdgesMicrometres": (
            oriented_edge_distances(midpoint, membrane, membrane_normal) * 1e6
        ).tolist(),
        "midpointDistancesToPadTriangleEdgesMicrometres": (
            oriented_edge_distances(midpoint, pad, pad_normal) * 1e6
        ).tolist(),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--points", type=Path, required=True)
    parser.add_argument("--faces", type=Path, required=True)
    parser.add_argument("--state", type=Path, required=True)
    parser.add_argument("--route", type=Path, required=True)
    parser.add_argument("--pad", type=Path, required=True)
    parser.add_argument("--receipt", type=Path, required=True)
    args = parser.parse_args()

    points = np.fromfile(args.points, dtype="<f4").reshape(-1, 3).astype(float)
    faces = np.fromfile(args.faces, dtype="<u4").reshape(-1, 3)
    states = json.loads(args.state.read_text())
    routes = json.loads(args.route.read_text())
    pad = json.loads(args.pad.read_text())
    receipt = json.loads(args.receipt.read_text())
    pad_points = np.array(pad["positions"], dtype=np.float32).astype(float)
    pad_faces = np.array(pad["indices"]).reshape(-1, 3)
    bounds = pad_points.max(axis=0)
    radius = 0.75 * float(np.float32(min(pad["size"])))
    selected = [(648081, 0, "vertex", 252238), (401502, 11, "centroid", 401502)]
    results = []
    for phase, order in [(5, "positive first"), (9, "oblique first")]:
        state = states[phase]
        actual = receipt[phase]
        assert state["phase"] == actual["phase"] == phase
        assert np.allclose(state["localDisplacement"], actual["localDisplacement"], rtol=0, atol=1e-19)
        solo, combined = reconstructed_positions(points, state, radius)
        displaced = (combined != points).any(axis=1)
        assert int(displaced.sum()) == actual["combined"]
        assert int(displaced[faces].any(axis=1).sum()) == actual["affectedTrianglesChecked"]
        assert ((solo != points).any(axis=2).sum(axis=1)).tolist() == actual["publishedLocal"]
        assert routes[phase]["holdSteps"] == actual["longestConsecutiveHeldStepsWithBothWitnesses"]
        tools = []
        for index, (source_face, pad_face, sample_type, sample_id) in enumerate(selected):
            origin, rotation = pad_pose(routes[phase]["centers"], index)
            translated = (combined - origin) @ rotation
            scale = max(np.abs(origin).max(), np.abs(points[faces]).max(),
                        np.abs(pad_points).max(), np.abs(combined - points).max())
            threshold = 8 * float(np.spacing(np.float32(scale)))
            membrane = translated[faces[source_face]]
            pad_triangle = pad_points[pad_faces[pad_face]]
            sample = translated[sample_id] if sample_type == "vertex" else membrane.mean(axis=0)
            clearances = bounds - np.abs(sample)
            assert clearances.min() > threshold
            tools.append({
                "pad": ["PositiveZ", "Oblique"][index],
                "donutFaceZeroBased": source_face,
                "donutVertexIndicesZeroBased": faces[source_face].tolist(),
                "padTriangleZeroBased": pad_face,
                "padVertexIndicesZeroBased": pad_faces[pad_face].tolist(),
                "padOriginInDonutLocalMetres": origin.tolist(),
                "padRotationMatrix": rotation.tolist(),
                "placementToleranceMicrometres": threshold * 1e6,
                "productionProjectedContactDepthMicrometres": actual["toolContactDepthMetres"][index] * 1e6,
                "productionPlacementGateBlocks": actual["placementGateBlocksPad"][index],
                "strictlyInsideSample": {
                    "type": sample_type,
                    "sourceIndex": sample_id,
                    "padLocalMetres": sample.tolist(),
                    "nearestWallSignedDistanceMicrometres": -clearances.min() * 1e6,
                    "unsignedClearanceToClosestWallAlongEachAxisMicrometres": (clearances * 1e6).tolist(),
                    "clearanceAbovePlacementToleranceMicrometres": (clearances.min() - threshold) * 1e6,
                },
                **measure_crossing(membrane, pad_triangle, threshold),
            })
        results.append({
            "phaseZeroBased": phase, "loadingOrder": order, "heldSteps": routes[phase]["holdSteps"],
            "perPadEditedVertices": actual["publishedLocal"], "combinedEditedVertices": actual["combined"],
            "affectedFaces": actual["affectedTrianglesChecked"],
            "maximumLocalConstraintDeficitMicrometres": actual["maxDeficitMetres"] * 1e6,
            "tools": tools,
        })
    print(json.dumps({
        "sourceCommit": "8333b8b",
        "method": "Reconstruct only the two terminal geometries from recorded anchors, axes and "
        "displacements and the original Float32 mesh. Promote calculations to Float64 and round "
        "published positions to Float32. Measure finite triangle overlap and strict inside-box "
        "clearance independently of the production contact query.",
        "scope": "The two terminal hold frames at identical pad poses reached in opposite orders, "
        "without replaying the time steps. The two crossings are independent witnesses and "
        "do not identify the first branch or face pair the production placement gate returned.",
        "precision": "The pad rotation reconstructs a Float32 quaternion with NumPy sine and cosine. "
        "Its final low bits may differ from Swift simd. The reciprocal plane signs and lengths "
        "comfortably exceed the precision-scaled placement threshold in both frames.",
        "inputs": {key: fingerprint(path) for key, path in vars(args).items()},
        "holdFrames": results,
    }, indent=2))


if __name__ == "__main__":
    main()
