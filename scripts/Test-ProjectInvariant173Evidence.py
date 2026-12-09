"""Verify retained complete Windows/Linux suites against their immutable source tree."""
import argparse
import copy
from datetime import datetime
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import zipfile
from LibPng51DefaultHistory import matches as matches_libpng_history

COMMIT = '1823fc4c73f71821b03478a787c05601310a45da'
TREE = 'a08c05ed37b6331c43b2c4ea8037b2a7bdb2ed2a'
PREFIX = 'packaging/release/opencv-5.1.0-final173-source-validation'
EXECUTED = ['Test-ProjectInvariants.ps1','RepositoryScan.Common.ps1','Test-RepositoryScanScope.ps1',
            'Test-VersionNeutralNaming.ps1','Test-ConsumerFacingNaming.ps1','Test-PackageMetadataNeutrality.ps1',
            'AvifIcc51History.Common.ps1','Test-AvifIcc51HistoricalPackageScope.ps1',
            'Test-GenericLinuxArm64Hosted51Evidence.ps1','Test-GenericLinuxHosted51Evidence.ps1',
            'Test-LocalPackageSbom51Evidence.ps1','Test-Default51PatchFlowEvidence.ps1','Invoke-ProjectInvariantEvidence.py']
LIMITS = dict.fromkeys(['nativeRebuildClaimed','newReleasePackageSetClaimed','newPlatformExecutionCoverageClaimed',
                       'activeSupportPromoted','allReleaseGatesComplete','publicationAllowed','laterSourceRevisionFullSuiteClaimed'], False)
TEXT = {'.c','.cc','.cpp','.cs','.cmake','.csproj','.h','.hpp','.json','.md','.props','.ps1','.slnx','.targets','.txt','.yml','.yaml','.xml'}
NAMES = {'CMakeLists.txt','.gitignore','global.json'}


def require(value, message):
    if not value:
        raise ValueError(message)


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def row(path, raw):
    return dict(path=path, bytes=len(raw), sha256=sha(raw))


def canonical(raw):
    return (raw.decode('utf-8-sig').replace('\r\n','\n').replace('\r','\n').rstrip()+'\n').encode()


def git(repo, *args):
    return subprocess.check_output(['git','-C',str(repo),*args])


def source(repo):
    require(git(repo,'rev-parse',COMMIT+'^{tree}').decode().strip()==TREE,'Executed commit/tree differs')
    with zipfile.ZipFile(io.BytesIO(git(repo,'archive','--format=zip',COMMIT))) as z:
        inputs = {n:z.read(n) for n in z.namelist() if not n.endswith('/')}
    rows = []
    for name, raw in sorted(inputs.items()):
        if name=='packaging/release/local-release-candidate-closeout.json':
            continue
        logical=canonical(raw) if Path(name).suffix.lower() in TEXT or Path(name).name in NAMES else raw
        rows.append(row(name,logical))
    digest=sha(('\n'.join(x['path']+'|'+str(x['bytes'])+'|'+x['sha256'] for x in rows)+'\n').encode())
    return inputs, dict(FileCount=len(rows),Sha256=digest)


