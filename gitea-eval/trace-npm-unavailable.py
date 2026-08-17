import csv
import json
import sqlite3
from collections import defaultdict, deque
from pathlib import Path

root = Path(__file__).resolve().parent
db = root / "data" / "gitea" / "gitea.db"
inventory = root / "migration-work" / "inventory.csv"

original = set()
with inventory.open(encoding="utf-8-sig", newline="") as handle:
    for row in csv.DictReader(handle):
        if row["format"] == "npm":
            original.add((row["name"].lower(), row["version"]))

reverse = defaultdict(set)
reverse_specs = defaultdict(list)
nodes = set()
conn = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
for name, version, raw in conn.execute(
    "SELECT p.name, pv.version, pv.metadata_json FROM package p "
    "JOIN package_version pv ON pv.package_id=p.id WHERE p.type='npm' AND p.owner_id=1"
):
    node = (name.lower(), version)
    nodes.add(node)
    metadata = json.loads(raw or "{}")
    for group in ("dependencies", "peer_dependencies"):
        for dependency, requirement in (metadata.get(group) or {}).items():
            reverse[dependency.lower()].add(node)
            reverse_specs[dependency.lower()].append((node, requirement))

targets = ["@smithy/core", "@smithy/types"]
queue = deque((target, [target]) for target in targets)
seen = set(targets)
found = []
while queue:
    dependency, path = queue.popleft()
    for parent in sorted(reverse.get(dependency, ())):
        parent_name, parent_version = parent
        next_path = [f"{parent_name}@{parent_version}", *path]
        if parent in original:
            found.append(next_path)
        if parent_name not in seen:
            seen.add(parent_name)
            queue.append((parent_name, next_path))

for path in found:
    print(" -> ".join(path))
print(f"ORIGINAL_ROOT_PATHS={len(found)}")

problem_sources = {
    "@smithy/abort-controller", "@smithy/is-array-buffer", "@smithy/querystring-builder",
    "@smithy/querystring-parser", "@smithy/service-error-classification",
    "@smithy/util-buffer-from", "@smithy/util-hex-encoding", "@smithy/util-uri-escape",
}
for source in sorted(problem_sources):
    print(f"SOURCE {source}")
    for (parent_name, parent_version), requirement in sorted(reverse_specs.get(source, [])):
        print(f"  {parent_name}@{parent_version}: {requirement}")
