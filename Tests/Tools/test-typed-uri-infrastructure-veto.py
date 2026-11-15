#!/usr/bin/env python3
"""Parent-run T038 consumer-infrastructure regression; SOURCE ONLY / UNRUN.

Gate unit replay with real subprocess faults, not newly executed full mutated-PDF
pairs. Unit initialization loads independent helper copies after check_toolchain;
it does NOT call verifier.setup() or claim full CLI source qualification. All
full-profile 9/117 qualification belongs to the subsequent canonical CLI run.
"""
from __future__ import annotations
import argparse
import copy
import hashlib
import json
import logging
import os
from pathlib import Path
import re
import runpy
import stat
import subprocess
import sys
import tempfile
from types import ModuleType, SimpleNamespace

sys.dont_write_bytecode = True
ROOT = Path('/Volumes/WDBlack4TB/Code/LDUPdf')
CANONICAL = ROOT/'Tests/Tools/verify-typed-uri-roundtrip.py'
E = ROOT/'Documentation/Evidence/T038'
ARCHIVE = E/'typed-uri-forensics-r1'
ARCHIVE_SHA = '3b20fc32f66b07698b9f8ae701bab99f474b56900b029d740d3a39f2a121a816'
GATE_SHA = '2e81171357df060d34887e879e62997dde760755b4e1b89cd59f6b4bb2338476'
LOCK_SHA = 'fe8bfed642f14dd14f29c6e8b68cbd000a49a0ed17de7493f929d186c2909566'
PYTHON_SHA = '29f3d76003dfe31a58c6e8af63bc40d9fcb3ddcba4234f6d4107fd4f45dfcce8'
CAP = 2*1024*1024
PAIR_ID = 'owned-ui-no-info--add--ID-presence'
SWAP_ID = 'owned-ui-no-info--add--page-order'


def require(ok, reason):
    if not ok: raise RuntimeError(reason)


def sha(data): return hashlib.sha256(data).hexdigest()


def read(path, cap=CAP):
    p=Path(path).absolute()
    require('..' not in p.parts and p.is_relative_to(ROOT), 'INPUT_SCOPE')
    require(not any(q.is_symlink() for q in [p,*p.parents]), 'INPUT_NO_SYMLINK')
    with os.fdopen(os.open(p,os.O_RDONLY|os.O_NOFOLLOW),'rb') as f:
        a=os.fstat(f.fileno()); require(stat.S_ISREG(a.st_mode) and 0<a.st_size<=cap,'INPUT_CAP')
        data=f.read(cap+1); b=os.fstat(f.fileno())
    stamp=lambda s:(s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns)
    require(stamp(a)==stamp(b) and len(data)==a.st_size,'INPUT_CHANGED')
    return data


def toolchain_first():
    # Standard library only above this point. Never substitute a binary or lock.
    require(sys.flags.isolated==1 and Path(sys.executable).absolute()==ROOT/'.hermes/qa-tools/bin/python','PINNED_I_PYTHON')
    executable=ROOT/'.hermes/qa-tools/bin/python'
    require(executable.resolve()==Path('/Volumes/WDBlack4TB/opt/miniconda3/bin/python3.13'),'INTERPRETER_PATH')
    require(sha(executable.read_bytes())==PYTHON_SHA,'INTERPRETER_SHA')
    gate=ROOT/'Tests/Tools/verify-output.py'
    require(sha(read(gate))==GATE_SHA and sha(read(ROOT/'Tests/Tools/toolchain-lock.json'))==LOCK_SHA,'GATE_AND_LOCK_PINS')
    return runpy.run_path(str(gate),run_name='typed_uri_infra_p2_toolchain_only')['check_toolchain']()


def load_verifier(path):
    data=read(path)
    qa=ModuleType('typed_uri_infra_p2_isolated_candidate')
    # The staged pathname is retained only as compile traceback provenance.
    # The module's canonical __file__ preserves ROOT, E and helper path bindings.
    qa.__file__=str(CANONICAL)
    exec(compile(data,str(path),'exec'),qa.__dict__)
    require(qa.ROOT==ROOT and qa.E==E and qa.__file__==str(CANONICAL),'CANONICAL_MODULE_ROOT')
    require(callable(getattr(qa,'consumer_call',None)) and callable(getattr(qa,'pair_qualifies',None)),'STAGED_TEST_SEAMS_REQUIRED')
    return qa,sha(data)


def unit_initialize(qa):
    # Unit initialization ONLY: no qa.setup(), no old UI-hash bypass in setup,
    # no helper globals, source, locks or pins patched. These are NEW copies.
    for rel,digest in qa.PINS.items():
        require(sha(read(ROOT/rel))==digest,'UNIT_INPUT_PIN:'+rel)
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
    qa.H=SimpleNamespace(**runpy.run_path(str(ROOT/'Tests/Tools/verify-text-font-profile-roundtrip.py'),run_name='typed_uri_pure_primitives'))
    qa.L=SimpleNamespace(**runpy.run_path(str(ROOT/'Tests/Tools/verify-link-attachment-roundtrip.py'),run_name='typed_uri_pure_clone'))


