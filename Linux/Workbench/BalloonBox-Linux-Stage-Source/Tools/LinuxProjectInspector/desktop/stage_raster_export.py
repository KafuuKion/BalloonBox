"""Render and encode scene or selected-object rasters without queuing behind the editor."""
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from PyQt5.QtCore import QCoreApplication, QProcess, Qt
from PyQt5.QtGui import QColorSpace, QImage
from PyQt5.QtWidgets import QProgressDialog

from stage_capture_metadata import destination_version
from stage_jpeg_exif import frame_exif, original_exif, rendered_capture
from stage_raster_png import save_object_png, save_scene_jpeg, scene_sdr_image, unoccupied_raster
from stage_worker import stop_stage_worker
from stage_background import CENTER_CROP


class StageRasterExport:
    def __init__(self, stage):
        self.stage = stage
        self.process = None

    @property
    def busy(self):
        return self.process is not None

    def start(self, view, jobs, trim, separate, compression, *, scene=False, backdrop=None, position=CENTER_CROP,
              jpeg_quality=None, heic=None, reference=None, metadata_reader=None, remember=None, views=None, expected_file=None):
        if self.busy:
            return
        encoding = "HEIC" if heic is not None else "JPEG" if jpeg_quality is not None else "PNG"
        kind = f"场景 {encoding}" if scene else "透明 PNG"
        working = plate_dir = None
        try:
            working = TemporaryDirectory(dir=jobs[0][0].parent, prefix=".bb-stage-raster-")
            # Freeze the already-decoded SDR plate, without reopening the source,
            # tone mapping again, or running a full-size image encoder on the UI.
            plate = None
            if backdrop is not None or heic is not None:
                # The UI owns local raw files so cancellation also cleans them.
                plate_dir = TemporaryDirectory(prefix="bb-raster-input-")
            if backdrop is not None:
                plate = snapshot_backdrop(backdrop, Path(plate_dir.name))
        except (OSError, ValueError) as error:
            if plate_dir is not None:
                plate_dir.cleanup()
            if working is not None:
                working.cleanup()
            self.stage.report(f"未导出{kind}：{error}")
            return
        self.working, self.plate_dir, self.jobs, self.version = working, plate_dir, jobs, expected_file
        self.separate, self.canceled = separate, False
        self.by_camera = views is not None
        self.kind, self.remember = kind, remember
        self.suffix = {"HEIC": ".heic", "JPEG": ".jpg", "PNG": ".png"}[encoding]
        self.pixel_kind = (f"SDR {encoding}" if encoding != "PNG" else
                           "含背景 PNG" if backdrop is not None else "透明 PNG")
        self.buffer, self.written, self.errors = b"", 0, []
        self.raster_document = self.stage.raster_document
        self.last_published_path = None
        self.reserved = {path for path, _ in jobs}
        self.progress = QProgressDialog(f"正在按确认时的画幅导出{kind}，可继续编辑场景。",
                                        "取消剩余导出" if separate else "取消导出", 0, len(jobs), self.stage)
        self.progress.setWindowTitle(f"导出{kind}")
        self.progress.setWindowModality(Qt.NonModal)
        self.progress.setAttribute(Qt.WA_ShowWithoutActivating)
        self.progress.setAutoClose(False)
        self.progress.setAutoReset(False)
        self.progress.setMinimumDuration(350)
        self.progress.canceled.connect(self.cancel)
        self.progress.setValue(0)
        self.process = process = QProcess(self.stage)
        request = dict(view=view, jobs=[ids for _, ids in jobs], trim=trim, compression=compression,
                       backdrop=plate, cropPosition=position, jpegQuality=jpeg_quality, heic=heic,
                       heicInput=plate_dir.name if heic is not None else None, reference=reference,
                       metadataReader=metadata_reader, views=views)

        def started():
            if self.canceled:
                stop_stage_worker(process)
            else:
                process.write(json.dumps(request).encode())
                process.closeWriteChannel()

        process.started.connect(started)
        process.readyReadStandardOutput.connect(lambda: self.read(process))
        process.finished.connect(lambda code, status: self.finish(process, code or status))
        process.errorOccurred.connect(lambda error: self.finish(process, 1) if error == QProcess.FailedToStart else None)
        process.start("setsid", ["nice", "-n", "5", sys.executable, str(Path(__file__).resolve()),
                                 self.stage.render_python, working.name])
        self.stage.report(f"正在后台导出{kind}；仍可编辑。")

    def publish(self, index, *, size=None, error=None):
        path = self.jobs[index][0]
        if not error:
            try:
                staged = Path(self.working.name) / f"{index}{self.suffix}"
                if self.separate:
                    candidate = path
                    while True:
                        try:
                            os.link(staged, candidate)  # Never overwrite a file from another job or app.
                            break
                        except FileExistsError:
                            candidate = unoccupied_raster(path, self.reserved)
                    self.reserved.add(candidate)
                    path = candidate
                elif self.version is None:
                    os.link(staged, path)
                else:
                    if destination_version(path) != self.version:
                        raise ValueError("目标在导出期间变化，未覆盖；请重新选择文件。")
                    os.replace(staged, path)
                self.written += 1
                self.last_published_path = path
                self.stage.remember_raster_output(self.raster_document, path)
                if self.remember is not None:
                    self.remember()
            except (OSError, ValueError) as failure:
                error = str(failure)
        if error:
            self.errors.append(f"{path.name}：{error}")
        elif not self.separate:
            self.report_result(f"已导出 {path.name} · {size[0]} × {size[1]} · {self.pixel_kind}")
        self.progress.setValue(index + 1)

    def read(self, process):
        if self.process is not process:
            return
        data = bytes(process.readAllStandardOutput())
        if self.canceled:
            return
        parts = (self.buffer + data).split(b"\n")
        self.buffer = parts.pop()
        for line in parts:
            try:
                self.publish(**json.loads(line))
            except (ValueError, TypeError) as error:
                self.errors.append(str(error))

    def finish(self, process, result):
        if self.process is not process:
            return
        self.read(process)
        if self.canceled:
            if self.separate:
                self.report_result(f"已取消剩余{self.kind}导出；已完成的 {self.written} 个文件保留。")
            elif not self.written:
                self.report_result(f"已取消{self.kind}导出；目标文件未改动。")
        elif result:
            detail = bytes(process.readAllStandardError()).decode(errors="replace").strip()
            self.report_result(f"{self.kind}工作未完成；已写 {self.written} 个。{detail or process.errorString()}")
        elif self.separate:
            report = (f"已按机位导出 {self.written} 张{self.kind}。" if self.by_camera
                      else f"已逐件导出 {self.written} 个透明 PNG。")
            if self.errors:
                report += f"未导出 {len(self.errors)} 件：" + "；".join(self.errors)
            if self.last_published_path is not None:
                report += f" 最后成功：{self.last_published_path.name}。"
            self.report_result(report)
        elif self.errors:
            self.report_result(self.errors[0])
        self.reset()

    def report_result(self, message):
        if self.raster_document is not self.stage.raster_document:
            message = "先前文稿的导出：" + message
        self.stage.report(message)

    def cancel(self):
        if self.process is not None:
            self.canceled = True
            stop_stage_worker(self.process)  # Result receipt and publication stay on the UI loop.

    def reset(self):
        process, self.process = self.process, None
        if process is not None:
            process.deleteLater()
        self.progress.reset()
        self.progress.deleteLater()
        self.working.cleanup()
        if self.plate_dir is not None:
            self.plate_dir.cleanup()
        self.remember = None

    def close(self):
        if self.process is not None:
            self.process.blockSignals(True)
            self.cancel()
            self.process.waitForFinished()
            self.reset()


