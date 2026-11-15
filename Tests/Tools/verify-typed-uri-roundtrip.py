#!/usr/bin/env python3
"""T038 closed typed-URI saved-output QA. SOURCE_PREPARED_ONLY; author UNRUN.

Parent, AFTER author exit:
 .hermes/qa-tools/bin/python -I Tests/Tools/verify-typed-uri-roundtrip.py \
 --manifest Documentation/Evidence/T038/typed-uri-native-green-attachments/manifest.json \
 --output Documentation/Evidence/T038/typed-uri-forensics-r2

Four literal R0 cases, three XCTest method records, nine publications. References
are R0 + cumulative user commands, constructed before candidate parsing. Never
execute URI actions. No native/SDK/controller imports, task or release acceptance.
"""
from __future__ import annotations
import argparse
import hashlib
import io
import json
import logging
import math
import os
from pathlib import Path
import re
import runpy
import signal
import stat
import sys
import time
from types import SimpleNamespace
import urllib.parse
import warnings
import zlib

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
E = ROOT/'Documentation/Evidence/T038'
AUTHOR = E/'typed-uri-forensic-source'
CORPUS = E/'typed-uri-native-green-attachments'
FREEZE = ROOT/'.scratch/t038-typed-uri-review-frozen/hashes.json'
FREEZE_R2 = ROOT/'.scratch/t038-typed-uri-review-frozen-r2/hashes.json'
CORRECTION = E/'typed-uri-infra-p2-source'
UI_REL = 'Native/LDUPdf/LDUPdfUITests/EditingWorkflowTests.swift'
UI_OLD = '7d5b7f4584b4f8a871f880ebc546ae7f511e3d5543194f5d2bdbb3b504c3e2fb'
UI_R2 = '163c112354e590e0d89d8e472f6164a7f7e75ff05f313efe20c5580530aaff23'
ORIGINAL_TOOL_SHA = '686a3ea83f14675f4ce4a42b3a1094bc09ba5004e339e0562b837c7aa6dd11f5'
CAP = 2*1024*1024
PREFIX = 'EditingTypedURIRouteTests/'
METHODS = [PREFIX+'testOwnedUINoInfoAddChangeRemoveHistoryAndNewCopies()',
 PREFIX+'testInfoPrivateDatesBothIDProfilesAndSharedIndirectActionChangeRemove()',
 PREFIX+'testPageTwoURIAddAndAdmittedInternalToWebConversion()']
PINS = {
 '.scratch/t038-typed-uri-review-frozen-r2/hashes.json':'7806b94a9947a388a02a1f5fd70885dd2af87361a06a3264c9bf758b918153df',
 'Tests/Tools/verify-output.py':'2e81171357df060d34887e879e62997dde760755b4e1b89cd59f6b4bb2338476',
 'Tests/Tools/toolchain-lock.json':'fe8bfed642f14dd14f29c6e8b68cbd000a49a0ed17de7493f929d186c2909566',
 'Tests/Tools/verify-link-attachment-roundtrip.py':'a294b1870a2a2e411d7197faa55116feb158492f0d1e27911bd1b2cce22bc0eb',
 'Tests/Tools/verify-presentation-roundtrip.py':'595f1068d5302a6bd5c664fafe223251a25317a8b424f84bae0409d016d9c92c',
 'Tests/Tools/verify-text-font-profile-roundtrip.py':'22eca0c4ddd2e1feee836fc299cea30f6dbfa147239675498832f1d0567cd109',
 'Tests/Tools/verify-mixed-text-metadata-roundtrip.py':'f47e009c01760bdefcb474eeb7fef3e49fd14bd8e3b88d20cf26dedbb50662ba',
 'Tests/Tools/verify-imported-presentation-roundtrip.py':'6fb389d3ed8d1b495005316baa4a9f52802b4427857e7bda38fcf2182da208e8',
 '.scratch/t038-typed-uri-review-frozen/hashes.json':'762b27ce0d97f7e4cf01a66f2f42a214f8efedc3ed9dbc61a337eb00f23f93c0',
 'Documentation/Evidence/T038/typed-uri-native-green-attachments/manifest.json':'9bbcc956ccea25bbb19142dc3ad1f8564ca0c6ee2aff4f45ce3da0d6bf5915af',
 'Documentation/Evidence/T038/typed-uri-forensic-source/seals/inputs.before.sha256':'5bdfff378c6f1d60a00c52fecc3f6f4b900bd226440e2cc7f9c8f36446518998',
 'Documentation/Evidence/T038/typed-uri-forensic-source/seals/inputs.runtime.sha256':'3aee2aeb15e02b12577ecaa34bb156f0b02fabc0fedf8824ca7958e17df99a14',
 'Documentation/Evidence/T038/typed-uri-forensic-source/seals/corpus.before.sha256':'6d6fd3ba4def8c49f280f80300f7de02d30b3d7a9108dff190c9ba3868f2ac43',
}
# Tuple: role, operation, source-bound page, source-bound annotation index, URI.
# The indices are literals from stage()/host request source, never candidate bbox.
CASES = [dict(key='owned-ui-no-info', method=METHODS[0], shared=False, ids=False,
 source='96a8b547a46c9ddb6d0314eef40955265c0645d37b5b8b481d86a41eac7aa67f', commands=[
 ('add','add',0,2,'https://example.com/added'),
 ('change','change',0,2,'https://example.com/edited'), ('remove','remove',0,2,None)]),
 dict(key='shared-info-ids-false', method=METHODS[1], shared=True, ids=False,
 source='8d7ae8f347c4cb8c499e5f6efe6514b48aa4132a0da55803b8bd65bb5f9fe6b6', commands=[
 ('selected-shared-action-change','change',0,0,'http://example.org/changed?q=1#two'),
 ('selected-web-remove','remove',0,0,None)]),
 dict(key='shared-info-ids-true', method=METHODS[1], shared=True, ids=True,
 source='92779a723b136960d53e20cb587ec4cd02bb264a41ae12d4686b2deef1e246c3', commands=[
 ('selected-shared-action-change','change',0,0,'http://example.org/changed?q=1#two'),
 ('selected-web-remove','remove',0,0,None)]),
 dict(key='page-two-and-conversion', method=METHODS[2], shared=True, ids=True,
 source='92779a723b136960d53e20cb587ec4cd02bb264a41ae12d4686b2deef1e246c3', commands=[
 ('page-two-add','add',1,1,'https://example.org/page-two'),
 ('internal-to-web','change',0,1,'https://example.org/converted')])]
PUB_SHAS = [
 '9934f84450e240b0b99385aa7eca83b3a7d9736251b4d73ad9158fee557b7a5e',
 'ed6bb85d9109fa7ee0a3812915c97389b7724848c7490c36c8a62561cd359c51',
 '51e6c95ba37bb763b70296456dda64dfaa7302d4e22a7cca8d87af096807d733',
 'bb15270b47f01f76178f0653b84dda5b191b4dd8483833de6c097b9ee26ed229',
 '1d69ae1bc908b97b57fcdc29fb8887340799d1aa42863658f85e3df791ef11f4',
 '6c140b09b6a04d9336738d34f88a441662c5a73433912de215479d71d1f6585b',
 'af286cfa5b73a0242ad5358d5b799bc742b4b588bdea8db4be3e6a98a5684bed',
 '8ce2285f2059fb2e20d08f341031d75e419e64bc4961174c981939c5b8308e33',
 'eaa4da745b61dd44bf318070bee6f1715683d17032ee6642bfe377589f5449e8']
STAGES = [dict(case=c['key'], ordinal=i, command=cmd, id=c['key']+'--'+cmd[0])
          for c in CASES for i,cmd in enumerate(c['commands'])]
for row,digest in zip(STAGES,PUB_SHAS): row['publishedSHA256'] = digest
# Fixed finite loss inventory BEFORE any candidate consumers: 117 pairs.
COMMON = [('parent-orphan','pageOwnership','SAME'), ('page-order','retainedGraph','DIFFERENT'),
 ('info-private-producer-dates','InfoIntegrity','SAME'), ('ID-presence','TrailerIDs','SAME'),
 ('encoded-only','EncodedStreams','SAME'), ('font-binding','FontBindings','DIFFERENT'),
 ('equal-value-alias-split','AliasTopology','SAME'), ('unselected-action','UnselectedActions','SAME'),
 ('unselected-link-drop','UnselectedAnnotations','DIFFERENT')]
TARGET = [('wrong-URI','SelectedURI','SAME'), ('unsafe-URI','SafeURI','SAME'),
 ('same-URI-different-stored-bytes','SelectedURI','SAME'), ('selected-fields','SelectedFields','SAME'),
 ('selected-border','SelectedBorder','DIFFERENT')]
REMOVED = [('restore-removed','Association','DIFFERENT'), ('wrong-removal','Association','DIFFERENT')]
PLAN = [dict(stage=s['id'],kind=k,predicate=p,RGB=r,id=s['id']+'--'+k)
 for s in STAGES for k,p,r in COMMON+(REMOVED if s['command'][1]=='remove' else TARGET)]
