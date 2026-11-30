"""Retain the actual output of a successful Windows x86 Full WoW64 5.1 preview."""
import argparse
import hashlib
import json
import re
import shutil
import subprocess
import zipfile
from pathlib import Path


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def measure(repo, root):
    retained = "packaging/runtime/opencv-5.1.0-hosted-windows-x86"

    def file(path):
        data = path.read_bytes()
        return {"path": path.relative_to(repo).as_posix(), "bytes": len(data), "sha256": sha(data)}

    def keep(path, relative):
        target = repo / retained / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        if relative.startswith("runs/"):
            target.write_text(path.read_text(encoding="utf-8-sig").rstrip() + "\n", encoding="utf-8", newline="\n")
        else:
            shutil.copyfile(path, target)
        return file(target)

    run, jobs, artifacts = (read(root / name) for name in ("run.json", "jobs.json", "artifacts.json"))
    require(run["status"] == "completed" and run["conclusion"] == "success" and
            run["path"] == ".github/workflows/windows-x86-51-preview.yml" and run["head_branch"] == "opencv5.x" and
            run["event"] == "workflow_dispatch", "Expected a successful manually dispatched x86 run.")
    source = run["head_sha"]
    require(root == repo / "artifacts/opencv-5.1.0-hosted-windows-x86" / source, "Unexpected raw artifact directory.")
    names = {"validate", "produce (full)", "consume (full)"}
    require(jobs["total_count"] == len(jobs["jobs"]) == 3 and {j["name"] for j in jobs["jobs"]} == names and
            all(j["conclusion"] == "success" and j["run_id"] == run["id"] and j["head_sha"] == source for j in jobs["jobs"]), "Incomplete Windows x86 jobs.")
    require(artifacts["total_count"] == len(artifacts["artifacts"]) == 2, "Expected two Windows x86 artifacts.")
    downloads = []
    for artifact in sorted(artifacts["artifacts"], key=lambda item: item["name"]):
        require(re.fullmatch(r"windows-x86-51-(producer|consumer)-full", artifact["name"]), "Unexpected artifact name.")
        archive = root / (artifact["name"] + ".zip")
        data = archive.read_bytes()
        require(not artifact["expired"] and artifact["digest"] == "sha256:" + sha(data), "GitHub artifact ZIP digest mismatch.")
        directory = root / "artifacts" / artifact["name"]
        with zipfile.ZipFile(archive) as bundle:
            require(bundle.testzip() is None, "Artifact ZIP CRC mismatch.")
            for member in bundle.infolist():
                target = (directory / member.filename).resolve()
                require(directory.resolve() in target.parents, "Unsafe artifact ZIP path.")
                if not member.is_dir():
                    require(target.read_bytes() == bundle.read(member), "Extracted artifact differs from ZIP.")
        downloads.append({"id": artifact["id"], "name": artifact["name"], "archiveBytes": len(data),
                          "sha256": sha(data), "githubDigest": artifact["digest"]})
    variants, sources, managed_hashes = [], None, []
    for profile in ("full",):
        producer_dir = root / "artifacts" / ("windows-x86-51-producer-" + profile)
        consumer_dir = root / "artifacts" / ("windows-x86-51-consumer-" + profile)
        inputs, producer = read(producer_dir / "inputs.json"), read(producer_dir / "producer.json")
        consumer_inputs, execution = read(consumer_dir / "inputs.json"), read(consumer_dir / "execution.json")
        if sources is None:
            sources = inputs["sourceInputs"]
        for record in (inputs, producer, consumer_inputs, execution):
            require(record["sourceCommit"] == source and record["runId"] == str(run["id"]) and record["profile"] == profile and
                    record["rid"] == "win-x86" and not record["publicationAllowed"] and not record["activeIdentityPromoted"], "Native x86 record identity mismatch.")
        require(inputs["sourceInputs"] == consumer_inputs["sourceInputs"] == sources, "Producer/consumer input source set mismatch.")
        for host in (inputs["host"], consumer_inputs["host"]):
            require(host["runnerArch"] == "X64" and host["processArchitecture"] == host["osArchitecture"] == "X64" and
                    host["cpuArchitecture"] == 9 and host["visualStudio"].startswith("18.") and host["compilerPeMachine"] == 0x8664 and
                    host["targetArchitecture"] == "X86" and re.search(r"[\\/]Hostx64[\\/]x86[\\/]cl\.exe$", host["compiler"], re.I) and
                    host["cmakeGeneratorToolset"] == "host=x64", "Producer/consumer compiler is not Windows x86.")
        require(producer["ctestPassed"] == 3 and len(producer["modules"]) == (17 if profile == "full" else 6) and
                producer["abiFunctions"] == (2669 if profile == "full" else 527) and not producer["legacyMlasPatchApplied"] and
                producer["contribUsed"] == (profile == "full"), "Producer native profile facts mismatch.")
        packages = []
        for entry in producer["packages"]:
            path = producer_dir / "packages" / entry["path"]
            require(len(path.read_bytes()) == entry["bytes"] and sha(path.read_bytes()) == entry["sha256"], "Producer package bytes mismatch.")
            with zipfile.ZipFile(path) as bundle:
                require(bundle.testzip() is None, "Package ZIP CRC mismatch.")
                if entry["path"].startswith("JYPPX.OpenCV.CSharp.API."):
                    tfms = sorted({name.split("/")[1] for name in bundle.namelist() if name.startswith("lib/") and name.endswith(".dll")})
                    require(len(tfms) == 15, "The managed package lost target frameworks.")
                    managed_hashes.append(entry["sha256"])
                else:
                    native = {name.rsplit("/", 1)[1]: bundle.read(name) for name in bundle.namelist()
                              if name.startswith("runtimes/win-x86/native/") and not name.endswith("/")}
                    require(set(native) == {item["path"] for item in producer["nativeFiles"]}, "Runtime native payload mismatch.")
                    for item in producer["nativeFiles"]:
                        require(len(native[item["path"]]) == item["bytes"] and sha(native[item["path"]]) == item["sha256"], "Packaged native DLL bytes mismatch.")
            packages.append(file(path))
        require(len(packages) == 2, "Expected managed and runtime package pair.")
        entry = {"profile": profile, "packages": packages,
                 "producerInputs": keep(producer_dir / "inputs.json", profile + "/producer/inputs.json"),
                 "producer": keep(producer_dir / "producer.json", profile + "/producer/producer.json"),
                 "producerLogs": [keep(producer_dir / name, profile + "/producer/" + name) for name in
                                  ("build-plan.stdout.log", "wrapper-build.stdout.log", "wrapper-build.stderr.log", "pe-audit.stdout.log", "pe-audit.stderr.log", "opencv-revision.stdout.log",
                                   "opencv-CMakeCXXCompiler.cmake", "wrapper-CMakeCXXCompiler.cmake", "opencv-CMakeCache.txt", "wrapper-CMakeCache.txt") +
                                  (("opencv_contrib-revision.stdout.log",) if profile == "full" else ())],
                 "consumerInputs": keep(consumer_dir / "inputs.json", profile + "/consumer/inputs.json"),
                 "execution": keep(consumer_dir / "execution.json", profile + "/consumer/execution.json"), "consumers": []}
        for mode in ("net8.0", "net10.0"):
            directory = consumer_dir / mode
            consumer = read(directory / "consumer.json")
            aot = False
            require(consumer["sourceCommit"] == source and consumer["runId"] == str(run["id"]) and consumer["profile"] == profile and
                    consumer["mode"] == mode and consumer["nativeFiles"] == producer["nativeFiles"] and consumer["exitCode"] == 0 and consumer["warningCount"] == 0 and
                    consumer["selfContained"] and all(not consumer[key] for key in ("publishAot", "publishTrimmed", "publishSingleFile")), "Actual native consumer result mismatch.")
            logs = [keep(directory / name, profile + "/consumer/" + mode + "/" + name) for name in
                    ("restore.stdout.log", "restore.stderr.log", "publish.stdout.log", "publish.stderr.log", "execute.stdout.log", "execute.stderr.log")]
            stdout = (directory / "execute.stdout.log").read_text()
            require(stdout.rstrip().endswith("HOSTED_WINDOWS_X86_51_SMOKE_OK"), "Native execution did not finish.")
            results = {}
            for line in stdout.splitlines():
                if "=" in line and not line.startswith("nativeLoaded="):
                    key, value = line.split("=", 1)
                    require(key not in results, "Duplicate native result key.")
                    results[key] = value
            native_loaded = [line.split("=", 1)[1] for line in stdout.splitlines() if line.startswith("nativeLoaded=")]
            require(len(native_loaded) == len(producer["nativeFiles"]) and
                    results["dynamicCodeSupported"] == results["dynamicCodeCompiled"] == results["externalClrLoaded"] == str(not aot).lower() and
                    results["architecture"] == "X86" and results["wow64"] == "true" and results["pointerBits"] == "32" and
                    results["processMachine"] == "0x014c" and results["nativeMachine"] == "0x8664" and
                    results["pngPixelsExact"] == results["videoEof"] == "true" and results["videoFrames"] == "3" and
                    results["dnnInferenceCount"] == ("2" if profile == "full" else "0"), "Consumer result values mismatch.")
            for native in producer["nativeFiles"]:
                data = (directory / "publish" / native["path"]).read_bytes()
                require(len(data) == native["bytes"] and sha(data) == native["sha256"], "Published native DLL differs from producer.")
            entry["consumers"].append({"mode": mode, "evidence": keep(directory / "consumer.json", profile + "/consumer/" + mode + "/consumer.json"),
                "logs": logs, "results": results, "nativeLoaded": native_loaded,
                "projectFiles": [keep(directory / name, profile + "/consumer/" + mode + "/" + name) for name in
                                 ("Consumer.csproj", "global.json", "project.assets.json", "sdk-version.stdout.log")],
                "media": [keep(directory / "results" / name, profile + "/consumer/" + mode + "/" + name) for name in ("two-pixels.png", "three-frames.avi")]})
        variants.append(entry)
    require(len(set(managed_hashes)) == 1, "Independent producers emitted different managed package bytes.")
    for item in sources:
        executed = subprocess.run(["git", "-C", str(repo), "show", source + ":" + item["path"]], stdout=subprocess.PIPE, check=True).stdout
        require(len(executed) == item["bytes"] and sha(executed) == item["sha256"] and
                (repo / item["path"]).read_bytes() == executed, "Executed Windows x86 source differs from the current file: " + item["path"])
    record = {"schemaVersion": 1, "evidenceKind": "hosted-windows-x86-5.1-source-package-consumers",
              "status": "verified-hosted-preview-only", "openCvVersion": "5.1.0", "packageVersion": "5.1.0", "rid": "win-x86",
              "hosted": True, "publicationAllowed": False, "activeIdentityPromoted": False, "executedSourceCommit": source,
              "artifactDirectory": root.relative_to(repo).as_posix(), "sourceInputs": sources,
              "run": {"id": run["id"], "sourceCommit": source, "url": run["html_url"], "workflow": run["path"], "conclusion": run["conclusion"],
                      "artifacts": downloads, "metadata": [keep(root / name, "runs/" + str(run["id"]) + "/" + name) for name in ("run.json", "jobs.json", "artifacts.json")],
                      "logs": file(root / "complete-job-logs.txt")}, "variants": variants,
              "coverage": {"nativeUpstreamBuilds": 1, "nativeCtestPassed": 3, "managedFrameworks": 15, "managedExecutions": 2,
                           "nativeAotPublishes": 0, "nativeAotExecutions": 0, "publishWarnings": 0, "hostArchitecture": "X64",
                           "targetArchitecture": "X86", "wow64Executions": 2, "nativeWindowsX86OsValidated": False,
                           "legacyMlasPatchApplied": False, "packageWideAotCompatibility": False, "consumersWithoutInstalledSdk": False,
                           "arbitraryModelsValidated": False, "cameraNetworkValidated": False, "completeThirdPartyReview": False, "finalReleaseSetComplete": False}}
    target = repo / "packaging/runtime/opencv-5.1.0-hosted-windows-x86-evidence.json"
    target.write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8", newline="\n")
    print("WINDOWS_X86_51_MEASURED builds=1 ctest=3 managed=2 aot=0 wow64=true publication=false")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--repository", required=True)
    parser.add_argument("--artifacts", required=True)
    args = parser.parse_args()
    measure(Path(args.repository).resolve(), Path(args.artifacts).resolve())
