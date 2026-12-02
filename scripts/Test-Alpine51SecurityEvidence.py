"""Check the retained local Alpine Full security build and package executions."""
import argparse
import copy
from functools import lru_cache
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import re
import subprocess
import shlex
import struct
import types
import xml.etree.ElementTree as ET
import zipfile

PREFIX = 'packaging/release/opencv-5.1.0-local-alpine-security'
BASE = '0511a204b3a67bff8199732a462f02a1e7deb551'
IMAGE = 'alpine:3.23@sha256:fd791d74b68913cbb027c6546007b3f0d3bc45125f797758156952bc2d6daf40'
OWN = ['scripts/Collect-Alpine51SecurityBuild.py', 'scripts/Invoke-Alpine51SecurityConsumer.py', 'scripts/Initialize-Alpine51SecurityConsumer.sh', 'scripts/Repair-Alpine51HostSdkMetadata.ps1', 'scripts/Test-Alpine51SecurityEvidence.py', 'scripts/Test-Alpine51SecurityEvidence.ps1', PREFIX + '-evidence.schema.json']


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def file_row(raw, path):
    return dict(path=path, bytes=len(raw), sha256=sha(raw))


def unpack(raw):
    with zipfile.ZipFile(io.BytesIO(raw)) as archive:
        require(archive.testzip() is None, 'Evidence ZIP CRC differs')
        names = archive.namelist()
        require(len(names) == len(set(names)), 'Duplicate archive entry')
        require(all(not PurePosixPath(n).is_absolute() and '..' not in PurePosixPath(n).parts and '\\' not in n and ':' not in n for n in names), 'Unsafe archive path')
        return {n: archive.read(n) for n in names}


@lru_cache(maxsize=None)
def git_bytes(repo, path):
    return subprocess.check_output(['git', '-C', str(repo), 'show', BASE + ':' + path])


def helper(repo):
    module = types.ModuleType('retained_alpine_helpers')
    module.__file__ = str(repo / 'scripts/Linux51Security.py')
    exec(compile(git_bytes(repo, 'scripts/Linux51Security.py'), module.__file__, 'exec'), module.__dict__)
    return module


