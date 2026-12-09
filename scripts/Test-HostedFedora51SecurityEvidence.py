"""Verify original hosted Fedora security builds and their isolated consumers."""
import argparse
import copy
from functools import lru_cache
import hashlib
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
import xml.etree.ElementTree as ET
import zipfile
import HostedFedora51Security as h
import Linux51Security as s
from LibPng51HostedHistory import historical_tool, producer_inputs

RUN = 47021153735
COMMIT = 'dd131b0ee1c63b11f6175ba02f17a14ade5aee2c'
PREFIX = 'packaging/release/opencv-5.1.0-hosted-fedora-security'
SCHEMA = PREFIX + '-evidence.schema.json'
OWN = sorted([SCHEMA, 'scripts/Test-HostedFedora51SecurityEvidence.py', 'scripts/Test-HostedFedora51SecurityEvidence.ps1',
              'scripts/HostedFedora51Security.py', 'scripts/Collect-HostedFedora51SecurityBuild.py', 'scripts/Linux51Security.py'])
COVERAGE = dict(invariantsPassed=161, nativeCtests=6, protobufObjects=42, producerProbeCases=18,
                freshProbeCases=18, disconnectedProbeCases=18, packageConsumers=4, disconnectedExecutions=4,
                managedFrameworks=15, fullNativeFiles=52, miniNativeFiles=19, aotConsumers=0)
NAMES = {'fedora-51-security-producer-x64', 'fedora-51-security-consumer-x64'}


@lru_cache(maxsize=1024)
def git(repo, name):
    return subprocess.check_output(['git', '-C', str(repo), 'show', COMMIT + ':' + name]).replace(b'\r\n', b'\n')


def own(repo):
    return [s.row(historical_tool(repo, p).replace(b'\r\n', b'\n'), p) for p in OWN]


def archive_row(path, name):
    with path.open('rb') as source:
        return dict(path=name, bytes=path.stat().st_size, sha256=hashlib.file_digest(source, 'sha256').hexdigest())


