"""Verify native Linux security builds, preserving historical x64 scopes."""
import argparse
import copy
import fnmatch
import hashlib
import json
import os
import re
import subprocess
import sys
import zipfile
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
sys.path.insert(0, str(Path(__file__).resolve().parents[2]/'scripts') if Path(__file__).parent.name != 'scripts' else str(Path(__file__).parent))
import Linux51Security as s

RUN = 46623865731
COMMIT = '7ffe66c5d5c6093cebabdeeb42cbf1a8123e1ce2'
# These are the original collector inputs, retained unchanged by later verifier fixes.
VERIFIER_COMMIT = 'bb66f00a901406a4bcbb56ddfa4a201d6880be00'
PREFIX = 'packaging/release/opencv-5.1.0-hosted-linux-security'
RECORD = PREFIX+'-evidence.json'
SCHEMA = PREFIX+'-evidence.schema.json'
TOOLS = sorted([SCHEMA, 'scripts/Test-HostedLinux51SecurityEvidence.py', 'scripts/Test-HostedLinux51SecurityEvidence.ps1', 'scripts/Linux51Security.py'])
DISTROS = ['ubuntu', 'debian', 'fedora']
COVERAGE = dict(nativeCtests=6, packageConsumers=12, producerProbeCases=18, freshProbeCases=54, runtimeNativeEntries=71, managedFrameworks=15, aotConsumers=0)


@dataclass(frozen=True)
class EvidenceScope:
    run: int = RUN
    commit: str = COMMIT
    invariants: int = 143
    prefix: str = PREFIX
    verifier_commit: str | None = VERIFIER_COMMIT
    verifier_inputs: tuple = tuple(TOOLS)
    architecture: str = 'x64'


HISTORICAL = EvidenceScope()


def own_sources(repo, scope=HISTORICAL):
    if scope.verifier_commit is not None:
        repo = s.repository_at_commit(repo, scope.verifier_commit)
    return [s.row((repo/p).read_bytes().replace(b'\r\n',b'\n'),p) for p in scope.verifier_inputs]


def read_actual(path):
    return (Path('\\\\?\\'+str(path.resolve())) if os.name=='nt' else path).read_bytes()


def archive_row(path, root):
    digest=hashlib.sha256()
    with path.open('rb') as source:
        for block in iter(lambda:source.read(1024*1024),b''):digest.update(block)
    return dict(path=path.relative_to(root).as_posix(),bytes=path.stat().st_size,sha256=digest.hexdigest())


def container_identity(files, prefix, contract, producer=False, scope=HISTORICAL):
    RUN, COMMIT = scope.run, scope.commit
    platform = s.platform_spec(scope.architecture)
    context=json.loads(files[prefix+'context.json'])
    image=json.loads(files[prefix+'image.json'])
    expected=contract['producerImage'] if producer else contract['consumerImages'][context['distro']]
    s.require(context['sourceCommit']==COMMIT and context['runId']==str(RUN) and context['image']==expected
              and context['runner']=='Linux' and context['runnerArch']==platform['runnerArch'] and context['imageId']==image['Id']
              and image['Architecture']==platform['docker'] and image['Os']=='linux' and context['repoDigests']==image['RepoDigests']
              and expected.split('@')[0].split(':')[0]+'@'+expected.split('@')[1] in image['RepoDigests'], 'Actual pinned container identity differs')
    if scope.architecture == 'arm64':
        identity=contract['imageIdentities']['ubuntu' if producer else context['distro']]
        s.require(image['Id']==identity['configDigest'], 'Actual native ARM64 child image config differs')
    tools=json.loads(files[prefix+'toolchain.json'])
    s.require(tools==[
        dict(url=f"https://builds.dotnet.microsoft.com/dotnet/Sdk/{contract['sdkVersion']}/dotnet-sdk-{contract['sdkVersion']}-linux-{scope.architecture}.tar.gz",
             algorithm='sha512',digest=contract['sdkSha512'],bytes=tools[0]['bytes']),
        dict(url=f"https://github.com/PowerShell/PowerShell/releases/download/v{contract['powerShellVersion']}/powershell-{contract['powerShellVersion']}-linux-{scope.architecture}.tar.gz",
             algorithm='sha256',digest=contract['powerShellSha256'],bytes=tools[1]['bytes'])]
              and all(t['bytes']>10000000 for t in tools), 'Actual verified toolchain download receipt differs')


