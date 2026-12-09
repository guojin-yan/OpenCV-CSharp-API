"""Verify the retained hosted headless scope and original artifact bindings."""
import argparse
import base64
import copy
from functools import lru_cache
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import zlib
import zipfile

import Linux51Security as s
from LibPng51HostedHistory import historical_tool

COMMIT = '6f9402c0e02c122a270ba73fcbb1aa657960e19b'
RUN = 47758350699
PREFIX = 'packaging/release/opencv-5.1.0-hosted-linux-headless'
ARTIFACT_ROOT = 'artifacts/hosted-linux-headless51/runs/'+str(RUN)
OWN = sorted([PREFIX+'-evidence.schema.json','scripts/Test-HostedLinux51HeadlessEvidence.py',
              'scripts/Test-HostedLinux51HeadlessEvidence.ps1','scripts/New-HostedLinux51HeadlessSbom.py',
              'scripts/New-ReleasePackageSbom.ps1','scripts/Linux51Security.py'])
SBOMS = [dict(path=PREFIX+'-sbom/'+name+'.spdx.json',bytes=size,sha256=digest) for name,size,digest in [
    ('JYPPX.OpenCV.CSharp.API.5.1.0',29114,'cb00f65c011aa23e0a7e8b7dea8cc50d77e689d85cf683f90131200a3757be83'),
    ('JYPPX.OpenCV.runtime.linux-x64.preview.5.1.0-headless.6f9402c',44985,'d514d5a59da20e6124201bc2ee8ebf36c0781173b3abb98f73edaf84b30219fd'),
    ('JYPPX.OpenCV.runtime.linux-x64.preview.mini.5.1.0-headless.6f9402c',22709,'968c2e9cf80dd91a22ee6c50095bdae92664a9daa58554aea19cb28eb7bb182c')]]
LIMITS = dict.fromkeys(('publicationAllowed','activeIdentityPromoted','nativeAotValidated','cameraNetworkValidated',
                       'timedOutBackendRecoveryValidated','allRidsRemediated','completeThirdPartyReview',
                       'finalReleaseSbomApproved'),False)
COVERAGE = dict(orderedInvariants=168,headlessCtests=6,baseSecurityCtests=6,managedFrameworks=15,
                fullNativeFiles=49,miniNativeFiles=19,fullExports=2669,miniExports=527,
                onlineConsumers=12,disconnectedReplays=12,independentPngImages=24,independentMjpgFrames=72,
                protobufObjects=42,producerProbeCases=18,consumerProbeCases=108,guiNegativeChecks=144,onnxInferences=24)
EXPECTED_ARTIFACTS = {'headless-51-consumer-ubuntu22-x64': {'id': 16034423172, 'digest': 'sha256:eab32fdc31ffbd6f47d76098f8eca4a945c7b8e5c027ec11c85e00683795b624', 'size_in_bytes': 331314641}, 'headless-51-consumer-ubuntu24-x64': {'id': 16034278657, 'digest': 'sha256:9eadb59b2673cb51d7247d74b2e6b4f6c62b69cf6d8e299e48d26ce2d81c5b3d', 'size_in_bytes': 331314885}, 'headless-51-consumer-debian12-x64': {'id': 16033904922, 'digest': 'sha256:2df812954ab5c3a31bc3cc5a16978a6fb67e8e5a98bfff7f25c444cbf0ec9955', 'size_in_bytes': 331314345}, 'headless-51-producer-x64': {'id': 16032784537, 'digest': 'sha256:f6c3f8519d924d860df7ab607a97582ad93c012b3c7d6301c70cbd3ea37312bb', 'size_in_bytes': 400787881}}
EXPECTED_PACKAGES = [{'path': 'JYPPX.OpenCV.CSharp.API.5.1.0.nupkg', 'bytes': 11807034, 'sha256': '64f45dee6954d988967210c3f06213bafd94f17484fe379a1187992a6ec6f9cb', 'id': 'JYPPX.OpenCV.CSharp.API', 'version': '5.1.0', 'profile': 'managed'}, {'path': 'JYPPX.OpenCV.runtime.linux-x64.preview.5.1.0-headless.6f9402c.nupkg', 'bytes': 57746524, 'sha256': '4d5bab77a5e24933e1f284c8171867f86355223b1f86c4d5199fabb6f53f7f79', 'id': 'JYPPX.OpenCV.runtime.linux-x64.preview', 'version': '5.1.0-headless.6f9402c', 'profile': 'full'}, {'path': 'JYPPX.OpenCV.runtime.linux-x64.preview.mini.5.1.0-headless.6f9402c.nupkg', 'bytes': 33070052, 'sha256': '0f46e55928e62efe4ab56129d58a561b6a616b6096858639fda838baf08e9b08', 'id': 'JYPPX.OpenCV.runtime.linux-x64.preview.mini', 'version': '5.1.0-headless.6f9402c', 'profile': 'mini'}]


