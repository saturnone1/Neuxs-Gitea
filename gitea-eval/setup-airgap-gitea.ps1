[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$ServerIP = '10.29.43.66',

    [ValidateRange(1, 65535)]
    [int]$HttpsPort = 14500,

    [ValidateRange(1, 65535)]
    [int]$SshPort = 14522,

    [switch]$OpenFirewall,

    [switch]$ValidateOnly
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($HttpsPort -eq $SshPort) {
    throw 'Gitea HTTPS 포트와 SSH 포트는 서로 달라야 합니다.'
}

$baseDirectory = $PSScriptRoot
$configureScript = Join-Path $baseDirectory 'configure-gitea-https.ps1'
$envPath = Join-Path $baseDirectory '.env'
$offlineImages = @(
    [pscustomobject]@{
        Name = 'Gitea 1.27.0'
        Image = 'docker.gitea.com/gitea:1.27.0'
        Archive = Join-Path $baseDirectory 'offline-images\gitea-1.27.0.tar'
        Sha256 = 'E20EEB59B904265E3D0DCF0D68199EB05298C636BC569F1190970060FB222525'
    },
    [pscustomobject]@{
        Name = 'Gitea Runner 1.0.0'
        Image = 'docker.io/gitea/runner:1.0.0'
        Archive = Join-Path $baseDirectory 'offline-images\gitea-runner-1.0.0.tar'
        Sha256 = '8BBF42E3D1C2D19EA7061D9C7ACF937118566D4A15A818D7C4CD91EC72024CA8'
    },
    [pscustomobject]@{
        Name = 'Rocky Linux 9 CI 기본 이미지'
        Image = 'gitea-airgap/rocky9-base:2026.08'
        Archive = Join-Path $baseDirectory 'offline-images\gitea-rocky-ci-2026.08.tar'
        Sha256 = '973DCED8F7A8E9C7717E707098703262CCDA14303B16F5C91E085EAC057F26E9'
    },
    [pscustomobject]@{
        Name = 'Rocky Linux 10 CI 기본 이미지'
        Image = 'gitea-airgap/rocky10-base:2026.08'
        Archive = Join-Path $baseDirectory 'offline-images\gitea-rocky-ci-2026.08.tar'
        Sha256 = '973DCED8F7A8E9C7717E707098703262CCDA14303B16F5C91E085EAC057F26E9'
    }
)

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    throw 'Docker가 설치되어 있지 않습니다. Docker Desktop 또는 Docker Engine을 먼저 설치하세요.'
}

& docker info *> $null
if ($LASTEXITCODE -ne 0) {
    throw 'Docker 엔진에 연결할 수 없습니다. Docker를 실행한 뒤 다시 시도하세요.'
}

$dockerOsType = (& docker info --format '{{.OSType}}').Trim()
if ($dockerOsType -ne 'linux') {
    throw "Linux 컨테이너 모드가 필요합니다. 현재 Docker OSType: $dockerOsType"
}

& docker compose version *> $null
if ($LASTEXITCODE -ne 0) {
    throw 'Docker Compose v2를 사용할 수 없습니다.'
}

$verifiedArchives = @{}
foreach ($offlineImage in $offlineImages) {
    if (-not (Test-Path -LiteralPath $offlineImage.Archive)) {
        throw "오프라인 이미지가 없습니다: $($offlineImage.Archive)"
    }
    if (-not $verifiedArchives.ContainsKey($offlineImage.Archive)) {
        $verifiedArchives[$offlineImage.Archive] = (Get-FileHash -LiteralPath $offlineImage.Archive -Algorithm SHA256).Hash
    }
    $actualSha256 = $verifiedArchives[$offlineImage.Archive]
    if ($actualSha256 -ne $offlineImage.Sha256) {
        throw "$($offlineImage.Name) 이미지가 손상되었습니다. 예상 SHA-256: $($offlineImage.Sha256), 실제: $actualSha256"
    }

    & docker image inspect $offlineImage.Image *> $null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "$($offlineImage.Name) 이미지를 Docker에 불러오는 중입니다..."
        & docker load --input $offlineImage.Archive
        if ($LASTEXITCODE -ne 0) {
            throw "$($offlineImage.Name) 이미지 로드 실패 (종료 코드: $LASTEXITCODE)"
        }
    }
    else {
        Write-Host "$($offlineImage.Name) 이미지가 이미 로드되어 있습니다."
    }
}

