# 12 - React 시나리오 완결성 검사 (반출 전, Nexus 없이)
#
# "패키지를 담았다" 와 "폐쇄망에서 프로젝트가 만들어진다" 는 다른 얘기다.
# create-vite 는 템플릿의 package.json 을 그대로 복사할 뿐이라, 템플릿이 요구하는
# 버전 범위를 만족하는 tarball 이 저장소에 없으면 스캐폴딩 직후 npm install 이
# ETARGET 으로 죽는다. 실제로 create-vite 9.1.2 의 template-react-ts 는
# typescript ~6.0.2 와 @types/node ^24.13.3 을 요구하는데, 기존 반입분은
# 7.0.2 / 26.1.2 라 둘 다 범위 밖이었다.
#
# 검사 방법: 보유 tarball 만 서빙하는 로컬 레지스트리(12-offline-registry.mjs)를
# 띄우고 거기에 대고 해석한다. 업스트림에 대고 해석하면 폐쇄망이 실제로 고를
# 버전과 어긋나서 오탐이 쏟아진다 (vite 가 요구하는 rolldown ~1.2.0 은 보유분
# 1.2.2 로 충분한데 업스트림은 1.2.3 을 주고, 1.2.3 은 @oxc-project/types 를
# =0.143.0 으로 못박아 버린다). 재고를 똑같이 맞춰야 판정이 의미가 있다.
#
# 자격증명도 Nexus 도 컨테이너도 필요 없다. 최종 확인은 업로드 후
# 09-verify-offline.ps1 (업스트림 차단 컨테이너) 로 한다.
param(
    [string[]]$TgzDirs = @('D:\nexus-build\npm', 'D:\nexus-build\npm-react'),
    [string]$CreateViteTgz = '',   # 비우면 위 폴더에서 찾는다
    [string]$Work = 'D:\nexus-build\npm-verify-react',
    [int]$Port = 4873,
    # 템플릿은 lock 해석에 그치지 않고 실제 node_modules 까지 만들어 본다
    [switch]$SkipFullInstall
)

$ErrorActionPreference = 'Stop'
$pass = 0; $fail = 0; $results = @()
function Result($name, $ok, $detail = '') {
    if ($ok) { $script:pass++; $tag = '[ OK ]' } else { $script:fail++; $tag = '[FAIL]' }
    "$tag $name$(if($detail){" - $detail"})"
    $script:results += [pscustomobject]@{ test = $name; ok = [bool]$ok; detail = "$detail" }
}

New-Item -ItemType Directory -Force -Path $Work | Out-Null

# ---- 1. create-vite 템플릿 꺼내기 ----
if (-not $CreateViteTgz) {
    $CreateViteTgz = (Get-ChildItem $TgzDirs -File -Filter 'create-vite-*.tgz' -EA SilentlyContinue |
        Sort-Object Name | Select-Object -Last 1).FullName
}
if (-not $CreateViteTgz -or -not (Test-Path $CreateViteTgz)) {
    throw 'create-vite tarball 을 찾지 못했다. 먼저 04c-npm-add.ps1 을 돌릴 것.'
}
"create-vite: $(Split-Path $CreateViteTgz -Leaf)"
$extract = Join-Path $Work '_create-vite'
if (Test-Path $extract) { Remove-Item $extract -Recurse -Force }
New-Item -ItemType Directory -Force -Path $extract | Out-Null
tar -xzf $CreateViteTgz -C $extract
$templates = @(Get-ChildItem (Join-Path $extract 'package') -Directory -Filter 'template-react*')
Result 'react 템플릿 발견' ($templates.Count -gt 0) (($templates.Name) -join ', ')

