"""Verify the narrowly scoped real-package provenance and SPDX regression."""
import argparse
import copy
import hashlib
import json
import re
import xml.etree.ElementTree as ET
from pathlib import Path

import Linux51Security as s

COMMIT = 'db44e98dd60d8634734f7e432f3eeac026907b08'
PREFIX = 'packaging/release/opencv-5.1.0-linux-package-provenance'
LIMITS = dict.fromkeys(('nativeRebuildExecuted', 'hostedRebuildExecuted', 'consumerExecuted',
                       'originalHostedPackagesRewritten', 'finalReleaseSbomApproved',
                       'completeThirdPartyReview', 'publicationAllowed'), False)
SOURCES = sorted(['scripts/New-GenericLinuxPreviewPackage.ps1', 'scripts/New-ReleasePackageSbom.ps1',
                  'scripts/Stage-Runtime.ps1', 'scripts/Normalize-NuGetPackageDeterminism.ps1',
                  'Directory.Build.props', 'packaging/runtime/JYPPX.OpenCV.runtime/JYPPX.OpenCV.runtime.csproj'])
ORIGINALS = {'full': '31a6dd51d5487830c2089c3f1690249e480782b46bc68f73b6f7bf2b4c9ad1f7',
             'mini': '59dd075105ee603ca09905b2819a9dd60d3b9bb4c2b2a39316400ffe4dbebe7b'}


def repository(xml):
    node = ET.fromstring(xml).find('.//{*}repository')
    s.require(node is not None, 'Repository metadata absent')
    return node.attrib


