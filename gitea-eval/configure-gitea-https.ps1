[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [Alias('TargetIP')]
    [string]$TargetHost,

    [ValidateRange(1, 65535)]
    [int]$HttpsPort = 14500,

    [ValidateRange(1, 65535)]
    [int]$SshPort = 14522,

    [switch]$NoStart
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ($HttpsPort -eq $SshPort) {
    throw 'Gitea HTTPS 포트와 SSH 포트는 서로 달라야 합니다.'
}

$ipAddress = $null
if ([System.Net.IPAddress]::TryParse($TargetHost, [ref]$ipAddress)) {
    # TryParse()가 허용하는 축약/비표준 IP 표기를 정규화한다.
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
$httpsDirectory = Join-Path $baseDirectory 'data\https'
$caCertificatePath = Join-Path $httpsDirectory 'gitea-root-ca.crt'
$caPrivateKeyPath = Join-Path $httpsDirectory 'gitea-root-ca.key'
$serverCertificatePath = Join-Path $httpsDirectory 'gitea.crt'
$serverPrivateKeyPath = Join-Path $httpsDirectory 'gitea.key'
$clientSetupDirectory = Join-Path $baseDirectory 'client-setup'
$clientCaCertificatePath = Join-Path $clientSetupDirectory 'gitea-root-ca.crt'
$envPath = Join-Path $baseDirectory '.env'

[System.IO.Directory]::CreateDirectory($httpsDirectory) | Out-Null
[System.IO.Directory]::CreateDirectory($clientSetupDirectory) | Out-Null

$notBefore = [DateTimeOffset]::UtcNow.AddMinutes(-5)

if ((Test-Path -LiteralPath $caCertificatePath) -xor (Test-Path -LiteralPath $caPrivateKeyPath)) {
    throw 'CA 인증서와 개인 키 중 하나만 존재합니다. data\https 폴더를 확인하세요.'
}

if (-not (Test-Path -LiteralPath $caCertificatePath)) {
    $caKey = [System.Security.Cryptography.RSA]::Create(4096)
    $caRequest = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new(
        'CN=Gitea Airgap Root CA',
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
    # Docker 내부 러너가 Compose 서비스 이름으로 Gitea에 접속할 때 사용한다.
    $subjectAlternativeName.AddDnsName('gitea')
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

    $issuedCertificate = $serverRequest.Create(
        $caCertificate,
        $notBefore,
        $notBefore.AddYears(3),
        $serialNumber
    )
    $serverCertificate = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::CopyWithPrivateKey(
        $issuedCertificate,
        $serverKey
    )

    # 첫 인증서가 서버 인증서이고 뒤의 CA가 체인이 되도록 저장한다.
    $certificateChainPem = $serverCertificate.ExportCertificatePem() + [Environment]::NewLine +
        $caCertificate.ExportCertificatePem() + [Environment]::NewLine
    [System.IO.File]::WriteAllText($serverCertificatePath, $certificateChainPem)
    [System.IO.File]::WriteAllText($serverPrivateKeyPath, $serverKey.ExportPkcs8PrivateKeyPem())
}
finally {
    if ($null -ne $serverCertificate) { $serverCertificate.Dispose() }
    if ($null -ne $issuedCertificate) { $issuedCertificate.Dispose() }
    if ($null -ne $serverKey) { $serverKey.Dispose() }
    $caCertificate.Dispose()
}

$rootUrl = "https://${urlHost}:$HttpsPort/"
$envContent = @"
# Generated by configure-gitea-https.ps1
GITEA_PROTOCOL=https
GITEA_WEB_PORT=$HttpsPort
GITEA_DOMAIN=$normalizedHost
GITEA_ROOT_URL=$rootUrl
GITEA_SSH_DOMAIN=$normalizedHost
GITEA_SSH_PORT=$SshPort
GITEA_CERT_FILE=/data/https/gitea.crt
GITEA_KEY_FILE=/data/https/gitea.key
"@
[System.IO.File]::WriteAllText($envPath, $envContent, [System.Text.UTF8Encoding]::new($false))

Write-Host "HTTPS 설정 생성 완료: $rootUrl"
Write-Host "클라이언트에 배포할 폴더: $clientSetupDirectory"
Write-Warning 'gitea-root-ca.key는 CA 개인 키입니다. 클라이언트에 복사하지 말고 안전하게 보관하세요.'

if (-not $NoStart) {
    Push-Location $baseDirectory
    try {
        & docker compose up -d
        if ($LASTEXITCODE -ne 0) {
            throw "docker compose up -d 실패 (종료 코드: $LASTEXITCODE)"
        }
    }
    finally {
        Pop-Location
    }
    Write-Host "Gitea 재시작 요청 완료: $rootUrl"
}
else {
    Write-Host 'NoStart가 지정되어 컨테이너는 재시작하지 않았습니다.'
}
