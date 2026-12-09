"""Retain and independently verify the ARM64/x86 hosted 5.1 security rebuild."""
import argparse
import copy
import importlib.util
import io
import json
import ntpath
import os
import re
import struct
import subprocess
import zipfile
from pathlib import Path
from LibPng51DefaultHistory import projected as libpng_previous, matches as libpng_matches

spec = importlib.util.spec_from_file_location("retained_hosted", Path(__file__).with_name("Test-HostedProtobuf51Evidence.py"))
old = importlib.util.module_from_spec(spec)
spec.loader.exec_module(old)
require, sha, row, unzip, zip_bytes = old.require, old.sha, old.row, old.unzip, old.zip_bytes
PREFIX = "packaging/release/opencv-5.1.0-windows-security"
RECORD, SCHEMA = PREFIX + "-evidence.json", PREFIX + "-evidence.schema.json"
RUN = 46603369647
COMMIT = "3c559bf6ff20caec301545167e65c03d13079d1f"
WORKFLOW = ".github/workflows/windows-51-security-rebuild.yml"
VARIANTS = [("win-arm64", "full"), ("win-arm64", "mini"), ("win-x86", "full")]
LIMITS = dict.fromkeys(("allRidsRemediated", "historicalCandidatesRemediated", "completeThirdPartyReview",
                       "finalLinkedMemberSelectionProven", "finalReleaseSbomApproved", "activeIdentityPromoted", "publicationAllowed"), False)
TOOLS = sorted([SCHEMA, "scripts/Test-Windows51SecurityEvidence.py", "scripts/Test-Windows51SecurityEvidence.ps1",
                "scripts/Test-HostedProtobuf51Evidence.py", "scripts/Measure-Windows51BuildInputEvidence.py"])
EXECUTED_TOOLS = sorted([WORKFLOW, "scripts/Collect-Windows51SecurityBuild.ps1", "scripts/Windows51Security.Common.ps1",
                         "scripts/WindowsBuildInputRetention.Common.ps1", "scripts/Test-Windows51SecurityBuild.ps1",
                         "scripts/Apply-Protobuf51SecurityPatch.ps1", "tools/ProtobufMessageSetProbe/Program.cpp",
                         "packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch"])


def tool_rows(repo):
    return [row(old.canonical(libpng_previous(repo, p, (repo / p).read_bytes())), p) for p in TOOLS]


def measured(files, path, expected):
    b = files[path]
    require(len(b) == expected["bytes"] and sha(b) == expected["sha256"], "Retained bytes differ: " + path)
    return b


def pe_machine(b):
    require(len(b) >= 128 and b[:2] == b"MZ", "Invalid PE")
    at = struct.unpack_from("<I", b, 60)[0]
    require(64 <= at <= len(b) - 24 and b[at:at + 4] == b"PE\0\0", "Invalid PE header")
    return struct.unpack_from("<H", b, at + 4)[0]


def archive_machines(b):
    require(b.startswith(b"!<arch>\n"), "Expected actual COFF archive")
    at, machines = 8, []
    while at < len(b):
        header = b[at:at + 60]
        require(len(header) == 60 and header[-2:] == b"`\n", "Invalid archive member")
        size = int(header[48:58]); name = header[:16].rstrip()
        member = b[at + 60:at + 60 + size]
        require(len(member) == size, "Truncated archive")
        if name not in (b"/", b"//", b"/SYM64/"):
            require(len(member) >= 20, "Truncated COFF object")
            machines.append(struct.unpack_from("<H", member, 6 if member[:4] == b"\0\0\xff\xff" else 0)[0])
        at += 60 + size + (size % 2)
    require(at == len(b) and len(machines) > 20, "Incomplete Protobuf object archive")
    return machines


def fixed_probe(result):
    require(result["protobufVersion"] == 3019001 and result["fixedBehaviorFailures"] == 0 and len(result["rows"]) == 18
            and all(r["parsed"] is True and r["matchesFixedBehavior"] is True and r["unknownFields"] == 1 for r in result["rows"])
            and result["rows"][-2]["inputBytes"] == 32902 and result["rows"][-2]["payloadBytes"] == 32768,
            "Actual fixed MessageSet execution differs")


