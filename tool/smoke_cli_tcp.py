"""Owned loopback scenarios for the real product entries in smoke_cli.py."""

import json
import re
import select
import signal
import socket
import time

LOOPBACK = "127.0.0.1"
DEVICE_QUERY = bytes([0x16, 3])
APP_START = bytes([0x01]) + bytes(7) + b"Meshchan"
SEND = bytes([0x3E, 3, 0xFF, 0xFF, 0xFF, 0, 0xFF])
SEND_ARGS = [
    "datagram", "send", "--json", "--task-timeout=20", "--send-channel=3", "--route-descriptor=0xFF",
    "--data-type=0xFFFF", "--payload-hex=00ff",
]
ENDPOINT_KEYS = {"connection", "host", "port", "portPath", "tcpHost", "tcpPort", "target"}
FAILURE_KEYS = {
    "kind", "stage", "commandOpcode", "expectedResponseOpcode",
    "deviceErrorCode", "deviceErrorName",
}


def _device_info():
    # Fixed v14 DEVICE_INFO layout and synthetic local model/firmware values.
    content = bytearray(82)
    content[:8] = bytes([0x0D, 14, 25, 8, 0x78, 0x56, 0x34, 0x12])
    content[20:29] = b"smoke-tcp"
    content[60:68] = b"smoke-fw"
    return content


def _self_info():
    return (
        bytes([0x05, 1, 20, 22]) + bytes([0xAB]) * 32 + bytes(12)
        + bytes([0x95, 0x44, 0x0D, 0, 0x90, 0xD0, 3, 0, 11, 7])
        + b"smoke-node"
    )


def _remaining(deadline):
    seconds = deadline - time.monotonic()
    if seconds <= 0:
        raise TimeoutError("TCP process watchdog expired")
    return seconds


def _read_exact(peer, count, deadline):
    received = bytearray()
    while len(received) < count:
        peer.settimeout(_remaining(deadline))
        chunk = peer.recv(count - len(received))
        if not chunk:
            raise ValueError("Client closed before completing the expected host frame")
        received.extend(chunk)
    return received


def _expect_frame(peer, expected, deadline):
    header = _read_exact(peer, 3, deadline)
    size = int.from_bytes(header[1:], "little")
    if header[0] != 0x3C or not 1 <= size <= 176:
        raise ValueError("Client sent an invalid host frame header")
    frame = _read_exact(peer, size, deadline)
    if frame != expected:
        raise ValueError(f"Expected host frame {expected.hex()}, got {frame.hex()}")


def _reply(peer, content, deadline):
    peer.settimeout(_remaining(deadline))
    peer.sendall(b">" + len(content).to_bytes(2, "little") + content)


def _object(value):
    if not isinstance(value, dict):
        raise ValueError("Expected a JSON object")
    return value


def _no_endpoint(value):
    if isinstance(value, dict):
        if ENDPOINT_KEYS.intersection(value):
            raise ValueError("Unexpected endpoint fields")
        for item in value.values():
            _no_endpoint(item)
    elif isinstance(value, list):
        for item in value:
            _no_endpoint(item)
    elif isinstance(value, str) and LOOPBACK in value:
        raise ValueError("Unexpected loopback address")


def _no_endpoint_diagnostic(stderr, port):
    if LOOPBACK in stderr or "SocketException" in stderr or re.search(
        rf"\b{port}\b", stderr,
    ):
        raise ValueError("Diagnostic exposed an endpoint or native socket exception")


