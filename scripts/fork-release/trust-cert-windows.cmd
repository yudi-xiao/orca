@echo off
setlocal EnableExtensions
chcp 65001 >nul

set "CERT_SUBJECT=CN=Comilogic Dev, O=Comilogic"
set "EXPECTED_SHA1=C6659316D9689B034DBEB66AC23346BF82456C18"
set "EXPECTED_SHA256=9FF257C08D454799160E2EFB4449AE462C9D997EB82031A8F786E75957BD88F1"

:: Check Administrator privileges and self-elevate via UAC when needed
net session >nul 2>&1
if not "%errorlevel%"=="0" (
    echo [Comilogic Dev] 正在请求管理员权限（UAC）以安装代码签名证书...
    set "SELF_PATH=%~f0"
    powershell -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath $env:SELF_PATH -Verb RunAs } catch { exit 1 }"
    if errorlevel 1 (
        echo.
        echo [错误] 未获得管理员权限，已取消安装。请右键点击本脚本并选择“以管理员身份运行”。
        pause
        exit /b 1
    )
    exit /b 0
)

echo ========================================================================
echo  安装 Comilogic Dev 代码签名证书到 Windows 受信任证书存储
echo  主体: %CERT_SUBJECT%
echo  SHA-256: 9F:F2:57:C0:8D:45:47:99:16:0E:2E:FB:44:49:AE:46:2C:9D:99:7E:B8:20:31:A8:F7:86:E7:59:57:BD:88:F1
echo ========================================================================
echo.

set "TMP_B64=%TEMP%\comilogic-dev-%RANDOM%%RANDOM%.b64"
set "TMP_CER=%TEMP%\comilogic-dev-%RANDOM%%RANDOM%.cer"
set "EXIT_CODE=0"

(for /f "usebackq tokens=2 delims=#" %%A in (`findstr /b "::CERT#" "%~f0"`) do @echo %%A) > "%TMP_B64%"
if not exist "%TMP_B64%" (
    echo [错误] 无法从脚本中提取内嵌证书。
    set "EXIT_CODE=1"
    goto :cleanup
)

certutil -f -decode "%TMP_B64%" "%TMP_CER%" >nul
if errorlevel 1 (
    echo [错误] 解码内嵌证书失败（certutil -decode 返回错误）。
    set "EXIT_CODE=1"
    goto :cleanup
)

:: Verify SHA-256 fingerprint before trusting
set "ACTUAL_SHA256="
for /f "skip=1 delims=" %%H in ('certutil -hashfile "%TMP_CER%" SHA256') do (
    if not defined ACTUAL_SHA256 set "ACTUAL_SHA256=%%H"
)
set "ACTUAL_SHA256=%ACTUAL_SHA256: =%"
if /i not "%ACTUAL_SHA256%"=="%EXPECTED_SHA256%" (
    echo [错误] 证书 SHA-256 指纹校验失败！
    echo   期望: %EXPECTED_SHA256%
    echo   实际: %ACTUAL_SHA256%
    set "EXIT_CODE=1"
    goto :cleanup
)
echo [1/3] 证书 SHA-256 指纹校验通过。

echo [2/3] 正在导入到 受信任的根证书颁发机构 (LocalMachine\Root)...
certutil -addstore -f Root "%TMP_CER%"
if errorlevel 1 (
    echo [错误] 导入 LocalMachine\Root 失败。
    set "EXIT_CODE=1"
    goto :cleanup
)

echo [3/3] 正在导入到 受信任的发布者 (LocalMachine\TrustedPublisher)...
certutil -addstore -f TrustedPublisher "%TMP_CER%"
if errorlevel 1 (
    echo [错误] 导入 LocalMachine\TrustedPublisher 失败。
    set "EXIT_CODE=1"
    goto :cleanup
)

echo.
echo 正在校验证书存储指纹 (%EXPECTED_SHA1%)...
certutil -verifystore Root %EXPECTED_SHA1% >nul
if errorlevel 1 (
    echo [错误] LocalMachine\Root 中未验证到目标证书指纹 %EXPECTED_SHA1%。
    set "EXIT_CODE=1"
    goto :cleanup
)
certutil -verifystore TrustedPublisher %EXPECTED_SHA1% >nul
if errorlevel 1 (
    echo [错误] LocalMachine\TrustedPublisher 中未验证到目标证书指纹 %EXPECTED_SHA1%。
    set "EXIT_CODE=1"
    goto :cleanup
)

echo.
echo ========================================================================
echo  [完成] Comilogic Dev 代码签名证书已安装并校验通过！
echo  现在可直接双击运行 Orca Windows 安装包（orca-*-windows-x64-setup.exe）。
echo ========================================================================

:cleanup
if exist "%TMP_B64%" del /f /q "%TMP_B64%" >nul 2>&1
if exist "%TMP_CER%" del /f /q "%TMP_CER%" >nul 2>&1
echo.
pause
exit /b %EXIT_CODE%

