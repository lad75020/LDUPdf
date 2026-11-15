#!/usr/bin/env python3
"""SOURCE ONLY handoff. Parent runs with the existing isolated Conda interpreter.

Prepare two explicitly selected QA resources; never imported by LDUPdf or by the
independent forensic consumer. No subprocess, package installation, registration,
font lookup or app resource packaging. Existing cache/output roots are refused.
On failure retain the partial owned files for inspection, never publish manifest.
"""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import stat
import sys
import time
import urllib.request

CAP = 262144
DOWNLOAD_CAP = 50 * 1024 * 1024
REPO = Path(__file__).absolute().parents[2]
PROFILES = {
    "cjk": {
        "commit": "66a36c8c94b1a5d992ee4e7f392fccfe4945767c",
        "fontURL": "https://raw.githubusercontent.com/google/fonts/66a36c8c94b1a5d992ee4e7f392fccfe4945767c/ofl/notosansjp/NotoSansJP%5Bwght%5D.ttf",
        "fontBytes": 9589900,
        "fontGitBlobSHA1": "cdd8f083c1f5928ff3361f8cda4d3fc9462cbe89",
        "licenseURL": "https://raw.githubusercontent.com/google/fonts/66a36c8c94b1a5d992ee4e7f392fccfe4945767c/ofl/notosansjp/OFL.txt",
        "licenseBytes": 4388,
        "licenseGitBlobSHA1": "1c9f43281b8f216c5461fe9ac729afbade7724e4",
        "family": "LDUPdfQACJK", "postScriptName": "LDUPdfQACJK-Regular",
        "axes": {"wght": 400},
        "texts": ["Résumé 日本語のテキスト", "日本語 編集"],
    },
    "ligature": {
        "commit": "8b0a1d0f5983c89bc2b93f1b5fb55f9e252744b5",
        "fontURL": "https://raw.githubusercontent.com/google/fonts/8b0a1d0f5983c89bc2b93f1b5fb55f9e252744b5/ofl/notoserif/NotoSerif%5Bwdth%2Cwght%5D.ttf",
        "fontBytes": 1887192,
        "fontGitBlobSHA1": "7664d59c95d6c589f7b15017a218f7a42b93f86d",
        "licenseURL": "https://raw.githubusercontent.com/google/fonts/8b0a1d0f5983c89bc2b93f1b5fb55f9e252744b5/ofl/notoserif/OFL.txt",
        "licenseBytes": 4396,
        "licenseGitBlobSHA1": "6843f31878c9945e1e71e1baa275546b4eefead8",
        "family": "LDUPdfQALigature", "postScriptName": "LDUPdfQALigature-Regular",
        "axes": {"wght": 400, "wdth": 100},
        "texts": ["office affinity ffi fl fi"],
    },
}


def need(condition, message):
    if not condition:
        raise RuntimeError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def blob(data):
    return hashlib.sha1(b"blob " + str(len(data)).encode("ascii") + b"\0" + data).hexdigest()


def safe_path(argument, relative):
    value = Path(argument)
    need(".." not in value.parts, "Traversal is forbidden")
    value = value if value.is_absolute() else REPO / value
    expected = REPO / relative
    need(value == expected, "Only the exact owned cache/output root is allowed")
    for parent in [REPO, *value.relative_to(REPO).parents]:
        # Relative parents are checked below with their repository anchor.
        candidate = parent if parent.is_absolute() else REPO / parent
        need(not candidate.is_symlink(), "Symlink ancestor is forbidden")
    cursor = REPO
    for component in value.relative_to(REPO).parts:
        cursor = cursor / component
        need(not cursor.is_symlink(), "Symlink path is forbidden")
        if cursor.exists():
            need(stat.S_ISDIR(cursor.lstat().st_mode), "Non-directory ancestor")
    need(not value.exists(), "Existing resource root refused; inspect it and select a clean parent run")
    return value


