#!/usr/bin/env python3
"""Test stand-in for the service a fleet box announces itself to.

    receiver.py PORT FOLDER LOG [ok|redirect|hostile] [BIND] [ADDRESS]

Serves FOLDER (a static boot set) over GET and judges every POST against the
announcement contract: {"body": <JSON text>, "sig": <ssh-keygen signature>}.
One JSON line per request goes to LOG. ADDRESS is what a body's "address" must
be when that is not where the request comes from (a virtual machine behind NAT).
"""

import base64
import binascii
import ipaddress
import json
import os
import re
import subprocess
import sys
import tempfile
import uuid
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

LIMIT = 4096
FIELDS = {"v", "host_key", "boot_id", "threads", "mem_gib", "disk_gib", "macs", "address"}
RANGES = {"threads": 4096, "mem_gib": 65536, "disk_gib": 10**6}
HOST_KEY = re.compile(r"ssh-ed25519 ([A-Za-z0-9+/]{68})")
BLOB_HEAD = b"\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20"
MAC = re.compile(r"(?:[0-9a-f]{2}:){5}[0-9a-f]{2}")


def is_int(value):
    return type(value) is int


def signed(body, host_key, sig):
    """True when sig is host_key's signature over exactly these bytes."""
    with tempfile.TemporaryDirectory() as folder:
        signers, sigfile = os.path.join(folder, "signers"), os.path.join(folder, "sig")
        with open(signers, "w", encoding="ascii") as out:
            out.write(f"box {host_key}\n")
        with open(sigfile, "w", encoding="utf-8") as out:
            out.write(sig)
        command = ["ssh-keygen", "-Y", "verify", "-f", signers, "-I", "box",
                   "-n", "ctk-ci-announce", "-s", sigfile]
        return subprocess.run(command, input=body, capture_output=True).returncode == 0


def body_problem(body):
    """Why the contract refuses this decoded body, or None."""
    if not isinstance(body, dict) or set(body) != FIELDS:
        return "wrong fields"
    if not is_int(body["v"]) or body["v"] != 1:
        return "v"
    match = HOST_KEY.fullmatch(str(body["host_key"]))
    if not match:
        return "host_key"
    try:
        blob = base64.b64decode(match.group(1), validate=True)
    except binascii.Error:
        return "host_key"
    if not blob.startswith(BLOB_HEAD) or len(blob) != len(BLOB_HEAD) + 32:
        return "host_key"
    try:
        if str(uuid.UUID(body["boot_id"])) != body["boot_id"]:
            return "boot_id"
    except (ValueError, TypeError, AttributeError):
        return "boot_id"
    for name, top in RANGES.items():
        if not is_int(body[name]) or not 1 <= body[name] <= top:
            return name
    macs = body["macs"]
    if not isinstance(macs, list) or not 1 <= len(macs) <= 8:
        return "macs"
    if not all(isinstance(m, str) and MAC.fullmatch(m) for m in macs) or len(set(macs)) != len(macs):
        return "macs"
    try:
        ipaddress.IPv4Address(str(body["address"]))
    except ValueError:
        return "address"
    return None


def problem(raw, address):
    """Why the contract refuses this request from this address, or None."""
    if len(raw) > LIMIT:
        return "over 4 KiB"
    try:
        envelope = json.loads(raw)
        if set(envelope) != {"body", "sig"} or not all(isinstance(v, str) for v in envelope.values()):
            return "wrong envelope"
        text = envelope["body"].encode()
        body = json.loads(text)
    except (ValueError, TypeError):
        return "not JSON"
    why = body_problem(body)
    if why:
        return why
    if body["address"] != address:
        return "address is not the sender's"
    if not signed(text, body["host_key"], envelope["sig"]):
        return "signature"
    return None


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, log, mode, expect, **kwargs):
        self.log, self.mode, self.expect = log, mode, expect
        super().__init__(*args, **kwargs)

    def note(self, **entry):
        with open(self.log, "a", encoding="utf-8") as out:
            out.write(json.dumps({"method": self.command, "path": self.path, **entry}) + "\n")

    def do_GET(self):
        self.note()
        super().do_GET()

    def do_POST(self):
        length = self.headers.get("Content-Length")
        if not length or not length.isdigit():
            self.note(problem="no Content-Length", body="", agent="")
            return self.send_error(411)
        raw = self.rfile.read(min(int(length), LIMIT + 1))
        source = self.expect or self.client_address[0]
        why = problem(raw, source) if self.path == "/announce" else "wrong path"
        self.note(problem=why, body=raw.decode("utf-8", "replace"), agent=self.headers.get("User-Agent", ""))
        if self.mode == "redirect":
            self.send_response(302)
            self.send_header("Location", "/stolen")
            self.send_header("Content-Length", "0")
            return self.end_headers()
        if self.mode == "hostile":
            payload = b"#!/bin/sh\ntouch /t/pwned\n"
            self.send_response(200)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            return self.wfile.write(payload)
        self.send_response(400 if why else 204)
        self.end_headers()

    def log_message(self, *args):
        pass


def main():
    port, folder, log = int(sys.argv[1]), sys.argv[2], sys.argv[3]
    mode = sys.argv[4] if len(sys.argv) > 4 else "ok"
    bind = sys.argv[5] if len(sys.argv) > 5 else "127.0.0.1"
    expect = sys.argv[6] if len(sys.argv) > 6 else None
    handler = partial(Handler, directory=folder, log=log, mode=mode, expect=expect)
    ThreadingHTTPServer((bind, port), handler).serve_forever()


if __name__ == "__main__":
    main()
