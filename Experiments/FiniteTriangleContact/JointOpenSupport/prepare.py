"""Extract the original, fingerprinted r866 arrays into the editor's mesh frame."""
import hashlib
import json
from pathlib import Path
import struct
import sys

import numpy as np


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


glb, pad, output = map(Path, sys.argv[1:])
if digest(glb) != "3e73c58876d1b48f3fa4eb1a4d2630f2bf023f085b5dc2e7e0851fd1281be834":
    raise ValueError("Expected original Donut P r866 GLB")
if digest(pad) != "580ebb8038613590df4bcbc7324a3144c115505645b75bcedd9bed5113642ce8":
    raise ValueError("Expected the original rectangular pad used in pad-mesh.json")
data = glb.read_bytes()
length = struct.unpack_from("<I", data, 12)[0]
meta = json.loads(data[20:20 + length])
primitive = meta["meshes"][0]["primitives"][0]


def array(index, dtype, width):
    field = meta["accessors"][index]
    view = meta["bufferViews"][field["bufferView"]]
    offset = 28 + length + view.get("byteOffset", 0) + field.get("byteOffset", 0)
    return np.frombuffer(data, dtype, field["count"] * width, offset).reshape(-1, width)


points = array(primitive["attributes"]["POSITION"], "<f4", 3).astype("f8")
points -= (points.min(axis=0) + points.max(axis=0)) / 2
points.astype("<f4").tofile(output / "points.bin")
array(primitive["attributes"]["NORMAL"], "<f4", 3).tofile(output / "normals.bin")
array(primitive["indices"], "<u4", 1).tofile(output / "faces.bin")