def archive_input(qa):
    data=read(ARCHIVE/'report.json',8*CAP)
    require(sha(data)==ARCHIVE_SHA,'ARCHIVED_ACTUAL_REPORT_SHA')
    report=json.loads(data)
    require(report['status']=='PASS' and report['counts']==dict(
        positiveStages=dict(PASS=9,FAIL=0,UNRUN=0,SKIP=0),
        pairedNegatives=dict(PASS=117,FAIL=0,UNRUN=0,SKIP=0)),'ARCHIVED_9_117_ACTUAL_COUNTS')
    require(len(qa.STAGES)==9 and len(qa.PLAN)==117 and len(qa.PREDICATES)==20,'UNCHANGED_PLAN_DENOMINATORS')
    planned=json.loads(read(ARCHIVE/'planned-inventory.json'))
    require(planned['controls']==qa.PLAN and planned['predicates']==qa.PREDICATES and
        planned['stages']==json.loads(json.dumps(qa.STAGES)),'EXACT_ARCHIVED_PLAN_ROWS')
    for group in [report['positiveStages'],*[ [r['normal'],r['mutant']] for r in report['pairedNegatives'] ]]:
        for row in group: require(set(row['checks'])==set(qa.PREDICATES),'ALL_20_CHECKS_PRESENT')
    require(all(r['normalStatus']=='PASS' and r['normal']['status']=='PASS' and
        all(c['status']=='PASS' for c in r['normal']['checks'].values()) and
        r['propertyChanged'] and r['propertyBefore']!=r['propertyAfter'] and
        qa.pair_qualifies(r['mutant'],r['expectedPredicate'],r['measuredRGBRelationPassed'])
        for r in report['pairedNegatives']),'ALL_117_HEALTHY_ARCHIVED_GATE_REPLAYS')
    pair=next(r for r in report['pairedNegatives'] if r['id']==PAIR_ID)
    require(pair['expectedPredicate']=='TrailerIDs' and pair['kind']=='ID-presence' and
        pair['mutant']['checks']['TrailerIDs']['kind']=='predicateRefusal' and
        pair['mutant']['checks']['popplerText']['status']=='PASS' and
        pair['mutant']['checks']['wholeRGB']['status']=='PASS' and
        len(pair['normalToMutantRGB'])==4 and all(x['equal'] for x in pair['normalToMutantRGB']) and
        pair['expectedChangedPages']==[] and pair['measuredRGBRelationPassed'],'ARCHIVED_PHYSICAL_ID_PAIR')
    work=ARCHIVE/('negative-'+PAIR_ID)
    require(sha(read(work/'normal.pdf'))==pair['normalSHA256'] and
        sha(read(work/'mutant.pdf'))==pair['mutantSHA256'],'ARCHIVED_PAIR_PDF_BYTES')
    return report,pair


def healthy_text(qa,files,work,lock):
    rows=[]
    c=next(c for c in qa.CASES if c['key']=='owned-ui-no-info')
    source=qa.original(files[c['key']],c)
    entries=[('owned-ui-no-info--SOURCE',files[c['key']]['SOURCE.pdf'],source,None)]
    for s in qa.STAGES:
        path=files[s['case']][s['command'][0]+'-ACTUAL-PUBLISHED.pdf']
        entries.append((s['id'],path,None,s['publishedSHA256']))
    for name,path,pdf,expected_sha in entries:
        data=read(path)
        if expected_sha: require(sha(data)==expected_sha,'LITERAL_PUBLICATION_SHA')
        if pdf is None: pdf=qa.reader(path)
        checks={k:qa.attempt(lambda k=k:qa.text(pdf,path,work,lock,k)) for k in ('pypdfText','popplerText')}
        require(all(x['status']=='PASS' and x['value']['counts']==[1,1] and
            x['value']['fullExpected']==['links page','internal destination'] for x in checks.values()),'LIVE_HEALTHY_TEXT')
        rows.append(dict(id=name,inputSHA256=sha(data),checks=checks))
    return dict(status='PASS',scope='actual source plus nine publications; text-only calibration',rows=rows)


