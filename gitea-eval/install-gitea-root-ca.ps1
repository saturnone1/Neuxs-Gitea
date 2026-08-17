[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$CertificatePath = (Join-Path $PSScriptRoot 'data\https\gitea-root-ca.crt'),

    [switch]$LocalMachine
)

$ErrorActionPreference = 'Stop'
$resolvedPath = (Resolve-Path -LiteralPath $CertificatePath).Path
$storeLocation = if ($LocalMachine) { 'Cert:\LocalMachine\Root' } else { 'Cert:\CurrentUser\Root' }

Import-Certificate -FilePath $resolvedPath -CertStoreLocation $storeLocation | Out-Null
Write-Host "Gitea/Harbor 공통 루트 CA를 설치했습니다: $storeLocation"
