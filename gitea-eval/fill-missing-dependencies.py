from __future__ import annotations

import argparse
import csv
import importlib.util
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import urllib.parse
import urllib.request
from collections import defaultdict
from pathlib import Path
from packaging.specifiers import SpecifierSet
from packaging.version import InvalidVersion, Version

ROOT = Path(__file__).resolve().parent
_audit_spec = importlib.util.spec_from_file_location("audit_dependencies", ROOT / "audit-dependencies.py")
_audit_module = importlib.util.module_from_spec(_audit_spec)
assert _audit_spec.loader is not None
_audit_spec.loader.exec_module(_audit_module)
nuget_version = _audit_module.nuget_version
parse_nuget_range = _audit_module.parse_nuget_range

AUDIT = ROOT / "migration-work" / "dependency-audit" / "missing.csv"
WORK = ROOT / "migration-work" / "dependency-fill"
GITEA = "http://localhost:14500"
OWNER = "mits3"
NODE = shutil.which("node.exe") or shutil.which("node") or "node"
_npm_cmd = Path(shutil.which("npm.cmd") or shutil.which("npm") or "npm")
NPM_CLI = _npm_cmd.parent / "node_modules" / "npm" / "bin" / "npm-cli.js"
NPM_COMMAND = [NODE, str(NPM_CLI)] if NPM_CLI.exists() else [str(_npm_cmd)]
NPM_COMPATIBILITY_PINS = {
    "@smithy/abort-controller": "4.3.3",
    "@smithy/is-array-buffer": "4.4.16",
    "@smithy/querystring-builder": "4.4.16",
    "@smithy/querystring-parser": "4.4.16",
    "@smithy/service-error-classification": "4.5.16",
    "@smithy/util-buffer-from": "4.4.16",
    "@smithy/util-hex-encoding": "4.4.16",
    "@smithy/util-uri-escape": "4.4.16",
}


def request_json(url: str):
    with urllib.request.urlopen(url, timeout=60) as response:
        return json.load(response)


def run(command: list[str], env=None):
    print("RUN", " ".join(command[:3]), "...")
    result = subprocess.run(command, env=env, text=True)
    if result.returncode:
        raise RuntimeError(f"Command failed ({result.returncode}): {command[0]}")


def select_nuget_versions(name: str, requirements: list[str]):
    package_id = name.lower()
    encoded = urllib.parse.quote(package_id, safe="")
    data = request_json(f"https://api.nuget.org/v3-flatcontainer/{encoded}/index.json")
    available = []
    for raw in data.get("versions", []):
        parsed = nuget_version(raw)
        if parsed is not None:
            available.append((parsed, raw))
    available.sort()
    uncovered = list(dict.fromkeys(requirements))
    selected = []
    while uncovered:
        scored = []
        for parsed, raw in available:
            covered = [spec for spec in uncovered if parse_nuget_range(spec)(raw)]
            if covered:
                scored.append((len(covered), parsed.is_prerelease, parsed, raw, covered))
        if not scored:
            raise RuntimeError(f"No NuGet version satisfies {name}: {uncovered}")
        max_cover = max(row[0] for row in scored)
        choices = [row for row in scored if row[0] == max_cover]
        stable = [row for row in choices if not row[1]]
        chosen = min(stable or choices, key=lambda row: row[2])
        selected.append(chosen[3])
        uncovered = [spec for spec in uncovered if spec not in chosen[4]]
    return selected


def fill_nuget(rows, token: str):
    target = WORK / "nuget"
    target.mkdir(parents=True, exist_ok=True)
    grouped = defaultdict(list)
    display_names = {}
    for row in rows:
        key = row["dependency"].lower()
        display_names[key] = row["dependency"]
        grouped[key].append(row["requirement"])
    published = []
    for index, (key, requirements) in enumerate(sorted(grouped.items()), 1):
        name = display_names[key]
        selected = select_nuget_versions(name, requirements)
        print(f"[NuGet {index}/{len(grouped)}] {name}: {selected}")
        for version in selected:
            lower_name = name.lower()
            lower_version = version.lower()
            filename = f"{lower_name}.{lower_version}.nupkg"
            destination = target / filename
            url = f"https://api.nuget.org/v3-flatcontainer/{urllib.parse.quote(lower_name, safe='')}/{urllib.parse.quote(lower_version, safe='')}/{urllib.parse.quote(filename, safe='')}"
            if not destination.exists():
                urllib.request.urlretrieve(url, destination)
            run(
                [
                    "dotnet", "nuget", "push", str(destination),
                    "--source", "gitea-fill",
                    "--api-key", token, "--skip-duplicate", "--no-symbols",
                    "--configfile", str(WORK / "NuGet.Config"), "--force-english-output",
                ]
            )
            published.append(f"{name}@{version}")
            destination.unlink(missing_ok=True)
    return published


