# 01 - Nexus 저장소/커넥터 재구성 (온라인 PC)
. "$PSScriptRoot\nx.ps1"

function Ensure-DockerHosted {
    param([string]$Name, [int]$Port)
    $body = @{
        name    = $Name
        online  = $true
        storage = @{
            blobStoreName               = 'default'
            strictContentTypeValidation = $true
            writePolicy                 = 'ALLOW'
            latestPolicy                = $false
        }
        docker  = @{
            v1Enabled      = $false
            forceBasicAuth = $false
            httpPort       = $Port
            httpsPort      = $null
            subdomain      = $null
        }
    }
    $r = NxRaw "/service/rest/v1/repositories/docker/hosted/$Name" 'GET'
    if ($r.StatusCode -eq 200) {
        $u = NxRaw "/service/rest/v1/repositories/docker/hosted/$Name" 'PUT' $body
        "UPDATE hosted $Name port=$Port -> $($u.StatusCode)"
    } else {
        $u = NxRaw "/service/rest/v1/repositories/docker/hosted" 'POST' $body
        "CREATE hosted $Name port=$Port -> $($u.StatusCode)"
    }
}

function Ensure-DockerGroup {
    param([string]$Name, [string[]]$Members, [int]$Port)
    $body = @{
        name    = $Name
        online  = $true
        storage = @{ blobStoreName = 'default'; strictContentTypeValidation = $true }
        group   = @{ memberNames = $Members }
        docker  = @{
            v1Enabled      = $false
            forceBasicAuth = $false
            httpPort       = $Port
            httpsPort      = $null
            subdomain      = $null
        }
    }
    $r = NxRaw "/service/rest/v1/repositories/docker/group/$Name" 'GET'
    if ($r.StatusCode -eq 200) {
        $u = NxRaw "/service/rest/v1/repositories/docker/group/$Name" 'PUT' $body
        "UPDATE group $Name [$($Members -join ',')] port=$Port -> $($u.StatusCode)"
    } else {
        $u = NxRaw "/service/rest/v1/repositories/docker/group" 'POST' $body
        "CREATE group $Name [$($Members -join ',')] port=$Port -> $($u.StatusCode)"
    }
}

# ---------------------------------------------------------------
# 1) 업스트림 레지스트리별 hosted 저장소 + 전용 docker 커넥터 포트
#    폐쇄망에서는 hosted 만 서비스한다 (proxy 캐시는 404 의 원인).
# ---------------------------------------------------------------
Ensure-DockerHosted -Name 'docker-hosted' -Port 5001   # Docker Hub 미러 (push 대상)
Ensure-DockerHosted -Name 'mcr-hosted'    -Port 5002   # mcr.microsoft.com
Ensure-DockerHosted -Name 'ghcr-hosted'   -Port 5003   # ghcr.io
Ensure-DockerHosted -Name 'quay-hosted'   -Port 5004   # quay.io

# docker-group : 폐쇄망 클라이언트의 registry-mirrors 대상 (Docker Hub 용)
Ensure-DockerGroup -Name 'docker-group' -Members @('docker-hosted', 'docker-hub-proxy') -Port 5000

# ---------------------------------------------------------------
# 2) proxy 저장소 캐시 만료 차단
#    metadataMaxAge 1440(24h) 이 "반입 하루 뒤부터 깨지는" 원인이었다.
#    -1 = 영구, negativeCache off, autoBlock off, foreign layer 캐싱 on.
# ---------------------------------------------------------------
$dockerProxies = @('docker-hub-proxy', 'mcr-proxy')
foreach ($p in $dockerProxies) {
    $c = Nx "/service/rest/v1/repositories/docker/proxy/$p"
    $c.proxy.metadataMaxAge = -1
    $c.proxy.contentMaxAge = -1
    $c.negativeCache.enabled = $false
    $c.httpClient.autoBlock = $false
    $c.dockerProxy.cacheForeignLayers = $true
    $c.dockerProxy.foreignLayerUrlWhitelist = @('.*')
    $u = NxRaw "/service/rest/v1/repositories/docker/proxy/$p" 'PUT' $c
    "PATCH docker proxy $p -> $($u.StatusCode)"
}

# 주의: maven2 포맷의 REST 경로는 'maven' 이다 (포맷 이름과 다름).
$otherProxies = @{ 'pypi' = @('pypi-proxy'); 'npm' = @('npm-proxy'); 'nuget' = @('nuget.org-proxy'); 'maven' = @('maven-central') }
foreach ($fmt in $otherProxies.Keys) {
    foreach ($p in $otherProxies[$fmt]) {
        $c = Nx "/service/rest/v1/repositories/$fmt/proxy/$p"
        $c.proxy.metadataMaxAge = -1
        $c.proxy.contentMaxAge = -1
        $c.negativeCache.enabled = $false
        $c.httpClient.autoBlock = $false
        $u = NxRaw "/service/rest/v1/repositories/$fmt/proxy/$p" 'PUT' $c
        "PATCH $fmt proxy $p -> $($u.StatusCode)"
    }
}

# ---------------------------------------------------------------
# 3) npm 토큰 realm 활성화 (폐쇄망에서 npm publish 하려면 필요)
# ---------------------------------------------------------------
$realms = @(Nx '/service/rest/v1/security/realms/active')
foreach ($need in @('NpmToken')) {
    if ($realms -notcontains $need) { $realms += $need }
}
$u = NxRaw '/service/rest/v1/security/realms/active' 'PUT' $realms
"REALMS $($realms -join ',') -> $($u.StatusCode)"

"`n=== 최종 docker 저장소 상태 ==="
(Nx '/service/rest/v1/repositories') | Where-Object { $_.format -eq 'docker' } | ForEach-Object {
    $d = switch ($_.type) {
        'hosted' { Nx "/service/rest/v1/repositories/docker/hosted/$($_.name)" }
        'proxy' { Nx "/service/rest/v1/repositories/docker/proxy/$($_.name)" }
        'group' { Nx "/service/rest/v1/repositories/docker/group/$($_.name)" }
    }
    "{0,-18} {1,-7} httpPort={2}" -f $d.name, $_.type, $d.docker.httpPort
}