def identity(r, rid, profile, preview=True):
    require(r["rid"] == rid and r["profile"] == profile and r["sourceCommit"] == COMMIT and r["runId"] == str(RUN), "Source/run/variant differs")
    if "publicationAllowed" in r: require(r["publicationAllowed"] is False, "Unexpected publication permission")
    if "activeIdentityPromoted" in r: require(r["activeIdentityPromoted"] is False, "Unexpected active identity promotion")
    if preview:
        require(r["status"] == "verified-hosted-preview-only" and r["publicationAllowed"] is False and r["activeIdentityPromoted"] is False, "Preview boundary differs")


def snapshot(build, archive, rid, profile, repo):
    identity(build, rid, profile, False)
    require(build["schemaVersion"] == 1 and build["status"] == "verified-hosted-security-build-only" and
            build["cve"] == "CVE-2022-1941" and build["openCvVersion"] == "5.1.0" and build["hosted"] is True and build["limits"] == LIMITS,
            "Security snapshot scope differs")
    require(build["archive"] == row(archive, "inputs.zip"), "Security snapshot ZIP differs")
    inner = unzip(archive)
    with zipfile.ZipFile(io.BytesIO(archive)) as z:
        require(all(e.date_time == (2000, 1, 1, 0, 0, 0) for e in z.infolist()), "Security snapshot timestamp drift")
    require(sorted(build["files"], key=lambda r: r["path"]) == [row(b, p) for p, b in sorted(inner.items())], "Security snapshot inventory differs")
    patch = build["sourcePatch"]
    require(patch["CheckOnly"] is True and patch["Cve"] == "CVE-2022-1941" and
            patch["Sha256"] == "db231c523bea3fa5e79e8739a796d78fb42ed4b60a1ae60ed483f63229cf41f2" and len(patch["Targets"]) == 3, "Reviewed patch differs")
    for name, expected in old.FIXED.items():
        path = "3rdparty/protobuf/src/google/protobuf/" + name
        b = inner["source/" + path]
        require(sha(old.canonical(b)) == expected and len([r for r in patch["Targets"] if r["Path"] == path and r["Sha256"] == sha(b)]) == 1, "Unfixed Protobuf source")
    require(sorted(r["path"] for r in build["sourceInputs"]) == EXECUTED_TOOLS, "Executed security tool closure differs")
    for r in build["sourceInputs"]:
        b = measured(inner, "executed/" + r["path"], r)
        require(old.canonical(b) == old.canonical((repo / r["path"]).read_bytes()), "Security tool source drift")
    if profile == "mini":
        require(build["protobufBuilt"] is False and build["probe"] is None and "library/libprotobuf.lib" not in inner
                and not any("libprotobuf.tlog/" in p.casefold() for p in inner), "Mini unexpectedly built Protobuf")
        return {"retainedFiles": len(inner), "protobufObjects": 0, "probeCases": 0}
    probe = build["probe"]
    machine = 0xaa64 if rid == "win-arm64" else 0x014c
    machines = archive_machines(measured(inner, "library/libprotobuf.lib", probe["library"]))
    require(set(machines) == {machine} and build["protobufBuilt"] is True, "Actual Protobuf object architecture differs")
    binary = measured(inner, "probe/probe.exe", probe["binary"])
    require(pe_machine(binary) == machine and probe["compileExitCode"] == probe["executeExitCode"] == 0 and
            probe["timeoutSeconds"] == 15 and probe["addressSpaceLimitBytes"] is None, "Probe architecture/execution differs")
    fixed_probe(probe["result"])
    require(json.loads(inner["probe/execute.stdout.log"]) == probe["result"] and not inner["probe/execute.stderr.log"], "Raw probe result differs")
    require(probe["compiler"]["path"] == build["host"]["compiler"] and probe["compileCommand"][0] == probe["compiler"]["path"]
            and probe["libraryBuildPath"] in probe["compileCommand"] and
            all(flag in probe["compileCommand"] for flag in ("/MD", "/O2", "/DNDEBUG", "/std:c++17")), "Actual probe compile inputs differ")
    require(probe["source"] == row(inner["executed/tools/ProtobufMessageSetProbe/Program.cpp"], "tools/ProtobufMessageSetProbe/Program.cpp"), "Probe source differs")
    logs = {p.casefold(): (old.audit.tracking_groups(b) if b else []) for p, b in inner.items()
            if p.startswith("tracking/") and re.search(r"(?:^|/)(?:cl|lib-link|link)\.(?:read|write)\.\d+\.tlog$", p, re.I)}
    def observed(suffix, keys):
        return {ntpath.normpath(p).casefold() for n, groups in logs.items() if n.endswith(suffix)
                for g in groups for k in keys for p in g[k]}
    sources = observed("libprotobuf.tlog/cl.read.1.tlog", ("primaries", "files"))
    require(all(ntpath.join(build["sourceRoot"], "3rdparty/protobuf/src/google/protobuf/" + n).casefold().replace("/", "\\") in sources for n in old.FIXED), "Fixed sources absent from compiler tracking")
    lib = ntpath.normpath(probe["libraryBuildPath"]).casefold()
    dnn = [r for r in build["nativeBindings"] if ntpath.basename(r["buildPath"]).lower() == "opencv_dnn510.dll"]
    require(len(dnn) == 1 and lib in observed("libprotobuf.tlog/lib-link.write.1.tlog", ("files",)) and
            lib in observed("opencv_dnn.tlog/link.read.1.tlog", ("files",)) and
            ntpath.normpath(dnn[0]["buildPath"]).casefold() in observed("opencv_dnn.tlog/link.write.1.tlog", ("files",)), "Actual archive-to-DNN chain differs")
    return {"retainedFiles": len(inner), "protobufObjects": len(machines), "probeCases": 18}


