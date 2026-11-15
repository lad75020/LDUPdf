#!/usr/bin/env python3
"""Development-only independent consumers. Never imported or bundled by LDUPdf.

All PDF assertions use QPDF/pikepdf structures plus Poppler extraction/rendering,
not PDFium/PDFKit self-reopen. OOXML uses separate reference libraries after
bounded container checks. This is QA evidence, not RuntimeOutputVerifier.
"""
from __future__ import annotations
import argparse
import hashlib
import importlib.metadata as metadata
import io
import json
import os
import re
from pathlib import Path, PurePosixPath
import subprocess
import sys
import tempfile
import signal
import time
import resource
import zipfile


class Rejected(ValueError):
    """An intended document-policy/parser rejection, never an infrastructure error."""
    def __init__(self, code: str):
        self.code = code
        super().__init__(code)


ROOT = Path(__file__).resolve().parents[2]
LOCK = Path(__file__).with_name('toolchain-lock.json')


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def check_toolchain() -> dict:
    lock = json.loads(LOCK.read_text())
    if lock.get('missingLicenseTexts') or lock.get('qualificationStatus') != 'license-inventory-complete-development-only':
        raise RuntimeError('independent consumer license inventory is incomplete')
    if lock.get('pythonVersion') != sys.version:
        raise RuntimeError('independent Python interpreter changed')
    for item in lock['pythonDistributions']:
        for artifact in item['notices']:
            if digest(ROOT / artifact['path']) != artifact['sha256']:
                raise RuntimeError('consumer notice changed')
        for artifact in item['implementationFiles']:
            if digest(Path(artifact['path'])) != artifact['sha256']:
                raise RuntimeError('consumer implementation changed')
        if metadata.version(item['name']) != item['version']:
            raise RuntimeError(f"consumer version mismatch: {item['name']}")
    for item in lock['executables'] + lock['nativeLibraries']:
        path = Path(item['path'])
        if not path.is_file() or digest(path) != item['sha256']:
            raise RuntimeError(f"consumer missing or changed: {item.get('name', 'native library')}")
    return lock


def run_tool(name: str, arguments: list[str], lock: dict) -> bytes:
    executable = next(x['path'] for x in lock['executables'] if x['name'] == name)
    with tempfile.TemporaryFile() as output, tempfile.TemporaryFile() as errors:
        result = subprocess.run([executable, *arguments], stdin=subprocess.DEVNULL,
                                stdout=output, stderr=errors, timeout=45, check=False,
                                env={**os.environ, 'LC_ALL': 'C'})
        if result.returncode:
            raise RuntimeError(f'{name} failed with exit {result.returncode}')
        if output.tell() > 4 * 1024 * 1024 or errors.tell() > 1024 * 1024:
            raise RuntimeError('consumer output cap exceeded')
        output.seek(0)
        return output.read(4 * 1024 * 1024)


def _rtl_key(value: str) -> str:
    import unicodedata
    # Drop bidi controls/whitespace and alef: extractors reorder alef around lam-alef ligatures.
    return ''.join(c for c in value if unicodedata.category(c) not in ('Cf', 'Zs', 'Cc') and c not in '\u0627')


def rtl_match(token: str, text: str) -> bool:
    """Logical-or-visual order match for Arabic/Hebrew tokens after bidi/ligature normalization."""
    if not any('\u0590' <= c <= '\u06ff' for c in token):
        return False
    key, haystack = _rtl_key(token), _rtl_key(text)
    return key in haystack or key[::-1] in haystack


