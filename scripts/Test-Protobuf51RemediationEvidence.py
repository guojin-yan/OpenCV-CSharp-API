"""Verify dedicated security rebuild candidates without clearing other release gates."""
import argparse
import copy
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET
import zipfile


def load(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


m = load("Measure-Protobuf51RemediationEvidence")
pack = load("New-Protobuf51SecurityCandidates")


def require(value, message):
    if not value:
        raise ValueError(message)


def unzip(data):
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        names = archive.namelist()
        require(archive.testzip() is None and len(names) == len(set(names)), "Retained ZIP CRC/closure drift")
        require(all(not n.startswith("/") and not re.search(r"[:\\]|(?:^|/)\.\.(?:/|$)", n) for n in names), "Unsafe ZIP path")
        return {n: archive.read(n) for n in names}


def validate(record, repo, resources, artifacts=False):
    require(record["schemaVersion"] == 1 and record["status"] == "verified-local-security-rebuild-candidates"
            and record["openCvVersion"] == "5.1.0" and record["cve"] == "CVE-2022-1941" and record["limits"] == m.LIMITS, "Remediation scope or release boundary drift")
    require(record["sourceInputs"] == [m.row(repo / p, p, True) for p in m.TOOLS], "Remediation tooling binding drift")
    require(record["references"] == [m.row(repo / p, p) for p in m.REFS], "Prior evidence binding drift")
    names = sorted(m.PREFIX + "/" + p + "-" + kind + ".zip" for p in ("windows", "linux") for kind in ("build", "consumers"))
    require([r["path"] for r in record["retainedFiles"]] == names, "Retained archive closure drift")
    for row in record["retainedFiles"]:
        data = resources[row["path"]]
        require(m.sha(data) == row["sha256"] and len(data) == row["bytes"], "Retained bytes drift")
    require([p["id"] for p in record["platforms"]] == ["windows", "linux"], "Both actual platforms are required")
    reviewed = unzip((repo / "packaging/release/opencv-5.1.0-protobuf-security/source-review.zip").read_bytes())
    original_patch = (repo / "packaging/release/opencv-5.1.0-protobuf-security/api/upstream-message-set-fix.patch").read_bytes()
    require((repo / "packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch").read_bytes() == original_patch, "Patch differs from reviewed upstream changes")
    for platform in record["platforms"]:
        name = platform["id"]
        windows = name == "windows"
        require(platform["rid"] == ("win-x64" if windows else "ubuntu.22.04-x64") and platform["consumerRuns"] == 4
                and platform["nativeCtestPassed"] == 6 and platform["fixedProbeCases"] == 18, "Measured platform coverage drift")
        build_files = unzip(resources[platform["buildArchive"]])
        consumer_files = unzip(resources[platform["consumerArchive"]])
        build = json.loads(build_files["build.json"])
        inputs = unzip(build_files["executed-inputs.zip"])
        require(m.sha(build_files["executed-inputs.zip"]) == build["executedInputArchive"]["sha256"], "Original executed archive binding drift")
        require(build["status"] == "verified-local-security-rebuild" and build["rid"] == platform["rid"] and build["execution"] == "local"
                and build["upstreamCommit"] == "e4f78fbcf1a773fbed69e14500e8b734963eb585"
                and build["contribCommit"] == "b67a855188a3d683813731010f6d39ac614733a4" and build["worktreeChangesIncluded"] is True
                and re.fullmatch("[a-f0-9]{40}", build["baseCommit"]), "Actual rebuild identity drift")
        require(all(v is False for v in build["limits"].values()), "Native build overstates release, consumer or isolation scope")
        require(set(inputs) == {r["path"] for r in build["executedInputs"]}, "Executed source snapshot closure drift")
        for row in build["executedInputs"]:
            require(m.sha(inputs[row["path"]]) == row["sha256"] and len(inputs[row["path"]]) == row["bytes"], "Executed source snapshot bytes drift")
            # The dedicated rebuild must execute the exact reviewed patch/helper/probe.
            if row["path"] in ("scripts/Apply-Protobuf51SecurityPatch.ps1",
                                "scripts/Invoke-ProtobufMessageSetProbe.py", "tools/ProtobufMessageSetProbe/Program.cpp",
                                "packaging/runtime/patches/opencv-5.1.0-protobuf-cve-2022-1941.patch"):
                require(m.canonical(inputs[row["path"]]) == m.canonical((repo / row["path"]).read_bytes()), "Executed remediation input differs from current implementation")
        builder_path = "scripts/Build-Protobuf51RemediatedCandidate.ps1"
        # Preserve the actual v2 builder, including its Windows config-selection error.
        # A continuation has a separate snapshot; it must not rewrite that history.
        require(m.sha(inputs[builder_path]) == "e1447d8af94007a1af678057a3a775203ce18e4cf1f90bf6d1a73e259824d00b", "Original executed builder drift")
        continuation = build.get("continuation")
        if continuation is not None:
            require(continuation is not None and continuation["resumeAfterUpstreamBuild"] is True, "Windows continuation evidence missing")
            later = unzip(build_files["continuation-inputs.zip"])
            require(set(later) == {builder_path}, "Continuation input closure drift")
            if windows:
                require(m.sha(later[builder_path]) == "e7d174273acd2bdc2672cd3ef21e7428e9aede2fbc6692bd5516fdd0942379d1", "Windows executed continuation drift")
            else:
                require(m.canonical(later[builder_path]) == m.canonical((repo / builder_path).read_bytes()), "Linux continuation source binding drift")
            require(continuation["inputs"] == [{"path": builder_path, "bytes": len(later[builder_path]), "sha256": m.sha(later[builder_path])}]
                    and continuation["archive"]["sha256"] == m.sha(build_files["continuation-inputs.zip"])
                    and continuation["priorSteps"]["sha256"] == m.sha(build_files["steps.before-continuation.json"]), "Continuation archive/history binding drift")
            prior = json.loads(build_files["steps.before-continuation.json"])
            expected_prior = ["security-patch", "build-plan"] + (["toolset-configure"] if windows else []) + ["opencv-build"]
            require([s["name"] for s in prior] == expected_prior
                    and build["steps"][:len(prior)] == prior, "Successful original compilation history was changed")
        else:
            raise ValueError("Actual build continuation missing")
        patch = build["sourcePatches"][0]
        require(patch["Cve"] == "CVE-2022-1941" and patch["UpstreamFixCommit"] == "0299c03005fbfe086d8394fb7a873a8a21fe327f"
                and patch["Sha256"] == m.sha(original_patch) and len(patch["Targets"]) == 3, "Applied fix evidence drift")
        for target in patch["Targets"]:
            expected = reviewed["fixed-control/" + target["Path"]]
            variants = [expected, expected.replace(b"\n", b"\r\n")]
            require(target["PatchedCanonicalSha256"] == m.sha(expected)
                    and any(target["Sha256"] == m.sha(raw) and target["Bytes"] == len(raw) for raw in variants), "Patched source bytes differ from tested upstream control")
        expected_modified = sorted([t["Path"] for t in patch["Targets"]] + ["modules/photo/src/ccm/ccm.cpp"])
        require(len(build["modifiedOpenCvFiles"]) == len(expected_modified) and set(build["modifiedOpenCvFiles"]) == set(expected_modified), "Unreviewed upstream source modification")
        steps = build["steps"]
        require(all(s["exitCode"] == 0 for s in steps) and len({s["name"] for s in steps}) == len(steps), "A rebuild step failed or was repeated")
        expected_steps = ["security-patch", "build-plan"] + (["toolset-configure"] if windows else []) + ["opencv-build"]
        for profile in ("full", "mini"):
            expected_steps += [profile + "-configure", profile + "-build", profile + "-ctest"] + ([] if windows else [profile + "-elf-audit"])
        expected_steps += ["protobuf-probe", "security-patch-final"]
        require([s["name"] for s in steps] == expected_steps, "Actual required build/test step sequence drift")
        for step in steps:
            for field in ("stdout", "stderr"):
                row = step[field]
                path = row["path"].removeprefix("security-output/")
                require(path in build_files and m.sha(build_files[path]) == row["sha256"] and len(build_files[path]) == row["bytes"], "Raw build log binding drift")
        for profile in ("full", "mini"):
            require(b"100% tests passed, 0 tests failed out of 3" in build_files[profile + "-ctest.stdout.log"], "Three native tests must actually pass per profile")
            if windows:
                count = 18 if profile == "full" else 7
                log = build_files[profile + "-pe.log"].decode()
                require(f"WINDOWS_PE_AUDIT_OK rid=win-x64 profile={profile} files={count} machine=AMD64" in log and "missing_opencv_imports=0" in log, "Rebuilt PE architecture/dependency closure missing")
            else:
                elf = json.loads(build_files[profile + "-elf.json"])
                require(elf["exportCount"] == (2669 if profile == "full" else 527) and elf["runtimeFileCount"] == (52 if profile == "full" else 19), "Rebuilt ELF ABI/inventory drift")
                built_files = {Path(r["path"]).name: r for r in next(p for p in build["profiles"] if p["profile"] == profile)["files"]}
                for f in elf["files"]:
                    require(f["sha256"] == built_files[f["name"]]["sha256"] and f["runtimePaths"] == ["$ORIGIN"], "ELF audit does not bind rebuilt stage bytes")
        probe = json.loads(build_files["protobuf-probe/run.json"])
        result = json.loads(build_files["protobuf-probe/probe.stdout.json"])
        require(probe["probe"] == result and probe["probeExitCode"] == probe["compileExitCode"] == 0 and probe["expected"] == "fixed"
                and result["fixedBehaviorFailures"] == 0 and result["protobufVersion"] == 3019001 and len(result["rows"]) == 18
                and all(r["matchesFixedBehavior"] is True and r["parsed"] is True and r["unknownFields"] == 1 for r in result["rows"]), "Actual rebuilt library did not pass all fixed-behavior cases")
        require(result["rows"][-2]["inputBytes"] == 32902 and result["rows"][-2]["payloadBytes"] == 32768
                and probe["library"]["sha256"] == build["compiledProtobufLibrary"]["sha256"], "Probe library binding/amplification regression")
        binary_name = "protobuf-probe/probe.exe" if windows else "protobuf-probe/probe"
        require(m.sha(build_files[binary_name]) == probe["binary"]["sha256"] and m.sha(inputs["tools/ProtobufMessageSetProbe/Program.cpp"]) == probe["source"]["sha256"], "Actual binary/source binding drift")
        manifest = platform["manifest"]
        require(manifest == json.loads(build_files["packages.json"]) and manifest["publicationAllowed"] is False and manifest["completeVulnerabilityReview"] is False
                and manifest["build"]["sha256"] == m.sha(build_files["build.json"]), "Package manifest/build binding drift")
        parents = json.loads((repo / m.REFS[1 if windows else 2]).read_bytes())
        if windows:
            require(manifest["managed"] == parents["managed"], "Windows managed parent package drift")
        else:
            require(manifest["managed"]["sha256"] == "0081cd584da74aac7e51187985fbe4ceff3406f960525734633a3ba32768fd80", "Linux managed parent package drift")
        require([p["profile"] for p in manifest["packages"]] == ["full", "mini"], "Candidate profile closure drift")
        package_by_profile = {}
        for candidate in manifest["packages"]:
            profile = candidate["profile"]
            package_by_profile[profile] = candidate
            require(candidate["packageVersion"] == "5.1.0-security." + build["baseCommit"][:7], "Candidate source version drift")
            native = [r for r in candidate["entries"] if r["path"].startswith("runtimes/")]
            require(candidate["addedEntries"] == sorted(r["path"] for r in candidate["entries"] if r["path"].startswith(("build/", "licenses/")) or r["path"] == "THIRD_PARTY_NOTICES.txt"), "Restored notice/security metadata coverage drift")
            native_by_name = {r["path"].split("/")[-1]: r for r in native}
            built = next(p for p in build["profiles"] if p["profile"] == profile)
            require(len(native) == len(built["files"]) == ((18 if profile == "full" else 7) if windows else (52 if profile == "full" else 19)), "Runtime inventory differs from expected profile")
            require(built["ctestPassed"] == 3 and built["upstreamBuildProfile"] == "full" and built["separateMinimalUpstreamBuild"] is False, "Shared Full upstream build scope drift")
            for f in built["files"]:
                actual = native_by_name[f["path"].split("/")[-1]]
                require(actual["sha256"] == f["sha256"] and actual["bytes"] == f["bytes"], "Packaged DLL/ELF differs from actual rebuilt runtime")
            prefix = "package-metadata/" + profile + "/"
            metadata = {p.removeprefix(prefix): data for p, data in build_files.items() if p.startswith(prefix)}
            require(set(metadata) == {r["path"] for r in candidate["entries"] if not r["path"].startswith("runtimes/")}, "Retained package metadata closure differs")
            for f in candidate["entries"]:
                if f["path"] in metadata:
                    require(m.sha(metadata[f["path"]]) == f["sha256"] and len(metadata[f["path"]]) == f["bytes"], "Package metadata bytes differ")
            remediation = json.loads(metadata["build/security-remediation.json"])
            require(remediation == candidate["remediation"] and remediation["sourcePatch"] == patch
                    and remediation["compiledProtobufLibrary"] == build["compiledProtobufLibrary"] and remediation["nativeBytesChanged"] is True
                    and remediation["fixedProbeCases"] == 18 and all(v is False for v in remediation["limits"].values()), "Candidate remediation provenance overstates scope")
            parent = next(p for p in parents["packages"] if p["profile"] == profile and (windows or p["flavor"] == "preview"))
            parent_native = {f["path"]: f["sha256"] for f in parent["entries"] if f["path"].startswith("runtimes/")}
            require(any(f["sha256"] != parent_native.get(f["path"]) for f in native), "Security candidate retained all original native bytes")
            require(remediation["parentNoticePackage"]["sha256"] == parent["sha256"], "Parent notice candidate binding drift")
            for f in parent["entries"]:
                if f["path"].startswith("licenses/") or f["path"] == "THIRD_PARTY_NOTICES.txt":
                    require(m.sha(metadata[f["path"]]) == f["sha256"] and len(metadata[f["path"]]) == f["bytes"], "Inherited notice/source license changed")
            history = unzip(metadata["build/pre-security-metadata.zip"])
            parent_entries = {f["path"]: f for f in parent["entries"]}
            expected_history = {p for p in parent_entries if p.startswith("build/") and ("provenance" in p or "supplement" in p)}
            require(set(history) == expected_history and all(m.sha(data) == parent_entries[p]["sha256"] and len(data) == parent_entries[p]["bytes"] for p, data in history.items()), "Historical provenance was rewritten or omitted")
            xml = ET.fromstring(metadata[candidate["packageId"] + ".nuspec"])
            require(xml.find("{*}metadata/{*}id").text == candidate["packageId"] and xml.find("{*}metadata/{*}version").text == candidate["packageVersion"], "NuGet package identity drift")
            require(b"<package xmlns=" in metadata[candidate["packageId"] + ".nuspec"], "NuGet requires the supported default nuspec namespace")
            core = ET.fromstring(next(data for path, data in metadata.items() if path.endswith(".psmdcp")))
            require(core.find("{*}version").text == candidate["packageVersion"], "NuGet core-properties version drift")
            if artifacts:
                path = repo / candidate["path"]
                require(m.row(path, candidate["path"]) == {k: candidate[k] for k in ("path", "bytes", "sha256")}, "Actual package artifact drift")
                require(pack.entry_rows(pack.read_archive(path)) == candidate["entries"], "Actual NuGet archive content drift")
        execution = json.loads(consumer_files["execution.json"])
        require(execution["publicationAllowed"] is False and len(execution["runs"]) == 4, "Four actual consumers required")
        if windows:
            require(execution["sdkInstalled"] is True and execution["producerIsolationClaimed"] is False, "Windows isolation claim exceeds measurement")
        else:
            require(execution["compilerAbsent"] is True and execution["producerPathsAbsent"] is True, "Linux consumer isolation missing")
            require(execution["consumerRid"] == "ubuntu.22.04-x64", "Linux consumer distro claim drift")
        require(execution["loaderOverridesAbsent"] is True, "Consumer used loader overrides")
        require({(r["profile"], r["targetFramework"]) for r in execution["runs"]} == {(p, t) for p in ("full", "mini") for t in ("net8.0", "net10.0")}, "Consumer matrix missing/duplicate")
        for run in execution["runs"]:
            candidate = package_by_profile[run["profile"]]
            folder = run["profile"] + "-" + run["targetFramework"] if windows else run["targetFramework"] + "-" + run["profile"]
            require(run == json.loads(consumer_files[folder + "/consumer.json"]) and run["status"] == "passed" and run["warnings"] == run["exitCode"] == 0
                    and run["packageSha256"] == candidate["sha256"] and run["packageVersion"] == candidate["packageVersion"], "Consumer receipt identity drift")
            native = [r for r in candidate["entries"] if r["path"].startswith("runtimes/")]
            restored = [r for r in candidate["entries"] if r["path"].startswith("runtimes/") or r["path"] in candidate["addedEntries"]]
            require(run["restoredEntries"] == restored, "Actual restored native/notice/security closure drift")
            published = {r["path"]: r for r in run["publishedFiles"]}
            for f in native:
                actual = published[f["path"].split("/")[-1]]
                require(actual["bytes"] == f["bytes"] and actual["sha256"] == f["sha256"], "Consumer published native bytes drifted")
            require({r["sha256"] for r in run["cacheArchives"]} == {candidate["sha256"], manifest["managed"]["sha256"]}, "Actual restore archives differ")
            for step in ("restore", "publish"):
                for stream in ("stdout", "stderr"):
                    log = consumer_files[folder + "/" + step + "." + stream + ".log"].decode()
                    require(not re.search(r"(?im)\bwarning\s+(?:[A-Z]+\d+|:)|\b(?:IL[23]\d{3}|NU\d{4})\b", log), "Consumer warning was overlooked")
            output = consumer_files[folder + "/execute.stdout.log"].decode()
            source = "tools/HostedWindowsX64PackageSmoke/Program.cs" if windows else "tools/LinuxPackageModuleSmoke/Program.cs"
            require(m.canonical(consumer_files[folder + "/Program.cs"]) == m.canonical((repo / source).read_bytes()), "Actual consumer source differs from reviewed smoke")
            if windows:
                for row in run["retainedFiles"]:
                    require(row["path"] in consumer_files and m.sha(consumer_files[row["path"]]) == row["sha256"] and len(consumer_files[row["path"]]) == row["bytes"], "Consumer raw retained file binding drift")
                require("HOSTED_WINDOWS_X64_51_SMOKE_OK" in output and "pngPixelsExact=true" in output and "videoFrames=3" in output
                        and "runtimeVersion=" + run["runtimeVersion"] in output, "Windows consumer execution facts missing")
            else:
                result = json.loads(consumer_files[folder + "/result.json"])
                require(json.loads(output) == result, "Linux execution output differs from the retained result")
                require(result["status"] == "passed" and result["runtimeVersion"] == run["runtimeVersion"]
                        and result["dnn"]["status"] == ("passed" if run["profile"] == "full" else "omitted")
                        and result["video"]["frameCount"] == 3 and result["video"]["endOfFileVerified"] is True, "Linux media/ONNX consumer facts missing")
                require(m.sha(consumer_files[folder + "/three-frames.avi"]) == result["video"]["fileSha256"], "Linux retained AVI byte binding drift")
        if artifacts:
            build_root = repo / platform["buildArtifactRoot"]
            require((build_root / "build.json").read_bytes() == build_files["build.json"], "Actual build receipt drift")
            library = build_root.parent / build["compiledProtobufLibrary"]["path"]
            require(m.row(library, build["compiledProtobufLibrary"]["path"]) == build["compiledProtobufLibrary"], "Actual rebuilt static library drift")
            require(m.row(repo / manifest["managed"]["path"], manifest["managed"]["path"]) == {k: manifest["managed"][k] for k in ("path", "bytes", "sha256")}, "Actual managed package artifact drift")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--repository-root", type=Path, default=Path(__file__).resolve().parents[1])
    p.add_argument("--require-artifacts", action="store_true")
    args = p.parse_args()
    repo = args.repository_root.resolve()
    record = json.loads((repo / (m.PREFIX + "-evidence.json")).read_bytes())
    resources = {r["path"]: (repo / r["path"]).read_bytes() for r in record["retainedFiles"]}
    validate(record, repo, resources, args.require_artifacts)
    rejected = 0
    for key, value in m.LIMITS.items():
        if value is not False:
            continue
        fixture = copy.deepcopy(record)
        fixture["limits"][key] = True
        try:
            validate(fixture, repo, resources)
        except ValueError:
            rejected += 1
        else:
            raise ValueError("False completion fixture accepted: " + key)
    for change in (lambda r: r["platforms"].pop(), lambda r: r["platforms"][0].update(fixedProbeCases=17),
                   lambda r: r["platforms"][0]["manifest"]["packages"][0].update(sha256="0" * 64),
                   lambda r: r["retainedFiles"][0].update(sha256="0" * 64), lambda r: r["sourceInputs"].pop()):
        fixture = copy.deepcopy(record)
        change(fixture)
        try:
            validate(fixture, repo, resources)
        except ValueError:
            rejected += 1
        else:
            raise ValueError("Malformed remediation fixture accepted")
    # Update the outer ZIP hash too: these fixtures must fail on the inner chain.
    for platform_id, archive_kind, inner_path in [
        (0, "buildArchive", "protobuf-probe/probe.stdout.json"),
        (0, "buildArchive", "full-ctest.stdout.log"),
        (1, "buildArchive", "package-metadata/full/licenses/patches/protobuf-cve-2022-1941.patch"),
        (1, "consumerArchive", "net8.0-full/execute.stdout.log"),
    ]:
        fixture = copy.deepcopy(record)
        changed_resources = dict(resources)
        path = fixture["platforms"][platform_id][archive_kind]
        inner = unzip(resources[path])
        inner[inner_path] += b"tampered"
        data = pack.zip_bytes(inner)
        changed_resources[path] = data
        row = next(r for r in fixture["retainedFiles"] if r["path"] == path)
        row.update(bytes=len(data), sha256=m.sha(data))
        try:
            validate(fixture, repo, changed_resources)
        except (ValueError, json.JSONDecodeError):
            rejected += 1
        else:
            raise ValueError("Inner evidence tampering accepted: " + inner_path)
    print("PROTOBUF_51_REMEDIATION_EVIDENCE_OK platforms=2 runtime_packages=4 native_ctest=12 fixed_probe_cases=36 consumers=8 negative_fixtures="
          + str(rejected) + " default_flow_remediated=false publication=false")


if __name__ == "__main__":
    main()
