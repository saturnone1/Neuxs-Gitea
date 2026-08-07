#!/usr/bin/env bash
# 폐쇄망 리눅스 클라이언트 설정
#
#   sudo ./setup-client.sh 10.10.10.50
#
# 실행 후에는 아래가 "원본 명령 그대로" 동작한다.
#   docker pull redis:8
#   docker pull mcr.microsoft.com/dotnet/sdk:10.0
#   pip install matplotlib
#   npm install express
#   dotnet add package Newtonsoft.Json
set -euo pipefail

NEXUS_IP="${1:-}"
NEXUS_UI_PORT="${2:-18081}"

if [[ -z "$NEXUS_IP" ]]; then
  echo "사용법: sudo $0 <NEXUS_서버_IP> [웹포트(기본 18081)]" >&2
  exit 1
fi
if [[ $EUID -ne 0 ]]; then
  echo "root 권한이 필요합니다. sudo 로 실행하세요." >&2
  exit 1
fi

NEXUS_URL="http://${NEXUS_IP}:${NEXUS_UI_PORT}"
STAMP="$(date +%Y%m%d-%H%M%S)"
backup() { [[ -f "$1" ]] && cp -a "$1" "$1.bak-$STAMP" && echo "  백업: $1.bak-$STAMP"; return 0; }

echo "=== Nexus: ${NEXUS_URL} ==="

# ---------------------------------------------------------------
# 1) Docker
# ---------------------------------------------------------------
echo "[1/5] Docker daemon.json"
mkdir -p /etc/docker
backup /etc/docker/daemon.json
cat > /etc/docker/daemon.json <<EOF
{
  "registry-mirrors": ["http://${NEXUS_IP}:5000"],
  "insecure-registries": [
    "${NEXUS_IP}:5000",
    "${NEXUS_IP}:5001",
    "${NEXUS_IP}:5002",
    "${NEXUS_IP}:5003",
    "${NEXUS_IP}:5004",
    "${NEXUS_IP}:${NEXUS_UI_PORT}",
    "mcr.microsoft.com",
    "ghcr.io",
    "quay.io"
  ]
}
EOF

# ---------------------------------------------------------------
# 2) hosts - 원본 레지스트리 도메인을 Nexus 서버로
#    (nginx 라우터가 Host 헤더를 보고 해당 저장소로 넘긴다)
# ---------------------------------------------------------------
echo "[2/5] /etc/hosts"
backup /etc/hosts
sed -i '/# >>> nexus-airgap >>>/,/# <<< nexus-airgap <<</d' /etc/hosts
cat >> /etc/hosts <<EOF
# >>> nexus-airgap >>>
${NEXUS_IP}  mcr.microsoft.com
${NEXUS_IP}  ghcr.io
${NEXUS_IP}  quay.io
# <<< nexus-airgap <<<
EOF

# ---------------------------------------------------------------
# 3) pip
# ---------------------------------------------------------------
echo "[3/5] /etc/pip.conf"
backup /etc/pip.conf
cat > /etc/pip.conf <<EOF
[global]
index-url = ${NEXUS_URL}/repository/pypi-group/simple
trusted-host = ${NEXUS_IP}
timeout = 60

[install]
trusted-host = ${NEXUS_IP}
EOF

# ---------------------------------------------------------------
# 4) npm  (로그인 사용자 + root 모두)
# ---------------------------------------------------------------
echo "[4/5] .npmrc"
write_npmrc() {
  local home="$1" owner="$2"
  [[ -d "$home" ]] || return 0
  backup "$home/.npmrc"
  cat > "$home/.npmrc" <<EOF
registry=${NEXUS_URL}/repository/npm-group/
strict-ssl=false
audit=false
fund=false
EOF
  chown "$owner" "$home/.npmrc"
  echo "  $home/.npmrc"
}
write_npmrc /root root
if [[ -n "${SUDO_USER:-}" ]]; then
  write_npmrc "$(getent passwd "$SUDO_USER" | cut -d: -f6)" "$SUDO_USER"
fi

# ---------------------------------------------------------------
# 5) NuGet
# ---------------------------------------------------------------
echo "[5/5] NuGet.Config"
write_nuget() {
  local home="$1" owner="$2"
  [[ -d "$home" ]] || return 0
  mkdir -p "$home/.nuget/NuGet"
  backup "$home/.nuget/NuGet/NuGet.Config"
  cat > "$home/.nuget/NuGet/NuGet.Config" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <packageSources>
    <clear />
    <add key="nexus" value="${NEXUS_URL}/repository/nuget-group/index.json" protocolVersion="3" />
  </packageSources>
</configuration>
EOF
  chown -R "$owner" "$home/.nuget"
  echo "  $home/.nuget/NuGet/NuGet.Config"
}
write_nuget /root root
if [[ -n "${SUDO_USER:-}" ]]; then
  write_nuget "$(getent passwd "$SUDO_USER" | cut -d: -f6)" "$SUDO_USER"
fi

# ---------------------------------------------------------------
echo
echo "Docker 데몬을 재시작합니다..."
systemctl restart docker || service docker restart || echo "  수동으로 docker 를 재시작하세요."
sleep 3

echo
echo "=== 확인 ==="
docker info 2>/dev/null | grep -A3 -i 'registry mirrors' || true
echo
echo "완료. 아래 명령으로 검증하세요:"
echo "  docker pull alpine:3.22"
echo "  docker pull mcr.microsoft.com/dotnet/runtime:8.0"
echo "  pip install --no-cache-dir requests"
echo "  npm install --no-save express"