# ---- 2. 검사 대상: 템플릿 원본 + 실무에서 얹는 조합 ----
$cases = @()
foreach ($t in $templates) {
    $cases += [pscustomobject]@{
        name = "create-vite $($t.Name)"
        json = (Get-Content (Join-Path $t.FullName 'package.json') -Raw)
        full = (-not $SkipFullInstall)
    }
}
$extra = [ordered]@{
    'react-ts + 라우팅/상태/폼' = @{
        dependencies = [ordered]@{ react = '^19.2.8'; 'react-dom' = '^19.2.8'; 'react-router-dom' = '*';
            '@tanstack/react-query' = '*'; zustand = '*'; 'react-hook-form' = '*'; '@hookform/resolvers' = '*'; zod = '*' }
    }
    'react-ts + tailwind v4'    = @{
        dependencies    = [ordered]@{ react = '^19.2.8'; 'react-dom' = '^19.2.8' }
        devDependencies = [ordered]@{ vite = '^8.2.0'; tailwindcss = '*'; '@tailwindcss/vite' = '*' }
    }
    'react-ts + 테스트'         = @{
        dependencies    = [ordered]@{ react = '^19.2.8'; 'react-dom' = '^19.2.8' }
        devDependencies = [ordered]@{ vitest = '*'; jsdom = '*'; '@testing-library/react' = '*';
            '@testing-library/jest-dom' = '*'; '@testing-library/user-event' = '*'; '@vitest/coverage-v8' = '*' }
    }
    'react-ts + UI킷/차트/i18n' = @{
        dependencies = [ordered]@{ react = '^19.2.8'; 'react-dom' = '^19.2.8'; '@mui/material' = '*';
            '@emotion/react' = '*'; '@emotion/styled' = '*'; antd = '*'; recharts = '*'; motion = '*';
            i18next = '*'; 'react-i18next' = '*'; 'lucide-react' = '*'; 'tailwind-merge' = '*';
            'class-variance-authority' = '*' }
    }
    'react + 상태관리(redux)'   = @{
        dependencies = [ordered]@{ react = '^19.2.8'; 'react-dom' = '^19.2.8'; '@reduxjs/toolkit' = '*';
            'react-redux' = '*'; immer = '*'; swr = '*' }
    }
    'react-ts + eslint 구성'    = @{
        devDependencies = [ordered]@{ eslint = '*'; '@eslint/js' = '*'; globals = '*'; 'typescript-eslint' = '*';
            'eslint-plugin-react-hooks' = '*'; 'eslint-plugin-react-refresh' = '*' }
    }
}
foreach ($k in $extra.Keys) {
    $o = [ordered]@{ name = 'verify-app'; version = '0.0.0'; private = $true }
    foreach ($kk in $extra[$k].Keys) { $o[$kk] = $extra[$k][$kk] }
    $cases += [pscustomobject]@{ name = $k; json = ($o | ConvertTo-Json -Depth 10); full = $false }
}

