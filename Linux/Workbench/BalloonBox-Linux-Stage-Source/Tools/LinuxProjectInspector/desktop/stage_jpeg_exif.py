"""Copy source capture fields without thumbnails or original image storage."""
import hashlib
from importlib.util import find_spec
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from stage_depth_link import heif_source

# Newly rendered pixels must not inherit image storage offsets, source previews,
# or opaque MakerNotes. These standard fields describe the source capture.
IFD0_CAPTURE = {
    0x010E, 0x010F, 0x0110, 0x0132, 0x013B, 0x8298,
}  # description, make/model, time, artist/copyright
EXIF_CAPTURE = {
    0x829A, 0x829D, 0x8822, 0x8827, 0x8830, 0x8831, 0x8832, 0x8833, 0x8834, 0x8835,
    0x9003, 0x9004, 0x9010, 0x9011, 0x9012, 0x9201, 0x9202, 0x9203, 0x9204, 0x9205,
    0x9206, 0x9207, 0x9208, 0x9209, 0x920A, 0x9286, 0x9290, 0x9291, 0x9292, 0xA217,
    0xA401, 0xA402, 0xA403, 0xA404, 0xA405, 0xA406, 0xA407, 0xA408, 0xA409, 0xA40C,
    0xA430, 0xA431, 0xA432, 0xA433, 0xA434, 0xA435, 0xA460,
}
EXIF_IFD, GPS_IFD = 0x8769, 0x8825


def available(reference, heic_reader):
    return bool(reference and find_spec("PIL") and (heic_reader or not heif_source(reference["asset"])))


def original_exif(path, expected, heic_reader):
    from PIL import Image

    def verify(stream):
        if hashlib.file_digest(stream, "sha256").hexdigest() != expected:
            raise ValueError("背景原文件已变化，请重联原背景。")

    with path.open("rb") as source:
        verify(source)
        if not heif_source(path):
            source.seek(0)
            with Image.open(source) as image:
                return image.getexif()

    with TemporaryDirectory(prefix="bb-jpeg-capture-") as work:
        capture = Path(work) / "original-exif.tiff"
        # The already-used trusted reader extracts the primary HEIF EXIF item
        # only. There is no decode, resample, or copy of the original pixels.
        subprocess.run([heic_reader, "capture", str(path), str(capture)],
                       check=True, capture_output=True)
        with path.open("rb") as source:
            verify(source)
        exif = Image.Exif()
        if capture.is_file():
            exif.load(capture.read_bytes())
        return exif


def plain_equivalent_focal_length(path, expected):
    """Read only the explicit 35 mm equivalent from a verified ordinary image."""
    if heif_source(path) or not find_spec("PIL"):
        return None
    source = original_exif(path, expected, None)
    mm = source.get_ifd(EXIF_IFD).get(0xA405)
    return float(mm) if type(mm) is int and mm > 0 else None


def rendered_capture(source, width, height, *, srgb):
    from PIL import Image

    root = {tag: value for tag, value in source.items() if tag in IFD0_CAPTURE}
    capture = {tag: value for tag, value in source.get_ifd(EXIF_IFD).items() if tag in EXIF_CAPTURE}
    location = {tag: value for tag, value in source.get_ifd(GPS_IFD).items() if 0 <= tag <= 0x1F}
    if not (root or capture or location):
        return None

    result = Image.Exif()  # New IFD0 and no IFD1: no old thumbnail/raster bytes.
    result.update(root)
    result.update({0x0112: 1, 0x0100: width, 0x0101: height})
    color = {0xA001: 1} if srgb else {}
    result[EXIF_IFD] = {**capture, **color, 0xA002: width, 0xA003: height}
    if location:
        result[GPS_IFD] = location
    return result.tobytes()


def frame_exif(source, width, height, *, jpeg=False):
    app1 = rendered_capture(source, width, height, srgb=jpeg)
    if jpeg and app1 is not None and len(app1) + 2 > 0xFFFF:
        raise ValueError("保留的拍摄 EXIF 超出 JPEG APP1 容量。")
    # PNG eXIf and Photoshop resource 1058 start at TIFF, not JPEG APP1.
    return app1 if jpeg or app1 is None else app1[len(b"Exif\0\0"):]


def rendered_exif(reference, heic_reader, width, height):
    source = original_exif(Path(reference["asset"]), reference["sourceSHA256"], heic_reader)
    return frame_exif(source, width, height, jpeg=True)


def rendered_tiff_exif(reference, heic_reader, width, height):
    source = original_exif(Path(reference["asset"]), reference["sourceSHA256"], heic_reader)
    return frame_exif(source, width, height)
