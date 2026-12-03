"""Retain same-run Android x64/x86 package, APK and emulator evidence.

The NDK probe runs on the Android target. Host execution is never substituted.
"""
import argparse
import base64
import json
import os
from pathlib import Path
import re
import runpy
import shlex
import subprocess
import time

import Linux51Security as s
import Android51Elf as e

OPENCV = 'e4f78fbcf1a773fbed69e14500e8b734963eb585'
CONTRIB = 'b67a855188a3d683813731010f6d39ac614733a4'
NDK = '28.2.13676358'
APP = 'io.github.guojinyan.opencvcsharp.smoke'
LIMITS = dict(publicationAllowed=False, activeIdentityPromoted=False,
              physicalDeviceValidated=False, armValidated=False, x86Validated=False,
              nativeAotValidated=False, completeThirdPartyReview=False,
              allRidsRemediated=False, finalReleaseSbomApproved=False)


def command(args, *, cwd=None, output=None, timeout=120):
    args = [str(a) for a in args]
    result = subprocess.run(args, cwd=cwd, capture_output=True, timeout=timeout)
    if output is not None:
        output.parent.mkdir(parents=True, exist_ok=True)
        output.with_suffix('.stdout.log').write_bytes(result.stdout)
        output.with_suffix('.stderr.log').write_bytes(result.stderr)
        s.save(output.with_suffix('.command.json'), dict(args=args, exitCode=result.returncode))
    s.require(result.returncode == 0, 'Command failed: ' + repr(args) + '\n' +
              (result.stdout + result.stderr).decode(errors='replace')[-5000:])
    return result.stdout


def text(*args, **kwargs):
    return command(args, **kwargs).decode().strip()


def ndk_tools():
    root = Path(os.environ['ANDROID_NDK_ROOT'])
    s.require(re.search(r'^Pkg.Revision\s*=\s*' + re.escape(NDK) + r'\s*$',
                        (root / 'source.properties').read_text(), re.M), 'NDK revision differs')
    return root / 'toolchains/llvm/prebuilt/linux-x86_64/bin'


def source_commit(repo):
    commit = text('git', '-C', repo, 'rev-parse', 'HEAD')
    s.require(os.environ['GITHUB_SHA'] == commit and os.environ['GITHUB_RUN_ID'].isdigit(),
              'Actual GitHub source commit/run required')
    return commit


def one(paths):
    paths = list(paths)
    s.require(len(paths) == 1, 'Expected exactly one path: ' + repr(paths))
    return paths[0]


def log_value(pattern, logs):
    values = set(re.findall(pattern, logs))
    s.require(len(values) == 1, 'Android log evidence is missing or conflicting')
    return values.pop()


