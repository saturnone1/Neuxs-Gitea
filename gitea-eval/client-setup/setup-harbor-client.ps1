[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$ServerIP = '10.29.43.66',

    [ValidateRange(1, 65535)]
    [int]$HarborPort = 14543
)

$ErrorActionPreference = 'Stop'
$certificatePath = Join-Path $PSScriptRoot 'gitea-root-ca.crt'
if (-not (Test-Path -LiteralPath $certificatePath)) {
    throw "루트 CA 파일이 없습니다: $certificatePath"
}

$parsed = $null
if (-not [System.Net.IPAddress]::TryParse($ServerIP, [ref]$parsed)) {
    throw "올바른 서버 IP를 입력하세요: $ServerIP"
}

$isAdministrator = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdministrator) {
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -ServerIP `"$ServerIP`" -HarborPort $HarborPort"
    Start-Process powershell.exe -Verb RunAs -ArgumentList $arguments
    return
}

Import-Certificate -FilePath $certificatePath -CertStoreLocation 'Cert:\LocalMachine\Root' | Out-Null
$registry = "${ServerIP}:$HarborPort"
$dockerCertificateDirectory = Join-Path 'C:\ProgramData\Docker\certs.d' $registry
[System.IO.Directory]::CreateDirectory($dockerCertificateDirectory) | Out-Null
[System.IO.File]::Copy($certificatePath, (Join-Path $dockerCertificateDirectory 'ca.crt'), $true)

$installDirectory = Join-Path $env:ProgramData 'Mits3Airgap'
$binDirectory = Join-Path $installDirectory 'bin'
[System.IO.Directory]::CreateDirectory($binDirectory) | Out-Null
$config = [ordered]@{ registry = $registry } | ConvertTo-Json
[System.IO.File]::WriteAllText(
    (Join-Path $installDirectory 'harbor.json'),
    $config,
    [System.Text.UTF8Encoding]::new($false)
)
foreach ($name in @('docker-mits3.ps1', 'docker-mits3.cmd')) {
    $source = Join-Path $PSScriptRoot $name
    if (-not (Test-Path -LiteralPath $source)) { throw "클라이언트 명령 파일이 없습니다: $source" }
    [System.IO.File]::Copy($source, (Join-Path $binDirectory $name), $true)
}
foreach ($legacyName in @('docker-mits3-pull.cmd', 'docker-mits3-push.cmd')) {
    $legacyPath = Join-Path $binDirectory $legacyName
    if (Test-Path -LiteralPath $legacyPath) { Remove-Item -LiteralPath $legacyPath -Force }
}
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
$pathParts = @($machinePath -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
if ($binDirectory -notin $pathParts) {
    [Environment]::SetEnvironmentVariable('Path', (($pathParts + $binDirectory) -join ';'), 'Machine')
}

Write-Host "Gitea/Harbor 공통 루트 CA 설치 완료" -ForegroundColor Green
Write-Host "Harbor Registry: $registry"
Write-Host 'Docker Desktop과 터미널을 다시 시작한 뒤 다음 명령을 실행하세요.'
Write-Host "docker login $registry"
Write-Host 'docker-mits3 pull mcr.microsoft.com/dotnet/sdk:10.0'
Write-Host 'docker-mits3 push my-service:1.0 mits3/my-service:1.0'