def one(values):
    values=list(values);s.require(len(values)==1,'One measured value required');return values[0]


@lru_cache(maxsize=128)
def git(repo,name):
    return subprocess.check_output(['git','-C',str(repo),'show',COMMIT+':'+name]).replace(b'\r\n',b'\n')


def own(repo):
    return [s.row(historical_tool(repo,name).replace(b'\r\n',b'\n'),name) for name in OWN]


def inventory(files):
    return [s.row(raw,name) for name,raw in sorted(files.items())]


@lru_cache(maxsize=8)
def unzip(raw):
    return s.unzip(raw)


def png(raw):
    s.require(raw[:8]==b'\x89PNG\r\n\x1a\n','Actual PNG signature differs')
    at,compressed,header=8,bytearray(),None
    while at<len(raw):
        size=struct.unpack_from('>I',raw,at)[0];tag=raw[at+4:at+8];data=raw[at+8:at+8+size]
        s.require(at+12+size<=len(raw) and zlib.crc32(tag+data)&0xffffffff==struct.unpack_from('>I',raw,at+8+size)[0],
                  'PNG chunk CRC/boundary differs')
        if tag==b'IHDR':header=struct.unpack('>IIBBBBB',data)
        elif tag==b'IDAT':compressed.extend(data)
        at+=12+size
        if tag==b'IEND':break
    s.require(at==len(raw) and header==(32,24,8,2,0,0,0),'Exact RGB PNG geometry differs')
    decoded=zlib.decompress(bytes(compressed));s.require(len(decoded)==24*97,'PNG pixel boundary differs')
    previous=bytearray(96);pixels=bytearray()
    for row in range(24):
        kind=decoded[row*97];data=bytearray(decoded[row*97+1:(row+1)*97])
        s.require(0<=kind<=4,'PNG filter differs')
        for i in range(96):
            a=data[i-3] if i>=3 else 0;b=previous[i];c=previous[i-3] if i>=3 else 0
            predictor=0
            if kind==1:predictor=a
            elif kind==2:predictor=b
            elif kind==3:predictor=(a+b)//2
            elif kind==4:
                p=a+b-c;dist=[abs(p-a),abs(p-b),abs(p-c)];predictor=[a,b,c][dist.index(min(dist))]
            data[i]=(data[i]+predictor)&255
        pixels.extend(data);previous=data
    s.require(pixels==bytes([120,60,20])*32*24,'Independent PNG pixels differ')


