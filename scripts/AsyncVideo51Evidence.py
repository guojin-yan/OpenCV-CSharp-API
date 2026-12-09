"""Retain and verify the internal async file reader's measured ownership boundaries."""
import argparse
import copy
import io
import json
from pathlib import Path
import struct
import zipfile
from xml.etree import ElementTree as E
from AsyncVideo51History import (BASE,IMPLEMENTATION,PREFIX,TABLE,MANAGED,OWN,LIMITS,
 canonical,sha,row,git,snapshot,current_sources,transition,require,prior_queue)

REFERENCE='packaging/codec/tiff-icc-5.1.0-evidence.json'
MODERN=['netcoreapp3.1','net5.0','net6.0','net7.0','net8.0','net9.0','net10.0']
LEGACY=['net46','net461','net462','net47','net471','net472','net48','net481']
FIXTURE='ca85f1bde06a882ce34d21ff3d7bc294fc33961f5a512d6b6f563c5d79234157'

def unpack(raw):
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        require(z.testzip() is None and len(z.namelist())==len(set(z.namelist())),'Unique CRC-valid proof entries required')
        return {n:z.read(n) for n in z.namelist() if not n.endswith('/')}
def trx(raw):
    root=E.fromstring(raw);ns={'t':'http://microsoft.com/schemas/VisualStudio/TeamTest/2010'}
    counts=root.find('.//t:Counters',ns).attrib
    require(all(int(counts[k])==v for k,v in dict(total=30,executed=30,passed=30,failed=0,notExecuted=0).items()),'All thirty ownership tests must execute and pass')
    results=root.findall('.//t:UnitTestResult',ns)
    require(len(results)==30 and all(r.attrib['outcome']=='Passed' and 'AsyncVideoPrototypeTests.' in r.attrib['testName'] for r in results),'Exact async ownership test cohort required')
    return sorted(r.attrib['testName'] for r in results)
def basename(path):return path.replace('\\','/').split('/')[-1]
def avi_jpegs(raw):
    require(raw[:4]==b'RIFF' and raw[8:12]==b'AVI ' and struct.unpack_from('<I',raw,4)[0]+8==len(raw),'Exact AVI envelope required')
    found=[]
    def walk(start,end):
        p=start
        while p<end:
            require(p+8<=end,'Complete AVI chunk header required')
            name=raw[p:p+4];size=struct.unpack_from('<I',raw,p+4)[0];finish=p+8+size
            require(finish<=end,'Complete AVI chunk payload required')
            if name==b'LIST':walk(p+12,finish)
            elif name==b'00dc':found.append(raw[p+8:finish])
            p=finish+(size&1)
        require(p==end,'Exact AVI padding required')
    walk(12,len(raw));return found

