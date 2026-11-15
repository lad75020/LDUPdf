#!/usr/bin/env python3
"""Unshipped T038 app-tagged presentation forensic QA. AUTHORED, UNRUN.

Parent runs ONLY after source-author EXIT, in the existing pinned environment:
 .hermes/qa-tools/bin/python -I Tests/Tools/verify-presentation-roundtrip.py \
 --manifest Documentation/Evidence/T038/presentation-six-native-green-attachments/manifest.json \
 --output Documentation/Evidence/T038/presentation-forensics-r2

Finite public synthetic corpus only. No native/SDK imports, producer golden,
application admission override, publication, original mutation, or task closure.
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
import warnings
import zlib

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
EVIDENCE = ROOT / 'Documentation/Evidence/T038'
CORPUS = EVIDENCE / 'presentation-six-native-green-attachments'
AUTHOR = EVIDENCE / 'presentation-forensic-source'
CAP = 2 * 1024 * 1024
SOURCE_SHA = 'ce07e5ce3a12e84fd738d3ea73884a61439b149d145f7473e7a85f8858da8552'
MANIFEST_SHA = '9c9eb1b336fc269ea314cc7257f42fbaeb46c9d6e62df9149b38bde6829207ec'
SEAL_SHA = '53c101de32918d4ba92b3d1cd379ffaf22f4fe4df64915b8d65c608ce37fb433'
CORPUS_SEAL_SHA = '90028cd0b453e923b99a415abdd4a85cae6de4b93ac9601f0bc78c1cb678f35c'
GATE_SHA = '2e81171357df060d34887e879e62997dde760755b4e1b89cd59f6b4bb2338476'
PYTHON_SHA = '29f3d76003dfe31a58c6e8af63bc40d9fcb3ddcba4234f6d4107fd4f45dfcce8'
PYTHON_REALPATH = Path('/Volumes/WDBlack4TB/opt/miniconda3/bin/python3.13')
# Recorded post-r1 DEBUG-only RAW qualification integration, NOT a repin of
# historical runtime evidence. All other historical 340 entries remain exact.
HEADER_PATH = 'Native/LDUPdf/LDUPdfDocumentWorker/EngineAdapter/PresentationSupport/PresentationConservation.h'
HEADER_TRANSITION = (
 (20762, '6d09666632df4178b28657e842c487c7acd948eea554bbc220139aabea9e155b'),
 (36087, '2d181795612e013c72c9cb59d27112193a35e456ea81be22af8dcfe2eac0247c'))
RAW_ADDED_PINS = {
 'Native/LDUPdf/LDUPdfTests/Integration/PresentationUnusedResourceQualificationFixture.swift':
 (12844, '24ac55995a3bdbf3d077ba4266e9d5dd06034417bf99994c3bb645f983376878'),
 'Native/LDUPdf/LDUPdfTests/Integration/PresentationUnusedResourceQualificationTests.swift':
 (12582, '5758b7662db5138dfe75c96520bb55bc55ef758f21ced22ff23272b74c53a47a'),
}
UUID = r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}'
# Expected intent is literal and exists before any candidate read/consumer import.
FAMILIES = {
 'background': ('Background', 'BG'), 'watermark': ('Watermark', 'WM'),
 'header': ('Header', 'HEADER'), 'footer': ('Footer', 'FOOTER'),
 'pageNumber': ('PageNumber', 'PAGENO'), 'bates': ('Bates', 'BATES'),
}
STAGES = {1: 'ADD', 2: 'CHANGE', 3: 'REMOVE'}
STYLE = {
 1: dict(rgb=[204,51,26], alpha=128, size=12, origin=[45,150],
         intentRGB=[.8,.2,.1], opacity=.5, prefix='DOC-', suffix='-X', start=7),
 2: dict(rgb=[26,102,204], alpha=191, size=18, origin=[50,250],
         intentRGB=[.1,.4,.8], opacity=.75, prefix='REV-', suffix='-Y', start=17),
}
LABELS = {
 'background': {1:['','',''], 2:['','','']},
 'watermark': {1:['FIRST {page}','','FIRST {page}'],2:['SECOND {page}','','SECOND {page}']},
 'header': {1:['FIRST {page}','','FIRST {page}'],2:['SECOND {page}','','SECOND {page}']},
 'footer': {1:['FIRST {page}','','FIRST {page}'],2:['SECOND {page}','','SECOND {page}']},
 'pageNumber': {1:['FIRST 1','','FIRST 3'],2:['SECOND 1','','SECOND 3']},
 'bates': {1:['DOC-0008-X','','DOC-0007-X'],2:['REV-0018-Y','','REV-0017-Y']},
}
VIEWS = [f'{dpi}-page{p}' for dpi in (72,144) for p in (1,2,3)]
PREDICATES = ['retainedGraph','paint','tags','pypdfText','popplerText','wholeRGB']
POSITIVE_PLAN = [dict(caseID=f'Q2-{v[1]}-{STAGES[s]}',family=f,stage=s,
 method=f'EditingPresentationRoundTripTests/testQ2{v[0]}AddChangeRemoveThreePublishedCopies()')
 for f,v in FAMILIES.items() for s in STAGES]
# Fixed rows, never selected/dropped according to consumer results. Last boolean
# means full baseline/mutant RGB identity is REQUIRED (not assumed).
NEGATIVE_PLAN = [
 ('selected-glyph','watermark',1,'paint',False),
 ('old-FIRST-visible','watermark',2,'paint',False),
 ('old-FIRST-white','watermark',2,'paint',True),
 ('old-FIRST-invisible','watermark',2,'paint',True),
 ('wrong-placement','watermark',1,'paint',False),
 ('wrong-size','watermark',1,'paint',False),
 ('wrong-RGB','watermark',1,'paint',False),
 ('wrong-alpha','watermark',1,'paint',False),
 ('background-alpha','background',1,'paint',False),
 ('background-over-blue','background',1,'paint',False),
 ('bates-range-order','bates',1,'paint',False),
 ('bates-prefix','bates',2,'paint',False),
 ('bates-start','bates',2,'paint',False),
 ('physical-page-off-one','pageNumber',2,'paint',False),
 ('missing-tag','watermark',1,'tags',True),
 ('wrong-tag-UUID','watermark',1,'tags',True),
 ('wrong-tag-kind','watermark',1,'tags',True),
 ('unselected-tag','watermark',1,'tags',True),
 ('restored-removed-target','watermark',3,'paint',False),
 ('unselected-blue-paint','watermark',2,'paint',False),
 ('unselected-encoded-comment','watermark',2,'retainedGraph',True),
 ('keywords-delimiters','watermark',2,'retainedGraph',True),
 ('title-present-empty','watermark',2,'retainedGraph',True),
 ('title-absent','watermark',2,'retainedGraph',True),
 ('catalog-private','watermark',2,'retainedGraph',True),
 ('unused-form-encoded','watermark',2,'retainedGraph',True),
 ('unused-form-Filter','watermark',2,'retainedGraph',True),
 ('unused-form-real-DecodeParms','watermark',2,'retainedGraph',True),
 ('unused-form-private','watermark',2,'retainedGraph',True),
 ('lost-Unused-name','watermark',2,'retainedGraph',True),
 ('lost-Keep-name','watermark',2,'retainedGraph',True),
 ('form-cross-root-alias-clone','watermark',2,'retainedGraph',True),
 ('font-cross-root-alias-clone','watermark',2,'retainedGraph',True),
 ('wrong-MediaBox','watermark',2,'retainedGraph',False),
 ('wrong-CropBox','watermark',2,'retainedGraph',False),
 ('wrong-Rotate','watermark',2,'retainedGraph',False),
 ('trailer-ID','watermark',2,'retainedGraph',True),
 ('added-unused-XObject','watermark',2,'retainedGraph',True),
 ('foreign-page-reference','watermark',2,'retainedGraph',True),
 # These are TEST SOURCE VARIANTS, not actual native inputs/SDK raw injection.
 ('source-real-params-removed','watermark',2,'retainedGraph',True),
 ('source-real-params-modified','watermark',2,'retainedGraph',True),
 ('source-absent-params-added-null','watermark',2,'retainedGraph',True),
 ('source-private-null-removed','watermark',2,'retainedGraph',True),
 # Independent final-PDF oracle controls; never worker RAW admission tests.
 ('leaf-missing-Parent','watermark',2,'retainedGraph',True),
 ('leaf-wrong-Parent-reference','watermark',2,'retainedGraph',True),
 ('leaf-value-equal-orphan-Parent','watermark',2,'retainedGraph',True),
 ('unused-form-encoded-only-recompression','watermark',2,'retainedGraph',True),
]
NEW_GRAPH_REASONS = {
 'leaf-missing-Parent': 'PAGE_OWNERSHIP_MISSING_PARENT:',
 'leaf-wrong-Parent-reference': 'PAGE_OWNERSHIP_PARENT_IDENTITY:',
 'leaf-value-equal-orphan-Parent': 'PAGE_OWNERSHIP_PARENT_IDENTITY:',
 'unused-form-encoded-only-recompression': 'STORED_ENCODED_BYTES:',
}
LIMITS = [
 'AUTHORED_UNRUN source status is not a runtime result. Parent owns first isolated execution and review.',
 'AllQ2Accepted=false; nativeOutcome=NOT_INFERRED. Native xcresults must be assessed separately.',
 'Final saved-PDF controls do NOT exercise worker raw selected-unused-Form omission/injection branches: workerRawXobjectSpecificCases=UNRUN.',
 'No Signed Release, worker tile pixel/performance, privacy, permissions/signature matrix, cancel/deadline or imported presentation qualification.',
 'The six app-tagged families do not qualify separate metadata-four/geometry-two component gates or all Q2.',
 'Source-variant parameter controls are QA-only source graphs, never relabeled actual native input or raw SDK edits.',
 'Whole-page white RGB uses pinned Poppler at 72/144 dpi, zero tolerance, all three pages, no mask. This is a finite renderer profile.',
 'Font metric semantics use independent Standard-14 Helvetica metrics. No arbitrary font, CJK, rotation or locale profile is added.',
 'pypdf numbers have parsed numeric equality; raw lexical spelling is NOT proved where the parser discards it.',
 'Remove proves reachable paint/tag/text absence and original visual equality, not secure erasure of historical/unreachable bytes.',
 'Ordinary Save Copy receipts expose no private atomic publisher receipt; checked binding evidence does not invent one.',
]

class Refused(ValueError):
    pass


def need(ok, message):
    if not ok:
        raise Refused(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def json_load(data):
    def pairs(values):
        result = {}
        for k,v in values:
            need(k not in result, 'DUPLICATE_JSON_KEY')
            result[k] = v
        return result
    def bad(value):
        raise Refused('NONFINITE_JSON')
    return json.loads(data, object_pairs_hook=pairs, parse_constant=bad)


def safe(path, base=EVIDENCE, exists=True):
    need('..' not in Path(path).parts, 'PATH_TRAVERSAL')
    path = Path(os.path.abspath(path))
    need('..' not in Path(path).parts, 'PATH_TRAVERSAL')
    for item in [path,*path.parents]:
        need(not item.is_symlink(), 'DATA_OUTPUT_SYMLINK_REFUSED:'+str(item))
    resolved = path.resolve(strict=exists)
    need(resolved.is_relative_to(base.resolve()) and resolved != base.resolve(), 'OWNED_PATH_REQUIRED')
    return resolved


def read(path, base=EVIDENCE):
    path = safe(path,base)
    before = path.stat()
    need(path.is_file() and 0 < before.st_size <= CAP, 'INPUT_BOUND')
    with path.open('rb') as f:
        data = f.read(CAP+1)
        after = os.fstat(f.fileno())
    need((before.st_dev,before.st_ino,before.st_size,before.st_mtime_ns,before.st_ctime_ns) ==
         (after.st_dev,after.st_ino,after.st_size,after.st_mtime_ns,after.st_ctime_ns), 'READ_RACE')
    need(0 < len(data) <= CAP, 'INPUT_BOUND')
    return data


def put(path, data):
    path = safe(path,exists=False)
    with path.open('xb') as f:
        os.chmod(path,0o600)
        f.write(data)
    return dict(path=str(path.relative_to(ROOT)),bytes=len(data),sha256=sha(data))


def dump(path,value):
    return put(path,(json.dumps(value,indent=2,sort_keys=True,allow_nan=False)+'\n').encode())


def directory(path):
    path = safe(path,exists=False)
    path.mkdir(mode=0o700,parents=False,exist_ok=False)
    return path


def configure():
    """Hash/notice/interpreter/source/data gates precede ALL consumer imports."""
    need(sys.flags.isolated == 1, 'STRICT_ISOLATED_INTERPRETER_REQUIRED')
    expected_python = ROOT/'.hermes/qa-tools/bin/python'
    need(Path(sys.executable).absolute() == expected_python.absolute(), 'EXISTING_QA_PYTHON_REQUIRED')
    need(expected_python.is_file() and expected_python.resolve()==PYTHON_REALPATH and
         sha(expected_python.read_bytes())==PYTHON_SHA,'EXISTING_INTERPRETER_BINARY_PIN')
    seal_data = read(AUTHOR/'beforeafterseals/protected-before.json')
    need(sha(seal_data)==SEAL_SHA, 'PROTECTED_SEAL_PIN')
    seal = json_load(seal_data)
    need(len(seal)==340, 'PROTECTED_SEAL_DENOMINATOR')
    need((seal[HEADER_PATH]['bytes'],seal[HEADER_PATH]['sha256'])==HEADER_TRANSITION[0],
         'HISTORICAL_HEADER_TRANSITION_ORIGIN')
    for rel,fact in seal.items():
        p = ROOT/rel
        need(p.is_file() and not any(q.is_symlink() for q in p.parents), 'PROTECTED_PATH:'+rel)
        if 'linkText' in fact:
            need(p.is_symlink() and str(p.readlink())==fact['linkText'], 'EXACT_SOURCE_ALIAS:'+rel)
            target = p.resolve()
            need(target.is_relative_to(ROOT) and str(target.relative_to(ROOT))==fact['canonicalTarget'], 'SOURCE_ALIAS_SCOPE')
            need(not any(q.is_symlink() for q in [target,*target.parents]), 'CANONICAL_SOURCE_ALIAS')
            need(fact['canonicalTarget'] in seal and seal[fact['canonicalTarget']]['sha256']==fact['sha256'], 'SEPARATE_TARGET_PIN')
        else:
            need(not p.is_symlink(), 'UNPINNED_SOURCE_ALIAS:'+rel)
        data = p.read_bytes()
        expected = HEADER_TRANSITION[1] if rel==HEADER_PATH else (fact['bytes'],fact['sha256'])
        need((len(data),sha(data))==expected, 'PROTECTED_CHANGED:'+rel)
    for rel,expected in RAW_ADDED_PINS.items():
        p = ROOT/rel
        need(rel not in seal and p.is_file() and not any(q.is_symlink() for q in [p,*p.parents]),
             'EXPLICIT_ADDED_RAW_SOURCE_PATH:'+rel)
        data = p.read_bytes()
        need((len(data),sha(data))==expected,'EXPLICIT_ADDED_RAW_SOURCE_PIN:'+rel)
    artifact_data = read(AUTHOR/'beforeafterseals/corpus-before.json')
    need(sha(artifact_data)==CORPUS_SEAL_SHA, 'ACTUAL_EXPORT_SEAL_PIN')
    artifacts = json_load(artifact_data)
    need(len(artifacts)==139, 'ACTUAL_CORPUS_FILE_DENOMINATOR')
    for rel,fact in artifacts.items():
        data = read(ROOT/rel)
        need(len(data)==fact['bytes'] and sha(data)==fact['sha256'], 'ACTUAL_EXPORT_CHANGED:'+rel)
    gate = ROOT/'Tests/Tools/verify-output.py'
    need(sha(gate.read_bytes())==GATE_SHA, 'EXISTING_GATE_PIN')
    lock = runpy.run_path(str(gate),run_name='presentation_existing_toolchain_gate')['check_toolchain']()
    # No patches of helper namespaces/modules. Only the unchanged check above
    # establishes the pinned versions, notices, implementation files and native libs.
    from pypdf import overwrite_configuration
    from PIL import Image
    overwrite_configuration(maximum_declared_stream_length=CAP,
        array_based_stream_maximum_output_length=CAP, array_maximum_element_count=512,
        dictionary_maximum_element_count=128, zlib_maximum_output_length=CAP,
        zlib_maximum_recovery_input_length=CAP, stream_decoding_work_maximum_length=8*CAP,
        stream_parsing_work_maximum_count=16000, stream_filters_maximum_length=4,
        page_tree_maximum_depth=8, page_tree_maximum_entries=128,
        page_tree_maximum_page_entries=512, image_maximum_buffer_size=CAP,
        jbig2dec_binary=None, disable_legacy_handling=True)
    Image.MAX_IMAGE_PIXELS = 600*800
    soft,hard = resource.getrlimit(resource.RLIMIT_FSIZE)
    resource.setrlimit(resource.RLIMIT_FSIZE,(min(hard,16*CAP) if hard != resource.RLIM_INFINITY else 16*CAP,hard))
    return lock


def roles(family):
    key = FAMILIES[family][1]
    result = {'literal-intent':'json','SOURCE-R0':'pdf','SOURCE-R0-observation':'json',
              'partial-or-final-summary':'json',
              'R1-current-envelope-previous-binding-only-R0-control':'json',
              'R2-current-envelope-actual-historical-R1-previous-control':'json'}
    for stage,op in STAGES.items():
        for role,ext in [('CANONICAL','pdf'),('PUBLISHED','pdf'),('receipt','json')]:
            result[f'R{stage}-Q2-{key}-{op}-{role}'] = ext
        for role in ['canonical-observation','published-reopen-observation']:
            result[f'R{stage}-{role}'] = 'json'
        if stage > 1:
            result[f'R{stage}-undo-observation'] = 'json'
    return result


def read_manifest(path):
    path = safe(path)
    need(path==CORPUS/'manifest.json' and sha(read(path))==MANIFEST_SHA,'EXACT_MANIFEST')
    records = json_load(read(path))
    need(isinstance(records,list) and len(records)==6, 'SIX_METHODS_REQUIRED')
    cases,seen,inventory = {},set(),[]
    seals = json_load(read(AUTHOR/'beforeafterseals/corpus-before.json'))
    for record in records:
        need(set(record)=={'testIdentifier','testIdentifierURL','attachments'}, 'METHOD_SCHEMA')
        matches = [f for f,v in FAMILIES.items() if record['testIdentifier']==
                   f'EditingPresentationRoundTripTests/testQ2{v[0]}AddChangeRemoveThreePublishedCopies()']
        need(len(matches)==1 and matches[0] not in cases, 'UNKNOWN_DUPLICATE_METHOD')
        family = matches[0]
        need(record['testIdentifierURL'].endswith(record['testIdentifier'].removesuffix('()')), 'METHOD_URL_BINDING')
        expected = roles(family)
        need(len(expected)==23 and len(record['attachments'])==23, 'PER_METHOD_23_ROLES')
        case = {}
        for att in record['attachments']:
            need(set(att)=={'configurationName','deviceId','deviceName','exportedFileName',
                'isAssociatedWithFailure','suggestedHumanReadableName','timestamp'},'ATTACHMENT_SCHEMA')
            basename = att['exportedFileName']
            need(isinstance(basename,str) and re.fullmatch(r'[0-9A-F-]{36}\.(pdf|json)',basename), 'EXACT_ATTACHMENT_BASENAME')
            need(basename not in seen and att['isAssociatedWithFailure'] is False,'DUPLICATE_FAILURE_ATTACHMENT')
            seen.add(basename)
            name = att['suggestedHumanReadableName']
            prefix = 'T038-presentation-'+family+'-'
            need(name.startswith(prefix), 'ROLE_FAMILY')
            split = name[len(prefix):].split('_0_')
            need(len(split)==2,'EXACT_ROLE_NAME')
            role = split[0]
            need(role in expected and role not in case,'UNKNOWN_DUPLICATE_ROLE')
            need(re.fullmatch(r'[0-9A-F-]{36}\.'+expected[role],split[1]) is not None and
                 basename.endswith('.'+expected[role]),'ROLE_EXTENSION')
            p = CORPUS/basename
            data = read(p)
            fact = seals[str(p.relative_to(ROOT))]
            need(sha(data)==fact['sha256'] and len(data)==fact['bytes'],'ROLE_HASH')
            case[role] = p
            inventory.append(dict(method=record['testIdentifier'],family=family,role=role,
                basename=basename,sha256=sha(data),bytes=len(data),timestamp=att['timestamp']))
        need(set(case)==set(expected),'MISSING_ROLE')
        cases[family] = case
    need(len(cases)==6 and len(seen)==138 and len(inventory)==138,'CORPUS_DENOMINATOR')
    return cases,inventory


def load(path):
    return json_load(read(path))


def value_id(value):
    return value['rawValue']


def stage_role(family,stage,suffix):
    return f'R{stage}-Q2-{FAMILIES[family][1]}-{STAGES[stage]}-{suffix}'


def labels(family,stage):
    return ['','',''] if stage==3 else LABELS[family][stage]


def intent_check(family,case):
    data = load(case['literal-intent'])
    need(data['kind']==family and data['zeroBasedPageOrdinalOrder']==[2,0] and
         data['displayPageOrder']==[3,1] and data['backgroundBounds']==[0,0,300,400] and
         data['sourceBlueRectangles']==[[20,20,40,30],[30,20,40,30],[40,20,40,30]], 'LITERAL_INTENT_PROFILE')
    for stage in (1,2):
        actual,expected = data[f'R{stage}'],STYLE[stage]
        for k,w in [('operation',STAGES[stage]),('perPageLabels',labels(family,stage)),
          ('quantizedRGB',expected['rgb']),('quantizedAlpha',expected['alpha']),
          ('colorRGB',expected['intentRGB']),('opacity',expected['opacity']),
          ('font','Helvetica'),('size',expected['size']),('origin',expected['origin']),
          ('prefix',expected['prefix']),('suffix',expected['suffix']),('start',expected['start']),('padding',4)]:
            need(actual[k]==w,'LITERAL_INTENT:'+k)
        need(actual['template']==('' if family in ('background','bates') else
             ('FIRST {page}' if stage==1 else 'SECOND {page}')),'LITERAL_TEMPLATE')
    need(data['R3']['operation']=='REMOVE' and data['R3']['perPageLabels']==['','',''],'REMOVE_LITERAL')
    return data


def all_tag_strings(value):
    if isinstance(value,dict):
        return [s for v in value.values() for s in all_tag_strings(v)]
    if isinstance(value,list):
        return [s for v in value for s in all_tag_strings(v)]
    return [value] if isinstance(value,str) and value.startswith('org.ldupdf.presentation/') else []


def receipts(family,case):
    """Bind exported bytes, cumulative source, current IDs and reported disk reopen.

    This reads evidence; it never turns receipt phase text into native PASS.
    """
    intent_check(family,case)
    source = read(case['SOURCE-R0'])
    need(len(source)==1927 and sha(source)==SOURCE_SHA,'ACTUAL_ORIGINAL_R0')
    summary = load(case['partial-or-final-summary'])
    need(summary['allQ2Accepted'] is False and summary['publishedPositiveStageCount']==3,
         'SUMMARY_SCOPE_NOT_NATIVE_OUTCOME')
    need(summary['plannedStageCaseIDs']==[f'Q2-{FAMILIES[family][1]}-{STAGES[s]}' for s in STAGES], 'CASE_ID_PLAN')
    need(summary['sourceFinalSHA256']==SOURCE_SHA and summary['sourceReadOnlyModePreserved'] is True,'SOURCE_FINAL')
    old_hash = SOURCE_SHA
    r0 = summary['R0']
    old_rev,session = r0['revisionID'],r0['sessionID']
    page_ids = r0['currentPageIDs']
    need(len(page_ids)==3 and len({value_id(p) for p in page_ids})==3,'PAGE_ID_DENOMINATOR')
    selected = [page_ids[2],page_ids[0]]
    rows,tag,prior = [],None,None
    for stage in STAGES:
        rec = load(case[stage_role(family,stage,'receipt')])
        canonical = read(case[stage_role(family,stage,'CANONICAL')])
        published = read(case[stage_role(family,stage,'PUBLISHED')])
        digest = sha(canonical)
        need(canonical==published and digest==rec['canonicalSHA256']==rec['publicationSHA256']==
             rec['reopenedSHA256']==rec['actualCommitRevision']['contentHash'],'CANONICAL_PUBLICATION_REOPEN_HASH')
        need(len(canonical)==rec['canonicalByteCount']==rec['publicationByteCount']==rec['actualCommitRevision']['byteCount'],'STAGE_SIZE')
        need(rec['baseCanonicalSHA256']==old_hash and rec['originalInputSHA256']==SOURCE_SHA and
             rec['originalInputByteCount']==1927,'CUMULATIVE_SOURCE_BINDING')
        need(rec['caseKey']==family and rec['templateKind']==family and rec['role']==f'R{stage}' and
             rec['stageCaseID']==f'Q2-{FAMILIES[family][1]}-{STAGES[stage]}','STAGE_IDENTITY')
        need(rec['workerDrained'] is True and rec['cleanupUncertain'] is False and rec['signatureWarningPresent'] is False,'DRAIN_CLEANUP')
        need(rec['request']['expectedRevisionID']==old_rev and rec['request']['sessionID']==session and
             rec['actualOptionsBinding']==dict(revisionID=old_rev,sessionID=session),'ACTUAL_CURRENT_BINDING')
        revision = rec['actualCommitRevision']['revisionID']
        need(revision!=old_rev and rec['actualCommitRevision']['parentRevisionID']==old_rev and
             rec['actualCommitRevision']['verificationState']=='verified','ACTUAL_COMMIT')
        need(rec['actualCommitRevision']['pageManifest']['pageIDs']==page_ids and
             rec['delta']['affectedPageIDs']==selected==rec['deltaPageIDsExpectedInDeclaredOrder'] and
             rec['delta']['baseRevisionID']==old_rev and rec['delta']['newRevisionID']==revision,'DECLARED_PAGE_ORDER_DELTA')
        need(rec['expectedPerPageLabels']==labels(family,stage),'RECEIPT_LITERAL_NOT_AUTHORITY')
        this_tag = rec['tag']
        need(re.fullmatch('org.ldupdf.presentation/v1/'+family+'/'+UUID,this_tag) is not None,'TAG_KIND_UUID_SYNTAX')
        if tag is None: tag=this_tag
        need(tag==this_tag and all(t==tag for t in all_tag_strings(rec)),'ALL_STAGE_TAG_REFERENCES')
        element = tag.rsplit('/',1)[1]
        expected_spec = rec['currentRetainedIntent']
        if stage<3:
            need(expected_spec['elementID'].lower()==element and expected_spec['kind']==family and
                 expected_spec['pageIDs']==selected,'SOURCE_INTENT_UUID_BINDING')
            st = STYLE[stage]
            need(expected_spec['opacity']==st['opacity'] and
                 [expected_spec['color'][c] for c in ('red','green','blue')]==st['intentRGB'],'RETAINED_INTENT_COLOR')
            command_spec = rec['request']['command']['content']['command']['setPresentation']['spec']
            need(command_spec==expected_spec,'REQUEST_RETAINED_INTENT_BINDING')
            if family!='background':
                need(expected_spec['value']==('' if family=='bates' else ('FIRST {page}' if stage==1 else 'SECOND {page}')) and
                     expected_spec['position']==dict(x=st['origin'][0],y=st['origin'][1]) and
                     expected_spec['style']['fontName']=='Helvetica' and expected_spec['style']['fontSize']==st['size'],'RETAINED_TEXT_INTENT')
                if family=='bates':
                    need(expected_spec['value']=='','BATES_NO_GENERIC_TEMPLATE')
                    need(expected_spec['batesPrefix']==st['prefix'] and expected_spec['batesSuffix']==st['suffix'] and
                         expected_spec['batesStart']==st['start'] and expected_spec['batesPadding']==4,'BATES_DECLARED_RANGE_INTENT')
        else:
            need(expected_spec is None,'REMOVED_RETAINED_INTENT')
            need(rec['request']['command']['content']['command']['removePresentation']['elementID'].lower()==element,
                 'REMOVE_ACTUAL_ELEMENT_ID')
        if stage==1:
            need(rec['previousRetainedIntent'] is None and rec['options']=={},'ADD_NO_PREVIOUS')
            no = rec['noOverwrite']
            need(no['beforeOwnedInventory']==no['afterOwnedInventory'] and no['actualSourceAndOutputAndSessionUnchanged'] is True and
                 no['codes']==dict(existingDestination='nameCollision',originalSource='nameCollision',sourceSymlinkAlias='nameCollision'),'NO_OVERWRITE_EVIDENCE')
        else:
            previous = rec['options']['previous']
            need(previous['binding']==dict(revisionID=old_rev,sessionID=session) and previous['spec']==prior and
                 rec['previousRetainedIntent']==prior and previous['origin']['appCreated']['tag']['rawValue']==tag,'PREVIOUS_CURRENT_ACTUAL_SOURCE')
            h = rec['history']
            need(h['actualPriorSHA256']==h['undoSHA256']==old_hash and h['actualCommitSHA256']==h['redoSHA256']==digest and
                 h['undoRevision']==old_rev and h['redoRevision']==revision and h['exactActualBytesCompared'] is True and
                 h['automaticRollbackOrReplay'] is False,'HISTORY_ACTUAL_BINDINGS')
            for key in ['commitHandleRefusedAfterUndo','undoHandleRefusedAfterRedo','commitHandleStillRetiredAfterRedo']:
                need(rec[key]=='revisionConflict','RETIRED_HANDLES')
        need(rec['sourceBeforeAfter']==dict(afterSHA256=SOURCE_SHA,beforeSHA256=SOURCE_SHA,unchanged=True),'SOURCE_UNCHANGED')
        need(rec['save']['savedOutputRevision']==revision and rec['save']['role']=='outputWrite' and
             rec['save']['dirty'] is False and rec['save']['leaf']==f'R{stage}-new-copy.pdf','SAVE_CURRENT_REVISION')
        current,reopened = rec['currentContext'],rec['reopenedContext']
        need(current['sessionID']==session and current['revisionID']==revision and current['sourceSHA256']==digest and
             current['currentPageIDs']==page_ids,'CURRENT_CANONICAL_CONTEXT')
        need(reopened['sourceSHA256']==digest and reopened['byteCount']==len(published) and
             reopened['sessionID']==rec['newSessionID'] and reopened['sessionID']!=session and
             reopened['revisionID']==rec['reopenedRevisionID'],'FRESH_ORDINARY_OPEN_CONTEXT')
        for ctx in [current,reopened]:
            need(len(ctx['currentPageIDs'])==3 and len(ctx['tileAdmission'])==3,'REOPEN_THREE_PAGES')
            for i,tile in enumerate(ctx['tileAdmission']):
                need(tile['ordinal']==i and tile['pageID']==ctx['currentPageIDs'][i] and
                     tile['revision']['contentHash']==digest and tile['revision']['revisionID']==ctx['revisionID'] and
                     tile['byteCount']==480000,'TILE_ADMISSION_BINDING_ONLY')
        for suffix in ['canonical-observation','published-reopen-observation']:
            ob = load(case[f'R{stage}-{suffix}'])
            need(ob['sha256']==digest and ob['byteCount']==len(published) and ob['stage']==stage,'OBSERVATION_BINDING')
        rows.append(dict(stage=stage,caseID=rec['stageCaseID'],sha256=digest,bytes=len(published),
                         tag=tag,nativeOutcome='NOT_INFERRED',allQ2Accepted=False))
        old_hash,old_rev,prior = digest,revision,expected_spec
    for stage,name in [(1,'R1-current-envelope-previous-binding-only-R0-control'),
                       (2,'R2-current-envelope-actual-historical-R1-previous-control')]:
        stale = load(case[name])
        need(stale['actualRefusalCode']=='revisionConflict' and stale['countedAsPositiveStage'] is False and
             stale['beforeClient']==stale['afterClient'] and stale['beforeOwnedInventory']==stale['afterOwnedInventory'] and
             stale['canonicalSHA256Before']==stale['canonicalSHA256After']==rows[stage-1]['sha256'] and
             stale['sourceHistorySelectionDisplayBindingsAndFullFilesUnchanged'] is True,'STALE_PREVIOUS_EVIDENCE')
        need(stale['outerExpectedRevision']==stale['request']['expectedRevisionID'] and
             stale['actualOptions']['previous']['binding']['revisionID']!=stale['outerExpectedRevision'],'ISOLATED_OLD_INNER_REVISION')
    return rows,tag


def deref(value):
    from pypdf.generic import IndirectObject
    return value.get_object() if isinstance(value,IndirectObject) else value


def raw(dictionary,key):
    dictionary = deref(dictionary)
    return dictionary.raw_get(key) if hasattr(dictionary,'raw_get') else dictionary[key]


def refkey(value):
    from pypdf.generic import IndirectObject
    need(isinstance(value,IndirectObject),'INDIRECT_REFERENCE_REQUIRED')
    return (value.idnum,value.generation)


def reader(path):
    from pypdf import PdfReader
    data = read(path)
    need(data.startswith(b'%PDF-1.') and data.rstrip().endswith(b'%%EOF'),'PDF_MAGIC_EOF')
    need(len(re.findall(rb'\b\d+\s+\d+\s+obj\b',data))<=128,'OBJECT_BOUND')
    with warnings.catch_warnings():
        warnings.simplefilter('error')
        pdf = PdfReader(io.BytesIO(data),strict=True)
        need(not pdf.is_encrypted and '/Encrypt' not in pdf.trailer,'UNENCRYPTED_PROFILE')
        need(0<int(pdf.trailer['/Size'])<=128 and len(pdf.pages)==3,'THREE_PAGE_XREF_BOUND')
        need(sum(len(v) for v in pdf.xref.values())<=128 and len(pdf.xref_objStm)<=128,'XREF_BOUND')
        for page in pdf.pages:
            content = page.get_contents()
            need(content is not None and len(content.get_data())<=CAP and len(content.operations)<=512,'CONTENT_BOUND')
        return pdf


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


def retained_graph(source,candidate):
    graph = RetainedGraph(source,candidate)
    # Exact non-size trailer keys; /Size is xref allocation, /Root and /Info are
    # traversed separately. Source ID bytes and any other trailer fields stay exact.
    graph.compare({k:v for k,v in source.trailer.items() if k not in ('/Size','/Root','/Info')},
                  {k:v for k,v in candidate.trailer.items() if k not in ('/Size','/Root','/Info')},'trailer')
    graph.compare(raw(source.trailer,'/Info'),raw(candidate.trailer,'/Info'),'Info')
    sr,cr = source.trailer['/Root'],candidate.trailer['/Root']
    graph.compare({k:v for k,v in sr.items() if k!='/Pages'},
                  {k:v for k,v in cr.items() if k!='/Pages'},'catalog')
    graph.compare(raw(sr,'/Pages'),raw(cr,'/Pages'),'pageTree')
    for (_,a,ar),(_,b,_) in zip(graph.left_tree['nodes'],graph.right_tree['nodes']):
        if ar['type']=='/Pages':
            graph.compare({k:v for k,v in a.items() if k not in ('/Parent','/Kids')},
                          {k:v for k,v in b.items() if k not in ('/Parent','/Kids')},ar['path']+'/properties')
            graph.compare(raw(a,'/Kids'),raw(b,'/Kids'),ar['path']+'/Kids')
    # Flattening is only cross-checked against independently established order;
    # its inherited copies never supply retained physical fields or backlinks.
    for pdf,tree in [(source,graph.left_tree),(candidate,graph.right_tree)]:
        need([refkey(p.indirect_reference) for p in pdf.pages]==
             [refkey(r) for r,_ in tree['leaves']],'PAGE_OWNERSHIP_FLATTENED_ORDER_CROSSCHECK')
    for i,((_,a),(_,b)) in enumerate(zip(graph.left_tree['leaves'],graph.right_tree['leaves'])):
        graph.compare({k:v for k,v in a.items() if k not in ('/Parent','/Contents','/Resources')},
                      {k:v for k,v in b.items() if k not in ('/Parent','/Contents','/Resources')},f'page{i}/properties')
        ar,br = a['/Resources'],b['/Resources']
        if i==1:
            graph.compare(raw(a,'/Resources'),raw(b,'/Resources'),'page1/resources')
            graph.compare(raw(a,'/Contents'),raw(b,'/Contents'),'page1/contents')
        else:
            need(set(ar)<=set(br) and set(br)-set(ar)<= {'/Font','/ExtGState','/Properties'},'RESOURCE_CATEGORY_ADDITION')
            for category in sorted(ar):
                av,bv = deref(raw(ar,category)),deref(raw(br,category))
                if category in ('/Font','/ExtGState','/Properties'):
                    need(set(av)<=set(bv),'ORIGINAL_RESOURCE_NAMES')
                    for name in sorted(av):
                        graph.compare(raw(av,name),raw(bv,name),f'page{i}/{category}/{name}')
                else:
                    # XObject EXACT: no new unused names, no raw-loss inference.
                    graph.compare(raw(ar,category),raw(br,category),f'page{i}/{category}')
            validate_added_resources(ar,br)
    return dict(globalMappedReferences=len(graph.forward),nullStreamProjections=graph.projections,
                retainedStreams=graph.streams,pageOwnership=dict(source=graph.left_tree['evidence'],
                candidate=graph.right_tree['evidence'],sourceCandidatePairs=graph.tree_pairs,
                sameForwardTopology=True,flattenedOrderCrosschecked=True),
                numericClaim='parsed numeric values; no lost lexical-token claim')


def validate_added_resources(original,current):
    for category in ('/Font','/ExtGState','/Properties'):
        previous = original.get(category,{})
        for name,item in current.get(category,{}).items():
            if name in previous: continue
            obj = deref(item)
            if category=='/Font':
                need(set(obj)<= {'/Type','/Subtype','/BaseFont','/Encoding'} and
                     obj.get('/Type')=='/Font' and obj.get('/Subtype')=='/Type1' and
                     obj.get('/BaseFont')=='/Helvetica' and obj.get('/Encoding','/WinAnsiEncoding')=='/WinAnsiEncoding','CLOSED_HELVETICA_RESOURCE')
            elif category=='/ExtGState':
                gs_profile(obj)
            else:
                need(set(obj)=={'/Tag'} and re.fullmatch('org.ldupdf.presentation/v1/[^/]+/'+UUID,str(obj['/Tag'])) is not None,'CLOSED_TAG_PROPERTY')


def gs_profile(obj):
    need(set(obj)<= {'/Type','/ca','/CA','/BM'} and obj.get('/Type','/ExtGState')=='/ExtGState' and
         obj.get('/BM','/Normal')=='/Normal' and float(obj.get('/CA',1))==1,'UNSUPPORTED_GS_EFFECT')
    alpha = float(obj.get('/ca',1))
    need(math.isfinite(alpha) and 0<=alpha<=1,'GS_ALPHA_BOUND')
    return alpha


def matrix(a,b):
    return [a[0]*b[0]+a[2]*b[1],a[1]*b[0]+a[3]*b[1],
            a[0]*b[2]+a[2]*b[3],a[1]*b[2]+a[3]*b[3],
            a[0]*b[4]+a[2]*b[5]+a[4],a[1]*b[4]+a[3]*b[5]+a[5]]


def point(m,x,y):
    return [m[0]*x+m[2]*y+m[4],m[1]*x+m[3]*y+m[5]]


def close(a,b):
    return len(a)==len(b) and all(math.isfinite(float(x)) and abs(float(x)-float(y))<=5e-7 for x,y in zip(a,b))


def content_operations(pdf,page):
    from pypdf.generic import ContentStream
    stream = ContentStream(raw(page,'/Contents'),pdf)
    need(len(stream.get_data())<=CAP and len(stream.operations)<=512,'CONTENT_OPERATION_BOUND')
    return stream.operations


def paint_inventory(pdf,page_index):
    """Closed interpreter, preserving FULL order and text advance.

    Unknown operator/effect refuses. Tr=3 is represented for calibrated hidden
    text, then rejected by semantic expectations; it is never silently ignored.
    """
    from pypdf.generic import NameObject,DictionaryObject,ArrayObject,TextStringObject,ByteStringObject
    from reportlab.pdfbase.pdfmetrics import stringWidth
    page = pdf.pages[page_index]
    resources = page['/Resources']
    state = dict(ctm=[1,0,0,1,0,0],tm=[1,0,0,1,0,0],line=[1,0,0,1,0,0],
                 color=[0,0,0],alpha=1,font=None,size=0,mode=0)
    stack,tag,path,draws,marks = [],None,[],[],[]
    text_open = False
    def numbers(args,count):
        need(len(args)==count and all(isinstance(v,(int,float)) and math.isfinite(float(v)) for v in args),'OPERATOR_NUMBERS')
        return list(map(float,args))
    def text_bytes(value):
        need(isinstance(value,(TextStringObject,ByteStringObject)),'TEXT_STRING_TYPE')
        b = value.original_bytes
        need(0<len(b)<=4096 and all(32<=x<=126 for x in b),'ASCII_TEXT_PROFILE')
        return b.decode('ascii')
    for args,op_bytes in content_operations(pdf,page):
        op = op_bytes.decode('ascii')
        if op=='q':
            need(not args,'q_ARITY');stack.append(copy.deepcopy(state))
        elif op=='Q':
            need(not args and stack,'BALANCED_Q');state=stack.pop()
        elif op=='cm': state['ctm']=matrix(state['ctm'],numbers(args,6))
        elif op=='rg':
            state['color']=numbers(args,3);need(all(0<=v<=1 for v in state['color']),'RGB_BOUNDS')
        elif op=='g': state['color']=numbers(args,1)*3
        elif op in ('RG','G'):
            need(numbers(args,3 if op=='RG' else 1)==([0,0,0] if op=='RG' else [0]),'STROKE_DEFAULT_ONLY')
        elif op in ('w','J','j'):
            need(numbers(args,1)==([1] if op=='w' else [0]),'STROKE_DEFAULT_ONLY')
        elif op=='gs':
            need(len(args)==1 and isinstance(args[0],NameObject),'GS_OPERAND')
            obj = resources['/ExtGState'][args[0]]
            # Absent ca retains graphics state; the closed profile normally sets it.
            gs_profile(obj)
            if '/ca' in obj: state['alpha']=float(obj['/ca'])
        elif op=='re':
            need(not path and not text_open,'RECT_PATH_STATE')
            x,y,w,h = numbers(args,4);path=[[x,y],[x+w,y],[x+w,y+h],[x,y+h]]
        elif op=='m':
            need(not path and not text_open,'MOVE_PATH_STATE');path=[numbers(args,2)]
        elif op=='l':
            need(path and not text_open,'LINE_PATH_STATE');path.append(numbers(args,2))
        elif op=='h': need(not args and len(path) in (4,5),'CLOSE_PATH')
        elif op in ('f','f*','F'):
            need(not args and not text_open,'FILL_STATE')
            if len(path)==5 and path[0]==path[-1]: path.pop()
            need(len(path)==4,'RECTANGLE_ONLY')
            p=[point(state['ctm'],*v) for v in path]
            need(p[0][1]==p[1][1] and p[1][0]==p[2][0] and p[2][1]==p[3][1] and p[3][0]==p[0][0],'AXIS_RECT_ONLY')
            draws.append(dict(kind='rect',tag=tag,rect=[*p[0],p[1][0]-p[0][0],p[3][1]-p[0][1]],
                              color=list(state['color']),alpha=state['alpha']))
            path=[]
        elif op=='BT':
            need(not args and not text_open and not path,'BT_STATE');text_open=True
            state['tm']=state['line']=[1,0,0,1,0,0]
        elif op=='ET':
            need(not args and text_open,'ET_STATE');text_open=False
        elif op=='Tf':
            need(text_open and len(args)==2 and isinstance(args[0],NameObject),'TF_STATE')
            size=numbers(args[1:],1)[0];need(0<size<=72,'FONT_SIZE_BOUND')
            font=resources['/Font'][args[0]]
            need(font.get('/Type')=='/Font' and font.get('/Subtype')=='/Type1' and font.get('/BaseFont')=='/Helvetica' and
                 set(font)<= {'/Type','/Subtype','/BaseFont','/Encoding'} and font.get('/Encoding','/WinAnsiEncoding')=='/WinAnsiEncoding','TEXT_FONT_PROFILE')
            state['font'],state['size']='Helvetica',size
        elif op=='Tm':
            need(text_open,'TM_STATE');n=numbers(args,6)
            need(n[:4]==[1,0,0,1],'TEXT_MATRIX_PROFILE');state['tm']=n;state['line']=list(n)
        elif op=='Td':
            need(text_open,'TD_STATE');x,y=numbers(args,2)
            state['line']=matrix(state['line'],[1,0,0,1,x,y]);state['tm']=list(state['line'])
        elif op in ('Tr','Tc','Tw','Ts','Tz','TL'):
            n=numbers(args,1)[0]
            if op=='Tr':
                need(n in (0,3),'TEXT_RENDER_MODE_PROFILE');state['mode']=int(n)
            else: need(n==(100 if op=='Tz' else 0),'TEXT_DEFAULT_ONLY')
        elif op in ('Tj','TJ'):
            need(text_open and state['font']=='Helvetica' and len(args)==1,'TEXT_SHOW_STATE')
            if op=='Tj': text=text_bytes(args[0])
            else:
                need(isinstance(args[0],ArrayObject) and len(args[0])<=128,'TJ_ARRAY')
                parts=[]
                for item in args[0]:
                    if isinstance(item,(TextStringObject,ByteStringObject)):parts.append(text_bytes(item))
                    else:need(isinstance(item,(int,float)) and float(item)==0,'TJ_NONZERO_KERN_REFUSED')
                text=''.join(parts);need(text,'EMPTY_TEXT_SHOW')
            width=stringWidth(text,'Helvetica',state['size'])
            origin=point(state['ctm'],*state['tm'][4:6])
            advance=point(state['ctm'],state['tm'][4]+width,state['tm'][5])
            draws.append(dict(kind='text',tag=tag,text=text,font=state['font'],size=state['size'],
                origin=origin,end=advance,color=list(state['color']),alpha=state['alpha'],mode=state['mode']))
            state['tm']=matrix(state['tm'],[1,0,0,1,width,0])
        elif op=='BDC':
            need(tag is None and not text_open and len(args)==2 and args[0]=='/LDUPdfPresentation','BDC_SCOPE')
            prop=resources['/Properties'][args[1]] if isinstance(args[1],NameObject) else args[1]
            need(isinstance(prop,DictionaryObject) and set(prop)=={'/Tag'},'TAG_PROPERTY_DICT')
            tag=str(prop['/Tag']);marks.append(tag)
        elif op=='EMC':
            need(not args and tag is not None and not text_open,'EMC_SCOPE');tag=None
        else:
            raise Refused('UNSUPPORTED_CONTENT_OPERATOR:'+op)
        need(len(stack)<=32 and len(path)<=5 and len(draws)<=16 and len(marks)<=8,'PAINT_STATE_BOUND')
    need(not stack and tag is None and not path and not text_open,'CONTENT_BALANCE')
    return dict(draws=draws,marks=marks)


def check_tags(inventories,family,stage,tag):
    for i,inv in enumerate(inventories):
        expected = [tag] if i in (0,2) and stage<3 else []
        need(inv['marks']==expected,'EXACT_MARKED_CONTENT_COUNT_AND_SOURCE_UUID')
        need(all(d['tag'] is None or d['tag']==tag for d in inv['draws']),'PAINT_SOURCE_TAG_KIND_UUID')
    return dict(perPageMarkCounts=[len(x['marks']) for x in inventories],tag=tag)


def check_paint(inventories,family,stage,tag):
    from reportlab.pdfbase.pdfmetrics import stringWidth
    for i,inv in enumerate(inventories):
        blue=dict(kind='rect',tag=None,rect=[20+10*i,20,40,30],color=[0,0,1],alpha=1)
        expected=[blue]
        if i in (0,2) and stage<3:
            st=STYLE[stage]
            if family=='background':
                target=dict(kind='rect',tag=tag,rect=[0,0,300,400],color=[v/255 for v in st['rgb']],alpha=st['alpha']/255)
                expected=[target,blue] # Intended background BEHIND original; never learn order from candidate.
            else:
                text=labels(family,stage)[i]
                target=dict(kind='text',tag=tag,text=text,font='Helvetica',size=st['size'],origin=st['origin'],
                    end=[st['origin'][0]+stringWidth(text,'Helvetica',st['size']),st['origin'][1]],
                    color=[v/255 for v in st['rgb']],alpha=st['alpha']/255,mode=0)
                expected=[blue,target]
        got=inv['draws']
        need(len(got)==len(expected),'EXACT_ORDERED_DRAW_COUNT')
        for a,b in zip(got,expected):
            need(set(a)==set(b),'DRAW_SEMANTIC_SHAPE')
            for key,w in b.items():
                actual=a[key]
                if isinstance(w,list): need(close(actual,w),'ORDERED_DRAW:'+key)
                elif isinstance(w,(int,float)):need(close([actual],[w]),'ORDERED_DRAW:'+key)
                else: need(actual==w,'ORDERED_DRAW:'+key)
    return dict(fullOrderedDraws=[x['draws'] for x in inventories],profile='closed-ASCII-Helvetica; background before retained blue')


def writer_clone(pdf):
    from pypdf import PdfWriter
    return PdfWriter(clone_from=pdf)


def write_pdf(writer,path):
    out=io.BytesIO();writer.write(out);data=out.getvalue()
    need(0<len(data)<=CAP,'QA_SERIALIZATION_BOUND')
    return put(path,data)


def reference(source_path,family,stage,path):
    """R0 clone + OWN literal ReportLab operators. No candidate is an input."""
    from reportlab.pdfgen.canvas import Canvas
    from pypdf import PdfReader
    original=reader(source_path)
    writer=writer_clone(original)
    if stage<3:
        st=STYLE[stage]
        for i in (0,2):
            buffer=io.BytesIO()
            canvas=Canvas(buffer,pagesize=(300,400),bottomup=1,invariant=1,pageCompression=0)
            canvas.setFillColorRGB(*(v/255 for v in st['rgb']))
            canvas.setFillAlpha(st['alpha']/255)
            if family=='background': canvas.rect(0,0,300,400,stroke=0,fill=1)
            else:
                canvas.setFont('Helvetica',st['size'])
                canvas.drawString(*st['origin'],labels(family,stage)[i])
            canvas.showPage();canvas.save()
            overlay=PdfReader(io.BytesIO(buffer.getvalue()),strict=True).pages[0]
            writer.pages[i].merge_page(overlay,over=(family!='background'))
    fact=write_pdf(writer,path)
    return fact


def child_limits():
    resource.setrlimit(resource.RLIMIT_CPU,(30,30))
    resource.setrlimit(resource.RLIMIT_FSIZE,(16*CAP,16*CAP))
    resource.setrlimit(resource.RLIMIT_NOFILE,(128,128))
    # RLIMIT_AS is not portable on macOS; finite pinned pages/stream/RGB/output
    # limits apply before and after consumption instead of a fictitious AS gate.


def tool(name,args,lock,work):
    executable=next(x['path'] for x in lock['executables'] if x['name']==name)
    env=dict(PATH='/usr/bin:/bin',LC_ALL='C',LANG='C',TMPDIR=str(work))
    with tempfile.TemporaryFile(dir=work) as out,tempfile.TemporaryFile(dir=work) as err:
        result=subprocess.run([executable,*args],cwd=work,env=env,stdin=subprocess.DEVNULL,
            stdout=out,stderr=err,timeout=40,check=False,preexec_fn=child_limits)
        need(result.returncode==0 and out.tell()<=CAP and err.tell()<=CAP,'CONSUMER_PROCESS:'+name)
        err.seek(0);diagnostic=err.read(CAP+1)
        need(not diagnostic,'CONSUMER_DIAGNOSTIC:'+name+':'+diagnostic[:200].decode('utf8','replace'))
        out.seek(0);return out.read(CAP+1)


def render(path,work,label,lock):
    from PIL import Image
    rasters={}
    for dpi in (72,144):
        prefix=work/f'{label}-{dpi}'
        tool('pdftoppm',['-f','1','-l','3','-r',str(dpi),'-aa','yes','-aaVector','yes','-png',str(path),str(prefix)],lock,work)
        expected={prefix.name+f'-{i}.png' for i in (1,2,3)}
        actual={p.name for p in work.glob(prefix.name+'-*.png')}
        need(expected==actual,'SIX_VIEW_RENDER_DENOMINATOR')
        for p in (1,2,3):
            image_path=work/(prefix.name+f'-{p}.png')
            os.chmod(safe(image_path),0o600)
            image_bytes=read(image_path)
            with Image.open(io.BytesIO(image_bytes)) as image:
                need(image.format=='PNG' and image.mode=='RGB' and image.size==(300*dpi//72,400*dpi//72),'EXACT_FULL_RGB_PROFILE')
                pixels=image.tobytes()
                need(len(pixels)==image.width*image.height*3,'RGB_LENGTH')
                rasters[f'{dpi}-page{p}']=dict(rgb=pixels,width=image.width,height=image.height,
                    rgbSHA256=sha(pixels),pngSHA256=sha(image_bytes),png=str(image_path.relative_to(ROOT)))
    need(set(rasters)==set(VIEWS),'SIX_VIEWS')
    return rasters


def public_raster(raster):
    return {k:v for k,v in raster.items() if k!='rgb'}


def compare_rgb(expected,actual,work,label):
    from PIL import Image
    rows=[]
    for view in VIEWS:
        a,b=expected[view],actual[view]
        need((a['width'],a['height'])==(b['width'],b['height']),'RGB_DIMENSION_BINDING')
        diff=bytes(abs(x-y) for x,y in zip(a['rgb'],b['rgb']))
        image=io.BytesIO()
        Image.frombytes('RGB',(a['width'],a['height']),diff).save(image,format='PNG')
        fact=put(work/f'{label}-{view}-absolute-difference.png',image.getvalue())
        count=sum(x!=0 for x in diff)
        rows.append(dict(view=view,status='PASS' if count==0 else 'FAIL',differingChannels=count,
            maxDifference=max(diff),expected=public_raster(a),actual=public_raster(b),difference=fact))
    return rows


def extraction(pdf,path,work,lock,consumer):
    if consumer=='pypdfText':
        texts=[page.extract_text(extraction_mode='plain') for page in pdf.pages]
    else:
        output=tool('pdftotext',['-f','1','-l','3','-enc','UTF-8','-eol','unix',str(path),'-'],lock,work)
        need(len(output)<=CAP,'EXTRACTION_BOUND')
        parts=output.decode('utf8','strict').split('\f')
        need(len(parts)==4 and parts[-1].strip()=='' ,'POPLER_PHYSICAL_PAGE_DENOMINATOR')
        texts=parts[:3]
    need(len(texts)==3 and sum(len(t) for t in texts)<=16384,'TEXT_OUTPUT_BOUND')
    normalized=[t.strip(' \r\n\t\f') for t in texts]
    return dict(perPageText=normalized,perPageCounts=[dict(FIRST=t.count('FIRST'),SECOND=t.count('SECOND'),
        DOC=t.count('DOC-'),REV=t.count('REV-')) for t in normalized],consumer=consumer)


def unrun_predicates(reason='not executed'):
    return {p:dict(status='UNRUN',reason=reason) for p in PREDICATES}


def attempt(function):
    try:
        return dict(status='PASS',evidence=function())
    except Refused as exc:
        return dict(status='FAIL',kind='predicateRefusal',reason=str(exc))
    except Exception as exc:
        return dict(status='FAIL',kind='infrastructureOrConstructor',reason=type(exc).__name__+': '+str(exc)[:500])


def analyze(source_path,path,family,stage,tag,expected,work,lock):
    row=dict(status='UNRUN',parse=dict(status='UNRUN'),predicates=unrun_predicates(),
             perConsumerView=[dict(view=v,status='UNRUN') for v in VIEWS])
    try:
        source,pdf=reader(source_path),reader(path)
        row['parse']=dict(status='PASS',bytes=len(read(path)),sha256=sha(read(path)))
    except Exception as exc:
        row['parse']=dict(status='FAIL',reason=type(exc).__name__+': '+str(exc)[:500])
        row['status']='FAIL'
        return row,None
    row['predicates']['retainedGraph']=attempt(lambda:retained_graph(source,pdf))
    if row['predicates']['retainedGraph']['status']=='PASS':
        row['predicates']['retainedGraph']['evidence']['sourceArtifact'] = dict(
            path=str(source_path.relative_to(ROOT)),sha256=sha(read(source_path)),
            scope='ACTUAL_ORIGINAL_R0' if sha(read(source_path))==SOURCE_SHA else 'TEST_SOURCE_VARIANT',
            nativeInputQualification='NOT_INFERRED_FROM_GRAPH_CHECK')
    inventories_result=attempt(lambda:[paint_inventory(pdf,i) for i in range(3)])
    if inventories_result['status']=='PASS':
        inv=inventories_result['evidence']
        row['predicates']['paint']=attempt(lambda:check_paint(inv,family,stage,tag))
        row['predicates']['tags']=attempt(lambda:check_tags(inv,family,stage,tag))
    else:
        row['predicates']['paint']=inventories_result
        row['predicates']['tags']=dict(status='UNRUN',reason='ordered content interpreter failed')
    for consumer in ['pypdfText','popplerText']:
        result=attempt(lambda c=consumer:extraction(pdf,path,work,lock,c))
        if result['status']=='PASS':
            result['expectedPerPageText']=labels(family,stage)
            result['status']='PASS' if result['evidence']['perPageText']==labels(family,stage) else 'FAIL'
            if result['status']=='FAIL':result.update(kind='predicateRefusal',reason='EXACT_PER_PAGE_EXTRACTED_TEXT')
        row['predicates'][consumer]=result
    actual_result=attempt(lambda:render(path,work,'actual',lock))
    rasters=None
    if actual_result['status']=='PASS':
        rasters=actual_result['evidence']
        comparison=attempt(lambda:compare_rgb(expected,rasters,work,'expected-vs-actual'))
        if comparison['status']=='PASS':
            row['perConsumerView']=comparison['evidence']
            comparison['status']='PASS' if all(v['status']=='PASS' for v in row['perConsumerView']) else 'FAIL'
            if comparison['status']=='FAIL':comparison.update(kind='predicateRefusal',reason='FULL_RGB_ZERO_TOLERANCE')
        row['predicates']['wholeRGB']=comparison
    else:row['predicates']['wholeRGB']=actual_result
    row['status']='PASS' if row['parse']['status']=='PASS' and all(v['status']=='PASS' for v in row['predicates'].values()) else 'FAIL'
    return row,rasters


def stream_object(pdf,index):
    from pypdf.generic import StreamObject
    stream=deref(raw(pdf.pages[index],'/Contents'))
    need(isinstance(stream,StreamObject),'MUTANT_SINGLE_CONTENT_STREAM')
    return stream


def original_form(pdf,page=0,name='/Unused'):
    return pdf.pages[page]['/Resources']['/XObject'][name]


def set_operations(writer,index,operations):
    from pypdf.generic import ContentStream,NameObject
    content=ContentStream(raw(writer.pages[index],'/Contents'),writer)
    content.operations=operations
    writer.pages[index][NameObject('/Contents')]=writer._add_object(content)


def named_obj(value):
    from pypdf.generic import NameObject
    return NameObject(value)


def dictionary(values):
    from pypdf.generic import DictionaryObject,NameObject
    return DictionaryObject({NameObject(k):v for k,v in values.items()})


def real_params(predictor=1):
    from pypdf.generic import NumberObject
    return dictionary({'/Predictor':NumberObject(predictor)})


def snippet(writer,index,text,mode=0,white=False,tag=None):
    """QA-only extra old text, explicit new Helvetica binding, no candidate golden."""
    from pypdf.generic import DecodedStreamObject,NameObject,DictionaryObject
    fonts=writer.pages[index]['/Resources']['/Font']
    fonts[NameObject('/QAHelvetica')]=writer._add_object(dictionary({
        '/Type':NameObject('/Font'),'/Subtype':NameObject('/Type1'),'/BaseFont':NameObject('/Helvetica'),
        '/Encoding':NameObject('/WinAnsiEncoding')}))
    escaped=text.replace('\\','\\\\').replace('(','\\(').replace(')','\\)')
    start=f'/LDUPdfPresentation << /Tag ({tag}) >> BDC\n' if tag else ''
    end='\nEMC' if tag else ''
    payload=(start+f'q {1 if white else 0} g BT /QAHelvetica 12 Tf 1 0 0 1 45 150 Tm {mode} Tr ({escaped}) Tj ET Q'+end+'\n').encode('ascii')
    stream=DecodedStreamObject();stream.set_data(payload)
    from pypdf.generic import ContentStream
    extra=ContentStream(stream,writer)
    set_operations(writer,index,list(content_operations(writer,writer.pages[index]))+list(extra.operations))


def modify_tag_operations(writer,index,kind,tag):
    from pypdf.generic import TextStringObject
    ops=list(content_operations(writer,writer.pages[index]))
    changed=0;result=[]
    for args,op in ops:
        if op==b'BDC':
            need(changed==0,'SINGLE_MUTANT_TAG_SELECTOR');changed+=1
            if kind=='missing-tag':continue
            prop=copy.deepcopy(args[1])
            need(not isinstance(prop,str),'MUTANT_INLINE_TAG_PROFILE')
            if kind=='wrong-tag-UUID':
                old=tag.rsplit('/',1)[1];replacement=('0' if old[0]!='0' else '1')+old[1:]
                prop[named_obj('/Tag')]=TextStringObject(tag.rsplit('/',1)[0]+'/'+replacement)
            else:prop[named_obj('/Tag')]=TextStringObject(tag.replace('/watermark/','/header/'))
            args=[args[0],prop]
        if op==b'EMC' and kind=='missing-tag':continue
        result.append((args,op))
    need(changed==1,'TAG_MUTANT_EXACT_SELECTOR')
    set_operations(writer,index,result)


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


def new_control_mutation(writer,kind):
    """Fixed mutations AFTER cloning, never add_page's automatic Parent rewrite."""
    from pypdf.generic import DictionaryObject,NameObject
    tree = page_ownership(writer)
    leaf_ref,leaf = tree['leaves'][0]
    before = control_snapshot(writer)
    if kind.startswith('leaf-'):
        parent_ref = raw(leaf,'/Parent')
        facts = dict(leaf=list(refkey(leaf_ref)),legitimateParent=list(refkey(parent_ref)))
        if kind=='leaf-missing-Parent':del leaf['/Parent']
        elif kind=='leaf-wrong-Parent-reference':
            wrong = tree['leaves'][1][0]
            leaf[NameObject('/Parent')] = wrong
            facts['intendedParent'] = list(refkey(wrong))
        elif kind=='leaf-value-equal-orphan-Parent':
            parent = deref(parent_ref)
            orphan = DictionaryObject({k:raw(parent,k) for k in parent})
            orphan_ref = writer._add_object(orphan)
            leaf[NameObject('/Parent')] = orphan_ref
            facts['intendedParent'] = list(refkey(orphan_ref))
        else:raise Refused('UNKNOWN_OWNERSHIP_CONTROL')
    else:
        obj = original_form(writer)
        decoded,stored = obj.get_data(),obj._data
        need(obj.get('/Filter')=='/FlateDecode','RECOMPRESSION_FLATE_SELECTOR')
        need(decoded==b'q 0 1 0 rg 0 0 1 1 re f Q\n','RECOMPRESSION_ORIGINAL_DECODED_SELECTOR')
        encoded = zlib.compress(decoded,9)
        need(encoded!=stored,'RECOMPRESSION_STORED_MUST_DIFFER')
        # Mutate the ONE shared Form object, not an alias binding. Discard only
        # its library decode cache; reparse must independently decode new bytes.
        obj._data = encoded
        obj.decoded_self = None
        facts = dict(form=list(refkey(obj.indirect_reference)),beforeStoredSHA256=sha(stored),
                     afterStoredSHA256=sha(encoded),decodedSHA256=sha(decoded),decodedBytes=len(decoded))
    expected = control_snapshot(writer)
    # Snapshot delta is asserted before write AND again from reparsed physical
    # objects. No changes to page content, tags, metadata, IDs or alias bindings.
    projected = copy.deepcopy(expected)
    if kind.startswith('leaf-'):
        projected['objects'][leaf_ref.idnum-1]['/Parent'] = before['objects'][leaf_ref.idnum-1]['/Parent']
        if kind=='leaf-value-equal-orphan-Parent':
            need(len(expected['objects'])==len(before['objects'])+1,'ORPHAN_SINGLE_ADDED_OBJECT')
            projected['objects'].pop()
    else:
        target = facts['form'][0]-1
        projected['objects'][target]['storedSHA256'] = before['objects'][target]['storedSHA256']
        projected['objects'][target]['storedBytes'] = before['objects'][target]['storedBytes']
    need(projected==before,'NEW_CONTROL_ONLY_INTENDED_PHYSICAL_DELTA')
    return dict(expected=expected,facts=facts,
                decoded=decoded if not kind.startswith('leaf-') else None)


