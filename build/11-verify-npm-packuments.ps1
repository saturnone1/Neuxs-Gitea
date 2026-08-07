# 11 - npm-hosted 의 packument 가 실제 보유 tarball 과 일치하는지 전수 대조
#
# Nexus 는 업로드마다 packument 를 다시 쓴다. 같은 패키지의 여러 버전을
# 동시에 올리면 문서가 덮어써져 "파일은 있는데 목록에 없는" 버전이 생긴다.
# 그 상태에서는 npm install 이 ETARGET 으로 실패한다.
param(
    [string]$Dir = 'D:\nexus-build\npm',
    [string]$Base = 'http://localhost:18081/repository/npm-hosted',
    # 추가 반입분만 대조할 때: -Work D:\nexus-build\npm-per-react
    # 폐쇄망 Nexus 를 볼 때:   -Base http://10.10.10.50:18081/repository/npm-hosted
    [string]$Work = 'D:\nexus-build\npm-per',
    [int]$Parallel = 10
)

# lock 파일들에서 (이름, 버전) 을 정확히 뽑는다. 파일명 파싱은 스코프/프리릴리스에서 틀린다.
$work = $Work
$want = @{}
foreach ($lockPath in (Get-ChildItem $work -Recurse -Filter 'package-lock.json' -EA SilentlyContinue)) {
    $lock = Get-Content $lockPath.FullName -Raw | ConvertFrom-Json -AsHashtable
    foreach ($key in $lock.packages.Keys) {
        $v = $lock.packages[$key]
        if (-not $v.ContainsKey('resolved')) { continue }
        # npm alias 는 설치 경로와 실제 패키지명이 다르다.
        # 예: node_modules/react-is-18 -> name=react-is. 경로명을 쓰면
        # 존재하지 않는 packument 를 조회해 거짓 404 를 보고한다.
        $name = if ($v.ContainsKey('name') -and $v.name) {
            [string]$v.name
        } else {
            $key -replace '^(.*/)?node_modules/', ''
        }
        if (-not $name) { continue }
        if (-not $want.ContainsKey($name)) { $want[$name] = [System.Collections.Generic.HashSet[string]]::new() }
        [void]$want[$name].Add([string]$v.version)
    }
}
"대조 대상: 패키지 $($want.Count) 개 / 버전 $(($want.Values | ForEach-Object { $_.Count } | Measure-Object -Sum).Sum) 개"

$pairs = $want.Keys | ForEach-Object { [pscustomobject]@{ name = $_; versions = @($want[$_]) } }
$bad = [System.Collections.Concurrent.ConcurrentBag[string]]::new()

$pairs | ForEach-Object -ThrottleLimit $Parallel -Parallel {
    $name = $_.name
    $need = $_.versions
    # 스코프 패키지(@types/node)는 URL 인코딩이 필요하다
    $url = "$($using:Base)/" + ($name -replace '/', '%2f')
    try {
        $doc = Invoke-RestMethod $url -TimeoutSec 30
        $have = @($doc.versions.PSObject.Properties.Name)
        $missing = $need | Where-Object { $_ -notin $have }
        if ($missing) { ($using:bad).Add("$name : 목록에 없음 -> $($missing -join ', ')  (목록: $($have -join ', '))") }
    } catch {
        ($using:bad).Add("$name : packument 조회 실패 - $($_.Exception.Message)")
    }
}

if ($bad.Count -eq 0) {
    "전부 일치 (누락 0)"
    Remove-Item "$PSScriptRoot\npm-packument-missing.txt" -Force -ErrorAction SilentlyContinue
} else {
    "불일치 $($bad.Count) 건:"
    $bad | Sort-Object | Select-Object -First 40 | ForEach-Object { "  $_" }
    $bad | Sort-Object | Set-Content "$PSScriptRoot\npm-packument-missing.txt" -Encoding UTF8
    exit 1
}
