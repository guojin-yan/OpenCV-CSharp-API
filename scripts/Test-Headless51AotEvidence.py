"""Verify bounded headless AOT evidence without promoting package-wide support."""
import argparse
import copy
from functools import lru_cache
import hashlib
import json
from pathlib import Path
import re
import struct
import zlib

import Headless51Aot as h

PREFIX='packaging/release/opencv-5.1.0-local-headless-aot'
SOURCE_BASE='7aba4c8f5373f58f9aacd59f0e391de69a4838ca'
OWN=sorted(h.SOURCES+[PREFIX+'-evidence.schema.json','scripts/Test-Headless51AotEvidence.py',
                      'scripts/Test-Headless51AotEvidence.ps1',h.PARENT])
COVERAGE=dict(publishes=2,executions=6,distributions=3,pngImages=6,mjpgFrames=18,guiNegativeChecks=36,
              fullOnnxInferences=6,fullNativeFiles=49,miniNativeFiles=19,publishWarnings=0)


def own(repo):return [h.s.row((repo/n).read_bytes().replace(b'\r\n',b'\n'),n) for n in OWN]
def inventory(files):return [h.s.row(b,n) for n,b in sorted(files.items())]
@lru_cache(maxsize=4)
def original_packages(repo):
    parent=h.s.read(repo/h.PARENT)
    files=h.s.unzip((repo/parent['archive']['path']).read_bytes())
    return json.loads(files['independent-audit.json'])['packages']
def one(values):
    values=list(values);h.s.require(len(values)==1,'Exactly one measured value required');return values[0]


def executable(raw):
    h.s.require(h.s.elf(raw) in [2,3],'Native x64 AOT ELF required')
    sections=h.s.elf_sections(raw);strings=sections['.dynstr'];rows=list(struct.iter_unpack('<qQ',sections['.dynamic']))
    name=lambda n:strings[n:strings.index(b'\0',n)].decode()
    needed=[name(v) for k,v in rows if k==1]
    h.s.require(not any(re.search(r'gtk|gdk|Qt|X11|Xext|wayland|highgui|coreclr|hostfxr|clrjit',n) for n in needed),
                'AOT executable must omit GUI and external CLR dependencies')
    return needed


def png(raw):
    h.s.require(raw[:8]==b'\x89PNG\r\n\x1a\n' and len(raw)==71,'Actual 71-byte PNG required')
    at=8;data=bytearray();header=None
    while at<len(raw):
        size=struct.unpack_from('>I',raw,at)[0];tag=raw[at+4:at+8];body=raw[at+8:at+8+size]
        h.s.require(at+12+size<=len(raw) and zlib.crc32(tag+body)&0xffffffff==struct.unpack_from('>I',raw,at+8+size)[0],
                    'Actual PNG boundary/CRC differs')
        if tag==b'IHDR':header=struct.unpack('>IIBBBBB',body)
        elif tag==b'IDAT':data.extend(body)
        at+=12+size
    h.s.require(header==(2,2,8,0,0,0,0),'Actual PNG geometry/format differs')
    decoded=zlib.decompress(bytes(data));h.s.require(len(decoded)==6,'Actual PNG pixel length differs')
    previous=[0,0];pixels=[]
    for row in range(2):
        kind=decoded[row*3];values=list(decoded[row*3+1:row*3+3]);h.s.require(kind in range(5),'PNG filter differs')
        for i in range(2):
            a=values[i-1] if i else 0;b=previous[i];c=previous[i-1] if i else 0
            delta=0
            if kind==1:delta=a
            elif kind==2:delta=b
            elif kind==3:delta=(a+b)//2
            elif kind==4:
                p=a+b-c;d=[abs(p-a),abs(p-b),abs(p-c)];delta=[a,b,c][d.index(min(d))]
            values[i]=(values[i]+delta)&255
        pixels+=values;previous=values
    h.s.require(pixels==[7]*4,'Independent PNG pixels differ')


