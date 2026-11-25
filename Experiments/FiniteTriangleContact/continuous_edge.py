"""Find and resolve a transient rotating edge hit inside one free-flight step."""

import argparse
from dataclasses import dataclass
import json
from pathlib import Path

import numpy as np

from rotating_remainder import (
    ElasticMembrane, MembraneState, MovingPad, PadPose, advance_motion, edge_face_hit, shell,
)
from usdz_edge_contact import correct_faces, pack_and_flatten, sweep_contacts, swept_endpoints, tall_pad


@dataclass(frozen=True)
class EdgeWitness:
    fraction: float
    face: int
    point: np.ndarray

    def report(self):
        return dict(fraction=self.fraction, face=self.face, point_r=self.point.tolist())


@dataclass(frozen=True)
class EdgeSearch:
    first: EdgeWitness | None
    sample: EdgeWitness | None
    earliest_possible: float | None
    intervals: int

    def report(self):
        return dict(first=self.first.report() if self.first else None,
                    sample=self.sample.report() if self.sample else None,
                    earliest_possible_fraction=self.earliest_possible, intervals=self.intervals)


def overlapping_projections(edge, edge_speed, triangles, triangle_speed, half, curve, roundoff):
    """Keep only pairs that cannot be separated over this time interval."""
    reach = (abs(edge_speed).max(axis=0) + abs(triangle_speed).max(axis=1)) * half
    reach += np.array([curve, curve, 0.]) + roundoff
    separation = np.maximum(edge.min(axis=0) - triangles.max(axis=1),
                            triangles.min(axis=1) - edge.max(axis=0))
    candidates = np.flatnonzero(np.all(separation <= reach, axis=1))
    triangles = triangles[candidates]
    sides = np.roll(triangles, -1, axis=1) - triangles
    normal = np.cross(sides[:, 0], sides[:, 1])[:, None, :]
    direction = edge[1] - edge[0]
    axes = np.concatenate((normal, np.cross(direction, sides), np.cross(normal, sides)), axis=1)
    pad_projection = np.einsum("ki,fai->fak", edge, axes)
    membrane_projection = np.einsum("fki,fai->fak", triangles, axes)
    separation = np.maximum(pad_projection.min(axis=2) - membrane_projection.max(axis=2),
                            membrane_projection.min(axis=2) - pad_projection.max(axis=2))
    # The midpoint derivative is exact along each fixed test axis. Only the rotating
    # endpoints have a second-order remainder, and that motion is in the XY plane.
    edge_motion = abs(np.einsum("ki,fai->fak", edge_speed, axes)).max(axis=2)
    membrane_motion = abs(np.einsum("fki,fai->fak", triangle_speed[candidates], axes)).max(axis=2)
    distance = ((edge_motion + membrane_motion) * half + curve * np.linalg.norm(axes[:, :, :2], axis=2)
                + roundoff * np.linalg.norm(axes, axis=2))
    return candidates[np.all(separation <= distance, axis=1)]


def sweep_edge(pad, start, end, points, trial, faces):
    """Search the exact pad orbit against an affine prediction of each finite membrane face.

    Projection separation at each interval midpoint minus the maximum possible
    motion can rule out that interval. A witness still needs a finite intersection.
    """
    displacement = trial - points
    radius = np.linalg.norm((pad.edge_endpoints - pad.pivot)[:, :2], axis=1).max()
    turn = end.angle - start.angle
    translation = end.offset - start.offset
    travel = radius * abs(turn) + np.linalg.norm(translation)
    acceleration = radius * turn**2
    moving = travel > 0 or np.any(displacement)
    scale = max(1., abs(points).max(), abs(trial).max(), abs(pad.edge_endpoints).max(),
                abs(start.offset).max(), abs(end.offset).max(), travel)
    roundoff = 64 * np.finfo(float).eps * scale
    resolution = np.sqrt(np.finfo(float).eps)
    first = sample = possible = None
    intervals = 0

    def visit(lower, upper, candidates):
        nonlocal first, sample, possible, intervals
        if first is not None and lower >= first.fraction:
            return
        intervals += 1
        mid = (lower + upper) / 2
        pose = start.between(end, mid)
        edge = pad.world(pad.edge_endpoints, pose)
        predicted = points + mid * displacement
        edge_speed = np.cross([0., 0., turn], edge - pad.pivot - pose.offset) + translation
        half = (upper - lower) / 2
        active_faces = faces[candidates]
        candidates = candidates[overlapping_projections(edge, edge_speed, predicted[active_faces],
                                                       displacement[active_faces], half, acceleration * half**2 / 2,
                                                       roundoff)]
        if not candidates.size:
            return
        intersection = edge_face_hit(pad, pose, predicted, faces[candidates])
        if intersection is not None:
            face, point = intersection
            witness = EdgeWitness(mid, int(candidates[face]), point)
            if sample is None:
                sample = witness
            if first is None or mid < first.fraction:
                first = witness
        if upper - lower <= resolution or not moving:
            # An unresolved leaf may precede a confirmed intersection, or be a tangent or a miss.
            possible = lower if possible is None else min(possible, lower)
            return
        visit(lower, mid, candidates)
        visit(mid, upper, candidates)

    at_start = edge_face_hit(pad, start, points, faces)
    if at_start is not None:
        witness = EdgeWitness(0., *at_start)
        return EdgeSearch(witness, witness, 0., 0)
    visit(0., 1., np.arange(len(faces)))
    if first is not None and possible is None:
        possible = first.fraction
    return EdgeSearch(first, sample, possible, intervals)


