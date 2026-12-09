"""Retain primary libpng advisory/source review and benign isolated library controls."""
import argparse
import copy
import gzip
import hashlib
import io
import json
from pathlib import Path
import struct
import subprocess
import zipfile
import zlib

PREFIX = 'packaging/release/opencv-5.1.0-libpng-review'
UPSTREAM = 'e4f78fbcf1a773fbed69e14500e8b734963eb585'
FIX = 'aa77ef38c17ab2fc1b41bec09fb973c6a386641d'
PATCH = 'packaging/runtime/patches/opencv-5.1.0-libpng-stream-detach.patch'
TARGET = '3rdparty/libpng/pngrutil.c'
BEFORE = '748f956c603df9bafeaf82ad23f5d9ce57e2d7b0be21a68868eba46615cf8ddc'
AFTER = '1a493c2e753105bf3a6532156427386cc90f1702db62d69b96b8d90b02a837fe'
OWN = ['scripts/Apply-LibPng51StreamPatch.ps1','scripts/Test-LibPng51StreamPatch.ps1','scripts/Test-LibPng51ReviewEvidence.ps1',
       'scripts/LibPng51ReviewEvidence.py','scripts/fixtures/libpng51-stream/CMakeLists.txt',
       'scripts/fixtures/libpng51-stream/stream_state.c','scripts/fixtures/libpng51-stream/run-controls.py',
       PATCH,PREFIX+'-evidence.schema.json']
REFS = ['packaging/release/opencv-5.1.0-windows-components-evidence.json',
        'packaging/release/opencv-5.1.0-windows-components/full-graph.json.gz',
        'packaging/release/opencv-5.1.0-windows-components/mini-graph.json.gz',
        'packaging/release/opencv-5.1.0-linux-thirdparty-evidence.json']
LIMITS = dict.fromkeys(['invalidInputUsed','unsafeReadSequenceUsed','memoryCorruptionReproduced','managedExploitabilityDemonstrated',
    'allCallPathsAudited','productionDefaultIntegrated','runtimePackagesRebuilt','historicalPackagesRemediated',
    'allComponentsReviewed','releaseApproved','publicationAllowed'], False)


def require(value, message):
    if not value:
        raise ValueError(message)


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def row(path, raw):
    return dict(path=path, bytes=len(raw), sha256=sha(raw))


def canonical(raw):
    return (raw.decode('utf-8-sig').replace('\r\n','\n').replace('\r','\n').rstrip()+'\n').encode()


def bindings(repo):
    result = {}
    for profile in ['full','mini']:
        graph = json.loads(gzip.decompress((repo/('packaging/release/opencv-5.1.0-windows-components/'+profile+'-graph.json.gz')).read_bytes()))
        node = next(x for x in graph['nodes'] if x['path'].lower()=='roots/opencv/'+TARGET)
        result['windows'+profile.title()] = dict(runId=graph['runId'], sourceCommit=graph['sourceCommit'], source=node)
    linux = json.loads((repo/REFS[-1]).read_bytes())
    payload = linux['producer']['buildEvidence']
    require(sha(payload['text'].encode()) == payload['sha256'], 'Original Linux embedded build-evidence bytes differ')
    graph = json.loads(payload['text'])
    result['linuxFull'] = dict(source=next(x for x in graph['observedFileManifest'] if x['path'].endswith('/'+TARGET)),
                              gitObject=next(x for x in graph['upstreamGitObjects'] if x['path'].endswith('/'+TARGET)),
                              archive=next(x for x in graph['archives'] if x['path']=='3rdparty/lib/liblibpng.a'))
    return result


