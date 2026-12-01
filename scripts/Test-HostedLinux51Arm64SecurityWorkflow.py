"""Check native ARM64 security boundaries; synthetic objects prove parsing only."""
import argparse
import copy
import importlib.util
import json
from pathlib import Path
import re
import ssl
import struct
import tempfile
from unittest.mock import patch

import HostedLinux51Security as hosted
import Linux51Security as s


def workflow(text):
    s.require(re.search(r'^on:\n  workflow_dispatch:\n', text, re.M)
              and not re.search(r'(?m)^  (?:push|pull_request|workflow_call|workflow_run|schedule):|(?i:contents|packages|id-token):\s*write|nuget\s+push|gh\s+release|^\s+(?:run-id|github-token):', text), 'Manual read-only same-run workflow required')
    jobs = re.split(r'(?m)(?=^  (?:validate|produce|consume):$)', text)
    s.require(len(jobs) == 4 and all('fetch-depth: 0' in j for j in jobs[1:]), 'Three fresh jobs required')
    s.require(re.search(r'(?m)^    runs-on: ubuntu-24\.04$', jobs[1]) and 'Initialize-UpstreamMapSourceEvidence.ps1' in jobs[1]
              and 'Test-ProjectInvariants.ps1' in jobs[1] and jobs[1].index('Initialize-UpstreamMapSourceEvidence.ps1') < jobs[1].index('Test-ProjectInvariants.ps1'), 'Complete current invariant validation required')
    for job in jobs[2:]:
        s.require(re.search(r'(?m)^    runs-on: ubuntu-24\.04-arm$', job)
                  and "if: github.repository == 'guojin-yan/OpenCV-CSharp-API'" in job
                  and '--architecture arm64' in job and 'if: always()' in job, 'Native authoritative ARM64 job/failure artifacts required')
    s.require('host-produce' in jobs[2] and not re.search(r'(?m)^    needs:', jobs[2])
              and 'name: linux-51-security-producer-arm64' in jobs[2], 'Independent native ARM64 producer required')
    s.require('needs: [validate, produce]' in jobs[3] and 'distro: [ubuntu, debian, fedora]' in jobs[3]
              and 'fail-fast: false' in jobs[3] and 'host-consume' in jobs[3]
              and 'name: linux-51-security-producer-arm64' in jobs[3]
              and '--input "$RUNNER_TEMP/linux-security-input"' in jobs[3], 'Three independent consumers of the same-run producer required')


def initialization(text):
    s.require('test "$(uname -m)" = aarch64' in text and text.count('--architecture arm64') == 2,
              'Explicit native ARM64 initializer and commands required')
    trust = '\ngit config --global --add safe.directory "$security_repo"\n'
    s.require(trust in text and text.count('safe.directory') == 1
              and text.index(trust) < text.index('python3 "$security_repo/scripts/HostedLinux51Security.py" install'), 'Trust only the exact mounted source directory')
    for manager in ['apt-get', 'dnf']:
        install = next(line for line in text.splitlines() if manager in line and 'install ' in line and 'python3' in line)
        s.require(' git ' in install, 'Historical source verification requires Git in every consumer')
    s.require('gcc g++ clang clang++ cc c++ cmake ninja' in text and 'if [ "$security_role" = consume ]; then' in text,
              'Consumers must reject native compilers and build tools')


def arm_elf(data):
    raw = bytearray(data)
    struct.pack_into('<H', raw, 18, 183)
    return bytes(raw)


def ar(objects):
    raw = b'!<arch>\n'
    for name, data in objects.items():
        header = f'{name+"/":<16}{0:<12}{0:<6}{0:<6}{100644:<8}{len(data):<10}`\n'.encode()
        s.require(len(header) == 60, 'Synthetic ar header differs')
        raw += header+data+(b'\n' if len(data) % 2 else b'')
    return raw


