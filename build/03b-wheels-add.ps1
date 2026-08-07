# 03b - Python wheel 추가 반입 (델타 수집)
#
# 03 과 같은 "패키지별 개별 download" 방식이되, 이미 폐쇄망에 들어간 파일은 빼고
# 새로 필요한 것만 별도 폴더에 모은다. USB 로 옮길 양이 최소가 되고, 폐쇄망
# Nexus 에는 그 폴더만 그대로 업로드하면 된다.
#
# pip 는 의존성을 매번 통째로 다시 받으므로, 받은 뒤에 기존 보유분과 비교해서
# 중복을 지우는 방식을 쓴다 (다운로드 양보다 업로드 양을 줄이는 게 목적이다).
param(
    [string]$OutDir = 'D:\nexus-build\wheels-extra',
    [string]$ListFile = "$PSScriptRoot\requirements-extra.txt",
    # 이미 반입한 wheel 들이 있는 폴더 (하위 폴더 전부 훑는다)
    [string]$HaveDir = 'D:\nexus-build\wheels',
    [int]$Parallel = 6,
    [string[]]$TargetNames = @('linux-py312', 'linux-py311', 'win-py312'),
    # 리눅스 타겟은 리눅스 컨테이너 안에서 받는다.
    #   pip 의 --platform 은 wheel 태그만 바꾸고 환경 마커는 바꾸지 않는다.
    #   윈도우에서 리눅스용을 받으면 sys_platform == "linux" 조건부 의존성이
    #   통째로 빠진다. 실제로 keyring 의 SecretStorage/jeepney 가 이렇게 누락돼
    #   폐쇄망 리눅스에서 poetry 설치가 실패하는 상태였다.
    [string]$LinuxImage = 'python:3.12-slim',
    [switch]$NoContainer
)

# (이름, 파이썬버전, 플랫폼태그들) — 03 과 동일하게 맞춘다
$targets = @(
    @{ name = 'linux-py312'; py = '3.12'; plats = @('manylinux2014_x86_64', 'manylinux_2_17_x86_64', 'manylinux_2_28_x86_64', 'manylinux1_x86_64') }
    @{ name = 'linux-py311'; py = '3.11'; plats = @('manylinux2014_x86_64', 'manylinux_2_17_x86_64', 'manylinux_2_28_x86_64', 'manylinux1_x86_64') }
    @{ name = 'win-py312'; py = '3.12'; plats = @('win_amd64') }
)
$targets = $targets | Where-Object { $_.name -in $TargetNames }
$pkgs = Get-Content $ListFile | ForEach-Object { ($_ -split '#')[0].Trim() } | Where-Object { $_ }
"패키지 $($pkgs.Count) 개 x 타겟 $($targets.Count) 개"

$useContainer = $false
if (-not $NoContainer) {
    docker version --format '{{.Server.Version}}' *>$null
    $useContainer = ($LASTEXITCODE -eq 0)
    if (-not $useContainer) { '경고: 도커를 쓸 수 없다. 리눅스 타겟을 윈도우에서 받으면 리눅스 전용 조건부 의존성이 빠진다.' }
}

$staging = Join-Path $OutDir '_staging'
$allFail = @()
foreach ($t in $targets) {
    $dest = Join-Path $staging $t.name
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    $platArgs = @(); foreach ($p in $t.plats) { $platArgs += @('--platform', $p) }
    $pyVer = $t.py   # $using: 는 단순 변수만 받는다
    $inContainer = $useContainer -and ($t.name -like 'linux-*')
    if ($inContainer) { "  ($($t.name) 는 $LinuxImage 컨테이너 안에서 받는다)" }

    $fail = [System.Collections.Concurrent.ConcurrentBag[string]]::new()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $pkgs | ForEach-Object -ThrottleLimit $Parallel -Parallel {
        $common = @('-m', 'pip', 'download', $_,
            '--only-binary=:all:', '--python-version', $using:pyVer,
            '--implementation', 'cp', '--no-cache-dir', '--disable-pip-version-check',
            '-q') + $using:platArgs
        if ($using:inContainer) {
            $a = @('run', '--rm', '-v', "$($using:dest):/out", $using:LinuxImage, 'python') +
                $common + @('-d', '/out')
            $out = & docker @a 2>&1
        } else {
            $out = & python @($common + @('-d', $using:dest)) 2>&1
        }
        if ($LASTEXITCODE -ne 0) { ($using:fail).Add("$_ :: " + (($out | Select-Object -Last 1) -join ' ')) }
    }
    $sw.Stop()
    $n = (Get-ChildItem $dest -File -EA SilentlyContinue).Count
    "=== $($t.name): 파일 $n 개 / $([math]::Round($sw.Elapsed.TotalMinutes,1))분 / 실패 $($fail.Count) ==="
    $fail | Sort-Object | ForEach-Object { "   $_" }
    $allFail += $fail | ForEach-Object { "$($t.name)`t$_" }
}

# ---- 이미 보유한 파일 제외 ----
$have = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
if ($HaveDir -and (Test-Path $HaveDir)) {
    foreach ($f in (Get-ChildItem $HaveDir -Recurse -File)) { [void]$have.Add($f.Name) }
}
"기존 보유 파일: $($have.Count) 개"

$newDir = Join-Path $OutDir 'new'
New-Item -ItemType Directory -Force -Path $newDir | Out-Null
$moved = 0; $skipped = 0
foreach ($f in (Get-ChildItem $staging -Recurse -File)) {
    if ($have.Contains($f.Name)) { $skipped++; continue }
    $dst = Join-Path $newDir $f.Name
    if (Test-Path $dst) { $skipped++; continue }
    Move-Item $f.FullName $dst
    [void]$have.Add($f.Name)
    $moved++
}
Remove-Item $staging -Recurse -Force -EA SilentlyContinue

$got = Get-ChildItem $newDir -File
"신규 $moved 개 / 중복 제외 $skipped 개"
"업로드 대상: $($got.Count) 개, $([math]::Round(($got | Measure-Object Length -Sum).Sum/1MB,1)) MB  ->  $newDir"
if ($allFail.Count) {
    $f = "$PSScriptRoot\wheels-fail-extra.txt"
    $allFail | Set-Content $f -Encoding UTF8
    "다운로드 실패 $($allFail.Count) 건 -> $f"
}
