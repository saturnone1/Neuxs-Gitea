# 14 - Python 시나리오 완결성 검사 (반출 전, Nexus 없이)
#
# 12(npm) / 13(.NET) 과 같은 목적이다. 목록에 이름이 있는 것과 폐쇄망에서
# 실제로 `pip install` 이 되는 것은 다르다. 특히 파이썬은 플랫폼/파이썬 버전별
# wheel 이 따로라, 리눅스용만 받아두고 윈도우에서 설치하면 그대로 막힌다.
#
# 검사 방법: pip 의 --no-index --find-links 로 "보유 wheel 폴더만" 을 인덱스로
# 삼아 해석한다. 인터넷도 Nexus 도 쓰지 않는다.
#
# 리눅스 타겟은 반드시 리눅스 컨테이너 안에서 돌린다.
#   pip 의 --platform 은 wheel 태그 호환성만 바꾸고 환경 마커는 바꾸지 않는다.
#   윈도우에서 linux 타겟을 검사하면 platform_system 이 여전히 "Windows" 라
#   portalocker 의 pywin32 같은 윈도우 전용 의존성을 요구하는 거짓 실패가 나고,
#   반대로 리눅스에서만 필요한 의존성은 검사에서 통째로 빠진다.
#   (같은 이유로 03/03b 의 수집도 리눅스 전용 조건부 의존성을 놓칠 수 있는데,
#    이 검사가 바로 그걸 잡아내는 그물 역할을 한다.)
param(
    [string[]]$FindLinks = @('D:\nexus-build\wheels', 'D:\nexus-build\wheels-extra\new'),
    [string]$Work = 'D:\nexus-build\python-verify',
    # (이름, 파이썬버전, 플랫폼) — 03/03b 의 타겟과 맞춘다
    [string[]]$TargetNames = @('linux-py312', 'linux-py311', 'win-py312'),
    # 리눅스 타겟 검사에 쓸 이미지. 폐쇄망에서는 Nexus 미러 경로를 쓴다.
    [string]$LinuxImage = 'python:3.12-slim',
    # 도커가 없으면 리눅스 타겟은 건너뛴다 (윈도우 타겟만 검사)
    [switch]$SkipLinux,
    # torch 계열까지 검사한다. 리눅스에서는 torch 가 cuda-toolkit 을 끌고 오므로
    # CUDA 휠(수 GB)을 반입하거나 CPU 전용 torch 로 바꾸기 전에는 실패한다.
    # 자세한 내용은 docs/추가반입-2026-08-05.md 의 "torch" 항목.
    [switch]$IncludeTorch
)

$ErrorActionPreference = 'Stop'
$pass = 0; $fail = 0; $results = @()
function Result($name, $ok, $detail = '') {
    if ($ok) { $script:pass++; $tag = '[ OK ]' } else { $script:fail++; $tag = '[FAIL]' }
    "$tag $name$(if($detail){" - $detail"})"
    $script:results += [pscustomobject]@{ test = $name; ok = [bool]$ok; detail = "$detail" }
}

$targets = @(
    @{ name = 'linux-py312'; py = '3.12'; plats = @('manylinux2014_x86_64', 'manylinux_2_17_x86_64', 'manylinux_2_28_x86_64', 'manylinux1_x86_64') }
    @{ name = 'linux-py311'; py = '3.11'; plats = @('manylinux2014_x86_64', 'manylinux_2_17_x86_64', 'manylinux_2_28_x86_64', 'manylinux1_x86_64') }
    @{ name = 'win-py312'; py = '3.12'; plats = @('win_amd64') }
) | Where-Object { $_.name -in $TargetNames }

