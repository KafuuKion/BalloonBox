"""Exact original JSON glTF and its local buffer/texture dependencies."""
import hashlib
import json
import os
from pathlib import Path
from urllib.parse import unquote, urlsplit


def external_gltf(path):
    raw = path.read_bytes()
    document = json.loads(raw)
    try:
        if document["asset"]["version"] != "2.0":
            raise ValueError("当前只打开 glTF 2.0。")
        uris = [item.get("uri") for item in (*document.get("buffers", ()), *document.get("images", ()))]
    except (KeyError, TypeError, AttributeError) as error:
        raise ValueError("无法读取 glTF 的网格或材质表。") from error
    folder = path.parent.resolve()
    resources = []
    for uri in uris:
        if uri is not None and not isinstance(uri, str):
            raise ValueError("无法读取 glTF 配套文件的位置。")
        if uri is None or uri.startswith("data:"):
            continue
        url = urlsplit(uri)
        name = unquote(url.path, errors="strict")
        relative = Path(os.path.normpath(name))
        if (url.scheme or url.netloc or url.query or url.fragment or not name or
                "\0" in name or "\\" in name or relative.is_absolute() or relative == Path(".")
                or relative.parts[0] == ".."):
            raise ValueError(f"glTF 资源须在原模型目录内：{uri}")
        source = path.parent / relative
        try:
            target = source.resolve(strict=True)
        except OSError as error:
            raise ValueError(f"找不到 glTF 的配套文件：{uri}。请保留原相对路径。") from error
        if not target.is_relative_to(folder) or not target.is_file():
            raise ValueError(f"glTF 配套资源不是原模型目录内的文件：{uri}")
        resources.append((relative, target))
    return raw, resources


def gltf_identity(path):
    raw, resources = external_gltf(path)
    # Match the existing native GLTFExternalResources byte contract: original
    # JSON followed by URI buffers, then URI images, each prefixed by its size.
    digest = hashlib.sha256(b"BalloonBox glTF external resources v1")
    digest.update(len(raw).to_bytes(8, "little"))
    digest.update(raw)
    for _, source in resources:
        with source.open("rb") as stream:
            digest.update(os.fstat(stream.fileno()).st_size.to_bytes(8, "little"))
            while data := stream.read(1024 * 1024):
                digest.update(data)
    return digest.hexdigest()
