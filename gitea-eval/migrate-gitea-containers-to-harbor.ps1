[CmdletBinding()]
param(
    [string]$GiteaApiBase = 'http://localhost:14500',
    [string]$GiteaRegistry = 'host.docker.internal:14500',
    [string]$GiteaOwner = 'mits3',
    [string]$HarborRegistry = 'host.docker.internal:14543',
    [string]$HarborProject = 'services',
    [string]$GiteaUser = 'mits3',
    [string]$HarborUser = 'admin',
    [SecureString]$GiteaPassword,
    [SecureString]$HarborPassword,
    [switch]$ValidateOnly,
    [switch]$ForceCopy
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function ConvertTo-PlainText {
    param([Parameter(Mandatory = $true)][SecureString]$SecureValue)
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($SecureValue)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    }
}

if ($null -eq $GiteaPassword) {
    $GiteaPassword = Read-Host "Gitea 사용자 $GiteaUser 비밀번호" -AsSecureString
}
if ($null -eq $HarborPassword) {
    $HarborPassword = Read-Host "Harbor 사용자 $HarborUser 비밀번호" -AsSecureString
}

$giteaPasswordText = ConvertTo-PlainText $GiteaPassword
$harborPasswordText = ConvertTo-PlainText $HarborPassword
$baseDirectory = $PSScriptRoot
$migrationDirectory = Join-Path $baseDirectory 'harbor\migration'
$inventoryPath = Join-Path $migrationDirectory 'gitea-container-inventory.json'
$reportPath = Join-Path $migrationDirectory 'migration-report.json'
[System.IO.Directory]::CreateDirectory($migrationDirectory) | Out-Null

