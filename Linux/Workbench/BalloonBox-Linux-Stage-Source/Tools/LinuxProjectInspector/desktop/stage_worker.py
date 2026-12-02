"""Start or stop a single owned setsid worker, never another window or task."""
import os
from pathlib import Path
import signal


def start_stage_renderer(process, render_python, *arguments):
    script = Path(__file__).with_name("static_stage_renderer.py")
    process.start("setsid", [render_python, "-u", str(script), *arguments])


def stop_stage_worker(process):
    pid = int(process.processId())
    # PythonSlicer launches the actual Python worker as a child. Only the
    # task's own setsid group can be stopped, never the editing renderer.
    if pid > 0:
        try:
            os.killpg(pid, signal.SIGKILL)
            return
        except ProcessLookupError:
            pass  # setsid may not have run yet.
    process.kill()
