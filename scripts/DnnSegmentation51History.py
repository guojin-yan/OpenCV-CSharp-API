"""Prove the exact segmentation increment before projecting immutable classifier/package evidence."""
import hashlib, io, json, subprocess, zipfile
from functools import lru_cache
from pathlib import Path

BASE = 'fbb7d79735de821209f5a066ef376945eb0805e4'
IMPLEMENTATION = '3a91dafd75fb5a924cccc7205af0e278670717ec'
PREFIX = 'packaging/dnn/segmentation-5.1.0'
TABLE = PREFIX + '-evolution.json'
TABLE_SHA256 = '68ac43a75d7d2b55a8a9ddf72124a00a9efb42b748cf3774fca03d311268a87e'
SOURCE = ['src/OpenCvSharp/Dnn/DnnSegmentationModel.cs', 'src/OpenCvSharp/Dnn/DnnSegmentationTypes.cs',
 'tests/OpenCvSharp.Tests/Dnn/DnnSegmentationModelTests.cs', 'tests/OpenCvSharp.Tests/OpenCvSharp.Tests.csproj',
 'tests/OpenCvSharp.Tests/Dnn/Fixtures/segmentation-identity.README.md',
 'tests/OpenCvSharp.Tests/Dnn/Fixtures/segmentation-identity.onnx.base64',
 'tests/OpenCvSharp.Tests/Dnn/Fixtures/generate-segmentation-identity.py']
FRESH = [n for n in SOURCE if n != 'tests/OpenCvSharp.Tests/OpenCvSharp.Tests.csproj']
BASELINES = ['compatibility/managed-public-api.txt', 'compatibility/managed-public-api-summary.json']
PRODUCT = SOURCE + BASELINES + ['compatibility/api-gap-inventory.json']
SCOPES = ['Directory.Build.props', 'src/OpenCvSharp', 'tests/OpenCvSharp.Tests', *BASELINES, 'compatibility/api-gap-inventory.json']
TOOLS = ['scripts/DnnClassification51History.py', 'scripts/DnnClassification51Evidence.py',
 'scripts/Test-LocalPackageSbom51Evidence.ps1', 'scripts/AvifIcc51History.Common.ps1', 'docs/articles/dnn-model-wrapper-adr.md']
CONSUMER = ['scripts/fixtures/dnn-segmentation51-consumer/Consumer.csproj',
 'scripts/fixtures/dnn-segmentation51-consumer/Program.cs', 'scripts/Measure-DnnSegmentation51Consumers.py']
OWN = ['scripts/DnnSegmentation51History.py', 'scripts/DnnSegmentation51Evidence.py',
 'scripts/Test-DnnSegmentation51Evidence.ps1', TABLE, PREFIX + '-evidence.schema.json',
 'scripts/DnnSegmentation51Closeout.Common.ps1', 'scripts/Test-DnnSegmentation51ReleaseGate.ps1',
 'docs/articles/dnn-segmentation-preview.md', 'compatibility/opencv-5.1.0/dnn-managed-segmentation-preview.json', *CONSUMER, *TOOLS]
REFERENCES = ['packaging/video/async-public-5.1.0-evidence.json', 'packaging/video/async-linux-5.1.0-evidence.json']
CLASSIFIER_HISTORY = ['packaging/dnn/classification-5.1.0-evidence.json',
 'packaging/dnn/classification-5.1.0/evidence.zip', 'packaging/dnn/classification-5.1.0-evolution.json']
LIMITS = dict.fromkeys(['stableApiPromoted', 'nativeRebuilt', 'upstreamModelHandleBound', 'detectionImplemented',
 'cropLetterboxInversionImplemented', 'automaticMaskResizeImplemented', 'gpuNpuValidated', 'quantizationValidated',
 'arbitraryModelAccuracyProven', 'allRidsValidated', 'allTfmsNativeExecuted', 'producerIsolationClaimed',
 'completeCurrentInvariantSuiteClaimed', 'finalSbomApproved', 'publicationAllowed'], False)

def require(ok, message):
    if not ok: raise ValueError(message)
def canonical(raw): return (raw.decode('utf-8-sig').replace('\r\n', '\n').replace('\r', '\n').rstrip() + '\n').encode()
def sha(raw): return hashlib.sha256(raw).hexdigest()
def row(path, raw): return dict(path=path, bytes=len(raw), sha256=sha(raw))
def git(repo, *args): return subprocess.check_output(['git', '-C', str(repo), *args])
def snapshot(files):
    rows = [row(n, canonical(b)) for n, b in sorted(files.items())]
    return dict(paths=SCOPES, fileCount=len(rows), sha256=sha(''.join(r['path']+'|'+str(r['bytes'])+'|'+r['sha256']+'\n' for r in rows).encode()))
from DnnDetection51History import FRESH as detection_source
SOURCE = SOURCE + detection_source
FRESH = FRESH + detection_source

class EvolutionRows(dict):
    detection = None

def current_sources(repo, detection=None):
    from DnnDetection51History import transition as checked, previous as prior_detection
    if detection is None: detection = checked(repo)
    names = git(repo, 'ls-files', '--cached', '--others', '--exclude-standard', '--', *SCOPES).decode().splitlines()
    require(len(names) == len(set(names)), 'Unique segmentation source paths required')
    values = {n: prior_detection(repo, n, (Path(repo)/n).read_bytes(), detection) for n in names}
    return {n: b for n, b in values.items() if b is not None}