def build_inputs(repo, out, profile, rid='android-x64'):
    spec = e.target(rid)
    target = out / 'build-inputs'
    s.require(not target.exists(), 'Keep existing build evidence')
    target.mkdir(parents=True)
    source = repo.parent / 'opencv-source/opencv-5.1.0'
    build = repo.parent / ('artifacts/opencv-build/opencv-5.1.0-' + rid)
    install = repo.parent / ('artifacts/opencv-install/opencv-5.1.0-' + rid)
    inputs = repo / ('artifacts/runtime-inputs/' + rid + '-' + profile)
    s.require(text('git', '-C', source, 'rev-parse', 'HEAD') == OPENCV, 'Official OpenCV commit differs')
    s.require(text('dotnet', '--version') == '10.0.401', 'Exact isolated .NET SDK required')
    files = {'source/opencv.diff': command(['git', '-C', source, 'diff', '--binary']),
             'source/ndk.properties': (Path(os.environ['ANDROID_NDK_ROOT']) / 'source.properties').read_bytes(),
             'source/CMakeCache.txt': (build / 'CMakeCache.txt').read_bytes(),
             'source/wrapper-CMakeCache.txt': (repo / ('build/native-' + rid + '-' + profile) / 'CMakeCache.txt').read_bytes(),
             'source/runtime-input.provenance.json': (inputs / 'runtime-input.provenance.json').read_bytes()}
    for name in ['scripts/Android51Preview.py', 'scripts/Android51Elf.py', 'scripts/Linux51Security.py',
                 'scripts/Collect-HostedFedora51SecurityBuild.py', 'scripts/Build-AndroidRuntimeInput.ps1',
                 'scripts/Build-OpenCV.ps1', 'scripts/Apply-OpenCvSourcePatches.ps1',
                 'scripts/Apply-Protobuf51SecurityPatch.ps1', 'tools/ProtobufMessageSetProbe/Program.cpp',
                 'samples/AndroidSmoke/MainActivity.cs', 'samples/AndroidSmoke/AndroidSmoke.csproj',
                 '.github/workflows/runtime-input.yml']:
        files['executed/' + name] = (repo / name).read_bytes()
    modified = text('git', '-C', source, 'diff', '--name-only').splitlines()
    expected = sorted(['3rdparty/protobuf/src/google/protobuf/' + p for p in s.FIXED] +
                      ['modules/photo/src/ccm/ccm.cpp'])
    s.require(sorted(modified) == expected, 'Reviewed default patch set differs')
    for name, digest in s.FIXED.items():
        raw = (source / '3rdparty/protobuf/src/google/protobuf' / name).read_bytes()
        s.require(s.sha(raw.replace(b'\r\n', b'\n')) == digest, 'Protobuf fix differs: ' + name)
        files['fixed/' + name] = raw
    record = dict(schemaVersion=1, sourceCommit=source_commit(repo), runId=os.environ['GITHUB_RUN_ID'],
                  profile=profile, rid=rid, upstreamCommit=OPENCV, contribCommit=None,
                  protobufObjects=0, deviceProbeExecuted=False, limits=scope_limits(rid))
    if profile == 'full':
        contrib = repo.parent / 'opencv-source/opencv_contrib-5.1.0'
        s.require(text('git', '-C', contrib, 'rev-parse', 'HEAD') == CONTRIB and
                  not text('git', '-C', contrib, 'status', '--porcelain'), 'Official contrib commit/clean source differs')
        record['contribCommit'] = CONTRIB
        library = one((build / '3rdparty').rglob('liblibprotobuf.a'))
        files['library/liblibprotobuf.a'] = library.read_bytes()
        members = e.archive_objects(files['library/liblibprotobuf.a'], rid)
        rules = (build / 'CMakeFiles/rules.ninja').read_bytes()
        rule = one(re.findall(rb'^rule (CXX_COMPILER__libprotobuf_[^\s]+)$', rules, re.M)).decode()
        database = json.loads(text('ninja', '-t', 'compdb', rule, cwd=build))
        files['tracking/compile_commands.json'] = (json.dumps(database, indent=2) + '\n').encode()
        files['tracking/rules.ninja'] = rules
        files['tracking/ninja.deps'] = (build / '.ninja_deps').read_bytes()
        reader = runpy.run_path(str(repo / 'scripts/Collect-HostedFedora51SecurityBuild.py'))['ninja_dependencies']
        dependencies = reader(files['tracking/ninja.deps'])
        compiles = []
        for name, header in [('wire_format.cc', None), ('extension_set.cc', 'extension_set_inl.h'),
                             ('wire_format_lite.cc', 'wire_format_lite.h')]:
            entry = one(c for c in database if Path(c['file']).name == name and '/protobuf/' in c['file'])
            tokens = shlex.split(entry['command'])
            obj = Path(entry['directory']) / tokens[tokens.index('-o') + 1]
            s.require(obj.read_bytes() == members[obj.name], 'Actual archive object differs')
            deps = dependencies[obj.relative_to(build).as_posix()]
            s.require(entry['file'] in deps and (header is None or any(Path(p).name == header for p in deps)),
                      'Fixed source/header was not compiled')
            files['tracking/' + name + '.deps.log'] = ('\n'.join(deps) + '\n').encode()
            compiles.append(dict(source=entry['file'], object=obj.name, fixedHeader=header, command=entry['command']))
        built = one(build.rglob('libopencv_dnn.so'))
        installed = install / ('sdk/native/libs/' + spec['abi'] + '/libopencv_dnn.so')
        files['dnn/built.so'], files['dnn/installed.so'] = built.read_bytes(), installed.read_bytes()
        before, after = (e.sections(files['dnn/' + n + '.so'], rid) for n in ['built', 'installed'])
        for name in ['.text', '.rodata', '.data', '.eh_frame']:
            s.require(before[name] == after[name], 'Installed DNN section differs: ' + name)
        links = text('ninja', '-t', 'commands', built.relative_to(build), cwd=build)
        files['tracking/dnn.commands.log'] = (links + '\n').encode()
        link = one(shlex.split(line) for line in links.splitlines() if '-o ' + built.relative_to(build).as_posix() in line)
        s.require(library.relative_to(build).as_posix() in link, 'Actual DNN link omitted Protobuf')
        compiler = ndk_tools() / spec['compiler']
        probe = target / 'probe'
        args = [compiler, '-std=c++17', '-O2', '-pthread', '-static-libstdc++',
                '-I', source / '3rdparty/protobuf/src', repo / 'tools/ProtobufMessageSetProbe/Program.cpp',
                library, '-llog', '-ldl', '-o', probe]
        command(args, output=target / 'compile', timeout=180)
        s.require(e.elf(probe.read_bytes(), rid) == 3, 'Android PIE probe required')
        files['probe/probe'] = probe.read_bytes()
        files['probe/compiler.version.log'] = command([compiler, '--version'])
        record.update(protobufObjects=len(members), fixedSourceCompiles=compiles,
                      probeCompileCommand=[str(a) for a in args], compiler=s.file_row(compiler.resolve(), ndk_tools().parent))
    archive = s.zip_bytes(files)
    (target / 'build-inputs.zip').write_bytes(archive)
    record.update(archive=s.row(archive, 'build-inputs.zip'), files=[s.row(b, p) for p, b in sorted(files.items())])
    s.save(target / 'build.json', record)
    print('ANDROID_51_BUILD_INPUTS_OK profile=' + profile + ' device_probe_executed=false', flush=True)


