"""Collect and verify the separate Windows x64 hosted security rebuild receipt."""
import argparse
import copy
import hashlib
import importlib.util
import io
import json
import re
import subprocess
import zipfile
from pathlib import Path
from LibPng51DefaultHistory import projected as libpng_previous, matches as libpng_matches

PREFIX = "packaging/release/opencv-5.1.0-hosted-protobuf"
RECORD = PREFIX + "-evidence.json"
SCHEMA = PREFIX + "-evidence.schema.json"
RUN = 46587509889
COMMIT = "6bf8831720eb4839b47aeccb059e1fd8fd45a461"
WORKFLOW = ".github/workflows/windows-x64-51-build-inputs.yml"
LIMITS = dict.fromkeys(("allRidsRemediated", "historicalCandidatesRemediated",
                       "completeVulnerabilityReview", "finalReleaseSbomApproved",
                       "activeIdentityPromoted", "publicationAllowed",
                       "onnxExploitabilityDemonstrated", "finalLinkedMemberSelectionProven"), False)
TOOLS = sorted([SCHEMA, "scripts/Test-HostedProtobuf51Evidence.py",
                "scripts/Test-HostedProtobuf51Evidence.ps1", "scripts/Measure-Windows51BuildInputEvidence.py",
                "scripts/Invoke-ProtobufMessageSetProbe.py", "tools/ProtobufMessageSetProbe/Program.cpp"])
FIXED = {
    "extension_set_inl.h": "54935d04afab2bd448d8637447fbdf3443c60f48718fed9d27b6a82515ace69f",
    "wire_format.cc": "52d8c266a2e3e426b8afa15e7b26b36835eef730256026d0be2172dcbf6373a6",
    "wire_format_lite.h": "b0917bc93e9c7cbc2e6109a5f3f7891ec4f6825c5e893327539e3bb4bb5949d2",
}
spec = importlib.util.spec_from_file_location("hosted_input_audit", Path(__file__).with_name("Measure-Windows51BuildInputEvidence.py"))
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)
require = audit.require
sha = audit.digest


def row(data, path):
    return {"path": path, "bytes": len(data), "sha256": sha(data)}


def canonical(data):
    return data.replace(b"\r\n", b"\n")


def tool_rows(repo):
    return [row(canonical(libpng_previous(repo, p, (repo / p).read_bytes())), p) for p in TOOLS]


def unzip(data):
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        names = archive.namelist()
        require(archive.testzip() is None and len(names) == len(set(n.casefold() for n in names)), "ZIP CRC or duplicate path")
        require(all(not n.startswith("/") and not re.search(r"[:\\]|(?:^|/)\.\.(?:/|$)", n) for n in names), "Unsafe ZIP path")
        return {n: archive.read(n) for n in names if not n.endswith("/")}


def zip_bytes(files):
    output = io.BytesIO()
    with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for name, data in sorted(files.items()):
            entry = zipfile.ZipInfo(name, (2000, 1, 1, 0, 0, 0))
            entry.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(entry, data)
    return output.getvalue()


def measured(files, path, expected):
    data = files[path]
    require(len(data) == expected["bytes"] and sha(data) == expected["sha256"], "Retained byte binding differs: " + path)
    return data


