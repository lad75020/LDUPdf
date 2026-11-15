#!/usr/bin/env python3
"""Development-only, closed T038 TEXT profile. Authoring pass: execution UNRUN.

Parent invocation (only AFTER the source author exits):
  .hermes/qa-tools/bin/python -I Tests/Tools/verify-editing-roundtrip.py \
      --manifest Documentation/Evidence/T038/<exact-export>/manifest.json \
      [--manifest Documentation/Evidence/T038/<other-exact-export>/manifest.json] \
      --output Documentation/Evidence/T038/text-family-forensics-<unique-name>

Require all four actions, exact xcresult exported manifests, complete observations
and actual matching bytes BEFORE parsing PDFs. Never adopt/mutate those artifacts.
The legacy first receipt maps to Q2-TXT-CHANGE here, without changing its evidence.
pypdf/Poppler certify structure/text/raster independently of PDFium/PDFKit/qpdf.
ReportLab + the selected real TTF supplies a separate literal paint reference.
pikepdf is used ONLY for a QA hidden-text mutant, never as the structural oracle.
The old raw-conservation component negatives remain a separate required gate.

Pinned pypdf 7.0.1 internal reads: StreamObject._data is the stored encoded stream
payload (get_data() alone cannot prove encoded conservation). /Length tokens,
original numeric spelling, xref offsets and arbitrary unreachable objects are not
certified. Indirect IDs are recorded; renumbering is allowed, alias topology is
compared within each retained graph. Page refs are anchored to source page order.
Only those known page backrefs may cycle; other cycles/budgets fail closed.
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import io
import json
import math
from pathlib import Path
import re
import runpy
import subprocess
import struct
import sys

sys.dont_write_bytecode = True

ROOT = Path(__file__).resolve().parents[2]
EVIDENCE = ROOT / "Documentation/Evidence/T038"
SOURCE_SHA = "7a94c0a38f8d142614443210411f415a1f8473594ce969810a08a04af5ec6725"
OLD_BLOCK = b"BT /F1 18 Tf 1 0 0 1 72 700 Tm (OLD_T033) Tj ET\n"
OLD = "OLD_T033"
METHODS = {
    "change": "EditingRoundTripTests/testQ2TextChangePublishesReopensAndRejectsOldRevisionWithoutChangingOriginal()",
    "add": "EditingTextRoundTripTests/testQ2TextAddPublishesReopensAndPreservesOriginalSelectedText()",
    "format": "EditingTextRoundTripTests/testQ2TextFormatPublishesReopensAndKeepsLogicalTextWithRequestedStyle()",
    "remove": "EditingTextRoundTripTests/testQ2TextRemovePublishesReopensWithoutSelectedTextOrInk()",
}
SPECS = {
    "change": dict(text="T038_CHANGED_CONTENT", old=0, origin=[72, 700], frame=[72, 640, 300, 90], size=18, color=[0, 0, 0], alignment="left"),
    "add": dict(text="T038_ADDED_CONTENT", old=1, origin=[72, 650], frame=[72, 620, 300, 70], size=18, color=[0, 0, 0], alignment="left"),
    "format": dict(text=OLD, old=1, origin=[72, 700], frame=[72, 640, 300, 90], size=22, color=[0, 0, 0.8], alignment="center"),
    "remove": dict(text="", old=0, origin=[72, 700], frame=[72, 640, 300, 90], size=0, color=[0, 0, 0], alignment="left"),
}
LIMITS = [
    "TEXT subset only; never closes T038, US2 or all named Q2 families/profiles",
    "Only the exact two-page synthetic T033/t037-display source hash and bounded ASCII real-font cases",
    "No native execution, XCTest-result certification, UI/TCC or signing qualification by this tool",
    "No arbitrary PDF validator, original numeric-token/xref proof or unreachable-object/redaction guarantee",
    "Selected-page resource dictionary may split to admit one new font; retained payloads/topology are checked within each retained graph",
    "Exact ReportLab cross-encoding render mismatch is unresolved FAIL, with diagnostics; no tolerance/masked-glyph waiver",
    "Raw encoded-conservation component negatives, Unicode/CJK/subset/ligature/refusal profiles remain separate gates",
]


class ProfileError(ValueError):
    def __init__(self, code):
        self.code = code
        super().__init__(code)


def require(condition, code):
    if not condition:
        raise ProfileError(code)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read_bounded(path, limit=2 * 1024 * 1024):
    require(path.is_file() and not path.is_symlink() and 0 < path.stat().st_size <= limit, "ARTIFACT_BOUND")
    data = path.read_bytes()
    require(0 < len(data) <= limit, "ARTIFACT_BOUND")
    return data


def owned(path, exists=True):
    path = path.absolute()
    require(".." not in path.parts, "PATH_TRAVERSAL")
    base = EVIDENCE.resolve(strict=True)
    resolved = path.resolve(strict=exists)
    require(resolved != base and resolved.is_relative_to(base), "OWNED_EVIDENCE_PATH_REQUIRED")
    # Reject symlink components even when the target is also inside evidence.
    for item in [path, *path.parents]:
        require(not item.is_symlink(), "SYMLINK_REFUSED")
        if item == EVIDENCE:
            break
    return resolved


def expected_receipt(action):
    s = SPECS[action]
    return dict(action=action, oldSelectedText=OLD, oldTextDisposition="retained" if s["old"] else "absent",
                newText=s["text"], origin=s["origin"], frame=s["frame"], fontName="" if action == "remove" else "AndaleMono",
                fontSize=s["size"], color=s["color"], alignment=s["alignment"], selectedPageOrdinal=0,
                unselectedText=["KEEP_T033", "PAGE2_T033"], title="T033 metadata canary", widgetValue="FORM_T033", noteContents="ANNOT_T033")


def token_id(token, field):
    value = token.get(field, {}).get("rawValue")
    require(isinstance(value, str) and re.fullmatch(r"[A-Fa-f0-9-]{36}", value) is not None, "SELECTION_ID_PROFILE")
    return value


def binding_observations(receipt, action):
    original = receipt.get("originalSelection", {})
    session, old = token_id(original, "sessionID"), token_id(original, "revisionID")
    token_id(original, "pageID")
    revision = receipt.get("committedRevision", {})
    edited = revision.get("revisionID", {}).get("rawValue")
    require(isinstance(edited, str) and edited != old and revision.get("parentRevisionID", {}).get("rawValue") == old,
            "REVISION_RELATION_OBSERVATION_MISSING")
    def current(value):
        if action == "remove":
            require(value.get("selectedAbsentAtLiteralPoint") is True, "REMOVAL_HIT_OBSERVATION_MISSING")
            return value.get("retainedSelection", {})
        return value.get("selection", {})
    committed = receipt.get("committedSelection", {}) if action == "change" else current(receipt.get("committedCurrentHit", {}))
    redo = receipt.get("history", {}).get("redoSelection", {}) if action == "change" else current(receipt.get("history", {}).get("redoCurrentHit", {}))
    for token in [committed, redo]:
        require(token_id(token, "sessionID") == session and token_id(token, "revisionID") == edited, "CURRENT_HIT_BINDING_MISMATCH")
    undo = receipt.get("history", {}).get("undoSelection", {})
    require(token_id(undo, "sessionID") == session and token_id(undo, "revisionID") == old, "UNDO_HIT_BINDING_MISMATCH")
    reopened = receipt.get("reopenedSelection", {}) if action == "change" else current(receipt.get("reopenedCurrentHit", {}))
    require(token_id(reopened, "sessionID") != session and token_id(reopened, "revisionID") not in [old, edited], "NEW_SESSION_REOPEN_OBSERVATION_MISSING")


def load_exports(manifests):
    cases, used_files = {}, set()
    for manifest_arg in manifests:
        manifest = owned(Path(manifest_arg))
        require(manifest.name == "manifest.json", "EXACT_EXPORTED_MANIFEST_REQUIRED")
        records = json.loads(read_bounded(manifest, 4 * 1024 * 1024))
        require(isinstance(records, list) and 1 <= len(records) <= 4, "MANIFEST_PROFILE")
        for record in records:
            action = next((a for a, m in METHODS.items() if record.get("testIdentifier") == m), None)
            require(action is not None, "UNSUPPORTED_TEST_PROFILE")
            require(action not in cases, "DUPLICATE_CASE")
            artifacts = {}
            rows = record.get("attachments")
            require(isinstance(rows, list) and len(rows) == (4 if action == "remove" else 5), "EXACT_ATTACHMENT_SET_REQUIRED")
            devices = set()
            for row in rows:
                suggested = row.get("suggestedHumanReadableName", "")
                match = re.fullmatch(r"T038-text-" + action + r"-(original|committed|published|selected-font|receipt)_\d+_[A-Fa-f0-9-]{36}\.(pdf|ttf|json)", suggested)
                require(match is not None, "UNSUPPORTED_ATTACHMENT")
                kind, suffix = match.groups()
                require(kind not in artifacts and suffix == ("json" if kind == "receipt" else "ttf" if kind == "selected-font" else "pdf"), "DUPLICATE_OR_MISTYPED_ATTACHMENT")
                name = row.get("exportedFileName", "")
                require(re.fullmatch(r"[A-Fa-f0-9-]{36}\." + suffix, name) is not None, "EXPORTED_FILENAME_PROFILE")
                path = owned(manifest.parent / name)
                require(path not in used_files and row.get("isAssociatedWithFailure") is False, "REUSED_OR_FAILURE_ATTACHMENT")
                used_files.add(path)
                devices.add((row.get("deviceId"), row.get("configurationName")))
                artifacts[kind] = dict(path=path, data=read_bounded(path))
            require(len(devices) == 1 and next(iter(devices))[0], "MIXED_ATTACHMENT_ORIGIN")
            require(set(artifacts) == ({"original", "committed", "published", "receipt"} | (set() if action == "remove" else {"selected-font"})), "EXACT_ATTACHMENT_SET_REQUIRED")
            receipt = json.loads(artifacts["receipt"]["data"])
            canonical = "Q2-TXT-" + action.upper()
            require(receipt.get("caseID") == ("T038-text-change" if action == "change" else canonical), "RECEIPT_CASE_MISMATCH")
            require(receipt.get("selectedPageOrdinal") == 0, "RECEIPT_PAGE_MISMATCH")
            if action == "change":
                require(receipt.get("expected") == dict(oldSelectedText=OLD, newSelectedText=SPECS[action]["text"],
                    unselectedText=["KEEP_T033", "PAGE2_T033"], title="T033 metadata canary", widgetValue="FORM_T033", noteContents="ANNOT_T033"), "LEGACY_EXPECTATION_MISMATCH")
            else:
                require(receipt.get("expected") == expected_receipt(action), "LITERAL_EXPECTATION_MISMATCH")
            original = artifacts["original"]["data"]
            published = artifacts["published"]["data"]
            require(sha(original) == SOURCE_SHA and len(original) == 2299, "UNSUPPORTED_SOURCE_BYTES")
            for kind in ["original", "committed", "published"]:
                data, measured = artifacts[kind]["data"], receipt.get(kind, {})
                require(measured.get("sha256") == sha(data) and measured.get("byteCount") == len(data) and measured.get("pageCount") == 2, "RECEIPT_SHA_COUNT_MISMATCH")
            require(artifacts["committed"]["data"] == published and published != original, "COMMITTED_PUBLISHED_MISMATCH")
            require(receipt.get("reopened", {}).get("sha256") == sha(published) and receipt["reopened"].get("byteCount") == len(published)
                    and receipt["reopened"].get("pageCount") == 2, "REOPENED_MEASUREMENT_MISMATCH")
            revision = receipt.get("committedRevision", {})
            require(revision.get("contentHash") == sha(published) and revision.get("byteCount") == len(published)
                    and revision.get("verificationState") == "verified", "COMMIT_OBSERVATION_MISMATCH")
            require(receipt.get("history", {}).get("undoSHA256") == SOURCE_SHA and receipt["history"].get("redoSHA256") == sha(published)
                    and receipt["history"].get("undoDirty") is False and receipt["history"].get("redoDirty") is True, "HISTORY_OBSERVATION_MISSING")
            for key in ["sourceBytesUnchanged", "collisionOutputUnchanged", "staleSnapshotUnchanged", "staleOwnedFilesUnchanged"]:
                require(receipt.get(key) is True, "INCOMPLETE_OBSERVATIONS")
            require(receipt.get("sourceAfterSHA256") == SOURCE_SHA and receipt.get("collisionRefusalCode") == "nameCollision", "SAFETY_OBSERVATION_MISMATCH")
            stale = receipt.get("staleRefusalCodes", {})
            expected_stale = ({"oldExpectedRevisionAndSelection", "oldPreviewUnderCurrentEnvelope", "oldAcceptedPreviewUnderCurrentEnvelope"} if action == "change"
                              else {"oldExpectedRevisionAndSelection", "oldQueryUnderCurrentEnvelope", "oldAcceptedUnderCurrentEnvelope"})
            require(set(stale) == expected_stale and all(c == "revisionConflict" for c in stale.values()), "STALE_OBSERVATION_MISSING")
            jobs = receipt.get("staleWorkerSubmissions", {})
            require(set(jobs) == {"before", "after"} and isinstance(jobs["before"], int) and jobs["before"] == jobs["after"], "NO_JOBS_OBSERVATION_MISSING")
            require(receipt.get("signatureWarningPresent") is False and receipt.get("save", {}).get("dirty") is False
                    and receipt["save"].get("publicationRequiresInspection") is False, "POLICY_SAVE_OBSERVATION_MISSING")
            require(receipt["save"].get("savedRevisionID") == revision.get("revisionID", {}).get("rawValue"), "SAVED_REVISION_MISMATCH")
            require(set(receipt.get("preservationReport", {}).get("preserved", [])) == {"pageOrder", "images", "annotations", "forms", "links", "metadata", "permissions"}
                    and receipt["preservationReport"].get("lost") == [], "PRESERVATION_OBSERVATION_MISMATCH")
            binding_observations(receipt, action)
            if action != "change":
                require(receipt.get("workerDrained") is True and receipt.get("cleanupUncertain") is False, "DRAIN_OBSERVATION_MISSING")
            if action != "remove":
                data = artifacts["selected-font"]["data"]
                require(len(data) == 109700 and data[:4] == b"\x00\x01\x00\x00" and receipt.get("selectedFont", {}).get("sha256") == sha(data)
                        and receipt["selectedFont"].get("byteCount") == len(data), "FONT_SHA_COUNT_MISMATCH")
                preview = receipt.get("preview", {})
                require(preview.get("actualFont") == "AndaleMono" and preview.get("lineCount") == 1
                        and preview.get("glyphCount") == len(SPECS[action]["text"]) and preview.get("repeatIdentical") is True, "PREVIEW_OBSERVATION_MISSING")
            cases[action] = dict(caseID=canonical, artifacts=artifacts, receipt=receipt, manifest=str(manifest.relative_to(ROOT)))
    require(set(cases) == set(SPECS), "INCOMPLETE_TEXT_PROFILE")
    return cases


class Checks:
    def __init__(self):
        self.rows = []

    def add(self, code, passed, details=None):
        self.rows.append(dict(code=code, passed=bool(passed), **({"details": details} if details is not None else {})))
        return bool(passed)

    def result(self):
        return dict(assertionCount=len(self.rows), passedCount=sum(r["passed"] for r in self.rows),
                    failedCodes=[r["code"] for r in self.rows if not r["passed"]], checks=self.rows)


def consumer(name, args, lock):
    path = next(x["path"] for x in lock["executables"] if x["name"] == name)
    result = subprocess.run([path, *map(str, args)], stdin=subprocess.DEVNULL, capture_output=True, timeout=45, check=False)
    require(result.returncode == 0 and len(result.stdout) <= 4 * 1024 * 1024 and len(result.stderr) <= 1024 * 1024, "CONSUMER_FAILURE")
    return result.stdout


def reader(path):
    import pypdf
    result = pypdf.PdfReader(io.BytesIO(read_bounded(path)), strict=True)
    require(not result.is_encrypted and len(result.pages) == 2, "PDF_PROFILE")
    require(not result.trailer.get("/Prev") and not result.trailer.get("/XRefStm"), "INCREMENTAL_OR_XREF_PROFILE")
    for page in result.pages:
        # Avoid rectangle properties: pypdf may populate an absent /CropBox
        # when that getter is used, hiding an absence/presence difference.
        require(list(page["/MediaBox"]) == [0, 0, 612, 792]
                and list(page.get("/CropBox", page["/MediaBox"])) == [0, 0, 612, 792]
                and int(page.get("/Rotate", 0)) == 0, "BOUNDED_PAGE_GEOMETRY_REQUIRED")
    return result


class Graph:
    """Bounded pypdf retained graph with encoded + decoded stream observations."""
    def __init__(self, pdf):
        self.pages = {(p.indirect_reference.idnum, p.indirect_reference.generation): i for i, p in enumerate(pdf.pages)}
        self.seen, self.active, self.identities = {}, set(), []
        self.budget, self.bytes = 20000, 0

    def freeze(self, value, path="$", depth=0):
        from pypdf.generic import (IndirectObject, StreamObject, DictionaryObject, ArrayObject,
                                  ByteStringObject, TextStringObject, NameObject, NullObject, BooleanObject)
        self.budget -= 1
        require(depth < 24 and self.budget >= 0, "GRAPH_BUDGET")
        if isinstance(value, IndirectObject):
            key = (value.idnum, value.generation)
            self.identities.append(dict(path=path, objectNumber=key[0], generation=key[1]))
            if key in self.pages:
                return ["page-reference", self.pages[key]]
            require(key not in self.active, "GRAPH_CYCLE")
            if key in self.seen:
                return ["alias", self.seen[key]]
            self.seen[key] = path
            self.active.add(key)
            result = ["indirect", self.freeze(value.get_object(), path, depth + 1)]
            self.active.remove(key)
            return result
        if isinstance(value, StreamObject):
            # Explicit pinned internal read: encoded bytes, including filters.
            encoded, decoded = value._data, value.get_data()
            require(isinstance(encoded, bytes) and isinstance(decoded, bytes), "STREAM_PAYLOAD_TYPE")
            self.bytes += len(encoded) + len(decoded)
            require(self.bytes <= 8 * 1024 * 1024, "GRAPH_STREAM_BUDGET")
            return ["stream", self.freeze(dict(value), path + "/dict", depth + 1),
                    dict(encodedSHA256=sha(encoded), encodedCount=len(encoded), decodedSHA256=sha(decoded), decodedCount=len(decoded))]
        if isinstance(value, (DictionaryObject, dict)):
            require(len(value) <= 128, "GRAPH_DICTIONARY_BUDGET")
            return ["dictionary", [[str(k), self.freeze(v, path + "/" + str(k), depth + 1)] for k, v in sorted(value.items(), key=lambda kv: str(kv[0]))]]
        if isinstance(value, (ArrayObject, list, tuple)):
            require(len(value) <= 8192, "GRAPH_ARRAY_BUDGET")
            return ["array", [self.freeze(v, path + f"/{i}", depth + 1) for i, v in enumerate(value)]]
        if isinstance(value, (ByteStringObject, TextStringObject)):
            return ["string-bytes", value.original_bytes.hex()]
        if isinstance(value, NameObject):
            return ["name", str(value)]
        if isinstance(value, NullObject) or value is None:
            return ["null"]
        if isinstance(value, BooleanObject) or isinstance(value, bool):
            return ["boolean", bool(value.value) if isinstance(value, BooleanObject) else value]
        if isinstance(value, (int, float)):
            require(math.isfinite(float(value)), "NONFINITE_NUMBER")
            return ["number", float(value)]
        raise ProfileError("GRAPH_UNSUPPORTED_VALUE")


def frozen(pdf, value):
    graph = Graph(pdf)
    result = graph.freeze(value)
    return result, graph.identities


def raw(dictionary, key):
    return dictionary.raw_get(key) if key in dictionary else None


def widget_relationships(pdf):
    """Within-document identities, independent of per-root graph snapshots."""
    from pypdf.generic import IndirectObject
    def key(value):
        require(isinstance(value, IndirectObject), "WIDGET_INDIRECT_PROFILE")
        return value.idnum, value.generation
    fields = pdf.trailer["/Root"]["/AcroForm"]["/Fields"]
    require(len(fields) == 1, "WIDGET_FIELD_PROFILE")
    field = fields[0]
    require(field.get_object().get("/Subtype") == "/Widget", "WIDGET_FIELD_PROFILE")
    rows = []
    for index, page in enumerate(pdf.pages):
        for reference in page.get("/Annots", []):
            widget = reference.get_object()
            if widget.get("/Subtype") == "/Widget":
                rows.append(dict(fieldIndex=0, annotationPageIndex=index,
                    fieldAndAnnotationSameReference=key(field) == key(reference),
                    fieldPageMatchesAnnotationPage=key(raw(field.get_object(), "/P")) == key(page.indirect_reference),
                    widgetPageMatchesAnnotationPage=key(raw(widget, "/P")) == key(page.indirect_reference)))
    return rows


def structural(source, candidate, action, checks):
    pairs = []
    def same(code, a, b):
        left, ids_a = frozen(source, a)
        right, ids_b = frozen(candidate, b)
        checks.add(code, left == right)
        pairs.append(dict(check=code, sourceIDs=ids_a, candidateIDs=ids_b))
    same("INFO_GRAPH_ENCODED", raw(source.trailer, "/Info"), raw(candidate.trailer, "/Info"))
    same("TRAILER_IDS_EXTRAS", {k: v for k, v in source.trailer.items() if k not in ["/Size", "/Root", "/Info"]},
         {k: v for k, v in candidate.trailer.items() if k not in ["/Size", "/Root", "/Info"]})
    same("CATALOG_PAGE_ORDER_WIDGET_ASSOCIATIONS", raw(source.trailer, "/Root"), raw(candidate.trailer, "/Root"))
    expected_links = [dict(fieldIndex=0, annotationPageIndex=0,
        fieldAndAnnotationSameReference=True, fieldPageMatchesAnnotationPage=True,
        widgetPageMatchesAnnotationPage=True)]
    source_links, candidate_links = widget_relationships(source), widget_relationships(candidate)
    checks.add("WIDGET_FIELD_PAGE_IDENTITY", source_links == expected_links and candidate_links == source_links,
               dict(source=source_links, candidate=candidate_links))
    pairs.append(dict(check="WIDGET_FIELD_PAGE_IDENTITY", sourceRelationships=source_links,
                      candidateRelationships=candidate_links))
    for i, (a, b) in enumerate(zip(source.pages, candidate.pages)):
        checks.add(f"PAGE_{i}_MEDIA_CROP_ROTATION", list(a["/MediaBox"]) == list(b["/MediaBox"]) == [0, 0, 612, 792]
                   and list(a.get("/CropBox", a["/MediaBox"])) == list(b.get("/CropBox", b["/MediaBox"]))
                   and int(a.get("/Rotate", 0)) == int(b.get("/Rotate", 0)) == 0)
        same(f"PAGE_{i}_PROPERTIES_ANNOTS", {k: v for k, v in a.items() if k not in ["/Parent", "/Contents", "/Resources"]},
             {k: v for k, v in b.items() if k not in ["/Parent", "/Contents", "/Resources"]})
        if i == 1:
            same("PAGE_1_CONTENT_ENCODED", raw(a, "/Contents"), raw(b, "/Contents"))
            same("PAGE_1_RESOURCES_ENCODED", raw(a, "/Resources"), raw(b, "/Resources"))
        else:
            old, new = a["/Resources"], b["/Resources"]
            checks.add("RESOURCE_CATEGORIES", set(old) == set(new))
            for key, value in old.items():
                if key != "/Font":
                    same("RESOURCE_" + key[1:] + "_ENCODED", value, raw(new, key))
            old_fonts, new_fonts = old["/Font"], new["/Font"] if "/Font" in new else {}
            checks.add("FONT_BINDING_SET", set(old_fonts).issubset(new_fonts) and len(new_fonts) == len(old_fonts) + (action != "remove"))
            for name, value in old_fonts.items():
                same("RESOURCE_UNUSED" if name == "/Unused" else "RESOURCE_ORIGINAL_FONT", value, raw(new_fonts, name))
            streams = b.get("/Contents").get_object()
            if not isinstance(streams, list): streams = [streams]
            checks.add("SELECTED_CONTENT_STREAM_PROPERTIES", 1 <= len(streams) <= 32 and all(
                set(s.get_object()).issubset({"/Length", "/Filter", "/DecodeParms"}) for s in streams))
    return pairs


def text_checks(path, action, lock, checks):
    pdf = reader(path)
    py_pages = [p.extract_text() or "" for p in pdf.pages]
    pop_pages = consumer("pdftotext", ["-layout", path, "-"], lock).decode("utf-8", errors="strict").split("\f")
    require(len(pop_pages) == 3 and not pop_pages[-1].strip(), "POPLER_PAGE_PROFILE")
    counts = {}
    for name, pages in [("pypdf", py_pages), ("Poppler", pop_pages[:2])]:
        counts[name] = dict(old=pages[0].count(OLD), new=pages[0].count(SPECS[action]["text"]) if SPECS[action]["text"] else 0,
                            keep=pages[0].count("KEEP_T033"), page2=pages[1].count("PAGE2_T033"))
    code = "TEXT_OLD_ABSENT" if SPECS[action]["old"] == 0 else "TEXT_OLD_COUNT"
    checks.add(code, all(c["old"] == SPECS[action]["old"] for c in counts.values()), counts)
    checks.add("TEXT_REQUESTED", action == "remove" or all(c["new"] == 1 for c in counts.values()))
    checks.add("TEXT_RETAINED", all(c["keep"] == c["page2"] == 1 for c in counts.values()))
    return counts


def mul(a, b):
    return [a[0]*b[0]+a[2]*b[1], a[1]*b[0]+a[3]*b[1], a[0]*b[2]+a[2]*b[3], a[1]*b[2]+a[3]*b[3], a[0]*b[4]+a[2]*b[5]+a[4], a[1]*b[4]+a[3]*b[5]+a[5]]


def operators(pdf):
    """Closed ASCII profile; preserves paint order and rejects invisible/overlay text."""
    from pypdf.generic import ContentStream
    operations = ContentStream(pdf.pages[0].get("/Contents"), pdf).operations
    require(len(operations) <= 2000, "CONTENT_BUDGET")
    state = dict(matrix=[1, 0, 0, 1, 0, 0], color=[0, 0, 0], stroke=[0, 0, 0], width=1, cap=0, join=0, miter=10, font="", size=0)
    stack, text, tm, path, shows, paints, order = [], False, None, [], [], [], []
    shown = False
    for args, operation in operations:
        op = operation.decode("ascii")
        def nums(n):
            require(len(args) == n and all(isinstance(v, (int, float)) and math.isfinite(float(v)) and abs(float(v)) <= 100000 for v in args), "CONTENT_OPERAND")
            return [float(v) for v in args]
        if op == "q":
            require(not args and not text and len(stack) < 32, "CONTENT_STATE"); stack.append(copy.deepcopy(state))
        elif op == "Q":
            require(not args and not text and stack, "CONTENT_STATE"); state = stack.pop()
        elif op == "cm": state["matrix"] = mul(state["matrix"], nums(6))
        elif op == "BT":
            require(not args and not text, "CONTENT_STATE"); text, shown, tm = True, False, [1, 0, 0, 1, 0, 0]
        elif op == "ET":
            require(not args and text, "CONTENT_STATE"); text = False
        elif op == "Tf":
            require(text and len(args) == 2 and str(args[0]).startswith("/") and 0 < float(args[1]) <= 1296, "CONTENT_FONT")
            state["font"], state["size"] = str(args[0]), float(args[1])
        elif op == "Tm": require(text, "CONTENT_STATE"); tm = nums(6)
        elif op in ["Td", "TD"]:
            require(text and not shown, "CONTENT_STATE"); x, y = nums(2); tm = mul(tm, [1, 0, 0, 1, x, y])
        elif op in ["Tc", "Tw", "Ts", "TL", "Tr"]: require(nums(1) == [0], "NONVISIBLE_OR_UNSUPPORTED_TEXT_STATE")
        elif op == "Tz": require(nums(1) == [100], "NONVISIBLE_OR_UNSUPPORTED_TEXT_STATE")
        elif op in ["Tj", "TJ"]:
            require(text and not shown and len(args) == 1, "CONTENT_STATE")
            payload = args if op == "Tj" else args[0]
            parts = []
            for token in payload:
                if isinstance(token, (int, float)):
                    if float(token) != 0: parts.append(float(token))
                else:
                    require(hasattr(token, "original_bytes"), "CONTENT_STRING_PROFILE")
                    if parts and isinstance(parts[-1], bytes): parts[-1] += token.original_bytes
                    else: parts.append(token.original_bytes)
            record = dict(font=state["font"], size=state["size"], matrix=mul(state["matrix"], tm), color=state["color"][:], payload=parts)
            shows.append(record); order.append(("text", record)); shown = True
        elif op in ["g", "G", "rg", "RG"]:
            values = nums(1 if op.lower() == "g" else 3)
            require(all(0 <= v <= 1 for v in values), "CONTENT_COLOR")
            state["color" if op in ["g", "rg"] else "stroke"] = values * 3 if len(values) == 1 else values
        elif op in ["w", "J", "j", "M"]: state[{"w": "width", "J": "cap", "j": "join", "M": "miter"}[op]] = nums(1)[0]
        elif op in ["m", "l", "c", "v", "y", "re"]:
            require(not text, "CONTENT_STATE"); path.append((op, nums({"m": 2, "l": 2, "c": 6, "v": 4, "y": 4, "re": 4}[op])))
        elif op == "h": require(not args, "CONTENT_OPERAND"); path.append((op, []))
        elif op in ["f", "F", "f*", "S", "s", "B", "B*", "b", "b*", "n"]:
            require(not text and not args, "CONTENT_STATE")
            if op != "n":
                record = ("f" if op == "F" else op, copy.deepcopy(state), path[:])
                # Text font state has no effect on a path's paint.
                record[1].pop("font"); record[1].pop("size")
                paints.append(record); order.append(("paint", record))
            path = []
        elif op == "Do":
            require(not text and len(args) == 1, "CONTENT_STATE")
            record = ("Do", state["matrix"][:], str(args[0])); paints.append(record); order.append(("paint", record))
        else: raise ProfileError("UNSUPPORTED_CONTENT_OPERATOR")
    require(not text and not stack and not path, "CONTENT_STATE")
    return dict(shows=shows, paints=paints, order=order)


class SFNT:
    """Small independent big-endian SFNT/cmap/hmtx reader; ASCII profile only.

    No fontTools dependency is added: it is absent from the existing QA lock.
    This reads actual selected font bytes, never candidate CID/W as expectations.
    """
    def __init__(self, data):
        self.data, self.tables = data, {}
        require(len(data) == 109700 and data[:4] == b"\x00\x01\x00\x00", "SELECTED_SFNT_PROFILE")
        count = self.u16(4)
        require(0 < count <= 128, "SFNT_TABLE_BUDGET")
        for i in range(count):
            at = 12 + i * 16
            require(at + 16 <= len(data), "SFNT_TABLE_BOUNDS")
            tag = data[at:at + 4].decode("ascii")
            offset, length = self.u32(at + 8), self.u32(at + 12)
            require(tag not in self.tables and offset <= len(data) and length <= len(data) - offset, "SFNT_TABLE_BOUNDS")
            self.tables[tag] = (offset, length)
        require({"head", "hhea", "hmtx", "maxp", "cmap"}.issubset(self.tables), "SFNT_TABLES_REQUIRED")
        self.units = self.u16(self.table("head", 54) + 18)
        self.metrics = self.u16(self.table("hhea", 36) + 34)
        self.glyphs = self.u16(self.table("maxp", 6) + 4)
        require(0 < self.units <= 16384 and 0 < self.metrics <= self.glyphs <= 65535, "SFNT_METRICS_PROFILE")
        self.hmtx = self.table("hmtx", self.metrics * 4)
        base = self.table("cmap", 4)
        count = self.u16(base + 2)
        require(0 < count <= 64 and 4 + count * 8 <= self.tables["cmap"][1], "SFNT_CMAP_BUDGET")
        admitted = []
        for i in range(count):
            at = base + 4 + i * 8
            platform, encoding, relative = self.u16(at), self.u16(at + 2), self.u32(at + 4)
            require(relative + 2 <= self.tables["cmap"][1], "SFNT_CMAP_BOUNDS")
            start = base + relative
            format_id = self.u16(start)
            if (platform == 0 or (platform == 3 and encoding in [1, 10])) and format_id in [4, 12]:
                length = self.u16(start + 2) if format_id == 4 else self.u32(start + 4)
                require(0 < length <= self.tables["cmap"][1] - relative, "SFNT_CMAP_BOUNDS")
                admitted.append((platform != 3, format_id != 4, start, length, format_id))
        require(admitted, "SFNT_UNICODE_CMAP_REQUIRED")
        _, _, self.cmap, self.cmap_length, self.cmap_format = sorted(admitted)[0]

    def u16(self, at):
        require(0 <= at <= len(self.data) - 2, "SFNT_READ_BOUNDS")
        return struct.unpack_from(">H", self.data, at)[0]

    def u32(self, at):
        require(0 <= at <= len(self.data) - 4, "SFNT_READ_BOUNDS")
        return struct.unpack_from(">I", self.data, at)[0]

    def table(self, name, minimum):
        require(self.tables[name][1] >= minimum, "SFNT_TABLE_LENGTH")
        return self.tables[name][0]

    def gid(self, code):
        require(32 <= code <= 126, "ASCII_TEXT_PROFILE_REQUIRED")
        base = self.cmap
        if self.cmap_format == 4:
            count2 = self.u16(base + 6)
            require(count2 % 2 == 0 and 0 < count2 <= 4096 and 16 + count2 * 4 <= self.cmap_length, "SFNT_CMAP4_BUDGET")
            count = count2 // 2
            for i in range(count):
                end, start = self.u16(base + 14 + i * 2), self.u16(base + 16 + count2 + i * 2)
                if start <= code <= end:
                    delta = self.u16(base + 16 + count2 * 2 + i * 2)
                    word = base + 16 + count2 * 3 + i * 2
                    offset = self.u16(word)
                    if offset == 0: gid = (code + delta) & 65535
                    else:
                        at = word + offset + 2 * (code - start)
                        require(base <= at <= base + self.cmap_length - 2, "SFNT_CMAP4_BOUNDS")
                        raw_gid = self.u16(at); gid = (raw_gid + delta) & 65535 if raw_gid else 0
                    require(0 < gid < self.glyphs, "SFNT_GLYPH_PROFILE")
                    return gid
        else:
            count = self.u32(base + 12)
            require(0 < count <= 4096 and 16 + count * 12 <= self.cmap_length, "SFNT_CMAP12_BUDGET")
            for i in range(count):
                at = base + 16 + i * 12
                first, last, first_gid = self.u32(at), self.u32(at + 4), self.u32(at + 8)
                if first <= code <= last:
                    gid = first_gid + code - first
                    require(0 < gid < self.glyphs, "SFNT_GLYPH_PROFILE"); return gid
        raise ProfileError("SFNT_GLYPH_MISSING")

    def measure(self, text):
        ids = [self.gid(ord(c)) for c in text]
        widths = [self.u16(self.hmtx + min(gid, self.metrics - 1) * 4) * 1000 / self.units for gid in ids]
        return ids, widths


def font_proof(pdf, action, font_path, checks):
    spec, observed = SPECS[action], operators(pdf)
    if action == "remove":
        checks.add("REMOVE_NO_SELECTED_SHOW", len(observed["shows"]) == 1 and observed["shows"][0]["payload"] == [b"KEEP_T033"])
        return dict(selectedFont=None)
    fonts = pdf.pages[0]["/Resources"]["/Font"]
    targets = [s for s in observed["shows"] if s["font"] not in ["/F1", "/Unused"]]
    require(len(targets) == 1, "ONE_GENERATED_TEXT_SHOW_REQUIRED")
    show = targets[0]
    type0 = fonts[show["font"]]
    require(type0.get("/Subtype") == "/Type0" and type0.get("/Encoding") == "/Identity-H" and len(type0["/DescendantFonts"]) == 1, "FONT_PROFILE")
    cidfont = type0["/DescendantFonts"][0].get_object()
    program = cidfont["/FontDescriptor"]["/FontFile2"].get_data()
    checks.add("FONT_PROGRAM", program == read_bounded(font_path))
    expected_ids, advances = SFNT(read_bounded(font_path)).measure(spec["text"])
    advance = sum(advances) * spec["size"] / 1000
    expected_x = 72 + ((300 - advance) / 2 if spec["alignment"] == "center" else 0)
    checks.add("FONT_STYLE_GEOMETRY", show["size"] == spec["size"] and show["color"] == spec["color"]
               and show["matrix"][:4] == [1, 0, 0, 1] and abs(show["matrix"][4] - expected_x) <= 0.001 and show["matrix"][5] == spec["origin"][1],
               dict(expectedOrigin=[expected_x, spec["origin"][1]], actualMatrix=show["matrix"], actualSize=show["size"], actualColor=show["color"]))
    mapping = cidfont["/CIDToGIDMap"].get_data()
    widths, tokens, i = {}, cidfont["/W"], 0
    while i < len(tokens):
        first, i = int(tokens[i]), i + 1
        require(0 <= first <= 4096, "WIDTH_BUDGET")
        if isinstance(tokens[i], list):
            require(len(tokens[i]) <= 4096, "WIDTH_BUDGET")
            for offset, width in enumerate(tokens[i]): widths[first + offset] = float(width)
            i += 1
        else:
            last, width = int(tokens[i]), float(tokens[i + 1]); i += 2
            require(first <= last <= 4096, "WIDTH_BUDGET")
            widths.update({cid: width for cid in range(first, last + 1)})
    unicode_stream = type0["/ToUnicode"].get_data().decode("ascii")
    actual_ids, positions, actual_widths, actual_unicode, cursor = [], [], [], [], 0.0
    for token in show["payload"]:
        if isinstance(token, float): cursor -= token * spec["size"] / 1000; continue
        require(len(token) % 2 == 0, "CID_PAYLOAD_PROFILE")
        for n in range(0, len(token), 2):
            cid = int.from_bytes(token[n:n + 2], "big")
            require(0 < cid <= 4096 and cid * 2 + 2 <= len(mapping) and cid in widths, "CID_MAPPING_PROFILE")
            actual_ids.append(int.from_bytes(mapping[cid * 2:cid * 2 + 2], "big"))
            positions.append(cursor); actual_widths.append(widths[cid]); cursor += widths[cid] * spec["size"] / 1000
            matches = re.findall(r"<%04X>\s*<([0-9A-F]+)>" % cid, unicode_stream)
            require(len(matches) == 1, "CMAP_MAPPING_PROFILE"); actual_unicode.append(bytes.fromhex(matches[0]).decode("utf-16-be"))
    checks.add("FONT_GLYPHS", actual_ids == expected_ids and "".join(actual_unicode) == spec["text"])
    expected_positions, cursor = [], 0.0
    for width in advances: expected_positions.append(cursor); cursor += width * spec["size"] / 1000
    checks.add("FONT_SFNT_WIDTHS_TJ", len(actual_widths) == len(advances) and all(abs(a - b) <= 0.000001 for a, b in zip(actual_widths, advances))
               and len(positions) == len(expected_positions) and all(abs(a - b) <= 0.001 for a, b in zip(positions, expected_positions)))
    return dict(selectedFontSHA256=sha(program), expectedBaseline=[expected_x, spec["origin"][1]], glyphCount=len(actual_ids), independentSFNTAdvance=advance)


def content_proof(source, candidate, action, checks):
    before, after = operators(source), operators(candidate)
    checks.add("UNSELECTED_PAINT_OPERATORS", before["paints"] == after["paints"])
    retained = before["order"] if action == "add" else before["order"][1:]
    actual = after["order"] if action == "remove" else after["order"][:-1]
    checks.add("UNSELECTED_ORDERED_OPERATORS", retained == actual)


def write_pdf(writer, path):
    require(not path.exists(), "QA_OUTPUT_COLLISION")
    with path.open("xb") as output: writer.write(output)
    read_bounded(path)


def reference(source_path, font_path, action, destination):
    import pypdf
    from pypdf.generic import NameObject, DecodedStreamObject
    from reportlab.pdfbase import pdfmetrics
    from reportlab.pdfbase.ttfonts import TTFont as ReportFont
    from reportlab.pdfgen.canvas import Canvas
    source = reader(source_path)
    original = source.pages[0].get_contents().get_data()
    require(original.count(OLD_BLOCK) == 1, "LITERAL_SOURCE_BLOCK_PROFILE")
    writer = pypdf.PdfWriter(clone_from=source)
    content = DecodedStreamObject()
    content.set_data(original if action == "add" else original.replace(OLD_BLOCK, b"", 1))
    writer.pages[0][NameObject("/Contents")] = writer._add_object(content)
    if action != "remove":
        spec = SPECS[action]
        _, widths = SFNT(read_bounded(font_path)).measure(spec["text"])
        advance = sum(widths) * spec["size"] / 1000
        x = 72 + ((300 - advance) / 2 if spec["alignment"] == "center" else 0)
        name = "T038IndependentAndale_" + action
        pdfmetrics.registerFont(ReportFont(name, str(font_path)))
        buffer = io.BytesIO()
        canvas = Canvas(buffer, pagesize=(612, 792), pageCompression=0, invariant=1)
        canvas.setFont(name, spec["size"]); canvas.setFillColorRGB(*spec["color"])
        canvas.drawString(x, spec["origin"][1], spec["text"]); canvas.showPage(); canvas.save()
        overlay = pypdf.PdfReader(io.BytesIO(buffer.getvalue()), strict=True)
        writer.pages[0].merge_page(overlay.pages[0])
    write_pdf(writer, destination)


def render(path, directory, label, dpi, lock):
    from PIL import Image
    prefix = directory / f"{label}-{dpi}"
    consumer("pdftoppm", ["-r", dpi, "-png", path, prefix], lock)
    images = []
    for page in [1, 2]:
        output = prefix.with_name(prefix.name + f"-{page}.png")
        require(output.is_file() and output.stat().st_size <= 8 * 1024 * 1024, "RENDER_OUTPUT_PROFILE")
        with Image.open(output) as image:
            require(image.size == (612 * dpi // 72, 792 * dpi // 72), "RENDER_DIMENSIONS")
            images.append(image.convert("RGB"))
    return images


def difference(a, b):
    from PIL import ImageChops
    delta = ImageChops.difference(a, b)
    return dict(exact=delta.getbbox() is None, bounds=delta.getbbox(), sha256=sha(delta.tobytes()))


def render_proof(source, published, reference_path, action, directory, lock, checks):
    from PIL import ImageChops
    details, positives = [], {}
    for dpi in [72, 144]:
        before, actual, expected = (render(p, directory, label, dpi, lock) for p, label in [(source, "source"), (published, "published"), (reference_path, "reference")])
        positives[dpi] = actual
        scale = dpi // 72
        x, y, w, h = SPECS[action]["frame"]
        box = (x * scale, (792 - y - h) * scale, (x + w) * scale, (792 - y) * scale)
        unselected = difference(before[1], actual[1])
        delta = ImageChops.difference(before[0], actual[0])
        outside = delta.copy(); outside.paste((0, 0, 0), box)
        selected = difference(actual[0].crop(box), expected[0].crop(box))
        checks.add(f"RENDER_{dpi}_UNSELECTED_PAGE_EXACT", unselected["exact"])
        checks.add(f"RENDER_{dpi}_OUTSIDE_LITERAL_FRAME_EXACT", outside.getbbox() is None)
        checks.add(f"RENDER_{dpi}_SELECTED_INK_CHANGED", delta.getbbox() is not None)
        checks.add(f"REFERENCE_RENDER_{dpi}_EXACT", selected["exact"], selected)
        checks.add(f"REFERENCE_{dpi}_UNSELECTED_PAGE_EXACT", difference(before[1], expected[1])["exact"])
        details.append(dict(dpi=dpi, literalFrame=box, actualVsReferenceSelected=selected, changedBounds=delta.getbbox(),
                            sourcePage2SHA256=sha(before[1].tobytes()), publishedPage2SHA256=sha(actual[1].tobytes()),
                            actualPage1SHA256=sha(actual[0].tobytes()), referencePage1SHA256=sha(expected[0].tobytes())))
    return details, positives


def mutate(published, destination, mutation):
    """QA-only copy. Fixed mutations; no supplied script, candidate rewrite or RPC."""
    import pypdf
    from pypdf.generic import (NameObject, ContentStream, DecodedStreamObject, ByteStringObject, DictionaryObject,
                              NumberObject, FloatObject)
    source = reader(published)
    writer = pypdf.PdfWriter(clone_from=source)
    page = writer.pages[0]
    if mutation in ["widget-identity", "widget-page"]:
        annots = page["/Annots"]
        indices = [i for i, ref in enumerate(annots) if ref.get_object().get("/Subtype") == "/Widget"]
        require(len(indices) == 1, "NEGATIVE_WIDGET_PROFILE")
        index = indices[0]
        widget = annots[index].get_object()
        if mutation == "widget-identity":
            annots[index] = writer._add_object(DictionaryObject({key: value for key, value in widget.items()}))
        else:
            widget[NameObject("/P")] = writer.pages[1].indirect_reference
    elif mutation == "unused-resource": del page["/Resources"]["/Font"]["/Unused"]
    elif mutation == "info": del writer._info.get_object()["/Title"]
    elif mutation == "page2":
        stream = DecodedStreamObject(); stream.set_data(b"q\nQ\n")
        writer.pages[1][NameObject("/Contents")] = writer._add_object(stream)
    else:
        content = ContentStream(page.get("/Contents"), writer)
        if mutation == "visible-old":
            stream = DecodedStreamObject(); stream.set_data(content.get_data() + b"\n" + OLD_BLOCK)
            page[NameObject("/Contents")] = writer._add_object(stream)
            write_pdf(writer, destination); return
        target, shown = False, False
        for i, (args, op) in enumerate(content.operations):
            if op == b"BT": target = False
            if op == b"Tf": target = str(args[0]) not in ["/F1", "/Unused"]
            if target and op in [b"Tj", b"TJ"]:
                if mutation == "wrong-glyph":
                    payload = args if op == b"Tj" else args[0]
                    strings = [(j, token.original_bytes if hasattr(token, "original_bytes") else bytes(token))
                               for j, token in enumerate(payload)
                               if hasattr(token, "original_bytes") or isinstance(token, bytes)]
                    require(strings and all(len(data) >= 2 and len(data) % 2 == 0 for _, data in strings),
                            "NEGATIVE_GLYPH_PROFILE")
                    first, data = strings[0]
                    # The actual measured TJ emits one two-byte CID per string.
                    # Select a different admitted CID across strings, not only
                    # from a hypothetical multi-glyph first string.
                    replacement = next((value[k:k + 2] for _, value in strings
                                        for k in range(0, len(value), 2) if value[k:k + 2] != data[:2]), None)
                    require(replacement is not None, "NEGATIVE_GLYPH_PROFILE")
                    payload[first] = ByteStringObject(replacement + data[2:])
                elif mutation == "baseline": content.operations.insert(i, ([NumberObject(0), NumberObject(8)], b"Td"))
                elif mutation == "color": content.operations.insert(i, ([FloatObject(1), FloatObject(0), FloatObject(0)], b"rg"))
                else: raise ProfileError("UNSUPPORTED_NEGATIVE")
                shown = True; break
        require(shown, "NEGATIVE_TARGET_MISSING")
        page[NameObject("/Contents")] = writer._add_object(content)
    write_pdf(writer, destination)


def calibrations(source_path, published, font_path, action, directory, lock, positives, positive_checks):
    import pikepdf
    rows = []
    baseline = {r["code"]: r["passed"] for r in positive_checks.rows}
    normal_counts = text_checks(published, action, lock, Checks())
    def paired(label, intended_code, evaluate, visible=False, hidden=False, identical_paint=False):
        path = directory / (label + "-negative.pdf")
        if hidden:
            # pikepdf is only a mutant constructor; pypdf/Poppler do the proof.
            with pikepdf.open(published) as pdf:
                require("/F1" in pdf.pages[0].Resources.Font, "HIDDEN_MUTANT_PROFILE")
                # Use a disjoint literal baseline: Poppler deliberately deduplicates
                # coincident identical shows in the Add fixture at y=700. The
                # historical overlapping control remains in r2 with exact counts.
                extra = pikepdf.Stream(pdf, b"\nBT /F1 18 Tf 3 Tr 1 0 0 1 72 560 Tm (OLD_T033) Tj ET\n")
                existing = pdf.pages[0].obj["/Contents"]
                streams = list(existing) if isinstance(existing, pikepdf.Array) else [existing]
                pdf.pages[0].obj["/Contents"] = pikepdf.Array(streams + [extra])
                pdf.save(path)
        else: mutate(published, path, label)
        local = Checks()
        observations = evaluate(path, local)
        per_extractor = {}
        if hidden:
            require(isinstance(observations, dict) and set(observations) == {"pypdf", "Poppler"}, "HIDDEN_EXTRACTOR_OBSERVATIONS")
            for name in ["pypdf", "Poppler"]:
                normal_old, mutant_old = normal_counts[name]["old"], observations[name]["old"]
                per_extractor[name] = dict(normalCounts=normal_counts[name], mutantCounts=observations[name],
                    normalExpectedCount=normal_old == SPECS[action]["old"],
                    extraOldObserved=mutant_old == normal_old + 1)
        each_extractor_detected = all(value["normalExpectedCount"] and value["extraOldObserved"]
                                      for value in per_extractor.values()) if hidden else True
        failures = local.result()["failedCodes"]
        normal = baseline.get(intended_code) is True
        expected_failure = intended_code in failures
        unchanged_other_graphs = set(failures) == {intended_code} if label == "widget-identity" else True
        render_rows = []
        if hidden or visible or identical_paint:
            for dpi in [72, 144]:
                images = render(path, directory, label + "-negative", dpi, lock)
                differences = [difference(a, b) for a, b in zip(positives[dpi], images)]
                render_rows.append(dict(dpi=dpi, pages=differences))
            visual_ok = (all(d["exact"] for row in render_rows for d in row["pages"]) if hidden or identical_paint
                         else all(not row["pages"][0]["exact"] and row["pages"][1]["exact"] for row in render_rows))
        else: visual_ok = True
        rows.append(dict(origin="QA-only mutant of exact published positive", label=label, sha256=sha(read_bounded(path)),
                         expectedCalibrationFailureCode=intended_code, observedFailureCodes=failures,
                         normalExpectedControlPassed=normal, intendedFailureObserved=expected_failure,
                         renders=render_rows, requiredVisualControlPassed=visual_ok,
                         hiddenTextPosition=[72, 560] if hidden else None,
                         perExtractorObservations=per_extractor, eachExtractorDetectedExtraOld=each_extractor_detected,
                         otherStructuralChecksUnchanged=unchanged_other_graphs,
                         calibrated=normal and expected_failure and visual_ok and each_extractor_detected and unchanged_other_graphs))
    old_code = "TEXT_OLD_ABSENT" if SPECS[action]["old"] == 0 else "TEXT_OLD_COUNT"
    paired("hidden-old", old_code, lambda p, c: text_checks(p, action, lock, c), hidden=True)
    if action == "remove":
        paired("visible-old", old_code, lambda p, c: text_checks(p, action, lock, c), visible=True)
    else:
        paired("wrong-glyph", "FONT_GLYPHS", lambda p, c: font_proof(reader(p), action, font_path, c), visible=True)
        paired("baseline", "FONT_STYLE_GEOMETRY", lambda p, c: font_proof(reader(p), action, font_path, c), visible=True)
        paired("color", "FONT_STYLE_GEOMETRY", lambda p, c: font_proof(reader(p), action, font_path, c), visible=True)
    for label, code in [("unused-resource", "RESOURCE_UNUSED"), ("info", "INFO_GRAPH_ENCODED"), ("page2", "PAGE_1_CONTENT_ENCODED")]:
        paired(label, code, lambda p, c: structural(reader(source_path), reader(p), action, c))
    paired("widget-identity", "WIDGET_FIELD_PAGE_IDENTITY",
           lambda p, c: structural(reader(source_path), reader(p), action, c), identical_paint=True)
    paired("widget-page", "WIDGET_FIELD_PAGE_IDENTITY",
           lambda p, c: structural(reader(source_path), reader(p), action, c))
    return rows


def verify_case(action, case, output, lock):
    directory = output / action
    directory.mkdir()
    artifacts = case["artifacts"]
    source, published = artifacts["original"]["path"], artifacts["published"]["path"]
    font = artifacts.get("selected-font", {}).get("path")
    checks = Checks()
    result = dict(caseID=case["caseID"], origin="Exact exported xcresult actual published artifact", manifest=case["manifest"],
                  hashes={k: dict(sha256=sha(v["data"]), byteCount=len(v["data"])) for k, v in artifacts.items()},
                  expected=expected_receipt(action), observationsAreNotXCTestPass=True, limits=LIMITS)
    try:
        src, candidate = reader(source), reader(published)
        result["independentTextCounts"] = text_checks(published, action, lock, checks)
        result["referenceIdentityObservations"] = structural(src, candidate, action, checks)
        content_proof(src, candidate, action, checks)
        result["fontAndLiteralGeometry"] = font_proof(candidate, action, font, checks)
        reference_path = directory / "qa-only-literal-reference.pdf"
        reference(source, font, action, reference_path)
        result["reference"] = dict(origin="QA-only source plus literal requested text/font; never candidate-derived geometry", sha256=sha(read_bounded(reference_path)))
        result["renders"], positives = render_proof(source, published, reference_path, action, directory, lock, checks)
        result["negativeCalibrations"] = calibrations(source, published, font, action, directory, lock, positives, checks)
        checks.add("ALL_INTENDED_NEGATIVE_CALIBRATIONS", all(r["calibrated"] for r in result["negativeCalibrations"]))
    except ProfileError as error:
        checks.add(error.code, False)
    except Exception as error:
        # Infrastructure/unsupported consumer errors never count as calibrated
        # refusal or PASS. Preserve type only, no document/path exception text.
        checks.add("CONSUMER_INFRASTRUCTURE_" + type(error).__name__, False)
    checks.add("EXPORTED_ATTACHMENTS_UNCHANGED", all(read_bounded(item["path"]) == item["data"] for item in artifacts.values()))
    result.update(checks.result())
    result["status"] = "PASS" if result["assertionCount"] > 0 and not result["failedCodes"] else "FAIL"
    (directory / "report.json").write_text(json.dumps(result, indent=2) + "\n")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", action="append", required=True, help="Exact unmodified xcresult exported manifest.json; repeat for separate exports")
    parser.add_argument("--output", required=True, help="New owned directory under Documentation/Evidence/T038")
    args = parser.parse_args()
    require(sys.flags.isolated == 1 and Path(sys.executable).absolute() == ROOT / ".hermes/qa-tools/bin/python"
            and Path(sys.prefix).resolve() == (ROOT / ".hermes/qa-tools").resolve(), "PINNED_ISOLATED_PYTHON_REQUIRED")
    require(1 <= len(args.manifest) <= 4, "MANIFEST_COUNT")
    output = owned(Path(args.output), exists=False)
    require(not output.exists() and output.parent.is_dir() and re.fullmatch(r"text-[A-Za-z0-9._-]+", output.name) is not None, "NEW_OWNED_OUTPUT_DIRECTORY_REQUIRED")
    output.mkdir()
    report = dict(profile="T038-TEXT-four-action-v2-review-proof", status="FAIL", textSubsetOnly=True, allQ2Accepted=False, limits=LIMITS, cases=[])
    try:
        # Fixed repository checker only. No user-controlled Python/eval/plugins.
        lock = runpy.run_path(str(ROOT / "Tests/Tools/verify-output.py"))["check_toolchain"]()
        versions = {x["name"].lower(): x["version"] for x in lock["pythonDistributions"]}
        require(all(versions.get(name) == version for name, version in {
            "pypdf": "7.0.1", "pillow": "13.0.0", "reportlab": "5.1.0", "pikepdf": "10.18.0"}.items()), "TEXT_CONSUMER_PINS_REQUIRED")
        require(all(next((x.get("version") for x in lock["executables"] if x["name"] == name), None) == name + " version 26.10.0"
                    for name in ["pdftotext", "pdftoppm"]), "TEXT_POPPLER_PINS_REQUIRED")
        report["consumerPins"] = dict(pythonVersion=lock["pythonVersion"],
            distributions=[dict(name=x["name"], version=x["version"]) for x in lock["pythonDistributions"]],
            executables=[dict(name=x["name"], version=x.get("version"), sha256=x["sha256"]) for x in lock["executables"]])
        matrix_bytes = read_bounded(EVIDENCE / "q2-required-case-matrix.json")
        matrix = json.loads(matrix_bytes)
        require(set(matrix["families"]["text"]) == {"Q2-TXT-" + action.upper() for action in SPECS}, "TEXT_MATRIX_MISMATCH")
        report["matrix"] = dict(sha256=sha(matrix_bytes), textCases=matrix["families"]["text"],
            otherNamedCasesNotCertified={name: ids for name, ids in matrix["families"].items() if name != "text"},
            additionalTextProfilesNotCertified=matrix["mandatoryProfiles"]["text"])
        cases = load_exports(args.manifest)
        for action in ["change", "add", "format", "remove"]:
            report["cases"].append(verify_case(action, cases[action], output, lock))
        report["status"] = "PASS" if len(report["cases"]) == 4 and all(c["status"] == "PASS" for c in report["cases"]) else "FAIL"
        report["assertionCount"] = sum(c["assertionCount"] for c in report["cases"])
        report["passedCount"] = sum(c["passedCount"] for c in report["cases"])
    except ProfileError as error: report["fatalCode"] = error.code
    except Exception as error: report["fatalCode"] = "INFRASTRUCTURE_" + type(error).__name__
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(dict(status=report["status"], profile=report["profile"], caseCount=len(report["cases"]),
                          fatalCode=report.get("fatalCode"), report=str((output / "report.json").relative_to(ROOT)))))
    return 0 if report["status"] == "PASS" else 1


if __name__ == "__main__":
    try: raise SystemExit(main())
    except ProfileError as error:
        print(json.dumps(dict(status="FAIL", fatalCode=error.code)))
        raise SystemExit(1)
