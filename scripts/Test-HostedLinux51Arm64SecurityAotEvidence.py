"""Verify actual NativeAOT binaries and execution of the fixed Linux packages."""
import argparse
import copy
import json
import re
import struct
import subprocess
import sys
import zipfile
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts') if Path(__file__).parent.name != 'scripts' else str(Path(__file__).parent))
import HostedLinux51Arm64SecurityAot as h
import HostedLinux51SecurityAot as original
import Linux51Security as s

RUN = 46830912972
COMMIT = '641a46b25bf6d68b6f6b27f24783231a80dc5008'
PREFIX = 'packaging/release/opencv-5.1.0-hosted-linux-arm64-security-aot'
RECORD = PREFIX + '-evidence.json'
SCHEMA = PREFIX + '-evidence.schema.json'
OWN = sorted([SCHEMA, 'scripts/Test-HostedLinux51Arm64SecurityAotEvidence.py', 'scripts/Test-HostedLinux51Arm64SecurityAotEvidence.ps1', 'scripts/HostedLinux51Arm64SecurityAot.py'])
COVERAGE = dict(publishes=2, nativeExecutions=6, distributions=3, profiles=2, nativeEntries=71, publishWarnings=0, independentPngDecode=False)


@dataclass(frozen=True)
class EvidenceScope:
    run: int = RUN
    commit: str = COMMIT
    invariants: int = 155
    prefix: str = PREFIX
    package_set: str = 'arm64'
    verifier_commit: str | None = None
    verifier_inputs: tuple = tuple(OWN)


HISTORICAL = EvidenceScope()


def own_sources(repo, scope=HISTORICAL):
    if scope.verifier_commit is not None:
        repo = s.repository_at_commit(repo, scope.verifier_commit)
    return [s.row((repo / p).read_bytes().replace(b'\r\n', b'\n'), p) for p in scope.verifier_inputs]


def file_row(path, root):
    return dict(path=path.relative_to(root).as_posix(), bytes=path.stat().st_size, sha256=h.aot.digest(path))


def native_elf(data):
    s.require(s.elf(data, 183) in [2, 3], 'Expected actual ARM64 ELF executable/shared library')
    sections = s.elf_sections(data, 183)
    strings = sections['.dynstr']
    dynamic = sections['.dynamic']
    s.require(len(dynamic) % 16 == 0, 'ELF dynamic section alignment differs')
    values = {1: [], 14: [], 15: [], 29: []}
    for at in range(0, len(dynamic), 16):
        tag, value = struct.unpack_from('<qQ', dynamic, at)
        if tag == 0: break
        if tag in values:
            end = strings.find(b'\0', value)
            s.require(0 <= value <= end, 'ELF string range differs')
            values[tag].append(strings[value:end].decode())
    maxima = {}
    for key, ceiling in [('GLIBC', '2.35'), ('GLIBCXX', '3.4.30'), ('CXXABI', '1.3.13')]:
        versions = re.findall(rb'\b' + key.encode() + rb'_(\d+\.\d+(?:\.\d+)?)\x00', strings)
        if versions:
            highest = max((v.decode() for v in versions), key=lambda v: tuple(map(int, v.split('.'))))
            s.require(tuple(map(int, highest.split('.'))) <= tuple(map(int, ceiling.split('.'))), 'ELF symbol floor exceeds consumer baseline')
            maxima[key] = highest
    return dict(machine='AArch64', needed=values[1], symbolMaxima=maxima, rpaths=values[15]+values[29], sonames=values[14])


