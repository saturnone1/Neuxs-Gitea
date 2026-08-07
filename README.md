# Nexus 폐쇄망 반입 패키지

인터넷이 없는 망 안에서 `docker pull` · `pip install` · `npm install` · `dotnet add package` 를
**원래 명령 그대로** 쓰게 만드는 Sonatype Nexus 반입본입니다.
수집 → 검증 → 반출 → 복원 → 클라이언트 설정까지 전 과정이 스크립트로 들어 있습니다.

![Nexus](https://img.shields.io/badge/Sonatype-Nexus%203-1B1C30)
![Docker](https://img.shields.io/badge/images-82-2496ED?logo=docker&logoColor=white)
![PyPI](https://img.shields.io/badge/PyPI-332%20packages-3775A9?logo=pypi&logoColor=white)
![npm](https://img.shields.io/badge/npm-1%2C080%20packages-CB3837?logo=npm&logoColor=white)
![NuGet](https://img.shields.io/badge/NuGet-383%20packages-004880?logo=nuget&logoColor=white)
![검증](https://img.shields.io/badge/오프라인%20검증-28%2F28%20통과-2EA043)

지난번 반입에서 났던 두 가지 문제를 잡아서 다시 만든 패키지입니다.

| 지난번 증상 | 원인 | 이번 대응 |
|---|---|---|
| pip / docker pull 하면 패키지가 깨져 있거나 404 | 내용물이 전부 **proxy 캐시**에만 있었음. proxy 는 업스트림 인덱스를 그대로 보여주는데 실제 파일은 받아본 것만 캐시돼 있어서, 인덱스에서 최신 버전을 고르는 순간 404 | 필요한 파일을 **hosted 저장소에 실물로 적재**하고, 폐쇄망에서는 group 이 **hosted 만** 바라보게 구성 |
| 반입 하루 뒤부터 하나씩 깨짐 | `metadataMaxAge=1440`(24시간). 만료되면 업스트림 재확인 → 실패 → 오류 | 모든 proxy 를 `metadataMaxAge=-1`, `negativeCache=off`, `autoBlock=off`, **offline** 로 전환 |
| docker pull 에 IP부터 저장소 경로까지 다 입력해야 함 | docker 커넥터 포트가 하나도 설정돼 있지 않아 `IP:18081/docker-group/library/redis:8` 경로 방식만 가능했음 | 저장소별 **전용 커넥터 포트(5000~5004)** + **Host 헤더 라우터(nginx)** 구성. 아래처럼 원본 명령 그대로 동작 |

```bash
docker pull redis:8
docker pull mcr.microsoft.com/dotnet/sdk:10.0
docker pull ghcr.io/huggingface/text-embeddings-inference:cpu-1.9
pip install matplotlib
npm install express
dotnet add package Newtonsoft.Json
```

---

## 담긴 것

| 종류 | 수량 | 사용 |
|---|---:|---|
| Docker 이미지 (Docker Hub) | 67 | `docker pull redis:8` |
| Docker 이미지 (mcr.microsoft.com) | 14 | `docker pull mcr.microsoft.com/dotnet/sdk:10.0` |
| Docker 이미지 (ghcr.io) | 1 | `docker pull ghcr.io/...` |
| Python 패키지 | 332개 / 342 버전 | `pip install matplotlib` |
| npm 패키지 | 1,080개 / 1,288 버전 | `npm install express` |
| NuGet 패키지 | 383개 / 585 버전 | `dotnet add package Serilog` |

Python 은 **linux cp311 / linux cp312 / windows cp312** 세 조합의 wheel 을 모두 담았고,
npm 은 리눅스·윈도우용 플랫폼별 optional 의존성(esbuild, rollup, sharp 등)까지 포함했습니다.
전체 목록은 [docs/반입물목록.md](docs/반입물목록.md).

---

## 이 저장소에 없는 것

`payload/` 의 실제 데이터(약 **28GB** — 분할 tar + Docker 이미지 tar)는 깃으로 관리하지 않습니다.
저장소에는 **재현에 필요한 레시피**(설정·스크립트·패키지 목록·문서)만 들어 있고,
payload 는 USB / 사내 스토리지 / 릴리스 아티팩트로 따로 전달합니다.

대신 [`payload/SHA256SUMS.txt`](payload/SHA256SUMS.txt) 와
[`payload/nexus-data.tar.sha256`](payload/nexus-data.tar.sha256) 는 커밋돼 있습니다.
**받은 payload 가 이 커밋의 물건이 맞는지**는 이 두 파일로 대조하면 되고,
`restore` 스크립트가 복원 전에 자동으로 확인합니다.

```
nexus-airgap-export/
├─ payload/            ← USB 로 별도 전달 (체크섬 2개만 저장소에 있음)
└─ 나머지 전부         ← 이 저장소
```

---

## 반출 전 검증 결과 (28/28 통과)

말로만 "고쳤다" 가 아니라, **업스트림을 차단한 깨끗한 컨테이너 안에서 실제로 설치를 돌려** 확인했습니다.
`registry-1.docker.io` · `pypi.org` · `registry.npmjs.org` · `api.nuget.org` 를 전부
`127.0.0.1` 로 막아두고 시험했으므로, 인터넷으로 몰래 새어나가 성공한 결과가 아닙니다.

| 항목 | 결과 |
|---|---|
| nginx Host 분기 (mcr / ghcr / quay) | 3/3 |
| `docker pull` — Hub 미러 (alpine, redis, python, nginx, postgres) | 5/5 |
| `docker pull` — MCR / GHCR 원본 이름 | 3/3 |
| 반입 안 한 이미지는 **실패해야 정상** (jenkins) | 통과 |
| `pip install` (requests, matplotlib, fastapi, pandas, scikit-learn) | 5/5 |
| `npm install` (express, typescript, axios, vite) | 4/4 |
| `dotnet add package` (Newtonsoft.Json, Serilog, Dapper) | 3/3 |

추가로 받아둔 아카이브 **2,904개를 전수로 열어봐서** 손상 0건을 확인했고,
npm 패키지 메타데이터 1,140건도 보유 tarball 과 전수 대조했습니다.

이 과정에서 실제 결함 두 개를 잡았습니다 (둘 다 수정 후 재검증 완료):

1. **의존성 dedupe 누락** — 여러 패키지를 한 번에 해석하면 pip·npm·NuGet 이 버전을
   하나로 합쳐서, 폐쇄망에서 그 패키지를 단독 설치할 때 필요한 버전이 빠집니다.
   (`npm install express` → `No matching version found for content-type@^1.0.5`)
2. **Nexus npm 메타데이터 병렬 업로드 경합** — 같은 패키지의 두 버전을 동시에 올리면
   목록이 덮어써져 한쪽이 사라집니다. **파일은 저장소에 있는데 설치는 실패**하는
   상태가 되며, 112개 패키지가 여기 노출돼 있었습니다.

## 빠른 시작

### 1. 서버 (폐쇄망 Nexus 서버 1대)

```powershell
# Windows
cd D:\nexus-airgap-export
.\scripts\restore.ps1
.\scripts\healthcheck.ps1
```

```bash
# Linux
cd /media/usb/nexus-airgap-export
chmod +x scripts/*.sh client/linux/*.sh    # 윈도우에서 만든 패키지라 실행 권한이 없습니다
sudo ./scripts/restore.sh
./scripts/healthcheck.sh
```

`restore` 는 분할 파일·Docker 이미지별 SHA256 검증 → 전체 스트림 SHA256 검증 → 압축 해제 → 소유권 설정 →
이미지 로드 → 기동까지 한 번에 합니다.
**검증에서 실패하면 거기서 멈춥니다.** 지난번처럼 깨진 걸 모른 채 올라가는 일은 없습니다.

합본 tar 를 따로 만들지 않고 분할본을 곧바로 tar 에 흘려보내므로,
디스크는 압축 해제될 크기만큼만 있으면 됩니다 (합본 방식이면 그 2배가 필요합니다).

### 2. 클라이언트 (개발 PC 전부)

```powershell
# Windows, 관리자 PowerShell
.\client\windows\setup-client.ps1 -NexusIp 10.10.10.50
```

```bash
# Linux
sudo ./client/linux/setup-client.sh 10.10.10.50
```

---

## 폴더 구성

```
nexus-airgap-export/
├─ README.md                 이 파일
├─ payload/                  실제 데이터 (분할 tar + 해시 + docker 이미지) — 저장소에는 체크섬만
├─ server/                   폐쇄망 서버용 docker-compose + nginx 설정
├─ scripts/                  restore / healthcheck
├─ client/                   클라이언트 PC 설정 스크립트 (windows / linux)
├─ build/                    온라인 PC 용 도구 (자료 추가 반입 / 반입본 재생성)
└─ docs/                     운영가이드, 반입물 목록, 검증 기록
```

- [docs/운영가이드.md](docs/운영가이드.md) — 구조, 복원, 클라이언트 설정, 문제 해결, 추가 반입
- [docs/반입물목록.md](docs/반입물목록.md) — 반입된 이미지/패키지 전체 목록 (여기 없으면 폐쇄망에서 못 받습니다)
- [docs/검증결과.csv](docs/검증결과.csv), [docs/검증로그.txt](docs/검증로그.txt) — 위 28건 검증의 원본 기록
- [docs/재점검로그-2026-08-04.md](docs/재점검로그-2026-08-04.md) — 강제 종료 후 payload·hosted 의존성·복원 도구 재검증 기록
- [docs/추가반입-2026-08-05.md](docs/추가반입-2026-08-05.md) — React(create-vite)·Python·.NET 추가 반입 절차와 그 과정에서 찾은 결함
- [build/README.md](build/README.md) — 온라인 PC 에서 자료를 더 담는 방법

---

## 자격증명

저장소에는 `.example` 파일만 있습니다. 실제 값이 든 파일은
[`.gitignore`](.gitignore) 로 막혀 있으니 각 환경에서 복사해서 채워 쓰세요.

| 복사 원본 | 실제 파일 | 쓰는 곳 |
|---|---|---|
| `server/.env.example` | `server/.env` | docker compose (포트) |
| `build/nxcred.txt.example` | `build/nxcred.txt` | `nx.ps1` (Nexus REST API) |
| `build/curlrc.example` | `build/curlrc` | `upload.ps1` (파일 업로드) |
