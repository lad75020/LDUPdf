#!/usr/bin/env python3
"""Unshipped T038 metadata/geometry actual saved-PDF checker. SOURCE AUTHORED UNRUN.

Parent ONLY after source-author exit:
 .hermes/qa-tools/bin/python -I Tests/Tools/verify-metadata-geometry-roundtrip.py \
 --manifest Documentation/Evidence/T038/metadata-geometry-six-native-green-attachments/manifest.json \
 --output Documentation/Evidence/T038/metadata-geometry-forensics-r1

No app/SDK import, producer expected output, native-result inference or acceptance.
Closed classic three-page synthetic profile, raw object graph and exact scalar
semantics, original-only geometry references, pinned Poppler CropBox full RGB.
"""
from __future__ import annotations
import argparse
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
import stat
import subprocess
import sys
import tempfile
import warnings
import zlib

sys.dont_write_bytecode = True
ROOT = Path(__file__).absolute().parents[2]
EVIDENCE = ROOT / 'Documentation/Evidence/T038'
CORPUS = EVIDENCE / 'metadata-geometry-six-native-green-attachments'
AUTHOR = EVIDENCE / 'metadata-geometry-forensic-source'
CAP = 2 * 1024 * 1024
PIN_CAP = 64 * CAP
GATE_SHA = '2e81171357df060d34887e879e62997dde760755b4e1b89cd59f6b4bb2338476'
LOCK_SHA = 'fe8bfed642f14dd14f29c6e8b68cbd000a49a0ed17de7493f929d186c2909566'
SOURCE_PINS_SHA = '7ee257b891bd747c083262726368ba57cf7d75dd80ae3dce4b2cc179739c29e4'
CORPUS_PINS_SHA = 'bb714f4f44fb7c25cb2755143ecd82851bb58d76116922f0d08f82d13897669f'
FROZEN_SHA = '4b3291e148476002e95489dfff00ef5072e1d146efe094b5d07d93efc8258cb4'
MANIFEST_SHA = '901a2773f9b76f99f55e05d47e30653077ba7065f13d1be9fcee441046fa61c9'
PYTHON_SHA = '29f3d76003dfe31a58c6e8af63bc40d9fcb3ddcba4234f6d4107fd4f45dfcce8'
PYTHON_REALPATH = Path('/Volumes/WDBlack4TB/opt/miniconda3/bin/python3.13')
FIELDS = ('Title','Author','Subject','Keywords')
OLD = dict(Title='OLD title',Author='OLD author',Subject='OLD subject',Keywords='one; two, three')
PRIVATE = dict(Creator='literal-author',Producer='retained-producer',CreationDate='D:20260101000000Z',
               MetadataPrivate='info-kept',PrivateInfo='private-canary')
TARGET = dict(Title='Résumé 日本語 — changed title',Author='Résumé 日本語 — changed author',
              Subject='Résumé 日本語 — changed subject',Keywords='alpha, beta; ; gamma, back\\slash (paren)')
KEYWORD_ITEMS = ['alpha, beta; ; gamma','back\\slash (paren)']
PROFILES = (
 ('POPULATED-TO-CHANGED-NONEMPTY','populated','changed'),
 ('POPULATED-TO-PRESENT-EMPTY','populated','empty'),
 ('POPULATED-TO-ABSENT','populated','absent'),
 ('NOINFO-ABSENT-TO-POPULATED','noInfo','changed'),
 ('NOINFO-ABSENT-TO-PRESENT-EMPTY','noInfo','empty'),
 ('PRESENT-EMPTY-TO-POPULATED','presentEmpty','changed'),
 ('PRESENT-EMPTY-TO-ABSENT','presentEmpty','absent'))
BLUE = ((0,0,40,30),(30,20,40,30),(240,320,40,30))
BOX = [0,0,300,400]
VIEWS = tuple((dpi,p) for dpi in (72,144) for p in range(3))
PREDICATES = ('rawInfo','geometry','retainedGraph','paint','pypdfText','popplerText','wholeRGB')


def source_known(profile):
    return {} if profile=='noInfo' else ({k:'' for k in FIELDS} if profile=='presentEmpty' else dict(OLD))


def planned_row(field,profile,source,change):
    before = source_known(source)
    after = dict(before)
    if change=='absent':after.pop(field)
    else:after[field] = TARGET[field] if change=='changed' else ''
    return dict(caseID=f'Q2-META-{field.upper()}-{profile}',baseQ2ID=f'Q2-META-{field.upper()}',
        method=f'EditingMetadataGeometryRoundTripTests/testQ2Metadata{field}SevenPublishedProfiles()',
        field=field,profile=profile,sourceProfile=source,sourceKnown=before,expectedKnown=after,
        sourceInfoPresent=source!='noInfo',expectedInfoPresent=True,
        private={} if source=='noInfo' else dict(PRIVATE),media=[list(BOX) for _ in range(3)],
        crop=[list(BOX) for _ in range(3)],selected=[])


# This complete closed table exists before configure(), manifest parsing, or ANY
# consumer import. Untrusted intent/receipt JSON can only agree with this table.
POSITIVE_PLAN = tuple(planned_row(f,p,s,c) for f in FIELDS for p,s,c in PROFILES) + (
 dict(caseID='Q2-CROPONLY',baseQ2ID='Q2-GEOM-CROP',
      method='EditingMetadataGeometryRoundTripTests/testQ2CropOnlySelectedPhysicalThreeThenOnePublishesReopens()',
      field=None,profile='Q2-CROPONLY',sourceProfile='populated',sourceKnown=dict(OLD),expectedKnown=dict(OLD),
      sourceInfoPresent=True,expectedInfoPresent=True,private=dict(PRIVATE),media=[list(BOX) for _ in range(3)],
      crop=[[10,10,250,330],list(BOX),[10,10,250,330]],selected=[2,0]),
 dict(caseID='Q2-SIZESEPARATE',baseQ2ID='Q2-GEOM-SIZE',
      method='EditingMetadataGeometryRoundTripTests/testQ2SizeSeparateSelectedPhysicalThreeThenOnePublishesReopens()',
      field=None,profile='Q2-SIZESEPARATE',sourceProfile='populated',sourceKnown=dict(OLD),expectedKnown=dict(OLD),
      sourceInfoPresent=True,expectedInfoPresent=True,private=dict(PRIVATE),
      media=[[0,0,400,500],list(BOX),[0,0,400,500]],crop=[[0,0,400,500],list(BOX),[0,0,400,500]],selected=[2,0]))
ALL_IDS = [r['caseID'] for r in POSITIVE_PLAN]
PLAN_BY_ID = {r['caseID']:r for r in POSITIVE_PLAN}
METHODS = tuple(dict.fromkeys(r['method'] for r in POSITIVE_PLAN))
POSITIVE_VIEWS_PLANNED = len(POSITIVE_PLAN) * len(VIEWS)  # 180 each side


def meta_id(field,profile='POPULATED-TO-CHANGED-NONEMPTY'):
    return 'Q2-META-'+field.upper()+'-'+profile


def control_row(kind,case,predicate,prefix,visual='IDENTICAL',variant=None):
    return dict(controlID=kind,caseID=case,predicate=predicate,reasonPrefix=prefix,
                requiredRGB=visual,sourceVariant=variant)


# Finite controls are fixed before parsing candidates. An invalid constructor,
# failed serialized normal, parser failure, or wrong detector is NEVER coverage.
NEGATIVE_PLAN = tuple(
 control_row(f'{f}-empty-to-{v}',meta_id(f,'POPULATED-TO-PRESENT-EMPTY'),'rawInfo',
             'INFO_KEYS:' if v=='absent' else 'INFO_STRING:')
 for f in FIELDS for v in ('absent','null')) + tuple(
 control_row(f'{f}-absent-to-empty',meta_id(f,'POPULATED-TO-ABSENT'),'rawInfo','INFO_KEYS:')
 for f in FIELDS) + tuple(
 control_row(f'{f}-scalar-changed',meta_id(f),'rawInfo','INFO_VALUE:') for f in FIELDS) + (
 control_row('drop-other-known-Author',meta_id('Title'),'rawInfo','INFO_KEYS:'),
 control_row('drop-other-known-Subject',meta_id('Title'),'rawInfo','INFO_KEYS:'),
 control_row('drop-other-known-Keywords',meta_id('Title'),'rawInfo','INFO_KEYS:'),
 *tuple(control_row('drop-private-'+k,meta_id('Title'),'rawInfo','INFO_KEYS:') for k in PRIVATE),
 control_row('unwanted-ModDate',meta_id('Title'),'rawInfo','INFO_KEYS:'),
 control_row('NoInfo-extra-Producer',meta_id('Title','NOINFO-ABSENT-TO-POPULATED'),'rawInfo','INFO_KEYS:'),
 control_row('Keywords-delimiter-loss',meta_id('Keywords'),'rawInfo','INFO_VALUE:'),
 control_row('Keywords-empty-token-loss',meta_id('Keywords'),'rawInfo','INFO_VALUE:'),
 control_row('Keywords-backslash-loss',meta_id('Keywords'),'rawInfo','INFO_VALUE:'),
 control_row('retained-Keywords-scalar-loss',meta_id('Title'),'rawInfo','INFO_VALUE:'),
 control_row('source-whole-page-paint',meta_id('Title'),'paint','PAINT_LITERAL:','DIFFERENT'),
 control_row('unselected-blue-path',meta_id('Title'),'paint','PAINT_LITERAL:','DIFFERENT'),
 control_row('unselected-encoded-comment',meta_id('Title'),'retainedGraph','STORED_ENCODED_BYTES:'),
 control_row('leaf-missing-Parent',meta_id('Title'),'retainedGraph','PAGE_OWNERSHIP_MISSING_PARENT:'),
 control_row('leaf-wrong-Parent-reference',meta_id('Title'),'retainedGraph','PAGE_OWNERSHIP_PARENT_IDENTITY:'),
 control_row('leaf-value-equal-orphan-Parent',meta_id('Title'),'retainedGraph','PAGE_OWNERSHIP_PARENT_IDENTITY:'),
 control_row('form-cross-page-alias-split',meta_id('Title'),'retainedGraph','GLOBAL_ALIAS:'),
 control_row('font-cross-page-alias-split',meta_id('Title'),'retainedGraph','GLOBAL_ALIAS:'),
 control_row('alias-merge-distinct-original-classes',meta_id('Title'),'retainedGraph','GLOBAL_ALIAS_MERGE:', 'UNQUALIFIED'),
 control_row('unused-form-encoded-only-recompression',meta_id('Title'),'retainedGraph','STORED_ENCODED_BYTES:'),
 control_row('unused-form-private',meta_id('Title'),'retainedGraph','STRING_BYTES:'),
 control_row('unused-form-Filter',meta_id('Title'),'retainedGraph','ARRAY_SHAPE:'),
 control_row('unused-form-nonnull-DecodeParms',meta_id('Title'),'retainedGraph','DICTIONARY_KEYS:'),
 control_row('source-real-params-removed',meta_id('Title'),'retainedGraph','DICTIONARY_KEYS:',variant='realParams'),
 control_row('source-real-params-modified',meta_id('Title'),'retainedGraph','NUMBER_VALUE:',variant='realParams'),
 control_row('source-absent-params-added-null',meta_id('Title'),'retainedGraph','DICTIONARY_KEYS:',variant='absentParams'),
 control_row('source-private-null-removed',meta_id('Title'),'retainedGraph','DICTIONARY_KEYS:',variant='privateNull'),
 control_row('crop-wrong-origin','Q2-CROPONLY','geometry','GEOMETRY:','DIFFERENT'),
 control_row('crop-wrong-size','Q2-CROPONLY','geometry','GEOMETRY:','DIFFERENT'),
 control_row('crop-MediaBox-changed','Q2-CROPONLY','geometry','GEOMETRY:','IDENTICAL'),
 control_row('crop-unselected-page','Q2-CROPONLY','geometry','GEOMETRY:','DIFFERENT'),
 control_row('crop-no-effect','Q2-CROPONLY','geometry','GEOMETRY:','DIFFERENT'),
 control_row('size-MediaBox-only','Q2-SIZESEPARATE','geometry','GEOMETRY:','DIFFERENT'),
 control_row('size-CropBox-only','Q2-SIZESEPARATE','geometry','GEOMETRY:','DIFFERENT'),
 control_row('size-scaled-content','Q2-SIZESEPARATE','paint','PAINT_LITERAL:','DIFFERENT'),
 control_row('size-no-extent','Q2-SIZESEPARATE','geometry','GEOMETRY:','DIFFERENT'),
 control_row('rotated-page',meta_id('Title'),'geometry','GEOMETRY:','DIFFERENT'),
 control_row('source-Kids-order',meta_id('Title'),'paint','PAINT_LITERAL:','DIFFERENT'),
 control_row('trailer-ID',meta_id('Title'),'retainedGraph','STRING_BYTES:'))
NATIVE_LOSS_PLAN = tuple(control_row('native-catalog-loss-'+r['caseID'],r['caseID'],
                        'retainedGraph','STRING_BYTES:') for r in POSITIVE_PLAN)