def verify_new_control(pdf,kind,construction):
    from pypdf.generic import IndirectObject
    expected,facts = construction['expected'],construction['facts']
    measured = control_snapshot(pdf,len(expected['objects']))
    need(measured==expected,'SERIALIZED_CONTROL_EXACT_PHYSICAL_DELTA_NOT_REPAIRED')
    tree = page_ownership(pdf,check_parents=False)
    _,leaf = tree['leaves'][0]
    if kind=='leaf-missing-Parent':
        need('/Parent' not in leaf,'SERIALIZED_MISSING_PARENT_NOT_REPAIRED')
    elif kind.startswith('leaf-'):
        parent_ref = raw(leaf,'/Parent')
        need(isinstance(parent_ref,IndirectObject) and parent_ref.pdf is pdf and
             list(refkey(parent_ref))==facts['intendedParent'] and
             list(refkey(parent_ref))!=facts['legitimateParent'],'SERIALIZED_WRONG_PARENT_NOT_REPAIRED')
        if kind=='leaf-value-equal-orphan-Parent':
            legit = deref(IndirectObject(facts['legitimateParent'][0],facts['legitimateParent'][1],pdf))
            orphan = deref(parent_ref)
            need(dict(orphan)==dict(legit) and orphan.get('/Type')=='/Pages' and
                 refkey(parent_ref) not in {refkey(r) for r,_,_ in tree['nodes']},
                 'SERIALIZED_VALUE_EQUAL_ORPHAN_OWN_KIDS')
            facts['valueEqualButForwardUnreachable'] = True
    else:
        obj = original_form(pdf)
        need(sha(obj._data)==facts['afterStoredSHA256']!=facts['beforeStoredSHA256'] and
             obj.get_data()==construction['decoded'] and
             sha(obj.get_data())==facts['decodedSHA256'] and len(obj.get_data())==facts['decodedBytes'],
             'SERIALIZED_RECOMPRESSION_STORED_DIFFERENT_DECODED_IDENTICAL')
        aliases = [raw(page['/Resources']['/XObject'],name)
                   for _,page in tree['leaves'] for name in ('/Unused','/Alias')]
        need(all(r.pdf is pdf and list(refkey(r))==facts['form'] for r in aliases),
             'SERIALIZED_RECOMPRESSION_ALL_SIX_SHARED_BINDINGS')
        facts['allSixBindingsSameSharedForm'] = True
        facts['decodedByteArraysExactlyEqual'] = True
        facts['allNonLengthFieldsAndOtherPhysicalObjectsUnchanged'] = True
    return dict(**facts,exactSerializedPhysicalSnapshot=True,
                forwardTree=tree['evidence'],derivedLength='writer emits actual stored byte length; parser removes Length')


