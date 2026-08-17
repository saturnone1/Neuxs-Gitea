[CmdletBinding()]
param(
    [switch]$RequireRunning
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$baseDirectory = $PSScriptRoot
$legacyReportPath = Join-Path $baseDirectory 'harbor\migration\migration-report.json'
$reportPath = Join-Path $baseDirectory 'harbor\migration\project-reorganization-report.json'
$inventoryPath = Join-Path $baseDirectory 'harbor\migration\gitea-container-inventory.json'
$dataDirectory = Join-Path $baseDirectory 'harbor\data'
$registryDirectory = Join-Path $dataDirectory 'registry'
$databaseDirectory = Join-Path $dataDirectory 'database'

foreach ($path in @($legacyReportPath, $reportPath, $inventoryPath, $registryDirectory, $databaseDirectory)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Harbor 검증 대상이 없습니다: $path"
    }
}

$report = @(Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json)
$inventory = @(Get-Content -LiteralPath $inventoryPath -Raw | ConvertFrom-Json)
if ($inventory.Count -ne 85) {
    throw "Gitea 컨테이너 인벤토리가 85개가 아닙니다: $($inventory.Count)"
}
if ($report.Count -ne $inventory.Count) {
    throw "Harbor 이전 보고서 수가 인벤토리와 다릅니다: 보고서=$($report.Count), 인벤토리=$($inventory.Count)"
}
$failed = @($report | Where-Object {
        $_.Status -eq 'failed' -or
        [string]::IsNullOrWhiteSpace($_.ExpectedDigest) -or
        $_.ExpectedDigest -ne $_.NewDigest -or
        $_.NewDestination -match '/services/'
    })
if ($failed.Count -gt 0) {
    throw "Harbor 이전 보고서에 실패 또는 digest 불일치가 있습니다: $($failed.Count)개"
}

$inventoryKeys = @($inventory | ForEach-Object { "$($_.Name.ToLowerInvariant())`n$($_.Tag)" } | Sort-Object -Unique)
$reportKeys = @($report | ForEach-Object { "$($_.Name.ToLowerInvariant())`n$($_.Tag)" } | Sort-Object -Unique)
if ($inventoryKeys.Count -ne $reportKeys.Count -or (Compare-Object $inventoryKeys $reportKeys)) {
    throw 'Harbor 이전 보고서와 Gitea 컨테이너 인벤토리의 이미지/태그 목록이 다릅니다.'
}

$registryBlobDirectory = Join-Path $registryDirectory 'docker\registry\v2\blobs\sha256'
if (-not (Test-Path -LiteralPath $registryBlobDirectory)) {
    throw "Harbor registry blob 저장소가 없습니다: $registryBlobDirectory"
}
$blobCount = @(Get-ChildItem -LiteralPath $registryBlobDirectory -File -Recurse -Filter data).Count
if ($blobCount -eq 0) {
    throw 'Harbor registry blob 파일이 없습니다.'
}

if ($RequireRunning) {
    $health = Invoke-RestMethod -SkipCertificateCheck -Uri 'https://localhost:14543/api/v2.0/health' -TimeoutSec 10
    if ($health.status -ne 'healthy') {
        throw "Harbor 상태가 정상이 아닙니다: $($health.status)"
    }
}

$dataBytes = (Get-ChildItem -LiteralPath $dataDirectory -File -Recurse -Force | Measure-Object Length -Sum).Sum
Write-Host 'Harbor 데이터 검증 완료' -ForegroundColor Green
Write-Host "재구성 이미지 태그: $($report.Count)개 (digest 일치)"
Write-Host '프로젝트: mits3, docker.io, ghcr.io, mcr.microsoft.com (services/company 제거)'
Write-Host "Registry blob 파일: ${blobCount}개"
Write-Host "Harbor 데이터 용량: $([math]::Round($dataBytes / 1GB, 2)) GiB"