def observe_process(args,lock,work):
    # Separate raw observation of the SAME pinned executable and arguments;
    # qa.H.tool itself remains unmodified and performs its own real invocation.
    matches=[x['path'] for x in lock['executables'] if x['name']=='pdftotext']
    require(len(matches)==1,'ONE_PINNED_PDFTOTEXT')
    with tempfile.TemporaryFile(dir=work) as out,tempfile.TemporaryFile(dir=work) as err:
        proc=subprocess.run([matches[0],*args],cwd=work,stdin=subprocess.DEVNULL,stdout=out,stderr=err,
            timeout=35,check=False,env=dict(PATH='/usr/bin:/bin',LC_ALL='C',LANG='C',TMPDIR=str(work)))
        require(out.tell()<=CAP and err.tell()<=CAP,'OBSERVATION_OUTPUT_CAP')
        out.seek(0); stdout=out.read(CAP+1); err.seek(0); stderr=err.read(CAP+1)
    return dict(returncode=proc.returncode,stdoutBytes=len(stdout),stderrBytes=len(stderr),
        stdoutSHA256=sha(stdout),stderrSHA256=sha(stderr),stderr=stderr.decode('utf8','replace'))


def fault_calibration(qa,work,lock):
    missing=qa.pathcheck(work/'owned-NONEXISTENT.pdf',E,exists=False)
    require(not missing.exists(),'OWNED_INPUT_MUST_NOT_EXIST')
    exit_args=['-f','1','-l','2','-enc','UTF-8','-eol','unix',str(missing),'-']
    result={}
    for name,args,expected in [('nonzeroExit',exit_args,'CONSUMER_EXIT_OR_OUTPUT_CAP:pdftotext'),
                               ('stderrDiagnostic',['-v'],'CONSUMER_DIAGNOSTIC:pdftotext')]:
        observed=observe_process(args,lock,work)
        require(observed['stderrBytes']>0 and (observed['returncode']!=0 if name=='nonzeroExit'
            else observed['returncode']==0),'REAL_FAULT_PROCESS_OBSERVATION:'+name)
        try: qa.H.tool('pdftotext',args,lock,work)
        except qa.H.Refused as exc:
            require(str(exc)==expected,'EXACT_QUALIFIED_HELPER_REFUSAL')
            raw=dict(type=type(exc).__name__,reason=str(exc))
        else: raise RuntimeError('REAL_HELPER_DID_NOT_REFUSE:'+name)
        if name=='nonzeroExit':
            check=qa.attempt(lambda:qa.text(None,missing,work,lock,'popplerText'))
        else:
            check=qa.attempt(lambda:qa.consumer_call(lambda:qa.H.tool('pdftotext',args,lock,work)))
        require(check['status']=='FAIL' and expected in check['reason'],'ACTUAL_CONSUMER_FAILURE_REACHED_ATTEMPT')
        result[name]=dict(observation=observed,rawQualifiedHelperRefusal=raw,attempt=check,
            exercised='text/popplerText' if name=='nonzeroExit' else 'consumer_call/qualified H.tool')
    return dict(status='PASS',scope='actual bounded subprocess calibration, no full pair execution',faults=result)


def semantic_control(qa,report,work,lock):
    archived=next(r for r in report['pairedNegatives'] if r['id']==SWAP_ID)
    path=ARCHIVE/('negative-'+SWAP_ID)/'mutant.pdf'
    require(sha(read(path))==archived['mutantSHA256'],'REAL_ARCHIVED_PAGE_SWAP_SHA')
    pdf=qa.reader(path)
    checks={k:qa.attempt(lambda k=k:qa.text(pdf,path,work,lock,k)) for k in ('pypdfText','popplerText')}
    require(all(c==dict(status='FAIL',kind='predicateRefusal',reason='EXACT_FULL_TEXT_PER_PAGE')
        for c in checks.values()),'REAL_TEXT_COMPARISON_REMAINS_SEMANTIC')
    return dict(status='PASS',scope='actual archived page-order PDF through unchanged text comparator',
        archivedPairID=SWAP_ID,inputSHA256=sha(read(path)),checks=checks)