def exclusive(path, data):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise RuntimeError("Redirect refused: only the exact pinned raw URL is admitted")


def download(url, count, expected_blob):
    need(url in {p[k] for p in PROFILES.values() for k in ("fontURL", "licenseURL")}, "Unpinned URL")
    deadline = time.monotonic() + 120
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    data = bytearray()
    with opener.open(urllib.request.Request(url, headers={"User-Agent": "LDUPdf-QA-resource-preparation"}), timeout=15) as response:
        need(response.status == 200 and response.geturl() == url, "Unexpected response URL/status")
        if response.headers.get("Content-Length") is not None:
            need(int(response.headers["Content-Length"]) == count, "Unexpected Content-Length")
        while True:
            need(time.monotonic() < deadline, "Bounded resource download timed out")
            chunk = response.read(65536)
            if not chunk:
                break
            data.extend(chunk)
            need(len(data) <= min(count, DOWNLOAD_CAP), "Download byte cap")
    data = bytes(data)
    need(len(data) == count and blob(data) == expected_blob, "Pinned size/Git blob mismatch")
    return data


def ligatures(font):
    """Read actual liga-associated lookup records, including extension lookups."""
    if "GSUB" not in font:
        return [], []
    table = font["GSUB"].table
    records = table.FeatureList.FeatureRecord if table.FeatureList else []
    tags = sorted({r.FeatureTag for r in records})
    result = []
    for record in records:
        if record.FeatureTag != "liga":
            continue
        for index in record.Feature.LookupListIndex:
            lookup = table.LookupList.Lookup[index]
            for subtable in lookup.SubTable:
                kind = lookup.LookupType
                if kind == 7:
                    kind, subtable = subtable.ExtensionLookupType, subtable.ExtSubTable
                if kind == 4:
                    for first, values in subtable.ligatures.items():
                        for value in values:
                            result.append({"inputGlyphs": [first, *value.Component],
                                           "outputGlyph": value.LigGlyph,
                                           "outputGID": font.getGlyphID(value.LigGlyph)})
    return tags, result


