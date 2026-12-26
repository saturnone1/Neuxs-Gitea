# Neuxs-Gitea 폐쇄망 플랫폼

**한국어** · [English](README.md)

> 폐쇄망 개발 환경을 위한 구성 저장소입니다. 소스·패키지용 Gitea, 컨테이너 이미지용 Harbor, CI/CD용 Gitea Runner로 구성됩니다.

![Gitea](https://img.shields.io/badge/Gitea-1.27.0-609926)
![Harbor](https://img.shields.io/badge/Harbor-2.15.2-60B932)
![Runner](https://img.shields.io/badge/Gitea%20Runner-1.0.0-609926)
![Scripts](https://img.shields.io/badge/scripts-PowerShell%20%7C%20Python-5391FE)

현재 구성과 설치 스크립트는 [`gitea-eval/`](gitea-eval/)에 있으며, 기존 `build`, `client`, `server`, `scripts`, `payload` 폴더는 이전 Nexus 구성의 이력과 참고 자료입니다.

## 주요 기능

- **Gitea** — Git 저장소, 이슈·Pull Request, Actions, NuGet·npm·PyPI 패키지 저장소.
- **Harbor** — 원본 Registry별 프로젝트로 나뉜 Docker/OCI 이미지 저장소.
- **Gitea Runner** — Rocky Linux 9/10과 .NET SDK 8/9/10 작업 환경의 CI/CD.
- **오프라인 우선** — 폐쇄망 번들 준비·검증·반입 스크립트, 오프라인 패키지 세트(npm, NuGet, Python, React/.NET) 검증, Nexus 이전 도구.
- **기본 포트** — Gitea HTTPS `14500`, Git SSH `14522`, Harbor HTTPS `14543`.

## 구조

```mermaid
flowchart LR
  dev[개발 PC<br/>git · npm · NuGet · pip · docker] -- "HTTPS / SSH" --> gitea[Gitea<br/>저장소 · Actions · 패키지]
  dev --> harbor[Harbor<br/>OCI 이미지]
  gitea --> runner[Gitea Runner<br/>Rocky Linux + .NET SDK]
  runner --> harbor
  bundle[오프라인 번들<br/>SFTP / 보안 매체] -. 일회성 반입 .-> gitea
  bundle -.-> harbor
```

## 빠른 시작

1. [`gitea-eval/README.md`](gitea-eval/README.md)에서 전체 구성을 확인합니다.
2. [`gitea-eval/docs/01-서버-설치.md`](gitea-eval/docs/01-서버-설치.md)에 따라 서버를 설치합니다.
3. [`gitea-eval/docs/02-클라이언트-설정.md`](gitea-eval/docs/02-클라이언트-설정.md)에 따라 개발 PC를 설정합니다.
4. [`gitea-eval/docs/03-Gitea-사용.md`](gitea-eval/docs/03-Gitea-사용.md)에서 저장소와 패키지 사용법을 확인합니다.

관리자 PowerShell에서 먼저 변경 없이 검사한 뒤, 서버 주소를 지정해 설치합니다(`-ServerIP`).

```powershell
cd gitea-eval
.\setup-airgap-platform.ps1 -ValidateOnly
.\setup-airgap-platform.ps1 -ServerIP <서버-IP> -OpenFirewall
```

실제 Gitea/Harbor 데이터, 오프라인 이미지, 인증서 개인키, 관리자 자격 증명은 Git에 포함하지 않으며 오프라인 번들은 SFTP나 보안 매체로 따로 전달합니다. 생성된 CA 개인 키는 서버 번들 안에만 보관하십시오.

## 요구 환경

설치 스크립트용 Windows 관리자 PowerShell, 서버의 Docker, 인터넷이 되는 PC에서 준비한 오프라인 번들.

## 라이선스

저장소에 라이선스 파일이 없어 기본적으로 모든 권리가 소유자에게 있습니다. Gitea, Harbor 및 미러링된 패키지·이미지는 각자의 업스트림 라이선스를 따릅니다.
