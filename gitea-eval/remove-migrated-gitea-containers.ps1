[CmdletBinding()]
param(
    [string]$GiteaApiBase = 'http://localhost:14500',
    [string]$GiteaOwner = 'mits3',
    [string]$GiteaUser = 'mits3',
    [SecureString]$GiteaPassword,
    [switch]$ConfirmRemoval
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if (-not $ConfirmRemoval) {
    throw 'Harbor digest 검증 후 -ConfirmRemoval을 지정해야 삭제됩니다.'
}
if ($null -eq $GiteaPassword) {
    $GiteaPassword = Read-Host "Gitea 사용자 $GiteaUser 비밀번호" -AsSecureString
}

$pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($GiteaPassword)
try {
    $password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    $pair = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${GiteaUser}:$password"))
    $headers = @{ Authorization = "Basic $pair" }
    $inventoryPath = Join-Path $PSScriptRoot 'harbor\migration\gitea-container-inventory.json'
    $reportPath = Join-Path $PSScriptRoot 'harbor\migration\migration-report.json'
    $inventory = @(Get-Content -LiteralPath $inventoryPath -Raw | ConvertFrom-Json)
    $report = @(Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json)
    if ($inventory.Count -ne 85 -or $report.Count -ne 85) {
        throw "삭제 안전 조건 불충족: inventory=$($inventory.Count), report=$($report.Count)"
    }
    $bad = @($report | Where-Object { $_.Status -eq 'failed' -or $_.SourceDigest -ne $_.DestinationDigest })
    if ($bad.Count -gt 0) {
        throw "삭제 안전 조건 불충족: Harbor digest 검증 실패 $($bad.Count)개"
    }

    $deleted = 0
    foreach ($item in $inventory) {
        $encodedName = [Uri]::EscapeDataString([string]$item.Name)
        $encodedTag = [Uri]::EscapeDataString([string]$item.Tag)
        $uri = "$GiteaApiBase/api/v1/packages/$GiteaOwner/container/$encodedName/$encodedTag"
        try {
            Invoke-RestMethod -Uri $uri -Headers $headers -Method Delete | Out-Null
            $deleted++
            Write-Host "[$deleted/$($inventory.Count)] 삭제: $($item.Name):$($item.Tag)"
        }
        catch {
            if ($_.Exception.Response.StatusCode.value__ -ne 404) { throw }
        }
    }

    $remaining = @(Invoke-RestMethod -Uri "$GiteaApiBase/api/v1/packages/$GiteaOwner`?type=container&page=1&limit=1" -Headers $headers)
    if ($remaining.Count -gt 0) {
        throw 'Gitea에 컨테이너 패키지가 남아 있습니다. 자동 삭제 범위를 벗어난 항목인지 확인하세요.'
    }
    Write-Host "Gitea 컨테이너 패키지 삭제 완료: ${deleted}개" -ForegroundColor Green
    Write-Host 'Harbor 이전 인벤토리와 digest 보고서는 보존했습니다.'
}
finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    $password = $null
}
