<#
  폐쇄망 서버 복원 (Windows + Docker Desktop)

      관리자 PowerShell 에서 패키지 루트로 이동 후:
      .\scripts\restore.ps1

  분할 파일을 합본으로 만들지 않고 tar 의 표준입력으로 그대로 흘려보낸다.
  (합본을 만들면 디스크가 3배로 필요하다: 분할본 + 합본 + 압축해제)
#>
[CmdletBinding()]
param([int]$NexusUiPort = 18081)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$payload = Join-Path $root 'payload'
$server = Join-Path $root 'server'

"=== Nexus 폐쇄망 복원 ==="
"패키지 위치: $root"
""

# ---------------------------------------------------------------
# 0) 사전 점검
# ---------------------------------------------------------------
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { throw 'docker 를 찾을 수 없습니다.' }
& docker compose version *>$null
if ($LASTEXITCODE -ne 0) { throw 'docker compose (v2) 가 필요합니다.' }

$parts = Get-ChildItem $payload -Filter 'nexus-data.tar.part*' | Sort-Object Name
if (-not $parts) { throw "$payload 에 nexus-data.tar.part* 가 없습니다." }
$totalBytes = ($parts | Measure-Object Length -Sum).Sum
$needGB = [math]::Ceiling($totalBytes / 1GB) + 5
$driveLetter = (Split-Path $server -Qualifier).TrimEnd(':')
$freeGB = [math]::Round((Get-PSDrive $driveLetter).Free / 1GB, 1)
"분할본 $($parts.Count) 개 / 합계 $([math]::Round($totalBytes/1GB,2))GB"
"필요 여유공간 약 ${needGB}GB / 현재 ${freeGB}GB"
if ($freeGB -lt $needGB) { throw '디스크 공간이 부족합니다.' }

# ---------------------------------------------------------------
# 1) 분할 파일 및 Docker 이미지 개별 무결성 검증
# ---------------------------------------------------------------
"[1/6] payload 파일 SHA256 검증"
$sums = @{}
Get-Content (Join-Path $payload 'SHA256SUMS.txt') | ForEach-Object {
    if ($_ -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') { $sums[$Matches[2].Trim()] = $Matches[1].ToLower() }
}
$verifyFiles = @($parts) + @(Get-ChildItem $payload -Filter '*.image.tar' -File)
foreach ($p in $verifyFiles) {
    $expected = $sums[$p.Name]
    if (-not $expected) { throw "SHA256SUMS.txt 에 $($p.Name) 항목이 없습니다." }
    $actual = (Get-FileHash $p.FullName -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $expected) { throw "$($p.Name) 손상됨. 매체에서 다시 복사하세요." }
    "  OK  $($p.Name)"
}

# ---------------------------------------------------------------
# 2+3) 전체 스트림 SHA256 검증 + 압축 해제 (한 번의 스트림으로)
# ---------------------------------------------------------------
"[2/6] 기존 nexus-data 정리"
$dataDir = Join-Path $server 'nexus-data'
if (Test-Path $dataDir) {
    $ts = Get-Date -Format 'yyyyMMdd-HHmmss'
    "  기존 nexus-data 를 nexus-data.old-$ts 로 옮깁니다."
    Rename-Item $dataDir "nexus-data.old-$ts"
}

"[3/6] 전체 스트림 검증 + 압축 해제 (수 분 소요)"
$expectedFull = ((Get-Content (Join-Path $payload 'nexus-data.tar.sha256') -Raw) -split '\s+')[0].ToLower()

$psi = [Diagnostics.ProcessStartInfo]::new()
$psi.FileName = "$env:SystemRoot\system32\tar.exe"
$psi.Arguments = '-xf -'
$psi.WorkingDirectory = $server
$psi.RedirectStandardInput = $true
$psi.RedirectStandardError = $true
$psi.UseShellExecute = $false
$tar = [Diagnostics.Process]::Start($psi)

$hash = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
$buf = New-Object byte[] (4MB)
$done = 0L
$sw = [Diagnostics.Stopwatch]::StartNew()
try {
    foreach ($p in $parts) {
        $in = [IO.File]::OpenRead($p.FullName)
        try {
            while (($read = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $tar.StandardInput.BaseStream.Write($buf, 0, $read)
                $hash.AppendData($buf, 0, $read)
                $done += $read
                if ($sw.Elapsed.TotalSeconds -gt 20) {
                    "  ... $([math]::Round($done/1GB,2)) / $([math]::Round($totalBytes/1GB,2)) GB"
                    $sw.Restart()
                }
            }
        } finally { $in.Dispose() }
    }
} finally {
    $tar.StandardInput.BaseStream.Flush()
    $tar.StandardInput.Close()
}
$tar.WaitForExit()
$tarErr = $tar.StandardError.ReadToEnd()

$actualFull = ([BitConverter]::ToString($hash.GetHashAndReset()) -replace '-', '').ToLower()
if ($expectedFull -ne $actualFull) {
    throw "전체 스트림 해시 불일치.`n  기대: $expectedFull`n  실제: $actualFull`n  매체 전송 중 손상되었습니다."
}
if ($tar.ExitCode -ne 0) { throw "압축 해제 실패 (exit $($tar.ExitCode)): $tarErr" }
"  OK - 해시 일치, 압축 해제 완료"

# ---------------------------------------------------------------
# 4) 이미지 로드
# ---------------------------------------------------------------
"[4/6] Docker 이미지 로드"
Get-ChildItem $payload -Filter '*.image.tar' | ForEach-Object {
    "  $($_.Name)"
    & docker load -i $_.FullName | Select-Object -Last 1
}

# ---------------------------------------------------------------
# 5) 기동
# ---------------------------------------------------------------
"[5/6] 기동"
$envFile = Join-Path $server '.env'
if (-not (Test-Path $envFile)) { Copy-Item (Join-Path $server '.env.example') $envFile }
Push-Location $server
try { & docker compose up -d } finally { Pop-Location }

# ---------------------------------------------------------------
# 6) 기동 확인
# ---------------------------------------------------------------
"[6/6] Nexus 기동 대기 (최대 5분)"
$up = $false
for ($i = 0; $i -lt 60; $i++) {
    Start-Sleep -Seconds 5
    try {
        Invoke-RestMethod "http://localhost:$NexusUiPort/service/rest/v1/status" -TimeoutSec 5 | Out-Null
        $up = $true; break
    } catch { }
}
if ($up) { "  기동 완료" } else { "  아직 응답이 없습니다. docker compose logs -f nexus 로 확인하세요." }

""
"=== 다음 단계 ==="
"  1) .\scripts\healthcheck.ps1"
"  2) 클라이언트 PC: client\windows\setup-client.ps1 -NexusIp <이 서버 IP>"
