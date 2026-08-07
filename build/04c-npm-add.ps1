# 04c - npm 추가 반입 (델타 수집)
#
# 04b 와 같은 "패키지별 격리 해석" 방식이되, 이미 폐쇄망에 들어간 tarball 은 빼고
# 새로 필요한 것만 별도 폴더에 모은다. 그래야 USB 로 옮길 양이 최소가 되고
# 폐쇄망 Nexus 에는 그 폴더만 그대로 업로드하면 된다.
#
# 04b 를 그냥 -ListFile 만 바꿔 돌리면 안 되는 이유:
#   04b 는 D:\nexus-build\npm-per 안의 lock 을 "전부" 훑는다. 기존 1,081 개
#   패키지의 lock 이 거기 남아 있어서, 새 OutDir 로 돌리면 이미 반입한
#   1,288 개를 통째로 다시 받는다.
param(
    [string]$OutDir = 'D:\nexus-build\npm-react',
    [string]$ListFile = "$PSScriptRoot\npm-packages-react.txt",
    [string]$WorkDir = 'D:\nexus-build\npm-per-react',
    # 이미 반입한 tarball 폴더. 파일명 기준으로 중복을 뺀다.
    [string]$HaveDir = 'D:\nexus-build\npm',
    # 폐쇄망에 실제 올라가 있는 목록을 Nexus 에서 직접 확인한다. 비우면 HaveDir 만 본다.
    [string]$NexusUrl = 'http://localhost:18081',
    [string]$Repository = 'npm-hosted',
    [int]$ResolveParallel = 6,
    [int]$DownloadParallel = 12
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $OutDir, $WorkDir | Out-Null
$pkgs = Get-Content $ListFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }
"패키지별 해석: $($pkgs.Count) 개"

# ---- 1. 패키지마다 별도 프로젝트로 해석 (dedupe 방지) ----
$failResolve = [System.Collections.Concurrent.ConcurrentBag[string]]::new()
$pkgs | ForEach-Object -ThrottleLimit $ResolveParallel -Parallel {
    $pkg = $_
    $dir = Join-Path $using:WorkDir ($pkg -replace '[^\w\.-]', '_')
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    if (Test-Path (Join-Path $dir 'package-lock.json')) { return }
    Push-Location $dir
    try {
        '{"name":"collect","version":"1.0.0","private":true}' | Set-Content 'package.json' -Encoding UTF8
        # 로컬 Nexus 는 폐쇄망 모드일 수 있으므로 업스트림을 직접 지정한다.
        $out = & npm install --package-lock-only --no-audit --no-fund --legacy-peer-deps `
            --registry https://registry.npmjs.org/ $pkg 2>&1
        if ($LASTEXITCODE -ne 0) { ($using:failResolve).Add("$pkg :: " + (($out | Select-Object -Last 1) -join ' ')) }
    } finally { Pop-Location }
}
if ($failResolve.Count) {
    "해석 실패 $($failResolve.Count) 건"
    $failResolve | ForEach-Object { "  $_" }
}

# ---- 2. lock 에서 tarball 목록 수집 (이 작업의 lock 만) ----
$entries = @()
foreach ($lockPath in (Get-ChildItem $WorkDir -Recurse -Filter 'package-lock.json')) {
    $lock = Get-Content $lockPath.FullName -Raw | ConvertFrom-Json -AsHashtable
    foreach ($key in $lock.packages.Keys) {
        $v = $lock.packages[$key]
        if (-not $v.ContainsKey('resolved')) { continue }
        if ($v.resolved -notmatch '^https?://') { continue }
        $name = $key -replace '^(.*/)?node_modules/', ''
        if (-not $name) { continue }
        $entries += [pscustomobject]@{
            name    = $name
            version = $v.version
            url     = $v.resolved
            file    = ($name -replace '[@/]', '-').TrimStart('-') + "-$($v.version).tgz"
        }
    }
}
$entries = $entries | Sort-Object file -Unique
"해석 결과 고유 tarball: $($entries.Count) 개"

# ---- 3. 이미 폐쇄망에 있는 것 제외 ----
$have = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
if ($HaveDir -and (Test-Path $HaveDir)) {
    foreach ($f in (Get-ChildItem $HaveDir -File -Filter '*.tgz')) { [void]$have.Add($f.Name) }
    "  기존 tarball 폴더: $($have.Count) 개"
}
if ($NexusUrl) {
    # Nexus 는 스코프를 group 필드에 '@' 없이 담는다 (@types/node -> group=types, name=node).
    $n = 0; $tok = $null; $page = 0
    try {
        do {
            $u = "$NexusUrl/service/rest/v1/components?repository=$Repository" +
                 $(if ($tok) { "&continuationToken=$tok" } else { '' })
            $res = Invoke-RestMethod -Uri $u -TimeoutSec 60
            foreach ($it in $res.items) {
                $full = if ($it.group) { "@$($it.group)/$($it.name)" } else { $it.name }
                [void]$have.Add((($full -replace '[@/]', '-').TrimStart('-') + "-$($it.version).tgz"))
                $n++
            }
            $tok = $res.continuationToken; $page++
        } while ($tok -and $page -lt 500)
        "  Nexus $Repository 확인: $n 개 버전"
    } catch {
        "  경고: Nexus 조회 실패 ($($_.Exception.Message)). 기존 tarball 폴더 기준으로만 거른다."
    }
}

$already = Get-ChildItem $OutDir -File -Filter '*.tgz' -EA SilentlyContinue
foreach ($f in $already) { [void]$have.Add($f.Name) }

$todo = $entries | Where-Object { -not $have.Contains($_.file) }
"신규 다운로드 대상: $($todo.Count) 개 (중복 제외 $($entries.Count - $todo.Count) 개)"

# ---- 4. 다운로드 ----
$fail = [System.Collections.Concurrent.ConcurrentBag[string]]::new()
$todo | ForEach-Object -ThrottleLimit $DownloadParallel -Parallel {
    $u = $_.url
    $dst = Join-Path $using:OutDir $_.file
    try { Invoke-WebRequest $u -OutFile $dst -TimeoutSec 180 -MaximumRetryCount 3 -RetryIntervalSec 5 }
    catch { ($using:fail).Add("$($_.Exception.Message)`t$u") }
}

$got = Get-ChildItem $OutDir -File -Filter '*.tgz'
"보유 tarball: $($got.Count) 개, $([math]::Round(($got | Measure-Object Length -Sum).Sum/1MB,1)) MB  ->  $OutDir"
if ($fail.Count) { "다운로드 실패 $($fail.Count) 건"; $fail | Select-Object -First 10 }

# ---- 5. 신규 목록 기록 (반입물 목록에 덧붙이거나 검증에 쓴다) ----
$report = Join-Path $OutDir 'ADDED.txt'
$entries | Where-Object { $_.file -in $got.Name } |
    Sort-Object name, version |
    ForEach-Object { "$($_.name)`t$($_.version)" } |
    Set-Content $report -Encoding UTF8
"신규 목록 -> $report"
