"""Audit original hosted MSVC snapshots and their same-run NuGet consumers."""
import argparse
import hashlib
import json
import ntpath
import re
import shutil
import subprocess
import zipfile
from pathlib import Path

WORKFLOW = ".github/workflows/windows-x64-51-build-inputs.yml"
EVIDENCE = "packaging/release/opencv-5.1.0-windows-build-inputs"
RECORD = EVIDENCE + "-evidence.json"
SCHEMA = EVIDENCE + "-evidence.schema.json"
LIMITS = dict.fromkeys(("componentAttributionComplete", "licenseReviewComplete",
                       "vulnerabilityReviewComplete", "precompiledCachesAndDebugSymbolsRetained",
                       "externalToolchainFilesRetained", "finalReleaseSbomApproved",
                       "publicationAllowed"), False)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def load(path):
    return json.loads(path.read_bytes())


def file_record(repo, path):
    data = path.read_bytes()
    return {"path": path.relative_to(repo).as_posix(), "bytes": len(data), "sha256": digest(data)}


def measured(path, entry):
    data = path.read_bytes()
    require(len(data) == entry["bytes"] and digest(data) == entry["sha256"], f"File bytes differ: {path.name}")
    return data


def unique(rows, key):
    result = {r[key].casefold(): r for r in rows}
    require(len(result) == len(rows), f"Duplicate inventory: {key}")
    return result


def tracking_groups(data):
    require(data[:2] == b"\xff\xfe" and len(data) % 2 == 0, "Original UTF-16LE tlog BOM required")
    groups = []
    for line in data[2:].decode("utf-16-le", errors="strict").splitlines():
        if not line:
            continue
        if line.startswith("^"):
            paths = line[1:].split("|")
            groups.append({"primaries": paths, "files": []})
        else:
            require(groups, "Dependency precedes tracking key")
            groups[-1]["files"].append(line)
            paths = [line]
        for path in paths:
            if path.startswith("\\\\?\\") and re.match(r"[A-Za-z]:\\", path[4:]):
                path = path[4:]
            require(re.fullmatch(r"[A-Za-z]:\\[^|\x00-\x1f]+", path) and not re.search(r'[:*?"<>]', path[3:]),
                    "Ambiguous tracking path")
            segments = []
            for segment in path[3:].split("\\"):
                if segment in ("", "."):
                    continue
                if segment == "..":
                    require(segments, "Tracking path escapes drive root")
                    segments.pop()
                else:
                    segments.append(segment)
            require(segments, "Tracking path does not identify a file")
        # Retain original tlog bytes; resolve absolute path segments only for
        # comparison with the collector's canonical source/object inventory.
    for group in groups:
        canonical = lambda path: ntpath.normpath(path[4:] if path.startswith("\\\\?\\") else path)
        group["primaries"] = [canonical(path) for path in group["primaries"]]
        group["files"] = [canonical(path) for path in group["files"]]
    return groups


