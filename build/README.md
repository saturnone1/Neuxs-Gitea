# build — 온라인 PC 용 도구 모음

폐쇄망 반입본을 **다시 만들거나 자료를 더 담을 때** 쓰는 스크립트입니다.
인터넷이 되는 PC 의 Nexus 에서 실행합니다. 폐쇄망 서버에서는 쓰지 않습니다.

## 처음 한 번

```powershell
# 자격증명 파일 두 개를 만든다 (git 에 올리지 말 것)
Copy-Item nxcred.txt.example nxcred.txt
Copy-Item curlrc.example curlrc
# 두 파일 안의 "여기에_Nexus_비밀번호" 를 실제 admin 비밀번호로 바꾼다

# 저장소/커넥터 구성 (이미 되어 있으면 다시 돌려도 무해)
.\01-configure-repos.ps1
```

`nx.ps1` 은 `nxcred.txt` 를, `upload.ps1` 은 `curlrc` 를 읽습니다.
Nexus 주소는 기본 `http://localhost:18081` 이며 `nx.ps1` 안에서 바꿉니다.

## 자료 담기

| 대상 | 목록 파일 | 실행 |
|---|---|---|
| Docker 이미지 | `images.txt`, `images-extra.txt` | `.\02-copy-images.ps1 -ListFile .\images.txt` |
| Python | `requirements-core.txt`, `requirements-ml.txt` | `.\03-download-wheels.ps1` → `.\upload.ps1 -Dir D:\nexus-build\wheels -Repository pypi-hosted -Format pypi -Filter *.whl` |
| npm | `npm-packages.txt` | `.\04b-npm-per-package.ps1` → `.\upload.ps1 -Dir D:\nexus-build\npm -Repository npm-hosted -Format npm -Filter *.tgz -Parallel 1` |
| NuGet | `nuget-packages.txt` | `.\05b-nuget-per-package.ps1 -Tfm net8.0` (및 `net10.0`) → `.\upload.ps1 -Dir D:\nexus-build\nuget -Repository nuget-hosted -Format nuget -Filter *.nupkg` |

### 이미 반입한 Nexus 에 자료만 더 얹을 때 (델타)

반입본을 다시 만들지 않고 새 패키지만 올리는 경로입니다. 기존 반입분과 중복되는
파일은 빼고 신규분만 별도 폴더에 모아서, 폐쇄망 Nexus 로 바로 업로드합니다.

| 대상 | 목록 파일 | 수집 | 결과 폴더 |
|---|---|---|---|
| npm | `npm-packages-react.txt` | `.\04c-npm-add.ps1` | `D:\nexus-build\npm-react` |
| Python | `requirements-extra.txt` | `.\03b-wheels-add.ps1` | `D:\nexus-build\wheels-extra\new` |
| NuGet | `nuget-packages-extra.txt` | `.\05c-nuget-add.ps1 -Tfm net10.0` | `D:\nexus-build\nuget-extra-new` |
| NuGet (net9) | `nuget-packages-extra-net9.txt` | `.\05c-nuget-add.ps1 -Tfm net9.0 -VersionSpec '9.*' -OutDir D:\nexus-build-net9\nuget-extra -HaveDir D:\nexus-build` | `D:\nexus-build-net9\nuget-extra-new` |

업로드는 `upload.ps1 -NexusUrl http://<폐쇄망IP>:18081 ...` 로 대상을 지정합니다.
자세한 절차는 [../docs/추가반입-2026-08-05.md](../docs/추가반입-2026-08-05.md),
net9 계열은 [../docs/추가반입-2026-08-08.md](../docs/추가반입-2026-08-08.md).

**TFM 마다 따로 받아야 합니다.** `Microsoft.AspNetCore.*` 와 EF Core 는 런타임
메이저에 버전이 묶여 있어서, 8.x/10.x 만 있는 상태로 net9.0 프로젝트를 빌드하면
NU1202 로 떨어집니다. 새 TFM 을 쓰기 시작하면 그 계열을 통째로 한 번 더 받으세요.

