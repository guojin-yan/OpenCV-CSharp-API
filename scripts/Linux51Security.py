"""Byte-level checks shared by hosted Linux security producers and consumers."""
import hashlib
import io
import json
import re
import struct
import zipfile
import subprocess
import xml.etree.ElementTree as ET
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


def platform_spec(architecture='x64'):
    require(architecture in ('x64', 'arm64'), 'Supported Linux security architecture required')
    arm = architecture == 'arm64'
    return dict(architecture=architecture, machine=183 if arm else 62,
                uname='aarch64' if arm else 'x86_64', docker='arm64' if arm else 'amd64',
                runnerArch='ARM64' if arm else 'X64', managedArch='Arm64' if arm else 'X64',
                sourceRid='ubuntu.22.04-arm64' if arm else 'ubuntu.22.04-x64', rid='linux-'+architecture,
                contract='packaging/runtime/runtime-hosted-linux-arm64-security-preview.json' if arm else CONTRACT,
                workflow='.github/workflows/linux-arm64-51-security-rebuild.yml' if arm else WORKFLOW,
                initializer='scripts/Initialize-HostedLinux51Arm64Security.sh' if arm else 'scripts/Initialize-HostedLinux51Security.sh',
                builder='scripts/Build-Linux51Arm64SecurityCandidate.ps1' if arm else 'scripts/Build-Protobuf51RemediatedCandidate.ps1',
                matrix='packaging/runtime/runtime-generic-linux-arm64-preview-matrix.json' if arm else 'packaging/runtime/runtime-generic-linux-preview-matrix.json')


def tools_for(architecture='x64'):
    if architecture == 'x64':
        return TOOLS
    spec = platform_spec(architecture)
    replaced = {CONTRACT, WORKFLOW, 'scripts/Build-Protobuf51RemediatedCandidate.ps1',
                'scripts/Initialize-HostedLinux51Security.sh', 'scripts/Audit-Linux51Runtime.py',
                'scripts/Test-HostedLinux51SecurityWorkflow.py', 'scripts/Test-HostedLinux51SecurityWorkflow.ps1',
                'packaging/runtime/runtime-generic-linux-preview-matrix.json'}
    proofs = {'packaging/runtime/linux-arm64-security-images/'+distro+suffix
              for distro in ('ubuntu', 'debian', 'fedora') for suffix in ('-index.json', '-arm64-manifest.json')}
    return sorted((set(TOOLS)-replaced) | proofs | {spec['contract'], spec['workflow'], spec['builder'], spec['initializer'], spec['matrix'],
                  'scripts/Audit-Linux51Arm64Runtime.py', 'scripts/Initialize-HostedLinux51SecurityAot.sh',
                  'scripts/Test-HostedLinux51Arm64SecurityWorkflow.py', 'scripts/Test-HostedLinux51Arm64SecurityWorkflow.ps1'})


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


def elf(data, machine=62):
    require(len(data) >= 64 and data[:6] == b'\x7fELF\x02\x01', 'Expected ELF64 little endian')
    require(machine in (62, 183) and struct.unpack_from('<H', data, 18)[0] == machine, 'Expected matching native ELF architecture')
    return struct.unpack_from('<H', data, 16)[0]


def elf_sections(data, machine=62):
    elf(data, machine)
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


def archive_objects(data, machine=62):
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
            require(decoded not in objects and elf(member, machine) == 1, 'Duplicate/non-object archive member')
            objects[decoded] = member
        at += 60+size+(size % 2)
    require(at == len(data) and len(objects) == 42, 'Expected 42 actual Protobuf ELF objects')
    return objects


def fixed_probe(result):
    require(result['protobufVersion'] == 3019001 and result['fixedBehaviorFailures'] == 0 and len(result['rows']) == 18
            and all(r['parsed'] is True and r['matchesFixedBehavior'] is True and r['unknownFields'] == 1 for r in result['rows'])
            and result['rows'][-2]['inputBytes'] == 32902 and result['rows'][-2]['payloadBytes'] == 32768, 'Fixed MessageSet behavior differs')


def source_rows(repo, architecture='x64'):
    return [row((repo/p).read_bytes().replace(b'\r\n', b'\n'), p) for p in sorted(tools_for(architecture))]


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


def validate_arm64_images(contract, repo):
    expected = {'ubuntu': 'ubuntu:22.04@sha256:0e0a0fc6d18feda9db1590da249ac93e8d5abfea8f4c3c0c849ce512b5ef8982',
                'debian': 'debian:12@sha256:9344f8b8992482f80cba753f323adeaf17690076c095ccff6cc9536be98185dc',
                'fedora': 'fedora:44@sha256:15da97ed9aa94dd3d92c3925eb89520f6c80e07ea7ee24cba848d1f8b6912b3e'}
    require(repo is not None and contract['consumerImages'] == expected and set(contract['imageIdentities']) == set(expected),
            'Exact ARM64 image index provenance required')
    for distro, image in expected.items():
        prefix = 'packaging/runtime/linux-arm64-security-images/'+distro
        raw = (repo/(prefix+'-index.json')).read_bytes()
        require('sha256:'+sha(raw) == image.split('@')[1], 'Original OCI index digest differs')
        matches = [m for m in json.loads(raw)['manifests'] if m['platform'].get('os') == 'linux' and m['platform'].get('architecture') == 'arm64']
        require(len(matches) == 1, 'Unique native ARM64 OCI manifest required')
        selected = matches[0]
        raw = (repo/(prefix+'-arm64-manifest.json')).read_bytes()
        require('sha256:'+sha(raw) == selected['digest'], 'ARM64 child manifest digest differs')
        require(contract['imageIdentities'][distro] == dict(manifestDigest=selected['digest'], configDigest=json.loads(raw)['config']['digest'],
                                                          platform=selected['platform']), 'ARM64 image config/platform binding differs')


