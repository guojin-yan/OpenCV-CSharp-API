"""Check native ARM64 AOT inputs, authenticated bootstrap and workflow boundaries."""
import argparse
import copy
import importlib.util
import json
import re
import tempfile
from pathlib import Path

import HostedLinux51Arm64SecurityAot as hosted
import HostedLinux51SecurityAot as original
import Linux51Security as security


def workflow(text):
    security.require(re.search(r'^on:\n  workflow_dispatch:\n', text, re.M)
        and not re.search(r'(?m)^  (?:push|pull_request|schedule|workflow_call|workflow_run):|(?i:contents|packages|id-token):\s*write|--local-artifact|nuget\s+push|gh\s+release|continue-on-error|--package-set', text),
        'Manual read-only exact ARM64 AOT workflow required')
    jobs = text.split('jobs:\n', 1)[1]
    security.require(re.findall(r'^  ([a-z]+):$', jobs, re.M) == ['validate', 'aot']
        and re.findall(r'^    runs-on: (.+)$', jobs, re.M) == ['ubuntu-24.04', 'ubuntu-24.04-arm']
        and text.count('fetch-depth: 0') == 2
        and text.count("if: github.repository == 'guojin-yan/OpenCV-CSharp-API'") == 2,
        'Fresh validation and native ARM64 AOT jobs required')
    for token in ['Initialize-UpstreamMapSourceEvidence.ps1', 'Test-ProjectInvariants.ps1',
        '10.0.401\n            9.0.316\n            8.0.423', 'actions: read',
        'profile: [full, mini]', 'fail-fast: false',
        'HostedLinux51Arm64SecurityAot.py prepare --repository "$GITHUB_WORKSPACE"',
        'HostedLinux51Arm64SecurityAot.py host --output', 'if: always()',
        'name: linux-51-security-aot-arm64-${{ matrix.profile }}',
        '/source-*.zip', '/build', '/consumers', '/security-aot.json']:
        security.require(token in text, 'Missing ARM64 AOT validation, execution or retention: ' + token)
    security.require(text.index('Initialize-UpstreamMapSourceEvidence.ps1') < text.index('Test-ProjectInvariants.ps1')
        and text.count('GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}') == 1,
        'Source initialization or scoped read token differs')
    actions = re.findall(r'uses: ([^\s#]+)', text)
    security.require(actions == [
        'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1',
        'actions/setup-dotnet@a98b56852c35b8e3190ac28c8c2271da59106c68',
        'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1',
        'actions/upload-artifact@043fb46d1a93c77aae656e7c1c64a875d1fc6a0a'],
        'Reviewed immutable workflow action identities required')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, default=Path(__file__).resolve().parents[1])
    repo = parser.parse_args().repository_root.resolve()
    contract = security.read(repo / hosted.CONTRACT)
    hosted.validate_contract(repo, contract)
    record = hosted.validate_security_evidence(repo)
    security.validate_arm64_images(security.read(repo / security.platform_spec('arm64')['contract']), repo)
    text = (repo / hosted.WORKFLOW).read_text(encoding='utf-8-sig')
    workflow(text)
    spec = importlib.util.spec_from_file_location('security_aot_bootstrap_guard', repo / 'scripts/Test-HostedLinux51SecurityAotWorkflow.py')
    guard = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(guard)
    bootstrap = (repo / original.HTTPS_BOOTSTRAP).read_text(encoding='utf-8-sig')
    guard.bootstrap(bootstrap)
    security.require('s|http://ports.ubuntu.com/ubuntu-ports|https://ports.ubuntu.com/ubuntu-ports|g' in bootstrap,
        'Authenticated ARM64 Ubuntu ports mirror required')
    security.require(all((repo / p).is_file() for p in hosted.SOURCES)
        and len(hosted.SOURCES) == len(set(hosted.SOURCES)), 'Exact AOT source closure missing')
    implementation = (repo / 'scripts/HostedLinux51Arm64SecurityAot.py').read_text(encoding='utf-8')
    for token in ['validate_api(record, run, artifacts)', 'original.extract_verified(archive, source',
        "security.validate_producer(source, repo, context, 'arm64')", 'verifier.validate(', 'aot.host(args)',
        "os.environ.get('RUNNER_ARCH') == 'ARM64'", 'original.render_bootstrap(repo, ca_bytes, origin)']:
        security.require(token in implementation, 'Missing ARM64 verification boundary: ' + token)
    rejected = 0

    def reject(action):
        nonlocal rejected
        try: action()
        except ValueError: rejected += 1
        else: raise ValueError('Altered ARM64 AOT boundary accepted')

    for key in ['publicationAllowed', 'activeIdentityPromoted', 'crossCompilationAllowed']:
        value = copy.deepcopy(contract); value[key] = True
        reject(lambda: hosted.validate_contract(repo, value))
    for key in contract['limits']:
        value = copy.deepcopy(contract); value['limits'][key] = True
        reject(lambda: hosted.validate_contract(repo, value))
    for key, wrong in [('securityRun', 46653336105), ('securitySourceCommit', '0' * 40),
        ('executions', 2), ('securityArtifact', security.read(repo / original.REFRESH_CONTRACT)['securityArtifact'])]:
        value = copy.deepcopy(contract); value[key] = wrong
        reject(lambda: hosted.validate_contract(repo, value))
    for key, wrong in [('name', 'x64'), ('rid', 'linux-x64'), ('runner', 'ubuntu-24.04'),
        ('uname', 'x86_64'), ('dockerPlatform', 'linux/amd64'), ('sdkSha512', '0' * 128)]:
        value = copy.deepcopy(contract); value['architectures'][0][key] = wrong
        reject(lambda: hosted.validate_contract(repo, value))
    for key, wrong in [('scheme', 'http'), ('caSource', 'inline-untrusted'),
        ('ubuntuMirror', 'https://untrusted.invalid/ubuntu'), ('aptSignatureValidationRequired', False), ('allIndicesRequired', False)]:
        value = copy.deepcopy(contract); value['aptBootstrap'][key] = wrong
        reject(lambda: hosted.validate_contract(repo, value))
    for package_set in ['original', 'refreshed', 'latest']:
        reject(lambda: hosted.package_set_paths(package_set))
    for before, after in [('contents: read', 'contents: write'), ('profile: [full, mini]', 'profile: [full]'),
        ('runs-on: ubuntu-24.04-arm', 'runs-on: ubuntu-24.04'),
        ('  workflow_dispatch:', '  push:\n  workflow_dispatch:'),
        ('Test-ProjectInvariants.ps1', 'unverified.ps1'),
        ('HostedLinux51Arm64SecurityAot.py prepare', 'HostedLinux51Arm64SecurityAot.py prepare --local-artifact old.zip'),
        ('if: always()', 'if: success()'), ('/source-*.zip', '/missing'),
        ('linux-51-security-aot-arm64-', 'linux-51-security-aot-x64-'),
        ('3d3c42e5aac5ba805825da76410c181273ba90b1', 'main')]:
        reject(lambda: workflow(text.replace(before, after)))
    ca, origin = original.system_ca_bundle()
    payload, trust = original.render_bootstrap(repo, ca, origin)
    security.require(payload['runner-ca-certificates.pem'] == ca
        and trust == dict(origin=origin, files=[security.row(b, p) for p, b in sorted(payload.items())]),
        'Measured system CA bootstrap differs')
    reject(lambda: original.render_bootstrap(repo, b'not a CA bundle', origin))
    reject(lambda: original.render_bootstrap(repo, ca, dict(kind='downloaded', path='untrusted')))
    files = security.unzip((repo / record['evidenceArchive']['path']).read_bytes())
    run, artifacts = (json.loads(files[p + '.json']) for p in ['run', 'artifacts'])
    hosted.validate_api(record, run, artifacts)
    for key, wrong in [('conclusion', 'failure'), ('head_sha', '0' * 40), ('run_attempt', 2),
        ('head_branch', 'other'), ('path', security.WORKFLOW)]:
        value = copy.deepcopy(run); value[key] = wrong
        reject(lambda: hosted.validate_api(record, value, artifacts))
    for kind in ['digest', 'duplicate', 'expired', 'source', 'size']:
        value = copy.deepcopy(artifacts)
        if kind == 'digest': value['artifacts'][0]['digest'] = 'sha256:' + '0' * 64
        elif kind == 'duplicate': value['artifacts'][0] = copy.deepcopy(value['artifacts'][1])
        elif kind == 'expired': value['artifacts'][0]['expired'] = True
        elif kind == 'size': value['artifacts'][0]['size_in_bytes'] += 1
        else: value['artifacts'][0]['workflow_run']['head_sha'] = '0' * 40
        reject(lambda: hosted.validate_api(record, run, value))
    with tempfile.TemporaryDirectory(prefix='arm64-security-aot-') as temporary:
        root = Path(temporary); archive = root / 'fixture.zip'
        raw = security.zip_bytes({'verified.txt': b'fixed exact input'}); archive.write_bytes(raw)
        original.extract_verified(archive, root / 'good', security.row(raw, 'fixture.zip'))
        wrong = security.row(raw, 'fixture.zip'); wrong['sha256'] = '0' * 64
        reject(lambda: original.extract_verified(archive, root / 'wrong', wrong))
        raw = security.zip_bytes({'../escape.txt': b'untrusted'}); archive.write_bytes(raw)
        reject(lambda: original.extract_verified(archive, root / 'unsafe', security.row(raw, 'fixture.zip')))
        security.require(not (root / 'unsafe').exists() and not (root / 'escape.txt').exists()
            and not (root / 'wrong').exists(), 'Invalid artifact wrote output')
    print(f'ARM64_SECURITY_AOT_WORKFLOW_OK profiles=2 distributions=3 expected_executions=6 negatives={rejected} publication=false')


if __name__ == '__main__':
    main()
