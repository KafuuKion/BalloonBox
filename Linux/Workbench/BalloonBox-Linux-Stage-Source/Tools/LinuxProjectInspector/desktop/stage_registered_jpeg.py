"""Encode a frozen full-size sRGB registered still without blocking the stage."""
import sys
from pathlib import Path

from PyQt5.QtCore import QCoreApplication
from PyQt5.QtGui import QColorSpace, QImage
from stage_jpeg_exif import rendered_exif
from stage_raster_png import write_scene_jpeg


def main(args):
    source, destination, quality, metadata_reader, photo, identity = args
    image = QImage(source)
    if image.isNull():
        raise ValueError("无法读取已登记的 SDR 画幅。")
    image.setColorSpace(QColorSpace(QColorSpace.SRgb))
    exif = rendered_exif(dict(asset=photo, sourceSHA256=identity), metadata_reader,
                         image.width(), image.height()) if metadata_reader else None
    write_scene_jpeg(Path(destination), image, int(quality), exif)


if __name__ == "__main__":
    application = QCoreApplication([])
    try:
        main(sys.argv[1:])
    except Exception as error:
        print(error, file=sys.stderr)
        sys.exit(1)
