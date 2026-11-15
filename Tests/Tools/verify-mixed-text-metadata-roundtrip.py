#!/usr/bin/env python3
"""T038 three published stages, source-only author handoff; parent executes.

 .hermes/qa-tools/bin/python -I Tests/Tools/verify-mixed-text-metadata-roundtrip.py \
 --manifest Documentation/Evidence/T038/mixed-text-meta-native-green-attachments/manifest.json \
 --output Documentation/Evidence/T038/mixed-text-meta-forensics-r1

No app/SDK execution, OS font lookup, native preview golden or task acceptance.
The imported helpers retain their own globals, source pins and case outcomes.
"""
from __future__ import annotations
import argparse
import base64
import copy
import hashlib
import io
import json
import math
import os
from pathlib import Path
import re
import runpy
import stat
import struct
import sys
from types import SimpleNamespace

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
E = ROOT/'Documentation/Evidence/T038'
AUTHOR = E/'mixed-text-meta-forensic-source'
CORPUS = E/'mixed-text-meta-native-green-attachments'
FREEZE = ROOT/'.scratch/t038-mixed-review-frozen/hashes.json'
CAP = 2*1024*1024
PINS = {
 'Tests/Tools/verify-text-font-profile-roundtrip.py':'22eca0c4ddd2e1feee836fc299cea30f6dbfa147239675498832f1d0567cd109',
 'Tests/Tools/verify-editing-roundtrip.py':'fc260b2bce57fa970d9b4d19ff0e975532b51974c996083faeffdcfd20341b33',
 'Tests/Tools/verify-output.py':'2e81171357df060d34887e879e62997dde760755b4e1b89cd59f6b4bb2338476',
 'Tests/Tools/toolchain-lock.json':'fe8bfed642f14dd14f29c6e8b68cbd000a49a0ed17de7493f929d186c2909566',
 '.scratch/t038-mixed-review-frozen/hashes.json':'4751fa1c19366fb109fff0cc2f301b8746f18a8d40bf49fb90f0f8b28b5aca67',
 'Documentation/Evidence/T038/mixed-text-meta-native-green-attachments/manifest.json':'64f63086ef8689c9b4ae85a6b5a49244b568bc54daf9fe7e3f51f3518778bad2',
}
SOURCE_SHA = '7a94c0a38f8d142614443210411f415a1f8473594ce969810a08a04af5ec6725'
FONT_SHA = 'ca436a8f07f6699107542ebe19dcc9478f12aa666927699e9fa10115e7d2ee95'
PUB_SHAS = ['f12230622967305011f3a567f36db66fc335e7b53e2222b656427ded32e38f0c',
 '3e8182375a88f155f7d1155169d62bf3ef5f3c369cdfaf468c2329b7d43297ef',
 '9f98076d46287a0759fcd7af03366ad18d353eadcee3deadd56224725e024457']
METHOD = 'EditingMixedFamilyRoundTripTests/testQ2MixedTextMetadataFormatHistoryPublishesThreeCurrentCopies()'
COMMON = ['Q2-UNDO','Q2-REDO','Q2-STALE','Q2-SAVEAS','Q2-SOURCE']
# CLOSED expectations and every paired row exist before any candidate consumer.
CASES = [dict(stage=1,caseID='T038-MIXED-TEXTMETA-R1-TEXT-ADD',base='Q2-TXT-ADD',size=14,rgb=(1,0,0),title='T033 metadata canary'),
 dict(stage=2,caseID='T038-MIXED-TEXTMETA-R2-METADATA-TITLE',base='Q2-META-TITLE',size=14,rgb=(1,0,0),title='MIXED title'),
 dict(stage=3,caseID='T038-MIXED-TEXTMETA-R3-TEXT-FORMAT',base='Q2-TXT-FORMAT',size=18,rgb=(0,0,1),title='MIXED title')]
for case in CASES:
    case.update(text='MIXED ASCII',paint='MIXED ASCII',clusters=list('MIXED ASCII'),baseline=650,change=False)
CONTROLS = [
 ('wrongBaseline','paintState','DIFFERENT'), ('size','paintState','DIFFERENT'),
 ('RGB','paintState','DIFFERENT'), ('wrongCID','glyphPlan','DIFFERENT'),
 ('dropShowGlyphcluster','glyphPlan','DIFFERENT'), ('ToUnicodecluster','unicodeMapping','IDENTICAL'),
 ('ActualText','actualText','IDENTICAL'), ('disjointWhiteTarget','paintState','IDENTICAL'),
 ('KEEPposition','paintState','DIFFERENT'), ('OLDdrop','paintState','DIFFERENT'),
 ('ImageDoDrop','paintState','DIFFERENT'), ('blueRectDrop','paintState','DIFFERENT'),
 ('InfoTitle','metadata','IDENTICAL'), ('unknownInfo','metadata','IDENTICAL'),
 ('dateInfo','metadata','IDENTICAL'), ('trailerIDAdded','retainedGraph','IDENTICAL'),
 ('widgetPageAssociation','retainedGraph','IDENTICAL'), ('globalImageAlias','retainedGraph','IDENTICAL'),
 ('sourceFontGlobalAlias','retainedGraph','IDENTICAL'), ('RawASCIIHexEncodedOnly','retainedGraph','IDENTICAL'),
 ('FontFile2payload','selectedFont','IDENTICAL'), ('WWidthmetric','glyphPlan','MEASURE'),
 ('hmtx','selectedFont','MEASURE'), ('sourceWidgetFieldAssociation','retainedGraph','IDENTICAL'),
 ('opaqueCFfontSubsetName','selectedFont','IDENTICAL')]
PLAN = [dict(id=c['caseID']+'--'+kind,stage=c['stage'],kind=kind,predicate=pred,rgb=rgb)
        for c in CASES for kind,pred,rgb in CONTROLS]
PLAN += [dict(id='R1-R2--wrong-document-pair',stage=2,kind='wrongDocumentPair',predicate='metadataTransition',rgb='IDENTICAL')]
PREDICATES = ['retainedGraph','metadata','selectedFont','glyphPlan','unicodeMapping','actualText',
              'paintState','pypdfText','popplerText','wholeRGB']
VIEWS = [(dpi,page) for dpi in (72,144) for page in (1,2)]
LIMITS = ['Three published ASCII stages only; allQ2Accepted=false; nativeOutcome=NOT_INFERRED.',
 'Native lifecycle, descriptor/mode, permission/signature/cancellation and history facts are recorded assertions, not rerun here.',
 'No typed-URI approval; Hebrew-only deferred; imported-presentation/UI/release/T039 outside this profile.',
 'No universal font, metadata, mixed-family, all-pairs or arbitrary-PDF acceptance.',
 'CPU30/FSIZE32MiB/NOFILE128/wall40 per fork; 2MiB parsed input and decoded-total cap; <2M pixels/view; no DATA/AS/RSS claim.',
 'Whole uncropped RGB at 72/144 dpi, default matching annotation behavior, exact zero tolerance; no mask/ROI/adaptive bounds.',
 'Other controls and unknown source profiles are UNQUALIFIED; no global acceptance follows finite controls.']


