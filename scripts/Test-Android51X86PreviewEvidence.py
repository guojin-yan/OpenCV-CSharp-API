"""Check retained Android 5.1 originals without promoting platform support."""
import argparse
import base64
import copy
from functools import lru_cache
import hashlib
import json
from pathlib import Path
import re
import shlex
import struct
import subprocess
import sys
import xml.etree.ElementTree as ET
import zipfile
import zlib

import Linux51Security as s
import Android51Elf as android_elf

COMMIT = '6db243df9188c151fb1b8e670f6dfe15f6ea4c92'
RUNS = {'full': 47103221946, 'mini': 47103230599}
PREFIX = 'packaging/release/opencv-5.1.0-hosted-android-x86-preview'
OWN = sorted([PREFIX+'-evidence.schema.json', 'scripts/Test-Android51X86PreviewEvidence.py',
              'scripts/Test-Android51X86PreviewEvidence.ps1', 'scripts/Linux51Security.py', 'scripts/Android51Elf.py'])
LIMITS = dict(publicationAllowed=False, activeIdentityPromoted=False, physicalDeviceValidated=False,
              armValidated=False, x64Validated=False, nativeAotValidated=False, completeThirdPartyReview=False,
              allRidsRemediated=False, finalReleaseSbomApproved=False)
SYSTEM = {'libc.so','libm.so','libdl.so','liblog.so','libz.so','libandroid.so',
          'libjnigraphics.so','libmediandk.so','libcamera2ndk.so','libvulkan.so'}


def one(values):
    values = list(values)
    s.require(len(values) == 1, 'Expected one measured value')
    return values[0]


@lru_cache(maxsize=128)
def git(repo, name):
    return subprocess.check_output(['git', '-C', str(repo), 'show', COMMIT+':'+name]).replace(b'\r\n', b'\n')


def own(repo):
    return [s.row((repo/name).read_bytes().replace(b'\r\n', b'\n'), name) for name in OWN]


def inventory(files):
    return [s.row(raw, name) for name,raw in sorted(files.items())]


def bind(files, rows):
    s.require(inventory(files) == rows, 'Measured file inventory differs')


@lru_cache(maxsize=64)
def elf(raw):
    s.require(raw[:6] == b'\x7fELF\x01\x01' and struct.unpack_from('<HH', raw, 16) == (3,3), 'Android x86 shared object required')
    headers_at = struct.unpack_from('<I', raw, 28)[0]
    stride,count = struct.unpack_from('<HH', raw, 42)
    s.require(stride == 32 and headers_at+stride*count <= len(raw), 'Invalid ELF headers')
    headers = [struct.unpack_from('<IIIIIIII', raw, headers_at+i*stride) for i in range(count)]
    alignments = [h[7] for h in headers if h[0] == 1]
    sections = android_elf.sections(raw, 'android-x86')
    strings = sections['.dynstr']
    string = lambda at: strings[at:strings.index(b'\0', at)].decode()
    dynamic = list(struct.iter_unpack('<iI', sections['.dynamic']))
    needed = [string(v) for k,v in dynamic if k == 1]
    sonames = [string(v) for k,v in dynamic if k == 14]
    s.require(not any(k in [15,29] for k,v in dynamic), 'ELF loader override found')
    exports = {string(n) for n,value,size,info,other,section in struct.iter_unpack('<IIIBBH', sections['.dynsym'])
               if section and info >> 4 in [1,2] and other & 3 == 0 and string(n).startswith('jyppx_ocv_')}
    interpreters = [raw[h[1]:h[1]+h[4]] for h in headers if h[0] == 3]
    return needed,sonames,exports,alignments,interpreters