def validate(record, files, repo, inputs, fingerprint):
    require(record['schemaVersion']==1 and record['status']=='verified-complete-ordered-173-suites'
            and record['executedSourceCommit']==COMMIT and record['executedSourceTree']==TREE
            and record['guardsPerPlatform']==173 and record['limits']==LIMITS,'Complete-suite scope or source identity differs')
    require(record['files']==[row(n,b) for n,b in sorted(files.items())],'Retained raw file inventory differs')
    aggregate=inputs['scripts/Test-ProjectInvariants.ps1']
    declared=re.findall(r'^\s+Name = "([^"\r\n]+)"\s*$',aggregate.decode('utf-8-sig'),re.M)
    require(len(declared)==len(set(declared))==173,'Executed guard declaration inventory differs')
    require(record['aggregateScript']==row('scripts/Test-ProjectInvariants.ps1',canonical(aggregate)), 'Aggregate binding differs')
    require(record['sourceSet']==fingerprint,'Whole executed source fingerprint differs')
    evolved=(repo/'packaging/codec/jp2-icc-5.1.0-evolution.json').is_file()
    if evolved:
        from ManagedPreflight51History import transition,previous,assert_historical_managed
        history=transition(repo)
    for name in EXECUTED:
        path='scripts/'+name
        if evolved and path in history:
            require(canonical(previous(repo,path,(repo/path).read_bytes(),history))==canonical(inputs[path]),
                    'Exact historical validation caller differs')
        else:require(matches_libpng_history(repo,path,inputs[path]),'Current executed validation tool changed after execution')
    if evolved:
        assert_historical_managed(repo,COMMIT)
        require(not git(repo,'diff','--name-only',COMMIT,'--','src/OpenCvSharp.Native','tools').strip(),
                'Native/tool source changed after the recorded complete suite')
    else:
        require(not git(repo,'diff','--name-only',COMMIT,'--','Directory.Build.props','src','tests','tools').strip(),
                'Product source changed after the recorded complete suite')
    receipt=json.loads(inputs['packaging/release/local-release-candidate-closeout.json'])
    require(receipt['SourceSet']['FileCount']==fingerprint['FileCount'] and receipt['SourceSet']['Sha256']==fingerprint['Sha256']
            and receipt['LocalValidation']['InvariantGuardCount']==173 and len(receipt['ExternalBlockers'])==9,
            'Executed canonical closeout/source state differs')
    require(record['globalReleaseGates']==9 and set(record['platforms'])=={'windows','linux'},'Both platforms and nine open gates required')
    for platform, identity in [('windows','win32'),('linux','linux')]:
        prefix=platform+'/'
        execution=json.loads(files[prefix+'execution.json'])
        complete=json.loads(files[prefix+'complete.json'])
        original=json.loads(files[prefix+'source.json'])
        raw=files[prefix+'invariants.log']
        log=raw.decode('utf-8-sig')
        require(execution['sourceCommit']==COMMIT and execution['sourceTree']==TREE and execution['platform']==identity
                and execution['exitCode']==0 and execution['guards']==173 and execution['unfinishedGuard'] is None
                and execution['completeOrderedSuite'] is True and execution['singleUninterruptedInvocation'] is True,
                'Actual complete uninterrupted execution required')
        expected={k:execution[k] for k in ['sourceCommit','sourceTree','platform','guards','completeOrderedSuite',
                  'singleUninterruptedInvocation','elapsedSeconds','startedAt','endedAt','rawLog']}
        require(complete==expected==record['platforms'][platform], 'Terminal execution record differs')
        require(original['sourceCommit']==COMMIT and original['sourceTree']==TREE and original['platform']==identity
                and original['orderedGuards']==declared and original['sourceSet']==execution['sourceSet']==receipt['SourceSet'],
                'Executed source manifest differs')
        require(execution['rawLog']==row('invariants.log',raw),'Raw suite log hash differs')
        require(re.findall(r'^==> ([^\r\n]+)',log,re.M)==declared
                and re.findall(r'^<== ([^\r\n]+) passed\r?$',log,re.M)==declared
                and log.count('Project invariant guard suite passed. Guards run: 173.')==1,
                'Full ordered actual starts/passes/terminal marker required')
        checks=execution['checks']
        require([x['name'] for x in checks]==declared and all(x['exitCode']==0 and x['seconds']>=0 for x in checks),
                'All actual guard timings required')
        require(datetime.fromisoformat(execution['startedAt'])<=datetime.fromisoformat(checks[0]['startedAt'])
                and datetime.fromisoformat(checks[-1]['endedAt'])<=datetime.fromisoformat(execution['endedAt'])
                and sum(x['seconds'] for x in checks)<=execution['elapsedSeconds']+1, 'Execution timings differ')
        require(all(datetime.fromisoformat(a['endedAt'])<=datetime.fromisoformat(b['startedAt']) for a,b in zip(checks,checks[1:])),
                'Overlapping or reordered guard timing accepted')
        require('REPOSITORY_SCAN_SCOPE_OK assertions=81 naming_negative_fixtures=27' in log
                and 'Package metadata neutrality guard passed.' in log
                and 'API/ABI baseline contract passed.' in log and 'AVIF_ICC_51_HISTORICAL_PACKAGE_SCOPE_OK package_sources=3 negative_fixtures=11' in log, 'Actual scope/API/ABI executions missing')
        canonical_bytes=files[prefix+'executed/local-release-candidate-closeout.json']
        require(canonical(canonical_bytes)==canonical(inputs['packaging/release/local-release-candidate-closeout.json'])
                and sha(canonical_bytes)==original['canonicalSha256']==execution['canonicalSha256'], 'Executed canonical bytes differ')
        for name in EXECUTED:
            require(canonical(files[prefix+'executed/'+name])==canonical(inputs['scripts/'+name]), 'Actual executed validation tooling differs')
    require(files['windows/executed/local-release-candidate-closeout.json']==files['linux/executed/local-release-candidate-closeout.json'],
            'Cross-platform canonical bytes differ')
    docfx=files['docfx.log'].decode('utf-8-sig')
    require('41 warning(s)' in docfx and '0 error(s)' in docfx and record['docfx']==dict(errors=0,existingWarnings=41,newWarnings=0),
            'Actual documentation build differs')
    failed=json.loads(files['prior-attempt/linux-execution.json'])
    require(failed['sourceCommit']=='d280ddec38ee9b3cfaad9febf887312701b54b19' and failed['guards']==10 and failed['exitCode']!=0 and failed['completeOrderedSuite'] is False
            and failed['unfinishedGuard']['name']=='Managed package isolated artifact surface', 'Retain original unsuccessful Linux invocation')
    require(failed['rawLog']==row('invariants.log',files['prior-attempt/linux-invariants.log']) and
            'Managed package isolated artifact surface guard failed' in files['prior-attempt/linux-invariants.log'].decode('utf-8-sig'),
            'Original unsuccessful raw invocation log differs')
    for platform in ['windows','linux']:
        name='prior-attempt/'+platform+'-173-predecessor-execution.json'
        attempt=json.loads(files[name])
        require(attempt['sourceCommit']=='d280ddec38ee9b3cfaad9febf887312701b54b19' and attempt['guards']==79
                and attempt['exitCode']!=0 and attempt['completeOrderedSuite'] is False
                and attempt['unfinishedGuard']['name']=='OpenCV 5.1 hosted ARM64 preview source package and native consumer evidence',
                'Retain original unmanaged AVIF history guard rejection')
        require(attempt['rawLog']==row('invariants.log',files['prior-attempt/'+platform+'-173-predecessor.log']),
                'Original managed-evolution failure log differs')
    for platform,passed,guard in [
        ('windows',102,'Configured upstream map suite'),
        ('linux',109,'OpenCV 5.1 local package-bound SBOM evidence')]:
        attempt=json.loads(files['prior-attempt/'+platform+'-first173-execution.json'])
        require(attempt['sourceCommit']=='6549dc47a3c008676e2c93d1c6b94dd50a2ca8bd' and attempt['guards']==passed
                and attempt['exitCode']!=0 and attempt['completeOrderedSuite'] is False
                and attempt['unfinishedGuard']['name']==guard, 'Original first173 failed invocation missing')
        require(attempt['rawLog']==row('invariants.log',files['prior-attempt/'+platform+'-first173.log']),
                'Original first173 failure log differs')
    require('PTCLOUD_UPSTREAM_MAP_CONTRACT_OK' in files['prior-attempt/ptcloud-physical-replay.log'].decode('utf-8-sig'),
            'Unchanged-source physical upstream replay missing')
    require(len(json.loads(files['prior-attempt/physical-upstream-inputs.json'].decode('utf-8-sig')))==942,
            'Retained physical upstream input inventory differs')
    interrupted=json.loads(files['prior-attempt/windows-junction-execution.json'])
    require(interrupted['sourceCommit']==COMMIT and interrupted['guards']==107 and interrupted['exitCode']!=0
            and interrupted['completeOrderedSuite'] is False and interrupted['unfinishedGuard']['name']=='Release readiness contract'
            and interrupted['rawLog']==row('invariants.log',files['prior-attempt/windows-junction.log']),
            'Retain interrupted Windows artifact-junction recursion attempt')
    require('Managed package isolated artifact surface guard passed.' in files['prior-attempt/linux-pack-diagnostic.log'].decode('utf-8-sig'),
            'Unchanged-source diagnostic replay missing')


