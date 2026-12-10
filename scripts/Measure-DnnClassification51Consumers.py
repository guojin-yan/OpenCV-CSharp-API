"""Run isolated public-package classification consumers; all output is placed in the supplied task folder."""
import argparse, hashlib, json, os, shutil, subprocess
from pathlib import Path

def digest(path): return hashlib.sha256(path.read_bytes()).hexdigest()

def measure(repo, work):
    feed = work / 'feed'
    fixture = repo / 'tests/OpenCvSharp.Tests/Dnn/Fixtures/classification-flatten.onnx.base64'
    commit = subprocess.check_output(['git', '-C', str(repo), 'rev-parse', 'HEAD'], text=True).strip()
    rows = []
    versions = {'netcoreapp3.1': '3.1.32', 'net5.0': '5.0.17', 'net6.0': '6.0.36',
                'net7.0': '7.0.20', 'net8.0': '8.0.31', 'net9.0': '9.0.20', 'net10.0': '10.0.12'}
    for platform in ['windows', 'linux']:
        runtimes = versions if platform == 'windows' else {'net8.0': '8.0.34', 'net10.0': '10.0.12'}
        for profile in ['full', 'mini']:
            for tfm, runtime in runtimes.items():
                label = platform + '-' + profile + '-' + tfm
                source = work / 'consumer-source' / label
                source.mkdir(parents=True, exist_ok=True)
                for name in ['Consumer.csproj', 'Program.cs']:
                    shutil.copyfile(repo / 'scripts/fixtures/dnn-classification51-consumer' / name, source / name)
                (source / 'NuGet.Config').write_text(
                    '<?xml version="1.0" encoding="utf-8"?>\n<configuration><packageSources><clear/>'
                    '<add key="candidate" value="' + str(feed) + '"/></packageSources>'
                    '<fallbackPackageFolders><clear/></fallbackPackageFolders></configuration>\n', encoding='utf-8')
                output, cache = work / 'consumer-build' / label, work / 'n' / str(len(rows))
                package = 'JYPPX.OpenCV.runtime.' + ('win-x64' if platform == 'windows' else 'linux-x64.preview')
                if profile == 'mini': package += '.mini'
                version = '5.1.0' if platform == 'windows' else '5.1.0-libpng.8488544'
                env = dict(os.environ, TEMP=str(work / 'tmp'), TMP=str(work / 'tmp'),
                           NUGET_PACKAGES=str(cache), NuGetAudit='false', UseSharedCompilation='false')
                env.pop('RestoreFallbackFolders', None)
                command = ['dotnet', 'build', str(source / 'Consumer.csproj'), '-c', 'Release', '-f', tfm,
                           '--artifacts-path', str(output), '-p:TargetFrameworks=' + tfm,
                           '-p:SelfContained=false',
                           '-p:RuntimeIdentifier=' + ('win-x64' if platform == 'windows' else 'linux-x64'),
                           '-p:ClassificationRuntimePackageId=' + package, '-p:ClassificationRuntimePackageVersion=' + version,
                           '-p:RestorePackagesPath=' + str(cache), '-p:RestoreFallbackFolders=', '-p:NuGetAudit=false']
                with (work / ('consumer-build-' + label + '.log')).open('wb') as log:
                    build = subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT)
                if build.returncode: raise RuntimeError('Consumer build failed: ' + label)
                assembly = next((output / 'bin/Consumer').rglob('DnnClassificationPreviewConsumer.dll'))
                config = assembly.with_suffix('.runtimeconfig.json')
                value = json.loads(config.read_bytes())
                value['runtimeOptions']['framework']['version'] = runtime
                value['runtimeOptions']['rollForward'] = 'Disable'
                config.write_text(json.dumps(value, indent=2) + '\n', encoding='utf-8')
                run = ['dotnet', str(assembly), str(fixture), profile]
                if platform == 'linux':
                    run = ['docker', 'exec', '-w', '/evidence', 'opencv51-dnn-classification-validation',
                           'dotnet', '/evidence/' + assembly.relative_to(work).as_posix(),
                           '/main/' + fixture.relative_to(repo).as_posix(), profile]
                with (work / ('consumer-' + label + '.stdout.json')).open('wb') as out, \
                     (work / ('consumer-' + label + '.stderr.log')).open('wb') as err:
                    result = subprocess.run(run, env=env, stdout=out, stderr=err, timeout=60)
                if result.returncode: raise RuntimeError('Consumer execution failed: ' + label)
                stdout = json.loads((work / ('consumer-' + label + '.stdout.json')).read_bytes())
                assert stdout['status'] == 'passed' and stdout['runtimeVersion'] == runtime
                archives = [dict(path=p.relative_to(cache).as_posix(), bytes=p.stat().st_size, sha256=digest(p))
                            for p in sorted(cache.rglob('*.nupkg'))]
                expected = sorted([digest(feed / 'JYPPX.OpenCV.CSharp.API.5.1.0.nupkg'), digest(feed / (package + '.' + version + '.nupkg'))])
                assert len(archives) == 2 and sorted(a['sha256'] for a in archives) == expected
                rows.append(dict(platform=platform, profile=profile, framework=tfm, sourceCommit=commit,
                                 measurementToolSha256=digest(Path(__file__)),
                                 buildCommand=command, command=run, buildExitCode=build.returncode,
                                 consumerExitCode=result.returncode, outputs=stdout, cachedArchives=archives,
                                 consumerPath=assembly.relative_to(work).as_posix(),
                                 nugetAudit='disabled-for-isolated-offline-feed'))
                (work / 'package-consumers.json').write_text(json.dumps(rows, indent=2) + '\n', encoding='utf-8')
                print('CLASSIFICATION_CONSUMER_OK ' + label, flush=True)

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repository-root', type=Path, required=True)
    parser.add_argument('--work-root', type=Path, required=True)
    args = parser.parse_args()
    measure(args.repository_root.resolve(), args.work_root.resolve())
