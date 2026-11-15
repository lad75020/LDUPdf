#!/usr/bin/env python3
"""Unshipped closed T038 LINK/ATTACH checker. Source authoring: UNRUN.

Parent AFTER author exit:
 .hermes/qa-tools/bin/python -I Tests/Tools/verify-link-attachment-roundtrip.py \
 --manifest Documentation/Evidence/T038/link-attachment-native-attachments/manifest.json \
 --output Documentation/Evidence/T038/link-attachment-forensics-r1

No native imports, adoption, extraction API or arbitrary PDF input. Source-only
references; actual published copies are used only as actuals and QA mutants.
The pinned old checker is loaded only for check_toolchain, before PDF consumers.
Native outcomes are NOT_INFERRED; receipt phases never establish XCTest PASS.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import io
import json
import logging
import math
from pathlib import Path
import re
import resource
import runpy
import struct
import subprocess
import sys
import tempfile
import unicodedata
import warnings

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
EVIDENCE = ROOT / "Documentation/Evidence/T038"
EXPORT = EVIDENCE / "link-attachment-native-attachments"
CAP = 2 * 1024 * 1024
MANIFEST_SHA = "9a8920c04ce9f2d2fde9b49c2356b627b7237117ff2f39729ab927a8952192b1"
PINS = {
    "Tests/Tools/verify-output.py": "2e81171357df060d34887e879e62997dde760755b4e1b89cd59f6b4bb2338476",
    "Tests/Tools/toolchain-lock.json": "fe8bfed642f14dd14f29c6e8b68cbd000a49a0ed17de7493f929d186c2909566",
    "Native/LDUPdf/LDUPdfTests/Fixtures/T038/T038LinkAttachmentRoundTripFixture.swift": "56a3e7ffe2fdef0ce65e6cf2311befecde2060357f4fba4601297c96ecfdd2fb",
    "Native/LDUPdf/LDUPdfTests/Integration/EditingLinkAttachmentRoundTripTests.swift": "43e062d105b82586d20e1e255c63d1b9da1d91d402da0beecd934e94467b1fa9",
}
METHODS = {
    "webAddHTTP": "testQ2WebAddHTTPPublishesReopens",
    "webAddHTTPS": "testQ2WebAddHTTPSPublishesReopens",
    "webChange": "testQ2WebChangeHTTPToHTTPSPublishesReopens",
    "webRemove": "testQ2WebRemoveCurrentOnlyPublishesReopens",
    "internalAddFit": "testQ2InternalAddFitPublishesReopens",
    "internalAddXYZ": "testQ2InternalAddXYZNullZoomPublishesReopens",
    "internalChangeFit": "testQ2InternalChangeFitToFitPublishesReopens",
    "internalChangeXYZ": "testQ2InternalChangeXYZToXYZPublishesReopens",
    "internalRemoveFit": "testQ2InternalRemoveFitPublishesReopens",
    "internalRemoveXYZ": "testQ2InternalRemoveXYZPublishesReopens",
    "attachmentAdd": "testQ2AttachmentAddUnicodeBinaryPublishesReopens",
    "attachmentRemove": "testQ2AttachmentRemoveCurrentOnlyPublishesReopens",
    "attachmentChange": "testQ2AttachmentChangeExplicitRemoveThenNewSelectionAddTwoSavedRevisions",
    "attachmentSecondAddStale": "testQ2AttachmentSecondAddWithLegalR0ResourceRefusesAndKeepsSavedR1Removal",
    "filenameGuard": "testQ2InvalidAttachmentFilenameConstructorRefusesWithoutNativeStage",
    "uriGuard": "testQ2UnsafeURIHostAdmissionRefusesWithoutWorkerCommitOrPublication",
}
POSITIVES = tuple(list(METHODS)[:13])
FAILURE = "attachmentSecondAddStale"
GUARDS = ("filenameGuard", "uriGuard")
A_NAME, B_NAME, KEEP_NAME = "Résumé日本語.bin", "Nouveau資料-B.bin", "Conservé日本語.bin"
A = bytes([0, 1, 2, 255, 10, 13, 37, 80, 68, 70])
B = bytes([255, 0, 66, 45, 84, 48, 51, 56, 13, 10, 128, 7])
KEEP = bytes([55, 0, 255, 75, 69, 69, 80, 10])
INK = b"q 0.2 0.4 0.6 rg 20 20 30 30 re f Q\nq 0 0 1 rg 10 60 20 20 re f Q\n"
NOTE = b"q 1 1 0 rg 0 0 20 20 re f Q\n"
UNUSED = b"q 0 1 0 rg 0 0 2 2 re f Q\n"
OLD_URI = "https://example.com/old"
OTHER_URI = "https://example.net/retained?q=keep#anchor"
NATIVE_OUTCOME = "NOT_INFERRED: consult link-attachment-native-green.xcresult independently; receipt phase is not XCTest PASS"
LIMITS = [
    "Closed 13-positive-variant, 9-base-ID LINK/ATTACH profile only. AllQ2Accepted=false; no T038/story/release acceptance.",
    "Native XCTest, worker pixels/signing/isolation/deadline/cancel/TCC are not proved by this consumer or receipts.",
    "pypdf 7.0.1 StreamObject._data is an explicitly pinned internal read of stored encoded bytes; decoded bytes are separate.",
    "Semantic graph and encoded payload conservation, exact decoded filename UTF-16 and within-document alias association; no cross-document object-number equality.",
    "Lexical spelling, xref offsets, original Length spelling and arbitrary unreachable objects/history bytes are outside the claim. Removal is association removal, not secure erasure.",
    "Full RGB both pages at 72/144 DPI with canonical annotations ON, no AP synthesized for selected targets. No tolerance/masks or native DISPLAY marker used as external reference.",
    "Poppler saved-file icon fidelity is an independent gate; source-only authoring does not establish it. Any reference mismatch remains FAIL for diagnosis.",
    "Source contains no page text. Independent stable no-page-text extraction is a bounded control, not proof of other properties.",
    "Private SaveCopy publisher receipt is not exposed; actual canonical/published bytes and reported save/reopen observations are checked honestly.",
]


class ProfileError(ValueError):
    pass


def need(value, code):
    if not value:
        raise ProfileError(code)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def owned(path, exists=True):
    path = Path(path).absolute()
    need(".." not in path.parts, "PATH_TRAVERSAL")
    for p in [path, *path.parents]:
        need(not p.is_symlink(), "SYMLINK_REFUSED")
    result = path.resolve(strict=exists)
    need(result.is_relative_to(EVIDENCE.resolve()) and result != EVIDENCE.resolve(), "OWNED_EVIDENCE_PATH")
    return result


def read(path):
    path = owned(path)
    need(path.is_file() and 0 < path.stat().st_size <= CAP, "INPUT_CAP")
    data = path.read_bytes()
    need(0 < len(data) <= CAP, "INPUT_CAP")
    return data


def json_data(data):
    def pairs(items):
        result = {}
        for k, v in items:
            need(k not in result, "DUPLICATE_JSON_KEY")
            result[k] = v
        return result
    value = json.loads(data, object_pairs_hook=pairs,
                       parse_constant=lambda _: (_ for _ in ()).throw(ProfileError("NONFINITE_JSON")))
    def walk(x, depth=0):
        need(depth <= 32, "JSON_DEPTH")
        if isinstance(x, (list, dict)):
            need(len(x) <= 1024, "JSON_CONTAINER_CAP")
            for v in (x.values() if isinstance(x, dict) else x):
                walk(v, depth+1)
        if isinstance(x, str):
            need(len(x) <= 8192, "JSON_STRING_CAP")
        if isinstance(x, float):
            need(math.isfinite(x), "NONFINITE_JSON")
    walk(value)
    return value


def stages(v):
    if v == "attachmentChange":
        return ("R1-removal", "R2-replacement-addition")
    return ("R1-removal",) if v == FAILURE else ("R1-committed",)


def roles(v):
    if v in GUARDS:
        prefix = "filename" if v == "filenameGuard" else "URI"
        return {prefix + "-refusal.json", prefix + "-control-SOURCE.pdf"}
    result = {"SOURCE.pdf", "SOURCE-native-page1.rgba", "SOURCE-native-page2.rgba", "receipt.json"}
    for stage in stages(v):
        result.update(stage + suffix for suffix in ("-CANONICAL.pdf", "-ACTUAL-published-reread.pdf", "-native-page1.rgba", "-native-page2.rgba"))
    if v.startswith("attachment"):
        result.add("fixture-owned-A-payload.bin")
    if v == "attachmentAdd":
        result.add("A-selected-at-R0-payload.bin")
    if v == "attachmentChange":
        result.add("B-selected-after-R1-payload.bin")
    if v == FAILURE:
        result.update({"B-selected-at-R0-payload.bin", "FAILED-SECOND-ADD-current-R1.pdf"})
    return result


def family_case(v):
    family = "ATTACH" if v.startswith("attachment") else "INTERNAL" if v.startswith("internal") else "WEB"
    action = "REMOVE" if "Remove" in v else "ADD" if "Add" in v and v != FAILURE else "CHANGE"
    return "Q2-" + family + "-" + action


def load_manifest(path):
    path = owned(path)
    need(path == EXPORT / "manifest.json", "EXACT_EXPORT_PATH")
    data = read(path)
    need(sha(data) == MANIFEST_SHA, "EXACT_EXPORT_MANIFEST_SHA")
    manifest = json_data(data)
    need(isinstance(manifest, list) and len(manifest) == len(METHODS), "EXACT_16_METHOD_SET")
    cases, used, identifiers = {}, set(), set()
    uuid = r"[A-F0-9]{8}(?:-[A-F0-9]{4}){3}-[A-F0-9]{12}"
    for record in manifest:
        need(set(record) == {"attachments", "testIdentifier", "testIdentifierURL"}, "MANIFEST_FIELDS")
        tid = record["testIdentifier"]
        found = [v for v, m in METHODS.items() if tid == "EditingLinkAttachmentRoundTripTests/" + m + "()"]
        need(len(found) == 1 and tid not in identifiers, "UNKNOWN_OR_DUPLICATE_METHOD")
        identifiers.add(tid)
        v = found[0]
        need(record["testIdentifierURL"] == "test://com.apple.xcode/LDUPdf/LDUPdfTests/EditingLinkAttachmentRoundTripTests/" + METHODS[v], "METHOD_URL")
        need(len(record["attachments"]) == len(roles(v)), "EXACT_ROLE_DENOMINATOR")
        files, inventory = {}, []
        prefix = "T038-link-attachment-" + ("webAddHTTP" if v in GUARDS else v) + "-"
        for item in record["attachments"]:
            need(set(item) == {"configurationName", "deviceId", "deviceName", "exportedFileName", "isAssociatedWithFailure", "suggestedHumanReadableName", "timestamp"}, "ATTACHMENT_FIELDS")
            match = re.fullmatch(re.escape(prefix) + r"(.+)_0_" + uuid + r"\.(pdf|json|rgba|bin)", item["suggestedHumanReadableName"])
            need(match is not None, "ATTACHMENT_ROLE_NAME")
            role = match[1] + "." + match[2]
            filename = item["exportedFileName"]
            ext = r"\." + match[2] if match[2] in ("pdf", "json") else ""
            need(re.fullmatch(uuid + ext, filename) is not None, "EXPORT_FILENAME")
            need(filename not in used and role in roles(v) and role not in files, "UNKNOWN_DUPLICATE_ROLE_OR_FILE")
            need(item["isAssociatedWithFailure"] is False, "FAILURE_ATTACHMENT")
            need(item["configurationName"] == "Test Scheme Action" and item["deviceId"] == "00006041-000A104134A1801C" and item["deviceName"] == "My Mac", "EXPORT_DEVICE")
            used.add(filename)
            artifact = owned(path.parent / filename)
            content = read(artifact)
            if role.endswith(".rgba"):
                need(len(content) == 300*400*4, "NATIVE_TILE_SIZE_ONLY_NOT_PIXEL_PROOF")
            files[role] = artifact
            inventory.append(dict(role=role, filename=prefix+role, sha256=sha(content), byteCount=len(content)))
        need(set(files) == roles(v), "MISSING_ROLE")
        receipt_role = next(x for x in files if x.endswith("refusal.json")) if v in GUARDS else "receipt.json"
        receipt = json_data(read(files[receipt_role]))
        if v not in GUARDS:
            expected = [x for x in inventory if x["role"] != "receipt.json"]
            observed = receipt["artifacts"]
            need(len(observed) == len(expected) and len({x["role"] for x in observed}) == len(expected), "RECEIPT_INVENTORY_DENOMINATOR")
            need(sorted(observed, key=lambda x:x["role"]) == sorted(expected, key=lambda x:x["role"]), "RECEIPT_ACTUAL_ARTIFACT_INVENTORY")
            need(receipt["schemaVersion"] == 1 and receipt["caseID"] == family_case(v) and receipt["variantID"] == family_case(v)+"/"+v, "CASE_VARIANT_BINDING")
            need(receipt["nativeTestIdentifier"] == "LDUPdfTests/"+tid, "RECEIPT_METHOD_BINDING")
        need(receipt["allQ2Accepted"] is False, "ALL_Q2_MUST_REMAIN_FALSE")
        cases[v] = dict(files=files, receipt=receipt, method=tid, inventory=inventory)
    need(set(cases) == set(METHODS) and len(used) == 128, "COMPLETE_16_RECORD_128_ATTACHMENT_SET")
    need({p.name for p in EXPORT.iterdir()} == used | {"manifest.json"}, "NO_UNMANIFESTED_EXPORT_FILES")
    return cases


def raw(obj, key):
    return obj.raw_get(key) if key in obj else None


def deref(obj):
    return obj.get_object() if hasattr(obj, "get_object") else obj


def refkey(obj):
    from pypdf.generic import IndirectObject
    return (obj.idnum, obj.generation) if isinstance(obj, IndirectObject) else None


class Graph:
    """Bounded joint-root walk: value-equal clones do not erase shared identity."""
    def __init__(self, pdf):
        self.pages = {refkey(p.indirect_reference): i for i, p in enumerate(pdf.pages)}
        self.seen, self.active, self.references = {}, set(), []
        self.nodes, self.bytes = 0, 0

    def freeze(self, value, path="$", depth=0):
        from pypdf.generic import (IndirectObject, StreamObject, DictionaryObject, ArrayObject,
                                   TextStringObject, ByteStringObject, NameObject, BooleanObject, NullObject)
        self.nodes += 1
        need(self.nodes <= 12000 and depth <= 24, "IR_GRAPH_BUDGET")
        if isinstance(value, IndirectObject):
            key = refkey(value)
            self.references.append(dict(path=path, objectNumber=key[0], generation=key[1]))
            if key in self.pages:
                return ["page", self.pages[key]]
            need(key not in self.active, "IR_UNEXPECTED_CYCLE")
            if key in self.seen:
                return ["alias", self.seen[key]]
            self.seen[key] = path
            self.active.add(key)
            result = ["indirect", self.freeze(value.get_object(), path, depth+1)]
            self.active.remove(key)
            return result
        if isinstance(value, StreamObject):
            encoded = value._data  # Explicit pinned pypdf 7.0.1 INTERNAL stored bytes.
            decoded = value.get_data()
            need(isinstance(encoded, bytes) and isinstance(decoded, bytes) and max(len(encoded), len(decoded)) <= CAP, "IR_STREAM_CAP")
            self.bytes += len(encoded)+len(decoded)
            need(self.bytes <= CAP*8, "IR_GRAPH_BYTE_CAP")
            return ["stream", self.freeze(dict(value), path+"/dict", depth+1),
                    [sha(encoded), len(encoded), sha(decoded), len(decoded)]]
        if isinstance(value, (DictionaryObject, dict)):
            need(len(value) <= 128, "IR_DICT_CAP")
            return ["dict", [[str(k), self.freeze(v, path+"/"+str(k), depth+1)]
                             for k,v in sorted(value.items(), key=lambda x:str(x[0]))]]
        if isinstance(value, (ArrayObject, list, tuple)):
            need(len(value) <= 512, "IR_ARRAY_CAP")
            return ["array", [self.freeze(v, path+"/"+str(i), depth+1) for i,v in enumerate(value)]]
        if isinstance(value, (TextStringObject, ByteStringObject)):
            return ["string-raw", value.original_bytes.hex()]
        if isinstance(value, NameObject):
            return ["name", str(value)]
        if isinstance(value, BooleanObject):
            return ["bool", value.value]
        if isinstance(value, NullObject) or value is None:
            return ["null"]
        if isinstance(value, (int, float)):
            need(math.isfinite(float(value)), "IR_NONFINITE")
            return ["number", float(value)]
        raise ProfileError("IR_UNKNOWN_TYPE")


def frozen(pdf, value):
    return Graph(pdf).freeze(value)


def subset(obj, excluded=()):
    return {k:v for k,v in obj.items() if k not in excluded}


def roots(pdf):
    catalog = pdf.trailer["/Root"]
    tree = catalog["/Pages"]
    return dict(trailer=subset(pdf.trailer, ("/Root", "/Info", "/Size")),
                info=raw(pdf.trailer, "/Info"), catalog=subset(catalog, ("/Pages",)),
                tree=subset(tree, ("/Kids",)),
                pages=[subset(p, ("/Parent",)) for p in pdf.pages])


def pdf_reader(path):
    from pypdf import PdfReader
    data = read(path)
    need(data.startswith(b"%PDF-1.") and data.rstrip().endswith(b"%%EOF"), "IR_PDF_MAGIC_EOF")
    need(len(re.findall(rb"\b\d+\s+\d+\s+obj\b", data)) <= 128, "IR_OBJECT_CAP")
    with warnings.catch_warnings():
        warnings.simplefilter("error")
        pdf = PdfReader(io.BytesIO(data), strict=True)
        need(not pdf.is_encrypted and "/Encrypt" not in pdf.trailer, "IR_UNENCRYPTED_ONLY")
        need(0 < int(pdf.trailer["/Size"]) <= 128 and len(pdf.pages) == 2, "IR_XREF_PAGE_CAP")
        need(sum(len(v) for v in pdf.xref.values()) <= 128 and len(pdf.xref_objStm) <= 128, "IR_XREF_CAP")
        tree = pdf.trailer["/Root"]["/Pages"]
        need(len(tree["/Kids"]) == 2 and [refkey(x) for x in tree["/Kids"]] == [refkey(p.indirect_reference) for p in pdf.pages], "IR_LITERAL_PAGE_TREE")
        frozen(pdf, roots(pdf))  # Before any external render/text consumer.
        return pdf


def annots(pdf, page=0):
    return list(pdf.pages[page].get("/Annots", []))


def rect(v):
    return [20, 300, 40, 320] if v.startswith("attachment") else [70, 160, 170, 190]


def selected(pdf, v):
    return [deref(x) for x in annots(pdf) if list(deref(x).get("/Rect", [])) == rect(v)]


def source_target(v):
    if v == "webChange":
        return ("web", "http://example.org/selected?q=old#before")
    if v == "webRemove":
        return ("web", "https://example.org/selected?q=old#before")
    if v in ("internalChangeFit", "internalRemoveFit"):
        return ("fit", 1)
    if v in ("internalChangeXYZ", "internalRemoveXYZ"):
        return ("xyz", 1, 25, 350)
    if v in ("attachmentRemove", "attachmentChange", FAILURE):
        return ("attachment", A_NAME, A)
    return None


def target(v, stage, case):
    if stage == "R1-removal" or "Remove" in v:
        return None
    if v == "webAddHTTP":
        return ("web", "http://example.org/selected?q=1#two")
    if v in ("webAddHTTPS", "webChange"):
        return ("web", "https://example.org/selected?q=2#three")
    if v == "internalAddFit":
        return ("fit", 1)
    if v == "internalChangeFit":
        return ("fit", 0)
    if v == "internalAddXYZ":
        return ("xyz", 1, 25, 350)
    if v == "internalChangeXYZ":
        return ("xyz", 0, 30, 250)
    role = "A-selected-at-R0" if v == "attachmentAdd" else "B-selected-after-R1"
    return ("attachment", units_text(case["receipt"][role]["selectedURLBasenameUTF16"]), A if v == "attachmentAdd" else B)


def utf16(value):
    need(isinstance(value, str), "FILENAME_STRING_REQUIRED")
    data = value.encode("utf-16-be", errors="strict")
    return list(struct.unpack(">"+"H"*(len(data)//2), data))


def units_text(units):
    need(isinstance(units, list) and 0 < len(units) <= 128 and all(type(x) is int and 0 <= x <= 65535 for x in units), "FILENAME_UTF16_INPUT_ARRAY")
    return struct.pack(">"+"H"*len(units), *units).decode("utf-16-be", errors="strict")


def filename(value):
    return (isinstance(value, str) and 0 < len(value) <= 128 and not value.startswith(".")
            and all(x not in value for x in ("/", "\\", ":", "\x00", "%"))
            and all(ord(x) >= 32 for x in value))


def text_value(value):
    from pypdf.generic import TextStringObject
    need(isinstance(value, TextStringObject), "PDF_DECODED_TEXT_STRING_REQUIRED")
    return str(value)


def invisible(annotation):
    if "/Border" in annotation:
        return "/BS" not in annotation and list(annotation["/Border"]) == [0,0,0]
    return "/BS" in annotation and set(annotation["/BS"]) == {"/W"} and annotation["/BS"]["/W"] == 0


def attachment_checks(annotation, expected, source=False):
    from pypdf.generic import NumberObject
    fs = deref(annotation.get("/FS"))
    need(isinstance(fs, dict), "IR_FILESPEC_REQUIRED")
    ef = deref(fs.get("/EF"))
    need(isinstance(ef, dict) and "/F" in ef and "/UF" in ef, "IR_EMBEDDED_PAIR_REQUIRED")
    f_ref, uf_ref = raw(ef, "/F"), raw(ef, "/UF")
    stream = deref(f_ref)
    need(hasattr(stream, "get_data"), "IR_EMBEDDED_STREAM_REQUIRED")
    payload = stream.get_data()
    units = utf16(expected[1])
    actual_f, actual_uf = text_value(fs.get("/F")), text_value(fs.get("/UF"))
    params = stream.get("/Params", {})
    return {
        "SELECTED_FILENAME_UTF16": utf16(actual_uf) == units and (source or utf16(actual_f) == units),
        "SELECTED_FILENAME_SAFE": filename(actual_f) and filename(actual_uf),
        "SELECTED_EF_SAME_REAL_STREAM": refkey(f_ref) is not None and refkey(f_ref) == refkey(uf_ref),
        "SELECTED_EMBEDDED_PAYLOAD": payload == expected[2],
        "SELECTED_EMBEDDED_SIZE": isinstance(params.get("/Size"),NumberObject) and params.get("/Size") == len(expected[2]) == len(payload),
        "SELECTED_FILESPEC_SHAPE": fs.get("/Type") == "/Filespec" and set(fs) == {"/Type", "/F", "/UF", "/EF"} and set(ef) == {"/F", "/UF"}
            and stream.get("/Type") == "/EmbeddedFile" and set(params) == {"/Size"} and set(stream) == {"/Type", "/Params"}
            and refkey(raw(annotation,"/FS")) is not None,
    }


def target_checks(pdf, v, expected, source=False):
    from pypdf.generic import NullObject, IndirectObject
    found = selected(pdf, v)
    checks = {"SELECTED_ASSOCIATION_COUNT": len(found) == (0 if expected is None else 1)}
    if expected is None or len(found) != 1:
        return checks
    a = found[0]
    checks["SELECTED_NO_AP_OR_ACTIVE_CHAIN"] = not any(k in a for k in ("/AP", "/AA", "/Next"))
    checks["SELECTED_LITERAL_RECT_TYPE"] = list(a.get("/Rect", [])) == rect(v) and a.get("/Type") in (None, "/Annot")
    if expected[0] == "attachment":
        checks["SELECTED_SUBTYPE"] = a.get("/Subtype") == "/FileAttachment" and a.get("/Type") == "/Annot" and "/A" not in a and "/Dest" not in a
        checks.update(attachment_checks(a, expected, source))
        allowed = {"/Type", "/Subtype", "/Rect", "/FS"} | ({"/Contents"} if source else {"/F"})
        checks["SELECTED_CLOSED_FIELDS"] = set(a) == allowed and (source or a.get("/F") == 4)
    else:
        checks["SELECTED_SUBTYPE"] = a.get("/Subtype") == "/Link"
        checks["SELECTED_ZERO_BORDER"] = invisible(a)
        allowed = {"/Type", "/Subtype", "/Rect", "/Border", "/BS", "/A", "/Dest", "/F"}
        if source_target(v) is not None:
            allowed.update({"/Contents", "/NM"})
        checks["SELECTED_CLOSED_FIELDS"] = set(a) <= allowed and ("/F" not in a or a["/F"] == 4)
        if expected[0] == "web":
            action = a.get("/A", {})
            checks["SELECTED_URI_VALUE"] = action.get("/URI") == expected[1]
            checks["SELECTED_URI_SCHEME"] = isinstance(action.get("/URI"), str) and re.match(r"^https?://[^/]+", str(action.get("/URI"))) is not None
            checks["SELECTED_ACTION_SHAPE"] = set(action) == {"/S", "/URI"} and action.get("/S") == "/URI" and "/Dest" not in a
        else:
            dest = a.get("/Dest", [])
            checks["SELECTED_LOCAL_DEST_SHAPE"] = "/A" not in a and len(dest) == (2 if expected[0] == "fit" else 5)
            checks["SELECTED_DEST_REAL_PAGE_REF"] = bool(dest) and isinstance(dest[0], IndirectObject) and refkey(dest[0]) == refkey(pdf.pages[expected[1]].indirect_reference)
            checks["SELECTED_DEST_MODE"] = len(dest) >= 2 and dest[1] == ("/Fit" if expected[0] == "fit" else "/XYZ")
            if expected[0] == "xyz":
                checks["SELECTED_XYZ_COORDINATES"] = len(dest) == 5 and list(dest[2:4]) == list(expected[2:4])
                checks["SELECTED_XYZ_NULL_ZOOM"] = len(dest) == 5 and isinstance(dest[4], NullObject)
    return checks


def unused_ref(pdf, page):
    return raw(pdf.pages[page]["/Resources"]["/XObject"], "/Unused")


def note(pdf):
    return deref(annots(pdf)[1])


def retained_roots(pdf, v):
    r = roots(pdf)
    r["pages"] = [subset(p, ("/Parent", "/Annots")) for p in pdf.pages]
    r["annotations"] = [[x for x in annots(pdf,i) if not (i == 0 and list(deref(x).get("/Rect", [])) == rect(v))] for i in range(2)]
    return r


def compare_structure(source, candidate, v, expected):
    c = target_checks(candidate, v, expected)
    for p in (source, candidate):
        need(len(annots(p)) <= 5 and len(annots(p,1)) == 1, "IR_ANNOTATION_CAP")
        need(all(refkey(x) is not None for i in range(2) for x in annots(p,i)), "IR_REAL_ANNOTATION_REFERENCES")
    c["SELECTED_ANNOTATION_SLOT_ORDER"] = expected is None or (bool(annots(candidate)) and list(deref(annots(candidate)[-1]).get("/Rect",[])) == rect(v))
    c["GLOBAL_SHARED_CONTENTS_REF"] = refkey(raw(candidate.pages[0], "/Contents")) is not None and refkey(raw(candidate.pages[0], "/Contents")) == refkey(raw(candidate.pages[1], "/Contents"))
    c["GLOBAL_UNUSED_REF"] = refkey(unused_ref(candidate,0)) is not None and refkey(unused_ref(candidate,0)) == refkey(unused_ref(candidate,1))
    ap = raw(note(candidate)["/AP"], "/N")
    c["GLOBAL_NOTE_AP_REF_ASSOCIATION"] = refkey(ap) is not None and refkey(ap) not in {refkey(unused_ref(candidate,0)), refkey(raw(candidate.pages[0], "/Contents"))}
    br, ar = retained_roots(source,v), retained_roots(candidate,v)
    c["RETAINED_GLOBAL_GRAPH_TOPOLOGY"] = frozen(source, br) == frozen(candidate, ar)
    for key, pred in (("info", "RETAINED_INFO"), ("catalog", "RETAINED_CATALOG"), ("trailer", "RETAINED_TRAILER_IDS"), ("tree", "RETAINED_PAGE_TREE")):
        c[pred] = frozen(source, br[key]) == frozen(candidate, ar[key])
    c["RETAINED_GEOMETRY_PERMISSION_PAGE_PROPERTIES"] = all(frozen(source,subset(s,("/Annots","/Parent","/Contents","/Resources"))) == frozen(candidate,subset(a,("/Annots","/Parent","/Contents","/Resources"))) for s,a in zip(source.pages,candidate.pages))
    c["RETAINED_ENCODED_CONTENTS"] = all(frozen(source,raw(source.pages[i],"/Contents")) == frozen(candidate,raw(candidate.pages[i],"/Contents")) for i in range(2))
    c["RETAINED_RESOURCES_ENCODED"] = all(frozen(source,raw(source.pages[i],"/Resources")) == frozen(candidate,raw(candidate.pages[i],"/Resources")) for i in range(2))
    c["RETAINED_UNUSED_ENCODED"] = frozen(source,unused_ref(source,0)) == frozen(candidate,unused_ref(candidate,0))
    c["RETAINED_NOTE_AP_ENCODED"] = frozen(source,annots(source)[1]) == frozen(candidate,annots(candidate)[1])
    c["RETAINED_ANNOTATION_ORDER_PRIVATE_FIELDS"] = frozen(source,br["annotations"]) == frozen(candidate,ar["annotations"])
    c["NO_ACROFORM_OR_NEW_CATALOG_ACTION"] = "/AcroForm" not in candidate.trailer["/Root"] and not any(k in candidate.trailer["/Root"] for k in ("/OpenAction","/AA","/Names"))
    if expected and expected[0] != "attachment" and source_target(v) is not None and selected(candidate,v):
        c["SELECTED_IMPORTED_NON_TARGET_FIELDS"] = frozen(source,subset(selected(source,v)[0],("/A","/Dest"))) == frozen(candidate,subset(selected(candidate,v)[0],("/A","/Dest")))
    return c


def validate_source(pdf, v):
    """Literal source grammar, independent of Native observation/checker output."""
    need(all(target_checks(pdf,v,source_target(v),source=True).values()), "SOURCE_LITERAL_SELECTED_TARGET")
    need(all(list(p["/MediaBox"]) == [0,0,300,400] and list(p["/CropBox"]) == [0,0,300,400] and p["/Rotate"] == 0 for p in pdf.pages), "SOURCE_LITERAL_GEOMETRY")
    need(pdf.trailer["/Info"]["/Title"] == "T038 link attachment literal fixture" and pdf.trailer["/Info"]["/Author"] == "Synthetic" and pdf.trailer["/Info"]["/T035Private"] == "info-retained", "SOURCE_LITERAL_INFO")
    need(pdf.trailer["/Root"]["/T035Private"] == {"/Canary":"catalog-retained"} and "/AcroForm" not in pdf.trailer["/Root"], "SOURCE_LITERAL_CATALOG")
    need([x.original_bytes.hex() for x in pdf.trailer["/ID"]] == ["0011223344556677","8899aabbccddeeff"], "SOURCE_LITERAL_TRAILER_IDS")
    for i,p in enumerate(pdf.pages):
        s = p["/Contents"]
        need(s._data == s.get_data() == INK and s["/T038Private"] == "shared-content-retained", "SOURCE_LITERAL_CONTENTS")
        need(p["/T035Canary"] == ("selected-page" if i == 0 else "unselected-page"), "SOURCE_LITERAL_PAGE_CANARY")
        u = deref(unused_ref(pdf,i))
        need(u._data == u.get_data() == UNUSED and u["/T038Private"] == "unused-resource-retained" and list(u["/BBox"]) == [0,0,2,2], "SOURCE_LITERAL_UNUSED")
    need(refkey(raw(pdf.pages[0],"/Contents")) == refkey(raw(pdf.pages[1],"/Contents")) and refkey(unused_ref(pdf,0)) == refkey(unused_ref(pdf,1)), "SOURCE_LITERAL_GLOBAL_ALIAS")
    need(len(annots(pdf)) == (4 if source_target(v) else 3), "SOURCE_PAGE0_COUNT_ONLY")
    for i,uri in ((0,OLD_URI),(2,OTHER_URI)):
        a = deref(annots(pdf)[i])
        need(a["/A"] == {"/S":"/URI","/URI":uri} and invisible(a), "SOURCE_LITERAL_RETAINED_LINKS")
    n = note(pdf)
    ap = n["/AP"]["/N"]
    need(n["/Contents"] == "unrelated-note" and n["/T038Private"] == "note-retained" and list(n["/Rect"]) == [200,200,220,220], "SOURCE_LITERAL_NOTE")
    need(ap._data == ap.get_data() == NOTE and ap["/T038Private"] == "owned-note-AP" and list(ap["/BBox"]) == [0,0,20,20] and list(ap["/Matrix"]) == [1,0,0,1,0,0] and ap["/Resources"] == {}, "SOURCE_LITERAL_NOTE_AP")
    kept = deref(annots(pdf,1)[0])
    need(list(kept["/Rect"]) == [200,300,220,320] and "/AP" not in kept, "SOURCE_LITERAL_KEPT_ATTACHMENT")
    need(all(attachment_checks(kept,("attachment",KEEP_NAME,KEEP),source=True).values()) and kept["/FS"]["/F"] == "retained.bin", "SOURCE_LITERAL_KEPT_EF")
    if source_target(v) and v.startswith("attachment"):
        need(selected(pdf,v)[0]["/FS"]["/F"] == "sample.bin", "SOURCE_LITERAL_IMPORTED_F_FALLBACK")
    return {"SOURCE_LITERAL": True}


def rid(obj, key=None):
    value = obj[key] if key else obj
    need(isinstance(value, dict) and set(value) == {"rawValue"} and re.fullmatch(r"[A-F0-9-]{36}", value["rawValue"]) is not None, "RECEIPT_ID")
    return value["rawValue"]


def jobs_unchanged(value):
    return set(value) == {"before","after"} and type(value["before"]) is int and value["before"] >= 0 and value["before"] == value["after"]


def byte_claim(value, data, hash_key="sha256"):
    return value.get(hash_key) == sha(data) and type(value.get("byteCount")) is int and value["byteCount"] == len(data)


def swift_target(expected):
    if expected is None:
        return None
    kind = expected[0]
    if kind == "web":
        return {"web":{"_0":expected[1]}}
    if kind == "fit":
        return {"fit":{"_0":expected[1]}}
    if kind == "xyz":
        return {"xyz":{"_0":expected[1],"_1":expected[2],"_2":expected[3]}}
    return {"attachment":{"_0":expected[1],"_1":base64.b64encode(expected[2]).decode("ascii")}}


def resource_checks(case, v):
    r, files = case["receipt"], case["files"]
    c = {}
    names = {"attachmentAdd":("A-selected-at-R0",A_NAME,A),
             "attachmentChange":("B-selected-after-R1",B_NAME,B),
             FAILURE:("B-selected-at-R0",B_NAME,B)}
    if v.startswith("attachment"):
        c["FIXTURE_A_PAYLOAD_BYTES"] = read(files["fixture-owned-A-payload.bin"]) == A
    if v not in names:
        return c
    role, logical, payload = names[v]
    x = r[role]
    selected_name = units_text(x["selectedURLBasenameUTF16"])
    desc = x["descriptor"]
    # NFC is used ONLY for logical fixture intent, never serialized output names.
    c["RESOURCE_INPUT_UTF16_CAPTURE"] = (x["requestedFixtureUTF16"] == utf16(logical)
        and x["actualDescriptorUTF16"] == x["selectedURLBasenameUTF16"] == utf16(desc["fileName"])
        and unicodedata.normalize("NFC",selected_name) == logical and filename(selected_name)
        and x["logicalNameMatches"] is True
        and x["requestedAndSelectedExactUnitsDiffer"] is (x["requestedFixtureUTF16"] != x["selectedURLBasenameUTF16"]))
    expected_rev = rid(r["R1-removal"]["committedRevision"],"revisionID") if v == "attachmentChange" else rid(r["sourceSession"],"currentRevisionID")
    c["RESOURCE_ACTUAL_SELECTION_BINDING"] = (rid(x["binding"],"revisionID") == rid(x,"bindingCreationRevision") == expected_rev
        and rid(x["binding"],"sessionID") == rid(r["sourceSession"],"sessionID") and x["selectionRole"] == "sourceRead"
        and re.fullmatch(r"[A-F0-9-]{36}",x["selectionID"]) is not None)
    c["RESOURCE_ACTUAL_INPUT_PAYLOAD"] = read(files[role+"-payload.bin"]) == payload and byte_claim(x,payload) and desc["declaredBytes"] == len(payload)
    return c


def hit_checks(hits, session, rev, content_hash, v, expected):
    page_ids = session["pageIDs"]
    sid = rid(session,"sessionID")
    descriptions = [("oldRetainedLink",0,[50,100,150,130],("web",OLD_URI)),
                    ("otherRetainedLink",0,[180,100,260,130],("web",OTHER_URI)),
                    ("page2RetainedAttachment",1,[200,300,220,320],("attachment",KEEP_NAME,KEEP))]
    if expected:
        descriptions.append(("selected",0,rect(v),expected))
    need(set(hits) == {x[0] for x in descriptions} | (set() if expected else {"selectedAbsentAtLiteralPoint"}), "RECEIPT_EXACT_HIT_SET")
    passed = expected is not None or hits["selectedAbsentAtLiteralPoint"] is True
    for key, page, bounds, intent in descriptions:
        hit = hits[key]
        token = hit["selector"]["token"]
        page_id = rid(page_ids[page])
        fingerprint = sha(":".join((content_hash,sid,rev,page_id)).encode("utf-8"))
        quad = dict(lowerLeft=dict(x=bounds[0],y=bounds[1]),lowerRight=dict(x=bounds[2],y=bounds[1]),
                    upperRight=dict(x=bounds[2],y=bounds[3]),upperLeft=dict(x=bounds[0],y=bounds[3]))
        passed &= (rid(token,"sessionID") == sid and rid(token,"revisionID") == rev and rid(token,"pageID") == page_id
            and token["contentFingerprint"] == fingerprint and re.fullmatch("t035:annotation:"+str(page)+r":\d+",token["engineObjectLocator"]) is not None
            and token["boundingQuads"] == [quad] and hit["bounds"] == quad
            and hit["transform"] == dict(a=1,b=0,c=0,d=1,tx=0,ty=0))
        if intent[0] == "attachment":
            d = hit["payload"]["attachment"]["descriptor"]
            passed &= hit["kind"] == "attachment" and utf16(d["fileName"]) == utf16(intent[1]) and d["declaredBytes"] == len(intent[2])
        else:
            if intent[0] == "web":
                target_value = {"web":{"url":intent[1]}}
            else:
                anchor = {"pageID":page_ids[intent[1]]}
                anchor.update({"kind":"fit"} if intent[0] == "fit" else {"point":{"x":intent[2],"y":intent[3]}})
                target_value = {"internal":{"anchor":anchor}}
            passed &= hit["kind"] == "link" and hit["payload"]["link"]["descriptor"]["target"] == target_value
    return bool(passed)


def receipt_checks(case, v):
    r, files = case["receipt"],case["files"]
    source_data = read(files["SOURCE.pdf"])
    s = r["sourceSession"]
    sid, r0 = rid(s,"sessionID"),rid(s,"currentRevisionID")
    pids = s["pageIDs"]
    need(len(pids) == 2 and rid(pids[0]) != rid(pids[1]), "RECEIPT_PAGE_IDS")
    c = resource_checks(case,v)
    c["RECEIPT_SOURCE_UNCHANGED"] = byte_claim(r["sourceAfter"],source_data) and r["sourceAfter"]["unchanged"] is True and s["sourceIdentity"]["contentHash"] == sha(source_data)
    c["RECEIPT_OWNER_PERMISSIONS"] = s["permissionSnapshot"] == dict(authenticatedRole="owner",canAnnotate=True,canCopy=True,canEdit=True,canFill=True,canPrint=True,canSign=True,encrypted=False,locked=False)
    c["RECEIPT_IMPORTED_VERIFIED_BYTES"] = len(s["revisions"]) == 1 and byte_claim(s["revisions"][0],source_data,"contentHash") and s["revisions"][0]["verificationState"] == "verified" and rid(s,"importedRevisionID") == r0 and s["dirty"] is False
    c["RECEIPT_SOURCE_HITS"] = hit_checks(r["sourceHits"],s,r0,sha(source_data),v,source_target(v))
    c["RECEIPT_LITERAL_SOURCE_INTENT"] = r["sourceLiteralTarget"] == swift_target(source_target(v))
    c["RECEIPT_DRAIN"] = r["workerDrained"] is True and r["cleanupUncertain"] is False
    c["PUBLISHER_PRIVATE_RECEIPT_HONESTLY_UNEXPOSED"] = r["publisherReceiptExposedBySaveCopy"] is False
    base_rev, base_data, base_target = r0,source_data,source_target(v)
    for stage in stages(v):
        x = r[stage]
        new = rid(x["committedRevision"],"revisionID")
        canonical = read(files[stage+"-CANONICAL.pdf"])
        published = read(files[stage+"-ACTUAL-published-reread.pdf"])
        intent = target(v,stage,case)
        command = x["command"]
        revision, delta, save = x["committedRevision"],x["delta"],x["save"]
        prefix = stage+":"
        c[prefix+"ACTUAL_CANONICAL_PUBLISHED_BYTES"] = canonical == published and canonical != base_data and byte_claim(revision,canonical,"contentHash") and byte_claim(save,published)
        c[prefix+"VERIFIED_REVISION_PARENT_TRIGGER"] = (new != base_rev and rid(revision,"parentRevisionID") == rid(x,"baseRevision") == base_rev
            and revision["verificationState"] == "verified" and revision["triggeringOperationID"] == command["operationID"]
            and rid(command,"expectedRevisionID") == base_rev and rid(command,"sessionID") == sid and revision["pageManifest"]["pageIDs"] == pids)
        c[prefix+"DELTA_SELECTED_PAGE_ONLY"] = (delta["affectedPageIDs"] == [pids[0]] and x["literalExpectedAffectedPageIDs"] == [pids[0]]
            and rid(delta,"baseRevisionID") == rid(delta,"undoRevisionID") == base_rev and rid(delta,"newRevisionID") == new
            and delta["warnings"] == [] and delta["preservationReport"]["lost"] == []
            and set(delta["preservationReport"]["preserved"]) == {"pageOrder","text","images","forms","metadata","permissions"})
        c[prefix+"LITERAL_TARGET_RECEIPT"] = x["literalExpectedTarget"] == swift_target(intent)
        c[prefix+"CURRENT_BOUND_HITS"] = hit_checks(x["currentHits"],s,new,sha(canonical),v,intent)
        payload_command = command["command"]["content"]["command"]
        need(len(payload_command) == 1, "RECEIPT_COMMAND_KIND")
        kind, body = next(iter(payload_command.items()))
        expected_kind = "removeElement" if intent is None else "addAttachment" if intent[0] == "attachment" else "changeLink" if base_target else "addLink"
        c[prefix+"COMMAND_LITERAL_ACTION"] = kind == expected_kind
        if "token" in body:
            old_hit = (r["sourceHits"] if stage != "R2-replacement-addition" else r["R1-removal"]["currentHits"])["selected"]["selector"]["token"]
            c[prefix+"ACTUAL_OLD_TOKEN_BINDING"] = body["token"] == old_hit and rid(body["token"],"revisionID") == base_rev
        if kind in ("addAttachment","addLink"):
            c[prefix+"COMMAND_SELECTED_PAGE"] = body["pageID"] == pids[0]
        if kind == "addAttachment":
            role = "A-selected-at-R0" if v == "attachmentAdd" else "B-selected-after-R1"
            c[prefix+"COMMAND_ACTUAL_RESOURCE"] = body["resourceID"] == r[role]["descriptor"]["resourceID"] and utf16(body["fileName"]) == r[role]["selectedURLBasenameUTF16"] and rid(r[role]["binding"],"revisionID") == base_rev
        stale_keys = {"oldExpectedRevision","oldCommandUnderCurrentEnvelope"}
        if base_target:
            stale_keys.add("actualOldTokenUnderNewRequestBinding")
        if kind == "addAttachment":
            stale_keys.add("actualOldResourceUnderNewRequestBinding")
        c[prefix+"STALE_REFUSAL_CODES_NO_JOB_COMMIT"] = (x["staleCodes"] == {k:"revisionConflict" for k in stale_keys}
            and jobs_unchanged(x["staleWorkerSubmissions"]) and x["staleHistoryAndOwnedFilesUnchanged"] is True)
        history = x["explicitUserHistory"]
        if v != FAILURE:
            c[prefix+"EXPLICIT_UNDO_REDO_BYTES_HITS"] = (history["undoSHA256"] == sha(base_data) and history["redoSHA256"] == sha(canonical)
                and history["undoDirty"] is False and history["redoDirty"] is True
                and hit_checks(x["undoHits"],s,base_rev,sha(base_data),v,base_target)
                and hit_checks(x["redoHits"],s,new,sha(canonical),v,intent))
        else:
            c[prefix+"NO_UNDO_REDO_IN_FAILURE_CONTROL"] = history == "Not exercised in paired failure control; no Undo/Redo, automatic rollback or replay" and "undoHits" not in x and "redoHits" not in x
        reopened = x["reopenedSession"]
        reopen_rev = rid(reopened,"currentRevisionID")
        c[prefix+"ORDINARY_NEW_SESSION_REOPEN"] = (rid(reopened,"sessionID") != sid and reopen_rev not in (r0,base_rev,new)
            and reopened["sourceIdentity"]["contentHash"] == x["reopenedSourceSHA256"] == sha(published)
            and reopened["permissionSnapshot"] == s["permissionSnapshot"] and reopened["dirty"] is False
            and len(reopened["revisions"]) == 1 and byte_claim(reopened["revisions"][0],published,"contentHash")
            and reopened["revisions"][0]["verificationState"] == "verified"
            and hit_checks(x["reopenedHits"],reopened,reopen_rev,sha(published),v,intent))
        c[prefix+"SAVE_NEW_COPY_NO_OVERWRITE"] = (rid(save,"savedRevision") == new and save["dirty"] is False and save["privatePublisherReceiptExposed"] is False
            and x["collisionCodes"] == {k:"nameCollision" for k in ("existingDestination","sourceSameFile","ownedSourceSymlinkAlias")}
            and x["sourceAndExistingOutputUnchanged"] is True and x["signatureWarningPresent"] is False and x["workerDrained"] is True)
        base_rev,base_data,base_target = new,canonical,intent
    final_intent = target(v,stages(v)[-1],case)
    if v != FAILURE:
        c["FINAL_ACTUAL_INPUT_INTENT"] = r["finalLiteralIntent"] == swift_target(final_intent)
    requested = final_intent
    if v == "attachmentAdd":
        requested = ("attachment",A_NAME,A)
    c["REQUESTED_FIXTURE_VS_ACTUAL_INPUT_INTENT"] = r["requestedFixtureFinalLiteralIntent"] == swift_target(requested)
    if v == "attachmentChange":
        h = r["replacementHistory"]
        c["REPLACEMENT_TWO_SEPARATE_ACTIONS_NEW_RESOURCE_AT_R1"] = (rid(h,"R0") == r0 and rid(h,"R1") == rid(r["R1-removal"]["committedRevision"],"revisionID")
            and rid(h,"R2") == base_rev and rid(h,"newResourceCreatedAtRevision") == rid(h,"R1")
            and h["twoExplicitUserActions"] is True and h["removeOperationID"] == r["R1-removal"]["command"]["operationID"]
            and h["addOperationID"] == r["R2-replacement-addition"]["command"]["operationID"] and h["removeOperationID"] != h["addOperationID"])
    if v == FAILURE:
        f = r["failedSecondAdd"]
        c["FAILED_SECOND_ADD_EXACT_R1_REMAINS"] = (read(files["FAILED-SECOND-ADD-current-R1.pdf"]) == base_data
            and f["code"] == "revisionConflict" and f["canonicalSHA256"] == sha(base_data) and f["historyAndFilesUnchanged"] is True
            and f["replacementCompleted"] is False and f["automaticRollbackOrReplay"] is False
            and jobs_unchanged(r["failedSecondAddWorkerSubmissions"]) and "R2-replacement-addition" not in r
            and rid(f["resourceBinding"],"revisionID") == r0 and rid(f["currentBinding"],"revisionID") == base_rev != r0
            and rid(f["resourceBinding"],"sessionID") == rid(f["currentBinding"],"sessionID") == sid
            and hit_checks(r["failedSecondAddCurrentHits"],s,base_rev,sha(base_data),v,None))
    return c


def guard_checks(case, v):
    r,files = case["receipt"],case["files"]
    prefix = "filename" if v == "filenameGuard" else "URI"
    data = read(files[prefix+"-control-SOURCE.pdf"])
    pdf = pdf_reader(files[prefix+"-control-SOURCE.pdf"])
    validate_source(pdf,"webAddHTTP")
    keys = {str(i) for i in range(8)} if v == "filenameGuard" else {"javascript:alert(1)","file:///tmp/owned.bin","data:text/plain,inert","relative/path","//example.org"}
    layer = "constructor-only; NativeStage-not-reached" if v == "filenameGuard" else "host/wire command admission before NativeStage; submittedJobs checked"
    return {"GUARD_EXACT_UNSUPPORTED_CODES": r["codes"] == {k:"unsupportedContent" for k in keys},
            "GUARD_CONSTRUCTOR_VS_HOST_WIRE_LAYER": r["guardLayer"] == layer,
            "GUARD_NO_WORKER_JOBS_OR_MUTATION": jobs_unchanged(r["workerSubmissions"]) and r["historyFilesAndCanonicalUnchanged"] is True,
            "GUARD_SOURCE_CANONICAL_HASH": r["sourceSHA256"] == r["canonicalSHA256"] == sha(data)}


def configure_consumers():
    need(sys.flags.isolated == 1, "ISOLATED_QA_PYTHON_REQUIRED")
    for name, expected in PINS.items():
        path = ROOT / name
        need(path.is_file() and not path.is_symlink() and sha(path.read_bytes()) == expected, "SOURCE_TOOLCHAIN_PIN:"+name)
    seal = EVIDENCE / "link-attachment-forensic-source/exact-exports.sha256"
    payload = read(seal)
    need(sha(payload) == "7d99b81b301f70be0834a2ee2a91a2718a9b854d3fcca56161ae35f7e4eb5d44", "EXACT_EXPORT_SEAL_PIN")
    lines = payload.decode("ascii").splitlines()
    need(len(lines) == 129, "EXACT_EXPORT_SEAL_COUNT")
    for line in lines:
        digest, name = line.split("  ",1)
        path = owned(ROOT/name)
        need(path.parent == EXPORT and sha(read(path)) == digest, "EXACT_EXPORT_ARTIFACT_SHA:"+name)
    loader = runpy.run_path(str(ROOT/"Tests/Tools/verify-output.py"), run_name="t038_link_attachment_toolchain_gate")
    lock = loader["check_toolchain"]()  # No legacy inspector/profile is invoked.
    from pypdf import overwrite_configuration
    from PIL import Image
    overwrite_configuration(maximum_declared_stream_length=CAP, array_based_stream_maximum_output_length=CAP,
        array_maximum_element_count=512, dictionary_maximum_element_count=128, zlib_maximum_output_length=CAP,
        zlib_maximum_recovery_input_length=CAP, stream_decoding_work_maximum_length=8*CAP,
        stream_parsing_work_maximum_count=16000, stream_filters_maximum_length=4,
        page_tree_maximum_depth=8, page_tree_maximum_entries=128, page_tree_maximum_page_entries=512,
        image_maximum_buffer_size=CAP, jbig2dec_binary=None, disable_legacy_handling=True)
    Image.MAX_IMAGE_PIXELS = 600*800
    soft, hard = resource.getrlimit(resource.RLIMIT_FSIZE)
    resource.setrlimit(resource.RLIMIT_FSIZE,(min(hard,16*CAP) if hard != resource.RLIM_INFINITY else 16*CAP,hard))
    # pypdf strict=True can also log parser diagnostics; they are not waivers.
    class RejectLog(logging.Handler):
        def emit(self, record):
            raise ProfileError("IR_PYPDF_DIAGNOSTIC:"+record.getMessage()[:300])
    logging.getLogger("pypdf").addHandler(RejectLog(level=logging.WARNING))
    return lock


def dictionary(fields):
    from pypdf.generic import DictionaryObject,NameObject
    return DictionaryObject({NameObject(k):v for k,v in fields.items()})


def number_array(values):
    from pypdf.generic import ArrayObject,NumberObject,FloatObject
    return ArrayObject([NumberObject(x) if isinstance(x,int) else FloatObject(x) for x in values])


def stream(payload, fields=None):
    from pypdf.generic import DecodedStreamObject
    result = DecodedStreamObject()
    result.set_data(payload)
    result.update(dictionary(fields or {}))
    return result


def cloned_stream(value):
    from pypdf.generic import EncodedStreamObject
    result = EncodedStreamObject()
    result.update({k:v for k,v in value.items() if str(k) != "/Length"})
    result._data = bytes(value._data)  # QA clone preserves actual stored bytes.
    return result


def clone_writer(pdf):
    from pypdf import PdfWriter
    writer = PdfWriter()
    writer.clone_document_from_reader(pdf)
    return writer


def write_pdf(writer, path):
    path = owned(path,exists=False)
    need(not path.exists(), "QA_NO_OVERWRITE")
    with path.open("xb") as file:
        writer.write(file)
    read(path)
    return path


def literal_annotation(writer, v, expected):
    from pypdf.generic import NameObject,TextStringObject,ArrayObject,NullObject,NumberObject
    a = dictionary({"/Type":NameObject("/Annot"), "/Subtype":NameObject("/FileAttachment" if expected[0] == "attachment" else "/Link"), "/Rect":number_array(rect(v))})
    if expected[0] == "attachment":
        embedded = writer._add_object(stream(expected[2], {"/Type":NameObject("/EmbeddedFile"), "/Params":dictionary({"/Size":NumberObject(len(expected[2]))})}))
        fs = dictionary({"/Type":NameObject("/Filespec"), "/F":TextStringObject(expected[1]), "/UF":TextStringObject(expected[1]),
                         "/EF":dictionary({"/F":embedded,"/UF":embedded})})
        a[NameObject("/FS")] = writer._add_object(fs)
        a[NameObject("/F")] = NumberObject(4)
    else:
        a[NameObject("/BS")] = dictionary({"/W":NumberObject(0)})
        a[NameObject("/F")] = NumberObject(4)
        set_link_target(a,writer,expected)
    return a


def set_link_target(annotation,writer,expected):
    from pypdf.generic import NameObject,TextStringObject,ArrayObject,NullObject
    annotation.pop("/A",None)
    annotation.pop("/Dest",None)
    if expected[0] == "web":
        annotation[NameObject("/A")] = dictionary({"/S":NameObject("/URI"),"/URI":TextStringObject(expected[1])})
    else:
        values = [writer.pages[expected[1]].indirect_reference,NameObject("/Fit" if expected[0] == "fit" else "/XYZ")]
        if expected[0] == "xyz":
            values.extend([*number_array(expected[2:4]),NullObject()])
        annotation[NameObject("/Dest")] = ArrayObject(values)


def reference(source,v,expected,path):
    """Only OWNED SOURCE enters this builder. No actual candidate argument."""
    from pypdf.generic import ArrayObject,NameObject
    writer = clone_writer(source)
    original = annots(writer)
    source_selected = [x for x in original if list(deref(x).get("/Rect",[])) == rect(v)]
    retained = [x for x in original if x not in source_selected]
    # Explicit Remove A is modeled before literal Add B, starting from original
    # source. It never adopts the actual R1 or R2 output as expected content.
    if expected:
        if source_target(v) and expected[0] != "attachment":
            need(len(source_selected) == 1,"REFERENCE_SOURCE_SELECTED")
            a = deref(source_selected[0])
            set_link_target(a,writer,expected)
            retained.append(source_selected[0])
        else:
            retained.append(writer._add_object(literal_annotation(writer,v,expected)))
    writer.pages[0][NameObject("/Annots")] = ArrayObject(retained)
    return write_pdf(writer,path)


def consumer(lock,name,args,directory):
    exe = next(x["path"] for x in lock["executables"] if x["name"] == name)
    env = {"PATH":"/usr/bin:/bin","LANG":"C","LC_ALL":"C","TMPDIR":str(directory)}
    with tempfile.TemporaryFile(dir=directory) as stdout, tempfile.TemporaryFile(dir=directory) as stderr:
        process = subprocess.run([exe,*map(str,args)],stdin=subprocess.DEVNULL,stdout=stdout,stderr=stderr,
                                 timeout=30,check=False,env=env)
        need(stdout.tell() <= CAP and stderr.tell() <= CAP, "POPLER_OUTPUT_CAP")
        stderr.seek(0)
        diagnostics = stderr.read()
        need(process.returncode == 0 and not diagnostics, "POPLER_"+name+"_INFRASTRUCTURE_OR_DIAGNOSTIC:"+diagnostics.decode("utf-8",errors="replace")[:300])
        stdout.seek(0)
        return stdout.read()


def renders(path,directory,label,lock):
    from PIL import Image
    result = {}
    for dpi in (72,144):
        prefix = directory/(label+"-"+str(dpi))
        # Default Poppler annotation visibility deliberately ON; no -hide-annotations.
        consumer(lock,"pdftoppm",["-f",1,"-l",2,"-r",dpi,"-png",path,prefix],directory)
        produced = sorted(directory.glob(prefix.name+"-*.png"))
        need({p.name for p in produced} == {prefix.name+"-1.png",prefix.name+"-2.png"},"POPLER_EXACT_BOTH_PAGES")
        for page,png in enumerate(produced):
            with Image.open(io.BytesIO(read(png))) as im:
                need(im.format == "PNG" and im.size == (300*dpi//72,400*dpi//72),"POPLER_LITERAL_DIMENSIONS")
                rgb = im.convert("RGB").tobytes()
                result[str(dpi)+"-page"+str(page+1)] = dict(rgb=rgb,rgbSHA256=sha(rgb),width=im.width,height=im.height,png=str(png.relative_to(ROOT)))
    return result


def render_compare(expected,actual):
    need(set(expected) == set(actual) and len(expected) == 4,"EXACT_FOUR_RENDER_VIEWS")
    rows = []
    for key in expected:
        a,b = expected[key],actual[key]
        equal = (a["width"],a["height"],a["rgb"]) == (b["width"],b["height"],b["rgb"])
        rows.append(dict(view=key,passed=equal,referencePNG=a["png"],actualPNG=b["png"],referenceRGBSHA256=a["rgbSHA256"],actualRGBSHA256=b["rgbSHA256"],differingChannels=sum(x != y for x,y in zip(a["rgb"],b["rgb"]))))
    return rows


def extract_text(pdf,path,directory,lock):
    pypdf_text = [p.extract_text() for p in pdf.pages]
    poppler = consumer(lock,"pdftotext",["-f",1,"-l",2,"-enc","UTF-8",path,"-"],directory).decode("utf-8",errors="strict")
    return dict(pypdf=pypdf_text,poppler=poppler,
                stableNoPageText=all(x == "" for x in pypdf_text) and poppler.replace("\f","").strip() == "")


def calibration(rasters):
    def pixel(view,x,y):
        r = rasters[view]
        offset = (y*r["width"]+x)*3
        return list(r["rgb"][offset:offset+3])
    return {"REFERENCE_LITERAL_BLUE_PATH_RGB":pixel("72-page1",20,330) == [0,0,255],
            "REFERENCE_LITERAL_BACKGROUND_RGB":pixel("72-page1",30,370) == [51,102,153],
            "REFERENCE_NOTE_AP_YELLOW_RGB":pixel("72-page1",210,190) == [255,255,0],
            "REFERENCE_PAGE2_RETAINED_BLUE_RGB":pixel("72-page2",20,330) == [0,0,255]}


COMMON_MUTATIONS = (
    ("private-info","RETAINED_INFO",False),
    ("note-contents","RETAINED_NOTE_AP_ENCODED",False),
    ("note-ap-paint","RETAINED_NOTE_AP_ENCODED",False),
    ("note-ap-private","RETAINED_NOTE_AP_ENCODED",False),
    ("unselected-resource-private","RETAINED_RESOURCES_ENCODED",False),
    ("contents-encoded-metadata","RETAINED_ENCODED_CONTENTS",False),
    ("unused-encoded-payload","RETAINED_UNUSED_ENCODED",False),
    ("shared-contents-equal-clone","GLOBAL_SHARED_CONTENTS_REF",True),
    ("unused-equal-clone","GLOBAL_UNUSED_REF",True),
    ("wrong-background-rgb","RENDER_REFERENCE_FULL_RGB",True),
)


def mutation_plan(v,stage,intent):
    rows = list(COMMON_MUTATIONS)
    if intent is None:
        rows.append(("removed-selected-association-restored","SELECTED_ASSOCIATION_COUNT",False))
    elif intent[0] == "web":
        rows.extend((
            ("uri-wrong-value","SELECTED_URI_VALUE",False),
            ("uri-unsafe-scheme","SELECTED_URI_SCHEME",False),
            ("uri-active-next","SELECTED_ACTION_SHAPE",False),
            ("zero-border-missing-both","SELECTED_ZERO_BORDER",False)))
    elif intent[0] in ("fit","xyz"):
        rows.append(("destination-wrong-real-page","SELECTED_DEST_REAL_PAGE_REF",False))
        if intent[0] == "fit":
            rows.append(("fit-coerced-xyz","SELECTED_DEST_MODE",False))
        else:
            rows.extend((("xyz-wrong-coordinate","SELECTED_XYZ_COORDINATES",False),
                         ("xyz-numeric-zoom","SELECTED_XYZ_NULL_ZOOM",False)))
    else:
        rows.extend((("filename-wrong-uf","SELECTED_FILENAME_UTF16",False),
                     ("ef-distinct-identical-stream","SELECTED_EF_SAME_REAL_STREAM",True),
                     ("embedded-wrong-size","SELECTED_EMBEDDED_SIZE",False),
                     ("embedded-wrong-binary","SELECTED_EMBEDDED_PAYLOAD",False)))
        if v == "attachmentAdd":
            rows.append(("filename-canonical-equivalent-different-utf16","SELECTED_FILENAME_UTF16",True))
        if v == "attachmentChange":
            rows.append(("old-a-association-retained-with-b","SELECTED_ASSOCIATION_COUNT",False))
    return [dict(variant=v,stage=stage,mutation=k,expectedPredicate=pred,render=r) for k,pred,r in rows]


def mutate(actual,source,v,intent,kind,path):
    """QA copies only. Return a concrete mutant, never a replacement candidate."""
    from pypdf.generic import NameObject,TextStringObject,NumberObject,NullObject,ArrayObject
    writer = clone_writer(actual)
    found = selected(writer,v)
    a = found[0] if found else None
    if kind == "private-info":
        writer._info[NameObject("/T035Private")] = TextStringObject("lost-private-info")
    elif kind == "note-contents":
        note(writer)[NameObject("/Contents")] = TextStringObject("wrong-note")
    elif kind.startswith("note-ap-"):
        ap = note(writer)["/AP"]["/N"]
        if kind == "note-ap-paint":
            ap._data = ap._data.replace(b"1 1 0",b"1 0 1")
        else:
            ap[NameObject("/T038Private")] = TextStringObject("wrong-owned-AP-private")
    elif kind == "unselected-resource-private":
        writer.pages[1]["/Resources"]["/XObject"]["/Unused"][NameObject("/T038Private")] = TextStringObject("wrong-resource-private")
    elif kind == "contents-encoded-metadata":
        writer.pages[0]["/Contents"][NameObject("/T038Private")] = TextStringObject("wrong-stream-metadata")
    elif kind == "unused-encoded-payload":
        s = deref(unused_ref(writer,0))
        s._data += b"% wrong-encoded-unused\n"
    elif kind == "shared-contents-equal-clone":
        writer.pages[1][NameObject("/Contents")] = writer._add_object(cloned_stream(writer.pages[0]["/Contents"]))
    elif kind == "unused-equal-clone":
        writer.pages[1]["/Resources"]["/XObject"][NameObject("/Unused")] = writer._add_object(cloned_stream(deref(unused_ref(writer,0))))
    elif kind == "wrong-background-rgb":
        s = writer.pages[0]["/Contents"]
        need(b"0.2 0.4 0.6" in s._data,"MUTANT_BACKGROUND_CONSTRUCTION")
        s._data = s._data.replace(b"0.2 0.4 0.6",b"0.8 0.4 0.6",1)
    elif kind in ("removed-selected-association-restored","old-a-association-retained-with-b"):
        old = selected(source,v)
        need(len(old) == 1,"MUTANT_OLD_SOURCE_ASSOCIATION_REQUIRED")
        # Restore the annotation, not a foreign source page tree. Internal
        # destinations/backrefs must bind to the mutant's actual owning pages.
        restored = old[0].clone(writer,ignore_fields=["/Dest","/P"])
        if "/P" in old[0]:
            restored[NameObject("/P")] = writer.pages[0].indirect_reference
        if "/Dest" in old[0]:
            destination = old[0]["/Dest"]
            indices = [i for i,page in enumerate(source.pages)
                       if refkey(destination[0]) == refkey(page.indirect_reference)]
            need(len(indices) == 1,"MUTANT_OLD_DEST_PAGE_REQUIRED")
            restored[NameObject("/Dest")] = ArrayObject([writer.pages[indices[0]].indirect_reference]
                + [value.clone(writer) for value in destination[1:]])
        writer.pages[0]["/Annots"].append(writer._add_object(restored))
    elif kind.startswith("uri-"):
        need(a is not None,"MUTANT_LINK_REQUIRED")
        action = a["/A"]
        if kind == "uri-active-next":
            action[NameObject("/Next")] = dictionary({"/S":NameObject("/JavaScript"),"/JS":TextStringObject("never-executed-QA-only")})
        else:
            action[NameObject("/URI")] = TextStringObject("https://example.org/wrong" if kind == "uri-wrong-value" else "javascript:neverExecuted()")
    elif kind == "zero-border-missing-both":
        a.pop("/Border",None); a.pop("/BS",None)
    elif kind == "destination-wrong-real-page":
        a["/Dest"][0] = writer.pages[1-intent[1]].indirect_reference
    elif kind == "fit-coerced-xyz":
        a[NameObject("/Dest")] = ArrayObject([writer.pages[intent[1]].indirect_reference,NameObject("/XYZ"),NumberObject(25),NumberObject(350),NullObject()])
    elif kind == "xyz-wrong-coordinate":
        a["/Dest"][2] = NumberObject(intent[2]+1)
    elif kind == "xyz-numeric-zoom":
        a["/Dest"][4] = NumberObject(1)
    elif kind.startswith("filename-"):
        fs = a["/FS"]
        changed = "wrong.bin"
        if kind == "filename-canonical-equivalent-different-utf16":
            # Normalization is permitted in the negative constructor ONLY.
            changed = unicodedata.normalize("NFC",intent[1])
            need(utf16(changed) != utf16(intent[1]) and unicodedata.normalize("NFC",changed) == unicodedata.normalize("NFC",intent[1]),"MUTANT_DIFFERENT_CANONICAL_UTF16_REQUIRED")
        fs[NameObject("/UF")] = TextStringObject(changed)
    elif kind == "ef-distinct-identical-stream":
        ef = a["/FS"]["/EF"]
        ef[NameObject("/UF")] = writer._add_object(cloned_stream(ef["/F"]))
    elif kind in ("embedded-wrong-size","embedded-wrong-binary"):
        s = a["/FS"]["/EF"]["/F"]
        if kind == "embedded-wrong-size":
            s["/Params"][NameObject("/Size")] = NumberObject(len(intent[2])+1)
        else:
            need(s._data == intent[2],"MUTANT_LITERAL_EMBEDDED_BYTES_REQUIRED")
            s._data = bytes([s._data[0]^1])+s._data[1:]
    else:
        raise ProfileError("UNKNOWN_MUTANT_CONSTRUCTOR")
    return write_pdf(writer,path)


def evaluated(checks):
    return bool(checks) and all(value is True for value in checks.values())


def predicate_rows(checks):
    return [dict(predicate=k,status="PASS" if v is True else "FAIL") for k,v in checks.items()]


def raster_metadata(values):
    return {k:{name:x for name,x in v.items() if name != "rgb"} for k,v in values.items()}


def run_stage(v,stage,case,directory,lock,source):
    intent = target(v,stage,case)
    canonical_path = case["files"][stage+"-CANONICAL.pdf"]
    actual_path = case["files"][stage+"-ACTUAL-published-reread.pdf"]
    # Parse strict/capped source+canonical+published BEFORE any external consumer.
    canonical,actual = pdf_reader(canonical_path),pdf_reader(actual_path)
    checks = compare_structure(source,actual,v,intent)
    checks["CANONICAL_EQUALS_ACTUAL_PUBLISHED"] = read(canonical_path) == read(actual_path)
    checks["CANONICAL_INDEPENDENT_STRUCTURAL_CHECK"] = evaluated(compare_structure(source,canonical,v,intent))
    reference_path = reference(source,v,intent,directory/"source-only-reference.pdf")
    ref = pdf_reader(reference_path)
    # Verify reference's own selected meaning. Its nonselected graph is source-derived.
    checks["REFERENCE_INDEPENDENT_LITERAL_TARGET"] = evaluated(target_checks(ref,v,intent))
    checks["REFERENCE_SOURCE_RETAINED_GRAPH"] = frozen(source,retained_roots(source,v)) == frozen(ref,retained_roots(ref,v))
    actual_rasters = renders(actual_path,directory,"published-annotations-on",lock)
    ref_rasters = renders(reference_path,directory,"reference-annotations-on",lock)
    comparisons = render_compare(ref_rasters,actual_rasters)
    checks["RENDER_REFERENCE_FULL_RGB"] = all(x["passed"] for x in comparisons)
    checks.update(calibration(ref_rasters))
    a_text = extract_text(actual,actual_path,directory,lock)
    ref_text = extract_text(ref,reference_path,directory,lock)
    source_text = extract_text(source,case["files"]["SOURCE.pdf"],directory,lock)
    checks["INDEPENDENT_STABLE_NO_PAGE_TEXT"] = a_text == ref_text == source_text and a_text["stableNoPageText"]
    graph = Graph(actual)
    graph.freeze(retained_roots(actual,v))
    report = dict(variant=v,caseID=family_case(v),stage=stage,status="PASS" if evaluated(checks) else "FAIL",
                  predicates=predicate_rows(checks),render=comparisons,text=dict(source=source_text,actual=a_text,reference=ref_text),
                  actualPublishedSHA256=sha(read(actual_path)),referenceOrigin="OWNED SOURCE clone plus literal intent/input resource; no candidate content",
                  actualReferenceAssociations=graph.references,actualRasters=raster_metadata(actual_rasters),referenceRasters=raster_metadata(ref_rasters),
                  nativeOutcome=NATIVE_OUTCOME)
    return report,dict(actual=actual,source=source,intent=intent,actualRasters=actual_rasters,referenceRasters=ref_rasters,checks=checks)


def run_negative(plan,cache,normal_pass,directory,lock):
    result = dict(plan,normalControl="PASS" if normal_pass else "FAIL",status="UNRUN",expectedPredicateStatus="UNRUN",nativeCandidateAdopted=False)
    if cache is None or not normal_pass:
        result["reason"] = "Normal paired variant/stage/receipt control did not PASS"
        return result
    try:
        path = mutate(cache["actual"],cache["source"],plan["variant"],cache["intent"],plan["mutation"],directory/"mutant.pdf")
        pdf = pdf_reader(path)
        checks = compare_structure(cache["source"],pdf,plan["variant"],cache["intent"])
        if plan["render"]:
            rasters = renders(path,directory,"mutant-annotations-on",lock)
            rgb_comparisons = render_compare(cache["referenceRasters"],rasters)
            checks["RENDER_REFERENCE_FULL_RGB"] = all(x["passed"] for x in rgb_comparisons)
            result["render"] = rgb_comparisons
            if plan["mutation"] != "wrong-background-rgb":
                result["pixelIdenticalToNormal"] = all(x["passed"] for x in render_compare(cache["actualRasters"],rasters))
        observed = checks.get(plan["expectedPredicate"])
        result.update(status="PASS" if observed is False else "FAIL",expectedPredicateStatus="FAIL" if observed is False else "PASS" if observed is True else "MISSING",
                      predicates=predicate_rows(checks),mutantSHA256=sha(read(path)),mutant=str(path.relative_to(ROOT)))
        if "pixelIdenticalToNormal" in result and result["pixelIdenticalToNormal"] is not True:
            result.update(status="FAIL",reason="Required pixel-identical semantic-loss control changed RGB")
    except Exception as error:
        # Constructor/parser/consumer failures are NEVER counted as negative PASS.
        result.update(status="FAIL",expectedPredicateStatus="UNRUN",error=type(error).__name__+":"+str(error)[:600])
    return result


def count(rows):
    return {status:sum(x["status"] == status for x in rows) for status in ("PASS","FAIL","UNRUN","SKIP")}


def write_json(path,value):
    with owned(path,exists=False).open("x",encoding="utf-8") as file:
        json.dump(value,file,ensure_ascii=False,indent=2,allow_nan=False)
        file.write("\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest",required=True,type=Path)
    parser.add_argument("--output",required=True,type=Path)
    args = parser.parse_args()
    output = owned(args.output,exists=False)
    need(output.parent == EVIDENCE and re.fullmatch(r"link-attachment-forensics-[A-Za-z0-9-]+",output.name),"NEW_TASK_OWNED_OUTPUT_DIRECTORY")
    need(not output.exists(),"OUTPUT_MUST_NOT_EXIST_NO_OVERWRITE")
    # Close manifest/role/hash/path guards first; no PDF consumer imports before it.
    cases = load_manifest(args.manifest)
    lock = configure_consumers()
    # The output and every descendant are created only by this invocation.
    output.mkdir(mode=0o700)
    reports,controls,negatives,cache,variant_receipts = [],[],[],{},{}
    plans = []
    for v in POSITIVES:
        for stage in stages(v):
            plans.extend(mutation_plan(v,stage,target(v,stage,cases[v])))
    write_json(output/"planned-negative-inventory.json",plans)
    for v in (*POSITIVES,FAILURE):
        case = cases[v]
        try:
            source = pdf_reader(case["files"]["SOURCE.pdf"])
            validate_source(source,v)
            receipt = receipt_checks(case,v)
            receipt_pass = evaluated(receipt)
            variant_receipts[v] = dict(variant=v,status="PASS" if receipt_pass else "FAIL",predicates=predicate_rows(receipt),
                nativeOutcome=NATIVE_OUTCOME,publisherPrivateReceipt="NOT_EXPOSED",
                staleRewrappedRequestSerialization="NOT_EXPOSED: source pins retain rewrapped-current construction; exact refusal codes/counters checked as observations, not independent native execution proof")
        except Exception as error:
            source,receipt_pass = None,False
            variant_receipts[v] = dict(variant=v,status="FAIL",error=type(error).__name__+":"+str(error)[:600],nativeOutcome=NATIVE_OUTCOME)
        for stage in stages(v):
            directory = output/(v+"-"+stage)
            directory.mkdir()
            key = (v,stage)
            try:
                need(source is not None and receipt_pass,"SOURCE_IR_OR_RECEIPT_GUARD_FAILED")
                row,data = run_stage(v,stage,case,directory,lock,source)
                cache[key] = data
                if not receipt_pass:
                    row["status"] = "FAIL"
                row["receiptStatus"] = variant_receipts[v]["status"]
            except Exception as error:
                row = dict(variant=v,stage=stage,status="FAIL",error=type(error).__name__+":"+str(error)[:600],nativeOutcome=NATIVE_OUTCOME)
            (controls if v == FAILURE else reports).append(row)
        if v == FAILURE:
            controls.append({**variant_receipts[v],"stage":"failed-second-Add-refusal"})
    for v in GUARDS:
        try:
            checks = guard_checks(cases[v],v)
            controls.append(dict(variant=v,status="PASS" if evaluated(checks) else "FAIL",predicates=predicate_rows(checks),nativeOutcome=NATIVE_OUTCOME,
                coverageRole="constructor-only" if v == "filenameGuard" else "host/wire admission; no NativeStage"))
        except Exception as error:
            controls.append(dict(variant=v,status="FAIL",error=type(error).__name__+":"+str(error)[:600],nativeOutcome=NATIVE_OUTCOME))
    for i,plan in enumerate(plans):
        directory = output/("negative-"+str(i+1).zfill(3)+"-"+plan["mutation"])
        directory.mkdir()
        normal = next(x for x in reports if x["variant"] == plan["variant"] and x["stage"] == plan["stage"])
        negatives.append(run_negative(plan,cache.get((plan["variant"],plan["stage"])),normal["status"] == "PASS",directory,lock))
    variant_rows = [dict(variant=v,caseID=family_case(v),status="PASS" if variant_receipts[v]["status"] == "PASS" and all(x["status"] == "PASS" for x in reports if x["variant"] == v) else "FAIL",
                         requiredPublishedStages=list(stages(v)),receipt=variant_receipts[v]) for v in POSITIVES]
    all_rows = [*variant_rows,*reports,*controls,*negatives]
    report = dict(schemaVersion=1,profile="T038 closed LINK/ATTACH",status="PASS" if all(x["status"] == "PASS" for x in all_rows) else "FAIL",
        allQ2Accepted=False,nativeOutcome=NATIVE_OUTCOME,manifestSHA256=MANIFEST_SHA,
        denominators=dict(nativeMethodRecords=len(METHODS),exportedAttachments=sum(len(roles(v)) for v in METHODS),positiveVariants=len(POSITIVES),baseCaseIDs=len({family_case(v) for v in POSITIVES}),
            positivePublishedStages=sum(len(stages(v)) for v in POSITIVES),attachmentChangeRequiredStages=list(stages("attachmentChange")),
            failedSecondAddControls=1,guardRecords=len(GUARDS),controlRows=len(controls),plannedNegatives=len(plans),observedNegatives=len(negatives)),
        counts=dict(positiveVariants=count(variant_rows),positiveStages=count(reports),controls=count(controls),pairedNegatives=count(negatives)),
        variants=variant_rows,positiveStages=reports,controls=controls,negatives=negatives,limits=LIMITS,
        artifactInventory={v:cases[v]["inventory"] for v in METHODS},sourcePins=PINS)
    write_json(output/"report.json",report)
    print(json.dumps(dict(status=report["status"],allQ2Accepted=False,counts=report["counts"],report=str((output/"report.json").relative_to(ROOT)))))
    return 0 if report["status"] == "PASS" else 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(json.dumps(dict(status="FAIL",allQ2Accepted=False,gate="input/toolchain/infrastructure",error=type(error).__name__+":"+str(error)[:800])),file=sys.stderr)
        raise SystemExit(2)