### 꼭 지킬 두 가지

1. **npm 업로드는 반드시 `-Parallel 1`**
   Nexus 는 npm packument 를 업로드마다 통째로 다시 씁니다. 같은 패키지의
   두 버전을 동시에 올리면 문서가 덮어써져 한쪽이 목록에서 사라집니다.
   tarball 은 저장소에 있는데 `npm install` 은 `ETARGET / No matching version found`
   로 실패하는, 원인 찾기 아주 까다로운 상태가 됩니다.
   (pypi / NuGet 은 요청 시점에 인덱스를 만들어서 병렬로 올려도 괜찮습니다.)

2. **의존성은 패키지 하나씩 해석**
   여러 패키지를 한 프로젝트/한 requirements 에 몰아 해석하면 pip·npm·NuGet 이
   버전을 하나로 합쳐(dedupe) 버립니다. 그러면 폐쇄망에서 그 패키지를 **단독으로**
   설치할 때 필요한 버전이 빠집니다. `03/04b/05b` 스크립트는 모두 패키지별
   격리 방식이라 그대로 쓰면 됩니다.

## 검증 → 반출

```powershell
.\10-validate-artifacts.ps1        # 받아둔 파일이 열리는 아카이브인지 전수 검사
.\06-airgapize.ps1                 # 폐쇄망 모드 (group = hosted 전용, proxy 정지)
.\09-verify-offline.ps1            # 업스트림 차단 컨테이너에서 실제 설치 시험
.\11-verify-npm-packuments.ps1     # npm 목록 누락 전수 대조
.\08-manifest.ps1                  # docs/반입물목록.md 생성
.\07-export.ps1                    # 정상 종료 -> tar 분할 -> SHA256 -> 이미지 저장
```

### 시나리오 검증 (Nexus·인터넷 없이)

패키지가 "있다" 와 폐쇄망에서 "프로젝트를 시작할 수 있다" 는 다릅니다.
`dotnet new webapi` 가 참조하는 `Microsoft.AspNetCore.OpenApi` 처럼, 목록만 봐서는
안 보이는 구멍을 잡는 검사입니다. 보유 파일만 서빙하는 로컬 인덱스에 대고 돌립니다.

```powershell
.\12-verify-react-set.ps1 -Port 18099    # create-vite 스캐폴딩 + 실제 npm install
.\13-verify-dotnet-set.ps1 -Tfm net10.0  # dotnet new 14종 + restore
.\14-verify-python-set.ps1               # 플랫폼 3종 x 시나리오 6종
```

업스트림에 대고 검증하면 안 됩니다. 폐쇄망이 고를 버전과 업스트림 최신이 달라서
(vite 가 요구하는 `rolldown ~1.2.0` 은 보유분 1.2.2 로 충분한데 업스트림은 1.2.3 을
주고, 1.2.3 은 `@oxc-project/types` 를 `=0.143.0` 으로 못박습니다) 일어나지도 않을
실패가 잔뜩 잡히고 진짜 문제가 묻힙니다.

`07-export.ps1` 은 끝나면 Nexus 를 다시 띄우고 **온라인 모드로 되돌립니다.**
수동으로 되돌리려면 `.\06-airgapize.ps1 -Online`.

## 도구

- `crane.exe` (go-containerregistry) — 레지스트리 간 스트리밍 복사.
  로컬 docker 디스크를 쓰지 않고 매니페스트/다이제스트를 원본 그대로 보존합니다.
  `docker pull` + `docker tag` + `docker push` 조합보다 빠르고 정확합니다.

  저장소에는 담지 않았습니다(서드파티 바이너리). 온라인 PC 에서
  [go-containerregistry 릴리스](https://github.com/google/go-containerregistry/releases)의
  `go-containerregistry_Windows_x86_64.tar.gz` 를 받아 `crane.exe` 를 이 폴더에 두면 됩니다.
