#!/usr/bin/env python3
"""Closed imported-background T038 supplement. SOURCE_PREPARED_ONLY.
Parent executes AFTER author exit; no native outcome or task acceptance inferred.
Only actual default T036 R0 plus explicit caller intent supplies references.
"""
from __future__ import annotations
import argparse
import copy
import hashlib
import io
import json
import os
from pathlib import Path
import re
import runpy
import stat
import sys
from types import SimpleNamespace

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
E = ROOT/'Documentation/Evidence/T038'
AUTHOR = E/'imported-presentation-forensic-source'
CORPUS = E/'imported-presentation-native-green-attachments'
FREEZE = ROOT/'.scratch/t038-imported-review-frozen/hashes.json'
CAP = 2*1024*1024
SOURCE = '0de0d38b2cb7b021b1c225b79807ebec1a431730b1af91d216dcafaf975c9084'
PINS = {
 'Tests/Tools/verify-presentation-roundtrip.py':'595f1068d5302a6bd5c664fafe223251a25317a8b424f84bae0409d016d9c92c',
 'Tests/Tools/verify-text-font-profile-roundtrip.py':'22eca0c4ddd2e1feee836fc299cea30f6dbfa147239675498832f1d0567cd109',
 'Tests/Tools/verify-mixed-text-metadata-roundtrip.py':'f47e009c01760bdefcb474eeb7fef3e49fd14bd8e3b88d20cf26dedbb50662ba',
 'Tests/Tools/verify-output.py':'2e81171357df060d34887e879e62997dde760755b4e1b89cd59f6b4bb2338476',
 'Tests/Tools/toolchain-lock.json':'fe8bfed642f14dd14f29c6e8b68cbd000a49a0ed17de7493f929d186c2909566',
 '.scratch/t038-imported-review-frozen/hashes.json':'c7046bfb8af4492ef2b8bf75c9271d6ee9f3534d3cdcaad7063dd20c4e2eeb55',
 'Documentation/Evidence/T038/imported-presentation-native-green-attachments/manifest.json':'fee7591bf599eac05ce24f0a32d10e0d509dc8a26de101ec5762592a92bf570b',
 'Tests/Corpus/manifest.json':'202c59705eb7b1c8c0879969669e8784852dcdb4d68a9ae5c8f149bb80cd721d',
 'Documentation/Evidence/T038/imported-presentation-forensic-source/seals/inputs.before.sha256':'586426f946cf7f4eb0551ccdd7812bb86b6ef1dacb37e70b174659bac9ce0d09',
 'Documentation/Evidence/T038/imported-presentation-forensic-source/seals/old-inputs.during-source.sha256':'a851b282c2d49ba15688336763ff29bb0d6ad4a09558b524119b64019a32d0b6',
}
COMMON = ['Q2-UNDO','Q2-REDO','Q2-STALE','Q2-SAVEAS','Q2-SOURCE']
CASES = [dict(key='CHANGE',base='Q2-BG-CHANGE',bytes=1285,
 sha='afb99574359f97afb930cb5f3d26501d5c2a9d553f72d8df827025ab07ce71c0'),
 dict(key='REMOVE',base='Q2-BG-REMOVE',bytes=988,
 sha='a75fbbe38332186baaa071de62e92edbf0a77d4553a06cd511f5a6879a366fce')]
for c in CASES:
    c['id'] = 'T038-PRES-IMPORTED-BG-'+c['key']
    c['method'] = 'EditingImportedPresentationRoundTripTests/testQ2ImportedBackground'+c['key'].title()+'PublishedCopy()'
# Fixed finite plan BEFORE consumers. Grouped survivors mutate BOTH roles and
# measure both, rather than multiplying a Cartesian matrix. No font controls.
SHARED = [('survivorDrop','retainedGraph',(1,2)),('survivorMove','retainedGraph',(1,2)),
 ('survivorRecolor','retainedGraph',(1,2)),('encodedOnly','retainedGraph',()),
 ('LangLoss','retainedGraph',()),('InfoProducer','retainedGraph',()),
 ('IDAddition','retainedGraph',()),('catalogUnknown','retainedGraph',()),
 ('pageSwap','retainedGraph',(1,2)),('leafParent','retainedGraph',()),
 ('resourceUnknown','resources',()),('alpha','resources',(0,)),('blendUnknown','resources',())]
CHANGE = [('wrongRGB','paint',(0,)),('partialBlue','paint',(0,)),('transform','paint',(0,)),
 ('missingBlue','paint',(0,)),('retainedRed','paint',()),('foreignTag','paint',()),
 ('duplicateTag','paint',()),('unknownMark','paint',())]
REMOVE = [('restoredRed','paint',(0,)),('insertBlue','paint',(0,)),
 ('invisiblePath','paint',()),('insertTag','paint',()),('unknownMark','paint',())]
PLAN = [dict(id=c['id']+'--'+k,case=c['key'],kind=k,predicate=p,changedPages=list(v))
        for c in CASES for k,p,v in SHARED+(CHANGE if c['key']=='CHANGE' else REMOVE)]
for control in PLAN:
    if control['kind']=='alpha' and control['case']=='REMOVE': control['changedPages']=[]
PREDICATES = ['retainedGraph','resources','paint','pypdfText','popplerText','wholeRGB']
PDFROLES = ['SOURCE-R0','R1-CANONICAL','R1-PUBLISHED','R1-REOPENED','UNDO-R0','REDO-R1']
CONTEXTS = ['R0','R1','R1-healthy-after-stale','fresh-published-reopen','undo-R0','redo-R1']
OBSERVATIONS = ['SOURCE','R1-canonical','R1-published','R1-reopen','undo-original','redo']
ROLES = {**{k:'pdf' for k in PDFROLES},**{k+'-observation':'json' for k in OBSERVATIONS},
 **{k+'-'+s:'json' for k in CONTEXTS for s in ('context','client','descriptor-balance')},
 'partial-or-final':'json','cleanup':'json'}
VIEWS = [f'{d}-page{p}' for d in (72,144) for p in (1,2,3)]
LIMITS = ['Finite default T036 imported path, explicit USER background intent only; not recognition of arbitrary content.',
 '21 CHANGE and 18 REMOVE paired controls; no inherited/opaque/rich-canary/all-kind expansion.',
 'Two independent publications; twelve actual and twelve reference uncropped RGB views, 72/144 dpi, tolerance zero.',
 'Recorded native assertions only: two focused methods and three separate prerequisites; no full UI route proof.',
 'CPU30/FSIZE32MiB/NOFILE128/wall40 per fork; parsed/decoded aggregate 2MiB, each view <2M pixels; no DATA/AS/RSS claim.',
 'allQ2Accepted=false; nativeOutcome=NOT_INFERRED; TaskAcceptance=false; UIrouteGate=OPEN; T039 forbidden.',
 'Hebrew-only deferred; unanswered URI mechanism unapproved; no Producer/Info waiver or acceptance by timeout.']


def need(ok, message):
    if not ok:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def safe(path):
    p = Path(path)
    need('..' not in p.parts,'PATH_TRAVERSAL')
    p = Path(os.path.abspath(p))
    need(p.is_relative_to(ROOT) and p!=ROOT,'WORKSPACE_PATH')
    for q in [p,*p.parents]:
        need(not q.is_symlink(),'SYMLINK:'+str(q))
    return p