def validate(record,files,repo):
    require(record['schemaVersion']==1,'Async evidence schema version differs')
    history=transition(repo,record)
    require(record['files']==[row(n,b) for n,b in sorted(files.items())],'Async proof inventory differs')
    for name in MANAGED:
        require(files['source/'+name]==canonical(prior_queue(repo,name,(repo/name).read_bytes(),history.queue_fix))==canonical(git(repo,'show',IMPLEMENTATION+':'+name)),
                'Measured async implementation source differs')
    for name in OWN:require(files['review-tools/'+name]==canonical(prior_queue(repo,name,(repo/name).read_bytes(),history.queue_fix)),
                          'Measured async review tools differ')
    cohorts=[trx(files['tests/'+platform+'-'+tfm+'.trx']) for platform in ['windows','linux'] for tfm in ['net8.0','net10.0']]
    require(all(c==cohorts[0] for c in cohorts),'Windows/Linux ownership cohorts differ')
    for tfm in ['net8.0','net10.0']:
        require(files['assemblies/'+tfm+'/OpenCvSharp.Tests.dll'][:2]==b'MZ' and
          files['assemblies/'+tfm+'/JYPPX.OpenCV.CSharp.API.dll'][:2]==b'MZ','Actual portable unit assemblies required')
    require(b'implementationCommit='+IMPLEMENTATION.encode() in files['logs/unit-source.txt'] and
      b'managed_scope_matches_commit=true' in files['logs/unit-source.txt'],'Frozen unit source identity differs')
    require(b'MANAGED_API_BASELINE_OK assembly=JYPPX.OpenCV.CSharp.API types=647 members=7010 namespaces=41' in files['logs/api-baseline.log'],
            'Unchanged public API baseline check required')
    package=files['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg'];contents=unpack(package)
    require(record['managedPackage']==row('package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',package),'New managed package differs')
    nuspec=E.fromstring(contents['JYPPX.OpenCV.CSharp.API.nuspec']);ns={'n':nuspec.tag.split('}')[0][1:]};metadata=nuspec.find('n:metadata',ns)
    require(metadata.find('n:version',ns).text=='5.1.0' and metadata.find('n:repository',ns).attrib['commit']==IMPLEMENTATION,
            'Managed package version/source identity differs')
    libraries={n.split('/')[1]:b for n,b in contents.items() if n.startswith('lib/') and n.endswith('.dll')}
    require(set(libraries)==set(MODERN+LEGACY),'All fifteen managed TFMs required')
    require(all((b'AsyncVideoPrototype`1\x00' in raw)==(tfm in MODERN) for tfm,raw in libraries.items()),
            'Seven modern implementations and eight legacy exclusions required')
    sbom_raw=files['spdx/managed.spdx.json'];sbom=json.loads(sbom_raw);pkg=sbom['packages'][0]
    require(record['candidateSpdx']==row('spdx/managed.spdx.json',sbom_raw) and IMPLEMENTATION in pkg['sourceInfo'] and
      pkg['checksums']==[dict(algorithm='SHA256',checksumValue=sha(package))],'Candidate SPDX source/package identity differs')
    inventory={r['fileName'][2:]:r for r in sbom['files']}
    require(set(inventory)==set(contents),'Candidate SPDX must cover every package entry')
    for name,entry in contents.items():
        require({c['algorithm']:c['checksumValue'] for c in inventory[name]['checksums']}==
          {'SHA1':__import__('hashlib').sha1(entry).hexdigest(),'SHA256':sha(entry)},'Candidate SPDX file checksum differs')
    reference=(repo/REFERENCE).read_bytes()
    require(record['historicalReferences']==[row(REFERENCE,canonical(reference))] and
      canonical(reference)==canonical(git(repo,'show',BASE+':'+REFERENCE)),'Historical TIFF receipt must retain original bytes')
    predecessor=json.loads(reference);original_archive=(repo/predecessor['archive']['path']).read_bytes()
    require(row(predecessor['archive']['path'],original_archive)==predecessor['archive'],'Original TIFF proof archive differs')
    original=unpack(original_archive)
    executions=json.loads(files['consumers/execution.json'])
    require(len(executions)==4 and {(c['profile'],c['framework']) for c in executions}==
      {(p,t) for p in ['full','mini'] for t in ['net8.0','net10.0']},'Four isolated actual package consumers required')
    total_frames=total_stress=0
    for execution in executions:
        profile=execution['profile'];tfm=execution['framework'];name=profile+'-'+tfm
        output=json.loads(files['consumers/'+name+'/stdout.json'])
        require(execution['buildExitCode']==execution['consumerExitCode']==0 and execution['outputs']==output and
          execution['nugetAudit']=='disabled-for-isolated-offline-feed','Actual consumer execution/audit scope differs')
        require(output['status']=='passed' and output['profile']==profile and output['packagedInternalPrototype'] is True and
          output['publicApiPromoted'] is False and output['nativeInterruptibilityProven'] is False and output['fixtureSha256']==FIXTURE,
          'Actual consumer feature or scope differs')
        require(output['apiSha256']==sha(libraries[tfm]),'Consumer loaded the wrong managed library')
        old_execution=next(c for c in json.loads(original['consumers/execution.json']) if c['profile']==profile and c['framework']==tfm)
        old_output=json.loads(original['consumers/'+name+'/stdout.json'])
        expected_native={basename(n['path']):n['sha256'] for n in old_output['native']}
        actual_native={basename(n['path']):n['sha256'] for n in output['native']}
        base=execution['command'][1].replace('\\','/').rsplit('/',1)[0]+'/runtimes/win-x64/native/'
        require(actual_native==expected_native and len(output['native'])==len(expected_native) and
          all(n['path'].replace('\\','/').startswith(base) for n in output['native']),'Original hosted native bytes or consumer load directory differs')
        native_cache=[r['sha256'] for r in old_execution['cachedArchives'] if 'runtime.' in r['path']]
        require(sorted(c['sha256'] for c in execution['cachedArchives'])==sorted(native_cache+[sha(package)]),
                'Isolated cache did not use the exact new managed and original runtime packages')
        rows=output['rows'];require(len(rows)==4,'All three queue policies and stress required')
        for index,(policy,ids) in enumerate([('Block',list(range(8))),('DropOldest',[6,7]),('DropNewest',[0,1])]):
            case=rows[index]
            require(case['policy']==policy and case['Produced']==8 and case['Yielded']==len(ids) and
              case['Dropped']==8-len(ids) and case['Discarded']==0 and case['reason']=='NoFrame' and
              case['ownershipSurvivedCaptureDisposal'] is True,'Native queue policy or frame ownership differs')
            require([f['Index'] for f in case['frames']]==ids and all(len(f['pixelSha256'])==64 and
              f['PositionMilliseconds']>=0 and f['DecodedTimestamp']>0 for f in case['frames']),
              'Native frame order/pixel/timestamp facts differ')
            total_frames+=len(ids)
        require(rows[3]==dict(stressSessions=32,earlyStops=16,completeReads=16,frameValidations=144),'Native stress coverage differs')
        total_frames+=144;total_stress+=32
    require((total_frames,total_stress)==(624,128) and record['coverage']==dict(unitCasesPerFramework=30,
      unitPlatforms=['windows','linux'],stressSessionsPerUnitFramework=256,managedFrameworks=15,modernFrameworks=7,
      legacyFrameworksExcluded=8,windowsPackageConsumers=4,nativeFrameValidations=624,nativeStressSessions=128,
      nativeExecutionPlatforms=['windows-x64']),'Measured coverage must retain its exact platform/scope')
    media=files['fixtures/eight-frames.avi'];audit=json.loads(files['fixtures/independent-decode.json'])
    jpegs=avi_jpegs(media)
    require(sha(media)==FIXTURE and len(jpegs)==8 and audit['status']=='passed' and audit['decoder']=='Pillow 13.0.0' and
      audit['fixtureSha256']==FIXTURE and audit['fixtureBytes']==len(media) and audit['frameCount']==8 and
      audit['width']==32 and audit['height']==24 and len(audit['rows'])==8,'Independent actual AVI decode differs')
    require(all(r['index']==i and r['jpegSha256']==sha(jpeg) and r['jpegBytes']==len(jpeg) and
      0<=r['maximumChannelError']<=5 and len(r['rgbSha256'])==64 for i,(r,jpeg) in enumerate(zip(audit['rows'],jpegs))),
      'Independent JPEG frame inputs/pixels differ')