def snapshot_backdrop(image, output):
    pixels = image.constBits()
    pixels.setsize(image.sizeInBytes())
    with (output / "backdrop.pixels").open("wb") as stream:
        stream.write(memoryview(pixels))
    space = image.colorSpace()
    if space.isValid():
        (output / "backdrop.icc").write_bytes(bytes(space.iccProfile()))
    return dict(path=str(output), width=image.width(), height=image.height(), stride=image.bytesPerLine(),
                format=int(image.format()), palette=image.colorTable())


def save_scene_heic(path, work, outcome, backdrop, encoding, exif, *, position=CENTER_CROP):
    image = scene_sdr_image(outcome, backdrop, position).convertToFormat(QImage.Format_RGB888)
    width, height, stride = image.width(), image.height(), image.bytesPerLine()
    samples = image.constBits()
    samples.setsize(image.sizeInBytes())
    rgb = memoryview(samples)
    encoder, quality = encoding
    bridge = Path(encoder).parent / "libheif-x265.so"
    # Only the encoded HEIC goes to the same-filesystem publication staging.
    with TemporaryDirectory(dir=work, prefix="encode-") as directory:
        files = Path(directory)
        with (files / "rgb8.raw").open("wb") as raster:
            for row in range(height):
                raster.write(rgb[row * stride:row * stride + width * 3])
        if exif is not None:
            (files / "render-exif.tiff").write_bytes(exif)
        result = subprocess.run([encoder, "sdr", str(bridge), directory, str(path),
                                 str(width), str(height), str(quality)], capture_output=True, text=True)
    if result.returncode:
        raise ValueError(f"HEIC 编码未完成：{result.stderr.strip()}")
    return width, height


