[CmdletBinding()]
param(
    [string]$HarborApiBase = 'https://localhost:14543',
    [string]$HarborRegistry = 'host.docker.internal:14543',
    [string]$HarborUser = 'admin',
    [SecureString]$HarborPassword,
    [switch]$KeepServicesProject
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function ConvertTo-PlainText {
    param([Parameter(Mandatory = $true)][SecureString]$SecureValue)
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($SecureValue)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
}

function Get-NewLocation {
    param([Parameter(Mandatory = $true)][string]$Name)
    $lower = $Name.ToLowerInvariant()
    foreach ($registryName in @('docker.io', 'mcr.microsoft.com', 'ghcr.io')) {
        if ($lower.StartsWith("$registryName/")) {
            return [pscustomobject]@{
                Project = $registryName
                Repository = $lower.Substring($registryName.Length + 1)
            }
        }
    }
    if ($lower -eq 'nginx') {
        return [pscustomobject]@{ Project = 'docker.io'; Repository = 'library/nginx' }
    }
    return [pscustomobject]@{ Project = 'mits3'; Repository = $lower }
}

$baseDirectory = $PSScriptRoot
$oldReportPath = Join-Path $baseDirectory 'harbor\migration\migration-report.json'
$newReportPath = Join-Path $baseDirectory 'harbor\migration\project-reorganization-report.json'
$harborConfigPath = Join-Path $baseDirectory 'harbor\harbor\harbor.yml'
foreach ($path in @($oldReportPath, $harborConfigPath)) {
    if (-not (Test-Path -LiteralPath $path)) { throw "필수 파일이 없습니다: $path" }
}

if ($null -eq $HarborPassword) {
    $config = [System.IO.File]::ReadAllText($harborConfigPath)
    $match = [regex]::Match($config, '(?m)^harbor_admin_password:\s*([^\r\n#]+)')
    if (-not $match.Success) { throw 'harbor.yml에서 관리자 비밀번호를 읽지 못했습니다.' }
    $HarborPassword = ConvertTo-SecureString $match.Groups[1].Value.Trim() -AsPlainText -Force
}

$passwordText = ConvertTo-PlainText $HarborPassword
try {
    $pair = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${HarborUser}:$passwordText"))
    $headers = @{ Authorization = "Basic $pair" }
    $credentials = "${HarborUser}:$passwordText"
    $oldReport = @(Get-Content -LiteralPath $oldReportPath -Raw | ConvertFrom-Json)
    if ($oldReport.Count -ne 85) { throw "기존 이미지 태그가 85개가 아닙니다: $($oldReport.Count)" }

    $items = foreach ($entry in $oldReport) {
        $location = Get-NewLocation -Name $entry.Name
        [pscustomobject]@{
            Name = $entry.Name.ToLowerInvariant()
            Tag = $entry.Tag
            Project = $location.Project
            Repository = $location.Repository
            OldDestination = "harbor/services/$($entry.Name.ToLowerInvariant()):$($entry.Tag)"
            NewDestination = "harbor/$($location.Project)/$($location.Repository):$($entry.Tag)"
            ExpectedDigest = $entry.DestinationDigest
        }
    }

    $projects = @($items.Project | Sort-Object -Unique)
    foreach ($project in $projects) {
        $escaped = [uri]::EscapeDataString($project)
        $existing = @(Invoke-RestMethod -SkipCertificateCheck -Uri "$HarborApiBase/api/v2.0/projects?name=$escaped" -Headers $headers)
        if (-not ($existing | Where-Object { $null -ne $_.PSObject.Properties['name'] -and $_.name -eq $project })) {
            $body = @{ project_name = $project; public = $false } | ConvertTo-Json
            Invoke-RestMethod -SkipCertificateCheck -Method Post -Uri "$HarborApiBase/api/v2.0/projects" `
                -Headers $headers -ContentType 'application/json' -Body $body | Out-Null
            Write-Host "Harbor 프로젝트 생성: $project"
        }
    }

    & docker image inspect quay.io/skopeo/stable:latest *> $null
    if ($LASTEXITCODE -ne 0) { throw 'quay.io/skopeo/stable:latest 이미지가 없습니다.' }

    $results = [Collections.Generic.List[object]]::new()
    $index = 0
    foreach ($item in $items) {
        $index++
        $sourceReference = "docker://${HarborRegistry}/services/$($item.Name):$($item.Tag)"
        $destinationReference = "docker://${HarborRegistry}/$($item.Project)/$($item.Repository):$($item.Tag)"
        Write-Host "[$index/$($items.Count)] $($item.Name):$($item.Tag) -> $($item.Project)/$($item.Repository):$($item.Tag)"
        $result = [ordered]@{
            Name = $item.Name
            Tag = $item.Tag
            OldDestination = $item.OldDestination
            NewDestination = $item.NewDestination
            ExpectedDigest = $item.ExpectedDigest
            NewDigest = $null
            Status = 'pending'
            Error = $null
        }
        try {
            $copyOutput = & docker run --rm quay.io/skopeo/stable:latest copy --all --preserve-digests `
                --src-tls-verify=false --dest-tls-verify=false `
                --src-creds $credentials --dest-creds $credentials `
                $sourceReference $destinationReference 2>&1
            if ($LASTEXITCODE -ne 0) { throw "복사 실패: $($copyOutput -join [Environment]::NewLine)" }

            $inspection = & docker run --rm quay.io/skopeo/stable:latest inspect --tls-verify=false `
                --creds $credentials $destinationReference 2>&1
            if ($LASTEXITCODE -ne 0) { throw "대상 inspect 실패: $($inspection -join [Environment]::NewLine)" }
            $info = ($inspection -join [Environment]::NewLine) | ConvertFrom-Json
            $result.NewDigest = $info.Digest
            if ($result.ExpectedDigest -ne $result.NewDigest) {
                throw "manifest digest 불일치: 예상=$($result.ExpectedDigest), 대상=$($result.NewDigest)"
            }
            $result.Status = 'copied-and-validated'
        }
        catch {
            $result.Status = 'failed'
            $result.Error = $_.Exception.Message
            Write-Warning $result.Error
        }
        $results.Add([pscustomobject]$result)
        [System.IO.File]::WriteAllText(
            $newReportPath,
            ($results | ConvertTo-Json -Depth 6),
            [Text.UTF8Encoding]::new($false)
        )
    }

    $failures = @($results | Where-Object Status -eq 'failed')
    if ($failures.Count) { throw "프로젝트 재구성 실패: $($failures.Count)/$($results.Count)" }

    if (-not $KeepServicesProject) {
        $services = @(Invoke-RestMethod -SkipCertificateCheck -Uri "$HarborApiBase/api/v2.0/projects?name=services" -Headers $headers)
        $servicesProject = $services | Where-Object {
            $null -ne $_.PSObject.Properties['name'] -and $_.name -eq 'services'
        } | Select-Object -First 1
        if ($null -ne $servicesProject) {
            $repositories = Invoke-RestMethod -SkipCertificateCheck `
                -Uri "$HarborApiBase/api/v2.0/projects/services/repositories?page=1&page_size=100" `
                -Headers $headers
            foreach ($repository in $repositories) {
                $repositoryName = ([string]$repository.name) -replace '^services/', ''
                # Harbor의 중첩 저장소 이름은 라우터와 API에서 각각 한 번씩 해석되므로 두 번 인코딩한다.
                $encodedName = [uri]::EscapeDataString([uri]::EscapeDataString($repositoryName))
                Invoke-RestMethod -SkipCertificateCheck -Method Delete `
                    -Uri "$HarborApiBase/api/v2.0/projects/services/repositories/$encodedName" `
                    -Headers $headers | Out-Null
            }
            Invoke-RestMethod -SkipCertificateCheck -Method Delete `
                -Uri "$HarborApiBase/api/v2.0/projects/$($servicesProject.project_id)" -Headers $headers | Out-Null
            Write-Host '기존 services 프로젝트 삭제 완료'
        }
    }

    # services 삭제 후에도 모든 새 manifest가 읽히는지 다시 확인한다.
    $verifyIndex = 0
    foreach ($item in $items) {
        $verifyIndex++
        $destinationReference = "docker://${HarborRegistry}/$($item.Project)/$($item.Repository):$($item.Tag)"
        $inspection = & docker run --rm quay.io/skopeo/stable:latest inspect --tls-verify=false `
            --creds $credentials $destinationReference 2>&1
        if ($LASTEXITCODE -ne 0) { throw "삭제 후 대상 inspect 실패: $destinationReference" }
        $info = ($inspection -join [Environment]::NewLine) | ConvertFrom-Json
        if ($info.Digest -ne $item.ExpectedDigest) {
            throw "삭제 후 digest 불일치: $destinationReference"
        }
        if (($verifyIndex % 20) -eq 0) { Write-Host "삭제 후 재검증: $verifyIndex/$($items.Count)" }
    }

    Write-Host "Harbor 프로젝트 재구성과 digest 검증 완료: $($items.Count)/$($items.Count)" -ForegroundColor Green
    Write-Host "프로젝트: $($projects -join ', ')"
    Write-Host "보고서: $newReportPath"
}
finally {
    $passwordText = $null
}