def validate_package_apk(package_files, apk_files, profile, rid='android-x64'):
    spec = e.target(rid)
    prefix = 'runtimes/' + rid + '/native/'
    native = {Path(n).name: b for n, b in package_files.items() if n.startswith(prefix)}
    s.require(len(native) == (18 if profile == 'full' else 7), 'Android native package file count differs')
    for name, raw in native.items():
        s.require(e.elf(raw, rid) == 3 and name.endswith('.so'), 'Matching Android shared library required')
        s.require(apk_files.get('lib/' + spec['abi'] + '/' + name) == raw, 'APK native bytes differ from same-run package: ' + name)
    return native


def apk_inputs(repo, out, profile, apk, rid='android-x64'):
    spec = e.target(rid)
    root = out / 'packages'
    package_id = 'JYPPX.OpenCV.runtime.' + rid + ('.mini' if profile == 'mini' else '')
    package = one(root.glob(package_id + '.*.nupkg'))
    managed = one(root.glob('JYPPX.OpenCV.CSharp.API.*.nupkg'))
    package_files = s.unzip(package.read_bytes())
    apk_files = s.unzip(apk.read_bytes())
    native = validate_package_apk(package_files, apk_files, profile, rid)
    cache = out / 'consumer-packages'
    for original in [package, managed]:
        restored = one(cache.rglob(original.name.lower()))
        s.require(restored.read_bytes() == original.read_bytes(), 'Restored package differs from same-run original')
    proof = out / 'apk-inputs'
    proof.mkdir()
    native_rows = []
    allowed_system = {'libc.so', 'libm.so', 'libdl.so', 'liblog.so', 'libz.so', 'libandroid.so',
                      'libjnigraphics.so', 'libmediandk.so', 'libcamera2ndk.so', 'libvulkan.so'}
    for name, raw in sorted(native.items()):
        packaged = 'lib/' + spec['abi'] + '/' + name
        s.require(apk_files.get(packaged) == raw, 'APK native bytes differ from same-run package: ' + name)
        restored = one(cache.glob(package_id.lower() + '/*/runtimes/' + rid + '/native/' + name))
        s.require(restored.read_bytes() == raw, 'Restored native library differs: ' + name)
        s.require(e.elf(raw, rid) == 3, 'Matching Android shared library required')
        dynamic = command([ndk_tools() / 'llvm-readelf', '-dW', restored])
        needed = re.findall(rb'\(NEEDED\).*?\[([^]]+)\]', dynamic)
        s.require(all(n.decode() in native or n.decode() in allowed_system for n in needed), 'Unexpected Android dependency')
        s.require(not re.search(rb'\((?:RPATH|RUNPATH)\)', dynamic), 'Android package has loader path override')
        headers = command([ndk_tools() / 'llvm-readelf', '-lW', restored])
        aligns = [int(a, 16) for a in re.findall(rb'^\s*LOAD\s+.*?\s+(0x[0-9a-fA-F]+)\s*$', headers, re.M)]
        s.require(aligns and min(aligns) >= 16384, 'Android ELF alignment differs')
        (proof / (name + '.elf.log')).write_bytes(dynamic + b'\n' + headers)
        native_rows.append(dict(**s.row(raw, packaged), needed=[n.decode() for n in needed], loadAlignments=aligns))
    wrapper = one(cache.glob(package_id.lower() + '/*/runtimes/' + rid + '/native/libJYPPX.OpenCV.Native.so'))
    symbols = command([ndk_tools() / 'llvm-nm', '-D', '--defined-only', wrapper])
    actual = {line.split()[-1] for line in symbols.decode().splitlines() if line.split()[-1].startswith('jyppx_ocv_')}
    manifest = repo / ('src/OpenCvSharp.Native/generated/native_abi' + ('_mini' if profile == 'mini' else '') + '_manifest.txt')
    section = manifest.read_text().split('[functions]\n', 1)[1].split('\n[', 1)[0]
    expected = {line.split('|')[0] for line in section.splitlines() if line and not line.startswith('#')}
    s.require(actual == expected and len(actual) == (2669 if profile == 'full' else 527), 'Android native ABI exports differ')
    (proof / 'exports.log').write_bytes(symbols)
    for label, args in [('dotnet', ['dotnet', '--info']), ('workload', ['dotnet', 'workload', '--info']),
                        ('java', ['java', '-version'])]:
        command(args, output=proof / label)
    s.save(proof / 'apk.json', dict(schemaVersion=1, sourceCommit=source_commit(repo), runId=os.environ['GITHUB_RUN_ID'],
           rid=rid, profile=profile, apk=s.row(apk.read_bytes(), apk.name),
           packages=[s.file_row(p, root) for p in [managed, package]],
           nativeFiles=native_rows, nativeAbi=1, exports=len(actual), limits=scope_limits(rid)))
    print('ANDROID_51_APK_BYTES_OK profile=' + profile + ' native_files=' + str(len(native)), flush=True)