# A removed newly added zero-border link is invisible, including wrong removal
# only if its substitute is also invisible. Our wrong-removal drops an original
# bordered link, so page one must differ; restoration itself remains invisible.
for p in PLAN:
    if p['stage']=='owned-ui-no-info--remove' and p['kind']=='restore-removed': p['RGB']='SAME'
    stage=next(s for s in STAGES if s['id']==p['stage'])
    if p['kind']=='selected-border' and (stage['case'].startswith('shared-info') or stage['command'][0]=='internal-to-web'):
        p.update(kind='selected-rect',predicate='SelectedRect',id=p['stage']+'--selected-rect')
    p['changedPages']=([1,2] if p['kind']=='page-order' else [2] if p['kind']=='font-binding' else
      [stage['command'][2]+1] if p['kind'] in ('selected-rect','selected-border') and p['RGB']=='DIFFERENT' else
      [1] if p['RGB']=='DIFFERENT' else [])
PREDICATES = ['pageOwnership','retainedGraph','completeReferenceGraph','retainedNumericTokens',
 'InfoIntegrity','TrailerIDs','EncodedStreams','FontBindings','AliasTopology','UnselectedActions',
 'UnselectedAnnotations','Association','SelectedURI','SafeURI','SelectedRect','SelectedFields',
 'SelectedBorder','pypdfText','popplerText','wholeRGB']
VIEWS = [(d,p) for d in (72,144) for p in (1,2)]
LIMITS = ['Closed 4 R0 cases / 3 method records / 9 saved stages / 117 paired controls only.',
 'Full two-page 612x792 RGB at 72/144 dpi, annotations on, zero tolerance, no ROI/masks.',
 'CPU30, FSIZE32MiB, NOFILE128, wall40 per QA fork; decoded aggregate2MiB; view<=2MP.',
 'No Darwin hard DATA/AS/RSS claim; no arbitrary PDF or font profile acceptance.',
 'Native outcome NOT_INFERRED; receipt/state/history/safety are RECORDED assertions, not SDK reruns.',
 'Normal URI commands use typed authoring. Nonzero DEBUG raw-ID faults retain the SDK route separately.',
 'UI 1/1 native receipt is separate; selected meta.pdf source was not exported for external exact-payload authority.',
 'Unreachable historical objects, xref offsets, whitespace and /Length transport spelling are outside graph proof.',
 'Retained reachable numeric token bytes, stored strings/streams/Filter/DecodeParms and alias topology are strict.',
 'allQ2Accepted=false; taskAcceptance=false; releaseAcceptance=false; T038 unchecked; T039 forbidden.']

class Refused(ValueError): pass

def need(ok, reason):
    if not ok: raise Refused(reason)

def sha(data): return hashlib.sha256(data).hexdigest()

def pathcheck(path, base=ROOT, exists=True):
    p = Path(path).absolute()
    need('..' not in p.parts and p.is_relative_to(base), 'PATH_SCOPE')
    need(not any(q.is_symlink() for q in [p,*p.parents]), 'PATH_SYMLINK')
    return p.resolve(strict=exists)

def read(path, cap=CAP):
    p = pathcheck(path)
    with os.fdopen(os.open(p,os.O_RDONLY|os.O_NOFOLLOW),'rb') as f:
        a=os.fstat(f.fileno()); need(stat.S_ISREG(a.st_mode) and 0<a.st_size<=cap,'INPUT_CAP')
        data=f.read(cap+1); b=os.fstat(f.fileno())
    stamp=lambda s:(s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns)
    need(stamp(a)==stamp(b) and len(data)==a.st_size,'INPUT_CHANGED')
    return data

def loads(data):
    def pairs(items):
        out={}
        for k,v in items: need(k not in out,'JSON_DUPLICATE_KEY'); out[k]=v
        return out
    v=json.loads(data,object_pairs_hook=pairs,parse_constant=lambda _: need(False,'JSON_NONFINITE'))
    def walk(x,depth=0):
        need(depth<=40,'JSON_DEPTH')
        if isinstance(x,(list,dict)):
            need(len(x)<=16000,'JSON_CONTAINER')
            for y in (x.values() if isinstance(x,dict) else x): walk(y,depth+1)
        if isinstance(x,str): need(len(x)<=16384,'JSON_STRING')
        if isinstance(x,float): need(math.isfinite(x),'JSON_FINITE')
    walk(v); return v

def put(path, data):
    p=pathcheck(path,E,exists=False)
    fd=os.open(p,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,'wb') as f: f.write(data)
    return p

def dump(path,value):
    return put(path,(json.dumps(value,ensure_ascii=False,indent=2,allow_nan=False)+'\n').encode())

def seal_members(path, expected_count, frozen=None, current_epoch=None):
    lines=read(path).decode('utf8').splitlines(); need(len(lines)==expected_count,'SEAL_COUNT')
    seen=set()
    for line in lines:
        digest,rel=line.split('  ',1); need(rel not in seen,'SEAL_DUPLICATE'); seen.add(rel)
        p=ROOT/rel
        # Only predeclared frozen Native source aliases can resolve in-workspace.
        if p.is_symlink():
            need(frozen is not None and rel in frozen and rel.startswith('Native/'),'UNPINNED_SOURCE_ALIAS')
            p=p.resolve(strict=True); need(p.is_relative_to(ROOT),'SOURCE_ALIAS_ESCAPE')
        if current_epoch is not None and rel==UI_REL:
            need(digest==UI_OLD and frozen[rel]==UI_OLD and current_epoch[rel]==UI_R2,'EXACT_RUNTIME_UI_EPOCH')
            digest=UI_R2
        need(sha(read(p,64*CAP))==digest,'SEALED_MEMBER:'+rel)
    if current_epoch is not None: need(UI_REL in seen,'RUNTIME_UI_ENTRY_REQUIRED')
    return seen

def verify_current_source_epoch():
    # Both immutable snapshots, all 268 current members, and only the approved
    # one-entry UI test delta. No Native/test category skip or recaptured seal.
    oldrel=str(FREEZE.relative_to(ROOT)); newrel=str(FREEZE_R2.relative_to(ROOT))
    need(sha(read(FREEZE))==PINS[oldrel] and sha(read(FREEZE_R2))==PINS[newrel],'EPOCH_SEALS')
    frozen=loads(read(FREEZE)); current=loads(read(FREEZE_R2))
    need(len(frozen)==len(current)==268 and set(frozen)==set(current) and
         sum(k.startswith('Native/') for k in frozen)==252,'SAME268_NATIVE252')
    need({k for k in frozen if frozen[k]!=current[k]}=={UI_REL} and
         frozen[UI_REL]==UI_OLD and current[UI_REL]==UI_R2,'SOLE_EXACT_APPROVED_UI_DELTA')
    for rel,digest in frozen.items():
        need(sha(read(FREEZE.parent/rel))==digest,'ORIGINAL_FROZEN_MEMBER:'+rel)
    for rel,digest in current.items():
        need(sha(read(FREEZE_R2.parent/rel))==digest,'R2_FROZEN_MEMBER:'+rel)
        p=(ROOT/rel).resolve(strict=True)
        need(p.is_relative_to(ROOT) and sha(read(p))==digest,'CURRENT_R2_MEMBER:'+rel)
    # The original 367-entry input snapshot and 366-entry runtime subset are
    # retained. The earlier narrative-only exclusion is not changed here.
    need(sha(read(AUTHOR/'seals/inputs.runtime.sha256'))==PINS[str((AUTHOR/'seals/inputs.runtime.sha256').relative_to(ROOT))],'RUNTIME_SEAL')
    need(sha(read(AUTHOR/'seals/corpus.before.sha256'))==PINS[str((AUTHOR/'seals/corpus.before.sha256').relative_to(ROOT))],'CORPUS_SEAL')
    seal_members(AUTHOR/'seals/inputs.runtime.sha256',366,frozen,current)
    seal_members(AUTHOR/'seals/corpus.before.sha256',64)

def verify_own_source():
    original=read(AUTHOR/'newcopy'/'verify-typed-uri-roundtrip.py')
    need(sha(original)==ORIGINAL_TOOL_SHA and
         read(AUTHOR/'seals/tool.sha256').decode('ascii').split()==
         [ORIGINAL_TOOL_SHA,'Tests/Tools/verify-typed-uri-roundtrip.py'],'ORIGINAL_AUTHOR_SELF_SEAL')
    need(Path(__file__).absolute()==ROOT/'Tests/Tools/verify-typed-uri-roundtrip.py','CANONICAL_EXECUTION_PATH')
    own=read(Path(__file__))
    need(own==read(CORRECTION/'newcopy'/'verify-typed-uri-roundtrip.py'),'EXACT_CORRECTION_COPY')
    seal=read(CORRECTION/'seals/tool.sha256').decode('ascii').split()
    need(seal==[sha(own),'Tests/Tools/verify-typed-uri-roundtrip.py'],'CORRECTION_EXTERNAL_NONCIRCULAR_SELF_SEAL')