def validate(record, repo, data, require_artifacts=False, scope=HISTORICAL):
    RUN, COMMIT, PREFIX = scope.run, scope.commit, scope.prefix
    contract_path, record_path, _ = h.package_set_paths(scope.package_set)
    contract = s.read(repo / contract_path)
    h.validate_contract(repo, contract, scope.package_set)
    h.validate_security_evidence(repo, scope.package_set)
    s.require(record['status'] == 'verified-hosted-linux-arm64-security-aot-preview' and record['runId'] == RUN
              and record['executedSourceCommit'] == COMMIT and record['openCvVersion'] == record['packageVersion'] == '5.1.0'
              and record['coverage'] == COVERAGE and record['limits'] == contract['limits']
              and record['invariantsPassed'] == scope.invariants and record['securityEvidence'] == s.file_row(repo / record_path, repo),
              'Security AOT identity, scope or original evidence differs')
    s.require(record['sourceInputs'] == own_sources(repo, scope) and record['evidenceArchive'] == s.row(data, PREFIX + '/evidence.zip'), 'AOT verifier/archive binding differs')
    files = s.unzip(data)
    s.require(record['retainedFiles'] == [s.row(b, p) for p, b in sorted(files.items())], 'AOT retained file inventory differs')
    read = lambda p: json.loads(files[p])
    run, jobs, artifacts = (read(p + '.json') for p in ['run', 'jobs', 'artifacts'])
    s.require(run['id'] == RUN and run['head_sha'] == COMMIT and run['head_branch'] == 'opencv5.x'
              and run['path'] == h.WORKFLOW and run['event'] == 'workflow_dispatch' and run['run_attempt'] == 1
              and run['status'] == 'completed' and run['conclusion'] == 'success'
              and run['repository']['full_name'] == h.aot.REPOSITORY, 'Exact successful manual AOT run required')
    s.require(jobs['total_count'] == len(jobs['jobs']) == 3 and {j['name'] for j in jobs['jobs']} == {'validate', 'aot (full)', 'aot (mini)'}
              and all(j['run_id'] == RUN and j['head_sha'] == COMMIT and j['conclusion'] == 'success' and j['status'] == 'completed' for j in jobs['jobs']), 'Three successful AOT jobs required')
    declared = re.findall(r'^\s+Name = "([^"\n]+)"\s*$', files['executed/scripts/Test-ProjectInvariants.ps1'].decode('utf-8-sig'), re.M)
    log = files['logs/validate.log'].decode('utf-8-sig')
    s.require(len(declared) == scope.invariants and re.findall(r'Z ==> ([^\r\n]+)', log) == re.findall(r'Z <== ([^\r\n]+) passed', log) == declared
              and f'Project invariant guard suite passed. Guards run: {scope.invariants}.' in log, 'Complete ordered AOT invariant execution differs')
    expected = {f'linux-51-security-aot-arm64-{p}' for p in ['full', 'mini']}
    s.require(artifacts['total_count'] == len(artifacts['artifacts']) == len(record['artifacts']) == 2
              and {a['name'] for a in record['artifacts']} == {a['name'] for a in artifacts['artifacts']} == expected, 'Two original AOT artifacts required')
    for a in record['artifacts']:
        raw = next(v for v in artifacts['artifacts'] if v['id'] == a['id'])
        s.require(raw['name'] == a['name'] and raw['digest'] == 'sha256:' + a['archive']['sha256']
                  and raw['size_in_bytes'] == a['archive']['bytes'] and raw['workflow_run']['id'] == RUN
                  and raw['workflow_run']['head_sha'] == COMMIT, 'Original AOT artifact digest differs')
    executed_repo = s.repository_at_commit(repo, COMMIT)
    for path in [h.WORKFLOW, 'scripts/Test-ProjectInvariants.ps1']:
        s.require(files['executed/' + path] == (executed_repo / path).read_bytes(), 'Retained executed AOT workflow/invariants differ from Git')
    validate_variants(record, repo, files, scope)
    validate_bootstrap(repo, files, scope)
    validate_failed_first_attempt(repo, files)
    if require_artifacts: audit_originals(record, repo, files, scope)