Push-Location $baseDirectory
try {
    & docker compose --profile ci config --quiet
    if ($LASTEXITCODE -ne 0) {
        throw 'Docker Compose 설정 검증에 실패했습니다.'
    }
}
finally {
    Pop-Location
}

$dataVerifyScript = Join-Path $baseDirectory 'verify-gitea-data.sh'
if (-not (Test-Path -LiteralPath $dataVerifyScript)) {
    throw "Gitea 데이터 검증 스크립트가 없습니다: $dataVerifyScript"
}
Write-Host 'SQLite, Git 저장소 및 패키지 blob 무결성을 검사하는 중입니다...'
$dataVerifyArguments = @(
    'run', '--rm',
    '--volume', "${baseDirectory}\data:/data:ro",
    '--volume', "${dataVerifyScript}:/verify-gitea-data.sh:ro",
    '--entrypoint', 'sh',
    'docker.gitea.com/gitea:1.27.0',
    '/verify-gitea-data.sh'
)
& docker @dataVerifyArguments
if ($LASTEXITCODE -ne 0) {
    throw 'Gitea 데이터 무결성 검사에 실패했습니다.'
}

if ($ValidateOnly) {
    Write-Host '폐쇄망 Gitea 사전점검이 완료되었습니다.' -ForegroundColor Green
    Write-Host 'Docker/Compose, 오프라인 이미지, SQLite, Git 저장소, 모든 패키지 blob이 정상입니다.'
    return
}

while ($true) {
    if ([string]::IsNullOrWhiteSpace($ServerIP)) {
        $ServerIP = Read-Host '폐쇄망 Gitea 서버의 최종 IP를 입력하세요 (기본 운영 IP: 10.29.43.66)'
    }

    $parsedIP = $null
    if ([System.Net.IPAddress]::TryParse($ServerIP.Trim(), [ref]$parsedIP)) {
        $ServerIP = $parsedIP.ToString()
        break
    }

    Write-Warning "올바른 IP 주소가 아닙니다: $ServerIP"
    $ServerIP = ''
}