def validate(record, repo, data, require_artifacts=False):
    require(record["schemaVersion"] == 1 and record["status"] == "verified-hosted-windows-x64-security-rebuild"
            and record["openCvVersion"] == record["packageVersion"] == "5.1.0" and record["rid"] == "win-x64"
            and record["runId"] == RUN and record["executedSourceCommit"] == COMMIT
            and record["limits"] == LIMITS and record["probeExecution"] == "local-windows-x64-on-retained-hosted-library",
            "Hosted security scope, identity or release boundary differs")
    require(record["sourceInputs"] == tool_rows(repo), "Verifier/probe source binding differs")
    require(record["evidenceArchive"] == row(data, PREFIX + "/evidence.zip"), "Retained archive differs")
    files = unzip(data)
    require(record["retainedFiles"] == [row(b, p) for p, b in sorted(files.items())], "Inner evidence inventory differs")
    read = lambda p: json.loads(files[p])
    run, jobs, artifacts = (read(p + ".json") for p in ("run", "jobs", "artifacts"))
    require(run["id"] == RUN and run["head_sha"] == COMMIT and run["head_branch"] == "opencv5.x"
            and run["path"] == WORKFLOW and run["event"] == "workflow_dispatch" and run["run_attempt"] == 1
            and run["repository"]["full_name"] == "guojin-yan/OpenCV-CSharp-API"
            and run["status"] == "completed" and run["conclusion"] == "success", "Successful exact manual run required")
    expected_jobs = {"validate", "produce (full)", "produce (mini)", "consume (full)", "consume (mini)"}
    require(jobs["total_count"] == 5 and {j["name"] for j in jobs["jobs"]} == expected_jobs
            and all(j["status"] == "completed" and j["conclusion"] == "success" and j["run_id"] == RUN
                    and j["head_sha"] == COMMIT for j in jobs["jobs"]), "All five same-source jobs must pass")
    declarations = re.findall(r'^\s+Name = "([^"\n]+)"\s*$', files["executed/scripts/Test-ProjectInvariants.ps1"].decode("utf-8-sig"), re.M)
    log = files["logs/validate.log"].decode("utf-8-sig")
    require(len(declarations) == record["invariantsPassed"] == 139
            and re.findall(r"Z ==> ([^\r\n]+)", log) == re.findall(r"Z <== ([^\r\n]+) passed", log) == declarations
            and "Project invariant guard suite passed. Guards run: 139." in log, "Hosted invariant execution/order differs")
    expected_artifacts = {f"windows-x64-51-input-{role}-{p}" for role in ("producer", "consumer") for p in ("full", "mini")}
    require(artifacts["total_count"] == 4 and {a["name"] for a in artifacts["artifacts"]} == expected_artifacts
            and {a["name"] for a in record["artifacts"]} == expected_artifacts, "Original artifact closure differs")
    for entry in record["artifacts"]:
        original = next(a for a in artifacts["artifacts"] if a["name"] == entry["name"])
        require(original["id"] == entry["id"] and original["size_in_bytes"] == entry["archive"]["bytes"]
                and original["digest"] == "sha256:" + entry["archive"]["sha256"]
                and original["workflow_run"]["id"] == RUN and original["workflow_run"]["head_sha"] == COMMIT,
                "GitHub artifact digest or run binding differs")
    require([p["profile"] for p in record["profiles"]] == ["full", "mini"], "Both independent profiles required")
    manifests = {}
    for profile in ("full", "mini"):
        base = profile + "/producer/"
        producer = read(base + "producer.json")
        inputs = read(base + "inputs.json")
        manifest = read(base + "build-inputs/manifest.json")
        manifests[profile] = manifest
        context = manifest["context"]
        retention = read(base + "build-inputs/retention.json")
        require(manifest["limits"] == retention["limits"] == audit.LIMITS
                and retention["status"] == "verified-input-retention-only" and retention["context"] == context,
                "Input retention scope differs")
        receipt = next(p for p in record["profiles"] if p["profile"] == profile)["snapshotAudit"]
        for key in ("files", "retainedFiles", "trackingLogs", "externalToolchainInputs"):
            require(receipt[key] == retention[key], "Complete snapshot audit counts differ")
        for r in (producer, inputs, context, read(profile + "/consumer/inputs.json"), read(profile + "/consumer/execution.json")):
            require(r["sourceCommit"] == COMMIT and r["runId"] == str(RUN) and r["profile"] == profile and r["rid"] == "win-x64", "Profile identity differs")
        require(producer["upstream"] == {"opencvCommit": "e4f78fbcf1a773fbed69e14500e8b734963eb585", "contribCommit": "b67a855188a3d683813731010f6d39ac614733a4"}
                and producer["ctestPassed"] == 3 and producer["abiFunctions"] == (2669 if profile == "full" else 527)
                and len(producer["nativeFiles"]) == (18 if profile == "full" else 7)
                and not producer["publicationAllowed"] and not producer["activeIdentityPromoted"], "Official native build scope differs")
        ctest = files[base + "wrapper-build.stdout.log"].decode("utf-8-sig")
        passed_tests = re.findall(r"(?m)^([1-3])/3 Test #\1: (JYPPX\.OpenCV\.\S+)[ \t]+\.+[ \t]+Passed[ \t]+[0-9.]+ sec[ \t]*\r?$", ctest)
        require(passed_tests == [("1", "JYPPX.OpenCV.NativeSmoke"), ("2", "JYPPX.OpenCV.NativeAbiGeneratedCheck"),
                                 ("3", "JYPPX.OpenCV.NativeAbiExportAudit")]
                and re.search(r"(?m)^100% tests passed(?:, 0 tests failed)? out of 3\r?$", ctest), "Actual native tests missing")
        require(inputs["sourceInputs"] == read(profile + "/consumer/inputs.json")["sourceInputs"], "Consumer source inputs differ")
        for r in inputs["sourceInputs"] + context["sourceInputs"]:
            raw = measured(files, "executed/" + r["path"], r)
            require(libpng_matches(repo, r["path"], raw), "Executed production input changed: " + r["path"])
        required_security_inputs = {"scripts/Apply-Protobuf51SecurityPatch.ps1", "packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch"}
        require(required_security_inputs <= {r["path"] for r in inputs["sourceInputs"]}, "Hosted producer omitted patch inputs")
        native = audit.unique(producer["nativeFiles"], "path")
        require(context["nativeFiles"] == producer["nativeFiles"] and context["packages"] == producer["packages"], "Build/package binding differs")
        require(len(context["nativeBindings"]) == len(native), "Native snapshot binding closure differs")
        retained = audit.unique(manifest["files"], "path")
        for binding in context["nativeBindings"]:
            for key in ("buildEntry", "packageEntry"):
                r = retained[binding[key].casefold()]
                require(r["retained"] and r["sha256"] == binding["sha256"] and r["bytes"] == binding["bytes"], "Built/packaged DLL mismatch")
            n = native[binding["packageEntry"].split("/")[-1].casefold()]
            require(n["sha256"] == binding["sha256"] and n["bytes"] == binding["bytes"], "Producer DLL mismatch")
        if profile == "mini":
            # The collector retains unbuilt CMake projects and license candidates too.
            # Only compiler/archive inputs establish a Protobuf build here.
            require(not any("roots/opencv/3rdparty/protobuf/src/" in r["path"].casefold()
                            or "/libprotobuf.tlog/" in r["path"].casefold()
                            or r["path"].casefold().endswith("libprotobuf.lib")
                            for r in manifest["files"]), "Mini unexpectedly built Protobuf")
            require("dnn" not in producer["modules"] and record["miniProtobufBuilt"] is False, "Mini Protobuf/DNN claim differs")
        execution = read(profile + "/consumer/execution.json")
        require((execution["nativeManagedExecutions"], execution["nativeAotPublishes"], execution["nativeAotExecutions"]) == (2, 1, 1), "Consumer execution coverage differs")
        measured(files, base + "producer.json", execution["producerManifest"])
        for mode in ("net8.0", "net10.0", "aot"):
            folder = profile + "/consumer/" + mode + "/"
            consumer = read(folder + "consumer.json")
            for key in ("sourceCommit", "runId", "profile", "rid", "nativeFiles", "publicationAllowed", "activeIdentityPromoted"):
                require(consumer[key] == producer[key], "Consumer/producer binding differs: " + key)
            require(consumer["mode"] == mode and consumer["exitCode"] == consumer["warningCount"] == 0, "Consumer failed or emitted warnings")
            if mode == "aot":
                require(all(consumer[k] is True for k in ("publishAot", "publishTrimmed", "publishSingleFile", "selfContained")), "AOT mode differs")
            published = audit.unique(consumer["publishedFiles"], "path")
            for name, n in native.items():
                require(name in published and published[name]["sha256"] == n["sha256"] and published[name]["bytes"] == n["bytes"], "Published DLL differs")
            for package in producer["packages"]:
                restored = [p for p in consumer["packageArchives"] if p["path"].split("/")[-1] == package["path"].lower()]
                require(len(restored) == 1 and restored[0]["sha256"] == package["sha256"] and restored[0]["bytes"] == package["bytes"], "Restored package differs")
            for key in ("stdout", "stderr"):
                measured(files, profile + "/consumer/" + consumer[key]["path"], consumer[key])
            output = files[folder + "execute.stdout.log"].decode("utf-8-sig")
            require(output.rstrip().endswith("HOSTED_WINDOWS_X64_51_SMOKE_OK") and "pngPixelsExact=true" in output
                    and "videoFrames=3" in output, "Actual PNG/MJPG smoke facts missing")
            for r in consumer["results"]:
                measured(files, folder + "results/" + r["path"], r)
    full = manifests["full"]
    inventory = audit.unique(full["files"], "path")
    library = inventory["roots/build/3rdparty/lib/release/libprotobuf.lib"]
    require(record["protobufLibrary"] == library and library["retained"], "Exact hosted Protobuf library binding differs")
    prefix = "roots/opencv/3rdparty/protobuf/src/"
    for name, expected in FIXED.items():
        path = prefix + "google/protobuf/" + name
        raw = measured(files, "snapshot/" + path, inventory[path])
        require(sha(canonical(raw)) == expected, "Hosted source is not the reviewed fix: " + name)
    logs = {}
    for path, raw in files.items():
        if path.startswith("snapshot/") and path.endswith(".tlog"):
            relative = path.removeprefix("snapshot/")
            measured(files, path, inventory[relative])
            logs[relative] = audit.tracking_groups(raw)
    observed = lambda suffix, key: {p.casefold() for n, groups in logs.items() if n.endswith(suffix) for g in groups for p in g[key]}
    compile_sources = observed("libprotobuf.tlog/cl.read.1.tlog", "primaries")
    compile_inputs = observed("libprotobuf.tlog/cl.read.1.tlog", "files")
    for name in FIXED:
        original = inventory[prefix + "google/protobuf/" + name]["originalPath"].casefold()
        require(original in (compile_sources if name.endswith(".cc") else compile_inputs), "Patched source missing from compiler tracking")
    require(library["originalPath"].casefold() in observed("libprotobuf.tlog/lib-link.write.1.tlog", "files")
            and library["originalPath"].casefold() in observed("opencv_dnn.tlog/link.read.1.tlog", "files"), "Hosted archive-to-DNN link input missing")
    dnn = next(b for b in full["context"]["nativeBindings"] if b["buildEntry"].lower().endswith("/opencv_dnn510.dll"))
    require(dnn["buildPath"].casefold() in observed("opencv_dnn.tlog/link.write.1.tlog", "files"), "DNN link output differs from packaged DLL")
    probe = read("probe/run.json")
    result = read("probe/probe.stdout.json")
    require(probe["platform"] == "windows-x64" and probe["expected"] == "fixed" and probe["compileExitCode"] == probe["probeExitCode"] == 0
            and probe["library"]["sha256"] == library["sha256"] and probe["library"]["bytes"] == library["bytes"]
            and probe["probe"] == result and result["protobufVersion"] == 3019001 and result["fixedBehaviorFailures"] == 0
            and len(result["rows"]) == record["fixedProbeCases"] == 18
            and all(r["parsed"] and r["matchesFixedBehavior"] and r["unknownFields"] == 1 for r in result["rows"]), "Exact hosted library did not pass fixed probe")
    require(result["rows"][-2]["inputBytes"] == 32902 and result["rows"][-2]["payloadBytes"] == 32768, "Amplification regression differs")
    measured(files, "probe/probe.exe", probe["binary"])
    require(probe["source"]["sha256"] == sha((repo / "tools/ProtobufMessageSetProbe/Program.cpp").read_bytes()), "Probe source differs")
    for r in probe["files"]:
        measured(files, "probe/" + re.split(r"[/\\]", r["path"])[-1], r)
    probe_headers = set()
    for r in probe["headers"]:
        suffix = re.split(r"[/\\]src[/\\]", r["path"], flags=re.I)[-1].replace("\\", "/").lower()
        path = prefix + suffix
        measured(files, "snapshot/" + path, r)
        require(r["sha256"] == inventory[path]["sha256"], "Probe header differs from hosted source")
        require(path not in probe_headers, "Duplicate probe header")
        probe_headers.add(path)
    require(probe_headers == {p for p, r in inventory.items() if p.startswith(prefix)
                              and p.endswith((".h", ".inc")) and r["retained"]}, "Probe header closure differs")
    if require_artifacts:
        root = repo / record["artifactRoot"]
        for entry in record["artifacts"]:
            archive = (repo / entry["archive"]["path"]).read_bytes()
            require(row(archive, entry["archive"]["path"]) == entry["archive"], "Original artifact bytes differ")
            original = unzip(archive)
            extracted = root / "artifacts" / entry["name"]
            require(all((extracted / p).read_bytes() == b for p, b in original.items()), "Extracted original artifact differs")
        for profile, receipt in zip(("full", "mini"), record["profiles"]):
            measured_summary = audit.audit_profile(root / "artifacts" / f"windows-x64-51-input-producer-{profile}", root / "artifacts" / f"windows-x64-51-input-consumer-{profile}", run, profile)
            require(receipt["snapshotAudit"] == measured_summary, "Original complete snapshot audit differs")


