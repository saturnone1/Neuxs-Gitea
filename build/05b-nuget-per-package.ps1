# 05b - NuGet 개별 restore
# 한 프로젝트에 전부 몰아넣으면 패키지 간 전이 의존성 버전 충돌(NU1107)로
# 복원 전체가 실패한다. 패키지 하나씩 별도 프로젝트로 복원해 서로 격리한다.
param(
    [string]$OutDir = 'D:\nexus-build\nuget',
    [string]$ListFile = "$PSScriptRoot\nuget-packages.txt",
    [string]$Tfm = 'net8.0',
    [int]$Parallel = 4
)

$work = "D:\nexus-build\nuget-work\per-$Tfm"
New-Item -ItemType Directory -Force -Path $OutDir, $work | Out-Null
$pkgs = Get-Content $ListFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }
"개별 restore: $($pkgs.Count) 개 ($Tfm)"

$fail = [System.Collections.Concurrent.ConcurrentBag[string]]::new()

$pkgs | ForEach-Object -ThrottleLimit $Parallel -Parallel {
    $pkg = $_
    $dir = Join-Path $using:work ($pkg -replace '[^\w\.-]', '_')
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $csproj = @"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>$($using:Tfm)</TargetFramework>
    <NoWarn>NU1604;NU1608;NU1701;NU1702;NU1900;NU1902;NU1903;NU1510</NoWarn>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="$pkg" Version="*" />
  </ItemGroup>
</Project>
"@
    Set-Content -Path (Join-Path $dir 'p.csproj') -Value $csproj -Encoding UTF8
    $out = & dotnet restore (Join-Path $dir 'p.csproj') --packages $using:OutDir --ignore-failed-sources 2>&1
    if ($LASTEXITCODE -ne 0) {
        ($using:fail).Add("$pkg :: " + (($out | Where-Object { $_ -match 'error' } | Select-Object -First 1) -join ' '))
    }
}

$nupkgs = Get-ChildItem $OutDir -Recurse -File -Filter '*.nupkg'
"수집 누적: $($nupkgs.Count) 개, $([math]::Round(($nupkgs | Measure-Object Length -Sum).Sum/1MB,1)) MB"
if ($fail.Count) {
    "실패 $($fail.Count) 건:"
    $fail | Sort-Object | ForEach-Object { "  $_" }
}
