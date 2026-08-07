# 06 - 폐쇄망 모드로 전환 (export 직전에 실행)
#
# 핵심: group 저장소에서 proxy 멤버를 빼고 hosted 만 남긴다.
#   proxy 는 업스트림 인덱스를 그대로 보여주는데 실제 파일은 캐시된 것만
#   있어서, 폐쇄망에서 "인덱스에는 보이는데 받으면 404" 가 난다.
#   (pip install matplotlib 이 최신 버전을 고르는 순간 깨지던 이유)
# 덤으로 proxy 를 offline 처리해 업스트림 재확인 시도 자체를 막는다.
#
#   .\06-airgapize.ps1              # 폐쇄망 모드
#   .\06-airgapize.ps1 -Online      # 온라인 모드로 되돌리기 (자료 추가 반입용)
param([switch]$Online)

. "$PSScriptRoot\nx.ps1"

$fmtPath = @{ 'maven2' = 'maven'; 'docker' = 'docker'; 'npm' = 'npm'; 'pypi' = 'pypi'; 'nuget' = 'nuget' }

$repos = Nx '/service/rest/v1/repositories'
$byName = @{}; foreach ($r in $repos) { $byName[$r.name] = $r }

# 폐쇄망에서 각 group 이 가져야 할 멤버 = 같은 포맷의 hosted 전부
$groups = $repos | Where-Object { $_.type -eq 'group' }

foreach ($g in $groups) {
    $p = $fmtPath[$g.format]
    $cfg = Nx "/service/rest/v1/repositories/$p/group/$($g.name)"

    $sameFormat = $repos | Where-Object { $_.format -eq $g.format }
    $hosted = @($sameFormat | Where-Object { $_.type -eq 'hosted' } | ForEach-Object { $_.name })
    $proxies = @($sameFormat | Where-Object { $_.type -eq 'proxy' } | ForEach-Object { $_.name })

    if ($Online) {
        # hosted 우선, 그 뒤 proxy. 순서가 중요하다 (hosted 가 먼저 응답해야 한다)
        $members = @($hosted + $proxies)
    } else {
        $members = $hosted
    }

    # docker-group 은 Docker Hub 미러 역할이므로 mcr/ghcr/quay hosted 는 넣지 않는다.
    if ($g.name -eq 'docker-group') {
        $members = @($members | Where-Object { $_ -notmatch '^(mcr|ghcr|quay)-' })
    }

    $cfg.group.memberNames = $members
    $res = NxRaw "/service/rest/v1/repositories/$p/group/$($g.name)" 'PUT' $cfg
    "GROUP {0,-16} -> [{1}]  ({2})" -f $g.name, ($members -join ', '), $res.StatusCode
}

# proxy 온/오프라인
foreach ($r in $repos | Where-Object { $_.type -eq 'proxy' }) {
    $p = $fmtPath[$r.format]
    $cfg = Nx "/service/rest/v1/repositories/$p/proxy/$($r.name)"
    $cfg.online = [bool]$Online
    # 폐쇄망에서는 캐시 만료/재확인이 절대 일어나면 안 된다.
    $cfg.proxy.metadataMaxAge = -1
    $cfg.proxy.contentMaxAge = -1
    $cfg.negativeCache.enabled = $false
    $cfg.httpClient.autoBlock = $false
    $res = NxRaw "/service/rest/v1/repositories/$p/proxy/$($r.name)" 'PUT' $cfg
    "PROXY {0,-16} online={1}  ({2})" -f $r.name, $cfg.online, $res.StatusCode
}

"`n모드: " + $(if ($Online) { '온라인 (proxy 활성, group = hosted + proxy)' } else { '폐쇄망 (proxy 정지, group = hosted 전용)' })