def read(path, cap=CAP, empty=False):
    with os.fdopen(os.open(safe(path),os.O_RDONLY|os.O_NOFOLLOW),'rb') as f:
        a = os.fstat(f.fileno())
        need(stat.S_ISREG(a.st_mode) and (0 if empty else 1)<=a.st_size<=cap,'INPUT_CAP')
        data = f.read(cap+1); b = os.fstat(f.fileno())
    stamp = lambda s:(s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns)
    need(stamp(a)==stamp(b) and len(data)==a.st_size,'INPUT_CHANGED')
    return data


def loads(data):
    def pairs(items):
        out = {}
        for k,v in items:
            need(k not in out,'DUPLICATE_JSON_KEY'); out[k] = v
        return out
    def bad(value):
        raise ValueError('NONFINITE_JSON:'+value)
    return json.loads(data,object_pairs_hook=pairs,parse_constant=bad)


def load(path):
    return loads(read(path))


def hash_only(path):
    # Archived old-input bytes are only hashed, never parsed as document inputs.
    with os.fdopen(os.open(safe(path),os.O_RDONLY|os.O_NOFOLLOW),'rb') as f:
        a=os.fstat(f.fileno()); need(stat.S_ISREG(a.st_mode) and 0<=a.st_size<=128*CAP,'HASH_ONLY_CAP')
        h=hashlib.sha256(); count=0
        while True:
            block=f.read(65536)
            if not block: break
            h.update(block); count+=len(block)
        b=os.fstat(f.fileno())
    stamp=lambda s:(s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns)
    need(stamp(a)==stamp(b) and count==a.st_size,'HASH_ONLY_CHANGED')
    return h.hexdigest()


def protection():
    for rel,digest in PINS.items():
        need(sha(read(ROOT/rel))==digest,'PIN:'+rel)
    frozen = load(FREEZE)
    need(len(frozen)==265 and sum(p.startswith('Native/') for p in frozen)==250,'FROZEN265_NATIVE250')
    for rel,digest in frozen.items():
        # Explicit frozen source links are allowed only to another workspace file.
        target = (ROOT/rel).resolve(strict=True)
        need(target.is_relative_to(ROOT) and sha(read(target))==digest,'FROZEN_MEMBER:'+rel)
    seals = read(AUTHOR/'seals/inputs.before.sha256')
    need(len(seals.decode().splitlines())==112,'INPUT112')
    for line in seals.decode().splitlines():
        digest,rel = line.split('  ',1)
        need(hash_only(ROOT/rel)==digest,'PROTECTED_INPUT:'+rel)
    old=read(AUTHOR/'seals/old-inputs.during-source.sha256')
    need(len(old.decode().splitlines())==821,'OLDER_QA_INPUT821')
    for line in old.decode().splitlines():
        digest,rel=line.split('  ',1)
        need(hash_only(ROOT/rel)==digest,'OLDER_QA_INPUT:'+rel)
    source = read(Path(__file__))
    original=read(AUTHOR/'source'/Path(__file__).name)
    need(original==read(AUTHOR/'newcopy'/Path(__file__).name),'EXACT_ORIGINAL_AUTHOR_COPY')
    declared = read(AUTHOR/'seals/tool.sha256').decode().split()[0]
    need(sha(original)==declared=='887f5881ef85210080d8b6801ea2790ffd1a0de232d2733eea4568c0074b5d15','NONCIRCULAR_AUTHOR_SHA')
    correction=E/'imported-presentation-forensic-correction-r2'
    need(source==read(correction/'newcopy'/Path(__file__).name) and
         sha(source)==read(correction/'tool.sha256').decode().split()[0],'EXACT_CORRECTED_COPY')
    return dict(frozen=sha(read(FREEZE)),members=265,inputs=112,olderInputs=821,toolSHA256=sha(source))


def setup():
    global P,H,Refused
    H = SimpleNamespace(**runpy.run_path(str(ROOT/'Tests/Tools/verify-text-font-profile-roundtrip.py'),run_name='imported_qualified_limits'))
    # Calls ORIGINAL pinned verify-output.check_toolchain before third-party imports.
    lock = H.configure()
    P = SimpleNamespace(**runpy.run_path(str(ROOT/'Tests/Tools/verify-presentation-roundtrip.py'),run_name='imported_qualified_graph'))
    Refused = P.Refused
    return lock


def require(ok, code):
    if not ok:
        raise Refused(code)


def manifest(path):
    need(safe(path)==CORPUS/'manifest.json','EXACT_MANIFEST_PATH')
    rows = load(path); need(isinstance(rows,list) and len(rows)==2,'TWO_METHODS')
    result,seen = {},set()
    for row in rows:
        case = next((c for c in CASES if c['method']==row['testIdentifier']),None)
        need(case is not None and case['key'] not in result,'METHOD_IDENTITY')
        need(row['testIdentifierURL'].endswith(case['method'].removesuffix('()')) and len(row['attachments'])==32,'METHOD32')
        roles = {}
        for att in row['attachments']:
            name = att['exportedFileName']; suggested = att['suggestedHumanReadableName']
            need(re.fullmatch(r'[A-F0-9-]{36}\.(pdf|json)',name) and name not in seen and not att['isAssociatedWithFailure'],'ATTACHMENT_NAME')
            match = re.fullmatch(re.escape(case['id'])+r'-(.+)_0_[A-F0-9-]{36}\.(pdf|json)',suggested)
            need(match is not None,'SUGGESTED_ROLE'); role,ext = match.groups()
            need(role in ROLES and ROLES[role]==ext and name.endswith('.'+ext) and role not in roles,'ROLE_INVENTORY')
            roles[role] = CORPUS/name; read(roles[role]); seen.add(name)
        need(set(roles)==set(ROLES),'EXACT32_ROLES'); result[case['key']] = roles
    need(len(seen)==64,'INPUT64_ARTIFACTS')
    return result


def reader(path):
    pdf = P.reader(path)
    total = 0
    from pypdf.generic import IndirectObject,StreamObject
    for gen,items in pdf.xref.items():
        for number in items:
            if number==0: continue
            obj = pdf.get_object(IndirectObject(number,gen,pdf))
            if isinstance(obj,StreamObject):
                require(isinstance(obj._data,bytes) and len(obj._data)<=CAP,'STORED_BOUND')
                total += len(obj.get_data()); require(total<=CAP,'DECODED_AGGREGATE_2MIB')
    return pdf


