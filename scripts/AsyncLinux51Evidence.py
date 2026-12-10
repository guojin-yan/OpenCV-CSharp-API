"""Verify actual public file-reader execution with the original Linux native packages."""
import argparse,copy,io,json,zipfile
from functools import lru_cache
from pathlib import Path
from AsyncLinux51History import (BASE,IMPLEMENTATION,MANAGED_IMPLEMENTATION,PREFIX,CONSUMER,OWN,LIMITS,
 PUBLIC_REFERENCE,NATIVE_REFERENCE,canonical,sha,row,git,snapshot,current_sources,transition,require)

COVERAGE=dict(nativePlatforms=['linux-x64'],operatingSystems=['Ubuntu 22.04.5 LTS'],
 nativeFrameworks=['net8.0','net10.0'],nativeProfiles=['full','mini'],nativeBackend='CV_MJPEG',
 consumers=4,nativeFrameValidations=624,nativeStressSessions=128,corruptDecodeChecks=4,
 preCancelledChecks=4,loadedNativeFiles=50,isolatedCacheArchives=8,managedFrameworksRetained=15,
 modernFrameworksRetained=7,legacyFrameworksExcluded=8,managedPublicTypes=653,managedPublicMembers=7044,nativeAbiVersion=1)
RUNTIMES={'net8.0':'8.0.34','net10.0':'10.0.12'}

@lru_cache(maxsize=4)
def unpack(raw):
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        require(z.testzip() is None and len(z.namelist())==len(set(z.namelist())),'Unique CRC-valid proof entries required')
        return {n:z.read(n) for n in z.namelist() if not n.endswith('/')}

def original(repo,path):
    raw=(repo/path).read_bytes();record=json.loads(raw);archive=(repo/record['archive']['path']).read_bytes()
    require(canonical(raw)==canonical(git(repo,'show',BASE+':'+path)) and
            row(record['archive']['path'],archive)==record['archive'],'Original measured receipt/archive identity differs')
    return record,unpack(archive)

