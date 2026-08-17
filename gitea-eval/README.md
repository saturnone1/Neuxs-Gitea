# MITS3 폐쇄망 개발 플랫폼 번들

이 번들은 폐쇄망에서 Git·CI/CD·언어 패키지·컨테이너 이미지를 운영하기 위한 완성본입니다.

- Gitea 1.27.0: Git, 이슈/PR, Actions, NuGet, npm, PyPI
- Gitea Runner 1.0.0: Rocky Linux 9/10 및 .NET SDK 8/9/10 작업 환경
- Harbor 2.15.2: 원본 Registry별 프로젝트의 Docker/OCI 이미지 85개와 사내 이미지
- 기본 포트: Gitea HTTPS `14500`, SSH `14522`, Harbor HTTPS `14543`

## 처음 사용하는 순서

1. [서버 설치](docs/01-서버-설치.md)
2. [클라이언트 설정](docs/02-클라이언트-설정.md)
3. [Gitea 사용법](docs/03-Gitea-사용.md)
4. [패키지와 이미지 사용법](docs/04-패키지와-이미지-사용.md)
5. [CI/CD 사용법](docs/05-CI-CD.md)
6. [백업과 복구](docs/06-백업과-복구.md)
7. [점검과 장애 대응](docs/07-점검과-장애대응.md)

설치 전에 변경 없이 검사하려면 관리자 PowerShell에서 실행합니다.

```powershell
.\setup-airgap-platform.ps1 -ValidateOnly
```

최종 IP로 설치하려면 다음처럼 실행합니다.

```powershell
.\setup-airgap-platform.ps1 -ServerIP 10.29.43.66 -OpenFirewall
```

> `data\https\gitea-root-ca.key`는 CA 개인 키입니다. 서버 번들 안에만 보관하고 클라이언트나 외부에 배포하지 마세요.

서버 관리자 초기 접속 정보는 설치 후 생성되는 `SERVER-CREDENTIALS.txt`에서 확인합니다. 이 파일도 클라이언트에 배포하지 않습니다.