def fixture(repo):
    spec = importlib.util.spec_from_file_location('x64_security_fixture', repo/'scripts/Test-HostedLinux51SecurityWorkflow.py')
    base = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(base)
    build, files = base.fixture(repo)
    objects = {n: arm_elf(b) for n, b in s.archive_objects(files['library/liblibprotobuf.a']).items()}
    files['library/liblibprotobuf.a'] = ar(objects)
    for name in list(files):
        if name.startswith('executed/'):
            del files[name]
        elif files[name].startswith(b'\x7fELF'):
            files[name] = arm_elf(files[name])
    for name in s.tools_for('arm64'):
        files['executed/'+name] = (repo/name).read_bytes()
    probe = json.loads(files['probe/run.json'])
    probe['library'] = s.row(files['library/liblibprotobuf.a'], '/library')
    probe['binary'] = s.row(files['probe/probe'], '/probe')
    files['probe/run.json'] = json.dumps(probe).encode()
    build.update(status='verified-hosted-linux-arm64-security-build', sourceInputs=s.source_rows(repo, 'arm64'),
                 installedDnnSha256=s.sha(files['dnn/installed.so']))
    return build, files


def rehash(build, files):
    data = s.zip_bytes(files)
    build['archive'] = s.row(data, 'security/inputs.zip')
    build['files'] = [s.row(b, p) for p, b in sorted(files.items())]
    return data