def mutate(writer,kind,family,stage,tag):
    """Modify actual saved QA clone only. All selectors require exact counts."""
    from pypdf.generic import (NameObject,TextStringObject,ByteStringObject,FloatObject,
        NumberObject,ArrayObject,NullObject,DecodedStreamObject,ContentStream)
    page=writer.pages[0]
    if kind in ('selected-glyph','bates-range-order','bates-prefix','bates-start','physical-page-off-one'):
        replacements={
            'selected-glyph':{0:('FIRST {page}','FIRXT {page}')},
            'bates-range-order':{0:('DOC-0008-X','DOC-0007-X'),2:('DOC-0007-X','DOC-0008-X')},
            'bates-prefix':{0:('REV-0018-Y','BAD-0018-Y')},
            'bates-start':{0:('REV-0018-Y','REV-0019-Y')},
            'physical-page-off-one':{0:('SECOND 1','SECOND 2')},
        }[kind]
        for index,(old,new) in replacements.items():
            ops=list(content_operations(writer,writer.pages[index]));changed=0
            for args,op in ops:
                if op==b'TJ':
                    for n,item in enumerate(args[0]):
                        if isinstance(item,TextStringObject) and str(item)==old:
                            args[0][n]=TextStringObject(new);changed+=1
                if op==b'Tj' and str(args[0])==old:args[0]=TextStringObject(new);changed+=1
            need(changed==1,'GLYPH_MUTANT_EXACT_SELECTOR');set_operations(writer,index,ops)
    elif kind.startswith('old-FIRST-'):
        snippet(writer,0,'FIRST {page}',mode=3 if kind.endswith('invisible') else 0,white=kind.endswith('white'))
    elif kind=='restored-removed-target':snippet(writer,0,'SECOND {page}',tag=tag)
    elif kind in ('wrong-placement','wrong-size','wrong-RGB'):
        ops=list(content_operations(writer,page));inside=False;changed=0
        for args,op in ops:
            if op==b'BDC':inside=True
            if op==b'EMC':inside=False
            if inside and kind=='wrong-placement' and op==b'Tm':args[4]=FloatObject(46);changed+=1
            if inside and kind=='wrong-size' and op==b'Tf':args[1]=NumberObject(13);changed+=1
            if inside and kind=='wrong-RGB' and op==b'rg':args[0]=FloatObject(.1);changed+=1
        need(changed==1,'STYLE_MUTANT_EXACT_SELECTOR');set_operations(writer,0,ops)
    elif kind in ('wrong-alpha','background-alpha'):
        states=page['/Resources']['/ExtGState'];changed=0
        for obj in states.values():
            obj=deref(obj)
            if '/ca' in obj and abs(float(obj['/ca'])-128/255)<5e-7:
                obj[NameObject('/ca')]=FloatObject(.25);changed+=1
        need(changed==1,'ALPHA_MUTANT_EXACT_SELECTOR')
    elif kind=='background-over-blue':
        ops=list(content_operations(writer,page))
        begins=[i for i,(_,op) in enumerate(ops) if op==b'BDC'];ends=[i for i,(_,op) in enumerate(ops) if op==b'EMC']
        need(len(begins)==len(ends)==1,'BACKGROUND_BLOCK_SELECTOR')
        start,end=begins[0],ends[0]+1
        block=ops[start:end]
        # Move the entire marked block immediately before final outer Q, after
        # retained original paint. This changes order, not style or payload.
        remaining=ops[:start]+ops[end:]
        need(remaining[-1][1]==b'Q','BACKGROUND_OUTER_Q')
        set_operations(writer,0,remaining[:-1]+block+remaining[-1:])
    elif kind in ('missing-tag','wrong-tag-UUID','wrong-tag-kind'):
        modify_tag_operations(writer,0,kind,tag)
    elif kind=='unselected-tag':
        ops=list(content_operations(writer,writer.pages[1]))
        prop=dictionary({'/Tag':TextStringObject(tag)})
        set_operations(writer,1,[([NameObject('/LDUPdfPresentation'),prop],b'BDC')]+ops+[([],b'EMC')])
    elif kind=='unselected-blue-paint':
        ops=list(content_operations(writer,writer.pages[1]));changed=0
        for args,op in ops:
            if op==b'rg':args[:]=[NumberObject(1),NumberObject(0),NumberObject(0)];changed+=1
        need(changed==1,'UNSELECTED_BLUE_SELECTOR');set_operations(writer,1,ops)
    elif kind=='unselected-encoded-comment':
        stream=stream_object(writer,1)
        need('/Filter' not in stream,'UNSELECTED_UNFILTERED_SOURCE_PROFILE')
        stream.set_data(stream.get_data()+b'% QA pixel-invisible encoded change\n')
    elif kind in ('keywords-delimiters','title-present-empty','title-absent'):
        info=writer.trailer['/Info'] if hasattr(writer,'trailer') else deref(writer._info)
        if kind=='keywords-delimiters':info[NameObject('/Keywords')]=TextStringObject('one; two')
        elif kind=='title-present-empty':info[NameObject('/Title')]=TextStringObject('')
        else:del info['/Title']
    elif kind=='catalog-private':writer._root_object['/T038Private'][NameObject('/Canary')]=TextStringObject('changed')
    elif kind.startswith('unused-form-'):
        obj=original_form(writer)
        if kind=='unused-form-encoded':
            data=obj.get_data();need(data==b'q 0 1 0 rg 0 0 1 1 re f Q\n','ORIGINAL_UNUSED_PAYLOAD_SELECTOR')
            obj._data=zlib.compress(data.replace(b'0 1 0 rg',b'1 0 0 rg'))
        elif kind=='unused-form-Filter':obj[NameObject('/Filter')]=ArrayObject([NameObject('/FlateDecode')])
        elif kind=='unused-form-real-DecodeParms':obj[NameObject('/DecodeParms')]=real_params(1)
        elif kind=='unused-form-private':obj[NameObject('/T038Private')]=TextStringObject('lost-encoded-unused')
        else:raise Refused('UNKNOWN_FORM_MUTATION')
    elif kind in ('lost-Unused-name','lost-Keep-name'):
        category,name=('/XObject','/Unused') if kind=='lost-Unused-name' else ('/Font','/Keep')
        del writer.pages[2]['/Resources'][category][name]
    elif kind in ('form-cross-root-alias-clone','font-cross-root-alias-clone'):
        category,names=('/XObject',['/Unused','/Alias']) if kind.startswith('form') else ('/Font',['/Keep','/KeepAlias'])
        original=writer.pages[2]['/Resources'][category][names[0]]
        clone=copy.copy(original)
        # A new indirect object, same value, both local aliases retained, global
        # page1/page2 vs page3 identity broken. No foreign document import.
        if hasattr(clone,'indirect_reference'):clone.indirect_reference=None
        new=writer._add_object(clone)
        for name in names:writer.pages[2]['/Resources'][category][NameObject(name)]=new
    elif kind in ('wrong-MediaBox','wrong-CropBox'):
        key='/MediaBox' if kind=='wrong-MediaBox' else '/CropBox'
        page[NameObject(key)]=ArrayObject([NumberObject(v) for v in [0,0,299,400]])
    elif kind=='wrong-Rotate':page[NameObject('/Rotate')]=NumberObject(90)
    elif kind=='trailer-ID':
        need(writer._ID is not None and len(writer._ID)==2,'TRAILER_ID_SELECTOR')
        writer._ID[0]=ByteStringObject(b'bad-ID01')
    elif kind=='added-unused-XObject':
        page['/Resources']['/XObject'][NameObject('/Unexpected')]=raw(page['/Resources']['/XObject'],'/Unused')
    elif kind=='foreign-page-reference':
        # Current-document page2 ref placed where catalog retained value was a
        # string. No clone of a foreign /Page or accidental second page tree.
        writer._root_object['/T038Private'][NameObject('/Canary')]=writer.pages[1].indirect_reference
    elif kind=='source-real-params-removed':del original_form(writer)['/DecodeParms']
    elif kind=='source-real-params-modified':
        params=real_params(1)
        params[NameObject('/Columns')]=NumberObject(2) # Predictor=1: no decode effect.
        original_form(writer)[NameObject('/DecodeParms')]=params
    elif kind=='source-absent-params-added-null':original_form(writer)[NameObject('/DecodeParms')]=NullObject()
    elif kind=='source-private-null-removed':del original_form(writer)['/T038QAPrivateNull']
    else:raise Refused('UNKNOWN_FIXED_MUTATION:'+kind)


