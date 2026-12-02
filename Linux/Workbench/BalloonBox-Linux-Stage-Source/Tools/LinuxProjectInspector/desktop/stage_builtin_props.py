"""Bundled, versioned static props; never substitute an external model."""
from hashlib import sha256
from pathlib import Path

PRESETS = {"box-100-v1": "方盒", "sphere-100-v1": "球体", "cylinder-100-v1": "圆柱"}


def original_path(key):
    return Path(__file__).with_name("builtin-props") / (key + ".glb")


def restore_builtin_paths(rows):
    for row in rows:
        tag = row.get("builtinProp")
        if tag in PRESETS and not Path(row["asset"]).is_file():
            source = original_path(tag)
            try:
                digest = sha256(source.read_bytes()).hexdigest()
            except OSError:
                continue
            if digest == row.get("sourceSHA256"):
                row["asset"] = str(source)
