"""Native ARM64 AOT preview using the exact verified 5.1 security packages."""
import argparse
import copy
import importlib.util
import os
import shutil
import sys
from pathlib import Path

import HostedLinux51Aot as aot
import HostedLinux51SecurityAot as original
import Linux51Security as security

CONTRACT = 'packaging/runtime/runtime-hosted-linux-arm64-security-aot-preview.json'
SCHEMA = CONTRACT.replace('.json', '.schema.json')
WORKFLOW = '.github/workflows/linux-arm64-51-security-aot-preview.yml'
SECURITY_RECORD = 'packaging/release/opencv-5.1.0-hosted-linux-arm64-security-evidence.json'
SOURCES = sorted({CONTRACT, SCHEMA, WORKFLOW, SECURITY_RECORD,
    SECURITY_RECORD.replace('.json', '.schema.json'), aot.CONTRACT,
    'scripts/HostedLinux51Arm64SecurityAot.py', 'scripts/HostedLinux51Aot.py',
    'scripts/HostedLinux51SecurityAot.py', 'scripts/Linux51Security.py',
    'scripts/HostedLinux51Security.py', 'scripts/Initialize-HostedLinux51Aot.sh',
    'scripts/Initialize-HostedLinux51SecurityAot.sh',
    'scripts/Test-HostedLinux51Arm64SecurityAotWorkflow.py',
    'scripts/Test-HostedLinux51Arm64SecurityAotWorkflow.ps1',
    'scripts/Test-HostedLinux51Arm64SecurityEvidence.py',
    'scripts/Test-HostedLinux51Arm64SecurityEvidence.ps1',
    'scripts/Test-HostedLinux51SecurityEvidence.py',
    'scripts/Test-HostedLinux51SecurityAotWorkflow.py',
    'tools/HostedLinuxAotPackageSmoke/Program.cs',
    'tools/HostedLinuxAotPackageSmoke/consumer.csproj.in'} | {
        'packaging/runtime/linux-arm64-security-images/' + distro + suffix
        for distro in ('ubuntu', 'debian', 'fedora')
        for suffix in ('-index.json', '-arm64-manifest.json')})


def package_set_paths(package_set='arm64'):
    security.require(package_set == 'arm64', 'Only the exact ARM64 security package set is accepted')
    return CONTRACT, SECURITY_RECORD, SOURCES


def expected_contract(repo, package_set='arm64'):
    package_set_paths(package_set)
    contract = copy.deepcopy(aot.read_json(repo / aot.CONTRACT))
    record = security.read(repo / SECURITY_RECORD)
    security_contract = security.read(repo / security.platform_spec('arm64')['contract'])
    contract.update(status='security-aot-preview-only', executions=6,
        securityEvidence=SECURITY_RECORD, securityRun=record['runId'],
        securitySourceCommit=record['executedSourceCommit'],
        imageIdentities=security_contract['imageIdentities'],
        securityArtifact=next(a for a in record['artifacts'] if a['name'] == 'linux-51-security-producer-arm64'),
        aptBootstrap=dict(scheme='https', caSource='runner-system-root-store',
            ubuntuMirror='https://ports.ubuntu.com/ubuntu-ports',
            aptSignatureValidationRequired=True, allIndicesRequired=True))
    contract['architectures'] = [a for a in contract['architectures'] if a['name'] == 'arm64']
    contract['architectures'][0]['packageEvidence'] = SECURITY_RECORD
    contract['limits'].update(security.LIMITS)
    return contract


def validate_contract(repo, contract, package_set='arm64'):
    security.require(contract == expected_contract(repo, package_set), 'ARM64 security AOT input contract differs')


def validate_security_evidence(repo, package_set='arm64'):
    package_set_paths(package_set)
    spec = importlib.util.spec_from_file_location('bound_arm64_security_evidence', repo / 'scripts/Test-HostedLinux51Arm64SecurityEvidence.py')
    verifier = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = verifier
    spec.loader.exec_module(verifier)
    record = security.read(repo / SECURITY_RECORD)
    verifier.validate(record, repo, (repo / record['evidenceArchive']['path']).read_bytes())
    return record


def validate_api(record, run, artifacts):
    bound = copy.deepcopy(run)
    security.require(bound['path'] == security.platform_spec('arm64')['workflow'], 'Original ARM64 security workflow required')
    bound['path'] = security.WORKFLOW
    original.validate_api(record, bound, artifacts)