$localAddresses = [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
    Where-Object { $_.OperationalStatus -eq [System.Net.NetworkInformation.OperationalStatus]::Up } |
    ForEach-Object { $_.GetIPProperties().UnicastAddresses.Address.ToString() }
if ($ServerIP -notin $localAddresses) {
    Write-Warning "입력한 IP($ServerIP)가 현재 활성 네트워크 어댑터에서 확인되지 않습니다. 서버에 이 IP가 실제로 할당됐는지 확인하세요."
}

if ($OpenFirewall) {
    $firewallRuleName = 'Gitea Airgap HTTPS and SSH'
    & netsh advfirewall firewall delete rule name="$firewallRuleName" *> $null
    & netsh advfirewall firewall add rule name="$firewallRuleName" dir=in action=allow protocol=TCP localport="$HttpsPort,$SshPort"
    if ($LASTEXITCODE -ne 0) {
        throw 'Windows 방화벽 규칙 추가에 실패했습니다. 관리자 PowerShell에서 다시 실행하세요.'
    }
}

& $configureScript -TargetHost $ServerIP -HttpsPort $HttpsPort -SshPort $SshPort
if (-not $?) {
    throw 'Gitea HTTPS 설정에 실패했습니다.'
}

Write-Host '자체 CA가 포함된 Rocky Linux 9/10 CI 작업 이미지를 구성하는 중입니다...'
Push-Location $baseDirectory
try {
    & docker build --file ci/Dockerfile.rocky9-airgap --tag gitea-airgap-rocky9:2026.08 .
    if ($LASTEXITCODE -ne 0) {
        throw "Rocky Linux 9 CI 작업 이미지 생성 실패 (종료 코드: $LASTEXITCODE)"
    }
    & docker build --file ci/Dockerfile.rocky10-airgap --tag gitea-airgap-rocky10:2026.08 .
    if ($LASTEXITCODE -ne 0) {
        throw "Rocky Linux 10 CI 작업 이미지 생성 실패 (종료 코드: $LASTEXITCODE)"
    }
}
finally {
    Pop-Location
}

$runnerToken = $null
for ($attempt = 1; $attempt -le 30; $attempt++) {
    $tokenOutput = & docker exec --user git gitea-eval gitea --config /data/gitea/conf/app.ini actions generate-runner-token 2>$null
    if (($LASTEXITCODE -eq 0) -and -not [string]::IsNullOrWhiteSpace($tokenOutput)) {
        $runnerToken = ($tokenOutput | Select-Object -Last 1).Trim()
        break
    }
    Start-Sleep -Seconds 2
}
if ([string]::IsNullOrWhiteSpace($runnerToken)) {
    throw 'Gitea Runner 등록 토큰을 생성하지 못했습니다.'
}

$envLines = [System.Collections.Generic.List[string]]::new()
if (Test-Path -LiteralPath $envPath) {
    foreach ($line in [System.IO.File]::ReadAllLines($envPath)) {
        if ($line -notmatch '^GITEA_RUNNER_REGISTRATION_TOKEN=') {
            $envLines.Add($line)
        }
    }
}
$envLines.Add("GITEA_RUNNER_REGISTRATION_TOKEN=$runnerToken")
[System.IO.File]::WriteAllLines($envPath, $envLines, [System.Text.UTF8Encoding]::new($false))

Push-Location $baseDirectory
try {
    & docker compose --profile ci up -d runner
    if ($LASTEXITCODE -ne 0) {
        throw "Gitea Runner 시작 실패 (종료 코드: $LASTEXITCODE)"
    }
}
finally {
    Pop-Location
}

$runnerRegistrationFile = Join-Path $baseDirectory 'runner-data\.runner'
for ($attempt = 1; $attempt -le 30; $attempt++) {
    if (Test-Path -LiteralPath $runnerRegistrationFile) {
        break
    }
    Start-Sleep -Seconds 2
}
if (-not (Test-Path -LiteralPath $runnerRegistrationFile)) {
    throw 'Gitea Runner 등록 파일이 생성되지 않았습니다. docker logs gitea-runner를 확인하세요.'
}

# 등록 후에는 재사용 가능한 등록 토큰을 Compose 환경에서 제거한다.
$cleanEnvLines = [System.IO.File]::ReadAllLines($envPath) |
    Where-Object { $_ -notmatch '^GITEA_RUNNER_REGISTRATION_TOKEN=' }
[System.IO.File]::WriteAllLines($envPath, $cleanEnvLines, [System.Text.UTF8Encoding]::new($false))

$urlHost = if ($parsedIP.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) {
    "[$ServerIP]"
}
else {
    $ServerIP
}
$giteaUrl = "https://${urlHost}:$HttpsPort/"

Write-Host ''
Write-Host '폐쇄망 Gitea 설정이 완료되었습니다.' -ForegroundColor Green
Write-Host "접속 주소: $giteaUrl"
Write-Host "Git SSH: ${urlHost}:$SshPort"
Write-Host 'CI/CD 러너: airgap-runner (동시 작업 1개)'
Write-Host '작업 이미지: Rocky Linux 9/10, .NET SDK 8/9/10, Node, Python, Git, GCC/CMake 포함'
Write-Host "클라이언트 배포 폴더: $(Join-Path $baseDirectory 'client-setup')"
Write-Host '클라이언트에서는 install-ca.cmd를 더블클릭하면 됩니다.'
if (-not $OpenFirewall) {
    Write-Host '다른 PC에서 접속되지 않으면 관리자 PowerShell에서 -OpenFirewall 옵션으로 다시 실행하세요.'
}
