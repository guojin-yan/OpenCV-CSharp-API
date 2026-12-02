"""Validate actual musl AOT binaries, original security packages and execution."""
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
import zipfile

BASE = '2e47081e2b6609ad54d4273dfc2a27d424dc3293'
PREFIX = 'packaging/release/opencv-5.1.0-local-alpine-security-aot'
IMAGE = 'alpine:3.23@sha256:fd791d74b68913cbb027c6546007b3f0d3bc45125f797758156952bc2d6daf40'
PARENTS = ['packaging/release/opencv-5.1.0-local-alpine-security-evidence.json', 'packaging/release/opencv-5.1.0-local-alpine-mini-security-evidence.json']
OWN = ['scripts/Alpine51SecurityAot.py', 'scripts/Test-Alpine51SecurityAotEvidence.py', 'scripts/Test-Alpine51SecurityAotEvidence.ps1', PREFIX + '-evidence.schema.json']
COVERAGE = dict(publishes=2, executions=2, profiles=2, distributions=1, nativeEntries=71, publishWarnings=0, independentPngDecode=False)
LIMITS = dict.fromkeys(['upstreamRebuilt', 'packagesRepacked', 'hostedValidated', 'genericMuslValidated', 'activeIdentityPromoted', 'publicationAllowed', 'allRidsRemediated', 'completeThirdPartyReview', 'finalReleaseSbomApproved'], False)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def row(raw, name):
    return dict(path=name, bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest())


def unpack(raw):
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        names = z.namelist()
        require(z.testzip() is None and len(names) == len(set(n.casefold() for n in names)), 'AOT archive CRC/duplicate path differs')
        require(all(n and not PurePosixPath(n).is_absolute() and '..' not in PurePosixPath(n).parts and ':' not in n and '\\' not in n for n in names), 'Unsafe AOT archive path')
        return {n: z.read(n) for n in names}


@lru_cache(maxsize=None)
def git(repo, name):
    return subprocess.check_output(['git', '-C', str(repo), 'show', BASE + ':' + name]).replace(b'\r\n', b'\n')


