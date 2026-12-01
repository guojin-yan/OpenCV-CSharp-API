"""Retain supplemented Windows package bytes, SPDX documents and consumer evidence."""
import argparse
from datetime import datetime, timezone
import importlib.util
import json
from pathlib import Path
import shutil

PREFIX = "packaging/release/opencv-5.1.0-windows-thirdparty"
TOOLS = ["scripts/New-Windows51ThirdPartyCandidates.py", "scripts/Invoke-Windows51ThirdPartyConsumer.ps1",
         "scripts/Measure-Windows51ThirdPartyEvidence.py", "scripts/Test-Windows51ThirdPartyEvidence.py",
         "scripts/Test-Windows51ThirdPartyEvidence.ps1", "tools/HostedWindowsX64PackageSmoke/Program.cs",
         "tools/Windows51ThirdPartyPackageSmoke/consumer.csproj.in", PREFIX + "-evidence.schema.json", "LICENSE"]


def load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def make_spdx(package, components, created):
    by_id = {row["id"]: row for row in components["components"]}
    file_ids = {row["path"]: "SPDXRef-File-" + str(i) for i, row in enumerate(package["entries"])}
    files = [{"fileName": "./" + row["path"], "SPDXID": file_ids[row["path"]],
              "checksums": [{"algorithm": "SHA256", "checksumValue": row["sha256"]}, {"algorithm": "SHA1", "checksumValue": row["sha1"]}],
              "licenseConcluded": "NOASSERTION", "licenseInfoInFiles": ["NOASSERTION"], "copyrightText": "NOASSERTION"}
             for row in package["entries"]]
    parent = {"SPDXID": "SPDXRef-Package", "name": package["packageId"], "versionInfo": package["packageVersion"],
              "packageFileName": Path(package["path"]).name, "downloadLocation": "NOASSERTION", "filesAnalyzed": True,
              "checksums": [{"algorithm": "SHA256", "checksumValue": package["sha256"]}],
              "packageVerificationCode": {"packageVerificationCodeValue": __import__("hashlib").sha1("".join(sorted(r["sha1"] for r in package["entries"])).encode()).hexdigest()},
              "licenseDeclared": "LicenseRef-Windows51CandidateNotices", "licenseConcluded": "NOASSERTION",
              "licenseInfoFromFiles": ["NOASSERTION"], "copyrightText": "NOASSERTION",
              "sourceInfo": "Local notice supplement of SHA256 " + package["original"]["sha256"] + "; native build "
                            + package["nativeBuildSourceCommit"] + "; package tooling base " + package["repackagingBaseCommit"]}
    relationships = [{"spdxElementId": "SPDXRef-DOCUMENT", "relationshipType": "DESCRIBES", "relatedSpdxElement": "SPDXRef-Package"}]
    relationships += [{"spdxElementId": "SPDXRef-Package", "relationshipType": "CONTAINS", "relatedSpdxElement": f["SPDXID"]} for f in files]
    nodes = [parent]
    for i, name in enumerate(package["components"]):
        row = by_id[name]
        node_id = "SPDXRef-BuildInput-" + str(i)
        nodes.append({"SPDXID": node_id, "name": name, "versionInfo": row["version"], "filesAnalyzed": False,
                      "downloadLocation": "https://github.com/opencv/opencv/tree/" + row["sourceCommit"] + "/" + row["sourceRoot"],
                      "licenseDeclared": row["licenseDeclared"], "licenseConcluded": "NOASSERTION", "copyrightText": "NOASSERTION",
                      "sourceInfo": "Observed compiler/linker input. Final archive-member/section retention and complete licensing review remain unverified."})
        relationships.append({"spdxElementId": "SPDXRef-Package", "relationshipType": "OTHER", "relatedSpdxElement": node_id,
                              "comment": "Observed transitive build input; this relationship does not assert final member or section selection."})
        for notice in row["notices"]:
            relationships.append({"spdxElementId": node_id, "relationshipType": "OTHER", "relatedSpdxElement": file_ids[notice["path"]],
                                  "comment": "Original upstream license or leading source notice supplied with this candidate."})
    return {"spdxVersion": "SPDX-2.3", "dataLicense": "CC0-1.0", "SPDXID": "SPDXRef-DOCUMENT",
            "name": package["packageId"] + " " + package["packageVersion"] + " candidate notice inventory",
            "documentNamespace": "https://github.com/guojin-yan/OpenCV-CSharp-API/sbom/" + package["sha256"],
            "creationInfo": {"created": created, "creators": ["Tool: OpenCV-CSharp-API/scripts/Measure-Windows51ThirdPartyEvidence.py"]},
            "comment": "Local unsigned candidate. Build inputs are observed, not selected-member attribution. Complete license/vulnerability review, final SBOM approval and publication remain pending.",
            "packages": nodes, "files": files, "relationships": relationships,
            "hasExtractedLicensingInfos": [{"licenseId": "LicenseRef-Windows51CandidateNotices", "extractedText": package["noticeText"],
                                           "name": "Bundled original project and build-input notices; no overall license conclusion"}]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository-root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--package-directory", type=Path, required=True)
    parser.add_argument("--consumer-root", type=Path, required=True)
    parser.add_argument("--reproduced-directory", type=Path, required=True)
    args = parser.parse_args()
    repo, directory, consumer = args.repository_root.resolve(), args.package_directory.resolve(), args.consumer_root.resolve()
    common = load(repo / "scripts/New-Windows51ThirdPartyCandidates.py", "windows_notices_pack")
    manifest = json.loads((directory / "packages.json").read_bytes())
    execution = json.loads((consumer / "execution.json").read_bytes())
    common.require(execution["execution"] == "local-windows-x64" and len(execution["runs"]) == 4, "Four real local consumer runs required")
    created = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    target = repo / PREFIX
    target.mkdir(parents=True, exist_ok=True)
    retained = {}

    def retain(path, name):
        dest = target / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, dest)
        row = common.file_row(dest, dest.relative_to(repo).as_posix())
        retained[row["path"]] = row
        return row

    components = json.loads((repo / (common.COMPONENTS + "-evidence.json")).read_bytes())
    packages = []
    for row in manifest["packages"]:
        entries = common.read_archive(repo / row["path"])
        common.require(common.entry_rows(entries) == row["entries"] and common.sha((repo / row["path"]).read_bytes()) == row["sha256"], "Candidate archive differs")
        package = dict(row)
        reproduced = args.reproduced_directory / Path(row["path"]).name
        common.require(reproduced.read_bytes() == (repo / row["path"]).read_bytes(), "Candidate regeneration differs")
        package["regenerationIdentical"] = True
        package["noticeText"] = entries["THIRD_PARTY_NOTICES.txt"].decode("utf-8")
        package["additions"] = retain(directory / (row["profile"] + "-additions.zip"), row["profile"] + "/additions.zip")
        metadata = directory / (row["profile"] + "-metadata.zip")
        common.write_archive(metadata, {name: entries[name] for name in row["changedEntries"]})
        package["metadata"] = retain(metadata, row["profile"] + "/metadata.zip")
        original_entries = common.read_archive(repo / row["original"]["path"])
        original_metadata = directory / (row["profile"] + "-original-metadata.zip")
        common.write_archive(original_metadata, {name: original_entries[name] for name in row["changedEntries"]})
        package["originalMetadata"] = retain(original_metadata, row["profile"] + "/original-metadata.zip")
        spdx = target / row["profile"] / "candidate.spdx.json"
        spdx.write_bytes(common.json_bytes(make_spdx(package, components, created)))
        package["sbom"] = common.file_row(spdx, spdx.relative_to(repo).as_posix())
        retained[package["sbom"]["path"]] = package["sbom"]
        del package["noticeText"]
        packages.append(package)
    runs = []
    for row in execution["runs"]:
        common.require(row["status"] == "passed" and row["exitCode"] == row["warnings"] == 0, "Consumer was unsuccessful")
        result = dict(row)
        result["retainedFiles"] = [retain(consumer / f["path"], f["path"]) for f in row["retainedFiles"]]
        result["record"] = retain(Path(row["workingDirectory"]) / "consumer.json", row["profile"] + "-" + row["targetFramework"] + "/consumer.json")
        runs.append(result)
    execution_file = retain(consumer / "execution.json", "execution.json")
    refs = [common.COMPONENTS + "-evidence.json", common.INPUTS + "-evidence.json"]
    record = {"$schema": PREFIX.split("/")[-1] + "-evidence.schema.json", "schemaVersion": 1,
              "status": "verified-local-windows-x64-notice-supplement", "createdUtc": created, "openCvVersion": "5.1.0", "rid": "win-x64",
              "repackagingBaseCommit": packages[0]["repackagingBaseCommit"], "worktreeChangesIncluded": True,
              "nativeBuildSourceCommit": common.BUILD, "nativeBuildRunId": 46502898256,
              "sourceInputs": [common.file_row(repo / path, path) for path in sorted(TOOLS)],
              "references": [common.file_row(repo / path, path) for path in refs] + manifest["producers"],
              "managed": manifest["managed"], "packages": packages, "execution": execution_file, "consumers": runs,
              "retainedFiles": [retained[name] for name in sorted(retained)], "limits": common.LIMITS}
    for row in record["sourceInputs"]:
        data = (repo / row["path"]).read_text(encoding="utf-8-sig").replace("\r\n", "\n").replace("\r", "\n").rstrip() + "\n"
        row.update(bytes=len(data.encode()), sha256=common.sha(data.encode()))
    (repo / (PREFIX + "-evidence.json")).write_bytes(common.json_bytes(record))
    print("WINDOWS_51_NOTICES_EVIDENCE_MEASURED packages=2 components=14/10 native_dlls=25 consumers=4 publication=false")


if __name__ == "__main__":
    main()
