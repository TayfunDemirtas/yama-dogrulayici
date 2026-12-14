@echo off
setlocal
title Yama Dogrulayici

REM ------------------------------------------------------------------
REM  Yama Dogrulayici baslatici
REM  - Yonetici degilse kendini yonetici olarak yeniden baslatir
REM  - Klasordeki dosyalarin "internetten indirildi" isaretini kaldirir
REM  - Betigi yalnizca bu oturum icin ExecutionPolicy Bypass ile calistirir
REM    (sistemin kalici policy ayarina dokunmaz)
REM ------------------------------------------------------------------

REM 1) Yonetici kontrolu
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Yonetici yetkisi isteniyor...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

cd /d "%~dp0"

REM 2) Indirilen dosyalarin engelini kaldir
echo Dosya engelleri kaldiriliyor...
powershell -NoProfile -Command "Get-ChildItem -LiteralPath '%~dp0' -Recurse -File | Unblock-File"

REM 3) Group Policy ile zorlanan policy var mi?
for /f "usebackq delims=" %%P in (`powershell -NoProfile -Command "$p = Get-ExecutionPolicy -List | Where-Object { $_.Scope -in 'MachinePolicy','UserPolicy' -and $_.ExecutionPolicy -ne 'Undefined' } | Select-Object -First 1; if ($p) { $p.ExecutionPolicy }"`) do set GPOPOLICY=%%P

if /i "%GPOPOLICY%"=="AllSigned" (
    echo.
    echo [UYARI] Group Policy ile "AllSigned" zorlaniyor. Imzasiz betik calismaz.
    echo Betigi sirketin kod imzalama sertifikasiyla imzalayin ya da GPO ayarini gozden gecirin.
    echo.
    pause
    exit /b 1
)
if /i "%GPOPOLICY%"=="Restricted" (
    echo.
    echo [UYARI] Group Policy ile "Restricted" zorlaniyor. Hicbir betik calismaz.
    echo GPO: Computer Configuration ^> Administrative Templates ^> Windows Components ^> Windows PowerShell
    echo.
    pause
    exit /b 1
)

REM 4) Baseline dosyasi
set BASELINE=%~dp0baseline.json
if not exist "%BASELINE%" set BASELINE=%~dp0ornekler\baseline-ornek.json

REM 5) Hedef sunucular
echo.
echo Baseline: %BASELINE%
echo.
echo Denetlenecek sunuculari virgulle yazin (or: SRV01,SRV02).
echo Bos birakip Enter'a basarsaniz AD'deki tum etkin sunucular taranir.
set /p HEDEF=Sunucular: 

echo.
if "%HEDEF%"=="" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Invoke-PatchAudit.ps1" -BaselinePath "%BASELINE%"
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Invoke-PatchAudit.ps1" -BaselinePath "%BASELINE%" -ComputerName "%HEDEF%"
)

REM 6) Rapor klasorunu ac
if exist "%~dp0rapor" start "" explorer "%~dp0rapor"

echo.
pause
endlocal
