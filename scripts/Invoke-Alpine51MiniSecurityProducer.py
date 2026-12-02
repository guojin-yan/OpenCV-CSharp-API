"""Build the Mini wrapper against the retained, remediated Alpine Full installation.

This does not rebuild upstream OpenCV. The two source commits and the shared
upstream library bytes remain separate, explicit measurements.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess


BASE = 'a72083fc1df63ab5dca40254ec2909b3f7219ba2'
PARENT = '0511a204b3a67bff8199732a462f02a1e7deb551'
RID = 'alpine.3.23-x64'
MODULES = ['core', 'imgproc', 'imgcodecs', 'videoio', 'geometry', 'flann']


def require(condition, message):
    if not condition:
        raise ValueError(message)


def row(raw, name):
    return dict(path=name, bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest())


def save(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2) + '\n', encoding='utf-8', newline='\n')


def command(args, prefix, cwd=None):
    result = subprocess.run([str(v) for v in args], cwd=cwd, capture_output=True, timeout=600)
    prefix.with_suffix('.stdout.log').write_bytes(result.stdout)
    prefix.with_suffix('.stderr.log').write_bytes(result.stderr)
    require(result.returncode == 0, 'Command failed: ' + str(args) + '\n' + (result.stdout + result.stderr).decode(errors='replace')[-4000:])
    return result.stdout


def git(repo, *args):
    return subprocess.check_output(['git', '-C', str(repo), *args]).decode().strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository', type=Path, required=True)
    parser.add_argument('--full-input', type=Path, required=True)
    parser.add_argument('--install', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    repo, full, install, out = [p.resolve() for p in [args.repository, args.full_input, args.install, args.output]]
    require(git(repo, 'rev-parse', 'HEAD') == BASE and not git(repo, 'status', '--porcelain'), 'A clean, exact wrapper source checkout is required')
    require('ID=alpine' in Path('/etc/os-release').read_text() and subprocess.check_output(['uname', '-m']).strip() == b'x86_64', 'Native Alpine x64 required')
    require(not out.exists(), 'Preserve existing measurements; a fresh output directory is required')
    out.mkdir(parents=True)
    original = json.loads((full / 'runtime-input.provenance.json').read_bytes())
    require(original['RuntimeProfile'] == 'full' and original['Rid'] == RID and git(repo.parent / 'OpenCV-CSharp-API', 'rev-parse', 'HEAD') == PARENT, 'Retained upstream producer identity differs')
    upstream = out / 'shared-upstream'
    upstream.mkdir()
    shared = []
    for module in MODULES:
        for suffix in ['so', 'so.501', 'so.5.1.0']:
            name = 'libopencv_' + module + '.' + suffix
            raw = (full / 'opencv-runtime' / name).read_bytes()
            require(raw == (install / 'lib' / name).read_bytes(), 'Shared Full installation bytes differ: ' + name)
            (upstream / name).write_bytes(raw)
            shared.append(row(raw, name))
    build = out / 'wrapper'
    configure = ['cmake', '-S', repo / 'src/OpenCvSharp.Native', '-B', build, '-G', 'Ninja', '-DCMAKE_BUILD_TYPE=Release', '-DOPENCV_VERSION=5.1.0', '-DOPENCV_CSHARP_OPENCV_DIR=' + str(install / 'lib/cmake/opencv5'), '-DOPENCV_CSHARP_OPENCV_BUILD_LIST=' + ','.join(MODULES), '-DOPENCV_CSHARP_RUNTIME_PROFILE=mini']
    command(configure, out / 'configure', repo)
    command(['cmake', '--build', build, '--config', 'Release', '--parallel', '2'], out / 'compile', repo)
    ctest = command(['ctest', '--test-dir', build, '-C', 'Release', '--output-on-failure'], out / 'ctest', repo)
    require(b'100% tests passed, 0 tests failed out of 3' in ctest, 'Native CTests differ')
    wrapper = build / 'libJYPPX.OpenCV.Native.so'
    exports = command(['nm', '-D', '--defined-only', wrapper], out / 'exports')
    actual = sorted(re.findall(rb'\b(jyppx_[A-Za-z0-9_]+)$', exports, re.M))
    manifest = (repo / 'src/OpenCvSharp.Native/generated/native_abi_mini_manifest.txt').read_bytes()
    expected = sorted(re.findall(rb'^(jyppx_[A-Za-z0-9_]+)\b', manifest, re.M))
    require(len(expected) == 527 and actual == expected, 'Mini ABI export set differs')
    (upstream / wrapper.name).write_bytes(wrapper.read_bytes())
    audits = {}
    for path in sorted(upstream.iterdir()):
        dynamic = command(['readelf', '-d', path], out / ('dynamic-' + path.name))
        versions = command(['readelf', '--version-info', path], out / ('versions-' + path.name))
        require(b'$ORIGIN' in dynamic and not any(v in dynamic + versions for v in [b'/workspace', b'GLIBC_', b'libc.so.6', b'libopencv_dnn', b'libprotobuf', b'libgtk', b'libQt', b'libavcodec']), 'Mini ELF closure differs: ' + path.name)
        audits[path.name] = dict(needed=re.findall(rb'\(NEEDED\).*\[([^]]+)\]', dynamic))
    needed = [v.decode() for v in audits[wrapper.name]['needed'] if v.startswith(b'libopencv_')]
    require(sorted(needed) == sorted('libopencv_' + v + '.so.501' for v in MODULES), 'Mini direct OpenCV closure differs')
    command(['ldd', upstream / wrapper.name], out / 'staged-wrapper-ldd')
    rules = (build / 'CMakeFiles/rules.ninja').read_bytes()
    rule_names = re.findall(rb'^rule (CXX_COMPILER__[^\s]+)$', rules, re.M)
    require(rule_names, 'Actual Samu C++ compiler rules are required')
    database = json.loads(command(['ninja', '-t', 'compdb', *[n.decode() for n in rule_names]], out / 'compile-commands', build))
    require(len([c for c in database if 'JYPPX.OpenCV.Native.dir/' in c['command']]) == 9, 'Actual Mini C++ compilation count differs')
    command(['ninja', '-t', 'commands', wrapper.name], out / 'link-commands', build)
    # Preserve the original upstream metadata while measuring the new wrapper.
    # The build record below records upstream reuse and both actual commits.
    names = ['HostedDistro', 'HostedDistroVersion', 'HostedArchitecture', 'HostedPackageArchitecture', 'HostedLibc', 'HostedCpuModel', 'HostedMemoryBytes', 'HostedDiskAvailableBytes', 'HostedProcessArchitecture', 'CMakeVersion', 'CMakeGenerator', 'BuildConfiguration', 'CompilerPath', 'CompilerVersion', 'AssemblerVersion', 'NinjaVersion', 'OpenCvCMakeArguments', 'OpenCvCpuConfiguration', 'ContainerImage', 'ContainerImageId', 'ContainerImageDigest', 'ContainerDistro', 'ContainerDistroVersion', 'ContainerArchitecture', 'ContainerPackageArchitecture', 'ContainerLibc', 'PowerShellVersion', 'PowerShellArchiveSha256', 'OpenCvSourcePatchEvidence']
    params = {name: original[name] for name in names}
    params.update(Rid=RID, RuntimeProfile='mini', OpenCvVersion='5.1.0', NativeRuntimeDir=str(build), OpenCvRuntimeDir=str(upstream), OpenCvSourceDir='/workspace/opencv-source/opencv-5.1.0', OpenCvInstallDir=str(install), DotNetVersion='10.0.401', NativeWrapperSourceCount='9', NativeAbiFunctionCount='527', OutputRoot=str(out / 'runtime-input-parent'), RuntimePackageMatrix=str(repo / 'packaging/runtime/runtime-lifecycle-refresh-matrix.json'))
    profile = json.loads(command(['pwsh', '-NoProfile', '-File', repo / 'scripts/Get-NativeRuntimeProfileEvidence.ps1', '-RuntimeProfile', 'mini'], out / 'profile', repo))
    params['NativeWrapperSources'] = json.dumps(profile['Sources'], separators=(',', ':'))
    params['ElfAuditEvidence'] = 'ALPINE_MINI_51_ELF_OK canonical=7 native_files=19 direct_opencv=6 abi=527 upstream_reused=true'
    save(out / 'runtime-input-arguments.json', params)
    ps = "$ErrorActionPreference='Stop'\n$params=Get-Content -LiteralPath $args[0] -Raw | ConvertFrom-Json -AsHashtable\n& $args[1] @params\n"
    (out / 'generate-input.ps1').write_text(ps, encoding='utf-8')
    command(['pwsh', '-NoProfile', '-File', out / 'generate-input.ps1', out / 'runtime-input-arguments.json', repo / 'scripts/New-RuntimeInputArtifact.ps1'], out / 'runtime-input', repo)
    artifact = out / ('runtime-input-parent/' + RID + '-mini')
    native = {p.name: row(p.read_bytes(), p.name) for subdir in ['native-wrapper', 'opencv-runtime'] for p in (artifact / subdir).iterdir() if p.is_file()}
    require(len(native) == 19, 'Mini runtime artifact file count differs')
    source_paths = ['Directory.Build.props', 'scripts/New-RuntimeInputArtifact.ps1', 'scripts/Get-NativeRuntimeProfileEvidence.ps1', 'packaging/runtime/runtime-lifecycle-refresh-matrix.json'] + git(repo, 'ls-files', 'src/OpenCvSharp.Native').splitlines()
    require(not git(repo, 'status', '--porcelain'), 'Wrapper checkout changed during compilation')
    save(out / 'build.json', dict(schemaVersion=1, status='verified-local-alpine-mini-wrapper-shared-upstream', sourceCommit=BASE, upstreamProducerCommit=PARENT, upstreamRebuilt=False, profile='mini', rid=RID, nativeCtests=3, wrapperSources=9, nativeAbiExports=527, sharedUpstreamFiles=sorted(shared, key=lambda r: r['path']), nativeFiles=[native[n] for n in sorted(native)], sourceInputs=[row((repo / p).read_bytes().replace(b'\r\n', b'\n'), p) for p in sorted(source_paths)], producer=row(Path(__file__).read_bytes().replace(b'\r\n', b'\n'), 'scripts/Invoke-Alpine51MiniSecurityProducer.py'), configureArguments=[str(v) for v in configure]))
    shutil.copy2(full / 'runtime-input.provenance.json', out / 'parent-full-runtime-input.provenance.json')
    print('ALPINE_51_MINI_PRODUCER_OK ctests=3 wrapper_sources=9 abi=527 native_files=19 upstream_rebuilt=false', flush=True)


if __name__ == '__main__':
    main()
