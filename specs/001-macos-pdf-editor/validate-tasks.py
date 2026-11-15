"""Validate generated task structure/traceability, not implementation or semantic correctness.
Run from repo root: python3 specs/001-macos-pdf-editor/validate-tasks.py
"""
from collections import Counter
from pathlib import Path
import hashlib
import json
import re
import subprocess

F = Path(__file__).resolve().parent
ROOT = F.parents[1]
text = (F / 'tasks.md').read_text()
manifest = json.loads((F / 'task-manifest.json').read_text())
rows = manifest['tasks']
by_id = {r['id']: r for r in rows}
by_key = {r['key']: r for r in rows}
errors = []

def require(ok, message):
    if not ok:
        errors.append(message)

# Parse the actual Markdown, not just the generation manifest.
parsed = []
phase_story = None
phase_counts = Counter()
phase_name = None
independent_stories = set()
for line in text.splitlines():
    if line.startswith('## Phase '):
        phase_name = line[3:]
        match = re.search(r'User Story (\d+)', line)
        phase_story = int(match[1]) if match else None
    if line.startswith('**Independent Test**:'):
        independent_stories.add(phase_story)
    if re.match(r'^- \[[ xX]\]', line):
        m = re.fullmatch(r'- \[ \] (T\d{3})( \[P\])?(?: \[US(\d+)\])? (.+)', line)
        require(m is not None, f'Invalid checklist: {line[:90]}')
        if not m:
            continue
        task_id, parallel, story, description = m.groups()
        story = int(story) if story else None
        require(story == phase_story, f'{task_id}: wrong phase story label')
        require(task_id in by_id, f'{task_id}: absent in manifest')
        paths = re.findall(r'`([^`]+)`', description)
        require(bool(paths) and all('/' in p or '.' in p for p in paths), f'{task_id}: missing concrete path')
        dm = re.search(r' Depends: (none|T\d{3}(?:, T\d{3})*)\.', description)
        require(dm is not None, f'{task_id}: missing explicit dependencies')
        deps = [] if not dm or dm[1] == 'none' else dm[1].split(', ')
        if task_id in by_id:
            r = by_id[task_id]
            expected = r['text'] + ' in ' + ', '.join('`' + p + '`' for p in r['paths'])
            require(description.startswith(expected + '.'), f'{task_id}: description/manifest drift')
            require((story, bool(parallel), paths, deps) == (r['story'], r['parallel'], r['paths'], r['deps']), f'{task_id}: metadata drift')
        parsed.append(task_id)
        phase_counts[phase_name] += 1
require(parsed == [f'T{i:03}' for i in range(1, len(rows) + 1)], 'IDs are not contiguous/exactly manifest order')
require(independent_stories == set(range(1, 9)), 'Missing story independent tests')
for i, r in enumerate(rows):
    preceding = set(parsed[:i])
    require(all(d in preceding for d in r['deps']), f"{r['id']}: forward/self/missing predecessor")
    for p in r['paths']:
        pp = Path(p)
        require(not pp.is_absolute() and '..' not in pp.parts, f"{r['id']}: path escapes root")

# Ordered predecessor condition above also proves acyclicity; traverse for gate ancestry.
def ancestors(task_id):
    seen = set()
    todo = list(by_id[task_id]['deps'])
    while todo:
        dep = todo.pop()
        if dep not in seen:
            seen.add(dep)
            todo.extend(by_id[dep]['deps'])
    return seen

foundation = by_key['foundationExit']['id']
for r in rows:
    if r['story']:
        require(foundation in ancestors(r['id']), f"{r['id']}: missing foundation gate")
for key in ['e1', 'e2Edit', 'e2Platform', 'e2Office', 'e2OCR', 'e2Redact', 'verifier']:
    require(by_key[key]['id'] in ancestors(foundation), f'Foundation does not require {key}')
for r in rows:
    if r['key'].endswith('Exit') and r['story']:
        require(r['kind'] == 'gate', f"{r['id']}: no story exit gate")

