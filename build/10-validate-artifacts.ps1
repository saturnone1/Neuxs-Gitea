# 10 - 받아둔 파일이 실제로 열리는 아카이브인지 전수 검사
# .whl / .nupkg = zip,  .tgz = gzip
# 다운로드 중 잘린 파일을 여기서 걸러야 폐쇄망에서 "깨진 패키지" 를 안 만난다.
param([string[]]$Dirs = @('D:\nexus-build\wheels', 'D:\nexus-build\npm', 'D:\nexus-build\nuget'))

Add-Type -AssemblyName System.IO.Compression.FileSystem

$files = foreach ($d in $Dirs) {
    if (Test-Path $d) { Get-ChildItem $d -Recurse -File | Where-Object { $_.Extension -in '.whl', '.nupkg', '.tgz', '.gz', '.zip' } }
}
"검사 대상: $($files.Count) 개"
if (!$files.Count) {
    Write-Error '검사할 패키지 아카이브가 없습니다.'
    exit 1
}

$bad = [System.Collections.Concurrent.ConcurrentBag[string]]::new()
$files | ForEach-Object -ThrottleLimit 8 -Parallel {
    $f = $_
    try {
        if ($f.Extension -in '.whl', '.nupkg', '.zip') {
            $z = [IO.Compression.ZipFile]::OpenRead($f.FullName)
            try {
                if ($z.Entries.Count -eq 0) { throw 'zip 엔트리 없음' }
                # 첫 엔트리를 실제로 풀어봐서 압축 스트림 자체를 확인
                $e = $z.Entries[0]
                $s = $e.Open(); $buf = New-Object byte[] 4096
                while ($s.Read($buf, 0, $buf.Length) -gt 0) { }
                $s.Dispose()
            } finally { $z.Dispose() }
        } else {
            $fs = [IO.File]::OpenRead($f.FullName)
            try {
                $gz = New-Object IO.Compression.GZipStream($fs, [IO.Compression.CompressionMode]::Decompress)
                $buf = New-Object byte[] 65536; $total = 0
                while (($n = $gz.Read($buf, 0, $buf.Length)) -gt 0) { $total += $n }
                $gz.Dispose()
                if ($total -eq 0) { throw '빈 gzip' }
            } finally { $fs.Dispose() }
        }
    } catch {
        ($using:bad).Add("$($f.FullName)`t$($_.Exception.Message)")
    }
}

if ($bad.Count -eq 0) {
    "전부 정상 (손상 0)"
    Remove-Item "$PSScriptRoot\corrupt-files.txt" -Force -ErrorAction SilentlyContinue
} else {
    "손상 $($bad.Count) 개:"
    $bad | Sort-Object | ForEach-Object { "  $_" }
    $bad | Sort-Object | Set-Content "$PSScriptRoot\corrupt-files.txt" -Encoding UTF8
    exit 1
}
