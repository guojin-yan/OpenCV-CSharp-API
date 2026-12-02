"""Retain a fresh hosted Fedora Full build and probe its actual Protobuf archive."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import struct
import subprocess
import sys
import types

RID = 'fedora.44-x64'
OPENCV = 'e4f78fbcf1a773fbed69e14500e8b734963eb585'
CONTRIB = 'b67a855188a3d683813731010f6d39ac614733a4'
FIXED = {
    'extension_set_inl.h': '54935d04afab2bd448d8637447fbdf3443c60f48718fed9d27b6a82515ace69f',
    'wire_format.cc': '52d8c266a2e3e426b8afa15e7b26b36835eef730256026d0be2172dcbf6373a6',
    'wire_format_lite.h': 'b0917bc93e9c7cbc2e6109a5f3f7891ec4f6825c5e893327539e3bb4bb5949d2',
}


def run(*args, cwd=None):
    return subprocess.check_output([str(a) for a in args], cwd=cwd).decode().strip()


def row(raw, name):
    return dict(path=name, bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest())


def save(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2) + '\n', encoding='utf-8', newline='\n')


def ninja_dependencies(raw):
    """Read the original Ninja v4 dependency log from the native build."""
    if raw[:16] != b'# ninjadeps\n\x04\0\0\0':
        raise ValueError('Expected a Ninja v4 dependency log')
    paths, dependencies, at = [], {}, 16
    while at < len(raw):
        size, = struct.unpack_from('<I', raw, at)
        is_deps, size = bool(size & 0x80000000), size & 0x7fffffff
        at += 4
        record = raw[at:at + size]
        if len(record) != size or size % 4:
            raise ValueError('Truncated Ninja dependency record')
        if is_deps:
            if size < 12:
                raise ValueError('Invalid Ninja dependency record')
            output, = struct.unpack_from('<I', record)
            ids = struct.unpack_from('<' + 'I' * ((size - 12) // 4), record, 12)
            dependencies[paths[output]] = [paths[i] for i in ids]
        else:
            checksum, = struct.unpack_from('<I', record, size - 4)
            if checksum != (~len(paths) & 0xffffffff):
                raise ValueError('Invalid Ninja path checksum')
            paths.append(record[:-4].rstrip(b'\0').decode())
        at += size
    return dependencies


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    repo, out = args.repository.resolve(), args.output.resolve()
    if out.exists():
        raise ValueError('Preserve previous outputs; a fresh evidence directory is required')
    out.mkdir(parents=True)
    base = run('git', '-C', repo, 'rev-parse', 'HEAD')
    assert not run('git', '-C', repo, 'status', '--porcelain')
    assert os.environ.get('GITHUB_ACTIONS') == 'true' and os.environ.get('GITHUB_SHA') == base and os.environ.get('GITHUB_RUN_ID', '').isdigit()
    assert run('uname', '-m') == 'x86_64' and 'ID=fedora' in Path('/etc/os-release').read_text()
    # Use the helpers from the actual native producer commit. Later shared-helper
    # changes must not reinterpret this build's original bytes.
    helper = subprocess.check_output(['git', '-C', str(repo), 'show', base + ':scripts/Linux51Security.py'])
    s = types.ModuleType('alpine_executed_linux_helpers')
    s.__file__ = str(repo / 'scripts/Linux51Security.py')
    exec(compile(helper, s.__file__, 'exec'), s.__dict__)
    source = repo.parent / 'opencv-source/opencv-5.1.0'
    contrib = repo.parent / 'opencv-source/opencv_contrib-5.1.0'
    build = repo.parent / ('artifacts/opencv-build/opencv-5.1.0-' + RID)
    install = repo.parent / ('artifacts/opencv-install/opencv-5.1.0-' + RID)
    wrapper = repo / 'build/native-lifecycle-refresh'
    inputs = repo / ('artifacts/lifecycle-refresh-runtime-inputs/' + RID + '-full')
    assert run('git', '-C', source, 'rev-parse', 'HEAD') == OPENCV
    assert run('git', '-C', contrib, 'rev-parse', 'HEAD') == CONTRIB
    assert not run('git', '-C', contrib, 'status', '--porcelain')
    expected = sorted(['3rdparty/protobuf/src/google/protobuf/' + p for p in FIXED] + ['modules/photo/src/ccm/ccm.cpp'])
    assert sorted(run('git', '-C', source, 'diff', '--name-only').splitlines()) == expected
    files = {'executed/Linux51Security.py': helper, 'source/opencv.diff': subprocess.check_output(['git', '-C', str(source), 'diff', '--binary'])}
    for name, digest in FIXED.items():
        raw = (source / '3rdparty/protobuf/src/google/protobuf' / name).read_bytes()
        assert hashlib.sha256(raw.replace(b'\r\n', b'\n')).hexdigest() == digest, name
        files['fixed/' + name] = raw
    libraries = list((build / '3rdparty').rglob('liblibprotobuf.a'))
    assert len(libraries) == 1
    library = libraries[0]
    files['library/liblibprotobuf.a'] = library.read_bytes()
    members = s.archive_objects(files['library/liblibprotobuf.a'])
    for name, raw in members.items():
        files['objects/' + name] = raw
    # Retain the actual builder's binary dependency log and explicit Protobuf
    # compilation rule rather than substituting a reconstructed source graph.
    rules = (build / 'CMakeFiles/rules.ninja').read_bytes()
    names = re.findall(rb'^rule (CXX_COMPILER__libprotobuf_[^\s]+)$', rules, re.M)
    assert len(names) == 1, names
    database = json.loads(run('ninja', '-t', 'compdb', names[0].decode(), cwd=build))
    files['tracking/rules.ninja'] = rules
    files['tracking/ninja.deps'] = (build / '.ninja_deps').read_bytes()
    dependencies = ninja_dependencies(files['tracking/ninja.deps'])
    files['tracking/compile_commands.json'] = (json.dumps(database, indent=2) + '\n').encode()
    files['tracking/protobuf.commands.log'] = (run('ninja', '-t', 'commands', library.relative_to(build), cwd=build) + '\n').encode()
    compiles = []
    for name, header in [('wire_format.cc', None), ('extension_set.cc', 'extension_set_inl.h'), ('wire_format_lite.cc', 'wire_format_lite.h')]:
        entries = [c for c in database if Path(c['file']).name == name and '/protobuf/' in c['file']]
        assert len(entries) == 1, name
        entry = entries[0]
        tokens = shlex.split(entry['command'])
        obj = Path(entry['directory']) / tokens[tokens.index('-o') + 1]
        assert obj.read_bytes() == members[obj.name]
        deps = dependencies[obj.relative_to(build).as_posix()]
        assert entry['file'] in deps and (header is None or any(Path(p).name == header for p in deps))
        files['tracking/' + name + '.deps.log'] = ('\n'.join(deps) + '\n').encode()
        compiles.append(dict(source=entry['file'], object=obj.name, command=entry['command'], fixedHeader=header))
    built_dnn = build / 'lib/libopencv_dnn.so.5.1.0'
    installed_dnn = next(p for p in (install / 'lib/libopencv_dnn.so.5.1.0', install / 'lib64/libopencv_dnn.so.5.1.0') if p.is_file())
    files['dnn/built.so'] = built_dnn.read_bytes()
    files['dnn/installed.so'] = installed_dnn.read_bytes()
    files['tracking/dnn.commands.log'] = (run('ninja', '-t', 'commands', built_dnn.relative_to(build), cwd=build) + '\n').encode()
    link_commands = [shlex.split(line) for line in files['tracking/dnn.commands.log'].decode().splitlines() if '-o ' + built_dnn.relative_to(build).as_posix() in line]
    assert len(link_commands) == 1 and library.relative_to(build).as_posix() in link_commands[0]
    before, after = s.elf_sections(files['dnn/built.so']), s.elf_sections(files['dnn/installed.so'])
    for name in ['.text', '.rodata', '.data', '.eh_frame']:
        assert before[name] == after[name], name
    compiler = tokens[0]
    probe = out / 'probe'
    subprocess.run([sys.executable, str(repo / 'scripts/Invoke-ProtobufMessageSetProbe.py'), '--include', str(source / '3rdparty/protobuf/src'), '--library', str(library), '--compiler', compiler, '--output', str(probe), '--expected', 'fixed'], check=True)
    result = json.loads((probe / 'probe.stdout.json').read_bytes())
    s.fixed_probe(result)
    for path in sorted(probe.iterdir()):
        if path.is_file():
            files['probe/' + path.name] = path.read_bytes()
    for name, path in [('opencv', build / 'CMakeCache.txt'), ('wrapper', wrapper / 'CMakeCache.txt')]:
        files['config/' + name + '.txt'] = path.read_bytes()
    ctest = (wrapper / 'ctest-output.txt').read_bytes()
    assert b'100% tests passed, 0 tests failed out of 3' in ctest
    files['ctest.log'] = ctest
    provenance = json.loads((inputs / 'runtime-input.provenance.json').read_bytes())
    assert provenance['Rid'] == RID and provenance['RuntimeProfile'] == 'full' and str(provenance['NativeAbiFunctionCount']) == '2669'
    assert provenance['DotNetVersion'] == '10.0.401'
    files['runtime-input.provenance.json'] = (inputs / 'runtime-input.provenance.json').read_bytes()
    native = {}
    for root in [inputs / 'native-wrapper', inputs / 'opencv-runtime']:
        for path in sorted(root.iterdir()):
            if path.is_file():
                raw = path.read_bytes()
                s.elf(raw)
                versions = run('readelf', '--version-info', path)
                assert 'MUSL' not in versions
                dynamic = run('readelf', '-d', path)
                assert '$ORIGIN' in dynamic and '/workspace' not in dynamic
                assert not any(x in dynamic for x in ['libc.musl', 'ld-musl', 'libQt', 'libgtk', 'libavcodec'])
                native[path.name] = row(raw, path.name)
                files['elf/' + path.name + '.dynamic.log'] = (dynamic + '\n' + versions + '\n').encode()
    assert len(native) == 52 and native['libopencv_dnn.so.5.1.0']['sha256'] == hashlib.sha256(files['dnn/installed.so']).hexdigest()
    files['source/os-release'] = Path('/etc/os-release').read_bytes()
    files['source/libc.log'] = (run('getconf', 'GNU_LIBC_VERSION') + '\n').encode()
    files['source/packages.log'] = (run('rpm', '-qa', '--qf', '%{NAME}|%{VERSION}-%{RELEASE}|%{ARCH}\n') + '\n').encode()
    files['source/git-config.log'] = (run('git', 'config', '--global', '--list') + '\n').encode()
    files['source/upstream-refs.json'] = (json.dumps({
        name: dict(commit=run('git', '-C', path, 'rev-parse', 'HEAD'),
                   tree=run('git', '-C', path, 'rev-parse', 'HEAD^{tree}'),
                   tagObject=run('git', '-C', path, 'rev-parse', '5.1.0'),
                   remote=run('git', '-C', path, 'remote', 'get-url', 'origin'))
        for name, path in [('opencv', source), ('opencv_contrib', contrib)]
    }, indent=2) + '\n').encode()
    archive = s.zip_bytes(files)
    (out / 'build-inputs.zip').write_bytes(archive)
    input_paths = ['Directory.Build.props', 'scripts/Invoke-LifecycleRefreshContainerProducer.sh', 'scripts/Build-OpenCV.ps1', 'scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Apply-Protobuf51SecurityPatch.ps1', 'scripts/New-RuntimeInputArtifact.ps1', 'scripts/Invoke-ProtobufMessageSetProbe.py', 'tools/ProtobufMessageSetProbe/Program.cpp', 'packaging/runtime/runtime-lifecycle-refresh-matrix.json']
    input_paths += ['scripts/Collect-HostedFedora51SecurityBuild.py', 'scripts/HostedFedora51Security.py', '.github/workflows/fedora-51-security-rebuild.yml']
    input_paths += run('git', '-C', repo, 'ls-files', 'src/OpenCvSharp.Native').splitlines()
    source_rows = [row((repo / p).read_bytes().replace(b'\r\n', b'\n'), p) for p in sorted(input_paths)]
    save(out / 'build.json', dict(schemaVersion=1, status='verified-hosted-fedora-full-security-build', sourceCommit=base, runId=os.environ['GITHUB_RUN_ID'], execution='github-actions-native-alpine-x64', openCvVersion='5.1.0', rid=RID, profile='full', upstreamCommit=OPENCV, contribCommit=CONTRIB, modifiedOpenCvFiles=expected, nativeCtests=3, producerProbeCases=18, protobufObjects=42, nativeFiles=list(native.values()), fixedSourceCompiles=compiles, sourceInputs=source_rows, collector=row(Path(__file__).read_bytes().replace(b'\r\n', b'\n'), 'scripts/Collect-HostedFedora51SecurityBuild.py'), archive=row(archive, 'build-inputs.zip'), files=[row(raw, name) for name, raw in sorted(files.items())], limits=dict(publicationAllowed=False, miniValidated=False, activeIdentityPromoted=False, completeThirdPartyReview=False, onnxExploitabilityDemonstrated=False)))
    print('FEDORA_51_FULL_SECURITY_BUILD_OK ctests=3 actual_library_cases=18 archive_objects=42 native_files=52', flush=True)


if __name__ == '__main__':
    main()
