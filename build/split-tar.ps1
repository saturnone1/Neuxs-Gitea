# tar 출력을 파일로 떨구지 않고 곧바로 분할 파일로 쓰면서 SHA256 을 누적한다.
# (합본을 만들면 디스크가 2배 필요하다)
function New-SplitTar {
    param(
        [Parameter(Mandatory)][string]$SourceDir,   # 이 폴더 자체가 tar 안에 담긴다
        [Parameter(Mandatory)][string]$OutDir,
        [string]$BaseName = 'nexus-data.tar',
        [int64]$PartSize = 3500MB,
        [switch]$Quiet
    )

    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    Get-ChildItem $OutDir -Filter "$BaseName.part*" -ErrorAction SilentlyContinue | Remove-Item -Force

    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = "$env:SystemRoot\system32\tar.exe"
    # 경로에 한글이 섞이면 -C 인자가 콘솔 코드페이지 때문에 깨질 수 있어
    # 작업 디렉터리를 지정하고 상대 경로만 넘긴다.
    $psi.WorkingDirectory = Split-Path $SourceDir -Parent
    $psi.Arguments = "-cf - `"$(Split-Path $SourceDir -Leaf)`""
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $proc = [Diagnostics.Process]::Start($psi)

    # stderr 를 읽지 않고 두면 파이프 버퍼가 차서 tar 가 멈출 수 있다.
    $errTask = $proc.StandardError.ReadToEndAsync()

    $hash = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
    $buf = New-Object byte[] (4MB)
    $partIndex = 0; $partBytes = 0L; $total = 0L
    $parts = @()
    $stream = $proc.StandardOutput.BaseStream

    $partPath = Join-Path $OutDir ('{0}.part{1:d3}' -f $BaseName, $partIndex)
    $out = [IO.File]::Create($partPath)
    $parts += $partPath
    $sw = [Diagnostics.Stopwatch]::StartNew()

    try {
        while (($read = $stream.Read($buf, 0, $buf.Length)) -gt 0) {
            $offset = 0
            while ($offset -lt $read) {
                $room = $PartSize - $partBytes
                $chunk = [Math]::Min($room, $read - $offset)
                $out.Write($buf, $offset, $chunk)
                $offset += $chunk
                $partBytes += $chunk
                if ($partBytes -ge $PartSize) {
                    $out.Dispose()
                    $partIndex++; $partBytes = 0
                    $partPath = Join-Path $OutDir ('{0}.part{1:d3}' -f $BaseName, $partIndex)
                    $out = [IO.File]::Create($partPath)
                    $parts += $partPath
                }
            }
            $hash.AppendData($buf, 0, $read)
            $total += $read
            if (-not $Quiet -and $sw.Elapsed.TotalSeconds -gt 30) {
                "  ... $([math]::Round($total/1GB,2)) GB"
                $sw.Restart()
            }
        }
    } finally {
        $out.Dispose()
    }

    $proc.WaitForExit()
    $tarErr = $errTask.GetAwaiter().GetResult()
    if ($proc.ExitCode -ne 0) { throw "tar 실패 (exit $($proc.ExitCode)): $tarErr" }

    [pscustomobject]@{
        Parts      = $parts
        TotalBytes = $total
        Sha256     = ([BitConverter]::ToString($hash.GetHashAndReset()) -replace '-', '').ToLower()
        TarStderr  = $tarErr
    }
}