def setup():
    need(sys.flags.isolated==1 and Path(sys.executable).absolute()==ROOT/'.hermes/qa-tools/bin/python','PINNED_I_PYTHON')
    need((ROOT/'.hermes/qa-tools/bin/python').resolve()==Path('/Volumes/WDBlack4TB/opt/miniconda3/bin/python3.13'), 'INTERPRETER_PATH')
    need(sha((ROOT/'.hermes/qa-tools/bin/python').read_bytes())=='29f3d76003dfe31a58c6e8af63bc40d9fcb3ddcba4234f6d4107fd4f45dfcce8','INTERPRETER_SHA')
    for rel,digest in PINS.items(): need(sha(read(ROOT/rel))==digest,'PIN:'+rel)
    verify_current_source_epoch()
    verify_own_source()
    # FIRST consumer gate. No third-party imports or helper configure/protection/main.
    lock=runpy.run_path(str(ROOT/'Tests/Tools/verify-output.py'),run_name='typed_uri_toolchain_only')['check_toolchain']()
    from pypdf import overwrite_configuration
    from PIL import Image
    overwrite_configuration(maximum_declared_stream_length=CAP,array_based_stream_maximum_output_length=CAP,
     array_maximum_element_count=512,dictionary_maximum_element_count=128,zlib_maximum_output_length=CAP,
     zlib_maximum_recovery_input_length=CAP,stream_decoding_work_maximum_length=8*CAP,
     stream_parsing_work_maximum_count=16000,stream_filters_maximum_length=4,page_tree_maximum_depth=8,
     page_tree_maximum_entries=128,page_tree_maximum_page_entries=512,image_maximum_buffer_size=CAP,
     jbig2dec_binary=None,disable_legacy_handling=True)
    Image.MAX_IMAGE_PIXELS=2000000
    class RejectLog(logging.Handler):
        def emit(self,record): raise RuntimeError('PYPDF_DIAGNOSTIC:'+record.getMessage()[:300])
    logging.getLogger('pypdf').addHandler(RejectLog(level=logging.WARNING))
    global H,L
    H=SimpleNamespace(**runpy.run_path(str(ROOT/'Tests/Tools/verify-text-font-profile-roundtrip.py'),run_name='typed_uri_pure_primitives'))
    L=SimpleNamespace(**runpy.run_path(str(ROOT/'Tests/Tools/verify-link-attachment-roundtrip.py'),run_name='typed_uri_pure_clone'))
    return lock

def case_for(stage): return next(c for c in CASES if c['key']==stage['case'])

def role_set(c):
    out={'SOURCE.pdf','SOURCE-CANONICAL.pdf','SOURCE-AFTER.pdf','partial-receipt.json'}
    for role,*_ in c['commands']:
        out.update(role+'-'+s+'.pdf' for s in ('CANONICAL','ACTUAL-PUBLISHED','FRESH-REOPEN','UNDO','REDO'))
    if not c['shared']: out.update({'after-unsafe-current.pdf','after-stale-current.pdf'})
    return out

def manifest(path):
    need(pathcheck(path)==CORPUS/'manifest.json','EXACT_MANIFEST_PATH')
    m=loads(read(path)); need(isinstance(m,list) and len(m)==3,'THREE_METHOD_RECORDS')
    files={c['key']:{} for c in CASES}; used=set(); methods=set(); inventory=[]
    uuid=r'[A-F0-9]{8}(?:-[A-F0-9]{4}){3}-[A-F0-9]{12}'
    for method in m:
        tid=method['testIdentifier']; need(tid in METHODS and tid not in methods,'CLOSED_METHOD'); methods.add(tid)
        need(method['testIdentifierURL']=='test://com.apple.xcode/LDUPdf/LDUPdfTests/'+tid[:-2],'METHOD_URL')
        for item in method['attachments']:
            matches=[]
            for c in CASES:
                pat=re.escape('T038-typed-uri-'+c['key']+'-')+r'(.+)_0_'+uuid+r'\.(pdf|json)'
                match=re.fullmatch(pat,item['suggestedHumanReadableName'])
                if match: matches.append((c,match[1]+'.'+match[2]))
            need(len(matches)==1,'EXACT_QUALIFIED_ROLE_PREFIX'); c,role=matches[0]
            name=item['exportedFileName']; ext='json' if role.endswith('.json') else 'pdf'
            need(c['method']==tid and role in role_set(c) and role not in files[c['key']],'ROLE_METHOD_SET')
            need(re.fullmatch(uuid+r'\.'+ext,name) and name not in used,'EXACT_EXPORT_NAME')
            need(item['isAssociatedWithFailure'] is False,'FAILURE_ATTACHMENT')
            need(item['configurationName']=='Test Scheme Action' and item['deviceName']=='My Mac' and
                 item['deviceId']=='00006041-000A104134A1801C','DEVICE_BINDING')
            p=CORPUS/name; data=read(p); used.add(name); files[c['key']][role]=p
            inventory.append(dict(case=c['key'],role=role,file=name,humanName=item['suggestedHumanReadableName'],sha256=sha(data),bytes=len(data)))
    need(methods==set(METHODS) and len(used)==63,'ALL_63_ATTACHMENTS')
    need({p.name for p in CORPUS.iterdir()}==used|{'manifest.json'},'EXACT_EXPORT_INVENTORY')
    for c in CASES:
        f=files[c['key']]; need(set(f)==role_set(c),'COMPLETE_CASE_ROLES')
        r=loads(read(f['partial-receipt.json']))
        observed={x['role']:(x['sha256'],x['byteCount']) for x in r['artifacts']}
        need(len(observed)==len(r['artifacts'])==len(f)-1,'RECEIPT_ROLE_COUNT')
        need(observed=={k:(sha(read(p)),len(read(p))) for k,p in f.items() if k!='partial-receipt.json'},'ACTUAL_RECEIPT_BYTE_HASHES')
        need(sha(read(f['SOURCE.pdf']))==c['source'],'INDEPENDENT_ROLE_BOUND_R0_SHA')
        need(all(read(f[k])==read(f['SOURCE.pdf']) for k in ('SOURCE-CANONICAL.pdf','SOURCE-AFTER.pdf')),'SOURCE_RETAINED')
    return files,inventory

def quad(rect):
    x,y,r,t=rect
    return dict(lowerLeft=dict(x=x,y=y),lowerRight=dict(x=r,y=y),upperLeft=dict(x=x,y=t),upperRight=dict(x=r,y=t))

def selected_rect(cmd):
    role,op,page,index,uri=cmd
    return [350,600,500,630] if op=='add' or index==2 else [100,500,250,530] if role=='internal-to-web' else [100,600,250,630]

def rid(value): return value['rawValue']

def receipt_checks(c,s,f):
    r=loads(read(f['partial-receipt.json'])); base=r['sourceSession']
    need(r['phase']=='body-reached-end; consult-XCTest-result' and 'thrownCode' not in r,'RECORDED_END_PHASE_ONLY')
    need(base['sourceIdentity']['contentHash']==c['source'] and len(base['pageIDs'])==2,'SOURCE_CONTEXT')
    need(base['currentRevisionID']==base['importedRevisionID'],'SOURCE_R0_REVISION')
    need(base['permissionSnapshot']==dict(authenticatedRole='owner',canAnnotate=True,canCopy=True,canEdit=True,
         canFill=True,canPrint=True,canSign=True,encrypted=False,locked=False),'RECORDED_PERMISSIONS')
    prior=f['SOURCE.pdf']; previous=base; records=[]
    for i,cmd in enumerate(c['commands'][:s['ordinal']+1]):
        role,op,page,index,uri=cmd; request=r[role+':request']; commit=r[role+':commit']
        saved=r[role+':saved']; reopened=r[role+':reopened']; delta=r[role+':delta']
        pub=read(f[role+'-ACTUAL-PUBLISHED.pdf']); expected=next(x['publishedSHA256'] for x in STAGES if x['case']==c['key'] and x['ordinal']==i)
        need(sha(pub)==expected,'PUBLICATION_BINDING_NOT_GOLDEN')
        need(all(read(f[role+'-'+x+'.pdf'])==pub for x in ('CANONICAL','FRESH-REOPEN','REDO')),'ACTUAL_CANONICAL_REOPEN_REDO')
        need(read(f[role+'-UNDO.pdf'])==read(prior),'RECORDED_UNDO_BYTES')
        need(request['sessionID']==base['sessionID'] and request['expectedRevisionID']==previous['currentRevisionID'],'CURRENT_REQUEST_BINDING')
        commands=request['command']['content']['command']; key={'add':'addLink','change':'changeLink','remove':'removeElement'}[op]
        need(set(commands)=={key},'SOURCE_LITERAL_COMMAND_KIND'); command=commands[key]
        need(set(command)==({'pageID','bounds','target'} if op=='add' else {'token','target'} if op=='change' else {'token'}),'CLOSED_REQUEST_FIELDS')
        if uri is not None: need(command['target']==dict(web=dict(url=uri)),'SOURCE_LITERAL_URI_INTENT')
        if op=='add':
            need(command['pageID']==base['pageIDs'][page] and command['bounds']==quad(selected_rect(cmd)),'ADD_LITERAL_PAGE_BOUNDS')
        else:
            t=command['token']
            need(t['sessionID']==base['sessionID'] and t['revisionID']==previous['currentRevisionID'] and
                 t['pageID']==base['pageIDs'][page] and t['engineObjectLocator']==f't035:annotation:{page}:{index}' and
                 t['boundingQuads']==[quad(selected_rect(cmd))] and re.fullmatch('[0-9a-f]{64}',t['contentFingerprint']), 'CURRENT_SOURCE_TOKEN_SELECTOR')
        need(commit['sessionID']==base['sessionID'] and commit['pageIDs']==base['pageIDs'] and
             commit['sourceIdentity']==base['sourceIdentity'] and commit['permissionSnapshot']==base['permissionSnapshot'],'COMMIT_SOURCE_CONTEXT')
        revisions=commit['revisions']; need(len(revisions)==i+2,'RECORDED_HISTORY_COUNT')
        current=[x for x in revisions if x['revisionID']==commit['currentRevisionID']]; need(len(current)==1,'CURRENT_REVISION_RECORD')
        current=current[0]
        need(current['parentRevisionID']==previous['currentRevisionID'] and current['contentHash']==sha(pub) and
             current['byteCount']==len(pub) and current['verificationState']=='verified' and
             current['triggeringOperationID']==request['operationID'],'RECORDED_VERIFIED_IMMUTABLE_REVISION')
        need(delta['affectedPageIDs']==[base['pageIDs'][page]] and delta['affectedResourceIDs']==[] and
             delta['baseRevisionID']==previous['currentRevisionID'] and delta['undoRevisionID']==previous['currentRevisionID'] and
             delta['newRevisionID']==commit['currentRevisionID'] and delta['warnings']==[] and
             delta['preservationReport']['lost']==[],'RECORDED_LITERAL_DELTA')
        need(saved['currentRevisionID']==commit['currentRevisionID']==saved['savedOutputRevisionID'] and saved['dirty'] is False,'RECORDED_SAVE_NEW_COPY')
        need(reopened['sessionID']!=base['sessionID'] and reopened['sourceIdentity']['contentHash']==sha(pub) and
             reopened['currentRevisionID']==reopened['importedRevisionID'] and len(reopened['revisions'])==1 and
             reopened['revisions'][0]['contentHash']==sha(pub),'RECORDED_FRESH_ORDINARY_REOPEN')
        if uri is not None:
            t=r[role+':reopenedCurrentToken']
            need(t['sessionID']==reopened['sessionID'] and t['revisionID']==reopened['currentRevisionID'] and
                 t['pageID']==reopened['pageIDs'][page] and t['boundingQuads']==[quad(selected_rect(cmd))] and
                 t['engineObjectLocator']==f't035:annotation:{page}:{index}','REOPENED_CURRENT_TOKEN')
        records.append(dict(role=role,page=page,index=index,requestRevision=rid(request['expectedRevisionID']),
            committedRevision=rid(commit['currentRevisionID']),publishedSHA256=sha(pub),nativeAssertion='RECORDED_ONLY'))
        previous=saved; prior=f[role+'-CANONICAL.pdf']
    if not c['shared']:
        need(read(f['after-unsafe-current.pdf'])==read(f['SOURCE.pdf']),'RECORDED_UNSAFE_UNCHANGED')
        need(read(f['after-stale-current.pdf'])==read(f['add-CANONICAL.pdf']),'RECORDED_STALE_OUTER_CURRENT_OLD_TOKEN_UNCHANGED')
    return dict(status='PASS',nativeOutcome='NOT_INFERRED',records=records,
        sourceSafety='RECORDED native assertions: original/collision/drain; no new native/TCC measurement',
        staleQualification='RECORDED source constructs genuine R0 token under R1 outer request; no serialized refusal counter exposed',
        allQ2Accepted=False)

