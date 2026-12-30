"""Private OTA service. Bind behind a trusted HTTPS reverse proxy."""
import os
import plistlib
import re
import secrets
import shutil
import time
from pathlib import Path
from urllib.parse import quote

from flask import Flask, Response, abort, jsonify, request, send_file

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = 2 * 1024**3
origin = os.environ["PUBLIC_ORIGIN"].rstrip("/")
if not re.fullmatch(r"https://[a-zA-Z0-9.-]+(:[0-9]{1,5})?", origin):
    raise ValueError("PUBLIC_ORIGIN must be an HTTPS origin")
root = Path(os.environ["IPA_DIR"]).resolve()
root.mkdir(mode=0o700, parents=True, exist_ok=True)
ttl = 1800
quota = int(os.environ.get("IPA_QUOTA_BYTES", 4 * 1024**3))


@app.after_request
def private(response):
    response.headers.update({"Cache-Control": "private, no-store",
                             "Referrer-Policy": "no-referrer",
                             "X-Content-Type-Options": "nosniff"})
    return response


def manifest(url):
    fields = [request.args.get(k, "") for k in ("bundleid", "name", "version")]
    if any(not v.strip() or len(v) > 512 or not v.isprintable() for v in fields):
        abort(400)
    identifier, title, version = fields
    item = {"assets": [{"kind": "software-package", "url": url}],
            "metadata": {"kind": "software", "bundle-identifier": identifier,
                         "bundle-version": version, "title": title}}
    return plistlib.dumps({"items": [item]})


@app.get("/plist/")
def local():
    url = request.args.get("fetchurl", "")
    match = re.fullmatch(r"http://127\.0\.0\.1:([0-9]{1,5})/app\.ipa", url)
    if not match or not 1 <= int(match[1]) <= 65535:
        abort(400)
    return Response(manifest(url), mimetype="application/xml")


@app.get("/plist/install")
def jump():
    url = request.args.get("manifest", "")
    if not url.startswith(origin + "/plist/"):
        abort(400)
    link = "itms-services://?action=download-manifest&amp;url=" + quote(url, safe="")
    return ('<!doctype html><meta charset=utf-8><meta name="viewport" content="width=device-width">'
            '<a id="go" href="' + link + '">点击安装应用</a>'
            '<script>location.href=document.getElementById("go").href</script>')


def cleanup():
    for folder in root.iterdir():
        if re.fullmatch("[0-9a-f]{48}", folder.name) and folder.is_dir():
            try:
                if time.time() - folder.stat().st_mtime > ttl:
                    shutil.rmtree(folder)
            except FileNotFoundError:
                pass


@app.post("/plist/upload")
def upload():
    if os.environ.get("ALLOW_UPLOAD") != "yes":
        abort(403)
    if request.mimetype != "application/octet-stream":
        abort(415)
    cleanup()
    stored = 0
    for package in root.glob("*/app.ipa"):
        try:
            stored += package.stat().st_size
        except FileNotFoundError:
            pass
    # Enforce the cap while streaming (chunked bodies included) and bound
    # total stored bytes so repeated uploads cannot fill the disk.
    limit = min(app.config["MAX_CONTENT_LENGTH"], quota - stored)
    if limit < 4:
        return jsonify(error="Storage quota exceeded"), 507
    token = secrets.token_hex(24)
    base = origin + "/plist/" + token + "/"
    xml = manifest(base + "app.ipa")
    folder = root / token
    folder.mkdir(mode=0o700)
    try:
        with (folder / "app.ipa").open("xb") as file:
            if request.stream.read(4) != b"PK\x03\x04":
                abort(400)
            file.write(b"PK\x03\x04")
            total = 4
            while chunk := request.stream.read(1024 * 1024):
                total += len(chunk)
                if total > limit:
                    abort(413)
                file.write(chunk)
        (folder / "manifest.plist").write_bytes(xml)
    except BaseException:
        shutil.rmtree(folder, ignore_errors=True)
        raise
    return jsonify(manifest=base + "manifest.plist")


@app.get("/plist/<token>/<name>")
def download(token, name):
    if not re.fullmatch("[0-9a-f]{48}", token) or name not in ("app.ipa", "manifest.plist"):
        abort(404)
    folder = root / token
    try:
        if time.time() - folder.stat().st_mtime > ttl:
            shutil.rmtree(folder, ignore_errors=True)
            abort(410)
        return send_file(folder / name, conditional=True,
                         mimetype="application/xml" if name.endswith("plist") else "application/octet-stream")
    except FileNotFoundError:
        abort(404)


if __name__ == "__main__":
    cleanup()
