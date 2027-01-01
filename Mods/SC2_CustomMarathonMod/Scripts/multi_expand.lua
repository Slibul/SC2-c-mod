-- =============================================================================
-- SC2_CustomMarathonMod - Multiplayer 5+ Player & Mid-Game Late-Join Support
-- Fixes:
--   1. 5+ player spawn clipping/wall-stuck (SC2GameMode & SC2_PlaceRemotePlayersAtStart)
--   2. Player-to-player capsule wedging in narrow corridors (IgnoreActorWhenMoving)
--   3. Mid-game join falling into infinite void (ClientLoadLevelStream auto-sync +
--      exact MapSeed/CustomGameSetting transfer + anti-void rescue + safe warp)
-- Works for BOTH modded AND 100% vanilla guests (uses native SC2 C++ Client RPCs)!
-- =============================================================================

local M = {}

local Ctx = nil
local ChatTr = nil -- initialized in section 4c (0 extra top-level locals)

-- Game-thread-only timer helpers (avoids deprecated LoopAsync/ExecuteWithDelay cross-thread Lua Registry race!)
local function DelayOnGameThread(ms, fn)
    if type(ExecuteInGameThreadWithDelay) == "function" then
        ExecuteInGameThreadWithDelay(ms, fn)
    else
        ExecuteWithDelay(ms, function()
            ExecuteInGameThread(fn)
        end)
    end
end

local function LoopOnGameThread(ms, fn)
    if type(LoopInGameThreadWithDelay) == "function" then
        LoopInGameThreadWithDelay(ms, fn)
    else
        local busy, busySince = false, 0
        LoopAsync(ms, function()
            local now = os.clock()
            if (not busy) or (now - busySince > 5.0) then
                busy = true
                busySince = now
                ExecuteInGameThread(function()
                    busy = false
                    pcall(fn)
                end)
            end
            return false
        end)
    end
end

-- Exact UE 5.8.3 UserDefinedEnum name tables (verified from jmap) for 0-guest CustomGame ImportText fallback
local ENUM_LEVELS = {
    [0]="NewEnumerator0", [1]="NewEnumerator14", [2]="NewEnumerator2", [3]="NewEnumerator15",
    [4]="NewEnumerator3", [5]="NewEnumerator4", [6]="NewEnumerator1", [7]="NewEnumerator5",
    [8]="NewEnumerator6", [9]="NewEnumerator7", [10]="NewEnumerator8", [11]="NewEnumerator9",
    [12]="NewEnumerator10", [13]="NewEnumerator11", [14]="NewEnumerator16", [15]="NewEnumerator17",
    [16]="NewEnumerator18", [17]="NewEnumerator19", [18]="NewEnumerator20", [19]="NewEnumerator21",
    [20]="NewEnumerator22",
}
local ENUM_DIFF = {
    [0]="NewEnumerator0", [1]="NewEnumerator1", [2]="NewEnumerator2", [3]="NewEnumerator3",
}
local ENUM_AREA = {
    [0]="NewEnumerator3", [1]="NewEnumerator0", [2]="NewEnumerator1", [3]="NewEnumerator2",
}
local ENUM_MAG_DOOR = {
    [0]="NewEnumerator0", [1]="NewEnumerator1",
}
local ENUM_MAG_FLOOR = {
    [0]="NewEnumerator0", [1]="NewEnumerator1", [2]="NewEnumerator2", [3]="NewEnumerator3",
    [4]="NewEnumerator5", [5]="NewEnumerator6", [6]="NewEnumerator7", [7]="NewEnumerator8",
    [8]="NewEnumerator9",
}
local ENUM_MAG_ENEMY = {
    [0]="NewEnumerator0", [1]="NewEnumerator1", [2]="NewEnumerator2",
    [3]="NewEnumerator3", [4]="NewEnumerator4", [5]="NewEnumerator5",
}
local ENUM_MAG_MAG = {
    [0]="NewEnumerator2", [1]="NewEnumerator0", [2]="NewEnumerator1",
}
local ENUM_ITEM = {
    [0]="NewEnumerator0", [1]="NewEnumerator1", [2]="NewEnumerator2", [3]="NewEnumerator9",
    [4]="NewEnumerator3", [5]="NewEnumerator4", [6]="NewEnumerator6", [7]="NewEnumerator5",
    [8]="NewEnumerator12", [9]="NewEnumerator13", [10]="NewEnumerator15", [11]="NewEnumerator10",
    [12]="NewEnumerator11", [13]="NewEnumerator30", [14]="NewEnumerator31", [15]="NewEnumerator8",
    [16]="NewEnumerator7", [17]="NewEnumerator17", [18]="NewEnumerator20", [19]="NewEnumerator22",
    [20]="NewEnumerator23", [21]="NewEnumerator27", [22]="NewEnumerator24", [23]="NewEnumerator26",
    [24]="NewEnumerator32", [25]="NewEnumerator34", [26]="NewEnumerator33", [27]="NewEnumerator28",
    [28]="NewEnumerator29", [29]="NewEnumerator35", [30]="NewEnumerator36", [31]="NewEnumerator37",
    [32]="NewEnumerator38", [33]="NewEnumerator39", [34]="NewEnumerator40", [35]="NewEnumerator41",
    [36]="NewEnumerator42", [37]="NewEnumerator43",
}

-- Runtime state
local PendingBroadcastSync = nil
local ActiveStageSync = nil
local PendingCustomGame = nil        -- { snap, text, lvl, diff, time } captured pre-LoadLevelStream (zero-omission CustomGame!)
local PendingBaseWaitCustomGame = nil-- promoted when SC2_BroadcastLoadLevelStream defers into BaseWait ReadyCheck
local BaseTransitionUntil = 0   -- Grace window while unloading old Stage sublevel into Base (prevents re-triggering old BP_Goal!)
local HostLoadingGateReleased = false
local LastForceResyncTime = -100
local LastLoadingGateKeyByAddr = {} -- [pcAddr] = last FName/string from ServerSC2StoryReady("Loading.*")
local ReadyForCurrentStage = {}     -- [pcAddr] = true once guest sends ServerSC2StoryReady("Loading.*")
local ActiveStoryWaits = {}         -- [keyStr] = { keyStr, rawKey, target, eventName, startedAt, hostReadyAt, readyAddrs, lastWarnAt, autoReleased }
local LateJoinTracked = {}          -- [pcAddr] = { pc, joinTime, sentLoad, sentTime, doorSynced, warpCount, lastRescue, isLateJoin, isResync, snailApplied }
local LJ = {
    spectatorAddrs = {},            -- [pcAddr] = { pc, psAddr, mode = "snail"|"spectator", at }
    LEVEL_BOSS_WIND = 9,            -- Level6_Boss_Shinshi (행방불명된 바람: non-snail spectator stage)
    LEVEL_BOSS_TREE = 13,           -- Level10_Uzu (신이 머무는 나무: non-snail spectator stage)
}
local KnownBaseSpawns = {}      -- [pcAddr] = true (for Base 5+ anti-clip on join)
local SendingLateJoinRpc = false
local LastNoBlockSweep = 0
local LastNoBlockSig = ""
local LastNoBlockForceTime = 0
local LastNetOptTime = 0
local LastNetOptConnCount = -1
local LastRepOptTime = 0
local LastLowSpecAppliedMode = -1
local SavedUserSettingsSnap = nil
local LastRemoteLightCullTime = 0
local LastBaseWatchdogTime = 0
local LastVoidRescueByAddr = {} -- [pcAddr] = os.clock()
local RestartAttemptsByAddr = {} -- [pcAddr] = { count = n, lastTime = t }
local MonitorTickPending = false
local GuestLateJoinUnlockUntil = 0
local GuestMoveLockSince = nil
local IsPawnHiding -- forward declaration (defined in Section 3b)
local PollChatTranslations -- forward declaration (defined in Section 4c)
local PublicLobbyStats -- forward declaration (defined in Section 5a; polled by RunHostMonitorTick!)
local GetPlayerUniqueIdKey -- forward declaration (defined in Section 4d)
local IsPlayerBlacklisted -- forward declaration (defined in Section 4d)
local LateJoinLocked = false
local SessionBlacklist = { byUid = {}, byName = {} }
local KickedCooldownByAddr = {}

-- Host Mid-Game Lobby Reopen state machine (Pure-Lua EOS Lobby recycle, zero C++ needed!)
-- Destroys finished EOS lobby via DestroySessionCallbackProxy (never sets SC2_CLOSED=1 -> keeps ListenServer & existing guests connected!)
-- Re-creates fresh 1/4 EOS lobby via SC2_HostLobby (OnCreateSessionComplete skips Listen() when NetDriver already exists!)
-- When a new vanilla guest joins the reopened lobby, automatically pulses SC2_StartRoomGame (SC2_STARTED=1 -> guest ClientTravels in!)
local SavedHostLobbyArgs = nil
local HostMatchConfirmed = false
local LobbyReopenState = "idle" -- "idle" | "hiding_before_destroy" | "destroying" | "creating" | "waiting_create" | "open"
local LobbyStateTime = 0
local LastStartRoomGameTime = 0
local LastReopenAttemptTime = 0
local LastHostCreateTime = 0
local LastTitleLeaveAttempt = 0
local MemberDetectedTime = nil
local ManualReopenRequested = false
local InternalReopenCall = false
local InternalStartCall = false
local ActiveDestroyProxy = nil

local function ToLuaStr(v)
    if v == nil then return "" end
    if type(v) == "string" then return v end
    if type(v) == "userdata" or type(v) == "table" then
        -- Safely unwrap RemoteUnrealParam if needed
        local okGet, inner = pcall(function()
            if type(v.get) == "function" then return v:get() end
            return v
        end)
        if okGet and inner ~= nil then
            v = inner
            if type(v) == "string" then return v end
        end
        local okStr, s = pcall(function()
            if type(v.ToString) == "function" then return v:ToString() end
            return nil
        end)
        if okStr and type(s) == "string" then return s end
    end
    return ""
end

local function SummarizeCustomGameText(txt)
    if type(txt) ~= "string" or txt == "" then return "empty", 0 end
    local area = txt:match("MapAreaSize_2_[%w]+=(NewEnumerator%d+)") or "?"
    local magCnt = 0
    local sPos = txt:find("MagatamaSetting_69_", 1, true)
    if sPos then
        local eqPos = txt:find("=(", sPos, true)
        if eqPos then
            local depth = 0
            for i = eqPos + 1, #txt do
                local ch = txt:sub(i, i)
                if ch == "(" then
                    depth = depth + 1
                    if depth == 2 then magCnt = magCnt + 1 end
                elseif ch == ")" then
                    depth = depth - 1
                    if depth <= 0 then break end
                end
            end
        end
    end
    return area, magCnt
end

local function GetNetLib()
    local lib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
    if Ctx.SafeIsValid(lib) then return lib end
    return nil
end

local function GetMapGenLib()
    local lib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2MapGenLibrary")
    if Ctx.SafeIsValid(lib) then return lib end
    return nil
end

local function GetHideBattleLib()
    local lib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2HideBattleLibrary")
    if Ctx.SafeIsValid(lib) then return lib end
    return nil
end

local function GetRunStateLib()
    local lib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2RunStateLibrary")
    if Ctx.SafeIsValid(lib) then return lib end
    return nil
end

local function GetStoryLib()
    local lib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2StoryLibrary")
    if Ctx.SafeIsValid(lib) then return lib end
    return nil
end

local RESULT_WIDGET_CLASSES = {
    "Widget_GoalResult_C",
    "Widget_Magatama_Result_C",
    "Widget_Marason_Result_C",
    "Widget_Marason_Result_Dead_C",
    "Widget_GameOverRestartMenu_C",
}

local function FindOpenResultWidget()
    for _, clsName in ipairs(RESULT_WIDGET_CLASSES) do
        local list = FindAllOf(clsName)
        if type(list) == "table" then
            for _, w in ipairs(list) do
                if Ctx.SafeIsValid(w) then
                    local inVp = false
                    pcall(function() inVp = (w:IsInViewport() == true) end)
                    if inVp then return w, clsName end
                end
            end
        end
    end
    return nil, nil
end

local function GetKismetSysLib()
    local lib = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    if Ctx.SafeIsValid(lib) then return lib end
    return nil
end

local ZERO_LIN_COLOR = { R = 0.0, G = 0.0, B = 0.0, A = 0.0 }

-- Visibility line trace ignoring specified actors (returns ok, hitBool)
local function LineTraceWorld(worldCtx, startLoc, endLoc, ignoreActors)
    local ksl = GetKismetSysLib()
    if not ksl or not Ctx.SafeIsValid(worldCtx) or not startLoc or not endLoc then
        return false, false
    end
    local outHit = {}
    local ok, hit = pcall(function()
        return ksl:LineTraceSingle(
            worldCtx,
            { X = startLoc.X, Y = startLoc.Y, Z = startLoc.Z },
            { X = endLoc.X, Y = endLoc.Y, Z = endLoc.Z },
            0,      -- ETraceTypeQuery::TraceTypeQuery1 (Visibility: walls, doors, floors)
            false,  -- bTraceComplex
            ignoreActors or {},
            0,      -- EDrawDebugTrace::None
            outHit,
            true,   -- bIgnoreSelf
            ZERO_LIN_COLOR,
            ZERO_LIN_COLOR,
            0.0
        )
    end)
    if ok and type(hit) == "boolean" then
        return true, hit
    end
    return false, false
end

local function IsStageSublevelStillLoaded()
    local mgm = FindFirstOf("BP_MapGenerateManager_C")
    if not Ctx.SafeIsValid(mgm) then return false end
    local alive = false
    pcall(function()
        local fn = mgm:GetFullName()
        if type(fn) == "string" and not fn:find("Default__", 1, true) then
            alive = (mgm:IsActorBeingDestroyed() ~= true)
        end
    end)
    return alive
end

local function GetActorLoc(actor)
    if not Ctx.SafeIsValid(actor) then return nil end
    local ok, loc = pcall(function() return actor:K2_GetActorLocation() end)
    if ok and loc then
        return { X = tonumber(loc.X) or 0.0, Y = tonumber(loc.Y) or 0.0, Z = tonumber(loc.Z) or 0.0 }
    end
    return nil
end

local function GetActorRot(actor)
    if not Ctx.SafeIsValid(actor) then return { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 } end
    local ok, rot = pcall(function() return actor:K2_GetActorRotation() end)
    if ok and rot then
        return { Pitch = 0.0, Yaw = tonumber(rot.Yaw) or 0.0, Roll = 0.0 }
    end
    return { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 }
end

local function Dist2D(a, b)
    local dx = (a.X or 0) - (b.X or 0)
    local dy = (a.Y or 0) - (b.Y or 0)
    return math.sqrt(dx * dx + dy * dy)
end

local function SafeFindFreeWarp(pawn, desired)
    local netLib = GetNetLib()
    if not netLib or not Ctx.SafeIsValid(pawn) or not desired then return nil end
    local ok, res = pcall(function()
        return netLib:SC2_FindFreeWarpLocation(pawn, { X = desired.X, Y = desired.Y, Z = desired.Z })
    end)
    if ok and res then
        return { X = tonumber(res.X) or desired.X, Y = tonumber(res.Y) or desired.Y, Z = tonumber(res.Z) or desired.Z }
    end
    return nil
end

local function SafeSetPlayerLoc(pawn, loc, rot)
    local netLib = GetNetLib()
    if not netLib or not Ctx.SafeIsValid(pawn) or not loc then return false end
    local yaw = (rot and tonumber(rot.Yaw)) or 0.0
    local ok = pcall(function()
        netLib:SC2_ServerSetPlayerLocation(
            pawn,
            { X = loc.X, Y = loc.Y, Z = loc.Z },
            { Pitch = 0.0, Yaw = yaw, Roll = 0.0 }
        )
    end)
    return ok
end

local function GetPCName(pc)
    local nm = (Ctx and Ctx.T) and Ctx.T("게스트") or "게스트"
    pcall(function()
        if Ctx.SafeIsValid(pc) and Ctx.SafeIsValid(pc.PlayerState) then
            local s = pc.PlayerState:GetPlayerName()
            if s then
                local str = (type(s) == "string") and s or s:ToString()
                if str and str ~= "" then nm = str end
            end
        end
    end)
    return nm
end

local function GetPCPawn(pc)
    if not Ctx.SafeIsValid(pc) then return nil end
    local p = nil
    pcall(function() p = pc:K2_GetPawn() end)
    if Ctx.SafeIsValid(p) then return p end
    pcall(function() p = pc.Pawn end)
    if Ctx.SafeIsValid(p) then return p end
    return nil
end

local function IsActorAlive(actor)
    if not Ctx.SafeIsValid(actor) then return false end
    local dying = false
    pcall(function()
        if actor:IsActorBeingDestroyed() == true then dying = true end
    end)
    if dying then return false end
    pcall(function()
        if actor.bActorIsBeingDestroyed == true then dying = true end
    end)
    return not dying
end

local function IsRemoteControllerAlive(pc)
    if not IsActorAlive(pc) then return false end
    local ok = false
    pcall(function()
        local ps = pc.PlayerState
        if not IsActorAlive(ps) then return end
        if ps.bIsInactive == true then return end
        -- On ListenServer Host, a connected remote PlayerController always has a valid UNetConnection (Player / NetConnection).
        -- When a guest disconnects, UE clears Player/NetConnection & PlayerState immediately while the UObject awaits GC.
        if Ctx.IsRoomHost() then
            local hasConn = Ctx.SafeIsValid(pc.Player) or Ctx.SafeIsValid(pc.NetConnection)
            if not hasConn then return end
        end
        ok = true
    end)
    return ok
end

local CtrlCache = {
    time = -100, localPC = nil, remotes = {},
    nonCdo = {}, cdo = {},
    lobbyOpenAt = -100, lobbyOpenVal = false,
    tunedRep = {},
}

local function GetAllControllers(forceRefresh)
    local now = os.clock()
    if (not forceRefresh) and (now - CtrlCache.time) < 1.25 then
        local locOk = (CtrlCache.localPC == nil) or IsActorAlive(CtrlCache.localPC)
        if locOk then
            local validRem = {}
            local allOk = true
            for _, pc in ipairs(CtrlCache.remotes) do
                if IsRemoteControllerAlive(pc) then
                    validRem[#validRem + 1] = pc
                else
                    allOk = false
                    break
                end
            end
            if allOk then
                return CtrlCache.localPC, validRem
            end
        end
    end

    local localPC = nil
    local remotes = {}
    local list = FindAllOf("SC2PlayerController")
    if type(list) == "table" then
        for _, pc in ipairs(list) do
            if IsActorAlive(pc) then
                local addr = pc:GetAddress()
                local isCdo = CtrlCache.cdo[addr] == true
                if (not isCdo) and (not CtrlCache.nonCdo[addr]) then
                    pcall(function()
                        local fn = pc:GetFullName()
                        if type(fn) == "string" and fn:find("Default__", 1, true) then
                            isCdo = true
                            CtrlCache.cdo[addr] = true
                        else
                            CtrlCache.nonCdo[addr] = true
                        end
                    end)
                end
                if not isCdo then
                    local isLoc = false
                    pcall(function() isLoc = pc:IsLocalController() == true end)
                    if isLoc then
                        localPC = pc
                    elseif IsRemoteControllerAlive(pc) then
                        remotes[#remotes + 1] = pc
                    end
                end
            end
        end
    end
    CtrlCache.time = now
    CtrlCache.localPC = localPC
    CtrlCache.remotes = remotes
    return localPC, remotes
end

local function GetHostPawnAndTransform()
    local localPC = select(1, GetAllControllers())
    local pawn = GetPCPawn(localPC)
    if not Ctx.SafeIsValid(pawn) then
        local gi = Ctx.GetGameInstance()
        if Ctx.SafeIsValid(gi) and Ctx.SafeIsValid(gi.PlayerPawn) then
            pawn = gi.PlayerPawn
        end
    end
    if Ctx.SafeIsValid(pawn) then
        return pawn, GetActorLoc(pawn), GetActorRot(pawn)
    end
    return nil, nil, { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 }
end

local function GetStageStartActorTransform()
    if ActiveStageSync and ActiveStageSync.startAnchor then
        return nil, ActiveStageSync.startAnchor, ActiveStageSync.startRot or { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 }
    end
    local gs = Ctx.GetGameState()
    local mgm = nil
    if Ctx.SafeIsValid(gs) then pcall(function() mgm = gs.MapGenerateManagerRef end) end
    if not Ctx.SafeIsValid(mgm) then mgm = FindFirstOf("BP_MapGenerateManager_C") end
    if Ctx.SafeIsValid(mgm) then
        local sa = nil
        pcall(function() sa = mgm["Player Start Actor"] end)
        if Ctx.SafeIsValid(sa) then
            local loc, rot = GetActorLoc(sa), GetActorRot(sa)
            if loc and ActiveStageSync then
                ActiveStageSync.startAnchor = loc
                ActiveStageSync.startRot = rot
            end
            return sa, loc, rot
        end
    end
    return nil, nil, { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 }
end

-- =============================================================================
-- 1. Player-to-Player Capsule No-Block (Prevents 5+ players wedging/sticking)
-- =============================================================================
local function ApplyPlayerPairNoBlock(force)
    if Ctx.Config.multiExpandMode ~= 1 then return 0 end
    local pawns = {}
    local addrs = {}
    local list = FindAllOf("BP_Player_C")
    if type(list) == "table" then
        for _, p in ipairs(list) do
            if Ctx.SafeIsValid(p) and Ctx.SafeIsValid(p.CapsuleComponent) and not (IsPawnHiding and IsPawnHiding(p)) then
                pawns[#pawns + 1] = p
                addrs[#addrs + 1] = tostring(p:GetAddress())
            end
        end
    end
    if #pawns < 2 then
        LastNoBlockSig = ""
        return #pawns
    end
    table.sort(addrs)
    local sig = table.concat(addrs, ",")
    local now = os.clock()
    if (not force) and sig == LastNoBlockSig and (now - LastNoBlockForceTime) < 10.0 then
        return #pawns
    end
    LastNoBlockSig = sig
    LastNoBlockForceTime = now
    for i = 1, #pawns do
        local capA = pawns[i].CapsuleComponent
        for j = i + 1, #pawns do
            pcall(function()
                capA:IgnoreActorWhenMoving(pawns[j], true)
                pawns[j].CapsuleComponent:IgnoreActorWhenMoving(pawns[i], true)
            end)
        end
    end
    return #pawns
end

-- =============================================================================
-- 1b. UE5 ListenServer / Guest Bandwidth, Replication & Low-Spec PC Optimizer
--   - guestPerfMode: 0=OFF, 1=Balanced (30Hz + 100KB/s + 20Hz enemy / 75m cull + anti-rubberband),
--                    2=Low-Spec Guest Max Savings (25Hz + 15Hz enemy / 55m cull + 20Hz player)
--     Keeps generous per-guest byte cap (100-120KB/s instead of vanilla 4KB/s choke!) while
--     avoiding 60Hz+ImmediateAck EOS-Relay packet floods & 100Hz whole-map enemy spam!
--   - lowSpecPerfMode: 0=OFF (restores original UGameUserSettings),
--                      1=Medium (disables remote players' dynamic shadow-casting lights + GI/Refl/Shadow=Low),
--                      2=Ultra (all scalability=0 + 75% render scale + remote player mesh shadows off)
-- =============================================================================
local TARGET_TOTAL_BANDWIDTH = 2400000 -- 2.4 MB/s total pool (scales with maxLobbyPlayers)
local TARGET_MIN_DYN_BW      = 40000   -- 40 KB/s minimum floor (vanilla was 4 KB/s!)
local TARGET_MAX_CLIENT_RATE = 120000  -- 120 KB/s per-client ceiling (EOS P2P/Relay friendly)
local TARGET_NET_SPEED       = 100000  -- 100 KB/s active connection speed

local function GetGuestPerfMode()
    local m = Ctx and Ctx.Config and tonumber(Ctx.Config.guestPerfMode)
    if m == nil then return 1 end
    m = math.floor(m + 0.5)
    if m < 0 then m = 0 elseif m > 2 then m = 2 end
    return m
end

local function GetLowSpecPerfMode()
    local m = Ctx and Ctx.Config and tonumber(Ctx.Config.lowSpecPerfMode)
    if m == nil then return 0 end
    m = math.floor(m + 0.5)
    if m < 0 then m = 0 elseif m > 2 then m = 2 end
    return m
end

local function ApplyNetSpeedToConn(conn)
    if not Ctx.SafeIsValid(conn) then return false end
    local changed = false
    pcall(function()
        local cur = tonumber(conn.CurrentNetSpeed) or 0
        if cur > 0 and cur < TARGET_NET_SPEED then
            conn.CurrentNetSpeed = TARGET_NET_SPEED
            changed = true
        end
        local cis = tonumber(conn.ConfiguredInternetSpeed) or 0
        if cis < TARGET_MAX_CLIENT_RATE then
            conn.ConfiguredInternetSpeed = TARGET_MAX_CLIENT_RATE
            changed = true
        end
        local cls = tonumber(conn.ConfiguredLanSpeed) or 0
        if cls < TARGET_MAX_CLIENT_RATE then
            conn.ConfiguredLanSpeed = TARGET_MAX_CLIENT_RATE
            changed = true
        end
    end)
    return changed
end

local function OptimizeStageActorReplication(force)
    if Ctx.Config.multiExpandMode ~= 1 then return end
    if not Ctx.IsRoomHost() then return end

    local perfMode = GetGuestPerfMode()
    if perfMode == 0 then return end

    local now = os.clock()
    if (not force) and (now - LastRepOptTime) < 8.0 then return end
    LastRepOptTime = now
    if force then CtrlCache.tunedRep = {} end

    local playerFreq    = (perfMode == 2) and 20.0 or 30.0
    local playerMinFreq = (perfMode == 2) and 4.0  or 5.0

    local tunedPlayers, tunedEnemies = 0, 0

    -- 1. Cap BP_Player_C NetUpdateFrequency (100Hz -> 30/20Hz; never distance-cull players so markers/revive/chat always work)
    pcall(function()
        local list = FindAllOf("BP_Player_C")
        if type(list) ~= "table" then return end
        for _, p in ipairs(list) do
            if IsActorAlive(p) then
                local addr = p:GetAddress()
                if CtrlCache.tunedRep[addr] ~= playerFreq then
                    pcall(function()
                        local curF = tonumber(p.NetUpdateFrequency) or 100.0
                        if curF > playerFreq + 0.5 then
                            p:SetNetUpdateFrequency(playerFreq)
                            p:SetMinNetUpdateFrequency(playerMinFreq)
                            tunedPlayers = tunedPlayers + 1
                        end
                        CtrlCache.tunedRep[addr] = playerFreq
                    end)
                end
            end
        end
    end)

    -- 2. Dynamic Density-Scaled Enemy Replication (cuts ListenServer CPU & Guest EOS bandwidth 50-70% when 20-80+ enemies are active!)
    local enemyFreq, enemyMinFreq, enemyCullDist = (perfMode == 2) and 15.0 or 20.0, (perfMode == 2) and 2.0 or 4.0, (perfMode == 2) and 5500.0 or 7500.0
    if ActiveStageSync then
        pcall(function()
            local enemies = FindAllOf("SC2EnemyCharacter")
            if type(enemies) ~= "table" then return end
            local liveEnemies = {}
            for _, e in ipairs(enemies) do
                if IsActorAlive(e) then
                    local addr = e:GetAddress()
                    if not CtrlCache.cdo[addr] then
                        if not CtrlCache.nonCdo[addr] then
                            local fn = ""
                            pcall(function() fn = e:GetFullName() end)
                            if type(fn) == "string" and fn:find("Default__", 1, true) then
                                CtrlCache.cdo[addr] = true
                            else
                                CtrlCache.nonCdo[addr] = true
                            end
                        end
                        if CtrlCache.nonCdo[addr] then
                            liveEnemies[#liveEnemies + 1] = e
                        end
                    end
                end
            end
            local eCnt = #liveEnemies
            if eCnt > 35 then
                enemyFreq     = (perfMode == 2) and 10.0 or 12.0
                enemyMinFreq  = 2.0
                enemyCullDist = (perfMode == 2) and 3800.0 or 5000.0
            elseif eCnt > 15 then
                enemyFreq     = (perfMode == 2) and 12.0 or 15.0
                enemyMinFreq  = 2.0
                enemyCullDist = (perfMode == 2) and 4500.0 or 6000.0
            end
            local enemyCullSq = enemyCullDist * enemyCullDist
            local repSig = enemyFreq * 10000 + math.floor(enemyCullDist)

            for _, e in ipairs(liveEnemies) do
                local addr = e:GetAddress()
                if CtrlCache.tunedRep[addr] ~= repSig then
                    pcall(function()
                        local curF = tonumber(e.NetUpdateFrequency) or 100.0
                        local changed = false
                        if curF > enemyFreq + 0.5 then
                            e:SetNetUpdateFrequency(enemyFreq)
                            e:SetMinNetUpdateFrequency(enemyMinFreq)
                            changed = true
                        end
                        if e.bAlwaysRelevant ~= true then
                            -- Exempt BP_Enemy_Mizuchi from aggressive NetCullDistanceSquared reduction:
                            -- culling & respawning Mizuchi on Guests resets its OnRep_SC2_MizuchiLook state (locking NeerTrigger OFF)
                            -- and can leave NULL at PlayerState.NeerEnemyList[0], tripping vanilla CheckNeerEnemy's stuck-heartbeat bug!
                            local isMizuchi = false
                            local eFn = ""
                            pcall(function() eFn = e:GetFullName() end)
                            if type(eFn) == "string" and eFn:find("BP_Enemy_Mizuchi", 1, true) then
                                isMizuchi = true
                            end
                            if not isMizuchi then
                                local curSq = tonumber(e.NetCullDistanceSquared) or 0
                                if curSq == 0 or curSq > enemyCullSq + 1000.0 then
                                    e:SetNetCullDistanceSquared(enemyCullSq)
                                    changed = true
                                end
                            end
                        end
                        CtrlCache.tunedRep[addr] = repSig
                        if changed then tunedEnemies = tunedEnemies + 1 end
                    end)
                end
            end
        end)
    end

    if tunedPlayers > 0 or tunedEnemies > 0 then
        Ctx.Log("MultiExpand: Replication optimized (mode=%d, players=%d@%.0fHz, enemies=%d@%.0fHz/%.0fm)",
            perfMode, tunedPlayers, playerFreq, tunedEnemies, enemyFreq, enemyCullDist / 100.0)
    end
end

local function OptimizeMultiplayerNetBandwidth(force)
    if Ctx.Config.multiExpandMode ~= 1 then return end
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) or not Ctx.IsMultiplayer(gi) then return end

    local perfMode = GetGuestPerfMode()
    local now = os.clock()
    local _, remotes = GetAllControllers()
    local remCnt = #remotes
    if (not force) and (remCnt == LastNetOptConnCount) and (now - LastNetOptTime) < 10.0 then
        return
    end
    LastNetOptTime = now
    LastNetOptConnCount = remCnt

    if perfMode == 0 then return end

    -- 30Hz (Balanced) / 25Hz (Low-Spec Max Savings) avoids 60Hz+ImmediateAck EOS-Relay packet floods on slow guest PCs!
    local targetTick    = (perfMode == 2) and 25 or 30
    local targetPosErr2 = (perfMode == 2) and 64.0 or 25.0 -- 5cm / 8cm tolerance vs vanilla 1.7cm (reduces rubberbanding!)

    local boostedConns = 0
    local touchedMgr = false
    local touchedDrv = false

    -- 1. Tune AGameNetworkManager (CDO + live instances) so UpdateNetSpeeds never re-clamps guests to 4 KB/s
    local cfgMaxP = (M.GetConfiguredMaxLobbyPlayers and M.GetConfiguredMaxLobbyPlayers()) or 16
    local targetTotalBw = math.max(TARGET_TOTAL_BANDWIDTH, cfgMaxP * TARGET_MAX_CLIENT_RATE)
    local function tuneGnm(gnm)
        if not Ctx.SafeIsValid(gnm) then return end
        pcall(function()
            if (tonumber(gnm.TotalNetBandwidth) or 0) < targetTotalBw then
                gnm.TotalNetBandwidth = targetTotalBw
                touchedMgr = true
            end
            if (tonumber(gnm.MinDynamicBandwidth) or 0) < TARGET_MIN_DYN_BW then
                gnm.MinDynamicBandwidth = TARGET_MIN_DYN_BW
                touchedMgr = true
            end
            if (tonumber(gnm.MaxDynamicBandwidth) or 0) < TARGET_MAX_CLIENT_RATE then
                gnm.MaxDynamicBandwidth = TARGET_MAX_CLIENT_RATE
                touchedMgr = true
            end
            if (tonumber(gnm.AdjustedNetSpeed) or 0) < TARGET_NET_SPEED then
                gnm.AdjustedNetSpeed = TARGET_NET_SPEED
                touchedMgr = true
            end
            if (tonumber(gnm.ClientNetSendMoveThrottleOverPlayerCount) or 0) < 24 then
                gnm.ClientNetSendMoveThrottleOverPlayerCount = 24
                touchedMgr = true
            end
            local curErr = tonumber(gnm.MAXPOSITIONERRORSQUARED) or 3.0
            if math.abs(curErr - targetPosErr2) > 0.5 then
                gnm.MAXPOSITIONERRORSQUARED = targetPosErr2
                touchedMgr = true
            end
        end)
    end
    pcall(function() tuneGnm(StaticFindObject("/Script/Engine.Default__GameNetworkManager")) end)
    pcall(function()
        local list = FindAllOf("GameNetworkManager")
        if type(list) == "table" then
            for _, gnm in ipairs(list) do tuneGnm(gnm) end
        end
    end)

    -- 2. Tune live UNetDriver (EOS/IpNetDriver, skipping DemoNetDriver) & all active Client/Server UNetConnections
    pcall(function()
        local drivers = FindAllOf("NetDriver")
        if type(drivers) ~= "table" then return end
        for _, nd in ipairs(drivers) do
            if Ctx.SafeIsValid(nd) then
                local fn = ""
                pcall(function() fn = nd:GetFullName() end)
                if type(fn) == "string" and not fn:find("Default__", 1, true) and not fn:find("DemoNetDriver", 1, true) then
                    pcall(function()
                        if (tonumber(nd.MaxInternetClientRate) or 0) < TARGET_MAX_CLIENT_RATE then
                            nd.MaxInternetClientRate = TARGET_MAX_CLIENT_RATE
                            touchedDrv = true
                        end
                        if (tonumber(nd.MaxClientRate) or 0) < TARGET_MAX_CLIENT_RATE then
                            nd.MaxClientRate = TARGET_MAX_CLIENT_RATE
                            touchedDrv = true
                        end
                        if (tonumber(nd.NetServerMaxTickRate) or 0) ~= targetTick then
                            nd.NetServerMaxTickRate = targetTick
                            touchedDrv = true
                        end
                        if (tonumber(nd.MaxNetTickRate) or 0) < targetTick then
                            nd.MaxNetTickRate = targetTick
                            touchedDrv = true
                        end
                        if nd.bSendImmediateAcks == true then
                            nd.bSendImmediateAcks = false
                            touchedDrv = true
                        end
                        if (tonumber(nd.InitialConnectTimeout) or 0) < 180.0 then
                            nd.InitialConnectTimeout = 180.0
                            touchedDrv = true
                        end
                        if (tonumber(nd.ConnectionTimeout) or 0) < 180.0 then
                            nd.ConnectionTimeout = 180.0
                            touchedDrv = true
                        end
                    end)
                    pcall(function()
                        if Ctx.SafeIsValid(nd.ServerConnection) and ApplyNetSpeedToConn(nd.ServerConnection) then
                            boostedConns = boostedConns + 1
                        end
                    end)
                    pcall(function()
                        local cc = nd.ClientConnections
                        if not cc then return end
                        if type(cc) == "table" then
                            for _, conn in ipairs(cc) do
                                if ApplyNetSpeedToConn(conn) then boostedConns = boostedConns + 1 end
                            end
                        else
                            cc:ForEach(function(_, elem)
                                local conn = elem:get()
                                if ApplyNetSpeedToConn(conn) then boostedConns = boostedConns + 1 end
                            end)
                        end
                    end)
                end
            end
        end
    end)

    if touchedMgr or touchedDrv or boostedConns > 0 then
        Ctx.Log("MultiExpand: NetBandwidth optimized (mode=%d, conns=%d, remotes=%d, netSpeed=%d B/s, maxRate=%d B/s, tick=%dHz, posErr2=%.0f)",
            perfMode, boostedConns, remCnt, TARGET_NET_SPEED, TARGET_MAX_CLIENT_RATE, targetTick, targetPosErr2)
    end
end

-- =============================================================================
-- 1b2. Local Low-Spec PC GPU/CPU Optimizer (Shipping-Safe UGameUserSettings + Remote Light Shadow Cull!)
-- Works on BOTH Host and modded Guests; disabling shadow-casting on OTHER players' lanterns/flashlights
-- eliminates N dynamic shadow-map passes per frame in 5-16 player rooms!
-- =============================================================================
local function CullRemotePlayerDynamicShadows(mode)
    local localPC = select(1, GetAllControllers())
    local localPawn = GetPCPawn(localPC)
    local localPawnAddr = Ctx.SafeIsValid(localPawn) and localPawn:GetAddress() or 0
    local disableLightShadows = (mode >= 1)
    local disableMeshShadows  = (mode >= 2)
    local touched = 0
    local lightCls = StaticFindObject("/Script/Engine.LightComponentBase")

    -- Iterate ONLY remote BP_Player_C pawns (2-16 actors) instead of scanning all 600+ map LightComponentBase objects!
    pcall(function()
        local pawns = FindAllOf("BP_Player_C")
        if type(pawns) ~= "table" then return end
        for _, p in ipairs(pawns) do
            if IsActorAlive(p) and p:GetAddress() ~= localPawnAddr then
                if Ctx.SafeIsValid(lightCls) and p.K2_GetComponentsByClass then
                    local okC, comps = pcall(function() return p:K2_GetComponentsByClass(lightCls) end)
                    if okC and comps then
                        local function handleLight(lc)
                            if not Ctx.SafeIsValid(lc) then return end
                            pcall(function()
                                local wantCast = not disableLightShadows
                                if (lc.CastShadows == true) ~= wantCast then
                                    lc:SetCastShadows(wantCast)
                                    lc.CastDynamicShadows = wantCast
                                    touched = touched + 1
                                end
                            end)
                        end
                        if type(comps) == "table" then
                            for _, lc in ipairs(comps) do handleLight(lc) end
                        else
                            pcall(function() comps:ForEach(function(_, elem) handleLight(elem:get()) end) end)
                        end
                    end
                end
                if mode == 0 or disableMeshShadows then
                    pcall(function()
                        local mesh = p.Mesh
                        if Ctx.SafeIsValid(mesh) then
                            local wantCast = not disableMeshShadows
                            if (mesh.CastShadow == true) ~= wantCast then
                                mesh:SetCastShadow(wantCast)
                                touched = touched + 1
                            end
                        end
                    end)
                end
            end
        end
    end)
    return touched
end

local function ApplyLocalLowSpecPerfMode(force)
    local mode = GetLowSpecPerfMode()
    local now = os.clock()

    if mode ~= LastLowSpecAppliedMode or force then
        LastLowSpecAppliedMode = mode
        pcall(function()
            local cdo = StaticFindObject("/Script/Engine.Default__GameUserSettings")
            local gus = Ctx.SafeIsValid(cdo) and cdo:GetGameUserSettings() or nil
            if Ctx.SafeIsValid(gus) then
                if mode > 0 and not SavedUserSettingsSnap then
                    SavedUserSettingsSnap = {
                        shadow = tonumber(gus:GetShadowQuality()) or 2,
                        gi     = tonumber(gus:GetGlobalIlluminationQuality()) or 2,
                        refl   = tonumber(gus:GetReflectionQuality()) or 2,
                        vfx    = tonumber(gus:GetVisualEffectQuality()) or 2,
                        pp     = tonumber(gus:GetPostProcessingQuality()) or 2,
                        foliage= tonumber(gus:GetFoliageQuality()) or 2,
                        shading= tonumber(gus:GetShadingQuality()) or 2,
                        res    = tonumber(gus:GetResolutionScaleNormalized()) or 1.0,
                    }
                end
                if mode == 1 then
                    gus:SetShadowQuality(0)
                    gus:SetGlobalIlluminationQuality(0)
                    gus:SetReflectionQuality(0)
                    gus:SetVisualEffectQuality(1)
                    gus:SetPostProcessingQuality(1)
                    gus:SetFoliageQuality(0)
                    gus:SetShadingQuality(1)
                    gus:ApplyNonResolutionSettings()
                elseif mode == 2 then
                    gus:SetShadowQuality(0)
                    gus:SetGlobalIlluminationQuality(0)
                    gus:SetReflectionQuality(0)
                    gus:SetVisualEffectQuality(0)
                    gus:SetPostProcessingQuality(0)
                    gus:SetFoliageQuality(0)
                    gus:SetShadingQuality(0)
                    gus:SetResolutionScaleNormalized(0.75)
                    gus:ApplyNonResolutionSettings()
                elseif mode == 0 and SavedUserSettingsSnap then
                    gus:SetShadowQuality(SavedUserSettingsSnap.shadow)
                    gus:SetGlobalIlluminationQuality(SavedUserSettingsSnap.gi)
                    gus:SetReflectionQuality(SavedUserSettingsSnap.refl)
                    gus:SetVisualEffectQuality(SavedUserSettingsSnap.vfx)
                    gus:SetPostProcessingQuality(SavedUserSettingsSnap.pp)
                    gus:SetFoliageQuality(SavedUserSettingsSnap.foliage)
                    gus:SetShadingQuality(SavedUserSettingsSnap.shading)
                    gus:SetResolutionScaleNormalized(SavedUserSettingsSnap.res)
                    gus:ApplyNonResolutionSettings()
                    SavedUserSettingsSnap = nil
                end
            end
        end)
        local culled = CullRemotePlayerDynamicShadows(mode)
        LastRemoteLightCullTime = now
        Ctx.Log("MultiExpand: Applied Local LowSpecPerfMode = %d (remoteShadowComponents=%d)", mode, culled)
    elseif mode > 0 and (now - LastRemoteLightCullTime) >= 10.0 then
        LastRemoteLightCullTime = now
        CullRemotePlayerDynamicShadows(mode)
    end
end

-- =============================================================================
-- 1c. Stray Exit-Countdown, Goal & AfterArea Cleanup (Fixes Post-Custom-Clear Chain!)
-- Prevents:
--   1. Lingering 300s "Head to the exit!" countdown after returning to Base
--   2. Base countdown reaching 0 -> accidental GoalLevel / MagatamaCharengeGameOver -> AfterArea
--   3. Stale PlayerState.IsInAfterArea=true & GameState.IsGoal=true breaking ReturnToBase & interactions!
-- =============================================================================
local function CleanupStrayCountdownAndGoalState(isBase, broadcastToGuests)
    local gs = Ctx.GetGameState()
    local gi = Ctx.GetGameInstance()
    local cleaned = false

    if Ctx.SafeIsValid(gs) then
        pcall(function()
            local cnt = tonumber(gs.MagatamaCarengeTimer_Counter) or 0
            if cnt > 0.001 then
                cleaned = true
            end
            gs["Start/StopMagatamaCountdown"](gs, false)
            gs.MagatamaCarengeTimer_Counter = 0.0
            gs.IsGoal = false
            gs.WaightingMagatamaResultByDeath = false
            gs.MagatamaCharengeResultBlockFlag = false
        end)
        if isBase then
            local runLib = GetRunStateLib()
            if runLib then
                pcall(function() runLib:SC2_RunReset(gs) end)
            end
        end
    end

    -- Remove any stray Widget_MagatamaCharenge_Timer_C widgets from viewport & UIManager.GamingUI
    pcall(function()
        local timers = FindAllOf("Widget_MagatamaCharenge_Timer_C")
        if type(timers) == "table" then
            for _, tw in ipairs(timers) do
                if Ctx.SafeIsValid(tw) then
                    local fn = ""
                    pcall(function() fn = tw:GetFullName() end)
                    if type(fn) == "string" and not fn:find("Default__", 1, true) then
                        local inVp = false
                        pcall(function() inVp = tw:IsInViewport() == true end)
                        if inVp then cleaned = true end
                        pcall(function() tw:RemoveFromParent() end)
                    end
                end
            end
        end
    end)
    pcall(function()
        local ui = Ctx.SafeIsValid(gi) and gi.UIManager or FindFirstOf("BP_UIMAnager_C")
        if Ctx.SafeIsValid(ui) and Ctx.SafeIsValid(ui.GamingUI) then
            local tw = ui.GamingUI.Widget_MagatamaCharengeTimer
            if Ctx.SafeIsValid(tw) then
                cleaned = true
                pcall(function() tw:RemoveFromParent() end)
                pcall(function() ui.GamingUI.Widget_MagatamaCharengeTimer = nil end)
            end
        end
    end)

    -- Broadcast Start/StopMagatamaCountdown(false) to ALL remote guests (fixes vanilla SC2_RunReset_Inner forgetting StopCountdown!)
    if broadcastToGuests and Ctx.IsRoomHost() and Ctx.SafeIsValid(gs) then
        local _, remotes = GetAllControllers()
        for _, pc in ipairs(remotes) do
            pcall(function()
                pc:ClientSC2Call(gs, FName("Start/StopMagatamaCountdown"), {}, { "false" })
            end)
        end
    end

    return cleaned
end

local function ResetAfterAreaAndStageState(gi, isStage)
    local clearedAny = false
    -- Clear stale IsInAfterArea on all PlayerStates (vanilla LoadLevelStream only clears it for Base, NEVER for Stages!)
    local psList = {}
    pcall(function()
        local localPC = select(1, GetAllControllers())
        if Ctx.SafeIsValid(localPC) and Ctx.SafeIsValid(localPC.PlayerState) then
            psList[#psList + 1] = localPC.PlayerState
        end
    end)
    pcall(function()
        local allPs = FindAllOf("PlayerState_ShadowCorridor2_C")
        if type(allPs) == "table" then
            for _, ps in ipairs(allPs) do
                if IsActorAlive(ps) then
                    local fn = ""
                    pcall(function() fn = ps:GetFullName() end)
                    if type(fn) == "string" and not fn:find("Default__", 1, true) then
                        psList[#psList + 1] = ps
                    end
                end
            end
        end
    end)
    for _, ps in ipairs(psList) do
        pcall(function()
            if ps.IsInAfterArea == true then
                ps.IsInAfterArea = false
                clearedAny = true
            end
            if isStage and ps.IsInBaseArea == true then
                ps.IsInBaseArea = false
                clearedAny = true
            end
        end)
    end

    local gs = Ctx.GetGameState()
    if Ctx.SafeIsValid(gs) then
        pcall(function()
            if gs.IsGoal == true then
                gs.IsGoal = false
                clearedAny = true
            end
            gs.WaightingMagatamaResultByDeath = false
            gs.MagatamaCharengeResultBlockFlag = false
        end)
    end

    -- Restore ResouseUI / GamingUI visibility if previously collapsed by LoadLevel_FromResultMenu (AfterArea)
    if isStage and clearedAny then
        pcall(function()
            local ui = Ctx.SafeIsValid(gi) and gi.UIManager or FindFirstOf("BP_UIMAnager_C")
            if Ctx.SafeIsValid(ui) then
                if Ctx.SafeIsValid(ui.ResouseUI) then
                    pcall(function() ui.ResouseUI:SetVisibility(0) end) -- ESlateVisibility::Visible
                end
                if Ctx.SafeIsValid(ui.GamingUI) then
                    pcall(function() ui.GamingUI:SetVisibility(0) end)
                end
            end
        end)
        Ctx.Log("MultiExpand: Cleared stale AfterArea/Goal flags (IsInAfterArea=false, IsGoal=false, restored ResouseUI)")
    end
    return clearedAny
end

function LJ.GetSpawnMode()
    local m = Ctx and Ctx.Config and tonumber(Ctx.Config.lateJoinSpawnMode)
    if m == nil then return 0 end
    m = math.floor(m)
    if m < 0 or m > 2 then return 0 end
    return m
end

function LJ.GetSpawnModeLabel(mode)
    local m = (mode ~= nil) and mode or LJ.GetSpawnMode()
    local T = (Ctx and Ctx.T) or function(s) return s end
    if m == 1 then return T("달팽이/관전 (바람·나무 관전)") end
    if m == 2 then return T("달팽이 전용 (바람·나무 생존)") end
    return T("생존 스폰 (기본)")
end

function LJ.IsNonSnailBossLevel(lvl)
    local n = tonumber(lvl) or 0
    if n == LJ.LEVEL_BOSS_WIND or n == LJ.LEVEL_BOSS_TREE then return true end
    local foundNonSnail = false
    pcall(function()
        local w = FindFirstOf("World")
        if Ctx.SafeIsValid(w) then
            local sls = w.StreamingLevels
            if sls then
                sls:ForEach(function(_, elem)
                    local sl = nil
                    pcall(function() sl = elem:get() end)
                    if Ctx.SafeIsValid(sl) then
                        local loaded = false
                        pcall(function() loaded = sl:IsLevelLoaded() == true end)
                        if loaded then
                            local nm = ""
                            pcall(function() nm = tostring(sl:GetWorldAssetPackageFName():ToString()) end)
                            if nm:find("Level6_", 1, true) or nm:find("Level10_", 1, true) then
                                foundNonSnail = true
                            end
                        end
                    end
                end)
            end
        end
    end)
    return foundNonSnail
end

function LJ.IsPawnSnail(pawn)
    if not IsActorAlive(pawn) then return false end
    local isSnail = false
    pcall(function()
        local fn = pawn:GetFullName()
        if type(fn) == "string" and (fn:find("SC2Snail", 1, true) or fn:find("PlayerSnail", 1, true)) then
            isSnail = true
        end
    end)
    if not isSnail then
        pcall(function()
            local cls = pawn:GetClass()
            if Ctx.SafeIsValid(cls) then
                local cn = cls:GetFullName()
                if type(cn) == "string" and (cn:find("SC2Snail", 1, true) or cn:find("PlayerSnail", 1, true)) then
                    isSnail = true
                end
            end
        end)
    end
    return isSnail
end

function LJ.IsSpectatorPc(pc)
    if not Ctx.SafeIsValid(pc) then return false end
    if LJ.spectatorAddrs[pc:GetAddress()] ~= nil then return true end
    local p = GetPCPawn(pc)
    if LJ.IsPawnSnail(p) then return true end
    return false
end

function LJ.IsSpectatorPsAddr(psAddr)
    if not psAddr or psAddr == 0 then return nil end
    for _, rec in pairs(LJ.spectatorAddrs) do
        if rec and rec.psAddr == psAddr then
            return rec.mode or "spectator"
        end
    end
    return nil
end

function LJ.HasAnyAliveTeammate(excludePcAddr)
    local function isPcAlive(pc)
        if not Ctx.SafeIsValid(pc) then return false end
        local p = GetPCPawn(pc)
        if (not IsActorAlive(p)) or LJ.IsPawnSnail(p) then return false end
        local deadOrSpec = false
        pcall(function()
            local ps = pc.PlayerState
            if Ctx.SafeIsValid(ps) then
                if ps.IsDead_waitingRevive == true then deadOrSpec = true end
                if (tonumber(ps.Life) or 1) <= 0 then deadOrSpec = true end
                if ps.IsSpectator and ps:IsSpectator() == true then deadOrSpec = true end
            end
        end)
        return not deadOrSpec
    end
    local localPC, remotes = GetAllControllers()
    if Ctx.SafeIsValid(localPC) and localPC:GetAddress() ~= excludePcAddr then
        if isPcAlive(localPC) then return true end
    end
    for _, rpc in ipairs(remotes) do
        local a = rpc:GetAddress()
        if a ~= excludePcAddr and (not LJ.spectatorAddrs[a]) then
            if isPcAlive(rpc) then return true end
        end
    end
    return false
end

-- =============================================================================
-- 3a. Mid-Game Join Magatama State Sync & Anti-Overflow Altar Protection
--     Vanilla GameState_ShadowCorridor2::MagatamaAmounts is NON-replicated and
--     BP_Magatama/BP_GoalDaiza check exact equality (3 Easy / 5 Normal+).
--     Late-joiners start at 0 with already-collected BP_Magatama_C uncollected;
--     if they pick one up, Host overflows to 6..8 and nobody can offer at altar!
-- =============================================================================
LJ.takenMagLocs = {}
LJ.takenMagAddrs = {}
LJ.lastValidMagCount = 0
LJ.magCapSynced = nil
LJ.magLastBroadcastAt = 0

function LJ.ResetMagState()
    LJ.takenMagLocs = {}
    LJ.takenMagAddrs = {}
    LJ.lastValidMagCount = 0
    LJ.magCapSynced = nil
    LJ.magLastBroadcastAt = 0
    LJ.lastTimerSyncAt = 0
    LJ.magGameOverRelayedSync = nil
    LJ.magQuitRelayedSync = nil
end

function LJ.GetRequiredMagatamaCap(gi)
    if not Ctx or not Ctx.SafeIsValid(gi) then return nil end
    local gm = tonumber(gi.CurrentGameMode) or 0
    if gm == 1 then return nil end -- Magatama Challenge is uncapped
    local lvl = tonumber(gi.CurrentLevel) or 0
    if lvl == 9 or lvl == 13 or lvl == 14 or lvl == 17 then return nil end -- Boss stages & Secret Room have no altar cap
    local diff = 1
    pcall(function() diff = tonumber(gi.CurrentDificulty) or 1 end)
    return (diff == 0) and 3 or 5
end

-- Periodically aligns Vanilla Guests' local MagatamaCarengeTimer_Counter with Host during Magatama Challenge (GameMode==1)
function LJ.SyncMagatamaChallengeTimerIfNeeded(gi, gs, now)
    if not Ctx.IsRoomHost() or not ActiveStageSync then return end
    if not Ctx.SafeIsValid(gi) or not Ctx.SafeIsValid(gs) then return end
    if (tonumber(gi.CurrentGameMode) or 0) ~= 1 then return end
    if (now - (LJ.lastTimerSyncAt or 0)) < 2.5 then return end
    local curTimer = 0.0
    pcall(function() curTimer = tonumber(gs.MagatamaCarengeTimer_Counter) or 0.0 end)
    if curTimer <= 0.1 then return end
    LJ.lastTimerSyncAt = now
    local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
    if not Ctx.SafeIsValid(netLib) then return end
    local tStr = string.format("%.2f", curTimer)
    local _, remotes = GetAllControllers()
    for _, pc in ipairs(remotes) do
        if M.IsGuestReadyForStageRpcs(pc) then
            pcall(function()
                pc:ClientSC2Call(netLib, FName("SC2_SetVarFromText"), { gs }, { "MagatamaCarengeTimer_Counter", tStr })
            end)
        end
    end
end

function LJ.GetTakenMagTime(addr, loc)
    if addr and LJ.takenMagAddrs[addr] then
        return LJ.takenMagAddrs[addr]
    end
    if loc then
        for _, t in ipairs(LJ.takenMagLocs) do
            local dx = (t.X or 0) - (loc.X or 0)
            local dy = (t.Y or 0) - (loc.Y or 0)
            local dz = (t.Z or 0) - (loc.Z or 0)
            if (dx * dx + dy * dy + dz * dz) <= (125.0 * 125.0) then
                return t.takenAt or 0
            end
        end
    end
    return nil
end

function LJ.IsMagLocRecorded(loc)
    return LJ.GetTakenMagTime(nil, loc) ~= nil
end

function LJ.RecordTakenMagatama(magActor, loc, nowTime)
    local ts = tonumber(nowTime) or os.clock()
    if Ctx.SafeIsValid(magActor) then
        local a = magActor:GetAddress()
        if not LJ.takenMagAddrs[a] then LJ.takenMagAddrs[a] = ts end
        if not loc then loc = GetActorLoc(magActor) end
    end
    if loc and not LJ.IsMagLocRecorded(loc) then
        LJ.takenMagLocs[#LJ.takenMagLocs + 1] = { X = loc.X or 0, Y = loc.Y or 0, Z = loc.Z or 0, takenAt = ts }
    end
end

function LJ.ScanHostTakenMagatamas()
    local all = FindAllOf("BP_Magatama_C")
    if type(all) ~= "table" then return end
    for _, m in ipairs(all) do
        if Ctx.SafeIsValid(m) then
            local fn = ""
            pcall(function() fn = m:GetFullName() end)
            if type(fn) == "string" and (not fn:find("Default__", 1, true)) then
                local taken = false
                pcall(function() if m.IsTakenMagatama == true then taken = true end end)
                if not taken then
                    pcall(function() if not Ctx.SafeIsValid(m.InteractionCollision) then taken = true end end)
                end
                if not taken then
                    pcall(function() if not Ctx.SafeIsValid(m.Magatama) then taken = true end end)
                end
                if taken then
                    LJ.RecordTakenMagatama(m, GetActorLoc(m), 0)
                end
            end
        end
    end
end

function LJ.HideTakenMagatamaOnGuest(pc, loc)
    if not IsRemoteControllerAlive(pc) or not loc then return end
    local magCls = StaticFindObject("/Game/BluePrints/Interaction/BP_Magatama.BP_Magatama_C")
    if not Ctx.SafeIsValid(magCls) then return end
    pcall(function() pc:ClientRelayActorEvent(magCls, FName(""), loc, FName("SetActorEnableCollision"), {}, { "false" }) end)
    pcall(function() pc:ClientRelayActorEvent(magCls, FName(""), loc, FName("SetActorHiddenInGame"), {}, { "true" }) end)
end

function LJ.BroadcastMagatamaAmountToGuests(gs, amount, syncHud)
    if not Ctx.SafeIsValid(gs) then return end
    local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
    local amtInt = math.max(0, math.floor(tonumber(amount) or 0))
    local amtStr = tostring(amtInt)
    local _, remotes = GetAllControllers()
    for _, rpc in ipairs(remotes) do
        if IsRemoteControllerAlive(rpc) then
            if syncHud then
                pcall(function() rpc:ClientSC2Call(gs, FName("AddMagatama"), {}, { "true", "false" }) end)
                for _ = 1, amtInt do
                    pcall(function() rpc:ClientSC2Call(gs, FName("AddMagatama"), {}, { "false", "false" }) end)
                end
            end
            if Ctx.SafeIsValid(netLib) then
                pcall(function()
                    rpc:ClientSC2Call(netLib, FName("SC2_SetVarFromText"), { gs }, { "MagatamaAmounts", amtStr })
                end)
            end
        end
    end
end

function LJ.SyncMagatamaStateToGuest(pc, gs, gi, verifyOnly)
    if not IsRemoteControllerAlive(pc) or not Ctx.SafeIsValid(gs) or not Ctx.SafeIsValid(gi) then return end
    LJ.ScanHostTakenMagatamas()

    -- 1) Hide & disable collision on EVERY already-collected BP_Magatama_C so late-joiner cannot double-pick!
    for _, tLoc in ipairs(LJ.takenMagLocs) do
        LJ.HideTakenMagatamaOnGuest(pc, tLoc)
    end

    -- 2) Sync exact GameState.MagatamaAmounts & HUD icons (Widget_GameUI) on late-joiner!
    local hostMag = 0
    pcall(function() hostMag = tonumber(gs.MagatamaAmounts) or 0 end)
    local cap = LJ.GetRequiredMagatamaCap(gi)
    if cap and hostMag > cap then
        hostMag = cap
        pcall(function() gs.MagatamaAmounts = cap end)
    end

    -- Reset(true) -> AddMagatama(false, false) x hostMag updates MagatamaAmounts, Widget_GameUI icons, and BGM natively!
    -- Idempotent on both initial arrival and +2.2s verify pass (recovers even if client StartLevel reset to 0 late!).
    if (not verifyOnly) or hostMag > 0 then
        pcall(function() pc:ClientSC2Call(gs, FName("AddMagatama"), {}, { "true", "false" }) end)
        for _ = 1, hostMag do
            pcall(function() pc:ClientSC2Call(gs, FName("AddMagatama"), {}, { "false", "false" }) end)
        end
    end
    local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
    if Ctx.SafeIsValid(netLib) then
        pcall(function()
            pc:ClientSC2Call(netLib, FName("SC2_SetVarFromText"), { gs }, { "MagatamaAmounts", tostring(hostMag) })
        end)
        -- During Magatama Challenge (GameMode==1), also align late-joiner countdown timer immediately!
        if (tonumber(gi.CurrentGameMode) or 0) == 1 then
            local curTimer = 0.0
            pcall(function() curTimer = tonumber(gs.MagatamaCarengeTimer_Counter) or 0.0 end)
            if curTimer > 0.1 then
                pcall(function()
                    pc:ClientSC2Call(netLib, FName("SC2_SetVarFromText"), { gs }, { "MagatamaCarengeTimer_Counter", string.format("%.2f", curTimer) })
                    pc:ClientSC2Call(gs, FName("Start/StopMagatamaCountdown"), {}, { "true" })
                end)
            end
        end
    end
    if not verifyOnly then
        Ctx.Log("MultiExpand: Synced Magatama state to late-joiner %s (count=%d, hiddenTaken=%d)",
            GetPCName(pc), hostMag, #LJ.takenMagLocs)
    end
end

function LJ.EnforceMagatamaCapAndBroadcast(gi, gs, reason)
    if not Ctx.IsRoomHost() or not ActiveStageSync then return end
    if not Ctx.SafeIsValid(gi) or not Ctx.SafeIsValid(gs) then return end
    local cap = LJ.GetRequiredMagatamaCap(gi)
    local cur = 0
    pcall(function() cur = tonumber(gs.MagatamaAmounts) or 0 end)
    if not cap then
        if cur >= 0 then LJ.lastValidMagCount = cur end
        return
    end
    local now = os.clock()
    if cur > cap then
        pcall(function() gs.MagatamaAmounts = cap end)
        LJ.lastValidMagCount = cap
        LJ.BroadcastMagatamaAmountToGuests(gs, cap, true)
        LJ.magCapSynced = cap
        LJ.magLastBroadcastAt = now
        Ctx.Log("MultiExpand: Clamped overflow MagatamaAmounts (%d -> %d, reason=%s) so altar offering works",
            cur, cap, tostring(reason or "guard"))
    elseif cur == cap and LJ.magCapSynced ~= cap and (now - (LJ.magLastBroadcastAt or 0)) >= 1.0 then
        -- Guarantee every client (including late-joiners) holds the exact altar count once all Magatamas are collected!
        LJ.lastValidMagCount = cap
        LJ.magCapSynced = cap
        LJ.magLastBroadcastAt = now
        LJ.BroadcastMagatamaAmountToGuests(gs, cap, true)
        Ctx.Log("MultiExpand: Synced exact altar MagatamaAmounts=%d to all guests", cap)
    elseif cur >= 0 and cur < cap and cur > (LJ.lastValidMagCount or 0) then
        LJ.lastValidMagCount = cur
    end
end

M.GetLateJoinSpawnMode = LJ.GetSpawnMode
M.GetLateJoinSpawnModeLabel = LJ.GetSpawnModeLabel
M.CycleLateJoinSpawnMode = function()
    local nextM = (LJ.GetSpawnMode() + 1) % 3
    if Ctx and Ctx.Config then
        Ctx.Config.lateJoinSpawnMode = nextM
        if type(Ctx.SaveConfig) == "function" then pcall(Ctx.SaveConfig) end
    end
    return nextM
end

M.CleanupStrayCountdownAndGoalState = CleanupStrayCountdownAndGoalState
M.ResetAfterAreaAndStageState = ResetAfterAreaAndStageState
M.OptimizeMultiplayerNetBandwidth = OptimizeMultiplayerNetBandwidth
M.OptimizeStageActorReplication = OptimizeStageActorReplication
M.ApplyLocalLowSpecPerfMode = ApplyLocalLowSpecPerfMode
M.GetGuestPerfMode = GetGuestPerfMode
M.GetLowSpecPerfMode = GetLowSpecPerfMode

-- =============================================================================
-- 2. Safe Non-Overlapping In-Room Spawn Finder (LOS + Floor Verified!)
-- =============================================================================
local RING_SPECS = {
    { r = 38.0,  n = 8 },
    { r = 72.0,  n = 10 },
    { r = 108.0, n = 12 },
}

local function IsClearOfOccupied(loc, occupied, minDist)
    if minDist <= 0 then return true end
    for _, occ in ipairs(occupied) do
        if Dist2D(loc, occ) < minDist and math.abs((loc.Z or 0) - (occ.Z or 0)) < 140.0 then
            return false
        end
    end
    return true
end

local function CollectAllPlayerPawns()
    local res = {}
    local list = FindAllOf("BP_Player_C")
    if type(list) == "table" then
        for _, p in ipairs(list) do
            if Ctx.SafeIsValid(p) then
                res[#res + 1] = p
            end
        end
    end
    return res
end

local function FindSafeSpotAroundAnchors(pawn, anchors, occupied, maxRadius)
    if not Ctx.SafeIsValid(pawn) or not anchors or #anchors == 0 then return nil end
    maxRadius = maxRadius or 180.0
    local ignorePawns = CollectAllPlayerPawns()
    local worldCtx = Ctx.GetGameState()
    if not Ctx.SafeIsValid(worldCtx) then worldCtx = pawn end

    -- Self-verify LineTraceSingle on anchor[1] floor so we know LOS + solid-floor checks are live
    local a0 = anchors[1]
    local traceOk, anchorHasFloor = LineTraceWorld(
        worldCtx,
        { X = a0.X, Y = a0.Y, Z = a0.Z + 30.0 },
        { X = a0.X, Y = a0.Y, Z = a0.Z - 240.0 },
        ignorePawns
    )

    local function IsSpotVerifiedInRoom(anchor, loc)
        if not loc then return false end
        local dz = math.abs(loc.Z - anchor.Z)
        local dAnchor = Dist2D(loc, anchor)
        if dz >= 110.0 or dAnchor > maxRadius then return false end
        if traceOk then
            -- 1) No wall/door between anchor and candidate spot (chest height)
            if dAnchor > 12.0 then
                local okW, hitWall = LineTraceWorld(
                    worldCtx,
                    { X = anchor.X, Y = anchor.Y, Z = anchor.Z + 35.0 },
                    { X = loc.X,    Y = loc.Y,    Z = loc.Z + 35.0 },
                    ignorePawns
                )
                if okW and hitWall then return false end
            end
            -- 2) Solid floor underneath candidate spot (never over void or drop-off)
            if anchorHasFloor then
                local okF, hasFloor = LineTraceWorld(
                    worldCtx,
                    { X = loc.X, Y = loc.Y, Z = loc.Z + 25.0 },
                    { X = loc.X, Y = loc.Y, Z = loc.Z - 220.0 },
                    ignorePawns
                )
                if okF and (not hasFloor) then return false end
            end
        else
            -- Without trace verification, never stray far enough to cross a corridor wall
            if dAnchor > 58.0 then return false end
        end
        return true
    end

    local minDistPasses = { 56.0, 28.0, 0.0 }
    for _, minDist in ipairs(minDistPasses) do
        for _, ring in ipairs(RING_SPECS) do
            if traceOk or ring.r <= 58.0 then
                for _, anchor in ipairs(anchors) do
                    for k = 0, ring.n - 1 do
                        local ang = (k / ring.n) * (math.pi * 2.0)
                        local cand = {
                            X = anchor.X + math.cos(ang) * ring.r,
                            Y = anchor.Y + math.sin(ang) * ring.r,
                            Z = anchor.Z + 6.0,
                        }
                        local freeLoc = SafeFindFreeWarp(pawn, cand)
                        if freeLoc and IsClearOfOccupied(freeLoc, occupied, minDist) and IsSpotVerifiedInRoom(anchor, freeLoc) then
                            return freeLoc
                        end
                    end
                end
            end
        end
    end

    -- Safe fallback: right on anchor[1] (guaranteed inside room on real floor; PlayerPairNoBlock prevents sticking!)
    local fallback = SafeFindFreeWarp(pawn, { X = a0.X, Y = a0.Y, Z = a0.Z + 6.0 })
    if fallback and Dist2D(fallback, a0) <= 55.0 and IsSpotVerifiedInRoom(a0, fallback) then
        return fallback
    end
    return { X = a0.X, Y = a0.Y, Z = a0.Z + 6.0 }
end

local function CollectStartRoomAnchors(startLoc, hostLoc)
    local anchors = { startLoc }
    if hostLoc and Dist2D(hostLoc, startLoc) <= 500.0 and math.abs(hostLoc.Z - startLoc.Z) < 150.0 then
        anchors[#anchors + 1] = hostLoc
    end
    -- Include any vanilla PlayerStart_2..4 actors inside the same Start Room (known-good floors!)
    pcall(function()
        local starts = FindAllOf("PlayerStart")
        if type(starts) == "table" then
            for _, ps in ipairs(starts) do
                if IsActorAlive(ps) then
                    local l = GetActorLoc(ps)
                    if l and Dist2D(l, startLoc) <= 620.0 and math.abs(l.Z - startLoc.Z) < 160.0 then
                        local dup = false
                        for _, ex in ipairs(anchors) do
                            if Dist2D(l, ex) < 30.0 then dup = true; break end
                        end
                        if not dup then
                            anchors[#anchors + 1] = l
                        end
                    end
                end
            end
        end
    end)
    return anchors
end

local function FixStageStartOverflowPlayers(startActor)
    if Ctx.Config.multiExpandMode ~= 1 then return end
    if not Ctx.IsRoomHost() then return end


    local startLoc, startRot
    if Ctx.SafeIsValid(startActor) then
        startLoc = GetActorLoc(startActor)
        startRot = GetActorRot(startActor)
    end
    if not startLoc then
        local sa, sLoc, sRot = GetStageStartActorTransform()
        if sLoc then startActor, startLoc, startRot = sa, sLoc, sRot end
    end
    local hostPawn, hostLoc, hostRot = GetHostPawnAndTransform()
    if not startLoc then
        startLoc, startRot = hostLoc, hostRot
    end
    if not startLoc then return end

    if ActiveStageSync then
        ActiveStageSync.startAnchor = startLoc
        ActiveStageSync.startRot = startRot
    end

    local _, remotes = GetAllControllers()
    if #remotes == 0 then return end

    -- Collect valid in-room anchors (StartActor + Host + vanilla PlayerStart_2..4 + safe Players 2..4)
    local anchors = CollectStartRoomAnchors(startLoc, hostLoc)
    local occupied = {}
    if hostLoc and Dist2D(hostLoc, startLoc) <= 650.0 and math.abs(hostLoc.Z - startLoc.Z) < 180.0 then
        occupied[#occupied + 1] = hostLoc
    end

    local needsFix = {}
    for idx, pc in ipairs(remotes) do
        local p = GetPCPawn(pc)
        if Ctx.SafeIsValid(p) then
            local pLoc = GetActorLoc(p)
            local isSlot5Plus = (idx >= 4) -- remotes[1..3] are Players 2..4; remotes[4+] are Players 5+
            -- NEVER rip Players 2..4 off valid vanilla PlayerStart_2..4 spots (or overlap < 55cm, handled by NoBlock)!
            -- Only fix Players 5+ (pushed +600cm into walls by vanilla) OR genuinely far-out/void players!
            local pushedFarOut = (not pLoc) or (Dist2D(pLoc, startLoc) > 680.0) or (math.abs(pLoc.Z - startLoc.Z) > 220.0)
            if isSlot5Plus or pushedFarOut then
                needsFix[#needsFix + 1] = { idx = idx, pc = pc, pawn = p }
            else
                anchors[#anchors + 1] = pLoc
                occupied[#occupied + 1] = pLoc
            end
        end
    end

    local moved = 0
    for _, item in ipairs(needsFix) do
        local safeLoc = FindSafeSpotAroundAnchors(item.pawn, anchors, occupied, 180.0)
        if safeLoc and SafeSetPlayerLoc(item.pawn, safeLoc, startRot) then
            occupied[#occupied + 1] = safeLoc
            moved = moved + 1
            Ctx.Log("MultiExpand: Relocated Player #%d (%s) safely inside Start Room (%.0f, %.0f, %.0f)",
                item.idx + 1, GetPCName(item.pc), safeLoc.X, safeLoc.Y, safeLoc.Z)
        end
    end

    ApplyPlayerPairNoBlock()
    if moved > 0 then
        Ctx.Notify(Ctx.T("5인+ 스폰 끼임 보정: %d명 시작 방 안전 배치", moved), 0)
    end
end

local function FixBasePlayerOverlap(targetPC)
    if Ctx.Config.multiExpandMode ~= 1 then return end
    if not Ctx.IsRoomHost() or ActiveStageSync ~= nil then return end
    local pawn = GetPCPawn(targetPC)
    if not Ctx.SafeIsValid(pawn) then return end

    local hostPawn, hostLoc, hostRot = GetHostPawnAndTransform()
    if not hostLoc then return end

    local _, remotes = GetAllControllers()
    local occupied = { hostLoc }
    local targetLoc = GetActorLoc(pawn)
    local targetAddr = targetPC:GetAddress()

    for _, pc in ipairs(remotes) do
        if pc:GetAddress() ~= targetAddr then
            local p = GetPCPawn(pc)
            local l = GetActorLoc(p)
            if l then occupied[#occupied + 1] = l end
        end
    end

    local totalPlayers = #remotes + 1
    local isOverlapping = (not targetLoc) or (not IsClearOfOccupied(targetLoc, occupied, 45.0))
    local tooFarOrVoid = targetLoc and ((math.abs(targetLoc.Z - hostLoc.Z) > 350.0) or (Dist2D(targetLoc, hostLoc) > 1800.0))

    if isOverlapping or tooFarOrVoid then
        local safeLoc = FindSafeSpotAroundAnchors(pawn, { hostLoc }, occupied, 200.0)
        if safeLoc and SafeSetPlayerLoc(pawn, safeLoc, hostRot) then
            Ctx.Log("MultiExpand: Spaced Base Player %s (total=%d) -> (%.0f, %.0f, %.0f)",
                GetPCName(targetPC), totalPlayers, safeLoc.X, safeLoc.Y, safeLoc.Z)
        end
    end
    ApplyPlayerPairNoBlock()
end

-- =============================================================================
-- 3. CustomGameSetting ImportText Serializer (0-Guest Fallback Only)
-- =============================================================================
local function EscapeUEStr(s)
    s = tostring(s or "")
    s = s:gsub("\\", "\\\\"):gsub('"', '\\"')
    return '"' .. s .. '"'
end

local function FmtNum(n)
    local v = tonumber(n) or 0
    return string.format("%.6f", v)
end

local function SerializeCustomGameSetting(cg)
    if not cg then return "" end
    local P = Ctx.P
    local ok, out = pcall(function()
        local d = Ctx.ReadMapGenerateData(cg[P.CG_MAP])
        local lvl = tonumber(cg[P.CG_LVL]) or 4
        local diff = tonumber(cg[P.CG_DIFF]) or 1
        local useSeed = (cg[P.CG_USE_S] == true) and "True" or "False"
        local seedStr = ""
        pcall(function()
            local ss = cg[P.CG_SEED]
            if ss then seedStr = (type(ss) == "string") and ss or ss:ToString() end
        end)

        -- MagatamaSetting array
        local mParts = {}
        for _, m in ipairs(d.MagatamaSetting or {}) do
            mParts[#mParts + 1] = string.format("(%s=%s,%s=%s,%s=%s,%s=%s)",
                P.MAG_DOOR,  ENUM_MAG_DOOR[tonumber(m.Door) or 0] or "NewEnumerator0",
                P.MAG_FLOOR, ENUM_MAG_FLOOR[tonumber(m.Floor) or 0] or "NewEnumerator0",
                P.MAG_ENEMY, ENUM_MAG_ENEMY[tonumber(m.Enemy) or 0] or "NewEnumerator0",
                P.MAG_MAG,   ENUM_MAG_MAG[tonumber(m.Magatama) or 1] or "NewEnumerator0"
            )
        end

        -- MovableEnemies array
        local eParts = {}
        for _, e in ipairs(d.MovableEnemies or {}) do
            eParts[#eParts + 1] = "NewEnumerator" .. tostring(tonumber(e) or 0)
        end

        -- ItemPribability map (sorted deterministically by key so TMap iteration order matches across Host & Guests!)
        local itemEntries = {}
        for k, v in pairs(d.ItemPribability or {}) do
            local ki = tonumber(k)
            local vi = tonumber(v)
            if ki ~= nil and vi ~= nil then
                itemEntries[#itemEntries + 1] = { ki = ki, vi = math.floor(vi) }
            end
        end
        table.sort(itemEntries, function(a, b) return a.ki < b.ki end)
        local iParts = {}
        for _, it in ipairs(itemEntries) do
            local eName = ENUM_ITEM[it.ki] or ("NewEnumerator" .. tostring(it.ki))
            iParts[#iParts + 1] = string.format("(%s, %d)", eName, it.vi)
        end

        local function bstr(b) return b and "True" or "False" end
        local mgStr = table.concat({
            P.MG_AREA   .. "=" .. (ENUM_AREA[tonumber(d.MapAreaSize) or 2] or "NewEnumerator1"),
            P.MG_RAIN   .. "=" .. tostring(math.floor(tonumber(d.RainAreaAmount) or 0)),
            P.MG_LIGHT  .. "=" .. FmtNum(d.LightDistance),
            P.MG_HIDE   .. "=" .. FmtNum(d.HideObjectDistance),
            P.MG_DEAD   .. "=" .. FmtNum(d.DeadBodyDistance),
            P.MG_HOLE   .. "=" .. tostring(math.floor(tonumber(d.TrapHoleAmountByArea) or 0)),
            P.MG_SOUND  .. "=" .. FmtNum(d.TrapSoundDistance),
            P.MG_HAND   .. "=" .. FmtNum(d.TrapHandDistance),
            P.MG_BOX    .. "=" .. FmtNum(d.ItemBoxTrapProbability),
            P.MG_WEB    .. "=" .. FmtNum(d.Bug_SpiderWebDistance),
            P.MG_MOTH   .. "=" .. FmtNum(d.Bug_HitomayuDistance),
            P.MG_SNAIL  .. "=" .. FmtNum(d.Bug_SnailDistance),
            P.MG_SHOP   .. "=" .. bstr(d.SpawnGimick_ShopMirror),
            P.MG_SPRING .. "=" .. bstr(d.SpawnGimick_LifSpring),
            P.MG_CALTA  .. "=" .. bstr(d.SpawnGimick_OptionCalta),
            P.MG_DOLL   .. "=" .. bstr(d.SpawnGimick_KarakuriDoll),
            P.MG_CANDLE .. "=" .. bstr(d.SpawnGimick_LifeCandle),
            P.MG_TERU   .. "=" .. bstr(d.SpawnGimick_TeruTeru),
            P.MG_MAG    .. "=(" .. table.concat(mParts, ",") .. ")",
            P.MG_ENEMY  .. "=(" .. table.concat(eParts, ",") .. ")",
            P.MG_SHAD   .. "=" .. tostring(math.floor(tonumber(d.ShadowsAmount) or 0)),
            P.MG_TRAUMA .. "=" .. tostring(math.floor(tonumber(d.TraumaSpawnTiming) or -1)),
            P.MG_ITEMS  .. "=(" .. table.concat(iParts, ",") .. ")",
        }, ",")

        return string.format("(%s=(%s),%s=%s,%s=%s,%s=%s,%s=%s)",
            P.CG_MAP, mgStr,
            P.CG_LVL, ENUM_LEVELS[lvl] or "NewEnumerator3",
            P.CG_DIFF, ENUM_DIFF[diff] or "NewEnumerator1",
            P.CG_USE_S, useSeed,
            P.CG_SEED, EscapeUEStr(seedStr)
        )
    end)
    if ok and type(out) == "string" then return out end
    return ""
end

local NetSubPropsRegistered = false
local RngSeededOnce = false

local function EnsureNetSubCustomProps()
    if NetSubPropsRegistered then return true end
    if type(RegisterCustomProperty) ~= "function" or type(PropertyTypes) ~= "table" then
        return false
    end
    local cls = "/Script/ShadowCorridor2.SC2NetSubsystem"
    local defs = {
        { Name = "SC2_bHasMapSeed",    Type = PropertyTypes.ByteProperty, BelongsToClass = cls, OffsetInternal = 0x30 },
        { Name = "SC2_MapSeed",        Type = PropertyTypes.IntProperty,  BelongsToClass = cls, OffsetInternal = 0x34 },
        { Name = "SC2_bDeadbodyCalta", Type = PropertyTypes.ByteProperty, BelongsToClass = cls, OffsetInternal = 0x38 },
    }
    for _, d in ipairs(defs) do
        pcall(RegisterCustomProperty, d)
    end
    NetSubPropsRegistered = true
    return true
end

local function GetHostMultiplayerMapSeedState(gi)
    if not Ctx.SafeIsValid(gi) then gi = Ctx.GetGameInstance() end
    if Ctx.SafeIsValid(gi) and type(SC2Native_GetMultiplayerMapSeed) == "function" then
        local ok, hasSeed, seed, bDead = pcall(SC2Native_GetMultiplayerMapSeed, gi:GetAddress())
        if ok then
            return hasSeed == true, tonumber(seed) or 0, bDead == true
        end
    end
    EnsureNetSubCustomProps()
    local hasSeed, seed, bDead = false, 0, false
    pcall(function()
        local sub = FindFirstOf("SC2NetSubsystem")
        if Ctx.SafeIsValid(sub) then
            hasSeed = (tonumber(sub.SC2_bHasMapSeed) or 0) ~= 0
            seed = tonumber(sub.SC2_MapSeed) or 0
            bDead = (tonumber(sub.SC2_bDeadbodyCalta) or 0) ~= 0
        end
    end)
    return hasSeed, seed, bDead
end

local function SetHostMultiplayerMapSeed(gi, seed, bDeadbody)
    if not Ctx.SafeIsValid(gi) then gi = Ctx.GetGameInstance() end
    local s = math.floor(tonumber(seed) or 0)
    local d = (bDeadbody == true)
    if Ctx.SafeIsValid(gi) and type(SC2Native_SetMultiplayerMapSeed) == "function" then
        local ok, res = pcall(SC2Native_SetMultiplayerMapSeed, gi:GetAddress(), s, d)
        if ok and res == true then return true end
    end
    EnsureNetSubCustomProps()
    local okLua = false
    pcall(function()
        local sub = FindFirstOf("SC2NetSubsystem")
        if Ctx.SafeIsValid(sub) then
            sub.SC2_MapSeed = s
            sub.SC2_bDeadbodyCalta = d and 1 or 0
            sub.SC2_bHasMapSeed = 1
            okLua = true
        end
    end)
    return okLua
end

local function ReadHostDeadbodyCaltaActive(gi)
    local hasSeed, _, bDead = GetHostMultiplayerMapSeedState(gi)
    if hasSeed then return bDead end
    local active = false
    pcall(function()
        local mgLib = GetMapGenLib()
        local worldCtx = Ctx.GetGameState()
        if not Ctx.SafeIsValid(worldCtx) then worldCtx = gi end
        if mgLib and Ctx.SafeIsValid(worldCtx) then
            active = mgLib:SC2_IsDeadbodyCaltaActive(worldCtx) == true
        end
    end)
    return active
end

local function ReadCustomGameSettingFull(cg)
    if not cg then return nil end
    local P = Ctx.P
    local ok, snap = pcall(function()
        local seedStr = ""
        pcall(function()
            local ss = cg[P.CG_SEED]
            if ss ~= nil then seedStr = ToLuaStr(ss) end
        end)
        return {
            mapData    = Ctx.ReadMapGenerateData(cg[P.CG_MAP]),
            level      = tonumber(cg[P.CG_LVL]) or 4,
            difficulty = tonumber(cg[P.CG_DIFF]) or 1,
            useSeed    = (cg[P.CG_USE_S] == true),
            seed       = seedStr,
        }
    end)
    return ok and snap or nil
end

local function ApplyCustomGameSnapToGI(gi, snap)
    if not Ctx.SafeIsValid(gi) or not snap or not snap.mapData then return false end
    local cg = gi.CurrentCustomgameSeting
    if not cg then return false end
    local P = Ctx.P
    local ok = pcall(function()
        if Ctx.WriteMapGenerateData then
            Ctx.WriteMapGenerateData(cg[P.CG_MAP], snap.mapData, true, true)
        end
        cg[P.CG_LVL]   = tonumber(snap.level) or 4
        cg[P.CG_DIFF]  = tonumber(snap.difficulty) or 1
        cg[P.CG_USE_S] = (snap.useSeed == true)
        cg[P.CG_SEED]  = tostring(snap.seed or "")
    end)
    return ok
end

function M.CapturePendingCustomGame(cg, optLvl, optDiff)
    if not cg then return false end
    local snap = ReadCustomGameSettingFull(cg)
    local txt = SerializeCustomGameSetting(cg)
    if not snap or txt == "" then return false end
    local lvl = tonumber(optLvl) or snap.level or 4
    local diff = tonumber(optDiff) or snap.difficulty or 1
    PendingCustomGame = {
        snap = snap,
        text = txt,
        lvl  = lvl,
        diff = diff,
        time = os.clock(),
    }
    local area, mags = SummarizeCustomGameText(txt)
    Ctx.Log("MultiExpand: Captured full zero-omission CustomGame (lvl=%d, diff=%d, area=%s[raw=%d], mags=%d, len=%d)",
        lvl, diff, area, tonumber(snap.mapData and snap.mapData.MapAreaSize) or -1, mags, #txt)
    return true
end

local function ExportHostCustomGameText(gi)
    if not Ctx.SafeIsValid(gi) then gi = Ctx.GetGameInstance() end
    if not Ctx.SafeIsValid(gi) then return "" end
    -- Prefer SC2_LobbyNative v109+ native UE5 ExportText_Internal(DefaultValue=PropertyValue) FIRST:
    -- produces 100% zero-omission text using UE 5.8's own serializer (byte-identical to patched SC2_BroadcastLoadLevelStream!).
    if type(SC2Native_ExportCustomGameSetting) == "function" and M.GetNativeVersion() >= 109 then
        local ok, txt = pcall(SC2Native_ExportCustomGameSetting, gi:GetAddress())
        if ok and type(txt) == "string" and #txt > 20 then
            return txt
        end
    end
    -- Fallback (no DLL or older DLL): explicit zero-omission Lua serializer
    if gi.CurrentCustomgameSeting then
        local txt = SerializeCustomGameSetting(gi.CurrentCustomgameSeting)
        if type(txt) == "string" and #txt > 20 then
            return txt
        end
    end
    if type(SC2Native_ExportCustomGameSetting) == "function" then
        local ok, txt = pcall(SC2Native_ExportCustomGameSetting, gi:GetAddress())
        if ok and type(txt) == "string" and #txt > 10 then
            return txt
        end
    end
    return ""
end

local function ComputeDeterministicHostSeed(gi)
    -- Matches vanilla HostSeedGen (0x4cdfa40): read GameState.SeedString; if != "000000000" use Atoi, else roll random 1..999999999
    local seedStr = ""
    pcall(function()
        local gs = Ctx.GetGameState()
        if Ctx.SafeIsValid(gs) and gs.SeedString ~= nil then
            seedStr = ToLuaStr(gs.SeedString)
        end
    end)
    if seedStr ~= "" and seedStr ~= "000000000" then
        local numStr = seedStr:match("^%s*([+-]?%d+)")
        return tonumber(numStr) or 0
    end
    if not RngSeededOnce then
        RngSeededOnce = true
        pcall(function() math.randomseed(os.time() + math.floor(os.clock() * 10000)) end)
    end
    return math.random(1, 999999999)
end

function M.GetMapSeedDebugInfo(gi)
    local hasSeed, seed, bDead = GetHostMultiplayerMapSeedState(gi)
    return { hasSeed = hasSeed, seed = seed, deadbody = bDead }
end

local function ReadHostActiveMapSeed()
    local seed = 0
    -- 0. Try direct SC2NetSubsystem state first (authoritative Multiplayer MapSeed!)
    local gi = Ctx.GetGameInstance()
    local hasNet, netSeed = GetHostMultiplayerMapSeedState(gi)
    if hasNet and netSeed ~= 0 then return netSeed end

    -- 1. Try SC2_GetMultiplayerMapSeed
    pcall(function()
        local netLib = GetNetLib()
        local gs = Ctx.GetGameState()
        if netLib and Ctx.SafeIsValid(gs) then
            local outBox = { Seed = 0 }
            local ok, r1, r2 = pcall(function() return netLib:SC2_GetMultiplayerMapSeed(gs, outBox) end)
            if ok then
                if type(r2) == "number" and r2 ~= 0 then
                    seed = math.floor(r2)
                elseif type(outBox.Seed) == "number" and outBox.Seed ~= 0 then
                    seed = math.floor(outBox.Seed)
                end
            end
        end
    end)
    if seed ~= 0 then return seed end

    -- 2. Fallback: read directly from Host's BP_MapGenerateManager_C
    pcall(function()
        local mgm = FindFirstOf("BP_MapGenerateManager_C")
        if Ctx.SafeIsValid(mgm) then
            local s1 = tonumber(mgm.InitialSeedForRef)
            if s1 and s1 ~= 0 then seed = math.floor(s1); return end
            local s2 = tonumber(mgm["Initial Seed"])
            if s2 and s2 ~= 0 then seed = math.floor(s2); return end
            if mgm.MapSeed then
                local s3 = tonumber(mgm.MapSeed.InitialSeed)
                if s3 and s3 ~= 0 then seed = math.floor(s3); return end
            end
        end
    end)
    return seed
end

local function EnsureStageSyncMetadata()
    if not ActiveStageSync then return end
    local gi = Ctx.GetGameInstance()
    local hasNet, netSeed, netDead = GetHostMultiplayerMapSeedState(gi)
    if hasNet then
        if (ActiveStageSync.mapSeed or 0) == 0 and netSeed ~= 0 then
            ActiveStageSync.mapSeed = netSeed
            Ctx.Log("MultiExpand: Captured Host MapSeed=%d from SC2NetSubsystem", netSeed)
        end
        if netDead then
            ActiveStageSync.flags = (tonumber(ActiveStageSync.flags) or 0) | 0x20
        end
    end
    if (ActiveStageSync.mapSeed or 0) == 0 then
        local s = ReadHostActiveMapSeed()
        if s ~= 0 then
            ActiveStageSync.mapSeed = s
            Ctx.Log("MultiExpand: Captured Host MapSeed=%d from MapGenerateManager", s)
        end
    end
    if ActiveStageSync.gameMode == Ctx.GAMEMODE_CUSTOM and (not ActiveStageSync.customgameText or ActiveStageSync.customgameText == "") then
        local txt = ExportHostCustomGameText(gi)
        if txt ~= "" then
            ActiveStageSync.customgameText = txt
            Ctx.Log("MultiExpand: Exported Host CustomgameText (%d chars) for late-join sync", #txt)
        end
    end
    if not ActiveStageSync.startAnchor then
        local _, sLoc, sRot = GetStageStartActorTransform()
        if sLoc then
            ActiveStageSync.startAnchor = sLoc
            ActiveStageSync.startRot = sRot
        end
    end
end

local function SendLateJoinLoadLevelStream(pc, syncData)
    if not Ctx.SafeIsValid(pc) or not syncData then return false end
    EnsureStageSyncMetadata()
    -- Preserve bit 5 (0x20) if present, ALWAYS set bit 4 (0x10 = bSkipCover, matching vanilla SC2GameMode::PostLogin!)
    -- so late-joiners NEVER get trapped behind a permanent black SC2TravelCoverSubsystem screen!
    local ljFlags = ((tonumber(syncData.flags) or 0) & 0x20) | 0x10
    local ok, err = pcall(function()
        SendingLateJoinRpc = true
        pc:ClientLoadLevelStream(
            tonumber(syncData.loadLevel) or 4,
            tonumber(syncData.difficulty) or 1,
            tonumber(syncData.gameMode) or 0,
            ljFlags,
            syncData.customgameText or "",
            tonumber(syncData.mapSeed) or 0
        )
        SendingLateJoinRpc = false
    end)
    SendingLateJoinRpc = false
    if ok then
        local cgArea, cgMags = SummarizeCustomGameText(syncData.customgameText or "")
        Ctx.Log("MultiExpand: Sent ClientLoadLevelStream to late-joiner %s (lvl=%d, diff=%d, gm=%d, flags=0x%X, seed=%d, cgLen=%d, cgArea=%s, cgMags=%d)",
            GetPCName(pc), syncData.loadLevel, syncData.difficulty, syncData.gameMode, ljFlags,
            tonumber(syncData.mapSeed) or 0, #(syncData.customgameText or ""), cgArea, cgMags)
        return true
    else
        Ctx.Log("MultiExpand: ERROR sending ClientLoadLevelStream: %s", tostring(err))
        return false
    end
end

-- =============================================================================
-- 3b. Playability Recovery (Ensure Pawn Spawned + Unlock Vanilla/Modded Controls)
-- =============================================================================
local HidePointCache = { time = -100, list = {}, syncRef = nil }

-- True when pawn is inside a BP_HidePoint (BP_Player.PlayerMobility==5 / HidingBP / BP_HidePoint.IsHiding + HidingPlayer)
-- Hiding legitimately locks move input, moves the pawn into furniture & changes collision -> NEVER touch it!
IsPawnHiding = function(pawn)
    if not IsActorAlive(pawn) then return false end
    local hiding = false
    pcall(function()
        if tonumber(pawn.PlayerMobility) == 5 then
            hiding = true
            return
        end
        local hb = pawn.HidingBP
        if hb and IsActorAlive(hb) then
            hiding = true
            pcall(function()
                if hb.IsHiding == false then hiding = false end
            end)
        end
    end)
    if hiding then return true end
    -- Skip expensive GUObjectArray BP_HidePoint_C scans while in Base (no lockers needed in Base)
    if not ActiveStageSync then
        if #HidePointCache.list > 0 then
            HidePointCache.list = {}
            HidePointCache.time = -100
            HidePointCache.syncRef = nil
        end
        return false
    end
    local now = os.clock()
    if HidePointCache.syncRef ~= ActiveStageSync or (now - HidePointCache.time) > 2.5 then
        HidePointCache.time = now
        HidePointCache.syncRef = ActiveStageSync
        HidePointCache.list = {}
        pcall(function()
            local all = FindAllOf("BP_HidePoint_C")
            if type(all) == "table" then
                for _, hp in ipairs(all) do
                    if IsActorAlive(hp) then
                        local isH = false
                        pcall(function() isH = hp.IsHiding == true end)
                        if isH then HidePointCache.list[#HidePointCache.list + 1] = hp end
                    end
                end
            end
        end)
    end
    local addr = pawn:GetAddress()
    for _, hp in ipairs(HidePointCache.list) do
        if IsActorAlive(hp) then
            local hit = false
            pcall(function()
                local hpPl = hp.HidingPlayer
                if hpPl and IsActorAlive(hpPl) and hpPl:GetAddress() == addr then hit = true end
            end)
            if hit then return true end
        end
    end
    return false
end
M.IsPawnHiding = IsPawnHiding

local function GetPawnVelZ(pawn)
    local vz = 0.0
    pcall(function()
        local v = pawn:GetVelocity()
        if v then vz = tonumber(v.Z) or 0.0 end
    end)
    return vz
end

-- Finds a BP_Player_C currently controlled by pc even if K2_GetPawn() is momentarily nil (e.g. hide/possess transitions)
local function FindPawnControlledBy(pc)
    local found = nil
    pcall(function()
        local pcAddr = pc:GetAddress()
        local all = FindAllOf("BP_Player_C")
        if type(all) == "table" then
            for _, p in ipairs(all) do
                if Ctx.SafeIsValid(p) then
                    local c = nil
                    pcall(function() c = p.Controller end)
                    if not (c and Ctx.SafeIsValid(c)) then pcall(function() c = p:GetOwner() end) end
                    if c and Ctx.SafeIsValid(c) and c:GetAddress() == pcAddr then
                        found = p
                        return
                    end
                end
            end
        end
    end)
    return found
end

local function EnsureRemoteGuestHasPawn(pc, forceManual)
    if not Ctx.IsRoomHost() or not IsRemoteControllerAlive(pc) then return nil end
    local pawn = GetPCPawn(pc)
    if IsActorAlive(pawn) then return pawn end
    local owned = FindPawnControlledBy(pc)
    if IsActorAlive(owned) then return owned end

    local addr = pc:GetAddress()
    local now = os.clock()
    local rec = RestartAttemptsByAddr[addr]
    if not forceManual then
        if rec and (rec.count >= 2 or (now - rec.lastTime) < 4.0) then
            return nil
        end
    end
    RestartAttemptsByAddr[addr] = { count = (rec and rec.count or 0) + 1, lastTime = now }

    pcall(function()
        local gm = FindFirstOf("SC2GameMode")
        if Ctx.SafeIsValid(gm) then
            gm:RestartPlayer(pc)
            Ctx.Log("MultiExpand: Spawned missing Pawn via SC2GameMode:RestartPlayer for %s (attempt=%d)",
                GetPCName(pc), RestartAttemptsByAddr[addr].count)
        end
    end)
    return GetPCPawn(pc)
end

local function UnlockRemoteGuestPlayability(pc)
    if not Ctx.SafeIsValid(pc) or not Ctx.IsRoomHost() then return false end
    local pawn = EnsureRemoteGuestHasPawn(pc)
    if IsPawnHiding(pawn) then
        return false
    end
    pcall(function()
        pc:ResetIgnoreInputFlags()
        pc:SetIgnoreMoveInput(false)
        pc:SetIgnoreLookInput(false)
    end)
    if Ctx.SafeIsValid(pawn) then
        pcall(function() pawn:EnableInput(pc) end)
        pcall(function()
            if Ctx.SafeIsValid(pawn.CharacterMovement) then
                pawn.CharacterMovement:SetMovementMode(1, 0) -- MOVE_Walking
            end
        end)
        -- Invoke vanilla BP_Player recovery functions directly on the guest's client via ClientSC2Call!
        pcall(function() pc:ClientSC2Call(pawn, FName("PosessToUIManager"), {}, {}) end)
        pcall(function() pc:ClientSC2Call(pawn, FName("ResetCollision"), {}, {}) end)
        pcall(function() pc:ClientSC2Call(pawn, FName("DisableControll/GetControllDelay"), {}, { "0.05" }) end)
        return true
    end
    return false
end

local function SendBaseLoadSyncToGuest(pc, curLvl)
    if not Ctx.SafeIsValid(pc) then return false end
    local ok = pcall(function()
        SendingLateJoinRpc = true
        pc:ClientLoadLevelStream(curLvl, 1, 0, 0x10, "", 0)
        SendingLateJoinRpc = false
    end)
    SendingLateJoinRpc = false
    if ok then
        Ctx.Log("MultiExpand: Sent Base ClientLoadLevelStream(lvl=%d, flags=0x10) to %s", curLvl, GetPCName(pc))
    end
    return ok
end

local function IsAnyBlockingMenuOpen()
    local blocking = {
        "SC2LobbyWidget", "Widget_LevelSelect_C", "Widget_CustomGame_C",
        "Widget_PauseMenu_Stage_C", "Widget_GoalResult_C",
        "Widget_Magatama_Result_C",
        "Widget_Marason_Result_C", "Widget_Marason_Result_Dead_C",
        "Widget_GameOverRestartMenu_C",
    }
    for _, clsName in ipairs(blocking) do
        local w = FindFirstOf(clsName)
        if Ctx.SafeIsValid(w) then
            local vis = false
            pcall(function() vis = w:IsInViewport() == true end)
            if vis then return true end
        end
    end
    return false
end

function M.LocalForcePlayableRecovery(silent)
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) then return end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == Ctx.LEVEL_TITLE then
        if not silent then Ctx.Notify(Ctx.T("타이틀 화면에서는 조작 복구(F7)를 실행하지 않습니다."), 0) end
        return
    end
    ResetAfterAreaAndStageState(gi, curLvl >= 4)
    if curLvl == Ctx.LEVEL_BASE1 or curLvl == Ctx.LEVEL_BASE2 then
        CleanupStrayCountdownAndGoalState(true, Ctx.IsRoomHost())
    end
    local localPC = select(1, GetAllControllers())
    local pawn = GetPCPawn(localPC)
    if not Ctx.SafeIsValid(pawn) and Ctx.SafeIsValid(gi.PlayerPawn) then
        pawn = gi.PlayerPawn
    end
    if IsPawnHiding(pawn) then
        if not silent then Ctx.Notify(Ctx.T("숨는 중에는 조작 복구(F7)를 실행하지 않습니다. 먼저 은신처에서 나오세요."), 0) end
        return
    end
    if Ctx.SafeIsValid(localPC) then
        pcall(function()
            localPC:ResetIgnoreInputFlags()
            localPC:SetIgnoreMoveInput(false)
            localPC:SetIgnoreLookInput(false)
        end)
    end
    if Ctx.SafeIsValid(pawn) then
        pcall(function()
            if Ctx.SafeIsValid(localPC) then pawn:EnableInput(localPC) end
            pawn:PosessToUIManager()
            pawn:ResetCollision()
            if Ctx.SafeIsValid(pawn.CharacterMovement) then
                pawn.CharacterMovement:SetMovementMode(1, 0) -- MOVE_Walking
            end
        end)
    end
    pcall(function()
        local ui = gi.UIManager
        if not Ctx.SafeIsValid(ui) then ui = FindFirstOf("BP_UIMAnager_C") end
        if Ctx.SafeIsValid(ui) then
            pcall(function() ui:LoadFinished(true, true) end)
            pcall(function() ui["Lock/UnlockInput"](ui, false) end)
            pcall(function() ui:SetInputModeToGame() end)
            pcall(function() ui:ControlToPlayer(0, false, {}, true) end)
        end
    end)
    ApplyPlayerPairNoBlock()
    if not silent then
        Ctx.Notify(Ctx.T("로컬 조작·화면·입력 강제 복구 완료 (F7)"), 0)
        Ctx.Log("MultiExpand: LocalForcePlayableRecovery executed (lvl=%d, pawn=%s)", curLvl, tostring(Ctx.SafeIsValid(pawn)))
    end
end

local function GetSafeStageAnchor()
    local hostPawn, hostLoc, hostRot = GetHostPawnAndTransform()
    local _, startLoc, startRot = GetStageStartActorTransform()
    if startLoc and ActiveStageSync then
        ActiveStageSync.startAnchor = startLoc
        ActiveStageSync.startRot = startRot
    elseif ActiveStageSync and ActiveStageSync.startAnchor and not startLoc then
        startLoc = ActiveStageSync.startAnchor
        startRot = ActiveStageSync.startRot
    end
    -- NEVER use Host as a warp anchor if Host is hiding in a locker, falling, or out in void!
    local hostUsable = hostLoc ~= nil
        and (not IsPawnHiding(hostPawn))
        and (GetPawnVelZ(hostPawn) > -250.0)
        and ((not startLoc) or math.abs(hostLoc.Z - startLoc.Z) < 1800.0)
    if hostUsable then
        return hostLoc, hostRot, startLoc, startRot
    end
    return startLoc or hostLoc, startRot or hostRot or { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 }, startLoc, startRot
end

local function CollectOccupiedExcluding(excludeAddr)
    local occupied = {}
    local _, hostLoc = GetHostPawnAndTransform()
    if hostLoc then occupied[#occupied + 1] = hostLoc end
    local _, remotes = GetAllControllers()
    for _, pc in ipairs(remotes) do
        if pc:GetAddress() ~= excludeAddr then
            local l = GetActorLoc(GetPCPawn(pc))
            if l then occupied[#occupied + 1] = l end
        end
    end
    return occupied
end

local function WarpRemoteToSafeTarget(pc, preferHost)
    local pawn = GetPCPawn(pc)
    if not Ctx.SafeIsValid(pawn) then return false end
    if IsPawnHiding(pawn) then return false end
    local hostLoc, hostRot, startLoc, startRot = GetSafeStageAnchor()
    local anchor = preferHost and (hostLoc or startLoc) or (startLoc or hostLoc)
    local rot = preferHost and (hostRot or startRot) or (startRot or hostRot)
    if not anchor then return false end

    local occupied = CollectOccupiedExcluding(pc:GetAddress())
    local safeLoc = FindSafeSpotAroundAnchors(pawn, { anchor }, occupied, 180.0)
    if safeLoc and SafeSetPlayerLoc(pawn, safeLoc, rot) then
        ApplyPlayerPairNoBlock()
        return true
    end
    return false
end

-- Exact static Start Room pin (zero horizontal offset risk while client is still streaming/generating map!)
local function PinLoadingGuestToStartRoom(pc, startLoc, startRot)
    local pawn = GetPCPawn(pc)
    if not Ctx.SafeIsValid(pawn) or not startLoc then return false end
    if IsPawnHiding(pawn) then return false end
    local ok = SafeSetPlayerLoc(pawn, { X = startLoc.X, Y = startLoc.Y, Z = startLoc.Z + 8.0 }, startRot)
    if ok then ApplyPlayerPairNoBlock() end
    return ok
end

-- =============================================================================
-- 4. Host Mid-Game Lobby Reopen Engine (100% Pure-Lua, Vanilla Guest Compatible!)
-- =============================================================================
local function GetSessionSub()
    local cached = CtrlCache.sessionSub
    if Ctx.SafeIsValid(cached) then
        -- Double-check cached instance is never a Default__ CDO (CDO returns inSession=false forever, breaking late-join!)
        if CtrlCache.nonCdo[cached:GetAddress()] then
            return cached
        end
    end
    local function pickLive(obj)
        if not Ctx.SafeIsValid(obj) then return nil end
        local addr = obj:GetAddress()
        if CtrlCache.cdo[addr] then return nil end
        if not CtrlCache.nonCdo[addr] then
            local fn = ""
            pcall(function() fn = obj:GetFullName() end)
            if type(fn) == "string" and fn:find("Default__", 1, true) then
                CtrlCache.cdo[addr] = true
                return nil
            end
            CtrlCache.nonCdo[addr] = true
        end
        return obj
    end
    local sub = pickLive(FindFirstOf("SC2SessionSubsystem"))
    if not sub then
        local all = FindAllOf("SC2SessionSubsystem")
        if type(all) == "table" then
            for _, cand in ipairs(all) do
                sub = pickLive(cand)
                if sub then break end
            end
        end
    end
    CtrlCache.sessionSub = sub
    return sub
end

local function IsLobbyWidgetOpen()
    if ActiveStageSync then return false end
    local now = os.clock()
    if (now - CtrlCache.lobbyOpenAt) < 0.6 then
        return CtrlCache.lobbyOpenVal
    end
    local open = false
    pcall(function()
        local list = FindAllOf("SC2LobbyWidget")
        if type(list) == "table" then
            for _, lw in ipairs(list) do
                if Ctx.SafeIsValid(lw) then
                    local addr = lw:GetAddress()
                    if not CtrlCache.cdo[addr] then
                        if not CtrlCache.nonCdo[addr] then
                            local fn = ""
                            pcall(function() fn = lw:GetFullName() end)
                            if type(fn) == "string" and fn:find("Default__", 1, true) then
                                CtrlCache.cdo[addr] = true
                            else
                                CtrlCache.nonCdo[addr] = true
                            end
                        end
                        if CtrlCache.nonCdo[addr] and lw:IsInViewport() == true then
                            open = true
                            break
                        end
                    end
                end
            end
        end
    end)
    CtrlCache.lobbyOpenAt = now
    CtrlCache.lobbyOpenVal = open
    return open
end

local function CountTArray(arr)
    if not arr then return 0 end
    if type(arr) == "table" then return #arr end
    local cnt = 0
    local okNum, n = pcall(function() return arr:GetArrayNum() end)
    if okNum and type(n) == "number" then return n end
    pcall(function()
        arr:ForEach(function() cnt = cnt + 1 end)
    end)
    return cnt
end

local CustomPropsRegistered = false
local PulsedMemberNames = {} -- [playerName] = true (fallback when native < v105)
local PulsedMemberIds = {}   -- [uidHex] = true (exact EOS UniqueNetId hashes from SC2Native_GetLobbyStatus!)
local LastPulsedMemberCount = 1
local LastLoggedLobbySig = nil
local LastMonitorErrTime = 0
local MAX_LOBBY_BY_IDX = { [0] = 4, [1] = 8, [2] = 12, [3] = 16 }
local LastPublishedRoomTitle = nil
local LastRoomTitleUpdateTime = 0
local LobbyRecycledCount = 0

function M.HasNativeHelper()
    if type(SC2Native_GetVersion) ~= "function" then return false end
    local ok, v = pcall(SC2Native_GetVersion)
    return ok and (tonumber(v) or 0) >= 100
end

function M.GetNativeVersion()
    if type(SC2Native_GetVersion) ~= "function" then return 0 end
    local ok, v = pcall(SC2Native_GetVersion)
    return ok and (tonumber(v) or 0) or 0
end

local NativeCustomExportFixed = false
local NativeCustomExportSites = 0
local VerCompat = {
    active = false,
    totalCount = 0,
    lastLocalVer = 0,
    lastRemoteVer = 0,
    lastWarnAt = 0,
    lastPulseTime = 0,
    repulseCount = 0,
    lobbyFullClosed = false,
}

function M.ApplyAllowVersionMismatch(enable)
    local want = (enable == true)
    if M.HasNativeHelper() and type(SC2Native_SetAllowVersionMismatch) == "function" then
        local ok, res = pcall(SC2Native_SetAllowVersionMismatch, want)
        if ok and res == true then
            VerCompat.active = want
            if Ctx and Ctx.LogAlways then
                Ctx.LogAlways("MultiExpand: AllowVersionMismatch = %s (native v%d)", tostring(want), M.GetNativeVersion())
            elseif Ctx and Ctx.Log then
                Ctx.Log("MultiExpand: Applied native AllowVersionMismatch = %s", tostring(want))
            end
            return true
        end
    end
    VerCompat.active = false
    return false
end

function M.IsVersionMismatchAllowed()
    return Ctx and Ctx.Config and tonumber(Ctx.Config.allowVersionMismatch) == 1 or false
end

function M.GetVersionMismatchState()
    return {
        enabled = M.IsVersionMismatchAllowed(),
        nativeActive = VerCompat.active == true,
        nativeSupported = (type(SC2Native_SetAllowVersionMismatch) == "function") and (M.GetNativeVersion() >= 111),
        totalCount = VerCompat.totalCount or 0,
        lastLocalVer = VerCompat.lastLocalVer or 0,
        lastRemoteVer = VerCompat.lastRemoteVer or 0,
    }
end

function M.ToggleAllowVersionMismatch()
    if not Ctx or not Ctx.Config then return false, false end
    local nextVal = (tonumber(Ctx.Config.allowVersionMismatch) == 1) and 0 or 1
    Ctx.Config.allowVersionMismatch = nextVal
    if type(Ctx.SaveConfig) == "function" then pcall(Ctx.SaveConfig) end
    local applied = M.ApplyAllowVersionMismatch(nextVal == 1)
    if nextVal == 1 then
        if applied then
            Ctx.Notify(Ctx.T("다른 버전 게스트 입장: ON [경고: 소규모 패치만 호환되며, 대규모 패치 간에는 동기화 오류·튕김이 발생할 수 있습니다]"), 0)
        else
            Ctx.Notify(Ctx.T("다른 버전 게스트 입장 설정 저장: ON (Native v111 활성화 위해 게임 재시작 필요)"), 0)
        end
    else
        Ctx.Notify(Ctx.T("다른 버전 게스트 입장: OFF (바닐라 동일 버전 검사 복원)"), 0)
    end
    return nextVal == 1, applied
end

function VerCompat.BroadcastGuestWarning(locV, remV)
    local localPC, remotes = GetAllControllers()
    if #remotes == 0 then return end
    local hostPs = Ctx.SafeIsValid(localPC) and localPC.PlayerState or nil
    local warnMsg = string.format(
        "[WARNING] Host & Guest game versions differ (0x%X / 0x%X)! Desync or crash may occur. / 호스트와 게임 버전이 다릅니다! 동기화 오류나 튕김이 발생할 수 있습니다.",
        tonumber(locV) or 0, tonumber(remV) or 0)
    for _, pc in ipairs(remotes) do
        if IsRemoteControllerAlive(pc) then
            if Ctx.SafeIsValid(hostPs) then
                pcall(function()
                    pc:ClientSC2Call(pc, FName("SC2_TextChat"), { hostPs }, { "", "", "", warnMsg, "2", "false", "false" })
                end)
            end
            pcall(function() pc:ClientMessage(warnMsg, FName(""), 12.0) end)
        end
    end
end

function VerCompat.Poll(now)
    if type(SC2Native_PopVersionMismatch) ~= "function" then return end
    local ok, pending, locV, remV, total = pcall(SC2Native_PopVersionMismatch)
    if (not ok) or (tonumber(pending) or 0) <= 0 then return end
    locV = tonumber(locV) or 0
    remV = tonumber(remV) or 0
    VerCompat.totalCount = tonumber(total) or (VerCompat.totalCount + 1)
    VerCompat.lastLocalVer = locV
    VerCompat.lastRemoteVer = remV
    if (now - VerCompat.lastWarnAt) < 1.5 then return end
    VerCompat.lastWarnAt = now
    if Ctx and Ctx.LogAlways then
        Ctx.LogAlways("MultiExpand: [VERSION MISMATCH WARNING] Allowed different-version Guest handshake! (Host=0x%08X, Guest=0x%08X, total=%d)",
            locV, remV, VerCompat.totalCount)
    else
        Ctx.Log("MultiExpand: [VERSION MISMATCH WARNING] Allowed different-version Guest handshake! (Host=0x%08X, Guest=0x%08X, total=%d)",
            locV, remV, VerCompat.totalCount)
    end
    Ctx.Notify(Ctx.T("[경고] 게임 버전이 다른 게스트가 입장했습니다! 동기화 오류·강제 퇴장·튕김이 발생할 수 있습니다. (Host=0x%X / Guest=0x%X)",
        locV, remV), 0)
    -- Relay warning into in-game chat once the mismatched Guest's PlayerController finishes connecting
    DelayOnGameThread(2800, function() pcall(VerCompat.BroadcastGuestWarning, locV, remV) end)
    DelayOnGameThread(6500, function() pcall(VerCompat.BroadcastGuestWarning, locV, remV) end)
end

function M.ApplyPreventHostAutoLeave(prevent)
    if M.HasNativeHelper() and type(SC2Native_SetPreventHostAutoLeave) == "function" then
        local ok, res = pcall(SC2Native_SetPreventHostAutoLeave, prevent == true)
        if ok and res == true then
            if Ctx and Ctx.Log then
                Ctx.Log("MultiExpand: Applied native PreventHostAutoLeave = %s (blocks vanilla 1-player auto-room-close!)", tostring(prevent == true))
            end
            return true
        end
    end
    return false
end

function M.ApplyFixCustomExport(enable)
    if M.HasNativeHelper() and type(SC2Native_SetFixCustomExport) == "function" then
        local ok, res, sites = pcall(SC2Native_SetFixCustomExport, enable ~= false)
        if ok then
            NativeCustomExportSites = tonumber(sites) or 0
            NativeCustomExportFixed = (res == true and NativeCustomExportSites >= 2)
            return NativeCustomExportFixed, NativeCustomExportSites
        end
    end
    NativeCustomExportFixed = false
    NativeCustomExportSites = 0
    return false, 0
end

function M.GetCustomExportFixState()
    return NativeCustomExportFixed == true, NativeCustomExportSites
end

local function ParseMemberIdsStr(idsStr)
    local hostId = nil
    local guestIds = {}
    local allIds = {}
    if type(idsStr) == "string" and idsStr ~= "" then
        for tok in idsStr:gmatch("[^,]+") do
            if tok:sub(1, 2) == "H:" then
                hostId = tok:sub(3)
                allIds[#allIds + 1] = hostId
            else
                guestIds[#guestIds + 1] = tok
                allIds[#allIds + 1] = tok
            end
        end
    end
    return hostId, guestIds, allIds
end

local function GetNativeLobbyStatus(sub)
    local st = {
        native = false,
        inSession = false,
        sessionState = 0,
        isHost = false,
        memberCount = 0,
        maxPublic = 0,
        openPublic = 0,
        bWaiting = false,
        memberIdsStr = "",
        hostId = nil,
        guestIds = {},
        allIds = {},
    }
    if not Ctx.SafeIsValid(sub) then return st end
    if type(SC2Native_GetLobbyStatus) == "function" and M.GetNativeVersion() >= 105 then
        local ok, inSess, state, isH, memCnt, maxPub, openPub, bWait, idsStr = pcall(SC2Native_GetLobbyStatus, sub:GetAddress())
        if ok then
            st.native = true
            st.inSession = (inSess == true)
            st.sessionState = tonumber(state) or 0
            st.isHost = (isH == true)
            st.memberCount = tonumber(memCnt) or 0
            st.maxPublic = tonumber(maxPub) or 0
            st.openPublic = tonumber(openPub) or 0
            st.bWaiting = (bWait == true)
            st.memberIdsStr = tostring(idsStr or "")
            st.hostId, st.guestIds, st.allIds = ParseMemberIdsStr(st.memberIdsStr)
            return st
        end
    end
    -- Fallback when native v105 is not yet loaded
    pcall(function()
        st.inSession = sub:SC2_IsInLobby() == true
        st.isHost = sub:SC2_IsRoomHost() == true
        st.bWaiting = sub:SC2_IsWaitingInRoom() == true
        if st.inSession then
            st.sessionState = st.bWaiting and 2 or 4
            st.memberCount = CountTArray(sub:SC2_GetRoomMemberNames())
        end
    end)
    return st
end

local function LogLobbyStatusIfChanged(st)
    if not st or not Ctx or not Ctx.Log then return end
    if not (Ctx.IsVerboseLog and Ctx.IsVerboseLog()) then return end
    local _, remotes = GetAllControllers()
    local sig = string.format("%s|%d|%s|%d|%d|%s|%s|%d",
        tostring(st.inSession), st.sessionState, tostring(st.isHost),
        st.memberCount, st.openPublic, tostring(st.bWaiting), st.memberIdsStr, #remotes)
    if sig ~= LastLoggedLobbySig then
        LastLoggedLobbySig = sig
        if st.inSession or st.memberCount > 0 then
            Ctx.Log("MultiExpand: LobbyStatus (native=%s, in=%s, state=%d, host=%s, members=%d/%d, open=%d, wait=%s, ids='%s', remotes=%d)",
                tostring(st.native), tostring(st.inSession), st.sessionState, tostring(st.isHost),
                st.memberCount, st.maxPublic, st.openPublic, tostring(st.bWaiting), st.memberIdsStr, #remotes)
        end
    end
end

function M.GetConfiguredMaxLobbyPlayers()
    if Ctx and Ctx.Config then
        local direct = tonumber(Ctx.Config.maxLobbyPlayers)
        if direct then
            direct = math.floor(direct + 0.5)
            if direct < 2 then direct = 2 elseif direct > 64 then direct = 64 end
            return direct
        end
        local idx = tonumber(Ctx.Config.maxLobbyPlayersIdx)
        if idx ~= nil and MAX_LOBBY_BY_IDX[idx] then
            return MAX_LOBBY_BY_IDX[idx]
        end
    end
    return 4
end

local function GetRoomMemberNameList(sub)
    local out = {}
    if not Ctx.SafeIsValid(sub) then return out end
    pcall(function()
        local arr = sub:SC2_GetRoomMemberNames()
        if not arr then return end
        if type(arr) == "table" then
            for _, v in ipairs(arr) do
                local s = ToLuaStr(v)
                if s ~= "" then out[#out + 1] = s end
            end
        else
            arr:ForEach(function(_, elem)
                local s = ToLuaStr(elem:get())
                if s ~= "" then out[#out + 1] = s end
            end)
        end
    end)
    return out
end

local function MarkCurrentMembersAsPulsed(sub)
    PulsedMemberNames = {}
    PulsedMemberIds = {}
    LastPulsedMemberCount = 1
    if not Ctx.SafeIsValid(sub) then return end
    local st = GetNativeLobbyStatus(sub)
    if st.native then
        for _, gid in ipairs(st.guestIds) do
            PulsedMemberIds[gid] = true
        end
        LastPulsedMemberCount = math.max(1, st.memberCount)
    else
        LastPulsedMemberCount = math.max(1, st.memberCount)
    end
    local hostName = ""
    pcall(function() hostName = ToLuaStr(sub:SC2_GetLocalPlayerName()) end)
    if hostName ~= "" then PulsedMemberNames[hostName] = true end
    local names = GetRoomMemberNameList(sub)
    for _, nm in ipairs(names) do
        PulsedMemberNames[nm] = true
    end
end

local function CountNewWaitingGuests(sub)
    if not Ctx.SafeIsValid(sub) then return 0, 0 end
    local st = GetNativeLobbyStatus(sub)
    LogLobbyStatusIfChanged(st)

    -- Primary path: Native C++ EOS MemberSettings inspection (immune to UE4SS TArray<FString> bugs & empty SC2_NAME!)
    if st.native then
        if not st.inSession then return 0, 0 end
        local presentIds = {}
        for _, gid in ipairs(st.guestIds) do presentIds[gid] = true end
        -- Clear anyone who left the EOS lobby so they can rejoin cleanly later
        for k, _ in pairs(PulsedMemberIds) do
            if not presentIds[k] then
                PulsedMemberIds[k] = nil
            end
        end
        local waitingById = 0
        for _, gid in ipairs(st.guestIds) do
            if not PulsedMemberIds[gid] then
                waitingById = waitingById + 1
            end
        end
        local totalMem = math.max(st.memberCount, (st.hostId and 1 or 0) + #st.guestIds)
        -- Secondary count guard if memberCount incremented before UID table populated
        local waitingByCnt = 0
        if waitingById == 0 and totalMem > 1 and #st.guestIds == 0 then
            local _, remotes = GetAllControllers()
            local baseline = math.max(1 + #remotes, LastPulsedMemberCount)
            if totalMem > baseline then
                waitingByCnt = totalMem - baseline
            end
        end
        if totalMem < LastPulsedMemberCount then
            LastPulsedMemberCount = math.max(1, totalMem)
        end
        return math.max(waitingById, waitingByCnt), totalMem
    end

    -- Fallback path (when native v105 DLL is not loaded yet): combine GetRoomMemberNameList + CountTArray!
    local hostName = ""
    pcall(function() hostName = ToLuaStr(sub:SC2_GetLocalPlayerName()) end)
    local names = GetRoomMemberNameList(sub)
    local rawArrCnt = 0
    pcall(function() rawArrCnt = CountTArray(sub:SC2_GetRoomMemberNames()) end)
    local totalMem = math.max(#names, rawArrCnt)
    local present = {}
    for _, nm in ipairs(names) do present[nm] = true end
    for k, _ in pairs(PulsedMemberNames) do
        if k ~= hostName and not present[k] then
            PulsedMemberNames[k] = nil
        end
    end
    local waiting = 0
    for _, nm in ipairs(names) do
        if nm ~= hostName and not PulsedMemberNames[nm] then
            waiting = waiting + 1
        end
    end
    if waiting == 0 and totalMem > 1 then
        local _, remotes = GetAllControllers()
        local baseline = math.max(1 + #remotes, LastPulsedMemberCount)
        if totalMem > baseline then
            waiting = totalMem - baseline
        end
    end
    if totalMem < LastPulsedMemberCount then
        LastPulsedMemberCount = math.max(1, totalMem)
    end
    return waiting, totalMem
end

local function EnsureSessionCustomProps()
    if CustomPropsRegistered then return true end
    if type(RegisterCustomProperty) ~= "function" or type(PropertyTypes) ~= "table" then
        return false
    end
    local cls = "/Script/ShadowCorridor2.SC2SessionSubsystem"
    -- Only bind verified Steam-patch-stable offsets (bHadGuestJoin & bLeaveMatch moved in Steam update -> handled dynamically by SC2_LobbyNative v107!)
    local defs = {
        { Name = "SC2_PendingRoomName",   Type = PropertyTypes.StrProperty,  BelongsToClass = cls, OffsetInternal = 0xa8 },
        { Name = "SC2_bWasClientLeaving", Type = PropertyTypes.ByteProperty, BelongsToClass = cls, OffsetInternal = 0x120 },
        { Name = "SC2_bWasHostLeaving",   Type = PropertyTypes.ByteProperty, BelongsToClass = cls, OffsetInternal = 0x121 },
    }
    for _, d in ipairs(defs) do
        pcall(RegisterCustomProperty, d)
    end
    CustomPropsRegistered = true
    return true
end

local function ClearHadGuestJoinFlag(sub)
    if not Ctx.SafeIsValid(sub) then return end
    if M.HasNativeHelper() and type(SC2Native_ClearHadGuestJoin) == "function" then
        pcall(SC2Native_ClearHadGuestJoin, sub:GetAddress())
    end
end

local function StripRoomCountTag(name)
    local s = tostring(name or "")
    for _ = 1, 4 do
        local nextS = s:gsub("%s*%[%d+/%d+%]%s*$", "")
            :gsub("%s*%[%d+명%]%s*$", "")
            :gsub("%s*%[%d+P%]%s*$", "")
            :gsub("%s*%[%d+人%]%s*$", "")
        if nextS == s then break end
        s = nextS
    end
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    if ChatTr and ChatTr.room and ChatTr.room.hostBase ~= "" then
        local hb = ChatTr.room.hostBase
        if s == hb or s:sub(1, #hb + 3) == (hb .. " / ") then
            s = hb
        end
    end
    if s == "" then return "SC2 Room" end
    return s
end

local function CaptureFallbackLobbyArgs(sub)
    if SavedHostLobbyArgs and not SavedHostLobbyArgs._placeholder then
        return SavedHostLobbyArgs
    end
    EnsureSessionCustomProps()
    local args = SavedHostLobbyArgs or {
        roomName = "SC2 Room",
        bUsePassword = false,
        password = "",
        bAllowCheatCalta = true,
        storyMode = 0,
        bVoiceChat = true,
        _placeholder = true,
    }
    if Ctx.SafeIsValid(sub) then
        pcall(function()
            local pw = ToLuaStr(sub:SC2_GetCurrentRoomPassword())
            if pw ~= "" then
                args.bUsePassword = true
                args.password = pw
            end
            args.bAllowCheatCalta = sub:SC2_AreCheatCaltaAllowed() == true
            args.storyMode = tonumber(sub:SC2_GetRoomStoryMode()) or 0
            args.bVoiceChat = sub:SC2_IsRoomVoiceChatAllowed() == true

            local liveName = ""
            pcall(function()
                local roomInfo = {}
                if sub.SC2_GetCurrentRoom and sub:SC2_GetCurrentRoom(roomInfo) == true then
                    liveName = ToLuaStr(roomInfo.RoomName)
                end
            end)
            local savedName = ""
            pcall(function() savedName = ToLuaStr(sub.SC2_PendingRoomName) end)
            local pickedName = (savedName ~= "") and savedName or liveName
            if pickedName ~= "" then
                args.roomName = StripRoomCountTag(pickedName)
                args._placeholder = false
            else
                local hostName = ToLuaStr(sub:SC2_GetLocalPlayerName())
                if hostName ~= "" then
                    args.roomName = hostName .. "'s Room"
                end
                args._placeholder = true
            end
        end)
    end
    SavedHostLobbyArgs = args
    return args
end

local function GetLiveHostPlayerCount(sub)
    local st = GetNativeLobbyStatus(sub)
    local waitingCnt, eosMemCnt = CountNewWaitingGuests(sub)
    -- Match vanilla SC2_FindPublicLobbies (0x4d1016d): NumPublicConnections - NumOpenPublicConnections updates immediately on join/leave!
    local eosOcc = 0
    if st.native and st.maxPublic > 0 and st.openPublic >= 0 and st.openPublic <= st.maxPublic then
        eosOcc = st.maxPublic - st.openPublic
    end
    local eosLive = (eosOcc > 0) and eosOcc or eosMemCnt

    if IsLobbyWidgetOpen() then
        return math.max(1, eosLive)
    end

    local _, remotes = GetAllControllers(true)
    local serverCnt = 1 + #remotes
    local activeWaiting = (LobbyReopenState == "open") and waitingCnt or 0
    local inTravelGrace = (LastStartRoomGameTime > 0) and ((os.clock() - LastStartRoomGameTime) < 15.0)

    if LobbyRecycledCount == 0 then
        -- Same EOS lobby (standard case):
        -- 1) During 15s ClientTravel grace right after Start/Pulse, keep eosLive floor so count never dips to 1 while guests load.
        -- 2) During normal gameplay, clamp serverCnt + activeWaiting to max(serverCnt, eosLive):
        --    prevents double-counting already-connected guests AND immediately drops count when a guest leaves ListenServer!
        if inTravelGrace then
            return math.max(1, math.max(serverCnt + activeWaiting, eosLive))
        end
        return math.max(1, math.min(serverCnt + activeWaiting, math.max(serverCnt, eosLive)))
    end

    -- Recycled lobby after hitting capacity: ListenServer holds earlier wave(s), fresh EOS lobby holds new waiting wave
    return math.max(1, serverCnt + activeWaiting)
end

local function BuildDynamicRoomTitle(sub, overrideMaxP)
    local args = CaptureFallbackLobbyArgs(sub)
    local base = StripRoomCountTag(args and args.roomName or "SC2 Room")
    if ChatTr and ChatTr.SyncHostRoomTranslation then
        ChatTr.SyncHostRoomTranslation(base)
    end
    local countSuffix = ""
    if (not Ctx) or (not Ctx.Config) or tonumber(Ctx.Config.dynamicRoomTitleMode) ~= 0 then
        local maxP = overrideMaxP or M.GetConfiguredMaxLobbyPlayers()
        local curP = GetLiveHostPlayerCount(sub)
        if curP <= maxP then
            countSuffix = string.format(" [%d/%d]", curP, maxP)
        else
            countSuffix = string.format(" [%dP]", curP)
        end
    end
    if ChatTr and ChatTr.FormatHostRoomTitleWithTr then
        return ChatTr.FormatHostRoomTitleWithTr(base, countSuffix)
    end
    return base .. countSuffix
end

function M.ApplyMaxLobbyPlayers(maxPlayers, liveUpdateLobby)
    local n = math.floor((tonumber(maxPlayers) or M.GetConfiguredMaxLobbyPlayers()) + 0.5)
    if n < 2 then n = 2 elseif n > 64 then n = 64 end

    -- Always update ALL GameSession instances (live GameMode.GameSession + CDO) so AGameSession::ApproveLogin never hits "Server full."!
    pcall(function()
        local allGs = FindAllOf("GameSession")
        if type(allGs) == "table" then
            for _, gs in ipairs(allGs) do
                if Ctx and Ctx.SafeIsValid(gs) then
                    gs.MaxPlayers = n
                end
            end
        end
        local gm = FindFirstOf("GameModeBase")
        if Ctx and Ctx.SafeIsValid(gm) and Ctx.SafeIsValid(gm.GameSession) then
            gm.GameSession.MaxPlayers = n
        end
    end)

    local nativeApplied = false
    if M.HasNativeHelper() and type(SC2Native_SetMaxLobbyPlayers) == "function" then
        local ok, res = pcall(SC2Native_SetMaxLobbyPlayers, n)
        if ok and res == true then
            nativeApplied = true
            if Ctx and Ctx.Log then
                Ctx.Log("MultiExpand: Applied native MaxLobbyPlayers = %d", n)
            end
        end
    end

    local liveUpdated = false
    local currentEosMembers = 0
    if liveUpdateLobby and M.HasNativeHelper() and type(SC2Native_SetLobbyMaxPlayers) == "function" then
        local sub = GetSessionSub()
        if Ctx.SafeIsValid(sub) then
            local st = GetNativeLobbyStatus(sub)
            currentEosMembers = st.memberCount or 0
            if st.inSession and st.isHost and st.sessionState > 1 and st.sessionState < 7 then
                -- EOS rejects SetMaxMembers smaller than active lobby memberCount -> clamp live EOS call safely
                local liveMax = math.max(n, currentEosMembers)
                local desiredTitle = nil
                pcall(function()
                    if Ctx.Config and (tonumber(Ctx.Config.dynamicRoomTitleMode) ~= 0 or tonumber(Ctx.Config.autoTranslateRoomTitle) ~= 0) then
                        desiredTitle = BuildDynamicRoomTitle(sub, n)
                    end
                end)
                local okL, resL
                if desiredTitle and desiredTitle ~= "" then
                    okL, resL = pcall(SC2Native_SetLobbyMaxPlayers, sub:GetAddress(), liveMax, desiredTitle)
                else
                    okL, resL = pcall(SC2Native_SetLobbyMaxPlayers, sub:GetAddress(), liveMax)
                end
                if okL and resL == true then
                    liveUpdated = true
                    if desiredTitle then
                        LastPublishedRoomTitle = desiredTitle
                        LastRoomTitleUpdateTime = os.clock()
                    end
                    Ctx.Log("MultiExpand: Live-updated open EOS Lobby MaxPlayers = %d (cfg=%d, members=%d, title='%s')",
                        liveMax, n, currentEosMembers, tostring(desiredTitle or ""))
                end
            end
        end
    end

    OptimizeMultiplayerNetBandwidth(true)
    return nativeApplied, liveUpdated, currentEosMembers
end

function M.SetConfiguredMaxLobbyPlayers(newMax, liveUpdateLobby)
    local n = math.floor((tonumber(newMax) or 4) + 0.5)
    if n < 2 then n = 2 elseif n > 64 then n = 64 end
    if Ctx and Ctx.Config then
        Ctx.Config.maxLobbyPlayers = n
        if n <= 4 then Ctx.Config.maxLobbyPlayersIdx = 0
        elseif n <= 8 then Ctx.Config.maxLobbyPlayersIdx = 1
        elseif n <= 12 then Ctx.Config.maxLobbyPlayersIdx = 2
        else Ctx.Config.maxLobbyPlayersIdx = 3 end
        if Ctx.SaveConfig then
            pcall(Ctx.SaveConfig)
        end
    end
    local applied, liveOk, curMem = M.ApplyMaxLobbyPlayers(n, liveUpdateLobby ~= false)
    return n, liveOk, curMem, applied
end

local function SyncLobbyRoomTitle(sub, now, force)
    if not M.HasNativeHelper() or type(SC2Native_SetLobbyRoomName) ~= "function" then return false end
    if not Ctx.SafeIsValid(sub) then return false end
    local st = GetNativeLobbyStatus(sub)
    if not st.inSession or not st.isHost then return false end
    -- NEVER call UpdateSession while EOS CreateLobby (state=1) or Destroy (state=7) is in flight,
    -- or within 2.0s of Lobby creation (while vanilla PublishLocalPlayerName is still in flight)!
    if st.native and (st.sessionState <= 1 or st.sessionState >= 7) then return false end
    if (now - LastHostCreateTime) < 2.0 then return false end
    if (not force) and (not st.bWaiting) then return false end

    local desired = BuildDynamicRoomTitle(sub)
    if (not force) and desired == LastPublishedRoomTitle then return false end
    if (not force) and (now - LastRoomTitleUpdateTime) < 2.2 then return false end

    local ok, res = pcall(SC2Native_SetLobbyRoomName, sub:GetAddress(), desired)
    if ok and res == true then
        LastPublishedRoomTitle = desired
        LastRoomTitleUpdateTime = now
        Ctx.Log("MultiExpand: Updated EOS SC2_ROOMNAME -> '%s'", desired)
        return true
    end
    return false
end

function M.ApplyDisableHostMigration(disable)
    if M.HasNativeHelper() and type(SC2Native_SetDisableHostMigration) == "function" then
        local ok, res = pcall(SC2Native_SetDisableHostMigration, disable == true)
        if ok and res == true then
            if Ctx and Ctx.Log then
                Ctx.Log("MultiExpand: Applied native DisableHostMigration = %s (prevents EOS ghost/duplicate rooms)", tostring(disable == true))
            end
            return true
        end
    end
    return false
end

local function CloseHostLobbyImmediately(sub, reason)
    if not Ctx.SafeIsValid(sub) then return false end
    local inLobby, isHost = false, false
    pcall(function()
        inLobby = sub:SC2_IsInLobby() == true
        isHost = sub:SC2_IsRoomHost() == true
    end)
    if not inLobby or not isHost then return false end

    if M.HasNativeHelper() and type(SC2Native_CloseLobbyNow) == "function" then
        local ok, res = pcall(SC2Native_CloseLobbyNow, sub:GetAddress())
        if ok and res == true then
            Ctx.Log("MultiExpand: Native CloseLobbyNow succeeded (%s) -> SC2_CLOSED=1 + DestroySession!", tostring(reason or "cleanup"))
            return true
        end
    end
    local ok = pcall(function() sub:SC2_LeaveLobby() end)
    Ctx.Log("MultiExpand: Called SC2_LeaveLobby (%s, ok=%s)", tostring(reason or "cleanup"), tostring(ok))
    return ok
end

local function ResetLobbyReopenState(clearHostConfirm)
    LobbyReopenState = "idle"
    MemberDetectedTime = nil
    ManualReopenRequested = false
    ActiveDestroyProxy = nil
    if clearHostConfirm then
        HostMatchConfirmed = false
        SavedHostLobbyArgs = nil
        PulsedMemberNames = {}
        PulsedMemberIds = {}
        LastPulsedMemberCount = 1
        LastPublishedRoomTitle = nil
        LastLoggedLobbySig = nil
        LobbyRecycledCount = 0
        VerCompat.lastPulseTime = 0
        VerCompat.repulseCount = 0
        VerCompat.lobbyFullClosed = false
        if ChatTr and ChatTr.ResetHostRoomTr then ChatTr.ResetHostRoomTr() end
    end
end

function M.IsLobbyRecycleHost()
    return HostMatchConfirmed and (LobbyReopenState ~= "idle")
end

local function BeginLobbyReopenNow(gi, sub, now)
    CaptureFallbackLobbyArgs(sub)
    LastReopenAttemptTime = now
    MemberDetectedTime = nil
    M.ApplyPreventHostAutoLeave(true)
    ClearHadGuestJoinFlag(sub)

    local st = GetNativeLobbyStatus(sub)
    local inLobby = st.inSession

    if inLobby then
        -- PREFERRED PATH: SC2_LobbyNative C++ helper (updates SC2_STARTED=0 directly on EOS WITHOUT SC2_CLOSED=1!)
        -- Existing vanilla guests stay 100% connected, VoiceChat stays alive, and room immediately reappears in vanilla room list!
        if M.HasNativeHelper() and type(SC2Native_SetLobbyStarted) == "function" then
            local maxP = M.GetConfiguredMaxLobbyPlayers()
            M.ApplyMaxLobbyPlayers(maxP)
            local _, curMemCnt = CountNewWaitingGuests(sub)
            local _, liveRemRe = GetAllControllers(true)
            local liveSrvRe = 1 + #liveRemRe
            if liveSrvRe >= maxP or curMemCnt >= maxP then
                -- Room reached max capacity: NEVER destroy/recycle to overflow maxP — hide & block late-join until a slot frees up!
                local fullTitle = BuildDynamicRoomTitle(sub)
                pcall(SC2Native_SetLobbyStarted, sub:GetAddress(), 1, fullTitle)
                LastPublishedRoomTitle = fullTitle
                LastRoomTitleUpdateTime = now
                LobbyReopenState = "idle"
                MemberDetectedTime = nil
                ManualReopenRequested = false
                if not VerCompat.lobbyFullClosed then
                    VerCompat.lobbyFullClosed = true
                    local dispCur = math.max(liveSrvRe, curMemCnt)
                    Ctx.Notify(Ctx.T("방 인원 만석 (%d/%d명) — 난입 자동 차단 및 목록 숨김", dispCur, maxP), 0)
                    if Ctx and Ctx.LogAlways then
                        Ctx.LogAlways("MultiExpand: Room full (srv=%d, eos=%d, max=%d) -> auto-hid lobby (SC2_STARTED=1) & blocked late-join!",
                            liveSrvRe, curMemCnt, maxP)
                    end
                end
                return false
            end
            if curMemCnt < maxP then
                local desiredTitle = BuildDynamicRoomTitle(sub)
                local ok, res = pcall(SC2Native_SetLobbyStarted, sub:GetAddress(), 0, desiredTitle)
                if ok and res == true then
                    MarkCurrentMembersAsPulsed(sub)
                    VerCompat.lobbyFullClosed = false
                    LobbyReopenState = "open"
                    LobbyStateTime = now
                    MemberDetectedTime = nil
                    ManualReopenRequested = false
                    LastPublishedRoomTitle = desiredTitle
                    LastRoomTitleUpdateTime = now
                    Ctx.Notify(Ctx.T("난입 로비 개방 완료! '%s' (기존 인원 유지, 목록 노출 중)", desiredTitle), 0)
                    if Ctx and Ctx.LogAlways then
                        Ctx.LogAlways("MultiExpand: Reopen SC2_STARTED=0 OK (title='%s', mem=%d/%d, open=%d)",
                            desiredTitle, math.max(1, curMemCnt), maxP, st.openPublic)
                    else
                        Ctx.Log("MultiExpand: Native SC2_STARTED=0 reopen succeeded (title='%s', %d/%d members, no SC2_CLOSED!)",
                            desiredTitle, math.max(1, curMemCnt), maxP)
                    end
                    return true
                else
                    if Ctx and Ctx.LogAlways then
                        Ctx.LogAlways("MultiExpand WARN: SC2Native_SetLobbyStarted(0) failed (ok=%s, res=%s, state=%d, host=%s)",
                            tostring(ok), tostring(res), st.sessionState, tostring(st.isHost))
                    else
                        Ctx.Log("MultiExpand: SC2Native_SetLobbyStarted(0) returned false (ok=%s, res=%s, state=%d)",
                            tostring(ok), tostring(res), st.sessionState)
                    end
                end
            end
        end

        -- FALLBACK PATH (Pure Lua when SC2_LobbyNative DLL is not loaded):
        -- SC2_LeaveLobby sets SC2_CLOSED=1 on EOS which disconnects vanilla guests, so only allow when 0 remote guests are connected.
        local _, remotes = GetAllControllers()
        if #remotes > 0 then
            if ManualReopenRequested then
                Ctx.Notify(Ctx.T("SC2_LobbyNative 미로드 상태: 게스트(%d명) 접속 중에는 바닐라 퇴장 방지를 위해 재개방을 보류합니다.", #remotes), 0)
            end
            ManualReopenRequested = false
            LastReopenAttemptTime = now + 10.0
            return false
        end

        EnsureSessionCustomProps()
        local canProtectServer = false
        pcall(function()
            canProtectServer = (type(sub.SC2_bWasHostLeaving) == "number")
        end)
        if not canProtectServer then
            Ctx.Log("MultiExpand: Cannot bind SC2SessionSubsystem+0x121 (bWasHostLeaving); skipping EOS lobby recycle to protect ListenServer")
            ManualReopenRequested = false
            LastReopenAttemptTime = now + 15.0
            return false
        end

        local ok, err = pcall(function()
            sub:SC2_LeaveLobby()
            sub.SC2_bWasClientLeaving = 0
            sub.SC2_bWasHostLeaving = 0
        end)
        if not ok then
            Ctx.Log("MultiExpand: SC2_LeaveLobby recycle failed: %s", tostring(err))
            ManualReopenRequested = false
            return false
        end
        local verifyFlag = -1
        pcall(function() verifyFlag = tonumber(sub.SC2_bWasHostLeaving) or -1 end)
        LobbyReopenState = "destroying"
        LobbyStateTime = now
        Ctx.Log("MultiExpand: Destroying finished EOS lobby via SC2_LeaveLobby (bWasHostLeaving=%d, ListenServer preserved)...", verifyFlag)
        return true
    else
        M.ApplyMaxLobbyPlayers(M.GetConfiguredMaxLobbyPlayers())
        LobbyReopenState = "creating"
        LobbyStateTime = now
        return true
    end
end

local function TickHostLobbyReopen(gi, now)
    local curLvl = 0
    pcall(function() curLvl = tonumber(gi.CurrentLevel) or 0 end)

    -- Never touch Title Screen or open Lobby UI!
    if curLvl == Ctx.LEVEL_TITLE or IsLobbyWidgetOpen() then
        if HostMatchConfirmed or LobbyReopenState ~= "idle" then
            ResetLobbyReopenState(true)
        end
        return
    end

    local sub = GetSessionSub()
    if not Ctx.SafeIsValid(sub) then return end

    local st = GetNativeLobbyStatus(sub)
    local subIsHost = st.isHost
    local subInLobby = st.inSession

    -- Confirm we are hosting an active multiplayer ListenServer match
    if subIsHost and Ctx.IsMultiplayer(gi) then
        ClearHadGuestJoinFlag(sub)
        if not HostMatchConfirmed then
            HostMatchConfirmed = true
            CaptureFallbackLobbyArgs(sub)
            if LastStartRoomGameTime == 0 then
                LastStartRoomGameTime = now
            end
            Ctx.Log("MultiExpand: Host in-game match confirmed (lvl=%d, room=%s)",
                curLvl, SavedHostLobbyArgs and SavedHostLobbyArgs.roomName or "?")
        end
    end

    if not HostMatchConfirmed then return end

    local inActiveStage = (curLvl ~= Ctx.LEVEL_TITLE) and (curLvl ~= Ctx.LEVEL_BASE1) and (curLvl ~= Ctx.LEVEL_BASE2)
    local blockInStage = M.IsBlockInStageJoinEnabled()
    if blockInStage and inActiveStage then
        local alreadyWaitingStage = subInLobby and subIsHost and st.bWaiting and ((not st.native) or (st.sessionState >= 2 and st.sessionState < 7))
        if alreadyWaitingStage or LobbyReopenState ~= "idle" then
            if M.HasNativeHelper() and type(SC2Native_SetLobbyStarted) == "function" then
                local stTitle = BuildDynamicRoomTitle(sub)
                pcall(SC2Native_SetLobbyStarted, sub:GetAddress(), 1, stTitle)
                LastPublishedRoomTitle = stTitle
                LastRoomTitleUpdateTime = now
            end
            LobbyReopenState = "idle"
            MemberDetectedTime = nil
            ManualReopenRequested = false
            if not VerCompat.inStageJoinBlocked then
                VerCompat.inStageJoinBlocked = true
                if Ctx and Ctx.LogAlways then
                    Ctx.LogAlways("MultiExpand: In-stage join block ON (lvl=%d) -> hid EOS lobby (SC2_STARTED=1)", curLvl)
                end
            end
        else
            VerCompat.inStageJoinBlocked = true
            ManualReopenRequested = false
        end
        return
    elseif VerCompat.inStageJoinBlocked then
        VerCompat.inStageJoinBlocked = false
        LastReopenAttemptTime = 0
        if Ctx and Ctx.LogAlways then
            Ctx.LogAlways("MultiExpand: In-stage join block released (lvl=%d, cfg=%d) -> Base/allowed lobby reopen ready",
                curLvl, tonumber(Ctx.Config and Ctx.Config.blockInStageJoin) or 1)
        end
    end

    if LobbyReopenState == "idle" then
        local maxPIdle = M.GetConfiguredMaxLobbyPlayers()
        local _, liveRemIdle = GetAllControllers(true)
        local liveSrvIdle = 1 + #liveRemIdle
        local waitIdle, eosMemIdle = 0, 0
        if subInLobby then
            waitIdle, eosMemIdle = CountNewWaitingGuests(sub)
        end
        local roomFullIdle = (liveSrvIdle >= maxPIdle) or (subInLobby and eosMemIdle >= maxPIdle)

        -- If EOS lobby is ALREADY open & visible in room list (SC2_IsWaitingInRoom == true), monitor or hide if locked/full!
        local alreadyWaiting = subInLobby and subIsHost and st.bWaiting and ((not st.native) or (st.sessionState >= 2 and st.sessionState < 7))
        if alreadyWaiting then
            if LateJoinLocked then
                if M.HasNativeHelper() and type(SC2Native_SetLobbyStarted) == "function" then
                    pcall(SC2Native_SetLobbyStarted, sub:GetAddress(), 1)
                end
                return
            end
            if (liveSrvIdle >= maxPIdle) or (eosMemIdle >= maxPIdle and waitIdle == 0) then
                if M.HasNativeHelper() and type(SC2Native_SetLobbyStarted) == "function" then
                    local fullTitle = BuildDynamicRoomTitle(sub)
                    pcall(SC2Native_SetLobbyStarted, sub:GetAddress(), 1, fullTitle)
                    LastPublishedRoomTitle = fullTitle
                    LastRoomTitleUpdateTime = now
                end
                if not VerCompat.lobbyFullClosed then
                    VerCompat.lobbyFullClosed = true
                    Ctx.Notify(Ctx.T("방 인원 만석 (%d/%d명) — 난입 자동 차단 및 목록 숨김", math.max(liveSrvIdle, eosMemIdle), maxPIdle), 0)
                    if Ctx and Ctx.LogAlways then
                        Ctx.LogAlways("MultiExpand: Already-open lobby full (srv=%d, eos=%d, max=%d) -> auto-hid (SC2_STARTED=1)",
                            liveSrvIdle, eosMemIdle, maxPIdle)
                    end
                end
                return
            end
            VerCompat.lobbyFullClosed = false
            MarkCurrentMembersAsPulsed(sub)
            LobbyReopenState = "open"
            LobbyStateTime = now
            MemberDetectedTime = nil
            ManualReopenRequested = false
            SyncLobbyRoomTitle(sub, now, false)
            return
        end

        if LateJoinLocked then return end
        local wantAuto = (Ctx.Config.multiExpandMode == 1) and (Ctx.Config.lateJoinLobbyMode == 1)

        if roomFullIdle then
            if not VerCompat.lobbyFullClosed then
                VerCompat.lobbyFullClosed = true
                Ctx.Notify(Ctx.T("방 인원 만석 (%d/%d명) — 난입 자동 차단 및 목록 숨김", math.max(liveSrvIdle, eosMemIdle), maxPIdle), 0)
                if Ctx and Ctx.LogAlways then
                    Ctx.LogAlways("MultiExpand: Room full in idle (srv=%d, eos=%d, max=%d) -> keeping lobby hidden (SC2_STARTED=1)",
                        liveSrvIdle, eosMemIdle, maxPIdle)
                end
            end
            ManualReopenRequested = false
            return
        elseif VerCompat.lobbyFullClosed then
            VerCompat.lobbyFullClosed = false
            LastReopenAttemptTime = 0
            if wantAuto then
                Ctx.Notify(Ctx.T("방 빈자리 발생 (%d/%d명) — 난입 로비 자동 재개방", math.max(liveSrvIdle, eosMemIdle), maxPIdle), 0)
                if Ctx and Ctx.LogAlways then
                    Ctx.LogAlways("MultiExpand: Slot freed (srv=%d, eos=%d, max=%d) -> auto-reopening lobby!",
                        liveSrvIdle, eosMemIdle, maxPIdle)
                end
            end
        end

        if not wantAuto and not ManualReopenRequested then return end

        local waitAfterStart = ManualReopenRequested and 1.2 or (M.HasNativeHelper() and 5.5 or 8.5)
        if (now - LastStartRoomGameTime) < waitAfterStart then return end
        if (not ManualReopenRequested) and ((now - LastReopenAttemptTime) < 6.0) then return end

        BeginLobbyReopenNow(gi, sub, now)

    elseif LobbyReopenState == "hiding_before_destroy" then
        if not subInLobby then
            PulsedMemberNames = {}
            PulsedMemberIds = {}
            LastPulsedMemberCount = 1
            LobbyReopenState = "creating"
            LobbyStateTime = now
        elseif (now - LobbyStateTime) >= 0.65 then
            if type(SC2Native_DestroyLobbySilent) == "function" then
                local okD, resD = pcall(SC2Native_DestroyLobbySilent, sub:GetAddress())
                if okD and resD == true then
                    PulsedMemberNames = {}
                    PulsedMemberIds = {}
                    LastPulsedMemberCount = 1
                    LobbyReopenState = "destroying"
                    LobbyStateTime = now
                    Ctx.Log("MultiExpand: Silent EOS destroy dispatched after SC2_STARTED=1 hide")
                else
                    LobbyReopenState = "idle"
                    ManualReopenRequested = false
                end
            else
                LobbyReopenState = "idle"
                ManualReopenRequested = false
            end
        end

    elseif LobbyReopenState == "destroying" then
        -- Keep bWasHostLeaving zeroed until OnDestroySessionComplete finishes so ListenServer is never closed
        pcall(function()
            if type(sub.SC2_bWasHostLeaving) == "number" and sub.SC2_bWasHostLeaving ~= 0 then
                sub.SC2_bWasHostLeaving = 0
                sub.SC2_bWasClientLeaving = 0
                sub.SC2_bLeaveMatch = 0
            end
        end)
        if (not subInLobby) and (now - LobbyStateTime >= 0.4) then
            ActiveDestroyProxy = nil
            LobbyReopenState = "creating"
            LobbyStateTime = now
        elseif (now - LobbyStateTime) >= 6.5 then
            Ctx.Log("MultiExpand: EOS lobby destroy timed out (still in lobby), backing off")
            ActiveDestroyProxy = nil
            LobbyReopenState = "idle"
            ManualReopenRequested = false
            LastReopenAttemptTime = now + 6.0
        end

    elseif LobbyReopenState == "creating" then
        -- Safety guard: never attempt SC2_HostLobby if still inside an existing EOS lobby!
        if subInLobby then
            Ctx.Log("MultiExpand: Skipping SC2_HostLobby because subInLobby is still true")
            LobbyReopenState = "idle"
            ManualReopenRequested = false
            return
        end
        M.ApplyMaxLobbyPlayers(M.GetConfiguredMaxLobbyPlayers())
        M.ApplyDisableHostMigration(true)
        M.ApplyPreventHostAutoLeave(true)
        local args = CaptureFallbackLobbyArgs(sub)
        local createTitle = BuildDynamicRoomTitle(sub)
        local ok, err = pcall(function()
            InternalReopenCall = true
            sub:SC2_HostLobby(
                createTitle,
                args.bUsePassword == true,
                args.password or "",
                args.bAllowCheatCalta == true,
                tonumber(args.storyMode) or 0,
                args.bVoiceChat == true
            )
            InternalReopenCall = false
        end)
        InternalReopenCall = false
        if ok then
            LobbyRecycledCount = LobbyRecycledCount + 1
            LastHostCreateTime = now
            LobbyReopenState = "waiting_create"
            LobbyStateTime = now
            LastPublishedRoomTitle = createTitle
            LastRoomTitleUpdateTime = now
            Ctx.Log("MultiExpand: Re-creating open EOS lobby '%s' (pw=%s)...",
                tostring(createTitle), tostring(args.bUsePassword))
        else
            Ctx.Log("MultiExpand: SC2_HostLobby failed: %s", tostring(err))
            LobbyReopenState = "idle"
            ManualReopenRequested = false
        end

    elseif LobbyReopenState == "waiting_create" then
        local readyNow = subInLobby and subIsHost and st.bWaiting and ((not st.native) or (st.sessionState >= 2 and st.sessionState < 7))
        if readyNow then
            MarkCurrentMembersAsPulsed(sub)
            LobbyReopenState = "open"
            LobbyStateTime = now
            MemberDetectedTime = nil
            ManualReopenRequested = false
            Ctx.Notify(Ctx.T("난입 로비 개방 완료! 방 목록에 노출 중 (%s / F3)",
                SavedHostLobbyArgs and SavedHostLobbyArgs.roomName or Ctx.T("방")), 0)
            Ctx.Log("MultiExpand: Reopened EOS lobby is LIVE and visible in vanilla room list!")
        elseif (now - LobbyStateTime) >= 8.0 then
            Ctx.Log("MultiExpand: Timed out waiting for reopened EOS lobby creation")
            Ctx.Notify(Ctx.T("난입 로비 개방 지연 (F3으로 재시도 가능)"), 0)
            LobbyReopenState = "idle"
            ManualReopenRequested = false
            LastReopenAttemptTime = now + 5.0
        end

    elseif LobbyReopenState == "open" then
        if not subInLobby then
            Ctx.Log("MultiExpand: Open lobby closed unexpectedly, returning to idle")
            LobbyReopenState = "idle"
            MemberDetectedTime = nil
            LastPublishedRoomTitle = nil
            return
        end
        if LateJoinLocked then
            if M.HasNativeHelper() and type(SC2Native_SetLobbyStarted) == "function" then
                pcall(SC2Native_SetLobbyStarted, sub:GetAddress(), 1)
            end
            LobbyReopenState = "idle"
            MemberDetectedTime = nil
            return
        end
        -- Check waiting Guests FIRST before SyncLobbyRoomTitle so a title-only EOS UpdateLobby NEVER races against SC2_STARTED=1!
        local waitingCnt, totalMemCnt = CountNewWaitingGuests(sub)
        local _, liveRemotesOpen = GetAllControllers(true)
        local liveServerCnt = 1 + #liveRemotesOpen
        local maxPOpen = M.GetConfiguredMaxLobbyPlayers()
        local autoAccept = (Ctx.Config.lateJoinLobbyMode == 1)
        if totalMemCnt <= liveServerCnt then
            VerCompat.repulseCount = 0
        end

        -- Auto-hide & block late-join immediately when room hits full capacity (and no waiting guest needs pulling)!
        if waitingCnt == 0 and (liveServerCnt >= maxPOpen or totalMemCnt >= maxPOpen) then
            local fullTitle = BuildDynamicRoomTitle(sub)
            if M.HasNativeHelper() and type(SC2Native_SetLobbyStarted) == "function" then
                pcall(SC2Native_SetLobbyStarted, sub:GetAddress(), 1, fullTitle)
                LastPublishedRoomTitle = fullTitle
                LastRoomTitleUpdateTime = now
            end
            LobbyReopenState = "idle"
            MemberDetectedTime = nil
            VerCompat.lobbyFullClosed = true
            Ctx.Notify(Ctx.T("방 인원 만석 (%d/%d명) — 난입 자동 차단 및 목록 숨김", math.max(liveServerCnt, totalMemCnt), maxPOpen), 0)
            if Ctx and Ctx.LogAlways then
                Ctx.LogAlways("MultiExpand: Open lobby hit full capacity (srv=%d, eos=%d, max=%d) -> auto-hid (SC2_STARTED=1)",
                    liveServerCnt, totalMemCnt, maxPOpen)
            end
            return
        end

        -- Stuck-Waiting-Guest Auto-Rescue: if an EOS member missed the initial SC2_STARTED=1 transition (or EOS dropped an overlapping update)
        -- and STILL hasn't connected to the ListenServer after 12s, re-pulse SC2_STARTED=1 automatically (up to 3 retries)!
        local forceRepulse = false
        if waitingCnt == 0 and autoAccept and LobbyRecycledCount == 0
            and totalMemCnt > liveServerCnt
            and (VerCompat.repulseCount or 0) < 3
            and (now - math.max(VerCompat.lastPulseTime or 0, LobbyStateTime)) >= 12.0 then
            forceRepulse = true
            waitingCnt = totalMemCnt - liveServerCnt
            VerCompat.repulseCount = (VerCompat.repulseCount or 0) + 1
            if Ctx and Ctx.LogAlways then
                Ctx.LogAlways("MultiExpand: Stuck waiting guest rescue #%d (eosMem=%d > server=%d) -> re-pulsing SC2_STARTED=1!",
                    VerCompat.repulseCount, totalMemCnt, liveServerCnt)
            end
        end

        if waitingCnt == 0 and (not MemberDetectedTime) then
            -- Dynamically update Host's EOS SC2_ROOMNAME ONLY when no waiting guest pulse is pending!
            SyncLobbyRoomTitle(sub, now, false)
        end

        if waitingCnt >= 1 then
            if (not forceRepulse) and (not MemberDetectedTime) then
                MemberDetectedTime = now
                if autoAccept then
                    Ctx.Notify(Ctx.T("신규 난입 대기자 %d명 입장! 2.5초 후 자동 합류 (F3: 즉시 합류)", waitingCnt), 0)
                else
                    Ctx.Notify(Ctx.T("신규 난입 대기자 %d명 입장! F3을 눌러 서버로 합류시키세요.", waitingCnt), 0)
                end
                if Ctx and Ctx.LogAlways then
                    Ctx.LogAlways("MultiExpand: Detected %d waiting late-joiner(s) in open lobby (eosMem=%d, server=%d, auto=%s)",
                        waitingCnt, totalMemCnt, liveServerCnt, tostring(autoAccept))
                else
                    Ctx.Log("MultiExpand: Detected %d new waiting late-joiner(s) in open lobby (total=%d, auto=%s)!",
                        waitingCnt, totalMemCnt, tostring(autoAccept))
                end
            elseif forceRepulse or (autoAccept and (now - MemberDetectedTime) >= 2.0) then
                -- Keep GameSession.MaxPlayers synced right before pulling Guests into ListenServer!
                M.ApplyMaxLobbyPlayers(M.GetConfiguredMaxLobbyPlayers(), false)
                -- Prefer native SC2Native_SetLobbyStarted(1): sends exact EOS SC2_STARTED=1 (and sets bRoomGameStarted=+0x289=1 in v112!)
                -- WITHOUT triggering any lingering Host SC2LobbyWidget:OnRoomGameStarted callback!
                local pulsed = false
                local pulseErr = nil
                if M.HasNativeHelper() and type(SC2Native_SetLobbyStarted) == "function" then
                    local pulseTitle = BuildDynamicRoomTitle(sub)
                    local okN, resN = pcall(SC2Native_SetLobbyStarted, sub:GetAddress(), 1, pulseTitle)
                    if okN and resN == true then
                        pulsed = true
                        LastPublishedRoomTitle = pulseTitle
                        LastRoomTitleUpdateTime = now
                    else
                        pulseErr = tostring(resN)
                    end
                end
                if not pulsed then
                    local ok, err = pcall(function()
                        InternalStartCall = true
                        sub:SC2_StartRoomGame()
                        InternalStartCall = false
                    end)
                    InternalStartCall = false
                    pulsed = ok
                    if not ok then pulseErr = tostring(err) end
                end
                if pulsed then
                    MarkCurrentMembersAsPulsed(sub)
                    LastStartRoomGameTime = now
                    VerCompat.lastPulseTime = now
                    LobbyReopenState = "idle"
                    MemberDetectedTime = nil
                    local projectedCnt = math.max(totalMemCnt, liveServerCnt + waitingCnt)
                    if projectedCnt >= maxPOpen then
                        VerCompat.lobbyFullClosed = true
                        Ctx.Notify(Ctx.T("난입 대기자 %d명 서버 합류 전송! (방 만석 %d/%d명 — 목록 자동 숨김)", waitingCnt, projectedCnt, maxPOpen), 0)
                    else
                        Ctx.Notify(Ctx.T("난입 대기자 %d명 서버 합류 전송! (약 5.5초 후 자동 재개방)", waitingCnt), 0)
                    end
                    if Ctx and Ctx.LogAlways then
                        Ctx.LogAlways("MultiExpand: Sent SC2_STARTED=1 pulse for %d late-joiner(s) (eosMem=%d, server=%d, max=%d, rescue=%s)",
                            waitingCnt, totalMemCnt, liveServerCnt, maxPOpen, tostring(forceRepulse))
                    else
                        Ctx.Log("MultiExpand: Sent SC2_STARTED=1 pulse for %d new late-joiner(s)!", waitingCnt)
                    end
                else
                    Ctx.Log("MultiExpand: ERROR pulsing SC2_STARTED=1: %s", tostring(pulseErr))
                    MemberDetectedTime = now + 2.0
                end
            end
        else
            MemberDetectedTime = nil
        end
    end
end

local LastSoloStartTime = 0

local function StartMultiplayerLobbySolo(lw)
    local now = os.clock()
    if now - LastSoloStartTime < 1.5 then return false end
    local gi = Ctx.GetGameInstance()
    local sub = GetSessionSub()
    if not Ctx.SafeIsValid(gi) or not Ctx.SafeIsValid(sub) then return false end

    local curLvl = tonumber(gi.CurrentLevel) or 0
    local st = GetNativeLobbyStatus(sub)
    local isHost = st.isHost
    local isWaiting = st.bWaiting
    local memberCnt = st.memberCount
    if not st.native then
        pcall(function()
            isHost = sub:SC2_IsRoomHost() == true
            isWaiting = sub:SC2_IsWaitingInRoom() == true
            memberCnt = CountTArray(sub:SC2_GetRoomMemberNames())
        end)
    end

    Ctx.Log("MultiExpand: StartMultiplayerLobbySolo check (lvl=%d, host=%s, waiting=%s, members=%d, state=%d, lwValid=%s)",
        curLvl, tostring(isHost), tostring(isWaiting), memberCnt, st.sessionState, tostring(Ctx.SafeIsValid(lw)))

    if (not isHost) or (not isWaiting) or (memberCnt >= 2) then return false end

    M.ApplyPreventHostAutoLeave(true)
    ClearHadGuestJoinFlag(sub)
    LastSoloStartTime = now
    LastStartRoomGameTime = now
    CaptureFallbackLobbyArgs(sub)

    local ok, err = pcall(function()
        local targetLw = Ctx.SafeIsValid(lw) and lw or FindFirstOf("SC2LobbyWidget")
        local ui = gi.UIManager
        if not Ctx.SafeIsValid(ui) then ui = FindFirstOf("BP_UIMAnager_C") end

        -- Close Widget_OnlineMatching & restore player control WITHOUT calling SC2_StartRoomGame!
        -- World->Listen() is ALREADY active from OnCreateSessionComplete, and keeping SC2_STARTED=0 keeps the 1/4 room
        -- LIVE and VISIBLE in the vanilla Public/Password Room List until guests join!
        if curLvl == Ctx.LEVEL_TITLE then
            if Ctx.SafeIsValid(targetLw) then
                pcall(function() targetLw:RemoveFromParent() end)
            end
            if Ctx.SafeIsValid(ui) and Ctx.SafeIsValid(ui.TitleMenu) then
                pcall(function() ui.TitleMenu:RemoveFromParent() end)
            end
            local targetBase = Ctx.LEVEL_BASE2
            pcall(function()
                local b = tonumber(gi.CurrentBase)
                if b == Ctx.LEVEL_BASE1 or b == Ctx.LEVEL_BASE2 then targetBase = b end
            end)
            gi:LoadLevelStream(targetBase, 1, 0, false, gi.CurrentCustomgameSeting, false, true, false)
        else
            if Ctx.SafeIsValid(ui) then
                local remList = Ctx.SafeIsValid(targetLw) and { targetLw } or {}
                pcall(function() ui:ControlToPlayer(4, false, remList, false) end)
                pcall(function() ui["Lock/UnlockInput"](ui, false) end)
                pcall(function() ui:SetInputModeToGame() end)
            end
            if Ctx.SafeIsValid(targetLw) then
                pcall(function() targetLw:RemoveFromParent() end)
            end
            local localPC = select(1, GetAllControllers())
            if Ctx.SafeIsValid(localPC) then
                pcall(function()
                    localPC:ResetIgnoreInputFlags()
                    localPC:SetIgnoreMoveInput(false)
                    localPC:SetIgnoreLookInput(false)
                end)
                local pawn = GetPCPawn(localPC)
                if Ctx.SafeIsValid(pawn) then
                    pcall(function() pawn:EnableInput(localPC) end)
                end
            end
        end
    end)

    if ok then
        -- CRITICAL (Native v112): Mark SC2SessionSubsystem::bRoomGameStarted (+0x289) = 1 so C++ SC2_IsMultiplayer()
        -- returns TRUE immediately for SC2MapSeedSubsystem, SC2RunStateSubsystem, SC2_BroadcastLoadLevelStream & PostLogin!
        local startedFlagOk = false
        if M.HasNativeHelper() and type(SC2Native_SetRoomGameStarted) == "function" then
            local okS, resS = pcall(SC2Native_SetRoomGameStarted, sub:GetAddress(), true)
            startedFlagOk = (okS and resS == true)
        end
        M.ApplyMaxLobbyPlayers(M.GetConfiguredMaxLobbyPlayers(), false)
        MarkCurrentMembersAsPulsed(sub)
        HostMatchConfirmed = true
        LobbyReopenState = "open"
        LobbyStateTime = now
        MemberDetectedTime = nil
        local rName = SavedHostLobbyArgs and SavedHostLobbyArgs.roomName or Ctx.T("방")
        Ctx.Notify(Ctx.T("혼자서 멀티 시작! '%s' 방이 목록에 개방 유지 중 (난입 자동 합류 / F3)", rName), 0)
        if Ctx and Ctx.LogAlways then
            Ctx.LogAlways("MultiExpand: Solo Multiplayer started with OPEN EOS lobby '%s' (SC2_STARTED=0, bRoomGameStarted=%s, lvl=%d)",
                rName, tostring(startedFlagOk), curLvl)
        else
            Ctx.Log("MultiExpand: Solo Multiplayer started with OPEN EOS lobby '%s' (SC2_STARTED=0, visible in room list, lvl=%d)", rName, curLvl)
        end
        return true
    else
        Ctx.Log("MultiExpand: ERROR StartMultiplayerLobbySolo: %s", tostring(err))
        return false
    end
end

function M.HostManualReopenOrPulseLobby()
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) then return end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == Ctx.LEVEL_TITLE or IsLobbyWidgetOpen() then
        -- If Host is waiting solo in the Lobby, F3 starts Multiplayer solo with the room open!
        if StartMultiplayerLobbySolo(nil) then return end
        Ctx.Notify(Ctx.T("로비 대기 중 호스트(1인)이거나 거점/스테이지 안에서 F3을 사용할 수 있습니다."), 0)
        return
    end
    local sub = GetSessionSub()
    if not Ctx.SafeIsValid(sub) then return end
    local isH = HostMatchConfirmed or (pcall(function() return sub:SC2_IsRoomHost() end) and sub:SC2_IsRoomHost() == true)
    if not isH or not Ctx.IsMultiplayer(gi) then
        Ctx.Notify(Ctx.T("멀티플레이 호스트만 난입 로비 제어(F3)를 사용할 수 있습니다."), 0)
        return
    end
    HostMatchConfirmed = true

    if LateJoinLocked then
        Ctx.Notify(Ctx.T("난입이 일시잠금 상태입니다. F1 관리자 [방관리]에서 잠금을 해제한 뒤 F3을 누르세요."), 0)
        return
    end
    if M.IsBlockInStageJoinEnabled() and (curLvl ~= Ctx.LEVEL_BASE1) and (curLvl ~= Ctx.LEVEL_BASE2) then
        Ctx.Notify(Ctx.T("게임 중 난입 불가가 ON 상태입니다. F1 관리자 [방관리]에서 OFF로 변경한 뒤 F3을 누르세요."), 0)
        return
    end

    -- Check live waiting state first
    local isWaitingNow = false
    pcall(function() isWaitingNow = (sub:SC2_IsInLobby() == true) and (sub:SC2_IsWaitingInRoom() == true) end)
    if isWaitingNow then
        LobbyReopenState = "open"
    end

    if LobbyReopenState == "open" then
        local waitingCnt, totalMemCnt = CountNewWaitingGuests(sub)
        local _, liveRemF3 = GetAllControllers(true)
        local unconnectedCnt = math.max(0, totalMemCnt - (1 + #liveRemF3))
        local pullCnt = math.max(waitingCnt, unconnectedCnt)
        if pullCnt >= 1 then
            M.ApplyMaxLobbyPlayers(M.GetConfiguredMaxLobbyPlayers(), false)
            local pulsed = false
            if M.HasNativeHelper() and type(SC2Native_SetLobbyStarted) == "function" then
                local pulseTitle = BuildDynamicRoomTitle(sub)
                local okN, resN = pcall(SC2Native_SetLobbyStarted, sub:GetAddress(), 1, pulseTitle)
                pulsed = okN and resN == true
                if pulsed then
                    LastPublishedRoomTitle = pulseTitle
                    LastRoomTitleUpdateTime = os.clock()
                end
            end
            if not pulsed then
                pcall(function()
                    InternalStartCall = true
                    sub:SC2_StartRoomGame()
                    InternalStartCall = false
                end)
                InternalStartCall = false
            end
            MarkCurrentMembersAsPulsed(sub)
            LastStartRoomGameTime = os.clock()
            VerCompat.lastPulseTime = LastStartRoomGameTime
            LobbyReopenState = "idle"
            MemberDetectedTime = nil
            Ctx.Notify(Ctx.T("신규 대기자 %d명 즉시 합류 전송!", pullCnt), 0)
        else
            local rName = SavedHostLobbyArgs and SavedHostLobbyArgs.roomName or Ctx.T("방")
            local maxP = M.GetConfiguredMaxLobbyPlayers()
            local curDisp = math.max(1, totalMemCnt, 1 + #liveRemF3)
            if curDisp >= maxP then
                if M.HasNativeHelper() and type(SC2Native_SetLobbyStarted) == "function" then
                    pcall(SC2Native_SetLobbyStarted, sub:GetAddress(), 1, BuildDynamicRoomTitle(sub))
                end
                LobbyReopenState = "idle"
                VerCompat.lobbyFullClosed = true
                Ctx.Notify(Ctx.T("방 인원이 가득 찼습니다 (%d/%d명) — 난입 자동 차단 중 (인원 증가 시 재개방)", curDisp, maxP), 0)
            else
                Ctx.Notify(Ctx.T("'%s' 방이 이미 목록에 개방 노출 중 (%d/%d명 — 신규 대기자 대기 중)",
                    rName, curDisp, maxP), 0)
            end
        end
    elseif LobbyReopenState == "idle" then
        local maxPIdleF3 = M.GetConfiguredMaxLobbyPlayers()
        local _, liveRemIdleF3 = GetAllControllers(true)
        local _, eosMemIdleF3 = CountNewWaitingGuests(sub)
        local curDispF3 = math.max(1 + #liveRemIdleF3, eosMemIdleF3)
        if curDispF3 >= maxPIdleF3 then
            VerCompat.lobbyFullClosed = true
            Ctx.Notify(Ctx.T("방 인원이 가득 찼습니다 (%d/%d명) — 난입 자동 차단 중 (인원 증가 시 재개방)", curDispF3, maxPIdleF3), 0)
            return
        end
        ManualReopenRequested = true
        if M.HasNativeHelper() then
            BeginLobbyReopenNow(gi, sub, os.clock())
        else
            local inLobbyNow = false
            pcall(function() inLobbyNow = sub:SC2_IsInLobby() == true end)
            local _, remotes = GetAllControllers()
            if inLobbyNow and #remotes > 0 then
                BeginLobbyReopenNow(gi, sub, os.clock())
            else
                Ctx.Notify(Ctx.T("난입 로비 재개방 시작... (약 1~2초 후 방 목록에 다시 표시됨)"), 0)
                TickHostLobbyReopen(gi, os.clock())
            end
        end
    else
        Ctx.Notify(Ctx.T("난입 로비 재개방 처리 중입니다... (") .. tostring(LobbyReopenState) .. ")", 0)
    end
end

-- =============================================================================
-- 5. Public Lifecycle Callbacks & Monitor Tick
-- =============================================================================
function M.OnHostLoadLevelStream(gi, lvl, diff, gm, reviveToBase, isMarason, loadBlack, deadRestart)
    if not Ctx.SafeIsValid(gi) then return end
    -- Always purge cached UObject pointers before sublevel streaming unloads actors (prevents dangling ClassPrivate AV!)
    HidePointCache.time = -100
    HidePointCache.list = {}
    HidePointCache.syncRef = nil
    CtrlCache.time = -100
    CtrlCache.localPC = nil
    CtrlCache.remotes = {}
    if not Ctx.IsMultiplayer(gi) and not Ctx.IsRoomHost() then
        ActiveStageSync = nil
        LateJoinTracked = {}
        LJ.spectatorAddrs = {}
        LJ.ResetMagState()
        return
    end
    if not Ctx.IsRoomHost() then return end

    if lvl ~= Ctx.LEVEL_TITLE then
        M.ApplyMaxLobbyPlayers(M.GetConfiguredMaxLobbyPlayers(), false)
    end

    if lvl == Ctx.LEVEL_BASE1 or lvl == Ctx.LEVEL_BASE2 or lvl == Ctx.LEVEL_TITLE then
        local wasInStage = (ActiveStageSync ~= nil)
        ActiveStageSync = nil
        PendingBaseWaitCustomGame = nil
        LJ.marathonRevive = nil
        HostLoadingGateReleased = false
        LastLoadingGateKeyByAddr = {}
        ReadyForCurrentStage = {}
        ActiveStoryWaits = {}
        LateJoinTracked = {}
        LJ.spectatorAddrs = {}
        LJ.ResetMagState()
        KnownBaseSpawns = {}
        LastVoidRescueByAddr = {}
        RestartAttemptsByAddr = {}
        -- CRITICAL: While transitioning Stage -> Base, old Stage's BP_Goal trigger volume stays loaded for ~1.5-2.0s AFTER SC2_RunReset!
        -- Hold off Case A Base player-spacing/anti-void until old Stage unloads so guests NEVER get teleported back into BP_Goal!
        if lvl == Ctx.LEVEL_BASE1 or lvl == Ctx.LEVEL_BASE2 then
            VerCompat.inStageJoinBlocked = false
            LastReopenAttemptTime = 0
            BaseTransitionUntil = os.clock() + (wasInStage and 4.5 or 2.5)
            CleanupStrayCountdownAndGoalState(true, true)
            ResetAfterAreaAndStageState(gi, false)
            DelayOnGameThread(2000, function()
                local giNow = Ctx.GetGameInstance()
                if Ctx.SafeIsValid(giNow) and not ActiveStageSync then
                    local cLvl = tonumber(giNow.CurrentLevel) or 0
                    if cLvl == Ctx.LEVEL_BASE1 or cLvl == Ctx.LEVEL_BASE2 then
                        CleanupStrayCountdownAndGoalState(true, true)
                        ResetAfterAreaAndStageState(giNow, false)
                        OptimizeMultiplayerNetBandwidth(true)
                    end
                end
            end)
        else
            BaseTransitionUntil = 0
            CleanupStrayCountdownAndGoalState(false, false)
            local sub = GetSessionSub()
            if Ctx.SafeIsValid(sub) then
                local inL, isH = false, false
                pcall(function()
                    inL = sub:SC2_IsInLobby() == true
                    isH = sub:SC2_IsRoomHost() == true
                end)
                if inL and isH then
                    pcall(function() sub:SC2_LeaveLobby() end)
                    LastTitleLeaveAttempt = os.clock()
                    Ctx.Log("MultiExpand: Returned to Title while Host still in EOS lobby -> called SC2_LeaveLobby() to prevent ghost room!")
                end
            end
            ResetLobbyReopenState(true)
            LateJoinLocked = false
            SessionBlacklist = { byUid = {}, byName = {} }
            KickedCooldownByAddr = {}
        end
        Ctx.Log("MultiExpand: Returned to Base/Title (lvl=%d, wasInStage=%s, baseGrace=%.1fs) -> cleared ActiveStageSync & countdown",
            lvl, tostring(wasInStage), math.max(0, BaseTransitionUntil - os.clock()))
        return
    end

    BaseTransitionUntil = 0
    LJ.ResetMagState()
    -- Clear any stale AfterArea/Goal/Countdown flags BEFORE launching a stage (vanilla LoadLevelStream never clears IsInAfterArea for stages!)
    ResetAfterAreaAndStageState(gi, true)
    CleanupStrayCountdownAndGoalState(false, true)
    OptimizeMultiplayerNetBandwidth(true)
    DelayOnGameThread(1500, function()
        local giNow = Ctx.GetGameInstance()
        if Ctx.SafeIsValid(giNow) and ActiveStageSync then
            ResetAfterAreaAndStageState(giNow, true)
            OptimizeMultiplayerNetBandwidth(false)
        end
    end)

    local now = os.clock()
    -- Snapshot any eliminated/Snail players BEFORE sublevel transitions on a Marathon next floor
    -- (Vanilla Marathon GameMode==3 floors 2+, or Custom Marathon with carryover IsMarasonContinu==true)
    local prevElimTargets = nil
    local isMarathonNext = (not reviveToBase) and (not deadRestart) and (lvl >= 4)
        and (((gm == 3) and (lvl >= 5)) or ((gm == Ctx.GAMEMODE_CUSTOM) and (isMarason == true)))
    if isMarathonNext and Ctx.IsMultiplayer(gi) then
        prevElimTargets = {}
        local locPC, remPCs = GetAllControllers()
        local allCheck = {}
        if Ctx.SafeIsValid(locPC) then allCheck[#allCheck + 1] = locPC end
        for _, rpc in ipairs(remPCs) do allCheck[#allCheck + 1] = rpc end
        for _, cpc in ipairs(allCheck) do
            if IsActorAlive(cpc) then
                local cps, cpawn = nil, GetPCPawn(cpc)
                pcall(function() cps = cpc.PlayerState end)
                local elim = false
                if Ctx.SafeIsValid(cps) then
                    pcall(function()
                        if (tonumber(cps.Life) or 0) <= 0
                            or cps.IsDead_waitingRevive == true
                            or cps.IsDeadWaightTime == true
                            or (tonumber(cps.Health) or 0) <= 0.1 then
                            elim = true
                        end
                    end)
                end
                if (not elim) and IsActorAlive(cpawn) and LJ.IsPawnSnail(cpawn) then
                    elim = true
                end
                if elim then
                    prevElimTargets[cpc:GetAddress()] = true
                end
            end
        end
    end
    -- Exact binary Flags bit layout (SC2_BroadcastLoadLevelStream 0x4ce4859..0x4ce4888):
    -- bit0=ReviveToBase(0x01), bit1=IsMarasonContinu(0x02), bit2=LoadScrean_Black(0x04), bit3=Dead_RestartLevel(0x08), bit5=bDeadbodyCalta(0x20)
    local flags = (reviveToBase and 0x01 or 0)
                + (isMarason    and 0x02 or 0)
                + (loadBlack    and 0x04 or 0)
                + (deadRestart  and 0x08 or 0)
    local syncedAddrs = {}

    local _, curRemotesForBaseCheck = GetAllControllers()
    local giCurLvl = tonumber(gi.CurrentLevel) or 0
    -- Detect BaseWait ReadyCheck deferral BEFORE arming stage sync:
    -- SC2_BroadcastLoadLevelStream returned true so LoadLevelStream exited BEFORE updating CurrentLevel!
    -- Promote PendingCustomGame -> PendingBaseWaitCustomGame so when SC2BaseWait_Commit runs later with
    -- vanilla 0x4ccfd6b's zero-omitted text, we restore Host's full 6x6/modified CustomGameSetting!
    if #curRemotesForBaseCheck > 0 and giCurLvl ~= lvl and not (PendingBroadcastSync and (now - PendingBroadcastSync.time) < 3.0 and PendingBroadcastSync.loadLevel == lvl) then
        if gm == Ctx.GAMEMODE_CUSTOM and PendingCustomGame and PendingCustomGame.lvl == lvl and (now - PendingCustomGame.time) < 60.0 then
            PendingBaseWaitCustomGame = {
                snap = PendingCustomGame.snap,
                text = PendingCustomGame.text,
                lvl  = lvl,
                diff = diff,
                time = now,
            }
            Ctx.Log("MultiExpand: Saved PendingBaseWaitCustomGame across ReadyCheck (lvl=%d, diff=%d, area=%d, len=%d)",
                lvl, diff, tonumber(PendingCustomGame.snap.mapData and PendingCustomGame.snap.mapData.MapAreaSize) or -1, #PendingCustomGame.text)
        end
        Ctx.Log("MultiExpand: LoadLevelStream(lvl=%d) deferred by BaseWait Ready-Check (curLvl=%d, remotes=%d)",
            lvl, giCurLvl, #curRemotesForBaseCheck)
        return
    end

    -- Stage is actually loading on Host now!
    -- When SC2_LobbyNative v109+ CustomExportFix (2/2) is active, SC2_BroadcastLoadLevelStream already exported
    -- 100% zero-omission CustomgameText natively at both BaseWait & Broadcast callsites, so Host's
    -- CurrentCustomgameSeting is already exact. Only run the Lua snap-restore fallback if native patch is absent!
    local restoredFullText = nil
    if gm == Ctx.GAMEMODE_CUSTOM then
        if NativeCustomExportFixed then
            PendingBaseWaitCustomGame = nil
        else
            local srcSnap = nil
            if PendingBaseWaitCustomGame and PendingBaseWaitCustomGame.lvl == lvl and (now - PendingBaseWaitCustomGame.time) < 300.0 then
                srcSnap = PendingBaseWaitCustomGame
                PendingBaseWaitCustomGame = nil
                if ApplyCustomGameSnapToGI(gi, srcSnap.snap) then
                    restoredFullText = srcSnap.text
                    Ctx.Log("MultiExpand: Restored Host CurrentCustomgameSeting after BaseWait_Commit (lvl=%d, area=%d, mags=%d)!",
                        lvl, tonumber(srcSnap.snap.mapData and srcSnap.snap.mapData.MapAreaSize) or -1,
                        #(srcSnap.snap.mapData and srcSnap.snap.mapData.MagatamaSetting or {}))
                end
            elseif PendingCustomGame and PendingCustomGame.lvl == lvl and (now - PendingCustomGame.time) < 15.0 then
                restoredFullText = PendingCustomGame.text
            end
        end
    end

    if PendingBroadcastSync and (now - PendingBroadcastSync.time) < 3.0 and PendingBroadcastSync.loadLevel == lvl then
        for addr, v in pairs(PendingBroadcastSync.syncedAddrs) do
            syncedAddrs[addr] = v
        end
        local cgTxt = restoredFullText or PendingBroadcastSync.customgameText or ""
        if gm == Ctx.GAMEMODE_CUSTOM and cgTxt == "" then
            cgTxt = ExportHostCustomGameText(gi)
        end
        ActiveStageSync = {
            loadLevel = PendingBroadcastSync.loadLevel,
            difficulty = PendingBroadcastSync.difficulty,
            gameMode = PendingBroadcastSync.gameMode,
            flags = PendingBroadcastSync.flags,
            customgameText = cgTxt,
            mapSeed = PendingBroadcastSync.mapSeed or 0,
            syncedAddrs = syncedAddrs,
            stageStarted = false,
            startTime = now,
        }
        PendingBroadcastSync = nil
    else
        local remotes = curRemotesForBaseCheck
        for _, pc in ipairs(remotes) do
            syncedAddrs[pc:GetAddress()] = true
        end

        local lockedSeed = 0
        local bDeadbody = false
        local cgTxt = (gm == Ctx.GAMEMODE_CUSTOM) and (restoredFullText or ExportHostCustomGameText(gi)) or ""

        -- CRITICAL 0-Guest Deterministic RNG Lock:
        -- Vanilla SC2_BroadcastLoadLevelStream sets SC2NetSubsystem.bHasSeed=0 when 0 remote PCs exist at stage start,
        -- making Host run Solo RNG (Array_Shuffle / rand()) while later guests run Multi RNG (Array_ShuffleFromStream / LCG).
        -- Locking SC2NetSubsystem BEFORE SetupGenerateMap guarantees Host & all late-join guests build the EXACT same map!
        if #remotes == 0 and Ctx.IsMultiplayer(gi) then
            bDeadbody = ReadHostDeadbodyCaltaActive(gi)
            lockedSeed = ComputeDeterministicHostSeed(gi)
            local locked = SetHostMultiplayerMapSeed(gi, lockedSeed, bDeadbody)
            if bDeadbody then
                flags = flags | 0x20
            end
            Ctx.Log("MultiExpand: Solo-Start Multi RNG LOCKED (lvl=%d, diff=%d, gm=%d, flags=0x%X, seed=%d, dead=%s, cgLen=%d, ok=%s)",
                lvl, diff, gm, flags, lockedSeed, tostring(bDeadbody), #cgTxt, tostring(locked))
        else
            local hasNet, netSeed, netDead = GetHostMultiplayerMapSeedState(gi)
            if hasNet then
                lockedSeed = netSeed
                if netDead then flags = flags | 0x20 end
            end
        end

        ActiveStageSync = {
            loadLevel = lvl,
            difficulty = diff,
            gameMode = gm,
            flags = flags,
            customgameText = cgTxt,
            mapSeed = lockedSeed,
            syncedAddrs = syncedAddrs,
            stageStarted = false,
            startTime = now,
        }
    end
    HostLoadingGateReleased = false
    LastLoadingGateKeyByAddr = {}
    ReadyForCurrentStage = {}
    ActiveStoryWaits = {}
    LateJoinTracked = {}
    LJ.spectatorAddrs = {}
    LastVoidRescueByAddr = {}
    if isMarathonNext and Ctx.IsMultiplayer(gi) and ActiveStageSync then
        LJ.marathonRevive = {
            syncRef = ActiveStageSync,
            lvl = lvl,
            gm = gm,
            armedAt = now,
            targets = prevElimTargets or {},
            revived = {},
            attemptAt = {},
            attempts = {},
            notified = {},
        }
    else
        LJ.marathonRevive = nil
    end
    Ctx.Log("MultiExpand: Armed ActiveStageSync (lvl=%d, diff=%d, gm=%d, flags=0x%X, seed=%d, cgLen=%d)",
        ActiveStageSync.loadLevel, ActiveStageSync.difficulty, ActiveStageSync.gameMode,
        ActiveStageSync.flags or 0, ActiveStageSync.mapSeed, #ActiveStageSync.customgameText)
end

function M.OnHostStartLevel(gs, gi)
    if not Ctx.IsRoomHost() then return end
    M.ApplyMaxLobbyPlayers(M.GetConfiguredMaxLobbyPlayers(), false)

    if ActiveStageSync then
        ActiveStageSync.stageStarted = true
        ActiveStageSync.stageStartTime = os.clock()
        EnsureStageSyncMetadata()
    end
    ResetAfterAreaAndStageState(gi, true)
    OptimizeMultiplayerNetBandwidth(true)
    OptimizeStageActorReplication(true)
    ApplyLocalLowSpecPerfMode(false)
    ApplyPlayerPairNoBlock(true)
    DelayOnGameThread(400, function()
        pcall(ApplyPlayerPairNoBlock, true)
        if LJ.marathonRevive then
            pcall(LJ.RunMarathonFloorRevive, Ctx.GetGameInstance(), "StartLevel400ms")
        end
    end)
    if LJ.marathonRevive then
        local syncSnap = ActiveStageSync
        DelayOnGameThread(1900, function()
            if ActiveStageSync == syncSnap and LJ.marathonRevive then
                pcall(LJ.RunMarathonFloorRevive, Ctx.GetGameInstance(), "StartLevel1900ms")
            end
        end)
    end
end

local NativeInitApplied = false
local function EnsureNativeHelperApplied()
    if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then return end
    if NativeInitApplied then return end
    if M.HasNativeHelper() then
        NativeInitApplied = true
        local maxP = M.GetConfiguredMaxLobbyPlayers()
        local applied = M.ApplyMaxLobbyPlayers(maxP)
        local noMig = M.ApplyDisableHostMigration(true)
        local noAutoLeave = M.ApplyPreventHostAutoLeave(Ctx.Config.multiExpandMode == 1)
        local cgFix, cgSites = M.ApplyFixCustomExport(true)
        local verMis = M.ApplyAllowVersionMismatch(Ctx.Config.allowVersionMismatch == 1)
        local vqOk, vqRate, vqBr, vqCplx = M.ApplyVoiceQualityMode(false)
        local vfOk, vfNg, vfPtt = M.ApplyVoiceFilterMode()
        local btOk, btSec = M.ApplyConnectionTimeout(180)
        Ctx.Log("MultiExpand: SC2_LobbyNative active! (ver=%d, maxLobbyPlayers=%d, applied=%s, disableHostMigration=%s, preventAutoLeave=%s, customExportFix=%s[%d/2], allowVerMismatch=%s, baseTimeout=%s[%ds], voiceHD=%s[%dHz/%dk/c%d], voiceFilter=%s[gate=%d/vPTT=%d])",
            M.GetNativeVersion(), maxP, tostring(applied), tostring(noMig), tostring(noAutoLeave), tostring(cgFix), cgSites, tostring(verMis), tostring(btOk), btSec, tostring(vqOk), vqRate, math.floor((vqBr or 0) / 1000), vqCplx, tostring(vfOk), vfNg, vfPtt)
    end
end

local function TickPreGameLobbyTitleSync(now)
    local sub = GetSessionSub()
    if not Ctx.SafeIsValid(sub) then return end
    local st = GetNativeLobbyStatus(sub)
    LogLobbyStatusIfChanged(st)
    if not st.inSession or not st.isHost then
        if LastPublishedRoomTitle ~= nil and not HostMatchConfirmed then
            LastPublishedRoomTitle = nil
        end
        return
    end
    -- Belt-and-suspenders: keep vanilla bHadGuestJoin (+0x198) cleared while Host is running multiExpandMode
    ClearHadGuestJoinFlag(sub)
    if IsLobbyWidgetOpen() then
        SyncLobbyRoomTitle(sub, now, false)
        return
    end
    -- Anti-ghost safety net: if Host sits on Title Screen (lvl=0) with Lobby UI closed and NOT mid-transition,
    -- any remaining open Host EOS lobby is a zombie lobby (e.g. after Solo Start + Return to Title) -> leave it cleanly!
    local gi = Ctx.GetGameInstance()
    local curLvl = Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or -1) or -1
    if curLvl == Ctx.LEVEL_TITLE
        and (now - LastSoloStartTime) >= 4.5
        and (now - LastHostCreateTime) >= 4.5
        and (now - LastTitleLeaveAttempt) >= 3.0 then
        LastTitleLeaveAttempt = now
        pcall(function() sub:SC2_LeaveLobby() end)
        ResetLobbyReopenState(true)
        Ctx.Log("MultiExpand: Cleaned up lingering Host EOS lobby on Title Screen (SC2_LeaveLobby)")
    end
end

function LJ.RunMarathonFloorRevive(gi, reason)
    local st = LJ.marathonRevive
    if not st or not ActiveStageSync or st.syncRef ~= ActiveStageSync then return end
    if not Ctx.SafeIsValid(gi) or not Ctx.IsRoomHost() or not Ctx.IsMultiplayer(gi) then return end
    local now = os.clock()
    if (now - (st.armedAt or 0)) > 28.0 then
        LJ.marathonRevive = nil
        return
    end
    local gs = Ctx.GetGameState()
    if not Ctx.SafeIsValid(gs) then return end
    local isGoal, stageTimer = false, 0.0
    pcall(function()
        isGoal = (gs.IsGoal == true)
        stageTimer = tonumber(gs.StageTimer) or 0.0
    end)
    if isGoal or stageTimer > 18.0 then
        if stageTimer > 18.0 then LJ.marathonRevive = nil end
        return
    end

    local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
    local runLib = GetRunStateLib()
    local locPC, remPCs = GetAllControllers()
    local allPCs = {}
    if Ctx.SafeIsValid(locPC) then allPCs[#allPCs + 1] = { pc = locPC, isLoc = true } end
    for _, rpc in ipairs(remPCs) do allPCs[#allPCs + 1] = { pc = rpc, isLoc = false } end

    for _, item in ipairs(allPCs) do
        local pc, isLoc = item.pc, item.isLoc
        if IsActorAlive(pc) then
            local addr = pc:GetAddress()
            if (not LateJoinTracked[addr]) and (not st.revived[addr]) then
                local ready = isLoc or M.IsGuestReadyForStageRpcs(pc)
                local ps, pawn = nil, GetPCPawn(pc)
                pcall(function() ps = pc.PlayerState end)
                if ready and Ctx.SafeIsValid(ps) then
                    local life, hp, hpMax = 1, 100.0, 100.0
                    local deadW, deadWait, totalDmg = false, false, 0.0
                    pcall(function()
                        life = tonumber(ps.Life) or 0
                        hp = tonumber(ps.Health) or 0.0
                        hpMax = tonumber(ps.HealthMax) or 100.0
                        deadW = (ps.IsDead_waitingRevive == true)
                        deadWait = (ps.IsDeadWaightTime == true)
                        totalDmg = tonumber(ps.TotalDamageInLevel) or 0.0
                    end)
                    local isSnail = IsActorAlive(pawn) and LJ.IsPawnSnail(pawn) or false
                    local stillBroken = (life <= 0) or deadW or deadWait or (hp <= 0.1) or isSnail
                    local wasTarget = (st.targets[addr] == true)
                    local freshFloorBroken = stillBroken and (stageTimer <= 10.0) and (totalDmg <= 0.01)

                    if not stillBroken then
                        if wasTarget or (st.attempts[addr] or 0) > 0 then
                            st.revived[addr] = true
                        end
                    elseif (wasTarget or freshFloorBroken)
                        and ((st.attempts[addr] or 0) < 3)
                        and ((now - (st.attemptAt[addr] or 0)) >= 1.8) then
                        st.attemptAt[addr] = now
                        st.attempts[addr] = (st.attempts[addr] or 0) + 1
                        local pname = GetPCName(pc)

                        if isLoc then
                            if isSnail and Ctx.SafeIsValid(runLib) then
                                pcall(function() runLib:SC2_RunReset(gs) end)
                                pawn = GetPCPawn(pc)
                            end
                            pcall(function()
                                ps.IsDead_waitingRevive = false
                                ps.IsDeadWaightTime = false
                                ps.Muteki_Temp = false
                                ps.NoLookedFromEnemy_Temp = false
                                ps.Stamina = 1.0
                                ps.KegareAmount = 0.0
                                ps.SAN = 0.0
                            end)
                            if life <= 0 then
                                pcall(function() ps:AddLifeCandle() end)
                            end
                            if hp < (hpMax - 0.5) then
                                pcall(function() ps:HealHealth(999.0) end)
                            end
                            M.EnsurePlayerLighter(pc, true, false, true)
                            if isSnail then
                                local pcRefL = pc
                                DelayOnGameThread(900, function()
                                    if IsActorAlive(pcRefL) then
                                        M.EnsurePlayerLighter(pcRefL, true, false, true)
                                    end
                                end)
                            end
                            if IsActorAlive(pawn) then
                                pcall(function()
                                    pawn.DisableControll = false
                                    if pawn.ResetCollision then pawn:ResetCollision() end
                                end)
                            end
                            pcall(function()
                                local ui = Ctx.SafeIsValid(gi.UIManager) and gi.UIManager or FindFirstOf("BP_UIMAnager_C")
                                if Ctx.SafeIsValid(ui) then
                                    if Ctx.SafeIsValid(ui.GamingUI) then ui.GamingUI:SetVisibility(3) end
                                    if Ctx.SafeIsValid(ui.ResouseUI) then ui.ResouseUI:SetVisibility(3) end
                                end
                            end)
                            st.revived[addr] = true
                        else
                            if isSnail and Ctx.SafeIsValid(runLib) then
                                pcall(function() pc:ClientSC2Call(runLib, FName("SC2_RunReset"), { gs }, {}) end)
                            end
                            if Ctx.SafeIsValid(netLib) then
                                for _, prop in ipairs({ "IsDead_waitingRevive", "IsDeadWaightTime", "Muteki_Temp", "NoLookedFromEnemy_Temp" }) do
                                    pcall(function()
                                        pc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { ps }, { prop, "false" })
                                    end)
                                end
                            end
                            pcall(function()
                                ps.IsDead_waitingRevive = false
                                ps.IsDeadWaightTime = false
                                ps.Muteki_Temp = false
                                ps.NoLookedFromEnemy_Temp = false
                            end)
                            if life <= 0 then
                                pcall(function() pc:ClientSC2Call(ps, FName("AddLifeCandle"), {}, {}) end)
                            end
                            if hp < (hpMax - 0.5) then
                                pcall(function() pc:ClientSC2Call(ps, FName("HealHealth"), {}, { "999.0" }) end)
                            end
                            M.EnsurePlayerLighter(pc, false, true, true)
                            if isSnail then
                                local pcRefL = pc
                                DelayOnGameThread(900, function()
                                    if IsRemoteControllerAlive(pcRefL) then
                                        M.EnsurePlayerLighter(pcRefL, false, true, true)
                                    end
                                end)
                            end
                            if IsActorAlive(pawn) then
                                if Ctx.SafeIsValid(netLib) then
                                    pcall(function() pc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { pawn }, { "DisableControll", "false" }) end)
                                end
                                pcall(function() pc:ClientSC2Call(pawn, FName("ResetCollision"), {}, {}) end)
                            end
                        end

                        if not st.notified[addr] then
                            st.notified[addr] = true
                            Ctx.Log("MultiExpand: Marathon next-floor auto-revive -> %s (isHost=%s, lvl=%d, gm=%d, prevLife=%d, prevHP=%.0f, deadW=%s, snail=%s, reason=%s)",
                                pname, tostring(isLoc), st.lvl or 0, st.gm or 0, life, hp, tostring(deadW), tostring(isSnail), tostring(reason))
                            Ctx.Notify(Ctx.T("마라톤 다음 층 부활: %s (촛불 1개 · 체력 회복 · 라이터)", pname), 0)
                        end
                    end
                end
            end
        end
    end
end

function M.EnsurePlayerLighter(pc, isLoc, forceSendGuest, silent)
    if not IsActorAlive(pc) then return false end
    local ps = nil
    pcall(function() ps = pc.PlayerState end)
    if not Ctx.SafeIsValid(ps) then return false end
    local psAddr = ps:GetAddress()
    local ligList = InvUI.ReadArray(ps.ItemInventry_Light, false)
    local hasLighter = false
    for _, it in ipairs(ligList) do
        if it.id == 11 then
            hasLighter = true
            break
        end
    end
    if isLoc then
        if silent == true and Ctx and Ctx.IsKaguraChaosEnabled and Ctx.IsKaguraChaosEnabled() then
            return false
        end
        if hasLighter then return false end
        local okA = pcall(function() ps:AddItem(11, 1, 1.0, false, silent == true, true, {}) end)
        local afterList = InvUI.ReadArray(ps.ItemInventry_Light, false)
        local gotIt = false
        for _, it in ipairs(afterList) do
            if it.id == 11 then gotIt = true; break end
        end
        if (not okA) or (not gotIt) then
            pcall(function() ps:AddItem(11, 1, 1.0, false, silent == true, true) end)
            afterList = InvUI.ReadArray(ps.ItemInventry_Light, false)
            for _, it in ipairs(afterList) do
                if it.id == 11 then gotIt = true; break end
            end
        end
        return gotIt
    else
        if InvUI.syncedFullPs[psAddr] and hasLighter then return false end
        if (not forceSendGuest) and hasLighter then return false end
        local okR = pcall(function()
            pc:ClientSC2Call(ps, FName("AddItem"), {}, {
                "NewEnumerator10", "1", "1.0", "false", (silent == true) and "true" or "false", "true"
            })
        end)
        if okR then
            InvUI.AddTracked(psAddr, 11, 1, 1.0)
        end
        return okR
    end
end

function M.HostGiveLighter(optTargetPC)
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) then return 0 end
    if Ctx.IsMultiplayer(gi) and (not Ctx.IsRoomHost()) then
        Ctx.Notify(Ctx.T("호스트만 라이터를 지급할 수 있습니다."), 0)
        return 0
    end
    local localPC, remPCs = GetAllControllers()
    local hostPs = Ctx.SafeIsValid(localPC) and localPC.PlayerState or nil
    local givenNames = {}
    if optTargetPC then
        if IsRemoteControllerAlive(optTargetPC) then
            local nm = GetPCName(optTargetPC)
            if M.EnsurePlayerLighter(optTargetPC, false, true, false) then
                givenNames[#givenNames + 1] = nm
                if Ctx.SafeIsValid(hostPs) then
                    pcall(function()
                        optTargetPC:ClientSC2Call(optTargetPC, FName("SC2_TextChat"), { hostPs }, { "", "", "", "[MOD] 라이터가 지급되었습니다!", "2", "false", "false" })
                    end)
                end
            else
                Ctx.Notify(Ctx.T("%s 님은 이미 라이터를 보유 중입니다.", nm), 0)
                return 0
            end
        end
    else
        if IsActorAlive(localPC) then
            local lp = GetPCPawn(localPC)
            if (not IsActorAlive(lp)) or (not LJ.IsPawnSnail(lp)) then
                if M.EnsurePlayerLighter(localPC, true, false, false) then
                    givenNames[#givenNames + 1] = GetPCName(localPC)
                end
            end
        end
        for _, rpc in ipairs(remPCs) do
            if IsRemoteControllerAlive(rpc) then
                local rp = GetPCPawn(rpc)
                if (not IsActorAlive(rp)) or (not LJ.IsPawnSnail(rp)) then
                    if M.EnsurePlayerLighter(rpc, false, true, false) then
                        givenNames[#givenNames + 1] = GetPCName(rpc)
                        if Ctx.SafeIsValid(hostPs) then
                            pcall(function()
                                rpc:ClientSC2Call(rpc, FName("SC2_TextChat"), { hostPs }, { "", "", "", "[MOD] 라이터가 지급되었습니다!", "2", "false", "false" })
                            end)
                        end
                    end
                end
            end
        end
    end
    if #givenNames > 0 then
        Ctx.Notify(Ctx.T("라이터 지급 완료 (%d명): %s", #givenNames, table.concat(givenNames, ", ")), 0)
    else
        Ctx.Notify(Ctx.T("라이터가 누락된 대상이 없습니다 (이미 전원 보유 중)."), 0)
    end
    return #givenNames
end

function LJ.ApplySnailOrSpectator(pc, entry, safeAnchor, safeRot, startLoc, startRot)
    if not IsRemoteControllerAlive(pc) or not ActiveStageSync then return false end
    local addr = pc:GetAddress()
    local p = GetPCPawn(pc)
    if not IsActorAlive(p) then
        p = EnsureRemoteGuestHasPawn(pc, false)
    end
    local ps = nil
    pcall(function() ps = pc.PlayerState end)
    if (not IsActorAlive(p)) or (not Ctx.SafeIsValid(ps)) then
        return false
    end
    -- Safety guard: never drop a late-joiner if no alive teammate exists (prevents CheckWipe false GameOver!).
    -- Returning false lets the caller fall through to normal alive arrival warp + playability unlock!
    if not LJ.HasAnyAliveTeammate(addr) then
        Ctx.Log("MultiExpand: Skipping late-join Snail/Spectator for %s (no alive teammate found; spawning alive)", GetPCName(pc))
        return false
    end

    local syncSnap = ActiveStageSync
    local curLvl = tonumber(syncSnap.loadLevel) or 0
    local isBossNonSnail = LJ.IsNonSnailBossLevel(curLvl)
    local preferHost = (Ctx.Config.lateJoinWarpMode == 1)
    local baseAnchor = preferHost and (safeAnchor or startLoc) or (startLoc or safeAnchor)
    local spawnRot = (preferHost and safeRot) or startRot or { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 }
    local spawnLoc = nil
    if baseAnchor then
        spawnLoc = FindSafeSpotAroundAnchors(p, { baseAnchor }, {}, 160.0) or baseAnchor
        SafeSetPlayerLoc(p, spawnLoc, spawnRot)
    else
        spawnLoc = GetActorLoc(p) or { X = 0.0, Y = 0.0, Z = 100.0 }
    end

    local guestName = GetPCName(pc)
    local psAddr = ps:GetAddress()
    LJ.spectatorAddrs[addr] = {
        pc = pc,
        psAddr = psAddr,
        mode = isBossNonSnail and "spectator" or "snail",
        at = os.clock(),
    }

    -- Step 1 (Server): Mark Dropped (Event=1) on SC2RunStateSubsystem -> broadcasts ClientSC2RunEvent(1) to all clients,
    -- hides human Pawn everywhere, and keeps CheckWipe accurate if remaining alive players die or goal!
    pcall(function() ps.Life = 0 end)
    if isBossNonSnail then
        -- Prevent Boss AI (ShadowOfShinsi / Magatukumari) from targeting or damaging the spectating human Pawn!
        pcall(function()
            p:SetActorEnableCollision(false)
            p:SetActorHiddenInGame(true)
        end)
    end
    local okEv, errEv = pcall(function() pc:ServerSC2RunEvent(1) end)
    Ctx.Log("MultiExpand: Late-join %s mode initiated for %s (lvl=%d, bossNonSnail=%s, runEventOk=%s%s)",
        isBossNonSnail and "SPECTATOR" or "SNAIL", guestName, curLvl, tostring(isBossNonSnail),
        tostring(okEv), okEv and "" or (", err=" .. tostring(errEv)))

    -- Step 2 (Client via ClientSC2Call, 180ms later after ClientSC2RunEvent(1) updates PlayerStates[Key]=2):
    -- Sets Life=0 and triggers SC2_RunTakeOverRestart -> SetLocalSpectating ([sub+0x192]=1), hides GamingUI/ResouseUI,
    -- starts RefreshSpectate (Level6/Level10 native Spectator Camera) AND auto-spawns Snail on normal/custom stages!
    DelayOnGameThread(180, function()
        if (not IsRemoteControllerAlive(pc)) or (ActiveStageSync ~= syncSnap) then return end
        local psNow = nil
        pcall(function() psNow = pc.PlayerState end)
        if not Ctx.SafeIsValid(psNow) then return end
        local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
        local runLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2RunStateLibrary")
        if Ctx.SafeIsValid(netLib) then
            pcall(function()
                pc:ClientSC2Call(netLib, FName("SC2_SetVarFromText"), { psNow }, { "Life", "0" })
            end)
        end
        if Ctx.SafeIsValid(runLib) then
            pcall(function()
                pc:ClientSC2Call(runLib, FName("SC2_RunTakeOverRestart"), { psNow }, {})
            end)
        end
    end)

    -- Step 3 (Server fallback verification at 1050ms):
    -- On Snail-allowed stages, if vanilla client didn't auto-send ServerSC2BecomeSnail (e.g. CDO net-serialize skip),
    -- invoke ServerSC2BecomeSnail directly on Server -> SC2SnailCharacter::OnRep_Controller sets up full Snail on vanilla client!
    DelayOnGameThread(1050, function()
        if (not IsRemoteControllerAlive(pc)) or (ActiveStageSync ~= syncSnap) then
            LateJoinTracked[addr] = nil
            return
        end
        if not isBossNonSnail then
            local curP = GetPCPawn(pc)
            if not LJ.IsPawnSnail(curP) then
                local curAnchor, curRot, curStart, curStartRot = GetSafeStageAnchor()
                local fbAnchor = (Ctx.Config.lateJoinWarpMode == 1) and (curAnchor or curStart or spawnLoc) or (curStart or curAnchor or spawnLoc)
                local fbLoc = (IsActorAlive(curP) and fbAnchor and FindSafeSpotAroundAnchors(curP, { fbAnchor }, {}, 160.0)) or fbAnchor or spawnLoc
                local fbRot = curRot or curStartRot or spawnRot
                local okSn, errSn = pcall(function() pc:ServerSC2BecomeSnail(fbLoc, fbRot) end)
                local afterP = GetPCPawn(pc)
                Ctx.Log("MultiExpand: Server fallback BecomeSnail for %s (rpcOk=%s, isSnailNow=%s%s)",
                    guestName, tostring(okSn), tostring(LJ.IsPawnSnail(afterP)), okSn and "" or (", err=" .. tostring(errSn)))
            else
                Ctx.Log("MultiExpand: Verified native Snail active for late-joiner %s", guestName)
            end
        else
            -- High-ping Boss Spectator verification: re-hide pawn & confirm SC2_RunTakeOverRestart if alive teammate exists
            local curP = GetPCPawn(pc)
            if IsActorAlive(curP) then
                pcall(function()
                    curP:SetActorEnableCollision(false)
                    curP:SetActorHiddenInGame(true)
                end)
            end
            local psCheck = nil
            pcall(function() psCheck = pc.PlayerState end)
            local alreadySpec = false
            pcall(function()
                if Ctx.SafeIsValid(psCheck) and psCheck.IsSpectator then
                    alreadySpec = (psCheck:IsSpectator() == true)
                end
            end)
            if (not alreadySpec) and Ctx.SafeIsValid(psCheck) and LJ.HasAnyAliveTeammate(addr) then
                local runLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2RunStateLibrary")
                if Ctx.SafeIsValid(runLib) then
                    pcall(function() pc:ClientSC2Call(runLib, FName("SC2_RunTakeOverRestart"), { psCheck }, {}) end)
                end
            end
            Ctx.Log("MultiExpand: Late-joiner %s placed in Boss-Stage Spectator mode (lvl=%d, alreadySpec=%s)",
                guestName, curLvl, tostring(alreadySpec))
        end
        LateJoinTracked[addr] = nil
    end)

    Ctx.Notify(Ctx.T("중도 난입 %s 전환: %s",
        Ctx.T(isBossNonSnail and "관전(보스전)" or "달팽이"), guestName), 0)
    return true
end

-- =============================================================================
-- 5b. Mizuchi (Water Snake / 물뱀) Heartbeat, PostProcess & Multiplayer Fix
--   Root causes proven via SC2 5.8.3 binary & Blueprint bytecode analysis:
--   1) Vanilla C++ SC2_MizuchiOnLookReplicated saves `r15 = &LastLookMap[WeakActor]`,
--      then calls `LastLookMap.Add(WeakActor, newLook)` which OVERWRITES `*r15 = newLook`
--      in-place BEFORE comparing `if (*r15 == newLook) return;`! Result: after first spawn,
--      Guests NEVER run FadePostProcess(true/false), Hide/Appear sounds, or NS_MizuchiSplash
--      -> permanent missing heartbeat (NeerTrigger stays NoCollision/shifted Z) or ghost heartbeat!
--   2) Vanilla BP_Enemy_Mizuchi:ApearCheckTrigger EndOverlap unconditionally clears
--      ApearTriggerPlayer = NULL without checking if another survivor is still inside!
--   3) Vanilla PlayerState_ShadowCorridor2:CheckNeerEnemy checks `Array_Find(NeerEnemyList, NULL) != 0`;
--      if slot [0] becomes NULL (culled/destroyed enemy), Array_RemoveItem is skipped -> stuck heartbeat!
--   4) Host/Solo Timeline_MoveNeerTrigger / SC2_MizuchiSetMaterialized races can leave
--      NeerTrigger disabled or Z-shifted while materialized (Look == 0).
--   Fix works across ALL 4 modes (Modded Host+Vanilla Guest, Modded+Modded, Vanilla Host+Modded Guest, Solo)!
-- =============================================================================
local MizuchiFix = {
    HIDE_SFX_PATH   = "/Game/Sounds/SE/Enemy/Mizuchi/MetaSoundSource_Mizuchi_Hide.MetaSoundSource_Mizuchi_Hide",
    APPEAR_SFX_PATH = "/Game/Sounds/SE/Enemy/Mizuchi/MetaSoundSource_Mizuchi_Appear.MetaSoundSource_Mizuchi_Appear",
    SPLASH_VFX_PATH = "/Game/Effects/NS_MizuchiSplash.NS_MizuchiSplash",
    hostState       = {},   -- [mizAddr] = { lastLook, changedAt, everHid, syncedGuests = { [pcAddr] = look } }
    localState      = {},   -- [mizAddr] = { lastLook, lookSince, lastHealAt }
    clientPrevLook  = {},   -- [mizAddr] = lastSeenLook
    clientRelayedAt = {},   -- { hide = t, appear = t, splash = t }
    lastTickAt      = 0,
    lastNeerCleanAt = 0,
    lastEpochLvl    = -1,
    hadMizuchi      = false,
    bpHooksBound    = false,
    smHookBound     = false,
    inNeerFix       = false,
    stageEnteredAt  = 0,
    stageDiagDone   = false,
    lastCleanLogAt  = 0,
}

function MizuchiFix.Reset()
    MizuchiFix.hostState       = {}
    MizuchiFix.localState      = {}
    MizuchiFix.clientPrevLook  = {}
    MizuchiFix.clientRelayedAt = {}
    MizuchiFix.hadMizuchi      = false
    MizuchiFix.stageDiagDone   = false
end

function MizuchiFix.GetAsset(path, kind)
    local obj = nil
    pcall(function() obj = StaticFindObject(path) end)
    if (not Ctx.SafeIsValid(obj)) and type(LoadAsset) == "function" then
        pcall(function() obj = LoadAsset(path) end)
    end
    if not Ctx.SafeIsValid(obj) then return nil end
    local fn = ""
    pcall(function() fn = obj:GetFullName() end)
    if type(fn) ~= "string" then return nil end
    if kind == "Sound" then
        if not (fn:sub(1, 5) == "Sound" or fn:sub(1, 9) == "MetaSound") then return nil end
    elseif kind == "Niagara" then
        if not fn:find("NiagaraSystem", 1, true) then return nil end
    end
    return obj
end

function MizuchiFix.GetSplashLoc(miz, actorLoc)
    if not actorLoc then return nil end
    local halfH = 88.0
    pcall(function()
        if Ctx.SafeIsValid(miz.CapsuleComponent) and miz.CapsuleComponent.GetScaledCapsuleHalfHeight then
            local h = tonumber(miz.CapsuleComponent:GetScaledCapsuleHalfHeight()) or 0
            if h > 10.0 and h < 400.0 then halfH = h end
        end
    end)
    return { X = actorLoc.X, Y = actorLoc.Y, Z = actorLoc.Z - halfH }
end

function MizuchiFix.IsLiveMizuchi(m)
    if not IsActorAlive(m) then return false end
    local fn = ""
    pcall(function() fn = m:GetFullName() end)
    if type(fn) ~= "string" or fn:find("Default__", 1, true) then return false end
    if not fn:find("BP_Enemy_Mizuchi", 1, true) then return false end
    return true
end

function MizuchiFix.OnClientSC2Call(fnNameP, objArgsP)
    if Ctx.IsRoomHost() then return end
    local fnStr = ""
    pcall(function() fnStr = ToLuaStr(fnNameP and fnNameP:get() or fnNameP) end)
    if fnStr ~= "SC2_PlaySoundAtLocation" and fnStr ~= "SpawnSystemAtLocation" then return end
    pcall(function()
        local arr = objArgsP and objArgsP:get() or nil
        if not arr or not arr.ForEach then return end
        local now = os.clock()
        arr:ForEach(function(_, elemP)
            local o = nil
            pcall(function() o = elemP:get() end)
            if Ctx.SafeIsValid(o) then
                local ofn = ""
                pcall(function() ofn = o:GetFullName() end)
                if type(ofn) == "string" then
                    if ofn:find("MetaSoundSource_Mizuchi_Hide", 1, true) then
                        MizuchiFix.clientRelayedAt.hide = now
                    elseif ofn:find("MetaSoundSource_Mizuchi_Appear", 1, true) then
                        MizuchiFix.clientRelayedAt.appear = now
                    elseif ofn:find("NS_MizuchiSplash", 1, true) then
                        MizuchiFix.clientRelayedAt.splash = now
                    end
                end
            end
        end)
    end)
end

function MizuchiFix.PlayLocalTransitionFx(miz, isAppear)
    if not MizuchiFix.IsLiveMizuchi(miz) then return end
    local loc = GetActorLoc(miz)
    if not loc then return end
    local now = os.clock()
    local sfxKey = isAppear and "appear" or "hide"
    local sfxPath = isAppear and MizuchiFix.APPEAR_SFX_PATH or MizuchiFix.HIDE_SFX_PATH
    if (now - (MizuchiFix.clientRelayedAt[sfxKey] or -99.0)) >= 1.5 then
        local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
        local sfx = MizuchiFix.GetAsset(sfxPath, "Sound")
        if Ctx.SafeIsValid(gsStatics) and Ctx.SafeIsValid(sfx) then
            pcall(function()
                gsStatics:SpawnSoundAtLocation(miz, sfx, loc, { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 }, 1.0, 1.0, 0.0, nil, nil, true)
            end)
        end
    end
    if (now - (MizuchiFix.clientRelayedAt.splash or -99.0)) >= 1.5 then
        local nfl = StaticFindObject("/Script/Niagara.Default__NiagaraFunctionLibrary")
        local ns = MizuchiFix.GetAsset(MizuchiFix.SPLASH_VFX_PATH, "Niagara")
        local spLoc = MizuchiFix.GetSplashLoc(miz, loc)
        if Ctx.SafeIsValid(nfl) and Ctx.SafeIsValid(ns) and spLoc then
            pcall(function()
                nfl:SpawnSystemAtLocation(miz, ns, spLoc, { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 }, { X = 1.0, Y = 1.0, Z = 1.0 }, true, true, 0, true)
            end)
        end
    end
end

function MizuchiFix.RelayTransitionToGuest(rpc, miz, look, sendFx, loc, splashLoc, gs, hideSfx, appearSfx, splashNs, nfl)
    if not IsRemoteControllerAlive(rpc) then return false end
    if M.IsGuestReadyForStageRpcs and (not M.IsGuestReadyForStageRpcs(rpc)) then return false end
    local okAny = false
    if look == 1 or look == 2 then
        local ok = pcall(function()
            rpc:ClientSC2Call(miz, FName("FadePostProcess"), {}, { "false" })
        end)
        if ok then okAny = true end
        if sendFx and look == 1 and loc then
            local locStr = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", loc.X, loc.Y, loc.Z)
            if Ctx.SafeIsValid(hideSfx) then
                pcall(function() rpc:ClientSC2Call(nil, FName("SC2_PlaySoundAtLocation"), { hideSfx }, { locStr }) end)
            end
            if Ctx.SafeIsValid(nfl) and Ctx.SafeIsValid(splashNs) and Ctx.SafeIsValid(gs) and splashLoc then
                local spStr = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", splashLoc.X, splashLoc.Y, splashLoc.Z)
                pcall(function()
                    rpc:ClientSC2Call(nfl, FName("SpawnSystemAtLocation"), { gs, splashNs }, {
                        spStr, "(Pitch=0.0,Yaw=0.0,Roll=0.0)", "(X=1.00,Y=1.00,Z=1.00)", "true", "true", "None", "true"
                    })
                end)
            end
        end
    elseif look == 3 then
        okAny = true
        if sendFx and loc then
            local locStr = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", loc.X, loc.Y, loc.Z)
            if Ctx.SafeIsValid(appearSfx) then
                pcall(function() rpc:ClientSC2Call(nil, FName("SC2_PlaySoundAtLocation"), { appearSfx }, { locStr }) end)
            end
            if Ctx.SafeIsValid(nfl) and Ctx.SafeIsValid(splashNs) and Ctx.SafeIsValid(gs) and splashLoc then
                local spStr = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", splashLoc.X, splashLoc.Y, splashLoc.Z)
                pcall(function()
                    rpc:ClientSC2Call(nfl, FName("SpawnSystemAtLocation"), { gs, splashNs }, {
                        spStr, "(Pitch=0.0,Yaw=0.0,Roll=0.0)", "(X=1.00,Y=1.00,Z=1.00)", "true", "true", "None", "true"
                    })
                end)
            end
        end
    elseif look == 0 then
        local ok = pcall(function()
            rpc:ClientSC2Call(miz, FName("FadePostProcess"), {}, { "true" })
        end)
        if ok then okAny = true end
    end
    return okAny
end

function MizuchiFix.SyncOneHost(miz, now, gi, gs, remotes)
    if not MizuchiFix.IsLiveMizuchi(miz) then return end
    if type(remotes) ~= "table" or #remotes == 0 then return end
    local addr = miz:GetAddress()
    local look = tonumber(miz.SC2_MizuchiLook) or 0
    local st = MizuchiFix.hostState[addr]
    if not st then
        st = {
            lastLook = look,
            changedAt = now,
            everHid = (look == 1 or look == 2),
            syncedGuests = {},
        }
        MizuchiFix.hostState[addr] = st
        -- On brand-new spawn in Body (0) state, Guests already have NeerTrigger enabled at Z=0 -> mark synced without extra RPCs
        if look == 0 then
            for _, rpc in ipairs(remotes) do
                if IsRemoteControllerAlive(rpc) and ((not M.IsGuestReadyForStageRpcs) or M.IsGuestReadyForStageRpcs(rpc)) then
                    st.syncedGuests[rpc:GetAddress()] = 0
                end
            end
            return
        end
    end

    local prevLook = st.lastLook
    local transitioned = (prevLook ~= look)
    if transitioned then
        st.lastLook = look
        st.changedAt = now
        if look == 1 or look == 2 then st.everHid = true end
    end

    local loc, splashLoc, hideSfx, appearSfx, splashNs, nfl = nil, nil, nil, nil, nil, nil
    local needFxAssets = (transitioned and ((look == 1 and prevLook == 0) or (look == 3 and (prevLook == 1 or prevLook == 2))))
    if needFxAssets then
        loc = GetActorLoc(miz)
        splashLoc = MizuchiFix.GetSplashLoc(miz, loc)
        if look == 1 then hideSfx = MizuchiFix.GetAsset(MizuchiFix.HIDE_SFX_PATH, "Sound") end
        if look == 3 then appearSfx = MizuchiFix.GetAsset(MizuchiFix.APPEAR_SFX_PATH, "Sound") end
        splashNs = MizuchiFix.GetAsset(MizuchiFix.SPLASH_VFX_PATH, "Niagara")
        nfl = StaticFindObject("/Script/Niagara.Default__NiagaraFunctionLibrary")
    end

    local relayedCnt = 0
    for _, rpc in ipairs(remotes) do
        if IsRemoteControllerAlive(rpc) and ((not M.IsGuestReadyForStageRpcs) or M.IsGuestReadyForStageRpcs(rpc)) then
            local rAddr = rpc:GetAddress()
            local prevSynced = st.syncedGuests[rAddr]
            local shouldRelay = false
            local sendFx = false
            if look == 1 then
                if prevSynced ~= 1 then
                    shouldRelay = true
                    sendFx = (transitioned and prevLook == 0)
                end
            elseif look == 2 then
                if prevSynced ~= 1 and prevSynced ~= 2 then
                    shouldRelay = true
                else
                    st.syncedGuests[rAddr] = 2
                end
            elseif look == 3 then
                if prevSynced ~= 3 then
                    if transitioned and (prevLook == 1 or prevLook == 2) then
                        shouldRelay = true
                        sendFx = true
                    else
                        st.syncedGuests[rAddr] = 3
                    end
                end
            elseif look == 0 then
                if prevSynced == 1 or prevSynced == 2 or prevSynced == 3 then
                    shouldRelay = true
                elseif prevSynced == nil then
                    if st.everHid then
                        shouldRelay = true
                    else
                        st.syncedGuests[rAddr] = 0
                    end
                end
            end
            if shouldRelay then
                if MizuchiFix.RelayTransitionToGuest(rpc, miz, look, sendFx, loc, splashLoc, gs, hideSfx, appearSfx, splashNs, nfl) then
                    st.syncedGuests[rAddr] = look
                    relayedCnt = relayedCnt + 1
                end
            end
        end
    end

    if transitioned and relayedCnt > 0 then
        Ctx.Log("MultiExpand: Mizuchi look %d -> %d synced to %d remote guest(s)", prevLook, look, relayedCnt)
    end
end

function MizuchiFix.FixApearTriggerPlayer(miz, leavingActor)
    if not Ctx.IsRoomHost() then return end
    if not MizuchiFix.IsLiveMizuchi(miz) then return end
    local isHiding = false
    local stopping = false
    pcall(function()
        isHiding = (miz["Is Hiding"] == true)
        stopping = (miz.IsStoppingTime == true)
    end)
    if (not isHiding) or stopping then return end
    local curTarget = nil
    pcall(function() curTarget = miz.ApearTriggerPlayer end)
    if Ctx.SafeIsValid(curTarget) and curTarget ~= leavingActor then return end

    local trig = nil
    pcall(function() trig = miz.ApearCheckTrigger end)
    if not Ctx.SafeIsValid(trig) then return end
    local trigCol = 0
    pcall(function() trigCol = tonumber(trig:GetCollisionEnabled()) or 0 end)
    if trigCol == 0 then return end

    local trigLoc = nil
    local rad = 300.0
    pcall(function()
        local l = trig:K2_GetComponentLocation()
        if l then trigLoc = { X = tonumber(l.X) or 0, Y = tonumber(l.Y) or 0, Z = tonumber(l.Z) or 0 } end
        if trig.GetScaledSphereRadius then
            local sr = tonumber(trig:GetScaledSphereRadius()) or 0
            if sr > 30.0 then rad = sr end
        end
    end)
    if not trigLoc then trigLoc = GetActorLoc(miz) end
    if not trigLoc then return end
    local maxDistSq = (rad + 40.0) * (rad + 40.0)

    local bestPlayer, bestDistSq = nil, maxDistSq
    pcall(function()
        local players = FindAllOf("BP_Player_C")
        if type(players) ~= "table" then return end
        for _, p in ipairs(players) do
            if IsActorAlive(p) and p ~= leavingActor and (not LJ.IsPawnSnail(p)) then
                local mob = 0
                local deadWait = false
                pcall(function()
                    mob = tonumber(p.PlayerMobility) or 0
                    if Ctx.SafeIsValid(p.PlayerState) then
                        deadWait = (p.PlayerState.IsDead_waitingRevive == true)
                    end
                end)
                -- Exclude hiding-in-locker (PlayerMobility == 5) and downed players
                if mob ~= 5 and (not deadWait) then
                    local pl = GetActorLoc(p)
                    if pl then
                        local dx, dy, dz = pl.X - trigLoc.X, pl.Y - trigLoc.Y, pl.Z - trigLoc.Z
                        local d2 = dx * dx + dy * dy + dz * dz
                        if d2 <= bestDistSq then
                            bestDistSq = d2
                            bestPlayer = p
                        end
                    end
                end
            end
        end
    end)
    if Ctx.SafeIsValid(bestPlayer) then
        pcall(function() miz.ApearTriggerPlayer = bestPlayer end)
    end
end

function MizuchiFix.HealLocalMizuchi(miz, now)
    if not MizuchiFix.IsLiveMizuchi(miz) then return end
    local addr = miz:GetAddress()
    local look = tonumber(miz.SC2_MizuchiLook) or 0
    local isHiding = false
    local hideFade = false
    pcall(function()
        isHiding = (miz["Is Hiding"] == true)
        hideFade = (miz.HideFadeTime == true)
    end)
    local lst = MizuchiFix.localState[addr]
    if not lst then
        lst = { lastLook = look, lookSince = now, lastHealAt = 0 }
        MizuchiFix.localState[addr] = lst
    elseif lst.lastLook ~= look then
        lst.lastLook = look
        lst.lookSince = now
    end

    local nt, pp = nil, nil
    pcall(function()
        nt = miz.NeerTrigger
        pp = miz.PostProcess
    end)
    if not Ctx.SafeIsValid(nt) then return end

    local age = now - lst.lookSince
    if look == 0 and (not isHiding) and (not hideFade) and age >= 1.5 then
        local col, relZ, ppVis = 1, 0.0, true
        pcall(function()
            col = tonumber(nt:GetCollisionEnabled()) or 0
            local rl = nt.RelativeLocation
            if rl then relZ = tonumber(rl.Z) or 0.0 end
            if Ctx.SafeIsValid(pp) and pp.IsVisible then ppVis = (pp:IsVisible() == true) end
        end)
        -- Timeline_MoveNeerTrigger shifts NeerTrigger thousands of cm underground; use >250cm threshold
        -- so normal capsule Z offsets never falsely spam FadePostProcess/UpdateOverlaps every 1.2s!
        local ntStuck = (col == 0 or math.abs(relZ) > 250.0)
        if ntStuck and (now - lst.lastHealAt) >= 1.5 then
            lst.lastHealAt = now
            pcall(function() miz:FadePostProcess(true) end)
            if age >= 2.8 then
                pcall(function()
                    nt:SetCollisionEnabled(1)
                    nt:K2_SetRelativeLocation({ X = 0.0, Y = 0.0, Z = 0.0 }, false, {}, true)
                    if Ctx.SafeIsValid(pp) then pp:SetVisibility(true, false) end
                    if miz.UpdateOverlaps then miz:UpdateOverlaps(true) end
                end)
                Ctx.Log("MultiExpand: Healed stuck Mizuchi NeerTrigger/PostProcess (col=%d, relZ=%.1f, ppVis=%s)",
                    col, relZ, tostring(ppVis))
            end
        elseif (not ppVis) and Ctx.SafeIsValid(pp) and (now - lst.lastHealAt) >= 2.0 then
            lst.lastHealAt = now
            pcall(function() pp:SetVisibility(true, false) end)
        end
    elseif look == 2 and age >= 2.0 then
        local col = 0
        pcall(function() col = tonumber(nt:GetCollisionEnabled()) or 0 end)
        if col ~= 0 and (now - lst.lastHealAt) >= 1.5 then
            lst.lastHealAt = now
            pcall(function() miz:FadePostProcess(false) end)
        end
    end
end

function MizuchiFix.StopOrphanHeartbeatAudio()
    local stopped = 0
    pcall(function()
        local comps = FindAllOf("AudioComponent")
        if type(comps) ~= "table" then return end
        for _, ac in ipairs(comps) do
            if Ctx.SafeIsValid(ac) then
                local playing = false
                pcall(function() playing = (ac:IsPlaying() == true) end)
                if playing then
                    local snd = nil
                    pcall(function() snd = ac.Sound end)
                    if Ctx.SafeIsValid(snd) then
                        local sfn = ""
                        pcall(function() sfn = snd:GetFullName() end)
                        if type(sfn) == "string" and sfn:find("MetaSoundSource_EnemyNeer", 1, true) then
                            pcall(function() ac:Stop() end)
                            pcall(function() if ac.Deactivate then ac:Deactivate() end end)
                            stopped = stopped + 1
                        end
                    end
                end
            end
        end
    end)
    return stopped
end

function MizuchiFix.CleanLocalNeerEnemyList(gi, now, force, reason)
    if (not force) and (now - MizuchiFix.lastNeerCleanAt) < 0.9 then return end
    MizuchiFix.lastNeerCleanAt = now
    local localPC = select(1, GetAllControllers())
    if not Ctx.SafeIsValid(localPC) then return end
    local ps = nil
    pcall(function() ps = localPC.PlayerState end)
    if not Ctx.SafeIsValid(ps) then return end
    local gs = Ctx.GetGameState()
    local sm = Ctx.SafeIsValid(gs) and gs.SoundManagerRef or nil
    local bgmNeer = Ctx.SafeIsValid(sm) and sm.BGM_EnemyNeer or nil
    local bgmPlaying = false
    if Ctx.SafeIsValid(bgmNeer) then
        bgmPlaying = true
        pcall(function()
            if bgmNeer.IsPlaying then bgmPlaying = (bgmNeer:IsPlaying() == true) end
        end)
    end

    local curLvl = Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or 0) or 0
    local localPawn = GetPCPawn(localPC)
    local ploc = GetActorLoc(localPawn)
    local isNeer = false
    pcall(function() isNeer = (ps.IsNeerEnemy == true) end)

    -- Outside playable stages (Base/Title), heartbeat must NEVER keep playing!
    if curLvl < 4 then
        local totalBase = 0
        pcall(function()
            local arr = ps.NeerEnemyList
            if arr and arr.ForEach then arr:ForEach(function() totalBase = totalBase + 1 end) end
        end)
        if totalBase > 0 or isNeer or bgmPlaying then
            MizuchiFix.inNeerFix = true
            pcall(function() ps:CheckNeerEnemy(nil, nil, true) end)
            if Ctx.SafeIsValid(sm) then
                pcall(function() sm:SwitchSound_NeerEnemy(false, true, false) end)
            end
            if Ctx.SafeIsValid(bgmNeer) then pcall(function() bgmNeer:Stop() end) end
            local orph = MizuchiFix.StopOrphanHeartbeatAudio()
            MizuchiFix.inNeerFix = false
            if Ctx.LogAlways then
                Ctx.LogAlways("MultiExpand: Cleared lingering heartbeat outside stage (lvl=%d, cnt=%d, isNeer=%s, bgm=%s, orphans=%d)",
                    curLvl, totalBase, tostring(isNeer), tostring(bgmPlaying), orph)
            end
        end
        return
    end

    local totalCnt, invalidCnt = 0, 0
    local validList = {}
    local seenAddr = {}
    local droppedInfo = {}
    local firstValidDiag = nil
    pcall(function()
        local arr = ps.NeerEnemyList
        if not arr or not arr.ForEach then return end
        arr:ForEach(function(_, elemP)
            totalCnt = totalCnt + 1
            local e = nil
            pcall(function() e = elemP:get() end)
            local ok = false
            local dropWhy = "null"
            if Ctx.SafeIsValid(e) then
                local eAddr = e:GetAddress()
                local dying = false
                pcall(function() dying = (e.bActorIsBeingDestroyed == true) end)
                if dying then
                    dropWhy = "dying"
                elseif seenAddr[eAddr] then
                    dropWhy = "dup"
                else
                    ok = true
                    local eFn = ""
                    pcall(function() eFn = e:GetFullName() end)
                    local eShort = (type(eFn) == "string") and (eFn:match("([^.]+)$") or eFn) or "?"
                    local isMiz = (type(eFn) == "string" and eFn:find("BP_Enemy_Mizuchi", 1, true) ~= nil)
                    if isMiz then
                        local mLook, isHide = 0, false
                        pcall(function()
                            mLook = tonumber(e.SC2_MizuchiLook) or 0
                            isHide = (e["Is Hiding"] == true)
                        end)
                        if mLook == 2 or isHide then
                            ok = false
                            dropWhy = string.format("%s(hide look=%d)", eShort, mLook)
                        end
                    end
                    local nt = nil
                    if ok then pcall(function() nt = e.NeerTrigger end) end
                    if ok and Ctx.SafeIsValid(nt) then
                        local ntCol, relZ, rad = 1, 0.0, 2000.0
                        local ntLoc = nil
                        local isOver = false
                        pcall(function()
                            ntCol = tonumber(nt:GetCollisionEnabled()) or 0
                            local rl = nt.RelativeLocation
                            if rl then relZ = tonumber(rl.Z) or 0.0 end
                            if nt.GetScaledSphereRadius then
                                local sr = tonumber(nt:GetScaledSphereRadius()) or 0.0
                                if sr > 50.0 then rad = sr end
                            end
                            local nl = nt:K2_GetComponentLocation()
                            if nl then ntLoc = { X = tonumber(nl.X) or 0, Y = tonumber(nl.Y) or 0, Z = tonumber(nl.Z) or 0 } end
                            if Ctx.SafeIsValid(localPawn) and nt.IsOverlappingActor then
                                isOver = (nt:IsOverlappingActor(localPawn) == true)
                            end
                        end)
                        if ntCol == 0 then
                            ok = false
                            dropWhy = string.format("%s(ntCol=0)", eShort)
                        elseif isMiz and relZ < -350.0 then
                            ok = false
                            dropWhy = string.format("%s(relZ=%.0f)", eShort, relZ)
                        elseif ploc and ntLoc then
                            local dx, dy, dz = ploc.X - ntLoc.X, ploc.Y - ntLoc.Y, ploc.Z - ntLoc.Z
                            local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
                            -- Fixes Host cross-pollution (BP_EnemyBase@5250 Guest overlap), stage-start teleport missed EndOverlap, & hidden Mizuchi!
                            if (not isOver) and dist > (rad + 220.0) then
                                ok = false
                                dropWhy = string.format("%s(far %.0f>%.0f)", eShort, dist, rad)
                            elseif not firstValidDiag then
                                firstValidDiag = string.format("%s@%.0f,%.0f,%.0f dist=%.0f rad=%.0f over=%s",
                                    eShort, ntLoc.X, ntLoc.Y, ntLoc.Z, dist, rad, tostring(isOver))
                            end
                        end
                    elseif ok and ploc then
                        local eloc = GetActorLoc(e)
                        if eloc then
                            local dx, dy, dz = ploc.X - eloc.X, ploc.Y - eloc.Y, ploc.Z - eloc.Z
                            local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
                            if dist > 2600.0 then
                                ok = false
                                dropWhy = string.format("%s(far %.0f)", eShort, dist)
                            elseif not firstValidDiag then
                                firstValidDiag = string.format("%s@%.0f,%.0f,%.0f dist=%.0f",
                                    eShort, eloc.X, eloc.Y, eloc.Z, dist)
                            end
                        end
                    end
                    if ok then seenAddr[eAddr] = true end
                end
            end
            if ok then
                validList[#validList + 1] = e
            else
                invalidCnt = invalidCnt + 1
                if #droppedInfo < 4 then droppedInfo[#droppedInfo + 1] = dropWhy end
            end
        end)
    end)

    local needStopHeartbeat = (#validList == 0) and (invalidCnt > 0 or isNeer or bgmPlaying)
    local needRebuild = (#validList > 0) and (invalidCnt > 0)
    if needStopHeartbeat or needRebuild then
        MizuchiFix.inNeerFix = true
        local orph = 0
        pcall(function()
            ps:CheckNeerEnemy(nil, nil, true)
            if #validList > 0 then
                for _, ve in ipairs(validList) do
                    ps:CheckNeerEnemy(ve, nil, false)
                end
            else
                if Ctx.SafeIsValid(sm) then
                    -- StopNotFade=true calls AudioComponent:Stop() immediately so MetaSoundSource_EnemyNeer never orphans!
                    sm:SwitchSound_NeerEnemy(false, true, false)
                end
                if Ctx.SafeIsValid(bgmNeer) then
                    pcall(function() bgmNeer:Stop() end)
                end
                orph = MizuchiFix.StopOrphanHeartbeatAudio()
            end
        end)
        MizuchiFix.inNeerFix = false
        if (now - (MizuchiFix.lastCleanLogAt or 0)) >= 3.0 then
            MizuchiFix.lastCleanLogAt = now
            if Ctx.LogAlways then
                Ctx.LogAlways("MultiExpand: Heartbeat guard [%s] cleaned=%d valid=%d wasNeer=%s bgm=%s orphans=%d dropped=[%s]",
                    tostring(reason or "tick"), invalidCnt, #validList, tostring(isNeer), tostring(bgmPlaying),
                    orph, table.concat(droppedInfo, ", "))
            end
        end
    elseif (not MizuchiFix.stageDiagDone) and ((now - (MizuchiFix.stageEnteredAt or 0)) >= 2.2)
        and (#validList > 0 or isNeer or bgmPlaying) then
        MizuchiFix.stageDiagDone = true
        if Ctx.LogAlways then
            Ctx.LogAlways("MultiExpand: Stage-start heartbeat diag (lvl=%d, host=%s, valid=%d, isNeer=%s, bgm=%s, ploc=%s, first=%s)",
                curLvl, tostring(Ctx.IsRoomHost()), #validList, tostring(isNeer), tostring(bgmPlaying),
                ploc and string.format("%.0f,%.0f,%.0f", ploc.X, ploc.Y, ploc.Z) or "nil",
                tostring(firstValidDiag or "none"))
        end
    end
end

function MizuchiFix.EnsureSoundManagerHook()
    if not Ctx or MizuchiFix.smHookBound then return end
    local ok = Ctx.RegisterHookOnce("/Game/BluePrints/Manager/BP_SoundManager.BP_SoundManager_C:SwitchSound_NeerEnemy",
        function(selfP, StartP, StopNotFadeP, SwitchFromTimeStopP)
            if MizuchiFix.inNeerFix then return end
            local startOn = false
            pcall(function() startOn = (StartP and StartP:get() == true) end)
            if startOn then
                -- Post-verify 50ms after heartbeat starts: if no live enemy is actually in NeerTrigger range, cancel immediately!
                DelayOnGameThread(50, function()
                    local gi = Ctx.GetGameInstance()
                    if Ctx.SafeIsValid(gi) then
                        MizuchiFix.CleanLocalNeerEnemyList(gi, os.clock(), true, "SwitchSound_NeerEnemy(true)")
                    end
                end)
            else
                -- Post-verify 1250ms after FadeOut(1.0s): ensure no orphaned MetaSoundSource_EnemyNeer keeps looping!
                DelayOnGameThread(1250, function()
                    local gi = Ctx.GetGameInstance()
                    if Ctx.SafeIsValid(gi) then
                        MizuchiFix.CleanLocalNeerEnemyList(gi, os.clock(), true, "SwitchSound_NeerEnemy(false)")
                    end
                end)
            end
        end
    )
    if ok then
        MizuchiFix.smHookBound = true
    end
end

function MizuchiFix.Tick(now)
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) then return end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if not MizuchiFix.smHookBound then
        MizuchiFix.EnsureSoundManagerHook()
    end
    if curLvl < 4 then
        if MizuchiFix.lastEpochLvl >= 4 then
            MizuchiFix.Reset()
            MizuchiFix.lastEpochLvl = curLvl
            MizuchiFix.CleanLocalNeerEnemyList(gi, now, true, "LeaveStage")
        end
        return
    end
    if curLvl ~= MizuchiFix.lastEpochLvl then
        MizuchiFix.Reset()
        MizuchiFix.lastEpochLvl = curLvl
        MizuchiFix.stageEnteredAt = now
        DelayOnGameThread(600, function()
            local gi2 = Ctx.GetGameInstance()
            if Ctx.SafeIsValid(gi2) then
                MizuchiFix.CleanLocalNeerEnemyList(gi2, os.clock(), true, "StageStart+0.6s")
            end
        end)
    end

    -- Clean stale/far/guest-polluted/orphaned heartbeat state (fixes vanilla Host start & infinite heartbeat loop!)
    MizuchiFix.CleanLocalNeerEnemyList(gi, now, false, "tick")

    local minInterval = MizuchiFix.hadMizuchi and 0.55 or 1.3
    if (now - MizuchiFix.lastTickAt) < minInterval then return end
    MizuchiFix.lastTickAt = now

    local list = nil
    pcall(function() list = FindAllOf("BP_Enemy_Mizuchi_C") end)
    if type(list) ~= "table" or #list == 0 then
        MizuchiFix.hadMizuchi = false
        return
    end

    local isMulti = Ctx.IsMultiplayer(gi)
    local isHost = Ctx.IsRoomHost()
    local gs = Ctx.GetGameState()
    local remotes = {}
    if isMulti and isHost then
        remotes = select(2, GetAllControllers()) or {}
    end

    local aliveMap = {}
    local liveCount = 0
    for _, miz in ipairs(list) do
        if MizuchiFix.IsLiveMizuchi(miz) then
            liveCount = liveCount + 1
            local addr = miz:GetAddress()
            aliveMap[addr] = true
            -- Ensure Blueprint hooks bind as soon as BP_Enemy_Mizuchi_C is loaded in memory
            if not MizuchiFix.bpHooksBound then
                MizuchiFix.EnsureBpHooks()
            end
            -- Seed clientPrevLook on first sight so even if OnRep fired before BP hook bound, next transition triggers!
            if (not isHost) and MizuchiFix.clientPrevLook[addr] == nil then
                MizuchiFix.clientPrevLook[addr] = tonumber(miz.SC2_MizuchiLook) or 0
            end
            -- 1) Local NeerTrigger / PostProcess stuck-state self-healing (Host, Solo, & Modded Clients)
            MizuchiFix.HealLocalMizuchi(miz, now)
            -- 2) Host-side Vanilla-Guest look/heartbeat/sound/VFX relay + ApearTriggerPlayer multi-player fix
            if isHost then
                if isMulti and #remotes > 0 then
                    MizuchiFix.SyncOneHost(miz, now, gi, gs, remotes)
                end
                MizuchiFix.FixApearTriggerPlayer(miz, nil)
            end
        end
    end
    MizuchiFix.hadMizuchi = (liveCount > 0)

    -- Prune dead/destroyed Mizuchis from tracking maps
    for addr, _ in pairs(MizuchiFix.hostState) do
        if not aliveMap[addr] then MizuchiFix.hostState[addr] = nil end
    end
    for addr, _ in pairs(MizuchiFix.localState) do
        if not aliveMap[addr] then MizuchiFix.localState[addr] = nil end
    end
    for addr, _ in pairs(MizuchiFix.clientPrevLook) do
        if not aliveMap[addr] then MizuchiFix.clientPrevLook[addr] = nil end
    end
end

function MizuchiFix.EnsureBpHooks()
    if not Ctx or MizuchiFix.bpHooksBound then return end
    -- Host: Preserve ApearTriggerPlayer when 1 of multiple players steps out of ApearCheckTrigger!
    local ok1 = Ctx.RegisterHookOnce("/Game/BluePrints/Enemy/MainEnemy/BP_Enemy_Mizuchi.BP_Enemy_Mizuchi_C:BndEvt__BP_Enemy_Mizuchi_ApearCheckTrigger_K2Node_ComponentBoundEvent_1_ComponentEndOverlapSignature__DelegateSignature",
        function(selfP, OverlappedCompP, OtherActorP)
            if not Ctx.IsRoomHost() then return end
            local miz, other = nil, nil
            pcall(function()
                miz = selfP and selfP:get() or nil
                other = OtherActorP and OtherActorP:get() or nil
            end)
            if not MizuchiFix.IsLiveMizuchi(miz) then return end
            DelayOnGameThread(20, function()
                MizuchiFix.FixApearTriggerPlayer(miz, other)
            end)
        end
    )

    -- Client: Fix vanilla C++ SC2_MizuchiOnLookReplicated use-after-overwrite bug even when joining a VANILLA Host!
    local ok2 = Ctx.RegisterHookOnce("/Game/BluePrints/Enemy/MainEnemy/BP_Enemy_Mizuchi.BP_Enemy_Mizuchi_C:OnRep_SC2_MizuchiLook",
        function(selfP)
            if Ctx.IsRoomHost() then return end
            local miz = nil
            pcall(function() miz = selfP and selfP:get() or nil end)
            if not MizuchiFix.IsLiveMizuchi(miz) then return end
            local addr = miz:GetAddress()
            local curLook = tonumber(miz.SC2_MizuchiLook) or 0
            local prevLook = MizuchiFix.clientPrevLook[addr]
            MizuchiFix.clientPrevLook[addr] = curLook
            -- First spawn (prevLook == nil) is already handled by vanilla SC2_MizuchiOnLookReplicated (`r15 == NULL` branch)
            if prevLook == nil or prevLook == curLook then return end
            DelayOnGameThread(60, function()
                if not MizuchiFix.IsLiveMizuchi(miz) then return end
                local nowLook = tonumber(miz.SC2_MizuchiLook) or curLook
                if nowLook == 1 then
                    pcall(function() miz:FadePostProcess(false) end)
                    MizuchiFix.PlayLocalTransitionFx(miz, false)
                elseif nowLook == 2 then
                    pcall(function() miz:FadePostProcess(false) end)
                elseif nowLook == 3 then
                    MizuchiFix.PlayLocalTransitionFx(miz, true)
                elseif nowLook == 0 then
                    pcall(function() miz:FadePostProcess(true) end)
                end
            end)
        end
    )
    if ok1 and ok2 then
        MizuchiFix.bpHooksBound = true
    end
end

function MizuchiFix.RegisterHooks()
    if not Ctx then return end
    local function scheduleHostSync(mizP, extraDelayMs)
        if not Ctx.IsRoomHost() then return end
        local miz = nil
        pcall(function() miz = mizP and mizP:get() or nil end)
        if not MizuchiFix.IsLiveMizuchi(miz) then return end
        local function doSync()
            if not Ctx.IsRoomHost() or (not MizuchiFix.IsLiveMizuchi(miz)) then return end
            local gi = Ctx.GetGameInstance()
            if not Ctx.SafeIsValid(gi) or (not Ctx.IsMultiplayer(gi)) then return end
            local remotes = select(2, GetAllControllers()) or {}
            if #remotes > 0 then
                MizuchiFix.SyncOneHost(miz, os.clock(), gi, Ctx.GetGameState(), remotes)
            end
        end
        DelayOnGameThread(40, doSync)
        if type(extraDelayMs) == "number" and extraDelayMs > 100 then
            DelayOnGameThread(extraDelayMs, doSync)
        end
    end

    -- Host: Instant sync hooks on Mizuchi state transitions (0ms latency for Hide/Rise start + exact Rise completion!)
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2MizuchiLibrary:SC2_MizuchiBeginHide",
        function() end,
        function(self, MizP)
            scheduleHostSync(MizP, 1120)
        end
    )
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2MizuchiLibrary:SC2_MizuchiBeginRise",
        function() end,
        function(self, MizP, SecP)
            local sec = 3.0
            pcall(function() sec = tonumber(SecP and SecP:get() or 3.0) or 3.0 end)
            if sec < 0.1 or sec > 20.0 then sec = 3.0 end
            scheduleHostSync(MizP, math.floor(sec * 1000.0) + 140)
        end
    )
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2MizuchiLibrary:SC2_MizuchiSetMaterialized",
        function() end,
        function(self, MizP)
            scheduleHostSync(MizP, nil)
        end
    )

    -- Bind Blueprint hooks if already loaded (otherwise MizuchiFix.Tick retries as soon as loaded)
    MizuchiFix.EnsureBpHooks()
    MizuchiFix.EnsureSoundManagerHook()
end

local function RunHostMonitorTick()
    if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then return end
    EnsureNativeHelperApplied()
    local now = os.clock()
    -- Poll incoming chat & room-title auto-translations for BOTH Host AND Guests (even if multiExpandMode == 0!)
    if PollChatTranslations then
        pcall(PollChatTranslations, now)
    end
    -- Poll cross-version Guest handshake warnings (works in Lobby UI, Base, and Stages!)
    if VerCompat and VerCompat.Poll then
        pcall(VerCompat.Poll, now)
    end
    -- Run Mizuchi (물뱀) heartbeat / PostProcess / multiplayer sync fix (Solo, Host, & Guests!)
    if MizuchiFix and MizuchiFix.Tick then
        pcall(MizuchiFix.Tick, now)
    end
    -- Poll independent read-only All-Lobbies EOS query (Public Waiting + Playing + Private counts!)
    if PublicLobbyStats and PublicLobbyStats.PollNativeAllQuery then
        pcall(PublicLobbyStats.PollNativeAllQuery, now)
    end
    -- Update Host's EOS room title (EN/JA translation & live player count) even while waiting in pre-game Lobby UI!
    TickPreGameLobbyTitleSync(now)
    if Ctx.Config.multiExpandMode ~= 1 then return end
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) then return end
    if not Ctx.IsMultiplayer(gi) then return end

    -- Run Host Mid-Game Lobby Reopen machine BEFORE checking #remotes (works even if Host started solo in multi!)
    TickHostLobbyReopen(gi, now)

    -- Keep player-vs-player capsule no-block, UE5 network/replication tuning & local low-spec shadow culling applied!
    -- Always tune NetBandwidth once per lobby/stage (even before 1st guest connects!) and pace steady-state sweeps to 10s
    if now - LastNoBlockSweep >= 10.0 then
        LastNoBlockSweep = now
        local _, curRemForSweep = GetAllControllers()
        if #curRemForSweep > 0 then
            ApplyPlayerPairNoBlock(false)
            OptimizeMultiplayerNetBandwidth(false)
            OptimizeStageActorReplication(false)
            ApplyLocalLowSpecPerfMode(false)
        else
            OptimizeMultiplayerNetBandwidth(false)
            if GetLowSpecPerfMode() > 0 then
                ApplyLocalLowSpecPerfMode(false)
            end
        end
        local curLvlNow = tonumber(gi.CurrentLevel) or 0
        -- Active Base Countdown Watchdog (Host & modded Guests): never let a stray exit timer tick down in Base!
        if (curLvlNow == Ctx.LEVEL_BASE1 or curLvlNow == Ctx.LEVEL_BASE2)
            and (now >= BaseTransitionUntil) and (not IsStageSublevelStillLoaded())
            and (now - LastBaseWatchdogTime) >= 1.5 then
            LastBaseWatchdogTime = now
            local hasStrayTimer = false
            local gsCheck = Ctx.GetGameState()
            if Ctx.SafeIsValid(gsCheck) then
                pcall(function()
                    if (tonumber(gsCheck.MagatamaCarengeTimer_Counter) or 0) > 0.01 then
                        hasStrayTimer = true
                    end
                end)
            end
            if not hasStrayTimer then
                pcall(function()
                    local tw = FindFirstOf("Widget_MagatamaCharenge_Timer_C")
                    if Ctx.SafeIsValid(tw) and tw:IsInViewport() == true then
                        hasStrayTimer = true
                    end
                end)
            end
            if hasStrayTimer then
                CleanupStrayCountdownAndGoalState(true, Ctx.IsRoomHost())
                Ctx.Log("MultiExpand: Base Watchdog killed stray exit countdown timer in Base (lvl=%d)!", curLvlNow)
            end
        elseif curLvlNow >= 4 then
            -- Never let stale PlayerState.IsInAfterArea=true persist inside a playable stage (blocks ReturnToBase & Action Caltas!)
            local localPC = select(1, GetAllControllers())
            if Ctx.SafeIsValid(localPC) and Ctx.SafeIsValid(localPC.PlayerState) then
                local stuckAfter = false
                pcall(function() stuckAfter = (localPC.PlayerState.IsInAfterArea == true) end)
                if stuckAfter then
                    ResetAfterAreaAndStageState(gi, true)
                end
            end
            if Ctx.IsRoomHost() and ActiveStageSync then
                local gsWatch = Ctx.GetGameState()
                LJ.EnforceMagatamaCapAndBroadcast(gi, gsWatch, "watchdog")
                LJ.SyncMagatamaChallengeTimerIfNeeded(gi, gsWatch, now)
                if LJ.marathonRevive then
                    LJ.RunMarathonFloorRevive(gi, "watchdog")
                end
            end
            -- Marathon Lighter Auto-Guard (Host + modded Guests): if alive human player has 0 light items
            -- on a Marathon floor after 2.5s (e.g. post-revive / floor transition glitch), auto-grant Lighter once per floor!
            local gmNow = tonumber(gi.CurrentGameMode) or 0
            local syncGm = ActiveStageSync and (tonumber(ActiveStageSync.gameMode) or 0) or 0
            if gmNow == 3 or gmNow == 2 or syncGm == 3 or syncGm == 2 then
                local gsLt = Ctx.GetGameState()
                local stLt = Ctx.SafeIsValid(gsLt) and (tonumber(gsLt.StageTimer) or 0.0) or 0.0
                if stLt >= 2.5 and stLt <= 25.0 and Ctx.SafeIsValid(localPC) and Ctx.SafeIsValid(localPC.PlayerState) then
                    local floorKey = string.format("%d_%d", curLvlNow, math.floor(tonumber(gsLt and gsLt:GetAddress()) or 0))
                    if LJ.lighterGuardKey ~= floorKey then
                        LJ.lighterGuardKey = floorKey
                        LJ.lighterCheckedPs = {}
                    end
                    local lps = localPC.PlayerState
                    local lp = GetPCPawn(localPC)
                    local lDead = false
                    pcall(function() lDead = (lps.IsDead_waitingRevive == true) or (lps.IsDeadWaightTime == true) or ((tonumber(lps.Life) or 1) <= 0) end)
                    local lAddr = lps:GetAddress()
                    if (not LJ.lighterCheckedPs[lAddr]) and (not lDead) and IsActorAlive(lp) and (not LJ.IsPawnSnail(lp)) then
                        local ligList = InvUI.ReadArray(lps.ItemInventry_Light, false)
                        if #ligList == 0 then
                            LJ.lighterCheckedPs[lAddr] = true
                            if M.EnsurePlayerLighter(localPC, true, false, false) then
                                Ctx.Notify(Ctx.T("마라톤 라이터 누락 감지 — 라이터 자동 지급 완료"), 0)
                            end
                        end
                    end
                    if Ctx.IsRoomHost() then
                        local _, remLt = GetAllControllers()
                        for _, rpc in ipairs(remLt) do
                            if IsRemoteControllerAlive(rpc) and M.IsGuestReadyForStageRpcs(rpc) then
                                local rps = nil
                                pcall(function() rps = rpc.PlayerState end)
                                local rp = GetPCPawn(rpc)
                                if Ctx.SafeIsValid(rps) and IsActorAlive(rp) and (not LJ.IsPawnSnail(rp)) then
                                    local rAddr = rps:GetAddress()
                                    local rDead = false
                                    pcall(function() rDead = (rps.IsDead_waitingRevive == true) or (rps.IsDeadWaightTime == true) or ((tonumber(rps.Life) or 1) <= 0) end)
                                    if (not LJ.lighterCheckedPs[rAddr]) and (not rDead) and InvUI.syncedFullPs[rAddr] then
                                        local rLig = InvUI.ReadArray(rps.ItemInventry_Light, false)
                                        if #rLig == 0 then
                                            LJ.lighterCheckedPs[rAddr] = true
                                            if M.EnsurePlayerLighter(rpc, false, true, false) then
                                                Ctx.Notify(Ctx.T("마라톤 라이터 자동 지급: %s", GetPCName(rpc)), 0)
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
        -- Client-side self-check for modded Guests ONLY right after a late-join/PostLogin load (bit 0x10 RPC):
        -- never during normal play (hiding, grabs, cutscenes, death spectate legitimately lock move input!)
        if not Ctx.IsRoomHost() then
            local curLvl = curLvlNow
            local inWindow = now < GuestLateJoinUnlockUntil
            local localPC = select(1, GetAllControllers())
            local localPawn = GetPCPawn(localPC)
            local moveLocked = false
            if inWindow and curLvl >= Ctx.LEVEL_BASE1 and Ctx.SafeIsValid(localPC) and Ctx.SafeIsValid(localPawn)
                and (not IsAnyBlockingMenuOpen()) and (not IsPawnHiding(localPawn)) then
                pcall(function() moveLocked = localPC:IsMoveInputIgnored() == true end)
            end
            if moveLocked then
                GuestMoveLockSince = GuestMoveLockSince or now
                if now - GuestMoveLockSince >= 6.0 then
                    GuestMoveLockSince = nil
                    GuestLateJoinUnlockUntil = 0
                    M.LocalForcePlayableRecovery(true)
                    Ctx.Log("MultiExpand: Auto-unlocked stuck late-join guest move input (lvl=%d)", curLvl)
                end
            else
                GuestMoveLockSince = nil
            end
        end
    end

    if not Ctx.IsRoomHost() then return end


    -- Check stuck Result / Story Wait barrier (AFK or troll player refusing to confirm Widget_GoalResult!)
    if next(ActiveStoryWaits) ~= nil then
        local _, curRemotesForWait = GetAllControllers()
        local aliveWaitAddrs = {}
        for _, rpc in ipairs(curRemotesForWait) do aliveWaitAddrs[rpc:GetAddress()] = true end
        local localPCWait = select(1, GetAllControllers())
        local localWaitAddr = Ctx.SafeIsValid(localPCWait) and localPCWait:GetAddress() or 0

        local autoSkipSec = M.GetResultWaitAutoSkipSec()
        for kStr, wRec in pairs(ActiveStoryWaits) do
            if wRec.hostReadyAt ~= nil and not wRec.autoReleased then
                local unready = {}
                for _, rpc in ipairs(curRemotesForWait) do
                    local rAddr = rpc:GetAddress()
                    if not wRec.readyAddrs[rAddr] then
                        unready[#unready + 1] = GetPCName(rpc)
                    end
                end
                local waitAge = now - wRec.hostReadyAt
                if #unready == 0 then
                    -- Everyone already confirmed (or disconnected) but vanilla TryReleaseAll stalled -> auto-release cleanly!
                    if waitAge >= 2.5 then
                        wRec.autoReleased = true
                        Ctx.Log("MultiExpand: StoryWait '%s' stalled with 0 unready guests (%.1fs) -> releasing cleanly!", kStr, waitAge)
                        M.HostForceReleaseResultWait(true)
                        break
                    end
                else
                    if waitAge >= 4.0 and (now - (wRec.lastWarnAt or 0)) >= 14.0 then
                        wRec.lastWarnAt = now
                        local who = table.concat(unready, ", ")
                        local autoTxt = (autoSkipSec > 0) and Ctx.T("%d초 자동넘김", autoSkipSec) or Ctx.T("수동")
                        Ctx.Notify(Ctx.T("결과창/대기 미확인: %s  (F6 즉시 넘기기 | %s)", who, autoTxt), 0)
                    end
                    if autoSkipSec > 0 and waitAge >= autoSkipSec then
                        wRec.autoReleased = true
                        Ctx.Log("MultiExpand: Auto-releasing stuck StoryWait '%s' after %ds (unready=%s)",
                            kStr, autoSkipSec, table.concat(unready, ", "))
                        M.HostForceReleaseResultWait(true)
                        break
                    end
                end
            elseif (now - (wRec.startedAt or now)) > 300.0 then
                ActiveStoryWaits[kStr] = nil
            end
        end
    end

    -- Auto-arm ActiveStageSync if Host is already in a playable stage (>= 4) (e.g. hot-reload or missed LoadLevelStream)
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl >= 4 and not ActiveStageSync then
        local synced = {}
        local _, curRemotes = GetAllControllers()
        for _, rpc in ipairs(curRemotes) do synced[rpc:GetAddress()] = true end
        ActiveStageSync = {
            loadLevel = curLvl,
            difficulty = tonumber(gi.CurrentDificulty) or 1,
            gameMode = tonumber(gi.CurrentGameMode) or 0,
            flags = 0x10,
            customgameText = "",
            mapSeed = 0,
            syncedAddrs = synced,
            stageStarted = true,
            startTime = now,
        }
        EnsureStageSyncMetadata()
    end

    local _, remotes = GetAllControllers()
    -- Prune disconnected PlayerControllers from tracking tables immediately so stale entries never linger
    local aliveAddrs = {}
    for _, rpc in ipairs(remotes) do
        aliveAddrs[rpc:GetAddress()] = true
    end
    for addr, _ in pairs(KnownBaseSpawns) do
        if not aliveAddrs[addr] then KnownBaseSpawns[addr] = nil end
    end
    for addr, _ in pairs(LateJoinTracked) do
        if not aliveAddrs[addr] then LateJoinTracked[addr] = nil end
    end
    for addr, _ in pairs(LJ.spectatorAddrs) do
        if not aliveAddrs[addr] then LJ.spectatorAddrs[addr] = nil end
    end
    for addr, _ in pairs(RestartAttemptsByAddr) do
        if not aliveAddrs[addr] then RestartAttemptsByAddr[addr] = nil end
    end
    for addr, _ in pairs(LastVoidRescueByAddr) do
        if not aliveAddrs[addr] then LastVoidRescueByAddr[addr] = nil end
    end
    for addr, _ in pairs(KickedCooldownByAddr) do
        if not aliveAddrs[addr] then KickedCooldownByAddr[addr] = nil end
    end
    -- Auto-kick blacklisted players immediately if they rejoin this session
    if next(SessionBlacklist.byUid) ~= nil or next(SessionBlacklist.byName) ~= nil then
        for _, rpc in ipairs(remotes) do
            local rAddr = rpc:GetAddress()
            local rName = GetPCName(rpc)
            local rUid = ""
            pcall(function()
                if Ctx.SafeIsValid(rpc.PlayerState) then
                    rUid = GetPlayerUniqueIdKey(rpc.PlayerState)
                end
            end)
            if IsPlayerBlacklisted(rName, rUid) and (now - (KickedCooldownByAddr[rAddr] or 0)) >= 2.0 then
                KickedCooldownByAddr[rAddr] = now
                M.HostKickGuest(rpc, Ctx.T("호스트에 의해 재입장이 차단된 방입니다."), false)
            end
        end
    end
    if #remotes == 0 then return end

    -- Case A: In Base (Base1=2 / Base2=3) -> ensure Pawn spawned, anti-clip spacing, anti-void & playability unlock!
    if not ActiveStageSync then
        -- CRITICAL: Never space/teleport/rescue players while old Stage sublevel (and its BP_Goal!) is still unloading into Base!
        if (now < BaseTransitionUntil) or IsStageSublevelStillLoaded() then
            return
        end
        local _, hostLoc = GetHostPawnAndTransform()
        for _, pc in ipairs(remotes) do
            local addr = pc:GetAddress()
            local info = KnownBaseSpawns[addr]
            if type(info) ~= "table" then
                info = { firstSeen = now, hadPawn = false, spaced = false, unlocked = false, lastRescue = 0, resentBase = false }
                KnownBaseSpawns[addr] = info
            end
            local p = GetPCPawn(pc)
            if IsActorAlive(p) then
                info.hadPawn = true
            elseif (not info.hadPawn) and (now - info.firstSeen >= 1.5) then
                p = EnsureRemoteGuestHasPawn(pc, false)
                if IsActorAlive(p) then info.hadPawn = true end
            end
            if IsActorAlive(p) then
                if not info.spaced then
                    info.spaced = true
                    FixBasePlayerOverlap(pc)
                end
                if (not info.unlocked) and (now - info.firstSeen >= 3.0) then
                    info.unlocked = true
                    UnlockRemoteGuestPlayability(pc)
                    Ctx.Log("MultiExpand: Verified Base playability unlock for %s", GetPCName(pc))
                end
                -- Base anti-void safety net (if guest missed PostLogin Base load and falls below Base floor)
                local pLoc = GetActorLoc(p)
                local falling = (GetPawnVelZ(p) < -250.0) or (hostLoc and pLoc and pLoc.Z < hostLoc.Z - 2500.0)
                if hostLoc and pLoc and falling and (pLoc.Z < hostLoc.Z - 450.0) and (now - info.lastRescue >= 1.5)
                    and (not IsPawnHiding(p)) then
                    info.lastRescue = now
                    if (not info.resentBase) and (curLvl == Ctx.LEVEL_BASE1 or curLvl == Ctx.LEVEL_BASE2) then
                        info.resentBase = true
                        SendBaseLoadSyncToGuest(pc, curLvl)
                    end
                    FixBasePlayerOverlap(pc)
                    UnlockRemoteGuestPlayability(pc)
                end
            end
        end
        return
    end

    -- Case B: Active Stage -> detect late-joiners, send ClientLoadLevelStream, anti-void rescue, arrival warp!
    local safeAnchor, safeRot, startLoc, startRot = GetSafeStageAnchor()
    -- Use the LOWEST reference (start room / host) so players on lower floors are never mistaken for void-fallers
    local floorZ = nil
    if safeAnchor and startLoc then
        floorZ = math.min(safeAnchor.Z, startLoc.Z)
    else
        floorZ = (safeAnchor and safeAnchor.Z) or (startLoc and startLoc.Z) or nil
    end

    for _, pc in ipairs(remotes) do
        local addr = pc:GetAddress()
        if not ActiveStageSync.syncedAddrs[addr] then
            ActiveStageSync.syncedAddrs[addr] = true
            LateJoinTracked[addr] = {
                pc = pc,
                joinTime = now,
                sentLoad = false,
                sentTime = 0,
                doorSynced = false,
                warpCount = 0,
                lastRescue = 0,
                releasedGate = false,
                isLateJoin = true,
                snailApplied = false,
            }
            local nm = GetPCName(pc)
            Ctx.Log("MultiExpand: Late-joiner detected mid-stage: %s (lvl=%d)", nm, ActiveStageSync.loadLevel)
            Ctx.Notify(Ctx.T("중도 난입 감지 (%s) -> 맵/시드 동기화 준비 중...", nm), 0)
            -- Immediate anti-void pin to static Start Room (NEVER Host's ungenerated corridor!)
            if startLoc then
                PinLoadingGuestToStartRoom(pc, startLoc, startRot)
            else
                WarpRemoteToSafeTarget(pc, false)
            end
        end

        -- Two-tier Anti-Void Rescue:
        -- Tier 1: Slow-PC guests still generating the initial stage (haven't sent ServerSC2StoryReady yet) ->
        --         catch early (< startLoc.Z - 220) and pin gently right onto static Start Room center!
        -- Tier 2: Normal gameplay (after loading finished) -> ONLY trigger on true infinite void
        --         (never falsely yank players out of legitimate basement/trap-hole rooms at -800..-1600!).
        if floorZ and (not LateJoinTracked[addr]) and (not LJ.spectatorAddrs[addr]) then
            local p = GetPCPawn(pc)
            if not LJ.IsPawnSnail(p) then
            local pLoc = GetActorLoc(p)
            local stillLoadingStage = ((now - (ActiveStageSync.startTime or 0)) < 45.0)
                and (not HostLoadingGateReleased)
                and (not ReadyForCurrentStage[addr])
            if stillLoadingStage and startLoc and pLoc and (pLoc.Z < startLoc.Z - 220.0)
                and (now - (LastVoidRescueByAddr[addr] or 0) > 1.2) and (not IsPawnHiding(p)) then
                LastVoidRescueByAddr[addr] = now
                if PinLoadingGuestToStartRoom(pc, startLoc, startRot) then
                    Ctx.Log("MultiExpand: Loading-phase StartRoom pin rescued %s (was Z=%.0f, startZ=%.0f)",
                        GetPCName(pc), pLoc.Z, startLoc.Z)
                end
            elseif pLoc then
                local deepRefZ = math.min(floorZ, -200.0)
                local deepVoid = (pLoc.Z < deepRefZ - 4200.0)
                local fallingVoid = (pLoc.Z < deepRefZ - 2400.0) and (GetPawnVelZ(p) < -700.0)
                if (deepVoid or fallingVoid) and (now - (LastVoidRescueByAddr[addr] or 0) > 2.0) and (not IsPawnHiding(p)) then
                    LastVoidRescueByAddr[addr] = now
                    if WarpRemoteToSafeTarget(pc, true) then
                        Ctx.Log("MultiExpand: Deep-void rescued %s (was Z=%.0f, refZ=%.0f)",
                            GetPCName(pc), pLoc.Z, deepRefZ)
                    end
                end
            end
            end
        end
    end

    -- Process active late-join / F4 resync state machine
    for addr, entry in pairs(LateJoinTracked) do
        if not IsRemoteControllerAlive(entry.pc) then
            LateJoinTracked[addr] = nil
        else
            local elapsed = now - entry.joinTime
            local p = GetPCPawn(entry.pc)
            local pLoc = GetActorLoc(p)

            -- Ensure late-joiner actually has a spawned Pawn (only if they never got one after PostLogin!)
            if IsActorAlive(p) then
                entry.hadPawn = true
            elseif (not entry.hadPawn) and elapsed >= 1.5 then
                p = EnsureRemoteGuestHasPawn(entry.pc, false)
                if IsActorAlive(p) then entry.hadPawn = true end
                pLoc = GetActorLoc(p)
            end

            -- Continuous Start-Room Anti-Void Pin for the ENTIRE map-loading/generation phase
            -- (active until ServerSC2StoryReady("Loading.*") proves the guest's client finished generating corridors!)
            local stillGenerating = (not entry.sentLoad) or ((entry.releasedGate ~= true) and ((now - (entry.sentTime or 0)) < 38.0))
            if stillGenerating and pLoc and (now - entry.lastRescue >= 0.5) and (not IsPawnHiding(p)) then
                local pinRefZ = (startLoc and startLoc.Z) or floorZ
                local fallingOut = pinRefZ and (
                    (pLoc.Z < pinRefZ - 160.0)
                    or ((not entry.noWarp) and (GetPawnVelZ(p) < -120.0) and (pLoc.Z < pinRefZ - 60.0))
                )
                if fallingOut then
                    entry.lastRescue = now
                    if startLoc then
                        PinLoadingGuestToStartRoom(entry.pc, startLoc, startRot)
                    else
                        WarpRemoteToSafeTarget(entry.pc, false)
                    end
                end
            end

            -- Step 1: Send ClientLoadLevelStream ~1.0s after join (once Pawn exists, or 2.5s max fallback)
            if (not entry.sentLoad) and ((elapsed >= 1.0 and Ctx.SafeIsValid(p)) or elapsed >= 2.5) then
                entry.sentLoad = true
                entry.sentTime = now
                if SendLateJoinLoadLevelStream(entry.pc, ActiveStageSync) then
                    Ctx.Notify(Ctx.T("난입 동기화 전송 완료: %s (%s)",
                        GetPCName(entry.pc), Ctx.StageName(ActiveStageSync.loadLevel)), 0)
                end
            end

            -- Step 2: Authoritative map-load completion via ServerSC2StoryReady (releasedGate) + safe post-load arrival!
            -- NEVER trust early 2.2s settledAtStart heuristics (25-36 magatama maps take 10-25s to generate -> early warp = instant void!).
            if entry.sentLoad then
                local sinceSend = now - entry.sentTime
                local preferHost = (Ctx.Config.lateJoinWarpMode == 1)
                local gateDone = (entry.releasedGate == true) and ((now - (entry.releasedAt or now)) >= 0.6)
                local readyForSync = gateDone or (sinceSend >= 32.0)

                if (not entry.doorSynced) and (gateDone or sinceSend >= 26.0) then
                    entry.doorSynced = true
                    pcall(function() entry.pc:ServerSC2RequestDoorPanels() end)
                    ApplyPlayerPairNoBlock(false)
                    -- Sync already-collected BP_Magatama_C actors, GameState.MagatamaAmounts, AND active Stage Gimmicks!
                    if not entry.magatamaSynced then
                        entry.magatamaSynced = true
                        local gsNow = Ctx.GetGameState()
                        local pcRef = entry.pc
                        local syncSnap = ActiveStageSync
                        LJ.SyncMagatamaStateToGuest(pcRef, gsNow, gi, false)
                        if type(Ctx.SyncStageGimmicksToGuest) == "function" then
                            -- Delay 900ms so DoorPanels + MagatamaSync + ArrivalWarp settle before paced gimmick stream starts!
                            DelayOnGameThread(900, function()
                                if ActiveStageSync == syncSnap and IsRemoteControllerAlive(pcRef) then
                                    pcall(Ctx.SyncStageGimmicksToGuest, pcRef, Ctx.GetGameState(), Ctx.GetGameInstance(), false)
                                end
                            end)
                        end
                        DelayOnGameThread(3200, function()
                            if ActiveStageSync == syncSnap and IsRemoteControllerAlive(pcRef) then
                                local gs2 = Ctx.GetGameState()
                                local gi2 = Ctx.GetGameInstance()
                                LJ.SyncMagatamaStateToGuest(pcRef, gs2, gi2, true)
                                if type(Ctx.SyncStageGimmicksToGuest) == "function" then
                                    pcall(Ctx.SyncStageGimmicksToGuest, pcRef, gs2, gi2, true)
                                end
                            end
                        end)
                    end
                end

                if entry.warpCount == 0 and readyForSync then
                    local spawnMode = LJ.GetSpawnMode()
                    local curLvl = ActiveStageSync and ActiveStageSync.loadLevel or 0
                    local shouldSnailOrSpec = (entry.isLateJoin == true)
                        and (entry.isResync ~= true)
                        and (spawnMode == 1 or (spawnMode == 2 and (not LJ.IsNonSnailBossLevel(curLvl))))
                    if shouldSnailOrSpec then
                        if not entry.snailApplied then
                            if LJ.ApplySnailOrSpectator(entry.pc, entry, safeAnchor, safeRot, startLoc, startRot) then
                                entry.snailApplied = true
                                entry.warpCount = 99
                                entry.arrivedAt = now
                            end
                        end
                    else
                        entry.warpCount = 1
                        entry.arrivedAt = now
                        entry.arrivalAnchor = preferHost and (safeAnchor or startLoc) or (startLoc or safeAnchor)
                        if not IsPawnHiding(p) then
                            if not entry.noWarp then
                                WarpRemoteToSafeTarget(entry.pc, preferHost)
                            end
                            UnlockRemoteGuestPlayability(entry.pc)
                        end
                        Ctx.Log("MultiExpand: Arrival warp & playability unlock #1 for %s (gate=%s, sinceSend=%.1fs, preferHost=%s, noWarp=%s)",
                            GetPCName(entry.pc), tostring(gateDone), sinceSend, tostring(preferHost), tostring(entry.noWarp == true))
                    end
                elseif entry.warpCount == 1 then
                    -- Post-arrival 6s safety net: if client still dipped into void right after arrival warp, catch immediately!
                    local arrivalRefZ = (entry.arrivalAnchor and entry.arrivalAnchor.Z) or floorZ
                    if (not entry.noWarp) and arrivalRefZ and pLoc and (pLoc.Z < arrivalRefZ - 320.0)
                        and (GetPawnVelZ(p) < -200.0) and (now - entry.lastRescue >= 1.0) and (not IsPawnHiding(p)) then
                        entry.lastRescue = now
                        WarpRemoteToSafeTarget(entry.pc, false)
                        Ctx.Log("MultiExpand: Post-arrival void catch for %s (was Z=%.0f) -> Start Room", GetPCName(entry.pc), pLoc.Z)
                    end
                    if ((gateDone and (now - (entry.releasedAt or now)) >= 3.2) or sinceSend >= 36.0) then
                        entry.warpCount = 2
                        if not IsPawnHiding(p) then
                            -- Only re-warp on verify #2 if genuinely in void (NEVER yank back a player who walked normally!)
                            if (not entry.noWarp) and arrivalRefZ and pLoc and (pLoc.Z < arrivalRefZ - 320.0) then
                                WarpRemoteToSafeTarget(entry.pc, preferHost)
                                pcall(function() entry.pc:ServerSC2RequestDoorPanels() end)
                            end
                            UnlockRemoteGuestPlayability(entry.pc)
                        end
                        Ctx.Log("MultiExpand: Arrival playability verify #2 for %s", GetPCName(entry.pc))
                    end
                elseif sinceSend >= 60.0 or (entry.warpCount >= 2 and entry.arrivedAt and (now - entry.arrivedAt) >= 8.0) then
                    LateJoinTracked[addr] = nil
                end
            end
        end
    end
end

-- =============================================================================
-- 5. Host Recovery Actions (F5: Gather/Unstuck All, F4: Force Resend Stage Sync)
-- =============================================================================

function M.ForceSyncRoomTitleNow()
    local sub = GetSessionSub()
    if not Ctx.SafeIsValid(sub) then return false end
    return SyncLobbyRoomTitle(sub, os.clock(), true)
end

function M.OnRoomTitleTranslateSettingChanged()
    if ChatTr and ChatTr.room then
        ChatTr.room.entryPatched = {}
        if Ctx and Ctx.Config and tonumber(Ctx.Config.autoTranslateRoomTitle) ~= 0 then
            ChatTr.ResetHostRoomTr()
        end
    end
    M.ForceSyncRoomTitleNow()
    if ChatTr and ChatTr.ScanAndTranslateRoomList then
        pcall(ChatTr.ScanAndTranslateRoomList, os.clock(), true)
    end
end

function M.OnModLanguageChanged()
    if ChatTr and ChatTr.ScanAndTranslateRoomList then
        pcall(ChatTr.ScanAndTranslateRoomList, os.clock(), true)
    end
end

function M.UnlockAllRemotePlayability()
    if not Ctx.IsRoomHost() then return 0 end
    local _, remotes = GetAllControllers()
    local cnt = 0
    for _, pc in ipairs(remotes) do
        if (not LJ.IsSpectatorPc(pc)) and UnlockRemoteGuestPlayability(pc) then
            cnt = cnt + 1
        end
    end
    ApplyPlayerPairNoBlock()
    return cnt
end

-- Read-only waiting count peek (never mutates PulsedMemberIds / PulsedMemberNames!)
local function PeekWaitingGuestCount(sub, st)
    if not Ctx.SafeIsValid(sub) then return 0, 0 end
    st = st or GetNativeLobbyStatus(sub)
    if st.native then
        if not st.inSession then return 0, 0 end
        local waitingById = 0
        for _, gid in ipairs(st.guestIds) do
            if not PulsedMemberIds[gid] then
                waitingById = waitingById + 1
            end
        end
        local totalMem = math.max(st.memberCount, (st.hostId and 1 or 0) + #st.guestIds)
        local waitingByCnt = 0
        if waitingById == 0 and totalMem > 1 and #st.guestIds == 0 then
            local _, remotes = GetAllControllers()
            local baseline = math.max(1 + #remotes, LastPulsedMemberCount)
            if totalMem > baseline then
                waitingByCnt = totalMem - baseline
            end
        end
        -- When Lobby UI is open (pre-game waiting room), everyone in EOS lobby is in the waiting room
        if IsLobbyWidgetOpen() then
            return totalMem, totalMem
        end
        return math.max(waitingById, waitingByCnt), totalMem
    end
    local rawArrCnt = 0
    pcall(function() rawArrCnt = CountTArray(sub:SC2_GetRoomMemberNames()) end)
    if IsLobbyWidgetOpen() then
        return rawArrCnt, rawArrCnt
    end
    local _, remotes = GetAllControllers()
    local baseline = math.max(1 + #remotes, LastPulsedMemberCount)
    return math.max(0, rawArrCnt - baseline), rawArrCnt
end

-- =============================================================================
-- 4b. Calta DataTable Name Resolver & Multiplayer Player Equipped Caltas Reader
-- =============================================================================
local CaltaUI = {
    DT_PATH = "/Game/BluePrints/SouceData/DataTable/DataTable_CaltaData.DataTable_CaltaData",
    PROP = {
        TYPE   = "CaltaType_9_E1306AA7420E45A860F03AB3F258ADB4",
        NAME   = "CaltaName_5_0DA85E634291BC5619F069A4783516F6",
        CHEAT  = "ChetCalta_24_C7FE4B4940A3023D050798A0C2FB2D9B",
        ACTION = "IsActionCalta_32_CDD83A784935A5113A9836BC2444F437",
    },
    infoById = nil,
    loadAttempted = false,
}

function CaltaUI.ExtractRow(rowObj, rowNameFallback)
    if not rowObj then return end
    local cid = nil
    local cname = ""
    local isCheat = false
    local isAction = false
    pcall(function()
        cid = tonumber(rowObj[CaltaUI.PROP.TYPE])
        cname = ToLuaStr(rowObj[CaltaUI.PROP.NAME])
        isCheat = (rowObj[CaltaUI.PROP.CHEAT] == true)
        isAction = (rowObj[CaltaUI.PROP.ACTION] == true)
    end)
    if cid ~= nil and cid > 0 then
        if cname == "" then
            cname = (type(rowNameFallback) == "string" and rowNameFallback ~= "")
                and rowNameFallback
                or Ctx.T("카루타#%d", cid)
        end
        CaltaUI.infoById[cid] = {
            id = cid,
            name = cname,
            isCheat = isCheat,
            isAction = isAction,
        }
    end
end

function CaltaUI.EnsureTable()
    if CaltaUI.infoById and next(CaltaUI.infoById) ~= nil then
        return CaltaUI.infoById
    end
    local dt = StaticFindObject(CaltaUI.DT_PATH)
    if (not Ctx.SafeIsValid(dt)) and (not CaltaUI.loadAttempted) then
        CaltaUI.loadAttempted = true
        pcall(function()
            if type(LoadAsset) == "function" then
                LoadAsset(CaltaUI.DT_PATH)
            end
        end)
        dt = StaticFindObject(CaltaUI.DT_PATH)
    end
    if not Ctx.SafeIsValid(dt) then
        return CaltaUI.infoById or {}
    end
    CaltaUI.infoById = {}
    -- Primary: GetRowNames() + FindRow() (verified identical to DataTable_MapGenerate in UE4SS v4.0.0)
    pcall(function()
        local rns = dt:GetRowNames()
        if not rns then return end
        local names = {}
        if type(rns) == "table" then
            for _, v in ipairs(rns) do
                local s = ToLuaStr(v)
                if s ~= "" then names[#names + 1] = s end
            end
        else
            rns:ForEach(function(_, elem)
                local s = ToLuaStr(elem)
                if s ~= "" then names[#names + 1] = s end
            end)
        end
        for _, rn in ipairs(names) do
            local row = dt:FindRow(rn)
            if row then
                CaltaUI.ExtractRow(row, rn)
            end
        end
    end)
    -- Fallback: ForEachRow
    if next(CaltaUI.infoById) == nil then
        pcall(function()
            dt:ForEachRow(function(rowKey, rowData)
                CaltaUI.ExtractRow(rowData, ToLuaStr(rowKey))
            end)
        end)
    end
    local cnt = 0
    for _ in pairs(CaltaUI.infoById) do cnt = cnt + 1 end
    if cnt > 0 and Ctx and Ctx.Log then
        Ctx.Log("MultiExpand: Loaded %d localized Calta names from DataTable_CaltaData", cnt)
    end
    return CaltaUI.infoById
end

function CaltaUI.FormatName(caltaId)
    local tbl = CaltaUI.EnsureTable()
    local info = tbl[caltaId]
    if info then
        local suffix = ""
        if info.isCheat then suffix = suffix .. Ctx.T("[치트]") end
        if info.isAction then suffix = suffix .. Ctx.T("[액션]") end
        return info.name .. (suffix ~= "" and (" " .. suffix) or ""), info.isCheat, info.isAction
    end
    return Ctx.T("카루타#%d", caltaId), false, false
end

function CaltaUI.ReadPlayerState(ps)
    local list = {}
    local labels = {}
    if not Ctx.SafeIsValid(ps) then return list, labels end
    pcall(function()
        local function readSlots(arr)
            local slots = {}
            local maxIdx = 0
            if not arr then return slots, 0 end
            if type(arr) == "table" then
                for i, v in ipairs(arr) do
                    slots[i] = tonumber(v) or 0
                    if i > maxIdx then maxIdx = i end
                end
            else
                local k = 0
                arr:ForEach(function(_, elem)
                    k = k + 1
                    slots[k] = tonumber(elem:get()) or 0
                    maxIdx = k
                end)
            end
            return slots, maxIdx
        end

        local eqSlots, eqMax = readSlots(ps.CaltaEquipped)
        local lkSlots, lkMax = readSlots(ps.LockedCaltas)
        local nSlots = math.max(eqMax, lkMax)
        for i = 1, nSlots do
            local eqId = eqSlots[i] or 0
            local lkId = lkSlots[i] or 0
            if eqId > 0 then
                local lbl, isCheat, isAction = CaltaUI.FormatName(eqId)
                list[#list + 1] = { id = eqId, name = lbl, isCheat = isCheat, isAction = isAction, isLocked = false }
                labels[#labels + 1] = lbl
            end
            if lkId > 0 and lkId ~= eqId then
                local lbl, isCheat, isAction = CaltaUI.FormatName(lkId)
                local lockedLbl = lbl .. " " .. Ctx.T("[봉인]")
                list[#list + 1] = { id = lkId, name = lockedLbl, isCheat = isCheat, isAction = isAction, isLocked = true }
                labels[#labels + 1] = lockedLbl
            end
        end
    end)
    return list, labels
end

-- =============================================================================
-- 4c-2. Player Inventory Reader, Modded-Guest Sync & Vanilla-Guest Pickup Tracker
--   - Local player & Modded Guests: 100% exact Use / Passive / Light via native SC2_SyncToServer
--   - Vanilla Guests: 100% exact Passive (auto-synced by vanilla) + Compass/Light state
--     + Host-side indirect pickup/replace/drop tracker for Use & Light items (~추정)
-- =============================================================================
local InvUI = {
    DT_PATH = "/Game/BluePrints/SouceData/DataTable/DataTable_ItemData.DataTable_ItemData",
    DT_PROP = {
        NAME = "ItemName_2_35D29D31418B7C88554A6B9BADE880C6",
        TYPE = "ItemType_8_2242BE57423031BEDEC29690A39B7C4E",
        CAT  = "InventryCategory_51_EF1897B14669DB1E5C25D588F75318B3",
        MAX  = "MaxAmount_32_56745319481BBFB7C7EB079978523BCF",
        SUB  = "SubEndurancePerSec_41_0385CEB046BF7C1AC354E1967D47F813",
    },
    INV_PROP = {
        ITEM      = "Item_2_6AF8120D4091BB0F911B839D20C8C143",
        AMOUNT    = "Amount_5_EF3345C14A682E5A101B6B8A825B2B16",
        ENDURANCE = "Endurance_8_E8F8A592448083827D7031B32D5E4227",
    },
    infoById = nil,
    loadAttempted = false,
    passiveCatId = 1,
    syncedFullPs = {},
    trackedByPs = {},
    seenPickups = {},
    localSyncPending = false,
}

function InvUI.ExtractRow(rowObj, rowNameFallback)
    if not rowObj then return end
    local iid = nil
    local iname = ""
    local icat = -1
    local imax = 1
    local isub = 0.0
    pcall(function()
        iid = tonumber(rowObj[InvUI.DT_PROP.TYPE])
        iname = ToLuaStr(rowObj[InvUI.DT_PROP.NAME])
        icat = tonumber(rowObj[InvUI.DT_PROP.CAT]) or -1
        imax = tonumber(rowObj[InvUI.DT_PROP.MAX]) or 1
        isub = tonumber(rowObj[InvUI.DT_PROP.SUB]) or 0.0
    end)
    if iid ~= nil and iid > 0 then
        if iname == "" then
            iname = (type(rowNameFallback) == "string" and rowNameFallback ~= "")
                and rowNameFallback
                or Ctx.T("아이템#%d", iid)
        end
        InvUI.infoById[iid] = {
            id = iid,
            name = iname,
            cat = icat,
            maxAmount = imax,
            subEndurPerSec = isub,
        }
    end
end

function InvUI.EnsureTable()
    if InvUI.infoById and next(InvUI.infoById) ~= nil then
        return InvUI.infoById
    end
    local dt = StaticFindObject(InvUI.DT_PATH)
    if (not Ctx.SafeIsValid(dt)) and (not InvUI.loadAttempted) then
        InvUI.loadAttempted = true
        pcall(function()
            if type(LoadAsset) == "function" then
                LoadAsset(InvUI.DT_PATH)
            end
        end)
        dt = StaticFindObject(InvUI.DT_PATH)
    end
    if not Ctx.SafeIsValid(dt) then
        return InvUI.infoById or {}
    end
    InvUI.infoById = {}
    pcall(function()
        local rns = dt:GetRowNames()
        if not rns then return end
        local names = {}
        if type(rns) == "table" then
            for _, v in ipairs(rns) do
                local s = ToLuaStr(v)
                if s ~= "" then names[#names + 1] = s end
            end
        else
            rns:ForEach(function(_, elem)
                local s = ToLuaStr(elem)
                if s ~= "" then names[#names + 1] = s end
            end)
        end
        for _, rn in ipairs(names) do
            local row = dt:FindRow(rn)
            if row then InvUI.ExtractRow(row, rn) end
        end
    end)
    if next(InvUI.infoById) == nil then
        pcall(function()
            dt:ForEachRow(function(rowKey, rowData)
                InvUI.ExtractRow(rowData, ToLuaStr(rowKey))
            end)
        end)
    end
    local cnt = 0
    for _ in pairs(InvUI.infoById) do cnt = cnt + 1 end
    if cnt > 0 and Ctx and Ctx.Log then
        Ctx.Log("MultiExpand: Loaded %d localized Item names from DataTable_ItemData", cnt)
    end
    return InvUI.infoById
end

function InvUI.FormatEntry(itemId, amt, endur)
    local tbl = InvUI.EnsureTable()
    local info = tbl[itemId]
    local name = (info and info.name ~= "") and info.name or Ctx.T("아이템#%d", itemId)
    local nAmt = tonumber(amt) or 0
    local nEnd = tonumber(endur) or 0.0
    if nAmt > 1 then
        return string.format("%sx%d", name, math.floor(nAmt))
    end
    if nEnd > 0.0 and (nEnd < 0.995 or (info and (info.subEndurPerSec or 0) > 0)) then
        local pct = (nEnd <= 1.05) and math.floor(nEnd * 100.0 + 0.5) or math.floor(nEnd + 0.5)
        pct = math.max(1, math.min(100, pct))
        if pct < 100 then
            return string.format("%s(%d%%)", name, pct)
        end
    end
    return name
end

function InvUI.ReadArray(arr, isPassive)
    local list = {}
    local labels = {}
    if not arr then return list, labels end
    local tbl = InvUI.EnsureTable()
    local function handleElem(elem)
        if not elem then return end
        local id, amt, endur = 0, 0, 0.0
        pcall(function()
            id = tonumber(elem[InvUI.INV_PROP.ITEM]) or 0
            amt = tonumber(elem[InvUI.INV_PROP.AMOUNT]) or 0
            endur = tonumber(elem[InvUI.INV_PROP.ENDURANCE]) or 0.0
        end)
        if id > 0 then
            if isPassive and tbl[id] and tbl[id].cat >= 0 then
                InvUI.passiveCatId = tbl[id].cat
            end
            local lbl = InvUI.FormatEntry(id, amt, endur)
            list[#list + 1] = { id = id, amount = amt, endurance = endur, label = lbl }
            labels[#labels + 1] = lbl
        end
    end
    pcall(function()
        if type(arr) == "table" then
            for _, elem in ipairs(arr) do handleElem(elem) end
        else
            arr:ForEach(function(_, elemProxy)
                local elem = nil
                pcall(function() elem = elemProxy:get() end)
                handleElem(elem or elemProxy)
            end)
        end
    end)
    return list, labels
end

function InvUI.ResetStageTracking()
    InvUI.trackedByPs = {}
    InvUI.seenPickups = {}
end

function InvUI.ResetSessionSync()
    InvUI.syncedFullPs = {}
    InvUI.ResetStageTracking()
end

function InvUI.AddTracked(psAddr, itemId, amt, endur)
    if (not psAddr) or psAddr == 0 or (not itemId) or itemId <= 0 then return end
    if InvUI.syncedFullPs[psAddr] then return end
    local info = InvUI.EnsureTable()[itemId]
    if info and info.cat == InvUI.passiveCatId then return end
    local bucket = InvUI.trackedByPs[psAddr]
    if not bucket then
        bucket = {}
        InvUI.trackedByPs[psAddr] = bucket
    end
    local nAmt = math.max(1, math.floor(tonumber(amt) or 1))
    local maxAmt = (info and tonumber(info.maxAmount)) or 1
    if maxAmt > 1 then
        for _, it in ipairs(bucket) do
            if it.id == itemId and it.amount < maxAmt then
                it.amount = math.min(maxAmt, it.amount + nAmt)
                return
            end
        end
    end
    bucket[#bucket + 1] = { id = itemId, amount = nAmt, endurance = tonumber(endur) or 1.0 }
    if #bucket > 10 then
        table.remove(bucket, 1)
    end
end

function InvUI.RemoveTracked(psAddr, itemId, amt)
    if (not psAddr) or psAddr == 0 or (not itemId) or itemId <= 0 then return end
    local bucket = InvUI.trackedByPs[psAddr]
    if not bucket or #bucket == 0 then return end
    local rem = math.max(1, math.floor(tonumber(amt) or 1))
    for i = #bucket, 1, -1 do
        if bucket[i].id == itemId then
            if bucket[i].amount > rem then
                bucket[i].amount = bucket[i].amount - rem
            else
                table.remove(bucket, i)
            end
            return
        end
    end
end

function InvUI.ReadPlayerState(ps, psAddr, isLocal)
    local out = { summary = "", hasItems = false, isExact = isLocal == true }
    if not Ctx.SafeIsValid(ps) then return out end
    local useList, useLbls = InvUI.ReadArray(ps.ItemInventry_Use, false)
    local pasList, pasLbls = InvUI.ReadArray(ps.ItemInventry_Passive, true)
    local ligList, ligLbls = InvUI.ReadArray(ps.ItemInventry_Light, false)

    local hasCompas, isUsingLight, isUsingSoulLight = false, false, false
    pcall(function() hasCompas = (ps.HasCompas == true) end)
    pcall(function() isUsingLight = (ps.IsUsingLight == true) end)
    pcall(function() isUsingSoulLight = (ps.IsUsingSoulLight == true) end)

    if (not isLocal) and (#useList > 0 or #ligList > 0) then
        InvUI.syncedFullPs[psAddr] = true
    end
    local hasExactFull = (isLocal == true) or (InvUI.syncedFullPs[psAddr] == true)
    out.isExact = hasExactFull

    local parts = {}
    if #useLbls > 0 then
        parts[#parts + 1] = Ctx.T("[사용] ") .. table.concat(useLbls, ", ")
    end
    if #pasLbls > 0 then
        parts[#parts + 1] = Ctx.T("[패시브] ") .. table.concat(pasLbls, ", ")
    end
    if #ligLbls > 0 then
        parts[#parts + 1] = Ctx.T("[광원] ") .. table.concat(ligLbls, ", ")
    end

    if not hasExactFull then
        local pasIds = {}
        for _, it in ipairs(pasList) do pasIds[it.id] = true end
        local tbl = InvUI.EnsureTable()
        local bucket = InvUI.trackedByPs[psAddr]
        if bucket and #bucket > 0 then
            local estLbls = {}
            for _, it in ipairs(bucket) do
                local info = tbl[it.id]
                if (not pasIds[it.id]) and (not info or info.cat ~= InvUI.passiveCatId) then
                    estLbls[#estLbls + 1] = InvUI.FormatEntry(it.id, it.amount, it.endurance)
                end
            end
            if #estLbls > 0 then
                parts[#parts + 1] = Ctx.T("[획득~] ") .. table.concat(estLbls, ", ")
            end
        end
    end

    local extras = {}
    if hasCompas then extras[#extras + 1] = Ctx.T("나침반") end
    if isUsingSoulLight then
        extras[#extras + 1] = Ctx.T("영혼등불")
    elseif isUsingLight and (not hasExactFull) then
        extras[#extras + 1] = Ctx.T("광원ON")
    end

    out.hasItems = (#parts > 0) or (#extras > 0)
    if out.hasItems then
        local mainStr = table.concat(parts, " | ")
        if #extras > 0 then
            mainStr = (#mainStr > 0 and (mainStr .. " · ") or "") .. table.concat(extras, " · ")
        end
        out.summary = mainStr
    else
        out.summary = hasExactFull
            and Ctx.T("비어있음")
            or Ctx.T("[패시브] 없음 (사용/광원: 바닐라 미동기)")
    end
    return out
end

function InvUI.ScheduleLocalSync(psHint)
    if not Ctx then return end
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) or (not Ctx.IsMultiplayer(gi)) or Ctx.IsRoomHost() then return end
    local localPC = select(1, GetAllControllers())
    local localPs = Ctx.SafeIsValid(localPC) and localPC.PlayerState or nil
    if not IsActorAlive(localPs) then return end
    if psHint and IsActorAlive(psHint) and psHint:GetAddress() ~= localPs:GetAddress() then
        return
    end
    if InvUI.localSyncPending then return end
    InvUI.localSyncPending = true
    DelayOnGameThread(220, function()
        InvUI.localSyncPending = false
        local gi2 = Ctx.GetGameInstance()
        if not Ctx.SafeIsValid(gi2) or (not Ctx.IsMultiplayer(gi2)) or Ctx.IsRoomHost() then return end
        local pc2 = select(1, GetAllControllers())
        local ps2 = Ctx.SafeIsValid(pc2) and pc2.PlayerState or nil
        if not IsActorAlive(ps2) then return end
        pcall(function()
            local syncLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2ItemSyncLibrary")
            if Ctx.SafeIsValid(syncLib) then
                syncLib:SC2_SyncToServer(ps2, FName("ItemInventry_Use"))
                syncLib:SC2_SyncToServer(ps2, FName("ItemInventry_Light"))
            end
        end)
    end)
end

function InvUI.OnHostServerSC2Item(KindP, TargetP, TextArgsP)
    if not Ctx or not Ctx.IsRoomHost() then return end
    pcall(function()
        local kind = ToLuaStr(KindP)
        if kind == "" and KindP then
            pcall(function() kind = ToLuaStr(KindP:get()) end)
        end
        if kind ~= "SyncVar" then return end
        local target = TargetP and TargetP:get() or nil
        if not IsActorAlive(target) then return end
        local varName = ""
        local ta = TextArgsP and TextArgsP:get() or nil
        if ta then
            if type(ta) == "table" then
                varName = ToLuaStr(ta[1])
            else
                ta:ForEach(function(idx, elem)
                    if idx == 1 then
                        local v = nil
                        pcall(function() v = elem:get() end)
                        varName = ToLuaStr(v or elem)
                    end
                end)
            end
        end
        if varName == "ItemInventry_Use" or varName == "ItemInventry_Light" then
            local addr = target:GetAddress()
            InvUI.syncedFullPs[addr] = true
            InvUI.trackedByPs[addr] = nil
        end
    end)
end

function InvUI.OnHostItemInteract(selfP, PlayerP)
    if not Ctx or not Ctx.IsRoomHost() then return end
    pcall(function()
        local item = selfP and selfP:get() or nil
        local ps = PlayerP and PlayerP:get() or nil
        if (not IsActorAlive(item)) or (not IsActorAlive(ps)) then return end
        local psAddr = ps:GetAddress()
        local localPC = select(1, GetAllControllers())
        local localPsAddr = (Ctx.SafeIsValid(localPC) and Ctx.SafeIsValid(localPC.PlayerState)) and localPC.PlayerState:GetAddress() or 0
        if psAddr == 0 or psAddr == localPsAddr or InvUI.syncedFullPs[psAddr] then return end
        local itemId = tonumber(item.ItemType) or 0
        if itemId <= 0 then return end
        local amt = math.max(1, tonumber(item.GetItem_Amount) or 1)
        local endur = tonumber(item.GetItem_Endurance) or 1.0
        local itemAddr = item:GetAddress()
        local now = os.clock()
        local dkey = tostring(psAddr) .. ":" .. tostring(itemAddr)
        if InvUI.seenPickups[dkey] and (now - InvUI.seenPickups[dkey]) < 1.2 then return end
        InvUI.seenPickups[dkey] = now
        -- Confirm after 180ms so full-inventory rejected pickups are never falsely added, and Hold-Replace updates both items!
        DelayOnGameThread(180, function()
            if not Ctx.IsRoomHost() or InvUI.syncedFullPs[psAddr] then return end
            if not IsActorAlive(item) then
                InvUI.AddTracked(psAddr, itemId, amt, endur)
            else
                local newId = 0
                pcall(function() newId = tonumber(item.ItemType) or 0 end)
                if newId ~= itemId then
                    InvUI.AddTracked(psAddr, itemId, amt, endur)
                    if newId > 0 then
                        InvUI.RemoveTracked(psAddr, newId, 1)
                    end
                end
            end
        end)
    end)
end

function InvUI.OnHostItemSetUp(selfP, ItemTypeP, IsDropedP, DropedAmountP)
    if not Ctx or not Ctx.IsRoomHost() then return end
    pcall(function()
        if not (IsDropedP and IsDropedP:get() == true) then return end
        local item = selfP and selfP:get() or nil
        if not IsActorAlive(item) then return end
        local itemId = tonumber(ItemTypeP and ItemTypeP:get()) or 0
        if itemId <= 0 then return end
        local amt = math.max(1, tonumber(DropedAmountP and DropedAmountP:get()) or 1)
        DelayOnGameThread(80, function()
            if not Ctx.IsRoomHost() or (not IsActorAlive(item)) then return end
            local iLoc = GetActorLoc(item)
            if not iLoc then return end
            local _, remotes = GetAllControllers()
            local bestPsAddr, bestDist = 0, 280.0
            for _, pc in ipairs(remotes) do
                local p = GetPCPawn(pc)
                local pLoc = GetActorLoc(p)
                local ps = Ctx.SafeIsValid(pc) and pc.PlayerState or nil
                if pLoc and IsActorAlive(ps) then
                    local d = Dist2D(iLoc, pLoc)
                    if d < bestDist then
                        bestDist = d
                        bestPsAddr = ps:GetAddress()
                    end
                end
            end
            if bestPsAddr ~= 0 and (not InvUI.syncedFullPs[bestPsAddr]) then
                InvUI.RemoveTracked(bestPsAddr, itemId, amt)
            end
        end)
    end)
end

function M.GetMultiplayerPlayerCaltas()
    local out = {}
    local seen = {}
    local localPC = select(1, GetAllControllers())
    local localPsAddr = 0
    if Ctx.SafeIsValid(localPC) and Ctx.SafeIsValid(localPC.PlayerState) then
        pcall(function() localPsAddr = localPC.PlayerState:GetAddress() end)
    end
    local isLocalHost = Ctx.IsRoomHost()
    local psList = {}

    -- Primary: GameState.PlayerArray (replicated authoritative list on both Host & Guests!)
    pcall(function()
        local gs = Ctx.GetGameState()
        if Ctx.SafeIsValid(gs) and gs.PlayerArray then
            local pa = gs.PlayerArray
            if type(pa) == "table" then
                for _, ps in ipairs(pa) do
                    if Ctx.SafeIsValid(ps) then psList[#psList + 1] = ps end
                end
            else
                pa:ForEach(function(_, elem)
                    local ps = elem:get()
                    if Ctx.SafeIsValid(ps) then psList[#psList + 1] = ps end
                end)
            end
        end
    end)

    -- Fallback: FindAllOf("PlayerState_ShadowCorridor2_C")
    if #psList == 0 then
        local allPs = FindAllOf("PlayerState_ShadowCorridor2_C")
        if type(allPs) == "table" then
            for _, ps in ipairs(allPs) do
                if Ctx.SafeIsValid(ps) then
                    local isCdo = false
                    pcall(function()
                        local fn = ps:GetFullName()
                        if type(fn) == "string" and fn:find("Default__", 1, true) then isCdo = true end
                    end)
                    if not isCdo then psList[#psList + 1] = ps end
                end
            end
        end
    end

    -- Capture Host name from EOS lobby when available so Guests can also see [호스트] badge
    local lobbyHostName = ""
    pcall(function()
        local sub = GetSessionSub()
        if Ctx.SafeIsValid(sub) and isLocalHost then
            lobbyHostName = ToLuaStr(sub:SC2_GetLocalPlayerName())
        end
    end)

    -- Build map from PlayerState address -> Pawn in O(1) via ps.PawnPrivate + cached controllers (avoids FindAllOf every 1.2s!)
    local pawnByPsAddr = {}
    local missingPawn = false
    for _, ps in ipairs(psList) do
        if IsActorAlive(ps) then
            local p = nil
            pcall(function() p = ps.PawnPrivate end)
            if IsActorAlive(p) then
                pawnByPsAddr[ps:GetAddress()] = p
            else
                missingPawn = true
            end
        end
    end
    if missingPawn then
        local locPC, remPCs = GetAllControllers()
        local function mapFromPC(pc)
            if not IsActorAlive(pc) then return end
            local p = GetPCPawn(pc)
            local pps = nil
            pcall(function() pps = pc.PlayerState end)
            if IsActorAlive(p) and IsActorAlive(pps) then
                pawnByPsAddr[pps:GetAddress()] = p
            end
        end
        mapFromPC(locPC)
        for _, rpc in ipairs(remPCs) do mapFromPC(rpc) end
        -- Only fall back to FindAllOf("BP_Player_C") on Guests when a remote PS still has no replicated PawnPrivate
        if not isLocalHost then
            local stillMissing = false
            for _, ps in ipairs(psList) do
                if IsActorAlive(ps) and not pawnByPsAddr[ps:GetAddress()] then
                    stillMissing = true
                    break
                end
            end
            if stillMissing then
                pcall(function()
                    local allPawns = FindAllOf("BP_Player_C")
                    if type(allPawns) == "table" then
                        for _, p in ipairs(allPawns) do
                            if IsActorAlive(p) then
                                local pps = nil
                                pcall(function() pps = p.PlayerState end)
                                if IsActorAlive(pps) then
                                    pawnByPsAddr[pps:GetAddress()] = p
                                end
                            end
                        end
                    end
                end)
            end
        end
    end

    local refLoc = nil
    local _, hostLoc = GetHostPawnAndTransform()
    refLoc = hostLoc

    for _, ps in ipairs(psList) do
        local psAlive = IsActorAlive(ps)
        local isInactive = false
        if psAlive then
            pcall(function() isInactive = (ps.bIsInactive == true) end)
        end
        local addr = 0
        if psAlive and not isInactive then
            pcall(function() addr = ps:GetAddress() end)
        end
        if addr ~= 0 and not seen[addr] then
            seen[addr] = true
            local pName = Ctx.T("플레이어")
            pcall(function()
                local s = ToLuaStr(ps:GetPlayerName())
                if s ~= "" then pName = s end
            end)
            local slots = 0
            local life, magatamas, souls, health = 0, 0, 0, 0
            local isDeadWaiting, isSpectator = false, false
            pcall(function() slots = tonumber(ps.CaltaSlots) or 0 end)
            pcall(function() life = tonumber(ps.Life) or 0 end)
            pcall(function() magatamas = tonumber(ps.Magatamas) or 0 end)
            pcall(function() souls = tonumber(ps.Souls) or 0 end)
            pcall(function() health = tonumber(ps.Health) or 0 end)
            pcall(function() isDeadWaiting = (ps.IsDead_waitingRevive == true) end)
            pcall(function() isSpectator = (ps:IsSpectator() == true) end)

            local pPawn = pawnByPsAddr[addr]
            if not IsActorAlive(pPawn) then
                pcall(function() pPawn = ps:GetPawn() end)
            end
            local hasPawn = IsActorAlive(pPawn)
            local isSnailPawn = hasPawn and LJ.IsPawnSnail(pPawn) or false
            local lateSpecMode = LJ.IsSpectatorPsAddr(addr)
            local isHiding = hasPawn and (not isSnailPawn) and IsPawnHiding(pPawn) or false
            local pLoc = hasPawn and GetActorLoc(pPawn) or nil

            local isLoc = (localPsAddr ~= 0 and addr == localPsAddr)
            local isH = (isLoc and isLocalHost) or (lobbyHostName ~= "" and pName == lobbyHostName)
            if isH and pLoc then refLoc = pLoc end

            local statusTag = Ctx.T("생존")
            if isSnailPawn then
                statusTag = Ctx.T("달팽이")
                isSpectator = true
            elseif lateSpecMode == "spectator" or isSpectator then
                statusTag = Ctx.T("관전")
                isSpectator = true
            elseif lateSpecMode == "snail" then
                statusTag = Ctx.T("달팽이")
                isSpectator = true
            elseif isDeadWaiting then
                statusTag = Ctx.T("사망(부활대기)")
            elseif not hasPawn then
                statusTag = Ctx.T("로딩중")
            elseif isHiding then
                statusTag = Ctx.T("은신")
            end
            local isAlive = (not isDeadWaiting) and (not isSpectator) and (not isSnailPawn) and hasPawn

            local caltas, labels = CaltaUI.ReadPlayerState(ps)
            local invInfo = InvUI.ReadPlayerState(ps, addr, isLoc)
            out[#out + 1] = {
                name = pName,
                psAddr = addr,
                uidKey = GetPlayerUniqueIdKey(ps),
                isLocal = isLoc,
                isHost = isH,
                slots = slots,
                life = life,
                health = health,
                magatamas = magatamas,
                souls = souls,
                hasPawn = hasPawn,
                isHiding = isHiding,
                isDeadWaiting = isDeadWaiting,
                isSpectator = isSpectator,
                isAlive = isAlive,
                statusTag = statusTag,
                loc = pLoc,
                distM = nil,
                caltas = caltas,
                caltaSummary = (#labels > 0) and table.concat(labels, ", ") or Ctx.T("없음"),
                invSummary = invInfo.summary,
                hasInvItems = invInfo.hasItems,
                invIsExact = invInfo.isExact,
            }
        end
    end

    -- Compute 2D distance (in meters) from Host / Local player
    for _, entry in ipairs(out) do
        if refLoc and entry.loc and (not entry.isHost) then
            entry.distM = math.floor(Dist2D(refLoc, entry.loc) / 100.0 + 0.5)
        end
        entry.loc = nil
    end

    -- Put Host first, then Local player, then other guests
    table.sort(out, function(a, b)
        if a.isHost ~= b.isHost then return a.isHost end
        if a.isLocal ~= b.isLocal then return a.isLocal end
        return tostring(a.name) < tostring(b.name)
    end)
    return out
end

-- =============================================================================
-- 4d. Host Room Admin (Kick / Session Blacklist / Late-Join Lock)
-- =============================================================================
GetPlayerUniqueIdKey = function(ps)
    if not Ctx.SafeIsValid(ps) then return "" end
    local hexParts = {}
    pcall(function()
        local uid = ps.UniqueID
        if not uid then return end
        local rb = uid.ReplicationBytes
        if not rb then return end
        if type(rb) == "table" then
            for _, b in ipairs(rb) do
                hexParts[#hexParts + 1] = string.format("%02x", (tonumber(b) or 0) & 0xFF)
            end
        else
            rb:ForEach(function(_, elem)
                hexParts[#hexParts + 1] = string.format("%02x", (tonumber(elem:get()) or 0) & 0xFF)
            end)
        end
    end)
    return table.concat(hexParts)
end

IsPlayerBlacklisted = function(name, uidKey)
    if type(uidKey) == "string" and uidKey ~= "" and SessionBlacklist.byUid[uidKey] then
        return true
    end
    if type(name) == "string" and name ~= "" and SessionBlacklist.byName[name:lower()] then
        return true
    end
    return false
end

function M.IsBlockInStageJoinEnabled()
    return not (Ctx and Ctx.Config and tonumber(Ctx.Config.blockInStageJoin) == 0)
end

function M.ApplyBlockInStageJoin(notifyUser)
    local enabled = M.IsBlockInStageJoinEnabled()
    local gi = Ctx and Ctx.GetGameInstance and Ctx.GetGameInstance() or nil
    local curLvl = (Ctx and Ctx.SafeIsValid(gi)) and (tonumber(gi.CurrentLevel) or 0) or 0
    local inActiveStage = (curLvl ~= Ctx.LEVEL_TITLE) and (curLvl ~= Ctx.LEVEL_BASE1) and (curLvl ~= Ctx.LEVEL_BASE2)
    if enabled then
        if inActiveStage and Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
            local sub = GetSessionSub()
            if Ctx.SafeIsValid(sub) and M.HasNativeHelper() and type(SC2Native_SetLobbyStarted) == "function" then
                pcall(SC2Native_SetLobbyStarted, sub:GetAddress(), 1, BuildDynamicRoomTitle(sub))
            end
            LobbyReopenState = "idle"
            MemberDetectedTime = nil
            ManualReopenRequested = false
            VerCompat.inStageJoinBlocked = true
        end
        if notifyUser then
            Ctx.Notify(Ctx.T("게임 중 난입 불가: ON (스테이지 진행 중 난입 차단 · 거점 복귀 시 재개방)"), 0)
        end
    else
        VerCompat.inStageJoinBlocked = false
        LastReopenAttemptTime = 0
        if notifyUser then
            Ctx.Notify(Ctx.T("게임 중 난입 불가: OFF (스테이지 진행 중에도 난입 허용)"), 0)
        end
    end
    return enabled
end

function M.ToggleBlockInStageJoin()
    if not Ctx or not Ctx.Config then return true end
    Ctx.Config.blockInStageJoin = M.IsBlockInStageJoinEnabled() and 0 or 1
    if Ctx.SaveConfig then pcall(Ctx.SaveConfig) end
    return M.ApplyBlockInStageJoin(true)
end

function M.IsLateJoinLocked()
    return LateJoinLocked == true
end

function M.ToggleLateJoinLock()
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) or not Ctx.IsMultiplayer(gi) or not Ctx.IsRoomHost() then
        Ctx.Notify(Ctx.T("멀티플레이 호스트만 난입 일시잠금을 사용할 수 있습니다."), 0)
        return false
    end
    LateJoinLocked = not LateJoinLocked
    local sub = GetSessionSub()
    if LateJoinLocked then
        if Ctx.SafeIsValid(sub) and M.HasNativeHelper() and type(SC2Native_SetLobbyStarted) == "function" then
            pcall(SC2Native_SetLobbyStarted, sub:GetAddress(), 1)
        end
        LobbyReopenState = "idle"
        MemberDetectedTime = nil
        Ctx.Notify(Ctx.T("난입 일시잠금 ON — 신규 입장 차단 중 (기존 인원 유지)"), 0)
        Ctx.Log("MultiExpand: Host enabled LateJoinLocked (hid lobby via SC2_STARTED=1)")
    else
        LastReopenAttemptTime = 0
        Ctx.Notify(Ctx.T("난입 일시잠금 OFF — 난입 로비 재개방 허용됨 (F3 즉시 개방)"), 0)
        Ctx.Log("MultiExpand: Host disabled LateJoinLocked")
    end
    return LateJoinLocked
end

function M.GetBlacklistSummary()
    local seen = {}
    local names = {}
    for _, rec in pairs(SessionBlacklist.byUid) do
        local key = (rec.name or ""):lower()
        if key ~= "" and not seen[key] then
            seen[key] = true
            names[#names + 1] = rec.name
        end
    end
    for k, rec in pairs(SessionBlacklist.byName) do
        if not seen[k] then
            seen[k] = true
            names[#names + 1] = rec.name or k
        end
    end
    table.sort(names)
    return #names, (#names > 0) and table.concat(names, ", ") or Ctx.T("없음")
end

function M.ClearSessionBlacklist()
    SessionBlacklist = { byUid = {}, byName = {} }
    KickedCooldownByAddr = {}
    Ctx.Notify(Ctx.T("세션 재입장 차단 목록을 초기화했습니다."), 0)
    Ctx.Log("MultiExpand: Host cleared SessionBlacklist")
end

function M.GetKickableGuests()
    local out = {}
    if not Ctx.IsRoomHost() then return out end
    local _, remotes = GetAllControllers()
    for _, pc in ipairs(remotes) do
        local addr = pc:GetAddress()
        local nm = GetPCName(pc)
        local uidKey = ""
        pcall(function()
            if Ctx.SafeIsValid(pc.PlayerState) then
                uidKey = GetPlayerUniqueIdKey(pc.PlayerState)
            end
        end)
        out[#out + 1] = {
            pc = pc,
            addr = addr,
            name = nm,
            uidKey = uidKey,
        }
    end
    table.sort(out, function(a, b) return tostring(a.name) < tostring(b.name) end)
    return out
end

function M.HostKickGuest(targetPc, reasonStr, addToBlacklist)
    if not Ctx.IsRoomHost() or not Ctx.SafeIsValid(targetPc) then return false end
    local isLoc = false
    pcall(function() isLoc = targetPc:IsLocalController() == true end)
    if isLoc then return false end

    local nm = GetPCName(targetPc)
    local uidKey = ""
    pcall(function()
        if Ctx.SafeIsValid(targetPc.PlayerState) then
            uidKey = GetPlayerUniqueIdKey(targetPc.PlayerState)
        end
    end)

    if addToBlacklist then
        local now = os.clock()
        if uidKey ~= "" then
            SessionBlacklist.byUid[uidKey] = { name = nm, bannedAt = now }
        end
        if nm ~= "" then
            SessionBlacklist.byName[nm:lower()] = { uidKey = uidKey, name = nm, bannedAt = now }
        end
    end

    local msg = (type(reasonStr) == "string" and reasonStr ~= "")
        and reasonStr
        or Ctx.T(addToBlacklist and "호스트에 의해 추방 및 재입장 차단되었습니다." or "호스트에 의해 방에서 추방되었습니다.")

    pcall(function() targetPc:ClientWasKicked(FText(msg)) end)
    pcall(function() targetPc:ClientReturnToMainMenuWithTextReason(FText(msg)) end)

    local addr = targetPc:GetAddress()
    LateJoinTracked[addr] = nil
    LJ.spectatorAddrs[addr] = nil
    KnownBaseSpawns[addr] = nil
    KickedCooldownByAddr[addr] = os.clock()

    -- After 450ms (allowing reliable disconnect RPC to flush), force fallback travel & clean up server Pawn/PC if still present
    DelayOnGameThread(450, function()
        if IsRemoteControllerAlive(targetPc) then
            pcall(function() targetPc:ClientTravel("?closed", 0, false, {}) end)
            local p = GetPCPawn(targetPc)
            if IsActorAlive(p) then
                pcall(function() targetPc:UnPossess() end)
                pcall(function() p:K2_DestroyActor() end)
            end
            DelayOnGameThread(300, function()
                if IsRemoteControllerAlive(targetPc) then
                    pcall(function() targetPc:K2_DestroyActor() end)
                end
            end)
        end
    end)

    Ctx.Log("MultiExpand: Host %s guest '%s' (uid=%s)",
        addToBlacklist and "KICK+BAN" or "KICK", nm, uidKey ~= "" and uidKey:sub(1, 16) or "none")
    if addToBlacklist then
        Ctx.Notify(Ctx.T("강퇴 + 재입장 차단 완료: %s", nm), 0)
    else
        Ctx.Notify(Ctx.T("게스트 강퇴 완료: %s", nm), 0)
    end
    return true
end

-- =============================================================================
-- 4c. Multi-Language Chat & Room Title Auto-Translator (Host & Guests)
--   1. Chat: Intercepts SC2_TextChat FreeText RPCs, translates foreign chats into
--      active mod language (ko/en/ja/zh-CN/zh-TW), patches world chat bubbles + HUD.
--   2. Host's Own Room Title: Asynchronously translates Host's base room title in
--      strict English -> Japanese order ("원본 / EN / JA [1/4]") via SC2_LobbyNative v110+.
--   3. Room List: Translates foreign rooms in Widget_OnlinRoomData_C & waiting room
--      into active mod language without affecting room joining.
-- =============================================================================
ChatTr = {
    pendingJobs = {},       -- { { jobId, speaker, origText, targetLang, submittedAt } }
    pendingBubbles = {},    -- { { origText, ko, badge, expiresAt } }
    recentChats = {},       -- { { time, speaker, orig, origShort, ko, lang } } (max 6)
    dedup = {},             -- [key] = os.clock()
    missingLogged = false,
    room = {
        hostBase = "",
        en = nil,
        ja = nil,
        enJob = nil,
        jaJob = nil,
        enDone = false,
        jaDone = false,
        dirty = false,
        listCache = {},     -- [targetLang .. "\0" .. cleanName] = translated
        listJobs = {},      -- [cacheKey] = { jobId, submittedAt, targetLang, cleanName }
        entryPatched = {},  -- [widgetAddr] = { origText, patchedText, lang }
        lastScanAt = 0,
    },
}

function M.HasNativeTranslator()
    return (type(SC2Native_TranslateAsync) == "function" or type(SC2Native_TranslateToKoAsync) == "function")
       and type(SC2Native_PollTranslation) == "function"
end

function M.HasNativeMultiTranslator()
    return type(SC2Native_TranslateAsync) == "function"
       and type(SC2Native_PollTranslation) == "function"
end

function ChatTr.GetTargetLang()
    if Ctx and type(Ctx.GetTranslateTargetLang) == "function" then
        local tl = Ctx.GetTranslateTargetLang()
        if type(tl) == "string" and tl ~= "" then return tl end
    end
    return "ko"
end

function ChatTr.SubmitAsync(text, targetLang)
    local tl = targetLang or ChatTr.GetTargetLang()
    if type(SC2Native_TranslateAsync) == "function" then
        return pcall(SC2Native_TranslateAsync, text, tl)
    elseif tl == "ko" and type(SC2Native_TranslateToKoAsync) == "function" then
        return pcall(SC2Native_TranslateToKoAsync, text)
    end
    return false, -1, "", ""
end

function M.GetRecentTranslatedChats(maxAgeSec)
    local ageLimit = tonumber(maxAgeSec) or 90.0
    local now = os.clock()
    local out = {}
    for _, item in ipairs(ChatTr.recentChats) do
        if (now - item.time) <= ageLimit then
            out[#out + 1] = item
        end
    end
    return out
end

function ChatTr.TrimSpaces(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function ChatTr.CountUtf8Chars(str)
    if type(str) ~= "string" or str == "" then return 0 end
    local len, i, cnt = #str, 1, 0
    while i <= len do
        local b = str:byte(i)
        local step = (b >= 0xF0) and 4 or ((b >= 0xE0) and 3 or ((b >= 0xC0) and 2 or 1))
        i = i + step
        cnt = cnt + 1
    end
    return cnt
end

function ChatTr.TruncateUtf8(str, maxChars)
    if type(str) ~= "string" or str == "" then return "" end
    local len = #str
    local i = 1
    local count = 0
    while i <= len do
        if count >= maxChars then
            return str:sub(1, i - 1) .. "..."
        end
        local b = str:byte(i)
        local step = 1
        if b >= 0xF0 then step = 4
        elseif b >= 0xE0 then step = 3
        elseif b >= 0xC0 then step = 2
        end
        i = i + step
        count = count + 1
    end
    return str
end

function ChatTr.TruncateUtf8BytesAndChars(str, maxBytes, maxChars)
    if type(str) ~= "string" or str == "" then return "" end
    if #str <= maxBytes and ChatTr.CountUtf8Chars(str) <= maxChars then return str end
    local len = #str
    local i = 1
    local chars = 0
    local lastGood = 0
    while i <= len do
        local b = str:byte(i)
        local step = (b >= 0xF0) and 4 or ((b >= 0xE0) and 3 or ((b >= 0xC0) and 2 or 1))
        if (i + step - 1) > maxBytes or (chars + 1) > maxChars then
            break
        end
        lastGood = i + step - 1
        i = i + step
        chars = chars + 1
    end
    if lastGood <= 0 then return "" end
    return ChatTr.TrimSpaces(str:sub(1, lastGood))
end

function ChatTr.AnalyzeScript(str)
    local hangul, kana, hanzi, latin, otherLetters = 0, 0, 0, 0, 0
    if type(str) ~= "string" or str == "" then
        return { hangul = 0, kana = 0, hanzi = 0, latin = 0, otherLetters = 0 }
    end
    local len = #str
    local i = 1
    while i <= len do
        local b1 = str:byte(i)
        local cp = 0
        local step = 1
        if b1 < 0x80 then
            cp = b1
            step = 1
        elseif b1 >= 0xC2 and b1 <= 0xDF and i + 1 <= len then
            local b2 = str:byte(i + 1)
            cp = ((b1 & 0x1F) << 6) | (b2 & 0x3F)
            step = 2
        elseif b1 >= 0xE0 and b1 <= 0xEF and i + 2 <= len then
            local b2, b3 = str:byte(i + 1, i + 2)
            cp = ((b1 & 0x0F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F)
            step = 3
        elseif b1 >= 0xF0 and b1 <= 0xF4 and i + 3 <= len then
            local b2, b3, b4 = str:byte(i + 1, i + 3)
            cp = ((b1 & 0x07) << 18) | ((b2 & 0x3F) << 12) | ((b3 & 0x3F) << 6) | (b4 & 0x3F)
            step = 4
        end
        i = i + step
        if (cp >= 0xAC00 and cp <= 0xD7A3) or (cp >= 0x3131 and cp <= 0x318E) or (cp >= 0x1100 and cp <= 0x11FF) then
            hangul = hangul + 1
        elseif (cp >= 0x3040 and cp <= 0x30FF) or (cp >= 0x31F0 and cp <= 0x31FF) or (cp >= 0xFF65 and cp <= 0xFF9F) then
            kana = kana + 1
        elseif (cp >= 0x4E00 and cp <= 0x9FFF) or (cp >= 0x3400 and cp <= 0x4DBF) then
            hanzi = hanzi + 1
        elseif (cp >= 0x41 and cp <= 0x5A) or (cp >= 0x61 and cp <= 0x7A) then
            latin = latin + 1
        elseif (cp >= 0x00C0 and cp <= 0x024F) or (cp >= 0x0400 and cp <= 0x052F)
            or (cp >= 0x0600 and cp <= 0x06FF) or (cp >= 0x0E00 and cp <= 0x0E7F) then
            otherLetters = otherLetters + 1
        end
    end
    return { hangul = hangul, kana = kana, hanzi = hanzi, latin = latin, otherLetters = otherLetters }
end

function ChatTr.HasAnyTrBadge(str)
    return str:find("[번역]", 1, true) ~= nil
        or str:find("[TR]", 1, true) ~= nil
        or str:find("[翻訳]", 1, true) ~= nil
        or str:find("[翻译]", 1, true) ~= nil
        or str:find("[翻譯]", 1, true) ~= nil
end

function ChatTr.NeedsTranslationTo(str, targetLang)
    if type(str) ~= "string" or str == "" then return false end
    if ChatTr.HasAnyTrBadge(str) then return false end
    local tl = targetLang or ChatTr.GetTargetLang()
    local s = ChatTr.AnalyzeScript(str)
    local totalLetters = s.hangul + s.kana + s.hanzi + s.latin + s.otherLetters
    if totalLetters == 0 then return false end

    if tl == "ko" then
        local cjkKana = s.kana + s.hanzi
        local other = s.latin + s.otherLetters
        local foreign = cjkKana + other
        if cjkKana >= 1 then return s.hangul < foreign end
        return other >= 2 and s.hangul < foreign
    elseif tl == "en" then
        local nonEn = s.hangul + s.kana + s.hanzi + s.otherLetters
        return nonEn >= 1
    elseif tl == "ja" then
        if s.kana >= 1 and s.hangul == 0 and (s.latin + s.otherLetters) <= s.kana then
            return false
        end
        return s.hangul >= 1 or (s.latin + s.otherLetters) >= 2 or (s.hanzi >= 2 and s.kana == 0)
    elseif tl == "zh-CN" or tl == "zh-TW" then
        if s.hanzi >= 1 and s.hangul == 0 and s.kana == 0 and (s.latin + s.otherLetters) < s.hanzi then
            return false
        end
        return s.hangul >= 1 or s.kana >= 1 or (s.latin + s.otherLetters) >= 2
    end
    return totalLetters >= 2
end

function ChatTr.NeedsRoomTitleTranslationTo(cleanName, targetLang)
    if type(cleanName) ~= "string" or cleanName == "" then return false end
    local tl = targetLang or ChatTr.GetTargetLang()
    -- If room title already carries " / " multi-language segments (e.g. another Host's "원본 / EN / JA"),
    -- skip if any segment is already readable in targetLang!
    if cleanName:find(" / ", 1, true) then
        local pos = 1
        while pos <= #cleanName do
            local sep = cleanName:find(" / ", pos, true)
            local part = ChatTr.TrimSpaces(sep and cleanName:sub(pos, sep - 1) or cleanName:sub(pos))
            if part ~= "" then
                local ps = ChatTr.AnalyzeScript(part)
                if tl == "ko" and ps.hangul >= 1 then return false end
                if tl == "en" and ps.latin >= 3 and ps.hangul == 0 and ps.kana == 0 and ps.hanzi == 0 then return false end
                if tl == "ja" and (ps.kana >= 1 or (ps.hanzi >= 2 and ps.hangul == 0 and ps.latin == 0)) then return false end
                if (tl == "zh-CN" or tl == "zh-TW") and ps.hanzi >= 2 and ps.hangul == 0 and ps.kana == 0 then return false end
            end
            if not sep then break end
            pos = sep + 3
        end
    end
    return ChatTr.NeedsTranslationTo(cleanName, tl)
end

function ChatTr.CleanRoomSegment(str)
    local s = ChatTr.TrimSpaces(tostring(str or ""))
    s = s:gsub("[\r\n]+", " "):gsub("%s+", " ")
    return ChatTr.TrimSpaces(s)
end

function ChatTr.ResetHostRoomTr()
    ChatTr.room.hostBase = ""
    ChatTr.room.en = nil
    ChatTr.room.ja = nil
    ChatTr.room.enJob = nil
    ChatTr.room.jaJob = nil
    ChatTr.room.enDone = false
    ChatTr.room.jaDone = false
    ChatTr.room.dirty = false
end

function ChatTr.SyncHostRoomTranslation(base)
    if not Ctx or not Ctx.Config or tonumber(Ctx.Config.autoTranslateRoomTitle) == 0 then return end
    if type(base) ~= "string" or base == "" then return end
    if not M.HasNativeMultiTranslator() then return end

    local rm = ChatTr.room
    if rm.hostBase == base then return end

    rm.hostBase = base
    rm.en = nil
    rm.ja = nil
    rm.enJob = nil
    rm.jaJob = nil
    rm.enDone = false
    rm.jaDone = false
    rm.dirty = false

    local sc = ChatTr.AnalyzeScript(base)
    local total = sc.hangul + sc.kana + sc.hanzi + sc.latin + sc.otherLetters
    if total == 0 then
        rm.enDone = true
        rm.jaDone = true
        return
    end
    -- Skip translating into a language the base title is already written in
    if sc.hangul == 0 and sc.kana == 0 and sc.hanzi == 0 and sc.otherLetters == 0 then
        rm.enDone = true -- pure ASCII English -> only translate to Japanese
        if sc.latin < 2 then
            rm.jaDone = true
            return
        end
    elseif sc.kana >= 1 and sc.hangul == 0 and sc.latin < 3 then
        rm.jaDone = true -- already Japanese -> only translate to English
    end

    local now = os.clock()
    if not rm.enDone then
        local ok, jobId, _, outTxt = ChatTr.SubmitAsync(base, "en")
        jobId = ok and (tonumber(jobId) or -1) or -1
        if jobId == 0 then
            rm.en = ChatTr.CleanRoomSegment(outTxt)
            rm.enDone = true
            rm.dirty = true
        elseif jobId > 0 then
            rm.enJob = { id = jobId, submittedAt = now }
        else
            rm.enDone = true
        end
    end
    if not rm.jaDone then
        local ok, jobId, _, outTxt = ChatTr.SubmitAsync(base, "ja")
        jobId = ok and (tonumber(jobId) or -1) or -1
        if jobId == 0 then
            rm.ja = ChatTr.CleanRoomSegment(outTxt)
            rm.jaDone = true
            rm.dirty = true
        elseif jobId > 0 then
            rm.jaJob = { id = jobId, submittedAt = now }
        else
            rm.jaDone = true
        end
    end
end

-- Formats Host's own EOS room title in strict English -> Japanese order:
--   "원본 / EN / JA [1/4]" (omitting duplicate/empty parts and clamping safely to EOS 256B / 127 UTF-16 limits)
function ChatTr.FormatHostRoomTitleWithTr(base, countSuffix)
    countSuffix = countSuffix or ""
    if (not Ctx) or (not Ctx.Config) or tonumber(Ctx.Config.autoTranslateRoomTitle) == 0 then
        return base .. countSuffix
    end
    local rm = ChatTr.room
    if rm.hostBase ~= base then
        return base .. countSuffix
    end

    local en = ChatTr.CleanRoomSegment(rm.en)
    local ja = ChatTr.CleanRoomSegment(rm.ja)
    local baseLow = base:lower()
    if en == "" or en:lower() == baseLow then en = "" end
    if ja == "" or ja:lower() == baseLow or (en ~= "" and ja:lower() == en:lower()) then ja = "" end
    if en == "" and ja == "" then
        return base .. countSuffix
    end

    local maxBytes = 232 - #countSuffix
    local maxChars = 112 - ChatTr.CountUtf8Chars(countSuffix)
    local baseChars = ChatTr.CountUtf8Chars(base)
    local remBytes = maxBytes - #base
    local remChars = maxChars - baseChars

    -- Strict order: English first, Japanese second
    if en ~= "" and ja ~= "" then
        local full = base .. " / " .. en .. " / " .. ja
        if #full <= maxBytes and ChatTr.CountUtf8Chars(full) <= maxChars then
            return full .. countSuffix
        end
        local availB = remBytes - 6 -- two " / " separators
        local availC = remChars - 6
        if availB >= 24 and availC >= 12 then
            local enB = math.floor(availB * 0.5)
            local jaB = availB - enB
            local enC = math.floor(availC * 0.5)
            local jaC = availC - enC
            local enT = ChatTr.TruncateUtf8BytesAndChars(en, enB, enC)
            local jaT = ChatTr.TruncateUtf8BytesAndChars(ja, jaB, jaC)
            if enT ~= "" and jaT ~= "" then
                return base .. " / " .. enT .. " / " .. jaT .. countSuffix
            end
        end
        -- Fallback if tight budget: keep English first
        local enOnly = ChatTr.TruncateUtf8BytesAndChars(en, remBytes - 3, remChars - 3)
        if enOnly ~= "" then
            return base .. " / " .. enOnly .. countSuffix
        end
        return base .. countSuffix
    elseif en ~= "" then
        local enT = ChatTr.TruncateUtf8BytesAndChars(en, remBytes - 3, remChars - 3)
        if enT ~= "" then return base .. " / " .. enT .. countSuffix end
        return base .. countSuffix
    else
        local jaT = ChatTr.TruncateUtf8BytesAndChars(ja, remBytes - 3, remChars - 3)
        if jaT ~= "" then return base .. " / " .. jaT .. countSuffix end
        return base .. countSuffix
    end
end

function ChatTr.ApplyRoomWidgetText(widget, tb, rawText, translated, targetLang)
    if not Ctx.SafeIsValid(widget) or not Ctx.SafeIsValid(tb) then return end
    local trClean = ChatTr.CleanRoomSegment(translated)
    if trClean == "" then return end
    local cleanOrig = StripRoomCountTag(rawText)
    if trClean:lower() == cleanOrig:lower() then return end
    local trShort = ChatTr.TruncateUtf8(trClean, 44)
    local patched = rawText .. " [" .. trShort .. "]"
    pcall(function() tb:SetText(FText(patched)) end)
    ChatTr.room.entryPatched[widget:GetAddress()] = {
        origText = rawText,
        patchedText = patched,
        lang = targetLang,
    }
end

function ChatTr.ProcessOneRoomTextWidget(widget, tb, targetLang, now)
    if not Ctx.SafeIsValid(widget) or not Ctx.SafeIsValid(tb) then return end
    local addr = widget:GetAddress()
    local curText = ""
    pcall(function() curText = ChatTr.TrimSpaces(ToLuaStr(tb:GetText())) end)
    if curText == "" then return end

    local rec = ChatTr.room.entryPatched[addr]
    local rawText = curText
    if rec then
        if rec.patchedText == curText then
            if rec.lang == targetLang then return end
            -- Mod language changed -> restore original and re-translate!
            rawText = rec.origText
            pcall(function() tb:SetText(FText(rawText)) end)
            ChatTr.room.entryPatched[addr] = nil
        else
            ChatTr.room.entryPatched[addr] = nil
        end
    end

    -- Skip Host's own published room title
    if LastPublishedRoomTitle and rawText == LastPublishedRoomTitle then return end
    local cleanName = StripRoomCountTag(rawText)
    if cleanName == "" or cleanName == "SC2 Room" then return end
    if not ChatTr.NeedsRoomTitleTranslationTo(cleanName, targetLang) then return end

    local cacheKey = targetLang .. "\0" .. cleanName
    local cached = ChatTr.room.listCache[cacheKey]
    if cached ~= nil then
        if cached ~= "" then
            ChatTr.ApplyRoomWidgetText(widget, tb, rawText, cached, targetLang)
        end
        return
    end
    if ChatTr.room.listJobs[cacheKey] then return end

    local ok, jobId, srcLang, outTxt = ChatTr.SubmitAsync(cleanName, targetLang)
    jobId = ok and (tonumber(jobId) or -1) or -1
    if jobId == 0 then
        local tr = ChatTr.CleanRoomSegment(outTxt)
        if type(srcLang) == "string" and srcLang:sub(1, 2):lower() == targetLang:sub(1, 2):lower() then
            tr = ""
        end
        ChatTr.room.listCache[cacheKey] = tr
        if tr ~= "" then
            ChatTr.ApplyRoomWidgetText(widget, tb, rawText, tr, targetLang)
        end
    elseif jobId > 0 then
        ChatTr.room.listJobs[cacheKey] = {
            jobId = jobId,
            submittedAt = now,
            targetLang = targetLang,
            cleanName = cleanName,
        }
    end
end

function ChatTr.ScanAndTranslateRoomList(now, force)
    if not Ctx or not Ctx.Config or tonumber(Ctx.Config.autoTranslateRoomTitle) == 0 then return end
    if not M.HasNativeTranslator() then return end
    if (not force) and (now - ChatTr.room.lastScanAt) < 0.45 then return end
    if not IsLobbyWidgetOpen() then return end
    ChatTr.room.lastScanAt = now

    local targetLang = ChatTr.GetTargetLang()
    local seenAddrs = {}

    -- 1. Public & Password Room List rows (Widget_OnlinRoomData_C -> TextBlock_RoomName)
    pcall(function()
        local entries = FindAllOf("Widget_OnlinRoomData_C")
        if type(entries) == "table" then
            for _, entry in ipairs(entries) do
                if Ctx.SafeIsValid(entry) then
                    local fn = ""
                    pcall(function() fn = entry:GetFullName() end)
                    if type(fn) == "string" and (not fn:find("Default__", 1, true)) then
                        local vis = false
                        pcall(function() vis = (entry:IsVisible() == true) end)
                        if vis and Ctx.SafeIsValid(entry.TextBlock_RoomName) then
                            seenAddrs[entry:GetAddress()] = true
                            ChatTr.ProcessOneRoomTextWidget(entry, entry.TextBlock_RoomName, targetLang, now)
                        end
                    end
                end
            end
        end
    end)

    -- 2. Waiting Room header title for Guests viewing a foreign Host's room
    pcall(function()
        local sub = GetSessionSub()
        local isHostNow = Ctx.SafeIsValid(sub) and (sub:SC2_IsRoomHost() == true) or false
        if not isHostNow then
            local matchingList = FindAllOf("Widget_OnlineMatching_C")
            if type(matchingList) == "table" then
                for _, mw in ipairs(matchingList) do
                    if Ctx.SafeIsValid(mw) then
                        local fn = ""
                        pcall(function() fn = mw:GetFullName() end)
                        if type(fn) == "string" and (not fn:find("Default__", 1, true))
                            and mw:IsInViewport() == true and Ctx.SafeIsValid(mw.TextBlock_RoomName) then
                            seenAddrs[mw:GetAddress()] = true
                            ChatTr.ProcessOneRoomTextWidget(mw, mw.TextBlock_RoomName, targetLang, now)
                        end
                    end
                end
            end
        end
    end)

    -- Prune stale widget addresses
    for addr, _ in pairs(ChatTr.room.entryPatched) do
        if not seenAddrs[addr] then
            ChatTr.room.entryPatched[addr] = nil
        end
    end
end

function ChatTr.ReadHookTArrayElement(param, idx1)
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

function ChatTr.TryPatchBubbleWidget(bubble, origText, trText, badge)
    if not Ctx.SafeIsValid(bubble) then return false end
    local patched = false
    pcall(function()
        local cur = ToLuaStr(bubble.Text)
        if cur ~= "" and cur:find(origText, 1, true) and (not ChatTr.HasAnyTrBadge(cur)) then
            bubble.Text = FText(cur .. "\n" .. (badge or Ctx.T("[번역]")) .. " " .. trText)
            bubble:ResetText()
            patched = true
        end
    end)
    return patched
end

function ChatTr.PatchMatchingChatBubbles(origText, trText, badge)
    if origText == "" or trText == "" then return false end
    local anyPatched = false
    pcall(function()
        local sub = FindFirstOf("SC2TextChatSubsystem")
        if Ctx.SafeIsValid(sub) and sub.BubbleWidgets then
            local bw = sub.BubbleWidgets
            if type(bw) == "table" then
                for _, w in ipairs(bw) do
                    if ChatTr.TryPatchBubbleWidget(w, origText, trText, badge) then anyPatched = true end
                end
            else
                bw:ForEach(function(_, elem)
                    if ChatTr.TryPatchBubbleWidget(elem:get(), origText, trText, badge) then anyPatched = true end
                end)
            end
        end
    end)
    if not anyPatched then
        pcall(function()
            local allW = FindAllOf("Widget_Online_TextChat_DisplayOnWorld_C")
            if type(allW) == "table" then
                for _, w in ipairs(allW) do
                    if ChatTr.TryPatchBubbleWidget(w, origText, trText, badge) then anyPatched = true end
                end
            end
        end)
    end
    return anyPatched
end

function ChatTr.Deliver(speaker, origText, trText, srcLang, targetLang, now)
    trText = ChatTr.TrimSpaces(trText)
    if trText == "" or trText:lower() == origText:lower() then return end
    local tl2 = (targetLang or ChatTr.GetTargetLang()):sub(1, 2):lower()
    if type(srcLang) == "string" and srcLang ~= "" and srcLang:sub(1, 2):lower() == tl2 then
        -- Skip when detected source is already the target language (except zh-CN <-> zh-TW)
        if tl2 ~= "zh" or srcLang:lower() == (targetLang or ""):lower() then
            return
        end
    end

    local badge = Ctx.T("[번역]")
    local patched = ChatTr.PatchMatchingChatBubbles(origText, trText, badge)
    if not patched then
        ChatTr.pendingBubbles[#ChatTr.pendingBubbles + 1] = {
            origText = origText,
            ko = trText,
            badge = badge,
            expiresAt = now + 2.5,
        }
        DelayOnGameThread(150, function()
            pcall(ChatTr.PatchMatchingChatBubbles, origText, trText, badge)
        end)
    end

    local origShort = ChatTr.TruncateUtf8(origText, 26)
    ChatTr.recentChats[#ChatTr.recentChats + 1] = {
        time = now,
        speaker = speaker,
        orig = origText,
        origShort = origShort,
        ko = trText,
        lang = srcLang ~= "" and srcLang or "auto",
    }
    while #ChatTr.recentChats > 6 do
        table.remove(ChatTr.recentChats, 1)
    end

    Ctx.Notify(Ctx.T("[번역] %s: %s (%s)", speaker, trText, origShort), 0)
    Ctx.Log("MultiExpand: [ChatTR %s->%s] %s: '%s' -> '%s' (bubblePatched=%s)",
        srcLang ~= "" and srcLang or "auto", targetLang or "ko", speaker, origText, trText, tostring(patched))
end

function ChatTr.QueueIncoming(speakerName, freeText)
    if not Ctx or not Ctx.Config or Ctx.Config.autoTranslateChat == 0 then return end
    local text = ChatTr.TrimSpaces(freeText)
    if text == "" then return end
    local targetLang = ChatTr.GetTargetLang()
    if not ChatTr.NeedsTranslationTo(text, targetLang) then return end

    local now = os.clock()
    for k, ts in pairs(ChatTr.dedup) do
        if (now - ts) > 6.0 then ChatTr.dedup[k] = nil end
    end
    local dedupKey = speakerName .. "\0" .. targetLang .. "\0" .. text
    if ChatTr.dedup[dedupKey] and (now - ChatTr.dedup[dedupKey]) < 2.5 then
        return
    end
    ChatTr.dedup[dedupKey] = now

    if not M.HasNativeTranslator() then
        if not ChatTr.missingLogged then
            ChatTr.missingLogged = true
            Ctx.Log("MultiExpand: Chat auto-translation requires SC2_LobbyNative v110+ (restart game after DLL update)")
        end
        return
    end

    local ok, jobId, lang, trOut = ChatTr.SubmitAsync(text, targetLang)
    if not ok then
        Ctx.Log("MultiExpand: SC2Native_TranslateAsync error: %s", tostring(jobId))
        return
    end
    jobId = tonumber(jobId) or -1
    if jobId == 0 then
        ChatTr.Deliver(speakerName, text, tostring(trOut or ""), tostring(lang or ""), targetLang, now)
    elseif jobId > 0 then
        while #ChatTr.pendingJobs >= 16 do
            table.remove(ChatTr.pendingJobs, 1)
        end
        ChatTr.pendingJobs[#ChatTr.pendingJobs + 1] = {
            jobId = jobId,
            speaker = speakerName,
            origText = text,
            targetLang = targetLang,
            submittedAt = now,
        }
    end
end

PollChatTranslations = function(now)
    if not Ctx or not Ctx.Config then return end

    -- 1. Poll incoming foreign chat translations
    if Ctx.Config.autoTranslateChat ~= 0 then
        if #ChatTr.pendingJobs > 0 and M.HasNativeTranslator() then
            local idx = 1
            while idx <= #ChatTr.pendingJobs do
                local job = ChatTr.pendingJobs[idx]
                local ok, st, lang, trOut = pcall(SC2Native_PollTranslation, job.jobId)
                st = ok and (tonumber(st) or -1) or -1
                if st == 1 then
                    table.remove(ChatTr.pendingJobs, idx)
                    ChatTr.Deliver(job.speaker, job.origText, tostring(trOut or ""), tostring(lang or ""), job.targetLang, now)
                elseif st == -1 or (now - job.submittedAt) > 10.0 then
                    table.remove(ChatTr.pendingJobs, idx)
                else
                    idx = idx + 1
                end
            end
        end
        if #ChatTr.pendingBubbles > 0 then
            local idx = 1
            while idx <= #ChatTr.pendingBubbles do
                local entry = ChatTr.pendingBubbles[idx]
                if now > entry.expiresAt or ChatTr.PatchMatchingChatBubbles(entry.origText, entry.ko, entry.badge) then
                    table.remove(ChatTr.pendingBubbles, idx)
                else
                    idx = idx + 1
                end
            end
        end
    end

    -- 2. Poll Host's own room title EN / JA translations & push to EOS immediately when ready
    if tonumber(Ctx.Config.autoTranslateRoomTitle) ~= 0 and M.HasNativeTranslator() then
        local rm = ChatTr.room
        if rm.enJob then
            local ok, st, _, outTxt = pcall(SC2Native_PollTranslation, rm.enJob.id)
            st = ok and (tonumber(st) or -1) or -1
            if st == 1 then
                rm.en = ChatTr.CleanRoomSegment(outTxt)
                rm.enJob = nil
                rm.enDone = true
                rm.dirty = true
            elseif st == -1 or (now - rm.enJob.submittedAt) > 10.0 then
                rm.enJob = nil
                rm.enDone = true
            end
        end
        if rm.jaJob then
            local ok, st, _, outTxt = pcall(SC2Native_PollTranslation, rm.jaJob.id)
            st = ok and (tonumber(st) or -1) or -1
            if st == 1 then
                rm.ja = ChatTr.CleanRoomSegment(outTxt)
                rm.jaJob = nil
                rm.jaDone = true
                rm.dirty = true
            elseif st == -1 or (now - rm.jaJob.submittedAt) > 10.0 then
                rm.jaJob = nil
                rm.jaDone = true
            end
        end
        if rm.dirty and (now - LastHostCreateTime) >= 2.0 then
            local sub = GetSessionSub()
            if Ctx.SafeIsValid(sub) then
                local st = GetNativeLobbyStatus(sub)
                if (not st.inSession) or (not st.isHost) then
                    rm.dirty = false
                elseif SyncLobbyRoomTitle(sub, now, true) then
                    rm.dirty = false
                end
            else
                rm.dirty = false
            end
        end

        -- 3. Poll Room List foreign title translations
        local anyListCompleted = false
        for cacheKey, job in pairs(rm.listJobs) do
            local ok, st, srcLang, outTxt = pcall(SC2Native_PollTranslation, job.jobId)
            st = ok and (tonumber(st) or -1) or -1
            if st == 1 then
                local tr = ChatTr.CleanRoomSegment(outTxt)
                if type(srcLang) == "string" and srcLang ~= ""
                    and srcLang:sub(1, 2):lower() == job.targetLang:sub(1, 2):lower()
                    and (job.targetLang:sub(1, 2):lower() ~= "zh" or srcLang:lower() == job.targetLang:lower()) then
                    tr = ""
                end
                rm.listCache[cacheKey] = tr
                rm.listJobs[cacheKey] = nil
                anyListCompleted = true
            elseif st == -1 or (now - job.submittedAt) > 10.0 then
                rm.listJobs[cacheKey] = nil
            end
        end
        if anyListCompleted then
            ChatTr.ScanAndTranslateRoomList(now, true)
        elseif IsLobbyWidgetOpen() then
            ChatTr.ScanAndTranslateRoomList(now, false)
        end
    end
end

function ChatTr.OnSC2CallIntercept(sourceTag, selfP, FunctionNameP, ObjectArgsP, TextArgsP)
    if not Ctx or not Ctx.Config or Ctx.Config.autoTranslateChat == 0 then return end
    local fnName = ToLuaStr(FunctionNameP)
    if fnName ~= "SC2_TextChat" then return end

    -- TextArgs layout (verified PackTextChatArgs @ 0x4d1d470):
    -- [1]=LineKey, [2]=ItemKey, [3]=SuffixKey, [4]=FreeText, [5]=Reach, [6]=bNobodyHeard, [7]=flag
    -- Preset quick-chats have FreeText == "" and are already localized by SC2 StringTable_OnlineTextChat!
    local freeText = ToLuaStr(ChatTr.ReadHookTArrayElement(TextArgsP, 4))
    if freeText == "" then return end

    local speakerPs = ChatTr.ReadHookTArrayElement(ObjectArgsP, 1)
    if (not Ctx.SafeIsValid(speakerPs)) and sourceTag == "Server" and selfP then
        pcall(function()
            local pc = selfP:get()
            if Ctx.SafeIsValid(pc) then speakerPs = pc.PlayerState end
        end)
    end

    -- Skip local player's own outgoing messages (incoming auto-translation ONLY)
    local localPC = select(1, GetAllControllers())
    local localPsAddr = 0
    if Ctx.SafeIsValid(localPC) and Ctx.SafeIsValid(localPC.PlayerState) then
        pcall(function() localPsAddr = localPC.PlayerState:GetAddress() end)
    end
    local speakerPsAddr = 0
    if Ctx.SafeIsValid(speakerPs) then
        pcall(function() speakerPsAddr = speakerPs:GetAddress() end)
    end
    if localPsAddr ~= 0 and speakerPsAddr ~= 0 and speakerPsAddr == localPsAddr then
        return
    end

    local speakerName = Ctx.T("플레이어")
    if Ctx.SafeIsValid(speakerPs) then
        pcall(function()
            local n = ToLuaStr(speakerPs:GetPlayerName())
            if n ~= "" then speakerName = n end
        end)
    end
    ChatTr.QueueIncoming(speakerName, freeText)
end

function M.GetWaitingRoomSnapshot()
    local sub = GetSessionSub()
    local st = GetNativeLobbyStatus(sub)
    local waitingCnt, eosMemCnt = 0, 0
    if Ctx.SafeIsValid(sub) and st.inSession then
        waitingCnt, eosMemCnt = PeekWaitingGuestCount(sub, st)
    end
    local players = M.GetMultiplayerPlayerCaltas()
    local _, remotes = GetAllControllers()
    local serverCnt = math.max(#players, 1 + #remotes)
    local eosNames = Ctx.SafeIsValid(sub) and GetRoomMemberNameList(sub) or {}
    local gi = Ctx.GetGameInstance()
    local isMulti = Ctx.SafeIsValid(gi) and Ctx.IsMultiplayer(gi) or false
    local curLvl = Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or 0) or 0
    local isInStage = curLvl >= 4
    local gs = Ctx.GetGameState()
    local collectedMag, totalMag, stageTimer, isGoal = 0, 0, 0.0, false
    if Ctx.SafeIsValid(gs) then
        pcall(function() collectedMag = tonumber(gs.MagatamaAmounts) or 0 end)
        pcall(function() stageTimer = tonumber(gs.StageTimer) or 0.0 end)
        pcall(function() isGoal = (gs.IsGoal == true) end)
    end
    if isInStage then
        pcall(function()
            local mgm = FindFirstOf("BP_MapGenerateManager_C")
            if Ctx.SafeIsValid(mgm) then
                totalMag = tonumber(mgm.SpawnedMagatamaAmount) or 0
            end
        end)
    end
    local aliveCnt, deadCnt = 0, 0
    for _, p in ipairs(players) do
        if p.isAlive then aliveCnt = aliveCnt + 1 else deadCnt = deadCnt + 1 end
    end
    local banCnt, banNames = M.GetBlacklistSummary()
    return {
        isMulti = isMulti,
        currentLevel = curLvl,
        stageName = Ctx.StageName(curLvl),
        isInStage = isInStage,
        stageCollectedMagatamas = collectedMag,
        stageTotalMagatamas = totalMag,
        stageTimer = stageTimer,
        isGoal = isGoal,
        aliveCount = aliveCnt,
        deadCount = deadCnt,
        lateJoinLocked = LateJoinLocked == true,
        lobbyFullClosed = VerCompat.lobbyFullClosed == true,
        lateJoinSpawnMode = LJ.GetSpawnMode(),
        lateJoinSpawnModeLabel = LJ.GetSpawnModeLabel(),
        allowVersionMismatch = M.IsVersionMismatchAllowed(),
        versionMismatchCount = VerCompat.totalCount or 0,
        blacklistCount = banCnt,
        blacklistNames = banNames,
        nativeVer = M.GetNativeVersion(),
        lobbyState = LobbyReopenState,
        inLobby = st.inSession,
        sessionState = st.sessionState,
        isHost = st.isHost,
        isWaiting = st.bWaiting,
        isLobbyUiOpen = IsLobbyWidgetOpen(),
        roomTitle = LastPublishedRoomTitle or (SavedHostLobbyArgs and SavedHostLobbyArgs.roomName) or "-",
        maxLobbyPlayers = M.GetConfiguredMaxLobbyPlayers(),
        waitingCount = waitingCnt,
        eosMemberCount = math.max(eosMemCnt, st.memberCount),
        openPublicSlots = st.openPublic,
        serverPlayerCount = serverCnt,
        eosMemberIds = st.memberIdsStr,
        eosMembers = eosNames,
        players = players,
    }
end

PublicLobbyStats = {
    searchKind              = "public",  -- "public" | "password"
    searching               = false,
    searchingSince          = 0,
    userSearchCooldownUntil = 0,         -- blocks background All-Lobbies EOS query right after user clicks Search/Refresh
    collisionGuardUntil     = 0,         -- armed when user clicks Refresh while All-Lobbies EOS query is already in flight
    lastCollisionRetryAt    = 0,
    hasData                 = false,
    isAllModes              = false,     -- true when populated by SC2_LobbyNative v113+ All-Lobbies query
    nativeQueryActive       = false,
    nativeQueryNotify       = false,
    lastNativeQueryAt       = 0,
    roomCount         = 0,         -- public waiting rooms (legacy/fallback)
    totalPlayers      = 0,         -- total players across queried scope
    totalMaxSlots     = 0,
    openRooms         = 0,
    openSlots         = 0,
    fullRooms         = 0,
    -- Full EOS breakdown (SC2_LobbyNative v113+)
    totalRooms        = 0,
    pubWaitRooms      = 0,
    pubWaitPlayers    = 0,
    pubPlayRooms      = 0,
    pubPlayPlayers    = 0,
    privWaitRooms     = 0,
    privWaitPlayers   = 0,
    privPlayRooms     = 0,
    privPlayPlayers   = 0,
    playingRooms      = 0,
    playingPlayers    = 0,
    privateRooms      = 0,
    privatePlayers    = 0,
    updatedAt         = 0,
}

function PublicLobbyStats.FindPublicRoomScrollBox()
    local foundScroll, isSearchingUi, isListVis = nil, false, false
    pcall(function()
        local list = FindAllOf("Widget_OnlineMatching_C")
        if type(list) ~= "table" then return end
        for _, mw in ipairs(list) do
            if Ctx.SafeIsValid(mw) then
                local fn = ""
                pcall(function() fn = mw:GetFullName() end)
                if type(fn) == "string" and (not fn:find("Default__", 1, true)) and mw:IsInViewport() == true then
                    -- Verify WidgetSwitcher_86 is ACTUALLY on CanvasPanel_FindRoom (index 2)!
                    -- ScrollBox_FindRoom_List:IsVisible() stays true even on StartMenu / CreateRoom / Password pages!
                    local sw = mw.WidgetSwitcher_86
                    local findPanel = mw.CanvasPanel_FindRoom
                    local isFindPage = false
                    if Ctx.SafeIsValid(sw) then
                        pcall(function()
                            if Ctx.SafeIsValid(findPanel) and sw.GetActiveWidget then
                                local act = sw:GetActiveWidget()
                                if Ctx.SafeIsValid(act) and act:GetAddress() == findPanel:GetAddress() then
                                    isFindPage = true
                                end
                            elseif sw.GetActiveWidgetIndex then
                                isFindPage = (tonumber(sw:GetActiveWidgetIndex()) == 2)
                            end
                        end)
                    end
                    if isFindPage then
                        local sb = mw.ScrollBox_FindRoom_List
                        local th = mw.CircularThrobber_RoomSurching
                        local thVis = false
                        if Ctx.SafeIsValid(th) then
                            pcall(function()
                                if th.GetVisibility then
                                    local v = tonumber(th:GetVisibility())
                                    thVis = (v == 0 or v == 3 or v == 4) -- Visible / HitTestInvisible / SelfHitTestInvisible
                                else
                                    thVis = (th:IsVisible() == true)
                                end
                            end)
                        end
                        foundScroll = sb
                        isSearchingUi = thVis
                        isListVis = true
                        return
                    end
                end
            end
        end
    end)
    return foundScroll, isSearchingUi, isListVis
end

function PublicLobbyStats.StartNativeAllQuery(forceNotify)
    if type(SC2Native_StartAllLobbiesQuery) ~= "function" then return false end
    if M.GetNativeVersion() < 113 then return false end
    local now = os.clock()
    -- Never collide with an active/recent vanilla EOS room-list search (FOnlineSessionEOS shares one CurrentSessionSearch!)
    if (not forceNotify) and now < (PublicLobbyStats.userSearchCooldownUntil or 0) then return false end
    if PublicLobbyStats.searchKind == "password" and (not forceNotify) then return false end
    local sub = GetSessionSub()
    if not Ctx.SafeIsValid(sub) then return false end
    local loggedIn = false
    pcall(function() loggedIn = (sub:SC2_IsLoggedInEOS() == true) end)
    if not loggedIn then return false end
    local _, thVis, isListVis = PublicLobbyStats.FindPublicRoomScrollBox()
    if isListVis and thVis then return false end

    local ok, res = pcall(SC2Native_StartAllLobbiesQuery, sub:GetAddress())
    if ok and (res == 1 or res == 2) then
        PublicLobbyStats.nativeQueryActive = true
        if forceNotify then PublicLobbyStats.nativeQueryNotify = true end
        PublicLobbyStats.lastNativeQueryAt = now
        return true
    end
    return false
end

function PublicLobbyStats.PollNativeAllQuery(now)
    -- Safety timeout so searching can never stick permanently if HandleLobbiesFound was missed
    if PublicLobbyStats.searching and PublicLobbyStats.searchingSince > 0 and (now - PublicLobbyStats.searchingSince) >= 7.0 then
        local _, thVis = PublicLobbyStats.FindPublicRoomScrollBox()
        if not thVis then
            PublicLobbyStats.searching = false
        end
    end
    if not PublicLobbyStats.nativeQueryActive then return end
    if type(SC2Native_PollAllLobbiesQuery) ~= "function" then
        PublicLobbyStats.nativeQueryActive = false
        PublicLobbyStats.searching = false
        return
    end
    local ok, st, pwR, pwP, poR, poS, ppR, ppP, prwR, prwP, prpR, prpP = pcall(SC2Native_PollAllLobbiesQuery)
    if not ok then
        PublicLobbyStats.nativeQueryActive = false
        PublicLobbyStats.searching = false
        return
    end
    if st == 1 then return end -- still pending
    PublicLobbyStats.nativeQueryActive = false
    PublicLobbyStats.searching = false
    local wantNotify = PublicLobbyStats.nativeQueryNotify
    PublicLobbyStats.nativeQueryNotify = false
    if st ~= 2 then
        if wantNotify and PublicLobbyStats.hasData then
            local r = PublicLobbyStats.roomCount or 0
            local p = PublicLobbyStats.pubWaitPlayers or 0
            local o = PublicLobbyStats.openRooms or 0
            if r > 0 then
                Ctx.Notify(Ctx.T("공개 방 %d개 · 총 %d명 참여 중 (입장 가능 %d개)", r, p, o), 0)
            else
                Ctx.Notify(Ctx.T("현재 열린 공개 방 없음 (0명)"), 0)
            end
        end
        return
    end

    pwR  = tonumber(pwR)  or 0
    pwP  = tonumber(pwP)  or 0
    poR  = tonumber(poR)  or 0
    poS  = tonumber(poS)  or 0
    ppR  = tonumber(ppR)  or 0
    ppP  = tonumber(ppP)  or 0
    prwR = tonumber(prwR) or 0
    prwP = tonumber(prwP) or 0
    prpR = tonumber(prpR) or 0
    prpP = tonumber(prpP) or 0

    local privR = prwR + prpR
    local privP = prwP + prpP
    local playR = ppR + prpR
    local playP = ppP + prpP
    local totR  = pwR + ppR + privR
    local totP  = pwP + ppP + privP

    PublicLobbyStats.searching       = false
    PublicLobbyStats.hasData         = true
    PublicLobbyStats.isAllModes      = true
    PublicLobbyStats.roomCount       = pwR
    PublicLobbyStats.openRooms       = poR
    PublicLobbyStats.openSlots       = poS
    PublicLobbyStats.fullRooms       = math.max(0, pwR - poR)
    PublicLobbyStats.pubWaitRooms    = pwR
    PublicLobbyStats.pubWaitPlayers  = pwP
    PublicLobbyStats.pubPlayRooms    = ppR
    PublicLobbyStats.pubPlayPlayers  = ppP
    PublicLobbyStats.privWaitRooms   = prwR
    PublicLobbyStats.privWaitPlayers = prwP
    PublicLobbyStats.privPlayRooms   = prpR
    PublicLobbyStats.privPlayPlayers = prpP
    PublicLobbyStats.playingRooms    = playR
    PublicLobbyStats.playingPlayers  = playP
    PublicLobbyStats.privateRooms    = privR
    PublicLobbyStats.privatePlayers  = privP
    PublicLobbyStats.totalRooms      = totR
    PublicLobbyStats.totalPlayers    = totP
    PublicLobbyStats.updatedAt       = now

    Ctx.Log("MultiExpand: All EOS lobbies -> total=%d rooms/%d players (pubWait=%d/%d, pubPlay=%d/%d, priv=%d/%d)",
        totR, totP, pwR, pwP, ppR, ppP, privR, privP)
    if wantNotify then
        if totR > 0 then
            Ctx.Notify(Ctx.T("전체 멀티 %d방 · %d명 (공개대기 %d방·%d명 | 플레이중 %d방·%d명 | 비공개 %d방·%d명)",
                totR, totP, pwR, pwP, ppR, ppP, privR, privP), 0)
        else
            Ctx.Notify(Ctx.T("현재 열린 멀티 방 없음 (0명)"), 0)
        end
    end
end

function PublicLobbyStats.ApplyCounts(rooms, players, maxSlots, openR, openS, fullR, notify)
    local hasNativeAll = (type(SC2Native_StartAllLobbiesQuery) == "function") and (M.GetNativeVersion() >= 113)
    PublicLobbyStats.searching     = false
    PublicLobbyStats.hasData       = true
    PublicLobbyStats.roomCount     = rooms
    PublicLobbyStats.openRooms     = openR
    PublicLobbyStats.openSlots     = openS
    PublicLobbyStats.fullRooms     = fullR
    PublicLobbyStats.pubWaitRooms  = rooms
    PublicLobbyStats.pubWaitPlayers = players
    if not PublicLobbyStats.isAllModes then
        PublicLobbyStats.totalRooms    = rooms
        PublicLobbyStats.totalPlayers  = players
        PublicLobbyStats.totalMaxSlots = maxSlots
    end
    PublicLobbyStats.updatedAt     = os.clock()
    Ctx.Log("MultiExpand: Public EOS lobby scan -> rooms=%d, players=%d/%d (open=%d, full=%d)",
        rooms, players, maxSlots, openR, fullR)

    if hasNativeAll then
        local nowA = os.clock()
        local freshAll = PublicLobbyStats.isAllModes and ((nowA - (PublicLobbyStats.lastNativeQueryAt or 0)) < 20.0)
        if freshAll then
            if notify then
                if (PublicLobbyStats.totalRooms or 0) > 0 then
                    Ctx.Notify(Ctx.T("전체 멀티 %d방 · %d명 (공개대기 %d방·%d명 | 플레이중 %d방·%d명 | 비공개 %d방·%d명)",
                        PublicLobbyStats.totalRooms, PublicLobbyStats.totalPlayers,
                        PublicLobbyStats.pubWaitRooms, PublicLobbyStats.pubWaitPlayers,
                        PublicLobbyStats.playingRooms, PublicLobbyStats.playingPlayers,
                        PublicLobbyStats.privateRooms, PublicLobbyStats.privatePlayers), 0)
                else
                    Ctx.Notify(Ctx.T("현재 열린 멀티 방 없음 (0명)"), 0)
                end
            end
        else
            -- Wait 1800ms after vanilla search finishes (aborts if user clicks Refresh/Password meanwhile) so EOS CurrentSessionSearch never collides!
            local reqAt = nowA
            DelayOnGameThread(1800, function()
                if (PublicLobbyStats.searchingSince or 0) > reqAt then return end
                if PublicLobbyStats.searchKind == "password" then return end
                local ok = PublicLobbyStats.StartNativeAllQuery(notify)
                if (not ok) and notify then
                    if rooms > 0 then
                        Ctx.Notify(Ctx.T("공개 방 %d개 · 총 %d명 참여 중 (입장 가능 %d개)", rooms, players, openR), 0)
                    else
                        Ctx.Notify(Ctx.T("현재 열린 공개 방 없음 (0명)"), 0)
                    end
                end
            end)
        end
    elseif notify then
        if rooms > 0 then
            Ctx.Notify(Ctx.T("공개 방 %d개 · 총 %d명 참여 중 (입장 가능 %d개)", rooms, players, openR), 0)
        else
            Ctx.Notify(Ctx.T("현재 열린 공개 방 없음 (0명)"), 0)
        end
    end
end

function PublicLobbyStats.ScanScrollBoxRows(sb, notify)
    if not Ctx.SafeIsValid(sb) then return false end
    local rooms, players, maxSlots, openR, openS, fullR = 0, 0, 0, 0, 0, 0
    local ok = pcall(function()
        local cnt = sb.GetChildrenCount and (tonumber(sb:GetChildrenCount()) or 0) or 0
        for i = 0, cnt - 1 do
            local child = sb:GetChildAt(i)
            if Ctx.SafeIsValid(child) and Ctx.SafeIsValid(child.TextBlock_RoomPopuration) then
                local popTxt = ToLuaStr(child.TextBlock_RoomPopuration:GetText())
                local nStr, mStr = popTxt:match("(%d+)%s*/%s*(%d+)")
                if nStr and mStr then
                    local n = math.max(0, tonumber(nStr) or 0)
                    local m = math.max(n, tonumber(mStr) or 4)
                    rooms = rooms + 1
                    players = players + n
                    maxSlots = maxSlots + m
                    if n < m then
                        openR = openR + 1
                        openS = openS + (m - n)
                    else
                        fullR = fullR + 1
                    end
                end
            end
        end
    end)
    if not ok then return false end
    PublicLobbyStats.ApplyCounts(rooms, players, maxSlots, openR, openS, fullR, notify)
    return true
end

function PublicLobbyStats.OnLobbiesFound(selfWidget, bSuccessP, LobbiesP)
    local bOk = false
    pcall(function() bOk = (bSuccessP and bSuccessP:get() == true) end)
    if PublicLobbyStats.searchKind == "password" then
        return
    end
    if not bOk then
        PublicLobbyStats.searching = false
        return
    end
    local rooms, players, maxSlots, openR, openS, fullR = 0, 0, 0, 0, 0, 0
    local pwLeaked = 0
    local parsedStruct = false
    pcall(function()
        local arr = LobbiesP and LobbiesP:get() or nil
        if not arr then return end
        local function visit(elem)
            if not elem then return end
            local info = elem
            pcall(function()
                if type(elem) == "userdata" and elem.get then info = elem:get() end
            end)
            if not info then return end
            local hasPw = false
            local n, m = nil, nil
            pcall(function()
                hasPw = (info.bHasPassword == true)
                n = tonumber(info.NumPlayers)
                m = tonumber(info.MaxPlayers)
            end)
            if n ~= nil then
                parsedStruct = true
                if hasPw then
                    pwLeaked = pwLeaked + 1
                else
                    n = math.max(0, n)
                    m = math.max(n, m or 4)
                    rooms = rooms + 1
                    players = players + n
                    maxSlots = maxSlots + m
                    if n < m then
                        openR = openR + 1
                        openS = openS + (m - n)
                    else
                        fullR = fullR + 1
                    end
                end
            end
        end
        if type(arr) == "table" then
            for _, v in ipairs(arr) do visit(v) end
        elseif arr.ForEach then
            arr:ForEach(function(_, elem) visit(elem) end)
        end
    end)

    -- Detect EOS CurrentSessionSearch collision (unfiltered All-Lobbies query spilled Playing/Private rooms into public list!)
    -- Automatically re-runs a clean vanilla OnClick_Refresh once All-Lobbies drains so leaked rooms vanish immediately.
    local now = os.clock()
    local wasCollided = (pwLeaked > 0) or (now < (PublicLobbyStats.collisionGuardUntil or 0))
    if wasCollided and ((now - (PublicLobbyStats.lastCollisionRetryAt or 0)) >= 4.0) then
        PublicLobbyStats.lastCollisionRetryAt = now
        PublicLobbyStats.collisionGuardUntil = 0
        PublicLobbyStats.userSearchCooldownUntil = now + 4.5
        Ctx.Log("MultiExpand: Caught unfiltered EOS lobby spill in public list (pwLeaked=%d, total=%d) -> auto-refreshing clean list!",
            pwLeaked, rooms + pwLeaked)
        local wRef = selfWidget
        local function tryCleanRefresh(attempt)
            if PublicLobbyStats.searchKind == "password" then return end
            if PublicLobbyStats.nativeQueryActive and attempt < 5 then
                DelayOnGameThread(500, function() tryCleanRefresh(attempt + 1) end)
                return
            end
            if Ctx.SafeIsValid(wRef) and wRef.OnClick_Refresh then
                pcall(function() wRef:OnClick_Refresh() end)
            else
                local lw = FindFirstOf("SC2LobbyWidget")
                if Ctx.SafeIsValid(lw) and lw.OnClick_Refresh then
                    pcall(function() lw:OnClick_Refresh() end)
                end
            end
        end
        DelayOnGameThread(750, function() tryCleanRefresh(0) end)
        return
    end
    PublicLobbyStats.collisionGuardUntil = 0

    if parsedStruct then
        PublicLobbyStats.ApplyCounts(rooms, players, maxSlots, openR, openS, fullR, true)
    else
        -- Empty result OR struct-array fallback: read populated ScrollBox_FindRoom_List children after UMG builds rows
        DelayOnGameThread(180, function()
            local sb = select(1, PublicLobbyStats.FindPublicRoomScrollBox())
            if Ctx.SafeIsValid(sb) then
                PublicLobbyStats.ScanScrollBoxRows(sb, true)
            else
                PublicLobbyStats.ApplyCounts(0, 0, 0, 0, 0, 0, true)
            end
        end)
    end
end

function M.RequestAllLobbiesRefresh()
    return PublicLobbyStats.StartNativeAllQuery(true)
end

function M.GetPublicLobbySummary()
    local sb, thVis, isListVis = PublicLobbyStats.FindPublicRoomScrollBox()
    local now = os.clock()
    if PublicLobbyStats.searching and PublicLobbyStats.searchingSince > 0 and (now - PublicLobbyStats.searchingSince) >= 7.0 and (not thVis) then
        PublicLobbyStats.searching = false
    end
    if isListVis and (not thVis) then
        if (not PublicLobbyStats.hasData) and Ctx.SafeIsValid(sb) then
            PublicLobbyStats.ScanScrollBoxRows(sb, false)
        elseif (not PublicLobbyStats.isAllModes) and (not PublicLobbyStats.nativeQueryActive)
            and (now >= (PublicLobbyStats.userSearchCooldownUntil or 0))
            and (now - (PublicLobbyStats.lastNativeQueryAt or 0)) >= 20.0 then
            PublicLobbyStats.StartNativeAllQuery(false)
        end
    end
    local ageSec = PublicLobbyStats.hasData and math.max(0, now - (PublicLobbyStats.updatedAt or now)) or -1
    return {
        hasData             = PublicLobbyStats.hasData == true,
        isAllModes          = PublicLobbyStats.isAllModes == true,
        searching           = (PublicLobbyStats.searching == true) or (thVis == true) or (PublicLobbyStats.nativeQueryActive == true),
        nativeQueryActive   = PublicLobbyStats.nativeQueryActive == true,
        isPublicListVisible = isListVis == true,
        roomCount           = PublicLobbyStats.roomCount or 0,
        totalRooms          = PublicLobbyStats.totalRooms or 0,
        totalPlayers        = PublicLobbyStats.totalPlayers or 0,
        totalMaxSlots       = PublicLobbyStats.totalMaxSlots or 0,
        openRooms           = PublicLobbyStats.openRooms or 0,
        openSlots           = PublicLobbyStats.openSlots or 0,
        fullRooms           = PublicLobbyStats.fullRooms or 0,
        pubWaitRooms        = PublicLobbyStats.pubWaitRooms or 0,
        pubWaitPlayers      = PublicLobbyStats.pubWaitPlayers or 0,
        pubPlayRooms        = PublicLobbyStats.pubPlayRooms or 0,
        pubPlayPlayers      = PublicLobbyStats.pubPlayPlayers or 0,
        privWaitRooms       = PublicLobbyStats.privWaitRooms or 0,
        privWaitPlayers     = PublicLobbyStats.privWaitPlayers or 0,
        privPlayRooms       = PublicLobbyStats.privPlayRooms or 0,
        privPlayPlayers     = PublicLobbyStats.privPlayPlayers or 0,
        playingRooms        = PublicLobbyStats.playingRooms or 0,
        playingPlayers      = PublicLobbyStats.playingPlayers or 0,
        privateRooms        = PublicLobbyStats.privateRooms or 0,
        privatePlayers      = PublicLobbyStats.privatePlayers or 0,
        updatedAt           = PublicLobbyStats.updatedAt or 0,
        ageSec              = ageSec,
    }
end

function M.GetDebugSnapshot()
    local sub = GetSessionSub()
    local st = GetNativeLobbyStatus(sub)
    local waitingCnt, eosMemCnt = 0, 0
    if Ctx.SafeIsValid(sub) and st.inSession then
        waitingCnt, eosMemCnt = PeekWaitingGuestCount(sub, st)
    end
    local eosNames = Ctx.SafeIsValid(sub) and GetRoomMemberNameList(sub) or {}
    local players = M.GetMultiplayerPlayerCaltas()
    local _, hostLoc = GetHostPawnAndTransform()
    local _, remotes = GetAllControllers()
    local remoteList = {}
    local lateCnt = 0
    for _ in pairs(LateJoinTracked) do lateCnt = lateCnt + 1 end
    for _, pc in ipairs(remotes) do
        local p = GetPCPawn(pc)
        local pLoc = GetActorLoc(p)
        local dist = (hostLoc and pLoc) and Dist2D(hostLoc, pLoc) or -1
        local zVal = pLoc and pLoc.Z or 0
        local isVoid = (hostLoc and pLoc and (pLoc.Z < hostLoc.Z - 450.0)) and true or false
        remoteList[#remoteList + 1] = {
            name = GetPCName(pc),
            hasPawn = Ctx.SafeIsValid(p),
            dist = dist,
            z = zVal,
            isVoid = isVoid,
            isLate = LateJoinTracked[pc:GetAddress()] ~= nil,
        }
    end
    local nativeVer = M.GetNativeVersion()
    local gi = Ctx.GetGameInstance()
    local banCnt, banNames = M.GetBlacklistSummary()
    return {
        nativeVer = nativeVer,
        customExportFixed = NativeCustomExportFixed == true,
        customExportSites = NativeCustomExportSites,
        lobbyState = LobbyReopenState,
        inLobby = st.inSession,
        sessionState = st.sessionState,
        isHost = st.isHost,
        isWaiting = st.bWaiting,
        lateJoinLocked = LateJoinLocked == true,
        lobbyFullClosed = VerCompat.lobbyFullClosed == true,
        lateJoinSpawnMode = LJ.GetSpawnMode(),
        lateJoinSpawnModeLabel = LJ.GetSpawnModeLabel(),
        allowVersionMismatch = M.IsVersionMismatchAllowed(),
        versionMismatchCount = VerCompat.totalCount or 0,
        blacklistCount = banCnt,
        blacklistNames = banNames,
        roomTitle = LastPublishedRoomTitle or (SavedHostLobbyArgs and SavedHostLobbyArgs.roomName) or "-",
        maxLobbyPlayers = M.GetConfiguredMaxLobbyPlayers(),
        waitingCount = waitingCnt,
        eosMemberCount = math.max(eosMemCnt, st.memberCount, #eosNames),
        openPublicSlots = st.openPublic,
        serverPlayerCount = math.max(#players, 1 + #remotes),
        eosMemberIds = st.memberIdsStr,
        eosMembers = eosNames,
        players = players,
        netSeed = M.GetMapSeedDebugInfo(gi),
        activeStageSync = ActiveStageSync and {
            loadLevel = ActiveStageSync.loadLevel,
            difficulty = ActiveStageSync.difficulty,
            gameMode = ActiveStageSync.gameMode,
            flags = ActiveStageSync.flags or 0,
            mapSeed = ActiveStageSync.mapSeed or 0,
            cgLen = #(ActiveStageSync.customgameText or ""),
        } or nil,
        lateJoinCount = lateCnt,
        remotes = remoteList,
    }
end

function M.HostGatherAndUnstuckAll()
    local gi = Ctx.GetGameInstance()
    if Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or 0) == Ctx.LEVEL_TITLE then
        Ctx.Notify(Ctx.T("거점 또는 스테이지 안에서만 팀원 소집·끼임 탈출(F5)을 사용할 수 있습니다."), 0)
        return
    end
    if not Ctx.IsRoomHost() then
        Ctx.Notify(Ctx.T("호스트만 팀원 안전 소집·끼임 탈출(F5)을 사용할 수 있습니다."), 0)
        return
    end
    local hostPawn, hostLoc, hostRot = GetHostPawnAndTransform()
    if not hostLoc then return end
    local _, _, startLoc, startRot = GetSafeStageAnchor()
    local gatherAnchor = hostLoc
    local gatherRot = hostRot
    if IsPawnHiding(hostPawn) and startLoc then
        gatherAnchor = startLoc
        gatherRot = startRot
    end
    local _, remotes = GetAllControllers()
    if #remotes == 0 then
        ApplyPlayerPairNoBlock()
        Ctx.Notify(Ctx.T("소집할 원격 팀원이 없습니다."), 0)
        return
    end
    local occupied = { gatherAnchor }
    local moved = 0
    for _, pc in ipairs(remotes) do
        local pcAddr = pc:GetAddress()
        if not LJ.IsSpectatorPc(pc) then
        local p = EnsureRemoteGuestHasPawn(pc, true)
        if Ctx.SafeIsValid(p) then
            if IsPawnHiding(p) then
                local hideLib = GetHideBattleLib()
                if hideLib then
                    pcall(function() hideLib:SC2_LeaveHideForWarp(p) end)
                end
            end
            local lj = LateJoinTracked[pcAddr]
            local stillLoadingMap = ActiveStageSync and lj and (lj.releasedGate ~= true) and ((os.clock() - (lj.sentTime or lj.joinTime or 0)) < 35.0)
            if stillLoadingMap and startLoc then
                -- Guest is still generating corridors -> pin to static Start Room instead of ungenerated Host corridor!
                if PinLoadingGuestToStartRoom(pc, startLoc, startRot) then
                    moved = moved + 1
                end
            else
                local safeLoc = FindSafeSpotAroundAnchors(p, { gatherAnchor }, occupied, 180.0)
                if safeLoc and SafeSetPlayerLoc(p, safeLoc, gatherRot) then
                    occupied[#occupied + 1] = safeLoc
                    moved = moved + 1
                end
            end
            -- Also release any stuck SC2LoadingGate ("Loading.<seed>" / "Loading.0") on remote guest!
            pcall(function()
                local lastKey = LastLoadingGateKeyByAddr[pcAddr]
                if lastKey ~= nil then
                    if type(lastKey) == "string" then
                        pc:ClientSC2StoryRelease(FName(lastKey))
                    else
                        pc:ClientSC2StoryRelease(lastKey)
                    end
                end
                pc:ClientSC2StoryRelease(FName("Loading.0"))
                local seed = ActiveStageSync and tonumber(ActiveStageSync.mapSeed) or 0
                if (not seed or seed == 0) then
                    local giNow = Ctx.GetGameInstance()
                    local hasNet, netSeed = GetHostMultiplayerMapSeedState(giNow)
                    if hasNet and netSeed and netSeed ~= 0 then seed = netSeed end
                end
                if seed and seed ~= 0 then
                    pc:ClientSC2StoryRelease(FName("Loading." .. tostring(math.floor(seed))))
                end
            end)
            UnlockRemoteGuestPlayability(pc)
        end
        end
    end
    ApplyPlayerPairNoBlock()
    Ctx.Notify(Ctx.T("팀원 안전 합류 · 끼임 탈출 · 조작 복구 완료 (%d명)", moved), 0)
    Ctx.Log("MultiExpand: F5 HostGatherAndUnstuckAll moved=%d", moved)
end

function M.HostForceResyncVoidGuests(targetPc)
    local gi = Ctx.GetGameInstance()
    if not Ctx.IsRoomHost() or not Ctx.SafeIsValid(gi) then
        Ctx.Notify(Ctx.T("호스트만 게스트 맵 강제 재동기화(F4)를 사용할 수 있습니다."), 0)
        return
    end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == Ctx.LEVEL_TITLE then
        Ctx.Notify(Ctx.T("거점 또는 스테이지 안에서만 F4 재동기화를 사용할 수 있습니다."), 0)
        return
    end
    local isSingleTarget = (targetPc ~= nil)
    local targets = {}
    if isSingleTarget then
        local isLoc = false
        if Ctx.SafeIsValid(targetPc) then
            pcall(function() isLoc = targetPc:IsLocalController() == true end)
        end
        if (not IsRemoteControllerAlive(targetPc)) or isLoc then
            Ctx.Notify(Ctx.T("선택한 게스트가 이미 퇴장했거나 유효하지 않습니다."), 0)
            return
        end
        targets[1] = targetPc
    else
        local _, remotes = GetAllControllers()
        if #remotes == 0 then
            Ctx.Notify(Ctx.T("재동기화할 원격 게스트가 없습니다."), 0)
            return
        end
        targets = remotes
    end

    LastForceResyncTime = os.clock()
    -- Base resync (if a guest got stuck in Base/Lobby)
    if not ActiveStageSync then
        if not IsStageSublevelStillLoaded() then
            BaseTransitionUntil = 0
        end
        CleanupStrayCountdownAndGoalState(true, true)
        ResetAfterAreaAndStageState(gi, false)
        OptimizeMultiplayerNetBandwidth(true)
        local sent = 0
        for _, pc in ipairs(targets) do
            if SendBaseLoadSyncToGuest(pc, curLvl) then
                EnsureRemoteGuestHasPawn(pc)
                FixBasePlayerOverlap(pc)
                UnlockRemoteGuestPlayability(pc)
                sent = sent + 1
            end
        end
        DelayOnGameThread(1800, function()
            if not ActiveStageSync then
                CleanupStrayCountdownAndGoalState(true, true)
            end
        end)
        if isSingleTarget then
            Ctx.Notify(Ctx.T("거점(로비) 맵 리프레시 전송: %s", GetPCName(targetPc)), 0)
        else
            Ctx.Notify(Ctx.T("거점(로비) 맵·타이머·조작 강제 재동기화 전송 (%d명)", sent), 0)
        end
        return
    end

    EnsureStageSyncMetadata()
    local safeAnchor, _, startLoc = GetSafeStageAnchor()
    local floorZ = (safeAnchor and safeAnchor.Z) or (startLoc and startLoc.Z)
    local resent = 0
    local now = os.clock()

    local function resyncOneGuest(pc, forceNoWarp)
        local addr = pc:GetAddress()
        if Ctx.StageGimmick and Ctx.StageGimmick.ResetGuestSyncForResync then
            pcall(Ctx.StageGimmick.ResetGuestSyncForResync, pc)
        end
        if SendLateJoinLoadLevelStream(pc, ActiveStageSync) then
            local pLoc = GetActorLoc(GetPCPawn(pc))
            local isVoid = floorZ and pLoc and (pLoc.Z < floorZ - 350.0)
            LateJoinTracked[addr] = {
                pc = pc, joinTime = now, sentLoad = true, sentTime = now,
                doorSynced = false, warpCount = 0, lastRescue = 0,
                noWarp = forceNoWarp and (not isVoid) or false,
                isResync = true, releasedGate = false,
            }
            if isVoid and (not LJ.IsSpectatorPc(pc)) then
                WarpRemoteToSafeTarget(pc, false)
            end
            return true
        end
        return false
    end

    if isSingleTarget then
        if resyncOneGuest(targetPc, true) then
            Ctx.Notify(Ctx.T("게스트 맵 리프레시 전송 완료: %s", GetPCName(targetPc)), 0)
            Ctx.Log("MultiExpand: Targeted map refresh sent to '%s'", GetPCName(targetPc))
        end
        return
    end

    -- Pass 1: resync void or active late-tracked guests first (skip Snails / Spectators!)
    for _, pc in ipairs(targets) do
        local addr = pc:GetAddress()
        if not LJ.IsSpectatorPc(pc) then
            local pLoc = GetActorLoc(GetPCPawn(pc))
            local isVoid = floorZ and pLoc and (pLoc.Z < floorZ - 350.0)
            local isLate = LateJoinTracked[addr] ~= nil
            if isVoid or isLate then
                if resyncOneGuest(pc, false) then
                    resent = resent + 1
                end
            end
        end
    end
    -- Pass 2: if nobody was in void/late-tracked (e.g. host pressed F4 because guests have a different Custom map), resync ALL remote guests!
    if resent == 0 then
        for _, pc in ipairs(targets) do
            if resyncOneGuest(pc, true) then
                resent = resent + 1
            end
        end
    end
    Ctx.Notify(Ctx.T("게스트 스테이지/시드/조작 강제 재동기화 전송 (%d명)", resent), 0)
end

-- =============================================================================
-- 5b. Clean Result Screen / Story Wait Force-Release (Anti-AFK / Anti-Troll!)
-- Uses native SC2PlayerController::ClientSC2StoryRelease (SC2StorySubsystem::OnClientStoryRelease)
-- so Widget_GoalResult closes natively via SC2_ResultGo & transitions cleanly to Base
-- WITHOUT leaving Widget_GoalResult glued over the screen!
-- =============================================================================
local RESULT_AUTO_SKIP_STEPS = { 0, 15, 30, 60 }

function M.GetResultWaitAutoSkipSec()
    local sec = Ctx and Ctx.Config and tonumber(Ctx.Config.resultWaitAutoSkipSec)
    if sec == nil then return 30 end
    sec = math.floor(sec + 0.5)
    if sec < 0 then sec = 0 elseif sec > 300 then sec = 300 end
    return sec
end

function M.CycleResultWaitAutoSkipSec()
    local cur = M.GetResultWaitAutoSkipSec()
    local nextVal = RESULT_AUTO_SKIP_STEPS[1]
    for i, v in ipairs(RESULT_AUTO_SKIP_STEPS) do
        if cur < v then
            nextVal = v
            break
        elseif cur == v then
            nextVal = RESULT_AUTO_SKIP_STEPS[(i % #RESULT_AUTO_SKIP_STEPS) + 1]
            break
        end
    end
    if Ctx and Ctx.Config then
        Ctx.Config.resultWaitAutoSkipSec = nextVal
        if Ctx.SaveConfig then pcall(Ctx.SaveConfig) end
    end
    return nextVal
end

function M.GetActiveResultWaitSummary()
    local openW, openCls = FindOpenResultWidget()
    local localPC, remotes = GetAllControllers()
    local now = os.clock()
    local waitingForOthers = false
    local maxElapsed = 0
    local unreadyMap = {}
    local readyCount = 0
    local keys = {}

    for kStr, wRec in pairs(ActiveStoryWaits) do
        keys[#keys + 1] = kStr
        if wRec.hostReadyAt ~= nil then
            waitingForOthers = true
            local el = math.max(0, now - wRec.hostReadyAt)
            if el > maxElapsed then maxElapsed = el end
            local rc = 1 -- Host is ready
            for _, rpc in ipairs(remotes) do
                if wRec.readyAddrs[rpc:GetAddress()] then
                    rc = rc + 1
                else
                    unreadyMap[GetPCName(rpc)] = true
                end
            end
            if rc > readyCount then readyCount = rc end
        end
    end

    local unreadyNames = {}
    for nm, _ in pairs(unreadyMap) do unreadyNames[#unreadyNames + 1] = nm end
    table.sort(unreadyNames)

    return {
        active = waitingForOthers or (openW ~= nil),
        waitingForOthers = waitingForOthers,
        resultWidgetOpen = (openW ~= nil),
        resultWidgetClass = openCls or "",
        elapsed = maxElapsed,
        unreadyNames = unreadyNames,
        readyCount = readyCount,
        totalCount = 1 + #remotes,
        autoSkipSec = M.GetResultWaitAutoSkipSec(),
        keys = keys,
    }
end

function M.DismissAllResultWidgetsAndStoryWaits(broadcastRelease)
    local closedAny = false
    for _, clsName in ipairs(RESULT_WIDGET_CLASSES) do
        local list = FindAllOf(clsName)
        if type(list) == "table" then
            for _, w in ipairs(list) do
                if Ctx.SafeIsValid(w) then
                    local inVp = false
                    pcall(function() inVp = (w:IsInViewport() == true) end)
                    if inVp then closedAny = true end
                    pcall(function() w:RemoveFromParent() end)
                end
            end
        end
    end

    local gi = Ctx.GetGameInstance()
    local gs = Ctx.GetGameState()
    local worldCtx = Ctx.SafeIsValid(gs) and gs or gi
    local storyLib = GetStoryLib()
    if storyLib and Ctx.SafeIsValid(worldCtx) then
        pcall(function() storyLib:SC2_EndWaitingEvents(worldCtx) end)
        pcall(function() storyLib:SC2_RepairWaitingEvents(worldCtx) end)
    end

    if broadcastRelease and Ctx.IsRoomHost() then
        local localPC, remotes = GetAllControllers()
        local releaseKeys = {}
        local seen = {}
        for kStr, wRec in pairs(ActiveStoryWaits) do
            if not seen[kStr] then
                seen[kStr] = true
                releaseKeys[#releaseKeys + 1] = wRec.rawKey or FName(kStr)
            end
        end
        if not seen["Widget_GoalResult_C.SC2_ResultGo"] then
            releaseKeys[#releaseKeys + 1] = FName("Widget_GoalResult_C.SC2_ResultGo")
        end
        for _, rk in ipairs(releaseKeys) do
            for _, pc in ipairs(remotes) do
                pcall(function() pc:ClientSC2StoryRelease(rk) end)
            end
            if Ctx.SafeIsValid(localPC) then
                pcall(function() localPC:ClientSC2StoryRelease(rk) end)
            end
        end
    end
    ActiveStoryWaits = {}
    if closedAny then
        Ctx.Log("MultiExpand: DismissAllResultWidgetsAndStoryWaits cleared stuck result widget(s) (broadcast=%s)", tostring(broadcastRelease == true))
    end
    return closedAny
end

function M.HostForceReleaseResultWait(isAuto)
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) then return false end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == Ctx.LEVEL_TITLE then
        if not isAuto then Ctx.Notify(Ctx.T("타이틀 화면에서는 결과창 강제 넘기기(F6)를 사용할 수 없습니다."), 0) end
        return false
    end
    if Ctx.IsMultiplayer(gi) and (not Ctx.IsRoomHost()) then
        if not isAuto then Ctx.Notify(Ctx.T("멀티플레이에서는 호스트만 결과창/대기 강제 넘기기(F6)를 사용할 수 있습니다."), 0) end
        return false
    end

    local summary = M.GetActiveResultWaitSummary()
    local openW, openCls = FindOpenResultWidget()
    local localPC, remotes = GetAllControllers()

    -- Collect all active non-Loading wait keys (plus canonical Widget_GoalResult_C.SC2_ResultGo whenever Result is open!)
    local releaseList = {}
    local seen = {}
    for kStr, wRec in pairs(ActiveStoryWaits) do
        if not seen[kStr] then
            seen[kStr] = true
            releaseList[#releaseList + 1] = { keyStr = kStr, rawKey = wRec.rawKey or FName(kStr) }
        end
    end
    if (openCls == "Widget_GoalResult_C" or #releaseList == 0) and not seen["Widget_GoalResult_C.SC2_ResultGo"] then
        seen["Widget_GoalResult_C.SC2_ResultGo"] = true
        releaseList[#releaseList + 1] = { keyStr = "Widget_GoalResult_C.SC2_ResultGo", rawKey = FName("Widget_GoalResult_C.SC2_ResultGo") }
    end

    local releasedRemotes = 0
    local releasedLocal = false
    for _, item in ipairs(releaseList) do
        -- 1) Release ALL remote guests FIRST so their waiting banner & Widget_GoalResult close natively!
        for _, pc in ipairs(remotes) do
            local okR = pcall(function() pc:ClientSC2StoryRelease(item.rawKey) end)
            if okR then releasedRemotes = releasedRemotes + 1 end
        end
        -- 2) Release Host's OWN localPC -> triggers SC2StorySubsystem::OnClientStoryRelease -> Widget_GoalResult:SC2_ResultGo() -> LoadLevel_FromResultMenu!
        if Ctx.SafeIsValid(localPC) then
            local okL = pcall(function() localPC:ClientSC2StoryRelease(item.rawKey) end)
            if okL then releasedLocal = true end
        end
    end
    ActiveStoryWaits = {}

    local unreadyStr = (#summary.unreadyNames > 0) and table.concat(summary.unreadyNames, ", ") or ""
    local prefix = isAuto and Ctx.T("[자동 %ds] ", summary.autoSkipSec or 30) or ""
    if unreadyStr ~= "" then
        Ctx.Notify(Ctx.T("%s결과창 대기 강제 해제! (미확인: %s)", prefix, unreadyStr), 0)
    else
        Ctx.Notify(Ctx.T("%s결과창/스토리 대기 강제 해제 실행 (F6)", prefix), 0)
    end
    Ctx.Log("MultiExpand: HostForceReleaseResultWait(auto=%s, keys=%d, openW=%s, rem=%d, loc=%s, unready='%s')",
        tostring(isAuto == true), #releaseList, tostring(openCls or "none"), releasedRemotes, tostring(releasedLocal), unreadyStr)

    -- Step 3 (220ms later): Only invoke Widget_GoalResult:SC2_ResultGo() directly if Host was NOT already
    -- in WaitMap (e.g. Host pressed F6 before clicking Confirm on Result screen) — avoids double-triggering fade!
    local hadActiveHostWait = (summary.waitingForOthers == true)
    DelayOnGameThread(220, function()
        if not hadActiveHostWait then
            local w2, cls2 = FindOpenResultWidget()
            if Ctx.SafeIsValid(w2) and cls2 == "Widget_GoalResult_C" then
                local okGo = pcall(function() w2:SC2_ResultGo() end)
                Ctx.Log("MultiExpand: Invoked Widget_GoalResult_C:SC2_ResultGo() directly (ok=%s)", tostring(okGo))
            end
        end

        -- Step 4 (1800ms later): Final fallback after fade-out window — never leave ANY Result widget glued on screen!
        DelayOnGameThread(1800, function()
            local w3, cls3 = FindOpenResultWidget()
            if Ctx.SafeIsValid(w3) then
                Ctx.Log("MultiExpand: Fallback removing stubborn Result widget '%s' & restoring input", tostring(cls3))
                M.DismissAllResultWidgetsAndStoryWaits(false)
                M.LocalForcePlayableRecovery(true)
                -- If still stranded on a completed stage (IsGoal == true and didn't already transition to Base), return cleanly!
                local giNow = Ctx.GetGameInstance()
                local gsNow = Ctx.GetGameState()
                if Ctx.SafeIsValid(giNow) and Ctx.SafeIsValid(gsNow) then
                    local lvlNow = tonumber(giNow.CurrentLevel) or 0
                    local isGoalNow = false
                    pcall(function() isGoalNow = (gsNow.IsGoal == true) end)
                    if lvlNow >= 4 and isGoalNow then
                        local targetBase = Ctx.LEVEL_BASE2
                        pcall(function()
                            local b = tonumber(giNow.CurrentBase)
                            if b == 0 then targetBase = Ctx.LEVEL_BASE1
                            elseif b == 1 then targetBase = Ctx.LEVEL_BASE2
                            elseif b == Ctx.LEVEL_BASE1 or b == Ctx.LEVEL_BASE2 then targetBase = b end
                        end)
                        CleanupStrayCountdownAndGoalState(false, true)
                        pcall(function()
                            giNow:LoadLevelStream(targetBase, 1, 0, false, giNow.CurrentCustomgameSeting, false, false, false)
                        end)
                        Ctx.Log("MultiExpand: Fallback returning everyone cleanly to Base (lvl=%d)", targetBase)
                    end
                end
            end
        end)
    end)
    return true
end

-- =============================================================================
-- 6. Hook Registration & Background Monitor Bootstrap
-- =============================================================================
function M.RegisterHooks()
    if not Ctx then return end
    -- Incoming foreign-language free-text chat Korean auto-translator (Host & Guests!) + Mizuchi client FX dedup
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2PlayerController:ClientSC2Call",
        function(self, TargetP, FunctionNameP, ObjectArgsP, TextArgsP)
            pcall(ChatTr.OnSC2CallIntercept, "Client", self, FunctionNameP, ObjectArgsP, TextArgsP)
            pcall(MizuchiFix.OnClientSC2Call, FunctionNameP, ObjectArgsP)
        end
    )
    MizuchiFix.RegisterHooks()
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2PlayerController:ServerSC2Call",
        function(self, TargetP, FunctionNameP, ObjectArgsP, TextArgsP)
            pcall(ChatTr.OnSC2CallIntercept, "Server", self, FunctionNameP, ObjectArgsP, TextArgsP)
        end
    )
    -- Guest inventory live sync detection (Modded Guest SyncVar) + Vanilla Guest pickup/drop indirect tracking
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2PlayerController:ServerSC2Item",
        function(self, KindP, TargetP, PlacedClassP, PlacedLocP, ObjArgsP, TextArgsP)
            InvUI.OnHostServerSC2Item(KindP, TargetP, TextArgsP)
        end
    )
    Ctx.RegisterHookOnce("/Game/BluePrints/Interaction/BP_Item.BP_Item_C:Interact",
        function(selfP, TargetTagP, InteractPlayerP, HoldP)
            InvUI.OnHostItemInteract(selfP, InteractPlayerP)
        end
    )
    Ctx.RegisterHookOnce("/Game/BluePrints/Interaction/BP_Item.BP_Item_C:SetUpItem",
        function(selfP, ItemTypeP, IsDropedP, DropedAmountP)
            InvUI.OnHostItemSetUp(selfP, ItemTypeP, IsDropedP, DropedAmountP)
        end
    )
    -- Modded Guest: auto-sync Use & Light inventories via native SC2_SyncToServer (debounced 220ms)
    local psInvPath = "/Game/BluePrints/Player/PlayerState_ShadowCorridor2.PlayerState_ShadowCorridor2_C:"
    for _, evName in ipairs({ "AddItem", "SubItem", "ReplaceItem", "ItemBroken", "UseItem", "UseLightItem", "StartupGamePlay", "ResetPlayerState" }) do
        Ctx.RegisterHookOnce(psInvPath .. evName, function(selfP)
            local ps = nil
            pcall(function() ps = selfP and selfP:get() or nil end)
            InvUI.ScheduleLocalSync(ps)
        end)
    end

    -- Capture Host's original lobby settings whenever they host a room via Blueprint OR SC2LobbyWidget UI
    -- (SC2LobbyWidget::OnClick_Host calls C++ SC2_HostLobby directly bypassing ProcessEvent!)
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2LobbyWidget:OnClick_Host",
        function()
            pcall(function()
                LastHostCreateTime = os.clock()
                SavedHostLobbyArgs = nil
                LastPublishedRoomTitle = nil
                LastRoomTitleUpdateTime = 0
                LobbyRecycledCount = 0
                ChatTr.ResetHostRoomTr()
                InvUI.ResetSessionSync()
                M.ApplyMaxLobbyPlayers(M.GetConfiguredMaxLobbyPlayers())
                M.ApplyDisableHostMigration(true)
                M.ApplyPreventHostAutoLeave(Ctx.Config.multiExpandMode == 1)
            end)
        end
    )
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2LobbyWidget:HandleLobbyCreated",
        function(self, bSuccessP)
            pcall(function()
                local ok = bSuccessP and (bSuccessP:get() == true) or false
                if ok then
                    LastHostCreateTime = os.clock()
                    SavedHostLobbyArgs = nil
                    LastPublishedRoomTitle = nil
                    LastRoomTitleUpdateTime = 0
                    LobbyRecycledCount = 0
                    ChatTr.ResetHostRoomTr()
                    Ctx.Log("MultiExpand: HandleLobbyCreated(ok=true) -> delaying room title sync 2.0s for PublishLocalPlayerName")
                end
            end)
        end
    )
    -- Track Public vs Password lobby searches and guard against All-Lobbies EOS CurrentSessionSearch collision!
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2LobbyWidget:OnClick_OpenFind",
        function()
            local now = os.clock()
            PublicLobbyStats.searchKind = "public"
            PublicLobbyStats.searching = true
            PublicLobbyStats.searchingSince = now
            PublicLobbyStats.userSearchCooldownUntil = now + 3.0
            if PublicLobbyStats.nativeQueryActive then
                PublicLobbyStats.collisionGuardUntil = now + 6.5
            end
        end
    )
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2LobbyWidget:OnClick_Refresh",
        function()
            local now = os.clock()
            PublicLobbyStats.userSearchCooldownUntil = now + 3.0
            if PublicLobbyStats.nativeQueryActive then
                PublicLobbyStats.collisionGuardUntil = now + 6.5
            end
            if PublicLobbyStats.searchKind ~= "password" then
                PublicLobbyStats.searching = true
                PublicLobbyStats.searchingSince = now
            end
        end
    )
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2LobbyWidget:OnClick_OpenFindByPassword",
        function()
            local now = os.clock()
            PublicLobbyStats.searchKind = "password"
            PublicLobbyStats.searching = false
            PublicLobbyStats.userSearchCooldownUntil = now + 3.0
        end
    )
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2LobbyWidget:OnClick_SearchPassword",
        function()
            local now = os.clock()
            PublicLobbyStats.searchKind = "password"
            PublicLobbyStats.userSearchCooldownUntil = now + 3.0
        end
    )
    -- Translate foreign room titles & aggregate total public rooms / players whenever EOS room search finishes!
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2LobbyWidget:HandleLobbiesFound",
        function() end,
        function(self, bSuccessP, LobbiesP)
            local wObj = nil
            pcall(function() wObj = self and self:get() or nil end)
            pcall(PublicLobbyStats.OnLobbiesFound, wObj, bSuccessP, LobbiesP)
            DelayOnGameThread(120, function()
                pcall(ChatTr.ScanAndTranslateRoomList, os.clock(), true)
            end)
        end
    )
    -- Diagnostic observers (active only when verboseLog == 1)
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2SessionSubsystem:SC2_LeaveLobby",
        function(self)
            InvUI.ResetSessionSync()
            if not (Ctx.IsVerboseLog and Ctx.IsVerboseLog()) then return end
            pcall(function()
                local sub = self and self:get() or GetSessionSub()
                local st = GetNativeLobbyStatus(sub)
                local gi = Ctx.GetGameInstance()
                local lvl = Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or -1) or -1
                Ctx.Log("MultiExpand: [TRACE] SC2_LeaveLobby called (lvl=%d, host=%s, state=%d, members=%d, reopenState=%s)",
                    lvl, tostring(st.isHost), st.sessionState, st.memberCount, tostring(LobbyReopenState))
            end)
        end
    )
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2SessionSubsystem:SC2_LeaveMatch",
        function(self)
            InvUI.ResetSessionSync()
            if not (Ctx.IsVerboseLog and Ctx.IsVerboseLog()) then return end
            pcall(function()
                local sub = self and self:get() or GetSessionSub()
                local st = GetNativeLobbyStatus(sub)
                local gi = Ctx.GetGameInstance()
                local lvl = Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or -1) or -1
                Ctx.Log("MultiExpand: [TRACE] SC2_LeaveMatch called (lvl=%d, host=%s, state=%d, members=%d, reopenState=%s)",
                    lvl, tostring(st.isHost), st.sessionState, st.memberCount, tostring(LobbyReopenState))
            end)
        end
    )
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2LobbyWidget:HandleLobbyLeft",
        function(self, bSuccessP, ErrorP)
            if not (Ctx.IsVerboseLog and Ctx.IsVerboseLog()) then return end
            pcall(function()
                local ok = bSuccessP and (bSuccessP:get() == true) or false
                local errStr = ErrorP and ToLuaStr(ErrorP) or ""
                Ctx.Log("MultiExpand: [TRACE] HandleLobbyLeft(ok=%s, err='%s', reopenState=%s)",
                    tostring(ok), errStr, tostring(LobbyReopenState))
            end)
        end
    )
    -- Immediately close & destroy Host's EOS lobby on clean game quit/shutdown (vanilla Deinitialize does NOT!)
    Ctx.RegisterHookOnce("/Script/Engine.GameInstance:ReceiveShutdown",
        function()
            pcall(function()
                M.ApplyAllowVersionMismatch(false)
                local sub = GetSessionSub()
                if Ctx.SafeIsValid(sub) then
                    CloseHostLobbyImmediately(sub, "GameInstance:ReceiveShutdown")
                end
            end)
        end
    )
    Ctx.RegisterHookOnce("/Script/Engine.KismetSystemLibrary:QuitGame",
        function()
            pcall(function()
                M.ApplyAllowVersionMismatch(false)
                local sub = GetSessionSub()
                if Ctx.SafeIsValid(sub) then
                    CloseHostLobbyImmediately(sub, "KismetSystemLibrary:QuitGame")
                end
            end)
        end
    )

    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2SessionSubsystem:SC2_HostLobby",
        function(self, RoomNameP, bUsePasswordP, PasswordP, bAllowCheatCaltaP, StoryModeP, bVoiceChatP)
            pcall(function()
                local liveSub = self and self:get() or nil
                if Ctx.SafeIsValid(liveSub) then
                    CtrlCache.sessionSub = liveSub
                    CtrlCache.nonCdo[liveSub:GetAddress()] = true
                end
            end)
            if InternalReopenCall then return end
            LastHostCreateTime = os.clock()
            M.ApplyMaxLobbyPlayers(M.GetConfiguredMaxLobbyPlayers())
            M.ApplyDisableHostMigration(true)
            M.ApplyPreventHostAutoLeave(Ctx.Config.multiExpandMode == 1)
            pcall(function()
                SavedHostLobbyArgs = {
                    roomName = StripRoomCountTag(ToLuaStr(RoomNameP and RoomNameP:get())),
                    bUsePassword = bUsePasswordP and (bUsePasswordP:get() == true) or false,
                    password = ToLuaStr(PasswordP and PasswordP:get()),
                    bAllowCheatCalta = bAllowCheatCaltaP and (bAllowCheatCaltaP:get() == true) or false,
                    storyMode = tonumber(StoryModeP and StoryModeP:get()) or 0,
                    bVoiceChat = bVoiceChatP and (bVoiceChatP:get() == true) or true,
                    _placeholder = false,
                }
                LastPublishedRoomTitle = nil
                LastRoomTitleUpdateTime = 0
                LobbyRecycledCount = 0
                ChatTr.ResetHostRoomTr()
                ChatTr.SyncHostRoomTranslation(SavedHostLobbyArgs.roomName)
                Ctx.Log("MultiExpand: Captured Host Lobby config (room='%s', pw=%s, cheat=%s, story=%d, vc=%s)",
                    SavedHostLobbyArgs.roomName, tostring(SavedHostLobbyArgs.bUsePassword),
                    tostring(SavedHostLobbyArgs.bAllowCheatCalta), SavedHostLobbyArgs.storyMode,
                    tostring(SavedHostLobbyArgs.bVoiceChat))
            end)
        end
    )

    -- Allow Host to click Start in Multiplayer Lobby even with 1 player (Solo Multiplayer Start!),
    -- and always snapshot current lobby members + start time for 2+ player starts too (C++ OnClick_Start bypasses SC2_StartRoomGame ProcessEvent!)
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2LobbyWidget:OnClick_Start",
        function() end,
        function(self)
            local lw = nil
            pcall(function() lw = self:get() end)
            if not StartMultiplayerLobbySolo(lw) then
                pcall(function()
                    local sub = GetSessionSub()
                    if Ctx.SafeIsValid(sub) then
                        MarkCurrentMembersAsPulsed(sub)
                        LastStartRoomGameTime = os.clock()
                        LobbyReopenState = "idle"
                        MemberDetectedTime = nil
                    end
                end)
            end
        end
    )

    -- Track when Host clicks Start so initial/joining wave gets time to ClientTravel before lobby reopen
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2SessionSubsystem:SC2_StartRoomGame",
        function(self)
            if InternalStartCall then return end
            pcall(function() MarkCurrentMembersAsPulsed(self:get()) end)
            LastStartRoomGameTime = os.clock()
            LobbyReopenState = "idle"
            MemberDetectedTime = nil
        end
    )

    -- NOTE: NEVER hook SC2_BroadcastLoadLevelStream directly via RegisterHook!
    -- It is a CustomThunk (Wildcard Customgame param declared as dummy IntProperty), so UE4SS's native hook
    -- wrapper corrupts FFrame::StepCompiledIn and crashes on LoadLevelStream(0) at startup!
    -- Instead, PendingCustomGame & PendingBaseWaitCustomGame feed ClientLoadLevelStream Pre-Hook directly!

    -- Capture exact vanilla ClientLoadLevelStream broadcasts from Host AND fix:
    --   1. Vanilla SC2GameMode::PostLogin's broken mid-stage RPC (empty CustomgameText="" & missing bit 5 DeadbodyCalta)
    --   2. Vanilla SC2_BroadcastLoadLevelStream's zero-omitted CustomgameText (drops 6x6 MapAreaSize=0, false gimmicks, etc.!)
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2PlayerController:ClientLoadLevelStream",
        function(self, LoadLevelP, DificultyP, GameModeP, FlagsP, CustomgameTextP, MapSeedP)
            if SendingLateJoinRpc then return end
            local pc = nil
            pcall(function() if self then pc = self:get() end end)
            if not Ctx.SafeIsValid(pc) then return end
            local isLoc = false
            pcall(function() isLoc = pc:IsLocalController() == true end)

            -- Modded Guest: dismiss any leftover Result widgets, log received ClientLoadLevelStream, arm late-join unlock window
            if not Ctx.IsRoomHost() then
                if isLoc then
                    pcall(function()
                        local lvl = tonumber(LoadLevelP:get()) or 0
                        local diff = tonumber(DificultyP:get()) or 1
                        local gm = tonumber(GameModeP:get()) or 0
                        local fl = tonumber(FlagsP:get()) or 0
                        local cgTxt = CustomgameTextP and ToLuaStr(CustomgameTextP:get()) or ""
                        local seed = tonumber(MapSeedP:get()) or 0
                        local cgArea, cgMags = SummarizeCustomGameText(cgTxt)
                        -- Never let a leftover Result screen stay glued over a newly loaded Base/Stage!
                        M.DismissAllResultWidgetsAndStoryWaits(false)
                        if lvl >= 4 then
                            DelayOnGameThread(2500, function() InvUI.ScheduleLocalSync(nil) end)
                        end
                        if lvl >= 4 and (fl & 0x10) ~= 0 then
                            GuestLateJoinUnlockUntil = os.clock() + 18.0
                            GuestMoveLockSince = nil
                        elseif lvl <= 3 then
                            GuestLateJoinUnlockUntil = 0
                            GuestMoveLockSince = nil
                            DelayOnGameThread(1500, function()
                                local giG = Ctx.GetGameInstance()
                                if Ctx.SafeIsValid(giG) then
                                    local cl = tonumber(giG.CurrentLevel) or 0
                                    if cl == Ctx.LEVEL_BASE1 or cl == Ctx.LEVEL_BASE2 then
                                        CleanupStrayCountdownAndGoalState(true, false)
                                        ResetAfterAreaAndStageState(giG, false)
                                        M.DismissAllResultWidgetsAndStoryWaits(false)
                                    end
                                end
                            end)
                        end
                        if lvl >= 4 then
                            DelayOnGameThread(1500, function()
                                local giG = Ctx.GetGameInstance()
                                if Ctx.SafeIsValid(giG) then
                                    ResetAfterAreaAndStageState(giG, true)
                                    OptimizeMultiplayerNetBandwidth(true)
                                end
                            end)
                        end
                        Ctx.Log("MultiExpand: [GUEST RX] ClientLoadLevelStream (lvl=%d, diff=%d, gm=%d, flags=0x%X, seed=%d, cgLen=%d, cgArea=%s, cgMags=%d)",
                            lvl, diff, gm, fl, seed, #cgTxt, cgArea, cgMags)
                    end)
                end
                return
            end
            if isLoc then return end

            pcall(function()
                local lvl = tonumber(LoadLevelP:get()) or 0
                local diff = tonumber(DificultyP:get()) or 1
                local gm = tonumber(GameModeP:get()) or 0
                local fl = tonumber(FlagsP:get()) or 0
                local cgTxt = CustomgameTextP and ToLuaStr(CustomgameTextP:get()) or ""
                local seed = tonumber(MapSeedP:get()) or 0
                local now = os.clock()
                local addr = pc:GetAddress()
                local pcName = GetPCName(pc)

                -- Case 1: Vanilla SC2GameMode::PostLogin RPC (always sets bit4 0x10 and empty CustomgameText="")
                if ((fl & 0x10) ~= 0) and cgTxt == "" then
                    if lvl == Ctx.LEVEL_BASE1 or lvl == Ctx.LEVEL_BASE2 or lvl == Ctx.LEVEL_TITLE then
                        return
                    end

                    -- Mid-stage PostLogin (lvl >= 4)! NEVER let empty CustomgameText / wrong Flags poison ActiveStageSync or syncedAddrs!
                    local gi = Ctx.GetGameInstance()
                    if (not ActiveStageSync) or (ActiveStageSync.loadLevel ~= lvl) then
                        local hasNet, netSeed, netDead = GetHostMultiplayerMapSeedState(gi)
                        ActiveStageSync = {
                            loadLevel = lvl,
                            difficulty = diff,
                            gameMode = gm,
                            flags = 0x10 | (netDead and 0x20 or 0),
                            customgameText = (gm == Ctx.GAMEMODE_CUSTOM) and ExportHostCustomGameText(gi) or "",
                            mapSeed = (hasNet and netSeed ~= 0) and netSeed or ((seed ~= 0) and seed or ReadHostActiveMapSeed()),
                            syncedAddrs = {},
                            stageStarted = true,
                            startTime = now,
                        }
                    else
                        EnsureStageSyncMetadata()
                    end

                    local targetFlags = ((tonumber(ActiveStageSync.flags) or 0) & 0x20) | 0x10
                    local targetSeed = tonumber(ActiveStageSync.mapSeed) or 0
                    if targetSeed == 0 and seed ~= 0 then
                        targetSeed = seed
                        ActiveStageSync.mapSeed = seed
                    end
                    local targetCg = (gm == Ctx.GAMEMODE_CUSTOM) and (ActiveStageSync.customgameText or "") or ""
                    if gm == Ctx.GAMEMODE_CUSTOM and targetCg == "" then
                        targetCg = ExportHostCustomGameText(gi)
                        ActiveStageSync.customgameText = targetCg
                    end

                    -- Attempt IN-PLACE Pre-Hook patch BEFORE UE5 serializes the PostLogin RPC packet!
                    pcall(function() FlagsP:set(targetFlags) end)
                    if targetSeed ~= 0 then
                        pcall(function() MapSeedP:set(targetSeed) end)
                    end
                    local cgOk = (gm ~= Ctx.GAMEMODE_CUSTOM) or (targetCg == "")
                    if gm == Ctx.GAMEMODE_CUSTOM and targetCg ~= "" and CustomgameTextP then
                        pcall(function() CustomgameTextP:set(targetCg) end)
                        local rbCg = ToLuaStr(CustomgameTextP:get())
                        local tArea = SummarizeCustomGameText(targetCg)
                        local rArea = SummarizeCustomGameText(rbCg)
                        if #rbCg >= math.min(20, #targetCg) and rArea == tArea then
                            cgOk = true
                        end
                    end
                    local rbSeed = tonumber(MapSeedP:get()) or 0
                    local seedOk = (targetSeed == 0) or (rbSeed == targetSeed)

                    if cgOk and seedOk then
                        ActiveStageSync.syncedAddrs[addr] = true
                        LateJoinTracked[addr] = {
                            pc = pc, joinTime = now, sentLoad = true, sentTime = now,
                            doorSynced = false, warpCount = 0, lastRescue = 0, releasedGate = false,
                            isLateJoin = true, snailApplied = false,
                        }
                        local _, _, sLoc, sRot = GetSafeStageAnchor()
                        if sLoc then PinLoadingGuestToStartRoom(pc, sLoc, sRot) end
                        local cgArea, cgMags = SummarizeCustomGameText(targetCg)
                        Ctx.Log("MultiExpand: Patched PostLogin ClientLoadLevelStream IN-PLACE for %s (lvl=%d, diff=%d, gm=%d, flags=0x%X, seed=%d, cgLen=%d, cgArea=%s, cgMags=%d)",
                            pcName, lvl, diff, gm, targetFlags, targetSeed, #targetCg, cgArea, cgMags)
                    else
                        -- Fallback: FString Pre-Hook set didn't apply -> immediately send full RPC!
                        ActiveStageSync.syncedAddrs[addr] = true
                        LateJoinTracked[addr] = {
                            pc = pc, joinTime = now, sentLoad = false, sentTime = 0,
                            doorSynced = false, warpCount = 0, lastRescue = 0, releasedGate = false,
                            isLateJoin = true, snailApplied = false,
                        }
                        local _, _, sLoc, sRot = GetSafeStageAnchor()
                        if sLoc then PinLoadingGuestToStartRoom(pc, sLoc, sRot) end
                        Ctx.Log("MultiExpand: Intercepted broken PostLogin RPC for %s (lvl=%d, gm=%d, cgOk=%s, seedOk=%s) -> scheduling immediate full sync (seed=%d, cgLen=%d)",
                            pcName, lvl, gm, tostring(cgOk), tostring(seedOk), targetSeed, #targetCg)
                        local syncSnap = ActiveStageSync
                        DelayOnGameThread(200, function()
                            local tr = LateJoinTracked[addr]
                            if tr and (not tr.sentLoad) and Ctx.SafeIsValid(pc) and ActiveStageSync == syncSnap then
                                tr.sentLoad = true
                                tr.sentTime = os.clock()
                                if SendLateJoinLoadLevelStream(pc, syncSnap) then
                                    Ctx.Notify(Ctx.T("난입 커스텀 맵/시드 동기화 전송: %s", GetPCName(pc)), 0)
                                end
                            end
                        end)
                    end
                    return
                end

                -- Case 2: Normal Host->Guest broadcast from SC2_BroadcastLoadLevelStream
                -- When SC2_LobbyNative v109+ CustomExportFix (2/2) is active, SC2_BroadcastLoadLevelStream ALREADY
                -- exported 100% zero-omission CustomgameText natively from the live Customgame struct parameter
                -- (BEFORE LoadLevelStream writes gi.CurrentCustomgameSeting!). Never overwrite it with stale GI state!
                local rawCgLen = #cgTxt
                local rawArea = SummarizeCustomGameText(cgTxt)
                local patchedInPlace = NativeCustomExportFixed == true
                if (not NativeCustomExportFixed) and gm == Ctx.GAMEMODE_CUSTOM and lvl >= 4 then
                    local fullCg = nil
                    if PendingBaseWaitCustomGame and PendingBaseWaitCustomGame.lvl == lvl and (now - PendingBaseWaitCustomGame.time) < 300.0 then
                        fullCg = PendingBaseWaitCustomGame.text
                    elseif PendingCustomGame and PendingCustomGame.lvl == lvl and (now - PendingCustomGame.time) < 30.0 then
                        fullCg = PendingCustomGame.text
                    end
                    -- NOTE: Never fall back to ExportHostCustomGameText(gi) here! Inside LoadLevelStream,
                    -- SC2_BroadcastLoadLevelStream runs BEFORE `CurrentCustomgameSeting = Customgame`, so GI still holds
                    -- the PREVIOUS stage's setting!
                    if type(fullCg) == "string" and #fullCg > 20 then
                        local fullArea = SummarizeCustomGameText(fullCg)
                        if CustomgameTextP then
                            pcall(function() CustomgameTextP:set(fullCg) end)
                            local rbCg = ToLuaStr(CustomgameTextP:get())
                            local rbArea = SummarizeCustomGameText(rbCg)
                            if #rbCg >= math.min(20, #fullCg) and rbArea == fullArea then
                                patchedInPlace = true
                                cgTxt = fullCg
                            else
                                -- Safety net: if Pre-Hook FString:set didn't mutate in-place, immediately follow up with explicit full RPC!
                                cgTxt = fullCg
                                Ctx.Log("MultiExpand: WARN Broadcast CustomgameTextP:set did not mutate in-place for %s (rbLen=%d, rbArea=%s, wantArea=%s) -> scheduling explicit full RPC!",
                                    pcName, #rbCg, rbArea, fullArea)
                                local pcCap, lvlCap, diffCap, gmCap, flCap, seedCap, txtCap = pc, lvl, diff, gm, fl, seed, fullCg
                                DelayOnGameThread(180, function()
                                    if IsRemoteControllerAlive(pcCap) then
                                        pcall(function()
                                            SendingLateJoinRpc = true
                                            pcCap:ClientLoadLevelStream(lvlCap, diffCap, gmCap, flCap, txtCap, seedCap)
                                            SendingLateJoinRpc = false
                                        end)
                                        SendingLateJoinRpc = false
                                    end
                                end)
                            end
                        else
                            cgTxt = fullCg
                        end
                    end
                end

                if not PendingBroadcastSync or (now - PendingBroadcastSync.time) > 2.5 or PendingBroadcastSync.loadLevel ~= lvl then
                    PendingBroadcastSync = {
                        loadLevel = lvl, difficulty = diff, gameMode = gm,
                        flags = fl, customgameText = cgTxt, mapSeed = seed,
                        time = now, syncedAddrs = {},
                    }
                else
                    if cgTxt ~= "" then PendingBroadcastSync.customgameText = cgTxt end
                    if seed ~= 0 then PendingBroadcastSync.mapSeed = seed end
                    PendingBroadcastSync.flags = fl
                end
                PendingBroadcastSync.syncedAddrs[addr] = true

                if ActiveStageSync and ActiveStageSync.loadLevel == lvl then
                    ActiveStageSync.flags = fl
                    if cgTxt ~= "" then ActiveStageSync.customgameText = cgTxt end
                    if seed ~= 0 then ActiveStageSync.mapSeed = seed end
                    ActiveStageSync.syncedAddrs[addr] = true
                end
                local cgArea, cgMags = SummarizeCustomGameText(cgTxt)
                Ctx.Log("MultiExpand: Captured Broadcast ClientLoadLevelStream -> %s (lvl=%d, diff=%d, gm=%d, flags=0x%X, seed=%d, cgLen=%d[raw=%d,%s], patched=%s, cgArea=%s, cgMags=%d)",
                    pcName, lvl, diff, gm, fl, seed, #cgTxt, rawCgLen, rawArea, tostring(patchedInPlace), cgArea, cgMags)
            end)
        end
    )

    -- Track active non-Loading Story / Result wait barriers (Widget_GoalResult_C.SC2_ResultGo, cutscenes, etc.)
    local function RecordHostStoryWait(TargetP, EventNameP)
        if not Ctx.IsRoomHost() then return end

        pcall(function()
            local tgt = TargetP and TargetP:get() or nil
            local evStr = ToLuaStr(EventNameP)
            if (not Ctx.SafeIsValid(tgt)) or evStr == "" then return end
            local clsName = ""
            pcall(function()
                local c = tgt:GetClass()
                if Ctx.SafeIsValid(c) then clsName = ToLuaStr(c:GetFName()) end
            end)
            if clsName == "" then return end
            local keyStr = clsName .. "." .. evStr
            if keyStr:sub(1, 8) == "Loading." then return end
            local now = os.clock()
            local localPC = select(1, GetAllControllers())
            local localAddr = Ctx.SafeIsValid(localPC) and localPC:GetAddress() or 0
            local rec = ActiveStoryWaits[keyStr]
            if not rec then
                rec = {
                    keyStr = keyStr,
                    rawKey = FName(keyStr),
                    target = tgt,
                    eventName = evStr,
                    startedAt = now,
                    hostReadyAt = now,
                    readyAddrs = {},
                    lastWarnAt = 0,
                    autoReleased = false,
                }
                ActiveStoryWaits[keyStr] = rec
            else
                rec.target = tgt
                rec.hostReadyAt = rec.hostReadyAt or now
                rec.autoReleased = false
            end
            if localAddr ~= 0 then rec.readyAddrs[localAddr] = true end
            Ctx.Log("MultiExpand: Host entered StoryWait '%s' (autoSkip=%ds, F6 force-release ready)",
                keyStr, M.GetResultWaitAutoSkipSec())
        end)
    end

    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2StoryLibrary:SC2_WaitForAllPlayers",
        function() end,
        function(self, TargetP, EventNameP)
            RecordHostStoryWait(TargetP, EventNameP)
        end
    )
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2StoryLibrary:SC2_WaitForAllPlayersInLevel",
        function() end,
        function(self, TargetP, EventNameP)
            RecordHostStoryWait(TargetP, EventNameP)
        end
    )

    -- Clear tracked StoryWait when localPC receives release cleanly
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2PlayerController:ClientSC2StoryRelease",
        function() end,
        function(self, KeyP)
            pcall(function()
                local pc = self and self:get() or nil
                if Ctx.SafeIsValid(pc) and pc:IsLocalController() == true then
                    local keyStr = ToLuaStr(KeyP)
                    if keyStr ~= "" and ActiveStoryWaits[keyStr] then
                        ActiveStoryWaits[keyStr] = nil
                    end
                end
            end)
        end
    )

    -- Track when Host's own SC2LoadingGateSubsystem finishes simultaneous loading!
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2LoadingGateSubsystem:SC2_HandleAllLoaded",
        function() end,
        function()
            if Ctx.IsRoomHost() and ActiveStageSync then
                HostLoadingGateReleased = true
                Ctx.Log("MultiExpand: Host SC2LoadingGate released (SC2_HandleAllLoaded)")
            end
        end
    )

    -- CRITICAL FIX FOR:
    --   1. F4 FORCE-RESYNC & MID-GAME LATE-JOIN INFINITE LOADING ("Loading.*" keys)
    --   2. RESULT SCREEN / STORY WAIT AFK/TROLL TRACKING (non-"Loading.*" keys like "Widget_GoalResult_C.SC2_ResultGo")
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2PlayerController:ServerSC2StoryReady",
        function() end,
        function(self, KeyP)
            if not Ctx.IsRoomHost() then return end

            local pc = nil
            pcall(function() if self then pc = self:get() end end)
            if not IsActorAlive(pc) then return end
            local isLoc = false
            pcall(function() isLoc = (pc:IsLocalController() == true) end)
            local rawKey = nil
            pcall(function() if KeyP then rawKey = KeyP:get() end end)
            local keyStr = ToLuaStr(rawKey ~= nil and rawKey or KeyP)
            if keyStr == "" then return end

            local now = os.clock()
            local addr = pc:GetAddress()

            -- Branch A: Non-Loading Story / Result Wait Barrier (e.g. Widget_GoalResult_C.SC2_ResultGo)
            if keyStr:sub(1, 8) ~= "Loading." then
                local rec = ActiveStoryWaits[keyStr]
                if not rec then
                    rec = {
                        keyStr = keyStr,
                        rawKey = rawKey or FName(keyStr),
                        target = nil,
                        eventName = "",
                        startedAt = now,
                        hostReadyAt = isLoc and now or nil,
                        readyAddrs = {},
                        lastWarnAt = 0,
                        autoReleased = false,
                    }
                    ActiveStoryWaits[keyStr] = rec
                elseif isLoc and rec.hostReadyAt == nil then
                    rec.hostReadyAt = now
                end
                if rawKey ~= nil then rec.rawKey = rawKey end
                rec.readyAddrs[addr] = true
                Ctx.Log("MultiExpand: StoryReady '%s' from %s (isHost=%s)", keyStr, GetPCName(pc), tostring(isLoc))
                return
            end

            -- Branch B: Loading Gate ("Loading.<seed>" / "Loading.0")
            if Ctx.Config.multiExpandMode ~= 1 or isLoc or (not IsRemoteControllerAlive(pc)) then return end
            LastLoadingGateKeyByAddr[addr] = rawKey or keyStr
            ReadyForCurrentStage[addr] = true
            local entry = LateJoinTracked[addr]
            local recentResync = (now - LastForceResyncTime) < 60.0
            local hostSettledInBase = (not ActiveStageSync) and (now >= BaseTransitionUntil) and (not IsStageSublevelStillLoaded())
            local hostPostGate = ActiveStageSync and (
                HostLoadingGateReleased == true
                or (ActiveStageSync.stageStarted == true and (now - (ActiveStageSync.stageStartTime or ActiveStageSync.startTime or 0)) >= 20.0)
                or (now - (ActiveStageSync.startTime or 0)) >= 45.0
            )

            -- Only auto-release when this guest is resyncing/late-joining OR Host's own loading gate already finished!
            -- Normal simultaneous stage loads (all players loading together) stay untouched on vanilla SC2StorySubsystem.
            if entry or recentResync or hostPostGate or hostSettledInBase then
                local okRel, errRel = pcall(function()
                    if rawKey ~= nil then
                        pc:ClientSC2StoryRelease(rawKey)
                    else
                        pc:ClientSC2StoryRelease(FName(keyStr))
                    end
                end)
                if entry then
                    entry.releasedGate = true
                    entry.releasedAt = now
                end
                Ctx.Log("MultiExpand: Auto-released LoadingGate '%s' for %s (ok=%s, lateOrResync=%s, recentF7=%s, postGate=%s, inBase=%s%s)",
                    keyStr, GetPCName(pc), tostring(okRel), tostring(entry ~= nil), tostring(recentResync),
                    tostring(hostPostGate == true), tostring(hostSettledInBase == true),
                    okRel and "" or (", err=" .. tostring(errRel)))
            end
        end
    )

    -- Fix 5+ players pushed +600cm into solid walls by vanilla SC2_PlaceRemotePlayersAtStart!
    -- Also trigger Marathon Next-Floor Auto-Revive for any eliminated/Snail player entering Floor 2+.
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2NetLibrary:SC2_PlaceRemotePlayersAtStart",
        function() end,
        function(self, WorldCtxP, StartActorP)
            if not Ctx.IsRoomHost() then return end

            if ActiveStageSync and LJ.marathonRevive then
                local syncSnap = ActiveStageSync
                DelayOnGameThread(700, function()
                    if ActiveStageSync == syncSnap then
                        pcall(LJ.RunMarathonFloorRevive, Ctx.GetGameInstance(), "Start700ms")
                    end
                end)
                DelayOnGameThread(2200, function()
                    if ActiveStageSync == syncSnap then
                        pcall(LJ.RunMarathonFloorRevive, Ctx.GetGameInstance(), "Start2200ms")
                    end
                end)
            end

            if Ctx.Config.multiExpandMode ~= 1 then return end

            if (not ActiveStageSync) and (not IsStageSublevelStillLoaded()) then
                -- Base finished streaming in and placed players cleanly -> end BaseTransitionUntil grace early & ensure countdown is dead!
                BaseTransitionUntil = 0
                CleanupStrayCountdownAndGoalState(true, true)
            end
            local sa = nil
            pcall(function() if StartActorP then sa = StartActorP:get() end end)
            FixStageStartOverflowPlayers(sa)
            DelayOnGameThread(350, function()
                pcall(FixStageStartOverflowPlayers, sa)
            end)
        end
    )

    -- Fix 5+ player spawn clipping on login / Base restart
    Ctx.RegisterHookOnce("/Script/Engine.GameModeBase:K2_OnRestartPlayer",
        function() end,
        function(self, NewPlayerP)
            if Ctx.Config.multiExpandMode ~= 1 or not Ctx.IsRoomHost() then return end
            local pc = nil
            pcall(function() if NewPlayerP then pc = NewPlayerP:get() end end)
            if not Ctx.SafeIsValid(pc) then return end
            local isLoc = false
            pcall(function() isLoc = pc:IsLocalController() == true end)
            if isLoc then return end
            CtrlCache.time = -100
            -- Immediately boost NetBandwidth whenever a new guest logs in/restarts so UE5 UpdateNetSpeeds never throttles them to 4 KB/s!
            OptimizeMultiplayerNetBandwidth(true)
            DelayOnGameThread(220, function()
                if Ctx.SafeIsValid(pc) then
                    if ActiveStageSync then
                        pcall(RunHostMonitorTick)
                    elseif (os.clock() >= BaseTransitionUntil) and (not IsStageSublevelStillLoaded()) then
                        pcall(FixBasePlayerOverlap, pc)
                    end
                    pcall(OptimizeMultiplayerNetBandwidth, true)
                end
            end)
        end
    )

    -- Track collected Magatamas & revert duplicate/overflow counts caused by mid-game joiners (preserves altar offering!)
    -- Note: In Multiplayer, every Magatama pickup (Host & Guest) executes SC2_MagatamaTakenRun (BP-Post fires AFTER AddMagatama).
    Ctx.RegisterHookOnce("/Game/BluePrints/Interaction/BP_Magatama.BP_Magatama_C:SC2_MagatamaTakenRun", function(selfP)
        if not Ctx.IsRoomHost() or not ActiveStageSync then return end
        local gi = Ctx.GetGameInstance()
        local gs = Ctx.GetGameState()
        if not Ctx.SafeIsValid(gi) or not Ctx.SafeIsValid(gs) then return end
        if not Ctx.IsMultiplayer(gi) then return end
        local mag = nil
        pcall(function() mag = selfP:get() end)
        if not Ctx.SafeIsValid(mag) then return end
        local loc = GetActorLoc(mag)
        local addr = mag:GetAddress()
        local now = os.clock()
        local prevTime = LJ.GetTakenMagTime(addr, loc)
        local curMag = 0
        pcall(function() curMag = tonumber(gs.MagatamaAmounts) or 0 end)
        local cap = LJ.GetRequiredMagatamaCap(gi)

        if prevTime ~= nil and (now - prevTime) > 0.5 then
            -- Duplicate pickup of an already-collected Magatama (e.g. by a mid-game joiner): revert immediately!
            local targetVal = (LJ.lastValidMagCount and LJ.lastValidMagCount > 0) and LJ.lastValidMagCount or math.max(0, curMag - 1)
            if cap and targetVal > cap then targetVal = cap end
            if curMag > targetVal then
                pcall(function() gs.MagatamaAmounts = targetVal end)
                LJ.BroadcastMagatamaAmountToGuests(gs, targetVal, true)
                Ctx.Log("MultiExpand: Reverted duplicate late-join Magatama pickup (%d -> %d)", curMag, targetVal)
            end
            if loc then
                local _, remotes = GetAllControllers()
                for _, rpc in ipairs(remotes) do LJ.HideTakenMagatamaOnGuest(rpc, loc) end
            end
            local syncSnap = ActiveStageSync
            DelayOnGameThread(60, function()
                if ActiveStageSync ~= syncSnap then return end
                local gsNow = Ctx.GetGameState()
                if not Ctx.SafeIsValid(gsNow) then return end
                local afterMag = 0
                pcall(function() afterMag = tonumber(gsNow.MagatamaAmounts) or 0 end)
                if afterMag > targetVal then
                    pcall(function() gsNow.MagatamaAmounts = targetVal end)
                    LJ.BroadcastMagatamaAmountToGuests(gsNow, targetVal, true)
                end
            end)
        else
            LJ.RecordTakenMagatama(mag, loc, now)
            if cap and curMag > cap then
                pcall(function() gs.MagatamaAmounts = cap end)
                curMag = cap
                LJ.BroadcastMagatamaAmountToGuests(gs, cap, true)
                LJ.magCapSynced = cap
                LJ.magLastBroadcastAt = now
            end
            LJ.lastValidMagCount = curMag
        end
    end)
    Ctx.RegisterHookOnce("/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:AddMagatama", function(selfP, ResetP, DebugGetAllP)
        if not Ctx.IsRoomHost() then return end

        local isReset = false
        pcall(function() isReset = (ResetP:get() == true) end)
        if isReset then
            LJ.ResetMagState()
            return
        end
        if not ActiveStageSync then return end
        local gs = nil
        pcall(function() gs = selfP:get() end)
        local syncSnap = ActiveStageSync
        DelayOnGameThread(60, function()
            if ActiveStageSync == syncSnap then
                LJ.EnforceMagatamaCapAndBroadcast(Ctx.GetGameInstance(), Ctx.SafeIsValid(gs) and gs or Ctx.GetGameState(), "AddMagatama")
            end
        end)
    end)
    Ctx.RegisterHookOnce("/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:StartLevel", function()
        InvUI.ResetStageTracking()
        MizuchiFix.Reset()
        if Ctx.IsRoomHost() then LJ.ResetMagState() end
    end)
    -- Relay Magatama Challenge Time-Up / Quit from Host to all Vanilla Guests so everyone enters Result together!
    Ctx.RegisterHookOnce("/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:MagatamaCharengeGameOver", function(selfP)
        if not Ctx.IsRoomHost() or not ActiveStageSync then return end
        local gi = Ctx.GetGameInstance()
        if not Ctx.SafeIsValid(gi) or (tonumber(gi.CurrentGameMode) or 0) ~= 1 then return end
        if LJ.magGameOverRelayedSync == ActiveStageSync then return end
        LJ.magGameOverRelayedSync = ActiveStageSync
        local gs = nil
        pcall(function() gs = selfP:get() end)
        if not Ctx.SafeIsValid(gs) then gs = Ctx.GetGameState() end
        if not Ctx.SafeIsValid(gs) then return end
        local _, remotes = GetAllControllers()
        for _, pc in ipairs(remotes) do
            pcall(function()
                pc:ClientSC2Call(gs, FName("MagatamaCharengeGameOver"), {}, {})
            end)
        end
        Ctx.Log("MultiExpand: Relayed MagatamaCharengeGameOver to %d remote guest(s)", #remotes)
    end)
    Ctx.RegisterHookOnce("/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:MagatamaCharengeQuit", function(selfP)
        if not Ctx.IsRoomHost() or not ActiveStageSync then return end
        local gi = Ctx.GetGameInstance()
        if not Ctx.SafeIsValid(gi) or (tonumber(gi.CurrentGameMode) or 0) ~= 1 then return end
        if LJ.magQuitRelayedSync == ActiveStageSync then return end
        LJ.magQuitRelayedSync = ActiveStageSync
        local gs = nil
        pcall(function() gs = selfP:get() end)
        if not Ctx.SafeIsValid(gs) then gs = Ctx.GetGameState() end
        if not Ctx.SafeIsValid(gs) then return end
        local _, remotes = GetAllControllers()
        for _, pc in ipairs(remotes) do
            pcall(function()
                pc:ClientSC2Call(gs, FName("MagatamaCharengeQuit"), {}, {})
            end)
        end
        Ctx.Log("MultiExpand: Relayed MagatamaCharengeQuit to %d remote guest(s)", #remotes)
    end)
end

-- Returns true ONLY when a remote Guest has finished map streaming/generation and is safe to receive stage gimmick RPCs.
-- Prevents sending ClientSC2Call / ClientSC2Spawn into a mid-loading late-joiner (which causes UE5 OutReliable overflow / crash!).
function M.IsGuestReadyForStageRpcs(pc)
    if not Ctx or not Ctx.SafeIsValid(pc) then return false end
    if not ActiveStageSync then return true end
    local addr = pc:GetAddress()
    if not ActiveStageSync.syncedAddrs[addr] then return false end
    local entry = LateJoinTracked[addr]
    if entry and (not entry.doorSynced) then return false end
    local now = os.clock()
    if (not entry) and (not ReadyForCurrentStage[addr]) and (not HostLoadingGateReleased)
        and ((now - (ActiveStageSync.startTime or 0)) < 40.0) then
        return false
    end
    return true
end

function M.ApplyVoiceQualityMode(reinitMic)
    if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then return false, 16000, 20000, 1 end
    local mode = 1
    if Ctx and Ctx.Config and Ctx.Config.voiceQualityMode ~= nil then
        mode = math.floor((tonumber(Ctx.Config.voiceQualityMode) or 1) + 0.5)
        if mode < 0 then mode = 0 elseif mode > 2 then mode = 2 end
    end
    local ok, rate, br, cplx = false, (mode == 1 and 48000 or (mode == 2 and 24000 or 16000)), (mode == 1 and 40000 or (mode == 2 and 32000 or 20000)), (mode == 1 and 6 or (mode == 2 and 5 or 1))
    if type(SC2Native_SetVoiceQuality) == "function" then
        local cOk, rOk, rRate, rBr, rCplx = pcall(SC2Native_SetVoiceQuality, mode)
        if cOk and rOk then
            ok = true
            rate = tonumber(rRate) or rate
            br   = tonumber(rBr)   or br
            cplx = tonumber(rCplx) or cplx
        end
    end

    -- Apply lightweight local voice CVars (low-latency jitter buffer + clean gentle noise gate)
    pcall(function()
        local gi = Ctx and Ctx.GetGameInstance and Ctx.GetGameInstance() or nil
        local ksl = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
        if Ctx and Ctx.SafeIsValid(gi) and Ctx.SafeIsValid(ksl) and ksl.ExecuteConsoleCommand then
            if mode == 0 then
                ksl:ExecuteConsoleCommand(gi, "voice.JitterBufferDelay 0.05", nil)
                ksl:ExecuteConsoleCommand(gi, "voice.MicNoiseGateThreshold 0.001", nil)
            else
                ksl:ExecuteConsoleCommand(gi, "voice.JitterBufferDelay 0.04", nil)
                ksl:ExecuteConsoleCommand(gi, "voice.MicNoiseGateThreshold 0.004", nil)
            end
        end
    end)

    -- If toggled live while mic is already open, cycle mic off/on cleanly so capture + Opus encoder recreate at new rate!
    if reinitMic then
        pcall(function()
            local gi = Ctx and Ctx.GetGameInstance and Ctx.GetGameInstance() or nil
            local vlib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2VoiceChatLibrary")
            if Ctx and Ctx.SafeIsValid(gi) and Ctx.SafeIsValid(vlib)
                and vlib.SC2_IsVoiceMicEnabled and vlib.SC2_SetVoiceMicEnabled
                and vlib:SC2_IsVoiceMicEnabled(gi) == true then
                vlib:SC2_SetVoiceMicEnabled(gi, false)
                DelayOnGameThread(120, function()
                    pcall(function()
                        local gi2 = Ctx and Ctx.GetGameInstance and Ctx.GetGameInstance() or nil
                        local vlib2 = StaticFindObject("/Script/ShadowCorridor2.Default__SC2VoiceChatLibrary")
                        if Ctx and Ctx.SafeIsValid(gi2) and Ctx.SafeIsValid(vlib2) and vlib2.SC2_SetVoiceMicEnabled then
                            vlib2:SC2_SetVoiceMicEnabled(gi2, true)
                        end
                    end)
                end)
            end
        end)
    end
    return ok, rate, br, cplx
end

function M.ApplyVoiceFilterMode()
    if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then return false, 0, 0 end
    local ng = 2
    local ptt = 0
    if Ctx and Ctx.Config then
        if Ctx.Config.voiceNoiseGate ~= nil then
            ng = math.floor((tonumber(Ctx.Config.voiceNoiseGate) or 2) + 0.5)
            if ng < 0 then ng = 0 elseif ng > 3 then ng = 3 end
        end
        if Ctx.Config.voicePttMode ~= nil then
            ptt = (tonumber(Ctx.Config.voicePttMode) == 1) and 1 or 0
        end
    end
    local ok, outNg, outPtt = false, ng, ptt
    if type(SC2Native_SetVoiceFilter) == "function" then
        local cOk, rOk, rNg, rPtt = pcall(SC2Native_SetVoiceFilter, ng, ptt)
        if cOk and rOk then
            ok = true
            outNg  = tonumber(rNg)  or ng
            outPtt = tonumber(rPtt) or ptt
        end
    end
    -- Sync UE5 voice noise gate CVar conservatively so native capture floor matches
    pcall(function()
        local gi = Ctx and Ctx.GetGameInstance and Ctx.GetGameInstance() or nil
        local ksl = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
        if Ctx and Ctx.SafeIsValid(gi) and Ctx.SafeIsValid(ksl) and ksl.ExecuteConsoleCommand then
            local thr = (ng == 0 and "0.001") or (ng == 1 and "0.004") or (ng == 2 and "0.008") or "0.015"
            ksl:ExecuteConsoleCommand(gi, "voice.MicNoiseGateThreshold " .. thr, nil)
        end
    end)
    return ok, outNg, outPtt
end

function M.ApplyConnectionTimeout(seconds)
    local sec = math.floor(tonumber(seconds) or 180)
    if sec < 60 then sec = 60 end
    if sec > 600 then sec = 600 end
    local nativeOk, appliedSec = false, sec
    if type(SC2Native_SetBaseJoinTimeout) == "function" then
        local cOk, rOk, rSec = pcall(SC2Native_SetBaseJoinTimeout, sec)
        if cOk and rOk then
            nativeOk = true
            appliedSec = tonumber(rSec) or sec
        end
    end
    local fSec = appliedSec + 0.0
    local function tuneNetDriverTimeout(nd)
        if not (Ctx and Ctx.SafeIsValid(nd)) then return end
        local fn = ""
        pcall(function() fn = nd:GetFullName() end)
        if type(fn) == "string" and fn:find("DemoNetDriver", 1, true) then return end
        pcall(function()
            if (tonumber(nd.InitialConnectTimeout) or 0) < fSec then
                nd.InitialConnectTimeout = fSec
            end
            if (tonumber(nd.ConnectionTimeout) or 0) < fSec then
                nd.ConnectionTimeout = fSec
            end
        end)
    end
    for _, cdoPath in ipairs({
        "/Script/Engine.Default__NetDriver",
        "/Script/OnlineSubsystemUtils.Default__IpNetDriver",
        "/Script/SocketSubsystemEOS.Default__NetDriverEOS",
    }) do
        pcall(function() tuneNetDriverTimeout(StaticFindObject(cdoPath)) end)
    end
    pcall(function()
        local drivers = FindAllOf("NetDriver")
        if type(drivers) == "table" then
            for _, nd in ipairs(drivers) do tuneNetDriverTimeout(nd) end
        end
    end)
    return nativeOk, appliedSec
end

function M.Init(ctx)
    Ctx = ctx

    M.ApplyConnectionTimeout(180)
    EnsureNativeHelperApplied()
    if not NativeInitApplied then
        Ctx.Log("MultiExpand: Waiting for SC2_LobbyNative (or Pure-Lua fallback if DLL not loaded)")
    end

    -- 650ms game-thread monitor for late-join sync, chat translation, anti-void rescue & player no-block
    LoopOnGameThread(650, function()
        local ok, err = pcall(RunHostMonitorTick)
        if not ok then
            local now = os.clock()
            if now - LastMonitorErrTime >= 5.0 then
                LastMonitorErrTime = now
                if Ctx and Ctx.Log then
                    Ctx.Log("MultiExpand: ERROR in RunHostMonitorTick: %s", tostring(err))
                end
            end
        end
    end)

    -- Host/Local hotkeys: F3 (Reopen Lobby / Accept Waiting Late-Joiners), F4 (Force Resend Stage Sync), F5 (Gather/Unstuck All), F6 (Force Release Result/Story Wait), F7 (Local Playable Recovery)
    pcall(function()
        RegisterKeyBind(Key.F3, function()
            ExecuteInGameThread(function()
                if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then
                    if Ctx.NotifyOutdatedMod then Ctx.NotifyOutdatedMod(true) end
                    return
                end
                pcall(M.HostManualReopenOrPulseLobby)
            end)
        end)
    end)
    pcall(function()
        RegisterKeyBind(Key.F4, function()
            ExecuteInGameThread(function()
                if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then
                    if Ctx.NotifyOutdatedMod then Ctx.NotifyOutdatedMod(true) end
                    return
                end
                pcall(M.HostForceResyncVoidGuests)
            end)
        end)
    end)
    pcall(function()
        RegisterKeyBind(Key.F5, function()
            ExecuteInGameThread(function()
                if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then
                    if Ctx.NotifyOutdatedMod then Ctx.NotifyOutdatedMod(true) end
                    return
                end
                pcall(M.HostGatherAndUnstuckAll)
            end)
        end)
    end)
    pcall(function()
        RegisterKeyBind(Key.F6, function()
            ExecuteInGameThread(function()
                if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then
                    if Ctx.NotifyOutdatedMod then Ctx.NotifyOutdatedMod(true) end
                    return
                end
                pcall(function() M.HostForceReleaseResultWait(false) end)
            end)
        end)
    end)
    pcall(function()
        RegisterKeyBind(Key.F7, function()
            ExecuteInGameThread(function()
                if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then
                    if Ctx.NotifyOutdatedMod then Ctx.NotifyOutdatedMod(true) end
                    return
                end
                pcall(function() M.LocalForcePlayableRecovery(false) end)
            end)
        end)
    end)
end

return M
