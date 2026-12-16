[CmdletBinding()]
param(
    [string]$Version = "3.8.1-antigravity",
    [ValidateSet("x64", "arm64")] [string]$Arch = "x64",
    [string]$Executable = "",
    [string]$Console = "",
    [string]$OutDir = ""
)

$ErrorActionPreference = "Stop"

$repo = Split-Path -Parent $PSScriptRoot
if (-not $Executable) { $Executable = Join-Path $repo "target\release\hex.exe" }
if (-not (Test-Path -LiteralPath $Executable)) {
    throw "hex.exe not found at $Executable. Run 'cargo build --release --bin hex' first."
}
$Executable = (Resolve-Path -LiteralPath $Executable).Path

if (-not $Console) {
    $foundCom = Get-ChildItem -Path (Join-Path $env:APPDATA "hex\versions") -Recurse -Filter "hex.com" -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($foundCom) { $Console = $foundCom.FullName }
}

if (-not $OutDir) { $OutDir = Join-Path $repo "dist" }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path

$iscc = @(
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
    (Get-Command ISCC.exe -ErrorAction SilentlyContinue | ForEach-Object Source)
) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1

if (-not $iscc) {
    throw "Inno Setup 6 (ISCC.exe) not found. Install via: winget install JRSoftware.InnoSetup"
}

$issFile = Join-Path $repo "packaging\windows\hexag.iss"
$args = @(
    "/DAppVersion=$Version",
    "/DArch=$Arch",
    "/DExecutable=$Executable",
    "/DOutputDir=$OutDir"
)
if ($Console -and (Test-Path -LiteralPath $Console)) {
    $args += "/DConsole=$((Resolve-Path -LiteralPath $Console).Path)"
}
$args += $issFile

Write-Host "Compiling HEXag installer with $iscc..."
& $iscc @args
if ($LASTEXITCODE -ne 0) {
    throw "ISCC failed with exit code $LASTEXITCODE"
}

$outExe = Join-Path $OutDir "HEXagSetup-$Version-windows-$Arch.exe"
if (-not (Test-Path -LiteralPath $outExe)) {
    throw "Expected output not found at $outExe"
}
$sizeMb = [math]::Round((Get-Item -LiteralPath $outExe).Length / 1MB, 2)
Write-Host "Built installer: $outExe ($sizeMb MB)"