def prepare(key, profile, original, license_data, output, version):
    from fontTools import subset
    from fontTools.ttLib import TTFont
    from fontTools.varLib.instancer import instantiateVariableFont

    license_text = license_data.decode("utf-8")
    need("SIL OPEN FONT LICENSE" in license_text and "Version 1.1" in license_text, "Expected OFL 1.1")
    font = TTFont(io.BytesIO(original), recalcTimestamp=False)
    original_type = font["OS/2"].fsType
    need(original_type & (0x0002 | 0x0100 | 0x0200) == 0, "Embedding/subsetting restricted by actual fsType")
    original_copyright = font["name"].getDebugName(0)
    need(bool(original_copyright), "Missing source copyright")
    need("fvar" in font and {a.axisTag for a in font["fvar"].axes} == set(profile["axes"]), "Unexpected variable axes")
    font = instantiateVariableFont(font, profile["axes"], inplace=False, optimize=True)
    # Freeze ordinary TrueType coordinate rounding before recording the source
    # outline oracle. This is still the upstream static instance, before subset
    # or naming changes; neither a synthetic outline nor a producer adjustment.
    instanced = io.BytesIO()
    font.save(instanced, reorderTables=True)
    instanced_sha = sha(instanced.getvalue())
    font = TTFont(io.BytesIO(instanced.getvalue()), recalcTimestamp=False)
    required = set(range(32, 127)) | set(map(ord, "Café Résumé" + "".join(profile["texts"])))
    cmap = font.getBestCmap()
    need(all(cp in cmap and font.getGlyphID(cmap[cp]) > 0 for cp in required), "Required source glyph missing")
    source_outlines = {}
    for cp in sorted(required):
        if chr(cp).isspace():
            continue
        coordinates, endpoints, flags = font["glyf"][cmap[cp]].getCoordinates(font["glyf"])
        source_outlines[str(cp)] = sha(json.dumps(
            [list(map(list, coordinates)), list(endpoints), list(flags)],
            separators=(",", ":")).encode())
    optional = {cp for cp in range(0xFB00, 0xFB05) if cp in cmap and font.getGlyphID(cmap[cp]) > 0}
    requested = sorted(required | optional)
    options = subset.Options()
    options.layout_features = ["*"]  # Keep liga, ccmp, kern, GPOS and their closure.
    options.name_IDs = ["*"]
    options.name_legacy = True
    options.name_languages = ["*"]
    options.notdef_outline = True
    options.recalc_timestamp = False
    subsetter = subset.Subsetter(options=options)
    subsetter.populate(unicodes=requested)
    subsetter.subset(font)
    name = font["name"]
    renamed = {1: profile["family"], 2: "Regular", 3: profile["postScriptName"] + ";QA;1",
               4: profile["family"] + " Regular", 6: profile["postScriptName"],
               16: profile["family"], 17: "Regular"}
    name.names = [n for n in name.names if n.nameID not in renamed]
    for name_id, value in renamed.items():
        name.setName(value, name_id, 3, 1, 0x409)
        name.setName(value, name_id, 1, 0, 0)
    # Retain source copyright, RAW OFL and its acknowledgement. Derivative names
    # avoid every upstream reserved name and imply no author endorsement.
    name.setName(license_text, 13, 3, 1, 0x409)
    name.setName("https://openfontlicense.org", 14, 3, 1, 0x409)
    name.setName("QA-only static subset; modified by LDUPdf qualification. No upstream endorsement.", 10, 3, 1, 0x409)
    buffer = io.BytesIO()
    font.save(buffer, reorderTables=True)
    data = buffer.getvalue()
    need(0 < len(data) <= CAP and data[:4] == b"\x00\x01\x00\x00", "Derivative must be bounded static TrueType")
    verified = TTFont(io.BytesIO(data), recalcTimestamp=False, checkChecksums=2)
    tags = sorted(verified.reader.keys())
    need(set(["glyf", "loca", "cmap", "head", "hhea", "hmtx", "maxp", "OS/2", "name", "post"]).issubset(tags), "Missing static table")
    need(not set(["fvar", "gvar", "HVAR", "VVAR", "MVAR", "avar", "cvar", "CFF ", "CFF2"]).intersection(tags), "Unexpected variable/CFF table")
    padded = data + b"\0" * ((-len(data)) % 4)
    checksum = sum(int.from_bytes(padded[i:i+4], "big") for i in range(0, len(padded), 4)) & 0xFFFFFFFF
    need(checksum == 0xB1B0AFBA, "Invalid full SFNT checksum")
    need(verified["OS/2"].fsType == original_type, "Do not falsify embedding flags")
    need(verified["name"].getDebugName(0) == original_copyright, "Copyright must survive")
    need(verified["name"].getDebugName(13) == license_text and
         verified["name"].getDebugName(14) == "https://openfontlicense.org", "Retain the exact OFL acknowledgement")
    for name_id, value in renamed.items():
        need(verified["name"].getDebugName(name_id) == value, "Derivative identity mismatch")
    cmap = verified.getBestCmap()
    coverage = {str(cp): verified.getGlyphID(cmap[cp]) for cp in requested if cp in cmap}
    need(len(coverage) == len(requested) and all(coverage.values()), "All requested cmap entries must be nonzero")
    need(0x1F600 not in cmap, "Missing-glyph negative must really be absent")
    outlines = {}
    for cp in sorted(required):
        if chr(cp).isspace():
            continue
        glyph = verified["glyf"][cmap[cp]]
        coordinates, endpoints, flags = glyph.getCoordinates(verified["glyf"])
        need(len(coordinates) > 0 and len(endpoints) > 0, "Non-whitespace glyph must have real contours")
        payload = [list(map(list, coordinates)), list(endpoints), list(flags)]
        outlines[str(cp)] = {"sha256": sha(json.dumps(payload, separators=(",", ":")).encode()),
                             "contours": len(endpoints), "points": len(coordinates)}
        need(outlines[str(cp)]["sha256"] == source_outlines[str(cp)], "Subsetting must preserve actual instanced upstream outlines")
    if key == "cjk":
        cjk = [ord(c) for c in "日本語のテキスト編集"]
        need(len({outlines[str(cp)]["sha256"] for cp in cjk}) == len(set(cjk)), "Identical-box CJK is forbidden")
    feature_tags, actual_ligatures = ligatures(verified)
    if key == "ligature":
        for text in ("fi", "ffi"):
            expected = [cmap[ord(c)] for c in text]
            need(any(r["inputGlyphs"] == expected and r["outputGID"] > 0 for r in actual_ligatures), "Actual liga fi/ffi records required")
    filename = profile["postScriptName"] + ".ttf"
    exclusive(output / filename, data)
    license_file = key + "-OFL.txt"
    exclusive(output / license_file, license_data)
    return {"source": profile, "sourceSHA256": sha(original), "sourceGitBlobSHA1": blob(original),
            "licenseFile": license_file, "licenseSHA256": sha(license_data), "licenseGitBlobSHA1": blob(license_data),
            "rawLicenseText": license_text, "sourceCopyright": original_copyright,
            "fontToolsVersion": version, "instanceAxes": profile["axes"], "instancedSHA256": instanced_sha,
            "file": filename, "postScriptName": profile["postScriptName"],
            "sha256": sha(data), "byteCount": len(data), "fsType": original_type,
            "tableTags": tags, "numGlyphs": verified["maxp"].numGlyphs,
            "requiredCodepoints": sorted(required), "optionalLigatureCodepoints": sorted(optional),
            "cmap": coverage, "outlines": outlines, "instancedSourceOutlineSHA256": source_outlines,
            "GSUBFeatureTags": feature_tags,
            "ligaRecords": actual_ligatures, "sfntChecksum": "%08x" % checksum,
            "QAOnly": True, "productionPackaged": False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", default=".scratch/t038-text-font-resource-cache")
    parser.add_argument("--output", default="Documentation/Evidence/T038/text-font-resources")
    args = parser.parse_args()
    cache = safe_path(args.cache, ".scratch/t038-text-font-resource-cache")
    output = safe_path(args.output, "Documentation/Evidence/T038/text-font-resources")
    need(sys.flags.isolated == 1 and Path(sys.prefix).resolve() == Path("/Volumes/WDBlack4TB/opt/miniconda3").resolve(),
         "Run only the explicitly selected Conda interpreter with -I; never the pinned forensic QA environment")
    import fontTools
    need(fontTools.__version__ == "4.63.0", "Use existing Conda fontTools 4.63.0; never modify the QA consumer")
    cache.mkdir(mode=0o700)
    output.mkdir(mode=0o700)
    manifest = {"schemaVersion": 1, "allQ2Accepted": False, "nativeExecution": "UNRUN",
                "scriptSHA256": sha(Path(__file__).read_bytes()), "fontToolsVersion": fontTools.__version__,
                "maximumSelectedFontBytes": CAP, "fonts": {}}
    for key, profile in PROFILES.items():
        original = download(profile["fontURL"], profile["fontBytes"], profile["fontGitBlobSHA1"])
        license_data = download(profile["licenseURL"], profile["licenseBytes"], profile["licenseGitBlobSHA1"])
        exclusive(cache / (key + "-upstream.ttf"), original)
        exclusive(cache / (key + "-upstream-OFL.txt"), license_data)
        manifest["fonts"][key] = prepare(key, profile, original, license_data, output, fontTools.__version__)
    exclusive(output / "manifest.json", (json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode())
    print("Prepared two QA-only static resources and raw OFL licenses; native qualification remains UNRUN.")


if __name__ == "__main__":
    main()