def validate(record, repo, data, originals=False):
    s.require(record['schemaVersion'] == 1 and record['status'] == 'verified-hosted-fedora-x64-security-rebuild'
              and record['runId'] == RUN and record['executedSourceCommit'] == COMMIT and record['rid'] == h.RID
              and record['openCvVersion'] == record['packageVersion'] == '5.1.0' and record['coverage'] == COVERAGE
              and record['limits'] == h.LIMITS and record['upstreamBuildProfile'] == 'full'
              and record['separateMinimalUpstreamBuild'] is False, 'Hosted Fedora measured identity or scope differs')
    s.require(record['artifactRoot'] == 'artifacts/opencv-5.1.0-hosted-fedora-security/' + str(RUN)
              and record['sourceInputs'] == own(repo) and record['archive'] == s.row(data, PREFIX + '/evidence.zip'), 'Fedora verifier/archive binding differs')
    files = s.unzip(data)
    s.require(record['files'] == [s.row(b, n) for n, b in sorted(files.items())], 'Fedora retained inventory differs')
    read = lambda n: json.loads(files[n])
    run, jobs, artifacts = (read(n + '.json') for n in ['run', 'jobs', 'artifacts'])
    s.require(run['id'] == RUN and run['head_sha'] == COMMIT and run['head_branch'] == 'opencv5.x' and run['path'] == h.WORKFLOW
              and run['event'] == 'workflow_dispatch' and run['run_attempt'] == 1 and run['status'] == 'completed' and run['conclusion'] == 'success'
              and run['repository']['full_name'] == 'guojin-yan/OpenCV-CSharp-API', 'Successful exact-source manual Fedora run required')
    s.require(jobs['total_count'] == len(jobs['jobs']) == 3 and {j['name'] for j in jobs['jobs']} == {'validate', 'produce', 'consume'}
              and all(j['status'] == 'completed' and j['conclusion'] == 'success' and j['run_id'] == RUN and j['head_sha'] == COMMIT
                      and 'ubuntu-24.04' in j['labels'] and 'ARM64' not in j['labels'] for j in jobs['jobs']), 'Three native x64 hosted jobs must pass')
    declared = re.findall(r'^\s+Name = "([^"\n]+)"\s*$', files['executed/scripts/Test-ProjectInvariants.ps1'].decode('utf-8-sig'), re.M)
    log = files['logs/validate.log'].decode('utf-8-sig')
    s.require(len(declared) == 161 and re.findall(r'Z ==> ([^\r\n]+)', log) == re.findall(r'Z <== ([^\r\n]+) passed', log) == declared
              and 'Project invariant guard suite passed. Guards run: 161.' in log, 'Complete ordered 161-guard execution differs')
    for name in ['scripts/Test-ProjectInvariants.ps1', h.WORKFLOW]:
        s.require(files['executed/' + name].replace(b'\r\n', b'\n') == git(repo, name), 'Executed workflow/invariant source differs from Git')
    s.require(artifacts['total_count'] == len(artifacts['artifacts']) == len(record['artifacts']) == 2
              and {r['name'] for r in artifacts['artifacts']} == {r['name'] for r in record['artifacts']} == NAMES, 'Original Fedora artifact closure differs')
    for row in record['artifacts']:
        actual = next(r for r in artifacts['artifacts'] if r['name'] == row['name'])
        s.require(actual['id'] == row['id'] and actual['size_in_bytes'] == row['archive']['bytes'] and actual['digest'] == 'sha256:' + row['archive']['sha256']
                  and actual['workflow_run']['id'] == RUN and actual['workflow_run']['head_sha'] == COMMIT and not actual['expired'], 'GitHub artifact digest/run differs')
    producer = read('producer/producer.json')
    build = read('producer/full-build/build.json')
    snapshot_data = files['producer/full-build/build-inputs.zip']
    snapshot = s.unzip(snapshot_data)
    s.require(producer['sourceCommit'] == build['sourceCommit'] == COMMIT and producer['runId'] == build['runId'] == str(RUN)
              and producer['status'] == 'verified-hosted-fedora-security-preview' and build['status'] == 'verified-hosted-fedora-full-security-build'
              and producer['rid'] == build['rid'] == h.RID and producer['limits'] == h.LIMITS and producer['nativeCtests'] == 6
              and producer['producerProbeCases'] == build['producerProbeCases'] == 18 and build['nativeCtests'] == 3
              and producer['upstreamBuildProfile'] == 'full' and producer['separateMinimalUpstreamBuild'] is False, 'Actual hosted Fedora producer scope differs')
    s.require(build['archive'] == s.row(snapshot_data, 'build-inputs.zip') and build['files'] == [s.row(b, n) for n, b in sorted(snapshot.items())], 'Compiled Fedora build archive differs')
    h.validate_compile_graph(build, snapshot)
    producer_os = snapshot['source/os-release'].decode()
    s.require('ID=fedora' in producer_os and 'VERSION_ID=44' in producer_os and snapshot['source/libc.log'].startswith(b'glibc 2.43'), 'Actual Fedora 44/glibc producer differs')
    s.require(b'python3|' in snapshot['source/packages.log'] and b'gcc-c++|' in snapshot['source/packages.log'] and b'ninja-build|' in snapshot['source/packages.log'], 'Actual Fedora build RPM inventory differs')
    s.fixed_probe(json.loads(snapshot['probe/probe.stdout.json']))
    s.require(not snapshot['probe/probe.stderr.log'], 'Unexpected producer probe diagnostic')
    s.require(producer['sourceInputs'] == producer_inputs(repo, h.sources(repo)), 'Actual Fedora build/pack source set differs')
    for row in producer['sourceInputs'] + build['sourceInputs']:
        s.require(row == s.row(git(repo, row['path']), row['path']), 'Executed Fedora source differs from Git')
    provenance = json.loads(snapshot['runtime-input.provenance.json'])
    s.require(provenance['DotNetVersion'] == '10.0.401' and provenance['Rid'] == h.RID and provenance['RuntimeProfile'] == 'full'
              and str(provenance['NativeAbiFunctionCount']) == '2669', 'Actual Full producer toolchain/ABI differs')
    mini = read('producer/mini-build/build.json')
    s.require(mini['sourceCommit'] == COMMIT and mini['runId'] == str(RUN) and mini['nativeCtests'] == 3 and mini['nativeAbiExports'] == 527
              and mini['wrapperSources'] == 9 and mini['upstreamBuildProfile'] == 'full' and mini['separateMinimalUpstreamBuild'] is False
              and b'100% tests passed, 0 tests failed out of 3' in files['producer/mini-build/ctest.stdout.log'], 'Actual shared-upstream Mini build differs')
    s.require({p['profile'] for p in producer['packages']} == {'managed', 'full', 'mini'} and len(producer['packages']) == 3, 'Three original same-run packages required')
    inventories = {}
    for package in producer['packages']:
        profile = package['profile']
        entries = read('package-entries/' + profile + '.json')
        s.require(entries == sorted(entries, key=lambda r: r['path']) and len(entries) == len({r['path'].casefold() for r in entries})
                  and len(entries) == {'managed': 36, 'full': 62, 'mini': 29}[profile], 'Original package entry inventory differs')
        inventories[profile] = entries
        elements = {n.tag.rsplit('}', 1)[-1]: n for n in ET.fromstring(files['package-metadata/' + profile + '.nuspec']).iter()}
        identity = 'JYPPX.OpenCV.CSharp.API' if profile == 'managed' else 'JYPPX.OpenCV.runtime.' + h.RID + ('.mini' if profile == 'mini' else '')
        s.require(elements['id'].text == identity and elements['version'].text == '5.1.0'
                  and elements['repository'].attrib == dict(type='git', url='https://github.com/guojin-yan/OpenCV-CSharp-API', commit=COMMIT), 'Original package identity/source differs')
        if profile == 'managed':
            h.validate_managed_libraries([r['path'] for r in entries])
        else:
            native = [dict(r, path=Path(r['path']).name) for r in entries if r['path'].startswith('runtimes/' + h.RID + '/native/')]
            measured = next(r for r in producer['profiles'] if r['profile'] == profile)
            expected = sorted(build['nativeFiles'], key=lambda r: r['path']) if profile == 'full' else mini['nativeFiles']
            s.require(native == measured['nativeFiles'] == expected and len(native) == (52 if profile == 'full' else 19)
                      and measured['nativeCtests'] == 3 and measured['nativeAbiExports'] == (2669 if profile == 'full' else 527), 'Original package/native build closure differs')
            wrapper = files['native/' + profile + '/libJYPPX.OpenCV.Native.so']
            s.require(s.row(wrapper, 'libJYPPX.OpenCV.Native.so') == next(r for r in native if r['path'] == 'libJYPPX.OpenCV.Native.so') and s.elf(wrapper) == 3, 'Actual packaged wrapper differs')
            sections = s.elf_sections(wrapper)
            strings = sections['.dynstr']
            string = lambda at: strings[at:strings.index(b'\0', at)].decode()
            dynamic = list(struct.iter_unpack('<qQ', sections['.dynamic']))
            needed = [string(v) for k, v in dynamic if k == 1]
            paths = [string(v) for k, v in dynamic if k in (15, 29)]
            exports = sorted(string(n) for n, info, other, section, value, size in struct.iter_unpack('<IBBHQQ', sections['.dynsym'])
                             if section and info >> 4 in (1, 2) and info & 15 == 2 and other & 3 in (0, 3) and string(n).startswith('jyppx_'))
            suffix = '_mini' if profile == 'mini' else ''
            expected_exports = sorted(re.findall(r'^(jyppx_[A-Za-z0-9_]+)\|', git(repo, 'src/OpenCvSharp.Native/generated/native_abi' + suffix + '_manifest.txt').decode(), re.M))
            s.require(exports == expected_exports and len(exports) == measured['nativeAbiExports'] and paths == ['$ORIGIN']
                      and b'libc.musl' not in strings and b'ld-musl' not in strings and set(needed) <= {r['path'] for r in native} | {'libstdc++.so.6', 'libgcc_s.so.1', 'libc.so.6', 'libm.so.6', 'libdl.so.2', 'libpthread.so.0', 'librt.so.1', 'ld-linux-x86-64.so.2'}, 'Actual wrapper ABI/glibc/dependency closure differs')
    consumer_checks(record, repo, files, producer, snapshot, inventories)
    if originals:
        audit_originals(record, repo, files)


