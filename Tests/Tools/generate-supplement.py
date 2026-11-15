"""Synthetic-only QA corpus supplement. Not a shipping runtime dependency.

The signing key is freshly generated in memory, never exported or retained.
The self-signed fixture certificate is explicitly untrusted: cryptographic
integrity is not identity trust. No user Keychain/certificates are used.
"""
from pathlib import Path
import datetime
import hashlib
import io
import json
import zipfile

from asn1crypto import keys, x509 as asn1_x509
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID
from docx import Document
from docx.shared import Inches
from openpyxl import Workbook
from pptx import Presentation
from pptx.util import Inches as SlideInches
import pikepdf
from pyhanko.pdf_utils.incremental_writer import IncrementalPdfFileWriter
from pyhanko.sign import signers
from pyhanko.sign.validation import validate_pdf_signature
from pyhanko.pdf_utils.reader import PdfFileReader
from pyhanko_certvalidator import ValidationContext
from pyhanko_certvalidator.registry import SimpleCertificateStore
from reportlab.pdfgen import canvas
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
ROOT.mkdir(parents=True, exist_ok=True)
CORPUS = ROOT / 'Tests/Corpus'
CORPUS.mkdir(parents=True, exist_ok=True)
manifest_path = CORPUS / 'supplement-manifest.json'
if manifest_path.exists():
    old = json.loads(manifest_path.read_text())
    for row in old['fixtures']:
        path = CORPUS / row['path']
        assert path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == row['sha256']
    print(json.dumps({'status': 'existing supplement preserved', 'count': len(old['fixtures'])}))
    raise SystemExit(0)
rows = []


def add(relative, data, **properties):
    path = CORPUS / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        raise RuntimeError('refusing overwrite of existing fixture: ' + relative)
    path.write_bytes(data)
    row = {'id': 'supplement-' + relative.replace('/', '-').replace('.', '-'), 'path': relative, 'sha256': hashlib.sha256(data).hexdigest(),
           'category': 'supplement', 'expectedOutcome': 'accept', **properties}
    rows.append(row)
    return path


base = io.BytesIO()
c = canvas.Canvas(base, invariant=True, pagesize=(612, 792))
c.setTitle('LDUPdf synthetic certificate and role corpus')
c.drawString(72, 720, 'LDUPDF-SYNTHETIC-SIGNATURE-BASE')
c.showPage(); c.save()
base_bytes = base.getvalue()
add('supplement/signature-base.pdf', base_bytes, pageCount=1,
    expectedText=['LDUPDF-SYNTHETIC-SIGNATURE-BASE'])

# Fully synthetic self-signed CMS PDF signature; no user credential touched.
key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, 'LDUPdf SYNTHETIC TEST ONLY')])
cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
        .serial_number(1).not_valid_before(datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc))
        .not_valid_after(datetime.datetime(2036, 1, 1, tzinfo=datetime.timezone.utc))
        .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
        .add_extension(x509.KeyUsage(digital_signature=True, content_commitment=True,
             key_encipherment=False, data_encipherment=False, key_agreement=False,
             key_cert_sign=False, crl_sign=False, encipher_only=False, decipher_only=False), critical=True)
        .sign(key, hashes.SHA256()))
