import os
import plistlib
import tempfile
import unittest

tmp = tempfile.TemporaryDirectory()
os.environ.update(PUBLIC_ORIGIN="https://ota.example.org", IPA_DIR=tmp.name)
import server


class Service(unittest.TestCase):
    def test_ota(self):
        client = server.app.test_client()
        query = "?name=A%26B&bundleid=org.test&version=1"
        local = "/plist/" + query + "&fetchurl="
        self.assertEqual(client.get(local + "https://example.org").status_code, 400)
        xml = client.get(local + "http://127.0.0.1:8765/app.ipa").data
        self.assertEqual(plistlib.loads(xml)["items"][0]["metadata"]["title"], "A&B")
        self.assertEqual(client.get("/plist/install?manifest=https://other.example").status_code, 400)
        body = b"PK\x03\x04test"
        def upload(data):
            return client.post("/plist/upload" + query, data=data, content_type="application/octet-stream")
        os.environ.pop("ALLOW_UPLOAD", None)
        self.assertEqual(upload(body).status_code, 403)
        os.environ["ALLOW_UPLOAD"] = "yes"
        self.assertEqual(upload(b"invalid").status_code, 400)
        manifest = upload(body).json["manifest"]
        self.assertIn(b"itms-services", client.get("/plist/install", query_string={"manifest": manifest}).data)
        with client.get(manifest) as response:
            ipa = plistlib.loads(response.data)["items"][0]["assets"][0]["url"]
        with client.get(ipa, headers={"Range": "bytes=4-"}) as response:
            self.assertEqual(response.status_code, 206)
            self.assertEqual(response.data, b"test")
        with client.get(ipa) as response:
            self.assertEqual(response.data, body)
        folder, = server.root.iterdir()
        os.utime(folder, (0, 0))
        self.assertEqual(client.get(ipa).status_code, 410)
        server.cleanup()
        self.assertFalse(folder.exists())

    def test_quota(self):
        os.environ["ALLOW_UPLOAD"] = "yes"
        old = server.quota
        server.quota = 3
        try:
            response = server.app.test_client().post(
                "/plist/upload?name=A&bundleid=org.test&version=1",
                data=b"PK\x03\x04test", content_type="application/octet-stream")
            self.assertEqual(response.status_code, 507)
        finally:
            server.quota = old
