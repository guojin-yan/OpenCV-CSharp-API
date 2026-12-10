"""Verify the bounded public CV_MJPEG file preview and its exact package consumers."""
import argparse
import copy
import hashlib
import json
from pathlib import Path
import zipfile
from xml.etree import ElementTree as E
from AsyncPublic51History import (BASE, IMPLEMENTATION, PREFIX, MANAGED, BASELINES, OWN, LIMITS,
    require, canonical, sha, row, git, snapshot, current_sources, transition, prior_linux)
from AsyncVideo51Evidence import unpack, MODERN, LEGACY

REFERENCE = 'packaging/video/async-queue-5.1.0-evidence.json'
RUNTIMES = dict(zip(MODERN, ['3.1.32','5.0.17','6.0.36','7.0.20','8.0.31','9.0.20','10.0.12']))
PUBLIC = ['VideoFileFrameReader','VideoFrame','VideoFrameReaderOptions','VideoFrameReadException',
          'VideoFrameEndReason','VideoFrameQueuePolicy']
COVERAGE = dict(unitCasesPerFramework=57, publicAndCountedCases=25, queueCases=32,
    unitPlatforms=['windows','linux'], managedFrameworks=15, modernFrameworks=7,
    legacyFrameworksExcluded=8, windowsPackageConsumers=14, nativeFrameValidations=2184,
    nativeStressSessions=448, nativeExecutionPlatforms=['windows-x64'],
    nativeCorruptFileChecks=14, preCancelledTokenChecks=14, addedPublicTypes=6, addedPublicMembers=34)


def trx(raw):
    root = E.fromstring(raw); ns = {'t':'http://microsoft.com/schemas/VisualStudio/TeamTest/2010'}
    counts = root.find('.//t:Counters', ns).attrib
    require(all(int(counts[k]) == v for k,v in dict(total=57,executed=57,passed=57,failed=0,notExecuted=0).items()),
            'Exact fifty-seven-case package cohort required')
    rows = root.findall('.//t:UnitTestResult', ns)
    require(len(rows)==57 and all(r.attrib['outcome']=='Passed' for r in rows), 'All cases must actually pass')
    names = sorted(r.attrib['testName'] for r in rows)
    require(sum('VideoFileFrameReaderTests.' in n for n in names)==25 and
            sum('AsyncVideoPrototypeTests.' in n for n in names)==32, 'Public/queue cohort differs')
    # xUnit uses the OS culture's Infinity symbol in theory display names;
    # retain raw TRX and compare its stable IDs plus this exact numeric spelling.
    return sorted((r.attrib['testId'], r.attrib['testName'].replace('\u221e','Infinity')) for r in rows)