def validate(record,repo,files):
    h.s.require(record['schemaVersion']==1 and record['status']=='verified-local-headless-51-aot-evidence'
                and record['sourceBaseCommit']==SOURCE_BASE and record['packageSourceCommit']==h.PACKAGE_COMMIT
                and record['packageRunId']==h.PACKAGE_RUN and record['coverage']==COVERAGE and record['limits']==h.LIMITS
                and record['sourceInputs']==own(repo),'Exact headless AOT source/scope differs')
    h.s.require(record['files']==inventory(files),'Retained headless AOT file inventory differs')
    read=lambda name:json.loads(files[name])
    parent=h.s.read(repo/h.PARENT)
    h.s.require(record['parentEvidence']==h.s.file_row(repo/h.PARENT,repo)
                and parent['executedSourceCommit']==h.PACKAGE_COMMIT and parent['runId']==h.PACKAGE_RUN,
                'Actual accepted original headless package provenance required')
    audit=read('independent-execution-audit.json')
    h.s.require(audit['status']=='independently-verified-six-local-headless-aot-executions'
                and all(audit[k]==COVERAGE[k] for k in ['publishes','executions','pngImages','mjpgFrames','guiNegativeChecks','fullOnnxInferences'])
                and audit['limits']==h.LIMITS and len(audit['results'])==6,'Independent numerical/media audit differs')
    for profile in ['full','mini']:
        root='producer-'+profile+'/';producer=read(root+'build/producer.json');inputs=producer['sourceInputs']
        h.s.require(producer['status']=='verified-local-headless-aot-publish' and producer['profile']==inputs['profile']==profile
                    and producer['sdk']==h.SDK and producer['runtime']==h.RUNTIME and producer['warningCount']==0
                    and all(producer[k] is True for k in ['publishAot','publishTrimmed','publishSingleFile','selfContained','nugetAuditEnabled','freshCache'])
                    and producer['trimMode']=='partial' and producer['limits']==h.LIMITS and inputs['limits']==h.LIMITS
                    and inputs['sourceBaseCommit']==SOURCE_BASE and inputs['packageSourceCommit']==h.PACKAGE_COMMIT
                    and inputs['packageRunId']==h.PACKAGE_RUN,'Measured native publish contract differs')
        h.s.require(inputs['sourceFiles']==[h.s.row(files['source/'+n],n) for n in sorted(h.SOURCES)]
                    and all(files['source/'+n]==(repo/n).read_bytes().replace(b'\r\n',b'\n') for n in h.SOURCES),
                    'Actual executed AOT source snapshot differs')
        assets=read(root+'build/project.assets.json')
        for name in ['Microsoft.DotNet.ILCompiler','runtime.linux-x64.Microsoft.DotNet.ILCompiler','Microsoft.NET.ILLink.Tasks']:
            h.s.require(name+'/'+h.RUNTIME in assets['libraries'],'Actual AOT compiler/linker version differs')
        h.s.require(read('original-packages.json')==original_packages(repo),'Original accepted parent package hashes differ')
        original={r['profile']:r for r in read('original-packages.json')}
        h.s.require(inputs['packages']==[original['managed'],original[profile]],'Exact original package input set differs')
        for package in inputs['packages']:
            restored=one(r for r in producer['restoredPackages'] if Path(r['path']).name.casefold()==package['path'].casefold())
            h.s.require(restored['bytes']==package['bytes'] and restored['sha256']==package['sha256'],'Actual restored original package differs')
        native={r['path']:r for r in inputs['nativeFiles']};published={r['path']:r for r in producer['publishedFiles']}
        h.s.require(len(native)==(49 if profile=='full' else 19) and set(native)=={n for n in published if '.so' in n}
                    and all(published[n]==r for n,r in native.items()) and not any(n.endswith('.dll') for n in published),
                    'Published original native bytes/managed DLL boundary differs')
        binary=files[root+'build/HostedLinuxAotConsumer'];needed=executable(binary)
        h.s.require(h.s.row(binary,'HostedLinuxAotConsumer')==published['HostedLinuxAotConsumer'],'Actual AOT executable binding differs')
        row=one(r for r in producer['elfFiles'] if r['file']['path']=='HostedLinuxAotConsumer')
        h.s.require(row['elf']['needed']==needed and row['file']==published['HostedLinuxAotConsumer'],'Actual AOT readelf identity differs')
        rawlogs=b'\n'.join(files[root+'build/'+n+'.'+stream+'.log'] for n in ['restore','publish'] for stream in ['stdout','stderr'])
        h.s.require(not re.search(rb'\bwarning\s+(?:IL|NU|CS|NETSDK)\d+\s*:',rawlogs,re.I),'Actual AOT build warning differs')
        for distro,image in h.IMAGES.items():
            base='consumers/'+profile+'-'+distro+'/';result=read(base+'execution/consumer.json')
            before,after,final=(read(base+n+'.stdout.log')[0] for n in ['before-disconnect-inspect','disconnected-inspect','final-inspect'])
            h.s.require(before['State']['Running'] is True and before['NetworkSettings']['Networks']
                        and after['State']['Running'] is True and after['NetworkSettings']['Networks']=={}
                        and final['State']['Running'] is False and final['State']['OOMKilled'] is False
                        and final['NetworkSettings']['Networks']=={} and after['Config']['Image']==image
                        and {(r['Destination'],r['RW']) for r in after['Mounts']}=={('/kit',False),('/initialize.sh',False),('/results',True)},
                        'Actual independent consumer isolation differs')
            h.s.require(result['status']=='verified-local-headless-aot-execution' and result['profile']==profile
                        and result['limits']==h.LIMITS and result['publishedFiles']==producer['publishedFiles'] and result['exitCode']==0
                        and all(result[k] is True for k in ['dotnetAbsent','compilerAbsent','producerPathsAbsent','loaderOverridesAbsent','disconnected']),
                        'Actual no-dotnet headless AOT consumer differs')
            fields,loaded=h.parse_result(files[base+'execution/execute.stdout.log'].decode(),profile)
            h.s.require(fields==result['results'] and loaded==result['loadedNativeFiles'],'Raw actual AOT result differs')
            for n,k in [('execute.stdout.log','stdout'),('execute.stderr.log','stderr'),('pixels.png','png'),('three-frames.avi','video')]:
                h.s.require(h.s.row(files[base+'execution/'+n],n)==result[k],'Actual output file bytes differ')
            png(files[base+'execution/pixels.png'])
            avi=files[base+'execution/three-frames.avi']
            h.s.require(avi[:4]==b'RIFF' and avi[8:12]==b'AVI ' and h.s.sha(avi)==fields['videoSha256']
                        and h.s.sha(files[base+'execution/pixels.png'])==fields['pngSha256'],'Actual PNG/AVI output digest differs')
            measured=one(r for r in audit['results'] if r['profile']==profile and r['distro']==distro)
            h.s.require(measured['mjpgFrames']==3 and measured['pngPixelsVerified'] is True
                        and measured['aotExecutable']==published['HostedLinuxAotConsumer'],'Independent actual-media result differs')


