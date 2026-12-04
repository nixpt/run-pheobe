#!/usr/bin/env python3
"""A tiny OpenAI-shaped stub for run-pheobe's self-test: no model needed.

Serves POST <anything>/chat/completions with a canned two-step script that is
chosen by how many tool results the conversation already holds:

    0 tool results -> call the `write` tool (creates hello.txt)
    1 tool result  -> call the `handoff` tool (ok: true)

If STUB_API_KEY is set, requests without `Authorization: Bearer <key>` get 401.
Every request appends one line ("ok" or "unauthorized") to STUB_LOG, never the
key itself.

    stub_server.py <port-file>     binds 127.0.0.1 on a free port, writes it to <port-file>
"""
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

KEY = os.environ.get("STUB_API_KEY", "")
LOG = os.environ.get("STUB_LOG", "")


def call(name, args):
    return {
        "choices": [
            {
                "message": {
                    "role": "assistant",
                    "content": None,
                    "tool_calls": [
                        {
                            "id": "call_" + name,
                            "type": "function",
                            "function": {"name": name, "arguments": json.dumps(args)},
                        }
                    ],
                }
            }
        ],
        "usage": {"total_tokens": 11},
    }


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def _send(self, code, body):
        raw = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        req = json.loads(self.rfile.read(length) or b"{}")
        if KEY and self.headers.get("Authorization") != "Bearer " + KEY:
            self._note("unauthorized")
            self._send(401, {"error": {"message": "bad key"}})
            return
        if not self.path.endswith("/chat/completions"):
            self._send(404, {"error": {"message": "not found"}})
            return
        self._note("ok")
        tool_results = sum(1 for m in req.get("messages", []) if m.get("role") == "tool")
        if tool_results == 0:
            self._send(200, call("write", {"path": "hello.txt", "content": "hello from the stub\n"}))
        else:
            self._send(
                200,
                call(
                    "handoff",
                    {"ok": True, "summary": "wrote hello.txt", "next_steps": ["review hello.txt"], "doubts": []},
                ),
            )

    def _note(self, what):
        if LOG:
            with open(LOG, "a", encoding="utf-8") as f:
                f.write(what + "\n")


def main():
    server = HTTPServer(("127.0.0.1", 0), Handler)
    with open(sys.argv[1], "w", encoding="utf-8") as f:
        f.write(str(server.server_address[1]))
    server.serve_forever()


if __name__ == "__main__":
    main()
