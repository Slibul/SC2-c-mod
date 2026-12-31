param(
    [string]$GameRoot = ""
)

$ErrorActionPreference = "Stop"
$ProjectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path

# Auto-detect ShadowCorridor2 Steam install directory when -GameRoot is omitted
if ([string]::IsNullOrWhiteSpace($GameRoot)) {
    $candidates = New-Object System.Collections.Generic.List[string]
    foreach ($p in @(
        "D:\SteamLibrary\steamapps\common\ShadowCorridor2",
        "C:\Program Files (x86)\Steam\steamapps\common\ShadowCorridor2",
        "E:\SteamLibrary\steamapps\common\ShadowCorridor2",
        "F:\SteamLibrary\steamapps\common\ShadowCorridor2"
    )) { $candidates.Add($p) }

    foreach ($vdf in @(
        "C:\Program Files (x86)\Steam\steamapps\libraryfolders.vdf",
        "C:\Program Files\Steam\steamapps\libraryfolders.vdf"
    )) {
        if (Test-Path $vdf) {
            foreach ($line in (Get-Content -Path $vdf -ErrorAction SilentlyContinue)) {
                if ($line -match '"path"\s+"([^"]+)"') {
                    $lib = $Matches[1].Replace('\\', '\')
                    $candidates.Add((Join-Path $lib "steamapps\common\ShadowCorridor2"))
                }
            }
        }
    }

    foreach ($cand in $candidates) {
        if ((Test-Path (Join-Path $cand "ShadowCorridor2\Binaries\Win64\UE4SS.dll")) -or
            (Test-Path (Join-Path $cand "ShadowCorridor2\Binaries\Win64\ue4ss\UE4SS.dll")) -or
            (Test-Path (Join-Path $cand "ShadowCorridor2\Binaries\Win64\ShadowCorridor2-Win64-Shipping.exe"))) {
            $GameRoot = $cand
            break
        }
    }
    if ([string]::IsNullOrWhiteSpace($GameRoot)) {
        $GameRoot = "D:\SteamLibrary\steamapps\common\ShadowCorridor2"
    }
}

$Win64Dir = Join-Path $GameRoot "ShadowCorridor2\Binaries\Win64"
$FlatModsDir = Join-Path $Win64Dir "Mods"
$NestedModsDir = Join-Path $Win64Dir "ue4ss\Mods"

# Detect active UE4SS v4.0.0 layout (flat Win64\UE4SS.dll vs official Win64\ue4ss\UE4SS.dll)
if (Test-Path (Join-Path $Win64Dir "UE4SS.dll")) {
    $ActiveModsDir = $FlatModsDir
    $InactiveModsDir = $NestedModsDir
} elseif (Test-Path (Join-Path $Win64Dir "ue4ss\UE4SS.dll")) {
    $ActiveModsDir = $NestedModsDir
    $InactiveModsDir = $FlatModsDir
} elseif (Test-Path $FlatModsDir) {
    $ActiveModsDir = $FlatModsDir
    $InactiveModsDir = $NestedModsDir
} elseif (Test-Path $NestedModsDir) {
    $ActiveModsDir = $NestedModsDir
    $InactiveModsDir = $FlatModsDir
} else {
    throw "UE4SS v4.0.0 not found under: $Win64Dir (Run SC2_CustomMarathonMod_v2.2.1_Setup.exe to auto-install UE4SS v4.0.0)"
}

$LuaSrc = Join-Path $ProjectRoot "Mods\SC2_CustomMarathonMod"
$NativeSrc = Join-Path $ProjectRoot "Mods\SC2_LobbyNative"
$LuaDest = Join-Path $ActiveModsDir "SC2_CustomMarathonMod"
$NativeDest = Join-Path $ActiveModsDir "SC2_LobbyNative"
$ModsTxt = Join-Path $ActiveModsDir "mods.txt"

# Clean up any legacy incompatible UE5.4 pak or duplicate in the inactive UE4SS Mods directory
foreach ($pakRel in @("ShadowCorridor2\Content\Paks\SC2_CustomMarathon_P.pak", "ShadowCorridor2\Content\Paks\~mods\SC2_CustomMarathon_P.pak")) {
    $LegacyPak = Join-Path $GameRoot $pakRel
    if (Test-Path $LegacyPak) {
        Remove-Item -Path $LegacyPak -Force
        Write-Host "[OK] Removed legacy UE5.4 Pak: $LegacyPak" -ForegroundColor Yellow
    }
}
if (Test-Path $InactiveModsDir) {
    foreach ($dupName in @("SC2_CustomMarathonMod", "SC2_LobbyNative")) {
        $dupPath = Join-Path $InactiveModsDir $dupName
        if (Test-Path $dupPath) {
            Remove-Item -Path $dupPath -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "[OK] Removed inactive duplicate: $dupPath" -ForegroundColor Yellow
        }
    }
    $InactiveModsTxt = Join-Path $InactiveModsDir "mods.txt"
    if (Test-Path $InactiveModsTxt) {
        $cleaned = Get-Content -Path $InactiveModsTxt | Where-Object { $_ -notmatch '^\s*(SC2_CustomMarathonMod|SC2_LobbyNative)\s*:' }
        Set-Content -Path $InactiveModsTxt -Value $cleaned -Encoding UTF8
    }
}

New-Item -ItemType Directory -Force -Path $ActiveModsDir | Out-Null

# Preserve existing Data\ saves on update
$SavedData = $null
$ExistingDataDir = Join-Path $LuaDest "Data"
if (Test-Path $ExistingDataDir) {
    $TempBackup = Join-Path $env:TEMP ("SC2_CM_DataBackup_" + [Guid]::NewGuid().ToString("N"))
    Copy-Item -Path $ExistingDataDir -Destination $TempBackup -Recurse -Force
    $SavedData = $TempBackup
}

if (Test-Path $LuaDest) {
    Remove-Item -Path $LuaDest -Recurse -Force
}
Copy-Item -Path $LuaSrc -Destination $LuaDest -Recurse -Force

if ($SavedData) {
    Copy-Item -Path $SavedData -Destination (Join-Path $LuaDest "Data") -Recurse -Force
    Remove-Item -Path $SavedData -Recurse -Force
    Write-Host "[OK] Preserved existing Data\ config/suspend/records" -ForegroundColor Cyan
}
Write-Host "[OK] Installed Lua Mod -> $LuaDest" -ForegroundColor Green

# Install SC2_LobbyNative C++ helper DLL (Mods\SC2_LobbyNative\dlls\main.dll)
$NativeDllSrc = Join-Path $NativeSrc "dlls\main.dll"
if (Test-Path $NativeDllSrc) {
    $NativeDllDestDir = Join-Path $NativeDest "dlls"
    New-Item -ItemType Directory -Force -Path $NativeDllDestDir | Out-Null
    $NativeDllDest = Join-Path $NativeDllDestDir "main.dll"
    $NativeDllOld  = Join-Path $NativeDllDestDir "main.dll.old"
    if (Test-Path $NativeDllOld) {
        Remove-Item -Path $NativeDllOld -Force -ErrorAction SilentlyContinue
    }
    try {
        Copy-Item -Path $NativeDllSrc -Destination $NativeDllDest -Force -ErrorAction Stop
        Write-Host "[OK] Installed Native C++ Helper -> $NativeDllDest" -ForegroundColor Green
    } catch {
        if (Test-Path $NativeDllDest) {
            Move-Item -Path $NativeDllDest -Destination $NativeDllOld -Force
        }
        Copy-Item -Path $NativeDllSrc -Destination $NativeDllDest -Force
        Write-Host "[OK] Staged Native C++ Helper -> $NativeDllDest (game running; restart game to load new DLL)" -ForegroundColor Yellow
    }
} else {
    Write-Host "[WARN] Native helper DLL not found at $NativeDllSrc (skipping)" -ForegroundColor Yellow
}

# Register SC2_LobbyNative : 1 and SC2_CustomMarathonMod : 1 in active mods.txt (before Keybinds : 1)
if (Test-Path $ModsTxt) {
    $lines = Get-Content -Path $ModsTxt
    $ensureOrder = @("SC2_LobbyNative", "SC2_CustomMarathonMod")
    foreach ($modName in $ensureOrder) {
        $hasEntry = $lines | Where-Object { $_ -match "^\s*$modName\s*:" }
        if (-not $hasEntry) {
            $newLines = New-Object System.Collections.Generic.List[string]
            $inserted = $false
            foreach ($line in $lines) {
                if (-not $inserted -and ($line -match '^\s*SC2_CustomMarathonMod\s*:' -or $line -match '^\s*Keybinds\s*:')) {
                    $newLines.Add("$modName : 1")
                    $inserted = $true
                }
                $newLines.Add($line)
            }
            if (-not $inserted) {
                $newLines.Add("$modName : 1")
            }
            $lines = $newLines.ToArray()
            Write-Host "[OK] Registered $modName : 1 in $ModsTxt" -ForegroundColor Green
        } else {
            $lines = $lines | ForEach-Object {
                if ($_ -match "^\s*$modName\s*:") { "$modName : 1" } else { $_ }
            }
            Write-Host "[OK] Verified $modName : 1 in $ModsTxt" -ForegroundColor Green
        }
    }
    Set-Content -Path $ModsTxt -Value $lines -Encoding UTF8
}

Write-Host "`nSC2 Custom Marathon Mod v2.1.0 + SC2_LobbyNative (UE 5.8) installed." -ForegroundColor Cyan
