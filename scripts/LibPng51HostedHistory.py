"""Keep hosted distro/headless receipts bound to their exact historical inputs."""
import hashlib
from pathlib import Path
import subprocess
from LibPng51DefaultHistory import projected

BASE = '53980b90820cc64412f849b147d91ed9b534ad93'
TOOLS = {
    'scripts/Test-HostedLinux51HeadlessEvidence.py': ('3e9338e6636acb25410415b2ef68eb6482c4a14dacb75f58dd0ff4f5eb0e2921', '03cb3f5823420bc2b0d87214a4991462e9ec4252f459ed188d6c00044d172ded'),
    'scripts/Test-HostedAlpine51SecurityEvidence.py': ('3a1e29e38784a12f30e604c84ed9e5b12ad02be9e05869dc17de48f29e0dc6fc', 'd25d820d6910dd312abfa53a76d324a4d5b7d51460c6cf7e6c2ea2592aa00ab7'),
    'scripts/Test-HostedFedora51SecurityEvidence.py': ('3dd95ee9ca7afafe6374130ead1ef6075f9f82b2dfcee80f90286aeebb89f137', '3bce63494dd30d001de05be6cc5b4d467b51b1cb6125281ed0cb80d3a11eab74'),
}


def canonical(raw):
    return (raw.decode('utf-8-sig').replace('\r\n', '\n').replace('\r', '\n').rstrip()+'\n').encode()


def historical_tool(repo, path):
    raw = (Path(repo)/path).read_bytes()
    if path not in TOOLS:
        return raw
    before_hash, current_hash = TOOLS[path]
    if hashlib.sha256(canonical(raw)).hexdigest() != current_hash:
        raise ValueError('Unreviewed hosted history caller')
    old = subprocess.check_output(['git', '-C', str(repo), 'show', BASE+':'+path])
    if hashlib.sha256(canonical(old)).hexdigest() != before_hash:
        raise ValueError('Unexpected pre-fix hosted verifier source')
    return old


def producer_inputs(repo, current_rows):
    result = []
    for entry in current_rows:
        path = entry['path']
        raw = (Path(repo)/path).read_bytes()
        current = raw.replace(b'\r\n', b'\n')
        if entry != dict(path=path, bytes=len(current), sha256=hashlib.sha256(current).hexdigest()):
            raise ValueError('Current producer inventory does not match actual source')
        previous = projected(repo, path, raw).replace(b'\r\n', b'\n')
        result.append(dict(path=path, bytes=len(previous), sha256=hashlib.sha256(previous).hexdigest()))
    return result