def collect(repo, root):
    files = {p + ".json": (root / (p + ".json")).read_bytes() for p in ("run", "jobs", "artifacts")}
    run = json.loads(files["run.json"])
    for job in json.loads(files["jobs.json"])["jobs"]:
        files["logs/" + job["name"].replace(" (", "-").replace(")", "") + ".log"] = (root / f"{job['id']}-job.log").read_bytes()
    profiles = []
    for profile in ("full", "mini"):
        producer = root / "artifacts" / f"windows-x64-51-input-producer-{profile}"
        consumer = root / "artifacts" / f"windows-x64-51-input-consumer-{profile}"
        profiles.append({"profile": profile, "snapshotAudit": audit.audit_profile(producer, consumer, run, profile)})
        for name in ("producer.json", "inputs.json", "build-plan.stdout.log", "wrapper-build.stdout.log", "pe-audit.stdout.log", "build-inputs/manifest.json", "build-inputs/retention.json"):
            files[profile + "/producer/" + name] = (producer / name).read_bytes()
        for name in ("inputs.json", "execution.json"):
            files[profile + "/consumer/" + name] = (consumer / name).read_bytes()
        for mode in ("net8.0", "net10.0", "aot"):
            for name in ("consumer.json", "execute.stdout.log", "execute.stderr.log"):
                files[profile + "/consumer/" + mode + "/" + name] = (consumer / mode / name).read_bytes()
            for p in (consumer / mode / "results").rglob("*"):
                if p.is_file():
                    files[profile + "/consumer/" + mode + "/results/" + p.relative_to(consumer / mode / "results").as_posix()] = p.read_bytes()
        manifest = json.loads(files[profile + "/producer/build-inputs/manifest.json"])
        inputs = json.loads(files[profile + "/producer/inputs.json"])
        for r in inputs["sourceInputs"] + manifest["context"]["sourceInputs"]:
            raw = subprocess.check_output(["git", "show", f"{COMMIT}:{r['path']}"], cwd=repo)
            require(row(raw, r["path"]) == r, "Executed Git blob differs")
            files["executed/" + r["path"]] = raw
        if profile == "full":
            library = next(r for r in manifest["files"] if r["path"].casefold() == "roots/build/3rdparty/lib/release/libprotobuf.lib")
            with zipfile.ZipFile(producer / "build-inputs/msvc-build-inputs.zip") as archive:
                for name in archive.namelist():
                    lower = name.lower()
                    if lower.startswith("roots/opencv/3rdparty/protobuf/src/") or (
                        ("libprotobuf.tlog/" in lower or "opencv_dnn.tlog/" in lower) and re.search(r"(?:cl|lib-link|link)\.(?:read|write)\.1\.tlog$", lower)):
                        files["snapshot/" + lower] = archive.read(name)
    for p in (root / "protobuf-probe").iterdir():
        if p.name in ("run.json", "compile.stdout.log", "compile.stderr.log", "probe.stdout.json", "probe.stderr.log", "probe.exe"):
            files["probe/" + p.name] = p.read_bytes()
    files["executed/scripts/Test-ProjectInvariants.ps1"] = subprocess.check_output(["git", "show", f"{COMMIT}:scripts/Test-ProjectInvariants.ps1"], cwd=repo)
    artifact_rows = []
    for a in sorted(json.loads(files["artifacts.json"])["artifacts"], key=lambda r: r["name"]):
        p = root / (a["name"] + ".zip")
        artifact_rows.append({"id": a["id"], "name": a["name"], "archive": row(p.read_bytes(), p.relative_to(repo).as_posix())})
    data = zip_bytes(files)
    record = {"$schema": Path(SCHEMA).name, "schemaVersion": 1, "status": "verified-hosted-windows-x64-security-rebuild",
              "openCvVersion": "5.1.0", "packageVersion": "5.1.0", "rid": "win-x64", "runId": RUN, "executedSourceCommit": COMMIT,
              "artifactRoot": root.relative_to(repo).as_posix(), "artifacts": artifact_rows, "profiles": profiles,
              "invariantsPassed": 139, "protobufLibrary": library, "miniProtobufBuilt": False, "fixedProbeCases": 18,
              "probeExecution": "local-windows-x64-on-retained-hosted-library", "limits": LIMITS,
              "sourceInputs": tool_rows(repo), "evidenceArchive": row(data, PREFIX + "/evidence.zip"),
              "retainedFiles": [row(b, p) for p, b in sorted(files.items())]}
    validate(record, repo, data, True)
    (repo / PREFIX).mkdir(parents=True, exist_ok=True)
    (repo / record["evidenceArchive"]["path"]).write_bytes(data)
    (repo / RECORD).write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8", newline="\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository-root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--collect", type=Path)
    parser.add_argument("--require-artifacts", action="store_true")
    args = parser.parse_args()
    repo = args.repository_root.resolve()
    if args.collect:
        collect(repo, args.collect.resolve())
    record = json.loads((repo / RECORD).read_bytes())
    data = (repo / record["evidenceArchive"]["path"]).read_bytes()
    validate(record, repo, data, args.require_artifacts)
    rejected = 0
    changes = [lambda r: r.update(runId=RUN - 1), lambda r: r.update(executedSourceCommit="0" * 40),
               lambda r: r.update(miniProtobufBuilt=True), lambda r: r.update(fixedProbeCases=17),
               lambda r: r["protobufLibrary"].update(sha256="0" * 64), lambda r: r["sourceInputs"].pop()]
    changes += [lambda r, k=k: r["limits"].update({k: True}) for k in LIMITS]
    for change in changes:
        fixture = copy.deepcopy(record)
        change(fixture)
        try:
            validate(fixture, repo, data)
        except ValueError:
            rejected += 1
        else:
            raise ValueError("Forged hosted completion accepted")
    nested = [
        ("run.json", lambda r: r.update(conclusion="failure")),
        ("full/producer/producer.json", lambda r: r["nativeFiles"][0].update(sha256="0" * 64)),
        ("full/consumer/net8.0/consumer.json", lambda r: r["packageArchives"][0].update(sha256="0" * 64)),
        ("full/consumer/net10.0/consumer.json", lambda r: next(p for p in r["publishedFiles"] if p["path"].lower() == "opencv_core510.dll").update(sha256="0" * 64)),
        ("probe/run.json", lambda r: r["library"].update(sha256="0" * 64)),
        ("probe/run.json", lambda r: r["headers"].pop()),
        ("probe/probe.stdout.json", lambda r: r.update(fixedBehaviorFailures=8)),
        ("full/producer/inputs.json", lambda r: r.update(sourceInputs=[p for p in r["sourceInputs"] if not p["path"].endswith("Apply-Protobuf51SecurityPatch.ps1")])),
        ("snapshot/roots/opencv/3rdparty/protobuf/src/google/protobuf/wire_format.cc", None),
    ]
    for path, change in nested:
        files = unzip(data)
        if change is None:
            reviewed = unzip((repo / "packaging/release/opencv-5.1.0-protobuf-security/source-review.zip").read_bytes())
            files[path] = reviewed["original/3rdparty/protobuf/src/google/protobuf/wire_format.cc"]
        else:
            payload = json.loads(files[path])
            change(payload)
            files[path] = json.dumps(payload).encode()
        changed = zip_bytes(files)
        fixture = copy.deepcopy(record)
        fixture["evidenceArchive"] = row(changed, fixture["evidenceArchive"]["path"])
        fixture["retainedFiles"] = [row(b, p) for p, b in sorted(files.items())]
        try:
            validate(fixture, repo, changed)
        except (ValueError, json.JSONDecodeError):
            rejected += 1
        else:
            raise ValueError("Inner evidence tampering accepted: " + path)
    print(f"HOSTED_PROTOBUF_51_EVIDENCE_OK run={RUN} profiles=2 native_ctest=6 package_consumers=6 fixed_probe_cases=18 mini_protobuf_built=false negatives={rejected} publication=false")


if __name__ == "__main__":
    main()