def consumer_checks(record, repo, files, producer, snapshot, inventories):
    read = lambda n: json.loads(files[n])
    for role in ['producer', 'consumer']:
        context, image = (read(role + '/' + n + '.json') for n in ['context', 'image'])
        s.require(context['sourceCommit'] == COMMIT and context['runId'] == str(RUN) and context['runner'] == 'Linux'
                  and context['runnerArch'] == 'X64' and context['image'] == h.IMAGE and context['imageId'] == image['Id']
                  and image['Architecture'] == 'amd64' and image['Os'] == 'linux'
                  and 'fedora@' + h.IMAGE.split('@')[1] in image['RepoDigests'], 'Actual native pinned Fedora image differs')
        for phase in (['before', 'after'] if role == 'producer' else ['before', 'disconnected', 'after']):
            container, = read(role + '/container-' + phase + '.json')
            s.require(container['Image'] == image['Id'] and container['Config']['Image'] == h.IMAGE, 'Actual Fedora container image differs')
            mounts = {m['Destination']: m for m in container['Mounts']}
            env = container['Config']['Env']
            s.require(not any(v.startswith(('LD_LIBRARY_PATH=', 'LD_PRELOAD=', 'LD_AUDIT=', 'OPENCV_RUNTIME_ROOT=')) for v in env), 'Container loader override found')
            if role == 'producer':
                s.require(set(mounts) == {'/workspace', '/workspace/OpenCV-CSharp-API'}
                          and 'GITHUB_SHA=' + COMMIT in env and 'GITHUB_RUN_ID=' + str(RUN) in env
                          and 'LIFECYCLE_REFRESH_HOST_DOTNET_VERSION=10.0.401' in env, 'Actual hosted Fedora producer inputs differ')
            else:
                s.require(set(mounts) == {'/kit', '/work'} and not mounts['/kit']['RW'] and mounts['/work']['RW'], 'Consumer must use only readonly kit and fresh work mounts')
                s.require(set(container['NetworkSettings']['Networks']) == ({'bridge'} if phase == 'before' else set()), 'Actual consumer network disconnection differs')
    s.require(b'dotnet-sdk-8.0|' in files['consumer/execution/rpm-inventory.log'] and b'dotnet-sdk-10.0|' in files['consumer/execution/rpm-inventory.log'], 'Actual Fedora consumer SDK RPM inventory differs')
    current = read('consumer/consumer.json')
    s.require(current['schemaVersion'] == 1 and current['status'] == 'verified-hosted-fedora-security-consumers'
              and current['sourceCommit'] == COMMIT and current['runId'] == str(RUN) and current['rid'] == h.RID
              and current['packageConsumers'] == current['disconnectedExecutions'] == 4 and current['freshProbeCases'] == current['disconnectedProbeCases'] == 18
              and current['limits'] == h.LIMITS and current['producer'] == s.row(files['producer/producer.json'], 'producer.json')
              and current['kit'] == s.row(files['consumer/kit/manifest.json'], 'manifest.json'), 'Actual fresh Fedora consumer scope differs')
    kit = read('consumer/kit/manifest.json')
    s.require(len(kit) == len({r['path'] for r in kit}), 'Consumer kit has duplicate paths')
    for row in kit:
        if row['path'].startswith('source/'):
            name = row['path'].removeprefix('source/')
            s.require(files['consumer/kit/' + row['path']].replace(b'\r\n', b'\n') == git(repo, name)
                      and row == s.row(files['consumer/kit/' + row['path']], row['path']), 'Actual kit source differs from executed Git source')
    graph = json.loads(git(repo, 'packaging/runtime/runtime-distro-rid-graph.json'))
    s.require(h.RID not in graph['runtimes'], 'Current active graph unexpectedly contains candidate RID')
    graph['runtimes'][h.RID] = {'#import': ['linux-x64']}
    for profile in ['full', 'mini']:
        base = 'consumer/execution/' + profile + '/'
        environment = read(base + 'environment.json')
        s.require(environment['architecture'] == 'x86_64' and 'ID=fedora' in environment['osRelease'] and 'VERSION_ID=44' in environment['osRelease']
                  and not environment['producerSourcesPresent'] and not any(environment['nativeCompilerPaths'].values())
                  and not any(environment['loaderEnvironment'].values()), 'Fedora consumer compiler/source/loader isolation differs')
        consumed = read(base + 'consumer.json')
        s.require(consumed['status'] == 'verified-hosted-fedora-package-consumers' and consumed['rid'] == h.RID
                  and consumed['profile'] == profile and consumed['packageConsumers'] == 2 and [r['tfm'] for r in consumed['runs']] == ['net8.0', 'net10.0'], 'Actual same-run package consumers differ')
        selected = [p for p in producer['packages'] if p['profile'] in [profile, 'managed']]
        expected_packages = sorted([dict(path='packages/' + Path(p['path']).name, bytes=p['bytes'], sha256=p['sha256']) for p in selected], key=lambda r: r['path'])
        s.require(consumed['packages'] == expected_packages, 'Consumed original package feed differs')
        for package in selected:
            name = profile + '/packages/' + Path(package['path']).name
            s.require(next(r for r in kit if r['path'] == name) == dict(path=name, bytes=package['bytes'], sha256=package['sha256']), 'Readonly same-run package kit differs')
        native = {Path(r['path']).name: dict(r, path=Path(r['path']).name) for r in inventories[profile] if r['path'].startswith('runtimes/' + h.RID + '/native/')}
        for measured in consumed['runs']:
            tfm = measured['tfm']
            prefix = base + tfm + '/'
            original = read(prefix + 'execute.stdout.log')
            s.require(original == read(prefix + 'consumer.json') == read(prefix + 'disconnected.stdout.log'), 'Exact-binary disconnected result differs')
            s.require(original['status'] == 'passed' and original['profile'] == profile and original['architecture'] == 'X64'
                      and original['openCvVersion'] == original['packageVersion'] == '5.1.0' and original['nativeAbi'] == 1
                      and original['targetFramework'] == tfm and original['runtimeVersion'] == measured['runtime'], 'Actual program identity/ABI/framework differs')
            s.require(original['image']['exactPixelRoundtrip'] and original['video']['frameCount'] == 3 and original['video']['endOfFileVerified']
                      and all(f['maxAbsoluteError'] <= 5 for f in original['video']['frames']), 'PNG or MJPG/EOF numerical result differs')
            dnn = original['dnn']
            s.require(dnn['inferenceExecuted'] == (profile == 'full') and dnn['status'] == ('passed' if profile == 'full' else 'omitted'), 'Full ONNX or Mini omission differs')
            if profile == 'full':
                s.require(len(dnn['inferences']) == 2 and all(i['input'] == i['output'] and i['maxAbsoluteError'] == 0 for i in dnn['inferences']), 'Fixed ONNX numerical inferences differ')
            loaded = original['loadedOpenCvPaths']
            s.require(len(loaded) == (18 if profile == 'full' else 7) and all(n.startswith('/work/' + profile + '/' + tfm + '/published/') for n in loaded)
                      and {Path(n).name for n in loaded} == {'libJYPPX.OpenCV.Native.so'} | {n for n in native if n.endswith('.so.501')}, 'Loaded modules escape the published native closure')
            s.require({r['name']: dict(path=r['name'], bytes=r['bytes'], sha256=r['sha256']) for r in original['nativeFiles']} == native, 'Executed package native bytes differ')
            s.require(original['managedAssemblySha256'] == next(r['sha256'] for r in inventories['managed'] if r['path'] == 'lib/' + tfm + '/JYPPX.OpenCV.CSharp.API.dll'), 'Executed managed DLL differs from original package')
            s.require(files[prefix + 'Program.cs'].replace(b'\r\n', b'\n') == git(repo, 'tools/LinuxPackageModuleSmoke/Program.cs')
                      and files[prefix + 'identity-opset13.onnx.base64'].replace(b'\r\n', b'\n') == git(repo, 'tests/OpenCvSharp.Tests/Dnn/Fixtures/identity-opset13.onnx.base64'), 'Actual consumer source/model differs')
            project = ET.fromstring(files[prefix + 'Consumer.csproj'])
            values = {v.tag: v.text for group in project for v in group}
            package_id = 'JYPPX.OpenCV.runtime.' + h.RID + ('.mini' if profile == 'mini' else '')
            references = {e.get('Include'): e.get('Version') for e in project.iter('PackageReference')}
            s.require(values['TargetFramework'] == tfm and values['RuntimeIdentifier'] == h.RID and values['UseRidGraph'] == 'true'
                      and values['SelfContained'] == 'false' and references == {'JYPPX.OpenCV.CSharp.API': '5.1.0', package_id: '5.1.0'}
                      and read(prefix + 'runtime-distro-rid-graph.json') == graph, 'Actual project/package/RID graph differs')
            s.require(read(prefix + 'global.json') == dict(sdk=dict(version=measured['sdk'], rollForward='disable'))
                      and measured['sdk'].startswith(tfm[3:-2] + '.') and measured['runtime'].startswith(tfm[3:-2] + '.')
                      and measured['sdk'] + ' [' in files[base + 'toolchain.log'].decode()
                      and 'Microsoft.NETCore.App ' + measured['runtime'] + ' [' in files[base + 'toolchain.log'].decode(), 'Actual Fedora SDK/runtime selection differs')
            published = {Path(r['path']).name: dict(r, path=Path(r['path']).name) for r in measured['publishedFiles'] if '.so' in Path(r['path']).name}
            s.require(published == native, 'Actual published native inventory differs')
            for phase in ['execute', 'disconnected']:
                raw = files[prefix + phase + '.stderr.log']
                expected = re.fullmatch(rb'\[ WARN:0@[0-9.]+\] global net_impl_backend.cpp:388 setPreferableTarget Targets are not supported by the new graph engine for now\n', raw) is not None if profile == 'full' else not raw
                s.require(expected, 'Native execution diagnostic differs from reviewed upstream warning')
            for phase in ['restore', 'publish']:
                raw = b''.join(files[prefix + phase + ext] for ext in ['.stdout.log', '.stderr.log'])
                s.require(not re.search(rb'\b(?:warning|error)\s+(?:IL|NU|CS|NETSDK)\d+\s*:', raw, re.I), 'Restore/publish diagnostic requires review')
            assets = read(prefix + 'obj/project.assets.json')
            s.require('JYPPX.OpenCV.CSharp.API/5.1.0' in assets['libraries'] and package_id + '/5.1.0' in assets['libraries'], 'Actual restore graph misses original packages')
            for package in selected:
                name = Path(package['path']).name.lower()
                rows = [r for r in record['restoredPackages'] if r['profile'] == profile and r['tfm'] == tfm and Path(r['path']).name == name]
                s.require(len(rows) == 1 and rows[0]['bytes'] == package['bytes'] and rows[0]['sha256'] == package['sha256'], 'Retained restored original archive differs')
            s.require(not any(n.startswith(prefix) and n.endswith('.png') for n in files), 'PNG unexpectedly retained')
    s.require(len(record['restoredPackages']) == 8, 'Eight restored original package copies required')
    s.require(files['consumer/execution/full/probe'] == snapshot['probe/probe'], 'Fresh replay substituted the compiled probe')
    for name in ['full/probe-execute', 'disconnected-probe']:
        result = read('consumer/execution/' + name + '.stdout.log')
        s.require(result == json.loads(snapshot['probe/probe.stdout.json']) and not files['consumer/execution/' + name + '.stderr.log'], 'Bounded exact-binary probe replay differs')
        s.fixed_probe(result)
    replay = read('consumer/execution/disconnected.json')
    s.require(len(replay['packageExecutions']) == 4 and replay['probeCases'] == 18, 'Actual disconnected replay summary differs')
    for row in replay['packageExecutions']:
        name = row['profile'] + '/' + row['tfm'] + '/disconnected.stdout.log'
        s.require(row['consumer'] == s.row(files['consumer/execution/' + name], name), 'Retained disconnected replay binding differs')
    media = read('audit/independent-avi-decode.json')
    s.require(media['decoder'].startswith('Pillow ') and media['aviFiles'] == 8 and media['decodedFrames'] == 24
              and media['pngFilesRetained'] is False and len(media['files']) == 8, 'Independent media decode scope differs')
    for measured in media['files']:
        name = measured['path']
        s.require({k: measured[k] for k in ['path', 'bytes', 'sha256']} == s.row(files[name], name)
                  and [r['index'] for r in measured['frames']] == [0, 1, 2]
                  and all(r['maxAbsoluteError'] <= 5 and re.fullmatch(r'[0-9a-f]{64}', r['pixelSha256']) for r in measured['frames']), 'Independent decoded media binding or numerical result differs')


