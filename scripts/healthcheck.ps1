<#
  복원 직후 자가 점검 (Windows)

      .\scripts\healthcheck.ps1
      .\scripts\healthcheck.ps1 -NexusHost 10.10.10.50   # 다른 PC 에서 원격 점검

  "반입했는데 막상 안 되더라" 를 막기 위한 스크립트다.
  설정만 보는 게 아니라 실제로 pull / install 을 해 본다.
#>
[CmdletBinding()]
param(
    [string]$NexusHost = 'localhost',
    [int]$UiPort = 18081,
    [switch]$SkipFunctional
)

$base = "http://${NexusHost}:$UiPort"
$pass = 0; $fail = 0
function Check($name, [scriptblock]$test) {
    try {
        $r = & $test
        if ($r -eq $false) { throw '조건 불충족' }
        "  [ OK ] $name" + $(if ($r -and $r -ne $true) { " - $r" } else { '' })
        $script:pass++
    } catch {
        "  [FAIL] $name - $($_.Exception.Message)"
        $script:fail++
    }
}

"=== 1. Nexus 기본 ==="
Check 'REST status' { Invoke-RestMethod "$base/service/rest/v1/status" -TimeoutSec 10 | Out-Null; $true }
Check '웹 UI 응답' { (Invoke-WebRequest $base -TimeoutSec 10 -UseBasicParsing).StatusCode -eq 200 }

"`n=== 2. 저장소 상태 ==="
$repos = Invoke-RestMethod "$base/service/rest/v1/repositories" -TimeoutSec 20
foreach ($r in $repos | Sort-Object format, name) {
    if ($r.type -eq 'group') { continue }
    $n = 0; $tok = $null; $page = 0
    do {
        $u = "$base/service/rest/v1/components?repository=$($r.name)" + $(if ($tok) { "&continuationToken=$tok" } else { '' })
        try { $res = Invoke-RestMethod $u -TimeoutSec 30 } catch { break }
        $n += $res.items.Count; $tok = $res.continuationToken; $page++
    } while ($tok -and $page -lt 200)
    "  {0,-20} {1,-8} {2,6} 개" -f $r.name, $r.format, $n
}

"`n=== 3. 그룹 구성 (폐쇄망에서는 hosted 만 들어 있어야 정상) ==="
foreach ($g in $repos | Where-Object { $_.type -eq 'group' }) {
    $fmt = if ($g.format -eq 'maven2') { 'maven' } else { $g.format }
    try {
        $d = Invoke-RestMethod "$base/service/rest/v1/repositories/$fmt/group/$($g.name)" -TimeoutSec 10
        $members = $d.group.memberNames -join ', '
        $hasProxy = ($repos | Where-Object { $_.name -in $d.group.memberNames -and $_.type -eq 'proxy' }).Count
        $mark = if ($hasProxy) { '주의: proxy 포함' } else { 'hosted 전용' }
        "  {0,-16} [{1}]  <- {2}" -f $g.name, $members, $mark
    } catch { "  $($g.name) : 조회 실패" }
}

"`n=== 4. docker 커넥터 포트 ==="
foreach ($p in 5000, 5001, 5002, 5003, 5004) {
    Check "포트 $p /v2/" {
        $r = Invoke-WebRequest "http://${NexusHost}:$p/v2/" -TimeoutSec 10 -SkipHttpErrorCheck -UseBasicParsing
        if ($r.Headers['Docker-Distribution-Api-Version']) { "registry/2.0" } else { $false }
    }
}

"`n=== 5. nginx 라우터 (Host 헤더 분기) ==="
Check '라우터 헬스' {
    (Invoke-WebRequest "http://${NexusHost}/_router_health" -TimeoutSec 10 -UseBasicParsing).Content.Trim()
}
foreach ($h in 'mcr.microsoft.com', 'ghcr.io', 'quay.io') {
    Check "Host: $h -> 레지스트리" {
        $r = Invoke-WebRequest "http://${NexusHost}/v2/" -Headers @{ Host = $h } -TimeoutSec 10 -SkipHttpErrorCheck -UseBasicParsing
        if ($r.Headers['Docker-Distribution-Api-Version']) { 'registry/2.0' } else { $false }
    }
}

if (-not $SkipFunctional) {
    "`n=== 6. 실제 동작 시험 ==="
    Check 'docker pull alpine:3.22' {
        & docker pull alpine:3.22 *>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { $false } else { $true }
    }
    Check 'docker pull mcr.microsoft.com/dotnet/runtime:8.0' {
        & docker pull mcr.microsoft.com/dotnet/runtime:8.0 *>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { $false } else { $true }
    }
    Check 'pip download requests' {
        $tmp = Join-Path $env:TEMP "hc-pip-$(Get-Random)"
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        & python -m pip download requests -d $tmp --no-cache-dir -q *>&1 | Out-Null
        $ok = $LASTEXITCODE -eq 0
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
        $ok
    }
    Check 'npm view express version' {
        $v = & npm view express version 2>&1
        if ($LASTEXITCODE -ne 0) { $false } else { "$v" }
    }
}

"`n=== 결과: 성공 $pass / 실패 $fail ==="
if ($fail -gt 0) { exit 1 }