def wrapper(raw,profile,repo):
    s.require(s.elf(raw)==3,'Native x64 wrapper required')
    parts=s.elf_sections(raw);strings=parts['.dynstr']
    string=lambda n:strings[n:strings.index(b'\0',n)].decode()
    dynamic=list(struct.iter_unpack('<qQ',parts['.dynamic']))
    s.require([string(v) for k,v in dynamic if k==14]==['libJYPPX.OpenCV.Native.so']
              and [string(v) for k,v in dynamic if k in [15,29]]==['$ORIGIN']
              and not any(re.search(r'lib(?:gtk|gdk|Qt|X11|Xext|wayland|opencv_highgui)',string(v)) for k,v in dynamic if k==1),
              'Headless wrapper loader/GUI contract differs')
    exports={string(n) for n,info,other,section,value,size in struct.iter_unpack('<IBBHQQ',parts['.dynsym'])
             if section and info>>4 in [1,2] and other&3==0 and string(n).startswith('jyppx_ocv_')}
    expected=set(re.findall(r'^(jyppx_ocv_[^|]+)\|',git(repo,'src/OpenCvSharp.Native/generated/native_abi'+('_mini' if profile=='mini' else '')+'_manifest.txt').decode(),re.M))
    s.require(exports==expected and len(exports)==(2669 if profile=='full' else 527),'Headless actual ABI exports differ')