def variant_pair(source_path,actual_path,kind,work):
    """Construct BOTH QA source and normal counterpart; parse normal first.

    Only source-* rows use these variants. They are not native SDK raw controls.
    """
    from pypdf.generic import NameObject,NullObject
    source_writer=writer_clone(reader(source_path))
    normal_writer=writer_clone(reader(actual_path))
    a,b=original_form(source_writer),original_form(normal_writer)
    if kind.startswith('source-real-params-'):
        a[NameObject('/DecodeParms')]=real_params(1)
        b[NameObject('/DecodeParms')]=real_params(1)
    elif kind=='source-absent-params-added-null':
        if '/DecodeParms' in a:del a['/DecodeParms']
        if '/DecodeParms' in b:del b['/DecodeParms']
    elif kind=='source-private-null-removed':
        a[NameObject('/T038QAPrivateNull')]=NullObject()
        b[NameObject('/T038QAPrivateNull')]=NullObject()
    else:raise Refused('UNKNOWN_SOURCE_VARIANT')
    source_file=work/'QA-SOURCE-VARIANT.pdf'
    normal_file=work/'paired-normal.pdf'
    write_pdf(source_writer,source_file);write_pdf(normal_writer,normal_file)
    # Full constructors are required; errors cannot count as loss detection.
    reader(source_file);reader(normal_file)
    return source_file,normal_file


