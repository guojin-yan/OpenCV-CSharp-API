"""Verify the original native ARM64 security packages and same-run consumers."""
import argparse
import copy
import importlib.util
import json
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

import HostedLinux51Security as hosted
import Linux51Security as s

RUN = 46708166034
COMMIT = '245d8367dd0b8055a4e696d0a03dd2deb74978a1'
PREFIX = 'packaging/release/opencv-5.1.0-hosted-linux-arm64-security'
SCHEMA = PREFIX+'-evidence.schema.json'
INPUTS = tuple(sorted([SCHEMA, 'scripts/Test-HostedLinux51Arm64SecurityEvidence.py',
                       'scripts/Test-HostedLinux51Arm64SecurityEvidence.ps1',
                       'scripts/Test-HostedLinux51SecurityEvidence.py', 'scripts/Linux51Security.py',
                       'scripts/HostedLinux51Security.py']))
spec = importlib.util.spec_from_file_location('native_arm64_security_shared', Path(__file__).with_name('Test-HostedLinux51SecurityEvidence.py'))
shared = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = shared
spec.loader.exec_module(shared)
SCOPE = shared.EvidenceScope(run=RUN, commit=COMMIT, invariants=152, prefix=PREFIX,
                             verifier_commit=None, verifier_inputs=INPUTS, architecture='arm64')


