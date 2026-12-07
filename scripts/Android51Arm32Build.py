"""Collect Android ARM32 cross-build and package/APK bytes without device claims."""
import argparse
import json
import os
from pathlib import Path
import re
import runpy
import shlex
import struct

import Linux51Security as s
from Android51Preview import (command, text, ndk_tools, source_commit, one, OPENCV, CONTRIB)

RID = 'android-arm'
LIMITS = dict.fromkeys(('publicationAllowed', 'activeIdentityPromoted', 'physicalDeviceValidated',
                       'matchingDeviceValidated', 'protobufProbeExecuted', 'nativeAotValidated',
                       'completeThirdPartyReview', 'allRidsRemediated', 'finalReleaseSbomApproved'), False)


def target_spec(rid):
    s.require(rid == RID, 'This collector only measures Android ARM32 cross-builds')
    return dict(rid=RID, abi='armeabi-v7a', compiler='armv7a-linux-androideabi24-clang++')


def scope_limits(rid):
    target_spec(rid)
    return dict(LIMITS)


def elf(raw, rid):
    target_spec(rid)
    s.require(len(raw) >= 52 and raw[:6] == b'\x7fELF\x01\x01', 'Android ARM32 ELF class/data differs')
    kind, machine, version = struct.unpack_from('<HHI', raw, 16)
    flags = struct.unpack_from('<I', raw, 36)[0]
    s.require(machine == 40 and version == 1 and flags & 0xff000000 == 0x05000000 and not flags & 0x400,
              'Android ARM32 EABI5 soft-float identity differs')
    return kind


def sections(raw, rid):
    elf(raw, rid)
    offset = struct.unpack_from('<I', raw, 32)[0]
    size, count, names_index = struct.unpack_from('<HHH', raw, 46)
    s.require(size == 40 and 0 < names_index < count and offset+size*count <= len(raw),
              'Invalid Android ELF section table')
    def section(index):
        return struct.unpack_from('<IIIIIIIIII', raw, offset+index*size)
    names = section(names_index)
    s.require(names[1] == 3 and names[4]+names[5] <= len(raw), 'Invalid Android ELF section names')
    strings = raw[names[4]:names[4]+names[5]]
    result = {}
    for index in range(count):
        entry = section(index)
        end = strings.find(b'\0', entry[0])
        s.require(0 <= entry[0] <= end, 'Invalid Android ELF section name')
        name = strings[entry[0]:end].decode()
        if entry[1] != 8:
            s.require(entry[4]+entry[5] <= len(raw), 'Truncated Android ELF section')
            s.require(name not in result, 'Duplicate Android ELF section name')
            result[name] = raw[entry[4]:entry[4]+entry[5]]
    return result


def archive_objects(raw, rid):
    s.require(raw.startswith(b'!<arch>\n'), 'Expected actual GNU ar archive')
    at, names, result = 8, b'', {}
    while at < len(raw):
        header = raw[at:at+60]
        s.require(len(header) == 60 and header[-2:] == b'`\n', 'Invalid Android ar member')
        size, name = int(header[48:58]), header[:16].rstrip()
        member = raw[at+60:at+60+size]
        s.require(len(member) == size, 'Truncated Android ar member')
        if name == b'//':
            names = member
        elif name not in (b'/', b'/SYM64/'):
            if name.startswith(b'/'):
                start = int(name[1:])
                name = names[start:names.index(b'/\n', start)]
            else:
                name = name.rstrip(b'/')
            decoded = name.decode()
            s.require(decoded not in result and elf(member, rid) == 1, 'Duplicate or wrong-architecture Android archive object')
            result[decoded] = member
        at += 60+size+(size % 2)
    s.require(at == len(raw) and len(result) == 42, 'Expected 42 actual Android Protobuf objects')
    return result