def lexical_numbers(pdf, reference):
    """Read only a bounded classic-xref object's dictionary, retaining number tokens.
    pypdf scans string/name boundaries; its numeric conversion is never our proof.
    Stream bodies are separately compared as exact stored bytes by RetainedGraph.
    """
    from pypdf.generic import read_object
    key = P.refkey(reference)
    require(not pdf.xref_objStm and key[1] in pdf.xref and key[0] in pdf.xref[key[1]],'LEXICAL_CLASSIC_XREF')
    stream = pdf.stream; old = stream.tell(); out = {}; nodes = 0
    try:
        stream.seek(pdf.xref[key[1]][key[0]])
        header = stream.readline(128)
        require(re.fullmatch(rb'\s*'+str(key[0]).encode()+rb'\s+'+str(key[1]).encode()+rb'\s+obj\s*',header) is not None,'LEXICAL_OBJECT_HEADER')
        def ws():
            while True:
                b = stream.read(1)
                if b in (b' ',b'\t',b'\r',b'\n',b'\x00',b'\x0c'): continue
                if b==b'%': stream.readline(CAP); continue
                require(bool(b),'LEXICAL_EOF'); stream.seek(-1,1); return
        def parse(path,depth=0):
            nonlocal nodes
            nodes += 1; require(nodes<4096 and depth<24,'LEXICAL_BOUND'); ws()
            pos = stream.tell(); head = stream.read(2); stream.seek(pos)
            if head==b'<<':
                stream.read(2); keys=set()
                while True:
                    ws(); pos=stream.tell(); end=stream.read(2)
                    if end==b'>>': return
                    stream.seek(pos); name=read_object(stream,pdf)
                    require(isinstance(name,str) and name.startswith('/') and name not in keys,'LEXICAL_DICTIONARY_KEY')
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
    finally:
        stream.seek(old)


def graph(source, pdf):
    g = P.RetainedGraph(source,pdf)
    require(set(pdf.trailer)==set(source.trailer)=={'/Size','/Root'},'ROOT_TRAILER_FIELDS')
    g.compare(P.raw(source.trailer,'/Root'),P.raw(pdf.trailer,'/Root'),'catalogReference')
    a,b = source.trailer['/Root'],pdf.trailer['/Root']
    g.compare({k:v for k,v in a.items() if k!='/Pages'},{k:v for k,v in b.items() if k!='/Pages'},'catalog')
    for (_,a,ar),(_,b,_) in zip(g.left_tree['nodes'],g.right_tree['nodes']):
        if ar['type']=='/Pages':
            g.compare({k:v for k,v in a.items() if k not in ('/Parent','/Kids')},
                      {k:v for k,v in b.items() if k not in ('/Parent','/Kids')},ar['path'])
            g.compare(P.raw(a,'/Kids'),P.raw(b,'/Kids'),ar['path']+'/Kids')
    for i,((_,a),(_,b)) in enumerate(zip(g.left_tree['leaves'],g.right_tree['leaves'])):
        g.compare({k:v for k,v in a.items() if k not in ('/Parent','/Contents','/Resources')},
                  {k:v for k,v in b.items() if k not in ('/Parent','/Contents','/Resources')},f'page{i}')
        if i:
            for key in ('/Contents','/Resources'): g.compare(P.raw(a,key),P.raw(b,key),f'page{i}{key}')
    # All retained mapped objects, including physical page geometry and stream
    # dictionary numeric slots, keep original lexical numbers. No float tolerance.
    from pypdf.generic import IndirectObject
    lexical = []
    for left,right in g.forward.items():
        x=lexical_numbers(source,IndirectObject(*left,source)); y=lexical_numbers(pdf,IndirectObject(*right,pdf))
        if left==P.refkey(g.left_tree['leaves'][0][0]):
            x={k:v for k,v in x.items() if not k.startswith('$//Resources/')}
            y={k:v for k,v in y.items() if not k.startswith('$//Resources/')}
        require(x==y,'RETAINED_NUMERIC_TOKENS'); lexical.append(dict(source=list(left),candidate=list(right),numbers=x))
    return dict(referenceMap=len(g.forward),storedStreams=g.streams,lexicalNumbers=lexical,
                ownership=g.right_tree['evidence'],transportRules=g.projections)


def resources(pdf,case,tag):
    from pypdf.generic import DictionaryObject,NameObject,StreamObject,NullObject
    r = pdf.pages[0]['/Resources']; require(isinstance(r,DictionaryObject),'RESOURCE_DICT')
    require(set(r)<= {'/ExtGState','/Properties'},'RESOURCE_CATEGORY')
    states,properties = P.deref(r.get('/ExtGState',{})),P.deref(r.get('/Properties',{}))
    require(isinstance(states,(dict,DictionaryObject)) and isinstance(properties,(dict,DictionaryObject)),'RESOURCE_SUBDICTIONARY')
    ops=P.content_operations(pdf,pdf.pages[0])
    usedstates={str(args[0]) for args,op in ops if op==b'gs' and len(args)==1}
    usedproperties={str(args[1]) for args,op in ops if op==b'BDC' and len(args)==2 and isinstance(args[1],NameObject)}
    require(set(states)==usedstates and set(properties)==usedproperties and
            set(r)==({'/ExtGState'} if states else set())|({'/Properties'} if properties else set()),'NO_UNUSED_ADDED_RESOURCES')
    require(len(states)<=1 and len(properties)<=(1 if case['key']=='CHANGE' else 0),'RESOURCE_COUNT')
    for v in states.values():
        v=P.deref(v)
        require(isinstance(v,DictionaryObject) and not isinstance(v,StreamObject) and
                set(v)<= {'/Type','/CA','/ca','/BM'} and v.get('/Type','/ExtGState')=='/ExtGState' and
                v.get('/BM','/Normal')=='/Normal' and all(float(v.get(k,1))==1 for k in ('/ca','/CA')),'NEUTRAL_OPAQUE_NORMAL_GS')
    for v in properties.values():
        v=P.deref(v); require(isinstance(v,DictionaryObject) and set(v)=={'/Tag'} and str(v['/Tag'])==tag,'EXACT_CALLER_PROPERTY')
    for page in pdf.pages:
        content=P.raw(page,'/Contents'); content=P.deref(content)
        parts=content if isinstance(content,list) else [content]
        for part in parts:
            s=P.deref(part)
            require(isinstance(s,StreamObject) and set(s)<= {'/Filter','/DecodeParms'},'CLOSED_CONTENT_STREAM')
            require(s.get('/Filter') in (None,'/FlateDecode'),'CONTENT_FILTER')
            require('/DecodeParms' not in s or isinstance(P.deref(s['/DecodeParms']),NullObject),'CONTENT_DECODE_PARAMS')
    return dict(states=len(states),properties=len(properties),fonts=0)


def paint(pdf,case=None,tag=None):
    inventories=[]
    for i in range(3):
        # Reject all text operators before the borrowed complete state scanner.
        ops=P.content_operations(pdf,pdf.pages[i])
        allowed={b'q',b'Q',b'cm',b'rg',b'g',b'RG',b'G',b'w',b'J',b'j',b'gs',b're',b'm',b'l',b'h',b'f',b'f*',b'F',b'BDC',b'EMC'}
        require(all(op in allowed for _,op in ops),'PATH_ONLY_COMPLETE_OPERATOR_PROFILE')
        require(all(list(args)==[1,0,0,1,0,0] for args,op in ops if op==b'cm'),'LITERAL_MATRIX_PROFILE')
        got=P.paint_inventory(pdf,i); edited=case is not None and i==0
        expected=[] if edited and case['key']=='REMOVE' else [dict(kind='rect',tag=tag if edited else None,
            rect=[0,0,300,400] if edited else [20+10*i,20,40,30],
            color=[0,0,1] if edited or i==1 else [1,0,0],alpha=1)]
        require(got['draws']==expected and got['marks']==([tag] if edited and case['key']=='CHANGE' else []),'LITERAL_PATH_ORDER_STATE_AND_TAG')
        inventories.append(got)
    return inventories