def inspect_pdf(path: Path, expected: dict, lock: dict, scratch: Path) -> dict:
    import pikepdf
    from PIL import Image
    if path.stat().st_size > 256 * 1024 * 1024:
        raise ValueError('input cap exceeded')
    # Fixture role passwords are public synthetic constants, never operator secrets.
    password = expected.get('syntheticPassword', '')
    with pikepdf.open(path, password=password, attempt_recovery=False) as pdf:
        warnings = pdf.check_pdf_syntax()
        # Only two benign, producer-specific qpdf notices are tolerated and recorded: Core Graphics
        # emits an unused object-table slot with offset 0, and a pyHanko incremental revision keeps
        # a /Size above highest-object+1. qpdf states both are handled correctly; every other
        # syntax warning fails the fixture.
        benign = (re.compile(r'object has offset 0 - a common error handled correctly'),
                  re.compile(r'reported number of objects \(\d+\) is not one plus the highest object number'))
        tolerated = [w for w in warnings if any(b.search(w) for b in benign)]
        unexpected = [w for w in warnings if w not in tolerated]
        if unexpected:
            raise ValueError('strict PDF syntax warnings: ' + repr(unexpected))
        pages = len(pdf.pages)
        if pages != expected['pageCount']:
            raise ValueError(f'page count {pages} != {expected["pageCount"]}')
        if pages == 0:
            raise ValueError('no printable pages')
        objects = list(pdf.objects)
        image_objects = [o for o in objects if isinstance(o, pikepdf.Stream)
                         and o.get('/Subtype') == '/Image']
        signatures = [o for o in objects if isinstance(o, pikepdf.Dictionary)
                      and o.get('/Type') == '/Sig']
        if expected.get('certificateSigned') and not signatures:
            raise ValueError('missing actual signature dictionary')
        if expected.get('encrypted') and not pdf.is_encrypted:
            raise ValueError('fixture is not encrypted')
        permission_map = {'extract': 'extract', 'edit': 'modify_other', 'annotate': 'modify_annotation', 'fill': 'modify_form', 'print': 'print_highres'}
        for name, allowed in expected.get('expectedPermissions', {}).items():
            if name not in permission_map or getattr(pdf.allow, permission_map[name]) != allowed:
                raise ValueError('permission assertion mismatch')
        geometry = expected.get('expectedProperties', {}).get('geometry', [])
        for ordinal, page in enumerate(pdf.pages):
            if geometry:
                value = geometry[0] if expected['expectedProperties'].get('geometryRepeats') else geometry[ordinal]
                actual_media = [float(x) for x in page.obj.MediaBox]
                actual_crop = [float(x) for x in page.obj.get('/CropBox', page.obj.MediaBox)]
                if any(abs(a-b) > 0.01 for a,b in zip(actual_media, value['mediaBox'])) or any(abs(a-b) > 0.01 for a,b in zip(actual_crop, value['cropBox'])) or int(page.obj.get('/Rotate', 0)) % 360 != value['rotation']:
                    raise ValueError('page geometry mismatch')
        structure = {'pages': pages, 'objects': len(objects), 'images': len(image_objects),
                     'signatureDictionaries': len(signatures), 'encrypted': pdf.is_encrypted,
                     'toleratedWarnings': tolerated}
    if expected.get('syntheticOwnerPassword'):
        password_args = ['-opw', expected['syntheticOwnerPassword']]
    else:
        password_args = ['-upw', password] if password else []
    text = run_tool('pdftotext', [*password_args, '-enc', 'UTF-8', str(path), '-'], lock).decode('utf-8')
    required = expected.get('expectedText', [])
    if isinstance(required, str):
        required = [required]
    required = [x['token'] if isinstance(x, dict) else x for x in required
                if not isinstance(x, dict) or x.get('source') == 'extractable']
    for token in required:
        if token not in text and not rtl_match(token, text):
            raise ValueError('expected synthetic text token absent')
    for token in expected.get('forbiddenText', []):
        if token in text:
            raise ValueError('forbidden synthetic text token present')
    # One bounded page render; full per-page/region tests belong to each feature gate.
    prefix = scratch / 'page'
    run_tool('pdftoppm', [*password_args, '-f', '1', '-singlefile', '-scale-to', '512',
                        '-png', str(path), str(prefix)], lock)
    with Image.open(prefix.with_suffix('.png')) as image:
        image.load()
        if not (0 < image.width <= 512 and 0 < image.height <= 512):
            raise ValueError('independent render dimensions invalid')
        structure['firstPagePixelSHA256'] = hashlib.sha256(image.convert('RGB').tobytes()).hexdigest()
        structure['renderDimensions'] = [image.width, image.height]
    if expected.get('certificateSigned'):
        from pyhanko.pdf_utils.reader import PdfFileReader
        from pyhanko.sign.validation import validate_pdf_signature
        from pyhanko_certvalidator import ValidationContext
        with path.open('rb') as source:
            signatures = PdfFileReader(source).embedded_signatures
            if not signatures:
                raise ValueError('reachable CMS signature required')
            for signature in signatures:
                # This is integrity only, not identity trust. Fixtures are self-signed.
                status = validate_pdf_signature(signature, signer_validation_context=ValidationContext(
                    trust_roots=[signature.signer_cert], allow_fetching=False))
                if not status.intact or not status.valid:
                    raise ValueError('synthetic CMS integrity assertion failed')
    structure['extractedTextSHA256'] = hashlib.sha256(text.encode()).hexdigest()
    structure['requiredTokensChecked'] = len(required)
    return structure


