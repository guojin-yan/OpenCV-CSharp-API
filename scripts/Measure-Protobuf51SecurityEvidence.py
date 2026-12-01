"""Retain the build-bound Protobuf review; this does not remediate runtime packages."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import shutil

PREFIX = "packaging/release/opencv-5.1.0-protobuf-security"
BASE = "867f5426c71ec9d87dd2ed04b906b1826e1c8e68"
UPSTREAM = "e4f78fbcf1a773fbed69e14500e8b734963eb585"
FIX = "0299c03005fbfe086d8394fb7a873a8a21fe327f"
RUNS = ["windows-original", "linux-original", "linux-fixed-control"]
RUN_FILES = ["run.json", "compile.stdout.log", "compile.stderr.log", "probe.stdout.json", "probe.stderr.log"]
API_FILES = ["github-advisories.json", "github-advisories-request.json", "osv-java.json", "osv-java-request.json",
             "osv-python.json", "osv-python-request.json", "cve-2022-1941-fix.json",
             "upstream-3.19.5-compare.json", "upstream-message-set-fix.patch"]
TARGETS = ["3rdparty/protobuf/src/google/protobuf/" + n for n in ("extension_set_inl.h", "wire_format.cc", "wire_format_lite.h")]
ORIGINALS = sorted(TARGETS + ["3rdparty/protobuf/" + n for n in ("CMakeLists.txt", "README.md", "LICENSE", "src/google/protobuf/stubs/common.h")])
TOOLS = sorted(["scripts/Invoke-ProtobufMessageSetProbe.py", "tools/ProtobufMessageSetProbe/Program.cpp",
                "scripts/Measure-Protobuf51SecurityEvidence.py", "scripts/Test-Protobuf51SecurityEvidence.py",
                "scripts/Test-Protobuf51SecurityEvidence.ps1", PREFIX + "-evidence.schema.json"])
REFS = ["packaging/release/opencv-5.1.0-windows-components-evidence.json",
        "packaging/release/opencv-5.1.0-windows-build-inputs-evidence.json",
        "packaging/release/opencv-5.1.0-linux-thirdparty-evidence.json"]
LIMITS = {"originalCandidateRemediated": False, "productionSourcePatched": False, "fullVulnerabilityReviewComplete": False,
          "managedExploitabilityDemonstrated": False, "onnxExploitabilityDemonstrated": False,
          "releaseApproved": False, "publicationAllowed": False, "positiveControlIsRuntimeCandidate": False,
          "scope": "Two retained C++ static libraries and one isolated patched Linux control; advisory snapshots are not exhaustive."}
FINDING = {"cve": "CVE-2022-1941", "ghsa": "GHSA-8gq9-2x98-w8hf", "severity": "medium",
           "status": "confirmed-in-retained-libraries", "fixedVersionIn319Branch": "3.19.5", "upstreamFixCommit": FIX,
           "releaseBlocker": "protobuf-cve-2022-1941", "requiredAction": "Apply reviewed upstream fix, rebuild affected runtimes and packages, rerun consumers and security probes, and refresh package-bound evidence."}
CLASSIFICATIONS = {
    "CVE-2022-1941": "confirmed-cpp-library-behavior",
    "CVE-2024-2410": "predates-cpp-introduction-4.22.0-and-json-parser-not-built",
    **{c: "language-specific-advisory-not-this-cpp-build" for c in ["CVE-2021-22569", "CVE-2022-3171", "CVE-2022-3509", "CVE-2022-3510",
        "CVE-2024-7254", "CVE-2025-4565", "CVE-2026-0994", "CVE-2026-6409"]}}


def sha(data):
    return hashlib.sha256(data).hexdigest()


def file_row(path, name, normalize=False):
    data = path.read_bytes()
    if normalize:
        data = (data.decode("utf-8-sig").replace("\r\n", "\n").replace("\r", "\n").rstrip() + "\n").encode()
    return {"path": name, "bytes": len(data), "sha256": sha(data)}


def retained_names():
    return sorted(["api/" + n for n in API_FILES] + ["source-review.zip", "probe-binaries.zip", "control-build.json", "probe-source.cpp"]
                  + [n + "/" + f for n in RUNS for f in RUN_FILES])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository-root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--artifact-root", type=Path, required=True)
    args = parser.parse_args()
    repo, artifact = args.repository_root.resolve(), args.artifact_root.resolve()
    dest = repo / PREFIX
    dest.mkdir(parents=True, exist_ok=True)
    for name in retained_names():
        target = dest / name
        target.parent.mkdir(parents=True, exist_ok=True)
        source = repo / "tools/ProtobufMessageSetProbe/Program.cpp" if name == "probe-source.cpp" else artifact / name
        shutil.copyfile(source, target)
    runs = []
    for name in RUNS:
        raw = json.loads((dest / name / "run.json").read_bytes())
        suffix = ".lib" if name.startswith("windows") else ".a"
        runs.append({"id": name, "record": PREFIX + "/" + name + "/run.json",
                     "library": file_row(artifact / "libraries" / (name + suffix),
                                         (artifact / "libraries" / (name + suffix)).relative_to(repo).as_posix()),
                     "expected": raw["expected"], "fixedBehaviorFailures": raw["probe"]["fixedBehaviorFailures"]})
    record = {"$schema": PREFIX.split("/")[-1] + "-evidence.schema.json", "schemaVersion": 1,
              "status": "library-vulnerability-confirmed-remediation-required", "openCvVersion": "5.1.0", "protobufVersion": "3.19.1",
              "createdUtc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "reviewBaseCommit": BASE,
              "upstreamOpenCvCommit": UPSTREAM, "worktreeChangesIncluded": True,
              "sourceInputs": [file_row(repo / p, p, True) for p in TOOLS],
              "references": [file_row(repo / p, p) for p in REFS],
              "retainedFiles": [file_row(dest / n, PREFIX + "/" + n) for n in retained_names()],
              "runs": runs, "finding": FINDING,
              "advisories": [{"cve": c, "assessment": CLASSIFICATIONS[c]} for c in sorted(CLASSIFICATIONS)], "limits": LIMITS}
    (repo / (PREFIX + "-evidence.json")).write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8", newline="\n")
    print("PROTOBUF_51_SECURITY_EVIDENCE_RECORDED original_libraries=2 fixed_control=1 remediation_required=true")


if __name__ == "__main__":
    main()