def validate_variants(record, repo, files, scope=HISTORICAL):
    RUN, COMMIT = scope.run, scope.commit
    contract_path, _, sources = h.package_set_paths(scope.package_set)
    contract = s.read(repo / contract_path)
    original = h.validate_security_evidence(repo, scope.package_set)
    executed_repo = s.repository_at_commit(repo, COMMIT)
    read = lambda p: json.loads(files[p])
    source_evidence = s.unzip((repo / original['evidenceArchive']['path']).read_bytes())
    source_producer = json.loads(source_evidence['producer/producer.json'])
    for profile in ['full', 'mini']:
        base = profile + '/'
        inputs, producer, execution, receipt = (read(base + p) for p in ['inputs.json', 'build/producer.json', 'execution.json', 'security-aot.json'])
        h.validate_api(original, read(base + 'source-run.json'), read(base + 'source-artifacts.json'))
        source = s.unzip(files[base + 'source-inputs.zip'])
        s.require(list(sorted(source)) == sources and inputs['sourceInputs'] == [s.row(b, p) for p, b in sorted(source.items())]
                  and all(b == (executed_repo / p).read_bytes().replace(b'\r\n', b'\n') for p, b in source.items()), 'Actual AOT source closure differs')
        s.require(inputs['hosted'] is True and inputs['runId'] == execution['runId'] == receipt['runId'] == str(RUN)
                  and inputs['sourceCommit'] == producer['sourceCommit'] == execution['sourceCommit'] == receipt['sourceCommit'] == COMMIT
                  and inputs['profile'] == producer['profile'] == execution['profile'] == receipt['profile'] == profile
                  and inputs['architecture'] == producer['architecture'] == execution['architecture'] == 'arm64'
                  and inputs['packageRunId'] == producer['packageRunId'] == receipt['packageRunId'] == original['runId']
                  and inputs['packageSourceCommit'] == receipt['packageSourceCommit'] == original['executedSourceCommit']
                  and inputs['packageEvidence'] == receipt['securityEvidence'] == record['securityEvidence']
                  and inputs['artifactDownloads'] == [contract['securityArtifact']] and inputs['limits'] == receipt['limits'] == contract['limits']
                  and receipt['sourceInputs'] == inputs['sourceInputs'] and receipt['status'] == record['status'], 'Actual AOT execution/security binding differs')
        for key, path in [('producer', 'build/producer.json'), ('execution', 'execution.json')]:
            s.require(receipt[key] == s.row(files[base + path], path), 'AOT completion receipt differs')
        native = next(p['nativeFiles'] for p in source_producer['profiles'] if p['profile'] == profile)
        s.require(inputs['nativeFiles'] == [dict(name=r['path'], bytes=r['bytes'], sha256=r['sha256']) for r in native], 'AOT original native inventory differs')
        for key, name in [('managedPackage', 'managed'), ('runtimePackage', profile)]:
            package = next(p for p in source_producer['packages'] if p['profile'] == name)
            s.require(inputs[key] == {**package, 'name': Path(package['path']).name}, 'AOT selected a different original package')
            cached = [p for p in producer['packageArchives'] if Path(p['path']).name.casefold() == Path(package['path']).name.casefold()]
            s.require(len(cached) == 1 and cached[0]['bytes'] == package['bytes'] and cached[0]['sha256'] == package['sha256'], 'AOT actual restored package hash differs')
        published = producer['publishedFiles']
        s.require(published == sorted(native + [next(p for p in published if p['path'] == 'HostedLinuxAotConsumer')], key=lambda r: r['path']), 'AOT published payload differs from exact original native bytes')
        s.require(producer['sdkVersion'] == '10.0.401' and producer['runtimeFrameworkVersion'] == '10.0.15'
                  and producer['targetFramework'] == 'net10.0' and producer['runtimeIdentifier'] == 'linux-arm64'
                  and producer['uname'] == 'aarch64' and producer['libc'] == 'glibc 2.35'
                  and producer['trimMode'] == 'partial' and producer['warningCount'] == 0
                  and all(producer[k] is True for k in ['publishAot', 'publishTrimmed', 'publishSingleFile', 'selfContained', 'nugetAuditEnabled', 'nu1903TreatedAsError', 'freshProjectAndCache']), 'AOT native compiler/runtime or publish boundary differs')
        assets = read(base + 'build/project.assets.json')
        for package_id in ['Microsoft.DotNet.ILCompiler', 'runtime.linux-arm64.Microsoft.DotNet.ILCompiler', 'Microsoft.NET.ILLink.Tasks']:
            s.require(package_id + '/10.0.15' in assets['libraries'], 'Actual AOT compiler/linker graph differs')
        for phase in ['restore', 'publish']:
            logs = files[base + 'build/' + phase + '.stdout.log'] + files[base + 'build/' + phase + '.stderr.log']
            s.require(not re.search(rb'(?i)\bwarning\b|\bIL[23]\d{3}\b|\bNU\d{4}\b', logs), 'AOT restore/publish warning present')
        s.require(execution['status'] == 'verified-preview-only' and execution['hosted'] is True
                  and execution['runnerArch'] == 'ARM64' and execution['nativeExecutions'] == 3
                  and execution['publicationAllowed'] is False and execution['activeIdentityPromoted'] is False
                  and len(execution['containers']) == 4, 'AOT native isolated execution boundary differs')
        containers = execution['containers']
        s.require(containers[0]['role'] == 'producer' and containers[0]['image'] == contract['producerImage']
                  and [c['distro'] for c in containers[1:]] == ['ubuntu', 'debian', 'fedora'], 'AOT producer/consumer images differ')
        for c in containers:
            s.require(c['oomKilled'] is False and c['imageOs'] == 'linux' and c['imageArchitecture'] == 'arm64', 'AOT actual architecture or OOM state differs')
        for c, distro in zip(containers[1:], contract['consumers']):
            s.require(c['role'] == 'consumer' and c['image'] == distro['image'] and not c['networks']
                      and len(c['mounts']) == 2 and sorted((m['destination'], m['writable'], m['type']) for m in c['mounts']) == [('/kit', False, 'bind'), ('/results', True, 'bind')], 'AOT network/mount isolation differs')
            folder = base + 'consumers/' + distro['distro'] + '/'
            consumer = read(folder + 'consumer.json')
            s.require(consumer['status'] == 'verified-preview-only' and consumer['architecture'] == 'arm64' and consumer['profile'] == profile
                      and consumer['distro'] == distro['distro'] and (consumer['distroVersion'] == distro['version'] or consumer['distroVersion'].startswith(distro['version'] + '.'))
                      and consumer['libc'] == distro['libc'] and consumer['uname'] == 'aarch64' and consumer['exitCode'] == 0
                      and all(consumer[k] is True for k in ['dotnetAbsent', 'compilerAbsent', 'producerPathsAbsent', 'loaderOverridesAbsent'])
                      and consumer['publishedFiles'] == published, 'Actual AOT consumer userspace/bytes differ')
            for key, path in [('stdout', 'execute.stdout.log'), ('stderr', 'execute.stderr.log'), ('video', 'three-frames.avi')]:
                s.require(consumer[key] == s.row(files[folder + path], path), 'AOT raw execution or video bytes differ')
            stdout = files[folder + 'execute.stdout.log'].decode()
            fields, loaded = {}, []
            for line in stdout.splitlines():
                if '=' not in line: continue
                key, value = line.split('=', 1)
                if key == 'nativeLoaded': loaded.append(value)
                else:
                    s.require(key not in fields, 'Duplicate AOT result field')
                    fields[key] = value
            expected_fields = dict(architecture='Arm64', profile=profile, openCvVersion='5.1.0', managedPackageVersion='5.1.0', nativeAbi='1', runtimeVersion='10.0.15',
                dynamicCodeSupported='false', dynamicCodeCompiled='false', externalClrLoaded='false', pngPixelsExact='true', pngBytes='71',
                videoBackend='CV_MJPEG', videoFrames='3', videoEof='true', modelSha256='326793cdb2fc2da739a715c3f3ff71d09779b389ad29e56bbfccc4313e900744',
                dnn='OpenCV-CPU-identity-values-exact' if profile == 'full' else 'entrypoint-absent', dnnInferenceCount='2' if profile == 'full' else '0')
            s.require(fields == consumer['results'] and all(fields.get(k) == v for k, v in expected_fields.items())
                      and stdout.splitlines()[-1] == 'HOSTED_LINUX_AOT_SMOKE_OK' and int(fields['videoMaxError']) <= 5
                      and fields['videoSha256'] == consumer['video']['sha256'], 'Actual AOT native smoke results differ')
            s.require([PurePosixPath(p).name for p in loaded] == consumer['loadedNativeFiles'] and len(set(loaded)) == (18 if profile == 'full' else 7)
                      and all(str(PurePosixPath(p).parent) == '/consumer/application' for p in loaded), 'Actual AOT loaded native closure differs')
            stderr = files[folder + 'execute.stderr.log'].decode()
            warning = r'\[ WARN:0@\d+(?:\.\d+)?\] global net_impl_backend\.cpp:\d+ setPreferableTarget Targets are not supported by the new graph engine for now'
            s.require(not stderr if profile == 'mini' else len(stderr.splitlines()) <= 1 and all(re.fullmatch(warning, line) for line in stderr.splitlines()), 'Unreviewed AOT runtime diagnostic')


