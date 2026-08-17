#!/usr/bin/env bash
set -euo pipefail

server_ip="${1:-10.29.43.66}"
harbor_port="${2:-14543}"
script_dir="$(cd "$(dirname "$0")" && pwd)"
ca_source="${script_dir}/gitea-root-ca.crt"

if [[ ! -f "$ca_source" ]]; then
  echo "Root CA not found: $ca_source"
  exit 1
fi
if [[ "${EUID}" -ne 0 ]]; then
  echo "Run this script with sudo."
  exit 1
fi

if command -v update-ca-trust >/dev/null 2>&1; then
  install -m 0644 "$ca_source" /etc/pki/ca-trust/source/anchors/airgap-development-root-ca.crt
  update-ca-trust
elif command -v update-ca-certificates >/dev/null 2>&1; then
  install -m 0644 "$ca_source" /usr/local/share/ca-certificates/airgap-development-root-ca.crt
  update-ca-certificates
else
  echo "Unsupported CA trust mechanism. Install the CA manually."
  exit 1
fi

registry="${server_ip}:${harbor_port}"
install -d -m 0755 "/etc/docker/certs.d/${registry}"
install -m 0644 "$ca_source" "/etc/docker/certs.d/${registry}/ca.crt"

helper_source="${script_dir}/docker-mits3"
if [[ ! -f "$helper_source" ]]; then
  echo "Docker helper not found: $helper_source"
  exit 1
fi
cat > /etc/mits3-airgap.conf <<EOF
MITS3_HARBOR_REGISTRY='${registry}'
EOF
chmod 0644 /etc/mits3-airgap.conf
install -d -m 0755 /usr/local/libexec
install -m 0755 "$helper_source" /usr/local/bin/docker-mits3
rm -f /usr/local/bin/docker-mits3-pull /usr/local/bin/docker-mits3-push

if systemctl is-active --quiet docker; then
  systemctl restart docker
fi

echo "Gitea/Harbor root CA installed."
echo "Run: docker login ${registry}"
echo "Pull: docker-mits3 pull mcr.microsoft.com/dotnet/sdk:10.0"
echo "Push: docker-mits3 push my-service:1.0 mits3/my-service:1.0"
