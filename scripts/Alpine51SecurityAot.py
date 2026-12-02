"""Publish and execute exact local Alpine security packages with native musl AOT."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess

BASE = '2e47081e2b6609ad54d4273dfc2a27d424dc3293'
SDK = '10.0.110'
RUNTIME = '10.0.15'


def require(condition, message):
    if not condition:
        raise ValueError(message)


def row(path, root):
    raw = path.read_bytes()
    return dict(path=path.relative_to(root).as_posix(), bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest())


def manifest(root):
    return [row(p, root) for p in sorted(root.iterdir()) if p.is_file()]


def save(path, value):
    path.write_text(json.dumps(value, indent=2) + '\n', encoding='utf-8', newline='\n')


def invoke(command, prefix, cwd=None, env=None):
    result = subprocess.run([str(a) for a in command], cwd=cwd, env=env, capture_output=True, timeout=900)
    Path(str(prefix) + '.stdout.log').write_bytes(result.stdout)
    Path(str(prefix) + '.stderr.log').write_bytes(result.stderr)
    require(result.returncode == 0, 'Command failed: ' + str(command) + '\n' + (result.stdout + result.stderr).decode(errors='replace')[-5000:])
    return result.stdout.decode()


def boundary():
    require('ID=alpine' in Path('/etc/os-release').read_text() and subprocess.check_output(['uname', '-m']).strip() == b'x86_64', 'Native Alpine x64 required')
    require(not any(re.match(r'^(OPENCV_|OpenCvSharp|LD_LIBRARY_PATH$|LD_PRELOAD$|LD_AUDIT$)', k) for k in os.environ), 'Loader overrides are forbidden')


def build(args):
    boundary()
    kit, out = args.kit.resolve(), args.output.resolve()
    require(not out.exists(), 'Fresh AOT output required; retain failed attempts separately')
    out.mkdir(parents=True)
    inputs = json.loads((kit / 'inputs.json').read_bytes())
    require(inputs['sourceCommit'] == BASE and inputs['profile'] in ['full', 'mini'], 'AOT input identity differs')
    require(subprocess.check_output(['dotnet', '--version']).decode().strip() == SDK, 'Pinned native Alpine SDK required')
    work = Path('/work') / out.name
    require(not work.exists(), 'Fresh AOT project/cache required')
    work.mkdir()
    for p in inputs['packages']:
        require(row(kit / p['path'], kit) == {k: p[k] for k in ['path', 'bytes', 'sha256']}, 'Original AOT feed package bytes differ')
    graph = json.loads((kit / 'runtime-distro-rid-graph.json').read_bytes())
    require('alpine.3.23-x64' not in graph['runtimes'], 'Candidate graph must start from the original source')
    graph['runtimes']['linux-musl-x64']['#import'].insert(0, 'alpine.3.23-x64')
    graph['runtimes']['alpine.3.23-x64'] = {'#import': []}
    save(work / 'runtime-distro-rid-graph.json', graph)
    project = (kit / 'consumer.csproj.in').read_text().replace('__RID__', 'linux-musl-x64').replace('__RUNTIME_PACKAGE__', inputs['runtimePackageId'])
    project = project.replace('<RuntimeIdentifier>linux-musl-x64</RuntimeIdentifier>', '<RuntimeIdentifier>linux-musl-x64</RuntimeIdentifier>\n    <UseRidGraph>true</UseRidGraph>\n    <RuntimeIdentifierGraphPath>' + str(work / 'runtime-distro-rid-graph.json') + '</RuntimeIdentifierGraphPath>')
    (work / 'Consumer.csproj').write_text(project, encoding='utf-8')
    shutil.copy2(kit / 'Program.cs', work / 'Program.cs')
    # Alpine SDK supplies installed distro targeting packs. These local overrides
    # select the measured packs and pin the separately restored AOT toolchain.
    targets = '<Project><ItemGroup><KnownFrameworkReference Update="Microsoft.NETCore.App"><TargetingPackVersion Condition="\'%(KnownFrameworkReference.TargetFramework)\' == \'net10.0\'">10.0.13</TargetingPackVersion></KnownFrameworkReference><KnownFrameworkReference Update="Microsoft.AspNetCore.App"><TargetingPackVersion Condition="\'%(KnownFrameworkReference.TargetFramework)\' == \'net10.0\'">10.0.13</TargetingPackVersion></KnownFrameworkReference><KnownILCompilerPack Update="Microsoft.DotNet.ILCompiler"><ILCompilerPackVersion>10.0.15</ILCompilerPackVersion></KnownILCompilerPack><KnownILLinkPack Update="Microsoft.NET.ILLink.Tasks"><ILLinkPackVersion>10.0.15</ILLinkPackVersion></KnownILLinkPack></ItemGroup></Project>\n'
    (work / 'Directory.Build.targets').write_text(targets, encoding='utf-8')
    save(work / 'global.json', dict(sdk=dict(version=SDK, rollForward='disable')))
    (work / 'NuGet.Config').write_text('<configuration><packageSources><clear/><add key="local" value="' + str(kit / 'packages') + '"/><add key="nuget" value="https://api.nuget.org/v3/index.json"/></packageSources><packageSourceMapping><packageSource key="local"><package pattern="JYPPX.*"/></packageSource><packageSource key="nuget"><package pattern="Microsoft.*"/><package pattern="runtime.*"/><package pattern="System.*"/></packageSource></packageSourceMapping></configuration>\n', encoding='utf-8')
    env = dict(os.environ, NUGET_PACKAGES=str(work / 'cache'), DOTNET_CLI_TELEMETRY_OPTOUT='1', DOTNET_NOLOGO='1', DOTNET_PROCESSOR_COUNT='2')
    invoke(['dotnet', 'restore', 'Consumer.csproj', '--configfile', 'NuGet.Config', '--no-cache'], out / 'restore', work, env)
    assets = json.loads((work / 'obj/project.assets.json').read_bytes())
    for name in ['Microsoft.DotNet.ILCompiler', 'runtime.linux-musl-x64.Microsoft.DotNet.ILCompiler', 'Microsoft.NET.ILLink.Tasks']:
        require(name + '/' + RUNTIME in assets['libraries'], 'Exact AOT toolchain version differs: ' + name)
    publish = out / 'publish'
    invoke(['dotnet', 'publish', 'Consumer.csproj', '-c', 'Release', '--no-restore', '-o', publish], out / 'publish', work, env)
    logs = b''.join(p.read_bytes() for p in out.glob('*.log'))
    require(not re.search(rb'\bwarning\s+(?:IL|NU|CS|NETSDK)\d+\s*:', logs, re.I), 'Unreviewed AOT restore/publish warning')
    require((publish / 'HostedLinuxAotConsumer').is_file() and not list(publish.glob('*.dll')), 'NativeAOT publish boundary differs')
    native = {r['path']: r for r in inputs['nativeFiles']}
    require({p.name for p in publish.glob('*.so*')} == set(native), 'AOT published native closure differs')
    for name, expected in native.items():
        require(row(publish / name, publish) == expected, 'AOT published native bytes differ: ' + name)
    restored = []
    for p in sorted((work / 'cache').rglob('*.nupkg')):
        raw = p.read_bytes()
        restored.append(dict(row(p, work / 'cache'), sha512=hashlib.sha512(raw).hexdigest()))
    for expected in inputs['packages']:
        matches = [p for p in restored if Path(p['path']).name == Path(expected['path']).name.lower()]
        require(len(matches) == 1 and matches[0]['sha256'] == expected['sha256'], 'Actually restored AOT package differs')
    for name in ['Consumer.csproj', 'NuGet.Config', 'Directory.Build.targets', 'global.json', 'Program.cs', 'runtime-distro-rid-graph.json']:
        shutil.copy2(work / name, out / name)
    shutil.copy2(work / 'obj/project.assets.json', out / 'project.assets.json')
    for name, flags in [('header', ['-hW']), ('dynamic', ['-dW']), ('versions', ['--version-info', '-W']), ('program-headers', ['-lW'])]:
        invoke(['readelf', *flags, publish / 'HostedLinuxAotConsumer'], out / ('elf-' + name))
    invoke(['ldd', publish / 'HostedLinuxAotConsumer'], out / 'ldd')
    save(out / 'producer.json', dict(schemaVersion=1, status='verified-local-alpine-security-aot-publish', sourceCommit=BASE, profile=inputs['profile'], sdk=SDK, runtime=RUNTIME, rid='linux-musl-x64', packageRid='alpine.3.23-x64', publishedFiles=manifest(publish), nativeFiles=inputs['nativeFiles'], packages=inputs['packages'], restoredPackages=restored, warningCount=0, freshProjectAndCache=True, upstreamRebuilt=False, packageRepacked=False))
    print('ALPINE_SECURITY_AOT_PUBLISH_OK profile=' + inputs['profile'] + ' warnings=0', flush=True)


def consume(args):
    boundary()
    kit, out = args.kit.resolve(), args.output.resolve()
    require(not out.exists(), 'Fresh AOT consumer output required')
    out.mkdir(parents=True)
    inputs = json.loads((kit / 'inputs.json').read_bytes())
    producer = json.loads((kit / 'producer.json').read_bytes())
    forbidden = ['dotnet', 'pwsh', 'gcc', 'g++', 'clang', 'clang++', 'cc', 'c++', 'cmake', 'ninja']
    absent = {n: shutil.which(n) for n in forbidden}
    paths = ['/work', '/producer', '/aot-work', '/repo', '/repo-input', '/workspace', '/opt/dotnet']
    require(not any(absent.values()) and not any(Path(p).exists() for p in paths), 'Producer/SDK/compiler boundary differs')
    require(manifest(kit / 'publish') == producer['publishedFiles'], 'Exact AOT publish bytes differ')
    application = Path('/consumer/application')
    application.parent.mkdir(exist_ok=True)
    shutil.copytree(kit / 'publish', application)
    executable = application / 'HostedLinuxAotConsumer'
    executable.chmod(0o755)
    require(manifest(application) == producer['publishedFiles'], 'Copied AOT application bytes differ')
    stdout = invoke([executable, inputs['profile'], out, 'x64'], out / 'execute')
    fields, loaded = {}, []
    for line in stdout.splitlines():
        if '=' in line:
            key, value = line.split('=', 1)
            if key == 'nativeLoaded':
                loaded.append(value)
            else:
                require(key not in fields, 'Duplicate AOT output field')
                fields[key] = value
    require(stdout.splitlines()[-1] == 'HOSTED_LINUX_AOT_SMOKE_OK', 'AOT execution did not complete')
    expected = dict(profile=inputs['profile'], architecture='X64', openCvVersion='5.1.0', managedPackageVersion='5.1.0', nativeAbi='1', runtimeVersion=RUNTIME, dynamicCodeSupported='false', dynamicCodeCompiled='false', externalClrLoaded='false', pngPixelsExact='true', pngBytes='71', videoFrames='3', videoEof='true', videoBackend='CV_MJPEG', dnn='OpenCV-CPU-identity-values-exact' if inputs['profile'] == 'full' else 'entrypoint-absent', dnnInferenceCount='2' if inputs['profile'] == 'full' else '0')
    require(all(fields.get(k) == v for k, v in expected.items()) and int(fields['videoMaxError']) <= 5, 'NativeAOT numerical results differ')
    require(len(set(loaded)) == (18 if inputs['profile'] == 'full' else 7) and all(Path(p).parent == application for p in loaded), 'Loaded native AOT closure differs')
    stderr = (out / 'execute.stderr.log').read_bytes()
    warning = rb'\[ WARN:0@[0-9.]+\] global net_impl_backend.cpp:388 setPreferableTarget Targets are not supported by the new graph engine for now\n'
    require(not stderr if inputs['profile'] == 'mini' else re.fullmatch(warning, stderr) is not None, 'Unexpected native diagnostic')
    require(row(out / 'three-frames.avi', out)['sha256'] == fields['videoSha256'], 'NativeAOT AVI artifact differs')
    save(out / 'consumer.json', dict(schemaVersion=1, status='verified-local-alpine-security-aot-execution', profile=inputs['profile'], results=fields, loadedNativeFiles=loaded, publishedFiles=manifest(application), environment=dict(osRelease=Path('/etc/os-release').read_text(), architecture='x86_64', forbiddenTools=absent, producerPathsAbsent=True, loaderOverridesAbsent=True), stdout=row(out / 'execute.stdout.log', out), stderr=row(out / 'execute.stderr.log', out), video=row(out / 'three-frames.avi', out), exitCode=0))
    (out / 'mountinfo.log').write_bytes(Path('/proc/self/mountinfo').read_bytes())
    print('ALPINE_SECURITY_AOT_EXECUTE_OK profile=' + inputs['profile'] + ' dotnet=false jit=false', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', choices=['build', 'consume'])
    parser.add_argument('--kit', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    options = parser.parse_args()
    (build if options.mode == 'build' else consume)(options)