def inspect_ooxml(path: Path, expected: dict) -> dict:
    from lxml import etree
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        if len(entries) > 4096 or sum(x.file_size for x in entries) > 64 * 1024 * 1024:
            raise Rejected('unsafeOOXML')
        names = [x.filename for x in entries]
        if len(set(names)) != len(names):
            raise Rejected('unsafeOOXML')
        for entry in entries:
            name = PurePosixPath(entry.filename)
            if name.is_absolute() or '..' in name.parts or '\\' in entry.filename or ':' in entry.filename:
                raise Rejected('unsafeOOXML')
            if (entry.external_attr >> 16) & 0o170000 == 0o120000:
                raise Rejected('unsafeOOXML')
            if entry.file_size > 32 * 1024 * 1024 or entry.file_size > max(1, entry.compress_size) * 200:
                raise Rejected('unsafeOOXML')
            if entry.filename.endswith(('.xml', '.rels')):
                raw = archive.read(entry)
                if b'<!DOCTYPE' in raw.upper() or b'<!ENTITY' in raw.upper():
                    raise Rejected('unsafeOOXML')
                xml = etree.fromstring(raw, parser=etree.XMLParser(resolve_entities=False,
                                           no_network=True, load_dtd=False, huge_tree=False))
                if xml.getroottree().docinfo.doctype:
                    raise Rejected('unsafeOOXML')
                if b'vbaProject' in raw or 'macroEnabled' in raw.decode('utf-8', errors='ignore'):
                    raise Rejected('unsafeOOXML')
                if entry.filename.endswith('.rels'):
                    for rel in xml:
                        if rel.get('TargetMode') == 'External':
                            raise Rejected('unsafeOOXML')
        if any('vbaproject' in name.lower() or name.lower().endswith('.vba') for name in names):
            raise Rejected('unsafeOOXML')
        if '[Content_Types].xml' not in names:
            raise ValueError('missing content types')
    suffix = path.suffix.lower()
    if suffix == '.docx':
        from docx import Document
        doc = Document(path)
        content = '\n'.join([x.text for x in doc.paragraphs] +
                            [c.text for t in doc.tables for r in t.rows for c in r.cells])
        counts = {'paragraphs': len(doc.paragraphs), 'tables': len(doc.tables), 'images': len(doc.inline_shapes)}
    elif suffix == '.xlsx':
        from openpyxl import load_workbook
        wb = load_workbook(path, read_only=True, data_only=False, keep_links=False)
        try:
            if len(wb.worksheets) > 256 or any(s.max_row > 10000 or s.max_column > 256 or s.max_row * s.max_column > 1000000 for s in wb):
                raise Rejected('unsafeOOXML')
            content = '\n'.join(str(v) for s in wb for row in s.iter_rows(values_only=True)
                                for v in row if v is not None)
            counts = {'sheets': len(wb.worksheets), 'sheetNames': wb.sheetnames}
        finally:
            wb.close()
    elif suffix == '.pptx':
        from pptx import Presentation
        deck = Presentation(path)
        content = '\n'.join(shape.text for slide in deck.slides for shape in slide.shapes
                            if shape.has_text_frame)
        counts = {'slides': len(deck.slides), 'editableTextShapes': sum(shape.has_text_frame
                  for slide in deck.slides for shape in slide.shapes)}
    else:
        raise ValueError('unsupported OOXML family')
    for token in expected.get('expectedText', []):
        if token not in content:
            raise ValueError('expected editable OOXML text absent')
    for name, value in expected.get('counts', {}).items():
        if counts.get(name) != value:
            raise ValueError(f'OOXML count mismatch: {name}')
    return {**counts, 'textSHA256': hashlib.sha256(content.encode()).hexdigest()}


