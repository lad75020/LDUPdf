#!/usr/bin/env python3
"""Unshipped T038 sequential IMAGE actual-output checker. AUTHORED / UNRUN.

Parent, only after source-author EXIT:
 .hermes/qa-tools/bin/python -I Tests/Tools/verify-image-sequential-roundtrip.py \
  --manifest Documentation/Evidence/T038/image-lifecycle-and-four-edit-green-attachments/manifest.json \
  --output Documentation/Evidence/T038/image-sequential-forensics-r1

This finite four-method corpus is not a general PDF validator, native test
runner, production verifier, SDK raw-output observer or publisher receipt.
No application imports, namespace patches, acceptance override or candidate adoption.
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
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
EVIDENCE = ROOT / 'Documentation/Evidence/T038'
CORPUS = EVIDENCE / 'image-lifecycle-and-four-edit-green-attachments'
SEAL = EVIDENCE / 'image-sequential-forensic-source/before-seal.json'
SEAL_SHA = '7f302f69fe1ab002a00df5b7473e76c34d4063243e9d3021143a096b5102f54a'
CORPUS_SEAL = EVIDENCE / 'image-sequential-forensic-source/corpus-seal.json'
CORPUS_SEAL_SHA = '450fba2b4ee17a3559691b4c37fe1a1fa4b28a199f3e4110e42edc370a3b0290'
MANIFEST_SHA = '583788dced82129481813d61cccc4927d7a15cc651050eb7bf1684a9f5284a49'
HELPER_SHA = 'caaf2aa5acf0b4edb1acd979c01591c21c1a0bc5771f2c44bd2d735864be9a14'
GATE_SHA = '2e81171357df060d34887e879e62997dde760755b4e1b89cd59f6b4bb2338476'
# Xcode rewrote this user-interface session blob during read-only authoring.
# It is recorded in before/after evidence, not executable source/configuration.
# No native code, project.pbxproj, scheme, signing or tool pin is excluded.
VOLATILE_UI_STATE = 'Native/LDUPdf/LDUPdf.xcodeproj/project.xcworkspace/xcuserdata/laurent.xcuserdatad/UserInterfaceState.xcuserstate'
SOURCE_SHA = '41cd3b5abeece81b9622ae47181a07303062a4ef4908e7d0c73a8f92a43ade4c'
CAP = 2 * 1024 * 1024
UUID = r'[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}'
METHODS = {
 'old-resource-add': 'EditingImageLifecycleProofTests/testQ2StaleImageResourceCurrentAddEnvelopeThenFreshResourceCommits()',
 'old-resource-replace': 'EditingImageLifecycleProofTests/testQ2StaleImageResourceFreshTokenCurrentReplaceEnvelopeThenFreshResourceCommits()',
 'historical-token-remove': 'EditingImageLifecycleProofTests/testQ2StaleImageTokenCurrentEnvelopeThenFreshTokenRemoveCommits()',
 'repeated': 'EditingImageRepeatedEditRegressionTests/testFourCurrentImageMovesPreserveDistinctNeutralStatesThroughNewCopies()',
}
SOURCE_RGB = bytes([255,0,0, 0,255,0, 0,0,255, 255,255,0])
PNG_RGB = bytes([0,0,255, 255,0,0, 255,255,0, 255,255,255])
OLD = [40,0,0,20,20,30]
MOVED = [40,0,0,20,20,90]
OTHER = [40,0,0,20,80,30]
ADDED = [40,0,0,20,140,30]
# Literal expectations declared independently before any candidate is opened.
# Each entry is the ordered list of (matrix, literal RGB). No old move-profile
# positive predicate is reused for the new R2/R3/R4 expectations.
INTENTS = {
 'old-resource-add/R1': [(MOVED,SOURCE_RGB),(OTHER,SOURCE_RGB)],
 'old-resource-add/R2': [(MOVED,SOURCE_RGB),(OTHER,SOURCE_RGB),(ADDED,PNG_RGB)],
 'old-resource-replace/R1': [(MOVED,SOURCE_RGB),(OTHER,SOURCE_RGB)],
 'old-resource-replace/R2': [(MOVED,PNG_RGB),(OTHER,SOURCE_RGB)],
 'historical-token-remove/R1': [(MOVED,SOURCE_RGB),(OTHER,SOURCE_RGB)],
 'historical-token-remove/R2': [(OTHER,SOURCE_RGB)],
 'repeated/R1': [(MOVED,SOURCE_RGB),(OTHER,SOURCE_RGB)],
 'repeated/R2': [([40,0,0,20,20,60],SOURCE_RGB),(OTHER,SOURCE_RGB)],
 'repeated/R3': [([40,0,0,20,20,150],SOURCE_RGB),(OTHER,SOURCE_RGB)],
 'repeated/R4': [(OLD,SOURCE_RGB),(OTHER,SOURCE_RGB)],
}
LIMITS = [
 'Final canonical/published PDFs only: SDK pre-conservation raw GS omission/injection is NOT observable here.',
 'GS-specific in-worker injected raw negatives: UNRUN; final PDF mutations do not certify raw gates.',
 'NativeOutcome=NOT_INFERRED. Consult complete native xcresults separately, including preserved first failures.',
 'Source SHA/profile and actual unencrypted PDF structure establish this synthetic non-DocCrypt scope; JSON owner permissions alone do not establish OS/TCC or native authorization.',
 'Worker tile RGBA receipts are admission/binding/dimensions only, never independent pixel evidence.',
 'No private publisher receipt is exposed; byte-equal canonical/publication plus recorded session/history are checked without inventing one.',
 'pypdf pinned _data checks stored bytes; get_data separately checks decoded bytes and Filter/DecodeParms. Absolute object numbers may change between documents.',
 'Inactive old GS names must remain in final graph, but need not remain active. Raw SDK content-loop identity is not required or proved.',
 'No secure erasure: Remove retains original Shared payload for other occurrences/page2; no arbitrary image/ICC/font/encryption/profile support.',
 'No native/UI/signing/permission/cancel/deadline/recovery/Reader/Expected_Frame qualification from this checker. T038 remains open; no T039.',
]
H = None

class Rejected(ValueError):
    pass


def need(ok, name):
    if not ok:
        raise Rejected(name)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def owned(path, exists=True):
    path = Path(path).absolute()
    need('..' not in path.parts, 'PATH_TRAVERSAL')
    for p in [path, *path.parents]:
        need(not p.is_symlink(), 'SYMLINK_REFUSED')
    path = path.resolve(strict=exists)
    need(path.is_relative_to(EVIDENCE.resolve()) and path != EVIDENCE.resolve(), 'OWNED_EVIDENCE_REQUIRED')
    return path


def read(path):
    path = owned(path)
    need(path.is_file() and 0 < path.stat().st_size <= CAP, 'INPUT_BOUND')
    data = path.read_bytes()
    need(0 < len(data) <= CAP, 'INPUT_BOUND')
    return data


def load_json(data):
    def pairs(items):
        result = {}
        for k,v in items:
            need(k not in result, 'DUPLICATE_JSON_KEY')
            result[k] = v
        return result
    def nonfinite(value):
        raise Rejected('NONFINITE_JSON')
    return json.loads(data, object_pairs_hook=pairs, parse_constant=nonfinite)


def dump(path, value):
    with owned(path, False).open('x') as f:
        json.dump(value, f, indent=2, sort_keys=True, allow_nan=False)
        f.write('\n')


def metadata(path):
    path = owned(path)
    a = path.stat()
    parent_a = path.parent.stat()
    data = read(path)
    b = path.stat()
    parent_b = path.parent.stat()
    fields = lambda s: (s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns,s.st_mode,s.st_uid)
    need(fields(a) == fields(b), 'INPUT_CHANGED_DURING_READ')
    need(fields(parent_a) == fields(parent_b), 'INPUT_PARENT_CHANGED_DURING_READ')
    return dict(path=str(path.relative_to(ROOT)), sha256=sha(data), byteCount=len(data),
                device=a.st_dev, inode=a.st_ino, mtimeNS=a.st_mtime_ns, ctimeNS=a.st_ctime_ns,
                mode=a.st_mode, uid=a.st_uid, parentDevice=parent_a.st_dev,
                parentInode=parent_a.st_ino, parentMode=parent_a.st_mode, parentUid=parent_a.st_uid)


def configure():
    global H
    need(sys.flags.isolated == 1, 'ISOLATED_PINNED_INTERPRETER_REQUIRED')
    need(sha(read(SEAL)) == SEAL_SHA, 'SOURCE_SEAL_PIN')
    seal = load_json(read(SEAL))
    alias_bytes = read(EVIDENCE/'image-sequential-forensic-source/known-source-aliases.json')
    need(sha(alias_bytes) == 'bbbbad206ecf4765c9f901ee1cb2078852c685aced4d90a9bd0d3a5035521b18', 'KNOWN_SOURCE_ALIAS_SEAL')
    aliases = load_json(alias_bytes)
    # No consumer is imported before every existing source/tool/config seal and
    # the real pre-existing check_toolchain() have passed. No module spoofing.
    for rel, fact in seal.items():
        if rel == VOLATILE_UI_STATE:
            continue
        p = ROOT / rel
        need(p.is_file() and not any(x.is_symlink() for x in p.parents), 'SOURCE_PATH_PIN:'+rel)
        if rel in aliases:
            need(p.is_symlink() and str(p.readlink()) == aliases[rel], 'SOURCE_ALIAS_TARGET:'+rel)
            resolved = p.resolve()
            need(resolved.is_relative_to(ROOT) and not any(x.is_symlink() for x in [resolved,*resolved.parents]), 'SOURCE_ALIAS_SCOPE:'+rel)
            target = str(resolved.relative_to(ROOT))
            need(target in seal and seal[target] == fact, 'SOURCE_ALIAS_CANONICAL_PIN:'+rel)
        else:
            need(not p.is_symlink(), 'UNPINNED_SOURCE_ALIAS:'+rel)
        need(sha(p.read_bytes()) == fact['sha256'] and p.stat().st_size == fact['bytes'], 'SOURCE_PIN:'+rel)
    need(sha(read(CORPUS_SEAL)) == CORPUS_SEAL_SHA, 'CORPUS_SEAL_PIN')
    artifact_pins = load_json(read(CORPUS_SEAL))
    need(len(artifact_pins) == 39, 'CORPUS_SEAL_DENOMINATOR')
    for rel, fact in artifact_pins.items():
        data = read(ROOT/rel)
        need(sha(data) == fact['sha256'] and len(data) == fact['bytes'], 'ACTUAL_ATTACHMENT_PIN:'+rel)
    gate = ROOT / 'Tests/Tools/verify-output.py'
    helper = ROOT / 'Tests/Tools/verify-image-roundtrip.py'
    need(sha(gate.read_bytes()) == GATE_SHA and sha(helper.read_bytes()) == HELPER_SHA, 'TRUSTED_HELPER_PINS')
    lock = runpy.run_path(str(gate), run_name='sequential_toolchain_gate')['check_toolchain']()
    # Only primitive graph, strict reader, image I/O, QA serialization and
    # render helpers are called. No old expected_images/compare_structure/
    # reference/receipt_checks/run_case/main/configure_consumers calls or patches.
    H = runpy.run_path(str(helper), run_name='sequential_trusted_primitives')
    need(H['ROOT'] == ROOT and H['EVIDENCE'] == EVIDENCE and H['SOURCE_SHA'] == SOURCE_SHA,
         'HELPER_API_ROOT_KNOWN_PROFILE')
    from pypdf import overwrite_configuration
    from PIL import Image
    overwrite_configuration(maximum_declared_stream_length=CAP, array_based_stream_maximum_output_length=CAP,
        array_maximum_element_count=512, dictionary_maximum_element_count=128, zlib_maximum_output_length=CAP,
        zlib_maximum_recovery_input_length=CAP, stream_decoding_work_maximum_length=8*CAP,
        stream_parsing_work_maximum_count=16000, stream_filters_maximum_length=4,
        page_tree_maximum_depth=8, page_tree_maximum_entries=128, page_tree_maximum_page_entries=512,
        image_maximum_buffer_size=CAP, flate_maximum_columns=400, flate_maximum_row_length=1600,
        jbig2dec_binary=None, disable_legacy_handling=True)
    Image.MAX_IMAGE_PIXELS = 160000
    soft,hard = resource.getrlimit(resource.RLIMIT_FSIZE)
    resource.setrlimit(resource.RLIMIT_FSIZE, (min(16*CAP,hard) if hard != resource.RLIM_INFINITY else 16*CAP, hard))
    return lock


def expected_roles(case):
    if case == 'repeated':
        return {'R0.pdf'} | {f'R{i}-{r}' for i in range(1,5) for r in ('canonical.pdf','published.pdf','resource-facts.json')}
    roles = {'actual-selected-SOURCE.pdf','actual-R0.pdf','actual-R1.pdf','R1-published.pdf',
             'refused-current-actual-R1.pdf','actual-R2.pdf','R2-published.pdf','receipt.json'}
    if case != 'historical-token-remove':
        roles.add('selected-resource.png')
    return roles


def manifest(path):
    path = owned(path)
    need(path == CORPUS/'manifest.json' and sha(read(path)) == MANIFEST_SHA, 'EXACT_MANIFEST_PIN')
    records = load_json(read(path))
    need(isinstance(records,list) and len(records) == 4, 'EXACT_FOUR_METHOD_RECORDS')
    seen_methods,seen_files,seen_times = set(),set(),set()
    cases,inventory = {},[]
    for rec in records:
        need(set(rec) == {'testIdentifier','testIdentifierURL','attachments'}, 'MANIFEST_RECORD_SCHEMA')
        tid = rec['testIdentifier']
        names = [c for c,m in METHODS.items() if m == tid]
        need(len(names) == 1 and tid not in seen_methods, 'UNKNOWN_OR_DUPLICATE_METHOD')
        case = names[0]
        seen_methods.add(tid)
        need(rec['testIdentifierURL'] == 'test://com.apple.xcode/LDUPdf/LDUPdfTests/'+tid.removesuffix('()'), 'METHOD_URL')
        attachments = rec['attachments']
        need(len(attachments) == len(expected_roles(case)), 'ATTACHMENT_COUNT')
        files = {}
        prefix = 'T038-image-repeated-' if case == 'repeated' else 'T038-image-lifecycle-'+case+'-'
        for a in attachments:
            need(set(a) == {'configurationName','deviceId','deviceName','exportedFileName',
                            'isAssociatedWithFailure','suggestedHumanReadableName','timestamp'}, 'ATTACHMENT_SCHEMA')
            match = re.fullmatch(re.escape(prefix)+r'(.+)_0_'+UUID+r'\.(pdf|png|json)', a['suggestedHumanReadableName'])
            need(match is not None, 'ATTACHMENT_NAME')
            role = match[1]+'.'+match[2]
            name = a['exportedFileName']
            need(role in expected_roles(case) and role not in files, 'UNKNOWN_OR_DUPLICATE_ROLE')
            need(re.fullmatch(UUID+r'\.'+match[2],name) is not None and name not in seen_files, 'EXPORT_FILENAME')
            timestamp = a['timestamp']
            need(type(timestamp) in (float,int) and math.isfinite(timestamp)
                 and 1794725054 <= timestamp <= 1794725058 and timestamp not in seen_times, 'UNKNOWN_OR_DUPLICATE_TIMESTAMP')
            need(a['configurationName'] == 'Test Scheme Action' and a['deviceName'] == 'My Mac'
                 and a['deviceId'] == '00006041-000A104134A1801C' and a['isAssociatedWithFailure'] is False, 'NATIVE_EXPORT_CONTEXT')
            seen_files.add(name); seen_times.add(timestamp)
            files[role] = owned(path.parent/name)
            inventory.append(dict(case=case,method=tid,role=role,timestamp=timestamp,**metadata(files[role])))
        need(set(files) == expected_roles(case), 'COMPLETE_ROLE_SET')
        cases[case] = files
    need(set(cases) == set(METHODS) and len(inventory) == 39, 'CLOSED_CORPUS_DENOMINATOR')
    need({p.name for p in path.parent.iterdir()} == seen_files | {'manifest.json'}, 'CLOSED_EXPORT_DIRECTORY')
    return cases,inventory


def raw(obj,key):
    return H['raw'](obj,key)


def key(obj):
    return H['refkey'](obj)


def freeze(pdf,obj):
    return H['frozen'](pdf,obj)[0]


def gs(pdf):
    return pdf.pages[0]['/Resources'].get('/ExtGState',{})


def neutral(obj):
    obj = H['deref'](obj)
    return (set(obj) in ({'/BM','/CA','/ca'}, {'/Type','/BM','/CA','/ca'})
            and obj.get('/Type','/ExtGState') == '/ExtGState' and obj.get('/BM') == '/Normal'
            and obj.get('/CA') == obj.get('/ca') == 1)


def aliases(entries):
    refs = {n:key(r) for n,r in entries.items()}
    return {n:sorted(m for m in refs if refs[m] == r) for n,r in refs.items()}


def state_aliases(pdf):
    return aliases({str(n).lstrip('/'):raw(gs(pdf),n) for n in gs(pdf)})


def xaliases(pdf):
    return aliases({f'{i}/{n}':raw(p['/Resources']['/XObject'],'/'+n)
                    for i,p in enumerate(pdf.pages) for n in ('Shared','Unused')})


def paint(pdf,index):
    """Finite q/Q, cm/re/W/n, rg/RG/w/J/j/gs/Do/f grammar. No Forms here.

    gs payload validity is a separate NAMED predicate: a well-formed alpha
    mutant reaches ACTIVE_NEUTRAL_STATE rather than receiving an exception PASS.
    Every image records the effective inherited GS names at its actual Do.
    """
    from pypdf.generic import ContentStream,NameObject
    p = pdf.pages[index]
    res = p['/Resources']
    need(set(res).issubset({'/XObject','/ExtGState'}) and '/XObject' in res, 'CLOSED_RESOURCE_CATEGORIES')
    state = dict(matrix=[1,0,0,1,0,0],fill=[0,0,0],clip=None,states=[])
    stack,images,paths,uses = [],[],[],[]
    rectangle,pending = None,False
    ops = ContentStream(raw(p,'/Contents'),pdf).operations
    need(len(ops) <= 2000, 'OPERATOR_BOUND')
    for position,(args,op) in enumerate(ops):
        def nums(n):
            need(len(args) == n and all(isinstance(v,(int,float)) and math.isfinite(float(v)) and abs(float(v))<=1000 for v in args), 'OPERATOR_OPERANDS')
            return [float(v) for v in args]
        if op == b'q':
            need(not args and rectangle is None and len(stack)<32, 'Q_PUSH')
            stack.append(copy.deepcopy(state))
        elif op == b'Q':
            need(not args and stack and rectangle is None and not pending, 'Q_POP')
            state = stack.pop()
        elif op == b'cm':
            state['matrix'] = H['mul'](state['matrix'],nums(6))
        elif op in (b'rg',b'RG'):
            color = nums(3)
            need(all(0<=x<=1 for x in color), 'RGB_RANGE')
            if op == b'rg': state['fill'] = color
        elif op in (b'w',b'J',b'j'):
            need(nums(1) == ([1] if op == b'w' else [0]), 'DEFAULT_LINE_STATE')
        elif op == b'gs':
            need(len(args)==1 and isinstance(args[0],NameObject), 'GS_NAME')
            name = str(args[0])
            need(name in res.get('/ExtGState',{}), 'MISSING_USED_GS')
            key(raw(res['/ExtGState'],name))
            state['states'].append(name)
            uses.append(name)
        elif op == b're':
            need(rectangle is None, 'ONE_RECTANGLE')
            rectangle = H['rect'](state['matrix'],nums(4))
        elif op == b'W':
            need(not args and rectangle is not None and not pending, 'CLIP')
            pending = True
        elif op == b'n':
            need(not args and pending and rectangle is not None, 'CLIP_END')
            state['clip'] = H['intersect'](state['clip'],rectangle)
            rectangle,pending = None,False
        elif op == b'f':
            need(not args and rectangle is not None and not pending, 'FILL')
            paths.append(dict(box=rectangle,color=state['fill'],clip=state['clip']))
            rectangle = None
        elif op == b'Do':
            need(len(args)==1 and isinstance(args[0],NameObject) and rectangle is None, 'DO_NAME')
            name = str(args[0])
            need(name in res['/XObject'], 'MISSING_IMAGE')
            ref = raw(res['/XObject'],name)
            image = H['deref'](ref)
            rgb = H['image_rgb'](image)  # no crop Form in this closed corpus
            images.append(dict(matrix=state['matrix'][:],rgbSHA256=sha(rgb),name=name,
                reference=list(key(ref)), states=state['states'][:],opIndex=position,
                paintBox=H['intersect'](state['clip'],H['rect'](state['matrix'],[0,0,1,1]))))
        else:
            raise Rejected('UNKNOWN_OPERATOR:'+repr(op))
    need(not stack and rectangle is None and not pending, 'BALANCED_GRAPHICS')
    return dict(images=images,paths=paths,gsUses=uses)


def source_profile(pdf,path):
    data = read(path)
    need(sha(data)==SOURCE_SHA and b'\nxref\n' in data and b'/ObjStm' not in data, 'EXACT_CLASSIC_R0')
    # Read-only source validation only; old helper's edit expectations are never
    # used. Its pinned source parser has no generated GS in this exact R0.
    H['source_validate'](pdf,path,'move')
    need(not pdf.is_encrypted and '/Encrypt' not in pdf.trailer, 'SOURCE_NON_DOCCRYPT')
    need(paint(pdf,0)['images'][0]['matrix']==OLD, 'SOURCE_SELECTION_BY_LITERAL_PLACEMENT')


def retained_roots(pdf,before):
    """One graph traversal over all OLD names, including now inactive states.

    Common paths retain alias equivalence across metadata, resources, both
    pages and original Shared/Unused. New names are separately constrained.
    """
    roots = dict(info=raw(pdf.trailer,'/Info'),
        catalog={k:v for k,v in pdf.trailer['/Root'].items() if k!='/Pages'},
        trailer={k:v for k,v in pdf.trailer.items() if k not in ('/Size','/Root','/Info')})
    for i,p in enumerate(pdf.pages):
        old = before.pages[i]['/Resources']
        resources = {}
        for cat,values in old.items():
            actual = p['/Resources'].get(cat,{})
            resources[cat] = {n:raw(actual,n) for n in values}
        roots[f'page{i}'] = dict(attributes={k:v for k,v in p.items() if k not in ('/Parent','/Contents','/Resources')},resources=resources)
        if i==1: roots[f'page{i}']['content'] = raw(p,'/Contents')
    return roots


def global_aliases(pdf,roots):
    graph = H['Graph'](pdf)
    graph.freeze(roots)
    entries = graph.ids
    groups = {}
    for fact in entries:
        groups.setdefault((fact['objectNumber'],fact['generation']),[]).append(fact['path'])
    return sorted(sorted(paths) for paths in groups.values())


def structural(source,before,after,stage):
    c = H['Checks']()
    details = {}
    def same(name,a,b,left=before,right=after):
        ga,gb = freeze(left,a),freeze(right,b)
        c.add(name,ga==gb)
        details[name] = dict(beforeGraph=ga,afterGraph=gb)
    same('INFO_ENCODED_GRAPH',raw(before.trailer,'/Info'),raw(after.trailer,'/Info'))
    same('CATALOG_PRIVATE_GRAPH',{k:v for k,v in before.trailer['/Root'].items() if k!='/Pages'},
         {k:v for k,v in after.trailer['/Root'].items() if k!='/Pages'})
    same('TRAILER_PERMISSION_IDS',{k:v for k,v in before.trailer.items() if k not in ('/Size','/Info','/Root')},
         {k:v for k,v in after.trailer.items() if k not in ('/Size','/Info','/Root')})
    def tree(pdf):
        root = raw(pdf.trailer['/Root'],'/Pages'); node=H['deref'](root)
        return dict(properties={k:v for k,v in node.items() if k!='/Kids'},
            order=[key(r) for r in node['/Kids']]==[key(p.indirect_reference) for p in pdf.pages],
            parents=[key(raw(p,'/Parent'))==key(root) for p in pdf.pages])
    same('PAGE_ORDER_PARENT_TREE',tree(before),tree(after))
    for i,(a,b) in enumerate(zip(before.pages,after.pages)):
        same(f'PAGE{i+1}_ATTRS_GEOMETRY',{k:v for k,v in a.items() if k not in ('/Parent','/Contents','/Resources')},
             {k:v for k,v in b.items() if k not in ('/Parent','/Contents','/Resources')})
        c.add(f'PAGE{i+1}_LITERAL_GEOMETRY',list(b['/MediaBox'])==[0,0,200,200]
              and list(b.get('/CropBox',b['/MediaBox']))==[0,0,200,200] and b.get('/Rotate',0)==0)
        ax,bx = a['/Resources']['/XObject'],b['/Resources']['/XObject']
        c.add(f'PAGE{i+1}_OLD_XOBJECT_NAMES',set(ax).issubset(bx))
        for n in ax:
            same(f'PAGE{i+1}_OLD_XOBJECT_{str(n)[1:]}',raw(ax,n),raw(bx,n))
        if i==0:
            # The edited content is mutable and may acquire a Flate transport
            # filter; private properties are not mutable. This is unrelated to
            # the byte-exact retained image/page2/unused stream requirements.
            transport={'/Length','/Filter','/DecodeParms'}
            same('SELECTED_CONTENT_PRIVATE_DICTIONARY',
                 {k:v for k,v in a['/Contents'].items() if k not in transport},
                 {k:v for k,v in b['/Contents'].items() if k not in transport})
            stream=b['/Contents']
            c.add('SELECTED_CONTENT_TRANSPORT_PROFILE',hasattr(stream,'_data')
                  and set(stream).issubset(transport) and stream.get('/Filter') in (None,'/FlateDecode')
                  and '/DecodeParms' not in stream)
        else:
            same('PAGE2_CONTENT_PRIVATE_ENCODED',raw(a,'/Contents'),raw(b,'/Contents'))
            same('PAGE2_RESOURCES_ENCODED',raw(a,'/Resources'),raw(b,'/Resources'))
            same('R0_PAGE2_FULL_GRAPH',{k:v for k,v in source.pages[1].items() if k!='/Parent'},
                 {k:v for k,v in b.items() if k!='/Parent'},source,after)
    old,new = gs(before),gs(after)
    c.add('OLD_STATE_NAMES',set(old).issubset(new))
    same('OLD_STATE_PAYLOADS',{n:raw(old,n) for n in old},{n:raw(new,n) for n in old})
    roots_a,roots_b = retained_roots(before,before),retained_roots(after,before)
    same('GLOBAL_OLD_ENCODED_GRAPH',roots_a,roots_b)
    aa,ab = global_aliases(before,roots_a),global_aliases(after,roots_b)
    c.add('GLOBAL_OLD_ALIAS_CLASSES',aa==ab,dict(before=aa,after=ab))
    paints = [paint(after,i) for i in range(2)]
    added = sorted(set(new)-set(old))
    c.add('ONE_NEW_STATE_PER_GENERATION',len(added)==1)
    oldrefs = {key(raw(old,n)) for n in old}
    # Compare identities ONLY within after; before object numbers may renumber.
    retainedrefs = {key(raw(new,n)) for n in old if n in new}
    newrefs = [key(raw(new,n)) for n in added]
    c.add('NEW_STATE_DISTINCT_FROM_ALL_OLD',len(newrefs)==len(set(newrefs))
          and not (set(newrefs)&retainedrefs))
    all_images = paints[0]['images']
    c.add('NEW_STATE_USED_IN_IMAGE_PAINT',bool(added) and all(any(n in im['states'] for im in all_images) for n in added))
    c.add('ACTIVE_NEUTRAL_STATE',all(neutral(new[n]) for n in paints[0]['gsUses']))
    c.add('ALL_NAMED_STATES_NEUTRAL',all(neutral(new[n]) for n in new))
    if stage in ('repeated/R3','repeated/R4'):
        payloads = [freeze(before,H['deref'](raw(old,n))) for n in old]
        c.add('AT_LEAST_TWO_DISTINCT_EQUAL_OLD_STATES',len(oldrefs)>=2 and bool(payloads)
              and all(p==payloads[0] for p in payloads) and all(neutral(old[n]) for n in old))
    wanted = INTENTS[stage]
    images = paints[0]['images']
    c.add('LITERAL_OCCURRENCE_COUNT',len(images)==len(wanted))
    c.add('LITERAL_TRANSFORMS',len(images)==len(wanted) and [im['matrix'] for im in images]==[m for m,rgb in wanted])
    c.add('LITERAL_SELECTED_PIXELS',len(images)==len(wanted) and [im['rgbSHA256'] for im in images]==[sha(rgb) for m,rgb in wanted])
    c.add('UNIT_INTRINSIC_CROP',len(images)==len(wanted)
          and all(im['paintBox']==H['rect'](m,[0,0,1,1]) for im,(m,rgb) in zip(images,wanted)))
    c.add('BLUE_PATH_LITERAL',paints[0]['paths']==[dict(box=[10,120,40,140],color=[0,0,1],clip=None)] and not paints[1]['paths'])
    c.add('PAGE2_LITERAL_PAINT',len(paints[1]['images'])==1 and paints[1]['images'][0]['matrix']==OTHER
          and paints[1]['images'][0]['rgbSHA256']==sha(SOURCE_RGB))
    xr = xaliases(after)
    c.add('GLOBAL_SHARED_UNUSED_ALIAS',xr=={'0/Shared':['0/Shared','1/Shared'],'1/Shared':['0/Shared','1/Shared'],
              '0/Unused':['0/Unused','1/Unused'],'1/Unused':['0/Unused','1/Unused']})
    shared = list(key(raw(after.pages[0]['/Resources']['/XObject'],'/Shared')))
    others = [im for im in images if im['matrix']==OTHER]
    c.add('OTHER_SHARED_UNCHANGED',len(others)==1 and others[0]['reference']==shared and others[0]['rgbSHA256']==sha(SOURCE_RGB))
    c.add('LITERAL_OCCURRENCE_BINDINGS',len(images)==len(wanted)
          and all((im['reference']==shared) == (rgb==SOURCE_RGB) for im,(m,rgb) in zip(images,wanted)))
    extra_x = set(after.pages[0]['/Resources']['/XObject'])-{'/Shared','/Unused'}
    c.add('EXPLAINED_XOBJECT_NAMES',len(extra_x)==sum(rgb==PNG_RGB for m,rgb in wanted)
          and all(any(im['name']==n for im in images) for n in extra_x))
    # Original R0 Shared/Unused encoded bytes/filter graph remain exact at ALL stages.
    for i in (0,1):
        for n in ('/Shared','/Unused'):
            same(f'R0_PAGE{i+1}_{n[1:].upper()}_ENCODED',raw(source.pages[i]['/Resources']['/XObject'],n),
                 raw(after.pages[i]['/Resources']['/XObject'],n),source,after)
    return c,dict(paint=paints,retainedGraphs=details,oldStateAliases=state_aliases(before),
                  newStateAliases=state_aliases(after),newNames=added,globalXAliases=xr)


def quad(x,y):
    return dict(lowerLeft=dict(x=x,y=y),lowerRight=dict(x=x+40,y=y),
                upperLeft=dict(x=x,y=y+20),upperRight=dict(x=x+40,y=y+20))


def rid(obj,k):
    return H['rid'](obj,k)


def binding(obj,sid,rev):
    return rid(obj,'sessionID')==sid and rid(obj,'revisionID')==rev


def byte_claim(obj,data):
    return obj.get('contentHash')==sha(data) and obj.get('byteCount')==len(data)


def hit(obj,session,matrix):
    token = obj['selector']['token']
    image = obj['payload']['image']['descriptor']
    return (binding(token,rid(session,'sessionID'),rid(session,'currentRevisionID'))
        and token['pageID']==session['pageIDs'][0] and token['boundingQuads']==[quad(matrix[4],matrix[5])]
        and [obj['transform'][k] for k in ('a','b','c','d','tx','ty')]==matrix and obj['kind']=='image'
        and image['pixelWidth']==image['pixelHeight']==2
        and [image['crop'][k] for k in ('x','y','width','height')]==[0,0,1,1])


def tile(obj,session):
    return (rid(obj,'sessionID')==rid(session,'sessionID') and rid(obj,'revisionID')==rid(session,'currentRevisionID')
        and obj['width']==obj['height']==200 and obj['byteCount']==160000
        and re.fullmatch('[a-f0-9]{64}',obj['rgbaSHA256']) is not None
        and obj['claim']=='binding/dimensions/admission only; pixels not independently qualified')


def receipt_checks(case,files):
    """Check actual full JSON assertions/bytes, never infer native test outcome."""
    r = load_json(read(files['receipt.json']))
    c = H['Checks']()
    c.add('RECEIPT_METHOD_PHASE',r['schemaVersion']==1 and r['caseID']=='Q2-STALE/'+case
        and r['nativeTestIdentifier']=='LDUPdfTests/'+METHODS[case]
        and r['phase']=='assertion-body-reached-end; consult-XCTest-result'
        and r['allQ2Accepted'] is False
        and r['nativeOutcome']=='Consult actual XCTest result; reached-end receipt is not PASS')
    s = r['R0']; sid,rev0 = rid(s,'sessionID'),rid(s,'currentRevisionID')
    original = read(files['actual-selected-SOURCE.pdf'])
    c.add('SOURCE_R0_ACTUAL_BYTES',original==read(files['actual-R0.pdf']) and sha(original)==SOURCE_SHA
        and len(s['revisions'])==1 and byte_claim(s['revisions'][0],original)
        and s['sourceIdentity']['contentHash']==SOURCE_SHA and bool(s['sourceIdentity']['resourceIdentifier'])
        and not s['dirty'] and len(s['pageIDs'])==2 and rid(s,'importedRevisionID')==rev0)
    owner = dict(authenticatedRole='owner',canAnnotate=True,canCopy=True,canEdit=True,canFill=True,
                 canPrint=True,canSign=True,encrypted=False,locked=False)
    c.add('RECORDED_OWNER_PERMISSION_PROFILE',s['permissionSnapshot']==owner and s['lockState']=='unlocked')
    c.add('R0_TILE_ADMISSION_ONLY',tile(r['R0TileAdmission'],s))
    last = s
    commit_ids = [rev0]
    reopened_sessions=[]
    reopened_revisions=[]
    for i in (1,2):
        role = f'R{i}'
        data = read(files[f'actual-{role}.pdf'])
        commit,pub,opened = r[role+'Commit'],r[role+'Publication'],r[role+'ReopenedSession']
        snap,request,delta = commit['snapshot'],commit['command'],commit['delta']
        rev,prior = rid(snap,'currentRevisionID'),rid(last,'currentRevisionID')
        commit_ids.append(rev)
        revisions = snap['revisions']; selected = [v for v in revisions if rid(v,'revisionID')==rev]
        need(len(selected)==1, 'COMMITTED_REVISION_RECORD')
        v = selected[0]
        c.add(role+'_COMMIT_CANONICAL_HISTORY',rid(snap,'sessionID')==sid and rev not in commit_ids[:-1]
            and snap['sourceIdentity']==s['sourceIdentity'] and snap['pageIDs']==s['pageIDs']
            and snap['permissionSnapshot']==owner and snap['dirty'] is True and len(revisions)==i+1
            and revisions[:-1]==last['revisions'] and rid(v,'parentRevisionID')==prior
            and byte_claim(v,data) and v['verificationState']=='verified'
            and v['pageManifest']['pageIDs']==s['pageIDs'] and v['triggeringOperationID']==request['operationID']
            and rid(request,'sessionID')==sid and rid(request,'expectedRevisionID')==prior
            and snap.get('savedOutputRevisionID')==last.get('savedOutputRevisionID'))
        action = 'moveImage' if i==1 else {'historical-token-remove':'removeElement','old-resource-add':'addImage','old-resource-replace':'replaceImage'}[case]
        body = request['command']['content']['command']
        c.add(role+'_ACTUAL_COMMAND',set(body)=={action})
        if i==1:
            c.add('R1_LITERAL_MOVE_REQUEST',body[action]['bounds']==quad(20,90) and body[action]['token']==r['actualR0Token'])
        else:
            c.add('R2_MATCHED_CURRENT_REQUEST',request==r['matchedPositiveInput']['request'])
        c.add(role+'_DELTA',rid(delta,'baseRevisionID')==rid(delta,'undoRevisionID')==prior
            and rid(delta,'newRevisionID')==rev and delta['affectedPageIDs']==[s['pageIDs'][0]]
            and not delta['affectedResourceIDs'] and not delta['warnings'] and not delta['preservationReport']['lost']
            and set(delta['preservationReport']['preserved'])=={'pageOrder','text','annotations','forms','links','metadata','permissions'})
        saved = pub['snapshot']
        same_snapshot = copy.deepcopy(snap)
        same_snapshot.update(dirty=False,savedOutputRevisionID=snap['currentRevisionID'])
        c.add(role+'_SAVE_NEW_COPY_BYTES',read(files[role+'-published.pdf'])==data and saved==same_snapshot
            and pub['sha256']==sha(data) and pub['byteCount']==len(data)
            and pub['publisherReceipt']=='private receipt not exposed by saveCopy'
            and r[role+'CollisionCodes']==dict(existingDestination='nameCollision',sourceSameFile='nameCollision'))
        c.add(role+'_ORDINARY_REOPEN',rid(opened,'sessionID')!=sid and rid(opened,'currentRevisionID') not in commit_ids
            and opened['permissionSnapshot']==owner and not opened['dirty'] and len(opened['revisions'])==1
            and byte_claim(opened['revisions'][0],data) and opened['sourceIdentity']['contentHash']==sha(data)
            and len(opened['pageIDs'])==2 and tile(r[role+'ReopenedTileAdmission'],opened))
        reopened_sessions.append(rid(opened,'sessionID'))
        reopened_revisions.append(rid(opened,'currentRevisionID'))
        if i==1:
            c.add('R1_REOPEN_HIT',hit(r['R1ReopenedCurrentHit'],opened,MOVED))
            c.add('R1_OBSERVER_BYTES',r['R1MoveObservation']['sha256']==sha(data)
                  and r['R1MoveObservation']['byteCount']==len(data))
        else:
            c.add('R2_OBSERVER_BYTES',r['R2Observation']['canonicalSHA256']==sha(data))
            def current_hits(facts,session):
                ok = hit(facts['retained'],session,OTHER)
                if case=='historical-token-remove':
                    return ok and facts['removedPointCode']=='unsupportedContent'
                ok = ok and hit(facts['moved'],session,MOVED)
                return ok and (case!='old-resource-add' or hit(facts['added'],session,ADDED))
            c.add('R2_CURRENT_HITS',current_hits(r['R2CurrentHits'],snap) and current_hits(r['R2ReopenedCurrentHits'],opened))
        last = saved
    rev1,rev2 = commit_ids[1:]
    c.add('BOTH_REOPEN_SESSIONS_FRESH',len(set(reopened_sessions))==2
          and len(set(reopened_revisions))==2 and not set(reopened_revisions).intersection(commit_ids))
    t0,t1 = r['actualR0Token'],r['actualR1Token']
    c.add('ACTUAL_TOKEN_REVISIONS',binding(t0,sid,rev0) and binding(t1,sid,rev1)
        and t0['pageID']==t1['pageID']==s['pageIDs'][0]
        and t0['boundingQuads']==[quad(20,30)] and t1['boundingQuads']==[quad(20,90)])
    n,p = r['negativeInput'],r['matchedPositiveInput']
    def outer(value):
        return (rid(value,'outerSession')==sid and rid(value,'outerRevision')==rev1
            and binding(value['commandBinding'],sid,rev1) and rid(value['request'],'sessionID')==sid
            and rid(value['request'],'expectedRevisionID')==rev1)
    c.add('CURRENT_OUTER_ENVELOPE_BOTH_INPUTS',outer(n) and outer(p) and n['commandBinding']==p['commandBinding'])
    action = {'historical-token-remove':'removeElement','old-resource-add':'addImage','old-resource-replace':'replaceImage'}[case]
    nb,pb = [v['request']['command']['content']['command'] for v in (n,p)]
    c.add('PAIRED_ACTION_SCHEMA',set(nb)==set(pb)=={action})
    if case=='historical-token-remove':
        c.add('ISOLATED_STALE_TOKEN',n['payloadToken']==nb[action]['token']==t0 and p['payloadToken']==pb[action]['token']==t1
            and n['resourceBinding'] is None and p['resourceBinding'] is None
            and r['isolatedStaleField']=='payloadToken.revisionID=actual R0; resource=nil')
    else:
        c.add('ISOLATED_STALE_RESOURCE',binding(n['resourceBinding'],sid,rev0) and binding(p['resourceBinding'],sid,rev1)
            and r['isolatedStaleField']=='resourceBinding.revisionID=actual R0; Add has no token, Replace token=current R1')
        c.add('RESOURCE_TOKEN_CURRENT_OR_ABSENT',
            (n['payloadToken'] is None and p['payloadToken'] is None and nb[action]['bounds']==pb[action]['bounds']==quad(140,30)
             and nb[action]['pageID']==pb[action]['pageID']==s['pageIDs'][0]) if case=='old-resource-add'
            else (n['payloadToken']==p['payloadToken']==nb[action]['token']==pb[action]['token']==t1))
        png = read(files['selected-resource.png'])
        H['selected_png'](files['selected-resource.png'])
        for label,rev,body in [('R0Resource',rev0,nb),('R1Resource',rev1,pb)]:
            res = r[label]
            c.add(label+'_ACTUAL_RESOURCE',res['sha256']==sha(png) and binding(res['binding'],sid,rev)
                and res['purpose']=='image' and res['selectionRole']=='sourceRead'
                and res['resourceID']==body[action]['resourceID'] and res['actualDecode']==dict(
                    width=2,height=2,type='public.png',topDownRGBA='AAD///8AAP///wD//////w=='))
    f = r['refusal']
    data1 = read(files['actual-R1.pdf'])
    c.add('EXACT_REFUSAL_NO_WORKER_JOB',f['expectedCode']==f['actualCode']=='revisionConflict'
          and f['beforeWorkerJobs']==f['afterWorkerJobs']==15 and f['workerDrained'] is True
          and f['phase']=='refusal-assertions-reached-end; consult-XCTest-result')
    c.add('REFUSAL_NO_COMMIT_SESSION_HISTORY_SOURCE_FILES',f['beforeSnapshot']==f['afterSnapshot']==r['R1Publication']['snapshot']
        and f['beforeCanonicalSHA256']==f['afterCanonicalSHA256']==sha(data1)
        and f['beforeSourceSHA256']==f['afterSourceSHA256']==SOURCE_SHA
        and f['beforeOwnedInventory']==f['afterOwnedInventory'] and bool(f['beforeOwnedInventory'])
        and f['noCommitSnapshotCanonicalAndFullFilesUnchanged'] is True
        and read(files['refused-current-actual-R1.pdf'])==data1
        and hit(r['postRefusalCurrentHit'],f['afterSnapshot'],MOVED))
    inv = f['beforeOwnedInventory']
    expected_inventory={'original.pdf':SOURCE_SHA,'R1-new-copy.pdf':sha(data1)}
    journal_paths=set()
    for session in (f['beforeSnapshot'],r['R1ReopenedSession']):
        session_root='host-store/sessions/'+rid(session,'sessionID').lower()+'/'
        journal_paths.add(session_root+'journal.json')
        for revision in session['revisions']:
            rel=revision['privateRelativePath']['rawValue']
            need(rel=='snapshots/'+rid(revision,'revisionID').lower()+'.pdf', 'RECORDED_PRIVATE_SNAPSHOT_PATH')
            expected_inventory[session_root+rel]=revision['contentHash']
    if case!='historical-token-remove':
        expected_inventory['lifecycle-selected.png']=sha(read(files['selected-resource.png']))
    c.add('REFUSAL_INVENTORY_BYTE_BINDINGS',inv['original.pdf']==SOURCE_SHA
          and inv['R1-new-copy.pdf']==sha(data1)
          and set(inv)==set(expected_inventory)|journal_paths
          and all(inv[k]==v for k,v in expected_inventory.items())
          and all(not Path(k).is_absolute() and '..' not in Path(k).parts and re.fullmatch('[a-f0-9]{64}',v) for k,v in inv.items()))
    history = r['explicitPositiveHistory']
    c.add('EXPLICIT_POSITIVE_UNDO_REDO',history['undoSHA256']==sha(data1)
        and history['redoSHA256']==sha(read(files['actual-R2.pdf']))
        and rid(history['undoSnapshot'],'currentRevisionID')==rev1 and not history['undoSnapshot']['dirty']
        and rid(history['undoSnapshot'],'savedOutputRevisionID')==rev1
        and rid(history['redoSnapshot'],'currentRevisionID')==rev2 and history['redoSnapshot']['dirty'] is True
        and history['redoSnapshot']==r['R2Commit']['snapshot'])
    c.add('SOURCE_AFTER_AND_DRAIN',r['sourceAfterSHA256']==SOURCE_SHA and r['workerDrained'] is True)
    return c


def source_reference(source,stage,directory):
    """QA literal render reference: only R0 + own table, never a candidate stream."""
    from pypdf import PdfWriter
    from pypdf.generic import NameObject
    w = PdfWriter(); w.clone_document_from_reader(source)
    page = w.pages[0]
    literal_r0 = (b'q 0 0 1 rg 10 120 30 20 re f Q\n'
        b'q 40 0 0 20 20 30 cm /Shared Do Q\nq 40 0 0 20 80 30 cm /Shared Do Q\n')
    need(source.pages[0]['/Contents'].get_data()==literal_r0, 'REFERENCE_R0_LITERAL_SOURCE_BLOCKS')
    need(stage in INTENTS or stage=='source/R0', 'REFERENCE_KNOWN_LITERAL_INTENT')
    wanted = [(OLD,SOURCE_RGB),(OTHER,SOURCE_RGB)] if stage=='source/R0' else INTENTS[stage]
    expected = b'q 0 0 1 rg 10 120 30 20 re f Q\n'
    if any(rgb==PNG_RGB for matrix,rgb in wanted):
        page['/Resources']['/XObject'][NameObject('/QANew')] = w._add_object(H['raw_image'](PNG_RGB))
    for matrix,rgb in wanted:
        name = b'/Shared' if rgb==SOURCE_RGB else b'/QANew'
        expected += b'q '+ ' '.join(str(x) for x in matrix).encode('ascii')+b' cm '+name+b' Do Q\n'
    page[NameObject('/Contents')] = w._add_object(H['new_stream'](expected))
    return H['write_pdf'](w,directory/'qa-reference.pdf')


def r0_checks(files,case,directory,lock):
    """Separate source calibration; never counted as a published edit stage."""
    path=files['R0.pdf' if case=='repeated' else 'actual-R0.pdf']
    prior=metadata(path)
    source=H['pdf_reader'](path)
    source_profile(source,path)
    reference=source_reference(source,'source/R0',directory)
    expected=render(reference,directory,'source-reference',lock)
    actual=render(path,directory,'source-actual',lock)
    comparisons=compare_renders(expected,actual)
    samples=reference_samples(expected,[(OLD,SOURCE_RGB),(OTHER,SOURCE_RGB)])
    checks=H['Checks']()
    checks.add('R0_OWNED_LITERAL_SOURCE_RENDER',all(r['passed'] for r in comparisons))
    checks.add('R0_WHITE_BLUE_QUADRANTS_LITERAL',all(r['passed'] for r in samples))
    checks.add('R0_METADATA_STABLE',metadata(path)==prior)
    details=dict(predicates=checks.rows,sourceMetadata=prior,renderComparisons=comparisons,referenceSamples=samples,
                 scope='source-only calibration, excluded from ten published stage denominator')
    dump(directory/'source-report.json',details)
    return checks,details


def render(path,directory,label,lock):
    """Pinned Poppler only; explicit working directory, sanitized environment."""
    from PIL import Image
    executable = next(x['path'] for x in lock['executables'] if x['name']=='pdftoppm')
    result = {}
    for dpi in (72,144):
        prefix = directory/f'{label}-{dpi}'
        env = dict(PATH='/usr/bin:/bin',LC_ALL='C',LANG='C',TMPDIR=str(directory))
        with tempfile.TemporaryFile(dir=directory) as out,tempfile.TemporaryFile(dir=directory) as err:
            completed = subprocess.run([executable,'-f','1','-l','2','-r',str(dpi),'-png',str(path),str(prefix)],
                cwd=directory,env=env,stdin=subprocess.DEVNULL,stdout=out,stderr=err,timeout=30,check=False)
            need(completed.returncode==0 and out.tell()<=CAP and err.tell()<=CAP, 'POPLER_INFRASTRUCTURE')
            err.seek(0); need(not err.read(), 'POPLER_DIAGNOSTICS')
        names = {p.name for p in directory.glob(prefix.name+'-*.png')}
        need(names=={prefix.name+'-1.png',prefix.name+'-2.png'}, 'ALL_PAGE_RENDER_DENOMINATOR')
        for page in (1,2):
            path_png = directory/(prefix.name+f'-{page}.png')
            with Image.open(io.BytesIO(read(path_png))) as im:
                need(im.format=='PNG' and im.mode=='RGB' and im.size==(200*dpi//72,200*dpi//72), 'EXACT_RGB_RENDER_PROFILE')
                rgb = im.tobytes()
                result[f'{dpi}-page{page}'] = dict(width=im.width,height=im.height,rgb=rgb,
                    rgbSHA256=sha(rgb),pngSHA256=sha(read(path_png)),png=str(path_png.relative_to(ROOT)))
    return result


def compare_renders(expected,actual):
    from PIL import Image
    need(set(expected)==set(actual)=={'72-page1','72-page2','144-page1','144-page2'}, 'RENDER_DENOMINATOR')
    rows=[]
    for k in sorted(expected):
        a,b=expected[k],actual[k]
        need((a['width'],a['height'])==(b['width'],b['height']), 'EXACT_RENDER_DIMENSIONS')
        differences=bytes(abs(x-y) for x,y in zip(a['rgb'],b['rgb']))
        png=ROOT/b['png']
        diff_path=png.with_name(png.stem+'-vs-'+Path(a['png']).stem+'-diff.png')
        with owned(diff_path,False).open('xb') as out:
            Image.frombytes('RGB',(b['width'],b['height']),differences).save(out,format='PNG')
        rows.append(dict(view=k,passed=a['rgb']==b['rgb'],differingChannels=sum(v!=0 for v in differences),
            absoluteRGBDifferencePNG=str(diff_path.relative_to(ROOT)),differencePNGSHA256=sha(read(diff_path)),
            expected={q:v for q,v in a.items() if q!='rgb'},actual={q:v for q,v in b.items() if q!='rgb'}))
    return rows


def reference_samples(rasters,images):
    rows = []
    for dpi in (72,144):
        scale=dpi//72
        for page,wanted in ((1,images),(2,[(OTHER,SOURCE_RGB)])):
            r = rasters[f'{dpi}-page{page}']
            samples = [(2,2,[255,255,255])]
            if page==1: samples.append((20,130,[0,0,255]))
            for m,rgb in wanted:
                x,y=m[4],m[5]
                for dx,dy,index in ((10,15,0),(30,15,1),(10,5,2),(30,5,3)):
                    samples.append((x+dx,y+dy,list(rgb[index*3:index*3+3])))
            for x,y,color in samples:
                offset=((r['height']-1-y*scale)*r['width']+x*scale)*3
                observed=list(r['rgb'][offset:offset+3])
                rows.append(dict(dpi=dpi,page=page,point=[x,y],expectedRGB=color,actualRGB=observed,passed=observed==color))
    return rows


# Fixed paired negative denominator: ten per-stage literal-transform controls,
# then named conservation/GS/alias/payload controls. These are final-PDF faults.
# Pixel-invisible rows explicitly require actual identical all-page RGB at BOTH
# DPIs; they cannot pass from a structural failure alone.
NEGATIVES = [(s,'first-transform','LITERAL_TRANSFORMS',False) for s in INTENTS] + [
 ('repeated/R4','blue-path','BLUE_PATH_LITERAL',False),
 ('repeated/R4','page2-image','PAGE2_LITERAL_PAINT',False),
 ('repeated/R4','unused-encoded','R0_PAGE1_UNUSED_ENCODED',True),
 ('repeated/R4','private-info','INFO_ENCODED_GRAPH',True),
 ('repeated/R4','private-unselected-stream','PAGE2_CONTENT_PRIVATE_ENCODED',True),
 ('repeated/R3','drop-inactive-old-state','OLD_STATE_NAMES',True),
 ('repeated/R4','drop-inactive-old-state','OLD_STATE_NAMES',True),
 ('repeated/R3','old-state-payload','OLD_STATE_PAYLOADS',True),
 ('repeated/R4','old-state-nonneutral','OLD_STATE_PAYLOADS',True),
 ('repeated/R3','new-active-alpha','ACTIVE_NEUTRAL_STATE',False),
 ('repeated/R4','new-active-nonnormal','ACTIVE_NEUTRAL_STATE',False),
 ('repeated/R4','new-unused-neutral','NEW_STATE_USED_IN_IMAGE_PAINT',True),
 ('repeated/R3','global-old-state-collapse','GLOBAL_OLD_ALIAS_CLASSES',True),
 ('repeated/R4','global-old-state-collapse','GLOBAL_OLD_ALIAS_CLASSES',True),
 ('repeated/R3','global-shared-split','GLOBAL_OLD_ALIAS_CLASSES',True),
 ('repeated/R4','global-unused-split','GLOBAL_OLD_ALIAS_CLASSES',True),
 ('repeated/R2','new-state-alias-old','NEW_STATE_DISTINCT_FROM_ALL_OLD',True),
 ('repeated/R3','new-state-alias-old','NEW_STATE_DISTINCT_FROM_ALL_OLD',True),
 ('repeated/R4','new-state-alias-old','NEW_STATE_DISTINCT_FROM_ALL_OLD',True),
 ('old-resource-add/R2','wrong-new-png','LITERAL_SELECTED_PIXELS',False),
 ('old-resource-replace/R2','wrong-new-png','LITERAL_SELECTED_PIXELS',False),
 ('historical-token-remove/R2','restore-removed-image','LITERAL_OCCURRENCE_COUNT',False),
]


def copy_writer(reader):
    from pypdf import PdfWriter
    w=PdfWriter(); w.clone_document_from_reader(reader)
    return w


def mutate(after,before,stage,kind,directory):
    """Serialize a separate QA-only copy. Invalid constructors never mean PASS."""
    from pypdf.generic import ContentStream,NameObject,FloatObject,TextStringObject,DictionaryObject,NumberObject
    w=copy_writer(after)
    page=w.pages[0]; states=page['/Resources'].get('/ExtGState',{})
    old=gs(before)
    added=sorted(set(states)-set(old))
    need(len(added)==1, 'MUTANT_REQUIRES_ONE_ACTUAL_NEW_STATE')
    paints=paint(after,0)
    inactive=sorted(n for n in old if n not in paints['gsUses'])
    ops=None
    if kind in ('first-transform','blue-path','restore-removed-image'):
        content=ContentStream(raw(page,'/Contents'),w)
        ops=content.operations
    if kind=='first-transform':
        first=paints['images'][0]
        at=first['opIndex']
        previous=[i for i,(args,op) in enumerate(ops[:at]) if op==b'cm']
        need(bool(previous), 'MUTANT_CM_NOT_FOUND')
        i=previous[-1]; args=ops[i][0]
        need([float(v) for v in args]==INTENTS[stage][0][0], 'MUTANT_LITERAL_CM_PRECONDITION')
        args[5]=FloatObject(float(args[5])+1)
    elif kind=='blue-path':
        indices=[i for i,(args,op) in enumerate(ops) if op==b'rg' and [float(v) for v in args]==[0,0,1]]
        need(len(indices)==1, 'MUTANT_BLUE_PATH_PRECONDITION')
        ops[indices[0]]=([NumberObject(1),NumberObject(0),NumberObject(0)],b'rg')
    elif kind=='page2-image':
        x=w.pages[1]['/Resources']['/XObject']
        x[NameObject('/Shared')]=w._add_object(H['raw_image'](bytes([128,0,0])+SOURCE_RGB[3:]))
    elif kind=='unused-encoded':
        unused=page['/Resources']['/XObject']['/Unused']
        need(unused._data==bytes([17,31,47]*4), 'MUTANT_UNUSED_LITERAL_PRECONDITION')
        unused._data=bytes([18])+unused._data[1:]
    elif kind=='private-info':
        w._info.get_object()[NameObject('/Author')]=TextStringObject('QA altered retained author')
    elif kind=='private-unselected-stream':
        stream=w.pages[1]['/Contents']
        need(stream.get('/ImageReviewPrivate')=='page2-stream-canary', 'MUTANT_PRIVATE_CANARY_PRECONDITION')
        del stream[NameObject('/ImageReviewPrivate')]
    elif kind in ('drop-inactive-old-state','old-state-payload','old-state-nonneutral'):
        need(bool(inactive), 'MUTANT_REQUIRES_ACTUAL_INACTIVE_OLD_NAME')
        name=inactive[0]
        if kind=='drop-inactive-old-state':
            del states[name]
        elif kind=='old-state-payload':
            states[name][NameObject('/QAChanged')]=NumberObject(1)
        else:
            states[name][NameObject('/ca')]=FloatObject(0.5)
    elif kind in ('new-active-alpha','new-active-nonnormal'):
        target=states[added[0]]
        if kind=='new-active-alpha': target[NameObject('/ca')]=FloatObject(0.5)
        else: target[NameObject('/BM')]=NameObject('/Multiply')
    elif kind=='new-unused-neutral':
        obj=DictionaryObject({NameObject('/BM'):NameObject('/Normal'),NameObject('/CA'):NumberObject(1),NameObject('/ca'):NumberObject(1)})
        states[NameObject('/QAUnusedNeutral')]=w._add_object(obj)
    elif kind=='global-old-state-collapse':
        names=sorted(old)
        pairs=[(a,b) for a in names for b in names if a<b and key(raw(states,a))!=key(raw(states,b))
            and freeze(after,H['deref'](raw(gs(after),a)))==freeze(after,H['deref'](raw(gs(after),b)))]
        need(bool(pairs), 'MUTANT_REQUIRES_TWO_EQUAL_DISTINCT_OLD_STATES')
        a,b=pairs[0]
        states[NameObject(b)]=raw(states,a)
    elif kind in ('global-shared-split','global-unused-split'):
        # Actual old neutral classes are singletons: splitting a neutral class
        # would be invented. Split the real cross-page Shared/Unused class in
        # the SAME global predicate, using an identical independent clone.
        name='/Shared' if kind=='global-shared-split' else '/Unused'
        x=w.pages[1]['/Resources']['/XObject']; original=x[name]
        obj=type(original)()
        obj.update(dict(original)); obj._data=original._data
        x[NameObject(name)]=w._add_object(obj)
    elif kind=='new-state-alias-old':
        need(bool(old), 'MUTANT_REQUIRES_OLD_STATE')
        states[NameObject(added[0])]=raw(states,sorted(old)[0])
    elif kind=='wrong-new-png':
        selected=[im for im in paints['images'] if im['rgbSHA256']==sha(PNG_RGB)]
        need(len(selected)==1, 'MUTANT_NEW_PNG_PRECONDITION')
        # Full wrong literal payload, not merely a changed digest.
        page['/Resources']['/XObject'][NameObject(selected[0]['name'])]=w._add_object(H['raw_image'](SOURCE_RGB))
    elif kind=='restore-removed-image':
        need(stage=='historical-token-remove/R2' and len(paints['images'])==1, 'MUTANT_REMOVE_PRECONDITION')
        extra=ContentStream(H['new_stream'](b'q 40 0 0 20 20 90 cm /Shared Do Q\n'),w).operations
        ops.extend(extra)
    else:
        raise Rejected('UNKNOWN_MUTATION')
    if ops is not None:
        content.operations=ops
        page[NameObject('/Contents')]=w._add_object(content)
    return H['write_pdf'](w,directory/'qa-mutant.pdf')


def stage_paths(case,files,i):
    if case=='repeated':
        return (files['R0.pdf'] if i==1 else files[f'R{i-1}-canonical.pdf'],
                files[f'R{i}-canonical.pdf'],files[f'R{i}-published.pdf'],files['R0.pdf'])
    return (files[f'actual-R{i-1}.pdf'],files[f'actual-R{i}.pdf'],files[f'R{i}-published.pdf'],files['actual-R0.pdf'])


def run_stage(stage,files,directory,lock,case_checks):
    case,role=stage.split('/'); i=int(role[1:])
    prior_path,canonical_path,published_path,source_path=stage_paths(case,files,i)
    input_metadata={label:metadata(p) for label,p in [('R0',source_path),('previousCanonical',prior_path),('currentCanonical',canonical_path),('currentPublished',published_path)]}
    # R0-only intent reference must exist before parsing candidate contents.
    source=H['pdf_reader'](source_path)
    source_profile(source,source_path)
    ref=source_reference(source,stage,directory)
    ref_rasters=render(ref,directory,'reference',lock)
    calibration=reference_samples(ref_rasters,INTENTS[stage])
    before=H['pdf_reader'](prior_path); after=H['pdf_reader'](published_path)
    checks,details=structural(source,before,after,stage)
    checks.add('ACTUAL_CANONICAL_PUBLISHED_EQUAL',read(canonical_path)==read(published_path))
    checks.add('CASE_RECEIPT_OR_FACTS',case_checks.passed())
    checks.add('REFERENCE_LITERAL_RGB_CALIBRATION',all(r['passed'] for r in calibration))
    if case=='repeated':
        facts=load_json(read(files[f'{role}-resource-facts.json']))
        checks.add('REPEATED_FACTS_EXACT_SCHEMA',set(facts)=={'step','beforeNeutralAliases','afterNeutralAliases','originalXObjectAliases','newNames'})
        checks.add('REPEATED_FACTS_ACTUAL_ALIAS_CLASSES',facts['step']==i
            and facts['beforeNeutralAliases']==state_aliases(before) and facts['afterNeutralAliases']==state_aliases(after)
            and facts['originalXObjectAliases']==xaliases(after)
            and facts['newNames']==[n.lstrip('/') for n in details['newNames']])
    actual_rasters=render(published_path,directory,'actual',lock)
    render_rows=compare_renders(ref_rasters,actual_rasters)
    checks.add('FULL_ALLPAGE_RGB_EXACT',all(r['passed'] for r in render_rows))
    end_metadata={label:metadata(p) for label,p in [('R0',source_path),('previousCanonical',prior_path),('currentCanonical',canonical_path),('currentPublished',published_path)]}
    checks.add('INPUT_METADATA_STABLE',input_metadata==end_metadata)
    row=dict(stage=stage,method=METHODS[case],status='PASS' if checks.passed() else 'FAIL',
        nativeOutcome='NOT_INFERRED',allQ2Accepted=False,inputMetadataBefore=input_metadata,inputMetadataAfter=end_metadata,
        intent=[dict(matrix=m,RGBTopDown=list(rgb)) for m,rgb in INTENTS[stage]],predicates=checks.rows,
        renderComparisons=render_rows,referenceCalibration=calibration,**details)
    dump(directory/'stage-report.json',row)
    return row,dict(source=source,before=before,after=after,actualRasters=actual_rasters,referenceRasters=ref_rasters)


def run_negative(stage,kind,target,invisible,cache,directory,lock):
    normal=cache[stage]
    source,before,after=normal['source'],normal['before'],normal['after']
    control=H['write_pdf'](copy_writer(after),directory/'qa-control.pdf')
    control_pdf=H['pdf_reader'](control)
    control_checks,_=structural(source,before,control_pdf,stage)
    control_rgb=render(control,directory,'control',lock)
    control_rows=compare_renders(normal['referenceRasters'],control_rgb)
    control_pass=control_checks.passed() and all(x['passed'] for x in control_rows)
    need(control_pass, 'SERIALIZED_NORMAL_CONTROL_FAILED')
    mutant=mutate(after,before,stage,kind,directory)
    parsed=H['pdf_reader'](mutant)  # an exception is a FAIL, never negative PASS
    rejected,details=structural(source,before,parsed,stage)
    targets=[r for r in rejected.rows if r['predicate']==target]
    need(len(targets)==1, 'INTENDED_NAMED_PREDICATE_MISSING')
    mutant_rgb=render(mutant,directory,'mutant',lock)
    vs_normal=compare_renders(normal['actualRasters'],mutant_rgb)
    vs_reference=compare_renders(normal['referenceRasters'],mutant_rgb)
    identical=all(r['passed'] for r in vs_normal)
    ok=not targets[0]['passed'] and (not invisible or identical)
    failures=[r['predicate'] for r in rejected.rows if not r['passed']]
    row=dict(stage=stage,mutation=kind,intendedPredicate=target,status='PASS' if ok else 'FAIL',
        nativeOutcome='NOT_INFERRED',allQ2Accepted=False,rawSDKGateProof=False,normalStageRequiredPass=True,serializedControlPass=control_pass,
        controlPredicates=control_checks.rows,controlRenderComparisons=control_rows,
        intendedNamedPredicateFailed=not targets[0]['passed'],failedPredicates=failures,
        renderIdenticalRequired=invisible,actualAllpageRGBIdentical=identical,
        actualVsMutantRenderComparisons=vs_normal,referenceVsMutantRenderComparisons=vs_reference,
        mutantPredicates=rejected.rows,mutantMetadata=metadata(mutant),controlMetadata=metadata(control),
        correlatedFailures='Encoded graph/name/alias/neutral/pixel predicates share the explicitly mutated object; only the intended named failure calibrates this row.',
        aliasScope='Old neutral singleton classes cannot be split; split rows target actual cross-page Shared/Unused aliases in the same GLOBAL_OLD_ALIAS_CLASSES predicate.',
        **details)
    dump(directory/'negative-report.json',row)
    return row


def counts(rows):
    return {s:sum(r['status']==s for r in rows) for s in ('PASS','FAIL','UNRUN','SKIP')}


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--manifest',required=True,type=Path)
    ap.add_argument('--output',required=True,type=Path)
    args=ap.parse_args()
    output=owned(args.output,False)
    need(not output.exists() and output.parent==EVIDENCE
         and re.fullmatch(r'image-sequential-forensics-r[1-9][0-9]*',output.name), 'NEW_OWNED_OUTPUT_DIRECTORY_REQUIRED')
    output.mkdir(mode=0o700)
    report=dict(schemaVersion=1,scope='T038 closed sequential IMAGE final-PDF QA',status='FAIL',allQ2Accepted=False,
        nativeOutcome='NOT_INFERRED',checkerSHA256=sha(Path(__file__).read_bytes()),manifestExpectedSHA256=MANIFEST_SHA,
        sourceSealSHA256=SEAL_SHA,corpusSealSHA256=CORPUS_SEAL_SHA,helperSHA256=HELPER_SHA,limits=LIMITS,methodDenominator=4,publishedStageDenominator=10,
        excludedNonSourceUIState=dict(path=VOLATILE_UI_STATE,reason='transient Xcode user interface blob; before/after drift recorded, actor unverified'),
        attachmentDenominator=39,negativeDenominator=len(NEGATIVES),gsSpecificRawInjection='UNRUN',
        nativeEvidence=dict(currentFour='image-lifecycle-and-four-edit-green.xcresult',
                            original13Safety7='image-original13-and-safety7-green.xcresult',qualification='separate parent native result; NOT_INFERRED here'),
        positives=[dict(stage=s,status='UNRUN') for s in INTENTS],
        negatives=[dict(stage=s,mutation=k,intendedPredicate=p,renderIdenticalRequired=b,status='UNRUN') for s,k,p,b in NEGATIVES])
    cache={}
    try:
        lock=configure()
        report['checkToolchain']='PASS'
        report['toolchain']=dict(pythonVersion=sys.version,distributions=[dict(name=x['name'],version=x['version']) for x in lock['pythonDistributions']],
                                 executables=lock['executables'],nativeLibraries=lock['nativeLibraries'])
        cases,inventory=manifest(args.manifest)
        report['inventory']=inventory
        report['manifestSHA256']=sha(read(args.manifest))
        report['roleCounts']={case:len(files) for case,files in cases.items()}
        report['caseChecks']={}
        case_checks={}
        for case,files in cases.items():
            source_directory=output/(case+'-R0-source-validation')
            source_directory.mkdir(mode=0o700)
            source_checks,source_details=r0_checks(files,case,source_directory,lock)
            if case=='repeated':
                checks=H['Checks']()
                checks.add('REPEATED_HAS_NO_INVENTED_RECEIPT','receipt.json' not in files and len(files)==13)
            else:
                checks=receipt_checks(case,files)
            for r in source_checks.rows:
                checks.add(r['predicate'],r['passed'],r['detail'])
            case_checks[case]=checks
            report['caseChecks'][case]=dict(status='PASS' if checks.passed() else 'FAIL',predicates=checks.rows,
                                          sourceValidation=source_details,nativeOutcome='NOT_INFERRED')
        # Stage keys are method+stage, NEVER deduplicated by digest; identical R1
        # bytes in three legitimate cases retain three independent denominators.
        closed=set()
        for offset,stage in enumerate(INTENTS):
            need(stage not in closed,'DUPLICATE_STAGE')
            closed.add(stage)
            case,role=stage.split('/')
            directory=output/(case+'-'+role); directory.mkdir(mode=0o700)
            try:
                report['positives'][offset],cache[stage]=run_stage(stage,cases[case],directory,lock,case_checks[case])
            except Exception as e:
                report['positives'][offset].update(status='FAIL',errorType=type(e).__name__,error=str(e),
                    reason='consumer/profile/reference exception; no positive acceptance')
            print(stage+': '+report['positives'][offset]['status'],flush=True)
        need(len(closed)==10,'TEN_PUBLISHED_STAGES_REQUIRED')
        normals={r['stage']:r for r in report['positives']}
        negroot=output/'qa-final-pdf-negatives'; negroot.mkdir(mode=0o700)
        for i,(stage,kind,target,invisible) in enumerate(NEGATIVES):
            if normals[stage]['status']!='PASS':
                report['negatives'][i]['reason']='Actual normal stage failed; negative remains UNRUN'
                continue
            directory=negroot/(f'{i+1:02d}-'+stage.replace('/','-')+'-'+kind); directory.mkdir(mode=0o700)
            try:
                report['negatives'][i]=run_negative(stage,kind,target,invisible,cache,directory,lock)
            except Exception as e:
                report['negatives'][i].update(status='FAIL',errorType=type(e).__name__,error=str(e),
                    reason='Constructor/parser/infrastructure exception; intended named rejection NOT certified')
        report['inventoryStableAtClose']=all(metadata(ROOT/r['path'])=={k:v for k,v in r.items() if k not in ('case','method','role','timestamp')} for r in inventory)
        report['status']='PASS' if (report['inventoryStableAtClose'] and all(r['status']=='PASS' for r in report['positives']+report['negatives'])
            and all(r['status']=='PASS' for r in report['caseChecks'].values())) else 'FAIL'
    except Exception as e:
        report['setupFailure']=dict(errorType=type(e).__name__,error=str(e))
    report['positiveCounts']=counts(report['positives'])
    report['negativeCounts']=counts(report['negatives'])
    report['negativeCountsByStage']={s:counts([r for r in report['negatives'] if r['stage']==s]) for s in INTENTS}
    dump(output/'report.json',report)
    print(json.dumps(dict(status=report['status'],allQ2Accepted=False,nativeOutcome='NOT_INFERRED',
        positives=report['positiveCounts'],negatives=report['negativeCounts'],report=str((output/'report.json').relative_to(ROOT))),sort_keys=True))
    return 0 if report['status']=='PASS' else 1


if __name__=='__main__':
    raise SystemExit(main())
