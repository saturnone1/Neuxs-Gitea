from __future__ import annotations

import argparse
import csv
import email
import json
import re
import sqlite3
import sys
import zipfile
from collections import defaultdict
from pathlib import Path

from packaging.markers import default_environment
from packaging.requirements import Requirement
from packaging.specifiers import SpecifierSet
from packaging.utils import canonicalize_name
from packaging.version import InvalidVersion, Version

try:
    from semantic_version import NpmSpec, Version as SemVersion
except ImportError:
    NpmSpec = None
    SemVersion = None


ROOT = Path(__file__).resolve().parent
DB = ROOT / "data" / "gitea" / "gitea.db"
BLOBS = ROOT / "data" / "gitea" / "packages"
REPORT_DIR = ROOT / "migration-work" / "dependency-audit"


def blob_path(sha256: str) -> Path:
    return BLOBS / sha256[:2] / sha256[2:4] / sha256


def load_packages(conn: sqlite3.Connection):
    rows = conn.execute(
        """
        SELECT p.type, p.name, pv.version, pv.metadata_json, pf.name, pb.hash_sha256
          FROM package p
          JOIN package_version pv ON pv.package_id = p.id
          LEFT JOIN package_file pf ON pf.version_id = pv.id
          LEFT JOIN package_blob pb ON pb.id = pf.blob_id
         WHERE p.owner_id = 1 AND p.type IN ('nuget', 'npm', 'pypi')
         ORDER BY p.type, p.lower_name, pv.lower_version, pf.name
        """
    )
    versions: dict[str, dict[str, set[str]]] = defaultdict(lambda: defaultdict(set))
    entries: dict[tuple[str, str, str], dict] = {}
    for package_type, name, version, metadata, filename, sha256 in rows:
        key_name = canonicalize_name(name) if package_type in {"pypi", "nuget"} else name.lower()
        versions[package_type][key_name].add(version)
        item = entries.setdefault(
            (package_type, key_name, version),
            {"type": package_type, "name": name, "version": version, "metadata": metadata, "files": []},
        )
        if filename and sha256:
            item["files"].append((filename, blob_path(sha256)))
    return versions, list(entries.values())


def parse_nuget_range(text: str):
    text = (text or "").strip()
    if not text:
        return lambda _: True
    if text.startswith("[") or text.startswith("("):
        left_inclusive = text.startswith("[")
        right_inclusive = text.endswith("]")
        inside = text[1:-1]
        if "," not in inside:
            exact = inside.strip()
            return lambda candidate: nuget_version(candidate) == nuget_version(exact)
        low, high = (part.strip() for part in inside.split(",", 1))

        def match(candidate: str) -> bool:
            value = nuget_version(candidate)
            if value is None:
                return False
            if low:
                bound = nuget_version(low)
                if bound is None or value < bound or (value == bound and not left_inclusive):
                    return False
            if high:
                bound = nuget_version(high)
                if bound is None or value > bound or (value == bound and not right_inclusive):
                    return False
            return True

        return match
    if "*" in text:
        prefix = text.split("*", 1)[0].rstrip(".").lower()
        return lambda candidate: candidate.lower().startswith(prefix + ".") or candidate.lower() == prefix
    minimum = nuget_version(text)
    return lambda candidate: minimum is not None and nuget_version(candidate) is not None and nuget_version(candidate) >= minimum


def nuget_version(text: str):
    try:
        core = text.split("+", 1)[0]
        return Version(core)
    except InvalidVersion:
        return None


def npm_matches(candidate: str, spec: str) -> bool:
    if NpmSpec is None:
        raise RuntimeError("semantic_version is required for npm auditing")
    spec = (spec or "*").strip()
    if spec.startswith("npm:"):
        alias = spec[4:]
        spec = alias.split("@", 1)[1] if "@" in alias else "*"
    if spec in {"", "*", "latest"}:
        return True
    spec = re.sub(r"([<>=~^]+)\s+", r"\1", spec)
    if spec.startswith(("file:", "git:", "git+", "http:", "https:", "github:")):
        return True
    try:
        return NpmSpec(spec).match(SemVersion.coerce(candidate, partial=False))
    except (ValueError, TypeError):
        return candidate == spec


def marker_applies(req: Requirement) -> bool:
    if req.marker is None:
        return True
    environments = []
    for pyver in ("3.8", "3.9", "3.10", "3.11", "3.12", "3.13", "3.14"):
        for platform, system in (("win32", "Windows"), ("linux", "Linux"), ("darwin", "Darwin")):
            env = default_environment()
            env.update(
                python_version=pyver,
                python_full_version=pyver + ".0",
                sys_platform=platform,
                platform_system=system,
                extra="",
            )
            environments.append(env)
    for env in environments:
        try:
            if req.marker.evaluate(env):
                return True
        except Exception:
            return True
    return False


