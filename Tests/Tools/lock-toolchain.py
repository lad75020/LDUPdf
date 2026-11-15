"""Capture installed developer-only consumer versions, executable hashes and notices."""
from pathlib import Path
import hashlib
import importlib.metadata as metadata
import json
import shutil
import subprocess
import sys

root = Path(__file__).resolve().parents[2]
target = root / 'Tests/Tools'
notices = target / 'Notices'
notices.mkdir(parents=True, exist_ok=True)
sha = lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
distributions = []
missing = []
for dist in sorted(metadata.distributions(), key=lambda x: x.metadata['Name'].lower()):
    name = dist.metadata['Name']
    item = {'name': name, 'version': dist.version,
            'license': dist.metadata.get('License-Expression', dist.metadata.get('License', '')),
            'notices': []}
    for file in dist.files or []:
        if any(t in str(file).lower() for t in ['license', 'licence', 'copying', 'notice', 'copyright', 'authors.txt']):
            path = Path(dist.locate_file(file))
            if path.is_file() and path.stat().st_size < 4 * 1024 * 1024:
                dest = notices / name / str(file).replace('../', 'parent/')
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(path, dest)
                item['notices'].append({'path': str(dest.relative_to(root)), 'sha256': sha(dest)})
    item['implementationFiles'] = []
    for file in dist.files or []:
        path = Path(dist.locate_file(file))
        if path.is_file() and path.suffix in ('.py', '.so', '.dylib'):
            item['implementationFiles'].append({'path': str(path.resolve()), 'sha256': sha(path)})
    if not any(any(word in Path(x['path']).name.lower() for word in ('license', 'licence', 'copying', 'copyright')) for x in item['notices']):
        missing.append(name)
    distributions.append(item)
executables = []
for name in ['pdftotext', 'pdftoppm', 'pdfsig']:
    found = shutil.which(name) or str(Path('/opt/homebrew/bin') / name)
    if not Path(found).is_file():
        raise RuntimeError(f'missing independent consumer: {name}')
    path = Path(found).resolve()
    version = subprocess.run([str(path), '-v'], capture_output=True, check=True, timeout=10)
    executables.append({'name': name, 'path': str(path), 'sha256': sha(path),
                        'version': (version.stdout + version.stderr).decode().splitlines()[0],
                        'license': 'GPL-2.0-or-later; development-only, not distributed with app'})
poppler = Path(executables[0]['path']).parents[1] / 'COPYING'
if not poppler.is_file():
    raise RuntimeError('Poppler license unavailable')
shutil.copyfile(poppler, notices / 'Poppler-COPYING')
native_libraries = {}
queue = [Path(x['path']) for x in executables]
seen = set()
while queue:
    path = queue.pop()
    if str(path) in seen:
        continue
    seen.add(str(path))
    deps = subprocess.run(['/usr/bin/otool', '-L', str(path)], capture_output=True, check=True, timeout=10).stdout.decode()
    for line in deps.splitlines()[1:]:
        candidate = Path(line.strip().split(' (')[0])
        if str(candidate).startswith('/opt/homebrew/') and candidate.is_file():
            resolved = candidate.resolve()
            native_libraries[str(resolved)] = sha(resolved)
            queue.append(resolved)
lock = {'schemaVersion': 1, 'qualificationStatus': 'license-inventory-complete-development-only' if not missing else 'INCOMPLETE',
        'nativeLibraries': [{'path':path,'sha256':value} for path,value in sorted(native_libraries.items())],
        'scope': 'development-only, never linked or bundled into application',
        'pythonVersion': sys.version, 'pythonDistributions': distributions,
        'executables': executables, 'missingLicenseTexts': missing,
        'pdfStructure': 'pikepdf/QPDF; independent of producing PDFium/PDFKit adapters',
        'pdfTextRender': 'Poppler pdftotext/pdftoppm',
        'ooxmlConsumers': ['python-docx', 'openpyxl', 'python-pptx'],
        'noticesPolicy': 'Retain all wheel licenses including bundled QPDF/XML/image libraries; GPL tools QA only'}
(target / 'toolchain-lock.json').write_text(json.dumps(lock, indent=2) + '\n')
(target / 'requirements.txt').write_text(''.join(f"{x['name']}=={x['version']}\n" for x in distributions))
print(json.dumps({'packages': len(distributions), 'missingLicenseTexts': missing,
                  'executables': [x['name'] for x in executables]}))
if missing:
    raise RuntimeError('Consumer license qualification incomplete')