def validate(record, files, repo, parents, helper, artifacts=False):
    require(record['schemaVersion'] == 1 and record['status'] == 'verified-local-alpine-security-aot-preview' and record['sourceCommit'] == BASE and record['openCvVersion'] == record['packageVersion'] == '5.1.0' and record['rid'] == 'linux-musl-x64' and record['packageRid'] == 'alpine.3.23-x64', 'Actual local Alpine AOT identity differs')
    require(record['coverage'] == COVERAGE and record['limits'] == LIMITS, 'Alpine AOT measured scope differs')
    require(record['parentEvidence'] == [row((repo / n).read_bytes(), n) for n in PARENTS], 'Original Alpine parent receipt binding differs')
    require(record['sourceInputs'] == [row((repo / n).read_bytes().replace(b'\r\n', b'\n'), n) for n in sorted(OWN)], 'Alpine AOT verification tool source differs')
    require(record['files'] == [row(raw, n) for n, raw in sorted(files.items())], 'Alpine AOT evidence entry inventory differs')
    require(files['executed/Alpine51SecurityAot.py'] == (repo / OWN[0]).read_bytes().replace(b'\r\n', b'\n'), 'Executed Alpine AOT helper differs')
    image, = json.loads(files['audit/producer-image.json'])
    require(image['Architecture'] == 'amd64' and image['Os'] == 'linux' and 'alpine@' + IMAGE.split('@')[1] in image['RepoDigests'], 'Pinned Alpine image differs')
    producer_container, = json.loads(files['audit/producer-container.json'])
    require(producer_container['Config']['Image'] == IMAGE and producer_container['Image'] == image['Id'] and not producer_container['State']['OOMKilled'] and not producer_container['HostConfig']['Privileged'], 'Actual native AOT producer image differs')
    require(record['artifactRoot'] == 'artifacts/opencv-5.1.0-alpine-security-aot', 'Local Alpine AOT artifact root differs')
    for profile, parent in zip(['full', 'mini'], parents):
        prefix = profile + '/'
        inputs = json.loads(files[prefix + 'inputs.json'])
        build = json.loads(files[prefix + 'build/producer.json'])
        require(inputs['sourceCommit'] == build['sourceCommit'] == BASE and inputs['profile'] == build['profile'] == profile and inputs['parentSourceCommit'] == parent['sourceCommit'] and inputs['packages'] == build['packages'] == parent['packages'], 'Exact Alpine AOT input packages/source differ')
        require(inputs['parentEvidence'] == PARENTS[0 if profile == 'full' else 1] and inputs['runtimePackageId'] == parent['packages'][1]['id'], 'Actual AOT runtime package identity differs')
        count = 52 if profile == 'full' else 19
        require(build['status'] == 'verified-local-alpine-security-aot-publish' and build['sdk'] == '10.0.110' and build['runtime'] == '10.0.15' and build['rid'] == 'linux-musl-x64' and build['packageRid'] == 'alpine.3.23-x64' and build['warningCount'] == 0 and build['freshProjectAndCache'] and build['upstreamRebuilt'] is False and build['packageRepacked'] is False, 'Measured AOT toolchain/fresh cache differs')
        parent_raw = unpack((repo / parent['archive']['path']).read_bytes())
        parent_build = json.loads(parent_raw['build/build.json'])
        native = {r['path']: r for r in parent_build['nativeFiles']}
        require(len(native) == count and build['nativeFiles'] == inputs['nativeFiles'] == parent_build['nativeFiles'], 'AOT native package byte inventory differs')
        published = {r['path']: r for r in build['publishedFiles']}
        require({n: r for n, r in published.items() if '.so' in n} == native and not any(n.endswith('.dll') for n in published), 'AOT published package closure differs')
        executable = files[prefix + 'build/HostedLinuxAotConsumer']
        require(row(executable, 'HostedLinuxAotConsumer') == published['HostedLinuxAotConsumer'] and helper.elf(executable) in [2, 3], 'Actual native AOT executable bytes differ')
        sections = helper.elf_sections(executable)
        require(sections['.interp'].rstrip(b'\0') == b'/lib/ld-musl-x86_64.so.1' and b'GLIBC_' not in sections['.dynstr'] and not any(n in sections['.dynstr'] for n in [b'libcoreclr', b'libclrjit', b'libhostfxr']), 'Actual native AOT musl/CLR boundary differs')
        require(files[prefix + 'build/Program.cs'] == git(repo, 'tools/HostedLinuxAotPackageSmoke/Program.cs'), 'Actual AOT program source differs')
        project = files[prefix + 'build/Consumer.csproj'].decode()
        for element in ['<PublishAot>true</PublishAot>', '<SelfContained>true</SelfContained>', '<PublishTrimmed>true</PublishTrimmed>', '<TrimMode>partial</TrimMode>', '<PublishSingleFile>true</PublishSingleFile>', '<NuGetAudit>true</NuGetAudit>', '<RuntimeIdentifier>linux-musl-x64</RuntimeIdentifier>', '<RuntimeFrameworkVersion>10.0.15</RuntimeFrameworkVersion>', '<UseRidGraph>true</UseRidGraph>', parent['packages'][1]['id']]:
            require(element in project, 'Actual AOT project settings differ: ' + element)
        graph = json.loads(git(repo, 'packaging/runtime/runtime-distro-rid-graph.json'))
        graph['runtimes']['linux-musl-x64']['#import'].insert(0, 'alpine.3.23-x64')
        graph['runtimes']['alpine.3.23-x64'] = {'#import': []}
        require(json.loads(files[prefix + 'build/runtime-distro-rid-graph.json']) == graph, 'Isolated AOT musl/Alpine projection differs')
        require(json.loads(files[prefix + 'build/global.json']) == dict(sdk=dict(version='10.0.110', rollForward='disable')), 'Pinned native Alpine SDK differs')
        targets = files[prefix + 'build/Directory.Build.targets'].decode()
        require(targets.count('<TargetingPackVersion Condition="\'%(KnownFrameworkReference.TargetFramework)\' == \'net10.0\'">10.0.13</TargetingPackVersion>') == 2 and '<ILCompilerPackVersion>10.0.15</ILCompilerPackVersion>' in targets and '<ILLinkPackVersion>10.0.15</ILLinkPackVersion>' in targets, 'Actual distro targeting/AOT toolchain overrides differ')
        config = files[prefix + 'build/NuGet.Config'].decode()
        require('<clear/>' in config and 'https://api.nuget.org/v3/index.json' in config and '<packageSource key="local"><package pattern="JYPPX.*"/></packageSource>' in config, 'Actual original package source mapping differs')
        assets = json.loads(files[prefix + 'build/project.assets.json'])
        for name in ['Microsoft.DotNet.ILCompiler', 'runtime.linux-musl-x64.Microsoft.DotNet.ILCompiler', 'Microsoft.NET.ILLink.Tasks']:
            require(name + '/10.0.15' in assets['libraries'], 'Actually restored AOT compiler/ILLink differs')
        require(len(assets['libraries']) == 5, 'Unexpected extra AOT restore dependency')
        for package in parent['packages']:
            matches = [r for r in build['restoredPackages'] if Path(r['path']).name == Path(package['path']).name.lower()]
            require(len(matches) == 1 and matches[0]['sha256'] == package['sha256'] and matches[0]['bytes'] == package['bytes'], 'Actually restored original package differs')
        for name in ['restore.stdout.log', 'restore.stderr.log', 'publish.stdout.log', 'publish.stderr.log']:
            require(not re.search(rb'\bwarning\s+(?:IL|NU|CS|NETSDK)\d+\s*:', files[prefix + 'build/' + name], re.I), 'Unreviewed native AOT publish diagnostic')
        for phase in ['before', 'after']:
            container, = json.loads(files['audit/' + profile + '-container-' + phase + '.json'])
            require(container['Config']['Image'] == IMAGE and container['Image'] == image['Id'] and container['State']['Running'] and not container['State']['OOMKilled'] and not container['HostConfig']['Privileged'] and set(container['NetworkSettings']['Networks']) == {'none'}, 'Actual disconnected native AOT consumer identity differs')
            mounts = {m['Destination']: m for m in container['Mounts']}
            require(set(mounts) == {'/kit', '/results', '/apk-cache'} and not mounts['/kit']['RW'] and not mounts['/apk-cache']['RW'] and mounts['/results']['RW'], 'Actual AOT readonly input mount boundary differs')
        result = json.loads(files[prefix + 'execution/consumer.json'])
        env = result['environment']
        require(result['status'] == 'verified-local-alpine-security-aot-execution' and result['exitCode'] == 0 and result['profile'] == profile and env['architecture'] == 'x86_64' and 'ID=alpine' in env['osRelease'] and '3.23.' in env['osRelease'] and not any(env['forbiddenTools'].values()) and env['producerPathsAbsent'] and env['loaderOverridesAbsent'], 'Actual native AOT SDK/compiler/producer isolation differs')
        inventory = files['audit/' + profile + '-consumer-apk-inventory.stdout.log'].decode()
        require('python3-3.12.16-r0' in inventory and not re.search(r'^(?:dotnet|gcc|g\+\+|clang|build-base|cmake|ninja)\S*-\d', inventory, re.M), 'Actual consumer APK compiler/SDK boundary differs')
        stdout = files[prefix + 'execution/execute.stdout.log'].decode()
        fields, loaded = {}, []
        for line in stdout.splitlines():
            if '=' in line:
                key, value = line.split('=', 1)
                if key == 'nativeLoaded':
                    loaded.append(value)
                else:
                    require(key not in fields, 'Duplicate raw AOT result field')
                    fields[key] = value
        require(stdout.splitlines()[-1] == 'HOSTED_LINUX_AOT_SMOKE_OK' and fields == result['results'] and loaded == result['loadedNativeFiles'], 'Raw native AOT execution result differs')
        expected = dict(profile=profile, architecture='X64', openCvVersion='5.1.0', managedPackageVersion='5.1.0', nativeAbi='1', runtimeVersion='10.0.15', dynamicCodeSupported='false', dynamicCodeCompiled='false', externalClrLoaded='false', pngPixelsExact='true', pngBytes='71', videoFrames='3', videoEof='true', videoBackend='CV_MJPEG', dnn='OpenCV-CPU-identity-values-exact' if profile == 'full' else 'entrypoint-absent', dnnInferenceCount='2' if profile == 'full' else '0')
        require(all(fields.get(k) == v for k, v in expected.items()) and int(fields['videoMaxError']) <= 5, 'Actual native AOT PNG/MJPG/ONNX numerical results differ')
        require(len(set(loaded)) == (18 if profile == 'full' else 7) and all(Path(n).parent.as_posix() == '/consumer/application' for n in loaded), 'Actual native AOT loaded module closure differs')
        require(result['publishedFiles'] == build['publishedFiles'] and row(files[prefix + 'execution/three-frames.avi'], 'three-frames.avi') == result['video'] and result['video']['sha256'] == fields['videoSha256'], 'Executed native AOT application/video bytes differ')
        stderr = files[prefix + 'execution/execute.stderr.log']
        warning = rb'\[ WARN:0@[0-9.]+\] global net_impl_backend.cpp:388 setPreferableTarget Targets are not supported by the new graph engine for now\n'
        require(not stderr if profile == 'mini' else re.fullmatch(warning, stderr) is not None, 'Unexpected native AOT execution diagnostic')
        if artifacts:
            root = repo / record['artifactRoot']
            for entry in build['publishedFiles']:
                require(row((root / (profile + '-build/publish') / entry['path']).read_bytes(), entry['path']) == entry, 'Retained AOT publish bytes differ')
            for package in parent['packages']:
                require(row((root / (profile + '-kit') / package['path']).read_bytes(), package['path']) == {k: package[k] for k in ['path', 'bytes', 'sha256']}, 'Retained original AOT feed archive differs')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, required=True)
    parser.add_argument('--require-artifacts', action='store_true')
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    parents = [json.loads((repo / n).read_bytes()) for n in PARENTS]
    full_guard = runpy.run_path(str(repo / 'scripts/Test-Alpine51SecurityEvidence.py'))
    mini_guard = runpy.run_path(str(repo / 'scripts/Test-Alpine51MiniSecurityEvidence.py'))
    helper = full_guard['helper'](repo)
    parent_files = []
    for parent in parents:
        raw = (repo / parent['archive']['path']).read_bytes()
        require(row(raw, parent['archive']['path']) == parent['archive'], 'Original parent security archive differs')
        parent_files.append(unpack(raw))
    full_guard['validate'](parents[0], parent_files[0], repo, helper)
    mini_guard['validate'](parents[1], parent_files[1], repo, parents[0], parent_files[0], helper)
    record = json.loads((repo / (PREFIX + '-evidence.json')).read_bytes())
    raw = (repo / (PREFIX + '/evidence.zip')).read_bytes()
    require(row(raw, PREFIX + '/evidence.zip') == record['archive'], 'Native AOT evidence archive differs')
    files = unpack(raw)
    validate(record, files, repo, parents, helper, args.require_artifacts)
    rejected = 0
    def reject(r, f, label):
        nonlocal rejected
        try:
            validate(r, f, repo, parents, helper)
        except (ValueError, KeyError, AssertionError):
            rejected += 1
        else:
            raise ValueError('Accepted invalid native AOT evidence: ' + label)
    for field, value in [('sourceCommit', '0' * 40), ('rid', 'linux-x64'), ('packageRid', 'linux-musl-x64'), ('status', 'release-ready')]:
        changed = copy.deepcopy(record)
        changed[field] = value
        reject(changed, files, field)
    for field in LIMITS:
        changed = copy.deepcopy(record)
        changed['limits'][field] = True
        reject(changed, files, field)
    for field in COVERAGE:
        changed = copy.deepcopy(record)
        changed['coverage'][field] = True if field == 'independentPngDecode' else changed['coverage'][field] + 1
        reject(changed, files, field)
    for path, transform in [
        ('full/build/Program.cs', lambda b: b.replace(b'10.0.15', b'10.0.13')),
        ('mini/build/Consumer.csproj', lambda b: b.replace(b'<PublishAot>true', b'<PublishAot>false')),
        ('full/build/runtime-distro-rid-graph.json', lambda b: b.replace(b'alpine.3.23-x64', b'alpine.3.20-x64')),
        ('mini/build/HostedLinuxAotConsumer', lambda b: b[:18] + b'\xb7\x00' + b[20:]),
        ('full/build/restore.stderr.log', lambda b: b + b'warning NU1903: invalid\n'),
        ('mini/execution/execute.stderr.log', lambda b: b + b'unreviewed diagnostic\n'),
        ('full/execution/execute.stdout.log', lambda b: b.replace(b'dynamicCodeSupported=false', b'dynamicCodeSupported=true')),
        ('mini/execution/execute.stdout.log', lambda b: b.replace(b'dnnInferenceCount=0', b'dnnInferenceCount=2')),
        ('full/execution/three-frames.avi', lambda b: b + b'tampered'),
        ('audit/full-container-after.json', lambda b: b.replace(b'"Privileged": false', b'"Privileged": true')),
        ('mini/build/project.assets.json', lambda b: b.replace(b'Microsoft.NET.ILLink.Tasks/10.0.15', b'Microsoft.NET.ILLink.Tasks/10.0.13')),
        ('full/build/Directory.Build.targets', lambda b: b.replace(b'<ILCompilerPackVersion>10.0.15', b'<ILCompilerPackVersion>10.0.13')),
        ('audit/mini-consumer-apk-inventory.stdout.log', lambda b: b + b'clang-21.1.2-r0\n'),
    ]:
        changed_files = dict(files)
        changed_files[path] = transform(files[path])
        require(changed_files[path] != files[path], 'Negative native AOT fixture did not change bytes: ' + path)
        changed = copy.deepcopy(record)
        changed['files'] = [row(raw, n) for n, raw in sorted(changed_files.items())]
        reject(changed, changed_files, path)
    print(f'LOCAL_ALPINE_SECURITY_AOT_EVIDENCE_OK publishes=2 executions=2 native_entries=71 rejected={rejected}')


if __name__ == '__main__':
    main()
