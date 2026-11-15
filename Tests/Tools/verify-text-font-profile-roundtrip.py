#!/usr/bin/env python3
"""T038 finite saved text/font forensic consumer. SOURCE AUTHORED; UNRUN.

Parent only, AFTER source-author exit:
 .hermes/qa-tools/bin/python -I Tests/Tools/verify-text-font-profile-roundtrip.py \
 --manifest Documentation/Evidence/T038/text-font-four-native-green-attachments/manifest.json \
 --output Documentation/Evidence/T038/text-font-forensics-r1

No app/SDK imports, font discovery, downloads, fallback fonts, task acceptance or
producer raster golden. Reference intent comes from literal strings and selected
source SFNT data. Native CoreText characterization is a crosscheck, not authority.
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
import resource
import runpy
import signal
import stat
import struct
import subprocess
import sys
import tempfile
import time
import warnings
import zlib

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
EVIDENCE = ROOT / 'Documentation/Evidence/T038'
AUTHOR = EVIDENCE / 'text-font-forensic-source'
CORPUS = EVIDENCE / 'text-font-four-native-green-attachments'
RESOURCES = EVIDENCE / 'text-font-resources'
FROZEN = ROOT / '.scratch/t038-text-font-review-frozen'
CAP = 2 * 1024 * 1024
FONT_CAP = 262144
GLYPH_CAP = 4096
FROZEN_SHA = 'b5ef8207c1e69a0fc9fdc93b43d5c40286ce40242a2bb41f71cfc41e162a863b'
MANIFEST_SHA = '20dfbd837472ca0921e93d778200b2c5da4d16625b3a8d48ce2c699abaaf1b18'
RESOURCE_SHA = '4c26a948a47bc64b260e9eab24c2f576dde2582aaf6d52a56e9f25105881de40'
GATE_SHA = '2e81171357df060d34887e879e62997dde760755b4e1b89cd59f6b4bb2338476'
LOCK_SHA = 'fe8bfed642f14dd14f29c6e8b68cbd000a49a0ed17de7493f929d186c2909566'
SOURCE_SEAL_SHA = '0dad9e118cb6dc978deee8ea8c246f38565d4bc5d9309a2749b79c8a5fbe3e8a'
CONTEXT_SEAL_SHA = 'd9311ca97eb128e8939c015109912716b96f5119b00ad7a4fb1a70b95443e85c'
PYTHON_SHA = '29f3d76003dfe31a58c6e8af63bc40d9fcb3ddcba4234f6d4107fd4f45dfcce8'
PYTHON_REAL = Path('/Volumes/WDBlack4TB/opt/miniconda3/bin/python3.13')
PREFIX = 'EditingTextFontProfileRoundTripTests/'
REFUSAL_METHOD = PREFIX + 'testQ2RotatedClippedMissingFontAndMissingGlyphRefuseWithLiveControls()'
# Declared before consumers or any source/candidate read. GIDs below characterize
# the exact immutable selected derivatives; actual cmap/hmtx/GSUB are read too.
PROFILES = [
 dict(caseID='T038-font-CJK-ADD', key='cjk', text='Résumé 日本語のテキスト',
      paint='Résumé 日本語のテキスト', baseline=650, change=False,
      clusters=list('Résumé 日本語のテキスト'), gids=[51,96,84,86,78,96,1,241,242,244,105,108,106,107,109],
      method=PREFIX+'testQ2GenericUnicodeCJKAddWithRealFontPublishesAndReopens()'),
 dict(caseID='T038-font-SUBSET-CHANGE', key='cjk', text='日本語 編集', paint='日本語 編集',
      baseline=700, change=True, clusters=list('日本語 編集'), gids=[241,242,244,1,243,245],
      method=PREFIX+'testQ2SubsetSourceChangeRequiresExactCurrentPreviewThenPublishesCJK()'),
 dict(caseID='T038-font-LIGATURE-ADD', key='ligature', text='office affinity ffi fl fi',
      paint='o\uFB03ce a\uFB03nity \uFB03 \uFB02 \uFB01', baseline=650, change=False,
      clusters=['o','ffi','c','e',' ','a','ffi','n','i','t','y',' ','ffi',' ','fl',' ','fi'],
      gids=[80,119,68,70,1,66,119,79,74,85,90,1,119,1,122,1,121],
      method=PREFIX+'testQ2RealDefaultLigaturesCharacterizeClustersAndPublishLogicalText()'),
]
REFUSALS = [('rotated','unsupportedContent'), ('clipped','unsupportedContent'),
            ('missing-selected-font-resource','fidelityRequiresReview'), ('missing-U1F600-glyph','unsupportedContent')]
VIEWS = [(dpi,page) for dpi in (72,144) for page in (1,2)]
PREDICATES = ['retainedGraph','selectedFont','glyphPlan','unicodeMapping','actualText',
              'paintState','pypdfText','popplerText','wholeRGB']
# (mutation, intended detector, required normal/mutant full RGB relation)
CONTROL_KINDS = [
 ('wrongCID','glyphPlan','DIFFERENT'), ('wrongVisibleGlyph','glyphPlan','DIFFERENT'),
 ('dropShowGlyphcluster','glyphPlan','DIFFERENT'), ('WWidthmetric','glyphPlan','MEASURE'),
 ('FontFile2payload','selectedFont','MEASURE'), ('hmtx','selectedFont','MEASURE'),
 ('ToUnicodecluster','unicodeMapping','IDENTICAL'), ('ActualText','actualText','IDENTICAL'),
 ('wrongBaseline','paintState','DIFFERENT'), ('positionSpacing','glyphPlan','DIFFERENT'),
 ('size','paintState','DIFFERENT'), ('RGB','paintState','DIFFERENT'),
 ('invisibleExtraLogicalTarget','paintState','IDENTICAL'),
 ('disjointWhiteTarget','paintState','IDENTICAL'), ('duplicateShownGlyphPaint','glyphPlan','MEASURE'),
 ('misassociatedFontReference','selectedFont','MEASURE'), ('unusedSourceFontLoss','retainedGraph','IDENTICAL'),
 ('globalImageAlias','retainedGraph','IDENTICAL'), ('sourceWidgetFieldAssociation','retainedGraph','IDENTICAL'),
 ('InfoTitle','retainedGraph','IDENTICAL'), ('unselectedContent','retainedGraph','DIFFERENT'),
 ('RawASCIIHexEncodedOnly','retainedGraph','IDENTICAL'), ('trailerIDAdded','retainedGraph','IDENTICAL'),
 ('unselectedAnnoLoss','retainedGraph','DIFFERENT'), ('opaqueCFfontSubsetName','selectedFont','IDENTICAL'),
 ('leafMissingParent','retainedGraph','IDENTICAL'), ('leafWrongParent','retainedGraph','IDENTICAL'),
 ('leafValueEqualOrphanParent','retainedGraph','IDENTICAL'),
 ('sourceFORMRecompression','retainedGraph','IDENTICAL'),
 ('ligatureLogicalPresentation','unicodeMapping','IDENTICAL'),
 ('ligatureLogicalSplit','unicodeMapping','IDENTICAL'),
 ('sourceFontGlobalAlias','retainedGraph','IDENTICAL'),
 ('widgetPageAssociation','retainedGraph','IDENTICAL'),
 ('sourceFormFontAlias','retainedGraph','IDENTICAL'),
 ('unknownResourceNullKey','retainedGraph','IDENTICAL'),
 ('CIDDefaultWidth','selectedFont','IDENTICAL'),
]
NEGATIVE_PLAN = [dict(id=p['caseID']+'--'+k,caseID=p['caseID'],kind=k,predicate=d,rgb=r)
                 for p in PROFILES for k,d,r in CONTROL_KINDS
                 if not k.startswith('ligatureLogical') or p['key']=='ligature']
NEGATIVE_PLAN += [dict(id=PROFILES[1]['caseID']+'--blackHiddenOld',caseID=PROFILES[1]['caseID'],
                      kind='blackHiddenOld',predicate='paintState',rgb='IDENTICAL')]
NEGATIVE_PLAN += [dict(id=p['caseID']+'--CJKGlyph-'+str(i),caseID=p['caseID'],
                      kind='CJKGlyph',index=i,predicate='glyphPlan',rgb='DIFFERENT')
                 for p in PROFILES if p['key']=='cjk' for i,c in enumerate(p['clusters'])
                 if any(ord(ch)>0x3000 for ch in c)]
LIMITATIONS = [
 'allQ2Accepted=false; nativeOutcome=NOT_INFERRED; rawSDKCasesNotExecuted=true.',
 'Source author executed no checker, Python syntax/import, consumer, native build or test.',
 'Three external font profiles only; no all-language, Hebrew-only, imported, mixed-family, UI or T039 qualification.',
 'Native receipt booleans are validated recorded assertions, not independently reexecuted lifecycle or FD observations.',
 'No publisher worker identity is exposed or invented. Service tiles are admission evidence only.',
 'Reference uses source-only hmtx clusters and ReportLab paint; source CTLine is the same OS shaper as producer, only a crosscheck.',
 'Full CropBox RGB equality at 72/144 dpi has zero tolerance; no ink mask, ROI, crop adjustment or candidate golden.',
 'Finite caps plus CPU30/FSIZE32MiB/NOFILE128/wall40 per job; no enforced Darwin DATA/AS/RSS claim.',
 'Numeric retained scalar equality is parsed numeric equality, not discarded PDF lexical precision proof.',
]


class Refused(ValueError):
    def __init__(self,reason,evidence=None):
        super().__init__(reason)
        self.evidence = evidence


def need(ok, reason):
    if not ok:
        raise Refused(reason)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def safe(path, base=ROOT, exists=True):
    p = Path(path)
    need('..' not in p.parts, 'PATH_TRAVERSAL')
    p = Path(os.path.abspath(p))
    for q in [p,*p.parents]:
        need(not q.is_symlink(), 'DATA_SYMLINK:'+str(q))
    p = p.resolve(strict=exists)
    need(p.is_relative_to(base.resolve()) and p != base.resolve(), 'OWNED_PATH')
    return p


def read(path, cap=CAP):
    p = safe(path)
    fd = os.open(p, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, 'rb') as f:
        before = os.fstat(f.fileno())
        need(stat.S_ISREG(before.st_mode) and 0 < before.st_size <= cap, 'BOUNDED_INPUT:'+p.name)
        data = f.read(cap+1)
        after = os.fstat(f.fileno())
    need(len(data)==before.st_size and (before.st_size,before.st_mtime_ns,before.st_ino)==
         (after.st_size,after.st_mtime_ns,after.st_ino), 'INPUT_CHANGED')
    return data


def streamed_fact(path,cap=16*1024*1024,allow_empty=False):
    """Hash-only archived attachments; no parse/decode of huge R0 JSON raster.

    Parsed documents/JSON inputs remain <=2 MiB. Actual source-observation
    attachments are ~10.3 MB escaped rasters and never oracle authority.
    """
    p = safe(path)
    fd = os.open(p,os.O_RDONLY|os.O_NOFOLLOW)
    h,count = hashlib.sha256(),0
    with os.fdopen(fd,'rb') as f:
        before = os.fstat(f.fileno())
        need(stat.S_ISREG(before.st_mode) and (0<=before.st_size if allow_empty else 0<before.st_size) and before.st_size<=cap,'HASH_ONLY_ARCHIVE_CAP')
        while True:
            block = f.read(65536)
            if not block:
                break
            count += len(block)
            need(count<=cap,'HASH_ONLY_STREAM_CAP')
            h.update(block)
        after = os.fstat(f.fileno())
    need(count==before.st_size and (before.st_ino,before.st_size,before.st_mtime_ns)==
         (after.st_ino,after.st_size,after.st_mtime_ns),'HASH_ONLY_SOURCE_CHANGED')
    return dict(sha256=h.hexdigest(),bytes=count)


def put(path, data):
    p = safe(path, EVIDENCE, exists=False)
    need(len(data)<=32*1024*1024, 'OUTPUT_FILE_CAP')
    fd = os.open(p, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd,'wb') as f:
        f.write(data)
    return dict(path=str(p.relative_to(ROOT)),sha256=sha(data),bytes=len(data))


def dump(path, value):
    return put(path, (json.dumps(value,ensure_ascii=False,sort_keys=True,indent=2,allow_nan=False)+'\n').encode())


def directory(path):
    p = safe(path,EVIDENCE,exists=False)
    p.mkdir(mode=0o700)
    return p


def loads(data):
    def pairs(rows):
        out = {}
        for k,v in rows:
            need(k not in out,'DUPLICATE_JSON_KEY')
            out[k] = v
        return out
    def bad(_):
        raise Refused('NONFINITE_JSON')
    return json.loads(data,object_pairs_hook=pairs,parse_constant=bad)


def load(path):
    return loads(read(path))


def protection():
    """Current source snapshot; never repin an old verifier to today's value."""
    pinbytes = read(AUTHOR/'beforeafterseals/before.tsv',8*CAP)
    need(sha(pinbytes)==SOURCE_SEAL_SHA,'AUTHOR_SOURCE_SNAPSHOT_HASH')
    pins = pinbytes.decode().splitlines()
    contextbytes = read(AUTHOR/'beforeafterseals/context-before.tsv')
    need(sha(contextbytes)==CONTEXT_SEAL_SHA,'FINALIZATION_CONTEXT_SNAPSHOT_HASH')
    pins += contextbytes.decode().splitlines()
    need(sum(row.startswith('L\t') for row in pins)==18,'EXACT_EIGHTEEN_LEGAL_CODE_SYMLINKS')
    result = []
    for row in pins:
        fields = row.split('\t')
        kind,rel = fields[:2]
        need(not Path(rel).is_absolute() and '..' not in Path(rel).parts,'PIN_PATH')
        p = ROOT/rel
        s = p.lstat()
        for parent in p.parents:
            need(not parent.is_symlink(),'PIN_PARENT_LINK')
        if kind=='L':
            need(rel.startswith('Native/') and p.is_symlink() and len(fields)==6,'CODE_LINK_ONLY')
            target = p.resolve(strict=True)
            need(str(p.readlink())==fields[2] and str(target)==fields[3] and target.is_relative_to(ROOT), 'EXACT_CODE_LINK')
            actual = sha(target.read_bytes())
            need(actual==fields[4],'SEPARATE_CODE_TARGET_HASH')
            expectedstat = fields[5]
        else:
            need(kind=='F' and len(fields)==4 and stat.S_ISREG(s.st_mode),'REGULAR_PIN')
            # Protection hashes archival bytes, including legitimate empty
            # no-change diffs. These files are never parsed as PDF/JSON inputs.
            actual = streamed_fact(p,64*CAP,allow_empty=True)['sha256']
            need(actual==fields[2],'PROTECTED_HASH:'+rel)
            expectedstat = fields[3]
        mode,size,inode,mtime,ctime = map(int,expectedstat.split('|'))
        need(stat.S_IMODE(s.st_mode)==int(str(mode),8) and s.st_size==size and s.st_ino==inode and
             int(s.st_mtime)==mtime and int(s.st_ctime)==ctime,'PROTECTED_STAT:'+rel)
        result.append((rel,actual))
    need(sum(r.startswith('Native/') for r,_ in result)>=246,'NATIVE_PROTECTION_DENOMINATOR')
    frozenbytes = read(FROZEN/'hashes.json')
    need(sha(frozenbytes)==FROZEN_SHA,'IMMUTABLE_FROZEN258_SEAL')
    frozen = loads(frozenbytes)
    need(len(frozen)==258 and sum(p.startswith('Native/') for p in frozen)==246,'FROZEN258_NATIVE246_COUNT')
    current = dict(result)
    for rel,digest in frozen.items():
        need(current.get(rel)==digest and sha(read(FROZEN/rel))==digest,'FROZEN_CURRENT_SOURCE:'+rel)
    old = load(EVIDENCE/'metadata-geometry-forensic-source/metadata/current-source249.json')
    need(len(old)==249,'HISTORICAL249_DENOMINATOR')
    for rel,fact in old.items():
        need(current.get(rel)==fact.get('sha256',fact.get('targetSHA256')),'HISTORICAL249_UNCHANGED:'+rel)
    own = Path(__file__).resolve()
    need(sha(read(AUTHOR/'newcopy'/own.name))=='851a8d3c400be6554fbb927f488234c838c98c94185ed7dffacc74db7298e57b','ORIGINAL_AUTHOR_COPY_INTACT')
    need(read(own)==read(EVIDENCE/'text-font-forensic-parent-correction-r6/newcopy'/own.name),'CURRENT_CORRECTED_SOURCE_COPY')
    return dict(paths=len(result),sha256=sha(json.dumps(result).encode()),frozen258=FROZEN_SHA,toolSHA256=sha(read(own)))