def audit_originals(record, repo, files, scope=HISTORICAL):
    root = repo / record['artifactRoot']
    contract = s.read(repo / h.package_set_paths(scope.package_set)[0])
    for artifact in record['artifacts']:
        archive = repo / artifact['archive']['path']
        s.require(file_row(archive, repo) == artifact['archive'], 'Original AOT artifact ZIP differs')
        folder = root / 'artifacts' / artifact['name']
        with zipfile.ZipFile(archive) as original:
            names = original.namelist()
            s.require(len(names) == len(set(n.casefold() for n in names)) and all(n and not n.startswith('/') and not re.search(r'[:\\]|(?:^|/)\.\.(?:/|$)', n) for n in names), 'Original AOT ZIP path differs')
            for entry in original.infolist():
                if entry.is_dir(): continue
                path = folder / entry.filename
                s.require(path.stat().st_size == entry.file_size, 'Extracted AOT file size differs')
                with original.open(entry) as source, path.open('rb') as target:
                    for block in iter(lambda: source.read(1024 * 1024), b''):
                        s.require(target.read(len(block)) == block, 'Extracted AOT original bytes differ')
                    s.require(not target.read(1), 'Extra original AOT bytes')
        security_zip = folder / 'source-security-producer.zip'
        s.require(security_zip.stat().st_size == contract['securityArtifact']['archive']['bytes'] and h.aot.digest(security_zip) == contract['securityArtifact']['archive']['sha256'], 'Retained original security producer differs')
        producer = s.read(folder / 'build/producer.json')
        for row in producer['publishedFiles']:
            path = folder / 'build/publish' / row['path']
            raw = path.read_bytes()
            s.require(s.row(raw, row['path']) == row, 'Actual published AOT binary differs')
            measured = native_elf(raw)
            if row['path'] == 'HostedLinuxAotConsumer':
                s.require(measured == producer['executableElf'] and not any(re.search(r'coreclr|hostfxr|clrjit', p, re.I) for p in measured['needed']), 'Actual native executable ELF/CLR boundary differs')
            elif row['path'] == 'libJYPPX.OpenCV.Native.so' or row['path'].endswith('.so.5.1.0'):
                expected = next(p for p in producer['nativeElf'] if p['name'] == row['path'])
                s.require(expected == dict(name=row['path'], **measured) and measured['rpaths'] == ['$ORIGIN'], 'Actual package ELF loader/symbol evidence differs')


