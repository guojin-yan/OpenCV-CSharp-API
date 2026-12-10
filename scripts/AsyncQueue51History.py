"""Require the measured queue-race fix before projecting the prior async source."""
from functools import lru_cache
import hashlib
import io
import json
from pathlib import Path
import subprocess
import zipfile

BASE='fdf7ed2a1b0d6ee674d29bdea1e81dc08ff09e8d'
IMPLEMENTATION='5d3acac9685955d6e4f06e78c4e9204651b99f65'
PREFIX='packaging/video/async-queue-5.1.0'
TABLE=PREFIX+'-evolution.json'
TABLE_SHA256='23750a09f0344e702fa857db6c79b5617034a78e6b55ab39e2c9f251e7fe7585'
SCOPES=['Directory.Build.props','src/OpenCvSharp','tests/OpenCvSharp.Tests']
MANAGED=['src/OpenCvSharp/VideoIO/AsyncVideoPrototype.cs','tests/OpenCvSharp.Tests/VideoIO/AsyncVideoPrototypeTests.cs']
TOOLS=['scripts/AsyncVideo51History.py','scripts/AsyncVideo51Evidence.py']
OWN=['scripts/AsyncQueue51History.py','scripts/AsyncQueue51Evidence.py','scripts/Test-AsyncQueue51Evidence.ps1',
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
    public_preview = None
def public_transition(repo):
    if not (Path(repo)/'packaging/video/async-public-5.1.0-evolution.json').is_file():return None
    from AsyncPublic51History import transition as checked
    return checked(repo)
def prior_public(repo,path,raw,rows):
    if rows is None:return raw
    from AsyncPublic51History import previous as prior
    return prior(repo,path,raw,rows)
def current_sources(repo,public_rows=None):
    if public_rows is None:public_rows=public_transition(repo)
    names=git(repo,'ls-files','--cached','--others','--exclude-standard','--',*SCOPES).decode().splitlines()
    require(len(names)==len(set(names)),'Unique queue managed inputs required')
    values={n:prior_public(repo,n,(Path(repo)/n).read_bytes(),public_rows) for n in names}
    return {n:b for n,b in values.items() if b is not None}
@lru_cache(maxsize=4)
def archived_snapshot(repo,commit):
    with zipfile.ZipFile(io.BytesIO(git(repo,'archive','--format=zip',commit,'--',*SCOPES))) as z:
        return snapshot({n:z.read(n) for n in z.namelist() if not n.endswith('/')})
def transition(repo,record=None):
    repo=Path(repo);raw=(repo/TABLE).read_bytes()
    public_rows=public_transition(repo)
    require(sha(canonical(raw))==TABLE_SHA256,'Reviewed queue evolution table changed')
    table=json.loads(raw)
    require(table['baselineCommit']==BASE and table['implementationCommit']==IMPLEMENTATION and
      table['nativeSourceChanged'] is False and table['historicalPackagesRebuilt'] is False,'Queue fix source/native boundary differs')
    require([e['path'] for e in table['managedInputs']]==MANAGED and [e['path'] for e in table['verifierInputs']]==TOOLS,
      'Exact queue fix managed/verifier scope required')
    rows=table['managedInputs']+table['verifierInputs']
    for entry in rows:
        require(entry['added'] is False and
          sha(canonical(git(repo,'show',BASE+':'+entry['path'])))==entry['baselineCanonicalSha256'] and
          sha(canonical(prior_public(repo,entry['path'],(repo/entry['path']).read_bytes(),public_rows)))==entry['currentCanonicalSha256'],
          'Unreviewed queue fix input: '+entry['path'])
    scopes=['Directory.Build.props','src','tests/OpenCvSharp.Tests']
    changed=git(repo,'diff','--name-only',BASE,'--',*scopes).decode().splitlines()
    added=git(repo,'ls-files','--others','--exclude-standard','--',*scopes).decode().splitlines()
    expected=set(MANAGED)
    from DnnClassification51History import SOURCE as classification_source
    expected.update(classification_source)
    if public_rows is not None:
        from AsyncPublic51History import MANAGED as public_managed
        expected.update(public_managed)
    require(sorted(set(changed+added))==sorted(expected),'Unreviewed managed/native/test change after queue baseline')
    if record is None:record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes())
    require(record['status']=='verified-internal-async-drop-claim-serialization' and
      record['baselineCommit']==BASE and record['implementationCommit']==IMPLEMENTATION and record['limits']==LIMITS,
      'Current queue fix measurement or scope is missing')
    require(record['managedSourceSet']==snapshot(current_sources(repo,public_rows))==archived_snapshot(str(repo),IMPLEMENTATION),
      'Current managed source differs from measured queue implementation')
    require(record['generatorInputs']==[row(n,canonical(prior_public(repo,n,(repo/n).read_bytes(),public_rows))) for n in OWN],
      'Current queue review tools differ from measured inputs')
    result=EvolutionRows({e['path']:e for e in rows});result.public_preview=public_rows;return result
def previous(repo,path,raw,rows=None):
    rows=transition(repo) if rows is None else rows
    raw=prior_public(repo,path,raw,getattr(rows,'public_preview',None))
    if raw is None:return None
    if path not in rows:return raw
    require(sha(canonical(raw))==rows[path]['currentCanonicalSha256'],'Queue projection input changed: '+path)
    return git(repo,'show',BASE+':'+path)
