param(
    [string]$Version = "2.2.0",
    [string]$OutDir = ""
)

$ErrorActionPreference = "Stop"
$InstallerDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectRoot  = Split-Path -Parent $InstallerDir
if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path $ProjectRoot "dist"
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$Csc = "C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path $Csc)) {
    throw "csc.exe not found at $Csc"
}

$TempDir = Join-Path $env:TEMP ("SC2_InstallerBuild_" + [Guid]::NewGuid().ToString("N"))
$StageDir = Join-Path $TempDir "payload"
$ZipPath  = Join-Path $TempDir "SC2ModPayload.zip"
New-Item -ItemType Directory -Force -Path $StageDir | Out-Null

try {
    # Stage ONLY clean runtime mod files (exclude Data\ and dev source/def files from payload zip)
    $LuaSrc = Join-Path $ProjectRoot "Mods\SC2_CustomMarathonMod"
    $LuaStage = Join-Path $StageDir "SC2_CustomMarathonMod"
    New-Item -ItemType Directory -Force -Path (Join-Path $LuaStage "Scripts") | Out-Null
    Copy-Item -Path (Join-Path $LuaSrc "enabled.txt") -Destination (Join-Path $LuaStage "enabled.txt") -Force
    Copy-Item -Path (Join-Path $LuaSrc "Scripts\*.lua") -Destination (Join-Path $LuaStage "Scripts") -Force

    $NativeDllSrc = Join-Path $ProjectRoot "Mods\SC2_LobbyNative\dlls\main.dll"
    if (-not (Test-Path $NativeDllSrc)) {
        throw "SC2_LobbyNative main.dll not found at $NativeDllSrc"
    }
    $NativeStage = Join-Path $StageDir "SC2_LobbyNative\dlls"
    New-Item -ItemType Directory -Force -Path $NativeStage | Out-Null
    Copy-Item -Path $NativeDllSrc -Destination (Join-Path $NativeStage "main.dll") -Force

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory($StageDir, $ZipPath, [System.IO.Compression.CompressionLevel]::Optimal, $false)

    $OutExe = Join-Path $OutDir ("SC2_CustomMarathonMod_v{0}_Setup.exe" -f $Version)
    $CsFile = Join-Path $InstallerDir "SC2ModInstaller.cs"

    $cscArgs = @(
        "/nologo",
        "/target:winexe",
        "/platform:anycpu",
        "/optimize+",
        "/out:$OutExe",
        "/resource:$ZipPath,SC2ModPayload.zip",
        "/reference:System.dll",
        "/reference:System.Drawing.dll",
        "/reference:System.Windows.Forms.dll",
        "/reference:System.IO.Compression.dll",
        "/reference:System.IO.Compression.FileSystem.dll",
        $CsFile
    )

    Write-Host "[1/2] Compiling $OutExe..." -ForegroundColor Cyan
    & $Csc @cscArgs
    if ($LASTEXITCODE -ne 0) {
        throw "csc.exe compilation failed (exit $LASTEXITCODE)"
    }

    $fi = Get-Item $OutExe
    Write-Host ("[OK] Built standalone installer: {0} ({1:N0} bytes)" -f $fi.FullName, $fi.Length) -ForegroundColor Green
} finally {
    if (Test-Path $TempDir) {
        Remove-Item -Path $TempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
