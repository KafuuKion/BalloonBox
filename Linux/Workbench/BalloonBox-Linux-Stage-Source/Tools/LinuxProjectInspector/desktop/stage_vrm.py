"""Use authored VRM morph binds on the existing stage's skinned glTF actors."""
from collections import defaultdict
import json
import struct

import numpy as np
from vtkmodules.util.numpy_support import vtk_to_numpy
from vtkmodules.vtkCommonDataModel import vtkPolyData
from vtkmodules.vtkIOCore import vtkFileResourceStream
from vtkmodules.vtkIOImport import vtkGLTFImporter
from vtkmodules.vtkRenderingCore import vtkProp


class MorphSource:
    def __init__(self, path):
        with path.open("rb") as stream:
            magic, version, _, size, chunk = struct.unpack("<5I", stream.read(20))
            if (magic, version, chunk) != (0x46546C67, 2, 0x4E4F534A):
                raise ValueError("这不是二进制 VRM 模型")
            self.document = json.loads(stream.read(size))
            size, chunk = struct.unpack("<2I", stream.read(8))
            if chunk != 0x004E4942:
                raise ValueError("VRM 没有内嵌几何")
            self.binary = stream.read(size)
        self.vectors = {}

    def view(self, info, count, dtype, components=1):
        block = self.document["bufferViews"][info["bufferView"]]
        offset = block.get("byteOffset", 0) + info.get("byteOffset", 0)
        step = np.dtype(dtype).itemsize
        shape = (count, components)
        return np.ndarray(shape, dtype, self.binary, offset,
                          strides=(block.get("byteStride", step * components), step))

    def vectors_at(self, key):
        if key in self.vectors:
            return self.vectors[key]
        item = self.document["accessors"][key]
        count = item["count"]
        result = (self.view(item, count, "<f4", 3).copy() if "bufferView" in item
                  else np.zeros((count, 3), dtype=np.float32))
        if sparse := item.get("sparse"):
            indices = sparse["indices"]
            dtype = {5121: "u1", 5123: "<u2", 5125: "<u4"}[indices["componentType"]]
            indices = self.view(indices, sparse["count"], dtype).ravel()
            result[indices] = self.view(sparse["values"], sparse["count"], "<f4", 3)
        self.vectors[key] = result
        return result

    def binds(self):
        extensions = self.document.get("extensions", {})
        if legacy := extensions.get("VRM"):
            groups = legacy.get("blendShapeMaster", {}).get("blendShapeGroups", [])
            for group in groups:
                yield group["name"], group.get("isBinary", False), [
                    ("mesh", bind["mesh"], bind["index"], bind["weight"] / 100)
                    for bind in group.get("binds", [])]
        elif modern := extensions.get("VRMC_vrm"):
            for group in modern.get("expressions", {}).values():
                for name, item in group.items():
                    yield name, item.get("isBinary", False), [
                        ("node", bind["node"], bind["index"], bind["weight"])
                        for bind in item.get("morphTargetBinds", [])]
        else:
            raise ValueError("文件没有作者的 VRM 扩展")

    def primitives(self):
        # VTK glTF imports the default scene depth first with a LIFO node stack,
        # and adds actors in primitive order per node (ImportArmature is off).
        nodes, meshes = self.document["nodes"], self.document["meshes"]
        stack = list(self.document["scenes"][self.document.get("scene", 0)]["nodes"])
        while stack:
            key = stack.pop()
            node = nodes[key]
            if "mesh" in node:
                mesh = node["mesh"]
                for primitive in meshes[mesh]["primitives"]:
                    yield key, mesh, primitive
            stack.extend(node.get("children", []))


