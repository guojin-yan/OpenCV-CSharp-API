"""Publish and execute NativeAOT against the verified Linux security packages."""
import argparse
import base64
import copy
import importlib.util
import os
import shutil
import ssl
import sys
from pathlib import Path

import HostedLinux51Aot as aot
import Linux51Security as security

CONTRACT = 'packaging/runtime/runtime-hosted-linux-security-aot-preview.json'
SCHEMA = CONTRACT.replace('.json', '.schema.json')
WORKFLOW = '.github/workflows/linux-51-security-aot-preview.yml'
SECURITY_RECORD = 'packaging/release/opencv-5.1.0-hosted-linux-security-evidence.json'
REFRESH_CONTRACT = 'packaging/runtime/runtime-hosted-linux-security-refresh-aot-preview.json'
REFRESH_RECORD = 'packaging/release/opencv-5.1.0-hosted-linux-security-refresh-evidence.json'
HTTPS_BOOTSTRAP = 'scripts/Initialize-HostedLinux51SecurityAot.sh'
SOURCES = sorted([
    CONTRACT, SCHEMA, WORKFLOW, 'scripts/HostedLinux51SecurityAot.py',
    'scripts/Test-HostedLinux51SecurityAotWorkflow.py', 'scripts/Test-HostedLinux51SecurityAotWorkflow.ps1',
    'scripts/HostedLinux51Aot.py', 'scripts/Initialize-HostedLinux51Aot.sh',
    'tools/HostedLinuxAotPackageSmoke/Program.cs', 'tools/HostedLinuxAotPackageSmoke/consumer.csproj.in',
    aot.CONTRACT,
])
REFRESH_SOURCES = sorted((set(SOURCES) - {CONTRACT, SCHEMA}) | {
    REFRESH_CONTRACT, REFRESH_CONTRACT.replace('.json', '.schema.json'), REFRESH_RECORD,
    REFRESH_RECORD.replace('.json', '.schema.json'),
    'scripts/Test-HostedLinux51SecurityRefreshEvidence.py',
    'scripts/Test-HostedLinux51SecurityRefreshEvidence.ps1',
    'scripts/Test-HostedLinux51SecurityEvidence.py', 'scripts/Linux51Security.py',
    HTTPS_BOOTSTRAP,
})


def package_set_paths(package_set='original'):
    security.require(package_set in ('original', 'refreshed'), 'Unknown security package set')
    return (REFRESH_CONTRACT, REFRESH_RECORD, REFRESH_SOURCES) if package_set == 'refreshed' else (CONTRACT, SECURITY_RECORD, SOURCES)


def expected_contract(repo, package_set='original'):
    _, record_path, _ = package_set_paths(package_set)
    contract = copy.deepcopy(aot.read_json(repo / aot.CONTRACT))
    receipt = security.read(repo / record_path)
    contract.update(status='security-aot-preview-only', executions=6,
                    securityEvidence=record_path, securityRun=receipt['runId'],
                    securitySourceCommit=receipt['executedSourceCommit'])
    contract['architectures'] = [contract['architectures'][0]]
    contract['architectures'][0]['packageEvidence'] = record_path
    artifact = next(a for a in receipt['artifacts'] if a['name'] == 'linux-51-security-producer-x64')
    contract['securityArtifact'] = artifact
    contract['limits'].update(security.LIMITS)
    if package_set == 'refreshed':
        contract['aptBootstrap'] = dict(scheme='https', caSource='runner-system-root-store',
                                        ubuntuMirror='https://azure.archive.ubuntu.com/ubuntu',
                                        aptSignatureValidationRequired=True, allIndicesRequired=True)
    return contract


def validate_contract(repo, contract, package_set='original'):
    security.require(contract == expected_contract(repo, package_set), 'Security AOT contract or exact input artifact differs')


def validate_api(record, run, artifacts):
    security.require(run['id'] == record['runId'] and run['head_sha'] == record['executedSourceCommit']
                     and run['head_branch'] == 'opencv5.x' and run['event'] == 'workflow_dispatch'
                     and run['path'] == security.WORKFLOW and run['status'] == 'completed'
                     and run['conclusion'] == 'success' and run['run_attempt'] == 1
                     and run['repository']['full_name'] == aot.REPOSITORY,
                     'Actual successful security run identity differs')
    expected = {a['id']: a for a in record['artifacts']}
    security.require(artifacts['total_count'] == len(artifacts['artifacts']) == len(expected) == 4
                     and {a['id'] for a in artifacts['artifacts']} == set(expected),
                     'Original security artifact set is incomplete')
    for item in artifacts['artifacts']:
        bound = expected.get(item['id'])
        security.require(bound is not None and item['name'] == bound['name'] and not item['expired']
                         and item['digest'] == 'sha256:' + bound['archive']['sha256']
                         and item['size_in_bytes'] == bound['archive']['bytes']
                         and item['workflow_run']['id'] == record['runId']
                         and item['workflow_run']['head_sha'] == record['executedSourceCommit'],
                         'Original security artifact API binding differs')


