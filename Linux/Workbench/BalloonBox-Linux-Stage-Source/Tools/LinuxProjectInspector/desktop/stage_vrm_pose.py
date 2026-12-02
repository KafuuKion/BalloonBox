"""Sample an exact authored VRM pose without using it as the original asset."""
from contextlib import contextmanager
from collections import defaultdict
from hashlib import sha256
import json
from math import isfinite
import os
import struct
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


ENV = "BB_VRM_POSE_TOOL"
SUFFIX = ".vrm-pose.json"


@contextmanager
def pose_previews(actors, records):
    """The existing Swift tool validates all assignments before publishing a batch."""
    value = os.environ.get(ENV)
    sampled = [item for item in records if (item["portablePose"].get("jointLocalRotation")
               or item["portablePose"].get("meshExpressions") or "hipsTranslationM" not in item["portablePose"])]
    if sampled and not value:
        raise ValueError(f"请用 {ENV} 指定独立 VRM 恢复工具。")
    with TemporaryDirectory(prefix="bb-stage-vrm-pose-") as work:
        folder = Path(work)
        source = folder / "actors.json"
        actions = folder / "actions.json"
        target = folder / "previews"
        source.write_text(json.dumps(actors))
        todo = []
        for index, item in enumerate(sampled):
            record = folder / f"{index}{SUFFIX}"
            record.write_text(json.dumps(item["portablePose"]))
            todo.append({"pose": str(record), "actor": item["id"]})
        actions.write_text(json.dumps(todo))
        published = {}
        if sampled:
            tool = Path(value).expanduser().resolve()
            prefix = ["bash", str(tool)] if tool.suffix == ".sh" else [str(tool)]
            done = subprocess.run([*prefix, "restore-group", str(source), str(actions), str(target)],
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            if done.returncode:
                raise ValueError(done.stderr.strip() or "VRM 姿势未能恢复。")
            originals = json.loads((target / "actors.json").read_text())
            published.update((actor["id"], target / actor["source"]) for actor in originals)
        authored = {actor["id"]: Path(actor["source"]) for actor in actors}
        for index, item in enumerate(records):
            pose, key = item["portablePose"], item["id"]
            if "hipsTranslationM" in pose:
                coords = pose["hipsTranslationM"]
                original = published.get(key)
                raw = (original or authored[key]).read_bytes()
                if original is None and sha256(raw).hexdigest() != pose["modelSHA256"]:
                    raise ValueError("原人物与保存的骨盆姿势不符。")
                restored = folder / f"hips-{index}.glb"
                with restored.open("wb") as output:
                    write_hips_translation(raw, coords, output)
                published[key] = restored
        yield {item["id"]: published[item["id"]] for item in records}


def write_hips_translation(raw, coords, output):
    # Preserve the original or Swift-sampled BIN chunks verbatim; only this
    # actor's native glTF hips TRS changes. Stage placement stays independent.
    if (not isinstance(coords, (tuple, list)) or len(coords) != 3
            or not all(type(value) in (int, float) and isfinite(value) for value in coords)):
        raise ValueError("无效的骨盆局部位置。")
    magic, version, total, size, chunk = struct.unpack_from("<5I", raw)
    if (magic, version, total, chunk) != (0x46546c67, 2, len(raw), 0x4e4f534a):
        raise ValueError("无法读取用于骨盆取样的作者网格。")
    data = json.loads(raw[20:20+size])
    ext = data["extensions"]
    if "VRMC_vrm" in ext:
        index = ext["VRMC_vrm"]["humanoid"]["humanBones"]["hips"]["node"]
    else:
        bones = ext["VRM"]["humanoid"]["humanBones"]
        index = next((bone["node"] for bone in bones if bone["bone"] == "hips"), None)
    if index is None:
        raise ValueError("演员不含作者骨盆。")
    node = data["nodes"][index]
    if "matrix" in node:
        node["matrix"][12:15] = coords
    else:
        node["translation"] = coords
    payload = json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode()
    payload += b" " * (-len(payload) % 4)
    tail = memoryview(raw)[20+size:]
    output.write(struct.pack("<5I", magic, version, 20+len(payload)+len(tail), len(payload), chunk))
    output.write(payload)
    output.write(tail)


def apply_sample(actors, source_path, sample_path):
    # The importer carries textures and correct UVs but does not sample glTF
    # skinning here. Read the same runtime's authored morphs and skin matrices.
    import numpy as np
    from vtkmodules.util.numpy_support import numpy_to_vtk, vtk_to_numpy
    from vtkmodules.vtkCommonCore import vtkPoints
    from vtkmodules.vtkCommonDataModel import vtkCompositeDataSet, vtkPolyData
    from vtkmodules.vtkIOGeometry import vtkGLTFReader
    from stage_vrm import MorphSource

    reader = vtkGLTFReader()
    reader.SetFileName(str(sample_path))
    # Preserve the reader's authored pose matrices, not the output of
    # vtkWeightedTransformFilter, which can be unstable with these real rigs.
    reader.ApplyDeformationsToGeometryOff()
    reader.Update()
    samples = {}

    def collect(tree, node=None):
        for index in range(tree.GetNumberOfBlocks()):
            label = tree.GetMetaData(index).Get(vtkCompositeDataSet.NAME()) or ""
            part = tree.GetBlock(index)
            if label.startswith("Node_"):
                collect(part, int(label[5:]))
            elif label.startswith("Mesh_") and node is not None:
                mesh = int(label[5:])
                for at in range(part.GetNumberOfBlocks()):
                    samples[node, mesh, at] = part.GetBlock(at)

    collect(reader.GetOutput())
    primitives = list(MorphSource(source_path).primitives())
    authored = MorphSource(sample_path)
    if len(primitives) != len(actors):
        raise ValueError("不能逐项对应作者网格和材质。")
    ordinals = defaultdict(int)
    geometries = []
    for actor, (node, mesh, primitive) in zip(actors, primitives):
        key = (node, mesh)
        at = ordinals[key]
        ordinals[key] += 1
        shaped = samples.get((*key, at))
        rest = actor.GetMapper().GetInput()
        if (not shaped or shaped.GetNumberOfPoints() != rest.GetNumberOfPoints()
                or not np.array_equal(vtk_to_numpy(shaped.GetPolys().GetConnectivityArray()),
                                      vtk_to_numpy(rest.GetPolys().GetConnectivityArray()))):
            raise ValueError("恢复姿势与作者的实际网格不完全对应。")
        sampled = vtkPolyData()
        sampled.ShallowCopy(rest)
        # The reader attaches node-level matrices and weights to the mesh's
        # first primitive. Other primitives use the same authored values.
        node_data = samples[node, mesh, 0].GetFieldData()
        weights = node_data.GetArray("morphingWeights")
        morph = vtk_to_numpy(weights) if weights else ()
        source = shaped.GetPointData()
        native = [("POSITION", shaped.GetPoints().GetData()), ("NORMAL", source.GetNormals()),
                  ("TANGENT", source.GetArray("tangents"))]
        geometry = {}
        for name, array in native:
            if array is not None:
                vector = vtk_to_numpy(array).astype(np.float64)
                for weight, target in zip(morph, primitive.get("targets", ())):
                    if weight and name in target:
                        vector[:, :3] += weight * authored.vectors_at(target[name])
                geometry[name] = vector
        position, normal, tangent = deformed_vectors(geometry, source, node_data)
        points = vtkPoints()
        points.SetData(numpy_to_vtk(position.astype(np.float32), deep=True))
        sampled.SetPoints(points)
        if normal is not None:
            sampled.GetPointData().SetNormals(numpy_to_vtk(normal.astype(np.float32), deep=True))
        if tangent is not None:
            restored = numpy_to_vtk(tangent.astype(np.float32), deep=True)
            restored.SetName("tangents")
            sampled.GetPointData().AddArray(restored)
        geometries.append(sampled)
    for actor, mesh in zip(actors, geometries):
        actor.GetMapper().SetInputData(mesh)
        # Reader output already includes the original global node transform.
        actor.SetUserTransform(None)
        actor.SetUserMatrix(None)
        actor.SetPosition(0, 0, 0)
        actor.SetOrigin(0, 0, 0)
        actor.SetOrientation(0, 0, 0)
        actor.SetScale(1, 1, 1)


def deformed_vectors(geometry, attributes, fields):
    import numpy as np
    from vtkmodules.util.numpy_support import vtk_to_numpy

    transform_array = fields.GetArray("globalTransform")
    if transform_array is None:
        raise ValueError("渲染器没有读取到作者节点的实际变换。")
    transform = vtk_to_numpy(transform_array).reshape(4, 4)
    matrices = []
    while (matrix := fields.GetArray(f"jointMatrix_{len(matrices)}")) is not None:
        matrices.append(vtk_to_numpy(matrix).reshape(4, 4))
    if matrices:
        palette = np.stack(matrices)
        totals = np.zeros(len(geometry["POSITION"]))
        posed = {key: np.zeros_like(value[:, :3]) for key, value in geometry.items()}
        group = 0
        while (joint_array := attributes.GetArray(f"JOINTS_{group}")) is not None:
            joints = vtk_to_numpy(joint_array)
            weight_array = attributes.GetArray(f"WEIGHTS_{group}")
            if weight_array is None:
                raise ValueError("作者关节没有对应的蒙皮权重。")
            weights = vtk_to_numpy(weight_array)
            for joint_ids, influence in zip(joints.T, weights.T):
                used = influence != 0
                if used.any():
                    bound = palette[joint_ids[used].astype(np.intp)]
                    amounts = influence[used, None]
                    totals[used] += influence[used]
                    for key, value in geometry.items():
                        directed = np.einsum("nij,nj->ni", bound[:, :3, :3], value[used, :3])
                        if key == "POSITION":
                            directed += bound[:, :3, 3]
                        posed[key][used] += directed * amounts
            group += 1
        bound = totals != 0
        for key, value in geometry.items():
            value[bound, :3] = posed[key][bound] / totals[bound, None]
    position = geometry["POSITION"] @ transform[:3, :3].T + transform[:3, 3]
    for key in ("NORMAL", "TANGENT"):
        if key in geometry:
            value = geometry[key][:, :3]
            linear = np.linalg.inv(transform[:3, :3]) if key == "NORMAL" else transform[:3, :3].T
            value[:] = value @ linear
            norm = np.linalg.norm(value, axis=1, keepdims=True)
            np.divide(value, norm, out=value, where=norm != 0)
    return position, geometry.get("NORMAL"), geometry.get("TANGENT")
