#!/usr/bin/env python3
"""Headless-ish functional tests for adb-tar-gui using a fake adb and fake tool."""
from __future__ import annotations

import importlib.machinery
import importlib.util
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GUI = ROOT / "adb-tar-gui"
TOOL = ROOT / "adb-tar-backup"


def load_gui():
    loader = importlib.machinery.SourceFileLoader("adb_tar_gui", str(GUI))
    spec = importlib.util.spec_from_loader("adb_tar_gui", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def make_fake_adb(tmp: Path) -> tuple[Path, Path]:
    phone = tmp / "phone"
    (phone / "sdcard/DCIM/Camera").mkdir(parents=True)
    (phone / "sdcard/DCIM/Camera/a.jpg").write_text("photo one\n")
    (phone / "sdcard/DCIM/Camera/b.jpg").write_text("photo two\n")
    (phone / "sdcard/DCIM/Camera/skip.tmp").write_text("skip\n")
    adb = tmp / "adb"
    adb.write_text(
        f"""#!/usr/bin/env bash
set -Eeuo pipefail
phone={phone}
if [[ ${{1:-}} == -s ]]; then shift 2; fi
cmd=${{1:-}}; shift || true
case $cmd in
  get-state) printf 'device\\n' ;;
  devices) printf 'List of devices attached\\nFAKE123\\tdevice usb:1-1\\n' ;;
  shell|exec-out|exec-in)
    script=$(printf '%s' "$1" | sed "s|'/|'$phone/|g")
    exec bash -c "$script"
    ;;
  *) printf 'fake adb: unsupported %s\\n' "$cmd" >&2; exit 1 ;;
esac
"""
    )
    adb.chmod(0o755)
    return adb, phone


def pump(app, seconds: float):
    end = time.time() + seconds
    while time.time() < end:
        app.update()
        time.sleep(0.02)


def wait_done(app, timeout: float = 20.0):
    end = time.time() + timeout
    while time.time() < end:
        app.update()
        if app.proc is None and app.worker is not None and not app.worker.is_alive():
            # allow poll to process queued done
            pump(app, 0.2)
            if app.proc is None:
                return
        time.sleep(0.02)
    raise RuntimeError("timeout waiting for job")


def main() -> int:
    gui = load_gui()
    failures = []

    def check(name, cond):
        print(("ok - " if cond else "not ok - ") + name)
        if not cond:
            failures.append(name)

    # Pure helper tests
    devices = gui.parse_devices(
        "List of devices attached\nFAKE123\tdevice usb:1-1\nOTHER\tunauthorized\n\n"
    )
    check("parse_devices parses serial and state", devices == [("FAKE123", "device"), ("OTHER", "unauthorized")])

    args = gui.build_backup_args("/t", "SER", ["/sdcard/DCIM"], ["/sdcard/DCIM/x"],
                                  "zstd", "/tmp/a.tar.zst", verify=False)
    check("build_backup_args order and flags", args == [
        "/t", "backup", "--device", "SER", "--source", "/sdcard/DCIM",
        "--exclude", "/sdcard/DCIM/x", "--compression", "zstd", "--no-verify",
        "-o", "/tmp/a.tar.zst"])
    check("build_restore_args default destination omitted", gui.build_restore_args("/t", "", "a.tar.gz") ==
          ["/t", "restore", "a.tar.gz"])
    check("build_restore_args force+destination", gui.build_restore_args("/t", "S", "a.tar.gz", "/sdcard/x", force=True) ==
          ["/t", "restore", "--device", "S", "--force", "a.tar.gz", "/sdcard/x"])
    check("build_check_args verbose", gui.build_check_args("/t", "S", "a.tar.gz", "/sdcard/x", verbose=True) ==
          ["/t", "check", "--device", "S", "--verbose", "a.tar.gz", "/sdcard/x"])

    if os.environ.get("DISPLAY") is None or os.environ.get("SKIP_GUI_INTERACTION"):
        print("SKIPPED GUI interaction (no DISPLAY)")
        return 1 if failures else 0

    with tempfile.TemporaryDirectory(prefix="adb-tar-gui-test.") as td:
        tmp = Path(td)
        adb, phone = make_fake_adb(tmp)
        os.environ["PATH"] = f"{adb.parent}:{os.environ['PATH']}"
        app = gui.App(TOOL)
        pump(app, 0.5)
        check("GUI lists real/fake device in combobox", "FAKE123" in app.device_combo.cget("values"))
        check("GUI auto-selects single device", app.device_var.get() == "FAKE123")

        output = tmp / "backup.tar.gz"
        app.output_var.set(str(output))
        app.source_list.insert("end", "/sdcard/DCIM/Camera")
        app.exclude_list.insert("end", "/sdcard/DCIM/Camera/skip.tmp")
        app.compression_var.set("gzip")
        app.start_backup()
        wait_done(app)
        log = app.log.get("1.0", "end")
        check("GUI backup creates archive", output.is_file() and output.stat().st_size > 0)
        check("GUI backup log shows completion", "Backup written" in log and "Verified archive" in log)
        check("GUI status reports success", "finished (exit 0)" in app.status_var.get())

        # List archive through GUI
        app.restore_archive_var.set(str(output))
        app.list_restore_archive()
        wait_done(app)
        log = app.log.get("1.0", "end")
        check("GUI list shows archive entries", "Camera/a.jpg" in log)

        # Restore through GUI (needs confirmation dialog mocked)
        dest = phone / "sdcard/restored"
        dest.mkdir(parents=True, exist_ok=True)
        app.restore_dest_var.set("/sdcard/restored")
        orig_ask = gui.messagebox.askokcancel
        gui.messagebox.askokcancel = lambda *a, **k: True
        try:
            app.start_restore()
            wait_done(app)
        finally:
            gui.messagebox.askokcancel = orig_ask
        check("GUI restore writes file to device",
              (dest / "Camera/a.jpg").read_text() == "photo one\n")
        check("GUI restore skipped excluded file", not (dest / "Camera/skip.tmp").exists())

        # Check through GUI
        app.check_archive_var.set(str(output))
        app.check_dest_var.set("/sdcard/restored")
        app.check_verbose_var.set(True)
        app.start_check()
        wait_done(app)
        log = app.log.get("1.0", "end")
        check("GUI check passes after restore", "1 passed, 0 failed" in log or "passed, 0 failed" in log)
        app.destroy()

    if failures:
        print("FAILED")
        return 1
    print("ALL GUI TESTS PASSED")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
