"""Resolve only the explicitly reviewed libpng default-flow script evolution."""
import hashlib
import json
from pathlib import Path
import subprocess

REVISION = '848854416a20954645a02cc3a51d0f3ac5ed04a4'
MANIFEST = 'packaging/release/opencv-5.1.0-libpng-default-flow-evolution.json'
PATHS = ['scripts/Apply-OpenCvSourcePatches.ps1','scripts/Build-LocalFedora51Candidate.py','scripts/Build-LocalLinux51Preview.ps1',
         'scripts/HostedWindowsArm6451.ps1','scripts/HostedWindowsX6451.ps1','scripts/HostedWindowsX8651.ps1',
         'scripts/New-RuntimeInputArtifact.ps1','scripts/Test-Default51PatchFlowEvidence.ps1','scripts/Test-Default51SourcePatchFlow.ps1',
         'scripts/Test-HostedProtobuf51Evidence.py','scripts/Test-Windows51SecurityEvidence.py']
# Filled once the reviewed producer/input changes are frozen; this binds the table itself.
MANIFEST_SHA256 = '3807ecacaf8d0e6fa0de36e61d644f3283a703b615bac34fc50a2299cf0f603f'


def canonical(raw):
    return raw.decode('utf-8-sig').replace('\r\n','\n').replace('\r','\n').encode()


def projected(repo, path, current):
    repo=Path(repo)
    if path not in PATHS or not (repo/MANIFEST).is_file():
        return current
    raw=(repo/MANIFEST).read_bytes()
    if hashlib.sha256(raw).hexdigest()!=MANIFEST_SHA256:
        raise ValueError('Unreviewed libpng default-flow evolution table')
    manifest=json.loads(raw)
    if manifest['baselineCommit']!=REVISION or manifest['historicalBinariesRemediated'] or manifest['publicationAllowed']:
        raise ValueError('Historical libpng transition scope differs')
    if [x['path'] for x in manifest['changedInputs']]!=PATHS:
        raise ValueError('Historical libpng transition path scope differs')
    entry=next(x for x in manifest['changedInputs'] if x['path']==path)
    before=subprocess.check_output(['git','-C',str(repo),'show',REVISION+':'+path])
    if hashlib.sha256(canonical(current)).hexdigest()!=entry['currentCanonicalSha256'] or hashlib.sha256(canonical(before)).hexdigest()!=entry['previousCanonicalSha256']:
        raise ValueError('Unreviewed libpng default-flow current or previous script')
    return before


def matches(repo, path, executed):
    current=(Path(repo)/path).read_bytes()
    if canonical(current).rstrip()+b'\n'==canonical(executed).rstrip()+b'\n':
        return True
    return canonical(projected(repo,path,current)).rstrip()+b'\n'==canonical(executed).rstrip()+b'\n'