def source_check(path):
    require(sha(read(path))==SOURCE and len(read(path))==999,'EXACT_DEFAULT_T036_SOURCE')
    pdf=reader(path); tree=P.page_ownership(pdf)
    require(set(pdf.trailer)=={'/Size','/Root'} and set(pdf.trailer['/Root'])=={'/Type','/Pages','/Lang'} and pdf.trailer['/Root']['/Lang']=='en','SOURCE_ROOT')
    for _,p in tree['leaves']:
        require(not p['/Resources'] and list(p['/MediaBox'])==[0,0,300,400] and
                list(p['/CropBox'])==[0,0,300,400] and p.get('/Rotate',0)==0 and '/Annots' not in p,'SOURCE_PAGE_PROFILE')
    paint(pdf); return pdf


def clone(pdf):
    from pypdf import PdfWriter
    w=PdfWriter(clone_from=pdf)
    # A new writer's unsolicited Producer is forbidden, including references.
    w._info=None
    return w


def stream(data):
    from pypdf.generic import DecodedStreamObject
    s=DecodedStreamObject(); s.set_data(data); return s


def content(writer,index,data):
    from pypdf.generic import NameObject
    writer.pages[index][NameObject('/Contents')]=writer._add_object(stream(data))


def serialize(writer,path):
    b=io.BytesIO(); writer.write(b); return H.put(path,b.getvalue())


def reference(sourcepath,case,path):
    # Constructed before ANY candidate structural/text/render consumer. No tag
    # required for paint; semantic expected tag is separately bound to caller ID.
    pdf=source_check(sourcepath); w=clone(pdf)
    content(w,0,b'q 0 0 1 rg 0 0 300 400 re f Q\n' if case['key']=='CHANGE' else b'')
    return serialize(w,path)


def uid(value):
    return H.value_id(value)


