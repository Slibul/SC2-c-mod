-- =============================================================================
-- SC2_CustomMarathonMod: Chaos Kagura Bell (혼돈의 카구라 방울 - SC1 Port)
-- Host-usable multiplayer fun mode faithfully ported from Shadow Corridor 1:
--   - Default: OFF (toggle via Admin Mode F1, or Settings -> Gameplay if Moustache Dandy unlocked)
--   - When ON: removes local Lighter; Right-Click / Mouse 4 / Mouse 5 / Numpad 0 shakes bell
--   - When OFF: restores local Lighter
--   - Cooldown: 2.0s default / 0s when wearing Hibana's Mask (Men_Zouonna)
--   - Trigger chance: 5% (1/20) per shake
--   - 12-slot non-repeating MultiGate per stage (exact SC1 pool)
--   - Hard-blocked on Title Screen, Score Attack, Outdated Mod, menus, and text input
-- =============================================================================

local M = {}

local Ctx = nil

local function T(key, ...)
    if Ctx and Ctx.T then return Ctx.T(key, ...) end
    if select("#", ...) > 0 then
        local ok, s = pcall(string.format, key, ...)
        if ok then return s end
    end
    return key
end

local function DelayOnGameThread(ms, fn)
    if type(ExecuteInGameThreadWithDelay) == "function" then
        ExecuteInGameThreadWithDelay(ms, fn)
    else
        ExecuteWithDelay(ms, function()
            ExecuteInGameThread(fn)
        end)
    end
end

-- Verified SC2 UE 5.8.3 asset paths (from pak index & CXXHeaderDump)
local ASSETS = {
    SFX_BELL       = "/Game/Sounds/SE/Enemy/Kagurasuzu/Bell.Bell",
    SFX_BELL_PROC  = "/Game/Sounds/SE/Enemy/Kagurasuzu/Bell_Running.Bell_Running",
    SM_RAKUGAKI    = "/Game/Mesh/Props/RAkugaki_Hotaruya.RAkugaki_Hotaruya",
    MAT_RAKUGAKI   = "/Game/Materials/Master/M_Rakugaki_Hotaruya.M_Rakugaki_Hotaruya",
    BP_ITEM        = "/Game/BluePrints/Interaction/BP_Item.BP_Item_C",
    MASKS = {
        "/Game/Mesh/Props/Men_Zouonna.Men_Zouonna",
        "/Game/Mesh/Props/Men_Okina.Men_Okina",
        "/Game/Mesh/Props/Kuro_Men.Kuro_Men",
    },
    ENEMIES = {
        { path = "/Game/BluePrints/Enemy/MainEnemy/BP_Enemy_Kagurasuzu.BP_Enemy_Kagurasuzu_C", name = "카구라 방울의 배회자" },
        { path = "/Game/BluePrints/Enemy/MainEnemy/BP_Enemy_Haikara.BP_Enemy_Haikara_C",       name = "하이카라" },
        { path = "/Game/BluePrints/Enemy/MainEnemy/BP_Enemy_Uzunomai.BP_Enemy_Uzunomai_C",     name = "소용돌이 춤을 추는 자" },
        { path = "/Game/BluePrints/Enemy/MainEnemy/BP_Enemy_TeruTeru.BP_Enemy_TeruTeru_C",     name = "테루테루보즈" },
        { path = "/Game/BluePrints/Enemy/MainEnemy/BP_Enemy_Kuon.BP_Enemy_Kuon_C",             name = "영원의 배회자" },
        { path = "/Game/BluePrints/Enemy/MainEnemy/BP_Enemy_MenBall.BP_Enemy_MenBall_C",       name = "가라가라" },
        { path = "/Game/BluePrints/Enemy/MainEnemy/BP_Enemy_Musebime.BP_Enemy_Musebime_C",     name = "울부짖는 여인" },
        { path = "/Game/BluePrints/Enemy/MainEnemy/BP_Enemy_Sion.BP_Enemy_Sion_C",             name = "시온" },
    },
}

-- Exact SC1 12-slot MultiGate (Random=True, Loop=False):
--   1. ZingiBakutiku
--   2. ZingiWarp            (exploration stages only)
--   3. ZingiAddEnemies      (exploration stages only)
--   4. ZingiFlashLight
--   5. ZingiTurnOffAllLights
--   6. ZingiTurnOnAllLights
--   7. ZingiStopEnemies
--   8. ZingiRakugaki #1     (3/12 = 25%)
--   9. ZingiRakugaki #2
--  10. ZingiRakugaki #3
--  11. ZingiMen             (10 Noh masks fountain)
--  12. UseMotherLight       (exploration stages only -> Senrigan)
local FULL_POOL_12 = {
    "bakutiku",
    "warp",
    "add_enemy",
    "flashlight",
    "lights_off",
    "lights_on",
    "stop_enemies",
    "rakugaki",
    "rakugaki",
    "rakugaki",
    "men",
    "mother_light",
}

local State = {
    enabled           = false, -- Always defaults to OFF
    levelEpoch        = 0,
    lastLevel         = -1,
    lastShakeAt       = 0.0,
    lastRemoteSfxAt   = 0.0,
    lastGuestNoticeAt = 0.0,
    remainingPool     = {},
    poolInitialized   = false,
    bellLightActor    = nil,
    bellLightSeq      = 0,
    glitchSeq         = 0,
    savedPostProcess  = nil,
    spawnedProps      = {},
    spawnedEnemies    = {},
    savedLightState   = {}, -- [actorAddr] = { actor, plVis, plInt, subVis, subInt, rectVis, rectInt }
    guestPrewarmedAt  = {}, -- [pcAddr] = os.clock()
    cachedLocalPC     = nil,
}

-- Verified Struct_Item_Inventry field name & Struct_AllCaltas Hige Dandy field name
local PROP_INV_ITEM_TYPE = "Item_2_6AF8120D4091BB0F911B839D20C8C143"
local PROP_CALTA_HIGE    = "Explore_Hige_161_AF9F234440922A4FA16C21867273B335"
local ITEM_ID_LIGHTER    = 11
local INV_CAT_LIGHT      = 1 -- Enum_ItemCategoryType_Inventry::NewEnumerator2 (LightItem) verified from jmap

-- =============================================================================
-- Safe Helpers
-- =============================================================================
local function IsActorAlive(a)
    if not (Ctx and Ctx.SafeIsValid and Ctx.SafeIsValid(a)) then return false end
    local ok, valid = pcall(function() return a:IsValid() end)
    if not (ok and valid) then return false end
    local ok2, pend = pcall(function() return a:IsActorBeingDestroyed() end)
    if ok2 and pend then return false end
    return true
end

local function DestroyActorSafe(a)
    if not IsActorAlive(a) then return end
    pcall(function() a:K2_DestroyActor() end)
end

local function LoadObjectSafe(path)
    local obj = StaticFindObject(path)
    if Ctx.SafeIsValid(obj) then return obj end
    pcall(function() LoadAsset(path) end)
    obj = StaticFindObject(path)
    if Ctx.SafeIsValid(obj) then return obj end
    return nil
end

local function IsScoreAttackActive(gi)
    if not Ctx.SafeIsValid(gi) then return false end
    local gm = tonumber(gi.CurrentGameMode)
    if gm == nil then gm = tonumber(gi.GameMode) or -1 end
    return gm == (Ctx.GAMEMODE_CHARANGE or 4)
end

local function HasLighterInInventory(ps)
    if not Ctx.SafeIsValid(ps) then return false, false end
    local hasLighter = false
    local isHoldingLighter = false
    pcall(function()
        local arr = ps.ItemInventry_Light
        if not arr then return end
        local curSlot = tonumber(ps.CurrentLightItemSlot) or 0
        if arr.ForEach then
            local idx0 = 0
            arr:ForEach(function(_, elem)
                local entry = elem and elem:get() or nil
                if entry then
                    local itId = tonumber(entry[PROP_INV_ITEM_TYPE]) or 0
                    if itId == ITEM_ID_LIGHTER then
                        hasLighter = true
                        if idx0 == curSlot then
                            isHoldingLighter = true
                        end
                    end
                end
                idx0 = idx0 + 1
            end)
        end
    end)
    return hasLighter, isHoldingLighter
end

