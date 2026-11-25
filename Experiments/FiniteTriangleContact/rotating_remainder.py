"""Compare a shared first-impact stop with a bounded moving-face membrane step."""

import argparse
from dataclasses import dataclass
import json
from pathlib import Path

import numpy as np

import finite_shell as shell
from usdz_edge_contact import correct_faces, pack_and_flatten, sweep_contacts, swept_endpoints, tall_pad


@dataclass(frozen=True)
class PadPose:
    angle: float
    offset: np.ndarray

    def between(self, end, fraction):
        return PadPose(self.angle + fraction * (end.angle - self.angle),
                       self.offset + fraction * (end.offset - self.offset))

    def rotation(self):
        c, s = np.cos(self.angle), np.sin(self.angle)
        return np.array([[c, -s, 0], [s, c, 0], [0, 0, 1]])


@dataclass(frozen=True)
class MovingPad:
    triangles: list
    pivot: np.ndarray
    edge_endpoints: np.ndarray

    def local(self, points, pose):
        return (points - self.pivot - pose.offset) @ pose.rotation() + self.pivot

    def world(self, points, pose):
        return (points - self.pivot) @ pose.rotation().T + self.pivot + pose.offset


@dataclass(frozen=True)
class MembraneState:
    points: np.ndarray
    velocity: np.ndarray


class ElasticMembrane:
    def __init__(self, rest, faces, fixed):
        self.rest = rest
        self.faces = faces
        self.free = ~fixed
        hinges = {}
        for a, b, c in faces:
            for i, j, opposite in ((a, b, c), (b, c, a), (c, a, b)):
                hinges.setdefault(tuple(sorted((i, j))), []).append(opposite)
        self.i, self.j = np.array([*hinges, *hinges.values()]).T
        self.stiffness = np.r_[np.full(len(hinges), 160.), np.full(len(hinges), 32.)]
        self.rest_lengths = np.linalg.norm(rest[self.j] - rest[self.i], axis=1)
        self.volume = shell.volume_gradient(rest, faces)[0]

    def start(self):
        return MembraneState(self.rest.copy(), np.zeros_like(self.rest))

    def predict(self, state, dt):
        volume, gradient = shell.volume_gradient(state.points, self.faces)
        delta = state.points[self.j] - state.points[self.i]
        lengths = np.linalg.norm(delta, axis=1)
        spring = delta * (self.stiffness * (lengths - self.rest_lengths) / lengths)[:, None]
        force = 180. * (self.volume - volume) * gradient
        np.add.at(force, self.i, spring)
        np.add.at(force, self.j, -spring)
        velocity = (state.velocity + dt * force) * np.exp(-5. * dt)
        velocity[~self.free] = 0
        return state.points + velocity * dt, velocity

    def displacement(self, state):
        return np.linalg.norm(state.points - self.rest, axis=1)


@dataclass
class MotionResult:
    state: MembraneState
    pose: PadPose
    elapsed: float
    impact: dict | None
    slices: int
    face_contacts: dict
    peak_before_cleanup: float
    peak_residual: float
    largest_volume_change: float
    trace: list


def edge_face_hit(pad, pose, points, faces):
    """Intersect the finite shared pad edge with the actual membrane triangles."""
    start, end = pad.world(pad.edge_endpoints, pose)
    direction = end - start
    a, b, c = points[faces].transpose(1, 0, 2)
    ab, ac = b - a, c - a
    perpendicular = np.cross(direction, ac)
    determinant = np.einsum("ij,ij->i", ab, perpendicular)
    tolerance = 64 * np.finfo(float).eps
    usable = abs(determinant) > tolerance
    inverse = np.divide(1., determinant, out=np.zeros_like(determinant), where=usable)
    offset = start - a
    u = np.einsum("ij,ij->i", offset, perpendicular) * inverse
    cross = np.cross(offset, ab)
    v = (cross @ direction) * inverse
    along = np.einsum("ij,ij->i", ac, cross) * inverse
    hits = np.flatnonzero(usable & (u >= -tolerance) & (v >= -tolerance) & (u + v <= 1 + tolerance)
                          & (along >= -tolerance) & (along <= 1 + tolerance))
    if not hits.size:
        return None
    face = int(hits[np.argmin(along[hits])])
    return face, start + along[face] * direction