def audit_snapshot(directory, producer):
    manifest = load(directory / "manifest.json")
    retention = load(directory / "retention.json")
    context = manifest["context"]
    require(manifest["kind"] == "msvc-build-input-retention" and manifest["schemaVersion"] == 1 and
            manifest["limits"] == LIMITS and retention["limits"] == LIMITS and
            retention["status"] == "verified-input-retention-only" and retention["context"] == context,
            "Retention identity/limits differ")
    for key in ("profile", "rid", "sourceCommit", "runId", "nativeFiles", "packages"):
        require(context[key] == producer[key], f"Snapshot producer binding differs: {key}")
    require(context["hosted"] is True, "Local prototype cannot supply hosted evidence")
    roots = manifest["roots"]
    expected_roots = {"opencv", "repo", "build", "install", "wrapper", "workspace", "package-native"}
    if producer["profile"] == "full":
        expected_roots.add("contrib")
    require(set(roots) == expected_roots, "Source/build/install/generated root inventory differs")
    plan = load(directory.parent / "build-plan.stdout.log")
    require(roots["build"] == plan["BuildDir"] and roots["install"] == plan["InstallRoot"], "Actual build/install root binding differs")
    workspace = ntpath.normpath(roots["workspace"]).casefold().rstrip("\\") + "\\"
    for label in expected_roots - {"repo", "workspace"}:
        require(ntpath.normpath(roots[label]).casefold().startswith(workspace), "Internal root escapes producer workspace")
    for entry in retention["artifacts"]:
        measured(directory / entry["path"], entry)
    files = unique(manifest["files"], "path")
    originals = unique(manifest["files"], "originalPath")
    external = unique(manifest["externalToolchainInputs"], "path")
    require(not (originals.keys() & external.keys()), "Internal/external inventories overlap")
    for entry in files.values():
        require(re.fullmatch(r"roots/[a-z][a-z0-9-]*/[^:\\]+", entry["path"]) and
                not re.search(r"(?:^|/)\.\.?(?:$|/)", entry["path"]), "Unsafe retained entry")
        original = ntpath.normpath(entry["originalPath"])
        label = next((name for name in sorted(roots, key=lambda name: len(roots[name]), reverse=True)
                      if original.casefold().startswith(ntpath.normpath(roots[name]).casefold().rstrip("\\") + "\\")), None)
        require(label is not None and ("roots/" + label + "/" + ntpath.relpath(original, roots[label]).replace("\\", "/")).casefold()
                == entry["path"].casefold(), "Original input/logical root binding differs")
        require(not entry["retained"] or entry["exists"], "Missing retained input")
        if not entry["exists"]:
            require(entry["bytes"] is None and entry["sha256"] is None, "Missing input has invented bytes")
        else:
            require(entry["bytes"] >= 0 and re.fullmatch(r"[0-9a-f]{64}", entry["sha256"]), "Invalid input hash")
    for entry in external.values():
        require(entry["retained"] is False and re.match(
            r"(?i)^[a-z]:\\(?:Windows\\|Program Files(?: \(x86\))?\\(?:Windows Kits\\|Microsoft Visual Studio\\))",
            entry["path"]), "Unclassified external input")
    retained = {key: value for key, value in files.items() if value["retained"]}
    logs = unique(manifest["trackingLogs"], "path")
    expected_logs = {key for key in retained if re.search(r"\.(read|write)\.\d+\.tlog$", key)}
    require(logs.keys() == expected_logs, "Tracking-log inventory differs")
    groups = dependencies = references = 0
    with zipfile.ZipFile(directory / "msvc-build-inputs.zip") as archive:
        require(archive.testzip() is None, "Snapshot CRC failed")
        names = {entry.filename.casefold(): entry for entry in archive.infolist()}
        require(len(names) == len(archive.infolist()) and set(names) == set(retained) | {"manifest.json"},
                "Snapshot entry closure differs")
        require(archive.read(names["manifest.json"]) == (directory / "manifest.json").read_bytes(),
                "Embedded snapshot manifest differs")
        for key, entry in retained.items():
            member = names[key]
            data = archive.read(member)
            require(member.date_time == (2000, 1, 1, 0, 0, 0) and len(data) == entry["bytes"] and
                    digest(data) == entry["sha256"], "Retained source/object/library hash differs")
            if key in logs:
                parsed = tracking_groups(data)
                log = logs[key]
                count = sum(len(group["files"]) for group in parsed)
                require(log["sha256"] == entry["sha256"] and log["bytes"] == len(data) and
                        log["groups"] == len(parsed) and log["dependencyPaths"] == count,
                        "Original tracking parser counts differ")
                groups += len(parsed)
                dependencies += count
                for group in parsed:
                    for path in group["primaries"] + group["files"]:
                        require(path.casefold() in originals or path.casefold() in external,
                                "Observed compiler/link input omitted from inventories")
                        references += 1
        require(len(context["nativeBindings"]) == len(producer["nativeFiles"]), "Native binding count differs")
        native = unique(producer["nativeFiles"], "path")
        for binding in context["nativeBindings"]:
            for key in ("buildEntry", "packageEntry"):
                entry = retained[binding[key].casefold()]
                require(entry["sha256"] == binding["sha256"] and entry["bytes"] == binding["bytes"],
                        "Original build output differs from packaged DLL")
            name = binding["packageEntry"].split("/")[-1].casefold()
            require(native[name]["sha256"] == binding["sha256"] and native[name]["bytes"] == binding["bytes"],
                    "Snapshot native producer binding differs")
    summary = {"files": len(files), "retainedFiles": len(retained), "trackingLogs": len(logs),
               "trackingGroups": groups, "dependencyPaths": dependencies,
               "externalToolchainInputs": len(external),
               "compiledObjects": sum(key.endswith(".obj") for key in retained),
               "libraries": sum(key.endswith(".lib") for key in retained),
               "nativeBindings": len(context["nativeBindings"])}
    for key in ("files", "retainedFiles", "trackingLogs", "externalToolchainInputs"):
        require(retention[key] == summary[key], "Retention summary differs from manifest")
    require(references >= groups + dependencies, "Tracking primary/dependency closure is incomplete")
    require(summary["compiledObjects"] > 100 and summary["libraries"] > 3 and summary["trackingLogs"] > 20,
            "Expected actual MSVC build inputs")
    return summary


