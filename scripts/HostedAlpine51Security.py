"""Build official Alpine security packages and consume their exact same-run bytes."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import runpy
import shutil
import shlex
import subprocess
import xml.etree.ElementTree as ET
import zipfile
import Linux51Security as s

IMAGE = 'alpine:3.23@sha256:fd791d74b68913cbb027c6546007b3f0d3bc45125f797758156952bc2d6daf40'
RID = 'alpine.3.23-x64'
WORKFLOW = '.github/workflows/alpine-51-security-rebuild.yml'
MODULES = ['core', 'imgproc', 'imgcodecs', 'videoio', 'geometry', 'flann']
LIMITS = dict.fromkeys(['publicationAllowed', 'activeIdentityPromoted', 'allRidsRemediated', 'completeThirdPartyReview', 'finalReleaseSbomApproved', 'aotValidated', 'genericMuslValidated'], False)


def invoke(command, prefix=None, cwd=None, timeout=600):
    command = [str(v) for v in command]
    try:
        result = subprocess.run(command, cwd=cwd, capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        if prefix:
            Path(str(prefix) + '.stdout.log').write_bytes(error.stdout or b'')
            Path(str(prefix) + '.stderr.log').write_bytes(error.stderr or b'')
        raise
    if prefix:
        prefix.parent.mkdir(parents=True, exist_ok=True)
        Path(str(prefix) + '.stdout.log').write_bytes(result.stdout)
        Path(str(prefix) + '.stderr.log').write_bytes(result.stderr)
    s.require(result.returncode == 0, 'Tool failed: ' + str(command) + '\n' + (result.stdout + result.stderr).decode(errors='replace')[-4000:])
    return result.stdout


def sources(repo):
    names = [WORKFLOW, 'Directory.Build.props', 'scripts/HostedAlpine51Security.py', 'scripts/Collect-HostedAlpine51SecurityBuild.py',
             'scripts/Test-HostedAlpine51SecurityWorkflow.py', 'scripts/Test-HostedAlpine51SecurityWorkflow.ps1',
             'scripts/Initialize-HostedAlpine51SecurityConsumer.sh', 'scripts/Invoke-LifecycleRefreshContainerProducer.sh',
             'scripts/Invoke-Alpine51SecurityConsumer.py', 'scripts/Invoke-Alpine51MiniSecurityConsumer.py', 'scripts/Linux51Security.py',
             'scripts/Build-OpenCV.ps1', 'scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Apply-Protobuf51SecurityPatch.ps1',
             'scripts/Invoke-ProtobufMessageSetProbe.py', 'scripts/New-RuntimeInputArtifact.ps1', 'scripts/Pack-Managed.ps1',
             'scripts/Pack-Runtime.ps1', 'scripts/Stage-Runtime.ps1', 'scripts/PackageVersion.ps1',
             'packaging/runtime/runtime-lifecycle-refresh-matrix.json', 'packaging/runtime/runtime-distro-rid-graph.json',
             'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch',
             'tools/ProtobufMessageSetProbe/Program.cpp', 'tools/LinuxPackageModuleSmoke/Program.cs', 'tools/LinuxPackageModuleSmoke/consumer.csproj.in',
             'tests/OpenCvSharp.Tests/Dnn/Fixtures/identity-opset13.onnx.base64']
    names += invoke(['git', '-C', repo, 'ls-files', 'src/OpenCvSharp.Native']).decode().splitlines()
    return [s.row((repo / n).read_bytes().replace(b'\r\n', b'\n'), n) for n in sorted(set(names))]


def hosted_identity(repo):
    s.require(platform.system() == 'Linux' and platform.machine() == 'x86_64' and os.environ.get('GITHUB_ACTIONS') == 'true'
              and os.environ.get('RUNNER_OS') == 'Linux' and os.environ.get('RUNNER_ARCH') == 'X64', 'Native hosted Linux x64 required')
    head = invoke(['git', '-C', repo, 'rev-parse', 'HEAD']).decode().strip()
    s.require(head == os.environ.get('GITHUB_SHA') and not invoke(['git', '-C', repo, 'status', '--porcelain']).strip(), 'Clean exact hosted checkout required')
    s.require(os.environ.get('GITHUB_RUN_ID', '').isdigit(), 'Hosted run identity required')
    return dict(sourceCommit=head, runId=os.environ['GITHUB_RUN_ID'], runner='Linux', runnerArch='X64', image=IMAGE)


def image_identity(output):
    invoke(['docker', 'pull', '--platform', 'linux/amd64', IMAGE], output / 'pull')
    image, = json.loads(invoke(['docker', 'image', 'inspect', IMAGE]))
    s.require(image['Architecture'] == 'amd64' and image['Os'] == 'linux' and 'alpine@' + IMAGE.split('@')[1] in image['RepoDigests'], 'Pinned Alpine image identity differs')
    s.save(output / 'image.json', image)
    return image


def inspect(name, target):
    target.write_bytes(invoke(['docker', 'inspect', name]))


def mini(repo, output):
    s.require(not output.exists(), 'Fresh Mini output required')
    output.mkdir()
    install = repo.parent / ('artifacts/opencv-install/opencv-5.1.0-' + RID)
    full = repo / ('artifacts/lifecycle-refresh-runtime-inputs/' + RID + '-full')
    build = output / 'wrapper'
    configure = ['cmake', '-S', repo / 'src/OpenCvSharp.Native', '-B', build, '-G', 'Ninja', '-DCMAKE_BUILD_TYPE=Release', '-DOPENCV_VERSION=5.1.0',
                 '-DOPENCV_CSHARP_OPENCV_DIR=' + str(install / 'lib/cmake/opencv5'), '-DOPENCV_CSHARP_OPENCV_BUILD_LIST=' + ','.join(MODULES), '-DOPENCV_CSHARP_RUNTIME_PROFILE=mini']
    invoke(configure, output / 'configure')
    invoke(['cmake', '--build', build, '--parallel', '4'], output / 'compile', timeout=1200)
    result = invoke(['ctest', '--test-dir', build, '-C', 'Release', '--output-on-failure'], output / 'ctest')
    s.require(b'100% tests passed, 0 tests failed out of 3' in result, 'Three Mini CTests required')
    runtime = output / 'runtime'
    runtime.mkdir()
    for module in MODULES:
        for suffix in ['so', 'so.501', 'so.5.1.0']:
            name = 'libopencv_' + module + '.' + suffix
            raw = (full / 'opencv-runtime' / name).read_bytes()
            s.require(raw == (install / 'lib' / name).read_bytes(), 'Exact shared Full installation required')
            (runtime / name).write_bytes(raw)
    shutil.copy2(build / 'libJYPPX.OpenCV.Native.so', runtime)
    for path in sorted(runtime.iterdir()):
        dynamic = invoke(['readelf', '-dW', path], output / ('dynamic-' + path.name))
        versions = invoke(['readelf', '--version-info', '-W', path], output / ('versions-' + path.name))
        s.require(b'$ORIGIN' in dynamic and not any(n in dynamic + versions for n in [b'GLIBC_', b'/workspace', b'libopencv_dnn', b'libprotobuf', b'libc.so.6']), 'Mini native closure differs')
    invoke(['ldd', runtime / 'libJYPPX.OpenCV.Native.so'], output / 'ldd')
    exports = invoke(['nm', '-D', '--defined-only', runtime / 'libJYPPX.OpenCV.Native.so'], output / 'exports')
    expected = re.findall(rb'^(jyppx_[A-Za-z0-9_]+)\|', (repo / 'src/OpenCvSharp.Native/generated/native_abi_mini_manifest.txt').read_bytes(), re.M)
    s.require(len(expected) == 527 and sorted(expected) == sorted(re.findall(rb'\b(jyppx_[A-Za-z0-9_]+)$', exports, re.M)), 'Exact Mini export set required')
    rules = (build / 'CMakeFiles/rules.ninja').read_bytes()
    names = re.findall(rb'^rule (CXX_COMPILER__[^\s]+)$', rules, re.M)
    database = json.loads(invoke(['ninja', '-t', 'compdb', *[n.decode() for n in names]], output / 'compile-commands', build))
    s.require(len([c for c in database if 'JYPPX.OpenCV.Native.dir/' in c['command']]) == 9, 'Nine Mini compilation units required')
    s.save(output / 'build.json', dict(sourceCommit=invoke(['git', '-C', repo, 'rev-parse', 'HEAD']).decode().strip(), runId=os.environ['GITHUB_RUN_ID'],
           upstreamBuildProfile='full', separateMinimalUpstreamBuild=False, nativeCtests=3, nativeAbiExports=527, wrapperSources=9,
           nativeFiles=[s.file_row(p, runtime) for p in sorted(runtime.iterdir())], configureArguments=[str(a) for a in configure]))


def validate_compile_graph(build, files):
    objects = s.archive_objects(files['library/liblibprotobuf.a'])
    s.require(len(objects) == 42 and {n.removeprefix('objects/'): b for n, b in files.items() if n.startswith('objects/')} == objects, 'Actual Protobuf archive members differ')
    for name, digest in s.FIXED.items():
        s.require(s.sha(files['fixed/' + name].replace(b'\r\n', b'\n')) == digest, 'Actual remediated source differs')
    parser = runpy.run_path(str(Path(__file__).with_name('Collect-HostedAlpine51SecurityBuild.py')))['ninja_dependencies']
    dependencies = parser(files['tracking/ninja.deps'])
    commands = json.loads(files['tracking/compile_commands.json'])
    s.require(len(build['fixedSourceCompiles']) == 3, 'Three actual fixed-source compilations required')
    for source, header in [('wire_format.cc', None), ('extension_set.cc', 'extension_set_inl.h'), ('wire_format_lite.cc', 'wire_format_lite.h')]:
        rows = [r for r in build['fixedSourceCompiles'] if Path(r['source']).name == source]
        entries = [c for c in commands if Path(c['file']).name == source and '/protobuf/' in c['file']]
        s.require(len(rows) == len(entries) == 1, 'Unique actual fixed-source compilation required')
        row, entry = rows[0], entries[0]
        tokens = shlex.split(entry['command'])
        obj = tokens[tokens.index('-o') + 1]
        deps = dependencies[obj]
        s.require(row['source'] == entry['file'] and row['command'] == entry['command'] and row['object'] == Path(obj).name and row['fixedHeader'] == header
                  and objects[row['object']] == files['objects/' + row['object']] and entry['file'] in deps
                  and (header is None or any(Path(d).name == header for d in deps)), 'Actual fixed source/header/object graph differs')
        s.require(files['tracking/' + source + '.deps.log'] == ('\n'.join(deps) + '\n').encode(), 'Retained raw compilation dependencies differ')
    link = files['tracking/dnn.commands.log'].decode()
    lines = [line for line in link.splitlines() if re.search(r'\s-o\s+lib/libopencv_dnn\.so\.5\.1\.0\b', line)]
    s.require(len(lines) == 1 and any(t.startswith('3rdparty/') and t.endswith('/liblibprotobuf.a') for t in shlex.split(lines[0])), 'Actual DNN link must bind the measured Protobuf archive')
    before, after = s.elf_sections(files['dnn/built.so']), s.elf_sections(files['dnn/installed.so'])
    s.require(all(before[k] == after[k] for k in ['.text', '.rodata', '.data', '.eh_frame']), 'Built/installed DNN code differs')
    s.require(b'100% tests passed, 0 tests failed out of 3' in files['ctest.log'], 'Three actual Full CTests required')
    refs = json.loads(files['source/upstream-refs.json'])
    s.require(refs['opencv']['commit'] == 'e4f78fbcf1a773fbed69e14500e8b734963eb585' and refs['opencv_contrib']['commit'] == 'b67a855188a3d683813731010f6d39ac614733a4', 'Official 5.1.0 upstream commits differ')


def validate_managed_libraries(paths):
    frameworks = ['net46', 'net461', 'net462', 'net47', 'net471', 'net472', 'net48', 'net481',
                  'netcoreapp3.1', 'net5.0', 'net6.0', 'net7.0', 'net8.0', 'net9.0', 'net10.0']
    actual = sorted(n for n in paths if n.startswith('lib/') and n.endswith('.dll'))
    s.require(actual == sorted('lib/' + tfm + '/JYPPX.OpenCV.CSharp.API.dll' for tfm in frameworks),
              'Exact fifteen-framework managed assembly inventory required')


def validate_producer(root, repo, context):
    record = s.read(root / 'producer.json')
    s.require(record['schemaVersion'] == 1 and record['status'] == 'verified-hosted-alpine-security-preview' and record['sourceCommit'] == context['sourceCommit']
              and record['runId'] == context['runId'] and record['rid'] == RID and record['openCvVersion'] == record['packageVersion'] == '5.1.0', 'Same-run Alpine producer identity differs')
    s.require(record['limits'] == LIMITS and record['sourceInputs'] == sources(repo) and record['nativeCtests'] == 6 and record['producerProbeCases'] == 18
              and record['upstreamBuildProfile'] == 'full' and record['separateMinimalUpstreamBuild'] is False, 'Measured hosted Alpine producer scope differs')
    s.require(len(record['profiles']) == 2 and {p['profile'] for p in record['profiles']} == {'full', 'mini'}, 'Both native profiles required')
    build = s.read(root / 'full-build/build.json')
    s.require(build['sourceCommit'] == context['sourceCommit'] and build['runId'] == context['runId'] and build['status'] == 'verified-hosted-alpine-full-security-build'
              and build['nativeCtests'] == 3 and build['producerProbeCases'] == 18, 'Actual Full build identity differs')
    raw = (root / 'full-build/build-inputs.zip').read_bytes()
    s.require(s.row(raw, 'build-inputs.zip') == build['archive'], 'Actual Full build archive differs')
    files = s.unzip(raw)
    s.require(build['files'] == [s.row(b, n) for n, b in sorted(files.items())], 'Full build input inventory differs')
    s.fixed_probe(json.loads(files['probe/probe.stdout.json']))
    validate_compile_graph(build, files)
    s.require(next(p for p in record['profiles'] if p['profile'] == 'full')['nativeFiles'] == sorted(build['nativeFiles'], key=lambda r: r['path']), 'Packaged Full bytes differ from the native collector')
    mini_build = s.read(root / 'mini-build/build.json')
    s.require(mini_build['sourceCommit'] == context['sourceCommit'] and mini_build['runId'] == context['runId'] and mini_build['nativeCtests'] == 3 and mini_build['nativeAbiExports'] == 527
              and mini_build['upstreamBuildProfile'] == 'full' and mini_build['separateMinimalUpstreamBuild'] is False
              and mini_build['nativeFiles'] == next(p for p in record['profiles'] if p['profile'] == 'mini')['nativeFiles'], 'Actual shared-upstream Mini build differs')
    s.require(len(record['packages']) == 3 and {p['profile'] for p in record['packages']} == {'full', 'mini', 'managed'}, 'Three same-run packages required')
    for package in record['packages']:
        data = (root / package['path']).read_bytes()
        s.require(s.row(data, package['path']) == {k: package[k] for k in ['path', 'bytes', 'sha256']}, 'Original hosted package bytes differ')
        payload = s.unzip(data)
        nuspec = ET.fromstring(next(b for n, b in payload.items() if n.endswith('.nuspec')))
        metadata = next(e for e in nuspec if e.tag.rsplit('}', 1)[-1] == 'metadata')
        fields = {e.tag.rsplit('}', 1)[-1]: e for e in metadata}
        identity = 'JYPPX.OpenCV.CSharp.API' if package['profile'] == 'managed' else 'JYPPX.OpenCV.runtime.' + RID + ('.mini' if package['profile'] == 'mini' else '')
        s.require(fields['id'].text == identity and fields['version'].text == '5.1.0' and fields['repository'].get('commit') == context['sourceCommit'], 'Package source/version identity differs')
        if package['profile'] == 'managed':
            validate_managed_libraries(payload)
        else:
            native = {Path(n).name: b for n, b in payload.items() if n.startswith('runtimes/' + RID + '/native/')}
            rows = [s.row(b, n) for n, b in sorted(native.items())]
            profile = next(p for p in record['profiles'] if p['profile'] == package['profile'])
            s.require(len(native) == (52 if package['profile'] == 'full' else 19) and rows == profile['nativeFiles'], 'Packaged native closure differs')
            for data in native.values():
                s.require(s.elf(data) == 3 and b'GLIBC_' not in s.elf_sections(data)['.dynstr'], 'Expected native x86_64 musl library')
    return record, files


def host_produce(repo, output):
    context = hosted_identity(repo)
    s.require(not output.exists(), 'Fresh hosted producer output required')
    output.mkdir()
    retained = output / 'retained'
    retained.mkdir()
    image = image_identity(retained)
    context['imageId'] = image['Id']
    s.save(retained / 'context.json', context)
    workspace = output / 'workspace'
    workspace.mkdir()
    name = 'alpine-security-producer-' + context['runId']
    matrix = s.read(repo / 'packaging/runtime/runtime-lifecycle-refresh-matrix.json')
    full = next(p for p in matrix['profiles'] if p['name'] == 'full')
    env = dict(LIFECYCLE_REFRESH_RID=RID, LIFECYCLE_REFRESH_PROFILE='full', LIFECYCLE_REFRESH_OPENCV_VERSION='5.1.0',
               LIFECYCLE_REFRESH_CONTAINER_IMAGE=IMAGE, LIFECYCLE_REFRESH_CONTAINER_IMAGE_ID=image['Id'], LIFECYCLE_REFRESH_CONTAINER_IMAGE_DIGEST='alpine@' + IMAGE.split('@')[1],
               LIFECYCLE_REFRESH_ALPINE_REPOSITORY_BASE='https://dl-cdn.alpinelinux.org/alpine', LIFECYCLE_REFRESH_BUILD_LIST=full['buildList'],
               LIFECYCLE_REFRESH_HOST_DOTNET_VERSION='10.0.401', LIFECYCLE_REFRESH_HOSTED_RUNNER=os.environ['RUNNER_NAME'],
               LIFECYCLE_REFRESH_RUNNER_IMAGE=os.environ['ImageOS'], LIFECYCLE_REFRESH_RUNNER_IMAGE_VERSION=os.environ['ImageVersion'],
               CMAKE_BUILD_PARALLEL_LEVEL='4', GITHUB_ACTIONS='true', GITHUB_SHA=context['sourceCommit'], GITHUB_RUN_ID=context['runId'])
    command = ['docker', 'run', '-d', '--name', name, '--mount', 'type=bind,source=' + str(workspace) + ',target=/workspace',
               '--mount', 'type=bind,source=' + str(repo) + ',target=/workspace/OpenCV-CSharp-API', '-w', '/workspace/OpenCV-CSharp-API']
    for key, value in env.items():
        command += ['-e', key + '=' + value]
    invoke(command + [IMAGE, 'tail', '-f', '/dev/null'], retained / 'create')
    inspect(name, retained / 'container-before.json')
    invoke(['docker', 'exec', name, 'sh', '-ec', 'apk add --no-cache python3; git_trust=/workspace/OpenCV-CSharp-API; apk add --no-cache git; git config --global --add safe.directory "$git_trust"'], retained / 'bootstrap')
    invoke(['docker', 'exec', name, 'sh', 'scripts/Invoke-LifecycleRefreshContainerProducer.sh'], retained / 'native', timeout=6000)
    invoke(['docker', 'exec', name, 'python3', 'scripts/Collect-HostedAlpine51SecurityBuild.py', '--repository', '/workspace/OpenCV-CSharp-API', '--output', '/workspace/alpine-security-build'], retained / 'collect', timeout=600)
    invoke(['docker', 'exec', name, 'python3', 'scripts/HostedAlpine51Security.py', 'mini', '--repository', '/workspace/OpenCV-CSharp-API', '--output', '/workspace/mini-build'], retained / 'mini', timeout=1500)
    inspect(name, retained / 'container-after.json')
    shutil.copytree(workspace / 'alpine-security-build', retained / 'full-build')
    shutil.copytree(workspace / 'mini-build', retained / 'mini-build', ignore=shutil.ignore_patterns('wrapper', 'runtime'))
    native_input = repo / ('artifacts/lifecycle-refresh-runtime-inputs/' + RID + '-full')
    shutil.copy2(native_input / 'runtime-input.provenance.json', retained / 'runtime-input.provenance.json')
    invoke(['pwsh', '-NoProfile', '-File', repo / 'scripts/Pack-Managed.ps1', '-OpenCvVersion', '5.1.0', '-PackageVersion', '5.1.0.0', '-OutputDir', retained / 'packages', '-BuildOutputRoot', output / 'managed-build'], retained / 'managed-pack', cwd=repo)
    profiles = []
    for profile in ['full', 'mini']:
        runtime = native_input / 'opencv-runtime' if profile == 'full' else workspace / 'mini-build/runtime'
        wrapper = native_input / 'native-wrapper' if profile == 'full' else runtime
        invoke(['pwsh', '-NoProfile', '-File', repo / 'scripts/Pack-Runtime.ps1', '-Rid', RID, '-RuntimeProfile', profile, '-OpenCvVersion', '5.1.0', '-PackageVersion', '5.1.0.0',
                '-RuntimePackageMatrix', repo / 'packaging/runtime/runtime-lifecycle-refresh-matrix.json', '-StageRuntime', '-OpenCvNativeRuntimeDir', wrapper, '-OpenCvRuntimeDir', runtime,
                '-OpenCvSourceDir', native_input / 'opencv-source', '-OutputDir', retained / 'packages', '-StageOutputRoot', output / ('stage-' + profile)], retained / (profile + '-pack'), cwd=repo)
        native = {p.name: p.read_bytes() for d in set([runtime, wrapper]) for p in d.iterdir() if p.is_file() and '.so' in p.name}
        profiles.append(dict(profile=profile, nativeCtests=3, nativeAbiExports=2669 if profile == 'full' else 527, nativeFiles=[s.row(b, n) for n, b in sorted(native.items())]))
    packages = [dict(s.file_row(p, retained), profile='managed' if p.name.startswith('JYPPX.OpenCV.CSharp.API.') else 'mini' if '.mini.' in p.name else 'full') for p in sorted((retained / 'packages').glob('*.nupkg'))]
    s.save(retained / 'producer.json', dict(schemaVersion=1, status='verified-hosted-alpine-security-preview', **context, rid=RID, openCvVersion='5.1.0', packageVersion='5.1.0', nativeCtests=6, producerProbeCases=18,
           upstreamBuildProfile='full', separateMinimalUpstreamBuild=False, sourceInputs=sources(repo), limits=LIMITS, profiles=profiles, packages=packages))
    validate_producer(retained, repo, context)
    print('HOSTED_ALPINE_SECURITY_PRODUCER_OK ctests=6 producer_cases=18 packages=3', flush=True)


def host_consume(repo, input_root, output):
    context = hosted_identity(repo)
    producer, files = validate_producer(input_root, repo, context)
    s.require(not output.exists(), 'Fresh hosted consumer output required')
    output.mkdir()
    image = image_identity(output)
    context['imageId'] = image['Id']
    s.save(output / 'context.json', context)
    kit = output / 'kit'
    kit.mkdir()
    source_names = ['scripts/HostedAlpine51Security.py', 'scripts/Linux51Security.py', 'scripts/Invoke-Alpine51SecurityConsumer.py', 'scripts/Invoke-Alpine51MiniSecurityConsumer.py',
                    'tools/LinuxPackageModuleSmoke/Program.cs', 'tools/LinuxPackageModuleSmoke/consumer.csproj.in', 'packaging/runtime/runtime-distro-rid-graph.json',
                    'tests/OpenCvSharp.Tests/Dnn/Fixtures/identity-opset13.onnx.base64']
    for name in source_names:
        target = kit / 'source' / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(repo / name, target)
    shutil.copy2(input_root / 'producer.json', kit / 'producer.json')
    for profile in ['full', 'mini']:
        feed = kit / profile
        (feed / 'packages').mkdir(parents=True)
        for package in producer['packages']:
            if package['profile'] in [profile, 'managed']:
                shutil.copy2(input_root / package['path'], feed / 'packages')
        if profile == 'full':
            for name in ['probe', 'probe.stdout.json']:
                (feed / name).write_bytes(files['probe/' + name])
    s.save(kit / 'manifest.json', [s.file_row(p, kit) for p in sorted(kit.rglob('*')) if p.is_file()])
    work = output / 'execution'
    work.mkdir()
    name = 'alpine-security-consumer-' + context['runId']
    invoke(['docker', 'run', '-d', '--name', name, '--mount', 'type=bind,source=' + str(kit) + ',target=/kit,readonly', '--mount', 'type=bind,source=' + str(work) + ',target=/work',
            IMAGE, 'tail', '-f', '/dev/null'], output / 'create')
    inspect(name, output / 'container-before.json')
    init = repo / 'scripts/Initialize-HostedAlpine51SecurityConsumer.sh'
    invoke(['docker', 'cp', init, name + ':/tmp/initialize-consumer.sh'], output / 'copy-initializer')
    invoke(['docker', 'exec', name, 'sh', '/tmp/initialize-consumer.sh'], output / 'consumer', timeout=1800)
    invoke(['docker', 'network', 'disconnect', 'bridge', name], output / 'disconnect')
    inspect(name, output / 'container-disconnected.json')
    invoke(['docker', 'exec', name, 'python3', '/kit/source/scripts/HostedAlpine51Security.py', 'replay', '--output', '/work'], output / 'replay', timeout=180)
    inspect(name, output / 'container-after.json')
    invoke(['docker', 'exec', name, 'python3', '-c', "from pathlib import Path; import shutil; root=Path('/work').resolve(); paths=list(root.glob('*/net*/cache')); assert all(root in p.resolve().parents and p.name == 'cache' for p in paths); [shutil.rmtree(p) for p in paths]"], output / 'prune-redundant-cache')
    s.save(output / 'consumer.json', dict(schemaVersion=1, status='verified-hosted-alpine-security-consumers', **context, rid=RID, packageConsumers=4, disconnectedExecutions=4,
           freshProbeCases=18, disconnectedProbeCases=18, limits=LIMITS, producer=s.file_row(input_root / 'producer.json', input_root), kit=s.file_row(kit / 'manifest.json', kit)))
    print('HOSTED_ALPINE_SECURITY_CONSUMERS_OK consumers=4 disconnected=4 fresh_cases=18 disconnected_cases=18', flush=True)


def consume(output):
    s.require('ID=alpine' in Path('/etc/os-release').read_text() and platform.machine() == 'x86_64', 'Native Alpine consumer required')
    for profile, script in [('full', 'Invoke-Alpine51SecurityConsumer.py'), ('mini', 'Invoke-Alpine51MiniSecurityConsumer.py')]:
        invoke(['python3', '/kit/source/scripts/' + script, '--repository', '/kit/source', '--input', '/kit/' + profile, '--output', output / profile], output / (profile + '-consumer'))
        for run in (output / profile).glob('net*'):
            for path in (run / 'cache').rglob('*.nupkg'):
                if path.name.startswith('jyppx.'):
                    destination = run / 'restored-packages' / path.relative_to(run / 'cache')
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(path, destination)
            for phase in ['restore', 'publish']:
                raw = b''.join((run / (phase + suffix)).read_bytes() for suffix in ['.stdout.log', '.stderr.log'])
                s.require(not re.search(rb'\bwarning\s+(?:IL|NU|CS|NETSDK)\d+\s*:', raw, re.I), 'Unreviewed restore/publish warning')
    (output / 'apk-inventory.log').write_bytes(invoke(['apk', 'info', '-v']))


def replay(output):
    import resource
    s.require(not any(shutil.which(t) for t in ['gcc', 'g++', 'cc', 'c++', 'clang', 'clang++', 'cmake', 'ninja']), 'No native compiler permitted')
    rows = []
    for profile in ['full', 'mini']:
        for tfm in ['net8.0', 'net10.0']:
            run = output / profile / tfm
            result = json.loads(invoke(['dotnet', run / 'published/Consumer.dll', profile, run / 'results-disconnected'], run / 'disconnected'))
            original = s.read(run / 'consumer.json')
            s.require(result == original, 'Disconnected exact-binary consumer result differs')
            rows.append(dict(profile=profile, tfm=tfm, consumer=s.file_row(run / 'disconnected.stdout.log', output)))
    def bounded():
        resource.setrlimit(resource.RLIMIT_AS, (512 * 1024**2, 512 * 1024**2))
        resource.setrlimit(resource.RLIMIT_CPU, (10, 10))
    probe = output / 'full/probe'
    result = subprocess.run([str(probe)], capture_output=True, timeout=15, preexec_fn=bounded)
    (output / 'disconnected-probe.stdout.log').write_bytes(result.stdout)
    (output / 'disconnected-probe.stderr.log').write_bytes(result.stderr)
    s.require(result.returncode == 0 and not result.stderr and json.loads(result.stdout) == s.read(output / 'full/probe-execute.stdout.log'), 'Disconnected original probe differs')
    s.fixed_probe(json.loads(result.stdout))
    s.save(output / 'disconnected.json', dict(packageExecutions=rows, probeCases=18))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=['host-produce', 'mini', 'host-consume', 'consume', 'replay'])
    parser.add_argument('--repository', type=Path)
    parser.add_argument('--input', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if args.mode == 'host-produce':
        host_produce(args.repository.resolve(), args.output.resolve())
    elif args.mode == 'mini':
        mini(args.repository.resolve(), args.output.resolve())
    elif args.mode == 'host-consume':
        host_consume(args.repository.resolve(), args.input.resolve(), args.output.resolve())
    elif args.mode == 'consume':
        consume(args.output.resolve())
    else:
        replay(args.output.resolve())
