"""Encode one frozen registered photo capture in both delivery formats."""
import json
from pathlib import Path
import subprocess
import sys


def run(args):
    job = subprocess.run(args, capture_output=True, text=True)
    if job.returncode:
        raise ValueError(job.stderr.strip().splitlines()[-1] if job.stderr.strip() else "编码器未完成。")
    return job.stdout.splitlines()


def main(task):
    root, camera = Path(task["output"]), Path(task["capture"])
    source, record, near, far = (task[n] for n in ("source", "record", "near", "far"))
    hdr, sdr = camera / "pair-mother.png", camera / "pair-sdr.ppm"
    options = task["heicFormat"]
    capture = [str(camera), str(near), str(far)]

    # These are the normal, distinct HDR and SDR colour paths. Both read
    # exactly the same captured pixels, actor depths and photo registration.
    captured_hdr = json.loads(run([*task["compose"], "write-registered", source, record, str(hdr), *capture])[-1])
    heic = json.loads(run([*task["heic"], source, record, str(root / "HDR.heic"),
                           "--registered-frame", str(hdr), "--profile", options[0], "--quality", options[1],
                           "--exif", options[2]])[-1])
    hdr.unlink()  # No need to retain two full intermediate frames at once.
    captured_sdr = json.loads(run([*task["compose"], "write-registered-sdr", source, record, str(sdr), *capture])[-1])
    args = [str(sdr), str(root / "SDR.jpg"), str(task["jpegQuality"]), task["exifReader"], source, task["identity"]]
    run([sys.executable, str(Path(__file__).with_name("stage_registered_jpeg.py")), *args])
    frame = captured_hdr["publicFrame"]
    if not (frame == heic["nativeColor"][:2] == captured_sdr["publicFrame"]):
        raise ValueError("HEIC、JPEG 和同一次拍摄的画幅不一致。")
    print(json.dumps(dict(frame=frame, depth=heic["nativeDepth"][:2],
                          hidHDR=captured_hdr["sceneHidden"], hidSDR=captured_sdr["sceneHidden"])))


if __name__ == "__main__":
    try:
        main(json.load(sys.stdin))
    except (OSError, ValueError, IndexError, KeyError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