def validate(record,files,repo):
    require(record['schemaVersion']==1 and record['coverage']==COVERAGE,'Linux native coverage differs')
    history=transition(repo,record)
    require(record['files']==[row(n,b) for n,b in sorted(files.items())],'Linux proof inventory differs')
    require(record['historicalReferences']==[row(n,canonical((repo/n).read_bytes())) for n in [PUBLIC_REFERENCE,NATIVE_REFERENCE]],
            'Both original public/native receipts are required')
    from DnnClassification51History import previous as prior_classification
    for n in OWN:require(files['review-tools/'+n]==canonical(prior_classification(repo,n,(repo/n).read_bytes(),history.classification)),'Current Linux review tool differs: '+n)
    for n in CONSUMER:require(files['source/'+n]==canonical((repo/n).read_bytes())==canonical(git(repo,'show',IMPLEMENTATION+':'+n)),
                             'Executed Linux consumer source differs')
    public,public_files=original(repo,PUBLIC_REFERENCE);native,native_files=original(repo,NATIVE_REFERENCE)
    package=public_files['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg'];managed=unpack(package)
    require(record['managedPackage']==public['managedPackage'] and record['managedImplementationCommit']==public['implementationCommit'],
            'Linux must use the original public preview package, without rebuilding it')
    require(files['spdx/managed.spdx.json']==public_files['spdx/managed.spdx.json'],'Original managed candidate SPDX must remain exact')
    native_packages=json.loads(native_files['linux/packages.json'])['packages']
    wanted=[dict(packageId=p['packageId'],packageVersion=p['packageVersion'],profile=p['profile'],bytes=p['bytes'],sha256=p['sha256']) for p in native_packages]
    require(record['nativePackages']==wanted and native['buildBaseCommit']=='848854416a20954645a02cc3a51d0f3ac5ed04a4' and
            native['worktreeChangesIncluded'] is True,'Original Linux build inputs/package identity must remain explicit')
    for p in native_packages:
        name=p['packageId']+'.'+p['packageVersion']+'.nupkg.spdx.json'
        require(files['spdx/'+p['profile']+'.spdx.json']==native_files['linux/spdx/'+name],'Original Linux candidate SPDX changed')
        spdx=json.loads(files['spdx/'+p['profile']+'.spdx.json'])
        require(spdx['packages'][0]['checksums']==[dict(algorithm='SHA256',checksumValue=p['sha256'])], 'Native SPDX/archive binding differs')
    for n in ['eight-frames.avi','bad-second-frame.avi','mutation.json','independent-corruption.json']:
        require(files['fixtures/'+n]==public_files['fixtures/'+n],'Identical original/corrupt fixture required')
    executions=json.loads(files['consumers/execution.json']);older=json.loads(public_files['consumers/execution.json'])
    require(len(executions)==4 and {(e['profile'],e['framework']) for e in executions}=={(p,t) for p in ['full','mini'] for t in RUNTIMES},
            'Four actual Full/Mini .NET8/10 native Linux consumers required')
    native_count=0
    for execution in executions:
        profile=execution['profile'];tfm=execution['framework'];label=profile+'-'+tfm
        output=json.loads(files['consumers/'+label+'/stdout.json']);config=json.loads(files['consumers/'+label+'/runtimeconfig.json'])['runtimeOptions']
        require(execution['outputs']==output and execution['executionSourceCommit']==IMPLEMENTATION and execution['buildExitCode']==execution['consumerExitCode']==0 and
                execution['nugetAudit']=='disabled-for-isolated-offline-feed','Actual native consumer command/exit/source differs')
        require(output['status']=='passed' and output['profile']==profile and output['publicFilePreview'] is True and output['stableApiPromoted'] is False and
                output['nativeInterruptibilityProven'] is False and output['operatingSystem']=='Ubuntu 22.04.5 LTS' and output['processArchitecture']=='X64' and
                output['nativeOpenCvVersion']=='5.1.0' and output['nativeAbiVersion']==1 and output['runtimeVersion']==RUNTIMES[tfm],
                'Actual Linux native OpenCV/ABI/CLR/OS identity or scope differs')
        require(config['tfm']==tfm and config['rollForward']=='Disable' and config['framework']['version']==RUNTIMES[tfm], 'Exact installed Linux runtime required')
        binary=files['consumers/'+label+'/consumer.dll']
        require(output['consumerAssemblyName']=='AsyncLinuxFilePreviewConsumer' and output['consumerAssemblySha256']==sha(binary)==execution['consumerAssembly']['sha256'] and
                execution['consumerAssembly']['bytes']==len(binary),'Ordinary public application assembly identity differs')
        require(output['apiSha256']==sha(managed['lib/'+tfm+'/JYPPX.OpenCV.CSharp.API.dll']) and
                files['consumers/'+label+'/stderr.log']==b'', 'Actual API package binding or native stderr differs')
        native_package=next(p for p in native_packages if p['profile']==profile)
        require(sorted(v['sha256'] for v in execution['cachedArchives'])==sorted([sha(package),native_package['sha256']]) and len(execution['cachedArchives'])==2,
                'Fresh isolated cache must contain the original managed and matching Linux runtime archive')
        modules=output['native'];expected_count=18 if profile=='full' else 7;native_count+=len(modules)
        require(len(modules)==expected_count and len({m['path'] for m in modules})==expected_count,'Exact loaded Linux native module cohort differs')
        entries={Path(p['path']).name:p for p in native_package['entries'] if p['path'].startswith('runtimes/linux-x64/native/')}
        run=execution['command'];require(run[:6]==['docker','exec','-w','/evidence','opencv51-async-linux-validation','dotnet'],'Actual Linux native execution command differs')
        prefix=run[6].rsplit('/',1)[0]+'/'
        for module in modules:
            name=module['path'].rsplit('/',1)[-1]
            require(module['path'].startswith(prefix) and name in entries and module['sha256']==entries[name]['sha256'],
                    'Native library must load from its own consumer output with exact original package bytes')
        require(any(m['path'].endswith('/libJYPPX.OpenCV.Native.so') for m in modules),'The real native wrapper must be loaded')
        require(output['fixtureSha256']==sha(files['fixtures/eight-frames.avi']) and len(output['rows'])==6,'Native file/case coverage differs')
        old=next(e['outputs'] for e in older if e['profile']==profile and e['framework']==tfm)
        for i,(policy,ids) in enumerate([('Block',list(range(8))),('DropOldest',[6,7]),('DropNewest',[0,1])]):
            case=output['rows'][i]
            require(case['policy']==policy and case['ProducedFrames']==8 and case['YieldedFrames']==len(ids) and case['DroppedFrames']==8-len(ids) and
                    case['DiscardedFrames']==0 and case['reason']=='Eof' and case['ownershipSurvivedCaptureDisposal'] is True and
                    [f['Index'] for f in case['frames']]==ids,'Linux bounded queue, indexed EOF or retained Mat ownership differs')
            require([(f['Index'],f['pixelSha256']) for f in case['frames']]==[(f['Index'],f['pixelSha256']) for f in old['rows'][i]['frames']],
                    'Linux decoded pixels differ from the original fixed fixture measurement')
            require(all(f['PositionMilliseconds']>=0 and f['DecodedTimestamp']>0 for f in case['frames']) and
                    [f['DecodedTimestamp'] for f in case['frames']]==sorted(f['DecodedTimestamp'] for f in case['frames']), 'Reported native/decode timestamp contract differs')
        require(output['rows'][3]==dict(stressSessions=32,earlyStops=16,completeReads=16,frameValidations=144), 'Native ownership/disposal stress differs')
        corrupt=output['rows'][4]
        require(corrupt['corruptedFrameFailure']=='JYPPX.OpenCvSharp.VideoIO.VideoFrameReadException' and corrupt['reason']=='DecodeError' and
                corrupt['firstFramesDelivered'] in [0,1] and corrupt['fixtureSha256']==sha(files['fixtures/bad-second-frame.avi']) and corrupt['cleanupComplete'] is True,
                'Linux indexed corruption must be DecodeError, never EOF')
        require(output['rows'][5]==dict(preCancelled=True,tokenIdentityPreserved=True,framesProduced=0), 'Linux cancellation token identity differs')
    require(native_count==50,'Fifty actual Linux native file identities required')
    container=json.loads(files['environment/container.json'])
    require(container['producerIsolationClaimed'] is False and container['sourceCheckoutInRam'] is True and container['temporaryOutputWithinEWorkspace'] is True,
            'Borrowed validation tool environment must not be called a producer-isolated consumer')