try {
    & docker image inspect quay.io/skopeo/stable:latest *> $null
    if ($LASTEXITCODE -ne 0) {
        throw 'quay.io/skopeo/stable:latest 이미지가 없습니다. 폐쇄망 이전 작업용 이미지가 필요합니다.'
    }

    $giteaPair = [Convert]::ToBase64String(
        [Text.Encoding]::UTF8.GetBytes("${GiteaUser}:$giteaPasswordText")
    )
    $giteaHeaders = @{ Authorization = "Basic $giteaPair" }
    $packages = @()
    for ($page = 1; $page -le 100; $page++) {
        # Invoke-RestMethod의 JSON 배열을 @() 안에서 직접 호출하면 PowerShell 7에서
        # 배열 자체가 단일 항목으로 중첩될 수 있으므로 먼저 대입한다.
        $pageItems = Invoke-RestMethod -Uri "$GiteaApiBase/api/v1/packages/$GiteaOwner`?type=container&page=$page&limit=50" -Headers $giteaHeaders
        if ($pageItems.Count -eq 0) {
            break
        }
        foreach ($item in $pageItems) {
            $packages += [pscustomobject]@{
                    Name = $item.name
                    Tag = $item.version
                    PackageId = $item.id
                    CreatedAt = $item.created_at
                }
        }
        if ($pageItems.Count -lt 50) {
            break
        }
    }
    if ($packages.Count -eq 0) {
        throw 'Gitea에서 컨테이너 패키지를 찾지 못했습니다.'
    }

    $inventory = @($packages | Sort-Object Name, Tag)
    [System.IO.File]::WriteAllText(
        $inventoryPath,
        ($inventory | ConvertTo-Json -Depth 5),
        [System.Text.UTF8Encoding]::new($false)
    )
    Write-Host "Gitea 컨테이너 태그 인벤토리: $($inventory.Count)개"

    $sourceCredentials = "${GiteaUser}:$giteaPasswordText"
    $destinationCredentials = "${HarborUser}:$harborPasswordText"
    $previousResultsByKey = @{}
    if ((Test-Path -LiteralPath $reportPath) -and -not $ForceCopy) {
        $previousResults = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json
        foreach ($previousResult in $previousResults) {
            if ($previousResult.Status -in @('copied-and-validated', 'validated', 'revalidated')) {
                $previousResultsByKey["$($previousResult.Name)`n$($previousResult.Tag)"] = $previousResult
            }
        }
        Write-Host "기존 완료 보고서: $($previousResultsByKey.Count)개 항목을 이어서 사용합니다."
    }

    $results = @()
    $index = 0

    foreach ($package in $inventory) {
        $index++
        $repository = $package.Name.ToLowerInvariant()
        $sourceReference = "docker://${GiteaRegistry}/${GiteaOwner}/${repository}:$($package.Tag)"
        $destinationReference = "docker://${HarborRegistry}/${HarborProject}/${repository}:$($package.Tag)"
        $resultKey = "$repository`n$($package.Tag)"
        if ($previousResultsByKey.ContainsKey($resultKey) -and -not $ValidateOnly) {
            $results += $previousResultsByKey[$resultKey]
            Write-Host "[$index/$($inventory.Count)] 완료 항목 건너뜀: $repository`:$($package.Tag)"
            continue
        }
        Write-Host "[$index/$($inventory.Count)] $repository`:$($package.Tag)"

        $result = [ordered]@{
            Name = $repository
            Tag = $package.Tag
            Source = $sourceReference.Substring(9)
            Destination = $destinationReference.Substring(9)
            SourceDigest = $null
            DestinationDigest = $null
            Status = 'pending'
            Error = $null
        }
        try {
            $sourceInspection = & docker run --rm quay.io/skopeo/stable:latest inspect `
                --tls-verify=false `
                --creds $sourceCredentials `
                $sourceReference 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "원본 inspect 실패: $($sourceInspection -join [Environment]::NewLine)"
            }
            $sourceInfo = ($sourceInspection -join [Environment]::NewLine) | ConvertFrom-Json
            $result.SourceDigest = $sourceInfo.Digest

            if (-not $ValidateOnly) {
                $copyOutput = & docker run --rm quay.io/skopeo/stable:latest copy `
                    --all `
                    --preserve-digests `
                    --src-tls-verify=false `
                    --dest-tls-verify=false `
                    --src-creds $sourceCredentials `
                    --dest-creds $destinationCredentials `
                    $sourceReference `
                    $destinationReference 2>&1
                if ($LASTEXITCODE -ne 0) {
                    throw "복사 실패: $($copyOutput -join [Environment]::NewLine)"
                }
            }

            $destinationInspection = & docker run --rm quay.io/skopeo/stable:latest inspect `
                --tls-verify=false `
                --creds $destinationCredentials `
                $destinationReference 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "대상 inspect 실패: $($destinationInspection -join [Environment]::NewLine)"
            }
            $destinationInfo = ($destinationInspection -join [Environment]::NewLine) | ConvertFrom-Json
            $result.DestinationDigest = $destinationInfo.Digest
            if ($result.SourceDigest -ne $result.DestinationDigest) {
                throw "manifest digest 불일치: 원본=$($result.SourceDigest), 대상=$($result.DestinationDigest)"
            }
            $result.Status = if ($ValidateOnly) { 'validated' } else { 'copied-and-validated' }
        }
        catch {
            $result.Status = 'failed'
            $result.Error = $_.Exception.Message
            Write-Warning $result.Error
        }
        $results += [pscustomobject]$result
        [System.IO.File]::WriteAllText(
            $reportPath,
            (@($results) | ConvertTo-Json -Depth 6),
            [System.Text.UTF8Encoding]::new($false)
        )
    }

    $failures = @($results | Where-Object Status -eq 'failed')
    if ($failures.Count -gt 0) {
        throw "Harbor 이전 검증 실패: $($failures.Count)/$($results.Count). 보고서: $reportPath"
    }
    Write-Host "Harbor 이전 및 digest 검증 완료: $($results.Count)/$($results.Count)" -ForegroundColor Green
    Write-Host "보고서: $reportPath"
}
finally {
    $giteaPasswordText = $null
    $harborPasswordText = $null
}