def need(ok, reason):
    if not ok:
        raise ValueError(reason)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def pathcheck(path):
    p = Path(path)
    need('..' not in p.parts,'PATH_TRAVERSAL')
    p = Path(os.path.abspath(p))
    need(p.is_relative_to(ROOT),'WORKSPACE_PATH')
    for q in [p,*p.parents]:
        need(not q.is_symlink(),'PATH_SYMLINK:'+str(q))
    return p


def read(path, cap=CAP, empty=False):
    p = pathcheck(path)
    with os.fdopen(os.open(p,os.O_RDONLY|os.O_NOFOLLOW),'rb') as f:
        a = os.fstat(f.fileno())
        need(stat.S_ISREG(a.st_mode) and (0 if empty else 1)<=a.st_size<=cap,'INPUT_CAP')
        data = f.read(cap+1)
        b = os.fstat(f.fileno())
    need((a.st_dev,a.st_ino,a.st_size,a.st_mtime_ns,a.st_ctime_ns)==
         (b.st_dev,b.st_ino,b.st_size,b.st_mtime_ns,b.st_ctime_ns) and len(data)==a.st_size,'INPUT_CHANGED')
    return data


def loads(data):
    def pairs(items):
        out = {}
        for k,v in items:
            need(k not in out,'DUPLICATE_JSON_KEY')
            out[k] = v
        return out
    def bad(value):
        raise ValueError('NONFINITE_JSON:'+value)
    return json.loads(data,object_pairs_hook=pairs,parse_constant=bad)


def load(path):
    return loads(read(path))


def protection():
    for rel,digest in PINS.items():
        need(sha(read(ROOT/rel))==digest,'PIN:'+rel)
    frozen = load(FREEZE)
    need(len(frozen)==262 and sum(p.startswith('Native/') for p in frozen)==248,'262_NATIVE248')
    for rel,digest in frozen.items():
        # Native code links are explicit freeze members, resolved only inside ROOT.
        p = ROOT/rel
        target = p.resolve(strict=True)
        need(target.is_relative_to(ROOT) and sha(read(target))==digest,'FROZEN_MEMBER:'+rel)
    protected = read(AUTHOR/'beforeafterseals/protected-entry.sha256',8*CAP)
    need(sha(protected)=='6d0ef603086a0f2302a88a8a708e26b64b53324e363b27181aa6c8ee28e99b9b','FOCUSED_ENTRY_SEAL')
    for line in protected.decode().splitlines():
        digest,rel = line.split('  ',1)
        target = (ROOT/rel).resolve(strict=True)
        need(target.is_relative_to(ROOT),'PROTECTED_TARGET')
        # Hash-only archives may be empty; never pass these bytes to a PDF reader.
        need(sha(read(target,128*CAP,empty=True))==digest,'PROTECTED_INPUT:'+rel)
    supplemental = read(AUTHOR/'beforeafterseals/supplemental-entry.sha256',8*CAP)
    need(sha(supplemental)=='fcdbe9dc23791ce13dcfea94b0a9f38dce628bde433635b212dd21ff10679c80','SUPPLEMENTAL_SEAL')
    for line in supplemental.decode().splitlines():
        digest,rel = line.split('  ',1)
        need(sha(read(ROOT/rel,128*CAP,empty=True))==digest,'ORIGINAL_CORPUS_HISTORY:'+rel)
    need(sha(read(AUTHOR/'newcopy'/Path(__file__).name))=='fecd5a7e8d1c924bd35791071b7ca3fd1a044bcc6752d53bcd029c78bec71c16','ORIGINAL_AUTHOR_COPY')
    need(read(Path(__file__))==read(E/'mixed-text-meta-forensic-correction-r3/newcopy'/Path(__file__).name),'OWN_CORRECTED_COPY')
    return dict(frozen262=PINS[str(FREEZE.relative_to(ROOT))],members=262,native=248,
                focusedProtected=len(protected.decode().splitlines()),focusedSealSHA256=sha(protected),
                supplementalProtected=len(supplemental.decode().splitlines()),supplementalSHA256=sha(supplemental))


def setup():
    global H, A, Refused
    # Read-only qualified modules; no main(), protection() or old case runner.
    H = SimpleNamespace(**runpy.run_path(str(ROOT/'Tests/Tools/verify-text-font-profile-roundtrip.py'),run_name='mixed_qualified_primitives'))
    A = SimpleNamespace(**runpy.run_path(str(ROOT/'Tests/Tools/verify-editing-roundtrip.py'),run_name='mixed_ascii_metrics'))
    Refused = H.Refused
    # configure calls pinned verify-output.check_toolchain BEFORE third parties.
    # It checks interpreter, package/library/executable SHAs and all notices.
    return H.configure()


def require(ok, reason):
    if not ok:
        raise Refused(reason)


def roles_from_manifest(path):
    need(pathcheck(path)==CORPUS/'manifest.json','EXACT_MANIFEST_PATH')
    rows = load(path)
    need(len(rows)==1 and rows[0]['testIdentifier']==METHOD,'EXACT_METHOD')
    stems = ['SOURCE-R0','selected-AndaleMono','R0-actual-context','declared-intent',
             'partial-or-final-summary','same-R3-epoch-retirement-and-fresh-positive']
    stems += [c['caseID']+'-'+role for c in CASES for role in ('ACTUAL-CANONICAL','ACTUAL-PUBLISHED','receipt')]
    expected = {'T038-MIXED-TEXTMETA-'+s:s for s in stems}
    attachments = rows[0]['attachments']
    need(len(attachments)==len(stems)==15,'EXACT_FIFTEEN_ATTACHMENTS')
    roles,inventory = {},[]
    for item in attachments:
        name,ext = item['suggestedHumanReadableName'],Path(item['exportedFileName']).suffix
        matches = [s for prefix,s in expected.items() if re.fullmatch(re.escape(prefix)+r'_0_[A-F0-9-]{36}'+re.escape(ext),name)]
        need(len(matches)==1 and not item['isAssociatedWithFailure'],'UNIQUE_ACTUAL_ROLE')
        role = matches[0]
        need(role not in roles and Path(item['exportedFileName']).name==item['exportedFileName'],'ROLE_COLLISION_OR_PATH')
        need(ext==('.ttf' if role=='selected-AndaleMono' else '.pdf' if role=='SOURCE-R0' or 'ACTUAL-' in role else '.json'),'ROLE_EXTENSION')
        p = pathcheck(CORPUS/item['exportedFileName'])
        data = read(p)
        roles[role] = p
        inventory.append(dict(role=role,actualName=name,path=str(p.relative_to(ROOT)),sha256=sha(data),bytes=len(data)))
    need(set(roles)==set(stems),'EXACT_ROLE_MAP')
    need(len(read(roles['SOURCE-R0']))==2299 and sha(read(roles['SOURCE-R0']))==SOURCE_SHA,'ORIGINAL_R0')
    need(len(read(roles['selected-AndaleMono']))==109700 and sha(read(roles['selected-AndaleMono']))==FONT_SHA,'SELECTED_DATA_ARTIFACT')
    for c,digest in zip(CASES,PUB_SHAS):
        x,y = [read(roles[c['caseID']+'-'+r]) for r in ('ACTUAL-CANONICAL','ACTUAL-PUBLISHED')]
        need(x==y and sha(x)==digest,'ACTUAL_CANONICAL_PUB_PAIR')
    return roles,inventory


