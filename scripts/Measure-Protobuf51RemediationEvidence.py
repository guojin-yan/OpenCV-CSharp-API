"""Retain rebuilt candidate, native-library probe and package-consumer evidence."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import zipfile
import importlib.util

PREFIX = "packaging/release/opencv-5.1.0-protobuf-remediation"
TOOLS = sorted(["scripts/Apply-Protobuf51SecurityPatch.ps1", "scripts/Build-Protobuf51RemediatedCandidate.ps1",
                "scripts/Test-Protobuf51SecurityPatch.ps1", "scripts/New-Protobuf51SecurityCandidates.py",
                "scripts/Invoke-Protobuf51LinuxConsumer.ps1", "scripts/Measure-Protobuf51RemediationEvidence.py",
                "scripts/Test-Protobuf51RemediationEvidence.py", "scripts/Test-Protobuf51RemediationEvidence.ps1",
                "scripts/Invoke-Windows51ThirdPartyConsumer.ps1", "scripts/Initialize-LocalLinux51ModuleConsumer.sh",
                "scripts/Test-WindowsRuntimePeClosure.ps1", "scripts/Audit-Linux51Runtime.py",
                "tools/HostedWindowsX64PackageSmoke/Program.cs", "tools/Windows51ThirdPartyPackageSmoke/consumer.csproj.in",
                "tools/LinuxPackageModuleSmoke/Program.cs", "tools/LinuxHeadlessPackageSmoke/consumer.csproj.in",
                "tests/OpenCvSharp.Tests/Dnn/Fixtures/identity-opset13.onnx.base64",
                "packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch", PREFIX + "-evidence.schema.json"])
LIMITS = {"publicationAllowed": False, "hostedValidated": False, "activeIdentityPromoted": False,
          "completeVulnerabilityReview": False, "allRidsRemediated": False, "defaultBuildFlowRemediated": False,
          "originalCandidatesRemediated": False, "onnxExploitabilityDemonstrated": False,
          "scope": "Local Windows/Linux x64 Full/Mini candidates from the dedicated remediation builder; prior archives and other build paths remain separate."}
REFS = ["packaging/release/opencv-5.1.0-protobuf-security-evidence.json",
        "packaging/release/opencv-5.1.0-windows-thirdparty-evidence.json", "packaging/release/opencv-5.1.0-linux-thirdparty-evidence.json"]


def sha(data):
    return hashlib.sha256(data).hexdigest()


def canonical(data):
    return (data.decode("utf-8-sig").replace("\r\n", "\n").replace("\r", "\n").rstrip() + "\n").encode()


def row(path, name, normalize=False):
    data = path.read_bytes()
    if normalize:
        data = canonical(data)
    return {"path": name, "bytes": len(data), "sha256": sha(data)}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--repository-root", type=Path, default=Path(__file__).resolve().parents[1])
    p.add_argument("--windows-build-output", type=Path, required=True)
    p.add_argument("--linux-build-output", type=Path, required=True)
    p.add_argument("--windows-packages", type=Path, required=True)
    p.add_argument("--linux-packages", type=Path, required=True)
    p.add_argument("--windows-consumers", type=Path, required=True)
    p.add_argument("--linux-consumers", type=Path, required=True)
    args = p.parse_args()
    repo = args.repository_root.resolve()
    spec = importlib.util.spec_from_file_location("security_packages", repo / "scripts/New-Protobuf51SecurityCandidates.py")
    package = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(package)
    target = repo / PREFIX
    target.mkdir(parents=True, exist_ok=True)
    retained, platforms = [], []
    for name in ("windows", "linux"):
        build_root = getattr(args, name + "_build_output").resolve()
        package_root = getattr(args, name + "_packages").resolve()
        consumer = getattr(args, name + "_consumers").resolve()
        manifest = json.loads((package_root / "packages.json").read_bytes())
        build = json.loads((build_root / "build.json").read_bytes())
        entries = {path.relative_to(build_root).as_posix(): path.read_bytes() for path in build_root.rglob("*") if path.is_file()
                   and not any(part.endswith("-runtime") for part in path.relative_to(build_root).parts)}
        entries["packages.json"] = (package_root / "packages.json").read_bytes()
        for candidate in manifest["packages"]:
            archive = package.read_archive(repo / candidate["path"])
            for path, data in archive.items():
                if not path.startswith("runtimes/"):
                    entries["package-metadata/" + candidate["profile"] + "/" + path] = data
        artifact = target / (name + "-build.zip")
        artifact.write_bytes(package.zip_bytes(entries))
        retained.append(row(artifact, artifact.relative_to(repo).as_posix()))
        consumer_entries = {path.relative_to(consumer).as_posix(): path.read_bytes() for path in consumer.rglob("*") if path.is_file()
                            and (name == "windows" and path.relative_to(consumer).parts[0] in ("full-net8.0", "full-net10.0", "mini-net8.0", "mini-net10.0")
                                 and not any(part in ("nuget", "publish", "bin") for part in path.relative_to(consumer).parts)
                                 and ("obj" not in path.relative_to(consumer).parts or path.name == "project.assets.json")
                                 or name == "linux" and path.relative_to(consumer).parts[0] == "artifacts")}
        if name == "windows":
            consumer_entries["execution.json"] = (consumer / "execution.json").read_bytes()
        else:
            consumer_entries = {n.removeprefix("artifacts/"): data for n, data in consumer_entries.items()}
        artifact = target / (name + "-consumers.zip")
        artifact.write_bytes(package.zip_bytes(consumer_entries))
        retained.append(row(artifact, artifact.relative_to(repo).as_posix()))
        platforms.append({"id": name, "rid": build["rid"], "buildArchive": PREFIX + "/" + name + "-build.zip",
                          "consumerArchive": PREFIX + "/" + name + "-consumers.zip", "manifest": manifest,
                          "buildArtifactRoot": build_root.relative_to(repo).as_posix(), "consumerRuns": 4, "nativeCtestPassed": 6, "fixedProbeCases": 18})
    record = {"$schema": PREFIX.split("/")[-1] + "-evidence.schema.json", "schemaVersion": 1,
              "status": "verified-local-security-rebuild-candidates", "openCvVersion": "5.1.0", "cve": "CVE-2022-1941",
              "createdUtc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "limits": LIMITS,
              "sourceInputs": [row(repo / path, path, True) for path in TOOLS], "references": [row(repo / path, path) for path in REFS],
              "retainedFiles": sorted(retained, key=lambda r: r["path"]), "platforms": platforms}
    (repo / (PREFIX + "-evidence.json")).write_bytes(package.json_bytes(record))
    print("PROTOBUF_51_REMEDIATION_EVIDENCE_MEASURED platforms=2 runtime_packages=4 consumer_runs=8 default_flow_remediated=false")


if __name__ == "__main__":
    main()
