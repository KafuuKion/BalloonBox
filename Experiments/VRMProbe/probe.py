"""Inspect a VRM GLB and measure one vertex after a morph and a manual joint edit."""

import argparse
import json
import math
from pathlib import Path
import struct

import numpy as np


COMPONENTS = {5120: "i1", 5121: "u1", 5122: "<i2", 5123: "<u2", 5125: "<u4", 5126: "<f4"}
WIDTHS = {"VEC3": 3, "VEC4": 4, "MAT4": 16}


def read_glb(path):
    data = path.read_bytes()
    if len(data) < 20 or struct.unpack_from("<4sII", data) != (b"glTF", 2, len(data)):
        raise ValueError("Expected a complete glTF 2.0 binary container")
    chunks = {}
    offset = 12
    while offset < len(data):
        length, kind = struct.unpack_from("<I4s", data, offset)
        begin = offset + 8
        offset = begin + length
        if length % 4 or offset > len(data) or kind in chunks:
            raise ValueError("Invalid GLB chunk")
        chunks[kind] = memoryview(data)[begin:offset]
    if next(iter(chunks)) != b"JSON":
        raise ValueError("The GLB must start with a JSON chunk")
    return json.loads(chunks[b"JSON"].tobytes()), chunks.get(b"BIN\x00", b"")


def item(sequence, index):
    if not isinstance(index, int) or not 0 <= index < len(sequence):
        raise ValueError(f"Index {index} is outside a collection of {len(sequence)} entries")
    return sequence[index]


def read_avatar(document):
    extensions = document.get("extensions", {})
    if (avatar := extensions.get("VRMC_vrm")) is not None:
        if avatar.get("specVersion") != "1.0":
            raise ValueError("Expected VRMC_vrm specVersion 1.0")
        bones = {name: bone["node"] for name, bone in avatar["humanoid"]["humanBones"].items()}
        expressions = avatar.get("expressions", {})
        return "1.0", avatar["meta"], bones, {**expressions.get("preset", {}), **expressions.get("custom", {})}
    if (avatar := extensions.get("VRM")) is not None:
        bones = {bone["bone"]: bone["node"] for bone in avatar["humanoid"]["humanBones"]}
        expressions = {}
        for group in avatar.get("blendShapeMaster", {}).get("blendShapeGroups", []):
            preset = group.get("presetName")
            name = preset if preset and preset != "unknown" else group["name"]
            expressions[name] = {**group, "morphTargetBinds": group.get("binds", [])}
        return "0.x", avatar["meta"], bones, expressions
    raise ValueError("No VRM avatar extension found")


class VertexProbe:
    def __init__(self, document, binary):
        self.document = document
        self.binary = binary
        self.nodes = document["nodes"]
        self.parents = {}
        for parent, node in enumerate(self.nodes):
            for child in node.get("children", []):
                item(self.nodes, child)
                if child in self.parents:
                    raise ValueError("A node has more than one parent")
                self.parents[child] = parent

    def view(self, index, offset, count, width, component, packed=False):
        view = item(self.document["bufferViews"], index)
        buffer = item(self.document["buffers"], view["buffer"])
        if view["buffer"] != 0 or "uri" in buffer:
            raise ValueError("Vertex probe needs a buffer stored in the GLB")
        if "EXT_meshopt_compression" in view.get("extensions", {}):
            raise ValueError("Vertex probe needs an uncompressed buffer view")
        dtype = np.dtype(COMPONENTS[component])
        element_bytes = width * dtype.itemsize
        stride = element_bytes if packed else view.get("byteStride", element_bytes)
        view_offset = view.get("byteOffset", 0)
        view_length = view["byteLength"]
        if (offset < 0 or count <= 0 or stride < element_bytes or view_offset < 0
                or offset + (count - 1) * stride + element_bytes > view_length
                or view_offset + view_length > min(buffer["byteLength"], len(self.binary))):
            raise ValueError("Accessor exceeds its buffer view")
        return np.ndarray((count, width), dtype, buffer=self.binary, offset=view_offset + offset,
                          strides=(stride, dtype.itemsize))

    def value(self, accessor_index, element):
        accessor = item(self.document["accessors"], accessor_index)
        width = WIDTHS[accessor["type"]]
        count = accessor["count"]
        component = accessor["componentType"]
        if not 0 <= element < count:
            raise ValueError("Element is outside its accessor")
        value = np.zeros(width, dtype=COMPONENTS[component])
        if "bufferView" in accessor:
            value = self.view(accessor["bufferView"], accessor.get("byteOffset", 0), count, width, component)[element]
        if sparse := accessor.get("sparse"):
            indices = sparse["indices"]
            sparse_count = sparse["count"]
            index_data = self.view(indices["bufferView"], indices.get("byteOffset", 0), sparse_count, 1,
                                   indices["componentType"], packed=True).ravel()
            row = int(np.searchsorted(index_data, element))
            if row < sparse_count and index_data[row] == element:
                values = sparse["values"]
                value = self.view(values["bufferView"], values.get("byteOffset", 0), sparse_count, width, component,
                                  packed=True)[row]
        if accessor.get("normalized", False):
            return np.maximum(value.astype(float) / np.iinfo(value.dtype).max, -1)
        return value

    def world_matrix(self, index, posed_bone, angle):
        transform = np.eye(4)
        ancestry = set()
        while index is not None:
            if index in ancestry:
                raise ValueError("Cyclic node hierarchy")
            ancestry.add(index)
            node = item(self.nodes, index)
            local_angle = angle if index == posed_bone else 0
            transform = local_matrix(node, local_angle) @ transform
            index = self.parents.get(index)
        return transform

    def vertex(self, node_index, primitive_index, vertex_index, morph_weights, posed_bone=None, angle=0):
        node = item(self.nodes, node_index)
        mesh = item(self.document["meshes"], node["mesh"])
        primitive = item(mesh["primitives"], primitive_index)
        if "KHR_draco_mesh_compression" in primitive.get("extensions", {}):
            raise ValueError("Vertex probe needs an uncompressed primitive")
        attributes = primitive["attributes"]
        position = self.value(attributes["POSITION"], vertex_index).astype(float)
        for target_index, weight in morph_weights.items():
            target = item(primitive.get("targets", []), target_index)
            if "POSITION" in target:
                position += weight * self.value(target["POSITION"], vertex_index)
        homogeneous = np.append(position, 1)
        if "skin" not in node:
            return (self.world_matrix(node_index, posed_bone, angle) @ homogeneous)[:3]

        skin = item(self.document["skins"], node["skin"])
        result = np.zeros(4)
        weight_sum = 0
        for name, attribute in attributes.items():
            if not name.startswith("JOINTS_"):
                continue
            joints = self.value(attribute, vertex_index)
            weights = self.value(attributes["WEIGHTS_" + name.removeprefix("JOINTS_")], vertex_index)
            for joint_index, weight in zip(joints, weights, strict=True):
                if weight == 0:
                    continue
                joint_index = int(joint_index)
                joint = item(skin["joints"], joint_index)
                inverse_bind = np.eye(4)
                if "inverseBindMatrices" in skin:
                    inverse_bind = self.value(skin["inverseBindMatrices"], joint_index).reshape((4, 4), order="F")
                result += weight * (self.world_matrix(joint, posed_bone, angle) @ inverse_bind @ homogeneous)
                weight_sum += weight
        if weight_sum <= 0:
            raise ValueError("The selected skinned vertex has no joint weight")
        return result[:3] / weight_sum