def extract_verified(archive, destination, expected):
    security.require(archive.stat().st_size == expected['bytes'] and aot.digest(archive) == expected['sha256'],
                     'Original security artifact ZIP digest differs')
    # Validate paths/CRC before creating the extraction destination.
    files = security.unzip(archive.read_bytes())
    security.require(not destination.exists(), 'Fresh security input directory required')
    for name, data in files.items():
        target = destination / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)


def validate_security_evidence(repo, package_set='original'):
    _, record_path, _ = package_set_paths(package_set)
    script = 'Test-HostedLinux51SecurityRefreshEvidence.py' if package_set == 'refreshed' else 'Test-HostedLinux51SecurityEvidence.py'
    spec = importlib.util.spec_from_file_location('bound_security_evidence_' + package_set, repo / 'scripts' / script)
    verifier = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = verifier
    spec.loader.exec_module(verifier)
    record = security.read(repo / record_path)
    verifier.validate(record, repo, (repo / record['evidenceArchive']['path']).read_bytes())
    return record


def system_ca_bundle():
    if os.name == 'nt':
        certificates = [ssl.DER_cert_to_PEM_cert(raw) for raw, encoding, _ in ssl.enum_certificates('ROOT') if encoding == 'x509_asn']
        return ''.join(certificates).encode('ascii'), dict(kind='windows-system-root-store', path='ROOT')
    path = Path('/etc/ssl/certs/ca-certificates.crt')
    security.require(path.is_file(), 'Runner system CA bundle is required for verified HTTPS bootstrap')
    return path.read_bytes(), dict(kind='linux-system-ca-bundle', path=str(path))


def render_bootstrap(repo, ca_bytes, origin):
    security.require(origin in [dict(kind='windows-system-root-store', path='ROOT'),
                                dict(kind='linux-system-ca-bundle', path='/etc/ssl/certs/ca-certificates.crt')],
                     'Only the measured system root store may bootstrap AOT containers')
    try:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.load_verify_locations(cadata=ca_bytes.decode('ascii'))
        security.require(context.cert_store_stats()['x509_ca'] > 0, 'No CA roots in bootstrap bundle')
    except (ssl.SSLError, UnicodeError) as error:
        raise ValueError('Invalid system root bundle') from error
    template = (repo / HTTPS_BOOTSTRAP).read_bytes().replace(b'\r\n', b'\n')
    marker = b'__AOT_CA_BUNDLE_BASE64__'
    security.require(template.count(marker) == 1, 'HTTPS bootstrap template marker differs')
    original = (repo / 'scripts/Initialize-HostedLinux51Aot.sh').read_bytes().replace(b'\r\n', b'\n')
    rendered = template.replace(marker, base64.b64encode(ca_bytes)) + b'\n' + original
    files = {'runner-ca-certificates.pem': ca_bytes, 'Initialize-HostedLinux51Aot.sh': rendered}
    return files, dict(origin=origin, files=[security.row(b, p) for p, b in sorted(files.items())])


