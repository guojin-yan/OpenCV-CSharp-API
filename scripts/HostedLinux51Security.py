"""Run official native Linux security rebuilds and isolated same-run consumers."""
import argparse
import base64
import hashlib
import json
import os
import platform
import re
import shlex
import shutil
import ssl
import subprocess
import urllib.request
from pathlib import Path
import Linux51Security as security


def invoke(command, prefix=None, cwd=None, timeout=600):
    command = [str(x) for x in command]
    try:
        r = subprocess.run(command, cwd=cwd, capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        if prefix:
            Path(str(prefix)+'.stdout.log').write_bytes(error.stdout or b'')
            Path(str(prefix)+'.stderr.log').write_bytes(error.stderr or b'')
        raise
    if prefix:
        prefix.parent.mkdir(parents=True, exist_ok=True)
        Path(str(prefix)+'.stdout.log').write_bytes(r.stdout)
        Path(str(prefix)+'.stderr.log').write_bytes(r.stderr)
    if r.returncode:
        raise RuntimeError(f'Tool failed: {command[0]}, exit={r.returncode}: '+(r.stdout+r.stderr).decode(errors='replace')[-5000:])
    return r.stdout.decode().strip()


def ps(repo, script, args, log, timeout=600):
    return invoke(['pwsh', '-NoProfile', '-File', repo/'scripts'/script, *args], log, cwd=repo, timeout=timeout)


def package_arguments(repo, version='5.1.0.0', log=None):
    security.require(re.fullmatch(r'[0-9.]+', version), 'Numeric package input version required')
    command = ". ./scripts/PackageVersion.ps1; Assert-OpenCvCSharpPackageVersion -Version '"+version+"' -OpenCvVersion '5.1.0' -PackageRevision 0 | ConvertTo-Json -Compress"
    try:
        actual = json.loads(invoke(['pwsh', '-NoProfile', '-Command', command], log, cwd=repo))
    except RuntimeError as error:
        raise ValueError('Package version failed the actual repository parser') from error
    security.require(actual['InputVersion'] == version and actual['NuGetVersion'] == '5.1.0', 'Normalized package identity differs')
    return ['-OpenCvVersion', '5.1.0', '-PackageRevision', '0', '-PackageVersion', version]


def extract_verified_toolchain(archive, destination, algorithm, digest):
    actual = hashlib.new(algorithm, archive.read_bytes()).hexdigest()
    security.require(actual == digest, 'Downloaded toolchain digest differs')
    destination.mkdir(parents=True)
    # Both archives have fixed vendor digests. System tar is available on every
    # pinned image, including Debian Python builds without extraction filters.
    invoke(['tar', '-xzf', archive, '-C', destination, '--no-same-owner'])
    return actual


def install(repo, architecture='x64'):
    spec = security.platform_spec(architecture)
    contract = security.read(repo/spec['contract'])
    security.validate_contract(contract, architecture, repo)
    archives = [
        (f"https://builds.dotnet.microsoft.com/dotnet/Sdk/{contract['sdkVersion']}/dotnet-sdk-{contract['sdkVersion']}-linux-{architecture}.tar.gz", 'sha512', contract['sdkSha512'], Path('/opt/dotnet')),
        (f"https://github.com/PowerShell/PowerShell/releases/download/v{contract['powerShellVersion']}/powershell-{contract['powerShellVersion']}-linux-{architecture}.tar.gz", 'sha256', contract['powerShellSha256'], Path('/opt/powershell')),
    ]
    rows = []
    for index, (url, algorithm, digest, destination) in enumerate(archives):
        archive = Path(f'/tmp/linux-security-toolchain-{index}.tar.gz')
        with urllib.request.urlopen(url, timeout=120) as response, archive.open('wb') as target:
            shutil.copyfileobj(response, target)
        actual = extract_verified_toolchain(archive, destination, algorithm, digest)
        rows.append(dict(url=url, algorithm=algorithm, digest=actual, bytes=archive.stat().st_size))
    Path('/opt/powershell/pwsh').chmod(0o755)
    security.save(Path('/opt/linux-security-toolchain.json'), rows)


def render_arm64_initialization(repo, ca_bytes):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    try:
        context.load_verify_locations(cadata=ca_bytes.decode('ascii'))
        security.require(context.cert_store_stats()['x509_ca'] > 0, 'Runner system CA roots required')
    except (ssl.SSLError, UnicodeError) as error:
        raise ValueError('Invalid runner system CA roots') from error
    template = (repo/'scripts/Initialize-HostedLinux51SecurityAot.sh').read_bytes().replace(b'\r\n', b'\n')
    marker = b'__AOT_CA_BUNDLE_BASE64__'
    security.require(template.count(marker) == 1, 'HTTPS bootstrap template differs')
    return template.replace(marker, base64.b64encode(ca_bytes)) + b'\n' + (repo/security.platform_spec('arm64')['initializer']).read_bytes().replace(b'\r\n', b'\n')


def render_consumer_program(repo, architecture='x64'):
    spec = security.platform_spec(architecture)
    source = (repo/'tools/LinuxPackageModuleSmoke/Program.cs').read_bytes().decode('utf-8-sig').replace('\r\n', '\n')
    marker = 'Require(OperatingSystem.IsLinux() && RuntimeInformation.ProcessArchitecture == Architecture.X64, "Expected native Linux x64.");'
    security.require(source.count(marker) == 1 and source.count('Architecture.X64') == 1,
                     'Exactly one explicit consumer platform assertion required')
    if architecture == 'arm64':
        source = source.replace(marker, marker.replace('Architecture.X64', 'Architecture.'+spec['managedArch']).replace('Linux x64.', 'Linux ARM64.'))
    return source


def host(repo, output, phase, input_root=None, distro=None, architecture='x64'):
    spec = security.platform_spec(architecture)
    security.require(platform.system() == 'Linux' and platform.machine() == spec['uname'], 'Matching native Linux host required')
    if architecture == 'arm64':
        security.require(os.environ.get('RUNNER_ARCH') == 'ARM64' and os.environ.get('RUNNER_OS') == 'Linux'
                         and os.environ.get('GITHUB_ACTIONS') == 'true', 'Authoritative native ARM64 runner required')
    security.require(not output.exists(), 'A fresh host output directory is required')
    output.mkdir(parents=True)
    contract = security.read(repo/spec['contract'])
    security.validate_contract(contract, architecture, repo)
    image = contract['producerImage'] if phase == 'produce' else contract['consumerImages'][distro]
    invoke(['docker', 'pull', '--platform', 'linux/'+spec['docker'], image], output/'image-pull', timeout=600)
    image_data = json.loads(invoke(['docker', 'image', 'inspect', image]))[0]
    security.require(image_data['Architecture'] == spec['docker'] and image_data['Os'] == 'linux'
                     and image.split('@')[0].split(':')[0]+'@'+image.split('@')[1] in image_data['RepoDigests'], 'Actual pinned container image differs')
    if architecture == 'arm64':
        identity = contract['imageIdentities']['ubuntu' if phase == 'produce' else distro]
        security.require(image_data['Id'] == identity['configDigest'], 'Actual ARM64 image config differs from the pinned child manifest')
    context = dict(sourceCommit=invoke(['git', '-C', repo, 'rev-parse', 'HEAD']), runId=os.environ['GITHUB_RUN_ID'],
                   image=image, imageId=image_data['Id'], repoDigests=image_data['RepoDigests'], distro=distro,
                   runner=os.environ.get('RUNNER_OS'), runnerArch=os.environ.get('RUNNER_ARCH'))
    security.require(context['sourceCommit'] == os.environ['GITHUB_SHA'], 'Hosted source revision differs')
    security.save(output/'context.json', context)
    security.save(output/'image.json', image_data)
    if input_root:
        security.validate_producer(input_root, repo, context, architecture)
    command = ['docker', 'run', '--rm', '-v', f'{repo}:/repository'+('' if phase == 'produce' else ':ro'), '-v', f'{output}:/work']
    if input_root:command += ['-v', f'{input_root}:/input:ro']
    retained = output/'retained' if phase == 'produce' else output
    retained.mkdir(exist_ok=True)
    for name in ['context.json', 'image.json']:
        if retained != output:shutil.copy2(output/name, retained/name)
    if architecture == 'arm64':
        ca_path = Path('/etc/ssl/certs/ca-certificates.crt')
        security.require(ca_path.is_file(), 'Linux runner system CA bundle required')
        ca = ca_path.read_bytes()
        script = render_arm64_initialization(repo, ca)
        (retained/'runner-ca-certificates.pem').write_bytes(ca)
        (retained/'initialize-security.sh').write_bytes(script)
        security.save(retained/'https-bootstrap.json', dict(origin=str(ca_path), files=[
            security.row(ca, 'runner-ca-certificates.pem'), security.row(script, 'initialize-security.sh')]))
        command += [image, 'bash', '/work/'+(retained/'initialize-security.sh').relative_to(output).as_posix(), phase, '/repository']
    else:
        command += [image, 'bash', '/repository/scripts/Initialize-HostedLinux51Security.sh', phase, '/repository']
    invoke(command, retained/'container', timeout=6300 if phase == 'produce' else 1800)
    print(f'HOSTED_LINUX_51_SECURITY_{phase.upper()}_OK output={retained}', flush=True)


def collect_security(repo, output, context, architecture='x64'):
    build_root = output/'build'
    local = output/'build/security-output'
    receipt = security.read(local/'build.json')
    plan = receipt['buildPlan']; native_build = Path(plan['BuildDir'])
    opencv = output/'sources/opencv-5.1.0'
    library = Path(receipt['compiledProtobufLibrary']['path'])
    # The reused builder records paths relative to its workspace.
    if not library.is_absolute():library = build_root/library
    library_relative = library.relative_to(native_build).as_posix()
    files = {'library/liblibprotobuf.a': library.read_bytes()}
    for path in (opencv/'3rdparty/protobuf/src').rglob('*'):
        if path.is_file() and path.suffix in ('.h', '.inc'):
            files['headers/'+path.relative_to(opencv/'3rdparty/protobuf/src').as_posix()] = path.read_bytes()
    for name in security.FIXED:
        files['source/'+name] = (opencv/'3rdparty/protobuf/src/google/protobuf'/name).read_bytes()
    for p in sorted(security.tools_for(architecture)):files['executed/'+p] = (repo/p).read_bytes()
    for path in (local/'protobuf-probe').iterdir():
        if path.is_file():files['probe/'+path.name] = path.read_bytes()
    for name in ['CMakeCache.txt', 'compile_commands.json', 'build.ninja', '.ninja_log', '.ninja_deps', 'install_manifest.txt']:
        path = native_build/name
        if path.exists():files['tracking/'+name] = path.read_bytes()
    files['tracking/protobuf.commands.log'] = (invoke(['ninja', '-t', 'commands', library_relative], cwd=native_build)+'\n').encode()
    dnn = native_build/'lib/libopencv_dnn.so.5.1.0'
    security.require(dnn.is_file(), 'Actual linked DNN binary missing')
    files['tracking/dnn.commands.log'] = (invoke(['ninja', '-t', 'commands', dnn.relative_to(native_build)], cwd=native_build)+'\n').encode()
    files['dnn/built.so'] = dnn.read_bytes()
    files['dnn/installed.so'] = (local/'full-runtime/libopencv_dnn.so.5.1.0').read_bytes()
    database = json.loads(invoke(['ninja', '-t', 'compdb'], cwd=native_build))
    files['tracking/compile_commands.json'] = (json.dumps(database, indent=2)+'\n').encode()
    compiles = []
    targets = {'wire_format.cc': [], 'extension_set.cc': ['extension_set_inl.h'], 'wire_format_lite.cc': ['wire_format_lite.h']}
    for name, headers in targets.items():
        candidates = [c for c in database if Path(c['file']).name == name and '/protobuf/' in c['file']]
        security.require(len(candidates) == 1, 'Unique actual Protobuf compile required: '+name)
        entry = candidates[0]; tokens = shlex.split(entry['command']); obj = tokens[tokens.index('-o')+1]
        object_path = Path(entry['directory'])/obj
        dep_path = f'tracking/{name}.deps.log'
        files[dep_path] = (invoke(['ninja', '-t', 'deps', obj], cwd=native_build)+'\n').encode()
        obj_path = 'objects/'+Path(obj).name
        files[obj_path] = object_path.read_bytes()
        command = invoke(['ninja', '-t', 'commands', obj], cwd=native_build).splitlines()[-1]
        compiles.append(dict(sourcePath=entry['file'], objectMember=object_path.name, objectPath=obj_path,
                             objectBuildPath=obj, dependenciesPath=dep_path, fixedHeaders=headers,
                             command=command, compileDatabaseCommand=entry['command']))
    archive = security.zip_bytes(files)
    retained = output/'retained'; (retained/'security').mkdir(parents=True)
    (retained/'security/inputs.zip').write_bytes(archive)
    record = dict(schemaVersion=1, status='verified-hosted-linux-'+architecture+'-security-build', sourceCommit=context['sourceCommit'],
                  runId=context['runId'], sourceInputs=security.source_rows(repo, architecture), limits=security.LIMITS,
                  archive=security.row(archive, 'security/inputs.zip'), files=[security.row(b,p) for p,b in sorted(files.items())],
                  fixedSourceCompiles=compiles, libraryBuildPath=str(library), libraryRelativePath=library_relative,
                  installedDnnSha256=security.sha(files['dnn/installed.so']))
    security.validate_snapshot(record, archive, repo, architecture)
    security.save(retained/'security/build.json', record)
    return receipt, record


def produce(repo, output, architecture='x64'):
    spec = security.platform_spec(architecture)
    security.require(platform.machine() == spec['uname'], 'Native producer architecture required')
    context = security.read(output/'context.json')
    retained = output/'retained'; retained.mkdir(exist_ok=True)
    shutil.copy2('/opt/linux-security-toolchain.json', retained/'toolchain.json')
    package_args = package_arguments(repo, log=retained/'package-version-preflight')
    sources = output/'sources'; sources.mkdir()
    contract = security.read(repo/spec['contract'])
    security.validate_contract(contract, architecture, repo)
    for name, commit in [('opencv', contract['opencvCommit']), ('opencv_contrib', contract['contribCommit'])]:
        source = sources/(name+'-5.1.0')
        invoke(['git', 'clone', '--depth', '1', '--branch', '5.1.0', f'https://github.com/opencv/{name}.git', source], retained/(name+'-clone'), timeout=600)
        security.require(invoke(['git', '-C', source, 'rev-parse', 'HEAD']) == commit, 'Official source revision drift')
    (output/'build').mkdir()
    try:
        ps(repo, Path(spec['builder']).name, ['-WorkspaceRoot', output/'build', '-OpenCvSourceRoot', sources,
            '-PythonExecutable', shutil.which('python3'), '-Parallel', str(min(4, os.cpu_count() or 2))], retained/'native-rebuild', timeout=5700)
    finally:
        local = output/'build/security-output'
        if local.exists():
            logs = retained/'build'; logs.mkdir(exist_ok=True)
            for p in local.iterdir():
                if p.is_file():shutil.copy2(p, logs/p.name)
    receipt, security_record = collect_security(repo, output, context, architecture)
    ps(repo, 'Pack-Managed.ps1', [*package_args, '-OutputDir', retained/'packages'], retained/'managed-pack', timeout=600)
    packages = []; profiles = []
    local = output/'build/security-output'
    for profile in receipt['profiles']:
        name = profile['profile']; runtime = local/(name+'-runtime')
        args = ['-Rid', spec['sourceRid'], '-RuntimeProfile', name, '-OpenCvVersion', '5.1.0', '-GenericLinuxPreview',
                '-NativeRuntimeDir', runtime, '-OpenCvRuntimeDir', runtime, '-OpenCvSourceDir', sources/'opencv-5.1.0',
                '-OpenCvContribSourceDir', sources/'opencv_contrib-5.1.0', '-OpenCvInstallDir', receipt['buildPlan']['InstallRoot'],
                '-OutputRoot', output/'runtime-inputs', '-ContainerImage', context['image'], '-ContainerImageId', context['imageId'],
                '-ContainerImageDigest', context['image'].split('@')[1], '-ContainerDistro', 'ubuntu', '-ContainerDistroVersion', '22.04',
                '-ContainerArchitecture', spec['uname'], '-ContainerPackageArchitecture', spec['docker'], '-ContainerLibc', 'glibc 2.35',
                '-CompilerPath', '/usr/bin/g++', '-CompilerVersion', invoke(['g++', '-dumpfullversion']), '-CMakeGenerator', 'Ninja',
                '-CMakeVersion', invoke(['cmake', '--version']).splitlines()[0].split()[-1], '-BuildConfiguration', 'Release',
                '-DotNetVersion', invoke(['dotnet', '--version']), '-PowerShellVersion', '7.4.17',
                '-OpenCvSourcePatchEvidence', 'Official 5.1.0 photo CCM and reviewed Protobuf CVE-2022-1941 patches applied.']
        ps(repo, 'New-RuntimeInputArtifact.ps1', args, retained/(name+'-input'))
        package_output = output/(name+'-packages')
        ps(repo, 'New-GenericLinuxPreviewPackage.ps1', ['-RuntimeInputRoot', output/f"runtime-inputs/{spec['sourceRid']}-{name}",
            '-RuntimeProfile', name, *package_args,
            '-TargetRid', spec['rid'], '-PreviewMatrixPath', spec['matrix'], '-OutputDir', package_output], retained/(name+'-pack'))
        matches = list(package_output.rglob('*.nupkg')); security.require(len(matches) == 1, 'One runtime package per profile required')
        target = retained/'packages'/matches[0].name; shutil.copy2(matches[0], target)
        packages.append(dict(**security.file_row(target, retained), profile=name))
        profiles.append(dict(profile=name, nativeFiles=[security.row(p.read_bytes(), p.name) for p in sorted(runtime.iterdir()) if p.is_file()],
                             ctestPassed=3, elf=security.read(local/(name+'-elf.json'))))
    managed = [p for p in (retained/'packages').glob('JYPPX.OpenCV.CSharp.API.*.nupkg')]
    security.require(len(managed) == 1, 'One managed package required')
    packages.append(dict(**security.file_row(managed[0], retained), profile='managed'))
    producer = dict(schemaVersion=1, status='verified-hosted-security-preview-only', sourceCommit=context['sourceCommit'], runId=context['runId'],
                    openCvVersion='5.1.0', packageVersion='5.1.0', upstreamBuildProfile='full', separateMinimalUpstreamBuild=False,
                    upstream=dict(opencvCommit=contract['opencvCommit'], contribCommit=contract['contribCommit']),
                    nativeCtests=6, fixedProbeCases=18, sourceInputs=security.source_rows(repo, architecture), limits=security.LIMITS,
                    profiles=profiles, packages=packages, securityBuild=security.file_row(retained/'security/build.json', retained))
    if architecture == 'arm64':
        producer.update(architecture='arm64', targetRid='linux-arm64')
    security.save(retained/'producer.json', producer)
    security.validate_producer(retained, repo, context, architecture)
    print('HOSTED_LINUX_51_SECURITY_PRODUCER_OK ctests=6 fixed_probe_cases=18 packages=3', flush=True)


def consume(repo, output, architecture='x64'):
    spec = security.platform_spec(architecture)
    context = security.read(output/'context.json'); input_root = Path('/input')
    producer, snapshot = security.validate_producer(input_root, repo, context, architecture)
    security.require(platform.machine() == spec['uname'] and not any(shutil.which(t) for t in ['gcc', 'g++', 'clang', 'clang++', 'cc', 'c++', 'cmake', 'ninja']), 'Fresh consumer contains compiler/build tools')
    security.require(not any(os.environ.get(k) for k in ['LD_LIBRARY_PATH', 'LD_PRELOAD', 'LD_AUDIT']) and not Path('/work/build').exists(), 'Producer paths/loader overrides present')
    shutil.copy2('/opt/linux-security-toolchain.json', output/'toolchain.json')
    # Replay the exact producer binary, with the same bounded CPU/memory budget.
    probe_dir = output/'security'; probe_dir.mkdir()
    probe = probe_dir/'probe'; probe.write_bytes(snapshot['probe/probe']); probe.chmod(0o755)
    import resource
    def limits():
        resource.setrlimit(resource.RLIMIT_AS, (512*1024**2, 512*1024**2))
        resource.setrlimit(resource.RLIMIT_CPU, (10, 10))
    result = subprocess.run([str(probe)], capture_output=True, timeout=15, preexec_fn=limits)
    (probe_dir/'execute.stdout.log').write_bytes(result.stdout); (probe_dir/'execute.stderr.log').write_bytes(result.stderr)
    security.require(result.returncode == 0 and not result.stderr and json.loads(result.stdout) == json.loads(snapshot['probe/probe.stdout.json']), 'Fresh exact-binary replay differs')
    security.fixed_probe(json.loads(result.stdout))
    contract = security.read(repo/spec['contract'])
    runs = []
    for profile in ['full', 'mini']:
        package = next(p for p in producer['packages'] if p['profile'] == profile)
        package_id = Path(package['path']).name.removesuffix('.5.1.0.nupkg')
        native = next(p for p in producer['profiles'] if p['profile'] == profile)['nativeFiles']
        for tfm, runtime in contract['frameworks'].items():
            run = output/(profile+'-'+tfm); run.mkdir()
            project = (repo/'tools/LinuxPackageModuleSmoke/consumer.csproj.in').read_text().replace('__TFM__', tfm).replace('__RUNTIME_VERSION__', runtime).replace('__RUNTIME_PACKAGE__', package_id)
            security.require(project.count('<RuntimeIdentifier>linux-x64</RuntimeIdentifier>') == 1, 'Explicit consumer RID template required')
            project = project.replace('<RuntimeIdentifier>linux-x64</RuntimeIdentifier>', '<RuntimeIdentifier>'+spec['rid']+'</RuntimeIdentifier>')
            project = project.replace('<SelfContained>false</SelfContained>', '<SelfContained>true</SelfContained>\n    <CheckEolTargetFramework>false</CheckEolTargetFramework>\n    <InvariantGlobalization>true</InvariantGlobalization>')
            (run/'Consumer.csproj').write_text(project, encoding='utf-8')
            (run/'Program.cs').write_text(render_consumer_program(repo, architecture), encoding='utf-8', newline='\n')
            shutil.copy2(repo/'tests/OpenCvSharp.Tests/Dnn/Fixtures/identity-opset13.onnx.base64', run/'identity-opset13.onnx.base64')
            (run/'global.json').write_text('{"sdk":{"version":"10.0.401","rollForward":"disable"}}\n')
            (run/'NuGet.Config').write_text('<configuration><packageSources><clear/><add key="local" value="/input/packages"/><add key="nuget" value="https://api.nuget.org/v3/index.json"/></packageSources><packageSourceMapping><packageSource key="local"><package pattern="JYPPX.*"/></packageSource><packageSource key="nuget"><package pattern="Microsoft.*"/><package pattern="System.*"/><package pattern="runtime.*"/></packageSource></packageSourceMapping></configuration>\n')
            os.environ['NUGET_PACKAGES'] = str(run/'cache')
            invoke(['dotnet', 'restore', 'Consumer.csproj', '--configfile', 'NuGet.Config', '--no-cache'], run/'restore', cwd=run)
            invoke(['dotnet', 'publish', 'Consumer.csproj', '--no-restore', '-c', 'Release', '-o', run/'publish'], run/'publish', cwd=run)
            for phase in ['restore', 'publish']:
                logs = b''.join(Path(str(run/phase)+suffix).read_bytes() for suffix in ['.stdout.log', '.stderr.log'])
                security.require(not re.search(rb'(?im)\bwarning\s+(?:[A-Z]+[0-9]+\s*:|:)|\b[1-9][0-9]* Warning\(s\)', logs), 'Unreviewed restore/publish warning')
            published = run/'publish'
            for r in native:
                security.require(security.row((published/r['path']).read_bytes(), r['path']) == r, 'Published native bytes differ from same-run package')
            restored = []
            for p in producer['packages']:
                if p['profile'] not in (profile, 'managed'):continue
                hits = [f for f in (run/'cache').rglob('*.nupkg') if f.name.casefold() == Path(p['path']).name.casefold()]
                security.require(len(hits) == 1 and security.sha(hits[0].read_bytes()) == p['sha256'], 'Actual restored project package differs')
                actual = run/'restored-packages'/hits[0].relative_to(run/'cache')
                actual.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(hits[0], actual)
                restored.append(dict(sourceCachePath=hits[0].relative_to(run/'cache').as_posix(), retainedArchive=security.file_row(actual, run)))
            results = run/'results'; results.mkdir()
            invoke([published/'Consumer', profile, results], run/'execute', cwd=published)
            observed = security.read(results/'result.json')
            security.require(observed['status'] == 'passed' and observed['runtimeVersion'] == runtime and observed['targetFramework'] == tfm
                             and observed['architecture'] == spec['managedArch'] and len(observed['loadedOpenCvPaths']) == (18 if profile == 'full' else 7), 'Real package execution facts differ')
            record = dict(profile=profile, targetFramework=tfm, runtimeVersion=runtime, status='passed', warningCount=0, exitCode=0,
                          restoredPackages=restored, publishedFiles=[security.file_row(p,published) for p in sorted(published.rglob('*')) if p.is_file()],
                          result=observed, packageSha256=package['sha256'], results=[security.file_row(p,results) for p in sorted(results.iterdir())])
            security.save(run/'consumer.json', record); runs.append(record)
            # Framework-pack caches are irrelevant to delivery; preserve restore metadata and archives for the two reviewed packages only.
            shutil.rmtree(run/'cache')
            print(f'HOSTED_LINUX_51_SECURITY_PACKAGE_OK profile={profile} tfm={tfm}', flush=True)
    security.save(output/'execution.json', dict(schemaVersion=1, status='verified-fresh-hosted-linux-security-consumer',
        sourceCommit=context['sourceCommit'], runId=context['runId'], distro=context['distro'], limits=security.LIMITS,
        producerSha256=security.sha((input_root/'producer.json').read_bytes()), compilerAbsent=True, producerBuildAbsent=True,
        loaderOverridesAbsent=True, securityProbe=security.file_row(probe, output), replayCases=18, runs=runs))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('phase', choices=['install', 'host-produce', 'host-consume', 'produce', 'consume'])
    parser.add_argument('--repository', type=Path, required=True)
    parser.add_argument('--output', type=Path)
    parser.add_argument('--input', type=Path)
    parser.add_argument('--distro', choices=['ubuntu', 'debian', 'fedora'])
    parser.add_argument('--architecture', choices=['x64', 'arm64'], default='x64')
    a = parser.parse_args(); repo = a.repository.resolve()
    if a.phase == 'install':install(repo, a.architecture)
    elif a.phase.startswith('host-'):host(repo, a.output.resolve(), a.phase[5:], a.input.resolve() if a.input else None, a.distro, a.architecture)
    elif a.phase == 'produce':produce(repo, a.output.resolve(), a.architecture)
    else:consume(repo, a.output.resolve(), a.architecture)


if __name__ == '__main__':
    main()