def configure():
    need(sys.flags.isolated==1 and Path(sys.executable).absolute()==ROOT/'.hermes/qa-tools/bin/python', 'PINNED_ISOLATED_PYTHON')
    exe = ROOT/'.hermes/qa-tools/bin/python'
    need(exe.resolve()==PYTHON_REAL and sha(exe.read_bytes())==PYTHON_SHA,'INTERPRETER_HASH')
    gate = ROOT/'Tests/Tools/verify-output.py'
    need(sha(read(gate))==GATE_SHA and sha(read(gate.with_name('toolchain-lock.json')))==LOCK_SHA,'UNCHANGED_TOOLCHAIN_GATE')
    lock = runpy.run_path(str(gate),run_name='text_font_unchanged_toolchain_gate')['check_toolchain']()
    # Required original check_toolchain returns before third-party imports.
    from pypdf import overwrite_configuration
    from PIL import Image
    overwrite_configuration(maximum_declared_stream_length=CAP,array_based_stream_maximum_output_length=CAP,
        array_maximum_element_count=4096,dictionary_maximum_element_count=128,zlib_maximum_output_length=CAP,
        zlib_maximum_recovery_input_length=CAP,stream_decoding_work_maximum_length=8*CAP,
        stream_parsing_work_maximum_count=16000,stream_filters_maximum_length=4,
        page_tree_maximum_depth=8,page_tree_maximum_entries=128,page_tree_maximum_page_entries=512,
        image_maximum_buffer_size=CAP,jbig2dec_binary=None,disable_legacy_handling=True)
    Image.MAX_IMAGE_PIXELS = 2000000
    return lock


def expected_roles(profile):
    suffixes = {'source':'pdf','source-R0':'rgba','source-observation':'json','source-inventory':'plist',
        'selected-font':'ttf','font-manifest':'json','font-OFL':'txt','preview-first':'json',
        'preview-first-RASTER':'rgba','preview-repeated':'json','independent-CoreText-shape':'json',
        'canonical':'pdf','canonical-proof':'json','canonical-RASTER':'rgba',
        'successor-current-preview':'json','published':'pdf','published-proof':'json',
        'reopened':'rgba','reopened-proof':'json','receipt':'json'}
    return {profile['caseID']+'-'+k:v for k,v in suffixes.items()}


def manifest(path):
    need(safe(path)==CORPUS/'manifest.json' and sha(read(path))==MANIFEST_SHA,'EXACT_MANIFEST')
    records = load(path)
    need(isinstance(records,list) and len(records)==4,'FOUR_ACTUAL_METHOD_RECORDS')
    expected = {p['method']:expected_roles(p) for p in PROFILES}
    rr = {}
    for name,_ in REFUSALS:
        base = 'T038-font-REFUSAL-'+name+'-'
        rr.update({base+k:v for k,v in {'source':'pdf','source-R0':'rgba','receipt':'json',
            'control-source':'pdf','control-R0':'rgba','control-canonical':'pdf','control-proof':'json',
            'font-manifest':'json','selected-font':'ttf','font-OFL':'txt'}.items()})
        if name in ('rotated','clipped'):
            rr[base+'remove-control-canonical']='pdf'
    expected[REFUSAL_METHOD] = rr
    roles,seen,methods,inventory = {},set(),set(),[]
    for record in records:
        method = record['testIdentifier']
        need(method in expected and method not in methods,'CLOSED_METHOD_ID')
        need(record['testIdentifierURL'].endswith(method.removesuffix('()')),'METHOD_URL')
        methods.add(method)
        mapped = set()
        for att in record['attachments']:
            need(att['isAssociatedWithFailure'] is False,'FAILURE_ATTACHMENT')
            name,human = att['exportedFileName'],att['suggestedHumanReadableName']
            need(re.fullmatch(r'[A-F0-9-]{36}(?:\.(?:pdf|json|ttf|txt|plist))?',name) and name not in seen,'EXPORTED_NAME')
            seen.add(name)
            parts = human.split('_0_')
            need(len(parts)==2,'ATTACHMENT_ROLE_FORMAT')
            role = parts[0]
            ext = parts[1].rsplit('.',1)[-1]
            # Same canonical prefix has both a PDF and a tile. Extension is
            # authoritative before selecting a PDF, never first-prefix-match.
            if ext=='rgba' and role.endswith(('-canonical','-preview-first')):
                role += '-RASTER'
            need(role in expected[method] and expected[method][role]==ext and role not in mapped,'EXACT_ROLE_EXTENSION')
            need(re.fullmatch(r'[A-F0-9-]{36}\.'+ext,parts[1]),'HUMAN_UUID_EXTENSION')
            mapped.add(role)
            p = safe(CORPUS/name)
            fact = streamed_fact(p)
            roles[role] = p
            inventory.append(dict(method=method,role=role,extension=ext,path=str(p.relative_to(ROOT)),**fact))
        need(mapped==set(expected[method]),'COMPLETE_METHOD_ROLE_INVENTORY')
    need(methods==set(expected),'COMPLETE_FOUR_METHODS')
    need({p.name for p in CORPUS.iterdir()}==seen|{'manifest.json'},'EXACT_CORPUS_FILES')
    need(sum(x['extension']=='pdf' for x in inventory)==23,'NINE_POSITIVE_AND_FOURTEEN_CONTROL_PDFS')
    return roles,inventory


