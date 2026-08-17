[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$ServerIP = '10.29.43.66',

    [ValidateRange(1, 65535)]
    [int]$GiteaHttpsPort = 14500,

    [ValidateRange(1, 65535)]
    [int]$GiteaSshPort = 14522,

    [ValidateRange(1, 65535)]
    [int]$HarborHttpsPort = 14543,

    [ValidateRange(1, 65535)]
    [int]$HarborHttpPort = 14580,

    [switch]$OpenFirewall,

    [switch]$ValidateOnly
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$selectedPorts = @($GiteaHttpsPort, $GiteaSshPort, $HarborHttpsPort, $HarborHttpPort)
if (($selectedPorts | Sort-Object -Unique).Count -ne $selectedPorts.Count) {
    throw 'Gitea/Harbor 호스트 포트는 서로 중복될 수 없습니다.'
}

$baseDirectory = $PSScriptRoot
$giteaSetup = Join-Path $baseDirectory 'setup-airgap-gitea.ps1'
$harborConfigure = Join-Path $baseDirectory 'configure-harbor.ps1'
$harborVerify = Join-Path $baseDirectory 'verify-harbor-data.ps1'
$harborImageArchive = Join-Path $baseDirectory 'harbor\harbor\harbor.v2.15.2.tar.gz'
$harborInstallerArchive = Join-Path $baseDirectory 'harbor\harbor-offline-installer-v2.15.2.tgz'
$expectedHarborImageHash = '9DAD46D2DF081E35137E48AC456189D25358CAC637D71ABE37776D81F21C8A89'
$expectedHarborInstallerHash = '67517E0BA4A3F9DB90731AA560DACBC0B24A0DE04D5A1B428C7D32EA96656432'

foreach ($item in @(
        @{ Path = $harborImageArchive; Hash = $expectedHarborImageHash; Name = 'Harbor 이미지 번들' },
        @{ Path = $harborInstallerArchive; Hash = $expectedHarborInstallerHash; Name = 'Harbor 공식 오프라인 설치본' }
    )) {
    if (-not (Test-Path -LiteralPath $item.Path)) {
        throw "$($item.Name)이 없습니다: $($item.Path)"
    }
    $actualHash = (Get-FileHash -LiteralPath $item.Path -Algorithm SHA256).Hash
    if ($actualHash -ne $item.Hash) {
        throw "$($item.Name) SHA-256 불일치. 예상=$($item.Hash), 실제=$actualHash"
    }
}

& $giteaSetup -ValidateOnly
if (-not $?) { throw 'Gitea 사전점검에 실패했습니다.' }
& $harborVerify
if (-not $?) { throw 'Harbor 데이터 사전점검에 실패했습니다.' }

if ($ValidateOnly) {
    Write-Host 'Gitea + Harbor 폐쇄망 플랫폼 사전점검 완료' -ForegroundColor Green
    return
}

while ($true) {
    if ([string]::IsNullOrWhiteSpace($ServerIP)) {
        $ServerIP = Read-Host '폐쇄망 서버의 최종 IP를 입력하세요 (Gitea와 Harbor 공통)'
    }
    $parsedIP = $null
    if ([System.Net.IPAddress]::TryParse($ServerIP.Trim(), [ref]$parsedIP)) {
        $ServerIP = $parsedIP.ToString()
        break
    }
    Write-Warning "올바른 IP 주소가 아닙니다: $ServerIP"
    $ServerIP = ''
}

Write-Host 'Harbor 2.15.2 오프라인 이미지를 Docker에 불러오는 중입니다...'
& docker load --input $harborImageArchive
if ($LASTEXITCODE -ne 0) { throw 'Harbor 이미지 로드에 실패했습니다.' }

$giteaArguments = @('-ServerIP', $ServerIP, '-HttpsPort', $GiteaHttpsPort, '-SshPort', $GiteaSshPort)
if ($OpenFirewall) { $giteaArguments += '-OpenFirewall' }
& $giteaSetup @giteaArguments
if (-not $?) { throw 'Gitea 설정에 실패했습니다.' }

& $harborConfigure -TargetHost $ServerIP -HttpsPort $HarborHttpsPort -HttpPort $HarborHttpPort
if (-not $?) { throw 'Harbor 설정에 실패했습니다.' }

for ($attempt = 1; $attempt -le 60; $attempt++) {
    try {
        $health = Invoke-RestMethod -SkipCertificateCheck -Uri "https://localhost:$HarborHttpsPort/api/v2.0/health" -TimeoutSec 5
        if ($health.status -eq 'healthy') { break }
    }
    catch {}
    if ($attempt -eq 60) { throw 'Harbor가 제한 시간 안에 정상 상태가 되지 않았습니다.' }
    Start-Sleep -Seconds 2
}

if ($OpenFirewall) {
    $ruleName = 'Harbor Airgap HTTP and HTTPS'
    & netsh advfirewall firewall delete rule name="$ruleName" *> $null
    & netsh advfirewall firewall add rule name="$ruleName" dir=in action=allow protocol=TCP localport="$HarborHttpsPort,$HarborHttpPort"
    if ($LASTEXITCODE -ne 0) { throw 'Harbor Windows 방화벽 규칙 추가에 실패했습니다.' }
}

$urlHost = if ($parsedIP.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) { "[$ServerIP]" } else { $ServerIP }
Write-Host ''
Write-Host '폐쇄망 개발 플랫폼 설정 완료' -ForegroundColor Green
Write-Host "Gitea: https://${urlHost}:$GiteaHttpsPort/"
Write-Host "Gitea SSH: ${urlHost}:$GiteaSshPort"
Write-Host "Harbor: https://${urlHost}:$HarborHttpsPort/"
Write-Host "Harbor HTTP 리다이렉트: http://${urlHost}:$HarborHttpPort/"
Write-Host 'Harbor 프로젝트: docker.io, mcr.microsoft.com, ghcr.io, mits3 (비공개)'
Write-Host "클라이언트 배포 폴더: $(Join-Path $baseDirectory 'client-setup')"