def first_contact(pad, pose_at, faces, start_points, trial, t0, t1):
    start_pose, end_pose = pose_at(t0), pose_at(t1)
    previous = pad.local(start_points, start_pose)
    target = pad.local(trial, end_pose)
    times, tied = sweep_contacts(previous, target, pad.triangles, shell)
    vertex = int(np.argmin(times))
    vertex_fraction = float(times[vertex])

    def edge_at(fraction):
        pose = pose_at(t0 + fraction * (t1 - t0))
        return edge_face_hit(pad, pose, start_points + fraction * (trial - start_points), faces)

    edge_fraction = np.inf
    edge = edge_at(0.)
    if edge is not None:
        edge_fraction = 0.
    elif edge_at(1.) is not None:
        lower, upper = 0., 1.
        for _ in range(18):
            mid = (lower + upper) / 2
            if edge_at(mid) is None:
                lower = mid
            else:
                upper = mid
        edge_fraction = upper
        edge = edge_at(upper)

    fraction = min(vertex_fraction, edge_fraction)
    if not np.isfinite(fraction):
        return None
    time = t0 + fraction * (t1 - t0)
    pose = pose_at(time)
    if edge_fraction <= vertex_fraction:
        shell_face, hit = edge
        ordinal = faces[shell_face]
        triangle = (start_points + fraction * (trial - start_points))[ordinal]
        normal = np.cross(triangle[1] - triangle[0], triangle[2] - triangle[0])
        normal /= np.linalg.norm(normal)
        # Follow the nearest vertex of the witnessed membrane triangle in the trace.
        witness = int(ordinal[np.argmin(np.linalg.norm(triangle - hit, axis=1))])
        face_ids = np.unique([tri["face"] for tri in pad.triangles]).tolist()
        return fraction, dict(kind="pad-edge/membrane-face", time_s=time, witness_vertex=witness,
                              membrane_face=shell_face, point_r=hit.tolist(), faces=face_ids,
                              membrane_normal=normal.tolist(), angle_degrees=float(np.rad2deg(pose.angle)))

    local_hit = previous[vertex] + fraction * (target[vertex] - previous[vertex])
    hits = [tri for tri, hit in zip(pad.triangles, tied[vertex]) if hit]
    return fraction, dict(kind="membrane-vertex/pad-face", time_s=time, witness_vertex=vertex,
                          angle_degrees=float(np.rad2deg(pose.angle)), point_r=pad.world(local_hit, pose).tolist(),
                          faces=sorted({tri["face"] for tri in hits}),
                          pad_normals=[(pose.rotation() @ tri["n"]).tolist() for tri in hits])


def advance_motion(membrane, pad, state, start, end, duration, step_size, *, stop_on_impact=False,
                   trace=False):
    """Advance one offered pad motion, splitting at its first detected impact.

    This integrates bounded elastic substeps. Relative sweeps are chords in the
    pad's moving frame. A change in overlap also brackets a finite edge/face hit.
    """
    slices = int(np.ceil(duration / step_size))
    face_contacts = {}
    before_cleanup = residual = volume_change = 0.
    first_impact = None
    executed = 0
    history = []

    def pose_at(time):
        return start.between(end, time / duration)

    def record(pose, time, contacts):
        nonlocal volume_change
        volume = shell.volume_gradient(state.points, membrane.faces)[0]
        volume_change = max(volume_change, abs(volume / membrane.volume - 1))
        if trace:
            vertex = first_impact["witness_vertex"] if first_impact is not None else None
            history.append(dict(time_s=time, pad_angle_degrees=float(np.rad2deg(pose.angle)),
                                edge_center_r=pad.world(pad.edge_endpoints.mean(axis=0), pose).tolist(),
                                membrane_center_r=state.points.mean(axis=0).tolist(),
                                witness_point_r=state.points[vertex].tolist() if vertex is not None else None,
                                membrane_rms_r=float(np.sqrt(np.mean(membrane.displacement(state) ** 2))),
                                faces=sorted(contacts)))

    def finish_slice(t0, t1, trial=None):
        nonlocal state, executed, before_cleanup, residual
        dt = t1 - t0
        if trial is None:
            trial, _ = membrane.predict(state, dt)
        target_pose = pose_at(t1)
        previous = pad.local(state.points, pose_at(t0))
        target = pad.local(trial, target_pose)
        solved, swept, _ = swept_endpoints(previous, target, pad.triangles, shell)
        if swept[~membrane.free].any():
            raise RuntimeError("A fixed shell point conflicts with the pad trajectory")
        before, after, faces = correct_faces(solved, membrane.faces, membrane.free, pad.triangles, shell)
        faces |= {tri["face"] for tri, active in zip(pad.triangles, swept.any(axis=0)) if active}
        for face in faces:
            face_contacts[face] = face_contacts.get(face, 0) + 1
        points = pad.world(solved, target_pose)
        points[~membrane.free] = membrane.rest[~membrane.free]
        velocity = (points - state.points) / dt
        state = MembraneState(points, velocity)
        executed += 1
        before_cleanup = max(before_cleanup, before)
        residual = max(residual, after)
        record(target_pose, t1, faces)

    record(start, 0., ())
    for index in range(slices):
        t0 = duration * index / slices
        t1 = duration * (index + 1) / slices
        if first_impact is None:
            trial, trial_velocity = membrane.predict(state, t1 - t0)
            contact = first_contact(pad, pose_at, membrane.faces, state.points, trial, t0, t1)
            if contact is not None:
                fraction, first_impact = contact
                impact_time = t0 + fraction * (t1 - t0)
                impact_pose = pose_at(impact_time)
                first_impact["fraction"] = impact_time / duration
                if stop_on_impact:
                    # The former shared stop cuts the offered configuration at first hit.
                    state = MembraneState(state.points + fraction * (trial - state.points), trial_velocity)
                    record(impact_pose, impact_time, first_impact["faces"])
                    return MotionResult(state, impact_pose, impact_time, first_impact, executed, face_contacts,
                                        before_cleanup, residual, volume_change, history)
                if impact_time > t0:
                    finish_slice(t0, impact_time)
                if impact_time < t1:
                    finish_slice(impact_time, t1)
                continue
            finish_slice(t0, t1, trial)
        else:
            finish_slice(t0, t1)
    return MotionResult(state, end, duration, first_impact, executed, face_contacts,
                        before_cleanup, residual, volume_change, history)


