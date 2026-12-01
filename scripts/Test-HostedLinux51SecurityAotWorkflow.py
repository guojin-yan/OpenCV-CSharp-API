"""Check the security-package AOT workflow and reject altered original inputs."""
import argparse
import copy
import json
import re
import tempfile
from pathlib import Path

import HostedLinux51SecurityAot as hosted
import Linux51Security as security


def workflow(text):
    security.require(re.search(r'^on:\n  workflow_dispatch:\n', text, re.M)
                     and not re.search(r'(?m)^  (?:push|pull_request|schedule|workflow_call|workflow_run):|(?i:contents|packages|id-token):\s*write|--local-artifact|nuget\s+push|gh\s+release', text),
                     'Manual read-only hosted AOT workflow required')
    jobs = text.split('jobs:\n', 1)[1]
    security.require(re.findall(r'^  ([a-z]+):$', jobs, re.M) == ['validate', 'aot']
                     and len(re.findall(r'^    runs-on: ubuntu-24\.04$', jobs, re.M)) == 2
                     and text.count('fetch-depth: 0') == 2
                     and text.count("if: github.repository == 'guojin-yan/OpenCV-CSharp-API'") == 2,
                     'Fresh native x64 validation and AOT jobs required')
    for token in ['Initialize-UpstreamMapSourceEvidence.ps1', 'Test-ProjectInvariants.ps1',
                  '10.0.401\n            9.0.316\n            8.0.423', 'actions: read',
                  'profile: [full, mini]', 'fail-fast: false', 'HostedLinux51SecurityAot.py prepare',
                  'HostedLinux51SecurityAot.py host', 'if: always()',
                  'name: linux-51-security-aot-x64-${{ matrix.profile }}',
                  '/source-*.zip', '/build', '/consumers', '/security-aot.json']:
        security.require(token in text, 'Missing AOT validation, execution or retention: ' + token)
    security.require(text.index('Initialize-UpstreamMapSourceEvidence.ps1') < text.index('Test-ProjectInvariants.ps1')
                     and text.count('GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}') == 1
                     and text.count('--package-set refreshed') == 1
                     and re.search(r'HostedLinux51SecurityAot\.py prepare --package-set refreshed --repository ', text)
                     and '--package-set original' not in text,
                     'Source initialization or scoped API read token differs')


