# 09 - 폐쇄망 조건 검증
#
# "반입했더니 안 되더라" 를 반출 전에 잡는 게 목적이다.
# 업스트림 도메인을 127.0.0.1 로 블랙홀 처리한 깨끗한 컨테이너 안에서
# 실제로 docker pull / pip install / npm install / dotnet add package 를 돌린다.
# 인터넷으로 새어나가면 바로 실패하므로 결과를 신뢰할 수 있다.
param(
    [string]$Network = 'nexus_default',
    [string]$NexusHost = 'nexus',   # 컨테이너 네트워크 안에서의 이름
    [int]$UiPort = 8081,            # 컨테이너 내부 포트
    [switch]$KeepContainers
)

$ErrorActionPreference = 'Continue'
$cfg = Join-Path $PSScriptRoot 'verify-cfg'
New-Item -ItemType Directory -Force -Path $cfg | Out-Null
$nexusUrl = "http://${NexusHost}:$UiPort"

$pass = 0; $fail = 0; $results = @()
function Result($name, $ok, $detail = '') {
    if ($ok) { $script:pass++; $tag = '[ OK ]' } else { $script:fail++; $tag = '[FAIL]' }
    "$tag $name$(if($detail){" - $detail"})"
    $script:results += [pscustomobject]@{ test = $name; ok = [bool]$ok; detail = "$detail" }
}

$router = 'verify-router'; $dind = 'verify-dind'
function Cleanup { foreach ($c in $router, $dind) { docker rm -f $c *>$null } }
Cleanup

# ---- 설정 파일들을 미리 만들어 두고 컨테이너에 마운트한다 ----
# (환경변수로 JSON/XML 을 넘기면 셸 인용 때문에 깨지기 쉽다)
@{
    'registry-mirrors'    = @("http://${NexusHost}:5000")
    'insecure-registries' = @("${NexusHost}:5000", "${NexusHost}:5001", 'mcr.microsoft.com', 'ghcr.io', 'quay.io')
} | ConvertTo-Json -Depth 5 | Set-Content "$cfg\daemon.json" -Encoding ASCII

"[global]`nindex-url = $nexusUrl/repository/pypi-group/simple`ntrusted-host = $NexusHost`ntimeout = 60`n" `
    -replace "`r`n", "`n" | Set-Content "$cfg\pip.conf" -Encoding ASCII -NoNewline

"registry=$nexusUrl/repository/npm-group/`nstrict-ssl=false`naudit=false`nfund=false`n" `
    -replace "`r`n", "`n" | Set-Content "$cfg\npmrc" -Encoding ASCII -NoNewline

@"
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <packageSources>
    <clear />
    <add key="nexus" value="$nexusUrl/repository/nuget-group/index.json" protocolVersion="3" />
  </packageSources>
</configuration>
"@ -replace "`r`n", "`n" | Set-Content "$cfg\NuGet.Config" -Encoding ASCII -NoNewline

# ---------------------------------------------------------------
# 0) Host 헤더 라우터 (반출할 nginx 설정 그대로)
# ---------------------------------------------------------------
"=== 0. nginx Host 라우터 ==="
$nginxDir = 'D:\nexus-airgap-export\server\nginx'
docker run -d --name $router --network $Network `
    -v "${nginxDir}\nginx.conf:/etc/nginx/nginx.conf:ro" `
    -v "${nginxDir}\conf.d:/etc/nginx/conf.d:ro" `
    nginx:1.28-alpine *>$null
Start-Sleep -Seconds 4
$routerIp = (docker inspect $router --format "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}" 2>$null)
if (-not $routerIp) { docker logs $router 2>&1 | Select-Object -Last 20; throw '라우터 기동 실패' }
Result 'nginx 라우터 기동' $true "ip=$routerIp"

$hcode = docker run --rm --network $Network curlimages/curl:latest -s -o /dev/null -w '%{http_code}' "http://$routerIp/_router_health" 2>$null
Result '라우터 헬스체크' ($hcode -eq '200') "http=$hcode"

foreach ($h in 'mcr.microsoft.com', 'ghcr.io', 'quay.io') {
    $hdr = docker run --rm --network $Network curlimages/curl:latest -s -D - -o /dev/null -H "Host: $h" "http://$routerIp/v2/" 2>$null
    Result "Host 분기: $h" ("$hdr" -match '(?i)docker-distribution-api-version')
}

# ---------------------------------------------------------------
# 1) Docker : 격리 데몬에서 원본 이름으로 pull
# ---------------------------------------------------------------
"`n=== 1. Docker (격리 데몬 / 업스트림 차단) ==="
docker pull docker:27-dind *>$null
docker run -d --name $dind --privileged --network $Network `
    -e DOCKER_TLS_CERTDIR= `
    -v "${cfg}\daemon.json:/etc/docker/daemon.json:ro" `
    --add-host "mcr.microsoft.com:$routerIp" `
    --add-host "ghcr.io:$routerIp" `
    --add-host "quay.io:$routerIp" `
    --add-host 'registry-1.docker.io:127.0.0.1' `
    --add-host 'index.docker.io:127.0.0.1' `
    --add-host 'auth.docker.io:127.0.0.1' `
    --add-host 'production.cloudflare.docker.com:127.0.0.1' `
    docker:27-dind *>$null