LIMITS = [
 'SOURCE_AUTHORED_UNRUN: source author executed no syntax, imports, consumer or native code.',
 'nativeOutcome=NOT_INFERRED; allQ2Accepted=false. Parent owns actual xcresult assessment.',
 'Only 30 current actual saved stages: 28 metadata, two geometry; not 30 command types.',
 'Final-PDF catalog controls are one sensitivity subtype each, not worker raw fault-case execution.',
 'Earlier raw native 1+36 cases are separate historical evidence, not new executions here.',
 'pypdf/Poppler extract empty PAGE text; metadata Unicode lives in Info, never page glyph coverage.',
 'Numeric values are parser values: no lexical numeric preservation claim after pypdf discards tokens.',
 'Strings: selected request uses decoded PDF text semantics; retained strings require original payload bytes too.',
 'Source variants are QA-only graphs, never actual native inputs or SDK mutation receipts.',
 'Alias merge is UNQUALIFIED: this source has one Form class and one different-type Font class; no suitable two value-equal original classes.',
 '72/144 dpi pinned Poppler CropBox exact full RGB is finite renderer evidence, with no masks/tolerance/ROI.',
 'Publisher/worker private identity/epoch receipts are NOT_EXPOSED; lifecycle facts remain receipt observations.',
 'No UI/TCC/release/privacy/signature/permission/cancel/deadline or entire T038 acceptance inferred.']


class Refused(ValueError):
    pass