def emulator(repo, out, profile, apk, rid='android-x64'):
    spec = e.target(rid)
    proof = out / 'emulator-evidence'
    proof.mkdir()
    adb = Path(os.environ['ANDROID_HOME']) / 'platform-tools/adb'
    def device(*args, label=None):
        return command([adb, *args], output=proof / label if label else None, timeout=45)
    abi = device('shell', 'getprop', 'ro.product.cpu.abi', label='abi').decode().strip()
    api = device('shell', 'getprop', 'ro.build.version.sdk', label='api').decode().strip()
    s.require(abi == spec['abi'] and api == str(spec['api']), 'ABI-matched Android target required')
    device('shell', 'getprop', label='properties')
    device('shell', 'uname', '-a', label='uname')
    device('version', label='adb-version')
    device('shell', 'getconf', 'PAGE_SIZE', label='page-size')
    package_path = device('shell', 'pm', 'path', APP, label='installed-path').decode().strip()
    s.require(package_path.startswith('package:/data/app/') and '\n' not in package_path, 'One installed APK required')
    installed = proof / 'installed.apk'
    device('pull', package_path.removeprefix('package:'), str(installed), label='pull-apk')
    s.require(installed.read_bytes() == apk.read_bytes(), 'Installed APK differs from audited original')
    image = Path(os.environ['ANDROID_HOME']) / ('system-images/android-' + api + '/default/' + abi)
    for name in ['source.properties', 'package.xml']:
        (proof / ('system-image-' + name)).write_bytes((image / name).read_bytes())
    rows = []
    for phase in ['connected', 'disconnected']:
        if phase == 'disconnected':
            if spec['api'] >= 30:
                device('shell', 'cmd', 'connectivity', 'airplane-mode', 'enable', label='airplane')
            device('shell', 'svc', 'wifi', 'disable', label='wifi-disable')
            device('shell', 'svc', 'data', 'disable', label='data-disable')
            device('emu', 'gsm', 'data', 'off', label='gsm-off')
            for attempt in range(30):
                connectivity = device('shell', 'dumpsys', 'connectivity', label='disconnected-connectivity')
                if re.search(rb'Active default network:\s*none\b', connectivity):
                    break
                time.sleep(1)
            s.require(re.search(rb'Active default network:\s*none\b', connectivity), 'Android still has an active default network')
            device('shell', 'ip', 'route', label='disconnected-route')
        device('shell', 'am', 'force-stop', APP, label=phase + '-stop')
        device('logcat', '-c')
        device('shell', 'am', 'start', '-W', '-n', APP + '/' + APP + '.MainActivity', label=phase + '-start')
        summary = None
        for attempt in range(60):
            logs = device('logcat', '-d', '-v', 'brief', '-s', 'OpenCvSharpSmoke:I', '*:S')
            (proof / (phase + '-logcat.txt')).write_bytes(logs)
            match = re.search(rb'ANDROID_EVIDENCE (\{[^\r\n]+\})', logs)
            if match:
                summary = json.loads(log_value(rb'ANDROID_EVIDENCE (\{[^\r\n]+\})', logs))
                summary['nativePaths'] = sorted(set(p.decode() for p in re.findall(
                    rb'ANDROID_NATIVE_PATH ([^\r\n]+)', logs)))
                break
            s.require(b'FAIL ' not in logs, 'Android native application failed: ' + logs.decode(errors='replace'))
            time.sleep(2)
        validate_application(summary, profile, rid)
        png = base64.b64decode(log_value(rb'ANDROID_PNG ([^\r\n]+)', logs), validate=True)
        s.require(png.startswith(b'\x89PNG\r\n\x1a\n'), 'Actual PNG evidence required')
        (proof / (phase + '.png')).write_bytes(png)
        rows.append(dict(phase=phase, result=summary))
        if profile == 'full':
            probe = out / 'build-inputs/probe'
            device('push', str(probe), '/data/local/tmp/opencv51-probe', label=phase + '-push-probe')
            device('shell', 'chmod', '755', '/data/local/tmp/opencv51-probe')
            # Bionic's Scudo allocator reserves a large virtual address range;
            # the Linux host probe's 512 MiB limit cannot be copied to Android.
            result = device('shell', probe_command(rid), label=phase + '-protobuf')
            s.fixed_probe(json.loads(result))
    s.require(rows[0]['result'] == rows[1]['result'], 'Disconnected application result differs')
    if profile == 'full':
        s.require((proof / 'connected-protobuf.stdout.log').read_bytes() ==
                  (proof / 'disconnected-protobuf.stdout.log').read_bytes(), 'Disconnected Protobuf result differs')
    s.save(proof / 'emulator.json', dict(schemaVersion=1, sourceCommit=source_commit(repo), runId=os.environ['GITHUB_RUN_ID'],
           rid=rid, profile=profile, androidApi=int(api), abi=abi, execution='github-actions-android-emulator',
           installedApk=s.row(installed.read_bytes(), 'installed.apk'), runs=rows,
           deviceProbeCases=18 if profile == 'full' else 0, deviceProbeExecutions=2 if profile == 'full' else 0,
           deviceProbeAddressSpaceLimitBytes=spec['addressSpaceLimitBytes'] if profile == 'full' else None,
           deviceProbeCpuLimitSeconds=10 if profile == 'full' else None,
           deviceProbeTimeoutSeconds=45 if profile == 'full' else None,
           limits=scope_limits(rid)))
    print('ANDROID_51_EMULATOR_EVIDENCE_OK profile=' + profile + ' runs=2 disconnected=true', flush=True)