def first_attempt(repo):
    import io
    import json
    import re
    import zipfile
    prefix = 'packaging/release/opencv-5.1.0-hosted-libpng-first-attempt'
    record = json.loads((repo/(prefix+'.json')).read_bytes())
    data = (repo/record['archive']['path']).read_bytes()
    if record['archive'] != dict(path=prefix+'/evidence.zip', bytes=len(data), sha256=hashlib.sha256(data).hexdigest()):
        raise ValueError('Original failed-run proof archive changed')
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        if z.testzip() is not None or len(z.namelist()) != len(set(z.namelist())):
            raise ValueError('Original failed-run proof ZIP differs')
        files = {n: z.read(n) for n in z.namelist()}
    rows = [dict(path=n, bytes=len(b), sha256=hashlib.sha256(b).hexdigest()) for n, b in sorted(files.items())]
    if record['files'] != rows or record['schemaVersion'] != 1 or record['status'] != 'validation-failed-native-producers-passed' or record['runId'] != 48217559705 or record['executedSourceCommit'] != BASE:
        raise ValueError('Failed-run source identity differs')
    if any(record[k] is not False for k in ['fullSuitePassed', 'newProductDelivery', 'hostedFixValidated', 'historicalPackagesRemediated', 'publicationAllowed']):
        raise ValueError('Failed hosted attempt was promoted')
    if [record[k] for k in ['declaredGuards', 'startedGuards', 'passedGuards', 'nativeCtests', 'consumersExecuted']] != [173, 121, 120, 6, 0]:
        raise ValueError('Failed-run coverage was broadened')
    run, jobs, artifacts = [json.loads(files[n+'.json']) for n in ['run', 'jobs', 'artifacts']]
    if run['id'] != record['runId'] or run['head_sha'] != BASE or run['status'] != 'completed' or run['conclusion'] != 'failure':
        raise ValueError('Original terminal workflow failure missing')
    expected_jobs = {'validate': 'failure', 'produce (full)': 'success', 'produce (mini)': 'success', 'consume': 'skipped'}
    if {j['name']: j['conclusion'] for j in jobs['jobs']} != expected_jobs or any(j['head_sha'] != BASE or j['run_id'] != record['runId'] for j in jobs['jobs']):
        raise ValueError('Original failed validation and skipped consumer scope differ')
    if artifacts['total_count'] != 2 or {a['name'] for a in artifacts['artifacts']} != {'windows-x64-51-producer-full', 'windows-x64-51-producer-mini'}:
        raise ValueError('Only the two producer artifacts were emitted')
    source = subprocess.check_output(['git', '-C', str(repo), 'show', BASE+':scripts/Test-ProjectInvariants.ps1'])
    if files['executed/Test-ProjectInvariants.ps1'] != source:
        raise ValueError('Original executed aggregate source differs')
    declared = re.findall(r'^\s+Name = "([^"\r\n]+)"\s*$', source.decode('utf-8-sig'), re.M)
    log = files['failed-validate-job.log'].decode('utf-8-sig')
    started = re.findall(r'Z ==> ([^\r\n]+)', log)
    passed = re.findall(r'Z <== ([^\r\n]+) passed', log)
    if len(declared) != 173 or started != declared[:121] or passed != declared[:120] or started[-1] != record['failedGuard'] or 'ValueError: Actual Alpine build/pack source set differs' not in log:
        raise ValueError('Actual ordered prefix and historical input rejection differ')
    for profile in ['full', 'mini']:
        producer = json.loads(files[profile+'/producer.json'])
        if producer['sourceCommit'] != BASE or producer['runId'] != str(record['runId']) or producer['ctestPassed'] != 3 or len(producer['nativeFiles']) != (18 if profile == 'full' else 7):
            raise ValueError('Actual native-only producer result differs')
        ctest = files[profile+'/wrapper-build.stdout.log'].decode('utf-8-sig')
        tests = re.findall(r'^([1-3])/3 Test #\1: (JYPPX\.OpenCV\.\S+)\s+\.+\s+Passed\s+[0-9.]+ sec\s*$', ctest, re.M)
        if tests != [('1', 'JYPPX.OpenCV.NativeSmoke'), ('2', 'JYPPX.OpenCV.NativeAbiGeneratedCheck'), ('3', 'JYPPX.OpenCV.NativeAbiExportAudit')] or re.search(r'^100% tests passed(?:, 0 tests failed)? out of 3\r?$', ctest, re.M) is None:
            raise ValueError('Actual native CTest output is missing')
    return record


