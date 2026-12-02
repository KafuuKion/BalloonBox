"""Shared, byte-identical Qt PNG composition, crop and encoding."""
import os
import re
from zlib import crc32

from PyQt5.QtCore import QBuffer, QIODevice, QSaveFile
from PyQt5.QtGui import QColor, QColorSpace, QImage, QImageWriter
from stage_background import CENTER_CROP, cover, front_layer, over


def trim_alpha(image):
    rgba = image.convertToFormat(QImage.Format_RGBA8888)
    stride = rgba.bytesPerLine()
    pixels = rgba.constBits()
    pixels.setsize(stride * rgba.height())
    data = memoryview(pixels)
    nonzero = re.compile(rb"[^\x00]")
    left, top, right, bottom = rgba.width(), None, 0, 0
    for row in range(rgba.height()):
        start = row * stride + 3
        alphas = bytes(data[start:start + rgba.width() * 4:4])
        first = nonzero.search(alphas)
        if first:
            left = min(left, first.start())
            right = max(right, rgba.width() - nonzero.search(alphas[::-1]).start())
            if top is None:
                top = row
            bottom = row + 1
    return None if top is None else rgba.copy(left, top, right - left, bottom - top)


def name_limit(folder):
    try:
        return max(0, os.pathconf(folder, "PC_NAME_MAX"))
    except OSError:
        return 0  # The staging writer reports an unavailable output directory.


def raster_name(path, limit, index=1):
    suffix = (f" ({index})" if index > 1 else "") + path.suffix
    stem = path.stem
    if limit:
        budget = limit - len(os.fsencode(suffix))
        if len(os.fsencode(stem)) > budget:
            # Filenames are limited in bytes, not characters. Keep complete
            # characters and leave room for the suffix on each numbered try.
            used = 0
            for end, character in enumerate(stem):
                used += len(os.fsencode(character))
                if used > budget:
                    stem = stem[:end]
                    break
    return path.with_name(stem + suffix)


def unoccupied_raster(path, reserved=(), *, limit=None):
    limit = name_limit(path.parent) if limit is None else limit
    candidate = raster_name(path, limit)
    index = 2
    while candidate in reserved or candidate.exists() or candidate.is_symlink():
        candidate = raster_name(path, limit, index)
        index += 1
    return candidate


def separate_raster_jobs(natural):
    reserved = {path for path, _ in natural}
    limits = {parent: name_limit(parent) for parent in {path.parent for path in reserved}}
    assigned, jobs = set(), []
    for original, ids in natural:
        limit = limits[original.parent]
        path = raster_name(original, limit)
        if (path in assigned or (path != original and path in reserved)
                or path.exists() or path.is_symlink()):
            # A generated suffix must not take another job's literal name.
            path = unoccupied_raster(original, reserved, limit=limit)
        reserved.add(path)
        assigned.add(path)
        jobs.append((path, ids))
    return jobs


def scene_png_image(outcome, backdrop=None, position=CENTER_CROP):
    if "error" in outcome:
        raise ValueError(outcome["error"])
    layer = front_layer(outcome["object_png"])
    if backdrop is not None:
        size = (layer.width(), layer.height())
        layer = over(cover(backdrop, *size, size, position=position), layer)
    return layer.convertToFormat(QImage.Format_RGBA8888)


def save_object_png(path, trim, outcome, backdrop=None, *, compression=-1, exif=None, position=CENTER_CROP):
    return write_png_image(path, scene_png_image(outcome, backdrop, position), trim=trim, compression=compression, exif=exif)


def write_png_image(path, image, *, trim=False, compression=-1, exif=None):
    if trim:
        image = trim_alpha(image)
        if image is None:
            raise ValueError("所选物体在当前画幅没有可见内容，未写入空图。")
    target = QSaveFile(str(path))
    # Let Qt write the same PNG with the same compression. Only opt-in adds
    # an eXIf chunk between IHDR and the rest of the original datastream.
    raster = QBuffer() if exif else target
    if not raster.open(QIODevice.WriteOnly):
        raise OSError(f"无法写入 {path.name}。")
    writer = QImageWriter(raster, b"png")
    if compression >= 0:
        writer.setCompression(compression)
    if not writer.write(image):
        raise OSError(f"无法写入 {path.name}。")
    if exif:
        encoded = raster.data()
        header_bytes = 33  # PNG signature and mandatory 13-byte IHDR payload plus framing.
        payload = b"eXIf" + exif
        chunk = len(exif).to_bytes(4, "big") + payload + crc32(payload).to_bytes(4, "big")
        if (not target.open(QIODevice.WriteOnly) or target.write(encoded.left(header_bytes)) != header_bytes
                or target.write(chunk) != len(chunk)
                or target.write(encoded.mid(header_bytes)) != encoded.size() - header_bytes):
            raise OSError(f"无法写入 {path.name}。")
    if not target.commit():
        raise OSError(f"无法写入 {path.name}。")
    return image.width(), image.height()


def scene_sdr_image(outcome, backdrop, position=CENTER_CROP):
    if "error" in outcome:
        raise ValueError(outcome["error"])
    layer = front_layer(outcome["object_png"])
    size = (layer.width(), layer.height())
    image = QImage(*size, QImage.Format_RGB32)
    image.setColorSpace(QColorSpace(QColorSpace.SRgb))
    image.fill(QColor.fromRgbF(*outcome["stageBackgroundRGB"]))
    if backdrop is not None:
        image = over(image, cover(backdrop, *size, size, position=position))
    return over(image, layer)


def save_scene_jpeg(path, outcome, backdrop, quality, exif, *, position=CENTER_CROP):
    return write_scene_jpeg(path, scene_sdr_image(outcome, backdrop, position), quality, exif)


def write_scene_jpeg(path, image, quality, exif):
    target = QSaveFile(str(path))
    raster = QBuffer() if exif else target
    if not raster.open(QIODevice.WriteOnly):
        raise OSError(f"无法写入 {path.name}。")
    writer = QImageWriter(raster, b"jpeg")
    writer.setQuality(quality)
    if not writer.write(image):
        raise OSError(f"无法写入 {path.name}。")
    if exif:
        # Add only the newly generated TIFF block to the already encoded JPEG.
        # The writer's quality and sRGB profile stay unchanged.
        data = raster.data()
        segment = b"\xff\xe1" + (len(exif) + 2).to_bytes(2, "big") + exif
        if not data.startsWith(b"\xff\xd8") or not target.open(QIODevice.WriteOnly):
            raise OSError(f"无法写入 {path.name}。")
        tail = data.mid(2)
        if target.write(b"\xff\xd8") != 2 or target.write(segment) != len(segment) or target.write(tail) != tail.size():
            raise OSError(f"无法写入 {path.name}。")
    if not target.commit():
        raise OSError(f"无法写入 {path.name}。")
    return image.width(), image.height()
