"""Verify the exact managed AVIF transition and preserve original native build provenance."""
import argparse
import base64
import copy
from functools import lru_cache
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import zipfile

PREFIX='packaging/codec/avif-icc-5.1.0'
IMPLEMENTATION='5b9b1e43ce7dfcea34f4d92dc5cd95f5950fd035'
BEFORE='446f711c3ba5f67a908a6a41083b16b4ab1bdfa9'
ORIGINAL_BUILD='a6e43db7e8df4ffb66405deae65042b72c4b8026'
CHANGED=sorted(['src/OpenCvSharp/ImgCodecs/Cv2.Preflight.Avif.cs','src/OpenCvSharp/ImgCodecs/Cv2.Preflight.cs',
                'tests/OpenCvSharp.Tests/ImgCodecs/AvifPrimaryItemPreflightTests.cs','tests/OpenCvSharp.Tests/ImgCodecs/AvifIccPreflightTests.cs'])
SCOPES=['Directory.Build.props','src/OpenCvSharp','tests/OpenCvSharp.Tests']
OWN=['scripts/Test-AvifIcc51Evidence.py','scripts/Test-AvifIcc51Evidence.ps1','packaging/codec/avif-icc-5.1.0-evidence.schema.json']
LIMITS=dict.fromkeys(['nativeBinariesRebuilt','historicalBuildReexecuted','nativeAvifValidated','iccContentsValidated',
                     'completeMetadataValidated','finalReleaseSbomApproved','publicationAllowed'],False)

def require(value,message):
    if not value:raise ValueError(message)
def sha(raw):return hashlib.sha256(raw).hexdigest()
def row(raw,path):return dict(path=path,bytes=len(raw),sha256=sha(raw))
def canonical(raw):return (raw.decode('utf-8-sig').replace('\r\n','\n').replace('\r','\n').rstrip()+'\n').encode()
def git(repo,*args):return subprocess.check_output(['git','-C',str(repo),*args])
@lru_cache(maxsize=8)
def git_archive(repo,commit,scopes):
    raw=git(repo,'archive','--format=zip',commit,'--',*scopes)
    with zipfile.ZipFile(io.BytesIO(raw)) as z:return {n:z.read(n) for n in z.namelist() if not n.endswith('/')}
def archive(repo,commit,scopes):return git_archive(repo,commit,tuple(scopes))
def snapshot(files):
    rows=[row(canonical(b),n) for n,b in sorted(files.items())]
    digest=sha(('\n'.join(r['path']+'|'+str(r['bytes'])+'|'+r['sha256'] for r in rows)+'\n').encode())
    return dict(paths=SCOPES,fileCount=len(rows),sha256=digest)
@lru_cache(maxsize=2)
def current(repo):
    if (repo/'packaging/codec/jp2-icc-5.1.0-evolution.json').is_file():
        from ManagedPreflight51History import projected_sources
        return snapshot(projected_sources(repo,SCOPES))
    paths=git(repo,'ls-files','--cached','--others','--exclude-standard','--',*SCOPES).decode().splitlines()
    require(len(paths)==len(set(paths)),'Duplicate source input')
    return snapshot({n:(repo/n).read_bytes() for n in paths})
def trx(raw):
    from xml.etree import ElementTree as E
    root=E.fromstring(raw);ns={'t':'http://microsoft.com/schemas/VisualStudio/TeamTest/2010'}
    counters=root.find('.//t:Counters',ns);require(counters is not None,'Actual TRX counters required')
    results=root.findall('.//t:UnitTestResult',ns)
    counts={k:int(counters.attrib.get(k,0)) for k in ['total','executed','passed','failed','notExecuted']}
    require(len(results)==counts['total'] and len({r.attrib['testName'] for r in results})==len(results)
            and sum(r.attrib['outcome']=='Passed' for r in results)==counts['passed']
            and sum(r.attrib['outcome']=='Failed' for r in results)==counts['failed'],'TRX outcomes/counters disagree')
    return counts,results