def prepare(args):
    repo = Path(args.repository).resolve()
    output = Path(args.output).resolve()
    security.require(not output.exists(), 'A fresh AOT output directory is required')
    package_set = args.package_set
    contract_path, record_path, sources = package_set_paths(package_set)
    record = validate_security_evidence(repo, package_set)
    contract = security.read(repo / contract_path)
    validate_contract(repo, contract, package_set)
    commit = aot.invoke(['git', '-C', str(repo), 'rev-parse', 'HEAD'])
    hosted = args.local_artifact is None
    if hosted:
        security.require(os.environ.get('GITHUB_ACTIONS') == 'true' and os.environ.get('GITHUB_REPOSITORY') == aot.REPOSITORY
                         and os.environ.get('GITHUB_SHA') == commit, 'Authoritative hosted checkout required')
    bootstrap_files, bootstrap_trust = ({}, None)
    if package_set == 'refreshed':
        ca_bytes, origin = system_ca_bundle()
        security.require(not hosted or origin['kind'] == 'linux-system-ca-bundle', 'Hosted Linux runner root store required')
        bootstrap_files, bootstrap_trust = render_bootstrap(repo, ca_bytes, origin)
    output.mkdir(parents=True)
    artifact = contract['securityArtifact']
    archive = output / 'source-security-producer.zip'
    if hosted:
        run = aot.github(f"actions/runs/{record['runId']}")
        artifacts = aot.github(f"actions/runs/{record['runId']}/artifacts?per_page=100")
        validate_api(record, run, artifacts)
        security.save(output / 'source-run.json', run)
        security.save(output / 'source-artifacts.json', artifacts)
        aot.github(f"actions/artifacts/{artifact['id']}/zip", archive)
    else:
        shutil.copyfile(args.local_artifact, archive)
    source = output / 'security-input'
    extract_verified(archive, source, artifact['archive'])
    producer, _ = security.validate_producer(source, repo, dict(sourceCommit=record['executedSourceCommit'], runId=str(record['runId'])))
    feed = output / 'feed'
    feed.mkdir()
    selected = [next(p for p in producer['packages'] if p['profile'] == name) for name in ['managed', args.profile]]
    for package in selected:
        aot.extract_package(source / package['path'], feed / Path(package['path']).name, package)
    native = next(p['nativeFiles'] for p in producer['profiles'] if p['profile'] == args.profile)
    kit = output / 'producer-kit'
    kit.mkdir()
    for path, name in [('scripts/HostedLinux51Aot.py', 'HostedLinux51Aot.py'),
                       ('scripts/Initialize-HostedLinux51Aot.sh', 'Initialize-HostedLinux51Aot.sh'),
                       ('tools/HostedLinuxAotPackageSmoke/Program.cs', 'Program.cs'),
                       ('tools/HostedLinuxAotPackageSmoke/consumer.csproj.in', 'consumer.csproj.in')]:
        shutil.copyfile(repo / path, kit / name)
    if bootstrap_trust is not None:
        (kit / 'Initialize-HostedLinux51Aot.sh').write_bytes(bootstrap_files['Initialize-HostedLinux51Aot.sh'])
        (output / 'source-bootstrap.zip').write_bytes(security.zip_bytes(bootstrap_files))
        security.save(output / 'source-bootstrap.json', bootstrap_trust)
    security.save(kit / 'contract.json', contract)
    source_files = {p: (repo / p).read_bytes().replace(b'\r\n', b'\n') for p in sources}
    (output / 'source-inputs.zip').write_bytes(security.zip_bytes(source_files))
    inputs = dict(schemaVersion=1, architecture='x64', profile=args.profile, hosted=hosted,
                  sourceCommit=commit, runId=os.environ.get('GITHUB_RUN_ID', 'local-preflight'),
                  packageRunId=record['runId'], packageSourceCommit=record['executedSourceCommit'],
                  packageEvidence=security.file_row(repo / record_path, repo),
                  runtimePackageId='JYPPX.OpenCV.runtime.linux-x64.preview' + ('.mini' if args.profile == 'mini' else ''),
                  managedPackage={**selected[0], 'name': Path(selected[0]['path']).name},
                  runtimePackage={**selected[1], 'name': Path(selected[1]['path']).name},
                  nativeFiles=[dict(name=r['path'], bytes=r['bytes'], sha256=r['sha256']) for r in native],
                  artifactDownloads=[artifact], sourceInputs=[security.row(b, p) for p, b in sorted(source_files.items())],
                  limits=contract['limits'])
    if bootstrap_trust is not None:
        inputs['bootstrapTrust'] = bootstrap_trust
    security.save(output / 'inputs.json', inputs)
    security.save(kit / 'inputs.json', inputs)
    print(f"SECURITY_AOT_INPUTS_OK profile={args.profile} package_run={record['runId']} hosted={str(hosted).lower()}")


def host(args):
    root = Path(args.output).resolve()
    inputs = security.read(root / 'inputs.json')
    security.require(inputs['hosted'] and os.environ.get('GITHUB_SHA') == inputs['sourceCommit']
                     and os.environ.get('GITHUB_RUN_ID') == inputs['runId'], 'Same hosted AOT source/run required')
    aot.host(args)
    receipt = dict(status='verified-hosted-linux-x64-security-aot-preview',
        sourceCommit=inputs['sourceCommit'], runId=inputs['runId'], profile=inputs['profile'],
        packageRunId=inputs['packageRunId'], packageSourceCommit=inputs['packageSourceCommit'],
        securityEvidence=inputs['packageEvidence'], sourceInputs=inputs['sourceInputs'], limits=inputs['limits'],
        producer=security.file_row(root / 'build/producer.json', root),
        execution=security.file_row(root / 'execution.json', root))
    if 'bootstrapTrust' in inputs:
        receipt['bootstrapTrust'] = inputs['bootstrapTrust']
    security.save(root / 'security-aot.json', receipt)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    prep = commands.add_parser('prepare')
    prep.add_argument('--repository', required=True)
    prep.add_argument('--output', required=True)
    prep.add_argument('--profile', choices=['full', 'mini'], required=True)
    prep.add_argument('--package-set', choices=['original', 'refreshed'], default='original')
    prep.add_argument('--local-artifact', type=Path)
    run = commands.add_parser('host')
    run.add_argument('--output', required=True)
    args = parser.parse_args()
    {'prepare': prepare, 'host': host}[args.command](args)


if __name__ == '__main__':
    main()
