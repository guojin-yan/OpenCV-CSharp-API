"""Verify Windows notice coverage, unchanged payloads and actual package consumers."""
import argparse
import copy
import gzip
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import re
import tempfile
import xml.etree.ElementTree as ET
import zipfile

PREFIX = "packaging/release/opencv-5.1.0-windows-thirdparty"
COMPONENTS = "packaging/release/opencv-5.1.0-windows-components"
INPUTS = "packaging/release/opencv-5.1.0-windows-build-inputs"
BUILD = "854ad54d70d2f22764c4b9a1f9f491dc22be1dbf"
RUN_FILES = ['Consumer.csproj', 'Program.cs', 'NuGet.Config', 'global.json', 'obj/project.assets.json', 'sdk.stdout.log', 'sdk.stderr.log',
             'restore.stdout.log', 'restore.stderr.log', 'publish.stdout.log', 'publish.stderr.log', 'execute.stdout.log', 'execute.stderr.log',
             'results/two-pixels.png', 'results/three-frames.avi']


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def module(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


def decode_zip(data):
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        require(archive.testzip() is None, "Retained ZIP CRC failure")
        names = archive.namelist()
        require(len({n.casefold() for n in names}) == len(names), "Duplicate retained entry")
        return {n: archive.read(n) for n in names}


def inventory(rows):
    require(len({r['path'].casefold() for r in rows}) == len(rows), "Duplicate inventory path")
    require([r['path'] for r in rows] == sorted(r['path'] for r in rows), "Unsorted inventory")
    for row in rows:
        require(row['bytes'] >= 0 and re.fullmatch('[a-f0-9]{64}', row['sha256']) and
                not re.search(r'(?:^|/)\.{1,2}(?:/|$)|[:\\]', row['path']) and not row['path'].startswith('/'), "Invalid inventory row")
    return {r['path']: r for r in rows}


def xml_structure(node):
    return (node.tag, sorted(node.attrib.items()), (node.text or '').strip(), [xml_structure(child) for child in node])


def validate(record, repo, resources, measurement, pack, artifacts=False):
    require(record['schemaVersion'] == 1 and record['status'] == 'verified-local-windows-x64-notice-supplement' and
            record['openCvVersion'] == '5.1.0' and record['rid'] == 'win-x64' and record['worktreeChangesIncluded'] is True and
            record['nativeBuildSourceCommit'] == BUILD and record['nativeBuildRunId'] == 46502898256 and
            re.fullmatch('[a-f0-9]{40}', record['repackagingBaseCommit']), "Candidate identity differs")
    require(record['limits'] == pack.LIMITS, "Candidate cannot imply release approval or hosted validation")
    source_inputs = []
    for path in sorted(measurement.TOOLS):
        text = (repo / path).read_text(encoding='utf-8-sig').replace('\r\n', '\n').replace('\r', '\n').rstrip() + '\n'
        source_inputs.append({'path': path, 'bytes': len(text.encode()), 'sha256': sha(text.encode())})
    require(record['sourceInputs'] == source_inputs, "Executed tooling binding differs")
    ref_paths = [COMPONENTS + '-evidence.json', INPUTS + '-evidence.json'] + [INPUTS + '/' + p + '/producer/producer.json' for p in ('full', 'mini')]
    require([r['path'] for r in record['references']] == ref_paths, "Measured references differ")
    for row in record['references']:
        data = (repo / row['path']).read_bytes()
        require(len(data) == row['bytes'] and sha(data) == row['sha256'], "Parent source binding differs")
    components = json.loads((repo / (COMPONENTS + '-evidence.json')).read_bytes())
    full_producer = json.loads((repo / INPUTS / 'full/producer/producer.json').read_bytes())
    managed_source = next(p for p in full_producer['packages'] if p['path'] == 'JYPPX.OpenCV.CSharp.API.5.1.0.nupkg')
    source_root = 'artifacts/opencv-5.1.0-windows-build-inputs/' + BUILD + '/artifacts/'
    require(record['managed'] == {'path': source_root + 'windows-x64-51-input-producer-full/packages/' + managed_source['path'],
                                   'bytes': managed_source['bytes'], 'sha256': managed_source['sha256']}, "Managed archive is not bound to the original hosted producer")
    upstream_notices = decode_zip((repo / COMPONENTS / 'source-notices.zip').read_bytes())
    retained = inventory(record['retainedFiles'])
    expected_retained = {PREFIX + '/execution.json'}
    for profile in ('full', 'mini'):
        expected_retained.update(PREFIX + '/' + profile + '/' + n for n in ('additions.zip', 'metadata.zip', 'original-metadata.zip', 'candidate.spdx.json'))
        for tfm in ('net8.0', 'net10.0'):
            expected_retained.update(PREFIX + '/' + profile + '-' + tfm + '/' + n for n in RUN_FILES + ['consumer.json'])
    require(set(retained) == expected_retained, "Retained evidence closure differs")
    for name, row in retained.items():
        data = resources[name]
        require(len(data) == row['bytes'] and sha(data) == row['sha256'], "Retained evidence bytes differ: " + name)

    def bound(row):
        require(row == retained[row['path']], "Retained file reference differs")
        return resources[row['path']]

    require([p['profile'] for p in record['packages']] == ['full', 'mini'], "Candidate profiles differ")
    packages = {}
    for package in record['packages']:
        profile = package['profile']
        packages[profile] = package
        require(package['limits'] == pack.LIMITS and package['candidateOnly'] is True and package['nativeBytesChanged'] is False and package['regenerationIdentical'] is True,
                "Supplement scope differs")
        package_id = 'JYPPX.OpenCV.runtime.win-x64' + ('.mini' if profile == 'mini' else '')
        version = '5.1.0-licenses.' + record['repackagingBaseCommit'][:7]
        require(package['packageId'] == package_id and package['packageVersion'] == version and package['repackagingBaseCommit'] == record['repackagingBaseCommit']
                and package['nativeBuildSourceCommit'] == BUILD and package['nativeBuildRunId'] == 46502898256
                and package['componentEvidenceSha256'] == record['references'][0]['sha256'], "Supplement package identity differs")
        producer = json.loads((repo / INPUTS / profile / 'producer/producer.json').read_bytes())
        original = next(p for p in producer['packages'] if p['path'] == package_id + '.5.1.0.nupkg')
        require(package['original']['sha256'] == original['sha256'] == package['originalPackageSha256'] and package['original']['bytes'] == original['bytes'], "Original archive binding differs")
        require(package['original']['path'] == source_root + 'windows-x64-51-input-producer-' + profile + '/packages/' + original['path']
                and Path(package['path']).name == package_id + '.' + version + '.nupkg' and not Path(package['path']).is_absolute()
                and not re.search(r'(?:^|/)\.{1,2}(?:/|$)|[:\\]', package['path']), "Candidate/parent artifact path differs")
        variant = next(v for v in components['variants'] if v['profile'] == profile)
        require(package['components'] == variant['components'], "Observed component set differs")
        entries, parent_entries = inventory(package['entries']), inventory(package['originalEntries'])
        added = decode_zip(bound(package['additions']))
        metadata = decode_zip(bound(package['metadata']))
        original_metadata = decode_zip(bound(package['originalMetadata']))
        expected_added = {'licenses/project/LICENSE.txt', 'licenses/opencv/LICENSE.txt', 'licenses/opencv_contrib/LICENSE.txt',
                          'licenses/embedded-source-notices.txt', 'THIRD_PARTY_NOTICES.txt', 'build/original-runtime.provenance.json', 'build/third-party-supplement.json'}
        selected = [c for c in components['components'] if c['id'] in package['components']]
        for component in selected:
            for notice in component['notices']:
                expected_added.add(notice['path'])
                require(added[notice['path']] == upstream_notices[notice['path']] and sha(added[notice['path']]) == notice['sha256'], "Missing or changed original upstream notice")
        require(set(added) == expected_added and package['addedEntries'] == sorted(added), "Supplement notice closure differs")
        require(added['licenses/embedded-source-notices.txt'] == upstream_notices['licenses/embedded-source-notices.txt'], "Leading source notices differ")
        require(added['licenses/project/LICENSE.txt'] == (repo / 'LICENSE').read_bytes(), "Project license differs")
        for name in ('opencv', 'opencv_contrib'):
            data = added['licenses/' + name + '/LICENSE.txt']
            require(hashlib.sha1(b'blob ' + str(len(data)).encode() + b'\0' + data).hexdigest() == 'd645695673349e3947e8e5ae42332d0ac3164cd7', "Official project LICENSE blob differs")
        text = added['THIRD_PARTY_NOTICES.txt'].decode('utf-8')
        require('This software is based in part on the work of the Independent JPEG Group.' in text, "Required JPEG acknowledgement missing")
        for name in ('licenses/project/LICENSE.txt', 'licenses/opencv/LICENSE.txt', 'licenses/opencv_contrib/LICENSE.txt'):
            require(added[name].decode('utf-8-sig') in text, "Project license not included in aggregate notice")
        for component in components['components']:
            require((component['id'] + ' / ' + component['version'] in text) == (component['id'] in package['components']), "Aggregate profile attribution differs")
            if component['id'] in package['components']:
                for notice in component['notices']:
                    require(added[notice['path']].decode('utf-8-sig') in text, "Aggregate notice omitted an original license text")
        changed = set(package['changedEntries'])
        require(changed == set(metadata) and len(changed) == 4 and {'[Content_Types].xml', 'build/JYPPX.OpenCV.runtime.provenance.json'} <= changed
                and len([n for n in changed if n.endswith('.nuspec')]) == len([n for n in changed if n.endswith('.psmdcp')]) == 1, "Unexpected parent metadata change")
        require(set(original_metadata) == changed, "Original metadata closure differs")
        for name, data in original_metadata.items():
            require(parent_entries[name]['bytes'] == len(data) and parent_entries[name]['sha256'] == sha(data)
                    and parent_entries[name]['sha1'] == hashlib.sha1(data).hexdigest(), "Original metadata bytes differ")
        require(set(entries) == set(parent_entries) | set(added) and not set(parent_entries).intersection(added), "Parent package entry closure changed")
        for name, row in parent_entries.items():
            if name not in changed:
                require(entries[name] == row, "Original payload changed: " + name)
        for name, data in {**added, **metadata}.items():
            require(entries[name]['bytes'] == len(data) and entries[name]['sha256'] == sha(data) and entries[name]['sha1'] == hashlib.sha1(data).hexdigest(), "Supplement entry binding differs")
        parent = json.loads(added['build/original-runtime.provenance.json'])
        require(sha(added['build/original-runtime.provenance.json']) == parent_entries['build/JYPPX.OpenCV.runtime.provenance.json']['sha256'], "Original provenance bytes changed")
        provenance = json.loads(metadata['build/JYPPX.OpenCV.runtime.provenance.json'])
        require(provenance['PackageVersion'] == '5.1.0.0-licenses.' + record['repackagingBaseCommit'][:7] and provenance['OriginalPackageVersion'] == parent['PackageVersion'] == '5.1.0.0'
                and provenance['SyntheticRuntimeInputs'] is False and provenance['RuntimeFiles'] == parent['RuntimeFiles'], "Supplement provenance identity differs")
        expected_licenses = parent['LicenseFiles'] + [{'PackagePath': n, 'SourcePath': 'build-bound-notice:' + BUILD} for n in sorted(added) if n.startswith('licenses/')]
        require(provenance['LicenseFiles'] == expected_licenses, "Supplement provenance license closure differs")
        expected_provenance = {**parent, 'OriginalPackageVersion': '5.1.0.0', 'PackageVersion': '5.1.0.0-licenses.' + record['repackagingBaseCommit'][:7],
                               'ThirdPartySupplement': 'build/third-party-supplement.json', 'ParentProvenance': 'build/original-runtime.provenance.json', 'LicenseFiles': expected_licenses}
        require(provenance == expected_provenance, "Unexpected parent provenance field change")
        supplement = json.loads(added['build/third-party-supplement.json'])
        for key, value in supplement.items():
            require(package[key] == value, "Supplement record differs: " + key)
        nuspec = ET.fromstring(metadata[next(n for n in metadata if n.endswith('.nuspec'))])
        ns = nuspec.tag.split('}')[0] + '}'
        node = nuspec.find(ns + 'metadata')
        require(node.find(ns + 'id').text == package_id and node.find(ns + 'version').text == version
                and node.find(ns + 'license').attrib == {'type': 'file'} and node.find(ns + 'license').text == 'THIRD_PARTY_NOTICES.txt'
                and node.find(ns + 'repository').attrib['commit'] == record['repackagingBaseCommit'] and node.find(ns + 'licenseUrl') is None, "Nuspec identity or license declaration differs")
        nuspec_path = next(n for n in metadata if n.endswith('.nuspec'))
        parent_nuspec = ET.fromstring(original_metadata[nuspec_path])
        parent_node = parent_nuspec.find(ns + 'metadata')
        require(parent_node.find(ns + 'repository').attrib['commit'] == BUILD and parent_node.find(ns + 'version').text == '5.1.0', "Original nuspec source identity differs")
        parent_node.find(ns + 'version').text = version
        parent_node.find(ns + 'repository').set('commit', record['repackagingBaseCommit'])
        parent_license = parent_node.find(ns + 'license')
        parent_license.attrib = {'type': 'file'}
        parent_license.text = 'THIRD_PARTY_NOTICES.txt'
        for element in parent_node.findall(ns + 'licenseUrl'):
            parent_node.remove(element)
        require(xml_structure(nuspec) == xml_structure(parent_nuspec), "Unexpected nuspec field change")
        properties = ET.fromstring(metadata[next(n for n in metadata if n.endswith('.psmdcp'))])
        require(properties.find(properties.tag.split('}')[0] + '}version').text == version, "Core-properties package version differs")
        parent_properties = ET.fromstring(original_metadata[next(n for n in metadata if n.endswith('.psmdcp'))])
        parent_properties.find(parent_properties.tag.split('}')[0] + '}version').text = version
        require(xml_structure(properties) == xml_structure(parent_properties), "Unexpected package-properties change")
        content_types = ET.fromstring(original_metadata['[Content_Types].xml'])
        tns = content_types.tag.split('}')[0] + '}'
        for ext in sorted({Path(n).suffix[1:] for n in entries} - {''}):
            if not any(t.attrib.get('Extension') == ext for t in content_types):
                ET.SubElement(content_types, tns + 'Default', {'Extension': ext, 'ContentType': 'application/json' if ext == 'json' else 'text/plain'})
        require(xml_structure(ET.fromstring(metadata['[Content_Types].xml'])) == xml_structure(content_types), "Unexpected OPC content-type change")
        native = [e for e in package['entries'] if e['path'].startswith('runtimes/')]
        require(len(native) == len(producer['nativeFiles']) == (18 if profile == 'full' else 7), "Native payload count differs")
        require({Path(e['path']).name: (e['bytes'], e['sha256']) for e in native} == {e['path']: (e['bytes'], e['sha256']) for e in producer['nativeFiles']}, "Native payload no longer matches hosted producer")
        spdx_package = {**package, 'noticeText': text}
        expected_spdx = pack.json_bytes(measurement.make_spdx(spdx_package, components, record['createdUtc']))
        require(bound(package['sbom']) == expected_spdx, "Candidate SPDX inventory differs")
        if artifacts:
            for key in ('path', 'original'):
                row = package if key == 'path' else package['original']
                data = (repo / row['path']).read_bytes()
                require(len(data) == row['bytes'] and sha(data) == row['sha256'], "Raw candidate/parent archive drift")
                expected = package['entries'] if key == 'path' else package['originalEntries']
                require(pack.entry_rows(pack.read_archive(repo / row['path'])) == expected, "Raw archive entries differ")
    execution = json.loads(bound(record['execution']))
    require(execution['execution'] == 'local-windows-x64' and execution['processArchitecture'] == 'X64' and execution['sdkInstalled'] is True
            and execution['producerIsolationClaimed'] is False and execution['loaderOverridesAbsent'] is True and execution['publicationAllowed'] is False, "Local execution scope differs")
    require([(r['profile'], r['targetFramework']) for r in record['consumers']] == [(p, t) for p in ('full', 'mini') for t in ('net8.0', 'net10.0')], "Consumer matrix differs")
    for index, run in enumerate(record['consumers']):
        package = packages[run['profile']]
        raw = json.loads(bound(run['record']))
        for key in raw.keys() - {'retainedFiles'}:
            require(run[key] == raw[key] == execution['runs'][index][key], "Original consumer record differs: " + key)
        require(run['status'] == 'passed' and run['exitCode'] == run['warnings'] == 0 and run['hosted'] is False
                and run['packageId'] == package['packageId'] and run['packageVersion'] == package['packageVersion'] and run['packageSha256'] == package['sha256'], "Consumer did not use the supplemented package")
        prefix = PREFIX + '/' + run['profile'] + '-' + run['targetFramework'] + '/'
        require([r['path'] for r in run['retainedFiles']] == [prefix + n for n in RUN_FILES], "Consumer evidence closure differs")
        blobs = {r['path'][len(prefix):]: bound(r) for r in run['retainedFiles']}
        require(blobs['Program.cs'].replace(b'\r\n', b'\n') == (repo / 'tools/HostedWindowsX64PackageSmoke/Program.cs').read_bytes().replace(b'\r\n', b'\n'), "Executed smoke source differs")
        require(blobs['sdk.stdout.log'].decode('utf-8-sig').strip() == run['sdkVersion'], "Actual SDK version differs")
        project = ET.fromstring(blobs['Consumer.csproj'])
        refs = {p.attrib['Include']: p.attrib['Version'] for p in project.findall('.//PackageReference')}
        require(refs == {'JYPPX.OpenCV.CSharp.API': '5.1.0', package['packageId']: package['packageVersion']} and not project.findall('.//ProjectReference'), "Consumer source package references differ")
        assets = json.loads(blobs['obj/project.assets.json'])
        for name, version in refs.items():
            require(name + '/' + version in assets['libraries'], "Restored dependency identity differs")
        stdout = blobs['execute.stdout.log'].decode('utf-8-sig')
        for marker in ('HOSTED_WINDOWS_X64_51_SMOKE_OK', 'pngBytes=71', 'pngPixelsExact=true', 'videoFrames=3', 'videoEof=true', 'runtimeVersion=' + run['runtimeVersion'],
                       'dnnInferenceCount=' + ('2' if run['profile'] == 'full' else '0')):
            require(stdout.count(marker) == 1, "Missing or duplicated actual smoke marker")
        require(('dnn=OpenCV-CPU-identity-values-exact' if run['profile'] == 'full' else 'dnn=entrypoint-absent') in stdout, "Actual DNN profile result differs")
        error_lines = blobs['execute.stderr.log'].decode('utf-8-sig').splitlines()
        require((not error_lines if run['profile'] == 'mini' else len(error_lines) <= 1 and all(re.fullmatch(r'\[ WARN:.*\] global .*net.*setPreferableTarget.*(not supported|not implemented|does not support|ignored).*', e) for e in error_lines)), "Unreviewed native consumer stderr")
        require(sha(blobs['results/two-pixels.png']) == re.search(r'^pngSha256=([a-f0-9]{64})', stdout, re.M)[1]
                and sha(blobs['results/three-frames.avi']) == re.search(r'^videoSha256=([a-f0-9]{64})', stdout, re.M)[1], "Native output media bytes differ from executed hashes")
        native = {Path(e['path']).name: e for e in package['entries'] if e['path'].startswith('runtimes/')}
        loaded = re.findall(r'^nativeLoaded=([^\r\n]+)\r?$', stdout, re.M)
        require(len(loaded) == len(native) and {p.replace('\\', '/').rsplit('/', 1)[-1] for p in loaded} == set(native), "Actual loaded native closure differs")
        require(all(p.replace('\\', '/').casefold().rsplit('/', 1)[0] == (run['workingDirectory'].replace('\\', '/') + '/publish').casefold() for p in loaded), "Native library loaded from producer paths")
        for name in ('restore.stdout.log', 'restore.stderr.log', 'publish.stdout.log', 'publish.stderr.log'):
            require(not re.search(r'(?im)\bwarning\s+(?:[A-Z]+\d+|:)|\b(?:IL[23]\d{3}|NU\d{4})\b', blobs[name].decode('utf-8-sig')), "Unreviewed restore/publish warning")
        restored = inventory(sorted(run['restoredEntries'], key=lambda r: r['path']))
        require(set(restored) == set(package['addedEntries']) | {e['path'] for e in native.values()}, "Restored notice/native closure differs")
        current = {e['path']: e for e in package['entries']}
        require(all((r['bytes'], r['sha256']) == (current[n]['bytes'], current[n]['sha256']) for n, r in restored.items()), "Restored notice/native bytes differ")
        published = {r['path']: r for r in run['publishedFiles']}
        require(all((published[n]['bytes'], published[n]['sha256']) == (e['bytes'], e['sha256']) for n, e in native.items()), "Published native bytes differ")
        for archive in (record['managed'], package):
            found = [a for a in run['cacheArchives'] if Path(a['path']).name.casefold() == Path(archive['path']).name.casefold()]
            require(len(found) == 1 and found[0]['sha256'] == archive['sha256'] and found[0]['bytes'] == archive['bytes'], "Actual restored archive bytes differ")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument('--require-artifacts', action='store_true')
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    pack = module(repo / 'scripts/New-Windows51ThirdPartyCandidates.py', 'windows_notice_pack')
    measurement = module(repo / 'scripts/Measure-Windows51ThirdPartyEvidence.py', 'windows_notice_measure')
    record = json.loads((repo / (PREFIX + '-evidence.json')).read_bytes())
    resources = {r['path']: (repo / r['path']).read_bytes() for r in record['retainedFiles']}
    validate(record, repo, resources, measurement, pack, args.require_artifacts)
    mutations = [
        ('wrong version', lambda r: r.update(openCvVersion='5.0.0')),
        ('wrong native source', lambda r: r.update(nativeBuildSourceCommit='0' * 40)),
        ('wrong native run', lambda r: r.update(nativeBuildRunId=1)),
        ('missing reference', lambda r: r['references'].pop()),
        ('tooling drift', lambda r: r['sourceInputs'][0].update(sha256='0' * 64)),
        ('missing profile', lambda r: r['packages'].pop()),
        ('profile swapped', lambda r: r['packages'].reverse()),
        ('component omitted', lambda r: r['packages'][0]['components'].pop()),
        ('notice omitted', lambda r: r['packages'][0]['addedEntries'].pop()),
        ('parent archive drift', lambda r: r['packages'][0]['original'].update(sha256='0' * 64)),
        ('native byte promotion', lambda r: r['packages'][0].update(nativeBytesChanged=True)),
        ('runtime entry omitted', lambda r: r['packages'][0]['entries'].pop()),
        ('original payload drift', lambda r: r['packages'][0]['originalEntries'][0].update(sha256='0' * 64)),
        ('consumer missing', lambda r: r['consumers'].pop()),
        ('consumer skipped', lambda r: r['consumers'][0].update(status='skipped')),
        ('false hosted consumer', lambda r: r['consumers'][0].update(hosted=True)),
        ('wrong restored package', lambda r: r['consumers'][0].update(packageSha256='0' * 64)),
        ('restored notice missing', lambda r: r['consumers'][0]['restoredEntries'].pop()),
        ('published native drift', lambda r: r['consumers'][0]['publishedFiles'][0].update(sha256='0' * 64)),
        ('retained evidence omitted', lambda r: r['retainedFiles'].pop()),
        ('spdx drift', lambda r: r['packages'][0]['sbom'].update(sha256='0' * 64))]
    for key in pack.LIMITS:
        mutations.append(('false ' + key, lambda r, k=key: r['limits'].update({k: True})))
    for name, mutate in mutations:
        mutant = copy.deepcopy(record)
        mutate(mutant)
        try:
            validate(mutant, repo, resources, measurement, pack)
        except (ValueError, KeyError, IndexError, TypeError, StopIteration):
            continue
        raise ValueError('Accepted evidence tampering: ' + name)
    archive_cases = ['../escape', '/absolute', 'C:/drive', 'folder\\entry', '.signature.p7s']
    with tempfile.TemporaryDirectory(prefix='windows51-notice-rejections-') as scratch:
        for name in archive_cases:
            path = Path(scratch) / 'invalid.zip'
            with zipfile.ZipFile(path, 'w') as z:
                entry = zipfile.ZipInfo('placeholder')
                entry.filename = name
                z.writestr(entry, b'bad')
            try:
                pack.read_archive(path)
            except ValueError:
                continue
            raise ValueError('Accepted unsafe/signed archive: ' + name)
    print('WINDOWS_51_NOTICES_EVIDENCE_OK packages=2 components=14/10 native_dlls=25 consumers=4 negative_fixtures=' + str(len(mutations) + len(archive_cases)) + ' publication=false')


if __name__ == '__main__':
    main()
