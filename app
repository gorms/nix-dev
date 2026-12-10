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

from cli_rpc import run_client


REPO = Path(__file__).resolve().parent
UNIT = "nix-dev-desktop.service"
CID = 42117
GUI_PORT = 31317
CLI_PORT = 31318
APPLICATIONS = {"betterspice", "elmergui", "foot", "solidcraft"}


def connect(port):
    connection = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
    try:
        connection.settimeout(1)
        connection.connect((CID, port))
    except OSError as error:
        connection.close()
        if isinstance(error, (ConnectionError, TimeoutError)) or error.errno == errno.ENODEV:
            return None
        raise
    return connection


def request(connection, app):
    connection.settimeout(10)
    connection.sendall(app.encode("ascii") + b"\n")
    with connection.makefile("rb") as reply:
        result = reply.readline(128).rstrip()
    if result != b"OK":
        raise RuntimeError(result.decode("utf-8", errors="replace") or "The guest closed the launch connection.")


def active():
    return subprocess.run(["systemctl", "--user", "--quiet", "is-active", UNIT]).returncode == 0


def get_connection(port):
    if connection := connect(port):
        return connection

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
    gui_ready = None
    while time.monotonic() < deadline:
        if connection := connect(port):
            return connection
        if not active():
            break
        if port == CLI_PORT:
            if gui_ready is None and (probe := connect(GUI_PORT)):
                probe.close()
                gui_ready = time.monotonic()
            if gui_ready is not None and time.monotonic() - gui_ready > 3:
                raise RuntimeError("The running guest has no CLI service. Shut it down from a guest terminal, then retry.")
        time.sleep(0.5)
    raise RuntimeError(f"The guest launch service did not become available. See journalctl --user -u {UNIT}")


if __name__ == "__main__":
    cli = len(sys.argv) >= 3 and sys.argv[1] == "run"
    if not cli and (len(sys.argv) != 2 or sys.argv[1] not in APPLICATIONS):
        apps = "|".join(sorted(APPLICATIONS))
        sys.exit(f"Usage: {sys.argv[0]} {apps}\n       {sys.argv[0]} run TOOL [ARGS ...]")
    try:
        with get_connection(CLI_PORT if cli else GUI_PORT) as connection:
            if cli:
                connection.settimeout(None)
                sys.exit(run_client(connection, sys.argv[2:]))
            request(connection, sys.argv[1])
    except KeyboardInterrupt:
        sys.exit(130)
    except (OSError, EOFError, RuntimeError, ValueError, KeyError) as error:
        if not cli and shutil.which("notify-send"):
            subprocess.run(["notify-send", "Nix dev VM", str(error)], check=False)
        sys.exit(str(error))
