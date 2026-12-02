import argparse
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

worker=Path(sys.argv.pop(1))
p=argparse.ArgumentParser(description="Export an iPhone HDR native-depth edit as P3/PQ PNG with BB repairs.")
p.add_argument("source",type=Path)
p.add_argument("record",type=Path)
p.add_argument("output",type=Path)
p.add_argument("--projection",type=Path,help="The exact original layer named by the record, if present.")
a=p.parse_args()
if a.output.suffix.lower() != ".png": p.error("Output must use the .png suffix.")
cmd=[str(worker),"write",str(a.source),str(a.record),str(a.output)]
if a.projection is None:
    raise SystemExit(subprocess.run(cmd).returncode)

from PyQt5.QtGui import QColorSpace,QImage
layer=QImage(str(a.projection))
if layer.isNull() or not layer.hasAlphaChannel():
    p.error("The recorded projection must be a transparent PNG.")
if layer.colorSpace().isValid():
    layer=layer.convertedToColorSpace(QColorSpace(QColorSpace.SRgb))
layer=layer.convertToFormat(QImage.Format_RGBA8888)
with TemporaryDirectory(dir=worker.parent,prefix="projection-") as temp:
    rgba=Path(temp)/"model.rgba"
    rgba.write_bytes(layer.constBits().asstring(layer.sizeInBytes()))
    raise SystemExit(subprocess.run([*cmd,str(a.projection),str(rgba),str(layer.width()),str(layer.height())]).returncode)
