# 15 - 추가 반입분을 USB 한 폴더로 모은다
#
# 폴더를 하나씩 손으로 복사하면 npm-per-react 같은 걸 빠뜨리기 쉽다.
# (그게 없으면 폐쇄망에서 11-verify-npm-packuments.ps1 을 못 돌린다.)
# 여기서 필요한 것만 모아 SHA256 목록과 안내문까지 같이 만든다.
param(
    [Parameter(Mandatory)][string]$Dest,          # 예: E:\  또는 E:\nexus-add
    [string]$Name = 'nexus-add-2026-08-05',
    [string]$Npm = 'D:\nexus-build\npm-react',
    [string]$NpmLocks = 'D:\nexus-build\npm-per-react',
    [string]$Wheels = 'D:\nexus-build\wheels-extra\new',
    [string]$Nuget = 'D:\nexus-build\nuget-extra-new',
    [switch]$SkipHash                              # 급할 때만. 권장하지 않는다.
)

$ErrorActionPreference = 'Stop'
$root = Join-Path $Dest $Name
New-Item -ItemType Directory -Force -Path $root | Out-Null
"대상: $root"

function Copy-Set([string]$src, [string]$dstName, [string]$filter) {
    if (-not (Test-Path $src)) { throw "없는 폴더: $src" }
    $dst = Join-Path $root $dstName
    New-Item -ItemType Directory -Force -Path $dst | Out-Null
    $files = Get-ChildItem $src -Recurse -File
    if ($filter) { $files = $files | Where-Object { $_.Name -like $filter } }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    foreach ($f in $files) { Copy-Item $f.FullName (Join-Path $dst $f.Name) -Force }
    $sw.Stop()
    $sz = [math]::Round(($files | Measure-Object Length -Sum).Sum / 1MB, 1)
    "  $dstName : $($files.Count) 개 / $sz MB / $([math]::Round($sw.Elapsed.TotalSeconds))초"
}

Copy-Set $Npm    'npm-react' ''
Copy-Set $Wheels 'wheels'    '*.whl'
Copy-Set $Nuget  'nuget'     '*.nupkg'

# npm packument 대조에 쓰는 lock 파일들. 폴더 구조를 그대로 유지해야 한다.
$lockDst = Join-Path $root 'npm-per-react'
if (Test-Path $NpmLocks) {
    New-Item -ItemType Directory -Force -Path $lockDst | Out-Null
    Copy-Item "$NpmLocks\*" $lockDst -Recurse -Force
    "  npm-per-react : lock $(@(Get-ChildItem $lockDst -Recurse -Filter 'package-lock.json').Count) 개"
} else {
    "  경고: $NpmLocks 없음. 폐쇄망에서 11-verify-npm-packuments.ps1 을 못 돌린다."
}

# 업로드/검증에 필요한 스크립트만. crane.exe(12MB) 같은 수집 도구는 뺀다.
$tools = Join-Path $root 'tools'
New-Item -ItemType Directory -Force -Path $tools | Out-Null
foreach ($f in 'upload.ps1', 'nx.ps1', '08-manifest.ps1', '11-verify-npm-packuments.ps1',
    'curlrc.example', 'nxcred.txt.example') {
    Copy-Item (Join-Path $PSScriptRoot $f) $tools -Force
}
$docSrc = Join-Path (Split-Path $PSScriptRoot -Parent) 'docs\추가반입-2026-08-05.md'
if (Test-Path $docSrc) { Copy-Item $docSrc $root -Force }
"  tools : $(@(Get-ChildItem $tools -File).Count) 개"

# ---- 안내문 ----
@'
# 폐쇄망 추가 반입 — 이 폴더만 있으면 됩니다

이미 떠 있는 Nexus 에 패키지만 얹는 작업입니다. payload 재생성은 필요 없습니다.

## 1. 옮겨온 것이 온전한지 확인

```powershell
cd <이 폴더>
Get-Content SHA256SUMS.txt | ForEach-Object {
    $h, $p = $_ -split '  ', 2
    $a = (Get-FileHash $p -Algorithm SHA256).Hash.ToLower()
    if ($a -ne $h) { "손상: $p" }
}
"검사 완료"
```

아무것도 안 나오면 정상입니다.

## 2. 자격증명 준비

```powershell
cd tools
Copy-Item curlrc.example curlrc
# curlrc 안의 "여기에_Nexus_비밀번호" 를 폐쇄망 admin 비밀번호로 교체
```

## 3. 업로드

Nexus 에 네트워크로 닿는 윈도우 PC 어디서든 됩니다 (서버에 직접 안 올라가도 됩니다).

```powershell
$nx = 'http://10.10.10.50:18081'    # 폐쇄망 Nexus 주소로 교체

# npm — 반드시 -Parallel 1 (동시에 올리면 패키지 목록이 덮어써집니다)
.\upload.ps1 -NexusUrl $nx -Dir ..\npm-react -Repository npm-hosted   -Format npm   -Filter *.tgz -Parallel 1

# Python / NuGet — 병렬 가능
.\upload.ps1 -NexusUrl $nx -Dir ..\wheels    -Repository pypi-hosted  -Format pypi  -Filter *.whl
.\upload.ps1 -NexusUrl $nx -Dir ..\nuget     -Repository nuget-hosted -Format nuget -Filter *.nupkg
```

이미 있는 파일은 400 으로 떨어지는데 정상 처리됩니다. 중간에 끊겨도 다시 돌리면 됩니다.

## 4. 확인

```powershell
# npm 목록 누락 전수 대조 — 업로드를 -Parallel 1 로 했어도 반드시 한 번 돌리세요
.\11-verify-npm-packuments.ps1 -Base "$nx/repository/npm-hosted" -Work ..\npm-per-react

# 반입물 목록 갱신 (nxcred.txt 필요)
Copy-Item nxcred.txt.example nxcred.txt   # 안의 비밀번호 교체
$env:NEXUS_URL = $nx
.\08-manifest.ps1
```

## 5. 개발 PC 에서 확인

```powershell
npm create vite@latest myapp -- --template react-ts
cd myapp; npm install; npm run build
```

```powershell
dotnet new webapi -o api; cd api; dotnet restore
```

```bash
pip install fastapi uvicorn python-multipart poetry
```

셋 다 되면 끝입니다. 자세한 배경은 `추가반입-2026-08-05.md` 를 보세요.
'@ | Set-Content (Join-Path $root '반입-안내.md') -Encoding UTF8

# ---- SHA256 ----
if (-not $SkipHash) {
    "SHA256 계산 중..."
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Push-Location $root
    try {
        $lines = Get-ChildItem . -Recurse -File |
            Where-Object { $_.Name -ne 'SHA256SUMS.txt' } |
            ForEach-Object {
                $rel = [IO.Path]::GetRelativePath($root, $_.FullName)
                "$((Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower())  $rel"
            }
        $lines | Set-Content 'SHA256SUMS.txt' -Encoding UTF8
    } finally { Pop-Location }
    $sw.Stop()
    "SHA256SUMS.txt : $($lines.Count) 개 / $([math]::Round($sw.Elapsed.TotalMinutes,1))분"
}

$all = Get-ChildItem $root -Recurse -File
"`n완료: $($all.Count) 개 파일 / $([math]::Round(($all | Measure-Object Length -Sum).Sum/1GB,2)) GB  ->  $root"
