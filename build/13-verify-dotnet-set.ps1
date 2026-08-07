# 13 - .NET 시나리오 완결성 검사 (반출 전, Nexus 없이)
#
# npm 쪽 12번과 같은 문제를 .NET 에서도 잡는다.
# `dotnet new webapi` 가 만들어 주는 csproj 는 Microsoft.AspNetCore.OpenApi 를
# 참조하는데, 그게 저장소에 없으면 폐쇄망 개발자는 프로젝트를 만들자마자
# NU1101 로 막힌다. 패키지 목록만 봐서는 절대 안 보이는 종류의 구멍이다.
#
# 검사 방법: 보유 nupkg 폴더만 원본으로 삼는 로컬 피드를 만들고
# (NuGet 은 폴더를 그대로 소스로 쓸 수 있다) 거기에 대고 실제로
# dotnet new -> dotnet restore 를 돌린다. 인터넷도 Nexus 도 쓰지 않는다.
param(
    [string[]]$FeedDirs = @('D:\nexus-build\nuget', 'D:\nexus-build\nuget-extra-new'),
    [string]$Tfm = 'net10.0',
    [string]$Work = 'D:\nexus-build\dotnet-verify',
    # 검사할 템플릿. 폐쇄망에서 실제로 쓸 만한 것들.
    [string[]]$Templates = @('console', 'classlib', 'web', 'webapi', 'webapp', 'mvc',
        'worker', 'grpc', 'blazor', 'blazorwasm', 'razorclasslib', 'xunit', 'nunit', 'mstest'),
    # 템플릿 외에 "실무에서 바로 얹는 조합" 도 같이 본다
    [switch]$SkipCombos
)

$ErrorActionPreference = 'Stop'
$env:DOTNET_CLI_TELEMETRY_OPTOUT = 1
$env:DOTNET_NOLOGO = 1
$pass = 0; $fail = 0; $results = @()
function Result($name, $ok, $detail = '') {
    if ($ok) { $script:pass++; $tag = '[ OK ]' } else { $script:fail++; $tag = '[FAIL]' }
    "$tag $name$(if($detail){" - $detail"})"
    $script:results += [pscustomobject]@{ test = $name; ok = [bool]$ok; detail = "$detail" }
}

$feeds = @($FeedDirs | Where-Object { Test-Path $_ })
if (-not $feeds) { throw "피드 폴더가 없다: $($FeedDirs -join ', ')" }
foreach ($f in $feeds) {
    $n = @(Get-ChildItem $f -Recurse -File -Filter '*.nupkg').Count
    "피드: $f  ($n 개)"
}

if (Test-Path $Work) { Remove-Item $Work -Recurse -Force }
New-Item -ItemType Directory -Force -Path $Work | Out-Null