def raw(obj,key): return H.raw(obj,key)
def deref(obj): return H.deref(obj)
def rk(obj): return L.refkey(obj)
def subset(obj,excluded=()): return {k:raw(obj,k) for k in obj if k not in excluded}
def page_objects(pdf,parents=True): return H.ownership(pdf,parents)['leaves']
def annotations(pdf,page):
    obj=page_objects(pdf)[page][1]
    return list(deref(raw(obj,'/Annots'))) if '/Annots' in obj else []

def reader(path,ownership=True):
    # Reuse qualified bounded raw parser, never its profile/root/configuration.
    pdf=H.reader(path); total=0
    if ownership:
        tree=H.ownership(pdf)
        need(len(tree['nodes'])==3 and tree['nodes'][0][1]['/Count']==2,'CLOSED_FLAT_TWO_PAGE_TREE')
    from pypdf.generic import IndirectObject,StreamObject
    for generation,items in pdf.xref.items():
        for number in items:
            if number==0: continue
            obj=pdf.get_object(IndirectObject(number,generation,pdf))
            if isinstance(obj,StreamObject):
                need(isinstance(obj._data,bytes) and len(obj._data)<=CAP,'ENCODED_CAP')
                total+=len(obj.get_data()); need(total<=CAP,'DECODED_AGGREGATE_2MIB')
    return pdf

def original(f,c):
    need(sha(read(f['SOURCE.pdf']))==c['source'],'ORIGINAL_ROLE_SHA')
    pdf=reader(f['SOURCE.pdf']); tree=H.ownership(pdf)
    need(set(pdf.trailer)==({'/Root','/Size','/Info','/ID'} if c['ids'] else {'/Root','/Size','/Info'} if c['shared'] else {'/Root','/Size'}),'ORIGINAL_INFO_ID_PROFILE')
    need([len(annotations(pdf,p)) for p in (0,1)]==([2,1] if c['shared'] else [2,0]),'ORIGINAL_ASSOCIATIONS')
    for i,(_,p) in enumerate(tree['leaves']):
        need(list(p['/MediaBox'])==[0,0,612,792] and set(p['/Resources'])=={'/Font'} and
             set(p['/Resources']['/Font'])=={'/F1'} and p['/Resources']['/Font']['/F1']['/BaseFont']=='/Helvetica','ORIGINAL_TYPE1_PAGE')
        expected=('links page','internal destination')[i]
        need(p['/Contents'].get_data()==f'BT\n/F1 14 Tf\n72 700 Td\n({expected}) Tj\nET\n'.encode(),'ORIGINAL_LITERAL_STREAM')
    a=deref(annotations(pdf,0)[0]); need(a['/A']['/URI']=='https://example.com/path','ORIGINAL_URI')
    from pypdf.generic import NullObject
    d=deref(annotations(pdf,0)[1])['/A']['/D']
    need(rk(d[0])==rk(tree['leaves'][1][0]) and list(d[1:4])==['/XYZ',72,700] and isinstance(d[4],NullObject),'ORIGINAL_XYZ_PAGE')
    # Source hash fixes the full constructor, including exact null/date/private/ID
    # bytes. These literals crosscheck authority, not candidate-derived goldens.
    return pdf

def layout(c,s):
    labels=[[(p,i) for i in range(2 if p==0 else 1 if c['shared'] else 0)] for p in (0,1)]
    changed={}
    for cmd in c['commands'][:s['ordinal']+1]:
        role,op,p,i,uri=cmd
        if op=='add': labels[p].insert(i,('new',role)); changed[('new',role)]=cmd
        elif op=='remove': changed.pop(labels[p][i],None); labels[p].pop(i)
        else: changed[labels[p][i]]=cmd
    return labels,changed

def serialize(writer,path):
    buffer=io.BytesIO(); writer.write(buffer); data=buffer.getvalue()
    need(0<len(data)<=CAP,'QA_SERIALIZED_CAP'); return put(path,data)

def reference(source,c,s,path):
    """R0 only + literal cumulative commands. No candidate enters this function."""
    from pypdf.generic import NameObject,ArrayObject,TextStringObject
    w=L.clone_writer(source)
    for cmd in c['commands'][:s['ordinal']+1]:
        role,op,p,i,uri=cmd; page=w.pages[p]
        values=list(page.get('/Annots',[]))
        if op=='remove': values.pop(i)
        else:
            if op=='add':
                a=L.dictionary({'/Type':NameObject('/Annot'),'/Subtype':NameObject('/Link'),
                    '/Rect':L.number_array(selected_rect(cmd)),'/Border':L.number_array([0,0,0])})
                action=L.dictionary({})
            else:
                old=deref(values[i]); a=L.dictionary(subset(old))
                action=L.dictionary(subset(old['/A'],('/D','/URI','/S','/Dest'))) if '/A' in old else L.dictionary({})
                a.pop('/Dest',None)
            action[NameObject('/S')]=NameObject('/URI'); action[NameObject('/URI')]=TextStringObject(uri)
            a[NameObject('/A')]=w._add_object(action); ref=w._add_object(a)
            if op=='add': values.insert(i,ref)
            else: values[i]=ref
        if values: page[NameObject('/Annots')]=ArrayObject(values)
        else: page.pop('/Annots',None)
    return serialize(w,path)

def full_graph(a,b):
    g=H.RetainedGraph(a,b)
    g.compare(subset(a.trailer,('/Size',)),subset(b.trailer,('/Size',)),'trailer')
    for (ar,ao),(br,bo) in zip(g.ta['nodes'],g.tb['nodes']): g.compare(ao,bo,'physical:'+str(rk(ar)))
    return g

def retained(source,pdf,c,s):
    g=H.RetainedGraph(source,pdf); labels,changed=layout(c,s)
    g.compare(subset(source.trailer,('/Root','/Size')),subset(pdf.trailer,('/Root','/Size')),'trailer')
    sr,cr=source.trailer['/Root'],pdf.trailer['/Root']; g.bind(raw(source.trailer,'/Root'),raw(pdf.trailer,'/Root'),'catalog')
    g.compare(sr,cr,'catalog')
    selected_refs=set()
    for (ar,a),(br,b) in zip(g.ta['nodes'],g.tb['nodes']):
        if a['/Type']=='/Pages': g.compare(a,b,'Pages')
        else: g.compare(subset(a,('/Annots',)),subset(b,('/Annots',)),'Page:'+str(rk(ar)))
    for p in (0,1):
        values=annotations(pdf,p); need(len(values)==len(labels[p]),'ASSOCIATION_COUNT')
        for i,label in enumerate(labels[p]):
            if label[0]=='new': continue
            old=annotations(source,p)[label[1]]; new=values[i]
            if label in changed:
                g.bind(old,new,'selected-annotation'); selected_refs.add(rk(old))
                a,b=deref(old),deref(new)
                g.compare(subset(a,('/A','/Dest')),subset(b,('/A','/Dest')),'selected-nontarget-fields')
                if '/A' in a:
                    g.compare(subset(a['/A'],('/S','/URI','/D','/Dest')),subset(b['/A'],('/S','/URI','/D','/Dest')),'selected-action-retained-fields')
            else: g.compare(old,new,f'unselected:{p}:{label[1]}')
    return g,selected_refs