def validate(record, repo, data, require_artifacts=False):
    require(record["schemaVersion"] == 1 and record["status"] == "verified-hosted-windows-arm64-x86-security-rebuild" and
            record["openCvVersion"] == record["packageVersion"] == "5.1.0" and record["runId"] == RUN and
            record["executedSourceCommit"] == COMMIT and record["limits"] == LIMITS and
            record["coverage"] == {"nativeCtests": 9, "packageConsumers": 8, "producerProbeCases": 36, "freshProbeCases": 36, "nativeDlls": 43, "managedFrameworks": 15}, "Hosted security scope differs")
    require(record["sourceInputs"] == tool_rows(repo) and record["evidenceArchive"] == row(data, PREFIX + "/evidence.zip"), "Verifier/archive binding differs")
    files = unzip(data)
    require(record["retainedFiles"] == [row(b, p) for p, b in sorted(files.items())], "Retained inventory differs")
    read = lambda p: json.loads(files[p])
    run, jobs, artifacts = (read(p + ".json") for p in ("run", "jobs", "artifacts"))
    require(run["id"] == RUN and run["head_sha"] == COMMIT and run["head_branch"] == "opencv5.x" and run["path"] == WORKFLOW and
            run["event"] == "workflow_dispatch" and run["run_attempt"] == 1 and run["status"] == "completed" and run["conclusion"] == "success" and
            run["repository"]["full_name"] == "guojin-yan/OpenCV-CSharp-API", "Successful exact manual run required")
    names = {"validate"} | {f"{phase} ({rid}, {profile})" for rid, profile in VARIANTS for phase in ("produce", "consume")}
    require(jobs["total_count"] == len(jobs["jobs"]) == 7 and {j["name"] for j in jobs["jobs"]} == names and
            all(j["status"] == "completed" and j["conclusion"] == "success" and j["run_id"] == RUN and j["head_sha"] == COMMIT for j in jobs["jobs"]), "All seven jobs must pass")
    declarations = re.findall(r'^\s+Name = "([^"\n]+)"\s*$', files["executed/scripts/Test-ProjectInvariants.ps1"].decode("utf-8-sig"), re.M)
    log = files["logs/validate.log"].decode("utf-8-sig")
    require(len(declarations) == record["invariantsPassed"] == 141 and re.findall(r"Z ==> ([^\r\n]+)", log) ==
            re.findall(r"Z <== ([^\r\n]+) passed", log) == declarations and "Project invariant guard suite passed. Guards run: 141." in log, "Full invariant execution/order differs")
    expected_artifacts = {f"windows-51-security-{phase}-{rid}-{profile}" for rid, profile in VARIANTS for phase in ("producer", "consumer")}
    require(artifacts["total_count"] == len(artifacts["artifacts"]) == len(record["artifacts"]) == 6 and
            {a["name"] for a in artifacts["artifacts"]} == {a["name"] for a in record["artifacts"]} == expected_artifacts, "Artifact closure differs")
    for a in record["artifacts"]:
        original = next(r for r in artifacts["artifacts"] if r["name"] == a["name"])
        require(original["id"] == a["id"] and original["size_in_bytes"] == a["archive"]["bytes"] and original["digest"] == "sha256:" + a["archive"]["sha256"]
                and original["workflow_run"]["id"] == RUN and original["workflow_run"]["head_sha"] == COMMIT, "GitHub original artifact binding differs")
    require([(r["rid"], r["profile"]) for r in record["variants"]] == VARIANTS, "Variant inventory differs")
    for rid, profile in VARIANTS:
        base = rid + "/" + profile + "/"
        producer, inputs, consumer_inputs, execution = (read(base + p) for p in ("producer/producer.json", "producer/inputs.json", "consumer/inputs.json", "consumer/execution.json"))
        for r in (producer, inputs, consumer_inputs, execution): identity(r, rid, profile, "status" in r)
        require(producer["upstream"] == {"opencvCommit": "e4f78fbcf1a773fbed69e14500e8b734963eb585", "contribCommit": "b67a855188a3d683813731010f6d39ac614733a4"} and
                producer["ctestPassed"] == 3 and producer["abiFunctions"] == (2669 if profile == "full" else 527) and
                len(producer["nativeFiles"]) == (18 if profile == "full" else 7) and len(producer["packages"]) == 2 and
                producer["contribUsed"] == (profile == "full") and producer["legacyMlasPatchApplied"] is False, "Official build facts differ")
        for host in (inputs["host"], consumer_inputs["host"]):
            arm = rid == "win-arm64"
            require(host["processArchitecture"] == host["osArchitecture"] == ("Arm64" if arm else "X64") and
                    host["runnerArch"] == ("ARM64" if arm else "X64") and host["cpuArchitecture"] == (12 if arm else 9) and
                    host["compilerPeMachine"] == (0xaa64 if arm else 0x8664) and
                    re.search(r"[\\/]Hostarm64[\\/]arm64[\\/]cl\.exe$" if arm else r"[\\/]Hostx64[\\/]x86[\\/]cl\.exe$", host["compiler"], re.I), "Compiler/runner architecture differs")
        ctest = files[base + "producer/wrapper-build.stdout.log"].decode("utf-8-sig")
        require(re.findall(r"(?m)^([1-3])/3 Test #\1: (JYPPX\.OpenCV\.\S+)[ \t]+\.+[ \t]+Passed[ \t]+[0-9.]+ sec[ \t]*\r?$", ctest) ==
                [("1", "JYPPX.OpenCV.NativeSmoke"), ("2", "JYPPX.OpenCV.NativeAbiGeneratedCheck"), ("3", "JYPPX.OpenCV.NativeAbiExportAudit")] and
                re.search(r"(?m)^100% tests passed(?:, 0 tests failed)? out of 3\r?$", ctest), "Native CTests missing")
        require(inputs["sourceInputs"] == consumer_inputs["sourceInputs"] and
                {"scripts/Apply-Protobuf51SecurityPatch.ps1", "packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch"} <= {r["path"] for r in inputs["sourceInputs"]}, "Producer source/patch inputs differ")
        for r in inputs["sourceInputs"]:
            b = measured(files, "executed/" + r["path"], r)
            require(libpng_matches(repo, r["path"], b), "Executed producer input drift")
        build = read(base + "producer/security/build.json")
        measured(files, base + "producer/producer.json", build["producer"])
        require(build["packages"] == producer["packages"] and build["nativeFiles"] == producer["nativeFiles"], "Security package binding differs")
        native = old.audit.unique(producer["nativeFiles"], "path")
        require(len(build["nativeBindings"]) == len(native), "Native build/package closure differs")
        for binding in build["nativeBindings"]:
            n = native[ntpath.basename(binding["packagePath"]).casefold()]
            require(ntpath.basename(binding["buildPath"]).casefold() == n["path"].casefold() and
                    (binding["bytes"], binding["sha256"]) == (n["bytes"], n["sha256"]), "Built native DLL binding differs")
        summary = snapshot(build, files[base + "producer/security/inputs.zip"], rid, profile, repo)
        require(next(r for r in record["variants"] if (r["rid"], r["profile"]) == (rid, profile))["securitySnapshot"] == summary, "Snapshot measurements differ")
        replay = read(base + "consumer/security/consumer.json")
        identity(replay, rid, profile, False)
        require(replay["status"] == "verified-fresh-hosted-security-consumer" and replay["publicationAllowed"] is False and
                replay["producerSha256"] == sha(files[base + "producer/producer.json"]) and replay["securityBuildSha256"] == sha(files[base + "producer/security/build.json"]) and
                replay["probeCases"] == (18 if profile == "full" else 0), "Fresh security receipt differs")
        if profile == "full":
            require(sha(files[base + "consumer/security/probe.exe"]) == build["probe"]["binary"]["sha256"] and
                    json.loads(files[base + "consumer/security/execute.stdout.log"]) == build["probe"]["result"] and not files[base + "consumer/security/execute.stderr.log"], "Fresh exact-binary probe differs")
        else:
            require("dnn" not in producer["modules"], "Mini unexpectedly contains DNN")
        measured(files, base + "producer/producer.json", execution["producerManifest"])
        require((execution["nativeManagedExecutions"], execution["nativeAotPublishes"], execution["nativeAotExecutions"]) == (2, 1 if rid == "win-arm64" else 0, 1 if rid == "win-arm64" else 0), "Fresh package consumer count differs")
        for mode in (("net8.0", "net10.0", "aot") if rid == "win-arm64" else ("net8.0", "net10.0")):
            folder = base + "consumer/" + mode + "/"
            c = read(folder + "consumer.json"); identity(c, rid, profile)
            require(c["mode"] == mode and c["nativeFiles"] == producer["nativeFiles"] and c["exitCode"] == c["warningCount"] == 0, "Package consumer failed")
            require(all(c[k] == (mode == "aot") for k in ("publishAot", "publishTrimmed", "publishSingleFile")) and
                    c["selfContained"] == (mode == "aot" or rid == "win-x86"), "Publish mode differs")
            published = old.audit.unique(c["publishedFiles"], "path")
            require(all(published[n]["sha256"] == r["sha256"] and published[n]["bytes"] == r["bytes"] for n, r in native.items()), "Published DLL differs")
            for p in producer["packages"]:
                matches = [r for r in c["packageArchives"] if r["path"].split("/")[-1] == p["path"].lower()]
                require(len(matches) == 1 and matches[0]["sha256"] == p["sha256"] and matches[0]["bytes"] == p["bytes"], "Restored package differs")
            for k in ("stdout", "stderr"): measured(files, base + "consumer/" + c[k]["path"], c[k])
            output = files[folder + "execute.stdout.log"].decode("utf-8-sig")
            marker = "HOSTED_WINDOWS_ARM64_51_SMOKE_OK" if rid == "win-arm64" else "HOSTED_WINDOWS_X86_51_SMOKE_OK"
            require(output.rstrip().endswith(marker) and all(v in output.splitlines() for v in ("pngPixelsExact=true", "videoFrames=3", "videoEof=true", "dnnInferenceCount=" + ("2" if profile == "full" else "0"))), "Actual media/DNN execution missing")
            loaded = [ntpath.basename(line.split("=", 1)[1]).casefold() for line in output.splitlines() if line.startswith("nativeLoaded=")]
            require(len(loaded) == len(set(loaded)) == len(native) and set(loaded) == set(native), "Actually loaded DLL closure differs")
            require(all(value in output.splitlines() for value in ("dynamicCodeSupported=" + str(mode != "aot").lower(),
                                                                  "dynamicCodeCompiled=" + str(mode != "aot").lower(),
                                                                  "externalClrLoaded=" + str(mode != "aot").lower())), "Actual AOT/CLR execution mode differs")
            for phase in ("restore", "publish"):
                combined = files[folder + phase + ".stdout.log"] + files[folder + phase + ".stderr.log"]
                require(not re.search(rb"(?im)(?:\bwarning\s+(?:[A-Z]+[0-9]+\s*:|:)|\b[1-9][0-9]* Warning\(s\))", combined), "Restore/publish warning in raw logs")
            if rid == "win-x86": require(all(v in output.splitlines() for v in ("wow64=true", "pointerBits=32", "architecture=X86", "processMachine=0x014c", "nativeMachine=0x8664")), "WoW64 execution missing")
            for r in c["results"]: measured(files, folder + "results/" + r["path"], r)
    if require_artifacts: audit_originals(record, repo, files)


