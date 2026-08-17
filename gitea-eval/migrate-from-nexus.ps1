[CmdletBinding()]
param(
    [ValidateSet('Inventory', 'PyPI', 'npm', 'NuGet', 'Docker', 'All')]
    [string]$Phase = 'All',
    [int]$Limit = 0,
    [string]$NexusUrl = 'http://localhost:18081',
    [string]$GiteaUrl = 'http://localhost:14500',
    [string]$Owner = 'mits3',
    [Parameter(Mandatory)]
    [string]$Password
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$workRoot = Join-Path $PSScriptRoot 'migration-work'
New-Item -ItemType Directory -Force -Path $workRoot | Out-Null
$resolvedWork = (Resolve-Path -LiteralPath $workRoot).Path
$resolvedScript = (Resolve-Path -LiteralPath $PSScriptRoot).Path
if (-not $resolvedWork.StartsWith($resolvedScript, [StringComparison]::OrdinalIgnoreCase)) {
    throw "Migration work directory escaped the project: $resolvedWork"
}
$previousErrors = Join-Path $workRoot 'errors.csv'
if (Test-Path -LiteralPath $previousErrors) { Remove-Item -LiteralPath $previousErrors -Force }

$basic = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${Owner}:$Password"))
$giteaHeaders = @{ Authorization = "Basic $basic" }
$errors = [Collections.Generic.List[object]]::new()
$token = $null
$tokenName = $null
$npmConfig = Join-Path $workRoot '.npmrc'
$nugetConfig = Join-Path $workRoot 'NuGet.Config'
$dockerConfig = Join-Path $workRoot 'docker-config'

function Get-NexusComponents {
    param([Parameter(Mandatory)][string]$Repository)

    $result = [Collections.Generic.List[object]]::new()
    $continuationToken = $null
    do {
        $uri = "$NexusUrl/service/rest/v1/components?repository=$Repository"
        if ($continuationToken) {
            $uri += "&continuationToken=$([uri]::EscapeDataString($continuationToken))"
        }
        $page = Invoke-RestMethod -Uri $uri -TimeoutSec 60
        foreach ($item in @($page.items)) { $result.Add($item) }
        $continuationToken = $page.continuationToken
    } while ($continuationToken)
    return @($result)
}

function Select-Limit {
    param([object[]]$Items)
    if ($Limit -gt 0) { return @($Items | Select-Object -First $Limit) }
    return @($Items)
}

function Save-Asset {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$Destination
    )

    $part = "$Destination.part"
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $part -TimeoutSec 600
            Move-Item -LiteralPath $part -Destination $Destination -Force
            return
        } catch {
            if ($attempt -eq 3) { throw }
            Start-Sleep -Seconds (2 * $attempt)
        }
    }
}

function Test-GiteaVersion {
    param(
        [Parameter(Mandatory)][string]$Type,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Version
    )

    $encodedName = [uri]::EscapeDataString($Name)
    $encodedVersion = [uri]::EscapeDataString($Version)
    $uri = "$GiteaUrl/api/v1/packages/$Owner/$Type/$encodedName/$encodedVersion"
    try {
        Invoke-WebRequest -UseBasicParsing -Headers $giteaHeaders -Uri $uri -TimeoutSec 15 | Out-Null
        return $true
    } catch {
        if ($_.Exception.Response.StatusCode.value__ -eq 404) { return $false }
        throw
    }
}

function Get-GiteaFileNames {
    param(
        [Parameter(Mandatory)][string]$Type,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Version
    )

    $encodedName = [uri]::EscapeDataString($Name)
    $encodedVersion = [uri]::EscapeDataString($Version)
    $uri = "$GiteaUrl/api/v1/packages/$Owner/$Type/$encodedName/$encodedVersion/files"
    try {
        $files = Invoke-RestMethod -Headers $giteaHeaders -Uri $uri -TimeoutSec 15
        return @($files | ForEach-Object { $_.name })
    } catch {
        if ($_.Exception.Response.StatusCode.value__ -eq 404) { return @() }
        throw
    }
}

