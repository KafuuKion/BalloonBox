#!/usr/bin/env python3
"""Write source receipts for --offscreen-static-balloon-import-check and --offscreen-imported-balloon-check.

    python3 Scripts/make_balloon_receipt.py <output-directory> <balloon.usdz> [...]

Reads each USDZ with /usr/bin/usdcat, independently of the app's import path, and writes
<output-directory>/<name>.json with:
  dst_sha, dst_bytes      SHA-256 and size of the USDZ
  bbox_world_extent       XYZ metres spanned by every Mesh's points after their ancestors' transforms
  relative_mouth          MouthAnchor's world origin minus the bounding-box centre, in metres
For a single triangulated mesh with vertex normals it also writes mesh_points, faces and the
SHA-256 of the packed little-endian float32 points and normals and uint32 triangle indices in file
order, which --offscreen-imported-balloon-check compares with the loaded RealityKit mesh.
Only xformOp translate, scale, orient and transform are understood; anything else stops the script.
"""
import hashlib
import json
import math
import re
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

FLOAT = r"[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?"


def identity():
    return [[float(i == j) for j in range(4)] for i in range(4)]


def multiply(a, b):
    return [[sum(a[i][k] * b[k][j] for k in range(4)) for j in range(4)] for i in range(4)]


def op_matrix(kind, value):
    """USD row-vector matrices: a point p maps to p * M."""
    m = identity()
    if kind == "translate":
        m[3][:3] = value
    elif kind == "scale":
        m[0][0], m[1][1], m[2][2] = value
    elif kind == "orient":
        w, x, y, z = value
        m[0][:3] = [1 - 2 * (y * y + z * z), 2 * (x * y + w * z), 2 * (x * z - w * y)]
        m[1][:3] = [2 * (x * y - w * z), 1 - 2 * (x * x + z * z), 2 * (y * z + w * x)]
        m[2][:3] = [2 * (x * z + w * y), 2 * (y * z - w * x), 1 - 2 * (x * x + y * y)]
    elif kind == "transform":
        m = value
    else:
        sys.exit(f"unsupported xformOp:{kind}")
    return m


def apply(m, p):
    return [p[0] * m[0][j] + p[1] * m[1][j] + p[2] * m[2][j] + m[3][j] for j in range(3)]


def floats(text):
    return [float(v) for v in re.findall(FLOAT, text)]


def parse(usda):
    """Prims by path with their xformOps and mesh arrays. usdcat puts each prim's '{' on its own line."""
    prims, stack, depth, pending = {}, [], 0, None
    for line in usda.split("\n"):
        s = line.strip()
        definition = re.match(r'(?:def|over|class) (?:(\w+) )?"([^"]+)"', s)
        if definition:
            pending = (definition.group(1) or "", definition.group(2))
        if pending and s == "{":
            parent = stack[-1][0] if stack else ""
            path = f"{parent}/{pending[1]}"
            prims[path] = {"path": path, "type": pending[0], "parent": parent, "ops": {}, "order": []}
            stack.append((path, depth))
            pending, depth = None, depth + 1
            continue
        depth += s.count("{") - s.count("}")
        if stack and not pending:
            prim = prims[stack[-1][0]]
            op = re.match(r"(?:uniform )?\w+ xformOp:(\w+)(?::\w+)? = (.*)$", s)
            if s.startswith("uniform token[] xformOpOrder"):
                prim["order"] = re.findall(r'"xformOp:(\w+)"', s)
            elif op:
                kind, raw = op.groups()
                prim["ops"][kind] = ([floats(row) for row in re.findall(r"\(([^()]*)\)", raw)]
                                     if kind == "transform" else floats(raw))
            elif s.startswith("point3f[] points = "):
                values = floats(s.split("=", 1)[1])
                prim["points"] = [values[k:k + 3] for k in range(0, len(values), 3)]
            elif s.startswith("normal3f[] normals = "):
                prim["normals"] = floats(s.split("=", 1)[1])
            elif s.startswith("int[] faceVertexIndices = "):
                prim["indices"] = [int(v) for v in re.findall(r"\d+", s.split("=", 1)[1])]
            elif s.startswith("int[] faceVertexCounts = "):
                prim["counts"] = {int(v) for v in re.findall(r"\d+", s.split("=", 1)[1])}
        while stack and depth <= stack[-1][1]:
            stack.pop()
    return prims


def world(prims, path):
    m = identity()
    while path:
        prim = prims[path]
        local = identity()
        for kind in prim["order"]:  # xformOpOrder applies right to left
            local = multiply(op_matrix(kind, prim["ops"][kind]), local)
        m = multiply(m, local)
        path = prim["parent"]
    return m


def receipt(asset):
    data = asset.read_bytes()
    with tempfile.TemporaryDirectory() as scratch:
        usda = Path(scratch) / "stage.usda"
        subprocess.run(["/usr/bin/usdcat", str(asset), "-o", str(usda)], check=True)
        text = usda.read_text()
    up, metres = re.search(r'upAxis = "(\w)"', text), re.search(r"metersPerUnit = (" + FLOAT + ")", text)
    if (up and up.group(1) != "Y") or (metres and float(metres.group(1)) != 1):
        sys.exit(f"{asset.name}: the stage is not Y-up in metres")
    prims = parse(text)
    meshes = [p for p in prims.values() if p["type"] == "Mesh" and p.get("points")]
    mouths = [p for p in prims.values() if p["path"].endswith("/MouthAnchor") and p["type"] != "Mesh"]
    if not meshes or len(mouths) != 1:
        sys.exit(f"{asset.name}: {len(meshes)} meshes and {len(mouths)} MouthAnchor prims")
    low, high = [math.inf] * 3, [-math.inf] * 3
    for mesh in meshes:
        m = world(prims, mesh["path"])
        for point in mesh["points"]:
            q = apply(m, point)
            low, high = [min(a, b) for a, b in zip(low, q)], [max(a, b) for a, b in zip(high, q)]
    mouth = apply(world(prims, mouths[0]["path"]), [0, 0, 0])
    result = {
        "dst_sha": hashlib.sha256(data).hexdigest(), "dst_bytes": len(data),
        "bbox_world_extent": [b - a for a, b in zip(low, high)],
        "relative_mouth": [mouth[k] - (low[k] + high[k]) / 2 for k in range(3)],
    }
    mesh = meshes[0]
    if len(meshes) == 1 and mesh.get("counts") == {3} and len(mesh.get("normals", [])) == 3 * len(mesh["points"]):
        points = [c for p in mesh["points"] for c in p]
        result.update({
            "mesh_points": len(mesh["points"]), "faces": len(mesh["indices"]) // 3,
            "points_f32_sha": hashlib.sha256(struct.pack(f"<{len(points)}f", *points)).hexdigest(),
            "normals_f32_sha": hashlib.sha256(struct.pack(f"<{len(mesh['normals'])}f", *mesh["normals"])).hexdigest(),
            "triangles_u32_sha": hashlib.sha256(struct.pack(f"<{len(mesh['indices'])}I", *mesh["indices"])).hexdigest(),
        })
    return result


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    output = Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=True)
    for name in sys.argv[2:]:
        asset = Path(name)
        result = receipt(asset)
        (output / f"{asset.stem}.json").write_text(json.dumps(result, indent=1) + "\n")
        size = " × ".join(f"{v * 1000:.1f}" for v in result["bbox_world_extent"])
        print(f"{asset.stem}: {size} mm, mouth {[round(v * 1000, 2) for v in result['relative_mouth']]} mm"
              + (", mesh hashes" if "mesh_points" in result else ""))


if __name__ == "__main__":
    main()