def fill_npm(rows, token: str):
    target = WORK / "npm"
    target.mkdir(parents=True, exist_ok=True)
    for stale in target.glob("*.tgz"):
        stale.unlink()
    npmrc = WORK / ".npmrc"
    npmrc.write_text(
        f"registry={GITEA}/api/packages/{OWNER}/npm/\n"
        f"//localhost:14500/api/packages/{OWNER}/npm/:_authToken={token}\n",
        encoding="utf-8",
    )
    grouped = defaultdict(list)
    for row in rows:
        grouped[row["dependency"]].append(row["requirement"] or "*")
    published = []
    published_keys = set()
    unavailable = []
    try:
        for index, (name, requirements) in enumerate(sorted(grouped.items()), 1):
            for requirement in sorted(set(requirements)):
                before = set(target.glob("*.tgz"))
                print(f"[npm {index}/{len(grouped)}] {name}@{requirement}")
                requested = NPM_COMPATIBILITY_PINS.get(name.lower(), requirement)
                result = subprocess.run(
                    [*NPM_COMMAND, "pack", f"{name}@{requested}", "--pack-destination", str(target), "--json", "--silent"],
                    text=True,
                    capture_output=True,
                )
                if result.returncode:
                    unavailable.append({"name": name, "requirement": requirement, "error": result.stderr.strip() or result.stdout.strip()})
                    print(f"UNAVAILABLE npm {name}@{requirement}", file=sys.stderr)
                    continue
                if result.stdout.strip():
                    data = json.loads(result.stdout)
                    tarball = target / data[0]["filename"]
                    package_data = data[0]
                else:
                    created = list(set(target.glob("*.tgz")) - before)
                    if len(created) != 1:
                        raise RuntimeError(f"npm pack did not identify a tarball for {name}@{requirement}")
                    tarball = created[0]
                    with tarfile.open(tarball, "r:gz") as archive:
                        package_data = json.load(archive.extractfile("package/package.json"))
                    package_data["filename"] = tarball.name
                package_key = (package_data["name"].lower(), package_data["version"])
                if package_key in published_keys:
                    tarball.unlink(missing_ok=True)
                    continue
                run(
                    [
                        *NPM_COMMAND, "publish", str(tarball), "--registry", f"{GITEA}/api/packages/{OWNER}/npm/",
                        "--userconfig", str(npmrc), "--ignore-scripts", "--provenance=false", "--access", "public",
                        "--tag", "dependency-fill", "--loglevel", "error",
                    ]
                )
                published.append(f"{package_data['name']}@{package_data['version']}")
                published_keys.add(package_key)
                tarball.unlink(missing_ok=True)
                for extra in set(target.glob("*.tgz")) - before:
                    extra.unlink(missing_ok=True)
    finally:
        if npmrc.exists():
            npmrc.write_text("", encoding="utf-8")
            npmrc.unlink()
    with (WORK / "npm-unavailable.csv").open("w", newline="", encoding="utf-8-sig") as handle:
        writer = csv.DictWriter(handle, fieldnames=("name", "requirement", "error"))
        writer.writeheader()
        writer.writerows(unavailable)
    return published


def select_pypi_versions(name: str, requirements: list[str]):
    data = request_json(f"https://pypi.org/pypi/{urllib.parse.quote(name, safe='')}/json")
    available = []
    for raw, files in data.get("releases", {}).items():
        try:
            parsed = Version(raw)
        except InvalidVersion:
            continue
        if files and not parsed.is_prerelease and not all(row.get("yanked") for row in files):
            available.append((parsed, raw, files))
    available.sort()
    uncovered = list(dict.fromkeys(requirements))
    selected = []
    while uncovered:
        scored = []
        for parsed, raw, files in available:
            covered = [spec for spec in uncovered if parsed in SpecifierSet(spec or "")]
            if covered:
                scored.append((len(covered), parsed, raw, files, covered))
        if not scored:
            raise RuntimeError(f"No PyPI version satisfies {name}: {uncovered}")
        max_cover = max(row[0] for row in scored)
        choices = [row for row in scored if row[0] == max_cover]
        # Prefer the newest compatible stable release. This avoids old distributions
        # whose metadata no longer passes current package-upload validation.
        chosen = max(choices, key=lambda row: row[1])
        selected.append((chosen[2], chosen[3]))
        uncovered = [spec for spec in uncovered if spec not in chosen[4]]
    return selected


def select_pypi_files(files):
    wheels = [row for row in files if row.get("packagetype") == "bdist_wheel"]
    universal = [row for row in wheels if row["filename"].endswith("-none-any.whl")]
    if universal:
        return universal[:1]
    # Preserve the two platforms used by this package store.  CUDA wheels are
    # Linux-only; native Windows packages retain their win_amd64 wheel as well.
    selected = [
        row for row in wheels
        if ("x86_64" in row["filename"] and ("manylinux" in row["filename"] or "linux" in row["filename"]))
        or "win_amd64" in row["filename"]
    ]
    if selected:
        return selected
    sdists = [row for row in files if row.get("packagetype") == "sdist"]
    return sdists[:1]


