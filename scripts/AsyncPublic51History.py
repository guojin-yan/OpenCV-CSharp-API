"""Validate the exact additive file-preview transition before historical projection."""
from functools import lru_cache
import hashlib,io,json,subprocess,zipfile
from pathlib import Path

BASE='b590bd9bed65968a7786fef69e3dd2b02170cb68'
IMPLEMENTATION='ac50599e324219c81c37ba55c036ed93369eb74d'
PREFIX='packaging/video/async-public-5.1.0'
TABLE=PREFIX+'-evolution.json'
TABLE_SHA256='656d92f06e3a1de3c97ed97c3bc664637b0a91fb2c68d9da711f6f49256588fd'
MANAGED=['src/OpenCvSharp/VideoIO/AsyncVideoPrototype.cs','src/OpenCvSharp/VideoIO/CountedVideoFileSource.cs',
 'src/OpenCvSharp/VideoIO/VideoFileFrameReader.cs','src/OpenCvSharp/VideoIO/VideoFrameReaderTypes.cs',
 'tests/OpenCvSharp.Tests/VideoIO/VideoFileFrameReaderTests.cs']
BASELINES=['compatibility/managed-public-api.txt','compatibility/managed-public-api-summary.json']
SCOPES=['Directory.Build.props','src/OpenCvSharp','tests/OpenCvSharp.Tests']+BASELINES
TOOLS=['scripts/AsyncQueue51History.py','scripts/AsyncQueue51Evidence.py','scripts/AsyncVideo51History.py',
 'scripts/TiffIcc51History.py','scripts/ManagedPreflight51History.py','scripts/AvifIcc51History.Common.ps1',
 'scripts/Test-LocalPackageSbom51Evidence.ps1']
OWN=['scripts/AsyncPublic51History.py','scripts/AsyncPublic51Evidence.py','scripts/Test-AsyncPublic51Evidence.ps1',
 'scripts/fixtures/async-public51-consumer/Consumer.csproj','scripts/fixtures/async-public51-consumer/Program.cs',
 TABLE,PREFIX+'-evidence.schema.json',PREFIX+'-contract.json',PREFIX+'-contract.schema.json',
 'docs/articles/async-file-video-preview.md']+TOOLS
LIMITS=dict.fromkeys(['stableApiPromoted','nativeRebuilt','nativeReadInterruptibilityProven','cameraNetworkValidated',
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
def current_sources(repo,linux_rows=None):
    if linux_rows is None:linux_rows=linux_transition(repo)
    names=git(repo,'ls-files','--cached','--others','--exclude-standard','--',*SCOPES).decode().splitlines()
    require(len(names)==len(set(names)),'Unique public-preview source inputs required')
    values={n:prior_linux(repo,n,(Path(repo)/n).read_bytes(),linux_rows) for n in names}
    return {n:b for n,b in values.items() if b is not None}
class EvolutionRows(dict):
    linux_preview = None

def linux_transition(repo):
    if not (Path(repo)/'packaging/video/async-linux-5.1.0-evolution.json').is_file():return None
    from AsyncLinux51History import transition as checked
    return checked(repo)

def prior_linux(repo,path,raw,rows):
    if rows is None:return raw
    from AsyncLinux51History import previous
    return previous(repo,path,raw,rows)
@lru_cache(maxsize=4)
def archived_snapshot(repo,commit):
    with zipfile.ZipFile(io.BytesIO(git(repo,'archive','--format=zip',commit,'--',*SCOPES))) as z:
        return snapshot({n:z.read(n) for n in z.namelist() if not n.endswith('/')})
def transition(repo,record=None):
    repo=Path(repo);linux_rows=linux_transition(repo)
    raw=(repo/TABLE).read_bytes();require(sha(canonical(raw))==TABLE_SHA256,'Reviewed public preview table changed')
    table=json.loads(raw)
    require(table['baselineCommit']==BASE and table['implementationCommit']==IMPLEMENTATION and
      table['nativeSourceChanged'] is False and table['historicalPackagesRebuilt'] is False,'Public preview source/native boundary differs')
    require([e['path'] for e in table['managedInputs']]==MANAGED+BASELINES and [e['path'] for e in table['verifierInputs']]==TOOLS,
      'Exact public preview managed/API/verifier scope required')
    rows=table['managedInputs']+table['verifierInputs']
    for entry in rows:
        added=entry['path'] in MANAGED[1:]
        old=b'' if added else canonical(git(repo,'show',BASE+':'+entry['path']))
        require(entry['added'] is added and sha(old)==entry['baselineCanonicalSha256'] and
          sha(canonical(prior_linux(repo,entry['path'],(repo/entry['path']).read_bytes(),linux_rows)))==entry['currentCanonicalSha256'],'Unreviewed public preview input: '+entry['path'])
    scopes=['Directory.Build.props','src','tests/OpenCvSharp.Tests']+BASELINES
    changed=git(repo,'diff','--name-only',BASE,'--',*scopes).decode().splitlines()
    added=git(repo,'ls-files','--others','--exclude-standard','--',*scopes).decode().splitlines()
    from DnnClassification51History import SOURCE as classification_source
    require(sorted(set(changed+added))==sorted(set(MANAGED+BASELINES+classification_source)),'Unreviewed managed/native/API/test change after public preview baseline')
    if record is None:record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes())
    require(record['status']=='verified-public-cv-mjpeg-file-preview' and record['baselineCommit']==BASE and
      record['implementationCommit']==IMPLEMENTATION and record['limits']==LIMITS,'Public file preview measurement or scope missing')
    require(record['managedSourceSet']==snapshot(current_sources(repo,linux_rows))==archived_snapshot(str(repo),IMPLEMENTATION),
      'Current public-preview source differs from measured implementation')
    require(record['generatorInputs']==[row(n,canonical(prior_linux(repo,n,(repo/n).read_bytes(),linux_rows))) for n in OWN],'Current public-preview tools differ')
    result=EvolutionRows({e['path']:e for e in rows});result.linux_preview=linux_rows;return result
def previous(repo,path,raw,rows=None):
    rows=transition(repo) if rows is None else rows
    raw=prior_linux(repo,path,raw,getattr(rows,'linux_preview',None))
    if raw is None:return None
    if path not in rows:return raw
    entry=rows[path];require(sha(canonical(raw))==entry['currentCanonicalSha256'],'Public preview projection input changed: '+path)
    return None if entry['added'] else git(repo,'show',BASE+':'+path)
