import json
import unittest
import urllib.request
import fitz

BASE_URL = "http://localhost:8000/api/v1/pdf"


def _multipart_request(url: str, files: list[tuple[str, str, bytes, str]], fields: dict[str, str] | None = None):
    boundary = "----TestBoundary7MA4YWxkTrZu0gW"
    body = bytearray()
    for name, val in (fields or {}).items():
        body.extend(f"--{boundary}\r\n".encode())
        body.extend(f'Content-Disposition: form-data; name="{name}"\r\n\r\n{val}\r\n'.encode())
    for field_name, filename, data, content_type in files:
        body.extend(f"--{boundary}\r\n".encode())
        body.extend(
            f'Content-Disposition: form-data; name="{field_name}"; filename="{filename}"\r\n'
            f"Content-Type: {content_type}\r\n\r\n".encode()
        )
        body.extend(data)
        body.extend(b"\r\n")
    body.extend(f"--{boundary}--\r\n".encode())

    req = urllib.request.Request(
        url,
        data=bytes(body),
        headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=10) as resp:
        return resp.status, resp.read()


class TestPdfTools(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        doc = fitz.open()
        for i in range(1, 3):
            page = doc.new_page()
            page.insert_text((72, 72), f"Unit Test Page {i}")
        cls.pdf_bytes = doc.tobytes()
        doc.close()

        pix = fitz.Pixmap(fitz.csRGB, fitz.IRect(0, 0, 20, 20), 0)
        pix.set_rect(pix.irect, (0, 0, 255))
        cls.png_bytes = pix.tobytes("png")

    def test_info(self):
        status, data = _multipart_request(f"{BASE_URL}/info", [("file", "t.pdf", self.pdf_bytes, "application/pdf")])
        self.assertEqual(status, 200)
        payload = json.loads(data.decode())
        self.assertEqual(payload["page_count"], 2)

    def test_compress_merge_split(self):
        s1, _ = _multipart_request(f"{BASE_URL}/compress", [("file", "t.pdf", self.pdf_bytes, "application/pdf")])
        self.assertEqual(s1, 200)

        s2, merged = _multipart_request(
            f"{BASE_URL}/merge",
            [("files", "a.pdf", self.pdf_bytes, "application/pdf"), ("files", "b.pdf", self.pdf_bytes, "application/pdf")],
        )
        self.assertEqual(s2, 200)
        self.assertGreater(len(merged), len(self.pdf_bytes))

        s3, split_data = _multipart_request(
            f"{BASE_URL}/split",
            [("file", "t.pdf", self.pdf_bytes, "application/pdf")],
            {"pages": "2"},
        )
        self.assertEqual(s3, 200)
        self.assertGreater(len(split_data), 0)

    def test_edit_and_security(self):
        for ep, fields in [
            ("rotate", {"angle": "90"}),
            ("page-numbers", {}),
            ("remove-pages", {"pages": "1"}),
            ("watermark", {"text": "TEST"}),
            ("crop", {"margin": "15"}),
        ]:
            status, _ = _multipart_request(
                f"{BASE_URL}/{ep}",
                [("file", "t.pdf", self.pdf_bytes, "application/pdf")],
                fields,
            )
            self.assertEqual(status, 200, f"Failed on {ep}")

        s_prot, prot_bytes = _multipart_request(
            f"{BASE_URL}/protect",
            [("file", "t.pdf", self.pdf_bytes, "application/pdf")],
            {"password": "pw123"},
        )
        self.assertEqual(s_prot, 200)

        s_unlk, _ = _multipart_request(
            f"{BASE_URL}/unlock",
            [("file", "p.pdf", prot_bytes, "application/pdf")],
            {"password": "pw123"},
        )
        self.assertEqual(s_unlk, 200)

    def test_conversions_and_sign(self):
        for ep in ("to-images", "to-text", "to-markdown"):
            status, _ = _multipart_request(
                f"{BASE_URL}/{ep}",
                [("file", "t.pdf", self.pdf_bytes, "application/pdf")],
            )
            self.assertEqual(status, 200, f"Failed on {ep}")

        s_img, _ = _multipart_request(
            f"{BASE_URL}/from-images",
            [("files", "sig.png", self.png_bytes, "image/png")],
        )
        self.assertEqual(s_img, 200)

        s_sign, _ = _multipart_request(
            f"{BASE_URL}/sign-image",
            [("file", "t.pdf", self.pdf_bytes, "application/pdf"), ("image", "sig.png", self.png_bytes, "image/png")],
            {"page_number": "1"},
        )
        self.assertEqual(s_sign, 200)


if __name__ == "__main__":
    unittest.main()