def validate(record,repo,files):
    require(record['status']=='verified-avif-primary-icc-managed-transition' and record['implementationCommit']==IMPLEMENTATION
            and record['beforeCommit']==BEFORE and record['limits']==LIMITS,'Exact AVIF transition scope required')
    evolved=(repo/'packaging/codec/jp2-icc-5.1.0-evolution.json').is_file()
    if evolved:
        from ManagedPreflight51History import previous,transition
        history=transition(repo)
        measured=lambda n:previous(repo,n,(repo/n).read_bytes(),history)
    else:measured=lambda n:(repo/n).read_bytes()
    require(record['generatorInputs']==[row(canonical(measured(n)),n) for n in OWN],'Current evidence tooling differs')
    require(record['managedSourceSet']==current(repo)==snapshot(archive(repo,IMPLEMENTATION,SCOPES)),'Current managed source differs from actual measured implementation')
    changed=git(repo,'diff','--name-only',ORIGINAL_BUILD,IMPLEMENTATION,'--','src/OpenCvSharp','tests/OpenCvSharp.Tests').decode().splitlines()
    require(sorted(changed)==CHANGED and record['changedManagedInputs']==CHANGED,'Unexpected managed transition input')
    require(record['files']==[row(b,n) for n,b in sorted(files.items())],'Actual AVIF proof file inventory differs')
    for path in CHANGED:
        require(canonical(files['source/'+path])==canonical(measured(path)),'Measured managed/test source bytes differ')
    for path in CHANGED[:2]:
        require(canonical(files['before/'+path])==canonical(git(repo,'show',BEFORE+':'+path)), 'Old parser source bytes differ')
    before_files=archive(repo,IMPLEMENTATION,['Directory.Build.props','global.json','src/OpenCvSharp','tests/OpenCvSharp.Tests'])
    for path in CHANGED[:2]:before_files[path]=git(repo,'show',BEFORE+':'+path)
    before_inventory=json.loads(files['before/source-inputs.json'])
    auxiliary={'tests/OpenCvSharp.Tests/TestResults/'+n for n in [
        'codec-mini-net10.trx','codec-full-net10-rerun.trx','codec-mini-net8.trx','codec-full-net8.trx']}
    require(len(before_inventory)==len(before_files)+len(auxiliary)
            and {r['path'] for r in before_inventory}==set(before_files)|auxiliary
            and all(r==row(files['before/executed/'+r['path']],r['path']) for r in before_inventory)
            and all(canonical(files['before/executed/'+n])==canonical(b) for n,b in before_files.items()),
            'Actual old-parser/final-test isolated source inventory differs')
    build=json.loads((repo/'packaging/runtime/opencv-5.1.0-source-build-evidence.json').read_bytes())
    require(build['sourceCommit']==ORIGINAL_BUILD,'Preserve original native build source')
    historic=archive(repo,ORIGINAL_BUILD,build['sourceInputSet']['paths'])
    measured=snapshot(historic)
    require(measured['fileCount']==build['sourceInputSet']['fileCount'] and measured['sha256']==build['sourceInputSet']['sha256'],
            'Original build fingerprint differs from its immutable Git input')
    require(record['originalBuildSource']==dict(commit=ORIGINAL_BUILD,fileCount=measured['fileCount'],sha256=measured['sha256']),
            'Historical build identity was promoted to current managed source')
    require(not git(repo,'diff','--name-only',ORIGINAL_BUILD,'--','src/OpenCvSharp.Native').strip(),'Native source drift requires a new native build')
    before,tests=trx(files['tests/before-avif.trx'])
    require(before==dict(total=36,executed=36,passed=23,failed=13,notExecuted=0),'Actual old-parser AVIF failure cohort differs')
    require(all('AvifPrimaryItemPreflightTests.' in t.attrib['testName'] for t in tests),'Unexpected before-test cohort')
    test_names={t.attrib['testName'] for t in tests}
    for tfm in ['net8.0','net10.0']:
        counts,results=trx(files['tests/'+tfm+'-avif.trx'])
        require(counts==dict(total=36,executed=36,passed=36,failed=0,notExecuted=0),'Actual current AVIF cases differ')
        require({t.attrib['testName'] for t in results}==test_names,'Before/after AVIF cases differ')
        counts,_=trx(files['tests/'+tfm+'-preflight.trx'])
        require(counts==dict(total=938,executed=938,passed=938,failed=0,notExecuted=0),'Complete preflight regression cohort differs')
        require(any('IdentifyDeterministicMutationCorpusAvifIccPreservesFactBoundaries' in t.attrib['testName'] for t in results),
                'Actual ICC mutation execution required')
    log=files['build/15-tfm.log'].decode('utf-8-sig')
    require(len(set(re.findall(r'OpenCvSharp -> [^\r\n]+release_(net[^\\/\r\n]+)',log)))==15
            and ('0 个警告' in log or '0 Warning(s)' in log) and ('0 个错误' in log or '0 Error(s)' in log),'Actual fifteen-framework warning-free build required')
    fixtures=json.loads(files['fixtures/audit.json'])
    require(len(fixtures)==2,'Two independently decoded AVIF fixtures required')
    for fixture in fixtures:
        raw=files['fixtures/'+fixture['name']+'.avif']
        require(row(raw,fixture['name'])['sha256']==fixture['sha256'] and len(raw)==fixture['bytes']
                and base64.b64decode(fixture['base64'])==raw and any(fixture['base64'] in files['source/'+n].decode() for n in CHANGED if n.startswith('tests/'))
                and fixture['pixels']==[242,119,57] and fixture['independentDecoder']=='Pillow 13.0.0 / libavif 1.4.2','Independent encoded AVIF and pixel proof differs')
    require(fixtures[0]['iccBytes']==588 and fixtures[1]['iccBytes']==0 and len(files['fixtures/profile.icc'])==588
            and sha(files['fixtures/profile.icc'])==fixtures[0]['iccSha256'],'Actual ICC byte inventory differs')
    for name in ['modern-api','typed-lifetime','fuzz']:
        data=json.loads(files['refresh/'+name+'.json'])
        require(data['sourceCommit']==IMPLEMENTATION,'Refreshed current source evidence identity differs')
    require(json.loads(files['refresh/fuzz.json'])['classifications']['clean']==2,'Both isolated mutation processes must complete cleanly')
    reference=json.loads(files['reference/source.json'])
    require(reference==dict(url='https://raw.githubusercontent.com/AOMediaCodec/libavif/v1.4.2/src/read.c',
                            bytes=len(files['reference/libavif-read.c']),sha256=sha(files['reference/libavif-read.c'])),
            'Pinned independent libavif reference bytes differ')