def need(ok,message):
    if not ok:raise Refused(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def json_load(data):
    def pairs(items):
        result={}
        for k,v in items:
            need(k not in result,'DUPLICATE_JSON_KEY');result[k]=v
        return result
    def bad(_):raise Refused('NONFINITE_JSON')
    return json.loads(data,object_pairs_hook=pairs,parse_constant=bad)


def safe(path,base=EVIDENCE,exists=True):
    p=Path(path)
    need('..' not in p.parts,'PATH_TRAVERSAL')
    p=Path(os.path.abspath(p))
    for q in (p,*p.parents):need(not q.is_symlink(),'DATA_OUTPUT_SYMLINK:'+str(q))
    resolved=p.resolve(strict=exists)
    need(resolved.is_relative_to(base.resolve()) and resolved!=base.resolve(),'OWNED_PATH_REQUIRED')
    return resolved


def read(path,base=EVIDENCE,cap=CAP):
    p=safe(path,base)
    before=p.stat()
    fd=os.open(p,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC)
    try:
        current=os.fstat(fd)
        need(stat.S_ISREG(current.st_mode) and 0<current.st_size<=cap,'INPUT_BOUND')
        data=b''
        while len(data)<=cap:
            chunk=os.read(fd,min(65536,cap+1-len(data)))
            if not chunk:break
            data+=chunk
        after=os.fstat(fd)
        key=lambda s:(s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns)
        need(key(before)==key(current)==key(after) and len(data)==after.st_size,'READ_RACE')
        return data
    finally:os.close(fd)


def put(path,data):
    p=safe(path,exists=False)
    need(0<len(data)<=PIN_CAP,'OUTPUT_BOUND')
    fd=os.open(p,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW|os.O_CLOEXEC,0o600)
    try:
        os.fchmod(fd,0o600)
        with os.fdopen(fd,'wb',closefd=False) as f:f.write(data)
    finally:os.close(fd)
    return dict(path=str(p.relative_to(ROOT)),bytes=len(data),sha256=sha(data))


def dump(path,value):
    return put(path,(json.dumps(value,indent=2,sort_keys=True,allow_nan=False)+'\n').encode())


def directory(path):
    p=safe(path,exists=False);p.mkdir(mode=0o700,parents=False,exist_ok=False);return p


def load(path,cap=CAP):
    return json_load(read(path,cap=cap))


def pin_set(path,expected):
    data=read(path,cap=PIN_CAP);need(sha(data)==expected,'PIN_MANIFEST_SHA:'+path.name)
    return json_load(data)


def verify_fact(rel,fact,code=False):
    need(isinstance(rel,str) and not Path(rel).is_absolute() and '..' not in Path(rel).parts,'PIN_PATH')
    p=ROOT/rel;s=p.lstat()
    need(stat.S_IMODE(s.st_mode)==fact['mode'],'PIN_PERMISSION:'+rel)
    for parent in p.parents:need(not parent.is_symlink(),'PIN_PARENT_SYMLINK:'+rel)
    if fact['kind']=='symlink':
        need(code and p.is_symlink() and str(p.readlink())==fact['linkText'],'EXACT_CODE_LINK:'+rel)
        target=p.resolve(strict=True)
        need(str(target)==fact['canonicalTarget'] and target.is_relative_to(ROOT) and target.is_file(),
             'EXACT_CODE_LINK_TARGET:'+rel)
        need(sha(target.read_bytes())==fact['targetSHA256'],'SEPARATE_CODE_TARGET_SHA:'+rel)
    else:
        need(stat.S_ISREG(s.st_mode) and not p.is_symlink() and s.st_size==fact['bytes'],'PIN_FILE:'+rel)
        need(sha(p.read_bytes())==fact['sha256'],'PIN_SHA:'+rel)


def configure():
    """No consumer module is loaded before unchanged check_toolchain succeeds."""
    need(sys.flags.isolated==1,'ISOLATED_INTERPRETER_REQUIRED')
    interpreter=ROOT/'.hermes/qa-tools/bin/python'
    need(Path(sys.executable).absolute()==interpreter.absolute() and interpreter.resolve()==PYTHON_REALPATH and
         sha(interpreter.read_bytes())==PYTHON_SHA,'PINNED_EXISTING_INTERPRETER')
    pins=pin_set(AUTHOR/'metadata/current-source249.json',SOURCE_PINS_SHA)
    frozen_data=read(ROOT/'.scratch/t038-metadata-geometry-review-frozen/hashes.json',ROOT)
    need(sha(frozen_data)==FROZEN_SHA,'FROZEN249_SEAL')
    frozen=json_load(frozen_data)
    need(len(pins)==len(frozen)==249 and set(pins)==set(frozen),'CURRENT249_DENOMINATOR')
    need(sum(p.startswith('Native/') for p in pins)==244 and sum(f['kind']=='symlink' for f in pins.values())==18,
         'CURRENT244_NATIVE_18_CODE_LINKS')
    for rel,fact in pins.items():
        verify_fact(rel,fact,code=True)
        need(frozen[rel]==fact.get('sha256',fact.get('targetSHA256')),'CURRENT_FROZEN_HASH')
    gate=ROOT/'Tests/Tools/verify-output.py';lock_path=gate.with_name('toolchain-lock.json')
    need(sha(read(gate,ROOT))==GATE_SHA and sha(read(lock_path,ROOT,cap=PIN_CAP))==LOCK_SHA,'UNCHANGED_TOOLCHAIN_GATE')
    lock=runpy.run_path(str(gate),run_name='metadata_geometry_existing_toolchain_gate')['check_toolchain']()
    # No namespace patching, changing helper globals, new dependency, or old gate rewrite.
    from pypdf import overwrite_configuration
    from PIL import Image
    overwrite_configuration(maximum_declared_stream_length=CAP,array_based_stream_maximum_output_length=CAP,
        array_maximum_element_count=512,dictionary_maximum_element_count=128,zlib_maximum_output_length=CAP,
        zlib_maximum_recovery_input_length=CAP,stream_decoding_work_maximum_length=8*CAP,
        stream_parsing_work_maximum_count=16000,stream_filters_maximum_length=4,
        page_tree_maximum_depth=8,page_tree_maximum_entries=128,page_tree_maximum_page_entries=512,
        image_maximum_buffer_size=CAP,jbig2dec_binary=None,disable_legacy_handling=True)
    Image.MAX_IMAGE_PIXELS=1000*1000
    os.umask(0o077)
    soft,hard=resource.getrlimit(resource.RLIMIT_FSIZE)
    resource.setrlimit(resource.RLIMIT_FSIZE,(min(hard,16*CAP) if hard!=resource.RLIM_INFINITY else 16*CAP,hard))
    return lock


def roles_for(plans):
    roles={'declared-plan':'json','partial-or-final-summary':'json'}
    for row in plans:
        for role in ('SOURCE-R0','CANONICAL','PUBLISHED','ORACLE-LOSS-UNPUBLISHED-catalog'):roles[row['caseID']+'-'+role]='pdf'
        for role in ('literal-intent','SOURCE-R0-observation','canonical-observation','published-fresh-reopen-observation','receipt'):
            roles[row['caseID']+'-'+role]='json'
    return roles


def read_manifest(path):
    path=safe(path)
    need(path==CORPUS/'manifest.json' and sha(read(path))==MANIFEST_SHA,'EXACT_CURRENT_MANIFEST')
    records=load(path);need(isinstance(records,list) and len(records)==6,'SIX_METHODS')
    pins=pin_set(AUTHOR/'metadata/corpus-pins.json',CORPUS_PINS_SHA)
    need({str(p.relative_to(ROOT)) for p in CORPUS.iterdir()}==set(pins),'EXACT_CORPUS_PATH_SET')
    for rel,fact in pins.items():verify_fact(rel,fact)
    seen,methods,inventory=set(),{},[]
    for record in records:
        need(set(record)=={'testIdentifier','testIdentifierURL','attachments'},'METHOD_SCHEMA')
        method=record['testIdentifier']
        need(method in METHODS and method not in methods,'CLOSED_METHOD_IDS')
        need(record['testIdentifierURL'].endswith(method.removesuffix('()')),'METHOD_URL_BINDING')
        plans=[r for r in POSITIVE_PLAN if r['method']==method];expected=roles_for(plans);mapped={}
        need(len(record['attachments'])==len(expected),'EXACT_METHOD_ROLE_COUNT')
        for att in record['attachments']:
            need(set(att)=={'configurationName','deviceId','deviceName','exportedFileName','isAssociatedWithFailure',
                'suggestedHumanReadableName','timestamp'},'ATTACHMENT_SCHEMA')
            name=att['exportedFileName']
            need(re.fullmatch(r'[0-9A-F-]{36}\.(pdf|json)',name) is not None and name not in seen and
                 att['isAssociatedWithFailure'] is False,'UNIQUE_SUCCESS_ATTACHMENT')
            seen.add(name)
            human=att['suggestedHumanReadableName'];prefix='T038-metadata-geometry-'
            need(human.startswith(prefix),'ATTACHMENT_PREFIX')
            split=human[len(prefix):].split('_0_');need(len(split)==2,'ATTACHMENT_ROLE')
            role=split[0];need(role in expected and role not in mapped,'CLOSED_ROLES')
            ext=expected[role]
            need(re.fullmatch(r'[0-9A-F-]{36}\.'+ext,split[1]) is not None and name.endswith('.'+ext),'ROLE_EXTENSION')
            p=CORPUS/name;data=read(p);fact=pins[str(p.relative_to(ROOT))]
            need(sha(data)==fact['sha256'] and len(data)==fact['bytes'],'ROLE_BYTES')
            mapped[role]=p;inventory.append(dict(method=method,role=role,path=str(p.relative_to(ROOT)),sha256=sha(data),bytes=len(data)))
        need(set(mapped)==set(expected),'MISSING_ROLE');methods[method]=mapped
    need(len(methods)==6 and len(seen)==282 and len(pins)==283,'CURRENT_CORPUS_282_ROLES_PLUS_MANIFEST')
    return methods,inventory


def expected_info(row,original=False):
    return {**(row['sourceKnown'] if original else row['expectedKnown']),**row['private']}


def intent_check(row,intent):
    wanted=dict(caseID=row['caseID'],baseQ2ID=row['baseQ2ID'],fieldName=row['field'] or 'NOT_APPLICABLE',
        profileID=row['profile'],sourceProfile=row['sourceProfile'],sourceInfoPresent=row['sourceInfoPresent'],
        sourceKnownDecodedScalars=row['sourceKnown'],expectedInfoPresent=row['expectedInfoPresent'],
        expectedCompleteInfoKeys=sorted(expected_info(row)),expectedKnownDecodedScalars=row['expectedKnown'],
        expectedCompleteInfoEndState=expected_info(row),privateInfoIntent=row['private'],
        expectedAbsentKeys=[f for f in FIELDS if f not in row['expectedKnown']]+['ModDate'],
        keywordArrayWhenSelectedPopulated=KEYWORD_ITEMS,keywordScalarWhenSelectedPopulated=TARGET['Keywords'],
        selectedPhysicalPageOrder=[3,1] if row['selected'] else [],deltaAffectedPageOrdinals=row['selected'],
        expectedRawPDFMediaBoxes=row['media'],expectedRawPDFCropBoxes=row['crop'],
        originalBlueRectanglesXYWH=[list(r) for r in BLUE],geometryScaling='NONE; original content coordinates and encoded streams must stay exact',
        nativeOutcome='NOT_INFERRED',allQ2Accepted=False,role='LITERAL_INTENT_BEFORE_CANDIDATE',schemaVersion=1)
    for k,v in wanted.items():need(intent.get(k)==v,'SOURCE_INTENT:'+row['caseID']+':'+k)
    for key,boxes in [('expectedMediaBoxes',row['media']),('expectedCropBoxes',row['crop'])]:
        need(intent[key]==[[b[0],b[1],b[2]-b[0],b[3]-b[1]] for b in boxes],'SOURCE_INTENT:'+key)
    return wanted


def receipts(row,roles):
    """Evidence binding, explicitly not an independent native outcome receipt."""
    cid=row['caseID'];path=lambda role:roles[cid+'-'+role]
    intent_check(row,load(path('literal-intent')))
    rec=load(path('receipt'));intent_check(row,rec['literalIntent'])
    need(rec['caseID']==cid and rec['allQ2Accepted'] is False and rec['nativeOutcome']=='NOT_INFERRED','RECEIPT_SCOPE')
    source,canonical,published,loss=(read(path(k)) for k in ('SOURCE-R0','CANONICAL','PUBLISHED','ORACLE-LOSS-UNPUBLISHED-catalog'))
    sh,ch,ph=sha(source),sha(canonical),sha(published)
    need(canonical==published and canonical!=source and ch==ph==rec['canonicalSHA256']==rec['publicationSHA256']==rec['reopenedSHA256'],
         'CANONICAL_PUBLICATION_FRESH_HASH')
    need(sh==rec['sourceSHA256']==rec['sourceSHA256After'] and len(source)==rec['sourceByteCount'] and
         len(canonical)==rec['canonicalByteCount']==rec['publicationByteCount'],'SOURCE_AND_STAGE_BYTES')
    need(rec['sourceMode']==rec['finalSourceMode']==0o400 and rec['ownedRootMode']==0o700 and rec['publicationFileMode']==0o600,
         'RECEIPT_PRIVATE_MODES')
    request=rec['actualCommandRequest'];delta=rec['actualDelta'];revision=rec['actualCommitRevision']
    before=rec['R0'];current=rec['committedContext'];fresh=rec['freshReopenContext']
    need(request['expectedRevisionID']==before['revisionID'] and request['sessionID']==before['sessionID'] and
         rec['actualCurrentCommandBinding']==dict(sessionID=before['sessionID'],revisionID=before['revisionID']),'CURRENT_REQUEST_BINDING')
    need(revision['parentRevisionID']==before['revisionID'] and revision['revisionID']==current['revisionID'] and
         revision['triggeringOperationID']==request['operationID'] and revision['verificationState']=='verified' and
         revision['contentHash']==ch and revision['byteCount']==len(canonical),'VERIFIED_COMMIT_RECEIPT')
    need(delta['baseRevisionID']==delta['undoRevisionID']==before['revisionID'] and delta['newRevisionID']==current['revisionID'] and
         delta['affectedPageIDs']==[before['currentPageIDs'][i] for i in row['selected']] and
         delta['affectedResourceIDs']==[] and delta['warnings']==[] and delta['preservationReport']['lost']==[],'DELTA_INFO_DOCUMENT_SCOPE')
    expected_preserved={'pageOrder','text','images','annotations','forms','links','permissions'}
    if row['field'] is None:expected_preserved.add('metadata')
    need(set(delta['preservationReport']['preserved'])==expected_preserved,'DELTA_PRESERVATION')
    command=request['command']['content']['command']
    options=rec['actualPresentationOptions']
    if row['field']:
        known=row['expectedKnown'];rawkw=known.get('Keywords')
        kws=None if rawkw is None else ([] if rawkw=='' else (KEYWORD_ITEMS if row['field']=='Keywords' and rawkw==TARGET['Keywords'] else [rawkw]))
        expected_fields={f.lower():known[f] for f in FIELDS if f!='Keywords' and f in known}
        if kws is not None:expected_fields['keywords']=kws
        need(command==dict(setMetadata=dict(fields=expected_fields)) and options=={} and rec['requestKnownEndState']==known,
             'FULL_FOUR_FIELD_REQUEST')
        expected_facts={k:known.get(k) for k in FIELDS if k!='Keywords'}
        expected_facts.update({'Keywords-array-intent':kws,'Keywords-decoded-scalar':rawkw})
        need(rec['actualRequestAllFourKnownFields']==expected_facts,'KEYWORDS_EXACT_ARRAY_SCALAR_REQUEST')
    else:
        b=row['crop'][0];rect=dict(x=b[0],y=b[1],width=b[2]-b[0],height=b[3]-b[1])
        need(command==dict(setPageCrop=dict(cropBox=rect,pageIDs=[before['currentPageIDs'][i] for i in (2,0)])), 'GEOMETRY_CURRENT_REQUEST')
        need(options==({'mediaBox':dict(x=0,y=0,width=400,height=500)} if cid=='Q2-SIZESEPARATE' else {}),'DISTINCT_MEDIA_OPTION')
    need(rec['signatureWarningPresent'] is False,'PREPARED_UNSIGNED_SOURCE')
    need(rec['save']['savedOutputRevisionID']==current['revisionID'] and rec['save']['dirty'] is False and
         rec['save']['role']=='outputWrite' and rec['save']['bookmarkBytes']==0,'NEW_COPY_SAVE_RECEIPT')
    need(fresh['sessionID']!=current['sessionID'] and fresh['revisionID']!=current['revisionID'] and
         fresh['canonicalSHA256']==ch and fresh['byteCount']==len(published),'FRESH_ORDINARY_OPEN_RECEIPT')
    need(rec['originalCurrentAfterPublicationAndFreshReopen']['canonicalSHA256']==ch,'EDITOR_CURRENT_RETAINED')
    for ctx,digest in [(before,sh),(current,ch),(fresh,ch)]:
        need(ctx['canonicalSHA256']==digest and len(ctx['currentPageIDs'])==3 and len(ctx['tiles'])==3,'ALL_THREE_ADMISSION_BINDING')
        for i,tile in enumerate(ctx['tiles']):
            need(tile['physicalPage']==i+1 and tile['pageID']==ctx['currentPageIDs'][i] and
                 tile['boundRevision']==dict(contentHash=digest,revisionID=ctx['revisionID']),'TILE_BINDING_NOT_FIDELITY')
        client=ctx['clientAtSerialBoundary']
        need(all(client[k]==0 for k in ('pendingJobCount','ownedHandleCount','activeConnectionCount')),'IDLE_RECEIPT')
    hist=rec['history']
    need(hist['undoSHA256']==hist['actualSourceSHA256']==sh and hist['redoSHA256']==hist['actualCanonicalSHA256']==ch and
         hist['undoRevision']==before['revisionID'] and hist['redoRevision']==current['revisionID'] and
         hist['implicitRollbackReplay'] is False,'EXACT_HISTORY_RECEIPT')
    for k in ('priorHandleAfterCommit','commitHandleAfterUndo','originalHandleStillRetiredAtSameR0','undoHandleAfterRedo','oldCommitHandleStillRetiredAtSameR1'):
        need(rec[k]=='revisionConflict','HANDLE_RETIREMENT_RECEIPT:'+k)
    for key,expected_codes in [('prewriteNoOverwrite',{'existingOwnedCollision':'nameCollision','originalSource':'nameCollision','sourceSymlinkAlias':'nameCollision'}),
                               ('duplicateActualNewCopyRefusal',{'alreadyPublishedCopy':'nameCollision'})]:
        x=rec[key];need(x['codes']==expected_codes and x['beforeOwnedInventory']==x['afterOwnedInventory'] and
            x['currentSessionAndCanonicalBytesUnchanged'] is True and x['countedPositiveCases']==0,'NO_OVERWRITE_RECEIPT')
    stale=rec['genericStaleBindingControl']
    need(stale['actualRefusalCode']=='revisionConflict' and stale['beforeOwnedInventory']==stale['afterOwnedInventory'] and
         stale['beforeClient']==stale['afterClient'] and stale['currentHandleAndMetadataUnchanged'] is True and
         stale['countedPositiveCases']==0,'GENERIC_HOST_BINDING_RECEIPT_NOT_INNER_TOKEN')
    need(all(rec['finalClient'][k]==0 for k in ('pendingJobCount','ownedHandleCount','activeConnectionCount')),'FINAL_IDLE_RECEIPT')
    for role,digest,size in [('SOURCE-R0-observation',sh,len(source)),('canonical-observation',ch,len(canonical)),
                            ('published-fresh-reopen-observation',ch,len(published))]:
        obs=load(path(role));need(obs['sha256']==digest and obs['byteCount']==size,'OBSERVATION_BYTES')
        need(len(obs['geometry'])==3 and obs['pageText']==['','',''],'OBSERVATION_DENOMINATOR')
        actual=raw_info(reader(path('SOURCE-R0' if role=='SOURCE-R0-observation' else 'PUBLISHED')),row,
                        original=role=='SOURCE-R0-observation')
        native_info=dict(present=actual['present'],known=actual['known'],
            completeRawObjectRoles={k:'string:'+v['payloadHex'] for k,v in actual['completeScalarRoles'].items()})
        need(obs['info']==native_info,'OBSERVATION_ALL_RAW_INFO_ROLES')
        need(rec['metadataRawBefore' if role=='SOURCE-R0-observation' else 'metadataRawAfter']==native_info,
             'RECEIPT_COMPLETE_RAW_INFO_ROLE_BINDING')
    pair=rec['pairedCatalogLossControl']
    need(len(loss)==len(canonical) and sum(a!=b for a,b in zip(loss,canonical))==1 and
         pair['originalCanonicalSHA256']==ch and pair['alteredCopySHA256']==sha(loss) and pair['changedByteCount']==1 and
         pair['positiveSavedCaseCount']==0 and canonical.count(b'(catalog)')==1 and
         loss==canonical.replace(b'(catalog)',b'(catal0g)',1),'EXACT_UNPUBLISHED_NATIVE_LOSS_BYTES')
    return dict(caseID=cid,sourceSHA256=sh,publishedSHA256=ch,canonicalEquality=True,
        freshReopenSHA256=ch,sourceBeforeAfterEqual=True,receiptObserved=True,nativeOutcome='NOT_INFERRED',
        privatePublisherReceipt='NOT_EXPOSED',workerIdentity='NOT_EXPOSED',allQ2Accepted=False)


def summaries(methods):
    for method,roles in methods.items():
        plans=[r for r in POSITIVE_PLAN if r['method']==method];ids=[r['caseID'] for r in plans]
        declared=load(roles['declared-plan']);summary=load(roles['partial-or-final-summary'])
        need(declared['plannedAll30OrderedCaseIDs']==summary['plannedAll30OrderedCaseIDs']==ALL_IDS and
             declared['allQ2Accepted'] is False and summary['allQ2Accepted'] is False,'ORDERED_DECLARED_30')
        need(len(declared['methodPlans'])==len(plans),'METHOD_PLAN_COUNT')
        for row,intent in zip(plans,declared['methodPlans']):intent_check(row,intent)
        need(summary['nativeTestIdentifier']=='LDUPdfTests/'+method and summary['plannedMethodCaseIDs']==ids and
             summary['completedMethodPublicationAndReopenIDs']==ids and summary['completedPubCount']==len(ids) and
             summary['actualPublicationCountIncludingLaterFailedReadback']==len(ids) and summary['remainingMethodCaseIDs']==[] and
             summary['unrunMethodCaseIDs']==[] and len(summary['stageReceipts'])==len(ids),'SUMMARY_30_STAGE_RECEIPTS')
        for row,rec in zip(plans,summary['stageReceipts']):
            need(rec==load(roles[row['caseID']+'-receipt']),'SUMMARY_INDIVIDUAL_RECEIPT_EQUALITY')
            need(rec['allPriorOwnedOriginalsAndCopiesChecked']==2*(ids.index(row['caseID'])+1),'ALL_PRIOR_OWNED_COPIES_RECEIPT')


def deref(value):
    from pypdf.generic import IndirectObject
    return value.get_object() if isinstance(value,IndirectObject) else value


def raw(dictionary,key):
    dictionary=deref(dictionary)
    return dictionary.raw_get(key) if hasattr(dictionary,'raw_get') else dictionary[key]


def refkey(value):
    from pypdf.generic import IndirectObject
    need(isinstance(value,IndirectObject),'INDIRECT_REFERENCE_REQUIRED')
    return value.idnum,value.generation


def reader(path):
    """Parse only; never flatten pages before raw /Parent ownership inspection."""
    from pypdf import PdfReader
    data=read(path)
    need(data.startswith(b'%PDF-1.') and data.rstrip().endswith(b'%%EOF'),'PDF_MAGIC_EOF')
    need(data.count(b'%%EOF')==1 and b'/ObjStm' not in data and b'/XRef' not in data,'CLOSED_CLASSIC_SINGLE_REVISION')
    with warnings.catch_warnings():
        warnings.simplefilter('error')
        pdf=PdfReader(io.BytesIO(data),strict=True)
        need(not pdf.is_encrypted and '/Encrypt' not in pdf.trailer and '/Prev' not in pdf.trailer,'UNENCRYPTED_NONINCREMENTAL')
        need(0<int(pdf.trailer['/Size'])<=128 and sum(len(v) for v in pdf.xref.values())<=128 and not pdf.xref_objStm,'XREF_BOUND')
        return pdf


# Source-ported from immutable PRES595f, no runtime import or namespace patch.
def page_ownership(pdf,check_parents=True):
    """Walk RAW forward-owned objects, never flattened/inherited page copies.

    check_parents=False is only the adversary constructor inspection: it proves
    the forward tree stayed intact while permitting inspection of a bad backlink.
    The retainedGraph predicate always checks both complete ownership trees.
    """
    from pypdf.generic import IndirectObject,DictionaryObject,ArrayObject,NameObject,NumberObject
    catalog_ref = pdf._root_object.indirect_reference if hasattr(pdf,'_root_object') else raw(pdf.trailer,'/Root')
    need(isinstance(catalog_ref,IndirectObject) and catalog_ref.pdf is pdf,'PAGE_OWNERSHIP_CATALOG_REFERENCE')
    catalog = deref(catalog_ref)
    need(isinstance(catalog,DictionaryObject) and catalog.get('/Type')=='/Catalog' and '/Pages' in catalog,
         'PAGE_OWNERSHIP_CATALOG')
    root = raw(catalog,'/Pages')
    seen,physical,active,nodes,leaves = set(),set(),set(),[],[]

    def own_ref(value,path):
        need(isinstance(value,IndirectObject) and value.pdf is pdf,
             'PAGE_OWNERSHIP_OWN_INDIRECT:'+path)
        return refkey(value)

    def walk(reference,parent,path,depth):
        need(depth<=8 and len(nodes)<128,'PAGE_OWNERSHIP_BOUND:'+path)
        key = own_ref(reference,path)
        need(key not in active,'PAGE_OWNERSHIP_CYCLE:'+path)
        need(key not in seen,'PAGE_OWNERSHIP_DUPLICATE_OR_MULTIPARENT:'+path)
        obj = deref(reference)
        need(isinstance(obj,DictionaryObject) and len(obj)<=128,'PAGE_OWNERSHIP_NODE:'+path)
        need(id(obj) not in physical,'PAGE_OWNERSHIP_PHYSICAL_ALIAS:'+path)
        seen.add(key);physical.add(id(obj));active.add(key)
        typ = raw(obj,'/Type') if '/Type' in obj else None
        need(isinstance(typ,NameObject) and typ in ('/Pages','/Page'),'PAGE_OWNERSHIP_TYPE:'+path)
        if parent is None:
            need(typ=='/Pages' and '/Parent' not in obj,'PAGE_OWNERSHIP_ROOT_ROLE:'+path)
            actual_parent = None
        else:
            actual_parent = raw(obj,'/Parent') if '/Parent' in obj else None
            if check_parents:
                need(actual_parent is not None,'PAGE_OWNERSHIP_MISSING_PARENT:'+path)
                need(own_ref(actual_parent,path+'/Parent')==refkey(parent),
                     'PAGE_OWNERSHIP_PARENT_IDENTITY:'+path)
        row = dict(path=path,type=str(typ),reference=list(key),
                   expectedParent=list(refkey(parent)) if parent is not None else None,
                   actualParent=list(refkey(actual_parent)) if isinstance(actual_parent,IndirectObject) else None,
                   parentIdentityChecked=check_parents or parent is None)
        nodes.append((reference,obj,row))
        if typ=='/Pages':
            need('/Kids' in obj and '/Count' in obj,'PAGE_OWNERSHIP_BRANCH_FIELDS:'+path)
            kids = deref(raw(obj,'/Kids'));count = raw(obj,'/Count')
            need(isinstance(kids,ArrayObject) and 0<len(kids)<=128 and
                 isinstance(count,NumberObject) and 0<int(count)<=3,'PAGE_OWNERSHIP_KIDS_COUNT:'+path)
            row['kids'] = [list(own_ref(k,path+'/Kids')) for k in kids]
            start = len(leaves)
            for i,kid in enumerate(kids):walk(kid,reference,path+'/'+str(i),depth+1)
            need(len(leaves)-start==int(count),'PAGE_OWNERSHIP_DESCENDANT_COUNT:'+path)
            row['count'] = int(count)
        else:
            need('/Kids' not in obj and '/Count' not in obj,'PAGE_OWNERSHIP_LEAF_ROLE:'+path)
            # This is the closed physical three-page corpus, not inherited-page
            # qualification. Demand its own visual/content/resource entries.
            need(all(k in obj for k in ('/Contents','/Resources','/MediaBox')),
                 'PAGE_OWNERSHIP_PHYSICAL_PAGE_FIELDS:'+path)
            need(len(leaves)<3,'PAGE_OWNERSHIP_LEAF_BOUND:'+path)
            row['physicalOrdinal'] = len(leaves)
            leaves.append((reference,obj))
        active.remove(key)

    walk(root,None,'root',0)
    need(len(leaves)==3,'PAGE_OWNERSHIP_EXPECTED_THREE_PHYSICAL_PAGES')
    return dict(nodes=nodes,leaves=leaves,evidence=dict(
        scope='RAW_CATALOG_FORWARD_TREE_PHYSICAL_OWNERSHIP',
        effectiveCaps=dict(objects=128,pages=3,depth=8,nodeFields=128,kids=128),
        rootHasNoParent=True,allImmediateParentsChecked=check_parents,
        acyclic=True,noDuplicateLeavesOrMultipleParents=True,
        orderedPhysicalReferences=[list(refkey(r)) for r,_ in leaves],
        nodes=[row for _,_,row in nodes]))


class RetainedGraph:
    """One bidirectional source->candidate identity map for ALL retained roots.

    STREAM ONLY, AFTER exact stored bytes: source DecodeParms=null may become
    absent. Never project arbitrary null, real parameters, Filter or empty text.
    """
    def __init__(self,source,candidate):
        self.source,self.candidate = source,candidate
        self.left_tree,self.right_tree = page_ownership(source),page_ownership(candidate)
        shape = lambda tree:[(r['path'],r['type'],r.get('count'),len(r.get('kids',[])))
                             for _,_,r in tree['nodes']]
        need(shape(self.left_tree)==shape(self.right_tree),'PAGE_OWNERSHIP_FORWARD_TOPOLOGY')
        self.forward,self.backward,self.active = {},{},set()
        self.left_tree_refs,self.right_tree_refs = set(),set()
        self.tree_pairs = []
        for (a,_,ar),(b,_,br) in zip(self.left_tree['nodes'],self.right_tree['nodes']):
            x,y = refkey(a),refkey(b)
            self.forward[x],self.backward[y] = y,x
            self.left_tree_refs.add(x);self.right_tree_refs.add(y)
            self.tree_pairs.append(dict(path=ar['path'],source=list(x),candidate=list(y),
                sourceParent=ar['actualParent'],candidateParent=br['actualParent']))
        self.nodes,self.payload = 0,0
        self.projections,self.streams = [],[]

    def compare(self,a,b,path='$',depth=0):
        from pypdf.generic import (IndirectObject,StreamObject,DictionaryObject,ArrayObject,
            NullObject,NameObject,TextStringObject,ByteStringObject,BooleanObject)
        self.nodes += 1
        need(self.nodes<=12000 and depth<=24,'GRAPH_BOUND:'+path)
        if isinstance(a,IndirectObject) or isinstance(b,IndirectObject):
            need(isinstance(a,IndirectObject) and isinstance(b,IndirectObject),'REFERENCE_CLASS:'+path)
            x,y = refkey(a),refkey(b)
            need(a.pdf is self.source and b.pdf is self.candidate,'GRAPH_REFERENCE_DOCUMENT:'+path)
            if x in self.left_tree_refs or y in self.right_tree_refs:
                # Recursion cut only AFTER explicit forward/backlink proof.
                need(self.forward.get(x)==y and self.backward.get(y)==x,'PHYSICAL_PAGE_TREE_REFERENCE:'+path)
                return
            if x in self.forward:
                need(self.forward[x]==y and self.backward.get(y)==x,'GLOBAL_ALIAS:'+path)
                need(x not in self.active,'GRAPH_CYCLE:'+path)
                return
            need(y not in self.backward,'GLOBAL_ALIAS_MERGE:'+path)
            self.forward[x],self.backward[y] = y,x
            self.active.add(x)
            self.compare(a.get_object(),b.get_object(),path,depth+1)
            self.active.remove(x)
            return
        if isinstance(a,StreamObject) or isinstance(b,StreamObject):
            need(isinstance(a,StreamObject) and isinstance(b,StreamObject),'STREAM_CLASS:'+path)
            x,y = a._data,b._data
            need(isinstance(x,bytes) and isinstance(y,bytes) and max(len(x),len(y))<=CAP,'STORED_STREAM_BOUND')
            need(x==y,'STORED_ENCODED_BYTES:'+path) # BEFORE any dictionary projection.
            dx,dy = a.get_data(),b.get_data()
            need(dx==dy and max(len(dx),len(dy))<=CAP,'DECODED_STREAM_BYTES:'+path)
            self.payload += len(x)+len(y)+len(dx)+len(dy)
            need(self.payload<=16*CAP,'GRAPH_PAYLOAD_BOUND')
            ad,bd = dict(a),dict(b)
            if '/DecodeParms' in ad and isinstance(deref(ad['/DecodeParms']),NullObject) and '/DecodeParms' not in bd:
                del ad['/DecodeParms']
                self.projections.append(dict(path=path,rule='SOURCE_STREAM_NULL_TO_CANDIDATE_ABSENT_ONLY',encodedSHA256=sha(x)))
            self.streams.append(dict(path=path,storedSHA256=sha(x),storedBytes=len(x),decodedSHA256=sha(dx),decodedBytes=len(dx)))
            self.compare(ad,bd,path+'/dictionary',depth+1)
            return
        if isinstance(a,(DictionaryObject,dict)) or isinstance(b,(DictionaryObject,dict)):
            need(isinstance(a,(DictionaryObject,dict)) and isinstance(b,(DictionaryObject,dict)) and
                 set(a)==set(b) and len(a)<=128,'DICTIONARY_KEYS:'+path)
            for key in sorted(a,key=str):
                self.compare(raw(a,key),raw(b,key),path+'/'+str(key),depth+1)
            return
        if isinstance(a,(ArrayObject,list,tuple)) or isinstance(b,(ArrayObject,list,tuple)):
            need(isinstance(a,(ArrayObject,list,tuple)) and isinstance(b,(ArrayObject,list,tuple)) and
                 len(a)==len(b)<=512,'ARRAY_SHAPE:'+path)
            for i,(x,y) in enumerate(zip(a,b)):
                self.compare(x,y,path+'/'+str(i),depth+1)
            return
        if isinstance(a,(TextStringObject,ByteStringObject)):
            need(isinstance(b,(TextStringObject,ByteStringObject)) and a.original_bytes==b.original_bytes,'STRING_BYTES:'+path)
        elif isinstance(a,NameObject):
            need(isinstance(b,NameObject) and str(a)==str(b),'NAME:'+path)
        elif isinstance(a,NullObject) or a is None:
            need(isinstance(b,NullObject) or b is None,'NULL_VALUE:'+path)
        elif isinstance(a,BooleanObject):
            need(isinstance(b,BooleanObject) and a.value==b.value,'BOOLEAN_VALUE:'+path)
        elif isinstance(a,(int,float)):
            need(isinstance(b,(int,float)) and math.isfinite(float(a)) and math.isfinite(float(b)) and a==b,'NUMBER_VALUE:'+path)
        else:
            raise Refused('UNSUPPORTED_GRAPH_SCALAR:'+path)



def literal_source(profile):
    """Independent transcription of the closed ORIGINAL classic fixture, no SDK."""
    def b(s):return s.encode('ascii')
    def stream(data,fields=''):
        return b(f'<< /Length {len(data)} {fields} >>\nstream\n')+data+b'\nendstream'
    resource='/Resources << /Font << /Keep 11 0 R /KeepAlias 11 0 R >> /XObject << /Unused 10 0 R /Alias 10 0 R >> >>'
    def page(content):
        return b(f'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [0 0 300 400] /BleedBox [1 1 299 399] /TrimBox [2 2 298 398] /ArtBox [3 3 297 397] /Rotate 0 {resource} /Contents {content} 0 R >>')
    paint=[b('q 0 0 1 rg '+' '.join(map(str,r))+' re f Q\n') for r in BLUE]
    canary=b'q 0 1 0 rg 0 0 1 1 re f Q\n';n=len(canary)
    encoded=b'\x78\x01\x01'+n.to_bytes(2,'little')+(65535-n).to_bytes(2,'little')+canary+zlib.adler32(canary).to_bytes(4,'big')
    if profile=='noInfo':info=b'(unreachable-noninfo-canary)'
    else:
        known=source_known(profile)
        info=b('<< '+' '.join('/'+k+' ('+known[k]+')' for k in FIELDS)+
            ' /Creator (literal-author) /Producer (retained-producer) /CreationDate (D:20260101000000Z) /MetadataPrivate (info-kept) /PrivateInfo (private-canary) >>')
    objects=[b'<< /Type /Catalog /Pages 2 0 R /Lang (en) /T038Private << /Canary (catalog) >> >>',
        b'<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>',page(6),page(7),page(9),
        stream(paint[0]),stream(paint[1],'/DecodeParms null'),info,stream(paint[2]),
        stream(encoded,'/Type /XObject /Subtype /Form /BBox [0 0 1 1] /Resources << >> /Filter /FlateDecode /DecodeParms null /T038Private (encoded-unused)'),
        b'<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>']
    data=b'%PDF-1.7\n';offsets=[]
    for i,obj in enumerate(objects,1):
        offsets.append(len(data));data+=b(f'{i} 0 obj\n')+obj+b'\nendobj\n'
    start=len(data);data+=b(f'xref\n0 {len(objects)+1}\n0000000000 65535 f \n')
    for offset in offsets:data+=b(f'{offset:010d} 00000 n \n')
    data+=b(f'trailer\n<< /Size {len(objects)+1} /Root 1 0 R'+('' if profile=='noInfo' else ' /Info 8 0 R')+
        f' /ID [<0011223344556677> <8899AABBCCDDEEFF>] >>\nstartxref\n{start}\n%%EOF\n')
    return data


def info_dictionary(pdf):
    from pypdf.generic import DictionaryObject,IndirectObject
    if hasattr(pdf,'trailer'):
        if '/Info' not in pdf.trailer:return None
        ref=raw(pdf.trailer,'/Info')
    else:ref=pdf._info_obj
    if ref is None:return None
    need(isinstance(ref,IndirectObject) and ref.pdf is pdf,'INFO_INDIRECT_ROLE:')
    result=deref(ref);need(isinstance(result,DictionaryObject),'INFO_DICTIONARY_ROLE:')
    return result


def text_scalar(value,key):
    from pypdf.generic import TextStringObject,ByteStringObject
    from pypdf.generic._utils import decode_pdfdocencoding
    value=deref(value)
    need(isinstance(value,(TextStringObject,ByteStringObject)),'INFO_STRING:'+key)
    payload=value.original_bytes
    need(isinstance(payload,bytes) and len(payload)<=8192,'INFO_STRING_BOUND:'+key)
    if payload.startswith(b'\xfe\xff'):decoded=payload[2:].decode('utf-16-be','strict')
    elif payload.startswith(b'\xff\xfe'):decoded=payload[2:].decode('utf-16-le','strict')
    else:decoded=decode_pdfdocencoding(payload)
    if isinstance(value,TextStringObject):need(str(value)==decoded,'INFO_DECODER_AGREEMENT:'+key)
    return decoded,payload


def raw_info(pdf,row,original=False):
    expected=expected_info(row,original);present=row['sourceInfoPresent'] if original else row['expectedInfoPresent']
    info=info_dictionary(pdf)
    need((info is not None)==present,'INFO_PRESENCE:'+row['caseID'])
    if info is None:return dict(present=False,known={},completeScalarRoles={})
    need(set(info)=={'/'+k for k in expected},'INFO_KEYS:'+row['caseID'])
    roles={}
    for key,wanted in sorted(expected.items()):
        decoded,payload=text_scalar(raw(info,'/'+key),key)
        need(decoded==wanted,'INFO_VALUE:'+key)
        roles[key]=dict(role='string',decoded=decoded,payloadHex=payload.hex(),presence='PRESENT_EMPTY' if decoded=='' else 'PRESENT_NONEMPTY')
    return dict(present=True,known={k:roles[k]['decoded'] for k in FIELDS if k in roles},completeScalarRoles=roles)


def geometry(pdf,row,original=False):
    tree=page_ownership(pdf);facts=[]
    for i,(_,page) in enumerate(tree['leaves']):
        wanted_media=BOX if original else row['media'][i];wanted_crop=BOX if original else row['crop'][i]
        for key,wanted in [('/MediaBox',wanted_media),('/CropBox',wanted_crop),('/BleedBox',[1,1,299,399]),
                           ('/TrimBox',[2,2,298,398]),('/ArtBox',[3,3,297,397])]:
            need(key in page and [float(v) for v in deref(raw(page,key))]==wanted,'GEOMETRY:'+str(i)+key)
        need('/Rotate' in page and int(raw(page,'/Rotate'))==0,'GEOMETRY:'+str(i)+'/Rotate')
        facts.append(dict(physicalPage=i+1,media=list(wanted_media),crop=list(wanted_crop),rotation=0))
    return facts


def paint(pdf):
    from pypdf.generic import StreamObject,ContentStream
    # Forward order without backlink repair lets parent controls independently
    # measure unchanged paint, while retainedGraph separately rejects backlinks.
    tree=page_ownership(pdf,check_parents=False);facts=[]
    for i,(_,page) in enumerate(tree['leaves']):
        obj=deref(raw(page,'/Contents'));need(isinstance(obj,StreamObject),'PAINT_SINGLE_STREAM:')
        data=obj.get_data();literal=('q 0 0 1 rg '+' '.join(map(str,BLUE[i]))+' re f Q\n').encode('ascii')
        ops=ContentStream(raw(page,'/Contents'),pdf).operations
        expected_ops=[([],b'q'),([0,0,1],b'rg'),(list(BLUE[i]),b're'),([],b'f'),([],b'Q')]
        normalized=[([float(x) for x in args],op) for args,op in ops]
        need(normalized==expected_ops,'PAINT_LITERAL:'+str(i))
        # Exact decoded spelling is retained by retainedGraph; comment-only
        # mutants can pass the paint semantics while failing stored-byte proof.
        facts.append(dict(physicalPage=i+1,decodedSHA256=sha(data),literalDecodedBytes=(data==literal),
                          operations=[dict(operator=op.decode(),operands=a) for a,op in normalized]))
    return facts


def retained_graph(source,candidate,row,info_exception=True):
    graph=RetainedGraph(source,candidate) # raw immediate Parent identities FIRST
    graph.compare({k:v for k,v in source.trailer.items() if k not in ('/Size','/Root','/Info')},
                  {k:v for k,v in candidate.trailer.items() if k not in ('/Size','/Root','/Info')},'trailer')
    old_info,new_info=info_dictionary(source),info_dictionary(candidate)
    field=row['field'] if info_exception else None
    if old_info is None:
        need(new_info is None or field is not None,'INFO_UNDECLARED_CREATION:')
        if new_info is not None:need(set(new_info)=={'/'+field},'INFO_UNDECLARED_CREATION_KEYS:')
    else:
        need(new_info is not None,'INFO_UNDECLARED_REMOVAL:')
        a,b=raw(source.trailer,'/Info'),raw(candidate.trailer,'/Info');x,y=refkey(a),refkey(b)
        need(x not in graph.forward and y not in graph.backward,'INFO_REFERENCE_ROLE:')
        graph.forward[x],graph.backward[y]=y,x
        graph.compare({k:raw(old_info,k) for k in old_info if k!='/'+str(field)},
                      {k:raw(new_info,k) for k in new_info if k!='/'+str(field)},'Info')
    # Catalog /Pages is a recursion cut only after BOTH raw ownership proofs.
    graph.compare(raw(source.trailer,'/Root'),raw(candidate.trailer,'/Root'),'catalog')
    for (_,a,ar),(_,b,_) in zip(graph.left_tree['nodes'],graph.right_tree['nodes']):
        exclude={'/Parent'}
        if ar['type']=='/Page' and ar['physicalOrdinal'] in row['selected']:
            exclude.add('/CropBox')
            if row['caseID']=='Q2-SIZESEPARATE':exclude.add('/MediaBox')
        graph.compare({k:raw(a,k) for k in a if k not in exclude},
                      {k:raw(b,k) for k in b if k not in exclude},ar['path']+'/properties')
    for pdf,tree in [(source,graph.left_tree),(candidate,graph.right_tree)]:
        need([refkey(p.indirect_reference) for p in pdf.pages]==[refkey(r) for r,_ in tree['leaves']],
             'PAGE_OWNERSHIP_FLATTENED_ORDER_CROSSCHECK')
    return dict(globalMappedReferences=len(graph.forward),nullStreamProjections=graph.projections,
        retainedStreams=graph.streams,pageOwnership=dict(source=graph.left_tree['evidence'],candidate=graph.right_tree['evidence'],
        pairs=graph.tree_pairs),numericClaim='parsed numeric values only; no lexical numeric claim')


def source_check(path,row):
    data=read(path)
    need(data==literal_source(row['sourceProfile']),'SOURCE_LITERAL_COMPLETE_BYTES:'+row['caseID'])
    pdf=reader(path);info=raw_info(pdf,row,True);geom=geometry(pdf,row,True);ops=paint(pdf)
    tree=page_ownership(pdf)
    form_refs=[];font_refs=[]
    for _,page in tree['leaves']:
        resources=deref(raw(page,'/Resources'))
        need(set(resources)=={'/Font','/XObject'},'SOURCE_RESOURCE_CATEGORIES')
        forms=deref(raw(resources,'/XObject'));fonts=deref(raw(resources,'/Font'))
        need(set(forms)=={'/Unused','/Alias'} and set(fonts)=={'/Keep','/KeepAlias'},'SOURCE_LITERAL_ALIASES')
        form_refs.extend(refkey(raw(forms,n)) for n in ('/Unused','/Alias'))
        font_refs.extend(refkey(raw(fonts,n)) for n in ('/Keep','/KeepAlias'))
    need(len(set(form_refs))==len(set(font_refs))==1 and form_refs[0]!=font_refs[0],'SOURCE_GLOBAL_TWO_NAMES_THREE_PAGES')
    return dict(sha256=sha(data),bytes=len(data),literalWholeFile=True,rawInfo=info,geometry=geom,paint=ops,
                formAliasClass=list(form_refs[0]),fontAliasClass=list(font_refs[0]),unreachableObject8='NOT_A_PRESERVATION_CLAIM')


def writer_clone(pdf):
    from pypdf import PdfWriter
    # The clone imports only ORIGINAL for expected references. Negatives are
    # explicitly separate QA clones of actual published bytes.
    return PdfWriter(clone_from=pdf)


def write_pdf(writer,path):
    out=io.BytesIO();writer.write(out);data=out.getvalue();need(0<len(data)<=CAP,'QA_SERIALIZATION_BOUND')
    return put(path,data)


def n(value):
    from pypdf.generic import NameObject
    return NameObject(value)


def array(values):
    from pypdf.generic import ArrayObject,NumberObject
    return ArrayObject([NumberObject(v) for v in values])


def reference(source_path,row,path):
    """Only actual ORIGINAL R0 plus literal boxes. No candidate/prior canonical."""
    original=reader(source_path);page_ownership(original)
    if not row['selected']:
        fact=put(path,read(source_path)) # metadata visual reference is ORIGINAL
    else:
        writer=writer_clone(original);tree=page_ownership(writer)
        for i in row['selected']:
            page=tree['leaves'][i][1];page[n('/CropBox')]=array(row['crop'][i])
            if row['caseID']=='Q2-SIZESEPARATE':page[n('/MediaBox')]=array(row['media'][i])
        fact=write_pdf(writer,path)
    ref=reader(path)
    # This assertion precedes the actual candidate read in positive(). It proves
    # original encoded streams/resources/aliases/Info and only requested boxes.
    raw_info(ref,row,True);geometry(ref,row);paint(ref)
    retained=retained_graph(original,ref,row,info_exception=False)
    return dict(file=fact,origin='ACTUAL_ORIGINAL_R0_PLUS_LITERAL_BOXES_ONLY',retainedGraph=retained)


def child_limits():
    resource.setrlimit(resource.RLIMIT_CPU,(30,30))
    resource.setrlimit(resource.RLIMIT_FSIZE,(16*CAP,16*CAP))
    resource.setrlimit(resource.RLIMIT_NOFILE,(128,128))
    # This Darwin host rejects the proposed finite RLIMIT_DATA at setrlimit.
    # Keep the measured-supported CPU/file/descriptor limits and finite input,
    # stream/page/dimension/pixel caps; claim no DATA/RSS/AS hard enforcement.


def tool(name,args,lock,work):
    matches=[x['path'] for x in lock['executables'] if x['name']==name];need(len(matches)==1,'PINNED_EXECUTABLE')
    env=dict(PATH='/usr/bin:/bin',LC_ALL='C',LANG='C',TMPDIR=str(work))
    with tempfile.TemporaryFile(dir=work) as out,tempfile.TemporaryFile(dir=work) as err:
        result=subprocess.run([matches[0],*args],cwd=work,env=env,stdin=subprocess.DEVNULL,
            stdout=out,stderr=err,timeout=40,check=False,preexec_fn=child_limits)
        if result.returncode!=0 or out.tell()>CAP or err.tell()>CAP:
            raise RuntimeError('CONSUMER_PROCESS:'+name+':'+str(result.returncode))
        err.seek(0);diagnostic=err.read(CAP+1)
        if diagnostic:raise RuntimeError('CONSUMER_DIAGNOSTIC:'+name+':'+diagnostic[:200].decode('utf8','replace'))
        out.seek(0);return out.read(CAP+1)


def render(path,work,label,lock):
    from PIL import Image
    rasters={}
    for dpi in (72,144):
        prefix=work/f'{label}-{dpi}'
        # REQUIRED: CropBox explicitly; no MediaBox-only false crop GREEN.
        tool('pdftoppm',['-f','1','-l','3','-r',str(dpi),'-cropbox','-aa','yes','-aaVector','yes','-png',str(path),str(prefix)],lock,work)
        expected={prefix.name+f'-{p}.png' for p in (1,2,3)}
        need({p.name for p in work.glob(prefix.name+'-*.png')}==expected,'SIX_RENDER_FILES')
        for i in range(3):
            p=work/(prefix.name+f'-{i+1}.png');os.chmod(safe(p),0o600);data=read(p)
            with Image.open(io.BytesIO(data)) as image:
                need(image.format=='PNG' and image.mode=='RGB' and 0<image.width<=1000 and 0<image.height<=1000,'BOUNDED_FULL_RGB')
                pixels=image.tobytes();need(len(pixels)==image.width*image.height*3,'RGB_LENGTH')
                rasters[(dpi,i)]=dict(rgb=pixels,width=image.width,height=image.height,rgbSHA256=sha(pixels),
                    pngSHA256=sha(data),png=str(p.relative_to(ROOT)))
    need(set(rasters)==set(VIEWS),'SIX_VIEWS')
    return rasters


def public_raster(raster):
    return {k:v for k,v in raster.items() if k!='rgb'}


def compare_rgb(expected,actual,work,label):
    from PIL import Image
    rows=[]
    for dpi,i in VIEWS:
        a,b=expected[(dpi,i)],actual[(dpi,i)];view=f'{dpi}-page{i+1}'
        row=dict(view=view,expected=public_raster(a),actual=public_raster(b))
        if (a['width'],a['height'])!=(b['width'],b['height']):
            row.update(status='FAIL',reason='EXPECTED_DIMENSION_MISMATCH',channelComparison='UNRUN',
                       expectedMismatch=True,infrastructureFailure=False)
        else:
            diff=bytes(abs(x-y) for x,y in zip(a['rgb'],b['rgb']));count=sum(x!=0 for x in diff)
            buffer=io.BytesIO();Image.frombytes('RGB',(a['width'],a['height']),diff).save(buffer,format='PNG')
            row.update(status='PASS' if count==0 else 'FAIL',differingChannels=count,maxDifference=max(diff),
                       channelComparison='PASS' if count==0 else 'FAIL',difference=put(work/f'{label}-{view}-diff.png',buffer.getvalue()))
        rows.append(row)
    return rows


def expected_dimensions(rasters,row):
    for dpi,i in VIEWS:
        box=row['crop'][i];a=rasters[(dpi,i)]
        need((a['width'],a['height'])==((box[2]-box[0])*dpi//72,(box[3]-box[1])*dpi//72),'REFERENCE_LITERAL_CROP_DIMENSIONS')
        # Literal integer-aligned RGB also calibrates the reference renderer:
        # a blank renderer cannot certify blank-vs-blank. Crop cuts BOTH selected
        # blue paths (30x20 and 10x10 at 72dpi); Size preserves coordinates.
        scale=dpi//72;width=a['width'];height=a['height'];r=BLUE[i]
        x0=max(r[0],box[0]);x1=min(r[0]+r[2],box[2])
        y0=max(r[1],box[1]);y1=min(r[1]+r[3],box[3])
        expected=bytearray(b'\xff'*(width*height*3))
        for y in range(max(0,(box[3]-y1)*scale),min(height,(box[3]-y0)*scale)):
            start=(y*width+max(0,(x0-box[0])*scale))*3
            stop=(y*width+min(width,(x1-box[0])*scale))*3
            if stop>start:expected[start:stop]=b'\x00\x00\xff'*((stop-start)//3)
        need(a['rgb']==bytes(expected),'REFERENCE_LITERAL_FULL_RGB_BLUE_CLIP_NO_SCALING')


def extraction(pdf,path,work,lock,consumer):
    if consumer=='pypdfText':texts=[p.extract_text(extraction_mode='plain') for p in pdf.pages]
    else:
        output=tool('pdftotext',['-f','1','-l','3','-enc','UTF-8','-eol','unix',str(path),'-'],lock,work)
        parts=output.decode('utf8','strict').split('\f')
        need(len(parts)==4 and parts[-1].strip()=='','POPLER_PAGE_TEXT_DENOMINATOR');texts=parts[:3]
    need(len(texts)==3 and sum(len(t) for t in texts)<=16384,'TEXT_BOUND')
    texts=[t.strip(' \r\n\t\f') for t in texts]
    need(texts==['','',''],'EMPTY_PAGE_TEXT_PROFILE')
    return dict(perPageText=texts,perPageCharacterCounts=list(map(len,texts)),consumer=consumer,
                claim='page text only; DOES NOT detect Info Unicode/scalar mutations')


def attempt(function):
    try:return dict(status='PASS',evidence=function())
    except Refused as exc:return dict(status='FAIL',kind='predicateRefusal',reason=str(exc))
    except Exception as exc:return dict(status='FAIL',kind='infrastructureOrConstructor',reason=type(exc).__name__+': '+str(exc)[:500])


def unrun(reason):
    return dict(status='UNRUN',reason=reason)


def analyze(source_path,path,row,expected,work,lock):
    result=dict(status='UNRUN',parse=unrun('not parsed'),predicates={p:unrun('not executed') for p in PREDICATES},
                perConsumerView=[dict(view=f'{d}-page{i+1}',status='UNRUN') for d,i in VIEWS])
    try:
        source,pdf=reader(source_path),reader(path)
        result['parse']=dict(status='PASS',sha256=sha(read(path)),bytes=len(read(path)))
    except Exception as exc:
        result['parse']=dict(status='FAIL',reason=type(exc).__name__+': '+str(exc)[:500]);result['status']='FAIL';return result,None
    # Run structural detector before ANY page flattening/extraction. Independent
    # later predicates may still inspect forward-only order for bad Parent cases.
    result['predicates']['retainedGraph']=attempt(lambda:retained_graph(source,pdf,row))
    result['predicates']['rawInfo']=attempt(lambda:raw_info(pdf,row))
    result['predicates']['geometry']=attempt(lambda:geometry(pdf,row))
    result['predicates']['paint']=attempt(lambda:paint(pdf))
    for consumer in ('pypdfText','popplerText'):
        result['predicates'][consumer]=attempt(lambda c=consumer:extraction(pdf,path,work,lock,c))
    rendered=attempt(lambda:render(path,work,'actual',lock));rasters=None
    if rendered['status']=='PASS':
        rasters=rendered['evidence'];comparison=attempt(lambda:compare_rgb(expected,rasters,work,'expected-vs-actual'))
        if comparison['status']=='PASS':
            result['perConsumerView']=comparison['evidence']
            comparison['status']='PASS' if all(v['status']=='PASS' for v in comparison['evidence']) else 'FAIL'
            if comparison['status']=='FAIL':comparison.update(kind='predicateRefusal',reason='FULL_RGB_OR_DIMENSIONS_MISMATCH')
        result['predicates']['wholeRGB']=comparison
    else:result['predicates']['wholeRGB']=rendered
    result['status']='PASS' if all(x['status']=='PASS' for x in result['predicates'].values()) else 'FAIL'
    return result,rasters


def control_snapshot(pdf,object_count=None):
    """Constructor-only physical-object facts; no reader repair or oracle waiver.

    Writer IDs are compared only with its OWN serialized/reparsed output, never
    assumed equal across the original/source/candidate documents.
    """
    from pypdf.generic import (IndirectObject,StreamObject,DictionaryObject,ArrayObject,
        NullObject,BooleanObject,TextStringObject,ByteStringObject,NameObject)
    work = 0
    def value(obj,depth=0):
        nonlocal work
        work += 1
        need(work<=12000 and depth<=24,'CONTROL_SNAPSHOT_BOUND')
        if isinstance(obj,IndirectObject):
            need(obj.pdf is pdf,'CONTROL_SNAPSHOT_FOREIGN_REFERENCE')
            return ['ref',*refkey(obj)]
        if isinstance(obj,DictionaryObject):
            need(len(obj)<=128,'CONTROL_SNAPSHOT_DICTIONARY_BOUND')
            fields = {str(k):value(raw(obj,k),depth+1) for k in sorted(obj,key=str)
                      if not (isinstance(obj,StreamObject) and k=='/Length')}
            if isinstance(obj,StreamObject):
                need(isinstance(obj._data,bytes) and len(obj._data)<=CAP,'CONTROL_STORED_BOUND')
                return dict(fields=fields,storedSHA256=sha(obj._data),storedBytes=len(obj._data))
            return fields
        if isinstance(obj,ArrayObject):
            need(len(obj)<=512,'CONTROL_SNAPSHOT_ARRAY_BOUND')
            return [value(v,depth+1) for v in obj]
        if isinstance(obj,NameObject):return ['name',str(obj)]
        if isinstance(obj,(TextStringObject,ByteStringObject)):return ['string',obj.original_bytes.hex()]
        if isinstance(obj,NullObject) or obj is None:return ['null']
        if isinstance(obj,BooleanObject):return ['bool',obj.value]
        need(isinstance(obj,(int,float)) and math.isfinite(float(obj)),'CONTROL_SNAPSHOT_SCALAR')
        return ['number',str(obj)]
    if object_count is None:
        need(0<len(pdf._objects)<=128,'CONTROL_OBJECT_BOUND')
        objects = list(pdf._objects)
        trailer = dict(root=pdf._root_object.indirect_reference,info=pdf._info_obj,ID=pdf._ID)
    else:
        need(0<object_count<=128 and int(pdf.trailer['/Size'])==object_count+1,'CONTROL_SERIALIZED_OBJECT_COUNT')
        objects = [deref(IndirectObject(i,0,pdf)) for i in range(1,object_count+1)]
        trailer = dict(root=raw(pdf.trailer,'/Root'),info=raw(pdf.trailer,'/Info'),ID=raw(pdf.trailer,'/ID'))
    return dict(objects=[value(obj) for obj in objects],trailer={k:value(v) for k,v in trailer.items()})



def form(pdf,page=0):
    tree=page_ownership(pdf,check_parents=False)
    return tree['leaves'][page][1]['/Resources']['/XObject']['/Unused']


def content(pdf,page):
    from pypdf.generic import StreamObject
    tree=page_ownership(pdf,check_parents=False);obj=deref(raw(tree['leaves'][page][1],'/Contents'))
    need(isinstance(obj,StreamObject),'CONTROL_CONTENT_STREAM')
    return obj


def clear_stream_cache(obj):
    if hasattr(obj,'decoded_self'):obj.decoded_self=None


def source_variant(writer,variant):
    from pypdf.generic import DictionaryObject,NullObject,NumberObject
    obj=form(writer)
    if variant=='realParams':obj[n('/DecodeParms')]=DictionaryObject({n('/Predictor'):NumberObject(1),n('/T038Parameter'):NumberObject(17)})
    elif variant=='absentParams':obj.pop('/DecodeParms',None)
    elif variant=='privateNull':obj[n('/T038PrivateNull')]=NullObject()
    else:raise Refused('UNKNOWN_SOURCE_VARIANT')
    clear_stream_cache(obj)


def mutate(writer,control):
    """Mutate OWN writer object graph only; physical snapshot verified on reparse."""
    from pypdf.generic import (DictionaryObject,TextStringObject,NullObject,NumberObject,ArrayObject,ByteStringObject)
    kind=control['controlID'];row=PLAN_BY_ID[control['caseID']]
    info=info_dictionary(writer);tree=page_ownership(writer);facts={}
    page=tree['leaves'][0][1]
    for field in FIELDS:
        key='/'+field
        if kind==f'{field}-empty-to-absent':
            need(text_scalar(raw(info,key),field)[0]=='','CONTROL_EMPTY_SELECTOR');del info[key];return dict(property=key,presence='ABSENT')
        if kind==f'{field}-empty-to-null':
            need(text_scalar(raw(info,key),field)[0]=='','CONTROL_EMPTY_SELECTOR');info[n(key)]=NullObject();return dict(property=key,role='NULL')
        if kind==f'{field}-absent-to-empty':
            need(key not in info,'CONTROL_ABSENT_SELECTOR');info[n(key)]=TextStringObject('');return dict(property=key,decoded='',presence='PRESENT_EMPTY')
        if kind==f'{field}-scalar-changed':
            need(text_scalar(raw(info,key),field)[0]==TARGET[field],'CONTROL_TARGET_SELECTOR')
            info[n(key)]=TextStringObject(TARGET[field]+'X');return dict(property=key,decoded=TARGET[field]+'X')
    if kind.startswith('drop-other-known-') or kind.startswith('drop-private-'):
        key='/'+kind.removeprefix('drop-other-known-').removeprefix('drop-private-')
        need(key in info,'CONTROL_DROP_EXACT_SELECTOR');del info[key];return dict(property=key,presence='ABSENT')
    if kind in ('unwanted-ModDate','NoInfo-extra-Producer'):
        key='/ModDate' if kind=='unwanted-ModDate' else '/Producer';need(key not in info,'CONTROL_UNEXPECTED_KEY_SELECTOR')
        value='D:20260202000000Z' if key=='/ModDate' else 'unexpected-producer'
        info[n(key)]=TextStringObject(value);return dict(property=key,decoded=value)
    if kind in ('Keywords-delimiter-loss','Keywords-empty-token-loss','Keywords-backslash-loss','retained-Keywords-scalar-loss'):
        values={'Keywords-delimiter-loss':'alpha beta gamma, back\\slash (paren)',
            'Keywords-empty-token-loss':'alpha, beta; gamma, back\\slash (paren)',
            'Keywords-backslash-loss':'alpha, beta; ; gamma, backslash (paren)',
            'retained-Keywords-scalar-loss':'one, two, three'}
        value=values[kind];need(text_scalar(raw(info,'/Keywords'),'Keywords')[0]!=value,'CONTROL_KEYWORDS_NONNOOP')
        info[n('/Keywords')]=TextStringObject(value);return dict(property='/Keywords',decoded=value)
    if kind in ('source-whole-page-paint','unselected-blue-path','unselected-encoded-comment','size-scaled-content'):
        ordinal=1 if kind.startswith('unselected-') else 0
        obj=content(writer,ordinal);before=obj._data
        need('/Filter' not in obj,'CONTROL_LITERAL_UNFILTERED_CONTENT')
        if kind=='unselected-encoded-comment':changed=before+b'% QA encoded-only comment\n'
        elif kind=='size-scaled-content':changed=before.replace(b'0 0 40 30 re',b'0 0 80 60 re')
        else:changed=before.replace(b'0 0 1 rg',b'1 0 0 rg')
        need(changed!=before,'CONTROL_PAINT_NONNOOP');obj.set_data(changed)
        return dict(contentOrdinal=ordinal,beforeStoredSHA256=sha(before),afterStoredSHA256=sha(changed))
    if kind.startswith('leaf-'):
        leaf_ref,leaf=tree['leaves'][0];parent_ref=raw(leaf,'/Parent')
        facts=dict(leaf=list(refkey(leaf_ref)),legitimateParent=list(refkey(parent_ref)))
        if kind=='leaf-missing-Parent':del leaf['/Parent']
        elif kind=='leaf-wrong-Parent-reference':
            wrong=tree['leaves'][1][0];leaf[n('/Parent')]=wrong;facts['intendedParent']=list(refkey(wrong))
        elif kind=='leaf-value-equal-orphan-Parent':
            parent=deref(parent_ref);orphan=DictionaryObject({k:raw(parent,k) for k in parent})
            ref=writer._add_object(orphan);leaf[n('/Parent')]=ref;facts['intendedParent']=list(refkey(ref))
        else:raise Refused('UNKNOWN_PARENT_CONTROL')
        return facts
    if kind in ('form-cross-page-alias-split','font-cross-page-alias-split'):
        category,names=('/XObject',('/Unused','/Alias')) if kind.startswith('form-') else ('/Font',('/Keep','/KeepAlias'))
        resources=tree['leaves'][2][1]['/Resources'][category];old=resources[names[0]]
        before_ref=raw(resources,names[0]);clone=copy.copy(old);clone.indirect_reference=None
        new=writer._add_object(clone)
        for name in names:resources[n(name)]=new
        need(refkey(new)!=refkey(before_ref),'CONTROL_DISTINCT_ALIAS_CLONE')
        return dict(category=category,names=names,original=list(refkey(before_ref)),split=list(refkey(new)))
    if kind=='unused-form-encoded-only-recompression':
        obj=form(writer);decoded=obj.get_data();stored=obj._data
        need(obj['/Filter']=='/FlateDecode' and decoded==b'q 0 1 0 rg 0 0 1 1 re f Q\n','RECOMPRESSION_LITERAL_SELECTOR')
        encoded=zlib.compress(decoded,9);need(encoded!=stored,'RECOMPRESSION_MUST_CHANGE_STORED_BYTES')
        obj._data=encoded;clear_stream_cache(obj)
        return dict(form=list(refkey(obj.indirect_reference)),beforeStoredSHA256=sha(stored),afterStoredSHA256=sha(encoded),
                    decodedSHA256=sha(decoded),decodedHex=decoded.hex())
    if kind=='unused-form-private':
        form(writer)[n('/T038Private')]=TextStringObject('changed-encoded-unused');return dict(property='/T038Private',decoded='changed-encoded-unused')
    if kind=='unused-form-Filter':
        form(writer)[n('/Filter')]=ArrayObject([n('/FlateDecode')]);clear_stream_cache(form(writer));return dict(filter=['/FlateDecode'])
    if kind=='unused-form-nonnull-DecodeParms':
        obj=form(writer);need('/DecodeParms' not in obj or isinstance(deref(raw(obj,'/DecodeParms')),NullObject),'REAL_PARAMS_SELECTOR')
        obj[n('/DecodeParms')]=DictionaryObject({n('/Predictor'):NumberObject(1)});clear_stream_cache(obj);return dict(parameters='PRESENT_NONNULL_PREDICTOR1')
    if kind=='source-real-params-removed':
        obj=form(writer);need(isinstance(obj['/DecodeParms'],DictionaryObject),'SOURCE_VARIANT_REAL_PARAMS_SELECTOR')
        del obj['/DecodeParms'];clear_stream_cache(obj);return dict(parameters='ABSENT')
    if kind=='source-real-params-modified':
        obj=form(writer);need(int(obj['/DecodeParms']['/T038Parameter'])==17,'SOURCE_VARIANT_PARAM_VALUE_SELECTOR')
        obj['/DecodeParms'][n('/T038Parameter')]=NumberObject(18);clear_stream_cache(obj);return dict(parameter18=True)
    if kind=='source-absent-params-added-null':
        obj=form(writer);need('/DecodeParms' not in obj,'SOURCE_VARIANT_ABSENT_PARAMS_SELECTOR')
        obj[n('/DecodeParms')]=NullObject();return dict(parameters='PRESENT_NULL')
    if kind=='source-private-null-removed':
        obj=form(writer);need(isinstance(obj['/T038PrivateNull'],NullObject),'SOURCE_VARIANT_PRIVATE_NULL_SELECTOR')
        del obj['/T038PrivateNull'];return dict(privateNull='ABSENT')
    box_changes={
        'crop-wrong-origin':[(0,'/CropBox',[11,10,251,330]),(2,'/CropBox',[11,10,251,330])],
        'crop-wrong-size':[(0,'/CropBox',[10,10,249,330])],
        'crop-MediaBox-changed':[(0,'/MediaBox',[0,0,301,400])],
        'crop-unselected-page':[(1,'/CropBox',[10,10,250,330])],
        'crop-no-effect':[(i,'/CropBox',BOX) for i in (0,2)],
        'size-MediaBox-only':[(i,'/CropBox',BOX) for i in (0,2)],
        'size-CropBox-only':[(i,'/MediaBox',BOX) for i in (0,2)],
        'size-no-extent':[(i,k,BOX) for i in (0,2) for k in ('/MediaBox','/CropBox')]}
    if kind in box_changes:
        for ordinal,key,value in box_changes[kind]:tree['leaves'][ordinal][1][n(key)]=array(value)
        return dict(boxChanges=box_changes[kind])
    if kind=='rotated-page':page[n('/Rotate')]=NumberObject(90);return dict(rotation=90)
    if kind=='source-Kids-order':
        root=deref(raw(writer._root_object,'/Pages'));kids=deref(raw(root,'/Kids'))
        need(len(kids)==3,'CONTROL_THREE_KIDS');kids[0],kids[2]=kids[2],kids[0]
        return dict(order=[2,1,0])
    if kind=='trailer-ID':
        need(writer._ID is not None and len(writer._ID)==2,'CONTROL_TRAILER_ID')
        old=writer._ID[0].original_bytes;writer._ID[0]=ByteStringObject(bytes([old[0]^1])+old[1:])
        return dict(firstID=writer._ID[0].original_bytes.hex())
    raise Refused('UNIMPLEMENTED_CLOSED_CONTROL:'+kind)


def verify_mutation(pdf,control,construction,expected_snapshot):
    """Prove writer did not repair/lose the exact intended physical mutation."""
    from pypdf.generic import IndirectObject,NullObject,DictionaryObject,ArrayObject
    measured=control_snapshot(pdf,len(expected_snapshot['objects']))
    need(measured==expected_snapshot,'SERIALIZED_EXACT_PHYSICAL_SNAPSHOT_NOT_REPAIRED')
    kind=control['controlID'];tree=page_ownership(pdf,check_parents=False);facts=dict(exactPhysicalSnapshot=True)
    info=info_dictionary(pdf)
    if 'property' in construction and construction['property'] in ('/'+f for f in (*FIELDS,*PRIVATE,'ModDate')):
        key=construction['property']
        if construction.get('presence')=='ABSENT':need(key not in info,'SERIALIZED_INFO_ABSENT')
        elif construction.get('role')=='NULL':need(isinstance(raw(info,key),NullObject),'SERIALIZED_INFO_NULL')
        else:need(text_scalar(raw(info,key),key)[0]==construction['decoded'],'SERIALIZED_INFO_SCALAR')
    if kind.startswith('leaf-'):
        _,leaf=tree['leaves'][0]
        if kind=='leaf-missing-Parent':need('/Parent' not in leaf,'SERIALIZED_MISSING_PARENT_NOT_REPAIRED')
        else:
            ref=raw(leaf,'/Parent');need(isinstance(ref,IndirectObject) and ref.pdf is pdf and
                list(refkey(ref))==construction['intendedParent']!=construction['legitimateParent'],'SERIALIZED_WRONG_PARENT_IDENTITY')
            if kind=='leaf-value-equal-orphan-Parent':
                legit=deref(IndirectObject(*construction['legitimateParent'],pdf));orphan=deref(ref)
                need(dict(orphan)==dict(legit) and refkey(ref) not in {refkey(r) for r,_,_ in tree['nodes']},'SERIALIZED_VALUE_EQUAL_UNREACHABLE_ORPHAN')
                facts['valueEqualButForwardUnreachable']=True
    if kind=='unused-form-encoded-only-recompression':
        obj=form(pdf);need(sha(obj._data)==construction['afterStoredSHA256']!=construction['beforeStoredSHA256'] and
            obj.get_data()==bytes.fromhex(construction['decodedHex']),'SERIALIZED_STORED_DIFFERENT_DECODED_IDENTICAL')
        refs=[raw(page['/Resources']['/XObject'],name) for _,page in tree['leaves'] for name in ('/Unused','/Alias')]
        need(all(r.pdf is pdf and list(refkey(r))==construction['form'] for r in refs),'SERIALIZED_ALL_SIX_SHARED_FORM_BINDINGS')
        facts.update(allSixSharedBindings=True,encodedDifferent=True,decodedIdentical=True)
    if kind in ('form-cross-page-alias-split','font-cross-page-alias-split'):
        category=construction['category'];names=construction['names']
        refs=[[refkey(raw(page['/Resources'][category],name)) for name in names] for _,page in tree['leaves']]
        need(refs[0][0]==refs[0][1]==refs[1][0]==refs[1][1] and refs[2][0]==refs[2][1]!=refs[0][0],'SERIALIZED_LOCAL_ALIAS_GLOBAL_SPLIT')
        facts['globalAliasClassSplit']=True
    if 'boxChanges' in construction:
        for ordinal,key,value in construction['boxChanges']:
            need([float(v) for v in raw(tree['leaves'][ordinal][1],key)]==value,'SERIALIZED_BOX_MUTATION')
    if 'contentOrdinal' in construction:
        need(sha(content(pdf,construction['contentOrdinal'])._data)==construction['afterStoredSHA256'],'SERIALIZED_CONTENT_MUTATION')
    return {**facts,**construction}


def physical_delta(writer,before,after,control,facts):
    """Project ONLY declared changed physical slots, require all others exact."""
    kind=control['controlID'];projected=copy.deepcopy(after);paths=[]
    def restore(path):
        left,right=before,projected
        for key in path[:-1]:left,right=left[key],right[key]
        key=path[-1]
        if isinstance(left,dict) and key not in left:right.pop(key,None)
        else:right[key]=copy.deepcopy(left[key])
        paths.append(path)
    def obj_index(obj):return obj.indirect_reference.idnum-1
    tree=page_ownership(writer,check_parents=False)
    if 'property' in facts and facts['property'] in ('/'+f for f in (*FIELDS,*PRIVATE,'ModDate')):
        restore(['objects',obj_index(info_dictionary(writer)),facts['property']])
    elif 'contentOrdinal' in facts:
        index=obj_index(content(writer,facts['contentOrdinal']))
        for key in ('storedSHA256','storedBytes'):restore(['objects',index,key])
    elif kind.startswith('leaf-'):
        restore(['objects',facts['leaf'][0]-1,'/Parent'])
        if kind=='leaf-value-equal-orphan-Parent':
            need(len(after['objects'])==len(before['objects'])+1 and
                 after['objects'][-1]==before['objects'][facts['legitimateParent'][0]-1],
                 'ORPHAN_EXACT_EQUAL_COPY_SINGLE_OBJECT')
            projected['objects'].pop()
    elif kind in ('form-cross-page-alias-split','font-cross-page-alias-split'):
        index=tree['leaves'][2][0].idnum-1
        for name in facts['names']:restore(['objects',index,'/Resources',facts['category'],name])
        need(len(after['objects'])==len(before['objects'])+1 and
             after['objects'][-1]==before['objects'][facts['original'][0]-1],
             'ALIAS_EXACT_VALUE_EQUAL_SINGLE_OBJECT_COPY')
        projected['objects'].pop()
    elif kind.startswith('unused-form-') or kind.startswith('source-real-params-') or kind in (
            'source-absent-params-added-null','source-private-null-removed'):
        index=obj_index(form(writer))
        if kind=='unused-form-encoded-only-recompression':
            for key in ('storedSHA256','storedBytes'):restore(['objects',index,key])
        else:
            key=('/T038Private' if kind=='unused-form-private' else '/Filter' if kind=='unused-form-Filter'
                 else '/T038PrivateNull' if kind=='source-private-null-removed' else '/DecodeParms')
            restore(['objects',index,'fields',key])
    elif 'boxChanges' in facts:
        for ordinal,key,_ in facts['boxChanges']:restore(['objects',tree['leaves'][ordinal][0].idnum-1,key])
    elif kind=='rotated-page':restore(['objects',tree['leaves'][0][0].idnum-1,'/Rotate'])
    elif kind=='source-Kids-order':
        root=deref(raw(writer._root_object,'/Pages'));restore(['objects',obj_index(root),'/Kids'])
    elif kind=='trailer-ID':restore(['trailer','ID',0])
    else:raise Refused('UNDECLARED_PHYSICAL_DELTA:'+kind)
    need(projected==before,'ONLY_DECLARED_PHYSICAL_SLOTS_CHANGED')
    return dict(declaredChangedSlots=paths,allOtherPhysicalObjectsAndTrailerExact=True)


def rgb_relation(normal,mutant,work):
    rows=compare_rgb(normal,mutant,work,'normal-vs-mutant')
    same=all(v['status']=='PASS' for v in rows)
    different=any(v['status']=='FAIL' for v in rows)
    return dict(allSixIdentical=same,atLeastOneFullViewDifferent=different,views=rows,
        pixelComparableViews=sum(v.get('channelComparison')!='UNRUN' for v in rows),
        dimensionMismatchViews=sum(v.get('channelComparison')=='UNRUN' for v in rows))


def paired_control(control,source_path,positive_path,work,lock,native_loss=None):
    result=dict(**control,status='UNRUN',normal=unrun('not constructed'),mutation=unrun('not constructed'),
                mutant=unrun('not parsed'),intendedDetector=unrun('not executed'),rgbCalibration=unrun('not measured'),
                nativeOutcome='NOT_INFERRED',allQ2Accepted=False)
    if control['requiredRGB']=='UNQUALIFIED':
        result.update(status='UNQUALIFIED',reason='No two suitable distinct original classes; Form and Font have different roles. No merge-constructor error counted.')
        return result
    row=PLAN_BY_ID[control['caseID']]
    try:
        result['originalLiteralProfile']=source_check(source_path,row)
        actual_source=source_path
        if control['sourceVariant']:
            sw=writer_clone(reader(source_path));source_variant(sw,control['sourceVariant'])
            actual_source=work/'QA-ONLY-source-variant.pdf';write_pdf(sw,actual_source)
            result['sourceVariantEvidence']=dict(nativeInput=False,path=str(actual_source.relative_to(ROOT)),sha256=sha(read(actual_source)))
        # Entire reference comes from original/source-variant BEFORE candidate.
        ref_path=work/'original-only-reference.pdf';result['reference']=reference(actual_source,row,ref_path)
        expected=render(ref_path,work,'reference',lock);expected_dimensions(expected,row)
        if native_loss is None:
            writer=writer_clone(reader(positive_path))
            if control['sourceVariant']:source_variant(writer,control['sourceVariant'])
            before=control_snapshot(writer)
            normal_path=work/'serialized-normal.pdf';write_pdf(writer,normal_path)
            normal_parsed=reader(normal_path)
            need(control_snapshot(normal_parsed,len(before['objects']))==before,'SERIALIZED_NORMAL_PHYSICAL_SNAPSHOT')
        else:
            normal_path=positive_path
        normal,normal_rgb=analyze(actual_source,normal_path,row,expected,directory(work/'normal'),lock)
        result['normal']=normal
        need(normal['status']=='PASS' and normal_rgb is not None,'PAIRED_NORMAL_FULL_CHECKER_MUST_PASS')
        if native_loss is None:
            # Mutation occurs on the SAME writer whose serialization just passed.
            construction=mutate(writer,control);after=control_snapshot(writer)
            need(after!=before,'MUTATION_PHYSICAL_NONNOOP')
            delta=physical_delta(writer,before,after,control,construction)
            mutant_path=work/'mutant.pdf';write_pdf(writer,mutant_path)
            need(read(mutant_path)!=read(normal_path),'MUTANT_BYTES_DIFFERENT')
            parsed=reader(mutant_path)
            mutation=verify_mutation(parsed,control,construction,after)
            result['mutation']=dict(status='PASS',evidence=mutation,physicalDelta=delta)
        else:
            mutant_path=native_loss
            normal_bytes,mutant_bytes=read(normal_path),read(mutant_path)
            need(len(normal_bytes)==len(mutant_bytes) and sum(a!=b for a,b in zip(normal_bytes,mutant_bytes))==1 and
                 normal_bytes.count(b'(catalog)')==1 and mutant_bytes==normal_bytes.replace(b'(catalog)',b'(catal0g)',1),'NATIVE_LOSS_EXACT_ONE_BYTE')
            parsed=reader(mutant_path)
            need(str(parsed.trailer['/Root']['/T038Private']['/Canary'])=='catal0g','SERIALIZED_NATIVE_CATALOG_VALUE')
            result['mutation']=dict(status='PASS',evidence=dict(changedBytes=1,actualUnpublishedNativeCopy=True,fullReparse=True))
        mutant,mutant_rgb=analyze(actual_source,mutant_path,row,expected,directory(work/'mutant'),lock)
        result['mutant']=mutant
        detector=mutant['predicates'][control['predicate']]
        detected=(mutant['parse']['status']=='PASS' and detector['status']=='FAIL' and
                  detector.get('kind')=='predicateRefusal' and detector.get('reason','').startswith(control['reasonPrefix']))
        result['intendedDetector']=dict(status='PASS' if detected else 'FAIL',observed=detector,
                                       requiredPredicate=control['predicate'],requiredReasonPrefix=control['reasonPrefix'])
        if mutant_rgb is not None:
            relation=rgb_relation(normal_rgb,mutant_rgb,work)
            okay=relation['allSixIdentical'] if control['requiredRGB']=='IDENTICAL' else relation['atLeastOneFullViewDifferent']
            result['rgbCalibration']=dict(status='PASS' if okay else 'FAIL',evidence=relation)
        # Infrastructure failures in ANY predicate are preserved; expected
        # dimension differences are ordinary mismatches, pixel channel work UNRUN.
        infra=any(p.get('kind')=='infrastructureOrConstructor' for p in mutant['predicates'].values())
        result['status']='PASS' if detected and result['rgbCalibration']['status']=='PASS' and not infra else 'FAIL'
    except Exception as exc:
        result.update(status='FAIL',failureKind='constructionOrInfrastructureOrNormal',reason=type(exc).__name__+': '+str(exc)[:800])
    return result


def planned_positive(row):
    return dict(caseID=row['caseID'],method=row['method'],status='UNRUN',source=unrun('not checked'),
        receipt=unrun('not checked'),reference=unrun('not generated'),analysis=unrun('not executed'),
        nativeOutcome='NOT_INFERRED',allQ2Accepted=False)


def positive(row,roles,work,lock):
    result=planned_positive(row);cid=row['caseID'];role=lambda suffix:roles[cid+'-'+suffix]
    try:
        # Literal expectation and actual source validated BEFORE consumer parsing
        # candidate PDFs. Preflight only hashes immutable corpus bytes/JSON roles.
        # No candidate-derived box, scalar, crop region, mask or reference.
        intent_check(row,load(role('literal-intent')))
        source=source_check(role('SOURCE-R0'),row);result['source']=dict(status='PASS',evidence=source)
        reference_path=work/'original-only-reference.pdf'
        ref=reference(role('SOURCE-R0'),row,reference_path)
        result['reference']=dict(status='UNRUN',structure=dict(status='PASS',evidence=ref))
        ref_rgb=render(reference_path,work,'reference',lock);expected_dimensions(ref_rgb,row)
        result['reference']['status']='PASS'
        result['reference']['views']=[dict(view=f'{d}-page{i+1}',status='PASS',**public_raster(ref_rgb[(d,i)])) for d,i in VIEWS]
        result['receipt']=dict(status='PASS',evidence=receipts(row,roles))
        analysis,_=analyze(role('SOURCE-R0'),role('PUBLISHED'),row,ref_rgb,directory(work/'published'),lock)
        result['analysis']=analysis
        result['status']='PASS' if analysis['status']=='PASS' else 'FAIL'
    except Exception as exc:
        result.update(status='FAIL',failureKind='sourceIntentOrReferenceOrEvidence',reason=type(exc).__name__+': '+str(exc)[:800])
    return result


def summarize_rows(rows):
    return {status:sum(r['status']==status for r in rows) for status in ('PASS','FAIL','UNRUN','UNQUALIFIED')}


def view_counts(rows):
    views=[]
    for row in rows:
        analysis=row.get('analysis',{})
        views+=analysis.get('perConsumerView',[dict(status='UNRUN') for _ in VIEWS])
    return summarize_rows(views)


def extractor_counts(rows,consumer):
    results=[r.get('analysis',{}).get('predicates',{}).get(consumer,dict(status='UNRUN')) for r in rows]
    return dict(caseResults=summarize_rows(results),physicalPagesMeasured=sum(
        len(r.get('evidence',{}).get('perPageText',[])) for r in results if r['status']=='PASS'),
        measuredCharacters=sum(sum(r.get('evidence',{}).get('perPageCharacterCounts',[]))
            for r in results if r['status']=='PASS'),claim='PAGE text only; no Info scalar inference')


def control_counts(rows):
    result={}
    for side in ('normal','mutant'):
        views=[v for row in rows for v in row.get(side,{}).get('perConsumerView',
              [dict(status='UNRUN') for _ in VIEWS])]
        result[side+'Views']=summarize_rows(views)
        result[side+'PixelDimensionUNRUN']=sum(v.get('channelComparison')=='UNRUN' for v in views)
        result[side+'Extractors']={c:extractor_counts([dict(analysis=row.get(side,{})) for row in rows],c)
                                  for c in ('pypdfText','popplerText')}
    return result


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',required=True,type=Path)
    parser.add_argument('--output',required=True,type=Path)
    args=parser.parse_args()
    output=safe(args.output,exists=False)
    need(output.parent==EVIDENCE and re.fullmatch(r'metadata-geometry-forensics-[A-Za-z0-9-]+',output.name) is not None,
         'EXCLUSIVE_NEW_METADATA_GEOMETRY_OUTPUT_ROOT_REQUIRED')
    os.umask(0o077);directory(output)
    report=dict(schemaVersion=1,sourceStatus='SOURCE_AUTHORED_UNRUN_BEFORE_PARENT_EXECUTION',
        nativeOutcome='NOT_INFERRED',allQ2Accepted=False,
        toolSHA256=sha(read(Path(__file__),ROOT)),sourcePins='CURRENT249_NATIVE244_QA5_18_EXACT_CODE_SYMLINKS',
        frozenSealSHA256=FROZEN_SHA,manifestSHA256=MANIFEST_SHA,limits=LIMITS,
        planned=dict(positiveStages=len(POSITIVE_PLAN),nativeMethods=len(METHODS),positiveViews=POSITIVE_VIEWS_PLANNED,
            referenceViews=POSITIVE_VIEWS_PLANNED,nativeCatalogControls=len(NATIVE_LOSS_PLAN),
            additionalFixedControls=len(NEGATIVE_PLAN),controlRecords=len(NATIVE_LOSS_PLAN)+len(NEGATIVE_PLAN),
            executableControlRecords=len(NATIVE_LOSS_PLAN)+len(NEGATIVE_PLAN)-1,
            pairedNormalViews=(len(NATIVE_LOSS_PLAN)+len(NEGATIVE_PLAN)-1)*len(VIEWS),
            pairedMutantViews=(len(NATIVE_LOSS_PLAN)+len(NEGATIVE_PLAN)-1)*len(VIEWS),
            pageTextExtractionPerConsumer=len(POSITIVE_PLAN)*3,RGBDPI=[72,144],cropBoxFlag='-cropbox',
            positiveTable=list(POSITIVE_PLAN),nativeCatalogControlPlan=list(NATIVE_LOSS_PLAN),additionalControlPlan=list(NEGATIVE_PLAN)),
        positives=[planned_positive(r) for r in POSITIVE_PLAN],
        nativeCatalogControls=[dict(**r,status='UNRUN',reason='not reached') for r in NATIVE_LOSS_PLAN],
        additionalControls=[dict(**r,status='UNRUN',reason='not reached') for r in NEGATIVE_PLAN],
        gate=unrun('not checked'),corpus=unrun('not checked'),consumerOutcome='UNRUN',
        workerRawFaultCaseExecution='UNRUN_BY_THIS_TOOL',historicalNativeRawEvidence='1+36 earlier cases; not executed here')
    exit_code=1
    try:
        lock=configure();report['gate']=dict(status='PASS',unchangedCheckToolchain=True,
            gateSHA256=GATE_SHA,lockSHA256=LOCK_SHA,interpreterSHA256=PYTHON_SHA,
            pythonVersion=sys.version,distributions=[dict(name=x['name'],version=x['version']) for x in lock['pythonDistributions']],
            executableAndSharedLibraryPinsVerified=True,noticePinsVerified=True,
            consumerLimits=dict(cpuSecondsPerChild=30,wallSecondsPerChild=40,dataBytesPerChild=None,
                inputBytes=CAP,pageCount=3,maximumRGBDimensions=[1000,1000],maxStreamBytes=CAP,
                macOSRSSAS='No hard DATA/RSS/AS claim; supported CPU/file/descriptor limits and finite allocation caps'))
        methods,inventory=read_manifest(args.manifest);summaries(methods)
        report['corpus']=dict(status='PASS',methods=len(methods),roleFiles=len(inventory),inventory=inventory,
                             sourceDeduplication=False,receiptInference='NOT_NATIVE_OUTCOME')
        dump(output/'planned-profile-before-consumption.json',report['planned'])
        for index,row in enumerate(POSITIVE_PLAN):
            roles=methods[row['method']]
            result=positive(row,roles,directory(output/f'positive-{index+1:02d}'),lock)
            report['positives'][index]=result
            # Persist partial reports after every row; failure never drops tails.
            dump(output/f'positive-{index+1:02d}-result.json',result)
        for index,control in enumerate(NATIVE_LOSS_PLAN):
            row=PLAN_BY_ID[control['caseID']];roles=methods[row['method']];cid=row['caseID']
            result=paired_control(control,roles[cid+'-SOURCE-R0'],roles[cid+'-PUBLISHED'],
                directory(output/f'native-catalog-{index+1:02d}'),lock,native_loss=roles[cid+'-ORACLE-LOSS-UNPUBLISHED-catalog'])
            report['nativeCatalogControls'][index]=result;dump(output/f'native-catalog-{index+1:02d}-result.json',result)
        for index,control in enumerate(NEGATIVE_PLAN):
            row=PLAN_BY_ID[control['caseID']];roles=methods[row['method']];cid=row['caseID']
            result=paired_control(control,roles[cid+'-SOURCE-R0'],roles[cid+'-PUBLISHED'],
                directory(output/f'control-{index+1:02d}'),lock)
            report['additionalControls'][index]=result;dump(output/f'control-{index+1:02d}-result.json',result)
        # Verify immutable source/data pins AGAIN after all consumers. No restore.
        for rel,fact in pin_set(AUTHOR/'metadata/current-source249.json',SOURCE_PINS_SHA).items():verify_fact(rel,fact,code=True)
        for rel,fact in pin_set(AUTHOR/'metadata/corpus-pins.json',CORPUS_PINS_SHA).items():verify_fact(rel,fact)
        report['afterPins']=dict(status='PASS',sources=249,corpus=283)
        pos=report['positives'];native=report['nativeCatalogControls'];extra=report['additionalControls']
        qualified=[x for x in extra if x['requiredRGB']!='UNQUALIFIED']
        okay=(all(r['status']=='PASS' for r in pos+native+qualified) and
              sum(r['status']=='UNQUALIFIED' for r in extra)==1)
        report['consumerOutcome']='PASS_FINITE_PROFILE_WITH_DECLARED_ALIAS_MERGE_UNQUALIFIED' if okay else 'FAIL'
        exit_code=0 if okay else 1
    except Exception as exc:
        report['fatal']=dict(status='FAIL',reason=type(exc).__name__+': '+str(exc)[:1200])
        report['consumerOutcome']='FAIL_SETUP_OR_CORPUS'
    finally:
        report['counts']=dict(positives=summarize_rows(report['positives']),nativeCatalogControls=summarize_rows(report['nativeCatalogControls']),
            additionalControls=summarize_rows(report['additionalControls']),positiveViews=view_counts(report['positives']),
            referenceViews=summarize_rows([v for r in report['positives'] for v in r['reference'].get('views',[dict(status='UNRUN') for _ in VIEWS])]),
            extractors={consumer:extractor_counts(report['positives'],consumer) for consumer in ('pypdfText','popplerText')},
            nativeControlConsumers=control_counts(report['nativeCatalogControls']),
            additionalControlConsumers=control_counts(report['additionalControls']))
        dump(output/'report.json',report)
        print(json.dumps(dict(consumerOutcome=report['consumerOutcome'],counts=report['counts'],nativeOutcome='NOT_INFERRED',
                              allQ2Accepted=False,report=str((output/'report.json').relative_to(ROOT))),sort_keys=True))
    return exit_code


if __name__=='__main__':
    raise SystemExit(main())
