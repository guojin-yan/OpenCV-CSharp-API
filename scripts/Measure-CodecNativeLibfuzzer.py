#!/usr/bin/env python3
"""Run bounded libFuzzer against the pinned OpenCV 5.1 imgcodecs build."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import time
import zipfile


OPENCV_COMMIT = "e4f78fbcf1a773fbed69e14500e8b734963eb585"
MAX_INPUT_BYTES = 1024 * 1024
MAX_IMAGE_PIXELS = 4096
MAX_DIMENSION = 64
MAX_PAGES = 4
TIMEOUT_SECONDS = 5
RSS_LIMIT_MB = 2048
SOURCE_INPUTS = (
    ".github/workflows/codec-native-libfuzzer.yml",
    "native/fuzz/CMakeLists.txt",
    "native/fuzz/ImDecodeFuzzer.cpp",
    "native/fuzz/SeedGenerator.cpp",
    "scripts/Measure-CodecNativeLibfuzzer.py",
    "scripts/Test-CodecNativeLibfuzzerEvidence.py",
    "scripts/Test-CodecNativeLibfuzzerWorkflow.ps1",
    "scripts/test_codec_native_libfuzzer.py",
    "scripts/Test-CodecNativeMutationAllEvidence.ps1",
    "packaging/codec/codec-native-libfuzzer-5.1.0-evidence.schema.json",
)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def text_sha256(path: Path) -> str:
    text = path.read_text(encoding="utf-8").replace("\r\n", "\n").replace("\r", "\n")
    return sha256(text.encode("utf-8"))


def run_text(command: list[str], cwd: Path | None = None) -> str:
    result = subprocess.run(command, cwd=cwd, check=True, capture_output=True, text=True)
    return (result.stdout + result.stderr).strip()


def parse_libfuzzer_stats(text: str) -> dict[str, int]:
    coverage_rows = re.findall(r"\bcov:\s*(\d+)\s+ft:\s*(\d+)", text)
    initial_coverage = int(coverage_rows[0][0]) if coverage_rows else 0
    final_coverage = max((int(row[0]) for row in coverage_rows), default=0)
    final_features = max((int(row[1]) for row in coverage_rows), default=0)
    units_match = re.search(r"stat::number_of_executed_units:\s*(\d+)", text)
    if units_match is None:
        units_match = re.search(r"(?i)\bDONE\s+(\d+)\s+runs?\s+in", text)
    new_units_match = re.search(r"stat::new_units_added:\s*(\d+)", text)
    total_unit_bytes = re.findall(r"\bcorp:\s*\d+/(\d+)b", text)
    return {
        "initialCoverageCounters": initial_coverage,
        "finalCoverageCounters": final_coverage,
        "finalFeatureCount": final_features,
        "executedUnits": int(units_match.group(1)) if units_match else 0,
        "newUnitsAdded": int(new_units_match.group(1)) if new_units_match else 0,
        "maximumObservedCorpusBytes": max((int(value) for value in total_unit_bytes), default=0),
    }


def classify_run(exit_code: int, timed_out: bool, log: str, artifact_count: int, stats: dict[str, int]) -> str:
    if timed_out:
        return "hang"
    if re.search(r"(?is)(out of memory|out-of-memory|std::bad_alloc|bad_alloc|allocator is out of memory)", log):
        return "oom"
    if re.search(r"(?is)(libFuzzer: timeout|ALARM: working on the last Unit|timeout after \d+ seconds)", log):
        return "hang"
    if "LeakSanitizer: detected memory leaks" in log:
        return "resource-leak"
    if re.search(r"(?im)(AddressSanitizer:|ERROR: AddressSanitizer|UndefinedBehaviorSanitizer|runtime error:)", log):
        return "sanitizer-failure"
    if exit_code != 0 or artifact_count:
        return "crash"
    if stats["finalCoverageCounters"] <= 0 or stats["finalFeatureCount"] <= 0:
        return "coverage-missing"
    if stats["executedUnits"] <= 0:
        return "no-executions"
    return "clean"


def fuzzer_environment() -> dict[str, str]:
    environment = os.environ.copy()
    environment.update(
        {
            "OPENCV_IO_MAX_IMAGE_WIDTH": str(MAX_DIMENSION),
            "OPENCV_IO_MAX_IMAGE_HEIGHT": str(MAX_DIMENSION),
            "OPENCV_IO_MAX_IMAGE_PIXELS": str(MAX_IMAGE_PIXELS),
            "OPENCV_IO_MAX_IMAGE_PARAMS": "16",
        }
    )
    return environment


def run_fuzzer(fuzzer: Path, corpus: Path, artifacts: Path, seconds: int, log_path: Path) -> tuple[int, bool, float, str]:
    command = [
        str(fuzzer),
        f"-max_total_time={seconds}",
        f"-max_len={MAX_INPUT_BYTES}",
        f"-timeout={TIMEOUT_SECONDS}",
        f"-rss_limit_mb={RSS_LIMIT_MB}",
        "-seed=510001",
        "-print_final_stats=1",
        f"-artifact_prefix={artifacts}{os.sep}",
        str(corpus),
    ]
    (log_path.parent).mkdir(parents=True, exist_ok=True)
    (log_path.parent / "fuzzer-command.json").write_text(
        json.dumps(command, indent=2) + "\n", encoding="utf-8"
    )
    started = time.monotonic()
    timed_out = False
    with log_path.open("wb") as log_file:
        try:
            completed = subprocess.run(
                command,
                stdout=log_file,
                stderr=subprocess.STDOUT,
                env=fuzzer_environment(),
                timeout=seconds + 120,
                check=False,
            )
            exit_code = completed.returncode
        except subprocess.TimeoutExpired:
            timed_out = True
            exit_code = -1
    duration = time.monotonic() - started
    log = log_path.read_text(encoding="utf-8", errors="replace")
    return exit_code, timed_out, duration, log


def minimize_crash_artifacts(fuzzer: Path, artifacts: Path) -> None:
    originals = sorted(
        path
        for path in artifacts.iterdir()
        if path.is_file() and path.name.split("-", 1)[0] in {"crash", "timeout", "oom", "leak", "slow-unit"}
    )[:3]
    for index, original in enumerate(originals, start=1):
        minimized = artifacts / f"minimized-{index:02d}.repro"
        log = artifacts / f"minimized-{index:02d}.log"
        command = [
            str(fuzzer),
            "-minimize_crash=1",
            "-max_total_time=45",
            f"-timeout={TIMEOUT_SECONDS}",
            f"-rss_limit_mb={RSS_LIMIT_MB}",
            f"-exact_artifact_path={minimized}",
            str(original),
        ]
        with log.open("wb") as stream:
            try:
                subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT, env=fuzzer_environment(), timeout=60, check=False)
            except subprocess.TimeoutExpired:
                stream.write(b"\nminimization timed out after 60 seconds\n")


def zip_evidence(output: Path, archive_path: Path) -> list[dict[str, object]]:
    entries: list[dict[str, object]] = []
    with zipfile.ZipFile(archive_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
        for path in sorted(output.rglob("*")):
            if not path.is_file() or path in (archive_path, output / "evidence.json"):
                continue
            relative = path.relative_to(output).as_posix()
            content = path.read_bytes()
            archive.writestr(relative, content)
            entries.append({"name": relative, "bytes": len(content), "sha256": sha256(content)})
    return entries


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repository-root", type=Path, required=True)
    parser.add_argument("--opencv-source", type=Path, required=True)
    parser.add_argument("--opencv-build", type=Path, required=True)
    parser.add_argument("--fuzzer", type=Path, required=True)
    parser.add_argument("--seed-generator", type=Path, required=True)
    parser.add_argument("--output-directory", type=Path, required=True)
    parser.add_argument("--duration-seconds", type=int, default=900)
    args = parser.parse_args()

    repo = args.repository_root.resolve(strict=True)
    opencv_source = args.opencv_source.resolve(strict=True)
    opencv_build = args.opencv_build.resolve(strict=True)
    fuzzer = args.fuzzer.resolve(strict=True)
    seed_generator = args.seed_generator.resolve(strict=True)
    output = args.output_directory.resolve()
    if not output.is_relative_to(repo):
        raise SystemExit("Fuzz outputs must stay under the checked-out repository workspace.")
    if args.duration_seconds < 60 or args.duration_seconds > 3600:
        raise SystemExit("duration-seconds must be between 60 and 3600.")

    output.mkdir(parents=True, exist_ok=True)
    generated = output / "generated-seeds"
    initial_seeds = output / "seed-inputs"
    corpus = output / "working-corpus"
    artifacts = output / "crash-artifacts"
    generated.mkdir()
    initial_seeds.mkdir()
    corpus.mkdir()
    artifacts.mkdir()

    source_commit = run_text(["git", "rev-parse", "HEAD"], cwd=repo).lower()
    opencv_commit = run_text(["git", "rev-parse", "HEAD"], cwd=opencv_source).lower()
    if not re.fullmatch(r"[0-9a-f]{40}", source_commit) or opencv_commit != OPENCV_COMMIT:
        raise SystemExit("Source identity did not match the pinned repository/OpenCV revision.")

    cache_path = opencv_build / "CMakeCache.txt"
    cache = cache_path.read_text(encoding="utf-8", errors="replace")
    required_cache_tokens = (
        "CMAKE_BUILD_TYPE:STRING=RelWithDebInfo",
        "BUILD_LIST:STRING=core,imgproc,imgcodecs",
        "BUILD_SHARED_LIBS:BOOL=OFF",
    )
    missing = [token for token in required_cache_tokens if token not in cache]
    compiler = re.search(r"(?m)^CMAKE_CXX_COMPILER:FILEPATH=(.+)$", cache)
    flags = re.search(r"(?m)^CMAKE_CXX_FLAGS:STRING=(.*)$", cache)
    sanitizer_flags = set()
    if flags:
        match = re.search(r"-fsanitize=([^ ]+)", flags.group(1))
        if match:
            sanitizer_flags = set(match.group(1).split(","))
    if compiler is None or "clang++-18" not in compiler.group(1):
        missing.append("CMAKE_CXX_COMPILER=clang++-18")
    if not {"fuzzer-no-link", "address", "undefined"}.issubset(sanitizer_flags):
        missing.append("CMAKE_CXX_FLAGS=fuzzer-no-link,address,undefined")
    if missing:
        raise SystemExit("OpenCV build is missing sanitizer/coverage settings: " + ", ".join(missing))

    seed_log = output / "seed-generator.log"
    generated_run = subprocess.run(
        [str(seed_generator), str(generated)], capture_output=True, text=True, check=False
    )
    seed_log.write_text(generated_run.stdout + generated_run.stderr, encoding="utf-8")
    if generated_run.returncode != 0:
        raise SystemExit("The deterministic native fuzz seed generator failed.")

    seed_files = sorted(path for path in generated.iterdir() if path.is_file())
    if len(seed_files) < 5:
        raise SystemExit(f"Expected at least five native image seeds; found {len(seed_files)}.")
    seed_rows = []
    for index, seed in enumerate(seed_files, start=1):
        content = seed.read_bytes()
        name = seed.name
        for directory in (initial_seeds, corpus):
            shutil.copyfile(seed, directory / name)
        seed_rows.append({"name": name, "bytes": len(content), "sha256": sha256(content)})
    seed_manifest = {
        "schemaVersion": 1,
        "opencvSourceCommit": opencv_commit,
        "seeds": seed_rows,
    }
    (output / "seed-manifest.json").write_text(
        json.dumps(seed_manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )

    exit_code, timed_out, duration, log = run_fuzzer(
        fuzzer, corpus, artifacts, args.duration_seconds, output / "fuzz.log"
    )
    minimize_crash_artifacts(fuzzer, artifacts)
    stats = parse_libfuzzer_stats(log)
    failure_artifacts = [
        path
        for path in artifacts.iterdir()
        if path.is_file() and path.name.split("-", 1)[0] in {"crash", "timeout", "oom", "leak", "slow-unit"}
    ]
    initial_corpus_files = sorted(path for path in initial_seeds.iterdir() if path.is_file())
    corpus_files = sorted(path for path in corpus.iterdir() if path.is_file())
    corpus_rows = [
        {"name": path.name, "bytes": path.stat().st_size, "sha256": sha256(path.read_bytes())}
        for path in corpus_files
    ]
    corpus_manifest = {
        "schemaVersion": 1,
        "opencvSourceCommit": opencv_commit,
        "initialSeedCount": len(initial_corpus_files),
        "entries": corpus_rows,
    }
    (output / "corpus-manifest.json").write_text(
        json.dumps(corpus_manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    classification = classify_run(exit_code, timed_out, log, len(failure_artifacts), stats)
    if classification == "clean" and (
        duration < args.duration_seconds * 0.8
        or stats["finalCoverageCounters"] <= stats["initialCoverageCounters"]
        or not stats["newUnitsAdded"]
        or len(corpus_files) <= len(initial_corpus_files)
    ):
        classification = "incomplete-run"

    release_values = {}
    for line in Path("/etc/os-release").read_text(encoding="utf-8").splitlines():
        if "=" in line:
            key, value = line.split("=", 1)
            release_values[key] = value.strip('"')
    toolchain = {
        "platform": platform.platform(),
        "architecture": platform.machine(),
        "distribution": f"{release_values.get('NAME', '')} {release_values.get('VERSION', '')}".strip(),
        "python": sys.version.split()[0],
        "clang": run_text(["clang++-18", "--version"]).splitlines()[0],
        "cmake": run_text(["cmake", "--version"]).splitlines()[0],
        "ninja": run_text(["ninja", "--version"]).splitlines()[0],
        "aptPackageManifestSha256": sha256((output / "apt-packages.txt").read_bytes()),
    }
    (output / "toolchain.json").write_text(
        json.dumps(toolchain, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    shutil.copyfile(cache_path, output / "opencv-CMakeCache.txt")

    source_rows = [
        {"path": relative, "sha256": text_sha256(repo / relative)}
        for relative in SOURCE_INPUTS
    ]
    archive_path = output / "evidence.zip"
    archive_entries = zip_evidence(output, archive_path)
    archive_bytes = archive_path.read_bytes()
    evidence = {
        "$schema": "codec-native-libfuzzer-5.1.0-evidence.schema.json",
        "schemaVersion": 1,
        "status": "verified" if classification == "clean" else "failed",
        "sourceCommit": source_commit,
        "opencvSourceCommit": opencv_commit,
        "runner": toolchain,
        "build": {
            "buildList": ["core", "imgproc", "imgcodecs"],
            "sharedLibraries": False,
            "compilerCoverageInstrumentation": [
                "-fsanitize=fuzzer-no-link",
                "-fsanitize=address",
                "-fsanitize=undefined",
            ],
            "linkInstrumentation": ["-fsanitize=fuzzer", "-fsanitize=address", "-fsanitize=undefined"],
            "cmakeCacheSha256": sha256(cache.encode("utf-8")),
            "fuzzerBinarySha256": sha256(fuzzer.read_bytes()),
        },
        "fuzz": {
            "classification": classification,
            "exitCode": exit_code,
            "timedOut": timed_out,
            "requestedSeconds": args.duration_seconds,
            "fuzzerSeed": 510001,
            "durationMilliseconds": int(duration * 1000),
            "maxInputBytes": MAX_INPUT_BYTES,
            "perInputTimeoutSeconds": TIMEOUT_SECONDS,
            "rssLimitMegabytes": RSS_LIMIT_MB,
            "maximumDimension": MAX_DIMENSION,
            "maximumPixels": MAX_IMAGE_PIXELS,
            "maximumPages": MAX_PAGES,
            "initialCoverageCounters": stats["initialCoverageCounters"],
            "finalCoverageCounters": stats["finalCoverageCounters"],
            "finalFeatureCount": stats["finalFeatureCount"],
            "executedUnits": stats["executedUnits"],
            "newUnitsAdded": stats["newUnitsAdded"],
            "crashArtifactCount": len(failure_artifacts),
            "initialCorpusEntryCount": len(initial_corpus_files),
            "finalCorpusEntryCount": len(corpus_files),
            "newCorpusEntryCount": max(0, len(corpus_files) - len(initial_corpus_files)),
            "corpusManifestSha256": sha256((output / "corpus-manifest.json").read_bytes()),
        },
        "seeds": {
            "count": len(seed_rows),
            "manifestSha256": sha256((output / "seed-manifest.json").read_bytes()),
            "entries": seed_rows,
        },
        "sourceInputs": source_rows,
        "archive": {
            "path": "packaging/codec/codec-native-libfuzzer-5.1.0/evidence.zip",
            "bytes": len(archive_bytes),
            "sha256": sha256(archive_bytes),
            "entries": archive_entries,
        },
    }
    (output / "evidence.json").write_text(
        json.dumps(evidence, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    print(
        "CODEC_NATIVE_LIBFUZZER_RUN "
        f"classification={classification} source={source_commit} opencv={opencv_commit} "
        f"seconds={int(duration)} seeds={len(seed_rows)} cov={stats['finalCoverageCounters']} "
        f"features={stats['finalFeatureCount']} units={stats['executedUnits']}"
    )
    return 0 if classification == "clean" else 1


if __name__ == "__main__":
    raise SystemExit(main())