def collect(repo,root):
    require(not (repo/(PREFIX+'-evidence.json')).exists(),'Preserve existing async measurements')
    files={}
    for platform in ['windows','linux']:
        for tfm in ['net8.0','net10.0']:
            folder=('frozen-'+tfm) if platform=='windows' else ('linux-tests/'+tfm)
            files['tests/'+platform+'-'+tfm+'.trx']=(root/folder/'async-video.trx').read_bytes()
            log=('tests-frozen-'+tfm+'.log') if platform=='windows' else ('tests-linux-'+tfm+'.log')
            files['logs/'+platform+'-'+tfm+'.log']=(root/log).read_bytes()
    for tfm in ['net8.0','net10.0']:
        for name in ['OpenCvSharp.Tests.dll','JYPPX.OpenCV.CSharp.API.dll']:
            files['assemblies/'+tfm+'/'+name]=(root/'test-build/bin/OpenCvSharp.Tests'/('release_'+tfm)/name).read_bytes()
    for name,path in [('logs/unit-source.txt','frozen-unit-source.txt'),('logs/api-baseline.log','api-baseline.log'),
      ('logs/pack.log','pack-15tfm.log'),('logs/spdx.log','spdx.log'),('spdx/managed.spdx.json','spdx/JYPPX.OpenCV.CSharp.API.5.1.0.spdx.json'),
      ('consumers/execution.json','package-consumers.json'),('fixtures/eight-frames.avi','fixtures/eight-frames.avi'),
      ('fixtures/independent-decode.json','fixtures/independent-decode.json'),
      ('diagnostics/mini-scope-correction.txt','consumer-attempt1/scope-correction.txt'),
      ('diagnostics/mini-first-assertion.stderr.log','consumer-attempt1/consumer-mini-net8.0.stderr.log'),
      ('diagnostics/linux-first-initialization.log','linux-attempt1/tests-linux-net8.0.log'),
      ('diagnostics/pack-version-argument.log','pack-version-argument-failure.log')]:files[name]=(root/path).read_bytes()
    for profile in ['full','mini']:
        for tfm in ['net8.0','net10.0']:
            name=profile+'-'+tfm
            for target,source in [('stdout.json','consumer-'+name+'.stdout.json'),('stderr.log','consumer-'+name+'.stderr.log'),
              ('build.log','consumer-build-'+name+'.log')]:files['consumers/'+name+'/'+target]=(root/source).read_bytes()
    for name in MANAGED:files['source/'+name]=canonical((repo/name).read_bytes())
    for name in OWN:files['review-tools/'+name]=canonical((repo/name).read_bytes())
    package=(root/'packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg').read_bytes()
    files['package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg']=package
    record=dict(schemaVersion=1,status='verified-internal-async-file-ownership-prototype',baselineCommit=BASE,
      implementationCommit=IMPLEMENTATION,managedSourceSet=snapshot(current_sources(repo)),managedPackage=row('package/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg',package),
      candidateSpdx=row('spdx/managed.spdx.json',files['spdx/managed.spdx.json']),historicalReferences=[row(REFERENCE,canonical((repo/REFERENCE).read_bytes()))],
      generatorInputs=[row(n,canonical((repo/n).read_bytes())) for n in OWN],files=[row(n,b) for n,b in sorted(files.items())],limits=LIMITS,
      coverage=dict(unitCasesPerFramework=30,unitPlatforms=['windows','linux'],stressSessionsPerUnitFramework=256,
        managedFrameworks=15,modernFrameworks=7,legacyFrameworksExcluded=8,windowsPackageConsumers=4,
        nativeFrameValidations=624,nativeStressSessions=128,nativeExecutionPlatforms=['windows-x64']))
    validate(record,files,repo)
    path=repo/(PREFIX+'/evidence.zip');path.parent.mkdir(parents=True,exist_ok=True)
    with zipfile.ZipFile(path,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as z:
        for name,data in sorted(files.items()):
            entry=zipfile.ZipInfo(name,(2000,1,1,0,0,0));entry.compress_type=zipfile.ZIP_DEFLATED;z.writestr(entry,data)
    record['archive']=row(PREFIX+'/evidence.zip',path.read_bytes())
    (repo/(PREFIX+'-evidence.json')).write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8')

def check(repo):
    record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes());raw=(repo/record['archive']['path']).read_bytes()
    require(row(record['archive']['path'],raw)==record['archive'],'Retained async archive digest differs')
    files=unpack(raw);validate(record,files,repo);rejected=0
    def reject(action):
        nonlocal rejected
        r=copy.deepcopy(record);f=copy.deepcopy(files);action(r,f)
        # Rehash mutated payload inventories to exercise the semantic boundary too.
        r['files']=[row(n,b) for n,b in sorted(f.items())]
        try:validate(r,f,repo)
        except (ValueError,KeyError,E.ParseError,TypeError):rejected+=1;return
        raise ValueError('Async negative fixture was accepted')
    reject(lambda r,f:r.__setitem__('status','public-async-ready'))
    reject(lambda r,f:r.__setitem__('implementationCommit','0'*40))
    reject(lambda r,f:r['managedSourceSet'].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['managedPackage'].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['generatorInputs'][0].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['coverage'].__setitem__('nativeExecutionPlatforms',['windows-x64','linux-x64']))
    for key in LIMITS:reject(lambda r,f,k=key:r['limits'].__setitem__(k,True))
    for platform in ['windows','linux']:
        for tfm in ['net8.0','net10.0']:reject(lambda r,f,n='tests/'+platform+'-'+tfm+'.trx':f.__setitem__(n,f[n].replace(b'passed="30"',b'passed="29"')))
    reject(lambda r,f:r['candidateSpdx'].__setitem__('sha256','0'*64))
    reject(lambda r,f:r['historicalReferences'][0].__setitem__('sha256','0'*64))
    for name in MANAGED:reject(lambda r,f,n=name:f.__setitem__('source/'+n,f['source/'+n]+b'\n// drift\n'))
    def consumer_drift(r,f,kind):
        values=json.loads(f['consumers/execution.json']);value=values[0]['outputs']
        if kind=='drop':value['rows'][1]['Dropped']=5
        elif kind=='native':value['native'][0]['sha256']='0'*64
        elif kind=='public':value['publicApiPromoted']=True
        elif kind=='false-eof':value['rows'][0]['reason']='Eof'
        elif kind=='stress':value['rows'][3]['stressSessions']=31
        elif kind=='timestamp':value['rows'][0]['frames'][0]['PositionMilliseconds']=-1
        elif kind=='cache':values[0]['cachedArchives'][0]['sha256']='0'*64
        elif kind=='cohort':values.pop()
        for e in values:f['consumers/'+e['profile']+'-'+e['framework']+'/stdout.json']=json.dumps(e['outputs']).encode()
        f['consumers/execution.json']=json.dumps(values).encode()
    for kind in ['drop','native','public','false-eof','stress','timestamp','cache','cohort']:
        reject(lambda r,f,k=kind:consumer_drift(r,f,k))
    def bad_media(r,f):
        value=json.loads(f['fixtures/independent-decode.json']);value['frameCount']=7
        f['fixtures/independent-decode.json']=json.dumps(value).encode()
    reject(bad_media)
    print('ASYNC_VIDEO_51_EVIDENCE_OK unit_cases_per_tfm=30 unit_platforms=2 consumers=4 native_frame_validations=624 native_stress=128 negative_fixtures='+str(rejected)+' public_api_promoted=false native_rebuilt=false')

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--repository-root',type=Path,required=True)
    p.add_argument('--collect',type=Path);a=p.parse_args();repo=a.repository_root.resolve()
    if a.collect:collect(repo,a.collect.resolve())
    check(repo)
