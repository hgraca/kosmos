import http.server
import ipaddress
import os
import threading
import time
import urllib.request


DEFAULT_URLS = [
    "https://raw.githubusercontent.com/firehol/blocklist-ipsets/master/firehol_level1.netset",
    "https://feodotracker.abuse.ch/downloads/ipblocklist.txt",
]
DEFAULT_COUNTRY_CODES = ["ru", "by", "ir", "hu", "sk", "cn"]
COUNTRY_URL_TEMPLATE = "https://www.ipdeny.com/ipblocks/data/aggregated/{code}-aggregated.zone"


def _parse_line(line):
    line = line.strip()
    if not line or line.startswith("#"):
        return None
    # Some lists include inline comments.
    if " " in line:
        line = line.split(" ", 1)[0]
    if "\t" in line:
        line = line.split("\t", 1)[0]
    try:
        if "/" in line:
            return ipaddress.ip_network(line, strict=False)
        return ipaddress.ip_network(line + "/32", strict=False)
    except ValueError:
        return None


def fetch_blocklist(urls):
    networks = []
    for url in urls:
        try:
            with urllib.request.urlopen(url, timeout=10) as resp:
                data = resp.read().decode("utf-8", errors="replace")
        except Exception:
            continue
        for raw in data.splitlines():
            net = _parse_line(raw)
            if net is not None:
                networks.append(net)
    return networks


def fetch_country_blocklist(country_codes):
    networks = []
    for code in country_codes:
        url = COUNTRY_URL_TEMPLATE.format(code=code.lower())
        try:
            with urllib.request.urlopen(url, timeout=10) as resp:
                data = resp.read().decode("utf-8", errors="replace")
        except Exception:
            continue
        for raw in data.splitlines():
            net = _parse_line(raw)
            if net is not None:
                networks.append(net)
    return networks


class BlocklistState:
    def __init__(self, urls, refresh_seconds, country_codes):
        self.urls = urls
        self.refresh_seconds = refresh_seconds
        self.country_codes = country_codes
        self.networks = []
        self.lock = threading.Lock()

    def refresh(self):
        networks = fetch_blocklist(self.urls)
        networks.extend(fetch_country_blocklist(self.country_codes))
        with self.lock:
            self.networks = networks

    def start_refresher(self):
        def loop():
            while True:
                self.refresh()
                time.sleep(self.refresh_seconds)

        t = threading.Thread(target=loop, daemon=True)
        t.start()

    def is_blocked(self, ip_str):
        try:
            ip = ipaddress.ip_address(ip_str)
        except ValueError:
            return False
        if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved:
            return False
        with self.lock:
            for net in self.networks:
                if ip.version == net.version and ip in net:
                    return True
        return False


class Handler(http.server.BaseHTTPRequestHandler):
    state = None

    def _client_ip(self):
        xff = self.headers.get("X-Forwarded-For", "")
        if xff:
            return xff.split(",")[0].strip()
        return self.client_address[0]

    def _respond(self, code, body):
        self.send_response(code)
        self.send_header("Content-Type", "text/plain")
        self.end_headers()
        self.wfile.write(body.encode("utf-8"))

    def do_GET(self):
        if self.path == "/health":
            self._respond(200, "ok")
            return
        ip_str = self._client_ip()
        if self.state.is_blocked(ip_str):
            self._respond(403, "blocked\n")
            return
        self._respond(200, "ok\n")

    def log_message(self, format, *args):
        return


def main():
    urls_env = os.getenv("BLOCKLIST_URLS", "")
    urls = [u.strip() for u in urls_env.split(",") if u.strip()] or DEFAULT_URLS
    countries_env = os.getenv("GEOIP_BLOCK_COUNTRIES", "")
    country_codes = [c.strip().lower() for c in countries_env.split(",") if c.strip()] or DEFAULT_COUNTRY_CODES
    refresh_seconds = int(os.getenv("BLOCKLIST_REFRESH_SECONDS", "3600"))
    port = int(os.getenv("BLOCKLIST_PORT", "8080"))

    state = BlocklistState(urls, refresh_seconds, country_codes)
    state.refresh()
    state.start_refresher()
    Handler.state = state

    with http.server.ThreadingHTTPServer(("", port), Handler) as httpd:
        httpd.serve_forever()


if __name__ == "__main__":
    main()