def audit_originals(record, repo, files):
    def read_original(path):
        return (Path('\\\\?\\' + str(path.resolve())) if os.name == 'nt' else path).read_bytes()
    root = repo / record["artifactRoot"]
    for a in record["artifacts"]:
        b = (repo / a["archive"]["path"]).read_bytes()
        require(row(b, a["archive"]["path"]) == a["archive"], "Original downloaded ZIP differs")
        original = unzip(b); directory = root / "artifacts" / a["name"]
        require(all(read_original(directory / p) == raw for p, raw in original.items()), "Original ZIP extraction differs")
    for rid, profile in VARIANTS:
        base = rid + "/" + profile + "/"
        producer = json.loads(files[base + "producer/producer.json"])
        pd = root / "artifacts" / f"windows-51-security-producer-{rid}-{profile}"
        cd = root / "artifacts" / f"windows-51-security-consumer-{rid}-{profile}" / "windows-security-consumer"
        for package in producer["packages"]:
            b = (pd / "packages" / package["path"]).read_bytes()
            require(len(b) == package["bytes"] and sha(b) == package["sha256"], "Actual package bytes differ")
            payload = unzip(b)
            if package["path"].startswith("JYPPX.OpenCV.CSharp.API."):
                require(len({p.split("/")[1] for p in payload if p.startswith("lib/") and p.endswith(".dll")}) == 15, "Managed TFM closure differs")
            else:
                native = {p.rsplit("/", 1)[-1]: raw for p, raw in payload.items() if p.startswith(f"runtimes/{rid}/native/")}
                require(set(native) == {r["path"] for r in producer["nativeFiles"]}, "Runtime package native closure differs")
                for r in producer["nativeFiles"]:
                    require(len(native[r["path"]]) == r["bytes"] and sha(native[r["path"]]) == r["sha256"] and
                            pe_machine(native[r["path"]]) == (0xaa64 if rid == "win-arm64" else 0x014c), "Actual packaged DLL bytes/architecture differ")
        for mode in (("net8.0", "net10.0", "aot") if rid == "win-arm64" else ("net8.0", "net10.0")):
            c = json.loads(files[base + "consumer/" + mode + "/consumer.json"])
            for r in c["publishedFiles"]:
                raw = (cd / mode / "publish" / r["path"]).read_bytes()
                require(len(raw) == r["bytes"] and sha(raw) == r["sha256"], "Actual published file differs")


