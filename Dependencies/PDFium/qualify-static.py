"""Repeatable static qualification only; never loads the candidate into a process."""
from pathlib import Path
import hashlib
import json
import re
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[2]
audit = ROOT / '.hermes/dependency-audit'
lock = json.loads((ROOT / 'Dependencies/dependency-lock.json').read_text())
evidence = ROOT / 'Documentation/Evidence/T005'
sha = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
archive = audit / lock['pdfium']['asset']
assert sha(archive) == lock['pdfium']['sha256'], 'candidate checksum mismatch'
upstream_archive = audit / 'pdfium-mac-arm64.tgz'
assert sha(upstream_archive) == lock['pdfium']['upstreamMacArm64SHA256'], 'upstream checksum mismatch'
upstream_metadata = json.loads((evidence / 'upstream-release.json').read_text())
assert next(x['digest'] for x in upstream_metadata['assets'] if x['name']=='pdfium-mac-arm64.tgz') == 'sha256:' + sha(upstream_archive)
framework = audit / 'unpacked-regular/PDFium.xcframework/macos-arm64_x86_64/PDFium.framework'
assert framework.is_dir(), 'macOS framework missing'
binary = framework / 'Versions/A/PDFium'
headers = framework / 'Versions/A/Headers'
required = {
 'fpdfview.h': ['FPDF_InitLibraryWithConfig', 'FPDF_DestroyLibrary', 'FPDF_LoadMemDocument64',
               'FPDF_CloseDocument', 'FPDF_LoadPage', 'FPDF_ClosePage', 'FPDF_GetPageCount'],
 'fpdf_edit.h': ['FPDF_CreateNewDocument', 'FPDFPage_New', 'FPDFPage_GenerateContent',
                 'FPDFPage_CountObjects', 'FPDFPage_GetObject', 'FPDFPage_InsertObject',
                 'FPDFPage_RemoveObject', 'FPDFPageObj_Destroy', 'FPDFText_SetText',
                 'FPDFText_LoadFont', 'FPDFPageObj_NewTextObj', 'FPDFPageObj_NewImageObj',
                 'FPDFImageObj_SetBitmap', 'FPDFPageObj_Transform'],
 'fpdf_save.h': ['FPDF_SaveAsCopy'],
 'fpdf_text.h': ['FPDFText_LoadPage', 'FPDFText_ClosePage', 'FPDFText_GetText'],
 'fpdf_signature.h': ['FPDF_GetSignatureCount', 'FPDF_GetSignatureObject'],
 'fpdf_javascript.h': ['FPDFDoc_GetJavaScriptActionCount'],
}

def tool(name, args):
    p = subprocess.run(['/usr/bin/xcrun', name, *args], capture_output=True, timeout=30, check=True)
    text = (p.stdout + p.stderr).decode()
    (evidence / ('resume12-' + name + '.txt')).write_text(text)
    return text

export_text = tool('nm', ['-arch','arm64','-gU',str(binary)])
exports = {line.split()[-1].removeprefix('_') for line in export_text.splitlines() if line.split()}
public_checks = []
for file, symbols in required.items():
    content = (headers / file).read_text()
    for name in symbols:
        assert re.search(r'\b' + re.escape(name) + r'\s*\(', content), f'public declaration missing: {name}'
        assert name in exports, f'public export missing: {name}'
        public_checks.append({'header':file,'symbol':name,'exported':True})
slices = tool('lipo', ['-info',str(binary)])
assert 'arm64' in slices
loads = tool('otool', ['-arch','arm64','-l',str(binary)])
linked = tool('otool', ['-arch','arm64','-L',str(binary)])
assert 'minos 10.15' in loads
args = (evidence / 'upstream-args.gn').read_text()
assert 'pdf_enable_v8 = false' in args and 'pdf_enable_xfa = false' in args
sections = json.loads((evidence / 'section-comparison.json').read_text())
assert sections['all_file_backed_sections_equal'] and sections['upstream'] == sections['wrapper']
notices = json.loads((evidence / 'notice-inventory.json').read_text())
# The original hash inventory is retained verbatim. Recheck every retained notice.
notice_rows = []
for path in sorted((ROOT / 'Dependencies/Notices').rglob('*')):
    if path.is_file():
        notice_rows.append({'path':str(path.relative_to(ROOT)), 'sha256':sha(path)})