function Add-MigrationError {
    param([string]$Format, [string]$Item, [Management.Automation.ErrorRecord]$Record)
    $errors.Add([pscustomobject]@{
        format  = $Format
        item    = $Item
        message = $Record.Exception.Message
    })
    Write-Warning "[$Format] $Item failed: $($Record.Exception.Message)"
}

function Ensure-Token {
    if ($script:token) { return }
    $script:tokenName = 'nexus-migration-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    $raw = & docker exec --user git gitea-eval gitea admin user generate-access-token `
        --username $Owner --token-name $script:tokenName --scopes write:package --raw
    if ($LASTEXITCODE -ne 0) { throw 'Failed to create the temporary Gitea migration token.' }
    $script:token = ($raw | Out-String).Trim()
    if (-not $script:token) { throw 'Gitea returned an empty migration token.' }
}

function Write-Inventory {
    $repositories = @(
        @{ name = 'docker-hosted'; format = 'docker' },
        @{ name = 'mcr-hosted'; format = 'docker' },
        @{ name = 'ghcr-hosted'; format = 'docker' },
        @{ name = 'quay-hosted'; format = 'docker' },
        @{ name = 'pypi-hosted'; format = 'pypi' },
        @{ name = 'npm-hosted'; format = 'npm' },
        @{ name = 'nuget-hosted'; format = 'nuget' },
        @{ name = 'maven-releases'; format = 'maven' },
        @{ name = 'maven-snapshots'; format = 'maven' }
    )
    $rows = foreach ($repo in $repositories) {
        foreach ($component in @(Get-NexusComponents $repo.name)) {
            [pscustomobject]@{
                repository = $repo.name
                format     = $repo.format
                name       = $component.name
                version    = $component.version
                assets     = @($component.assets).Count
            }
        }
    }
    $path = Join-Path $workRoot 'inventory.csv'
    $rows | Export-Csv -NoTypeInformation -Encoding utf8BOM -Path $path
    $rows | Group-Object repository | Sort-Object Name | ForEach-Object {
        Write-Host ("[Inventory] {0,-18} {1,5} components" -f $_.Name, $_.Count)
    }
    Write-Host "[Inventory] saved to $path"
}

function Invoke-PyPIMigration {
    $components = Select-Limit @(Get-NexusComponents 'pypi-hosted')
    $venv = Join-Path $workRoot '.venv'
    $venvPython = Join-Path $venv 'Scripts/python.exe'
    if (-not (Test-Path -LiteralPath $venvPython)) {
        & python -m venv $venv
        if ($LASTEXITCODE -ne 0) { throw 'Failed to create the migration Python environment.' }
        & $venvPython -m pip install --disable-pip-version-check --quiet --upgrade twine
        if ($LASTEXITCODE -ne 0) { throw 'Failed to install Twine.' }
    }

    $env:TWINE_USERNAME = $Owner
    $env:TWINE_PASSWORD = $Password
    $env:TWINE_NON_INTERACTIVE = '1'
    $env:PYTHONUTF8 = '1'
    try {
        for ($i = 0; $i -lt $components.Count; $i++) {
            $component = $components[$i]
            $label = "$($component.name)@$($component.version)"
            try {
                $assets = @($component.assets | Where-Object { $_.path -notmatch '\.metadata$' })
                $existingFiles = @(Get-GiteaFileNames -Type 'pypi' -Name $component.name -Version $component.version)
                $files = [Collections.Generic.List[string]]::new()
                $componentDir = Join-Path $workRoot ("pypi/{0:D5}" -f ($i + 1))
                New-Item -ItemType Directory -Force -Path $componentDir | Out-Null
                foreach ($asset in $assets) {
                    $fileName = [IO.Path]::GetFileName($asset.path)
                    if ($existingFiles -contains $fileName) { continue }
                    $file = Join-Path $componentDir $fileName
                    Save-Asset -Uri $asset.downloadUrl -Destination $file
                    $files.Add($file)
                }
                if ($files.Count -eq 0) {
                    Write-Host "[PyPI $($i + 1)/$($components.Count)] SKIP $label"
                    continue
                }
                Write-Host "[PyPI $($i + 1)/$($components.Count)] $label ($($files.Count) files)"
                & $venvPython -m twine upload --disable-progress-bar --repository-url "$GiteaUrl/api/packages/$Owner/pypi" @files
                if ($LASTEXITCODE -ne 0) { throw "Twine exited with code $LASTEXITCODE" }
                foreach ($file in $files) { Remove-Item -LiteralPath $file -Force }
            } catch { Add-MigrationError 'PyPI' $label $_ }
        }
    } finally {
        Remove-Item Env:TWINE_USERNAME -ErrorAction SilentlyContinue
        Remove-Item Env:TWINE_PASSWORD -ErrorAction SilentlyContinue
        Remove-Item Env:TWINE_NON_INTERACTIVE -ErrorAction SilentlyContinue
        Remove-Item Env:PYTHONUTF8 -ErrorAction SilentlyContinue
    }
}

