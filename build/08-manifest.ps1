# 08 - 반입물 목록 생성 (docs/반입물목록.md)
param([string]$OutRoot = 'D:\nexus-airgap-export')

. "$PSScriptRoot\nx.ps1"

function Get-Components([string]$repo) {
    $items = @(); $tok = $null; $p = 0
    do {
        $u = "/service/rest/v1/components?repository=$repo" + $(if ($tok) { "&continuationToken=$tok" } else { '' })
        try { $res = Nx $u } catch { break }
        $items += $res.items; $tok = $res.continuationToken; $p++
    } while ($tok -and $p -lt 400)
    $items
}

# Nexus 는 스코프를 group 필드에 '@' 없이 담는다 (@types/node -> group=types, name=node).
# name 만 쓰면 @types/node 가 'node' 로, @babel/core 가 'core' 로 찍혀서
# "목록에 없으면 못 받습니다" 안내가 거짓말이 된다. 여기서 다시 붙인다.
# (npm 외 포맷의 group 은 스코프가 아니므로 npm 일 때만 적용한다.)
function Get-FullName($item, [string]$format) {
    if ($format -eq 'npm' -and $item.group) { "@$($item.group)/$($item.name)" } else { $item.name }
}

$repos = Nx '/service/rest/v1/repositories'
$sb = [Text.StringBuilder]::new()
function W($s) { [void]$sb.AppendLine($s) }

W "# 반입물 목록"
W ""
W "생성 시각: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
W ""
W "> 이 목록에 **없는** 패키지는 폐쇄망에서 받을 수 없습니다."
W "> 필요한 게 빠졌다면 온라인 PC 에서 추가 반입하세요 (운영가이드 6장)."
W ""

# ---- 요약 ----
W "## 요약"
W ""
W "| 저장소 | 형식 | 종류 | 컴포넌트 수 |"
W "|---|---|---|---:|"
$counts = @{}
foreach ($r in $repos | Where-Object { $_.type -ne 'group' } | Sort-Object format, name) {
    $c = (Get-Components $r.name)
    $counts[$r.name] = $c
    W "| $($r.name) | $($r.format) | $($r.type) | $($c.Count) |"
}
W ""

# ---- Docker ----
W "## Docker 이미지"
W ""
foreach ($r in 'docker-hosted', 'mcr-hosted', 'ghcr-hosted', 'quay-hosted') {
    $c = $counts[$r]
    if (-not $c -or $c.Count -eq 0) { continue }
    $prefix = switch ($r) {
        'docker-hosted' { '(원본 이름 그대로: `docker pull <name>:<tag>`)' }
        'mcr-hosted' { '(`docker pull mcr.microsoft.com/<name>:<tag>`)' }
        'ghcr-hosted' { '(`docker pull ghcr.io/<name>:<tag>`)' }
        'quay-hosted' { '(`docker pull quay.io/<name>:<tag>`)' }
    }
    W "### $r $prefix"
    W ""
    W '```'
    $c | Sort-Object name, version | ForEach-Object { W "$($_.name):$($_.version)" }
    W '```'
    W ""
}

# ---- 나머지 포맷: 이름별로 버전 묶어서 ----
foreach ($def in @(
        @{ repo = 'pypi-hosted'; format = 'pypi'; title = 'Python (pip)'; cmd = 'pip install <name>' },
        @{ repo = 'npm-hosted'; format = 'npm'; title = 'Node (npm)'; cmd = 'npm install <name>' },
        @{ repo = 'nuget-hosted'; format = 'nuget'; title = '.NET (NuGet)'; cmd = 'dotnet add package <name>' }
    )) {
    $c = $counts[$def.repo]
    if (-not $c -or $c.Count -eq 0) { continue }
    $grouped = $c |
        Select-Object *, @{n = 'fullName'; e = { Get-FullName $_ $def.format } } |
        Group-Object fullName | Sort-Object Name
    W "## $($def.title) — $($grouped.Count) 개 패키지 / $($c.Count) 개 버전"
    W ""
    W "사용: ``$($def.cmd)``"
    W ""
    W "| 패키지 | 버전 |"
    W "|---|---|"
    foreach ($g in $grouped) {
        $vers = ($g.Group.version | Sort-Object -Unique) -join ', '
        if ($vers.Length -gt 160) { $vers = $vers.Substring(0, 157) + '...' }
        W "| $($g.Name) | $vers |"
    }
    W ""
}

$dest = Join-Path $OutRoot 'docs\반입물목록.md'
New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
Set-Content -Path $dest -Value $sb.ToString() -Encoding UTF8
"생성: $dest  ($([math]::Round((Get-Item $dest).Length/1KB,1)) KB)"