def collect(repo, root, scope=HISTORICAL):
    RUN, COMMIT, PREFIX = scope.run, scope.commit, scope.prefix
    contract_path, record_path, _ = h.package_set_paths(scope.package_set)
    files = {p + '.json': (root / (p + '.json')).read_bytes() for p in ['run', 'jobs', 'artifacts']}
    for job in json.loads(files['jobs.json'])['jobs']:
        files['logs/' + job['name'] + '.log'] = (root / f"{job['id']}-job.log").read_bytes()
    for path in [h.WORKFLOW, 'scripts/Test-ProjectInvariants.ps1']:
        files['executed/' + path] = subprocess.check_output(['git', 'show', COMMIT + ':' + path], cwd=repo)
    for profile in ['full', 'mini']:
        folder = root / 'artifacts' / ('linux-51-security-aot-arm64-' + profile)
        for path in folder.rglob('*'):
            relative = path.relative_to(folder)
            if path.is_file() and relative.as_posix() != 'source-security-producer.zip' and not (relative.parts[:2] == ('build', 'publish')):
                files[profile + '/' + relative.as_posix()] = path.read_bytes()
    failed = repo / 'artifacts/opencv-5.1.0-linux-arm64-security-aot/46829484520'
    for name in ['run.json', 'jobs.json', 'artifacts.json', 'failed-validation-audit.json']:
        files['failed-first-attempt/' + name] = (failed / name).read_bytes()
    files['failed-first-attempt/validate.log'] = (failed / '143282712131-job.log').read_bytes()
    for name in [h.WORKFLOW, 'scripts/Test-DotNetSdkToolchainReproducibility.ps1']:
        files['failed-first-attempt/executed/' + name] = subprocess.check_output(['git', 'show', '0e78f5f608983d8972f77d03c7f7355c0ae44640:' + name], cwd=repo)
    data = s.zip_bytes(files)
    artifacts = [dict(id=a['id'], name=a['name'], archive=file_row(root / (a['name'] + '.zip'), repo)) for a in json.loads(files['artifacts.json'])['artifacts']]
    record = dict(schemaVersion=1, status='verified-hosted-linux-arm64-security-aot-preview', runId=RUN, executedSourceCommit=COMMIT,
        openCvVersion='5.1.0', packageVersion='5.1.0', coverage=COVERAGE, limits=s.read(repo / contract_path)['limits'], invariantsPassed=scope.invariants,
        securityEvidence=s.file_row(repo / record_path, repo), sourceInputs=own_sources(repo, scope), artifactRoot=root.relative_to(repo).as_posix(),
        artifacts=artifacts, evidenceArchive=s.row(data, PREFIX + '/evidence.zip'), retainedFiles=[s.row(b, p) for p, b in sorted(files.items())])
    record['$schema'] = Path(PREFIX + '-evidence.schema.json').name
    validate(record, repo, data, True, scope)
    (repo / PREFIX).mkdir(parents=True, exist_ok=True)
    (repo / PREFIX / 'evidence.zip').write_bytes(data)
    s.save(repo / (PREFIX + '-evidence.json'), record)


