"""Verify the fresh hosted Linux security packages after the provenance fix."""
import argparse
import copy
import importlib.util
import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

import Linux51Security as s

RUN = 46653336105
COMMIT = '99be0301e0addaff5cc7e0997e5df2a40bed5645'
PREFIX = 'packaging/release/opencv-5.1.0-hosted-linux-security-refresh'
SCHEMA = PREFIX+'-evidence.schema.json'
INPUTS = tuple(sorted([SCHEMA, 'scripts/Test-HostedLinux51SecurityRefreshEvidence.py',
                       'scripts/Test-HostedLinux51SecurityRefreshEvidence.ps1',
                       'scripts/Test-HostedLinux51SecurityEvidence.py', 'scripts/Linux51Security.py']))
spec = importlib.util.spec_from_file_location('hosted_linux_security_shared', Path(__file__).with_name('Test-HostedLinux51SecurityEvidence.py'))
shared = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = shared
spec.loader.exec_module(shared)
SCOPE = shared.EvidenceScope(run=RUN, commit=COMMIT, invariants=147, prefix=PREFIX,
                             verifier_commit='0559e538a968a420f629f15e62540acbf7c049bc', verifier_inputs=INPUTS)


def validate(record, repo, data, require_artifacts=False):
    shared.validate(record, repo, data, require_artifacts, SCOPE)
    files = s.unzip(data)
    for profile in ['managed', 'full', 'mini']:
        repositories = ET.fromstring(files['package-metadata/'+profile+'.nuspec']).findall('.//{*}repository')
        s.require(len(repositories) == 1 and repositories[0].attrib == dict(
            type='git', url='https://github.com/guojin-yan/OpenCV-CSharp-API', commit=COMMIT),
            'Retained actual package repository commit differs')
    for profile in ['full', 'mini']:
        text = files['producer/'+profile+'-pack.stdout.log'].decode('utf-8-sig')
        s.require('GENERIC_LINUX_PREVIEW_PACKAGE_OK' in text, 'Refreshed packer execution is absent')
    if require_artifacts:
        root = repo/record['artifactRoot']/'artifacts/linux-51-security-producer-x64'
        producer = s.read(root/'producer.json')
        for package in producer['packages']:
            payload = s.unzip((root/package['path']).read_bytes())
            name = next(p for p in payload if p.endswith('.nuspec'))
            repositories = ET.fromstring(payload[name]).findall('.//{*}repository')
            s.require(len(repositories) == 1 and repositories[0].attrib == dict(
                type='git', url='https://github.com/guojin-yan/OpenCV-CSharp-API', commit=COMMIT),
                'Actual refreshed nupkg repository commit differs')
            s.require(files['package-metadata/'+package['profile']+'.nuspec'] == payload[name],
                      'Retained nuspec differs from original hosted package')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument('--collect', type=Path)
    parser.add_argument('--require-artifacts', action='store_true')
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    if args.collect:
        # Keep the repository-relative spelling when large artifacts live behind
        # a Windows directory junction on a drive with sufficient free space.
        root = args.collect.absolute()
        producer_root = root/'artifacts/linux-51-security-producer-x64'
        producer = s.read(producer_root/'producer.json')
        metadata = {}
        for package in producer['packages']:
            payload = s.unzip((producer_root/package['path']).read_bytes())
            names = [p for p in payload if p.endswith('.nuspec')]
            s.require(len(names) == 1, 'One actual package nuspec required')
            metadata['package-metadata/'+package['profile']+'.nuspec'] = payload[names[0]]
        shared.collect(repo, root, SCOPE, metadata)
    record = s.read(repo/(PREFIX+'-evidence.json'))
    data = (repo/record['evidenceArchive']['path']).read_bytes()
    validate(record, repo, data, args.require_artifacts)
    rejected = 0
    mutations = [lambda r: r.update(runId=46648552703), lambda r: r.update(executedSourceCommit='7ffe66c5d5c6093cebabdeeb42cbf1a8123e1ce2'),
                 lambda r: r.update(invariantsPassed=143), lambda r: r['sourceInputs'].pop(),
                 lambda r: r['coverage'].update(packageConsumers=6)]
    mutations += [lambda r, k=k: r['limits'].update({k:True}) for k in s.LIMITS]
    for mutate in mutations:
        changed = copy.deepcopy(record); mutate(changed)
        try: validate(changed, repo, data)
        except ValueError: rejected += 1
        else: raise ValueError('Forged refreshed security receipt accepted')
    for path, mutate in [('run.json', lambda r:r.update(conclusion='failure')),
                         ('consumers/fedora/execution.json', lambda r:r.update(replayCases=0)),
                         ('consumers/ubuntu/full-net10.0/consumer.json', lambda r:r['restoredPackages'].pop()),
                         ('producer/producer.json', lambda r:r.update(sourceCommit='0'*40))]:
        files = s.unzip(data); value=json.loads(files[path]); mutate(value); files[path]=json.dumps(value).encode()
        altered=s.zip_bytes(files); changed=copy.deepcopy(record)
        changed['evidenceArchive']=s.row(altered, PREFIX+'/evidence.zip')
        changed['retainedFiles']=[s.row(b,p) for p,b in sorted(files.items())]
        try: validate(changed, repo, altered)
        except ValueError: rejected += 1
        else: raise ValueError('Rehashed hosted security refresh substitution accepted')
    files=s.unzip(data)
    files['package-metadata/full.nuspec']=files['package-metadata/full.nuspec'].replace(COMMIT.encode(), b'0'*40)
    altered=s.zip_bytes(files); changed=copy.deepcopy(record)
    changed['evidenceArchive']=s.row(altered, PREFIX+'/evidence.zip')
    changed['retainedFiles']=[s.row(b,p) for p,b in sorted(files.items())]
    try: validate(changed, repo, altered)
    except ValueError: rejected += 1
    else: raise ValueError('Rehashed refreshed package commit substitution accepted')
    print(f'HOSTED_LINUX_51_SECURITY_REFRESH_OK run={RUN} invariants=147 native_ctests=6 consumers=12 negatives={rejected} publication=false')


if __name__ == '__main__': main()