# pip 의 --find-links 는 폴더를 재귀로 훑지 않는다. 03 이 타겟별 하위 폴더
# (requirements-core-linux-py312 등)에 나눠 담기 때문에, 실제로 wheel 이 들어 있는
# 폴더를 전부 펼쳐서 넘겨야 한다. 상위 폴더만 주면 "from versions: none" 이 나온다.
$links = @(); $linksInContainer = @(); $mounts = @(); $seen = 0; $ri = 0
foreach ($d in $FindLinks) {
    if (-not (Test-Path $d)) { continue }
    $root = (Resolve-Path $d).Path
    $mountPoint = "/fl$ri"
    $mounts += @('-v', "${root}:${mountPoint}:ro")
    $dirs = @($root) + @(Get-ChildItem $root -Recurse -Directory | ForEach-Object { $_.FullName })
    foreach ($sub in $dirs) {
        $n = @(Get-ChildItem $sub -File -Filter '*.whl' -EA SilentlyContinue).Count
        if ($n -eq 0) { continue }
        $links += @('--find-links', $sub)
        $rel = $sub.Substring($root.Length).TrimStart('\') -replace '\\', '/'
        $linksInContainer += @('--find-links', ($mountPoint + $(if ($rel) { "/$rel" } else { '' })))
        $seen += $n
        "인덱스: $sub  ($n 개)"
    }
    $ri++
}
if (-not $links) { throw "wheel 이 있는 폴더를 찾지 못했다: $($FindLinks -join ', ')" }
"인덱스 총 $seen 개 wheel"

if (Test-Path $Work) { Remove-Item $Work -Recurse -Force }
New-Item -ItemType Directory -Force -Path $Work | Out-Null

# 실제로 폐쇄망에서 시작하게 될 조합들
$cases = [ordered]@{
    'FastAPI 서비스'   = @('fastapi', 'uvicorn', 'python-multipart', 'email-validator', 'pydantic-settings',
        'sqlalchemy', 'alembic', 'asyncpg', 'psycopg2-binary', 'httpx', 'pyjwt', 'passlib')
    'Django 서비스'    = @('django', 'djangorestframework', 'django-cors-headers', 'django-environ',
        'gunicorn', 'whitenoise', 'celery', 'redis')
    '데이터 분석'      = @('pandas', 'numpy', 'matplotlib', 'seaborn', 'scikit-learn', 'openpyxl',
        'jupyterlab', 'duckdb', 'polars')
    'LLM / RAG'        = @('langchain', 'langchain-community', 'openai', 'anthropic', 'tiktoken',
        'faiss-cpu', 'chromadb', 'qdrant-client')
    '테스트 스택'      = @('pytest', 'pytest-cov', 'pytest-asyncio', 'pytest-mock', 'hypothesis',
        'freezegun', 'responses', 'respx', 'factory-boy')
    '개발 도구'        = @('ruff', 'mypy', 'black', 'pre-commit', 'poetry', 'cookiecutter',
        'pip-tools', 'mkdocs-material')
}
if ($IncludeTorch) {
    $cases['임베딩 (torch 계열)'] = @('sentence-transformers', 'transformers', 'torch')
}

$dockerOk = $false
if (-not $SkipLinux) {
    docker version --format '{{.Server.Version}}' *>$null
    $dockerOk = ($LASTEXITCODE -eq 0)
    if (-not $dockerOk) { "경고: 도커를 쓸 수 없어 리눅스 타겟을 건너뛴다." }
}

foreach ($t in $targets) {
    $linuxTarget = $t.name -like 'linux-*'
    if ($linuxTarget -and -not $dockerOk) { continue }
    $platArgs = @(); foreach ($p in $t.plats) { $platArgs += @('--platform', $p) }
    foreach ($k in $cases.Keys) {
        $target = Join-Path $Work (($t.name + '-' + $k) -replace '[^\w.-]', '_')
        New-Item -ItemType Directory -Force -Path $target | Out-Null
        # --target + --python-version 조합이라야 다른 파이썬 버전을 해석할 수 있다.
        # --dry-run 이므로 실제 파일은 풀지 않고 해석만 한다.
        $common = @('-m', 'pip', 'install', '--dry-run', '--no-index', '--ignore-installed',
            '--only-binary=:all:', '--python-version', $t.py, '--implementation', 'cp',
            '--disable-pip-version-check', '-q')
        if ($linuxTarget) {
            $a = @('run', '--rm', '--network', 'none') + $mounts +
                @($LinuxImage, 'python') + $common + @('--target', '/tmp/t') +
                $linksInContainer + $platArgs + $cases[$k]
            $out = & docker @a 2>&1
        } else {
            $a = $common + @('--target', $target) + $links + $platArgs + $cases[$k]
            $out = & python @a 2>&1
        }
        $ok = ($LASTEXITCODE -eq 0)
        $detail = ''
        if (-not $ok) {
            $detail = (($out | Where-Object { $_ -match 'ERROR|No matching distribution|Could not find' } |
                    Select-Object -First 2) -join ' | ')
            if (-not $detail) { $detail = ($out | Select-Object -Last 1) -join ' ' }
        }
        Result "$($t.name) : $k" $ok $detail
    }
}

"`n=== 결과: 성공 $pass / 실패 $fail ==="
$results | Where-Object { -not $_.ok } | ForEach-Object { "  실패: $($_.test)  $($_.detail)" }
$results | Export-Csv -NoTypeInformation -Encoding UTF8 "$PSScriptRoot\verify-python-result.csv"
if ($fail -gt 0) { exit 1 }