def original(path):
    require(sha(read(path))==SOURCE_SHA and len(read(path))==2299,'EXACT_ORIGINAL')
    return H.source_check(path,'ordinary')[0]


def font_plan(path,case):
    data = read(path)
    require(len(data)==109700 and sha(data)==FONT_SHA,'EXACT_SELECTED_FONT')
    parsed,ascii_font = andale_sfnt(data),A.SFNT(data)
    gids,widths = ascii_font.measure(case['text'])
    require(gids==[parsed.cmap[ord(c)] for c in case['text']],'TWO_SOURCE_CMAP_READERS')
    cursor,positions = 0,[]
    for w in widths:
        positions.append(cursor)
        cursor += w*case['size']/1000
    return dict(data=data,sfnt=parsed,name='AndaleMono',gids=gids,positions=positions,
                advances=[w*case['size']/1000 for w in widths])


def andale_sfnt(data):
    """Qualified ASCII reader plus qualified checksum primitives, exact DATA.

    This selected Andale artifact has OS/2 fsType=8 (editable embedding), while
    the old generated OFL derivatives have fsType=0. Do not mutate either file
    or the old reader's global policy to pretend these are the same profile.
    """
    ascii_font = A.SFNT(data)
    tables,records,ranges = {},{},[]
    for i in range(ascii_font.u16(4)):
        at = 12+16*i
        tag = data[at:at+4].decode('ascii')
        checksum,offset,length = struct.unpack_from('>III',data,at+4)
        require(offset>=12+16*ascii_font.u16(4) and all(offset+length<=a or offset>=b for a,b in ranges),'SFNT_TABLE_OVERLAP')
        tables[tag] = data[offset:offset+length]
        records[tag] = (at,offset,length); ranges.append((offset,offset+length))
        buf = bytearray(tables[tag])
        if tag=='head':
            buf[8:12] = b'\0'*4
        require(H.SFNT.checksum(buf)==checksum,'SOURCE_SFNT_TABLE_CHECKSUM:'+tag)
    require({'head','hhea','hmtx','maxp','cmap','OS/2','name','glyf','loca','post'}<=set(tables) and
            not {'CFF ','CFF2','fvar','gvar','HVAR'}&set(tables) and
            H.SFNT.u16(tables['OS/2'],8)==8 and ascii_font.glyphs<=4096 and
            H.SFNT.checksum(data)==0xB1B0AFBA,'EXACT_STATIC_ANDale_PROFILE')
    return SimpleNamespace(data=data,tables=tables,records=records,units=ascii_font.units,metrics=ascii_font.metrics,
       count=ascii_font.glyphs,u16=H.SFNT.u16,cmap={ord(c):ascii_font.gid(ord(c)) for c in set('MIXED ASCII')},
       advance=lambda gid:ascii_font.u16(ascii_font.hmtx+4*min(gid,ascii_font.metrics-1)))


def metadata(pdf,case):
    info = H.deref(H.raw(pdf.trailer,'/Info'))
    require(set(info)=={'/Title'},'EXACT_TITLE_ONLY_INFO_KEYS')
    value = H.raw(info,'/Title')
    require(hasattr(value,'original_bytes') and value.original_bytes==case['title'].encode('ascii'),
            'DECLARED_TITLE_RAW_BYTES')
    return dict(keys=['/Title'],rawTitleHex=value.original_bytes.hex())


def graph_check(source,pdf,case):
    g = H.RetainedGraph(source,pdf)
    require(set(source.trailer)==set(pdf.trailer)=={'/Root','/Size','/Info'},'NO_ID_OR_UNKNOWN_TRAILER')
    g.bind(H.raw(source.trailer,'/Info'),H.raw(pdf.trailer,'/Info'),'Info')
    ia,ib = [H.deref(H.raw(p.trailer,'/Info')) for p in (source,pdf)]
    exclude = {'/Title'} if case['stage']>=2 else set()
    g.compare({k:H.raw(ia,k) for k in ia if k not in exclude},{k:H.raw(ib,k) for k in ib if k not in exclude},'Info')
    g.compare(H.raw(source.trailer,'/Root'),H.raw(pdf.trailer,'/Root'),'catalog')
    for i,((_,a),(_,b)) in enumerate(zip(g.ta['nodes'],g.tb['nodes'])):
        excluded = {'/Resources','/Contents'} if a is g.ta['leaves'][0][1] else set()
        g.compare({k:H.raw(a,k) for k in a if k not in excluded},{k:H.raw(b,k) for k in b if k not in excluded},'tree/'+str(i))
    ra,rb = [H.deref(H.raw(t['leaves'][0][1],'/Resources')) for t in (g.ta,g.tb)]
    require(set(ra)-{'/ExtGState'}==set(rb)-{'/ExtGState'},'RESOURCE_CATEGORIES')
    fa,fb = [H.deref(H.raw(r,'/Font')) for r in (ra,rb)]
    require(set(fa)<=set(fb) and 1<=len(set(fb)-set(fa))<=(2 if case['stage']==3 else 1),'BOUNDED_FONT_GROWTH')
    for key in ra:
        if key=='/Font':
            g.compare({k:H.raw(fa,k) for k in fa},{k:H.raw(fb,k) for k in fa},'original-fonts')
        elif key!='/ExtGState':
            g.compare(H.raw(ra,key),H.raw(rb,key),'resource'+key)
    neutral_states(rb)
    require('/ExtGState' not in ra,'CLOSED_ORIGINAL_WITHOUT_GSTATE')
    for _,page in g.tb['leaves']:
        require([float(v) for v in page['/MediaBox']]==[0,0,612,792] and '/CropBox' not in page and '/Rotate' not in page,'SOURCE_GEOMETRY_EXACT')
    image = rb['/XObject']['/Im1']
    require(image._data==b'FF0000>' and image.get('/Filter')=='/ASCIIHexDecode' and image.get_data()==b'\xff\0\0','ROLE_BOUND_IMAGE_BYTES')
    return dict(mappedReferences=len(g.forward),streams=g.streams,strictGlobalBijection=True)


def neutral_states(resources):
    for state in H.deref(resources.get('/ExtGState',{})).values():
        state = H.deref(state)
        require(set(state)<={'/Type','/ca','/CA','/BM'} and state.get('/Type','/ExtGState')=='/ExtGState' and
                state.get('/BM','/Normal')=='/Normal' and state.get('/ca',1)==state.get('/CA',1)==1,'EXISTING_NEUTRAL_GSTATE_ONLY')