def collect(repo,root):
    require(not (repo/(PREFIX+'-evidence.json')).exists(),'Preserve accepted Linux execution measurements')
    files={}
    for n in OWN:files['review-tools/'+n]=canonical((repo/n).read_bytes())
    for n in CONSUMER:files['source/'+n]=canonical((repo/n).read_bytes())
    for target,source in {'consumers/execution.json':'package-consumers.json','environment/container.json':'linux-container.json',
            'environment/runtimes.log':'linux-runtimes.log','environment/os-release.log':'linux-os-release.log',
            'logs/consumers.log':'consumers-committed.log','spdx/managed.spdx.json':'spdx/managed.spdx.json'}.items():files[target]=(root/source).read_bytes()
    for n in ['eight-frames.avi','bad-second-frame.avi','mutation.json','independent-corruption.json']:files['fixtures/'+n]=(root/'fixtures'/n).read_bytes()
    for profile in ['full','mini']:
        for tfm in RUNTIMES:
            label=profile+'-'+tfm;execution=next(e for e in json.loads(files['consumers/execution.json']) if e['profile']==profile and e['framework']==tfm)
            for target,source in [('stdout.json','consumer-'+label+'.stdout.json'),('stderr.log','consumer-'+label+'.stderr.log'),
                    ('build.log','build-'+label+'.log'),('runtimeconfig.json','runtimeconfig-'+label+'.json')]:files['consumers/'+label+'/'+target]=(root/source).read_bytes()
            files['consumers/'+label+'/consumer.dll']=(root/execution['consumerAssembly']['path']).read_bytes()
        name='JYPPX.OpenCV.runtime.linux-x64.preview'+('.mini' if profile=='mini' else '')+'.5.1.0-libpng.8488544.nupkg.spdx.json'
        files['spdx/'+profile+'.spdx.json']=(root/'spdx'/name).read_bytes()
    public,_=original(repo,PUBLIC_REFERENCE);_,native_files=original(repo,NATIVE_REFERENCE)
    packages=json.loads(native_files['linux/packages.json'])['packages']
    record=dict(schemaVersion=1,status='verified-linux-x64-public-cv-mjpeg-preview',baselineCommit=BASE,implementationCommit=IMPLEMENTATION,
        managedImplementationCommit=MANAGED_IMPLEMENTATION,managedSourceSet=snapshot(current_sources(repo)),managedPackage=public['managedPackage'],
        nativePackages=[dict(packageId=p['packageId'],packageVersion=p['packageVersion'],profile=p['profile'],bytes=p['bytes'],sha256=p['sha256']) for p in packages],
        historicalReferences=[row(n,canonical((repo/n).read_bytes())) for n in [PUBLIC_REFERENCE,NATIVE_REFERENCE]],
        generatorInputs=[row(n,canonical((repo/n).read_bytes())) for n in OWN],files=[row(n,b) for n,b in sorted(files.items())],coverage=COVERAGE,limits=LIMITS)
    validate(record,files,repo)
    path=repo/(PREFIX+'/evidence.zip');path.parent.mkdir(parents=True,exist_ok=True)
    with zipfile.ZipFile(path,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as z:
        for name,data in sorted(files.items()):
            entry=zipfile.ZipInfo(name,(2000,1,1,0,0,0));entry.compress_type=zipfile.ZIP_DEFLATED;z.writestr(entry,data)
    record['archive']=row(PREFIX+'/evidence.zip',path.read_bytes())
    (repo/(PREFIX+'-evidence.json')).write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')

def check(repo):
    record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes());raw=(repo/record['archive']['path']).read_bytes()
    require(row(record['archive']['path'],raw)==record['archive'],'Linux proof archive digest differs')
    files=unpack(raw);validate(record,files,repo);negative=0
    def reject(action):
        nonlocal negative
        r=copy.deepcopy(record);f=copy.deepcopy(files);action(r,f);r['files']=[row(n,b) for n,b in sorted(f.items())]
        try:validate(r,f,repo)
        except (ValueError,KeyError,TypeError):negative+=1;return
        raise ValueError('Linux native preview semantic negative fixture accepted')
    for key in LIMITS:reject(lambda r,f,k=key:r['limits'].__setitem__(k,True))
    reject(lambda r,f:r['coverage'].__setitem__('consumers',0))
    reject(lambda r,f:r['managedPackage'].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['nativePackages'][0].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['historicalReferences'][0].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['generatorInputs'][0].__setitem__('sha256','0'*64))
    for n in CONSUMER:reject(lambda r,f,p=n:f.__setitem__('source/'+p,f['source/'+p]+b'\n// drift\n'))
    def consumer(r,f,kind):
        values=json.loads(f['consumers/execution.json']);out=values[0]['outputs']
        if kind=='version':out['nativeOpenCvVersion']='5.0.0'
        elif kind=='abi':out['nativeAbiVersion']=2
        elif kind=='runtime':out['runtimeVersion']='10.0.12'
        elif kind=='os':out['operatingSystem']='Windows'
        elif kind=='assembly':out['consumerAssemblyName']='OpenCvSharp.Tests'
        elif kind=='binary':out['consumerAssemblySha256']='0'*64
        elif kind=='native':out['native'][0]['sha256']='0'*64
        elif kind=='path':out['native'][0]['path']='/usr/lib/libJYPPX.OpenCV.Native.so'
        elif kind=='pixels':out['rows'][0]['frames'][0]['pixelSha256']='0'*64
        elif kind=='eof':out['rows'][4]['reason']='Eof'
        elif kind=='drop':out['rows'][1]['DroppedFrames']=5
        elif kind=='stress':out['rows'][3]['stressSessions']=0
        elif kind=='cancel':out['rows'][5]['tokenIdentityPreserved']=False
        else:values[0]['cachedArchives'][0]['sha256']='0'*64
        f['consumers/full-net8.0/stdout.json']=json.dumps(out).encode();f['consumers/execution.json']=json.dumps(values).encode()
    for kind in ['version','abi','runtime','os','assembly','binary','native','path','pixels','eof','drop','stress','cancel','cache']:
        reject(lambda r,f,k=kind:consumer(r,f,k))
    def runtime(r,f):
        n='consumers/full-net8.0/runtimeconfig.json';v=json.loads(f[n]);v['runtimeOptions']['rollForward']='Major';f[n]=json.dumps(v).encode()
    reject(runtime)
    print('ASYNC_LINUX_51_EVIDENCE_OK consumers=4 native_frames=624 native_files=50 negative_fixtures='+str(negative)+' managed_rebuilt=false native_rebuilt=false stable_promoted=false')

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--repository-root',required=True,type=Path);p.add_argument('--collect',type=Path)
    a=p.parse_args();repo=a.repository_root.resolve()
    if a.collect:collect(repo,a.collect.resolve())
    check(repo)