def audit_profile(producer_root, consumer_root, run, profile):
    producer = load(producer_root / "producer.json")
    execution = load(consumer_root / "execution.json")
    for record in (producer, execution):
        require(record["status"] == "verified-hosted-preview-only" and record["sourceCommit"] == run["head_sha"] and
                record["runId"] == str(run["id"]) and record["profile"] == profile and record["rid"] == "win-x64" and
                record["publicationAllowed"] is False and record["activeIdentityPromoted"] is False,
                "Profile source/run/preview identity differs")
    require(producer["upstream"] == {"opencvCommit": "e4f78fbcf1a773fbed69e14500e8b734963eb585",
                                    "contribCommit": "b67a855188a3d683813731010f6d39ac614733a4"} and
            producer["nativeArchitecture"] == "X64" and producer["ctestPassed"] == 3 and
            len(producer["nativeFiles"]) == (18 if profile == "full" else 7) and
            producer["abiFunctions"] == (2669 if profile == "full" else 527), "Official producer scope differs")
    measured(producer_root / "producer.json", execution["producerManifest"])
    require((execution["nativeManagedExecutions"], execution["nativeAotPublishes"], execution["nativeAotExecutions"])
            == (2, 1, 1), "Actual consumer executions missing")
    native = unique(producer["nativeFiles"], "path")
    for package in producer["packages"]:
        path = producer_root / "packages" / package["path"]
        measured(path, package)
        with zipfile.ZipFile(path) as archive:
            require(archive.testzip() is None, "NuGet CRC failed")
            payload = {name.split("/")[-1].casefold(): archive.read(name) for name in archive.namelist()
                       if name.startswith("runtimes/win-x64/native/")}
            if "runtime.win-x64" in path.name:
                require(payload.keys() == native.keys(), "Native NuGet entry closure differs")
                for name, data in payload.items():
                    require(len(data) == native[name]["bytes"] and digest(data) == native[name]["sha256"],
                            "Native NuGet payload differs")
            else:
                tfms = {name.split("/")[1] for name in archive.namelist() if name.startswith("lib/") and name.endswith(".dll")}
                require(len(tfms) == 15, "Managed package does not contain 15 TFMs")
    for mode in ("net8.0", "net10.0", "aot"):
        directory = consumer_root / mode
        consumer = load(directory / "consumer.json")
        for key in ("status", "sourceCommit", "runId", "profile", "rid", "nativeFiles", "publicationAllowed", "activeIdentityPromoted"):
            require(consumer[key] == producer[key], f"Consumer producer binding differs: {key}")
        require(consumer["mode"] == mode and consumer["exitCode"] == 0 and consumer["warningCount"] == 0,
                "Consumer execution failed or emitted warnings")
        if mode == "aot":
            require(all(consumer[key] is True for key in ("publishAot", "publishTrimmed", "publishSingleFile", "selfContained")),
                    "NativeAOT publish properties differ")
        for entry in consumer["publishedFiles"]:
            measured(directory / "publish" / entry["path"], entry)
        for entry in consumer["results"]:
            measured(directory / "results" / entry["path"], entry)
        for package in producer["packages"]:
            restored = [p for p in consumer["packageArchives"] if p["path"].split("/")[-1] == package["path"].lower()]
            require(len(restored) == 1 and restored[0]["bytes"] == package["bytes"] and
                    restored[0]["sha256"] == package["sha256"], "Restored package differs from producer")
        stdout = measured(consumer_root / consumer["stdout"]["path"], consumer["stdout"])
        measured(consumer_root / consumer["stderr"]["path"], consumer["stderr"])
        require(stdout.decode("utf-8-sig").rstrip().endswith("HOSTED_WINDOWS_X64_51_SMOKE_OK"), "Native smoke marker missing")
    return audit_snapshot(producer_root / "build-inputs", producer)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository-root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--run-root", type=Path, required=True)
    parser.add_argument("--failed-run-root", type=Path, action="append", required=True)
    args = parser.parse_args()
    repo, root = args.repository_root.resolve(), args.run_root.resolve()
    run, jobs, artifacts = (load(root / name) for name in ("run.json", "jobs.json", "artifacts.json"))
    require(run["status"] == "completed" and run["conclusion"] == "success" and run["path"] == WORKFLOW and
            run["event"] == "workflow_dispatch" and run["head_branch"] == "opencv5.x" and
            run["repository"]["full_name"] == "guojin-yan/OpenCV-CSharp-API", "Successful manual run required")
    expected_jobs = {"validate", "produce (full)", "produce (mini)", "consume (full)", "consume (mini)"}
    require(jobs["total_count"] == 5 and {j["name"] for j in jobs["jobs"]} == expected_jobs and
            all(j["conclusion"] == "success" and j["run_id"] == run["id"] and j["head_sha"] == run["head_sha"]
                for j in jobs["jobs"]), "All five same-source jobs must pass")
    destination = repo / EVIDENCE
    destination.mkdir(parents=True, exist_ok=True)

    def retain(source, name):
        target = destination / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
        return file_record(repo, target)

    metadata = [retain(root / name, name) for name in ("run.json", "jobs.json", "artifacts.json")]
    validate = next(j for j in jobs["jobs"] if j["name"] == "validate")
    log_file = retain(root / f"{validate['id']}-job.log", "validate-job.log")
    source = subprocess.check_output(["git", "show", f"{run['head_sha']}:scripts/Test-ProjectInvariants.ps1"], cwd=repo).decode("utf-8-sig")
    declarations = re.findall(r'^\s+Name = "([^"\n]+)"\s*$', source, re.M)
    log = (repo / log_file["path"]).read_text(encoding="utf-8-sig")
    started = re.findall(r"Z ==> ([^\r\n]+)", log)
    passed = re.findall(r"Z <== ([^\r\n]+) passed", log)
    require(len(declarations) == 131 and started == passed == declarations and
            f"Project invariant guard suite passed. Guards run: {len(declarations)}." in log,
            "Executed invariant declarations/order/results differ")
    artifact_records = []
    expected_artifacts = {f"windows-x64-51-input-{role}-{profile}" for role in ("producer", "consumer") for profile in ("full", "mini")}
    require(artifacts["total_count"] == 4 and {a["name"] for a in artifacts["artifacts"]} == expected_artifacts,
            "Four original artifacts required")
    for artifact in sorted(artifacts["artifacts"], key=lambda a: a["name"]):
        path = root / (artifact["name"] + ".zip")
        info = file_record(repo, path)
        require(info["bytes"] == artifact["size_in_bytes"] and "sha256:" + info["sha256"] == artifact["digest"] and
                artifact["workflow_run"]["id"] == run["id"] and artifact["workflow_run"]["head_sha"] == run["head_sha"],
                "Original GitHub artifact digest/run differs")
        with zipfile.ZipFile(path) as archive:
            require(archive.testzip() is None, "Original GitHub artifact CRC failed")
            extracted = root / "artifacts" / artifact["name"]
            for member in archive.infolist():
                if member.is_dir():
                    continue
                target = (extracted / member.filename).resolve()
                require(extracted.resolve() in target.parents, "Unsafe original ZIP path")
                require(target.read_bytes() == archive.read(member), "Extracted artifact differs from original ZIP")
        artifact_records.append({"id": artifact["id"], "name": artifact["name"], "archive": info})
    variants = []
    source_inputs = {}
    for profile in ("full", "mini"):
        producer = root / "artifacts" / f"windows-x64-51-input-producer-{profile}"
        consumer = root / "artifacts" / f"windows-x64-51-input-consumer-{profile}"
        summary = audit_profile(producer, consumer, run, profile)
        manifest = load(producer / "build-inputs/manifest.json")
        inputs = load(producer / "inputs.json")
        require(inputs["sourceInputs"] == load(consumer / "inputs.json")["sourceInputs"], "Producer/consumer source inputs differ")
        for entry in inputs["sourceInputs"] + manifest["context"]["sourceInputs"]:
            path = entry["path"]
            data = subprocess.check_output(["git", "show", f"{run['head_sha']}:{path}"], cwd=repo)
            require(len(data) == entry["bytes"] and digest(data) == entry["sha256"], "Executed source binding differs")
            require((repo / path).read_bytes().replace(b"\r\n", b"\n") == data, "Executed build input changed")
            source_inputs[path] = entry
        names = ["producer.json", "inputs.json", "build-plan.stdout.log", "wrapper-build.stdout.log",
                 "pe-audit.stdout.log", "build-inputs/manifest.json", "build-inputs/retention.json"]
        producer_files = [retain(producer / name, f"{profile}/producer/{name}") for name in names]
        consumer_files = [retain(consumer / name, f"{profile}/consumer/{name}") for name in ("inputs.json", "execution.json")]
        for mode in ("net8.0", "net10.0", "aot"):
            for name in ("consumer.json", "execute.stdout.log", "execute.stderr.log"):
                consumer_files.append(retain(consumer / mode / name, f"{profile}/consumer/{mode}/{name}"))
        variants.append({"profile": profile, "summary": summary, "producerFiles": producer_files, "consumerFiles": consumer_files,
                         "snapshotArchive": file_record(repo, producer / "build-inputs/msvc-build-inputs.zip")})
    failures = []
    for failed_root in args.failed_run_root:
        failure = failed_root.resolve()
        failed = load(failure / "run.json")
        require(failed["id"] != run["id"] and failed["status"] == "completed" and failed["conclusion"] == "failure" and
                failed["path"] == WORKFLOW, "Preceding failed run must be retained as failure")
        failed_jobs = load(failure / "jobs.json")
        selected = next(j for j in failed_jobs["jobs"] if j["conclusion"] == "failure" and j["name"] ==
                        ("validate" if failed["id"] == 46490908752 else "produce (mini)"))
        failure_files = [retain(failure / name, f"failed-runs/{failed['id']}/" + name) for name in ("run.json", "jobs.json")]
        failure_files.append(retain(failure / f"{selected['id']}-job.log", f"failed-runs/{failed['id']}/failure-job.log"))
        text = (repo / failure_files[-1]["path"]).read_text(encoding="utf-8-sig")
        marker = ("Workflow set must remain exact for installer source" if selected["name"] == "validate" else
                  "Unclassified external build input" if failed["id"] == 46499575697 else "Tracking log contains an ambiguous")
        require(marker in text, "Original failure cause missing")
        diagnostics, diagnostic_artifact = [], None
        if failed["id"] == 46496226308:
            source = failure / "artifacts/windows-x64-51-input-producer-mini/build-inputs"
            diagnostics = [retain(source / name, f"failed-runs/{failed['id']}/" + name)
                           for name in ("rejected-tracking-log.tlog", "rejected-tracking-log-path.txt")]
            groups = tracking_groups((source / "rejected-tracking-log.tlog").read_bytes())
            require(len(groups) == 1 and len(groups[0]["files"]) == 49, "Actual long-path regression sample differs")
            artifact = next(a for a in load(failure / "artifacts.json")["artifacts"] if a["name"] == "windows-x64-51-input-producer-mini")
            archive = file_record(repo, failure / (artifact["name"] + ".zip"))
            require("sha256:" + archive["sha256"] == artifact["digest"] and archive["bytes"] == artifact["size_in_bytes"],
                    "Original diagnostic artifact differs")
            with zipfile.ZipFile(repo / archive["path"]) as bundle:
                require(bundle.testzip() is None and bundle.read("build-inputs/rejected-tracking-log.tlog") ==
                        (source / "rejected-tracking-log.tlog").read_bytes(), "Original rejected tlog bytes differ")
            diagnostic_artifact = {"id": artifact["id"], "name": artifact["name"], "archive": archive}
        failures.append({"id": failed["id"], "sourceCommit": failed["head_sha"], "failedJob": selected["name"],
                         "files": failure_files, "diagnostics": diagnostics, "artifact": diagnostic_artifact})
    generator_paths = ["scripts/Measure-Windows51BuildInputEvidence.py", "scripts/Test-Windows51BuildInputEvidence.ps1", SCHEMA]
    generator_inputs = []
    for path in generator_paths:
        data = (repo / path).read_bytes().replace(b"\r\n", b"\n")
        generator_inputs.append({"path": path, "bytes": len(data), "sha256": digest(data)})
    record = {"$schema": Path(SCHEMA).name, "schemaVersion": 1, "status": "verified-hosted-msvc-input-retention-only",
              "openCvVersion": "5.1.0", "packageVersion": "5.1.0", "rid": "win-x64", "executedSourceCommit": run["head_sha"],
              "runId": run["id"], "metadata": metadata, "artifacts": artifact_records,
              "sourceInputs": [source_inputs[path] for path in sorted(source_inputs)], "generatorInputs": generator_inputs,
              "invariants": {"count": len(declarations), "names": declarations, "log": log_file},
              "variants": variants, "failedRuns": failures,
              "limits": LIMITS}
    (repo / RECORD).write_text(json.dumps(record, indent=2, ensure_ascii=False) + "\n", encoding="utf-8", newline="\n")
    print(json.dumps({"status": record["status"], "runId": run["id"], "invariants": len(declarations),
                      "variants": [{"profile": v["profile"], **v["summary"]} for v in variants]}))


if __name__ == "__main__":
    main()