::CERT#-----BEGIN CERTIFICATE-----
::CERT#MIIFXjCCA0agAwIBAgIUH8GMJ/hh3lP1FHYhl3sEqOrth5EwDQYJKoZIhvcNAQEL
::CERT#BQAwLDEWMBQGA1UEAwwNQ29taWxvZ2ljIERldjESMBAGA1UECgwJQ29taWxvZ2lj
::CERT#MB4XDTI2MTIwOTA1MTIxNFoXDTM2MTIwNjA1MTIxNFowLDEWMBQGA1UEAwwNQ29t
::CERT#aWxvZ2ljIERldjESMBAGA1UECgwJQ29taWxvZ2ljMIICIjANBgkqhkiG9w0BAQEF
::CERT#AAOCAg8AMIICCgKCAgEA75lPz/QutBzRIuCtNqhcdh/KPQjtWQlgvjRwPCCo+cI+
::CERT#VZj9GWuxAux4qhZV1ZTInthR6P30GwU7fRBWfLtIonbCXKaKuVZ64u2TuA9WPpJn
::CERT#zBOSJa5l3k2P4WpEKCvCEmEY9QxAeaUjln15t6btcsrJ7K7li4ekGzaDX2z7fHmJ
::CERT#A8zOCpUNOM5xwhnaXbc/cPR9G5dxVLHAgB4ofdg0/G8nKlMVCy1pAdc9sT4PYv+r
::CERT#Ui6gaVE+7ptphXqgYpj5a4O4lUldU4Wn1+cfLQ2v6Id7yxszNNANtG/fa88Va6ic
::CERT#auwSpwOFOT5eK3CV/OlO7FUKw3tqdEB9Rwh4Jo3JctfTsOSGuT7gtIuIDO96wkbi
::CERT#mTHP5VrYEhBNLHBR+Frf+I/cTbxJmZhjGcAK4yT5kROipANWziqr1U6DJ0gAN10X
::CERT#rX3P1m5NzA6ibp2RIL+W2/jqOe/QlEvM2bXL6qsi3f1H1Whc4QuZ7G7azqhomzwO
::CERT#1VBzpdGK2O13WkkSNzKWUhPk5XvaqZAiRPYj4DHxTJ6T8gJQjIVM7e+pD2weohyh
::CERT#WeCbXZI7uydSOT3N00/2ssK1LncQ1Ubj9ikFi2MIph25y0W+qSHacns5fJHgd67/
::CERT#flIkVPMSbtiWPqKuEzfWYMmLS/J+lbEMJn4rnK19Ly7S0rHwJGxiUFdnwSR1OnEC
::CERT#AwEAAaN4MHYwDAYDVR0TAQH/BAIwADAOBgNVHQ8BAf8EBAMCB4AwFgYDVR0lAQH/
::CERT#BAwwCgYIKwYBBQUHAwMwHQYDVR0OBBYEFILtZh2DojmwOfs3v0DGJiyPJqI+MB8G
::CERT#A1UdIwQYMBaAFILtZh2DojmwOfs3v0DGJiyPJqI+MA0GCSqGSIb3DQEBCwUAA4IC
::CERT#AQCxEK0/LGNlEkIvE9DrHqn7o7PzrBWUipr+ZnuM1xnCMUOqW5Y7cn40CWBCV5PH
::CERT#bsNyWXO233FxnzQK6i16YjUGIMlW3Nq7JHGIx9vcLnuwCb3FEWWG0sVuihS65ftu
::CERT#vFgNHYph4IzdkQIiOgN79aqI1OKzOprdqHivVy98nqABd/uL93+6/vrOj4q7xcfQ
::CERT#0A2CUfOumur1/tikeUcF1d3uT+NZLy/2aqibgft5HXBtlT5+YTBHAPkEAjH6QPhQ
::CERT#Wyad0v5whR30n0OX72eLSJ4w5TIRLxJKacLheKRCPN6YGBep57YaTi8HiWM0fIWe
::CERT#tDkEMS1CIuthcmYpxBE9FKCh96P8G5W7EDnV8KTml9nTMc7xdhIi5LuruWEHfCFq
::CERT#i6H6aLRjoUc8rxNIjmPu3Gha97OmWulCYfc05n0vZjppoJYQ12hyIOk52GlxLjn4
::CERT#jgFA51EYsd4y7zlXJKivjqavynbaolOTuMp07SCBdUvCSfFfHu0CbD5S5PBPoL32
::CERT#4AxgUQNJ1cFRt+PW/fdZ9Uq2N+lu7qjImB0gnbgBw8lVVBdQQPRAh9xkGykhBBE8
::CERT#bXPd2B7X2atggsjUOzPDM9hKc51MsbyO46mHDwvww14FCIbcEmJDdfxLnHLBFD++
::CERT#217Q23Q/iamMVw56cOO9N48Z/VwJCYst4SlR7skhW3dqLg==
::CERT#-----END CERTIFICATE-----
