[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Action,

    [Parameter(Position = 1)]
    [string]$Image,

    [Parameter(Position = 2)]
    [string]$Repository
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($Action -notin @('pull', 'push') -or [string]::IsNullOrWhiteSpace($Image)) {
    Write-Host '사용법:'
    Write-Host '  docker-mits3 pull <원본-이미지>'
    Write-Host '  docker-mits3 push <로컬-이미지> [프로젝트/저장소]'
    exit 2
}

$configPath = Join-Path $env:ProgramData 'Mits3Airgap\harbor.json'
if (-not (Test-Path -LiteralPath $configPath)) {
    throw "MITS3 Harbor 설정이 없습니다. setup-harbor-client.ps1을 먼저 실행하세요: $configPath"
}
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$registry = [string]$config.registry
if ([string]::IsNullOrWhiteSpace($registry)) {
    throw "MITS3 Harbor 설정이 올바르지 않습니다: $configPath"
}

function ConvertTo-HarborPullReference {
    param([Parameter(Mandatory = $true)][string]$Reference)

    $trimmed = $Reference.Trim()
    if ($trimmed -match '^[a-z][a-z0-9+.-]*://') {
        throw "이미지 이름에는 URL 스키마를 넣지 마세요: $Reference"
    }
    $prefix = "$registry/"
    if ($trimmed.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        return $trimmed
    }

    $firstSlash = $trimmed.IndexOf('/')
    if ($firstSlash -lt 0) {
        $normalized = "docker.io/library/$trimmed"
    }
    else {
        $firstPart = $trimmed.Substring(0, $firstSlash)
        if ($firstPart.Contains('.') -or $firstPart.Contains(':') -or $firstPart -eq 'localhost') {
            $normalized = $trimmed
        }
        else {
            $normalized = "docker.io/$trimmed"
        }
    }
    return "$registry/$normalized"
}

if ($Action -eq 'pull') {
    if (-not [string]::IsNullOrWhiteSpace($Repository)) {
        throw 'docker-mits3 pull은 이미지 이름 하나만 받습니다.'
    }
    $remoteImage = ConvertTo-HarborPullReference -Reference $Image
    Write-Host "MITS3 Harbor pull: $remoteImage"
    & docker pull $remoteImage
    if ($LASTEXITCODE -ne 0) {
        throw "docker pull 실패 (종료 코드: $LASTEXITCODE)"
    }

    if ($Image -notmatch '@') {
        & docker tag $remoteImage $Image
        if ($LASTEXITCODE -ne 0) {
            throw "원본 이미지 이름 태그 생성 실패 (종료 코드: $LASTEXITCODE)"
        }
        Write-Host "로컬 원본 태그 생성: $Image" -ForegroundColor Green
    }
    return
}

$targetRepository = if ([string]::IsNullOrWhiteSpace($Repository)) { $Image } else { $Repository }
$targetRepository = $targetRepository.Trim().TrimStart('/')
if ($targetRepository -match '^[a-z][a-z0-9+.-]*://' -or $targetRepository.Contains('..')) {
    throw "올바르지 않은 Harbor 저장소 경로입니다: $targetRepository"
}
$fullPrefix = "$registry/"
if ($targetRepository.StartsWith($fullPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    $remoteImage = $targetRepository
}
else {
    if (-not $targetRepository.Contains('/')) {
        throw 'Harbor 프로젝트를 포함한 저장소 경로가 필요합니다. 예: mits3/my-service:1.0'
    }
    $remoteImage = "$registry/$targetRepository"
}

Write-Host "MITS3 Harbor tag: $Image -> $remoteImage"
& docker tag $Image $remoteImage
if ($LASTEXITCODE -ne 0) {
    throw "docker tag 실패 (종료 코드: $LASTEXITCODE)"
}
& docker push $remoteImage
if ($LASTEXITCODE -ne 0) {
    throw "docker push 실패 (종료 코드: $LASTEXITCODE)"
}
Write-Host "MITS3 Harbor push 완료: $remoteImage" -ForegroundColor Green
