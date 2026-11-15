#!/usr/bin/env python3
"""Unshipped, closed T038 IMAGE forensic consumer. SOURCE AUTHORING: UNRUN.

Parent only, after author exit:
 .hermes/qa-tools/bin/python -I Tests/Tools/verify-image-roundtrip.py \
   --manifest Documentation/Evidence/T038/image-family-native-attachments/manifest.json \
   --output Documentation/Evidence/T038/image-family-forensics-r1

No application imports or candidate adoption. The sole runpy load is the existing
pinned verify-output.py, solely for check_toolchain(), before consumer imports.
pypdf 7.0.1 strict graph/stored _data + decoded streams, Pillow and Poppler are
independent of PDFium/PDFKit/in-worker qpdf. References clone OWNED SOURCE only.
No receipt phase is a native XCTest outcome. AllQ2Accepted is always false.
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import io
import json
import math
import os
from pathlib import Path
import re
import resource
import runpy
import subprocess
import sys
import tempfile
import warnings

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
EVIDENCE = ROOT / "Documentation/Evidence/T038"
CAP = 2 * 1024 * 1024
MANIFEST_SHA = "5292aa5a9678fb9f607452a1ab10d83d0f07d711e220659072ff190fe8fcd6d7"
PINS = {
    "Native/LDUPdf/LDUPdfTests/Fixtures/T038/T038ImageRoundTripFixture.swift": "42fc6bf422f5b11f0701b94e87f6cc48c6e5db87caa500c6a2038f3cf8d0177b",
    "Native/LDUPdf/LDUPdfTests/Integration/EditingImageRoundTripTests.swift": "5295174bba27689a041c8c41408247572c69352d93f151fb5bf0ad468be7779d",
    "Tests/Tools/verify-output.py": "2e81171357df060d34887e879e62997dde760755b4e1b89cd59f6b4bb2338476",
    "Tests/Tools/toolchain-lock.json": "fe8bfed642f14dd14f29c6e8b68cbd000a49a0ed17de7493f929d186c2909566",
    "Tests/Tools/verify-editing-roundtrip.py": "fc260b2bce57fa970d9b4d19ff0e975532b51974c996083faeffdcfd20341b33",
}
SOURCE_SHA = "41cd3b5abeece81b9622ae47181a07303062a4ef4908e7d0c73a8f92a43ade4c"
ROTATED_SHA = "81bc418a2cecd229d7efb3c1f0304afd6b0cc60e1616c2fc52638736b702daad"
JPEG_SHA = "4447e1cdb4303dd60788134c0a1960f98b995be55317ab04b2033aeb8d77fcd6"
METHODS = {
    "add": "testQ2ImageAddPNGPublishesReopens",
    "replace": "testQ2ImageReplaceSharedOccurrencePublishesReopens",
    "crop": "testQ2ImageIntrinsicCropPublishesReopens",
    "crop-rotated": "testQ2ImageIntrinsicCropRotatedNonzeroCropPagePublishesReopens",
    "rotate-90": "testQ2ImageRotate90PublishesReopens",
    "rotate-180": "testQ2ImageRotate180PublishesReopens",
    "rotate-270": "testQ2ImageRotate270PublishesReopens",
    "move": "testQ2ImageMovePublishesReopens",
    "remove": "testQ2ImageRemoveSharedOccurrencePublishesReopens",
    "extract-png": "testQ2ImageExtractActualPNGPreservesCanonicalAndReopensPDF",
    "extract-jpeg": "testQ2ImageExtractOriginalDCTJPEGPreservesCanonicalAndReopensPDF",
}
PRIVATE_CONTROL = "testQ2ImageSelectedStreamPrivateKeyRefusesWithoutCommitOrSourceChange"
PIXEL_CONTROL = "testQ2ImageDisplayRasterEnlargementMatchesLiteralSourcePixels"
IDENTITY = [1, 0, 0, 1, 0, 0]
OLD = [40, 0, 0, 20, 20, 30]
OTHER = [40, 0, 0, 20, 80, 30]
MATRICES = {"add": [40, 0, 0, 20, 140, 30], "move": [40, 0, 0, 20, 20, 90],
            "rotate-90": [0, 40, -20, 0, 50, 20], "rotate-180": [-40, 0, 0, -20, 60, 50],
            "rotate-270": [0, -40, 20, 0, 30, 60]}
SOURCE_RGB = bytes([255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 0])
SELECTED_RGB = bytes([0, 0, 255, 255, 0, 0, 255, 255, 0, 255, 255, 255])
UNUSED_RGB = bytes([17, 31, 47] * 4)
LIMITS = [
    "Closed eleven-variant IMAGE profile only; seven base IDs; never closes T038/US2/Q2.",
    "Native XCTest pass, signed worker, permissions/TCC/UI, cancellation/deadline are not certified by this consumer.",
    "Receipts are observations; neither assertion-body phase nor an exposed extraction receipt is native PASS.",
    "pypdf 7.0.1 StreamObject._data is an explicitly pinned internal read of stored stream bytes; get_data is separately recorded.",
    "Semantic numbers/strings/filter dictionaries and retained encoded payloads are checked; lexical number spelling, xref offsets, Length spelling and arbitrary unreachable objects are not certified.",
    "Within-document reference association is checked globally; absolute object numbers across documents are not compared.",
    "No secure erasure, arbitrary image/color-space/JPEG/ICC profile, general PDF validity or whole-platform fidelity claim.",
    "Crop owns selected Form/image encoding; full decoded selected RGB, literal clip/transform and original named shared/unused encoded resources remain required.",
    "Exact full RGB all-page 72/144 DPI media and display/crop-box render mismatch is FAIL; no tolerance, masks or policy waiver.",
]


class ProfileError(ValueError):
    pass


def need(condition, code):
    if not condition:
        raise ProfileError(code)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def owned(path, exists=True):
    path = Path(path).absolute()
    need(".." not in path.parts, "PATH_TRAVERSAL")
    for part in [path, *path.parents]:
        need(not part.is_symlink(), "SYMLINK_REFUSED")
    result = path.resolve(strict=exists)
    need(result.is_relative_to(EVIDENCE.resolve()) and result != EVIDENCE.resolve(), "OWNED_PATH_REQUIRED")
    return result


def read(path):
    path = owned(path)
    need(path.is_file() and 0 < path.stat().st_size <= CAP, "INPUT_SIZE")
    data = path.read_bytes()
    need(0 < len(data) <= CAP, "INPUT_SIZE")
    return data


def json_bytes(data):
    def pairs(items):
        result = {}
        for key, value in items:
            need(key not in result, "DUPLICATE_JSON_KEY")
            result[key] = value
        return result
    return json.loads(data, object_pairs_hook=pairs,
                      parse_constant=lambda x: (_ for _ in ()).throw(ProfileError("NONFINITE_JSON")))


def roles(v):
    result = {"source.pdf", "published.pdf", "receipt.json"}
    if not v.startswith("extract-"):
        result.add("committed.pdf")
    if v in ("add", "replace"):
        result.add("selected-resource.png")
    if v == "extract-png":
        result.add("extracted.png")
    if v == "extract-jpeg":
        result.update({"source-resource.jpg", "extracted.jpg"})
    return result


def method(v):
    return "EditingImageRoundTripTests/" + METHODS[v] + "()"


def load_manifest(path):
    path = owned(path)
    data = read(path)
    need(sha(data) == MANIFEST_SHA, "EXACT_NATIVE_EXPORT_MANIFEST_SHA")
    manifest = json_bytes(data)
    need(isinstance(manifest, list) and 12 <= len(manifest) <= 13, "MANIFEST_RECORD_COUNT")
    cases, controls, filenames, methods = {}, [], set(), set()
    uuid = r"[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}"
    for record in manifest:
        tid = record["testIdentifier"]
        need(tid not in methods, "DUPLICATE_NATIVE_METHOD")
        methods.add(tid)
        name = tid.removeprefix("EditingImageRoundTripTests/").removesuffix("()")
        need(record["testIdentifierURL"] == "test://com.apple.xcode/LDUPdf/LDUPdfTests/EditingImageRoundTripTests/" + name,
             "NATIVE_METHOD_URL")
        variants = [v for v in METHODS if method(v) == tid]
        attachments = record["attachments"]
        if not variants:
            need(name in (PRIVATE_CONTROL, PIXEL_CONTROL), "UNKNOWN_CONTROL")
            need(tid == "EditingImageRoundTripTests/" + name + "()", "CONTROL_METHOD")
            need(len(attachments) == (1 if name == PRIVATE_CONTROL else 0), "CONTROL_ATTACHMENTS")
            for item in attachments:
                need(re.fullmatch(r"T038-image-selected-private-refusal_\d+_" + uuid + r"\.txt", item["suggestedHumanReadableName"]), "CONTROL_NAME")
                need(re.fullmatch(uuid + r"\.txt", item["exportedFileName"]), "CONTROL_EXPORT_NAME")
                need(item["exportedFileName"] not in filenames and item["isAssociatedWithFailure"] is False, "CONTROL_DUPLICATE_OR_FAILURE")
                filenames.add(item["exportedFileName"])
                payload = read(path.parent / item["exportedFileName"])
                need(payload.decode() == "Actual refusal: unsupportedContent; source/canonical/history and owned files unchanged", "CONTROL_BODY")
            controls.append(dict(method=tid, attachments=len(attachments), nativeOutcome="consult XCTest; not inferred"))
            continue
        v = variants[0]
        need(v not in cases and len(attachments) == len(roles(v)), "VARIANT_DUPLICATE_OR_ROLE_COUNT")
        files, inventory = {}, []
        for item in attachments:
            match = re.fullmatch(r"T038-image-" + re.escape(v) + r"-(.+)_\d+_" + uuid + r"\.(pdf|png|jpg|json)", item["suggestedHumanReadableName"])
            need(match is not None, "ATTACHMENT_LOGICAL_NAME")
            role = match[1] + "." + match[2]
            need(role in roles(v) and role not in files, "UNEXPECTED_OR_DUPLICATE_ROLE")
            ext = "jpeg" if match[2] == "jpg" else match[2]
            filename = item["exportedFileName"]
            need(re.fullmatch(uuid + r"\." + ext, filename) is not None and filename not in filenames, "EXPORT_NAME_OR_DUPLICATE")
            need(item["isAssociatedWithFailure"] is False, "FAILURE_ATTACHMENT")
            filenames.add(filename)
            artifact = owned(path.parent / filename)
            content = read(artifact)
            files[role] = artifact
            inventory.append(dict(role=role, logicalName="T038-image-" + v + "-" + role,
                                  exportedFileName=filename, sha256=sha(content), byteCount=len(content)))
        need(set(files) == roles(v), "COMPLETE_ROLE_SET")
        receipt = json_bytes(read(files["receipt.json"]))
        expected = {x["role"]: x for x in inventory if x["role"] != "receipt.json"}
        observed = receipt["artifacts"]
        need(len(observed) == len(expected) and len({x["role"] for x in observed}) == len(expected), "RECEIPT_ARTIFACT_COUNT")
        for item in observed:
            need(item["role"] in expected, "RECEIPT_UNKNOWN_ROLE")
            exp = expected[item["role"]]
            need(item == dict(role=exp["role"], filename=exp["logicalName"], sha256=exp["sha256"], byteCount=exp["byteCount"]), "RECEIPT_ACTUAL_BYTES")
        need(receipt["schemaVersion"] == 1 and receipt["caseID"] == "Q2-IMG-" + v.split("-")[0].upper()
             and receipt["variantID"] == receipt["caseID"] + "/" + v
             and receipt["nativeTestIdentifier"] == "LDUPdfTests/" + tid, "RECEIPT_VARIANT_BINDING")
        need(receipt["phase"] == "assertion-body-reached-end; consult XCTest result" and receipt["allQ2Accepted"] is False, "RECEIPT_COMPLETE_OBSERVATIONS")
        cases[v] = dict(files=files, receipt=receipt, inventory=inventory)
    need(set(cases) == set(METHODS), "ELEVEN_EXACT_VARIANTS_REQUIRED")
    need(any(PRIVATE_CONTROL in x["method"] for x in controls), "PRIVATE_CONTROL_REQUIRED")
    if not any(PIXEL_CONTROL in x["method"] for x in controls):
        controls.append(dict(method="EditingImageRoundTripTests/" + PIXEL_CONTROL + "()", attachments=0,
                             exportRecord="absent, zero attachments", nativeOutcome="consult XCTest; not inferred"))
    return cases, controls


class Checks:
    def __init__(self):
        self.rows = []

    def add(self, name, value, detail=None):
        need(not any(x["predicate"] == name for x in self.rows), "DUPLICATE_PREDICATE")
        self.rows.append(dict(predicate=name, passed=bool(value), detail=detail))

    def passed(self, name=None):
        rows = self.rows if name is None else [x for x in self.rows if x["predicate"] == name]
        return bool(rows) and all(x["passed"] for x in rows)


def raw(obj, key):
    return obj.raw_get(key) if key in obj else None


def deref(obj):
    return obj.get_object() if hasattr(obj, "get_object") else obj


def refkey(obj):
    from pypdf.generic import IndirectObject
    need(isinstance(obj, IndirectObject), "INDIRECT_RESOURCE_REQUIRED")
    return (obj.idnum, obj.generation)


class Graph:
    """One traversal across all supplied roots retains cross-root alias identity."""
    def __init__(self, pdf):
        self.pages = {refkey(p.indirect_reference): i for i, p in enumerate(pdf.pages)}
        self.seen, self.active, self.ids = {}, set(), []
        self.nodes, self.bytes = 0, 0

    def freeze(self, value, path="$", depth=0):
        from pypdf.generic import (IndirectObject, StreamObject, DictionaryObject, ArrayObject,
                                   TextStringObject, ByteStringObject, NameObject, BooleanObject, NullObject)
        self.nodes += 1
        need(self.nodes <= 12000 and depth <= 24, "GRAPH_LOAD_LIMIT")
        if isinstance(value, IndirectObject):
            key = refkey(value)
            self.ids.append(dict(path=path, objectNumber=key[0], generation=key[1]))
            if key in self.pages:
                return ["page", self.pages[key]]
            need(key not in self.active, "GRAPH_CYCLE")
            if key in self.seen:
                return ["alias", self.seen[key]]
            self.seen[key] = path
            self.active.add(key)
            result = ["indirect", self.freeze(value.get_object(), path, depth + 1)]
            self.active.remove(key)
            return result
        if isinstance(value, StreamObject):
            encoded = value._data  # pypdf 7.0.1, deliberately NOT get_data().
            need(isinstance(encoded, bytes) and len(encoded) <= CAP, "ENCODED_STREAM_BOUND")
            decoded = value.get_data()
            need(isinstance(decoded, bytes) and len(decoded) <= CAP, "DECODED_STREAM_BOUND")
            self.bytes += len(encoded) + len(decoded)
            need(self.bytes <= 8 * CAP, "GRAPH_PAYLOAD_BOUND")
            return ["stream", self.freeze(dict(value), path + "/dict", depth + 1),
                    dict(encodedSHA256=sha(encoded), encodedCount=len(encoded),
                         decodedSHA256=sha(decoded), decodedCount=len(decoded))]
        if isinstance(value, (DictionaryObject, dict)):
            need(len(value) <= 128, "GRAPH_DICTIONARY_BOUND")
            return ["dict", [[str(k), self.freeze(v, path + "/" + str(k), depth + 1)]
                             for k, v in sorted(value.items(), key=lambda x: str(x[0]))]]
        if isinstance(value, (ArrayObject, list, tuple)):
            need(len(value) <= 512, "GRAPH_ARRAY_BOUND")
            return ["array", [self.freeze(v, path + "/" + str(i), depth + 1) for i, v in enumerate(value)]]
        if isinstance(value, (TextStringObject, ByteStringObject)):
            return ["string", value.original_bytes.hex()]
        if isinstance(value, NameObject):
            return ["name", str(value)]
        if isinstance(value, BooleanObject):
            return ["bool", value.value]
        if isinstance(value, NullObject) or value is None:
            return ["null"]
        if isinstance(value, (int, float)):
            need(math.isfinite(float(value)), "GRAPH_NONFINITE")
            return ["number", float(value)]
        raise ProfileError("GRAPH_UNSUPPORTED_TYPE")


def frozen(pdf, value):
    graph = Graph(pdf)
    return graph.freeze(value), graph.ids


def pdf_reader(path):
    from pypdf import PdfReader
    data = read(path)
    need(data.startswith(b"%PDF-1.") and data.rstrip().endswith(b"%%EOF"), "PDF_MAGIC_EOF")
    # Bound xref/object counts before walking any reachable stream. Sources are
    # hash-pinned; candidates and QA mutants must remain this tiny closed profile.
    need(len(re.findall(rb"\b\d+\s+\d+\s+obj\b", data)) <= 128, "PDF_OBJECT_BOUND")
    with warnings.catch_warnings():
        warnings.simplefilter("error")
        pdf = PdfReader(io.BytesIO(data), strict=True)
        need(not pdf.is_encrypted and "/Encrypt" not in pdf.trailer, "UNENCRYPTED_OWNER_PROFILE")
        need(0 < int(pdf.trailer["/Size"]) <= 128 and len(pdf.pages) == 2, "PDF_PAGE_XREF_BOUND")
        need(sum(len(v) for v in pdf.xref.values()) <= 128 and len(pdf.xref_objStm) <= 128, "XREF_LOAD_BOUND")
        # Traverse all reachable content/resources NOW, before consumers/negatives.
        roots = {"info": raw(pdf.trailer, "/Info"), "catalog": {k: v for k, v in pdf.trailer["/Root"].items() if k != "/Pages"},
                 "pages": [{k: v for k, v in p.items() if k != "/Parent"} for p in pdf.pages]}
        frozen(pdf, roots)
        return pdf


def mul(a, b):
    return [a[0]*b[0]+a[2]*b[1], a[1]*b[0]+a[3]*b[1], a[0]*b[2]+a[2]*b[3],
            a[1]*b[2]+a[3]*b[3], a[0]*b[4]+a[2]*b[5]+a[4], a[1]*b[4]+a[3]*b[5]+a[5]]


def close(a, b):
    return len(a) == len(b) and all(math.isfinite(float(x)) and abs(float(x)-float(y)) <= 1e-6 for x, y in zip(a, b))


def rect(matrix, box):
    x, y, w, h = box
    points = [(matrix[0]*u+matrix[2]*v+matrix[4], matrix[1]*u+matrix[3]*v+matrix[5])
              for u, v in [(x, y), (x+w, y), (x+w, y+h), (x, y+h)]]
    xs, ys = [p[0] for p in points], [p[1] for p in points]
    need(all(abs(u-min(xs)) <= 1e-6 or abs(u-max(xs)) <= 1e-6 for u in xs)
         and all(abs(v-min(ys)) <= 1e-6 or abs(v-max(ys)) <= 1e-6 for v in ys), "AXIS_ALIGNED_PROFILE")
    return [min(xs), min(ys), max(xs), max(ys)]


def intersect(a, b):
    if a is None:
        return b
    return [max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])]


def image_rgb(image):
    need(image.get("/Subtype") == "/Image" and image.get("/Width") == image.get("/Height") == 2
         and image.get("/BitsPerComponent") == 8 and image.get("/ColorSpace") == "/DeviceRGB", "IMAGE_RGB_PROFILE")
    need(set(image).issubset({"/Type", "/Subtype", "/Width", "/Height", "/BitsPerComponent", "/ColorSpace",
                                "/Interpolate", "/Length", "/Filter", "/DecodeParms"}), "IMAGE_DICTIONARY_PROFILE")
    need(image.get("/Type") == "/XObject" and ("/Interpolate" not in image or image["/Interpolate"].value is False), "IMAGE_INTERPOLATION_PROFILE")
    if image.get("/Filter") == "/DCTDecode":
        from PIL import Image
        with Image.open(io.BytesIO(image._data)) as im:
            need(im.format == "JPEG" and im.size == (2, 2), "DCT_DECODE_PROFILE")
            return im.convert("RGB").tobytes()
    need(image.get("/Filter") in (None, "/FlateDecode"), "IMAGE_FILTER_PROFILE")
    decoded = image.get_data()
    need(len(decoded) == 12, "IMAGE_DECODED_LENGTH")
    return decoded


def parse_paint(pdf, page_index):
    """Finite graphics grammar, including the actually emitted crop Form.

    No unknown operator is normalized away. gs is admitted only for exact opaque
    Normal blending. All extra resource names must be consumed by parsed paint.
    Matrix numeric spelling is semantic; pixels remain exact.
    """
    from pypdf.generic import ContentStream
    page = pdf.pages[page_index]
    images, paths, uses, forms = [], [], [], []
    budget = [0]

    def walk(stream, resources, initial, depth, ancestors, location):
        need(depth <= 4, "FORM_DEPTH")
        state = copy.deepcopy(initial)
        stack, path, pending_clip = [], None, False
        ops = ContentStream(stream, pdf).operations
        budget[0] += len(ops)
        need(budget[0] <= 2000, "OPERATOR_BOUND")
        for operands, operator in ops:
            op = operator.decode("ascii")
            def nums(n):
                need(len(operands) == n and all(isinstance(v, (int, float)) and math.isfinite(float(v)) and abs(float(v)) <= 1000 for v in operands), "OPERATOR_OPERAND")
                return [float(v) for v in operands]
            if op == "q":
                need(not operands and len(stack) < 32 and path is None, "GRAPHICS_STATE")
                stack.append(copy.deepcopy(state))
            elif op == "Q":
                need(not operands and stack and path is None and not pending_clip, "GRAPHICS_STATE")
                state = stack.pop()
            elif op == "cm":
                state["matrix"] = mul(state["matrix"], nums(6))
            elif op in ("rg", "RG"):
                values = nums(3)
                need(all(0 <= x <= 1 for x in values), "COLOR_PROFILE")
                state["fill" if op == "rg" else "stroke"] = values
            elif op in ("w", "J", "j"):
                need(nums(1) == ([1] if op == "w" else [0]), "DEFAULT_LINE_STATE")
            elif op == "gs":
                need(len(operands) == 1, "GS_OPERAND")
                name = str(operands[0])
                gs = resources["/ExtGState"]
                item = deref(gs[name])
                need(set(item) == {"/BM", "/CA", "/ca"} and item["/BM"] == "/Normal"
                     and item["/CA"] == item["/ca"] == 1, "OPAQUE_NORMAL_GSTATE")
                uses.append((location, "gs", name))
            elif op == "re":
                need(path is None, "ONE_RECT_PATH")
                path = rect(state["matrix"], nums(4))
            elif op in ("W", "W*"):
                need(not operands and path is not None and not pending_clip, "CLIP_PATH")
                pending_clip = True
            elif op == "n":
                need(not operands and path is not None and pending_clip, "CLIP_END")
                state["clip"] = intersect(state["clip"], path)
                path, pending_clip = None, False
            elif op == "f":
                need(not operands and path is not None and not pending_clip, "PAINT_PATH")
                paths.append(dict(box=path, color=state["fill"], clip=state["clip"]))
                path = None
            elif op == "Do":
                need(len(operands) == 1 and path is None, "DO_OPERAND")
                name = str(operands[0])
                refs = resources["/XObject"]
                reference = raw(refs, name)
                key = refkey(reference)
                item = deref(reference)
                uses.append((location, "Do", name))
                lineage = ancestors + [dict(location=location, name=name, reference=list(key))]
                if item.get("/Subtype") == "/Image":
                    payload = image_rgb(item)
                    bounds = rect(state["matrix"], [0, 0, 1, 1])
                    images.append(dict(matrix=state["matrix"], paintBox=intersect(state["clip"], bounds),
                                       rgbSHA256=sha(payload), reference=list(key), lineage=lineage))
                else:
                    need(item.get("/Subtype") == "/Form" and key not in [tuple(x["reference"]) for x in ancestors], "FORM_PROFILE_OR_CYCLE")
                    need(set(item).issubset({"/Type", "/Subtype", "/FormType", "/BBox", "/Matrix", "/Resources", "/Filter", "/Length", "/DecodeParms"})
                         and item.get("/Type") == "/XObject" and item.get("/FormType", 1) == 1, "FORM_DICTIONARY")
                    need(close(item["/BBox"], [0, 0, 1, 1]) and close(item.get("/Matrix", IDENTITY), IDENTITY), "FORM_UNIT_GEOMETRY")
                    forms.append(dict(reference=list(key), location=location + "/" + name))
                    nested = copy.deepcopy(state)
                    nested["clip"] = intersect(state["clip"], rect(state["matrix"], [0, 0, 1, 1]))
                    walk(item, item["/Resources"], nested, depth + 1, lineage, location + "/" + name)
                    check_resources(item["/Resources"], location + "/" + name, set())
            else:
                raise ProfileError("UNSUPPORTED_OPERATOR:" + op)
        need(not stack and path is None and not pending_clip, "UNBALANCED_GRAPHICS")

    def check_resources(resources, location, retained):
        need(set(resources).issubset({"/XObject", "/ExtGState"}) and "/XObject" in resources, "RESOURCE_CATEGORY_PROFILE")
        if "/ExtGState" in resources:
            need(set(resources["/ExtGState"]) == {"/FXE1"}
                 and uses.count((location, "gs", "/FXE1")) == 1, "EXACT_GENERATED_GSTATE_BINDING")
        for category, kind in [("/XObject", "Do"), ("/ExtGState", "gs")]:
            dictionary = resources.get(category, {})
            need(len(dictionary) <= 8, "RESOURCE_COUNT_BOUND")
            for name in dictionary:
                need(name in retained or (location, kind, str(name)) in uses, "UNEXPLAINED_RESOURCE_BINDING")

    walk(raw(page, "/Contents"), page["/Resources"], dict(matrix=IDENTITY, fill=[0, 0, 0], stroke=[0, 0, 0], clip=None), 0, [], "page" + str(page_index))
    check_resources(page["/Resources"], "page" + str(page_index), {"/Shared", "/Unused"})
    return dict(images=images, paths=paths, forms=forms,
                uses=[dict(location=a, kind=b, name=c) for a, b, c in uses])


def expected_images(v, source=False):
    mats = [OLD, OTHER] if source or v.startswith("extract-") else (
        [OLD, OTHER, MATRICES["add"]] if v == "add" else [OTHER] if v == "remove" else [MATRICES.get(v, OLD), OTHER])
    result = []
    for i, matrix in enumerate(mats):
        selected = not source and (v == "replace" and i == 0 or v == "add" and i == 2)
        crop = not source and v.startswith("crop") and i == 0
        result.append(dict(matrix=matrix, paintBox=rect(matrix, [0.5, 0, 0.5, 1] if crop else [0, 0, 1, 1]),
                           rgbSHA256=sha(SELECTED_RGB if selected else SOURCE_RGB)))
    return result


def source_validate(pdf, path, v):
    expected_sha = JPEG_SHA if v == "extract-jpeg" else ROTATED_SHA if v == "crop-rotated" else SOURCE_SHA
    need(sha(read(path)) == expected_sha, "CLOSED_SOURCE_SHA")
    need(set(pdf.trailer) == {"/Size", "/Root", "/Info"}, "SOURCE_TRAILER_PROFILE")
    need(set(pdf.trailer["/Root"]) == {"/Type", "/Pages"}, "SOURCE_CATALOG_PROFILE")
    info = pdf.trailer["/Info"]
    need(set(info) == {"/Title", "/Author"} and info["/Title"] == "T038 image literal canary"
         and info["/Author"] == "T038 retained author", "SOURCE_INFO_PROFILE")
    refs = []
    for i, page in enumerate(pdf.pages):
        keys = {"/Type", "/Parent", "/MediaBox", "/Resources", "/Contents"}
        if i == 0:
            keys.update({"/CropBox", "/Rotate"})
        need(set(page) == keys and list(page["/MediaBox"]) == [0, 0, 200, 200], "SOURCE_PAGE_PROFILE")
        if i == 0:
            need(list(page["/CropBox"]) == ([10, 10, 190, 190] if v == "crop-rotated" else [0, 0, 200, 200])
                 and page["/Rotate"] == (90 if v == "crop-rotated" else 0), "SOURCE_SELECTED_GEOMETRY")
        resources = page["/Resources"]
        need(set(resources) == {"/XObject"} and set(resources["/XObject"]) == {"/Shared", "/Unused"}, "SOURCE_RESOURCES")
        content = deref(raw(page, "/Contents"))
        # pypdf consumes /Length on read; its lexical token is not certified.
        need(set(content) == (set() if i == 0 else {"/ImageReviewPrivate"}), "SOURCE_CONTENT_PROPERTIES")
        if i == 1:
            need(content["/ImageReviewPrivate"] == "page2-stream-canary", "SOURCE_PRIVATE_CANARY")
        shared, unused = resources["/XObject"]["/Shared"], resources["/XObject"]["/Unused"]
        need(image_rgb(unused) == UNUSED_RGB and unused._data == UNUSED_RGB, "SOURCE_UNUSED_RGB")
        if v == "extract-jpeg":
            need(shared.get("/Filter") == "/DCTDecode", "SOURCE_DCT_FILTER")
        else:
            need(image_rgb(shared) == SOURCE_RGB and shared._data == SOURCE_RGB and "/Filter" not in shared, "SOURCE_LITERAL_RGB")
        refs.append([refkey(raw(resources["/XObject"], k)) for k in ("/Shared", "/Unused")])
        paint = parse_paint(pdf, i)
        need(not paint["forms"], "SOURCE_NO_FORM")
        images = paint["images"]
        need(len(images) == (2 if i == 0 else 1), "SOURCE_IMAGE_OCCURRENCES")
        for image, matrix in zip(images, [OLD, OTHER] if i == 0 else [OTHER]):
            need(close(image["matrix"], matrix) and close(image["paintBox"], rect(matrix, [0, 0, 1, 1])), "SOURCE_LITERAL_TRANSFORMS")
        need(paint["paths"] == ([dict(box=[10, 120, 40, 140], color=[0, 0, 1], clip=None)] if i == 0 else []), "SOURCE_BLUE_PATH")
    need(refs[0] == refs[1] and refs[0][0] != refs[0][1], "SOURCE_GLOBAL_RESOURCE_ASSOCIATION")


def compare_structure(source, candidate, v):
    checks, associations = Checks(), []
    def same(name, a, b):
        left, ids_a = frozen(source, a)
        right, ids_b = frozen(candidate, b)
        checks.add(name, left == right)
        associations.append(dict(predicate=name, sourceIDs=ids_a, candidateIDs=ids_b,
                                 sourceGraph=left, candidateGraph=right))
    same("INFO_ENCODED_GRAPH", raw(source.trailer, "/Info"), raw(candidate.trailer, "/Info"))
    same("TRAILER_IDS_PERMISSIONS", {k: x for k, x in source.trailer.items() if k not in {"/Size", "/Root", "/Info"}},
         {k: x for k, x in candidate.trailer.items() if k not in {"/Size", "/Root", "/Info"}})
    same("CATALOG_EXTRAS", {k: x for k, x in source.trailer["/Root"].items() if k != "/Pages"},
         {k: x for k, x in candidate.trailer["/Root"].items() if k != "/Pages"})
    def page_tree(pdf):
        root_ref = raw(pdf.trailer["/Root"], "/Pages")
        node = deref(root_ref)
        return dict(properties={k: x for k, x in node.items() if k != "/Kids"},
                    kidsMatchPageOrder=[refkey(x) for x in node["/Kids"]] == [refkey(p.indirect_reference) for p in pdf.pages],
                    parentsMatch=[refkey(raw(p, "/Parent")) == refkey(root_ref) for p in pdf.pages])
    same("PAGE_ORDER_PARENT_TREE", page_tree(source), page_tree(candidate))
    old_refs, new_refs = [], []
    for i, (a, b) in enumerate(zip(source.pages, candidate.pages)):
        same("PAGE_" + str(i) + "_PROPERTIES_GEOMETRY", {k: x for k, x in a.items() if k not in {"/Parent", "/Contents", "/Resources"}},
             {k: x for k, x in b.items() if k not in {"/Parent", "/Contents", "/Resources"}})
        old_x, new_x = a["/Resources"]["/XObject"], b["/Resources"]["/XObject"]
        checks.add("PAGE_" + str(i) + "_ORIGINAL_NAMES", set(old_x).issubset(new_x))
        for key in ("/Shared", "/Unused"):
            same("PAGE_" + str(i) + "_" + key[1:].upper() + "_ENCODED", raw(old_x, key), raw(new_x, key))
            old_refs.append(raw(old_x, key))
            new_refs.append(raw(new_x, key))
        if i == 1:
            same("PAGE2_CONTENT_PRIVATE_ENCODED", raw(a, "/Contents"), raw(b, "/Contents"))
            same("PAGE2_RESOURCES_ENCODED", raw(a, "/Resources"), raw(b, "/Resources"))
        else:
            contents = deref(raw(b, "/Contents"))
            streams = [deref(x) for x in contents] if isinstance(contents, list) else [contents]
            checks.add("SELECTED_STREAM_PROPERTIES", 1 <= len(streams) <= 8 and all(
                hasattr(s, "_data") and set(s).issubset({"/Length", "/Filter", "/DecodeParms"}) for s in streams))
    # A single multi-root graph prevents separately expanded equal values from
    # concealing a distinct identical page-two Shared or Unused clone.
    same("GLOBAL_RETAINED_GRAPH_ASSOCIATION", old_refs, new_refs)
    paints = [parse_paint(candidate, i) for i in range(2)]
    chosen = paints[0]["images"]
    expected = expected_images(v)
    checks.add("SELECTED_OCCURRENCE_COUNT", len(chosen) == len(expected))
    matrix_ok = len(chosen) == len(expected) and all(close(a["matrix"], b["matrix"]) for a, b in zip(chosen, expected))
    checks.add("LITERAL_MATRICES", matrix_ok)
    checks.add("LITERAL_CROP_PAINT", len(chosen) == len(expected) and all(close(a["paintBox"], b["paintBox"]) for a, b in zip(chosen, expected)))
    # JPEG's actual decoder output is the source oracle, not literal lossless RGB.
    original_rgb = image_rgb(source.pages[0]["/Resources"]["/XObject"]["/Shared"])
    expected_payloads = [sha(original_rgb) if x["rgbSHA256"] == sha(SOURCE_RGB) else x["rgbSHA256"] for x in expected]
    checks.add("SELECTED_DECODED_PIXELS", len(chosen) == len(expected) and [x["rgbSHA256"] for x in chosen] == expected_payloads)
    selected_index = 2 if v == "add" else 0
    checks.add("INTENDED_CHOSEN_OCCURRENCE", v == "remove" or (
        len(chosen) > selected_index and close(chosen[selected_index]["matrix"], expected[selected_index]["matrix"])
        and close(chosen[selected_index]["paintBox"], expected[selected_index]["paintBox"])
        and chosen[selected_index]["rgbSHA256"] == expected_payloads[selected_index]))
    shared0 = list(refkey(raw(candidate.pages[0]["/Resources"]["/XObject"], "/Shared")))
    shared1 = list(refkey(raw(candidate.pages[1]["/Resources"]["/XObject"], "/Shared")))
    others = [x for x in chosen if close(x["matrix"], OTHER)]
    checks.add("OTHER_SHARED_OCCURRENCE", len(others) == 1 and others[0]["reference"] == shared0
               and others[0]["rgbSHA256"] == sha(original_rgb) and close(others[0]["paintBox"], rect(OTHER, [0, 0, 1, 1])))
    second = paints[1]["images"]
    checks.add("PAGE2_LITERAL_PAINT", len(second) == 1 and close(second[0]["matrix"], OTHER)
               and close(second[0]["paintBox"], rect(OTHER, [0, 0, 1, 1])) and second[0]["rgbSHA256"] == sha(original_rgb))
    checks.add("GLOBAL_SHARED_IDENTITY", len(others) == len(second) == 1
               and others[0]["reference"] == second[0]["reference"] == shared0 == shared1,
               dict(page1Shared=shared0, page2Shared=shared1,
                    page1Other=[x["reference"] for x in others], page2Do=[x["reference"] for x in second]))
    u0 = refkey(raw(candidate.pages[0]["/Resources"]["/XObject"], "/Unused"))
    u1 = refkey(raw(candidate.pages[1]["/Resources"]["/XObject"], "/Unused"))
    checks.add("GLOBAL_UNUSED_IDENTITY", u0 == u1 and list(u0) != shared0, dict(page1=list(u0), page2=list(u1)))
    checks.add("UNSELECTED_NONIMAGE_PAINT", paints[0]["paths"] == [dict(box=[10, 120, 40, 140], color=[0, 0, 1], clip=None)] and paints[1]["paths"] == [])
    new_indices = [2] if v == "add" else [0] if v == "replace" or v.startswith("crop") else []
    retained = [x for i, x in enumerate(chosen) if i not in new_indices]
    checks.add("RETAINED_SELECTED_RESOURCE_IDENTITY", all(x["reference"] == shared0 for x in retained))
    checks.add("NEW_SELECTED_RESOURCE_BINDING", all(chosen[i]["reference"] != shared0 for i in new_indices if i < len(chosen))
               and all(len(chosen[i]["lineage"]) == (2 if v.startswith("crop") else 1) for i in new_indices if i < len(chosen)))
    # Parser rejects unknown or unused names at every resource root. Here enforce
    # exact top-level augmentation and form count, not merely used extra names.
    x0 = candidate.pages[0]["/Resources"]["/XObject"]
    expected_extra = 1 if new_indices else 0
    checks.add("EXPLAINED_RESOURCE_BINDINGS", len(set(x0)-{"/Shared", "/Unused"}) == expected_extra
               and len(paints[0]["forms"]) == (1 if v.startswith("crop") else 0) and not paints[1]["forms"])
    return checks, dict(paint=paints, retainedGraphs=associations)


def rid(obj, key):
    value = obj.get(key, {}).get("rawValue")
    need(isinstance(value, str) and re.fullmatch(r"[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}", value), "RECEIPT_UUID")
    return value


def byte_claim(obj, payload, hash_key="sha256", count_key="byteCount"):
    return obj.get(hash_key) == sha(payload) and obj.get(count_key) == len(payload)


def receipt_checks(r, files, v):
    c = Checks()
    source, published = read(files["source.pdf"]), read(files["published.pdf"])
    s, opened = r["sourceSession"], r["reopenedSession"]
    old, session, page = rid(s, "currentRevisionID"), rid(s, "sessionID"), s["pageIDs"][0]
    extraction = v.startswith("extract-")
    current = old if extraction else rid(r["committedRevision"], "revisionID")
    expected_intent = dict(action=v.split("-")[0], matrix=MATRICES.get(v, OLD), intrinsicCrop=[0.5, 0, 0.5, 1] if v.startswith("crop") else [0, 0, 1, 1],
                           sourceRGBTopDown=[] if v == "extract-jpeg" else list(SOURCE_RGB), selectedRGBTopDown=list(SELECTED_RGB),
                           jpegExpectation="Exact attached original DCT bytes; decoded type/dimensions; no exact lossy RGBA claim")
    c.add("RECEIPT_LITERAL_INTENT", r["literalIntent"] == expected_intent and r["selectedPageOrdinal"] == 0
          and r["fixtureProfile"] == "T038 literal classic-xref RGB 2x2 /Shared 7; two occurrences + page2; no Annots")
    source_revision = s["revisions"][0]
    c.add("SOURCE_SESSION_BYTES", len(s["revisions"]) == 1 and byte_claim(source_revision, source, "contentHash")
          and s["sourceIdentity"]["contentHash"] == sha(source) and not s["dirty"] and len(s["pageIDs"]) == 2)
    c.add("SOURCE_OWNER_PERMISSION_PROFILE", s["permissionSnapshot"] == dict(authenticatedRole="owner", canAnnotate=True,
          canCopy=True, canEdit=True, canFill=True, canPrint=True, canSign=True, encrypted=False, locked=False))
    c.add("NATIVE_OBSERVATION_BYTE_BINDING", byte_claim(r["sourceObservation"], source)
          and byte_claim(r["publishedObservation"], published)
          and (extraction or byte_claim(r["committedObservation"], read(files["committed.pdf"]))))
    cmd = r["command"]
    action_name = {"add": "addImage", "replace": "replaceImage", "crop": "cropImage", "crop-rotated": "cropImage", "move": "moveImage", "remove": "removeElement",
                   "extract-png": "extractImage", "extract-jpeg": "extractImage"}.get(v, "rotateImage")
    command_body = cmd["command"]["content"]["command"]
    c.add("COMMAND_ACTUAL_BINDING", rid(cmd, "sessionID") == session and rid(cmd, "expectedRevisionID") == old and set(command_body) == {action_name})
    def hit(element, sid, rev, expected_page=None, expected_matrix=None, crop=None):
        token = element["selector"]["token"]
        desc = element["payload"]["image"]["descriptor"]
        return (rid(token, "sessionID") == sid and rid(token, "revisionID") == rev
                and (expected_page is None or token["pageID"] == expected_page)
                and (expected_matrix is None or close([element["transform"][k] for k in ("a", "b", "c", "d", "tx", "ty")], expected_matrix))
                and (crop is None or [desc["crop"][k] for k in ("x", "y", "width", "height")] == crop)
                and element["kind"] == "image" and desc["pixelWidth"] == desc["pixelHeight"] == 2)
    a, b = r["originalSelection"], r["originalOtherSelection"]
    da, db = [x["payload"]["image"]["descriptor"] for x in (a, b)]
    c.add("SOURCE_HIT_BINDINGS", hit(a, session, old, page, OLD, [0, 0, 1, 1]) and hit(b, session, old, page, OTHER, [0, 0, 1, 1])
          and da["occurrenceID"] != db["occurrenceID"] and da["resourceID"] == db["resourceID"])
    chosen_matrix = OTHER if v == "remove" else MATRICES.get(v, OLD)
    chosen_crop = [0.5, 0, 0.5, 1] if v.startswith("crop") else [0, 0, 1, 1]
    def current_hits(value, sid, rev, page_id):
        return (hit(value["chosen"], sid, rev, page_id, chosen_matrix, chosen_crop)
                and hit(value["other"], sid, rev, page_id, OTHER, [0, 0, 1, 1]))
    if action_name not in ("addImage",):
        c.add("COMMAND_SELECTION_TOKEN", command_body[action_name]["token"] == a["selector"]["token"])
    else:
        c.add("COMMAND_SELECTION_TOKEN", command_body[action_name]["pageID"] == page)
    if v in ("add", "replace"):
        selected = r["selectedResource"]
        c.add("SELECTED_RESOURCE_ACTUAL_BYTES", byte_claim(selected, read(files["selected-resource.png"]))
              and rid(selected["binding"], "sessionID") == session and rid(selected["binding"], "revisionID") == old
              and command_body[action_name]["resourceID"] == selected["resourceID"])
    if not extraction:
        committed = read(files["committed.pdf"])
        rev, delta, history = r["committedRevision"], r["delta"], r["history"]
        c.add("COMMIT_ACTUAL_BYTES", committed == published and committed != source and byte_claim(rev, committed, "contentHash")
              and current != old and rid(rev, "parentRevisionID") == old and rev["verificationState"] == "verified"
              and rev["triggeringOperationID"] == cmd["operationID"] and rev["pageManifest"]["pageIDs"] == s["pageIDs"])
        c.add("DELTA_REVISION_BINDING", rid(delta, "baseRevisionID") == rid(delta, "undoRevisionID") == old
              and rid(delta, "newRevisionID") == current and delta["affectedPageIDs"] == [page] and delta["warnings"] == []
              and delta["preservationReport"]["lost"] == []
              and set(delta["preservationReport"]["preserved"]) == {"pageOrder", "text", "annotations", "forms", "links", "metadata", "permissions"})
        c.add("HISTORY_BYTES_BINDINGS", history["undoSHA256"] == sha(source) and history["redoSHA256"] == sha(committed)
              and history["undoDirty"] is False and history["redoDirty"] is True and hit(history["undoSelection"], session, old, page)
              and current_hits(r["committedCurrentHits"], session, current, page)
              and current_hits(history["redoCurrentHits"], session, current, page))
    else:
        e = r["extraction"]
        c.add("EXTRACTION_CANONICAL_BYTES", published == source and e["canonicalSHA256Before"] == e["canonicalSHA256After"] == sha(source)
              and e["sessionHistoryDirtyUnchanged"] is True and r["extractionCreatedPDFRevision"] is False
              and "committedRevision" not in r and "history" not in r and hit(e["visibleCurrentHit"], session, old, page))
        ext = read(files["extracted.jpg" if v == "extract-jpeg" else "extracted.png"])
        c.add("EXTRACTION_PUBLICATION_ACTUAL_BYTES", byte_claim(e["artifact"], ext) and byte_claim(e["publication"], ext)
              and e["artifact"]["destinationSelectionID"] == e["selectionID"]
              and bool(e["publication"]["transactionID"]) and e["selectionRole"] == "outputWrite" and e["permissionAction"] == "extract"
              and e["artifact"]["format"] == ("jpeg" if v == "extract-jpeg" else "png")
              and e["artifact"]["pixelWidth"] == e["artifact"]["pixelHeight"] == 2
              and r["extractionCollisionCode"] == "nameCollision" and r["extractionCollisionUnchanged"] is True)
    stale_keys = {"wrongExpectedRevision", "oldBindingUnderCurrentEnvelope"} if extraction else {"oldExpectedRevisionAndActualSelection", "oldBindingUnderCurrentEnvelope", "oldBindingPrepareUnderCurrentEnvelope"}
    stale = r["staleRefusalCodes"]
    c.add("STALE_REFUSAL_NO_JOB", set(stale) == stale_keys and set(stale.values()) == {"revisionConflict"}
          and r["staleWorkerSubmissions"]["before"] == r["staleWorkerSubmissions"]["after"]
          and r["staleSnapshotCanonicalUnchanged"] is True and r["staleOwnedInventoryUnchanged"] is True)
    save, snapshot = r["save"], r["save"]["snapshot"]
    c.add("SAVE_ACTUAL_BYTES", byte_claim(save, published) and save["filename"] == "new-copy.pdf"
          and rid(snapshot, "sessionID") == session and rid(snapshot, "currentRevisionID") == rid(snapshot, "savedOutputRevisionID") == current
          and snapshot["dirty"] is False and snapshot["pageIDs"] == s["pageIDs"] and snapshot["permissionSnapshot"] == s["permissionSnapshot"]
          and snapshot["sourceIdentity"] == s["sourceIdentity"] and len(snapshot["revisions"]) == (1 if extraction else 2)
          and all(byte_claim(x, source if rid(x, "revisionID") == old else published, "contentHash") for x in snapshot["revisions"])
          and r["publisherPDFReceipt"] == save["publisherReceipt"] == "privateReceiptNotExposed")
    reopened_sid, reopened_rev = rid(opened, "sessionID"), rid(opened, "currentRevisionID")
    c.add("NEW_SESSION_REOPEN_BYTES", reopened_sid != session and reopened_rev not in (old, current)
          and opened["dirty"] is False and len(opened["revisions"]) == 1 and byte_claim(opened["revisions"][0], published, "contentHash")
          and opened["sourceIdentity"]["contentHash"] == sha(published) and opened["permissionSnapshot"] == s["permissionSnapshot"]
          and current_hits(r["reopenedCurrentHits"], reopened_sid, reopened_rev, opened["pageIDs"][0]))
    c.add("SOURCE_COLLISION_DRAIN", r["sourceAfterSHA256"] == sha(source) and r["sourceBytesUnchanged"] is True
          and r["publicationCollisionCode"] == "nameCollision" and r["publicationCollisionUnchanged"] is True
          and r["workerDrained"] is True and r["cleanupUncertain"] is False and r["signatureWarningPresent"] is False)
    for key, sid, rev in [("sourceFirstReadableTile", session, old), ("reopenedFirstReadableTile", reopened_sid, reopened_rev)]:
        tile = r[key]
        c.add(key.upper(), tile["sessionID"] == sid and tile["revisionID"] == rev and tile["width"] == tile["height"] == 200
              and tile["byteCount"] == 160000 and re.fullmatch(r"[a-f0-9]{64}", tile["rgbaSHA256"]) is not None)
    return c


def selected_png(path):
    from PIL import Image
    payload = read(path)
    need(payload.startswith(b"\x89PNG\r\n\x1a\n"), "SELECTED_PNG_MAGIC")
    with Image.open(io.BytesIO(payload)) as image:
        need(image.format == "PNG" and image.size == (2, 2) and getattr(image, "n_frames", 1) == 1, "SELECTED_PNG_PROFILE")
        rgba = image.convert("RGBA").tobytes()
        expected = bytes(x for i in range(4) for x in (*SELECTED_RGB[3*i:3*i+3], 255))
        need(rgba == expected, "SELECTED_PNG_LITERAL_ROWS")
        return image.convert("RGB").tobytes()


def new_stream(payload, properties=None):
    from pypdf.generic import DecodedStreamObject
    obj = DecodedStreamObject()
    obj.set_data(payload)
    if properties:
        obj.update(properties)
    return obj


def raw_image(payload):
    from pypdf.generic import NameObject, NumberObject, BooleanObject
    return new_stream(payload, {NameObject("/Type"): NameObject("/XObject"), NameObject("/Subtype"): NameObject("/Image"),
                                NameObject("/Width"): NumberObject(2), NameObject("/Height"): NumberObject(2),
                                NameObject("/BitsPerComponent"): NumberObject(8), NameObject("/ColorSpace"): NameObject("/DeviceRGB"),
                                NameObject("/Interpolate"): BooleanObject(False)})


def write_pdf(writer, path):
    # pypdf writer is QA-only. Never passed an actual artifact destination.
    path = owned(path, exists=False)
    need(not path.exists(), "QA_OUTPUT_COLLISION")
    with path.open("xb") as output:
        writer.write(output)
    need(0 < path.stat().st_size <= CAP, "QA_PDF_BOUND")
    return path


def reference(source, files, v, directory):
    from pypdf import PdfWriter
    from pypdf.generic import NameObject
    writer = PdfWriter()
    writer.clone_document_from_reader(source)
    page = writer.pages[0]
    content = source.pages[0]["/Contents"].get_data()
    retained = b"q 0 0 1 rg 10 120 30 20 re f Q\n"
    block = b"q 40 0 0 20 20 30 cm /Shared Do Q\n"
    other = b"q 40 0 0 20 80 30 cm /Shared Do Q\n"
    need(content == retained + block + other and content.count(block) == 1, "REFERENCE_SOURCE_LITERAL_BLOCKS")
    # Independently select SOURCE's FIRST image block by literal source transform,
    # checked by source_validate. No candidate ordinal/resource/preview is read.
    selected_name = "/Shared"
    if v in ("add", "replace"):
        pixels = selected_png(files["selected-resource.png"])
        page["/Resources"]["/XObject"][NameObject("/QANew")] = writer._add_object(raw_image(pixels))
        selected_name = "/QANew"
    matrix = MATRICES.get(v, OLD)
    literal = " ".join(str(x) for x in matrix).encode("ascii")
    authored = b"q " + literal + b" cm "
    if v.startswith("crop"):
        authored += b"0.5 0 0.5 1 re W n "
    authored += selected_name.encode("ascii") + b" Do Q\n"
    if v == "remove":
        expected = retained + other
    elif v == "add":
        expected = content + authored
    else:
        expected = retained + authored + other
    page[NameObject("/Contents")] = writer._add_object(new_stream(expected))
    path = write_pdf(writer, directory / "qa-reference.pdf")
    return path


def consumer(lock, arguments, prefix):
    executable = next(x["path"] for x in lock["executables"] if x["name"] == "pdftoppm")
    # Pinned executable only, no shell, no inherited loader/Python search paths.
    env = {"PATH": "/usr/bin:/bin", "LC_ALL": "C", "LANG": "C", "TMPDIR": str(prefix.parent)}
    with tempfile.TemporaryFile(dir=prefix.parent) as stdout, tempfile.TemporaryFile(dir=prefix.parent) as stderr:
        process = subprocess.run([executable, *map(str, arguments)], stdin=subprocess.DEVNULL,
                                 stdout=stdout, stderr=stderr, timeout=30, check=False, env=env)
        need(process.returncode == 0 and stdout.tell() <= CAP and stderr.tell() <= CAP, "POPLER_INFRASTRUCTURE")
        stderr.seek(0)
        need(not stderr.read(), "POPLER_DIAGNOSTIC_FAIL")


def renders(path, directory, label, lock):
    from PIL import Image
    result = {}
    for mode in ("media", "display"):
        for dpi in (72, 144):
            prefix = directory / (label + "-" + mode + "-" + str(dpi))
            arguments = ["-f", "1", "-l", "2", "-r", dpi, "-png"]
            if mode == "display":
                arguments.append("-cropbox")
            consumer(lock, [*arguments, path, prefix], prefix)
            produced = sorted(directory.glob(prefix.name + "-*.png"))
            need(len(produced) == 2 and {p.name for p in produced} == {prefix.name + "-1.png", prefix.name + "-2.png"}, "POPLER_ALL_PAGES")
            for index, png in enumerate(produced):
                data = read(png)
                with Image.open(io.BytesIO(data)) as image:
                    need(image.format == "PNG" and image.width <= 400 and image.height <= 400, "RENDER_BOUND")
                    rgb = image.convert("RGB").tobytes()
                    key = mode + "-" + str(dpi) + "-page" + str(index + 1)
                    result[key] = dict(width=image.width, height=image.height, rgbSHA256=sha(rgb),
                                       rgb=rgb, png=str(png.relative_to(ROOT)))
    return result


def render_compare(left, right):
    need(set(left) == set(right) and len(left) == 8, "RENDER_DENOMINATOR")
    rows = []
    for key in left:
        a, b = left[key], right[key]
        dimensions = (a["width"], a["height"]) == (b["width"], b["height"])
        equal = dimensions and a["rgb"] == b["rgb"]
        mismatch = sum(x != y for x, y in zip(a["rgb"], b["rgb"])) if dimensions else None
        rows.append(dict(view=key, passed=equal, expectedPNG=a["png"], actualPNG=b["png"],
                         expectedRGBSHA256=a["rgbSHA256"], actualRGBSHA256=b["rgbSHA256"], differingChannels=mismatch))
    return rows


def calibration(source_rasters):
    result = []
    for dpi in (72, 144):
        scale = dpi // 72
        for mode in ("media", "display"):
            im = source_rasters[mode + "-" + str(dpi) + "-page1"]
            for x, y, rgb in [(30, 45, [255, 0, 0]), (50, 45, [0, 255, 0]),
                              (30, 35, [0, 0, 255]), (50, 35, [255, 255, 0])]:
                offset = ((im["height"] - 1 - y*scale)*im["width"] + x*scale)*3
                actual = list(im["rgb"][offset:offset+3])
                result.append(dict(dpi=dpi, mode=mode, userPoint=[x, y], expectedRGB=rgb, actualRGB=actual,
                                   passed=im["width"] == im["height"] == 200*scale and actual == rgb))
    return result


def extraction_checks(source, files, v):
    from PIL import Image, UnidentifiedImageError
    c = Checks()
    jpeg = v == "extract-jpeg"
    data = read(files["extracted.jpg" if jpeg else "extracted.png"])
    expected_format = "JPEG" if jpeg else "PNG"
    magic = data.startswith(b"\xff\xd8\xff") if jpeg else data.startswith(b"\x89PNG\r\n\x1a\n")
    c.add("EXTRACT_MAGIC", magic)
    # Expected decoder refusals are explicit named failures, not broad exception
    # success. Constructors must produce valid wrong-kind/dimension controls.
    try:
        image = Image.open(io.BytesIO(data))
    except UnidentifiedImageError:
        c.add("EXTRACT_KIND", False)
        c.add("EXTRACT_DIMENSIONS", False)
        c.add("EXTRACT_PIXELS_OR_ENCODED_JPEG", False)
        return c
    with image:
        c.add("EXTRACT_KIND", image.format == expected_format and getattr(image, "n_frames", 1) == 1)
        c.add("EXTRACT_DIMENSIONS", image.size == (2, 2))
        need(image.width <= 4 and image.height <= 4, "EXTRACT_DECODE_BOUND")
        decoded = image.convert("RGBA").tobytes()
        if jpeg:
            original = read(files["source-resource.jpg"])
            dct = source.pages[0]["/Resources"]["/XObject"]["/Shared"]
            c.add("EXTRACT_PIXELS_OR_ENCODED_JPEG", data == original == dct._data and dct["/Filter"] == "/DCTDecode",
                  dict(actualSHA256=sha(data), originalSHA256=sha(original), encodedDCTSHA256=sha(dct._data),
                       decodedRGBASHA256=sha(decoded), lossyRGBIsNotLiteralLossless=True))
        else:
            expected = bytes(x for i in range(4) for x in (*SOURCE_RGB[3*i:3*i+3], 255))
            c.add("EXTRACT_PIXELS_OR_ENCODED_JPEG", decoded == expected)
    return c


# Explicit denominator, targeted family controls rather than an unbounded cross
# product. Every entry must have a passing actual normal control first.
NEGATIVES = [
    ("add", "wrong-selected-pixels", "SELECTED_DECODED_PIXELS"),
    ("replace", "wrong-selected-orientation", "SELECTED_DECODED_PIXELS"),
    ("move", "wrong-selected-transform", "LITERAL_MATRICES"),
    ("crop", "wrong-intrinsic-clip", "LITERAL_CROP_PAINT"),
    ("crop-rotated", "wrong-page-rotation", "PAGE_0_PROPERTIES_GEOMETRY"),
    ("rotate-90", "wrong-selected-transform", "LITERAL_MATRICES"),
    ("rotate-180", "wrong-selected-transform", "LITERAL_MATRICES"),
    ("rotate-270", "wrong-selected-transform", "LITERAL_MATRICES"),
    ("remove", "selected-Do-restored", "SELECTED_OCCURRENCE_COUNT"),
    ("add", "only-other-Do-moved", "OTHER_SHARED_OCCURRENCE"),
    ("add", "page2-image-disturbed", "PAGE2_LITERAL_PAINT"),
    ("add", "unused-payload-disturbed", "PAGE_0_UNUSED_ENCODED"),
    ("add", "private-property-lost", "PAGE2_CONTENT_PRIVATE_ENCODED"),
    ("add", "Info-title-lost", "INFO_ENCODED_GRAPH"),
    ("add", "distinct-identical-page2-Shared", "GLOBAL_SHARED_IDENTITY"),
    ("add", "distinct-identical-page2-Unused", "GLOBAL_UNUSED_IDENTITY"),
]
for _v in ("extract-png", "extract-jpeg"):
    NEGATIVES.extend([(_v, "wrong-extraction-magic", "EXTRACT_MAGIC"),
                      (_v, "wrong-extraction-kind", "EXTRACT_KIND"),
                      (_v, "wrong-extraction-dimensions", "EXTRACT_DIMENSIONS"),
                      (_v, "wrong-extraction-payload", "EXTRACT_PIXELS_OR_ENCODED_JPEG"),
                      (_v, "fake-canonical-receipt", "EXTRACTION_CANONICAL_BYTES")])


def mutate_pdf(actual, path, v, kind):
    """Construct one bounded QA copy of ACTUAL published bytes, never adopt it."""
    from pypdf import PdfWriter
    from pypdf.generic import NameObject, NumberObject, TextStringObject, ContentStream, FloatObject
    original = pdf_reader(actual)
    writer = PdfWriter()
    writer.clone_document_from_reader(original)
    p0, p1 = writer.pages
    def replace_stream(container, key, payload):
        obj = deref(raw(container, key))
        props = {k: x for k, x in obj.items() if k not in {"/Filter", "/DecodeParms", "/Length"}}
        container[NameObject(key)] = writer._add_object(new_stream(payload, props))
    def change_rgb(container, name, payload):
        container[NameObject(name)] = writer._add_object(raw_image(payload))
    def modify_cm(matrix, replacement=None):
        stream = ContentStream(raw(p0, "/Contents"), writer)
        hits = 0
        for i, (operands, op) in enumerate(stream.operations):
            if op == b"cm" and close(operands, matrix):
                new = list(replacement if replacement is not None else matrix)
                if replacement is None:
                    new[4] += 5
                stream.operations[i] = ([FloatObject(x) for x in new], op)
                hits += 1
        need(hits == 1, "MUTANT_CONSTRUCTOR_CM")
        replace_stream(p0, "/Contents", stream.get_data())
    x0, x1 = p0["/Resources"]["/XObject"], p1["/Resources"]["/XObject"]
    if kind in ("wrong-selected-pixels", "wrong-selected-orientation"):
        paint = parse_paint(original, 0)["images"]
        target = paint[2 if v == "add" else 0]
        name = target["lineage"][0]["name"]
        payload = bytes([99, 88, 77] * 4) if kind == "wrong-selected-pixels" else SELECTED_RGB[6:] + SELECTED_RGB[:6]
        change_rgb(x0, name, payload)
    elif kind == "wrong-selected-transform":
        modify_cm(MATRICES[v], OLD if v.startswith("rotate-") else None)
    elif kind == "only-other-Do-moved":
        modify_cm(OTHER)
    elif kind == "wrong-intrinsic-clip":
        form_name = parse_paint(original, 0)["images"][0]["lineage"][0]["name"]
        form = x0[form_name]
        payload = form.get_data()
        need(payload.count(b"0.5 0 0.5 1 re") == 1, "MUTANT_CONSTRUCTOR_CLIP")
        replace_stream(x0, form_name, payload.replace(b"0.5 0 0.5 1 re", b"0 0 1 1 re"))
    elif kind == "wrong-page-rotation":
        p0[NameObject("/Rotate")] = NumberObject(180)
    elif kind == "selected-Do-restored":
        replace_stream(p0, "/Contents", p0["/Contents"].get_data() + b"\nq 40 0 0 20 20 30 cm /Shared Do Q\n")
    elif kind == "page2-image-disturbed":
        change_rgb(x1, "/Shared", bytes([99, 88, 77] * 4))
    elif kind == "unused-payload-disturbed":
        change_rgb(x0, "/Unused", bytes([99, 88, 77] * 4))
    elif kind == "private-property-lost":
        del p1["/Contents"][NameObject("/ImageReviewPrivate")]
    elif kind == "Info-title-lost":
        writer._info[NameObject("/Title")] = TextStringObject("wrong title")
    elif kind in ("distinct-identical-page2-Shared", "distinct-identical-page2-Unused"):
        name = "/Shared" if kind.endswith("Shared") else "/Unused"
        obj = x1[name]
        # New stream instance with the SAME stored bytes/properties. Do not
        # deepcopy an indirect reference's owning writer or reuse its identity.
        clone = type(obj)()
        clone.update(dict(obj))
        clone._data = obj._data
        x1[NameObject(name)] = writer._add_object(clone)
        need(refkey(raw(x1, name)) != refkey(raw(x0, name)), "MUTANT_CONSTRUCTOR_DISTINCT_REF")
    else:
        raise ProfileError("UNKNOWN_MUTANT_CONSTRUCTOR")
    return write_pdf(writer, path)


def mutate_extraction(files, receipt, v, kind, directory):
    from PIL import Image
    changed_files, changed_receipt = dict(files), copy.deepcopy(receipt)
    if kind == "fake-canonical-receipt":
        changed_receipt["extraction"]["canonicalSHA256After"] = "0" * 64
        return changed_files, changed_receipt
    role = "extracted.jpg" if v == "extract-jpeg" else "extracted.png"
    data = read(files[role])
    path = directory / role
    if kind == "wrong-extraction-magic":
        payload = b"NOTIMAGE" + data[8:]
    else:
        desired = "JPEG" if v == "extract-jpeg" else "PNG"
        format_name = ("PNG" if desired == "JPEG" else "JPEG") if kind == "wrong-extraction-kind" else desired
        size = (3, 2) if kind == "wrong-extraction-dimensions" else (2, 2)
        rgb = bytes([99, 88, 77] * (size[0] * size[1]))
        image = Image.frombytes("RGB", size, rgb)
        buffer = io.BytesIO()
        image.save(buffer, format=format_name)
        payload = buffer.getvalue()
    with path.open("xb") as output:
        output.write(payload)
    changed_files[role] = path
    # These are intentionally wrong actual payloads. Receipt hashes are kept
    # truthful so a hash mismatch alone cannot certify the decoder negative.
    for container in (changed_receipt["extraction"]["artifact"], changed_receipt["extraction"]["publication"]):
        container["sha256"], container["byteCount"] = sha(payload), len(payload)
    return changed_files, changed_receipt


def report_rasters(rasters):
    return {key: {k: v for k, v in row.items() if k != "rgb"} for key, row in rasters.items()}


def run_case(v, case, directory, lock):
    files, receipt = case["files"], case["receipt"]
    source, candidate = pdf_reader(files["source.pdf"]), pdf_reader(files["published.pdf"])
    source_validate(source, files["source.pdf"], v)
    structure, details = compare_structure(source, candidate, v)
    observations = receipt_checks(receipt, files, v)
    extracted = extraction_checks(source, files, v) if v.startswith("extract-") else Checks()
    if v == "extract-jpeg":
        need(read(files["source-resource.jpg"]) == source.pages[0]["/Resources"]["/XObject"]["/Shared"]._data, "SOURCE_JPEG_ATTACHMENT_BINDING")
    if v in ("add", "replace"):
        selected_png(files["selected-resource.png"])
    source_rasters = renders(files["source.pdf"], directory, "source", lock)
    ref_path = files["source.pdf"] if v.startswith("extract-") else reference(source, files, v, directory)
    ref_rasters = source_rasters if v.startswith("extract-") else renders(ref_path, directory, "reference", lock)
    actual_rasters = renders(files["published.pdf"], directory, "actual", lock)
    render_rows = render_compare(ref_rasters, actual_rasters)
    calibrations = calibration(source_rasters) if v == "add" else []
    all_rows = structure.rows + observations.rows + extracted.rows
    passed = all(x["passed"] for x in all_rows + render_rows + calibrations)
    result = dict(variant=v, caseID="Q2-IMG-" + v.split("-")[0].upper(), nativeMethod=method(v),
                  status="PASS" if passed else "FAIL", allQ2Accepted=False,
                  nativeOutcome="not inferred; consult exact complete xcresult", inventory=case["inventory"],
                  predicates=all_rows, structure=details, reference=dict(origin="QA-only OWNED SOURCE + literal matrices/crop + actual decoded selected PNG",
                  path=str(ref_path.relative_to(ROOT)), sha256=sha(read(ref_path))),
                  render=render_rows, literalPixelCalibration=calibrations,
                  sourceRasters=report_rasters(source_rasters), actualRasters=report_rasters(actual_rasters))
    return result, dict(source=source, actualRasters=actual_rasters, referenceRasters=ref_rasters)


def run_negative(v, kind, target, case, normal, cache, directory, lock):
    result = dict(variant=v, mutation=kind, intendedPredicate=target, status="UNRUN", allQ2Accepted=False,
                  normalControlStatus=normal["status"], actualArtifactSHA256=sha(read(case["files"]["published.pdf"])))
    control_rows = [x for x in normal["predicates"] if x["predicate"] == target]
    need(len(control_rows) == 1 and control_rows[0]["passed"] and normal["status"] == "PASS", "NEGATIVE_REQUIRES_NAMED_PASSING_CONTROL")
    if v.startswith("extract-"):
        files, receipt = mutate_extraction(case["files"], case["receipt"], v, kind, directory)
        if kind == "fake-canonical-receipt":
            checks = receipt_checks(receipt, files, v)
            with (directory / "mutant-receipt.json").open("x") as output:
                json.dump(receipt, output, indent=2, sort_keys=True)
        else:
            checks = extraction_checks(cache["source"], files, v)
        result["mutantArtifacts"] = [dict(role=role, path=str(path.relative_to(ROOT)), sha256=sha(read(path)), byteCount=len(read(path)))
                                     for role, path in files.items() if path.parent == directory]
    else:
        mutant = mutate_pdf(case["files"]["published.pdf"], directory / "mutant.pdf", v, kind)
        checks, detail = compare_structure(cache["source"], pdf_reader(mutant), v)
        rasters = renders(mutant, directory, "mutant", lock)
        # The witness compares to ACTUAL normal bytes, never to a mutant-derived
        # reference. Both DPI/view and all pages are retained per negative.
        witness = render_compare(cache["actualRasters"], rasters)
        result.update(mutantSHA256=sha(read(mutant)), mutantPath=str(mutant.relative_to(ROOT)),
                      structure=detail, normalVsMutantPixels=witness)
        if kind in ("distinct-identical-page2-Shared", "distinct-identical-page2-Unused"):
            need(all(x["passed"] for x in witness), "ALIAS_MUTANT_PIXEL_IDENTITY_WITNESS_REQUIRED")
        if kind == "only-other-Do-moved":
            need(checks.passed("INTENDED_CHOSEN_OCCURRENCE"), "OTHER_DO_MUTANT_MUST_PRESERVE_CHOSEN")
    rows = [x for x in checks.rows if x["predicate"] == target]
    need(len(rows) == 1, "NAMED_NEGATIVE_PREDICATE_NOT_RUN")
    result.update(status="PASS" if rows[0]["passed"] is False else "FAIL", namedPredicateRejected=rows[0]["passed"] is False,
                  predicates=checks.rows, failedPredicates=[x["predicate"] for x in checks.rows if not x["passed"]])
    return result


def counts(rows):
    return {status: sum(x["status"] == status for x in rows) for status in ("PASS", "FAIL", "UNRUN", "SKIP")}


def configure_consumers():
    # Existing exact lock must be verified BEFORE pypdf/Pillow/consumer imports.
    need(sys.flags.isolated == 1, "PINNED_ISOLATED_INTERPRETER_REQUIRED")
    for path, expected in PINS.items():
        item = ROOT / path
        need(item.is_file() and not item.is_symlink() and sha(item.read_bytes()) == expected, "CLOSED_NATIVE_CHECKER_TOOLCHAIN_PIN:" + path)
    loader = runpy.run_path(str(ROOT / "Tests/Tools/verify-output.py"), run_name="t038_image_toolchain_gate")
    lock = loader["check_toolchain"]()
    from pypdf import overwrite_configuration
    from PIL import Image
    overwrite_configuration(maximum_declared_stream_length=CAP, array_based_stream_maximum_output_length=CAP,
                            array_maximum_element_count=512, dictionary_maximum_element_count=128,
                            zlib_maximum_output_length=CAP, zlib_maximum_recovery_input_length=CAP,
                            stream_decoding_work_maximum_length=8*CAP, stream_parsing_work_maximum_count=16000,
                            stream_filters_maximum_length=4, page_tree_maximum_depth=8, page_tree_maximum_entries=128,
                            page_tree_maximum_page_entries=512, image_maximum_buffer_size=CAP,
                            flate_maximum_columns=400, flate_maximum_row_length=1600,
                            jbig2dec_binary=None, disable_legacy_handling=True)
    Image.MAX_IMAGE_PIXELS = 160000
    # Bounds cover this 2x2/200pt profile; never a host/global configuration edit.
    soft, hard = resource.getrlimit(resource.RLIMIT_FSIZE)
    limit = 16*CAP if hard == resource.RLIM_INFINITY else min(16*CAP, hard)
    resource.setrlimit(resource.RLIMIT_FSIZE, (limit, hard))
    return lock


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    output = owned(args.output, exists=False)
    need(not output.exists() and output.parent.is_dir(), "NEW_OWNED_OUTPUT_ROOT_REQUIRED")
    output.mkdir(mode=0o700)
    report = dict(schemaVersion=1, scope="T038 closed IMAGE independent development-only checker", allQ2Accepted=False,
                  status="FAIL", checkerSHA256=sha(Path(__file__).read_bytes()), manifestSHA256=None,
                  closeNativeFixtureAndToolPins=PINS, limits=LIMITS,
                  nativeOutcome="UNASSESSED: actual complete image-family-native-green.xcresult must be judged separately; receipts are not XCTest PASS",
                  variantDenominator=11, baseCaseDenominator=7, negativeDenominator=len(NEGATIVES),
                  positives=[dict(variant=v, status="UNRUN") for v in METHODS],
                  negatives=[dict(variant=v, mutation=k, intendedPredicate=t, status="UNRUN") for v, k, t in NEGATIVES])
    cache = {}
    try:
        lock = configure_consumers()
        report["consumerPins"] = dict(lockSHA256=PINS["Tests/Tools/toolchain-lock.json"], pythonVersion=sys.version,
                                       distributions=[dict(name=x["name"], version=x["version"]) for x in lock["pythonDistributions"]],
                                       executables=lock["executables"], nativeLibraries=lock["nativeLibraries"], checkToolchain="PASS")
        cases, controls = load_manifest(args.manifest)
        report.update(manifestSHA256=sha(read(args.manifest)), controls=controls)
        for i, v in enumerate(METHODS):
            directory = output / v
            directory.mkdir()
            try:
                report["positives"][i], cache[v] = run_case(v, cases[v], directory, lock)
            except Exception as error:
                report["positives"][i] = dict(variant=v, status="FAIL", errorType=type(error).__name__, error=str(error),
                                               failure="consumer/profile/infrastructure exception; never a calibrated rejection")
            print(v + ": " + report["positives"][i]["status"], flush=True)
        normals = {x["variant"]: x for x in report["positives"]}
        negatives_dir = output / "qa-negatives"
        negatives_dir.mkdir()
        for i, (v, kind, target) in enumerate(NEGATIVES):
            if normals[v]["status"] != "PASS":
                report["negatives"][i]["reason"] = "UNRUN: corresponding actual normal case failed; no negative acceptance"
                continue
            directory = negatives_dir / (str(i+1).zfill(2) + "-" + v + "-" + kind)
            directory.mkdir()
            try:
                report["negatives"][i] = run_negative(v, kind, target, cases[v], normals[v], cache[v], directory, lock)
            except Exception as error:
                report["negatives"][i].update(status="FAIL", errorType=type(error).__name__, error=str(error),
                                              failure="constructor/profile/infrastructure exception; intended named rejection NOT certified")
        report["status"] = "PASS" if all(x["status"] == "PASS" for x in report["positives"] + report["negatives"]) else "FAIL"
    except Exception as error:
        report["setupFailure"] = dict(errorType=type(error).__name__, error=str(error))
    report["positiveCounts"] = counts(report["positives"])
    report["negativeCounts"] = counts(report["negatives"])
    report["negativeCountsByVariant"] = {v: counts([x for x in report["negatives"] if x["variant"] == v]) for v in METHODS}
    # Explicit per extraction format counts; no combined failure hides an unrun
    # PNG/JPEG decoder predicate. Missing/skipped/unrun never count as accepted.
    report["extractionNegativeCounts"] = {v: dict(planned=sum(x[0] == v for x in NEGATIVES), **report["negativeCountsByVariant"][v])
                                          for v in ("extract-png", "extract-jpeg")}
    with (output / "report.json").open("x") as target:
        json.dump(report, target, indent=2, sort_keys=True, allow_nan=False)
        target.write("\n")
    print(json.dumps(dict(status=report["status"], allQ2Accepted=False, positives=report["positiveCounts"], negatives=report["negativeCounts"],
                          report=str((output / "report.json").relative_to(ROOT))), sort_keys=True))
    return 0 if report["status"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