def _tcp_check(checks, name, prefix, cwd, arguments, *, send=False,
               stop=None, disconnect=False, validate=None, **kwargs):
    # The process owns the active attempt. This fixture owns only its listener
    # and accepted peer, and stays alive while observing client EOF.
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.bind((LOOPBACK, 0))
        listener.listen()
        port = listener.getsockname()[1]
        opcodes = []
        observed_eof = False

        def interact(child, deadline):
            nonlocal observed_eof
            # Detect early usage/build failures and preserve the child's
            # diagnostics instead of waiting out the whole accept watchdog.
            while not select.select([listener], [], [], min(_remaining(deadline), 0.1))[0]:
                if child.poll() is not None:
                    raise ValueError(f"Product exited {child.returncode} before connecting")
            listener.settimeout(_remaining(deadline))
            peer, _ = listener.accept()
            with peer:
                def expect(frame):
                    _expect_frame(peer, frame, deadline)
                    opcodes.append(frame[0])

                expect(DEVICE_QUERY)
                if stop is not None:
                    # Accept and the first command establish initialization
                    # wait deterministically, while DEVICE_INFO is withheld.
                    child.send_signal(stop)
                elif disconnect:
                    peer.shutdown(socket.SHUT_WR)
                else:
                    _reply(peer, _device_info(), deadline)
                    expect(APP_START)
                    _reply(peer, _self_info(), deadline)
                    if send:
                        expect(SEND)
                        _reply(peer, b"\x00", deadline)

                peer.settimeout(_remaining(deadline))
                if peer.recv(1):
                    raise ValueError("Client sent an unexpected extra host frame before EOF")
                observed_eof = True

        def verify(stdout):
            # The invocation has exited. Any later connection made during the
            # attempt would still be queued on this owned listener.
            listener.setblocking(False)
            try:
                extra, _ = listener.accept()
            except BlockingIOError:
                pass
            else:
                extra.close()
                raise ValueError("Product started an unexpected additional TCP connection")
            if validate is not None:
                validate(stdout, port)

        def stderr_check(stderr):
            _no_endpoint_diagnostic(stderr, port)
            if disconnect:
                records = re.findall(r"Error: Session failure: (\{[^\n]*\})", stderr)
                if len(records) != 1:
                    raise ValueError("Expected one JSON Session failure")
                failure = _object(json.loads(records[0]))
                if (set(failure) != FAILURE_KEYS or failure["kind"] != "disconnected"
                        or failure["stage"] != "initializing"):
                    raise ValueError("Unexpected Session failure projection")

        value = checks.check(
            name, [*prefix, *arguments, f"--tcp-host={LOOPBACK}", f"--tcp-port={port}"],
            cwd, interact=interact, validate=verify, validate_error=stderr_check,
            **kwargs,
        )
        checks.records[-1]["ownedTcp"] = {
            "acceptedConnections": 1,
            "hostCommandOpcodes": opcodes,
            "clientEofObserved": observed_eof,
        }
        return value


def _info(stdout, port):
    value = _object(json.loads(stdout))
    if (value.get("schemaVersion") != 1 or value.get("command") != "info"
            or "port" in value
            or value.get("connection") != {"kind": "tcp", "host": LOOPBACK, "port": port}
            or value.get("initializationCompleted") is not True
            or value.get("sessionClosed") is not True
            or _object(value.get("device")).get("hardwareModel") != "smoke-tcp"
            or _object(value.get("self")).get("nodeName") != "smoke-node"):
        raise ValueError("Expected initialized and closed TCP Info projection")


def _send_accepted(value):
    _no_endpoint(value)
    send = _object(_object(value.get("result")).get("send"))
    if (send.get("localWriteCompleted") is not True
            or send.get("localOkObserved") is not True
            or send.get("deviceAcceptanceConfirmed") is not True):
        raise ValueError("Local write and the peer's OK did not confirm send acceptance")


def _send_result(stdout, *, recorded=False):
    value = _object(json.loads(stdout))
    _send_accepted(value)
    if (value.get("schemaVersion") != 1 or value.get("command") != "datagram"
            or value.get("operation") != "send" or value.get("exitCode") != 0
            or value.get("reason") != "completed"):
        raise ValueError("Expected one successful product send result")
    cleanup = _object(value.get("cleanup"))
    if recorded:
        recording = _object(value.get("recording"))
        if (recording.get("fullySuccessful") is not True
                or any(_object(recording.get(phase)).get("state") != "committed"
                       for phase in ("registration", "logical", "cleanup"))
                or cleanup.get("aggregate") != "succeeded"
                or _object(value.get("signalCleanup")).get("state") != "succeeded"
                or _object(value.get("storageClose")).get("state") != "closed"
                or not isinstance(recording.get("runId"), str)):
            raise ValueError("Expected committed recording with actual release")
    elif cleanup.get("state") != "succeeded" or "recording" in value:
        raise ValueError("Expected unrecorded send with successful cleanup")
    return value


