폐쇄망 Gitea 클라이언트 설정
================================

1. 이 client-setup 폴더 전체를 클라이언트 PC로 복사합니다.
2. install-ca.cmd를 더블클릭합니다.
3. Windows 관리자 권한 요청에서 '예'를 누릅니다.
4. 완료 메시지가 나오면 열려 있던 브라우저와 개발 도구를 다시 시작합니다.

Docker를 사용하는 Windows PC:
1. 관리자 PowerShell에서 다음을 실행합니다.
   .\setup-harbor-client.ps1
2. Docker Desktop과 터미널을 다시 시작합니다.
3. docker login 10.29.43.66:14543
4. docker-mits3 pull mcr.microsoft.com/dotnet/sdk:10.0

사내 이미지 업로드:
docker-mits3 push my-service:1.0 mits3/my-service:1.0

주의:
- gitea-root-ca.crt는 폐쇄망 Gitea 서버 설정 후 자동으로 이 폴더에 생성됩니다.
- 이 폴더에는 공개 인증서만 들어갑니다. CA 개인 키는 포함되지 않습니다.
- Windows 인증서 저장소를 사용하지 않는 Linux, 컨테이너 내부 런타임은 별도 CA 등록이 필요할 수 있습니다.