def validate(record,repo,files):
    s.require(record['schemaVersion']==1 and record['status']=='verified-hosted-linux-headless-51-execution'
              and record['executedSourceCommit']==COMMIT and record['runId']==RUN
              and record['limits']==LIMITS and record['coverage']==COVERAGE and record['sourceInputs']==own(repo),
              'Measured headless source/scope differs')
    s.require(record['candidateSboms']==SBOMS and all(s.row((repo/r['path']).read_bytes(),r['path'])==r for r in SBOMS),
              'Exact original-package candidate SPDX inventories required')
    s.require(record['files']==inventory(files),'Retained file inventory differs')
    read=lambda name:json.loads(files[name])
    run,jobs,api=(read('api/'+name+'.json') for name in ['run','jobs','artifacts'])
    s.require(run['id']==RUN and run['head_sha']==COMMIT and run['head_branch']=='opencv5.x'
              and run['path']=='.github/workflows/headless-51-preview.yml' and run['event']=='workflow_dispatch'
              and run['run_attempt']==1 and run['status']=='completed' and run['conclusion']=='success'
              and run['repository']['full_name']=='guojin-yan/OpenCV-CSharp-API','Successful exact hosted run required')
    s.require(jobs['total_count']==len(jobs['jobs'])==5
              and all(j['head_sha']==COMMIT and j['run_id']==RUN and j['status']=='completed' and j['conclusion']=='success'
                      and j['labels']==['ubuntu-24.04'] for j in jobs['jobs']),'Five actual native x64 jobs required')
    job=one(j for j in jobs['jobs'] if j['name']=='validate')
    text=re.sub(r'\x1b\[[0-9;]*m','',files['logs/'+str(job['id'])+'.log'].decode('utf-8-sig'))
    declared=re.findall(r'^        Name = "([^"]+)"',git(repo,'scripts/Test-ProjectInvariants.ps1').decode(),re.M)
    s.require(len(declared)==168 and declared==re.findall(r'Z ==> ([^\r\n]+)',text)==re.findall(r'Z <== ([^\r\n]+) passed',text)
              and 'Project invariant guard suite passed. Guards run: 168.' in text
              and 'semantic_rejections=50 actual_build_required=true' in text,'Complete ordered hosted invariant suite differs')
    s.require(api['total_count']==len(api['artifacts'])==4 and set(EXPECTED_ARTIFACTS)=={r['name'] for r in api['artifacts']},
              'Four original artifacts required')
    for row in api['artifacts']:
        s.require({k:row[k] for k in ['id','digest','size_in_bytes']}==EXPECTED_ARTIFACTS[row['name']]
                  and row['workflow_run']['id']==RUN and row['workflow_run']['head_sha']==COMMIT,'Original API artifact identity differs')
    s.require(record['originalArtifacts']==[dict(name=r['name'],id=r['id'],path=ARTIFACT_ROOT+'/'+r['name']+'.zip',
              bytes=r['size_in_bytes'],sha256=r['digest'].removeprefix('sha256:')) for r in api['artifacts']],
              'Original artifact paths/digests differ')
    source=files['source/api-bound-workflow-source.yml']
    producer=read('producer/producer.json')
    s.require(source==git(repo,'.github/workflows/headless-51-preview.yml')
              and one(r for r in producer['sourceInputs'] if r['path']=='.github/workflows/headless-51-preview.yml')
              ==s.row(source,'.github/workflows/headless-51-preview.yml'),'API-bound Git workflow source differs')
    s.require(producer['packages']==EXPECTED_PACKAGES and producer['sourceCommit']==COMMIT and int(producer['runId'])==RUN
              and producer['limits']==LIMITS and producer['nativeCtests']==producer['baseSecurityCtests']==6
              and producer['fixedProducerProbeCases']==18 and producer['separateMinimalUpstreamBuild'] is False,
              'Same-run headless producer scope differs')
    for row in producer['sourceInputs']:
        s.require(s.row(git(repo,row['path']),row['path'])==row,'Actual producer input differs from executed Git source')
    audit=read('independent-audit.json')
    s.require(audit['status']=='independently-verified-hosted-linux-headless-originals' and audit['sourceCommit']==COMMIT
              and audit['runId']==RUN and audit['packages']==EXPECTED_PACKAGES and audit['limits']==LIMITS
              and audit['auditor']==s.row(files['independent-auditor.py'],'independent-auditor.py'),'Independent original audit differs')
    for name in ['orderedInvariants','headlessCtests','baseSecurityCtests','onlineConsumers','disconnectedReplays',
                 'independentPngImages','independentMjpgFrames','protobufObjects','producerProbeCases','consumerProbeCases']:
        s.require(audit[name]==COVERAGE[name],'Independent measured coverage differs')
    for profile in ['full','mini']:
        wrapper(files['native/'+profile+'-wrapper.so'],profile,repo)
        s.require(b'100% tests passed, 0 tests failed out of 3' in files['producer/headless/'+profile+'-ctest.log'],
                  'Three actual profile CTests required')
    snapshot=unzip(files['producer/base/security/inputs.zip'])
    s.validate_snapshot(read('producer/base/security/build.json'),files['producer/base/security/inputs.zip'],s.repository_at_commit(repo,COMMIT))
    s.require(len(s.archive_objects(snapshot['library/liblibprotobuf.a']))==42,'Actual fixed Protobuf object set differs')
    for name,digest in s.FIXED.items():
        s.require(s.sha(snapshot['source/'+name].replace(b'\r\n',b'\n'))==digest,'Actual fixed source differs')
    readelf=read('independent-readelf-audit.json')
    s.require(readelf['sourceCommit']==COMMIT and readelf['runId']==RUN and len(readelf['files'])==24,
              'Independent GNU readelf scope differs')
    for row in readelf['files']:
        s.require(row['log']==s.row(files['readelf/'+row['log']['path']],row['log']['path']),'Retained raw readelf bytes differ')
    count=0
    for distro in ['ubuntu22','ubuntu24','debian12']:
        base='consumer/'+distro+'/'
        execution,replay=(read(base+'artifacts/'+n+'.json') for n in ['execution','disconnected'])
        s.require(execution['sourceCommit']==replay['sourceCommit']==COMMIT and int(execution['runId'])==int(replay['runId'])==RUN
                  and execution['limits']==replay['limits']==LIMITS and len(execution['runs'])==len(replay['runs'])==4
                  and execution['packages']==EXPECTED_PACKAGES and execution['compilerAbsent'] is True
                  and execution['producerPathsAbsent'] is True and execution['loaderOverridesAbsent'] is True,
                  'Four independent and four disconnected executions required')
        disconnected=read(base+'disconnected-inspect.json')
        s.require(disconnected['NetworkSettings']['Networks']=={} and disconnected['State']['Running'] is True
                  and {(r['Destination'],r['RW']) for r in disconnected['Mounts']}=={('/consumer',True),('/kit',False),('/initialize.sh',False)},
                  'Actual network/source isolation differs')
        for stem in ['probe','disconnected-probe']:
            value=read(base+'artifacts/'+stem+'.stdout.log')
            s.fixed_probe(value)
            s.require(value==json.loads(snapshot['probe/probe.stdout.json']) and not files[base+'artifacts/'+stem+'.stderr.log'],
                      'Exact actual-library probe replay differs')
        for run_row in execution['runs']:
            profile,tfm=run_row['profile'],run_row['tfm']
            s.require(profile in ['full','mini'] and tfm in ['net8.0','net10.0']
                      and run_row['runtime']==('8.0.34' if tfm=='net8.0' else '10.0.15')
                      and one(r for r in replay['runs'] if r['profile']==profile and r['tfm']==tfm)['publishedBytesUnchanged'] is True,
                      'Measured original program/runtime replay differs')
            for phase in ['', 'disconnected-']:
                folder=base+'artifacts/'+phase+profile+'-'+tfm+'/'
                result=read(folder+'result.json')
                s.require(result['status']=='passed' and result['profile']==profile and result['targetFramework']==tfm
                          and result['runtimeVersion']==run_row['runtime'] and result['openCvVersion']=='5.1.0'
                          and len(result['nativeFiles'])==(49 if profile=='full' else 19),'Native headless consumer result differs')
                checks=result['highgui']['checks']
                s.require(len(checks)==6 and all(r['nativeRecovery'] is True and r['status']==('NOT_LINKED' if profile=='full' else 'entrypoint-absent') for r in checks),
                          'GUI negative/recovery behaviour differs')
                image=files[folder+'pixels.png'];png(image)
                s.require(s.row(image,'pixels.png')==dict(path='pixels.png',bytes=result['image']['pngBytes'],sha256=result['image']['pngSha256']),
                          'Actual PNG output binding differs')
                avi=files[folder+'three-frames.avi']
                s.require(avi[:4]==b'RIFF' and avi[8:12]==b'AVI ' and len(avi)==result['video']['fileBytes']
                          and s.sha(avi)==result['video']['fileSha256'] and result['video']['frameCount']==3
                          and result['video']['endOfFileVerified'] is True and all(f['maxAbsoluteError']<=5 for f in result['video']['frames']),
                          'Actual MJPG/EOF output differs')
                s.require(result['dnn']['inferenceExecuted'] is (profile=='full')
                          and result['dnn']['status']==('passed' if profile=='full' else 'omitted'),'Full/Mini DNN boundary differs')
                if profile=='full':
                    s.require([r['input'] for r in result['dnn']['inferences']]==[[1,2,3,4],[-4,-3,-2,-1]]
                              and all(r['input']==r['output'] and r['maxAbsoluteError']==0 for r in result['dnn']['inferences']),
                              'Actual ONNX numerical result differs')
                missing=result['missingVideo']
                s.require(missing['attempts']==2 and missing['tasksBefore']==missing['tasksAfter']
                          and missing['socketsBefore']==missing['socketsAfter'] and missing['fileHandleLeaked'] is False,
                          'Missing-file VideoIO resources differ')
                count+=1
    s.require(count==24,'Exactly 24 actual application executions required')


