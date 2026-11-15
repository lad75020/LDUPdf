#!/usr/bin/env python3
"""Real-PDF regressions for the font checker's two review findings.

The sole injected failure is explicitly a checker-predicate infrastructure fault,
not a simulated native result or a substitute consumer measurement.
"""
import argparse
import copy
import hashlib
import json
from pathlib import Path
import runpy
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
CHECKER = ROOT / 'Tests/Tools/verify-text-font-profile-roundtrip.py'


class ReviewRegressions(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.m = runpy.run_path(str(CHECKER), run_name='font_checker_review_regressions')
        cls.lock = cls.m['configure']()
        cls.roles, _ = cls.m['manifest'](ROOT / 'Documentation/Evidence/T038/text-font-four-native-green-attachments/manifest.json')
        cls.output = cls.m['directory'](OUTPUT)
        cls.records = []

    def removal_mutant(self, kind):
        m = self.m
        work = m['directory'](self.output / kind)
        normal = m['refusal_row']('rotated', 'unsupportedContent', self.roles,
                                  m['directory'](work / 'normal'), self.lock)
        self.assertEqual(normal['status'], 'PASS')
        role = 'T038-font-REFUSAL-rotated-remove-control-canonical'
        original = m['reader'](self.roles[role])
        writer = m['clone'](original)
        ops = copy.deepcopy(m['operations'](original, 0))
        if kind == 'drop-image':
            changed = [(args, op) for args, op in ops if op != b'Do']
        elif kind == 'drop-rectangle':
            changed = [(args, op) for args, op in ops if op not in (b're', b'f')]
        else:
            from pypdf.generic import NumberObject
            changed = ops
            count = 0
            for args, op in changed:
                if op == b'Tm':
                    args[5] = NumberObject(int(args[5]) + 1)
                    count += 1
            self.assertEqual(count, 1, 'Only the surviving KEEP baseline changes')
        self.assertNotEqual(ops, changed) if kind != 'move-keep' else None
        m['set_content'](writer, changed)
        mutant_path = work / 'mutant.pdf'
        m['save_pdf'](writer, mutant_path)
        self.assertNotEqual(m['read'](mutant_path), m['read'](self.roles[role]))
        reparsed = m['reader'](mutant_path)
        self.assertIn('KEEP_T033', reparsed.pages[0].extract_text())
        self.assertNotIn('OLD_T033', reparsed.pages[0].extract_text())
        roles = dict(self.roles)
        roles[role] = mutant_path
        try:
            result = m['refusal_row']('rotated', 'unsupportedContent', roles,
                                      m['directory'](work / 'mutant-check'), self.lock)
        except m['Refused'] as exc:
            observed = dict(status='REJECTED', reason=str(exc))
        else:
            observed = dict(status=result['status'], reason=result.get('reason'))
        self.records.append(dict(case=kind, serializedNormal='PASS', freshMutantParse='PASS', observed=observed))
        self.assertEqual(observed['status'], 'REJECTED', 'Removal survivor loss must not qualify')
        self.assertTrue(observed['reason'].startswith('LIVE_REMOVAL_SURVIVOR_'), observed)

    def test_missing_image_is_rejected(self):
        self.removal_mutant('drop-image')

    def test_missing_rectangle_is_rejected(self):
        self.removal_mutant('drop-rectangle')

    def test_displaced_keep_is_rejected(self):
        self.removal_mutant('move-keep')

    def test_unrelated_infrastructure_failure_vetoes_pair(self):
        m = self.m
        globals_ = m['paired_control'].__globals__
        analyze = globals_['analyze']
        injected = []

        def with_explicit_fault(*args, **kwargs):
            result, views = analyze(*args, **kwargs)
            if Path(args[1]).name == 'mutant.pdf':
                result['predicates']['pypdfText'] = dict(
                    status='FAIL', kind='infrastructureOrConstructor',
                    reason='EXPLICIT_REVIEW_REGRESSION_INJECTED_EXTRACTION_RUNTIME_FAILURE')
                injected.append(True)
            return result, views

        control = next(c for c in m['NEGATIVE_PLAN'] if c['kind'] == 'wrongCID')
        profile = next(p for p in m['PROFILES'] if p['caseID'] == control['caseID'])
        globals_['analyze'] = with_explicit_fault
        try:
            result = m['paired_control'](control, profile, self.roles,
                                         m['directory'](self.output / 'explicit-infrastructure-fault'), self.lock)
        finally:
            globals_['analyze'] = analyze
        self.assertEqual(injected, [True])
        self.assertTrue(result['intendedPredicateRejected'])
        self.records.append(dict(case='explicit-infrastructure-fault', observedStatus=result['status'],
                                 namedDetectorRejected=True, injectedCheckerFaultOnly=True))
        self.assertEqual(result['status'], 'FAIL', 'Unrelated infrastructure failure must veto qualification')
        self.assertEqual(result['reason'], 'MUTANT_INFRASTRUCTURE_FAILURE_NOT_QUALIFIED')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', required=True)
    args = parser.parse_args()
    OUTPUT = ROOT / args.output
    if OUTPUT.parent != ROOT / 'Documentation/Evidence/T038' or not OUTPUT.name.startswith('text-font-review-p2-regressions-'):
        raise SystemExit('Only a new owned regression output is allowed')
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(ReviewRegressions)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    if hasattr(ReviewRegressions, 'records'):
        ReviewRegressions.m['dump'](OUTPUT / 'regression-summary.json', dict(
            checkerSHA256=hashlib.sha256(CHECKER.read_bytes()).hexdigest(),
            testsRun=result.testsRun, failures=len(result.failures), errors=len(result.errors),
            records=ReviewRegressions.records, nativeExecution=False))
    raise SystemExit(0 if result.wasSuccessful() else 1)