function Invoke-NpmMigration {
    Ensure-Token
    $components = Select-Limit @(Get-NexusComponents 'npm-hosted')
    $registry = "$GiteaUrl/api/packages/$Owner/npm/"
    $authority = ([uri]$GiteaUrl).Authority
    @(
        "registry=$registry"
        "//$authority/api/packages/$Owner/npm/:_authToken=$token"
    ) | Set-Content -LiteralPath $npmConfig -Encoding utf8NoBOM

    for ($i = 0; $i -lt $components.Count; $i++) {
        $component = $components[$i]
        $packageName = if ($component.group) { "@$($component.group)/$($component.name)" } else { $component.name }
        $label = "$packageName@$($component.version)"
        try {
            if (Test-GiteaVersion -Type 'npm' -Name $packageName -Version $component.version) {
                Write-Host "[npm $($i + 1)/$($components.Count)] SKIP $label"
                continue
            }
            $asset = @($component.assets)[0]
            $file = Join-Path $workRoot ("npm/{0:D5}.tgz" -f ($i + 1))
            New-Item -ItemType Directory -Force -Path (Split-Path $file) | Out-Null
            Save-Asset -Uri $asset.downloadUrl -Destination $file
            Write-Host "[npm $($i + 1)/$($components.Count)] $label"
            & npm publish $file --registry $registry --userconfig $npmConfig --ignore-scripts --provenance=false --access public --tag nexus-migration --loglevel error
            if ($LASTEXITCODE -ne 0) { throw "npm exited with code $LASTEXITCODE" }
            Remove-Item -LiteralPath $file -Force
        } catch { Add-MigrationError 'npm' $label $_ }
    }
}

function Invoke-NuGetMigration {
    Ensure-Token
    $components = Select-Limit @(Get-NexusComponents 'nuget-hosted')
    $source = "$GiteaUrl/api/packages/$Owner/nuget/index.json"
    @"
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <packageSources>
    <clear />
    <add key="gitea-migration" value="$source" allowInsecureConnections="true" />
  </packageSources>
</configuration>
"@ | Set-Content -LiteralPath $nugetConfig -Encoding utf8NoBOM
    for ($i = 0; $i -lt $components.Count; $i++) {
        $component = $components[$i]
        $label = "$($component.name)@$($component.version)"
        try {
            if (Test-GiteaVersion -Type 'nuget' -Name $component.name -Version $component.version) {
                Write-Host "[NuGet $($i + 1)/$($components.Count)] SKIP $label"
                continue
            }
            $asset = @($component.assets)[0]
            $file = Join-Path $workRoot ("nuget/{0:D5}.nupkg" -f ($i + 1))
            New-Item -ItemType Directory -Force -Path (Split-Path $file) | Out-Null
            Save-Asset -Uri $asset.downloadUrl -Destination $file
            Write-Host "[NuGet $($i + 1)/$($components.Count)] $label"
            & dotnet nuget push $file --source gitea-migration --configfile $nugetConfig --api-key $token --skip-duplicate --no-symbols
            if ($LASTEXITCODE -ne 0) { throw "dotnet nuget exited with code $LASTEXITCODE" }
            Remove-Item -LiteralPath $file -Force
        } catch { Add-MigrationError 'NuGet' $label $_ }
    }
}

