"""Build official Fedora security packages and consume their exact same-run bytes."""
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

IMAGE = 'fedora:44@sha256:43b29f65a41eb9c35e1cd5323e3bdf3b655c2357a9f4f1ff2f9c2798e5045d80'
RID = 'fedora.44-x64'
WORKFLOW = '.github/workflows/fedora-51-security-rebuild.yml'
MODULES = ['core', 'imgproc', 'imgcodecs', 'videoio', 'geometry', 'flann']
LIMITS = dict.fromkeys(['publicationAllowed', 'activeIdentityPromoted', 'allRidsRemediated', 'completeThirdPartyReview', 'finalReleaseSbomApproved', 'aotValidated', 'genericGlibcValidated'], False)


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
    names = [WORKFLOW, 'Directory.Build.props', 'scripts/HostedFedora51Security.py', 'scripts/Collect-HostedFedora51SecurityBuild.py',
             'scripts/Test-HostedFedora51SecurityWorkflow.py', 'scripts/Test-HostedFedora51SecurityWorkflow.ps1',
             'scripts/Initialize-HostedFedora51SecurityConsumer.sh', 'scripts/Invoke-LifecycleRefreshContainerProducer.sh',
             'scripts/Linux51Security.py',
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
    s.require(image['Architecture'] == 'amd64' and image['Os'] == 'linux' and 'fedora@' + IMAGE.split('@')[1] in image['RepoDigests'], 'Pinned Fedora image identity differs')
    s.save(output / 'image.json', image)
    return image


def inspect(name, target):
    target.write_bytes(invoke(['docker', 'inspect', name]))


def mini(repo, output):
    s.require(not output.exists(), 'Fresh Mini output required')
    output.mkdir()
    install = repo.parent / ('artifacts/opencv-install/opencv-5.1.0-' + RID)
    full = repo / ('artifacts/lifecycle-refresh-runtime-inputs/' + RID + '-full')
    install_lib = next(p for p in (install / 'lib', install / 'lib64') if (p / 'cmake/opencv5/OpenCVConfig.cmake').is_file())
    build = output / 'wrapper'
    configure = ['cmake', '-S', repo / 'src/OpenCvSharp.Native', '-B', build, '-G', 'Ninja', '-DCMAKE_BUILD_TYPE=Release', '-DOPENCV_VERSION=5.1.0',
                 '-DOPENCV_CSHARP_OPENCV_DIR=' + str(install_lib / 'cmake/opencv5'), '-DOPENCV_CSHARP_OPENCV_BUILD_LIST=' + ','.join(MODULES), '-DOPENCV_CSHARP_RUNTIME_PROFILE=mini']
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
            s.require(raw == (install_lib / name).read_bytes(), 'Exact shared Full installation required')
            (runtime / name).write_bytes(raw)
    shutil.copy2(build / 'libJYPPX.OpenCV.Native.so', runtime)
    for path in sorted(runtime.iterdir()):
        dynamic = invoke(['readelf', '-dW', path], output / ('dynamic-' + path.name))
        versions = invoke(['readelf', '--version-info', '-W', path], output / ('versions-' + path.name))
        s.require(b'$ORIGIN' in dynamic and not any(n in dynamic + versions for n in [b'/workspace', b'libopencv_dnn', b'libprotobuf', b'libc.musl', b'ld-musl']), 'Mini native closure differs')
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
    parser = runpy.run_path(str(Path(__file__).with_name('Collect-HostedFedora51SecurityBuild.py')))['ninja_dependencies']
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
    lines = [line for line in link.splitlines() if re.search(r'\s-o\s+lib(?:64)?/libopencv_dnn\.so\.5\.1\.0\b', line)]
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
    s.require(record['schemaVersion'] == 1 and record['status'] == 'verified-hosted-fedora-security-preview' and record['sourceCommit'] == context['sourceCommit']
              and record['runId'] == context['runId'] and record['rid'] == RID and record['openCvVersion'] == record['packageVersion'] == '5.1.0', 'Same-run Fedora producer identity differs')
    s.require(record['limits'] == LIMITS and record['sourceInputs'] == sources(repo) and record['nativeCtests'] == 6 and record['producerProbeCases'] == 18
              and record['upstreamBuildProfile'] == 'full' and record['separateMinimalUpstreamBuild'] is False, 'Measured hosted Fedora producer scope differs')
    s.require(len(record['profiles']) == 2 and {p['profile'] for p in record['profiles']} == {'full', 'mini'}, 'Both native profiles required')
    build = s.read(root / 'full-build/build.json')
    s.require(build['sourceCommit'] == context['sourceCommit'] and build['runId'] == context['runId'] and build['status'] == 'verified-hosted-fedora-full-security-build'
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
                s.require(s.elf(data) == 3 and b'libc.musl' not in s.elf_sections(data)['.dynstr'] and b'ld-musl' not in s.elf_sections(data)['.dynstr'], 'Expected native x86_64 glibc library')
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
    name = 'fedora-security-producer-' + context['runId']
    matrix = s.read(repo / 'packaging/runtime/runtime-lifecycle-refresh-matrix.json')
    full = next(p for p in matrix['profiles'] if p['name'] == 'full')
    env = dict(LIFECYCLE_REFRESH_RID=RID, LIFECYCLE_REFRESH_PROFILE='full', LIFECYCLE_REFRESH_OPENCV_VERSION='5.1.0',
               LIFECYCLE_REFRESH_CONTAINER_IMAGE=IMAGE, LIFECYCLE_REFRESH_CONTAINER_IMAGE_ID=image['Id'], LIFECYCLE_REFRESH_CONTAINER_IMAGE_DIGEST='fedora@' + IMAGE.split('@')[1],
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
    invoke(['docker', 'exec', name, 'sh', '-ec', 'dnf -y --setopt=install_weak_deps=False install python3 git; git_trust=/workspace/OpenCV-CSharp-API; git config --global --add safe.directory "$git_trust"'], retained / 'bootstrap')
    invoke(['docker', 'exec', name, 'sh', 'scripts/Invoke-LifecycleRefreshContainerProducer.sh'], retained / 'native', timeout=6000)
    invoke(['docker', 'exec', name, 'python3', 'scripts/Collect-HostedFedora51SecurityBuild.py', '--repository', '/workspace/OpenCV-CSharp-API', '--output', '/workspace/fedora-security-build'], retained / 'collect', timeout=600)
    invoke(['docker', 'exec', name, 'python3', 'scripts/HostedFedora51Security.py', 'mini', '--repository', '/workspace/OpenCV-CSharp-API', '--output', '/workspace/mini-build'], retained / 'mini', timeout=1500)
    inspect(name, retained / 'container-after.json')
    shutil.copytree(workspace / 'fedora-security-build', retained / 'full-build')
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
    s.save(retained / 'producer.json', dict(schemaVersion=1, status='verified-hosted-fedora-security-preview', **context, rid=RID, openCvVersion='5.1.0', packageVersion='5.1.0', nativeCtests=6, producerProbeCases=18,
           upstreamBuildProfile='full', separateMinimalUpstreamBuild=False, sourceInputs=sources(repo), limits=LIMITS, profiles=profiles, packages=packages))
    validate_producer(retained, repo, context)
    print('HOSTED_FEDORA_SECURITY_PRODUCER_OK ctests=6 producer_cases=18 packages=3', flush=True)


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
    source_names = ['scripts/HostedFedora51Security.py', 'scripts/Linux51Security.py',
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
    s.save(kit / 'manifest.json', [s.file_row(p, kit) for p in sorted(kit.rglob('*'), key=lambda p: p.relative_to(kit).as_posix()) if p.is_file()])
    work = output / 'execution'
    work.mkdir()
    name = 'fedora-security-consumer-' + context['runId']
    invoke(['docker', 'run', '-d', '--name', name, '--mount', 'type=bind,source=' + str(kit) + ',target=/kit,readonly', '--mount', 'type=bind,source=' + str(work) + ',target=/work',
            IMAGE, 'tail', '-f', '/dev/null'], output / 'create')
    inspect(name, output / 'container-before.json')
    init = repo / 'scripts/Initialize-HostedFedora51SecurityConsumer.sh'
    invoke(['docker', 'cp', init, name + ':/tmp/initialize-consumer.sh'], output / 'copy-initializer')
    invoke(['docker', 'exec', name, 'sh', '/tmp/initialize-consumer.sh'], output / 'consumer', timeout=1800)
    invoke(['docker', 'network', 'disconnect', 'bridge', name], output / 'disconnect')
    inspect(name, output / 'container-disconnected.json')
    invoke(['docker', 'exec', name, 'python3', '/kit/source/scripts/HostedFedora51Security.py', 'replay', '--output', '/work'], output / 'replay', timeout=180)
    inspect(name, output / 'container-after.json')
    invoke(['docker', 'exec', name, 'python3', '-c', "from pathlib import Path; import shutil; root=Path('/work').resolve(); paths=list(root.glob('*/net*/cache')); assert all(root in p.resolve().parents and p.name == 'cache' for p in paths); [shutil.rmtree(p) for p in paths]"], output / 'prune-redundant-cache')
    s.save(output / 'consumer.json', dict(schemaVersion=1, status='verified-hosted-fedora-security-consumers', **context, rid=RID, packageConsumers=4, disconnectedExecutions=4,
           freshProbeCases=18, disconnectedProbeCases=18, limits=LIMITS, producer=s.file_row(input_root / 'producer.json', input_root), kit=s.file_row(kit / 'manifest.json', kit)))
    print('HOSTED_FEDORA_SECURITY_CONSUMERS_OK consumers=4 disconnected=4 fresh_cases=18 disconnected_cases=18', flush=True)


def consumer_tool(command, prefix, cwd=None, env=None, limits=None):
    result = subprocess.run([str(p) for p in command], cwd=cwd, env=env, capture_output=True, timeout=15 if limits else 300, preexec_fn=limits)
    prefix.with_suffix('.stdout.log').write_bytes(result.stdout)
    prefix.with_suffix('.stderr.log').write_bytes(result.stderr)
    s.require(result.returncode == 0, 'Command failed: ' + ' '.join(map(str, command)) + '\n' + (result.stdout + result.stderr).decode(errors='replace')[-4000:])
    return result.stdout.decode()


def consume_package(repo, feed, out, profile):
    s.require(profile in ['full', 'mini'], 'Known runtime profile required')
    s.require(not out.exists(), 'A fresh consumer output is required')
    s.require('ID=fedora' in Path('/etc/os-release').read_text(), 'Fedora userspace required')
    s.require(not any(shutil.which(t) for t in ['gcc', 'g++', 'cc', 'c++', 'clang', 'clang++', 'cmake', 'ninja']), 'Consumer contains native compilers')
    s.require(not any(os.environ.get(k) for k in ['LD_LIBRARY_PATH', 'LD_PRELOAD', 'LD_AUDIT', 'OPENCV_RUNTIME_ROOT']), 'Consumer has loader overrides')
    s.require(not Path('/workspace/opencv-source').exists(), 'Producer sources are mounted')
    out.mkdir(parents=True)
    (out / 'environment.json').write_text(json.dumps(dict(
        osRelease=Path('/etc/os-release').read_text(),
        architecture=subprocess.check_output(['uname', '-m']).decode().strip(),
        nativeCompilerPaths={t: shutil.which(t) for t in ['gcc', 'g++', 'cc', 'c++', 'clang', 'clang++', 'cmake', 'ninja']},
        loaderEnvironment={k: os.environ.get(k) for k in ['LD_LIBRARY_PATH', 'LD_PRELOAD', 'LD_AUDIT', 'OPENCV_RUNTIME_ROOT']},
        producerSourcesPresent=Path('/workspace/opencv-source').exists(),
    ), indent=2) + '\n', encoding='utf-8')
    (out / 'mountinfo.log').write_bytes(Path('/proc/self/mountinfo').read_bytes())
    packages = sorted((feed / 'packages').glob('*.nupkg'))
    s.require(len(packages) == 2, 'One managed and one matching Fedora runtime package required')
    package_map = {}
    native = {}
    for path in packages:
        with zipfile.ZipFile(path) as archive:
            s.require(archive.testzip() is None, 'Package CRC differs')
            spec = ET.fromstring(archive.read(next(n for n in archive.namelist() if n.endswith('.nuspec'))))
            metadata = next(e for e in spec if e.tag.rsplit('}', 1)[-1] == 'metadata')
            values = {e.tag.rsplit('}', 1)[-1]: e.text for e in metadata}
            s.require(values['version'] == '5.1.0', 'Package version differs')
            package_map[values['id']] = path
            for name in archive.namelist():
                if name.startswith('runtimes/fedora.44-x64/native/') and not name.endswith('/'):
                    native[Path(name).name] = hashlib.sha256(archive.read(name)).hexdigest()
    s.require(set(package_map) == {'JYPPX.OpenCV.CSharp.API', 'JYPPX.OpenCV.runtime.' + RID + ('.mini' if profile == 'mini' else '')} and len(native) == (52 if profile == 'full' else 19), 'Fedora runtime package identity differs')
    if profile == 'full':
        import resource
        probe = out / 'probe'
        shutil.copy2(feed / 'probe', probe)
        probe.chmod(0o755)
        def bounded():
            resource.setrlimit(resource.RLIMIT_AS, (512 * 1024**2, 512 * 1024**2))
            resource.setrlimit(resource.RLIMIT_CPU, (10, 10))
        replay = json.loads(consumer_tool([probe], out / 'probe-execute', limits=bounded))
        s.require(replay == s.read(feed / 'probe.stdout.json'), 'Original Full probe replay differs')
        s.fixed_probe(replay)
    sdk_lines = subprocess.check_output(['dotnet', '--list-sdks']).decode().splitlines()
    runtime_lines = subprocess.check_output(['dotnet', '--list-runtimes']).decode().splitlines()
    (out / 'toolchain.log').write_text('\n'.join(sdk_lines + runtime_lines) + '\n', encoding='utf-8')
    runs = []
    for major in [8, 10]:
        tfm = f'net{major}.0'
        sdks = [line.split(' ', 1)[0] for line in sdk_lines if line.startswith(str(major) + '.')]
        runtimes = [line.split(' ')[1] for line in runtime_lines if line.startswith('Microsoft.NETCore.App ' + str(major) + '.')]
        s.require(sdks and runtimes, 'Matching .NET SDK and runtime required')
        sdk = sorted(sdks, key=lambda v: tuple(map(int, v.split('.'))))[-1]
        runtime = sorted(runtimes, key=lambda v: tuple(map(int, v.split('.'))))[-1]
        run = out / tfm
        run.mkdir()
        sdk_line = next(line for line in sdk_lines if line.startswith(sdk + ' '))
        sdk_root = Path(sdk_line.split('[', 1)[1].rstrip(']'))
        dotnet_root = sdk_root.parent
        bundled = ET.parse(sdk_root / sdk / 'Microsoft.NETCoreSdk.BundledVersions.props').getroot()
        overrides = []
        for ref in bundled.iter('KnownFrameworkReference'):
            if ref.get('TargetFramework') != tfm or ref.get('Include') not in ['Microsoft.NETCore.App', 'Microsoft.AspNetCore.App']:
                continue
            packs = dotnet_root / 'packs' / ref.get('TargetingPackName')
            versions = [p.name for p in packs.iterdir() if p.is_dir() and p.name.startswith(f'{major}.0.')]
            s.require(versions, 'Installed targeting pack required')
            version = sorted(versions, key=lambda v: tuple(map(int, v.split('.'))))[-1]
            overrides.append(f'<KnownFrameworkReference Update="{ref.get("Include")}"><TargetingPackVersion Condition="\'%(KnownFrameworkReference.TargetFramework)\' == \'{tfm}\'">{version}</TargetingPackVersion></KnownFrameworkReference>')
        (run / 'Directory.Build.targets').write_text('<Project><ItemGroup>' + ''.join(overrides) + '</ItemGroup></Project>\n', encoding='utf-8')
        graph = json.loads((repo / 'packaging/runtime/runtime-distro-rid-graph.json').read_bytes())
        s.require('fedora.44-x64' not in graph['runtimes'], 'Expected an isolated candidate RID projection')
        graph['runtimes']['fedora.44-x64'] = {'#import': ['linux-x64']}
        (run / 'runtime-distro-rid-graph.json').write_text(json.dumps(graph, indent=2) + '\n', encoding='utf-8')
        project = (repo / 'tools/LinuxPackageModuleSmoke/consumer.csproj.in').read_text().replace('__TFM__', tfm).replace('__RUNTIME_VERSION__', runtime).replace('__RUNTIME_PACKAGE__', 'JYPPX.OpenCV.runtime.' + RID + ('.mini' if profile == 'mini' else ''))
        project = project.replace('<RuntimeIdentifier>linux-x64</RuntimeIdentifier>', '<RuntimeIdentifier>fedora.44-x64</RuntimeIdentifier>\n    <UseRidGraph>true</UseRidGraph>\n    <RuntimeIdentifierGraphPath>' + str(run / 'runtime-distro-rid-graph.json') + '</RuntimeIdentifierGraphPath>\n    <CheckEolTargetFramework>false</CheckEolTargetFramework>')
        (run / 'Consumer.csproj').write_text(project, encoding='utf-8')
        shutil.copy2(repo / 'tools/LinuxPackageModuleSmoke/Program.cs', run / 'Program.cs')
        shutil.copy2(repo / 'tests/OpenCvSharp.Tests/Dnn/Fixtures/identity-opset13.onnx.base64', run / 'identity-opset13.onnx.base64')
        (run / 'global.json').write_text(json.dumps(dict(sdk=dict(version=sdk, rollForward='disable'))) + '\n', encoding='utf-8')
        (run / 'NuGet.Config').write_text('<configuration><packageSources><clear/><add key="local" value="' + str(feed / 'packages') + '"/><add key="nuget.org" value="https://api.nuget.org/v3/index.json"/></packageSources></configuration>\n', encoding='utf-8')
        env = dict(os.environ, NUGET_PACKAGES=str(run / 'cache'), DOTNET_CLI_TELEMETRY_OPTOUT='1', DOTNET_NOLOGO='1', DOTNET_MULTILEVEL_LOOKUP='0')
        consumer_tool(['dotnet', 'restore', 'Consumer.csproj', '--configfile', 'NuGet.Config'], run / 'restore', cwd=run, env=env)
        consumer_tool(['dotnet', 'publish', 'Consumer.csproj', '-c', 'Release', '--no-restore', '-o', 'published'], run / 'publish', cwd=run, env=env)
        text = consumer_tool(['dotnet', run / 'published/Consumer.dll', profile, run / 'results'], run / 'execute', cwd=run, env=env)
        consumer = json.loads(text)
        s.require(consumer['profile'] == profile and len(consumer['nativeFiles']) == (52 if profile == 'full' else 19) and len(consumer['loadedOpenCvPaths']) == (18 if profile == 'full' else 7), 'Executed native closure differs')
        diagnostic = (run / 'execute.stderr.log').read_bytes()
        if profile == 'mini':
            s.require(not diagnostic, 'Unexpected Mini native diagnostic')
        (run / 'consumer.json').write_text(json.dumps(consumer, indent=2) + '\n', encoding='utf-8')
        for name, digest in native.items():
            s.require(hashlib.sha256((run / 'published' / name).read_bytes()).hexdigest() == digest, 'Published native bytes differ: ' + name)
        for package_id, package_path in package_map.items():
            cached = run / 'cache' / package_id.lower() / '5.1.0' / (package_id.lower() + '.5.1.0.nupkg')
            s.require(cached.read_bytes() == package_path.read_bytes(), 'Restored package bytes differ')
        runs.append(dict(tfm=tfm, sdk=sdk, runtime=runtime, profile=profile, nativeFiles=len(native), consumer=s.file_row(run / 'consumer.json', out), publishedFiles=[s.file_row(p, out) for p in sorted((run / 'published').iterdir()) if p.is_file()]))
    record = dict(schemaVersion=1, status='verified-hosted-fedora-package-consumers', rid='fedora.44-x64', profile=profile, packageConsumers=2, packages=[s.file_row(p, feed) for p in packages], runs=runs, limits=dict(hostedValidated=True, publicationAllowed=False, upstreamRebuilt=False, aotValidated=False, completeThirdPartyReview=False))
    (out / 'consumer.json').write_text(json.dumps(record, indent=2) + '\n', encoding='utf-8')
    print('FEDORA_51_PACKAGE_CONSUMERS_OK profile=' + profile + ' frameworks=net8.0,net10.0 native_files=' + str(len(native)), flush=True)


def consume(output):
    os_release = Path('/etc/os-release').read_text()
    s.require('ID=fedora' in os_release and 'VERSION_ID=44' in os_release and platform.machine() == 'x86_64', 'Native Fedora 44 consumer required')
    for profile in ['full', 'mini']:
        consume_package(Path('/kit/source'), Path('/kit') / profile, output / profile, profile)
        for run in (output / profile).glob('net*'):
            for path in (run / 'cache').rglob('*.nupkg'):
                if path.name.startswith('jyppx.'):
                    destination = run / 'restored-packages' / path.relative_to(run / 'cache')
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(path, destination)
            for phase in ['restore', 'publish']:
                raw = b''.join((run / (phase + suffix)).read_bytes() for suffix in ['.stdout.log', '.stderr.log'])
                s.require(not re.search(rb'\bwarning\s+(?:IL|NU|CS|NETSDK)\d+\s*:', raw, re.I), 'Unreviewed restore/publish warning')
    (output / 'rpm-inventory.log').write_bytes(invoke(['rpm', '-qa', '--qf', '%{NAME}|%{VERSION}-%{RELEASE}|%{ARCH}\n']))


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
