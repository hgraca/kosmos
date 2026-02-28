#!/usr/bin/env python3
import json
import os
import ssl
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse


OPENBAO_AUTH_URL_ENDPOINT = os.getenv(
    "OPENBAO_AUTH_URL_ENDPOINT",
    "https://openbao.kosmos.local/v1/auth/oidc/oidc/auth_url",
)
OPENBAO_OIDC_REDIRECT_URI = os.getenv(
    "OPENBAO_OIDC_REDIRECT_URI",
    "https://openbao.kosmos.local/sso-callback",
)
OPENBAO_OIDC_ROLE = os.getenv("OPENBAO_OIDC_ROLE", "reader")
LISTEN_HOST = os.getenv("OPENBAO_SSO_LAUNCHER_HOST", "0.0.0.0")
LISTEN_PORT = int(os.getenv("OPENBAO_SSO_LAUNCHER_PORT", "8080"))
OPENBAO_FALLBACK_UI_URL = os.getenv("OPENBAO_FALLBACK_UI_URL", "/ui/vault/auth?with=oidc")


class Handler(BaseHTTPRequestHandler):
    def _json_request(self, url, method="GET", data=None):
        req = urllib.request.Request(
            url,
            data=(json.dumps(data).encode("utf-8") if data is not None else None),
            headers={"Content-Type": "application/json"} if data is not None else {},
            method=method,
        )
        ssl_context = None
        if urlparse(url).scheme == "https":
            ssl_context = ssl._create_unverified_context()
        with urllib.request.urlopen(req, timeout=10, context=ssl_context) as response:
            return json.loads(response.read().decode("utf-8"))

    def _resolve_auth_url(self):
        auth_payload = self._json_request(
            OPENBAO_AUTH_URL_ENDPOINT,
            method="POST",
            data={
                "redirect_uri": OPENBAO_OIDC_REDIRECT_URI,
                "role": OPENBAO_OIDC_ROLE,
            },
        )
        redirect_url = (auth_payload.get("data") or {}).get("auth_url")
        if not redirect_url:
            raise ValueError("auth_url missing")
        return redirect_url

    def _callback_exchange(self, state, code):
        callback_url = (
            "https://openbao.kosmos.local/v1/auth/oidc/oidc/callback"
            f"?state={state}&code={code}"
        )
        callback_payload = self._json_request(callback_url, method="GET")
        auth = callback_payload.get("auth") or {}
        client_token = auth.get("client_token")
        if not client_token:
            raise ValueError("client token missing")
        return {
            "userRootNamespace": "",
            "displayName": f"oidc-{auth.get('accessor', '')}" if auth.get("accessor") else "oidc",
            "backend": {
                "type": "token",
                "typeDisplay": "Token",
                "description": "Token authentication.",
                "tokenPath": "id",
                "displayNamePath": "display_name",
                "formAttributes": ["token"],
            },
            "token": client_token,
            "policies": auth.get("policies", []),
            "renewable": bool(auth.get("renewable")),
            "entity_id": auth.get("entity_id", ""),
            "ttl": int(auth.get("lease_duration") or 0),
        }

    def _render_token_bootstrap_html(self, token_payload):
        payload_json = json.dumps(token_payload)
        return f"""<!doctype html>
<html lang=\"en\">
<head>
  <meta charset=\"utf-8\" />
  <meta name=\"viewport\" content=\"width=device-width, initial-scale=1\" />
  <title>OpenBao SSO</title>
</head>
<body>
  <p>Signing you in to OpenBao...</p>
  <script>
    (function () {{
      const tokenStorageKey = 'vault-token\\u26031';
      const auth = {payload_json};
      auth.tokenExpirationEpoch = Date.now() + (Number(auth.ttl || 0) * 1000);
      localStorage.setItem('selectedAuth', 'oidc');
      localStorage.setItem(tokenStorageKey, JSON.stringify(auth));
      window.location.replace('/ui/vault/secrets');
    }})();
  </script>
</body>
</html>
"""

    def _handle(self, include_body):
        if self.path == "/health":
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            if include_body:
                self.wfile.write(b"ok")
            return

        parsed = urlparse(self.path)
        path = parsed.path

        if path not in ("/sso-login", "/sso-login/", "/sso-callback", "/sso-callback/"):
            self.send_response(404)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            if include_body:
                self.wfile.write(b"not found")
            return

        if path in ("/sso-callback", "/sso-callback/"):
            query = parse_qs(parsed.query)
            state = (query.get("state") or [""])[0]
            code = (query.get("code") or [""])[0]
            if not state or not code:
                self.send_response(302)
                self.send_header("Cache-Control", "no-store")
                self.send_header("Location", OPENBAO_FALLBACK_UI_URL)
                self.end_headers()
                return

            try:
                token_payload = self._callback_exchange(state, code)
                html = self._render_token_bootstrap_html(token_payload).encode("utf-8")
            except (urllib.error.URLError, ValueError, json.JSONDecodeError):
                self.send_response(302)
                self.send_header("Cache-Control", "no-store")
                self.send_header("Location", OPENBAO_FALLBACK_UI_URL)
                self.end_headers()
                return

            self.send_response(200)
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(html)))
            self.end_headers()
            if include_body:
                self.wfile.write(html)
            return

        try:
            redirect_url = self._resolve_auth_url()
        except (urllib.error.URLError, ValueError, json.JSONDecodeError):
            self.send_response(502)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            if include_body:
                self.wfile.write(b"unable to resolve openbao sso redirect")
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
