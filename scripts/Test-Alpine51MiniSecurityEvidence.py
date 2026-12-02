"""Verify the Alpine Mini wrapper, shared upstream closure and isolated packages."""
import argparse
import copy
from functools import lru_cache
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import re
import runpy
import struct
import subprocess
import xml.etree.ElementTree as ET
import zipfile

BASE = 'a72083fc1df63ab5dca40254ec2909b3f7219ba2'
PARENT = '0511a204b3a67bff8199732a462f02a1e7deb551'
PREFIX = 'packaging/release/opencv-5.1.0-local-alpine-mini-security'
PARENT_RECEIPT = 'packaging/release/opencv-5.1.0-local-alpine-security-evidence.json'
IMAGE = 'alpine:3.23@sha256:fd791d74b68913cbb027c6546007b3f0d3bc45125f797758156952bc2d6daf40'
MODULES = ['core', 'imgproc', 'imgcodecs', 'videoio', 'geometry', 'flann']
OWN = ['scripts/Invoke-Alpine51MiniSecurityProducer.py', 'scripts/Invoke-Alpine51MiniSecurityConsumer.py', 'scripts/Test-Alpine51MiniSecurityEvidence.py', 'scripts/Test-Alpine51MiniSecurityEvidence.ps1', PREFIX + '-evidence.schema.json']
LIMITS = dict.fromkeys(['upstreamRebuilt', 'aotValidated', 'hostedValidated', 'activeIdentityPromoted', 'publicationAllowed', 'allRidsRemediated', 'completeThirdPartyReview', 'finalReleaseSbomApproved'], False)
COVERAGE = dict(nativeCtests=3, wrapperSources=9, nativeAbiExports=527, sharedUpstreamFiles=18, runtimeNativeFiles=19, managedFrameworks=15, packageConsumers=2, disconnectedExecutions=2)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def row(raw, name):
    return dict(path=name, bytes=len(raw), sha256=sha(raw))


def unpack(raw):
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        names = z.namelist()
        require(z.testzip() is None and len(names) == len(set(n.casefold() for n in names)), 'ZIP CRC or duplicate paths differ')
        require(all(n and not PurePosixPath(n).is_absolute() and '..' not in PurePosixPath(n).parts and ':' not in n and '\\' not in n for n in names), 'Unsafe ZIP path')
        return {n: z.read(n) for n in names}


@lru_cache(maxsize=None)
def git(repo, name):
    return subprocess.check_output(['git', '-C', str(repo), 'show', BASE + ':' + name]).replace(b'\r\n', b'\n')


def elf(raw, helper, name, native_names, expected_exports):
    require(helper.elf(raw) == 3, 'Expected native x64 ELF shared library')
    sections = helper.elf_sections(raw)
    strings = sections['.dynstr']
    def string(at):
        return strings[at:strings.index(b'\0', at)].decode()
    dynamic = list(struct.iter_unpack('<qQ', sections['.dynamic']))
    needed = [string(v) for k, v in dynamic if k == 1]
    paths = [string(v) for k, v in dynamic if k in (15, 29)]
    require(paths == ['$ORIGIN'] and b'GLIBC_' not in strings, 'Mini musl runtime paths differ')
    require(set(needed) <= native_names | {'libstdc++.so.6', 'libgcc_s.so.1', 'libc.musl-x86_64.so.1'}, 'Mini has dependencies outside its package/system closure')
    require(not any('protobuf' in n or '_dnn' in n for n in needed), 'Mini unexpectedly links DNN or Protobuf')
    exports = sorted(string(n) for n, info, other, section, value, size in struct.iter_unpack('<IBBHQQ', sections['.dynsym']) if section and info >> 4 in (1, 2) and info & 15 == 2 and other & 3 in (0, 3) and string(n).startswith('jyppx_ocv_'))
    if name == 'libJYPPX.OpenCV.Native.so':
        require(exports == expected_exports and len(exports) == 527, 'Mini actual ELF export set differs')
        require(sorted(n for n in needed if n.startswith('libopencv_')) == sorted('libopencv_' + v + '.so.501' for v in MODULES), 'Mini wrapper direct native closure differs')
    else:
        require(not exports, 'Upstream unexpectedly exports wrapper functions')
    return dict(name=name, needed=needed, runtimePaths=paths, primaryExports=len(exports))