def validate(record, repo, data, require_artifacts=False, scope=HISTORICAL):
    RUN, COMMIT, PREFIX = scope.run, scope.commit, scope.prefix
    platform=s.platform_spec(scope.architecture)
    s.require(record['schemaVersion']==1 and record['status']=='verified-hosted-linux-'+scope.architecture+'-security-rebuild'
              and record['runId']==RUN and record['executedSourceCommit']==COMMIT and record['openCvVersion']==record['packageVersion']=='5.1.0'
              and record['limits']==s.LIMITS and record['coverage']==COVERAGE and record['upstreamBuildProfile']=='full'
              and record['separateMinimalUpstreamBuild'] is False, 'Hosted Linux security scope differs')
    s.require(record['sourceInputs']==own_sources(repo,scope) and record['evidenceArchive']==s.row(data,PREFIX+'/evidence.zip'), 'Verifier/archive binding differs')
    files=s.unzip(data)
    s.require(record['retainedFiles']==[s.row(b,p) for p,b in sorted(files.items())], 'Retained inventory differs')
    read=lambda p:json.loads(files[p])
    run,jobs,artifacts=(read(p+'.json') for p in ['run','jobs','artifacts'])
    s.require(run['id']==RUN and run['head_sha']==COMMIT and run['head_branch']=='opencv5.x' and run['path']==platform['workflow']
              and run['event']=='workflow_dispatch' and run['run_attempt']==1 and run['status']=='completed' and run['conclusion']=='success'
              and run['repository']['full_name']=='guojin-yan/OpenCV-CSharp-API', 'Exact successful manual run required')
    names={'validate','produce'}|{f'consume ({d})' for d in DISTROS}
    s.require(jobs['total_count']==len(jobs['jobs'])==5 and {j['name'] for j in jobs['jobs']}==names
              and all(j['status']=='completed' and j['conclusion']=='success' and j['run_id']==RUN and j['head_sha']==COMMIT for j in jobs['jobs']), 'All five hosted jobs must pass')
    declared=re.findall(r'^\s+Name = "([^"\n]+)"\s*$', files['executed/scripts/Test-ProjectInvariants.ps1'].decode('utf-8-sig'),re.M)
    log=files['logs/validate.log'].decode('utf-8-sig')
    s.require(len(declared)==record['invariantsPassed']==scope.invariants and re.findall(r'Z ==> ([^\r\n]+)',log)==re.findall(r'Z <== ([^\r\n]+) passed',log)==declared
              and f'Project invariant guard suite passed. Guards run: {scope.invariants}.' in log, 'Complete ordered hosted invariant execution differs')
    expected={'linux-51-security-producer-'+scope.architecture}|{f'linux-51-security-consumer-{scope.architecture}-{d}' for d in DISTROS}
    s.require(artifacts['total_count']==len(artifacts['artifacts'])==len(record['artifacts'])==4 and
              {a['name'] for a in artifacts['artifacts']}=={a['name'] for a in record['artifacts']}==expected, 'Original artifact closure differs')
    for a in record['artifacts']:
        original=next(r for r in artifacts['artifacts'] if r['name']==a['name'])
        s.require(original['id']==a['id'] and original['size_in_bytes']==a['archive']['bytes']
                  and original['digest']=='sha256:'+a['archive']['sha256'] and original['workflow_run']['id']==RUN
                  and original['workflow_run']['head_sha']==COMMIT, 'GitHub original artifact binding differs')
    executed_repo=s.repository_at_commit(repo,COMMIT)
    contract=s.read(executed_repo/platform['contract']);s.validate_contract(contract,scope.architecture,executed_repo)
    container_identity(files,'producer/',contract,True,scope)
    producer=read('producer/producer.json');build=read('producer/security/build.json')
    s.require(producer['sourceCommit']==build['sourceCommit']==COMMIT and producer['runId']==build['runId']==str(RUN)
              and producer['limits']==s.LIMITS and producer['nativeCtests']==6 and producer['fixedProbeCases']==18
              and producer['upstreamBuildProfile']=='full' and producer['separateMinimalUpstreamBuild'] is False
              and producer['sourceInputs']==s.source_rows(executed_repo,scope.architecture), 'Producer source/scope differs')
    if scope.architecture == 'arm64':
        s.require(producer['architecture']=='arm64' and producer['targetRid']=='linux-arm64', 'Native ARM64 producer RID differs')
    snapshot=s.validate_snapshot(build,files['producer/security/inputs.zip'],executed_repo,scope.architecture)
    s.require(producer['securityBuild']==s.row(files['producer/security/build.json'],'security/build.json'), 'Security build receipt binding differs')
    local=read('producer/build/build.json')
    s.require(local['upstreamCommit']=='e4f78fbcf1a773fbed69e14500e8b734963eb585' and local['contribCommit']=='b67a855188a3d683813731010f6d39ac614733a4'
              and local['baseCommit']==COMMIT and local['compiledProtobufLibrary']['sha256']==s.sha(snapshot['library/liblibprotobuf.a'])
              and local['compiledProtobufLibrary']['bytes']==len(snapshot['library/liblibprotobuf.a']), 'Actual rebuilt upstream/library differs')
    executed=s.unzip(files['producer/build/executed-inputs.zip']);inputs=read('producer/build/executed-inputs.json')
    s.require(sorted(inputs,key=lambda r:r['path'])==[s.row(b,p) for p,b in sorted(executed.items())]
              and any(p.startswith('src/OpenCvSharp.Native/') for p in executed)
              and all(b==(executed_repo/p).read_bytes().replace(b'\r\n',b'\n') for p,b in executed.items()), 'Retained actual builder/native source closure differs')
    for profile in ['full','mini']:
        text=files[f'producer/build/{profile}-ctest.stdout.log'].decode('utf-8-sig')
        s.require(re.findall(r'(?m)^([1-3])/3 Test #\1: (JYPPX\.OpenCV\.\S+)[ \t]+\.+[ \t]+Passed[ \t]+[0-9.]+ sec[ \t]*\r?$',text)==
                  [('1','JYPPX.OpenCV.NativeSmoke'),('2','JYPPX.OpenCV.NativeAbiGeneratedCheck'),('3','JYPPX.OpenCV.NativeAbiExportAudit')]
                  and re.search(r'(?m)^100% tests passed(?:, 0 tests failed)? out of 3\r?$',text), 'Actual native CTests missing')
    native={p['profile']:p['nativeFiles'] for p in producer['profiles']}
    s.require(set(native)=={'full','mini'} and len(native['full'])==52 and len(native['mini'])==19, 'Full/Mini native closure differs')
    for distro in DISTROS:
        base='consumers/'+distro+'/'
        container_identity(files,base,contract,scope=scope)
        execution=read(base+'execution.json');context=read(base+'context.json')
        s.require(execution['status']=='verified-fresh-hosted-linux-security-consumer' and execution['sourceCommit']==context['sourceCommit']==COMMIT
                  and execution['runId']==context['runId']==str(RUN) and execution['distro']==context['distro']==distro
                  and execution['limits']==s.LIMITS and execution['replayCases']==18 and execution['compilerAbsent'] is True
                  and execution['producerBuildAbsent'] is True and execution['loaderOverridesAbsent'] is True
                  and execution['producerSha256']==s.sha(files['producer/producer.json']) and context['image']==contract['consumerImages'][distro], 'Fresh consumer boundary differs')
        s.require(files[base+'security/probe']==snapshot['probe/probe'] and
                  json.loads(files[base+'security/execute.stdout.log'])==json.loads(snapshot['probe/probe.stdout.json'])
                  and not files[base+'security/execute.stderr.log'], 'Fresh exact probe execution differs')
        expected_runs=[(p,t) for p in ['full','mini'] for t in contract['frameworks']]
        s.require([(r['profile'],r['targetFramework']) for r in execution['runs']]==expected_runs, 'Consumer mode/profile inventory differs')
        for p,tfm in expected_runs:
            folder=base+p+'-'+tfm+'/'
            c=read(folder+'consumer.json');result=read(folder+'results/result.json')
            s.require(c==next(r for r in execution['runs'] if (r['profile'],r['targetFramework'])==(p,tfm)) and
                      c['status']=='passed' and c['exitCode']==c['warningCount']==0 and c['result']==result
                      and c['runtimeVersion']==contract['frameworks'][tfm], 'Actual package execution differs')
            s.require(result['status']=='passed' and result['architecture']==platform['managedArch'] and result['nativeAbi']==1
                      and result['targetFramework']==tfm and result['runtimeVersion']==contract['frameworks'][tfm]
                      and result['openCvVersion']==result['packageVersion']=='5.1.0' and result['image']['exactPixelRoundtrip'] is True
                      and result['video']['frameCount']==len(result['video']['frames'])==3 and result['video']['endOfFileVerified'] is True
                      and all(f['maxAbsoluteError']<=5 for f in result['video']['frames']), 'Real image/video execution differs')
            published={r['path']:r for r in c['publishedFiles']}
            project_native=[r for r in result['nativeFiles'] if r['name'].startswith('libopencv_') or r['name']=='libJYPPX.OpenCV.Native.so']
            s.require(project_native==[dict(name=r['path'],bytes=r['bytes'],sha256=r['sha256']) for r in native[p]], 'Executed OpenCV native bytes differ')
            expected_shared=[dict(name=r['path'],bytes=r['bytes'],sha256=r['sha256']) for r in c['publishedFiles'] if '/' not in r['path'] and fnmatch.fnmatchcase(r['path'],'*.so*')]
            s.require(result['nativeFiles']==sorted(expected_shared,key=lambda r:r['name']), 'Observed self-contained shared libraries differ from actual publish output')
            s.require(all(published[r['path']]==r for r in native[p]) and len(result['loadedOpenCvPaths'])==(18 if p=='full' else 7)
                      and all(str(PurePosixPath(path).parent)==f'/work/{p}-{tfm}/publish' for path in result['loadedOpenCvPaths']), 'Published/loaded native paths differ')
            if p=='full':
                dnn=result['dnn']
                s.require(dnn['status']=='passed' and dnn['inferenceExecuted'] is True and dnn['inputName']=='input' and dnn['outputName']=='output'
                          and [(r['input'],r['output'],r['maxAbsoluteError']) for r in dnn['inferences']]==
                          [([1,2,3,4],[1,2,3,4],0),([-4,-3,-2,-1],[-4,-3,-2,-1],0)], 'Actual ONNX numerical inference differs')
            else:s.require(result['dnn']['status']=='omitted' and result['dnn']['inferenceExecuted'] is False and result['dnn']['reasonCode']=='entrypoint-absent', 'Mini DNN boundary differs')
            raw=json.loads(files[folder+'execute.stdout.log'])
            s.require(raw==result, 'Raw execution JSON differs')
            for phase in ['restore','publish']:
                logs=files[folder+phase+'.stdout.log']+files[folder+phase+'.stderr.log']
                s.require(not re.search(rb'(?im)\bwarning\s+(?:[A-Z]+[0-9]+\s*:|:)|\b[1-9][0-9]* Warning\(s\)',logs), 'Raw restore/publish warning')
            for r in c['results']:
                s.require(s.row(files[folder+'results/'+r['path']],r['path'])==r, 'Raw media/result bytes differ')
            assets=read(folder+'obj/project.assets.json')
            selected=[r for r in producer['packages'] if r['profile'] in [p,'managed']]
            s.require(len(c['restoredPackages'])==2, 'Two actual project package archives required')
            for package in selected:
                hits=[r for r in c['restoredPackages'] if Path(r['sourceCachePath']).name.casefold()==Path(package['path']).name.casefold()]
                s.require(len(hits)==1 and hits[0]['retainedArchive']['sha256']==package['sha256'] and hits[0]['retainedArchive']['bytes']==package['bytes'], 'Actual restored package binding differs')
                package_id=Path(package['path']).name.removesuffix('.5.1.0.nupkg')
                s.require(any(k.casefold()==(package_id+'/5.1.0').casefold() for k in assets['libraries']), 'Actual restore graph package absent')
    if require_artifacts:audit_originals(record,repo,files,scope)