def replay(qa,pair,check):
    changed=copy.deepcopy(pair)
    changed['mutant']['checks']['popplerText']=copy.deepcopy(check)
    restored=copy.deepcopy(changed)
    restored['mutant']['checks']['popplerText']=copy.deepcopy(pair['mutant']['checks']['popplerText'])
    require(restored==pair and changed['normal']==pair['normal'],'ONLY_MUTANT_POPPLER_CHECK_REPLACED')
    gate=qa.pair_qualifies(changed['mutant'],changed['expectedPredicate'],changed['measuredRGBRelationPassed'])
    return dict(scope='gate unit replay with real subprocess fault, not newly executed full mutated-PDF pair',
        archivedPairID=pair['id'],normalSHA256=pair['normalSHA256'],mutantSHA256=pair['mutantSHA256'],
        archivedNormalStatus=pair['normalStatus'],propertyBefore=pair['propertyBefore'],propertyAfter=pair['propertyAfter'],
        propertyChanged=pair['propertyChanged'],namedRefusal=pair['namedRefusal'],
        normalToMutantRGB=pair['normalToMutantRGB'],allOtherArchivedFieldsIdentical=True,
        replacementPopplerTextCheck=check,gateQualified=gate)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verifier',type=Path,default=CANONICAL)
    parser.add_argument('--output',type=Path,required=True)
    args=parser.parse_args(); os.umask(0o077)
    lock=toolchain_first()  # MUST precede candidate/helper/third-party loading.
    qa,verifier_sha=load_verifier(args.verifier)
    unit_initialize(qa)
    output=qa.pathcheck(args.output,E,exists=False)
    require(output.parent==E and re.fullmatch(r'typed-uri-infra-p2-source-unit-[A-Za-z0-9-]+',output.name), 'NEW_OWNED_UNIT_OUTPUT')
    require(not output.exists(),'NO_OVERWRITE_UNIT_OUTPUT'); output.mkdir(mode=0o700)
    report,pair=archive_input(qa)
    files,_=qa.manifest(qa.CORPUS/'manifest.json')
    original_report_sha=sha(json.dumps(report,sort_keys=True).encode())
    jobs={}
    for name,fn in [('healthy',lambda work:healthy_text(qa,files,work,lock)),
                    ('faults',lambda work:fault_calibration(qa,work,lock)),
                    ('semantic',lambda work:semantic_control(qa,report,work,lock))]:
        work=output/name; work.mkdir(mode=0o700)
        jobs[name]=qa.H.bounded(lambda work=work,fn=fn:fn(work),work)
        require(jobs[name]['status']=='PASS','CALIBRATION_FAILED:'+name+':'+str(jobs[name])[:900])
    archived_by_id={row['id']:row for row in report['positiveStages']}
    for row in jobs['healthy']['rows']:
        archived=(archived_by_id['owned-ui-no-info--add']['sourceText'] if row['id']=='owned-ui-no-info--SOURCE'
            else {k:archived_by_id[row['id']]['checks'][k]['value'] for k in ('pypdfText','popplerText')})
        require(all(row['checks'][k]==dict(status='PASS',value=archived[k]) for k in archived),
            'LIVE_HEALTHY_TEXT_EXACT_ARCHIVED_VALUES')
    replays={name:replay(qa,pair,row['attempt']) for name,row in jobs['faults']['faults'].items()}
    require(sha(json.dumps(report,sort_keys=True).encode())==original_report_sha,'ALL_ARCHIVED_POSITIVE_AND_OTHER_CHECKS_IDENTICAL')
    assertions=[dict(name='healthy archived ID-presence gate qualifies',passed=bool(
        qa.pair_qualifies(pair['mutant'],pair['expectedPredicate'],pair['measuredRGBRelationPassed'])))]
    for name,row in replays.items():
        assertions.append(dict(name=name+' real consumer failure vetoes SAME pair gate',passed=not row['gateQualified']))
        assertions.append(dict(name=name+' consumer exception classified infrastructure',
            passed=row['replacementPopplerTextCheck'].get('kind')=='infrastructure'))
    result=dict(status='PASS' if all(a['passed'] for a in assertions) else 'FAIL',
        calibrationStatus='PASS',scope='gate unit replay with real subprocess fault, not newly executed full mutated-PDF pair',
        initialization='UNIT_ONLY: pinned toolchain gate + new H/L helper copies; qa.setup/full CLI qualification NOT executed',
        verifier=str(args.verifier.absolute().relative_to(ROOT)),verifierSHA256=verifier_sha,
        moduleFile=qa.__file__,archiveSHA256=ARCHIVE_SHA,healthy=jobs['healthy'],faults=jobs['faults'],
        semanticControl=jobs['semantic'],gateReplays=replays,assertions=assertions,
        archived117HealthyGateReplays=True,archivedPositiveOtherChecksIdentical=True,
        core9CountsAdded=0,fullPairsExecuted=0,allQ2Accepted=False,taskAcceptance=False,releaseAcceptance=False,
        nativeOutcome='NOT_INFERRED',T038='UNCHECKED',T039='FORBIDDEN')
    qa.H.output_inventory(output,32,4*CAP)
    qa.dump(output/'report.json',result)
    qa.H.output_inventory(output,32,4*CAP)
    print(json.dumps(dict(status=result['status'],calibrationStatus=result['calibrationStatus'],
        failedAssertions=[a['name'] for a in assertions if not a['passed']],report=str((output/'report.json').relative_to(ROOT)))))
    return 0 if result['status']=='PASS' else 1


if __name__=='__main__':
    try: raise SystemExit(main())
    except Exception as exc:
        print(json.dumps(dict(status='FAIL',calibrationStatus='FAILED_OR_INCOMPLETE',
            gate='unit prerequisites/infrastructure; NEVER interpret this as the expected baseline RED',
            error=type(exc).__name__+':'+str(exc)[:1000])),file=sys.stderr)
        raise SystemExit(2)
