# Nexus REST helper. Credentials read from nxcred.txt (user:pass on line 1).
$ErrorActionPreference = 'Stop'
# 기본은 로컬 Nexus. 다른 서버를 보려면 NEXUS_URL 환경변수를 지정한다.
#   $env:NEXUS_URL = 'http://10.10.10.50:18081'
$script:NxBase = if ($env:NEXUS_URL) { $env:NEXUS_URL.TrimEnd('/') } else { 'http://localhost:18081' }
$credFile = Join-Path $PSScriptRoot 'nxcred.txt'
$pair = (Get-Content $credFile -Raw).Trim()
$script:NxAuth = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($pair))

function Nx {
    param(
        [string]$Path,
        [string]$Method = 'GET',
        $Body = $null,
        [string]$ContentType = 'application/json'
    )
    $uri = if ($Path -match '^https?://') { $Path } else { "$script:NxBase$Path" }
    $p = @{
        Uri     = $uri
        Method  = $Method
        Headers = @{ Authorization = $script:NxAuth }
    }
    if ($null -ne $Body) {
        $p.Body = if ($Body -is [string]) { $Body } else { ($Body | ConvertTo-Json -Depth 20) }
        $p.ContentType = $ContentType
    }
    Invoke-RestMethod @p
}

function NxRaw {
    param([string]$Path, [string]$Method = 'GET', $Body = $null)
    $uri = if ($Path -match '^https?://') { $Path } else { "$script:NxBase$Path" }
    $p = @{
        Uri     = $uri
        Method  = $Method
        Headers = @{ Authorization = $script:NxAuth }
        SkipHttpErrorCheck = $true
    }
    if ($null -ne $Body) {
        $p.Body = if ($Body -is [string]) { $Body } else { ($Body | ConvertTo-Json -Depth 20) }
        $p.ContentType = 'application/json'
    }
    Invoke-WebRequest @p
}