def audit_originals(record, repo, files):
    root = repo / record['artifactRoot']
    if sys.platform == 'win32':
        root = Path('//?/' + root.resolve().as_posix())
    for row in record['artifacts']:
        path = repo / row['archive']['path']
        s.require(archive_row(path, row['archive']['path']) == row['archive'], 'Original GitHub artifact ZIP differs')
        directory = root / 'artifacts' / row['name']
        with zipfile.ZipFile(path) as original:
            names = original.namelist()
            s.require(original.testzip() is None and len(names) == len(set(n.casefold() for n in names))
                      and all(n and not n.startswith('/') and not re.search(r'[:\\]|(?:^|/)\.\.(?:/|$)', n) for n in names), 'Unsafe or corrupt original ZIP')
            for entry in original.infolist():
                if entry.is_dir():
                    continue
                raw = original.read(entry)
                s.require((directory / entry.filename).read_bytes() == raw, 'Original ZIP extraction differs')
                role = 'producer' if 'producer' in row['name'] else 'consumer'
                name = role + '/' + entry.filename
                if name in files:
                    s.require(files[name] == raw, 'Retained evidence differs from original GitHub bytes')
    pd = root / 'artifacts/fedora-51-security-producer-x64'
    producer, _ = h.validate_producer(pd, repo, dict(sourceCommit=COMMIT, runId=str(RUN)))
    for package in producer['packages']:
        payload = s.unzip((pd / package['path']).read_bytes())
        profile = package['profile']
        s.require(json.loads(files['package-entries/' + profile + '.json']) == [s.row(b, n) for n, b in sorted(payload.items())]
                  and files['package-metadata/' + profile + '.nuspec'] == next(b for n, b in payload.items() if n.endswith('.nuspec')), 'Original package inventory/nuspec differs')
        if profile != 'managed':
            s.require(files['native/' + profile + '/libJYPPX.OpenCV.Native.so'] == payload['runtimes/' + h.RID + '/native/libJYPPX.OpenCV.Native.so'], 'Retained wrapper differs from original package')
    cd = root / 'artifacts/fedora-51-security-consumer-x64'
    for profile in ['full', 'mini']:
        consumed = s.read(cd / ('execution/' + profile + '/consumer.json'))
        for measured in consumed['runs']:
            for row in measured['publishedFiles']:
                folder = cd / ('execution/' + profile)
                s.require(s.file_row(folder / row['path'], folder) == row, 'Original published file differs')
    for row in record['restoredPackages']:
        s.require(s.file_row(cd / row['path'], cd) == {k: row[k] for k in ['path', 'bytes', 'sha256']}, 'Original restored package copy differs')