def validate(record, repo, data, require_artifacts=False):
    shared.validate(record, repo, data, require_artifacts, SCOPE)
    files = s.unzip(data)
    executed = s.repository_at_commit(repo, COMMIT)
    jobs = json.loads(files['jobs.json'])['jobs']
    s.require(all('ubuntu-24.04-arm' in j['labels'] for j in jobs if j['name'] != 'validate'), 'Native ARM64 runner labels required')
    program = hosted.render_consumer_program(executed, 'arm64').encode('utf-8')
    for distro in shared.DISTROS:
        for profile in ['full', 'mini']:
            for tfm in ['net8.0', 'net10.0']:
                folder = 'consumers/'+distro+'/'+profile+'-'+tfm+'/'
                s.require(files[folder+'Program.cs'] == program, 'Actual ARM64 consumer source differs from the executed renderer')
                project = ET.fromstring(files[folder+'Consumer.csproj'])
                s.require([node.text for node in project.iter() if node.tag.rsplit('}',1)[-1] == 'RuntimeIdentifier'] == ['linux-arm64'],
                          'Actual ARM64 consumer project RID differs')
    for base in ['producer/']+['consumers/'+d+'/' for d in shared.DISTROS]:
        ca = files[base+'runner-ca-certificates.pem']
        rendered = hosted.render_arm64_initialization(executed, ca)
        trust = json.loads(files[base+'https-bootstrap.json'])
        s.require(trust == dict(origin='/etc/ssl/certs/ca-certificates.crt', files=[
            s.row(ca, 'runner-ca-certificates.pem'), s.row(rendered, 'initialize-security.sh')])
            and files[base+'initialize-security.sh'] == rendered, 'Measured ARM64 HTTPS bootstrap differs')
        marker = 'HOSTED_LINUX_AOT_HTTPS_BOOTSTRAP ca_sha256='+s.sha(ca)
        s.require(files[base+'container.stdout.log'].decode('utf-8-sig').splitlines().count(marker) == 1,
                  'Actual ARM64 HTTPS bootstrap execution missing')
    producer = json.loads(files['producer/producer.json'])
    s.require([r['profile'] for r in producer['packages']] == ['full', 'mini', 'managed'], 'ARM64 package profile closure differs')
    for package in producer['packages']:
        profile = package['profile']
        raw = files['package-metadata/'+profile+'.nuspec']
        elements = {node.tag.rsplit('}', 1)[-1]: node for node in ET.fromstring(raw).iter()}
        expected_id = 'JYPPX.OpenCV.CSharp.API' if profile == 'managed' else 'JYPPX.OpenCV.runtime.linux-arm64.preview'+('.mini' if profile == 'mini' else '')
        s.require(elements['id'].text == expected_id and elements['version'].text == '5.1.0'
                  and elements['repository'].attrib == dict(type='git', url='https://github.com/guojin-yan/OpenCV-CSharp-API', commit=COMMIT),
                  'Original ARM64 package identity/source commit differs')
        entries = json.loads(files['package-entries/'+profile+'.json'])
        s.require(entries == sorted(entries, key=lambda r:r['path']) and len(entries) == len({r['path'].casefold() for r in entries}),
                  'ARM64 package entry inventory differs')
        native = [r for r in entries if r['path'].startswith('runtimes/') and '/native/' in r['path']]
        if profile == 'managed':
            s.require(not native and len([r for r in entries if re.fullmatch(r'lib/[^/]+/JYPPX\.OpenCV\.CSharp\.API\.dll', r['path'])]) == 15,
                      'Managed fifteen-framework package closure differs')
        else:
            expected = next(p['nativeFiles'] for p in producer['profiles'] if p['profile'] == profile)
            s.require(all(r['path'].startswith('runtimes/linux-arm64/native/') for r in native)
                      and [dict(r, path=Path(r['path']).name) for r in native] == expected,
                      'ARM64 native package inventory differs')
        if require_artifacts:
            root = repo/record['artifactRoot']/'artifacts/linux-51-security-producer-arm64'
            payload = s.unzip((root/package['path']).read_bytes())
            name = next(n for n in payload if n.endswith('.nuspec'))
            s.require(payload[name] == raw and [s.row(b, n) for n, b in sorted(payload.items())] == entries,
                      'Retained metadata/inventory differs from the original ARM64 package')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--repository-root', type=Path, default=Path(__file__).resolve().parents[1])
    p.add_argument('--collect', type=Path)
    p.add_argument('--require-artifacts', action='store_true')
    a = p.parse_args()
    repo = a.repository_root.resolve()
    if a.collect:
        root = a.collect.absolute()
        producer_root = root/'artifacts/linux-51-security-producer-arm64'
        extra = {}
        for package in s.read(producer_root/'producer.json')['packages']:
            payload = s.unzip((producer_root/package['path']).read_bytes())
            name = next(n for n in payload if n.endswith('.nuspec'))
            extra['package-metadata/'+package['profile']+'.nuspec'] = payload[name]
            extra['package-entries/'+package['profile']+'.json'] = (json.dumps([s.row(b, n) for n, b in sorted(payload.items())], indent=2)+'\n').encode()
        shared.collect(repo, root, SCOPE, extra)
    record = s.read(repo/(PREFIX+'-evidence.json'))
    data = (repo/record['evidenceArchive']['path']).read_bytes()
    validate(record, repo, data, a.require_artifacts)
    rejected = 0
    def reject(r, raw):
        nonlocal rejected
        try:
            validate(r, repo, raw)
        except (ValueError, KeyError):
            rejected += 1
        else:
            raise ValueError('Forged native ARM64 hosted evidence was accepted')
    for mutate in [lambda r:r.update(runId=RUN-1), lambda r:r.update(executedSourceCommit='0'*40),
                   lambda r:r['coverage'].update(packageConsumers=4), lambda r:r.update(invariantsPassed=151),
                   lambda r:r.update(separateMinimalUpstreamBuild=True), lambda r:r['sourceInputs'].pop()]+[
                   lambda r,k=k:r['limits'].update({k:True}) for k in s.LIMITS]:
        changed = copy.deepcopy(record); mutate(changed)
        reject(changed, data)
    mutations = [
        ('run.json', lambda r:r.update(conclusion='failure')),
        ('jobs.json', lambda r:r['jobs'][0].update(conclusion='failure')),
        ('consumers/fedora/execution.json', lambda r:r.update(replayCases=0)),
        ('consumers/ubuntu/full-net8.0/consumer.json', lambda r:r['restoredPackages'].pop()),
        ('consumers/debian/mini-net10.0/results/result.json', lambda r:r['dnn'].update(status='passed')),
        ('consumers/ubuntu/context.json', lambda r:r.update(runnerArch='X64')),
        ('producer/image.json', lambda r:r.update(Id='sha256:'+'0'*64)),
        ('producer/https-bootstrap.json', lambda r:r.update(origin='/tmp/untrusted.pem')),
        ('package-entries/full.json', lambda r:r.pop()),
    ]
    original = s.unzip(data)
    for path, mutate in mutations:
        files = dict(original); value = json.loads(files[path]); mutate(value)
        files[path] = json.dumps(value).encode()
        raw = s.zip_bytes(files); changed = copy.deepcopy(record)
        changed['evidenceArchive'] = s.row(raw, changed['evidenceArchive']['path'])
        changed['retainedFiles'] = [s.row(b, n) for n, b in sorted(files.items())]
        reject(changed, raw)
    for path, before, after in [('package-metadata/full.nuspec', COMMIT.encode(), b'0'*40),
                                ('package-metadata/mini.nuspec', b'linux-arm64', b'linux-x64'),
                                ('producer/initialize-security.sh', b'--architecture arm64', b'--architecture x64'),
                                ('consumers/ubuntu/full-net8.0/Program.cs', b'Architecture.Arm64', b'Architecture.X64'),
                                ('consumers/debian/mini-net10.0/Consumer.csproj', b'<RuntimeIdentifier>linux-arm64</RuntimeIdentifier>', b'<RuntimeIdentifier>linux-x64</RuntimeIdentifier>')]:
        files = dict(original); s.require(before in files[path], 'Expected ARM64 negative fixture marker missing')
        files[path] = files[path].replace(before, after)
        raw = s.zip_bytes(files); changed = copy.deepcopy(record)
        changed['evidenceArchive'] = s.row(raw, changed['evidenceArchive']['path'])
        changed['retainedFiles'] = [s.row(b, n) for n, b in sorted(files.items())]
        reject(changed, raw)
    print(f'HOSTED_LINUX_ARM64_51_SECURITY_EVIDENCE_OK run={RUN} invariants=152 native_ctests=6 package_consumers=12 producer_probe_cases=18 fresh_probe_cases=54 negatives={rejected} publication=false')


if __name__ == '__main__':
    main()