def receipts(case,roles):
    r=load(roles['partial-or-final']); r0=load(roles['R0-context'])['session']
    sid,rev0,pages=r0['sessionID'],r0['currentRevisionID'],r0['pageIDs']
    commit=r['actualCommit']; rev1=commit['currentRevisionID']; previous=r['previous']
    req=r['actualRequest']; row=r['actualCandidateRow']; token=row['selector']['token']
    require(r['caseID']==case['id'] and r['baseCaseID']==case['base'] and r['commonIDs']==COMMON,'CASE_MAPPING')
    require(r['nativeTestIdentifier']=='LDUPdfTests/'+case['method'].removesuffix('()') and
            r['UIrouteGate']=='OPEN' and r['nativeOutcome']=='NOT_INFERRED' and
            all(r[k] is True for k in ('committed','published','reopened')) and
            all(r[k] is False for k in ('TaskAcceptance','allQ2Accepted')),'RECORDED_TERMINAL_FLAGS')
    require(r['runtimeInput']==dict(sha256=SOURCE,byteCount=999,originalDataMatchesT036Function=True,
            membership='default T036 only; no expanded canaries'),'RUNTIME_SOURCE_MEMBERSHIP')
    require(row['primitive']=='path' and token['engineObjectLocator']=='pdfium:page-object:0' and
            token['sessionID']==sid and token['revisionID']==rev0 and token['pageID']==pages[0],'ACTUAL_SELECTOR_BINDING')
    quad=dict(lowerLeft=dict(x=20,y=20),lowerRight=dict(x=60,y=20),upperLeft=dict(x=20,y=50),upperRight=dict(x=60,y=50))
    fingerprint=sha((':'.join([SOURCE,uid(sid),uid(rev0),uid(pages[0])])).encode())
    require(token['boundingQuads']==[quad] and token['contentFingerprint']==fingerprint,'ACTUAL_SOURCE_FINGERPRINT_QUAD')
    oldspec=r['explicitUserSourceIntent']; element=oldspec['elementID']
    require(re.fullmatch(r'[A-F0-9-]{36}',element) is not None,'CALLER_UUID')
    literal=dict(elementID=element,kind='background',pageIDs=pages[:1],value='',opacity=1,
                 color=dict(red=1,green=0,blue=0,alpha=1),position=dict(x=20,y=20))
    require(oldspec==literal and previous==dict(spec=literal,binding=dict(sessionID=sid,revisionID=rev0),
            origin=dict(imported=dict(selectors=[row['selector']]))),'EXPLICIT_USER_OLD_INTENT_NOT_HEURISTIC')
    require(r['actualOptions']==dict(previous=previous) and req['sessionID']==sid and req['expectedRevisionID']==rev0,'ACTUAL_OPTIONS_REQUEST')
    expected=dict(literal); expected.pop('position'); expected['color']=dict(red=0,green=0,blue=1,alpha=1)
    command={'setPresentation':{'spec':expected}} if case['key']=='CHANGE' else {'removePresentation':{'elementID':element}}
    require(req['command']==dict(content=dict(command=command)),'LITERAL_TYPED_OPERATION')
    tag='org.ldupdf.presentation/v1/background/'+element.lower()
    require(r['literalExpected']['tag']==(tag if case['key']=='CHANGE' else 'ABSENT'),'CALLER_TAG_CROSSCHECK')
    require(r['prepare']==dict(returned=True,warningPresent=False,consent='nil',canonicalHistoryUnchanged=True),'PREPARE_RECORDED')
    require(len(commit['revisions'])==2 and len(r0['revisions'])==1,'EXACT_TWO_REVISIONS')
    base,new=commit['revisions']
    require(base==r0['revisions'][0] and base['contentHash']==SOURCE and base['byteCount']==999 and
            new['revisionID']==rev1 and new['parentRevisionID']==rev0 and new['triggeringOperationID']==req['operationID'] and
            new['contentHash']==case['sha'] and new['byteCount']==case['bytes'] and new['verificationState']=='verified','COMMIT_PARENT_HASH_OPERATION')
    delta=r['delta']
    require(delta['baseRevisionID']==delta['undoRevisionID']==rev0 and delta['newRevisionID']==rev1 and
            delta['affectedPageIDs']==pages[:1] and not delta['affectedResourceIDs'] and not delta['warnings'] and
            delta['preservationReport']==dict(lost=[],preserved=['pageOrder','annotations','forms','links','metadata','permissions']),'DELTA_BINDING')
    for name in CONTEXTS:
        ctx=load(roles[name+'-context']); s=ctx['session']; fresh=name=='fresh-published-reopen'
        original=name in ('R0','undo-R0'); digest=SOURCE if original else case['sha']
        require(ctx['sourceSHA256']==digest and ctx['sourceByteCount']==(999 if original else case['bytes']) and
                not ctx['metadata'] and ctx['currentSourceBinding']==dict(sessionID=s['sessionID'],revisionID=s['currentRevisionID']),'CONTEXT_BYTES_BINDING')
        require(len(s['pageIDs'])==len(set(uid(p) for p in s['pageIDs']))==3 and len(ctx['tiles'])==3,'CONTEXT_PAGE_ORDER')
        require(s['permissionSnapshot']==r0['permissionSnapshot'],'RECORDED_PERMISSION_SNAPSHOT')
        require([t['pageID'] for t in ctx['tiles']]==s['pageIDs'] and all(t['byteCount']==480000 and
                t['revision']==dict(revisionID=s['currentRevisionID'],contentHash=digest) for t in ctx['tiles']),'NATIVE_TILES_NOT_GOLDEN')
        if fresh:
            require(s['sessionID']!=sid and s['currentRevisionID'] not in (rev0,rev1) and
                    len(s['revisions'])==1 and not s['dirty'],'FRESH_SESSION_INTERNAL_BINDING')
        else:
            require(s['sessionID']==sid and s['pageIDs']==pages and s['sourceIdentity']==r0['sourceIdentity'] and
                    s['currentRevisionID']==(rev0 if original else rev1),'RECORDED_CURRENT_CONTEXT')
        if name in ('undo-R0','redo-R1'):
            require(s['savedOutputRevisionID']==rev1 and s['dirty']==(name=='undo-R0') and
                    s['revisions']==commit['revisions'],'EXACT_HISTORY_EDGE')
        client=load(roles[name+'-client']); balance=load(roles[name+'-descriptor-balance'])
        require(client['foundationDrained'] and not client['cleanupUncertain'] and
                all(client[k]==0 for k in ('pendingJobCount','activeConnectionCount','ownedHandleCount')) and
                balance['duplicatedHandleCount']==balance['closedHandleCount'] and balance['closeFailureCount']==0,'RECORDED_DRAIN_BALANCE')
    require(commit['dirty'] and commit['sourceIdentity']==r0['sourceIdentity'] and commit['pageIDs']==pages and
            commit['permissionSnapshot']==r0['permissionSnapshot'] and r0['sourceIdentity']['contentHash']==SOURCE,'SOURCE_IDENTITY_COMMIT')
    saved=r['savedSession']; require(saved['currentRevisionID']==saved['savedOutputRevisionID']==rev1 and not saved['dirty'],'SAVED_R1_CLEAN')
    require(saved['pageIDs']==pages and saved['sourceIdentity']==r0['sourceIdentity'] and
            saved['permissionSnapshot']==r0['permissionSnapshot'] and saved['revisions']==commit['revisions'],'SAVED_SESSION_INTEGRITY')
    attempts=r['attempts']; require(len(attempts)==9 and all(x['attempted'] for x in attempts),'EXACT_NINE_ATTEMPTS')
    for index,kind in enumerate(('current-R1-outer-whole-R0-previous','repeated-old-R0-command-ID'),1):
        x=attempts[index]
        require(x['kind']==kind and x['actualCode']=='revisionConflict' and x['positiveCount']==0 and
                x['submittedBefore']==x['submittedAfter'] and x['canonicalSHA256']==case['sha'] and
                x['currentOuter']==rev1 and x['options']==dict(previous=previous),'RECORDED_HOST_BINDING_REFUSAL')
        require(x['request']['expectedRevisionID']==(rev1 if index==1 else rev0) and
                x['request']['command']==req['command'] and x['request']['sessionID']==sid,'STALE_INNER_OUTER_DISTINCTION')
        require(x['unchangedFullOwnedInventory']['original.pdf'].endswith(SOURCE),'STALE_SOURCE_RECORDED')
    require(attempts[0]['returned'] and attempts[0]['operationID']==req['operationID'] and attempts[3]['returned'],'APPLY_SAVE_RETURNED')
    require(attempts[2]['request']==req and attempts[1]['request']['operationID']!=req['operationID'],'REPEATED_TICKET_AND_NEW_STALE_ENVELOPE')
    for x,label in zip(attempts[4:],('source','priorCollision','symlinkAlias','traversal','savedOutput')):
        require(x['kind']=='save-refusal-'+label and x['actualCode']==x['expectedCode']==
                ('permissionDenied' if label=='traversal' else 'nameCollision') and x['positiveCount']==0,'FIVE_DENIED_SAVES')
    inspections=r['deniedSaveInspections']
    require(inspections['after']-inspections['before']==inspections['expectedReadonlyJobs']==5,'FIVE_READONLY_POLICY_INSPECTIONS')
    require(r['history']['undoSHA256']==SOURCE and r['history']['redoSHA256']==case['sha'] and
            r['history']['undoDirty'] and not r['history']['redoDirty'] and r['history']['extraPositiveStages']==0,'HISTORY_HASH_DIRTY')
    for role in PDFROLES:
        data=read(roles[role]); original=role in ('SOURCE-R0','UNDO-R0')
        require(sha(data)==(SOURCE if original else case['sha']) and len(data)==(999 if original else case['bytes']),'SIX_PDF_ROLE_HASHES')
    for a in r['artifacts']:
        role=a['role'].rsplit('.',1)[0]
        require(role in roles and a['filename']==case['id']+'-'+a['role'] and
                sha(read(roles[role]))==a['sha256'] and len(read(roles[role]))==a['byteCount'],'CAPTURED_ARTIFACT_BINDING')
    require(len(r['artifacts'])==30,'BEFORE_PARTIAL_CLEANUP30')
    cleanup=load(roles['cleanup']); require(cleanup['finishReturned'] and cleanup['workerDrained'] and
            not cleanup['cleanupUncertain'] and cleanup['ownedRootRemoved'] and cleanup['finalOwnedInventory']==r['finalOwnedInventory'],'RECORDED_CLEANUP')
    inv=r['finalOwnedInventory']; prior=r['noOverwriteFullInventory']
    # These snapshots span fresh reopen and Undo/Redo, not just the save
    # refusals. Only the known reopened session subtree and the original
    # session's history journal may differ; every other prior entry is exact.
    fresh_session=load(roles['fresh-published-reopen-context'])['session']
    fresh_root='host-store/sessions/'+uid(fresh_session['sessionID']).lower()
    fresh_snapshot=fresh_root+'/'+fresh_session['revisions'][0]['privateRelativePath']['rawValue']
    original_journal='host-store/sessions/'+uid(sid).lower()+'/journal.json'
    added={fresh_root,fresh_root+'/snapshots',fresh_root+'/journal.json',fresh_snapshot}
    require(set(inv)==set(prior)|added and not set(prior)&added and
            all(inv[k]==prior[k] for k in prior if k!=original_journal) and
            inv[fresh_root]==inv[fresh_root+'/snapshots']=='directory:700' and
            inv[fresh_root+'/journal.json'].startswith('file:600:') and
            inv[fresh_snapshot].startswith('file:600:') and inv[fresh_snapshot].endswith(case['sha']) and
            prior[original_journal].startswith('file:600:') and inv[original_journal].startswith('file:600:') and
            inv['original.pdf'].startswith('file:400:') and inv['R1-copy.pdf'].startswith('file:600:') and
            inv['original.pdf'].endswith(SOURCE) and inv['R1-copy.pdf'].endswith(case['sha']) and inv['host-store']=='directory:700','RECORDED_FILE_MODES_SURVIVORS')
    require(r['canonicalSHA256']==r['publicationSHA256']==r['reopenedSHA256']==case['sha'] and
            r['hashPairs']==dict(canonical=case['sha'],published=case['sha'],reopened=case['sha'],originalBefore=SOURCE,originalAfter=SOURCE),'HASH_PAIRS_EXACT')
    for name,digest,stage in zip(OBSERVATIONS,[SOURCE,case['sha'],case['sha'],case['sha'],SOURCE,case['sha']],
                               [0,1 if case['key']=='CHANGE' else 2,1 if case['key']=='CHANGE' else 2,1 if case['key']=='CHANGE' else 2,0,1 if case['key']=='CHANGE' else 2]):
        obs=load(roles[name+'-observation'])
        require(obs['sha256']==digest and obs['stage']==stage and obs['Info']==obs['ID']=='ABSENT' and
                obs['Lang']=='en' and len(obs['orderedPages'])==3,'RECORDED_OBSERVATION_BINDING')
    return dict(status='PASS',recordedAssertionsOnly=True,historyEdges=2,publications=1,expectedCallerTag=tag,
                staleScope='host binding guard; fresh R1 READER health, no new mutation',nativeOutcome='NOT_INFERRED')


