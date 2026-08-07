#!/usr/bin/env bash
# 폐쇄망 서버 복원 (Linux)
#
#   sudo ./scripts/restore.sh
#
# 분할 파일을 합본으로 만들지 않고 tar 에 그대로 흘려보낸다.
# (합본을 만들면 디스크가 3배로 필요하다: 분할본 + 합본 + 압축해제)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PAYLOAD="$HERE/payload"
SERVER="$HERE/server"

echo "=== Nexus 폐쇄망 복원 ==="
echo "패키지 위치: $HERE"
echo

# ---------------------------------------------------------------
# 0) 사전 점검
# ---------------------------------------------------------------
command -v docker >/dev/null || { echo "docker 가 필요합니다." >&2; exit 1; }
docker compose version >/dev/null 2>&1 || { echo "docker compose (v2) 가 필요합니다." >&2; exit 1; }
[[ $EUID -eq 0 ]] || { echo "root 권한이 필요합니다 (소유권 변경 때문)." >&2; exit 1; }

shopt -s nullglob
PARTS=("$PAYLOAD"/nexus-data.tar.part*)
shopt -u nullglob
[[ ${#PARTS[@]} -gt 0 ]] || { echo "$PAYLOAD 에 nexus-data.tar.part* 가 없습니다." >&2; exit 1; }

total=0
for p in "${PARTS[@]}"; do total=$(( total + $(stat -c%s "$p") )); done
need_gb=$(( total / 1024 / 1024 / 1024 + 5 ))
avail_gb=$(df -BG --output=avail "$SERVER" | tail -1 | tr -dc '0-9')
echo "분할본 ${#PARTS[@]} 개 / 합계 $(( total / 1024 / 1024 / 1024 ))GB"
echo "필요 여유공간 약 ${need_gb}GB / 현재 ${avail_gb}GB"
if (( avail_gb < need_gb )); then
  echo "디스크 공간이 부족합니다." >&2
  exit 1
fi

# ---------------------------------------------------------------
# 1) 분할 파일 및 Docker 이미지 개별 무결성 검증
#    이전 반입에서 "패키지가 깨져 있던" 문제의 1차 방어선.
# ---------------------------------------------------------------
echo "[1/6] payload 파일 SHA256 검증"
( cd "$PAYLOAD" && sha256sum -c SHA256SUMS.txt )
echo "  OK"

# ---------------------------------------------------------------
# 2) 이어붙인 전체 스트림의 SHA256 검증 (합본 파일은 만들지 않음)
# ---------------------------------------------------------------
echo "[2/6] 전체 스트림 SHA256 검증"
expected="$(cut -d' ' -f1 < "$PAYLOAD/nexus-data.tar.sha256")"
actual="$(cat "${PARTS[@]}" | sha256sum | cut -d' ' -f1)"
if [[ "$expected" != "$actual" ]]; then
  echo "  불일치!" >&2
  echo "    기대: $expected" >&2
  echo "    실제: $actual" >&2
  echo "  매체 전송 중 손상되었습니다. 다시 복사하세요." >&2
  exit 1
fi
echo "  OK"

# ---------------------------------------------------------------
# 3) 압축 해제 (스트리밍)
# ---------------------------------------------------------------
echo "[3/6] nexus-data 압축 해제 (수 분 소요)"
if [[ -d "$SERVER/nexus-data" ]]; then
  ts="$(date +%Y%m%d-%H%M%S)"
  echo "  기존 nexus-data 를 nexus-data.old-$ts 로 옮깁니다."
  mv "$SERVER/nexus-data" "$SERVER/nexus-data.old-$ts"
fi
cat "${PARTS[@]}" | tar -xf - -C "$SERVER"
echo "  완료"

# ---------------------------------------------------------------
# 4) 소유권
#    sonatype/nexus3 컨테이너는 uid 200 (nexus) 으로 돌기 때문에
#    이걸 빼먹으면 기동 직후 권한 오류로 죽는다.
# ---------------------------------------------------------------
echo "[4/6] 소유권 200:200 설정"
chown -R 200:200 "$SERVER/nexus-data"

# ---------------------------------------------------------------
# 5) 이미지 로드
# ---------------------------------------------------------------
echo "[5/6] Docker 이미지 로드"
for img in "$PAYLOAD"/*.image.tar; do
  [[ -e "$img" ]] || continue
  echo "  $(basename "$img")"
  docker load -i "$img" | tail -1
done

# ---------------------------------------------------------------
# 6) 기동
# ---------------------------------------------------------------
echo "[6/6] 기동"
[[ -f "$SERVER/.env" ]] || cp "$SERVER/.env.example" "$SERVER/.env"
( cd "$SERVER" && docker compose up -d )

UI_PORT="$(grep -E '^NEXUS_UI_PORT=' "$SERVER/.env" | cut -d= -f2 | tr -dc '0-9')"
UI_PORT="${UI_PORT:-18081}"

echo
echo "Nexus 기동 대기 중 (최대 5분)..."
for _ in $(seq 1 60); do
  if curl -sf "http://localhost:${UI_PORT}/service/rest/v1/status" >/dev/null 2>&1; then
    echo "  기동 완료"
    break
  fi
  sleep 5
done

echo
echo "=== 다음 단계 ==="
echo "  1) ./scripts/healthcheck.sh"
echo "  2) 클라이언트 PC 에서:"
echo "       sudo ./client/linux/setup-client.sh <이 서버 IP>          # Docker"
echo "       sudo ./client/linux/setup-client-podman.sh <이 서버 IP>   # Podman"