local function IsAnyUiBlockingInput(pc, gs, curLvl)
    if Ctx and Ctx.IsAdminPanelOpen and Ctx.IsAdminPanelOpen() then return true end
    local cursorShown = false
    if Ctx.SafeIsValid(pc) then
        pcall(function() cursorShown = pc.bShowMouseCursor == true end)
    end
    if cursorShown then return true end
    local paused = false
    pcall(function()
        local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
        if Ctx.SafeIsValid(gsStatics) and Ctx.SafeIsValid(gs) then
            paused = gsStatics:IsGamePaused(gs) == true
        end
    end)
    if paused then return true end
    local menuOpen = false
    pcall(function()
        local lvl = tonumber(curLvl) or 0
        local list
        if lvl >= 4 then
            local isGoal = false
            if Ctx.SafeIsValid(gs) then
                pcall(function() isGoal = (gs.IsGoal == true) end)
            end
            list = isGoal
                and { "Widget_OptionMenu_C", "Widget_CaltaSetting_Optional_C", "Widget_GoalResult_C", "Widget_Marason_Result_C", "Widget_Marason_Result_Dead_C" }
                or  { "Widget_OptionMenu_C", "Widget_CaltaSetting_Optional_C" }
        else
            list = {
                "Widget_OptionMenu_C",
                "Widget_LevelSelect_C",
                "Widget_CustomGame_C",
                "Widget_CaltaSetting_C",
                "Widget_CaltaSetting_Optional_C",
                "Widget_GoalResult_C",
                "Widget_Marason_Result_C",
                "Widget_Marason_Result_Dead_C",
                "SC2LobbyWidget",
            }
        end
        for _, clsName in ipairs(list) do
            local w = FindFirstOf(clsName)
            if Ctx.SafeIsValid(w) then
                local inVp = false
                pcall(function() inVp = w:IsInViewport() == true end)
                if inVp then
                    local vis = 0
                    pcall(function() vis = tonumber(w:GetVisibility()) or 0 end)
                    if vis ~= 1 and vis ~= 2 then -- not Collapsed / Hidden
                        menuOpen = true
                        return
                    end
                end
            end
        end
    end)
    return menuOpen
end

local function IsTextInputFocused()
    local focused = false
    pcall(function()
        for _, clsName in ipairs({ "EditableTextBox", "EditableText", "MultiLineEditableTextBox", "MultiLineEditableText" }) do
            local list = FindAllOf(clsName)
            if type(list) == "table" then
                for _, w in ipairs(list) do
                    if Ctx.SafeIsValid(w) then
                        local hasF = false
                        pcall(function() hasF = w:HasKeyboardFocus() == true end)
                        if hasF then focused = true; return end
                    end
                end
            end
        end
    end)
    return focused
end

local function IsLocalWearingHibanaMask(gi)
    local accStr = ""
    pcall(function()
        if Ctx.SafeIsValid(gi) and Ctx.SafeIsValid(gi.PlayerPawn) then
            local a = gi.PlayerPawn.SC2_AccessoryId
            if a ~= nil then
                accStr = (type(a) == "userdata" and a.ToString) and tostring(a:ToString() or "") or tostring(a)
            end
        end
    end)
    if accStr == "Men_Zouonna" then return true end
    local libStr = ""
    pcall(function()
        if Ctx.SafeIsValid(gi) then
            local lib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2PlayerSkinLibrary")
            if Ctx.SafeIsValid(lib) and lib.SC2_GetMyPlayerSkin then
                local sk = lib:SC2_GetMyPlayerSkin(gi, true)
                if sk ~= nil then
                    local a = sk.AccessoryId
                    if a ~= nil then
                        libStr = (type(a) == "userdata" and a.ToString) and tostring(a:ToString() or "") or tostring(a)
                    end
                end
            end
        end
    end)
    return libStr == "Men_Zouonna"
end

local function GetLocalPCAndPawn(gi)
    local pc, pawn, ps = nil, nil, nil
    if Ctx.SafeIsValid(State.cachedLocalPC) then
        local isLoc = false
        pcall(function() isLoc = State.cachedLocalPC:IsLocalController() == true end)
        if isLoc then pc = State.cachedLocalPC end
    end
    if not Ctx.SafeIsValid(pc) then
        pcall(function()
            local pcs = FindAllOf("SC2PlayerController")
            if type(pcs) == "table" then
                for _, c in ipairs(pcs) do
                    if Ctx.SafeIsValid(c) then
                        local isLoc = false
                        pcall(function() isLoc = c:IsLocalController() == true end)
                        if isLoc then pc = c; State.cachedLocalPC = c; break end
                    end
                end
            end
        end)
    end
    if Ctx.SafeIsValid(pc) then
        pcall(function() pawn = pc:K2_GetPawn() end)
        if not Ctx.SafeIsValid(pawn) then pcall(function() pawn = pc.Pawn end) end
        pcall(function() ps = pc.PlayerState end)
    end
    if (not Ctx.SafeIsValid(pawn)) and Ctx.SafeIsValid(gi) then
        pcall(function() pawn = gi.PlayerPawn end)
    end
    if (not Ctx.SafeIsValid(ps)) and Ctx.SafeIsValid(pawn) then
        pcall(function() ps = pawn.PlayerState end)
    end
    return pc, pawn, ps
end

local function ForEachRemoteGuestPC(fn)
    pcall(function()
        local pcs = FindAllOf("SC2PlayerController")
        if type(pcs) ~= "table" then return end
        for _, pc in ipairs(pcs) do
            if Ctx.SafeIsValid(pc) then
                local isLoc = false
                pcall(function() isLoc = pc:IsLocalController() == true end)
                if not isLoc then
                    pcall(fn, pc)
                end
            end
        end
    end)
end

local function BroadcastModKaguraFX(action, optArg)
    local gi = Ctx.GetGameInstance()
    if not (Ctx.SafeIsValid(gi) and Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost()) then return end
    local args = { tostring(action or "") }
    if optArg ~= nil then args[2] = tostring(optArg) end
    ForEachRemoteGuestPC(function(pc)
        pcall(function()
            pc:ClientSC2Call(nil, FName("SC2_ModKaguraFX"), {}, args)
        end)
    end)
end

local function GetCameraPosAndForward(pawn)
    local loc = { X = 0.0, Y = 0.0, Z = 0.0 }
    local fwd = { X = 1.0, Y = 0.0, Z = 0.0 }
    local yawDeg = 0.0
    if not Ctx.SafeIsValid(pawn) then return loc, fwd, yawDeg end
    local gotCam = false
    pcall(function()
        local cam = pawn.FirstPersonCamera
        if Ctx.SafeIsValid(cam) then
            local cl = cam:K2_GetComponentLocation()
            local cf = cam:GetForwardVector()
            local cr = cam:K2_GetComponentRotation()
            if cl and cf then
                loc = { X = tonumber(cl.X) or 0.0, Y = tonumber(cl.Y) or 0.0, Z = tonumber(cl.Z) or 0.0 }
                fwd = { X = tonumber(cf.X) or 1.0, Y = tonumber(cf.Y) or 0.0, Z = tonumber(cf.Z) or 0.0 }
                yawDeg = cr and (tonumber(cr.Yaw) or 0.0) or 0.0
                gotCam = true
            end
        end
    end)
    if not gotCam then
        pcall(function()
            local al = pawn:K2_GetActorLocation()
            local af = pawn:GetActorForwardVector()
            local ar = pawn:K2_GetActorRotation()
            if al then
                loc = { X = tonumber(al.X) or 0.0, Y = tonumber(al.Y) or 0.0, Z = (tonumber(al.Z) or 0.0) + 55.0 }
            end
            if af then
                fwd = { X = tonumber(af.X) or 1.0, Y = tonumber(af.Y) or 0.0, Z = tonumber(af.Z) or 0.0 }
            end
            if ar then yawDeg = tonumber(ar.Yaw) or 0.0 end
        end)
    end
    return loc, fwd, yawDeg
end