# Local, attributed adaptation of qualified imported-profile lexical_numbers.
# No mutation of that module's P/root/corpus/pins; exact numeric tokens retained.
def lexical_numbers(pdf,reference):
    from pypdf.generic import read_object
    key=rk(reference); need(key is not None and not pdf.xref_objStm,'LEXICAL_CLASSIC_XREF')
    stream=pdf.stream; old=stream.tell(); out={}; nodes=0
    try:
        stream.seek(pdf.xref[key[1]][key[0]]); header=stream.readline(128)
        need(re.fullmatch(rb'\s*'+str(key[0]).encode()+rb'\s+'+str(key[1]).encode()+rb'\s+obj\s*',header),'LEXICAL_HEADER')
        def ws():
            while True:
                b=stream.read(1)
                if b in (b' ',b'\t',b'\r',b'\n',b'\x00',b'\x0c'): continue
                if b==b'%': stream.readline(CAP); continue
                need(bool(b),'LEXICAL_EOF'); stream.seek(-1,1); return
        def parse(path,depth=0):
            nonlocal nodes
            nodes+=1; need(nodes<4096 and depth<24,'LEXICAL_CAP'); ws()
            pos=stream.tell(); head=stream.read(2); stream.seek(pos)
            if head==b'<<':
                stream.read(2); keys=set()
                while True:
                    ws(); pos=stream.tell(); end=stream.read(2)
                    if end==b'>>': return
                    stream.seek(pos); name=read_object(stream,pdf)
                    need(isinstance(name,str) and name.startswith('/') and name not in keys,'LEXICAL_KEY')
                    keys.add(name); parse(path+'/'+name,depth+1)
            elif head[:1]==b'[':
                stream.read(1); index=0
                while True:
                    ws(); b=stream.read(1)
                    if b==b']': return
                    stream.seek(-1,1); parse(path+'/'+str(index),depth+1); index+=1
            else:
                sample=stream.read(128); stream.seek(pos)
                ref=re.match(rb'[0-9]+\s+[0-9]+\s+R\b',sample)
                num=re.match(rb'[+-]?(?:\d+\.\d*|\.\d+|\d+)(?=[\s\[\]<>/()%]|$)',sample)
                if ref: stream.seek(pos+ref.end())
                elif num: out[path]=num[0].decode('ascii'); stream.seek(pos+num.end())
                else: read_object(stream,pdf)
        parse('$'); return out
    finally: stream.seek(old)

def retained_numbers(source,pdf,c,s):
    from pypdf.generic import IndirectObject
    g,selected=retained(source,pdf,c,s); rows=[]
    for left,right in g.forward.items():
        a=lexical_numbers(source,IndirectObject(*left,source)); b=lexical_numbers(pdf,IndirectObject(*right,pdf))
        exclude=('$//A/','$//Dest/') if left in selected else ()
        # Changed page annotation association is the sole page-array exception.
        exclude+=('$//Annots/',) if left in g.tree else ()
        keep=lambda d:{k:v for k,v in d.items() if k!='$//Length' and not any(k.startswith(x) for x in exclude)}
        need(keep(a)==keep(b),'RETAINED_NUMERIC_TOKEN_BYTES'); rows.append(dict(source=left,candidate=right,numbers=keep(a)))
    return rows

def compare_value(a,b,source,pdf):
    g=H.RetainedGraph(source,pdf); g.compare(a,b,'named-role'); return True

def info_check(source,pdf):
    compare_value(subset(source.trailer,('/Root','/Size','/ID')),subset(pdf.trailer,('/Root','/Size','/ID')),source,pdf)
    return True

def ids_check(source,pdf):
    return compare_value({k:raw(source.trailer,k) for k in source.trailer if k=='/ID'},
                         {k:raw(pdf.trailer,k) for k in pdf.trailer if k=='/ID'},source,pdf)

def encoded_check(source,pdf):
    g=H.RetainedGraph(source,pdf)
    for i in (0,1): g.compare(raw(page_objects(source)[i][1],'/Contents'),raw(page_objects(pdf)[i][1],'/Contents'),f'encoded-page:{i}')
    return g.streams

def fonts_check(source,pdf):
    g=H.RetainedGraph(source,pdf)
    for i in (0,1): g.compare(raw(page_objects(source)[i][1],'/Resources'),raw(page_objects(pdf)[i][1],'/Resources'),f'font-page:{i}')
    return True

def alias_roles(pdf,c,s,source=False):
    labels,changed=layout(c,s); roles={}
    for p in (0,1): roles['font:'+str(p)]=raw(page_objects(pdf)[p][1]['/Resources']['/Font'],'/F1')
    for p in (0,1):
        if not source: need(len(annotations(pdf,p))==len(labels[p]),'ALIAS_SOURCE_COMMAND_ASSOCIATION_COUNT')
        for i,label in enumerate(labels[p]):
            if label[0]=='new': continue
            a=deref(annotations(pdf,p)[label[1] if source else i])
            if label not in changed and '/A' in a: roles[f'action:{p}:{label[1]}']=raw(a,'/A')
            if '/Border' in a and rk(raw(a,'/Border')) is not None: roles[f'border:{p}:{label[1]}']=raw(a,'/Border')
    if c['shared']:
        cat=pdf.trailer['/Root']['/TypedPrivate']; inf=pdf.trailer['/Info']['/TypedPrivate']
        for name,key in [('font','/FontAlias'),('action','/URIAction'),('border','/BorderAlias')]: roles['catalog:'+name]=raw(cat,key)
        roles['info:font']=raw(inf,'/SourceFont'); roles['info:action']=raw(inf,'/SourceURIAction')
    need(all(rk(x) is not None for x in roles.values()),'ALIAS_REAL_INDIRECT_ROLES')
    return roles

def alias_check(source,pdf,c,s):
    a,b=alias_roles(source,c,s,True),alias_roles(pdf,c,s)
    need(set(a)==set(b),'ALIAS_ROLE_SET')
    matrix=lambda d:{x+'|'+y:rk(d[x])==rk(d[y]) for x in sorted(d) for y in sorted(d)}
    need(matrix(a)==matrix(b),'CROSS_ROOT_BIDIRECTIONAL_ALIAS_TOPOLOGY'); return matrix(b)

def unselected(source,pdf,c,s,actions=False):
    g=H.RetainedGraph(source,pdf); labels,changed=layout(c,s)
    for p in (0,1):
        values=annotations(pdf,p); need(len(values)==len(labels[p]),'UNSELECTED_ASSOCIATION_COUNT')
        for i,label in enumerate(labels[p]):
            if label[0]=='new' or label in changed: continue
            old=annotations(source,p)[label[1]]; new=values[i]
            if actions:
                a,b=deref(old),deref(new)
                g.compare({k:raw(a,k) for k in a if k in ('/A','/Dest')},
                          {k:raw(b,k) for k in b if k in ('/A','/Dest')},f'unselected-action:{p}:{label[1]}')
            else: g.compare(old,new,f'unselected-annotation:{p}:{label[1]}')
    return True

def association(expected,pdf):
    g=H.RetainedGraph(expected,pdf)
    for p in (0,1):
        a,b=annotations(expected,p),annotations(pdf,p)
        need(len(a)==len(b),'SOURCE_COMMAND_ASSOCIATION_COUNT')
        g.compare(a,b,f'ordered-annotation-association:{p}')
    return True

def safe_uri(value):
    if not isinstance(value,str) or not 0<len(value.encode('utf8'))<=2048: return False
    if any(x.isspace() or ord(x)<32 or ord(x)==127 for x in value): return False
    parts=urllib.parse.urlsplit(value)
    if parts.scheme not in ('http','https') or not parts.hostname or parts.username is not None or parts.password is not None: return False
    current=value
    for i in range(4):
        if re.search(r'%(?![0-9A-Fa-f]{2})',current): return False
        decoded=urllib.parse.unquote(current,errors='strict')
        if '\\' in decoded or any(ord(x)<32 or ord(x)==127 for x in decoded): return False
        if decoded==current or '%' not in decoded: return True
        current=decoded
    return False