def validate(record, repo, data):
    s.require(record['schemaVersion'] == 1 and record['status'] == 'verified-local-linux-x64-package-provenance-only'
              and record['openCvVersion'] == '5.1.0' and record['sourceCommit'] == COMMIT and record['rid'] == 'linux-x64'
              and record['limits'] == LIMITS and record['strictSpdxWriteAndCheckPassed'] is True
              and re.fullmatch(r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ', record['created']), 'Local package validation scope differs')
    s.require(record['evidenceArchive'] == s.row(data, PREFIX+'/evidence.zip'), 'Provenance archive bytes differ')
    files = s.unzip(data)
    s.require(record['retainedFiles'] == [s.row(b, p) for p, b in sorted(files.items())], 'Retained inventory differs')
    source = s.repository_at_commit(repo, COMMIT)
    s.require(record['sourceInputs'] == [s.row((source/p).read_bytes(), p) for p in SOURCES], 'Executed source identity differs')
    for p in SOURCES:
        s.require(files['executed/'+p] == (source/p).read_bytes(), 'Executed packer/generator differs')
    s.require([p['profile'] for p in record['profiles']] == ['full', 'mini']
              and [p['profile'] for p in record['originalHostedPackages']] == ['full', 'mini'], 'Full/Mini closure differs')
    for package, old in zip(record['profiles'], record['originalHostedPackages']):
        profile = package['profile']
        count = 52 if profile == 'full' else 19
        package_id = 'JYPPX.OpenCV.runtime.linux-x64.preview'+('.mini' if profile == 'mini' else '')
        expected_repository = dict(type='git', url='https://github.com/guojin-yan/OpenCV-CSharp-API', commit=COMMIT)
        s.require(package['repository'] == repository(files[profile+'.nuspec']) == expected_repository
                  and package['package']['path'] == profile+'/'+package_id+'.5.1.0.nupkg'
                  and package['nativeBytesUnchangedFromLocalInput'] is True, 'New package repository/native binding differs')
        sidecar = json.loads(files[profile+'/generic-linux-preview-package-evidence-'+profile+'.json'])
        s.require(sidecar['SourceCommit'] == COMMIT and sidecar['RepositoryCommitVerified'] is True
                  and sidecar['PackageSha256'] == package['package']['sha256']
                  and sidecar['PackageBytes'] == package['package']['bytes']
                  and sidecar['NativeSmokeExecuted'] is False and sidecar['ConsumerEvidencePending'] is True, 'Packer sidecar scope differs')
        s.require(old['sha256'] == ORIGINALS[profile] and old['repositoryCommitPresent'] is False
                  and repository(files['original-hosted-'+profile+'.nuspec']) == {k: v for k, v in expected_repository.items() if k != 'commit'}, 'Original hosted metadata gap was rewritten')
        spdx_raw = files[profile+'.spdx.json']
        spdx = json.loads(spdx_raw)
        top = spdx['packages'][0]
        s.require(package['spdx'] == s.row(spdx_raw, profile+'.spdx.json') and spdx['spdxVersion'] == 'SPDX-2.3'
                  and spdx['creationInfo']['created'] == record['created'] and top['name'] == package_id
                  and top['sourceInfo'] == expected_repository['url']+' commit '+COMMIT+'; OpenCV 5.1.0.'
                  and top['checksums'] == [dict(algorithm='SHA256', checksumValue=package['package']['sha256'])], 'SPDX package/source binding differs')
        native = []
        sha1s = []
        for entry in spdx['files']:
            name = entry['fileName']
            checksums = {c['algorithm']: c['checksumValue'] for c in entry['checksums']}
            sha1s.append(checksums['SHA1'])
            if name.startswith('./runtimes/linux-x64/native/'):
                native.append((Path(name).name, checksums['SHA256']))
            s.require(dict(spdxElementId=top['SPDXID'], relationshipType='CONTAINS', relatedSpdxElement=entry['SPDXID'])
                      in spdx['relationships'], 'SPDX file containment absent')
        s.require(len(native) == len(package['nativeFiles']) == count and sorted(native) == sorted((p['path'], p['sha256']) for p in package['nativeFiles'])
                  and len(spdx['files']) == package['spdxFiles'] == package['entries'] == (62 if profile == 'full' else 29), 'SPDX/native file closure differs')
        s.require(top['packageVerificationCode']['packageVerificationCodeValue'] == hashlib.sha1(''.join(sorted(sha1s)).encode()).hexdigest(), 'SPDX verification code differs')
        for phase in ['write', 'check']:
            text = files[profile+'-sbom-'+phase+'.stdout.log'].decode('utf-8-sig')
            s.require('SPDX_PACKAGE_SBOM_OK' in text and 'mode='+('check' if phase == 'check' else 'write') in text
                      and package['package']['sha256'] in text and not files[profile+'-sbom-'+phase+'.stderr.log'], 'Actual strict SPDX execution missing')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    record = s.read(repo/(PREFIX+'-evidence.json'))
    data = (repo/record['evidenceArchive']['path']).read_bytes()
    validate(record, repo, data)
    rejected = 0
    mutations = [lambda r: r.update(sourceCommit='0'*40), lambda r: r['profiles'][0]['repository'].update(commit='0'*40),
                 lambda r: r['profiles'][1]['nativeFiles'].pop(), lambda r: r['originalHostedPackages'][0].update(repositoryCommitPresent=True)]
    mutations += [lambda r, k=k: r['limits'].update({k: True}) for k in LIMITS]
    for mutate in mutations:
        changed = copy.deepcopy(record)
        mutate(changed)
        try: validate(changed, repo, data)
        except ValueError: rejected += 1
        else: raise ValueError('Forged package provenance accepted')
    for kind in ['source', 'spdx', 'original-nuspec']:
        files = s.unzip(data)
        if kind == 'source': files['executed/scripts/New-GenericLinuxPreviewPackage.ps1'] += b'# substituted'
        elif kind == 'original-nuspec': files['original-hosted-full.nuspec'] = files['full.nuspec']
        else:
            doc = json.loads(files['mini.spdx.json'])
            entry = next(e for e in doc['files'] if '/native/' in e['fileName'])
            entry['checksums'][1]['checksumValue'] = '0'*64
            files['mini.spdx.json'] = json.dumps(doc).encode()
        changed = copy.deepcopy(record)
        altered = s.zip_bytes(files)
        changed['evidenceArchive'] = s.row(altered, PREFIX+'/evidence.zip')
        changed['retainedFiles'] = [s.row(b, p) for p, b in sorted(files.items())]
        if kind == 'spdx': changed['profiles'][1]['spdx'] = s.row(files['mini.spdx.json'], 'mini.spdx.json')
        try: validate(changed, repo, altered)
        except ValueError: rejected += 1
        else: raise ValueError('Rehashed provenance substitution accepted: '+kind)
    print(f'LINUX_51_PACKAGE_PROVENANCE_EVIDENCE_OK profiles=2 native_entries=71 strict_spdx=2 negatives={rejected} hosted_rebuild=false')


if __name__ == '__main__': main()
