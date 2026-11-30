#!/usr/bin/env python3
"""Compose the static comparison from two native BalloonBox saves."""

import argparse
import json
from pathlib import Path


def asset_record(project_path, specification):
    project = json.loads(project_path.read_text(encoding="utf-8"))
    matches = [record for record in project["objects"]
               if record.get("kind") == "usdBalloon"
               and (record.get("resource") or {}).get("sha256") == specification["sha256"]]
    if project.get("format") != "balloonbox.scene" or len(matches) != 1:
        raise ValueError(f"{project_path}: need exactly one matching imported balloon")
    return dict(matches[0], position=specification["position"], rotationDegrees=[0, 0, 0], fixed=True)


def camera_view(view):
    camera = {key: view[key] for key in ("focus", "yaw", "tilt", "distance")}
    camera["equivalentFocalLengthMM"] = view["focalLength"]
    return {"id": view["key"], "name": view["name"], "camera": camera}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("open_project", type=Path)
    parser.add_argument("tied_project", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()

    recipe = json.loads(Path(__file__).with_name("recipe.json").read_text(encoding="utf-8"))
    opened = asset_record(args.open_project, recipe["open"])
    tied = asset_record(args.tied_project, recipe["tied"])
    if opened["id"] == tied["id"]:
        parser.error("the source saves use the same object ID")
    views = [camera_view(view) for view in recipe["cameras"]]
    project = {
        "format": "balloonbox.scene",
        "version": 1,
        "isPaused": True,
        "selectedID": opened["id"],
        "objects": [tied, opened],
        "camera": views[0]["camera"],
        "cameraViews": views,
    }
    with args.destination.open("x", encoding="utf-8") as output:
        json.dump(project, output, ensure_ascii=False, indent=2)
        output.write("\n")


if __name__ == "__main__":
    main()