-- =============================================================================
-- Visual & Audio Effects (Bell Sound, Temporary Bell Glow, SC1 Glitch Pulse)
-- =============================================================================
local function PrewarmGuestKaguraAssets(optPC)
    local gi = Ctx and Ctx.GetGameInstance and Ctx.GetGameInstance() or nil
    if not (Ctx and Ctx.SafeIsValid(gi) and Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost()) then return false end
    local objs = {}
    local seen = {}
    local function push(path)
        local o = LoadObjectSafe(path)
        if Ctx.SafeIsValid(o) then
            local a = 0
            pcall(function() a = tonumber(o:GetAddress()) or 0 end)
            if a ~= 0 and not seen[a] then
                seen[a] = true
                objs[#objs + 1] = o
            end
        end
    end
    push(ASSETS.SFX_BELL)
    push(ASSETS.SFX_BELL_PROC)
    push(ASSETS.SM_RAKUGAKI)
    push(ASSETS.MAT_RAKUGAKI)
    for _, mp in ipairs(ASSETS.MASKS) do push(mp) end
    if #objs == 0 then return false end

    local now = os.clock()
    local function warmOne(pc)
        if not IsActorAlive(pc) then return end
        local addr = 0
        pcall(function() addr = tonumber(pc:GetAddress()) or 0 end)
        for i = 1, #objs, 4 do
            local chunk = {}
            for j = i, math.min(#objs, i + 3) do chunk[#chunk + 1] = objs[j] end
            pcall(function()
                -- Target==nil SC2_SetBoolVar is a verified no-op that loads UObjects into UE5 FNetGUIDCache on Vanilla & Modded guests!
                pc:ClientSC2Call(nil, FName("SC2_SetBoolVar"), chunk, {})
            end)
        end
        if addr ~= 0 then State.guestPrewarmedAt[addr] = now end
    end

    if Ctx.SafeIsValid(optPC) then
        warmOne(optPC)
    else
        ForEachRemoteGuestPC(warmOne)
    end
    return true
end

local function SendBell2DSoundToGuestPC(pc, sfx, fallbackLoc)
    if (not IsActorAlive(pc)) or (not Ctx.SafeIsValid(sfx)) then return end
    local pawn = nil
    pcall(function() pawn = pc:K2_GetPawn() end)
    if not Ctx.SafeIsValid(pawn) then pcall(function() pawn = pc.Pawn end) end
    local isSC2Char = false
    if Ctx.SafeIsValid(pawn) then
        local pfn = ""
        pcall(function() pfn = pawn:GetFullName() end)
        if type(pfn) == "string" and pfn:find("BP_Player", 1, true) and (not pfn:find("Snail", 1, true)) then
            isSC2Char = true
        end
    end
    if isSC2Char and IsActorAlive(pawn) then
        -- Official SC2 native 2D local sound RPC (heard clearly across the entire map on Vanilla & Modded guests!)
        local ok = pcall(function()
            pc:ClientSC2Call(pawn, FName("SC2_PlaySound2DLocal"), { sfx }, { "1.0" })
        end)
        if ok then return end
    end
    -- Fallback (e.g. Snail / spectator): play at that guest's own pawn/camera location so they hear it clearly too
    local gLoc = nil
    if Ctx.SafeIsValid(pawn) then
        pcall(function()
            local al = pawn:K2_GetActorLocation()
            if al then gLoc = { X = tonumber(al.X) or 0, Y = tonumber(al.Y) or 0, Z = tonumber(al.Z) or 0 } end
        end)
    end
    if not gLoc then
        pcall(function()
            local cm = pc.PlayerCameraManager
            if Ctx.SafeIsValid(cm) and cm.GetCameraLocation then
                local cl = cm:GetCameraLocation()
                if cl then gLoc = { X = tonumber(cl.X) or 0, Y = tonumber(cl.Y) or 0, Z = tonumber(cl.Z) or 0 } end
            end
        end)
    end
    local loc = gLoc or fallbackLoc or { X = 0.0, Y = 0.0, Z = 0.0 }
    local locStr = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", loc.X or 0, loc.Y or 0, loc.Z or 0)
    pcall(function()
        pc:ClientSC2Call(nil, FName("SC2_PlaySoundAtLocation"), { sfx }, { locStr })
    end)
end

local function PlayBellSound(gs, assetPath, loc, isProc)
    if not Ctx.SafeIsValid(gs) then return false end
    local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local sfx = LoadObjectSafe(assetPath)
    if not (Ctx.SafeIsValid(gsStatics) and Ctx.SafeIsValid(sfx)) then return false end
    local fn = ""
    pcall(function() fn = sfx:GetFullName() end)
    if type(fn) ~= "string" or (not (fn:sub(1, 5) == "Sound" or fn:sub(1, 9) == "MetaSound")) then
        return false
    end
    pcall(function()
        gsStatics:PlaySound2D(gs, sfx, isProc and 1.0 or 0.9, isProc and 1.05 or 1.0, 0.0, nil, nil, true)
    end)
    -- Replicate 2D sound to ALL guests (with FNetGUIDCache prewarm so every stage & hub works even for Vanilla Guests!)
    local gi = Ctx.GetGameInstance()
    if Ctx.SafeIsValid(gi) and Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
        local now = os.clock()
        if isProc or (now - State.lastRemoteSfxAt >= 0.45) then
            State.lastRemoteSfxAt = now
            local myEpoch = State.levelEpoch
            local coldPCs = {}
            ForEachRemoteGuestPC(function(pc)
                local addr = 0
                pcall(function() addr = tonumber(pc:GetAddress()) or 0 end)
                local warmAge = now - (tonumber(State.guestPrewarmedAt[addr]) or -999.0)
                if warmAge <= 42.0 then
                    SendBell2DSoundToGuestPC(pc, sfx, loc)
                else
                    PrewarmGuestKaguraAssets(pc)
                    coldPCs[#coldPCs + 1] = pc
                end
            end)
            if #coldPCs > 0 then
                local sfxPath = assetPath
                local fbLoc = loc
                DelayOnGameThread(260, function()
                    if State.levelEpoch ~= myEpoch then return end
                    local sfxNow = LoadObjectSafe(sfxPath)
                    if not Ctx.SafeIsValid(sfxNow) then return end
                    for _, cpc in ipairs(coldPCs) do
                        SendBell2DSoundToGuestPC(cpc, sfxNow, fbLoc)
                    end
                end)
            end
        end
    end
    return true
end

local function SpawnBellGlowLight(gs, pawn)
    -- Mirrors SC1 KaguraBellLight (BP_ZingiLight_C: 3.0s cubic timeline, AttenuationRadius=800, SourceRadius=100)
    -- Quick 0.12s smooth fade-in followed by cubic smoothstep fade-out to 0 over total 3.0s
    DestroyActorSafe(State.bellLightActor)
    State.bellLightActor = nil
    State.bellLightSeq = State.bellLightSeq + 1
    if not (Ctx.SafeIsValid(gs) and Ctx.SafeIsValid(pawn)) then return end
    local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local plCls = StaticFindObject("/Script/Engine.PointLight")
    if not (Ctx.SafeIsValid(gsStatics) and Ctx.SafeIsValid(plCls)) then return end

    local al = nil
    pcall(function() al = pawn:K2_GetActorLocation() end)
    if not al then return end
    local xf = {
        Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
        Translation = { X = tonumber(al.X) or 0.0, Y = tonumber(al.Y) or 0.0, Z = (tonumber(al.Z) or 0.0) + 50.0 },
        Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
    }
    local lightActor, comp = nil, nil
    pcall(function()
        local def = gsStatics:BeginDeferredActorSpawnFromClass(gs, plCls, xf, 1, gs, 0)
        if Ctx.SafeIsValid(def) then
            def:SetReplicates(false)
            lightActor = gsStatics:FinishSpawningActor(def, xf, 0)
        end
        if Ctx.SafeIsValid(lightActor) then
            comp = lightActor.PointLightComponent
            if Ctx.SafeIsValid(comp) then
                pcall(function() comp:SetMobility(2) end)
                pcall(function() comp:SetIntensity(0.0) end)
                pcall(function() comp:SetAttenuationRadius(800.0) end)
                pcall(function() comp:SetSourceRadius(100.0) end)
                pcall(function() comp:SetLightColor({ R = 1.0, G = 0.80, B = 0.45, A = 1.0 }, true) end)
                pcall(function() comp:SetCastShadows(false) end)
                pcall(function() comp:SetVisibility(true, true) end)
            end
        end
    end)
    if not (Ctx.SafeIsValid(lightActor) and Ctx.SafeIsValid(comp)) then
        DestroyActorSafe(lightActor)
        return
    end

    State.bellLightActor = lightActor
    local mySeq = State.bellLightSeq
    local myEpoch = State.levelEpoch
    local startT = os.clock()
    local PEAK_INTENSITY = 4500.0
    local FADE_IN_SEC = 0.12
    local TOTAL_SEC = 3.0

    local function stepBellLight()
        if State.bellLightSeq ~= mySeq or State.levelEpoch ~= myEpoch then return end
        if not (IsActorAlive(lightActor) and Ctx.SafeIsValid(comp)) then
            if State.bellLightActor == lightActor then State.bellLightActor = nil end
            return
        end
        local elapsed = os.clock() - startT
        if elapsed >= TOTAL_SEC then
            pcall(function() comp:SetIntensity(0.0) end)
            DestroyActorSafe(lightActor)
            if State.bellLightActor == lightActor then State.bellLightActor = nil end
            return
        end
        local factor = 0.0
        if elapsed < FADE_IN_SEC then
            local u = elapsed / FADE_IN_SEC
            factor = u * u * (3.0 - 2.0 * u) -- smoothstep 0 -> 1
        else
            local u = (elapsed - FADE_IN_SEC) / (TOTAL_SEC - FADE_IN_SEC)
            if u < 0.0 then u = 0.0 elseif u > 1.0 then u = 1.0 end
            factor = 1.0 - (u * u * (3.0 - 2.0 * u)) -- SC1 RCIM_Cubic smoothstep 1 -> 0
        end
        pcall(function() comp:SetIntensity(PEAK_INTENSITY * factor) end)
        DelayOnGameThread(33, stepBellLight)
    end

    DelayOnGameThread(16, stepBellLight)
end

local function PlayLocalGlitchPulse(gi)
    -- Mirrors SC1 ZingiPostProsessEfect: brief desaturation + grain jitter pulse on FirstPersonCamera
    if not Ctx.SafeIsValid(gi) then return end
    local _, pawn = GetLocalPCAndPawn(gi)
    if not Ctx.SafeIsValid(pawn) then return end
    local cam = nil
    pcall(function() cam = pawn.FirstPersonCamera end)
    if not Ctx.SafeIsValid(cam) then return end

    State.glitchSeq = State.glitchSeq + 1
    local mySeq = State.glitchSeq
    local myEpoch = State.levelEpoch
    pcall(function()
        local pp = cam.PostProcessSettings
        if not pp then return end
        if not State.savedPostProcess then
            State.savedPostProcess = {
                ovSat = pp.bOverride_ColorSaturation == true,
                satX  = tonumber(pp.ColorSaturation and pp.ColorSaturation.X) or 1.0,
                satY  = tonumber(pp.ColorSaturation and pp.ColorSaturation.Y) or 1.0,
                satZ  = tonumber(pp.ColorSaturation and pp.ColorSaturation.Z) or 1.0,
                satW  = tonumber(pp.ColorSaturation and pp.ColorSaturation.W) or 1.0,
                ovVig = pp.bOverride_VignetteIntensity == true,
                vig   = tonumber(pp.VignetteIntensity) or 0.4,
            }
        end
        pp.bOverride_ColorSaturation = true
        if pp.ColorSaturation then
            pp.ColorSaturation.X = 0.08
            pp.ColorSaturation.Y = 0.08
            pp.ColorSaturation.Z = 0.08
            pp.ColorSaturation.W = 1.0
        end
        pp.bOverride_VignetteIntensity = true
        pp.VignetteIntensity = 1.0
    end)
    DelayOnGameThread(280, function()
        if State.glitchSeq ~= mySeq or State.levelEpoch ~= myEpoch then return end
        pcall(function()
            if Ctx.SafeIsValid(cam) and cam.PostProcessSettings then
                local pp = cam.PostProcessSettings
                if pp.ColorSaturation then
                    pp.ColorSaturation.X = 0.45
                    pp.ColorSaturation.Y = 0.45
                    pp.ColorSaturation.Z = 0.45
                    pp.ColorSaturation.W = 1.0
                end
                pp.VignetteIntensity = 0.72
            end
        end)
    end)
    DelayOnGameThread(700, function()
        if State.glitchSeq ~= mySeq or State.levelEpoch ~= myEpoch then return end
        local sv = State.savedPostProcess
        State.savedPostProcess = nil
        pcall(function()
            if Ctx.SafeIsValid(cam) and cam.PostProcessSettings and sv then
                local pp = cam.PostProcessSettings
                pp.bOverride_ColorSaturation = sv.ovSat
                if pp.ColorSaturation then
                    pp.ColorSaturation.X = sv.satX
                    pp.ColorSaturation.Y = sv.satY
                    pp.ColorSaturation.Z = sv.satZ
                    pp.ColorSaturation.W = sv.satW
                end
                pp.bOverride_VignetteIntensity = sv.ovVig
                pp.VignetteIntensity = sv.vig
            end
        end)
    end)
end

-- =============================================================================
-- Replicated Mesh / Prop Spawning & Cleanup
-- =============================================================================
local function TrackPropActor(actor, maxCount)
    if not IsActorAlive(actor) then return end
    State.spawnedProps[#State.spawnedProps + 1] = actor
    local cap = maxCount or 60
    while #State.spawnedProps > cap do
        local old = table.remove(State.spawnedProps, 1)
        DestroyActorSafe(old)
    end
end

local function SpawnReplicatedStaticMesh(gs, meshPath, optMatPath, loc, rotQuat, scaleVec, enablePhysics, impulseVec, optGuestDelayMs)
    if not (Ctx.SafeIsValid(gs) and loc) then return nil end
    local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local smCls = StaticFindObject("/Script/Engine.StaticMeshActor")
    local mesh = LoadObjectSafe(meshPath)
    local mat = optMatPath and LoadObjectSafe(optMatPath) or nil
    if not (Ctx.SafeIsValid(gsStatics) and Ctx.SafeIsValid(smCls) and Ctx.SafeIsValid(mesh)) then
        return nil
    end

    local xf = {
        Rotation    = rotQuat or { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
        Translation = { X = loc.X or 0.0, Y = loc.Y or 0.0, Z = loc.Z or 0.0 },
        Scale3D     = scaleVec or { X = 1.0, Y = 1.0, Z = 1.0 },
    }
    local spawned, smc = nil, nil
    pcall(function()
        local def = gsStatics:BeginDeferredActorSpawnFromClass(gs, smCls, xf, 1, gs, 0)
        if Ctx.SafeIsValid(def) then
            def:SetReplicates(true)
            pcall(function() def.bAlwaysRelevant = true end)
            pcall(function() def:SetReplicateMovement(enablePhysics == true) end)
            def:SetActorEnableCollision(enablePhysics == true)
            spawned = gsStatics:FinishSpawningActor(def, xf, 0)
        end
        if Ctx.SafeIsValid(spawned) then
            pcall(function() spawned.bAlwaysRelevant = true end)
            pcall(function() spawned:SetMobility(2) end)
            pcall(function() spawned:SetActorHiddenInGame(false) end)
            smc = spawned.StaticMeshComponent
            if Ctx.SafeIsValid(smc) then
                pcall(function() smc:SetMobility(2) end)
                pcall(function() smc:SetIsReplicated(true) end)
                pcall(function() smc:SetStaticMesh(mesh) end)
                if Ctx.SafeIsValid(mat) then
                    pcall(function()
                        local nMat = math.max(1, tonumber(smc:GetNumMaterials()) or 1)
                        for slot = 0, nMat - 1 do smc:SetMaterial(slot, mat) end
                    end)
                end
                if enablePhysics then
                    pcall(function() smc:SetCollisionProfileName(FName("PhysicsActor")) end)
                    pcall(function() smc:SetCollisionEnabled(2) end) -- PhysicsOnly (never blocks player movement!)
                    pcall(function() smc:SetSimulatePhysics(true) end)
                    if impulseVec then
                        pcall(function() smc:AddImpulse(impulseVec, FName("None"), true) end)
                    end
                else
                    pcall(function() smc:SetCollisionEnabled(0) end)
                end
                pcall(function() smc:SetVisibility(true, true) end)
                pcall(function() smc:SetHiddenInGame(false, true) end)
            end
        end
    end)

    if not IsActorAlive(spawned) then return nil end
    TrackPropActor(spawned, 64)

    -- Sync StaticMesh/Material/Mobility to both Vanilla and Modded guests after ActorChannel opens
    local gi = Ctx.GetGameInstance()
    if Ctx.SafeIsValid(gi) and Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
        local myEpoch = State.levelEpoch
        local aRef, smcRef, mRef, matRef = spawned, smc, mesh, mat
        local phys = (enablePhysics == true)
        DelayOnGameThread(tonumber(optGuestDelayMs) or 160, function()
            if State.levelEpoch ~= myEpoch or (not IsActorAlive(aRef)) then return end
            ForEachRemoteGuestPC(function(pc)
                pcall(function() pc:ClientSC2Call(aRef, FName("SetMobility"), {}, { "Movable" }) end)
                pcall(function() pc:ClientSC2Call(aRef, FName("SetActorEnableCollision"), {}, { phys and "true" or "false" }) end)
                pcall(function() pc:ClientSC2Call(aRef, FName("SetActorHiddenInGame"), {}, { "false" }) end)
                if Ctx.SafeIsValid(smcRef) and Ctx.SafeIsValid(mRef) then
                    pcall(function() pc:ClientSC2Call(smcRef, FName("SetStaticMesh"), { mRef }, {}) end)
                    if Ctx.SafeIsValid(matRef) then
                        pcall(function() pc:ClientSC2Call(smcRef, FName("SetMaterial"), { matRef }, { "0" }) end)
                    end
                end
            end)
        end)
    end
    return spawned
end

-- =============================================================================
-- Local Map Light Control (Host + Modded Guests)
-- =============================================================================
local function SetAllMapLightsLocal(turnOn)
    local touched = 0
    -- 1) BP_InteractionLight_C (candles, lamps, lanterns across all SC2 stages)
    pcall(function()
        local lights = FindAllOf("BP_InteractionLight_C")
        if type(lights) ~= "table" then return end
        for _, actor in ipairs(lights) do
            if IsActorAlive(actor) then
                local addr = 0
                pcall(function() addr = tonumber(actor:GetAddress()) or 0 end)
                local pl, plSub = nil, nil
                pcall(function() pl = actor.PointLight end)
                pcall(function() plSub = actor.PointLight_Sub end)

                if addr ~= 0 and (not State.savedLightState[addr]) then
                    local rec = { actor = actor, plInt = 0.0, subInt = 0.0 }
                    if Ctx.SafeIsValid(pl) then
                        pcall(function() rec.plInt = tonumber(pl.Intensity) or 0.0 end)
                    end
                    if Ctx.SafeIsValid(plSub) then
                        pcall(function() rec.subInt = tonumber(plSub.Intensity) or 0.0 end)
                    end
                    State.savedLightState[addr] = rec
                end

                if turnOn then
                    local wasOn = false
                    pcall(function() wasOn = actor.IsLightOn == true end)
                    if not wasOn then
                        local okTurn = pcall(function() actor["TurnOn/Off"](actor) end)
                        if not okTurn then
                            pcall(function() actor.IsLightOn = true end)
                        end
                    end
                    local rec = State.savedLightState[addr]
                    if Ctx.SafeIsValid(pl) then
                        pcall(function() pl:SetVisibility(true, false) end)
                        if rec and rec.plInt > 0 then
                            pcall(function()
                                if (tonumber(pl.Intensity) or 0) <= 0.01 then
                                    pl:SetIntensity(rec.plInt)
                                end
                            end)
                        end
                    end
                    if Ctx.SafeIsValid(plSub) then
                        pcall(function()
                            if actor.UseSubLight == true then
                                plSub:SetVisibility(true, false)
                            end
                        end)
                    end
                    pcall(function()
                        if Ctx.SafeIsValid(actor.DynaMat) then
                            actor.DynaMat:SetScalarParameterValue(FName("EmissiveMultiply"), 1.0)
                        end
                    end)
                else
                    pcall(function() actor.IsLightOn = false end)
                    if Ctx.SafeIsValid(pl) then
                        pcall(function() pl:SetVisibility(false, false) end)
                    end
                    if Ctx.SafeIsValid(plSub) then
                        pcall(function() plSub:SetVisibility(false, false) end)
                    end
                    pcall(function()
                        if Ctx.SafeIsValid(actor.DynaMat) then
                            actor.DynaMat:SetScalarParameterValue(FName("EmissiveMultiply"), 0.0)
                        end
                    end)
                end
                touched = touched + 1
            end
        end
    end)

    -- 2) BP_CeilingLight_C (School / modern ceiling fixtures)
    pcall(function()
        local clights = FindAllOf("BP_CeilingLight_C")
        if type(clights) ~= "table" then return end
        for _, actor in ipairs(clights) do
            if IsActorAlive(actor) then
                local pl, rl = nil, nil
                pcall(function() pl = actor.PointLight end)
                pcall(function() rl = actor.RectLight end)
                if Ctx.SafeIsValid(pl) then
                    pcall(function() pl:SetVisibility(turnOn == true, false) end)
                end
                if Ctx.SafeIsValid(rl) then
                    pcall(function() rl:SetVisibility(turnOn == true, false) end)
                end
                touched = touched + 1
            end
        end
    end)
    return touched
end

-- =============================================================================
-- The 12 SC1 Chaos Effects
-- =============================================================================
local function ExecBakutiku(ps)
    if not Ctx.SafeIsValid(ps) then return false end
    local ok = pcall(function() ps:Bakutiku(false) end)
    return ok
end

local function ExecWarp(ps, curLvl)
    if curLvl < 4 or (not Ctx.SafeIsValid(ps)) then return false end
    local warped = false
    pcall(function()
        local outOk = {}
        ps:Morror(outOk)
        warped = true
    end)
    if not warped then
        pcall(function()
            local outLoc = {}
            ps["Warp to Random Room"](ps, false, true, false, outLoc)
            warped = true
        end)
    end
    return warped
end

local function PickDistantCorridorTile(em, gs, playerLoc)
    local tileLoc = nil
    -- 1) Native BP_EnemyManager:GetRandomTileByDistance (1200..3500cm away from player)
    if Ctx.SafeIsValid(em) and playerLoc then
        pcall(function()
            local outLoc, outFail = {}, {}
            em:GetRandomTileByDistance(playerLoc, 3500.0, 1200.0, 0, outLoc, outFail)
            local failed = (type(outFail) == "table" and outFail[1] == true)
            local v = (type(outLoc) == "table") and (outLoc[1] or outLoc) or outLoc
            if (not failed) and v and (tonumber(v.X) or 0) ~= 0 then
                tileLoc = { X = tonumber(v.X) or 0.0, Y = tonumber(v.Y) or 0.0, Z = (tonumber(v.Z) or 0.0) + 88.0 }
            end
        end)
    end
    -- 2) Fallback: RoomTileLocation_WarpTarget on MapGenerateManagerRef
    if not tileLoc and Ctx.SafeIsValid(gs) then
        pcall(function()
            local mgm = gs.MapGenerateManagerRef
            if not Ctx.SafeIsValid(mgm) then return end
            local arr = mgm.RoomTileLocation_WarpTarget
            if not arr then return end
            local cands = {}
            if arr.ForEach then
                arr:ForEach(function(_, elem)
                    local v = elem and elem:get() or nil
                    if v then
                        local vx, vy, vz = tonumber(v.X) or 0, tonumber(v.Y) or 0, tonumber(v.Z) or 0
                        local dx, dy = vx - (playerLoc and playerLoc.X or 0), vy - (playerLoc and playerLoc.Y or 0)
                        if (dx * dx + dy * dy) >= (900.0 * 900.0) then
                            cands[#cands + 1] = { X = vx, Y = vy, Z = vz + 88.0 }
                        end
                    end
                end)
            end
            if #cands > 0 then
                tileLoc = cands[math.random(1, #cands)]
            end
        end)
    end
    return tileLoc
end

local function ExecAddEnemy(gs, pawn, curLvl)
    if curLvl < 4 or (not Ctx.SafeIsValid(gs)) then return false, nil end
    local em = nil
    pcall(function() em = gs.EnemyManagerRef end)
    if not Ctx.SafeIsValid(em) then return false, nil end
    local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    if not Ctx.SafeIsValid(gsStatics) then return false, nil end

    local pLoc = { X = 0.0, Y = 0.0, Z = 0.0 }
    if Ctx.SafeIsValid(pawn) then
        pcall(function()
            local l = pawn:K2_GetActorLocation()
            if l then pLoc = { X = tonumber(l.X) or 0.0, Y = tonumber(l.Y) or 0.0, Z = tonumber(l.Z) or 0.0 } end
        end)
    end
    local spawnLoc = PickDistantCorridorTile(em, gs, pLoc)
    if not spawnLoc then return false, nil end

    -- Pick random patrolling prowler from verified SC2 main enemies
    local entry = ASSETS.ENEMIES[math.random(1, #ASSETS.ENEMIES)]
    local enemyCls = LoadObjectSafe(entry.path)
    if not Ctx.SafeIsValid(enemyCls) then return false, nil end

    local xf = {
        Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
        Translation = spawnLoc,
        Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
    }
    local spawned = nil
    pcall(function()
        local owner = Ctx.SafeIsValid(em.PlayerStartActor) and em.PlayerStartActor or gs
        local def = gsStatics:BeginDeferredActorSpawnFromClass(gs, enemyCls, xf, 2, owner, 2)
        if Ctx.SafeIsValid(def) then
            spawned = gsStatics:FinishSpawningActor(def, xf, 2)
        end
    end)
    if not IsActorAlive(spawned) then return false, nil end

    -- Wire into BP_EnemyManager exactly like vanilla BP_EnemyManager @02445..@12643
    State.spawnedEnemies[#State.spawnedEnemies + 1] = spawned
    local listIdx = 0
    pcall(function()
        if em.EnemyList and em.EnemyList.GetArrayNum then
            listIdx = tonumber(em.EnemyList:GetArrayNum()) or 0
        end
        if em.EnemyList then
            if em.EnemyList.Add then
                em.EnemyList:Add(spawned)
            else
                em.EnemyList[listIdx + 1] = spawned
            end
        end
    end)
    pcall(function() spawned:SetEnemyManager(em, nil) end)
    pcall(function()
        local ctrl = spawned:GetController()
        if not Ctx.SafeIsValid(ctrl) then
            pcall(function() spawned:SpawnDefaultController() end)
            ctrl = spawned:GetController()
        end
        if Ctx.SafeIsValid(ctrl) then
            pcall(function() ctrl.EnemyManager = em end)
            -- Read CDO enemy stats via Interface_Enemy:GetEnemyState
            local oState, oAI, oLight, oHear, oKilled, oWalkH, oSprH, oStays, oSight, oLookNL, oLookL, oChase, oDoor, oHide, oPatrol, oWalkSpd =
                {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
            local okSt = pcall(function()
                spawned:GetEnemyState(oState, oAI, oLight, oHear, oKilled, oWalkH, oSprH, oStays, oSight, oLookNL, oLookL, oChase, oDoor, oHide, oPatrol, oWalkSpd)
            end)
            local aiType   = (okSt and tonumber(oAI[1]))      or 0
            local hearing  = (okSt and tonumber(oHear[1]))    or 1000.0
            local walkH    = (okSt and tonumber(oWalkH[1]))   or 800.0
            local sprH     = (okSt and tonumber(oSprH[1]))    or 1800.0
            local sight    = (okSt and tonumber(oSight[1]))   or 60.0
            local lookNL   = (okSt and tonumber(oLookNL[1]))  or 900.0
            local lookL    = (okSt and tonumber(oLookL[1]))   or 1800.0
            local chaseStp = (okSt and tonumber(oChase[1]))   or 8.0
            local walkSpd  = (okSt and tonumber(oWalkSpd[1])) or 260.0
            pcall(function()
                ctrl:StartupBehavior(pawn, 0, aiType, spawnLoc, hearing, walkH, sprH, sight, lookNL, lookL, chaseStp, false, walkSpd)
            end)
            pcall(function()
                ctrl:RunBehavior(listIdx)
            end)
        end
    end)
    return true, entry.name
end

local function ExecFlashLight(gs, pawn, ps)
    -- Mirrors SC1 ZingiFlashLight: spawns a real pickable HandLight (Enum_Item 12 / NewEnumerator11) right in front of Host
    local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local itemCls = LoadObjectSafe(ASSETS.BP_ITEM)
    if Ctx.SafeIsValid(gs) and Ctx.SafeIsValid(gsStatics) and Ctx.SafeIsValid(itemCls) and Ctx.SafeIsValid(pawn) then
        local camLoc, fwd = GetCameraPosAndForward(pawn)
        local pLoc = nil
        pcall(function() pLoc = pawn:K2_GetActorLocation() end)
        local spawnLoc = {
            X = camLoc.X + fwd.X * 75.0,
            Y = camLoc.Y + fwd.Y * 75.0,
            Z = (pLoc and (tonumber(pLoc.Z) or camLoc.Z) - 72.0) or (camLoc.Z - 68.0),
        }
        local xf = {
            Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
            Translation = spawnLoc,
            Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
        }
        local item = nil
        pcall(function()
            local def = gsStatics:BeginDeferredActorSpawnFromClass(gs, itemCls, xf, 1, gs, 0)
            if Ctx.SafeIsValid(def) then
                def:SetReplicates(true)
                pcall(function() def.bAlwaysRelevant = true end)
                item = gsStatics:FinishSpawningActor(def, xf, 0)
            end
            if Ctx.SafeIsValid(item) then
                item:SetUpItem(12, true, 1, 1.0, false, false, false)
            end
        end)
        if IsActorAlive(item) then
            local gi = Ctx.GetGameInstance()
            if Ctx.SafeIsValid(gi) and Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
                local myEpoch = State.levelEpoch
                local iRef = item
                DelayOnGameThread(160, function()
                    if State.levelEpoch ~= myEpoch or (not IsActorAlive(iRef)) then return end
                    ForEachRemoteGuestPC(function(pc)
                        pcall(function()
                            pc:ClientSC2Call(iRef, FName("SetUpItem"), {}, {
                                "NewEnumerator11", "true", "1", "1.0", "false", "false", "false"
                            })
                        end)
                    end)
                end)
            end
            return true
        end
    end
    -- Fallback: directly give HandLight to Host inventory if actor spawn fails
    if Ctx.SafeIsValid(ps) then
        local ok = pcall(function() ps:AddItem(12, 1, 1.0, false, false, true, {}) end)
        if not ok then
            ok = pcall(function() ps:AddItem(12, 1, 1.0, false, false, true) end)
        end
        return ok
    end
    return false
end

local function ExecLightsOff()
    SetAllMapLightsLocal(false)
    BroadcastModKaguraFX("lights_off")
    return true
end

local function ExecLightsOn()
    SetAllMapLightsLocal(true)
    BroadcastModKaguraFX("lights_on")
    return true
end

local function ExecStopEnemies(ps)
    if not Ctx.SafeIsValid(ps) then return false end
    -- Native SC2 GlasClock triggers SC2_GlassClockShared for Host and ALL Guests!
    local ok = pcall(function() ps:GlasClock() end)
    return ok
end

local function ExecRakugaki(gs, pawn)
    -- Spawns SC2's RAkugaki_Hotaruya prop on the floor ahead of the Host (replicated to all guests)
    if not (Ctx.SafeIsValid(gs) and Ctx.SafeIsValid(pawn)) then return false end
    local camLoc, fwd, yawDeg = GetCameraPosAndForward(pawn)
    local pLoc = nil
    pcall(function() pLoc = pawn:K2_GetActorLocation() end)
    local floorZ = (pLoc and ((tonumber(pLoc.Z) or 0.0) - 82.0)) or (camLoc.Z - 140.0)
    local loc = {
        X = camLoc.X + fwd.X * 115.0 + (math.random() - 0.5) * 40.0,
        Y = camLoc.Y + fwd.Y * 115.0 + (math.random() - 0.5) * 40.0,
        Z = floorZ + 2.0,
    }
    local yawRad = math.rad(yawDeg + (math.random() - 0.5) * 50.0)
    local rotQ = { X = 0.0, Y = 0.0, Z = math.sin(yawRad * 0.5), W = math.cos(yawRad * 0.5) }
    local sc = 0.85 + math.random() * 0.55
    local a = SpawnReplicatedStaticMesh(
        gs, ASSETS.SM_RAKUGAKI, ASSETS.MAT_RAKUGAKI,
        loc, rotQ, { X = sc, Y = sc, Z = sc }, false, nil
    )
    return a ~= nil
end

local function ExecMenFountain(gs, pawn)
    -- Mirrors SC1 ZingiMen: randomly picks 1 of 3 Noh masks and shoots 10 masks outward from 50cm ahead + Z 30cm!
    if not (Ctx.SafeIsValid(gs) and Ctx.SafeIsValid(pawn)) then return false end
    local camLoc, fwd = GetCameraPosAndForward(pawn)
    local maskPath = ASSETS.MASKS[math.random(1, #ASSETS.MASKS)]
    local baseX = camLoc.X + fwd.X * 55.0
    local baseY = camLoc.Y + fwd.Y * 55.0
    local baseZ = camLoc.Z + 25.0
    local spawnedCount = 0
    for i = 1, 10 do
        local ang = (i / 10.0) * math.pi * 2.0 + math.random() * 0.5
        local loc = {
            X = baseX + math.cos(ang) * 18.0,
            Y = baseY + math.sin(ang) * 18.0,
            Z = baseZ + (i - 1) * 4.0,
        }
        local yawRad = math.random() * math.pi * 2.0
        local rotQ = { X = 0.0, Y = 0.0, Z = math.sin(yawRad * 0.5), W = math.cos(yawRad * 0.5) }
        local imp = {
            X = (math.random() * 2.0 - 1.0) * 320.0 + fwd.X * 160.0,
            Y = (math.random() * 2.0 - 1.0) * 320.0 + fwd.Y * 160.0,
            Z = 240.0 + math.random() * 220.0,
        }
        local a = SpawnReplicatedStaticMesh(
            gs, maskPath, nil,
            loc, rotQ, { X = 1.0, Y = 1.0, Z = 1.0 }, true, imp, 160 + (i - 1) * 35
        )
        if a then spawnedCount = spawnedCount + 1 end
    end
    return spawnedCount > 0
end

local function ExecMotherLight(ps, curLvl)
    if curLvl < 4 or (not Ctx.SafeIsValid(ps)) then return false end
    -- Mirrors SC1 UseMotherLight(True): activates SC2 Senrigan (Magatama/Prowler clairvoyance + sound)
    local ok = pcall(function() ps:Senrigan(false, false) end)
    return ok
end

-- =============================================================================
-- Pool Management & Main Shake Entry Point
-- =============================================================================
local function ResetStagePool()
    State.remainingPool = {}
    for i = 1, #FULL_POOL_12 do
        State.remainingPool[i] = FULL_POOL_12[i]
    end
    State.poolInitialized = true
end

local function CleanupAllSpawned()
    DestroyActorSafe(State.bellLightActor)
    State.bellLightActor = nil
    for i = #State.spawnedProps, 1, -1 do
        DestroyActorSafe(State.spawnedProps[i])
    end
    State.spawnedProps = {}
    for i = #State.spawnedEnemies, 1, -1 do
        DestroyActorSafe(State.spawnedEnemies[i])
    end
    State.spawnedEnemies = {}
    State.savedLightState = {}
    State.savedPostProcess = nil
end

function M.IsEnabled()
    return State.enabled == true
end

function M.HasUnlockedHigeDandy(gi)
    if not Ctx then return false end
    gi = gi or (Ctx.GetGameInstance and Ctx.GetGameInstance()) or nil
    if not Ctx.SafeIsValid(gi) then return false end
    local unlocked = false
    pcall(function()
        if gi.GetHigedandy == true then unlocked = true end
    end)
    if unlocked then return true end
    pcall(function()
        local _, _, ps = GetLocalPCAndPawn(gi)
        if Ctx.SafeIsValid(ps) and ps.CaltaCollected then
            if ps.CaltaCollected[PROP_CALTA_HIGE] == true then
                unlocked = true
            end
        end
    end)
    return unlocked
end

function M.CanUseInGameplayOptions(gi)
    if not Ctx then return false end
    if Ctx.IsModOutdated and Ctx.IsModOutdated() then return false end
    gi = gi or (Ctx.GetGameInstance and Ctx.GetGameInstance()) or nil
    if not Ctx.SafeIsValid(gi) then return false end
    if IsScoreAttackActive(gi) then return false end
    if Ctx.IsMultiplayer(gi) and (not Ctx.IsRoomHost()) then return false end
    return M.HasUnlockedHigeDandy(gi)
end

local function RemoveLocalLighter(gi)
    if not Ctx.SafeIsValid(gi) then return false end
    -- NEVER remove Lighter on a Multiplayer Guest!
    if Ctx.IsMultiplayer(gi) and (not Ctx.IsRoomHost()) then return false end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == (Ctx.LEVEL_TITLE or 0) then return false end
    local _, _, ps = GetLocalPCAndPawn(gi)
    if not Ctx.SafeIsValid(ps) then return false end
    local hasLighter, holdingLighter = HasLighterInInventory(ps)
    if not hasLighter then return false end
    if holdingLighter then
        pcall(function() ps:UseLightItem(true, true) end)
    end
    local ok = pcall(function() ps:SubItem(INV_CAT_LIGHT, false, ITEM_ID_LIGHTER, false, {}, {}) end)
    local stillHas = select(1, HasLighterInInventory(ps))
    if (not ok) or stillHas then
        pcall(function() ps:SubItem(INV_CAT_LIGHT, false, ITEM_ID_LIGHTER, false) end)
    end
    return not select(1, HasLighterInInventory(ps))
end

local function RestoreLocalLighter(gi)
    if not Ctx.SafeIsValid(gi) then return false end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == (Ctx.LEVEL_TITLE or 0) then return false end
    local _, _, ps = GetLocalPCAndPawn(gi)
    if not Ctx.SafeIsValid(ps) then return false end
    if select(1, HasLighterInInventory(ps)) then return false end
    local ok = pcall(function() ps:AddItem(ITEM_ID_LIGHTER, 1, 1.0, false, true, true, {}) end)
    if not ok or (not select(1, HasLighterInInventory(ps))) then
        pcall(function() ps:AddItem(ITEM_ID_LIGHTER, 1, 1.0, false, true, true) end)
    end
    return select(1, HasLighterInInventory(ps))
end

function M.SetEnabled(wantOn, silent)
    if not Ctx then return false end
    local target = (wantOn == true)
    local gi = Ctx.GetGameInstance()
    if target then
        if Ctx.IsModOutdated and Ctx.IsModOutdated() then
            if (not silent) and Ctx.NotifyOutdatedMod then Ctx.NotifyOutdatedMod(true) end
            return false
        end
        if Ctx.SafeIsValid(gi) then
            if IsScoreAttackActive(gi) then
                if not silent then
                    Ctx.Notify(T("[혼돈의 카구라 방울 모드] 스코어 어택에서는 사용할 수 없습니다."), 0)
                end
                return false
            end
            if Ctx.IsMultiplayer(gi) and (not Ctx.IsRoomHost()) then
                if not silent then
                    Ctx.Notify(T("[혼돈의 카구라 방울 모드] 멀티플레이에서는 호스트만 켤 수 있습니다."), 0)
                end
                return false
            end
        end
    end

    if State.enabled == target then
        if target and Ctx.SafeIsValid(gi) then
            RemoveLocalLighter(gi)
        end
        return State.enabled
    end

    State.enabled = target
    if target then
        if not State.poolInitialized then ResetStagePool() end
        if Ctx.SafeIsValid(gi) then
            RemoveLocalLighter(gi)
            PrewarmGuestKaguraAssets(nil)
        end
        if not silent then
            Ctx.Notify(T("[혼돈의 카구라 방울 모드] ON (라이터 제거 · 우클릭/마우스4·5/Num0으로 흔들기)"), 0)
        end
        Ctx.Log("KaguraChaos: Mode enabled (Lighter removed)")
    else
        DestroyActorSafe(State.bellLightActor)
        State.bellLightActor = nil
        if Ctx.SafeIsValid(gi) then
            RestoreLocalLighter(gi)
        end
        if not silent then
            Ctx.Notify(T("[혼돈의 카구라 방울 모드] OFF (라이터 복구)"), 0)
        end
        Ctx.Log("KaguraChaos: Mode disabled (Lighter restored)")
    end

    if Ctx.OnKaguraModeChanged then
        pcall(Ctx.OnKaguraModeChanged, State.enabled)
    end
    return State.enabled
end

function M.ToggleMode()
    return M.SetEnabled(not State.enabled, false)
end

function M.ForceDisable()
    if State.enabled then
        M.SetEnabled(false, true)
    end
end

local function HandleGuestAutoDisable(gi)
    if not (Ctx and Ctx.SafeIsValid(gi)) then return false end
    if not (Ctx.IsMultiplayer(gi) and (not Ctx.IsRoomHost())) then return false end
    if not State.enabled then return false end
    State.enabled = false
    DestroyActorSafe(State.bellLightActor)
    State.bellLightActor = nil
    RestoreLocalLighter(gi)
    local myEpoch = State.levelEpoch
    for _, delayMs in ipairs({ 700, 1800 }) do
        DelayOnGameThread(delayMs, function()
            if State.levelEpoch ~= myEpoch then return end
            local giNow = Ctx and Ctx.GetGameInstance and Ctx.GetGameInstance() or nil
            if Ctx and Ctx.SafeIsValid(giNow) and Ctx.IsMultiplayer(giNow) and (not Ctx.IsRoomHost()) then
                RestoreLocalLighter(giNow)
            end
        end)
    end
    Ctx.Notify(T("[혼돈의 카구라 방울 모드] 게스트 입장 감지: 자동 OFF (라이터 복구)"), 0)
    Ctx.Log("KaguraChaos: Auto-disabled on Guest join and restored Lighter")
    if Ctx.OnKaguraModeChanged then
        pcall(Ctx.OnKaguraModeChanged, false)
    end
    return true
end

function M.OnLevelChange(gi, lvl, gm)
    State.levelEpoch = State.levelEpoch + 1
    local lvlNum = tonumber(lvl) or -1
    local gmNum = tonumber(gm) or -1
    State.lastLevel = lvlNum
    State.lastShakeAt = 0.0
    State.guestPrewarmedAt = {}
    State.cachedLocalPC = nil
    CleanupAllSpawned()
    ResetStagePool()
    if lvlNum == (Ctx and Ctx.LEVEL_TITLE or 0) or gmNum == (Ctx and Ctx.GAMEMODE_CHARANGE or 4) then
        if State.enabled then
            State.enabled = false
            if Ctx and Ctx.OnKaguraModeChanged then
                pcall(Ctx.OnKaguraModeChanged, false)
            end
        end
        return
    end
    if HandleGuestAutoDisable(gi) then return end
    if State.enabled and lvlNum >= 2 then
        -- Strip default starting Lighter granted by StartupGamePlay & prewarm guest audio/mesh NetGUIDs on stage entry
        local myEpoch = State.levelEpoch
        for _, delayMs in ipairs({ 600, 1800 }) do
            DelayOnGameThread(delayMs, function()
                if State.levelEpoch ~= myEpoch or (not State.enabled) then return end
                local giNow = Ctx and Ctx.GetGameInstance and Ctx.GetGameInstance() or nil
                if Ctx and Ctx.SafeIsValid(giNow) then
                    if HandleGuestAutoDisable(giNow) then return end
                    RemoveLocalLighter(giNow)
                    if delayMs == 1800 then
                        PrewarmGuestKaguraAssets(nil)
                    end
                end
            end)
        end
    end
end

function M.ShakeBell(fromMouse)
    if not Ctx then return end
    if not State.enabled then return end
    if Ctx.IsModOutdated and Ctx.IsModOutdated() then
        M.ForceDisable()
        return
    end
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) then return end
    if HandleGuestAutoDisable(gi) then return end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == (Ctx.LEVEL_TITLE or 0) then return end
    if IsScoreAttackActive(gi) then
        M.ForceDisable()
        return
    end
    if (not fromMouse) and IsTextInputFocused() then return end

    local gs = Ctx.GetGameState()
    local pc, pawn, ps = GetLocalPCAndPawn(gi)
    if IsAnyUiBlockingInput(pc, gs, curLvl) then return end

    local now = os.clock()
    if Ctx.IsMultiplayer(gi) and (not Ctx.IsRoomHost()) then
        HandleGuestAutoDisable(gi)
        return
    end

    if curLvl ~= State.lastLevel or (not State.poolInitialized) then
        State.lastLevel = curLvl
        ResetStagePool()
    end

    if not (Ctx.SafeIsValid(gs) and Ctx.SafeIsValid(pawn)) then return end

    -- Cooldown: 2.0s default, 0s when wearing Hibana's Mask (Men_Zouonna)
    local hasMask = IsLocalWearingHibanaMask(gi)
    local cdSec = hasMask and 0.10 or 2.0
    if (now - State.lastShakeAt) < cdSec then return end
    State.lastShakeAt = now

    local camLoc = GetCameraPosAndForward(pawn)
    -- Every shake rings the bell + emits the golden Kagura light (SC1 exact feel!)
    SpawnBellGlowLight(gs, pawn)

    -- SC1 5% roll (RandomIntegerInRange(1, 20) == 1) + 12-slot non-repeating MultiGate per stage
    local isProc = (math.random(1, 20) == 1)
    if (not isProc) or (#State.remainingPool == 0) then
        PlayBellSound(gs, ASSETS.SFX_BELL, camLoc, false)
        return
    end

    -- Pop 1 random slot without replacement (exact SC1 MultiGate Random=True, Loop=False)
    local pickIdx = math.random(1, #State.remainingPool)
    local effectKey = table.remove(State.remainingPool, pickIdx)
    local leftCount = #State.remainingPool

    PlayBellSound(gs, ASSETS.SFX_BELL_PROC, camLoc, true)
    PlayLocalGlitchPulse(gi)
    BroadcastModKaguraFX("proc_fx")

    local labelKey = nil
    local extraArg = nil
    if effectKey == "bakutiku" then
        ExecBakutiku(ps)
        labelKey = "[혼돈의 카구라 방울] 폭죽 투척! (남은 효과 %d/12)"
    elseif effectKey == "warp" then
        if ExecWarp(ps, curLvl) then
            labelKey = "[혼돈의 카구라 방울] 랜덤 워프! (남은 효과 %d/12)"
        else
            labelKey = "[혼돈의 카구라 방울] 기묘한 울림이 사라졌습니다... (남은 효과 %d/12)"
        end
    elseif effectKey == "add_enemy" then
        local okE, eName = ExecAddEnemy(gs, pawn, curLvl)
        if okE then
            labelKey = "[혼돈의 카구라 방울] 배회자 출현: %s! (남은 효과 %d/12)"
            extraArg = T(eName or "배회자")
        else
            labelKey = "[혼돈의 카구라 방울] 기묘한 울림이 사라졌습니다... (남은 효과 %d/12)"
        end
    elseif effectKey == "flashlight" then
        ExecFlashLight(gs, pawn, ps)
        labelKey = "[혼돈의 카구라 방울] 손전등 출현! (남은 효과 %d/12)"
    elseif effectKey == "lights_off" then
        ExecLightsOff()
        labelKey = "[혼돈의 카구라 방울] 맵 조명 전체 소등! (남은 효과 %d/12)"
    elseif effectKey == "lights_on" then
        ExecLightsOn()
        labelKey = "[혼돈의 카구라 방울] 맵 조명 전체 점등! (남은 효과 %d/12)"
    elseif effectKey == "stop_enemies" then
        ExecStopEnemies(ps)
        labelKey = "[혼돈의 카구라 방울] 배회자 시간 정지! (남은 효과 %d/12)"
    elseif effectKey == "rakugaki" then
        ExecRakugaki(gs, pawn)
        labelKey = "[혼돈의 카구라 방울] 수상한 낙서 출현! (남은 효과 %d/12)"
    elseif effectKey == "men" then
        ExecMenFountain(gs, pawn)
        labelKey = "[혼돈의 카구라 방울] 노면 10개 분출! (남은 효과 %d/12)"
    elseif effectKey == "mother_light" then
        if ExecMotherLight(ps, curLvl) then
            labelKey = "[혼돈의 카구라 방울] 천리안의 빛! (남은 효과 %d/12)"
        else
            labelKey = "[혼돈의 카구라 방울] 기묘한 울림이 사라졌습니다... (남은 효과 %d/12)"
        end
    end

    if labelKey then
        local msg = extraArg and T(labelKey, extraArg, leftCount) or T(labelKey, leftCount)
        Ctx.Notify(msg, 0)
        Ctx.Log("KaguraChaos: triggered=%s left=%d/12 lvl=%d mask=%s", tostring(effectKey), leftCount, curLvl, tostring(hasMask))
    end
end

-- =============================================================================
-- Module Init (Guest FX Sync Hook + Numpad 0 Keybind)
-- =============================================================================
function M.Init(ctx)
    Ctx = ctx
    ResetStagePool()

    if Ctx.RegisterHookOnce then
        -- Detect Guest room join immediately + after NetMode/Pawn settle (ClientRestart fires on remote travel)
        Ctx.RegisterHookOnce("/Script/Engine.PlayerController:ClientRestart", function()
            if not State.enabled then return end
            local checkGuest = function()
                if not State.enabled then return end
                local gi = Ctx.GetGameInstance()
                if Ctx.SafeIsValid(gi) then
                    HandleGuestAutoDisable(gi)
                end
            end
            ExecuteInGameThread(checkGuest)
            DelayOnGameThread(800, checkGuest)
            DelayOnGameThread(2000, checkGuest)
        end)

        Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2PlayerController:ClientSC2Call",
            function(self, TargetP, FunctionNameP, ObjectArgsP, TextArgsP)
                if Ctx.IsModOutdated and Ctx.IsModOutdated() then return end
                local fnStr = ""
                pcall(function()
                    local fn = FunctionNameP and FunctionNameP:get()
                    if fn ~= nil then
                        fnStr = (type(fn) == "userdata" and fn.ToString) and tostring(fn:ToString() or "") or tostring(fn)
                    end
                end)
                if fnStr ~= "SC2_ModKaguraFX" then return end

                local pc = nil
                pcall(function() if self then pc = self:get() end end)
                if not Ctx.SafeIsValid(pc) then return end
                local isLoc = false
                pcall(function() isLoc = pc:IsLocalController() == true end)
                if (not isLoc) or Ctx.IsRoomHost() then return end

                local action = ""
                pcall(function()
                    local arr = TextArgsP and TextArgsP:get()
                    if not arr then return end
                    local function toStr(v)
                        if v == nil then return "" end
                        return (type(v) == "userdata" and v.ToString) and tostring(v:ToString() or "") or tostring(v)
                    end
                    if type(arr) == "table" then
                        if arr[1] ~= nil then action = toStr(arr[1]) end
                    elseif arr.ForEach then
                        local k = 0
                        arr:ForEach(function(_, elem)
                            k = k + 1
                            if k == 1 then action = toStr(elem and elem:get() or nil) end
                        end)
                    end
                end)

                ExecuteInGameThread(function()
                    local gi = Ctx.GetGameInstance()
                    if not Ctx.SafeIsValid(gi) or IsScoreAttackActive(gi) then return end
                    if action == "lights_off" then
                        SetAllMapLightsLocal(false)
                    elseif action == "lights_on" then
                        SetAllMapLightsLocal(true)
                    elseif action == "proc_fx" then
                        PlayLocalGlitchPulse(gi)
                    end
                end)
            end
        )
    end

    -- Register all 8 Shift/Ctrl/Alt modifier combinations so bell works while sprinting (Shift) or crouching (Ctrl)!
    -- NOTE: Must use `false` (NOT `nil`) at index 1 because Lua `ipairs` stops at the first `nil`!
    local modCombos = { false }
    if ModifierKey then
        modCombos = {
            false,
            { ModifierKey.SHIFT },
            { ModifierKey.CONTROL },
            { ModifierKey.ALT },
            { ModifierKey.SHIFT, ModifierKey.CONTROL },
            { ModifierKey.SHIFT, ModifierKey.ALT },
            { ModifierKey.CONTROL, ModifierKey.ALT },
            { ModifierKey.SHIFT, ModifierKey.CONTROL, ModifierKey.ALT },
        }
    end
    for _, bind in ipairs({
        { key = Key.RIGHT_MOUSE_BUTTON, fromMouse = true },
        { key = Key.XBUTTON_ONE,        fromMouse = true },
        { key = Key.XBUTTON_TWO,        fromMouse = true },
        { key = Key.NUM_ZERO,           fromMouse = false },
    }) do
        if bind.key then
            local fm = bind.fromMouse
            local cb = function()
                if not State.enabled then return end
                ExecuteInGameThread(function()
                    M.ShakeBell(fm)
                end)
            end
            for _, mods in ipairs(modCombos) do
                pcall(function()
                    if type(mods) == "table" then
                        RegisterKeyBind(bind.key, mods, cb)
                    else
                        RegisterKeyBind(bind.key, cb)
                    end
                end)
            end
        end
    end

    Ctx.Log("KaguraChaos: Initialized (Default=OFF, Inputs=RMB/Mouse4/Mouse5/Num0 [all modifiers], CD=2.0s / Hibana Mask=0s, Prob=5%%, 12-slot SC1 pool)")
end

return M