def check(repo):
    import copy
    import json
    import tempfile
    import zipfile
    import io
    import HostedAlpine51Security as alpine
    import HostedFedora51Security as fedora
    repo = Path(repo).resolve()
    first_attempt(repo)
    expected = {}
    for module, name in [(alpine, 'alpine'), (fedora, 'fedora')]:
        record = json.loads((repo/('packaging/release/opencv-5.1.0-hosted-'+name+'-security-evidence.json')).read_bytes())
        raw = (repo/record['archive']['path']).read_bytes()
        if hashlib.sha256(raw).hexdigest() != record['archive']['sha256']:
            raise ValueError('Original hosted evidence archive changed')
        with zipfile.ZipFile(io.BytesIO(raw)) as z:
            producer = json.loads(z.read('producer/producer.json'))
        actual = producer_inputs(repo, module.sources(repo))
        if actual != producer['sourceInputs']:
            raise ValueError('Exact original hosted producer inputs differ')
        expected[name] = {r['path']: r for r in producer['sourceInputs']}
    for name in TOOLS:
        if canonical(historical_tool(repo, name)) != canonical(subprocess.check_output(['git', '-C', str(repo), 'show', BASE+':'+name])):
            raise ValueError('Exact historical verifier source was not preserved')
    headless = json.loads((repo/'packaging/release/opencv-5.1.0-hosted-linux-headless-evidence.json').read_bytes())
    import Linux51Security as security
    with zipfile.ZipFile(repo/headless['archive']['path']) as z:
        snapshot = json.loads(z.read('producer/base/security/build.json'))
    executed_repo = security.repository_at_commit(repo, '6f9402c0e02c122a270ba73fcbb1aa657960e19b')
    if snapshot['sourceInputs'] != security.source_rows(executed_repo):
        raise ValueError('Headless source snapshot differs from its immutable executed Git inputs')
    selected = ['scripts/Apply-OpenCvSourcePatches.ps1', 'scripts/New-RuntimeInputArtifact.ps1', 'src/OpenCvSharp.Native/CMakeLists.txt']
    from LibPng51DefaultHistory import MANIFEST
    names = selected+list(TOOLS)+[MANIFEST]
    rejected = 0
    def reject(operation):
        nonlocal rejected
        try:
            operation()
        except (ValueError, FileNotFoundError, subprocess.CalledProcessError):
            rejected += 1
            return
        raise ValueError('Unreviewed hosted history fixture was accepted')
    temporary_parent = Path(tempfile.gettempdir()).resolve()
    with tempfile.TemporaryDirectory(prefix='opencv-hosted-libpng-history-', dir=temporary_parent) as temporary:
        fixture = Path(temporary).resolve()
        if fixture.parent != temporary_parent or not fixture.name.startswith('opencv-hosted-libpng-history-'):
            raise ValueError('Unsafe temporary history fixture')
        subprocess.run(['git', 'clone', '--shared', '--no-checkout', '--quiet', '--', str(repo), str(fixture)], check=True)
        originals = {n: (repo/n).read_bytes() for n in names}
        for name, raw in originals.items():
            path = fixture/name; path.parent.mkdir(parents=True, exist_ok=True); path.write_bytes(raw)
        def inventory():
            rows = []
            for name in selected:
                raw = (fixture/name).read_bytes().replace(b'\r\n', b'\n')
                rows.append(dict(path=name, bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest()))
            return rows
        baseline = inventory()
        def validate(rows=None):
            observed = producer_inputs(fixture, inventory() if rows is None else rows)
            for distro in expected:
                if observed != [expected[distro][n] for n in selected]:
                    raise ValueError('Original native/producer input differs')
        validate()
        for name in TOOLS:
            (fixture/name).write_bytes(originals[name]+b'\n# unreviewed verifier\n')
            reject(lambda name=name: historical_tool(fixture, name))
            (fixture/name).write_bytes(originals[name])
        for name in selected:
            (fixture/name).write_bytes(originals[name]+b'\n# unreviewed producer/native source\n')
            reject(validate)
            reject(lambda: validate(baseline))
            (fixture/name).write_bytes(originals[name])
        (fixture/MANIFEST).unlink()
        reject(validate)
        (fixture/MANIFEST).write_bytes(originals[MANIFEST])
        manifest = json.loads(originals[MANIFEST]); manifest['historicalBinariesRemediated'] = True
        (fixture/MANIFEST).write_text(json.dumps(manifest), encoding='utf-8')
        reject(validate)
        (fixture/MANIFEST).write_bytes(originals[MANIFEST])
        missing = copy.deepcopy(baseline[:-1])
        reject(lambda: validate(missing))
        forged = copy.deepcopy(baseline); forged[0]['sha256'] = '0'*64
        reject(lambda: validate(forged))
    print('LIBPNG_51_HOSTED_HISTORY_OK original_receipts=3 exact_verifiers=3 projected_producer_paths=2 negative_fixtures='+str(rejected)+' native_exemption=false historical_packages_remediated=false', flush=True)


if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, required=True)
    arguments = parser.parse_args()
    check(arguments.repository_root)