def validate(record, files, repo):
    require(record['schemaVersion']==1 and record['coverage']==COVERAGE, 'Public preview coverage differs')
    history=transition(repo, record)
    require(record['files']==[row(n,b) for n,b in sorted(files.items())], 'Public proof inventory differs')
    for n in MANAGED+BASELINES:
        require(files['source/'+n]==canonical(prior_linux(repo,n,(repo/n).read_bytes(),history.linux_preview))==canonical(git(repo,'show',IMPLEMENTATION+':'+n)),
                'Measured public implementation/API source differs')
    for n in OWN:
        require(files['review-tools/'+n]==canonical(prior_linux(repo,n,(repo/n).read_bytes(),history.linux_preview)), 'Measured public review input differs: '+n)
    prior_raw=(repo/REFERENCE).read_bytes(); prior=json.loads(prior_raw)
    require(record['historicalReferences']==[row(REFERENCE,canonical(prior_raw))] and
            canonical(prior_raw)==canonical(git(repo,'show',BASE+':'+REFERENCE)), 'Original queue receipt changed')
    archive=(repo/prior['archive']['path']).read_bytes()
    require(row(prior['archive']['path'],archive)==prior['archive'], 'Original queue archive changed')
    previous=unpack(archive)
    package=files['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg']; contents=unpack(package)
    require(record['managedPackage']==row('package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',package), 'Managed package differs')
    nuspec=E.fromstring(contents['JYPPX.OpenCV.CSharp.API.nuspec']); ns={'n':nuspec.tag.split('}')[0][1:]}
    meta=nuspec.find('n:metadata',ns)
    require(meta.find('n:repository',ns).attrib['commit']==IMPLEMENTATION and meta.find('n:version',ns).text=='5.1.0',
            'Public package producer/version differs')
    libraries={n.split('/')[1]:b for n,b in contents.items() if n.startswith('lib/') and n.endswith('.dll')}
    require(set(libraries)==set(MODERN+LEGACY), 'All fifteen managed TFMs required')
    for tfm,data in libraries.items():
        require(all((name.encode()+b'\0' in data)==(tfm in MODERN) for name in PUBLIC),
                'Public async preview must be present on seven modern TFMs and absent on eight legacy TFMs')
    names=None
    for platform in ['windows','linux']:
        for tfm in ['net8.0','net10.0']:
            observed=trx(files['tests/'+platform+'-'+tfm+'.trx'])
            if names is None:names=observed
            require(observed==names, 'Identical Windows/Linux .NET8/10 package test cohort required')
    units=json.loads(files['logs/package-unit-execution.json'])
    require(len(units)==2 and {u['framework'] for u in units}=={'net8.0','net10.0'}, 'Both package unit executions required')
    for u in units:
        tfm=u['framework']
        require(u['packageSha256']==sha(package) and
                u['apiAssemblySha256']==sha(libraries[tfm])==sha(files['assemblies/'+tfm+'/JYPPX.OpenCV.CSharp.API.dll']) and
                u['testAssemblySha256']==sha(files['assemblies/'+tfm+'/OpenCvSharp.Tests.dll']) and
                len(u['executions'])==2 and {e['platform'] for e in u['executions']}=={'windows','linux'} and
                all(e['exitCode']==0 for e in u['executions']), 'Test host must load the actual public package DLL')
    signatures=lambda raw:[n for n in raw.decode().splitlines() if n.startswith(('TYPE|','MEMBER|'))]
    old=signatures(canonical(git(repo,'show',BASE+':'+BASELINES[0])))
    current=signatures(files['source/'+BASELINES[0]]); added=sorted(set(current)-set(old))
    review=json.loads(files['api/additive-review.json'])
    require(not set(old)-set(current) and review['removed']==[] and review['added']==added and
            sum(n.startswith('TYPE|') for n in added)==review['addedTypes']==6 and
            sum(n.startswith('MEMBER|') for n in added)==review['addedMembers']==34 and
            review['baselineCommit']==BASE and review['status']=='verified-additive-preview-api', 'Exact additive API review required')
    require(all(any('|JYPPX.OpenCvSharp.VideoIO.'+n+'|' in s for s in added if s.startswith('TYPE|')) for n in PUBLIC),
            'Only the reviewed six public preview types may be added')
    summary=json.loads(files['source/'+BASELINES[1]])
    require((summary['typeCount'],summary['memberCount'],summary['namespaceCount'])==(653,7044,41) and
            summary['baselineSha256']==sha(files['source/'+BASELINES[0]]) and
            b'types=653 members=7044 namespaces=41' in files['logs/api-baseline.log'], 'Current public API baseline differs')
    sbom_raw=files['spdx/managed.spdx.json']; sbom=json.loads(sbom_raw); pkg=sbom['packages'][0]
    require(record['candidateSpdx']==row('spdx/managed.spdx.json',sbom_raw) and IMPLEMENTATION in pkg['sourceInfo'] and
            pkg['checksums']==[dict(algorithm='SHA256',checksumValue=sha(package))], 'Candidate SPDX package/source differs')
    inventory={r['fileName'][2:]:r for r in sbom['files']}; require(set(inventory)==set(contents), 'SPDX must cover every package entry')
    hashes=[]
    for name,data in contents.items():
        h=hashlib.sha1(data).hexdigest(); hashes.append(h)
        require({r['algorithm']:r['checksumValue'] for r in inventory[name]['checksums']}=={'SHA1':h,'SHA256':sha(data)}, 'SPDX entry differs')
    require(pkg['packageVerificationCode']['packageVerificationCodeValue']==hashlib.sha1(''.join(sorted(hashes)).encode()).hexdigest(),
            'SPDX verification code differs')
    original=files['fixtures/eight-frames.avi']; broken=files['fixtures/bad-second-frame.avi']
    require(original==unpack((repo/json.loads((repo/'packaging/video/async-file-5.1.0-evidence.json').read_bytes())['archive']['path']).read_bytes())['fixtures/eight-frames.avi'],
            'Original independently decoded fixture must remain exact')
    mutation=json.loads(files['fixtures/mutation.json']); offset=mutation['payloadOffset']; size=mutation['payloadBytes']
    require(len(original)==len(broken)==9832 and sha(original)==mutation['originalSha256'] and sha(broken)==mutation['mutatedSha256'] and
            mutation['alteredFrameIndex']==1 and size==704 and offset==4828 and mutation['containerAndIndexBytesUnchanged'] is True and
            original[:offset]==broken[:offset] and original[offset+size:]==broken[offset+size:] and broken[offset:offset+size]==bytes(size),
            'Corruption must change only the second indexed JPEG payload')
    independent=json.loads(files['fixtures/independent-corruption.json'])
    require(independent['status']=='passed' and independent['originalSha256']==sha(original) and independent['mutatedSha256']==sha(broken) and
            independent['originalSecondJpegDecoded'] is True and independent['mutatedSecondJpegRejected'] is True, 'Independent corruption check required')
    executions=json.loads(files['consumers/execution.json'])
    require(len(executions)==14 and {(e['profile'],e['framework']) for e in executions}=={(p,t) for p in ['full','mini'] for t in MODERN},
            'Fourteen actual public-only package consumers required')
    old_executions=json.loads(previous['consumers/execution.json'])
    for e in executions:
        profile=e['profile']; tfm=e['framework']; name=profile+'-'+tfm; out=json.loads(files['consumers/'+name+'/stdout.json'])
        config=json.loads(files['consumers/'+name+'/runtimeconfig.json'])['runtimeOptions']
        require(e['buildExitCode']==e['consumerExitCode']==0 and e['outputs']==out and out['status']=='passed' and out['profile']==profile and
                out['consumerAssemblyName']=='AsyncFilePreviewConsumer' and out['publicFilePreview'] is True and
                out['stableApiPromoted'] is False and out['nativeInterruptibilityProven'] is False and
                out['runtimeVersion']==RUNTIMES[tfm] and config['rollForward']=='Disable' and config['tfm']==tfm and
                config['framework']['version']==RUNTIMES[tfm] and out['apiSha256']==sha(libraries[tfm]), 'Actual public consumer/runtime identity differs')
        require(e['nugetAudit']=='disabled-for-isolated-offline-feed', 'Isolated feed audit scope differs')
        old_native=next(c for c in old_executions if c['profile']==profile)['outputs']['native']
        native_map=lambda values:{n['path'].replace('\\','/').split('/')[-1]:n['sha256'] for n in values}
        require(native_map(out['native'])==native_map(old_native) and len(out['native'])==len(old_native), 'Original hosted native bytes must remain exact')
        base=e['command'][1].replace('\\','/').rsplit('/',1)[0]+'/runtimes/win-x64/native/'
        require(all(n['path'].replace('\\','/').startswith(base) for n in out['native']), 'Native loaded outside consumer output')
        old_cache=next(c for c in old_executions if c['profile']==profile)['cachedArchives']
        require(sorted(c['sha256'] for c in e['cachedArchives'])==sorted([c['sha256'] for c in old_cache if 'runtime.' in c['path']]+[sha(package)]),
                'Public consumer isolated cache differs')
        require(out['fixtureSha256']==sha(original) and len(out['rows'])==6, 'Public consumer fixture/case coverage differs')
        old_out=next(c for c in old_executions if c['profile']==profile)['outputs']
        for i,(policy,ids) in enumerate([('Block',list(range(8))),('DropOldest',[6,7]),('DropNewest',[0,1])]):
            case=out['rows'][i]
            require(case['policy']==policy and case['ProducedFrames']==8 and case['YieldedFrames']==len(ids) and
                    case['DroppedFrames']==8-len(ids) and case['DiscardedFrames']==0 and case['reason']=='Eof' and
                    case['ownershipSurvivedCaptureDisposal'] is True and [f['Index'] for f in case['frames']]==ids,
                    'Public queue policy, indexed EOF or external ownership differs')
            require([(f['Index'],f['pixelSha256']) for f in case['frames']]==[(f['Index'],f['pixelSha256']) for f in old_out['rows'][i]['frames']],
                    'Public preview output pixels differ from original native measurement')
        require(out['rows'][3]==dict(stressSessions=32,earlyStops=16,completeReads=16,frameValidations=144), 'Public stress coverage differs')
        corrupt=out['rows'][4]
        require(corrupt['corruptedFrameFailure']=='JYPPX.OpenCvSharp.VideoIO.VideoFrameReadException' and corrupt['reason']=='DecodeError' and
                corrupt['firstFramesDelivered'] in [0,1] and corrupt['fixtureSha256']==sha(broken) and corrupt['cleanupComplete'] is True,
                'Indexed corruption must raise DecodeError, never EOF')
        require(out['rows'][5]==dict(preCancelled=True,tokenIdentityPreserved=True,framesProduced=0), 'Pre-cancelled token/cleanup differs')


