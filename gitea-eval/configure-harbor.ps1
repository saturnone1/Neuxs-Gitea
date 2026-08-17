[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [Alias('TargetIP')]
    [string]$TargetHost,

    [ValidateRange(1, 65535)]
    [int]$HttpsPort = 14543,

    [ValidateRange(1, 65535)]
    [int]$HttpPort = 14580,

    [ValidateRange(14500, 14599)]
    [int]$SyslogPort = 14514,

    [SecureString]$InitialAdminPassword,

    [switch]$NoStart
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$selectedPorts = @($HttpsPort, $HttpPort, $SyslogPort)
if (($selectedPorts | Sort-Object -Unique).Count -ne $selectedPorts.Count) {
    throw 'Harbor HTTPS, HTTP 및 syslog 포트는 서로 달라야 합니다.'
}

$ipAddress = $null
if ([System.Net.IPAddress]::TryParse($TargetHost, [ref]$ipAddress)) {
    $normalizedHost = $ipAddress.ToString()
    $urlHost = if ($ipAddress.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) {
        "[$normalizedHost]"
    }
    else {
        $normalizedHost
    }
}
else {
    $normalizedHost = $TargetHost.Trim().TrimEnd('.').ToLowerInvariant()
    if ([System.Uri]::CheckHostName($normalizedHost) -ne [System.UriHostNameType]::Dns) {
        throw "올바른 DNS 이름 또는 IP 주소를 입력하세요. 입력값: $TargetHost"
    }
    $urlHost = $normalizedHost
}

$baseDirectory = $PSScriptRoot
$sharedHttpsDirectory = Join-Path $baseDirectory 'data\https'
$caCertificatePath = Join-Path $sharedHttpsDirectory 'gitea-root-ca.crt'
$caPrivateKeyPath = Join-Path $sharedHttpsDirectory 'gitea-root-ca.key'
$clientSetupDirectory = Join-Path $baseDirectory 'client-setup'
$serverCredentialsPath = Join-Path $baseDirectory 'SERVER-CREDENTIALS.txt'
$clientCaCertificatePath = Join-Path $clientSetupDirectory 'gitea-root-ca.crt'
$harborRoot = Join-Path $baseDirectory 'harbor'
$installerDirectory = Join-Path $harborRoot 'harbor'
$templatePath = Join-Path $installerDirectory 'harbor.yml.tmpl'
$harborConfigPath = Join-Path $installerDirectory 'harbor.yml'
$harborDataDirectory = Join-Path $harborRoot 'data'
$harborCertificateDirectory = Join-Path $harborRoot 'certs'
$harborCertificatePath = Join-Path $harborCertificateDirectory 'harbor.crt'
$harborPrivateKeyPath = Join-Path $harborCertificateDirectory 'harbor.key'
$inputDirectory = Join-Path $installerDirectory 'input'
$generatedConfigDirectory = Join-Path $installerDirectory 'common\config'
$composePath = Join-Path $installerDirectory 'docker-compose.yml'

foreach ($directory in @(
        $sharedHttpsDirectory,
        $clientSetupDirectory,
        $harborDataDirectory,
        $harborCertificateDirectory,
        $inputDirectory,
        $generatedConfigDirectory
    )) {
    [System.IO.Directory]::CreateDirectory($directory) | Out-Null
}

if (-not (Test-Path -LiteralPath $templatePath)) {
    throw "Harbor 설정 템플릿이 없습니다: $templatePath"
}

$notBefore = [DateTimeOffset]::UtcNow.AddMinutes(-5)
if ((Test-Path -LiteralPath $caCertificatePath) -xor (Test-Path -LiteralPath $caPrivateKeyPath)) {
    throw '공유 CA 인증서와 개인 키 중 하나만 존재합니다. data\https 폴더를 확인하세요.'
}

if (-not (Test-Path -LiteralPath $caCertificatePath)) {
    $caKey = [System.Security.Cryptography.RSA]::Create(4096)
    $caRequest = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new(
        'CN=Airgap Development Root CA',
        $caKey,
        [System.Security.Cryptography.HashAlgorithmName]::SHA256,
        [System.Security.Cryptography.RSASignaturePadding]::Pkcs1
    )
    $caRequest.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($true, $false, 0, $true)
    )
    $caRequest.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new(
            [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::KeyCertSign -bor
            [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::CrlSign,
            $true
        )
    )
    $caRequest.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509SubjectKeyIdentifierExtension]::new($caRequest.PublicKey, $false)
    )
    $caCertificate = $caRequest.CreateSelfSigned($notBefore, $notBefore.AddYears(10))
    [System.IO.File]::WriteAllText($caCertificatePath, $caCertificate.ExportCertificatePem())
    [System.IO.File]::WriteAllText($caPrivateKeyPath, $caKey.ExportPkcs8PrivateKeyPem())
    $caKey.Dispose()
    $caCertificate.Dispose()
}

