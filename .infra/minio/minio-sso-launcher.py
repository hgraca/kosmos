#!/usr/bin/env python3
import json
import os
import ssl
import urllib.error
import urllib.request
from urllib.parse import urlparse
from http.server import BaseHTTPRequestHandler, HTTPServer


MINIO_LOGIN_API_URL = os.getenv("MINIO_LOGIN_API_URL", "https://minio.kosmos.local/api/v1/login")
LISTEN_HOST = os.getenv("MINIO_SSO_LAUNCHER_HOST", "0.0.0.0")
LISTEN_PORT = int(os.getenv("MINIO_SSO_LAUNCHER_PORT", "8080"))


class Handler(BaseHTTPRequestHandler):
    def _handle(self, include_body):
        if self.path == "/health":
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            if include_body:
                self.wfile.write(b"ok")
            return

        if self.path not in ("/sso-login", "/sso-login/"):
            self.send_response(404)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            if include_body:
                self.wfile.write(b"not found")
            return

        try:
            req = urllib.request.Request(MINIO_LOGIN_API_URL, method="GET")
            ssl_context = None
            if urlparse(MINIO_LOGIN_API_URL).scheme == "https":
                ssl_context = ssl._create_unverified_context()
            with urllib.request.urlopen(req, timeout=10, context=ssl_context) as response:
                payload = json.loads(response.read().decode("utf-8"))
            redirect_rules = payload.get("redirectRules") or []
            redirect_url = (redirect_rules[0] if redirect_rules else {}).get("redirect")
            if not redirect_url:
                raise ValueError("redirect URL missing")
        except (urllib.error.URLError, ValueError, json.JSONDecodeError):
            self.send_response(502)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            if include_body:
                self.wfile.write(b"unable to resolve minio sso redirect")
            return

        self.send_response(302)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Location", redirect_url)
        self.end_headers()

    def do_GET(self):
        self._handle(include_body=True)

    def do_HEAD(self):
        self._handle(include_body=False)

    def log_message(self, format, *args):
        return


def main():
    server = HTTPServer((LISTEN_HOST, LISTEN_PORT), Handler)
    server.serve_forever()


if __name__ == "__main__":
    main()
