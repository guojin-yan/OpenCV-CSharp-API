"""Verify NativeAOT execution of the exact refreshed hosted Linux 5.1 packages."""
import argparse
import copy
import importlib.util
import json
import sys
from pathlib import Path

import Linux51Security as s
import HostedLinux51SecurityAot as h

RUN = 46673038151
COMMIT = '50b8a106d677333974c3b6eda3c7d56c5468a20a'
PREFIX = 'packaging/release/opencv-5.1.0-hosted-linux-security-refresh-aot'
SCHEMA = PREFIX + '-evidence.schema.json'
INPUTS = tuple(sorted([SCHEMA, 'scripts/Test-HostedLinux51SecurityRefreshAotEvidence.py',
                       'scripts/Test-HostedLinux51SecurityRefreshAotEvidence.ps1',
                       'scripts/Test-HostedLinux51SecurityAotEvidence.py',
                       'scripts/HostedLinux51SecurityAot.py']))
spec = importlib.util.spec_from_file_location('hosted_linux_security_aot_shared', Path(__file__).with_name('Test-HostedLinux51SecurityAotEvidence.py'))
shared = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = shared
spec.loader.exec_module(shared)
SCOPE = shared.EvidenceScope(run=RUN, commit=COMMIT, invariants=149, prefix=PREFIX,
                             package_set='refreshed', verifier_commit=None, verifier_inputs=INPUTS)


