"""Publish only the user's saved preview in the local desktop thumbnail cache."""
import hashlib
import os
from pathlib import Path
from zlib import crc32

from PyQt5.QtCore import (QBuffer, QByteArray, QFileDevice, QIODevice, QSaveFile,
                          QStandardPaths, Qt, QUrl)
from PyQt5.QtGui import QImage, QImageReader, QPainter


FLAVORS = (("normal", 128), ("large", 256))
SOFTWARE = "BalloonBox Linux Static Stage"


def png_text(key, value):
    text = key.encode("ascii") + b"\0" + value.encode("ascii")
    chunk = b"tEXt" + text
    return len(text).to_bytes(4, "big") + chunk + crc32(chunk).to_bytes(4, "big")


def thumbnail_png(image, edge, text_chunks):
    thumb = (image.scaled(edge, edge, Qt.KeepAspectRatio, Qt.SmoothTransformation)
             if max(image.width(), image.height()) > edge else image)
    # Encode only pixels. A third-party snapshot must not supply the
    # cache URI/mtime or carry its text metadata into this local cache.
    pixels = QImage(thumb.size(), QImage.Format_RGBA8888_Premultiplied)
    painter = QPainter(pixels)
    painter.setCompositionMode(QPainter.CompositionMode_Source)
    painter.drawImage(0, 0, thumb)
    painter.end()
    raw = QBuffer()
    if not raw.open(QIODevice.WriteOnly) or not pixels.save(raw, "PNG"):
        return None
    # GIO reads uncompressed tEXt fields. Qt may use zTXt for a long URI;
    # keep the ordinary Qt pixels and add the standard cache keys ourselves.
    png = bytes(raw.data())
    return png[:33] + text_chunks + png[33:]  # PNG signature + mandatory IHDR.


def update_desktop_thumbnail(path, preview):
    cache_home = QStandardPaths.writableLocation(QStandardPaths.GenericCacheLocation)
    if not cache_home:
        return
    try:
        path = Path(os.path.abspath(path))  # Keep the file manager's logical path, not a symlink's target.
        source = path.stat()
        uri = QUrl.fromLocalFile(str(path)).toString(QUrl.FullyEncoded)
        filename = hashlib.md5(uri.encode("ascii"), usedforsecurity=False).hexdigest() + ".png"
        cache = Path(cache_home) / "thumbnails"
        image = QImage.fromData(QByteArray.fromBase64(preview.encode("ascii")), "PNG") if preview else QImage()
        tags = b"".join(png_text(key, value) for key, value in (
            ("Thumb::URI", uri), ("Thumb::MTime", str(source.st_mtime_ns // 10**9)),
            ("Thumb::Size", str(source.st_size)), ("Software", SOFTWARE),
            ("Thumb::Image::Width", str(image.width())), ("Thumb::Image::Height", str(image.height()))))
        for flavor, edge in FLAVORS:
            path_to_thumb = cache / flavor / filename
            if image.isNull():
                # Turning previews off should not leave our old photo in the
                # browser cache. Do not touch a different application's image.
                if path_to_thumb.is_file() and QImageReader(str(path_to_thumb)).text("Software") == SOFTWARE:
                    path_to_thumb.unlink()
                continue
            png = thumbnail_png(image, edge, tags)
            if png is None:
                continue
            cache.mkdir(mode=0o700, parents=True, exist_ok=True)
            path_to_thumb.parent.mkdir(mode=0o700, exist_ok=True)
            target = QSaveFile(str(path_to_thumb))
            if (target.open(QIODevice.WriteOnly)
                    and target.setPermissions(QFileDevice.ReadOwner | QFileDevice.WriteOwner)
                    and target.write(png) == len(png)):
                target.commit()
    except (OSError, ValueError):
        pass  # This is a desktop cache, not a requirement to save/open the scene.