def _verify_local(path: Path, expected: dict, lock: dict) -> dict:
    import pikepdf
    with tempfile.TemporaryDirectory(prefix='ldupdf-qa-', dir=ROOT / '.hermes') as temporary:
        if path.suffix.lower() == '.pdf':
            try:
                result = inspect_pdf(path, expected, lock, Path(temporary))
            except pikepdf.PdfError as error:
                raise Rejected('malformedPDF') from error
        elif path.suffix.lower() in ('.docx', '.xlsx', '.pptx'):
            result = inspect_ooxml(path, expected)
        elif path.suffix.lower() in ('.png', '.jpg', '.jpeg', '.tiff', '.gif'):
            from PIL import Image
            with Image.open(path) as image:
                frames = getattr(image, 'n_frames', 1)
                if frames != expected.get('pageCount', 1):
                    raise ValueError('raster frame count mismatch')
                if expected.get('expectedProperties', {}).get('width', image.width) != image.width or expected.get('expectedProperties', {}).get('height', image.height) != image.height:
                    raise ValueError('raster dimension mismatch')
                for frame in range(frames):
                    image.seek(frame)
                    image.load()
                result = {'frames': frames, 'pixelDimensions': [image.width, image.height]}
        elif path.suffix.lower() in ('.txt', '.rtf', '.html'):
            data = path.read_bytes()
            text = data.decode('utf-8')
            if path.suffix == '.rtf' and not data.startswith(bytes([123, 92, 114, 116, 102])):
                raise ValueError('RTF input signature mismatch')
            if not text.strip():
                raise ValueError('empty text input')
            result = {'inputBytes':len(data), 'boundary':'input encoding/signature only; not conversion output acceptance'}
        else:
            raise ValueError('unsupported consumer family')
    return {'sha256': digest(path), 'checks': result}


def verify_one(path: Path, expected: dict, lock: dict) -> dict:
    # Each untrusted document has its own CPU/address-space/file-size limits and
    # process group. Parent kills and reaps the group on timeout, including Poppler.
    with tempfile.TemporaryFile() as output, tempfile.TemporaryFile() as errors:
        process = subprocess.Popen([sys.executable, str(Path(__file__).resolve()), '--worker',
                      str(path), json.dumps(expected)], stdin=subprocess.DEVNULL,
                      stdout=output, stderr=errors, start_new_session=True)
        try:
            deadline = time.monotonic() + 60
            while process.poll() is None:
                if time.monotonic() > deadline:
                    raise subprocess.TimeoutExpired('independent consumer', 60)
                snapshot = subprocess.run(['/bin/ps', '-axo', 'pgid=,rss='], capture_output=True, check=True, timeout=5)
                rss = sum(int(line.split()[1]) for line in snapshot.stdout.splitlines()
                          if len(line.split()) == 2 and int(line.split()[0]) == process.pid)
                if rss > 512 * 1024:
                    raise RuntimeError('consumer process-group RSS exceeded 512 MiB')
                time.sleep(0.1)
            process.wait()
        except BaseException:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass  # Already exited; still reap our direct child below.
            process.wait()
            raise
        finally:
            # Descendants must not outlive a consumer even after a normal exit.
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass  # The OS confirms there is no process group left to kill.
        if process.returncode != 0 or output.tell() > 1024 * 1024:
            errors.seek(0)
            raise RuntimeError('consumer process failed or resource cap exceeded: ' + str(process.returncode) + ' ' + errors.read(2000).decode('utf-8', errors='replace'))
        output.seek(0)
        envelope = json.loads(output.read())
        if envelope['kind'] == 'rejected':
            raise Rejected(envelope['code'])
        if envelope['kind'] == 'assertion':
            raise ValueError(envelope['error'])
        if envelope['kind'] != 'pass':
            raise RuntimeError(envelope['error'])
        return envelope['result']