def collect(repo,root):
    audit=s.read(root/'independent-audit.json')
    s.require(audit['status']=='independently-verified-hosted-linux-headless-originals','Collect only independently accepted originals')
    files={}
    for name in ['run','jobs','artifacts']:files['api/'+name+'.json']=(root/(name+'.json')).read_bytes()
    for job in json.loads(files['api/jobs.json'])['jobs']:
        files['logs/'+str(job['id'])+'.log']=(root/(str(job['id'])+'-job.log')).read_bytes()
    for name in ['independent-audit.json','independent-auditor.py','independent-readelf-audit.json']:
        files[name]=(root/name).read_bytes()
    for row in json.loads(files['independent-readelf-audit.json'])['files']:
        files['readelf/'+row['log']['path']]=(root/row['log']['path']).read_bytes()
    files['source/api-bound-workflow-source.yml']=(root/'api-bound-workflow-source.yml').read_bytes()
    producer=root/'artifacts/headless-51-producer-x64'
    for name in ['producer.json','context.json','executed-headless-builder.py','headless/producer.json',
                 'headless/full-ctest.log','headless/mini-ctest.log','headless/full-elf.json','headless/mini-elf.json',
                 'headless/full-compile-commands.json','headless/mini-compile-commands.json',
                 'base/producer.json','base/security/build.json','base/security/inputs.zip']:
        files['producer/'+name]=(producer/name).read_bytes()
    for profile in ['full','mini']:
        files['native/'+profile+'-wrapper.so']=(producer/'headless'/(profile+'-runtime')/'libJYPPX.OpenCV.Native.so').read_bytes()
    for distro in ['ubuntu22','ubuntu24','debian12']:
        folder=root/'artifacts'/('headless-51-consumer-'+distro+'-x64')
        for name in ['context.json','image.json','before-disconnect-inspect.json','disconnected-inspect.json','container-inspect.json']:
            files['consumer/'+distro+'/'+name]=(folder/name).read_bytes()
        for path in (folder/'artifacts').rglob('*'):
            if path.is_file() and 'original-restored-packages' not in path.parts:
                files['consumer/'+distro+'/artifacts/'+path.relative_to(folder/'artifacts').as_posix()]=path.read_bytes()
    api=json.loads(files['api/artifacts.json'])
    artifacts=[dict(name=r['name'],id=r['id'],path=ARTIFACT_ROOT+'/'+r['name']+'.zip',bytes=r['size_in_bytes'],
                    sha256=r['digest'].removeprefix('sha256:')) for r in api['artifacts']]
    record=dict(schemaVersion=1,status='verified-hosted-linux-headless-51-execution',executedSourceCommit=COMMIT,runId=RUN,
                limits=LIMITS,coverage=COVERAGE,sourceInputs=own(repo),candidateSboms=SBOMS,originalArtifacts=artifacts,files=inventory(files),
                workflowSourceOrigin='git-object-at-api-executed-commit-and-actual-producer-input-hash')
    record['$schema']=Path(PREFIX).name+'-evidence.schema.json'
    validate(record,repo,files)
    data=s.zip_bytes(files);record['archive']=s.row(data,PREFIX+'/evidence.zip')
    target=repo/PREFIX;target.mkdir(exist_ok=True)
    s.require(not (target/'evidence.zip').exists(),'Retain previous evidence archives')
    (target/'evidence.zip').write_bytes(data);s.save(repo/(PREFIX+'-evidence.json'),record)


