"""Consume the local Alpine Mini security candidate from an isolated input kit."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import xml.etree.ElementTree as ET
import zipfile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def row(path, root):
    raw = path.read_bytes()
    return dict(path=path.relative_to(root).as_posix(), bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest())


def tool(command, prefix, cwd=None, env=None, limits=None):
    result = subprocess.run([str(p) for p in command], cwd=cwd, env=env, capture_output=True, timeout=15 if limits else 300, preexec_fn=limits)
    prefix.with_suffix('.stdout.log').write_bytes(result.stdout)
    prefix.with_suffix('.stderr.log').write_bytes(result.stderr)
    require(result.returncode == 0, 'Command failed: ' + ' '.join(map(str, command)) + '\n' + (result.stdout + result.stderr).decode(errors='replace')[-4000:])
    return result.stdout.decode()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository', type=Path, required=True)
    parser.add_argument('--input', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    repo, feed, out = args.repository.resolve(), args.input.resolve(), args.output.resolve()
    require(not out.exists(), 'A fresh consumer output is required')
    require('ID=alpine' in Path('/etc/os-release').read_text(), 'Alpine userspace required')
    require(not any(shutil.which(t) for t in ['gcc', 'g++', 'cc', 'c++', 'clang', 'clang++', 'cmake', 'ninja']), 'Consumer contains native compilers')
    require(not any(os.environ.get(k) for k in ['LD_LIBRARY_PATH', 'LD_PRELOAD', 'LD_AUDIT', 'OPENCV_RUNTIME_ROOT']), 'Consumer has loader overrides')
    require(not Path('/workspace/opencv-source').exists(), 'Producer sources are mounted')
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
    require(len(packages) == 2, 'One managed and one Alpine Mini package required')
    package_map = {}
    native = {}
    for path in packages:
        with zipfile.ZipFile(path) as archive:
            require(archive.testzip() is None, 'Package CRC differs')
            spec = ET.fromstring(archive.read(next(n for n in archive.namelist() if n.endswith('.nuspec'))))
            metadata = next(e for e in spec if e.tag.rsplit('}', 1)[-1] == 'metadata')
            values = {e.tag.rsplit('}', 1)[-1]: e.text for e in metadata}
            require(values['version'] == '5.1.0', 'Package version differs')
            package_map[values['id']] = path
            for name in archive.namelist():
                if name.startswith('runtimes/alpine.3.23-x64/native/') and not name.endswith('/'):
                    native[Path(name).name] = hashlib.sha256(archive.read(name)).hexdigest()
    require(set(package_map) == {'JYPPX.OpenCV.CSharp.API', 'JYPPX.OpenCV.runtime.alpine.3.23-x64.mini'} and len(native) == 19, 'Alpine Mini native package identity differs')
    sdk_lines = subprocess.check_output(['dotnet', '--list-sdks']).decode().splitlines()
    runtime_lines = subprocess.check_output(['dotnet', '--list-runtimes']).decode().splitlines()
    (out / 'toolchain.log').write_text('\n'.join(sdk_lines + runtime_lines) + '\n', encoding='utf-8')
    runs = []
    for major in [8, 10]:
        tfm = f'net{major}.0'
        sdks = [line.split(' ', 1)[0] for line in sdk_lines if line.startswith(str(major) + '.')]
        runtimes = [line.split(' ')[1] for line in runtime_lines if line.startswith('Microsoft.NETCore.App ' + str(major) + '.')]
        require(sdks and runtimes, 'Matching .NET SDK and runtime required')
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
            require(versions, 'Installed targeting pack required')
            version = sorted(versions, key=lambda v: tuple(map(int, v.split('.'))))[-1]
            overrides.append(f'<KnownFrameworkReference Update="{ref.get("Include")}"><TargetingPackVersion Condition="\'%(KnownFrameworkReference.TargetFramework)\' == \'{tfm}\'">{version}</TargetingPackVersion></KnownFrameworkReference>')
        (run / 'Directory.Build.targets').write_text('<Project><ItemGroup>' + ''.join(overrides) + '</ItemGroup></Project>\n', encoding='utf-8')
        graph = json.loads((repo / 'packaging/runtime/runtime-distro-rid-graph.json').read_bytes())
        require('alpine.3.23-x64' not in graph['runtimes'], 'Expected an isolated candidate RID projection')
        graph['runtimes']['alpine.3.23-x64'] = {'#import': ['linux-musl-x64']}
        (run / 'runtime-distro-rid-graph.json').write_text(json.dumps(graph, indent=2) + '\n', encoding='utf-8')
        project = (repo / 'tools/LinuxPackageModuleSmoke/consumer.csproj.in').read_text().replace('__TFM__', tfm).replace('__RUNTIME_VERSION__', runtime).replace('__RUNTIME_PACKAGE__', 'JYPPX.OpenCV.runtime.alpine.3.23-x64.mini')
        project = project.replace('<RuntimeIdentifier>linux-x64</RuntimeIdentifier>', '<RuntimeIdentifier>alpine.3.23-x64</RuntimeIdentifier>\n    <UseRidGraph>true</UseRidGraph>\n    <RuntimeIdentifierGraphPath>' + str(run / 'runtime-distro-rid-graph.json') + '</RuntimeIdentifierGraphPath>\n    <CheckEolTargetFramework>false</CheckEolTargetFramework>')
        (run / 'Consumer.csproj').write_text(project, encoding='utf-8')
        shutil.copy2(repo / 'tools/LinuxPackageModuleSmoke/Program.cs', run / 'Program.cs')
        shutil.copy2(repo / 'tests/OpenCvSharp.Tests/Dnn/Fixtures/identity-opset13.onnx.base64', run / 'identity-opset13.onnx.base64')
        (run / 'global.json').write_text(json.dumps(dict(sdk=dict(version=sdk, rollForward='disable'))) + '\n', encoding='utf-8')
        (run / 'NuGet.Config').write_text('<configuration><packageSources><clear/><add key="local" value="' + str(feed / 'packages') + '"/><add key="nuget.org" value="https://api.nuget.org/v3/index.json"/></packageSources></configuration>\n', encoding='utf-8')
        env = dict(os.environ, NUGET_PACKAGES=str(run / 'cache'), DOTNET_CLI_TELEMETRY_OPTOUT='1', DOTNET_NOLOGO='1', DOTNET_MULTILEVEL_LOOKUP='0')
        tool(['dotnet', 'restore', 'Consumer.csproj', '--configfile', 'NuGet.Config'], run / 'restore', cwd=run, env=env)
        tool(['dotnet', 'publish', 'Consumer.csproj', '-c', 'Release', '--no-restore', '-o', 'published'], run / 'publish', cwd=run, env=env)
        text = tool(['dotnet', run / 'published/Consumer.dll', 'mini', run / 'results'], run / 'execute', cwd=run, env=env)
        consumer = json.loads(text)
        require(consumer['profile'] == 'mini' and len(consumer['nativeFiles']) == 19 and len(consumer['loadedOpenCvPaths']) == 7, 'Executed Mini native closure differs')
        require(not (run / 'execute.stderr.log').read_bytes(), 'Unexpected native diagnostic')
        (run / 'consumer.json').write_text(json.dumps(consumer, indent=2) + '\n', encoding='utf-8')
        for name, digest in native.items():
            require(hashlib.sha256((run / 'published' / name).read_bytes()).hexdigest() == digest, 'Published native bytes differ: ' + name)
        for package_id, package_path in package_map.items():
            cached = run / 'cache' / package_id.lower() / '5.1.0' / (package_id.lower() + '.5.1.0.nupkg')
            require(cached.read_bytes() == package_path.read_bytes(), 'Restored package bytes differ')
        runs.append(dict(tfm=tfm, sdk=sdk, runtime=runtime, profile='mini', nativeFiles=19, consumer=row(run / 'consumer.json', out), publishedFiles=[row(p, out) for p in sorted((run / 'published').iterdir()) if p.is_file()]))
    record = dict(schemaVersion=1, status='verified-local-alpine-mini-package-consumers', rid='alpine.3.23-x64', profile='mini', packageConsumers=2, packages=[row(p, feed) for p in packages], runs=runs, limits=dict(hostedValidated=False, publicationAllowed=False, upstreamRebuilt=False, aotValidated=False, completeThirdPartyReview=False))
    (out / 'consumer.json').write_text(json.dumps(record, indent=2) + '\n', encoding='utf-8')
    print('ALPINE_51_MINI_CONSUMERS_OK frameworks=net8.0,net10.0 native_files=19 dnn_omitted=true', flush=True)


if __name__ == '__main__':
    main()