def collect(repo,root):
    audit=h.s.read(root/'independent-execution-audit.json')
    h.s.require(audit['status']=='independently-verified-six-local-headless-aot-executions','Collect only accepted actual executions')
    files={}
    for n in ['independent-execution-audit.json','audit-executions.py','preparation.json']:
        files[n]=(root/n).read_bytes()
    for n in h.SOURCES:files['source/'+n]=(root/'kit-full/source'/n).read_bytes()
    for n in ['producer-init.sh','consumer-init.sh','runner-ca-certificates.pem']:files['bootstrap/'+n]=(root/'toolchain'/n).read_bytes()
    for profile in ['full','mini']:
        folder=root/('producer-'+profile)
        for path in folder.rglob('*'):
            if path.is_file() and 'publish' not in path.relative_to(folder).parts:
                files['producer-'+profile+'/'+path.relative_to(folder).as_posix()]=path.read_bytes()
        files['producer-'+profile+'/build/HostedLinuxAotConsumer']=(folder/'build/publish/HostedLinuxAotConsumer').read_bytes()
        folder=root/'consumers'
        for path in folder.glob(profile+'-*/*'):
            if path.is_file():files['consumers/'+path.relative_to(folder).as_posix()]=path.read_bytes()
        for path in folder.glob(profile+'-*/execution/*'):
            if path.is_file():files['consumers/'+path.relative_to(folder).as_posix()]=path.read_bytes()
    files['original-packages.json']=json.dumps(h.s.read(repo/'artifacts/hosted-linux-headless51/runs/47758350699/independent-audit.json')['packages'],indent=2).encode()
    record=dict(schemaVersion=1,status='verified-local-headless-51-aot-evidence',sourceBaseCommit=SOURCE_BASE,
                packageSourceCommit=h.PACKAGE_COMMIT,packageRunId=h.PACKAGE_RUN,coverage=COVERAGE,limits=h.LIMITS,
                sourceInputs=own(repo),parentEvidence=h.s.file_row(repo/h.PARENT,repo),files=inventory(files))
    record['$schema']=Path(PREFIX).name+'-evidence.schema.json'
    validate(record,repo,files);raw=h.s.zip_bytes(files)
    target=repo/PREFIX;target.mkdir(exist_ok=True);h.s.require(not (target/'evidence.zip').exists(),'Preserve previous evidence archive')
    (target/'evidence.zip').write_bytes(raw);record['archive']=h.s.row(raw,PREFIX+'/evidence.zip')
    h.s.save(repo/(PREFIX+'-evidence.json'),record)