def attempt(function):
    try:
        return dict(status='PASS',value=function())
    except Refused as exc:
        return dict(status='FAIL',kind='predicateRefusal',reason=str(exc)[:1000])
    except BaseException as exc:
        return dict(status='FAIL',kind='infrastructureOrConstructor',reason=type(exc).__name__+': '+str(exc)[:1000])


def text_check(pdf,path,work,lock,consumer):
    result=P.extraction(pdf,path,work,lock,consumer)
    require(result['perPageText']==['','',''],'EMPTY_TEXT_ALL_THREE_PAGES')
    return result


def analyze(sourcepath,path,case,tag,refs,work,lock):
    predicates={k:dict(status='UNRUN') for k in PREDICATES}; views=None
    try:
        source=source_check(sourcepath); pdf=reader(path)
    except BaseException as exc:
        return dict(status='FAIL',parse=dict(status='FAIL',kind='infrastructureOrConstructor',reason=str(exc)[:1000]),predicates=predicates),views
    predicates['retainedGraph']=attempt(lambda:graph(source,pdf))
    predicates['resources']=attempt(lambda:resources(pdf,case,tag))
    predicates['paint']=attempt(lambda:paint(pdf,case,tag))
    for consumer in ('pypdfText','popplerText'):
        predicates[consumer]=attempt(lambda consumer=consumer:text_check(pdf,path,work,lock,consumer))
    try:
        views=P.render(path,work,'actual',lock)
        comparison=P.compare_rgb(refs,views,work,'reference-diff')
        predicates['wholeRGB']=dict(status='PASS' if all(x['status']=='PASS' for x in comparison) else 'FAIL',
                                  kind='predicateRefusal',views=comparison)
    except BaseException as exc:
        predicates['wholeRGB']=dict(status='FAIL',kind='infrastructureOrConstructor',reason=str(exc)[:1000])
    return dict(status='PASS' if all(p['status']=='PASS' for p in predicates.values()) else 'FAIL',
                parse=dict(status='PASS'),predicates=predicates),views


def property_value(pdf,kind):
    # Snapshots of THE physical slot, not a whole-document byte-change shortcut.
    if kind.startswith('survivor') or kind=='encodedOnly':
        return [dict(encoded=sha(P.deref(P.raw(pdf.pages[i],'/Contents'))._data),
                     decoded=sha(pdf.pages[i].get_contents().get_data()),
                     filter=str(P.deref(P.raw(pdf.pages[i],'/Contents')).get('/Filter'))) for i in (1,2)]
    if kind=='LangLoss': return str(pdf.trailer['/Root'].get('/Lang'))
    if kind=='InfoProducer': return str(pdf.trailer.get('/Info'))
    if kind=='IDAddition': return str(pdf.trailer.get('/ID'))
    if kind=='catalogUnknown': return str(pdf.trailer['/Root'].get('/Unexpected'))
    if kind=='pageSwap': return [sha(p.get_contents().get_data()) for p in pdf.pages]
    if kind=='leafParent':
        tree=P.page_ownership(pdf,check_parents=False)
        leaf=tree['leaves'][0][1]; actual=P.raw(leaf,'/Parent'); expected=P.raw(pdf.trailer['/Root'],'/Pages')
        return dict(actual=list(P.refkey(actual)),expected=list(P.refkey(expected)),
                    sameIdentity=P.refkey(actual)==P.refkey(expected),sameValue=P.deref(actual)==P.deref(expected))
    if kind in ('resourceUnknown','alpha','blendUnknown'):
        r=pdf.pages[0]['/Resources']
        return dict(categories=sorted(r),states=[{str(k):str(v) for k,v in P.deref(s).items()}
                    for s in P.deref(r.get('/ExtGState',{})).values()],raw=str(r))
    ops=P.content_operations(pdf,pdf.pages[0]); marks=[]
    from pypdf.generic import NameObject
    for args,op in ops:
        if op==b'BDC':
            prop=pdf.pages[0]['/Resources']['/Properties'][args[1]] if isinstance(args[1],NameObject) else args[1]
            marks.append({str(k):str(v) for k,v in P.deref(prop).items()})
    return dict(colors=[list(map(float,args)) for args,op in ops if op==b'rg'],
                rectangles=[list(map(float,args)) for args,op in ops if op==b're'],
                matrices=[list(map(float,args)) for args,op in ops if op==b'cm'],
                fillCount=sum(op in (b'f',b'f*',b'F') for _,op in ops),marks=marks)


def intended_physical(control,after,tag):
    k=control['kind']
    tests={'wrongRGB':lambda:[0,1,0] in after['colors'],
           'partialBlue':lambda:after['rectangles']==[[20,20,40,30]],
           'transform':lambda:[1,0,0,1,10,0] in after['matrices'],
           'missingBlue':lambda:after['fillCount']==0,
           'retainedRed':lambda:after['fillCount']==2 and [1,0,0] in after['colors'],
           'restoredRed':lambda:after['fillCount']==1 and [1,0,0] in after['colors'],
           'insertBlue':lambda:after['rectangles']==[[0,0,300,400]] and after['colors']==[[0,0,1]],
           'invisiblePath':lambda:after['rectangles']==[[20,20,40,30]] and after['colors']==[[1,1,1]],
           'foreignTag':lambda:after['marks']==[{'/Tag':tag.replace('/background/','/watermark/')}],
           'duplicateTag':lambda:after['marks']==[{'/Tag':tag},{'/Tag':tag}],
           'insertTag':lambda:after['marks']==[{'/Tag':tag}],
           'unknownMark':lambda:any('/Unexpected' in m for m in after['marks']),
           'alpha':lambda:any(s.get('/ca')=='0.5' for s in after['states']),
           'blendUnknown':lambda:any('/TK' in s for s in after['states']),
           'resourceUnknown':lambda:'/ProcSet' in after['categories']}
    if k in tests: require(tests[k](),'TARGET_LITERAL_PHYSICAL_PROPERTY:'+k)