def png(raw):
    s.require(raw.startswith(b'\x89PNG\r\n\x1a\n'), 'Actual PNG required')
    offset, chunks = 8, []
    while offset < len(raw):
        size = struct.unpack_from('>I', raw, offset)[0]
        kind, body = raw[offset+4:offset+8], raw[offset+8:offset+8+size]
        s.require(offset+12+size <= len(raw) and zlib.crc32(kind+body) == struct.unpack_from('>I', raw, offset+8+size)[0], 'PNG CRC differs')
        chunks.append((kind,body)); offset += 12+size
    s.require(chunks[0][0] == b'IHDR' and chunks[-1] == (b'IEND',b'') and offset == len(raw), 'PNG structure differs')
    s.require(struct.unpack('>IIBBBBB', chunks[0][1]) == (8,8,8,0,0,0,0), 'PNG shape/type differs')
    rows = zlib.decompress(b''.join(b for k,b in chunks if k == b'IDAT'))
    s.require(len(rows) == 72, 'PNG raster length differs')
    previous = [0]*8
    for start in range(0,72,9):
        kind, current = rows[start], []
        s.require(kind in range(5), 'Unknown PNG filter')
        for col,value in enumerate(rows[start+1:start+9]):
            left, up, diagonal = (current[col-1] if col else 0), previous[col], (previous[col-1] if col else 0)
            prediction = left+up-diagonal
            distances = [abs(prediction-v) for v in [left,up,diagonal]]
            paeth = [left,up,diagonal][distances.index(min(distances))]
            current.append((value+[0,left,up,(left+up)//2,paeth][kind]) & 255)
        s.require(current == [7]*8, 'PNG exact pixels differ')
        previous = current


def validate(record, repo, files):
    s.require(record['schemaVersion'] == 1 and record['status'] == 'verified-hosted-android-x86-51-preview'
              and record['executedSourceCommit'] == COMMIT and record['runs'] == RUNS and record['rid'] == 'android-x86'
              and record['openCvVersion'] == record['packageVersion'] == '5.1.0' and record['nativeAbi'] == 1
              and record['independentUpstreamBuilds'] is True and record['sourceInputs'] == own(repo)
              and record['limits'] == LIMITS and set(record['profiles']) == set(RUNS), 'Android measured source/scope differs')
    s.require(record['coverage'] == dict(invariantsPerRun=164, managedFrameworks=15, fullNativeFiles=18, miniNativeFiles=7,
              fullExports=2669, miniExports=527, emulatorApi=29, packageConsumers=2, disconnectedExecutions=2,
              protobufObjects=42, deviceProbeCases=18, deviceProbeExecutions=2, nativeAotConsumers=0), 'Android coverage differs')
    bind(files, record['files'])
    for profile, run_id in RUNS.items():
        base = profile+'/'
        data = {name[len(base):]:raw for name,raw in files.items() if name.startswith(base)}
        read = lambda name: json.loads(data[name])
        run,jobs,artifacts = (read(name+'.json') for name in ['run','jobs','artifacts'])
        s.require(run['id'] == run_id and run['head_sha'] == COMMIT and run['head_branch'] == 'opencv5.x'
                  and run['path'] == '.github/workflows/runtime-input.yml' and run['event'] == 'workflow_dispatch'
                  and run['run_attempt'] == 1 and run['status'] == 'completed' and run['conclusion'] == 'success'
                  and run['repository']['full_name'] == 'guojin-yan/OpenCV-CSharp-API', 'Successful exact Android run required')
        s.require(jobs['total_count'] == len(jobs['jobs']) == 7 and all(j['run_id'] == run_id and j['head_sha'] == COMMIT
                  and j['status'] == 'completed' and j['conclusion'] in ['success','skipped'] for j in jobs['jobs']), 'Android job identity/status differs')
        job = one(j for j in jobs['jobs'] if j['name'].startswith('produce-android ('))
        s.require(job['name'] == 'produce-android (android-x86, '+profile+', ubuntu-24.04, x86)'
                  and job['conclusion'] == 'success' and job['labels'] == ['ubuntu-24.04'], 'ABI/profile-matched producer required')
        for name in ['Check project invariants','Verify pinned Android SDK and NDK','Fetch OpenCV source for Android',
                     'Build and audit Android runtime input','Retain current Android x64 or x86 native build inputs',
                     'Build same-run managed and Android runtime packages','Install pinned .NET Android workload',
                     'Build Android package consumer APK','Run Android emulator loading smoke']:
            s.require(one(step for step in job['steps'] if step['name'] == name)['conclusion'] == 'success', 'Required Android step did not pass')
        log = re.sub(r'\x1b\[[0-9;]*m', '', data['producer.log'].decode('utf-8-sig'))
        declared = re.findall(r'^\s+Name = "([^"\n]+)"\s*$', git(repo,'scripts/Test-ProjectInvariants.ps1').decode(), re.M)
        s.require(len(declared) == 164 and declared == re.findall(r'Z ==> ([^\r\n]+)',log) == re.findall(r'Z <== ([^\r\n]+) passed',log)
                  and 'Project invariant guard suite passed. Guards run: 164.' in log and 'semantic_rejections=69' in log
                  and 'fixture_cases=7 real_ndk_download=false' in log, 'Complete ordered Android invariant suite differs')
        if b'Test-Android51SmokeCompilation.ps1' in git(repo,'scripts/Test-Android51PreviewWorkflow.ps1'):
            s.require('actual_sample=true cases=4 android_sdk_compilation=false native_execution=false' in log
                      and 'source_sha256='+s.sha(git(repo,'samples/AndroidSmoke/MainActivity.cs')) in log, 'Actual sample managed compiler check differs')
        s.require(artifacts['total_count'] == len(artifacts['artifacts']) == 2 and {r['name'] for r in artifacts['artifacts']}
                  == {'runtime-input-android-x86-'+profile,'android-proof-android-x86-'+profile}, 'Android artifact closure differs')
        measured = record['profiles'][profile]
        logical = 'artifacts/hosted-android-x86-preview51/log-fix/runs/'+str(run_id)
        s.require(measured['artifactRoot'] == logical and len(measured['artifacts']) == 2, 'Original artifact root differs')
        for artifact in artifacts['artifacts']:
            original = one(r for r in measured['artifacts'] if r['name'] == artifact['name'])
            s.require(original['id'] == artifact['id'] and original['archive']['bytes'] == artifact['size_in_bytes']
                      and artifact['digest'] == 'sha256:'+original['archive']['sha256'] and not artifact['expired']
                      and original['archive']['path'] == logical+'/'+artifact['name']+'.zip'
                      and artifact['workflow_run']['id'] == run_id and artifact['workflow_run']['head_sha'] == COMMIT, 'Original API artifact binding differs')
        build,apk,emulator = (read(name) for name in ['proof/build-inputs/build.json','proof/apk-inputs/apk.json','proof/emulator-evidence/emulator.json'])
        for value in [build,apk,emulator]:
            s.require(value['sourceCommit'] == COMMIT and int(value['runId']) == run_id and value['profile'] == profile
                      and value['rid'] == 'android-x86' and value['limits'] == LIMITS, 'Actual Android phase binding differs')
        s.require(apk['packages'] == measured['packages'], 'Original package digest binding differs')
        snapshot_bytes = data['proof/build-inputs/build-inputs.zip']
        snapshot = s.unzip(snapshot_bytes)
        s.require(build['archive'] == s.row(snapshot_bytes,'build-inputs.zip') and build['files'] == inventory(snapshot), 'Android build snapshot differs')
        for name,raw in snapshot.items():
            if name.startswith('executed/'):
                s.require(raw.replace(b'\r\n',b'\n') == git(repo,name.removeprefix('executed/')), 'Actual executed source differs')
        s.require(build['upstreamCommit'] == 'e4f78fbcf1a773fbed69e14500e8b734963eb585' and build['deviceProbeExecuted'] is False
                  and re.search(rb'^Pkg.Revision\s*=\s*28\.2\.13676358\s*$',snapshot['source/ndk.properties'],re.M), 'Official upstream/NDK differs')
        for name,digest in s.FIXED.items():
            s.require(s.sha(snapshot['fixed/'+name].replace(b'\r\n',b'\n')) == digest, 'Fixed Protobuf source differs')
        provenance = json.loads(snapshot['source/runtime-input.provenance.json'])
        s.require(provenance['Rid'] == 'android-x86' and provenance['RuntimeProfile'] == profile and provenance['OpenCvVersion'] == '5.1.0'
                  and provenance['SyntheticRuntimeInputs'] is False and provenance['DotNetVersion'] == '10.0.401'
                  and int(provenance['NativeAbiFunctionCount']) == (2669 if profile == 'full' else 527)
                  and 'NDK 28.2.13676358; API 24; ABI x86' in provenance['CompilerVersion'], 'Actual native producer provenance differs')
        native = package_checks(repo,data,apk,profile)
        emulator_checks(data,apk,emulator,native,profile)
        if profile == 'full':
            full_checks(data,snapshot,build,emulator,native)
        else:
            s.require(build['contribCommit'] is None and build['protobufObjects'] == emulator['deviceProbeCases'] == emulator['deviceProbeExecutions'] == 0, 'Mini scope differs')
        audit = read('independent-audit.json')
        s.require(audit['status'] == 'independently-verified-android-originals' and audit['sourceCommit'] == COMMIT
                  and audit['runId'] == run_id and audit['profile'] == profile and audit['invariantGuards'] == 164
                  and audit['orderedInvariantSuite'] is True and audit['installedApkExactBytes'] is True
                  and audit['formalPromotion'] is False and audit['auditor'] == s.row(data['independent-auditor.py'],'independent-auditor.py'), 'Independent original audit binding differs')


def package_checks(repo,data,apk,profile):
    full = profile == 'full'
    native_rows = None
    for kind in ['managed','runtime']:
        rows = json.loads(data['packages/'+kind+'-entries.json'])
        s.require(rows == sorted(rows,key=lambda r:r['path']) and len(rows) == len({r['path'].casefold() for r in rows}), 'Package entry inventory differs')
        metadata = ET.fromstring(data['packages/'+kind+'.nuspec'])
        nodes = {n.tag.rsplit('}',1)[-1]:n for n in metadata.iter()}
        identity = 'JYPPX.OpenCV.CSharp.API' if kind == 'managed' else 'JYPPX.OpenCV.runtime.android-x86'+('' if full else '.mini')
        s.require(nodes['id'].text == identity and nodes['version'].text == '5.1.0' and nodes['repository'].attrib == dict(
                  type='git',url='https://github.com/guojin-yan/OpenCV-CSharp-API',commit=COMMIT), 'Package identity/source differs')
        if kind == 'managed':
            tfms = {r['path'].split('/')[1] for r in rows if r['path'].startswith('lib/') and r['path'].endswith('/JYPPX.OpenCV.CSharp.API.dll')}
            s.require(len(tfms) == 15 and 'net10.0' in tfms, 'Managed framework matrix differs')
        else:
            native_rows = [dict(r,path='lib/x86/'+Path(r['path']).name) for r in rows if r['path'].startswith('runtimes/android-x86/native/')]
    s.require(native_rows == [{k:r[k] for k in ['path','bytes','sha256']} for r in apk['nativeFiles']]
              and len(native_rows) == (18 if full else 7) and apk['nativeAbi'] == 1, 'Package-to-APK native inventory differs')
    names = {Path(r['path']).name for r in native_rows}
    for row in apk['nativeFiles']:
        s.require(row['loadAlignments'] and min(row['loadAlignments']) >= 16384 and set(row['needed']) <= names|SYSTEM, 'Android ELF alignment/dependencies differ')
        report = data['proof/apk-inputs/'+Path(row['path']).name+'.elf.log']
        s.require(b'(RPATH)' not in report and b'(RUNPATH)' not in report and b'libc++_shared.so' not in report, 'Native loader override found')
    wrapper = data['native/libJYPPX.OpenCV.Native.so']
    s.require(s.row(wrapper,'lib/x86/libJYPPX.OpenCV.Native.so') == one(r for r in native_rows if Path(r['path']).name == 'libJYPPX.OpenCV.Native.so'), 'Retained wrapper differs')
    needed,sonames,exports,aligns,interpreters = elf(wrapper)
    measured = one(r for r in apk['nativeFiles'] if Path(r['path']).name == 'libJYPPX.OpenCV.Native.so')
    expected = set(re.findall(r'^(jyppx_ocv_[^|]+)\|',git(repo,'src/OpenCvSharp.Native/generated/native_abi'+('' if full else '_mini')+'_manifest.txt').decode(),re.M))
    s.require(sonames == ['libJYPPX.OpenCV.Native.so'] and set(needed) <= names|SYSTEM and aligns and min(aligns) >= 16384
              and needed == measured['needed'] and aligns == measured['loadAlignments']
              and exports == expected and len(exports) == apk['exports'] == (2669 if full else 527), 'Actual wrapper ELF/ABI differs')
    assets = json.loads(data['proof/consumer-metadata/project.assets.json'])
    for identity in ['JYPPX.OpenCV.CSharp.API','JYPPX.OpenCV.runtime.android-x86'+('' if full else '.mini')]:
        s.require(assets['libraries'][identity+'/5.1.0']['type'] == 'package', 'Actual consumer package binding differs')
    s.require(any(('buildTransitive/JYPPX.OpenCV.runtime.android-x86'+('' if full else '.mini')+'.targets') in raw.decode().replace('\\','/')
                  for name,raw in data.items() if name.startswith('proof/consumer-metadata/') and name.endswith('.nuget.g.targets')), 'Automatic runtime target import missing')
    return names


def emulator_checks(data,apk,emulator,native,profile):
    s.require(emulator['androidApi'] == 29 and emulator['abi'] == 'x86' and emulator['execution'] == 'github-actions-android-emulator'
              and emulator['installedApk']['bytes'] == apk['apk']['bytes'] and emulator['installedApk']['sha256'] == apk['apk']['sha256']
              and [r['phase'] for r in emulator['runs']] == ['connected','disconnected']
              and emulator['runs'][0]['result'] == emulator['runs'][1]['result'], 'Installed APK/device/replay differs')
    for phase in ['connected','disconnected']:
        result = one(r for r in emulator['runs'] if r['phase'] == phase)['result']
        s.require({k:result[k] for k in ['version','nativeAbi','sum','pngPixels']} == dict(version='5.1.0',nativeAbi=1,sum=448,pngPixels=64)
                  and len(result['nativePaths']) == len(native) and {Path(p).name for p in result['nativePaths']} == native
                  and all(p.startswith('/data/app/') and '/lib/x86/' in p for p in result['nativePaths']), 'Actual package-native Android call differs')
        log = data['proof/emulator-evidence/'+phase+'-logcat.txt']
        logged = json.loads(one(set(re.findall(rb'ANDROID_EVIDENCE (\{[^\r\n]+\})',log))))
        s.require(logged == {k:v for k,v in result.items() if k != 'nativePaths'}
                  and sorted(set(p.decode() for p in re.findall(rb'ANDROID_NATIVE_PATH ([^\r\n]+)',log))) == result['nativePaths'], 'Raw Android log/result differs')
        raw_png = data['proof/emulator-evidence/'+phase+'.png']
        s.require(base64.b64decode(one(set(re.findall(rb'ANDROID_PNG ([^\r\n]+)',log))),validate=True) == raw_png, 'PNG bytes differ from actual device log')
        png(raw_png)
    s.require(re.search(rb'Active default network:\s*none\b',data['proof/emulator-evidence/disconnected-connectivity.stdout.log']), 'Device still has an active default network')
    s.require(data['proof/emulator-evidence/api.stdout.log'].strip() == b'29'
              and data['proof/emulator-evidence/abi.stdout.log'].strip() == b'x86', 'Raw device identity differs')


def full_checks(data,snapshot,build,emulator,native):
    s.require(build['contribCommit'] == 'b67a855188a3d683813731010f6d39ac614733a4', 'Official Full contrib differs')
    objects = android_elf.archive_objects(snapshot['library/liblibprotobuf.a'], 'android-x86')
    database = json.loads(snapshot['tracking/compile_commands.json'])
    s.require(len(objects) == len(database) == build['protobufObjects'] == 42, 'Actual Protobuf object closure differs')
    seen = set()
    for entry in database:
        args = shlex.split(entry['command']); name = Path(args[args.index('-o')+1]).name
        s.require(objects[name][:6] == b'\x7fELF\x01\x01' and struct.unpack_from('<HH',objects[name],16) == (1,3)
                  and re.search(r'(?:--target=|-target )i686(?:-none)?-linux-android24\b',entry['command']), 'Actual Android object/compile target differs')
        seen.add(name)
    s.require(seen == set(objects) and len(build['fixedSourceCompiles']) == 3, 'Fixed compile closure differs')
    headers = {'wire_format.cc':None,'extension_set.cc':'extension_set_inl.h','wire_format_lite.cc':'wire_format_lite.h'}
    s.require({Path(r['source']).name:r['fixedHeader'] for r in build['fixedSourceCompiles']} == headers, 'Reviewed fixed compile set differs')
    for compiled in build['fixedSourceCompiles']:
        entry = one(r for r in database if r['file'] == compiled['source'])
        deps = snapshot['tracking/'+Path(compiled['source']).name+'.deps.log'].decode().splitlines()
        s.require(entry['command'] == compiled['command'] and compiled['object'] in objects and compiled['source'] in deps
                  and (compiled['fixedHeader'] is None or any(Path(p).name == compiled['fixedHeader'] for p in deps)), 'Fixed source/header was not compiled')
    before,after = (android_elf.sections(snapshot['dnn/'+name+'.so'], 'android-x86') for name in ['built','installed'])
    s.require(all(before[name] == after[name] for name in ['.text','.rodata','.data','.eh_frame']), 'Installed DNN sections differ')
    links = [shlex.split(line) for line in snapshot['tracking/dnn.commands.log'].decode().splitlines()]
    link = one(args for args in links if '-o' in args and Path(args[args.index('-o')+1]).name == 'libopencv_dnn.so')
    s.require(any(Path(arg).name == 'liblibprotobuf.a' for arg in link), 'Actual Android DNN link omitted the retained Protobuf archive')
    compile = build['probeCompileCommand']
    s.require(Path(compile[0]).name == 'i686-linux-android24-clang++' and '-static-libstdc++' in compile
              and any(Path(arg).name == 'liblibprotobuf.a' for arg in compile)
              and any(arg.endswith('/tools/ProtobufMessageSetProbe/Program.cpp') for arg in compile),
              'Actual Android x86 probe compile differs')
    apk = json.loads(data['proof/apk-inputs/apk.json'])
    dnn = one(r for r in apk['nativeFiles'] if r['path'] == 'lib/x86/libopencv_dnn.so')
    s.require(s.row(snapshot['dnn/installed.so'],dnn['path']) == {k:dnn[k] for k in ['path','bytes','sha256']}, 'Packaged DNN differs from audited build')
    needed,sonames,exports,aligns,interpreters = elf(snapshot['probe/probe'])
    s.require(set(needed) <= SYSTEM and not sonames and interpreters == [b'/system/bin/linker\0'], 'Host probe cannot substitute for Android')
    s.require(emulator['deviceProbeCases'] == 18 and emulator['deviceProbeExecutions'] == 2
              and emulator['deviceProbeAddressSpaceLimitBytes'] == 2*1024**3 and emulator['deviceProbeCpuLimitSeconds'] == 10
              and emulator['deviceProbeTimeoutSeconds'] == 45, 'Actual Android probe limits/count differ')
    results = [data['proof/emulator-evidence/'+phase+'-protobuf.stdout.log'] for phase in ['connected','disconnected']]
    s.require(results[0] == results[1], 'Disconnected Protobuf result differs'); s.fixed_probe(json.loads(results[0]))
    for phase in ['connected','disconnected']:
        command = json.loads(data['proof/emulator-evidence/'+phase+'-protobuf.command.json'])
        s.require(command['exitCode'] == 0 and command['args'][1:] == ['shell','set -eu; ulimit -v 2097152; ulimit -t 10; exec /data/local/tmp/opencv51-probe'], 'Actual device probe execution differs')


def collect(repo, runs_root):
    files, profiles = {}, {}
    for profile,run_id in RUNS.items():
        root = runs_root/str(run_id)
        audit = s.read(root/'independent-audit.json')
        s.require(audit['status'] == 'independently-verified-android-originals' and audit['sourceCommit'] == COMMIT
                  and audit['profile'] == profile and audit['runId'] == run_id, 'Collect only independently audited successful originals')
        data = {name:(root/name).read_bytes() for name in ['run.json','jobs.json','artifacts.json','independent-audit.json','independent-auditor.py']}
        job = one(j for j in json.loads(data['jobs.json'])['jobs'] if j['name'].startswith('produce-android ('))
        data['producer.log'] = (root/(str(job['id'])+'-job.log')).read_bytes()
        proof = root/'artifacts'/('android-proof-android-x86-'+profile)
        for directory in ['build-inputs','apk-inputs','emulator-evidence','consumer-metadata']:
            for path in sorted((proof/directory).rglob('*')):
                if path.is_file() and path.name not in ['installed.apk','probe']:
                    data['proof/'+path.relative_to(proof).as_posix()] = path.read_bytes()
        apk = json.loads(data['proof/apk-inputs/apk.json'])
        for row in apk['packages']:
            package = proof/'packages'/row['path']
            raw = package.read_bytes()
            s.require(s.row(raw,package.name) == row, 'Original package bytes differ')
            payload = s.unzip(raw)
            kind = 'managed' if package.name.startswith('JYPPX.OpenCV.CSharp.API.') else 'runtime'
            data['packages/'+kind+'-entries.json'] = (json.dumps(inventory(payload),indent=2)+'\n').encode()
            data['packages/'+kind+'.nuspec'] = one(b for n,b in payload.items() if n.endswith('.nuspec'))
            if kind == 'runtime':
                data['native/libJYPPX.OpenCV.Native.so'] = payload['runtimes/android-x86/native/libJYPPX.OpenCV.Native.so']
        logical = 'artifacts/hosted-android-x86-preview51/log-fix/runs/'+str(run_id)
        profiles[profile] = dict(artifactRoot=logical, packages=apk['packages'], artifacts=[])
        for row in json.loads(data['artifacts.json'])['artifacts']:
            path = root/(row['name']+'.zip')
            with path.open('rb') as original:
                digest = hashlib.file_digest(original,'sha256').hexdigest()
            s.require(path.stat().st_size == row['size_in_bytes'] and row['digest'] == 'sha256:'+digest, 'Original GitHub ZIP digest differs')
            profiles[profile]['artifacts'].append(dict(id=row['id'],name=row['name'],archive=dict(
                path=logical+'/'+path.name,bytes=path.stat().st_size,sha256=digest)))
        files.update({profile+'/'+name:raw for name,raw in data.items()})
    record = dict(schemaVersion=1,status='verified-hosted-android-x86-51-preview',executedSourceCommit=COMMIT,runs=RUNS,
                  rid='android-x86',openCvVersion='5.1.0',packageVersion='5.1.0',nativeAbi=1,independentUpstreamBuilds=True,
                  sourceInputs=own(repo),limits=LIMITS,profiles=profiles,files=inventory(files),
                  coverage=dict(invariantsPerRun=164,managedFrameworks=15,fullNativeFiles=18,miniNativeFiles=7,
                                fullExports=2669,miniExports=527,emulatorApi=29,packageConsumers=2,disconnectedExecutions=2,
                                protobufObjects=42,deviceProbeCases=18,deviceProbeExecutions=2,nativeAotConsumers=0))
    record['$schema'] = Path(PREFIX).name+'-evidence.schema.json'
    validate(record,repo,files)
    archive = s.zip_bytes(files)
    record['archive'] = s.row(archive,PREFIX+'/evidence.zip')
    destination = repo/PREFIX
    s.require(not (destination/'evidence.zip').exists(), 'Preserve every previous receipt')
    destination.mkdir(exist_ok=True)
    (destination/'evidence.zip').write_bytes(archive)
    s.save(repo/(PREFIX+'-evidence.json'),record)


def negatives(record,repo,files):
    rejected = 0
    def reject(changed,content):
        nonlocal rejected
        try:
            validate(changed,repo,content)
        except (ValueError,KeyError,AssertionError,StopIteration,struct.error,zlib.error):
            rejected += 1
        else:
            raise ValueError('Forged Android preview evidence accepted')
    mutations = [lambda r:r.update(executedSourceCommit='0'*40), lambda r:r['runs'].update(full=RUNS['mini']),
                 lambda r:r.update(independentUpstreamBuilds=False), lambda r:r['coverage'].update(invariantsPerRun=163),
                 lambda r:r['coverage'].update(disconnectedExecutions=0), lambda r:r['sourceInputs'].pop(),
                 lambda r:r['profiles']['full']['packages'][0].update(sha256='0'*64)]
    mutations += [lambda r,k=k:r['limits'].update({k:True}) for k in LIMITS]
    for mutate in mutations:
        changed = copy.deepcopy(record); mutate(changed); reject(changed,files)
    changes = [
        ('full/run.json',lambda r:r.update(conclusion='failure')),
        ('mini/run.json',lambda r:r.update(head_sha='0'*40)),
        ('mini/jobs.json',lambda r:one(j for j in r['jobs'] if j['name'].startswith('produce-android (')).update(labels=['ubuntu-24.04-arm'])),
        ('full/proof/build-inputs/build.json',lambda r:r.update(deviceProbeExecuted=True)),
        ('full/proof/build-inputs/build.json',lambda r:r.update(contribCommit='0'*40)),
        ('full/proof/build-inputs/build.json',lambda r:r['fixedSourceCompiles'][0].update(command='unrelated.cpp')),
        ('full/proof/build-inputs/build.json',lambda r:r['probeCompileCommand'].__setitem__(0,'host-g++')),
        ('full/proof/apk-inputs/apk.json',lambda r:r.update(exports=527)),
        ('mini/proof/apk-inputs/apk.json',lambda r:r['nativeFiles'][0].update(loadAlignments=[4096])),
        ('mini/proof/apk-inputs/apk.json',lambda r:r['nativeFiles'][0]['needed'].append('libc++_shared.so')),
        ('full/proof/emulator-evidence/emulator.json',lambda r:r.update(androidApi=34)),
        ('full/proof/emulator-evidence/emulator.json',lambda r:r['installedApk'].update(sha256='0'*64)),
        ('mini/proof/emulator-evidence/emulator.json',lambda r:r['runs'][1]['result'].update(sum=447)),
        ('full/proof/emulator-evidence/emulator.json',lambda r:r.update(deviceProbeExecutions=0)),
        ('full/proof/emulator-evidence/emulator.json',lambda r:r.update(deviceProbeAddressSpaceLimitBytes=512*1024**2)),
        ('full/proof/emulator-evidence/connected-protobuf.command.json',lambda r:r['args'].__setitem__(1,'host')),
        ('full/proof/emulator-evidence/disconnected-protobuf.stdout.log',lambda r:r.update(fixedBehaviorFailures=1)),
        ('mini/packages/managed-entries.json',lambda r:r.remove(one(v for v in r if v['path'] == 'lib/net10.0/JYPPX.OpenCV.CSharp.API.dll'))),
    ]
    for name,mutate in changes:
        content = dict(files); value = json.loads(content[name]); mutate(value)
        content[name] = (json.dumps(value)+'\n').encode()
        changed = copy.deepcopy(record); changed['files'] = inventory(content); reject(changed,content)
    for name,transform in [
        ('full/producer.log',lambda b:b.replace(b'Project invariant guard suite passed. Guards run: 164.',b'Subset passed.')),
        ('mini/proof/emulator-evidence/disconnected-connectivity.stdout.log',lambda b:re.sub(rb'(Active default network:\s*)none\b',rb'\g<1>100',b)),
        ('mini/native/libJYPPX.OpenCV.Native.so',lambda b:b+b'corrupted'),
        ('full/proof/emulator-evidence/connected.png',lambda b:b[:-1]+bytes([b[-1]^1])),
        ('mini/proof/emulator-evidence/abi.stdout.log',lambda b:b'arm64-v8a\n'),
        ('full/proof/emulator-evidence/connected-logcat.txt',lambda b:b+b'\nANDROID_PNG conflicting\n'),
        ('mini/proof/emulator-evidence/connected-logcat.txt',lambda b:b+b'\nANDROID_EVIDENCE {"sum":447}\n'),
    ]:
        content = dict(files); content[name] = transform(content[name])
        s.require(content[name] != files[name], 'Mutation did not change measured bytes')
        changed = copy.deepcopy(record); changed['files'] = inventory(content); reject(changed,content)
    return rejected


def originals(record,repo,files):
    for profile,run_id in RUNS.items():
        measured = record['profiles'][profile]
        root = repo/measured['artifactRoot']
        if sys.platform == 'win32':
            root = Path('//?/'+root.resolve().as_posix())
        for row in measured['artifacts']:
            path = repo/row['archive']['path']
            with path.open('rb') as raw:
                digest = hashlib.file_digest(raw,'sha256').hexdigest()
            s.require(path.stat().st_size == row['archive']['bytes'] and digest == row['archive']['sha256'], 'Original GitHub ZIP differs')
            directory = root/'artifacts'/row['name']
            with zipfile.ZipFile(path) as archive:
                names = archive.namelist()
                s.require(archive.testzip() is None and len(names) == len({n.casefold() for n in names})
                          and all(n and not n.startswith('/') and not re.search(r'[:\\]|(?:^|/)\.\.(?:/|$)',n) for n in names), 'Unsafe or corrupt original archive')
                for entry in archive.infolist():
                    if entry.is_dir():
                        continue
                    raw = archive.read(entry)
                    s.require((directory/entry.filename).read_bytes() == raw, 'Original archive extraction differs')
                    retained = profile+'/proof/'+entry.filename
                    if row['name'].startswith('android-proof-') and retained in files:
                        s.require(files[retained] == raw, 'Retained proof differs from original artifact')
        proof = root/'artifacts'/('android-proof-android-x86-'+profile)
        inputs = root/'artifacts'/('runtime-input-android-x86-'+profile)
        for row in measured['packages']:
            path = proof/'packages'/row['path']; raw = path.read_bytes()
            s.require(s.row(raw,path.name) == row and one((proof/'consumer-packages').rglob(path.name.lower())).read_bytes() == raw, 'Original/restored package binding differs')
            payload = s.unzip(raw)
            kind = 'managed' if path.name.startswith('JYPPX.OpenCV.CSharp.API.') else 'runtime'
            s.require(json.loads(files[profile+'/packages/'+kind+'-entries.json']) == inventory(payload)
                      and files[profile+'/packages/'+kind+'.nuspec'] == one(b for n,b in payload.items() if n.endswith('.nuspec')), 'Original package inventory differs')
            if kind == 'runtime':
                for name,content in payload.items():
                    if name.startswith('runtimes/android-x86/native/'):
                        actual = one(p for folder in ['native-wrapper','opencv-runtime'] for p in (inputs/folder).glob(Path(name).name))
                        s.require(actual.read_bytes() == content, 'Native build input differs from package')
        apk = json.loads(files[profile+'/proof/apk-inputs/apk.json'])
        installed = proof/'emulator-evidence/installed.apk'
        actual = (proof/apk['apk']['path']).read_bytes()
        s.require(s.row(actual,apk['apk']['path']) == apk['apk'] and installed.read_bytes() == actual, 'Original/installed APK bytes differ')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--repository-root',type=Path,default=Path(__file__).resolve().parents[1])
    p.add_argument('--collect-root',type=Path)
    p.add_argument('--require-artifacts',action='store_true')
    args = p.parse_args(); repo = args.repository_root.resolve()
    if args.collect_root:
        collect(repo,args.collect_root.resolve())
    record = s.read(repo/(PREFIX+'-evidence.json'))
    data = (repo/record['archive']['path']).read_bytes()
    s.require(record['archive'] == s.row(data,PREFIX+'/evidence.zip'), 'Android receipt archive differs')
    files = s.unzip(data)
    validate(record,repo,files)
    if args.require_artifacts:
        originals(record,repo,files)
    rejected = negatives(record,repo,files)
    print('ANDROID_51_PREVIEW_EVIDENCE_OK full_invariants=164 mini_invariants=164 consumers=2 disconnected=2 device_probe_executions=2 rejected='+str(rejected))


if __name__ == '__main__':
    main()
