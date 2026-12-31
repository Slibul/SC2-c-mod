-- =============================================================================
-- security_shield.lua — Save-Wipe + Input-Hijack + PC/Account Protection Shield
-- Shadow Corridor 2 (UE 5.8.3) — Purely Defensive (Host + Guest)
--
-- Scope:
--   - Save deletion / wipe / reset / blank-overwrite protection & GVAS backups
--   - Player input / control hijack protection (Host & Guest cannot lock, spoof,
--     or drive another player's movement, camera, actions, items, or UI input)
--   - PC/Client direct threats: LaunchURL, ExecuteConsoleCommand, ConsoleCommand,
--     ServerExec, QuitGame, QuitEditor
--   - Account/Save tampering: Achievements, Clear/Record writes, KeyConfig, StorySave
--   - Excluded by design (0% false positives): Radio, TextChat, Magatama autosaves,
--     normal gameplay RPCs, map travel / lobby leave / session kick functions.
-- =============================================================================

local M = {}

local Ctx = nil
local LEVEL_TITLE = 0

local BLOCKED_FN_NAME = "__SC2_SHIELD_BLOCKED__"
local BLOCKED_SLOT_NAME = "__SC2_SHIELD_BLOCKED_SLOT__"
local MAX_SNAPSHOTS = 10
local BACKUP_THROTTLE_SEC = 10.0
local ALERT_THROTTLE_SEC = 3.0

local SAVE_FILES = {
    { name = "ShadowCorridor2_1.sav",             minSize = 512 },
    { name = "ShadowCorridor2_2.sav",             minSize = 512 },
    { name = "ShadowCorridor2_3.sav",             minSize = 512 },
    { name = "SystemData_1.sav",                  minSize = 512 },
    { name = "ShadowCorridor2_1_Leaderboard.sav", minSize = 128 },
    { name = "ShadowCorridor2_2_Leaderboard.sav", minSize = 128 },
    { name = "ShadowCorridor2_3_Leaderboard.sav", minSize = 128 },
}

local State = {
    initialized = false,
    saveDir = nil,
    backupDir = nil,
    backupDirReady = false,
    lastBackupClock = -999.0,
    lastFileHashes = {},
    lastFileSizes = {},
    totalBackups = 0,

    -- Balanced pre/post RPC call-depth stack (Layer 2 -> Layer 3 handoff)
    inRemoteRpcDepth = 0,
    depthStack = {},
    lastDepthPushClock = 0.0,
    currentRpcFnLower = "",
    currentRpcDir = "",
    currentRpcBlocked = false,

    -- Emergency save-freeze window (armed if ClearData / ResetStory fires outside Solo Title)
    saveFreezeUntil = 0.0,

    -- Host-side quarantine for remote Guests who attempt save-wipe exploits
    quarantinedGuests = {}, -- [pcAddr] = { name, reason, at, count }

    -- Stats & alert throttling
    blockedCount = 0,
    lastAlertByKey = {},
    recentBlocks = {},      -- latest 12 blocked command entries for F1 panel inspection
    blockLogPath = nil,     -- Data\security_blocks.log (persistent history)
}

-- =============================================================================
-- Save-Wipe-Only Policy Tables (lowercase keys)
-- =============================================================================

-- Functions strictly related to save wipe, account/key tampering, PC RCE/URL/quit, or RPC reflection
-- (Map travel / lobby leave intentionally NOT blocked so Host transitions & kicks stay intact)
local BLOCKED_WIPE_FN_EXACT = {
    -- Direct UE Save Deletion / Blank-Slot Creation / Direct Engine Save Overwrite
    ["deletegameinslot"] = true,
    ["savegametoslot"] = true,
    ["asyncsavegametoslot"] = true,
    ["createsavegameobject"] = true,
    ["savegametoslotforlocalplayer"] = true,
    ["asyncsavegametoslotforlocalplayer"] = true,

    -- GameInstance Save Wipe / Story Reset / Account & Record & KeyConfig Tampering
    ["cleardata"] = true,
    ["resetstory_startprologue"] = true,
    ["resetstory"] = true,
    ["loadgameslot"] = true,
    ["loadsystamdata"] = true,
    ["savesystem"] = true,
    ["savegame"] = true,
    ["setclearlevel(debug)"] = true,
    ["set level clear data"] = true,
    ["set marason pause data"] = true,
    ["magatamacharengeover/savegame"] = true,
    ["marasonover_saveresult"] = true,
    ["unlockachivement"] = true,
    ["unlockachievement"] = true,
    ["writeachievementprogress"] = true,
    ["sc2_setkeymappingtosave"] = true,
    ["sc2_filterstorysave"] = true,
    ["sc2_applyusersettings"] = true,

    -- Player Input / Control / Camera / Item Hijack (Host & Guest Defense)
    ["disableinput"] = true,
    ["enableinput"] = true,
    ["setignoremoveinput"] = true,
    ["setignorelookinput"] = true,
    ["resetignoremoveinput"] = true,
    ["resetignorelookinput"] = true,
    ["resetignoreinputflags"] = true,
    ["clientignoremoveinput"] = true,
    ["clientignorelookinput"] = true,
    ["setcinematicmode"] = true,
    ["setshowmousecursor"] = true,
    ["setinputmode_uionly"] = true,
    ["setinputmode_uionlyex"] = true,
    ["setinputmode_gameonly"] = true,
    ["setinputmode_gameandui"] = true,
    ["setinputmode_gameanduiex"] = true,
    ["flushpressedkeys"] = true,
    ["addmovementinput"] = true,
    ["consumemovementinputvector"] = true,
    ["addcontrollerpitchinput"] = true,
    ["addcontrolleryawinput"] = true,
    ["addcontrollerrollinput"] = true,
    ["addpitchinput"] = true,
    ["addyawinput"] = true,
    ["addrollinput"] = true,
    ["setcontrolrotation"] = true,
    ["clientsetrotation"] = true,
    ["launchcharacter"] = true,
    ["jump"] = true,
    ["stopjumping"] = true,
    ["crouch"] = true,
    ["uncrouch"] = true,
    ["possess"] = true,
    ["unpossess"] = true,
    ["disablecontroll/stopcamelashake"] = true,
    ["switchcontrolltoui"] = true,
    ["lockinput"] = true,
    ["setblockingpause"] = true,
    ["disablecaltamap"] = true,
    ["disablecompas"] = true,
    ["bindplayer"] = true,
    ["allwaysoff"] = true,
    ["useitem"] = true,
    ["uselightitem"] = true,
    ["useitemaiming"] = true,
    ["subitem"] = true,
    ["replaceitem"] = true,
    ["drop overflow item"] = true,
    ["itembuttonhold"] = true,
    ["itemselect"] = true,
    ["switchiteminventry_currentto0"] = true,
    ["quickturn"] = true,
    ["setmanualcrouch"] = true,
    ["crouchchancel"] = true,
    ["interacthold"] = true,
    ["cliantinteractbrige"] = true,
    ["lookattarget"] = true,
    ["lookcompas"] = true,
    ["dance"] = true,
    ["cursorleft"] = true,
    ["cursorright"] = true,
    ["cursorup"] = true,
    ["cursordown"] = true,
    ["cursordeside"] = true,
    ["cursorcancel"] = true,
    ["disablemovement"] = true,
    ["setmovementmode"] = true,
    ["stopmovementimmediately"] = true,
    ["setactortickenabled"] = true,
    ["setcustomtimedilation"] = true,
    ["clearallmappings"] = true,
    ["removemappingcontext"] = true,
    ["injectinputforaction"] = true,
    ["injectinputvectorforaction"] = true,
    ["clearactionmappings"] = true,
    ["removeactionmapping"] = true,
    ["removeaxismapping"] = true,
    ["invertaxis"] = true,
    ["invertaxiskey"] = true,
    ["setmousesensitivity"] = true,
    ["setbind"] = true,

    -- PC / Client Direct Threats (0% false positive: never sent via gameplay RPC)
    ["executeconsolecommand"] = true,
    ["consolecommand"] = true,
    ["serverexec"] = true,
    ["launchurl"] = true,
    ["canlaunchurl"] = true,
    ["quitgame"] = true,
    ["quiteditor"] = true,

    -- Recursive RPC reflection (prevents Guest -> Host -> Vanilla Guest attack bounce)
    ["clientsc2call"] = true,
    ["serversc2call"] = true,
    ["serversc2callonallplayers"] = true,
    ["clientactoranimevent"] = true,
    ["sc2_callonserver"] = true,
}

-- Case-insensitive substring safety nets
local BLOCKED_WIPE_FN_SUBSTRINGS = {
    "deletegame", "deletesave", "cleardata", "wipesave", "resetsave",
    "resetstory", "savegametoslot", "setclearlevel",
    "unlockachiv", "unlockachiev",
    "inpactevt_", "inpaxisevt_", "inpkeyevt_",
    "setinputmode_", "ignoremoveinput", "ignorelookinput",
    "consolecommand", "launchurl", "quitgame", "quiteditor", "serverexec",
    "sc2_callshared", "sc2_callonplayer", "sc2_callonpawncopies",
}

-- Sensitive input/control/options properties that remote RPCs must NOT lock or tamper with
local BLOCKED_INPUT_MUT_PROPS = {
    ["bblockinput"] = "always",
    ["bignorelookinput"] = "always",
    ["bignoremoveinput"] = "always",
    ["ignorelookinput"] = "always",
    ["ignoremoveinput"] = "always",
    ["bshowmousecursor"] = "always",
    ["interactanditem/disablecontrolled"] = "always",
    ["option_keymapping"] = "always",
    ["option_control"] = "always",
    ["option_game"] = "always",
    ["option_sound"] = "always",
    ["option_graphic"] = "always",
    -- Allow Host to UNFREEZE ("false") on revive/release, but NEVER lock ("true") or allow Guests to touch!
    ["disablecontroll"] = "block_true_or_guest",
    ["lookmovable/disablecontrolled"] = "block_true_or_guest",
    ["playermobility"] = "allow_host_zero_only",
}

-- =============================================================================
-- Safe Helpers
-- =============================================================================

local function ToLuaStr(v)
    if v == nil then return "" end
    local tv = type(v)
    if tv == "string" then return v end
    if tv == "number" or tv == "boolean" then return tostring(v) end
    local s = ""
    local ok, res = pcall(function()
        if v.ToString then return v:ToString() end
        if v.get then
            local inner = v:get()
            if type(inner) == "string" then return inner end
            if inner and inner.ToString then return inner:ToString() end
            return tostring(inner or "")
        end
        return tostring(v)
    end)
    if ok and type(res) == "string" then s = res end
    return s
end

local function SafeIsValid(o)
    if Ctx and Ctx.SafeIsValid then return Ctx.SafeIsValid(o) end
    if o == nil then return false end
    local ok, res = pcall(function() return o:IsValid() end)
    return ok and (res == true)
end

local function SafeGetObj(param)
    if not param then return nil end
    local ok, obj = pcall(function() return param:get() end)
    if ok and SafeIsValid(obj) then return obj end
    return nil
end

local function SafeGetFullName(obj)
    if not SafeIsValid(obj) then return "" end
    local ok, fn = pcall(function() return obj:GetFullName() end)
    return (ok and type(fn) == "string") and fn or ""
end

local function SafeGetClassName(obj)
    if not SafeIsValid(obj) then return "" end
    local ok, cn = pcall(function()
        local cls = obj:GetClass()
        if SafeIsValid(cls) then return cls:GetFullName() end
        return ""
    end)
    return (ok and type(cn) == "string") and cn or ""
end

local function SafeGetAddr(obj)
    if not SafeIsValid(obj) then return 0 end
    local ok, a = pcall(function() return obj:GetAddress() end)
    return (ok and tonumber(a)) or 0
end

local function ReadHookTArrayElement(param, idx1)
    if not param then return nil end
    local ok, val = pcall(function()
        local arr = param:get()
        if not arr then return nil end
        if type(arr) == "table" then return arr[idx1] end
        local res = nil
        local k = 0
        arr:ForEach(function(_, elem)
            k = k + 1
            if k == idx1 then res = elem:get() end
        end)
        return res
    end)
    return ok and val or nil
end

local function NeutralizeObjParam(param)
    if not param then return false end
    local ok = false
    if type(CreateInvalidObject) == "function" then
        ok = pcall(function() param:set(CreateInvalidObject()) end)
    end
    if not ok then
        ok = pcall(function() param:set(nil) end)
    end
    return ok
end

local function NeutralizeNameParam(param)
    if not param then return false end
    local ok = pcall(function() param:set(FName(BLOCKED_FN_NAME)) end)
    if not ok then
        ok = pcall(function() param:set(FName("None")) end)
    end
    return ok
end

local function NeutralizeStrParam(param, replacement)
    if not param then return false end
    return pcall(function() param:set(replacement or "") end)
end

local function NeutralizeBoolParam(param, val)
    if not param then return false end
    return pcall(function() param:set(val == true) end)
end

local function GetPCDisplayName(pc)
    local name = "Unknown"
    if not SafeIsValid(pc) then return name end
    pcall(function()
        local ps = pc.PlayerState
        if SafeIsValid(ps) and ps.GetPlayerName then
            local n = ToLuaStr(ps:GetPlayerName())
            if n ~= "" then name = n end
        end
    end)
    return name
end

local function LogSec(fmt, ...)
    if Ctx and Ctx.LogAlways then
        Ctx.LogAlways("[SECURITY] " .. fmt, ...)
    else
        print(string.format("[SC2_CustomMarathonMod] [SECURITY] " .. fmt, ...))
    end
end

local function AlertUser(throttleKey, msg)
    local now = os.clock()
    local prev = State.lastAlertByKey[throttleKey] or -999.0
    if (now - prev) < ALERT_THROTTLE_SEC then return end
    State.lastAlertByKey[throttleKey] = now
    if Ctx and Ctx.Notify then
        Ctx.Notify(msg, 0)
    end
end

local function T(key, ...)
    if Ctx and Ctx.T then return Ctx.T(key, ...) end
    if select("#", ...) > 0 then
        local ok, s = pcall(string.format, key, ...)
        if ok then return s end
    end
    return key
end

local function GetCurrentLevelSafe()
    local lvl = nil
    pcall(function()
        local gi = Ctx and Ctx.GetGameInstance and Ctx.GetGameInstance() or nil
        if SafeIsValid(gi) then
            local v = tonumber(gi.CurrentLevel)
            if v ~= nil then lvl = v end
        end
    end)
    return lvl
end

local function IsMultiplayerSafe()
    local multi = false
    pcall(function()
        if Ctx and Ctx.IsMultiplayer then
            local gi = Ctx.GetGameInstance and Ctx.GetGameInstance() or nil
            multi = Ctx.IsMultiplayer(gi) == true
        end
    end)
    return multi
end

-- =============================================================================
-- Layer 1: Pure-Lua Binary Save Auto-Backup (Rolling 10 Snapshots + Latest Mirror)
-- =============================================================================

local function HashBytes(data)
    local len = #data
    local h1 = len
    local h2 = 2166136261
    local step = (len > 65536) and 4 or 1
    for i = 1, len, step do
        local b = data:byte(i)
        h1 = (h1 * 31 + b) & 0x7FFFFFFF
        h2 = ((h2 ~ b) * 16777619) & 0x7FFFFFFF
    end
    return string.format("%d:%08X:%08X", len, h1, h2)
end

local function ReadBinaryFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

local function WriteBinaryFile(path, data)
    local f = io.open(path, "wb")
    if not f then return false end
    local ok = f:write(data)
    f:close()
    return ok ~= nil
end

local function ResolveSaveDirs()
    if State.saveDir and State.backupDir then return true end
    local localAppData = os.getenv("LOCALAPPDATA")
    if not localAppData or localAppData == "" then
        local prof = os.getenv("USERPROFILE")
        if prof and prof ~= "" then
            localAppData = prof .. "\\AppData\\Local"
        end
    end
    if not localAppData or localAppData == "" then return false end
    State.saveDir = localAppData .. "\\ShadowCorridor2\\Saved\\SaveGames"
    State.backupDir = localAppData .. "\\ShadowCorridor2\\Saved\\SaveGames_ModBackup"
    return true
end

local function EnsureBackupDirOnce(allowMkdir)
    if State.backupDirReady then return true end
    if not ResolveSaveDirs() then return false end
    local manifestPath = State.backupDir .. "\\manifest.txt"
    local probe = io.open(manifestPath, "r")
    if probe then
        probe:close()
        State.backupDirReady = true
        return true
    end
    local testW = io.open(manifestPath, "a")
    if testW then
        testW:close()
        State.backupDirReady = true
        return true
    end
    if allowMkdir then
        pcall(function() os.execute('mkdir "' .. State.backupDir .. '" >nul 2>nul') end)
        local testW2 = io.open(manifestPath, "a")
        if testW2 then
            testW2:close()
            State.backupDirReady = true
            return true
        end
    end
    return false
end

local function ReadManifest()
    local list = {}
    if not State.backupDir then return list end
    local f = io.open(State.backupDir .. "\\manifest.txt", "r")
    if not f then return list end
    for line in f:lines() do
        local s = line:match("^%s*(.-)%s*$")
        if s and s ~= "" then
            list[#list + 1] = s
        end
    end
    f:close()
    return list
end

local function WriteManifest(list)
    if not State.backupDir then return end
    local f = io.open(State.backupDir .. "\\manifest.txt", "w")
    if not f then return end
    for i = 1, #list do
        f:write(list[i], "\n")
    end
    f:close()
end

local function DeleteSnapshotFiles(snapId)
    if not State.backupDir or not snapId or snapId == "" then return end
    for _, spec in ipairs(SAVE_FILES) do
        pcall(os.remove, State.backupDir .. "\\" .. snapId .. "__" .. spec.name)
    end
end

function M.BackupSaves(reason, forceRun)
    local ok, err = pcall(function()
        if not EnsureBackupDirOnce(forceRun == true) then return end
        local now = os.clock()
        if (not forceRun) and (now - State.lastBackupClock) < BACKUP_THROTTLE_SEC then
            return
        end
        if now < State.saveFreezeUntil then
            return
        end

        local pending = {}
        local anyChanged = false
        local inMulti = IsMultiplayerSafe()

        for _, spec in ipairs(SAVE_FILES) do
            local srcPath = State.saveDir .. "\\" .. spec.name
            local data = ReadBinaryFile(srcPath)
            if data and #data >= spec.minSize and data:sub(1, 4) == "GVAS" then
                local prevSize = State.lastFileSizes[spec.name] or 0
                if prevSize == 0 then
                    local existingMirror = ReadBinaryFile(State.backupDir .. "\\" .. spec.name)
                    if existingMirror and #existingMirror >= spec.minSize and existingMirror:sub(1, 4) == "GVAS" then
                        prevSize = #existingMirror
                        State.lastFileSizes[spec.name] = prevSize
                    end
                end
                local suspiciousShrink = ((prevSize >= 8192) and (#data < math.floor(prevSize * 0.35)))
                    or (inMulti and (prevSize >= 4096) and (#data < math.floor(prevSize * 0.25)))
                if not suspiciousShrink then
                    local h = HashBytes(data)
                    local mirrorPath = State.backupDir .. "\\" .. spec.name
                    local mirrorChanged = (State.lastFileHashes[spec.name] ~= h)
                    if mirrorChanged and State.lastFileHashes[spec.name] == nil then
                        local existingMirror = ReadBinaryFile(mirrorPath)
                        if existingMirror and HashBytes(existingMirror) == h then
                            State.lastFileHashes[spec.name] = h
                            State.lastFileSizes[spec.name] = #data
                            mirrorChanged = false
                        end
                    end
                    if mirrorChanged then
                        anyChanged = true
                    end
                    pending[#pending + 1] = {
                        name = spec.name,
                        data = data,
                        hash = h,
                    }
                else
                    LogSec("WARN: Refused to overwrite backup for %s (size dropped %d -> %d in MP!)", spec.name, prevSize, #data)
                end
            end
        end

        State.lastBackupClock = now
        if #pending == 0 then return end
        if not anyChanged then
            if forceRun then
                LogSec("Save backup verified (%s): %d valid saves unchanged (dir=%s)", tostring(reason), #pending, State.backupDir)
            end
            return
        end

        local snapId = os.date("%Y%m%d_%H%M%S")
        local manifest = ReadManifest()
        if #manifest > 0 and manifest[#manifest] == snapId then
            snapId = snapId .. "_" .. tostring(math.floor((now * 1000) % 1000))
        end

        local writtenCount = 0
        for _, item in ipairs(pending) do
            local okFlat = WriteBinaryFile(State.backupDir .. "\\" .. item.name, item.data)
            local okSnap = WriteBinaryFile(State.backupDir .. "\\" .. snapId .. "__" .. item.name, item.data)
            if okFlat or okSnap then
                writtenCount = writtenCount + 1
                State.lastFileHashes[item.name] = item.hash
                State.lastFileSizes[item.name] = #item.data
            end
        end

        if writtenCount > 0 then
            manifest[#manifest + 1] = snapId
            while #manifest > MAX_SNAPSHOTS do
                local oldest = table.remove(manifest, 1)
                DeleteSnapshotFiles(oldest)
            end
            WriteManifest(manifest)
            State.totalBackups = State.totalBackups + 1
            LogSec("Save backup created (%s): snapshot=%s, files=%d, kept=%d/%d (dir=%s)",
                tostring(reason), snapId, writtenCount, #manifest, MAX_SNAPSHOTS, State.backupDir)
        end
    end)
    if not ok then
        LogSec("ERROR in BackupSaves(%s): %s", tostring(reason), tostring(err))
    end
end

local function CleanupDummyBlockedSlotFile()
    if not State.saveDir then return end
    pcall(os.remove, State.saveDir .. "\\" .. BLOCKED_SLOT_NAME .. ".sav")
end

-- =============================================================================
-- Layer 2: Save-Wipe-Only Firewall Evaluation
-- =============================================================================

local function IsBlockedWipeFunctionName(fnLower)
    if fnLower == "" or fnLower == "none" then return false, nil end
    if BLOCKED_WIPE_FN_EXACT[fnLower] then
        return true, "wipe_fn:" .. fnLower
    end
    for i = 1, #BLOCKED_WIPE_FN_SUBSTRINGS do
        local sub = BLOCKED_WIPE_FN_SUBSTRINGS[i]
        if fnLower:find(sub, 1, true) then
            return true, "wipe_fn_pat:" .. sub
        end
    end
    return false, nil
end

local function IsSaveObjectStr(fullLower, clsLower)
    if fullLower == "" and clsLower == "" then return false, nil end
    local s = fullLower .. " " .. clsLower
    if s:find("gameinstance", 1, true) then return true, "GameInstance" end
    if s:find("savegame", 1, true) or s:find("savedata", 1, true)
        or s:find("leaderboardsave", 1, true) or s:find("systemdata", 1, true)
        or s:find("widget_resetstory", 1, true) then
        return true, "SaveGame"
    end
    if s:find("default__asyncactionhandlesavegame", 1, true)
        or s:find("default__localplayersavegame", 1, true)
        or s:find("default__sc2keyconfiglibrary", 1, true) then
        return true, "SaveLibCDO"
    end
    if s:find("playerinput", 1, true)
        or s:find("inputcomponent", 1, true)
        or s:find("enhancedinput", 1, true) then
        return true, "InputSys"
    end
    return false, nil
end

-- Inspects save-wipe / save-reset / input-hijack / PC-threat / RPC-reflection RPCs (Host + Guest)
local function EvaluateSaveWipeRpc(dir, rpcKind, pc, targetObj, fnStr, objArgsP, textArgsP)
    local fnLower = (fnStr or ""):lower()

    -- 1. Save-wipe / save-reset / input-hijack / PC-threat / recursive RPC reflection
    local badFn, fnReason = IsBlockedWipeFunctionName(fnLower)
    if badFn then
        return true, fnReason
    end

    -- 1b. Conditional input-delay lock: DisableControll/GetControllDelay is only allowed from Host with <= 0.25s revive pulse
    if fnLower == "disablecontroll/getcontrolldelay" then
        if dir == "Server" then
            return true, "guest_ctrl_delay"
        end
        local delayVal = tonumber(ToLuaStr(ReadHookTArrayElement(textArgsP, 1))) or 999.0
        if delayVal > 0.25 then
            return true, "host_ctrl_lock:" .. tostring(delayVal)
        end
    end

    -- 2. Direct RPC targeting GameInstance, SaveGame, or ResetStory widget (never legitimately sent over RPC)
    if SafeIsValid(targetObj) then
        local tFullLow = SafeGetFullName(targetObj):lower()
        local tClsLow = SafeGetClassName(targetObj):lower()
        local isSaveObj, objTag = IsSaveObjectStr(tFullLow, tClsLow)
        if isSaveObj then
            return true, "target_" .. objTag
        end
    end

    -- 3. Property-mutation RPCs targeting GameInstance/SaveGame OR locking/tampering player input & controls
    if fnLower == "sc2_setvarfromtext"
        or fnLower == "sc2_setboolbyname"
        or fnLower == "sc2_setboolvar"
        or fnLower == "sc2_setvaronself"
        or (rpcKind == "ServerSC2Item" and fnLower == "syncvar") then
        local mutObj = targetObj
        if fnLower ~= "syncvar" and fnLower ~= "sc2_setvaronself" then
            local argObj = ReadHookTArrayElement(objArgsP, 1)
            if SafeIsValid(argObj) then mutObj = argObj end
        end
        if SafeIsValid(mutObj) then
            local mSave, mTag = IsSaveObjectStr(SafeGetFullName(mutObj):lower(), SafeGetClassName(mutObj):lower())
            if mSave then
                return true, "setvar_target_" .. mTag
            end
        end
        local propName = ToLuaStr(ReadHookTArrayElement(textArgsP, 1)):lower()
        local propVal = ToLuaStr(ReadHookTArrayElement(textArgsP, 2)):lower()
        local rule = BLOCKED_INPUT_MUT_PROPS[propName]
        if rule == "always" then
            return true, "input_prop:" .. propName
        elseif rule == "block_true_or_guest" then
            if dir == "Server" or (propVal ~= "false" and propVal ~= "0") then
                return true, "input_lock:" .. propName .. "=" .. propVal
            end
        elseif rule == "allow_host_zero_only" then
            if dir == "Server" or (propVal ~= "0" and propVal ~= "newenumerator0") then
                return true, "mobility_lock:" .. propVal
            end
        end
    end

    return false, nil
end

-- =============================================================================
-- Direction Detection & Depth Stack Helpers
-- NOTE: Never call pc:HasAuthority() — AActor::HasAuthority() is C++ inline,
-- NOT a UFunction, so pcall always failed and broke Host-side ServerSC2* checks!
-- Always use UE5 reflected properties: actor.Role (ROLE_Authority == 3) and
-- pc:IsLocalController() / pc.bIsLocalPlayerController.
-- =============================================================================

local function GetActorRoleSafe(actor)
    if not SafeIsValid(actor) then return nil end
    local ok, r = pcall(function() return tonumber(actor.Role) end)
    if ok and r ~= nil then return r end
    return nil
end

local function IsLocalPCSafe(pc)
    if not SafeIsValid(pc) then return nil end
    local ok, v = pcall(function() return pc:IsLocalController() == true end)
    if ok then return v end
    local ok2, v2 = pcall(function() return pc.bIsLocalPlayerController == true end)
    if ok2 then return v2 end
    return nil
end

local function IsIncomingFromRemoteHost(pc)
    if SafeIsValid(pc) then
        local role = GetActorRoleSafe(pc)
        if role ~= nil then
            return role < 3
        end
    end
    local multi = IsMultiplayerSafe()
    if not multi then return false end
    local isHost = true
    pcall(function()
        if Ctx and Ctx.IsRoomHost then isHost = Ctx.IsRoomHost() == true end
    end)
    return not isHost
end

local function IsIncomingFromRemoteGuest(pc)
    if not SafeIsValid(pc) then return false end
    local isLocal = IsLocalPCSafe(pc)
    if isLocal == nil or isLocal == true then return false end
    local role = GetActorRoleSafe(pc)
    if role ~= nil then
        return role == 3
    end
    if not IsMultiplayerSafe() then return false end
    local isHost = false
    pcall(function()
        if Ctx and Ctx.IsRoomHost then isHost = Ctx.IsRoomHost() == true end
    end)
    return isHost
end

local function PushRemoteRpcDepth(isIncoming, dir, fnLower)
    local stack = State.depthStack
    stack[#stack + 1] = {
        inc = isIncoming == true,
        prevFn = State.currentRpcFnLower,
        prevDir = State.currentRpcDir,
        prevBlocked = State.currentRpcBlocked,
    }
    if isIncoming then
        State.inRemoteRpcDepth = State.inRemoteRpcDepth + 1
        State.lastDepthPushClock = os.clock()
        State.currentRpcFnLower = fnLower or ""
        State.currentRpcDir = dir or ""
        State.currentRpcBlocked = false
    end
end

local function PopRemoteRpcDepth()
    local stack = State.depthStack
    local n = #stack
    if n <= 0 then
        State.inRemoteRpcDepth = 0
        State.currentRpcFnLower = ""
        State.currentRpcDir = ""
        State.currentRpcBlocked = false
        return
    end
    local top = stack[n]
    stack[n] = nil
    if top.inc then
        State.inRemoteRpcDepth = State.inRemoteRpcDepth - 1
        if State.inRemoteRpcDepth < 0 then State.inRemoteRpcDepth = 0 end
        State.currentRpcFnLower = top.prevFn or ""
        State.currentRpcDir = top.prevDir or ""
        State.currentRpcBlocked = top.prevBlocked == true
    end
end

local function IsInsideRemoteRpc()
    if State.inRemoteRpcDepth <= 0 then return false end
    if (os.clock() - State.lastDepthPushClock) > 5.0 then
        State.inRemoteRpcDepth = 0
        State.depthStack = {}
        State.currentRpcFnLower = ""
        State.currentRpcDir = ""
        State.currentRpcBlocked = false
        return false
    end
    return true
end

local function ShortObjName(fullStr)
    if type(fullStr) ~= "string" or fullStr == "" then return "" end
    if fullStr == "<AllPlayers>" then return fullStr end
    local clsPart = fullStr:match("^([^%s]+)") or fullStr
    local leaf = fullStr:match("([^.:/]+)$") or clsPart
    if leaf ~= "" and leaf ~= clsPart and #leaf <= 42 then
        return leaf
    end
    return clsPart:sub(1, 42)
end

local function FormatArgsSummary(objArgsP, textArgsP)
    local parts = {}
    if textArgsP then
        local tItems = {}
        for i = 1, 4 do
            local v = ReadHookTArrayElement(textArgsP, i)
            if v == nil then break end
            local s = ToLuaStr(v)
            if #s > 36 then s = s:sub(1, 33) .. "..." end
            tItems[#tItems + 1] = s
        end
        if #tItems > 0 then
            parts[#parts + 1] = "args=[" .. table.concat(tItems, ", ") .. "]"
        end
    end
    if objArgsP then
        local oItems = {}
        for i = 1, 2 do
            local o = ReadHookTArrayElement(objArgsP, i)
            if o == nil then break end
            local sn = ShortObjName(SafeGetFullName(o))
            if sn ~= "" then oItems[#oItems + 1] = sn end
        end
        if #oItems > 0 then
            parts[#parts + 1] = "obj=[" .. table.concat(oItems, ", ") .. "]"
        end
    end
    local out = table.concat(parts, " ")
    if #out > 96 then out = out:sub(1, 93) .. "..." end
    return out
end

local function AppendBlockRecord(dir, rpcKind, sender, fnStr, targetFull, argsStr, reason)
    local ts = os.date("%H:%M:%S")
    local fullTs = os.date("%Y-%m-%d %H:%M:%S")
    local tShort = ShortObjName(targetFull)
    local entry = {
        time = ts,
        dir = tostring(dir or ""),
        rpc = tostring(rpcKind or ""),
        sender = tostring(sender or ""),
        fn = tostring(fnStr or ""),
        target = tShort,
        args = tostring(argsStr or ""),
        reason = tostring(reason or ""),
    }
    State.recentBlocks[#State.recentBlocks + 1] = entry
    while #State.recentBlocks > 12 do
        table.remove(State.recentBlocks, 1)
    end
    local line = string.format("[%s] [%s/%s] from=%s fn=%s target=%s %s reason=%s\n",
        fullTs, entry.dir, entry.rpc, entry.sender, entry.fn,
        tShort ~= "" and tShort or "-",
        entry.args ~= "" and entry.args or "-",
        entry.reason)
    local logPath = State.blockLogPath or (State.backupDir and (State.backupDir .. "\\security_blocks.log")) or nil
    if logPath then
        pcall(function()
            local f = io.open(logPath, "a")
            if f then f:write(line); f:close() end
        end)
    end
    return tShort
end

local function BuildAlertDetail(rpcKind, fnStr, tShort, argsStr, reason)
    local cmd = (rpcKind and rpcKind ~= "") and (rpcKind .. ":" .. tostring(fnStr ~= "" and fnStr or "?")) or tostring(fnStr ~= "" and fnStr or reason)
    local bits = { cmd }
    if tShort and tShort ~= "" then bits[#bits + 1] = "[" .. tShort .. "]" end
    if argsStr and argsStr ~= "" then bits[#bits + 1] = argsStr end
    if reason and reason ~= "" then bits[#bits + 1] = "사유:" .. tostring(reason) end
    local s = table.concat(bits, " ")
    if #s > 140 then s = s:sub(1, 137) .. "..." end
    return s
end

local function RecordBlock(dir, rpcKind, pc, fnStr, targetFull, reason, objArgsP, textArgsP)
    State.blockedCount = State.blockedCount + 1
    State.currentRpcBlocked = true
    local pcName = GetPCDisplayName(pc)
    local pcAddr = SafeGetAddr(pc)
    local argsStr = FormatArgsSummary(objArgsP, textArgsP)

    if dir == "Server" and pcAddr ~= 0 then
        local q = State.quarantinedGuests[pcAddr]
        if not q then
            State.quarantinedGuests[pcAddr] = {
                name = pcName,
                reason = reason,
                at = os.clock(),
                count = 1,
            }
            LogSec("QUARANTINED remote Guest '%s' (addr=0x%X) after save-wipe exploit %s:%s %s (%s)",
                pcName, pcAddr, rpcKind, tostring(fnStr), argsStr, tostring(reason))
        else
            q.count = q.count + 1
        end
    end

    local tShort = AppendBlockRecord(dir, rpcKind, pcName, fnStr, targetFull, argsStr, reason)
    local detail = BuildAlertDetail(rpcKind, fnStr, tShort, argsStr, reason)

    LogSec("BLOCKED [%s/%s] from=%s fn='%s' target='%s' %s reason=%s (total=%d)",
        dir, rpcKind, pcName, tostring(fnStr), tostring(targetFull):sub(1, 96), argsStr, tostring(reason), State.blockedCount)

    if dir == "Client" then
        AlertUser("client_" .. tostring(rpcKind) .. "_" .. tostring(fnStr) .. "_" .. tostring(reason),
            T("[보안 방어] 호스트의 위험한 원격 명령을 차단했습니다! (%s)", detail))
    else
        AlertUser("server_" .. tostring(pcAddr) .. "_" .. tostring(rpcKind) .. "_" .. tostring(fnStr),
            T("[보안 방어] 게스트(%s)의 위험한 명령을 차단·격리했습니다! (%s)", pcName, detail))
    end
end

local function CheckGuestQuarantine(pc, rpcKind)
    local pcAddr = SafeGetAddr(pc)
    if pcAddr == 0 then return false end
    local q = State.quarantinedGuests[pcAddr]
    if not q then return false end
    q.count = q.count + 1
    if q.count <= 5 or (q.count % 25) == 0 then
        LogSec("DROPPED quarantined Guest '%s' %s (blocked=%d)", q.name, rpcKind, q.count)
    end
    return true
end

local function GetEstablishedSaveSize(fileName)
    local best = State.lastFileSizes[fileName] or 0
    if ResolveSaveDirs() then
        local d1 = State.saveDir and ReadBinaryFile(State.saveDir .. "\\" .. fileName) or nil
        if d1 and #d1 > best and d1:sub(1, 4) == "GVAS" then best = #d1 end
        local d2 = State.backupDir and ReadBinaryFile(State.backupDir .. "\\" .. fileName) or nil
        if d2 and #d2 > best and d2:sub(1, 4) == "GVAS" then best = #d2 end
    end
    return best
end

-- Block SaveGameToSlot / AsyncSaveGameToSlot during clear wipe conditions:
--   1. Active session save-freeze (after unexpected ClearData / ResetStory in MP or non-Title)
--   2. Inside an RPC already blocked by Layer 2
--   3. Cross-slot overwrite in MP (overwriting ShadowCorridor2_X where X ~= gi.CurrentSaveSlot)
--   4. Blank/wiped SaveGame object overwriting an established (>=8KB) save outside Solo Title!
-- Normal gameplay saves (SC2_MagatamaTaken, GoalLevel, ResultMenu, Options, etc.) ALWAYS pass untouched!
local function ShouldBlockSaveWrite(saveObj, slotStr)
    if os.clock() < State.saveFreezeUntil then
        return true, "save_freeze"
    end

    local inRpc = IsInsideRemoteRpc()
    if inRpc and State.currentRpcBlocked then
        return true, "blocked_rpc"
    end

    local inMulti = IsMultiplayerSafe()
    local curLvl = GetCurrentLevelSafe()
    local nonTitle = (curLvl ~= nil and curLvl ~= LEVEL_TITLE)
    local slotLow = (slotStr or ""):lower()

    if inRpc or inMulti then
        local mainSlotNum = slotLow:match("^shadowcorridor2_(%d+)$")
        if mainSlotNum then
            local gi = Ctx and Ctx.GetGameInstance and Ctx.GetGameInstance() or nil
            if SafeIsValid(gi) then
                local activeSlot = nil
                pcall(function() activeSlot = tonumber(gi.CurrentSaveSlot) end)
                if activeSlot and activeSlot >= 1 and activeSlot <= 3 and tonumber(mainSlotNum) ~= activeSlot then
                    return true, string.format("cross_slot:%s(active=%d)", slotStr, activeSlot)
                end
            end
        end
    end

    -- Content-based blank-save wipe guard (catches ClearData / CreateSaveGameObject blank overwrites even if inRpc==false!)
    if (inRpc or inMulti or nonTitle) and SafeIsValid(saveObj) then
        local mainSlotNum = slotLow:match("^shadowcorridor2_(%d+)$")
        if mainSlotNum then
            local fileName = "ShadowCorridor2_" .. mainSlotNum .. ".sav"
            if GetEstablishedSaveSize(fileName) >= 8192 then
                local finProl, playTime, magAmt, clr1 = nil, nil, nil, nil
                pcall(function()
                    finProl = (saveObj.FinishPrologue == true)
                    playTime = tonumber(saveObj.Record_PlayTime)
                    magAmt = tonumber(saveObj.Magatamas)
                    clr1 = (saveObj.Clear_Level1 == true)
                end)
                if finProl == false and (playTime == nil or playTime <= 1.0) and (magAmt == nil or magAmt <= 0) and clr1 ~= true then
                    State.saveFreezeUntil = math.max(State.saveFreezeUntil, os.clock() + 86400.0)
                    return true, "blank_save_wipe"
                end
            end
        elseif slotLow == "systemdata_1" then
            if GetEstablishedSaveSize("SystemData_1.sav") >= 8192 then
                local sysVer, langSet = nil, nil
                pcall(function()
                    sysVer = tonumber(saveObj.SystemDataVersion)
                    langSet = (saveObj.LanguageSatOnTitle == true)
                end)
                if (sysVer ~= nil and sysVer <= 0) and langSet == false then
                    State.saveFreezeUntil = math.max(State.saveFreezeUntil, os.clock() + 86400.0)
                    return true, "blank_system_wipe"
                end
            end
        end
    end

    return false, nil
end

function M.ResetSessionState()
    State.quarantinedGuests = {}
end

-- =============================================================================
-- Hook Registration (Must run FIRST in TryRegisterAllHooks so pre+post attach first!)
-- =============================================================================

function M.RegisterHooks()
    if not Ctx or not Ctx.RegisterHookOnce then return end
    local R = Ctx.RegisterHookOnce

    -- -------------------------------------------------------------------------
    -- Layer 2A: Guest Save-Wipe Defense (Incoming from Remote Host)
    -- -------------------------------------------------------------------------

    -- 1. ClientSC2Call(Target, FunctionName, ObjectArgs, TextArgs)
    R("/Script/ShadowCorridor2.SC2PlayerController:ClientSC2Call",
        function(selfP, TargetP, FunctionNameP, ObjectArgsP, TextArgsP)
            local pc = SafeGetObj(selfP)
            local isInc = IsIncomingFromRemoteHost(pc)
            local fnStr = ToLuaStr(FunctionNameP)
            PushRemoteRpcDepth(isInc, "Client", fnStr:lower())
            if not isInc then return end

            local targetObj = SafeGetObj(TargetP)
            local blocked, reason = EvaluateSaveWipeRpc("Client", "ClientSC2Call", pc, targetObj, fnStr, ObjectArgsP, TextArgsP)
            if blocked then
                local tFull = SafeGetFullName(targetObj)
                NeutralizeObjParam(TargetP)
                NeutralizeNameParam(FunctionNameP)
                RecordBlock("Client", "ClientSC2Call", pc, fnStr, tFull, reason, ObjectArgsP, TextArgsP)
            end
        end,
        function() PopRemoteRpcDepth() end
    )

    -- 2. ClientRelayActorEvent(ActorClass, ClassName, Location, FunctionName, ObjectArgs, TextArgs)
    R("/Script/ShadowCorridor2.SC2PlayerController:ClientRelayActorEvent",
        function(selfP, ActorClassP, ClassNameP, LocationP, FunctionNameP, ObjectArgsP, TextArgsP)
            local pc = SafeGetObj(selfP)
            local isInc = IsIncomingFromRemoteHost(pc)
            local fnStr = ToLuaStr(FunctionNameP)
            PushRemoteRpcDepth(isInc, "Client", fnStr:lower())
            if not isInc then return end

            local actorCls = SafeGetObj(ActorClassP)
            local blocked, reason = EvaluateSaveWipeRpc("Client", "ClientRelayActorEvent", pc, actorCls, fnStr, ObjectArgsP, TextArgsP)
            if blocked then
                local cFull = SafeGetFullName(actorCls)
                NeutralizeObjParam(ActorClassP)
                NeutralizeNameParam(ClassNameP)
                NeutralizeNameParam(FunctionNameP)
                RecordBlock("Client", "ClientRelayActorEvent", pc, fnStr, cFull, reason, ObjectArgsP, TextArgsP)
            end
        end,
        function() PopRemoteRpcDepth() end
    )

    -- 3. ClientSC2Spawn(ActorClass, SpawnTransform, SetupFunction, ObjectArgs, TextArgs)
    R("/Script/ShadowCorridor2.SC2PlayerController:ClientSC2Spawn",
        function(selfP, ActorClassP, SpawnTransformP, SetupFunctionP, ObjectArgsP, TextArgsP)
            local pc = SafeGetObj(selfP)
            local isInc = IsIncomingFromRemoteHost(pc)
            local fnStr = ToLuaStr(SetupFunctionP)
            PushRemoteRpcDepth(isInc, "Client", fnStr:lower())
            if not isInc then return end

            local actorCls = SafeGetObj(ActorClassP)
            local blocked, reason = EvaluateSaveWipeRpc("Client", "ClientSC2Spawn", pc, actorCls, fnStr, ObjectArgsP, TextArgsP)
            if blocked then
                local cFull = SafeGetFullName(actorCls)
                NeutralizeObjParam(ActorClassP)
                NeutralizeNameParam(SetupFunctionP)
                RecordBlock("Client", "ClientSC2Spawn", pc, fnStr, cFull, reason, ObjectArgsP, TextArgsP)
            end
        end,
        function() PopRemoteRpcDepth() end
    )

    -- 4. ClientActorAnimEvent(Target, FunctionName)
    R("/Script/ShadowCorridor2.SC2PlayerController:ClientActorAnimEvent",
        function(selfP, TargetP, FunctionNameP)
            local pc = SafeGetObj(selfP)
            local isInc = IsIncomingFromRemoteHost(pc)
            local fnStr = ToLuaStr(FunctionNameP)
            PushRemoteRpcDepth(isInc, "Client", fnStr:lower())
            if not isInc then return end

            local targetObj = SafeGetObj(TargetP)
            local blocked, reason = EvaluateSaveWipeRpc("Client", "ClientActorAnimEvent", pc, targetObj, fnStr, nil, nil)
            if blocked then
                local tFull = SafeGetFullName(targetObj)
                NeutralizeObjParam(TargetP)
                NeutralizeNameParam(FunctionNameP)
                RecordBlock("Client", "ClientActorAnimEvent", pc, fnStr, tFull, reason, nil, nil)
            end
        end,
        function() PopRemoteRpcDepth() end
    )

    -- -------------------------------------------------------------------------
    -- Layer 2B: Host Save-Wipe Defense (Incoming from Remote Guests — protects Host & Vanilla Guests)
    -- -------------------------------------------------------------------------

    -- 5. ServerSC2Call(Target, FunctionName, ObjectArgs, TextArgs)
    R("/Script/ShadowCorridor2.SC2PlayerController:ServerSC2Call",
        function(selfP, TargetP, FunctionNameP, ObjectArgsP, TextArgsP)
            local pc = SafeGetObj(selfP)
            local isInc = IsIncomingFromRemoteGuest(pc)
            local fnStr = ToLuaStr(FunctionNameP)
            PushRemoteRpcDepth(isInc, "Server", fnStr:lower())
            if not isInc then return end

            if CheckGuestQuarantine(pc, "ServerSC2Call") then
                NeutralizeObjParam(TargetP)
                NeutralizeNameParam(FunctionNameP)
                return
            end

            local targetObj = SafeGetObj(TargetP)
            local blocked, reason = EvaluateSaveWipeRpc("Server", "ServerSC2Call", pc, targetObj, fnStr, ObjectArgsP, TextArgsP)
            if blocked then
                local tFull = SafeGetFullName(targetObj)
                NeutralizeObjParam(TargetP)
                NeutralizeNameParam(FunctionNameP)
                RecordBlock("Server", "ServerSC2Call", pc, fnStr, tFull, reason, ObjectArgsP, TextArgsP)
            end
        end,
        function() PopRemoteRpcDepth() end
    )

    -- 6. ServerSC2CallOnAllPlayers(FunctionName, TextArgs)
    R("/Script/ShadowCorridor2.SC2PlayerController:ServerSC2CallOnAllPlayers",
        function(selfP, FunctionNameP, TextArgsP)
            local pc = SafeGetObj(selfP)
            local isInc = IsIncomingFromRemoteGuest(pc)
            local fnStr = ToLuaStr(FunctionNameP)
            PushRemoteRpcDepth(isInc, "Server", fnStr:lower())
            if not isInc then return end

            if CheckGuestQuarantine(pc, "ServerSC2CallOnAllPlayers") then
                NeutralizeNameParam(FunctionNameP)
                return
            end

            local blocked, reason = EvaluateSaveWipeRpc("Server", "ServerSC2CallOnAllPlayers", pc, nil, fnStr, nil, TextArgsP)
            if blocked then
                NeutralizeNameParam(FunctionNameP)
                RecordBlock("Server", "ServerSC2CallOnAllPlayers", pc, fnStr, "<AllPlayers>", reason, nil, TextArgsP)
            end
        end,
        function() PopRemoteRpcDepth() end
    )

    -- 7. ServerSC2RequestActorEvent(ActorClass, Location, FunctionName, ObjectArgs, TextArgs) [NO ClassName param!]
    R("/Script/ShadowCorridor2.SC2PlayerController:ServerSC2RequestActorEvent",
        function(selfP, ActorClassP, LocationP, FunctionNameP, ObjectArgsP, TextArgsP)
            local pc = SafeGetObj(selfP)
            local isInc = IsIncomingFromRemoteGuest(pc)
            local fnStr = ToLuaStr(FunctionNameP)
            PushRemoteRpcDepth(isInc, "Server", fnStr:lower())
            if not isInc then return end

            if CheckGuestQuarantine(pc, "ServerSC2RequestActorEvent") then
                NeutralizeObjParam(ActorClassP)
                NeutralizeNameParam(FunctionNameP)
                return
            end

            local actorCls = SafeGetObj(ActorClassP)
            local blocked, reason = EvaluateSaveWipeRpc("Server", "ServerSC2RequestActorEvent", pc, actorCls, fnStr, ObjectArgsP, TextArgsP)
            if blocked then
                local cFull = SafeGetFullName(actorCls)
                NeutralizeObjParam(ActorClassP)
                NeutralizeNameParam(FunctionNameP)
                RecordBlock("Server", "ServerSC2RequestActorEvent", pc, fnStr, cFull, reason, ObjectArgsP, TextArgsP)
            end
        end,
        function() PopRemoteRpcDepth() end
    )

    -- 8. ServerRelayPlacedEvent(ActorClass, ClassName, Location, FunctionName, ObjectArgs, TextArgs)
    R("/Script/ShadowCorridor2.SC2PlayerController:ServerRelayPlacedEvent",
        function(selfP, ActorClassP, ClassNameP, LocationP, FunctionNameP, ObjectArgsP, TextArgsP)
            local pc = SafeGetObj(selfP)
            local isInc = IsIncomingFromRemoteGuest(pc)
            local fnStr = ToLuaStr(FunctionNameP)
            PushRemoteRpcDepth(isInc, "Server", fnStr:lower())
            if not isInc then return end

            if CheckGuestQuarantine(pc, "ServerRelayPlacedEvent") then
                NeutralizeObjParam(ActorClassP)
                NeutralizeNameParam(ClassNameP)
                NeutralizeNameParam(FunctionNameP)
                return
            end

            local actorCls = SafeGetObj(ActorClassP)
            local blocked, reason = EvaluateSaveWipeRpc("Server", "ServerRelayPlacedEvent", pc, actorCls, fnStr, ObjectArgsP, TextArgsP)
            if blocked then
                local cFull = SafeGetFullName(actorCls)
                NeutralizeObjParam(ActorClassP)
                NeutralizeNameParam(ClassNameP)
                NeutralizeNameParam(FunctionNameP)
                RecordBlock("Server", "ServerRelayPlacedEvent", pc, fnStr, cFull, reason, ObjectArgsP, TextArgsP)
            end
        end,
        function() PopRemoteRpcDepth() end
    )

    -- 9. ServerSC2Spawn(ActorClass, SpawnTransform, SetupFunction, ObjectArgs, TextArgs)
    R("/Script/ShadowCorridor2.SC2PlayerController:ServerSC2Spawn",
        function(selfP, ActorClassP, SpawnTransformP, SetupFunctionP, ObjectArgsP, TextArgsP)
            local pc = SafeGetObj(selfP)
            local isInc = IsIncomingFromRemoteGuest(pc)
            local fnStr = ToLuaStr(SetupFunctionP)
            PushRemoteRpcDepth(isInc, "Server", fnStr:lower())
            if not isInc then return end

            if CheckGuestQuarantine(pc, "ServerSC2Spawn") then
                NeutralizeObjParam(ActorClassP)
                NeutralizeNameParam(SetupFunctionP)
                return
            end

            local actorCls = SafeGetObj(ActorClassP)
            local blocked, reason = EvaluateSaveWipeRpc("Server", "ServerSC2Spawn", pc, actorCls, fnStr, ObjectArgsP, TextArgsP)
            if blocked then
                local cFull = SafeGetFullName(actorCls)
                NeutralizeObjParam(ActorClassP)
                NeutralizeNameParam(SetupFunctionP)
                RecordBlock("Server", "ServerSC2Spawn", pc, fnStr, cFull, reason, ObjectArgsP, TextArgsP)
            end
        end,
        function() PopRemoteRpcDepth() end
    )

    -- 10. ServerSC2Item(Kind, Target, PlacedClass, PlacedLocation, ObjectArgs, TextArgs)
    R("/Script/ShadowCorridor2.SC2PlayerController:ServerSC2Item",
        function(selfP, KindP, TargetP, PlacedClassP, PlacedLocationP, ObjectArgsP, TextArgsP)
            local pc = SafeGetObj(selfP)
            local isInc = IsIncomingFromRemoteGuest(pc)
            local kindStr = ToLuaStr(KindP)
            PushRemoteRpcDepth(isInc, "Server", kindStr:lower())
            if not isInc then return end

            if CheckGuestQuarantine(pc, "ServerSC2Item") then
                NeutralizeNameParam(KindP)
                NeutralizeObjParam(TargetP)
                return
            end

            local targetObj = SafeGetObj(TargetP)
            local blocked, reason = EvaluateSaveWipeRpc("Server", "ServerSC2Item", pc, targetObj, kindStr, ObjectArgsP, TextArgsP)
            if blocked then
                local tFull = SafeGetFullName(targetObj)
                NeutralizeNameParam(KindP)
                NeutralizeObjParam(TargetP)
                RecordBlock("Server", "ServerSC2Item", pc, kindStr, tFull, reason, ObjectArgsP, TextArgsP)
            end
        end,
        function() PopRemoteRpcDepth() end
    )

    -- -------------------------------------------------------------------------
    -- Layer 3: Direct Engine Save-Wipe Hard Shield (Defense-in-Depth)
    -- -------------------------------------------------------------------------

    -- 11. GameplayStatics:DeleteGameInSlot(SlotName, UserIndex)
    -- Legitimate deletion ONLY occurs on Solo Title Screen (CurrentLevel == 0, not MP, not inside remote RPC).
    R("/Script/Engine.GameplayStatics:DeleteGameInSlot",
        function(selfP, SlotNameP, UserIndexP)
            local slotStr = ToLuaStr(SlotNameP)
            local inRpc = IsInsideRemoteRpc()
            local inMulti = IsMultiplayerSafe()
            local curLvl = GetCurrentLevelSafe()
            local inFreeze = os.clock() < State.saveFreezeUntil
            local nonTitle = (curLvl ~= nil and curLvl ~= LEVEL_TITLE)

            if inRpc or inMulti or nonTitle or inFreeze then
                NeutralizeStrParam(SlotNameP, BLOCKED_SLOT_NAME)
                State.blockedCount = State.blockedCount + 1
                LogSec("HARD-BLOCKED DeleteGameInSlot(slot='%s') [inRpc=%s, multi=%s, lvl=%s, freeze=%s]",
                    slotStr, tostring(inRpc), tostring(inMulti), tostring(curLvl), tostring(inFreeze))
                local ctxTag = string.format("slot=%s fn=%s", slotStr, tostring(State.currentRpcFnLower))
                AppendBlockRecord("Sink", "DeleteGameInSlot", "Remote", "DeleteGameInSlot", slotStr, ctxTag, "delete_slot")
                AlertUser("sink_delete_" .. slotStr,
                    T("[보안 방어] 비정상적인 세이브 삭제 시도(%s)를 차단했습니다!", ctxTag))
            end
        end
    )

    -- 12. GameplayStatics:SaveGameToSlot(SaveGameObject, SlotName, UserIndex)
    R("/Script/Engine.GameplayStatics:SaveGameToSlot",
        function(selfP, SaveGameObjectP, SlotNameP, UserIndexP)
            local slotStr = ToLuaStr(SlotNameP)
            local saveObj = SafeGetObj(SaveGameObjectP)
            local shouldBlock, reason = ShouldBlockSaveWrite(saveObj, slotStr)
            if not shouldBlock then return end

            NeutralizeObjParam(SaveGameObjectP)
            NeutralizeStrParam(SlotNameP, BLOCKED_SLOT_NAME)
            State.blockedCount = State.blockedCount + 1
            LogSec("HARD-BLOCKED SaveGameToSlot(slot='%s') [reason=%s, fn='%s']",
                slotStr, tostring(reason), tostring(State.currentRpcFnLower))
            local ctxTag = string.format("%s | fn=%s | %s", slotStr, tostring(State.currentRpcFnLower), tostring(reason))
            AppendBlockRecord("Sink", "SaveGameToSlot", "Remote", tostring(State.currentRpcFnLower), slotStr, "slot=" .. slotStr, reason)
            AlertUser("sink_save_" .. slotStr,
                T("[보안 방어] 원격 세이브 덮어쓰기 시도(%s)를 차단했습니다!", ctxTag))
            CleanupDummyBlockedSlotFile()
        end
    )

    -- 13. AsyncActionHandleSaveGame:AsyncSaveGameToSlot(WorldContextObject, SaveGameObject, SlotName, UserIndex)
    R("/Script/Engine.AsyncActionHandleSaveGame:AsyncSaveGameToSlot",
        function(selfP, WorldContextObjectP, SaveGameObjectP, SlotNameP, UserIndexP)
            local slotStr = ToLuaStr(SlotNameP)
            local saveObj = SafeGetObj(SaveGameObjectP)
            local shouldBlock, reason = ShouldBlockSaveWrite(saveObj, slotStr)
            if not shouldBlock then return end

            NeutralizeObjParam(SaveGameObjectP)
            NeutralizeStrParam(SlotNameP, BLOCKED_SLOT_NAME)
            State.blockedCount = State.blockedCount + 1
            LogSec("HARD-BLOCKED AsyncSaveGameToSlot(slot='%s') [reason=%s, fn='%s']",
                slotStr, tostring(reason), tostring(State.currentRpcFnLower))
            local ctxTag = string.format("%s | fn=%s | %s", slotStr, tostring(State.currentRpcFnLower), tostring(reason))
            AppendBlockRecord("Sink", "AsyncSaveGameToSlot", "Remote", tostring(State.currentRpcFnLower), slotStr, "slot=" .. slotStr, reason)
            AlertUser("sink_asave_" .. slotStr,
                T("[보안 방어] 원격 세이브 덮어쓰기 시도(%s)를 차단했습니다!", ctxTag))
            CleanupDummyBlockedSlotFile()
        end
    )

    -- 14. KismetSystemLibrary:ExecuteConsoleCommand(WorldContextObject, Command, SpecificPlayer)
    R("/Script/Engine.KismetSystemLibrary:ExecuteConsoleCommand",
        function(selfP, WorldContextObjectP, CommandP, SpecificPlayerP)
            if not IsInsideRemoteRpc() then return end
            local cmdStr = ToLuaStr(CommandP)
            NeutralizeStrParam(CommandP, "")
            State.blockedCount = State.blockedCount + 1
            local cmdPreview = cmdStr:sub(1, 80)
            LogSec("HARD-BLOCKED ExecuteConsoleCommand(cmd='%s') inside remote RPC!", cmdPreview)
            AppendBlockRecord("Sink", "ExecuteConsoleCommand", "Remote", "ExecuteConsoleCommand", "", "cmd=" .. cmdPreview, "remote_console")
            AlertUser("sink_console_" .. cmdPreview:sub(1, 24),
                T("[보안 방어] 원격 콘솔 명령 실행을 차단했습니다!") .. " [" .. cmdPreview .. "]")
        end
    )

    -- 15. KismetSystemLibrary:LaunchURL(URL)
    R("/Script/Engine.KismetSystemLibrary:LaunchURL",
        function(selfP, URLP)
            if not IsInsideRemoteRpc() then return end
            local urlStr = ToLuaStr(URLP)
            NeutralizeStrParam(URLP, "")
            State.blockedCount = State.blockedCount + 1
            local urlPreview = urlStr:sub(1, 80)
            LogSec("HARD-BLOCKED LaunchURL(url='%s') inside remote RPC!", urlPreview)
            AppendBlockRecord("Sink", "LaunchURL", "Remote", "LaunchURL", "", "url=" .. urlPreview, "remote_url")
            AlertUser("sink_url_" .. urlPreview:sub(1, 24),
                T("[보안 방어] 원격 URL 실행 시도를 차단했습니다!") .. " [" .. urlPreview .. "]")
        end
    )

    -- 16. KismetSystemLibrary:QuitGame(WorldContextObject, SpecificPlayer, QuitPreference, bIgnorePlatformRestrictions)
    R("/Script/Engine.KismetSystemLibrary:QuitGame",
        function(selfP, WorldContextObjectP, SpecificPlayerP, QuitPreferenceP, bIgnorePlatformRestrictionsP)
            if not IsInsideRemoteRpc() then return end
            NeutralizeObjParam(WorldContextObjectP)
            NeutralizeObjParam(SpecificPlayerP)
            State.blockedCount = State.blockedCount + 1
            LogSec("HARD-BLOCKED QuitGame inside remote RPC (fn='%s')!", tostring(State.currentRpcFnLower))
            AppendBlockRecord("Sink", "QuitGame", "Remote", tostring(State.currentRpcFnLower), "", "", "remote_quit")
            AlertUser("sink_quit",
                T("[보안 방어] 원격 강제 종료 시도를 차단했습니다!") .. " [QuitGame / " .. tostring(State.currentRpcFnLower) .. "]")
        end
    )

    -- 17 & 18. GameInstance_ShadowCorridor2_C:ClearData & ResetStory_StartPrologue (Session-Permanent Save-Freeze failsafe)
    local giBase = "/Game/Resouce/GameInstance_ShadowCorridor2.GameInstance_ShadowCorridor2_C:"
    for _, wipeFn in ipairs({ "ClearData", "ResetStory_StartPrologue" }) do
        R(giBase .. wipeFn, function()
            local inRpc = IsInsideRemoteRpc()
            local inMulti = IsMultiplayerSafe()
            local curLvl = GetCurrentLevelSafe()
            local nonTitle = (curLvl ~= nil and curLvl ~= LEVEL_TITLE)
            if inRpc or inMulti or nonTitle then
                State.saveFreezeUntil = os.clock() + 86400.0
                State.blockedCount = State.blockedCount + 1
                LogSec("SESSION SAVE-FREEZE: GameInstance:%s triggered unexpectedly! [inRpc=%s, multi=%s, lvl=%s]",
                    wipeFn, tostring(inRpc), tostring(inMulti), tostring(curLvl))
                AppendBlockRecord("Sink", wipeFn, "Remote", wipeFn, "GameInstance", "lvl=" .. tostring(curLvl), "session_save_freeze")
                AlertUser("gi_" .. wipeFn,
                    T("[보안 방어] 비정상적인 세이브 초기화(%s) 감지 -> 재시작 전까지 세이브 덮어쓰기 영구 차단!", wipeFn))
            end
        end)
    end

    -- 19..23. Direct Engine Input-Lock Hard Shields (Defense-in-Depth: ONLY block when called inside remote RPC!)
    R("/Script/Engine.Actor:DisableInput", function(selfP, PlayerControllerP)
        if not IsInsideRemoteRpc() then return end
        NeutralizeObjParam(PlayerControllerP)
        State.blockedCount = State.blockedCount + 1
        LogSec("HARD-BLOCKED Actor:DisableInput inside remote RPC (fn='%s')", tostring(State.currentRpcFnLower))
        AppendBlockRecord("Sink", "DisableInput", "Remote", tostring(State.currentRpcFnLower), SafeGetFullName(SafeGetObj(selfP)), "", "remote_input_lock")
        AlertUser("sink_disableinput", T("[보안 방어] 원격 입력 차단(DisableInput) 시도를 차단했습니다!"))
    end)

    R("/Script/Engine.Controller:SetIgnoreMoveInput", function(selfP, bNewMoveInputP)
        if not IsInsideRemoteRpc() then return end
        local val = false
        pcall(function() val = bNewMoveInputP and (bNewMoveInputP:get() == true) or false end)
        if not val then return end
        NeutralizeBoolParam(bNewMoveInputP, false)
        State.blockedCount = State.blockedCount + 1
        LogSec("HARD-BLOCKED Controller:SetIgnoreMoveInput(true) inside remote RPC (fn='%s')", tostring(State.currentRpcFnLower))
        AppendBlockRecord("Sink", "SetIgnoreMoveInput", "Remote", tostring(State.currentRpcFnLower), "", "true", "remote_input_lock")
        AlertUser("sink_ignmove", T("[보안 방어] 원격 이동 입력 차단 시도를 차단했습니다!"))
    end)

    R("/Script/Engine.Controller:SetIgnoreLookInput", function(selfP, bNewLookInputP)
        if not IsInsideRemoteRpc() then return end
        local val = false
        pcall(function() val = bNewLookInputP and (bNewLookInputP:get() == true) or false end)
        if not val then return end
        NeutralizeBoolParam(bNewLookInputP, false)
        State.blockedCount = State.blockedCount + 1
        LogSec("HARD-BLOCKED Controller:SetIgnoreLookInput(true) inside remote RPC (fn='%s')", tostring(State.currentRpcFnLower))
        AppendBlockRecord("Sink", "SetIgnoreLookInput", "Remote", tostring(State.currentRpcFnLower), "", "true", "remote_input_lock")
        AlertUser("sink_ignlook", T("[보안 방어] 원격 시점 입력 차단 시도를 차단했습니다!"))
    end)

    R("/Script/UMG.WidgetBlueprintLibrary:SetInputMode_UIOnlyEx", function(selfP, PlayerControllerP)
        if not IsInsideRemoteRpc() then return end
        NeutralizeObjParam(PlayerControllerP)
        State.blockedCount = State.blockedCount + 1
        LogSec("HARD-BLOCKED SetInputMode_UIOnlyEx inside remote RPC (fn='%s')", tostring(State.currentRpcFnLower))
        AppendBlockRecord("Sink", "SetInputMode_UIOnlyEx", "Remote", tostring(State.currentRpcFnLower), "", "", "remote_input_mode")
        AlertUser("sink_uionly", T("[보안 방어] 원격 UI 입력 잠금 시도를 차단했습니다!"))
    end)

    R("/Script/Engine.PlayerController:SetCinematicMode", function(selfP, bInCinematicModeP, bHidePlayerP, bAffectsHUDP, bAffectsMovementP, bAffectsTurningP)
        if not IsInsideRemoteRpc() then return end
        local val = false
        pcall(function() val = bInCinematicModeP and (bInCinematicModeP:get() == true) or false end)
        if not val then return end
        NeutralizeBoolParam(bInCinematicModeP, false)
        NeutralizeBoolParam(bAffectsMovementP, false)
        NeutralizeBoolParam(bAffectsTurningP, false)
        State.blockedCount = State.blockedCount + 1
        LogSec("HARD-BLOCKED SetCinematicMode(true) inside remote RPC (fn='%s')", tostring(State.currentRpcFnLower))
        AppendBlockRecord("Sink", "SetCinematicMode", "Remote", tostring(State.currentRpcFnLower), "", "true", "remote_cinematic_lock")
        AlertUser("sink_cinematic", T("[보안 방어] 원격 시네마틱 입력 잠금 시도를 차단했습니다!"))
    end)

    -- -------------------------------------------------------------------------
    -- Layer 1 Triggers: Auto-Backup before Joining / Hosting Lobby + Quarantine Reset
    -- -------------------------------------------------------------------------
    R("/Script/ShadowCorridor2.SC2SessionSubsystem:SC2_JoinLobby", function()
        M.ResetSessionState()
        M.BackupSaves("SC2_JoinLobby", false)
    end)
    R("/Script/ShadowCorridor2.SC2SessionSubsystem:SC2_HostLobby", function()
        M.ResetSessionState()
        M.BackupSaves("SC2_HostLobby", false)
    end)
    R("/Script/ShadowCorridor2.SC2LobbyWidget:OnClick_Host", function()
        M.ResetSessionState()
        M.BackupSaves("OnClick_Host", false)
    end)
    R("/Script/ShadowCorridor2.SC2LobbyWidget:HandleJoinFinished", function(selfP, bSuccessP, ErrorP)
        local ok = false
        pcall(function() ok = bSuccessP and (bSuccessP:get() == true) or false end)
        if ok then
            M.ResetSessionState()
            M.BackupSaves("HandleJoinFinished", false)
        end
    end)
    R("/Script/ShadowCorridor2.SC2LobbyWidget:HandleLobbyCreated", function(selfP, bSuccessP, ErrorP)
        local ok = false
        pcall(function() ok = bSuccessP and (bSuccessP:get() == true) or false end)
        if ok then
            M.ResetSessionState()
            M.BackupSaves("HandleLobbyCreated", false)
        end
    end)
    R("/Script/ShadowCorridor2.SC2LobbyWidget:HandleLobbyLeft", function()
        M.ResetSessionState()
    end)
end

-- =============================================================================
-- Public API
-- =============================================================================

function M.GetRecentBlocks()
    return State.recentBlocks
end

function M.GetStats()
    local qCount = 0
    for _ in pairs(State.quarantinedGuests) do qCount = qCount + 1 end
    return {
        blockedCount = State.blockedCount,
        quarantinedCount = qCount,
        totalBackups = State.totalBackups,
        backupDir = State.backupDir or "",
        blockLogPath = State.blockLogPath or "",
    }
end

function M.Init(ctx)
    Ctx = ctx
    if ctx and ctx.LEVEL_TITLE ~= nil then
        LEVEL_TITLE = ctx.LEVEL_TITLE
    end
    if ctx and type(ctx.DATA_DIR) == "string" and ctx.DATA_DIR ~= "" then
        State.blockLogPath = ctx.DATA_DIR .. "\\security_blocks.log"
    end
    State.initialized = true
    M.BackupSaves("Init", true)
    LogSec("Save-Wipe + PC/Account Protection Shield (Host+Guest) ARMED (backupDir=%s)", tostring(State.backupDir))
end

return M
