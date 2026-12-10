"""Permit only the measured internal async-file addition before historic projection."""
from functools import lru_cache
import hashlib
import io
import json
from pathlib import Path
import subprocess
import zipfile

BASE='5ea1c2b40d83c0d250c27da1f5efbce13b74fc3a'
IMPLEMENTATION='af9fe3e89313feffc95401cccf1798b7a3051299'
PREFIX='packaging/video/async-file-5.1.0'
TABLE=PREFIX+'-evolution.json'
TABLE_SHA256='d8e71acfcc0da6b1b56b5d1d34a9b377957bfc305b159bf01639527b86582be7'
SCOPES=['Directory.Build.props','src/OpenCvSharp','tests/OpenCvSharp.Tests']
MANAGED=['src/OpenCvSharp/VideoIO/AsyncVideoPrototype.cs',
 'src/OpenCvSharp/VideoIO/AsyncFileVideoPrototype.cs','tests/OpenCvSharp.Tests/VideoIO/AsyncVideoPrototypeTests.cs']
TOOLS=['scripts/TiffIcc51History.py','scripts/TiffIcc51Evidence.py','scripts/ManagedPreflight51History.py',
 'scripts/AvifIcc51History.Common.ps1','scripts/Test-LocalPackageSbom51Evidence.ps1']
OWN=['scripts/AsyncVideo51History.py','scripts/AsyncVideo51Evidence.py','scripts/Test-AsyncVideo51Evidence.ps1',
 'scripts/fixtures/async-video51-consumer/Consumer.csproj','scripts/fixtures/async-video51-consumer/Program.cs',
 TABLE,PREFIX+'-evidence.schema.json']+TOOLS
LIMITS=dict.fromkeys(['publicApiPromoted','nativeRebuilt','nativeReadInterruptibilityProven','cameraNetworkValidated',
 'generalFalseReadMeansEof','legacyAsyncApiAdded','nativeAllocationBoundProven','allRidsValidated',
 'completeCurrentInvariantSuiteClaimed','finalSbomApproved','publicationAllowed'],False)
def require(ok,message):
    if not ok:raise ValueError(message)
def canonical(raw):return (raw.decode('utf-8-sig').replace('\r\n','\n').replace('\r','\n').rstrip()+'\n').encode()
def sha(raw):return hashlib.sha256(raw).hexdigest()
def row(path,raw):return dict(path=path,bytes=len(raw),sha256=sha(raw))
def git(repo,*args):return subprocess.check_output(['git','-C',str(repo),*args])
def snapshot(files):
    rows=[row(n,canonical(b)) for n,b in sorted(files.items())]
    return dict(paths=SCOPES,fileCount=len(rows),sha256=sha(''.join(r['path']+'|'+str(r['bytes'])+'|'+r['sha256']+'\n' for r in rows).encode()))
class EvolutionRows(dict):
    queue_fix = None

def queue_transition(repo):
    if not (Path(repo)/'packaging/video/async-queue-5.1.0-evolution.json').is_file():return None
    from AsyncQueue51History import transition as checked
    return checked(repo)

def prior_queue(repo,path,raw,rows):
    if rows is None:return raw
    from AsyncQueue51History import previous as prior
    return prior(repo,path,raw,rows)

def current_sources(repo,queue_rows=None):
    if queue_rows is None:queue_rows=queue_transition(repo)
    names=git(repo,'ls-files','--cached','--others','--exclude-standard','--',*SCOPES).decode().splitlines()
    require(len(names)==len(set(names)),'Unique async managed inputs required')
    values={n:prior_queue(repo,n,(Path(repo)/n).read_bytes(),queue_rows) for n in names}
    return {n:b for n,b in values.items() if b is not None}
@lru_cache(maxsize=4)
def archived_snapshot(repo,commit):
    with zipfile.ZipFile(io.BytesIO(git(repo,'archive','--format=zip',commit,'--',*SCOPES))) as z:
        return snapshot({n:z.read(n) for n in z.namelist() if not n.endswith('/')})
def transition(repo,record=None):
    repo=Path(repo);raw=(repo/TABLE).read_bytes()
    queue_rows=queue_transition(repo)
    require(sha(canonical(raw))==TABLE_SHA256,'Reviewed async evolution table changed')
    table=json.loads(raw)
    require(table['baselineCommit']==BASE and table['implementationCommit']==IMPLEMENTATION and
      table['nativeSourceChanged'] is False and table['historicalPackagesRebuilt'] is False,'Async source/native boundary differs')
    require([e['path'] for e in table['managedInputs']]==MANAGED and
      [e['path'] for e in table['verifierInputs']]==TOOLS,'Exact async managed/verifier scope required')
    rows=table['managedInputs']+table['verifierInputs']
    for entry in rows:
        added=entry['path'] in MANAGED
        old=b'' if added else canonical(git(repo,'show',BASE+':'+entry['path']))
        now=canonical(prior_queue(repo,entry['path'],(repo/entry['path']).read_bytes(),queue_rows))
        require(entry['added'] is added and sha(old)==entry['baselineCanonicalSha256'] and
          sha(now)==entry['currentCanonicalSha256'],'Unreviewed async input: '+entry['path'])
    scopes=['Directory.Build.props','src','tests/OpenCvSharp.Tests']
    changed=git(repo,'diff','--name-only',BASE,'--',*scopes).decode().splitlines()
    added=git(repo,'ls-files','--others','--exclude-standard','--',*scopes).decode().splitlines()
    expected=set(MANAGED)
    from DnnClassification51History import SOURCE as classification_source
    expected.update(classification_source)
    if getattr(queue_rows,'public_preview',None) is not None:
        from AsyncPublic51History import MANAGED as public_managed
        expected.update(public_managed)
    require(sorted(set(changed+added))==sorted(expected),'Unreviewed managed/native/test addition after async baseline')
    if record is None:record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes())
    require(record['status']=='verified-internal-async-file-ownership-prototype' and
      record['baselineCommit']==BASE and record['implementationCommit']==IMPLEMENTATION and
      record['limits']==LIMITS,'Current async prototype measurement or scope is missing')
    require(record['managedSourceSet']==snapshot(current_sources(repo,queue_rows))==archived_snapshot(str(repo),IMPLEMENTATION),
      'Current managed source differs from measured async implementation')
    require(record['generatorInputs']==[row(n,canonical(prior_queue(repo,n,(repo/n).read_bytes(),queue_rows))) for n in OWN],
      'Current async review tools differ from measured inputs')
    result=EvolutionRows({entry['path']:entry for entry in rows});result.queue_fix=queue_rows
    return result
def previous(repo,path,raw,rows=None):
    rows=transition(repo) if rows is None else rows
    raw=prior_queue(repo,path,raw,getattr(rows,'queue_fix',None))
    if raw is None:return None
    if path not in rows:return raw
    entry=rows[path]
    require(sha(canonical(raw))==entry['currentCanonicalSha256'],'Current async projection input changed: '+path)
    return None if entry['added'] else git(repo,'show',BASE+':'+path)
