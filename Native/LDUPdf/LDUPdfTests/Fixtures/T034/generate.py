#!/usr/bin/env python3
"""Author-owned deterministic classic-xref PDFs and a PNG, no native tooling.
Run from this lane only. Not an acceptance test or PDF serializer in the product.
"""
from pathlib import Path
import hashlib
import json
import struct
import zlib

ROOT = Path(__file__).resolve().parent
RED = bytes([255, 0, 0] * 4)
BLUE = bytes([0, 0, 255] * 4)


def stream(data, extra=b""):
    return b"<< " + extra + b" /Length " + str(len(data)).encode() + b" >>\nstream\n" + data + b"\nendstream"


def pdf(*, rotated=False, moved=False, other_loss=False, page2_loss=False):
    crop = b"/CropBox [10 10 190 190] /Rotate 90" if rotated else b"/CropBox [0 0 200 200] /Rotate 0"
    first = b"q 40 0 0 20 20 " + (b"90" if moved else b"30") + b" cm /Shared Do Q "
    second = b"q 40 0 0 20 80 30 cm /" + (b"Loss" if other_loss else b"Shared") + b" Do Q"
    resource = b"/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8"
    objects = [b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] " + crop + b" /Resources << /XObject << /Shared 7 0 R" + (b" /Loss 9 0 R" if other_loss else b"") + b" >> >> /Contents 5 0 R >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /XObject << /Shared " + (b"9" if page2_loss else b"7") + b" 0 R >> >> /Contents 6 0 R >>",
        stream(first + second), stream(b"q 40 0 0 20 80 30 cm /Shared Do Q"), stream(RED, resource),
        b"<< /Title (T034 synthetic resource canary) >>"]
    if other_loss or page2_loss:
        objects.append(stream(BLUE, resource))
    result = bytearray(b"%PDF-1.7\n")
    offsets = [0]
    for i, obj in enumerate(objects, 1):
        offsets.append(len(result))
        result.extend(str(i).encode() + b" 0 obj\n" + obj + b"\nendobj\n")
    xref = len(result)
    result.extend(f"xref\n0 {len(offsets)}\n0000000000 65535 f \n".encode())
    for offset in offsets[1:]:
        result.extend(f"{offset:010d} 00000 n \n".encode())
    result.extend(f"trailer\n<< /Size {len(offsets)} /Root 1 0 R /Info 8 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode())
    return bytes(result)


def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)


def main():
    resources = {
        "shared-occurrences.pdf": pdf(),
        "rotated-cropped-page.pdf": pdf(rotated=True),
        "move-control.pdf": pdf(moved=True),
        "move-paired-page2-loss.pdf": pdf(moved=True, page2_loss=True),
        "move-paired-occurrence-loss.pdf": pdf(moved=True, other_loss=True),
        # Top row blue/red, bottom row yellow/white. Distinguishes row orientation.
        "quadrants.png": b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, 2, 0, 0, 0)) +
            chunk(b"IDAT", zlib.compress(bytes([0, 0, 0, 255, 255, 0, 0, 0, 255, 255, 0, 255, 255, 255]))) + chunk(b"IEND", b""),
    }
    manifest = {"schemaVersion": 1, "classification": "synthetic authoring fixtures, native inspection UNRUN", "files": {}}
    for name, data in resources.items():
        (ROOT / name).write_bytes(data)
        manifest["files"][name] = {"sha256": hashlib.sha256(data).hexdigest(), "byteCount": len(data)}
    manifest["expectations"] = {
        "pageCount": 2, "sourceImagePixels": [2, 2], "sourcePixelFormat": "DeviceRGB8 red",
        "sourceSharedOccurrences": "two on page 1 and one on page 2, all object 7",
        "chosenSourceMatrix": [40, 0, 0, 20, 20, 30], "chosenMoveMatrix": [40, 0, 0, 20, 20, 90],
        "canarySourceMatrix": [40, 0, 0, 20, 80, 30],
        "pairedLoss": "chosen moved red occurrence unchanged; only unselected same-page occurrence or page 2 becomes blue",
        "crop": "intrinsic [0.5,0,0.5,1] mapped through source matrix before page rotation",
    }
    (ROOT / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")


if __name__ == "__main__":
    main()