# ---- 3. 보유분만 서빙하는 로컬 레지스트리 기동 ----
$mjs = Join-Path $PSScriptRoot '12-offline-registry.mjs'
$outLog = Join-Path $Work 'registry-out.log'
$errLog = Join-Path $Work 'registry-err.log'
Remove-Item $outLog, $errLog -Force -EA SilentlyContinue
$proc = Start-Process -FilePath 'node' -ArgumentList (@($mjs, $Port) + $TgzDirs) `
    -NoNewWindow -PassThru -RedirectStandardOutput $outLog -RedirectStandardError $errLog
$registry = ''
try {
    for ($i = 0; $i -lt 180; $i++) {
        Start-Sleep -Milliseconds 500
        if ($proc.HasExited) { break }
        # @() 로 감싸지 않으면 한 줄짜리 파일에서 Get-Content 가 문자열을 돌려주고,
        # 문자열에 -match 를 걸면 배열이 아니라 [bool] 이 나온다. 그대로 두면
        # $registry 가 'True' 가 되어 npm 이 캐시로만 해석하고 검증이 통째로 거짓이 된다.
        $line = @(Get-Content $outLog -EA SilentlyContinue) -match '^READY '
        if ($line) { $registry = ($line[0] -replace '^READY ', '').Trim(); break }
    }
    if ($registry -notmatch '^http://127\.0\.0\.1:\d+') {
        Get-Content $errLog -EA SilentlyContinue | Select-Object -Last 10
        throw "로컬 레지스트리 기동 실패 (registry='$registry')"
    }
    # 전용 캐시를 쓴다. 공용 캐시를 쓰면 온라인에서 받아둔 메타데이터로 해석이
    # 성공해 버려서, 정작 폐쇄망에는 없는 패키지를 통과시킨다.
    $npmCache = Join-Path $Work '_npmcache'
    if (Test-Path $npmCache) { Remove-Item $npmCache -Recurse -Force -EA SilentlyContinue }
    New-Item -ItemType Directory -Force -Path $npmCache | Out-Null
    (Get-Content $errLog -EA SilentlyContinue | Select-Object -Last 1)
    Result '로컬 레지스트리 기동' $true $registry

    # ---- 4. 케이스별 해석 (폐쇄망과 동일한 재고 조건) ----
    foreach ($case in $cases) {
        $dir = Join-Path $Work ($case.name -replace '[^\w\.-]', '_')
        if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        ($case.json -replace '"name"\s*:\s*"[^"]*"', '"name": "verify-app"') |
            Set-Content (Join-Path $dir 'package.json') -Encoding UTF8
        Push-Location $dir
        try {
            # 폐쇄망 개발자가 치는 것과 같은 조건: --legacy-peer-deps 없이 순정 해석
            $out = & npm install --package-lock-only --no-audit --no-fund `
                --registry $registry --cache $npmCache 2>&1
            $ok = ($LASTEXITCODE -eq 0)
            $detail = ''
            if ($ok) {
                $lock = Get-Content 'package-lock.json' -Raw | ConvertFrom-Json -AsHashtable
                $cnt = @($lock.packages.Keys | Where-Object { $_ }).Count
                $detail = "의존 $cnt 개 해석"
            } else {
                $detail = (($out | Where-Object { $_ -match 'npm (error|ERR!)' } | Select-Object -First 3) -join ' | ')
                if (-not $detail) { $detail = ($out | Select-Object -Last 1) -join ' ' }
            }
            Result "$($case.name) : lock 해석" $ok $detail

            # 템플릿은 실제 설치까지 해본다 (bin/플랫폼 바이너리 배치 확인)
            if ($ok -and $case.full) {
                $out2 = & npm install --no-audit --no-fund --registry $registry --cache $npmCache 2>&1
                $ok2 = ($LASTEXITCODE -eq 0)
                $d2 = ''
                if ($ok2) {
                    $mods = @(Get-ChildItem 'node_modules' -Directory -EA SilentlyContinue).Count
                    $hasVite = Test-Path 'node_modules\vite\package.json'
                    $hasPlugin = Test-Path 'node_modules\@vitejs\plugin-react\package.json'
                    $ok2 = $hasVite -and $hasPlugin
                    $d2 = "node_modules $mods 개, vite=$hasVite, @vitejs/plugin-react=$hasPlugin"
                } else {
                    $d2 = (($out2 | Where-Object { $_ -match 'npm (error|ERR!)' } | Select-Object -First 3) -join ' | ')
                }
                Result "$($case.name) : 실제 npm install" $ok2 $d2
            }
        } finally { Pop-Location }
    }
} finally {
    if ($proc -and -not $proc.HasExited) { $proc.Kill() }
}

"`n=== 결과: 성공 $pass / 실패 $fail ==="
$results | Where-Object { -not $_.ok } | ForEach-Object { "  실패: $($_.test)  $($_.detail)" }
$results | Export-Csv -NoTypeInformation -Encoding UTF8 "$PSScriptRoot\verify-react-result.csv"
if ($fail -gt 0) { exit 1 }