def wheel_requirements(path: Path):
    try:
        with zipfile.ZipFile(path) as archive:
            metadata_names = [name for name in archive.namelist() if name.endswith(".dist-info/METADATA")]
            if not metadata_names:
                return []
            message = email.message_from_bytes(archive.read(metadata_names[0]))
            return message.get_all("Requires-Dist", []) or []
    except (zipfile.BadZipFile, OSError):
        return []


def audit(versions, entries):
    missing = []
    parse_errors = []
    dependency_count = defaultdict(int)
    seen_edges = set()

    def record(package_type, source_name, source_version, dep_name, requirement, optional, matched):
        edge = (package_type, source_name, source_version, dep_name, requirement, optional)
        if edge in seen_edges:
            return
        seen_edges.add(edge)
        dependency_count[package_type] += 1
        if not matched:
            missing.append(
                {
                    "format": package_type,
                    "source": source_name,
                    "source_version": source_version,
                    "dependency": dep_name,
                    "requirement": requirement,
                    "optional": str(optional).lower(),
                }
            )

    for item in entries:
        package_type = item["type"]
        name = item["name"]
        source_version = item["version"]
        if package_type == "nuget":
            metadata = json.loads(item["metadata"] or "{}")
            for framework, dependencies in (metadata.get("dependencies") or {}).items():
                for dep in dependencies or []:
                    dep_name = canonicalize_name(dep["id"])
                    requirement = dep.get("version") or ""
                    matcher = parse_nuget_range(requirement)
                    matched = any(matcher(v) for v in versions[package_type].get(dep_name, set()))
                    record(package_type, name, source_version, dep["id"], requirement, False, matched)

        elif package_type == "npm":
            metadata = json.loads(item["metadata"] or "{}")
            groups = (("dependencies", False), ("peer_dependencies", False))
            for key, optional in groups:
                for dep_name, requirement in (metadata.get(key) or {}).items():
                    if key == "peer_dependencies" and (metadata.get("peer_dependencies_meta") or {}).get(dep_name, {}).get("optional"):
                        continue
                    actual_name = dep_name
                    if str(requirement).startswith("npm:"):
                        alias = str(requirement)[4:]
                        actual_name = alias.rsplit("@", 1)[0] if "@" in alias else alias
                    key_name = actual_name.lower()
                    try:
                        matched = any(npm_matches(v, str(requirement)) for v in versions[package_type].get(key_name, set()))
                    except Exception as exc:
                        parse_errors.append((package_type, name, source_version, dep_name, requirement, str(exc)))
                        matched = False
                    record(package_type, name, source_version, actual_name, str(requirement), optional, matched)

        elif package_type == "pypi":
            requirements = []
            for filename, path in item["files"]:
                if filename.endswith(".whl"):
                    requirements.extend(wheel_requirements(path))
            for raw in sorted(set(requirements)):
                try:
                    req = Requirement(raw)
                    if not marker_applies(req):
                        continue
                    dep_name = canonicalize_name(req.name)
                    spec = req.specifier
                    matched = any(Version(v) in spec for v in versions[package_type].get(dep_name, set()))
                    record(package_type, name, source_version, req.name, str(spec), False, matched)
                except Exception as exc:
                    parse_errors.append((package_type, name, source_version, raw, "", str(exc)))

    return missing, parse_errors, dependency_count


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.parse_args()
    if not DB.exists():
        raise SystemExit(f"Gitea database not found: {DB}")
    if NpmSpec is None:
        raise SystemExit("Install semantic_version into the migration venv first")
    REPORT_DIR.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(f"file:{DB}?mode=ro", uri=True)
    versions, entries = load_packages(conn)
    missing, errors, dependency_count = audit(versions, entries)

    with (REPORT_DIR / "missing.csv").open("w", newline="", encoding="utf-8-sig") as handle:
        writer = csv.DictWriter(handle, fieldnames=("format", "source", "source_version", "dependency", "requirement", "optional"))
        writer.writeheader()
        writer.writerows(sorted(missing, key=lambda row: tuple(row.values())))
    with (REPORT_DIR / "parse-errors.csv").open("w", newline="", encoding="utf-8-sig") as handle:
        writer = csv.writer(handle)
        writer.writerow(("format", "source", "source_version", "dependency", "requirement", "error"))
        writer.writerows(errors)

    summary = {
        "versions": {package_type: sum(len(v) for v in names.values()) for package_type, names in versions.items()},
        "dependency_edges": dict(dependency_count),
        "missing_edges": {package_type: sum(1 for row in missing if row["format"] == package_type) for package_type in versions},
        "missing_names": {
            package_type: len({canonicalize_name(row["dependency"]) for row in missing if row["format"] == package_type})
            for package_type in versions
        },
        "parse_errors": len(errors),
    }
    (REPORT_DIR / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False), encoding="utf-8")
    print(json.dumps(summary, ensure_ascii=False))
    print(f"REPORT_DIR={REPORT_DIR}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