def validate_contract(contract, architecture='x64', repo=None):
    spec = platform_spec(architecture)
    require(contract['schemaVersion'] == 1 and contract['status'] == 'hosted-security-preview-only'
            and contract['architecture'] == architecture and contract['openCvVersion'] == contract['packageVersion'] == '5.1.0'
            and contract['profiles'] == ['full', 'mini'] and contract['upstreamBuildProfile'] == 'full'
            and contract['separateMinimalUpstreamBuild'] is False, 'Linux security scope differs')
    require(all(contract[k] is False for k in LIMITS), 'Linux security preview cannot imply promotion/publication')
    require(contract['opencvCommit'] == 'e4f78fbcf1a773fbed69e14500e8b734963eb585'
            and contract['contribCommit'] == 'b67a855188a3d683813731010f6d39ac614733a4', 'Official source tags differ')
    images = contract['consumerImages']
    require(set(images) == {'ubuntu', 'debian', 'fedora'} and contract['producerImage'] == images['ubuntu']
            and all(re.fullmatch(r'(?:ubuntu:22\.04|debian:12|fedora:44)@sha256:[a-f0-9]{64}', image) for image in images.values()), 'Pinned current consumer distributions required')
    sdk_hash = ('58ace73ced6b4360754689a686bdfb8a317f4da6cb8bb416dbc7d0ba9f47e43e3c09f5eb1f1a1cfaacbd10df9558da4882bf2a5e195d6ab56a02c1f9f76102ed' if architecture == 'arm64'
                else '51c8b999af9e8dd9998c9edc5944e19a90788862068acd38694e098889054ce8c23d4f0c5cccfa16bf187d044562359e5ee69a9f8ad0bbe913ba90311fbce25b')
    ps_hash = ('68f3874cdb6cd564acf404103dfc410ee85435b02f0ad648e73a958853175d6c' if architecture == 'arm64'
               else 'dcfe6060fc86abcb859ce1f8f80843ce50bab0585396de56380ed9f25176ac6d')
    require(contract['sdkVersion'] == '10.0.401' and contract['sdkSha512'] == sdk_hash
            and contract['powerShellVersion'] == '7.4.17' and contract['powerShellSha256'] == ps_hash
            and contract['frameworks'] == {'net8.0': '8.0.34', 'net10.0': '10.0.15'}, 'Pinned toolchain/frameworks differ')
    if architecture == 'arm64':
        require(contract['sourceRid'] == spec['sourceRid'] and contract['targetRid'] == spec['rid']
                and contract['runner'] == 'ubuntu-24.04-arm' and contract['crossCompilationAllowed'] is False,
                'Native ARM64 runner and preview RID required')
        validate_arm64_images(contract, repo)


