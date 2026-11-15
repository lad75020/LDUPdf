"""Validate Phase 0/1 planning structure; never certify application behavior.

Run from the repository with python3 specs/001-macos-pdf-editor/validate-planning.py.
"""
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import subprocess
import argparse

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--stage', choices=('planning', 'tasks'), default='planning',
                    help='tasks permits the downstream tasks artifact without weakening other design checks')
args = parser.parse_args()

ROOT = Path(__file__).resolve().parents[2]
FEATURE = ROOT / json.loads((ROOT / '.specify/feature.json').read_text())['feature_directory']
assert FEATURE.resolve().is_relative_to(ROOT / 'specs')
required = ['spec.md', 'plan.md', 'research.md', 'data-model.md', 'quickstart.md',
            'contracts/document-operations.md', 'contracts/formats.md',
            'contracts/local-only-boundary.md', 'contracts/cloud-api.md']
texts = {name: (FEATURE / name).read_text() for name in required}
spec, plan, quick = (texts[name] for name in ['spec.md', 'plan.md', 'quickstart.md'])
fr = re.findall(r'^- \*\*(FR-\d{3})\*\*:', spec, re.M)
expected = [f'FR-{i:03d}' for i in range(1, 47) if i not in (38, 39, 40)]
mapped = re.findall(r'^\| (FR-\d{3}) \|', plan, re.M)
sc = re.findall(r'^- \*\*(SC-\d{3})\*\*:', spec, re.M)
sc_in_guide = {f'SC-{x:03d}' for x in range(1, 9) if f'SC-{x:03d}' in quick}
stories = re.findall(r'^### User Story (\d+) -', spec, re.M)
scenarios = re.findall(r'^## Q(\d+) —', quick, re.M)
formats_section = texts['contracts/formats.md'].split('## Required export families')[1].split('## Creation/import')[0]
format_rows = [line for line in formats_section.splitlines() if line.startswith('| ') and not line.startswith('| Family ')]
all_design = '\n'.join(texts.values())
missing_links = []
for name, text in texts.items():
    for link in re.findall(r'\]\(([^)]+)\)', text):
        if '://' not in link and not link.startswith('#') and not (FEATURE / name).parent.joinpath(link.split('#')[0]).exists():
            missing_links.append(f'{name}: {link}')
branch = subprocess.run(['git', 'branch', '--show-current'], cwd=ROOT, text=True, capture_output=True, check=True).stdout.strip()
diff = subprocess.run(['git', 'diff', '--check'], cwd=ROOT, text=True, capture_output=True)
checks = {
    'artifacts_exist': all((FEATURE/name).is_file() for name in required),
    'feature_inside_specs': FEATURE.resolve().is_relative_to(ROOT/'specs'),
    'active_requirements_exact': fr == expected,
    'fr_mapping_exact_once': Counter(mapped) == Counter(expected),
    'eight_stories': stories == [str(i) for i in range(1,9)],
    'eight_success_criteria': sc == [f'SC-{i:03d}' for i in range(1,9)],
    'success_criteria_guide_coverage': set(sc) == sc_in_guide,
    'twelve_export_families': len(format_rows) == 12,
    'active_scenarios_exact': scenarios == [str(i) for i in range(13) if i != 10],
    'retired_cloud_has_no_routes': 'retired contract' in texts['contracts/cloud-api.md'].lower() and '/v1/' not in texts['contracts/cloud-api.md'],
    'no_cloud_entities': not re.search(r'^## (CloudAccount|CloudCopy|ShareLink)', texts['data-model.md'], re.M),
    'no_template_markers': not re.search(r'NEEDS CLARIFICATION|\[FEATURE\]|\[DATE\]|ACTION REQUIRED', all_design),
    'no_commercial_sdk_obligation': 'Apryse' not in all_design and 'approved native Structured Output' not in all_design,
    'owner_gates_closed': all(f'**G{i} CLOSED (owner):**' in plan for i in range(3)),
    'qualification_not_waived': 'failed required implementation gate blocks' in plan and 'unsupported button is not completion' in plan,
    'runtime_verifier_defined': 'RuntimeOutputVerifier' in plan and 'RuntimeOutputVerifier' in quick,
    'links_resolve': not missing_links,
    ('tasks_artifact_present' if args.stage == 'tasks' else 'tasks_not_prematurely_created'):
        (FEATURE/'tasks.md').is_file() if args.stage == 'tasks' else not (FEATURE/'tasks.md').exists(),
    'no_application_claimed': not (ROOT/'LDUPdf.xcodeproj').exists() and 'No app build' in texts['research.md'],
    'git_diff_check': diff.returncode == 0,
}
report = {
    'stage': args.stage,
    'scope': 'design structural checks only; no runtime/build/SDK qualification',
    'checks': checks,
    'requirement_count': len(fr), 'mapped_rows': len(mapped),
    'retired_requirements': ['FR-038', 'FR-039', 'FR-040'],
    'user_story_count': len(stories), 'success_criteria_count': len(sc),
    'export_family_count': len(format_rows), 'validation_scenario_count': len(scenarios),
    'retired_scenario': 'Q10', 'actual_git_branch': branch,
    'logical_setup_branch': '001-macos-pdf-editor',
    'planning_gate_status': 'pass_design_only', 'open_owner_gates': [],
    'implementation_qualification_gates': ['E1 dependency/platform', 'E2 capability/fidelity'],
    'planning_ready_for_task_generation': all(checks.values()),
    'application_verification': 'not_run_no_application_exists', 'implementation_ready': False,
    'all_structural_checks_pass': all(checks.values()),
    'before_plan_hooks': 'none_registered',
    'after_plan_hooks': 'optional speckit-refine-status; offered, not executed',
    'independent_review': 'deleg_f0be7b59: no blocking consistency findings; runtime verifier/main actor safeguards incorporated',
    'missing_links': missing_links,
    'artifact_sha256': {name: hashlib.sha256((FEATURE/name).read_bytes()).hexdigest() for name in required},
    'constitution_sha256': hashlib.sha256((ROOT/'.specify/memory/constitution.md').read_bytes()).hexdigest(),
}
report_name = 'task-design-validation.json' if args.stage == 'tasks' else 'planning-validation.json'
(FEATURE/report_name).write_text(json.dumps(report, indent=2)+'\n')
print(json.dumps(report, indent=2))
if not all(checks.values()):
    raise SystemExit('Planning validation failed')
