#!/usr/bin/env python3
"""Reproduce and retain positive/negative controls for the inline escape profile."""
import argparse
from datetime import datetime
import hashlib
import importlib.metadata
import importlib.util
import json
from pathlib import Path
import subprocess
import sys


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('candidate', type=Path)
    parser.add_argument('expected', type=Path)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    tools = Path(__file__).resolve().parent
    checker_path = tools / 'verify-xlsx-inline-strings.py'
    checker = load(checker_path, 'ldupdf_inline_profile')
    base_path = tools / 'verify-output.py'
    if digest(base_path) != checker.BASE_VERIFIER_SHA256:
        raise RuntimeError('Base verifier changed')
    base = load(base_path, 'ldupdf_profile_base')
    lock = base.check_toolchain()
    import xlsxwriter  # Only after validating its locked implementation/notices.
    args.out.mkdir(parents=True, exist_ok=False)
    with args.expected.open('rb') as source:
        expected_bytes = source.read(4 * 1024 * 1024 + 1)
    if len(expected_bytes) > 4 * 1024 * 1024:
        raise RuntimeError('Expectation bound')
    expected = json.loads(expected_bytes)
    if not isinstance(expected, list) or len(expected) < 2:
        raise RuntimeError('Controls require at least two ordered strings')
    expected_path = args.out / 'expected.json'
    expected_path.write_bytes(expected_bytes)
    records = []
    cases = [
        ('independent-control', expected, 'PASS'),
        ('wrong-value', [expected[0] + '_WRONG'] + expected[1:], 'FAIL'),
        ('wrong-order', list(reversed(expected)), 'FAIL'),
    ]
    for name, values, desired in cases:
        path = args.out / (name + '.xlsx')
        workbook = xlsxwriter.Workbook(path, {'constant_memory': True})
        workbook.set_properties({'created': datetime(2000, 1, 1)})
        sheet = workbook.add_worksheet('SourceControl')
        for index, value in enumerate(values):
            sheet.write_string(index, 0, value)
        workbook.close()
        try:
            result = checker.check(path, expected)
        except AssertionError as error:
            # A control must fail the deciding equality, not infrastructure,
            # malformed packaging, or an unrelated shape/parser assertion.
            if len(error.args) != 1 or not isinstance(error.args[0], dict) or set(error.args[0]) != {'actual', 'expected'}:
                raise
            result = {'status': 'FAIL', 'stage': 'ordered-semantic-equality', 'detail': error.args[0]}
        if result['status'] != desired:
            raise RuntimeError('Unexpected control outcome: ' + name)
        records.append({'path': str(path.resolve()), 'sha256': digest(path),
                        'expectedOutcome': desired, 'observed': result})
    with args.candidate.open('rb') as source:
        candidate_bytes = source.read(16 * 1024 * 1024 + 1)
    if len(candidate_bytes) > 16 * 1024 * 1024:
        raise RuntimeError('Candidate bound')
    candidate = args.out / 'candidate.xlsx'
    candidate.write_bytes(candidate_bytes)
    result = checker.check(candidate, expected)
    records.append({'path': str(candidate.resolve()), 'sha256': digest(candidate), 'observed': result})
    external = args.out / 'external-relationship.xlsx'
    workbook = xlsxwriter.Workbook(external, {'constant_memory': True})
    workbook.set_properties({'created': datetime(2000, 1, 1)})
    sheet = workbook.add_worksheet('SourceControl')
    # Constant-memory writers cannot revisit an already flushed row.
    sheet.write_url(0, 0, 'https://example.invalid/no-network-request', string=expected[0])
    for index, value in enumerate(expected[1:], 1):
        sheet.write_string(index, 0, value)
    workbook.close()
    try:
        checker.check(external, expected)
    except Exception as error:
        if type(error).__name__ != 'Rejected' or getattr(error, 'code', None) != 'unsafeOOXML':
            raise
    else:
        raise RuntimeError('External relationship was not rejected')
    records.append({'path': str(external.resolve()), 'sha256': digest(external),
                    'expectedOutcome': 'FAIL', 'observed': {'status': 'FAIL', 'stage': 'unchanged-package-policy', 'code': 'unsafeOOXML'}})
    optimized = subprocess.run([sys.executable, '-O', str(checker_path), str(candidate),
                                str(expected_path), '--report', str(args.out / 'optimized.json')],
                               capture_output=True, text=True, timeout=30)
    if optimized.returncode == 0:
        raise RuntimeError('Optimized verification was not refused')
    expected_hash = digest(expected_path)
    alias = subprocess.run([sys.executable, str(checker_path), str(candidate),
                            str(expected_path), '--report', str(expected_path)],
                           capture_output=True, text=True, timeout=30)
    if alias.returncode != 2 or digest(expected_path) != expected_hash:
        raise RuntimeError('Input alias was not refused without modification')
    report = {
        'status': 'PASS',
        'boundary': 'qualified narrow semantic supplement; original raw checker failure remains',
        'recipeSHA256': digest(Path(__file__).resolve()),
        'checkerSHA256': digest(checker_path),
        'baseVerifierSHA256': digest(base_path),
        'validatedToolchainLockSHA256': digest(base.LOCK),
        'expectationFileSHA256': expected_hash,
        'xlsxwriterVersion': importlib.metadata.version('xlsxwriter'),
        'controlsAndCandidate': records,
        'optimizedExit': optimized.returncode,
        'inputAliasExit': alias.returncode,
    }
    (args.out / 'qualification.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