class SFNT:
    """Bounded SFNT, format4/12 cmap and hmtx reader; no fontTools/HarfBuzz."""
    def __init__(self,data):
        need(12<=len(data)<=FONT_CAP and data[:4]==b'\0\1\0\0','STATIC_TRUETYPE')
        self.data = data
        count = self.u16(data,4)
        need(0<count<=128 and 12+count*16<=len(data),'SFNT_DIRECTORY')
        self.tables,self.records = {},{}
        ranges = []
        for i in range(count):
            at = 12+i*16
            tag = data[at:at+4].decode('ascii')
            checksum,offset,length = struct.unpack_from('>III',data,at+4)
            need(tag not in self.tables and offset>=12+count*16 and offset+length<=len(data),'SFNT_TABLE_BOUNDS')
            need(all(offset+length<=a or offset>=b for a,b in ranges),'SFNT_TABLE_OVERLAP')
            ranges.append((offset,offset+length))
            self.tables[tag] = data[offset:offset+length]
            self.records[tag] = (at,offset,length)
            table = bytearray(self.tables[tag])
            if tag=='head':
                need(len(table)>=54,'HEAD_LENGTH')
                table[8:12]=b'\0'*4
            need(self.checksum(table)==checksum,'SFNT_TABLE_CHECKSUM:'+tag)
        need({'head','hhea','hmtx','maxp','cmap','OS/2','name','glyf','loca','post'}<=set(self.tables),'REQUIRED_SFNT_TABLES')
        need(not {'CFF ','CFF2','fvar','gvar','HVAR'}&set(self.tables),'STATIC_GLYF_ONLY')
        need(self.checksum(data)==0xB1B0AFBA,'WHOLE_SFNT_CHECKSUM')
        self.units = self.u16(self.tables['head'],18)
        self.count = self.u16(self.tables['maxp'],4)
        self.metrics = self.u16(self.tables['hhea'],34)
        need(16<=self.units<=16384 and 0<self.metrics<=self.count<=4096,'SFNT_METRICS_BOUNDS')
        need(len(self.tables['hmtx'])>=4*self.metrics+2*(self.count-self.metrics),'HMTX_LENGTH')
        need(self.u16(self.tables['OS/2'],8)==0,'EMBEDDING_FLAGS')
        self.cmap = self.read_cmap()

    @staticmethod
    def u16(data,at):
        need(0<=at and at+2<=len(data),'FONT_U16_BOUNDS')
        return struct.unpack_from('>H',data,at)[0]

    @staticmethod
    def checksum(data):
        data = bytes(data)+b'\0'*((-len(data))%4)
        return sum(struct.unpack('>'+str(len(data)//4)+'I',data))&0xFFFFFFFF

    def advance(self,gid):
        need(0<gid<self.count,'NONZERO_GLYPH_IN_SOURCE_FONT')
        return self.u16(self.tables['hmtx'],4*min(gid,self.metrics-1))

    def read_cmap(self):
        d = self.tables['cmap']
        n = self.u16(d,2)
        need(0<n<=32 and 4+8*n<=len(d),'CMAP_RECORDS')
        maps = []
        for i in range(n):
            platform,encoding,off = struct.unpack_from('>HHI',d,4+i*8)
            if platform not in (0,3):
                continue
            fmt = self.u16(d,off)
            m = {}
            if fmt==4:
                length = self.u16(d,off+2)
                t = d[off:off+length]
                need(len(t)==length,'CMAP4_LENGTH')
                segments = self.u16(t,6)//2
                need(0<segments<=1024 and 16+8*segments<=len(t),'CMAP4_SEGMENTS')
                for j in range(segments):
                    end = self.u16(t,14+j*2)
                    start = self.u16(t,16+segments*2+j*2)
                    delta = self.u16(t,16+segments*4+j*2)
                    roat = 16+segments*6+j*2
                    ro = self.u16(t,roat)
                    need(start<=end and end-start<=4096,'CMAP4_RANGE')
                    for cp in range(start,end+1):
                        if cp==65535:
                            continue
                        g = self.u16(t,roat+ro+2*(cp-start)) if ro else cp
                        g = (g+delta)&65535 if g or not ro else 0
                        if g:
                            need(g<self.count,'CMAP4_GID')
                            m[cp] = g
            elif fmt==12:
                need(off+16<=len(d),'CMAP12_HEADER')
                length,language,groups = struct.unpack_from('>III',d,off+4)
                need(groups<=4096 and off+length<=len(d) and 16+groups*12<=length,'CMAP12_LENGTH')
                for j in range(groups):
                    first,last,g = struct.unpack_from('>III',d,off+16+j*12)
                    need(first<=last<=0x10FFFF and last-first<=4096 and g+last-first<self.count,'CMAP12_GROUP')
                    for cp in range(first,last+1):
                        if g+cp-first:
                            m[cp] = g+cp-first
            else:
                continue
            need(len(m)<=4096,'CMAP_EXPANSION_CAP')
            maps.append(m)
        need(maps,'UNICODE_CMAP_REQUIRED')
        result = {}
        for m in maps:
            for cp,g in m.items():
                need(cp not in result or result[cp]==g,'CMAP_CONFLICT')
                result[cp] = g
        return result

    def ligatures(self):
        """Read actual GSUB liga lookup type4 (and extension type7) records."""
        d = self.tables['GSUB']
        featureoff,lookupoff = self.u16(d,6),self.u16(d,8)
        indices = set()
        count = self.u16(d,featureoff)
        need(count<=128,'GSUB_FEATURE_CAP')
        for i in range(count):
            at = featureoff+2+6*i
            tag = d[at:at+4]
            off = featureoff+self.u16(d,at+4)
            n = self.u16(d,off+2)
            need(n<=128,'GSUB_FEATURE_LOOKUPS')
            if tag==b'liga':
                indices.update(self.u16(d,off+4+2*j) for j in range(n))
        def coverage(at):
            fmt,n = self.u16(d,at),self.u16(d,at+2)
            need(n<=4096,'GSUB_COVERAGE_CAP')
            if fmt==1:
                return [self.u16(d,at+4+2*j) for j in range(n)]
            need(fmt==2,'GSUB_COVERAGE_FORMAT')
            out = []
            for j in range(n):
                a,b,index = struct.unpack_from('>HHH',d,at+4+6*j)
                need(index==len(out) and a<=b and len(out)+b-a+1<=4096,'GSUB_COVERAGE_RANGE')
                out.extend(range(a,b+1))
            return out
        result = {}
        nlookup = self.u16(d,lookupoff)
        need(nlookup<=256 and all(i<nlookup for i in indices),'GSUB_LOOKUP_INDICES')
        for i in sorted(indices):
            off = lookupoff+self.u16(d,lookupoff+2+2*i)
            typ,n = self.u16(d,off),self.u16(d,off+4)
            need(n<=256,'GSUB_SUBTABLES')
            for j in range(n):
                sub = off+self.u16(d,off+6+2*j)
                actualtype = typ
                if typ==7:
                    need(self.u16(d,sub)==1 and sub+8<=len(d),'GSUB_EXTENSION')
                    actualtype = self.u16(d,sub+2)
                    sub += struct.unpack_from('>I',d,sub+4)[0]
                if actualtype!=4:
                    continue
                need(self.u16(d,sub)==1,'GSUB_LIGATURE_FORMAT')
                cov = coverage(sub+self.u16(d,sub+2))
                count = self.u16(d,sub+4)
                need(count==len(cov),'GSUB_LIGATURE_SETS')
                for k,first in enumerate(cov):
                    s = sub+self.u16(d,sub+6+2*k)
                    n = self.u16(d,s)
                    need(n<=256,'GSUB_LIGATURE_CAP')
                    for l in range(n):
                        at = s+self.u16(d,s+2+2*l)
                        gid,ncomp = self.u16(d,at),self.u16(d,at+2)
                        need(1<ncomp<=16 and 0<gid<self.count,'GSUB_LIGATURE_COMPONENTS')
                        key = (first,)+tuple(self.u16(d,at+4+2*t) for t in range(ncomp-1))
                        need(key not in result or result[key]==gid,'GSUB_LIGATURE_CONFLICT')
                        result[key] = gid
        return result


def source_font(profile,roles):
    manifestbytes = read(RESOURCES/'manifest.json')
    need(sha(manifestbytes)==RESOURCE_SHA,'RESOURCE_MANIFEST_HASH')
    m = loads(manifestbytes)
    entry = m['fonts'][profile['key']]
    need(m['maximumSelectedFontBytes']==FONT_CAP and m['allQ2Accepted'] is False,'UNCHANGED_FONT_CAP')
    need(m['scriptSHA256']==sha(read(ROOT/'Tests/Tools/prepare-t038-qa-font-resources.py')),'PREPARATION_SCRIPT_PIN')
    name = 'LDUPdfQA'+('Ligature' if profile['key']=='ligature' else 'CJK')+'-Regular'
    need(entry['file']==name+'.ttf' and entry['postScriptName']==name,'EXPLICIT_FONT_RESOURCE_NAME')
    data = read(RESOURCES/entry['file'],FONT_CAP)
    need(len(data)==entry['byteCount'] and sha(data)==entry['sha256'] and entry['QAOnly'] and not entry['productionPackaged'],'SOURCE_FONT_BYTES')
    licensebytes = read(RESOURCES/entry['licenseFile'],8192)
    need(sha(licensebytes)==entry['licenseSHA256'] and b'SIL OPEN FONT LICENSE' in licensebytes,'OFL_BYTES')
    prefix = profile['caseID']
    need(read(roles[prefix+'-selected-font'],FONT_CAP)==data and read(roles[prefix+'-font-manifest'])==manifestbytes and
         read(roles[prefix+'-font-OFL'])==licensebytes,'NATIVE_SELECTED_RESOURCE_ATTACHMENTS')
    sfnt = SFNT(data)
    need(sfnt.count==entry['numGlyphs'] and set(sfnt.tables)==set(entry['tableTags']) and 0x1F600 not in sfnt.cmap,'SFNT_MANIFEST_COVERAGE')
    for cp,gid in entry['cmap'].items():
        need(sfnt.cmap.get(int(cp))==gid and gid>0,'MANIFEST_ACTUAL_CMAP')
    gids = [sfnt.cmap.get(ord(c),0) for c in profile['paint']]
    need(gids==profile['gids'] and ''.join(profile['clusters'])==profile['text'],'SOURCE_LITERAL_GLYPH_PLAN')
    if profile['key']=='ligature':
        liga = sfnt.ligatures()
        for s,g in [('ffi',119),('fl',122),('fi',121)]:
            need(liga.get(tuple(sfnt.cmap[ord(c)] for c in s))==g,'ACTUAL_SOURCE_GSUB_LIGA')
    advances = [sfnt.advance(g)*18/sfnt.units for g in gids]
    positions,cursor = [],0.0
    for advance in advances:
        positions.append(cursor)
        cursor += advance
    # This characterization predates candidates. It is not the sole layout
    # expectation and not a different shaping engine from production.
    ct = load(roles[prefix+'-independent-CoreText-shape'])
    need(ct['glyphs']==gids and ct['clusters']==profile['clusters'] and ct['fontName']==name,'SOURCE_CT_CHARACTERIZATION')
    need(len(ct['x'])==len(gids) and all(abs(a-b)<0.000001 for a,b in zip(ct['x'],positions)) and
         all(abs(y)<0.000001 for y in ct['y']),'SOURCE_HMTX_NO_PAIR_ADJUSTMENT')
    return dict(data=data,sfnt=sfnt,name=name,entry=entry,advances=advances,positions=positions,
                license=licensebytes,manifest=manifestbytes)


def deref(value):
    from pypdf.generic import IndirectObject
    return value.get_object() if isinstance(value,IndirectObject) else value


def raw(obj,key):
    obj = deref(obj)
    return obj.raw_get(key) if hasattr(obj,'raw_get') else obj[key]


def refkey(value):
    from pypdf.generic import IndirectObject
    need(isinstance(value,IndirectObject),'INDIRECT_ROLE_REQUIRED')
    return value.idnum,value.generation


def reader(path):
    from pypdf import PdfReader
    data = read(path)
    need(data.startswith(b'%PDF-1.') and data.rstrip().endswith(b'%%EOF') and data.count(b'%%EOF')==1,
         'SINGLE_PDF_REVISION')
    need(b'/ObjStm' not in data and b'/XRef' not in data,'CLASSIC_XREF_ONLY')
    with warnings.catch_warnings():
        warnings.simplefilter('error')
        pdf = PdfReader(io.BytesIO(data),strict=True)
    need(not pdf.is_encrypted and '/Encrypt' not in pdf.trailer and '/Prev' not in pdf.trailer and
         not pdf.xref_objStm and 0<int(pdf.trailer['/Size'])<=128,'FINITE_UNENCRYPTED_PDF')
    need(sum(len(v) for v in pdf.xref.values())<=128,'XREF_OBJECT_CAP')
    return pdf


def ownership(pdf,parents=True):
    """Inspect raw page tree before pdf.pages can flatten/repair inheritance."""
    from pypdf.generic import IndirectObject,DictionaryObject,ArrayObject
    root = raw(deref(raw(pdf.trailer,'/Root')),'/Pages')
    seen,physical,nodes,leaves = set(),set(),[],[]
    def walk(ref,parent,depth):
        need(depth<=8 and len(nodes)<128 and isinstance(ref,IndirectObject) and ref.pdf is pdf,'PAGE_TREE_BOUND')
        key = refkey(ref)
        obj = deref(ref)
        need(key not in seen and id(obj) not in physical and isinstance(obj,DictionaryObject),'PAGE_TREE_DUPLICATE_OR_CYCLE')
        seen.add(key)
        physical.add(id(obj))
        typ = obj.get('/Type')
        need(typ in ('/Pages','/Page'),'PAGE_TREE_TYPE')
        if parent is None:
            need(typ=='/Pages' and '/Parent' not in obj,'PAGE_TREE_ROOT')
        elif parents:
            need('/Parent' in obj,'PAGE_OWNERSHIP_MISSING_PARENT')
            p = raw(obj,'/Parent')
            need(isinstance(p,IndirectObject) and p.pdf is pdf and refkey(p)==refkey(parent),
                 'PAGE_OWNERSHIP_PARENT_IDENTITY')
        nodes.append((ref,obj))
        if typ=='/Pages':
            kids = deref(raw(obj,'/Kids'))
            need(isinstance(kids,ArrayObject) and 0<len(kids)<=2,'PAGE_KIDS_CAP')
            before = len(leaves)
            for kid in kids:
                walk(kid,ref,depth+1)
            need(int(obj['/Count'])==len(leaves)-before,'PAGE_DESCENDANT_COUNT')
        else:
            need('/Kids' not in obj and '/Count' not in obj and all(k in obj for k in ('/MediaBox','/Resources','/Contents')),'PHYSICAL_PAGE_FIELDS')
            leaves.append((ref,obj))
    walk(root,None,0)
    need(len(leaves)==2,'EXACT_TWO_PHYSICAL_PAGES')
    return dict(nodes=nodes,leaves=leaves)


class RetainedGraph:
    """Global bijection over original reachable roles, with exact stored bytes.

    Page-tree cuts follow proven immediate-parent ownership; only selected page
    content and its font-resource container are compared by the typed edit rule.
    No metadata/null/unknown-key exception and no value-equal alias collapse.
    """
    def __init__(self,a,b):
        self.a,self.b = a,b
        self.ta,self.tb = ownership(a),ownership(b)
        need([x.get('/Type') for _,x in self.ta['nodes']]==[x.get('/Type') for _,x in self.tb['nodes']], 'PAGE_TREE_TOPOLOGY')
        self.forward,self.backward,self.visited = {},{},set()
        self.tree = set()
        self.count,self.payload,self.streams = 0,0,[]
        for (x,_),(y,_) in zip(self.ta['nodes'],self.tb['nodes']):
            self.bind(x,y,'page-tree')
            self.tree.add(refkey(x))

    def bind(self,a,b,path):
        x,y = refkey(a),refkey(b)
        need(a.pdf is self.a and b.pdf is self.b,'FOREIGN_REFERENCE:'+path)
        need(self.forward.get(x,y)==y and self.backward.get(y,x)==x,'GLOBAL_ALIAS:'+path)
        self.forward[x],self.backward[y] = y,x

    def compare(self,a,b,path='root',depth=0):
        from pypdf.generic import (IndirectObject,StreamObject,DictionaryObject,ArrayObject,
            NullObject,NameObject,TextStringObject,ByteStringObject,BooleanObject)
        self.count += 1
        need(self.count<=12000 and depth<=24,'GRAPH_EXPANSION_CAP')
        if isinstance(a,IndirectObject) or isinstance(b,IndirectObject):
            need(isinstance(a,IndirectObject) and isinstance(b,IndirectObject),'REFERENCE_CLASS:'+path)
            self.bind(a,b,path)
            x = refkey(a)
            if x in self.tree or x in self.visited:
                return
            self.visited.add(x)
            self.compare(deref(a),deref(b),path,depth+1)
        elif isinstance(a,StreamObject) or isinstance(b,StreamObject):
            need(isinstance(a,StreamObject) and isinstance(b,StreamObject),'STREAM_CLASS:'+path)
            need(isinstance(a._data,bytes) and isinstance(b._data,bytes),'STORED_STREAM_BYTES')
            need(a._data==b._data,'STORED_ENCODED_BYTES:'+path)
            da,db = a.get_data(),b.get_data()
            need(len(da)<=CAP and len(db)<=CAP and da==db,'DECODED_BYTES:'+path)
            self.payload += len(da)+len(db)+len(a._data)+len(b._data)
            need(self.payload<=16*CAP,'GRAPH_STREAM_TOTAL_CAP')
            # /Length is serialization transport; every actual Filter and
            # DecodeParms key/value (including explicit null) stays strict.
            self.compare({k:raw(a,k) for k in a if k!='/Length'},
                         {k:raw(b,k) for k in b if k!='/Length'},path+'/dictionary',depth+1)
            self.streams.append(dict(role=path,storedSHA256=sha(a._data),decodedSHA256=sha(da),bytes=len(a._data)))
        elif isinstance(a,(DictionaryObject,dict)) or isinstance(b,(DictionaryObject,dict)):
            need(isinstance(a,(DictionaryObject,dict)) and isinstance(b,(DictionaryObject,dict)) and set(a)==set(b) and len(a)<=128,
                 'DICTIONARY_KEYS:'+path)
            for k in sorted(a,key=str):
                self.compare(raw(a,k),raw(b,k),path+'/'+str(k),depth+1)
        elif isinstance(a,(ArrayObject,list,tuple)) or isinstance(b,(ArrayObject,list,tuple)):
            need(isinstance(a,(ArrayObject,list,tuple)) and isinstance(b,(ArrayObject,list,tuple)) and len(a)==len(b)<=4096,'ARRAY_SHAPE:'+path)
            for i,(x,y) in enumerate(zip(a,b)):
                self.compare(x,y,path+'/'+str(i),depth+1)
        elif isinstance(a,(TextStringObject,ByteStringObject)):
            need(isinstance(b,(TextStringObject,ByteStringObject)) and a.original_bytes==b.original_bytes,'STRING_BYTES:'+path)
        elif isinstance(a,NameObject):
            need(isinstance(b,NameObject) and a==b,'NAME:'+path)
        elif isinstance(a,NullObject):
            need(isinstance(b,NullObject),'NULL:'+path)
        elif isinstance(a,BooleanObject):
            need(isinstance(b,BooleanObject) and a.value==b.value,'BOOL:'+path)
        elif isinstance(a,(int,float)):
            need(isinstance(b,(int,float)) and math.isfinite(float(a)) and math.isfinite(float(b)) and a==b,'NUMBER:'+path)
        else:
            raise Refused('UNSUPPORTED_GRAPH_SCALAR:'+path)


def operations(pdf,page):
    from pypdf.generic import ContentStream
    tree = ownership(pdf)
    obj = tree['leaves'][page][1]
    content = ContentStream(raw(obj,'/Contents'),pdf)
    need(len(content.operations)<=4096,'CONTENT_OPERATION_CAP')
    return content.operations


def stream_bytes(pdf,page):
    from pypdf.generic import ContentStream
    obj = ownership(pdf)['leaves'][page][1]
    data = ContentStream(raw(obj,'/Contents'),pdf).get_data()
    need(len(data)<=CAP,'PAGE_STREAM_CAP')
    return data


def source_check(path,variant):
    """Whole original bytes and exact raw literal object profile, before candidate."""
    data = read(path)
    need(data.isascii(),'LITERAL_SOURCE_ASCII')
    objects = {}
    for match in re.finditer(rb'(?m)^(\d+) 0 obj\n(.*?)\nendobj\n',data,re.S):
        number = int(match[1])
        need(number not in objects,'SOURCE_DUPLICATE_OBJECT')
        objects[number] = match[2]
    need(set(objects)==set(range(1,17)),'SOURCE_SIXTEEN_OBJECTS')
    name = b'ABCDEF+Helvetica' if variant=='subset' else b'Helvetica'
    need(objects[5]==b'<< /Type /Font /Subtype /Type1 /BaseFont /'+name+b' >>','RAW_SOURCE_FONT_NAME')
    literals = {
        1:b'<< /Type /Catalog /Pages 2 0 R /AcroForm 13 0 R >>',
        2:b'<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>',
        3:b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources 7 0 R /Contents 8 0 R /Annots [10 0 R 14 0 R] >>',
        4:b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources 7 0 R /Contents 9 0 R >>',
        6:b'<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>',
        7:b'<< /Font << /F1 5 0 R /Unused 6 0 R >> /XObject << /Im1 11 0 R >> >>',
        10:b'<< /Type /Annot /Subtype /Text /Rect [400 100 420 120] /Contents (ANNOT_T033) /F 4 /AP << /N 16 0 R >> >>',
        12:b'<< /Title (T033 metadata canary) >>',
        13:b'<< /Fields [14 0 R] /NeedAppearances false /DR << /Font << /F1 5 0 R >> >> /DA (/F1 14 Tf 0 g) >>',
        14:b'<< /Type /Annot /Subtype /Widget /FT /Tx /T (T033Field) /V (FORM_T033) /Rect [400 200 550 230] /P 3 0 R /F 4 /AP << /N 15 0 R >> /DA (/F1 14 Tf 0 g) >>',
    }
    need(all(objects[n]==value for n,value in literals.items()),'COMPLETE_LITERAL_SOURCE_RETAINED_OBJECTS')
    selected = b'BT /F1 18 Tf 1 0 0 1 72 700 Tm (OLD_T033) Tj ET\n'
    if variant=='rotated':
        selected = selected.replace(b'1 0 0 1 72 700',b'0 1 -1 0 90 700')
    if variant=='clipped':
        selected = b'q 72 690 200 40 re W n\n'+selected+b'Q\n'
    wanted = selected+b'BT /F1 18 Tf 1 0 0 1 72 740 Tm (KEEP_T033) Tj ET\nq 50 0 0 50 100 100 cm /Im1 Do Q\n0 0 1 rg 200 100 50 50 re f\n'
    def declared(number):
        obj = objects[number]
        match = re.search(rb'/Length\s+(\d+)\s*>>\nstream\n',obj)
        need(match is not None,'SOURCE_DECLARED_LENGTH')
        length = int(match[1])
        start = match.end()
        payload = obj[start:start+length]
        need(obj[start+length:] in (b'endstream',b'\nendstream'),'STREAM_DELIMITER_OUTSIDE_LENGTH')
        return payload
    need(declared(8)==wanted and declared(11)==b'FF0000>','SOURCE_LITERAL_CONTENT_AND_SEVEN_IMAGE_BYTES')
    need(declared(9)==b'BT /F1 18 Tf 1 0 0 1 72 700 Tm (PAGE2_T033) Tj ET\nq 50 0 0 50 100 100 cm /Im1 Do Q\n' and
         declared(15)==b'BT /F1 14 Tf 4 10 Td (FORM_T033) Tj ET\n' and
         declared(16)==b'1 1 0 rg 0 0 20 20 re f\n','SOURCE_LITERAL_ALL_SURVIVOR_STREAMS')
    headers = {
        11:b'<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode /Length 7 >>',
        15:b'<< /Type /XObject /Subtype /Form /BBox [0 0 150 30] /Resources << /Font << /F1 5 0 R >> >> /Length 39 >>',
        16:b'<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Resources << >> /Length 24 >>',
    }
    need(all(objects[n].split(b'\nstream\n')[0]==value for n,value in headers.items()),'SOURCE_LITERAL_STREAM_ROLE_DICTIONARIES')
    pdf = reader(path)
    tree = ownership(pdf)
    root = deref(raw(pdf.trailer,'/Root'))
    p0,p1 = [p for _,p in tree['leaves']]
    need([float(x) for x in p0['/MediaBox']]==[0,0,612,792] and
         [float(x) for x in p1['/MediaBox']]==[0,0,612,792],'SOURCE_GEOMETRY')
    need('/ID' not in pdf.trailer and set(pdf.trailer)=={'/Size','/Root','/Info'} and
         str(pdf.trailer['/Info']['/Title'])=='T033 metadata canary','SOURCE_ROOT_INFO')
    need(refkey(raw(p0,'/Resources'))==refkey(raw(p1,'/Resources')),'SOURCE_RESOURCE_ALIAS')
    form = deref(raw(root,'/AcroForm'))
    widget = p0['/Annots'][1]
    need(refkey(form['/Fields'][0])==refkey(widget) and refkey(raw(deref(widget),'/P'))==refkey(tree['leaves'][0][0]),'SOURCE_FIELD_WIDGET_ROLE')
    need(p0['/Resources']['/XObject']['/Im1']._data==b'FF0000>','SOURCE_LENGTH_PARSED_EXACT')
    return pdf,dict(sha256=sha(data),bytes=len(data),sourceVariant=variant,objects=16,pages=2,rawBaseFont=name.decode())


def retained_graph(source,pdf,profile):
    graph = RetainedGraph(source,pdf)
    graph.compare({k:raw(source.trailer,k) for k in source.trailer if k not in ('/Size','/Root')},
                  {k:raw(pdf.trailer,k) for k in pdf.trailer if k not in ('/Size','/Root')},'trailer')
    graph.compare(raw(source.trailer,'/Root'),raw(pdf.trailer,'/Root'),'catalog')
    # Catalog is not a tree node: comparison above visits AcroForm before pages,
    # giving /Fields, Widget /P and AP an actual global identity binding.
    for i,((_,a),(_,b)) in enumerate(zip(graph.ta['nodes'],graph.tb['nodes'])):
        selected = a.get('/Type')=='/Page' and a is graph.ta['leaves'][0][1]
        excluded = {'/Resources','/Contents'} if selected else set()
        graph.compare({k:raw(a,k) for k in a if k not in excluded},
                      {k:raw(b,k) for k in b if k not in excluded},'page-tree/'+str(i))
    a,b = [t['leaves'][0][1] for t in (graph.ta,graph.tb)]
    ra,rb = deref(raw(a,'/Resources')),deref(raw(b,'/Resources'))
    need(set(ra)==set(rb),'SELECTED_RESOURCE_CATEGORIES')
    fa,fb = deref(raw(ra,'/Font')),deref(raw(rb,'/Font'))
    added = set(fb)-set(fa)
    need(set(fa)<=set(fb) and len(added)==1,'EXACT_ONE_SELECTED_FONT_ADDITION')
    for k in ra:
        if k=='/Font':
            graph.compare({n:raw(fa,n) for n in fa},{n:raw(fb,n) for n in fa},'selected/original-fonts')
        else:
            graph.compare(raw(ra,k),raw(rb,k),'selected/'+str(k))
    # Selected content is allowed to change; survivors are operation-bound.
    oldpaint,newpaint = paint_check(source),paint_check(pdf)
    need(len(oldpaint['shows'])==2 and len(newpaint['shows'])==(2 if profile['change'] else 3),'SELECTED_SHOW_BLOCK_COUNT')
    retained = oldpaint['shows'][1:] if profile['change'] else oldpaint['shows']
    need(newpaint['shows'][:-1]==retained and newpaint['paints']==oldpaint['paints'],'UNSELECTED_CONTENT_OPERATIONS')
    # Exact source stream bytes are always compared through their owning graph
    # roles (page2/AP/image); never global candidate byte substring membership.
    return dict(mappedReferences=len(graph.forward),streams=graph.streams,selectedNewFontAlias=str(next(iter(added))),
                physicalPages=2,immediateParentIdentities=True,strictUnknownKeys=True)


def text_blocks(ops):
    blocks,other,current = [],[],None
    for args,op in ops:
        if op==b'BT':
            need(current is None,'NESTED_BT')
            current = [(args,op)]
        elif current is not None:
            current.append((args,op))
            if op==b'ET':
                blocks.append(current)
                current = None
        else:
            other.append((args,op))
    need(current is None,'UNCLOSED_BT')
    return blocks,other


def selected(pdf):
    """Bind the new font to actual last text show's Tf, never a name search."""
    blocks,_ = text_blocks(operations(pdf,0))
    need(blocks,'TEXT_BLOCK_REQUIRED')
    tf = [a for a,o in blocks[-1] if o==b'Tf']
    need(len(tf)==1 and len(tf[0])==2,'ONE_SELECTED_TF')
    alias = str(tf[0][0])
    page = ownership(pdf)['leaves'][0][1]
    fonts = page['/Resources']['/Font']
    need(alias in fonts and alias not in ('/F1','/Unused'),'NEW_SELECTED_FONT_USE')
    fontref = raw(fonts,alias)
    font = deref(fontref)
    need(font.get('/Subtype')=='/Type0' and font.get('/Encoding')=='/Identity-H','SELECTED_TYPE0_IDENTITY_H')
    descendants = font['/DescendantFonts']
    need(len(descendants)==1,'SINGLE_CID_DESCENDANT')
    cid = deref(descendants[0])
    need(cid.get('/Subtype')=='/CIDFontType2','CIDFONT_TYPE2')
    descriptor = cid['/FontDescriptor']
    return dict(alias=alias,font=font,fontref=fontref,cid=cid,descriptor=descriptor,
                program=descriptor['/FontFile2'],map=cid['/CIDToGIDMap'],unicode=font['/ToUnicode'],block=blocks[-1])


def font_check(pdf,font):
    s = selected(pdf)
    need(s['font'].get('/Type')==s['cid'].get('/Type')=='/Font' and
         s['descriptor'].get('/Type')=='/FontDescriptor','SELECTED_FONT_OBJECT_TYPES')
    need(set(s['font'])=={'/Type','/Subtype','/BaseFont','/Encoding','/DescendantFonts','/ToUnicode'},'TYPE0_CLOSED_KEYS')
    need(set(s['cid']) in ({'/Type','/Subtype','/BaseFont','/CIDSystemInfo','/CIDToGIDMap','/FontDescriptor','/W'},
                           {'/Type','/Subtype','/BaseFont','/CIDSystemInfo','/CIDToGIDMap','/FontDescriptor','/W','/DW'}),'CID_CLOSED_KEYS')
    for obj,key in [(s['font'],'/BaseFont'),(s['cid'],'/BaseFont'),(s['descriptor'],'/FontName')]:
        need(str(obj[key])=='/'+font['name'],'EXACT_SELECTED_FONT_NAME')
    info = s['cid']['/CIDSystemInfo']
    need(set(info)=={'/Registry','/Ordering','/Supplement'} and str(info['/Registry'])=='Adobe' and
         str(info['/Ordering'])=='Identity' and int(info['/Supplement'])==0,'CID_SYSTEM_INFO')
    program = s['program'].get_data()
    need(len(program)<=FONT_CAP,'EMBEDDED_FONT_CAP')
    # Parse even on the hmtx adversary. A valid changed program must fail the
    # exact selected resource predicate, not be counted as parser unavailable.
    parsed = SFNT(program)
    need(program==font['data'],'EXACT_SELECTED_FULL_FONTFILE2')
    for role,stream in [('program',s['program']),('map',s['map']),('unicode',s['unicode'])]:
        allowed = {'/Length','/Filter'} | ({'/Length1'} if role=='program' else set())
        need(set(stream)<=allowed,'SELECTED_FONT_STREAM_UNKNOWN_KEYS:'+role)
        need('/Filter' not in stream or str(stream['/Filter'])=='/FlateDecode','SELECTED_FONT_TRANSPORT_FILTER:'+role)
        if '/Length1' in stream:
            need(int(stream['/Length1'])==len(font['data']),'FULL_FONT_LENGTH1')
    sfnt = font['sfnt']
    d = s['descriptor']
    need(set(d)=={'/Type','/FontName','/Flags','/FontBBox','/ItalicAngle','/Ascent','/Descent','/CapHeight','/StemV','/FontFile2'},'DESCRIPTOR_CLOSED_KEYS')
    signed = lambda table,at: struct.unpack_from('>h',sfnt.tables[table],at)[0]
    scale = 1000/sfnt.units
    bbox = [signed('head',at)*scale for at in (36,38,40,42)]
    need(all(abs(float(a)-b)<0.000001 for a,b in zip(d['/FontBBox'],bbox)) and len(d['/FontBBox'])==4,'SOURCE_FONT_BBOX')
    need(int(d['/Flags'])==32 and float(d['/ItalicAngle'])==0 and float(d['/StemV'])==70,'DESCRIPTOR_STYLE')
    # PDFium's NormalizeFontMetric adds upem/2 then truncates toward zero,
    # including for negative metrics. Check that exact source-derived projection,
    # not an arbitrary +/-1 allowance. Its font loader sets CapHeight=Ascent.
    def descriptor_metric(value):
        numerator = value*1000 + parsed.units//2
        return numerator//parsed.units if numerator>=0 else -((-numerator)//parsed.units)
    need(float(d['/Ascent'])==descriptor_metric(signed('hhea',4)) and
         float(d['/Descent'])==descriptor_metric(signed('hhea',6)) and
         float(d['/CapHeight'])==float(d['/Ascent']),'SOURCE_FONT_VERTICAL_METRICS')
    need(float(s['cid'].get('/DW',1000))==1000,'CID_DEFAULT_WIDTH')
    return dict(programSHA256=sha(program),fontName=font['name'],sfntGlyphs=parsed.count,
                selectedAlias=s['alias'],embedding='exact full selected source sfnt')


def width_map(cid):
    from pypdf.generic import ArrayObject
    w = cid['/W']
    need(isinstance(w,ArrayObject) and len(w)<=4096,'CID_WIDTH_ARRAY')
    out,i = {},0
    def add(code,value):
        need(0<=code<=GLYPH_CAP and code not in out and math.isfinite(float(value)),'CID_WIDTH_ENTRY')
        out[code] = float(value)
    while i<len(w):
        first = int(w[i])
        need(i+1<len(w),'CID_WIDTH_FORM')
        if isinstance(w[i+1],ArrayObject):
            need(len(w[i+1])<=GLYPH_CAP,'CID_WIDTH_LIST')
            for j,v in enumerate(w[i+1]):
                add(first+j,v)
            i += 2
        else:
            need(i+2<len(w),'CID_WIDTH_RANGE')
            last = int(w[i+1])
            need(first<=last<=GLYPH_CAP,'CID_WIDTH_RANGE_CAP')
            for code in range(first,last+1):
                add(code,w[i+2])
            i += 3
    return out


def show_plan(pdf):
    from pypdf.generic import TextStringObject,ByteStringObject,ArrayObject
    s = selected(pdf)
    widths = width_map(s['cid'])
    mapdata = s['map'].get_data()
    need(4<=len(mapdata)<=2*(GLYPH_CAP+1) and len(mapdata)%2==0,'CID_TO_GID_MAP_CAP')
    cids,gids,positions,usedwidths = [],[],[],[]
    cursor,size = 0.0,None
    for args,op in s['block']:
        if op==b'Tf':
            size = float(args[1])
        elif op in (b'TJ',b'Tj'):
            need(size is not None and len(args)==1,'SHOW_ARGUMENTS')
            parts = args[0] if op==b'TJ' else [args[0]]
            need(len(parts)<=2*GLYPH_CAP,'TJ_PART_CAP')
            for part in parts:
                if isinstance(part,(TextStringObject,ByteStringObject)):
                    payload = part.original_bytes
                    need(payload and len(payload)%2==0,'CID_STRING_EVEN')
                    for at in range(0,len(payload),2):
                        code = int.from_bytes(payload[at:at+2],'big')
                        need(0<code<=GLYPH_CAP and code*2+2<=len(mapdata),'ADMITTED_NONZERO_CID')
                        gid = int.from_bytes(mapdata[code*2:code*2+2],'big')
                        width = widths.get(code,float(s['cid'].get('/DW',1000)))
                        cids.append(code)
                        gids.append(gid)
                        positions.append(cursor)
                        usedwidths.append(width)
                        cursor += width*size/1000
                else:
                    need(isinstance(part,(int,float)) and math.isfinite(float(part)),'FINITE_TJ_NUMBER')
                    cursor -= float(part)*size/1000
    need(0<len(cids)<=GLYPH_CAP,'GLYPH_COUNT_CAP')
    return dict(cids=cids,gids=gids,positions=positions,widths=usedwidths,map=mapdata)


def glyph_check(pdf,profile,font):
    plan = show_plan(pdf)
    n = len(profile['gids'])
    need(plan['cids']==list(range(1,n+1)) and plan['gids']==profile['gids'],'SOURCE_GLYPH_IDS_AND_ORDER')
    need(plan['map']==b'\0\0'+b''.join(g.to_bytes(2,'big') for g in profile['gids']),'SOURCE_COMPLETE_CID_MAP')
    need(len(plan['positions'])==len(font['positions']) and
         all(abs(a-b)<0.000001 for a,b in zip(plan['positions'],font['positions'])),'SOURCE_HMTX_GLYPH_POSITIONS')
    widths = [font['sfnt'].advance(g)*1000/font['sfnt'].units for g in profile['gids']]
    need(all(abs(a-b)<0.000001 for a,b in zip(plan['widths'],widths)),'SOURCE_HMTX_PDF_W_WIDTHS')
    allwidths = width_map(selected(pdf)['cid'])
    need(set(allwidths)==set(range(n+1)),'EXACT_WIDTH_CID_DOMAIN')
    zero = font['sfnt'].u16(font['sfnt'].tables['hmtx'],0)*1000/font['sfnt'].units
    need(abs(allwidths[0]-zero)<0.000001,'CID_ZERO_DEFAULT_METRIC')
    return {k:v for k,v in plan.items() if k!='map'}


def unicode_map(pdf):
    data = selected(pdf)['unicode'].get_data()
    need(len(data)<=65536 and b'beginbfrange' not in data,'BOUNDED_BFCHAR_PROFILE')
    result = {}
    groups = re.findall(rb'(\d+)\s+beginbfchar\s+(.*?)\s+endbfchar',data,re.S)
    need(groups,'BFCHAR_REQUIRED')
    skeleton = re.sub(rb'\d+\s+beginbfchar\s+.*?\s+endbfchar',b'',data,flags=re.S)
    skeleton = re.sub(rb'\s+',b' ',skeleton).strip()
    need(skeleton==b'/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> def /CMapName /T033Unicode def /CMapType 2 def 1 begincodespacerange <0000> <FFFF> endcodespacerange endcmap CMapName currentdict /CMap defineresource pop end end',
         'CLOSED_UNICODE_CMAP_METADATA_AND_CODESPACE')
    for count,body in groups:
        need(re.fullmatch(rb'(?:<[0-9a-fA-F]{4}>\s*<[0-9a-fA-F]+>\s*)+',body.strip()) is not None,
             'BFCHAR_BODY_CLOSED_TOKENS')
        rows = re.findall(rb'<([0-9a-fA-F]{4})>\s*<([0-9a-fA-F]+)>',body)
        need(len(rows)==int(count) and len(rows)<=100,'BFCHAR_DECLARED_COUNT')
        for a,b in rows:
            code = int(a,16)
            need(code not in result and 0<code<=GLYPH_CAP and len(b)%4==0 and 0<len(b)<=64,'BFCHAR_ENTRY')
            result[code] = bytes.fromhex(b.decode()).decode('utf-16-be','strict')
    need(len(result)<=GLYPH_CAP,'BFCHAR_TOTAL_CAP')
    return result


def unicode_check(pdf,profile):
    actual = unicode_map(pdf)
    expected = {i+1:s for i,s in enumerate(profile['clusters'])}
    need(actual==expected,'SOURCE_CID_LOGICAL_CLUSTER_MAPPING')
    need(''.join(actual[c] for c in show_plan(pdf)['cids'])==profile['text'],'LOGICAL_GLYPH_CLUSTER_TEXT')
    return dict(mapping=actual,logicalText=profile['text'])


def actualtext_check(pdf):
    for args,op in operations(pdf,0):
        if op==b'BDC':
            need(len(args)==2,'BDC_ARITY')
            props = deref(args[1])
            need(not isinstance(props,dict) or '/ActualText' not in props,'UNEXPECTED_ACTUALTEXT')
        need(op not in (b'BMC',b'BDC',b'EMC'),'UNDECLARED_MARKED_CONTENT_IN_LITERAL_PROFILE')
    return dict(actualText=None,expected='absent in all three actual selected-font profiles')


def paint_check(pdf,profile=None):
    """Evaluate complete page text state, including invisible/white extra text."""
    state = dict(rgb=(0,0,0),ctm=(1,0,0,1,0,0),mode=0,size=None,font=None,tc=0,tw=0,tz=100,ts=0)
    stack,shows,paints,path = [],[],[],[]
    matrix = None
    inside = False
    for args,op in operations(pdf,0):
        if op==b'q':
            stack.append(copy.deepcopy(state))
        elif op==b'Q':
            need(stack,'GRAPHICS_STACK_UNDERFLOW')
            state = stack.pop()
        elif op==b'rg':
            state['rgb'] = tuple(float(v) for v in args)
        elif op==b'g':
            state['rgb'] = (float(args[0]),)*3
        elif op==b'cm':
            a,b,c,d,e,f = state['ctm']
            x,y,z,w,u,v = map(float,args)
            state['ctm'] = (a*x+c*y,b*x+d*y,a*z+c*w,b*z+d*w,a*u+c*v+e,b*u+d*v+f)
        elif op==b'BT':
            need(not inside,'NESTED_TEXT_OBJECT')
            inside,matrix = True,(1,0,0,1,0,0)
        elif op==b'ET':
            need(inside,'ET_OUTSIDE_TEXT')
            inside = False
        elif op==b'Tf':
            state['font'],state['size'] = str(args[0]),float(args[1])
        elif op==b'Tm':
            matrix = tuple(float(v) for v in args)
        elif op in (b'Td',b'TD'):
            need(matrix is not None,'TD_BEFORE_BT')
            a,b,c,d,e,f = matrix
            x,y = map(float,args)
            matrix = (a,b,c,d,e+a*x+c*y,f+b*x+d*y)
        elif op in (b'Tr',b'Tc',b'Tw',b'Tz',b'Ts'):
            state[{b'Tr':'mode',b'Tc':'tc',b'Tw':'tw',b'Tz':'tz',b'Ts':'ts'}[op]] = float(args[0])
        elif op in (b'TJ',b'Tj'):
            need(inside,'SHOW_OUTSIDE_BT')
            a,b,c,d,e,f = state['ctm']
            x,y,z,w,u,v = matrix
            effective = (a*x+c*y,b*x+d*y,a*z+c*w,b*z+d*w,a*u+c*v+e,b*u+d*v+f)
            parts = args[0] if op==b'TJ' else args
            payload = []
            for part in parts:
                if hasattr(part,'original_bytes'):
                    value = part.original_bytes.hex()
                    if payload and isinstance(payload[-1],str):
                        payload[-1] += value
                    else:
                        payload.append(value)
                elif float(part)!=0:
                    payload.append(float(part))
            normalizedstate = {k:v for k,v in state.items() if k!='ctm'}
            shows.append(dict(state=normalizedstate,matrix=effective,payload=payload))
        elif op==b're':
            path.append(dict(operator='re',args=list(map(float,args)),ctm=state['ctm']))
        elif op==b'f':
            paints.append(dict(path=path,rgb=state['rgb'],operator='f'))
            path = []
        elif op==b'Do':
            paints.append(dict(operator='Do',resource=str(args[0]),ctm=state['ctm']))
        elif op in (b'gs',b'k',b'T*',b"'",b'"',b'W',b'W*'):
            raise Refused('OUT_OF_PROFILE_TEXT_GRAPHICS_STATE:'+op.decode())
        else:
            need(op in (b'RG',b'G',b'w',b'J',b'j',b'd',b'M',b'TL',b'n',b'BMC',b'BDC',b'EMC'), 'UNKNOWN_PAINT_OPERATOR:'+op.decode())
    need(not inside and not stack,'BALANCED_GRAPHICS_AND_TEXT')
    if profile is None:
        return dict(shows=shows,paints=paints)
    need(len(shows)==(2 if profile['change'] else 3),'EXTRA_OR_MISSING_LOGICAL_SHOW')
    actual = shows[-1]
    st = actual['state']
    need(actual['matrix']==(1,0,0,1,72,profile['baseline']),'LITERAL_EFFECTIVE_BASELINE_AND_TRANSFORM')
    need(st['size']==18 and st['rgb']==(0,0,0) and st['mode']==0 and st['tc']==0 and st['tw']==0 and st['tz']==100 and st['ts']==0,'LITERAL_BLACK_18PT_VISIBLE_STATE')
    return dict(shows=shows,paints=paints,selectedVisible=True)


def clone(pdf):
    from pypdf import PdfWriter
    writer = PdfWriter()
    writer.clone_document_from_reader(pdf)
    return writer


def save_pdf(writer,path):
    buffer = io.BytesIO()
    writer.write(buffer)
    return put(path,buffer.getvalue())


def set_stream(stream,data):
    from pypdf.generic import NameObject
    # A QA constructor explicitly replaces transport encoding on this one
    # chosen stream. Normal retained streams are never globally normalized.
    stream._data = data
    for key in ('/Filter','/DecodeParms'):
        if key in stream:
            del stream[NameObject(key)]
    if hasattr(stream,'decoded_self'):
        stream.decoded_self = None


def set_content(writer,ops):
    from pypdf.generic import ContentStream,NameObject
    cs = ContentStream(None,writer)
    cs.operations = ops
    writer.pages[0][NameObject('/Contents')] = writer._add_object(cs)


def reference(sourcepath,profile,font,path):
    """Clone ACTUAL source; remove only actual selected OLD BT..ET for CHANGE.

    ReportLab draws only source literal paint codepoints. FB03/FB02/FB01 are
    paint-only ligature glyph aliases; logical expectations remain plain text.
    """
    from reportlab.pdfgen import canvas
    from reportlab.pdfbase import pdfmetrics
    from reportlab.pdfbase.ttfonts import TTFont
    from pypdf import PdfReader
    source,_ = source_check(sourcepath,profile.get('sourceVariant','subset' if profile['change'] else 'ordinary'))
    writer = clone(source)
    if profile['change']:
        ops = operations(source,0)
        blocks,_ = text_blocks(ops)
        wanted = blocks[0]
        matches = [i for i in range(len(ops)-len(wanted)+1) if ops[i:i+len(wanted)]==wanted]
        need(len(matches)==1,'SOURCE_ONLY_SELECTED_BT_ET_REMOVAL')
        i = matches[0]
        set_content(writer,ops[:i]+ops[i+len(wanted):])
    registration = 'T038QA_'+profile['key']
    if registration not in pdfmetrics.getRegisteredFontNames():
        pdfmetrics.registerFont(TTFont(registration,io.BytesIO(font['data']),validate=1))
    # Validate ReportLab's interpretation against source advances, per glyph,
    # before constructing any reference and before candidate inspection.
    for c,advance in zip(profile['paint'],font['advances']):
        need(abs(pdfmetrics.stringWidth(c,registration,18)-advance)<0.000001,'REFERENCE_SOURCE_HMTX_ADVANCE')
    buffer = io.BytesIO()
    c = canvas.Canvas(buffer,pagesize=(612,792),pageCompression=0,invariant=1)
    c.setFillColorRGB(0,0,0)
    c.setFont(registration,18)
    c.drawString(72,profile['baseline'],profile['paint'])
    c.showPage()
    c.save()
    overlay = PdfReader(io.BytesIO(buffer.getvalue()),strict=True)
    writer.pages[0].merge_page(overlay.pages[0],over=True,expand=False)
    save_pdf(writer,path)
    return path


def child_limits():
    resource.setrlimit(resource.RLIMIT_CPU,(30,30))
    resource.setrlimit(resource.RLIMIT_FSIZE,(32*1024*1024,32*1024*1024))
    resource.setrlimit(resource.RLIMIT_NOFILE,(128,128))
    # No RLIMIT_DATA/AS attempt: finite DATA rejected by this measured host.


def tool(name,args,lock,work):
    matches = [x['path'] for x in lock['executables'] if x['name']==name]
    need(len(matches)==1,'PINNED_CONSUMER_EXECUTABLE')
    with tempfile.TemporaryFile(dir=work) as out,tempfile.TemporaryFile(dir=work) as err:
        proc = subprocess.run([matches[0],*args],cwd=work,stdin=subprocess.DEVNULL,stdout=out,stderr=err,
            timeout=35,check=False,env=dict(PATH='/usr/bin:/bin',LC_ALL='C',LANG='C',TMPDIR=str(work)))
        need(proc.returncode==0 and out.tell()<=CAP and err.tell()<=CAP,'CONSUMER_EXIT_OR_OUTPUT_CAP:'+name)
        err.seek(0)
        need(not err.read(CAP+1),'CONSUMER_DIAGNOSTIC:'+name)
        out.seek(0)
        return out.read(CAP+1)


def render(path,work,label,lock):
    from PIL import Image
    out = {}
    for dpi in (72,144):
        prefix = work/(label+'-'+str(dpi))
        tool('pdftoppm',['-f','1','-l','2','-r',str(dpi),'-cropbox','-aa','yes','-aaVector','yes',
                        '-png',str(path),str(prefix)],lock,work)
        expected = {prefix.name+'-'+str(page)+'.png' for page in (1,2)}
        need({p.name for p in work.glob(prefix.name+'-*.png')}==expected,'EXACT_RENDER_PAGE_SET')
        for page in (1,2):
            p = safe(work/(prefix.name+'-'+str(page)+'.png'),EVIDENCE)
            os.chmod(p,0o600)
            data = read(p)
            with Image.open(io.BytesIO(data)) as im:
                need(im.format=='PNG' and im.mode=='RGB' and (im.width,im.height)==(612*dpi//72,792*dpi//72) and
                     im.width*im.height<=2000000,'LITERAL_FULL_CROPBOX_RGB_DIMENSIONS')
                im.load()
                pixels = im.tobytes()
            need(len(pixels)==612*792*(dpi//72)**2*3,'RGB_BYTE_COUNT')
            out[(dpi,page)] = dict(rgb=pixels,rgbSHA256=sha(pixels),pngSHA256=sha(data),
                                   path=str(p.relative_to(ROOT)),width=612*dpi//72,height=792*dpi//72)
    need(set(out)==set(VIEWS),'FOUR_FULL_RENDER_VIEWS')
    return out


def public_views(views):
    return [dict(view=str(d)+'-page'+str(p),**{k:v for k,v in views[(d,p)].items() if k!='rgb'}) for d,p in VIEWS]


def compare_rgb(referenceviews,actual,work,label):
    from PIL import Image
    rows = []
    for dpi,page in VIEWS:
        a,b = referenceviews[(dpi,page)],actual[(dpi,page)]
        need((a['width'],a['height'])==(b['width'],b['height']),'MATCHING_FULL_RGB_DIMENSIONS')
        diff = bytes(abs(x-y) for x,y in zip(a['rgb'],b['rgb']))
        count = sum(v!=0 for v in diff)
        row = dict(view=str(dpi)+'-page'+str(page),status='PASS' if count==0 else 'FAIL',
                   differingChannels=count,maximumDifference=max(diff),referenceRGB=a['rgbSHA256'],actualRGB=b['rgbSHA256'])
        if count:
            buffer = io.BytesIO()
            Image.frombytes('RGB',(a['width'],a['height']),diff).save(buffer,format='PNG')
            row['difference'] = put(work/(label+'-'+row['view']+'.png'),buffer.getvalue())
        rows.append(row)
    return rows


def extraction(pdf,path,profile,lock,work,consumer):
    if consumer=='pypdfText':
        texts = [p.extract_text(extraction_mode='plain') for p in pdf.pages]
    else:
        data = tool('pdftotext',['-f','1','-l','2','-enc','UTF-8','-eol','unix',str(path),'-'],lock,work)
        parts = data.decode('utf8','strict').split('\f')
        need(len(parts)==3 and not parts[-1].strip(),'POPLER_TWO_PAGE_TEXT')
        texts = parts[:2]
    need(len(texts)==2 and sum(map(len,texts))<=16384,'EXTRACTION_BOUND')
    # Layout whitespace BETWEEN objects may differ. Never normalize Unicode,
    # presentation forms, intra-target spaces, combining accents or ligatures.
    first,second = texts
    observations = dict(consumer=consumer,perPageText=texts,targetCount=first.count(profile['text']),
                        oldCount=first.count('OLD_T033'),keepCount=first.count('KEEP_T033'),page2Count=second.count('PAGE2_T033'))
    if observations['targetCount']!=1:
        raise Refused('EXACT_LOGICAL_TARGET_ONCE:'+consumer,observations)
    if observations['oldCount']!=(0 if profile['change'] else 1):
        raise Refused('OLD_LOGICAL_PRESENCE:'+consumer,observations)
    if observations['keepCount']!=1 or observations['page2Count']!=1 or profile['text'] in second:
        raise Refused('SURVIVOR_TEXT:'+consumer,observations)
    return observations


def attempt(function):
    try:
        return dict(status='PASS',evidence=function())
    except Refused as exc:
        return dict(status='FAIL',kind='predicateRefusal',reason=str(exc),evidence=exc.evidence)
    except Exception as exc:
        return dict(status='FAIL',kind='infrastructureOrConstructor',reason=type(exc).__name__+': '+str(exc)[:500])


def unrun(reason):
    return dict(status='UNRUN',reason=reason)


def analyze(sourcepath,path,profile,font,referenceviews,work,lock):
    out = dict(status='UNRUN',parse=unrun('not parsed'),predicates={k:unrun('not run') for k in PREDICATES},
               views=[dict(view=str(d)+'-page'+str(p),status='UNRUN') for d,p in VIEWS])
    try:
        source,_ = source_check(sourcepath,profile.get('sourceVariant','subset' if profile['change'] else 'ordinary'))
        pdf = reader(path)
        # Both raw immediate-parent ownership checks precede page flattening.
        ownership(source)
        ownership(pdf)
        out['parse'] = dict(status='PASS',sha256=sha(read(path)),bytes=len(read(path)))
    except Refused as exc:
        # Fresh syntactic parse remains distinguishable from graph rejection;
        # bad-parent controls still exercise the named retainedGraph detector.
        try:
            pdf = reader(path)
            source,_ = source_check(sourcepath,profile.get('sourceVariant','subset' if profile['change'] else 'ordinary'))
            out['parse'] = dict(status='PASS',rawOwnershipDiagnostic=str(exc),sha256=sha(read(path)))
        except Exception as parse_error:
            out.update(status='FAIL',parse=dict(status='FAIL',reason=str(parse_error)[:500]))
            return out,None
    except Exception as exc:
        out.update(status='FAIL',parse=dict(status='FAIL',reason=type(exc).__name__+': '+str(exc)[:500]))
        return out,None
    functions = {
        'retainedGraph':lambda:retained_graph(source,pdf,profile),
        'selectedFont':lambda:font_check(pdf,font),
        'glyphPlan':lambda:glyph_check(pdf,profile,font),
        'unicodeMapping':lambda:unicode_check(pdf,profile),
        'actualText':lambda:actualtext_check(pdf),
        'paintState':lambda:paint_check(pdf,profile),
    }
    for name,f in functions.items():
        out['predicates'][name] = attempt(f)
    # Extractors are separate observations even if one hides an ActualText or
    # ToUnicode disagreement. A failing extractor is never relabeled as both.
    for consumer in ('pypdfText','popplerText'):
        out['predicates'][consumer] = attempt(lambda c=consumer:extraction(pdf,path,profile,lock,work,c))
    rendered = attempt(lambda:render(path,work,'actual',lock))
    views = None
    if rendered['status']=='PASS':
        views = rendered['evidence']
        rows = compare_rgb(referenceviews,views,work,'reference-diff')
        out['views'] = rows
        out['predicates']['wholeRGB'] = dict(status='PASS' if all(x['status']=='PASS' for x in rows) else 'FAIL',
            kind='predicateRefusal',reason='FULL_RGB_ZERO_TOLERANCE',evidence=public_views(views))
    else:
        out['predicates']['wholeRGB'] = rendered
    out['status'] = 'PASS' if all(x['status']=='PASS' for x in out['predicates'].values()) else 'FAIL'
    return out,views


def value_id(value):
    need(isinstance(value,dict) and set(value)=={'rawValue'} and re.fullmatch(r'[A-Fa-f0-9-]{36}',value['rawValue']),'NATIVE_UUID_VALUE')
    return value['rawValue']


def refusal_record(record,code,expectedhash):
    need(record['actualCode']==record['expectedCode']==code and record['canonicalSHA256']==expectedhash,'ACTUAL_REFUSAL_CODE_HASH')
    for key in ('snapshotUnchanged','ownedFilesUnchanged','workerDrained'):
        need(record[key] is True,'NATIVE_RECORDED_ASSERTION:'+key)
    history = record['history']
    need(isinstance(history,list) and 0<len(history)<=2 and
         sum(x['contentHash']==expectedhash for x in history)==1,'REFUSAL_HISTORY_BOUND_HASH')
    for r in history:
        need(r['verificationState']=='verified' and 0<r['byteCount']<=CAP,'REFUSAL_HISTORY_VERIFIED')
    before,after = record['submittedJobsBefore'],record['submittedJobsAfter']
    need(type(before) is int and type(after) is int and 0<=before<=after<=before+1,'RECORDED_JOB_COUNT_BOUNDS')
    if code=='revisionConflict':
        need(before==after,'REVISION_CONFLICT_NO_SUBMISSION_RECORDED')
    return dict(code=code,recordedSnapshotUnchanged=True,recordedWholeInventoryUnchanged=True,
                recordedWorkerDrained=True,submittedJobsBefore=before,submittedJobsAfter=after,
                assertionScope='source-qualified recorded native assertions, no native reexecution')


def receipts(profile,roles):
    base = profile['caseID']
    r = load(roles[base+'-receipt'])
    source,canonical,published = [read(roles[base+'-'+x]) for x in ('source','canonical','published')]
    a,b = sha(source),sha(published)
    need(r['caseID']==base and r['allQ2Accepted'] is False and r['expectedText']==profile['text'],'POSITIVE_RECEIPT_ID_LITERAL')
    name = 'LDUPdfQA'+('Ligature' if profile['key']=='ligature' else 'CJK')+'-Regular'
    need(r['expectedFont']==name and r['expectedSize']==18 and r['expectedRGB']==[0,0,0] and
         r['expectedBaseline']==[72,profile['baseline']] and
         r['expectedFrame']==[72,640 if profile['change'] else 590,440,100],'RECEIPT_LITERAL_STYLE_AND_FRAME')
    command = r['request']['command']['content']['command']
    action = 'changeText' if profile['change'] else 'addText'
    need(set(command)=={action} and command[action]['text']==profile['text'],'RECEIPT_ACTUAL_COMMAND_TEXT')
    if not profile['change']:
        need(command[action]['origin']=={'x':72,'y':650} and command[action]['style']['fontName']==name and
             command[action]['style']['fontSize']==18,'ACTUAL_ADD_COMMAND_STYLE')
    need(r['resourceBinding']['sessionID']==r['request']['sessionID'] and
         r['resourceBinding']['revisionID']==r['request']['expectedRevisionID'],'ACTUAL_SELECTED_RESOURCE_CURRENT_BINDING')
    selectedbytes = read(roles[base+'-selected-font'],FONT_CAP)
    need(r['selectedFont']['sha256']==sha(selectedbytes) and r['selectedFont']['bytes']==len(selectedbytes) and
         base64.b64decode(r['options']['font']['bytes'],validate=True)==selectedbytes and
         r['selectedFont']['referenceID']==r['options']['font']['referenceID'],'ACTUAL_REQUEST_EXPLICIT_SELECTED_FONT_BYTES')
    need(r['options']['frame']==dict(x=72,y=640 if profile['change'] else 590,width=440,height=100),'ACTUAL_OPTIONS_LITERAL_FRAME')
    need(canonical==published and a!=b and r['undoSHA256']==r['sourceFinalSHA256']==a and
         r['redoSHA256']==r['publishedFinalSHA256']==b,'ACTUAL_PDF_CANONICAL_PUBLICATION_REDO_SOURCE_HASHES')
    committed,saved,reopened = [r[k] for k in ('committedSession','savedSession','reopenedSession')]
    revision = value_id(committed['currentRevisionID'])
    selectedrevision = [x for x in committed['revisions'] if value_id(x['revisionID'])==revision]
    need(len(selectedrevision)==1,'COMMITTED_CURRENT_REVISION')
    cr = selectedrevision[0]
    need(cr['contentHash']==b and cr['byteCount']==len(published) and cr['verificationState']=='verified','COMMITTED_ACTUAL_BYTES')
    need(cr['parentRevisionID']==r['request']['expectedRevisionID'] and cr['triggeringOperationID']==r['request']['operationID'],'PARENT_AND_OPERATION_BINDING')
    parents = [x for x in committed['revisions'] if x['revisionID']==cr['parentRevisionID']]
    need(len(parents)==1 and parents[0]['contentHash']==a and parents[0]['byteCount']==len(source),
         'ACTUAL_ORIGINAL_PARENT_BYTES')
    delta = r['delta']
    need(delta['baseRevisionID']==delta['undoRevisionID']==cr['parentRevisionID'] and
         delta['newRevisionID']==cr['revisionID'] and len(delta['affectedPageIDs'])==1,'ACTUAL_DELTA_REVISION_CHAIN')
    need(saved['currentRevisionID']==saved['savedOutputRevisionID']==committed['currentRevisionID'] and saved['dirty'] is False,'SAVED_REVISION_BINDING')
    need(value_id(reopened['sessionID'])!=value_id(saved['sessionID']) and value_id(reopened['currentRevisionID'])!=revision,'FRESH_ORDINARY_REOPEN')
    need(reopened['sourceIdentity']['contentHash']==b and len(reopened['revisions'])==1 and
         reopened['revisions'][0]['contentHash']==b and reopened['revisions'][0]['byteCount']==len(published),'FRESH_REOPEN_ACTUAL_HASH')
    need(committed['permissionSnapshot']==saved['permissionSnapshot']==reopened['permissionSnapshot'],'RECORDED_PERMISSION_PRESERVATION')
    first,repeated = read(roles[base+'-preview-first']),read(roles[base+'-preview-repeated'])
    need(loads(first)==loads(repeated),'REPEATED_PREVIEW_EQUAL')
    checked = {}
    for key in ('oldOuterCode','oldOuterRepeatedCode','oldCommandUnderCurrentOuterCode','oldAcceptedUnderCurrentOuterCode','currentOuterOldResourceCode'):
        checked[key] = refusal_record(r[key],'revisionConflict',b)
    checked['retiredEditedTokenUnderUndoCode'] = refusal_record(r['retiredEditedTokenUnderUndoCode'],'revisionConflict',a)
    for key in ('duplicateDestinationCode','sourceDestinationCode','sourceSymlinkAliasCode'):
        checked[key] = refusal_record(r[key],'nameCollision',b)
    if profile['change']:
        checked['unacceptedCode'] = refusal_record(r['unacceptedCode'],'fidelityRequiresReview',a)
        checked['mismatchCode'] = refusal_record(r['mismatchCode'],'fidelityRequiresReview',a)
        mismatch = r['mismatchRequest']
        need(mismatch['sessionID']==r['request']['sessionID'] and
             mismatch['expectedRevisionID']==r['request']['expectedRevisionID'] and
             mismatch['command']['content']['command']['changeText']['text']=='日本語 編集 A',
             'ACTUAL_CURRENT_OUTER_DIFFERENT_TEXT_REFUSAL')
    # Do not derive PASS from phase/nativeOutcome strings. No publisher-ID or
    # invisible stage/worker-count field is invented.
    return dict(sourceSHA256=a,publishedSHA256=b,canonicalSHA256=sha(canonical),
                redoSHA256=r['redoSHA256'],freshReopenSHA256=reopened['sourceIdentity']['contentHash'],
                checks=checked,nativeOutcome='NOT_INFERRED',publisherIdentityExposed=False)


def positive(profile,roles,work,lock):
    base = profile['caseID']
    sourcepath = roles[base+'-source']
    source,sourcefacts = source_check(sourcepath,'subset' if profile['change'] else 'ordinary')
    font = source_font(profile,roles) # literals/source data before candidate
    for name,data in [(font['entry']['file'],font['data']),('OFL.txt',font['license']),('resource-manifest.json',font['manifest'])]:
        put(work/name,data)
    referencepath = reference(sourcepath,profile,font,work/'reference.pdf')
    views = render(referencepath,work,'reference',lock)
    # Reference nonwhite ink is measured on both pages at both DPIs, with no
    # binary threshold used in acceptance or difference comparisons.
    need(all(any(c!=255 for c in v['rgb']) for v in views.values()),'NONBLANK_REFERENCE')
    receipt = receipts(profile,roles)
    result,actual = analyze(sourcepath,roles[base+'-published'],profile,font,views,work,lock)
    return dict(caseID=base,status=result['status'],source=sourcefacts,receipt=receipt,analysis=result,
                reference=dict(path=str(referencepath.relative_to(ROOT)),views=public_views(views)),
                referenceAuthority='literal source text, source SFNT cmap/GSUB/hmtx; native CT characterization crosscheck only')


def writer_selection(writer):
    from pypdf.generic import ContentStream
    ops = ContentStream(raw(writer.pages[0],'/Contents'),writer).operations
    blocks,_ = text_blocks(ops)
    tf = [a for a,o in blocks[-1] if o==b'Tf']
    need(len(tf)==1,'CONSTRUCTOR_ONE_TF')
    alias = str(tf[0][0])
    fonts = writer.pages[0]['/Resources']['/Font']
    f = deref(raw(fonts,alias))
    cid = deref(f['/DescendantFonts'][0])
    descriptor = cid['/FontDescriptor']
    return dict(ops=ops,blocks=blocks,alias=alias,font=f,fonts=fonts,cid=cid,descriptor=descriptor,
                program=descriptor['/FontFile2'],map=cid['/CIDToGIDMap'],unicode=f['/ToUnicode'])


def distinct_copy(writer,obj):
    """QA alias adversary: _add_object must not reuse a copied old reference."""
    value = copy.copy(obj)
    if hasattr(value,'indirect_reference'):
        delattr(value,'indirect_reference')
    reference = writer._add_object(value)
    need(not hasattr(obj,'indirect_reference') or refkey(reference)!=refkey(obj.indirect_reference),
         'CONSTRUCTOR_DISTINCT_PHYSICAL_REFERENCE')
    return reference


def repaired_font(data,table,relative,value):
    """Alter one actual source table field and recompute valid sfnt checksums."""
    sfnt = SFNT(data)
    out = bytearray(data)
    _,offset,length = sfnt.records[table]
    need(0<=relative and relative+len(value)<=length,'FONT_MUTATION_BOUNDS')
    out[offset+relative:offset+relative+len(value)] = value
    _,head,_ = sfnt.records['head']
    out[head+8:head+12] = b'\0'*4
    for tag,(at,start,size) in sfnt.records.items():
        buf = bytearray(out[start:start+size])
        if tag=='head':
            buf[8:12] = b'\0'*4
        struct.pack_into('>I',out,at+4,SFNT.checksum(buf))
    struct.pack_into('>I',out,head+8,(0xB1B0AFBA-SFNT.checksum(out))&0xFFFFFFFF)
    SFNT(bytes(out))
    return bytes(out)


def mutation(writer,control,profile,font):
    from pypdf.generic import (NameObject as N,NumberObject as I,FloatObject as F,ArrayObject as A,
        DictionaryObject as D,TextStringObject as T,ByteStringObject as B,ContentStream)
    s = writer_selection(writer)
    ops = copy.deepcopy(s['ops'])
    blocks,_ = text_blocks(ops)
    target = blocks[-1]
    start = next(i for i in range(len(ops)) if ops[i:i+len(target)]==target)
    showindices = [i for i in range(start,start+len(target)) if ops[i][1] in (b'TJ',b'Tj')]
    need(len(showindices)==1,'CONSTRUCTOR_SINGLE_TARGET_SHOW')
    si = showindices[0]
    kind = control['kind']
    def payload():
        args,op = ops[si]
        return list(args[0]) if op==b'TJ' else [args[0]]
    def replaceparts(parts):
        ops[si] = ([A(parts)],b'TJ')
        set_content(writer,ops)
    def replace_cid(parts,index,newcode=None,drop=False):
        count = 0
        for j,part in enumerate(parts):
            if hasattr(part,'original_bytes'):
                data = part.original_bytes
                for off in range(0,len(data),2):
                    if count==index:
                        if drop:
                            data = data[:off]+data[off+2:]
                            if data:
                                parts[j] = B(data)
                            else:
                                del parts[j]
                        else:
                            parts[j] = B(data[:off]+newcode.to_bytes(2,'big')+data[off+2:])
                        return parts
                    count += 1
        raise Refused('CONSTRUCTOR_TARGET_CID_NOT_FOUND')
    if kind in ('wrongCID','CJKGlyph','dropShowGlyphcluster'):
        index = control.get('index',0)
        # Across all TJ strings, including the actual one-CID-per-string form.
        newcode = next(i+1 for i,g in enumerate(profile['gids']) if g!=profile['gids'][index])
        replaceparts(replace_cid(payload(),index,newcode,kind=='dropShowGlyphcluster'))
    elif kind=='wrongVisibleGlyph':
        data = bytearray(s['map'].get_data())
        wrong = next(g for g in profile['gids'] if g!=profile['gids'][0])
        data[2:4] = wrong.to_bytes(2,'big')
        set_stream(s['map'],bytes(data))
    elif kind=='WWidthmetric':
        widths = width_map(s['cid'])
        widths[1] += 100
        s['cid'][N('/W')] = A([I(0),A([F(widths[i]) for i in range(len(widths))])])
    elif kind in ('FontFile2payload','hmtx'):
        if kind=='hmtx':
            gid = profile['gids'][0]
            relative = min(gid,font['sfnt'].metrics-1)*4
            value = (font['sfnt'].advance(gid)+100).to_bytes(2,'big')
            data = repaired_font(font['data'],'hmtx',relative,value)
        else:
            oldrevision = int.from_bytes(font['sfnt'].tables['head'][4:8],'big')
            data = repaired_font(font['data'],'head',4,(oldrevision^1).to_bytes(4,'big'))
        need(data!=font['data'],'FONT_CONSTRUCTOR_CHANGED_BYTES')
        set_stream(s['program'],data)
    elif kind in ('ToUnicodecluster','ligatureLogicalPresentation','ligatureLogicalSplit'):
        index = 0 if kind=='ToUnicodecluster' else profile['clusters'].index('ffi')
        replacement = 'X' if kind=='ToUnicodecluster' else ('\uFB03' if kind=='ligatureLogicalPresentation' else 'f_f')
        old = ('<%04X> <%s>'%(index+1,profile['clusters'][index].encode('utf-16-be').hex().upper())).encode()
        new = ('<%04X> <%s>'%(index+1,replacement.encode('utf-16-be').hex().upper())).encode()
        data = s['unicode'].get_data()
        need(data.count(old)==1,'CONSTRUCTOR_UNICODE_CLUSTER_EXACT')
        set_stream(s['unicode'],data.replace(old,new))
    elif kind=='ActualText':
        props = D({N('/ActualText'):T('WRONG_LOGICAL_TARGET')})
        ops.insert(start,([N('/Span'),props],b'BDC'))
        ops.insert(start+len(target)+1,([],b'EMC'))
        set_content(writer,ops)
    elif kind in ('wrongBaseline','size','RGB'):
        operator = b'Tm' if kind=='wrongBaseline' else b'Tf'
        if kind=='RGB':
            ops.insert(si,([I(1),I(0),I(0)],b'rg'))
        else:
            indices = [i for i in range(start,start+len(target)) if ops[i][1]==operator]
            need(len(indices)==1,'CONSTRUCTOR_SINGLE_STATE_OPERATOR')
            j = indices[0]
            args = list(ops[j][0])
            args[-1] = F(float(args[-1])+(12 if kind=='wrongBaseline' else 3))
            ops[j] = (args,operator)
        set_content(writer,ops)
    elif kind=='positionSpacing':
        parts = payload()
        stringindices = [i for i,x in enumerate(parts) if hasattr(x,'original_bytes')]
        need(len(stringindices)>=2,'CONSTRUCTOR_TWO_TJ_STRINGS')
        parts.insert(stringindices[1],I(-100))
        replaceparts(parts)
    elif kind=='duplicateShownGlyphPaint':
        # Repeat the first real glyph at its real baseline. No Unicode remap.
        parts = payload()
        first = next(x.original_bytes[:2] for x in parts if hasattr(x,'original_bytes'))
        matrices = [args for args,op in target if op==b'Tm']
        need(len(matrices)==1,'CONSTRUCTOR_DUPLICATE_ORIGINAL_TEXT_MATRIX')
        ops.insert(si+1,(copy.deepcopy(matrices[0]),b'Tm'))
        ops.insert(si+2,([B(first)],b'Tj'))
        set_content(writer,ops)
    elif kind in ('invisibleExtraLogicalTarget','disjointWhiteTarget','blackHiddenOld'):
        text = 'OLD_T033' if kind=='blackHiddenOld' else profile['text']
        mode = 3 if kind!='disjointWhiteTarget' else 0
        color = 1 if kind=='disjointWhiteTarget' else 0
        # Disjoint white is in an empty source region, never an overlay erasure.
        extra = [([],b'q'),([I(color)],b'g'),([],b'BT'),([N('/F1'),I(18)],b'Tf'),
                 ([I(mode)],b'Tr'),([I(1),I(0),I(0),I(1),I(72),I(500)],b'Tm'),
                 ([N('/Span'),D({N('/ActualText'):T(text)})],b'BDC'),([B(b'OLD_T033')],b'Tj'),
                 ([],b'EMC'),([],b'ET'),([],b'Q')]
        set_content(writer,ops+extra)
    elif kind=='misassociatedFontReference':
        for i in range(start,start+len(target)):
            args,op = ops[i]
            if op==b'Tf':
                ops[i] = ([N('/F1'),args[1]],op)
        set_content(writer,ops)
    elif kind=='unusedSourceFontLoss':
        del s['fonts'][N('/Unused')]
    elif kind=='globalImageAlias':
        images = writer.pages[0]['/Resources']['/XObject']
        image = images['/Im1']
        images[N('/Im1')] = distinct_copy(writer,image)
    elif kind=='sourceWidgetFieldAssociation':
        form = writer._root_object['/AcroForm']
        widget = deref(form['/Fields'][0])
        form['/Fields'][0] = distinct_copy(writer,widget)
    elif kind=='InfoTitle':
        writer._info.get_object()[N('/Title')] = T('Changed T033 metadata canary')
    elif kind=='unselectedContent':
        page = writer.pages[1]
        data = ContentStream(raw(page,'/Contents'),writer).get_data()
        stream = deref(raw(page,'/Contents'))
        need(hasattr(stream,'_data'),'SINGLE_UNSELECTED_CONTENT_STREAM')
        set_stream(stream,data+b'\n1 0 0 rg 30 30 20 20 re f\n')
    elif kind=='RawASCIIHexEncodedOnly':
        image = writer.pages[0]['/Resources']['/XObject']['/Im1']
        need(image._data==b'FF0000>' and image.get('/Filter')=='/ASCIIHexDecode','ACTUAL_ASCIIHEX_IMAGE_PREREQUISITE')
        image._data = b'FF0000 >'
        if hasattr(image,'decoded_self'):
            image.decoded_self = None
    elif kind=='trailerIDAdded':
        writer._ID = A([B(b'T038QA-trailer-ID'),B(b'T038QA-trailer-ID')])
    elif kind=='unselectedAnnoLoss':
        annots = writer.pages[0]['/Annots']
        need(len(annots)==2 and annots[0].get_object()['/Subtype']=='/Text','ACTUAL_NOTE_ANNOTATION')
        del annots[0]
    elif kind=='opaqueCFfontSubsetName':
        # BaseFont/FontName changes alone are pixel-invisible; actual selected
        # input resource identity still comes from the source program and name.
        for obj,key in [(s['font'],'/BaseFont'),(s['cid'],'/BaseFont'),(s['descriptor'],'/FontName')]:
            obj[N(key)] = N('/ABCDEF+OpaqueCFfont')
    elif kind=='sourceFontGlobalAlias':
        fonts = writer.pages[1]['/Resources']['/Font']
        fonts[N('/F1')] = distinct_copy(writer,fonts['/F1'])
    elif kind=='widgetPageAssociation':
        widget = writer.pages[0]['/Annots'][1].get_object()
        widget[N('/P')] = distinct_copy(writer,writer.pages[0])
    elif kind=='sourceFormFontAlias':
        fonts = writer.pages[0]['/Annots'][1].get_object()['/AP']['/N']['/Resources']['/Font']
        fonts[N('/F1')] = distinct_copy(writer,fonts['/F1'])
    elif kind=='unknownResourceNullKey':
        from pypdf.generic import NullObject
        writer.pages[0]['/Resources'][N('/QAUnexpected')] = NullObject()
    elif kind=='CIDDefaultWidth':
        s['cid'][N('/DW')] = I(1001)
    elif kind.startswith('leaf'):
        p0,p1 = writer.pages[0],writer.pages[1]
        if kind=='leafMissingParent':
            del p0[N('/Parent')]
        elif kind=='leafWrongParent':
            p0[N('/Parent')] = p1.indirect_reference
        else:
            p0[N('/Parent')] = distinct_copy(writer,deref(raw(p0,'/Parent')))
    elif kind=='sourceFORMRecompression':
        ap = writer.pages[0]['/Annots'][1].get_object()['/AP']['/N']
        original = ap.get_data()
        ap._data = zlib.compress(original,9)
        ap[N('/Filter')] = N('/FlateDecode')
        if '/DecodeParms' in ap:
            del ap[N('/DecodeParms')]
        if hasattr(ap,'decoded_self'):
            ap.decoded_self = None
    else:
        raise Refused('UNCONSTRUCTIBLE_DECLARED_CONTROL:'+kind)
    return dict(kind=kind,intendedDetector=control['predicate'])


def property_value(pdf,control):
    """Independent post-serialization measurement of intended physical field."""
    kind = control['kind']
    tree = ownership(pdf,parents=False)
    p0,p1 = [p for _,p in tree['leaves']]
    if kind.startswith('leaf'):
        parent = raw(p0,'/Parent') if '/Parent' in p0 else None
        return dict(actual=list(refkey(parent)) if parent is not None else None,
                    expected=list(refkey(raw(deref(raw(pdf.trailer,'/Root')),'/Pages'))))
    if kind=='InfoTitle':
        return str(pdf.trailer['/Info']['/Title'])
    if kind=='trailerIDAdded':
        return [x.original_bytes.hex() for x in pdf.trailer['/ID']] if '/ID' in pdf.trailer else None
    if kind=='unusedSourceFontLoss':
        return sorted(p0['/Resources']['/Font'])
    if kind=='globalImageAlias':
        a,b = [refkey(raw(p['/Resources']['/XObject'],'/Im1')) for p in (p0,p1)]
        return dict(first=list(a),second=list(b),samePhysicalObject=a==b)
    if kind=='sourceWidgetFieldAssociation':
        a,b = refkey(pdf.trailer['/Root']['/AcroForm']['/Fields'][0]),refkey(p0['/Annots'][1])
        return dict(field=list(a),annot=list(b),samePhysicalObject=a==b)
    if kind=='unselectedAnnoLoss':
        return [str(deref(a)['/Subtype']) for a in p0['/Annots']]
    if kind=='unselectedContent':
        return sha(stream_bytes(pdf,1))
    if kind=='sourceFontGlobalAlias':
        a,b = [refkey(raw(p['/Resources']['/Font'],'/F1')) for p in (p0,p1)]
        return dict(first=list(a),second=list(b),samePhysicalObject=a==b)
    if kind=='widgetPageAssociation':
        a,b = refkey(raw(deref(p0['/Annots'][1]),'/P')),refkey(tree['leaves'][0][0])
        return dict(widgetPage=list(a),physicalFirstPage=list(b),samePhysicalObject=a==b)
    if kind=='sourceFormFontAlias':
        a,b = refkey(raw(p0['/Resources']['/Font'],'/F1')),refkey(raw(deref(p0['/Annots'][1])['/AP']['/N']['/Resources']['/Font'],'/F1'))
        return dict(pageFont=list(a),formFont=list(b),samePhysicalObject=a==b)
    if kind=='unknownResourceNullKey':
        return sorted(p0['/Resources'])
    if kind in ('RawASCIIHexEncodedOnly','sourceFORMRecompression'):
        stream = p0['/Resources']['/XObject']['/Im1'] if kind=='RawASCIIHexEncodedOnly' else deref(p0['/Annots'][1])['/AP']['/N']
        return dict(encodedSHA256=sha(stream._data),decodedSHA256=sha(stream.get_data()),filter=str(stream.get('/Filter')),
                    encodedBytes=len(stream._data))
    if kind=='misassociatedFontReference':
        blocks,_ = text_blocks(operations(pdf,0))
        return str(next(args[0] for args,op in blocks[-1] if op==b'Tf'))
    if kind in ('wrongBaseline','size','RGB'):
        show = paint_check(pdf)['shows'][-1]
        return show['matrix'] if kind=='wrongBaseline' else show['state']['size' if kind=='size' else 'rgb']
    if kind=='ActualText':
        return [str(deref(args[1])['/ActualText']) for args,op in operations(pdf,0)
                if op==b'BDC' and isinstance(deref(args[1]),dict) and '/ActualText' in deref(args[1])]
    if kind in ('invisibleExtraLogicalTarget','disjointWhiteTarget','blackHiddenOld'):
        return paint_check(pdf)['shows']
    s = selected(pdf)
    if kind=='CIDDefaultWidth':
        return float(s['cid'].get('/DW',1000))
    if kind in ('FontFile2payload','hmtx'):
        data = s['program'].get_data()
        parsed = SFNT(data)
        return dict(sha256=sha(data),checksumValid=True,firstMetric=parsed.advance(1),hmtxSHA256=sha(parsed.tables['hmtx']))
    if kind=='opaqueCFfontSubsetName':
        return [str(s['font']['/BaseFont']),str(s['cid']['/BaseFont']),str(s['descriptor']['/FontName'])]
    if kind=='wrongVisibleGlyph':
        return s['map'].get_data().hex()
    if kind=='WWidthmetric':
        return width_map(s['cid'])
    if kind in ('ToUnicodecluster','ligatureLogicalPresentation','ligatureLogicalSplit'):
        return unicode_map(pdf)
    if kind in ('wrongCID','CJKGlyph','dropShowGlyphcluster','positionSpacing','duplicateShownGlyphPaint'):
        return {k:v for k,v in show_plan(pdf).items() if k!='map'}
    raise Refused('NO_PHYSICAL_PROPERTY_READER:'+kind)


def paired_control(control,profile,roles,work,lock):
    # No candidate read until literal original and selected source font plan.
    sourcepath = roles[profile['caseID']+'-source']
    source_check(sourcepath,'subset' if profile['change'] else 'ordinary')
    font = source_font(profile,roles)
    refpath = reference(sourcepath,profile,font,work/'reference.pdf')
    refviews = render(refpath,work,'reference',lock)
    normalpath = work/'serialized-normal.pdf'
    save_pdf(clone(reader(roles[profile['caseID']+'-published'])),normalpath)
    normalwork = directory(work/'normal')
    normal,normalviews = analyze(sourcepath,normalpath,profile,font,refviews,normalwork,lock)
    result = dict(id=control['id'],caseID=profile['caseID'],kind=control['kind'],status='FAIL',
                  intendedPredicate=control['predicate'],normal=normal,mutant=unrun('normal must pass first'),
                  expectedRGBRelation=control['rgb'])
    if normal['status']!='PASS':
        result['reason'] = 'SERIALIZED_NORMAL_FULL_VALIDATOR_DID_NOT_PASS'
        return result
    before = property_value(reader(normalpath),control)
    writer = clone(reader(normalpath))
    construction = mutation(writer,control,profile,font)
    mutantpath = work/'mutant.pdf'
    save_pdf(writer,mutantpath)
    need(read(normalpath)!=read(mutantpath),'MUTANT_BYTES_MUST_DIFFER')
    mutantpdf = reader(mutantpath) # fresh strict parse, constructor failure != detector credit
    after = property_value(mutantpdf,control)
    need(before!=after,'INTENDED_PHYSICAL_PROPERTY_MUST_CHANGE')
    if isinstance(before,dict) and 'samePhysicalObject' in before:
        need(before['samePhysicalObject'] is True and after['samePhysicalObject'] is False,'INTENDED_ROLE_ALIAS_SPLIT_MEASURED')
    if control['kind'].startswith('leaf'):
        need(before['actual']==before['expected'] and after['actual']!=after['expected'],'INTENDED_IMMEDIATE_PARENT_IDENTITY_CHANGED')
    if control['kind'] in ('RawASCIIHexEncodedOnly','sourceFORMRecompression'):
        need(before['decodedSHA256']==after['decodedSHA256'] and before['encodedSHA256']!=after['encodedSHA256'],
             'ACTUAL_ENCODING_ONLY_SAME_DECODED_PAYLOAD')
    if control['kind']=='hmtx':
        need(before['hmtxSHA256']!=after['hmtxSHA256'] and after['checksumValid'],'VALID_CHANGED_HMTX')
    mutantwork = directory(work/'mutant')
    mutant,mutantviews = analyze(sourcepath,mutantpath,profile,font,refviews,mutantwork,lock)
    detector = mutant['predicates'][control['predicate']]
    detected = detector['status']=='FAIL' and detector.get('kind')=='predicateRefusal'
    relation = []
    if mutantviews is not None and normalviews is not None:
        for dpi,page in VIEWS:
            a,b = normalviews[(dpi,page)],mutantviews[(dpi,page)]
            relation.append(dict(view=str(dpi)+'-page'+str(page),byteIdentical=a['rgb']==b['rgb'],
                                 normalRGB=a['rgbSHA256'],mutantRGB=b['rgbSHA256']))
    rgbok = len(relation)==4
    if control['rgb']=='IDENTICAL':
        rgbok = rgbok and all(x['byteIdentical'] for x in relation)
    elif control['rgb']=='DIFFERENT':
        rgbok = rgbok and any(not x['byteIdentical'] for x in relation)
    infrastructure = [name for name,predicate in mutant['predicates'].items()
                      if predicate.get('kind')=='infrastructureOrConstructor']
    result.update(construction=construction,physicalPropertyBefore=before,physicalPropertyAfter=after,
                  freshMutantParse='PASS',mutant=mutant,rgbRelation=relation,
                  intendedPredicateRejected=detected,infrastructureFailures=infrastructure,
                  status='PASS' if detected and rgbok and not infrastructure else 'FAIL')
    if result['status']!='PASS':
        result['reason'] = ('MUTANT_INFRASTRUCTURE_FAILURE_NOT_QUALIFIED' if infrastructure else
                            'NAMED_DETECTOR_OR_MEASURED_RGB_RELATION_NOT_QUALIFIED')
    return result


def removal_survivor_check(source,removed):
    """Remove only literal OLD; preserve every remaining show and nontext paint."""
    original = paint_check(source)
    need(len(original['shows'])==2 and
         original['shows'][0]['payload']==[b'OLD_T033'.hex()],
         'LIVE_REMOVAL_SURVIVOR_SOURCE_PROFILE')
    expected = dict(shows=original['shows'][1:],paints=original['paints'])
    actual = paint_check(removed)
    need(actual['shows']==expected['shows'],'LIVE_REMOVAL_SURVIVOR_TEXT_STATE')
    need(actual['paints']==expected['paints'],'LIVE_REMOVAL_SURVIVOR_NONTEXT_PAINT')
    return dict(status='PASS',sourceMinusOnlySelectedOld=expected,actual=actual)


def refusal_row(name,code,roles,work,lock):
    base = 'T038-font-REFUSAL-'+name
    r = load(roles[base+'-receipt'])
    variant = name if name in ('rotated','clipped') else 'ordinary'
    source,sourcefacts = source_check(roles[base+'-source'],variant)
    need(r['caseID']==base and r['allQ2Accepted'] is False and r['expectedCode']==code and
         r['sourceSHA256']==sourcefacts['sha256'],'REFUSAL_SOURCE_RECEIPT_BINDING')
    proof = refusal_record(r['actualRefusal'],code,sourcefacts['sha256'])
    need(len(r['actualRefusal']['history'])==1,'REFUSAL_SINGLE_ORIGINAL_REVISION_HISTORY')
    request = r['request']
    token = r['actualSelectedElement']['selector']['token']
    need(request['sessionID']==token['sessionID'] and request['expectedRevisionID']==token['revisionID'],'REFUSAL_ACTUAL_CURRENT_BINDING')
    need(r['sourceAdmission']['sessionID']==value_id(token['sessionID']) and
         r['sourceAdmission']['revisionID']==value_id(token['revisionID']),'REFUSAL_SOURCE_FIRST_READER')
    need(r['actualSelectedElement']['payload']['text']['descriptor']['text']=='OLD_T033','REFUSAL_ACTUAL_SOURCE_HIT')
    for role,key in [('source-R0','sourceAdmission'),('control-R0','controlAdmission')]:
        raster = read(roles[base+'-'+role])
        admission = r[key]
        need(len(raster)==160000 and admission['bytes']==160000 and admission['width']==admission['height']==200 and
             admission['rgbaSHA256']==sha(raster),'ACTUAL_ADMISSION_RASTER_HASH')
    command = request['command']['content']['command']
    if name in ('rotated','clipped'):
        need(set(command)=={'removeElement'} and command['removeElement']['token']==token,'EXACT_REMOVAL_GUARD_REQUEST')
        # Clipped descriptor editable=true is permitted; only actual full-content
        # edit refusal is authoritative. Do not resurrect the old false gate.
        if name=='rotated':
            need(r['actualSelectedElement']['editability']['editable'] is False,'ROTATED_ACTUAL_DESCRIPTOR')
    else:
        need(set(command)=={'changeText'} and command['changeText']['token']==token,'EXACT_CHANGE_GUARD_REQUEST')
        need(command['changeText']['text']==('😀' if name=='missing-U1F600-glyph' else '日本語 編集'),'EXACT_REFUSAL_TEXT')
        if name=='missing-selected-font-resource':
            need('font' not in r['options'] and 'resource' not in r['options'],'MISSING_EXPLICIT_SELECTED_RESOURCE')
            # Source dictionary F1 remains present and raw Helvetica.
            need(source.trailer['/Root']['/Pages']['/Kids'][0].get_object()['/Resources']['/Font']['/F1']['/BaseFont']=='/Helvetica',
                 'ORIGINAL_FONT_DICTIONARY_PRESENT')
    # Validate exact resource/OFL attachments and actual missing emoji cmap.
    font = source_font(PROFILES[1],roles)
    need(read(roles[base+'-selected-font'])==font['data'] and read(roles[base+'-font-manifest'])==font['manifest'] and
         read(roles[base+'-font-OFL'])==font['license'] and 0x1F600 not in font['sfnt'].cmap,'REFUSAL_REAL_RESOURCE_ATTACHMENTS')
    controlsourcepath = roles[base+'-control-source']
    controlsource,_ = source_check(controlsourcepath,'ordinary')
    controlprofile = dict(PROFILES[1],sourceVariant='ordinary')
    referencepath = reference(controlsourcepath,controlprofile,font,work/'live-control-reference.pdf')
    referenceviews = render(referencepath,work,'live-control-reference',lock)
    controlwork = directory(work/'live-control')
    control,views = analyze(controlsourcepath,roles[base+'-control-canonical'],controlprofile,font,referenceviews,controlwork,lock)
    need(control['status']=='PASS','LIVE_UNPUBLISHED_CJK_CONTROL_FULL_VALIDATION')
    controlproof = load(roles[base+'-control-proof'])
    need(controlproof['sha256']==sha(read(roles[base+'-control-canonical'])) and
         controlproof['embeddedSHA256']==sha(font['data']),'LIVE_CONTROL_ACTUAL_CANONICAL_HASH')
    removal = None
    if name in ('rotated','clipped'):
        path = roles[base+'-remove-control-canonical']
        removed = reader(path)
        tree = ownership(removed)
        need(len(text_blocks(operations(removed,0))[0])==1,'LIVE_REMOVAL_CONTROL')
        text = removed.pages[0].extract_text()
        need('OLD_T033' not in text and 'KEEP_T033' in text,'LIVE_REMOVAL_TEXT')
        survivors = removal_survivor_check(controlsource,removed)
        # Same typed selected-page container rule as the text positives. PDFium
        # materializes that Resources wrapper directly on edit; compare its
        # complete entries without adding/removing any name. Named font/image
        # references still use the same global bijection across all roots/pages.
        g = RetainedGraph(controlsource,removed)
        g.compare(raw(controlsource.trailer,'/Root'),raw(removed.trailer,'/Root'),'catalog')
        g.compare(raw(controlsource.trailer,'/Info'),raw(removed.trailer,'/Info'),'Info')
        for (_,a),(_,b) in zip(g.ta['nodes'],g.tb['nodes']):
            selected = a is g.ta['leaves'][0][1]
            excluded = {'/Contents','/Resources'} if selected else set()
            g.compare({k:raw(a,k) for k in a if k not in excluded},{k:raw(b,k) for k in b if k not in excluded},'removal-survivors')
            if selected:
                g.compare(deref(raw(a,'/Resources')),deref(raw(b,'/Resources')),'removal-selected-resource-entries')
        removal = dict(sha256=sha(read(path)),sourceSHA256=sha(read(controlsourcepath)),status='PASS',publication=False,
                       completeSurvivorPaint=survivors)
    return dict(id=base,status='PASS',expectedCode=code,recordedRefusal=proof,source=sourcefacts,
                liveUnpublishedControl=control,removalControl=removal,nativeOutcome='NOT_INFERRED',
                nativeReexecution=False,publisherIdentityExposed=False)


def bounded(function,work):
    """One forked job with inherited pinned consumers; kill/reap whole group.

    This is an external QA process, never an app backend or native worker lane.
    The parent writes rows after terminal wait; no unbounded pending background.
    """
    resultpath = work/'job-result.json'
    pid = os.fork()
    if pid==0:
        try:
            os.setsid()
            child_limits()
            result = function()
        except Refused as exc:
            result = dict(status='FAIL',kind='prerequisiteOrConstructor',reason=str(exc)[:1000])
        except BaseException as exc:
            result = dict(status='FAIL',kind='infrastructureOrConstructor',reason=type(exc).__name__+': '+str(exc)[:1000])
        try:
            dump(resultpath,result)
            os._exit(0)
        except BaseException:
            os._exit(121)
    deadline = time.monotonic()+40
    status = None
    try:
        while True:
            done,status = os.waitpid(pid,os.WNOHANG)
            if done==pid:
                break
            if time.monotonic()>=deadline:
                raise TimeoutError('JOB_WALL_40_SECONDS')
            time.sleep(0.05)
    except BaseException:
        try:
            os.killpg(pid,signal.SIGKILL)
        except ProcessLookupError:
            os.kill(pid,signal.SIGKILL)
        os.waitpid(pid,0)
        raise
    finally:
        try:
            os.killpg(pid,signal.SIGKILL)
        except ProcessLookupError:
            pass
    need(status==0 and resultpath.is_file(),'JOB_EXIT_OR_MISSING_RESULT')
    result = load(resultpath)
    result['ownedOutputInventory'] = output_inventory(work,96,96*1024*1024)
    return result


def output_inventory(root,filecap,bytecap):
    count,total = 0,0
    for parent,dirs,files in os.walk(safe(root,EVIDENCE)):
        p = Path(parent)
        need(not p.is_symlink() and stat.S_IMODE(p.stat().st_mode)==0o700,'OUTPUT_DIRECTORY_MODE')
        need(len(dirs)<=128 and len(files)<=256,'OUTPUT_DIRECTORY_ENTRY_CAP')
        for name in dirs:
            q = p/name
            need(not q.is_symlink() and q.is_dir(),'OUTPUT_DIRECTORY_LINK')
        for name in files:
            q = safe(p/name,EVIDENCE)
            s = q.stat()
            need(stat.S_ISREG(s.st_mode) and stat.S_IMODE(s.st_mode)==0o600 and s.st_size<=32*1024*1024,'OUTPUT_REGULAR_PRIVATE_FILE')
            count += 1
            total += s.st_size
            need(count<=filecap and total<=bytecap,'OWNED_OUTPUT_COUNT_AND_TOTAL_BYTE_CAP')
    return dict(files=count,bytes=total,fileCap=filecap,totalByteCap=bytecap)


def counts(rows):
    return {status:sum(r.get('status')==status for r in rows) for status in ('PASS','FAIL','UNRUN','UNQUALIFIED')}


def consumer_accounting(rows):
    """Separate positive, normal and mutant denominators; no implied detection."""
    byid = {r['id']:r for r in rows}
    groups = {
        'publishedPositive':[byid[p['caseID']].get('analysis',{}) for p in PROFILES],
        'serializedNormal':[byid[c['id']].get('normal',{}) for c in NEGATIVE_PLAN],
        'mutant':[byid[c['id']].get('mutant',{}) for c in NEGATIVE_PLAN],
    }
    out = {}
    for name,analyses in groups.items():
        viewrows = []
        extractors = {k:[] for k in ('pypdfText','popplerText')}
        for analysis in analyses:
            mapped = {v['view']:v for v in analysis.get('views',[])}
            for dpi,page in VIEWS:
                viewrows.append(mapped.get(str(dpi)+'-page'+str(page),unrun('not measured')))
            for key in extractors:
                extractors[key].append(analysis.get('predicates',{}).get(key,unrun('not observed')))
        out[name] = dict(declaredDocuments=len(analyses),declaredRGBViews=4*len(analyses),
                         RGBViewCounts=counts(viewrows),extractorCounts={k:counts(v) for k,v in extractors.items()})
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    args = parser.parse_args()
    os.umask(0o077)
    output = safe(args.output,EVIDENCE,exists=False)
    need(output.parent==EVIDENCE and re.fullmatch(r'text-font-forensics-r[1-9][0-9]*',output.name),'EXACT_OWNED_RUN_ROOT')
    directory(output)
    plan = dict(schemaVersion=1,status='DECLARED_BEFORE_CONSUMERS',allQ2Accepted=False,nativeOutcome='NOT_INFERRED',
                positives=PROFILES,refusals=[dict(id='T038-font-REFUSAL-'+n,code=c,method=REFUSAL_METHOD) for n,c in REFUSALS],
                negatives=NEGATIVE_PLAN,views=[dict(dpi=d,page=p) for d,p in VIEWS],predicates=PREDICATES,limitations=LIMITATIONS)
    dump(output/'declared-plan.json',plan)
    rows = [dict(id=p['caseID'],kind='positive',**unrun('setup not completed')) for p in PROFILES]
    rows += [dict(id='T038-font-REFUSAL-'+n,kind='native-refusal-record',**unrun('setup not completed')) for n,_ in REFUSALS]
    rows += [dict(id=c['id'],kind='paired-control',**unrun('setup not completed')) for c in NEGATIVE_PLAN]
    before,after,setup = None,None,dict(status='UNRUN')
    errors = 0
    try:
        before = protection()
        dump(output/'protected-before.json',before)
        lock = configure()
        roles,inventory = manifest(args.manifest)
        dump(output/'actual-role-inventory.json',inventory)
        setup = dict(status='PASS',toolchainLockSHA256=LOCK_SHA,manifestSHA256=MANIFEST_SHA,
                     records=4,publishedProfiles=3,refusalReceipts=4,extraControlPDFs=14)
        jobs = []
        for p in PROFILES:
            jobs.append((p['caseID'],lambda work,p=p:positive(p,roles,work,lock)))
        for name,code in REFUSALS:
            jobs.append(('T038-font-REFUSAL-'+name,lambda work,n=name,c=code:refusal_row(n,c,roles,work,lock)))
        for c in NEGATIVE_PLAN:
            p = next(p for p in PROFILES if p['caseID']==c['caseID'])
            jobs.append((c['id'],lambda work,c=c,p=p:paired_control(c,p,roles,work,lock)))
        for i,(identity,function) in enumerate(jobs):
            if errors>=12:
                rows[i].update(status='UNRUN',reason='MAX_TWELVE_FAILED_JOBS_REACHED; denominator preserved')
                continue
            work = directory(output/('%03d'%i))
            try:
                result = bounded(lambda f=function,w=work:f(w),work)
            except Exception as exc:
                result = dict(status='FAIL',kind='infrastructureOrConstructor',reason=type(exc).__name__+': '+str(exc)[:1000])
            result['id'] = identity
            rows[i] = result
            if result['status']!='PASS':
                errors += 1
            dump(output/('row-%03d.json'%i),result)
            output_inventory(output,8192,512*1024*1024)
    except Exception as exc:
        setup = dict(status='FAIL',reason=type(exc).__name__+': '+str(exc)[:1000])
    finally:
        try:
            after = protection()
            need(before is not None and before==after,'PROTECTED_BEFORE_AFTER_EQUALITY')
            dump(output/'protected-after.json',after)
        except Exception as exc:
            setup = dict(status='FAIL',reason='FINAL_PROTECTION:'+str(exc)[:1000],earlierSetup=setup)
    status = 'PASS' if setup['status']=='PASS' and rows and all(r['status']=='PASS' for r in rows) else 'FAIL'
    report = dict(schemaVersion=1,status=status,allQ2Accepted=False,nativeOutcome='NOT_INFERRED',
                  rawSDKCasesNotExecuted=True,externalFontProfilesDeclared=3,
                  qualifiedPublishedProfiles=sum(r.get('status')=='PASS' and r['id'] in {p['caseID'] for p in PROFILES} for r in rows),setup=setup,
                  declaredRowCount=len(rows),counts=counts(rows),results=rows,limitations=LIMITATIONS,
                  sourceToolSHA256=sha(read(Path(__file__))),protectedBefore=before,protectedAfter=after)
    report['consumerAccounting'] = consumer_accounting(rows)
    report['outputBounds'] = output_inventory(output,8192,512*1024*1024)
    dump(output/'report.json',report)
    print(json.dumps(dict(status=status,allQ2Accepted=False,declaredRows=len(rows),counts=counts(rows))))
    return 0 if status=='PASS' else 1


if __name__=='__main__':
    sys.exit(main())