def collect(repo, root):
    require(not (repo/(PREFIX+'-evidence.json')).exists(), 'Preserve accepted public measurements')
    files={}
    for platform in ['windows','linux']:
        for tfm in ['net8.0','net10.0']:
            folder='package-tests/' if platform=='windows' else 'linux-package-tests/'
            files['tests/'+platform+'-'+tfm+'.trx']=(root/folder/tfm/'public.trx').read_bytes()
            files['logs/'+platform+'-'+tfm+'.log']=(root/('package-tests-'+platform+'-'+tfm+'.log')).read_bytes()
    for tfm in ['net8.0','net10.0']:
        for name in ['JYPPX.OpenCV.CSharp.API.dll','OpenCvSharp.Tests.dll']:
            files['assemblies/'+tfm+'/'+name]=(root/'test-build/bin/OpenCvSharp.Tests'/('release_'+tfm)/name).read_bytes()
    for dest,source in {'logs/package-unit-execution.json':'package-unit-execution.json','logs/pack.log':'pack.log',
            'logs/api-baseline.log':'api-baseline.log','logs/spdx.log':'spdx.log','spdx/managed.spdx.json':'spdx/managed.spdx.json',
            'api/additive-review.json':'api-additive-review.json','consumers/execution.json':'package-consumers.json',
            'fixtures/eight-frames.avi':'fixtures/eight-frames.avi','fixtures/bad-second-frame.avi':'fixtures/bad-second-frame.avi',
            'fixtures/mutation.json':'fixtures/mutation.json','fixtures/independent-corruption.json':'fixtures/independent-corruption.json',
            'logs/run-consumers.py':'run-consumers.py','logs/run-package-tests.py':'run-package-tests.py'}.items():
        files[dest]=(root/source).read_bytes()
    for profile in ['full','mini']:
        for tfm in MODERN:
            name=profile+'-'+tfm
            for dest,source in [('stdout.json','consumer-'+name+'.stdout.json'),('stderr.log','consumer-'+name+'.stderr.log'),
                    ('build.log','consumer-build-'+name+'.log'),('runtimeconfig.json','runtimeconfig-'+name+'.json')]:
                files['consumers/'+name+'/'+dest]=(root/source).read_bytes()
    for attempt in ['consumer-attempt1','consumer-attempt2','consumer-attempt3']:
        for path in sorted((root/attempt).rglob('*')):
            if path.is_file():files['diagnostics/'+attempt+'/'+path.relative_to(root/attempt).as_posix()]=path.read_bytes()
    for n in MANAGED+BASELINES:files['source/'+n]=canonical((repo/n).read_bytes())
    for n in OWN:files['review-tools/'+n]=canonical((repo/n).read_bytes())
    package=(root/'packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg').read_bytes()
    files['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg']=package
    record=dict(schemaVersion=1,status='verified-public-cv-mjpeg-file-preview',baselineCommit=BASE,implementationCommit=IMPLEMENTATION,
        managedSourceSet=snapshot(current_sources(repo)),managedPackage=row('package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',package),
        candidateSpdx=row('spdx/managed.spdx.json',files['spdx/managed.spdx.json']),
        historicalReferences=[row(REFERENCE,canonical((repo/REFERENCE).read_bytes()))],
        generatorInputs=[row(n,canonical((repo/n).read_bytes())) for n in OWN],files=[row(n,b) for n,b in sorted(files.items())],coverage=COVERAGE,limits=LIMITS)
    validate(record,files,repo)
    path=repo/(PREFIX+'/evidence.zip');path.parent.mkdir(parents=True,exist_ok=True)
    with zipfile.ZipFile(path,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as z:
        for name,data in sorted(files.items()):
            entry=zipfile.ZipInfo(name,(2000,1,1,0,0,0));entry.compress_type=zipfile.ZIP_DEFLATED;z.writestr(entry,data)
    record['archive']=row(PREFIX+'/evidence.zip',path.read_bytes())
    (repo/(PREFIX+'-evidence.json')).write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')


def check(repo):
    record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes()); raw=(repo/record['archive']['path']).read_bytes()
    require(row(record['archive']['path'],raw)==record['archive'], 'Public preview archive digest differs')
    files=unpack(raw);validate(record,files,repo);negative=0
    def reject(action):
        nonlocal negative
        r=copy.deepcopy(record);f=copy.deepcopy(files);action(r,f);r['files']=[row(n,b) for n,b in sorted(f.items())]
        try:validate(r,f,repo)
        except (ValueError,KeyError,TypeError,E.ParseError):negative+=1;return
        raise ValueError('Public preview semantic negative fixture accepted')
    for key in LIMITS:reject(lambda r,f,k=key:r['limits'].__setitem__(k,True))
    for key in ['managedPackage','candidateSpdx']:reject(lambda r,f,k=key:r[k].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['coverage'].__setitem__('windowsPackageConsumers',4))
    reject(lambda r,f:r['historicalReferences'][0].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['generatorInputs'][0].__setitem__('sha256','0'*64))
    for n in MANAGED+BASELINES:reject(lambda r,f,name=n:f.__setitem__('source/'+name,f['source/'+name]+b'\n// drift\n'))
    for platform in ['windows','linux']:
        for tfm in ['net8.0','net10.0']:
            reject(lambda r,f,n='tests/'+platform+'-'+tfm+'.trx':f.__setitem__(n,f[n].replace(b'passed="57"',b'passed="56"')))
    reject(lambda r,f:f.__setitem__('fixtures/bad-second-frame.avi',f['fixtures/eight-frames.avi']))
    def consumer(r,f,kind):
        values=json.loads(f['consumers/execution.json']);out=values[0]['outputs']
        if kind=='eof':out['rows'][4]['reason']='Eof'
        elif kind=='public':out['publicFilePreview']=False
        elif kind=='stable':out['stableApiPromoted']=True
        elif kind=='assembly':out['consumerAssemblyName']='OpenCvSharp.Tests'
        elif kind=='runtime':out['runtimeVersion']='10.0.12'
        elif kind=='native':out['native'][0]['sha256']='0'*64
        elif kind=='pixels':out['rows'][0]['frames'][0]['pixelSha256']='0'*64
        elif kind=='drop':out['rows'][1]['DroppedFrames']=5
        elif kind=='stress':out['rows'][3]['stressSessions']=0
        elif kind=='cancel':out['rows'][5]['tokenIdentityPreserved']=False
        else:values[0]['cachedArchives'][0]['sha256']='0'*64
        f['consumers/full-netcoreapp3.1/stdout.json']=json.dumps(out).encode();f['consumers/execution.json']=json.dumps(values).encode()
    for kind in ['eof','public','stable','assembly','runtime','native','pixels','drop','stress','cancel','cache']:
        reject(lambda r,f,k=kind:consumer(r,f,k))
    def runtime(r,f):
        n='consumers/full-netcoreapp3.1/runtimeconfig.json';value=json.loads(f[n]);value['runtimeOptions']['rollForward']='Major';f[n]=json.dumps(value).encode()
    reject(runtime)
    print('ASYNC_PUBLIC_51_EVIDENCE_OK package_cases_per_tfm=57 unit_platforms=2 consumers=14 native_frames=2184 negative_fixtures='+str(negative)+' public_preview=true stable_promoted=false native_rebuilt=false')


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--repository-root',type=Path,required=True);p.add_argument('--collect',type=Path)
    a=p.parse_args();repo=a.repository_root.resolve()
    if a.collect:collect(repo,a.collect.resolve())
    check(repo)
