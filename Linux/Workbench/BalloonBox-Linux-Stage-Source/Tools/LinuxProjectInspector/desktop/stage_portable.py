"""Collect a .bbstage copy and its exact original dependencies, off the UI thread."""
import ctypes
import errno
import hashlib
from itertools import count
import json
import os
from pathlib import Path
import struct
import subprocess
import sys

from stage_gltf_source import external_gltf, gltf_identity
from stage_vrm_motion import motion_frames


class SourceMismatch(ValueError):
    pass


def confirm_identity(actual, expected):
    if expected and actual != expected:
        raise SourceMismatch("原文件与场景记录不符，请先重联同一份原件。")


def copy_original(source, destination, expected):
    identity = hashlib.sha256()
    with source.open("rb") as origin:
        destination.parent.mkdir(parents=True, exist_ok=True)
        with destination.open("xb") as output:
            while chunk := origin.read(1024 * 1024):
                output.write(chunk)
                identity.update(chunk)
    actual = identity.hexdigest()
    confirm_identity(actual, expected)
    return actual


def copy_gltf(source, destination, expected):
    raw, resources = external_gltf(source)
    destination.parent.mkdir(parents=True)
    with destination.open("xb") as file:
        file.write(raw)
    for relative, origin in dict(resources).items():
        copy_original(origin, destination.parent / relative, None)
    actual = gltf_identity(destination)
    confirm_identity(actual, expected)
    return actual


def check_self_contained(path):
    """Do not make a successful-looking folder with nonportable model dependencies."""
    if path.suffix.lower() == ".usdz":
        from pxr import Sdf, UsdUtils

        layers, assets, missing = UsdUtils.ComputeAllDependencies(Sdf.AssetPath(str(path)))
        package = str(path)
        sources = [layer.realPath for layer in layers] + list(assets)
        if missing or not layers or any(x != package and not x.startswith(package + "[") for x in sources):
            raise ValueError("此 USDZ 有包外资源；请先准备独立的 USDZ。")
    else:  # Existing Stage types GLB, VRM and VRMA all have a binary glTF container.
        with path.open("rb") as stream:
            header = stream.read(20)
            if len(header) != 20:
                raise ValueError("无法读取三维原件。")
            magic, version, size, length, kind = struct.unpack("<4sIII4s", header)
            if (magic, version, kind) != (b"glTF", 2, b"JSON") or length > size - 20:
                raise ValueError("无法读取三维原件。")
            content = json.loads(stream.read(length))
        for key in ("images", "buffers"):
            if any(not item.get("uri", "data:").startswith("data:") for item in content.get(key, [])):
                raise ValueError("此三维文件有外链图像或几何，请先存成内嵌原件。")


def reserve_folder(parent, name):
    index = 1
    while True:
        folder = parent / (name if index == 1 else f"{name} ({index})")
        try:
            folder.mkdir(mode=0o700)
            return folder
        except FileExistsError:
            index += 1


def publish_folder(staging, name):
    # Linux renameat2(RENAME_NOREPLACE): do not replace even an empty
    # destination created by another application while we were collecting.
    rename = getattr(ctypes.CDLL(None, use_errno=True), "renameat2", None)
    if rename is None:
        raise OSError("当前系统不支持安全发布可携副本。")
    rename.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint)
    rename.restype = ctypes.c_int
    cwd, no_replace = -100, 1  # AT_FDCWD, RENAME_NOREPLACE
    original = os.fsencode(staging)
    for index in count(1):
        destination = staging.parent / (name if index == 1 else f"{name} ({index})")
        if rename(cwd, original, cwd, os.fsencode(destination), no_replace) == 0:
            return destination
        error = ctypes.get_errno()
        if error == errno.EEXIST:
            continue
        if error in (errno.ENOSYS, errno.EOPNOTSUPP, errno.EINVAL):
            raise OSError("此文件系统不支持安全发布文件夹。可先导出到本机目录，再移动整个副本。")
        raise OSError(error, os.strerror(error), destination)


def collect(folder, name, codec, document):
    memo = {}
    packaged_models = {}
    missing_motion = set()
    def include(record, group, *, source=None, model=False, label=None):
        logical = Path(record["asset"])
        origin = Path(source) if source else logical
        expected = record.get("sourceSHA256")
        key = group, origin, logical.name, expected
        try:
            shared = packaged_models.get((logical.name, expected)) if group == "Models" else None
            if key not in memo and shared is not None:
                # Keep the displayed filename. The second source must
                # still exist and match before referencing the packed copy.
                if model and logical.suffix.lower() == ".gltf":
                    actual = gltf_identity(origin)
                else:
                    with origin.open("rb") as original:
                        actual = hashlib.file_digest(original, "sha256").hexdigest()
                confirm_identity(actual, expected)
                memo[key] = shared, expected
            if key not in memo:
                destination = folder / "Assets" / group / str(len(memo) + 1) / logical.name
                separate_gltf = model and logical.suffix.lower() == ".gltf"
                try:
                    digest = (copy_gltf(origin, destination, expected) if separate_gltf
                              else copy_original(origin, destination, expected))
                except (FileNotFoundError, SourceMismatch) as error:
                    if group != "Animations" or not expected:
                        raise
                    # The optional editing source can be missing even if a
                    # different file is now at its old path. Never publish the
                    # unverified bytes copied to this private staging file.
                    if isinstance(error, SourceMismatch):
                        destination.unlink()
                    # The saved pose is independent of that source. Keep the
                    # original fingerprint for exact re-link on the new machine.
                    destination = folder / "Assets" / "Missing Animations" / str(len(memo) + 1) / logical.name
                    digest = expected
                    missing_motion.add(logical.name)
                else:
                    if model and not separate_gltf:
                        check_self_contained(destination)
                    if group == "Models":
                        packaged_models[logical.name, digest] = destination
                memo[key] = destination, digest
            path, digest = memo[key]
        except FileNotFoundError as error:
            raise ValueError(f"找不到「{label or logical.name}」。请先找回原件，再导出副本。") from error
        except ValueError as error:
            raise ValueError(f"「{label or logical.name}」：{error}") from error
        record.update(asset=str(path), sourceSHA256=digest)

    for item in document["objects"]:
        include(item, "Models", model=True, label=item.get("displayName"))
        for motion in motion_frames(item).values():
            include(motion, "Animations", model=True)
    if environment := document.get("environmentLight"):
        include(environment, "Lighting")
    if photo := document.get("background"):
        include(photo, "Background", source=photo.pop("resolvedOriginal"))
        if depth := photo.get("depthEdit"):
            include(depth, "Depth", source=depth.pop("resolvedOriginal"))
    target = folder / (name + ".bbstage")
    encoded = subprocess.check_output([codec, "encode", str(target)],
                                      input=json.dumps(document).encode(), stderr=subprocess.PIPE)
    with target.open("xb") as output:
        output.write(encoded)
    return target.name, sorted(missing_motion)


def main():
    staging, name, codec = sys.argv[1:]
    try:
        filename, missing_motion = collect(Path(staging), name, codec, json.load(sys.stdin))
        print(json.dumps({"filename": filename, "missingMotion": missing_motion}))
    except (OSError, ValueError, subprocess.CalledProcessError, ImportError) as error:
        print(json.dumps({"error": str(error)}))
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
