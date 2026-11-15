#!/usr/bin/env python3
"""Read-only supplemental ST_Xstring check for the qualified inlineStr profile.

The unchanged pinned verifier/openpyxl inline reader exposes encoded text.
Use the SAME pinned package's public decoder once, after proving raw XML and
library values agree. This does not replace structural/security verification.
"""
import argparse
import hashlib
import importlib.metadata
import importlib.util
import inspect
import json
from pathlib import Path
import zipfile
import tempfile

BASE_VERIFIER_SHA256 = "2e81171357df060d34887e879e62997dde760755b4e1b89cd59f6b4bb2338476"

NS = '{http://schemas.openxmlformats.org/spreadsheetml/2006/main}'


def check(path, expected):
    if not __debug__:
        raise RuntimeError('This verification profile requires assertions enabled')
    base_path = Path(__file__).with_name('verify-output.py')
    if hashlib.sha256(base_path.read_bytes()).hexdigest() != BASE_VERIFIER_SHA256:
        raise RuntimeError('Base verifier changed; this supplemental profile must be requalified')
    spec = importlib.util.spec_from_file_location('ldupdf_pinned_verifier', base_path)
    verifier = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(verifier)
    lock = verifier.check_toolchain()  # interpreter, all implementation files/notices/native tools
    from lxml import etree as ET
    import openpyxl
    from openpyxl.utils.escape import unescape
    assert isinstance(expected, list) and 0 < len(expected) <= 1000
    assert all(isinstance(x, str) and len(x) <= 4096 for x in expected)
    with Path(path).open('rb') as source:
        payload = source.read(16 * 1024 * 1024 + 1)
    assert len(payload) <= 16 * 1024 * 1024
    with tempfile.TemporaryDirectory(prefix='ldupdf-inline-profile-', dir=verifier.ROOT / '.hermes') as owned:
        snapshot = Path(owned) / 'candidate.xlsx'
        snapshot.write_bytes(payload)
        # Keep every unchanged package-wide/security check and its supervised
        # reader. Only the known raw-text decoding expectation is separate.
        structural = verifier.verify_one(snapshot, {'counts': {'sheets': 1}}, lock)
        result = _read_inline(snapshot, expected, openpyxl, ET, unescape)
        assert structural['sha256'] == hashlib.sha256(payload).hexdigest()
        assert hashlib.sha256(snapshot.read_bytes()).hexdigest() == structural['sha256']
    result.update({
        'validatedToolchainLockSHA256': verifier.digest(verifier.LOCK),
        'baseVerifierSHA256': BASE_VERIFIER_SHA256,
        'baseStructuralReceipt': structural,
        'checkerSHA256': hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
        'expectationCanonicalSHA256': hashlib.sha256(json.dumps(expected, ensure_ascii=True,
            separators=(',', ':')).encode()).hexdigest(),
    })
    return result


def _read_inline(path, expected, openpyxl, ET, unescape):
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        assert len(entries) <= 512
        assert sum(x.file_size for x in entries) <= 16 * 1024 * 1024
        assert archive.getinfo('xl/worksheets/sheet1.xml').file_size <= 64 * 1024
        xml = archive.read('xl/worksheets/sheet1.xml')
        assert b'<!DOCTYPE' not in xml.upper() and b'<!ENTITY' not in xml.upper()
        sheet = ET.fromstring(xml, parser=ET.XMLParser(
            resolve_entities=False, load_dtd=False, no_network=True, huge_tree=False))
        assert not sheet.getroottree().docinfo.doctype
        cells = sheet.findall('./' + NS + 'sheetData/' + NS + 'row/' + NS + 'c')
        assert len(cells) == len(expected)
        encoded = []
        for index, cell in enumerate(cells, 1):
            assert cell.get('r') == f'A{index}' and cell.get('t') == 'inlineStr'
            assert cell.find(NS + 'f') is None
            inline = cell.find(NS + 'is')
            assert inline is not None
            encoded.append(''.join(node.text or '' for node in inline.iter(NS + 't')))
    workbook = openpyxl.load_workbook(path, read_only=True, data_only=False, keep_links=False)
    try:
        assert len(workbook.worksheets) == 1
        worksheet = workbook.worksheets[0]
        assert worksheet.max_row == len(expected) and worksheet.max_column == 1
        values = [row[0] for row in worksheet.iter_rows(values_only=True)]
        # Do not accidentally decode an already decoded value after an upgrade.
        assert values == encoded, 'Pinned inline-reader/raw-XML profile changed'
        decoded = [unescape(value) for value in values]
        assert decoded == expected, {'actual': decoded, 'expected': expected}
    finally:
        workbook.close()
    decoder = Path(inspect.getfile(unescape))
    return {
        'status': 'PASS',
        'profile': 'single-sheet-inlineStr-public-ST_Xstring-decoder-once',
        'boundary': 'supplements, never hides/replaces pinned structural/security results',
        'fileSHA256': hashlib.sha256(Path(path).read_bytes()).hexdigest(),
        'openpyxlVersion': importlib.metadata.version('openpyxl'),
        'decoderSHA256': hashlib.sha256(decoder.read_bytes()).hexdigest(),
        'encoded': encoded,
        'actual': decoded,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('workbook', type=Path)
    parser.add_argument('expected_json', type=Path)
    parser.add_argument('--report', type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.report.resolve() in {args.workbook.resolve(), args.expected_json.resolve()}:
            parser.error('Report cannot replace an input')
        with args.expected_json.open('rb') as source:
            expected_bytes = source.read(4 * 1024 * 1024 + 1)
        if len(expected_bytes) > 4 * 1024 * 1024:
            raise RuntimeError('Expectation exceeds profile bound')
        result = check(args.workbook, json.loads(expected_bytes))
        result['expectationFileSHA256'] = hashlib.sha256(expected_bytes).hexdigest()
    except Exception as error:
        result = {'status': 'FAIL', 'error': str(error)}
    args.report.write_text(json.dumps(result, indent=2, ensure_ascii=True) + '\n')
    print(json.dumps(result, ensure_ascii=True))
    return 0 if result['status'] == 'PASS' else 1


if __name__ == '__main__':
    raise SystemExit(main())