class FacialMorphs:
    def __init__(self, source, actors):
        self.applied, self.expressions, self.channels = {}, {}, {}
        grouped = defaultdict(list)
        primitives = list(source.primitives())
        if len(primitives) != len(actors):
            raise ValueError("无法将此 VRM 的作者网格可靠对应到场景")
        for i, (node, mesh, primitive) in enumerate(primitives):
            if primitive.get("targets"):
                grouped["node", node].append(i)
                grouped["mesh", mesh].append(i)
        for label, binary, bindings in source.binds():
            updates = []
            for scope, key, target, weight in bindings:
                for i in grouped[scope, key]:
                    primitive = primitives[i][2]
                    shape = primitive["targets"][target]
                    if i not in self.channels:
                        poly = actors[i].GetMapper().GetInput()
                        points = poly.GetPoints().GetData()
                        normals = poly.GetPointData().GetNormals()
                        position = vtk_to_numpy(points)
                        # Never apply another primitive's offsets if importer geometry differs.
                        if not np.array_equal(position, source.vectors_at(primitive["attributes"]["POSITION"])):
                            continue
                        # Several scene nodes can share a mesh; copy only these arrays.
                        local = vtkPolyData()
                        local.ShallowCopy(poly)
                        vertices = poly.GetPoints().NewInstance()
                        vertices.DeepCopy(poly.GetPoints())
                        local.SetPoints(vertices)
                        self.channels[i] = [(vertices.GetData(), position.copy())]
                        if normals is not None:
                            directions = normals.NewInstance()
                            directions.DeepCopy(normals)
                            local.GetPointData().SetNormals(directions)
                            self.channels[i].append((directions, vtk_to_numpy(normals).copy()))
                        actors[i].GetMapper().SetInputData(local)
                    if "POSITION" in shape:
                        updates.append((i, 0, source.vectors_at(shape["POSITION"]), weight))
                    if "NORMAL" in shape and len(self.channels[i]) > 1:
                        updates.append((i, 1, source.vectors_at(shape["NORMAL"]), weight))
            if updates:
                self.expressions[label] = (binary, updates)

    def apply(self, weights):
        if weights == self.applied:
            return
        self.applied = dict(weights)
        outputs = {i: [base.copy() for _, base in channels] for i, channels in self.channels.items()}
        for label, (binary, updates) in self.expressions.items():
            weight = weights.get(label, 0)
            if binary:
                weight = int(weight > .5)
            if weight:
                for actor, channel, offsets, amount in updates:
                    outputs[actor][channel] += offsets * (weight * amount)
        for i, output in outputs.items():
            for (array, _), values in zip(self.channels[i], output):
                np.copyto(vtk_to_numpy(array), values)
                array.Modified()


def preserve_texture_coordinates(actor):
    # vtkAssembly replaces the actor's property keys when it draws a part.
    # Carry the importer's own texture transform into this actor's UVs first.
    key = vtkProp.GENERAL_TEXTURE_TRANSFORM()
    keys = actor.GetPropertyKeys()
    geom = actor.GetMapper().GetInput()
    coordinates = geom.GetPointData().GetTCoords()
    if keys is None or not key.Has(keys) or coordinates is None:
        return
    transform = np.array([key.Get(keys, i) for i in range(16)]).reshape(4, 4)
    original = vtk_to_numpy(coordinates)
    uv = coordinates.NewInstance()
    uv.DeepCopy(coordinates)
    np.copyto(vtk_to_numpy(uv), original @ transform[:2, :2].T + transform[:2, 3])
    copy = vtkPolyData()
    copy.ShallowCopy(geom)
    copy.GetPointData().SetTCoords(uv)
    actor.GetMapper().SetInputData(copy)
    key.Remove(keys)


def preserve_unlit_blend_alpha(source, actors):
    materials = source.document.get("materials", ())
    for actor, (_, _, primitive) in zip(actors, source.primitives()):
        if "material" not in primitive:
            continue
        material = materials[primitive["material"]]
        prop = actor.GetProperty()
        if (material.get("alphaMode") != "BLEND"
                or "KHR_materials_unlit" not in material.get("extensions", {})
                or prop.GetLighting() or prop.GetTexture("albedoTex") is None
                or "COLOR_0" in primitive["attributes"]
                or actor.GetMapper().GetInput().GetPointData().GetTCoords() is None):
            continue
        # VTK's unlit PBR shader samples albedo RGB but ignores its alpha.
        # Use the same texture and UV as that shader, before its discard and
        # blend passes. Recompute from the material factor, not from a possibly
        # already-multiplied fragment alpha. Keep the original unlit color.
        tag = "//VTK::TCoord::Impl"
        actor.GetShaderProperty().AddFragmentShaderReplacement(
            tag, True, "gl_FragData[0].a = opacityUniform * texture(albedoTex, tcoordVCVSOutput).a;\n" + tag, False)


def open_vrm(window, path):
    try:
        source = MorphSource(path)
        stream = vtkFileResourceStream()
        if not stream.Open(str(path)):
            raise ValueError("无法打开此 VRM")
        importer = vtkGLTFImporter()
        importer.SetStream(stream)
        importer.SetStreamIsBinary(True)
        importer.SetRenderWindow(window)
        importer.SetCamera(-1)
        if not importer.Update():
            raise ValueError("渲染器不能读取此 VRM")
        collection = importer.GetImportedActors()
        actors = [collection.GetItemAsObject(i) for i in range(collection.GetNumberOfItems())]
        for actor in actors:
            preserve_texture_coordinates(actor)
        avatar = FacialMorphs(source, actors)
        preserve_unlit_blend_alpha(source, actors)
        return importer, actors, avatar
    except (IndexError, KeyError, struct.error) as error:
        raise ValueError("无法读取此 VRM 的作者网格或表情") from error
