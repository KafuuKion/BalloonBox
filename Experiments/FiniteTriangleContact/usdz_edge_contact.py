"""Bounded two-face contact probe using a TallPad mesh read from built USDZ."""

import argparse
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import sys
import time

import numpy as np


THRESHOLD = 1e-10
RADIUS_METERS = 0.24
sys.dont_write_bytecode = True


def load_shell(path):
    spec = importlib.util.spec_from_file_location("finite_shell", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def pack_and_flatten(source, output):
    output.mkdir(parents=True, exist_ok=True)
    archive = output / "ContactPads.usdz"
    flattened = output / "ContactPads.flattened.usda"
    for path in (archive, flattened):
        if path.exists():
            raise ValueError(f"Use a fresh output directory: {path} exists")
    commands = [
        ["/usr/bin/usdzip", "--arkitAsset", str(source), archive.name],
        ["/usr/bin/usdcat", "--flatten", archive.name, "-o", flattened.name],
    ]
    timings = []
    for command in commands:
        start = time.perf_counter()
        subprocess.run(command, cwd=output, check=True)
        timings.append(time.perf_counter() - start)
    return flattened.read_text(), archive, flattened, commands, timings


def get_field(block, name, left, right):
    pattern = rf"^\s*[^=\n]*\b{re.escape(name)}\s*=\s*{re.escape(left)}(.*?){re.escape(right)}"
    match = re.search(pattern, block, re.MULTILINE | re.DOTALL)
    if match is None:
        raise ValueError(f"Missing fixture field {name}")
    return match[1]


def tall_pad(usd):
    # This parser expects the fixture's simple prims and rejects a different transform stack.
    mesh = re.search(r'def Mesh "TallPad"\s*\{([^{}]*)\}', usd)
    parent = re.search(r'def Xform "ContactPads"\s*\{\s*def Mesh "TallPad"', usd)
    assert mesh and parent and re.search(r'metersPerUnit\s*=\s*1\b', usd)
    assert re.search(r'upAxis\s*=\s*"Y"', usd)
    assert usd.count("xformOpOrder = ") == 2 and 'orientation = "leftHanded"' not in usd
    block = mesh[1]
    assert re.findall(r'"([^"]+)"', get_field(block, "xformOpOrder", "[", "]")) == [
        "xformOp:translate", "xformOp:scale",
    ]

    def numbers(value, dtype=float):
        return np.fromstring(re.sub(r"[(),\s]+", " ", value).strip(), sep=" ", dtype=dtype)

    local = numbers(get_field(block, "points", "[", "]")).reshape(-1, 3)
    counts = numbers(get_field(block, "faceVertexCounts", "[", "]"), int)
    indices = numbers(get_field(block, "faceVertexIndices", "[", "]"), int)
    translation = numbers(get_field(block, "xformOp:translate", "(", ")"))
    scale = numbers(get_field(block, "xformOp:scale", "(", ")"))
    assert len(local) == 8 and np.array_equal(counts, np.full(6, 4)) and len(indices) == counts.sum()
    assert np.all((indices >= 0) & (indices < len(local))) and np.all(scale > 0)
    faces = indices.reshape(-1, 4)
    world = local * scale + translation
    normals = np.cross(world[faces[:, 1]] - world[faces[:, 0]], world[faces[:, 2]] - world[faces[:, 0]])
    normals /= np.linalg.norm(normals, axis=1)[:, None]
    side = int(np.argmax(normals[:, 0]))
    top = int(np.argmax(normals[:, 1]))
    selected = [side, top]
    assert np.allclose(normals[selected], [[1, 0, 0], [0, 1, 0]])
    edge = np.intersect1d(faces[top], faces[side])
    assert len(edge) == 2
    origin = world[edge].mean(axis=0)
    points = (world - origin) / RADIUS_METERS
    triangles = []
    for face in selected:
        indices = faces[face]
        for part, ids in enumerate((indices[[0, 1, 2]], indices[[0, 2, 3]])):
            tri = points[ids]
            n = normals[face]
            u = tri[1] - tri[0]
            u /= np.linalg.norm(u)
            v = np.cross(n, u)
            uv = np.array([u, v]).T
            triangles.append(dict(
                face=face, part=part, ids=ids, points=tri, n=n, uv=uv, patch=tri @ uv,
                plane=float(tri[0] @ n), thickness=float(np.ptp(points @ n)),
                other_normal=normals[top if face == side else side],
            ))
    geometry = dict(prim="/ContactPads/TallPad", point_count=len(points), polygon_count=len(faces),
                    translation=translation.tolist(), scale=scale.tolist(), radius_m=RADIUS_METERS,
                    world_aabb_m=[world.min(axis=0).tolist(), world.max(axis=0).tolist()],
                    edge_vertex_ids=edge.tolist(), edge_world_m=world[edge].tolist(),
                    tested_faces=[dict(index=f, vertex_ids=faces[f].tolist(), normal=normals[f].tolist())
                                  for f in selected],
                    tested_triangles=[dict(face=t["face"], part=t["part"], vertex_ids=t["ids"].tolist())
                                      for t in triangles])
    return points, triangles, geometry


def sweep_contacts(start, end, triangles, shell):
    """First entering hit per point and all incident triangles within tie tolerance."""
    times = np.full((len(start), len(triangles)), np.inf)
    for index, tri in enumerate(triangles):
        normal = tri["n"]
        before = start @ normal - tri["plane"]
        after = end @ normal - tri["plane"]
        moving = np.flatnonzero((before >= -THRESHOLD) & (after < -THRESHOLD))
        fraction = np.maximum(0, before[moving] / (before[moving] - after[moving]))
        crossing = start[moving] + fraction[:, None] * (end[moving] - start[moving])
        side = shell.signed_triangle_sides(crossing @ tri["uv"], tri["patch"])
        inside = np.all(side >= -THRESHOLD, axis=1)
        times[moving[inside], index] = fraction[inside]
    first = times.min(axis=1)
    hit = np.isfinite(first)
    tied = np.zeros_like(times, dtype=bool)
    tied[hit] = times[hit] - first[hit, None] <= THRESHOLD
    return first, tied


def swept_endpoints(start, end, triangles, shell):
    """Preserve tangential remainder and retest, at most once per distinct face normal."""
    target = end.copy()
    current = start.copy()
    normals = np.array([tri["n"] for tri in triangles])
    all_hits = np.zeros((len(start), len(triangles)), dtype=bool)
    used_passes = 0
    for _ in range(2):
        first, tied = sweep_contacts(current, target, triangles, shell)
        hit = tied.any(axis=1)
        if not hit.any():
            break
        used_passes += 1
        all_hits |= tied
        crossing = current[hit] + first[hit, None] * (target[hit] - current[hit])
        remaining = target[hit] - crossing
        for index, normal in enumerate(normals):
            inward = np.minimum(remaining @ normal, 0) * tied[hit, index]
            remaining -= inward[:, None] * normal
        current[hit] = crossing
        target[hit] = crossing + remaining
    return target, all_hits, used_passes


def collect_constraints(points, faces, triangles, shell):
    constraints = []
    for tri in triangles:
        dist = points @ tri["n"] - tri["plane"]
        uv = (points @ tri["uv"])[faces]
        lower, upper = tri["patch"].min(axis=0), tri["patch"].max(axis=0)
        candidates = ((dist[faces].min(axis=1) < 0)
                      & np.all(uv.max(axis=1) >= lower, axis=1)
                      & np.all(uv.min(axis=1) <= upper, axis=1))
        face_ids = faces[candidates]
        # Each face owns the part of the interior closest to its plane.
        inside = np.dstack((
            shell.signed_triangle_sides(uv[candidates], tri["patch"]),
            dist[face_ids] - (points @ tri["other_normal"])[face_ids],
            dist[face_ids] + tri["thickness"],
        ))
        for ids, boundaries in zip(face_ids, inside):
            for weights in shell.clipped_weights(boundaries):
                depth = -weights @ dist[ids]
                if depth > 0:
                    constraints.append((depth, ids, weights, tri))
    return constraints


def correct_faces(predicted, faces, movable, triangles, shell):
    constraints = collect_constraints(predicted, faces, triangles, shell)
    largest = max((c[0] for c in constraints), default=0.0)
    used_faces = set()
    for _, ids, weights, tri in sorted(constraints, key=lambda item: -item[0]):
        normal = tri["n"]
        depth = tri["plane"] - (weights @ predicted[ids]) @ normal
        if depth > THRESHOLD:
            free = weights * movable[ids]
            denominator = weights @ free
            if denominator > THRESHOLD:
                predicted[ids] += (free * depth / denominator)[:, None] * normal
                used_faces.add(tri["face"])
    remaining = collect_constraints(predicted, faces, triangles, shell) if constraints else ()
    residual = max((c[0] for c in remaining), default=0.0)
    return largest, residual, used_faces


def hit_report(starts, ends, triangles, shell):
    fractions, tied = sweep_contacts(starts, ends, triangles, shell)
    corrected, _, passes = swept_endpoints(starts, ends, triangles, shell)
    return [dict(fraction=float(fraction) if np.isfinite(fraction) else None,
                 triangles=[dict(face=t["face"], part=t["part"], normal=t["n"].tolist())
                            for t, hit in zip(triangles, mask) if hit],
                 corrected=stop.tolist(), bound_passes=passes)
            for fraction, mask, stop in zip(fractions, tied, corrected)]


def edge_checks(points, triangles, geometry, shell):
    edge_z = points[geometry["edge_vertex_ids"], 2]
    offsets = [-.06, -1e-5, -1e-7, 0, 1e-7, 1e-5, .06]
    rays = [(d, z) for z in [edge_z.min() + 1e-6, -.31, .17, edge_z.max() - 1e-6]
            for d in offsets]
    start = np.array([[.90 + delta, .90 - delta, z] for delta, z in rays])
    end = start - [1.8, 1.8, 0]
    results = hit_report(start, end, triangles, shell)
    side, top = geometry["tested_faces"]
    for (delta, z), result in zip(rays, results):
        expected = {side["index"]} if delta > 0 else {top["index"]} if delta < 0 else {
            side["index"], top["index"],
        }
        assert {t["face"] for t in result["triangles"]} == expected, (delta, z, result)
        assert abs(result["fraction"] - (.90 + abs(delta)) / 1.8) < THRESHOLD
        for hit in result["triangles"]:
            assert abs(np.dot(result["corrected"], hit["normal"])) < THRESHOLD

    first = triangles[0]
    diagonal = (first["points"][0] + first["points"][2]) * .5
    across = first["points"][1] - diagonal
    across /= np.linalg.norm(across)
    samples = diagonal + np.array([1e-5, 0, -1e-5])[:, None] * across
    diagonal_results = hit_report(samples + [0.4, 0, 0], samples - [0.4, 0, 0], triangles, shell)
    assert [{t["part"] for t in hit["triangles"]} for hit in diagonal_results] == [{0}, {0, 1}, {1}]
    assert all(t["face"] == side["index"] for hit in diagonal_results for t in hit["triangles"])

    miss_z = edge_z.max() + .01
    miss = hit_report(np.array([[1., -1., miss_z]]), np.array([[-3., -1., miss_z]]),
                      triangles, shell)[0]
    assert miss["fraction"] is None and miss["corrected"] == [-3., -1., miss_z]
    return dict(edge_ray_count=len(rays), edge_offsets_r=offsets,
                edge_rays=[dict(offset_r=d, z_r=z, **r) for (d, z), r in zip(rays, results)],
                diagonal=diagonal_results, miss_z_r=miss_z, miss=miss)


def fast_shell(rest, faces, points, triangles, shell):
    start = rest + [1.30, -1., 0.]
    end = rest + [-3.05, -1., 0.]
    assert start[:, 0].min() > points[:, 0].max()
    assert end[:, 0].max() < points[:, 0].min()
    assert not collect_constraints(start, faces, triangles, shell)
    assert not collect_constraints(end, faces, triangles, shell)
    fractions, tied = sweep_contacts(start, end, triangles, shell)
    rescued, hits, passes = swept_endpoints(start, end, triangles, shell)
    cases = np.flatnonzero(hits.any(axis=1))
    assert len(cases) > len(start) / 2 and passes <= 2
    assert np.min(rescued[cases, 0]) >= -THRESHOLD
    pre, residual, _ = correct_faces(rescued, faces, np.ones(len(rest)), triangles, shell)
    assert residual < 1e-8
    first = cases[np.argmin(fractions[cases])]
    stopped = start + fractions[first] * (end - start)
    stopped_overlap = max((c[0] for c in collect_constraints(stopped, faces, triangles, shell)), default=0.)
    original_volume, _ = shell.volume_gradient(start, faces)
    retained_volume, _ = shell.volume_gradient(stopped, faces)
    clamped_volume, _ = shell.volume_gradient(rescued, faces)
    assert stopped_overlap < THRESHOLD and abs(retained_volume / original_volume - 1) < THRESHOLD
    miss = [0, 0, points[:, 2].max() + 1.01]
    missed, miss_hits, _ = swept_endpoints(start + miss, end + miss, triangles, shell)
    assert not miss_hits.any() and np.array_equal(missed, end + miss)
    return dict(vertices=len(rest), detected_vertices=len(cases), movement_r=4.35,
                endpoint_start_min_x_r=float(start[:, 0].min()),
                endpoint_end_max_x_r=float(end[:, 0].max()),
                solid_min_x_r=float(points[:, 0].min()), endpoint_overlap_r=0.,
                earliest_vertex=int(first), earliest_t=float(fractions[first]),
                earliest_face_ids=sorted({t["face"] for t, hit in zip(triangles, tied[first]) if hit}),
                sweep_passes=passes, after_sweep_face_penetration_r=pre,
                after_face_cleanup_penetration_r=residual,
                per_vertex_stop_volume_ratio=clamped_volume / original_volume,
                shared_stop_volume_ratio=retained_volume / original_volume,
                shared_stop_penetration_r=stopped_overlap, shared_stop_movement_r=4.35 * fractions[first],
                lateral_miss_vertex_hits=int(miss_hits.any(axis=1).sum()))


def deform_shell(rest, faces, triangles, shell, lateral_offset=0.):
    dt = 1 / 180
    hinges = {}
    for a, b, c in faces:
        for i, j, opposite in ((a, b, c), (b, c, a), (c, a, b)):
            hinges.setdefault(tuple(sorted((i, j))), []).append(opposite)
    assert all(len(adjacent) == 2 for adjacent in hinges.values())
    edges, chords = np.array(list(hinges)), np.array(list(hinges.values()))
    i, j = np.vstack((edges, chords)).T
    stiffness = np.r_[np.full(len(edges), 160), np.full(len(chords), 32)]
    rest_lengths = np.linalg.norm(rest[j] - rest[i], axis=1)
    original_volume, _ = shell.volume_gradient(rest, faces)
    movable = (rest[:, 0] + rest[:, 1]) / np.sqrt(2) < .70
    paths = [
        ("approach", 120, 1.25, .85, -45., -45.),
        ("hold_side", 70, .85, .85, -45., -45.),
        ("edge", 310, .85, .85, -45., 135.),
        ("hold_top", 70, .85, .85, 135., 135.),
        ("release", 100, .85, 1.25, 135., 135.),
        ("settle", 1440, 1.25, 1.25, 135., 135.),
    ]

    def center(radius, degrees):
        if degrees < 0:
            return np.array([radius, degrees / 45 * .85, lateral_offset])
        if degrees > 90:
            return np.array([(90 - degrees) / 45 * .85, radius, lateral_offset])
        angle = np.deg2rad(degrees)
        return np.array([radius * np.cos(angle), radius * np.sin(angle), lateral_offset])

    old_center = center(1.25, -45.)
    positions = rest + old_center
    velocity = np.zeros_like(rest)
    phase_metrics = {}
    frame_count = 0
    maximum_volume_percent = 0.0
    for name, frames, r0, r1, degrees0, degrees1 in paths:
        per_face = {}
        max_before = max_after = max_swept_passes = 0
        active_count = swept_count = dual_count = 0
        for radius, degrees in zip(np.linspace(r0, r1, frames), np.linspace(degrees0, degrees1, frames)):
            driven = center(radius, degrees)
            volume, gradient = shell.volume_gradient(positions, faces)
            maximum_volume_percent = max(maximum_volume_percent, abs(volume / original_volume - 1) * 100)
            delta = positions[j] - positions[i]
            lengths = np.linalg.norm(delta, axis=1)
            springs = delta * (stiffness * (lengths - rest_lengths) / lengths)[:, None]
            force = 180 * (original_volume - volume) * gradient
            np.add.at(force, i, springs)
            np.add.at(force, j, -springs)
            velocity = (velocity + dt * force) * np.exp(-5 * dt)
            # Advect the shell with the kinematic driver. Elastic velocity is driver-relative.
            driver_shift = driven - old_center
            trial = positions + driver_shift + velocity * dt
            trial[~movable] = rest[~movable] + driven
            predicted, sweep_hits, sweep_passes = swept_endpoints(positions, trial, triangles, shell)
            assert not sweep_hits[~movable].any()
            before, after, corrected_faces = correct_faces(predicted, faces, movable, triangles, shell)
            used_faces = corrected_faces | {t["face"] for t, hit in zip(triangles, sweep_hits.any(axis=0)) if hit}
            for face in used_faces:
                per_face[face] = per_face.get(face, 0) + 1
            active_count += bool(used_faces)
            swept_count += sweep_passes > 0
            dual_count += len(used_faces) > 1
            max_swept_passes = max(max_swept_passes, sweep_passes)
            max_before, max_after = max(max_before, before), max(max_after, after)
            velocity = (predicted - positions - driver_shift) / dt
            positions = predicted
            old_center = driven
            frame_count += 1
        displacement = np.linalg.norm(positions - rest - driven, axis=1)
        surface_angle = np.deg2rad(np.clip(degrees, 0., 90.))
        normal_dot = rest[:, :2] @ np.array([np.cos(surface_angle), np.sin(surface_angle)])
        near = normal_dot < -.65
        equator = (abs(normal_dot) <= .30) & movable
        phase_metrics[name] = dict(frames=frames, face_contact_frames=per_face,
                                   active_frames=active_count, swept_frames=swept_count,
                                   both_faces_frames=dual_count, max_swept_passes=max_swept_passes,
                                   pre_cleanup_penetration_r=max_before, residual_penetration_r=max_after,
                                   endpoint_rms_r=float(np.sqrt(np.mean(displacement ** 2))),
                                   endpoint_maximum_r=float(displacement.max()),
                                   endpoint_near_rms_r=float(np.sqrt(np.mean(displacement[near] ** 2))),
                                   endpoint_equator_rms_r=float(np.sqrt(np.mean(displacement[equator] ** 2))))
    return dict(dt=dt, frames=frame_count, pinned_vertices=int((~movable).sum()),
                shell_vertices=len(rest), shell_faces=len(faces), shell_edges=len(edges),
                max_volume_change_pct=maximum_volume_percent, phase=phase_metrics)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--usd-source", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--shell-source", type=Path, default=Path(__file__).with_name("finite_shell.py"))
    args = parser.parse_args()
    started = time.perf_counter()
    text, archive, flattened, usd_commands, usd_seconds = pack_and_flatten(
        args.usd_source.resolve(strict=True), args.output_dir.resolve(),
    )
    shell = load_shell(args.shell_source.resolve(strict=True))
    points, triangles, geometry = tall_pad(text)
    numerical_start = time.perf_counter()
    rest, faces = shell.sphere(2)
    checks = edge_checks(points, triangles, geometry, shell)
    fast = fast_shell(rest, faces, points, triangles, shell)
    deformation = deform_shell(rest, faces, triangles, shell)
    control = deform_shell(rest, faces, triangles, shell, lateral_offset=4.)
    phase = deformation["phase"]
    assert set(phase["approach"]["face_contact_frames"]) == {geometry["tested_faces"][0]["index"]}
    assert phase["edge"]["both_faces_frames"] > 0 and phase["edge"]["swept_frames"] > 0
    assert phase["hold_top"]["endpoint_rms_r"] > .10
    assert phase["settle"]["endpoint_rms_r"] < .25 * phase["hold_top"]["endpoint_rms_r"]
    assert max(p["residual_penetration_r"] for p in phase.values()) < 1e-8
    max_control_rms = max(p["endpoint_rms_r"] for p in control["phase"].values())
    control_active = sum(p["active_frames"] for p in control["phase"].values())
    assert max_control_rms < 1e-8 and control_active == 0
    print(json.dumps(dict(
        archive=str(archive), flattened=str(flattened), commands=usd_commands,
        geometry=geometry, edge_checks=checks, fast_shell=fast, deformable=deformation,
        deformable_lateral_control=dict(offset_r=4., active_frames=control_active,
                                       max_phase_endpoint_rms_r=max_control_rms),
        timing_seconds=dict(usdzip=usd_seconds[0], usdcat=usd_seconds[1],
                            numerical=time.perf_counter() - numerical_start,
                            total=time.perf_counter() - started),
    ), indent=2))


if __name__ == "__main__":
    main()