def negatives(record,repo,files):
    count=0
    def reject(changed,content):
        nonlocal count
        try:validate(changed,repo,content)
        except (ValueError,KeyError,IndexError,struct.error):count+=1
        else:raise AssertionError('False headless scope accepted')
    for field,value in [('executedSourceCommit','0'*40),('runId',1),('status','pending')]:
        changed=copy.deepcopy(record);changed[field]=value;reject(changed,files)
    for field in LIMITS:
        changed=copy.deepcopy(record);changed['limits'][field]=True;reject(changed,files)
    for field in COVERAGE:
        changed=copy.deepcopy(record);changed['coverage'][field]+=1;reject(changed,files)
    changed=copy.deepcopy(record);changed['candidateSboms'][0]['sha256']='0'*64;reject(changed,files)
    cases=[
        ('api/run.json',lambda r:r.update(conclusion='failure')),
        ('consumer/ubuntu22/disconnected-inspect.json',lambda r:r['NetworkSettings'].update(Networks={'bridge':{}})),
        ('consumer/ubuntu24/artifacts/full-net10.0/result.json',lambda r:r['highgui']['checks'][0].update(nativeRecovery=False)),
        ('consumer/debian12/artifacts/mini-net8.0/result.json',lambda r:r['dnn'].update(inferenceExecuted=True)),
        ('consumer/ubuntu22/artifacts/disconnected-full-net8.0/result.json',lambda r:r['video'].update(frameCount=2)),
        ('consumer/ubuntu24/artifacts/disconnected-mini-net10.0/result.json',lambda r:r['missingVideo'].update(socketsAfter=999)),
    ]
    for name,change in cases:
        data=dict(files);value=json.loads(data[name]);change(value);data[name]=(json.dumps(value)+'\n').encode()
        changed=copy.deepcopy(record);changed['files']=inventory(data);reject(changed,data)
    for name in ['consumer/ubuntu22/artifacts/full-net8.0/pixels.png',
                 'consumer/debian12/artifacts/disconnected-mini-net10.0/three-frames.avi']:
        data=dict(files);data[name]=b'X'+data[name][1:]
        changed=copy.deepcopy(record);changed['files']=inventory(data);reject(changed,data)
    return count


