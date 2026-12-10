"""Bind Linux native preview execution before projecting the original Windows-only review."""
from functools import lru_cache
import hashlib,io,json,subprocess,zipfile
from pathlib import Path

BASE='cb2f5f762834a23aadde692f955c67ca00e36965'
IMPLEMENTATION='f8712d1ea6fd595f6717746e2380c02ebdeef2cc'
MANAGED_IMPLEMENTATION='ac50599e324219c81c37ba55c036ed93369eb74d'
PREFIX='packaging/video/async-linux-5.1.0'
TABLE=PREFIX+'-evolution.json'
TABLE_SHA256='0e57e449d149ac47c8a2da9537a634e84adf447a47552c860515164a6864ce34'
SCOPES=['Directory.Build.props','src/OpenCvSharp','tests/OpenCvSharp.Tests',
        'compatibility/managed-public-api.txt','compatibility/managed-public-api-summary.json']
CONSUMER=['scripts/fixtures/async-linux51-consumer/Consumer.csproj',
          'scripts/fixtures/async-linux51-consumer/Program.cs','scripts/Measure-AsyncLinux51Consumers.py']
TOOLS=['scripts/AsyncPublic51History.py','scripts/AsyncPublic51Evidence.py','docs/articles/async-file-video-preview.md']
OWN=['scripts/AsyncLinux51History.py','scripts/AsyncLinux51Evidence.py','scripts/Test-AsyncLinux51Evidence.ps1',
     *CONSUMER,TABLE,PREFIX+'-evidence.schema.json',PREFIX+'-contract.json',PREFIX+'-contract.schema.json',
     'docs/articles/async-file-linux-preview.md',*TOOLS]
PUBLIC_REFERENCE='packaging/video/async-public-5.1.0-evidence.json'
NATIVE_REFERENCE='packaging/release/opencv-5.1.0-libpng-default-runtime-evidence.json'
LIMITS=dict.fromkeys(['stableApiPromoted','managedPackageRebuilt','nativeRebuilt','nativeReadInterruptibilityProven',
 'cameraNetworkValidated','generalFalseReadMeansEof','allModernLinuxFrameworksNativeValidated','headlessNativeValidated',
 'distributionMatrixValidated','allRidsValidated','producerIsolationClaimed','nativeAllocationBoundProven',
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
def current_sources(repo,classification=None):
    from DnnClassification51History import transition as checked, previous as prior
    if classification is None:classification=checked(repo)
    names=git(repo,'ls-files','--cached','--others','--exclude-standard','--',*SCOPES).decode().splitlines()
    require(len(names)==len(set(names)),'Unique Linux preview source inputs required')
    values={n:prior(repo,n,(Path(repo)/n).read_bytes(),classification) for n in names}
    return {n:b for n,b in values.items() if b is not None}
class EvolutionRows(dict):
    classification = None
@lru_cache(maxsize=4)
def archived_snapshot(repo,commit):
    with zipfile.ZipFile(io.BytesIO(git(repo,'archive','--format=zip',commit,'--',*SCOPES))) as z:
        return snapshot({n:z.read(n) for n in z.namelist() if not n.endswith('/')})

def transition(repo,record=None):
    repo=Path(repo);raw=(repo/TABLE).read_bytes()
    from DnnClassification51History import transition as checked, previous as prior, SOURCE as classification_source, BASELINES as classification_api
    classification=checked(repo)
    require(sha(canonical(raw))==TABLE_SHA256,'Reviewed Linux preview evolution table changed')
    table=json.loads(raw)
    require(table['baselineCommit']==BASE and table['implementationCommit']==IMPLEMENTATION and
            table['managedImplementationCommit']==MANAGED_IMPLEMENTATION and table['nativeSourceChanged'] is False and
            table['managedPackageRebuilt'] is False and table['nativeRebuilt'] is False,'Linux preview source/native boundary differs')
    require([e['path'] for e in table['consumerInputs']]==CONSUMER and [e['path'] for e in table['verifierInputs']]==TOOLS,
            'Exact Linux consumer/review scope required')
    for entry in table['consumerInputs']+table['verifierInputs']:
        added=entry['path'] in CONSUMER
        old=b'' if added else canonical(git(repo,'show',BASE+':'+entry['path']))
        require(entry['added'] is added and sha(old)==entry['baselineCanonicalSha256'] and
                sha(canonical(prior(repo,entry['path'],(repo/entry['path']).read_bytes(),classification)))==entry['currentCanonicalSha256'],
                'Unreviewed Linux preview input: '+entry['path'])
        if added:require(canonical((repo/entry['path']).read_bytes())==canonical(git(repo,'show',IMPLEMENTATION+':'+entry['path'])),
                         'Current consumer differs from its executed implementation')
    for reference in [PUBLIC_REFERENCE,NATIVE_REFERENCE]:
        require(canonical((repo/reference).read_bytes())==canonical(git(repo,'show',BASE+':'+reference)),
                'Original public/native receipt must retain its original identity')
    scopes=['Directory.Build.props','src','tests/OpenCvSharp.Tests',*SCOPES[-2:]]
    changes=git(repo,'diff','--name-only',BASE,'--',*scopes).decode().splitlines()
    additions=git(repo,'ls-files','--others','--exclude-standard','--',*scopes).decode().splitlines()
    require(sorted(set(changes+additions))==sorted(classification_source+classification_api),
            'Unreviewed managed/native/API/test change after Linux preview baseline')
    if record is None:record=json.loads((repo/(PREFIX+'-evidence.json')).read_bytes())
    require(record['status']=='verified-linux-x64-public-cv-mjpeg-preview' and record['baselineCommit']==BASE and
            record['implementationCommit']==IMPLEMENTATION and record['managedImplementationCommit']==MANAGED_IMPLEMENTATION and
            record['limits']==LIMITS,'Linux preview measurement or scope missing')
    original=json.loads((repo/PUBLIC_REFERENCE).read_bytes())
    require(record['managedSourceSet']==snapshot(current_sources(repo,classification))==archived_snapshot(str(repo),MANAGED_IMPLEMENTATION)==original['managedSourceSet'],
            'Linux preview must execute the unchanged measured managed implementation')
    require(record['generatorInputs']==[row(n,canonical(prior(repo,n,(repo/n).read_bytes(),classification))) for n in OWN], 'Current Linux preview review inputs differ')
    result=EvolutionRows({e['path']:e for e in table['verifierInputs']});result.classification=classification;return result

def previous(repo,path,raw,rows=None):
    rows=transition(repo) if rows is None else rows
    from DnnClassification51History import previous as prior
    raw=prior(repo,path,raw,getattr(rows,'classification',None))
    if raw is None:return None
    if path not in rows:return raw
    require(sha(canonical(raw))==rows[path]['currentCanonicalSha256'],'Linux review projection input differs: '+path)
    return git(repo,'show',BASE+':'+path)