def prepare(args):
    repo, output = Path(args.repository).resolve(), Path(args.output).resolve()
    security.require(not output.exists(), 'A fresh ARM64 AOT output directory is required')
    record = validate_security_evidence(repo)
    contract = security.read(repo / CONTRACT)
    validate_contract(repo, contract)
    commit = aot.invoke(['git', '-C', str(repo), 'rev-parse', 'HEAD'])
    hosted = args.local_artifact is None
    if hosted:
        security.require(os.environ.get('GITHUB_ACTIONS') == 'true'
            and os.environ.get('GITHUB_REPOSITORY') == aot.REPOSITORY
            and os.environ.get('GITHUB_SHA') == commit
            and os.environ.get('RUNNER_ARCH') == 'ARM64', 'Native authoritative ARM64 hosted checkout required')
    ca_bytes, origin = original.system_ca_bundle()
    security.require(not hosted or origin['kind'] == 'linux-system-ca-bundle', 'Linux runner system CA required')
    bootstrap, trust = original.render_bootstrap(repo, ca_bytes, origin)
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
    original.extract_verified(archive, source, artifact['archive'])
    context = dict(sourceCommit=record['executedSourceCommit'], runId=str(record['runId']), runnerArch='ARM64', runner='Linux')
    producer, _ = security.validate_producer(source, repo, context, 'arm64')
    feed = output / 'feed'
    feed.mkdir()
    selected = [next(p for p in producer['packages'] if p['profile'] == name) for name in ['managed', args.profile]]
    for package in selected:
        aot.extract_package(source / package['path'], feed / Path(package['path']).name, package)
    native = next(p['nativeFiles'] for p in producer['profiles'] if p['profile'] == args.profile)
    kit = output / 'producer-kit'
    kit.mkdir()
    for path, name in [('scripts/HostedLinux51Aot.py', 'HostedLinux51Aot.py'),
                       ('tools/HostedLinuxAotPackageSmoke/Program.cs', 'Program.cs'),
                       ('tools/HostedLinuxAotPackageSmoke/consumer.csproj.in', 'consumer.csproj.in')]:
        shutil.copyfile(repo / path, kit / name)
    (kit / 'Initialize-HostedLinux51Aot.sh').write_bytes(bootstrap['Initialize-HostedLinux51Aot.sh'])
    (output / 'source-bootstrap.zip').write_bytes(security.zip_bytes(bootstrap))
    security.save(output / 'source-bootstrap.json', trust)
    security.save(kit / 'contract.json', contract)
    source_files = {p: (repo / p).read_bytes().replace(b'\r\n', b'\n') for p in SOURCES}
    (output / 'source-inputs.zip').write_bytes(security.zip_bytes(source_files))
    inputs = dict(schemaVersion=1, architecture='arm64', profile=args.profile, hosted=hosted,
        sourceCommit=commit, runId=os.environ.get('GITHUB_RUN_ID', 'local-preflight'),
        packageRunId=record['runId'], packageSourceCommit=record['executedSourceCommit'],
        packageEvidence=security.file_row(repo / SECURITY_RECORD, repo),
        runtimePackageId='JYPPX.OpenCV.runtime.linux-arm64.preview' + ('.mini' if args.profile == 'mini' else ''),
        managedPackage={**selected[0], 'name': Path(selected[0]['path']).name},
        runtimePackage={**selected[1], 'name': Path(selected[1]['path']).name},
        nativeFiles=[dict(name=r['path'], bytes=r['bytes'], sha256=r['sha256']) for r in native],
        artifactDownloads=[artifact], sourceInputs=[security.row(b, p) for p, b in sorted(source_files.items())],
        limits=contract['limits'], bootstrapTrust=trust)
    security.save(output / 'inputs.json', inputs)
    security.save(kit / 'inputs.json', inputs)
    print(f"ARM64_SECURITY_AOT_INPUTS_OK profile={args.profile} package_run={record['runId']} hosted={str(hosted).lower()}")


def host(args):
    root = Path(args.output).resolve()
    inputs = security.read(root / 'inputs.json')
    security.require(inputs['architecture'] == 'arm64' and inputs['hosted']
        and os.environ.get('GITHUB_SHA') == inputs['sourceCommit']
        and os.environ.get('GITHUB_RUN_ID') == inputs['runId'], 'Same hosted ARM64 AOT source/run required')
    aot.host(args)
    security.save(root / 'security-aot.json', dict(status='verified-hosted-linux-arm64-security-aot-preview',
        sourceCommit=inputs['sourceCommit'], runId=inputs['runId'], profile=inputs['profile'],
        packageRunId=inputs['packageRunId'], packageSourceCommit=inputs['packageSourceCommit'],
        securityEvidence=inputs['packageEvidence'], sourceInputs=inputs['sourceInputs'], limits=inputs['limits'],
        producer=security.file_row(root / 'build/producer.json', root),
        execution=security.file_row(root / 'execution.json', root), bootstrapTrust=inputs['bootstrapTrust']))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    prep = commands.add_parser('prepare')
    prep.add_argument('--repository', required=True)
    prep.add_argument('--output', required=True)
    prep.add_argument('--profile', choices=['full', 'mini'], required=True)
    prep.add_argument('--local-artifact', type=Path)
    commands.add_parser('host').add_argument('--output', required=True)
    args = parser.parse_args()
    {'prepare': prepare, 'host': host}[args.command](args)


if __name__ == '__main__':
    main()