def producer_fixture(root, repo, build, files):
    """Exercise receipt/package validation with synthetic ELF, without claiming execution."""
    context = dict(sourceCommit='1'*40, runId='42', runnerArch='ARM64', runner='Linux')
    build = copy.deepcopy(build)
    build.update(sourceCommit=context['sourceCommit'], runId=context['runId'])
    data = rehash(build, files)
    s.save(root/'security/build.json', build)
    (root/'security/inputs.zip').write_bytes(data)
    packages, profiles, payloads = [], [], {}
    for profile, count in [('full', 52), ('mini', 19), ('managed', 15)]:
        identity = 'JYPPX.OpenCV.CSharp.API' if profile == 'managed' else 'JYPPX.OpenCV.runtime.linux-arm64.preview'+('.mini' if profile == 'mini' else '')
        specification = ('<package><metadata><id>'+identity+'</id><version>5.1.0</version>'
                         '<repository type="git" url="https://github.com/guojin-yan/OpenCV-CSharp-API" commit="'+context['sourceCommit']+'"/>'
                         '</metadata></package>').encode()
        if profile == 'managed':
            payload = {f'lib/tfm{i}/OpenCvSharp.dll': b'synthetic managed fixture' for i in range(count)}
        else:
            native = {f'libmodule{i}.so': files['dnn/installed.so'] for i in range(count)}
            if profile == 'full':
                native['libopencv_dnn.so.5.1.0'] = native.pop('libmodule0.so')
            profiles.append(dict(profile=profile, nativeFiles=[s.row(b, n) for n, b in sorted(native.items())], ctestPassed=3))
            payload = {'runtimes/linux-arm64/native/'+n: b for n, b in native.items()}
        payload['package.nuspec'] = specification
        path = root/'packages'/(identity+'.5.1.0.nupkg')
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(s.zip_bytes(payload))
        packages.append(dict(**s.file_row(path, root), profile=profile))
        payloads[profile] = payload
    contract = s.read(repo/s.platform_spec('arm64')['contract'])
    producer = dict(schemaVersion=1, status='verified-hosted-security-preview-only', sourceCommit=context['sourceCommit'], runId=context['runId'],
                    openCvVersion='5.1.0', packageVersion='5.1.0', upstreamBuildProfile='full', separateMinimalUpstreamBuild=False,
                    upstream={k: contract[k] for k in ('opencvCommit', 'contribCommit')}, nativeCtests=6, fixedProbeCases=18,
                    sourceInputs=s.source_rows(repo, 'arm64'), limits=s.LIMITS, profiles=profiles, packages=packages,
                    securityBuild=s.file_row(root/'security/build.json', root), architecture='arm64', targetRid='linux-arm64')
    s.save(root/'producer.json', producer)
    return producer, payloads, context


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, required=True)
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    spec = s.platform_spec('arm64')
    text = (repo/spec['workflow']).read_text(encoding='utf-8-sig')
    shell = (repo/spec['initializer']).read_text(encoding='utf-8-sig')
    contract = s.read(repo/spec['contract'])
    workflow(text)
    initialization(shell)
    s.validate_contract(contract, 'arm64', repo)
    rejected = 0
    def reject(action):
        nonlocal rejected
        try:
            action()
        except (ValueError, KeyError):
            rejected += 1
        else:
            raise AssertionError('ARM64 invalid input was accepted')
    for before, after in [('contents: read', 'contents: write'), ('  workflow_dispatch:', '  push:\n  workflow_dispatch:'),
                          ('ubuntu-24.04-arm', 'ubuntu-24.04'), ('--architecture arm64', '--architecture x64'),
                          ('Test-ProjectInvariants.ps1', 'Test-SmallSubset.ps1'), ('host-produce', 'skip-produce'),
                          ('host-consume', 'skip-consume'), ('if: always()', 'if: success()'),
                          ('needs: [validate, produce]', 'needs: produce'), ('distro: [ubuntu, debian, fedora]', 'distro: [ubuntu]'),
                          ('name: linux-51-security-producer-arm64', 'name: old-x64-producer'),
                          ('--input "$RUNNER_TEMP/linux-security-input"', '--input "/old"')]:
        reject(lambda before=before, after=after: workflow(text.replace(before, after)))
    reject(lambda: workflow(text.replace('          name: linux-51-security-producer-arm64\n          path:',
                                        '          run-id: 1\n          name: linux-51-security-producer-arm64\n          path:')))
    for key, value in [('architecture', 'x64'), ('sourceRid', 'ubuntu.22.04-x64'), ('targetRid', 'linux-x64'),
                       ('runner', 'ubuntu-24.04'), ('crossCompilationAllowed', True), ('opencvCommit', '0'*40),
                       ('sdkSha512', '0'*128), ('powerShellSha256', '0'*64), ('separateMinimalUpstreamBuild', True),
                       ('frameworks', {'net10.0': '10.0.15'})]+[(k, True) for k in s.LIMITS]:
        changed = copy.deepcopy(contract)
        changed[key] = value
        reject(lambda changed=changed: s.validate_contract(changed, 'arm64', repo))
    changed = copy.deepcopy(contract)
    changed['imageIdentities']['ubuntu']['configDigest'] = 'sha256:'+'0'*64
    reject(lambda: s.validate_contract(changed, 'arm64', repo))
    changed = copy.deepcopy(contract)
    changed['consumerImages']['fedora'] = 'fedora:44@sha256:'+'0'*64
    reject(lambda: s.validate_contract(changed, 'arm64', repo))
    reject(lambda: s.validate_contract(contract))
    for before, after in [('= aarch64', '= x86_64'), ('--architecture arm64', '--architecture x64'),
                          ('safe.directory "$security_repo"', 'safe.directory "*"'),
                          ('gcc g++ clang clang++ cc c++ cmake ninja', 'gcc g++')]:
        reject(lambda before=before, after=after: initialization(shell.replace(before, after)))
    for manager in ['apt-get', 'dnf']:
        install = next(line for line in shell.splitlines() if manager in line and 'install ' in line and 'python3' in line)
        reject(lambda install=install: initialization(shell.replace(install, install.replace(' git ', ' '))))
    build, files = fixture(repo)
    data = rehash(build, files)
    s.validate_snapshot(build, data, repo, 'arm64')
    reject(lambda: s.validate_snapshot(build, data, repo))
    for kind in ['old-source', 'x64-object', 'x64-probe', 'x64-dnn', 'object-substitution', 'missing-header',
                 'missing-command', 'missing-link', 'installed-code-change', 'probe-failure', 'tool-source', 'publication']:
        b, f = copy.deepcopy(build), copy.deepcopy(files)
        if kind == 'old-source':
            f['source/wire_format.cc'] = b'original vulnerable source'
        elif kind == 'x64-object':
            objects = s.archive_objects(f['library/liblibprotobuf.a'], 183)
            raw = bytearray(objects['wire.o'])
            struct.pack_into('<H', raw, 18, 62)
            objects['wire.o'] = bytes(raw)
            f['library/liblibprotobuf.a'] = ar(objects)
        elif kind in ['x64-probe', 'x64-dnn']:
            name = 'probe/probe' if kind == 'x64-probe' else 'dnn/installed.so'
            raw = bytearray(f[name])
            struct.pack_into('<H', raw, 18, 62)
            f[name] = bytes(raw)
            if kind == 'x64-probe':
                probe = json.loads(f['probe/run.json'])
                probe['binary'] = s.row(f[name], '/probe')
                f['probe/run.json'] = json.dumps(probe).encode()
            else:
                b['installedDnnSha256'] = s.sha(f[name])
        elif kind == 'object-substitution':
            f[b['fixedSourceCompiles'][0]['objectPath']] += b'changed'
        elif kind == 'missing-header':
            f[b['fixedSourceCompiles'][1]['dependenciesPath']] = b'/source/extension_set.cc /build/ext.o'
        elif kind == 'missing-command':
            f['tracking/protobuf.commands.log'] = b'not compiled'
        elif kind == 'missing-link':
            f['tracking/dnn.commands.log'] = b'c++ -shared dnn.o -o libopencv_dnn.so'
        elif kind == 'installed-code-change':
            f['dnn/installed.so'] = f['dnn/installed.so'].replace(b'instructions', b'changed-code')
            b['installedDnnSha256'] = s.sha(f['dnn/installed.so'])
        elif kind == 'probe-failure':
            probe = json.loads(f['probe/run.json'])
            probe['probeExitCode'] = 2
            f['probe/run.json'] = json.dumps(probe).encode()
        elif kind == 'tool-source':
            f['executed/scripts/HostedLinux51Security.py'] += b'changed'
        else:
            b['limits']['publicationAllowed'] = True
        altered = rehash(b, f)
        reject(lambda b=b, altered=altered: s.validate_snapshot(b, altered, repo, 'arm64'))
    ca_bundle = Path('/etc/ssl/certs/ca-certificates.crt')
    roots = ca_bundle.read_bytes() if ca_bundle.is_file() else ''.join(
        ssl.DER_cert_to_PEM_cert(raw) for raw in ssl.create_default_context().get_ca_certs(binary_form=True)).encode('ascii')
    rendered = hosted.render_arm64_initialization(repo, roots)
    s.require(b'__AOT_CA_BUNDLE_BASE64__' not in rendered and b'https://ports.ubuntu.com/ubuntu-ports' in rendered
              and b'APT::Update::Error-Mode "any"' in rendered and b'--architecture arm64' in rendered, 'Verified HTTPS bootstrap differs')
    reject(lambda: hosted.render_arm64_initialization(repo, b'not a CA root bundle'))
    program = hosted.render_consumer_program(repo, 'arm64')
    s.require('RuntimeInformation.ProcessArchitecture == Architecture.Arm64' in program and 'Architecture.X64' not in program,
              'The actual consumer program must require ARM64 before native calls')
    s.require(hosted.render_consumer_program(repo) == (repo/'tools/LinuxPackageModuleSmoke/Program.cs').read_text(encoding='utf-8-sig'),
              'The historical x64 consumer source must retain its platform assertion')
    with tempfile.TemporaryDirectory(prefix='opencv-arm64-consumer-source-') as directory:
        changed = Path(directory)/'tools/LinuxPackageModuleSmoke/Program.cs'
        changed.parent.mkdir(parents=True)
        changed.write_text(program, encoding='utf-8')
        reject(lambda: hosted.render_consumer_program(Path(directory), 'arm64'))
    with patch.object(hosted.platform, 'system', return_value='Linux'), patch.object(hosted.platform, 'machine', return_value='x86_64'):
        reject(lambda: hosted.host(repo, Path('/must-not-create'), 'produce', architecture='arm64'))
    with patch.object(hosted.platform, 'system', return_value='Linux'), patch.object(hosted.platform, 'machine', return_value='aarch64'), patch.dict(hosted.os.environ, {'RUNNER_ARCH': 'X64', 'RUNNER_OS': 'Linux', 'GITHUB_ACTIONS': 'true'}):
        reject(lambda: hosted.host(repo, Path('/must-not-create'), 'produce', architecture='arm64'))
    with tempfile.TemporaryDirectory(prefix='opencv-arm64-security-') as directory, patch.object(s, 'repository_at_commit', return_value=repo):
        root = Path(directory)
        producer, payloads, context = producer_fixture(root, repo, build, files)
        s.validate_producer(root, repo, context, 'arm64')
        for kind in ['old-commit', 'wrong-id', 'wrong-version', 'foreign-rid', 'x64-native', 'native-in-managed', 'duplicate-specification']:
            changed = copy.deepcopy(producer)
            profile = 'managed' if kind == 'native-in-managed' else 'full'
            payload = copy.deepcopy(payloads[profile])
            if kind in ('old-commit', 'wrong-id', 'wrong-version'):
                before, after = {'old-commit': (b'1'*40, b'0'*40), 'wrong-id': (b'linux-arm64', b'linux-x64'),
                                 'wrong-version': (b'5.1.0', b'5.0.0')}[kind]
                payload['package.nuspec'] = payload['package.nuspec'].replace(before, after)
            elif kind == 'duplicate-specification':
                payload['extra.nuspec'] = payload['package.nuspec']
            elif kind == 'native-in-managed':
                payload['runtimes/linux-arm64/native/extra.so'] = files['dnn/installed.so']
            else:
                name = next(n for n in payload if '/native/' in n)
                if kind == 'foreign-rid':
                    payload[name.replace('linux-arm64', 'linux-x64')] = payload.pop(name)
                else:
                    native = bytearray(payload[name]); struct.pack_into('<H', native, 18, 62)
                    payload[name] = bytes(native)
                    row = next(r for r in changed['profiles'][0]['nativeFiles'] if r['path'] == Path(name).name)
                    row.update(s.row(payload[name], Path(name).name))
            entry = next(r for r in changed['packages'] if r['profile'] == profile)
            (root/entry['path']).write_bytes(s.zip_bytes(payload))
            entry.update(s.file_row(root/entry['path'], root))
            s.save(root/'producer.json', changed)
            reject(lambda: s.validate_producer(root, repo, context, 'arm64'))
            (root/entry['path']).write_bytes(s.zip_bytes(payloads[profile]))
        for key, value in [('architecture', 'x64'), ('targetRid', 'linux-x64'), ('runId', 'old-run')]:
            changed = copy.deepcopy(producer); changed[key] = value
            s.save(root/'producer.json', changed)
            reject(lambda: s.validate_producer(root, repo, context, 'arm64'))
        changed = copy.deepcopy(producer); changed['packages'][1] = changed['packages'][0]
        s.save(root/'producer.json', changed)
        reject(lambda: s.validate_producer(root, repo, context, 'arm64'))
        changed = copy.deepcopy(producer); changed['securityBuild']['sha256'] = '0'*64
        s.save(root/'producer.json', changed)
        reject(lambda: s.validate_producer(root, repo, context, 'arm64'))
        changed = copy.deepcopy(producer); changed['packages'][0]['path'] = '../outside.nupkg'
        s.save(root/'producer.json', changed)
        reject(lambda: s.validate_producer(root, repo, context, 'arm64'))
    print(f'HOSTED_LINUX_ARM64_51_SECURITY_WORKFLOW_OK native_runner=ARM64 profiles=2 consumers=3 image_manifests=3 synthetic_snapshot_only=true negatives={rejected} publication=false')


if __name__ == '__main__':
    main()