def selected_checks(expected,pdf,c,s,name):
    cmd=s['command']; role,op,p,i,uri=cmd
    if op=='remove': return True
    values=annotations(pdf,p); need(i<len(values),'SOURCE_COMMAND_SELECTED_OCCURRENCE_MISSING')
    a=deref(values[i]); b=deref(annotations(expected,p)[i]); action=deref(a.get('/A',{}))
    if name=='SelectedURI':
        need(action.get('/URI')==uri and getattr(action.get('/URI'),'original_bytes',None)==uri.encode('ascii'),'EXACT_LITERAL_STORED_URI_BYTES')
    elif name=='SafeURI': need(safe_uri(action.get('/URI')),'UNSAFE_URI_PAYLOAD')
    elif name=='SelectedRect': need(list(a.get('/Rect',[]))==selected_rect(cmd),'LITERAL_SELECTED_RECT')
    elif name=='SelectedBorder': compare_value({'/Border':raw(b,'/Border')},{'/Border':raw(a,'/Border')},expected,pdf)
    else:
        need(set(a)==set(b) and a.get('/Type')=='/Annot' and a.get('/Subtype')=='/Link' and '/Dest' not in a,'CLOSED_ANNOTATION_FIELDS')
        compare_value(subset(b,('/A','/Rect','/Border')),subset(a,('/A','/Rect','/Border')),expected,pdf)
        need(rk(raw(a,'/A')) is not None and set(action)==set(b['/A']) and action.get('/S')=='/URI','CLOSED_ACTION_TYPE_AND_FIELDS')
        compare_value(subset(b['/A'],('/URI',)),subset(action,('/URI',)),expected,pdf)
        if op=='add': need(set(a)=={'/Type','/Subtype','/Rect','/A','/Border'} and list(a['/Border'])==[0,0,0],'CLOSED_NEW_LINK_ZERO_BORDER')
    return True

class ConsumerInfrastructure(RuntimeError):
    """Failure of an invoked consumer/extractor, never a document predicate."""

def consumer_call(function):
    try: return function()
    except Exception as exc:
        raise ConsumerInfrastructure(type(exc).__name__+':'+str(exc)[:700]) from exc

def attempt(function):
    try: return dict(status='PASS',value=function())
    except (Refused,H.Refused) as e: return dict(status='FAIL',kind='predicateRefusal',reason=str(e)[:700])
    except Exception as e: return dict(status='FAIL',kind='infrastructure',reason=type(e).__name__+':'+str(e)[:700])

def structure(source,pdf,expected,c,s):
    functions={
      'pageOwnership':lambda: bool(H.ownership(pdf)),
      'retainedGraph':lambda: len(retained(source,pdf,c,s)[0].forward),
      'completeReferenceGraph':lambda: len(full_graph(expected,pdf).forward),
      'retainedNumericTokens':lambda: retained_numbers(source,pdf,c,s),
      'InfoIntegrity':lambda: info_check(source,pdf), 'TrailerIDs':lambda: ids_check(source,pdf),
      'EncodedStreams':lambda: encoded_check(source,pdf), 'FontBindings':lambda: fonts_check(source,pdf),
      'AliasTopology':lambda: alias_check(source,pdf,c,s),
      'UnselectedActions':lambda: unselected(source,pdf,c,s,True),
      'UnselectedAnnotations':lambda: unselected(source,pdf,c,s),
      'Association':lambda: association(expected,pdf)}
    for k in ('SelectedURI','SafeURI','SelectedRect','SelectedFields','SelectedBorder'):
        functions[k]=lambda k=k:selected_checks(expected,pdf,c,s,k)
    return {k:attempt(f) for k,f in functions.items()}

def text(pdf,path,work,lock,kind):
    wanted=['links page','internal destination']
    if kind=='pypdfText': values=consumer_call(lambda: [p.extract_text(extraction_mode='plain') for p in pdf.pages])
    else:
        data=consumer_call(lambda: H.tool('pdftotext',['-f','1','-l','2','-enc','UTF-8','-eol','unix',str(path),'-'],lock,work))
        parts=data.decode('utf8','strict').split('\f'); need(len(parts)==3 and not parts[-1].strip(),'TWO_PAGE_EXTRACTION'); values=parts[:2]
    need(len(values)==2 and all(isinstance(v,str) for v in values),'TEXT_PAGE_COUNT')
    need([v.strip(' \t\r\n') for v in values]==wanted,'EXACT_FULL_TEXT_PER_PAGE')
    need([v.count(w) for v,w in zip(values,wanted)]==[1,1],'EXACT_TEXT_ONCE_PER_PAGE')
    return dict(rawPerPage=values,fullExpected=wanted,counts=[1,1])

def rgb_relations(a,b):
    need(set(a)==set(b)==set(VIEWS),'EXACT_FOUR_RGB_VIEWS')
    out=[]
    for d,p in VIEWS:
        x,y=a[(d,p)],b[(d,p)]
        need((x['width'],x['height'])==(y['width'],y['height']) and len(x['rgb'])==len(y['rgb']),'RGB_DIMENSIONS')
        count=sum(u!=v for u,v in zip(x['rgb'],y['rgb']))
        out.append(dict(view=f'{d}-page{p}',equal=count==0,differingChannels=count,referenceRGB=x['rgbSHA256'],actualRGB=y['rgbSHA256']))
    return out

def analyze(source,pdf,path,expected,refs,c,s,work,lock,label):
    checks=structure(source,pdf,expected,c,s)
    for k in ('pypdfText','popplerText'): checks[k]=attempt(lambda k=k:text(pdf,path,work,lock,k))
    # Every analysis, including every mutant, measures all four full RGB views.
    views=H.render(path,work,label,lock); relations=rgb_relations(refs,views)
    checks['wholeRGB']=dict(status='PASS' if all(x['equal'] for x in relations) else 'FAIL',value=relations)
    need(set(checks)==set(PREDICATES),'FULL_VALIDATOR_PREDICATE_SET')
    return dict(status='PASS' if all(x['status']=='PASS' for x in checks.values()) else 'FAIL',
       checks=checks,RGB=relations,views=H.public_views(views)),views

def prepare_reference(c,s,f,work,lock):
    source=original(f,c)
    path=reference(source,c,s,work/'reference.pdf'); expected=reader(path)
    # No actual candidate has been parsed at this point.
    retained(source,expected,c,s); retained_numbers(source,expected,c,s)
    for k in ('SelectedURI','SafeURI','SelectedRect','SelectedFields','SelectedBorder'): selected_checks(expected,expected,c,s,k)
    refs=H.render(path,work,'reference',lock)
    source_text={k:text(source,f['SOURCE.pdf'],work,lock,k) for k in ('pypdfText','popplerText')}
    return source,expected,refs,source_text

def unselected_slot(c,s):
    labels,changed=layout(c,s)
    return next((p,i) for p in (0,1) for i,label in enumerate(labels[p]) if label[0]!='new' and label not in changed)

def raw_annotations(pdf,page,parents=True):
    p=page_objects(pdf,parents)[page][1]
    return list(deref(raw(p,'/Annots'))) if '/Annots' in p else []

def property_value(pdf,c,s,kind):
    """Named physical meaning after fresh parse; never a generic rejection flag."""
    if kind=='parent-orphan':
        tree=H.ownership(pdf,False); page=tree['leaves'][0][1]
        parent=raw(page,'/Parent') if '/Parent' in page else None
        return dict(present=parent is not None,pointsToActualRoot=rk(parent)==rk(tree['nodes'][0][0]),
                    type=str(deref(parent).get('/Type')) if parent is not None else None)
    if kind=='page-order': return [sha(p['/Contents']._data) for _,p in page_objects(pdf)]
    if kind=='info-private-producer-dates':
        return L.frozen(pdf,{k:raw(pdf.trailer,k) for k in pdf.trailer if k=='/Info'})
    if kind=='ID-presence': return [v.original_bytes.hex() for v in pdf.trailer['/ID']] if '/ID' in pdf.trailer else None
    if kind=='encoded-only':
        return [dict(stored=sha(p['/Contents']._data),decoded=sha(p['/Contents'].get_data()),
                     filter=str(p['/Contents'].get('/Filter')),params=str(p['/Contents'].get('/DecodeParms'))) for _,p in page_objects(pdf)]
    if kind=='font-binding':
        return [L.frozen(pdf,raw(p['/Resources'],'/Font')) for _,p in page_objects(pdf)]
    if kind=='equal-value-alias-split':
        roles=alias_roles(pdf,c,s)
        return {x+'|'+y:rk(roles[x])==rk(roles[y]) for x in sorted(roles) for y in sorted(roles)}
    if kind=='unselected-action':
        p,i=(1,0) if c['shared'] else unselected_slot(c,s)
        a=deref(annotations(pdf,p)[i]); return L.frozen(pdf,{k:raw(a,k) for k in a if k in ('/A','/Dest')})
    if kind in ('unselected-link-drop','restore-removed','wrong-removal'):
        return [L.frozen(pdf,raw_annotations(pdf,p)) for p in (0,1)]
    role,op,p,i,uri=s['command']; a=deref(annotations(pdf,p)[i])
    if kind in ('wrong-URI','unsafe-URI','same-URI-different-stored-bytes'):
        v=a['/A']['/URI']; return dict(text=str(v),stored=v.original_bytes.hex())
    if kind=='selected-rect': return list(a['/Rect'])
    if kind=='selected-border': return list(a['/Border'])
    if kind=='selected-fields':
        return dict(keys=sorted(a),flags=str(a.get('/F')),actionKeys=sorted(a['/A']),actionType=str(a['/A'].get('/Type')))
    raise Refused('UNKNOWN_NAMED_PROPERTY')

