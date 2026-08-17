import csv
import email
import json
import re
import sqlite3
import zipfile
from collections import Counter
from pathlib import Path

from packaging.requirements import Requirement
from packaging.utils import canonicalize_name
from packaging.version import InvalidVersion, Version

import importlib.util

root = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("audit", root / "audit-dependencies.py")
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)

conn = sqlite3.connect(f"file:{root / 'data/gitea/gitea.db'}?mode=ro", uri=True)
versions, entries = audit.load_packages(conn)
rows = []

for item in entries:
    if item["type"] == "npm":
        metadata = json.loads(item["metadata"] or "{}")
        groups = [("optionalDependency", metadata.get("optional_dependencies") or {})]
        optional_peers = {
            name: requirement
            for name, requirement in (metadata.get("peer_dependencies") or {}).items()
            if (metadata.get("peer_dependencies_meta") or {}).get(name, {}).get("optional")
        }
        groups.append(("optionalPeer", optional_peers))
        for kind, dependencies in groups:
            for name, requirement in dependencies.items():
                actual = name
                if str(requirement).startswith("npm:"):
                    alias = str(requirement)[4:]
                    actual = alias.rsplit("@", 1)[0] if "@" in alias else alias
                try:
                    matched = any(audit.npm_matches(v, str(requirement)) for v in versions["npm"].get(actual.lower(), set()))
                except Exception:
                    matched = False
                if not matched:
                    rows.append(("npm", kind, item["name"], item["version"], actual, str(requirement)))

    elif item["type"] == "pypi":
        requirements = set()
        for filename, path in item["files"]:
            if not filename.endswith(".whl"):
                continue
            try:
                with zipfile.ZipFile(path) as archive:
                    metadata_name = next(name for name in archive.namelist() if name.endswith(".dist-info/METADATA"))
                    message = email.message_from_bytes(archive.read(metadata_name))
                    requirements.update(message.get_all("Requires-Dist", []) or [])
            except (OSError, zipfile.BadZipFile, StopIteration):
                pass
        for raw in requirements:
            try:
                req = Requirement(raw)
            except Exception:
                continue
            marker = str(req.marker or "")
            if "extra" not in marker:
                continue
            name = canonicalize_name(req.name)
            try:
                matched = any(Version(v) in req.specifier for v in versions["pypi"].get(name, set()))
            except InvalidVersion:
                matched = False
            if not matched:
                extras = ",".join(sorted(set(re.findall(r'extra\s*==\s*["\']([^"\']+)', marker)))) or "extra"
                rows.append(("pypi", extras, item["name"], item["version"], req.name, str(req.specifier)))

output = root / "migration-work" / "dependency-audit" / "optional-candidates.csv"
with output.open("w", encoding="utf-8-sig", newline="") as handle:
    writer = csv.writer(handle)
    writer.writerow(("format", "kind_or_extra", "source", "source_version", "dependency", "requirement"))
    writer.writerows(sorted(set(rows)))

unique = Counter((fmt, dep.lower()) for fmt, _, _, _, dep, _ in rows)
print({"missing_optional_edges": len(set(rows)), "missing_optional_names": len(unique)})
for (fmt, dependency), count in unique.most_common(50):
    print(fmt, dependency, count)
print("REPORT", output)
