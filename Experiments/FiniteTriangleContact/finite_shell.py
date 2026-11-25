"""One-sided contact between a closed elastic shell and a finite rigid triangle."""

import json
import time

import numpy as np


def sphere(level):
    phi = (1 + np.sqrt(5)) / 2
    points = [
        (-1, phi, 0), (1, phi, 0), (-1, -phi, 0), (1, -phi, 0),
        (0, -1, phi), (0, 1, phi), (0, -1, -phi), (0, 1, -phi),
        (phi, 0, -1), (phi, 0, 1), (-phi, 0, -1), (-phi, 0, 1),
    ]
    points = [np.array(p) / np.linalg.norm(p) for p in points]
    faces = [
        (0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11),
        (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
        (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9),
        (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1),
    ]
    for _ in range(level):
        midpoints = {}

        def midpoint(i, j):
            edge = tuple(sorted((i, j)))
            if edge not in midpoints:
                point = points[i] + points[j]
                midpoints[edge] = len(points)
                points.append(point / np.linalg.norm(point))
            return midpoints[edge]

        refined = []
        for a, b, c in faces:
            d, e, f = midpoint(a, b), midpoint(b, c), midpoint(c, a)
            refined.extend(((a, d, f), (b, e, d), (c, f, e), (d, e, f)))
        faces = refined
    return np.array(points), np.array(faces)


def volume_gradient(points, faces):
    a, b, c = points[faces].transpose(1, 0, 2)
    cross = np.cross(b, c)
    volume = np.einsum("ij,ij->", a, cross) / 6
    gradient = np.zeros_like(points)
    for ids, component in zip(faces.T, (cross, np.cross(c, a), np.cross(a, b))):
        np.add.at(gradient, ids, component / 6)
    return volume, gradient


def signed_triangle_sides(yz, patch):
    side = np.roll(patch, -1, axis=0) - patch
    offset = yz[..., None, :] - patch
    return side[:, 0] * offset[..., 1] - side[:, 1] * offset[..., 0]


def clipped_weights(vertex_sides):
    """Barycentric vertices of the shell triangle clipped in the patch's yz prism."""
    polygon = list(np.eye(3))
    for side in vertex_sides.T:
        if not polygon:
            break
        new_polygon = []
        start = polygon[-1]
        start_distance = start @ side
        for end in polygon:
            end_distance = end @ side
            if (start_distance >= 0) != (end_distance >= 0):
                mix = start_distance / (start_distance - end_distance)
                new_polygon.append(start + mix * (end - start))
            if end_distance >= 0:
                new_polygon.append(end)
            start, start_distance = end, end_distance
        polygon = new_polygon
    return polygon


def contact(points, faces, movable, plane, patch):
    yz = points[:, 1:]
    dx = points[:, 0] - plane
    lower, upper = patch.min(axis=0), patch.max(axis=0)
    vertex_hits = (dx > 0) & np.all((yz >= lower) & (yz <= upper), axis=1)
    triangle_yz = yz[faces]
    # AABB selects candidates. Clipping finds the finite patch contact points.
    candidates = (
        (dx[faces].max(axis=1) > 0)
        & np.all(triangle_yz.max(axis=1) >= lower, axis=1)
        & np.all(triangle_yz.min(axis=1) <= upper, axis=1)
    )
    constraints = []
    max_before = 0.0
    for ids, sides in zip(faces[candidates], signed_triangle_sides(triangle_yz[candidates], patch)):
        for weights in clipped_weights(sides):
            depth = weights @ dx[ids]
            if depth > 0:
                constraints.append((depth, ids, weights))
                max_before = max(max_before, depth)
    moved = set()
    for _, ids, weights in sorted(constraints, key=lambda constraint: -constraint[0]):
        depth = weights @ (points[ids, 0] - plane)
        if depth > 1e-12:
            free_weights = weights * movable[ids]
            denominator = weights @ free_weights
            assert denominator > 0
            points[ids, 0] -= free_weights * depth / denominator
            moved.update(ids[free_weights > 0].tolist())
    max_after = max(
        (weights @ (points[ids, 0] - plane) for _, ids, weights in constraints),
        default=0.0,
    )
    return int(vertex_hits.sum()), len(moved), max_before, max(0.0, max_after)


def run(name, rest, faces, edges, chords, patch, chord_rate=32):
    dt, edge_rate, volume_rate, drag = 1 / 180, 160, 180, 5
    positions = rest.copy()
    velocity = np.zeros_like(rest)
    movable = rest[:, 0] > -0.70
    near = (rest[:, 0] > 0.75) & np.all(signed_triangle_sides(rest[:, 1:], patch) >= 0, axis=1)
    far = np.abs(rest[:, 0]) <= 0.30
    # Springs across adjacent faces resist folding while leaving the shell flexible.
    i, j = np.vstack((edges, chords)).T
    stiffness = np.r_[np.full(len(edges), edge_rate), np.full(len(chords), chord_rate)]
    rest_lengths = np.linalg.norm(rest[j] - rest[i], axis=1)
    v0, _ = volume_gradient(rest, faces)
    push_frames, hold_frames, retract_frames, settle_frames = 144, 90, 81, 1080
    end_hold = push_frames + hold_frames - 1
    end_retract = end_hold + retract_frames
    planes = np.r_[np.linspace(1.16, .72, push_frames), np.full(hold_frames, .72),
                   np.linspace(.72, 1.16, retract_frames), np.full(settle_frames, 1.16)]
    if name == "no_contact":
        planes[:] = 1.16
    metrics = dict(
        active_contact_frames=0, aabb_vertex_candidate_frames=0,
        aabb_only_candidate_frames=0, peak_aabb_vertex_candidates=0,
        peak_contact_corrected_vertices=0, peak_pre_solve_overlap=0.0,
        peak_post_solve_overlap=0.0, max_volume_change_pct=0.0,
    )
    for frame, plane in enumerate(planes):
        volume, gradient = volume_gradient(positions, faces)
        delta = positions[j] - positions[i]
        lengths = np.linalg.norm(delta, axis=1)
        spring = delta * (stiffness * (lengths - rest_lengths) / lengths)[:, None]
        force = volume_rate * (v0 - volume) * gradient
        np.add.at(force, i, spring)
        np.add.at(force, j, -spring)
        velocity = (velocity + dt * force) * np.exp(-drag * dt)
        predicted = positions + dt * velocity * movable[:, None]
        count, moved, before, after = contact(predicted, faces, movable, plane, patch)
        velocity = (predicted - positions) / dt
        positions = predicted
        metrics["aabb_vertex_candidate_frames"] += count > 0
        metrics["aabb_only_candidate_frames"] += count > 0 and moved == 0
        metrics["active_contact_frames"] += moved > 0
        metrics["peak_aabb_vertex_candidates"] = max(metrics["peak_aabb_vertex_candidates"], count)
        metrics["peak_contact_corrected_vertices"] = max(metrics["peak_contact_corrected_vertices"], moved)
        metrics["peak_pre_solve_overlap"] = max(metrics["peak_pre_solve_overlap"], before)
        metrics["peak_post_solve_overlap"] = max(metrics["peak_post_solve_overlap"], after)
        metrics["max_volume_change_pct"] = max(metrics["max_volume_change_pct"], abs(volume/v0 - 1) * 100)
        if frame == end_hold:
            displacement = np.linalg.norm(positions - rest, axis=1)
            metrics["hold_near_rms"] = float(np.sqrt(np.mean(displacement[near] ** 2))) if near.any() else None
            metrics["hold_far_rms"] = float(np.sqrt(np.mean(displacement[far] ** 2)))
            metrics["hold_all_rms"] = float(np.sqrt(np.mean(displacement ** 2)))
            metrics["hold_max_displacement"] = float(displacement.max())
        if frame == end_retract + 360:
            metrics["all_rms_after_2s_settle"] = float(np.sqrt(np.mean(np.sum((positions - rest) ** 2, axis=1))))
    metrics["final_all_rms"] = float(np.sqrt(np.mean(np.sum((positions - rest) ** 2, axis=1))))
    metrics["final_volume_change_pct"] = float((volume_gradient(positions, faces)[0] / v0 - 1) * 100)
    metrics["near_vertices"] = int(near.sum())
    metrics["far_vertices"] = int(far.sum())
    metrics["fixed_vertices"] = int((~movable).sum())
    metrics["steps"] = len(planes)
    metrics["settle_seconds"] = settle_frames * dt
    return metrics


def main():
    started = time.perf_counter()
    rest, faces = sphere(level=2)
    hinges = {}
    for a, b, c in faces:
        for start, end, opposite in ((a, b, c), (b, c, a), (c, a, b)):
            hinges.setdefault(tuple(sorted((start, end))), []).append(opposite)
    assert all(len(opposites) == 2 for opposites in hinges.values())
    # A consistent outward orientation gives the volume gradient its pressure sign.
    assert np.all(np.einsum("ij,ij->i", rest[faces[:, 0]],
                            np.cross(rest[faces[:, 1]], rest[faces[:, 2]])) > 0)
    edges = np.array(list(hinges.keys()))
    chords = np.array(list(hinges.values()))
    assert len(rest) - len(edges) + len(faces) == 2
    patch = np.array([[-.52, .49], [.49, -.52], [.68, .68]])
    gap_patch = patch + .59
    # A crossing shell face can contact the patch with no moving vertices inside its AABB.
    crossing = np.array([[.10, -2, 0], [.10, 2, 0], [.10, 0, 2]])
    fixture_patch = np.array([[-.5, -.1], [.5, -.1], [0, .5]])
    aabb, moved, before, after = contact(crossing, np.array([[0, 1, 2]]), np.ones(3), 0, fixture_patch)
    assert aabb == 0 and moved == 3 and abs(before - .10) < 1e-12 and after < 1e-12
    no_contact = run("no_contact", rest, faces, edges, chords, patch)
    gap = run("gap", rest, faces, edges, chords, gap_patch)
    push = run("push", rest, faces, edges, chords, patch)
    edge_only = run("push", rest, faces, edges, chords, patch, chord_rate=0)
    assert no_contact["active_contact_frames"] == 0 and no_contact["final_all_rms"] < 1e-10
    assert gap["aabb_only_candidate_frames"] > 0 and gap["active_contact_frames"] == 0
    assert gap["final_all_rms"] < 1e-10
    assert push["active_contact_frames"] > 0 and push["peak_post_solve_overlap"] < 1e-10
    assert push["hold_near_rms"] > 3 * push["hold_far_rms"]
    assert push["final_all_rms"] < 0.1 * push["hold_all_rms"]
    print(json.dumps(dict(
        vertices=len(rest), faces=len(faces), edges=len(edges), chord_springs=len(chords),
        patch_yz=patch.tolist(), gap_patch_yz=gap_patch.tolist(),
        crossing_fixture=dict(aabb_vertices=aabb, corrected_vertices=moved,
                              pre_solve_overlap=before, post_solve_overlap=after),
        no_contact=no_contact, gap=gap, push=push, push_without_chord_springs=edge_only,
        wall_seconds=time.perf_counter() - started,
    ), indent=2))


if __name__ == "__main__":
    main()
