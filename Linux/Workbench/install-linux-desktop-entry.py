#!/usr/bin/env python3
"""Register the Linux workbench and the read-only project preview as Open With actions."""
from argparse import ArgumentParser
import os
from pathlib import Path
from shutil import which
import subprocess


STAGE_ID = "com.balloonbox.LinuxStage"
PREVIEW_ID = "com.balloonbox.ProjectPreview"
PROJECT_TYPES = "application/x-balloonbox-project;application/x-balloonbox-project+gzip;"
MIME = """<?xml version="1.0" encoding="UTF-8"?>
<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
  <mime-type type="application/x-balloonbox-stage">
    <comment>BalloonBox independent static stage</comment>
    <sub-class-of type="application/json"/>
    <glob pattern="*.bbstage"/>
  </mime-type>
  <mime-type type="application/x-balloonbox-stage+gzip">
    <comment>BalloonBox compressed static stage</comment>
    <sub-class-of type="application/gzip"/>
    <glob pattern="*.bbstagegz"/>
  </mime-type>
  <mime-type type="application/x-balloonbox-project">
    <comment>BalloonBox project</comment>
    <glob pattern="*.bbproj"/>
  </mime-type>
  <mime-type type="application/x-balloonbox-project+gzip">
    <comment>BalloonBox compressed project</comment>
    <glob pattern="*.bbprojgz"/>
  </mime-type>
  <mime-type type="model/vnd.usdz+zip">
    <comment>USDZ model</comment>
    <sub-class-of type="application/zip"/>
    <glob pattern="*.usdz"/>
  </mime-type>
  <mime-type type="application/x-balloonbox-vrm">
    <comment>VRM avatar</comment>
    <sub-class-of type="model/gltf-binary"/>
    <glob pattern="*.vrm"/>
  </mime-type>
</mime-info>
"""


def quote_exec(argument):
    # Exec quoting and .desktop string escaping are separate layers.
    inner = argument.replace("%", "%%")
    quoted = '"' + "".join("\\" + c if c in '\\"$`' else c for c in inner) + '"'
    return desktop_string(quoted)


def desktop_string(value):
    return value.replace("\\", "\\\\").replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t")


def tool_path(value):
    path = which(value)
    if not path:
        raise SystemExit(f"找不到已配置的 {value}；请先准备独立工作台环境。")
    return str(Path(path).absolute())


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--remove", action="store_true", help="remove only the two BalloonBox entries and their MIME declarations")
    args = parser.parse_args()
    home = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share")
    applications, mime = home / "applications", home / "mime"
    stage, preview = (applications / (identifier + ".desktop") for identifier in (STAGE_ID, PREVIEW_ID))
    package = mime / "packages" / (STAGE_ID + ".xml")
    mime_update = tool_path("update-mime-database")
    menu_update = tool_path("update-desktop-database")

    if args.remove:
        stage.unlink(missing_ok=True)
        preview.unlink(missing_ok=True)
        package.unlink(missing_ok=True)
    else:
        root = Path(__file__).resolve().parent
        qt = tool_path(os.environ.get("BB_QT_PYTHON", "/usr/bin/python3"))
        vtk = tool_path(os.environ.get("BB_VTK_PYTHON", qt))
        swift = tool_path(os.environ.get("BB_SWIFT", "swift"))
        common = ["env", f"BB_QT_PYTHON={qt}", f"BB_SWIFT={swift}"]
        if build := os.environ.get("BB_BUILD_DIR"):
            common.append(f"BB_BUILD_DIR={Path(build).absolute()}")
        command = [*common, f"BB_VTK_PYTHON={vtk}"]
        if pose_tool := os.environ.get("BB_VRM_POSE_TOOL"):
            command.append(f"BB_VRM_POSE_TOOL={Path(pose_tool).expanduser().absolute()}")
        stage_command = command
        if depth_python := os.environ.get("PYTHON"):
            stage_command = [*command, f"PYTHON={tool_path(depth_python)}"]
        launch = " ".join(map(quote_exec, [*stage_command, str(root / "launch-workbench-files.sh")])) + " %F"
        preview_launch = " ".join(map(quote_exec, [*command, str(root / "launch-project-preview.sh")])) + " %f"
        # The repository already contains the byte-identical BalloonSpace icon.
        asset = root.parents[1] / "Sources/BalloonBox/Resources/MenuBarIcon@2x.png"
        icon = desktop_string(str(asset)) if asset.is_file() else "applications-graphics"
        stage_entry = f"""[Desktop Entry]
Type=Application
Name=BalloonBox Linux Stage
Name[zh_CN]=BalloonBox 静态摆位
Comment=Open a portable stage or import local 3D models
Exec={launch}
Icon={icon}
Terminal=false
Categories=Graphics;3DGraphics;
MimeType=application/x-balloonbox-stage;application/x-balloonbox-stage+gzip;model/gltf-binary;model/vnd.usdz+zip;application/x-balloonbox-vrm;
"""
        preview_entry = f"""[Desktop Entry]
Type=Application
Name=BalloonBox Project Preview
Name[zh_CN]=BalloonBox 项目预览（只读）
Comment=View the saved project snapshot without opening or changing the scene
Exec={preview_launch}
Icon={icon}
Terminal=false
Categories=Graphics;3DGraphics;
MimeType={PROJECT_TYPES}
"""
        package.parent.mkdir(parents=True, exist_ok=True)
        applications.mkdir(parents=True, exist_ok=True)
        package.write_text(MIME, encoding="utf-8")
        stage.write_text(stage_entry, encoding="utf-8")
        preview.write_text(preview_entry, encoding="utf-8")

    if mime.is_dir():
        subprocess.run([mime_update, str(mime)], check=True)
    if applications.is_dir():
        subprocess.run([menu_update, str(applications)], check=True)
    print(f"{'已移除' if args.remove else '已登记为其他打开方式'}：{STAGE_ID}、{PREVIEW_ID}；未设置现有文件类型的默认应用。")


if __name__ == "__main__":
    main()