def dependency_log(raw):
    require(raw[:16] == b'# ninjadeps\n\x04\0\0\0', 'Actual Samu dependency log is required')
    paths, records, at = [], {}, 16
    while at < len(raw):
        encoded, = struct.unpack_from('<I', raw, at)
        size = encoded & 0x7fffffff
        at += 4
        require(size >= 4 and size % 4 == 0 and at + size <= len(raw), 'Malformed Samu dependency record')
        value = raw[at:at + size]
        if encoded & 0x80000000:
            require(size >= 12, 'Malformed Samu dependency list')
            output, = struct.unpack_from('<I', value)
            ids = struct.unpack_from('<' + 'I' * ((size - 12) // 4), value, 12)
            require(output < len(paths) and all(i < len(paths) for i in ids), 'Unknown Samu dependency path')
            records[paths[output]] = [paths[i] for i in ids]
        else:
            checksum, = struct.unpack_from('<I', value, size - 4)
            require(checksum == (~len(paths) & 0xffffffff), 'Samu dependency path checksum differs')
            paths.append(value[:-4].rstrip(b'\0').decode())
        at += size
    return records


def validate(record, files, repo, s, require_artifacts=False):
    require(record['schemaVersion'] == 1 and record['status'] == 'verified-local-alpine-full-security-candidate' and record['sourceCommit'] == BASE and record['rid'] == 'alpine.3.23-x64' and record['profile'] == 'full' and record['openCvVersion'] == record['packageVersion'] == '5.1.0', 'Alpine evidence identity differs')
    require(record['coverage'] == dict(nativeCtests=3, producerProbeCases=18, freshProbeCases=18, protobufObjects=42, packageConsumers=2, runtimeNativeFiles=52, managedFrameworks=15), 'Measured coverage differs')
    require(record['limits'] == dict(hostedValidated=False, publicationAllowed=False, miniValidated=False, aotValidated=False, activeIdentityPromoted=False, completeThirdPartyReview=False, allRidsRemediated=False, onnxExploitabilityDemonstrated=False), 'Local Alpine scope cannot authorize release or other coverage')
    require(record['artifactRoot'] == 'artifacts/opencv-5.1.0-alpine-security/' + BASE, 'Retained artifact location differs')
    require([(p['role'], p['id'], p['path']) for p in record['packages']] == [('managed', 'JYPPX.OpenCV.CSharp.API', 'packages/JYPPX.OpenCV.CSharp.API.5.1.0.nupkg'), ('full', 'JYPPX.OpenCV.runtime.alpine.3.23-x64', 'packages/JYPPX.OpenCV.runtime.alpine.3.23-x64.5.1.0.nupkg')], 'Exact managed/Full package roles required')
    require(record['sourceInputs'] == [file_row((repo / p).read_bytes().replace(b'\r\n', b'\n'), p) for p in sorted(OWN)], 'Verifier input bytes differ')
    require(record['files'] == [file_row(raw, name) for name, raw in sorted(files.items())], 'Retained evidence entry inventory differs')
    host_sdk = next(line.strip().split()[-1] for line in files['audit/host-dotnet.log'].decode('utf-8-sig').splitlines() if line.strip().startswith('Version:'))
    require(host_sdk == '10.0.401', 'Actual host packing SDK differs from corrected metadata')
    for name in ['scripts/Pack-Managed.ps1', 'scripts/Pack-Runtime.ps1', 'scripts/PackageVersion.ps1', 'scripts/New-ReleasePackageSbom.ps1']:
        require(files['audit/executed/' + name] == git_bytes(repo, name).replace(b'\r\n', b'\n'), 'Executed package tool source differs')
    image, = json.loads(files['audit/image.json'])
    require(image['Architecture'] == 'amd64' and image['Os'] == 'linux' and IMAGE.split(':3.23', 1)[0] + '@' + IMAGE.split('@', 1)[1] in image['RepoDigests'], 'Actual pinned Alpine image differs')
    for name in ['audit/containers-before.json', 'audit/containers-after.json']:
        containers = json.loads(files[name])
        require(len(containers) == 2 and all(c['Config']['Image'] == IMAGE and c['Image'] == image['Id'] and c['State']['Running'] and not c['State']['OOMKilled'] and not c['HostConfig']['Privileged'] for c in containers), 'Actual native Alpine container identity differs')
        producer, consumer_container = containers
        mounts = {m['Destination']: m for m in consumer_container['Mounts']}
        require(set(mounts) == {'/work', '/repo-input', '/input'} and not mounts['/repo-input']['RW'] and not mounts['/input']['RW'] and mounts['/work']['RW'] and mounts['/input']['Type'] == 'bind', 'Actual consumer readonly input mounts differ')
        producer_volume = next(m['Name'] for m in producer['Mounts'] if m['Destination'] == '/workspace')
        require(all(m.get('Name') != producer_volume for m in consumer_container['Mounts']), 'Producer native build volume is mounted in consumer')
    build = json.loads(files['build/build.json'])
    snapshot = unpack(files['build/build-inputs.zip'])
    require(build['sourceCommit'] == BASE and build['status'] == 'verified-local-alpine-full-security-build' and build['rid'] == record['rid'] and build['profile'] == 'full' and build['nativeCtests'] == 3 and build['producerProbeCases'] == 18 and build['protobufObjects'] == 42, 'Actual build identity differs')
    require(build['upstreamCommit'] == 'e4f78fbcf1a773fbed69e14500e8b734963eb585' and build['contribCommit'] == 'b67a855188a3d683813731010f6d39ac614733a4', 'Official upstream commits differ')
    require(build['archive'] == file_row(files['build/build-inputs.zip'], 'build-inputs.zip') and build['files'] == [file_row(raw, name) for name, raw in sorted(snapshot.items())], 'Build snapshot inventory differs')
    require(build['limits'] == dict(hostedValidated=False, publicationAllowed=False, miniValidated=False, activeIdentityPromoted=False, completeThirdPartyReview=False, onnxExploitabilityDemonstrated=False), 'Build coverage was expanded')
    require(build['collector'] == next(r for r in record['sourceInputs'] if r['path'] == 'scripts/Collect-Alpine51SecurityBuild.py'), 'Executed collector differs')
    expected_inputs = ['Directory.Build.props', 'scripts/Invoke-LifecycleRefreshContainerProducer.sh', 'scripts/Build-OpenCV.ps1', 'scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Apply-Protobuf51SecurityPatch.ps1', 'scripts/New-RuntimeInputArtifact.ps1', 'scripts/Invoke-ProtobufMessageSetProbe.py', 'tools/ProtobufMessageSetProbe/Program.cpp', 'packaging/runtime/runtime-lifecycle-refresh-matrix.json']
    expected_inputs += subprocess.check_output(['git', '-C', str(repo), 'ls-tree', '-r', '--name-only', BASE, 'src/OpenCvSharp.Native']).decode().splitlines()
    require(build['sourceInputs'] == [file_row(git_bytes(repo, p).replace(b'\r\n', b'\n'), p) for p in sorted(expected_inputs)], 'Native compilation inputs differ from executed Git source')
    require(snapshot['executed/Linux51Security.py'] == git_bytes(repo, 'scripts/Linux51Security.py'), 'Historical byte parser differs')
    cached = json.loads(snapshot['source/cache-provenance.json'])['repositories']
    refs = json.loads(snapshot['source/upstream-refs.json'])
    require(len(cached) == 2 and set(refs) == {'opencv', 'opencv_contrib'}, 'Official tag object-cache inventory differs')
    for name, commit in [('opencv', build['upstreamCommit']), ('opencv_contrib', build['contribCommit'])]:
        cache = next(r for r in cached if r['repository'] == 'https://github.com/opencv/' + name + '.git')
        require(cache['commit'] == refs[name]['commit'] == commit and cache['tree'] == refs[name]['tree'] and cache['tagObject'] == refs[name]['tagObject'] and cache['tag'] == '5.1.0' and cache['connectivityChecked'] is True, 'Cached official tag objects differ from actual native checkout')
        require(cache['cache'] == '/workspace/source-cache/' + name + '.git' and refs[name]['remote'] == 'file://' + cache['cache'] and ('url.file://' + cache['cache'] + '.insteadof=' + cache['repository']) in snapshot['source/git-config.log'].decode(), 'Actual local Git source-cache mapping differs')
    fixed = {'extension_set_inl.h': '54935d04afab2bd448d8637447fbdf3443c60f48718fed9d27b6a82515ace69f', 'wire_format.cc': '52d8c266a2e3e426b8afa15e7b26b36835eef730256026d0be2172dcbf6373a6', 'wire_format_lite.h': 'b0917bc93e9c7cbc2e6109a5f3f7891ec4f6825c5e893327539e3bb4bb5949d2'}
    require(build['modifiedOpenCvFiles'] == sorted(['3rdparty/protobuf/src/google/protobuf/' + p for p in fixed] + ['modules/photo/src/ccm/ccm.cpp']), 'Upstream source modification scope differs')
    for name, digest in fixed.items():
        require(sha(snapshot['fixed/' + name].replace(b'\r\n', b'\n')) == digest, 'Fixed upstream production source differs')
    objects = s.archive_objects(snapshot['library/liblibprotobuf.a'])
    require({p.removeprefix('objects/'): raw for p, raw in snapshot.items() if p.startswith('objects/')} == objects, 'Retained objects differ from the compiled library')
    compiles = build['fixedSourceCompiles']
    require([Path(c['source']).name for c in compiles] == ['wire_format.cc', 'extension_set.cc', 'wire_format_lite.cc'], 'Fixed compilation inventory differs')
    database = json.loads(snapshot['tracking/compile_commands.json'])
    actual_dependencies = dependency_log(snapshot['tracking/ninja.deps'])
    for c in compiles:
        name = Path(c['source']).name
        entries = [e for e in database if e['file'] == c['source']]
        require(len(entries) == 1 and entries[0]['command'] == c['command'] and c['command'] in snapshot['tracking/protobuf.commands.log'].decode() and c['object'] in objects, 'Actual fixed-source compiler/archive inputs differ')
        deps = snapshot['tracking/' + name + '.deps.log'].decode()
        tokens = shlex.split(c['command'])
        object_path = tokens[tokens.index('-o') + 1]
        require(deps.splitlines() == actual_dependencies[object_path], 'Actual Samu dependency log differs from retained header inputs')
        require(c['source'] in deps and (c['fixedHeader'] is None or c['fixedHeader'] in deps), 'Fixed header dependency absent')
    link_commands = [shlex.split(line) for line in snapshot['tracking/dnn.commands.log'].decode().splitlines() if '-o lib/libopencv_dnn.so.5.1.0' in line]
    require(len(link_commands) == 1 and '3rdparty/lib/liblibprotobuf.a' in link_commands[0], 'Protobuf is absent from actual DNN link inputs')
    before, after = s.elf_sections(snapshot['dnn/built.so']), s.elf_sections(snapshot['dnn/installed.so'])
    require(all(before[n] == after[n] for n in ['.text', '.rodata', '.data', '.eh_frame']), 'DNN executable/data sections differ after install')
    s.fixed_probe(json.loads(snapshot['probe/probe.stdout.json']))
    require(s.elf(snapshot['probe/probe']) in (2, 3) and s.elf_sections(snapshot['probe/probe'])['.interp'].rstrip(b'\0') == b'/lib/ld-musl-x86_64.so.1', 'Probe must use the native musl loader')
    probe_run = json.loads(snapshot['probe/run.json'])
    require(probe_run['compileExitCode'] == probe_run['probeExitCode'] == 0 and probe_run['expected'] == 'fixed' and probe_run['library']['sha256'] == sha(snapshot['library/liblibprotobuf.a']) and probe_run['binary']['sha256'] == sha(snapshot['probe/probe']), 'Actual library probe binding differs')
    require(probe_run['source']['sha256'] == sha(git_bytes(repo, 'tools/ProtobufMessageSetProbe/Program.cpp')) and not snapshot['probe/probe.stderr.log'], 'Probe source or stderr differs')
    require(b'100% tests passed, 0 tests failed out of 3' in snapshot['ctest.log'], 'Native CTest result differs')
    provenance = json.loads(snapshot['runtime-input.provenance.json'])
    require(provenance['ContainerImage'] == IMAGE and provenance['ContainerImageId'] == image['Id'] and provenance['Rid'] == record['rid'] and str(provenance['NativeAbiFunctionCount']) == '2669' and provenance['RuntimeProfile'] == 'full' and not provenance['SyntheticRuntimeInputs'] and provenance['DotNetVersion'] == '10.0.401', 'Actual runtime input provenance differs')
    original = json.loads(snapshot['source/original-runtime-input.provenance.json'])
    correction = json.loads(snapshot['source/host-sdk-metadata-correction.json'])
    require(original['DotNetVersion'] == correction['originalValue'] == '10.0.302' and correction['correctedValue'] == '10.0.401' and correction['field'] == 'DotNetVersion' and correction['status'] == 'verified-host-sdk-metadata-only-correction' and correction['nativeBytesUnchanged'] is True, 'Original SDK metadata correction differs')
    require(correction['originalProvenanceSha256'] == sha(snapshot['source/original-runtime-input.provenance.json']) and correction['correctedProvenanceSha256'] == sha(snapshot['runtime-input.provenance.json']), 'Original/corrected provenance byte binding differs')
    original['DotNetVersion'] = '10.0.401'
    require(original == provenance and file_row(snapshot['executed/Repair-Alpine51HostSdkMetadata.ps1'], 'scripts/Repair-Alpine51HostSdkMetadata.ps1') == next(r for r in record['sourceInputs'] if r['path'] == 'scripts/Repair-Alpine51HostSdkMetadata.ps1'), 'Metadata reissue changed additional fields or tool source')
    native = {r['path']: r for r in build['nativeFiles']}
    require(len(native) == 52 and native['libopencv_dnn.so.5.1.0']['sha256'] == sha(snapshot['dnn/installed.so']), 'Native package/DNN binding differs')
    require({Path(r['path']).name: dict(r, path=Path(r['path']).name) for r in correction['nativeFiles']} == native, 'Native bytes differ across the metadata-only reissue')
    for name in native:
        dynamic = snapshot['elf/' + name + '.dynamic.log'].decode()
        require('$ORIGIN' in dynamic and not any(p in dynamic for p in ['GLIBC_', 'libc.so.6', 'ld-linux', '/workspace', 'libQt', 'libgtk', 'libavcodec']), 'Musl ELF dependency boundary differs')
    for package in record['packages']:
        spec = ET.fromstring(files[package['path'] + '.nuspec'])
        metadata = next(e for e in spec if e.tag.rsplit('}', 1)[-1] == 'metadata')
        values = {e.tag.rsplit('}', 1)[-1]: e for e in metadata}
        require(values['id'].text == package['id'] and values['version'].text == '5.1.0' and values['repository'].attrib == dict(type='git', url='https://github.com/guojin-yan/OpenCV-CSharp-API', commit=BASE), 'Actual package identity or repository commit differs')
        inventory = json.loads(files[package['path'] + '.inventory.json'])
        require(inventory['package'] == {k: package[k] for k in ['path', 'bytes', 'sha256']}, 'Original package inventory binding differs')
        entries = inventory['files']
        if package['role'] == 'full':
            payload = {Path(r['path']).name: dict(r, path=Path(r['path']).name) for r in entries if r['path'].startswith('runtimes/alpine.3.23-x64/native/')}
            require(payload == native, 'Actual package inventory native files differ')
        else:
            require(sorted(r['path'].split('/')[1] for r in entries if r['path'].startswith('lib/') and r['path'].endswith('/JYPPX.OpenCV.CSharp.API.dll')) == ['net10.0', 'net46', 'net461', 'net462', 'net47', 'net471', 'net472', 'net48', 'net481', 'net5.0', 'net6.0', 'net7.0', 'net8.0', 'net9.0', 'netcoreapp3.1'], 'Actual managed package framework set differs')
    consumer = json.loads(files['consumer/consumer.json'])
    require(consumer['status'] == 'verified-local-alpine-full-package-consumers' and consumer['rid'] == record['rid'] and consumer['profile'] == 'full' and consumer['packageConsumers'] == 2 and consumer['freshProbeCases'] == 18, 'Consumer identity/scope differs')
    require(consumer['limits'] == dict(hostedValidated=False, publicationAllowed=False, miniValidated=False, aotValidated=False, completeThirdPartyReview=False), 'Consumer scope was expanded')
    environment = json.loads(files['consumer/environment.json'])
    require('ID=alpine' in environment['osRelease'] and '3.23.' in environment['osRelease'] and environment['architecture'] == 'x86_64' and not environment['producerSourcesPresent'] and not any(environment['nativeCompilerPaths'].values()) and not any(environment['loaderEnvironment'].values()), 'Actual consumer compiler/loader/source isolation differs')
    require(consumer['packages'] == [{k: p[k] for k in ['path', 'bytes', 'sha256']} for p in record['packages']], 'Executed package feed differs')
    require([r['tfm'] for r in consumer['runs']] == ['net8.0', 'net10.0'], 'Exact framework executions required')
    require(json.loads(files['consumer/probe-execute.stdout.log']) == json.loads(snapshot['probe/probe.stdout.json']) and not files['consumer/probe-execute.stderr.log'] and files['consumer/probe'] == snapshot['probe/probe'], 'Fresh bounded exact-binary replay differs')
    for run in consumer['runs']:
        prefix = 'consumer/' + run['tfm'] + '/'
        result = json.loads(files[prefix + 'execute.stdout.log'])
        require(result == json.loads(files[prefix + 'consumer.json']) and result['status'] == 'passed' and result['profile'] == 'full' and result['openCvVersion'] == '5.1.0' and result['architecture'] == 'X64', 'Raw native execution result differs')
        require(result['image']['exactPixelRoundtrip'] and result['video']['frameCount'] == 3 and result['video']['endOfFileVerified'] and result['dnn']['status'] == 'passed' and result['dnn']['inferenceExecuted'] and len(result['dnn']['inferences']) == 2 and all(i['input'] == i['output'] and i['maxAbsoluteError'] == 0 for i in result['dnn']['inferences']), 'PNG/MJPG/ONNX numerical results differ')
        require(re.fullmatch(rb'\[ WARN:0@[0-9.]+\] global net_impl_backend.cpp:388 setPreferableTarget Targets are not supported by the new graph engine for now\n', files[prefix + 'execute.stderr.log']) is not None, 'Unexpected native execution diagnostic differs from retained upstream target warning')
        require(files[prefix + 'Program.cs'].replace(b'\r\n', b'\n') == git_bytes(repo, 'tools/LinuxPackageModuleSmoke/Program.cs').replace(b'\r\n', b'\n'), 'Actual consumer source differs')
        require(files[prefix + 'identity-opset13.onnx.base64'].replace(b'\r\n', b'\n') == git_bytes(repo, 'tests/OpenCvSharp.Tests/Dnn/Fixtures/identity-opset13.onnx.base64').replace(b'\r\n', b'\n'), 'Actual fixed ONNX fixture differs')
        project = files[prefix + 'Consumer.csproj'].decode()
        require('<RuntimeIdentifier>alpine.3.23-x64</RuntimeIdentifier>' in project and '<SelfContained>false</SelfContained>' in project and '<UseRidGraph>true</UseRidGraph>' in project and '<TargetFramework>' + run['tfm'] + '</TargetFramework>' in project, 'Actual consumer RID/framework differs')
        graph = json.loads(git_bytes(repo, 'packaging/runtime/runtime-distro-rid-graph.json'))
        graph['runtimes']['alpine.3.23-x64'] = {'#import': ['linux-musl-x64']}
        require(json.loads(files[prefix + 'runtime-distro-rid-graph.json']) == graph, 'Isolated Alpine RID projection differs')
        require(result['nativeAbi'] == 1 and result['targetFramework'] == run['tfm'] and result['runtimeVersion'] == run['runtime'] and len(result['loadedOpenCvPaths']) == 18, 'Executed runtime, ABI or loaded module count differs')
        observed = {r['name']: dict(path=r['name'], bytes=r['bytes'], sha256=r['sha256']) for r in result['nativeFiles']}
        require(observed == native, 'Executed native files differ from producer runtime inputs')
        managed_package = record['packages'][0]
        managed_entries = json.loads(files[managed_package['path'] + '.inventory.json'])['files']
        require(result['managedAssemblySha256'] == next(r['sha256'] for r in managed_entries if r['path'] == 'lib/' + run['tfm'] + '/JYPPX.OpenCV.CSharp.API.dll'), 'Executed managed assembly differs from its original package')
        published_native = {Path(r['path']).name: dict(r, path=Path(r['path']).name) for r in run['publishedFiles'] if '.so' in Path(r['path']).name}
        require(published_native == native, 'Published native inventory differs from actual loaded inputs')
        for name in ['restore.stdout.log', 'restore.stderr.log', 'publish.stdout.log', 'publish.stderr.log']:
            log = files[prefix + name].decode()
            require('warning ' not in log.lower() and 'error ' not in log.lower(), 'Consumer restore/publish diagnostics require review')
    if require_artifacts:
        root = repo / record['artifactRoot']
        require(root.resolve().is_dir(), 'Retained local artifacts are required')
        for package in record['packages']:
            path = root / package['path']
            require(file_row(path.read_bytes(), package['path']) == {k: package[k] for k in ['path', 'bytes', 'sha256']}, 'Original package bytes differ')
            with zipfile.ZipFile(path) as archive:
                require(archive.testzip() is None, 'Actual package CRC differs')
                actual = {Path(n).name: file_row(archive.read(n), Path(n).name) for n in archive.namelist() if n.startswith('runtimes/alpine.3.23-x64/native/') and not n.endswith('/')}
                if package['role'] == 'full':
                    require(actual == native, 'Actual package native bytes differ')
                else:
                    require(len([n for n in archive.namelist() if n.startswith('lib/') and n.endswith('/JYPPX.OpenCV.CSharp.API.dll')]) == 15, 'Managed package framework count differs')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, required=True)
    parser.add_argument('--require-artifacts', action='store_true')
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    record = json.loads((repo / (PREFIX + '-evidence.json')).read_bytes())
    raw = (repo / (PREFIX + '/evidence.zip')).read_bytes()
    require(record['archive'] == file_row(raw, PREFIX + '/evidence.zip'), 'Evidence archive digest differs')
    files, s = unpack(raw), helper(repo)
    validate(record, files, repo, s, args.require_artifacts)
    mutations = [
        ('profile', 'mini'), ('sourceCommit', '0' * 40), ('rid', 'linux-x64'), ('status', 'release-ready'),
    ]
    rejected = 0
    for key, value in mutations:
        changed = copy.deepcopy(record)
        changed[key] = value
        try:
            validate(changed, files, repo, s)
        except (ValueError, KeyError, AssertionError):
            rejected += 1
        else:
            raise ValueError('Accepted invalid evidence: ' + key)
    for key in record['limits']:
        changed = copy.deepcopy(record)
        changed['limits'][key] = True
        try:
            validate(changed, files, repo, s)
        except ValueError:
            rejected += 1
        else:
            raise ValueError('Accepted expanded scope: ' + key)
    for key in record['coverage']:
        changed = copy.deepcopy(record)
        changed['coverage'][key] += 1
        try:
            validate(changed, files, repo, s)
        except ValueError:
            rejected += 1
        else:
            raise ValueError('Accepted invented coverage: ' + key)
    # Rehash the enclosing inventories so these controls exercise the semantic
    # bindings rather than only the outer ZIP digest.
    def reject_changed(changed_files, label):
        nonlocal rejected
        changed = copy.deepcopy(record)
        changed['files'] = [file_row(raw, name) for name, raw in sorted(changed_files.items())]
        try:
            validate(changed, changed_files, repo, s)
        except (ValueError, KeyError, AssertionError):
            rejected += 1
        else:
            raise ValueError('Accepted rehashed tampering: ' + label)

    for path, transform in [
        ('consumer/probe-execute.stdout.log', lambda raw: raw.replace(b'"fixedBehaviorFailures":0', b'"fixedBehaviorFailures":8')),
        ('consumer/net8.0/Program.cs', lambda raw: raw.replace(b'Architecture.X64', b'Architecture.Arm64')),
        ('consumer/net10.0/Consumer.csproj', lambda raw: raw.replace(b'alpine.3.23-x64', b'linux-x64')),
        ('consumer/net8.0/restore.stderr.log', lambda raw: raw + b'warning NU1903: rejected control\n'),
        ('consumer/net10.0/execute.stderr.log', lambda raw: raw + b'unexpected native diagnostic\n'),
        ('consumer/net10.0/runtime-distro-rid-graph.json', lambda raw: raw.replace(b'linux-musl-x64', b'linux-x64')),
        ('audit/containers-after.json', lambda raw: raw.replace(b'alpine:3.23@sha256:', b'alpine:3.22@sha256:')),
    ]:
        changed_files = dict(files)
        changed_files[path] = transform(files[path])
        require(changed_files[path] != files[path], 'Negative fixture did not change its target: ' + path)
        reject_changed(changed_files, path)
    for path, transform in [
        ('fixed/wire_format.cc', lambda raw: raw + b'\n// unrelated source edit\n'),
        ('objects/wire_format.cc.o', lambda raw: raw[:18] + b'\xb7\x00' + raw[20:]),
        ('tracking/dnn.commands.log', lambda raw: raw.replace(b'liblibprotobuf.a', b'libunrelated.a')),
        ('tracking/ninja.deps', lambda raw: raw.replace(b'extension_set_inl.h', b'extension_set_bad.h')),
        ('probe/probe.stderr.log', lambda raw: raw + b'unexpected probe diagnostic\n'),
    ]:
        changed_files = dict(files)
        build = json.loads(files['build/build.json'])
        snapshot = unpack(files['build/build-inputs.zip'])
        snapshot[path] = transform(snapshot[path])
        require(snapshot[path] != unpack(files['build/build-inputs.zip'])[path], 'Negative build fixture did not change its target')
        raw = s.zip_bytes(snapshot)
        changed_files['build/build-inputs.zip'] = raw
        build['archive'] = file_row(raw, 'build-inputs.zip')
        build['files'] = [file_row(value, name) for name, value in sorted(snapshot.items())]
        changed_files['build/build.json'] = (json.dumps(build, indent=2) + '\n').encode()
        reject_changed(changed_files, path)
    print(f'LOCAL_ALPINE_51_SECURITY_EVIDENCE_OK ctests=3 producer_cases=18 replay_cases=18 consumers=2 rejected={rejected}')


if __name__ == '__main__':
    main()
