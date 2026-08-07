# 04b - npm 의존성을 "패키지별 격리" 로 다시 수집
#
# 왜 필요한가:
#   81개를 한 package.json 에 몰아넣고 lock 을 뽑으면 npm 이 버전을 dedupe 한다.
#   예를 들어 다른 패키지가 content-type@2 를 끌어오면 트리에는 2 만 남고,
#   폐쇄망에서 `npm install express` 를 하면 express 가 요구하는
#   content-type@^1.0.5 가 없어서 ETARGET 으로 실패한다.
#   패키지마다 별도 프로젝트로 해석해야 단독 설치에 필요한 버전이 다 모인다.
param(
    [string]$OutDir = 'D:\nexus-build\npm',
    [string]$ListFile = "$PSScriptRoot\npm-packages.txt",
    [int]$ResolveParallel = 6,
    [int]$DownloadParallel = 12
)

$work = 'D:\nexus-build\npm-per'
New-Item -ItemType Directory -Force -Path $OutDir, $work | Out-Null
$pkgs = Get-Content $ListFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }
"패키지별 해석: $($pkgs.Count) 개"

$failResolve = [System.Collections.Concurrent.ConcurrentBag[string]]::new()
$pkgs | ForEach-Object -ThrottleLimit $ResolveParallel -Parallel {
    $pkg = $_
    $dir = Join-Path $using:work ($pkg -replace '[^\w\.-]', '_')
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    if (Test-Path (Join-Path $dir 'package-lock.json')) { return }
    Push-Location $dir
    try {
        '{"name":"collect","version":"1.0.0","private":true}' | Set-Content 'package.json' -Encoding UTF8
        # 이 시점의 Nexus 는 폐쇄망 모드(proxy offline)라 업스트림을 직접 지정한다.
        $out = & npm install --package-lock-only --no-audit --no-fund --legacy-peer-deps `
            --registry https://registry.npmjs.org/ $pkg 2>&1
        if ($LASTEXITCODE -ne 0) { ($using:failResolve).Add("$pkg :: " + (($out | Select-Object -Last 1) -join ' ')) }
    } finally { Pop-Location }
}
if ($failResolve.Count) { "해석 실패 $($failResolve.Count) 건"; $failResolve | ForEach-Object { "  $_" } }

# 모든 lock 파일에서 tarball URL 을 모은다
$entries = @()
foreach ($lockPath in (Get-ChildItem $work -Recurse -Filter 'package-lock.json')) {
    $lock = Get-Content $lockPath.FullName -Raw | ConvertFrom-Json -AsHashtable
    foreach ($key in $lock.packages.Keys) {
        $v = $lock.packages[$key]
        if (-not $v.ContainsKey('resolved')) { continue }
        if ($v.resolved -notmatch '^https?://') { continue }
        $name = $key -replace '^(.*/)?node_modules/', ''
        if (-not $name) { continue }
        $entries += [pscustomobject]@{
            url  = $v.resolved
            file = ($name -replace '[@/]', '-').TrimStart('-') + "-$($v.version).tgz"
        }
    }
}
$entries = $entries | Sort-Object file -Unique
$existing = (Get-ChildItem $OutDir -File -EA SilentlyContinue).Name
$todo = $entries | Where-Object { $_.file -notin $existing }
"고유 tarball $($entries.Count) 개 / 새로 받을 것 $($todo.Count) 개"

$fail = [System.Collections.Concurrent.ConcurrentBag[string]]::new()
$todo | ForEach-Object -ThrottleLimit $DownloadParallel -Parallel {
    $u = $_.url
    $dst = Join-Path $using:OutDir $_.file
    try { Invoke-WebRequest $u -OutFile $dst -TimeoutSec 180 -MaximumRetryCount 3 -RetryIntervalSec 5 }
    catch { ($using:fail).Add("$($_.Exception.Message)`t$u") }
}

$got = Get-ChildItem $OutDir -File
"보유 tarball: $($got.Count) 개, $([math]::Round(($got | Measure-Object Length -Sum).Sum/1MB,1)) MB"
if ($fail.Count) { "다운로드 실패 $($fail.Count) 건"; $fail | Select-Object -First 10 }
