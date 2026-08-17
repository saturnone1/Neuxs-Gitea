#!/bin/sh
set -eu

db=/data/gitea/gitea.db
packages=/data/gitea/packages

if [ ! -f "$db" ]; then
    echo "Gitea SQLite DB가 없습니다: $db" >&2
    exit 1
fi

db_result="$(sqlite3 "$db" 'PRAGMA quick_check;')"
if [ "$db_result" != "ok" ]; then
    echo "SQLite quick_check 실패: $db_result" >&2
    exit 1
fi

checked=0
sqlite3 -separator '|' "$db" 'SELECT hash_sha256, size FROM package_blob ORDER BY id;' |
while IFS='|' read -r hash expected_size; do
    first="$(printf '%s' "$hash" | cut -c1-2)"
    second="$(printf '%s' "$hash" | cut -c3-4)"
    blob="$packages/$first/$second/$hash"

    if [ ! -f "$blob" ]; then
        echo "패키지 blob 누락: $hash" >&2
        exit 1
    fi

    actual_size="$(stat -c '%s' "$blob")"
    if [ "$actual_size" != "$expected_size" ]; then
        echo "패키지 blob 크기 불일치: $hash ($actual_size != $expected_size)" >&2
        exit 1
    fi

    actual_hash="$(sha256sum "$blob" | cut -d ' ' -f 1)"
    if [ "$actual_hash" != "$hash" ]; then
        echo "패키지 blob SHA-256 불일치: $hash" >&2
        exit 1
    fi

    checked=$((checked + 1))
    if [ $((checked % 500)) -eq 0 ]; then
        echo "패키지 blob 검증 진행: $checked"
    fi
done

repo_count=0
if [ -d /data/git/repositories ]; then
    find /data/git/repositories -type d -name '*.git' |
    while IFS= read -r repo; do
        git --git-dir="$repo" fsck --full --no-dangling
        repo_count=$((repo_count + 1))
    done
fi

if [ -d /data/git/repositories/actions/checkout.git ]; then
    git --git-dir=/data/git/repositories/actions/checkout.git show-ref --verify --quiet refs/tags/v4
fi

echo "Gitea 데이터 검증 완료"
