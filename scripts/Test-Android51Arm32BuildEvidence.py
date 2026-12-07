"""Check retained Android 5.1 originals without promoting platform support."""
import argparse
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

import Linux51Security as s

COMMIT = 'caa5765be8d17b42d19e9a4231a6ed17fae684bb'
RUNS = {'full': 47745408937, 'mini': 47745414025}
PREFIX = 'packaging/release/opencv-5.1.0-hosted-android-arm32-build'
OWN = sorted([PREFIX+'-evidence.schema.json', 'scripts/Test-Android51Arm32BuildEvidence.py',
              'scripts/Test-Android51Arm32BuildEvidence.ps1', 'scripts/Linux51Security.py'])
LIMITS = dict(publicationAllowed=False, activeIdentityPromoted=False, physicalDeviceValidated=False,
              matchingDeviceValidated=False, protobufProbeExecuted=False, nativeAotValidated=False, completeThirdPartyReview=False,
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


def arm_kind(raw):
    s.require(len(raw) >= 52 and raw[:6] == b'\x7fELF\x01\x01', 'ARM32 ELF or archive structure differs')
    kind, machine, version = struct.unpack_from('<HHI', raw, 16)
    flags = struct.unpack_from('<I', raw, 36)[0]
    s.require(machine == 40 and version == 1 and (flags & 4278190080 == 83886080) and (flags & 1024 == 0), 'ARM32 ELF or archive structure differs')
    return kind

def arm_sections(raw):
    arm_kind(raw)
    offset = struct.unpack_from('<I', raw, 32)[0]
    stride, count, names_index = struct.unpack_from('<HHH', raw, 46)
    s.require(stride == 40 and 0 < names_index < count and (offset + stride * count <= len(raw)), 'ARM32 ELF or archive structure differs')
    headers = [struct.unpack_from('<IIIIIIIIII', raw, offset + index * stride) for index in range(count)]
    names = headers[names_index]
    s.require(names[1] == 3 and names[4] + names[5] <= len(raw), 'ARM32 ELF or archive structure differs')
    table = raw[names[4]:names[4] + names[5]]
    sections = {}
    for header in headers:
        name = table[header[0]:table.index(b'\x00', header[0])].decode()
        if header[1] == 8:
            continue
        s.require(header[4] + header[5] <= len(raw) and name not in sections, 'ARM32 ELF or archive structure differs')
        sections[name] = raw[header[4]:header[4] + header[5]]
    return sections

def arm_archive(raw):
    s.require(raw.startswith(b'!<arch>\n'), 'ARM32 ELF or archive structure differs')
    offset, names, objects = (8, b'', {})
    while offset < len(raw):
        header = raw[offset:offset + 60]
        s.require(len(header) == 60 and header[-2:] == b'`\n', 'ARM32 ELF or archive structure differs')
        count = int(header[48:58])
        name = header[:16].rstrip()
        data = raw[offset + 60:offset + 60 + count]
        s.require(len(data) == count, 'ARM32 ELF or archive structure differs')
        if name == b'//':
            names = data
        elif name not in [b'/', b'/SYM64/']:
            name = names[int(name[1:]):names.index(b'/\n', int(name[1:]))] if name.startswith(b'/') else name.rstrip(b'/')
            label = name.decode()
            s.require(label not in objects and arm_kind(data) == 1, 'ARM32 ELF or archive structure differs')
            objects[label] = data
        offset += 60 + count + (count & 1)
    s.require(offset == len(raw) and len(objects) == 42, 'ARM32 ELF or archive structure differs')
    return objects


@lru_cache(maxsize=64)
def elf(raw):
    s.require(arm_kind(raw) == 3, 'Android ARM32 shared object required')
    headers_at = struct.unpack_from('<I', raw, 28)[0]
    stride,count = struct.unpack_from('<HH', raw, 42)
    s.require(stride == 32 and headers_at+stride*count <= len(raw), 'Invalid ELF headers')
    headers = [struct.unpack_from('<IIIIIIII', raw, headers_at+i*stride) for i in range(count)]
    alignments = [h[7] for h in headers if h[0] == 1]
    sections = arm_sections(raw)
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



COVERAGE = {'invariantsPerRun': 166, 'managedFrameworks': 15, 'fullNativeFiles': 18, 'miniNativeFiles': 7, 'fullExports': 2669, 'miniExports': 527, 'apkConsumersBuilt': 2, 'protobufObjects': 42, 'targetProbesCompiled': 1, 'deviceProbeExecutions': 0, 'nativeAotConsumers': 0}


def validate(record, repo, files):
    s.require(record['schemaVersion'] == 1 and record['status'] == 'verified-hosted-android-arm32-51-build'
              and record['executedSourceCommit'] == COMMIT and record['runs'] == RUNS and record['rid'] == 'android-arm'
              and record['openCvVersion'] == record['packageVersion'] == '5.1.0' and record['nativeAbi'] == 1
              and record['independentUpstreamBuilds'] is True and record['sourceInputs'] == own(repo)
              and record['limits'] == LIMITS and set(record['profiles']) == set(RUNS), 'ARM32 measured source/scope differs')
    s.require(record['coverage'] == COVERAGE, 'ARM32 build coverage differs')
    bind(files, record['files'])
    for profile, run_id in RUNS.items():
        base = profile+'/'
        data = {name[len(base):]:raw for name,raw in files.items() if name.startswith(base)}
        read = lambda name: json.loads(data[name])
        run,jobs,artifacts = (read(name+'.json') for name in ['run','jobs','artifacts'])
        s.require(run['id'] == run_id and run['head_sha'] == COMMIT and run['head_branch'] == 'opencv5.x'
                  and run['path'] == '.github/workflows/runtime-input.yml' and run['event'] == 'workflow_dispatch'
                  and run['run_attempt'] == 1 and run['status'] == 'completed' and run['conclusion'] == 'success'
                  and run['repository']['full_name'] == 'guojin-yan/OpenCV-CSharp-API', 'Successful exact ARM32 run required')
        s.require(jobs['total_count'] == len(jobs['jobs']) == 7 and all(j['run_id'] == run_id and j['head_sha'] == COMMIT
                  and j['status'] == 'completed' and j['conclusion'] in ['success','skipped'] for j in jobs['jobs']), 'ARM32 job identity differs')
        job = one(j for j in jobs['jobs'] if j['name'].startswith('produce-android ('))
        s.require(job['name'] == 'produce-android (android-arm, '+profile+', ubuntu-24.04, armeabi-v7a)'
                  and job['conclusion'] == 'success' and job['labels'] == ['ubuntu-24.04'], 'Matching ARM32 cross-producer required')
        for name in ['Check project invariants','Verify pinned Android SDK and NDK','Fetch OpenCV source for Android',
                     'Build and audit Android runtime input','Retain current Android ARM32 cross-build inputs',
                     'Build same-run managed and Android runtime packages','Install pinned .NET Android workload',
                     'Build Android package consumer APK']:
            s.require(one(step for step in job['steps'] if step['name'] == name)['conclusion'] == 'success', 'Required ARM32 step did not pass')
        s.require(one(step for step in job['steps'] if step['name'] == 'Run Android emulator loading smoke')['conclusion'] == 'skipped',
                  'Cross-build cannot claim emulator execution')
        log = re.sub(r'\x1b\[[0-9;]*m', '', data['producer.log'].decode('utf-8-sig'))
        declared = re.findall(r'^\s+Name = "([^"\n]+)"\s*$', git(repo,'scripts/Test-ProjectInvariants.ps1').decode(), re.M)
        s.require(len(declared) == 166 and declared == re.findall(r'Z ==> ([^\r\n]+)',log) == re.findall(r'Z <== ([^\r\n]+) passed',log)
                  and 'Project invariant guard suite passed. Guards run: 166.' in log
                  and 'semantic_rejections=35 device_execution_claimed=false actual_build_required=true' in log,
                  'Complete ordered ARM32 invariant suite differs')
        s.require('fixture_cases=7 real_ndk_download=false' in log and 'actual_sample=true cases=4 android_sdk_compilation=false native_execution=false' in log
                  and 'source_sha256='+s.sha(git(repo,'samples/AndroidSmoke/MainActivity.cs')) in log, 'Sample/toolchain checks differ')
        s.require(artifacts['total_count'] == len(artifacts['artifacts']) == 2 and {r['name'] for r in artifacts['artifacts']}
                  == {'runtime-input-android-arm-'+profile,'android-proof-android-arm-'+profile}, 'ARM32 artifact closure differs')
        measured = record['profiles'][profile]
        logical = 'artifacts/hosted-android-arm-build51/runs/'+str(run_id)
        s.require(measured['artifactRoot'] == logical and len(measured['artifacts']) == 2, 'Original ARM32 artifact root differs')
        for artifact in artifacts['artifacts']:
            original = one(r for r in measured['artifacts'] if r['name'] == artifact['name'])
            s.require(original['id'] == artifact['id'] and original['archive']['bytes'] == artifact['size_in_bytes']
                      and artifact['digest'] == 'sha256:'+original['archive']['sha256'] and not artifact['expired']
                      and original['archive']['path'] == logical+'/'+artifact['name']+'.zip'
                      and artifact['workflow_run']['id'] == run_id and artifact['workflow_run']['head_sha'] == COMMIT, 'Original API artifact binding differs')
        build,apk = (read(name) for name in ['proof/build-inputs/build.json','proof/apk-inputs/apk.json'])
        for value in [build,apk]:
            s.require(value['sourceCommit'] == COMMIT and int(value['runId']) == run_id and value['profile'] == profile
                      and value['rid'] == 'android-arm' and value['limits'] == LIMITS, 'Actual ARM32 phase binding differs')
        s.require(build['execution'] == 'hosted-cross-compile-only' and apk['execution'] == 'hosted-package-apk-byte-audit-only'
                  and build['deviceProbeExecuted'] is False, 'ARM32 cross-build/device boundary differs')
        s.require(not any('emulator-evidence/' in name for name in data), 'Unexecuted target cannot acquire emulator evidence')
        s.require(apk['packages'] == measured['packages'], 'Original package binding differs')
        snapshot_bytes = data['proof/build-inputs/build-inputs.zip']
        snapshot = s.unzip(snapshot_bytes)
        s.require(build['archive'] == s.row(snapshot_bytes,'build-inputs.zip') and build['files'] == inventory(snapshot), 'ARM32 build snapshot differs')
        for name,raw in snapshot.items():
            if name.startswith('executed/'):
                s.require(raw.replace(b'\r\n',b'\n') == git(repo,name.removeprefix('executed/')), 'Actual executed source differs')
        s.require(build['upstreamCommit'] == 'e4f78fbcf1a773fbed69e14500e8b734963eb585'
                  and re.search(rb'^Pkg.Revision\s*=\s*28\.2\.13676358\s*$',snapshot['source/ndk.properties'],re.M), 'Official upstream/NDK differs')
        for name,digest in s.FIXED.items():
            s.require(s.sha(snapshot['fixed/'+name].replace(b'\r\n',b'\n')) == digest, 'Fixed Protobuf source differs')
        provenance = json.loads(snapshot['source/runtime-input.provenance.json'])
        s.require(provenance['Rid'] == 'android-arm' and provenance['RuntimeProfile'] == profile and provenance['OpenCvVersion'] == '5.1.0'
                  and provenance['SyntheticRuntimeInputs'] is False and provenance['DotNetVersion'] == '10.0.401'
                  and int(provenance['NativeAbiFunctionCount']) == (2669 if profile == 'full' else 527)
                  and 'NDK 28.2.13676358; API 24; ABI armeabi-v7a' in provenance['CompilerVersion'], 'Actual ARM32 provenance differs')
        native = package_checks(repo,data,apk,profile)
        if profile == 'full':
            full_checks(data,snapshot,build,native)
        else:
            s.require(build['contribCommit'] is None and build['protobufObjects'] == 0, 'Mini Protobuf scope differs')
        audit = read('independent-audit.json')
        s.require(audit['status'] == 'independently-verified-android-arm32-build-originals' and audit['sourceCommit'] == COMMIT
                  and audit['runId'] == run_id and audit['profile'] == profile and audit['invariantGuards'] == 166
                  and audit['orderedInvariantSuite'] is True and audit['packageApkExactBytes'] is True
                  and audit['matchingDeviceValidated'] is False and audit['deviceProbeExecutions'] == 0 and audit['formalPromotion'] is False
                  and audit['auditor'] == s.row(data['independent-auditor.py'],'independent-auditor.py'), 'Independent original audit differs')


def package_checks(repo,data,apk,profile):
    full = profile == 'full'
    native_rows = None
    for kind in ['managed','runtime']:
        rows = json.loads(data['packages/'+kind+'-entries.json'])
        s.require(rows == sorted(rows,key=lambda r:r['path']) and len(rows) == len({r['path'].casefold() for r in rows}), 'Package entry inventory differs')
        metadata = ET.fromstring(data['packages/'+kind+'.nuspec'])
        nodes = {n.tag.rsplit('}',1)[-1]:n for n in metadata.iter()}
        identity = 'JYPPX.OpenCV.CSharp.API' if kind == 'managed' else 'JYPPX.OpenCV.runtime.android-arm'+('' if full else '.mini')
        s.require(nodes['id'].text == identity and nodes['version'].text == '5.1.0' and nodes['repository'].attrib == dict(
                  type='git',url='https://github.com/guojin-yan/OpenCV-CSharp-API',commit=COMMIT), 'Package identity/source differs')
        if kind == 'managed':
            tfms = {r['path'].split('/')[1] for r in rows if r['path'].startswith('lib/') and r['path'].endswith('/JYPPX.OpenCV.CSharp.API.dll')}
            s.require(len(tfms) == 15 and 'net10.0' in tfms, 'Managed framework matrix differs')
        else:
            native_rows = [dict(r,path='lib/armeabi-v7a/'+Path(r['path']).name) for r in rows if r['path'].startswith('runtimes/android-arm/native/')]
    s.require(native_rows == [{k:r[k] for k in ['path','bytes','sha256']} for r in apk['nativeFiles']]
              and len(native_rows) == (18 if full else 7) and apk['nativeAbi'] == 1, 'Package-to-APK native inventory differs')
    names = {Path(r['path']).name for r in native_rows}
    for row in apk['nativeFiles']:
        s.require(row['loadAlignments'] and min(row['loadAlignments']) >= 16384 and set(row['needed']) <= names|SYSTEM, 'Android ELF alignment/dependencies differ')
        report = data['proof/apk-inputs/'+Path(row['path']).name+'.elf.log']
        s.require(b'(RPATH)' not in report and b'(RUNPATH)' not in report and b'libc++_shared.so' not in report, 'Native loader override found')
    wrapper = data['native/libJYPPX.OpenCV.Native.so']
    s.require(s.row(wrapper,'lib/armeabi-v7a/libJYPPX.OpenCV.Native.so') == one(r for r in native_rows if Path(r['path']).name == 'libJYPPX.OpenCV.Native.so'), 'Retained wrapper differs')
    needed,sonames,exports,aligns,interpreters = elf(wrapper)
    measured = one(r for r in apk['nativeFiles'] if Path(r['path']).name == 'libJYPPX.OpenCV.Native.so')
    expected = set(re.findall(r'^(jyppx_ocv_[^|]+)\|',git(repo,'src/OpenCvSharp.Native/generated/native_abi'+('' if full else '_mini')+'_manifest.txt').decode(),re.M))
    s.require(sonames == ['libJYPPX.OpenCV.Native.so'] and set(needed) <= names|SYSTEM and aligns and min(aligns) >= 16384
              and needed == measured['needed'] and aligns == measured['loadAlignments']
              and exports == expected and len(exports) == apk['exports'] == (2669 if full else 527), 'Actual wrapper ELF/ABI differs')
    assets = json.loads(data['proof/consumer-metadata/project.assets.json'])
    for identity in ['JYPPX.OpenCV.CSharp.API','JYPPX.OpenCV.runtime.android-arm'+('' if full else '.mini')]:
        s.require(assets['libraries'][identity+'/5.1.0']['type'] == 'package', 'Actual consumer package binding differs')
    s.require(any(('buildTransitive/JYPPX.OpenCV.runtime.android-arm'+('' if full else '.mini')+'.targets') in raw.decode().replace('\\','/')
                  for name,raw in data.items() if name.startswith('proof/consumer-metadata/') and name.endswith('.nuget.g.targets')), 'Automatic runtime target import missing')
    return names


def full_checks(data,snapshot,build,native):
    s.require(build['contribCommit'] == 'b67a855188a3d683813731010f6d39ac614733a4', 'Official Full contrib differs')
    objects = arm_archive(snapshot['library/liblibprotobuf.a'])
    database = json.loads(snapshot['tracking/compile_commands.json'])
    s.require(len(objects) == len(database) == build['protobufObjects'] == 42, 'Actual Protobuf object closure differs')
    seen = set()
    for entry in database:
        args = shlex.split(entry['command']); name = Path(args[args.index('-o')+1]).name
        s.require(arm_kind(objects[name]) == 1
                  and re.search(r'(?:--target=|-target )armv7a?(?:-none)?-linux-androideabi24\b',entry['command']), 'Actual Android object/compile target differs')
        seen.add(name)
    s.require(seen == set(objects) and len(build['fixedSourceCompiles']) == 3, 'Fixed compile closure differs')
    headers = {'wire_format.cc':None,'extension_set.cc':'extension_set_inl.h','wire_format_lite.cc':'wire_format_lite.h'}
    s.require({Path(r['source']).name:r['fixedHeader'] for r in build['fixedSourceCompiles']} == headers, 'Reviewed fixed compile set differs')
    for compiled in build['fixedSourceCompiles']:
        entry = one(r for r in database if r['file'] == compiled['source'])
        deps = snapshot['tracking/'+Path(compiled['source']).name+'.deps.log'].decode().splitlines()
        s.require(entry['command'] == compiled['command'] and compiled['object'] in objects and compiled['source'] in deps
                  and (compiled['fixedHeader'] is None or any(Path(p).name == compiled['fixedHeader'] for p in deps)), 'Fixed source/header was not compiled')
    before,after = (arm_sections(snapshot['dnn/'+name+'.so']) for name in ['built','installed'])
    s.require(all(before[name] == after[name] for name in ['.text','.rodata','.data','.ARM.exidx','.ARM.extab']), 'Installed DNN sections differ')
    links = [shlex.split(line) for line in snapshot['tracking/dnn.commands.log'].decode().splitlines()]
    link = one(args for args in links if '-o' in args and Path(args[args.index('-o')+1]).name == 'libopencv_dnn.so')
    s.require(any(Path(arg).name == 'liblibprotobuf.a' for arg in link), 'Actual DNN link omitted the retained Protobuf archive')
    apk = json.loads(data['proof/apk-inputs/apk.json'])
    dnn = one(r for r in apk['nativeFiles'] if r['path'] == 'lib/armeabi-v7a/libopencv_dnn.so')
    s.require(s.row(snapshot['dnn/installed.so'],dnn['path']) == {k:dnn[k] for k in ['path','bytes','sha256']}, 'Packaged DNN differs from audited build')
    needed,sonames,exports,aligns,interpreters = elf(snapshot['probe/probe'])
    s.require(set(needed) <= SYSTEM and not sonames and interpreters == [b'/system/bin/linker\0'], 'Host probe cannot substitute for Android')
    compile = build['probeCompileCommand']
    s.require(Path(compile[0]).name == 'armv7a-linux-androideabi24-clang++' and '-static-libstdc++' in compile
              and any(Path(arg).name == 'liblibprotobuf.a' for arg in compile)
              and any(arg.endswith('/tools/ProtobufMessageSetProbe/Program.cpp') for arg in compile), 'Actual target probe compile differs')


def collect(repo, runs_root):
    files, profiles = {}, {}
    for profile,run_id in RUNS.items():
        root = runs_root/str(run_id)
        audit = s.read(root/'independent-audit.json')
        s.require(audit['status'] == 'independently-verified-android-arm32-build-originals' and audit['sourceCommit'] == COMMIT
                  and audit['profile'] == profile and audit['runId'] == run_id, 'Collect only independently audited successful originals')
        data = {name:(root/name).read_bytes() for name in ['run.json','jobs.json','artifacts.json','independent-audit.json','independent-auditor.py']}
        job = one(j for j in json.loads(data['jobs.json'])['jobs'] if j['name'].startswith('produce-android ('))
        data['producer.log'] = (root/(str(job['id'])+'-job.log')).read_bytes()
        proof = root/'artifacts'/('android-proof-android-arm-'+profile)
        for directory in ['build-inputs','apk-inputs','consumer-metadata']:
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
                data['native/libJYPPX.OpenCV.Native.so'] = payload['runtimes/android-arm/native/libJYPPX.OpenCV.Native.so']
        logical = 'artifacts/hosted-android-arm-build51/runs/'+str(run_id)
        profiles[profile] = dict(artifactRoot=logical, packages=apk['packages'], artifacts=[])
        for row in json.loads(data['artifacts.json'])['artifacts']:
            path = root/(row['name']+'.zip')
            with path.open('rb') as original:
                digest = hashlib.file_digest(original,'sha256').hexdigest()
            s.require(path.stat().st_size == row['size_in_bytes'] and row['digest'] == 'sha256:'+digest, 'Original GitHub ZIP digest differs')
            profiles[profile]['artifacts'].append(dict(id=row['id'],name=row['name'],archive=dict(
                path=logical+'/'+path.name,bytes=path.stat().st_size,sha256=digest)))
        files.update({profile+'/'+name:raw for name,raw in data.items()})
    record = dict(schemaVersion=1,status='verified-hosted-android-arm32-51-build',executedSourceCommit=COMMIT,runs=RUNS,
                  rid='android-arm',openCvVersion='5.1.0',packageVersion='5.1.0',nativeAbi=1,independentUpstreamBuilds=True,
                  sourceInputs=own(repo),limits=LIMITS,profiles=profiles,files=inventory(files),
                  coverage=dict(COVERAGE))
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
    def reject(changed, content):
        nonlocal rejected
        try:
            validate(changed,repo,content)
        except (ValueError,KeyError,IndexError,struct.error):
            rejected += 1
        else:
            raise AssertionError('ARM32 receipt mutation was accepted')
    for key,value in [('executedSourceCommit','0'*40),('nativeAbi',2),('rid','android-x64'),('openCvVersion','5.0.0'),('status','pending')]:
        changed=copy.deepcopy(record);changed[key]=value;reject(changed,files)
    for key in LIMITS:
        changed=copy.deepcopy(record);changed['limits'][key]=True;reject(changed,files)
    for key in COVERAGE:
        changed=copy.deepcopy(record);changed['coverage'][key]+=1;reject(changed,files)
    changes=[
        ('full/run.json',lambda r:r.update(conclusion='failure')),
        ('mini/run.json',lambda r:r.update(head_sha='0'*40)),
        ('full/proof/build-inputs/build.json',lambda r:r.update(deviceProbeExecuted=True)),
        ('full/proof/build-inputs/build.json',lambda r:r.update(protobufObjects=41)),
        ('full/proof/apk-inputs/apk.json',lambda r:r.update(exports=527)),
        ('mini/proof/apk-inputs/apk.json',lambda r:r.update(execution='device-executed')),
        ('full/independent-audit.json',lambda r:r.update(matchingDeviceValidated=True)),
        ('mini/independent-audit.json',lambda r:r.update(deviceProbeExecutions=1)),
        ('full/proof/apk-inputs/apk.json',lambda r:r['nativeFiles'][0].update(loadAlignments=[4096])),
        ('mini/proof/apk-inputs/apk.json',lambda r:r['nativeFiles'][0].update(needed=['libc++_shared.so'])),
    ]
    for name,action in changes:
        content=dict(files);value=json.loads(content[name]);action(value)
        content[name]=(json.dumps(value,indent=2)+'\n').encode()
        changed=copy.deepcopy(record);changed['files']=inventory(content);reject(changed,content)
    name='full/native/libJYPPX.OpenCV.Native.so'
    content=dict(files);raw=bytearray(content[name]);struct.pack_into('<H',raw,18,62);content[name]=bytes(raw)
    changed=copy.deepcopy(record);changed['files']=inventory(content);reject(changed,content)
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
        proof = root/'artifacts'/('android-proof-android-arm-'+profile)
        inputs = root/'artifacts'/('runtime-input-android-arm-'+profile)
        for row in measured['packages']:
            path = proof/'packages'/row['path']; raw = path.read_bytes()
            s.require(s.row(raw,path.name) == row and one((proof/'consumer-packages').rglob(path.name.lower())).read_bytes() == raw, 'Original/restored package binding differs')
            payload = s.unzip(raw)
            kind = 'managed' if path.name.startswith('JYPPX.OpenCV.CSharp.API.') else 'runtime'
            s.require(json.loads(files[profile+'/packages/'+kind+'-entries.json']) == inventory(payload)
                      and files[profile+'/packages/'+kind+'.nuspec'] == one(b for n,b in payload.items() if n.endswith('.nuspec')), 'Original package inventory differs')
            if kind == 'runtime':
                for name,content in payload.items():
                    if name.startswith('runtimes/android-arm/native/'):
                        actual = one(p for folder in ['native-wrapper','opencv-runtime'] for p in (inputs/folder).glob(Path(name).name))
                        s.require(actual.read_bytes() == content, 'Native build input differs from package')
        apk = json.loads(files[profile+'/proof/apk-inputs/apk.json'])
        actual = (proof/apk['apk']['path']).read_bytes()
        s.require(s.row(actual,apk['apk']['path']) == apk['apk'], 'Original APK bytes differ')
        package = one(r for r in measured['packages'] if r['path'].startswith('JYPPX.OpenCV.runtime.'))
        native = s.unzip((proof/'packages'/package['path']).read_bytes())
        application = s.unzip(actual)
        for name, raw in native.items():
            if name.startswith('runtimes/android-arm/native/'):
                s.require(application['lib/armeabi-v7a/'+Path(name).name] == raw, 'APK bytes differ from original package')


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
    print('ANDROID_51_ARM32_BUILD_EVIDENCE_OK full_invariants=166 mini_invariants=166 apks=2 device_executions=0 rejected='+str(rejected))


if __name__ == '__main__':
    main()
