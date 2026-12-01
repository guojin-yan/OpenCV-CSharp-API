"""Compile and run the bounded MessageSet probe against an explicitly selected library."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess


def file_record(path):
    data = path.read_bytes()
    return {"path": str(path), "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--include", type=Path, required=True)
    parser.add_argument("--library", type=Path, required=True)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--expected", choices=("unfixed", "fixed"), required=True)
    parser.add_argument("--vs-install", type=Path)
    args = parser.parse_args()
    output = args.output.resolve()
    if output.exists():
        raise ValueError("A fresh output directory is required")
    output.mkdir(parents=True)
    include, library, compiler = args.include.resolve(), args.library.resolve(), args.compiler.resolve()
    source = Path(__file__).resolve().parents[1] / "tools/ProtobufMessageSetProbe/Program.cpp"
    executable = output / ("probe.exe" if os.name == "nt" else "probe")
    environment = None
    if args.vs_install:
        if os.name != "nt":
            raise ValueError("--vs-install is Windows-only")
        bootstrap = {k: v for k, v in os.environ.items() if k.upper() != "PATH"}
        bootstrap["PATH"] = str(Path(os.environ["SystemRoot"]) / "System32")
        batch = args.vs_install.resolve() / "Common7/Tools/VsDevCmd.bat"
        if any(c in str(batch) for c in '&|<>^%!"\r\n'):
            raise ValueError("Unsupported developer-environment path")
        # A literal cmd command is required: list2cmdline escaping is not cmd quoting.
        command = 'cmd.exe /d /s /c ""' + str(batch) + '" -no_logo -arch=x64 -host_arch=x64 >nul && set"'
        captured = subprocess.check_output(command, env=bootstrap, text=True, errors="strict", timeout=60)
        environment = dict(line.split("=", 1) for line in captured.splitlines() if "=" in line and not line.startswith("="))
    if os.name == "nt":
        command = [str(compiler), "/nologo", "/EHsc", "/MD", "/O2", "/DNDEBUG", "/std:c++17",
                   "/I" + str(include), str(source), str(library), "/Fe:" + str(executable), "/Fo:" + str(output / "probe.obj")]
        limits = None
    else:
        import resource

        def limits():
            resource.setrlimit(resource.RLIMIT_AS, (512 * 1024**2, 512 * 1024**2))
            resource.setrlimit(resource.RLIMIT_CPU, (10, 10))

        command = [str(compiler), "-std=c++17", "-O2", "-pthread", "-I", str(include), str(source), str(library), "-o", str(executable)]
    build = subprocess.run(command, cwd=output, env=environment, capture_output=True, timeout=120)
    (output / "compile.stdout.log").write_bytes(build.stdout)
    (output / "compile.stderr.log").write_bytes(build.stderr)
    if build.returncode != 0:
        raise RuntimeError("Probe compilation failed: " + (build.stdout + build.stderr).decode(errors="replace"))
    run = subprocess.run([str(executable)], cwd=output, env=environment, capture_output=True, timeout=15, preexec_fn=limits)
    (output / "probe.stdout.json").write_bytes(run.stdout)
    (output / "probe.stderr.log").write_bytes(run.stderr)
    probe = json.loads(run.stdout)
    failures = 8 if args.expected == "unfixed" else 0
    expected_exit = 2 if failures else 0
    if run.returncode != expected_exit or run.stderr or probe["fixedBehaviorFailures"] != failures:
        raise RuntimeError("Probe behavior differs from the selected review expectation")
    if len(probe["rows"]) != 18 or probe["protobufVersion"] != 3019001:
        raise RuntimeError("Probe scope/version drifted")
    headers = [file_record(p) for p in sorted(include.rglob("*")) if p.is_file() and p.suffix in (".h", ".inc")]
    record = {"schemaVersion": 1, "expected": args.expected, "platform": "windows-x64" if os.name == "nt" else "linux-x64",
              "source": file_record(source), "library": file_record(library), "compiler": file_record(compiler),
              "headers": headers, "compileCommand": command, "compileExitCode": build.returncode,
              "probeExitCode": run.returncode, "binary": file_record(executable),
              "timeoutSeconds": 15, "addressSpaceLimitBytes": 512 * 1024**2 if os.name != "nt" else None,
              "inputMaxBytes": max(r["inputBytes"] for r in probe["rows"]), "probe": probe,
              "files": [file_record(output / name) for name in ("compile.stdout.log", "compile.stderr.log", "probe.stdout.json", "probe.stderr.log")]}
    (output / "run.json").write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8", newline="\n")
    print("PROTOBUF_MESSAGESET_PROBE_RECORDED platform=" + record["platform"] + " expected=" + args.expected
          + " rows=18 fixed_behavior_failures=" + str(failures))


if __name__ == "__main__":
    main()
