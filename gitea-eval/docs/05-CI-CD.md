# Gitea Actions CI/CD

Gitea Actions와 전용 Runner가 포함되어 별도 Jenkins 없이 빌드·테스트·이미지 게시를 수행할 수 있습니다.

## Runner 라벨

| `runs-on` | 환경 |
|---|---|
| `rocky-9` | Rocky Linux 9, 일반 개발 도구 |
| `rocky-10` | Rocky Linux 10, 일반 개발 도구 |
| `dotnet-10` | Rocky Linux 9, .NET 중심 작업 |
| `linux-amd64` | Rocky Linux 9, 일반 Linux 작업 |

작업 이미지에는 .NET SDK 8/9/10, Node.js, Python, Git/Git LFS, GCC/CMake가 들어 있습니다.

## 첫 워크플로

`ci\examples\rocky-dotnet-ci.yml`을 저장소의 `.gitea/workflows/ci.yml`로 복사합니다. Push 또는 Pull Request가 발생하면 Actions 탭에서 실행 결과와 로그를 확인합니다.

```yaml
name: build
on:
  push:
  pull_request:

jobs:
  test:
    runs-on: dotnet-10
    steps:
      - uses: actions/checkout@v4
      - run: dotnet restore
      - run: dotnet test --no-restore
```

`actions/checkout@v4`는 Gitea 내부에 미러링되어 GitHub 접속이 필요 없습니다. 다른 외부 Action은 폐쇄망 반입 전에 Gitea에 미러링해야 합니다.

## Secret 등록

저장소 설정 → Actions → Secrets에서 Harbor 사용자·비밀번호와 배포 토큰을 등록합니다. 비밀번호를 YAML, Dockerfile, `.env`에 커밋하지 않습니다.

권장 Secret 예:

- `HARBOR_USER`
- `HARBOR_PASSWORD`
- `GITEA_PACKAGE_TOKEN`

## Harbor에 이미지 게시

```yaml
env:
  AIRGAP_REGISTRY: 10.29.43.66:14543

steps:
  - uses: actions/checkout@v4
  - run: echo "${{ secrets.HARBOR_PASSWORD }}" | docker login $AIRGAP_REGISTRY -u "${{ secrets.HARBOR_USER }}" --password-stdin
  - run: docker build -t $AIRGAP_REGISTRY/mits3/my-service:${{ gitea.sha }} .
  - run: docker push $AIRGAP_REGISTRY/mits3/my-service:${{ gitea.sha }}
```

Runner 작업 이미지 자체는 번들의 오프라인 TAR에서 준비되고, 개발·서비스 이미지는 Harbor에서 관리합니다.
