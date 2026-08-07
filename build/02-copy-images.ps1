# 02 - 원본 레지스트리 -> Nexus hosted 저장소로 이미지 복사 (crane, linux/amd64)
# crane 은 레지스트리 간 스트리밍 복사라 로컬 docker 디스크를 쓰지 않고
# 매니페스트/다이제스트를 원본 그대로 보존한다.
param(
    [string]$ListFile = "$PSScriptRoot\images.txt",
    [string]$LogFile = "$PSScriptRoot\images-result.csv",
    [string]$Platform = 'linux/amd64'
)

$crane = "$PSScriptRoot\crane.exe"
$map = @{
    'docker.io'          = 'localhost:15001'
    'mcr.microsoft.com'  = 'localhost:15002'
    'ghcr.io'            = 'localhost:15003'
    'quay.io'            = 'localhost:15004'
}

$refs = Get-Content $ListFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }
"총 $($refs.Count) 개 이미지"

$results = @()
$i = 0
foreach ($ref in $refs) {
    $i++
    $registry = $ref.Split('/')[0]
    $target = $map[$registry]
    if (-not $target) { $results += [pscustomobject]@{ ref = $ref; status = 'SKIP-unknown-registry'; seconds = 0 }; continue }
    $path = $ref.Substring($registry.Length + 1)
    $dst = "$target/$path"

    $sw = [Diagnostics.Stopwatch]::StartNew()
    $status = 'OK'
    # Docker Hub rate limit / 일시적 네트워크 오류에 대비해 3 회 재시도
    for ($try = 1; $try -le 3; $try++) {
        $out = & $crane copy --insecure --platform $Platform $ref $dst 2>&1
        if ($LASTEXITCODE -eq 0) { $status = 'OK'; break }
        $status = "FAIL: " + (($out | Select-Object -Last 1) -join ' ')
        if ($try -lt 3) { Start-Sleep -Seconds (10 * $try) }
    }
    $sw.Stop()
    "[{0,3}/{1}] {2,-9} {3,6:N0}s  {4}" -f $i, $refs.Count, $status.Substring(0, [Math]::Min(9, $status.Length)), $sw.Elapsed.TotalSeconds, $ref
    $results += [pscustomobject]@{ ref = $ref; dst = $dst; status = $status; seconds = [math]::Round($sw.Elapsed.TotalSeconds, 1) }
}

$results | Export-Csv -NoTypeInformation -Encoding UTF8 $LogFile
"`n=== 요약 ==="
$results | Group-Object { if ($_.status -eq 'OK') { 'OK' } else { 'FAIL' } } | ForEach-Object { "$($_.Name): $($_.Count)" }
$results | Where-Object { $_.status -ne 'OK' } | ForEach-Object { "  $($_.ref) -> $($_.status)" }