assert len(notice_rows) == 21
assert {x['path']: x['sha256'] for x in notices} == {x['path']: x['sha256'] for x in notice_rows}, 'retained notices changed'
assert 'CFNetwork' not in linked and 'WebKit' not in linked
upstream_binary = audit / 'upstream-arm64-regular/lib/libpdfium.dylib'
upstream_exports = subprocess.run(['/usr/bin/xcrun', 'nm', '-arch', 'arm64', '-gU', str(upstream_binary)], capture_output=True, timeout=30, check=True).stdout.decode()
upstream_export_names = {line.split()[-1].removeprefix('_') for line in upstream_exports.splitlines() if line.split()}
assert upstream_export_names == exports, 'candidate public/export boundary differs from exact upstream'
imports = subprocess.run(['/usr/bin/xcrun', 'nm', '-arch', 'arm64', '-u', str(binary)], capture_output=True, timeout=30, check=True).stdout.decode()
upstream_imports = subprocess.run(['/usr/bin/xcrun', 'nm', '-arch', 'arm64', '-u', str(upstream_binary)], capture_output=True, timeout=30, check=True).stdout.decode()
import_names = {line.split()[-1] for line in imports.splitlines() if line.split()}
assert import_names == {line.split()[-1] for line in upstream_imports.splitlines() if line.split()}, 'undefined imports differ'
header_hashes = []
for header in sorted(headers.glob('*.h')):
    upstream_header = audit / 'upstream-arm64-regular/include' / header.name
    assert upstream_header.is_file() and sha(header) == sha(upstream_header), 'public headers differ from upstream'
    header_hashes.append({'name':header.name,'sha256':sha(header)})
assert not any(re.match(r'_?(socket|connect|getaddrinfo|CFHTTP.*|curl_.*|SSL_connect)$', name) for name in import_names), 'unexpected native network import'
package = (ROOT / 'Dependencies/PDFium/Package.swift').read_text()
assert lock['pdfium']['url'] in package and lock['pdfium']['sha256'] in package
zip_package = (ROOT / 'Dependencies/ZIPFoundation/Package.swift').read_text()
assert lock['zipfoundation']['commit'] in zip_package
report = {'schemaVersion':1, 'status':'STATIC PASS',
 'boundary':'T005 static checks only, package resolution/import/build/embedding/runtime E1 NOT PASSED',
 'candidateSHA256':sha(archive), 'upstreamArchiveSHA256':sha(upstream_archive),
 'publicSymbols':public_checks, 'publicHeaderHashes':header_hashes,
 'allExportsMatchUpstream':len(exports), 'allUndefinedImportsMatchUpstream':len(import_names),
 'fileBackedSectionsEqual':len(sections['wrapper']), 'notices':notice_rows,
 'versionMismatch': {'tag':lock['pdfium']['releaseTag'],
                     'wrapperMetadata':lock['pdfium']['wrapperMetadataVersion'],
                     'upstreamVersion':lock['pdfium']['upstreamVersionFile'],
                     'explanation':'wrapper hard-coded 144 default; matching file-backed arm64 code/data and upstream VERSION support chromium/8125 origin'},
 'buildOptions': {'v8':False,'xfa':False,'evidence':'checksum-verified upstream GN args + section equivalence'},
 'networkBoundary': {'linkedLibraries':linked,
       'staticReview':'No CFNetwork/WebKit import; public file/custom-access callbacks are caller-supplied, not automatic URL fetchers',
       'requiredRuntime':'Sandbox entitlements plus JS/XFA/Launch/remote-action negative corpus and XPC containment; NOT RUN'},
 'minimumOS':'wrapper load commands rewritten 10.15; upstream 13.0; LDUPdf remains 27.0+',
 'sourcePins':{'wrapper':lock['pdfium']['wrapperCommit'],'ZIPFoundation':lock['zipfoundation']['commit']}}
(evidence / 'resume12-static-audit.json').write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps({'status':report['status'],'publicSymbolChecks':len(public_checks),
                  'noticeFiles':len(notice_rows),'fileBackedSections':len(sections['wrapper'])}))