def corrupt_parent_bytes(data,writer):
    """After pypdf serialization: no auto-parent repair can hide the adversary.

    Closed classic-xref repack only. The bad parent is the mutant's OWN catalog,
    not a foreign reader's tree. Fresh raw ownership inspection must see it.
    """
    page=writer.pages[0].indirect_reference; root=writer._root_object.indirect_reference
    objects={}
    for m in re.finditer(rb'(?m)^(\d+) (\d+) obj\s*\n(.*?)\nendobj\s*\n',data,re.S):
        key=(int(m[1]),int(m[2])); need(key not in objects,'PARENT_MUTANT_OBJECT_DUPLICATE'); objects[key]=m[3]
    need((page.idnum,page.generation) in objects and all(g==0 for _,g in objects),'PARENT_MUTANT_CLASSIC')
    key=(page.idnum,page.generation)
    body,n=re.subn(rb'/Parent\s+\d+\s+\d+\s+R\b',f'/Parent {root.idnum} {root.generation} R'.encode(),objects[key])
    need(n==1,'PARENT_MUTANT_SINGLE_RAW_SLOT'); objects[key]=body
    trailer=re.search(rb'\btrailer\s*(<<.*?>>)\s*startxref\b',data,re.S)
    need(trailer is not None,'PARENT_MUTANT_TRAILER'); count=max(n for n,_ in objects)+1
    need(set(objects)=={(n,0) for n in range(1,count)},'PARENT_MUTANT_CONTIGUOUS_OBJECTS')
    out=bytearray(b'%PDF-1.4\n'); offsets=[0]
    for n in range(1,count): offsets.append(len(out)); out.extend(f'{n} 0 obj\n'.encode()+objects[(n,0)]+b'\nendobj\n')
    xref=len(out); out.extend(f'xref\n0 {count}\n0000000000 65535 f \n'.encode())
    for offset in offsets[1:]: out.extend(f'{offset:010d} 00000 n \n'.encode())
    out.extend(b'trailer\n'+trailer[1]+f'\nstartxref\n{xref}\n%%EOF\n'.encode()); return bytes(out)

def mutant(normal,source,c,s,kind,path):
    from pypdf.generic import NameObject as N,TextStringObject as T,ArrayObject as A,ByteStringObject as B
    w=L.clone_writer(normal); role,op,p,i,uri=s['command']
    page=w.pages[p]; a=deref(page.get('/Annots',[])[i]) if op!='remove' else None
    if kind=='parent-orphan': pass  # Applied to serialized bytes below.
    elif kind=='page-order': w._pages.get_object()['/Kids'].reverse()
    elif kind=='info-private-producer-dates':
        if w._info is None: w._info=w._add_object(L.dictionary({}))
        info=deref(w._info)
        for key in ('/Producer','/CreationDate','/ModDate'): info[N(key)]=T('QA-LOST-ORIGINAL')
        if '/TypedPrivate' in info: info['/TypedPrivate'].pop('/Canary',None)
    elif kind=='ID-presence':
        if c['ids']:
            w._ID=None
        else: w._ID=A([B(b'wrong-id-A'),B(b'wrong-id-B')])
    elif kind=='encoded-only':
        stream=w.pages[0]['/Contents']; decoded=stream.get_data()
        stream._data=zlib.compress(decoded); stream[N('/Filter')]=N('/FlateDecode'); stream.pop('/DecodeParms',None)
    elif kind=='font-binding':
        fonts=w.pages[1]['/Resources']['/Font']
        fonts[N('/F1')]=w._add_object(L.dictionary({'/Type':N('/Font'),'/Subtype':N('/Type1'),'/BaseFont':N('/Courier')}))
    elif kind=='equal-value-alias-split':
        if c['shared']:
            other=deref(w.pages[1]['/Annots'][0]); other[N('/A')]=w._add_object(L.dictionary(subset(other['/A'])))
        else:
            fonts=w.pages[1]['/Resources']['/Font']; fonts[N('/F1')]=w._add_object(L.dictionary(subset(fonts['/F1'])))
    elif kind=='unselected-action':
        q,j=(1,0) if c['shared'] else unselected_slot(c,s)
        action=deref(w.pages[q]['/Annots'][j])['/A']
        if action['/S']=='/URI': action[N('/URI')]=T('https://example.net/wrong-retained%2Furi')
        else: action['/D'][0]=w.pages[0].indirect_reference
    elif kind=='unselected-link-drop':
        q,j=unselected_slot(c,s); values=w.pages[q]['/Annots']; values.pop(j)
        if not values: w.pages[q].pop('/Annots',None)
    elif kind in ('restore-removed','wrong-removal'):
        values=list(w.pages[p].get('/Annots',[]))
        if c['shared']:
            # Only the URI-selected source occurrence is restored. /P points to
            # this writer's physical page; no foreign page/GoTo clone is retained.
            src=deref(annotations(source,p)[0])
            restored=L.dictionary({k:v.clone(w) for k,v in src.items() if k not in ('/P','/A')})
            restored[N('/P')]=w.pages[p].indirect_reference
            action=L.dictionary({'/Type':N('/Action'),'/S':N('/URI'),'/URI':T('http://example.org/changed?q=1#two')})
        else:
            restored=L.dictionary({'/Type':N('/Annot'),'/Subtype':N('/Link'),'/Rect':L.number_array([350,600,500,630]),'/Border':L.number_array([0,0,0])})
            action=L.dictionary({'/S':N('/URI'),'/URI':T('https://example.com/edited')})
        restored[N('/A')]=w._add_object(action); values.insert(i,w._add_object(restored))
        if kind=='wrong-removal': values.pop(1)  # Literal original internal Link.
        w.pages[p][N('/Annots')]=A(values)
    elif kind=='same-URI-different-stored-bytes':
        # Valid UTF-16 PDF string with the same decoded URL: the source-literal
        # ASCII payload contract must independently reject changed stored bytes.
        a['/A'][N('/URI')]=B(b'\xfe\xff'+uri.encode('utf-16-be'))
    elif kind in ('wrong-URI','unsafe-URI'):
        a['/A'][N('/URI')]=T('https://example.net/wrong%2Fpayload' if kind=='wrong-URI' else 'javascript:neverExecuted()')
    elif kind=='selected-rect': a[N('/Rect')]=L.number_array([v+(5 if n in (0,2) else 0) for n,v in enumerate(selected_rect(s['command']))])
    elif kind=='selected-fields':
        if '/Type' in a['/A']: a['/A'].pop('/Type')
        else: a[N('/F')]=L.number_array([4])[0]
    elif kind=='selected-border': a[N('/Border')]=L.number_array([0,0,1 if list(a['/Border'])==[0,0,0] else 0])
    else: raise Refused('UNKNOWN_MUTANT')
    buffer=io.BytesIO(); w.write(buffer); data=buffer.getvalue()
    if kind=='parent-orphan': data=corrupt_parent_bytes(data,w)
    need(len(data)<=CAP,'MUTANT_INPUT_CAP'); return put(path,data)

def positive(s,files,work,lock):
    c=case_for(s); f=files[c['key']]
    source,expected,refs,source_text=prepare_reference(c,s,f,work,lock)
    receipt=receipt_checks(c,s,f)
    path=f[s['command'][0]+'-ACTUAL-PUBLISHED.pdf']; actual=reader(path)
    row,_=analyze(source,actual,path,expected,refs,c,s,work,lock,'published')
    return dict(row,id=s['id'],sourceText=source_text,receipt=receipt,publishedSHA256=sha(read(path)),
                referenceSHA256=sha(read(work/'reference.pdf')),referenceAuthority='R0_AND_LITERAL_CUMULATIVE_COMMANDS')

def negative(plan,s,files,work,lock,positive_pass):
    row=dict(id=plan['id'],stage=s['id'],kind=plan['kind'],expectedPredicate=plan['predicate'],
             status='UNRUN',normalStatus='UNRUN',mutantStatus='UNRUN',namedRefusal='UNRUN')
    try: return negative_body(plan,s,files,work,lock,positive_pass,row)
    except Exception as exc:
        # Preserve any completed normal measurement. An error constructing,
        # parsing or consuming a mutant is never its named-property refusal.
        return dict(row,status='FAIL',kind='constructionOrInfrastructure',namedRefusal='UNRUN',
                    reason=type(exc).__name__+':'+str(exc)[:900])

def pair_qualifies(mutated,predicate,rgb_ok):
    named=mutated['checks'][predicate]
    infrastructure=any(x.get('kind')=='infrastructure' for x in mutated['checks'].values())
    return mutated['status']=='FAIL' and named['status']=='FAIL' and named.get('kind')=='predicateRefusal' and rgb_ok and not infrastructure

