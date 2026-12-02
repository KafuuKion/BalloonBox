"""Expose authored Notes formal OPEN GLB regions to the existing BB stage."""
from dataclasses import dataclass
from pathlib import Path
import json
import struct

from static_asset_renderer import embedded_mouth

GENERATOR = "BB Linux Notes exact static state carrier"
LABELS = {"Roll_and_Entry": "卷边及入口", "Inner_Film": "内膜", "Outer_Film": "外膜"}

@dataclass
class ExactStageRoles:
    parts: dict
    bounds: dict
    materials: list
    mouth: tuple

def read_authored_roles(path: Path, actors) -> ExactStageRoles | None:
    """Return metadata only on an exact carrier with one-to-one mapped VTK parts.

    These carriers share the same full vertex buffer for every primitive.
    An actor's GetBounds() can include the entire object, so use only vertices
    referenced by that primitive. Generic imports keep their previous behavior.
    """
    try:
        with path.open("rb") as source:
            head = source.read(20)
            if len(head) != 20:
                return None
            tag, version, total, n, kind = struct.unpack("<4sIII4s", head)
            if tag != b"glTF" or version != 2 or kind != b"JSON" or n > total - 28:
                return None
            data = json.loads(source.read(n))
            if data["asset"].get("generator") != GENERATOR:
                return None
            binary_len, marker = struct.unpack("<I4s", source.read(8))
            if marker != b"BIN\0" or total != 28 + n + binary_len:
                return None
        # Ordinary GLBs never need the optional NumPy role-matching path.
        import numpy as np
        from vtkmodules.util.numpy_support import vtk_to_numpy

        mesh, = data["meshes"]
        primitives = mesh["primitives"]
        if len(primitives) != len(actors) or len(actors) != len(LABELS):
            return None
        available = []
        for actor in actors:
            model = actor.GetMapper().GetInput()
            available.append((actor, model, vtk_to_numpy(model.GetPolys().GetConnectivityArray())))
        parts, bounds, materials = {}, {}, []
        for primitive in primitives:
            key = primitive["extras"]["role"]
            binding = data["materials"][primitive["material"]]["name"]
            if key not in LABELS or key in parts or key != binding or primitive["mode"] != 4:
                return None
            a = data["accessors"][primitive["indices"]]
            view = data["bufferViews"][a["bufferView"]]
            offset = view.get("byteOffset", 0) + a.get("byteOffset", 0)
            if (a["type"] != "SCALAR" or a["componentType"] != 5125 or a["count"] % 3
                    or view["buffer"] != 0 or view.get("byteStride", 4) != 4
                    or offset < 0 or offset + a["count"] * 4 > binary_len):
                return None
            source_indices = np.memmap(path, dtype="<u4", mode="r", offset=28+n+offset,
                                       shape=(a["count"],))
            hits = [i for i, (_, _, c) in enumerate(available)
                    if c.size == source_indices.size and np.array_equal(c, source_indices)]
            if len(hits) != 1:
                return None
            actor, model, conn = available.pop(hits[0])
            pos = vtk_to_numpy(model.GetPoints().GetData())
            used = np.zeros(len(pos), dtype=bool)
            used[conn] = True
            verts = pos[used]
            low, high = verts.min(0), verts.max(0)
            bounds[key] = tuple(float(x) for lr in zip(low, high) for x in lr)
            parts[key] = actor
            prop = actor.GetProperty()
            materials.append({"key": key, "name": LABELS[key], "face_count": int(a["count"] // 3),
                              "binding": binding, "rgb": list(prop.GetColor()),
                              "metallic": prop.GetMetallic(), "roughness": prop.GetRoughness()})
        mouth = embedded_mouth(path)
        if not mouth:
            return None
        return ExactStageRoles(parts, bounds, materials, mouth)
    except (KeyError, ValueError, OSError, IndexError, TypeError, AttributeError, ImportError, struct.error):
        return None