def validate(record, files, repo):
    require(record['status']=='reviewed-source-with-benign-patched-library-controls' and record['schemaVersion']==1
            and record['limits']==LIMITS and record['upstreamOpenCvCommit']==UPSTREAM and record['fixCommit']==FIX
            and record['libpngVersion']=='1.6.57' and record['advisory']=='GHSA-qvg3-h654-xq3j / CVE-2026-46675', 'Review scope/limits differ')
    subprocess.run(['git','-C',str(repo),'merge-base','--is-ancestor',record['reviewBaseCommit'],'HEAD'],check=True,capture_output=True)
    require(record['generatorInputs']==[row(n,canonical((repo/n).read_bytes())) for n in OWN], 'Current patch/review tooling differs')
    require(record['references']==[row(n,(repo/n).read_bytes()) for n in REFS], 'Original build provenance changed')
    require(record['sourceBindings']==bindings(repo), 'Actual observed libpng build inputs differ')
    require(record['files']==[row(n,b) for n,b in sorted(files.items())], 'Retained raw proof inventory differs')
    for name in OWN:
        require(files['executed/'+name]==canonical((repo/name).read_bytes()), 'Executed source/tooling differs')
    manifest=json.loads(files['inputs/official-source-inputs.json'])
    require(len(manifest)==58 and len({x['path'] for x in manifest})==58, 'Exact official codec/source review scope required')
    for item in manifest:
        raw=files['original/'+item['path']]
        blob=hashlib.sha1(b'blob '+str(len(raw)).encode()+b'\0'+raw).hexdigest()
        require(item==dict(path=item['path'],bytes=len(raw),sha256=sha(raw),gitBlob=blob), 'Official source Git blob/content differs')
    require(sha(files['original/'+TARGET])==BEFORE and sha(canonical(files['patched/'+TARGET]))==AFTER, 'Reviewed original/patched source differs')
    require(sha(files['original/3rdparty/libpng/png.h'])=='c1a2804226f10b6019e782f04543a514ac8888ee9ca39db93ba9cbe0649bc46a', 'Vendored libpng version/header differs')
    for key in ['windowsFull','windowsMini']:
        expected=files['original/'+TARGET].replace(b'\n',b'\r\n')
        source=record['sourceBindings'][key]['source']
        require(source['sha256']==sha(expected) and source['bytes']==len(expected), 'Windows CRLF source is not the official reviewed input')
    require(record['sourceBindings']['linuxFull']['source']['sha256']==BEFORE
            and record['sourceBindings']['linuxFull']['gitObject']['gitBlob']==next(x['gitBlob'] for x in manifest if x['path']==TARGET), 'Linux observed input differs from official source')
    fix=json.loads(files['inputs/fix.json'])
    require(fix['sha']==FIX and len(fix['files'])==1 and fix['files'][0]['filename']=='pngrutil.c', 'Exact primary upstream fix required')
    upstream_patch=files['inputs/upstream.patch']
    projected=upstream_patch.decode().replace('a/pngrutil.c','a/3rdparty/libpng/pngrutil.c').replace('b/pngrutil.c','b/3rdparty/libpng/pngrutil.c').encode()
    require(projected==(repo/PATCH).read_bytes() and sha(projected)=='d43e95a5478bdc07e4e4d02f4baea2d4a0655810caecf5e0bfe797084b23ac50', 'Local patch must be unchanged upstream fix with only path projection')
    # Reapply the retained primary diff through Git in a disposable directory.
    import tempfile
    with tempfile.TemporaryDirectory(prefix='opencv-libpng-review-') as temporary:
        root=Path(temporary);path=root/TARGET;path.parent.mkdir(parents=True);path.write_bytes(files['original/'+TARGET])
        subprocess.run(['git','-C',str(root),'apply','--check',str((repo/PATCH).resolve())],check=True,capture_output=True)
        subprocess.run(['git','-C',str(root),'apply',str((repo/PATCH).resolve())],check=True,capture_output=True)
        require(canonical(path.read_bytes())==canonical(files['patched/'+TARGET]), 'Official patch does not reproduce measured fixed source')
    advisory=json.loads(files['inputs/advisory.json'])
    require(advisory['ghsa_id']=='GHSA-qvg3-h654-xq3j' and advisory['cve_id']=='CVE-2026-46675'
            and FIX in advisory['description'] and '1.6.59' in advisory['vulnerabilities'][0]['patched_versions'], 'Primary advisory identity/fixed version differs')
    advisories=json.loads(files['inputs/advisories.json'])
    require(len(advisories)==13 and any(x['ghsa_id']==advisory['ghsa_id'] for x in advisories), 'Full primary libpng advisory snapshot required')
    sequence=files['original/modules/imgcodecs/src/grfmt_png.cpp'].decode()
    require(sequence.count('png_read_end(')==1 and sequence.index('png_read_update_info( m_png_ptr, m_info_ptr );')<sequence.index('png_read_image( m_png_ptr, buffer );')<sequence.index('png_read_end( m_png_ptr, m_info_ptr);'), 'Reviewed OpenCV sequential call order changed')
    for name in ['ztxt.png','itxt.png','iccp.png']:
        raw=files['fixtures/'+name]
        require(len(raw)<1024, 'Small ordinary PNG fixture required')
        position=8; chunks=[]; require(raw[:8]==b'\x89PNG\r\n\x1a\n', 'PNG fixture signature differs')
        while position<len(raw):
            length=struct.unpack_from('>I',raw,position)[0];kind=raw[position+4:position+8];payload=raw[position+8:position+8+length]
            require(zlib.crc32(kind+payload)==struct.unpack_from('>I',raw,position+8+length)[0], 'Fixture PNG CRC differs')
            chunks.append((kind,payload))
            position+=12+length
        require(position==len(raw), 'Fixture PNG boundary differs')
        require(chunks[0]==(b'IHDR',struct.pack('>IIBBBBB',1,1,8,2,0,0,0)) and chunks[-1]==(b'IEND',b''), 'Exact ordinary PNG geometry/layout required')
        require(zlib.decompress(b''.join(b for k,b in chunks if k==b'IDAT'))==b'\0\x11\x22\x33', 'Independent standard-library RGB scanline decode failed')
    expected_controls=[]
    for platform in ['windows','linux']:
        for state in ['original','patched']:
            prefix=platform+'/'+state
            raw=files[prefix+'-run.stdout.log'];data=json.loads(raw)
            failures=3 if state=='original' else 0
            require(data['libpngVersion']=='1.6.57' and data['lifecycleContractFailures']==failures and not data['invalidInputUsed']
                    and not data['unsafeReadSequenceUsed'] and [x['case'] for x in data['rows']]==[1,2,3]
                    and all(x['pixelsVerified'] and x['detached']==(state=='patched') for x in data['rows']), 'Actual benign original/patched lifecycle results differ')
            require(files[prefix+'-run.stderr.log']==b'', 'Normal fixture decoding must not emit libpng errors')
            for stage in ['configure','build','run']:
                execution=json.loads(files[prefix+'-'+stage+'.execution.json'])
                require(execution['exitCode']==(2 if state=='original' and stage=='run' else 0) and execution['elapsedSeconds']>=0, 'Actual successful configure/build and expected lifecycle run required')
            expected_controls.append(dict(platform=platform,state=state,cases=3,lifecycleContractFailures=failures,pixelsVerified=True,result=row(prefix+'-run.stdout.log',raw)))
            directory=prefix+'/'
            binary='stream_state.exe' if platform=='windows' else 'stream_state'
            lib='review_png.lib' if platform=='windows' else 'libreview_png.a'
            require(len(files[directory+binary])>100000 and len(files[directory+lib])>300000, 'Actual rebuilt library and control executable required')
            require(files[directory+lib][:8]==b'!<arch>\n', 'Actual static libpng archive required')
            require(files[directory+binary][:2]==b'MZ' if platform=='windows' else files[directory+binary][:4]==b'\x7fELF', 'Actual target binary format required')
    require(record['controls']==expected_controls, 'Consumer summaries differ from retained actual outputs')


