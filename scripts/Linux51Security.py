"""Byte-level checks shared by hosted Linux security producers and consumers."""
import hashlib
import io
import json
import re
import struct
import zipfile
import subprocess
from functools import lru_cache
from pathlib import Path, PurePosixPath

CONTRACT = 'packaging/runtime/runtime-hosted-linux-security-preview.json'
WORKFLOW = '.github/workflows/linux-51-security-rebuild.yml'
LIMITS = dict.fromkeys(('publicationAllowed', 'activeIdentityPromoted', 'allRidsRemediated',
                       'completeThirdPartyReview', 'finalReleaseSbomApproved'), False)
FIXED = {
    'extension_set_inl.h': '54935d04afab2bd448d8637447fbdf3443c60f48718fed9d27b6a82515ace69f',
    'wire_format.cc': '52d8c266a2e3e426b8afa15e7b26b36835eef730256026d0be2172dcbf6373a6',
    'wire_format_lite.h': 'b0917bc93e9c7cbc2e6109a5f3f7891ec4f6825c5e893327539e3bb4bb5949d2',
}
TOOLS = [CONTRACT, WORKFLOW, 'scripts/HostedLinux51Security.py', 'scripts/Linux51Security.py',
         'scripts/Initialize-HostedLinux51Security.sh', 'scripts/Test-HostedLinux51SecurityWorkflow.py',
         'scripts/Test-HostedLinux51SecurityWorkflow.ps1', 'scripts/Build-Protobuf51RemediatedCandidate.ps1',
         'scripts/Build-OpenCV.ps1', 'scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/Apply-Protobuf51SecurityPatch.ps1',
         'scripts/Invoke-ProtobufMessageSetProbe.py', 'scripts/Audit-Linux51Runtime.py',
         'scripts/New-RuntimeInputArtifact.ps1', 'scripts/New-GenericLinuxPreviewPackage.ps1',
         'scripts/Pack-Managed.ps1', 'scripts/PackageVersion.ps1', 'Directory.Build.props',
         'packaging/runtime/runtime-generic-linux-preview-matrix.json',
         'packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch',
         'tools/ProtobufMessageSetProbe/Program.cpp', 'tools/LinuxPackageModuleSmoke/Program.cs',
         'tools/LinuxPackageModuleSmoke/consumer.csproj.in', 'tests/OpenCvSharp.Tests/Dnn/Fixtures/identity-opset13.onnx.base64']


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def row(data, path):
    return dict(path=path, bytes=len(data), sha256=sha(data))


def file_row(path, root):
    return row(path.read_bytes(), path.relative_to(root).as_posix())


def save(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2)+'\n', encoding='utf-8', newline='\n')


def read(path):
    return json.loads(path.read_bytes())