def local_matrix(node, angle):
    if "matrix" in node:
        if angle:
            raise ValueError("The selected joint uses a matrix instead of a TRS rotation")
        return np.array(node["matrix"]).reshape((4, 4), order="F")
    x, y, z, w = node.get("rotation", [0, 0, 0, 1])
    rotation = np.array([
        [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
        [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
        [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
    ])
    if angle:
        c, s = math.cos(angle), math.sin(angle)
        rotation = rotation @ np.array([[c, -s, 0], [s, c, 0], [0, 0, 1]])
    transform = np.eye(4)
    transform[:3, :3] = rotation * node.get("scale", [1, 1, 1])
    transform[:3, 3] = node.get("translation", [0, 0, 0])
    return transform


def expression_weights(version, expression, node_index, mesh_index, strength):
    strength = min(1, max(0, strength))
    if expression.get("isBinary"):
        strength = float(strength > 0.5)
    key, reference, divisor = ("node", node_index, 1) if version == "1.0" else ("mesh", mesh_index, 100)
    weights = {}
    for bind in expression.get("morphTargetBinds", []):
        if bind[key] == reference:
            index = bind["index"]
            weights[index] = weights.get(index, 0) + strength * bind["weight"] / divisor
    if not weights:
        raise ValueError("The selected expression has no morph binding on this node")
    return weights


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("file", type=Path)
    parser.add_argument("--node", type=int, help="glTF node index for vertex measurement")
    parser.add_argument("--primitive", type=int, default=0)
    parser.add_argument("--vertex", type=int, default=0)
    parser.add_argument("--expression")
    parser.add_argument("--weight", type=float, default=1)
    parser.add_argument("--bone", help="VRM humanoid bone name")
    parser.add_argument("--rotate-z", type=float, default=0, help="local joint rotation in degrees")
    args = parser.parse_args()
    if (args.node is None and (args.expression or args.bone)) or (args.rotate_z and not args.bone):
        parser.error("Expression and bone edits need --node, and --rotate-z needs --bone")
    if not math.isfinite(args.weight) or not math.isfinite(args.rotate_z):
        parser.error("Weight and rotation must be finite")
    try:
        document, binary = read_glb(args.file)
        version, metadata, bones, expressions = read_avatar(document)
        nodes = document["nodes"]
        result = {
            "vrm": version,
            "meta": metadata,
            "bones": bones,
            "morphBindings": {name: definition["morphTargetBinds"] for name, definition in expressions.items()
                              if definition.get("morphTargetBinds")},
            "meshNodes": {i: {"mesh": node["mesh"], "skin": node.get("skin")} for i, node in enumerate(nodes)
                          if "mesh" in node},
        }
        if args.node is not None:
            probe = VertexProbe(document, binary)
            node = item(nodes, args.node)
            weights = expression_weights(version, expressions[args.expression], args.node, node["mesh"],
                                         args.weight) if args.expression else {}
            bone = bones[args.bone] if args.bone else None
            angle = math.radians(args.rotate_z)
            selection = (args.node, args.primitive, args.vertex)
            result["vertexInModelSpace"] = {
                "rest": probe.vertex(*selection, {}).tolist(),
                "expressionOnly": probe.vertex(*selection, weights).tolist(),
                "poseOnly": probe.vertex(*selection, {}, bone, angle).tolist(),
                "expressionAndPose": probe.vertex(*selection, weights, bone, angle).tolist(),
            }
        print(json.dumps(result, ensure_ascii=False, indent=2, allow_nan=False))
    except (OSError, ValueError, TypeError, KeyError, AttributeError, struct.error) as error:
        parser.exit(1, f"{args.file}: {error}\n")


if __name__ == "__main__":
    main()
