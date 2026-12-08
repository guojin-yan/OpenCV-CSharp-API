"""Run the complete declared suite once and retain raw output and ordered timings."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
import subprocess
import time


def utc():
    return datetime.now(timezone.utc).isoformat()


def save(path, data):
    pending = path.with_suffix('.pending')
    pending.write_text(json.dumps(data, indent=2) + '\n', encoding='utf-8')
    pending.replace(path)


def git(repo, *args):
    return subprocess.check_output(['git', '-C', str(repo), *args], text=True).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument('--output-directory', type=Path, required=True)
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    out = args.output_directory.resolve()
    out.mkdir(parents=True, exist_ok=False)
    if git(repo, 'status', '--porcelain'):
        raise ValueError('Use a clean committed source tree for complete-suite evidence.')
    script = repo / 'scripts/Test-ProjectInvariants.ps1'
    declared = re.findall(r'^\s+Name = "([^"\r\n]+)"\s*$', script.read_text(encoding='utf-8-sig'), re.M)
    if not declared or len(declared) != len(set(declared)):
        raise ValueError('Guard names must be a nonempty unique ordered inventory.')
    canonical = repo / 'packaging/release/local-release-candidate-closeout.json'
    before = canonical.read_bytes()
    closeout = json.loads(before)
    source = dict(sourceCommit=git(repo, 'rev-parse', 'HEAD'), sourceTree=git(repo, 'rev-parse', 'HEAD^{tree}'),
                  platform=__import__('sys').platform, orderedGuards=declared,
                  sourceSet=closeout['SourceSet'], canonicalSha256=hashlib.sha256(before).hexdigest())
    save(out / 'source.json', source)
    executed = out / 'executed'
    executed.mkdir()
    for name in ['Test-ProjectInvariants.ps1', 'RepositoryScan.Common.ps1', 'Test-RepositoryScanScope.ps1',
                 'Test-VersionNeutralNaming.ps1', 'Test-ConsumerFacingNaming.ps1', 'Test-PackageMetadataNeutrality.ps1',
                 'AvifIcc51History.Common.ps1', 'Test-AvifIcc51HistoricalPackageScope.ps1',
                 'Test-GenericLinuxArm64Hosted51Evidence.ps1', 'Test-GenericLinuxHosted51Evidence.ps1',
                 'Test-LocalPackageSbom51Evidence.ps1', 'Test-Default51PatchFlowEvidence.ps1', 'Invoke-ProjectInvariantEvidence.py']:
        (executed / name).write_bytes((repo / 'scripts' / name).read_bytes())
    (executed / 'local-release-candidate-closeout.json').write_bytes(before)
    started = utc()
    clock = time.monotonic()
    rows = []
    current = None
    print(f'INVARIANT_EVIDENCE_STARTED source={source["sourceCommit"]} guards={len(declared)} output={out}', flush=True)
    command = ['pwsh', '-NoProfile', '-File', str(script), '-RepositoryRoot', str(repo)]
    with (out / 'invariants.log').open('wb') as log:
        process = subprocess.Popen(command, cwd=repo, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        for raw in process.stdout:
            log.write(raw)
            log.flush()
            line = raw.decode('utf-8-sig', errors='replace').rstrip('\r\n')
            if line.startswith('==> '):
                name = line[4:]
                if current is not None or len(rows) >= len(declared) or name != declared[len(rows)]:
                    process.terminate()
                    raise ValueError('Unexpected or overlapping guard start: ' + name)
                current = dict(name=name, startedAt=utc(), startedSeconds=time.monotonic() - clock)
                save(out / 'progress.json', dict(processId=process.pid, completed=rows, current=current))
                print(f'{len(rows) + 1}/{len(declared)} START {name}', flush=True)
            elif line.startswith('<== ') and line.endswith(' passed'):
                if current is None or line[4:-7] != current['name']:
                    process.terminate()
                    raise ValueError('A pass has no matching ordered guard start.')
                current.update(endedAt=utc(), seconds=round(time.monotonic() - clock - current['startedSeconds'], 3), exitCode=0)
                rows.append(current)
                current = None
                save(out / 'progress.json', dict(processId=process.pid, completed=rows, current=None))
                print(f'{len(rows)}/{len(declared)} PASS {rows[-1]["name"]} seconds={rows[-1]["seconds"]}', flush=True)
        code = process.wait()
    raw = (out / 'invariants.log').read_bytes()
    complete = (code == 0 and current is None and [r['name'] for r in rows] == declared and
                f'Project invariant guard suite passed. Guards run: {len(declared)}.' in raw.decode('utf-8-sig', errors='replace') and
                not git(repo, 'status', '--porcelain') and canonical.read_bytes() == before and
                git(repo, 'rev-parse', 'HEAD') == source['sourceCommit'])
    result = dict(**source, startedAt=started, endedAt=utc(), elapsedSeconds=round(time.monotonic() - clock, 3),
                  exitCode=code, guards=len(rows), completeOrderedSuite=complete, singleUninterruptedInvocation=True,
                  checks=rows, unfinishedGuard=current, rawLog=dict(path='invariants.log', bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest()))
    save(out / 'execution.json', result)
    if not complete:
        print(raw.decode('utf-8-sig', errors='replace')[-7000:], flush=True)
        raise SystemExit(code or 1)
    save(out / 'complete.json', {key: result[key] for key in ['sourceCommit', 'sourceTree', 'platform', 'guards',
         'completeOrderedSuite', 'singleUninterruptedInvocation', 'elapsedSeconds', 'startedAt', 'endedAt', 'rawLog']})
    print(f'INVARIANT_EVIDENCE_COMPLETE guards={len(rows)} source={source["sourceCommit"]}', flush=True)


if __name__ == '__main__':
    main()
