# 03 - pip wheel 다운로드 (패키지별 병렬)
#
# 요구사항 파일 전체를 한 번에 pip download 하면 resolver 가 150개 패키지의
# 버전 조합을 역추적하느라 사실상 끝나지 않는다. 패키지 하나씩 따로 받으면
# 각자 자기 의존성만 풀면 되므로 빠르고, 하나가 실패해도 나머지에 영향이 없다.
# 중복 파일은 업로드 단계에서 파일명 기준으로 걸러진다.
param(
    [string]$OutDir = 'D:\nexus-build\wheels',
    [string]$ListFile = "$PSScriptRoot\requirements-core.txt",
    [int]$Parallel = 6,
    [switch]$SdistFallback,
    # torch 처럼 덩치 큰 세트는 타겟을 좁혀서 받는다
    [string[]]$TargetNames = @('linux-py312', 'linux-py311', 'win-py312')
)

# (이름, 파이썬버전, 플랫폼태그들)
$targets = @(
    @{ name = 'linux-py312'; py = '3.12'; plats = @('manylinux2014_x86_64', 'manylinux_2_17_x86_64', 'manylinux_2_28_x86_64', 'manylinux1_x86_64') }
    @{ name = 'linux-py311'; py = '3.11'; plats = @('manylinux2014_x86_64', 'manylinux_2_17_x86_64', 'manylinux_2_28_x86_64', 'manylinux1_x86_64') }
    @{ name = 'win-py312'; py = '3.12'; plats = @('win_amd64') }
)

$targets = $targets | Where-Object { $_.name -in $TargetNames }
$pkgs = Get-Content $ListFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }
$reqName = [IO.Path]::GetFileNameWithoutExtension($ListFile)
"패키지 $($pkgs.Count) 개 x 타겟 $($targets.Count) 개"

$allFail = @()
foreach ($t in $targets) {
    $dest = Join-Path $OutDir "$reqName-$($t.name)"
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    $platArgs = @(); foreach ($p in $t.plats) { $platArgs += @('--platform', $p) }
    # $using: 는 단순 변수만 받는다. $using:t.py 처럼 속성 접근은 쓰면 안 된다.
    $pyVer = $t.py

    $fail = [System.Collections.Concurrent.ConcurrentBag[string]]::new()
    $sw = [Diagnostics.Stopwatch]::StartNew()

    $pkgs | ForEach-Object -ThrottleLimit $Parallel -Parallel {
        $pkg = $_
        $a = @('-m', 'pip', 'download', $pkg, '-d', $using:dest,
            '--only-binary=:all:', '--python-version', $using:pyVer,
            '--implementation', 'cp', '--no-cache-dir', '--disable-pip-version-check',
            '-q') + $using:platArgs
        $out = & python @a 2>&1
        if ($LASTEXITCODE -ne 0) {
            ($using:fail).Add("$pkg :: " + (($out | Select-Object -Last 1) -join ' '))
        }
    }
    $sw.Stop()

    $n = (Get-ChildItem $dest -File -EA SilentlyContinue).Count
    $sz = [math]::Round(((Get-ChildItem $dest -File -EA SilentlyContinue | Measure-Object Length -Sum).Sum) / 1MB, 1)
    "=== $($t.name): 파일 $n 개 / ${sz}MB / $([math]::Round($sw.Elapsed.TotalMinutes,1))분 / 실패 $($fail.Count) ==="
    $fail | Sort-Object | ForEach-Object { "   $_" }
    $allFail += $fail | ForEach-Object { "$($t.name)`t$_" }
}

# wheel 이 아예 없는 패키지는 sdist 라도 담아둔다 (폐쇄망에서 빌드 가능하면 쓸 수 있음)
if ($SdistFallback) {
    $dest = Join-Path $OutDir "$reqName-sdist"
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    $noWheel = $allFail | ForEach-Object { ($_ -split "`t")[1] -replace ' ::.*', '' } | Sort-Object -Unique
    "=== sdist 폴백: $($noWheel.Count) 개 ==="
    $noWheel | ForEach-Object -ThrottleLimit 6 -Parallel {
        & python -m pip download $_ -d $using:dest --no-binary=:all: --no-deps --no-cache-dir -q 2>&1 | Out-Null
    }
    "   파일 $((Get-ChildItem $dest -File -EA SilentlyContinue).Count) 개"
}

$all = Get-ChildItem $OutDir -Recurse -File -EA SilentlyContinue
"`n총 $($all.Count) 개 파일 / $([math]::Round(($all | Measure-Object Length -Sum).Sum/1GB,2)) GB"
"고유 파일명 $((($all | Group-Object Name).Count)) 개"
if ($allFail.Count) { $allFail | Set-Content "$PSScriptRoot\wheels-fail-$reqName.txt" -Encoding UTF8 }