def originals(record,repo):
    for row in record['originalArtifacts']:
        path=repo/row['path']
        with path.open('rb') as f:
            s.require(path.stat().st_size==row['bytes'] and hashlib.file_digest(f,'sha256').hexdigest()==row['sha256'],
                      'Original GitHub artifact bytes differ')
        with zipfile.ZipFile(path) as archive:s.require(archive.testzip() is None,'Original ZIP CRC differs')
    spec=importlib.util.spec_from_file_location('headless_candidate_sbom',repo/'scripts/New-HostedLinux51HeadlessSbom.py')
    generator=importlib.util.module_from_spec(spec);spec.loader.exec_module(generator)
    producer=one(r for r in record['originalArtifacts'] if r['name']=='headless-51-producer-x64')
    created=json.loads(unzip((repo/record['archive']['path']).read_bytes())['api/run.json'])['created_at']
    with zipfile.ZipFile(repo/producer['path']) as archive, tempfile.TemporaryDirectory(prefix='headless51-spdx-') as temporary:
        for package,sbom in zip(EXPECTED_PACKAGES,SBOMS):
            raw=archive.read('packages/'+package['path'])
            s.require(s.row(raw,package['path'])=={k:package[k] for k in ['path','bytes','sha256']},'Original package differs')
            path=Path(temporary)/package['path'];path.write_bytes(raw)
            if package['profile']=='managed':
                subprocess.run(['pwsh','-NoProfile','-File',str(repo/'scripts/New-ReleasePackageSbom.ps1'),
                                '-PackagePath',str(path),'-SourceCommit',COMMIT,'-Created',created,
                                '-OutputPath',str(repo/sbom['path']),'-Check'],check=True)
            else:
                s.require(generator.generate(path,COMMIT,created)==(repo/sbom['path']).read_bytes(),
                          'Original-package SPDX regeneration differs')


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--repository-root',type=Path,default=Path(__file__).resolve().parents[1])
    p.add_argument('--collect-root',type=Path)
    p.add_argument('--require-artifacts',action='store_true')
    a=p.parse_args();repo=a.repository_root.resolve()
    if a.collect_root:collect(repo,a.collect_root.resolve())
    record=s.read(repo/(PREFIX+'-evidence.json'));raw=(repo/record['archive']['path']).read_bytes()
    s.require(record['archive']==s.row(raw,PREFIX+'/evidence.zip'),'Retained archive binding differs')
    data=unzip(raw);validate(record,repo,data)
    if a.require_artifacts:originals(record,repo)
    count=negatives(record,repo,data)
    print('HOSTED_HEADLESS_51_EVIDENCE_OK hosted_invariants=168 online=12 disconnected=12 png=24 jpeg_frames=72 rejected='+str(count))


if __name__=='__main__':
    main()
