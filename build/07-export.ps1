# 07 - 반입 패키지 생성
param(
    [string]$DataDir = 'C:\Users\taewon\Desktop\넥스원\nexus-data',
    [string]$ComposeFile = 'C:\Users\taewon\Desktop\넥스원\docker-compose.yml',
    [string]$OutRoot = 'D:\nexus-airgap-export',
    [int64]$PartSize = 3500MB,
    [switch]$SkipAirgapize
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\split-tar.ps1"

$payload = Join-Path $OutRoot 'payload'
New-Item -ItemType Directory -Force -Path $payload | Out-Null

# ---------------------------------------------------------------
# 1) 폐쇄망 모드로 전환
# ---------------------------------------------------------------
if (-not $SkipAirgapize) {
    "[1/6] 폐쇄망 모드 전환"
    & "$PSScriptRoot\06-airgapize.ps1"
}

# ---------------------------------------------------------------
# 2) Nexus 정상 종료
#    여기서 급하게 죽이면 H2 DB 가 flush 되지 않아 저장소가 통째로 깨진다.
#    지난 반입본이 깨져 있던 유력 원인 중 하나.
# ---------------------------------------------------------------
"[2/6] Nexus 정상 종료 (최대 3분)"
& docker compose -f $ComposeFile down
$deadline = (Get-Date).AddMinutes(4)
while ((docker ps -a --filter 'name=^nexus$' --format '{{.Names}}') -and (Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 3
}
if (docker ps -a --filter 'name=^nexus$' --format '{{.Names}}') { throw 'nexus 컨테이너가 종료되지 않았습니다.' }
"  종료 확인"

# 로그/임시 파일은 반입할 이유가 없다 (용량만 차지)
foreach ($junk in 'log', 'tmp') {
    $p = Join-Path $DataDir $junk
    if (Test-Path $p) {
        Get-ChildItem $p -Recurse -File -EA SilentlyContinue | Remove-Item -Force -EA SilentlyContinue
    }
}

# ---------------------------------------------------------------
# 3) tar -> 분할 + SHA256 (한 번의 스트림으로)
# ---------------------------------------------------------------
"[3/6] tar 생성 + 분할 (수 분 ~ 수십 분)"
Get-ChildItem $payload -Filter 'nexus-data.tar*' -EA SilentlyContinue | Remove-Item -Force

$r = New-SplitTar -SourceDir $DataDir -OutDir $payload -BaseName 'nexus-data.tar' -PartSize $PartSize
$parts = $r.Parts
"  총 $([math]::Round($r.TotalBytes/1GB,2)) GB / $($parts.Count) 개 분할"

# ---------------------------------------------------------------
# 4) 해시 파일
# ---------------------------------------------------------------
"[4/6] SHA256 기록"
"$($r.Sha256)  nexus-data.tar" | Set-Content (Join-Path $payload 'nexus-data.tar.sha256') -Encoding ASCII
$lines = foreach ($p in $parts) {
    "$((Get-FileHash $p -Algorithm SHA256).Hash.ToLower())  $(Split-Path $p -Leaf)"
}
$lines | Set-Content (Join-Path $payload 'SHA256SUMS.txt') -Encoding ASCII
$lines | ForEach-Object { "  $_" }

# ---------------------------------------------------------------
# 5) 컨테이너 이미지 저장
# ---------------------------------------------------------------
"[5/6] docker save"
& docker save sonatype/nexus3:3.94.1 -o (Join-Path $payload 'nexus.image.tar')
& docker save nginx:1.28-alpine -o (Join-Path $payload 'nginx.image.tar')
Get-ChildItem $payload -Filter '*.image.tar' | ForEach-Object {
    "  $($_.Name)  $([math]::Round($_.Length/1MB,1)) MB"
    "$((Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower())  $($_.Name)" |
        Add-Content (Join-Path $payload 'SHA256SUMS.txt') -Encoding ASCII
}

# ---------------------------------------------------------------
# 6) Nexus 재기동 + 온라인 모드 복귀
# ---------------------------------------------------------------
"[6/6] 로컬 Nexus 재기동 (온라인 모드 복귀)"
& docker compose -f $ComposeFile up -d
$deadline = (Get-Date).AddMinutes(6)
do {
    Start-Sleep -Seconds 10
    try { Invoke-RestMethod 'http://localhost:18081/service/rest/v1/status' -TimeoutSec 5 | Out-Null; $up = $true } catch { $up = $false }
} while (-not $up -and (Get-Date) -lt $deadline)
if ($up) {
    & "$PSScriptRoot\06-airgapize.ps1" -Online | Out-Null
    "  온라인 모드 복귀 완료"
} else {
    "  주의: Nexus 가 아직 안 떴습니다. 뜬 뒤 06-airgapize.ps1 -Online 을 수동 실행하세요."
}

"`n=== 완료 ==="
Get-ChildItem $payload | Select-Object Name, @{n = 'MB'; e = { [math]::Round($_.Length / 1MB, 1) } } | Format-Table -AutoSize
