# 파일 묶음을 Nexus hosted 저장소에 업로드한다 (pypi / npm / nuget 공용).
# 같은 파일명이 여러 다운로드 폴더에 중복 생기므로 파일명 기준으로 1회만 올린다.
param(
    [Parameter(Mandatory)][string]$Dir,
    [Parameter(Mandatory)][string]$Repository,
    [Parameter(Mandatory)][string]$Format,      # pypi | npm | nuget
    [string]$Filter = '*',
    # 주의: npm-hosted 는 반드시 -Parallel 1 로 올릴 것.
    # Nexus 는 npm packument(패키지 메타데이터 문서)를 업로드마다 다시 쓰는데,
    # 같은 패키지의 두 버전을 동시에 올리면 문서가 덮어써져 한쪽 버전이
    # 목록에서 사라진다. 파일은 저장소에 있는데 npm install 은
    # "No matching version found" 로 실패하는 상태가 된다.
    # pypi / nuget 은 요청 시점에 인덱스를 생성하므로 병렬로 올려도 안전하다.
    [int]$Parallel = 8,
    # 폐쇄망 Nexus 로 바로 올릴 때 지정한다. 예: -NexusUrl http://10.10.10.50:18081
    [string]$NexusUrl = 'http://localhost:18081',
    [string]$FailLog = "$PSScriptRoot\upload-fail.txt"
)

$curlrc = "$PSScriptRoot\curlrc"
$url = "$($NexusUrl.TrimEnd('/'))/service/rest/v1/components?repository=$Repository"
$field = "$Format.asset"

# -Filter 의 윈도우 와일드카드는 8.3 단축명 때문에 '*.nupkg' 가
# '.nupkg.metadata' 같은 파일까지 잡을 수 있다. 확장자로 한 번 더 거른다.
$ext = if ($Filter -match '^\*(\.\w+)$') { $Matches[1] } else { $null }
$files = Get-ChildItem $Dir -Recurse -File -Filter $Filter |
    Where-Object { -not $ext -or $_.Extension -eq $ext } |
    Sort-Object Name -Unique          # 중복 파일명 제거
"업로드 대상: $($files.Count) 개 파일 -> $url"

$done = [System.Collections.Concurrent.ConcurrentBag[string]]::new()
$fail = [System.Collections.Concurrent.ConcurrentBag[string]]::new()

$files | ForEach-Object -ThrottleLimit $Parallel -Parallel {
    # 개행은 curl 이 해석하는 \n 을 쓴다. PowerShell 작은따옴표 안의 `n 은
    # 그대로 문자로 전달돼 출력이 "`n204" 처럼 나와버린다.
    $out = & curl.exe -K $using:curlrc -w '\n%{http_code}' -F "$using:field=@$($_.FullName)" $using:url 2>&1
    $lines = @($out | ForEach-Object { $_.ToString() })
    $code = $lines[-1].Trim()
    $body = if ($lines.Count -gt 1) { ($lines[0..($lines.Count - 2)] -join ' ') } else { '' }
    if ($code -in '200', '201', '204') {
        ($using:done).Add($_.Name)
    } elseif ($code -eq '400' -and $body -match 'already exists|Repository does not allow updating assets') {
        # 재실행 시 기존 컴포넌트는 400 으로 떨어진다. 정상으로 취급.
        ($using:done).Add($_.Name)
    } else {
        ($using:fail).Add("$code`t$($_.FullName)`t$body")
    }
}

"성공/기존: $($done.Count)   실패: $($fail.Count)"
if ($fail.Count -gt 0) {
    $fail | Sort-Object | Set-Content $FailLog -Encoding UTF8
    "실패 목록 -> $FailLog"
    $fail | Select-Object -First 15 | ForEach-Object { "  $_" }
}