def _watch_stopped(stdout, stop, exit_code):
    events = [_object(json.loads(line)) for line in stdout.splitlines()]
    _no_endpoint(events)
    if (not events or any(e.get("schemaVersion") != 1 or e.get("command") != "watch"
                          or e.get("event") != "state" for e in events[:-1])
            or not any(e.get("state") == "initializing" for e in events[:-1])
            or events[-1] != {"schemaVersion": 1, "command": "watch", "event": "end",
                              "reason": stop.name.lower(), "exitCode": exit_code,
                              "cleanup": "succeeded"}):
        raise ValueError("Expected Watch states and a sole final signal end")


def tcp_product_checks(checks, label, prefix, cwd, data):
    _tcp_check(checks, f"{label}: TCP Info initializes and closes", prefix, cwd,
               ["info", "--json"], out="", validate=_info)
    _tcp_check(checks, f"{label}: TCP send gets device OK and closes",
               [*prefix, "--data-dir", str(data)], cwd, SEND_ARGS,
               send=True, out="", validate=lambda stdout, _: _send_result(stdout))
    for stop, code in ((signal.SIGINT, 130), (signal.SIGTERM, 143)):
        _tcp_check(
            checks, f"{label}: TCP Watch {stop.name} during initialization wait",
            prefix, cwd, ["watch", "--json", "--timeout=30", "--init-timeout=35"],
            stop=stop, code=code, out="", err=("Stopping; waiting for transport cleanup.",),
            validate=lambda stdout, _: _watch_stopped(stdout, stop, code),
        )
    _tcp_check(checks, f"{label}: TCP Info disconnect during initialization", prefix,
               cwd, ["info", "--json", "--verbose"], disconnect=True, code=69)
    _tcp_check(checks, f"{label}: TCP Info final stdout pipe closed", prefix, cwd,
               ["info", "--json"], code=74, broken_pipe=True,
               err=("Error: CLI output failed.",))


def tcp_recording_checks(checks, prefix, cwd, data, version):
    start = [*prefix, "--data-dir", str(data)]
    stdout = _tcp_check(
        checks, "relocated: record actual TCP send", start, cwd,
        [*SEND_ARGS, "--record"], send=True, out="",
        validate=lambda value, _: _send_result(value, recorded=True),
    )
    run_id = json.loads(stdout)["recording"]["runId"]
    if not (data / "meshchan.sqlite").is_file():
        raise ValueError("Recorded TCP send did not commit a real SQLite file")

    def verify_run(rows):
        if not isinstance(rows, list) or len(rows) != 1:
            raise ValueError("Expected one persisted TCP send recording")
        run = _object(rows[0])
        _send_accepted(run)
        if (run.get("runId") != run_id or run.get("appVersion") != version
                or run.get("operation") != "send" or run.get("recordState") != "settled"
                or _object(run.get("result")).get("reason") != "completed"
                or _object(run.get("cleanup")).get("aggregate") != "succeeded"):
            raise ValueError("Persisted run does not match the completed TCP attempt")

    def history(stdout):
        value = _object(json.loads(stdout))
        _no_endpoint(value)
        if (value.get("schemaVersion") != 1 or value.get("exitCode") != 0
                or _object(value.get("storageClose")).get("state") != "closed"):
            raise ValueError("Expected History schema 1 and actual close")
        verify_run(value.get("items"))

    def export(stdout):
        value = _object(json.loads(stdout))
        _no_endpoint(value)
        if (set(value) != {"diagnosticSummaryFormatVersion", "exportedAt", "runs"}
                or value.get("diagnosticSummaryFormatVersion") != 1):
            raise ValueError("Expected safe export schema 1")
        verify_run(value.get("runs"))

    checks.check("relocated: read recorded TCP send in History", [*start, "history", "list",
                 "--json"], cwd, out="", validate=history)
    checks.check("relocated: safe export of recorded TCP send", [*start, "history", "export"],
                 cwd, out="", validate=export)