def serialized_reader(writer):
    """Read a private in-memory QA clone; PdfWriter has no reader trailer."""
    from pypdf import PdfReader
    buffer = io.BytesIO()
    writer.write(buffer)
    require(0<len(buffer.getvalue())<=CAP,'LOCAL_CLONE_CAP')
    return PdfReader(io.BytesIO(buffer.getvalue()),strict=True)


def paint(pdf,case=None):
    # Reuse qualified state evaluator; a local reader clone removes ONLY proven
    # neutral gs operators. No source/candidate file or helper global changes.
    resources = H.ownership(pdf)['leaves'][0][1]['/Resources']
    neutral_states(resources)
    ops = H.operations(pdf,0)
    for args,op in ops:
        if op==b'gs':
            require(len(args)==1 and str(args[0]) in H.deref(resources.get('/ExtGState',{})),'BOUND_NEUTRAL_GSTATE')
    local = H.clone(pdf)
    H.set_content(local,[(a,o) for a,o in ops if o!=b'gs'])
    observed = H.paint_check(serialized_reader(local))
    if case is not None:
        old = H.paint_check(original(case['source']))
        require(observed['shows'][:-1]==old['shows'] and len(observed['shows'])==3,'ALL_ORIGINAL_TEXT_PAINT_SURVIVES')
        require(observed['paints']==old['paints'],'IMAGE_DO_AND_BLUE_RECT_PAINT_SURVIVE')
        target = observed['shows'][-1]
        s = target['state']
        require(target['matrix']==(1,0,0,1,72,650) and s['size']==case['size'] and s['rgb']==case['rgb'] and
                s['mode']==s['tc']==s['tw']==s['ts']==0 and s['tz']==100,'CLOSED_LITERAL_TEXT_STYLE')
    return observed


