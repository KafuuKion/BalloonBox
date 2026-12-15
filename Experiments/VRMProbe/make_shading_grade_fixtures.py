#!/usr/bin/env python3
"""Generate VRM 0.x grading panels with an asymmetric red mask and rate controls."""

import argparse
from pathlib import Path
import sys

sys.dont_write_bytecode = True
from make_photo_fixtures import encode, set_legacy_extension
from make_shading_shift_fixtures import panel


def grade_panel(rate, include_map=True):
    document, binary = panel(with_texture=True)
    set_legacy_extension(document)
    document["materials"][0].pop("extensions")
    floats = {"_ShadeShift": 0.1, "_ShadeToony": 0.8}
    if rate is not None:
        floats["_ShadingGradeRate"] = rate
    document["extensions"]["VRM"]["materialProperties"] = [{
        "name": "Grade",
        "shader": "VRM/MToon",
        "floatProperties": floats,
        "vectorProperties": {
            "_Color": [0.95, 0.9, 0.86, 1],
            "_ShadeColor": [0.27, 0.32, 0.64, 1],
            "_MainTex_ST": [0.8, 0.9, 0.15, 0.06],
        },
        "textureProperties": {"_ShadingGradeTexture": 0} if include_map else {},
    }]
    return encode(document, binary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    for name, rate in (("grade-default", None), ("grade-half", 0.5), ("grade-off", 0.0)):
        (output / f"{name}.vrm").write_bytes(grade_panel(rate))
    (output / "grade-no-map.vrm").write_bytes(grade_panel(None, include_map=False))


if __name__ == "__main__":
    main()
