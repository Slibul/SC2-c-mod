param(
    [string]$GameRoot = ""
)

$ErrorActionPreference = "Stop"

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
        if (Test-Path (Join-Path $cand "ShadowCorridor2\Binaries\Win64")) {
            $GameRoot = $cand
            break
        }
    }
    if ([string]::IsNullOrWhiteSpace($GameRoot)) {
        $GameRoot = "D:\SteamLibrary\steamapps\common\ShadowCorridor2"
    }
}

foreach ($pakRel in @("ShadowCorridor2\Content\Paks\SC2_CustomMarathon_P.pak", "ShadowCorridor2\Content\Paks\~mods\SC2_CustomMarathon_P.pak")) {
    $LegacyPak = Join-Path $GameRoot $pakRel
    if (Test-Path $LegacyPak) {
        Remove-Item -Path $LegacyPak -Force
        Write-Host "[OK] Removed Pak: $LegacyPak" -ForegroundColor Green
    }
}

foreach ($rel in @("ShadowCorridor2\Binaries\Win64\Mods", "ShadowCorridor2\Binaries\Win64\ue4ss\Mods")) {
    $modsDir = Join-Path $GameRoot $rel
    foreach ($modName in @("SC2_CustomMarathonMod", "SC2_LobbyNative")) {
        $dest = Join-Path $modsDir $modName
        if (Test-Path $dest) {
            Remove-Item -Path $dest -Recurse -Force
            Write-Host "[OK] Removed $modName -> $dest" -ForegroundColor Green
        }
    }
    $modsTxt = Join-Path $modsDir "mods.txt"
    if (Test-Path $modsTxt) {
        $lines = Get-Content -Path $modsTxt | Where-Object { $_ -notmatch '^\s*(SC2_CustomMarathonMod|SC2_LobbyNative)\s*:' }
        Set-Content -Path $modsTxt -Value $lines -Encoding UTF8
        Write-Host "[OK] Cleaned $modsTxt" -ForegroundColor Green
    }
}

Write-Host "SC2 Custom Marathon Mod + SC2_LobbyNative uninstalled cleanly." -ForegroundColor Cyan
