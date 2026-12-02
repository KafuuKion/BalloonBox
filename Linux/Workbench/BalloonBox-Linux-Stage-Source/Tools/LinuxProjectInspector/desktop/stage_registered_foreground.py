"""Encode the photographer's registered transparent layer without editing the scene."""
import json
from pathlib import Path
import sys

from PyQt5.QtCore import QCoreApplication
from PyQt5.QtGui import QColorSpace, QImage

from stage_capture_metadata import PNG_COMPRESSION
from stage_raster_png import write_png_image


def main(args):
    source, output, width, height, crop, compression = args
    width, height = int(width), int(height)
    raw = Path(source).read_bytes()
    if len(raw) != width * height * 4:
        raise ValueError("透明物体和彩色画幅未对齐。")
    image = QImage(raw, width, height, width * 4, QImage.Format_RGBA8888)
    if image.isNull():
        raise ValueError("无法读取透明物体。")
    image.setColorSpace(QColorSpace(QColorSpace.SRgb))
    size = write_png_image(Path(output), image, trim=crop == "crop", compression=PNG_COMPRESSION[compression][1])
    print(json.dumps({"publicFrame": size}))


if __name__ == "__main__":
    application = QCoreApplication([])
    try:
        main(sys.argv[1:])
    except (OSError, ValueError, KeyError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