def audit_originals(record,repo,files,scope=HISTORICAL):
    RUN, COMMIT = scope.run, scope.commit
    root=repo/record['artifactRoot']
    for a in record['artifacts']:
        path=repo/a['archive']['path']
        s.require(archive_row(path,repo)==a['archive'], 'Original artifact ZIP differs')
        directory=root/'artifacts'/a['name']
        with zipfile.ZipFile(path) as original:
            names=original.namelist()
            s.require(len(names)==len(set(n.casefold() for n in names)) and
                      all(n and not n.startswith('/') and not re.search(r'[:\\]|(?:^|/)\.\.(?:/|$)',n) for n in names), 'Original ZIP path/duplicate differs')
            for entry in original.infolist():
                if entry.is_dir():continue
                target=directory/entry.filename
                if os.name=='nt':target=Path('\\\\?\\'+str(target.resolve()))
                s.require(target.stat().st_size==entry.file_size,'Original ZIP extracted size differs')
                with original.open(entry) as source,target.open('rb') as local:
                    for block in iter(lambda:source.read(1024*1024),b''):
                        s.require(local.read(len(block))==block,'Original ZIP extraction differs')
                    s.require(not local.read(1),'Original ZIP extraction has extra bytes')
    context=dict(sourceCommit=COMMIT,runId=str(RUN))
    if scope.architecture == 'arm64':context.update(runner='Linux',runnerArch='ARM64')
    producer_root=root/('artifacts/linux-51-security-producer-'+scope.architecture)
    producer,snapshot=s.validate_producer(producer_root,repo,context,scope.architecture)
    managed=next(p for p in producer['packages'] if p['profile']=='managed')
    managed_entries=s.unzip((producer_root/managed['path']).read_bytes())
    for distro in DISTROS:
        cd=root/'artifacts'/f'linux-51-security-consumer-{scope.architecture}-{distro}'
        for profile in ['full','mini']:
            for tfm in ['net8.0','net10.0']:
                folder=f'{profile}-{tfm}';c=json.loads(files[f'consumers/{distro}/{folder}/consumer.json'])
                for r in c['publishedFiles']:
                    s.require(s.row(read_actual(cd/folder/'publish'/r['path']),r['path'])==r,'Actual published bytes differ')
                for r in c['restoredPackages']:
                    a=r['retainedArchive'];s.require(s.row(read_actual(cd/folder/a['path']),a['path'])==a,'Actual restored archive differs')
                result=c['result'];assembly=managed_entries[f'lib/{tfm}/JYPPX.OpenCV.CSharp.API.dll']
                s.require(s.sha(assembly)==result['managedAssemblySha256'], 'Executed managed DLL differs from actual package')