def planned_negative(row):
    name,family,stage,predicate,invisible=row
    return dict(name=name,family=family,stage=stage,intendedPredicate=predicate,
        requiresMeasuredRGBIdentity=invisible,
        scope='TEST_SOURCE_VARIANT' if name.startswith('source-') else 'ACTUAL_SAVED_PDF_QA_MUTATION',
        status='UNRUN',construction=dict(status='UNRUN'),
        normal=planned_analysis(),mutant=planned_analysis(),
        extractionCoverage={c:dict(status='UNRUN',detected=False) for c in ['pypdfText','popplerText']},
        pairRGBViews=[dict(view=v,status='UNRUN') for v in VIEWS])


def planned_analysis():
    return dict(status='UNRUN',parse=dict(status='UNRUN'),predicates=unrun_predicates(),
        perConsumerView=[dict(view=v,status='UNRUN') for v in VIEWS])


def run_negative(plan,case,tag,reference_rasters,work,lock,result):
    name,family,stage,predicate,invisible=plan
    source=case['SOURCE-R0']
    actual=case[stage_role(family,stage,'PUBLISHED')]
    try:
        if name.startswith('source-'):
            source,normal=variant_pair(source,actual,name,work)
            result['sourceVariant']=dict(sourceSHA256=sha(read(source)),normalSHA256=sha(read(normal)),
                claim='QA source variant only; no native SDK RAW injection or changed actual input')
        else:
            normal=work/'paired-normal.pdf'
            write_pdf(writer_clone(reader(actual)),normal)
        result['normalArtifact']=dict(path=str(normal.relative_to(ROOT)),sha256=sha(read(normal)))
        normal_dir=directory(work/'normal-analysis')
        normal_analysis,normal_rasters=analyze(source,normal,family,stage,tag,reference_rasters,normal_dir,lock)
        result['normal']=normal_analysis
        if normal_analysis.get('status')!='PASS':
            result.update(status='FAIL',reason='SERIALIZED_NORMAL_MUST_PASS_BEFORE_NEGATIVE')
            return
        mutant_writer=writer_clone(reader(normal))
        new_construction = new_control_mutation(mutant_writer,name) if name in NEW_GRAPH_REASONS else None
        if new_construction is None:mutate(mutant_writer,name,family,stage,tag)
        mutant=work/'mutant.pdf';write_pdf(mutant_writer,mutant)
        need(read(mutant)!=read(normal),'MUTATION_MUST_CHANGE_SERIALIZED_BYTES')
        # Constructor success is a separate gate before the intended predicate.
        parsed_mutant = reader(mutant)
        construction_evidence = dict(status='PASS',normalAndMutantParsed=True,serializedBytesDiffer=True)
        if new_construction is not None:
            construction_evidence['intendedMutation'] = verify_new_control(parsed_mutant,name,new_construction)
        result['construction'] = construction_evidence
        result['mutantArtifact']=dict(path=str(mutant.relative_to(ROOT)),sha256=sha(read(mutant)))
        mutant_dir=directory(work/'mutant-analysis')
        mutant_analysis,mutant_rasters=analyze(source,mutant,family,stage,tag,reference_rasters,mutant_dir,lock)
        result['mutant']=mutant_analysis
        target=mutant_analysis['predicates'][predicate]
        detected=(mutant_analysis['parse']['status']=='PASS' and target['status']=='FAIL' and
                  target.get('kind')=='predicateRefusal')
        if name in NEW_GRAPH_REASONS:
            result['requiredGraphReasonPrefix'] = NEW_GRAPH_REASONS[name]
            detected = detected and target.get('reason','').startswith(NEW_GRAPH_REASONS[name])
        identity=False
        if normal_rasters is not None and mutant_rasters is not None:
            result['pairRGBViews']=compare_rgb(normal_rasters,mutant_rasters,work,'normal-vs-mutant')
            identity=all(x['status']=='PASS' for x in result['pairRGBViews'])
        for consumer in ['pypdfText','popplerText']:
            n=normal_analysis['predicates'][consumer]
            m=mutant_analysis['predicates'][consumer]
            result['extractionCoverage'][consumer]=dict(status='PASS' if m['status'] in ('PASS','FAIL') and
                m.get('kind')!='infrastructureOrConstructor' else 'UNRUN',
                detected=n['status']=='PASS' and m['status']=='FAIL' and m.get('kind')=='predicateRefusal',
                normal=n,mutant=m)
        # Full-RGB-sensitive paint mutations must ALSO fail the independent
        # reference comparison. White/invisible/metadata mutations instead prove
        # their claimed pixel invisibility by comparing all six normal views.
        rgb_required=(predicate=='paint' and not invisible)
        rgb_detection=mutant_analysis['predicates']['wholeRGB']['status']=='FAIL' and \
            mutant_analysis['predicates']['wholeRGB'].get('kind')=='predicateRefusal'
        passed=detected and (not invisible or identity) and (not rgb_required or rgb_detection)
        result.update(status='PASS' if passed else 'FAIL',intendedPredicateDetected=detected,
            measuredRGBIdentical=identity,requiresReferenceRGBDetection=rgb_required,
            referenceRGBDetected=rgb_detection,
            reason='PAIRED_NORMAL_PLUS_INTENDED_PREDICATE' if passed else 'NEGATIVE_CALIBRATION_FAILED')
    except Exception as exc:
        # Never turn unsupported selector, constructor/parse/render error into
        # PASS. Partial PDFs/diffs and normal/mutant diagnostics remain on disk.
        result.update(status='FAIL',reason='CONSTRUCTION_OR_INFRASTRUCTURE:'+type(exc).__name__+': '+str(exc)[:600])
        if result['construction']['status']=='UNRUN':
            result['construction']=dict(status='FAIL',reason=result['reason'])