@lru_cache(maxsize=8)
def archived_sources(repo, revision):
    with zipfile.ZipFile(io.BytesIO(git(repo, 'archive', '--format=zip', revision, '--', *SCOPES))) as z:
        return {n: z.read(n) for n in z.namelist() if not n.endswith('/')}
@lru_cache(maxsize=8)
def archived_inputs(repo, revision):
    names = git(repo, 'ls-tree', '-r', '--name-only', revision, '--', *PRODUCT, *TOOLS, *REFERENCES, *CLASSIFIER_HISTORY).decode().splitlines()
    with zipfile.ZipFile(io.BytesIO(git(repo, 'archive', '--format=zip', revision, '--', *names))) as z:
        return {n: z.read(n) for n in z.namelist() if not n.endswith('/')}

def transition(repo, record=None, files=None):
    from DnnDetection51History import transition as checked, previous as prior_detection
    detection = checked(repo)
    repo = Path(repo)
    raw = (repo/TABLE).read_bytes()
    require(sha(canonical(raw)) == TABLE_SHA256, 'Reviewed segmentation evolution table changed')
    table = json.loads(raw)
    require(table['baselineCommit'] == BASE and table['implementationCommit'] == IMPLEMENTATION and
            table['nativeRebuilt'] is False, 'Segmentation implementation/native boundary differs')
    require([e['path'] for e in table['productInputs']] == PRODUCT and [e['path'] for e in table['verifierInputs']] == TOOLS,
            'Exact segmentation product and verifier scope required')
    prior = archived_sources(repo, BASE)
    old_inputs = archived_inputs(repo, BASE)
    implementation_inputs = archived_inputs(repo, IMPLEMENTATION)
    for entry in table['productInputs'] + table['verifierInputs']:
        name = entry['path']
        old = b'' if entry['added'] else canonical(old_inputs[name])
        require((name not in prior if name in PRODUCT else False) == entry['added'] and
                sha(old) == entry['baselineCanonicalSha256'] and
                sha(canonical(prior_detection(repo, name, (repo/name).read_bytes(), detection))) == entry['currentCanonicalSha256'], 'Unreviewed segmentation input: '+name)
        if name in PRODUCT:
            require(canonical(prior_detection(repo, name, (repo/name).read_bytes(), detection)) == canonical(implementation_inputs[name]),
                    'Segmentation product differs from its measured implementation: '+name)
    scopes = ['Directory.Build.props', 'src', 'tests/OpenCvSharp.Tests', *BASELINES, 'compatibility/api-gap-inventory.json']
    changes = git(repo, 'diff', '--name-only', BASE, '--', *scopes).decode().splitlines()
    additions = git(repo, 'ls-files', '--others', '--exclude-standard', '--', *scopes).decode().splitlines()
    require(sorted(set(changes+additions)) == sorted(set(PRODUCT + detection_source)), 'Unreviewed managed/native/API/test change after segmentation baseline')
    for name in REFERENCES + CLASSIFIER_HISTORY:
        current, old = (repo/name).read_bytes(), old_inputs[name]
        require((current == old) if name.endswith('.zip') else (canonical(current) == canonical(old)),
                'Original classifier/async receipt, archive or evolution changed: '+name)
    if record is None: record = json.loads((repo/(PREFIX+'-evidence.json')).read_bytes())
    require(record['baselineCommit'] == BASE and record['implementationCommit'] == IMPLEMENTATION and record['limits'] == LIMITS,
            'Segmentation measured source or scope missing')
    require(record['managedSourceSet'] == snapshot(current_sources(repo, detection)) == snapshot(archived_sources(repo, IMPLEMENTATION)),
            'Current complete segmentation source differs from measured implementation')
    require(record['generatorInputs'] == [row(n, canonical(prior_detection(repo, n, (repo/n).read_bytes(), detection))) for n in OWN], 'Segmentation review inputs changed')
    if files is None:
        archive = (repo/record['archive']['path']).read_bytes()
        require(row(record['archive']['path'], archive) == record['archive'], 'Segmentation proof archive changed')
        from DnnSegmentation51Evidence import unpack
        files = unpack(archive)
    from DnnSegmentation51Evidence import validate_measurement
    validate_measurement(record, files, repo, detection)
    result = EvolutionRows({e['path']: e for e in table['productInputs'] + table['verifierInputs']})
    result.detection = detection
    return result

def previous(repo, path, raw, rows=None):
    rows = transition(repo) if rows is None else rows
    from DnnDetection51History import previous as prior_detection
    raw = prior_detection(repo, path, raw, rows.detection)
    if raw is None: return None
    if path not in rows: return raw
    entry = rows[path]
    require(sha(canonical(raw)) == entry['currentCanonicalSha256'], 'Segmentation projection input differs: '+path)
    return None if entry['added'] else archived_inputs(repo, BASE)[path]

if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, required=True)
    args = parser.parse_args()
    transition(args.repository_root)
    print('SEGMENTATION_HISTORY_OK exact_product_paths='+str(len(PRODUCT)))
