# Neuxs-Gitea Air-Gapped Platform

폐쇄망 개발 환경을 위한 Gitea + Harbor 플랫폼 구성 저장소입니다.

- Gitea: Git 저장소, 이슈·Pull Request, Actions, NuGet, npm, PyPI
- Harbor: Docker/OCI 이미지 저장소
- Gitea Runner: Rocky Linux 9/10 및 .NET SDK 기반 CI/CD
- 기본 대상 서버 IP: `10.29.43.66`
- 기본 포트: Gitea HTTPS `14500`, Git SSH `14522`, Harbor HTTPS `14543`

현재 구성과 설치 스크립트는 [`gitea-eval/`](gitea-eval/)에 있습니다.

## 시작하기

1. [`gitea-eval/README.md`](gitea-eval/README.md)에서 전체 구성을 확인합니다.
2. [`gitea-eval/docs/01-서버-설치.md`](gitea-eval/docs/01-서버-설치.md)에 따라 서버를 설치합니다.
3. [`gitea-eval/docs/02-클라이언트-설정.md`](gitea-eval/docs/02-클라이언트-설정.md)에 따라 개발 PC를 설정합니다.
4. [`gitea-eval/docs/03-Gitea-사용.md`](gitea-eval/docs/03-Gitea-사용.md)에서 저장소와 패키지 사용법을 확인합니다.

실제 Gitea/Harbor 데이터, 오프라인 이미지, 인증서 개인키와 관리자 자격증명은 Git에 포함하지 않습니다. 폐쇄망 반입 번들은 별도 SFTP/보안 매체로 전달합니다.

기존 `build`, `client`, `server`, `scripts`, `payload` 폴더는 이전 Nexus 구성의 이력과 참고 자료입니다.