def collect(repo, root):
    inputs,fingerprint=source(repo)
    files={}
    for platform in ['windows','linux']:
        folder=root/('windows-run-clean173' if platform=='windows' else 'linux-run-final173')
        for name in ['execution.json','complete.json','source.json','invariants.log']+[f'executed/{n}' for n in EXECUTED]+['executed/local-release-candidate-closeout.json']:
            files[platform+'/'+name]=(folder/name).read_bytes()
    for name,relative in [('docfx.log','docfx-final173.log'),('prior-attempt/linux-execution.json','linux-run/execution.json'),
                          ('prior-attempt/linux-invariants.log','linux-run/invariants.log'),('prior-attempt/linux-pack-diagnostic.log','linux-pack-diagnostic.log')]:
        files[name]=(root/relative).read_bytes()
    for platform,folder in [('windows','windows-run'),('linux','linux-run-retry')]:
        files['prior-attempt/'+platform+'-173-predecessor-execution.json']=(root/folder/'execution.json').read_bytes()
        files['prior-attempt/'+platform+'-173-predecessor.log']=(root/folder/'invariants.log').read_bytes()
    for platform in ['windows','linux']:
        files['prior-attempt/'+platform+'-first173-execution.json']=(root/(platform+'-run173')/'execution.json').read_bytes()
        files['prior-attempt/'+platform+'-first173.log']=(root/(platform+'-run173')/'invariants.log').read_bytes()
    for name in ['ptcloud-physical-replay.log','physical-upstream-inputs.json']:
        files['prior-attempt/'+name]=(root/name).read_bytes()
    files['prior-attempt/windows-junction-execution.json']=(root/'windows-run-final173/execution.json').read_bytes()
    files['prior-attempt/windows-junction.log']=(root/'windows-run-final173/invariants.log').read_bytes()
    record=dict(schemaVersion=1,status='verified-complete-ordered-173-suites',executedSourceCommit=COMMIT,executedSourceTree=TREE,
                guardsPerPlatform=173,platforms={p:json.loads(files[p+'/complete.json']) for p in ['windows','linux']},
                aggregateScript=row('scripts/Test-ProjectInvariants.ps1',canonical(inputs['scripts/Test-ProjectInvariants.ps1'])),sourceSet=fingerprint,
                limits=LIMITS,globalReleaseGates=9,docfx=dict(errors=0,existingWarnings=41,newWarnings=0),files=[row(n,b) for n,b in sorted(files.items())])
    validate(record,files,repo,inputs,fingerprint)
    out=io.BytesIO()
    with zipfile.ZipFile(out,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as z:
        for name,raw in sorted(files.items()):
            info=zipfile.ZipInfo(name,(2000,1,1,0,0,0));info.compress_type=zipfile.ZIP_DEFLATED;z.writestr(info,raw)
    target=repo/PREFIX/'evidence.zip';target.parent.mkdir(exist_ok=True)
    require(not target.exists(),'Preserve previously collected raw evidence')
    target.write_bytes(out.getvalue());record['archive']=row(PREFIX+'/evidence.zip',out.getvalue())
    (repo/(PREFIX+'-evidence.json')).write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8',newline='\n')


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--repository-root',type=Path,default=Path(__file__).resolve().parents[1]);p.add_argument('--collect-root',type=Path)
    a=p.parse_args();repo=a.repository_root.resolve()
    if a.collect_root:
        collect(repo,a.collect_root.resolve())
    record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes())
    raw=(repo/record['archive']['path']).read_bytes();require(record['archive']==row(PREFIX+'/evidence.zip',raw),'Archive bytes differ')
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        require(z.testzip() is None and len(z.namelist())==len(set(z.namelist())), 'Duplicate/corrupt archive input')
        files={n:z.read(n) for n in z.namelist()}
    inputs,fingerprint=source(repo);validate(record,files,repo,inputs,fingerprint)
    negatives=0
    def reject(mutant,data):
        nonlocal negatives
        mutant['files']=[row(n,b) for n,b in sorted(data.items())]
        try:
            validate(mutant,data,repo,inputs,fingerprint)
        except (ValueError,KeyError,TypeError):
            negatives+=1
        else:
            raise AssertionError('Fabricated complete-suite scope/results accepted')
    for key in LIMITS:
        mutant=copy.deepcopy(record);mutant['limits'][key]=True;reject(mutant,files)
    for key in ['executedSourceCommit','executedSourceTree']:
        mutant=copy.deepcopy(record);mutant[key]='0'*40;reject(mutant,files)
    for platform in ['windows','linux']:
        for field,value in [('exitCode',1),('guards',171),('completeOrderedSuite',False),('singleUninterruptedInvocation',False)]:
            data=dict(files);execution=json.loads(data[platform+'/execution.json']);execution[field]=value
            data[platform+'/execution.json']=json.dumps(execution).encode();reject(copy.deepcopy(record),data)
        for action in ['missing-pass','reordered-start','forged-source','skipped-fixture']:
            data=dict(files)
            if action=='forged-source':
                name=platform+'/executed/RepositoryScan.Common.ps1';data[name]+=b'\n# unexecuted edit\n'
            else:
                name=platform+'/invariants.log';log=data[name].decode('utf-8-sig')
                log=log.replace('<== Repository archive text and metadata scan scope passed','<== unrecorded pass',1) if action=='missing-pass' else log.replace('==> Repository archive text and metadata scan scope','==> unrecorded start',1) if action=='reordered-start' else log.replace('REPOSITORY_SCAN_SCOPE_OK assertions=81 naming_negative_fixtures=27','scope not executed',1)
                data[name]=log.encode();execution=json.loads(data[platform+'/execution.json']);execution['rawLog']=row('invariants.log',data[name]);data[platform+'/execution.json']=json.dumps(execution).encode()
                complete=json.loads(data[platform+'/complete.json']);complete['rawLog']=execution['rawLog'];data[platform+'/complete.json']=json.dumps(complete).encode()
                mutant=copy.deepcopy(record);mutant['platforms'][platform]['rawLog']=execution['rawLog'];reject(mutant,data);continue
            reject(copy.deepcopy(record),data)
    print(f'PROJECT_INVARIANT_173_EVIDENCE_OK platforms=2 ordered_guards=173 negative_fixtures={negatives} source={COMMIT} later_source_full_suite=false publication=false')


if __name__=='__main__':
    main()