def mutate(w,control,case,tag):
    from pypdf.generic import (NameObject as N,DictionaryObject as D,ArrayObject as A,
                              FloatObject as F,TextStringObject as T,BooleanObject as B,EncodedStreamObject)
    k=control['kind']; page=w.pages[0]; data=page.get_contents().get_data()
    if k.startswith('survivor'):
        for i in (1,2):
            data=b'' if k=='survivorDrop' else (f'q {"0 1 0" if k=="survivorRecolor" else ("0 0 1" if i==1 else "1 0 0")} rg {20+10*i+(10 if k=="survivorMove" else 0)} 20 40 30 re f Q\n').encode()
            content(w,i,data)
    elif k=='encodedOnly':
        import zlib
        for i in (1,2):
            old=w.pages[i].get_contents().get_data(); s=EncodedStreamObject()
            s[N('/Filter')]=N('/FlateDecode'); s._data=zlib.compress(old,9)
            w.pages[i][N('/Contents')]=w._add_object(s)
    elif k=='LangLoss': del w._root_object['/Lang']
    elif k=='InfoProducer': w._info=w._add_object(D({N('/Producer'):T('unapproved')}))
    elif k=='IDAddition': w._ID=A([T('unapproved'),T('unapproved')])
    elif k=='catalogUnknown': w._root_object[N('/Unexpected')]=T('unapproved')
    elif k=='pageSwap':
        kids=w._root_object['/Pages']['/Kids']; kids[1],kids[2]=kids[2],kids[1]
    elif k=='leafParent':
        parent=w._root_object['/Pages']; orphan=D({key:value for key,value in parent.items()})
        page[N('/Parent')]=w._add_object(orphan)
    elif k in ('resourceUnknown','alpha','blendUnknown'):
        r=page['/Resources']
        if k=='resourceUnknown': r[N('/ProcSet')]=A([N('/PDF')])
        else:
            gs=D({N('/Type'):N('/ExtGState'),N('/ca'):F(0.5 if k=='alpha' else 1),N('/CA'):F(1),N('/BM'):N('/Normal')})
            if k=='blendUnknown': gs[N('/TK')]=B(True)
            r[N('/ExtGState')]=D({N('/Cal'):w._add_object(gs)})
            # Replace old gs operands, preserving the complete paint stream.
            data=re.sub(rb'/[^\s/]+\s+gs\b',b'/Cal gs',data)
            content(w,0,b'q /Cal gs\n'+data+b'\nQ\n')
    else:
        if k in ('wrongRGB','partialBlue','transform','missingBlue','retainedRed','restoredRed','insertBlue','invisiblePath'):
            blue=b'q 0 0 1 rg 0 0 300 400 re f Q\n'
            if k=='wrongRGB': data=tagged(tag,b'q 0 1 0 rg 0 0 300 400 re f Q\n')
            elif k=='partialBlue': data=tagged(tag,b'q 0 0 1 rg 20 20 40 30 re f Q\n')
            elif k=='transform': data=tagged(tag,b'q 1 0 0 1 10 0 cm '+blue+b'Q\n')
            elif k=='missingBlue': data=tagged(tag,b'')
            elif k in ('retainedRed','restoredRed'): data=b'q 1 0 0 rg 20 20 40 30 re f Q\n'+data
            elif k=='insertBlue': data=blue
            else: data=b'q 1 1 1 rg 20 20 40 30 re f Q\n'
        elif k=='foreignTag': data=data.replace(tag.encode(),tag.replace('/background/','/watermark/').encode())
        elif k=='duplicateTag': data+=tagged(tag,b'')
        elif k=='insertTag': data=tagged(tag,b'')
        elif k=='unknownMark':
            data=tagged(tag,b'',extra=b'/Unexpected (unapproved) ') if case['key']=='REMOVE' else data.replace(b'/Tag ',b'/Unexpected (unapproved) /Tag ')
        else: raise ValueError('UNDECLARED_CONTROL')
        content(w,0,data)


def tagged(tag,data,extra=b''):
    return b'/LDUPdfPresentation << '+extra+b'/Tag ('+tag.encode()+b') >> BDC\n'+data+b'EMC\n'


def pair(control,case,roles,tag,referencepath,work,lock):
    refs=P.render(referencepath,work,'reference',lock)
    normalpath=work/'normal.pdf'; serialize(clone(reader(roles['R1-PUBLISHED'])),normalpath)
    normal,nviews=analyze(roles['SOURCE-R0'],normalpath,case,tag,refs,H.directory(work/'normal'),lock)
    result=dict(id=control['id'],status='FAIL',normal=normal,mutant=dict(status='UNRUN'),intendedPredicate=control['predicate'])
    if normal['status']!='PASS':
        result['reason']='SERIALIZED_NORMAL_FULL_VALIDATOR_FAILED'; return result
    before=property_value(reader(normalpath),control['kind']); writer=clone(reader(normalpath))
    mutate(writer,control,case,tag); mutantpath=work/'mutant.pdf'; serialize(writer,mutantpath)
    require(read(mutantpath)!=read(normalpath),'SERIALIZED_MUTANT_BYTES_DIFFER')
    fresh=reader(mutantpath); after=property_value(fresh,control['kind'])
    if before==after:
        result.update(status='UNQUALIFIED',reason='TARGET_PHYSICAL_PROPERTY_NOT_CONSTRUCTIBLE',physicalBefore=before,physicalAfter=after)
        return result
    intended_physical(control,after,tag)
    if control['kind']=='leafParent':
        if after['sameIdentity']:
            result.update(status='UNQUALIFIED',reason='WRITER_REPAIRED_PARENT_NO_REFUSAL_CREDIT'); return result
        require(before['sameIdentity'] and after['sameValue'],'ACTUAL_VALUE_EQUAL_ORPHAN_NOT_WRITER_REPAIR')
    if control['kind']=='encodedOnly':
        require(all(a['decoded']==b['decoded'] and a['encoded']!=b['encoded'] for a,b in zip(before,after)),'IDENTICAL_DECODED_CHANGED_STORED')
    if control['kind']=='pageSwap': require(after==[before[0],before[2],before[1]],'PHYSICAL_PAGES_ONE_TWO_SWAPPED')
    if control['kind'].startswith('survivor'):
        require(all(a['decoded']!=b['decoded'] for a,b in zip(before,after)),'BOTH_SOURCE_SURVIVOR_ROLES_CHANGED')
    mutant,mviews=analyze(roles['SOURCE-R0'],mutantpath,case,tag,refs,H.directory(work/'mutant'),lock)
    relations=[]
    if nviews is not None and mviews is not None:
        for view in VIEWS:
            a,b=nviews[view],mviews[view]; diff=sum(x!=y for x,y in zip(a['rgb'],b['rgb']))
            changed=(int(view[-1])-1) in control['changedPages']
            relations.append(dict(view=view,differingChannels=diff,expected='DIFFERENT' if changed else 'IDENTICAL',
                                  correct=(diff>0)==changed,normal=a['rgbSHA256'],mutant=b['rgbSHA256']))
    detector=mutant['predicates'][control['predicate']]
    infrastructure=[k for k,v in mutant['predicates'].items() if v.get('kind')=='infrastructureOrConstructor']
    detected=detector.get('status')=='FAIL' and detector.get('kind')=='predicateRefusal'
    result.update(mutant=mutant,physicalBefore=before,physicalAfter=after,freshParse=mutant['parse'],
                  measuredSixRGBRelations=relations,infrastructureFailures=infrastructure,namedPredicateRefused=detected)
    result['status']='PASS' if detected and mutant['parse']['status']=='PASS' and not infrastructure and len(relations)==6 and all(v['correct'] for v in relations) else 'FAIL'
    return result


def positive(case,roles,tag,referencepath,work,lock):
    refs=P.render(referencepath,work,'reference',lock)
    result,views=analyze(roles['SOURCE-R0'],roles['R1-PUBLISHED'],case,tag,refs,H.directory(work/'published'),lock)
    result.update(caseID=case['id'],base=case['base'],commonIDs=COMMON,
                  actualViews=0 if views is None else len(views),referenceViews=len(refs))
    return result