def validate_bootstrap(repo, files, scope=HISTORICAL):
    executed = s.repository_at_commit(repo, scope.commit)
    contract = s.read(repo / h.CONTRACT)
    jobs = json.loads(files['jobs.json'])['jobs']
    s.require(all('ubuntu-24.04-arm' in j['labels'] for j in jobs if j['name'] != 'validate'), 'Native ARM64 AOT runner labels required')
    for profile in ['full', 'mini']:
        base = profile + '/'
        inputs = json.loads(files[base + 'inputs.json'])
        receipt = json.loads(files[base + 'security-aot.json'])
        trust = json.loads(files[base + 'source-bootstrap.json'])
        payload = s.unzip(files[base + 'source-bootstrap.zip'])
        s.require(trust['origin'] == dict(kind='linux-system-ca-bundle', path='/etc/ssl/certs/ca-certificates.crt'), 'Linux runner CA origin differs')
        rendered, expected = original.render_bootstrap(executed, payload['runner-ca-certificates.pem'], trust['origin'])
        s.require(payload == rendered and trust == expected == inputs['bootstrapTrust'] == receipt['bootstrapTrust'], 'Authenticated ARM64 bootstrap bytes/trust differ')
        marker = 'HOSTED_LINUX_AOT_HTTPS_BOOTSTRAP ca_sha256=' + s.sha(payload['runner-ca-certificates.pem'])
        for tail in ['producer-bootstrap.stdout.log'] + ['consumers/' + d + '/bootstrap.stdout.log' for d in ['ubuntu', 'debian', 'fedora']]:
            s.require(files[base + tail].decode('utf-8-sig').splitlines().count(marker) == 1, 'Actual ARM64 HTTPS trust marker differs')
        execution = json.loads(files[base + 'execution.json'])
        for container in execution['containers']:
            distro = container.get('distro', 'ubuntu')
            s.require(container['imageId'] == contract['imageIdentities'][distro]['configDigest'], 'Actual native ARM64 container image config differs')


