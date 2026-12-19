"""Exercise the real NSURLSession transport against a loopback-only fixture."""
from email.parser import BytesParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import subprocess
import sys
import threading


class Immich(BaseHTTPRequestHandler):
    redirected = False
    uploads = []

    def log_message(self, *args):
        pass

    def respond(self, code, value):
        self.send_response(code)
        if code == 307:
            self.send_header("Location", "/unexpected")
        self.end_headers()
        self.wfile.write(json.dumps(value).encode() if value else b"<html>Sign in</html>")

    def handle_request(self):
        key = self.headers.get("x-api-key")
        if self.path == "/unexpected":
            Immich.redirected = True
        if key == "redirect":
            return self.respond(307, {})
        if key == "invalid":
            return self.respond(401, {})
        if key == "html":
            return self.respond(200, None)
        if self.command == "GET":
            assert self.path == "/photos/api/api-keys/me"
            permissions = {"upload": ["asset.upload"], "all": ["all"], "readonly": ["asset.read"]}
            return self.respond(200, {"permissions": permissions[key]})
        assert self.path == "/photos/api/assets"
        if key == "rejected":
            return self.respond(200, {"status": "rejected", "id": "1"})
        fields = {p.get_param("name", header="content-disposition"): p for p in self.form.get_payload()}
        assert {"assetData", "deviceId", "deviceAssetId", "fileCreatedAt", "fileModifiedAt"} <= fields.keys()
        asset = fields["assetData"]
        data = asset.get_payload(decode=True)
        if asset.get_filename().endswith(".mp4"):
            assert data == b"\xaa" * 180000
        else:
            assert asset.get_filename().endswith(".png") and data.startswith(b"\x89PNG")
        Immich.uploads.append(asset.get_content_type())
        duplicate = key == "duplicate"
        self.respond(200 if duplicate else 201, {"id": "1", "status": "duplicate" if duplicate else "created"})

    def do_POST(self):
        header = "Content-Type: " + self.headers["Content-Type"] + "\r\n\r\n"
        self.form = BytesParser().parsebytes(header.encode() + self.rfile.read(int(self.headers["Content-Length"])))
        self.handle_request()

    do_GET = handle_request


with ThreadingHTTPServer(("127.0.0.1", 0), Immich) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run([sys.argv[1], f"http://127.0.0.1:{server.server_port}/photos"], check=True, timeout=30)
    server.shutdown()
    assert not Immich.redirected
    assert Immich.uploads == ["video/mp4", "video/mp4", "image/png", "image/png"]