def expected_files(kind):
    rendered=lambda prefix:{prefix+'-'+str(d)+'-'+str(p)+'.png' for d in (72,144) for p in (1,2,3)}
    diff={'reference-diff-'+v+'-absolute-difference.png' for v in VIEWS}
    if kind=='reference': return {'reference.pdf','job-result.json'}|rendered('pre-candidate-reference')
    base=rendered('reference')|{'job-result.json'}
    sides=['published'] if kind=='positive' else ['normal','mutant']
    for side in sides:
        base|={side+'/'+p for p in rendered('actual')|diff}
    return base if kind=='positive' else base|{'normal.pdf','mutant.pdf'}


def exact_outputs(work,kind):
    paths={str(p.relative_to(work)) for p in work.rglob('*') if p.is_file()}
    need(paths==expected_files(kind),'EXACT_OWNED_OUTPUT_FILE_SET:'+kind)
    for p in work.rglob('*'):
        need(not p.is_symlink() and p.stat().st_uid==os.getuid() and
             stat.S_IMODE(p.stat().st_mode)==(0o700 if p.is_dir() else 0o600),'OWNED_OUTPUT_MODE')
    return dict(files=len(paths),expected=len(expected_files(kind)),modeFiles='0600',modeDirectories='0700')


def prepare_reference(roles,case,path,work,lock):
    fact=reference(roles['SOURCE-R0'],case,path)
    views=P.render(path,work,'pre-candidate-reference',lock)
    return dict(status='PASS',reference=fact,views={k:P.public_raster(v) for k,v in views.items()},
                authority='exact pinned independent R0 plus literal operation only; app tag omitted for paint')


def accounting(report):
    rows=report['positive']+report['pairs']
    report['counts']={s:sum(r['status']==s for r in rows) for s in ('PASS','FAIL','UNRUN','UNQUALIFIED')}
    report['consumerStates']={name:{side:{s:sum(r.get(side,{}).get('predicates',{}).get(name,{}).get('status')==s
            for r in report['pairs']) for s in ('PASS','FAIL','UNRUN')}
            for side in ('normal','mutant')} for name in PREDICATES}
    report['positiveConsumerStates']={name:{s:sum(r.get('predicates',{}).get(name,{}).get('status')==s
            for r in report['positive']) for s in ('PASS','FAIL','UNRUN')} for name in PREDICATES}
    report['status']='PASS' if all(r['status']=='PASS' for r in rows) and report.get('setup',{}).get('status')=='PASS' else 'FAIL'


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=Path,required=True); parser.add_argument('--output',type=Path,required=True)
    args=parser.parse_args(); output=safe(args.output)
    need(output.parent==E and re.fullmatch(r'imported-presentation-forensics-r[1-9][0-9]*',output.name),'FRESH_VERSIONED_OUTPUT')
    os.umask(0o077); output.mkdir(mode=0o700)  # exclusive; failed reports never overwritten
    unrun={k:dict(status='UNRUN') for k in PREDICATES}
    report=dict(schemaVersion=1,authorStatus='SOURCE_PREPARED_ONLY',status='FAIL',setup=dict(status='UNRUN'),
        allQ2Accepted=False,nativeOutcome='NOT_INFERRED',TaskAcceptance=False,UIrouteGate='OPEN',limits=LIMITS,
        positive=[dict(caseID=c['id'],status='UNRUN',predicates=copy.deepcopy(unrun)) for c in CASES],
        pairs=[dict(**p,status='UNRUN',normal=dict(predicates=copy.deepcopy(unrun)),mutant=dict(predicates=copy.deepcopy(unrun))) for p in PLAN])
    try:
        report['sourceBefore']=protection(); cases=manifest(args.manifest)
        # Immutable planned rows are durable BEFORE check_toolchain or PDF consumers.
        payload=dict(cases=CASES,pairedControls=PLAN,roles=ROLES,predicates=PREDICATES,limits=LIMITS)
        fd=os.open(output/'plan.json',os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
        with os.fdopen(fd,'w') as f: json.dump(payload,f,sort_keys=True,indent=2,allow_nan=False)
        lock=setup(); report['setup']=dict(status='PASS',toolchain='unchanged verify-output.check_toolchain',
                                        boundedConsumers='PRES graph/operator/render and font22eca fork/limits only')
        tags={}; references={}
        # Both independent SOURCE+literal references complete before candidate analysis.
        for case in CASES:
            roles=cases[case['key']]; r=load(roles['partial-or-final'])
            tags[case['key']]='org.ldupdf.presentation/v1/background/'+r['explicitUserSourceIntent']['elementID'].lower()
            work=H.directory(output/('reference-'+case['key'])); path=work/'reference.pdf'
            result=H.bounded(lambda:prepare_reference(roles,case,path,work,lock),work)
            need(result['status']=='PASS','REFERENCE_CONSTRUCTOR_FAILURE'); references[case['key']]=path
            result['exactOutputs']=exact_outputs(work,'reference')
            report.setdefault('preCandidateReferences',{})[case['key']]=result
        report['recordedNativeAssertions']={}
        for index,case in enumerate(CASES):
            roles=cases[case['key']]; tag=tags[case['key']]
            report['recordedNativeAssertions'][case['key']]=receipts(case,roles)
            work=H.directory(output/('positive-'+case['key']))
            report['positive'][index]=H.bounded(lambda:positive(case,roles,tag,references[case['key']],work,lock),work)
            if report['positive'][index]['status']=='PASS': report['positive'][index]['exactOutputs']=exact_outputs(work,'positive')
        for index,control in enumerate(PLAN):
            case=next(c for c in CASES if c['key']==control['case']); roles=cases[case['key']]
            work=H.directory(output/('pair-'+str(index+1).zfill(2)))
            result=H.bounded(lambda:pair(control,case,roles,tags[case['key']],references[case['key']],work,lock),work)
            report['pairs'][index]={**report['pairs'][index],**result}
            if result['status']=='PASS': report['pairs'][index]['exactOutputs']=exact_outputs(work,'pair')
    except BaseException as exc:
        report['error']=dict(kind='setupOrInfrastructure',reason=type(exc).__name__+': '+str(exc)[:1000])
        if report['setup']['status']!='PASS': report['setup']['status']='FAIL'
    finally:
        try:
            report['sourceAfter']=protection()
            need(report.get('sourceBefore')==report['sourceAfter'],'FOCUSED_SOURCE_CHANGED')
        except BaseException as exc:
            report['sealFailure']=str(exc)[:1000]
        accounting(report)
        if report.get('error') or report.get('sealFailure'): report['status']='FAIL'
        try:
            if 'H' in globals():
                inventory=H.output_inventory(output,1500,256*1024*1024)
                report['ownedInventoryBeforeReport']=inventory
                report['expectedFinalFilesOnFullPass']=1343
                if report['status']=='PASS': need(inventory['files']==1342,'EXACT_FINAL_FILE_COUNT')
        except BaseException as exc:
            report['outputFailure']=str(exc)[:1000]; report['status']='FAIL'
        data=(json.dumps(report,sort_keys=True,indent=2,allow_nan=False)+'\n').encode()
        need(len(data)<=32*1024*1024,'REPORT_CAP')
        fd=os.open(output/'report.json',os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
        with os.fdopen(fd,'wb') as f: f.write(data)
    return 0 if report['status']=='PASS' else 1


if __name__=='__main__':
    raise SystemExit(main())
