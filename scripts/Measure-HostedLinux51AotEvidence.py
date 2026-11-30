"""Retain measured output from one successful native Linux AOT workflow."""

import argparse
import hashlib
import json
import shutil
import subprocess
import zipfile
from pathlib import Path

from HostedLinux51Aot import SOURCES, read_json, require


def sha(data):
    return hashlib.sha256(data).hexdigest()


def measure(repo, root):
    retained = "packaging/runtime/opencv-5.1.0-hosted-linux-aot"

    def file_record(path):
        data = path.read_bytes()
        return {"path": path.relative_to(repo).as_posix(), "bytes": len(data), "sha256": sha(data)}

    def keep(path, relative):
        target = repo / retained / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        if relative.startswith("runs/"):
            # gh's Windows output newline must match the repository LF policy.
            target.write_text(path.read_text(encoding="utf-8-sig").rstrip() + "\n", encoding="utf-8", newline="\n")
        else:
            shutil.copyfile(path, target)
        return file_record(target)

    run = read_json(root / "run.json")
    jobs = read_json(root / "jobs.json")
    artifacts = read_json(root / "artifacts.json")
    require(run["status"] == "completed" and run["conclusion"] == "success" and
            run["path"] == ".github/workflows/linux-native-aot-preview.yml" and run["head_branch"] == "opencv5.x",
            "Expected a successful AOT preview execution.")
    source = run["head_sha"]
    require(root == repo / "artifacts/opencv-5.1.0-hosted-linux-aot" / source, "Raw AOT artifact path drifted.")
    require(jobs["total_count"] == len(jobs["jobs"]) == 5 and all(job["conclusion"] == "success" and
            job["run_id"] == run["id"] and job["head_sha"] == source for job in jobs["jobs"]), "Incomplete AOT jobs.")
    require(artifacts["total_count"] == len(artifacts["artifacts"]) == 4, "Expected four actual AOT artifacts.")
    downloads = []
    for artifact in sorted(artifacts["artifacts"], key=lambda item: item["name"]):
        archive = root / (artifact["name"] + ".zip")
        data = archive.read_bytes()
        require(not artifact["expired"] and "sha256:" + sha(data) == artifact["digest"], "AOT GitHub ZIP digest drifted.")
        with zipfile.ZipFile(archive) as bundle:
            require(bundle.testzip() is None, "AOT ZIP CRC failed.")
            for member in bundle.infolist():
                target = (root / "artifacts" / artifact["name"] / member.filename).resolve()
                require((root / "artifacts" / artifact["name"]).resolve() in target.parents, "Unsafe AOT ZIP path.")
                if not member.is_dir():
                    require(target.read_bytes() == bundle.read(member), "Extracted AOT artifact differs from ZIP.")
        downloads.append({"id": artifact["id"], "name": artifact["name"], "archiveBytes": len(data),
                          "sha256": sha(data), "githubDigest": artifact["digest"]})
    references = [file_record(repo / f"packaging/runtime/opencv-5.1.0-hosted-{arch}-preview-evidence.json")
                  for arch in ("x64", "arm64")]
    variants = []
    sources = None
    for architecture in ("x64", "arm64"):
        package_record = read_json(repo / f"packaging/runtime/opencv-5.1.0-hosted-{architecture}-preview-evidence.json")
        for profile in ("full", "mini"):
            artifact_name = f"hosted-linux-aot-{architecture}-{profile}"
            directory = root / "artifacts" / artifact_name
            inputs = read_json(directory / "inputs.json")
            execution = read_json(directory / "execution.json")
            producer = read_json(directory / "build/producer.json")
            require(inputs["hosted"] and inputs["sourceCommit"] == execution["sourceCommit"] == producer["sourceCommit"] == source and
                    inputs["runId"] == execution["runId"] == str(run["id"]) and inputs["architecture"] == architecture and
                    inputs["profile"] == profile and execution["nativeExecutions"] == 3, "AOT execution/source identity drifted.")
            require(inputs["packageRunId"] == package_record["packageRun"]["id"] and
                    inputs["packageSourceCommit"] == package_record["packageSourceCommit"], "Original package binding drifted.")
            if sources is None:
                sources = inputs["sourceInputs"]
            require(inputs["sourceInputs"] == sources and [item["path"] for item in sources] == sorted(SOURCES), "AOT input source set drifted.")
            entry = {"architecture": architecture, "profile": profile, "artifact": artifact_name,
                     "inputs": keep(directory / "inputs.json", f"{architecture}/{profile}/inputs.json"),
                     "producer": keep(directory / "build/producer.json", f"{architecture}/{profile}/producer.json"),
                     "execution": keep(directory / "execution.json", f"{architecture}/{profile}/execution.json"),
                     "buildLogs": [keep(directory / "build" / name, f"{architecture}/{profile}/{name}")
                                   for name in ("restore.stdout.log", "restore.stderr.log", "publish.stdout.log", "publish.stderr.log")],
                     "consumers": []}
            for distro in ("ubuntu", "debian", "fedora"):
                consumer = directory / "consumers" / distro
                entry["consumers"].append({"distro": distro,
                    "evidence": keep(consumer / "consumer.json", f"{architecture}/{profile}/{distro}/consumer.json"),
                    "stdout": keep(consumer / "execute.stdout.log", f"{architecture}/{profile}/{distro}/execute.stdout.log"),
                    "stderr": keep(consumer / "execute.stderr.log", f"{architecture}/{profile}/{distro}/execute.stderr.log")})
            variants.append(entry)
    for item in sources:
        executed = subprocess.run(["git", "-C", str(repo), "show", source + ":" + item["path"]],
                                  stdout=subprocess.PIPE, check=True).stdout
        current = (repo / item["path"]).read_text(encoding="utf-8-sig").replace("\r\n", "\n").encode()
        require(len(executed) == item["bytes"] and sha(executed) == item["sha256"] and current == executed,
                "Current input differs from the executed AOT source: " + item["path"])
    record = {"schemaVersion": 1, "evidenceKind": "hosted-linux-5.1-nativeaot-package-consumers",
              "status": "verified-hosted-preview-only", "openCvVersion": "5.1.0", "packageVersion": "5.1.0",
              "hosted": True, "publicationAllowed": False, "activeIdentityPromoted": False,
              "executedSourceCommit": source, "artifactDirectory": root.relative_to(repo).as_posix(),
              "references": references, "sourceInputs": sources,
              "run": {"id": run["id"], "sourceCommit": source, "url": run["html_url"], "workflow": run["path"],
                      "conclusion": run["conclusion"], "artifacts": downloads,
                      "metadata": [keep(root / name, "runs/" + str(run["id"]) + "/" + name)
                                   for name in ("run.json", "jobs.json", "artifacts.json")],
                      "logs": file_record(root / "complete-job-logs.txt")},
              "variants": variants,
              "coverage": {"architectures": 2, "profiles": 2, "publishes": 4, "consumers": 3, "nativeExecutions": 12,
                           "publishWarnings": 0, "crossCompilation": False, "packageWideAotCompatibility": False,
                           "arbitraryModelsValidated": False, "cameraNetworkValidated": False,
                           "completeThirdPartyReview": False, "finalReleaseSetComplete": False}}
    target = repo / "packaging/runtime/opencv-5.1.0-hosted-linux-aot-evidence.json"
    target.write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8", newline="\n")
    print("HOSTED_LINUX_AOT_MEASURED publishes=4 executions=12 publication=false")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--repository", required=True)
    parser.add_argument("--artifacts", required=True)
    args = parser.parse_args()
    measure(Path(args.repository).resolve(), Path(args.artifacts).resolve())
