"""Prove the exact classifier increment before projecting immutable earlier package evidence."""
import hashlib, io, json, subprocess, zipfile
from functools import lru_cache
from pathlib import Path

BASE = '35757a031b37d350a03901b36e75a862c475549f'
IMPLEMENTATION = 'e72569cdb524f60f2ec4b82ae4ed3748803c118a'
PREFIX = 'packaging/dnn/classification-5.1.0'
TABLE = PREFIX + '-evolution.json'
TABLE_SHA256 = 'd28357703950e1e2bc5335da87524f4cc10d90b5f95beeda833c5cbd33578d52'
SOURCE = ['src/OpenCvSharp/Dnn/DnnClassificationModel.cs', 'src/OpenCvSharp/Dnn/DnnClassificationTypes.cs',
 'tests/OpenCvSharp.Tests/Dnn/DnnClassificationModelTests.cs', 'tests/OpenCvSharp.Tests/OpenCvSharp.Tests.csproj',
 'tests/OpenCvSharp.Tests/Dnn/Fixtures/classification-flatten.README.md',
 'tests/OpenCvSharp.Tests/Dnn/Fixtures/classification-flatten.onnx.base64',
 'tests/OpenCvSharp.Tests/Dnn/Fixtures/generate-classification-flatten.py']
BASELINES = ['compatibility/managed-public-api.txt', 'compatibility/managed-public-api-summary.json']
PRODUCT = SOURCE + BASELINES + ['compatibility/api-gap-inventory.json']
SCOPES = ['Directory.Build.props', 'src/OpenCvSharp', 'tests/OpenCvSharp.Tests', *BASELINES, 'compatibility/api-gap-inventory.json']
TOOLS = ['scripts/AsyncLinux51History.py', 'scripts/AsyncLinux51Evidence.py', 'scripts/AsyncPublic51History.py', 'scripts/AsyncPublic51Evidence.py',
 'scripts/AsyncQueue51History.py', 'scripts/AsyncVideo51History.py', 'scripts/TiffIcc51History.py',
 'scripts/ManagedPreflight51History.py', 'scripts/AvifIcc51History.Common.ps1', 'scripts/Test-LocalPackageSbom51Evidence.ps1']
CONSUMER = ['scripts/fixtures/dnn-classification51-consumer/Consumer.csproj',
 'scripts/fixtures/dnn-classification51-consumer/Program.cs', 'scripts/Measure-DnnClassification51Consumers.py']
OWN = ['scripts/DnnClassification51History.py', 'scripts/DnnClassification51Evidence.py',
 'scripts/Test-DnnClassification51Evidence.ps1', TABLE, PREFIX + '-evidence.schema.json',
 'docs/articles/dnn-classification-preview.md', 'docs/articles/dnn-model-wrapper-adr.md',
 'compatibility/opencv-5.1.0/dnn-managed-classification-preview.json', *CONSUMER, *TOOLS]
REFERENCES = ['packaging/video/async-public-5.1.0-evidence.json', 'packaging/video/async-linux-5.1.0-evidence.json']
LIMITS = dict.fromkeys(['stableApiPromoted', 'nativeRebuilt', 'upstreamModelHandleBound', 'detectionImplemented',
 'segmentationImplemented', 'gpuNpuValidated', 'quantizationValidated', 'arbitraryModelAccuracyProven',
 'allRidsValidated', 'allTfmsNativeExecuted', 'producerIsolationClaimed', 'completeCurrentInvariantSuiteClaimed',
 'finalSbomApproved', 'publicationAllowed'], False)

# Earlier bridges compare their cumulative exact changed-source paths. PRODUCT
# and the original receipt continue to describe only the measured classifier.
from DnnSegmentation51History import FRESH as segmentation_source
SOURCE = SOURCE + segmentation_source

def require(ok, message):
    if not ok: raise ValueError(message)
def canonical(raw): return (raw.decode('utf-8-sig').replace('\r\n', '\n').replace('\r', '\n').rstrip() + '\n').encode()
def sha(raw): return hashlib.sha256(raw).hexdigest()
def row(path, raw): return dict(path=path, bytes=len(raw), sha256=sha(raw))
def git(repo, *args): return subprocess.check_output(['git', '-C', str(repo), *args])
def snapshot(files):
    rows = [row(n, canonical(b)) for n, b in sorted(files.items())]
    return dict(paths=SCOPES, fileCount=len(rows), sha256=sha(''.join(r['path']+'|'+str(r['bytes'])+'|'+r['sha256']+'\n' for r in rows).encode()))
def current_sources(repo, segmentation=None):
    from DnnSegmentation51History import transition as checked, previous as prior_segmentation
    if segmentation is None: segmentation = checked(repo)
    names = git(repo, 'ls-files', '--cached', '--others', '--exclude-standard', '--', *SCOPES).decode().splitlines()
    require(len(names) == len(set(names)), 'Unique classifier source paths required')
    values = {n: prior_segmentation(repo, n, (Path(repo)/n).read_bytes(), segmentation) for n in names}
    return {n: b for n, b in values.items() if b is not None}
