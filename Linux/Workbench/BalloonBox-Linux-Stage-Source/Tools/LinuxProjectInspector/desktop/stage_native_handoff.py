"""Copy an untouched native project and its verified external references."""
import json
from pathlib import Path
import subprocess
import sys

from stage_folder_relink import file_identity, folder_paths, relocated_sources, relocated_type
from stage_portable import copy_gltf, copy_original


def source_version(path):
    identity = path.stat()
    return (identity.st_dev, identity.st_ino, identity.st_size, identity.st_mtime_ns, identity.st_ctime_ns)


def stage_handoff(inspector, project, sources, destination):
    before = source_version(project)
    archive = destination / project.name
    fingerprint = copy_original(project, archive, None)
    if source_version(project) != before:
        raise ValueError("复制期间原项目已变化；请完成保存后重新打包。")
    native = subprocess.run([str(inspector), str(archive), "--handoff-manifest"],
                            capture_output=True, check=True)
    manifest = json.loads(native.stdout)
    resources = manifest["resources"]
    needs = [{"asset": asset["filename"], "sourceSHA256": asset["sourceSHA256"]}
             for asset in resources if not asset["embedded"]]
    found = relocated_sources(folder_paths(sources), needs, file_identity)
    missing = sorted({item["asset"] for item in needs if
                      (relocated_type(Path(item["asset"])), item["sourceSHA256"]) not in found})
    if missing:
        raise ValueError("选定文件夹缺少 SHA-256 匹配的原件：" + "、".join(missing))
    stored = {}
    for item in resources:
        if item["embedded"]:
            continue
        name, expected = item["filename"], item["sourceSHA256"]
        key = name, expected
        kind = relocated_type(Path(name))
        if key not in stored:
            local = Path("Assets") / str(len(stored) + 1) / name
            input_path = found[kind, expected]
            if kind == ".gltf":
                copy_gltf(input_path, destination / local, expected)
            else:
                copy_original(input_path, destination / local, expected)
            stored[key] = str(local)
        item["inPackage"] = stored[key]
    manifest.update(format="balloonbox-native-handoff/1", project=archive.name,
                    projectSHA256=fingerprint, externalFiles=len(stored),
                    originalUnchanged=True)
    with (destination / "交接清单.json").open("x", encoding="utf-8") as output:
        json.dump(manifest, output, ensure_ascii=False, indent=2, sort_keys=True)
        output.write("\n")
    with (destination / "如何接续.txt").open("x", encoding="utf-8") as text:
        text.write("原生项目按原样保留，包含当前保存的施力、锚点、压具和其他已有物理状态。\n"
                   "请在原生 BalloonBox 中打开项目；若源链接失效，按交接清单从 Assets 重联。\n"
                   "本包不重写安全书签，也不保证外部插件或文件自身额外引用可独立运行。\n"
                   "Linux 工作台不会运行这个项目的原生物理。内嵌原片仍在原生项目内。\n")
    return dict(count=len(stored), authored=manifest["authored"], project=archive.name)


if __name__ == "__main__":
    inspector, project, sources, destination = map(Path, sys.argv[1:])
    try:
        outcome = stage_handoff(inspector, project, sources, destination)
        print(json.dumps(outcome, ensure_ascii=False))
    except subprocess.CalledProcessError as error:
        print(error.stderr.decode(errors="replace").strip(), file=sys.stderr)
        sys.exit(1)
    except (OSError, ValueError, KeyError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