def terminal_counts(rows,key='status'):
    counts={s:sum(x.get(key,'UNRUN')==s for x in rows) for s in ['PASS','FAIL','UNRUN']}
    need(sum(counts.values())==len(rows),'TERMINAL_STATUS_DENOMINATOR')
    return dict(planned=len(rows),**counts)


def initial_report():
    return dict(schemaVersion=1,sourceAuthorshipStatus='AUTHORED_UNRUN_UNTIL_PARENT_EXECUTION',
        nativeOutcome='NOT_INFERRED',allQ2Accepted=False,workerRawXobjectSpecificCases='UNRUN',
        limits=LIMITS,setup=dict(status='UNRUN'),inventory=[],
        positives=[dict(**p,status='UNRUN',binding=dict(status='UNRUN'),analysis=dict(
            parse=dict(status='UNRUN'),predicates=unrun_predicates(),
            perConsumerView=[dict(view=v,status='UNRUN') for v in VIEWS])) for p in POSITIVE_PLAN],
        negatives=[planned_negative(n) for n in NEGATIVE_PLAN],
        nullRuleActualNormal=dict(status='UNRUN',scope='ACTUAL_ORIGINAL_AND_SAVED_FULL_GRAPH'),
        expectedDenominators=dict(methods=6,rolesPerMethod=23,attachments=138,manifestFiles=1,
            corpusFiles=139,positiveStages=18,positiveRGBViews=108,referenceRGBViews=108,
            negativeRows=len(NEGATIVE_PLAN)))