def collect(repo, root):
    logical_root = root
    if sys.platform == 'win32':
        root = Path('//?/' + root.resolve().as_posix())
    files = {n + '.json': (root / (n + '.json')).read_bytes() for n in ['run', 'jobs', 'artifacts']}
    files['audit/independent-avi-decode.json'] = (root / 'independent-avi-decode.json').read_bytes()
    s.require(json.loads(files['run.json'])['conclusion'] == 'success', 'Collect only an actual successful hosted run')
    for job in json.loads(files['jobs.json'])['jobs']:
        files['logs/' + job['name'] + '.log'] = (root / (str(job['id']) + '-job.log')).read_bytes()
    for name in ['scripts/Test-ProjectInvariants.ps1', h.WORKFLOW]:
        files['executed/' + name] = git(repo, name)
    for role in ['producer', 'consumer']:
        folder = root / ('artifacts/fedora-51-security-' + role + '-x64')
        for path in folder.rglob('*'):
            relative = path.relative_to(folder)
            if path.is_file() and not {'packages', 'published', 'bin', 'restored-packages', '__pycache__'} & set(relative.parts):
                files[role + '/' + relative.as_posix()] = path.read_bytes()
    pd = root / 'artifacts/fedora-51-security-producer-x64'
    producer = s.read(pd / 'producer.json')
    for package in producer['packages']:
        payload = s.unzip((pd / package['path']).read_bytes())
        profile = package['profile']
        files['package-entries/' + profile + '.json'] = (json.dumps([s.row(b, n) for n, b in sorted(payload.items())], indent=2) + '\n').encode()
        files['package-metadata/' + profile + '.nuspec'] = next(b for n, b in payload.items() if n.endswith('.nuspec'))
        if profile != 'managed':
            files['native/' + profile + '/libJYPPX.OpenCV.Native.so'] = payload['runtimes/' + h.RID + '/native/libJYPPX.OpenCV.Native.so']
    cd = root / 'artifacts/fedora-51-security-consumer-x64'
    restored = []
    for profile in ['full', 'mini']:
        for tfm in ['net8.0', 'net10.0']:
            for path in sorted((cd / ('execution/' + profile + '/' + tfm + '/restored-packages')).rglob('*.nupkg')):
                restored.append(dict(s.file_row(path, cd), profile=profile, tfm=tfm))
    record = dict(schemaVersion=1, status='verified-hosted-fedora-x64-security-rebuild', runId=RUN, executedSourceCommit=COMMIT,
                  openCvVersion='5.1.0', packageVersion='5.1.0', rid=h.RID, upstreamBuildProfile='full', separateMinimalUpstreamBuild=False,
                  coverage=COVERAGE, limits=h.LIMITS, sourceInputs=own(repo),
                  artifactRoot='artifacts/opencv-5.1.0-hosted-fedora-security/' + str(RUN),
                  artifacts=[dict(id=r['id'], name=r['name'], archive=archive_row(root / (r['name'] + '.zip'), (logical_root / (r['name'] + '.zip')).relative_to(repo).as_posix())) for r in json.loads(files['artifacts.json'])['artifacts']],
                  restoredPackages=restored, files=[s.row(b, n) for n, b in sorted(files.items())])
    record['$schema'] = Path(SCHEMA).name
    data = s.zip_bytes(files)
    record['archive'] = s.row(data, PREFIX + '/evidence.zip')
    validate(record, repo, data, True)
    (repo / PREFIX).mkdir(exist_ok=True)
    (repo / PREFIX / 'evidence.zip').write_bytes(data)
    s.save(repo / (PREFIX + '-evidence.json'), record)