def validate_snapshot(build, data, repo, architecture='x64'):
    machine = platform_spec(architecture)['machine']
    require(build['schemaVersion'] == 1 and build['status'] == 'verified-hosted-linux-'+architecture+'-security-build'
            and build['limits'] == LIMITS and build['sourceInputs'] == source_rows(repo, architecture), 'Security snapshot identity/tool drift')
    require(build['archive'] == row(data, 'security/inputs.zip'), 'Security snapshot archive drift')
    files = unzip(data)
    require(build['files'] == [row(b, p) for p, b in sorted(files.items())], 'Security snapshot inventory drift')
    for name, digest in FIXED.items():
        require(sha(files['source/'+name].replace(b'\r\n', b'\n')) == digest, 'Unfixed Protobuf source')
    for r in build['sourceInputs']:
        require(files['executed/'+r['path']].replace(b'\r\n', b'\n') == (repo/r['path']).read_bytes().replace(b'\r\n', b'\n'), 'Executed tool differs')
    objects = archive_objects(files['library/liblibprotobuf.a'], machine)
    probe = json.loads(files['probe/run.json'])
    require(probe['expected'] == 'fixed' and probe['compileExitCode'] == probe['probeExitCode'] == 0
            and probe['timeoutSeconds'] == 15 and probe['addressSpaceLimitBytes'] == 512*1024**2, 'Bounded probe execution drift')
    fixed_probe(probe['probe'])
    require(elf(files['probe/probe'], machine) in (2, 3) and probe['binary']['sha256'] == sha(files['probe/probe'])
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
        require(elf(files[f'dnn/{name}.so'], machine) == 3, 'Expected actual DNN shared object')
    built, installed = (elf_sections(files[f'dnn/{name}.so'], machine) for name in ('built', 'installed'))
    require(all(built[k] and built[k] == installed[k] for k in ('.text', '.rodata', '.data')), 'Installed DNN program sections differ from linked binary')
    require(build['installedDnnSha256'] == sha(files['dnn/installed.so']), 'Installed DNN binding differs')
    return files


def validate_producer(root, repo, context, architecture='x64'):
    spec = platform_spec(architecture)
    repo = repository_at_commit(repo, context['sourceCommit'])
    producer = read(root/'producer.json')
    contract = read(repo/spec['contract'])
    validate_contract(contract, architecture, repo)
    require(producer['status'] == 'verified-hosted-security-preview-only' and producer['limits'] == LIMITS
            and producer['sourceCommit'] == context['sourceCommit'] and producer['runId'] == context['runId']
            and producer['openCvVersion'] == producer['packageVersion'] == '5.1.0'
            and producer['nativeCtests'] == 6 and producer['fixedProbeCases'] == 18
            and producer['upstreamBuildProfile'] == 'full' and producer['separateMinimalUpstreamBuild'] is False, 'Same-run producer boundary drift')
    require(producer['upstream'] == {k:contract[k] for k in ('opencvCommit', 'contribCommit')}, 'Producer official upstream identity differs')
    if architecture == 'arm64':
        require(producer['architecture'] == 'arm64' and producer['targetRid'] == 'linux-arm64'
                and context['runnerArch'] == 'ARM64' and context['runner'] == 'Linux', 'Native ARM64 producer/context identity differs')
        require(producer['schemaVersion'] == 1 and [r['profile'] for r in producer['packages']] == ['full', 'mini', 'managed'],
                'ARM64 package profile closure differs')
        require(producer['securityBuild'] == file_row(root/'security/build.json', root), 'ARM64 security receipt binding differs')
    build = read(root/'security/build.json')
    files = validate_snapshot(build, (root/'security/inputs.zip').read_bytes(), repo, architecture)
    require(build['sourceCommit'] == context['sourceCommit'] and build['runId'] == context['runId'], 'Security run/source identity differs')
    require(producer['sourceInputs'] == source_rows(repo, architecture), 'Producer executed inputs differ')
    require([r['profile'] for r in producer['profiles']] == ['full', 'mini'] and len(producer['packages']) == 3, 'Package/profile closure differs')
    managed = []
    for r in producer['packages']:
        if architecture == 'arm64':
            require(re.fullmatch(r'packages/[A-Za-z0-9_.-]+\.nupkg', r['path']), 'Package path must remain inside the producer feed')
        b = (root/r['path']).read_bytes()
        require(row(b, r['path']) == {k:r[k] for k in ('path', 'bytes', 'sha256')}, 'Producer package bytes differ')
        payload = unzip(b)
        if architecture == 'arm64':
            specifications = [n for n in payload if n.endswith('.nuspec')]
            require(len(specifications) == 1, 'Exactly one package specification required')
            metadata = ET.fromstring(payload[specifications[0]])
            elements = {node.tag.rsplit('}', 1)[-1]: node for node in metadata.iter()}
            expected_id = ('JYPPX.OpenCV.CSharp.API' if r['profile'] == 'managed' else 'JYPPX.OpenCV.runtime.linux-arm64.preview'+('.mini' if r['profile'] == 'mini' else ''))
            require(elements['id'].text == expected_id and elements['version'].text == '5.1.0', 'ARM64 package identity/version differs')
            require(elements['repository'].attrib == dict(type='git', url='https://github.com/guojin-yan/OpenCV-CSharp-API', commit=context['sourceCommit']),
                    'ARM64 original package must retain its exact build commit')
            all_native = [n for n in payload if n.startswith('runtimes/') and '/native/' in n]
            require(all(n.startswith('runtimes/linux-arm64/native/') for n in all_native), 'Foreign RID native files in ARM64 package')
        if r['profile'] == 'managed':
            if architecture == 'arm64':
                require(not all_native, 'Managed package must not contain native runtime assets')
            require(len([p for p in payload if p.startswith('lib/') and p.endswith('.dll')]) == 15, 'Managed 15 TFM closure differs')
            managed.append(r)
        else:
            p = next(p for p in producer['profiles'] if p['profile'] == r['profile'])
            native = {PurePosixPath(n).name: b for n,b in payload.items() if n.startswith('runtimes/'+spec['rid']+'/native/')}
            require([row(b,n) for n,b in sorted(native.items())] == p['nativeFiles'], 'Native package closure differs')
            require(len(native) == (52 if r['profile'] == 'full' else 19), 'Native profile count differs')
            require(all(elf(b, spec['machine']) == 3 for b in native.values()), 'Packaged native architecture differs')
            if r['profile'] == 'full':require(sha(native['libopencv_dnn.so.5.1.0']) == build['installedDnnSha256'], 'Actual linked DNN differs from package')
            else:require(not any('dnn' in n or 'protobuf' in n for n in native), 'Mini package contains DNN/Protobuf')
    require(len(managed) == 1, 'One managed package required')
    return producer, files
