"""Minimal, GUI-safe obs-websocket v5 client (standard library only).

Extracted from the tiny client in ``automate.py``, but instead of calling
``sys.exit`` on errors it raises :class:`ObsWSError` so the Qt app can show a
toast and keep running.
"""

import base64
import hashlib
import json
import os
import socket
import struct
import uuid


class ObsWSError(RuntimeError):
    """Raised when OBS is unreachable, rejects auth, or a request fails."""


class ObsWS:
    def __init__(self, host="127.0.0.1", port=4455, password="", timeout=3.0):
        self._buf = b""
        self._sock = socket.create_connection((host, port), timeout=timeout)
        self._sock.settimeout(timeout)
        try:
            self._handshake(host, port)
            self._identify(password)
        except Exception:
            self.close()
            raise

    def __enter__(self):
        return self

    def __exit__(self, *_exc):
        self.close()

    def close(self):
        try:
            self._sock.close()
        except OSError:
            pass

    # --- WebSocket plumbing -------------------------------------------------

    def _handshake(self, host, port):
        key = base64.b64encode(os.urandom(16)).decode()
        request = (
            f"GET / HTTP/1.1\r\nHost: {host}:{port}\r\n"
            "Upgrade: websocket\r\nConnection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n"
            "Sec-WebSocket-Protocol: obswebsocket.json\r\n\r\n"
        )
        self._sock.sendall(request.encode())

        response = b""
        while b"\r\n\r\n" not in response:
            chunk = self._sock.recv(4096)
            if not chunk:
                raise ObsWSError("OBS closed the connection during handshake")
            response += chunk
            if len(response) > 65536:
                raise ObsWSError("handshake response too large")

        head, _, rest = response.partition(b"\r\n\r\n")
        if b" 101 " not in head.split(b"\r\n", 1)[0]:
            raise ObsWSError("WebSocket handshake with OBS failed")
        # OBS may send the Hello frame in the same TCP read as the headers.
        self._buf = rest

    def _read(self, count):
        data = bytearray()
        if self._buf:
            take = min(count, len(self._buf))
            data += self._buf[:take]
            self._buf = self._buf[take:]
        while len(data) < count:
            chunk = self._sock.recv(count - len(data))
            if not chunk:
                raise ObsWSError("OBS closed the connection")
            data += chunk
        return bytes(data)

    def _recv(self):
        data = b""
        while True:
            b0, b1 = self._read(2)
            opcode = b0 & 0x0F
            masked = b1 & 0x80
            length = b1 & 0x7F

            if length == 126:
                length = struct.unpack(">H", self._read(2))[0]
            elif length == 127:
                length = struct.unpack(">Q", self._read(8))[0]

            payload = self._read(length)
            if masked:
                mask = payload[:4]
                payload = bytes(
                    b ^ mask[i % 4] for i, b in enumerate(payload[4:])
                )

            if opcode == 0x8:  # close
                raise ObsWSError("OBS closed the connection")
            if opcode == 0x9:  # ping -> pong
                self._send_frame(0xA, payload)
                continue
            if opcode == 0xA:  # pong
                continue
            if opcode in (0x0, 0x1):  # continuation / text
                data += payload
                if b0 & 0x80:
                    return json.loads(data)

    def _send_frame(self, opcode, data):
        header = bytearray([0x80 | opcode])
        length = len(data)
        if length < 126:
            header.append(0x80 | length)
        elif length < 65536:
            header.append(0x80 | 126)
            header += struct.pack(">H", length)
        else:
            header.append(0x80 | 127)
            header += struct.pack(">Q", length)

        mask = os.urandom(4)
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(data))
        self._sock.sendall(bytes(header) + mask + masked)

    def _send(self, obj):
        self._send_frame(0x1, json.dumps(obj).encode())

    # --- obs-websocket protocol --------------------------------------------

    def _identify(self, password):
        hello = self._recv()
        if hello.get("op") != 0:
            raise ObsWSError("OBS did not send a Hello message")

        data = {"rpcVersion": 1, "eventSubscriptions": 0}
        auth = hello.get("d", {}).get("authentication")
        if auth:
            if not password:
                raise ObsWSError("OBS requires a WebSocket password")
            secret = base64.b64encode(
                hashlib.sha256((password + auth["salt"]).encode()).digest()
            ).decode()
            data["authentication"] = base64.b64encode(
                hashlib.sha256((secret + auth["challenge"]).encode()).digest()
            ).decode()

        self._send({"op": 1, "d": data})
        identified = self._recv()
        if identified.get("op") != 2:
            raise ObsWSError("OBS rejected the WebSocket connection")

    def request(self, request_type, request_data=None):
        request_id = str(uuid.uuid4())
        self._send({
            "op": 6,
            "d": {
                "requestType": request_type,
                "requestId": request_id,
                "requestData": request_data or {},
            },
        })

        while True:
            message = self._recv()
            if message.get("op") != 7:
                continue
            payload = message.get("d", {})
            if payload.get("requestId") != request_id:
                continue
            status = payload.get("requestStatus", {})
            if not status.get("result"):
                detail = status.get("comment") or status.get("code")
                raise ObsWSError(f"{request_type} failed: {detail}")
            return payload.get("responseData", {})
