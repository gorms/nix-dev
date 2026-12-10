#!/usr/bin/env python3
"""Launch an allowlisted application in the persistent NixOS guest."""

import errno
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import time


REPO = Path(__file__).resolve().parent
UNIT = "nix-dev-desktop.service"
ADDRESS = (42117, 31317)
APPLICATIONS = {"betterspice", "foot"}


def request(app):
    with socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM) as connection:
        connection.settimeout(1)
        try:
            connection.connect(ADDRESS)
        except (ConnectionError, TimeoutError):
            return False
        except OSError as error:
            if error.errno == errno.ENODEV:
                return False
            raise
        connection.sendall(app.encode("ascii") + b"\n")
        with connection.makefile("rb") as reply:
            result = reply.readline(128).rstrip()
        if result != b"OK":
            raise RuntimeError(result.decode("utf-8", errors="replace") or "The guest closed the launch connection.")
        return True


def active():
    return subprocess.run(["systemctl", "--user", "--quiet", "is-active", UNIT]).returncode == 0


def launch(app):
    if request(app):
        return

    if not active():
        runtime = os.environ["XDG_RUNTIME_DIR"]
        config = os.environ.get("XDG_CONFIG_HOME") or str(Path.home() / ".config")
        display = os.environ.get("WAYLAND_DISPLAY") or "wayland-0"
        started = subprocess.run(
            ["systemd-run", "--user", "--quiet", "--collect", "--unit", UNIT,
             "--setenv", f"XDG_RUNTIME_DIR={runtime}", "--setenv", f"XDG_CONFIG_HOME={config}",
             "--setenv", f"WAYLAND_DISPLAY={display}", str(REPO / "vm"), "--background"],
            capture_output=True, text=True,
        )
        if started.returncode and not active():
            raise RuntimeError(started.stderr.strip())

    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        if request(app):
            return
        if not active():
            break
        time.sleep(0.5)
    raise RuntimeError(f"The guest launch service did not become available. See journalctl --user -u {UNIT}")


if __name__ == "__main__":
    if len(sys.argv) != 2 or sys.argv[1] not in APPLICATIONS:
        sys.exit(f"Usage: {sys.argv[0]} betterspice|foot")
    try:
        launch(sys.argv[1])
    except (OSError, RuntimeError, KeyError) as error:
        if shutil.which("notify-send"):
            subprocess.run(["notify-send", "Nix dev VM", str(error)], check=False)
        sys.exit(str(error))