def collect(repo,root):
    import xml.etree.ElementTree as E
    files={}
    mapping={'tests/before-avif.trx':'before-final-results/avif.trx','tests/net8.0-avif.trx':'after-net8/avif.trx',
             'tests/net10.0-avif.trx':'after-net10/avif.trx','build/15-tfm.log':'build-15tfm.log',
             'tests/preflight.log':'all-mutation.log','fixtures/audit.json':'fixture-audit.json',
             'fixtures/profile.icc':'profile.icc','fixtures/with-icc.avif':'with-icc.avif','fixtures/without-icc.avif':'without-icc.avif',
             'refresh/modern-api.json':'modern-api-current.json','refresh/typed-lifetime.json':'typed-lifetime-current.json',
             'refresh/fuzz.json':'fuzz-current.json','reference/libavif-read.c':'libavif-v1.4.2-read.c',
             'reference/source.json':'upstream-current.json','before/source-inputs.json':'before-final-source.json'}
    for name,path in mapping.items():files[name]=(root/path).read_bytes()
    # The original isolated copy included four old, ignored TRX files. Retain
    # them as auxiliary bytes; only tests/before-avif.trx is execution evidence.
    for entry in json.loads(files['before/source-inputs.json']):
        path=entry['path'];files['before/executed/'+path]=(root/'before-final-source'/path).read_bytes()
    log=files['tests/preflight.log'].decode('utf-8-sig')
    paths=re.findall(r'IMAGE_PREFLIGHT_MUTATION_FRAMEWORK_OK framework=(net[^ ]+) tests_passed=938 timeout_seconds=120 trx=([^\r\n]+)',log)
    require(len(paths)==2,'Retain both original preflight TRX files')
    for tfm,path in paths:files['tests/'+tfm+'-preflight.trx']=Path(path).read_bytes()
    build=json.loads((repo/'packaging/runtime/opencv-5.1.0-source-build-evidence.json').read_bytes())
    original=dict(commit=build['sourceCommit'],fileCount=build['sourceInputSet']['fileCount'],sha256=build['sourceInputSet']['sha256'])
    for path in CHANGED:
        files['source/'+path]=(repo/path).read_bytes()
    for path in CHANGED[:2]:files['before/'+path]=git(repo,'show',BEFORE+':'+path)
    record=dict(schemaVersion=1,status='verified-avif-primary-icc-managed-transition',implementationCommit=IMPLEMENTATION,beforeCommit=BEFORE,
                managedSourceSet=current(repo),originalBuildSource=original,changedManagedInputs=CHANGED,limits=LIMITS,
                generatorInputs=[row(canonical((repo/n).read_bytes()),n) for n in OWN],
                files=[row(b,n) for n,b in sorted(files.items())])
    validate(record,repo,files)
    stream=io.BytesIO()
    with zipfile.ZipFile(stream,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as z:
        for n,b in sorted(files.items()):
            info=zipfile.ZipInfo(n,(2000,1,1,0,0,0));info.compress_type=zipfile.ZIP_DEFLATED;z.writestr(info,b)
    raw=stream.getvalue();folder=repo/PREFIX;folder.mkdir(exist_ok=True)
    require(not (folder/'evidence.zip').exists(),'Preserve previous evidence archive')
    (folder/'evidence.zip').write_bytes(raw);record['archive']=row(raw,PREFIX+'/evidence.zip')
    (repo/(PREFIX+'-evidence.json')).write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8',newline='\n')

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--repository-root',type=Path,default=Path(__file__).resolve().parents[1]);p.add_argument('--collect-root',type=Path)
    p.add_argument('--original-build-summary',action='store_true');a=p.parse_args();repo=a.repository_root.resolve()
    if a.collect_root:collect(repo,a.collect_root.resolve())
    record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes());raw=(repo/record['archive']['path']).read_bytes()
    require(record['archive']==row(raw,PREFIX+'/evidence.zip'),'Actual AVIF proof archive digest differs')
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        require(z.testzip() is None and len(z.namelist())==len(set(z.namelist())),'AVIF proof ZIP differs');files={n:z.read(n) for n in z.namelist()}
    validate(record,repo,files)
    if a.original_build_summary:
        build=json.loads((repo/'packaging/runtime/opencv-5.1.0-source-build-evidence.json').read_bytes())
        print(json.dumps(snapshot(archive(repo,ORIGINAL_BUILD,build['sourceInputSet']['paths']))));return
    count=0
    for key in LIMITS:
        mutant=copy.deepcopy(record);mutant['limits'][key]=True
        try:validate(mutant,repo,files)
        except (ValueError,KeyError):count+=1
        else:raise AssertionError('Promoted AVIF scope accepted')
    for field in ['implementationCommit','beforeCommit']:
        mutant=copy.deepcopy(record);mutant[field]='0'*40
        try:validate(mutant,repo,files)
        except (ValueError,KeyError):count+=1
        else:raise AssertionError('Forged AVIF source accepted')
    for name in ['tests/before-avif.trx','tests/net10.0-avif.trx']:
        data=dict(files);data[name]=data[name].replace(b'outcome="Failed"',b'outcome="Passed"') if 'before' in name else data[name].replace(b'outcome="Passed"',b'outcome="Failed"',1)
        mutant=copy.deepcopy(record);mutant['files']=[row(b,n) for n,b in sorted(data.items())]
        try:validate(mutant,repo,data)
        except (ValueError,KeyError):count+=1
        else:raise AssertionError('Forged actual AVIF result accepted')
    print('AVIF_ICC_51_EVIDENCE_OK before_failed=13 avif_per_tfm=36 preflight_per_tfm=938 tfms=15 negative_fixtures='+str(count)+' original_native_build_preserved=true')

if __name__=='__main__':main()