# 로컬 피드만 쓰도록 못 박는다.
#   <clear/>            : 머신/사용자 수준 nuget.org 설정을 무시
#   fallbackPackageFolders clear : SDK 에 딸린 폴백 폴더로 몰래 해결되는 것 차단
$srcXml = ($feeds | ForEach-Object { "    <add key=`"local$([Array]::IndexOf($feeds,$_))`" value=`"$_`" />" }) -join "`n"
@"
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <packageSources>
    <clear />
$srcXml
  </packageSources>
  <fallbackPackageFolders>
    <clear />
  </fallbackPackageFolders>
</configuration>
"@ | Set-Content (Join-Path $Work 'NuGet.config') -Encoding UTF8

# 전역 패키지 폴더도 분리한다. 안 그러면 이 PC 에 이미 캐시된 패키지로
# restore 가 성공해 버려서, 정작 폐쇄망에는 없는 것을 통과시킨다.
$pkgDir = Join-Path $Work '_packages'
New-Item -ItemType Directory -Force -Path $pkgDir | Out-Null

function Invoke-Restore([string]$dir, [string]$label) {
    $out = & dotnet restore $dir --packages $pkgDir --no-cache 2>&1
    $ok = ($LASTEXITCODE -eq 0)
    $detail = ''
    if (-not $ok) {
        $detail = (($out | Where-Object { $_ -match 'error NU\d+' } | Select-Object -First 3) -join ' | ')
        if (-not $detail) { $detail = ($out | Select-Object -Last 1) -join ' ' }
    }
    Result $label $ok $detail
    return $ok
}

# ---- 1. dotnet new 템플릿 ----
foreach ($t in $Templates) {
    $dir = Join-Path $Work "tpl-$t"
    $out = & dotnet new $t -o $dir --force 2>&1
    if ($LASTEXITCODE -ne 0) {
        Result "dotnet new $t" $false (($out | Select-Object -Last 1) -join ' ')
        continue
    }
    # 템플릿의 기본 TFM 을 요청받은 것으로 맞춘다 (SDK 기본과 다를 수 있다)
    foreach ($proj in (Get-ChildItem $dir -Recurse -Filter '*.csproj')) {
        (Get-Content $proj.FullName -Raw) -replace '<TargetFramework>[^<]+</TargetFramework>', "<TargetFramework>$Tfm</TargetFramework>" |
            Set-Content $proj.FullName -Encoding UTF8
    }
    Copy-Item (Join-Path $Work 'NuGet.config') $dir
    [void](Invoke-Restore $dir "dotnet new $t -> restore")
}

# ---- 2. 실무 조합 ----
if (-not $SkipCombos) {
    $combos = [ordered]@{
        'webapi + JWT + EF/Npgsql'   = @('Microsoft.AspNetCore.OpenApi', 'Microsoft.AspNetCore.Authentication.JwtBearer',
            'Microsoft.EntityFrameworkCore.Design', 'Npgsql.EntityFrameworkCore.PostgreSQL', 'FluentValidation.DependencyInjectionExtensions')
        'webapi + Serilog + OTel'    = @('Serilog.AspNetCore', 'Serilog.Sinks.Seq', 'OpenTelemetry.Extensions.Hosting',
            'OpenTelemetry.Instrumentation.AspNetCore', 'OpenTelemetry.Instrumentation.Http', 'OpenTelemetry.Exporter.OpenTelemetryProtocol')
        '통합테스트(WebApplicationFactory)' = @('Microsoft.AspNetCore.Mvc.Testing', 'xunit', 'xunit.runner.visualstudio',
            'Microsoft.NET.Test.Sdk', 'Testcontainers.PostgreSql', 'Shouldly')
        'gRPC 서버/클라이언트'       = @('Grpc.AspNetCore', 'Grpc.Net.Client', 'Grpc.Tools', 'Google.Protobuf')
        '백그라운드 작업'            = @('Hangfire.AspNetCore', 'Hangfire.PostgreSql', 'Quartz.Extensions.Hosting', 'MassTransit.RabbitMQ')
    }
    foreach ($k in $combos.Keys) {
        $dir = Join-Path $Work ('combo-' + ($k -replace '[^\w.-]', '_'))
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $refs = ($combos[$k] | ForEach-Object { "    <PackageReference Include=`"$_`" Version=`"*`" />" }) -join "`n"
        @"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>$Tfm</TargetFramework>
    <NoWarn>NU1604;NU1608;NU1701;NU1702;NU1900;NU1902;NU1903;NU1510</NoWarn>
  </PropertyGroup>
  <ItemGroup>
$refs
  </ItemGroup>
</Project>
"@ | Set-Content (Join-Path $dir 'p.csproj') -Encoding UTF8
        Copy-Item (Join-Path $Work 'NuGet.config') $dir
        [void](Invoke-Restore $dir $k)
    }
}

"`n=== 결과: 성공 $pass / 실패 $fail ==="
$results | Where-Object { -not $_.ok } | ForEach-Object { "  실패: $($_.test)  $($_.detail)" }
$results | Export-Csv -NoTypeInformation -Encoding UTF8 "$PSScriptRoot\verify-dotnet-result.csv"
if ($fail -gt 0) { exit 1 }