def fill_pypi(rows, token: str):
    target = WORK / "pypi"
    target.mkdir(parents=True, exist_ok=True)
    grouped = defaultdict(list)
    display_names = {}
    for row in rows:
        key = row["dependency"].lower().replace("_", "-")
        display_names[key] = row["dependency"]
        grouped[key].append(row["requirement"])
    plan = []
    for key, requirements in sorted(grouped.items()):
        name = display_names[key]
        for version, files in select_pypi_versions(name, requirements):
            selected_files = select_pypi_files(files)
            if not selected_files:
                raise RuntimeError(f"No usable PyPI distribution for {name} {version}")
            plan.append((name, version, selected_files))
    total = sum(int(row.get("size") or 0) for _, _, files in plan for row in files)
    print(f"PYPI_PLAN packages={len(plan)} files={sum(len(f) for _, _, f in plan)} bytes={total}")
    published = []
    conn = sqlite3.connect(f"file:{ROOT / 'data/gitea/gitea.db'}?mode=ro", uri=True)
    existing_files = {
        filename for (filename,) in conn.execute(
            "SELECT pf.name FROM package p JOIN package_version pv ON pv.package_id=p.id "
            "JOIN package_file pf ON pf.version_id=pv.id WHERE p.type='pypi' AND p.owner_id=1"
        )
    }
    conn.close()
    env = os.environ.copy()
    env.update(TWINE_USERNAME=OWNER, TWINE_PASSWORD=token, TWINE_NON_INTERACTIVE="1", PYTHONUTF8="1")
    for index, (name, version, files) in enumerate(plan, 1):
        print(f"[PyPI {index}/{len(plan)}] {name}=={version} files={len(files)}")
        for row in files:
            if row["filename"] in existing_files:
                print(f"SKIP existing {row['filename']}")
                continue
            destination = target / row["filename"]
            urllib.request.urlretrieve(row["url"], destination)
            try:
                run([
                    sys.executable, "-m", "twine", "upload", "--disable-progress-bar",
                    "--repository-url", f"{GITEA}/api/packages/{OWNER}/pypi", str(destination),
                ], env=env)
            finally:
                destination.unlink(missing_ok=True)
            existing_files.add(row["filename"])
        published.append(f"{name}@{version}")
    return published


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--formats", default="nuget,npm")
    parser.add_argument("--plan-only", action="store_true")
    parser.add_argument("--input", type=Path, default=AUDIT)
    args = parser.parse_args()
    token = os.environ.get("GITEA_TOKEN", "").strip()
    if not token:
        raise SystemExit("GITEA_TOKEN is required")
    if not args.input.exists():
        raise SystemExit(f"Input report not found: {args.input}")
    WORK.mkdir(parents=True, exist_ok=True)
    (WORK / "NuGet.Config").write_text(
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
        "<configuration><packageSources><clear />"
        f"<add key=\"gitea-fill\" value=\"{GITEA}/api/packages/{OWNER}/nuget/index.json\" allowInsecureConnections=\"true\" />"
        "</packageSources></configuration>\n",
        encoding="utf-8",
    )
    with args.input.open(encoding="utf-8-sig", newline="") as handle:
        rows = list(csv.DictReader(handle))
    selected_formats = {item.strip().lower() for item in args.formats.split(",")}
    published = []
    if "nuget" in selected_formats:
        published.extend(fill_nuget([row for row in rows if row["format"] == "nuget"], token))
    if "npm" in selected_formats:
        published.extend(fill_npm([row for row in rows if row["format"] == "npm"], token))
    if "pypi" in selected_formats:
        if args.plan_only:
            # Planning still uses fill_pypi's exact selector, but suppress uploads.
            grouped = defaultdict(list)
            names = {}
            for row in rows:
                if row["format"] != "pypi":
                    continue
                key = row["dependency"].lower().replace("_", "-")
                names[key] = row["dependency"]
                grouped[key].append(row["requirement"])
            package_count = file_count = total = 0
            for key, requirements in sorted(grouped.items()):
                for version, files in select_pypi_versions(names[key], requirements):
                    chosen = select_pypi_files(files)
                    size = sum(int(row.get("size") or 0) for row in chosen)
                    print(f"{names[key]}=={version}: files={len(chosen)} bytes={size}")
                    package_count += 1; file_count += len(chosen); total += size
            print(f"PYPI_PLAN packages={package_count} files={file_count} bytes={total}")
        else:
            published.extend(fill_pypi([row for row in rows if row["format"] == "pypi"], token))
    (WORK / "published.json").write_text(json.dumps(published, indent=2), encoding="utf-8")
    print(f"PUBLISHED={len(published)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
