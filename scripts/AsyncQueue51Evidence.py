"""Verify the actual old-package queue race and fixed-package ownership cohort."""
import argparse
import copy
import hashlib
import json
from pathlib import Path
import zipfile
from xml.etree import ElementTree as E
from AsyncQueue51History import (BASE,IMPLEMENTATION,PREFIX,MANAGED,OWN,LIMITS,require,
 canonical,sha,row,git,snapshot,current_sources,transition,prior_public)
from AsyncVideo51Evidence import unpack,MODERN,LEGACY

REFERENCE='packaging/video/async-file-5.1.0-evidence.json'
RACE='DropOldest_full_decision_cannot_race_a_consumer_claim'
BLOCKED='DropOldest_releases_dropped_frame_outside_the_consumer_lock'
COVERAGE=dict(unitCasesPerFramework=32,unitPlatforms=['windows','linux'],unitStressSessionsPerFramework=256,
 baselineCases=32,baselineFailures=1,controlledDropClaimRegressions=1,blockedDropDisposalChecks=1,
 managedFrameworks=15,modernFrameworks=7,legacyFrameworksExcluded=8,windowsPackageConsumers=4,
 nativeFrameValidations=624,nativeStressSessions=128,nativeExecutionPlatforms=['windows-x64'])

def trx(raw,failed=0):
    root=E.fromstring(raw);ns={'t':'http://microsoft.com/schemas/VisualStudio/TeamTest/2010'}
    counts=root.find('.//t:Counters',ns).attrib
    require(all(int(counts[k])==v for k,v in dict(total=32,executed=32,passed=32-failed,failed=failed,notExecuted=0).items()),
            'Exact thirty-two-case queue cohort required')
    rows=root.findall('.//t:UnitTestResult',ns)
    require(len(rows)==32 and all('AsyncVideoPrototypeTests.' in r.attrib['testName'] for r in rows),'Queue test cohort differs')
    require(all(r.attrib['outcome']==('Failed' if failed and RACE in r.attrib['testName'] else 'Passed') for r in rows),
            'Only the controlled drop/claim regression may fail in the original package')
    if failed:
        error=next(r for r in rows if r.attrib['outcome']=='Failed')
        require('[1, 2]' in ''.join(error.itertext()) and '[0, 2]' in ''.join(error.itertext()),'Original extra-drop output was not measured')
    names=sorted(r.attrib['testName'] for r in rows)
    require(sum(RACE in n for n in names)==sum(BLOCKED in n for n in names)==1,'Both queue race and blocked release cases required')
    return names
