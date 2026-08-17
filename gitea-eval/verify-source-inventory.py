import csv
import sqlite3
from collections import Counter
from pathlib import Path

from packaging.utils import canonicalize_name
from packaging.version import InvalidVersion, Version

root = Path(__file__).resolve().parent
inventory_path = root / "migration-work" / "inventory.csv"
db_path = root / "data" / "gitea" / "gitea.db"


def normalized_version(fmt, value):
    if fmt in {"nuget", "pypi"}:
        try:
            return str(Version(value.split("+", 1)[0] if fmt == "nuget" else value))
        except InvalidVersion:
            return value.lower()
    return value


def key(fmt, name, version):
    normalized_name = canonicalize_name(name) if fmt in {"nuget", "pypi"} else name.lower()
    return fmt, normalized_name, normalized_version(fmt, version)


with inventory_path.open(encoding="utf-8-sig", newline="") as handle:
    inventory = list(csv.DictReader(handle))

prefixes = {
    "docker-hosted": "docker.io",
    "mcr-hosted": "mcr.microsoft.com",
    "ghcr-hosted": "ghcr.io",
    "quay-hosted": "quay.io",
}
expected = set()
for row in inventory:
    if row["format"] == "docker":
        expected.add(key("container", f"{prefixes[row['repository']]}/{row['name']}", row["version"]))
    else:
        expected.add(key(row["format"], row["name"], row["version"]))

conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
actual = {
    key(fmt, name, version)
    for fmt, name, version in conn.execute(
        "SELECT p.type,p.name,pv.version FROM package p "
        "JOIN package_version pv ON pv.package_id=p.id WHERE p.owner_id=1"
    )
    if version != "_upload"
}
missing = sorted(expected - actual)
print({"inventory_versions": len(expected), "present": len(expected) - len(missing), "missing": len(missing)})
print("MISSING_BY_FORMAT", dict(Counter(row[0] for row in missing)))
for row in missing[:50]:
    print("MISSING", row)