def worker() -> int:
    resource.setrlimit(resource.RLIMIT_CPU, (45, 46))
    resource.setrlimit(resource.RLIMIT_FSIZE, (4 * 1024 * 1024, 4 * 1024 * 1024))
    # Memory is supervised by parent process-group RSS sampling because Darwin
    # rejects RLIMIT_AS. Sampling bounds are documented, not a hard sandbox claim.
    try:
        result = _verify_local(Path(sys.argv[2]), json.loads(sys.argv[3]), json.loads(LOCK.read_text()))
        envelope = {'kind': 'pass', 'result': result}
    except Rejected as error:
        envelope = {'kind': 'rejected', 'code': error.code}
    except ValueError as error:
        envelope = {'kind': 'assertion', 'error': str(error)}
    except Exception as error:
        envelope = {'kind': 'infrastructure', 'error': type(error).__name__}
    print(json.dumps(envelope))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--input', type=Path)
    parser.add_argument('--expected', type=Path)
    parser.add_argument('--corpus', type=Path)
    parser.add_argument('--report', type=Path, required=True)
    parser.add_argument('--qualification', action='store_true')
    options = parser.parse_args()
    lock = check_toolchain()
    if options.corpus:
        manifest = json.loads(options.corpus.read_text())
        root = options.corpus.parent.resolve()
        items = manifest['fixtures']
    elif options.input and options.expected:
        root = options.input.parent.resolve()
        items = [{**json.loads(options.expected.read_text()), 'path': options.input.name}]
    else:
        parser.error('supply --corpus or --input with --expected')
    if not isinstance(items, list) or not items or len(items) > 1024:
        raise ValueError('nonempty bounded fixture inventory required')
    if options.qualification:
        positive = {Path(x['path']).suffix for x in items if x.get('expectedOutcome') not in ('reject', 'rejectMalformed')}
        if not {'.pdf', '.docx', '.xlsx', '.pptx'}.issubset(positive):
            raise ValueError('qualification requires every independent consumer family')
    results = []
    for item in items:
        # Every path in a supplied manifest stays beneath its explicit root.
        path = (root / item['path']).resolve()
        try:
            if not path.is_relative_to(root) or not path.is_file():
                raise ValueError('invalid fixture path')
            if item.get('sha256') and digest(path) != item['sha256']:
                raise ValueError('fixture hash mismatch')
            expected_negative = item.get('expectedOutcome') in ('reject', 'invalid', 'malformed', 'rejectMalformed')
            try:
                result = verify_one(path, item, lock)
            except Rejected as error:
                required_code = item.get('expectedRejection', 'malformedPDF' if item.get('expectedOutcome') == 'rejectMalformed' else 'unsafeOOXML')
                if not expected_negative or error.code != required_code:
                    raise
                result = {'negativeRejection': error.code}
            else:
                if expected_negative:
                    raise ValueError('negative fixture unexpectedly accepted')
            results.append({'id': item.get('id', path.name), 'status': 'PASS', **result})
        except Exception as error:
            results.append({'id': item.get('id', path.name), 'status': 'FAIL',
                            'error': str(error)})
    passed = all(x['status'] == 'PASS' for x in results)
    report = {'schemaVersion': 1, 'status': 'PASS' if passed else 'FAIL',
              'boundary': 'development consumers only; not app/runtime/feature acceptance',
              'toolchainLockSHA256': digest(LOCK), 'results': results}
    options.report.parent.mkdir(parents=True, exist_ok=True)
    options.report.write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps({'status': report['status'], 'count': len(results),
                      'failed': [x for x in results if x['status'] == 'FAIL']}))
    return 0 if passed else 1


def interrupted(_signum, _frame):
    raise InterruptedError('developer verification interrupted; descendants will be reaped')


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, interrupted)
    sys.exit(worker() if len(sys.argv) > 1 and sys.argv[1] == '--worker' else main())
