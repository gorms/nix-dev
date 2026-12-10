"""Stream a registered guest CLI over a virtio-vsock connection."""

import json
import os
from pathlib import Path
import selectors
import signal
import socket
import struct
import subprocess
import sys
import threading


CHUNK = 65536
HEADER = struct.Struct("!cI")


def send(connection, kind, data=b""):
    if len(data) > CHUNK:
        raise ValueError("CLI message is over 64 KiB")
    connection.sendall(HEADER.pack(kind, len(data)) + data)


def receive(reader):
    header = reader.read(HEADER.size)
    if not header:
        raise EOFError("The guest CLI connection closed")
    if len(header) != HEADER.size:
        raise ValueError("Truncated CLI message header")
    kind, size = HEADER.unpack(header)
    if size > CHUNK:
        raise ValueError("CLI message is over 64 KiB")
    data = reader.read(size)
    if len(data) != size:
        raise EOFError("Truncated CLI message")
    return kind, data


def stdin_to_guest(connection):
    try:
        while data := os.read(sys.stdin.fileno(), CHUNK):
            send(connection, b"I", data)
        send(connection, b"E")
    except OSError:
        # A short-running guest command may exit before consuming stdin.
        return


def run_client(connection, argv):
    send(connection, b"A", json.dumps(argv).encode())
    threading.Thread(target=stdin_to_guest, args=(connection,), daemon=True).start()
    with connection.makefile("rb") as reader:
        while True:
            kind, data = receive(reader)
            if kind == b"X" and len(data) == 1:
                return data[0]
            output = {b"O": sys.stdout.buffer, b"R": sys.stderr.buffer}.get(kind)
            if output is None:
                raise ValueError("Unexpected guest CLI response")
            output.write(data)
            output.flush()


def stop(process):
    if process.poll() is None:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass


def stdin_to_process(reader, process):
    try:
        while True:
            kind, data = receive(reader)
            if kind == b"E" and not data:
                process.stdin.close()
            elif kind == b"I" and not process.stdin.closed:
                try:
                    pending = memoryview(data)
                    while pending:
                        pending = pending[os.write(process.stdin.fileno(), pending):]
                except BrokenPipeError:
                    # Keep watching the connection even if the tool closed its input.
                    pass
            else:
                raise ValueError("Unexpected CLI input message")
    except (EOFError, OSError, ValueError):
        stop(process)


def serve(connection, registry):
    with connection.makefile("rb") as reader:
        try:
            connection.settimeout(5)
            kind, payload = receive(reader)
            argv = json.loads(payload)
            if kind != b"A" or not isinstance(argv, list) or not argv or not all(
                isinstance(arg, str) and "\0" not in arg for arg in argv
            ):
                raise ValueError("Invalid CLI request")
            executable = registry.get(argv[0])
            if executable is None:
                send(connection, b"R", f"Unknown guest CLI: {argv[0]}\n".encode())
                send(connection, b"X", b"\x7f")
                return
            connection.settimeout(None)
            cwd = "/work" if Path("/work").is_mount() else "/home/dev"
            process = subprocess.Popen(
                [executable, *argv[1:]], cwd=cwd, start_new_session=True,
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0,
            )
        except (EOFError, OSError, ValueError) as error:
            send(connection, b"R", f"{error}\n".encode())
            send(connection, b"X", b"\x7e")
            return

        threading.Thread(target=stdin_to_process, args=(reader, process), daemon=True).start()
        with process, selectors.DefaultSelector() as selector:
            selector.register(process.stdout, selectors.EVENT_READ, b"O")
            selector.register(process.stderr, selectors.EVENT_READ, b"R")
            try:
                while selector.get_map():
                    for key, _ in selector.select():
                        data = os.read(key.fd, CHUNK)
                        if data:
                            send(connection, key.data, data)
                        else:
                            selector.unregister(key.fd)
                status = process.wait()
                send(connection, b"X", bytes([status if status >= 0 else 128 - status]))
            finally:
                stop(process)
                connection.shutdown(socket.SHUT_RD)


if __name__ == "__main__":
    with socket.socket(fileno=os.dup(sys.stdin.fileno())) as peer:
        serve(peer, json.loads(Path(sys.argv[1]).read_text()))