def bootstrap(text):
    for token in ['__AOT_CA_BUNDLE_BASE64__', 'base64 --decode',
                  "s|http://archive.ubuntu.com/ubuntu|https://azure.archive.ubuntu.com/ubuntu|g",
                  "s|http://security.ubuntu.com/ubuntu|https://azure.archive.ubuntu.com/ubuntu|g",
                  'https://deb.debian.org/debian', 'https://security.debian.org/debian-security',
                  'Acquire::https::CaInfo "/tmp/opencv-aot-runner-ca.pem";',
                  'APT::Update::Error-Mode "any";', 'HOSTED_LINUX_AOT_HTTPS_BOOTSTRAP ca_sha256=']:
        security.require(token in text, 'Required authenticated HTTPS bootstrap boundary missing: ' + token)
    security.require(not re.search(r'(?i)verify-(?:peer|host)|trusted\s*=\s*yes|allow-unauthenticated|allowinsecurerepositories|--insecure', text),
                     'HTTPS or APT authentication cannot be disabled')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, default=Path(__file__).resolve().parents[1])
    repo = parser.parse_args().repository_root.resolve()
    contract = security.read(repo / hosted.CONTRACT)
    hosted.validate_contract(repo, contract)
    record = hosted.validate_security_evidence(repo)
    refreshed = security.read(repo / hosted.REFRESH_CONTRACT)
    hosted.validate_contract(repo, refreshed, 'refreshed')
    refresh_record = hosted.validate_security_evidence(repo, 'refreshed')
    text = (repo / hosted.WORKFLOW).read_text(encoding='utf-8-sig').replace('\r\n', '\n')
    workflow(text)
    bootstrap_text = (repo / hosted.HTTPS_BOOTSTRAP).read_text(encoding='utf-8-sig')
    bootstrap(bootstrap_text)
    security.require(hosted.HTTPS_BOOTSTRAP in hosted.REFRESH_SOURCES and hosted.HTTPS_BOOTSTRAP not in hosted.SOURCES,
                     'Refreshed bootstrap must retain a separate source snapshot')
    implementation = (repo / 'scripts/HostedLinux51SecurityAot.py').read_text(encoding='utf-8')
    for token in ['validate_api(record, run, artifacts)', 'extract_verified(archive, source',
                  'security.validate_producer(', 'verifier.validate(', 'aot.host(args)',
                  "inputs['hosted']", 'source-inputs.zip', "nativeFiles=[dict(name=r['path']",
                  'render_bootstrap(repo, ca_bytes, origin)', 'source-bootstrap.zip', "inputs['bootstrapTrust']"]:
        security.require(token in implementation, 'Security AOT input/execution binding removed: ' + token)
    rejected = 0

    def reject(action):
        nonlocal rejected
        try:
            action()
        except ValueError:
            rejected += 1
        else:
            raise ValueError('Altered security AOT boundary was accepted')

    for key in ['publicationAllowed', 'activeIdentityPromoted', 'crossCompilationAllowed']:
        changed = copy.deepcopy(contract)
        changed[key] = True
        reject(lambda: hosted.validate_contract(repo, changed))
    for key in contract['limits']:
        changed = copy.deepcopy(contract)
        changed['limits'][key] = True
        reject(lambda: hosted.validate_contract(repo, changed))
    for key, value in [('securityRun', 1), ('securitySourceCommit', '0' * 40), ('executions', 2)]:
        changed = copy.deepcopy(contract)
        changed[key] = value
        reject(lambda: hosted.validate_contract(repo, changed))
    changed = copy.deepcopy(contract)
    changed['architectures'][0]['name'] = 'arm64'
    reject(lambda: hosted.validate_contract(repo, changed))
    changed = copy.deepcopy(contract)
    changed['securityArtifact']['archive']['sha256'] = '0' * 64
    reject(lambda: hosted.validate_contract(repo, changed))
    reject(lambda: hosted.package_set_paths('latest'))
    reject(lambda: hosted.validate_contract(repo, contract, 'refreshed'))
    reject(lambda: hosted.validate_contract(repo, refreshed, 'original'))
    for key in ['publicationAllowed', 'activeIdentityPromoted', 'crossCompilationAllowed']:
        changed = copy.deepcopy(refreshed); changed[key] = True
        reject(lambda: hosted.validate_contract(repo, changed, 'refreshed'))
    for key in refreshed['limits']:
        changed = copy.deepcopy(refreshed); changed['limits'][key] = True
        reject(lambda: hosted.validate_contract(repo, changed, 'refreshed'))
    for key, value in [('securityRun', record['runId']), ('securitySourceCommit', record['executedSourceCommit']),
                       ('securityArtifact', contract['securityArtifact']), ('executions', 2)]:
        changed = copy.deepcopy(refreshed); changed[key] = value
        reject(lambda: hosted.validate_contract(repo, changed, 'refreshed'))
    changed = copy.deepcopy(refreshed); changed['securityArtifact']['archive']['sha256'] = '0' * 64
    reject(lambda: hosted.validate_contract(repo, changed, 'refreshed'))
    for key, value in [('scheme', 'http'), ('caSource', 'inline-untrusted'), ('ubuntuMirror', 'https://untrusted.invalid/ubuntu'),
                       ('aptSignatureValidationRequired', False), ('allIndicesRequired', False)]:
        changed = copy.deepcopy(refreshed); changed['aptBootstrap'][key] = value
        reject(lambda: hosted.validate_contract(repo, changed, 'refreshed'))
    for before, after in [('https://azure.archive.ubuntu.com/ubuntu', 'http://azure.archive.ubuntu.com/ubuntu'),
                          ('https://azure.archive.ubuntu.com/ubuntu', 'https://untrusted.invalid/ubuntu'),
                          ('https://deb.debian.org/debian', 'http://deb.debian.org/debian'),
                          ('https://security.debian.org/debian-security', 'https://untrusted.invalid/debian-security'),
                          ('APT::Update::Error-Mode "any";', ''),
                          ('Acquire::https::CaInfo "/tmp/opencv-aot-runner-ca.pem";', ''),
                          ('__AOT_CA_BUNDLE_BASE64__', '')]:
        reject(lambda: bootstrap(bootstrap_text.replace(before, after)))
    for addition in ['Acquire::https::Verify-Peer "false";', 'trusted=yes', '--allow-unauthenticated', '--insecure']:
        reject(lambda: bootstrap(bootstrap_text + '\n' + addition))
    ca_bytes, origin = hosted.system_ca_bundle()
    payload, trust = hosted.render_bootstrap(repo, ca_bytes, origin)
    security.require(trust == dict(origin=origin, files=[security.row(b, p) for p, b in sorted(payload.items())])
                     and payload['runner-ca-certificates.pem'] == ca_bytes
                     and b'__AOT_CA_BUNDLE_BASE64__' not in payload['Initialize-HostedLinux51Aot.sh'], 'Rendered HTTPS bootstrap differs')
    reject(lambda: hosted.render_bootstrap(repo, b'not a certificate bundle', origin))
    reject(lambda: hosted.render_bootstrap(repo, ca_bytes, dict(kind='downloaded', path='https://untrusted.invalid/ca.pem')))
    for before, after in [('contents: read', 'contents: write'), ('profile: [full, mini]', 'profile: [full]'),
                          ('runs-on: ubuntu-24.04', 'runs-on: ubuntu-24.04-arm'),
                          ('  workflow_dispatch:', '  push:\n  workflow_dispatch:'),
                          ('Test-ProjectInvariants.ps1', 'unverified.ps1'),
                          ('HostedLinux51SecurityAot.py prepare', 'HostedLinux51SecurityAot.py prepare --local-artifact old.zip'),
                          ('if: always()', 'if: success()'), ('/source-*.zip', '/missing'),
                          ('--package-set refreshed', '--package-set original'),
                          ('--package-set refreshed', ''),
                          ('--package-set refreshed', '--package-set refreshed --package-set original')]:
        reject(lambda: workflow(text.replace(before, after)))

    files = security.unzip((repo / record['evidenceArchive']['path']).read_bytes())
    run = json.loads(files['run.json'])
    artifacts = json.loads(files['artifacts.json'])
    hosted.validate_api(record, run, artifacts)
    for key, value in [('conclusion', 'failure'), ('head_sha', '0' * 40), ('run_attempt', 2), ('head_branch', 'other')]:
        altered = copy.deepcopy(run)
        altered[key] = value
        reject(lambda: hosted.validate_api(record, altered, artifacts))
    for kind in ['digest', 'duplicate', 'expired', 'source']:
        altered = copy.deepcopy(artifacts)
        if kind == 'digest': altered['artifacts'][0]['digest'] = 'sha256:' + '0' * 64
        elif kind == 'duplicate': altered['artifacts'][0] = copy.deepcopy(altered['artifacts'][1])
        elif kind == 'expired': altered['artifacts'][0]['expired'] = True
        else: altered['artifacts'][0]['workflow_run']['head_sha'] = '0' * 40
        reject(lambda: hosted.validate_api(record, run, altered))
    fresh_files = security.unzip((repo / refresh_record['evidenceArchive']['path']).read_bytes())
    fresh_run, fresh_artifacts = (json.loads(fresh_files[p + '.json']) for p in ['run', 'artifacts'])
    hosted.validate_api(refresh_record, fresh_run, fresh_artifacts)
    reject(lambda: hosted.validate_api(refresh_record, run, artifacts))
    reject(lambda: hosted.validate_api(record, fresh_run, fresh_artifacts))
    for kind in ['digest', 'id', 'source']:
        altered = copy.deepcopy(fresh_artifacts)
        if kind == 'digest': altered['artifacts'][0]['digest'] = 'sha256:' + '0' * 64
        elif kind == 'id': altered['artifacts'][0]['id'] = record['artifacts'][0]['id']
        else: altered['artifacts'][0]['workflow_run']['head_sha'] = record['executedSourceCommit']
        reject(lambda: hosted.validate_api(refresh_record, fresh_run, altered))

    with tempfile.TemporaryDirectory(prefix='security-aot-input-') as temporary:
        root = Path(temporary)
        archive = root / 'fixture.zip'
        raw = security.zip_bytes({'verified.txt': b'fixed official input'})
        archive.write_bytes(raw)
        expected = security.row(raw, 'fixture.zip')
        hosted.extract_verified(archive, root / 'good', expected)
        security.require((root / 'good/verified.txt').read_bytes() == b'fixed official input', 'Verified extraction failed')
        expected['sha256'] = '0' * 64
        reject(lambda: hosted.extract_verified(archive, root / 'wrong-digest', expected))
        security.require(not (root / 'wrong-digest').exists(), 'Wrong digest created an output directory')
        raw = security.zip_bytes({'../escape.txt': b'untrusted'})
        archive.write_bytes(raw)
        reject(lambda: hosted.extract_verified(archive, root / 'unsafe', security.row(raw, 'fixture.zip')))
        security.require(not (root / 'unsafe').exists() and not (root / 'escape.txt').exists(), 'Unsafe archive wrote output')
    print(f'SECURITY_AOT_WORKFLOW_OK profiles=2 distributions=3 expected_executions=6 negatives={rejected} publication=false')


if __name__ == '__main__':
    main()