def negative_body(plan,s,files,work,lock,positive_pass,row):
    if not positive_pass: return dict(row,reason='Published full-profile positive did not PASS')
    c=case_for(s); f=files[c['key']]
    source,expected,refs,_=prepare_reference(c,s,f,work,lock)
    receipt_checks(c,s,f)
    actual=reader(f[s['command'][0]+'-ACTUAL-PUBLISHED.pdf'])
    normalpath=serialize(L.clone_writer(actual),work/'normal.pdf'); normal=reader(normalpath)
    normal_result,normalviews=analyze(source,normal,normalpath,expected,refs,c,s,work,lock,'normal')
    row.update(normal=normal_result,normalStatus=normal_result['status'])
    if normal_result['status']!='PASS': return dict(row,status='FAIL',reason='Serialized same-profile normal full validator failed')
    before=property_value(normal,c,s,plan['kind'])
    mutantpath=mutant(normal,source,c,s,plan['kind'],work/'mutant.pdf')
    # Fresh strict parser, raw parent/property inspection BEFORE pdf.pages can
    # flatten or repair backlinks. Invalid ownership is a measured predicate.
    changed=reader(mutantpath,ownership=False); after=property_value(changed,c,s,plan['kind'])
    need(read(mutantpath)!=read(normalpath),'SERIALIZED_MUTANT_BYTES_MUST_DIFFER')
    need(before!=after,'NAMED_PHYSICAL_PROPERTY_DID_NOT_CHANGE')
    if plan['kind']=='same-URI-different-stored-bytes':
        need(before['text']==after['text'] and before['stored']!=after['stored'],'SAME_DECODED_URI_DIFFERENT_RAW_STRING')
    if plan['kind']=='encoded-only': need([x['decoded'] for x in before]==[x['decoded'] for x in after],'ENCODED_ONLY_SAME_DECODED')
    mutated,mutantviews=analyze(source,changed,mutantpath,expected,refs,c,s,work,lock,'mutant')
    relations=rgb_relations(normalviews,mutantviews)
    measured=[int(x['view'][-1]) for x in relations if not x['equal']]
    expected_changes=sorted(plan['changedPages']*2)
    rgb_ok=sorted(measured)==expected_changes
    named=mutated['checks'][plan['predicate']]
    ok=pair_qualifies(mutated,plan['predicate'],rgb_ok)
    return dict(row,status='PASS' if ok else 'FAIL',normal=normal_result,normalStatus='PASS',mutant=mutated,
        mutantStatus=mutated['status'],namedRefusal=named,propertyBefore=before,propertyAfter=after,
        propertyChanged=True,normalSHA256=sha(read(normalpath)),mutantSHA256=sha(read(mutantpath)),
        normalToMutantRGB=relations,expectedChangedPages=plan['changedPages'],measuredRGBRelationPassed=rgb_ok,
        reason='Measured named refusal' if ok else 'Named refusal, infrastructure or RGB relation not qualified')

def planned_files():
    names={'planned-inventory.json','report.json'}
    for s in STAGES:
        prefix='positive-'+s['id']; names.update(prefix+'/'+x for x in ('reference.pdf','job-result.json'))
        for label in ('reference','published'):
            names.update(f'{prefix}/{label}-{d}-{p}.png' for d,p in VIEWS)
    for plan in PLAN:
        prefix='negative-'+plan['id']; names.update(prefix+'/'+x for x in ('reference.pdf','normal.pdf','mutant.pdf','job-result.json'))
        for label in ('reference','normal','mutant'):
            names.update(f'{prefix}/{label}-{d}-{p}.png' for d,p in VIEWS)
    return names

def inventory(output,allowed):
    files=[]; total=0
    allowed_dirs={str(Path(x).parent) for x in allowed if '/' in x}
    for parent,dirs,names in os.walk(output,followlinks=False):
        p=Path(parent); pathcheck(p,E)
        need(stat.S_IMODE(p.stat().st_mode)==0o700,'OUTPUT_DIRECTORY_MODE')
        need(len(dirs)<=128 and len(names)<=128,'OUTPUT_ENTRY_CAP')
        for name in dirs:
            q=pathcheck(p/name,E)
            need(str(q.relative_to(output)) in allowed_dirs and q.is_dir(),'UNPLANNED_OUTPUT_DIRECTORY')
        for name in names:
            q=pathcheck(p/name,E); st=q.stat(); rel=str(q.relative_to(output))
            need(rel in allowed and stat.S_ISREG(st.st_mode) and stat.S_IMODE(st.st_mode)==0o600 and st.st_nlink==1 and
                 0<st.st_size<=32*1024*1024,'UNPLANNED_OR_NONPRIVATE_OUTPUT')
            total+=st.st_size; files.append(dict(path=rel,bytes=st.st_size))
    need(len(files)<=len(allowed) and total<=512*1024*1024,'GLOBAL_OUTPUT_BUDGET')
    return dict(files=len(files),bytes=total,fileCap=len(allowed),aggregateByteCap=512*1024*1024,members=files)

def job(function,work,output,allowed):
    # Global inventory checked before EVERY fork, in addition to the unchanged
    # qualified helper's per-job limits and terminal reap.
    inventory(output,allowed); work.mkdir(mode=0o700)
    try:
        row=H.bounded(function,work)
    except Exception as exc:
        row=dict(status='FAIL',kind='infrastructureOrConstructor',reason=type(exc).__name__+':'+str(exc)[:900])
    inventory(output,allowed); return row

def counts(rows):
    return {k:sum(x['status']==k for x in rows) for k in ('PASS','FAIL','UNRUN','SKIP')}

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',required=True,type=Path); parser.add_argument('--output',required=True,type=Path)
    args=parser.parse_args(); os.umask(0o077)
    output=pathcheck(args.output,E,exists=False)
    need(output.parent==E and re.fullmatch(r'typed-uri-forensics-[A-Za-z0-9-]+',output.name),'NEW_OWNED_OUTPUT_ROOT')
    need(not output.exists(),'NO_OVERWRITE_OUTPUT'); output.mkdir(mode=0o700)
    allowed=planned_files()
    need(len(STAGES)==9 and len(PLAN)==117 and len({p['id'] for p in PLAN})==117,'FIXED_PLAN_DENOMINATORS')
    dump(output/'planned-inventory.json',dict(stages=STAGES,controls=PLAN,files=sorted(allowed),
        predicates=PREDICATES,positiveViews=36,referenceViews=36,allQ2Accepted=False,nativeOutcome='NOT_INFERRED'))
    report=dict(schemaVersion=1,profile='T038 closed typed URI 4-source/9-publication',status='FAIL',
       sourceAuthorship='SOURCE_PREPARED_ONLY; execution status supplied solely by this actual invocation',
       allQ2Accepted=False,taskAcceptance=False,releaseAcceptance=False,nativeOutcome='NOT_INFERRED',
       nativeResults='Consult archived xcresult: 0/3 RED then 3/3 GREEN; separate46/46 and UI1/1 are recorded evidence, not rerun here',
       nativeBoundary='Unchanged unsandboxed main / one signed sandboxed worker / sole native owner; not independently executed by this verifier',
       UI='Separate native supplement only; no tenth core case and no independently exported selected meta.pdf source payload',
       limits=LIMITS,plannedStages=9,plannedNegatives=117,positiveStages=[],pairedNegatives=[],
       sourcePins=PINS,setupStatus='UNRUN',sourceExitStatus='UNRUN')
    try:
        lock=setup(); files,artifacts=manifest(args.manifest)
        report.update(setupStatus='PASS',artifactInventory=artifacts)
        for s in STAGES:
            row=job(lambda s=s:positive(s,files,output/('positive-'+s['id']),lock),
                    output/('positive-'+s['id']),output,allowed)
            report['positiveStages'].append(dict(row,id=s['id'],nativeOutcome='NOT_INFERRED',allQ2Accepted=False))
        for plan in PLAN:
            s=next(s for s in STAGES if s['id']==plan['stage'])
            normal_pass=next(x['status']=='PASS' for x in report['positiveStages'] if x['id']==s['id'])
            work=output/('negative-'+plan['id'])
            row=job(lambda plan=plan,s=s,work=work,normal_pass=normal_pass:negative(plan,s,files,work,lock,normal_pass),
                    work,output,allowed)
            report['pairedNegatives'].append(dict(row,id=plan['id'],nativeOutcome='NOT_INFERRED',allQ2Accepted=False))
        verify_current_source_epoch()
        verify_own_source()
        report['sourceExitStatus']='PASS'
    except Exception as exc:
        report['error']=dict(kind='inputToolchainOrInfrastructure',reason=type(exc).__name__+':'+str(exc)[:1000])
    # Every planned row gets exactly one terminal result, including setup failure.
    for key,plans in [('positiveStages',STAGES),('pairedNegatives',PLAN)]:
        observed={r['id'] for r in report[key]}; need(len(observed)==len(report[key]),'NO_DUPLICATE_TERMINALS')
        for plan in plans:
            if plan['id'] not in observed:
                report[key].append(dict(id=plan['id'],status='UNRUN',reason='Setup or earlier infrastructure failed',nativeOutcome='NOT_INFERRED',allQ2Accepted=False))
        need({r['id'] for r in report[key]}=={p['id'] for p in plans},'NO_DROPPED_PLANNED_ROWS')
    report['counts']=dict(positiveStages=counts(report['positiveStages']),pairedNegatives=counts(report['pairedNegatives']))
    report['denominators']=dict(methodRecords=3,sourceCases=4,attachments=63,publishedStages=9,
       positiveFullRGBViewsPlanned=36,referenceFullRGBViewsPlanned=36,pairedControlsPlanned=117,
       pairedNormalViewsPlanned=468,pairedMutantViewsPlanned=468,pairedReferenceViewsPlanned=468)
    report['status']='PASS' if report['setupStatus']==report['sourceExitStatus']=='PASS' and all(
       x['status']=='PASS' for x in report['positiveStages']+report['pairedNegatives']) else 'FAIL'
    report['ownedOutputInventoryBeforeReport']=inventory(output,allowed)
    dump(output/'report.json',report); inventory(output,allowed)
    print(json.dumps(dict(status=report['status'],allQ2Accepted=False,nativeOutcome='NOT_INFERRED',
       counts=report['counts'],report=str((output/'report.json').relative_to(ROOT)))))
    return 0 if report['status']=='PASS' else 1

if __name__=='__main__':
    try: raise SystemExit(main())
    except Exception as exc:
        print(json.dumps(dict(status='FAIL',allQ2Accepted=False,nativeOutcome='NOT_INFERRED',
            gate='input/toolchain/output infrastructure',error=type(exc).__name__+':'+str(exc)[:800])),file=sys.stderr)
        raise SystemExit(2)