def validate(record, files, repo, parent, parent_files, helper, artifacts=False):
    require(record['schemaVersion'] == 1 and record['status'] == 'verified-local-alpine-mini-security-candidate' and record['sourceCommit'] == BASE and record['upstreamProducerCommit'] == PARENT and record['rid'] == 'alpine.3.23-x64' and record['profile'] == 'mini' and record['openCvVersion'] == record['packageVersion'] == '5.1.0', 'Mini source/profile identity differs')
    require(record['coverage'] == COVERAGE and record['limits'] == LIMITS, 'Mini measured coverage or scope differs')
    require(record['artifactRoot'] == 'artifacts/opencv-5.1.0-alpine-mini-security/' + BASE, 'Mini artifact location differs')
    require(record['parentEvidence'] == row((repo / PARENT_RECEIPT).read_bytes(), PARENT_RECEIPT), 'Retained Full security receipt binding differs')
    require(record['sourceInputs'] == [row((repo / n).read_bytes().replace(b'\r\n', b'\n'), n) for n in sorted(OWN)], 'Mini verification tool source differs')
    require(record['files'] == [row(raw, n) for n, raw in sorted(files.items())], 'Mini evidence inventory differs')
    build = json.loads(files['build/build.json'])
    require(build['status'] == 'verified-local-alpine-mini-wrapper-shared-upstream' and build['sourceCommit'] == BASE and build['upstreamProducerCommit'] == PARENT and build['upstreamRebuilt'] is False and build['rid'] == record['rid'] and build['profile'] == 'mini', 'Actual Mini wrapper/upstream provenance differs')
    require((build['nativeCtests'], build['wrapperSources'], build['nativeAbiExports']) == (3, 9, 527), 'Actual Mini build measurements differ')
    require(build['producer'] == next(r for r in record['sourceInputs'] if r['path'] == OWN[0]), 'Executed Mini producer source differs')
    paths = ['Directory.Build.props', 'scripts/New-RuntimeInputArtifact.ps1', 'scripts/Get-NativeRuntimeProfileEvidence.ps1', 'packaging/runtime/runtime-lifecycle-refresh-matrix.json'] + subprocess.check_output(['git', '-C', str(repo), 'ls-tree', '-r', '--name-only', BASE, 'src/OpenCvSharp.Native']).decode().splitlines()
    require(build['sourceInputs'] == [row(git(repo, n), n) for n in sorted(paths)], 'Actual Mini compilation inputs differ from Git')
    parent_build = json.loads(parent_files['build/build.json'])
    parent_snapshot = unpack(parent_files['build/build-inputs.zip'])
    parent_native = {r['path']: r for r in parent_build['nativeFiles']}
    shared_names = sorted('libopencv_' + m + '.' + suffix for m in MODULES for suffix in ['so', 'so.501', 'so.5.1.0'])
    shared = [parent_native[n] for n in shared_names]
    require(build['sharedUpstreamFiles'] == shared, 'Shared upstream native bytes differ from verified remediated Full build')
    native = {r['path']: r for r in build['nativeFiles']}
    require(len(native) == 19 and {n: native[n] for n in shared_names} == {r['path']: r for r in shared}, 'Mini staged native closure differs')
    wrapper_name = 'libJYPPX.OpenCV.Native.so'
    wrapper = files['build/' + wrapper_name]
    require(row(wrapper, wrapper_name) == native[wrapper_name], 'Actual wrapper bytes differ from staged inputs')
    manifest = git(repo, 'src/OpenCvSharp.Native/generated/native_abi_mini_manifest.txt')
    expected_exports = sorted(re.findall(rb'^(jyppx_ocv_[A-Za-z0-9_]+)\|', manifest, re.M))
    elf(wrapper, helper, wrapper_name, set(native), [n.decode() for n in expected_exports])
    require(sorted(re.findall(rb'\b(jyppx_ocv_[A-Za-z0-9_]+)$', files['build/exports.stdout.log'], re.M)) == expected_exports, 'Actual nm export log differs')
    require(b'100% tests passed, 0 tests failed out of 3' in files['build/ctest.stdout.log'] and not files['build/ctest.stderr.log'], 'Native CTest result differs')
    for n in native:
        # The executed producer uses Path.with_suffix for its log prefixes.
        dynamic = files['build/' + str(Path('dynamic-' + n).with_suffix('.stdout.log'))]
        versions = files['build/' + str(Path('versions-' + n).with_suffix('.stdout.log'))]
        require(b'$ORIGIN' in dynamic and not any(v in dynamic + versions for v in [b'GLIBC_', b'libc.so.6', b'libprotobuf', b'libopencv_dnn', b'/workspace', b'libavcodec', b'libQt', b'libgtk']), 'Actual Mini ELF audit differs')
    deps = files['build/staged-wrapper-ldd.stdout.log'] + files['build/staged-wrapper-ldd.stderr.log']
    require(b'not found' not in deps and b'Error relocating' not in deps and b'libopencv_core.so.501' in deps, 'Actual staged Mini loader closure differs')
    database = json.loads(files['build/compile-commands.stdout.log'])
    actual_sources = sorted(c['file'].split('/src/OpenCvSharp.Native/', 1)[1] for c in database if 'JYPPX.OpenCV.Native.dir/' in c['command'])
    profile = json.loads(files['build/profile.stdout.log'])
    require(actual_sources == sorted(profile['Sources']) and len(actual_sources) == 9 and profile['SourceCount'] == 9 and profile['AbiFunctionCount'] == 527, 'Actual Mini compiler source set differs')
    require(b'libprotobuf' not in files['build/link-commands.stdout.log'] and b'libopencv_dnn' not in files['build/link-commands.stdout.log'], 'Unexpected Mini DNN/Protobuf linker input')
    provenance = json.loads(files['build/runtime-input.provenance.json'])
    require(provenance['RuntimeProfile'] == 'mini' and provenance['Rid'] == record['rid'] and provenance['ContainerImage'] == IMAGE and str(provenance['NativeAbiFunctionCount']) == '527' and str(provenance['NativeWrapperSourceCount']) == '9' and not provenance['SyntheticRuntimeInputs'] and provenance['DotNetVersion'] == '10.0.401', 'Actual Mini runtime metadata differs')
    require(files['build/parent-full-runtime-input.provenance.json'] == parent_snapshot['runtime-input.provenance.json'], 'Original Full upstream provenance differs')
    require(provenance['OpenCvCMakeArguments'] == json.loads(parent_snapshot['runtime-input.provenance.json'])['OpenCvCMakeArguments'], 'Shared upstream CMake arguments were relabeled as a new build')
    image, = json.loads(files['audit/image.json'])
    require(image['Architecture'] == 'amd64' and image['Os'] == 'linux' and 'alpine@' + IMAGE.split('@')[1] in image['RepoDigests'], 'Pinned native Alpine image differs')
    for name in ['containers-before.json', 'containers-restore.json', 'containers-disconnected.json', 'containers-after.json']:
        producer, consumer = json.loads(files['audit/' + name])
        require(all(c['Config']['Image'] == IMAGE and c['Image'] == image['Id'] and c['State']['Running'] and not c['State']['OOMKilled'] and not c['HostConfig']['Privileged'] for c in [producer, consumer]), 'Actual native container identity differs')
        mounts = {m['Destination']: m for m in consumer['Mounts']}
        require(set(mounts) == {'/work', '/input', '/apk-cache'} and mounts['/work']['RW'] and not mounts['/input']['RW'] and not mounts['/apk-cache']['RW'], 'Isolated readonly Mini input kit differs')
        producer_volume = next(m['Name'] for m in producer['Mounts'] if m['Destination'] == '/workspace')
        require(all(m.get('Name') != producer_volume for m in consumer['Mounts']), 'Producer source/install volume mounted in consumer')
        if name in ['containers-disconnected.json', 'containers-after.json']:
            require(not consumer['NetworkSettings']['Networks'], 'Final Mini execution container is connected to a network')
    bootstrap = json.loads(files['audit/consumer-bootstrap-inputs.json'])
    require(len(bootstrap['selected']) == 55 and all(re.fullmatch('[0-9a-f]{64}', r['sha256']) for r in bootstrap['selected']), 'Retained offline APK input inventory differs')
    require(b'OK:' in files['audit/consumer-bootstrap.stdout.log'] and b'--allow-untrusted' not in files['audit/bootstrap.sh'], 'Signed offline Alpine bootstrap result differs')
    package_roles = [('managed', 'JYPPX.OpenCV.CSharp.API'), ('mini', 'JYPPX.OpenCV.runtime.alpine.3.23-x64.mini')]
    require([(p['role'], p['id']) for p in record['packages']] == package_roles, 'Exact managed/Mini packages required')
    inventories = {}
    for p in record['packages']:
        spec = ET.fromstring(files[p['path'] + '.nuspec'])
        metadata = next(e for e in spec if e.tag.rsplit('}', 1)[-1] == 'metadata')
        values = {e.tag.rsplit('}', 1)[-1]: e for e in metadata}
        require(values['id'].text == p['id'] and values['version'].text == '5.1.0' and values['repository'].attrib == dict(type='git', url='https://github.com/guojin-yan/OpenCV-CSharp-API', commit=BASE), 'Actual package source identity differs')
        inventory = json.loads(files[p['path'] + '.inventory.json'])
        require(inventory['package'] == {k: p[k] for k in ['path', 'bytes', 'sha256']}, 'Original Mini package inventory binding differs')
        inventories[p['role']] = inventory['files']
        if p['role'] == 'mini':
            require({Path(r['path']).name: dict(r, path=Path(r['path']).name) for r in inventory['files'] if r['path'].startswith('runtimes/alpine.3.23-x64/native/')} == native, 'Actual Mini package payload differs')
        else:
            require(sorted(r['path'].split('/')[1] for r in inventory['files'] if r['path'].startswith('lib/') and r['path'].endswith('/JYPPX.OpenCV.CSharp.API.dll')) == ['net10.0', 'net46', 'net461', 'net462', 'net47', 'net471', 'net472', 'net48', 'net481', 'net5.0', 'net6.0', 'net7.0', 'net8.0', 'net9.0', 'netcoreapp3.1'], 'Actual managed package TFM set differs')
        spdx = json.loads(files['sbom/' + Path(p['path']).stem + '.spdx.json'])
        bound = {f['fileName'].removeprefix('./'): {h['algorithm']: h['checksumValue'] for h in f['checksums']} for f in spdx['files']}
        require(set(bound) == {r['path'] for r in inventory['files']} and all(bound[r['path']]['SHA256'] == r['sha256'] for r in inventory['files']), 'SPDX actual package entry binding differs')
        require(next(h['checksumValue'] for h in spdx['packages'][0]['checksums'] if h['algorithm'] == 'SHA256') == p['sha256'], 'SPDX original package digest differs')
        require(spdx['packages'][0]['packageVerificationCode']['packageVerificationCodeValue'] == hashlib.sha1(''.join(sorted(v['SHA1'] for v in bound.values())).encode()).hexdigest(), 'SPDX verification code differs')
    for name in ['scripts/Pack-Managed.ps1', 'scripts/Pack-Runtime.ps1', 'scripts/Stage-Runtime.ps1', 'scripts/PackageVersion.ps1', 'scripts/New-ReleasePackageSbom.ps1']:
        require(files['audit/executed/' + name] == git(repo, name), 'Actual executed packaging tool differs')
    for name in OWN[:2]:
        require(files['audit/executed/' + name] == (repo / name).read_bytes().replace(b'\r\n', b'\n'), 'Actual executed Mini measurement tool differs')
    consumer = json.loads(files['consumer/consumer.json'])
    require(consumer['status'] == 'verified-local-alpine-mini-package-consumers' and consumer['profile'] == 'mini' and consumer['rid'] == record['rid'] and consumer['packageConsumers'] == 2 and [r['tfm'] for r in consumer['runs']] == ['net8.0', 'net10.0'], 'Actual Mini consumers differ')
    require(consumer['packages'] == [{k: p[k] for k in ['path', 'bytes', 'sha256']} for p in record['packages']], 'Actual consumed Mini packages differ')
    environment = json.loads(files['consumer/environment.json'])
    require('ID=alpine' in environment['osRelease'] and '3.23.' in environment['osRelease'] and environment['architecture'] == 'x86_64' and not environment['producerSourcesPresent'] and not any(environment['nativeCompilerPaths'].values()) and not any(environment['loaderEnvironment'].values()), 'Actual compiler/source/loader isolation differs')
    for run in consumer['runs']:
        tfm = run['tfm']
        prefix = 'consumer/' + tfm + '/'
        result = json.loads(files[prefix + 'execute.stdout.log'])
        require(result == json.loads(files[prefix + 'consumer.json']), 'Raw Mini result differs from consumer receipt')
        require(files[prefix + 'Program.cs'].replace(b'\r\n', b'\n') == git(repo, 'tools/LinuxPackageModuleSmoke/Program.cs'), 'Actual executed Mini consumer source differs')
        project = files[prefix + 'Consumer.csproj'].decode()
        require('<RuntimeIdentifier>alpine.3.23-x64</RuntimeIdentifier>' in project and '<UseRidGraph>true</UseRidGraph>' in project and '<TargetFramework>' + tfm + '</TargetFramework>' in project and 'JYPPX.OpenCV.runtime.alpine.3.23-x64.mini' in project, 'Actual Mini consumer project identity differs')
        graph = json.loads(git(repo, 'packaging/runtime/runtime-distro-rid-graph.json'))
        graph['runtimes']['alpine.3.23-x64'] = {'#import': ['linux-musl-x64']}
        require(json.loads(files[prefix + 'runtime-distro-rid-graph.json']) == graph, 'Isolated Mini RID graph differs')
        for execution in [result, json.loads(files['audit/disconnected-' + tfm + '.stdout.log'])]:
            require(execution['status'] == 'passed' and execution['profile'] == 'mini' and execution['openCvVersion'] == execution['packageVersion'] == '5.1.0' and execution['nativeAbi'] == 1 and execution['architecture'] == 'X64' and execution['targetFramework'] == tfm and execution['runtimeVersion'] == run['runtime'], 'Actual Mini execution identity differs')
            require(execution['image']['exactPixelRoundtrip'] and execution['video']['frameCount'] == 3 and execution['video']['endOfFileVerified'] and all(f['maxAbsoluteError'] <= 5 for f in execution['video']['frames']), 'Mini PNG/MJPG numerical result differs')
            require(execution['dnn']['status'] == 'omitted' and execution['dnn']['inferenceExecuted'] is False, 'Mini DNN omission result differs')
            require({r['name']: dict(path=r['name'], bytes=r['bytes'], sha256=r['sha256']) for r in execution['nativeFiles']} == native, 'Executed Mini native bytes differ')
            loaded = execution['loadedOpenCvPaths']
            require(len(loaded) == 7 and {Path(p).name for p in loaded} == {wrapper_name} | {'libopencv_' + m + '.so.501' for m in MODULES} and all(p.startswith('/work/consumer/' + tfm + '/published/') for p in loaded), 'Mini loaded modules escape its published package')
            require(execution['managedAssemblySha256'] == next(r['sha256'] for r in inventories['managed'] if r['path'] == 'lib/' + tfm + '/JYPPX.OpenCV.CSharp.API.dll'), 'Executed managed DLL differs from actual package')
        require(not files[prefix + 'execute.stderr.log'] and not files['audit/disconnected-' + tfm + '.stderr.log'], 'Unexpected Mini execution diagnostic')
        require({Path(r['path']).name: dict(r, path=Path(r['path']).name) for r in run['publishedFiles'] if '.so' in Path(r['path']).name} == native, 'Published Mini native files differ')
        for name in ['restore.stdout.log', 'restore.stderr.log', 'publish.stdout.log', 'publish.stderr.log']:
            log = files[prefix + name].decode().lower()
            require('warning ' not in log and 'error ' not in log, 'Mini restore/publish diagnostic requires review')
    if artifacts:
        root = repo / record['artifactRoot']
        for p in record['packages']:
            raw = (root / p['path']).read_bytes()
            require(row(raw, p['path']) == {k: p[k] for k in ['path', 'bytes', 'sha256']}, 'Original Mini package bytes differ')
            payload = unpack(raw)
            require([row(raw, n) for n, raw in sorted(payload.items())] == inventories[p['role']], 'Original package ZIP entry bytes differ')
            if p['role'] == 'mini':
                for n, raw in payload.items():
                    if n.startswith('runtimes/alpine.3.23-x64/native/'):
                        elf(raw, helper, Path(n).name, set(native), [n.decode() for n in expected_exports])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, required=True)
    parser.add_argument('--require-artifacts', action='store_true')
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    parent_guard = runpy.run_path(str(repo / 'scripts/Test-Alpine51SecurityEvidence.py'))
    parent = json.loads((repo / PARENT_RECEIPT).read_bytes())
    parent_raw = (repo / parent['archive']['path']).read_bytes()
    require(parent['archive'] == row(parent_raw, parent['archive']['path']), 'Parent Alpine security archive differs')
    parent_files = unpack(parent_raw)
    helper = parent_guard['helper'](repo)
    parent_guard['validate'](parent, parent_files, repo, helper)
    record = json.loads((repo / (PREFIX + '-evidence.json')).read_bytes())
    raw = (repo / (PREFIX + '/evidence.zip')).read_bytes()
    require(record['archive'] == row(raw, PREFIX + '/evidence.zip'), 'Mini evidence archive differs')
    files = unpack(raw)
    def check(r, f, artifacts=False):
        validate(r, f, repo, parent, parent_files, helper, artifacts)
    check(record, files, args.require_artifacts)
    rejected = 0
    def reject(r, f, label):
        nonlocal rejected
        try:
            check(r, f)
        except (ValueError, KeyError, AssertionError):
            rejected += 1
        else:
            raise ValueError('Accepted semantic tampering: ' + label)
    for field, value in [('sourceCommit', '0' * 40), ('upstreamProducerCommit', BASE), ('profile', 'full'), ('rid', 'linux-musl-x64'), ('status', 'release-ready')]:
        changed = copy.deepcopy(record)
        changed[field] = value
        reject(changed, files, field)
    for field in LIMITS:
        changed = copy.deepcopy(record)
        changed['limits'][field] = True
        reject(changed, files, field)
    for field in COVERAGE:
        changed = copy.deepcopy(record)
        changed['coverage'][field] += 1
        reject(changed, files, field)
    for path, transform in [
        ('build/build.json', lambda b: b.replace(b'"upstreamRebuilt": false', b'"upstreamRebuilt": true')),
        ('build/staged-wrapper-ldd.stdout.log', lambda b: b + b'libunavailable.so not found\n'),
        ('build/compile-commands.stdout.log', lambda b: b.replace(b'src/imgproc.cpp', b'src/changed.cpp')),
        ('build/link-commands.stdout.log', lambda b: b + b' libprotobuf.a\n'),
        ('consumer/net8.0/Program.cs', lambda b: b.replace(b'Architecture.X64', b'Architecture.Arm64')),
        ('consumer/net10.0/Consumer.csproj', lambda b: b.replace(b'alpine.3.23-x64', b'linux-x64')),
        ('consumer/net8.0/runtime-distro-rid-graph.json', lambda b: b.replace(b'linux-musl-x64', b'linux-x64')),
        ('consumer/net10.0/execute.stderr.log', lambda b: b + b'unreviewed native warning\n'),
        ('consumer/net8.0/restore.stderr.log', lambda b: b + b'warning NU1903\n'),
        ('audit/disconnected-net10.0.stdout.log', lambda b: b.replace(b'"exactPixelRoundtrip":true', b'"exactPixelRoundtrip":false')),
        ('audit/containers-after.json', lambda b: b.replace(b'"Privileged": false', b'"Privileged": true')),
        ('build/libJYPPX.OpenCV.Native.so', lambda b: b[:18] + b'\xb7\x00' + b[20:]),
    ]:
        changed_files = dict(files)
        changed_files[path] = transform(files[path])
        require(changed_files[path] != files[path], 'Negative fixture did not change bytes: ' + path)
        changed = copy.deepcopy(record)
        changed['files'] = [row(raw, n) for n, raw in sorted(changed_files.items())]
        reject(changed, changed_files, path)
    print(f'LOCAL_ALPINE_51_MINI_SECURITY_EVIDENCE_OK ctests=3 exports=527 consumers=2 disconnected=2 upstream_rebuilt=false rejected={rejected}')


if __name__ == '__main__':
    main()