def run():
    application = QCoreApplication([])
    renderer, output = sys.argv[1:]
    output = Path(output)
    batch = json.load(sys.stdin)
    quality, heic = batch["jpegQuality"], batch.get("heic")
    exif_source, metadata_by_size = None, {}
    if reference := batch["reference"]:
        try:
            exif_source = original_exif(Path(reference["asset"]), reference["sourceSHA256"], batch["metadataReader"])
        except (OSError, ValueError, SyntaxError, TypeError, subprocess.CalledProcessError) as error:
            detail = "原背景的拍摄 EXIF 无法读取" if isinstance(error, subprocess.CalledProcessError) else str(error)
            print(json.dumps({"index": 0, "error": f"未导出：{detail}。也可关闭 EXIF 后再导出。"}), flush=True)
            return 0
    backdrop = None
    position = batch.get("cropPosition", CENTER_CROP)
    if plate := batch["backdrop"]:
        directory = Path(plate["path"])
        pixels = (directory / "backdrop.pixels").read_bytes()  # Retain the backing bytes throughout painting.
        backdrop = QImage(pixels, plate["width"], plate["height"], plate["stride"], QImage.Format(plate["format"]))
        if plate["palette"]:
            backdrop.setColorTable(plate["palette"])
        icc = directory / "backdrop.icc"
        if icc.is_file():
            backdrop.setColorSpace(QColorSpace.fromIccProfile(icc.read_bytes()))
    path = Path(__file__).with_name("static_stage_renderer.py")
    with subprocess.Popen([renderer, "-u", str(path)], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as worker:
        if not json.loads(worker.stdout.readline()).get("ready"):
            raise ValueError("无法启动成片渲染器。")
        try:
            for index, object_ids in enumerate(batch["jobs"]):
                request = {**batch["view"], "exportObjectsPNG": object_ids}
                if batch.get("views") is not None:
                    request.update(batch["views"][index])
                pixels = tuple(request["view"])
                metadata = None
                if exif_source is not None:
                    try:
                        if pixels not in metadata_by_size:
                            if heic is not None:
                                app1 = rendered_capture(exif_source, *pixels, srgb=True)
                                metadata_by_size[pixels] = app1[len(b"Exif\0\0"):] if app1 else None
                            else:
                                metadata_by_size[pixels] = frame_exif(exif_source, *pixels, jpeg=quality is not None)
                        metadata = metadata_by_size[pixels]
                    except (OSError, ValueError, SyntaxError, TypeError) as error:
                        print(json.dumps({"index": index, "error": str(error)}), flush=True)
                        continue
                if quality is not None or heic is not None:
                    request["includeStageBackground"] = True
                worker.stdin.write((json.dumps(request) + "\n").encode())
                worker.stdin.flush()
                raw = worker.stdout.readline()
                if not raw:
                    raise ValueError("成片渲染器停止。")
                try:
                    outcome = json.loads(raw)
                    if heic is not None:
                        size = save_scene_heic(output / f"{index}.heic", Path(batch["heicInput"]),
                                               outcome, backdrop, heic, metadata, position=position)
                    elif quality is None:
                        size = save_object_png(output / f"{index}.png", batch["trim"], outcome, backdrop,
                                               compression=batch["compression"], exif=metadata, position=position)
                    else:
                        size = save_scene_jpeg(output / f"{index}.jpg", outcome, backdrop, quality, metadata, position=position)
                    message = {"index": index, "size": size}
                except (OSError, ValueError) as error:
                    message = {"index": index, "error": str(error)}
                print(json.dumps(message), flush=True)
        finally:
            worker.stdin.close()
    return worker.returncode


if __name__ == "__main__":
    raise SystemExit(run())
