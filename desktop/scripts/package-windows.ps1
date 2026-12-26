# Build the Windows 11 desktop package with PyInstaller and (when available) Inno Setup.
# Outputs: desktop\dist\windows\Windwake\Windwake.exe, Windwake-windows-x64.zip,
#          optional Windwake-Setup-<version>.exe, SHA256SUMS.txt
param(
    [string]$Version = $(if ($env:VERSION) { $env:VERSION } else { "0.2.0" }),
    [switch]$SkipInstaller
)
$ErrorActionPreference = "Stop"
$Desktop = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$Root = (Resolve-Path (Join-Path $Desktop "..")).Path
$Build = Join-Path $Desktop "build\windows"
$Dist = Join-Path $Desktop "dist\windows"
$Python = if ($env:PYTHON) { $env:PYTHON } else { "python" }

# Hash with .NET directly (streaming, explicit disposal) so packaging does not depend
# on Get-FileHash, which is unavailable in some Windows PowerShell 5.1 environments.
function Get-PortableSha256 {
    param([string]$FilePath)
    $stream = [System.IO.File]::OpenRead($FilePath)
    try {
        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        try {
            $digest = $sha256.ComputeHash($stream)
        } finally {
            $sha256.Dispose()
        }
    } finally {
        $stream.Dispose()
    }
    return ([System.BitConverter]::ToString($digest).Replace("-", "").ToLowerInvariant())
}

if (Test-Path $Build) { Remove-Item -Recurse -Force $Build }
if (Test-Path $Dist) { Remove-Item -Recurse -Force $Dist }
New-Item -ItemType Directory -Force -Path $Build, $Dist | Out-Null

Write-Host "Building Windwake $Version with PyInstaller"
$entry = Join-Path $Desktop "windwake_desktop\__main__.py"
$assets = Join-Path $Desktop "assets"
& $Python -m PyInstaller --noconfirm --clean --windowed --name Windwake `
    --distpath $Dist --workpath (Join-Path $Build "work") --specpath $Build `
    --paths $Desktop `
    --add-data "$assets;assets" `
    --collect-all uiautomation --collect-all comtypes `
    --hidden-import windwake_desktop --hidden-import windwake_desktop.cli --hidden-import windwake_desktop.ui.app `
    $entry
if ($LASTEXITCODE -ne 0) { throw "PyInstaller failed with exit code $LASTEXITCODE" }

$AppDir = Join-Path $Dist "Windwake"
if (-not (Test-Path (Join-Path $AppDir "Windwake.exe"))) { throw "PyInstaller did not produce Windwake.exe" }
Copy-Item (Join-Path $Desktop "README.md") (Join-Path $AppDir "README.md") -Force
$license = Join-Path $Root "LICENSE"
if (Test-Path $license) { Copy-Item $license (Join-Path $AppDir "LICENSE") -Force }

Write-Host "Creating Windwake-windows-x64.zip"
$zip = Join-Path $Dist "Windwake-windows-x64.zip"
Compress-Archive -Path $AppDir -DestinationPath $zip -CompressionLevel Optimal

# Verify the archive layout (PyInstaller onedir folder + README/LICENSE) before packaging.
# Extract with the .NET ZipFile API into a fresh directory: Windows PowerShell 5.1's
# Expand-Archive -Force calls a 3-argument ExtractToDirectory overload that is unavailable
# on .NET Framework. The 2-argument overload works on both Windows PowerShell and PowerShell 7.
$verifyDir = Join-Path $Build ("zip-check-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $verifyDir | Out-Null
try {
    if (-not ("System.IO.Compression.ZipFile" -as [type])) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
    }
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, $verifyDir)
    foreach ($relative in @("Windwake\Windwake.exe", "Windwake\README.md", "Windwake\LICENSE")) {
        if (-not (Test-Path -LiteralPath (Join-Path $verifyDir $relative) -PathType Leaf)) {
            throw "Windwake-windows-x64.zip is missing $relative"
        }
    }
} finally {
    Remove-Item -Recurse -Force $verifyDir -ErrorAction SilentlyContinue
}

$Iscc = $null
$cmd = Get-Command ISCC.exe -ErrorAction SilentlyContinue
if ($cmd) { $Iscc = $cmd.Source }
elseif (Test-Path "C:\Program Files (x86)\Inno Setup 6\ISCC.exe") { $Iscc = "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" }

if ($Iscc -and -not $SkipInstaller) {
    Write-Host "Building Inno Setup installer with $Iscc"
    $iss = Join-Path $Build "windwake.iss"
    $template = @'
#define MyAppName "Windwake"
#define MyAppVersion "__VERSION__"
[Setup]
AppId={{7B3C0B2E-6F4E-4A0E-9D1D-3C5B8E9A7F11}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher=NullKindLabs
DefaultDirName={localappdata}\Programs\Windwake
DefaultGroupName=Windwake
PrivilegesRequired=lowest
OutputDir=__DIST__
OutputBaseFilename=Windwake-Setup-{#MyAppVersion}
Compression=lzma2
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
UninstallDisplayIcon={app}\Windwake.exe
[Files]
Source: "__DIST__\Windwake\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion
[Icons]
Name: "{group}\Windwake"; Filename: "{app}\Windwake.exe"
Name: "{group}\Uninstall Windwake"; Filename: "{uninstallexe}"
[Run]
Filename: "{app}\Windwake.exe"; Description: "Start Windwake"; Flags: nowait postinstall skipifsilent
'@
    $template = $template.Replace("__VERSION__", $Version).Replace("__DIST__", $Dist)
    Set-Content -Path $iss -Value $template -Encoding UTF8
    & $Iscc $iss
    if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed with exit code $LASTEXITCODE" }
} else {
    Write-Host "Inno Setup not found (or -SkipInstaller); skipping installer."
}

Write-Host "Writing SHA256SUMS.txt"
$sums = @()
Get-ChildItem -Path $Dist -File | Where-Object { $_.Name -ne "SHA256SUMS.txt" } | Sort-Object Name | ForEach-Object {
    $hash = Get-PortableSha256 -FilePath $_.FullName
    $sums += "$hash  $($_.Name)"
}
Set-Content -Path (Join-Path $Dist "SHA256SUMS.txt") -Value $sums -Encoding ASCII
Write-Host "Packaged:"
Get-ChildItem -Path $Dist | Format-Table Name, Length