def finish_counts(report):
    report['positiveTerminalCount']=terminal_counts(report['positives'])
    report['negativeTerminalCount']=terminal_counts(report['negatives'])
    views=[v for p in report['positives'] for v in p['analysis']['perConsumerView']]
    report['positiveConsumerViewTerminalCount']=terminal_counts(views)
    reference_views=[v for p in report['positives'] for v in p.get('referenceViews',
        [dict(view=v,status='UNRUN') for v in VIEWS])]
    report['referenceConsumerViewTerminalCount']=terminal_counts(reference_views)
    report['negativeNormalViewTerminalCount']=terminal_counts([
        v for n in report['negatives'] for v in n['normal']['perConsumerView']])
    report['negativeMutantViewTerminalCount']=terminal_counts([
        v for n in report['negatives'] for v in n['mutant']['perConsumerView']])
    report['negativePairViewTerminalCount']=terminal_counts([
        v for n in report['negatives'] for v in n['pairRGBViews']])
    report['perExtractorCoverage']={consumer:dict(
        plannedPositiveCases=18,
        positiveTerminalCount=terminal_counts([p['analysis']['predicates'][consumer] for p in report['positives']]),
        plannedNegativeRows=len(NEGATIVE_PLAN),
        negativeMeasurementTerminalCount=terminal_counts([n['extractionCoverage'][consumer] for n in report['negatives']]),
        measuredDetectedRows=[n['name'] for n in report['negatives'] if n['extractionCoverage'][consumer]['detected']],
        measuredDetectedCount=sum(n['extractionCoverage'][consumer]['detected'] for n in report['negatives']),
        visibilityCalibrationRows=[n['name'] for n in report['negatives'] if n['name'] in
            ['old-FIRST-visible','old-FIRST-white','old-FIRST-invisible','selected-glyph','restored-removed-target'] and
            n['extractionCoverage'][consumer]['detected']]) for consumer in ['pypdfText','popplerText']}
    report['dualExtractorDetectedRows']=[n['name'] for n in report['negatives'] if all(
        n['extractionCoverage'][c]['detected'] for c in ['pypdfText','popplerText'])]
    report['status']='PASS' if report['setup']['status']=='PASS' and all(p['status']=='PASS' for p in report['positives']) and \
        all(n['status']=='PASS' for n in report['negatives']) and report['nullRuleActualNormal']['status']=='PASS' else 'FAIL'


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',required=True,type=Path)
    parser.add_argument('--output',required=True,type=Path)
    args=parser.parse_args()
    os.umask(0o077)
    # All planned rows exist before setup/consumer imports. If output selection
    # itself refuses, emit this complete UNRUN report on stdout and create none.
    report=initial_report()
    output=None
    try:
        need('..' not in args.output.parts and '..' not in args.manifest.parts,'EXPLICIT_TRAVERSAL_REFUSED')
        need(args.output.absolute().parent==EVIDENCE,'DIRECT_T038_OUTPUT_REQUIRED')
        need(args.output.name.startswith('presentation-forensics-'),'NEW_PRESENTATION_OUTPUT_NAMESPACE')
        output=directory(args.output)
        dump(output/'planned-cases.json',report)
        # Complete stdlib manifest role/hash checks and plan prior to any consumers.
        cases,inventory=read_manifest(args.manifest)
        report['inventory']=inventory
        lock=configure()
        report['setup']=dict(status='PASS',manifestSHA256=MANIFEST_SHA,protectedSealSHA256=SEAL_SHA,
            actualCorpusSealSHA256=CORPUS_SEAL_SHA,isolated=sys.flags.isolated,
            sourcePinTransition=dict(scope='POST_R1_DEBUG_RAW_QUALIFICATION_ONLY',
                headerPath=HEADER_PATH,historical=HEADER_TRANSITION[0],current=HEADER_TRANSITION[1],
                addedFiles=RAW_ADDED_PINS,otherHistoricalPathsRequiredUnchanged=339,
                saved18CorpusProvenance='historical Native244; not regenerated by this checker or Native247'),
            python=sys.version,consumerVersions={d['name']:d['version'] for d in lock['pythonDistributions']})
        bindings,tags,cache={},{},{}
        # Source-only expected construction for ALL eighteen cases happens
        # before any saved candidate PDF is parsed by a consumer.
        for p in report['positives']:
            family,stage=p['family'],p['stage']
            work=directory(output/p['caseID'])
            p['work']=str(work.relative_to(ROOT))
            try:
                intent_check(family,cases[family])
                reference_path=work/'reference-from-ORIGINAL-and-LITERAL.pdf'
                p['reference']=reference(cases[family]['SOURCE-R0'],family,stage,reference_path)
                reference_rasters=render(reference_path,work,'reference',lock)
                p['referenceViews']=[dict(view=v,status='PASS',**public_raster(reference_rasters[v])) for v in VIEWS]
                cache[(family,stage)]=reference_rasters
            except Exception as exc:
                p.update(status='FAIL',reason='REFERENCE:'+type(exc).__name__+': '+str(exc)[:600])
        for family,case in cases.items():
            binding=attempt(lambda f=family,c=case:receipts(f,c))
            bindings[family]=binding
            if binding['status']=='PASS':tags[family]=binding['evidence'][1]
        for p in report['positives']:
            family,stage=p['family'],p['stage']
            p['binding']=bindings[family]
            if (family,stage) not in cache or bindings[family]['status']!='PASS':
                p['status']='FAIL'
                p.setdefault('reason','SOURCE_RECEIPT_OR_REFERENCE_FAILED')
                continue
            work=ROOT/p['work']
            analysis_dir=directory(work/'published-analysis')
            analysis,_=analyze(cases[family]['SOURCE-R0'],cases[family][stage_role(family,stage,'PUBLISHED')],
                family,stage,tags[family],cache[(family,stage)],analysis_dir,lock)
            p['analysis']=analysis;p['status']=analysis['status']
            dump(work/'case-result.json',p)
        # Explicit measured source-null omission calibration against ACTUAL full
        # saved candidate. No broad normalization is inferred from PDF semantics.
        wm=next(p for p in report['positives'] if p['family']=='watermark' and p['stage']==2)
        graph=wm['analysis']['predicates']['retainedGraph']
        if graph['status']=='PASS':
            projections=graph['evidence']['nullStreamProjections']
            report['nullRuleActualNormal']=dict(status='PASS' if len(projections)==2 else 'FAIL',
                scope='ACTUAL_ORIGINAL_AND_SAVED_FULL_GRAPH',projections=projections,
                required='encoded equality first; original Form and unselected page2 source-null omitted only')
        else:report['nullRuleActualNormal']=dict(status='UNRUN',reason='actual full normal graph did not pass')
        for plan,result in zip(NEGATIVE_PLAN,report['negatives']):
            name,family,stage,_,_=plan
            if family not in tags or (family,stage) not in cache:
                result['reason']='SOURCE_BINDING_OR_REFERENCE_FAILED'
                continue
            work=directory(output/('negative-'+name))
            run_negative(plan,cases[family],tags[family],cache[(family,stage)],work,lock,result)
            dump(work/'control-result.json',result)
    except Exception as exc:
        report['setup']=dict(status='FAIL',reason=type(exc).__name__+': '+str(exc)[:800])
    finish_counts(report)
    if output is not None:
        # Re-seal original corpus after consumers; no candidate adoption or repair.
        after=attempt(lambda:{rel:dict(sha256=sha(read(ROOT/rel)),bytes=len(read(ROOT/rel)))
            for rel in json_load(read(AUTHOR/'beforeafterseals/corpus-before.json'))})
        report['runtimeCorpusAfter']=after
        baseline=attempt(lambda:json_load(read(AUTHOR/'beforeafterseals/corpus-before.json')))
        if after['status']!='PASS' or baseline['status']!='PASS' or after.get('evidence')!=baseline.get('evidence'):
            report['status']='FAIL'
        dump(output/'report.json',report)
    if output is None:
        print(json.dumps(report,indent=2,sort_keys=True,allow_nan=False))
    print(json.dumps(dict(status=report['status'],output=str(output) if output else None,
        positiveTerminalCount=report['positiveTerminalCount'],negativeTerminalCount=report['negativeTerminalCount'],
        positiveConsumerViewTerminalCount=report['positiveConsumerViewTerminalCount'],
        allQ2Accepted=False,nativeOutcome='NOT_INFERRED',setup=report['setup']),indent=2))
    return 0 if report['status']=='PASS' else 1


if __name__=='__main__':
    raise SystemExit(main())
