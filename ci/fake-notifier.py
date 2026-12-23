#!/usr/bin/env python3
"""fake-notifier.py - a notification endpoint that only counts.

A tiny HTTP server for the end-to-end job (and for trying the webhook mode by
hand). It accepts the JSON object homelab-notify posts in webhook mode, appends
it as one line to a log file, and answers 200. Anything that is not such an
object is answered 400 and not logged, so a malformed alert fails the test
instead of being counted.

  python3 ci/fake-notifier.py --port 8099 --log /tmp/homelab-alerts.jsonl
  HOMELAB_NOTIFY=webhook
  HOMELAB_NOTIFY_URL=http://127.0.0.1:8099/alerts

--port 0 picks a free port and prints it. It listens on 127.0.0.1 only.
"""
import argparse
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

FIELDS = {"title": str, "message": str, "priority": str, "key": str, "host": str, "resolved": bool}


class Handler(BaseHTTPRequestHandler):
    log_path = ""

    def reply(self, code, text):
        body = (text + "\n").encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):  # noqa: N802 (the name is fixed by http.server)
        self.reply(200, "ok")

    def do_POST(self):  # noqa: N802
        try:
            length = int(self.headers.get("Content-Length", "0"))
            alert = json.loads(self.rfile.read(length))
        except (ValueError, OSError):
            return self.reply(400, "not JSON")
        if not isinstance(alert, dict):
            return self.reply(400, "not an object")
        for name, kind in FIELDS.items():
            if not isinstance(alert.get(name), kind):
                return self.reply(400, f"field '{name}' is missing or not a {kind.__name__}")
        with open(self.log_path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(alert, sort_keys=True) + "\n")
        return self.reply(200, "logged")

    def log_message(self, fmt, *args):  # keep the job log to the alerts themselves
        pass


def main():
    ap = argparse.ArgumentParser(description="count webhook alerts")
    ap.add_argument("--port", type=int, default=8099)
    ap.add_argument("--log", required=True, help="file that gets one JSON line per alert")
    args = ap.parse_args()
    Handler.log_path = args.log
    open(args.log, "a", encoding="utf-8").close()
    server = HTTPServer(("127.0.0.1", args.port), Handler)
    print(f"listening on 127.0.0.1:{server.server_address[1]}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
