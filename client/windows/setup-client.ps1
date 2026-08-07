<#
  폐쇄망 Windows 클라이언트 설정

      관리자 PowerShell 에서:
      .\setup-client.ps1 -NexusIp 10.10.10.50

  실행 후 아래가 "원본 명령 그대로" 동작한다.
      docker pull redis:8
      docker pull mcr.microsoft.com/dotnet/sdk:10.0
      pip install matplotlib
      npm install express
      dotnet add package Newtonsoft.Json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$NexusIp,
    [int]$NexusUiPort = 18081,
    [switch]$SkipDockerRestart
)

$ErrorActionPreference = 'Stop'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw '관리자 권한 PowerShell 에서 실행하세요.' }

$nexusUrl = "http://${NexusIp}:$NexusUiPort"
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
function Backup-File([string]$p) {
    if (Test-Path $p) { Copy-Item $p "$p.bak-$stamp" -Force; "  백업: $p.bak-$stamp" }
}

"=== Nexus: $nexusUrl ==="

# ---------------------------------------------------------------
# 1) Docker Desktop / Docker Engine
# ---------------------------------------------------------------
"[1/5] daemon.json"
$daemonPaths = @(
    "$env:ProgramData\docker\config\daemon.json",   # Windows 컨테이너 / Docker Engine
    "$env:USERPROFILE\.docker\daemon.json"          # Docker Desktop (WSL2 백엔드)
)
$daemonJson = [ordered]@{
    'registry-mirrors'    = @("http://${NexusIp}:5000")
    'insecure-registries' = @(
        "${NexusIp}:5000", "${NexusIp}:5001", "${NexusIp}:5002",
        "${NexusIp}:5003", "${NexusIp}:5004", "${NexusIp}:$NexusUiPort",
        'mcr.microsoft.com', 'ghcr.io', 'quay.io'
    )
} | ConvertTo-Json -Depth 5

foreach ($p in $daemonPaths) {
    New-Item -ItemType Directory -Force -Path (Split-Path $p) | Out-Null
    Backup-File $p
    Set-Content -Path $p -Value $daemonJson -Encoding UTF8
    "  $p"
}
"  참고: Docker Desktop 을 쓰면 Settings > Docker Engine 화면에도 같은 내용이 보여야 합니다."

# ---------------------------------------------------------------
# 2) hosts
# ---------------------------------------------------------------
"[2/5] hosts"
$hosts = "$env:SystemRoot\System32\drivers\etc\hosts"
Backup-File $hosts
$content = Get-Content $hosts -Raw -ErrorAction SilentlyContinue
if ($null -eq $content) { $content = '' }
# 기존 블록 제거 후 재작성
$content = [regex]::Replace($content, '(?ms)^# >>> nexus-airgap >>>.*?# <<< nexus-airgap <<<\r?\n?', '')
$block = @"
# >>> nexus-airgap >>>
$NexusIp  mcr.microsoft.com
$NexusIp  ghcr.io
$NexusIp  quay.io
# <<< nexus-airgap <<<
"@
Set-Content -Path $hosts -Value ($content.TrimEnd() + "`r`n" + $block) -Encoding ASCII
"  $hosts"

# ---------------------------------------------------------------
# 3) pip
# ---------------------------------------------------------------
"[3/5] pip.ini"
$pipDir = "$env:APPDATA\pip"
New-Item -ItemType Directory -Force -Path $pipDir | Out-Null
$pipIni = Join-Path $pipDir 'pip.ini'
Backup-File $pipIni
@"
[global]
index-url = $nexusUrl/repository/pypi-group/simple
trusted-host = $NexusIp
timeout = 60
"@ | Set-Content -Path $pipIni -Encoding UTF8
"  $pipIni"

# ---------------------------------------------------------------
# 4) npm
# ---------------------------------------------------------------
"[4/5] .npmrc"
$npmrc = "$env:USERPROFILE\.npmrc"
Backup-File $npmrc
@"
registry=$nexusUrl/repository/npm-group/
strict-ssl=false
audit=false
fund=false
"@ | Set-Content -Path $npmrc -Encoding UTF8
"  $npmrc"

# ---------------------------------------------------------------
# 5) NuGet
# ---------------------------------------------------------------
"[5/5] NuGet.Config"
$nugetDir = "$env:APPDATA\NuGet"
New-Item -ItemType Directory -Force -Path $nugetDir | Out-Null
$nugetCfg = Join-Path $nugetDir 'NuGet.Config'
Backup-File $nugetCfg
@"
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <packageSources>
    <clear />
    <add key="nexus" value="$nexusUrl/repository/nuget-group/index.json" protocolVersion="3" />
  </packageSources>
</configuration>
"@ | Set-Content -Path $nugetCfg -Encoding UTF8
"  $nugetCfg"

# ---------------------------------------------------------------
if (-not $SkipDockerRestart) {
    ""
    "Docker 재시작 중..."
    $svc = Get-Service -Name 'com.docker.service', 'docker' -ErrorAction SilentlyContinue
    if ($svc) {
        $svc | Restart-Service -Force -ErrorAction SilentlyContinue
        "  서비스 재시작 완료. Docker Desktop 을 쓰면 트레이에서 Restart 도 한 번 눌러주세요."
    } else {
        "  Docker 서비스를 찾지 못했습니다. Docker Desktop 을 수동으로 재시작하세요."
    }
}

""
"완료. 아래 명령으로 검증하세요:"
"  docker pull alpine:3.22"
"  docker pull mcr.microsoft.com/dotnet/runtime:8.0"
"  pip install --no-cache-dir requests"
"  npm install --no-save express"
