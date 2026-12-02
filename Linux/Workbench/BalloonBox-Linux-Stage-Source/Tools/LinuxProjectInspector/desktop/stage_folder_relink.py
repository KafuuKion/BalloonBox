"""Find exactly matching originals without occupying the native viewport."""
from functools import cache
from hashlib import file_digest
import json
import os
from pathlib import Path
import sys

from stage_gltf_source import gltf_identity


def folder_paths(folder):
    for root, directories, names in os.walk(folder, followlinks=False):
        directories.sort()
        for name in sorted(names):
            path = Path(root, name)
            if not path.is_symlink() and path.is_file():
                yield path


def relocated_type(path):
    return ".depth-edit.json" if path.name.lower().endswith(".depth-edit.json") else path.suffix.lower()


def relocated_sources(paths, candidates, identity, *, folder=False):
    needed = {}
    for item in candidates:
        needed.setdefault(relocated_type(Path(item["asset"])), set()).add(item["sourceSHA256"])
    if not needed:
        return {}
    total = sum(map(len, needed.values()))
    found = {}
    for raw in paths:
        path = Path(raw)
        kind = relocated_type(path)
        if not (wanted := needed.get(kind)):
            continue
        try:
            digest = identity(path)
        except (OSError, ValueError):
            continue
        if digest in wanted:
            key = kind, digest
            if folder:
                # Content proves identity, not which of several copies to link.
                found[key] = None if key in found else path
            else:
                found[key] = path
                wanted.remove(digest)
                if len(found) == total:
                    break
    return found


def file_identity(path):
    if path.suffix.lower() == ".gltf":
        return gltf_identity(path)
    with path.open("rb") as contents:
        return file_digest(contents, "sha256").hexdigest()


def run():
    request = json.load(sys.stdin)

    @cache  # One read for multiple instances from a single linked path.
    def identity(path):
        try:
            return file_identity(path)
        except (OSError, ValueError):
            return None

    def needs_recovery(record):
        return identity(Path(record["asset"])) != record["sourceSHA256"]

    models = request["candidates"]
    if "sceneResources" in request:
        models = [item for item in models if item.get("unavailable") or needs_recovery(item)]
    wanted = models + [item for item in request.get("sceneResources", [])
                      if "motionField" not in item or needs_recovery(item)]
    found = relocated_sources(folder_paths(request["relocatedFolder"]), wanted, file_identity, folder=True)
    print(json.dumps({"matches": [(kind, digest, str(path) if path is not None else None)
                                 for (kind, digest), path in found.items()],
                      "unavailableModelIds": [item["id"] for item in models]}))


if __name__ == "__main__":
    run()
