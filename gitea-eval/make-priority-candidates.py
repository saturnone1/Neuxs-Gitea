import csv
from pathlib import Path

root = Path(__file__).resolve().parent
source = root / "migration-work" / "dependency-audit" / "optional-candidates.csv"
target = root / "migration-work" / "dependency-audit" / "priority-candidates.csv"

priority = {name.lower() for name in (
    "fastapi-cli", "python-multipart", "email-validator", "pydantic-extra-types",
    "httptools", "watchfiles", "uvloop", "h2", "socksio", "pysocks", "brotli",
    "aiodns", "s3fs", "psycopg2", "mysqlclient", "pymongo-auth-aws",
    "sentencepiece", "librosa", "soundfile", "av", "@types/react", "canvas",
    "@react-native-community/cli", "@react-native/metro-config",
    "sass-embedded-win32-x64", "sass-embedded-linux-x64",
    "@napi-rs/snappy-win32-x64-msvc", "@napi-rs/snappy-linux-x64-gnu",
)}

with source.open(encoding="utf-8-sig", newline="") as handle:
    candidates = list(csv.DictReader(handle))

selected = []
seen = set()
for row in candidates:
    if row["dependency"].lower() not in priority:
        continue
    key = (row["format"], row["dependency"].lower(), row["requirement"])
    if key in seen:
        continue
    seen.add(key)
    selected.append({
        "format": row["format"],
        "source": row["source"],
        "source_version": row["source_version"],
        "dependency": row["dependency"],
        "requirement": row["requirement"],
        "optional": "true",
    })

with target.open("w", encoding="utf-8-sig", newline="") as handle:
    writer = csv.DictWriter(handle, fieldnames=(
        "format", "source", "source_version", "dependency", "requirement", "optional"
    ))
    writer.writeheader()
    writer.writerows(selected)

print(f"ROWS={len(selected)} PACKAGES={len({(r['format'], r['dependency'].lower()) for r in selected})}")
print(target)