def zip_bytes(files):
    output = io.BytesIO()
    with zipfile.ZipFile(output, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name, data in sorted(files.items()):
            entry = zipfile.ZipInfo(name, (2000, 1, 1, 0, 0, 0))
            entry.compress_type = zipfile.ZIP_DEFLATED
            z.writestr(entry, data)
    return output.getvalue()


def unzip(data):
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        names = z.namelist()
        require(z.testzip() is None and len(names) == len(set(n.casefold() for n in names)), 'ZIP CRC/duplicate path')
        require(all(n and not n.startswith('/') and not re.search(r'[:\\]|(?:^|/)\.\.(?:/|$)', n) for n in names), 'Unsafe ZIP path')
        return {n: z.read(n) for n in names if not n.endswith('/')}


def elf(data):
    require(len(data) >= 64 and data[:6] == b'\x7fELF\x02\x01', 'Expected ELF64 little endian')
    require(struct.unpack_from('<H', data, 18)[0] == 62, 'Expected native x86_64 ELF')
    return struct.unpack_from('<H', data, 16)[0]


def elf_sections(data):
    elf(data)
    offset = struct.unpack_from('<Q', data, 40)[0]
    size, count, names_index = struct.unpack_from('<HHH', data, 58)
    require(size == 64 and 0 < names_index < count and offset + size * count <= len(data), 'Invalid ELF section table')
    def section(index):
        return struct.unpack_from('<IIQQQQIIQQ', data, offset + index*size)
    names = section(names_index)
    strings = data[names[4]:names[4]+names[5]]
    result = {}
    for i in range(count):
        s = section(i)
        end = strings.find(b'\0', s[0])
        require(end >= s[0], 'Invalid ELF section name')
        name = strings[s[0]:end].decode()
        if s[1] != 8:
            require(s[4]+s[5] <= len(data), 'Truncated ELF section')
            result[name] = data[s[4]:s[4]+s[5]]
    return result


def archive_objects(data):
    require(data.startswith(b'!<arch>\n'), 'Expected actual GNU ar archive')
    at, names, objects = 8, b'', {}
    while at < len(data):
        header = data[at:at+60]
        require(len(header) == 60 and header[-2:] == b'`\n', 'Invalid ar member')
        size = int(header[48:58]); name = header[:16].rstrip()
        member = data[at+60:at+60+size]
        require(len(member) == size, 'Truncated ar member')
        if name == b'//':
            names = member
        elif name not in (b'/', b'/SYM64/'):
            if name.startswith(b'/'):
                start = int(name[1:]); end = names.index(b'/\n', start)
                name = names[start:end]
            else:
                name = name.rstrip(b'/')
            decoded = name.decode()
            require(decoded not in objects and elf(member) == 1, 'Duplicate/non-object archive member')
            objects[decoded] = member
        at += 60+size+(size % 2)
    require(at == len(data) and len(objects) == 42, 'Expected 42 actual Protobuf ELF objects')
    return objects


def fixed_probe(result):
    require(result['protobufVersion'] == 3019001 and result['fixedBehaviorFailures'] == 0 and len(result['rows']) == 18
            and all(r['parsed'] is True and r['matchesFixedBehavior'] is True and r['unknownFields'] == 1 for r in result['rows'])
            and result['rows'][-2]['inputBytes'] == 32902 and result['rows'][-2]['payloadBytes'] == 32768, 'Fixed MessageSet behavior differs')


def source_rows(repo):
    return [row((repo/p).read_bytes().replace(b'\r\n', b'\n'), p) for p in sorted(TOOLS)]


@lru_cache(maxsize=1024)
def _git_source_bytes(root, commit, path):
    return subprocess.check_output(['git', 'show', commit+':'+path], cwd=root)


class _GitSourceFile:
    def __init__(self, root, commit, path):
        self.root, self.commit, self.path = root, commit, path

    def read_bytes(self):
        return _git_source_bytes(self.root, self.commit, self.path)


class _GitSourceRepository:
    def __init__(self, root, commit):
        self.root, self.commit = str(root.resolve()), commit

    def __truediv__(self, path):
        require(isinstance(path, str) and path and not re.search(r'[:\\]|(?:^|/)\.\.?(?:/|$)', path)
                and not path.startswith('/') and PurePosixPath(path).as_posix() == path, 'Unsafe Git source path')
        return _GitSourceFile(self.root, self.commit, path)


def repository_at_commit(repo, commit):
    """Read executed inputs from Git objects, independently of later working-tree edits."""
    require(isinstance(commit, str) and re.fullmatch(r'[a-f0-9]{40}', commit), 'Exact Git source commit required')
    return _GitSourceRepository(repo, commit)


def validate_contract(contract):
    require(contract['schemaVersion'] == 1 and contract['status'] == 'hosted-security-preview-only'
            and contract['architecture'] == 'x64' and contract['openCvVersion'] == contract['packageVersion'] == '5.1.0'
            and contract['profiles'] == ['full', 'mini'] and contract['upstreamBuildProfile'] == 'full'
            and contract['separateMinimalUpstreamBuild'] is False, 'Linux security scope differs')
    require(all(contract[k] is False for k in LIMITS), 'Linux security preview cannot imply promotion/publication')
    require(contract['opencvCommit'] == 'e4f78fbcf1a773fbed69e14500e8b734963eb585'
            and contract['contribCommit'] == 'b67a855188a3d683813731010f6d39ac614733a4', 'Official source tags differ')
    images = contract['consumerImages']
    require(set(images) == {'ubuntu', 'debian', 'fedora'} and contract['producerImage'] == images['ubuntu']
            and all(re.fullmatch(r'(?:ubuntu:22\.04|debian:12|fedora:44)@sha256:[a-f0-9]{64}', image) for image in images.values()), 'Pinned current consumer distributions required')
    require(contract['sdkVersion'] == '10.0.401' and contract['sdkSha512'] == '51c8b999af9e8dd9998c9edc5944e19a90788862068acd38694e098889054ce8c23d4f0c5cccfa16bf187d044562359e5ee69a9f8ad0bbe913ba90311fbce25b'
            and contract['powerShellVersion'] == '7.4.17' and contract['powerShellSha256'] == 'dcfe6060fc86abcb859ce1f8f80843ce50bab0585396de56380ed9f25176ac6d'
            and contract['frameworks'] == {'net8.0': '8.0.34', 'net10.0': '10.0.15'}, 'Pinned toolchain/frameworks differ')


def validate_snapshot(build, data, repo):
    require(build['schemaVersion'] == 1 and build['status'] == 'verified-hosted-linux-x64-security-build'
            and build['limits'] == LIMITS and build['sourceInputs'] == source_rows(repo), 'Security snapshot identity/tool drift')
    require(build['archive'] == row(data, 'security/inputs.zip'), 'Security snapshot archive drift')
    files = unzip(data)
    require(build['files'] == [row(b, p) for p, b in sorted(files.items())], 'Security snapshot inventory drift')
    for name, digest in FIXED.items():
        require(sha(files['source/'+name].replace(b'\r\n', b'\n')) == digest, 'Unfixed Protobuf source')
    for r in build['sourceInputs']:
        require(files['executed/'+r['path']].replace(b'\r\n', b'\n') == (repo/r['path']).read_bytes().replace(b'\r\n', b'\n'), 'Executed tool differs')
    objects = archive_objects(files['library/liblibprotobuf.a'])
    probe = json.loads(files['probe/run.json'])
    require(probe['expected'] == 'fixed' and probe['compileExitCode'] == probe['probeExitCode'] == 0
            and probe['timeoutSeconds'] == 15 and probe['addressSpaceLimitBytes'] == 512*1024**2, 'Bounded probe execution drift')
    fixed_probe(probe['probe'])
    require(elf(files['probe/probe']) in (2, 3) and probe['binary']['sha256'] == sha(files['probe/probe'])
            and probe['library']['sha256'] == sha(files['library/liblibprotobuf.a'])
            and json.loads(files['probe/probe.stdout.json']) == probe['probe'] and not files['probe/probe.stderr.log'], 'Actual library/probe binding drift')
    require(len(build['fixedSourceCompiles']) == 3, 'Three fixed source compiler observations required')
    require({Path(c['sourcePath']).name for c in build['fixedSourceCompiles']} == {'wire_format.cc', 'extension_set.cc', 'wire_format_lite.cc'}, 'Expected actual Protobuf source compilation set')
    require({name for c in build['fixedSourceCompiles'] for name in c['fixedHeaders']} == {'extension_set_inl.h', 'wire_format_lite.h'}, 'Fixed header compile observations missing')
    for c in build['fixedSourceCompiles']:
        require(c['objectMember'] in objects and files[c['objectPath']] == objects[c['objectMember']], 'Observed object differs from actual archive')
        dependencies = files[c['dependenciesPath']].decode()
        require(c['sourcePath'] in dependencies and c['objectBuildPath'] in dependencies, 'Compiler dependency source/object absent')
        for name in c['fixedHeaders']:
            require(name in dependencies, 'Fixed header absent from compiler dependencies')
        require(c['command'] in files['tracking/protobuf.commands.log'].decode(), 'Actual compiler command absent from Ninja target')
    require(build['libraryBuildPath'] in files['tracking/dnn.commands.log'].decode()
            or build['libraryRelativePath'] in files['tracking/dnn.commands.log'].decode(), 'Protobuf absent from actual DNN link command')
    for name in ('built', 'installed'):
        require(elf(files[f'dnn/{name}.so']) == 3, 'Expected actual DNN shared object')
    built, installed = (elf_sections(files[f'dnn/{name}.so']) for name in ('built', 'installed'))
    require(all(built[k] and built[k] == installed[k] for k in ('.text', '.rodata', '.data')), 'Installed DNN program sections differ from linked binary')
    require(build['installedDnnSha256'] == sha(files['dnn/installed.so']), 'Installed DNN binding differs')
    return files


def validate_producer(root, repo, context):
    repo = repository_at_commit(repo, context['sourceCommit'])
    producer = read(root/'producer.json')
    contract = read(repo/CONTRACT)
    validate_contract(contract)
    require(producer['status'] == 'verified-hosted-security-preview-only' and producer['limits'] == LIMITS
            and producer['sourceCommit'] == context['sourceCommit'] and producer['runId'] == context['runId']
            and producer['openCvVersion'] == producer['packageVersion'] == '5.1.0'
            and producer['nativeCtests'] == 6 and producer['fixedProbeCases'] == 18
            and producer['upstreamBuildProfile'] == 'full' and producer['separateMinimalUpstreamBuild'] is False, 'Same-run producer boundary drift')
    require(producer['upstream'] == {k:contract[k] for k in ('opencvCommit', 'contribCommit')}, 'Producer official upstream identity differs')
    build = read(root/'security/build.json')
    files = validate_snapshot(build, (root/'security/inputs.zip').read_bytes(), repo)
    require(build['sourceCommit'] == context['sourceCommit'] and build['runId'] == context['runId'], 'Security run/source identity differs')
    require(producer['sourceInputs'] == source_rows(repo), 'Producer executed inputs differ')
    require([r['profile'] for r in producer['profiles']] == ['full', 'mini'] and len(producer['packages']) == 3, 'Package/profile closure differs')
    managed = []
    for r in producer['packages']:
        b = (root/r['path']).read_bytes()
        require(row(b, r['path']) == {k:r[k] for k in ('path', 'bytes', 'sha256')}, 'Producer package bytes differ')
        payload = unzip(b)
        if r['profile'] == 'managed':
            require(len([p for p in payload if p.startswith('lib/') and p.endswith('.dll')]) == 15, 'Managed 15 TFM closure differs')
            managed.append(r)
        else:
            p = next(p for p in producer['profiles'] if p['profile'] == r['profile'])
            native = {PurePosixPath(n).name: b for n,b in payload.items() if n.startswith('runtimes/linux-x64/native/')}
            require([row(b,n) for n,b in sorted(native.items())] == p['nativeFiles'], 'Native package closure differs')
            require(len(native) == (52 if r['profile'] == 'full' else 19), 'Native profile count differs')
            require(all(elf(b) == 3 for b in native.values()), 'Packaged native architecture differs')
            if r['profile'] == 'full':require(sha(native['libopencv_dnn.so.5.1.0']) == build['installedDnnSha256'], 'Actual linked DNN differs from package')
            else:require(not any('dnn' in n or 'protobuf' in n for n in native), 'Mini package contains DNN/Protobuf')
    require(len(managed) == 1, 'One managed package required')
    return producer, files
