"""Exercise the real NSURLSession transport against a loopback-only fixture."""
from email.parser import BytesParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import subprocess
import sys
import threading
import time


class Immich(BaseHTTPRequestHandler):
    redirected = False
    uploads = []
    added = []
    created = []
    album_id = "aabbccdd-0000-4000-a000-000000000000"

    def log_message(self, *args):
        pass

    def respond(self, code, value):
        self.send_response(code)
        if code == 307:
            self.send_header("Location", "/unexpected")
        self.end_headers()
        self.wfile.write(json.dumps(value).encode() if value is not None else b"<html>Sign in</html>")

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
        if self.path == "/photos/api/api-keys/me":
            assert self.command == "GET"
            required = ["asset.upload", "album.read", "albumAsset.create"]
            permissions = {"uploadonly": ["asset.upload"], "all": ["all"], "readonly": ["asset.read"],
                           "noadd": required[:2], "existing": required, "nocreate": required}
            return self.respond(200, {"permissions": permissions.get(key, required + ["album.create"])})
        if self.path == "/photos/api/albums":
            private = {"albumName": "Apollo", "id": self.album_id, "shared": False, "hasSharedLink": False}
            if self.command == "GET":
                if key == "concurrent":
                    time.sleep(0.1)  # Hold the first lookup open for the second save.
                albums = [dict(private, id="wrong", shared=True), dict(private, id="wrong", hasSharedLink=True),
                          dict(private, id="wrong", albumName="Apollo Test")]
                if key not in ("fresh", "nocreate", "concurrent"):
                    albums.append(private)
                return self.respond(200, albums)
            assert self.command == "POST" and self.payload == {"albumName": "Apollo"}
            Immich.created.append(key)
            return self.respond(201, private)
        if self.command == "PUT":
            assert self.path == f"/photos/api/albums/{self.album_id}/assets"
            assert self.payload == {"ids": ["asset-" + key]}
            Immich.added.append(key)
            result = {"id": "asset-" + key, "success": True}
            if key in ("already", "failed"):
                result.update(success=False, error="duplicate" if key == "already" else "no_permission")
            if key == "mismatch":
                result["id"] = "other"
            return self.respond(200, [result])
        assert self.command == "POST" and self.path == "/photos/api/assets"
        if key == "rejected":
            return self.respond(200, {"status": "rejected", "id": "1"})
        fields = {p.get_param("name", header="content-disposition"): p for p in self.form.get_payload()}
        assert {"assetData", "deviceId", "deviceAssetId", "fileCreatedAt", "fileModifiedAt"} <= fields.keys()
        asset = fields["assetData"]
        data = asset.get_payload(decode=True)
        if asset.get_filename().endswith((".mp4", ".mov")):
            assert data == b"\xaa" * 180000
        elif asset.get_filename().endswith(".gif"):
            assert data.startswith(b"GIF89a")
        else:
            assert asset.get_filename().endswith(".png") and data.startswith(b"\x89PNG")
        Immich.uploads.append(asset.get_content_type())
        duplicate = key in ("duplicate", "already")
        self.respond(200 if duplicate else 201, {"id": "asset-" + key, "status": "duplicate" if duplicate else "created"})

    def do_POST(self):
        header = "Content-Type: " + self.headers["Content-Type"] + "\r\n\r\n"
        data = self.rfile.read(int(self.headers["Content-Length"]))
        if self.headers["Content-Type"] == "application/json":
            self.payload = json.loads(data)
        else:
            self.form = BytesParser().parsebytes(header.encode() + data)
        self.handle_request()

    do_GET = handle_request
    do_PUT = do_POST


with ThreadingHTTPServer(("127.0.0.1", 0), Immich) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run([sys.argv[1], f"http://127.0.0.1:{server.server_port}/photos"], check=True, timeout=30)
    server.shutdown()
    assert not Immich.redirected
    assert Immich.created == ["fresh", "concurrent"], Immich.created
    assert Immich.added == ["upload", "duplicate", "already", "existing", "fresh", "failed", "mismatch",
                            "upload", "upload", "upload", "upload", "concurrent", "concurrent"], Immich.added
    assert Immich.uploads == ["video/mp4"] * 7 + ["image/png"] * 2 + ["image/gif", "video/quicktime"] + ["image/png"] * 2, Immich.uploads
