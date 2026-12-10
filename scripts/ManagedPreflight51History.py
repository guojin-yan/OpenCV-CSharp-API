"""Project only the exact reviewed JP2 managed transition to immutable measurements."""
import hashlib
import io
import json
from pathlib import Path
import subprocess
import zipfile

BASE = '8a0aafe2cd961858434addc64ed603f34ae1f59c'
MANAGED = ['src/OpenCvSharp/ImgCodecs/Cv2.Preflight.Jp2.cs',
           'src/OpenCvSharp/ImgCodecs/Cv2.Preflight.Jpeg2000.cs',
           'src/OpenCvSharp/ImgCodecs/Cv2.Preflight.cs',
           'tests/OpenCvSharp.Tests/ImgCodecs/Jp2IccPreflightTests.cs']
TOOLS = ['scripts/Test-AvifIcc51Evidence.py', 'scripts/TypedMatLifetime51Evidence.py',
         'scripts/AvifIcc51History.Common.ps1', 'scripts/Test-LocalPackageSbom51Evidence.ps1',
         'scripts/Test-ProjectInvariant173Evidence.py','scripts/LibPng51RuntimeEvidence.py']
TABLE = 'packaging/codec/jp2-icc-5.1.0-evolution.json'
TABLE_SHA256 = '36ed9ad27a0c9632bc50a17704794d24eda748c07aee67f79b905d3a3ce332c1'


def canonical(raw):return (raw.decode('utf-8-sig').replace('\r\n','\n').replace('\r','\n').rstrip()+'\n').encode()
def sha(raw):return hashlib.sha256(raw).hexdigest()
def git(repo,*args):return subprocess.check_output(['git','-C',str(repo),*args])

class EvolutionRows(dict):
    tiff = None

def prior_tiff(repo,path,raw,rows):
    if rows is None:return raw
    from TiffIcc51History import previous
    return previous(repo,path,raw,rows)


def transition(repo):
    repo=Path(repo);raw=(repo/TABLE).read_bytes()
    tiff=None
    if (repo/'packaging/codec/tiff-icc-5.1.0-evolution.json').is_file():
        from TiffIcc51History import transition as tiff_transition
        tiff=tiff_transition(repo)
    if sha(canonical(raw))!=TABLE_SHA256:raise ValueError('Reviewed managed evolution table changed')
    table=json.loads(raw)
    if table['baselineCommit']!=BASE or table['historicalPackagesRebuilt'] or table['nativeSourceChanged']:
        raise ValueError('Managed preflight transition identity or limits differ')
    rows=table['managedInputs']+table['verifierInputs']
    if [r['path'] for r in table['managedInputs']]!=MANAGED or [r['path'] for r in table['verifierInputs']]!=TOOLS:
        raise ValueError('Exact reviewed managed/verifier scope required')
    for row in rows:
        current=canonical(prior_tiff(repo,row['path'],(repo/row['path']).read_bytes(),tiff))
        old=b'' if row['added'] else canonical(git(repo,'show',BASE+':'+row['path']))
        if row['added']!=(row['path']==MANAGED[-1]) or sha(current)!=row['currentCanonicalSha256'] or sha(old)!=row['baselineCanonicalSha256']:
            raise ValueError('Unreviewed preflight input: '+row['path'])
    changed=git(repo,'diff','--name-only',BASE,'--','Directory.Build.props','src','tests/OpenCvSharp.Tests').decode().splitlines()
    added=git(repo,'ls-files','--others','--exclude-standard','--','Directory.Build.props','src','tests/OpenCvSharp.Tests').decode().splitlines()
    expected=set(MANAGED)
    from DnnClassification51History import SOURCE as classification_source
    expected.update(classification_source)
    if tiff is not None:
        from TiffIcc51History import MANAGED as tiff_managed
        expected.update(tiff_managed)
        if getattr(tiff,'async_video',None) is not None:
            from AsyncVideo51History import MANAGED as async_managed
            expected.update(async_managed)
            if getattr(getattr(tiff.async_video,'queue_fix',None),'public_preview',None) is not None:
                from AsyncPublic51History import MANAGED as public_managed
                expected.update(public_managed)
    if sorted(set(changed+added))!=sorted(expected):raise ValueError('Unreviewed managed/native/test transition')
    result=EvolutionRows({r['path']:r for r in rows});result.tiff=tiff
    return result


def previous(repo,path,raw,rows=None):
    rows=transition(repo) if rows is None else rows
    raw=prior_tiff(repo,path,raw,getattr(rows,'tiff',None))
    if raw is None:return None
    if path not in rows:return raw
    row=rows[path]
    if sha(canonical(raw))!=row['currentCanonicalSha256']:raise ValueError('Current preflight input differs: '+path)
    if row['added']:return None
    return git(repo,'show',BASE+':'+path)


def projected_sources(repo,scopes):
    rows=transition(repo);paths=git(repo,'ls-files','--cached','--others','--exclude-standard','--',*scopes).decode().splitlines()
    result={}
    for path in sorted(set(paths)):
        raw=previous(repo,path,(Path(repo)/path).read_bytes(),rows)
        if raw is not None:result[path]=raw
    return result


def assert_historical_managed(repo,commit):
    scopes=['Directory.Build.props','src/OpenCvSharp','tests/OpenCvSharp.Tests']
    current={n:canonical(b) for n,b in projected_sources(repo,scopes).items()}
    raw=git(repo,'archive','--format=zip',commit,'--',*scopes)
    with zipfile.ZipFile(io.BytesIO(raw)) as z:old={n:canonical(z.read(n)) for n in z.namelist() if not n.endswith('/')}
    if current!=old:raise ValueError('Historical managed measurement differs from exact projected source')


def snapshot(repo,scopes):
    rows=[]
    for path,raw in sorted(projected_sources(repo,scopes).items()):
        data=raw if path.endswith('.jpg') else canonical(raw)
        rows.append(path+'|'+str(len(data))+'|'+sha(data)+'\n')
    return dict(paths=scopes,fileCount=len(rows),sha256=sha(''.join(rows).encode()))


if __name__=='__main__':
    import argparse
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--repository-root',type=Path,required=True)
    p.add_argument('--snapshot-scopes-json');p.add_argument('--historical-commit');a=p.parse_args();repo=a.repository_root.resolve()
    if a.snapshot_scopes_json:print(json.dumps(snapshot(repo,json.loads(a.snapshot_scopes_json))))
    elif a.historical_commit:assert_historical_managed(repo,a.historical_commit);print('JP2_ICC_51_HISTORICAL_SOURCE_OK')
    else:transition(repo);print('JP2_ICC_51_EXACT_HISTORY_OK managed_inputs=4 verifier_inputs=6 native_unchanged=true')