def build_inputs(repo, out, profile, rid='android-arm'):
    spec = target_spec(rid)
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
    for name in ['scripts/Android51Arm32Build.py', 'scripts/Android51Preview.py', 'scripts/Android51Elf.py',
                 'scripts/Test-Android51Arm32BuildWorkflow.py', 'scripts/Test-Android51Arm32BuildWorkflow.ps1',
                 'scripts/Linux51Security.py',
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
                  profile=profile, rid=rid, execution='hosted-cross-compile-only', upstreamCommit=OPENCV, contribCommit=None,
                  protobufObjects=0, deviceProbeExecuted=False, limits=scope_limits(rid))
    if profile == 'full':
        contrib = repo.parent / 'opencv-source/opencv_contrib-5.1.0'
        s.require(text('git', '-C', contrib, 'rev-parse', 'HEAD') == CONTRIB and
                  not text('git', '-C', contrib, 'status', '--porcelain'), 'Official contrib commit/clean source differs')
        record['contribCommit'] = CONTRIB
        library = one((build / '3rdparty').rglob('liblibprotobuf.a'))
        files['library/liblibprotobuf.a'] = library.read_bytes()
        members = archive_objects(files['library/liblibprotobuf.a'], rid)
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
        before, after = (sections(files['dnn/' + n + '.so'], rid) for n in ['built', 'installed'])
        for name in ['.text', '.rodata', '.data', '.ARM.exidx', '.ARM.extab']:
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
        s.require(elf(probe.read_bytes(), rid) == 3, 'Android PIE probe required')
        files['probe/probe'] = probe.read_bytes()
        files['probe/compiler.version.log'] = command([compiler, '--version'])
        record.update(protobufObjects=len(members), fixedSourceCompiles=compiles,
                      probeCompileCommand=[str(a) for a in args], compiler=s.file_row(compiler.resolve(), ndk_tools().parent))
    archive = s.zip_bytes(files)
    (target / 'build-inputs.zip').write_bytes(archive)
    record.update(archive=s.row(archive, 'build-inputs.zip'), files=[s.row(b, p) for p, b in sorted(files.items())])
    s.save(target / 'build.json', record)
    print('ANDROID_51_ARM32_BUILD_INPUTS_OK profile=' + profile + ' device_probe_executed=false', flush=True)


def validate_package_apk(package_files, apk_files, profile, rid='android-arm'):
    spec = target_spec(rid)
    prefix = 'runtimes/' + rid + '/native/'
    native = {Path(n).name: b for n, b in package_files.items() if n.startswith(prefix)}
    s.require(len(native) == (18 if profile == 'full' else 7), 'Android native package file count differs')
    for name, raw in native.items():
        s.require(elf(raw, rid) == 3 and name.endswith('.so'), 'Matching Android shared library required')
        s.require(apk_files.get('lib/' + spec['abi'] + '/' + name) == raw, 'APK native bytes differ from same-run package: ' + name)
    return native


def apk_inputs(repo, out, profile, apk, rid='android-arm'):
    spec = target_spec(rid)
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
        s.require(elf(raw, rid) == 3, 'Matching Android shared library required')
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
           rid=rid, profile=profile, execution='hosted-package-apk-byte-audit-only', apk=s.row(apk.read_bytes(), apk.name),
           packages=[s.file_row(p, root) for p in [managed, package]],
           nativeFiles=native_rows, nativeAbi=1, exports=len(actual), limits=scope_limits(rid)))
    print('ANDROID_51_ARM32_APK_BYTES_OK profile=' + profile + ' native_files=' + str(len(native)), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('phase', choices=['build', 'apk'])
    parser.add_argument('--repository', type=Path, required=True)
    parser.add_argument('--profile', choices=['full', 'mini'], required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--apk', type=Path)
    args = parser.parse_args()
    repo, out = args.repository.resolve(), args.output.resolve()
    if args.phase == 'build':
        build_inputs(repo, out, args.profile)
    else:
        s.require(args.apk and args.apk.is_file(), 'Actual same-run ARM32 APK required')
        apk_inputs(repo, out, args.profile, args.apk.resolve())


if __name__ == '__main__':
    main()