def font_check(pdf,font):
    # Explicit adaptation of qualified closed-key font predicates for the
    # selected Andale bytes, editable-embedding flag and integer bbox profile.
    s = H.selected(pdf)
    d = s['descriptor']
    sf = font['sfnt']
    signed = lambda tag,at: struct.unpack_from('>h',sf.tables[tag],at)[0]
    trunc = lambda n: n//sf.units if n>=0 else -((-n)//sf.units)
    # CFX_Font::GetBBox scalable-face integer projection (chromium/8125,
    # core/fxge/cfx_font.cpp); NormalizeFontMetric vertical projection in
    # fpdfsdk/fpdf_edittext.cpp adds upem/2 before signed truncation. This is
    # a fixed projection from selected source DATA, not +/-1 or a % tolerance.
    expected_bbox = [trunc(signed('head',at)*1000) for at in (36,38,40,42)]
    require(list(d['/FontBBox'])==expected_bbox,'SOURCE_SDK_INTEGER_BBOX')
    require(s['font'].get('/Type')==s['cid'].get('/Type')=='/Font' and d.get('/Type')=='/FontDescriptor','FONT_OBJECT_TYPES')
    require(set(s['font'])=={'/Type','/Subtype','/BaseFont','/Encoding','/DescendantFonts','/ToUnicode'},'TYPE0_CLOSED_KEYS')
    required = {'/Type','/Subtype','/BaseFont','/CIDSystemInfo','/CIDToGIDMap','/FontDescriptor','/W'}
    require(set(s['cid']) in (required,required|{'/DW'}),'CID_CLOSED_KEYS')
    for obj,key in [(s['font'],'/BaseFont'),(s['cid'],'/BaseFont'),(d,'/FontName')]:
        require(str(obj[key])=='/AndaleMono','SELECTED_RESOURCE_EXACT_STEM')
    require(set(d)=={'/Type','/FontName','/Flags','/FontBBox','/ItalicAngle','/Ascent','/Descent','/CapHeight','/StemV','/FontFile2'},'DESCRIPTOR_CLOSED_KEYS')
    info = s['cid']['/CIDSystemInfo']
    require(set(info)=={'/Registry','/Ordering','/Supplement'} and str(info['/Registry'])=='Adobe' and
            str(info['/Ordering'])=='Identity' and int(info['/Supplement'])==0,'CID_SYSTEM_INFO')
    program = s['program'].get_data()
    parsed = andale_sfnt(program)  # valid altered payload is a predicate refusal
    require(program==font['data'],'EXACT_SELECTED_FULL_FONTFILE2')
    for role,stream in [('program',s['program']),('map',s['map']),('unicode',s['unicode'])]:
        require(set(stream)<={'/Length','/Filter'}|({'/Length1'} if role=='program' else set()) and
                ('/Filter' not in stream or stream['/Filter']=='/FlateDecode'),'FONT_TRANSPORT_CLOSED_KEYS')
        if '/Length1' in stream:
            require(int(stream['/Length1'])==109700,'FULL_FONT_LENGTH1')
    # PDFium preserves the source face's fixed-width bit. Andale's post table
    # declares nonzero isFixedPitch; it is not the proportional OFL profile.
    expected_flags = 32 | int(struct.unpack_from('>I',sf.tables['post'],12)[0] != 0)
    require(d['/Flags']==expected_flags and d['/ItalicAngle']==0 and d['/StemV']==70 and
            d['/Ascent']==trunc(signed('hhea',4)*1000+sf.units//2) and
            d['/Descent']==trunc(signed('hhea',6)*1000+sf.units//2) and d['/CapHeight']==d['/Ascent'] and
            s['cid'].get('/DW',1000)==1000,'SOURCE_VERTICAL_METRICS_AND_STYLE')
    return dict(programSHA256=sha(program),sourceGlyphs=parsed.count,actualBBox=list(d['/FontBBox']),
                sourceIntegerBBox=expected_bbox,capHeightPolicy='SDK ascent, not literal typographic cap height')


def reference(sourcepath,fontpath,case,dest):
    from reportlab.pdfgen import canvas
    from reportlab.pdfbase import pdfmetrics
    from reportlab.pdfbase.ttfonts import TTFont
    from pypdf import PdfReader
    from pypdf.generic import NameObject,TextStringObject
    font = font_plan(fontpath,case)
    writer = H.clone(original(sourcepath))
    name = 'T038MixedSourceAndale_'+str(case['stage'])
    pdfmetrics.registerFont(TTFont(name,io.BytesIO(font['data']),validate=1))
    for char,advance in zip(case['text'],font['advances']):
        require(abs(pdfmetrics.stringWidth(char,name,case['size'])-advance)<0.000001,'REPORTLAB_SOURCE_ADVANCE')
    out = io.BytesIO()
    c = canvas.Canvas(out,pagesize=(612,792),pageCompression=0,invariant=1)
    c.setFillColorRGB(*case['rgb'])
    c.setFont(name,case['size'])
    c.drawString(72,650,case['text'])
    c.showPage()
    c.save()
    overlay = PdfReader(io.BytesIO(out.getvalue()),strict=True)
    writer.pages[0].merge_page(overlay.pages[0],over=True,expand=False)
    if case['stage']>=2:
        writer._info.get_object()[NameObject('/Title')] = TextStringObject(case['title'])
    H.save_pdf(writer,dest)
    return font


def transition(previous,current):
    a,b = H.reader(previous),H.reader(current)
    g = H.RetainedGraph(a,b)
    for i,((_,x),(_,y)) in enumerate(zip(g.ta['nodes'],g.tb['nodes'])):
        g.compare(x,y,'R1-R2/tree/'+str(i))
    # /Contents and /Resources stored bytes, aliases and dictionaries included.
    return dict(mappedReferences=len(g.forward),streams=g.streams,contentsResources='EXACT_R1_R2')


def analyze(sourcepath,path,case,font,refviews,work,lock):
    result = dict(status='UNRUN',parse=H.unrun('not parsed'),predicates={p:H.unrun('not run') for p in PREDICATES})
    try:
        source,pdf = original(sourcepath),H.reader(path)
        # All objects (including unused generated fonts) stay bounded.
        from pypdf.generic import IndirectObject,StreamObject
        total = 0
        for generation,entries in pdf.xref.items():
            for number in entries:
                if number:
                    obj = pdf.get_object(IndirectObject(number,generation,pdf))
                    if isinstance(obj,StreamObject):
                        payload = obj.get_data()
                        total += len(payload)
                        require(len(payload)<=CAP and total<=CAP,'TOTAL_DECODED_CAP')
        result['parse'] = dict(status='PASS',sha256=sha(read(path)),decodedTotal=total)
    except Exception as exc:
        result.update(status='FAIL',parse=dict(status='FAIL',kind='infrastructureOrConstructor',reason=str(exc)[:500]))
        return result,None
    checks = {'retainedGraph':lambda:graph_check(source,pdf,case),'metadata':lambda:metadata(pdf,case),
      'selectedFont':lambda:font_check(pdf,font),'glyphPlan':lambda:H.glyph_check(pdf,dict(case,gids=font['gids']),font),
      'unicodeMapping':lambda:H.unicode_check(pdf,case),'actualText':lambda:H.actualtext_check(pdf),
      'paintState':lambda:paint(pdf,case)}
    for name,fn in checks.items():
        result['predicates'][name] = H.attempt(fn)
    for consumer in ('pypdfText','popplerText'):
        result['predicates'][consumer] = H.attempt(lambda c=consumer:H.extraction(pdf,path,case,lock,work,c))
    rendered = H.attempt(lambda:H.render(path,work,'actual',lock))
    views = None
    if rendered['status']=='PASS':
        views = rendered['evidence']
        result['views'] = H.compare_rgb(refviews,views,work,'difference')
        result['predicates']['wholeRGB'] = dict(status='PASS' if all(v['status']=='PASS' for v in result['views']) else 'FAIL',
            kind='predicateRefusal',reason='WHOLE_RGB_ZERO_TOLERANCE',evidence=H.public_views(views))
    else:
        result['predicates']['wholeRGB'] = rendered
    result['status'] = 'PASS' if all(v['status']=='PASS' for v in result['predicates'].values()) else 'FAIL'
    return result,views


def property_value(pdf,control):
    kind = control['kind']
    if kind in ('unknownInfo','dateInfo'):
        return {str(k):str(v) for k,v in pdf.trailer['/Info'].items()}
    if kind in ('KEEPposition','OLDdrop','ImageDoDrop','blueRectDrop'):
        return paint(pdf)
    if kind in ('wrongBaseline','size','RGB','disjointWhiteTarget'):
        shows = paint(pdf)['shows']
        if kind=='disjointWhiteTarget':
            return shows
        show = shows[-1]
        return show['matrix'] if kind=='wrongBaseline' else show['state']['size' if kind=='size' else 'rgb']
    if kind in ('FontFile2payload','hmtx'):
        data = H.selected(pdf)['program'].get_data()
        parsed = andale_sfnt(data)
        return dict(sha256=sha(data),hmtxSHA256=sha(parsed.tables['hmtx']),checksumValid=True)
    return H.property_value(pdf,control)


def mutate(writer,control,case,font):
    from pypdf.generic import NameObject as N,NumberObject as I,TextStringObject as T,ContentStream
    kind = control['kind']
    if kind in ('FontFile2payload','hmtx'):
        sf = font['sfnt']; data = bytearray(font['data'])
        tag = 'head' if kind=='FontFile2payload' else 'hmtx'
        relative = 4 if tag=='head' else min(font['gids'][0],sf.metrics-1)*4
        value = (int.from_bytes(sf.tables[tag][4:8],'big')^1).to_bytes(4,'big') if tag=='head' else (sf.advance(font['gids'][0])+100).to_bytes(2,'big')
        start = sf.records[tag][1]+relative
        data[start:start+len(value)] = value
        head = sf.records['head'][1]; data[head+8:head+12] = b'\0'*4
        for name,(at,offset,length) in sf.records.items():
            buf = bytearray(data[offset:offset+length])
            if name=='head':
                buf[8:12] = b'\0'*4
            struct.pack_into('>I',data,at+4,H.SFNT.checksum(buf))
        struct.pack_into('>I',data,head+8,(0xB1B0AFBA-H.SFNT.checksum(data))&0xFFFFFFFF)
        andale_sfnt(bytes(data))
        H.set_stream(H.writer_selection(writer)['program'],bytes(data))
    elif kind in ('InfoTitle','unknownInfo','dateInfo'):
        key = {'InfoTitle':'/Title','unknownInfo':'/Unexpected','dateInfo':'/ModDate'}[kind]
        # R2 is deliberately reset to the R1/R0 title, not an arbitrary value.
        writer._info.get_object()[N(key)] = T('T033 metadata canary' if case['stage']>=2 and kind=='InfoTitle' else 'WRONG')
    elif kind in ('globalImageAlias','sourceFontGlobalAlias'):
        # Split the wrapper explicitly so a shared direct dictionary cannot
        # redirect BOTH roles and accidentally leave the alias relation intact.
        page = writer.pages[0 if kind=='globalImageAlias' else 1]
        resources = copy.copy(page['/Resources'])
        key,alias = ('/XObject','/Im1') if kind=='globalImageAlias' else ('/Font','/F1')
        container = copy.copy(resources[key])
        container[N(alias)] = H.distinct_copy(writer,container[alias])
        resources[N(key)] = container
        page[N('/Resources')] = resources
    elif kind in ('KEEPposition','OLDdrop','ImageDoDrop','blueRectDrop','RGB'):
        ops = copy.deepcopy(ContentStream(H.raw(writer.pages[0],'/Contents'),writer).operations)
        if kind=='RGB':
            blocks,_ = H.text_blocks(ops)
            block = blocks[-1]
            start = next(i for i in range(len(ops)) if ops[i:i+len(block)]==block)
            idx = next(i for i in range(start,len(ops)) if ops[i][1] in (b'TJ',b'Tj'))
            ops.insert(idx,([I(0),I(1),I(0)],b'rg'))
        elif kind=='ImageDoDrop':
            require(sum(o==b'Do' for _,o in ops)==1,'CONSTRUCT_SINGLE_IMAGE_PAINT')
            ops = [(a,o) for a,o in ops if o!=b'Do']
        elif kind=='blueRectDrop':
            require(sum(o==b'f' for _,o in ops)==1,'CONSTRUCT_SINGLE_BLUE_RECT')
            ops = [(a,b'n' if o==b'f' else o) for a,o in ops]
        else:
            blocks,_ = H.text_blocks(ops)
            block = blocks[1 if kind=='KEEPposition' else 0]
            start = next(i for i in range(len(ops)) if ops[i:i+len(block)]==block)
            if kind=='OLDdrop':
                ops = ops[:start]+ops[start+len(block):]
            else:
                idx = next(i for i in range(start,start+len(block)) if ops[i][1]==b'Tm')
                args = list(ops[idx][0]); args[-1] = I(730)
                ops[idx] = (args,b'Tm')
        H.set_content(writer,ops)
    else:
        H.mutation(writer,control,dict(case,gids=font['gids']),font)
    return dict(kind=kind,predicate=control['predicate'])


def paired(control,case,roles,referencepath,work,lock):
    sourcepath,fontpath = roles['SOURCE-R0'],roles['selected-AndaleMono']
    original(sourcepath)
    font = font_plan(fontpath,case)
    refs = H.render(referencepath,work,'reference',lock)
    normalpath = work/'normal.pdf'
    H.save_pdf(H.clone(H.reader(roles[case['caseID']+'-ACTUAL-PUBLISHED'])),normalpath)
    normal,nviews = analyze(sourcepath,normalpath,case,font,refs,H.directory(work/'normal'),lock)
    row = dict(id=control['id'],status='FAIL',normal=normal,mutant=H.unrun('normal must pass'),intendedPredicate=control['predicate'],expectedRGBRelation=control['rgb'])
    if normal['status']!='PASS':
        row['reason'] = 'SERIALIZED_NORMAL_FULL_VALIDATOR_NOT_PASS'
        return row
    if control['kind']=='wrongDocumentPair':
        # Compare like serialization transports. Pypdf's normal writer rounds
        # decimal W operands; comparing its R2 normal to untouched native R1
        # mistakes transport precision for a metadata edit. The separate actual
        # native R1→R2 transition remains exact and is checked without rewriting.
        prior = work/'prior-normal.pdf'
        H.save_pdf(H.clone(H.reader(roles[CASES[0]['caseID']+'-ACTUAL-PUBLISHED'])),prior)
        row['normalPair'] = H.attempt(lambda:transition(prior,normalpath))
        require(row['normalPair']['status']=='PASS','NORMAL_METADATA_TRANSITION')
        writer = H.clone(H.reader(prior))
        before = H.reader(normalpath).trailer['/Info']['/Title'].original_bytes.hex()
    else:
        before = property_value(H.reader(normalpath),control)
        writer = H.clone(H.reader(normalpath))
        row['construction'] = mutate(writer,control,case,font)
    mutantpath = work/'mutant.pdf'
    H.save_pdf(writer,mutantpath)
    require(read(normalpath)!=read(mutantpath),'SERIALIZED_MUTANT_BYTES_DIFFER')
    fresh = H.reader(mutantpath)
    after = fresh.trailer['/Info']['/Title'].original_bytes.hex() if control['kind']=='wrongDocumentPair' else property_value(fresh,control)
    require(before!=after,'ACTUAL_PHYSICAL_PROPERTY_CHANGED')
    if isinstance(before,dict) and 'samePhysicalObject' in before:
        require(before['samePhysicalObject'] and not after['samePhysicalObject'],'PHYSICAL_ALIAS_ACTUALLY_SPLIT')
    if control['kind']=='RawASCIIHexEncodedOnly':
        require(before['decodedSHA256']==after['decodedSHA256'] and before['encodedSHA256']!=after['encodedSHA256'],'SAME_DECODED_DIFFERENT_RAW')
    mutant,mviews = analyze(sourcepath,mutantpath,case,font,refs,H.directory(work/'mutant'),lock)
    if control['kind']=='wrongDocumentPair':
        # Correct R1 content/resources paired with the wrong metadata revision.
        mutant['predicates']['metadataTransition'] = H.attempt(lambda:metadata(fresh,case))
    detector = mutant['predicates'][control['predicate']]
    infrastructure = [k for k,v in mutant['predicates'].items() if v.get('kind')=='infrastructureOrConstructor']
    relations = []
    if mviews is not None and nviews is not None:
        relations = [dict(view=str(d)+'-page'+str(p),identical=nviews[d,p]['rgb']==mviews[d,p]['rgb'],
                          normal=nviews[d,p]['rgbSHA256'],mutant=mviews[d,p]['rgbSHA256']) for d,p in VIEWS]
    rgbok = len(relations)==4 and (control['rgb']=='MEASURE' or
       (all(r['identical'] for r in relations) if control['rgb']=='IDENTICAL' else any(not r['identical'] for r in relations)))
    detected = detector.get('status')=='FAIL' and detector.get('kind')=='predicateRefusal'
    row.update(physicalPropertyBefore=before,physicalPropertyAfter=after,freshMutantParse=mutant['parse'],mutant=mutant,
               measuredRGBRelation=relations,infrastructureFailures=infrastructure,namedPredicateRefused=detected,
               status='PASS' if detected and rgbok and not infrastructure and mutant['parse']['status']=='PASS' else 'FAIL')
    return row


def value_id(value):
    return value['rawValue']


def job(function,work):
    def envelope():
        try:
            row = function()
        except BaseException as exc:
            row = dict(status='FAIL',kind='infrastructureOrConstructor',reason=type(exc).__name__+': '+str(exc)[:1000])
        return dict(row,allQ2Accepted=False,nativeOutcome='NOT_INFERRED',scope='3publishedStagesScope')
    return H.bounded(envelope,work)


def receipt_checks(roles):
    summary = load(roles['partial-or-final-summary'])
    ids = [c['caseID'] for c in CASES]
    for field in ('plannedStageIDs','attemptedStageIDs','actualCommittedStageIDs','actualPublishedStageIDs','actualFreshReopenedStageIDs','completedStageBodyIDs'):
        require(summary[field]==ids,'RECORDED_THREE:'+field)
    require(summary['allQ2Accepted'] is False and summary['taskAcceptance'] is False and summary['commonIDs']==COMMON and
            summary['existingBaseIDs']==[c['base'] for c in CASES] and not summary['remainingUnrunStageIDs'] and
            not summary['attemptedButNotPublished'],'RECORDED_CLOSED_SCOPE')
    for key in ('plannedSavedReopenedCount','completedSavedReopenedCount','completedStageBodyCount','actualSavedStagesCount'):
        require(summary[key]==3,'ACTUAL_COUNTER:'+key)
    r0 = load(roles['R0-actual-context'])
    session = r0['actualSession']
    revs = [value_id(session['currentRevisionID'])]
    hashes = [SOURCE_SHA]+PUB_SHAS
    receipts = []
    for case,digest in zip(CASES,PUB_SHAS):
        k = case['stage']
        r = load(roles[case['caseID']+'-receipt'])
        require(r==summary['stages'][k-1],'SUMMARY_ACTUAL_RECEIPT_IDENTICAL')
        request,revision,delta = r['typedRequestBeforePreview'],r['actualRevision'],r['actualDelta']
        rev = value_id(revision['revisionID'])
        require(value_id(revision['parentRevisionID'])==revs[-1] and value_id(request['expectedRevisionID'])==revs[-1] and
                revision['triggeringOperationID']==request['operationID'] and revision['contentHash']==digest and
                revision['verificationState']=='verified' and revision['byteCount']==len(read(roles[case['caseID']+'-ACTUAL-PUBLISHED'])),'ACTUAL_REVISION_BINDING')
        require(value_id(delta['baseRevisionID'])==value_id(delta['undoRevisionID'])==revs[-1] and value_id(delta['newRevisionID'])==rev and
                delta['affectedPageIDs']==([] if k==2 else session['pageIDs'][:1]) and not delta['warnings'] and
                not delta['preservationReport']['lost'],'ACTUAL_GENERIC_DELTA')
        require(r['stageBodyReachedEnd'] and not r['signatureWarningPresent'] and r['outputMode']==0o600 and
                r['actualPublicationSHA256']==digest and r['baseID']==case['base'],'RECORDED_STAGE_TERMINAL')
        for prefix,expected in [('beforeActualContext',hashes[k-1]),('committedActualContext',digest),('freshOrdinaryReopenContext',digest)]:
            ctx = r[prefix]
            require(ctx['canonicalSHA256']==expected and ctx['ownedSourceDescriptorReadOnly'] and ctx['ownedSourceMode']==0o400 and
                    ctx['ownedRootMode']==0o700 and ctx['permissions']==r0['permissions'],'RECORDED_CONTEXT')
        require(r['beforeActualContext']['actualSession']['sessionID']==session['sessionID'] and
                r['freshOpenReturnedSession']['sessionID']!=session['sessionID'] and
                value_id(r['actualSaveSnapshot']['savedOutputRevisionID'])==rev and not r['actualSaveSnapshot']['dirty'],'RECORDED_SAVE_FRESH_OPEN')
        for name,n in [('beforeNoOverwrite',k+3),('prewriteCurrentCommittedNoOverwrite',k+3),('afterPublicationNoOverwrite',k+4)]:
            proof = r[name]; codes = proof['actualCodes']
            require(len(codes)==n and all(v==('permissionDenied' if key.startswith('3:') else 'nameCollision') for key,v in codes.items()) and
                proof['expectedReadOnlyCurrentPolicyInspections']==n and proof['workerSubmissionsAfter']-proof['workerSubmissionsBefore']==n and
                proof['beforeInventory']==proof['afterInventory'] and proof['positiveSaveCount']==0 and
                proof['canonicalHistoryOriginalAndPriorOutputsUnchanged'],'RECORDED_NO_OVERWRITE_POLICY_INSPECTIONS')
        if k in (1,3):
            resource = r['actualResource' if k==1 else 'matchedCurrentFont']
            options = r['acceptedTypedOptions']['completeTypedOptions']
            require(resource['actualBytesSHA256']==FONT_SHA and resource['actualByteCount']==109700 and
                    value_id(resource['actualBinding']['revisionID'])==revs[-1] and
                    options['font']['referenceID']==resource['actualReferenceID'] and
                    sha(base64.b64decode(options['font']['bytes'],validate=True))==FONT_SHA and
                    options['frame']==dict(x=72,y=590,width=440,height=100) and not options['previewOnly'] and
                    options['acceptedPreview']==r['actualPreview']['digest'] and r['repeatPreviewIdenticalNoCanonicalOrFilesChange'],
                    'RECORDED_RESOURCE_PREVIEW_BINDING')
            command = request['command']['content']['command']
            key = 'addText' if k==1 else 'formatText'
            require(set(command)=={key},'RECORDED_TYPED_COMMAND')
            payload = command[key]
            require(payload['style']==dict(fontName='AndaleMono',fontSize=case['size'],alignment='left',
                    color=dict(red=case['rgb'][0],green=0,blue=case['rgb'][2],alpha=1)),'RECORDED_TYPED_LITERAL_STYLE')
            if k==1:
                require(payload['text']=='MIXED ASCII' and payload['origin']==dict(x=72,y=650) and payload['pageID']==session['pageIDs'][0],'RECORDED_ADD_INTENT')
            else:
                require(value_id(payload['token']['revisionID'])==revs[-1] and payload['token']['sessionID']==session['sessionID'] and
                        resource['actualReferenceID']!=receipts[0]['actualResource']['actualReferenceID'],'FRESH_R2_TEXT_AND_RESOURCE')
        else:
            require(r['completeFourFieldEndState']=={'title':'MIXED title'} and
                    request['command']['content']['command']=={'setMetadata':{'fields':{'title':'MIXED title'}}},'COMPLETE_KNOWN_FIELD_END_STATE')
        preserved = {'pageOrder','images','annotations','forms','links','permissions', 'text' if k==2 else 'metadata'}
        require(set(delta['preservationReport']['preserved'])==preserved and r['protectedOriginalAndPriorOutputCount']==k+2,'RECORDED_EXACT_PRESERVATION')
        for name in ('actualCommittedSnapshot','actualSaveSnapshot','originalSessionStillCurrent'):
            require(r[name]['sourceIdentity']==session['sourceIdentity'] and r[name]['pageIDs']==session['pageIDs'] and
                    r[name]['permissionSnapshot']==session['permissionSnapshot'],'RECORDED_ORIGINAL_SESSION_INTEGRITY')
        receipts.append(r); revs.append(rev)
    require(len(summary['history'])==6,'EXACT_SIX_HISTORY_EDGES')
    previous = 3
    for index,hist in enumerate(summary['history']):
        target = [2,1,0,1,2,3][index]
        require(hist['targetStage']==target and value_id(hist['actualRevision'])==revs[target] and
                hist['actualSHA256']==hist['capturedHistoricalSHA256']==hashes[target] and
                value_id(hist['fromActualRevision'])==revs[previous] and hist['direction']==('UNDO' if index<3 else 'REDO') and
                value_id(hist['savedOutputRevisionID'])==revs[3] and hist['dirty']==hist['expectedDirty']==(target!=3) and
                hist['oldR3HandleActualError']=='revisionConflict' and
                hist['handleGateWorkerSubmissionsAfter']==hist['handleGateWorkerSubmissionsBefore'],'SIX_ACTUAL_HISTORY_EDGES')
        require(hist['currentSemanticReadback']['canonicalSHA256']==hashes[target],'HISTORY_CURRENT_READBACK')
        previous = target
    r3 = receipts[-1]
    for name,tokenrev,fontrev in [('staleR1TokenUnderCurrentR2OuterCurrentR2Font',revs[1],revs[2]),
                                  ('staleR0WholeFontUnderCurrentR2OuterCurrentR2Token',revs[2],revs[0])]:
        p = r3[name]; q = p['typedCurrentRequestWithOneStaleInner']; o = p['actualOptionsAndResourceBinding']
        token = q['command']['content']['command']['formatText']['token']
        require(value_id(q['expectedRevisionID'])==value_id(p['currentOuterRevision'])==revs[2] and
                value_id(token['revisionID'])==tokenrev and value_id(o['resource']['actualBinding']['revisionID'])==fontrev and
                p['actualError']=='revisionConflict' and p['workerSubmissionsAfter']==p['workerSubmissionsBefore'] and
                p['beforeInventory']==p['afterInventory'] and p['canonicalHistorySourceFilesUnchanged'],'ISOLATED_CURRENT_OUTER_STALE_INNER')
    fresh = load(roles['same-R3-epoch-retirement-and-fresh-positive'])
    require(fresh['additionalCommits']==0 and fresh['canonicalHistoryAndFilesUnchanged'] and
            value_id(fresh['oldBeforeUndoR3Token']['revisionID'])==revs[3] and
            value_id(fresh['freshAfterRedoCurrentText']['selector']['token']['revisionID'])==revs[3] and
            value_id(fresh['freshCurrentResource']['actualBinding']['revisionID'])==revs[3] and
            fresh['freshRepeatPreview']['actualFont']=='AndaleMono','SAME_REVISION_EPOCH_RETIREMENT_FRESH_POSITIVE')
    return dict(status='PASS',recordedAssertionsOnly=True,revisions=revs,hashes=hashes,historyEdges=6,publications=3,
                sharedSafety='not rerun',publisherIdentity='not exposed; not invented')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    args = parser.parse_args()
    output = pathcheck(args.output)
    need(output.parent==E and re.fullmatch(r'mixed-text-meta-forensics-r[1-9][0-9]*',output.name),'VERSIONED_EXCLUSIVE_OUTPUT_ROOT')
    os.umask(0o077)
    output.mkdir(mode=0o700,exist_ok=False)
    # Plan persists even if a setup/lock/source prerequisite fails. No self hash.
    report = dict(schemaVersion=1,allQ2Accepted=False,nativeOutcome='NOT_INFERRED',taskAcceptance=False,
      scope='3publishedStagesScope',limitations=LIMITS,declaredCases=CASES,declaredControls=PLAN,
      frozenCaseCount=3,frozenControlCount=len(PLAN),rows=[dict(id=c['caseID'],status='UNRUN') for c in CASES]+
      [dict(id=c['id'],status='UNRUN') for c in PLAN],sourceAuthorRuntime='UNRUN',status='UNRUN')
    def checkpoint(name):
        data = (json.dumps(report,sort_keys=True,indent=2,allow_nan=False)+'\n').encode()
        with os.fdopen(os.open(output/name,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600),'wb') as f:
            f.write(data)
    checkpoint('declared-plan.json')
    try:
        before = protection()
        lock = setup()
        report['protectionBefore'] = before
        roles,inventory = roles_from_manifest(args.manifest)
        report['actualRoleInventory'] = inventory
        H.dump(output/'actual-role-map.json',inventory)
        report['recordedNativeBindings'] = receipt_checks(roles)
        references = {}
        # All three original-plus-literal references are serialized BEFORE the
        # first published-candidate analysis (record JSON is not paint authority).
        for c in CASES:
            case = dict(c,source=str(roles['SOURCE-R0']))
            work = H.directory(output/('reference-R'+str(c['stage'])))
            def make_ref(case=case,work=work):
                dest = work/'reference.pdf'
                reference(roles['SOURCE-R0'],roles['selected-AndaleMono'],case,dest)
                return dict(status='PASS',reference=str(dest.relative_to(ROOT)),views=H.public_views(H.render(dest,work,'literal',lock)))
            outcome = job(make_ref,work)
            report.setdefault('references',[]).append(outcome)
            require(outcome['status']=='PASS','REFERENCE_CONSTRUCTION_FAILED_PRESERVE_FIRST_RESULT')
            references[c['stage']] = work/'reference.pdf'
        report['metadataR1R2'] = H.attempt(lambda:transition(roles[CASES[0]['caseID']+'-ACTUAL-PUBLISHED'],roles[CASES[1]['caseID']+'-ACTUAL-PUBLISHED']))
        for i,c in enumerate(CASES):
            case = dict(c,source=str(roles['SOURCE-R0']))
            work = H.directory(output/('positive-R'+str(c['stage'])))
            def positive(case=case,work=work):
                font = font_plan(roles['selected-AndaleMono'],case)
                refviews = H.render(references[case['stage']],work,'reference',lock)
                analysis,_ = analyze(roles['SOURCE-R0'],roles[case['caseID']+'-ACTUAL-PUBLISHED'],case,font,refviews,H.directory(work/'published'),lock)
                return dict(id=case['caseID'],status=analysis['status'],analysis=analysis)
            report['rows'][i] = dict(job(positive,work),id=c['caseID'])
        for i,control in enumerate(PLAN):
            case = dict(CASES[control['stage']-1],source=str(roles['SOURCE-R0']))
            work = H.directory(output/('control-'+str(i+1)))
            outcome = job(lambda control=control,case=case,work=work:
                paired(control,case,roles,references[case['stage']],work,lock),work)
            report['rows'][3+i] = dict(outcome,id=control['id'])
        report['protectionAfter'] = protection()
        require(report['protectionAfter']==before,'SOURCE_INPUT_CHANGED')
        report['status'] = 'PASS' if all(r['status']=='PASS' for r in report['rows']) and report['metadataR1R2']['status']=='PASS' else 'FAIL'
    except BaseException as exc:
        report.update(status='FAIL',setupOrRunFailure=type(exc).__name__+': '+str(exc)[:1000])
        if 'H' in globals():
            report['protectionAfterFailure'] = H.attempt(protection)
    finally:
        if 'H' in globals():
            report['counts'] = H.counts(report['rows'])
            report['consumerAccounting'] = {}
            for group,analyses in [('publishedPositive',[r.get('analysis',{}) for r in report['rows'][:3]]),
                                   ('serializedNormal',[r.get('normal',{}) for r in report['rows'][3:]]),
                                   ('mutant',[r.get('mutant',{}) for r in report['rows'][3:]])]:
                accounting = {key:H.counts([a.get('predicates',{}).get(key,{'status':'UNRUN'}) for a in analyses])
                              for key in ('pypdfText','popplerText','wholeRGB')}
                accounting.update(declaredDocuments=len(analyses),declaredRGBViews=4*len(analyses),
                    RGBViewCounts=H.counts([next((v for v in a.get('views',[]) if v['view']==str(d)+'-page'+str(p)),{'status':'UNRUN'})
                                           for a in analyses for d,p in VIEWS]))
                report['consumerAccounting'][group] = accounting
            report['ownedInventoryBeforeReport'] = H.output_inventory(output,8000,768*1024*1024)
            report['expectedFinalFileCount'] = report['ownedInventoryBeforeReport']['files']+1
        checkpoint('report.json')
    print(json.dumps(dict(status=report['status'],allQ2Accepted=False,nativeOutcome='NOT_INFERRED',report=str(output/'report.json'))))
    return 0 if report['status']=='PASS' else 1


if __name__=='__main__':
    raise SystemExit(main())
