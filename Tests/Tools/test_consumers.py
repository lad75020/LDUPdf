"""Run through Xcode RunCodeSnippet in the unshipped audit target."""
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
import zipfile

spec = importlib.util.spec_from_file_location('independent_verifier', Path(__file__).with_name('verify-output.py'))
verify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify)
ROOT = Path(__file__).resolve().parents[2]


class IndependentConsumers(unittest.TestCase):
    def setUp(self):
        self.lock = verify.check_toolchain()
        self.tmp = tempfile.TemporaryDirectory(dir=ROOT / '.hermes')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.base = ROOT / 'Tests/Corpus/supplement/signature-base.pdf'

    def test_pdf_structure_text_and_render(self):
        result = verify.verify_one(self.base, {'pageCount': 1,
                    'expectedText': ['LDUPDF-SYNTHETIC-SIGNATURE-BASE']}, self.lock)
        self.assertEqual(result['checks']['pages'], 1)
        self.assertTrue(result['checks']['firstPagePixelSHA256'])

    def test_wrong_page_count_fails(self):
        with self.assertRaises(ValueError):
            verify.verify_one(self.base, {'pageCount': 2}, self.lock)

    def test_missing_text_fails(self):
        with self.assertRaises(ValueError):
            verify.verify_one(self.base, {'pageCount': 1, 'expectedText': ['ABSENT-CANARY']}, self.lock)

    def test_forbidden_text_fails(self):
        with self.assertRaises(ValueError):
            verify.verify_one(self.base, {'pageCount': 1,
                    'forbiddenText': ['LDUPDF-SYNTHETIC-SIGNATURE-BASE']}, self.lock)

    def test_malformed_pdf_fails(self):
        bad = self.root / 'truncated.pdf'; bad.write_bytes(b'%PDF-1.7\ntruncated')
        with self.assertRaises(Exception):
            verify.verify_one(bad, {'pageCount': 1}, self.lock)

    def test_missing_consumer_fails_closed(self):
        wrong = {'executables': [{'name': 'pdftotext', 'path': '/nonexistent/consumer'}]}
        with self.assertRaises(FileNotFoundError):
            verify.run_tool('pdftotext', [], wrong)

    def test_actual_docx_xlsx_pptx_consumers(self):
        rows = json.loads((ROOT / 'Tests/Corpus/supplement-manifest.json').read_text())['fixtures']
        selected = [r for r in rows if r['path'].endswith(('.docx','.xlsx','.pptx'))
                    and r['expectedOutcome'] == 'accept']
        self.assertEqual(len(selected), 4)
        for item in selected:
            with self.subTest(item=item['id']):
                self.assertTrue(verify.inspect_ooxml(ROOT / 'Tests/Corpus' / item['path'], item))

    def test_traversal_and_entity_packages_fail(self):
        for name in ['traversal.docx', 'traversal.xlsx', 'traversal.pptx', 'entity.docx']:
            with self.subTest(name=name), self.assertRaises(ValueError):
                verify.inspect_ooxml(ROOT / 'Tests/Corpus/supplement' / name, {})

    def test_external_relationship_fails(self):
        bad = self.root / 'external.docx'
        with zipfile.ZipFile(bad, 'w') as archive:
            archive.writestr('[Content_Types].xml', '<Types/>')
            archive.writestr('_rels/.rels', '<Relationships><Relationship TargetMode="External" Target="https://example.invalid/"/></Relationships>')
        with self.assertRaises(ValueError):
            verify.inspect_ooxml(bad, {})

    def test_duplicate_members_fail(self):
        bad = self.root / 'duplicate.docx'
        with zipfile.ZipFile(bad, 'w') as archive:
            archive.writestr('[Content_Types].xml', '<Types/>')
            archive.writestr('[Content_Types].xml', '<Types/>')
        with self.assertRaises(ValueError):
            verify.inspect_ooxml(bad, {})

    def test_zip_expansion_cap_fails(self):
        bad = self.root / 'ratio.docx'
        with zipfile.ZipFile(bad, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr('[Content_Types].xml', b' ' * 200000)
        with self.assertRaises(ValueError):
            verify.inspect_ooxml(bad, {})

    def test_edited_output_cannot_reuse_token_expectations(self):
        import pikepdf
        bad = self.root / 'empty.pdf'
        with pikepdf.new() as pdf:
            pdf.add_blank_page(); pdf.save(bad)
        with self.assertRaises(ValueError):
            verify.verify_one(bad, {'pageCount': 1,
                     'expectedText': ['LDUPDF-SYNTHETIC-SIGNATURE-BASE']}, self.lock)

    def test_signed_fixture_cryptographic_integrity_and_incremental_change(self):
        from pyhanko.pdf_utils.reader import PdfFileReader
        from pyhanko.sign.validation import validate_pdf_signature
        from pyhanko_certvalidator import ValidationContext
        for name in ['certificate-signed.pdf', 'certificate-after-incremental-change.pdf']:
            with (ROOT / 'Tests/Corpus/supplement' / name).open('rb') as source:
                sig = PdfFileReader(source).embedded_signatures[0]
                context = ValidationContext(trust_roots=[sig.signer_cert], allow_fetching=False)
                status = validate_pdf_signature(sig, signer_validation_context=context)
                self.assertTrue(status.intact and status.valid)
                if name == 'certificate-signed.pdf':
                    self.assertEqual(status.coverage.name, 'ENTIRE_FILE')
                else:
                    self.assertNotEqual(status.coverage.name, 'ENTIRE_FILE')

    def test_synthetic_user_role_permissions_and_wrong_password(self):
        import pikepdf
        encrypted = ROOT / 'Tests/Corpus/supplement/encrypted-restricted.pdf'
        with self.assertRaises(pikepdf.PasswordError):
            pikepdf.open(encrypted, password='wrong-fixture-password')
        with pikepdf.open(encrypted, password='fixture-user') as pdf:
            self.assertTrue(pdf.user_password_matched)
            self.assertFalse(pdf.allow.extract)
            self.assertFalse(pdf.allow.modify_other)
            self.assertFalse(pdf.allow.print_highres)
        with pikepdf.open(encrypted, password='fixture-owner') as pdf:
            self.assertTrue(pdf.owner_password_matched)


if __name__ == '__main__':
    unittest.main()
