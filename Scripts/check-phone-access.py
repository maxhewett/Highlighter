#!/usr/bin/env python3
"""Check either phone access mode on a running Highlighter server."""
import argparse
from http.client import HTTPConnection, HTTPSConnection
from http.cookies import SimpleCookie
import json
from pathlib import Path
import ssl
from urllib.error import HTTPError
from urllib.parse import urlencode, urlsplit
from urllib.request import HTTPSHandler, HTTPRedirectHandler, ProxyHandler, Request, build_opener


class KeepRedirects(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, default=Path("Configuration/local.json"))
    parser.add_argument("--url", help="Network address of the running WebUI")
    parser.add_argument("--ca-file", type=Path, help="Trusted CA PEM for a custom server certificate")
    args = parser.parse_args()
    config = json.loads(args.config.read_text())
    settings = config.get("phoneAccess") or {}
    base = args.url
    if base is None:
        host = config.get("host", "127.0.0.1")
        host = f"[{host}]" if host == "::1" else host
        localhost = build_opener(ProxyHandler({}))
        with localhost.open(f"http://{host}:{config.get('port', 8797)}/api/v1/status", timeout=5) as response:
            base = json.load(response).get("phoneURL")
        if not base:
            parser.error("The running server reports no network URL.")
    base = base.rstrip("/")
    network_url = urlsplit(base)
    auth_required = network_url.scheme == "https"
    context = None
    handlers = [ProxyHandler({}), KeepRedirects()]
    if auth_required:
        ca_file = args.ca_file or Path(settings["certificatePath"]).with_name("Highlighter-Phone-Root.pem")
        context = ssl.create_default_context(cafile=str(ca_file))
        handlers.append(HTTPSHandler(context=context))
    client = build_opener(*handlers)
    origin = {"Origin": base}

    def check(path, expected, body=None, headers=None, limit=2 * 1024 * 1024):
        data = urlencode(body).encode() if body is not None else None
        request = Request(base + path, data=data, headers=headers or {})
        try:
            response = client.open(request, timeout=10)
        except HTTPError as error:
            response = error
        with response:
            assert response.code == expected, (path, response.code, expected)
            return response.headers, response.read(limit)

    def check_socket(headers, expected):
        args = (network_url.hostname, network_url.port)
        connection = HTTPSConnection(*args, context=context, timeout=10) if auth_required else HTTPConnection(*args, timeout=10)
        try:
            connection.request("GET", "/api/v1/changes", headers=headers)
            response = connection.getresponse()
            assert response.status == expected, (response.status, expected)
        finally:
            connection.close()

    websocket = origin | {"Connection": "Upgrade", "Upgrade": "websocket", "Sec-WebSocket-Version": "13",
                          "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ=="}
    _, login = check("/", 200)
    check("/", 403, headers={"Host": "127.0.0.1"})
    if not auth_required:
        assert b'action="/phone/sign-in"' not in login and b'id="root"' in login
        _, library = check("/api/v1/library", 200)
        recordings = json.loads(library)["recordings"]
        recording = next((item for item in recordings if item["state"] == "ready"), None)
        if recording:
            path = f"/api/v1/recordings/{recording['id']}"
            headers, chunk = check(path + "/stream", 206, headers={"Range": "bytes=0-511"})
            assert len(chunk) == 512 and headers["Content-Range"].startswith("bytes 0-511/")
            check(path + "/match", 200)
            check(path + "/favorite?value=true", 403, {}, {"Origin": "https://example.invalid"})
        _, status = check("/api/v1/status", 200)
        full_access = json.loads(status)["canManageSettings"]
        check("/api/v1/folders", 403, {}, {"Origin": "https://example.invalid"})
        check("/api/v1/publishing/discord", 200 if full_access else 403)
        check_socket(websocket, 101)
        print(f"Verified trusted-network WebUI, same-origin writes, and {'full' if full_access else 'limited'} management.")
        return

    assert b'action="/phone/sign-in"' in login
    for path in ("/api/v1/status", "/api/v1/library", "/api/v1/reels/00000000-0000-0000-0000-000000000000/video"):
        check(path, 401)
    sign_in_form = {"Content-Type": "application/x-www-form-urlencoded"}
    secret = Path(settings["passwordPath"]).read_text().strip()
    check("/phone/sign-in", 403, {"password": "fixture"}, sign_in_form)
    check("/phone/sign-in", 401, {"password": "fixture"}, origin | sign_in_form)
    headers, _ = check("/phone/sign-in", 303, {"password": secret}, origin | sign_in_form)
    cookie = SimpleCookie(headers["Set-Cookie"])["__Host-highlighter"]
    assert cookie["secure"] and cookie["httponly"] and cookie["samesite"] == "Strict" and cookie["path"] == "/"
    authenticated = {"Cookie": f"{cookie.key}={cookie.value}"}

    _, web = check("/", 200, headers=authenticated)
    assert b'action="/phone/sign-in"' not in web and b'id="root"' in web
    _, status = check("/api/v1/status", 200, headers=authenticated)
    assert not json.loads(status)["localOnly"]
    _, library = check("/api/v1/library", 200, headers=authenticated)
    recording = next((item for item in json.loads(library)["recordings"] if item["state"] == "ready"), None)
    if recording:
        path = f"/api/v1/recordings/{recording['id']}"
        check(path + "/stream", 401, headers={"Range": "bytes=0-511"})
        headers, chunk = check(path + "/stream", 206, headers=authenticated | {"Range": "bytes=0-511"})
        assert len(chunk) == 512 and headers["Content-Range"].startswith("bytes 0-511/")
        check(path + "/favorite?value=true", 403, {}, authenticated | {"Origin": "https://example.invalid"})

    check_socket(websocket, 401)
    check_socket(websocket | authenticated, 101)
    check("/phone/sign-out", 303, {}, origin | authenticated)
    check("/api/v1/library", 401, headers=authenticated)
    print("Verified certificate trust, sign-in and sign-out, cross-origin rejection, protected WebSocket and media routes.")


if __name__ == "__main__":
    main()
