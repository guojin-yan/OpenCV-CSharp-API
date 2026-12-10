"""Validate the exact TIFF addition before reading an immutable predecessor."""
import hashlib
import io
import json
from pathlib import Path
import subprocess
import zipfile
from functools import lru_cache

BASE = '8011147df58bee0e9d44fd04ed0bc4827ecce5a4'
IMPLEMENTATION = '4a06b22954eeb5ebbf74b2d8d932be03d63f6cda'
PREFIX = 'packaging/codec/tiff-icc-5.1.0'
TABLE = PREFIX+'-evolution.json'
TABLE_SHA256 = '47e1c82474d5849b52b5bcc54837a01f7bcdca59cc0f9b869c738ff1813d504a'
SCOPES = ['Directory.Build.props','src/OpenCvSharp','tests/OpenCvSharp.Tests']
MANAGED = ['src/OpenCvSharp/ImgCodecs/Cv2.Preflight.cs',
           'src/OpenCvSharp/ImgCodecs/Cv2.Preflight.Tiff.cs',
           'src/OpenCvSharp/ImgCodecs/Cv2.Preflight.Tiff.Directory.cs',
           'tests/OpenCvSharp.Tests/ImgCodecs/TiffIccPreflightTests.cs']
TOOLS = ['scripts/ManagedPreflight51History.py','scripts/Jp2Icc51Evidence.py',
         'scripts/AvifIcc51History.Common.ps1','scripts/Test-LocalPackageSbom51Evidence.ps1']
OWN = ['scripts/TiffIcc51History.py','scripts/TiffIcc51Evidence.py','scripts/Test-TiffIcc51Evidence.ps1',
       'scripts/fixtures/tiff-icc51-consumer/Consumer.csproj','scripts/fixtures/tiff-icc51-consumer/Program.cs',
       TABLE,PREFIX+'-evidence.schema.json']+TOOLS
LIMITS = dict.fromkeys(['nativeRebuilt','historicalPackagesRebuilt','completeMetadataValidated','iccContentsValidated',
                       'nativeAllocationBoundProven','allColourConversionValidated','unexpandedDirectoryTreesValidated',
                       'completeCurrentInvariantSuiteClaimed','finalSbomApproved','publicationAllowed'],False)

def require(ok,message):
    if not ok:raise ValueError(message)
def canonical(raw):
    return (raw.decode('utf-8-sig').replace('\r\n','\n').replace('\r','\n').rstrip()+'\n').encode()
def sha(raw):return hashlib.sha256(raw).hexdigest()
def row(path,raw):return dict(path=path,bytes=len(raw),sha256=sha(raw))
def git(repo,*args):return subprocess.check_output(['git','-C',str(repo),*args])
def snapshot(files):
    rows=[row(n,canonical(b)) for n,b in sorted(files.items())]
    return dict(paths=SCOPES,fileCount=len(rows),sha256=sha(''.join(r['path']+'|'+str(r['bytes'])+'|'+r['sha256']+'\n' for r in rows).encode()))
class EvolutionRows(dict):
    async_video = None

def async_transition(repo):
    if not (Path(repo)/'packaging/video/async-file-5.1.0-evolution.json').is_file():return None
    from AsyncVideo51History import transition as checked
    return checked(repo)

def prior_async(repo,path,raw,rows):
    if rows is None:return raw
    from AsyncVideo51History import previous as prior
    return prior(repo,path,raw,rows)

def current_sources(repo,async_rows=None):
    if async_rows is None:async_rows=async_transition(repo)
    names=git(repo,'ls-files','--cached','--others','--exclude-standard','--',*SCOPES).decode().splitlines()
    require(len(names)==len(set(names)),'Unique current managed inputs required')
    values={n:prior_async(repo,n,(Path(repo)/n).read_bytes(),async_rows) for n in names}
    return {n:b for n,b in values.items() if b is not None}
@lru_cache(maxsize=4)
def archived_snapshot(repo,commit):
    with zipfile.ZipFile(io.BytesIO(git(repo,'archive','--format=zip',commit,'--',*SCOPES))) as archive:
        return snapshot({n:archive.read(n) for n in archive.namelist() if not n.endswith('/')})

def transition(repo,record=None):
    repo=Path(repo)
    async_rows=async_transition(repo)
    raw=(repo/TABLE).read_bytes()
    require(sha(canonical(raw))==TABLE_SHA256,'Reviewed TIFF evolution table changed')
    table=json.loads(raw)
    require(table['baselineCommit']==BASE and table['implementationCommit']==IMPLEMENTATION and
            table['historicalPackagesRebuilt'] is False and table['nativeSourceChanged'] is False,
            'TIFF evolution identity or native boundary differs')
    require([r['path'] for r in table['managedInputs']]==MANAGED and
            [r['path'] for r in table['verifierInputs']]==TOOLS,'Exact TIFF managed/verifier scope required')
    rows=table['managedInputs']+table['verifierInputs']
    for entry in rows:
        old=b'' if entry['added'] else canonical(git(repo,'show',BASE+':'+entry['path']))
        now=canonical(prior_async(repo,entry['path'],(repo/entry['path']).read_bytes(),async_rows))
        require(entry['added']==(entry['path']==MANAGED[-1]) and sha(old)==entry['baselineCanonicalSha256'] and
                sha(now)==entry['currentCanonicalSha256'],'Unreviewed TIFF input: '+entry['path'])
    scopes=['Directory.Build.props','src','tests/OpenCvSharp.Tests']
    changed=git(repo,'diff','--name-only',BASE,'--',*scopes).decode().splitlines()
    added=git(repo,'ls-files','--others','--exclude-standard','--',*scopes).decode().splitlines()
    expected=set(MANAGED)
    from DnnClassification51History import SOURCE as classification_source
    expected.update(classification_source)
    if async_rows is not None:
        from AsyncVideo51History import MANAGED as async_managed
        expected.update(async_managed)
        if getattr(getattr(async_rows,'queue_fix',None),'public_preview',None) is not None:
            from AsyncPublic51History import MANAGED as public_managed
            expected.update(public_managed)
    require(sorted(set(changed+added))==sorted(expected),'Unreviewed managed/native/test addition after TIFF baseline')
    if record is None:record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes())
    require(record['status']=='verified-tiff-stored-icc-managed-admission' and
            record['implementationCommit']==IMPLEMENTATION and record['baselineCommit']==BASE and
            record['limits']==LIMITS,'Current TIFF measurement or scope is missing')
    require(record['managedSourceSet']==snapshot(current_sources(repo,async_rows))==archived_snapshot(str(repo),IMPLEMENTATION),
            'Current managed source differs from measured TIFF implementation')
    require(record['generatorInputs']==[row(n,canonical(prior_async(repo,n,(repo/n).read_bytes(),async_rows))) for n in OWN],
            'Current TIFF review tools differ from measured inputs')
    result=EvolutionRows({entry['path']:entry for entry in rows});result.async_video=async_rows
    return result

def previous(repo,path,raw,rows=None):
    rows=transition(repo) if rows is None else rows
    raw=prior_async(repo,path,raw,getattr(rows,'async_video',None))
    if raw is None:return None
    if path not in rows:return raw
    entry=rows[path]
    require(sha(canonical(raw))==entry['currentCanonicalSha256'],'Current TIFF projection input changed: '+path)
    return None if entry['added'] else git(repo,'show',BASE+':'+path)