def validate(record,files,repo):
    require(record['schemaVersion']==1 and record['coverage']==COVERAGE,'Queue evidence coverage differs')
    history=transition(repo,record)
    require(record['files']==[row(n,b) for n,b in sorted(files.items())],'Queue proof inventory differs')
    for n in MANAGED:require(files['source/'+n]==canonical(prior_public(repo,n,(repo/n).read_bytes(),history.public_preview))==canonical(git(repo,'show',IMPLEMENTATION+':'+n)),
                            'Measured queue source differs')
    for n in OWN:require(files['review-tools/'+n]==canonical(prior_public(repo,n,(repo/n).read_bytes(),history.public_preview)),'Measured queue tools differ')
    before=trx(files['tests/before-package.trx'],1)
    for platform in ['windows','linux']:
        for tfm in ['net8.0','net10.0']:require(trx(files['tests/'+platform+'-'+tfm+'.trx'])==before,'Identical package test names required')
    raw=(repo/REFERENCE).read_bytes();prior=json.loads(raw)
    require(record['historicalReferences']==[row(REFERENCE,canonical(raw))] and canonical(raw)==canonical(git(repo,'show',BASE+':'+REFERENCE)),
            'Original async receipt must retain original bytes')
    prior_raw=(repo/prior['archive']['path']).read_bytes()
    require(row(prior['archive']['path'],prior_raw)==prior['archive'],'Original async proof archive differs')
    previous=unpack(prior_raw);old_package=previous['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg'];old_contents=unpack(old_package)
    old_api=old_contents['lib/net8.0/JYPPX.OpenCV.CSharp.API.dll']
    require(files['baseline/api.dll']==old_api and record['baselinePackage']==row('previous-managed.nupkg',old_package),
            'Counterfactual must use the retained original package assembly')
    baseline=json.loads(files['logs/baseline-package.json'])
    require(baseline['assemblySha256']==sha(old_api) and baseline['packageSha256']==sha(old_package) and
      baseline['producerCommit']==prior['implementationCommit'] and baseline['testSourceSha256']==sha(files['baseline/test-source.cs']) and
      canonical(files['baseline/test-source.cs'])==canonical(prior_public(repo,MANAGED[1],(repo/MANAGED[1]).read_bytes(),history.public_preview)),
      'Actual baseline package/test identity differs')
    require(files['baseline/tests.dll']==files['assemblies/net8.0/OpenCvSharp.Tests.dll'],'Old/new comparison must use the same compiled test assembly')
    package=files['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg'];contents=unpack(package)
    require(record['managedPackage']==row('package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',package),'Fixed managed package differs')
    nuspec=E.fromstring(contents['JYPPX.OpenCV.CSharp.API.nuspec']);ns={'n':nuspec.tag.split('}')[0][1:]};meta=nuspec.find('n:metadata',ns)
    require(meta.find('n:repository',ns).attrib['commit']==IMPLEMENTATION and meta.find('n:version',ns).text=='5.1.0',
            'Fixed package source/version differs')
    libraries={n.split('/')[1]:b for n,b in contents.items() if n.startswith('lib/') and n.endswith('.dll')}
    require(set(libraries)==set(MODERN+LEGACY) and all((b'AsyncVideoPrototype`1\x00' in data)==(tfm in MODERN) for tfm,data in libraries.items()),
            'All fifteen TFMs and the original legacy exclusion required')
    units=json.loads(files['logs/package-unit-execution.json'])
    require(len(units)==2 and {u['framework'] for u in units}=={'net8.0','net10.0'},'Two actual fixed-package unit executions required')
    for unit in units:
        tfm=unit['framework']
        require(unit['exitCode']==0 and unit['apiAssemblySha256']==sha(libraries[tfm])==sha(files['assemblies/'+tfm+'/JYPPX.OpenCV.CSharp.API.dll']) and
          unit['testAssemblySha256']==sha(files['assemblies/'+tfm+'/OpenCvSharp.Tests.dll']) and unit['testSourceSha256']==baseline['testSourceSha256'],
          'The test host must load the fixed package library and retained test bytes')
    require(b'MANAGED_API_BASELINE_OK assembly=JYPPX.OpenCV.CSharp.API types=647 members=7010 namespaces=41' in files['logs/api-baseline.log'],
            'Unchanged public API baseline check required')
    sbom_raw=files['spdx/managed.spdx.json'];sbom=json.loads(sbom_raw);pkg=sbom['packages'][0]
    require(record['candidateSpdx']==row('spdx/managed.spdx.json',sbom_raw) and IMPLEMENTATION in pkg['sourceInfo'] and
      pkg['checksums']==[dict(algorithm='SHA256',checksumValue=sha(package))],'Fixed package SPDX identity differs')
    inventory={r['fileName'][2:]:r for r in sbom['files']};require(set(inventory)==set(contents),'SPDX must cover every fixed package entry')
    hashes=[]
    for name,data in contents.items():
        h=hashlib.sha1(data).hexdigest();hashes.append(h)
        require({r['algorithm']:r['checksumValue'] for r in inventory[name]['checksums']}=={'SHA1':h,'SHA256':sha(data)},'SPDX file checksum differs')
    require(pkg['packageVerificationCode']['packageVerificationCodeValue']==hashlib.sha1(''.join(sorted(hashes)).encode()).hexdigest(),
            'SPDX package verification code differs')
    executions=json.loads(files['consumers/execution.json']);older=json.loads(previous['consumers/execution.json'])
    require(len(executions)==4 and {(c['profile'],c['framework']) for c in executions}=={(p,t) for p in ['full','mini'] for t in ['net8.0','net10.0']},
            'Four actual native package consumers required')
    for execution in executions:
        profile=execution['profile'];tfm=execution['framework'];name=profile+'-'+tfm
        out=json.loads(files['consumers/'+name+'/stdout.json']);old_out=json.loads(previous['consumers/'+name+'/stdout.json'])
        require(execution['buildExitCode']==execution['consumerExitCode']==0 and execution['outputs']==out and
          execution['nugetAudit']=='disabled-for-isolated-offline-feed','Actual consumer exit or audit scope differs')
        require(out['status']=='passed' and out['profile']==profile and out['packagedInternalPrototype'] is True and
          out['publicApiPromoted'] is False and out['nativeInterruptibilityProven'] is False and out['apiSha256']==sha(libraries[tfm]),
          'Fixed-package consumer identity/scope differs')
        old_native={n['path'].replace('\\','/').split('/')[-1]:n['sha256'] for n in old_out['native']}
        require({n['path'].replace('\\','/').split('/')[-1]:n['sha256'] for n in out['native']}==old_native and len(out['native'])==len(old_native),
                'Original hosted native bytes must remain exact')
        base=execution['command'][1].replace('\\','/').rsplit('/',1)[0]+'/runtimes/win-x64/native/'
        require(all(n['path'].replace('\\','/').startswith(base) for n in out['native']),'Consumer library loaded outside its output')
        older_execution=next(c for c in older if c['profile']==profile and c['framework']==tfm)
        old_cache=[c['sha256'] for c in older_execution['cachedArchives'] if 'runtime.' in c['path']]
        require(sorted(c['sha256'] for c in execution['cachedArchives'])==sorted(old_cache+[sha(package)]),'Isolated consumer cache package differs')
        require(out['fixtureSha256']==sha(previous['fixtures/eight-frames.avi']) and len(out['rows'])==4,'Same actual video fixture required')
        for i,(policy,ids) in enumerate([('Block',list(range(8))),('DropOldest',[6,7]),('DropNewest',[0,1])]):
            case=out['rows'][i]
            require(case['policy']==policy and case['Produced']==8 and case['Yielded']==len(ids) and case['Dropped']==8-len(ids) and
              case['Discarded']==0 and case['reason']=='NoFrame' and case['ownershipSurvivedCaptureDisposal'] is True and
              [f['Index'] for f in case['frames']]==ids,'Native queue policy and ownership differ')
            require([(f['Index'],f['pixelSha256']) for f in case['frames']]==[(f['Index'],f['pixelSha256']) for f in old_out['rows'][i]['frames']],
                    'Native output pixels differ from the retained fixed-input measurement')
        require(out['rows'][3]==dict(stressSessions=32,earlyStops=16,completeReads=16,frameValidations=144),'Native stress coverage differs')