def advance_edge_step(membrane, pad, state, start, end, duration):
    """Insert an interior contact sample into a free-flight step and use the finite-face response."""
    trial, _ = membrane.predict(state, duration)
    search = sweep_edge(pad, start, end, state.points, trial, membrane.faces)
    sample = search.sample
    if sample is None or not 0 < sample.fraction < 1:
        step = advance_motion(membrane, pad, state, start, end, duration, duration)
        return step.state, search, None

    elapsed = duration * sample.fraction
    pose = start.between(end, sample.fraction)
    predicted = state.points + sample.fraction * (trial - state.points)
    local, swept, _ = swept_endpoints(pad.local(state.points, start), pad.local(predicted, pose),
                                     pad.triangles, shell)
    if swept[~membrane.free].any():
        raise RuntimeError("A fixed shell point conflicts with the pad trajectory")
    before, residual, faces = correct_faces(local, membrane.faces, membrane.free, pad.triangles, shell)
    corrected = pad.world(local, pose)
    corrected[~membrane.free] = membrane.rest[~membrane.free]
    contact = MembraneState(corrected, (corrected - state.points) / elapsed)
    remaining = duration - elapsed
    tail = advance_motion(membrane, pad, contact, pose, end, remaining, remaining)
    record = dict(time_s=elapsed, angle_degrees=float(np.rad2deg(pose.angle)),
                  faces=sorted(faces), before_cleanup_r=before, residual_r=residual,
                  shape=shape(membrane, contact), remainder_s=tail.elapsed,
                  remainder_angle_degrees=float(np.rad2deg(tail.pose.angle)))
    return tail.state, search, record


def shape(membrane, state):
    displacement = membrane.displacement(state)
    return dict(rms_r=float(np.sqrt(np.mean(displacement ** 2))), maximum_r=float(displacement.max()))


def pose_report(pose):
    return dict(angle_degrees=float(np.rad2deg(pose.angle)), offset_r=pose.offset.tolist())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--usd-source", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    args = parser.parse_args()
    source = args.usd_source.resolve(strict=True)
    stage, archive, flattened, commands, _ = pack_and_flatten(source, args.output_dir.resolve())
    points, triangles, geometry = tall_pad(stage)
    pad = MovingPad(triangles, (points.min(axis=0) + points.max(axis=0)) / 2,
                    points[geometry["edge_vertex_ids"]])
    rest, faces = shell.sphere(2)
    # The center comes from the supporting edge of the projected membrane, near tangency to the pad orbit.
    center = np.array([1.534212207006699, -.7682932972534104, 0.])
    inward = np.array([.9831043062186406, .18304623212283025, 0.])
    membrane = ElasticMembrane(rest + center, faces, fixed=rest[:, 0] > .70)
    start = PadPose(np.deg2rad(-42.218274279979845), np.array([0., 0., .12384027122127418]))
    end = PadPose(np.deg2rad(-43.52035761331317), np.array([0., 0., .12765971566571865]))
    duration = 1 / 180.
    state = membrane.start()
    trial, _ = membrane.predict(state, duration)
    endpoints = [edge_face_hit(pad, start.between(end, u), state.points + u * (trial - state.points), faces)
                 is not None for u in (0., .5, 1.)]
    point_times, _ = sweep_contacts(pad.local(state.points, start), pad.local(trial, end), pad.triangles, shell)
    point_hits = int(np.isfinite(point_times).sum())

    discrete = []
    for subdivisions in (1, 2, 4, 8):
        result = advance_motion(membrane, pad, state, start, end, duration, duration / subdivisions)
        discrete.append(dict(subdivisions=subdivisions, contact=result.impact,
                             face_contacts=result.face_contacts, shape=shape(membrane, result.state)))

    driven, search, contact = advance_edge_step(membrane, pad, state, start, end, duration)
    reverse = sweep_edge(pad, end, start, trial, state.points, faces)
    miss_points = state.points + .001 * inward
    miss = sweep_edge(pad, start, end, miss_points, miss_points, faces)
    release_end = PadPose(end.angle + (end.angle - start.angle), end.offset + (end.offset - start.offset))
    rebound = advance_motion(membrane, pad, driven, end, release_end, 1.2, duration, trace=True)
    driven_shape = shape(membrane, driven)
    tail_shape = shape(membrane, rebound.state)
    peak = max(rebound.trace, key=lambda step: step["membrane_rms_r"])

    assert endpoints == [False, False, False] and point_hits == 0
    assert discrete[0]["contact"] is None and discrete[1]["contact"] is None and discrete[-1]["contact"]
    assert search.first is not None and reverse.first is not None and search.first.fraction < 1 - reverse.first.fraction
    assert miss.first is None and miss.earliest_possible is None
    assert contact is not None and contact["faces"] and contact["before_cleanup_r"] > contact["residual_r"]
    assert not rebound.face_contacts
    assert driven_shape["rms_r"] > discrete[0]["shape"]["rms_r"] and tail_shape["rms_r"] < peak["membrane_rms_r"]
    print(json.dumps(dict(archive=str(archive), flattened=str(flattened), commands=commands, geometry=geometry,
                          duration_s=duration, start=pose_report(start), end=pose_report(end), center_r=center.tolist(),
                          edge_hits_at_start_middle_end=endpoints, point_chord_hits=point_hits, discrete=discrete,
                          forward=search.report(), reverse=reverse.report(), miss=miss.report(), contact=contact,
                          drive_end_shape=driven_shape, release_end=pose_report(release_end),
                          released_peak=peak, settled_shape=tail_shape,
                          released_trace=rebound.trace), indent=2))


if __name__ == "__main__":
    main()
