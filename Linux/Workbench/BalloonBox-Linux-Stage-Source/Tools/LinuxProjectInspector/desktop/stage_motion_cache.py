"""Regenerable Motion meshes for exact, self-contained models in the system cache."""
from hashlib import file_digest
import json
import os
from pathlib import Path
import shutil
import struct
from tempfile import TemporaryDirectory


def self_contained_glb(path):
    if path.suffix.lower() != ".glb":
        return False
    try:
        with path.open("rb") as source:
            marker, version, total, count, kind = struct.unpack("<4sIII4s", source.read(20))
            if (marker, version, kind) != (b"glTF", 2, b"JSON") or count > total - 20:
                return False
            doc = json.loads(source.read(count))
        # Other files can change while the GLB itself stays byte-identical.
        return not any(uri and not uri.startswith("data:") for name in ("buffers", "images")
                       for item in doc.get(name, ()) if (uri := item.get("uri")))
    except (OSError, TypeError, ValueError, AttributeError, struct.error):
        return False


def shareable_motion_source(path):
    if path.suffix.lower() != ".usdz":
        return self_contained_glb(path)
    # A byte-identical USDZ can still refer outside the package. Reuse the
    # same OpenUSD dependency test as portable scene export, rather than let
    # an old proxy hide changes to those files. Linked models remain usable.
    from stage_portable import check_self_contained

    try:
        check_self_contained(path)
    except (ImportError, OSError, RuntimeError, ValueError):
        return False
    return True


def checksum(path):
    with path.open("rb") as stream:
        return file_digest(stream, "sha256").hexdigest()


def cached_motion(entry, directory, key):
    try:
        slots = json.loads((entry / "slots.json").read_text())
        if not isinstance(slots, list) or not slots:
            return None
        paths = []
        for i, digest in enumerate(slots):
            if digest is None:
                paths.append(None)
                continue
            target = directory / f"{key}-motion-{i}.vtp"
            shutil.copyfile(entry / f"{i}.vtp", target)
            if checksum(target) != digest:
                return None
            paths.append(str(target))
        return paths if any(paths) else None
    except (OSError, TypeError, ValueError):
        return None


def working_set(root, version, current_sources):
    # Rendering holds session-local copies. Let the latest Motion preparation
    # replace this small working set without invalidating another open window.
    try:
        root.mkdir(mode=0o700, parents=True, exist_ok=True)
        cache = root / version
        cache.mkdir(mode=0o700, exist_ok=True)
        for previous in root.iterdir():
            if previous != cache and previous.name.startswith("motion-") and "-vtk-" in previous.name:
                shutil.rmtree(previous, ignore_errors=True)
        for entry in cache.iterdir():
            if (entry.name not in current_sources and len(entry.name) == 64
                    and all(c in "0123456789abcdef" for c in entry.name)):
                shutil.rmtree(entry, ignore_errors=True)
        return cache
    except OSError:
        return None


def remember_motion(entry, paths):
    if not any(paths):
        return paths
    try:
        entry.mkdir(mode=0o700, parents=True, exist_ok=True)
        # Mappers get only complete files. Publish the list last; a crash or
        # concurrent writer can at most leave a cache miss, not a scene edit.
        with TemporaryDirectory(prefix=".bb-prepared-", dir=entry) as folder:
            transient = Path(folder)
            slots = []
            for i, name in enumerate(paths):
                if name is None:
                    slots.append(None)
                    continue
                file = transient / f"{i}.vtp"
                shutil.copyfile(name, file)
                slots.append(checksum(file))
                os.replace(file, entry / file.name)
            manifest = transient / "slots.json"
            manifest.write_text(json.dumps(slots))
            os.replace(manifest, entry / manifest.name)
    except OSError:
        return paths  # No cache space/write access: keep today's usable result.
    return paths