def negatives(record, repo, data):
    rejected = 0
    def reject(current, raw):
        nonlocal rejected
        try:
            validate(current, repo, raw)
        except (ValueError, KeyError, AssertionError, StopIteration):
            rejected += 1
        else:
            raise ValueError('Forged Fedora hosted security evidence accepted')
    for mutate in [lambda r: r.update(runId=RUN - 1), lambda r: r.update(executedSourceCommit='0' * 40),
                   lambda r: r['coverage'].update(invariantsPassed=158), lambda r: r['coverage'].update(packageConsumers=2),
                   lambda r: r['coverage'].update(disconnectedExecutions=0), lambda r: r.update(separateMinimalUpstreamBuild=True),
                   lambda r: r['sourceInputs'].pop(), lambda r: r['restoredPackages'].pop()] + [lambda r, k=k: r['limits'].update({k: True}) for k in h.LIMITS]:
        changed = copy.deepcopy(record)
        mutate(changed)
        reject(changed, data)
    originals = s.unzip(data)
    json_changes = [
        ('run.json', lambda r: r.update(conclusion='failure')),
        ('run.json', lambda r: r.update(head_sha='0' * 40)),
        ('jobs.json', lambda r: r['jobs'][0].update(labels=['ubuntu-24.04-arm', 'ARM64'])),
        ('producer/producer.json', lambda r: r['packages'][0].update(sha256='0' * 64)),
        ('producer/mini-build/build.json', lambda r: r.update(separateMinimalUpstreamBuild=True)),
        ('producer/full-build/build.json', lambda r: r['fixedSourceCompiles'][0].update(command='unrelated.cpp')),
        ('consumer/container-disconnected.json', lambda r: r[0]['NetworkSettings'].update(Networks={'bridge': {}})),
        ('consumer/container-after.json', lambda r: r[0]['Mounts'].append(dict(Destination='/workspace', RW=True))),
        ('consumer/execution/full/environment.json', lambda r: r['nativeCompilerPaths'].update(gcc='/usr/bin/gcc')),
        ('consumer/execution/mini/environment.json', lambda r: r['loaderEnvironment'].update(LD_LIBRARY_PATH='/producer')),
        ('consumer/execution/full/net8.0/disconnected.stdout.log', lambda r: r['image'].update(exactPixelRoundtrip=False)),
        ('consumer/execution/mini/net10.0/disconnected.stdout.log', lambda r: r['dnn'].update(status='passed')),
        ('consumer/execution/disconnected.json', lambda r: r.update(probeCases=0)),
        ('consumer/execution/disconnected-probe.stdout.log', lambda r: r.update(fixedBehaviorFailures=1)),
        ('package-entries/managed.json', lambda r: r.remove(next(v for v in r if v['path'] == 'lib/net10.0/JYPPX.OpenCV.CSharp.API.dll'))),
        ('package-entries/full.json', lambda r: r[-1].update(sha256='0' * 64)),
    ]
    for name, mutate in json_changes:
        files = dict(originals)
        value = json.loads(files[name])
        mutate(value)
        files[name] = (json.dumps(value) + '\n').encode()
        raw = s.zip_bytes(files)
        current = copy.deepcopy(record)
        current['archive'] = s.row(raw, PREFIX + '/evidence.zip')
        current['files'] = [s.row(b, n) for n, b in sorted(files.items())]
        reject(current, raw)
    for name, transform in [
        ('consumer/execution/full/net8.0/Program.cs', lambda b: b + b'\n// substituted\n'),
        ('consumer/execution/mini/net10.0/Consumer.csproj', lambda b: b.replace(b'fedora.44-x64', b'linux-x64')),
        ('consumer/execution/full/net8.0/execute.stderr.log', lambda b: b + b'unreviewed warning\n'),
        ('consumer/execution/mini/net10.0/disconnected.stderr.log', lambda b: b + b'warning\n'),
        ('consumer/execution/full/net10.0/publish.stdout.log', lambda b: b + b'warning NU1903: regression\n'),
        ('logs/validate.log', lambda b: b.replace(b'Project invariant guard suite passed. Guards run: 161.', b'Subset passed.')),
        ('native/mini/libJYPPX.OpenCV.Native.so', lambda b: b + b'corrupted'),
    ]:
        files = dict(originals)
        files[name] = transform(files[name])
        s.require(files[name] != originals[name], 'Mutation did not alter original bytes')
        raw = s.zip_bytes(files)
        current = copy.deepcopy(record)
        current['archive'] = s.row(raw, PREFIX + '/evidence.zip')
        current['files'] = [s.row(b, n) for n, b in sorted(files.items())]
        reject(current, raw)
    return rejected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument('--collect', type=Path)
    parser.add_argument('--require-artifacts', action='store_true')
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    if args.collect:
        collect(repo, args.collect.absolute())
    record = s.read(repo / (PREFIX + '-evidence.json'))
    data = (repo / record['archive']['path']).read_bytes()
    validate(record, repo, data, args.require_artifacts)
    rejected = negatives(record, repo, data)
    print(f'HOSTED_FEDORA_51_SECURITY_EVIDENCE_OK invariants=161 ctests=6 consumers=4 disconnected=4 probe_cases=54 rejected={rejected}')


if __name__ == '__main__':
    main()
