import csv
import importlib.util
import json
import urllib.parse
import urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

root = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("fill", root / "fill-missing-dependencies.py")
fill = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fill)
audit = fill._audit_module

report = root / "migration-work" / "dependency-audit" / "optional-candidates.csv"
with report.open(encoding="utf-8-sig", newline="") as handle:
    rows = list(csv.DictReader(handle))

priority = {name.lower() for name in (
    "fastapi-cli", "python-multipart", "email-validator", "pydantic-extra-types",
    "httptools", "watchfiles", "uvloop", "h2", "socksio", "pysocks", "brotli",
    "aiodns", "s3fs", "psycopg2", "mysqlclient", "pymongo-auth-aws",
    "sentencepiece", "librosa", "soundfile", "av", "@types/react", "canvas",
    "@react-native-community/cli", "@react-native/metro-config",
    "sass-embedded-win32-x64", "sass-embedded-linux-x64",
    "@napi-rs/snappy-win32-x64-msvc", "@napi-rs/snappy-linux-x64-gnu",
)}


def head_size(url):
    request = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "gitea-airgap-size-audit/1"})
    with urllib.request.urlopen(request, timeout=30) as response:
        return int(response.headers.get("Content-Length") or 0)


def estimate_pypi(item):
    name, requirements = item
    plans = fill.select_pypi_versions(name, requirements)
    files = []
    for version, available in plans:
        files.extend(fill.select_pypi_files(available))
    return name, sum(int(row.get("size") or 0) for row in files), len(files)


def estimate_npm(item):
    name, requirements = item
    encoded = urllib.parse.quote(name, safe="")
    data = fill.request_json(f"https://registry.npmjs.org/{encoded}")
    selected = {}
    for requirement in sorted(set(requirements)):
        matches = []
        for version, metadata in data.get("versions", {}).items():
            try:
                if audit.npm_matches(version, requirement or "*"):
                    matches.append((audit.SemVersion.coerce(version, partial=False), version, metadata))
            except Exception:
                pass
        if not matches:
            raise RuntimeError(f"no npm match: {name}@{requirement}")
        _, version, metadata = max(matches)
        selected[version] = metadata
    total = 0
    for metadata in selected.values():
        tarball = (metadata.get("dist") or {}).get("tarball")
        if tarball:
            total += head_size(tarball)
    return name, total, len(selected)


grouped = {"npm": defaultdict(list), "pypi": defaultdict(list)}
for row in rows:
    fmt = row["format"]
    if fmt not in grouped:
        continue
    key = row["dependency"].lower().replace("_", "-") if fmt == "pypi" else row["dependency"].lower()
    grouped[fmt][key].append(row["requirement"] or "")

results = []
errors = []
tasks = []
with ThreadPoolExecutor(max_workers=16) as pool:
    for item in grouped["pypi"].items():
        tasks.append(("pypi", pool.submit(estimate_pypi, item)))
    for item in grouped["npm"].items():
        tasks.append(("npm", pool.submit(estimate_npm, item)))
    for fmt, future in tasks:
        try:
            name, size, file_count = future.result()
            results.append((fmt, name, size, file_count))
        except Exception as exc:
            errors.append((fmt, str(exc)))


def summary(selected):
    return {
        "packages": len(selected),
        "files_or_versions": sum(row[3] for row in selected),
        "bytes": sum(row[2] for row in selected),
        "GiB": round(sum(row[2] for row in selected) / (1024 ** 3), 3),
    }


all_summary = summary(results)
priority_rows = [row for row in results if row[1].lower() in priority]
print("ALL", json.dumps(all_summary, ensure_ascii=False))
print("PRIORITY", json.dumps(summary(priority_rows), ensure_ascii=False))
print("ERRORS", len(errors))
for error in errors[:50]:
    print("ERROR", error)
print("LARGEST")
for fmt, name, size, count in sorted(results, key=lambda row: row[2], reverse=True)[:30]:
    print(fmt, name, round(size / (1024 ** 3), 3), count)
