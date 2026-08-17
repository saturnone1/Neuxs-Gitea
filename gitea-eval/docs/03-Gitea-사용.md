# Gitea 사용법

Gitea 주소는 `https://10.29.43.66:14500/`입니다. Git 저장소, 이슈, Pull Request, Actions와 언어 패키지를 한곳에서 운영합니다.

## 로그인과 사용자 준비

1. 브라우저에서 Gitea에 접속합니다.
2. 관리자는 `mits3` 계정으로 로그인합니다.
3. 일반 개발자는 관리자가 만든 개인 계정을 사용합니다.
4. 공용 관리자 계정으로 일상 개발을 하지 않습니다.

관리자는 사이트 관리에서 사용자를 만들고, 필요하면 조직과 팀을 만들어 저장소 권한을 부여합니다. 비공개 저장소에는 최소 권한만 부여합니다.

## 새 저장소 만들기

우측 상단 `+` → `새 저장소`를 선택합니다.

- 소유자: 개인 또는 조직
- 저장소 이름: 영문 소문자와 하이픈 권장
- 공개 범위: 폐쇄망 내부라도 소스 성격에 맞춰 비공개 권장
- README 초기화: 새 프로젝트면 선택, 기존 프로젝트를 올릴 때는 선택하지 않음

## 기존 소스를 처음 올리기

HTTPS 방식:

```powershell
cd C:\source\my-project
git init
git add .
git commit -m "Initial commit"
git branch -M main
git remote add origin https://10.29.43.66:14500/mits3/my-project.git
git push -u origin main
```

암호 대신 Gitea의 사용자 설정 → 애플리케이션에서 만든 Access Token을 사용하는 것을 권장합니다.

## 저장소 받기

HTTPS:

```powershell
git clone https://10.29.43.66:14500/mits3/my-project.git
```

SSH:

```powershell
git clone ssh://git@10.29.43.66:14522/mits3/my-project.git
```

SSH 사용 전 로컬 공개 키를 Gitea 사용자 설정 → SSH/GPG 키에 등록합니다.

```powershell
ssh-keygen -t ed25519 -C "사용자명@폐쇄망"
Get-Content $env:USERPROFILE\.ssh\id_ed25519.pub
```

## 일반 개발 흐름

```powershell
git switch -c feature/login
git add .
git commit -m "로그인 기능 추가"
git push -u origin feature/login
```

브라우저에서 Pull Request를 만들고 검토 후 `main`에 병합합니다. 중요한 저장소는 브랜치 보호를 켜서 직접 push를 막고 PR과 CI 통과를 요구합니다.

## 이슈와 릴리스

- 이슈: 작업·결함·요청을 기록하고 담당자와 마일스톤 지정
- 라벨: `bug`, `feature`, `maintenance` 등 팀 규칙으로 통일
- 릴리스: Git tag와 배포 파일을 함께 관리
- Wiki: 운영 메모보다는 저장소와 함께 버전 관리할 필요가 없는 설명에 사용

## Access Token

사용자 설정 → 애플리케이션 → 토큰 생성에서 필요한 권한만 선택합니다. 토큰은 생성 직후 한 번만 표시되므로 암호 관리자에 보관하고 소스·문서·CI YAML에 넣지 않습니다.

## 패키지 화면

사용자 `mits3`의 패키지는 다음 주소에서 확인합니다.

```text
https://10.29.43.66:14500/mits3/-/packages
```

Gitea 패키지는 특정 Git 저장소가 아니라 사용자 또는 조직 같은 `소유자`에게 속합니다. 필요하면 패키지 설정에서 관련 Git 저장소를 연결할 수 있습니다. 현재 번들에 실제 데이터가 채워진 형식은 NuGet, npm, PyPI이며 다른 형식은 필요한 패키지를 별도로 반입한 뒤 사용합니다.

패키지를 받는 토큰에는 `package:read`, 게시하는 토큰에는 `package:write`에 해당하는 패키지 권한을 부여합니다. 실제 UI의 권한 명칭은 Gitea 버전에 따라 `Read`, `Read and Write`로 표시될 수 있습니다.

NuGet, npm, PyPI의 실제 클라이언트 설정과 사용법은 [패키지와 이미지 사용](04-패키지와-이미지-사용.md)을 참고합니다.

## Actions와 Secret

저장소 설정에서 Actions를 활성화하고, 비밀번호·토큰은 Actions Secret에 저장합니다. 워크플로 파일은 `.gitea/workflows/*.yml`에 둡니다. 자세한 내용은 [CI/CD](05-CI-CD.md)를 참고합니다.

## 관리자가 확인할 위치

- Gitea 데이터베이스와 패키지: `data\gitea`
- Git 저장소: `data\git\repositories`
- 서버 설정: `data\gitea\conf\app.ini`
- Actions Runner 설정: `ci\runner-config.yaml`, `runner-data`

데이터 폴더를 실행 중에 직접 수정하지 말고 Gitea UI/API와 제공된 백업 절차를 사용합니다.