def collect(repo,root,scope=HISTORICAL,extra_files=None):
    RUN, COMMIT, PREFIX = scope.run, scope.commit, scope.prefix
    files={p+'.json':(root/(p+'.json')).read_bytes() for p in ['run','jobs','artifacts']}
    for j in json.loads(files['jobs.json'])['jobs']:
        files['logs/'+j['name']+'.log']=(root/f"{j['id']}-job.log").read_bytes()
    for p in ['scripts/Test-ProjectInvariants.ps1',s.platform_spec(scope.architecture)['workflow']]:
        files['executed/'+p]=subprocess.check_output(['git','show',COMMIT+':'+p],cwd=repo)
    pd=root/('artifacts/linux-51-security-producer-'+scope.architecture)
    for p in pd.rglob('*'):
        if p.is_file() and 'packages' not in p.relative_to(pd).parts:files['producer/'+p.relative_to(pd).as_posix()]=read_actual(p)
    for distro in DISTROS:
        cd=root/'artifacts'/f'linux-51-security-consumer-{scope.architecture}-{distro}'
        for p in cd.rglob('*'):
            # Original artifacts retain and audit every bin/publish/cache file.
            if p.is_file() and not {'bin','publish','restored-packages'} & set(p.relative_to(cd).parts):files['consumers/'+distro+'/'+p.relative_to(cd).as_posix()]=read_actual(p)
    artifacts=[]
    for a in json.loads(files['artifacts.json'])['artifacts']:
        p=root/(a['name']+'.zip');artifacts.append(dict(id=a['id'],name=a['name'],archive=archive_row(p,repo)))
    if extra_files:
        s.require(not set(files).intersection(extra_files), 'Extra evidence path collides with retained source')
        files.update(extra_files)
    data=s.zip_bytes(files)
    record=dict(schemaVersion=1,status='verified-hosted-linux-'+scope.architecture+'-security-rebuild',runId=RUN,executedSourceCommit=COMMIT,
                openCvVersion='5.1.0',packageVersion='5.1.0',upstreamBuildProfile='full',separateMinimalUpstreamBuild=False,
                coverage=COVERAGE,limits=s.LIMITS,invariantsPassed=scope.invariants,sourceInputs=own_sources(repo,scope),artifactRoot=root.relative_to(repo).as_posix(),
                artifacts=artifacts,evidenceArchive=s.row(data,PREFIX+'/evidence.zip'),retainedFiles=[s.row(b,p) for p,b in sorted(files.items())])
    record['$schema']=Path(PREFIX).name+'-evidence.schema.json'
    validate(record,repo,data,True,scope)
    (repo/PREFIX).mkdir(parents=True,exist_ok=True);(repo/PREFIX/'evidence.zip').write_bytes(data);s.save(repo/(PREFIX+'-evidence.json'),record)


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--repository-root',type=Path,default=Path(__file__).resolve().parents[1]);p.add_argument('--collect',type=Path);p.add_argument('--require-artifacts',action='store_true');a=p.parse_args();repo=a.repository_root.resolve()
    if a.collect:collect(repo,a.collect.resolve())
    record=s.read(repo/RECORD);data=(repo/record['evidenceArchive']['path']).read_bytes();validate(record,repo,data,a.require_artifacts)
    rejected=0
    for mutate in [lambda r:r.update(runId=RUN-1),lambda r:r.update(executedSourceCommit='0'*40),lambda r:r['coverage'].update(packageConsumers=4),lambda r:r.update(separateMinimalUpstreamBuild=True),lambda r:r['sourceInputs'].pop()]+[lambda r,k=k:r['limits'].update({k:True}) for k in s.LIMITS]:
        altered=copy.deepcopy(record);mutate(altered)
        try:validate(altered,repo,data)
        except ValueError:rejected+=1
        else:raise ValueError('Forged hosted Linux completion accepted')
    for path,mutate in [('run.json',lambda r:r.update(conclusion='failure')),('consumers/fedora/execution.json',lambda r:r.update(replayCases=0)),
                        ('consumers/ubuntu/full-net8.0/consumer.json',lambda r:r['restoredPackages'].pop()),
                        ('consumers/debian/mini-net10.0/results/result.json',lambda r:r['dnn'].update(status='passed'))]:
        files=s.unzip(data);value=json.loads(files[path]);mutate(value);files[path]=json.dumps(value).encode();changed=s.zip_bytes(files)
        altered=copy.deepcopy(record);altered['evidenceArchive']=s.row(changed,altered['evidenceArchive']['path']);altered['retainedFiles']=[s.row(b,p) for p,b in sorted(files.items())]
        try:validate(altered,repo,changed)
        except ValueError:rejected+=1
        else:raise ValueError('Forged inner hosted Linux result accepted')
    for kind in ['old-source','foreign-object','missing-compiler-dependency','installed-code-change','executed-tool-change']:
        files=s.unzip(data);build=json.loads(files['producer/security/build.json']);snapshot=s.unzip(files['producer/security/inputs.zip'])
        if kind=='old-source':snapshot['source/wire_format.cc']=b'original vulnerable source'
        elif kind=='foreign-object':
            raw=bytearray(snapshot['library/liblibprotobuf.a']);offset=raw.index(b'\x7fELF')
            __import__('struct').pack_into('<H',raw,offset+18,183);snapshot['library/liblibprotobuf.a']=bytes(raw)
        elif kind=='missing-compiler-dependency':snapshot[build['fixedSourceCompiles'][0]['dependenciesPath']]=b'wrong source'
        elif kind=='executed-tool-change':
            path='scripts/New-GenericLinuxPreviewPackage.ps1'
            snapshot['executed/'+path]=b'forged packer with rehashed evidence'
            build['sourceInputs']=[s.row(snapshot['executed/'+r['path']],r['path']) if r['path']==path else r for r in build['sourceInputs']]
        else:
            raw=bytearray(snapshot['dnn/installed.so']);text=s.elf_sections(raw)['.text'];offset=raw.index(text);raw[offset]^=1
            snapshot['dnn/installed.so']=bytes(raw);build['installedDnnSha256']=s.sha(raw)
        changed_snapshot=s.zip_bytes(snapshot);build['archive']=s.row(changed_snapshot,'security/inputs.zip')
        build['files']=[s.row(b,p) for p,b in sorted(snapshot.items())]
        files['producer/security/inputs.zip']=changed_snapshot;files['producer/security/build.json']=(json.dumps(build)+'\n').encode()
        producer=json.loads(files['producer/producer.json']);producer['securityBuild']=s.row(files['producer/security/build.json'],'security/build.json')
        if kind=='executed-tool-change':producer['sourceInputs']=build['sourceInputs']
        files['producer/producer.json']=(json.dumps(producer)+'\n').encode()
        for distro in DISTROS:
            name='consumers/'+distro+'/execution.json';execution=json.loads(files[name]);execution['producerSha256']=s.sha(files['producer/producer.json']);files[name]=json.dumps(execution).encode()
        changed=s.zip_bytes(files);altered=copy.deepcopy(record);altered['evidenceArchive']=s.row(changed,altered['evidenceArchive']['path'])
        altered['retainedFiles']=[s.row(b,p) for p,b in sorted(files.items())]
        try:validate(altered,repo,changed)
        except ValueError:rejected+=1
        else:raise ValueError('Rehashed deep hosted Linux security substitution accepted: '+kind)
    print(f'HOSTED_LINUX_51_SECURITY_EVIDENCE_OK run={RUN} native_ctest=6 package_consumers=12 producer_probe_cases=18 fresh_probe_cases=54 negatives={rejected} publication=false')


if __name__=='__main__':main()