for story, wave in manifest['parallelWaves'].items():
    require(f'### US{story}\n' in text, f'US{story}: missing parallel example')
    touched = set()
    for tid in wave:
        r = by_id[tid]
        require(r['parallel'] and r['story'] == int(story), f'{tid}: invalid parallel label')
        require(not touched.intersection(r['paths']), f'{tid}: intersecting parallel write paths')
        require(not set(wave).intersection(ancestors(tid)), f'{tid}: intra-wave dependency')
        touched.update(r['paths'])

spec = (F / 'spec.md').read_text()
expected = set(re.findall(r'^- \*\*((?:FR|SC)-\d{3})\*\*:', spec, re.M))
traced = re.findall(r'^\| ((?:FR|SC)-\d{3}) \| (.+) \|$', text, re.M)
require(Counter(x for x, _ in traced) == Counter(expected), 'Requirement table missing/duplicate/retired IDs')
for ref, owners in traced:
    actual = owners.split(', ')
    require(actual == [r['id'] for r in rows if ref in r['refs']], f'{ref}: invalid owners')
require(len(expected) == 51, 'Active requirement/success-criteria cardinality mismatch')
require(all(not r['story'] or 1 <= r['story'] <= 8 for r in rows), 'Retired story in checklist')
require('RTF/TXT -> PDF import AND PDF -> RTF/TXT export' in by_key['u5Text']['text'], 'Text conversion directions not explicit')
require('PermissionAuthorizer' in by_key['adapter']['text'] and 'before every worker/service dispatch' in by_key['adapter']['text'], 'Permission gate missing before stories')
require('invalidation warning/consent before mutation' in by_key['adapter']['text'], 'Signature invalidation preflight missing')

# Parse current hooks with YAML, respecting enabled/condition rules without evaluating conditions.
# This environment may lack PyYAML; callers can run with the Hermes interpreter that provides it.
try:
    import yaml
except ImportError:
    raise SystemExit('PyYAML required for hook validation; use Hermes venv python')
hook_path = ROOT / '.specify/extensions.yml'
hook_results = {}
try:
    config = yaml.safe_load(hook_path.read_text()) if hook_path.exists() else {}
except yaml.YAMLError:
    config = {}
for name in ['before_tasks', 'after_tasks']:
    entries = (config or {}).get('hooks', {}).get(name, []) or []
    applicable = [h for h in entries if h.get('enabled') is not False and not h.get('condition')]
    hook_results[name] = {'registered': len(entries), 'executable': applicable}
    require(not applicable, f'{name}: hooks need explicit dispatch/report before completion')

diff = subprocess.run(['git', 'diff', '--check'], cwd=ROOT, capture_output=True, text=True)
require(diff.returncode == 0, f'git diff --check failed: {diff.stdout}{diff.stderr}')
report = {
    'scope': 'task structure/coverage/dependency checks only; no application execution',
    'all_checks_pass': not errors,
    'errors': errors,
    'total_tasks': len(parsed),
    'per_story': dict(sorted(Counter(f'US{r["story"]}' for r in rows if r['story']).items())),
    'per_phase': dict(phase_counts),
    'parallel_tasks': sum(r['parallel'] for r in rows),
    'parallel_waves': manifest['parallelWaves'],
    'active_FR_count': sum(ref.startswith('FR-') for ref in expected),
    'success_criteria_count': sum(ref.startswith('SC-') for ref in expected),
    'hooks': hook_results,
    'independent_review': 'deleg_f92c87a7; findings addressed in foundation preflight and explicit RTF/TXT directions; see task-review.md',
    'sha256': {name: hashlib.sha256((F / name).read_bytes()).hexdigest() for name in ['tasks.md', 'task-manifest.json']},
    'application_verification': 'NOT RUN — no application implemented by this task',
}
(F / 'task-validation.json').write_text(json.dumps(report, indent=2) + '\n')
print(json.dumps(report, indent=2))
if errors:
    raise SystemExit(1)
