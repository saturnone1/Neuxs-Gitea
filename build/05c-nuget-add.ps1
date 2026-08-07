# 05c - NuGet 추가 반입 (델타 수집)
#
# 05b 와 같은 "패키지 하나씩 개별 restore" 방식이되, 이미 폐쇄망에 들어간
# nupkg 는 빼고 새로 필요한 것만 별도 폴더에 모은다.
#
# 05b 를 그냥 -ListFile 만 바꿔 돌리면 안 되는 이유:
#   05b 는 --packages 로 기존 OutDir 을 그대로 쓰기 때문에 신규분이 기존
#   383개 패키지 사이에 섞여 버려서, 폐쇄망에 무엇을 올려야 하는지 알 수 없다.
param(
    [string]$OutDir = 'D:\nexus-build\nuget-extra',
    [string]$ListFile = "$PSScriptRoot\nuget-packages-extra.txt",
    [string]$HaveDir = 'D:\nexus-build\nuget',
    [string]$Tfm = 'net10.0',
    # 낮은 TFM 으로 받을 때는 버전대를 같이 좁혀야 한다. Version="*" 는 최신을
    # 물어오는데, Microsoft.AspNetCore.* / EF Core 10.x 는 net10.0 전용이라
    # net8.0 프로젝트에서 NU1202 로 떨어진다. 예: -Tfm net8.0 -VersionSpec '8.*'
    [string]$VersionSpec = '*',
    [int]$Parallel = 4
)

$work = "D:\nexus-build\nuget-work\extra-$Tfm"
New-Item -ItemType Directory -Force -Path $OutDir, $work | Out-Null
$pkgs = Get-Content $ListFile | ForEach-Object { ($_ -split '#')[0].Trim() } | Where-Object { $_ }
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
    <PackageReference Include="$pkg" Version="$($using:VersionSpec)" />
  </ItemGroup>
</Project>
"@
    Set-Content -Path (Join-Path $dir 'p.csproj') -Value $csproj -Encoding UTF8
    $out = & dotnet restore (Join-Path $dir 'p.csproj') --packages $using:OutDir --ignore-failed-sources 2>&1
    if ($LASTEXITCODE -ne 0) {
        ($using:fail).Add("$pkg :: " + (($out | Where-Object { $_ -match 'error' } | Select-Object -First 1) -join ' '))
    }
}
if ($fail.Count) { "실패 $($fail.Count) 건:"; $fail | Sort-Object | ForEach-Object { "  $_" } }

# ---- 이미 보유한 nupkg 제외 ----
$have = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
if ($HaveDir -and (Test-Path $HaveDir)) {
    foreach ($f in (Get-ChildItem $HaveDir -Recurse -File -Filter '*.nupkg')) { [void]$have.Add($f.Name) }
}
"기존 보유 nupkg: $($have.Count) 개"

$newDir = Join-Path (Split-Path $OutDir -Parent) 'nuget-extra-new'
New-Item -ItemType Directory -Force -Path $newDir | Out-Null
$copied = 0; $skipped = 0
foreach ($f in (Get-ChildItem $OutDir -Recurse -File -Filter '*.nupkg')) {
    if ($have.Contains($f.Name)) { $skipped++; continue }
    $dst = Join-Path $newDir $f.Name
    if (Test-Path $dst) { $skipped++; continue }
    Copy-Item $f.FullName $dst
    $copied++
}
$got = Get-ChildItem $newDir -File -Filter '*.nupkg'
"신규 $copied 개 / 중복 제외 $skipped 개"
"업로드 대상: $($got.Count) 개, $([math]::Round(($got | Measure-Object Length -Sum).Sum/1MB,1)) MB  ->  $newDir"
