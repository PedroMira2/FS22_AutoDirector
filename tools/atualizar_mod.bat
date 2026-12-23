@echo off
chcp 65001 >nul
setlocal enabledelayedexpansion

set "REPO=PedroMira2/FS22_AutoDirector"
set "ASSET_NAME=FS22_AutoDirector.zip"

REM Use passed mods dir if re-launched elevated, otherwise auto-detect
if not "%~1"=="" (
    set "MODS_DIR=%~1"
) else (
    set "MODS_DIR=%USERPROFILE%\Documents\My Games\FarmingSimulator2022\mods"
    if not exist "!MODS_DIR!" (
        if exist "%USERPROFILE%\OneDrive\Documentos\My Games\FarmingSimulator2022\mods" (
            set "MODS_DIR=%USERPROFILE%\OneDrive\Documentos\My Games\FarmingSimulator2022\mods"
        ) else if exist "%USERPROFILE%\OneDrive\Documents\My Games\FarmingSimulator2022\mods" (
            set "MODS_DIR=%USERPROFILE%\OneDrive\Documents\My Games\FarmingSimulator2022\mods"
        ) else (
            mkdir "!MODS_DIR!" >nul 2>&1
        )
    )
)

REM Check write permission; if blocked, automatically request Admin (UAC prompt)
echo test>"%MODS_DIR%\.__ad_write_test" 2>nul
if errorlevel 1 (
    echo Solicitando permissao de Administrador automaticamente...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -ArgumentList '\"%MODS_DIR%\"' -Verb RunAs"
    exit /b
) else (
    del "%MODS_DIR%\.__ad_write_test" >nul 2>&1
)

echo ========================================================
echo   FS22_AutoDirector - Atualizador 1-Clique (GitHub)
echo ========================================================
echo Pasta de mods: "%MODS_DIR%"
echo.

powershell -NoProfile -ExecutionPolicy Bypass -Command ^
    "$ProgressPreference = 'SilentlyContinue';" ^
    "$headers = @{ 'User-Agent' = 'FS22_AutoDirector_Updater' };" ^
    "if ($env:GITHUB_TOKEN) { $headers['Authorization'] = 'Bearer ' + $env:GITHUB_TOKEN };" ^
    "$api = 'https://api.github.com/repos/%REPO%/releases/latest';" ^
    "try { $rel = Invoke-RestMethod -Uri $api -Headers $headers } catch { Write-Host 'ERRO: Nao foi possivel consultar o GitHub (se o repo for privado, defina GITHUB_TOKEN).' -ForegroundColor Red; exit 1 };" ^
    "$asset = $rel.assets | Where-Object { $_.name -eq '%ASSET_NAME%' } | Select-Object -First 1;" ^
    "if (-not $asset) { Write-Host 'ERRO: Arquivo %ASSET_NAME% nao encontrado na release.' -ForegroundColor Red; exit 1 };" ^
    "$dest = Join-Path '%MODS_DIR%' '%ASSET_NAME%';" ^
    "Write-Host ('Baixando ' + $rel.tag_name + '...');" ^
    "$dlHeaders = @{ 'User-Agent' = 'FS22_AutoDirector_Updater'; 'Accept' = 'application/octet-stream' };" ^
    "if ($env:GITHUB_TOKEN) { $dlHeaders['Authorization'] = 'Bearer ' + $env:GITHUB_TOKEN };" ^
    "Invoke-WebRequest -Uri $asset.url -Headers $dlHeaders -OutFile $dest;" ^
    "Write-Host ('Atualizado com sucesso para ' + $rel.tag_name + ' em: ' + $dest) -ForegroundColor Green;"

echo.
pause