def validate_application(value, profile, rid='android-x64'):
    spec = e.target(rid)
    s.require(isinstance(value, dict) and value.get('version') == '5.1.0' and value.get('nativeAbi') == 1 and
              value.get('sum') == 448 and value.get('pngPixels') == 64, 'Android native/PNG result differs')
    paths = value.get('nativePaths', [])
    names = {Path(p).name for p in paths}
    s.require(len(paths) == len(names) == (18 if profile == 'full' else 7) and
              all(p.startswith('/data/app/') and '/lib/' + spec['abi'] + '/' in p for p in paths) and
              'libJYPPX.OpenCV.Native.so' in names and
              ('libopencv_dnn.so' in names) == (profile == 'full'), 'Loaded Android OpenCV paths/profile differ')


def scope_limits(rid):
    e.target(rid)
    return dict(LIMITS) if rid == 'android-x64' else {('x64Validated' if k == 'x86Validated' else k):v for k,v in LIMITS.items()}


def probe_command(rid):
    return 'set -eu; ulimit -v ' + str(e.target(rid)['addressSpaceLimitKiB']) + '; ulimit -t 10; exec /data/local/tmp/opencv51-probe'


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('phase', choices=['build', 'apk', 'emulator'])
    parser.add_argument('--repository', type=Path, required=True)
    parser.add_argument('--profile', choices=['full', 'mini'], required=True)
    parser.add_argument('--rid', choices=['android-x64', 'android-x86'], default='android-x64')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--apk', type=Path)
    args = parser.parse_args()
    repo, out = args.repository.resolve(), args.output.resolve()
    if args.phase == 'build':
        build_inputs(repo, out, args.profile, args.rid)
    else:
        s.require(args.apk and args.apk.is_file(), 'Actual consumer APK required')
        (apk_inputs if args.phase == 'apk' else emulator)(repo, out, args.profile, args.apk.resolve(), args.rid)


if __name__ == '__main__':
    main()