def collect(repo,root):
    require(not (repo/(PREFIX+'-evidence.json')).exists(),'Preserve accepted queue measurements')
    files={}
    for platform in ['windows','linux']:
        for tfm in ['net8.0','net10.0']:
            path=('windows-package-tests/' if platform=='windows' else 'linux-tests/')+tfm+'/queue.trx'
            files['tests/'+platform+'-'+tfm+'.trx']=(root/path).read_bytes()
            log=('package-tests-'+tfm+'.log') if platform=='windows' else ('tests-linux-'+tfm+'.log')
            files['logs/'+platform+'-'+tfm+'.log']=(root/log).read_bytes()
    for tfm in ['net8.0','net10.0']:
        for name in ['JYPPX.OpenCV.CSharp.API.dll','OpenCvSharp.Tests.dll']:
            files['assemblies/'+tfm+'/'+name]=(root/'after-build/bin/OpenCvSharp.Tests'/('release_'+tfm)/name).read_bytes()
    mapping={'tests/before-package.trx':'before-package/before.trx','logs/before-package.log':'before-package.log',
      'baseline/api.dll':'baseline-api.dll','baseline/tests.dll':'before-build/bin/OpenCvSharp.Tests/release_net8.0/OpenCvSharp.Tests.dll',
      'logs/baseline-package.json':'baseline-package.json','logs/package-unit-execution.json':'package-unit-execution.json',
      'logs/pack.log':'pack.log','logs/api-baseline.log':'api-baseline.log','logs/spdx.log':'spdx.log',
      'spdx/managed.spdx.json':'spdx/managed.spdx.json','consumers/execution.json':'package-consumers.json'}
    for name,path in mapping.items():files[name]=(root/path).read_bytes()
    files['baseline/test-source.cs']=(repo/MANAGED[1]).read_bytes()
    for profile in ['full','mini']:
        for tfm in ['net8.0','net10.0']:
            name=profile+'-'+tfm
            for target,source in [('stdout.json','consumer-'+name+'.stdout.json'),('stderr.log','consumer-'+name+'.stderr.log'),
              ('build.log','consumer-build-'+name+'.log')]:files['consumers/'+name+'/'+target]=(root/source).read_bytes()
    for n in MANAGED:files['source/'+n]=canonical((repo/n).read_bytes())
    for n in OWN:files['review-tools/'+n]=canonical((repo/n).read_bytes())
    package=(root/'packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg').read_bytes();files['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg']=package
    prior=json.loads((repo/REFERENCE).read_bytes())
    old_package=unpack((repo/prior['archive']['path']).read_bytes())['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg']
    record=dict(schemaVersion=1,status='verified-internal-async-drop-claim-serialization',baselineCommit=BASE,implementationCommit=IMPLEMENTATION,
      managedSourceSet=snapshot(current_sources(repo)),managedPackage=row('package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',package),
      baselinePackage=row('previous-managed.nupkg',old_package),candidateSpdx=row('spdx/managed.spdx.json',files['spdx/managed.spdx.json']),
      historicalReferences=[row(REFERENCE,canonical((repo/REFERENCE).read_bytes()))],generatorInputs=[row(n,canonical((repo/n).read_bytes())) for n in OWN],
      files=[row(n,b) for n,b in sorted(files.items())],coverage=COVERAGE,limits=LIMITS)
    validate(record,files,repo)
    path=repo/(PREFIX+'/evidence.zip');path.parent.mkdir(parents=True,exist_ok=True)
    with zipfile.ZipFile(path,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as z:
        for name,data in sorted(files.items()):
            entry=zipfile.ZipInfo(name,(2000,1,1,0,0,0));entry.compress_type=zipfile.ZIP_DEFLATED;z.writestr(entry,data)
    record['archive']=row(PREFIX+'/evidence.zip',path.read_bytes())
    (repo/(PREFIX+'-evidence.json')).write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')
def check(repo):
    record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes());raw=(repo/record['archive']['path']).read_bytes()
    require(row(record['archive']['path'],raw)==record['archive'],'Queue archive digest differs')
    files=unpack(raw);validate(record,files,repo);negative=0
    def reject(action):
        nonlocal negative
        r=copy.deepcopy(record);f=copy.deepcopy(files);action(r,f);r['files']=[row(n,b) for n,b in sorted(f.items())]
        try:validate(r,f,repo)
        except (ValueError,KeyError,TypeError,E.ParseError):negative+=1;return
        raise ValueError('Queue semantic negative fixture was accepted')
    for key in LIMITS:reject(lambda r,f,k=key:r['limits'].__setitem__(k,True))
    reject(lambda r,f:r['coverage'].__setitem__('baselineFailures',0))
    reject(lambda r,f:r['coverage'].__setitem__('nativeExecutionPlatforms',['linux-x64']))
    reject(lambda r,f:r['managedPackage'].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['baselinePackage'].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['candidateSpdx'].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['historicalReferences'][0].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['generatorInputs'][0].__setitem__('sha256','0'*64))
    for n in MANAGED:reject(lambda r,f,name=n:f.__setitem__('source/'+name,f['source/'+name]+b'\n// drift\n'))
    reject(lambda r,f:f.__setitem__('baseline/tests.dll',b'wrong-test-harness'))
    reject(lambda r,f:f.__setitem__('baseline/api.dll',f['assemblies/net8.0/JYPPX.OpenCV.CSharp.API.dll']))
    for p in ['windows','linux']:
        for t in ['net8.0','net10.0']:reject(lambda r,f,n='tests/'+p+'-'+t+'.trx':f.__setitem__(n,f[n].replace(b'passed="32"',b'passed="31"')))
    reject(lambda r,f:f.__setitem__('tests/before-package.trx',f['tests/before-package.trx'].replace(b'failed="1"',b'failed="0"')))
    def consumer(r,f,kind):
        values=json.loads(f['consumers/execution.json']);out=values[0]['outputs']
        if kind=='drop':out['rows'][1]['Dropped']=5
        elif kind=='native':out['native'][0]['sha256']='0'*64
        elif kind=='public':out['publicApiPromoted']=True
        elif kind=='eof':out['rows'][0]['reason']='Eof'
        elif kind=='stress':out['rows'][3]['stressSessions']=0
        elif kind=='pixels':out['rows'][0]['frames'][0]['pixelSha256']='0'*64
        else:values[0]['cachedArchives'][0]['sha256']='0'*64
        f['consumers/full-net8.0/stdout.json']=json.dumps(out).encode();f['consumers/execution.json']=json.dumps(values).encode()
    for kind in ['drop','native','public','eof','stress','pixels','cache']:reject(lambda r,f,k=kind:consumer(r,f,k))
    print('ASYNC_QUEUE_51_EVIDENCE_OK before_failed=1 package_unit_cases_per_tfm=32 unit_platforms=2 consumers=4 native_frames=624 negative_fixtures='+str(negative)+' public_promoted=false native_rebuilt=false')
if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--repository-root',type=Path,required=True);p.add_argument('--collect',type=Path)
    a=p.parse_args();repo=a.repository_root.resolve()
    if a.collect:collect(repo,a.collect.resolve())
    check(repo)