@lru_cache(maxsize=8)
def archived_sources(repo, revision):
    with zipfile.ZipFile(io.BytesIO(git(repo, 'archive', '--format=zip', revision, '--', *SCOPES))) as z:
        return {n: z.read(n) for n in z.namelist() if not n.endswith('/')}

@lru_cache(maxsize=8)
def archived_inputs(repo, revision):
    names=git(repo, 'ls-tree', '-r', '--name-only', revision, '--', *PRODUCT, *TOOLS, *REFERENCES).decode().splitlines()
    with zipfile.ZipFile(io.BytesIO(git(repo, 'archive', '--format=zip', revision, '--', *names))) as z:
        return {n: z.read(n) for n in z.namelist() if not n.endswith('/')}

class EvolutionRows(dict):
    segmentation = None

def transition(repo, record=None, files=None):
    from DnnSegmentation51History import transition as checked, previous as prior_segmentation
    segmentation = checked(repo)
    repo = Path(repo)
    raw = (repo/TABLE).read_bytes()
    require(sha(canonical(raw)) == TABLE_SHA256, 'Reviewed classifier evolution table changed')
    table = json.loads(raw)
    require(table['baselineCommit'] == BASE and table['implementationCommit'] == IMPLEMENTATION and
            table['nativeRebuilt'] is False, 'Classifier implementation/native boundary differs')
    require([e['path'] for e in table['productInputs']] == PRODUCT and [e['path'] for e in table['verifierInputs']] == TOOLS,
            'Exact classifier product and verifier scope required')
    prior = archived_sources(repo, BASE)
    old_inputs = archived_inputs(repo, BASE)
    implementation_inputs = archived_inputs(repo, IMPLEMENTATION)
    for entry in table['productInputs'] + table['verifierInputs']:
        name = entry['path']
        old = b'' if entry['added'] else canonical(old_inputs[name])
        require((name not in prior if name in PRODUCT else False) == entry['added'] and
                sha(old) == entry['baselineCanonicalSha256'] and
                sha(canonical(prior_segmentation(repo, name, (repo/name).read_bytes(), segmentation))) == entry['currentCanonicalSha256'], 'Unreviewed classifier input: '+name)
        if name in PRODUCT:
            require(canonical(prior_segmentation(repo, name, (repo/name).read_bytes(), segmentation)) == canonical(implementation_inputs[name]),
                    'Classifier product source differs from measured implementation: '+name)
    scopes = ['Directory.Build.props', 'src', 'tests/OpenCvSharp.Tests', *BASELINES, 'compatibility/api-gap-inventory.json']
    changes = git(repo, 'diff', '--name-only', BASE, '--', *scopes).decode().splitlines()
    additions = git(repo, 'ls-files', '--others', '--exclude-standard', '--', *scopes).decode().splitlines()
    require(sorted(set(changes+additions)) == sorted(set(PRODUCT + segmentation_source)), 'Unreviewed managed/native/API/test change after classifier baseline')
    for name in REFERENCES:
        require(canonical((repo/name).read_bytes()) == canonical(old_inputs[name]), 'Original async receipt changed')
    if record is None: record = json.loads((repo/(PREFIX+'-evidence.json')).read_bytes())
    require(record['baselineCommit'] == BASE and record['implementationCommit'] == IMPLEMENTATION and record['limits'] == LIMITS,
            'Classifier measured source or scope missing')
    require(record['managedSourceSet'] == snapshot(current_sources(repo, segmentation)) == snapshot(archived_sources(repo, IMPLEMENTATION)),
            'Current complete classifier source differs from measured implementation')
    require(record['generatorInputs'] == [row(n, canonical(prior_segmentation(repo, n, (repo/n).read_bytes(), segmentation))) for n in OWN], 'Classifier review inputs changed')
    if files is None:
        archive = (repo/record['archive']['path']).read_bytes()
        require(row(record['archive']['path'], archive) == record['archive'], 'Classifier proof archive changed')
        from DnnClassification51Evidence import unpack
        files = unpack(archive)
    from DnnClassification51Evidence import validate_measurement
    validate_measurement(record, files, repo, segmentation)
    result = EvolutionRows({e['path']: e for e in table['productInputs'] + table['verifierInputs']})
    result.segmentation = segmentation
    return result

def previous(repo, path, raw, rows=None):
    rows = transition(repo) if rows is None else rows
    from DnnSegmentation51History import previous as prior_segmentation
    raw = prior_segmentation(repo, path, raw, rows.segmentation)
    if raw is None: return None
    if path not in rows: return raw
    entry = rows[path]
    require(sha(canonical(raw)) == entry['currentCanonicalSha256'], 'Classifier projection input differs: '+path)
    return None if entry['added'] else archived_inputs(repo, BASE)[path]

def source_paths(repo):
    transition(repo)
    return SOURCE

if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, required=True)
    args = parser.parse_args()
    transition(args.repository_root)
    print('CLASSIFICATION_HISTORY_OK exact_product_paths='+str(len(PRODUCT)))