def negatives(record,repo,files):
    count=0
    def reject(changed,data):
        nonlocal count
        try:validate(changed,repo,data)
        except (ValueError,KeyError,IndexError,struct.error,zlib.error):count+=1
        else:raise AssertionError('False headless AOT scope accepted')
    for field,value in [('sourceBaseCommit','0'*40),('packageSourceCommit','0'*40),('packageRunId',1)]:
        changed=copy.deepcopy(record);changed[field]=value;reject(changed,files)
    for field in h.LIMITS:
        changed=copy.deepcopy(record);changed['limits'][field]=True;reject(changed,files)
    for field in COVERAGE:
        changed=copy.deepcopy(record);changed['coverage'][field]+=1;reject(changed,files)
    changes=[('producer-full/build/producer.json',lambda r:r.update(warningCount=1)),
             ('producer-mini/build/producer.json',lambda r:r.update(publishAot=False)),
             ('consumers/full-ubuntu22/disconnected-inspect.stdout.log',lambda r:r[0]['NetworkSettings'].update(Networks={'bridge':{}})),
             ('consumers/mini-debian12/execution/consumer.json',lambda r:r.update(dotnetAbsent=False)),
             ('consumers/full-ubuntu24/execution/consumer.json',lambda r:r['results'].update(dynamicCodeSupported='true'))]
    for name,change in changes:
        data=dict(files);value=json.loads(data[name]);change(value);data[name]=(json.dumps(value)+'\n').encode()
        changed=copy.deepcopy(record);changed['files']=inventory(data);reject(changed,data)
    for name in ['producer-mini/build/HostedLinuxAotConsumer','consumers/full-ubuntu22/execution/pixels.png']:
        data=dict(files);data[name]=b'X'+data[name][1:];changed=copy.deepcopy(record);changed['files']=inventory(data);reject(changed,data)
    return count


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--repository-root',type=Path,default=Path(__file__).resolve().parents[1])
    p.add_argument('--collect-root',type=Path);a=p.parse_args();repo=a.repository_root.resolve()
    if a.collect_root:collect(repo,a.collect_root.resolve())
    record=h.s.read(repo/(PREFIX+'-evidence.json'));raw=(repo/record['archive']['path']).read_bytes()
    h.s.require(record['archive']==h.s.row(raw,PREFIX+'/evidence.zip'),'Actual headless AOT archive digest differs')
    files=h.s.unzip(raw);validate(record,repo,files);count=negatives(record,repo,files)
    print('HEADLESS_51_AOT_EVIDENCE_OK publishes=2 no_dotnet_executions=6 png=6 mjpg_frames=18 rejected='+str(count))


if __name__=='__main__':main()