def collect(repo, root):
    files = {p + ".json": (root / (p + ".json")).read_bytes() for p in ("run", "jobs", "artifacts")}
    for j in json.loads(files["jobs.json"])["jobs"]:
        files["logs/" + j["name"] + ".log"] = (root / f"{j['id']}-job.log").read_bytes()
    variants = []
    for rid, profile in VARIANTS:
        base = rid + "/" + profile + "/"
        pd = root / "artifacts" / f"windows-51-security-producer-{rid}-{profile}"
        artifact = root / "artifacts" / f"windows-51-security-consumer-{rid}-{profile}"
        cd = artifact / "windows-security-consumer"
        for name in ("producer.json", "inputs.json", "wrapper-build.stdout.log", "pe-audit.stdout.log", "build-plan.stdout.log"):
            files[base + "producer/" + name] = (pd / name).read_bytes()
        for name in ("build.json", "inputs.zip"):
            files[base + "producer/security/" + name] = (pd / "security" / name).read_bytes()
        for name in ("inputs.json", "execution.json"):
            files[base + "consumer/" + name] = (cd / name).read_bytes()
        for p in (artifact / "windows-security-replay").iterdir():
            if p.is_file():
                require((cd / "security" / p.name).read_bytes() == p.read_bytes(), "Uploaded replay copies differ")
                files[base + "consumer/security/" + p.name] = p.read_bytes()
        for mode in (("net8.0", "net10.0", "aot") if rid == "win-arm64" else ("net8.0", "net10.0")):
            for name in ("consumer.json", "restore.stdout.log", "restore.stderr.log", "publish.stdout.log", "publish.stderr.log", "execute.stdout.log", "execute.stderr.log"):
                files[base + "consumer/" + mode + "/" + name] = (cd / mode / name).read_bytes()
            for p in (cd / mode / "results").rglob("*"):
                if p.is_file(): files[base + "consumer/" + mode + "/results/" + p.relative_to(cd / mode / "results").as_posix()] = p.read_bytes()
        inputs = json.loads(files[base + "producer/inputs.json"])
        build = json.loads(files[base + "producer/security/build.json"])
        for r in inputs["sourceInputs"] + build["sourceInputs"]:
            b = subprocess.check_output(["git", "show", COMMIT + ":" + r["path"]], cwd=repo)
            require(row(b, r["path"]) == r, "Executed Git source blob differs")
            files["executed/" + r["path"]] = b
        variants.append({"rid": rid, "profile": profile, "securitySnapshot": snapshot(build, files[base + "producer/security/inputs.zip"], rid, profile, repo)})
    files["executed/scripts/Test-ProjectInvariants.ps1"] = subprocess.check_output(["git", "show", COMMIT + ":scripts/Test-ProjectInvariants.ps1"], cwd=repo)
    artifacts = [{"id": a["id"], "name": a["name"], "archive": row((root / (a["name"] + ".zip")).read_bytes(), (root / (a["name"] + ".zip")).relative_to(repo).as_posix())}
                 for a in sorted(json.loads(files["artifacts.json"])["artifacts"], key=lambda a: a["name"])]
    data = zip_bytes(files)
    record = {"$schema": Path(SCHEMA).name, "schemaVersion": 1, "status": "verified-hosted-windows-arm64-x86-security-rebuild",
              "openCvVersion": "5.1.0", "packageVersion": "5.1.0", "runId": RUN, "executedSourceCommit": COMMIT, "invariantsPassed": 141,
              "artifactRoot": root.relative_to(repo).as_posix(), "artifacts": artifacts, "variants": variants, "limits": LIMITS,
              "coverage": {"nativeCtests": 9, "packageConsumers": 8, "producerProbeCases": 36, "freshProbeCases": 36, "nativeDlls": 43, "managedFrameworks": 15},
              "sourceInputs": tool_rows(repo), "evidenceArchive": row(data, PREFIX + "/evidence.zip"), "retainedFiles": [row(b, p) for p, b in sorted(files.items())]}
    validate(record, repo, data, True)
    (repo / PREFIX).mkdir(parents=True, exist_ok=True)
    (repo / record["evidenceArchive"]["path"]).write_bytes(data)
    (repo / RECORD).write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8", newline="\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository-root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--collect", type=Path)
    parser.add_argument("--require-artifacts", action="store_true")
    args = parser.parse_args(); repo = args.repository_root.resolve()
    if args.collect: collect(repo, args.collect.resolve())
    record = json.loads((repo / RECORD).read_bytes()); data = (repo / record["evidenceArchive"]["path"]).read_bytes()
    validate(record, repo, data, args.require_artifacts)
    rejected = 0
    for mutate in [lambda r: r.update(runId=RUN - 1), lambda r: r.update(executedSourceCommit="0" * 40),
                   lambda r: r["coverage"].update(freshProbeCases=0), lambda r: r["sourceInputs"].pop()] + [lambda r, k=k: r["limits"].update({k: True}) for k in LIMITS]:
        fixture = copy.deepcopy(record); mutate(fixture)
        try: validate(fixture, repo, data)
        except ValueError: rejected += 1
        else: raise ValueError("Forged security completion accepted")
    for path, mutate in [("run.json", lambda r: r.update(conclusion="failure")),
                         ("win-arm64/full/consumer/security/consumer.json", lambda r: r.update(probeCases=0)),
                         ("win-x86/full/consumer/net8.0/consumer.json", lambda r: r["packageArchives"][0].update(sha256="0" * 64)),
                         ("win-arm64/full/consumer/aot/consumer.json", lambda r: r.update(publishAot=False)),
                         ("win-arm64/mini/producer/security/build.json", lambda r: r.update(protobufBuilt=True)),
                         ("win-x86/full/producer/security/build.json", lambda r: r["probe"].update(executeExitCode=1))]:
        files = unzip(data); value = json.loads(files[path]); mutate(value); files[path] = json.dumps(value).encode()
        changed = zip_bytes(files); fixture = copy.deepcopy(record)
        fixture["evidenceArchive"] = row(changed, fixture["evidenceArchive"]["path"]); fixture["retainedFiles"] = [row(b, p) for p, b in sorted(files.items())]
        try: validate(fixture, repo, changed)
        except ValueError: rejected += 1
        else: raise ValueError("Forged inner security evidence accepted: " + path)
    # Repair both ZIP inventories and the fresh receipt after mutation so the
    # source/COFF/PE/compile-chain checks, rather than outer hashes, reject it.
    for kind in ("original-source", "foreign-library", "foreign-probe", "missing-link-input"):
        files = unzip(data); base = "win-x86/full/"; path = base + "producer/security/build.json"
        build = json.loads(files[path]); inner = unzip(files[base + "producer/security/inputs.zip"])
        if kind == "original-source":
            source = "3rdparty/protobuf/src/google/protobuf/wire_format.cc"
            review = unzip((repo / "packaging/release/opencv-5.1.0-protobuf-security/source-review.zip").read_bytes())
            inner["source/" + source] = review["original/" + source]
            next(r for r in build["sourcePatch"]["Targets"] if r["Path"] == source)["Sha256"] = sha(inner["source/" + source])
        elif kind == "foreign-library":
            b = bytearray(inner["library/libprotobuf.lib"]); at = 8
            while b[at:at + 16].rstrip() in (b"/", b"//", b"/SYM64/"):
                size = int(b[at + 48:at + 58]); at += 60 + size + size % 2
            machine_at = at + 60 + (6 if b[at + 60:at + 64] == b"\0\0\xff\xff" else 0)
            struct.pack_into("<H", b, machine_at, 0x8664)
            inner["library/libprotobuf.lib"] = bytes(b)
            build["probe"]["library"] = row(bytes(b), "library/libprotobuf.lib")
        elif kind == "foreign-probe":
            b = bytearray(inner["probe/probe.exe"]); at = struct.unpack_from("<I", b, 60)[0]
            struct.pack_into("<H", b, at + 4, 0x8664); inner["probe/probe.exe"] = bytes(b)
            build["probe"]["binary"] = row(bytes(b), "probe/probe.exe")
        else:
            p = next(p for p in inner if p.lower().endswith("opencv_dnn.tlog/link.read.1.tlog"))
            text, count = re.subn(re.escape(build["probe"]["libraryBuildPath"]), lambda m: m[0] + ".MISSING", inner[p].decode("utf-16"), flags=re.I)
            require(count > 0, "Missing library input in negative fixture")
            inner[p] = text.encode("utf-16")
        archive = zip_bytes(inner); build["archive"] = row(archive, "inputs.zip")
        build["files"] = [row(b, p) for p, b in sorted(inner.items())]
        files[base + "producer/security/inputs.zip"] = archive; files[path] = json.dumps(build).encode()
        receipt_path = base + "consumer/security/consumer.json"; receipt = json.loads(files[receipt_path])
        receipt["securityBuildSha256"] = sha(files[path]); files[receipt_path] = json.dumps(receipt).encode()
        changed = zip_bytes(files); fixture = copy.deepcopy(record)
        fixture["evidenceArchive"] = row(changed, fixture["evidenceArchive"]["path"]); fixture["retainedFiles"] = [row(b, p) for p, b in sorted(files.items())]
        try: validate(fixture, repo, changed)
        except ValueError: rejected += 1
        else: raise ValueError("Rehashed security tampering accepted: " + kind)
    print(f"WINDOWS_51_SECURITY_EVIDENCE_OK run={RUN} profiles=3 native_ctest=9 package_consumers=8 producer_probe_cases=36 fresh_probe_cases=36 negatives={rejected} publication=false")


if __name__ == "__main__":
    main()
