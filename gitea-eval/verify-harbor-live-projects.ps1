[CmdletBinding()]
param(
    [string]$HarborApiBase = 'https://localhost:14543',
    [string]$HarborRegistry = 'host.docker.internal:14543'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$baseDirectory = $PSScriptRoot
$configPath = Join-Path $baseDirectory 'harbor\harbor\harbor.yml'
$reportPath = Join-Path $baseDirectory 'harbor\migration\project-reorganization-report.json'
$config = [System.IO.File]::ReadAllText($configPath)
$match = [regex]::Match($config, '(?m)^harbor_admin_password:\s*([^\r\n#]+)')
if (-not $match.Success) { throw 'harbor.yml에서 관리자 비밀번호를 읽지 못했습니다.' }
$password = $match.Groups[1].Value.Trim()

try {
    $pair = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("admin:$password"))
    $headers = @{ Authorization = "Basic $pair" }
    $health = Invoke-RestMethod -SkipCertificateCheck -Uri "$HarborApiBase/api/v2.0/health" -TimeoutSec 10
    if ($health.status -ne 'healthy') { throw "Harbor 상태가 정상이 아닙니다: $($health.status)" }

    $projectsResponse = Invoke-WebRequest -SkipCertificateCheck `
        -Uri "$HarborApiBase/api/v2.0/projects?page=1&page_size=100" -Headers $headers
    $projects = @($projectsResponse.Content | ConvertFrom-Json)
    $projectNames = @($projects.name | Sort-Object)
    if ($projectNames -contains 'services') { throw 'services 프로젝트가 아직 남아 있습니다.' }
    if ($projectNames -contains 'company') { throw 'company 프로젝트가 아직 남아 있습니다.' }
    foreach ($required in @('mits3', 'docker.io', 'ghcr.io', 'mcr.microsoft.com')) {
        if ($projectNames -notcontains $required) { throw "필수 Harbor 프로젝트가 없습니다: $required" }
    }

    $report = @(Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json)
    if ($report.Count -ne 85) { throw "재구성 보고서가 85개가 아닙니다: $($report.Count)" }

    $index = 0
    foreach ($entry in $report) {
        $index++
        $reference = "docker://${HarborRegistry}/$($entry.NewDestination -replace '^harbor/', '')"
        $inspection = & docker run --rm quay.io/skopeo/stable:latest inspect `
            --tls-verify=false --creds "admin:$password" $reference 2>&1
        if ($LASTEXITCODE -ne 0) { throw "이미지 inspect 실패: $reference" }
        $info = ($inspection -join [Environment]::NewLine) | ConvertFrom-Json
        if ($info.Digest -ne $entry.ExpectedDigest) {
            throw "manifest digest 불일치: $reference"
        }
        if (($index % 20) -eq 0) { Write-Host "Harbor live 검증: $index/$($report.Count)" }
    }

    Write-Host "Harbor live 프로젝트/manifest 검증 완료: $($report.Count)/$($report.Count)" -ForegroundColor Green
    Write-Host "프로젝트: $($projectNames -join ', ')"
}
finally {
    $password = $null
}
