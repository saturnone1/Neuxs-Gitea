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
    $credentials = "admin:$password"

    $health = Invoke-RestMethod -SkipCertificateCheck -Uri "$HarborApiBase/api/v2.0/health" -TimeoutSec 10
    if ($health.status -ne 'healthy') { throw "Harbor 상태가 정상이 아닙니다: $($health.status)" }

    $report = @(Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json)
    $companyEntries = @($report | Where-Object { $_.NewDestination -like 'harbor/company/*' })
    if ($companyEntries.Count -eq 0) {
        $alreadyMigrated = @($report | Where-Object { $_.NewDestination -like 'harbor/mits3/*' })
        if ($alreadyMigrated.Count -gt 0) {
            Write-Host "company -> mits3 전환이 이미 완료되어 있습니다: $($alreadyMigrated.Count)개" -ForegroundColor Green
            exit 0
        }
        throw '보고서에서 company 프로젝트 이미지를 찾지 못했습니다.'
    }

    $allProjects = @((Invoke-WebRequest -SkipCertificateCheck `
        -Uri "$HarborApiBase/api/v2.0/projects?page=1&page_size=100" -Headers $headers).Content | ConvertFrom-Json)
    $existing = @($allProjects | Where-Object { $_.name -eq 'mits3' })
    if (-not ($existing | Where-Object { $null -ne $_.PSObject.Properties['name'] -and $_.name -eq 'mits3' })) {
        $body = @{ project_name = 'mits3'; public = $false } | ConvertTo-Json
        Invoke-RestMethod -SkipCertificateCheck -Method Post -Uri "$HarborApiBase/api/v2.0/projects" `
            -Headers $headers -ContentType 'application/json' -Body $body | Out-Null
        Write-Host 'Harbor 프로젝트 생성: mits3'
    }

    $index = 0
    foreach ($entry in $companyEntries) {
        $index++
        $relative = $entry.NewDestination -replace '^harbor/company/', ''
        $source = "docker://${HarborRegistry}/company/$relative"
        $destination = "docker://${HarborRegistry}/mits3/$relative"
        Write-Host "[$index/$($companyEntries.Count)] company/$relative -> mits3/$relative"

        $copyOutput = & docker run --rm quay.io/skopeo/stable:latest copy --all --preserve-digests `
            --src-tls-verify=false --dest-tls-verify=false `
            --src-creds $credentials --dest-creds $credentials $source $destination 2>&1
        if ($LASTEXITCODE -ne 0) { throw "복사 실패: $($copyOutput -join [Environment]::NewLine)" }

        $inspection = & docker run --rm quay.io/skopeo/stable:latest inspect --tls-verify=false `
            --creds $credentials $destination 2>&1
        if ($LASTEXITCODE -ne 0) { throw "대상 inspect 실패: $destination" }
        $info = ($inspection -join [Environment]::NewLine) | ConvertFrom-Json
        if ($info.Digest -ne $entry.ExpectedDigest) {
            throw "manifest digest 불일치: $destination"
        }
    }

    $companyProjects = @((Invoke-WebRequest -SkipCertificateCheck `
        -Uri "$HarborApiBase/api/v2.0/projects?page=1&page_size=100" -Headers $headers).Content | ConvertFrom-Json)
    $companyProject = $companyProjects | Where-Object {
        $null -ne $_.PSObject.Properties['name'] -and $_.name -eq 'company'
    } | Select-Object -First 1
    if ($null -ne $companyProject) {
        $repositories = @((Invoke-WebRequest -SkipCertificateCheck `
            -Uri "$HarborApiBase/api/v2.0/projects/company/repositories?page=1&page_size=100" -Headers $headers).Content | ConvertFrom-Json)
        foreach ($repository in $repositories) {
            $repositoryName = ([string]$repository.name) -replace '^company/', ''
            $encodedName = [uri]::EscapeDataString([uri]::EscapeDataString($repositoryName))
            Invoke-RestMethod -SkipCertificateCheck -Method Delete `
                -Uri "$HarborApiBase/api/v2.0/projects/company/repositories/$encodedName" -Headers $headers | Out-Null
        }
        Invoke-RestMethod -SkipCertificateCheck -Method Delete `
            -Uri "$HarborApiBase/api/v2.0/projects/$($companyProject.project_id)" -Headers $headers | Out-Null
        Write-Host '기존 company 프로젝트 삭제 완료'
    }

    foreach ($entry in $report) {
        if ($entry.NewDestination -like 'harbor/company/*') {
            $entry.NewDestination = $entry.NewDestination -replace '^harbor/company/', 'harbor/mits3/'
        }
    }
    [System.IO.File]::WriteAllText(
        $reportPath,
        ($report | ConvertTo-Json -Depth 6),
        [Text.UTF8Encoding]::new($false)
    )

    Write-Host "company -> mits3 이전 및 digest 검증 완료: $($companyEntries.Count)/$($companyEntries.Count)" -ForegroundColor Green
}
finally {
    $password = $null
}