def signed_edge_clearance(pad, pose, center):
    a, b = pad.world(pad.edge_endpoints, pose)
    edge = b - a
    contact = a + np.clip(np.dot(center - a, edge) / np.dot(edge, edge), 0., 1.) * edge
    return float(np.linalg.norm(center - contact) - 1.)


def run_case(membrane, pad, start, end, duration, step_size, stop):
    driven = advance_motion(membrane, pad, membrane.start(), start, end, duration, step_size,
                            stop_on_impact=stop, trace=True)
    hold = advance_motion(membrane, pad, driven.state, driven.pose, driven.pose,
                          .25 + duration - driven.elapsed, step_size)
    release = advance_motion(membrane, pad, hold.state, driven.pose, start, .35, step_size)
    settle = advance_motion(membrane, pad, release.state, start, start, 4., step_size)
    near = (membrane.rest[:, 0] - membrane.rest[:, 0].mean()) < -.60
    far = (abs(membrane.rest[:, 0] - membrane.rest[:, 0].mean()) <= .30) & membrane.free

    def shape(result):
        displacement = membrane.displacement(result.state)
        return dict(rms_r=float(np.sqrt(np.mean(displacement ** 2))),
                    near_rms_r=float(np.sqrt(np.mean(displacement[near] ** 2))),
                    equator_rms_r=float(np.sqrt(np.mean(displacement[far] ** 2))),
                    maximum_r=float(displacement.max()))

    phases = dict(drive=driven, hold=hold, release=release, settle=settle)
    return dict(first_impact=driven.impact, commanded_duration_s=duration, consumed_drive_s=driven.elapsed,
                final_angle_degrees=float(np.rad2deg(driven.pose.angle)),
                drive_offset_r=driven.pose.offset.tolist(),
                drive_trace=driven.trace,
                phase={name: dict(**shape(result), slices=result.slices, face_contacts=result.face_contacts,
                                  peak_before_cleanup_r=result.peak_before_cleanup, peak_residual_r=result.peak_residual,
                                  max_volume_change_pct=100 * result.largest_volume_change)
                       for name, result in phases.items()})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--usd-source", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    args = parser.parse_args()
    text, archive, flattened, commands, _ = pack_and_flatten(args.usd_source.resolve(strict=True), args.output_dir.resolve())
    points, triangles, geometry = tall_pad(text)
    pad = MovingPad(triangles, (points.min(axis=0) + points.max(axis=0)) / 2,
                    points[geometry["edge_vertex_ids"]])
    rest, faces = shell.sphere(2)
    center = np.array([1.25, -.42, 0.])
    membrane = ElasticMembrane(rest + center, faces, fixed=rest[:, 0] > .70)
    start = PadPose(0., np.zeros(3))
    end = PadPose(np.deg2rad(-75.), np.array([0., 0., .22]))
    duration = .32
    step_size = 1 / 180.
    stop = run_case(membrane, pad, start, end, duration, step_size, stop=True)
    follow = run_case(membrane, pad, start, end, duration, step_size, stop=False)
    sampled_edge = np.array([signed_edge_clearance(pad, start.between(end, t), center) for t in np.linspace(0., 1., 1001)])
    trace = follow["drive_trace"]
    assert stop["first_impact"] is not None and stop["first_impact"] == follow["first_impact"]
    assert follow["first_impact"]["kind"] == "pad-edge/membrane-face"
    assert sampled_edge.min() < 0 and sampled_edge[0] > 0 and sampled_edge[-1] > 0
    assert follow["consumed_drive_s"] > stop["consumed_drive_s"]
    assert any(step["faces"] for step in trace if step["time_s"] > follow["first_impact"]["time_s"])
    assert follow["phase"]["drive"]["rms_r"] > stop["phase"]["drive"]["rms_r"]
    assert follow["phase"]["settle"]["rms_r"] < follow["phase"]["hold"]["rms_r"]
    print(json.dumps(dict(archive=str(archive), flattened=str(flattened), commands=commands, geometry=geometry,
                          sphere_center_r=center.tolist(), pivot_r=pad.pivot.tolist(),
                          edge_clearance_to_reference_sphere_r=dict(initial=float(sampled_edge[0]),
                                                                  minimum=float(sampled_edge.min()), final=float(sampled_edge[-1])),
                          max_solver_step_s=step_size, first_impact_stop=stop, bounded_remainder=follow), indent=2))


if __name__ == "__main__":
    main()
