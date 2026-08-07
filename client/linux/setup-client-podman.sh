#!/usr/bin/env bash
# Podman 을 쓰는 폐쇄망 리눅스 클라이언트 설정 (Rocky 9/10 기본 컨테이너 런타임)
#
#   sudo ./setup-client-podman.sh 10.10.10.50
#
# Podman 은 daemon.json 대신 registries.conf 를 쓰고, 짧은 이름(redis:8)의
# 검색 순서를 unqualified-search-registries 로 정한다.
set -euo pipefail

NEXUS_IP="${1:-}"
if [[ -z "$NEXUS_IP" ]]; then
  echo "사용법: sudo $0 <NEXUS_서버_IP>" >&2
  exit 1
fi
[[ $EUID -eq 0 ]] || { echo "root 권한이 필요합니다." >&2; exit 1; }

STAMP="$(date +%Y%m%d-%H%M%S)"
CONF=/etc/containers/registries.conf
mkdir -p /etc/containers
[[ -f "$CONF" ]] && cp -a "$CONF" "$CONF.bak-$STAMP" && echo "백업: $CONF.bak-$STAMP"

cat > "$CONF" <<EOF
# Nexus 폐쇄망 설정 ($(date +%F))

# 레지스트리 없이 쓴 이름(redis:8)은 docker.io 로 해석하고,
# docker.io 는 아래 mirror 로 돌린다.
unqualified-search-registries = ["docker.io"]

[[registry]]
prefix = "docker.io"
location = "docker.io"
[[registry.mirror]]
location = "${NEXUS_IP}:5000"
insecure = true

[[registry]]
prefix = "mcr.microsoft.com"
location = "${NEXUS_IP}:5002"
insecure = true

[[registry]]
prefix = "ghcr.io"
location = "${NEXUS_IP}:5003"
insecure = true

[[registry]]
prefix = "quay.io"
location = "${NEXUS_IP}:5004"
insecure = true

# 사내 이미지 push/pull 대상
[[registry]]
prefix = "${NEXUS_IP}:5001"
location = "${NEXUS_IP}:5001"
insecure = true
EOF

echo "작성: $CONF"
echo
echo "확인:"
echo "  podman pull redis:8"
echo "  podman pull mcr.microsoft.com/dotnet/sdk:10.0"
echo
echo "참고: Podman 은 prefix/location 방식이라 hosts 파일을 건드릴 필요가 없습니다."