def validate(record, repo, data, require_artifacts=False):
    shared.validate(record, repo, data, require_artifacts, SCOPE)
    files = s.unzip(data)
    executed_repo = s.repository_at_commit(repo, COMMIT)
    for profile in ['full', 'mini']:
        base = profile + '/'
        inputs = json.loads(files[base + 'inputs.json'])
        receipt = json.loads(files[base + 'security-aot.json'])
        trust = json.loads(files[base + 'source-bootstrap.json'])
        payload = s.unzip(files[base + 'source-bootstrap.zip'])
        s.require(trust['origin'] == dict(kind='linux-system-ca-bundle', path='/etc/ssl/certs/ca-certificates.crt'),
                  'Actual Linux runner CA origin differs')
        rendered, expected = h.render_bootstrap(executed_repo, payload['runner-ca-certificates.pem'], trust['origin'])
        s.require(payload == rendered and trust == expected == inputs['bootstrapTrust'] == receipt['bootstrapTrust'],
                  'Actual authenticated bootstrap payload or trust binding differs')
        marker = 'HOSTED_LINUX_AOT_HTTPS_BOOTSTRAP ca_sha256=' + s.sha(payload['runner-ca-certificates.pem'])
        for path in ['producer-bootstrap.stdout.log'] + ['consumers/' + d + '/bootstrap.stdout.log' for d in ['ubuntu', 'debian', 'fedora']]:
            text = files[base + path].decode('utf-8-sig')
            s.require(text.splitlines().count(marker) == 1, 'Measured container HTTPS trust marker differs')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument('--collect', type=Path)
    parser.add_argument('--require-artifacts', action='store_true')
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    if args.collect:
        shared.collect(repo, args.collect.absolute(), SCOPE)
    record = s.read(repo / (PREFIX + '-evidence.json'))
    data = (repo / record['evidenceArchive']['path']).read_bytes()
    validate(record, repo, data, args.require_artifacts)
    rejected = 0

    def reject(changed, altered=data):
        nonlocal rejected
        try: validate(changed, repo, altered)
        except ValueError: rejected += 1
        else: raise ValueError('Forged refreshed-package NativeAOT evidence accepted')

    mutations = [lambda r: r.update(runId=46635817183),
                 lambda r: r.update(executedSourceCommit='688331e702d71660d0d886f911d5f8b28711fae2'),
                 lambda r: r.update(invariantsPassed=145), lambda r: r['sourceInputs'].pop(),
                 lambda r: r['coverage'].update(nativeExecutions=2),
                 lambda r: r['securityEvidence'].update(sha256='0' * 64)]
    mutations += [lambda r, k=k: r['limits'].update({k: True}) for k in record['limits']]
    for mutate in mutations:
        changed = copy.deepcopy(record); mutate(changed); reject(changed)

    def reject_files(files):
        altered = s.zip_bytes(files); changed = copy.deepcopy(record)
        changed['evidenceArchive'] = s.row(altered, PREFIX + '/evidence.zip')
        changed['retainedFiles'] = [s.row(b, p) for p, b in sorted(files.items())]
        reject(changed, altered)

    for path, mutate in [('run.json', lambda r: r.update(conclusion='failure')),
                         ('full/inputs.json', lambda r: r.update(hosted=False)),
                         ('mini/build/producer.json', lambda r: r['packageArchives'].pop()),
                         ('full/execution.json', lambda r: r['containers'][1].update(networks=['bridge'])),
                         ('mini/consumers/debian/consumer.json', lambda r: r['results'].update(dynamicCodeSupported='true'))]:
        files = s.unzip(data); value = json.loads(files[path]); mutate(value)
        files[path] = json.dumps(value).encode(); reject_files(files)

    for kind in ['restored-package', 'network', 'jit-result', 'source-snapshot', 'executed-workflow', 'old-package-receipt', 'bootstrap-script', 'bootstrap-origin']:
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
            receipt['producer' if kind == 'restored-package' else 'execution'] = s.row(files[path], path.removeprefix('full/'))
            files['full/security-aot.json'] = json.dumps(receipt).encode()
        elif kind == 'jit-result':
            folder = 'mini/consumers/debian/'
            consumer = json.loads(files[folder + 'consumer.json'])
            consumer['results']['dynamicCodeSupported'] = 'true'
            stdout = files[folder + 'execute.stdout.log'].replace(b'dynamicCodeSupported=false', b'dynamicCodeSupported=true')
            files[folder + 'execute.stdout.log'] = stdout
            consumer['stdout'] = s.row(stdout, 'execute.stdout.log')
            files[folder + 'consumer.json'] = json.dumps(consumer).encode()
        elif kind == 'source-snapshot':
            path = 'full/source-inputs.zip'; source = s.unzip(files[path])
            source['scripts/HostedLinux51SecurityAot.py'] = (s.repository_at_commit(repo, '0559e538a968a420f629f15e62540acbf7c049bc') / 'scripts/HostedLinux51SecurityAot.py').read_bytes()
            files[path] = s.zip_bytes(source)
            rows = [s.row(b, p) for p, b in sorted(source.items())]
            for path in ['full/inputs.json', 'full/security-aot.json']:
                value = json.loads(files[path]); value['sourceInputs'] = rows; files[path] = json.dumps(value).encode()
        elif kind == 'executed-workflow':
            path = 'executed/' + h.WORKFLOW
            files[path] = files[path].replace(b'--package-set refreshed', b'--package-set original')
        elif kind == 'old-package-receipt':
            old = s.file_row(repo / h.SECURITY_RECORD, repo)
            for profile in ['full', 'mini']:
                for tail, key in [('inputs.json', 'packageEvidence'), ('security-aot.json', 'securityEvidence')]:
                    path = profile + '/' + tail; value = json.loads(files[path]); value[key] = old
                    files[path] = json.dumps(value).encode()
        else:
            path = 'full/source-bootstrap.zip'; payload = s.unzip(files[path])
            trust = json.loads(files['full/source-bootstrap.json'])
            if kind == 'bootstrap-script':
                payload['Initialize-HostedLinux51Aot.sh'] += b'\necho unexpected-bootstrap\n'
                trust['files'] = [s.row(b, p) for p, b in sorted(payload.items())]
                files[path] = s.zip_bytes(payload)
            else: trust['origin']['path'] = '/untrusted/custom-ca.pem'
            files['full/source-bootstrap.json'] = json.dumps(trust).encode()
            for path in ['full/inputs.json', 'full/security-aot.json']:
                value = json.loads(files[path]); value['bootstrapTrust'] = trust; files[path] = json.dumps(value).encode()
        reject_files(files)
    print(f'REFRESH_SECURITY_AOT_EVIDENCE_OK run={RUN} invariants=149 publishes=2 executions=6 negatives={rejected} publication=false')


if __name__ == '__main__':
    main()
