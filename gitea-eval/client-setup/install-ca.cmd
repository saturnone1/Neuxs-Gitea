@echo off
setlocal
chcp 65001 >nul

if not exist "%~dp0gitea-root-ca.crt" (
    echo [오류] 같은 폴더에 gitea-root-ca.crt 파일이 없습니다.
    echo 폐쇄망 Gitea/Harbor 서버 설정을 먼저 완료한 뒤 client-setup 폴더 전체를 복사하세요.
    pause
    exit /b 1
)

net session >nul 2>&1
if not "%errorlevel%"=="0" (
    echo 관리자 권한을 요청합니다...
    powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

echo Gitea와 Harbor의 공통 HTTPS 루트 인증서를 이 컴퓨터에 설치합니다...
certutil.exe -addstore -f Root "%~dp0gitea-root-ca.crt"
if not "%errorlevel%"=="0" (
    echo.
    echo [실패] 인증서 설치에 실패했습니다.
    pause
    exit /b 1
)

echo.
echo [완료] 이 PC에서 Gitea와 Harbor HTTPS 인증서를 신뢰하도록 설정했습니다.
echo 열려 있던 브라우저나 개발 도구는 다시 시작하세요.
echo Docker를 사용하는 PC는 setup-harbor-client.ps1도 실행하세요.
pause
exit /b 0
