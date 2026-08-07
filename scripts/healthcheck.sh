#!/usr/bin/env bash
# 복원 직후 자가 점검 (Linux)
#
#   ./scripts/healthcheck.sh                 # 로컬
#   ./scripts/healthcheck.sh 10.10.10.50     # 원격
#
# 설정만 확인하는 게 아니라 실제 pull / install 을 해 본다.
set -uo pipefail

NEXUS_HOST="${1:-localhost}"
UI_PORT="${2:-18081}"
BASE="http://${NEXUS_HOST}:${UI_PORT}"

PASS=0; FAIL=0
ok()   { echo "  [ OK ] $1"; PASS=$((PASS+1)); }
bad()  { echo "  [FAIL] $1"; FAIL=$((FAIL+1)); }
check(){ if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }

echo "=== 1. Nexus 기본 ==="
check "REST status"  "curl -sf $BASE/service/rest/v1/status"
check "웹 UI 응답"    "curl -sf -o /dev/null $BASE/"

echo
echo "=== 2. 저장소별 컴포넌트 수 ==="
repos=$(curl -sf "$BASE/service/rest/v1/repositories" | grep -o '"name" *: *"[^"]*"' | cut -d'"' -f4)
for r in $repos; do
  n=0; tok=""; page=0
  while :; do
    url="$BASE/service/rest/v1/components?repository=$r"
    [[ -n "$tok" ]] && url="$url&continuationToken=$tok"
    body=$(curl -sf "$url") || break
    cnt=$(grep -o '"id" *:' <<<"$body" | wc -l)
    n=$((n+cnt))
    tok=$(grep -o '"continuationToken" *: *"[^"]*"' <<<"$body" | cut -d'"' -f4)
    page=$((page+1))
    [[ -z "$tok" || $page -ge 200 ]] && break
  done
  printf "  %-20s %6s 개\n" "$r" "$n"
done

echo
echo "=== 3. docker 커넥터 포트 ==="
for p in 5000 5001 5002 5003 5004; do
  if curl -s -o /dev/null -D - "http://${NEXUS_HOST}:${p}/v2/" 2>/dev/null | grep -qi 'docker-distribution-api-version'; then
    ok "포트 $p /v2/ (registry/2.0)"
  else
    bad "포트 $p /v2/"
  fi
done

echo
echo "=== 4. nginx 라우터 (Host 헤더 분기) ==="
check "라우터 헬스" "curl -sf http://${NEXUS_HOST}/_router_health"
for h in mcr.microsoft.com ghcr.io quay.io; do
  if curl -s -o /dev/null -D - -H "Host: $h" "http://${NEXUS_HOST}/v2/" 2>/dev/null | grep -qi 'docker-distribution-api-version'; then
    ok "Host: $h -> 레지스트리"
  else
    bad "Host: $h -> 레지스트리"
  fi
done

echo
echo "=== 5. 실제 동작 시험 ==="
if command -v docker >/dev/null; then
  check "docker pull alpine:3.22"                        "docker pull alpine:3.22"
  check "docker pull mcr.microsoft.com/dotnet/runtime:8.0" "docker pull mcr.microsoft.com/dotnet/runtime:8.0"
else
  echo "  (docker 없음 - 건너뜀)"
fi
if command -v pip >/dev/null || command -v pip3 >/dev/null; then
  PIP=$(command -v pip3 || command -v pip)
  tmp=$(mktemp -d)
  check "pip download requests" "$PIP download requests -d $tmp --no-cache-dir -q"
  rm -rf "$tmp"
else
  echo "  (pip 없음 - 건너뜀)"
fi
if command -v npm >/dev/null; then
  check "npm view express version" "npm view express version"
else
  echo "  (npm 없음 - 건너뜀)"
fi

echo
echo "=== 결과: 성공 $PASS / 실패 $FAIL ==="
[[ $FAIL -eq 0 ]]
