#!/usr/bin/env python3
"""Validate retained OpenCV 5.1 native libFuzzer receipt and raw run archive."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import zipfile


OPENCV_COMMIT = "e4f78fbcf1a773fbed69e14500e8b734963eb585"
ARCHIVE_PATH = "packaging/codec/codec-native-libfuzzer-5.1.0/evidence.zip"
SOURCE_PATHS = (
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


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def normalized_text_digest(data: bytes) -> str:
    text = data.decode("utf-8-sig").replace("\r\n", "\n").replace("\r", "\n")
    return digest(text.encode("utf-8"))


def git_bytes(repo: Path, revision: str, path: str) -> bytes:
    return subprocess.run(
        ["git", "-C", str(repo), "show", f"{revision}:{path}"],
        check=True,
        capture_output=True,
    ).stdout


def validate(repo: Path, receipt_path: Path) -> dict[str, object]:
    schema_path = repo / "packaging/codec/codec-native-libfuzzer-5.1.0-evidence.schema.json"
    receipt = json.loads(receipt_path.read_text(encoding="utf-8"))
    schema = json.loads(schema_path.read_text(encoding="utf-8"))
    if receipt.get("$schema") != schema["properties"]["$schema"]["const"]:
        raise ValueError("receipt schema identity differs")
    if receipt.get("status") != "verified" or receipt.get("schemaVersion") != 1:
        raise ValueError("receipt is not a verified schema-v1 result")
    if receipt.get("opencvSourceCommit") != OPENCV_COMMIT:
        raise ValueError("receipt is not bound to the pinned OpenCV 5.1.0 source")

    source_commit = str(receipt.get("sourceCommit", ""))
    if not re.fullmatch(r"[0-9a-f]{40}", source_commit):
        raise ValueError("receipt source commit is malformed")
    subprocess.run(["git", "-C", str(repo), "merge-base", "--is-ancestor", source_commit, "HEAD"], check=True)
    rows = receipt.get("sourceInputs")
    if not isinstance(rows, list) or len(rows) != len(SOURCE_PATHS):
        raise ValueError("receipt source-input inventory differs")
    for expected, row in zip(SOURCE_PATHS, rows, strict=True):
        if row.get("path") != expected:
            raise ValueError(f"receipt source-input path/order differs: {expected}")
        if normalized_text_digest(git_bytes(repo, source_commit, expected)) != row.get("sha256"):
            raise ValueError(f"measured source input differs: {expected}")

    runner = receipt.get("runner", {})
    if runner.get("architecture") != "x86_64" or not str(runner.get("distribution", "")).startswith("Ubuntu 24.04"):
        raise ValueError("fuzz runner is outside the measured Ubuntu 24.04 x64 lane")
    build = receipt.get("build", {})
    if build.get("buildList") != ["core", "imgproc", "imgcodecs"] or build.get("sharedLibraries") is not False:
        raise ValueError("instrumented OpenCV module/build scope differs")
    if build.get("compilerCoverageInstrumentation") != [
        "-fsanitize=fuzzer-no-link",
        "-fsanitize=address",
        "-fsanitize=undefined",
    ]:
        raise ValueError("OpenCV compiler coverage/sanitizer flags differ")
    if build.get("linkInstrumentation") != [
        "-fsanitize=fuzzer",
        "-fsanitize=address",
        "-fsanitize=undefined",
    ]:
        raise ValueError("fuzzer target link/sanitizer flags differ")

    fuzz = receipt.get("fuzz", {})
    if (
        fuzz.get("classification") != "clean"
        or fuzz.get("exitCode") != 0
        or fuzz.get("timedOut") is not False
        or fuzz.get("crashArtifactCount") != 0
        or fuzz.get("initialCoverageCounters", 0) <= 0
        or fuzz.get("finalCoverageCounters", 0) <= 0
        or fuzz.get("finalFeatureCount", 0) <= 0
        or fuzz.get("executedUnits", 0) <= 0
        or fuzz.get("durationMilliseconds", 0) < fuzz.get("requestedSeconds", 0) * 800
        or fuzz.get("finalCoverageCounters", 0) <= fuzz.get("initialCoverageCounters", 0)
        or fuzz.get("newCorpusEntryCount", 0) <= 0
        or fuzz.get("newUnitsAdded", 0) <= 0
        or fuzz.get("finalCorpusEntryCount", 0) <= fuzz.get("initialCorpusEntryCount", 0)
    ):
        raise ValueError("fuzzer did not meet the clean bounded coverage acceptance")
    if (
        fuzz.get("maxInputBytes") != 1024 * 1024
        or fuzz.get("perInputTimeoutSeconds") != 5
        or fuzz.get("rssLimitMegabytes") != 2048
        or fuzz.get("maximumDimension") != 64
        or fuzz.get("maximumPixels") != 4096
        or fuzz.get("maximumPages") != 4
        or fuzz.get("fuzzerSeed") != 510001
    ):
        raise ValueError("fuzzer limits differ from the accepted contract")

    seed_data = receipt.get("seeds", {})
    seed_entries = seed_data.get("entries", [])
    if len(seed_entries) != seed_data.get("count") or len(seed_entries) < 5:
        raise ValueError("deterministic image seed inventory is incomplete")

    archive_record = receipt.get("archive", {})
    if archive_record.get("path") != ARCHIVE_PATH:
        raise ValueError("raw run archive path differs")
    archive_path = repo / ARCHIVE_PATH
    archive_bytes = archive_path.read_bytes()
    if len(archive_bytes) != archive_record.get("bytes") or digest(archive_bytes) != archive_record.get("sha256"):
        raise ValueError("raw run archive bytes or SHA-256 differ")

    expected_archive = {row["name"]: row for row in archive_record.get("entries", [])}
    with zipfile.ZipFile(archive_path) as archive:
        bad_entry = archive.testzip()
        if bad_entry is not None:
            raise ValueError(f"raw evidence archive CRC failed: {bad_entry}")
        names = archive.namelist()
        if len(names) != len(set(names)) or set(names) != set(expected_archive):
            raise ValueError("raw run archive entry inventory differs")
        for name in names:
            pure = PurePosixPath(name)
            if pure.is_absolute() or ".." in pure.parts:
                raise ValueError(f"unsafe path in raw run archive: {name}")
            content = archive.read(name)
            record = expected_archive[name]
            if len(content) != record["bytes"] or digest(content) != record["sha256"]:
                raise ValueError(f"raw run archive entry bytes/hash differ: {name}")

        cache = archive.read("opencv-CMakeCache.txt").decode("utf-8", errors="replace")
        if digest(cache.encode("utf-8")) != build.get("cmakeCacheSha256"):
            raise ValueError("archived OpenCV CMake cache hash differs")
        if not all(
            token in cache
            for token in (
                "CMAKE_BUILD_TYPE:STRING=RelWithDebInfo",
                "BUILD_LIST:STRING=core,imgproc,imgcodecs",
                "BUILD_SHARED_LIBS:BOOL=OFF",
                "-fsanitize=fuzzer-no-link,address,undefined",
            )
        ):
            raise ValueError("archived OpenCV CMake cache does not prove coverage instrumentation")

        manifest_bytes = archive.read("seed-manifest.json")
        if digest(manifest_bytes) != seed_data.get("manifestSha256"):
            raise ValueError("raw seed manifest differs from measured manifest hash")
        manifest = json.loads(manifest_bytes)
        if manifest.get("opencvSourceCommit") != OPENCV_COMMIT or manifest.get("seeds") != seed_entries:
            raise ValueError("raw seed manifest inventory/source differs")
        for seed in seed_entries:
            content = archive.read(f"seed-inputs/{seed['name']}")
            if len(content) != seed["bytes"] or digest(content) != seed["sha256"]:
                raise ValueError(f"raw seed input differs: {seed['name']}")

        corpus_manifest_bytes = archive.read("corpus-manifest.json")
        if digest(corpus_manifest_bytes) != fuzz.get("corpusManifestSha256"):
            raise ValueError("raw final corpus manifest differs from its measured hash")
        corpus_manifest = json.loads(corpus_manifest_bytes)
        corpus_entries = corpus_manifest.get("entries", [])
        if (
            corpus_manifest.get("opencvSourceCommit") != OPENCV_COMMIT
            or corpus_manifest.get("initialSeedCount") != fuzz.get("initialCorpusEntryCount")
            or len(corpus_entries) != fuzz.get("finalCorpusEntryCount")
            or len(corpus_entries) - corpus_manifest.get("initialSeedCount", 0) != fuzz.get("newCorpusEntryCount")
        ):
            raise ValueError("raw final corpus inventory/count differs from measured coverage growth")
        for entry in corpus_entries:
            content = archive.read(f"working-corpus/{entry['name']}")
            if len(content) != entry["bytes"] or digest(content) != entry["sha256"]:
                raise ValueError(f"raw final corpus entry differs: {entry['name']}")

        log = archive.read("fuzz.log").decode("utf-8", errors="replace")
        if not re.search(rf"(?i)\bDONE\s+{fuzz['executedUnits']}\s+runs?\s+in", log) and not re.search(
            rf"stat::number_of_executed_units:\s*{fuzz['executedUnits']}\b", log
        ):
            raise ValueError("raw fuzzer log does not bind the executed-unit count")
        if f"cov: {fuzz['finalCoverageCounters']} ft: {fuzz['finalFeatureCount']}" not in log:
            raise ValueError("raw fuzzer log does not bind the final coverage/features")
        command = json.loads(archive.read("fuzzer-command.json"))
        if not any(argument == "-seed=510001" for argument in command):
            raise ValueError("raw fuzzer command does not bind its deterministic seed")

    return receipt


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repository-root", type=Path, required=True)
    parser.add_argument("--evidence", type=Path, default=Path("packaging/codec/codec-native-libfuzzer-5.1.0-evidence.json"))
    args = parser.parse_args()
    repo = args.repository_root.resolve(strict=True)
    evidence = args.evidence if args.evidence.is_absolute() else repo / args.evidence
    try:
        receipt = validate(repo, evidence)
    except (OSError, ValueError, KeyError, TypeError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        print(f"CODEC_NATIVE_LIBFUZZER_EVIDENCE_FAILED {error}", file=sys.stderr)
        return 1
    fuzz = receipt["fuzz"]
    print(
        "CODEC_NATIVE_LIBFUZZER_EVIDENCE_OK "
        f"source_commit={receipt['sourceCommit']} opencv={receipt['opencvSourceCommit']} "
        f"duration_seconds={fuzz['durationMilliseconds'] // 1000} seeds={receipt['seeds']['count']} "
        f"cov={fuzz['finalCoverageCounters']} features={fuzz['finalFeatureCount']} units={fuzz['executedUnits']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