def collect(repo, root):
    files={}
    for folder in ['inputs','original','fixtures']:
        for p in (root/folder).rglob('*'):
            if p.is_file(): files[p.relative_to(root).as_posix()]=p.read_bytes()
    files['patched/'+TARGET]=(root/'patched'/TARGET).read_bytes()
    for name in OWN:files['executed/'+name]=canonical((repo/name).read_bytes())
    for platform in ['windows','linux']:
        controls=root/(platform+'-controls')
        for p in controls.iterdir():
            if p.is_file():files[platform+'/'+p.name]=p.read_bytes()
        for state in ['original','patched']:
            directory=controls/state
            for p in directory.rglob('*'):
                if p.is_file() and (p.name in ['CMakeCache.txt','zconf.h','stream_state','stream_state.exe','review_png.lib','review_zlib.lib','libreview_png.a','libreview_zlib.a']
                        or p.suffix in ['.obj','.o'] or p.name in ['flags.make','build.make','link.txt','CMakeCCompiler.cmake']):
                    files[platform+'/'+state+'/'+p.relative_to(directory).as_posix()]=p.read_bytes()
    record={'$schema':Path(PREFIX).name+'-evidence.schema.json','schemaVersion':1,'status':'reviewed-source-with-benign-patched-library-controls',
            'reviewBaseCommit':subprocess.check_output(['git','-C',str(repo),'rev-parse','HEAD'],text=True).strip(),
            'upstreamOpenCvCommit':UPSTREAM,'libpngVersion':'1.6.57','advisory':'GHSA-qvg3-h654-xq3j / CVE-2026-46675','fixCommit':FIX,
            'generatorInputs':[row(n,canonical((repo/n).read_bytes())) for n in OWN], 'references':[row(n,(repo/n).read_bytes()) for n in REFS],
            'sourceBindings':bindings(repo),'controls':[], 'files':[row(n,b) for n,b in sorted(files.items())], 'limits':LIMITS,
            'limitations':['The vendored source version falls within the primary advisory range. The reviewed OpenCV sequential call site reads image rows first; this is not a complete audit of all consumers or proof of managed exploitability.',
                           'Original and patched isolated libraries decode three ordinary valid PNGs per platform. Internal state is compared without dereferencing stale buffers or using the affected read sequence; no memory-corruption reproducer is included.',
                           'The helper preserves libpng 1.6.57 version metadata and applies only the exact upstream stream-detachment fix. Default-flow integration, runtime-package rebuilds, all-RID consumers and broader component review remain follow-up work. Historical packages retain their original bytes.']}
    for platform in ['windows','linux']:
        for state in ['original','patched']:
            name=platform+'/'+state+'-run.stdout.log';raw=files[name];data=json.loads(raw)
            record['controls'].append(dict(platform=platform,state=state,cases=3,lifecycleContractFailures=data['lifecycleContractFailures'],pixelsVerified=True,result=row(name,raw)))
    validate(record,files,repo)
    path=repo/PREFIX/'evidence.zip';path.parent.mkdir(parents=True,exist_ok=True)
    require(not path.exists(),'Preserve existing review evidence archive')
    with zipfile.ZipFile(path,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as z:
        for name,raw in sorted(files.items()):
            info=zipfile.ZipInfo(name,(2000,1,1,0,0,0));info.compress_type=zipfile.ZIP_DEFLATED;z.writestr(info,raw)
    record['archive']=row(PREFIX+'/evidence.zip',path.read_bytes())
    (repo/(PREFIX+'-evidence.json')).write_text(json.dumps(record,indent=2)+'\n',encoding='utf-8',newline='\n')
    print('LIBPNG_51_REVIEW_COLLECTED platforms=2 benign_decodes=12 patched_lifecycle_passes=6',flush=True)


def verify(repo):
    record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes());raw=(repo/PREFIX/'evidence.zip').read_bytes()
    require(record['archive']==row(PREFIX+'/evidence.zip',raw),'Retained libpng proof ZIP differs')
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        require(z.testzip() is None and len(z.namelist())==len(set(z.namelist())),'Archive CRC or duplicate paths differ');files={n:z.read(n) for n in z.namelist()}
    validate(record,files,repo)
    rejected=0
    def negative(change_record=None,change_files=None):
        nonlocal rejected
        r=copy.deepcopy(record);f=dict(files)
        if change_record:change_record(r)
        if change_files:
            change_files(f);r['files']=[row(n,b) for n,b in sorted(f.items())]
        try:validate(r,f,repo)
        except (ValueError,KeyError,subprocess.CalledProcessError,StopIteration,struct.error,zlib.error):rejected+=1;return
        raise ValueError('Semantic tampering fixture accepted')
    for key in LIMITS:negative(lambda r,key=key:r['limits'].__setitem__(key,True))
    negative(lambda r:r.__setitem__('fixCommit','0'*40))
    negative(lambda r:r['sourceBindings']['windowsFull']['source'].__setitem__('sha256','0'*64))
    negative(lambda r:r['controls'].pop())
    negative(change_files=lambda f:f.__setitem__('patched/'+TARGET,f['original/'+TARGET]))
    negative(change_files=lambda f:f.__setitem__('windows/patched-run.stdout.log',f['windows/original-run.stdout.log']))
    negative(change_files=lambda f:f.__setitem__('linux/patched-run.stdout.log',b'{}'))
    negative(change_files=lambda f:f.__setitem__('fixtures/ztxt.png',f['fixtures/ztxt.png'][:-1]))
    print('LIBPNG_51_REVIEW_EVIDENCE_OK platforms=2 benign_decodes=12 patched_lifecycle_passes=6 primary_advisories=13 negative_fixtures='+str(rejected)+' runtime_packages_rebuilt=false',flush=True)


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--repository-root',type=Path,required=True);parser.add_argument('--collect-root',type=Path)
    args=parser.parse_args();repo=args.repository_root.resolve()
    if args.collect_root:collect(repo,args.collect_root.resolve())
    else:verify(repo)