signing_cert = asn1_x509.Certificate.load(cert.public_bytes(serialization.Encoding.DER))
private_info = keys.PrivateKeyInfo.load(key.private_bytes(serialization.Encoding.DER,
        serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
signer = signers.SimpleSigner(signing_cert=signing_cert, signing_key=private_info,
                               cert_registry=SimpleCertificateStore())
signed = io.BytesIO()
signers.sign_pdf(IncrementalPdfFileWriter(io.BytesIO(base_bytes)),
                 signers.PdfSignatureMetadata(field_name='SyntheticSignature'),
                 signer=signer, output=signed)
signed_bytes = signed.getvalue()
validation = validate_pdf_signature(PdfFileReader(io.BytesIO(signed_bytes)).embedded_signatures[0],
    signer_validation_context=ValidationContext(trust_roots=[signing_cert], allow_fetching=False))
if not validation.intact or not validation.valid:
    raise RuntimeError('synthetic CMS signature failed cryptographic validation')
add('supplement/certificate-signed.pdf', signed_bytes, pageCount=1, certificateSigned=True,
    expectedText=['LDUPDF-SYNTHETIC-SIGNATURE-BASE'],
    signature={'integrity': True, 'cryptographicValidity': True,
        'identityTrust': 'UNTRUSTED self-signed synthetic certificate',
        'expectedOnMutation': 'warning/consent required; previous signature no longer certifies changed output',
        'privateKey': 'ephemeral memory only; never retained'})
# A valid incremental edit to the signed document. The signed bytes remain intact,
# but modification analysis must disclose that the complete output changed.
writer = IncrementalPdfFileWriter(io.BytesIO(signed_bytes))
writer.root['/Version'] = __import__('pyhanko.pdf_utils.generic', fromlist=['pdf_name']).pdf_name('/1.7')
writer.update_root()
modified = io.BytesIO(); writer.write(modified)
add('supplement/certificate-after-incremental-change.pdf', modified.getvalue(), pageCount=1,
    certificateSigned=True, expectedText=['LDUPDF-SYNTHETIC-SIGNATURE-BASE'],
    signature={'expectedOnMutation': 'modified after signing; not an unmodified certified output'})

# Distinct opening/owner roles; constants intentionally public, synthetic only.
with pikepdf.open(io.BytesIO(base_bytes)) as pdf:
    out = io.BytesIO()
    permissions = pikepdf.Permissions(accessibility=True, extract=False, modify_annotation=False,
        modify_assembly=False, modify_form=False, modify_other=False, print_lowres=False, print_highres=False)
    pdf.save(out, encryption=pikepdf.Encryption(user='fixture-user', owner='fixture-owner',
             R=6, allow=permissions))
add('supplement/encrypted-restricted.pdf', out.getvalue(), pageCount=1, encrypted=True,
    syntheticPassword='fixture-user', syntheticOwnerPassword='fixture-owner',
    expectedText=['LDUPDF-SYNTHETIC-SIGNATURE-BASE'],
    expectedPermissions={'extract': False, 'edit': False, 'annotate': False, 'fill': False, 'print': False})

image = Image.new('RGB', (320, 120), 'white')
draw = ImageDraw.Draw(image); draw.rectangle((20, 20, 300, 100), fill='navy')
img = io.BytesIO(); image.save(img, 'PNG')
add('supplement/local-image.png', img.getvalue(), expectedProperties={'width': 320, 'height': 120})

word = Document()
word.add_heading('LDUPDF-SYNTHETIC-WORD', 0)
p = word.add_paragraph('Editable paragraph with '); p.add_run('bold').bold = True
word.add_paragraph('Unicode café résumé Ω — synthetic only.')
table = word.add_table(rows=2, cols=2)
for row, values in zip(table.rows, [('Item', 'Count'), ('Synthetic widget', '42')]):
    for cell, value in zip(row.cells, values): cell.text = value
word.add_picture(io.BytesIO(img.getvalue()), width=Inches(2))
output = io.BytesIO(); word.save(output)
add('supplement/paragraph-table-image.docx', output.getvalue(),
    expectedText=['LDUPDF-SYNTHETIC-WORD', 'Synthetic widget', 'café'], counts={'tables': 1, 'images': 1})

book = Workbook(); sheet = book.active; sheet.title = 'Synthetic'
sheet.append(['LDUPDF-SYNTHETIC-SHEET', 'Count']); sheet.append(['Widget', 42])
sheet['A4'] = 'Merged'; sheet.merge_cells('A4:B4'); sheet['B2'].number_format = '0.00'
other = book.create_sheet('Second'); other['A1'] = 'Second sheet'
output = io.BytesIO(); book.save(output)
add('supplement/cells-styles-merges.xlsx', output.getvalue(),
    expectedText=['LDUPDF-SYNTHETIC-SHEET', '42', 'Second sheet'], counts={'sheets': 2})
# Missing cached results must not be silently treated as a calculated value.
sheet['B3'] = '=SUM(B2,1)'; output = io.BytesIO(); book.save(output)
add('supplement/formula-without-cache.xlsx', output.getvalue(),
    expectedText=['=SUM(B2,1)'], counts={'sheets': 2},
    expectedApplicationOutcome='review or reject missing cached formula; no evaluator')

deck = Presentation()
for ordinal in range(2):
    slide = deck.slides.add_slide(deck.slide_layouts[6])
    box = slide.shapes.add_textbox(SlideInches(1), SlideInches(1), SlideInches(5), SlideInches(1))
    box.text = f'LDUPDF-SYNTHETIC-SLIDE {ordinal + 1}'
    slide.shapes.add_picture(io.BytesIO(img.getvalue()), SlideInches(1), SlideInches(3), width=SlideInches(2))
output = io.BytesIO(); deck.save(output)
add('supplement/editable-slides-images.pptx', output.getvalue(),
    expectedText=['LDUPDF-SYNTHETIC-SLIDE 1', 'LDUPDF-SYNTHETIC-SLIDE 2'],
    counts={'slides': 2, 'editableTextShapes': 2})

for extension in ['docx', 'xlsx', 'pptx']:
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, 'w') as z:
        z.writestr('[Content_Types].xml', '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>')
        z.writestr('../escape.txt', 'SYNTHETIC traversal, never extract')
    add(f'supplement/traversal.{extension}', stream.getvalue(), expectedOutcome='reject')
stream = io.BytesIO()
with zipfile.ZipFile(stream, 'w') as z:
    z.writestr('[Content_Types].xml', '<!DOCTYPE x [<!ENTITY bad SYSTEM "file:///DO-NOT-READ">]><Types>&bad;</Types>')
add('supplement/entity.docx', stream.getvalue(), expectedOutcome='reject')
for extension, content in [('txt', 'LDUPDF-SYNTHETIC-TEXT café\n'),
        ('rtf', r'{\rtf1\ansi LDUPDF-SYNTHETIC-RTF \b bold\b0}'),
        ('html', '<!doctype html><html><body><p>LDUPDF-SYNTHETIC-HTML</p></body></html>')]:
    add(f'supplement/import.{extension}', content.encode(), expectedProperties={'localOnly': True})
manifest_path.write_text(json.dumps({'schemaVersion': 1, 'fixtures': rows,
    'approvalBasis': 'approved backlog T003 authorizes synthetic-only fixtures; no user documents',
    'producer': 'pinned development-only generators; not app implementation'}, indent=2) + '\n')
print(json.dumps({'status': 'generated', 'count': len(rows),
                   'syntheticSignatureCryptographicallyValid': bool(validation.intact and validation.valid)}))