def validate_failed_first_attempt(repo, files):
    base = 'failed-first-attempt/'
    run, jobs, artifacts, audit = (json.loads(files[base + name + '.json']) for name in ['run', 'jobs', 'artifacts', 'failed-validation-audit'])
    commit = '0e78f5f608983d8972f77d03c7f7355c0ae44640'
    s.require(run['id'] == 46829484520 and run['head_sha'] == commit and run['path'] == h.WORKFLOW
        and run['event'] == 'workflow_dispatch' and run['status'] == 'completed' and run['conclusion'] == 'failure'
        and run['run_attempt'] == 1 and run['repository']['full_name'] == h.aot.REPOSITORY,
        'First failed validation identity must be retained')
    s.require(jobs['total_count'] == len(jobs['jobs']) == 3
        and {j['name']: j['conclusion'] for j in jobs['jobs']} == {'validate': 'failure', 'aot (full)': 'success', 'aot (mini)': 'success'}
        and all(j['head_sha'] == commit and j['run_id'] == 46829484520 for j in jobs['jobs']), 'First failed validation job boundary differs')
    log = files[base + 'validate.log'].decode('utf-8-sig')
    started = re.findall(r'Z ==> ([^\r\n]+)', log)
    passed = re.findall(r'Z <== ([^\r\n]+) passed', log)
    s.require(len(passed) == 16 and started[:-1] == passed and started[-1] == '.NET SDK toolchain reproducibility'
        and 'Workflow file set must remain exact for SDK setup audit' in log
        and audit['full155SuitePassed'] is False and audit['conclusion'] == 'failure' and audit['orderedGuardsPassed'] == 16,
        'First failed validation must not imply a full suite pass')
    s.require(artifacts['total_count'] == len(artifacts['artifacts']) == 2
        and {a['name'] for a in artifacts['artifacts']} == {'linux-51-security-aot-arm64-full', 'linux-51-security-aot-arm64-mini'},
        'First AOT artifact metadata closure differs')
    expected = {
        'linux-51-security-aot-arm64-full': (15579353906, 152359517, 'b7fb443c577af7703153771ef75cdb5244c65e6d7f98e8650feb9709a68c98d9'),
        'linux-51-security-aot-arm64-mini': (15579179423, 128126012, 'e98f2791230c1c5f19d9769c6ff73433f55ee122cc273b832c399ad4f3ea0011')}
    s.require(artifacts['artifacts'] == audit['artifacts'], 'First artifact API/audit binding differs')
    for artifact in artifacts['artifacts']:
        identity, size, digest = expected[artifact['name']]
        s.require(artifact['id'] == identity and artifact['size_in_bytes'] == size and artifact['digest'] == 'sha256:' + digest
            and artifact['workflow_run']['id'] == 46829484520 and artifact['workflow_run']['head_sha'] == commit,
            'First original AOT artifact identity differs')
    old = s.repository_at_commit(repo, commit)
    for name in [h.WORKFLOW, 'scripts/Test-DotNetSdkToolchainReproducibility.ps1']:
        s.require(files[base + 'executed/' + name] == (old / name).read_bytes(), 'Failed executed source differs from Git')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument('--collect', type=Path)
    parser.add_argument('--require-artifacts', action='store_true')
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    if args.collect: collect(repo, args.collect.absolute())
    record = s.read(repo / RECORD)
    data = (repo / record['evidenceArchive']['path']).read_bytes()
    validate(record, repo, data, args.require_artifacts)
    rejected = 0
    for mutation in [lambda r: r.update(runId=RUN-1), lambda r: r.update(executedSourceCommit='0'*40),
                     lambda r: r['coverage'].update(nativeExecutions=2), lambda r: r['securityEvidence'].update(sha256='0'*64),
                     lambda r: r['sourceInputs'].pop()] + [lambda r, k=k: r['limits'].update({k: True}) for k in record['limits']]:
        altered = copy.deepcopy(record)
        mutation(altered)
        try: validate(altered, repo, data)
        except ValueError: rejected += 1
        else: raise ValueError('Forged security AOT evidence accepted')
    for path, mutation in [('failed-first-attempt/run.json', lambda r: r.update(conclusion='success')),
            ('failed-first-attempt/failed-validation-audit.json', lambda r: r.update(full155SuitePassed=True)),
            ('run.json', lambda r: r.update(conclusion='failure')),
            ('full/inputs.json', lambda r: r.update(hosted=False)),
            ('mini/build/producer.json', lambda r: r['packageArchives'].pop()),
            ('full/execution.json', lambda r: r['containers'][1].update(networks=['bridge'])),
            ('mini/consumers/debian/consumer.json', lambda r: r['results'].update(dynamicCodeSupported='true'))]:
        files = s.unzip(data)
        item = json.loads(files[path]); mutation(item); files[path] = json.dumps(item).encode()
        changed = s.zip_bytes(files)
        altered = copy.deepcopy(record); altered['evidenceArchive'] = s.row(changed, altered['evidenceArchive']['path'])
        altered['retainedFiles'] = [s.row(b, p) for p, b in sorted(files.items())]
        try: validate(altered, repo, changed)
        except ValueError: rejected += 1
        else: raise ValueError('Rehashed inner security AOT alteration accepted')
    for kind in ['restored-package', 'network', 'jit-result', 'architecture', 'bootstrap-origin', 'bootstrap-script', 'image', 'source-snapshot', 'first-artifact']:
        files = s.unzip(data)
        if kind in ['restored-package', 'network']:
            path = 'full/build/producer.json' if kind == 'restored-package' else 'full/execution.json'
            value = json.loads(files[path])
            if kind == 'restored-package':
                cached = next(p for p in value['packageArchives'] if Path(p['path']).name.casefold().startswith('jyppx.opencv.csharp.api.'))
                cached['sha256'] = '0' * 64
            else: value['containers'][1]['networks'] = ['bridge']
            files[path] = json.dumps(value).encode()
            receipt = json.loads(files['full/security-aot.json'])
            key = 'producer' if kind == 'restored-package' else 'execution'
            receipt[key] = s.row(files[path], path.removeprefix('full/'))
            files['full/security-aot.json'] = json.dumps(receipt).encode()
        elif kind == 'architecture':
            for path in ['full/inputs.json', 'full/build/producer.json', 'full/execution.json']:
                item = json.loads(files[path]); item['architecture'] = 'x64'; files[path] = json.dumps(item).encode()
            receipt = json.loads(files['full/security-aot.json'])
            receipt['producer'] = s.row(files['full/build/producer.json'], 'build/producer.json')
            receipt['execution'] = s.row(files['full/execution.json'], 'execution.json')
            files['full/security-aot.json'] = json.dumps(receipt).encode()
        elif kind in ['bootstrap-origin', 'bootstrap-script']:
            trust = json.loads(files['full/source-bootstrap.json'])
            if kind == 'bootstrap-origin': trust['origin']['path'] = '/untrusted/custom.pem'
            else:
                payload = s.unzip(files['full/source-bootstrap.zip'])
                payload['Initialize-HostedLinux51Aot.sh'] += b'\necho changed\n'
                trust['files'] = [s.row(b, p) for p, b in sorted(payload.items())]
                files['full/source-bootstrap.zip'] = s.zip_bytes(payload)
            files['full/source-bootstrap.json'] = json.dumps(trust).encode()
            for path in ['full/inputs.json', 'full/security-aot.json']:
                item = json.loads(files[path]); item['bootstrapTrust'] = trust; files[path] = json.dumps(item).encode()
        elif kind == 'image':
            item = json.loads(files['full/execution.json']); item['containers'][1]['imageId'] = 'sha256:' + '0' * 64
            files['full/execution.json'] = json.dumps(item).encode()
            receipt = json.loads(files['full/security-aot.json']); receipt['execution'] = s.row(files['full/execution.json'], 'execution.json')
            files['full/security-aot.json'] = json.dumps(receipt).encode()
        elif kind == 'first-artifact':
            item = json.loads(files['failed-first-attempt/artifacts.json']); item['artifacts'][0]['id'] = 1
            files['failed-first-attempt/artifacts.json'] = json.dumps(item).encode()
            audit = json.loads(files['failed-first-attempt/failed-validation-audit.json']); audit['artifacts'] = item['artifacts']
            files['failed-first-attempt/failed-validation-audit.json'] = json.dumps(audit).encode()
        elif kind == 'source-snapshot':
            source = s.unzip(files['full/source-inputs.zip']); source[h.WORKFLOW] += b'\n# altered source\n'
            files['full/source-inputs.zip'] = s.zip_bytes(source)
            rows = [s.row(b, p) for p, b in sorted(source.items())]
            for path in ['full/inputs.json', 'full/security-aot.json']:
                item = json.loads(files[path]); item['sourceInputs'] = rows; files[path] = json.dumps(item).encode()
        else:
            folder = 'mini/consumers/debian/'
            consumer = json.loads(files[folder + 'consumer.json'])
            consumer['results']['dynamicCodeSupported'] = 'true'
            stdout = files[folder + 'execute.stdout.log'].replace(b'dynamicCodeSupported=false', b'dynamicCodeSupported=true')
            files[folder + 'execute.stdout.log'] = stdout
            consumer['stdout'] = s.row(stdout, 'execute.stdout.log')
            files[folder + 'consumer.json'] = json.dumps(consumer).encode()
        changed = s.zip_bytes(files)
        altered = copy.deepcopy(record); altered['evidenceArchive'] = s.row(changed, altered['evidenceArchive']['path'])
        altered['retainedFiles'] = [s.row(b, p) for p, b in sorted(files.items())]
        try: validate(altered, repo, changed)
        except ValueError: rejected += 1
        else: raise ValueError('Rehashed deep security AOT substitution accepted: ' + kind)
    print(f'ARM64_SECURITY_AOT_EVIDENCE_OK run={RUN} publishes=2 executions=6 negatives={rejected} publication=false')


if __name__ == '__main__':
    main()