function Invoke-DockerMigration {
    Ensure-Token
    $targetRegistry = ([uri]$GiteaUrl).Authority
    New-Item -ItemType Directory -Force -Path $dockerConfig | Out-Null
    $token | & docker --config $dockerConfig login $targetRegistry --username $Owner --password-stdin
    if ($LASTEXITCODE -ne 0) { throw 'Docker login to Gitea failed.' }

    $repositoryMap = @(
        @{ repository = 'docker-hosted'; port = 15001; prefix = 'docker.io' },
        @{ repository = 'mcr-hosted'; port = 15002; prefix = 'mcr.microsoft.com' },
        @{ repository = 'ghcr-hosted'; port = 15003; prefix = 'ghcr.io' },
        @{ repository = 'quay-hosted'; port = 15004; prefix = 'quay.io' }
    )
    $items = [Collections.Generic.List[object]]::new()
    foreach ($mapping in $repositoryMap) {
        foreach ($component in @(Get-NexusComponents $mapping.repository)) {
            $items.Add([pscustomobject]@{ mapping = $mapping; component = $component })
        }
    }
    $selected = Select-Limit @($items)
    for ($i = 0; $i -lt $selected.Count; $i++) {
        $item = $selected[$i]
        $component = $item.component
        $source = "localhost:$($item.mapping.port)/$($component.name):$($component.version)"
        $target = "$targetRegistry/$Owner/$($item.mapping.prefix)/$($component.name):$($component.version)"
        try {
            Write-Host "[Docker $($i + 1)/$($selected.Count)] $source -> $target"
            & docker pull $source
            if ($LASTEXITCODE -ne 0) { throw "docker pull exited with code $LASTEXITCODE" }
            & docker tag $source $target
            if ($LASTEXITCODE -ne 0) { throw "docker tag exited with code $LASTEXITCODE" }
            & docker --config $dockerConfig push $target
            if ($LASTEXITCODE -ne 0) { throw "docker push exited with code $LASTEXITCODE" }
            # Remove migration-only tags after a successful push so Docker's data disk does not grow unnecessarily.
            & docker image rm $source $target 2>$null | Out-Null
        } catch { Add-MigrationError 'Docker' "$($component.name)@$($component.version)" $_ }
    }
}

try {
    $version = (Invoke-RestMethod -Uri "$GiteaUrl/api/v1/version" -TimeoutSec 10).version
    $me = Invoke-RestMethod -Headers $giteaHeaders -Uri "$GiteaUrl/api/v1/user" -TimeoutSec 10
    Write-Host "[Preflight] Gitea $version, owner=$($me.login), admin=$($me.is_admin)"

    if ($Phase -in @('Inventory', 'All')) { Write-Inventory }
    if ($Phase -in @('PyPI', 'All')) { Invoke-PyPIMigration }
    if ($Phase -in @('npm', 'All')) { Invoke-NpmMigration }
    if ($Phase -in @('NuGet', 'All')) { Invoke-NuGetMigration }
    if ($Phase -in @('Docker', 'All')) { Invoke-DockerMigration }
} finally {
    if (Test-Path -LiteralPath $npmConfig) {
        Clear-Content -LiteralPath $npmConfig
        Remove-Item -LiteralPath $npmConfig -Force
    }
    if (Test-Path -LiteralPath $nugetConfig) {
        Clear-Content -LiteralPath $nugetConfig
        Remove-Item -LiteralPath $nugetConfig -Force
    }
    if (Test-Path -LiteralPath (Join-Path $dockerConfig 'config.json')) {
        & docker --config $dockerConfig logout (([uri]$GiteaUrl).Authority) | Out-Null
    }
    if ($tokenName) {
        try {
            Invoke-WebRequest -UseBasicParsing -Method Delete -Headers $giteaHeaders `
                -Uri "$GiteaUrl/api/v1/users/$Owner/tokens/$tokenName" -TimeoutSec 15 | Out-Null
            Write-Host "[Cleanup] revoked temporary token $tokenName"
        } catch {
            Write-Warning "Could not revoke temporary token ${tokenName}: $($_.Exception.Message)"
        }
    }
}

if ($errors.Count -gt 0) {
    $errorPath = Join-Path $workRoot 'errors.csv'
    $errors | Export-Csv -NoTypeInformation -Encoding utf8BOM -Path $errorPath
    throw "Migration completed with $($errors.Count) errors. See $errorPath"
}

Write-Host "[Done] phase=$Phase limit=$Limit completed without errors."
