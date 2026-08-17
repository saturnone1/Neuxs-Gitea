import json
import sqlite3
import urllib.parse
import urllib.request
from collections import Counter
from pathlib import Path

from packaging.utils import canonicalize_name
from packaging.version import InvalidVersion, Version

root = Path(__file__).resolve().parent
db_path = root / "data" / "gitea" / "gitea.db"
nexus = "http://localhost:18081"
repositories = {
    "npm-hosted": ("npm", None),
    "nuget-hosted": ("nuget", None),
    "pypi-hosted": ("pypi", None),
    "docker-hosted": ("container", "docker.io"),
    "mcr-hosted": ("container", "mcr.microsoft.com"),
    "ghcr-hosted": ("container", "ghcr.io"),
    "quay-hosted": ("container", "quay.io"),
}


def norm(fmt, name, version):
    if fmt in {"nuget", "pypi"}:
        name = canonicalize_name(name)
        try:
            version = str(Version(version.split("+", 1)[0] if fmt == "nuget" else version))
        except InvalidVersion:
            version = version.lower()
    elif fmt == "container":
        name, version = name.lower(), version.lower()
    else:
        name = name.lower()
    return fmt, name, version


def components(repository):
    token = None
    while True:
        query = {"repository": repository}
        if token:
            query["continuationToken"] = token
        url = f"{nexus}/service/rest/v1/components?{urllib.parse.urlencode(query)}"
        with urllib.request.urlopen(url, timeout=30) as response:
            page = json.load(response)
        yield from page.get("items", [])
        token = page.get("continuationToken")
        if not token:
            return


expected = set()
source_counts = Counter()
for repository, (fmt, prefix) in repositories.items():
    for component in components(repository):
        name, version = component["name"], component["version"]
        if fmt == "npm":
            npm_assets = [asset.get("npm") for asset in component.get("assets", []) if asset.get("npm")]
            if npm_assets:
                name, version = npm_assets[0]["name"], npm_assets[0]["version"]
            elif component.get("group"):
                name = f"@{component['group'].lstrip('@')}/{name}"
        elif fmt == "container":
            name = f"{prefix}/{name}"
        expected.add(norm(fmt, name, version))
        source_counts[fmt] += 1

conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
actual = {
    norm(fmt, name, version)
    for fmt, name, version in conn.execute(
        "SELECT p.type,p.name,pv.version FROM package p "
        "JOIN package_version pv ON pv.package_id=p.id WHERE p.owner_id=1"
    )
    if version != "_upload"
}
missing = sorted(expected - actual)
print({
    "nexus_versions": len(expected),
    "present": len(expected) - len(missing),
    "missing": len(missing),
    "source_counts": dict(source_counts),
})
for item in missing[:100]:
    print("MISSING", item)
