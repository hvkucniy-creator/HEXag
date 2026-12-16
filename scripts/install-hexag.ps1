[CmdletBinding()]
param(
    [switch]$NoLaunch
)

$ErrorActionPreference = "Stop"

# Support running both from the repository (scripts\install-hexag.ps1) and from an extracted Release zip.
$scriptDir = $PSScriptRoot
$repoRoot = Split-Path -Parent $scriptDir

$builtExe = @(
    (Join-Path $scriptDir "hex.exe"),
    (Join-Path $repoRoot "target\release\hex.exe")
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1

if (-not $builtExe) {
    throw "hex.exe not found next to install-hexag.ps1 or in target\release\hex.exe. Run 'cargo build --release --bin hex' first."
}

$hexRoot = Join-Path $env:APPDATA "hex"
$versionName = "3.8.1-antigravity"
$targetDir = Join-Path $hexRoot "versions\$versionName"

# Stop running Hex instance if any.
Get-Process -Name "hex" -ErrorAction SilentlyContinue | ForEach-Object {
    Write-Host "Stopping running hex.exe (PID $($_.Id))..."
    Stop-Process -Id $_.Id -Force
}
Start-Sleep -Milliseconds 400

New-Item -ItemType Directory -Force -Path $targetDir | Out-Null
Copy-Item -LiteralPath $builtExe -Destination (Join-Path $targetDir "hex.exe") -Force

# Reuse hex.com console shim from the release folder or any existing version if present.
$existingCom = @(
    (Join-Path $scriptDir "hex.com")
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $existingCom) {
    $foundCom = Get-ChildItem -Path (Join-Path $hexRoot "versions") -Recurse -Filter "hex.com" -ErrorAction SilentlyContinue |
        Where-Object { $_.DirectoryName -ne $targetDir } |
        Select-Object -First 1
    if ($foundCom) { $existingCom = $foundCom.FullName }
}
if ($existingCom) {
    Copy-Item -LiteralPath $existingCom -Destination (Join-Path $targetDir "hex.com") -Force
}

Set-Content -LiteralPath (Join-Path $hexRoot "current-version") -Value $versionName -NoNewline -Encoding ASCII

# Point Start Menu shortcut to the installed HEXag build.
$targetExe = Join-Path $targetDir "hex.exe"
$startMenuLnk = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Hex.lnk"
if (Test-Path -LiteralPath $startMenuLnk) {
    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($startMenuLnk)
    $shortcut.TargetPath = $targetExe
    $shortcut.WorkingDirectory = $targetDir
    $shortcut.Save()
    Write-Host "Updated Start Menu shortcut -> $targetExe"
}

# Sync Antigravity sidecar bridge.
$sidecarSrc = @(
    (Join-Path $scriptDir "sidecar\hex-bridge"),
    (Join-Path $repoRoot "sidecar\hex-bridge")
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
$sidecarDst = Join-Path $env:USERPROFILE ".gemini\config\sidecars\hex-bridge"
if ($sidecarSrc) {
    New-Item -ItemType Directory -Force -Path $sidecarDst | Out-Null
    Copy-Item -Path (Join-Path $sidecarSrc "*") -Destination $sidecarDst -Force
    Write-Host "Installed Antigravity sidecar -> $sidecarDst"
}

# Enable hex-bridge in ~/.gemini/config/config.json.
$geminiCfgDir = Join-Path $env:USERPROFILE ".gemini\config"
$geminiCfgPath = Join-Path $geminiCfgDir "config.json"
if (Test-Path -LiteralPath $geminiCfgPath) {
    $cfg = Get-Content -LiteralPath $geminiCfgPath -Raw | ConvertFrom-Json
    if (-not $cfg.PSObject.Properties["sidecars"]) {
        $cfg | Add-Member -NotePropertyName "sidecars" -NotePropertyValue ([pscustomobject]@{})
    }
    if ($cfg.sidecars.PSObject.Properties["hex-bridge"]) {
        $cfg.sidecars."hex-bridge".enabled = $true
    } else {
        $cfg.sidecars | Add-Member -NotePropertyName "hex-bridge" -NotePropertyValue ([pscustomobject]@{ enabled = $true })
    }
    $cfg | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $geminiCfgPath -Encoding UTF8
    Write-Host "Enabled hex-bridge in $geminiCfgPath"
}

# Sync hex-annotate skill for Antigravity.
$skillSrc = @(
    (Join-Path $scriptDir "skills\hex-annotate\SKILL.md"),
    (Join-Path $repoRoot "skills\hex-annotate\SKILL.md")
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
$skillDstDir = Join-Path $env:USERPROFILE ".gemini\config\skills\hex-annotate"
if ($skillSrc) {
    New-Item -ItemType Directory -Force -Path $skillDstDir | Out-Null
    Copy-Item -LiteralPath $skillSrc -Destination (Join-Path $skillDstDir "SKILL.md") -Force
    Write-Host "Installed hex-annotate skill -> $skillDstDir"
}

Write-Host "Installed HEXag ($versionName) to $targetDir"

if (-not $NoLaunch) {
    Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
        CommandLine      = "`"$targetExe`" app --hidden"
        CurrentDirectory = $targetDir
    } | Out-Null
    Write-Host "Launched $targetExe"
}
