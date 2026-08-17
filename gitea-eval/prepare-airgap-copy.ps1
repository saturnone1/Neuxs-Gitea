[CmdletBinding()]
param(
    [switch]$RestartAfter
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$baseDirectory = $PSScriptRoot
$setupScript = Join-Path $baseDirectory 'setup-airgap-platform.ps1'
$harborVerifyScript = Join-Path $baseDirectory 'verify-harbor-data.ps1'
$harborDirectory = Join-Path $baseDirectory 'harbor\harbor'
$readyMarker = Join-Path $baseDirectory 'AIRGAP-COPY-READY.txt'

if (Test-Path -LiteralPath $readyMarker) {
    [System.IO.File]::Delete($readyMarker)
}

Push-Location $baseDirectory
try {
    Write-Host 'Harbor 실행 상태와 이전 보고서를 검사합니다...'
    & $harborVerifyScript -RequireRunning
    if (-not $?) {
        throw 'Harbor 실행 상태 또는 데이터 검증에 실패했습니다.'
    }

    Write-Host '일관된 복사본을 만들기 위해 Harbor를 정상 정지합니다...'
    Push-Location $harborDirectory
    try {
        & docker compose stop
        if ($LASTEXITCODE -ne 0) {
            throw "Harbor Compose 정지 실패 (종료 코드: $LASTEXITCODE)"
        }
    }
    finally {
        Pop-Location
    }

    Write-Host 'Gitea와 CI 러너를 정상 정지합니다...'
    & docker compose --profile ci stop
    if ($LASTEXITCODE -ne 0) {
        throw "Docker Compose 정지 실패 (종료 코드: $LASTEXITCODE)"
    }

    & $setupScript -ValidateOnly
    if (-not $?) {
        throw '폐쇄망 반입 사전점검에 실패했습니다.'
    }

    $manifestPath = Join-Path $baseDirectory 'SHA256SUMS.txt'
    $bundleFiles = Get-ChildItem -LiteralPath $baseDirectory -File -Recurse -Force |
        Where-Object { $_.FullName -notin @($readyMarker, $manifestPath) }
    $payloadBytes = ($bundleFiles | Measure-Object -Property Length -Sum).Sum
    $markerContent = @"
Gitea and Harbor airgap copy is ready.
ValidatedAtUtc=$([DateTime]::UtcNow.ToString('o'))
PayloadBytes=$payloadBytes
GiteaVersion=1.27.0
RunnerVersion=1.0.0
HarborVersion=2.15.2
ServerIP=10.29.43.66
HarborMigratedContainerTags=85
HarborProjects=mits3+docker.io+ghcr.io+mcr.microsoft.com
Documentation=README+7-role-guides
DockerClientHelper=docker-mits3
Validation=offline-images+sqlite+git+package-blobs+harbor-reorganization-report+harbor-registry-data
"@
    [System.IO.File]::WriteAllText($readyMarker, $markerContent, [System.Text.UTF8Encoding]::new($false))

    Write-Host ''
    Write-Host '폐쇄망 복사 준비가 완료되었습니다.' -ForegroundColor Green
    Write-Host "이제 다음 폴더 전체를 복사하세요: $baseDirectory"
    Write-Host '복사가 끝날 때까지 Docker Compose를 다시 시작하지 마세요.'
}
finally {
    if ($RestartAfter) {
        & docker compose up -d gitea
        if ($LASTEXITCODE -ne 0) {
            Write-Warning 'Gitea 재시작에 실패했습니다.'
        }
        else {
            Write-Host 'RestartAfter 옵션에 따라 Gitea를 다시 시작했습니다.'
        }
        Push-Location $harborDirectory
        try {
            & docker compose up -d
            if ($LASTEXITCODE -ne 0) {
                Write-Warning 'Harbor 재시작에 실패했습니다.'
            }
            else {
                Write-Host 'RestartAfter 옵션에 따라 Harbor를 다시 시작했습니다.'
            }
        }
        finally {
            Pop-Location
        }
    }
    Pop-Location
}
