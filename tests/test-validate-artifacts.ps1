$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$fixtureRoot = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
try {
    $valid = New-Item -ItemType Directory -Path (Join-Path $fixtureRoot 'valid') -Force
    $broken = New-Item -ItemType Directory -Path (Join-Path $fixtureRoot 'broken')
    $empty = New-Item -ItemType Directory -Path (Join-Path $fixtureRoot 'empty')
    $validator = Join-Path $fixtureRoot 'validate-artifacts.ps1'
    Copy-Item (Join-Path $PSScriptRoot '../build/10-validate-artifacts.ps1') $validator

    $archive = [IO.Compression.ZipFile]::Open((Join-Path $valid.FullName 'fixture.nupkg'), 'Create')
    try {
        $entry = $archive.CreateEntry('fixture.txt')
        $writer = [IO.StreamWriter]::new($entry.Open())
        try { $writer.Write('offline verification fixture') } finally { $writer.Dispose() }
    } finally { $archive.Dispose() }

    Set-Content -LiteralPath (Join-Path $broken.FullName 'truncated.nupkg') -Value 'not a zip archive'
    $shell = (Get-Process -Id $PID).Path
    & $shell -NoProfile -File $validator -Dirs $valid.FullName
    if ($LASTEXITCODE -ne 0) { throw 'A valid package was rejected.' }

    & $shell -NoProfile -File $validator -Dirs $broken.FullName
    $report = Join-Path $fixtureRoot 'corrupt-files.txt'
    if ($LASTEXITCODE -ne 1 -or !(Test-Path -LiteralPath $report) -or
        !(Select-String -LiteralPath $report -Pattern 'truncated.nupkg' -SimpleMatch -Quiet)) {
        throw 'A corrupt package must fail and appear in the report.'
    }

    & $shell -NoProfile -File $validator -Dirs $empty.FullName
    if ($LASTEXITCODE -ne 1) { throw 'An empty package directory must fail.' }
} finally {
    if (Test-Path -LiteralPath $fixtureRoot) {
        Get-ChildItem -LiteralPath $fixtureRoot -File | Remove-Item
        foreach ($folder in @('valid', 'broken', 'empty')) {
            $fixtureDirectory = Join-Path $fixtureRoot $folder
            if (Test-Path -LiteralPath $fixtureDirectory) {
                Get-ChildItem -LiteralPath $fixtureDirectory -File | Remove-Item
                Remove-Item -LiteralPath $fixtureDirectory
            }
        }
        Remove-Item -LiteralPath $fixtureRoot
    }
}

exit 0