[System.IO.File]::Copy($caCertificatePath, $clientCaCertificatePath, $true)

$caCertificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPemFile(
    $caCertificatePath,
    $caPrivateKeyPath
)
$serverKey = $null
$issuedCertificate = $null
$serverCertificate = $null
try {
    $serverKey = [System.Security.Cryptography.RSA]::Create(3072)
    $serverRequest = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new(
        "CN=$normalizedHost",
        $serverKey,
        [System.Security.Cryptography.HashAlgorithmName]::SHA256,
        [System.Security.Cryptography.RSASignaturePadding]::Pkcs1
    )
    $serverRequest.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new($false, $false, 0, $true)
    )
    $serverRequest.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new(
            [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature -bor
            [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::KeyEncipherment,
            $true
        )
    )
    $serverAuthOids = [System.Security.Cryptography.OidCollection]::new()
    [void]$serverAuthOids.Add([System.Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.1', 'Server Authentication'))
    $serverRequest.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($serverAuthOids, $true)
    )
    $subjectAlternativeName = [System.Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
    if ($null -ne $ipAddress) {
        $subjectAlternativeName.AddIpAddress($ipAddress)
    }
    else {
        $subjectAlternativeName.AddDnsName($normalizedHost)
    }
    $subjectAlternativeName.AddDnsName('harbor')
    $subjectAlternativeName.AddDnsName('localhost')
    $serverRequest.CertificateExtensions.Add($subjectAlternativeName.Build($false))
    $serverRequest.CertificateExtensions.Add(
        [System.Security.Cryptography.X509Certificates.X509SubjectKeyIdentifierExtension]::new($serverRequest.PublicKey, $false)
    )

    $serialNumber = [byte[]]::new(16)
    [System.Security.Cryptography.RandomNumberGenerator]::Fill($serialNumber)
    $serialNumber[0] = $serialNumber[0] -band 0x7F
    if (($serialNumber | Where-Object { $_ -ne 0 }).Count -eq 0) {
        $serialNumber[15] = 1
    }
    $issuedCertificate = $serverRequest.Create($caCertificate, $notBefore, $notBefore.AddYears(3), $serialNumber)
    $serverCertificate = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::CopyWithPrivateKey(
        $issuedCertificate,
        $serverKey
    )
    $certificateChainPem = $serverCertificate.ExportCertificatePem() + [Environment]::NewLine +
        $caCertificate.ExportCertificatePem() + [Environment]::NewLine
    [System.IO.File]::WriteAllText($harborCertificatePath, $certificateChainPem)
    [System.IO.File]::WriteAllText($harborPrivateKeyPath, $serverKey.ExportPkcs8PrivateKeyPem())
}
finally {
    if ($null -ne $serverCertificate) { $serverCertificate.Dispose() }
    if ($null -ne $issuedCertificate) { $issuedCertificate.Dispose() }
    if ($null -ne $serverKey) { $serverKey.Dispose() }
    $caCertificate.Dispose()
}

$databasePassword = $null
$adminPasswordText = $null
if (Test-Path -LiteralPath $harborConfigPath) {
    $existingConfig = [System.IO.File]::ReadAllText($harborConfigPath)
    $databaseMatch = [regex]::Match(
        $existingConfig,
        '(?m)^database:[ \t]*\r?\n(?:[ \t]+[^\r\n]*\r?\n)*?[ \t]+password:[ \t]*([^\r\n#]+)'
    )
    if ($databaseMatch.Success) {
        $databasePassword = $databaseMatch.Groups[1].Value.Trim()
    }
    $adminMatch = [regex]::Match($existingConfig, '(?m)^harbor_admin_password:\s*([^\r\n#]+)')
    if ($adminMatch.Success) {
        $adminPasswordText = $adminMatch.Groups[1].Value.Trim()
    }
}
if ([string]::IsNullOrWhiteSpace($databasePassword)) {
    $randomBytes = [byte[]]::new(24)
    [System.Security.Cryptography.RandomNumberGenerator]::Fill($randomBytes)
    $databasePassword = [Convert]::ToHexString($randomBytes)
}
if ($null -ne $InitialAdminPassword) {
    $adminPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($InitialAdminPassword)
    try {
        $adminPasswordText = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($adminPointer)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($adminPointer)
    }
}
if ([string]::IsNullOrWhiteSpace($adminPasswordText)) {
    $securePassword = Read-Host 'Harbor admin 초기 비밀번호' -AsSecureString
    $adminPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword)
    try {
        $adminPasswordText = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($adminPointer)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($adminPointer)
    }
}

$config = [System.IO.File]::ReadAllText($templatePath)
$config = [regex]::Replace($config, '(?m)^hostname:.*$', "hostname: $normalizedHost")
$config = [regex]::Replace($config, '(?m)^(http:\s*\r?\n\s+[^\r\n]*\r?\n\s+port:)\s*\d+', "`$1 $HttpPort")
$config = [regex]::Replace($config, '(?m)^(https:\s*\r?\n\s+[^\r\n]*\r?\n\s+port:)\s*\d+', "`$1 $HttpsPort")
$config = [regex]::Replace($config, '(?m)^\s+certificate:.*$', '  certificate: /hostcerts/harbor.crt', 1)
$config = [regex]::Replace($config, '(?m)^\s+private_key:.*$', '  private_key: /hostcerts/harbor.key', 1)
$config = [regex]::Replace($config, '(?m)^harbor_admin_password:.*$', "harbor_admin_password: $adminPasswordText")
$config = [regex]::Replace(
    $config,
    '(?m)^(database:[ \t]*\r?\n(?:[ \t]+[^\r\n]*\r?\n)*?[ \t]+password:)[ \t]*[^\r\n]+',
    "`$1 $databasePassword"
)
$config = [regex]::Replace($config, '(?m)^data_volume:.*$', 'data_volume: /data')
$config = [regex]::Replace($config, '(?m)^\s+location:\s*/var/log/harbor\s*$', '    location: /data/log')
[System.IO.File]::WriteAllText($harborConfigPath, $config, [System.Text.UTF8Encoding]::new($false))
[System.IO.File]::Copy($harborConfigPath, (Join-Path $inputDirectory 'harbor.yml'), $true)

& docker run --rm `
    --volume "${inputDirectory}:/input" `
    --volume "${harborDataDirectory}:/data" `
    --volume "${installerDirectory}:/compose_location" `
    --volume "${generatedConfigDirectory}:/config" `
    --volume "${harborCertificateDirectory}:/hostfs/hostcerts:ro" `
    goharbor/prepare:v2.15.2 prepare
if ($LASTEXITCODE -ne 0) {
    throw "Harbor Compose 생성 실패 (종료 코드: $LASTEXITCODE)"
}
$temporaryInputConfig = Join-Path $inputDirectory 'harbor.yml'
if (Test-Path -LiteralPath $temporaryInputConfig) {
    [System.IO.File]::Delete($temporaryInputConfig)
}

if (-not (Test-Path -LiteralPath $composePath)) {
    throw "Harbor Compose 파일이 생성되지 않았습니다: $composePath"
}

# prepare 컨테이너 내부의 임시 경로를 실제 Windows 호스트 경로로 바꾼다.
$compose = [System.IO.File]::ReadAllText($composePath)
$dataDockerPath = $harborDataDirectory.Replace('\', '/')
$certDockerPath = $harborCertificateDirectory.Replace('\', '/')
$compose = $compose.Replace('/data/', "$dataDockerPath/")
$compose = $compose.Replace('- /data:', "- ${dataDockerPath}:")
$compose = $compose.Replace("- ${dataDockerPath}/:${dataDockerPath}/:z", "- ${dataDockerPath}/:/data/:z")
$compose = $compose.Replace('/hostcerts/', "$certDockerPath/")
$compose = [regex]::Replace($compose, '127\.0\.0\.1:\d+:10514', "127.0.0.1:${SyslogPort}:10514")
$compose = [regex]::Replace($compose, 'tcp://localhost:\d+', "tcp://localhost:$SyslogPort")
[System.IO.File]::WriteAllText($composePath, $compose, [System.Text.UTF8Encoding]::new($false))

Push-Location $installerDirectory
try {
    & docker compose config --quiet
    if ($LASTEXITCODE -ne 0) {
        throw 'Harbor Compose 설정 검증에 실패했습니다.'
    }
    if (-not $NoStart) {
        & docker compose up -d
        if ($LASTEXITCODE -ne 0) {
            throw "Harbor 시작 실패 (종료 코드: $LASTEXITCODE)"
        }
    }
}
finally {
    Pop-Location
}

$harborUrl = "https://${urlHost}:$HttpsPort/"
$clientAddressPath = Join-Path $clientSetupDirectory 'HARBOR-ADDRESS.txt'
$clientAddress = @"
Harbor UI and Registry: ${urlHost}:$HttpsPort
Projects: docker.io, mcr.microsoft.com, ghcr.io, mits3
Login: docker login ${urlHost}:$HttpsPort
Pull helper: docker-mits3 pull mcr.microsoft.com/dotnet/sdk:10.0
Push helper: docker-mits3 push my-service:1.0 mits3/my-service:1.0
Raw pull path: docker pull ${urlHost}:$HttpsPort/docker.io/library/alpine:3.22
"@
[System.IO.File]::WriteAllText($clientAddressPath, $clientAddress, [System.Text.UTF8Encoding]::new($false))
$serverCredentials = @"
MITS3 폐쇄망 개발 플랫폼 - 서버 관리자 전용
================================================

서버 IP: $normalizedHost
Gitea: https://${urlHost}:14500/
Gitea 관리자 ID: mits3

Harbor: https://${urlHost}:$HttpsPort/
Harbor 초기 관리자 ID: admin
Harbor 초기 관리자 비밀번호: $adminPasswordText

주의:
- 이 파일은 서버 관리자만 보관합니다.
- client-setup 폴더에 복사하거나 일반 사용자에게 배포하지 마세요.
- 최초 로그인 후 운영용 비밀번호로 변경하고 이 파일도 안전하게 보관하거나 폐기하세요.
- 기존 Harbor DB를 복원한 경우 실제 비밀번호는 DB에 저장된 값이 우선합니다.
"@
[System.IO.File]::WriteAllText($serverCredentialsPath, $serverCredentials, [System.Text.UTF8Encoding]::new($false))
Write-Host "Harbor 설정 생성 완료: $harborUrl" -ForegroundColor Green
Write-Host '관리자 ID: admin'
Write-Host "서버 관리자 자격 증명 파일: $serverCredentialsPath"
Write-Host '공유 CA는 Gitea와 Harbor에 함께 사용됩니다.'
if ($NoStart) {
    Write-Host 'NoStart가 지정되어 Harbor는 시작하지 않았습니다.'
}