$ready = $false
for ($i = 0; $i -lt 40; $i++) {
    Start-Sleep -Seconds 3
    docker exec $dind docker info *>$null
    if ($LASTEXITCODE -eq 0) { $ready = $true; break }
}
Result 'dind 데몬 기동' $ready
if (-not $ready) { docker logs $dind 2>&1 | Select-Object -Last 20 }

if ($ready) {
    $mirror = (docker exec $dind docker info --format '{{json .RegistryConfig.Mirrors}}' 2>&1) -join ''
    Result 'registry-mirrors 적용' ($mirror -match '5000') $mirror

    foreach ($img in 'alpine:3.22', 'redis:8', 'python:3.12-slim', 'nginx:alpine', 'postgres:17-alpine') {
        docker exec $dind docker pull $img *>$null
        Result "docker pull $img" ($LASTEXITCODE -eq 0)
    }
    foreach ($img in 'mcr.microsoft.com/dotnet/runtime:8.0', 'mcr.microsoft.com/dotnet/sdk:8.0') {
        docker exec $dind docker pull $img *>$null
        Result "docker pull $img" ($LASTEXITCODE -eq 0)
    }
    docker exec $dind docker pull 'ghcr.io/huggingface/text-embeddings-inference:cpu-1.9' *>$null
    Result 'docker pull ghcr.io/huggingface/text-embeddings-inference:cpu-1.9' ($LASTEXITCODE -eq 0)

    # 반입 안 된 이미지는 반드시 실패해야 한다 (= 인터넷으로 새지 않았다는 증거)
    docker exec $dind docker pull 'jenkins/jenkins:lts' *>$null
    Result '미반입 이미지는 실패해야 정상 (jenkins/jenkins:lts)' ($LASTEXITCODE -ne 0)
}

# ---------------------------------------------------------------
# 2) pip
# ---------------------------------------------------------------
"`n=== 2. pip (업스트림 차단) ==="
foreach ($pkg in 'requests', 'matplotlib', 'fastapi', 'pandas', 'scikit-learn') {
    $out = docker run --rm --network $Network `
        --add-host 'pypi.org:127.0.0.1' --add-host 'files.pythonhosted.org:127.0.0.1' `
        -v "${cfg}\pip.conf:/etc/pip.conf:ro" `
        python:3.12-slim pip install --no-cache-dir -q $pkg 2>&1
    Result "pip install $pkg" ($LASTEXITCODE -eq 0) $(if ($LASTEXITCODE -ne 0) { ("$out" -split "`n" | Select-Object -Last 1) })
}

# ---------------------------------------------------------------
# 3) npm
# ---------------------------------------------------------------
"`n=== 3. npm (업스트림 차단) ==="
foreach ($pkg in 'express', 'typescript', 'axios', 'vite') {
    $out = docker run --rm --network $Network `
        --add-host 'registry.npmjs.org:127.0.0.1' `
        -v "${cfg}\npmrc:/root/.npmrc:ro" `
        -w /tmp node:22-alpine npm install --no-audit --no-fund --silent $pkg 2>&1
    Result "npm install $pkg" ($LASTEXITCODE -eq 0) $(if ($LASTEXITCODE -ne 0) { ("$out" -split "`n" | Select-Object -Last 1) })
}

# ---------------------------------------------------------------
# 4) NuGet
# ---------------------------------------------------------------
"`n=== 4. NuGet (업스트림 차단) ==="
foreach ($pkg in 'Newtonsoft.Json', 'Serilog', 'Dapper') {
    $out = docker run --rm --network $Network `
        --add-host 'api.nuget.org:127.0.0.1' --add-host 'www.nuget.org:127.0.0.1' `
        -v "${cfg}\NuGet.Config:/root/.nuget/NuGet/NuGet.Config:ro" `
        mcr.microsoft.com/dotnet/sdk:8.0 `
        bash -c "set -o pipefail; cd /tmp && dotnet new console -o app --force >/dev/null 2>&1 && cd app && dotnet add package $pkg" 2>&1
    Result "dotnet add package $pkg" ($LASTEXITCODE -eq 0) $(if ($LASTEXITCODE -ne 0) { ("$out" -split "`n" | Select-Object -Last 1) })
}

if (-not $KeepContainers) { Cleanup }

"`n=== 결과: 성공 $pass / 실패 $fail ==="
$results | Where-Object { -not $_.ok } | ForEach-Object { "  실패: $($_.test)  $($_.detail)" }
$results | Export-Csv -NoTypeInformation -Encoding UTF8 "$PSScriptRoot\verify-result.csv"
