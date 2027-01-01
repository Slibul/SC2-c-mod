-- =============================================================================
-- SC2_CustomMarathonMod - Custom Game Per-Stage Gimmick Editor & Trigger Engine
-- Shadow Corridor 2 (UE 5.8.3)
--
-- Scope & Safety:
--   1. STRICTLY Custom Game ONLY (CurrentGameMode == GAMEMODE_CUSTOM).
--      Never touches normal MainGame stages, Score Attack, Magatama Challenge,
--      or Vanilla Marathon.
--   2. Per-gimmick individual 3-state controls for triggerable stage gimmicks:
--        0 = OFF (끄기: 해당 스테이지에서도 비활성화)
--        1 = 기본 (해당 스테이지에서만 원본대로 동작)
--        2 = 추가 (모든 커스텀 스테이지에서 매 곡옥 획득 시 강제 발동)
--      Plus range scale (25%~300%), Mechanical Guardian count/cap (up to 60),
--      Shadow count (up to 8), and Field spawn count (1~3).
--   3. Full Vanilla-Guest Multiplayer sync:
--      - Enemies (Gardians/Shadows/Wanderers) & BP_RainCurseArea_C: native Server replication
--      - BP_Level4_Ghost_C: native SC2_SpawnOnOtherPCs0 self-replication (with scaled Transform)
--      - Glass / Mushroom fields: ClientSC2Call(gs, SpawnMapGimick_Level7_Glass / Level8_Mashroom)
--      - School_MagatamaBell_C: ClientSC2Spawn + ClientRelayActorEvent(SetActorScale3D)
--      - Level 7 Glass & Level 8 Mushroom floor shaders: synced via dedicated MPCs
--        (MaterialParameterCollection_RomanGlassField / MaterialParameterCollection_JyukaiMashroom)
--        using ClientSC2Call(Default__KismetMaterialLibrary, SetScalarParameterValue)
--   4. Unlocks all 9 Custom Game Wanderer (배회자) dials to max 60.
-- =============================================================================

local M = {}

local Ctx = nil

local function T(key, ...)
    if Ctx and type(Ctx.T) == "function" then
        return Ctx.T(key, ...)
    end
    if select("#", ...) > 0 then
        local ok, res = pcall(string.format, key, ...)
        if ok then return res end
    end
    return key
end

local RANGE_SCALES = {
    [0]  = 0.25,
    [1]  = 0.50,
    [2]  = 0.75,
    [3]  = 1.00,
    [4]  = 1.25,
    [5]  = 1.50,
    [6]  = 1.75,
    [7]  = 2.00,
    [8]  = 2.25,
    [9]  = 2.50,
    [10] = 2.75,
    [11] = 3.00,
}

-- Ordered list of the 10 per-stage gimmicks for UI dials, summary, and level mapping
-- maxVal = 2 supports 0=OFF, 1=기본(해당 스테이지만), 2=추가(모든 스테이지 발동/구역 배치)
local GIMMICK_DEFS = {
    { key = "enBell",        dialKey = "sgBell",        lvl = 4,  maxVal = 2, stage = "1장 이계의 학사",   label = "1장 학사: 학교 종소리",        short = "종소리",   param = "범위 배율 · 곡옥 추가" },
    { key = "enRain",        dialKey = "sgRain",        lvl = 5,  maxVal = 2, stage = "2장 장마의 복도",   label = "2장 장마: 저주 비·우천수",     short = "저주비",   param = "범위 배율 · 곡옥 추가" },
    { key = "enShadow",      dialKey = "sgShadow",      lvl = 6,  maxVal = 2, stage = "3장 수국의 골목",   label = "3장 수국: 그림자 주기 난입",   short = "그림자",   param = "시간 주기+경고음 · 파도당 수량(1~25)" },
    { key = "enGhost",       dialKey = "sgGhost",       lvl = 7,  maxVal = 2, stage = "4장 영혼이 머무는 곳", label = "4장 영혼: 유령 비명",        short = "유령",     param = "범위 · 동시 생성 · 곡옥 추가" },
    { key = "enDarkSan",     dialKey = "sgDarkSan",     lvl = 7,  maxVal = 2, stage = "4장 영혼이 머무는 곳", label = "4장 영혼: 어둠 착란·데미지", short = "어둠착란", param = "소등 시 착란·지속 데미지 (난이도 연동)" },
    { key = "enGardian",     dialKey = "sgGardian",     lvl = 8,  maxVal = 2, stage = "5장 제사장",        label = "5장 제사장: 기계인형",         short = "기계인형", param = "수량(60) · 상한(60) · 곡옥 추가" },
    { key = "enGlass",       dialKey = "sgGlass",       lvl = 10, maxVal = 2, stage = "7장 유리의 누각",   label = "7장 유리: 유리 지대",          short = "유리지대", param = "범위(판정+이펙트) · 동시 · 곡옥 추가" },
    { key = "enMashroom",    dialKey = "sgMashroom",    lvl = 11, maxVal = 2, stage = "8장 숲의 마을",     label = "8장 숲: 포자 버섯 지대",       short = "포자버섯", param = "범위(판정+포자) · 동시 · 곡옥 추가" },
    { key = "enExploadMash", dialKey = "sgExploadMash", lvl = 11, maxVal = 2, stage = "8장 숲의 마을",     label = "8장 숲: 구역 폭발 버섯(호박)", short = "폭발버섯", param = "구역당 배치 · 수량(60) · 범위" },
    { key = "enVine",        dialKey = "sgVine",        lvl = 16, maxVal = 2, stage = "DLC 매미의 복도",   label = "DLC 매미: 피안화 덩굴",        short = "덩굴",     param = "범위 배율 · 곡옥 추가" },
}

local LEVEL_TO_DEF = {}
local LEVEL_TO_DEFS = {}
local DIALKEY_TO_DEF = {}
for _, def in ipairs(GIMMICK_DEFS) do
    if not LEVEL_TO_DEF[def.lvl] then LEVEL_TO_DEF[def.lvl] = def end
    if not LEVEL_TO_DEFS[def.lvl] then LEVEL_TO_DEFS[def.lvl] = {} end
    LEVEL_TO_DEFS[def.lvl][#LEVEL_TO_DEFS[def.lvl] + 1] = def
    DIALKEY_TO_DEF[def.dialKey] = def
end

-- Enemy categories that can receive Eternal Prowler (Kuon) player-convergence AI during Higanbana bloom!
-- Default: only Kuon (1); every other Wanderer/Guardian/Trauma category is freely toggleable (0/1).
local VINE_AI_DEFS = {
    { key = "vineAiKuon",       dialKey = "sgVineAiKuon",       pat = "BP_Enemy_Kuon",          default = 1, label = "피안화 영원AI: 영원의 배회자",         short = "영원의 배회자" },
    { key = "vineAiKagurasuzu", dialKey = "sgVineAiKagurasuzu", pat = "BP_Enemy_Kagurasuzu",    default = 0, label = "피안화 영원AI: 카구라 방울의 배회자",   short = "카구라 방울의 배회자" },
    { key = "vineAiHaikara",    dialKey = "sgVineAiHaikara",    pat = "BP_Enemy_Haikara",       default = 0, label = "피안화 영원AI: 하이카라",              short = "하이카라" },
    { key = "vineAiMizuchi",    dialKey = "sgVineAiMizuchi",    pat = "BP_Enemy_Mizuchi",       default = 0, label = "피안화 영원AI: 물뱀",                  short = "물뱀" },
    { key = "vineAiSion",       dialKey = "sgVineAiSion",       pat = "BP_Enemy_Sion",          default = 0, label = "피안화 영원AI: 시온",                  short = "시온" },
    { key = "vineAiTeruteru",   dialKey = "sgVineAiTeruteru",   pat = "BP_Enemy_TeruTeru",      default = 0, label = "피안화 영원AI: 테루테루보즈",          short = "테루테루보즈" },
    { key = "vineAiUzu",        dialKey = "sgVineAiUzu",        pat = "BP_Enemy_Uzunomai",      default = 0, label = "피안화 영원AI: 소용돌이 춤을 추는 자", short = "소용돌이 춤을 추는 자" },
    { key = "vineAiGaragara",   dialKey = "sgVineAiGaragara",   pat = "BP_Enemy_MenBall",       default = 0, label = "피안화 영원AI: 가라가라",              short = "가라가라" },
    { key = "vineAiMusebime",   dialKey = "sgVineAiMusebime",   pat = "BP_Enemy_Musebime",      default = 0, label = "피안화 영원AI: 울부짖는 여인",         short = "울부짖는 여인" },
    { key = "vineAiGardian",    dialKey = "sgVineAiGardian",    pat = "BP_Enemy_Level5Gardian", default = 0, label = "피안화 영원AI: 기계 인형",             short = "기계 인형" },
    { key = "vineAiTrauma",     dialKey = "sgVineAiTrauma",     pat = "BP_Enemy_Trauma",        default = 0, label = "피안화 영원AI: 트라우마",              short = "트라우마" },
}
local VINE_AI_BY_DIALKEY = {}
for _, vdef in ipairs(VINE_AI_DEFS) do
    VINE_AI_BY_DIALKEY[vdef.dialKey] = vdef
end

local CUSTOM_ENEMY_DIAL_NAMES = {
    "UMG_ButtonDaialBase_Enemy_Kagurasuzu",
    "UMG_ButtonDaialBase_Enemy_Haikara",
    "UMG_ButtonDaialBase_Enemy_Mizuchi",
    "UMG_ButtonDaialBase_Enemy_Sion",
    "UMG_ButtonDaialBase_Enemy_Teruteru",
    "UMG_ButtonDaialBase_Enemy_Uzu",
    "UMG_ButtonDaialBase_Enemy_Kuon",
    "UMG_ButtonDaialBase_Enemy_Garagara",
    "UMG_ButtonDaialBase_Enemy_Musebime",
}

local MPC_MAIN_PATH       = "/Game/Materials/Master/MaterialParameterCollection.MaterialParameterCollection"
local MPC_GLASS_PATH      = "/Game/Materials/Master/MaterialParameterCollection_RomanGlassField.MaterialParameterCollection_RomanGlassField"
local MPC_MASHROOM_PATH   = "/Game/Materials/Master/MaterialParameterCollection_JyukaiMashroom.MaterialParameterCollection_JyukaiMashroom"
local NS_GLASS_BURST_PATH = "/Game/Effects/NS_RomanGlassBurst.NS_RomanGlassBurst"
local NS_VINE_BURST_PATH  = "/Game/Effects/NS_HiganbanaBurst.NS_HiganbanaBurst"
local SFX_SC1_VINE_PATH   = "/Game/Sounds/SE/Other/SC1_VineEffect.SC1_VineEffect"
local SFX_L3_SIREN_PATH   = "/Game/Sounds/SE/Other/Siren.Siren"
local SFX_L3_END_PATH     = "/Game/Sounds/SE/Other/Electoro_Down.Electoro_Down"
local SFX_L4_GHOST_CUE    = "/Game/Sounds/SE/Other/Level4_Ghost_Cue.Level4_Ghost_Cue"
local SFX_L5_GARDIAN_PATH = "/Game/Sounds/SE/Enemy/Level5_Gardian/Gardian_Switch.Gardian_Switch"
local SFX_L7_GLASS_PATH   = "/Game/Sounds/SE/Other/Level7_GlasFealdBurst.Level7_GlasFealdBurst"
local SFX_L8_MASH_PATH    = "/Game/Sounds/SE/Interact/Light/Light_Mashoroom_Meta.Light_Mashoroom_Meta"
local SM_CRISTAL_PATH     = "/Game/Mesh/Props/RomanCristal.RomanCristal"
local SM_CRISTAL_S_PATH   = "/Game/Mesh/Props/RomanCristal_Single.RomanCristal_Single"
local SM_HIGANBANA_PATH   = "/Game/Mesh/Props/Props_Higurashi/Higanbana.Higanbana"
local SM_HIGAN_FOL_PATH   = "/Game/Mesh/Props/Props_Higurashi/Higanbana_Folige.Higanbana_Folige"
local SM_MASHROOM_PATH    = "/Game/Mesh/Props/Mashroom_Expload.Mashroom_Expload"
local MAT_MASHROOM_PATH   = "/Game/Materials/M_SP_SnailMashroom.M_SP_SnailMashroom"
local MAT_WALL_MASH_PATH  = "/Game/Materials/M_Level7_WallMashroom.M_Level7_WallMashroom"
local EXPLOAD_MASH_PATH   = "/Game/BluePrints/MapSpawnSet/Traps/BP_ExploadMashroom.BP_ExploadMashroom_C"
local PP_DIST_FOG_PATH    = "/Game/Materials/PostProcess/PostprocessMaterial_DistanceFog.PostprocessMaterial_DistanceFog"
local PP_SHINSI_MIST_PATH = "/Game/Materials/PostProcess/PostprocessMaterial_ShadowOfShinsiMist.PostprocessMaterial_ShadowOfShinsiMist"
local SFX_FOG_WIND_PATH   = "/Game/Sounds/Enviroment/Wind_Cave_Meta.Wind_Cave_Meta"

local State = {
    inHook = false,
    hookDepth = 0,
    crystalDeferPending = false,
    levelEpoch = 0,
    lastMagTriggerAt = 0,
    lastTriggeredMagCount = -1,
    lastMagLoc = nil,
    lastMagActor = nil,
    lastMagTakerPS = nil,
    lastMagCapturedAt = 0,
    processedActors = {},   -- [addr] = { epoch, scale, off }
    knownGardians = {},     -- [addr] = true
    knownShadows = {},      -- [addr] = true
    lightBaseAtten = {},    -- [addr] = baseAttenuationRadius
    mpcGlassObj = nil,
    mpcGlassParams = {},
    mpcGlassLogged = false,
    mpcGlassTries = 0,
    mpcMashroomObj = nil,
    mpcMashroomParams = {},
    mpcMashroomLogged = false,
    mpcMashroomTries = 0,
    mpcLastGuestSend = {},  -- [paramKey] = { at, val }
    mashForced = {},        -- [pawnAddr] = { confirmed, at }
    mashDiagLogged = false,
    rainBpSpawned = {},     -- [pawnAddr] = pawn (keep valid across Retry so SpawnRainBP never duplicates)
    activeRainZones = {},   -- { { mag, loc, radius } }
    modSpawnedRainAreas = {}, -- { BP_RainCurseArea_C, ... } mod-spawned rain boxes for ClearWeather RainStop/RainRestart
    lastClearWeatherActive = false, -- tracks BeClearWetherByCalta / StopRain transitions
    rainForcedLocal = false,
    spawnedActors = {},     -- { { actor, nonRep, cls, loc } } tracked for clean Retry teardown
    allDecorActors = {},    -- EVERY replicated StaticMeshActor spawned by SpawnReplicatedDecorMesh (zero orphan leaks!)
    spawnedFieldRecords = {}, -- { { cls, loc, kind } } for guaranteed Guest Despawn even after sublevel unload
    exploadMashPlacedEpoch = -1,
    exploadMashSpawnDoneEpoch = -1,
    destroyedAddrs = {},      -- [addr] = os.clock() (tracks K2_DestroyActor calls before UE5 GC collects them)
    capturedTransitions = {}, -- [idx] = { X, Y, Z, yaw, src } snapshotted right before BP_MapGenerateManager:CleanupVals clears MapArearState!
    capturedTransitionsEpoch = -1,
    capturedAreaSpec = nil,   -- { tiles, size, origin }
    mapWideStartEpoch = -1,
    glassMapWideFilled = -1,
    exploadMashBaseRadius = {}, -- [addr] = original unscaled DamageAreaCollision radius
    spawnedExploadMash = {},    -- { { actor, loc, scale } } mod-spawned BP_ExploadMashroom_C for late-joiner sync
    exploadMashSyncedPCs = {},  -- [pcAddr] = levelEpoch (tracks which Guests already received paced pumpkin spawn stream)
    exploadTriggered = {},      -- [actorAddr] = true (prevents double Expload between native overlap & Host proximity guard)
    exploadPodCache = {},       -- cached static { actor, addr, x, y, z, r2, dmgR2 } -> ZERO FindAllOf/K2_GetActorLocation per 350ms tick!
    nonCdoAddrs = {},           -- [addr] = true (eliminates repeated GetFullName C++ FString allocations!)
    cdoAddrs = {},              -- [addr] = true
    stageStartClock = 0,
    stageStartedEpoch = -1,
    guestRpcQueues = {},        -- [pcAddr] = { pc, hi = {}, hiHead = 1, lo = {}, loHead = 1 } (2-lane priority anti-overflow Guest queue!)
    guestPrewarmed = {},        -- [pcAddr] = levelEpoch (cross-stage class/MPC/sound FNetGUIDCache pre-warmed)
    guestPrewarmReadyAt = {},   -- [pcAddr] = os.clock() ready timestamp after pre-warm
    guestInitialSynced = {},    -- [pcAddr] = levelEpoch (initial party Guests caught up after loading gate opens)
    guestSeenFields = {},       -- [pcAddr] = { [kind:x,y,z] = true } (prevents duplicate field/bell/ghost spawns per Guest)
    guestVineSpawnedLocs = {},  -- [pcAddr] = { { X, Y, Z }, ... } (every non-replicated BP_Higurashi_Vine_C spawned on Guest)
    guestVineFlowers = {},      -- { StaticMeshActor, ... } replicated Higanbana flowers for late-joiner visibility sync
    glassGuestEnforced = {},    -- [pcAddr.."_"..fieldAddr] = { stage, at } (2-stage Guest collision-pulse BeginOverlap trigger)
    glassFieldBornAt = {},      -- [fieldAddr] = os.clock() spawn time (so Stage 2 Guest pulse fires AFTER 3s Radius timeline!)
    hostGlassRetryAt = 0,       -- throttles Host Glass overlap re-enforcement retries
    rainBoxCache = {},          -- [addr] = { ra, ac, cx, cy, cz, ex, ey, ez, ext } cached static RainCurseArea boxes (ZERO 752-actor C++ loop per tick!)
    darkSanStartLoc = nil,      -- cached Player Start Actor location (true Start Room BaseArea immunity for remote Guests!)
    darkSanStartEpoch = -1,
    fogNormal = nil,            -- { ppv, matObj, isWide, weight, stack, zones={}, hostW, guestW={}, syncedPCs={} }
    fogShinsi = nil,            -- { ppv, matObj, isWide, weight, stack, zones={}, hostW, guestW={}, syncedPCs={} }
    shinsiKegareLocal = false,  -- true when mod forced InKegare_AllMap=true on Host for Shinshi fog
    shinsiKegareGuests = {},    -- [psAddr] = { pc, ps, active } remote Guest InKegare_AllMap enforcement
    guestLightState = {},       -- [psAddr] = { lit, at, src } live Guest light tracking from SC2_SetPawnLights & SyncVar
    heightFog = nil,            -- { actor, comp, spawned, orig={...}, density, hostD, guestD={}, syncedPCs={} }
    ppDistFogObj = nil,
    ppShinsiMistObj = nil,
    sfxFogWindObj = nil,
    mapSanForced = {},          -- [psAddr] = { pc, ps, isLocal, active } unified MapSANEffect state across Ghosts & Bells
    guestRainForced = {},       -- [psAddr] = { pc, ps, rain, mag } remote Guest InKegare_Rain / RinuMagatama enforcement
    darkSanL4SuppressedPCs = {}, -- [pcAddr] = levelEpoch (Level 4 enDarkSan==0 Guest suppression tracking)
    removedVanillaExpload = {}, -- { { cls, loc } } Level 8 vanilla hubs removed when enExploadMash==0
    decorHostActor = nil,   -- visible non-replicated StaticMeshActor (bHidden=false!) owning all decor HISMs
    glassCrystalMap = {},   -- [fieldAddr] = { crystalActor, ... } (Vanilla-Guest replicated subset)
    glassFieldHisms = {},   -- [fieldAddr] = { hismCluster, ... } (full-radius Host HISM)
    glassTileClaimed = {},  -- [surfaceKey] = fieldAddr (prevents 3 overlapping fields triple-stacking same tile)
    mashFieldHisms = {},    -- [fieldAddr] = { hismMash, ... } (Level 8 Mushroom floor/wall colony Host HISM)
    mashVisualMap = {},     -- [fieldAddr] = { mashActor, ... } (Vanilla-Guest replicated subset)
    mashTileClaimed = {},   -- [surfaceKey] = fieldAddr
    mashMeshObj = nil,
    mashMatObj = nil,
    mashBaseScale = 1.0,
    mashMeshLogged = false,
    glassDiagLogged = false,
    ghostEnforcedAddrs = {},
    trackedZones = { glass = {}, mashroom = {}, ghost = {}, bell = {}, rain = {} },
    rainBaseSpec = {},      -- [addr] = { bx, by, bz, rad } unscaled post-Setup dimensions (prevents compound scaling)
    rainAreaForcedLocal = false,
    rainAreaDiagLogged = false,
    pcCache = { list = {}, at = 0, epoch = -1 },
    wideGlassStream = nil,  -- proximity-streamed Map-Wide Glass state (zero 20s startup stall!)
    wideVineStream = nil,   -- proximity-streamed Higanbana Vine state (zero Magatama#1 stall!)
    vineTileClaimed = {},   -- [floorIdx] = true
    guestVineState = {},    -- [pcAddr] = { epoch, prewarmed, readyAt, claimed, totalSent, burstCount, lastX, lastY, lastZ }
    guestVineLastPumpAt = 0,
    guestVineDecorSpawned = false,
    startGimmickCatchupAt = 0,
    kuonCache = { list = {}, at = 0, epoch = -1 },
    addInstancesMode = nil, -- nil=unprobed, true=batch AddInstances works, false=use hoisted AddInstance
    lateJoinSynced = {},    -- [pcAddr] = levelEpoch (deduplicates initial late-joiner gimmick replay)
    overlayMatHisms = {},   -- legacy cleanup list
    glassOverlayMat = nil,
    glassOverlayChecked = false,
    vineHisms = {},         -- { hismVine, hismFlower } (full-map Host HISM)
    vineFullMapSpawned = false,
    vineMeshObj = nil,
    mapGeo = nil,           -- cached { floors, walls, roofs, tileHisms } from BP_MapGenerateManager TileHISMs
    mapGeoEpoch = -1,
    crystalMeshes = {},     -- { { mesh, scale, bx, by, bz } } cached RomanCristal / RomanCristal_Single
    crystalCacheLogged = false,
    crystalDiagLogged = false,
    higanMeshes = {},       -- { { mesh, scale, bx, by, bz } } cached Higanbana / Higanbana_Folige
    vineDiagLogged = false,
    kuonBbKeys = nil,       -- { [bbAssetAddr] = { vec = { FName, ... }, obj = { FName, ... } } }
    kuonLastMoveAt = {},    -- [kuonAddr] = os.clock()
    kuonLastDriveAt = 0,
    kuonCursor = 1,
    kuonDiagLogged = false,
    mpcMainObj = nil,
    nsGlassObj = nil,
    nsVineObj = nil,
    sfxVineObj = nil,
    sfxSirenObj = nil,
    sfxElecDownObj = nil,
    sfxL4GhostCueObj = nil,
    sfxGardianObj = nil,
    sfxGlassObj = nil,
    sfxMashObj = nil,
    guestSoundPrewarmAt = {}, -- [assetPath] = os.clock() of last silent NetGUID pre-warm on guests
    l3ActorRef = nil,
    l3Phase = "idle",       -- "idle" | "countdown" | "spawning" | "post_wait" | "endgame_done"
    l3LastTickAt = 0,
    l3Countdown = 0.0,
    l3Interval = 0.0,
    l3PrewarmedStart = false,
    l3PrewarmedEnd = false,
    l3WaveTarget = 0,
    l3WaveSpawned = 0,
    l3NextSpawnWait = 0.0,
    l3PostTimer = 0.0,
    l3WaveEndgame = false,
    l3EndgameBoosted = false,
    l3WaveShadows = {},
    l3MapGimicCur = 0.0,
    l3MapGimicTarget = 0.0,
    darkSanSoundComp = nil,
    darkSanByPs = {},
    darkSanHidingPs = {},
    darkSanHotaruyaLocs = nil,
    darkSanHotaruyaEpoch = -1,
    darkSanHotaruyaRetryAt = 0,
    darkSanL4Actor = nil,
    darkSanL4Epoch = -1,
    darkSanL4HostStopped = false,
    darkSanDiagLogged = false,
}

local function LogAlwaysSafe(fmt, ...)
    if Ctx and type(Ctx.LogAlways) == "function" then
        Ctx.LogAlways(fmt, ...)
    elseif Ctx and type(Ctx.Log) == "function" then
        Ctx.Log(fmt, ...)
    end
end

-- =============================================================================
-- 1. Settings Normalization & Helpers
-- =============================================================================
function M.DefaultSettings()
    local d = {
        enBell           = 1, -- 0=OFF, 1=기본(해당 스테이지), 2=추가(모든 스테이지 매 곡옥)
        enRain           = 1,
        enShadow         = 1,
        enGhost          = 1,
        enDarkSan        = 1, -- 0=OFF, 1=기본(4장 영혼이 머무는 곳만), 2=추가(전 스테이지 소등 시 착란·데미지)
        enGardian        = 1,
        enGlass          = 1,
        enMashroom       = 1,
        enExploadMash    = 1, -- 0=OFF, 1=기본(8장 숲의 마을 구역), 2=추가(전 스테이지 구역 배치)
        enVine           = 1,
        gardianCount     = 0, -- 0=원본, 1..60
        gardianMax       = 0, -- 0=무제한(상한 없음), 1..60
        rangeScaleIdx    = 3, -- 3=100% (기본), 0..11 => 25%..300%
        shadowCount      = 0, -- 0=원본(일반10/최종25), 1..25
        fieldSpawnCount  = 1, -- 1..3
        exploadMashCount = 0, -- 0=기본(모든 구역 경계), 1..60
        globalBell       = 0, -- 0=OFF (범위 배율), 1=ON (발동 시 맵 전역)
        globalGhost      = 0, -- 0=OFF (범위 배율), 1=ON (발동 시 맵 전역)
        globalGlass      = 0, -- 0=OFF (범위 배율), 1=발동 시 맵 전역, 2=시작부터 맵 전역 (상시)
        globalMashroom   = 0, -- 0=OFF (범위 배율), 1=발동 시 맵 전역, 2=시작부터 맵 전역 (상시)
        globalVine       = 0, -- 0=OFF (곡옥 발동 시), 1=시작부터 맵 전역 (상시)
        enCustomFog      = 0, -- 자작 기믹: 0=OFF, 1=곡옥 지대(지역), 2=곡옥 발동(맵 전역), 3=시작부터 맵 전역(상시)
        enShinsiFog      = 0, -- 자작 기믹(신자의 안개): 0=OFF, 1=곡옥 지대(지역), 2=곡옥 발동(맵 전역), 3=시작부터 맵 전역(상시)
    }
    for _, vdef in ipairs(VINE_AI_DEFS) do
        d[vdef.key] = vdef.default
    end
    return d
end

local function ClampInt(v, lo, hi, def)
    local n = tonumber(v)
    if not n then return def end
    n = math.floor(n + 0.5)
    if n < lo then return lo end
    if n > hi then return hi end
    return n
end

function M.NormalizeSettings(tbl, legacyMode)
    local out = M.DefaultSettings()
    if type(tbl) == "table" then
        local legacyOff = (tbl.enBell == nil and tonumber(tbl.mode) == 1)
        for _, def in ipairs(GIMMICK_DEFS) do
            if tbl[def.key] ~= nil then
                out[def.key] = ClampInt(tbl[def.key], 0, def.maxVal, 1)
            elseif legacyOff then
                out[def.key] = 0
            else
                out[def.key] = 1
            end
        end
        out.gardianCount     = ClampInt(tbl.gardianCount, 0, 60, 0)
        out.gardianMax       = ClampInt(tbl.gardianMax, 0, 60, 0)
        out.rangeScaleIdx    = ClampInt(tbl.rangeScaleIdx, 0, 11, 3)
        out.shadowCount      = ClampInt(tbl.shadowCount, 0, 25, 0)
        out.fieldSpawnCount  = ClampInt(tbl.fieldSpawnCount, 1, 3, 1)
        out.exploadMashCount = ClampInt(tbl.exploadMashCount, 0, 60, 0)
        out.globalBell       = ClampInt(tbl.globalBell, 0, 1, 0)
        out.globalGhost      = ClampInt(tbl.globalGhost, 0, 1, 0)
        out.globalGlass      = ClampInt(tbl.globalGlass, 0, 2, 0)
        out.globalMashroom   = ClampInt(tbl.globalMashroom, 0, 2, 0)
        out.globalVine       = ClampInt(tbl.globalVine, 0, 1, 0)
        out.enCustomFog      = ClampInt(tbl.enCustomFog, 0, 3, 0)
        out.enShinsiFog      = ClampInt(tbl.enShinsiFog, 0, 3, 0)
        for _, vdef in ipairs(VINE_AI_DEFS) do
            out[vdef.key] = ClampInt(tbl[vdef.key], 0, 1, vdef.default)
        end
    end
    return out
end

local function ResolveIsNormalTarget(target)
    if type(target) == "boolean" then
        return target
    end
    if type(target) == "table" and target.isNormalTab ~= nil then
        return target.isNormalTab == true
    end
    local gi = target
    if (not gi) and Ctx and type(Ctx.GetGameInstance) == "function" then
        gi = Ctx.GetGameInstance()
    end
    if Ctx and Ctx.SafeIsValid(gi) and Ctx.GAMEMODE_MAIN ~= nil then
        local gm = tonumber(gi.CurrentGameMode)
        local lvl = tonumber(gi.CurrentLevel) or 0
        if lvl >= 4 then
            if gm == Ctx.GAMEMODE_MAIN then
                return true
            elseif Ctx.GAMEMODE_MARASON ~= nil and gm == Ctx.GAMEMODE_MARASON then
                return (tonumber(Ctx.Config and Ctx.Config.marathonStageGimmickEnabled) or 0) == 1
            end
        end
    end
    return false
end

function M.IsNormalTarget(target)
    return ResolveIsNormalTarget(target)
end

function M.GetSettings(target)
    local isNormal = ResolveIsNormalTarget(target)
    if Ctx and Ctx.Config then
        if isNormal then
            if type(Ctx.Config.normalStageGimmick) ~= "table" then
                Ctx.Config.normalStageGimmick = M.DefaultSettings()
            end
            return Ctx.Config.normalStageGimmick
        else
            if type(Ctx.Config.customStageGimmick) ~= "table" then
                Ctx.Config.customStageGimmick = M.NormalizeSettings(nil, Ctx.Config.stageGimmickMode)
            end
            return Ctx.Config.customStageGimmick
        end
    end
    return M.DefaultSettings()
end

function M.IsStageGimmickEnabled(curLvl, target)
    local def = LEVEL_TO_DEF[curLvl]
    if not def then return true end
    local s = M.GetSettings(target)
    return (tonumber(s[def.key]) ~= 0)
end

function M.GetRangeScale(idx, target)
    local s = M.GetSettings(target)
    local i = (idx ~= nil) and ClampInt(idx, 0, 11, 3) or ClampInt(s.rangeScaleIdx, 0, 11, 3)
    return RANGE_SCALES[i] or 1.0
end

function M.GetRangeScaleLabel(idx)
    local r = M.GetRangeScale(idx)
    local pct = math.floor(r * 100 + 0.5)
    if pct == 100 then return T("100% (기본)") end
    return string.format("%d%% (%.2fx)", pct, r)
end

function M.CountGimmickStates(target)
    local s = M.GetSettings(target)
    local offCnt, defCnt, addCnt = 0, 0, 0
    for _, def in ipairs(GIMMICK_DEFS) do
        local v = ClampInt(s[def.key], 0, def.maxVal, 1)
        if v == 0 then
            offCnt = offCnt + 1
        elseif v == 2 then
            addCnt = addCnt + 1
        else
            defCnt = defCnt + 1
        end
    end
    return offCnt, defCnt, addCnt, #GIMMICK_DEFS
end

local MAP_WIDE_RADIUS = 50000.0 -- 500m covers 100% of even the largest 6x6 generated map!
local MAP_WIDE_SCALE  = 40.0    -- RelativeScale3D on Sphere/AreaCollision (40 * 1500..3000cm = 600..1200m; survives Radius timeline!)

local function IsKindMapWide(kind, target)
    local s = M.GetSettings(target)
    if kind == "bell"     then return ClampInt(s.globalBell, 0, 1, 0) >= 1 end
    if kind == "ghost"    then return ClampInt(s.globalGhost, 0, 1, 0) >= 1 end
    if kind == "glass"    then return ClampInt(s.globalGlass, 0, 2, 0) >= 1 end
    if kind == "mashroom" then return ClampInt(s.globalMashroom, 0, 2, 0) >= 1 end
    if kind == "vine"     then return ClampInt(s.globalVine, 0, 1, 0) >= 1 end
    return false
end

local function CountMapWideEnabled(target)
    local s = M.GetSettings(target)
    local c = 0
    if ClampInt(s.globalBell, 0, 1, 0) >= 1 then c = c + 1 end
    if ClampInt(s.globalGhost, 0, 1, 0) >= 1 then c = c + 1 end
    if ClampInt(s.globalGlass, 0, 2, 0) >= 1 then c = c + 1 end
    if ClampInt(s.globalMashroom, 0, 2, 0) >= 1 then c = c + 1 end
    if ClampInt(s.globalVine, 0, 1, 0) >= 1 then c = c + 1 end
    return c
end

function M.IsModified(target)
    local s = M.GetSettings(target)
    local offCnt, _, addCnt = M.CountGimmickStates(target)
    local vineAiDiff = false
    for _, vdef in ipairs(VINE_AI_DEFS) do
        if ClampInt(s[vdef.key], 0, 1, vdef.default) ~= vdef.default then
            vineAiDiff = true
            break
        end
    end
    return (offCnt > 0)
        or (addCnt > 0)
        or (s.gardianCount ~= 0)
        or (s.gardianMax ~= 0)
        or (s.rangeScaleIdx ~= 3)
        or (s.shadowCount ~= 0)
        or (s.fieldSpawnCount > 1)
        or (s.exploadMashCount ~= 0)
        or (CountMapWideEnabled(target) > 0)
        or (ClampInt(s.enCustomFog, 0, 3, 0) > 0)
        or (ClampInt(s.enShinsiFog, 0, 3, 0) > 0)
        or vineAiDiff
end

function M.GetShortSummary(target)
    local s = M.GetSettings(target)
    local offCnt, defCnt, addCnt, total = M.CountGimmickStates(target)
    local parts = {}
    if offCnt == total then
        parts[#parts + 1] = T("전체 OFF")
    elseif addCnt > 0 then
        parts[#parts + 1] = T("추가 %d", addCnt)
        if offCnt > 0 then parts[#parts + 1] = string.format("OFF %d", offCnt) end
    elseif offCnt > 0 then
        parts[#parts + 1] = string.format("ON %d/%d", total - offCnt, total)
    else
        parts[#parts + 1] = T("기본")
    end
    local r = M.GetRangeScale(s.rangeScaleIdx)
    if math.abs(r - 1.0) > 0.01 then
        parts[#parts + 1] = T("범위%d%%", math.floor(r * 100 + 0.5))
    end
    local gw = CountMapWideEnabled(target)
    if gw > 0 then
        parts[#parts + 1] = T("전역%d", gw)
    end
    if s.gardianCount > 0 then
        parts[#parts + 1] = T("인형%d", s.gardianCount)
    end
    if s.gardianMax > 0 then
        parts[#parts + 1] = T("상한%d", s.gardianMax)
    end
    if s.shadowCount > 0 then
        parts[#parts + 1] = T("그림자%d", s.shadowCount)
    end
    if s.fieldSpawnCount > 1 then
        parts[#parts + 1] = T("생성x%d", s.fieldSpawnCount)
    end
    if s.exploadMashCount > 0 then
        parts[#parts + 1] = T("폭발버섯%d", s.exploadMashCount)
    end
    local cf = ClampInt(s.enCustomFog, 0, 3, 0)
    if cf > 0 then
        parts[#parts + 1] = (cf == 1) and T("일반안개(지대)") or ((cf == 3) and T("일반안개(상시)") or T("일반안개(전역)"))
    end
    local sf = ClampInt(s.enShinsiFog, 0, 3, 0)
    if sf > 0 then
        parts[#parts + 1] = (sf == 1) and T("신자안개(지대)") or ((sf == 3) and T("신자안개(상시)") or T("신자안개(전역)"))
    end
    return table.concat(parts, " · ")
end

local function StateLabelShort(val, maxVal)
    if val == 0 then return "OFF" end
    if val == 2 and maxVal >= 2 then return T("추가") end
    return T("기본")
end

function M.ToggleCurrentOrAllFromAdmin(gi)
    local isNormal = ResolveIsNormalTarget(gi)
    local s = M.GetSettings(isNormal)
    local curLvl = (Ctx and Ctx.SafeIsValid(gi)) and (tonumber(gi.CurrentLevel) or 0) or 0
    local defs = LEVEL_TO_DEFS[curLvl]
    local msg = ""
    if isNormal and Ctx and Ctx.Config and tonumber(Ctx.Config.normalStageGimmickEnabled) ~= 1 then
        Ctx.Config.normalStageGimmickEnabled = 1
    end
    if defs and #defs > 0 then
        local first = defs[1]
        local cur = ClampInt(s[first.key], 0, first.maxVal, 1)
        local nextVal
        if first.maxVal >= 2 then
            nextVal = (cur == 1) and 2 or ((cur == 2) and 0 or 1)
        else
            nextVal = (cur == 0) and 1 or 0
        end
        local names = {}
        for _, d in ipairs(defs) do
            s[d.key] = (nextVal <= d.maxVal) and nextVal or d.maxVal
            names[#names + 1] = T(d.label)
        end
        msg = string.format("%s: %s", table.concat(names, " / "), StateLabelShort(nextVal, first.maxVal))
    else
        local offCnt, _, addCnt = M.CountGimmickStates(isNormal)
        local nextVal
        if addCnt > 0 then
            nextVal = 0
        elseif offCnt > 0 then
            nextVal = 1
        else
            nextVal = 2
        end
        M.SetAllGimmicksMode(nextVal, isNormal)
        if nextVal == 2 then
            msg = T("곡옥 스테이지 기믹: 전체 추가 (모든 스테이지 발동)")
        elseif nextVal == 0 then
            msg = T("모든 스테이지 기믹: 전체 OFF")
        else
            msg = T("모든 스테이지 기믹: 기본 (해당 스테이지만)")
        end
        return msg
    end
    if Ctx and type(Ctx.SaveConfig) == "function" then pcall(Ctx.SaveConfig) end
    return msg
end

function M.SetAllGimmicksMode(val, target)
    local s = M.GetSettings(target)
    for _, def in ipairs(GIMMICK_DEFS) do
        if val == 2 then
            s[def.key] = (def.maxVal >= 2) and 2 or 1
        elseif val == 0 then
            s[def.key] = 0
        else
            s[def.key] = 1
        end
    end
    if val == 0 then
        s.enCustomFog = 0
        s.enShinsiFog = 0
    end
    if Ctx and type(Ctx.SaveConfig) == "function" then pcall(Ctx.SaveConfig) end
    return s
end

function M.SetAllGimmicksEnabled(val, target)
    return M.SetAllGimmicksMode((val == 0) and 0 or 1, target)
end

function M.ResetToDefaults(target)
    local isNormal = ResolveIsNormalTarget(target)
    local def = M.DefaultSettings()
    if Ctx and Ctx.Config then
        if isNormal then
            Ctx.Config.normalStageGimmick = def
            Ctx.Config.normalStageGimmickEnabled = 0
            Ctx.Config.marathonStageGimmickEnabled = 0
        else
            Ctx.Config.customStageGimmick = def
            Ctx.Config.stageGimmickMode = 0
        end
        if type(Ctx.SaveConfig) == "function" then pcall(Ctx.SaveConfig) end
    end
    return def
end

-- =============================================================================
-- 2. Safety Guards & Engine Utilities
-- =============================================================================
local function IsScoreAttackActive(gi)
    if not Ctx or not Ctx.SafeIsValid(gi) then return false end
    local isSA = false
    pcall(function()
        local saLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2ScoreAttackSubsystem")
        if Ctx.SafeIsValid(saLib) then
            isSA = saLib:SC2_IsScoreAttack(gi) == true
        end
    end)
    return isSA
end

function M.CanRun(gi)
    if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then return false end
    if not Ctx or not Ctx.SafeIsValid(gi) then return false end
    -- Allow Custom Game (customStageGimmick), Normal MainGame (normalStageGimmick when normalStageGimmickEnabled == 1),
    -- OR Vanilla Marathon (GAMEMODE_MARASON == 3 when marathonStageGimmickEnabled == 1[normal] or 2[custom]).
    -- Strictly NEVER runs in Magatama Challenge (1), Challenge (4), Score Attack, or Boss stages!
    local curGm = tonumber(gi.CurrentGameMode) or 0
    local isCustom = (curGm == Ctx.GAMEMODE_CUSTOM)
    local isNormalEnabled = (Ctx.GAMEMODE_MAIN ~= nil)
        and (curGm == Ctx.GAMEMODE_MAIN)
        and (tonumber(Ctx.Config and Ctx.Config.normalStageGimmickEnabled) == 1)
    local marMode = tonumber(Ctx.Config and Ctx.Config.marathonStageGimmickEnabled) or 0
    local isMarathonEnabled = (Ctx.GAMEMODE_MARASON ~= nil)
        and (curGm == Ctx.GAMEMODE_MARASON)
        and (marMode == 1 or marMode == 2)
    if (not isCustom) and (not isNormalEnabled) and (not isMarathonEnabled) then return false end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl < 4 or curLvl == 9 or curLvl == 13 or curLvl == 14 or curLvl == 17 then
        return false
    end
    local useNormalSet = isNormalEnabled or (isMarathonEnabled and marMode == 1)
    if not M.IsModified(useNormalSet) then return false end
    if IsScoreAttackActive(gi) then return false end
    if Ctx.IsMultiplayer(gi) and (not Ctx.IsRoomHost()) then return false end
    return true
end

-- Game-thread-only timer helper (NEVER use ExecuteWithDelay async thread, which races lua_State* L with GameThread!)
local function DelayOnGameThread(ms, fn)
    if type(ExecuteInGameThreadWithDelay) == "function" then
        ExecuteInGameThreadWithDelay(ms, function()
            local ok, err = pcall(fn)
            if not ok then
                LogAlwaysSafe("StageGimmick Delay error: %s", tostring(err))
            end
        end)
    elseif type(ExecuteInGameThread) == "function" then
        ExecuteInGameThread(function()
            local ok, err = pcall(fn)
            if not ok then
                LogAlwaysSafe("StageGimmick Exec error: %s", tostring(err))
            end
        end)
    end
end

local function CountTArraySafe(arr)
    if not arr then return 0 end
    if type(arr) == "table" then return #arr end
    local ok, n = pcall(function() return arr:GetArrayNum() end)
    if ok and type(n) == "number" then return n end
    local c = 0
    pcall(function() arr:ForEach(function() c = c + 1 end) end)
    return c
end

-- Native UE4SS TArray clear (KismetArrayLibrary:Array_Clear is a CustomThunk wildcard that silently fails from Lua!)
local function ClearTArraySafe(arr)
    if not arr then return false end
    local ok = pcall(function()
        if arr.Empty then arr:Empty() end
    end)
    return ok
end

local function GetActorLocSafe(actor)
    if not Ctx or not Ctx.SafeIsValid(actor) then return nil end
    local loc = nil
    pcall(function()
        local l = actor:K2_GetActorLocation()
        if l then loc = { X = tonumber(l.X) or 0, Y = tonumber(l.Y) or 0, Z = tonumber(l.Z) or 0 } end
    end)
    return loc
end

local function GetLocalPawn(gi)
    if Ctx.SafeIsValid(gi) then
        local p = nil
        pcall(function() p = gi.PlayerPawn end)
        if Ctx.SafeIsValid(p) then
            local dying = false
            pcall(function() dying = (p.bActorIsBeingDestroyed == true) end)
            if not dying then return p end
        end
    end
    local c = State.pcCache
    if c and c.epoch == State.levelEpoch and #c.list > 0 then
        for _, pc in ipairs(c.list) do
            if Ctx.SafeIsValid(pc) then
                local isLoc = false
                pcall(function() isLoc = pc:IsLocalController() == true end)
                if isLoc then
                    local p = nil
                    pcall(function() p = pc:K2_GetPawn() end)
                    if not Ctx.SafeIsValid(p) then pcall(function() p = pc.Pawn end) end
                    if Ctx.SafeIsValid(p) then return p end
                end
            end
        end
    end
    local list = FindAllOf("SC2PlayerController")
    if type(list) == "table" then
        for _, pc in ipairs(list) do
            if Ctx.SafeIsValid(pc) then
                local isLoc = false
                pcall(function() isLoc = pc:IsLocalController() == true end)
                if isLoc then
                    local p = nil
                    pcall(function() p = pc:K2_GetPawn() end)
                    if not Ctx.SafeIsValid(p) then pcall(function() p = pc.Pawn end) end
                    if Ctx.SafeIsValid(p) then return p end
                end
            end
        end
    end
    return nil
end

local function ResolvePawnFromPlayerState(ps)
    if not Ctx or not Ctx.SafeIsValid(ps) then return nil end
    local p = nil
    pcall(function() p = ps.PlayerPawnRef end)
    if Ctx.SafeIsValid(p) then return p end
    pcall(function() p = ps:GetPawn() end)
    if Ctx.SafeIsValid(p) then return p end
    pcall(function() p = ps.PawnPrivate end)
    if Ctx.SafeIsValid(p) then return p end
    local psAddr = ps:GetAddress()
    local pcs = FindAllOf("SC2PlayerController")
    if type(pcs) == "table" then
        for _, pc in ipairs(pcs) do
            if Ctx.SafeIsValid(pc) then
                local pcPs = nil
                pcall(function() pcPs = pc.PlayerState end)
                if Ctx.SafeIsValid(pcPs) and pcPs:GetAddress() == psAddr then
                    pcall(function() p = pc:K2_GetPawn() end)
                    if not Ctx.SafeIsValid(p) then pcall(function() p = pc.Pawn end) end
                    if Ctx.SafeIsValid(p) then return p end
                end
            end
        end
    end
    return nil
end

local function GetAnchorPlayerAndLoc(gi, gs, fallbackLoc)
    -- 1. Prefer the actual player who picked up the latest Magatama (Host or Guest!)
    if Ctx.SafeIsValid(gs) then
        local takerPS = nil
        pcall(function() takerPS = gs.SC2_LastMagatamaTaker end)
        local tp = ResolvePawnFromPlayerState(takerPS)
        if Ctx.SafeIsValid(tp) then
            local loc = fallbackLoc or GetActorLocSafe(tp)
            if loc then return tp, loc end
        end
    end
    -- 2. Fallback: any non-Snail live player pawn
    local list = FindAllOf("SC2PlayerController")
    if type(list) == "table" then
        for _, pc in ipairs(list) do
            if Ctx.SafeIsValid(pc) then
                local p = nil
                pcall(function() p = pc:K2_GetPawn() end)
                if not Ctx.SafeIsValid(p) then pcall(function() p = pc.Pawn end) end
                if Ctx.SafeIsValid(p) then
                    local fn = ""
                    pcall(function() fn = p:GetFullName() end)
                    if type(fn) == "string" and (not fn:find("Snail", 1, true)) then
                        local loc = fallbackLoc or GetActorLocSafe(p)
                        if loc then return p, loc end
                    end
                end
            end
        end
    end
    local hp = GetLocalPawn(gi)
    if Ctx.SafeIsValid(hp) then
        local loc = fallbackLoc or GetActorLocSafe(hp)
        if loc then return hp, loc end
    end
    return nil, fallbackLoc
end

-- Matches vanilla BP_Magatama_C difficulty gate (verified from UE 5.8.3 jmap bytecode):
-- Easy(0): Mag==3; Normal(1): Mag==3 or 5; Hard(2) / Flower(3): every Magatama
local function WillVanillaMagatamaTrigger(gi, magAmount)
    local diff = 1
    pcall(function() diff = tonumber(gi.CurrentDificulty) or 1 end)
    if diff >= 2 then return true end
    if diff == 1 then return (magAmount == 3 or magAmount == 5) end
    return (magAmount == 3)
end

-- =============================================================================
-- 3. Vanilla-Guest Multiplayer Sync Helpers & Paced Anti-Overflow RPC Queue
-- =============================================================================
local function IsUObjectLive(obj)
    if not Ctx or not Ctx.SafeIsValid(obj) then return false end
    local okB, bd = pcall(function()
        if obj.IsBeingDestroyed then return obj:IsBeingDestroyed() end
        return false
    end)
    if okB and bd == true then return false end
    return true
end

local function IsActorAlive(a)
    if not Ctx or not Ctx.SafeIsValid(a) then return false end
    local okAddr, addr = pcall(function() return a:GetAddress() end)
    if okAddr and addr and State.destroyedAddrs[addr] then return false end
    -- Read raw UProperty bitfield FIRST (UE5 ProcessEvent skips Garbage actors and returns false from IsActorBeingDestroyed!)
    local okProp, propDest = pcall(function() return a.bActorIsBeingDestroyed == true end)
    if okProp and propDest == true then return false end
    local okFn, fnDest = pcall(function()
        if a.IsActorBeingDestroyed then return a:IsActorBeingDestroyed() end
        return false
    end)
    if okFn and fnDest == true then return false end
    return true
end

local function DestroyActorSafe(a)
    if not Ctx or not Ctx.SafeIsValid(a) then return false end
    local okAddr, addr = pcall(function() return a:GetAddress() end)
    if okAddr and addr then
        State.destroyedAddrs[addr] = os.clock()
    end
    pcall(function() a:K2_DestroyActor() end)
    return true
end

local function ForEachRemoteGuestPC(fn, includeLoading)
    local gi = Ctx and Ctx.GetGameInstance() or nil
    if not Ctx or not Ctx.SafeIsValid(gi) then return end
    if not Ctx.IsMultiplayer(gi) or not Ctx.IsRoomHost() then return end
    local list = FindAllOf("SC2PlayerController")
    if type(list) ~= "table" then return end
    for _, pc in ipairs(list) do
        if IsActorAlive(pc) then
            local isLoc = false
            pcall(function() isLoc = pc:IsLocalController() == true end)
            if not isLoc then
                local ready = includeLoading == true
                if not ready then
                    if Ctx.IsGuestReadyForStageRpcs then
                        local okR, resR = pcall(Ctx.IsGuestReadyForStageRpcs, pc)
                        ready = (not okR) or (resR == true)
                    else
                        ready = true
                    end
                end
                if ready then
                    pcall(fn, pc)
                end
            end
        end
    end
end

-- 2-Lane Priority Paced per-Guest reliable RPC queue:
--   hi lane = gameplay effects, sounds, MPC scalars, cleanup (ALWAYS drained first!)
--   lo lane = decorative vine/pumpkin/crystal/Niagara streams (drained only when hi is empty)
--   optEpoch == -1 marks epoch-immune cleanup RPCs so stage/Base transitions never drop pending Guest teardown!
-- Guarantees <= 10 reliable RPC cost per 100ms per Guest, preventing UNetConnection::OutReliable 256-slot overflows!
local function EnqueueGuestRpc(pc, fn, optEpoch, optCost, optLowPriority)
    if not IsActorAlive(pc) or type(fn) ~= "function" then return false end
    local addr = pc:GetAddress()
    local q = State.guestRpcQueues[addr]
    if not q then
        q = { pc = pc, hi = {}, hiHead = 1, lo = {}, loHead = 1 }
        State.guestRpcQueues[addr] = q
    else
        q.pc = pc
    end
    local ep = (optEpoch ~= nil) and optEpoch or State.levelEpoch
    local cost = math.max(1, tonumber(optCost) or 1)
    if optLowPriority == true then
        local pendingLo = #q.lo - q.loHead + 1
        if pendingLo >= 500 then return false end
        q.lo[#q.lo + 1] = { fn = fn, epoch = ep, cost = cost }
    else
        local pendingHi = #q.hi - q.hiHead + 1
        if pendingHi >= 450 then return false end
        q.hi[#q.hi + 1] = { fn = fn, epoch = ep, cost = cost }
    end
    return true
end

local function FlushGuestRpcQueues()
    if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then return end
    if next(State.guestRpcQueues) == nil then return end
    local curEpoch = State.levelEpoch
    local MAX_COST_PER_TICK = 10
    for addr, q in pairs(State.guestRpcQueues) do
        if not IsActorAlive(q.pc) then
            State.guestRpcQueues[addr] = nil
        else
            local spent = 0
            local function drainLane(items, head)
                local total = #items
                while head <= total do
                    local item = items[head]
                    if item.epoch ~= -1 and item.epoch ~= curEpoch then
                        head = head + 1
                    else
                        if spent > 0 and (spent + item.cost) > MAX_COST_PER_TICK then
                            break
                        end
                        head = head + 1
                        spent = spent + item.cost
                        pcall(item.fn, q.pc)
                        if spent >= MAX_COST_PER_TICK then
                            break
                        end
                    end
                end
                if head > total then
                    return {}, 1
                elseif head > 64 then
                    local compact = {}
                    for i = head, total do compact[#compact + 1] = items[i] end
                    return compact, 1
                end
                return items, head
            end

            q.hi, q.hiHead = drainLane(q.hi, q.hiHead)
            if q.hiHead > #q.hi and spent < MAX_COST_PER_TICK then
                q.lo, q.loHead = drainLane(q.lo, q.loHead)
            end
            if q.hiHead > #q.hi and q.loHead > #q.lo then
                State.guestRpcQueues[addr] = nil
            end
        end
    end
end

local GuestSync = {}

function GuestSync.PurgeNonCleanupQueues()
    for addr, q in pairs(State.guestRpcQueues) do
        if not IsActorAlive(q.pc) then
            State.guestRpcQueues[addr] = nil
        else
            local keptHi = {}
            for i = q.hiHead, #q.hi do
                local item = q.hi[i]
                if item and item.epoch == -1 then
                    keptHi[#keptHi + 1] = item
                end
            end
            local keptLo = {}
            for i = q.loHead, #q.lo do
                local item = q.lo[i]
                if item and item.epoch == -1 then
                    keptLo[#keptLo + 1] = item
                end
            end
            if #keptHi > 0 or #keptLo > 0 then
                q.hi = keptHi
                q.hiHead = 1
                q.lo = keptLo
                q.loHead = 1
            else
                State.guestRpcQueues[addr] = nil
            end
        end
    end
end

function GuestSync.IsPcReady(pc)
    if not IsActorAlive(pc) then return false end
    local isLoc = false
    pcall(function() isLoc = (pc:IsLocalController() == true) end)
    if isLoc then return false end
    if Ctx and Ctx.IsGuestReadyForStageRpcs then
        local okR, resR = pcall(Ctx.IsGuestReadyForStageRpcs, pc)
        if okR and resR ~= true then return false end
    end
    return true
end

function GuestSync.FieldKey(kind, loc)
    if not loc then return nil end
    local rx = math.floor((loc.X or 0.0) / 10.0 + 0.5) * 10
    local ry = math.floor((loc.Y or 0.0) / 10.0 + 0.5) * 10
    local rz = math.floor((loc.Z or 0.0) / 10.0 + 0.5) * 10
    return string.format("%s:%d,%d,%d", tostring(kind), rx, ry, rz)
end

function GuestSync.MarkFieldSeen(pc, kind, loc)
    if not IsActorAlive(pc) then return end
    local key = GuestSync.FieldKey(kind, loc)
    if not key then return end
    local addr = pc:GetAddress()
    local seen = State.guestSeenFields[addr]
    if not seen then
        seen = {}
        State.guestSeenFields[addr] = seen
    end
    seen[key] = true
end

function GuestSync.HasSeenField(pc, kind, loc)
    if not IsActorAlive(pc) then return false end
    local key = GuestSync.FieldKey(kind, loc)
    if not key then return false end
    local seen = State.guestSeenFields[pc:GetAddress()]
    return (seen ~= nil) and (seen[key] == true)
end

function GuestSync.SetGuestBool(pc, targetObj, propName, val, optEpoch)
    if not IsActorAlive(pc) or not Ctx.SafeIsValid(targetObj) then return false end
    local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
    if not Ctx.SafeIsValid(netLib) then return false end
    local tRef = targetObj
    local vStr = val and "true" or "false"
    return EnqueueGuestRpc(pc, function(qpc)
        if not Ctx.SafeIsValid(tRef) then return end
        pcall(function()
            qpc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { tRef }, { propName, vStr })
        end)
    end, (optEpoch ~= nil) and optEpoch or State.levelEpoch, 1, false)
end

function GuestSync.PulseGlassCollision(pc, cls, clsName, loc, scaleArg, optEpoch)
    if not IsActorAlive(pc) or (not Ctx.SafeIsValid(cls)) or (not loc) then return false end
    local cRef, cnRef = cls, clsName or FName("")
    local lRef = { X = loc.X or 0.0, Y = loc.Y or 0.0, Z = loc.Z or 0.0 }
    local ep = (optEpoch ~= nil) and optEpoch or State.levelEpoch
    return EnqueueGuestRpc(pc, function(qpc)
        if scaleArg and scaleArg ~= "" then
            pcall(function() qpc:ClientRelayActorEvent(cRef, cnRef, lRef, FName("SetActorScale3D"), {}, { scaleArg }) end)
        end
        pcall(function() qpc:ClientRelayActorEvent(cRef, cnRef, lRef, FName("SetActorEnableCollision"), {}, { "false" }) end)
        pcall(function() qpc:ClientRelayActorEvent(cRef, cnRef, lRef, FName("SetActorEnableCollision"), {}, { "true" }) end)
        pcall(function() qpc:ClientRelayActorEvent(cRef, cnRef, lRef, FName("UpdateOverlaps"), {}, { "true" }) end)
    end, ep, 4, false)
end

local function BroadcastGameStateCall(gs, fnName, objArgs, textArgs, optEpoch, includeLoading)
    if not Ctx.SafeIsValid(gs) then return end
    local gsRef = gs
    local fnFName = FName(fnName)
    local oArgs = objArgs or {}
    local tArgs = textArgs or {}
    local ep = (optEpoch ~= nil) and optEpoch or State.levelEpoch
    ForEachRemoteGuestPC(function(pc)
        EnqueueGuestRpc(pc, function(qpc)
            if not Ctx.SafeIsValid(gsRef) then return end
            pcall(function() qpc:ClientSC2Call(gsRef, fnFName, oArgs, tArgs) end)
        end, ep, 1, false)
    end, includeLoading)
end

local function BroadcastActorEvent(actor, fnName, objArgs, textArgs, optEpoch, includeLoading)
    if not Ctx.SafeIsValid(actor) then return end
    local loc = GetActorLocSafe(actor)
    if not loc then return end
    local cls = nil
    local clsName = FName("")
    pcall(function()
        cls = actor:GetClass()
        if Ctx.SafeIsValid(cls) and cls.GetFName then
            clsName = cls:GetFName()
        end
    end)
    if not Ctx.SafeIsValid(cls) then return end
    local cRef, cnRef, lRef = cls, clsName, loc
    local fnFName = FName(fnName)
    local oArgs = objArgs or {}
    local tArgs = textArgs or {}
    local ep = (optEpoch ~= nil) and optEpoch or State.levelEpoch
    ForEachRemoteGuestPC(function(pc)
        EnqueueGuestRpc(pc, function(qpc)
            if not Ctx.SafeIsValid(cRef) then return end
            pcall(function() qpc:ClientRelayActorEvent(cRef, cnRef, lRef, fnFName, oArgs, tArgs) end)
        end, ep, 1, false)
    end, includeLoading)
end

local function BroadcastActorSpawn(cls, loc, scaleVec, setupFnName, objArgs, textArgs, optLowPriority)
    if not Ctx.SafeIsValid(cls) or not loc then return end
    local s = scaleVec or { X = 1.0, Y = 1.0, Z = 1.0 }
    local xf = {
        Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
        Translation = { X = loc.X or 0.0, Y = loc.Y or 0.0, Z = loc.Z or 0.0 },
        Scale3D = { X = s.X or 1.0, Y = s.Y or 1.0, Z = s.Z or 1.0 },
    }
    local clsRef = cls
    local setupFn = (setupFnName and setupFnName ~= "") and FName(setupFnName) or FName("")
    local oArgs = objArgs or {}
    local tArgs = textArgs or {}
    local ep = State.levelEpoch
    ForEachRemoteGuestPC(function(pc)
        EnqueueGuestRpc(pc, function(qpc)
            if not Ctx.SafeIsValid(clsRef) then return end
            pcall(function() qpc:ClientSC2Spawn(clsRef, xf, setupFn, oArgs, tArgs) end)
        end, ep, 1, optLowPriority == true)
    end)
end

-- =============================================================================
-- 4. Dedicated MPC Visual Radius Sync (Host + Vanilla Guests!)
--    Verified from UE 5.8.3 jmap ScriptAndPropertyObjectReferences:
--      Level 7 Glass:    /Game/Materials/Master/MaterialParameterCollection_RomanGlassField
--      Level 8 Mashroom: /Game/Materials/Master/MaterialParameterCollection_JyukaiMashroom
-- =============================================================================
local function LoadDedicatedMpc(assetPath, matchHint)
    local mpc = StaticFindObject(assetPath)
    -- NEVER call LoadAsset() inside UE4SS hooks (StaticLoadObject deadlocks UE4SS hook mutex at 0% CPU!)
    if not Ctx.SafeIsValid(mpc) and (State.hookDepth == 0) and type(LoadAsset) == "function" then
        pcall(function() mpc = LoadAsset(assetPath) end)
        if not Ctx.SafeIsValid(mpc) then mpc = StaticFindObject(assetPath) end
    end
    if not Ctx.SafeIsValid(mpc) then
        local all = FindAllOf("MaterialParameterCollection")
        if type(all) == "table" then
            local hintLow = matchHint:lower()
            for _, obj in ipairs(all) do
                if Ctx.SafeIsValid(obj) then
                    local fn = ""
                    pcall(function() fn = obj:GetFullName() end)
                    if type(fn) == "string" and fn:lower():find(hintLow, 1, true) then
                        mpc = obj
                        break
                    end
                end
            end
        end
    end
    if not Ctx.SafeIsValid(mpc) then return nil, {} end

    local params = {}
    local minDigit = nil
    pcall(function()
        local names = mpc:GetScalarParameterNames()
        if names then
            local function pushName(nm)
                local s = ""
                pcall(function() s = nm:ToString() end)
                if s == "" then return end
                local digit = tonumber(s:match("(%d+)$"))
                if digit ~= nil and (minDigit == nil or digit < minDigit) then
                    minDigit = digit
                end
                local ord = #params
                params[ord + 1] = {
                    nameStr = s,
                    fname = FName(s),
                    idx = digit,
                    orderIdx = ord, -- 0-based order
                }
            end
            if type(names) == "table" then
                for _, nm in ipairs(names) do pushName(nm) end
            else
                names:ForEach(function(_, elem) pushName(elem:get()) end)
            end
        end
    end)
    -- Fallback: UE4SS may return an empty array from GetScalarParameterNames; read ScalarParameters property directly
    if #params == 0 then
        local function pushElem(e)
            if not e then return end
            local s = ""
            pcall(function() s = e.ParameterName:ToString() end)
            if s == "" then return end
            local digit = tonumber(s:match("(%d+)$"))
            if digit ~= nil and (minDigit == nil or digit < minDigit) then
                minDigit = digit
            end
            local ord = #params
            params[ord + 1] = { nameStr = s, fname = FName(s), idx = digit, orderIdx = ord }
        end
        pcall(function()
            local arr = mpc.ScalarParameters
            if arr then
                arr:ForEach(function(_, elem)
                    local e = nil
                    pcall(function() e = elem:get() end)
                    pushElem(e or elem)
                end)
                if #params == 0 then
                    local n = CountTArraySafe(arr)
                    for i = 1, n do
                        local okE, e = pcall(function() return arr[i] end)
                        if okE and e then pushElem(e) end
                    end
                end
            end
        end)
    end
    params._minDigit = minDigit
    return mpc, params
end

local function EnsureKindMpc(kind)
    if kind == "glass" then
        local found = StaticFindObject(MPC_GLASS_PATH)
        if Ctx.SafeIsValid(found) and #State.mpcGlassParams > 0 then
            State.mpcGlassObj = found
            return found, State.mpcGlassParams
        end
        local mpc, params = LoadDedicatedMpc(MPC_GLASS_PATH, "RomanGlass")
        if Ctx.SafeIsValid(mpc) then
            State.mpcGlassObj = mpc
            State.mpcGlassParams = params
            State.mpcGlassTries = State.mpcGlassTries + 1
            if (not State.mpcGlassLogged) and (#params > 0 or State.mpcGlassTries >= 3) then
                State.mpcGlassLogged = true
                LogAlwaysSafe("StageGimmick MPC[glass] bound: %d scalar params (first=%s)",
                    #params, params[1] and params[1].nameStr or "none")
            end
        end
        return mpc, State.mpcGlassParams
    else
        local found = StaticFindObject(MPC_MASHROOM_PATH)
        if Ctx.SafeIsValid(found) and #State.mpcMashroomParams > 0 then
            State.mpcMashroomObj = found
            return found, State.mpcMashroomParams
        end
        local mpc, params = LoadDedicatedMpc(MPC_MASHROOM_PATH, "JyukaiMashroom")
        if Ctx.SafeIsValid(mpc) then
            State.mpcMashroomObj = mpc
            State.mpcMashroomParams = params
            State.mpcMashroomTries = State.mpcMashroomTries + 1
            if (not State.mpcMashroomLogged) and (#params > 0 or State.mpcMashroomTries >= 3) then
                State.mpcMashroomLogged = true
                LogAlwaysSafe("StageGimmick MPC[mashroom] bound: %d scalar params (first=%s)",
                    #params, params[1] and params[1].nameStr or "none")
            end
        end
        return mpc, State.mpcMashroomParams
    end
end

-- Sends KismetMaterialLibrary:SetScalarParameterValue to vanilla guests via ClientSC2Call (verified at 0x4cd54c6 -> 0x4ce9fe0)
local function BroadcastMpcScalarToGuests(kml, mpc, kind, paramNameStr, val, forceNow, optEpoch, includeLoading)
    if not Ctx.SafeIsValid(kml) or not Ctx.SafeIsValid(mpc) then return end
    local gs = Ctx.GetGameState()
    if not Ctx.SafeIsValid(gs) then return end
    local now = os.clock()
    local key = kind .. ":" .. paramNameStr
    local prev = State.mpcLastGuestSend[key]
    if (not forceNow) and prev and ((now - prev.at) < 0.16) and (math.abs(prev.val - val) < 12.0) then
        return
    end
    State.mpcLastGuestSend[key] = { at = now, val = val }
    local valStr = string.format("%.2f", val)
    local kmlRef, mpcRef = kml, mpc
    local ep = (optEpoch ~= nil) and optEpoch or State.levelEpoch
    ForEachRemoteGuestPC(function(pc)
        EnqueueGuestRpc(pc, function(qpc)
            local gsNow = Ctx.GetGameState()
            if Ctx.SafeIsValid(gsNow) and Ctx.SafeIsValid(kmlRef) and Ctx.SafeIsValid(mpcRef) then
                pcall(function()
                    qpc:ClientSC2Call(kmlRef, FName("SetScalarParameterValue"), { gsNow, mpcRef }, { paramNameStr, valStr })
                end)
            end
        end, ep, 1, false)
    end, includeLoading)
end

local function FixVineActorBounds(actor)
    if not IsActorAlive(actor) then return end
    pcall(function()
        local smc = actor.HiganbanaVine
        if Ctx.SafeIsValid(smc) then
            smc.bNeverDistanceCull = true
            smc.bAllowCullDistanceVolume = false
            smc.bUseAsOccluder = false
            smc:SetCullDistance(0.0)
            smc:SetBoundsScale(8.0)
        end
    end)
end

local function SyncFieldMpcAndLight(actor, kind, rangeScale, isFinal)
    local isWide = IsKindMapWide(kind)
    if not Ctx.SafeIsValid(actor) or ((not isWide) and math.abs(rangeScale - 1.0) <= 0.01) then return end

    -- 1) Scale PointLight attenuation gently (keep normal brightness even in Map-Wide mode!)
    pcall(function()
        local pl = actor.PointLight
        if Ctx.SafeIsValid(pl) then
            local curAtt = tonumber(pl.AttenuationRadius) or 0
            if curAtt > 1.0 then
                local aAddr = actor:GetAddress()
                local baseAtt = State.lightBaseAtten[aAddr]
                if not baseAtt or curAtt < baseAtt * 0.9 or math.abs(curAtt - baseAtt) < 5.0 then
                    State.lightBaseAtten[aAddr] = curAtt
                    baseAtt = curAtt
                end
                local lightMult = isWide and 1.5 or rangeScale
                local targetAtt = math.max(50.0, math.min(6000.0, baseAtt * lightMult))
                if math.abs(curAtt - targetAtt) > 5.0 then
                    pl:SetAttenuationRadius(targetAtt)
                end
            end
        end
    end)

    -- 2) Self-calibrating dedicated MPC scalar sync on Host + vanilla guest ClientSC2Call broadcast!
    local mpc, list = EnsureKindMpc(kind)
    if not Ctx.SafeIsValid(mpc) or #list == 0 then return end
    local kml = StaticFindObject("/Script/Engine.Default__KismetMaterialLibrary")
    if not Ctx.SafeIsValid(kml) then return end

    local unscaledR, scaledR = 0, 0
    pcall(function()
        local sp = actor.SphereCollision
        if Ctx.SafeIsValid(sp) then
            unscaledR = tonumber(sp:GetUnscaledSphereRadius()) or 0
            scaledR   = tonumber(sp:GetScaledSphereRadius()) or 0
        end
    end)
    if (not isWide) and unscaledR <= 1.0 then return end

    local fealdIdx = nil
    pcall(function() fealdIdx = tonumber(actor["Feald Index"]) end)
    local minDigit = list._minDigit

    for _, rec in ipairs(list) do
        local matchIdx = (fealdIdx == nil)
        if not matchIdx then
            if minDigit == 0 and rec.idx ~= nil then
                matchIdx = (rec.idx == fealdIdx)
            elseif minDigit == 1 and rec.idx ~= nil then
                matchIdx = (rec.idx == fealdIdx + 1)
            else
                matchIdx = (rec.orderIdx == fealdIdx)
            end
        end
        if matchIdx then
            pcall(function()
                local curVal = tonumber(kml:GetScalarParameterValue(actor, mpc, rec.fname)) or 0
                local finalVal = curVal
                if isWide then
                    if curVal > 1.0 or isFinal then
                        finalVal = MAP_WIDE_RADIUS
                        kml:SetScalarParameterValue(actor, mpc, rec.fname, finalVal)
                    else
                        return
                    end
                elseif curVal > 1.0 then
                    local distToUnscaled = math.abs(curVal - unscaledR)
                    local distToScaled   = math.abs(curVal - scaledR)
                    -- Only scale when BP wrote unscaled radius (never double-multiply!)
                    if distToUnscaled <= distToScaled and distToUnscaled <= math.max(30.0, unscaledR * 0.35) then
                        finalVal = curVal * rangeScale
                        kml:SetScalarParameterValue(actor, mpc, rec.fname, finalVal)
                    elseif not (distToScaled <= math.max(30.0, scaledR * 0.35)) then
                        return
                    end
                else
                    return
                end
                BroadcastMpcScalarToGuests(kml, mpc, kind, rec.nameStr, finalVal, isFinal == true)
                if isFinal then
                    -- Confirming pulses after guest's local timeline finishes (accounts for 50~400ms network latency)
                    local myEpoch = State.levelEpoch
                    local pName = rec.nameStr
                    DelayOnGameThread(280, function()
                        if State.levelEpoch == myEpoch then
                            BroadcastMpcScalarToGuests(kml, mpc, kind, pName, finalVal, true)
                        end
                    end)
                    DelayOnGameThread(650, function()
                        if State.levelEpoch == myEpoch then
                            BroadcastMpcScalarToGuests(kml, mpc, kind, pName, finalVal, true)
                        end
                    end)
                end
            end)
        end
    end
end

-- =============================================================================
-- 5. Per-Actor Range & ON/OFF Enforcement
-- =============================================================================
local function IsActorKindDisabled(kind, curLvl)
    local s = M.GetSettings()
    if kind == "bell"         then return tonumber(s.enBell) == 0 end
    if kind == "mag_rain"     then return tonumber(s.enRain) == 0 end
    if kind == "rain"         then return false end -- Map-placed BP_RainCurseArea_C is controlled by Tab 3 RainAreaAmount; never disable falling rain!
    if kind == "ghost"        then return tonumber(s.enGhost) == 0 end
    if kind == "pit"          then return tonumber(s.enGardian) == 0 end
    if kind == "glass"        then return tonumber(s.enGlass) == 0 end
    if kind == "mashroom"     then return tonumber(s.enMashroom) == 0 end
    if kind == "expload_mash" then return tonumber(s.enExploadMash) == 0 end
    if kind == "vine"         then return tonumber(s.enVine) == 0 end
    return not M.IsStageGimmickEnabled(curLvl)
end

local function TrackLiveZoneActor(kind, actor)
    local bucket = State.trackedZones and State.trackedZones[kind]
    if not bucket or not IsActorAlive(actor) then return end
    local addr = actor:GetAddress()
    if not State.cdoAddrs[addr] then
        if not State.nonCdoAddrs[addr] then
            local fn = ""
            pcall(function() fn = actor:GetFullName() end)
            if type(fn) == "string" and fn:find("Default__", 1, true) then
                State.cdoAddrs[addr] = true
            else
                State.nonCdoAddrs[addr] = true
            end
        end
        if State.nonCdoAddrs[addr] then
            bucket[addr] = actor
        end
    end
end

local function GetTrackedLiveZones(kind)
    local bucket = State.trackedZones and State.trackedZones[kind]
    local live = {}
    if not bucket then return live end
    for addr, a in pairs(bucket) do
        if IsActorAlive(a) then
            live[#live + 1] = a
        else
            bucket[addr] = nil
        end
    end
    return live
end

local function GetCachedPlayerControllers(maxAgeSec)
    local now = os.clock()
    local c = State.pcCache
    if c.epoch == State.levelEpoch and (now - (c.at or 0)) < (maxAgeSec or 2.5) and #c.list > 0 then
        local alive = {}
        for _, pc in ipairs(c.list) do
            if IsActorAlive(pc) then alive[#alive + 1] = pc end
        end
        if #alive > 0 then return alive end
    end
    local pcs = FindAllOf("SC2PlayerController")
    local out = {}
    if type(pcs) == "table" then
        for _, pc in ipairs(pcs) do
            if IsActorAlive(pc) then out[#out + 1] = pc end
        end
    end
    c.list = out
    c.at = now
    c.epoch = State.levelEpoch
    return out
end

local ClearWeather = {}

function ClearWeather.IsActive(gs)
    if not Ctx.SafeIsValid(gs) then gs = Ctx.GetGameState() end
    if not Ctx.SafeIsValid(gs) then return false end
    local stopped = false
    pcall(function()
        if gs.StopingRain == true then
            stopped = true
        elseif (tonumber(gs.ClearWeaterTimer) or 0.0) > 0.05 then
            stopped = true
        elseif (tonumber(gs.StopRainTimer) or 0.0) > 0.05 then
            stopped = true
        end
    end)
    return stopped
end

local function ApplyRangeOrOffToActor(actor, kind, curLvl)
    if not Ctx.SafeIsValid(actor) then return end
    local fnStr = ""
    pcall(function() fnStr = actor:GetFullName() end)
    if type(fnStr) == "string" and fnStr:find("Default__", 1, true) then return end
    local gi = Ctx.GetGameInstance()
    if not M.CanRun(gi) then return end
    curLvl = curLvl or (tonumber(gi.CurrentLevel) or 0)

    local addr = actor:GetAddress()
    local isOff = IsActorKindDisabled(kind, curLvl)
    if not isOff then TrackLiveZoneActor(kind, actor) end
    local r = M.GetRangeScale()
    local isWide = IsKindMapWide(kind)
    local prev = State.processedActors[addr]
    if prev and prev.epoch == State.levelEpoch and prev.off == isOff and prev.wide == isWide and math.abs((prev.scale or 1.0) - r) < 0.01 then
        return
    end
    State.processedActors[addr] = { epoch = State.levelEpoch, scale = r, off = isOff, wide = isWide }

    if isOff then
        if kind == "glass" or kind == "mashroom" then
            local savedCls, savedLoc = nil, GetActorLocSafe(actor)
            pcall(function() savedCls = actor:GetClass() end)
            pcall(function() actor:Despawn() end)
            BroadcastActorEvent(actor, "Despawn", {}, {})
            if Ctx.SafeIsValid(savedCls) and savedLoc then
                local epOff = State.levelEpoch
                DelayOnGameThread(250, function()
                    if State.levelEpoch ~= epOff then return end
                    ForEachRemoteGuestPC(function(pc)
                        EnqueueGuestRpc(pc, function(qpc)
                            if Ctx.SafeIsValid(savedCls) then
                                pcall(function() qpc:ClientRelayActorEvent(savedCls, FName(""), savedLoc, FName("Despawn"), {}, {}) end)
                            end
                        end, epOff, 1, false)
                    end)
                end)
            end
        elseif kind == "ghost" or kind == "bell" or kind == "expload_mash" then
            pcall(function()
                if kind == "bell" and Ctx.SafeIsValid(actor.Audio) then actor.Audio:Stop() end
            end)
            local savedCls, savedLoc = nil, GetActorLocSafe(actor)
            pcall(function() savedCls = actor:GetClass() end)
            if kind == "expload_mash" and curLvl == 11 and Ctx.SafeIsValid(savedCls) and savedLoc then
                State.removedVanillaExpload[#State.removedVanillaExpload + 1] = { cls = savedCls, loc = savedLoc }
            end
            BroadcastActorEvent(actor, "K2_DestroyActor", {}, {})
            DestroyActorSafe(actor)
            if Ctx.SafeIsValid(savedCls) and savedLoc then
                local epOff = State.levelEpoch
                DelayOnGameThread(250, function()
                    if State.levelEpoch ~= epOff then return end
                    ForEachRemoteGuestPC(function(pc)
                        EnqueueGuestRpc(pc, function(qpc)
                            if Ctx.SafeIsValid(savedCls) then
                                pcall(function() qpc:ClientRelayActorEvent(savedCls, FName(""), savedLoc, FName("K2_DestroyActor"), {}, {}) end)
                            end
                        end, epOff, 1, false)
                    end)
                end)
            end
        elseif kind == "pit" then
            pcall(function()
                if Ctx.SafeIsValid(actor.PlayerNeerCollision) then actor.PlayerNeerCollision:SetCollisionEnabled(0) end
                if Ctx.SafeIsValid(actor.EffectCollision) then actor.EffectCollision:SetCollisionEnabled(0) end
            end)
        elseif kind == "rain" then
            pcall(function()
                if actor.RainStop then actor:RainStop() end
                if Ctx.SafeIsValid(actor.AreaCollision) then actor.AreaCollision:SetCollisionEnabled(0) end
                if Ctx.SafeIsValid(actor.RainEffectCollision) then actor.RainEffectCollision:SetCollisionEnabled(0) end
            end)
            BroadcastActorEvent(actor, "RainStop", {}, {})
            BroadcastActorEvent(actor, "SetActorEnableCollision", {}, { "false" })
        elseif kind == "mag_rain" then
            pcall(function()
                if actor.MagatamaRainStop then actor:MagatamaRainStop() end
                if Ctx.SafeIsValid(actor.RinuRainCollision) then actor.RinuRainCollision:SetCollisionEnabled(0) end
            end)
            BroadcastActorEvent(actor, "MagatamaRainStop", {}, {})
        elseif kind == "vine" then
            pcall(function()
                if actor.StopVine then actor:StopVine() end
                actor:SetActorHiddenInGame(true)
                actor:SetActorEnableCollision(false)
            end)
            BroadcastActorEvent(actor, "StopVine", {}, {})
            BroadcastActorEvent(actor, "SetActorHiddenInGame", {}, { "true" })
            BroadcastActorEvent(actor, "SetActorEnableCollision", {}, { "false" })
        end
        return
    end

    if kind == "vine" then
        -- BP_Higurashi_Vine_C is a corridor visual mesh using WPO growth; keep 1.0x scale and widen bounds so camera angles never cull it!
        FixVineActorBounds(actor)
        return
    end

    if kind ~= "rain" and (not isWide) and math.abs(r - 1.0) <= 0.01 then return end

    if kind == "glass" then
        -- CRITICAL: BP_Level7_GlassFeald's Radius Timeline overwrites SphereCollision's unscaled SphereRadius every frame!
        -- Therefore ALWAYS use SphereCollision:SetRelativeScale3D (40.0x for Map-Wide = 600..1200m, or r), which SURVIVES
        -- Radius__UpdateFunc while keeping root actor at 1.0x! On Guests, BP_Level7_GlassFeald has NO visual mesh/Niagara,
        -- so SetActorScale3D scales ONLY the damage sphere cleanly (re-sent after the 3s Radius timeline completes).
        local colScale = isWide and MAP_WIDE_SCALE or r
        pcall(function()
            if Ctx.SafeIsValid(actor.SphereCollision) then
                actor.SphereCollision:SetRelativeScale3D({ X = colScale, Y = colScale, Z = colScale })
                local curR = tonumber(actor.SphereCollision:GetUnscaledSphereRadius()) or 0.0
                if curR > 1.0 then
                    actor.SphereCollision:SetSphereRadius(curR, true)
                end
            end
            if actor.UpdateOverlaps then actor:UpdateOverlaps(true) end
        end)
        local scaleArg = string.format("(X=%.3f,Y=%.3f,Z=%.3f)", colScale, colScale, colScale)
        local gCls, gClsName, gLoc = nil, FName(""), GetActorLocSafe(actor)
        pcall(function()
            gCls = actor:GetClass()
            if Ctx.SafeIsValid(gCls) and gCls.GetFName then gClsName = gCls:GetFName() end
        end)
        BroadcastActorEvent(actor, "SetActorScale3D", {}, { scaleArg })
        local myEp = State.levelEpoch
        DelayOnGameThread(280, function()
            if State.levelEpoch == myEp and Ctx.SafeIsValid(actor) then
                if Ctx.SafeIsValid(gCls) and gLoc then
                    ForEachRemoteGuestPC(function(pc)
                        GuestSync.PulseGlassCollision(pc, gCls, gClsName, gLoc, scaleArg, myEp)
                    end)
                else
                    BroadcastActorEvent(actor, "SetActorScale3D", {}, { scaleArg })
                    BroadcastActorEvent(actor, "UpdateOverlaps", {}, { "true" })
                end
            end
        end)
        DelayOnGameThread(3400, function()
            if State.levelEpoch == myEp and Ctx.SafeIsValid(actor) then
                pcall(function()
                    if Ctx.SafeIsValid(actor.SphereCollision) then
                        actor.SphereCollision:SetRelativeScale3D({ X = colScale, Y = colScale, Z = colScale })
                        local curR = tonumber(actor.SphereCollision:GetUnscaledSphereRadius()) or 1500.0
                        actor.SphereCollision:SetSphereRadius(math.max(curR, 1500.0), true)
                    end
                    if actor.UpdateOverlaps then actor:UpdateOverlaps(true) end
                end)
                if Ctx.SafeIsValid(gCls) and gLoc then
                    ForEachRemoteGuestPC(function(pc)
                        GuestSync.PulseGlassCollision(pc, gCls, gClsName, gLoc, scaleArg, myEp)
                    end)
                else
                    BroadcastActorEvent(actor, "SetActorScale3D", {}, { scaleArg })
                    BroadcastActorEvent(actor, "UpdateOverlaps", {}, { "true" })
                end
            end
        end)
        SyncFieldMpcAndLight(actor, kind, r, isWide)
    elseif kind == "bell" then
        -- School_MagatamaBell has NO visual mesh (AreaCollision + Audio only).
        -- Scale AreaCollision via RelativeScale3D + SetSphereRadius both immediately AND post-ReceiveBeginPlay (+60ms)
        -- so BeginOverlap / IsOverlapPlayer always triggers map-wide and Audio is audible across the entire map!
        local colScale = isWide and MAP_WIDE_SCALE or r
        local function applyBellCollision()
            if not Ctx.SafeIsValid(actor) then return end
            pcall(function()
                if Ctx.SafeIsValid(actor.AreaCollision) then
                    actor.AreaCollision:SetRelativeScale3D({ X = colScale, Y = colScale, Z = colScale })
                    if isWide then
                        actor.AreaCollision:SetSphereRadius(MAP_WIDE_RADIUS, true)
                    else
                        local curR = tonumber(actor.AreaCollision:GetUnscaledSphereRadius()) or 0.0
                        if curR > 1.0 then actor.AreaCollision:SetSphereRadius(curR, true) end
                    end
                end
                if isWide then
                    if Ctx.SafeIsValid(actor.Audio) then
                        pcall(function() actor.Audio.bAllowSpatialization = false end)
                    end
                    local lp = GetLocalPawn(gi)
                    if IsActorAlive(lp) then
                        local fn = ""
                        pcall(function() fn = lp:GetFullName() end)
                        if type(fn) == "string" and (not fn:find("Snail", 1, true)) then
                            pcall(function() actor.IsOverlapPlayer = true end)
                        end
                    end
                end
                if actor.UpdateOverlaps then actor:UpdateOverlaps(true) end
            end)
        end
        applyBellCollision()
        local scaleArg = string.format("(X=%.3f,Y=%.3f,Z=%.3f)", colScale, colScale, colScale)
        BroadcastActorEvent(actor, "SetActorScale3D", {}, { scaleArg })
        local myEp = State.levelEpoch
        DelayOnGameThread(70, function()
            if State.levelEpoch == myEp and Ctx.SafeIsValid(actor) then
                applyBellCollision()
                BroadcastActorEvent(actor, "SetActorScale3D", {}, { scaleArg })
                BroadcastActorEvent(actor, "UpdateOverlaps", {}, { "true" })
            end
        end)
        DelayOnGameThread(320, function()
            if State.levelEpoch == myEp and Ctx.SafeIsValid(actor) then
                BroadcastActorEvent(actor, "SetActorScale3D", {}, { scaleArg })
                BroadcastActorEvent(actor, "UpdateOverlaps", {}, { "true" })
            end
        end)
    elseif kind == "mashroom" then
        -- NEVER scale root actor of BP_Level8_MashroomArea_C (keeps NS_Level8_MashroomArea particles at normal 1.0x!).
        -- CRITICAL: BP_Level8_MashroomArea's Radius Timeline overwrites SphereCollision's unscaled SphereRadius every frame!
        -- Use SphereCollision:SetRelativeScale3D (40.0x for Map-Wide, or r) so it SURVIVES Radius__UpdateFunc!
        local colScale = isWide and MAP_WIDE_SCALE or r
        pcall(function()
            if Ctx.SafeIsValid(actor.SphereCollision) then
                actor.SphereCollision:SetRelativeScale3D({ X = colScale, Y = colScale, Z = colScale })
                local curR = tonumber(actor.SphereCollision:GetUnscaledSphereRadius()) or 0.0
                if curR > 1.0 then
                    actor.SphereCollision:SetSphereRadius(curR, true)
                end
            end
            if actor.UpdateOverlaps then actor:UpdateOverlaps(true) end
        end)
        local myEp = State.levelEpoch
        DelayOnGameThread(3400, function()
            if State.levelEpoch == myEp and Ctx.SafeIsValid(actor) then
                pcall(function()
                    if Ctx.SafeIsValid(actor.SphereCollision) then
                        actor.SphereCollision:SetRelativeScale3D({ X = colScale, Y = colScale, Z = colScale })
                        local curR = tonumber(actor.SphereCollision:GetUnscaledSphereRadius()) or 1500.0
                        actor.SphereCollision:SetSphereRadius(math.max(curR, 1500.0), true)
                    end
                    if actor.UpdateOverlaps then actor:UpdateOverlaps(true) end
                end)
            end
        end)
        SyncFieldMpcAndLight(actor, kind, r, isWide)
    elseif kind == "ghost" then
        -- NEVER scale root actor of BP_Level4_Ghost_C (keeps Ghost mesh & NS_GhostScream at normal 1.0x!).
        -- Scale ONLY its Sphere trigger collision both immediately AND post-ReceiveBeginPlay (+80ms after teleport)!
        local colScale = isWide and MAP_WIDE_SCALE or r
        local function applyGhostCollision()
            if not Ctx.SafeIsValid(actor) then return end
            pcall(function()
                if Ctx.SafeIsValid(actor.Sphere) then
                    actor.Sphere:SetRelativeScale3D({ X = colScale, Y = colScale, Z = colScale })
                    if isWide then
                        actor.Sphere:SetSphereRadius(MAP_WIDE_RADIUS, true)
                    else
                        local curR = tonumber(actor.Sphere:GetUnscaledSphereRadius()) or 0.0
                        if curR > 1.0 then actor.Sphere:SetSphereRadius(curR, true) end
                    end
                end
                if actor.UpdateOverlaps then actor:UpdateOverlaps(true) end
            end)
        end
        applyGhostCollision()
        local myEp = State.levelEpoch
        DelayOnGameThread(80, function()
            if State.levelEpoch == myEp and Ctx.SafeIsValid(actor) then
                applyGhostCollision()
            end
        end)
    elseif kind == "expload_mash" then
        -- NEVER scale root actor / pumpkin meshes (always keep normal 1.0x visual size!); expand ONLY DamageAreaCollision!
        pcall(function()
            local dmgCol = actor.DamageAreaCollision
            if Ctx.SafeIsValid(dmgCol) and dmgCol.GetUnscaledSphereRadius then
                local baseR = State.exploadMashBaseRadius[addr]
                if not baseR or baseR <= 1.0 then
                    baseR = tonumber(dmgCol:GetUnscaledSphereRadius()) or 300.0
                    State.exploadMashBaseRadius[addr] = baseR
                end
                dmgCol:SetSphereRadius(baseR * r, true)
            end
        end)
    elseif kind == "rain" then
        -- NEVER scale root actor of BP_RainCurseArea_C with Z=1.0:
        --   1) Shifts AreaCollision/RainEffectCollision (+TileSize/2) off-center
        --   2) USphereComponent::GetShapeScale() takes min(X,Y,Z)=1.0 so RainEffectCollision never scales -> no falling rain!
        -- Keep root actor at 1.0x, cache post-Setup base extents in State.rainBaseSpec (prevents compound scaling),
        -- guarantee sufficient Z headroom (>=130cm so standing players never miss the 100cm vanilla box), and sync scaled extents to Guests.
        if tonumber(M.GetSettings().enRain) >= 1 then
            local bx, by, bz, origRad = 200.0, 200.0, 50.0, 1000.0
            local appliedExt, appliedRad = nil, nil
            pcall(function()
                local spec = State.rainBaseSpec[addr]
                if not spec then
                    if Ctx.SafeIsValid(actor.AreaCollision) and actor.AreaCollision.GetUnscaledBoxExtent then
                        local ext = actor.AreaCollision:GetUnscaledBoxExtent()
                        if ext and (tonumber(ext.X) or 0) > 10.0 then
                            bx = tonumber(ext.X) or 200.0
                            by = tonumber(ext.Y) or 200.0
                            bz = tonumber(ext.Z) or 50.0
                        end
                    end
                    if Ctx.SafeIsValid(actor.RainEffectCollision) and actor.RainEffectCollision.GetUnscaledSphereRadius then
                        local rr = tonumber(actor.RainEffectCollision:GetUnscaledSphereRadius()) or 0.0
                        origRad = (rr > 10.0) and rr or (bx * 5.0)
                    else
                        origRad = bx * 5.0
                    end
                    spec = { bx = bx, by = by, bz = bz, rad = origRad }
                    State.rainBaseSpec[addr] = spec
                else
                    bx, by, bz, origRad = spec.bx, spec.by, spec.bz, spec.rad
                end
                local newBx, newBy, newBz = bx * r, by * r, math.max(bz, 130.0)
                if Ctx.SafeIsValid(actor.AreaCollision) then
                    actor.AreaCollision:SetBoxExtent({ X = newBx, Y = newBy, Z = newBz }, true)
                    if actor.AreaCollision.UpdateOverlaps then actor.AreaCollision:UpdateOverlaps(true) end
                    appliedExt = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", newBx, newBy, newBz)
                end
                if math.abs(r - 1.0) > 0.01 and Ctx.SafeIsValid(actor.RainEffectCollision) then
                    local newRad = math.max(origRad * r, newBx * 2.0)
                    actor.RainEffectCollision:SetSphereRadius(newRad, true)
                    if actor.RainEffectCollision.UpdateOverlaps then actor.RainEffectCollision:UpdateOverlaps(true) end
                    appliedRad = string.format("%.1f", newRad)
                end
                if actor.UpdateOverlaps then actor:UpdateOverlaps(true) end
            end)
            if ClearWeather.IsActive(Ctx.GetGameState()) then
                pcall(function()
                    if actor.RainStop then actor:RainStop() end
                    if Ctx.SafeIsValid(actor.AreaCollision) then actor.AreaCollision:SetCollisionEnabled(0) end
                    if Ctx.SafeIsValid(actor.RainEffectCollision) then actor.RainEffectCollision:SetCollisionEnabled(0) end
                end)
                BroadcastActorEvent(actor, "RainStop", {}, {})
            end
            if math.abs(r - 1.0) > 0.01 and (appliedExt or appliedRad) then
                local acRef, rcRef = nil, nil
                pcall(function() acRef = actor.AreaCollision end)
                pcall(function() rcRef = actor.RainEffectCollision end)
                local myEp = State.levelEpoch
                ForEachRemoteGuestPC(function(pc)
                    EnqueueGuestRpc(pc, function(qpc)
                        if appliedExt and Ctx.SafeIsValid(acRef) then
                            pcall(function() qpc:ClientSC2Call(acRef, FName("SetBoxExtent"), {}, { appliedExt, "true" }) end)
                        end
                        if appliedRad and Ctx.SafeIsValid(rcRef) then
                            pcall(function() qpc:ClientSC2Call(rcRef, FName("SetSphereRadius"), {}, { appliedRad, "true" }) end)
                        end
                    end, myEp, 2)
                end)
            end
        end
    elseif kind == "pit" then
        -- NEVER scale the wall mesh of BP_Level5_GardianPit; only scale trigger collisions!
        pcall(function()
            if Ctx.SafeIsValid(actor.PlayerNeerCollision) then
                actor.PlayerNeerCollision:SetRelativeScale3D({ X = r, Y = r, Z = r })
            end
            if Ctx.SafeIsValid(actor.EffectCollision) then
                actor.EffectCollision:SetRelativeScale3D({ X = r, Y = r, Z = r })
            end
        end)
    elseif kind == "mag_rain" then
        -- NEVER scale the Magatama table mesh; only scale RinuRainCollision!
        pcall(function()
            if Ctx.SafeIsValid(actor.RinuRainCollision) then
                actor.RinuRainCollision:SetRelativeScale3D({ X = r, Y = r, Z = r })
            end
        end)
    end
end

-- =============================================================================
-- 6. Field/Actor Spawners & Enemy Tracking (Solo + Vanilla-Guest Multiplayer!)
-- =============================================================================
local function GetMapLifetimeOwner(gs)
    local own = nil
    pcall(function()
        local mgm = Ctx.SafeIsValid(gs) and gs.MapGenerateManagerRef or FindFirstOf("BP_MapGenerateManager_C")
        if Ctx.SafeIsValid(mgm) then
            local ps = mgm["Player Start Actor"]
            if Ctx.SafeIsValid(ps) then own = ps end
        end
    end)
    return own
end

local function TrackSpawnedActor(actor, isNonReplicated, loc)
    if not Ctx.SafeIsValid(actor) then return end
    local cls = nil
    pcall(function() cls = actor:GetClass() end)
    State.spawnedActors[#State.spawnedActors + 1] = {
        actor = actor,
        nonRep = (isNonReplicated == true),
        cls = cls,
        loc = loc or GetActorLocSafe(actor),
    }
end

local function SpawnActorClassAt(worldCtx, classPath, loc, scaleVal, skipGuestBroadcast, setupFnName, objArgs, textArgs, skipTrack)
    local cls = StaticFindObject(classPath)
    -- NEVER call LoadAsset() inside UE4SS hooks (StaticLoadObject deadlocks UE4SS hook mutex at 0% CPU!)
    if not Ctx.SafeIsValid(cls) and (State.hookDepth == 0) and type(LoadAsset) == "function" then
        pcall(function() cls = LoadAsset(classPath) end)
        if not Ctx.SafeIsValid(cls) then cls = StaticFindObject(classPath) end
    end
    if not Ctx.SafeIsValid(cls) then
        LogAlwaysSafe("StageGimmick WARN: Failed to load class %s", tostring(classPath))
        return nil
    end
    local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    if not Ctx.SafeIsValid(gsStatics) then return nil end
    local r = scaleVal or 1.0
    local yawRad = (tonumber(loc.yaw) or 0.0) * 0.017453292519943295
    local xf = {
        Rotation = { X = 0.0, Y = 0.0, Z = math.sin(yawRad * 0.5), W = math.cos(yawRad * 0.5) },
        Translation = { X = loc.X or 0.0, Y = loc.Y or 0.0, Z = loc.Z or 0.0 },
        Scale3D = { X = r, Y = r, Z = r },
    }
    local mapOwner = GetMapLifetimeOwner(Ctx.GetGameState())
    local spawned = nil
    local ok, err = pcall(function()
        local deferred = gsStatics:BeginDeferredActorSpawnFromClass(worldCtx, cls, xf, 1, mapOwner, 0)
        if Ctx.SafeIsValid(deferred) then
            spawned = gsStatics:FinishSpawningActor(deferred, xf, 0)
        end
    end)
    if not ok then
        LogAlwaysSafe("StageGimmick WARN: SpawnActorClassAt(%s) failed: %s", tostring(classPath), tostring(err))
        return nil
    end
    if Ctx.SafeIsValid(spawned) then
        local okSa, sAddr = pcall(function() return spawned:GetAddress() end)
        if okSa and sAddr then State.destroyedAddrs[sAddr] = nil end
        if not skipGuestBroadcast then
            BroadcastActorSpawn(cls, loc, { X = r, Y = r, Z = r }, setupFnName, objArgs, textArgs)
        end
        if not skipTrack then
            TrackSpawnedActor(spawned, not skipGuestBroadcast, loc)
        end
        return spawned
    end
    LogAlwaysSafe("StageGimmick WARN: SpawnActorClassAt(%s) returned nil", tostring(classPath))
    return nil
end

local function OffsetLoc(base, idx)
    if not base or idx <= 1 then return base end
    local angle = (idx - 1) * 2.0943951
    local dist = 220.0
    return {
        X = (base.X or 0) + math.cos(angle) * dist,
        Y = (base.Y or 0) + math.sin(angle) * dist,
        Z = base.Z or 0,
    }
end

local function CountLiveActors(className)
    local arr = FindAllOf(className)
    local live = {}
    if type(arr) == "table" then
        for _, a in ipairs(arr) do
            if IsActorAlive(a) then
                local addr = a:GetAddress()
                if not State.cdoAddrs[addr] then
                    if not State.nonCdoAddrs[addr] then
                        local fn = ""
                        pcall(function() fn = a:GetFullName() end)
                        if type(fn) == "string" and fn:find("Default__", 1, true) then
                            State.cdoAddrs[addr] = true
                        else
                            State.nonCdoAddrs[addr] = true
                        end
                    end
                    if State.nonCdoAddrs[addr] then
                        live[#live + 1] = a
                    end
                end
            end
        end
    end
    return live
end

local function CacheExploadPod(em, optLoc, rangeR)
    if not IsActorAlive(em) then return end
    local addr = em:GetAddress()
    if State.exploadTriggered[addr] or State.exploadPodCache[addr] then return end
    local el = optLoc or GetActorLocSafe(em)
    if not el then return end
    local trigR = 115.0
    pcall(function()
        local tc = em.TriggerCollision
        if IsUObjectLive(tc) then
            if tc.GetScaledBoxExtent then
                local ext = tc:GetScaledBoxExtent()
                if ext then trigR = math.max(tonumber(ext.X) or 0.0, tonumber(ext.Y) or 0.0) end
            elseif tc.GetScaledSphereRadius then
                trigR = tonumber(tc:GetScaledSphereRadius()) or 0.0
            end
        end
    end)
    if trigR < 40.0 then trigR = 115.0 end
    trigR = math.max(95.0, math.min(180.0, trigR))
    local dmgR = 250.0 * (rangeR or M.GetRangeScale())
    pcall(function()
        if Ctx.SafeIsValid(em.DamageAreaCollision) and em.DamageAreaCollision.GetScaledSphereRadius then
            local sr = tonumber(em.DamageAreaCollision:GetScaledSphereRadius()) or 0.0
            if sr > 50.0 then dmgR = sr end
        end
    end)
    State.exploadPodCache[addr] = {
        actor = em,
        addr = addr,
        x = el.X or 0.0,
        y = el.Y or 0.0,
        z = el.Z or 0.0,
        r2 = trigR * trigR,
        dmgR2 = dmgR * dmgR,
    }
end

local function RefreshKnownEnemySnapshots()
    local gList = CountLiveActors("BP_Enemy_Level5Gardian_C")
    local gMap = {}
    for _, a in ipairs(gList) do gMap[a:GetAddress()] = true end
    State.knownGardians = gMap

    local sList = CountLiveActors("BP_Shadow_C")
    local sMap = {}
    for _, a in ipairs(sList) do sMap[a:GetAddress()] = true end
    State.knownShadows = sMap
end

local function IsValidAssetOfType(obj, assetPath, classHint)
    if not Ctx.SafeIsValid(obj) then return false end
    local fn = ""
    pcall(function() fn = obj:GetFullName() end)
    if type(fn) ~= "string" or fn == "" then return false end
    if classHint and classHint ~= "" then
        local sp = fn:find(" ", 1, true)
        local clsPart = sp and fn:sub(1, sp - 1) or fn
        if not clsPart:find(classHint, 1, true) then
            return false
        end
    end
    if type(assetPath) == "string" and assetPath ~= "" then
        local shortNm = assetPath:match("[^/.]+$")
        if shortNm and shortNm ~= "" and (not fn:find(shortNm, 1, true)) then
            return false
        end
    end
    return true
end

-- CRITICAL: Never trust raw cached UObject handles across UE5's 60s periodic GC!
-- Unreferenced assets loaded via LoadAsset() can be freed by UE5 GC and their memory slot
-- reused by an AActor -> obj:IsValid() returns true on the wrong class -> native vtable crash!
-- Always resolve via O(1) StaticFindObject(assetPath) first and validate class/path before returning.
local function LoadAssetCached(assetPath, cacheKey, classHint)
    if type(assetPath) ~= "string" or assetPath == "" then return nil end
    local obj = StaticFindObject(assetPath)
    if IsValidAssetOfType(obj, assetPath, classHint) then
        if cacheKey then State[cacheKey] = obj end
        return obj
    end
    -- NEVER call LoadAsset() inside UE4SS hooks (StaticLoadObject deadlocks UE4SS hook mutex at 0% CPU!)
    if State.hookDepth > 0 then
        if cacheKey then State[cacheKey] = nil end
        return nil
    end
    obj = nil
    if type(LoadAsset) == "function" then
        pcall(function() obj = LoadAsset(assetPath) end)
        if not IsValidAssetOfType(obj, assetPath, classHint) then
            obj = StaticFindObject(assetPath)
        end
    end
    if IsValidAssetOfType(obj, assetPath, classHint) then
        if cacheKey then State[cacheKey] = obj end
        return obj
    end
    if cacheKey then State[cacheKey] = nil end
    return nil
end

local function IsSoundAssetAlwaysResident(assetPath)
    return (assetPath == SFX_SC1_VINE_PATH) or (assetPath == SFX_L7_GLASS_PATH)
end

-- Silently forces UE5 FNetGUIDCache on Vanilla Guests to load a cross-stage SoundWave BEFORE playback!
-- ClientSC2Call(nil, "SC2_SetBoolVar", { sfx }, {}) verified at 0x4cd515a: Target==NULL -> immediate no-op return!
local function PrewarmGuestSoundAsset(assetPath, cacheKey, optPC)
    local sfx = LoadAssetCached(assetPath, cacheKey, "Sound")
    if not Ctx.SafeIsValid(sfx) then return false end
    local fn = ""
    pcall(function() fn = sfx:GetFullName() end)
    if type(fn) ~= "string" or (not (fn:sub(1, 5) == "Sound" or fn:sub(1, 9) == "MetaSound")) then
        if cacheKey then State[cacheKey] = nil end
        return false
    end
    local sent = false
    local sfxRef = sfx
    local ep = State.levelEpoch
    if Ctx.SafeIsValid(optPC) then
        sent = EnqueueGuestRpc(optPC, function(qpc)
            if Ctx.SafeIsValid(sfxRef) then
                pcall(function() qpc:ClientSC2Call(nil, FName("SC2_SetBoolVar"), { sfxRef }, {}) end)
            end
        end, ep, 1, false)
    else
        ForEachRemoteGuestPC(function(pc)
            if EnqueueGuestRpc(pc, function(qpc)
                if Ctx.SafeIsValid(sfxRef) then
                    pcall(function() qpc:ClientSC2Call(nil, FName("SC2_SetBoolVar"), { sfxRef }, {}) end)
                end
            end, ep, 1, false) then
                sent = true
            end
        end)
    end
    if sent and (not Ctx.SafeIsValid(optPC)) then
        State.guestSoundPrewarmAt[assetPath] = os.clock()
    end
    return sent
end

-- Batched NetGUID pre-warm of all enabled cross-stage classes, MPCs & sounds once per ready Guest per stage epoch.
-- Prevents ClientSC2Spawn(BP_Level4_Ghost / School_MagatamaBell / BP_Higurashi_Vine / BP_ExploadMashroom) from resolving ActorClass=NULL!
function GuestSync.Prewarm(pc, gi, myEpoch)
    if not GuestSync.IsPcReady(pc) then return false end
    local pcAddr = pc:GetAddress()
    if State.guestPrewarmed[pcAddr] == myEpoch then return false end
    State.guestPrewarmed[pcAddr] = myEpoch
    State.guestPrewarmReadyAt[pcAddr] = os.clock() + 0.30

    local s = M.GetSettings()
    local curLvl = Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or 0) or 0
    local objs = {}
    local seenObj = {}
    local function pushAsset(path, cacheKey, hint)
        local o = LoadAssetCached(path, cacheKey, hint)
        if Ctx.SafeIsValid(o) then
            local a = o:GetAddress()
            if not seenObj[a] then
                seenObj[a] = true
                objs[#objs + 1] = o
            end
        end
    end

    if s.enGhost == 2 or IsKindMapWide("ghost") then
        pushAsset("/Game/BluePrints/Enemy/Level4_Ghost/BP_Level4_Ghost.BP_Level4_Ghost_C", nil, nil)
    end
    if s.enBell == 2 or IsKindMapWide("bell") then
        pushAsset("/Game/BluePrints/School_MagatamaBell.School_MagatamaBell_C", nil, nil)
    end
    if s.enGlass == 2 or IsKindMapWide("glass") then
        pushAsset(MPC_GLASS_PATH, "mpcGlassObj", "MaterialParameterCollection")
    end
    if s.enMashroom == 2 or IsKindMapWide("mashroom") then
        pushAsset(MPC_MASHROOM_PATH, "mpcMashroomObj", "MaterialParameterCollection")
    end
    if (s.enVine == 2 or IsKindMapWide("vine")) and curLvl ~= 16 then
        pushAsset("/Game/BluePrints/MapSpawnSet/BP_Higurashi_Vine.BP_Higurashi_Vine_C", nil, nil)
        pushAsset(MPC_MAIN_PATH, "mpcMainObj", "MaterialParameterCollection")
    end
    if s.enExploadMash == 2 and curLvl ~= 11 then
        pushAsset(EXPLOAD_MASH_PATH, nil, nil)
    end
    if s.enGardian == 2 and curLvl ~= 8 then
        pushAsset(SFX_L5_GARDIAN_PATH, "sfxGardianObj", "Sound")
    end
    if s.enShadow == 2 and curLvl ~= 6 then
        pushAsset(SFX_L3_SIREN_PATH, "sfxSirenObj", "Sound")
        pushAsset(SFX_L3_END_PATH, "sfxElecDownObj", "Sound")
    end
    if ClampInt(s.enCustomFog, 0, 3, 0) > 0 then
        pushAsset(PP_DIST_FOG_PATH, "ppDistFogObj", "Material")
        pushAsset(SFX_FOG_WIND_PATH, "sfxFogWindObj", "Sound")
    end
    if ClampInt(s.enShinsiFog, 0, 3, 0) > 0 then
        pushAsset(PP_SHINSI_MIST_PATH, "ppShinsiMistObj", "Material")
        pushAsset(SFX_FOG_WIND_PATH, "sfxFogWindObj", "Sound")
    end
    if #objs == 0 then return true end

    for i = 1, #objs, 4 do
        local chunk = {}
        for j = i, math.min(#objs, i + 3) do chunk[#chunk + 1] = objs[j] end
        EnqueueGuestRpc(pc, function(qpc)
            pcall(function() qpc:ClientSC2Call(nil, FName("SC2_SetBoolVar"), chunk, {}) end)
        end, myEpoch, 2, false)
    end
    return true
end

local function Send2DSoundToGuestPC(pc, sfxObj, fallbackLoc, optOnlyFarFromLoc, optMinDistSq)
    if (not IsActorAlive(pc)) or (not Ctx.SafeIsValid(sfxObj)) then return false end
    local pawn = nil
    pcall(function() pawn = pc:K2_GetPawn() end)
    if not Ctx.SafeIsValid(pawn) then pcall(function() pawn = pc.Pawn end) end
    local gLoc = GetActorLocSafe(pawn)
    if not gLoc then
        pcall(function()
            local cm = pc.PlayerCameraManager
            if Ctx.SafeIsValid(cm) and cm.GetCameraLocation then
                local cl = cm:GetCameraLocation()
                if cl then gLoc = { X = tonumber(cl.X) or 0, Y = tonumber(cl.Y) or 0, Z = tonumber(cl.Z) or 0 } end
            end
        end)
    end
    if optOnlyFarFromLoc and optMinDistSq and gLoc then
        local dx = (gLoc.X or 0) - (optOnlyFarFromLoc.X or 0)
        local dy = (gLoc.Y or 0) - (optOnlyFarFromLoc.Y or 0)
        if (dx * dx + dy * dy) < optMinDistSq then
            return false
        end
    end
    -- Primary: Official SC2 native 2D sound RPC (SC2Character::SC2_PlaySound2DLocal at 0x4c4e220, used by SC2_PlaySound2DForOwner!)
    local isSC2Char = false
    if Ctx.SafeIsValid(pawn) then
        local pfn = ""
        pcall(function() pfn = pawn:GetFullName() end)
        if type(pfn) == "string" and pfn:find("BP_Player", 1, true) and (not pfn:find("Snail", 1, true)) then
            isSC2Char = true
        end
    end
    local sfxRef = sfxObj
    local pawnRef = pawn
    local loc = gLoc or fallbackLoc or { X = 0.0, Y = 0.0, Z = 0.0 }
    local locStr = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", loc.X or 0.0, loc.Y or 0.0, loc.Z or 0.0)
    return EnqueueGuestRpc(pc, function(qpc)
        if not Ctx.SafeIsValid(sfxRef) then return end
        if isSC2Char and IsActorAlive(pawnRef) then
            local ok = pcall(function()
                qpc:ClientSC2Call(pawnRef, FName("SC2_PlaySound2DLocal"), { sfxRef }, { "1.0" })
            end)
            if ok then return end
        end
        pcall(function()
            qpc:ClientSC2Call(nil, FName("SC2_PlaySoundAtLocation"), { sfxRef }, { locStr })
        end)
    end, State.levelEpoch, 1, false)
end

local function PlayGlobal2DSound(gs, assetPath, cacheKey, skipHost, optOnlyFarFromLoc, optMinDist)
    if not Ctx.SafeIsValid(gs) then return false end
    local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    local sfx = LoadAssetCached(assetPath, cacheKey, "Sound")
    if not Ctx.SafeIsValid(gsStatics) or not Ctx.SafeIsValid(sfx) then
        LogAlwaysSafe("StageGimmick WARN: PlayGlobal2DSound could not load valid Sound %s (gsStatics=%s, sfx=%s)",
            tostring(assetPath), tostring(Ctx.SafeIsValid(gsStatics)), tostring(Ctx.SafeIsValid(sfx)))
        return false
    end
    -- Strict USoundBase guard: prevents GC-reused non-Sound UObject from ever entering PlaySound2D!
    local fn = ""
    pcall(function() fn = sfx:GetFullName() end)
    if type(fn) ~= "string" or (not (fn:sub(1, 5) == "Sound" or fn:sub(1, 9) == "MetaSound")) then
        LogAlwaysSafe("StageGimmick WARN: PlayGlobal2DSound rejected non-Sound object '%s' for %s", tostring(fn), tostring(assetPath))
        if cacheKey then State[cacheKey] = nil end
        return false
    end
    if not skipHost then
        local ok, err = pcall(function()
            gsStatics:PlaySound2D(gs, sfx, 1.0, 1.0, 0.0, nil, nil, true)
        end)
        if not ok then
            LogAlwaysSafe("StageGimmick WARN: PlaySound2D failed for %s: %s", tostring(assetPath), tostring(err))
            return false
        end
    end
    local minDistSq = optMinDist and (optMinDist * optMinDist) or nil
    local fallbackLoc = optOnlyFarFromLoc or State.lastMagLoc
    local now = os.clock()
    local warmAge = now - (tonumber(State.guestSoundPrewarmAt[assetPath]) or -999.0)
    local isWarm = IsSoundAssetAlwaysResident(assetPath) or (warmAge <= 42.0)
    if isWarm then
        ForEachRemoteGuestPC(function(pc)
            Send2DSoundToGuestPC(pc, sfx, fallbackLoc, optOnlyFarFromLoc, minDistSq)
        end)
    else
        -- Guest may not have this cross-stage SoundWave loaded yet: pre-warm FNetGUIDCache silently, then play 280ms later!
        local sentWarm = PrewarmGuestSoundAsset(assetPath, cacheKey, nil)
        if sentWarm then
            local myEpoch = State.levelEpoch
            DelayOnGameThread(280, function()
                if State.levelEpoch ~= myEpoch then return end
                local sfxNow = LoadAssetCached(assetPath, cacheKey, "Sound")
                if not Ctx.SafeIsValid(sfxNow) then return end
                ForEachRemoteGuestPC(function(pc)
                    Send2DSoundToGuestPC(pc, sfxNow, fallbackLoc, optOnlyFarFromLoc, minDistSq)
                end)
            end)
        end
    end
    return true
end

local function SpawnNiagaraSynced(gs, assetPath, cacheKey, loc, scaleVal)
    if not Ctx.SafeIsValid(gs) or not loc then return false end
    local ns = LoadAssetCached(assetPath, cacheKey, "NiagaraSystem")
    local nfl = StaticFindObject("/Script/Niagara.Default__NiagaraFunctionLibrary")
    if not Ctx.SafeIsValid(ns) or not Ctx.SafeIsValid(nfl) then return false end
    local s = math.max(0.25, math.min(3.5, tonumber(scaleVal) or 1.0))
    local rot = { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 }
    local sc  = { X = s, Y = s, Z = s }
    local ok = pcall(function()
        nfl:SpawnSystemAtLocation(gs, ns, loc, rot, sc, true, true, 0, true)
    end)
    if ok then
        local locStr = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", loc.X or 0, loc.Y or 0, loc.Z or 0)
        local scStr  = string.format("(X=%.2f,Y=%.2f,Z=%.2f)", s, s, s)
        local nflRef, nsRef = nfl, ns
        local ep = State.levelEpoch
        ForEachRemoteGuestPC(function(pc)
            EnqueueGuestRpc(pc, function(qpc)
                local gsNow = Ctx.GetGameState()
                if Ctx.SafeIsValid(gsNow) and Ctx.SafeIsValid(nflRef) and Ctx.SafeIsValid(nsRef) then
                    pcall(function()
                        qpc:ClientSC2Call(nflRef, FName("SpawnSystemAtLocation"), { gsNow, nsRef }, {
                            locStr, "(Pitch=0.0,Yaw=0.0,Roll=0.0)", scStr, "true", "true", "None", "true"
                        })
                    end)
                end
            end, ep, 1, true)
        end)
    end
    return ok
end

local function CollectCorridorTiles(gs)
    local out = {}
    if not Ctx.SafeIsValid(gs) then return out end
    pcall(function()
        local mgm = gs.MapGenerateManagerRef
        if not Ctx.SafeIsValid(mgm) then mgm = FindFirstOf("BP_MapGenerateManager_C") end
        if not Ctx.SafeIsValid(mgm) then return end
        local arr = mgm.CorridorTileLocation_Divided
        if not arr then return end
        local function pushVec(v)
            if v and v.X ~= nil then
                out[#out + 1] = { X = tonumber(v.X) or 0, Y = tonumber(v.Y) or 0, Z = tonumber(v.Z) or 0 }
            end
        end
        arr:ForEach(function(_, elem)
            local v = nil
            pcall(function() v = elem:get() end)
            pushVec(v or elem)
        end)
        if #out == 0 then
            local n = CountTArraySafe(arr)
            for i = 1, n do
                local okV, v = pcall(function() return arr[i] end)
                if okV and v then pushVec(v) end
            end
        end
    end)
    return out
end

local function DistSq2D(a, b)
    local dx = (a.X or 0) - (b.X or 0)
    local dy = (a.Y or 0) - (b.Y or 0)
    return dx * dx + dy * dy
end

local function PickNearbyCorridorTiles(tiles, centerLoc, minDist, maxDist, count, minSpacing, existingLocs)
    local picked = {}
    if not centerLoc or #tiles == 0 or count <= 0 then return picked end
    local minD2 = (minDist or 0) * (minDist or 0)
    local maxD2 = (maxDist or 999999) * (maxDist or 999999)
    local sp2   = (minSpacing or 0) * (minSpacing or 0)

    local cand = {}
    for _, t in ipairs(tiles) do
        local d2 = DistSq2D(t, centerLoc)
        if d2 >= minD2 and d2 <= maxD2 then
            cand[#cand + 1] = t
        end
    end
    -- Fisher-Yates shuffle
    for i = #cand, 2, -1 do
        local j = math.random(1, i)
        cand[i], cand[j] = cand[j], cand[i]
    end
    for _, t in ipairs(cand) do
        if #picked >= count then break end
        local okSp = true
        if sp2 > 0 then
            for _, p in ipairs(picked) do
                if DistSq2D(t, p) < sp2 then okSp = false; break end
            end
            if okSp and existingLocs then
                for _, ex in ipairs(existingLocs) do
                    if DistSq2D(t, ex) < sp2 then okSp = false; break end
                end
            end
        end
        if okSp then picked[#picked + 1] = t end
    end
    return picked
end

local function ResolvePickedMagatamaActor(magLoc)
    local now = os.clock()
    if Ctx.SafeIsValid(State.lastMagActor) and (now - State.lastMagCapturedAt) < 1.5 then
        return State.lastMagActor
    end
    if not magLoc then return nil end
    local best, bestD2 = nil, 450.0 * 450.0
    for _, m in ipairs(CountLiveActors("BP_Magatama_C")) do
        local l = GetActorLocSafe(m)
        if l then
            local d2 = DistSq2D(l, magLoc)
            if d2 < bestD2 then
                best, bestD2 = m, d2
            end
        end
    end
    return best
end

local function EnsurePlayersRainVisualBP(gi)
    local isMulti = Ctx.IsMultiplayer(gi)
    local pcs = FindAllOf("SC2PlayerController")
    if type(pcs) ~= "table" then return end
    local ep = State.levelEpoch
    for _, pc in ipairs(pcs) do
        if IsActorAlive(pc) then
            local pawn = nil
            pcall(function() pawn = pc:K2_GetPawn() end)
            if not Ctx.SafeIsValid(pawn) then pcall(function() pawn = pc.Pawn end) end
            if IsActorAlive(pawn) then
                local hasRainProp = false
                pcall(function() hasRainProp = (pawn.IsInRainEffectArea ~= nil) end)
                if hasRainProp then
                    local addr = pawn:GetAddress()
                    if not Ctx.SafeIsValid(State.rainBpSpawned[addr]) then
                        local isLoc = false
                        pcall(function() isLoc = pc:IsLocalController() == true end)
                        if isLoc then
                            local hasBP = false
                            pcall(function() hasBP = Ctx.SafeIsValid(pawn.RainBP) end)
                            if (not hasBP) and pawn.SpawnRainBP then
                                pcall(function() pawn:SpawnRainBP() end)
                            end
                            State.rainBpSpawned[addr] = pawn
                        elseif isMulti and GuestSync.IsPcReady(pc) then
                            local pRef = pawn
                            EnqueueGuestRpc(pc, function(qpc)
                                if IsActorAlive(pRef) then
                                    pcall(function() qpc:ClientSC2Call(pRef, FName("SpawnRainBP"), {}, {}) end)
                                end
                            end, ep, 1, false)
                            State.rainBpSpawned[addr] = pawn
                        end
                    end
                end
            end
        end
    end
end

function ClearWeather.StopMagatamaRain(mag, myEpoch)
    if not Ctx.SafeIsValid(mag) then return end
    local rinuCol = nil
    pcall(function()
        rinuCol = mag.RinuRainCollision
        if mag.CaltaRainStop then mag:CaltaRainStop() end
        if Ctx.SafeIsValid(rinuCol) then rinuCol:SetCollisionEnabled(0) end
        local rbp = mag.RinuRainBP
        if Ctx.SafeIsValid(rbp) then
            if rbp.StopEffect then pcall(function() rbp:StopEffect() end) end
            if rbp.DespawnActor then
                pcall(function() rbp:DespawnActor() end)
            else
                DestroyActorSafe(rbp)
            end
            pcall(function() mag.RinuRainBP = nil end)
        end
    end)
    local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
    local magRef, rinuRef = mag, rinuCol
    local ep = myEpoch or State.levelEpoch
    ForEachRemoteGuestPC(function(pc)
        EnqueueGuestRpc(pc, function(qpc)
            if Ctx.SafeIsValid(magRef) then
                if Ctx.SafeIsValid(netLib) then
                    pcall(function() qpc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { magRef }, { "StartEffectMagatamaRain", "true" }) end)
                end
                pcall(function() qpc:ClientSC2Call(magRef, FName("CaltaRainStop"), {}, {}) end)
            end
            if Ctx.SafeIsValid(rinuRef) then
                pcall(function() qpc:ClientSC2Call(rinuRef, FName("SetCollisionEnabled"), {}, { "NoCollision" }) end)
            end
        end, ep, 1, false)
    end)
end

function ClearWeather.RestartMagatamaRain(z, myEpoch)
    if (not z) or (not Ctx.SafeIsValid(z.mag)) then return end
    local mag = z.mag
    local finalR = tonumber(z.radius) or 1500.0
    local rinuCol = nil
    pcall(function()
        mag.StartEffectMagatamaRain = true
        rinuCol = mag.RinuRainCollision
        if Ctx.SafeIsValid(rinuCol) then
            rinuCol:SetSphereRadius(finalR, true)
        end
        if mag.CaltaRainRestart then
            mag:CaltaRainRestart()
        elseif Ctx.SafeIsValid(rinuCol) then
            rinuCol:SetCollisionEnabled(1)
        end
        if Ctx.SafeIsValid(rinuCol) and rinuCol.GetCollisionEnabled and (tonumber(rinuCol:GetCollisionEnabled()) or 0) == 0 then
            rinuCol:SetCollisionEnabled(1)
        end
    end)
    local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
    local radStr = string.format("%.1f", finalR)
    local magRef, rinuRef = mag, rinuCol
    local ep = myEpoch or State.levelEpoch
    ForEachRemoteGuestPC(function(pc)
        EnqueueGuestRpc(pc, function(qpc)
            if Ctx.SafeIsValid(magRef) then
                if Ctx.SafeIsValid(netLib) then
                    pcall(function() qpc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { magRef }, { "StartEffectMagatamaRain", "true" }) end)
                end
            end
            if Ctx.SafeIsValid(rinuRef) then
                pcall(function() qpc:ClientSC2Call(rinuRef, FName("SetSphereRadius"), {}, { radStr, "true" }) end)
            end
            if Ctx.SafeIsValid(magRef) then
                pcall(function() qpc:ClientSC2Call(magRef, FName("CaltaRainRestart"), {}, {}) end)
            end
            if Ctx.SafeIsValid(rinuRef) then
                pcall(function() qpc:ClientSC2Call(rinuRef, FName("SetCollisionEnabled"), {}, { "QueryOnly" }) end)
            end
        end, ep, 2, false)
    end)
end

function ClearWeather.ApplyState(gi, gs, isStopped, myEpoch)
    State.rainBoxCache = {}
    local ep = myEpoch or State.levelEpoch
    -- Prune dead modSpawnedRainAreas
    for i = #State.modSpawnedRainAreas, 1, -1 do
        if not IsActorAlive(State.modSpawnedRainAreas[i]) then
            table.remove(State.modSpawnedRainAreas, i)
        end
    end

    if isStopped then
        -- 1) Pause all Magatama rain-leak zones (BP_Magatama only binds Rain_Stop natively on Level 2!)
        local magCnt = 0
        for i = #State.activeRainZones, 1, -1 do
            local z = State.activeRainZones[i]
            if Ctx.SafeIsValid(z.mag) then
                ClearWeather.StopMagatamaRain(z.mag, ep)
                magCnt = magCnt + 1
            else
                table.remove(State.activeRainZones, i)
            end
        end
        -- 2) Pause all tracked & mod-spawned BP_RainCurseArea_C (Host + Guests)
        local seenRa, raCnt = {}, 0
        local function stopOneRa(ra)
            if not IsActorAlive(ra) then return end
            local addr = ra:GetAddress()
            if seenRa[addr] then return end
            seenRa[addr] = true
            raCnt = raCnt + 1
            pcall(function()
                if ra.RainStop then ra:RainStop() end
                if Ctx.SafeIsValid(ra.AreaCollision) then ra.AreaCollision:SetCollisionEnabled(0) end
                if Ctx.SafeIsValid(ra.RainEffectCollision) then ra.RainEffectCollision:SetCollisionEnabled(0) end
            end)
            BroadcastActorEvent(ra, "RainStop", {}, {}, ep)
        end
        for _, ra in ipairs(State.modSpawnedRainAreas) do stopOneRa(ra) end
        for _, ra in ipairs(GetTrackedLiveZones("rain")) do stopOneRa(ra) end

        -- 3) Clear Host rain curse & falling-rain visual immediately
        local lp = GetLocalPawn(gi)
        if IsActorAlive(lp) then
            pcall(function()
                if lp.OverlapRainArea then ClearTArraySafe(lp.OverlapRainArea) end
                if lp.OverlapRainArea_RinuMagatama then ClearTArraySafe(lp.OverlapRainArea_RinuMagatama) end
                if lp.OverlapRainArea_ForRainEffect then ClearTArraySafe(lp.OverlapRainArea_ForRainEffect) end
                if lp.IsInRainEffectArea ~= nil then lp.IsInRainEffectArea = false end
                local lps = lp.PlayerState
                if Ctx.SafeIsValid(lps) then
                    if lps.InKegare_Rain ~= nil then lps.InKegare_Rain = false end
                    if lps.InKegare_Rain_RinuMagatama ~= nil then lps.InKegare_Rain_RinuMagatama = false end
                end
            end)
        end
        State.rainForcedLocal = false
        State.rainAreaForcedLocal = false

        -- 4) Clear remote ready Guests' rain curse & falling-rain visual immediately
        if Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
            ForEachRemoteGuestPC(function(pc)
                if GuestSync.IsPcReady(pc) then
                    local gp, gps = nil, nil
                    pcall(function() gp = pc:K2_GetPawn() end)
                    if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
                    pcall(function() gps = pc.PlayerState end)
                    if Ctx.SafeIsValid(gps) then
                        GuestSync.SetGuestBool(pc, gps, "InKegare_Rain", false, ep)
                        GuestSync.SetGuestBool(pc, gps, "InKegare_Rain_RinuMagatama", false, ep)
                    end
                    if IsActorAlive(gp) then
                        GuestSync.SetGuestBool(pc, gp, "IsInRainEffectArea", false, ep)
                    end
                end
            end)
        end
        State.guestRainForced = {}
        if magCnt > 0 or raCnt > 0 then
            LogAlwaysSafe("StageGimmick: ClearWeather ACTIVE -> paused %d Magatama rain-leaks & %d RainCurseAreas", magCnt, raCnt)
        end
    else
        -- Clear Weather ended: resume mod-managed Magatama rain-leaks & mod-spawned RainCurseAreas when enRain ~= 0
        if tonumber(M.GetSettings().enRain) == 0 then return end
        local magCnt = 0
        for i = #State.activeRainZones, 1, -1 do
            local z = State.activeRainZones[i]
            if Ctx.SafeIsValid(z.mag) then
                ClearWeather.RestartMagatamaRain(z, ep)
                magCnt = magCnt + 1
            else
                table.remove(State.activeRainZones, i)
            end
        end
        local raCnt = 0
        for _, ra in ipairs(State.modSpawnedRainAreas) do
            if IsActorAlive(ra) then
                raCnt = raCnt + 1
                pcall(function()
                    if ra.RainRestart then ra:RainRestart() end
                    if Ctx.SafeIsValid(ra.AreaCollision) and ra.AreaCollision.GetCollisionEnabled and (tonumber(ra.AreaCollision:GetCollisionEnabled()) or 0) == 0 then
                        ra.AreaCollision:SetCollisionEnabled(1)
                    end
                    if Ctx.SafeIsValid(ra.RainEffectCollision) and ra.RainEffectCollision.GetCollisionEnabled and (tonumber(ra.RainEffectCollision:GetCollisionEnabled()) or 0) == 0 then
                        ra.RainEffectCollision:SetCollisionEnabled(1)
                    end
                end)
                BroadcastActorEvent(ra, "RainRestart", {}, {}, ep)
            end
        end
        if magCnt > 0 or raCnt > 0 then
            LogAlwaysSafe("StageGimmick: ClearWeather ENDED -> resumed %d Magatama rain-leaks & %d mod RainCurseAreas", magCnt, raCnt)
        end
    end
end

local function ActivateLevel2RainAtMagatama(gi, gs, mag, magLoc, r, curLvl)
    if not magLoc then return false end
    local diff = 1
    pcall(function() diff = tonumber(gi.CurrentDificulty) or 1 end)
    local baseRadii = { [0] = 1500.0, [1] = 2000.0, [2] = 2500.0, [3] = 3000.0 }
    local finalR = math.max(400.0, math.min(5000.0, (baseRadii[diff] or 2000.0) * r))
    local cwActive = ClearWeather.IsActive(gs)
    local activated = false

    -- Part A: Activate native Level 2 Magatama rain-leak on the picked-up BP_Magatama_C
    -- (RinuRainCollision -> InKegare_Rain_RinuMagatama curse + BP_Rinu_MagatamaAmamori dripping rain FX/SFX!)
    -- If Clear Weather ("맑은 하늘을 기원하다") is active, still register the zone so it resumes when Clear Weather ends,
    -- but keep collision disabled until Clear Weather expires!
    if Ctx.SafeIsValid(mag) then
        local mAddr = mag:GetAddress()
        State.processedActors[mAddr] = { epoch = State.levelEpoch, scale = r, off = false }
        pcall(function()
            mag.StartEffectMagatamaRain = true
            if Ctx.SafeIsValid(mag.RinuRainCollision) then
                mag.RinuRainCollision:SetSphereRadius(finalR, true)
            end
            if cwActive then
                if mag.CaltaRainStop then mag:CaltaRainStop() end
                if Ctx.SafeIsValid(mag.RinuRainCollision) then mag.RinuRainCollision:SetCollisionEnabled(0) end
            elseif mag.CaltaRainRestart then
                mag:CaltaRainRestart()
            elseif Ctx.SafeIsValid(mag.RinuRainCollision) then
                mag.RinuRainCollision:SetCollisionEnabled(1)
            end
        end)
        State.activeRainZones[#State.activeRainZones + 1] = { mag = mag, loc = magLoc, radius = finalR }
        local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
        local radStr = string.format("%.1f", finalR)
        local rinuCol = nil
        pcall(function() rinuCol = mag.RinuRainCollision end)
        local magRef, rinuRef = mag, rinuCol
        local ep = State.levelEpoch
        ForEachRemoteGuestPC(function(pc)
            EnqueueGuestRpc(pc, function(qpc)
                if Ctx.SafeIsValid(magRef) and Ctx.SafeIsValid(netLib) then
                    pcall(function() qpc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { magRef }, { "StartEffectMagatamaRain", "true" }) end)
                end
                if Ctx.SafeIsValid(rinuRef) then
                    pcall(function() qpc:ClientSC2Call(rinuRef, FName("SetSphereRadius"), {}, { radStr, "true" }) end)
                end
                if cwActive then
                    if Ctx.SafeIsValid(magRef) then
                        pcall(function() qpc:ClientSC2Call(magRef, FName("CaltaRainStop"), {}, {}) end)
                    end
                    if Ctx.SafeIsValid(rinuRef) then
                        pcall(function() qpc:ClientSC2Call(rinuRef, FName("SetCollisionEnabled"), {}, { "NoCollision" }) end)
                    end
                elseif Ctx.SafeIsValid(magRef) then
                    pcall(function() qpc:ClientSC2Call(magRef, FName("CaltaRainRestart"), {}, {}) end)
                end
            end, ep, 2, false)
        end)
        activated = true
    end

    -- Part B: Initialize BP_Player.RainBP (BP_Rain_M_Curse_C) on Host & Vanilla Guests and spawn
    -- BP_RainCurseArea_C (bReplicates=True) at 1.0x root scale so Setup(tileSize) keeps RainEffectCollision
    -- centered at player height with full falling rain radius (never lift Z with SetActorScale3D Z=4.5 or shrink via FitToArea!).
    EnsurePlayersRainVisualBP(gi)
    local tileSize = math.max(500.0, math.min(3000.0, finalR * 1.15))
    local rainLoc = { X = (magLoc.X or 0) - tileSize * 0.5, Y = (magLoc.Y or 0) - tileSize * 0.5, Z = (magLoc.Z or 0) - 20.0 }
    local rainActor = SpawnActorClassAt(gs or gi, "/Game/BluePrints/MapSpawnSet/BP_RainCurseArea.BP_RainCurseArea_C", rainLoc, 1.0, true)
    if Ctx.SafeIsValid(rainActor) then
        State.processedActors[rainActor:GetAddress()] = { epoch = State.levelEpoch, scale = r, off = false }
        TrackLiveZoneActor("rain", rainActor)
        State.modSpawnedRainAreas[#State.modSpawnedRainAreas + 1] = rainActor
        local tsStr = string.format("%.1f", tileSize)
        pcall(function()
            rainActor:Setup(tileSize)
            if Ctx.SafeIsValid(rainActor.AreaCollision) then
                rainActor.AreaCollision:SetBoxExtent({ X = tileSize * 0.5, Y = tileSize * 0.5, Z = 160.0 }, true)
            end
            if Ctx.SafeIsValid(rainActor.RainEffectCollision) then
                rainActor.RainEffectCollision:SetSphereRadius(tileSize * 2.5, true)
            end
            if cwActive then
                if rainActor.RainStop then rainActor:RainStop() end
                if Ctx.SafeIsValid(rainActor.AreaCollision) then rainActor.AreaCollision:SetCollisionEnabled(0) end
                if Ctx.SafeIsValid(rainActor.RainEffectCollision) then rainActor.RainEffectCollision:SetCollisionEnabled(0) end
            end
        end)
        local myEpoch = State.levelEpoch
        for _, dMs in ipairs({ 250, 950 }) do
            DelayOnGameThread(dMs, function()
                if State.levelEpoch == myEpoch and IsActorAlive(rainActor) then
                    BroadcastActorEvent(rainActor, "Setup", {}, { tsStr })
                    if ClearWeather.IsActive(Ctx.GetGameState()) then
                        pcall(function()
                            if rainActor.RainStop then rainActor:RainStop() end
                            if Ctx.SafeIsValid(rainActor.AreaCollision) then rainActor.AreaCollision:SetCollisionEnabled(0) end
                            if Ctx.SafeIsValid(rainActor.RainEffectCollision) then rainActor.RainEffectCollision:SetCollisionEnabled(0) end
                        end)
                        BroadcastActorEvent(rainActor, "RainStop", {}, {}, myEpoch)
                    end
                end
            end)
        end
        activated = true
    end
    return activated
end

local function SpawnGardiansRandomNearby(em, gs, magLoc, toSpawn, cap)
    if not Ctx.SafeIsValid(em) or not magLoc or toSpawn <= 0 then return 0 end
    local effCap = (cap and cap > 0) and cap or 999999
    pcall(function()
        if (not Ctx.SafeIsValid(em.MapGenerateManager)) and Ctx.SafeIsValid(gs) and Ctx.SafeIsValid(gs.MapGenerateManagerRef) then
            em.MapGenerateManager = gs.MapGenerateManagerRef
        end
    end)

    local existingCnt = #CountLiveActors("BP_Enemy_Level5Gardian_C")
    local targetTotal = math.min(effCap, existingCnt + toSpawn)
    local tiles = CollectCorridorTiles(gs)
    -- Verify at least one corridor tile sits within vanilla GetRandomTileByDistance(1000..2000cm)
    -- so SpawnLevel5Gardians(SpawnAtPosision=false) never falls back to (0,0,88).
    local hasVanillaTile = (#PickNearbyCorridorTiles(tiles, magLoc, 1000.0, 2000.0, 1, 0) > 0)
    local myEpoch = State.levelEpoch

    local function spawnWave(waveAmt)
        if State.levelEpoch ~= myEpoch or (not Ctx.SafeIsValid(em)) or waveAmt <= 0 then return false end
        local liveNow = #CountLiveActors("BP_Enemy_Level5Gardian_C")
        local allowed = math.min(waveAmt, effCap - liveNow)
        if allowed <= 0 then return false end
        local okAny = false
        if hasVanillaTile then
            State.inHook = true
            local okG, errG = pcall(function() em:SpawnLevel5Gardians(magLoc, allowed, false, false) end)
            State.inHook = false
            okAny = okG
            if not okG then
                LogAlwaysSafe("StageGimmick WARN: SpawnLevel5Gardians(random) failed: %s", tostring(errG))
            end
        else
            local picked = PickNearbyCorridorTiles(tiles, magLoc, 450.0, 3200.0, allowed, 150.0)
            if #picked == 0 and #tiles > 0 then
                picked = PickNearbyCorridorTiles(tiles, magLoc, 150.0, 99999.0, allowed, 120.0)
            end
            State.inHook = true
            for i = 1, allowed do
                local t = picked[i] or picked[1]
                local loc = t and { X = t.X, Y = t.Y, Z = t.Z + 88.0 } or magLoc
                local okG = pcall(function() em:SpawnLevel5Gardians(loc, 1, true, false) end)
                if okG then okAny = true end
            end
            State.inHook = false
        end
        return okAny
    end

    -- Stagger Guardian spawning into max-4 waves every 140ms (eliminates single-frame freeze when count=20..60!)
    local waveMax = 4
    local firstWave = math.min(waveMax, toSpawn)
    local spawnedOk = spawnWave(firstWave)
    local remaining = toSpawn - firstWave
    local wMs = 140
    while remaining > 0 do
        local chunk = math.min(waveMax, remaining)
        remaining = remaining - chunk
        DelayOnGameThread(wMs, function() spawnWave(chunk) end)
        wMs = wMs + 140
    end

    DelayOnGameThread(wMs + 180, function()
        if State.levelEpoch ~= myEpoch or not Ctx.SafeIsValid(em) then return end
        local nowLive = #CountLiveActors("BP_Enemy_Level5Gardian_C")
        local deficit = math.min(targetTotal - nowLive, effCap - nowLive)
        if deficit > 0 then
            local fallbackTiles = PickNearbyCorridorTiles(tiles, magLoc, 450.0, 3200.0, deficit, 150.0)
            local fMs = 0
            for startI = 1, deficit, waveMax do
                local sI = startI
                local eI = math.min(deficit, startI + waveMax - 1)
                DelayOnGameThread(fMs, function()
                    if State.levelEpoch ~= myEpoch or not Ctx.SafeIsValid(em) then return end
                    State.inHook = true
                    for i = sI, eI do
                        local t = fallbackTiles[i] or fallbackTiles[1]
                        local loc = t and { X = t.X, Y = t.Y, Z = t.Z + 88.0 } or magLoc
                        pcall(function() em:SpawnLevel5Gardians(loc, 1, true, false) end)
                    end
                    State.inHook = false
                    RefreshKnownEnemySnapshots()
                end)
                fMs = fMs + 120
            end
        else
            RefreshKnownEnemySnapshots()
        end
    end)
    return spawnedOk and toSpawn or 0
end

local function SpawnShadowsNearAnchor(em, gs, anchorLoc, amount)
    local amt = ClampInt(amount, 1, 8, 1)
    local tiles = CollectCorridorTiles(gs)
    local picked = PickNearbyCorridorTiles(tiles, anchorLoc, 300.0, 1200.0, amt, 180.0)
    if #picked < amt and #tiles > 0 then
        local more = PickNearbyCorridorTiles(tiles, anchorLoc, 250.0, 2200.0, amt - #picked, 180.0, picked)
        for _, t in ipairs(more) do picked[#picked + 1] = t end
    end
    if #picked == 0 and #tiles > 0 then
        -- Closest corridor tiles to anchorLoc when Magatama sits deep in a large room
        table.sort(tiles, function(a, b) return DistSq2D(a, anchorLoc) < DistSq2D(b, anchorLoc) end)
        for i = 1, math.min(amt, #tiles) do picked[#picked + 1] = tiles[i] end
    end

    if #picked > 0 then
        local myEpoch = State.levelEpoch
        local function spawnOneAt(tile)
            if State.levelEpoch ~= myEpoch then return end
            -- BP_Shadow_C has bReplicates=True; +88cm Z matches vanilla BP_EnemyManager @12660
            local loc = { X = tile.X, Y = tile.Y, Z = tile.Z + 88.0 }
            SpawnActorClassAt(em or gs, "/Game/BluePrints/Enemy/Shadows/BP_Shadow.BP_Shadow_C", loc, 1.0, true, nil, nil, nil, true)
        end
        for i, t in ipairs(picked) do
            if i == 1 then
                spawnOneAt(t)
            else
                local tileCopy = t
                DelayOnGameThread((i - 1) * 450, function() spawnOneAt(tileCopy) end)
            end
        end
        DelayOnGameThread(#picked * 450 + 250, RefreshKnownEnemySnapshots)
        return true, #picked
    end

    -- Fallback when no corridor tiles exist on map
    if not Ctx.SafeIsValid(em) then return false, 0 end
    local mag = 1
    if Ctx.SafeIsValid(gs) then
        pcall(function() mag = math.max(1, tonumber(gs.MagatamaAmounts) or 1) end)
    end
    State.inHook = true
    local ok, err = pcall(function() em:SpawnShadows(amt, mag, true) end)
    State.inHook = false
    if not ok then
        LogAlwaysSafe("StageGimmick WARN: SpawnShadows fallback failed: %s", tostring(err))
    end
    return ok, ok and amt or 0
end

-- =============================================================================
-- 5b. Level 3 (수국의 골목) Exact Timed Shadow Wave & Siren Warning Engine
--     Exact 1:1 port of vanilla Level3_Alley_C + BP_EnemyManager:SpawnShadows:
--       - Countdown interval by difficulty:
--           Easy=470..620s, Normal=270..420s, Hard/VeryHard/MagatamaChallenge=150..300s
--       - Final Magatama (3 Easy / 5 Normal+): sets countdown to interval - 3.0s
--       - Wave Start: PlaySound2D(/Game/Sounds/SE/Other/Siren) on Host & Vanilla Guests
--         + ramp MPC MapGimic 0->1 over 3.0s
--       - Periodic Spawn: 1 BP_Shadow_C every 8.0..15.0s within 1000cm of live player
--         (10 normal / 25 endgame on Normal+, or custom shadowCount 1..25)
--       - Wave End: 10s after last Shadow spawns (skipped in Normal+ endgame!),
--         PlaySound2D(/Game/Sounds/SE/Other/Electoro_Down) + Despawn(true) all wave Shadows
--         + ramp MPC MapGimic 1->0 over 3.0s -> reset countdown for next wave!
-- =============================================================================
local function PickLevel3ShadowInterval(gi)
    local gm = 2
    local diff = 1
    if Ctx.SafeIsValid(gi) then
        pcall(function()
            gm = tonumber(gi.CurrentGameMode) or 2
            diff = tonumber(gi.CurrentDificulty) or 1
        end)
    end
    if gm == 1 or diff >= 2 then
        return 150.0 + math.random() * 150.0
    elseif diff == 1 then
        return 270.0 + math.random() * 150.0
    else
        return 470.0 + math.random() * 150.0
    end
end

local function SetMapGimicScalarSynced(gs, val)
    if not Ctx.SafeIsValid(gs) then return end
    local kml = StaticFindObject("/Script/Engine.Default__KismetMaterialLibrary")
    -- MaterialParameterCollection is permanently referenced by GameState: always resolve via StaticFindObject (hook-safe!)
    local mpcMain = StaticFindObject(MPC_MAIN_PATH)
    if not Ctx.SafeIsValid(kml) or not Ctx.SafeIsValid(mpcMain) then return end
    local v = math.max(0.0, math.min(1.0, tonumber(val) or 0.0))
    pcall(function() kml:SetScalarParameterValue(gs, mpcMain, FName("MapGimic"), v) end)
    BroadcastMpcScalarToGuests(kml, mpcMain, "main", "MapGimic", v, (v <= 0.001 or v >= 0.999))
end

local function CollectAlivePlayerLocs(gi)
    local locs = {}
    local pcs = GetCachedPlayerControllers(2.5)
    for _, pc in ipairs(pcs) do
        if Ctx.SafeIsValid(pc) then
            local p = nil
            pcall(function() p = pc:K2_GetPawn() end)
            if not Ctx.SafeIsValid(p) then pcall(function() p = pc.Pawn end) end
            if Ctx.SafeIsValid(p) then
                local fn = ""
                pcall(function() fn = p:GetFullName() end)
                if type(fn) == "string" and (not fn:find("Snail", 1, true)) then
                    local alive = true
                    pcall(function()
                        local ps = pc.PlayerState
                        if Ctx.SafeIsValid(ps) then
                            if ps.IsDead_waitingRevive == true or (tonumber(ps.Life) or 1) <= 0 then
                                alive = false
                            end
                        end
                    end)
                    if alive then
                        local l = GetActorLocSafe(p)
                        if l then locs[#locs + 1] = l end
                    end
                end
            end
        end
    end
    if #locs == 0 then
        local lp = GetLocalPawn(gi)
        local l = GetActorLocSafe(lp)
        if l then locs[#locs + 1] = l end
    end
    return locs
end

local function SpawnOneLevel3Shadow(em, gs, anchorLoc)
    if not Ctx.SafeIsValid(gs) or not anchorLoc then return nil end
    local tiles = CollectCorridorTiles(gs)
    if #tiles == 0 then return nil end
    -- Exact vanilla BP_EnemyManager @12204 radius: < 1000cm corridor tile near focus player (fallback <2200cm / nearest)
    local near = {}
    for _, t in ipairs(tiles) do
        local dx, dy, dz = t.X - anchorLoc.X, t.Y - anchorLoc.Y, t.Z - anchorLoc.Z
        if (dx * dx + dy * dy + dz * dz) < (1000.0 * 1000.0) then
            near[#near + 1] = t
        end
    end
    local picked = nil
    if #near > 0 then
        picked = near[math.random(1, #near)]
    else
        local far = PickNearbyCorridorTiles(tiles, anchorLoc, 200.0, 2200.0, 1, 0.0)
        if #far > 0 then
            picked = far[1]
        else
            local best, bestD = tiles[1], DistSq2D(tiles[1], anchorLoc)
            for i = 2, #tiles do
                local d = DistSq2D(tiles[i], anchorLoc)
                if d < bestD then best, bestD = tiles[i], d end
            end
            picked = best
        end
    end
    if not picked then return nil end
    local loc = { X = picked.X, Y = picked.Y, Z = picked.Z + 88.0 }
    local sh = SpawnActorClassAt(em or gs, "/Game/BluePrints/Enemy/Shadows/BP_Shadow.BP_Shadow_C", loc, 1.0, true, nil, nil, nil, true)
    if Ctx.SafeIsValid(sh) then
        State.l3WaveShadows[#State.l3WaveShadows + 1] = sh
        RefreshKnownEnemySnapshots()
        return sh
    end
    return nil
end

local function DespawnLevel3WaveShadows(gs, playEndSfx)
    if playEndSfx and Ctx.SafeIsValid(gs) then
        PlayGlobal2DSound(gs, SFX_L3_END_PATH, "sfxElecDownObj")
    end
    local count = 0
    for _, sh in ipairs(State.l3WaveShadows) do
        if Ctx.SafeIsValid(sh) then
            pcall(function()
                if sh.Despawn then
                    sh:Despawn(true)
                else
                    DestroyActorSafe(sh)
                end
            end)
            count = count + 1
        end
    end
    State.l3WaveShadows = {}
    State.l3MapGimicTarget = 0.0
    if Ctx.SafeIsValid(gs) then
        pcall(function()
            local em = gs.EnemyManagerRef
            if Ctx.SafeIsValid(em) and em.ShadowList_Level3Gimick then
                ClearTArraySafe(em.ShadowList_Level3Gimick)
            end
        end)
    end
    return count
end

local function ResetLevel3ShadowState()
    State.l3ActorRef = nil
    State.l3Phase = "idle"
    State.l3LastTickAt = 0
    State.l3Countdown = 0.0
    State.l3Interval = 0.0
    State.l3PrewarmedStart = false
    State.l3PrewarmedEnd = false
    State.l3WaveTarget = 0
    State.l3WaveSpawned = 0
    State.l3NextSpawnWait = 0.0
    State.l3PostTimer = 0.0
    State.l3WaveEndgame = false
    State.l3EndgameBoosted = false
    State.l3WaveShadows = {}
    State.l3MapGimicCur = 0.0
    State.l3MapGimicTarget = 0.0
end

local function NotifyLevel3ShadowMagatama(gi, gs, magAmount)
    if not Ctx.SafeIsValid(gi) or not Ctx.SafeIsValid(gs) then return false end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == 6 then return false end -- Level 3 native Level3_Alley_C handles its own GetMagatama
    local s = M.GetSettings()
    if tonumber(s.enShadow) ~= 2 then return false end
    local diff = 1
    pcall(function() diff = tonumber(gi.CurrentDificulty) or 1 end)
    local reqMag = (diff == 0) and 3 or 5
    if magAmount < reqMag or State.l3EndgameBoosted then return false end
    State.l3EndgameBoosted = true
    if State.l3Phase == "idle" then
        State.l3Phase = "countdown"
        State.l3Interval = 3.0
        State.l3Countdown = 0.0
        State.l3LastTickAt = os.clock()
    elseif State.l3Phase == "countdown" then
        State.l3Countdown = math.max(State.l3Countdown, State.l3Interval - 3.0)
    elseif State.l3Phase == "spawning" then
        if diff ~= 0 then
            State.l3WaveEndgame = true
            if s.shadowCount <= 0 then
                State.l3WaveTarget = math.max(State.l3WaveTarget, 25)
            end
        end
    end
    LogAlwaysSafe("StageGimmick: Level3 endgame shadow rush armed (mag=%d/%d, phase=%s)", magAmount, reqMag, State.l3Phase)
    return true
end

local function TickLevel3ShadowGimmick(gi)
    if not Ctx.SafeIsValid(gi) then return end
    local s = M.GetSettings()
    local curLvl = tonumber(gi.CurrentLevel) or 0
    local gs = Ctx.GetGameState()
    if not Ctx.SafeIsValid(gs) then return end

    -- Case 1: On Level 3 (수국의 골목) with enShadow == 0 (OFF) -> suppress native Level3_Alley_C timer so Siren never fires!
    if curLvl == 6 then
        if tonumber(s.enShadow) == 0 then
            if not Ctx.SafeIsValid(State.l3ActorRef) then
                pcall(function() State.l3ActorRef = FindFirstOf("Level3_Alley_C") end)
            end
            if Ctx.SafeIsValid(State.l3ActorRef) then
                pcall(function()
                    if State.l3ActorRef.Timer_ShadowSpawnInterval ~= nil then
                        State.l3ActorRef.Timer_ShadowSpawnInterval = 0.0
                    end
                end)
            end
        end
        return
    end

    -- Case 2: Non-Level-3 stages when enShadow ~= 2 -> ensure cleanly stopped
    if tonumber(s.enShadow) ~= 2 then
        if State.l3Phase ~= "idle" or #State.l3WaveShadows > 0 then
            DespawnLevel3WaveShadows(gs, false)
            SetMapGimicScalarSynced(gs, 0.0)
            ResetLevel3ShadowState()
        end
        return
    end

    local now = os.clock()
    local dt = (State.l3LastTickAt > 0) and (now - State.l3LastTickAt) or 0.0
    if dt < 0.0 then dt = 0.0 elseif dt > 1.0 then dt = 1.0 end
    State.l3LastTickAt = now

    -- Smooth 3.0s MPC MapGimic ramp (matches vanilla Level3_Alley_C AndonEmissive CurveFloat_0 0->1 over 3s)
    if math.abs(State.l3MapGimicCur - State.l3MapGimicTarget) > 0.005 and dt > 0.0 then
        local step = dt / 3.0
        if State.l3MapGimicCur < State.l3MapGimicTarget then
            State.l3MapGimicCur = math.min(State.l3MapGimicTarget, State.l3MapGimicCur + step)
        else
            State.l3MapGimicCur = math.max(State.l3MapGimicTarget, State.l3MapGimicCur - step)
        end
        SetMapGimicScalarSynced(gs, State.l3MapGimicCur)
    end

    local isGoal = false
    local isStopped = false
    local stageTimer = 0.0
    local magAmount = 0
    local em = nil
    pcall(function()
        isGoal = (gs.IsGoal == true)
        isStopped = (gs.IsStoppingTime == true)
        stageTimer = tonumber(gs.StageTimer) or 0.0
        magAmount = tonumber(gs.MagatamaAmounts) or 0
        em = gs.EnemyManagerRef
    end)
    if not Ctx.SafeIsValid(em) then em = FindFirstOf("BP_EnemyManager_C") end
    if isGoal then
        if State.l3Phase ~= "idle" then
            DespawnLevel3WaveShadows(gs, false)
            SetMapGimicScalarSynced(gs, 0.0)
            ResetLevel3ShadowState()
        end
        return
    end

    -- Arm timer once map has generated and stage gameplay is live
    if State.l3Phase == "idle" then
        if not Ctx.SafeIsValid(em) then return end
        if stageTimer < 0.5 and magAmount <= 0 then return end
        if #CollectAlivePlayerLocs(gi) == 0 then return end
        local tiles = CollectCorridorTiles(gs)
        if #tiles == 0 then return end
        -- Do NOT cache SoundWave handles across 60s UE5 GC; PlayGlobal2DSound loads them fresh on wave start/end!
        State.l3Interval = PickLevel3ShadowInterval(gi)
        State.l3Countdown = 0.0
        State.l3Phase = "countdown"
        LogAlwaysSafe("StageGimmick: Level3 timed shadow cycle armed (lvl=%d, nextSiren=%.0fs)", curLvl, State.l3Interval)
        return
    end

    if isStopped then return end -- Pause during Glass Clock time stop (matches vanilla BP_EnemyManager @11441)

    local diff = 1
    pcall(function() diff = tonumber(gi.CurrentDificulty) or 1 end)
    local reqMag = (diff == 0) and 3 or 5

    if State.l3Phase == "countdown" then
        State.l3Countdown = State.l3Countdown + dt
        if (not State.l3PrewarmedStart) and ((State.l3Interval - State.l3Countdown) <= 4.0) then
            State.l3PrewarmedStart = true
            PrewarmGuestSoundAsset(SFX_L3_SIREN_PATH, "sfxSirenObj", nil)
        end
        if State.l3Countdown >= State.l3Interval then
            -- Start Wave! Exact vanilla Level3_Alley_C SC2_ShadowGimickStart: Siren + MapGimic 0->1 + 10/25 Shadows
            local isEndgame = (diff ~= 0) and (magAmount >= reqMag)
            local target = (s.shadowCount > 0) and s.shadowCount or (isEndgame and 25 or 10)
            State.l3Phase = "spawning"
            State.l3WaveTarget = target
            State.l3WaveSpawned = 0
            State.l3WaveEndgame = isEndgame
            State.l3NextSpawnWait = 0.0
            State.l3PrewarmedStart = false
            State.l3PrewarmedEnd = false
            State.l3MapGimicTarget = 1.0
            local played = PlayGlobal2DSound(gs, SFX_L3_SIREN_PATH, "sfxSirenObj")
            LogAlwaysSafe("StageGimmick: Level3 Shadow wave START (lvl=%d, siren=%s, target=%d, endgame=%s)",
                curLvl, tostring(played), target, tostring(isEndgame))
            Ctx.Notify(T("[수국의 골목 기믹] 경고음 발동! 불결한 인간 출현 시작 (최대 %d마리)", target), 0)
        end
    elseif State.l3Phase == "spawning" then
        State.l3NextSpawnWait = State.l3NextSpawnWait - dt
        if State.l3NextSpawnWait <= 0.0 then
            local playerLocs = CollectAlivePlayerLocs(gi)
            if #playerLocs == 0 then return end
            local anchor = playerLocs[math.random(1, #playerLocs)]
            local sh = SpawnOneLevel3Shadow(em, gs, anchor)
            if sh then
                State.l3WaveSpawned = State.l3WaveSpawned + 1
            else
                -- Corridor lookup temporarily failed; retry shortly without skipping count
                State.l3NextSpawnWait = 2.0
                return
            end
            if State.l3WaveSpawned >= State.l3WaveTarget then
                local isEndgameNow = State.l3WaveEndgame or ((diff ~= 0) and (magAmount >= reqMag))
                if isEndgameNow then
                    State.l3Phase = "endgame_done"
                    LogAlwaysSafe("StageGimmick: Level3 endgame Shadow wave full (%d spawned; staying active)", State.l3WaveSpawned)
                else
                    State.l3Phase = "post_wait"
                    State.l3PostTimer = 0.0
                    State.l3PrewarmedEnd = false
                    LogAlwaysSafe("StageGimmick: Level3 Shadow wave all spawned (%d); despawn in 10s", State.l3WaveSpawned)
                end
            else
                -- Exact vanilla BP_EnemyManager @13327: RandomFloatInRange(8.0, 15.0)
                State.l3NextSpawnWait = 8.0 + math.random() * 7.0
            end
        end
    elseif State.l3Phase == "post_wait" then
        State.l3PostTimer = State.l3PostTimer + dt
        if (not State.l3PrewarmedEnd) and (State.l3PostTimer >= 5.0) then
            State.l3PrewarmedEnd = true
            PrewarmGuestSoundAsset(SFX_L3_END_PATH, "sfxElecDownObj", nil)
        end
        if State.l3PostTimer >= 10.0 then
            local despawned = DespawnLevel3WaveShadows(gs, true)
            State.l3Interval = PickLevel3ShadowInterval(gi)
            State.l3Countdown = 0.0
            State.l3PrewarmedStart = false
            State.l3PrewarmedEnd = false
            State.l3Phase = "countdown"
            LogAlwaysSafe("StageGimmick: Level3 Shadow wave END (Electoro_Down, despawned=%d, nextSiren=%.0fs)",
                despawned, State.l3Interval)
        end
    end
end

-- =============================================================================
-- 5c. Level 4 (영혼이 머무는 곳) Exact Darkness SAN & Damage Engine
--     Exact 1:1 port of vanilla Level4_Reibyou_C:CheckGhost + PlayerState:CheckSAN:
--       - Trigger: activates per-player once leaving start room (>=420cm or Magatama>=1)
--       - Grace: 1.5s continuous darkness (Timer_GhostStart) before damage & SAN start
--       - Darkness check: NOT IsUsingLight, NOT (IsUsingSoulLight & Souls>0),
--         NOT IsInHotaruya, NOT IsOverlapActiveKekkai, NOT IsStoppingTime,
--         NOT Muteki_Temp, NOT Hiding/Binded (PlayerMobility 5/6), NOT Dead/15s post-death grace
--       - Effects while dark:
--           1) Sets PlayerState.Level4_DarkSANEffect = true (Host directly; Vanilla Guests
--              via SC2NetLibrary:SC2_SetBoolByName -> drives each client's native 60fps
--              CheckSAN, SANBar HUD, Sigure_Arms_SAN, SANSound, BindPlayer Confusion & Enemy alert!)
--           2) Deals exact vanilla darkness damage every 1.0s (EnumDamageType::NewEnumerator5):
--              Easy=0.5 / Normal=0.5 / Hard=1.0 / Flower=2.0 (KeepHealth1=false, silent/no red flash)
--           3) Plays & fades in/out Level4_Ghost_Cue looping 2D whisper on Host
--       - enDarkSan == 0 on Level 4: suppresses vanilla Level4_Reibyou_C CheckGhost on Host & Guests
--         without interfering with BP_Level4_Ghost_C (which is controlled independently by enGhost)!
-- =============================================================================
local DarkSan = {}

function DarkSan.SetGuestBool(pc, targetObj, propName, val, optEpoch)
    if not IsActorAlive(pc) or not Ctx.SafeIsValid(targetObj) then return false end
    local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
    if not Ctx.SafeIsValid(netLib) then return false end
    local tRef = targetObj
    local vStr = val and "true" or "false"
    return EnqueueGuestRpc(pc, function(qpc)
        if not Ctx.SafeIsValid(tRef) then return end
        pcall(function()
            qpc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { tRef }, { propName, vStr })
        end)
    end, optEpoch or State.levelEpoch, 1)
end

function DarkSan.StopLocalSound(fadeSec)
    local sc = State.darkSanSoundComp
    State.darkSanSoundComp = nil
    if Ctx.SafeIsValid(sc) then
        pcall(function()
            if (fadeSec or 0) > 0.05 and sc.FadeOut then
                sc:FadeOut(fadeSec, 0.0, 0)
            elseif sc.Stop then
                sc:Stop()
            end
        end)
    end
end

function DarkSan.StartLocalSound(gs)
    DarkSan.StopLocalSound(0.0)
    if not Ctx.SafeIsValid(gs) then return end
    local cue = LoadAssetCached(SFX_L4_GHOST_CUE, "sfxL4GhostCueObj", "SoundCue")
    if not Ctx.SafeIsValid(cue) then return end
    local gps = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    if not Ctx.SafeIsValid(gps) then return end
    pcall(function()
        local ac = gps:SpawnSound2D(gs, cue, 1.0, 1.0, 0.0, nil, false, true)
        if Ctx.SafeIsValid(ac) then
            State.darkSanSoundComp = ac
            if ac.FadeIn then ac:FadeIn(3.0, 1.0, 0.0, 0) end
        end
    end)
end

function DarkSan.ApplyLocalDamage(ps, dmg)
    if not Ctx.SafeIsValid(ps) then return end
    local preHP = nil
    pcall(function() preHP = tonumber(ps.Health) end)
    local zeroVec = { X = 0.0, Y = 0.0, Z = 0.0 }
    local okD = pcall(function()
        ps:AddDamage(dmg, 5, false, zeroVec, true, true, false, false)
    end)
    local afterHP = preHP
    pcall(function() afterHP = tonumber(ps.Health) end)
    if (not okD) or (preHP ~= nil and afterHP ~= nil and afterHP >= preHP - 0.001) then
        local mut = false
        pcall(function() mut = (ps.Muteki_Temp == true) end)
        if not mut then
            pcall(function()
                ps:AddDamage(dmg, 5, false, zeroVec, true, true, false, { false })
            end)
        end
    end
end

function DarkSan.Deactivate(pc, ps, isLocal, rec, immediateSoundStop)
    local wasActive = true
    if rec then
        rec.darkSince = nil
        wasActive = (rec.active == true)
        rec.active = false
    end
    if not wasActive then
        -- Defensive clear if Server still holds stale Level4_DarkSANEffect=true
        if Ctx.SafeIsValid(ps) then
            local stale = false
            pcall(function() stale = (ps.Level4_DarkSANEffect == true) end)
            if stale then
                if isLocal then
                    pcall(function() ps.Level4_DarkSANEffect = false end)
                elseif IsActorAlive(pc) then
                    pcall(function() ps.Level4_DarkSANEffect = false end)
                    DarkSan.SetGuestBool(pc, ps, "Level4_DarkSANEffect", false, -1)
                end
            end
        end
        return
    end
    if isLocal then
        if Ctx.SafeIsValid(ps) then
            pcall(function() if ps.Level4_DarkSANEffect ~= nil then ps.Level4_DarkSANEffect = false end end)
        end
        DarkSan.StopLocalSound(immediateSoundStop and 0.0 or 3.0)
    elseif IsActorAlive(pc) and Ctx.SafeIsValid(ps) then
        pcall(function() if ps.Level4_DarkSANEffect ~= nil then ps.Level4_DarkSANEffect = false end end)
        DarkSan.SetGuestBool(pc, ps, "Level4_DarkSANEffect", false, -1)
        -- Cleanly fade Guest's SANSound when no other SAN zone (Ghost/Bell) is active so SAN hum never lingers after lighting up!
        local otherSan = false
        pcall(function() otherSan = (ps.MapSANEffect == true) or (ps.InSANEffectiveZone == true) end)
        if not otherSan then
            local gp, sanComp = nil, nil
            pcall(function() gp = pc:K2_GetPawn() end)
            if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
            pcall(function() if Ctx.SafeIsValid(gp) then sanComp = gp.SANSound end end)
            if Ctx.SafeIsValid(sanComp) then
                local scRef = sanComp
                local fadeStr = immediateSoundStop and "0.1" or "1.2"
                EnqueueGuestRpc(pc, function(qpc)
                    if Ctx.SafeIsValid(scRef) then
                        pcall(function() qpc:ClientSC2Call(scRef, FName("FadeOut"), {}, { fadeStr, "0.0", "0" }) end)
                    end
                end, -1, 1, false)
            end
        end
    end
end

function DarkSan.SuppressLevel4Guest(pc, ps, l4, myEpoch)
    if not IsActorAlive(pc) or not Ctx.SafeIsValid(l4) then return end
    local l4Ref = l4
    DarkSan.SetGuestBool(pc, l4Ref, "PlayerDeadCounter", true, myEpoch)
    EnqueueGuestRpc(pc, function(qpc)
        if not Ctx.SafeIsValid(l4Ref) then return end
        pcall(function() qpc:ClientSC2Call(l4Ref, FName("GameOver"), {}, {}) end)
    end, myEpoch, 1)
    local ghostSnd = nil
    pcall(function() ghostSnd = l4.GhostSound end)
    if Ctx.SafeIsValid(ghostSnd) then
        local gsRef = ghostSnd
        EnqueueGuestRpc(pc, function(qpc)
            if Ctx.SafeIsValid(gsRef) then
                pcall(function() qpc:ClientSC2Call(gsRef, FName("FadeOut"), {}, { "0.3", "0.0", "0" }) end)
            end
        end, myEpoch, 1)
    end
    if Ctx.SafeIsValid(ps) then
        DarkSan.SetGuestBool(pc, ps, "Level4_DarkSANEffect", false, myEpoch)
    end
end

function DarkSan.Reset(gs)
    DarkSan.StopLocalSound(0.0)
    if Ctx.SafeIsValid(gs) then
        local pcs = FindAllOf("SC2PlayerController")
        if type(pcs) == "table" then
            for _, pc in ipairs(pcs) do
                if IsActorAlive(pc) then
                    local ps = nil
                    pcall(function() ps = pc.PlayerState end)
                    if Ctx.SafeIsValid(ps) then
                        local isLoc = false
                        pcall(function() isLoc = pc:IsLocalController() == true end)
                        if isLoc then
                            pcall(function() if ps.Level4_DarkSANEffect ~= nil then ps.Level4_DarkSANEffect = false end end)
                        else
                            local rec = State.darkSanByPs[ps:GetAddress()]
                            if rec and rec.active then
                                DarkSan.SetGuestBool(pc, ps, "Level4_DarkSANEffect", false)
                            end
                        end
                    end
                end
            end
        end
    end
    State.darkSanByPs = {}
    State.darkSanHidingPs = {}
    State.guestLightState = {}
    State.darkSanHotaruyaLocs = nil
    State.darkSanHotaruyaEpoch = -1
    State.darkSanHotaruyaRetryAt = 0
    State.darkSanStartLoc = nil
    State.darkSanStartEpoch = -1
    State.darkSanL4Actor = nil
    State.darkSanL4Epoch = -1
    State.darkSanL4HostStopped = false
    State.darkSanDiagLogged = false
end

function DarkSan.EnsureStartLoc(gs, myEpoch)
    if State.darkSanStartEpoch == myEpoch and State.darkSanStartLoc ~= nil then
        return State.darkSanStartLoc
    end
    local loc = nil
    pcall(function()
        local mgm = Ctx.SafeIsValid(gs) and gs.MapGenerateManagerRef or FindFirstOf("BP_MapGenerateManager_C")
        if Ctx.SafeIsValid(mgm) then
            local psActor = mgm["Player Start Actor"]
            if IsActorAlive(psActor) then
                loc = GetActorLocSafe(psActor)
            end
        end
    end)
    if loc then
        State.darkSanStartLoc = loc
        State.darkSanStartEpoch = myEpoch
    end
    return loc
end

DarkSan.PLAYER_LIGHT_NAMES = {
    Light_Lighter = true,
    HandLight = true,
    Light_Candle = true,
    Light_SoulLantern = true,
    HandLight_Prologue = true,
}

function DarkSan.ParamToStr(p)
    if p == nil then return "" end
    local v = p
    if type(p) == "userdata" then
        local okG, g = pcall(function() return p:get() end)
        if okG and g ~= nil then v = g end
    end
    if type(v) == "string" then return v end
    if type(v) == "userdata" then
        local okS, s = pcall(function() return v:ToString() end)
        if okS and type(s) == "string" then return s end
    end
    return tostring(v or "")
end

function DarkSan.ReadTextArgs(TextArgsP)
    local out = {}
    if TextArgsP == nil then return out end
    local arr = TextArgsP
    if type(TextArgsP) == "userdata" then
        local okG, g = pcall(function() return TextArgsP:get() end)
        if okG and g ~= nil then arr = g end
    end
    if type(arr) == "table" then
        for i = 1, #arr do out[i] = DarkSan.ParamToStr(arr[i]) end
    elseif type(arr) == "userdata" and arr.ForEach then
        pcall(function()
            arr:ForEach(function(_, elem)
                out[#out + 1] = DarkSan.ParamToStr(elem)
            end)
        end)
    end
    return out
end

function DarkSan.OnGuestLightEvent(pc, ps, lit, src)
    if (not IsActorAlive(pc)) or (not Ctx.SafeIsValid(ps)) then return end
    local psAddr = ps:GetAddress()
    State.guestLightState[psAddr] = { lit = (lit == true), at = os.clock(), src = src or "" }
    if lit == true then
        local rec = State.darkSanByPs[psAddr]
        if rec then
            DarkSan.Deactivate(pc, ps, false, rec, false)
        end
    end
end

function DarkSan.HandleServerSC2Call(selfP, TargetP, FunctionNameP, ObjectArgsP, TextArgsP)
    local pc = nil
    pcall(function() pc = selfP:get() end)
    if not IsActorAlive(pc) then return end
    local isLoc = false
    pcall(function() isLoc = (pc:IsLocalController() == true) end)
    if isLoc then return end
    local fnStr = DarkSan.ParamToStr(FunctionNameP)
    if fnStr ~= "SC2_SetPawnLights" then return end
    local ps = nil
    pcall(function() ps = pc.PlayerState end)
    if not Ctx.SafeIsValid(ps) then return end
    local args = DarkSan.ReadTextArgs(TextArgsP)
    local sawPlayerLight, anyLit = false, false
    local i = 1
    while i + 1 <= #args do
        local cname, cval = args[i], args[i + 1]
        if DarkSan.PLAYER_LIGHT_NAMES[cname] then
            sawPlayerLight = true
            local lv = cval:lower()
            if lv == "1" or lv == "true" then
                anyLit = true
                break
            end
        end
        i = i + 2
    end
    if sawPlayerLight then
        DarkSan.OnGuestLightEvent(pc, ps, anyLit, "SetPawnLights")
    end
end

function DarkSan.HandleServerSC2Item(selfP, KindP, TargetP, PlacedClassP, PlacedLocationP, ObjectArgsP, TextArgsP)
    local pc = nil
    pcall(function() pc = selfP:get() end)
    if not IsActorAlive(pc) then return end
    local isLoc = false
    pcall(function() isLoc = (pc:IsLocalController() == true) end)
    if isLoc then return end
    if DarkSan.ParamToStr(KindP) ~= "SyncVar" then return end
    local args = DarkSan.ReadTextArgs(TextArgsP)
    local varName = args[1] or ""
    if varName ~= "IsUsingLight" and varName ~= "IsUsingSoulLight" then return end
    local ps = nil
    pcall(function() ps = pc.PlayerState end)
    if not Ctx.SafeIsValid(ps) then
        pcall(function() ps = TargetP and TargetP:get() or nil end)
    end
    if not Ctx.SafeIsValid(ps) then return end
    local vLow = (args[2] or ""):lower()
    local isOn = (vLow == "true" or vLow == "1")
    DarkSan.OnGuestLightEvent(pc, ps, isOn, varName)
end

function DarkSan.IsPawnLightVisible(pawn)
    if not IsActorAlive(pawn) then return false end
    local lit = false
    pcall(function()
        for _, compName in ipairs({ "Light_Lighter", "HandLight", "Light_Candle", "Light_SoulLantern", "HandLight_Prologue" }) do
            local lc = pawn[compName]
            if Ctx.SafeIsValid(lc) then
                -- Check both IsVisible() AND raw bVisible (remote simulated proxies can have invisible 1st-person parents!)
                local vis = false
                if lc.IsVisible and lc:IsVisible() == true then
                    vis = true
                elseif lc.bVisible == true and lc.bHiddenInGame ~= true then
                    vis = true
                end
                if vis then
                    lit = true
                    return
                end
            end
        end
    end)
    return lit
end

function DarkSan.EnsureHotaruyaLocs(now, myEpoch)
    if State.darkSanHotaruyaEpoch == myEpoch and State.darkSanHotaruyaLocs ~= nil then
        if #State.darkSanHotaruyaLocs > 0 or now < (State.darkSanHotaruyaRetryAt or 0) then
            return State.darkSanHotaruyaLocs
        end
    end
    local locs = {}
    local all = FindAllOf("BP_Hotaruya_C")
    if type(all) == "table" then
        for _, h in ipairs(all) do
            if IsActorAlive(h) then
                local l = GetActorLocSafe(h)
                if l then locs[#locs + 1] = l end
            end
        end
    end
    State.darkSanHotaruyaLocs = locs
    State.darkSanHotaruyaEpoch = myEpoch
    State.darkSanHotaruyaRetryAt = (#locs == 0) and (now + 4.0) or (now + 999999.0)
    return locs
end

function DarkSan.Tick(gi)
    if not Ctx.SafeIsValid(gi) then return end
    local s = M.GetSettings()
    local mode = ClampInt(s.enDarkSan, 0, 2, 1)
    local curLvl = tonumber(gi.CurrentLevel) or 0
    local gs = Ctx.GetGameState()
    if not Ctx.SafeIsValid(gs) then return end
    local now = os.clock()
    local myEpoch = State.levelEpoch

    -- Case 1: Level 4 (영혼이 머무는 곳) native stage
    if curLvl == 7 then
        if mode ~= 0 then return end -- mode==1 (기본) or mode==2 (추가): let vanilla Level4_Reibyou_C handle Level 4 natively!
        if State.darkSanL4Epoch ~= myEpoch or (not IsActorAlive(State.darkSanL4Actor)) then
            State.darkSanL4Actor = nil
            pcall(function() State.darkSanL4Actor = FindFirstOf("Level4_Reibyou_C") end)
            State.darkSanL4Epoch = myEpoch
            State.darkSanL4HostStopped = false
        end
        local l4 = State.darkSanL4Actor
        if not IsActorAlive(l4) then return end
        local pcs = GetCachedPlayerControllers(2.0)
        for _, pc in ipairs(pcs) do
            if IsActorAlive(pc) then
                local ps, pawn = nil, nil
                pcall(function() ps = pc.PlayerState end)
                pcall(function() pawn = pc:K2_GetPawn() end)
                if not Ctx.SafeIsValid(pawn) then pcall(function() pawn = pc.Pawn end) end
                if Ctx.SafeIsValid(ps) then
                    local isLoc = false
                    pcall(function() isLoc = pc:IsLocalController() == true end)
                    local psAddr = ps:GetAddress()
                    local rec = State.darkSanByPs[psAddr]
                    if not rec then
                        rec = { spawnLoc = nil, leftStart = false, wasDead = false, l4OffEpoch = -1, l4OffAfterStart = false }
                        State.darkSanByPs[psAddr] = rec
                    end
                    local ploc = IsActorAlive(pawn) and GetActorLocSafe(pawn) or nil
                    if ploc and (now - (State.stageStartClock or 0)) >= 1.5 then
                        if not rec.spawnLoc then
                            rec.spawnLoc = ploc
                        elseif not rec.leftStart then
                            local dx = ploc.X - rec.spawnLoc.X
                            local dy = ploc.Y - rec.spawnLoc.Y
                            if (dx * dx + dy * dy) >= (420.0 * 420.0) then
                                rec.leftStart = true
                            end
                        end
                    end
                    local isDead = false
                    pcall(function() isDead = (ps.IsDead_waitingRevive == true) or (ps.IsDeadWaightTime == true) end)
                    if isLoc then
                        pcall(function()
                            if l4.PlayerDeadCounter ~= true then l4.PlayerDeadCounter = true end
                            if ps.Level4_DarkSANEffect == true then ps.Level4_DarkSANEffect = false end
                            if Ctx.SafeIsValid(l4.GhostSound) and l4.GhostSound.FadeOut then
                                l4.GhostSound:FadeOut(0.3, 0.0, 0)
                            end
                            if (not State.darkSanL4HostStopped) and (rec.leftStart or (now - (State.stageStartClock or 0)) >= 2.0) then
                                if rec.leftStart then State.darkSanL4HostStopped = true end
                                if l4.GameOver then l4:GameOver() end
                            end
                        end)
                    elseif Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
                        local ready = true
                        if Ctx.IsGuestReadyForStageRpcs then
                            local okR, resR = pcall(Ctx.IsGuestReadyForStageRpcs, pc)
                            ready = (not okR) or (resR == true)
                        end
                        if ready then
                            if rec.l4OffEpoch ~= myEpoch then
                                rec.l4OffEpoch = myEpoch
                                rec.l4OffAfterStart = false
                                DarkSan.SuppressLevel4Guest(pc, ps, l4, myEpoch)
                            elseif rec.leftStart and (not rec.l4OffAfterStart) then
                                rec.l4OffAfterStart = true
                                DarkSan.SuppressLevel4Guest(pc, ps, l4, myEpoch)
                            elseif rec.wasDead and (not isDead) then
                                local pcRef, psRef, l4Ref = pc, ps, l4
                                DelayOnGameThread(16000, function()
                                    if State.levelEpoch == myEpoch and IsActorAlive(pcRef) and IsActorAlive(l4Ref) then
                                        DarkSan.SuppressLevel4Guest(pcRef, psRef, l4Ref, myEpoch)
                                    end
                                end)
                            end
                        end
                    end
                    rec.wasDead = isDead
                end
            end
        end
        return
    end

    -- Case 2: Non-Level-4 stages when enDarkSan ~= 2 -> ensure cleanly off
    if mode ~= 2 then
        if next(State.darkSanByPs) ~= nil or Ctx.SafeIsValid(State.darkSanSoundComp) then
            DarkSan.Reset(gs)
        end
        return
    end

    -- Case 3: Non-Level-4 stages with enDarkSan == 2 (추가: 전 스테이지 소등 시 착란·데미지!)
    -- Strict post-StartLevel + 3.5s grace gate (NEVER fire during Marathon/stage loading!)
    if State.stageStartedEpoch ~= myEpoch or (now - (State.stageStartClock or 0)) < 3.5 then
        return
    end
    local isGoal, isTimeStopped = false, false
    pcall(function()
        isGoal = (gs.IsGoal == true)
        isTimeStopped = (gs.IsStoppingTime == true)
    end)

    local pcs = GetCachedPlayerControllers(2.0)
    if isGoal or isTimeStopped then
        for _, pc in ipairs(pcs) do
            if IsActorAlive(pc) then
                local ps = nil
                pcall(function() ps = pc.PlayerState end)
                if Ctx.SafeIsValid(ps) then
                    local rec = State.darkSanByPs[ps:GetAddress()]
                    if rec then
                        local isLoc = false
                        pcall(function() isLoc = pc:IsLocalController() == true end)
                        DarkSan.Deactivate(pc, ps, isLoc, rec, isGoal)
                    end
                end
            end
        end
        return
    end

    local diff = 1
    pcall(function() diff = tonumber(gi.CurrentDificulty) or 1 end)
    local darkDmg = (diff == 3) and 2.0 or ((diff == 2) and 1.0 or 0.5)
    local darkDmgStr = string.format("%.2f", darkDmg)
    local isMultiHost = Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost()
    local hotaruyaLocs = DarkSan.EnsureHotaruyaLocs(now, myEpoch)
    local startLoc = DarkSan.EnsureStartLoc(gs, myEpoch)
    local seen = {}

    for _, pc in ipairs(pcs) do
        if IsActorAlive(pc) then
            local isLoc = false
            pcall(function() isLoc = pc:IsLocalController() == true end)
            if isLoc or isMultiHost then
                local ready = isLoc
                if not ready then
                    if Ctx.IsGuestReadyForStageRpcs then
                        local okR, resR = pcall(Ctx.IsGuestReadyForStageRpcs, pc)
                        ready = (not okR) or (resR == true)
                    else
                        ready = true
                    end
                end
                local pawn, ps = nil, nil
                pcall(function() pawn = pc:K2_GetPawn() end)
                if not Ctx.SafeIsValid(pawn) then pcall(function() pawn = pc.Pawn end) end
                pcall(function() ps = pc.PlayerState end)
                if ready and IsActorAlive(pawn) and Ctx.SafeIsValid(ps) then
                    local pAddr = pawn:GetAddress()
                    local isSnail = false
                    if not State.nonCdoAddrs["P_" .. tostring(pAddr)] then
                        local fn = ""
                        pcall(function() fn = pawn:GetFullName() end)
                        if type(fn) == "string" and fn:find("Snail", 1, true) then
                            isSnail = true
                        else
                            State.nonCdoAddrs["P_" .. tostring(pAddr)] = true
                        end
                    end
                    local psAddr = ps:GetAddress()
                    seen[psAddr] = true
                    local rec = State.darkSanByPs[psAddr]
                    if not rec then
                        rec = {
                            spawnLoc = nil,
                            leftStart = false,
                            darkSince = nil,
                            active = false,
                            lastDmgAt = 0,
                            deadGraceUntil = 0,
                            wasDead = false,
                            everHadSouls = false,
                        }
                        State.darkSanByPs[psAddr] = rec
                    end

                    if isSnail then
                        DarkSan.Deactivate(pc, ps, isLoc, rec, false)
                    else
                        local isDead, inBase, muteki, inKekkai, inHotaruya = false, false, false, false, false
                        local usingLight, usingSoul, souls, hp, mob, isBinded, hasHidingBP = false, false, 0, 100.0, 0, false, false
                        pcall(function()
                            hp = tonumber(ps.Health)
                            if hp == nil then hp = 100.0 end
                            isDead = (ps.IsDead_waitingRevive == true)
                                or (ps.IsDeadWaightTime == true)
                                or ((tonumber(ps.Life) or 1) <= 0)
                                or (hp <= 0.1)
                            inBase = (ps.IsInBaseArea == true)
                            muteki = (ps.Muteki_Temp == true)
                            inKekkai = (ps.IsOverlapActiveKekkai == true)
                            inHotaruya = (ps.IsInHotaruya == true)
                            usingLight = (ps.IsUsingLight == true)
                            usingSoul = (ps.IsUsingSoulLight == true)
                            souls = tonumber(ps.Souls) or 0
                        end)
                        pcall(function()
                            mob = tonumber(pawn.PlayerMobility) or 0
                            isBinded = (pawn.IsBinded == true)
                            hasHidingBP = IsActorAlive(pawn.HidingBP)
                        end)

                        if (not usingLight) and (not usingSoul) and DarkSan.IsPawnLightVisible(pawn) then
                            usingLight = true
                        end
                        if (not isLoc) and (not usingLight) and (not usingSoul) then
                            local gl = State.guestLightState[psAddr]
                            if gl and gl.lit == true then
                                usingLight = true
                            end
                        end

                        if souls > 0 then rec.everHadSouls = true end
                        if isDead then
                            rec.wasDead = true
                            rec.deadGraceUntil = now + 15.0
                            State.darkSanHidingPs[psAddr] = nil
                        elseif rec.wasDead then
                            rec.wasDead = false
                            rec.deadGraceUntil = now + 15.0
                        end

                        local ploc = GetActorLocSafe(pawn)
                        -- True Start Room immunity: ps.IsInBaseArea is NET=False (never replicated from Guests!),
                        -- so check physical distance to BP_MapGenerateManager["Player Start Actor"] for every player!
                        local distStart = 99999.0
                        if ploc and startLoc then
                            local dx = ploc.X - startLoc.X
                            local dy = ploc.Y - startLoc.Y
                            local dz = math.abs(ploc.Z - startLoc.Z)
                            distStart = math.sqrt(dx * dx + dy * dy)
                            if distStart <= 950.0 and dz <= 250.0 then
                                inBase = true
                            elseif distStart >= 1050.0 then
                                rec.leftStart = true
                            end
                        elseif ploc and (not inBase) then
                            if not rec.spawnLoc then
                                rec.spawnLoc = ploc
                            elseif not rec.leftStart then
                                local dx = ploc.X - rec.spawnLoc.X
                                local dy = ploc.Y - rec.spawnLoc.Y
                                if (dx * dx + dy * dy) >= (550.0 * 550.0) then
                                    rec.leftStart = true
                                end
                            end
                        end

                        -- Auto-clear stale hiding cache if player moved >220cm away from the recorded HidePoint
                        local hideEntry = State.darkSanHidingPs[psAddr]
                        if type(hideEntry) == "table" and ploc then
                            local dx = ploc.X - hideEntry.X
                            local dy = ploc.Y - hideEntry.Y
                            local dz = ploc.Z - hideEntry.Z
                            if (dx * dx + dy * dy + dz * dz) > (220.0 * 220.0) then
                                State.darkSanHidingPs[psAddr] = nil
                                hideEntry = nil
                            end
                        end

                        if (not inHotaruya) and (not isLoc) and ploc and #hotaruyaLocs > 0 then
                            for _, hl in ipairs(hotaruyaLocs) do
                                local dx, dy, dz = ploc.X - hl.X, ploc.Y - hl.Y, ploc.Z - hl.Z
                                if (dx * dx + dy * dy + dz * dz) <= (580.0 * 580.0) then
                                    inHotaruya = true
                                    break
                                end
                            end
                        end

                        local isHidingOrBinded = (mob == 5) or (mob == 6) or isBinded or hasHidingBP or (hideEntry ~= nil)
                        -- Note: vanilla SC2 never SC2_SyncToServer's ps.Souls, so trust usingSoul directly on remote Guests!
                        local soulLit = usingSoul and ((not isLoc) or souls > 0)
                        local isDarkVulnerable = rec.leftStart
                            and (not isDead)
                            and (now >= (rec.deadGraceUntil or 0))
                            and (not inBase)
                            and (not muteki)
                            and (not inKekkai)
                            and (not inHotaruya)
                            and (not isHidingOrBinded)
                            and (not usingLight)
                            and (not soulLit)

                        if isDarkVulnerable then
                            if not rec.darkSince then
                                rec.darkSince = now
                            end
                            if (now - rec.darkSince) >= 1.5 then
                                if not rec.active then
                                    rec.active = true
                                    rec.lastDmgAt = now - 1.0
                                    if isLoc then
                                        pcall(function() ps.Level4_DarkSANEffect = true end)
                                        DarkSan.StartLocalSound(gs)
                                    else
                                        -- NEVER send SFX_L4_GHOST_CUE (Duration=10000s infinite looping SoundCue) via fire-and-forget
                                        -- Send2DSoundToGuestPC / PlaySound2D: Guests have no AudioComponent handle to FadeOut/Stop it
                                        -- when they turn their light back ON! Setting Level4_DarkSANEffect=true natively drives the
                                        -- Guest's own CheckSAN -> SANSound / SANBar / Sigure_Arms_SAN, which stops cleanly on false.
                                        DarkSan.SetGuestBool(pc, ps, "Level4_DarkSANEffect", true, myEpoch)
                                    end
                                    if not rec.diagLogged then
                                        rec.diagLogged = true
                                        LogAlwaysSafe("StageGimmick: Level4 DarkSAN active (lvl=%d, diff=%d, dmg=%.1f/s, local=%s, hp=%.1f, distStart=%.0f)",
                                            curLvl, diff, darkDmg, tostring(isLoc), hp, distStart)
                                    end
                                elseif isLoc then
                                    pcall(function()
                                        if ps.Level4_DarkSANEffect ~= true then ps.Level4_DarkSANEffect = true end
                                    end)
                                end

                                if (now - (rec.lastDmgAt or 0)) >= 0.98 then
                                    rec.lastDmgAt = now
                                    if isLoc then
                                        DarkSan.ApplyLocalDamage(ps, darkDmg)
                                    else
                                        local psRef = ps
                                        EnqueueGuestRpc(pc, function(qpc)
                                            if not Ctx.SafeIsValid(psRef) then return end
                                            pcall(function()
                                                -- WithoutDamageEffect_Screen=false so Guests ALWAYS see clear hurt feedback in darkness!
                                                qpc:ClientSC2Call(psRef, FName("AddDamage"), {}, {
                                                    darkDmgStr, "NewEnumerator5", "false", "(X=0.0,Y=0.0,Z=0.0)", "false", "true", "false"
                                                })
                                            end)
                                        end, myEpoch, 1, false)
                                    end
                                end
                            end
                        else
                            DarkSan.Deactivate(pc, ps, isLoc, rec, false)
                        end
                    end
                end
            end
        end
    end

    for addr in pairs(State.darkSanByPs) do
        if not seen[addr] then State.darkSanByPs[addr] = nil end
    end
end

-- =============================================================================
-- 5d. Custom Fog Gimmicks: Normal Distance/Volumetric Fog & Shinshi Mist Fog
--     Uses 100% official SC2 assets & UE5 replicated PostProcessVolume /
--     ExponentialHeightFog so both Host and unmodded Vanilla Guests see:
--       - Normal Fog: ExponentialHeightFog (volumetric) + PostprocessMaterial_DistanceFog
--       - Shinshi Fog: Level 6 PostprocessMaterial_ShadowOfShinsiMist (swirling mist)
--     Modes: 0=OFF, 1=Local Magatama Zone(s), 2=Map-Wide on Magatama (stacking),
--            3=Map-Wide from StartLevel (always on)
-- =============================================================================
local Fog = {}

function Fog.GetRec(kind)
    return (kind == "shinsi") and State.fogShinsi or State.fogNormal
end

function Fog.SetRec(kind, rec)
    if kind == "shinsi" then State.fogShinsi = rec else State.fogNormal = rec end
end

function Fog.GetSpec(kind)
    if kind == "shinsi" then
        return PP_SHINSI_MIST_PATH, "ppShinsiMistObj", 22.0,
            '(WeightedBlendables=(Array=((Weight=1.0,Object="/Game/Materials/PostProcess/PostprocessMaterial_ShadowOfShinsiMist.PostprocessMaterial_ShadowOfShinsiMist"))))'
    end
    return PP_DIST_FOG_PATH, "ppDistFogObj", 18.0,
        '(WeightedBlendables=(Array=((Weight=1.0,Object="/Game/Materials/PostProcess/PostprocessMaterial_DistanceFog.PostprocessMaterial_DistanceFog"))))'
end

function Fog.SyncPPVToGuest(pc, kind, rec, targetW, myEpoch)
    if (not IsActorAlive(pc)) or (not rec) or (not IsActorAlive(rec.ppv)) then return false end
    local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
    if not Ctx.SafeIsValid(netLib) then return false end
    local _, _, priority, settingsText = Fog.GetSpec(kind)
    local ppvRef = rec.ppv
    local matRef = rec.matObj
    local pcAddr = pc:GetAddress()
    local wClamped = math.max(0.0, math.min(1.0, tonumber(targetW) or 0.0))
    local wStr = string.format("%.2f", wClamped)
    local pStr = string.format("%.1f", priority)
    local firstTime = (rec.syncedPCs[pcAddr] ~= myEpoch)
    if firstTime then
        rec.syncedPCs[pcAddr] = myEpoch
        rec.guestW[pcAddr] = wClamped
        if Ctx.SafeIsValid(matRef) then
            EnqueueGuestRpc(pc, function(qpc)
                if Ctx.SafeIsValid(matRef) then
                    pcall(function() qpc:ClientSC2Call(nil, FName("SC2_SetBoolVar"), { matRef }, {}) end)
                end
            end, myEpoch, 2, false)
        end
        local pcRef = pc
        DelayOnGameThread(240, function()
            if State.levelEpoch ~= myEpoch or (not IsActorAlive(pcRef)) or (not IsActorAlive(ppvRef)) then return end
            EnqueueGuestRpc(pcRef, function(qpc)
                if not IsActorAlive(ppvRef) then return end
                pcall(function()
                    qpc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { ppvRef }, { "bUnbound", "true" })
                    qpc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { ppvRef }, { "bEnabled", "true" })
                    qpc:ClientSC2Call(netLib, FName("SC2_SetVarFromText"), { ppvRef }, { "Priority", pStr })
                    qpc:ClientSC2Call(netLib, FName("SC2_SetVarFromText"), { ppvRef }, { "Settings", settingsText })
                    qpc:ClientSC2Call(netLib, FName("SC2_SetVarFromText"), { ppvRef }, { "BlendWeight", wStr })
                end)
            end, myEpoch, 2, false)
        end)
        return true
    end
    local prevW = rec.guestW[pcAddr]
    if prevW == nil or math.abs(wClamped - prevW) >= 0.10 or (wClamped <= 0.01 and prevW > 0.01) or (wClamped >= 0.99 and prevW < 0.99) then
        rec.guestW[pcAddr] = wClamped
        EnqueueGuestRpc(pc, function(qpc)
            if IsActorAlive(ppvRef) then
                pcall(function() qpc:ClientSC2Call(netLib, FName("SC2_SetVarFromText"), { ppvRef }, { "BlendWeight", wStr }) end)
            end
        end, myEpoch, 1, false)
        return true
    end
    return false
end

function Fog.EnsurePPV(kind, gs, loc, initWeight, myEpoch)
    local rec = Fog.GetRec(kind)
    if rec and IsActorAlive(rec.ppv) then return rec end
    if not Ctx.SafeIsValid(gs) then return nil end

    local matPath, matCacheKey, priority, settingsText = Fog.GetSpec(kind)
    local matObj = LoadAssetCached(matPath, matCacheKey, "Material")
    local ppvCls = StaticFindObject("/Script/Engine.PostProcessVolume")
    local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    if (not Ctx.SafeIsValid(ppvCls)) or (not Ctx.SafeIsValid(gsStatics)) then return nil end

    local xf = {
        Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
        Translation = { X = (loc and loc.X) or 0.0, Y = (loc and loc.Y) or 0.0, Z = (loc and loc.Z) or 0.0 },
        Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
    }
    local mapOwner = GetMapLifetimeOwner(gs)
    local ppv = nil
    pcall(function()
        local def = gsStatics:BeginDeferredActorSpawnFromClass(gs, ppvCls, xf, 1, mapOwner, 0)
        if Ctx.SafeIsValid(def) then
            pcall(function()
                def.bReplicates = true
                def.bAlwaysRelevant = true
                def.bUnbound = true
                def.bEnabled = true
                def.Priority = priority
                def.BlendWeight = initWeight or 1.0
            end)
            ppv = gsStatics:FinishSpawningActor(def, xf, 0)
        end
    end)
    if not IsActorAlive(ppv) then return nil end
    local okAddr, pAddr = pcall(function() return ppv:GetAddress() end)
    if okAddr and pAddr then State.destroyedAddrs[pAddr] = nil end

    pcall(function()
        ppv.bUnbound = true
        ppv.bEnabled = true
        ppv.Priority = priority
        ppv.BlendWeight = initWeight or 1.0
    end)
    local appliedText = false
    pcall(function()
        local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
        if Ctx.SafeIsValid(netLib) and netLib.SC2_SetVarFromText then
            appliedText = (netLib:SC2_SetVarFromText(ppv, FName("Settings"), settingsText) == true)
        end
    end)
    if (not appliedText) and Ctx.SafeIsValid(matObj) then
        pcall(function()
            local bindObj = matObj
            if kind == "shinsi" then
                local kml = StaticFindObject("/Script/Engine.Default__KismetMaterialLibrary")
                if Ctx.SafeIsValid(kml) and kml.CreateDynamicMaterialInstance then
                    local mid = kml:CreateDynamicMaterialInstance(gs, matObj, FName("MID_ShinsiFog"), 0)
                    if Ctx.SafeIsValid(mid) then
                        pcall(function() mid:SetScalarParameterValue(FName("BlendWeight"), 1.0) end)
                        bindObj = mid
                    end
                end
            end
            ppv:AddOrUpdateBlendable(bindObj, 1.0)
        end)
    end

    rec = {
        ppv = ppv,
        matObj = matObj,
        isWide = false,
        weight = initWeight or 1.0,
        stack = 0,
        zones = {},
        hostW = initWeight or 1.0,
        guestW = {},
        syncedPCs = {},
    }
    Fog.SetRec(kind, rec)
    LogAlwaysSafe("StageGimmick: CustomFog[%s] PostProcessVolume spawned (prio=%.1f, initW=%.2f, textSet=%s, mat=%s)",
        kind, priority, initWeight or 1.0, tostring(appliedText), tostring(Ctx.SafeIsValid(matObj)))
    return rec
end

function Fog.SyncHeightFogToGuest(pc, hf, density, myEpoch)
    if (not IsActorAlive(pc)) or (not hf) or (not IsActorAlive(hf.actor)) or (not Ctx.SafeIsValid(hf.comp)) then return false end
    local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
    local actorRef, compRef = hf.actor, hf.comp
    local pcAddr = pc:GetAddress()
    local dClamped = math.max(0.0, math.min(0.25, tonumber(density) or 0.0))
    local dStr = string.format("%.4f", dClamped)
    local firstTime = (hf.syncedPCs[pcAddr] ~= myEpoch)
    if firstTime then
        hf.syncedPCs[pcAddr] = myEpoch
        hf.guestD[pcAddr] = dClamped
        local pcRef = pc
        DelayOnGameThread(220, function()
            if State.levelEpoch ~= myEpoch or (not IsActorAlive(pcRef)) or (not IsActorAlive(actorRef)) or (not Ctx.SafeIsValid(compRef)) then return end
            EnqueueGuestRpc(pcRef, function(qpc)
                if not IsActorAlive(actorRef) or not Ctx.SafeIsValid(compRef) then return end
                pcall(function()
                    if Ctx.SafeIsValid(netLib) then
                        qpc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { actorRef }, { "bEnabled", "true" })
                    end
                    qpc:ClientSC2Call(compRef, FName("SetFogDensity"), {}, { dStr })
                    qpc:ClientSC2Call(compRef, FName("SetFogMaxOpacity"), {}, { "0.94" })
                    qpc:ClientSC2Call(compRef, FName("SetStartDistance"), {}, { "50.0" })
                    qpc:ClientSC2Call(compRef, FName("SetFogInscatteringColor"), {}, { "(R=0.28,G=0.32,B=0.36,A=1.0)" })
                    qpc:ClientSC2Call(compRef, FName("SetVolumetricFog"), {}, { "true" })
                    qpc:ClientSC2Call(compRef, FName("SetVolumetricFogExtinctionScale"), {}, { "3.5" })
                    qpc:ClientSC2Call(compRef, FName("SetVolumetricFogDistance"), {}, { "2800.0" })
                end)
            end, myEpoch, 2, false)
        end)
        return true
    end
    local prevD = hf.guestD[pcAddr]
    if prevD == nil or math.abs(dClamped - prevD) >= 0.015 or (dClamped <= 0.001 and prevD > 0.001) then
        hf.guestD[pcAddr] = dClamped
        EnqueueGuestRpc(pc, function(qpc)
            if Ctx.SafeIsValid(compRef) then
                pcall(function() qpc:ClientSC2Call(compRef, FName("SetFogDensity"), {}, { dStr }) end)
            end
        end, myEpoch, 1, false)
        return true
    end
    return false
end

function Fog.EnsureHeightFog(gs, loc, initDensity, myEpoch)
    local hf = State.heightFog
    if hf and IsActorAlive(hf.actor) and Ctx.SafeIsValid(hf.comp) then return hf end
    if not Ctx.SafeIsValid(gs) then return nil end

    local existing = CountLiveActors("ExponentialHeightFog")
    local actor, comp, spawned = nil, nil, false
    local orig = nil
    if #existing > 0 then
        actor = existing[1]
        pcall(function() comp = actor.Component end)
        if IsActorAlive(actor) and Ctx.SafeIsValid(comp) then
            orig = {
                enabled = true,
                density = 0.02,
                maxOp = 1.0,
                startDist = 0.0,
                volFog = false,
                volExt = 1.0,
                volDist = 6000.0,
                color = { R = 0.0, G = 0.0, B = 0.0, A = 1.0 },
            }
            pcall(function()
                orig.enabled = (actor.bEnabled == true)
                orig.density = tonumber(comp.FogDensity) or 0.02
                orig.maxOp = tonumber(comp.FogMaxOpacity) or 1.0
                orig.startDist = tonumber(comp.StartDistance) or 0.0
                orig.volFog = (comp.bEnableVolumetricFog == true)
                orig.volExt = tonumber(comp.VolumetricFogExtinctionScale) or 1.0
                orig.volDist = tonumber(comp.VolumetricFogDistance) or 6000.0
                local c = comp.FogInscatteringLuminance
                if c then
                    orig.color = { R = tonumber(c.R) or 0.0, G = tonumber(c.G) or 0.0, B = tonumber(c.B) or 0.0, A = tonumber(c.A) or 1.0 }
                end
            end)
        end
    end

    if not IsActorAlive(actor) or not Ctx.SafeIsValid(comp) then
        local hfCls = StaticFindObject("/Script/Engine.ExponentialHeightFog")
        local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
        if (not Ctx.SafeIsValid(hfCls)) or (not Ctx.SafeIsValid(gsStatics)) then return nil end
        local xf = {
            Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
            Translation = { X = (loc and loc.X) or 0.0, Y = (loc and loc.Y) or 0.0, Z = (loc and loc.Z) or 0.0 },
            Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
        }
        local mapOwner = GetMapLifetimeOwner(gs)
        pcall(function()
            local def = gsStatics:BeginDeferredActorSpawnFromClass(gs, hfCls, xf, 1, mapOwner, 0)
            if Ctx.SafeIsValid(def) then
                pcall(function()
                    def.bReplicates = true
                    def.bAlwaysRelevant = true
                    def.bEnabled = true
                end)
                actor = gsStatics:FinishSpawningActor(def, xf, 0)
            end
        end)
        if IsActorAlive(actor) then
            local okAddr, hAddr = pcall(function() return actor:GetAddress() end)
            if okAddr and hAddr then State.destroyedAddrs[hAddr] = nil end
            pcall(function() comp = actor.Component end)
            spawned = true
        end
    end
    if not IsActorAlive(actor) or not Ctx.SafeIsValid(comp) then return nil end

    pcall(function()
        actor.bEnabled = true
        comp:SetFogDensity(initDensity or 0.08)
        comp:SetFogMaxOpacity(0.94)
        comp:SetStartDistance(50.0)
        comp:SetFogInscatteringColor({ R = 0.28, G = 0.32, B = 0.36, A = 1.0 })
        comp:SetVolumetricFog(true)
        comp:SetVolumetricFogExtinctionScale(3.5)
        comp:SetVolumetricFogDistance(2800.0)
    end)

    hf = {
        actor = actor,
        comp = comp,
        spawned = spawned,
        orig = orig,
        density = initDensity or 0.08,
        hostD = initDensity or 0.08,
        guestD = {},
        syncedPCs = {},
    }
    State.heightFog = hf
    LogAlwaysSafe("StageGimmick: CustomFog HeightFog ready (spawned=%s, initDensity=%.3f)", tostring(spawned), initDensity or 0.08)
    return hf
end

function Fog.ActivateMapWide(kind, gi, gs, loc, isStart, myEpoch)
    local rec = Fog.GetRec(kind)
    local nextStack = (rec and rec.stack or 0) + 1
    local targetW = isStart and 1.0 or math.min(1.0, 0.70 + (nextStack - 1) * 0.12)
    local targetD = isStart and 0.11 or math.min(0.16, 0.08 + (nextStack - 1) * 0.025)

    local wasActive = (rec ~= nil and IsActorAlive(rec.ppv))
    rec = Fog.EnsurePPV(kind, gs, loc, targetW, myEpoch)
    if not rec then return false end
    rec.isWide = true
    rec.stack = nextStack
    rec.weight = targetW
    rec.hostW = targetW
    pcall(function()
        rec.ppv.bEnabled = true
        rec.ppv.bUnbound = true
        rec.ppv.BlendWeight = targetW
    end)

    local hf = nil
    if kind == "normal" then
        hf = Fog.EnsureHeightFog(gs, loc, targetD, myEpoch)
        if hf then
            hf.density = targetD
            hf.hostD = targetD
            pcall(function()
                hf.actor.bEnabled = true
                hf.comp:SetFogDensity(targetD)
            end)
        end
    end

    if Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
        ForEachRemoteGuestPC(function(pc)
            Fog.SyncPPVToGuest(pc, kind, rec, targetW, myEpoch)
            if hf then Fog.SyncHeightFogToGuest(pc, hf, targetD, myEpoch) end
        end)
    end
    if not wasActive then
        PlayGlobal2DSound(gs, SFX_FOG_WIND_PATH, "sfxFogWindObj")
    end
    if kind == "shinsi" then
        Fog.UpdateShinsiKegare(gi, gs, myEpoch)
    end
    return true
end

function Fog.AddLocalZones(kind, gi, gs, baseLoc, rangeScale, count, myEpoch)
    if not baseLoc then return 0 end
    local rec = Fog.EnsurePPV(kind, gs, baseLoc, 0.0, myEpoch)
    if not rec then return 0 end
    local cnt = math.max(1, math.min(3, tonumber(count) or 1))
    local rad = 1400.0 * (tonumber(rangeScale) or 1.0)
    local wasEmpty = (#rec.zones == 0)
    for i = 1, cnt do
        local pLoc = OffsetLoc(baseLoc, i)
        if pLoc then
            rec.zones[#rec.zones + 1] = { X = pLoc.X or 0.0, Y = pLoc.Y or 0.0, Z = pLoc.Z or 0.0, rad = rad }
        end
    end
    if kind == "normal" then
        Fog.EnsureHeightFog(gs, baseLoc, 0.0, myEpoch)
    end
    if wasEmpty then
        PlayGlobal2DSound(gs, SFX_FOG_WIND_PATH, "sfxFogWindObj")
    end
    Fog.Tick(gi, gs, myEpoch)
    return cnt
end

function Fog.ComputeZoneWeight(zones, ploc)
    if (not ploc) or (not zones) or #zones == 0 then return 0.0 end
    local bestW = 0.0
    for _, z in ipairs(zones) do
        local dz = math.abs((ploc.Z or 0.0) - (z.Z or 0.0))
        if dz <= 380.0 then
            local dx = (ploc.X or 0.0) - (z.X or 0.0)
            local dy = (ploc.Y or 0.0) - (z.Y or 0.0)
            local d = math.sqrt(dx * dx + dy * dy)
            local rad = z.rad or 1400.0
            if d < rad then
                local inner = rad * 0.65
                local w = (d <= inner) and 1.0 or math.max(0.0, (rad - d) / math.max(1.0, rad - inner))
                if w > bestW then bestW = w end
            end
        end
    end
    return bestW
end

function Fog.ClearShinsiKegare(gi)
    local curLvl = Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or 0) or 0
    -- Native Level 6 (9) and Level 10 (13) own InKegare_AllMap natively; never clobber!
    if curLvl == 9 or curLvl == 13 then
        State.shinsiKegareLocal = false
        State.shinsiKegareGuests = {}
        return
    end
    if State.shinsiKegareLocal then
        State.shinsiKegareLocal = false
        local lp = GetLocalPawn(gi)
        if Ctx.SafeIsValid(lp) then
            pcall(function()
                local lps = lp.PlayerState
                if Ctx.SafeIsValid(lps) and lps.InKegare_AllMap ~= nil then
                    lps.InKegare_AllMap = false
                end
            end)
        end
    end
    for _, rec in pairs(State.shinsiKegareGuests) do
        if rec and rec.active and IsActorAlive(rec.pc) and Ctx.SafeIsValid(rec.ps) then
            GuestSync.SetGuestBool(rec.pc, rec.ps, "InKegare_AllMap", false, -1)
        end
    end
    State.shinsiKegareGuests = {}
end

function Fog.UpdateShinsiKegare(gi, gs, myEpoch)
    if not Ctx.SafeIsValid(gi) then return end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == 9 or curLvl == 13 then return end -- Vanilla Level 6 / Level 10 natively manages InKegare_AllMap

    local fs = State.fogShinsi
    local shinsiActive = (fs ~= nil and IsActorAlive(fs.ppv))
    local isGoal = false
    if Ctx.SafeIsValid(gs) then
        pcall(function() isGoal = (gs.IsGoal == true) end)
    end
    if (not shinsiActive) or isGoal then
        if State.shinsiKegareLocal or next(State.shinsiKegareGuests) ~= nil then
            Fog.ClearShinsiKegare(gi)
        end
        return
    end

    -- 1) Host (Local Player): drive native PlayerState.InKegare_AllMap (identical to vanilla Level 6 Shinshi Mist!)
    local lp = GetLocalPawn(gi)
    local lps = nil
    if Ctx.SafeIsValid(lp) then pcall(function() lps = lp.PlayerState end) end
    local wantHost = false
    if IsActorAlive(lp) and Ctx.SafeIsValid(lps) then
        local pfn, isDead, isPGoal = "", false, false
        pcall(function() pfn = lp:GetFullName() end)
        pcall(function()
            isDead = (lps.IsDead == true) or (lps.IsDead_waitingRevive == true) or (lps.IsDeadWaightTime == true)
            isPGoal = (lps.IsGoal == true)
        end)
        if (not isDead) and (not isPGoal) and type(pfn) == "string" and (not pfn:find("Snail", 1, true)) then
            local hostW = fs.isWide and (fs.weight or 1.0) or Fog.ComputeZoneWeight(fs.zones, GetActorLocSafe(lp))
            if hostW >= 0.25 then wantHost = true end
        end
    end
    if wantHost then
        pcall(function()
            if lps.InKegare_AllMap ~= true then lps.InKegare_AllMap = true end
        end)
        State.shinsiKegareLocal = true
    elseif State.shinsiKegareLocal then
        State.shinsiKegareLocal = false
        if Ctx.SafeIsValid(lps) then
            pcall(function()
                if lps.InKegare_AllMap ~= nil then lps.InKegare_AllMap = false end
            end)
        end
    end

    -- 2) Remote Ready Vanilla Guests: drive InKegare_AllMap via SC2_SetBoolByName!
    if Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
        local seen = {}
        local pcs = GetCachedPlayerControllers(2.5)
        if type(pcs) == "table" then
            for _, pc in ipairs(pcs) do
                if GuestSync.IsPcReady(pc) then
                    local gp, gps = nil, nil
                    pcall(function() gp = pc:K2_GetPawn() end)
                    if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
                    pcall(function() gps = pc.PlayerState end)
                    if Ctx.SafeIsValid(gps) then
                        local psAddr = gps:GetAddress()
                        seen[psAddr] = true
                        local wantGuest = false
                        if IsActorAlive(gp) then
                            local gfn, gDead, gGoal = "", false, false
                            pcall(function() gfn = gp:GetFullName() end)
                            pcall(function()
                                gDead = (gps.IsDead == true) or (gps.IsDead_waitingRevive == true) or (gps.IsDeadWaightTime == true)
                                gGoal = (gps.IsGoal == true)
                            end)
                            if (not gDead) and (not gGoal) and type(gfn) == "string" and (not gfn:find("Snail", 1, true)) then
                                local gW = fs.isWide and (fs.weight or 1.0) or Fog.ComputeZoneWeight(fs.zones, GetActorLocSafe(gp))
                                if gW >= 0.25 then wantGuest = true end
                            end
                        end
                        local rec = State.shinsiKegareGuests[psAddr]
                        if wantGuest then
                            if (not rec) or (not rec.active) then
                                GuestSync.SetGuestBool(pc, gps, "InKegare_AllMap", true, myEpoch)
                                State.shinsiKegareGuests[psAddr] = { pc = pc, ps = gps, active = true }
                            else
                                rec.pc, rec.ps = pc, gps
                            end
                        elseif rec and rec.active then
                            GuestSync.SetGuestBool(pc, gps, "InKegare_AllMap", false, myEpoch)
                            State.shinsiKegareGuests[psAddr] = nil
                        end
                    end
                end
            end
        end
        for psAddr in pairs(State.shinsiKegareGuests) do
            if not seen[psAddr] then State.shinsiKegareGuests[psAddr] = nil end
        end
    end
end

function Fog.Tick(gi, gs, myEpoch)
    local fn = State.fogNormal
    local fs = State.fogShinsi
    if (not fn) and (not fs) then
        if State.shinsiKegareLocal or next(State.shinsiKegareGuests) ~= nil then
            Fog.ClearShinsiKegare(gi)
        end
        return
    end
    local hf = State.heightFog
    local lp = GetLocalPawn(gi)
    local lpLoc = IsActorAlive(lp) and GetActorLocSafe(lp) or nil
    local isMultiHost = Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost()

    local function updateOne(kind, rec)
        if not rec or not IsActorAlive(rec.ppv) then return end
        local hostTarget = rec.isWide and (rec.weight or 1.0) or Fog.ComputeZoneWeight(rec.zones, lpLoc)
        if math.abs(hostTarget - (rec.hostW or -1.0)) >= 0.02 then
            rec.hostW = hostTarget
            pcall(function() rec.ppv.BlendWeight = hostTarget end)
        end
        if kind == "normal" and hf and IsActorAlive(hf.actor) and Ctx.SafeIsValid(hf.comp) then
            local baseD = rec.isWide and (hf.density or 0.11) or 0.11
            local hostD = rec.isWide and baseD or (baseD * hostTarget)
            if (not rec.isWide) and hf.orig and (not hf.spawned) then
                hostD = (hf.orig.density or 0.02) + (0.11 * hostTarget)
            end
            if math.abs(hostD - (hf.hostD or -1.0)) >= 0.004 then
                hf.hostD = hostD
                pcall(function() hf.comp:SetFogDensity(hostD) end)
            end
        end
        if isMultiHost then
            ForEachRemoteGuestPC(function(pc)
                local gTarget = rec.weight or 1.0
                if not rec.isWide then
                    local gp = nil
                    pcall(function() gp = pc:K2_GetPawn() end)
                    if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
                    local gLoc = IsActorAlive(gp) and GetActorLocSafe(gp) or nil
                    gTarget = Fog.ComputeZoneWeight(rec.zones, gLoc)
                end
                Fog.SyncPPVToGuest(pc, kind, rec, gTarget, myEpoch)
                if kind == "normal" and hf and IsActorAlive(hf.actor) and Ctx.SafeIsValid(hf.comp) then
                    local gD = rec.isWide and (hf.density or 0.11) or (0.11 * gTarget)
                    if (not rec.isWide) and hf.orig and (not hf.spawned) then
                        gD = (hf.orig.density or 0.02) + (0.11 * gTarget)
                    end
                    Fog.SyncHeightFogToGuest(pc, hf, gD, myEpoch)
                end
            end)
        end
    end

    updateOne("normal", fn)
    updateOne("shinsi", fs)
    Fog.UpdateShinsiKegare(gi, gs, myEpoch)
end

function Fog.SyncLateJoiner(pc, myEpoch)
    if not IsActorAlive(pc) then return nil end
    local parts = {}
    local gp = nil
    pcall(function() gp = pc:K2_GetPawn() end)
    if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
    local gLoc = IsActorAlive(gp) and GetActorLocSafe(gp) or nil

    for _, item in ipairs({ { "normal", State.fogNormal }, { "shinsi", State.fogShinsi } }) do
        local kind, rec = item[1], item[2]
        if rec and IsActorAlive(rec.ppv) then
            local w = rec.isWide and (rec.weight or 1.0) or Fog.ComputeZoneWeight(rec.zones, gLoc)
            Fog.SyncPPVToGuest(pc, kind, rec, w, myEpoch)
            if kind == "normal" and State.heightFog then
                local d = rec.isWide and (State.heightFog.density or 0.11) or (0.11 * w)
                Fog.SyncHeightFogToGuest(pc, State.heightFog, d, myEpoch)
            end
            if kind == "shinsi" and w >= 0.25 then
                local giNow = Ctx.GetGameInstance()
                local curLvl = Ctx.SafeIsValid(giNow) and (tonumber(giNow.CurrentLevel) or 0) or 0
                if curLvl ~= 9 and curLvl ~= 13 then
                    local gps = nil
                    pcall(function() gps = pc.PlayerState end)
                    if Ctx.SafeIsValid(gps) then
                        GuestSync.SetGuestBool(pc, gps, "InKegare_AllMap", true, myEpoch)
                        State.shinsiKegareGuests[gps:GetAddress()] = { pc = pc, ps = gps, active = true }
                    end
                end
            end
            parts[#parts + 1] = (kind == "shinsi") and "shinsiFog" or "customFog"
        end
    end
    return (#parts > 0) and table.concat(parts, ",") or nil
end

function Fog.Cleanup()
    Fog.ClearShinsiKegare(Ctx.GetGameInstance())
    local removed = 0
    local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
    for _, kind in ipairs({ "normal", "shinsi" }) do
        local rec = Fog.GetRec(kind)
        if rec and IsActorAlive(rec.ppv) then
            local ppvRef = rec.ppv
            pcall(function()
                ppvRef.BlendWeight = 0.0
                ppvRef.bEnabled = false
            end)
            if Ctx.SafeIsValid(netLib) then
                ForEachRemoteGuestPC(function(pc)
                    EnqueueGuestRpc(pc, function(qpc)
                        if IsActorAlive(ppvRef) then
                            pcall(function()
                                qpc:ClientSC2Call(netLib, FName("SC2_SetVarFromText"), { ppvRef }, { "BlendWeight", "0.0" })
                                qpc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { ppvRef }, { "bEnabled", "false" })
                            end)
                        end
                    end, -1, 2, false)
                end, true)
            end
            DestroyActorSafe(ppvRef)
            removed = removed + 1
        end
        Fog.SetRec(kind, nil)
    end

    local hf = State.heightFog
    if hf and IsActorAlive(hf.actor) then
        local actorRef, compRef = hf.actor, hf.comp
        if hf.spawned then
            pcall(function()
                actorRef.bEnabled = false
                if Ctx.SafeIsValid(compRef) then compRef:SetFogDensity(0.0) end
            end)
            ForEachRemoteGuestPC(function(pc)
                EnqueueGuestRpc(pc, function(qpc)
                    if IsActorAlive(actorRef) then
                        pcall(function()
                            if Ctx.SafeIsValid(netLib) then
                                qpc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { actorRef }, { "bEnabled", "false" })
                            end
                            if Ctx.SafeIsValid(compRef) then
                                qpc:ClientSC2Call(compRef, FName("SetFogDensity"), {}, { "0.0" })
                            end
                        end)
                    end
                end, -1, 2, false)
            end, true)
            DestroyActorSafe(actorRef)
            removed = removed + 1
        elseif hf.orig and Ctx.SafeIsValid(compRef) then
            local o = hf.orig
            pcall(function()
                actorRef.bEnabled = o.enabled
                compRef:SetFogDensity(o.density)
                compRef:SetFogMaxOpacity(o.maxOp)
                compRef:SetStartDistance(o.startDist)
                compRef:SetFogInscatteringColor(o.color)
                compRef:SetVolumetricFog(o.volFog)
                compRef:SetVolumetricFogExtinctionScale(o.volExt)
                compRef:SetVolumetricFogDistance(o.volDist)
            end)
            local dStr = string.format("%.5f", o.density or 0.02)
            local opStr = string.format("%.3f", o.maxOp or 1.0)
            local sdStr = string.format("%.1f", o.startDist or 0.0)
            local colStr = string.format("(R=%.3f,G=%.3f,B=%.3f,A=%.3f)", o.color.R or 0, o.color.G or 0, o.color.B or 0, o.color.A or 1)
            local vfStr = o.volFog and "true" or "false"
            local veStr = string.format("%.3f", o.volExt or 1.0)
            local vdStr = string.format("%.1f", o.volDist or 6000.0)
            local enStr = o.enabled and "true" or "false"
            ForEachRemoteGuestPC(function(pc)
                EnqueueGuestRpc(pc, function(qpc)
                    if IsActorAlive(actorRef) and Ctx.SafeIsValid(compRef) then
                        pcall(function()
                            if Ctx.SafeIsValid(netLib) then
                                qpc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { actorRef }, { "bEnabled", enStr })
                            end
                            qpc:ClientSC2Call(compRef, FName("SetFogDensity"), {}, { dStr })
                            qpc:ClientSC2Call(compRef, FName("SetFogMaxOpacity"), {}, { opStr })
                            qpc:ClientSC2Call(compRef, FName("SetStartDistance"), {}, { sdStr })
                            qpc:ClientSC2Call(compRef, FName("SetFogInscatteringColor"), {}, { colStr })
                            qpc:ClientSC2Call(compRef, FName("SetVolumetricFog"), {}, { vfStr })
                            qpc:ClientSC2Call(compRef, FName("SetVolumetricFogExtinctionScale"), {}, { veStr })
                            qpc:ClientSC2Call(compRef, FName("SetVolumetricFogDistance"), {}, { vdStr })
                        end)
                    end
                end, -1, 2, false)
            end, true)
        end
    end
    State.heightFog = nil
    State.ppDistFogObj = nil
    State.ppShinsiMistObj = nil
    State.sfxFogWindObj = nil
    return removed
end

local function CollectFloorTiles(gs)
    local out = CollectCorridorTiles(gs)
    if not Ctx.SafeIsValid(gs) then return out end
    pcall(function()
        local mgm = gs.MapGenerateManagerRef
        if not Ctx.SafeIsValid(mgm) then mgm = FindFirstOf("BP_MapGenerateManager_C") end
        if not Ctx.SafeIsValid(mgm) then return end
        local arr = mgm.RoomTileLocation_WarpTarget
        if not arr then return end
        local function pushVec(v)
            if v and v.X ~= nil then
                out[#out + 1] = { X = tonumber(v.X) or 0, Y = tonumber(v.Y) or 0, Z = tonumber(v.Z) or 0 }
            end
        end
        arr:ForEach(function(_, elem)
            local v = nil
            pcall(function() v = elem:get() end)
            pushVec(v or elem)
        end)
        if #out == 0 then
            local n = CountTArraySafe(arr)
            for i = 1, n do
                local okV, v = pcall(function() return arr[i] end)
                if okV and v then pushVec(v) end
            end
        end
    end)
    return out
end

local function HasRemoteGuests(gi)
    if not Ctx or not Ctx.SafeIsValid(gi) then return false end
    if not Ctx.IsMultiplayer(gi) or not Ctx.IsRoomHost() then return false end
    local found = false
    ForEachRemoteGuestPC(function() found = true end)
    return found
end

-- Spawns ONE visible, non-replicated StaticMeshActor (bHidden=false!) to own all decor HISMs.
-- CRITICAL: GameState_ShadowCorridor2 (AInfo) has bHidden=True by default in UE5 C++, so any
-- component attached directly to GameState is NEVER rendered by the scene proxy!
local function GetVisibleDecorHostActor(gs)
    if IsActorAlive(State.decorHostActor) then
        return State.decorHostActor
    end
    State.decorHostActor = nil
    if not Ctx.SafeIsValid(gs) then return nil end
    local smCls = StaticFindObject("/Script/Engine.StaticMeshActor")
    local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    if not Ctx.SafeIsValid(smCls) or not Ctx.SafeIsValid(gsStatics) then return nil end
    local idXf = {
        Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
        Translation = { X = 0.0, Y = 0.0, Z = 0.0 },
        Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
    }
    local host = nil
    pcall(function()
        local mapOwner = GetMapLifetimeOwner(gs)
        local def = gsStatics:BeginDeferredActorSpawnFromClass(gs, smCls, idXf, 1, mapOwner, 0)
        if Ctx.SafeIsValid(def) then
            pcall(function() def:SetReplicates(false) end)
            pcall(function() def:SetActorEnableCollision(false) end)
            pcall(function() def:SetActorHiddenInGame(false) end)
            host = gsStatics:FinishSpawningActor(def, idXf, 0)
        end
        if Ctx.SafeIsValid(host) then
            pcall(function() host:SetMobility(2) end)
            pcall(function() host:SetActorEnableCollision(false) end)
            pcall(function() host:SetActorHiddenInGame(false) end)
            local smc = host.StaticMeshComponent
            if Ctx.SafeIsValid(smc) then
                pcall(function() smc:SetMobility(2) end)
                pcall(function() smc:SetCollisionEnabled(0) end)
                pcall(function() smc:SetStaticMesh(nil) end)
            end
        end
    end)
    if Ctx.SafeIsValid(host) then
        State.decorHostActor = host
        return host
    end
    -- Fallback: BP_MapGenerateManager_C also has bHidden=False
    local mgm = nil
    pcall(function() mgm = gs.MapGenerateManagerRef end)
    if not Ctx.SafeIsValid(mgm) then mgm = FindFirstOf("BP_MapGenerateManager_C") end
    return Ctx.SafeIsValid(mgm) and mgm or nil
end

local function RefreshDecorComponentBounds(comp, optBoundsScale, optStartCull, optEndCull)
    if not Ctx.SafeIsValid(comp) then return end
    local bScale = optBoundsScale or 3.5
    local sCull  = optStartCull or 0
    local eCull  = optEndCull or 0
    pcall(function()
        comp.bUseAttachParentBound = false
        comp.bNeverDistanceCull = (eCull <= 0)
        comp.bAllowCullDistanceVolume = false
        comp.bUseAsOccluder = false
        comp:SetCullDistance((eCull > 0) and eCull or 0.0)
        if comp.SetCullDistances then comp:SetCullDistances(sCull, eCull) end
        comp:SetBoundsScale(bScale)
    end)
end

-- Batched ISM instance insertion: probes AddInstances ONCE (caches support flag so we never pay
-- repeated throwing pcall + GetInstanceCount overhead), and uses hoisted AddInstance with zero closures!
local function FlushInstancesBatch(comp, batch)
    if (not Ctx.SafeIsValid(comp)) or (not batch) or #batch == 0 then return 0 end
    if State.addInstancesMode ~= false and comp.AddInstances then
        local beforeCnt = 0
        if State.addInstancesMode == nil then
            pcall(function() beforeCnt = tonumber(comp:GetInstanceCount()) or 0 end)
        end
        local okBatch = pcall(comp.AddInstances, comp, batch, false, true, false)
        if State.addInstancesMode == nil then
            local afterCnt = beforeCnt
            pcall(function() afterCnt = tonumber(comp:GetInstanceCount()) or beforeCnt end)
            if okBatch and afterCnt > beforeCnt then
                State.addInstancesMode = true
                return afterCnt - beforeCnt
            else
                State.addInstancesMode = false
            end
        elseif okBatch then
            return #batch
        end
    end
    local added = 0
    local addFn = comp.AddInstance
    local addWsFn = comp.AddInstanceWorldSpace
    if addFn then
        for i = 1, #batch do
            local okA, idxRes = pcall(addFn, comp, batch[i], true)
            if okA then
                if idxRes == nil and addWsFn then
                    pcall(addWsFn, comp, batch[i])
                end
                added = added + 1
            end
        end
    elseif addWsFn then
        for i = 1, #batch do
            if pcall(addWsFn, comp, batch[i]) then added = added + 1 end
        end
    end
    return added
end

local function CreateDecorHism(gs, mesh, optBoundsScale, optStartCull, optEndCull)
    if not Ctx.SafeIsValid(mesh) then return nil end
    local hostActor = GetVisibleDecorHostActor(gs)
    if not Ctx.SafeIsValid(hostActor) then return nil end
    -- Prefer UInstancedStaticMeshComponent (unified sector bounding box -> ZERO HISM per-cluster view-angle popping!)
    local ismCls = StaticFindObject("/Script/Engine.InstancedStaticMeshComponent")
    if not Ctx.SafeIsValid(ismCls) then
        ismCls = StaticFindObject("/Script/Engine.HierarchicalInstancedStaticMeshComponent")
    end
    if not Ctx.SafeIsValid(ismCls) then return nil end
    local idXf = {
        Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
        Translation = { X = 0.0, Y = 0.0, Z = 0.0 },
        Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
    }
    local hism = nil
    pcall(function()
        hism = hostActor:AddComponentByClass(ismCls, false, idXf, false)
        if Ctx.SafeIsValid(hism) then
            pcall(function() hism:SetMobility(2) end) -- Movable
            pcall(function() hism:SetCollisionEnabled(0) end) -- NoCollision
            pcall(function() hism:SetCastShadow(false) end)
            pcall(function() hism:SetStaticMesh(mesh) end)
            RefreshDecorComponentBounds(hism, optBoundsScale, optStartCull, optEndCull)
            pcall(function() hism:SetVisibility(true, true) end)
            pcall(function() hism:SetHiddenInGame(false, true) end)
        end
    end)
    return Ctx.SafeIsValid(hism) and hism or nil
end

local function DestroyDecorHism(hism)
    if not Ctx.SafeIsValid(hism) then return false end
    pcall(function() hism:ClearInstances() end)
    pcall(function() hism:SetVisibility(false, true) end)
    pcall(function() hism:SetHiddenInGame(true, true) end)
    pcall(function() hism:SetStaticMesh(nil) end)
    pcall(function() hism:K2_DestroyComponent(hism) end)
    return true
end

local function DestroyAllVineHisms()
    local cnt = 0
    State.wideVineStream = nil
    State.vineTileClaimed = {}
    for _, h in ipairs(State.vineHisms) do
        if DestroyDecorHism(h) then cnt = cnt + 1 end
    end
    State.vineHisms = {}
    State.vineFullMapSpawned = false
    return cnt
end

local function ClearGlassOverlayMaterials()
    local cnt = 0
    for _, h in ipairs(State.overlayMatHisms) do
        if Ctx.SafeIsValid(h) then
            pcall(function() h:SetOverlayMaterial(nil, false, 0) end)
            cnt = cnt + 1
        end
    end
    State.overlayMatHisms = {}
    return cnt
end

-- Builds a unit quaternion from Euler angles (degrees: pitch=Y, yaw=Z, roll=X) for ceiling & wall crystal orientations
local function MakeQuatFromEulerDeg(pitchDeg, yawDeg, rollDeg)
    local d2r = 0.017453292519943295 * 0.5
    local cp, sp = math.cos((pitchDeg or 0.0) * d2r), math.sin((pitchDeg or 0.0) * d2r)
    local cy, sy = math.cos((yawDeg or 0.0) * d2r), math.sin((yawDeg or 0.0) * d2r)
    local cr, sr = math.cos((rollDeg or 0.0) * d2r), math.sin((rollDeg or 0.0) * d2r)
    return {
        X = sr * cp * cy - cr * sp * sy,
        Y = cr * sp * cy + sr * cp * sy,
        Z = cr * cp * sy - sr * sp * cy,
        W = cr * cp * cy + sr * sp * sy,
    }
end

-- Rotates a direction vector (vx, vy, vz) by a quaternion q (ignoring scale & translation)
local function RotateVecByQuat(rot, vx, vy, vz)
    local qx = tonumber(rot and rot.X) or 0.0
    local qy = tonumber(rot and rot.Y) or 0.0
    local qz = tonumber(rot and rot.Z) or 0.0
    local qw = tonumber(rot and rot.W) or 1.0
    local cx1 = qy * vz - qz * vy
    local cy1 = qz * vx - qx * vz
    local cz1 = qx * vy - qy * vx
    local cx2 = qy * cz1 - qz * cy1
    local cy2 = qz * cx1 - qx * cz1
    local cz2 = qx * cy1 - qy * cx1
    return vx + 2.0 * (qw * cx1 + cx2),
           vy + 2.0 * (qw * cy1 + cy2),
           vz + 2.0 * (qw * cz1 + cz2)
end

local function TransformLocalPointByXf(xf, ox, oy, oz)
    local tx = tonumber(xf.Translation and xf.Translation.X) or 0.0
    local ty = tonumber(xf.Translation and xf.Translation.Y) or 0.0
    local tz = tonumber(xf.Translation and xf.Translation.Z) or 0.0
    local sx = tonumber(xf.Scale3D and xf.Scale3D.X) or 1.0
    local sy = tonumber(xf.Scale3D and xf.Scale3D.Y) or 1.0
    local sz = tonumber(xf.Scale3D and xf.Scale3D.Z) or 1.0
    local rx, ry, rz = RotateVecByQuat(xf.Rotation, ox * sx, oy * sy, oz * sz)
    return tx + rx, ty + ry, tz + rz, sx, sy, sz
end

-- Harvests 100% of every Floor, Wall, and Roof tile in the generated map directly from
-- BP_MapGenerateManager's TileHISMs (handles both Lua-table and TArray returns from UE4SS!).
local function CollectAllMapGeometry(gs)
    if State.mapGeoEpoch == State.levelEpoch and type(State.mapGeo) == "table" and #(State.mapGeo.floors or {}) > 0 then
        return State.mapGeo
    end
    local floors, walls, roofs, tileHisms = {}, {}, {}, {}
    local seenFloor, seenWall, seenRoof = {}, {}, {}
    local scannedComps, matchedComps = 0, 0
    local sampleW = 180.0
    local sampleMesh = "none"

    local skipAddrs = {}
    for _, h in ipairs(State.vineHisms) do
        if Ctx.SafeIsValid(h) then skipAddrs[h:GetAddress()] = true end
    end
    for _, list in pairs(State.glassFieldHisms) do
        for _, h in ipairs(list) do
            if Ctx.SafeIsValid(h) then skipAddrs[h:GetAddress()] = true end
        end
    end
    for _, list in pairs(State.mashFieldHisms) do
        for _, h in ipairs(list) do
            if Ctx.SafeIsValid(h) then skipAddrs[h:GetAddress()] = true end
        end
    end

    local floorOffXSum, floorOffYSum, floorOffCnt = 0.0, 0.0, 0
    local scannedAddr = {}
    local function scanHism(comp)
        if not Ctx.SafeIsValid(comp) then return end
        local addr = comp:GetAddress()
        if skipAddrs[addr] or scannedAddr[addr] then return end
        scannedAddr[addr] = true
        scannedComps = scannedComps + 1

        local mesh = nil
        local mName = ""
        pcall(function()
            mesh = comp.StaticMesh
            if Ctx.SafeIsValid(mesh) then mName = mesh:GetFullName() end
        end)
        if type(mName) ~= "string" or mName == "" then return end
        if sampleMesh == "none" then sampleMesh = mName end
        if mName:find("SphireHole", 1, true) or mName:find("Watter_Surface", 1, true)
            or mName:find("Hanabira", 1, true) or mName:find("Higanbana", 1, true)
            or mName:find("RomanCristal", 1, true) then
            return
        end

        local isFloor = (mName:find("Floor", 1, true) ~= nil)
        local isRoof  = (not isFloor) and (mName:find("Roof", 1, true) ~= nil)
        local isWall  = (not isFloor) and (not isRoof) and (mName:find("Wall", 1, true) ~= nil or mName:find("DoorWall", 1, true) ~= nil)
        if not (isFloor or isRoof or isWall) then return end

        local cnt = 0
        pcall(function() cnt = tonumber(comp:GetInstanceCount()) or 0 end)
        if cnt <= 0 then return end
        matchedComps = matchedComps + 1
        tileHisms[#tileHisms + 1] = comp

        local ox, oy, oz, ex, ey, ez = 0.0, 0.0, 0.0, 90.0, 90.0, 10.0
        pcall(function()
            local b = mesh:GetBounds()
            if b then
                if b.Origin then
                    ox = tonumber(b.Origin.X) or 0.0
                    oy = tonumber(b.Origin.Y) or 0.0
                    oz = tonumber(b.Origin.Z) or 0.0
                end
                if b.BoxExtent then
                    ex = math.abs(tonumber(b.BoxExtent.X) or 90.0)
                    ey = math.abs(tonumber(b.BoxExtent.Y) or 90.0)
                    ez = math.abs(tonumber(b.BoxExtent.Z) or 10.0)
                end
            end
        end)
        local defaultW = mName:find("230", 1, true) and 230.0 or 180.0
        local getXfFn = comp.GetInstanceTransform
        if not getXfFn then return end
        local outXf = {
            Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
            Translation = { X = 0.0, Y = 0.0, Z = 0.0 },
            Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
        }

        for idx = 0, cnt - 1 do
            local okCall, okT, maybeXf = pcall(getXfFn, comp, idx, outXf, true)
            local xf = (type(maybeXf) == "table" and maybeXf.Translation) and maybeXf or outXf
            if okCall and (okT == true) and xf and xf.Translation then
                local cx, cy, cz, sx, sy, sz = TransformLocalPointByXf(xf, ox, oy, oz)
                local tz = tonumber(xf.Translation.Z) or 0.0
                if cx == cx and cy == cy and tz == tz then
                    if isFloor then
                        local tileW = math.max(ex * 2.0 * math.abs(sx), ey * 2.0 * math.abs(sy))
                        if tileW < 140.0 or tileW > 280.0 then tileW = defaultW end
                        sampleW = tileW
                        local key = string.format("%d_%d_%d",
                            math.floor(cx / 90.0 + 0.5),
                            math.floor(cy / 90.0 + 0.5),
                            math.floor(tz / 100.0 + 0.5))
                        if not seenFloor[key] then
                            seenFloor[key] = true
                            local rawTx = tonumber(xf.Translation.X) or cx
                            local rawTy = tonumber(xf.Translation.Y) or cy
                            floorOffXSum = floorOffXSum + (cx - rawTx)
                            floorOffYSum = floorOffYSum + (cy - rawTy)
                            floorOffCnt = floorOffCnt + 1
                            floors[#floors + 1] = {
                                cx = cx, cy = cy, z = tz,
                                tx = rawTx, ty = rawTy,
                                cornerX = cx - tileW * 0.5,
                                cornerY = cy - tileW * 0.5,
                                tileW = tileW,
                            }
                        end
                    elseif isRoof then
                        local tileW = math.max(ex * 2.0 * math.abs(sx), ey * 2.0 * math.abs(sy))
                        if tileW < 140.0 or tileW > 280.0 then tileW = defaultW end
                        local key = string.format("%d_%d_%d",
                            math.floor(cx / 90.0 + 0.5),
                            math.floor(cy / 90.0 + 0.5),
                            math.floor(tz / 100.0 + 0.5))
                        if not seenRoof[key] then
                            seenRoof[key] = true
                            roofs[#roofs + 1] = { cx = cx, cy = cy, z = cz, tz = tz, tileW = tileW }
                        end
                    elseif isWall then
                        -- Local thin axis is wall normal; local wide axis is wall tangent
                        local lnx, lny, ltx, lty, wallW
                        if ex <= ey then
                            lnx, lny = 1.0, 0.0
                            ltx, lty = 0.0, 1.0
                            wallW = ey * 2.0 * math.abs(sy)
                        else
                            lnx, lny = 0.0, 1.0
                            ltx, lty = 1.0, 0.0
                            wallW = ex * 2.0 * math.abs(sx)
                        end
                        if wallW < 80.0 or wallW > 320.0 then wallW = defaultW end
                        local nx, ny = RotateVecByQuat(xf.Rotation, lnx, lny, 0.0)
                        local tx2, ty2 = RotateVecByQuat(xf.Rotation, ltx, lty, 0.0)
                        local nLen = math.sqrt(nx * nx + ny * ny)
                        if nLen > 0.001 then nx, ny = nx / nLen, ny / nLen else nx, ny = 1.0, 0.0 end
                        local tLen = math.sqrt(tx2 * tx2 + ty2 * ty2)
                        if tLen > 0.001 then tx2, ty2 = tx2 / tLen, ty2 / tLen else tx2, ty2 = 0.0, 1.0 end
                        local wallH = math.max(180.0, math.min(300.0, ez * 2.0 * math.abs(sz)))
                        local key = string.format("%d_%d_%d",
                            math.floor(cx / 60.0 + 0.5),
                            math.floor(cy / 60.0 + 0.5),
                            math.floor(tz / 100.0 + 0.5))
                        if not seenWall[key] then
                            seenWall[key] = true
                            walls[#walls + 1] = {
                                cx = cx, cy = cy, z = tz, cz = cz,
                                nx = nx, ny = ny, tx = tx2, ty = ty2,
                                w = wallW, h = wallH,
                            }
                        end
                    end
                end
            end
        end
    end

    local function scanActorHisims(actor)
        if not Ctx.SafeIsValid(actor) then return end
        local hismCls = StaticFindObject("/Script/Engine.HierarchicalInstancedStaticMeshComponent")
        if not Ctx.SafeIsValid(hismCls) then return end
        local okC, comps = pcall(function() return actor:K2_GetComponentsByClass(hismCls) end)
        if not okC or not comps then return end
        if type(comps) == "table" then
            for _, c in ipairs(comps) do
                if Ctx.SafeIsValid(c) then scanHism(c) end
            end
        else
            pcall(function()
                comps:ForEach(function(_, elem)
                    local c = nil
                    pcall(function() c = elem:get() end)
                    if Ctx.SafeIsValid(c) then scanHism(c) end
                end)
            end)
        end
    end

    -- Source 1: Global HISM hash-table scan (0.1ms in UE4SS, clean UObject array, never hits RemoteUnrealParam!)
    pcall(function()
        local allH = FindAllOf("HierarchicalInstancedStaticMeshComponent")
        if type(allH) == "table" then
            for _, c in ipairs(allH) do scanHism(c) end
        end
    end)

    -- Source 2: Fallback via SC2_GetTileInstanceHolder(mgm) / InstancedStaticMeshComponent if Source 1 yielded 0
    if #floors == 0 then
        local mgm = nil
        pcall(function() mgm = Ctx.SafeIsValid(gs) and gs.MapGenerateManagerRef or nil end)
        if not Ctx.SafeIsValid(mgm) then mgm = FindFirstOf("BP_MapGenerateManager_C") end
        if Ctx.SafeIsValid(mgm) then
            local holder = nil
            pcall(function()
                local mgLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2MapGenLibrary")
                if Ctx.SafeIsValid(mgLib) and mgLib.SC2_GetTileInstanceHolder then
                    holder = mgLib:SC2_GetTileInstanceHolder(mgm)
                end
            end)
            scanActorHisims(holder)
            if #floors == 0 then scanActorHisims(mgm) end
        end
    end
    if #floors == 0 then
        pcall(function()
            local allI = FindAllOf("InstancedStaticMeshComponent")
            if type(allI) == "table" then
                for _, c in ipairs(allI) do scanHism(c) end
            end
        end)
    end

    -- Source 3: Fallback to sparse CorridorTileLocation_Divided + RoomTileLocation_WarpTarget
    if #floors == 0 then
        for _, t in ipairs(CollectFloorTiles(gs)) do
            local cx = tonumber(t.X) or 0.0
            local cy = tonumber(t.Y) or 0.0
            local fz = tonumber(t.Z) or 0.0
            local key = string.format("%d_%d_%d",
                math.floor(cx / 90.0 + 0.5),
                math.floor(cy / 90.0 + 0.5),
                math.floor(fz / 100.0 + 0.5))
            if not seenFloor[key] then
                seenFloor[key] = true
                floors[#floors + 1] = {
                    cx = cx, cy = cy, z = fz,
                    cornerX = cx - 90.0, cornerY = cy - 90.0, tileW = 180.0,
                }
            end
        end
    end

    -- Build 2000cm 2D spatial hash grid ONCE so proximity streaming (Glass/Vines) & snapFloorZ are O(1) cell lookups!
    local GEO_CELL = 2000.0
    local grid = {}
    local function getGridCell(x, y)
        local gk = string.format("%d_%d", math.floor((x or 0.0) / GEO_CELL), math.floor((y or 0.0) / GEO_CELL))
        local c = grid[gk]
        if not c then
            c = { floors = {}, walls = {}, roofs = {} }
            grid[gk] = c
        end
        return c
    end
    local floorByTrans = {}
    for i = 1, #floors do
        local f = floors[i]
        local list = getGridCell(f.cx, f.cy).floors
        list[#list + 1] = { idx = i, t = f }
        if f.tx ~= nil and f.ty ~= nil then
            local tk = string.format("%d_%d_%d",
                math.floor(f.tx / 20.0 + 0.5),
                math.floor(f.ty / 20.0 + 0.5),
                math.floor((f.z or 0.0) / 100.0 + 0.5))
            if not floorByTrans[tk] then floorByTrans[tk] = f end
        end
    end
    for i = 1, #walls do
        local w = walls[i]
        local list = getGridCell(w.cx, w.cy).walls
        list[#list + 1] = { idx = i, w = w }
    end
    for i = 1, #roofs do
        local rf = roofs[i]
        local list = getGridCell(rf.cx, rf.cy).roofs
        list[#list + 1] = { idx = i, rf = rf }
    end

    local fOffX = (floorOffCnt > 0) and (floorOffXSum / floorOffCnt) or 0.0
    local fOffY = (floorOffCnt > 0) and (floorOffYSum / floorOffCnt) or 0.0
    local geo = {
        floors = floors, walls = walls, roofs = roofs, tileHisms = tileHisms,
        grid = grid, cellCm = GEO_CELL,
        floorByTrans = floorByTrans, floorOffX = fOffX, floorOffY = fOffY,
    }
    if #floors > 0 then
        State.mapGeo = geo
        State.mapGeoEpoch = State.levelEpoch
        LogAlwaysSafe("StageGimmick: Map geo harvested (floors=%d, walls=%d, roofs=%d, scanned=%d, matched=%d, tileW=%.0f, fOff=(%.0f,%.0f), sample=%s)",
            #floors, #walls, #roofs, scannedComps, matchedComps, sampleW, fOffX, fOffY, tostring(sampleMesh))
    end
    return geo
end

local function ResolveFloorZ(tiles, loc)
    if not loc then return 0.0 end
    local bestZ = tonumber(loc.Z) or 0.0
    if type(tiles) == "table" and #tiles > 0 then
        local bestD2 = 750.0 * 750.0
        for _, t in ipairs(tiles) do
            local d2 = DistSq2D(t, loc)
            if d2 < bestD2 then
                bestD2 = d2
                bestZ = tonumber(t.Z) or bestZ
            end
        end
    end
    return bestZ
end

local function ComputeMeshScaleForTarget(mesh, targetHalfExtent, minScale, maxScale, fallbackScale)
    local bx, by, bz = 0, 0, 0
    pcall(function()
        local b = mesh:GetBounds()
        if b and b.BoxExtent then
            bx = math.abs(tonumber(b.BoxExtent.X) or 0)
            by = math.abs(tonumber(b.BoxExtent.Y) or 0)
            bz = math.abs(tonumber(b.BoxExtent.Z) or 0)
        end
    end)
    local maxExt = math.max(bx, by, bz)
    local s = fallbackScale or 1.5
    if maxExt > 1.0 then
        s = targetHalfExtent / maxExt
    end
    s = math.max(minScale, math.min(maxScale, s))
    return s, bx, by, bz
end

-- Destroys a replicated StaticMeshActor cleanly on Host AND hides it immediately on all Vanilla Guests
-- (including transitioning Guests via includeLoading=true) before UE5 closes its actor channel!
local function DestroyDecorActorSynced(actor)
    if not IsActorAlive(actor) then return false end
    local smc = nil
    pcall(function() smc = actor.StaticMeshComponent end)
    ForEachRemoteGuestPC(function(pc)
        pcall(function() pc:ClientSC2Call(actor, FName("SetActorHiddenInGame"), {}, { "true" }) end)
    end, true)
    pcall(function() actor:SetActorHiddenInGame(true) end)
    pcall(function() actor:SetActorScale3D({ X = 0.0, Y = 0.0, Z = 0.0 }) end)
    if Ctx.SafeIsValid(smc) then
        pcall(function() smc:SetVisibility(false, true) end)
        pcall(function() smc:SetHiddenInGame(true, true) end)
        pcall(function() smc:SetStaticMesh(nil) end)
    end
    DestroyActorSafe(actor)
    return true
end

-- Spawns a replicated, no-collision StaticMeshActor using vanilla BP_MapGenerateManager order:
-- FinishSpawningActor FIRST -> SetMobility(Movable) -> SetStaticMesh -> SetMaterial -> SetVisibility(true, true).
local function SpawnReplicatedDecorMesh(gs, smCls, gsStatics, mapOwner, mesh, loc, yawRad, scaleVec, myEpoch, optMat)
    if myEpoch ~= nil and State.levelEpoch ~= myEpoch then
        return nil, false, nil
    end
    if not Ctx.SafeIsValid(gs) or not Ctx.SafeIsValid(smCls) or not Ctx.SafeIsValid(gsStatics) or not Ctx.SafeIsValid(mesh) or not loc then
        return nil, false, nil
    end
    local halfYaw = (yawRad or 0.0) * 0.5
    local xf = {
        Rotation = { X = 0.0, Y = 0.0, Z = math.sin(halfYaw), W = math.cos(halfYaw) },
        Translation = { X = loc.X or 0.0, Y = loc.Y or 0.0, Z = loc.Z or 0.0 },
        Scale3D = { X = scaleVec.X or 1.0, Y = scaleVec.Y or 1.0, Z = scaleVec.Z or 1.0 },
    }
    local spawned = nil
    local smc = nil
    local okSet = false
    pcall(function()
        local deferred = gsStatics:BeginDeferredActorSpawnFromClass(gs, smCls, xf, 1, mapOwner, 0)
        if Ctx.SafeIsValid(deferred) then
            deferred:SetReplicates(true)
            pcall(function() deferred.bAlwaysRelevant = true end)
            deferred:SetActorEnableCollision(false)
            spawned = gsStatics:FinishSpawningActor(deferred, xf, 0)
        end
        if Ctx.SafeIsValid(spawned) then
            pcall(function() spawned.bAlwaysRelevant = true end)
            pcall(function() spawned:SetMobility(2) end)
            pcall(function() spawned:SetActorEnableCollision(false) end)
            pcall(function() spawned:SetActorHiddenInGame(false) end)
            smc = spawned.StaticMeshComponent
            if Ctx.SafeIsValid(smc) then
                pcall(function() smc:SetMobility(2) end)
                pcall(function() smc:SetIsReplicated(true) end)
                pcall(function() smc:SetCollisionEnabled(0) end)
                local okCall, res = pcall(function() return smc:SetStaticMesh(mesh) end)
                okSet = okCall and (res ~= false)
                if Ctx.SafeIsValid(optMat) then
                    pcall(function()
                        local nMat = math.max(1, tonumber(smc:GetNumMaterials()) or 1)
                        for slot = 0, nMat - 1 do smc:SetMaterial(slot, optMat) end
                    end)
                end
                pcall(function() smc:SetVisibility(true, true) end)
                pcall(function() smc:SetHiddenInGame(false, true) end)
            end
        end
    end)
    if not Ctx.SafeIsValid(spawned) then return nil, false, nil end
    if myEpoch ~= nil and State.levelEpoch ~= myEpoch then
        DestroyDecorActorSynced(spawned)
        return nil, false, nil
    end
    State.allDecorActors[#State.allDecorActors + 1] = spawned

    -- Vanilla Guests instantiate StaticMeshActor with CDO Mobility=Static and collision enabled;
    -- wait 160ms so the ActorChannel replicates first, then pace Movable + NoCollision + SetStaticMesh + SetMaterial
    -- through EnqueueGuestRpc (cost=5) so simultaneous Glass + Mashroom + Vine NEVER overflow UE5 OutReliable!
    local matRef = Ctx.SafeIsValid(optMat) and optMat or nil
    local cRef = spawned
    local smcRef = smc
    local meshRef = mesh
    DelayOnGameThread(160, function()
        if State.levelEpoch ~= myEpoch or (not IsActorAlive(cRef)) then return end
        ForEachRemoteGuestPC(function(pc)
            EnqueueGuestRpc(pc, function(qpc)
                if State.levelEpoch ~= myEpoch or (not IsActorAlive(cRef)) then return end
                pcall(function() qpc:ClientSC2Call(cRef, FName("SetMobility"), {}, { "Movable" }) end)
                pcall(function() qpc:ClientSC2Call(cRef, FName("SetActorEnableCollision"), {}, { "false" }) end)
                pcall(function() qpc:ClientSC2Call(cRef, FName("SetActorHiddenInGame"), {}, { "false" }) end)
                if Ctx.SafeIsValid(smcRef) and Ctx.SafeIsValid(meshRef) then
                    pcall(function() qpc:ClientSC2Call(smcRef, FName("SetStaticMesh"), { meshRef }, {}) end)
                    if Ctx.SafeIsValid(matRef) then
                        pcall(function() qpc:ClientSC2Call(smcRef, FName("SetMaterial"), { matRef }, { "0" }) end)
                    end
                    pcall(function() qpc:ClientSC2Call(smcRef, FName("SetVisibility"), {}, { "true", "true" }) end)
                end
            end, myEpoch, 5, true)
        end)
    end)
    return spawned, okSet, smc
end

local function EnsureHiganbanaFlowerMeshes()
    if #State.higanMeshes > 0 then
        local valid = {}
        for _, rec in ipairs(State.higanMeshes) do
            if IsValidAssetOfType(rec.mesh, rec.path, "StaticMesh") then valid[#valid + 1] = rec end
        end
        State.higanMeshes = valid
        if #State.higanMeshes > 0 then return State.higanMeshes end
    end
    local seen = {}
    for _, path in ipairs({ SM_HIGANBANA_PATH, SM_HIGAN_FOL_PATH }) do
        local mesh = LoadAssetCached(path, nil, "StaticMesh")
        if Ctx.SafeIsValid(mesh) then
            local ma = mesh:GetAddress()
            if not seen[ma] then
                seen[ma] = true
                local s, bx, by, bz = ComputeMeshScaleForTarget(mesh, 60.0, 1.0, 2.8, 1.5)
                State.higanMeshes[#State.higanMeshes + 1] = {
                    mesh = mesh,
                    path = path,
                    scale = { X = s, Y = s, Z = s },
                    bx = bx, by = by, bz = bz,
                }
            end
        end
    end
    return State.higanMeshes
end

local function ResolveKuonBlackboardKeys(bb)
    local bbKey = "default"
    pcall(function()
        if Ctx.SafeIsValid(bb) and Ctx.SafeIsValid(bb.BlackboardAsset) then
            bbKey = bb.BlackboardAsset:GetAddress()
        end
    end)
    if type(State.kuonBbKeys) ~= "table" then State.kuonBbKeys = {} end
    local cached = State.kuonBbKeys[bbKey]
    if cached and (#cached.vec > 0 or #cached.obj > 0) then
        return cached
    end
    local vecNames, objNames = {}, {}
    local vecList, objList = {}, {}
    local seenV, seenO = {}, {}
    local function addVec(nm)
        if type(nm) == "string" and nm ~= "" and not seenV[nm] then
            seenV[nm] = true
            vecNames[#vecNames + 1] = nm
            vecList[#vecList + 1] = FName(nm)
        end
    end
    local function addObj(nm)
        if type(nm) == "string" and nm ~= "" and not seenO[nm] then
            seenO[nm] = true
            objNames[#objNames + 1] = nm
            objList[#objList + 1] = FName(nm)
        end
    end
    pcall(function()
        local asset = bb.BlackboardAsset
        if Ctx.SafeIsValid(asset) and asset.Keys then
            local allLog = {}
            local function visitKey(entry)
                if not entry then return end
                local kn = ""
                pcall(function() kn = entry.EntryName:ToString() end)
                if kn == "" then return end
                local ktCls = ""
                pcall(function()
                    if Ctx.SafeIsValid(entry.KeyType) then
                        ktCls = entry.KeyType:GetClass():GetFullName()
                    end
                end)
                allLog[#allLog + 1] = kn .. ":" .. (ktCls:match("%.([^%.]+)$") or "?")
                local kl = kn:lower()
                if ktCls:find("Vector", 1, true) then
                    if (kl:find("patrol", 1, true) or kl:find("patroll", 1, true) or kl:find("target", 1, true) or kl:find("point", 1, true))
                        and (not kl:find("base", 1, true))
                        and (not kl:find("bakutiku", 1, true))
                        and (not kl:find("noize", 1, true))
                        and (not kl:find("noise", 1, true))
                        and (not kl:find("sound", 1, true)) then
                        addVec(kn)
                    end
                elseif ktCls:find("Object", 1, true) then
                    if (kl:find("player", 1, true) or kl:find("origine", 1, true) or kl:find("target", 1, true))
                        and (not kl:find("enemy", 1, true))
                        and (not kl:find("self", 1, true))
                        and (not kl:find("bakutiku", 1, true))
                        and (not kl:find("hide", 1, true))
                        and (not kl:find("noize", 1, true)) then
                        addObj(kn)
                    end
                end
            end
            asset.Keys:ForEach(function(_, elem)
                local e = nil
                pcall(function() e = elem:get() end)
                visitKey(e or elem)
            end)
            if #allLog > 0 then
                LogAlwaysSafe("StageGimmick: VineAI Blackboard keys=[%s] -> vec=[%s], obj=[%s]",
                    table.concat(allLog, ", "), table.concat(vecNames, ", "), table.concat(objNames, ", "))
            end
        end
    end)
    if #vecList == 0 then
        for _, nm in ipairs({ "PatrolTargetLocation", "PatrolPoint", "PatrollPoint", "TargetLocation" }) do
            addVec(nm)
        end
    end
    if #objList == 0 then
        for _, nm in ipairs({ "PatrolOriginePlayerPawn", "PatrollOriginePlayerPawn", "TargetPlayer", "PlayerPawn", "Player" }) do
            addObj(nm)
        end
    end
    local entry = { vec = vecList, obj = objList }
    State.kuonBbKeys[bbKey] = entry
    return entry
end

local function PickKuonHuntTarget(kuon, prebuiltPlayers)
    local kLoc = GetActorLocSafe(kuon)
    local bestPawn, bestLoc, bestD2 = nil, nil, math.huge
    if type(prebuiltPlayers) == "table" and #prebuiltPlayers > 0 then
        for _, rec in ipairs(prebuiltPlayers) do
            local d2 = kLoc and DistSq2D(kLoc, rec.loc) or 0.0
            if d2 < bestD2 then
                bestD2 = d2
                bestPawn = rec.pawn
                bestLoc = rec.loc
            end
        end
        return bestPawn, bestLoc, (bestD2 < math.huge) and math.sqrt(bestD2) or 0.0
    end
    local function consider(p)
        if not Ctx.SafeIsValid(p) then return end
        local fn = ""
        pcall(function() fn = p:GetFullName() end)
        if type(fn) == "string" and (fn:find("Snail", 1, true) or fn:find("Default__", 1, true)) then return end
        local deadW = false
        pcall(function()
            local ps = p.PlayerState
            if Ctx.SafeIsValid(ps) then
                deadW = (ps.IsDead_waitingRevive == true)
            end
        end)
        if deadW then return end
        local pl = GetActorLocSafe(p)
        if not pl then return end
        local d2 = kLoc and DistSq2D(kLoc, pl) or 0.0
        if d2 < bestD2 then
            bestD2 = d2
            bestPawn = p
            bestLoc = pl
        end
    end

    pcall(function()
        local enemyLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2EnemyLibrary")
        if Ctx.SafeIsValid(enemyLib) and enemyLib.SC2_GetNearestPlayerPawn then
            local np = enemyLib:SC2_GetNearestPlayerPawn(kuon, kuon)
            consider(np)
        end
    end)
    local pcs = GetCachedPlayerControllers(2.5)
    for _, pc in ipairs(pcs) do
        if Ctx.SafeIsValid(pc) then
            local p = nil
            pcall(function() p = pc:K2_GetPawn() end)
            if not Ctx.SafeIsValid(p) then pcall(function() p = pc.Pawn end) end
            consider(p)
        end
    end
    return bestPawn, bestLoc, (bestD2 < math.huge) and math.sqrt(bestD2) or 0.0
end

-- Returns true if an enemy actor belongs to any category enabled for Eternal Prowler (Kuon) AI during Higanbana bloom!
local function IsEnemyVineAiTarget(actor, s)
    if not IsActorAlive(actor) then return false end
    s = s or M.GetSettings()
    local fn = ""
    pcall(function() fn = actor:GetFullName() end)
    if type(fn) ~= "string" or fn == "" or fn:find("Default__", 1, true) then return false end
    for _, vdef in ipairs(VINE_AI_DEFS) do
        if ClampInt(s[vdef.key], 0, 1, vdef.default) == 1 and fn:find(vdef.pat, 1, true) then
            return true, vdef.pat
        end
    end
    return false, nil
end

-- Drives Kuon AND any user-selected enemy categories with Eternal Prowler player-convergence AI while Higanbana blooms!
-- Also works around two vanilla UE 5.8.3 Kuon bugs verified in jmap bytecode:
--   1) BP_Enemy_Kuon:VineStart calls GetAIController(NULL) -> returns NULL, never retargeting Kuon on bloom
--   2) BTTask_SetPatrolPoint_GeneratedCorridor passes EnemyActor=NULL to Get Patrol Point -> Cast_AsBP_Enemy_Kuon fails!
local function DriveKuonDuringVineBloom(gi, gs, forceRetarget)
    if not M.CanRun(gi) then return 0 end
    if not Ctx.SafeIsValid(gs) then gs = Ctx.GetGameState() end
    if not Ctx.SafeIsValid(gs) then return 0 end
    local vineOn = false
    pcall(function() vineOn = (gs.Level_SC1_Vine == true) end)
    if not vineOn then return 0 end
    local s = M.GetSettings()
    if tonumber(s.enVine) == 0 then return 0 end

    -- Build active category pattern list (fast-path: Kuon-only scans ONLY BP_Enemy_Kuon_C!)
    local enabledPats = {}
    local onlyKuon = true
    for _, vdef in ipairs(VINE_AI_DEFS) do
        if ClampInt(s[vdef.key], 0, 1, vdef.default) == 1 then
            enabledPats[#enabledPats + 1] = vdef.pat
            if vdef.key ~= "vineAiKuon" then onlyKuon = false end
        end
    end
    if #enabledPats == 0 then return 0 end

    local now = os.clock()
    if (not forceRetarget) and ((now - (State.kuonLastDriveAt or 0)) < 1.2) then
        return 0
    end
    State.kuonLastDriveAt = now

    -- Cache live target enemy list for 4.0s (single FindAllOf instead of per-category scans!)
    local patSig = table.concat(enabledPats, "|")
    local kc = State.kuonCache
    local targets = {}
    if (not forceRetarget) and kc and kc.epoch == State.levelEpoch and kc.sig == patSig and (now - (kc.at or 0)) < 4.0 then
        for _, rec in ipairs(kc.list) do
            if IsActorAlive(rec.actor) then targets[#targets + 1] = rec end
        end
    else
        if onlyKuon then
            for _, k in ipairs(CountLiveActors("BP_Enemy_Kuon_C")) do
                targets[#targets + 1] = { actor = k, isMizuchi = false }
            end
        else
            for _, e in ipairs(CountLiveActors("BP_EnemyBase_C")) do
                local okMatch, matchedPat = IsEnemyVineAiTarget(e, s)
                if okMatch then
                    targets[#targets + 1] = {
                        actor = e,
                        isMizuchi = (matchedPat == "BP_Enemy_Mizuchi"),
                    }
                end
            end
        end
        State.kuonCache = { list = targets, at = now, epoch = State.levelEpoch, sig = patSig }
    end
    if #targets == 0 then
        if forceRetarget and (not State.kuonDiagLogged) then
            State.kuonDiagLogged = true
            LogAlwaysSafe("StageGimmick: VineAI hunt: 0 live target enemies on map (cats=%d)", #enabledPats)
        end
        return 0
    end

    -- Gather live non-Snail player pawns ONCE per tick (zero per-enemy FindAllOf!)
    local alivePlayers = {}
    for _, pc in ipairs(GetCachedPlayerControllers(2.5)) do
        if IsActorAlive(pc) then
            local p = nil
            pcall(function() p = pc:K2_GetPawn() end)
            if not Ctx.SafeIsValid(p) then pcall(function() p = pc.Pawn end) end
            if IsActorAlive(p) then
                local pAddr = p:GetAddress()
                local isSnail = false
                if not State.nonCdoAddrs["KP_" .. tostring(pAddr)] then
                    local fn = ""
                    pcall(function() fn = p:GetFullName() end)
                    if type(fn) == "string" and (fn:find("Snail", 1, true) or fn:find("Default__", 1, true)) then
                        isSnail = true
                    else
                        State.nonCdoAddrs["KP_" .. tostring(pAddr)] = true
                    end
                end
                if not isSnail then
                    local deadW = false
                    pcall(function()
                        local ps = p.PlayerState
                        if Ctx.SafeIsValid(ps) then deadW = (ps.IsDead_waitingRevive == true) end
                    end)
                    if not deadW then
                        local pl = GetActorLocSafe(p)
                        if pl then alivePlayers[#alivePlayers + 1] = { pawn = p, loc = pl } end
                    end
                end
            end
        end
    end

    -- Round-robin at most 8 enemies per tick (12 on forceRetarget) so 30+ enemies NEVER spike NavMesh pathfinding!
    local totalT = #targets
    local maxPerTick = forceRetarget and math.min(totalT, 12) or math.min(totalT, 8)
    local startIdx = ((State.kuonCursor or 1) - 1) % totalT + 1
    State.kuonCursor = ((startIdx - 1 + maxPerTick) % totalT) + 1

    local driven = 0
    for step = 0, maxPerTick - 1 do
        local trec = targets[((startIdx - 1 + step) % totalT) + 1]
        local enemy = trec.actor
        local aic = nil
        pcall(function() aic = enemy["AIController Enemy Base Ref"] end)
        if not Ctx.SafeIsValid(aic) then
            pcall(function() aic = enemy:GetController() end)
        end
        if Ctx.SafeIsValid(aic) then
            local state = 0
            pcall(function() state = tonumber(aic.EnemyState) or 0 end)
            -- Skip only while stunned/grabbing/frozen (states >= 6)
            if state < 6 then
                local targetPawn, targetLoc, dist = PickKuonHuntTarget(enemy, alivePlayers)
                if Ctx.SafeIsValid(targetPawn) and targetLoc then
                    driven = driven + 1
                    pcall(function() aic.PatrollOriginePlayerPawn = targetPawn end)
                    local bb = nil
                    pcall(function() bb = aic["Blackboard Component"] end)
                    if not Ctx.SafeIsValid(bb) then
                        pcall(function() bb = aic.Blackboard end)
                    end
                    if Ctx.SafeIsValid(bb) then
                        local keys = ResolveKuonBlackboardKeys(bb)
                        for _, kObj in ipairs(keys.obj) do
                            pcall(function() bb:SetValueAsObject(kObj, targetPawn) end)
                        end
                        for _, kVec in ipairs(keys.vec) do
                            pcall(function() bb:SetValueAsVector(kVec, targetLoc) end)
                        end
                    end

                    local eAddr = enemy:GetAddress()
                    local lastM = State.kuonLastMoveAt[eAddr] or 0
                    if state == 5 then
                        pcall(function() aic:SetEnemyState(1) end)
                        state = 1
                    end
                    if state == 0 or state == 1 or state == 3 then
                        local eLoc = GetActorLocSafe(enemy)
                        local dz = (eLoc and targetLoc) and math.abs((eLoc.Z or 0) - (targetLoc.Z or 0)) or 999.0
                        -- Keep Mizuchi's native underwater ApearCheckTrigger emerge intact (never force SetUpChace underwater!)
                        if (not trec.isMizuchi) and dist <= 650.0 and dz < 140.0 and aic.SetUpChace then
                            pcall(function() aic:SetUpChace(targetPawn) end)
                            State.kuonLastMoveAt[eAddr] = now
                        elseif forceRetarget or ((now - lastM) >= 2.2) then
                            State.kuonLastMoveAt[eAddr] = now
                            -- Redirect active navigation straight toward targetLoc (breaks out of stale random-patrol MoveTo!)
                            pcall(function()
                                aic:MoveToLocation(targetLoc, 50.0, true, true, false, true, nil, true)
                            end)
                        end
                    end

                    if not State.kuonDiagLogged then
                        State.kuonDiagLogged = true
                        LogAlwaysSafe("StageGimmick: VineAI hunt active (targets=%d, cats=%d, state=%d, dist=%.0fcm)",
                            #targets, #enabledPats, state, dist)
                    end
                end
            end
        end
    end
    return driven
end

-- Proximity-streams Higanbana vines & flowers around the local player using the O(1) 2D geo grid
-- (eliminates 8,800-instance Magatama#1 freeze & cuts GPU draw load by ~70%!)
local function PumpWideVineStream(gi, forceNow)
    local vs = State.wideVineStream
    if not vs or vs.epoch ~= State.levelEpoch or vs.busy then return 0, 0 end
    local gs = Ctx.GetGameState()
    if not Ctx.SafeIsValid(gs) then return 0, 0 end
    local ploc = GetActorLocSafe(GetLocalPawn(gi)) or vs.fallbackLoc
    if not ploc then return 0, 0 end
    local px, py, pz = ploc.X or 0.0, ploc.Y or 0.0, ploc.Z or 0.0
    if (not forceNow) and vs.lastX ~= nil then
        local dx, dy = px - vs.lastX, py - vs.lastY
        local dz = math.abs(pz - (vs.lastZ or pz))
        if (dx * dx + dy * dy) < (680.0 * 680.0) and dz < 160.0 then
            return 0, 0
        end
    end
    vs.lastX, vs.lastY, vs.lastZ = px, py, pz

    local geo = vs.geo
    if not geo then return 0, 0 end
    local streamR = 2250.0
    local streamR2 = streamR * streamR
    local picked = {}
    local cellCm = geo.cellCm or 2000.0
    local grid = geo.grid
    if grid then
        local cxG = math.floor(px / cellCm)
        local cyG = math.floor(py / cellCm)
        for gx = cxG - 1, cxG + 1 do
            for gy = cyG - 1, cyG + 1 do
                local cell = grid[string.format("%d_%d", gx, gy)]
                if cell and cell.floors then
                    for _, rec in ipairs(cell.floors) do
                        local idx = rec.idx
                        if not State.vineTileClaimed[idx] then
                            local t = rec.t
                            local dz = math.abs((t.z or 0.0) - pz)
                            if dz <= 460.0 then
                                local dx, dy = (t.cx or 0.0) - px, (t.cy or 0.0) - py
                                local d2 = dx * dx + dy * dy
                                if d2 <= streamR2 then
                                    picked[#picked + 1] = { idx = idx, t = t, dSq = d2 }
                                end
                            end
                        end
                    end
                end
            end
        end
    else
        for idx, t in ipairs(geo.floors or {}) do
            if not State.vineTileClaimed[idx] then
                local dz = math.abs((t.z or 0.0) - pz)
                if dz <= 460.0 then
                    local dx, dy = (t.cx or 0.0) - px, (t.cy or 0.0) - py
                    local d2 = dx * dx + dy * dy
                    if d2 <= streamR2 then picked[#picked + 1] = { idx = idx, t = t, dSq = d2 } end
                end
            end
        end
    end
    if #picked == 0 then return 0, 0 end
    table.sort(picked, function(a, b) return a.dSq < b.dSq end)
    for i = 1, #picked do State.vineTileClaimed[picked[i].idx] = true end

    local myEpoch = vs.epoch
    local vineMesh = vs.vineMesh
    local fMesh1 = vs.fMesh1
    local fBaseScale = vs.fBaseScale
    local vineSectors = vs.vineSectors
    local flowerSectors = vs.flowerSectors
    local SECTOR_CM = 2000.0

    local function getSectorIsm(mapTbl, meshObj, x, y, sCull, eCull)
        if not Ctx.SafeIsValid(meshObj) then return nil end
        local sk = string.format("%d_%d", math.floor((x or 0.0) / SECTOR_CM), math.floor((y or 0.0) / SECTOR_CM))
        local comp = mapTbl[sk]
        if not Ctx.SafeIsValid(comp) then
            comp = CreateDecorHism(gs, meshObj, 2.8, sCull, eCull)
            if Ctx.SafeIsValid(comp) then
                mapTbl[sk] = comp
                State.vineHisms[#State.vineHisms + 1] = comp
            end
        end
        return comp
    end

    local function addRange(fromIdx, toIdx)
        if State.levelEpoch ~= myEpoch or (State.wideVineStream ~= vs) then return 0, 0 end
        local vBatches, fBatches = {}, {}
        for i = fromIdx, math.min(toIdx, #picked) do
            local t = picked[i].t
            local vComp = getSectorIsm(vineSectors, vineMesh, t.cx, t.cy, 2600, 3600)
            if Ctx.SafeIsValid(vComp) then
                local wScale = (t.tileW or 180.0) / 180.0
                local b = vBatches[vComp]
                if not b then b = {}; vBatches[vComp] = b end
                b[#b + 1] = {
                    Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
                    Translation = { X = t.cornerX, Y = t.cornerY, Z = t.z },
                    Scale3D = { X = wScale, Y = wScale, Z = 1.0 },
                }
            end
            local fComp = getSectorIsm(flowerSectors, fMesh1, t.cx, t.cy, 2200, 3000)
            if Ctx.SafeIsValid(fComp) then
                local spread = (t.tileW or 180.0) * 0.34
                local halfY = math.random() * 3.1415926
                local sc = fBaseScale * (0.90 + math.random() * 0.50)
                local b = fBatches[fComp]
                if not b then b = {}; fBatches[fComp] = b end
                b[#b + 1] = {
                    Rotation = { X = 0.0, Y = 0.0, Z = math.sin(halfY), W = math.cos(halfY) },
                    Translation = {
                        X = t.cx + (math.random() * 2.0 - 1.0) * spread,
                        Y = t.cy + (math.random() * 2.0 - 1.0) * spread,
                        Z = t.z,
                    },
                    Scale3D = { X = sc, Y = sc, Z = sc },
                }
            end
        end
        local vAdd, fAdd = 0, 0
        for comp, batch in pairs(vBatches) do vAdd = vAdd + FlushInstancesBatch(comp, batch) end
        for comp, batch in pairs(fBatches) do fAdd = fAdd + FlushInstancesBatch(comp, batch) end
        return vAdd, fAdd
    end

    local function refreshVineBounds()
        for _, comp in pairs(vineSectors) do RefreshDecorComponentBounds(comp, 2.8, 2600, 3600) end
        for _, comp in pairs(flowerSectors) do RefreshDecorComponentBounds(comp, 2.8, 2200, 3000) end
    end

    local initV, initF = addRange(1, 14)
    if #picked <= 14 then
        refreshVineBounds()
        return initV, initF
    end

    vs.busy = true
    local dMs = 75
    local step = 14
    local s = 15
    while s <= #picked do
        local sI = s
        local eI = math.min(#picked, s + step - 1)
        local isLast = (eI >= #picked)
        DelayOnGameThread(dMs, function()
            addRange(sI, eI)
            if isLast then
                refreshVineBounds()
                if State.wideVineStream == vs then vs.busy = false end
            end
        end)
        s = eI + 1
        dMs = dMs + 75
    end
    return initV, initF
end

-- Per-Guest live proximity streamer for DLC 1-1 Higanbana Vines (BP_Higurashi_Vine_C):
-- Pre-warms BP_Higurashi_Vine_C + MPC_MAIN.SC1Vine=1.00 on each Guest, then streams non-replicated
-- vine tiles directly around EVERY Guest's live position (works across the whole map + Late Joiners!).
local function PumpGuestVineStream(gi, gs, optTargetPC, forceNow)
    if not Ctx.SafeIsValid(gi) then gi = Ctx.GetGameInstance() end
    if not M.CanRun(gi) then return 0 end
    if not Ctx.IsMultiplayer(gi) or (not Ctx.IsRoomHost()) then return 0 end
    if (tonumber(gi.CurrentLevel) or 0) == 16 then return 0 end
    if not Ctx.SafeIsValid(gs) then gs = Ctx.GetGameState() end
    if not Ctx.SafeIsValid(gs) then return 0 end

    local now = os.clock()
    if (not forceNow) and (not Ctx.SafeIsValid(optTargetPC)) and ((now - (State.guestVineLastPumpAt or 0)) < 0.95) then
        return 0
    end
    State.guestVineLastPumpAt = now

    local geo = (State.wideVineStream and State.wideVineStream.geo) or CollectAllMapGeometry(gs)
    if not geo or #(geo.floors or {}) == 0 then return 0 end

    local vineCls = LoadAssetCached("/Game/BluePrints/MapSpawnSet/BP_Higurashi_Vine.BP_Higurashi_Vine_C", nil)
    if not Ctx.SafeIsValid(vineCls) then return 0 end
    local kml = StaticFindObject("/Script/Engine.Default__KismetMaterialLibrary")
    local mpcMain = LoadAssetCached(MPC_MAIN_PATH, "mpcMainObj", "MaterialParameterCollection")

    local myEpoch = State.levelEpoch
    local cellCm = geo.cellCm or 2000.0
    local grid = geo.grid
    local allFloors = geo.floors or {}
    local streamR = 1850.0
    local streamR2 = streamR * streamR
    local MAX_PER_BURST = 44
    local MAX_PER_GUEST = 260
    local queuedTotal = 0

    local function processGuest(pc)
        if not IsActorAlive(pc) then return end
        local isLoc = false
        pcall(function() isLoc = (pc:IsLocalController() == true) end)
        if isLoc then return end

        local gp = nil
        pcall(function() gp = pc:K2_GetPawn() end)
        if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
        if not IsActorAlive(gp) then return end
        local gloc = GetActorLocSafe(gp)
        if not gloc then return end

        local pcAddr = pc:GetAddress()
        local st = State.guestVineState[pcAddr]
        if (not st) or st.epoch ~= myEpoch then
            st = {
                epoch = myEpoch,
                prewarmed = false,
                readyAt = 0.0,
                claimed = {},
                totalSent = 0,
                burstCount = 0,
                lastX = nil,
                lastY = nil,
                lastZ = nil,
            }
            State.guestVineState[pcAddr] = st
        end

        if st.totalSent >= MAX_PER_GUEST then return end

        -- Step 1: Pre-warm BP_Higurashi_Vine_C + MPC_MAIN NetGUIDs and wait 550ms before ClientSC2Spawn
        if not st.prewarmed then
            st.prewarmed = true
            st.readyAt = now + 0.55
            local pcRef = pc
            EnqueueGuestRpc(pcRef, function(qpc)
                pcall(function() qpc:ClientSC2Call(nil, FName("SC2_SetBoolVar"), { vineCls }, {}) end)
                local gsNow = Ctx.GetGameState()
                if Ctx.SafeIsValid(gsNow) then
                    -- Safe no-op if already true; catches Guests whose Pawn finished loading after stage-start bloom!
                    pcall(function() qpc:ClientSC2Call(gsNow, FName("Start/Stop_SC1Vine"), {}, { "true" }) end)
                    if Ctx.SafeIsValid(kml) and Ctx.SafeIsValid(mpcMain) then
                        pcall(function() qpc:ClientSC2Call(kml, FName("SetScalarParameterValue"), { gsNow, mpcMain }, { "SC1Vine", "1.00" }) end)
                    end
                end
            end, myEpoch, 3)
            DelayOnGameThread(620, function()
                if State.levelEpoch == myEpoch and IsActorAlive(pcRef) then
                    local gsNow = Ctx.GetGameState()
                    local vOn = false
                    pcall(function() if Ctx.SafeIsValid(gsNow) then vOn = (gsNow.Level_SC1_Vine == true) end end)
                    if vOn then
                        PumpGuestVineStream(Ctx.GetGameInstance(), gsNow, pcRef, true)
                    end
                end
            end)
            return
        end
        if now < (st.readyAt or 0.0) then return end

        local gx, gy, gz = gloc.X or 0.0, gloc.Y or 0.0, gloc.Z or 0.0
        if (not forceNow) and st.totalSent > 0 and st.lastX ~= nil then
            local dx, dy = gx - st.lastX, gy - st.lastY
            local dz = math.abs(gz - (st.lastZ or gz))
            if (dx * dx + dy * dy) < (620.0 * 620.0) and dz < 160.0 then
                return
            end
        end
        st.lastX, st.lastY, st.lastZ = gx, gy, gz

        local cands = {}
        if grid then
            local cxG = math.floor(gx / cellCm)
            local cyG = math.floor(gy / cellCm)
            for ix = cxG - 1, cxG + 1 do
                for iy = cyG - 1, cyG + 1 do
                    local cell = grid[string.format("%d_%d", ix, iy)]
                    if cell and cell.floors then
                        for _, rec in ipairs(cell.floors) do
                            local idx = rec.idx
                            if not st.claimed[idx] then
                                local t = rec.t
                                local dz = math.abs((t.z or 0.0) - gz)
                                if dz <= 440.0 then
                                    local dx, dy = (t.cx or 0.0) - gx, (t.cy or 0.0) - gy
                                    local d2 = dx * dx + dy * dy
                                    if d2 <= streamR2 then
                                        cands[#cands + 1] = { idx = idx, t = t, dSq = d2 }
                                    end
                                end
                            end
                        end
                    end
                end
            end
        else
            for idx, t in ipairs(allFloors) do
                if not st.claimed[idx] then
                    local dz = math.abs((t.z or 0.0) - gz)
                    if dz <= 440.0 then
                        local dx, dy = (t.cx or 0.0) - gx, (t.cy or 0.0) - gy
                        local d2 = dx * dx + dy * dy
                        if d2 <= streamR2 then cands[#cands + 1] = { idx = idx, t = t, dSq = d2 } end
                    end
                end
            end
        end
        if #cands == 0 then return end
        table.sort(cands, function(a, b) return a.dSq < b.dSq end)

        local remaining = MAX_PER_GUEST - st.totalSent
        local budget = math.min(MAX_PER_BURST, remaining, #cands)
        local stride = (#cands > budget) and (#cands / budget) or 1.0
        local sentThisBurst = 0
        for b = 0, budget - 1 do
            local ci = math.min(#cands, math.floor(b * stride) + 1)
            local rec = cands[ci]
            if rec and (not st.claimed[rec.idx]) then
                st.claimed[rec.idx] = true
                local t = rec.t
                local wScale = (t.tileW or 180.0) / 180.0
                local xf = {
                    Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
                    Translation = { X = t.cornerX, Y = t.cornerY, Z = t.z },
                    Scale3D = { X = wScale, Y = wScale, Z = 1.0 },
                }
                local vLoc = { X = t.cornerX, Y = t.cornerY, Z = t.z }
                EnqueueGuestRpc(pc, function(qpc)
                    local gsNow = Ctx.GetGameState()
                    local stillOn = true
                    pcall(function() if Ctx.SafeIsValid(gsNow) then stillOn = (gsNow.Level_SC1_Vine == true) end end)
                    if not stillOn then return end
                    local okSp = pcall(function() qpc:ClientSC2Spawn(vineCls, xf, FName("StartVine"), {}, {}) end)
                    if okSp then
                        local qAddr = qpc:GetAddress()
                        local locs = State.guestVineSpawnedLocs[qAddr]
                        if not locs then
                            locs = {}
                            State.guestVineSpawnedLocs[qAddr] = locs
                        end
                        locs[#locs + 1] = vLoc
                    end
                end, myEpoch, 1, true)
                sentThisBurst = sentThisBurst + 1
                st.totalSent = st.totalSent + 1
                queuedTotal = queuedTotal + 1
            end
        end

        if sentThisBurst > 0 then
            st.burstCount = (st.burstCount or 0) + 1
            -- Ensure MPC_MAIN.SC1Vine is locked at 1.00 right after spawning so WPO vines render at full bloom!
            if Ctx.SafeIsValid(kml) and Ctx.SafeIsValid(mpcMain) then
                EnqueueGuestRpc(pc, function(qpc)
                    local gsNow = Ctx.GetGameState()
                    if Ctx.SafeIsValid(gsNow) then
                        pcall(function() qpc:ClientSC2Call(kml, FName("SetScalarParameterValue"), { gsNow, mpcMain }, { "SC1Vine", "1.00" }) end)
                    end
                end, myEpoch, 1, true)
            end
        end
    end

    if Ctx.SafeIsValid(optTargetPC) then
        processGuest(optTargetPC)
    else
        ForEachRemoteGuestPC(processGuest)
    end
    return queuedTotal
end

-- Spawns up to 14 replicated Higanbana flower StaticMeshActors on non-DLC stages when at least one ready Guest is present.
-- Safe to call both at initial bloom AND later when the first initial party Guest finishes loading!
function GuestSync.BackfillGuestVineFlowers(gi, gs, myEpoch)
    if State.guestVineDecorSpawned then return 0 end
    if not Ctx.SafeIsValid(gi) then gi = Ctx.GetGameInstance() end
    if (not M.CanRun(gi)) or ((tonumber(gi.CurrentLevel) or 0) == 16) then return 0 end
    if not HasRemoteGuests(gi) then return 0 end
    if not Ctx.SafeIsValid(gs) then gs = Ctx.GetGameState() end
    if not Ctx.SafeIsValid(gs) then return 0 end
    local geo = (State.wideVineStream and State.wideVineStream.geo) or CollectAllMapGeometry(gs)
    local allTiles = (geo and geo.floors) or {}
    local totalTiles = #allTiles
    if totalTiles == 0 then return 0 end
    local fMeshes = EnsureHiganbanaFlowerMeshes()
    local fMesh1 = (#fMeshes > 0) and fMeshes[1].mesh or nil
    local fBaseScale = (#fMeshes > 0 and fMeshes[1].scale) and fMeshes[1].scale.X or 1.6
    if not Ctx.SafeIsValid(fMesh1) then return 0 end
    local smCls = StaticFindObject("/Script/Engine.StaticMeshActor")
    local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    if (not Ctx.SafeIsValid(smCls)) or (not Ctx.SafeIsValid(gsStatics)) then return 0 end

    State.guestVineDecorSpawned = true
    local mapOwner = GetMapLifetimeOwner(gs)
    local flowerBudget = math.min(totalTiles, 14)
    local step = math.max(1, math.floor(totalTiles / flowerBudget))
    local gMs = 80
    local guestFlowers = 0
    for idx = 1, totalTiles, step do
        if guestFlowers >= flowerBudget then break end
        guestFlowers = guestFlowers + 1
        local t = allTiles[idx]
        DelayOnGameThread(gMs, function()
            if State.levelEpoch ~= myEpoch then return end
            local gsNow = Ctx.GetGameState()
            if not Ctx.SafeIsValid(gsNow) then return end
            local scVal = fBaseScale * 1.45
            local sc = { X = scVal, Y = scVal, Z = scVal }
            local sp = { X = t.cx, Y = t.cy, Z = t.z }
            local spawned = SpawnReplicatedDecorMesh(gsNow, smCls, gsStatics, mapOwner, fMesh1, sp, math.random() * 6.283185, sc, myEpoch, nil)
            if Ctx.SafeIsValid(spawned) then
                State.guestVineFlowers[#State.guestVineFlowers + 1] = spawned
            end
        end)
        gMs = gMs + 95
    end
    return guestFlowers
end

local function TriggerHigurashiVineAt(gi, gs, magLoc, r, curLvl)
    if not Ctx.SafeIsValid(gs) then return false, 0 end
    local spawnedVines = 0

    -- On non-DLC stages, BP_MapGenerateManager:SpawnSC1VineBP skips spawning BP_Higurashi_Vine_C.
    -- Proximity-stream zero-collision HISM vines & flowers around the player (zero 8,800-instance freeze!)
    -- + paced non-replicated ClientSC2Spawn stream for Vanilla Guests!
    if curLvl ~= 16 and magLoc then
        local myEpoch = State.levelEpoch
        if not State.vineFullMapSpawned then
            local geo = CollectAllMapGeometry(gs)
            local allTiles = geo.floors or {}
            local totalTiles = #allTiles

            -- Resolve HiganbanaVine StaticMesh directly (fallback: extract from 1 BP_Higurashi_Vine_C)
            local vineMesh = LoadAssetCached("/Game/Mesh/MapTiles/SC1/HiganbanaVine.HiganbanaVine", "vineMeshObj", "StaticMesh")
            if not Ctx.SafeIsValid(vineMesh) then
                local probe = SpawnActorClassAt(gs or gi, "/Game/BluePrints/MapSpawnSet/BP_Higurashi_Vine.BP_Higurashi_Vine_C",
                    { X = (magLoc.X or 0.0) - 90.0, Y = (magLoc.Y or 0.0) - 90.0, Z = magLoc.Z or 0.0 }, 1.0, false, "StartVine", {}, {})
                if Ctx.SafeIsValid(probe) then
                    pcall(function()
                        if Ctx.SafeIsValid(probe.HiganbanaVine) and Ctx.SafeIsValid(probe.HiganbanaVine.StaticMesh) then
                            vineMesh = probe.HiganbanaVine.StaticMesh
                            State.vineMeshObj = vineMesh
                        end
                    end)
                end
            end

            local fMeshes = EnsureHiganbanaFlowerMeshes()
            local fBaseScale = (#fMeshes > 0 and fMeshes[1].scale) and fMeshes[1].scale.X or 1.6
            local fMesh1 = (#fMeshes > 0) and fMeshes[1].mesh or nil
            local vineAdded, flowerAdded = 0, 0

            if totalTiles > 0 then
                State.vineTileClaimed = {}
                State.wideVineStream = {
                    epoch = myEpoch,
                    geo = geo,
                    vineMesh = vineMesh,
                    fMesh1 = fMesh1,
                    fBaseScale = fBaseScale,
                    vineSectors = {},
                    flowerSectors = {},
                    fallbackLoc = magLoc,
                    lastX = nil,
                    lastY = nil,
                    lastZ = nil,
                    busy = false,
                }
                vineAdded, flowerAdded = PumpWideVineStream(gi, true)
                State.vineFullMapSpawned = true
                spawnedVines = totalTiles
            end

            -- Vanilla Guests:
            -- 1) Spawn 14 replicated Higanbana flower StaticMeshActors across the map (zero WPO dependency,
            --    100% visible to all Guests & Late Joiners at every camera angle!)
            -- 2) Pre-warm & proximity-stream non-replicated BP_Higurashi_Vine_C around EVERY Guest's live position!
            local hasGuests = HasRemoteGuests(gi)
            local guestFlowers = GuestSync.BackfillGuestVineFlowers(gi, gs, myEpoch)

            LogAlwaysSafe("StageGimmick: Proximity Higanbana active (totalTiles=%d, initVines=%d, initFlowers=%d, guestStream=%s, guestFlowers=%d)",
                totalTiles, vineAdded, flowerAdded, tostring(hasGuests), guestFlowers)
        end

        SpawnNiagaraSynced(gs, NS_VINE_BURST_PATH, "nsVineObj", magLoc, 1.0)
    end

    -- Activate DLC 1-1 Vine state (AI player-convergence patrol + SC1_StartVine + SFX + flash).
    -- Native Start/Stop_SC1Vine(true) early-returns if Level_SC1_Vine is already true; reset briefly
    -- on subsequent Magatamas so SFX, flash, SC1_StartVine delegate, and Kuon alert all re-fire!
    local okV = false
    if gs["Start/Stop_SC1Vine"] then
        local wasActive = false
        pcall(function() wasActive = (gs.Level_SC1_Vine == true) end)
        State.inHook = true
        if wasActive then
            pcall(function() gs.Level_SC1_Vine = false end)
        end
        local errV
        okV, errV = pcall(function() gs["Start/Stop_SC1Vine"](gs, true) end)
        State.inHook = false
        if okV then
            if not wasActive then
                BroadcastGameStateCall(gs, "Start/Stop_SC1Vine", {}, { "true" })
            else
                -- Guests already have Level_SC1_Vine=true and new vines spawned with StartVine; play native 2D SFX cue!
                PlayGlobal2DSound(gs, SFX_SC1_VINE_PATH, "sfxVineObj", true)
            end
            -- Guarantee MPC_MAIN.SC1Vine=1.00 and kick off per-Guest proximity vine streaming on non-DLC stages!
            if curLvl ~= 16 and HasRemoteGuests(gi) then
                PumpGuestVineStream(gi, gs, nil, true)
                local myEp = State.levelEpoch
                DelayOnGameThread(500, function()
                    if State.levelEpoch ~= myEp then return end
                    local gsNow = Ctx.GetGameState()
                    local vOn = false
                    pcall(function() if Ctx.SafeIsValid(gsNow) then vOn = (gsNow.Level_SC1_Vine == true) end end)
                    if not vOn then return end
                    local kml = StaticFindObject("/Script/Engine.Default__KismetMaterialLibrary")
                    local mpcMain = LoadAssetCached(MPC_MAIN_PATH, "mpcMainObj", "MaterialParameterCollection")
                    if Ctx.SafeIsValid(kml) and Ctx.SafeIsValid(mpcMain) then
                        BroadcastMpcScalarToGuests(kml, mpcMain, "main", "SC1Vine", 1.0, false)
                    end
                end)
            end
        else
            LogAlwaysSafe("StageGimmick WARN: Start/Stop_SC1Vine failed: %s", tostring(errV))
        end
    end

    -- Immediately retarget all live BP_Enemy_Kuon_C toward players (fixes vanilla VineStart GetAIController(NULL) bug!)
    local myEpochK = State.levelEpoch
    DriveKuonDuringVineBloom(gi, gs, true)
    DelayOnGameThread(280, function()
        if State.levelEpoch == myEpochK then
            DriveKuonDuringVineBloom(Ctx.GetGameInstance(), gs, true)
        end
    end)
    return okV or (spawnedVines > 0), spawnedVines
end

local function EnsureGlassCrystalMeshes()
    if #State.crystalMeshes > 0 then
        local valid = {}
        for _, rec in ipairs(State.crystalMeshes) do
            if IsValidAssetOfType(rec.mesh, "RomanCristal", "StaticMesh") then valid[#valid + 1] = rec end
        end
        State.crystalMeshes = valid
        if #State.crystalMeshes > 0 then return State.crystalMeshes end
    end
    local seen = {}
    local function addMesh(mesh)
        if not IsValidAssetOfType(mesh, nil, "StaticMesh") then return end
        local ma = mesh:GetAddress()
        if seen[ma] then return end
        seen[ma] = true
        local s, bx, by, bz = ComputeMeshScaleForTarget(mesh, 75.0, 1.2, 4.5, 2.4)
        State.crystalMeshes[#State.crystalMeshes + 1] = {
            mesh = mesh,
            scale = { X = s, Y = s, Z = s },
            bx = bx, by = by, bz = bz,
        }
    end
    local function tryComp(comp)
        if not Ctx.SafeIsValid(comp) then return end
        pcall(function() addMesh(comp.StaticMesh) end)
    end

    -- 1. Try already-loaded StaticFindObject first (zero LoadAsset / zero disk stall!)
    for _, path in ipairs({ SM_CRISTAL_PATH, SM_CRISTAL_S_PATH }) do
        local found = StaticFindObject(path)
        if IsValidAssetOfType(found, path, "StaticMesh") then addMesh(found) end
    end
    -- 2. Try BP_Magatama SCS component templates & live instances (already loaded with BP_Magatama!)
    if #State.crystalMeshes < 2 then
        for _, tPath in ipairs({
            "/Game/BluePrints/Interaction/BP_Magatama.BP_Magatama_C:RomanCristal_GEN_VARIABLE",
            "/Game/BluePrints/Interaction/BP_Magatama.BP_Magatama_C:RomanCristal1_GEN_VARIABLE",
            "/Game/BluePrints/Interaction/BP_Magatama.BP_Magatama_C:RomanCristal2_GEN_VARIABLE",
        }) do
            tryComp(StaticFindObject(tPath))
        end
    end
    if #State.crystalMeshes < 2 then
        for _, mag in ipairs(CountLiveActors("BP_Magatama_C")) do
            tryComp(mag.RomanCristal)
            tryComp(mag.RomanCristal1)
            tryComp(mag.RomanCristal2)
            if #State.crystalMeshes >= 2 then break end
        end
    end
    -- 3. Only call LoadAsset outside UE4SS hooks when still missing meshes
    if State.hookDepth == 0 and #State.crystalMeshes < 2 then
        for _, path in ipairs({ SM_CRISTAL_PATH, SM_CRISTAL_S_PATH }) do
            addMesh(LoadAssetCached(path, nil, "StaticMesh"))
        end
    end
    if (not State.crystalCacheLogged) and #State.crystalMeshes > 0 then
        State.crystalCacheLogged = true
        local r1 = State.crystalMeshes[1]
        local fn = ""
        pcall(function() fn = r1.mesh:GetFullName() end)
        LogAlwaysSafe("StageGimmick: Glass crystal meshes cached: %d (first=%s, ext=%.0fx%.0fx%.0f, baseScale=%.2f)",
            #State.crystalMeshes, fn, r1.bx or 0, r1.by or 0, r1.bz or 0, r1.scale.X or 1.0)
    end
    return State.crystalMeshes
end

local function DestroyGlassCrystalsForField(fieldAddr)
    local removed = 0
    if State.wideGlassStream and State.wideGlassStream.fAddr == fieldAddr then
        State.wideGlassStream = nil
    end
    local hList = State.glassFieldHisms[fieldAddr]
    if hList then
        for _, h in ipairs(hList) do
            if DestroyDecorHism(h) then removed = removed + 1 end
        end
        State.glassFieldHisms[fieldAddr] = nil
    end
    for k, ownerF in pairs(State.glassTileClaimed) do
        if ownerF == fieldAddr then State.glassTileClaimed[k] = nil end
    end
    local list = State.glassCrystalMap[fieldAddr]
    if list then
        for _, c in ipairs(list) do
            if DestroyDecorActorSynced(c) then
                removed = removed + 1
            end
        end
        State.glassCrystalMap[fieldAddr] = nil
    end
    return removed
end

-- Proximity-streams ruby glass crystals around the local player in tiny <3ms bursts so Map-Wide Glass
-- NEVER stalls the Game Thread with 50,000 upfront AddInstance calls on large maps!
local function PumpWideGlassStream(gi, forceNow)
    local ws = State.wideGlassStream
    if not ws or ws.epoch ~= State.levelEpoch or ws.busy then return 0 end
    if not State.glassFieldHisms[ws.fAddr] then
        State.wideGlassStream = nil
        return 0
    end
    local gs = Ctx.GetGameState()
    if not Ctx.SafeIsValid(gs) then return 0 end
    local ploc = GetActorLocSafe(GetLocalPawn(gi))
    if not ploc then
        ploc = ws.fallbackLoc
    end
    if not ploc then return 0 end
    local px, py, pz = ploc.X or 0.0, ploc.Y or 0.0, ploc.Z or 0.0
    if (not forceNow) and ws.lastX ~= nil then
        local dx, dy = px - ws.lastX, py - ws.lastY
        local dz = math.abs(pz - (ws.lastZ or pz))
        if (dx * dx + dy * dy) < (680.0 * 680.0) and dz < 160.0 then
            return 0
        end
    end
    ws.lastX, ws.lastY, ws.lastZ = px, py, pz

    local geo = ws.geo
    if not geo then return 0 end
    local streamR = 2050.0
    local streamR2 = streamR * streamR
    local inFloors, inWalls, inRoofs = {}, {}, {}

    local grid = geo.grid
    if grid then
        -- O(1) 3x3 spatial cell lookup (~150 tiles instead of 15,829 full-map scan!)
        local cellCm = geo.cellCm or 2000.0
        local cxG = math.floor(px / cellCm)
        local cyG = math.floor(py / cellCm)
        for gx = cxG - 1, cxG + 1 do
            for gy = cyG - 1, cyG + 1 do
                local cell = grid[string.format("%d_%d", gx, gy)]
                if cell then
                    for _, rec in ipairs(cell.floors) do
                        local key = "F_" .. tostring(rec.idx)
                        if not State.glassTileClaimed[key] then
                            local t = rec.t
                            if math.abs((t.z or 0.0) - pz) <= 420.0 then
                                local dx, dy = (t.cx or 0.0) - px, (t.cy or 0.0) - py
                                local d2 = dx * dx + dy * dy
                                if d2 <= streamR2 then inFloors[#inFloors + 1] = { t = t, dSq = d2, key = key } end
                            end
                        end
                    end
                    for _, rec in ipairs(cell.walls) do
                        local key = "W_" .. tostring(rec.idx)
                        if not State.glassTileClaimed[key] then
                            local w = rec.w
                            if math.abs((w.z or 0.0) - pz) <= 420.0 then
                                local dx, dy = (w.cx or 0.0) - px, (w.cy or 0.0) - py
                                local d2 = dx * dx + dy * dy
                                if d2 <= streamR2 then inWalls[#inWalls + 1] = { w = w, dSq = d2, key = key } end
                            end
                        end
                    end
                    for _, rec in ipairs(cell.roofs) do
                        local key = "R_" .. tostring(rec.idx)
                        if not State.glassTileClaimed[key] then
                            local rf = rec.rf
                            if math.abs((rf.z or 0.0) - pz) <= 520.0 then
                                local dx, dy = (rf.cx or 0.0) - px, (rf.cy or 0.0) - py
                                local d2 = dx * dx + dy * dy
                                if d2 <= streamR2 then inRoofs[#inRoofs + 1] = { rf = rf, dSq = d2, key = key } end
                            end
                        end
                    end
                end
            end
        end
    else
        for i, t in ipairs(geo.floors or {}) do
            local key = "F_" .. tostring(i)
            if not State.glassTileClaimed[key] and math.abs((t.z or 0.0) - pz) <= 420.0 then
                local dx, dy = (t.cx or 0.0) - px, (t.cy or 0.0) - py
                local d2 = dx * dx + dy * dy
                if d2 <= streamR2 then inFloors[#inFloors + 1] = { t = t, dSq = d2, key = key } end
            end
        end
        for i, w in ipairs(geo.walls or {}) do
            local key = "W_" .. tostring(i)
            if not State.glassTileClaimed[key] and math.abs((w.z or 0.0) - pz) <= 420.0 then
                local dx, dy = (w.cx or 0.0) - px, (w.cy or 0.0) - py
                local d2 = dx * dx + dy * dy
                if d2 <= streamR2 then inWalls[#inWalls + 1] = { w = w, dSq = d2, key = key } end
            end
        end
        for i, rf in ipairs(geo.roofs or {}) do
            local key = "R_" .. tostring(i)
            if not State.glassTileClaimed[key] and math.abs((rf.z or 0.0) - pz) <= 520.0 then
                local dx, dy = (rf.cx or 0.0) - px, (rf.cy or 0.0) - py
                local d2 = dx * dx + dy * dy
                if d2 <= streamR2 then inRoofs[#inRoofs + 1] = { rf = rf, dSq = d2, key = key } end
            end
        end
    end
    if #inFloors == 0 and #inWalls == 0 and #inRoofs == 0 then return 0 end

    table.sort(inFloors, function(a, b) return a.dSq < b.dSq end)
    table.sort(inWalls, function(a, b) return a.dSq < b.dSq end)
    table.sort(inRoofs, function(a, b) return a.dSq < b.dSq end)

    local fAddr = ws.fAddr
    local fHisms = State.glassFieldHisms[fAddr]
    local sectors = ws.sectors
    local mMesh = ws.mesh
    local rubyMat = ws.rubyMat
    local myEpoch = ws.epoch
    local SECTOR_CM = 2000.0
    local sBase = 12.2 -- wider 1x1 ruby crystal per tile -> 4x-6x fewer instances, full wall-to-wall coverage!

    for i = 1, #inFloors do State.glassTileClaimed[inFloors[i].key] = fAddr end
    for i = 1, #inWalls  do State.glassTileClaimed[inWalls[i].key]  = fAddr end
    for i = 1, #inRoofs  do State.glassTileClaimed[inRoofs[i].key]  = fAddr end

    local function getSector(x, y)
        local sk = string.format("%d_%d", math.floor((x or 0.0) / SECTOR_CM), math.floor((y or 0.0) / SECTOR_CM))
        local comp = sectors[sk]
        if not Ctx.SafeIsValid(comp) then
            comp = CreateDecorHism(gs, mMesh, 2.8, 2200, 3000)
            if Ctx.SafeIsValid(comp) then
                if Ctx.SafeIsValid(rubyMat) then
                    pcall(function()
                        local nMat = math.max(1, tonumber(comp:GetNumMaterials()) or 1)
                        for slot = 0, nMat - 1 do comp:SetMaterial(slot, rubyMat) end
                        ws.matApplied = true
                    end)
                end
                sectors[sk] = comp
                fHisms[#fHisms + 1] = comp
            end
        end
        return comp
    end

    local function qRot(batches, sx, sy, sz, x, y, z, pitchDeg, yawDeg, rollDeg)
        local comp = getSector(x, y)
        if not Ctx.SafeIsValid(comp) then return end
        local b = batches[comp]
        if not b then b = {}; batches[comp] = b end
        b[#b + 1] = {
            Rotation = MakeQuatFromEulerDeg(pitchDeg, yawDeg, rollDeg),
            Translation = { X = x, Y = y, Z = z },
            Scale3D = { X = sx, Y = sy, Z = sz },
        }
    end

    local function flushB(batches)
        local n = 0
        for comp, batch in pairs(batches) do
            n = n + FlushInstancesBatch(comp, batch)
        end
        return n
    end

    local function refreshBounds()
        for _, comp in pairs(sectors) do RefreshDecorComponentBounds(comp, 2.8, 2200, 3000) end
    end

    local tasks = {}
    for i = 1, #inFloors do tasks[#tasks + 1] = { k = 1, v = inFloors[i].t } end
    for i = 1, #inWalls  do tasks[#tasks + 1] = { k = 2, v = inWalls[i].w } end
    for i = 1, #inRoofs  do tasks[#tasks + 1] = { k = 3, v = inRoofs[i].rf } end

    local function runRange(fromI, toI)
        if State.levelEpoch ~= myEpoch or (not State.glassFieldHisms[fAddr]) then return 0 end
        local batches = {}
        for idx = fromI, math.min(toI, #tasks) do
            local item = tasks[idx]
            if item.k == 1 then
                local t = item.v
                local halfW = (t.tileW or 180.0) * 0.22
                local mxy = 0.96 + math.random() * 0.30
                local mz = 0.40 + math.random() * 0.20
                qRot(batches, sBase * mxy, sBase * mxy, sBase * mz,
                    t.cx + (math.random() * 2.0 - 1.0) * halfW,
                    t.cy + (math.random() * 2.0 - 1.0) * halfW,
                    t.z - 5.0,
                    (math.random() * 2.0 - 1.0) * 14.0,
                    math.random() * 360.0,
                    (math.random() * 2.0 - 1.0) * 14.0)
            elseif item.k == 2 then
                local w = item.v
                local halfW = (w.w or 180.0) * 0.25
                local wallH = math.max(180.0, w.h or 230.0)
                local baseYaw = math.atan(w.ny, w.nx) * 57.2957795
                for _, sgn in ipairs({ 1.0, -1.0 }) do
                    local yawFace = baseYaw + ((sgn < 0) and 180.0 or 0.0)
                    local mxy = 0.94 + math.random() * 0.28
                    local mz = 0.34 + math.random() * 0.16
                    local along = (math.random() * 2.0 - 1.0) * halfW
                    local zPos = w.z + (0.44 + (math.random() * 0.20 - 0.10)) * wallH
                    qRot(batches, sBase * mxy, sBase * mxy, sBase * mz,
                        w.cx + w.tx * along + w.nx * (sgn * 3.0),
                        w.cy + w.ty * along + w.ny * (sgn * 3.0),
                        zPos,
                        86.0 + (math.random() * 2.0 - 1.0) * 12.0,
                        yawFace + (math.random() * 2.0 - 1.0) * 16.0,
                        math.random() * 360.0)
                end
            else
                local rf = item.v
                local halfW = (rf.tileW or 180.0) * 0.22
                local mxy = 1.04 + math.random() * 0.28
                local mz = 0.28 + math.random() * 0.14
                qRot(batches, sBase * mxy, sBase * mxy, sBase * mz,
                    rf.cx + (math.random() * 2.0 - 1.0) * halfW,
                    rf.cy + (math.random() * 2.0 - 1.0) * halfW,
                    rf.z + 5.0,
                    180.0 + (math.random() * 2.0 - 1.0) * 10.0,
                    math.random() * 360.0,
                    (math.random() * 2.0 - 1.0) * 10.0)
            end
        end
        return flushB(batches)
    end

    local initAdded = runRange(1, 14)
    if #tasks <= 14 then
        refreshBounds()
        return initAdded
    end

    ws.busy = true
    local dMs = 75
    local step = 12
    local s = 15
    while s <= #tasks do
        local sI = s
        local eI = math.min(#tasks, s + step - 1)
        local isLast = (eI >= #tasks)
        DelayOnGameThread(dMs, function()
            runRange(sI, eI)
            if isLast then
                refreshBounds()
                if State.wideGlassStream == ws then ws.busy = false end
            end
        end)
        s = eI + 1
        dMs = dMs + 75
    end
    return initAdded
end

local function SpawnGlassFloorCrystals(gi, gs, fieldActor, centerLoc, effRadius, isWide)
    if not Ctx.SafeIsValid(gi) or not Ctx.SafeIsValid(gs) or not centerLoc then return 0 end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == 10 then return 0 end -- Native Level 7 floor shaders already render MPC crystals
    if isWide and State.glassMapWideFilled == State.levelEpoch then return 0 end

    local meshes = EnsureGlassCrystalMeshes()
    if #meshes == 0 then return 0 end

    local geo = CollectAllMapGeometry(gs)
    local allFloors = geo.floors or {}
    local allWalls = geo.walls or {}
    local allRoofs = geo.roofs or {}
    if #allFloors == 0 and #allWalls == 0 and #allRoofs == 0 then return 0 end

    local cx0, cy0, cz0 = centerLoc.X or 0.0, centerLoc.Y or 0.0, centerLoc.Z or 0.0
    local fAddr = Ctx.SafeIsValid(fieldActor) and fieldActor:GetAddress()
        or string.format("glass_%.0f_%.0f_%.0f", cx0, cy0, os.clock() * 1000)
    local m1 = meshes[1]
    local rubyMat = LoadAssetCached("/Game/Materials/Master/M_RomanGlassFeald_Inst.M_RomanGlassFeald_Inst", "glassOverlayMat")
    local myEpoch = State.levelEpoch

    if isWide then
        State.glassMapWideFilled = myEpoch
        State.glassFieldHisms[fAddr] = State.glassFieldHisms[fAddr] or {}
        State.wideGlassStream = {
            fAddr = fAddr,
            epoch = myEpoch,
            mesh = m1.mesh,
            rubyMat = rubyMat,
            geo = geo,
            sectors = {},
            fallbackLoc = centerLoc,
            lastX = nil,
            lastY = nil,
            lastZ = nil,
            busy = false,
            matApplied = false,
        }
        local initAdded = PumpWideGlassStream(gi, true)
        local guestCreated = 0
        if HasRemoteGuests(gi) and #allFloors > 0 then
            local smCls = StaticFindObject("/Script/Engine.StaticMeshActor")
            local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
            local mapOwner = GetMapLifetimeOwner(gs)
            if Ctx.SafeIsValid(smCls) and Ctx.SafeIsValid(gsStatics) then
                local guestBudget = 12
                local step = math.max(1, math.floor(#allFloors / guestBudget))
                local spawnedList = State.glassCrystalMap[fAddr] or {}
                State.glassCrystalMap[fAddr] = spawnedList
                local gMs = 60
                for idx = 1, #allFloors, step do
                    if guestCreated >= guestBudget then break end
                    guestCreated = guestCreated + 1
                    local t = allFloors[idx]
                    DelayOnGameThread(gMs, function()
                        if State.levelEpoch ~= myEpoch or (not State.glassFieldHisms[fAddr]) then return end
                        local sc = { X = 11.0, Y = 11.0, Z = 5.5 }
                        local sp = { X = t.cx, Y = t.cy, Z = t.z - 3.0 }
                        local spawned = SpawnReplicatedDecorMesh(gs, smCls, gsStatics, mapOwner, m1.mesh, sp, math.random() * 6.283185, sc, myEpoch, rubyMat)
                        if Ctx.SafeIsValid(spawned) then spawnedList[#spawnedList + 1] = spawned end
                    end)
                    gMs = gMs + 95
                end
            end
        end
        LogAlwaysSafe("StageGimmick: Glass crystals proximity-stream armed (wide=true, totalF=%d, totalW=%d, totalR=%d, initInst=%d, rubyMat=%s, guestActors=%d)",
            #allFloors, #allWalls, #allRoofs, initAdded, tostring(State.wideGlassStream and State.wideGlassStream.matApplied), guestCreated)
        return initAdded
    end

    local radius = math.max(500.0, tonumber(effRadius) or 2000.0)
    local rSq = radius * radius
    local inFloors, inWalls, inRoofs = {}, {}, {}

    for i, t in ipairs(allFloors) do
        local key = "F_" .. tostring(i)
        if not State.glassTileClaimed[key] then
            local dx, dy, dz = t.cx - cx0, t.cy - cy0, (t.z + 50.0) - cz0
            local dSq = dx * dx + dy * dy + dz * dz
            if dSq <= rSq then inFloors[#inFloors + 1] = { t = t, dSq = dSq, key = key } end
        end
    end
    for i, w in ipairs(allWalls) do
        local key = "W_" .. tostring(i)
        if not State.glassTileClaimed[key] then
            local dx, dy, dz = w.cx - cx0, w.cy - cy0, (w.z + 115.0) - cz0
            local dSq = dx * dx + dy * dy + dz * dz
            if dSq <= rSq then inWalls[#inWalls + 1] = { w = w, dSq = dSq, key = key } end
        end
    end
    for i, rf in ipairs(allRoofs) do
        local key = "R_" .. tostring(i)
        if not State.glassTileClaimed[key] then
            local dx, dy, dz = rf.cx - cx0, rf.cy - cy0, rf.z - cz0
            local dSq = dx * dx + dy * dy + dz * dz
            if dSq <= rSq then inRoofs[#inRoofs + 1] = { rf = rf, dSq = dSq, key = key } end
        end
    end
    table.sort(inFloors, function(a, b) return a.dSq < b.dSq end)
    table.sort(inWalls, function(a, b) return a.dSq < b.dSq end)
    table.sort(inRoofs, function(a, b) return a.dSq < b.dSq end)

    local floorCnt = math.min(#inFloors, 320)
    local wallCnt  = math.min(#inWalls, 340)
    local roofCnt  = math.min(#inRoofs, 240)
    for i = 1, floorCnt do State.glassTileClaimed[inFloors[i].key] = fAddr end
    for i = 1, wallCnt do State.glassTileClaimed[inWalls[i].key] = fAddr end
    for i = 1, roofCnt do State.glassTileClaimed[inRoofs[i].key] = fAddr end
    if floorCnt == 0 and wallCnt == 0 and roofCnt == 0 then return 0 end

    local matApplied = false
    local fHisms = State.glassFieldHisms[fAddr] or {}
    State.glassFieldHisms[fAddr] = fHisms
    local SECTOR_CM = 2200.0
    local glassSectors = {}

    local function getGlassSectorIsm(x, y)
        local sk = string.format("%d_%d", math.floor((x or 0.0) / SECTOR_CM), math.floor((y or 0.0) / SECTOR_CM))
        local comp = glassSectors[sk]
        if not Ctx.SafeIsValid(comp) then
            comp = CreateDecorHism(gs, m1.mesh, 3.0, 2600, 3400)
            if Ctx.SafeIsValid(comp) then
                if Ctx.SafeIsValid(rubyMat) then
                    pcall(function()
                        local nMat = math.max(1, tonumber(comp:GetNumMaterials()) or 1)
                        for slot = 0, nMat - 1 do comp:SetMaterial(slot, rubyMat) end
                        matApplied = true
                    end)
                end
                glassSectors[sk] = comp
                fHisms[#fHisms + 1] = comp
            end
        end
        return comp
    end

    local sBase = 10.2
    local instAdded = 0

    local function queueCrystalRot(batches, sx, sy, sz, x, y, z, pitchDeg, yawDeg, rollDeg)
        local comp = getGlassSectorIsm(x, y)
        if not Ctx.SafeIsValid(comp) then return end
        local b = batches[comp]
        if not b then b = {}; batches[comp] = b end
        b[#b + 1] = {
            Rotation = MakeQuatFromEulerDeg(pitchDeg, yawDeg, rollDeg),
            Translation = { X = x, Y = y, Z = z },
            Scale3D = { X = sx, Y = sy, Z = sz },
        }
    end

    local function flushGlassBatches(batches)
        for comp, batch in pairs(batches) do
            instAdded = instAdded + FlushInstancesBatch(comp, batch)
        end
    end

    local function refreshGlassSectorBounds()
        for _, comp in pairs(glassSectors) do RefreshDecorComponentBounds(comp, 3.0, 2600, 3400) end
    end

    local GRID2 = { -0.48, 0.48 }
    local GRID1 = { 0.0 }
    local function addFloorRange(fromIdx, toIdx)
        if State.levelEpoch ~= myEpoch or (not State.glassFieldHisms[fAddr]) then return end
        local batches = {}
        for i = fromIdx, math.min(toIdx, floorCnt) do
            local t = inFloors[i].t
            local halfW = (t.tileW or 180.0) * 0.50
            local g = (i > 90) and GRID1 or GRID2
            local boost = (i > 90) and 1.24 or 1.0
            for _, gx in ipairs(g) do
                for _, gy in ipairs(g) do
                    local mxy = (0.88 + math.random() * 0.32) * boost
                    local mz = 0.42 + math.random() * 0.20
                    local jx = (math.random() * 0.26 - 0.13)
                    local jy = (math.random() * 0.26 - 0.13)
                    queueCrystalRot(batches, sBase * mxy, sBase * mxy, sBase * mz,
                        t.cx + (gx + jx) * halfW,
                        t.cy + (gy + jy) * halfW,
                        t.z - 5.0,
                        (math.random() * 2.0 - 1.0) * 16.0,
                        math.random() * 360.0,
                        (math.random() * 2.0 - 1.0) * 16.0)
                end
            end
        end
        flushGlassBatches(batches)
    end

    local WALL_Z_NEAR = { 0.26, 0.68 }
    local WALL_Z_FAR  = { 0.46 }
    local function addWallRange(fromIdx, toIdx)
        if State.levelEpoch ~= myEpoch or (not State.glassFieldHisms[fAddr]) then return end
        local batches = {}
        for i = fromIdx, math.min(toIdx, wallCnt) do
            local w = inWalls[i].w
            local halfW = (w.w or 180.0) * 0.48
            local wallH = math.max(180.0, w.h or 230.0)
            local baseYaw = math.atan(w.ny, w.nx) * 57.2957795
            local gZ = (i > 90) and WALL_Z_FAR or WALL_Z_NEAR
            local gA = (i > 120) and GRID1 or GRID2
            for _, sgn in ipairs({ 1.0, -1.0 }) do
                local yawFace = baseYaw + ((sgn < 0) and 180.0 or 0.0)
                for _, ga in ipairs(gA) do
                    for _, gz in ipairs(gZ) do
                        local mxy = (0.86 + math.random() * 0.30) * ((i > 120) and 1.24 or 1.0)
                        local mz = 0.36 + math.random() * 0.18
                        local along = (ga + (math.random() * 0.24 - 0.12)) * halfW
                        local zPos = w.z + (gz + (math.random() * 0.12 - 0.06)) * wallH
                        queueCrystalRot(batches, sBase * mxy, sBase * mxy, sBase * mz,
                            w.cx + w.tx * along + w.nx * (sgn * 3.0),
                            w.cy + w.ty * along + w.ny * (sgn * 3.0),
                            zPos,
                            86.0 + (math.random() * 2.0 - 1.0) * 14.0,
                            yawFace + (math.random() * 2.0 - 1.0) * 18.0,
                            math.random() * 360.0)
                    end
                end
            end
        end
        flushGlassBatches(batches)
    end

    local function addRoofRange(fromIdx, toIdx)
        if State.levelEpoch ~= myEpoch or (not State.glassFieldHisms[fAddr]) then return end
        local batches = {}
        for i = fromIdx, math.min(toIdx, roofCnt) do
            local rf = inRoofs[i].rf
            local halfW = (rf.tileW or 180.0) * 0.48
            local useSingle = (i > 70)
            local g = useSingle and GRID1 or GRID2
            local wideBoost = useSingle and 1.34 or 1.0
            for _, gx in ipairs(g) do
                for _, gy in ipairs(g) do
                    local mxy = (0.86 + math.random() * 0.28) * wideBoost
                    local mz = 0.28 + math.random() * 0.14
                    queueCrystalRot(batches, sBase * mxy, sBase * mxy, sBase * mz,
                        rf.cx + (gx + (math.random() * 0.22 - 0.11)) * halfW,
                        rf.cy + (gy + (math.random() * 0.22 - 0.11)) * halfW,
                        rf.z + 5.0,
                        180.0 + (math.random() * 2.0 - 1.0) * 12.0,
                        math.random() * 360.0,
                        (math.random() * 2.0 - 1.0) * 12.0)
                end
            end
        end
        flushGlassBatches(batches)
    end

    if floorCnt > 0 then addFloorRange(1, 8) end
    if wallCnt > 0 then addWallRange(1, 8) end
    if roofCnt > 0 then addRoofRange(1, 6) end
    refreshGlassSectorBounds()

    local dMs = 85
    local chunkStep = 12
    local function scheduleChunks(total, startAt, step, fn)
        local s = startAt
        while s <= total do
            local sI = s
            local eI = math.min(total, s + step - 1)
            local isLast = (eI >= total)
            DelayOnGameThread(dMs, function()
                fn(sI, eI)
                if isLast then refreshGlassSectorBounds() end
            end)
            s = eI + 1
            dMs = dMs + 85
        end
    end
    if floorCnt > 8 then scheduleChunks(floorCnt, 9, chunkStep, addFloorRange) end
    if wallCnt > 8 then scheduleChunks(wallCnt, 9, chunkStep, addWallRange) end
    if roofCnt > 6 then scheduleChunks(roofCnt, 7, chunkStep, addRoofRange) end

    -- 2. Vanilla Guests (Multiplayer only): replicated StaticMeshActor subset spanning center to outer radius edge
    local guestCreated = 0
    if HasRemoteGuests(gi) and floorCnt > 0 then
        local totalLive = 0
        for fa, list in pairs(State.glassCrystalMap) do
            local keep = {}
            for _, c in ipairs(list) do
                if IsActorAlive(c) then
                    keep[#keep + 1] = c
                    totalLive = totalLive + 1
                end
            end
            State.glassCrystalMap[fa] = (#keep > 0) and keep or nil
        end
        local guestBudget = math.min(12, math.max(0, 30 - totalLive))
        if guestBudget > 0 then
            local smCls = StaticFindObject("/Script/Engine.StaticMeshActor")
            local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
            local mapOwner = GetMapLifetimeOwner(gs)
            if Ctx.SafeIsValid(smCls) and Ctx.SafeIsValid(gsStatics) then
                local picks = {}
                local step = math.max(1, math.floor(floorCnt / guestBudget))
                for idx = 1, floorCnt, step do
                    if #picks >= guestBudget then break end
                    picks[#picks + 1] = inFloors[idx].t
                end
                local spawnedList = State.glassCrystalMap[fAddr] or {}
                State.glassCrystalMap[fAddr] = spawnedList
                local batchSz = 4
                local gMs = 20
                for startI = 1, #picks, batchSz do
                    local sI = startI
                    local eI = math.min(#picks, startI + batchSz - 1)
                    DelayOnGameThread(gMs, function()
                        if State.levelEpoch ~= myEpoch or (not State.glassFieldHisms[fAddr]) then return end
                        for k = sI, eI do
                            local t = picks[k]
                            local mult = 0.88 + math.random() * 0.35
                            local sc = { X = sBase * mult, Y = sBase * mult, Z = sBase * mult * 0.55 }
                            local sp = { X = t.cx, Y = t.cy, Z = t.z - 3.0 }
                            local spawned = SpawnReplicatedDecorMesh(gs, smCls, gsStatics, mapOwner, m1.mesh, sp, math.random() * 6.283185, sc, myEpoch, rubyMat)
                            if Ctx.SafeIsValid(spawned) then
                                spawnedList[#spawnedList + 1] = spawned
                            end
                        end
                    end)
                    gMs = gMs + 90
                end
                guestCreated = #picks
            end
        end
    end

    local hCnt = 0
    local hostHid = false
    pcall(function() if Ctx.SafeIsValid(State.decorHostActor) then hostHid = (State.decorHostActor.bHidden == true) end end)
    for _, comp in pairs(glassSectors) do
        pcall(function() if Ctx.SafeIsValid(comp) then hCnt = hCnt + (tonumber(comp:GetInstanceCount()) or 0) end end)
    end
    LogAlwaysSafe("StageGimmick: Glass crystals filled (radius=%.0fcm, F=%d, W=%d, R=%d, initInst=%d, hismCnt=%d, rubyMat=%s, hostHid=%s, guestActors=%d)",
        radius, floorCnt, wallCnt, roofCnt, instAdded, hCnt, tostring(matApplied), tostring(hostHid), guestCreated)
    return instAdded
end

local function RecordFieldForCleanup(kind, clsObj, loc)
    if not loc then return end
    local rx = math.floor((loc.X or 0.0) + 0.5)
    local ry = math.floor((loc.Y or 0.0) + 0.5)
    local rz = math.floor((loc.Z or 0.0) + 0.5)
    for _, rec in ipairs(State.spawnedFieldRecords) do
        if rec.kind == kind and rec.loc then
            local dx = (rec.loc.X or 0) - rx
            local dy = (rec.loc.Y or 0) - ry
            local dz = (rec.loc.Z or 0) - rz
            if (dx * dx + dy * dy + dz * dz) <= 25.0 then
                if (not Ctx.SafeIsValid(rec.cls)) and Ctx.SafeIsValid(clsObj) then rec.cls = clsObj end
                return
            end
        end
    end
    State.spawnedFieldRecords[#State.spawnedFieldRecords + 1] = {
        cls = clsObj,
        loc = { X = rx, Y = ry, Z = rz },
        kind = kind,
    }
end

local function IsLocalHostNearLoc(gi, loc, maxDist)
    if not loc then return false end
    local lp = GetLocalPawn(gi)
    local ploc = GetActorLocSafe(lp)
    if not ploc then return false end
    local dx = (ploc.X or 0.0) - (loc.X or 0.0)
    local dy = (ploc.Y or 0.0) - (loc.Y or 0.0)
    local d = maxDist or 1200.0
    return (dx * dx + dy * dy) < (d * d)
end

local function SpawnGlassSynced(gi, gs, loc, owner, count, offsetBaseIdx)
    if not Ctx.SafeIsValid(gs) or not loc then return 0 end
    local spawnedCnt = 0
    local cnt = ClampInt(count, 1, 3, 1)
    local startIdx = offsetBaseIdx or 1
    local r = M.GetRangeScale()
    local diff = 1
    pcall(function() diff = tonumber(gi.CurrentDificulty) or 1 end)
    local baseGlassR = ({ [0] = 1500.0, [1] = 2000.0, [2] = 2500.0, [3] = 3000.0 })[diff] or 2000.0
    local mapOwner = GetMapLifetimeOwner(gs)
    for i = 1, cnt do
        local rawLoc = OffsetLoc(loc, startIdx + i - 1)
        -- Exact integer cm coordinates so Host actor location == Guest actor location for ClientRelayActorEvent(Despawn)!
        local pLoc = {
            X = math.floor((rawLoc.X or 0.0) + 0.5),
            Y = math.floor((rawLoc.Y or 0.0) + 0.5),
            Z = math.floor((rawLoc.Z or 0.0) + 0.5),
        }
        local own = Ctx.SafeIsValid(mapOwner) and mapOwner or (Ctx.SafeIsValid(owner) and owner or GetLocalPawn(gi) or gs)
        -- Vanilla Level 7 BP_Magatama spawns NS_RomanGlassBurst at normal 1.0x scale right before SpawnMapGimick_Level7_Glass
        SpawnNiagaraSynced(gs, NS_GLASS_BURST_PATH, "nsGlassObj", pLoc, 1.0)
        local beforeMap = {}
        for _, fa in ipairs(CountLiveActors("BP_Level7_GlassFeald_C")) do
            beforeMap[fa:GetAddress()] = true
        end
        State.inHook = true
        local ok, err = pcall(function() gs:SpawnMapGimick_Level7_Glass(pLoc, own) end)
        State.inHook = false
        if ok then
            spawnedCnt = spawnedCnt + 1
            local newField = nil
            for _, fa in ipairs(CountLiveActors("BP_Level7_GlassFeald_C")) do
                if not beforeMap[fa:GetAddress()] then newField = fa; break end
            end
            local fldCls = nil
            if Ctx.SafeIsValid(newField) then
                TrackLiveZoneActor("glass", newField)
                State.glassFieldBornAt[newField:GetAddress()] = os.clock()
                pcall(function() fldCls = newField:GetClass() end)
            end
            if not Ctx.SafeIsValid(fldCls) then
                fldCls = StaticFindObject("/Game/BluePrints/Interaction/BP_Level7_GlassFeald.BP_Level7_GlassFeald_C")
            end
            RecordFieldForCleanup("glass", fldCls, pLoc)
            local isWide = IsKindMapWide("glass")
            SpawnGlassFloorCrystals(gi, gs, newField, pLoc, isWide and MAP_WIDE_RADIUS or (baseGlassR * r), isWide)
            local locStr = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", pLoc.X, pLoc.Y, pLoc.Z)
            BroadcastGameStateCall(gs, "SpawnMapGimick_Level7_Glass", { gs }, { locStr })
            ForEachRemoteGuestPC(function(pc) GuestSync.MarkFieldSeen(pc, "glass", pLoc) end)
            if i == 1 then
                -- Vanilla SpawnMapGimick_Level7_Glass uses 3D Attenuation_3x3Room+Around (~20m max).
                -- Play 2D for Host too when field deploys far away (e.g. Map-Wide stage start at map center or distant Guest Magatama)!
                local hostNear = IsLocalHostNearLoc(gi, pLoc, 1200.0)
                PlayGlobal2DSound(gs, SFX_L7_GLASS_PATH, "sfxGlassObj", hostNear, pLoc, 1200.0)
            end
            if isWide or math.abs(r - 1.0) > 0.01 then
                DelayOnGameThread(80, function()
                    local arr = FindAllOf("BP_Level7_GlassFeald_C")
                    if type(arr) == "table" then
                        for _, a in ipairs(arr) do ApplyRangeOrOffToActor(a, "glass", 10) end
                    end
                end)
            end
        else
            LogAlwaysSafe("StageGimmick WARN: SpawnMapGimick_Level7_Glass failed: %s", tostring(err))
        end
    end
    return spawnedCnt
end

local function DestroyMashVisualsForField(fAddr)
    local removed = 0
    local hList = State.mashFieldHisms[fAddr]
    if type(hList) == "table" then
        for _, h in ipairs(hList) do
            if DestroyDecorHism(h) then
                removed = removed + 1
            end
        end
    end
    State.mashFieldHisms[fAddr] = nil
    for sk, ownerAddr in pairs(State.mashTileClaimed) do
        if ownerAddr == fAddr then State.mashTileClaimed[sk] = nil end
    end
    local list = State.mashVisualMap[fAddr]
    if type(list) == "table" then
        for _, a in ipairs(list) do
            if DestroyDecorActorSynced(a) then
                removed = removed + 1
            end
        end
    end
    State.mashVisualMap[fAddr] = nil
    return removed
end

local function SpawnMashroomSynced(gi, gs, loc, owner, count, offsetBaseIdx)
    if not Ctx.SafeIsValid(gs) or not loc then return 0 end
    local spawnedCnt = 0
    local cnt = ClampInt(count, 1, 3, 1)
    local startIdx = offsetBaseIdx or 1
    local r = M.GetRangeScale()
    local mapOwner = GetMapLifetimeOwner(gs)
    for i = 1, cnt do
        local rawLoc = OffsetLoc(loc, startIdx + i - 1)
        -- Exact integer cm coordinates so Host actor location == Guest actor location for ClientRelayActorEvent(Despawn)!
        local pLoc = {
            X = math.floor((rawLoc.X or 0.0) + 0.5),
            Y = math.floor((rawLoc.Y or 0.0) + 0.5),
            Z = math.floor((rawLoc.Z or 0.0) + 0.5),
        }
        local own = Ctx.SafeIsValid(mapOwner) and mapOwner or (Ctx.SafeIsValid(owner) and owner or GetLocalPawn(gi) or gs)
        local beforeMap = {}
        for _, ma in ipairs(CountLiveActors("BP_Level8_MashroomArea_C")) do
            beforeMap[ma:GetAddress()] = true
        end
        State.inHook = true
        local ok, err = pcall(function() gs:SpawnMapGimick_Level8_Mashroom(pLoc, own) end)
        State.inHook = false
        if ok then
            spawnedCnt = spawnedCnt + 1
            local newField = nil
            for _, ma in ipairs(CountLiveActors("BP_Level8_MashroomArea_C")) do
                if not beforeMap[ma:GetAddress()] then newField = ma; break end
            end
            local fldCls = nil
            if Ctx.SafeIsValid(newField) then
                TrackLiveZoneActor("mashroom", newField)
                pcall(function() fldCls = newField:GetClass() end)
            end
            if not Ctx.SafeIsValid(fldCls) then
                fldCls = StaticFindObject("/Game/BluePrints/Interaction/BP_Level8_MashroomArea.BP_Level8_MashroomArea_C")
            end
            RecordFieldForCleanup("mashroom", fldCls, pLoc)
            -- Use ONLY native BP_Level8_MashroomArea_C spore Niagara mist + PointLight + MPC floor shader
            -- (no synthetic glowing 3D mushroom blobs glued to corridor walls/floors!)
            local locStr = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", pLoc.X, pLoc.Y, pLoc.Z)
            BroadcastGameStateCall(gs, "SpawnMapGimick_Level8_Mashroom", { gs }, { locStr })
            ForEachRemoteGuestPC(function(pc) GuestSync.MarkFieldSeen(pc, "mash", pLoc) end)
            if i == 1 then
                -- Vanilla BP_Level8_MashroomArea plays 3D Light_Mashoroom_Meta at pLoc; ensure Host & distant Guests hear Map-Wide start/far spawns!
                local hostNear = IsLocalHostNearLoc(gi, pLoc, 1200.0)
                PlayGlobal2DSound(gs, SFX_L8_MASH_PATH, "sfxMashObj", hostNear, pLoc, 1200.0)
            end
            if IsKindMapWide("mashroom") or math.abs(r - 1.0) > 0.01 then
                DelayOnGameThread(80, function()
                    local arr = FindAllOf("BP_Level8_MashroomArea_C")
                    if type(arr) == "table" then
                        for _, a in ipairs(arr) do ApplyRangeOrOffToActor(a, "mashroom", 11) end
                    end
                end)
            end
        else
            LogAlwaysSafe("StageGimmick WARN: SpawnMapGimick_Level8_Mashroom failed: %s", tostring(err))
        end
    end
    return spawnedCnt
end

local function TrimNewActorsToLimit(className, knownMap, allowedNew)
    local live = CountLiveActors(className)
    local newly = {}
    for _, a in ipairs(live) do
        if not knownMap[a:GetAddress()] then
            newly[#newly + 1] = a
        end
    end
    local removed = 0
    if #newly > allowedNew then
        for i = allowedNew + 1, #newly do
            local a = newly[i]
            if Ctx.SafeIsValid(a) then
                if className == "BP_Shadow_C" and a.Despawn then
                    pcall(function() a:Despawn() end)
                end
                DestroyActorSafe(a)
                removed = removed + 1
            end
        end
    end
    return removed, #newly
end

-- =============================================================================
-- 7. Level Scan, Forest Village Per-Area Exploding Mushroom & Magatama Pipeline
-- =============================================================================
-- Places/trims Level 8 Forest Village BP_ExploadMashroom_C (pumpkin-like pods)
-- across map areas on ANY Custom stage (enExploadMash==2) or custom count on
-- Level 8 (enExploadMash==1 & exploadMashCount>0). 100% Vanilla-Guest compatible:
-- BP_ExploadMashroom_C natively relays Expload via SC2_RelayPlacedEvent by Class + Loc!
-- Exact MapFloorSize enum table verified from Default__BP_MapGenerateManager_C
local MGM_FLOOR_SIZE_SPECS = {
    [1] = { tiles = 20, size = 160.0 },
    [2] = { tiles = 18, size = 180.0 },
    [3] = { tiles = 14, size = 230.0 },
    [4] = { tiles = 11, size = 300.0 },
}

-- Captures EVERY exact area-to-area doorway chokepoint (X, Y, Z, yaw) from BP_MapGenerateManager
-- using BOTH MapConectionTileLocation AND TileType == 8 (Enum_MapTileType::NewEnumerator6 = AreaConnection!)
-- + StairTopConectionTiles, safely iterating nested TArrays via ForEach / GetArrayNum / ipairs!
-- Orientation convention matching BP_ExploadMashroom_C (TriggerCollision local X=thin travel axis, Y=wide across doorway):
--   - X-border gate (East-West corridor) -> yaw = 0 deg
--   - Y-border gate (North-South corridor) -> yaw = 90 deg
local function CaptureAreaTransitionsFromMgm(mgm, forceOverwrite)
    if not Ctx or not Ctx.SafeIsValid(mgm) then return 0, 0, 0, 0 end
    if (not forceOverwrite) and State.capturedTransitionsEpoch == State.levelEpoch and #State.capturedTransitions > 0 then
        return #State.capturedTransitions, 0, 0, 0
    end
    local areaTilesPerSide = 14
    local areaTileCm = 230.0
    local mgmOrigin = nil
    local results = {}
    local cntMapCon, cntTile8, cntStair, areasSeen = 0, 0, 0, 0

    local function forEachArr(arr, cb)
        if not arr then return 0 end
        local n = 0
        pcall(function()
            if arr.ForEach then
                arr:ForEach(function(_, elem)
                    local v = nil
                    pcall(function() v = elem:get() end)
                    n = n + 1
                    cb(v or elem)
                end)
            end
        end)
        if n > 0 then return n end
        local cnt = CountTArraySafe(arr)
        if cnt > 0 then
            for i = 1, cnt do
                local okV, v = pcall(function() return arr[i] end)
                if okV and v ~= nil then
                    n = n + 1
                    cb(v)
                end
            end
        end
        if n == 0 and type(arr) == "table" then
            for _, v in ipairs(arr) do
                n = n + 1
                cb(v)
            end
        end
        return n
    end

    pcall(function()
        local floorSizeEnum = tonumber(mgm["Map Floor Size"]) or 0
        local spec = MGM_FLOOR_SIZE_SPECS[floorSizeEnum]
        if spec then
            areaTilesPerSide = spec.tiles
            areaTileCm = spec.size
        end
        pcall(function()
            local orig = mgm["Origine Location"]
            if orig and orig.X ~= nil then
                mgmOrigin = { X = tonumber(orig.X) or 0.0, Y = tonumber(orig.Y) or 0.0, Z = tonumber(orig.Z) or 0.0 }
            end
        end)
        State.capturedAreaSpec = { tiles = areaTilesPerSide, size = areaTileCm, origin = mgmOrigin }

        local getLocFn = mgm["GetTileLocationByTile/ArearIndex"]
        local function callGetTileLoc(ax, ay, tx, ty, aHgt)
            if getLocFn then
                local outTile = { X = 0.0, Y = 0.0, Z = 0.0 }
                local outBase = { X = 0.0, Y = 0.0, Z = 0.0 }
                local okC, r1, r2, r3 = pcall(function()
                    return getLocFn(mgm, { X = ax, Y = ay }, { X = tx, Y = ty }, aHgt, outTile, outBase, false)
                end)
                if not okC then
                    outTile = { X = 0.0, Y = 0.0, Z = 0.0 }
                    outBase = { X = 0.0, Y = 0.0, Z = 0.0 }
                    okC, r1, r2, r3 = pcall(function()
                        return getLocFn(mgm, { X = ax, Y = ay }, { X = tx, Y = ty }, aHgt, outTile, outBase, { false })
                    end)
                end
                if okC then
                    local failed = (r3 == true)
                    if not failed then
                        local vec = (type(outTile) == "table" and outTile.X ~= nil and (math.abs(outTile.X) + math.abs(outTile.Y) > 1.0)) and outTile
                            or (type(r1) == "table" and r1.X ~= nil and (math.abs(r1.X) + math.abs(r1.Y) > 1.0) and r1)
                            or nil
                        if vec then
                            return { X = tonumber(vec.X) or 0.0, Y = tonumber(vec.Y) or 0.0, Z = tonumber(vec.Z) or 0.0 }
                        end
                    end
                end
            end
            return nil
        end

        local areasArr = mgm.MapArearState
        local areaHeightByKey = {}
        local rawEdges = {} -- [canonicalEdgeKey] = { yaw = 0|90, src = "mapCon"|"tile8", pts = { { X, Y, Z }, ... } }
        local seenTileKey = {}
        -- BP_MapGenerateManager:GetTileLocationByTile/ArearIndex subtracts 1.0 from TileIndex (1-based: 1..areaTilesPerSide)!
        local minIdx = 1
        local maxIdx = areaTilesPerSide

        local function recordConnTile(ax, ay, tx, ty, aHgt, srcTag)
            local tk = string.format("%d_%d_%d_%d", ax, ay, tx, ty)
            if seenTileKey[tk] then return end
            seenTileKey[tk] = true
            local edgeKey, yawDeg
            if tx <= minIdx then
                edgeKey = string.format("X_%d_%d_%d", ax - 1, ay, ty)
                yawDeg = 0.0
            elseif tx >= maxIdx then
                edgeKey = string.format("X_%d_%d_%d", ax, ay, ty)
                yawDeg = 0.0
            elseif ty <= minIdx then
                edgeKey = string.format("Y_%d_%d_%d", ax, ay - 1, tx)
                yawDeg = 90.0
            elseif ty >= maxIdx then
                edgeKey = string.format("Y_%d_%d_%d", ax, ay, tx)
                yawDeg = 90.0
            else
                -- Interior non-border tile (not an area-to-area transition doorway) -> skip!
                return
            end
            local loc = callGetTileLoc(ax, ay, tx, ty, aHgt)
            if not loc then return end
            local bucket = rawEdges[edgeKey]
            if not bucket then
                bucket = { yaw = yawDeg, src = srcTag, pts = {} }
                rawEdges[edgeKey] = bucket
            end
            bucket.pts[#bucket.pts + 1] = loc
        end

        if areasArr then
            forEachArr(areasArr, function(st)
                if not st then return end
                areasSeen = areasSeen + 1
                local aIdx = nil
                pcall(function() aIdx = st.AreaIndex_4_6F3EAA414456DA43AEC1E08D55095335 end)
                local aHgt = 0
                pcall(function() aHgt = tonumber(st.AreaHight_9_A80ACC274B634F2009D6F1B70114348E) or 0 end)
                if aIdx and aIdx.X ~= nil then
                    areaHeightByKey[string.format("%d_%d", math.floor((tonumber(aIdx.X) or 0) + 0.5), math.floor((tonumber(aIdx.Y) or 0) + 0.5))] = aHgt
                end
                local cArr = nil
                pcall(function() cArr = st.MapConectionTileLocation_27_AF22F9F94045EED1F77ADA830BBEBFF0 end)
                forEachArr(cArr, function(v)
                    if v and v.X ~= nil then
                        local tx = math.floor((tonumber(v.X) or 0) + 0.5)
                        local ty = math.floor((tonumber(v.Y) or 0) + 0.5)
                        if tx == 0 or ty == 0 then minIdx = 0 end
                        if tx > maxIdx then maxIdx = tx end
                        if ty > maxIdx then maxIdx = ty end
                    end
                end)
            end)

            forEachArr(areasArr, function(st)
                if not st then return end
                local aIdx = nil
                pcall(function() aIdx = st.AreaIndex_4_6F3EAA414456DA43AEC1E08D55095335 end)
                if not aIdx or aIdx.X == nil then return end
                local aHgt = 0
                pcall(function() aHgt = tonumber(st.AreaHight_9_A80ACC274B634F2009D6F1B70114348E) or 0 end)
                local ax = math.floor((tonumber(aIdx.X) or 0.0) + 0.5)
                local ay = math.floor((tonumber(aIdx.Y) or 0.0) + 0.5)

                local cArr = nil
                pcall(function() cArr = st.MapConectionTileLocation_27_AF22F9F94045EED1F77ADA830BBEBFF0 end)
                forEachArr(cArr, function(ct)
                    if ct and ct.X ~= nil then
                        local tx = math.floor((tonumber(ct.X) or 0.0) + 0.5)
                        local ty = math.floor((tonumber(ct.Y) or 0.0) + 0.5)
                        recordConnTile(ax, ay, tx, ty, aHgt, "mapCon")
                    end
                end)

                local tsArr = nil
                pcall(function() tsArr = st.TileState_15_6AC9B84F47B60A76048610B6411BF948 end)
                forEachArr(tsArr, function(ts)
                    if not ts then return end
                    local tt = -1
                    pcall(function() tt = tonumber(ts.TileType_9_EFE0F2464C14A16305907BBBC6C4998B) or -1 end)
                    if tt == 8 then
                        local ti = nil
                        pcall(function() ti = ts.TileIndex_8_DC833EA440B2DCBEB169CC89AC251F32 end)
                        if ti and ti.X ~= nil then
                            local tx = math.floor((tonumber(ti.X) or 0.0) + 0.5)
                            local ty = math.floor((tonumber(ti.Y) or 0.0) + 0.5)
                            recordConnTile(ax, ay, tx, ty, aHgt, "tile8")
                        end
                    end
                end)
            end)

            for _, bucket in pairs(rawEdges) do
                local pts = bucket.pts
                local chosen = nil
                if #pts == 1 then
                    chosen = pts[1]
                elseif #pts >= 2 then
                    local p1, p2 = pts[1], pts[2]
                    if math.abs(p1.Z - p2.Z) <= 140.0 then
                        chosen = { X = (p1.X + p2.X) * 0.5, Y = (p1.Y + p2.Y) * 0.5, Z = (p1.Z + p2.Z) * 0.5 }
                    else
                        chosen = (p1.Z <= p2.Z) and p1 or p2
                    end
                end
                if chosen then
                    results[#results + 1] = {
                        X = chosen.X, Y = chosen.Y, Z = chosen.Z,
                        yaw = bucket.yaw, src = bucket.src,
                        rawPts = pts,
                    }
                    if bucket.src == "tile8" then cntTile8 = cntTile8 + 1 else cntMapCon = cntMapCon + 1 end
                end
            end
        end

        local stairArr = mgm.StairTopConectionTiles
        forEachArr(stairArr, function(st)
            if not st then return end
            local aIdx, tIdx = nil, nil
            pcall(function()
                aIdx = st.AreaIndex_3_E1E43AB44810B842C2BBEF8FA6881E0E
                tIdx = st.TileIndex_5_4373B2FB47DD4596BE58DA810293152A
            end)
            if (not aIdx) or (not tIdx) or aIdx.X == nil or tIdx.X == nil then return end
            local ax = math.floor((tonumber(aIdx.X) or 0.0) + 0.5)
            local ay = math.floor((tonumber(aIdx.Y) or 0.0) + 0.5)
            local tx = math.floor((tonumber(tIdx.X) or 0.0) + 0.5)
            local ty = math.floor((tonumber(tIdx.Y) or 0.0) + 0.5)
            local aHgt = areaHeightByKey[string.format("%d_%d", ax, ay)] or 0
            local loc = callGetTileLoc(ax, ay, tx, ty, aHgt)
            if loc then
                local yDeg = (ty <= minIdx or ty >= maxIdx) and 90.0 or 0.0
                results[#results + 1] = { X = loc.X, Y = loc.Y, Z = loc.Z, yaw = yDeg, src = "stair", rawPts = { loc } }
                cntStair = cntStair + 1
            end
        end)
    end)

    if #results > 0 then
        -- If an earlier hook (Set Staire Tiles) captured mapCon/tile8 and CleanupVals only added stairs, merge them!
        if State.capturedTransitionsEpoch == State.levelEpoch and (cntMapCon + cntTile8) == 0 and #State.capturedTransitions > 0 then
            for _, r in ipairs(results) do
                State.capturedTransitions[#State.capturedTransitions + 1] = r
            end
        else
            State.capturedTransitions = results
            State.capturedTransitionsEpoch = State.levelEpoch
        end
    end
    return cntMapCon, cntTile8, cntStair, areasSeen
end

local function SpawnExploadMashroomsForStage(gi, gs, myEpoch, attempt)
    if State.levelEpoch ~= myEpoch then return end
    if State.exploadMashPlacedEpoch == myEpoch then return end
    if not Ctx.SafeIsValid(gi) then gi = Ctx.GetGameInstance() end
    if not M.CanRun(gi) then return end
    if not Ctx.SafeIsValid(gs) then gs = Ctx.GetGameState() end
    if not Ctx.SafeIsValid(gs) then return end

    local s = M.GetSettings()
    local curLvl = tonumber(gi.CurrentLevel) or 0
    local mode = ClampInt(s.enExploadMash, 0, 2, 1)
    local reqCnt = ClampInt(s.exploadMashCount, 0, 60, 0)

    if mode == 0 then
        State.exploadMashPlacedEpoch = myEpoch
        State.exploadMashSpawnDoneEpoch = myEpoch
        for _, em in ipairs(CountLiveActors("BP_ExploadMashroom_C")) do
            ApplyRangeOrOffToActor(em, "expload_mash", curLvl)
        end
        return
    end
    if mode == 1 and curLvl ~= 11 then
        State.exploadMashPlacedEpoch = myEpoch
        State.exploadMashSpawnDoneEpoch = myEpoch
        return
    end
    if mode == 1 and curLvl == 11 and reqCnt == 0 then
        State.exploadMashPlacedEpoch = myEpoch
        State.exploadMashSpawnDoneEpoch = myEpoch
        for _, em in ipairs(CountLiveActors("BP_ExploadMashroom_C")) do
            ApplyRangeOrOffToActor(em, "expload_mash", curLvl)
        end
        return
    end

    local corrTiles = CollectCorridorTiles(gs)
    local allFloorTiles = CollectFloorTiles(gs)
    local geo = CollectAllMapGeometry(gs)
    local geoFloors = (geo and geo.floors) or {}
    if #allFloorTiles == 0 and #geoFloors == 0 then
        local tries = (attempt or 0) + 1
        if tries <= 4 then
            DelayOnGameThread(1200, function()
                SpawnExploadMashroomsForStage(Ctx.GetGameInstance(), Ctx.GetGameState(), myEpoch, tries)
            end)
        end
        return
    end

    State.exploadMashPlacedEpoch = myEpoch

    local existing = CountLiveActors("BP_ExploadMashroom_C")
    local existingLocs = {}
    for _, em in ipairs(existing) do
        local el = GetActorLocSafe(em)
        if el then existingLocs[#existingLocs + 1] = el end
    end

    -- Resolve Start Room safe zone (never place exploding mushrooms inside the spawn room!)
    local startLoc = nil
    pcall(function()
        local mgm = gs.MapGenerateManagerRef
        if not Ctx.SafeIsValid(mgm) then mgm = FindFirstOf("BP_MapGenerateManager_C") end
        if Ctx.SafeIsValid(mgm) and Ctx.SafeIsValid(mgm["Player Start Actor"]) then
            startLoc = GetActorLocSafe(mgm["Player Start Actor"])
        end
    end)
    if not startLoc then
        startLoc = GetActorLocSafe(GetLocalPawn(gi))
    end

    -- If Level 8 vanilla hubs already exceed user's custom count, trim excess evenly (farthest first)
    -- Never sort invalid/nil-location actors first (use math.huge so live pumpkins are never trimmed in favor of dead ones!).
    if reqCnt > 0 and #existing > reqCnt then
        local ordered = {}
        for _, em in ipairs(existing) do
            local el = GetActorLocSafe(em)
            local d2 = (el and startLoc) and DistSq2D(el, startLoc) or (el and 0.0 or math.huge)
            ordered[#ordered + 1] = { actor = em, loc = el, d2 = d2 }
        end
        table.sort(ordered, function(a, b) return a.d2 < b.d2 end)
        local trimmed = 0
        for i = reqCnt + 1, #ordered do
            local rec = ordered[i]
            if IsActorAlive(rec.actor) then
                local cls = nil
                pcall(function() cls = rec.actor:GetClass() end)
                if Ctx.SafeIsValid(cls) and rec.loc then
                    State.removedVanillaExpload[#State.removedVanillaExpload + 1] = { cls = cls, loc = rec.loc }
                end
                BroadcastActorEvent(rec.actor, "K2_DestroyActor", {}, {})
                DestroyActorSafe(rec.actor)
                if Ctx.SafeIsValid(cls) and rec.loc then
                    local cRef, lRef = cls, rec.loc
                    DelayOnGameThread(250, function()
                        if State.levelEpoch == myEpoch then
                            ForEachRemoteGuestPC(function(pc)
                                EnqueueGuestRpc(pc, function(qpc)
                                    if Ctx.SafeIsValid(cRef) then
                                        pcall(function() qpc:ClientRelayActorEvent(cRef, FName(""), lRef, FName("K2_DestroyActor"), {}, {}) end)
                                    end
                                end, myEpoch, 1, false)
                            end)
                        end
                    end)
                end
                trimmed = trimmed + 1
            end
        end
        for i = 1, reqCnt do
            if IsActorAlive(ordered[i].actor) then
                ApplyRangeOrOffToActor(ordered[i].actor, "expload_mash", curLvl)
            end
        end
        State.exploadMashSpawnDoneEpoch = myEpoch
        LogAlwaysSafe("StageGimmick: ExploadMashroom trimmed %d -> %d (lvl=%d)", #existing, reqCnt, curLvl)
        Ctx.Notify(T("[숲의 마을 기믹] 구역 폭발 버섯(호박) %d개로 조정", reqCnt), 0)
        return
    end

    -- Helper: O(1) snap Z to exact nearby floor surface (wide 480cm radius, stays within +-115cm so never jumps floors!)
    local geoGrid = geo and geo.grid or nil
    local geoCellCm = (geo and geo.cellCm) or 2000.0
    local geoFloorByTrans = (geo and geo.floorByTrans) or nil
    local geoFloorOffX = (geo and tonumber(geo.floorOffX)) or 0.0
    local geoFloorOffY = (geo and tonumber(geo.floorOffY)) or 0.0

    local function snapFloorZ(x, y, fallbackZ)
        local refZ = fallbackZ or 0.0
        local bestZ = refZ
        local bestD2 = 480.0 * 480.0
        if geoGrid then
            local gx0 = math.floor(x / geoCellCm)
            local gy0 = math.floor(y / geoCellCm)
            for gx = gx0 - 1, gx0 + 1 do
                for gy = gy0 - 1, gy0 + 1 do
                    local cell = geoGrid[string.format("%d_%d", gx, gy)]
                    if cell then
                        for _, rec in ipairs(cell.floors) do
                            local gf = rec.t
                            if math.abs((gf.z or 0.0) - refZ) <= 115.0 then
                                local dx, dy = (gf.cx or 0.0) - x, (gf.cy or 0.0) - y
                                local d2 = dx * dx + dy * dy
                                if d2 < bestD2 then
                                    bestD2 = d2
                                    bestZ = gf.z or bestZ
                                end
                            end
                        end
                    end
                end
            end
        elseif #geoFloors > 0 then
            for _, gf in ipairs(geoFloors) do
                if math.abs((gf.z or 0.0) - refZ) <= 115.0 then
                    local dx, dy = (gf.cx or 0.0) - x, (gf.cy or 0.0) - y
                    local d2 = dx * dx + dy * dy
                    if d2 < bestD2 then
                        bestD2 = d2
                        bestZ = gf.z or bestZ
                    end
                end
            end
        end
        return bestZ
    end

    -- Exact O(1) conversion from BP_MapGenerateManager GetTileLocation (corner-pivoted Translation!)
    -- to the EXACT rendered floor tile geometric center (f.cx, f.cy, f.z) -> eliminates the (-90,-90) Rainy Corridor wall-corner offset!
    local function resolveRawTileToCenter(rp)
        local rx, ry, rz = tonumber(rp.X) or 0.0, tonumber(rp.Y) or 0.0, tonumber(rp.Z) or 0.0
        if geoFloorByTrans then
            local bx = math.floor(rx / 20.0 + 0.5)
            local by = math.floor(ry / 20.0 + 0.5)
            local bz = math.floor(rz / 100.0 + 0.5)
            local bestF, bestD2 = nil, 40.0 * 40.0
            for dx = -1, 1 do
                for dy = -1, 1 do
                    for dz = -1, 1 do
                        local f = geoFloorByTrans[string.format("%d_%d_%d", bx + dx, by + dy, bz + dz)]
                        if f and math.abs((f.z or 0.0) - rz) <= 125.0 then
                            local ex, ey = (f.tx or 0.0) - rx, (f.ty or 0.0) - ry
                            local d2 = ex * ex + ey * ey
                            if d2 < bestD2 then
                                bestD2 = d2
                                bestF = f
                            end
                        end
                    end
                end
            end
            if bestF then
                return { X = bestF.cx, Y = bestF.cy, Z = bestF.z, matched = true }
            end
        end
        return { X = rx + geoFloorOffX, Y = ry + geoFloorOffY, Z = rz, matched = false }
    end

    local function isTooCloseToStart(x, y, z)
        if not startLoc then return false end
        if math.abs((z or 0.0) - (startLoc.Z or 0.0)) > 220.0 then return false end
        local dx, dy = x - (startLoc.X or 0.0), y - (startLoc.Y or 0.0)
        return (dx * dx + dy * dy) < (300.0 * 300.0)
    end

    local function isTooCloseToList(list, x, y, z, minDist)
        local m2 = minDist * minDist
        for _, p in ipairs(list) do
            if math.abs((z or 0.0) - (p.Z or 0.0)) <= 200.0 then
                local dx, dy = x - (p.X or 0.0), y - (p.Y or 0.0)
                if (dx * dx + dy * dy) < m2 then return true end
            end
        end
        return false
    end

    -- Harvest EVERY area-to-area transition corridor ("구역 이동하는 쪽") across ALL stages!
    -- Combines ALL 3 sources:
    --   1) BP_MapGenerateManager.MapArearState (MapConectionTileLocation + TileType==8) + StairTopConectionTiles
    --   2) ALL Native Hub & StairSet actors (resolving floor component center + exact doorway Yaw!)
    --   3) O(N) exact GetTileLocationByTile/ArearIndex Area-Border Plane bridge detector (ALWAYS runs if mapCon+tile8==0!)
    local transitionPoints = {}
    local cntMapCon, cntTile8, cntStair, cntHubs, cntGeo = 0, 0, 0, 0, 0

    local function pushUniqueTransition(x, y, z, yawDeg, snapExistingRadius, srcTag)
        if not x or not y or not z then return false end
        if isTooCloseToStart(x, y, z) then return false end
        local mergeR = snapExistingRadius or 210.0
        local mergeR2 = mergeR * mergeR
        for _, tp in ipairs(transitionPoints) do
            if math.abs((tp.Z or 0.0) - z) <= 180.0 then
                local dx, dy = (tp.X or 0.0) - x, (tp.Y or 0.0) - y
                if (dx * dx + dy * dy) <= mergeR2 then
                    if snapExistingRadius then
                        tp.X, tp.Y, tp.Z = x, y, z
                        if yawDeg ~= nil then tp.yaw = yawDeg end
                        tp.fromHub = true
                    else
                        tp.X = (tp.X + x) * 0.5
                        tp.Y = (tp.Y + y) * 0.5
                        tp.Z = (tp.Z + z) * 0.5
                    end
                    return false
                end
            end
        end
        transitionPoints[#transitionPoints + 1] = {
            X = x, Y = y, Z = z,
            yaw = yawDeg or 0.0,
            fromHub = (snapExistingRadius ~= nil),
            src = srcTag or "edge",
        }
        return true
    end

    local areaTilesPerSide = (State.capturedAreaSpec and State.capturedAreaSpec.tiles) or 14
    local areaTileCm = (State.capturedAreaSpec and State.capturedAreaSpec.size) or ((#geoFloors > 0 and tonumber(geoFloors[1].tileW)) or 230.0)
    local mgmRef = gs.MapGenerateManagerRef
    if not Ctx.SafeIsValid(mgmRef) then mgmRef = FindFirstOf("BP_MapGenerateManager_C") end
    if Ctx.SafeIsValid(mgmRef) then
        pcall(function()
            local fsEnum = tonumber(mgmRef["Map Floor Size"]) or 0
            local spec = MGM_FLOOR_SIZE_SPECS[fsEnum]
            if spec then
                areaTilesPerSide = spec.tiles
                areaTileCm = spec.size
            end
        end)
    end

    -- Source 1: Authoritative MapArearState (MapConectionTileLocation + TileType==8) + StairTopConectionTiles
    -- Convert EVERY raw GetTileLocation corner endpoint to its EXACT rendered floor center (f.cx, f.cy, f.z) BEFORE computing midpoint & Yaw!
    if State.capturedTransitionsEpoch ~= State.levelEpoch or #State.capturedTransitions == 0 then
        if Ctx.SafeIsValid(mgmRef) then
            CaptureAreaTransitionsFromMgm(mgmRef, true)
            if State.capturedAreaSpec then
                areaTilesPerSide = State.capturedAreaSpec.tiles or areaTilesPerSide
                areaTileCm = State.capturedAreaSpec.size or areaTileCm
            end
        end
    end
    if State.capturedTransitionsEpoch == State.levelEpoch and #State.capturedTransitions > 0 then
        for _, ct in ipairs(State.capturedTransitions) do
            local cx, cy, cz, cYaw = ct.X, ct.Y, ct.Z, ct.yaw
            if type(ct.rawPts) == "table" and #ct.rawPts >= 1 then
                local r1 = resolveRawTileToCenter(ct.rawPts[1])
                if #ct.rawPts >= 2 then
                    local r2 = resolveRawTileToCenter(ct.rawPts[2])
                    if math.abs(r1.Z - r2.Z) <= 140.0 then
                        local dX = math.abs(r2.X - r1.X)
                        local dY = math.abs(r2.Y - r1.Y)
                        if (dX + dY) >= 40.0 then
                            -- Derive exact world travel axis directly from the 2 adjacent floor centers!
                            cYaw = (dX >= dY) and 0.0 or 90.0
                        end
                        if (dX + dY) <= (areaTileCm * 1.6) then
                            cx = (r1.X + r2.X) * 0.5
                            cy = (r1.Y + r2.Y) * 0.5
                            cz = (r1.Z + r2.Z) * 0.5
                        else
                            -- Wide gap between areas: place cleanly on the matched area-entrance floor tile
                            local pickR = r1.matched and r1 or (r2.matched and r2 or r1)
                            cx, cy, cz = pickR.X, pickR.Y, pickR.Z
                        end
                    else
                        local pickR = (r1.Z <= r2.Z) and r1 or r2
                        cx, cy, cz = pickR.X, pickR.Y, pickR.Z
                    end
                else
                    cx, cy, cz = r1.X, r1.Y, r1.Z
                end
            else
                local r1 = resolveRawTileToCenter(ct)
                cx, cy, cz = r1.X, r1.Y, r1.Z
            end
            if pushUniqueTransition(cx, cy, cz, cYaw, nil, ct.src) then
                if ct.src == "stair" then cntStair = cntStair + 1
                elseif ct.src == "tile8" then cntTile8 = cntTile8 + 1
                else cntMapCon = cntMapCon + 1 end
            end
        end
    end

    -- Source 2: ALWAYS merge ALL native Corridor Hub actors using their TRUE GEOMETRIC FLOOR CENTER (X, Y)
    -- and WALKABLE ACTOR Z (NOT Floor_180x180_Sinsi's Z=-80/-310 slab bottom, which buried School pumpkins underground!).
    local HUB_FLOOR_PROPS = {
        "Floor_180x180_Sinsi", "Floor_180x180_Minasoko", "Floor_230x230_Jyukai_Inner",
        "CorridorHubSet_School", "Hub_1F", "Hub_2F", "Hub_Staire", "AreaConection_Minasoko_1",
    }
    local function getCompGeometricCenter(comp, actorFallbackZ)
        if not Ctx.SafeIsValid(comp) then return nil, nil end
        local res, compW = nil, nil
        pcall(function()
            if comp.K2_GetComponentToWorld then
                local cXf = comp:K2_GetComponentToWorld()
                if cXf and cXf.Translation then
                    local ox, oy = 0.0, 0.0
                    local mesh = comp.StaticMesh
                    if Ctx.SafeIsValid(mesh) and mesh.GetBounds then
                        local b = mesh:GetBounds()
                        if b and b.Origin then
                            ox = tonumber(b.Origin.X) or 0.0
                            oy = tonumber(b.Origin.Y) or 0.0
                        end
                        if b and b.BoxExtent then
                            local ex = math.abs(tonumber(b.BoxExtent.X) or 0.0)
                            local ey = math.abs(tonumber(b.BoxExtent.Y) or 0.0)
                            local mW = math.min(ex, ey) * 2.0
                            if mW >= 140.0 and mW <= 260.0 then compW = mW end
                        end
                    end
                    local wx, wy = TransformLocalPointByXf(cXf, ox, oy, 0.0)
                    local compZ = tonumber(cXf.Translation.Z) or 0.0
                    -- Hub floor slabs (Floor_180x180_Sinsi Z=-80, Floor_230x230_Jyukai_Inner Z=-50/-30/-20) sit BELOW walkable Z!
                    -- Use parent Hub Actor's walkable Z whenever the floor mesh pivot sits underneath it!
                    local wz = (actorFallbackZ ~= nil and compZ < actorFallbackZ - 8.0) and actorFallbackZ or compZ
                    if math.abs(wx) + math.abs(wy) > 1.0 then
                        res = { X = wx, Y = wy, Z = wz }
                    end
                end
            end
        end)
        if not res then
            pcall(function()
                local ksl = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
                if Ctx.SafeIsValid(ksl) and ksl.GetComponentBounds then
                    local outO = { X = 0.0, Y = 0.0, Z = 0.0 }
                    local outE = { X = 0.0, Y = 0.0, Z = 0.0 }
                    local okB, r1 = pcall(ksl.GetComponentBounds, ksl, comp, outO, outE, 0.0)
                    local v = (type(outO) == "table" and (math.abs(outO.X or 0) + math.abs(outO.Y or 0) > 1.0)) and outO
                        or (type(r1) == "table" and (math.abs(r1.X or 0) + math.abs(r1.Y or 0) > 1.0) and r1)
                        or nil
                    if okB and v then
                        local z0 = actorFallbackZ
                        if z0 == nil then
                            z0 = tonumber(v.Z) or 0.0
                            pcall(function()
                                local cl = comp:K2_GetComponentLocation()
                                if cl and cl.Z ~= nil then z0 = tonumber(cl.Z) or z0 end
                            end)
                        end
                        res = { X = tonumber(v.X) or 0.0, Y = tonumber(v.Y) or 0.0, Z = z0 }
                    end
                end
            end)
        end
        return res, compW
    end

    for _, hubCls in ipairs({
        "BP_Level1_CorridorHubSet_C",
        "BP_Level5_CorridorHubSet_C",
        "BP_Level9_CorridorHubSet_C",
        "BP_Level8_Hub1F_C",
        "BP_Level8_Hub2F_C",
        "BP_Level8_StaireHub_C",
    }) do
        for _, ha in ipairs(CountLiveActors(hubCls)) do
            local actorLoc = GetActorLocSafe(ha)
            local actorZ = actorLoc and actorLoc.Z or nil
            local hl, hubW = nil, nil
            pcall(function()
                for _, fp in ipairs(HUB_FLOOR_PROPS) do
                    local comp = ha[fp]
                    if Ctx.SafeIsValid(comp) then
                        hl, hubW = getCompGeometricCenter(comp, actorZ)
                        if hl then
                            if (not hubW) and fp:find("180", 1, true) then hubW = 180.0 end
                            break
                        end
                    end
                end
            end)
            if not hl then hl = actorLoc end
            if hl then
                if actorZ ~= nil and hl.Z < actorZ - 8.0 then hl.Z = actorZ end
                local hYaw = nil
                pcall(function()
                    if ha.K2_GetActorRotation then
                        local rot = ha:K2_GetActorRotation()
                        if rot and rot.Yaw ~= nil then hYaw = tonumber(rot.Yaw) end
                    end
                end)
                if pushUniqueTransition(hl.X, hl.Y, hl.Z, hYaw, 380.0, "hub") then
                    transitionPoints[#transitionPoints].corridorW = hubW
                    cntHubs = cntHubs + 1
                elseif hubW then
                    -- Keep hubW on snapped entry too
                    for _, tp in ipairs(transitionPoints) do
                        if tp.fromHub and math.abs((tp.X or 0) - hl.X) < 5.0 and math.abs((tp.Y or 0) - hl.Y) < 5.0 then
                            tp.corridorW = hubW
                            break
                        end
                    end
                end
            end
        end
    end

    -- Also snap StairSet hubs (Level 1/5/9 height transitions) onto flat walkway floor tiles at BOTH stair floor levels!
    for _, stCls in ipairs({ "BP_Level1_StaireSet_C", "BP_Level5_StaireSet_C", "BP_Level9_StaireSet_C" }) do
        for _, sa in ipairs(CountLiveActors(stCls)) do
            local actorLoc = GetActorLocSafe(sa)
            local actorZ = actorLoc and actorLoc.Z or nil
            local sl = nil
            pcall(function()
                local comp = sa.StaireSet_School or sa.StaireSet_Sinsi or sa.Staire_Suiryutei
                if Ctx.SafeIsValid(comp) then sl = select(1, getCompGeometricCenter(comp, actorZ)) end
            end)
            if not sl then sl = actorLoc end
            if sl then
                if actorZ ~= nil and sl.Z < actorZ - 8.0 then sl.Z = actorZ end
                local sYaw = nil
                pcall(function()
                    if sa.K2_GetActorRotation then
                        local rot = sa:K2_GetActorRotation()
                        if rot and rot.Yaw ~= nil then sYaw = tonumber(rot.Yaw) end
                    end
                end)
                local function snapStairFloor(targetZ)
                    local bestT, bestD2 = nil, 460.0 * 460.0
                    if geoGrid then
                        local gx0 = math.floor(sl.X / geoCellCm)
                        local gy0 = math.floor(sl.Y / geoCellCm)
                        for gx = gx0 - 1, gx0 + 1 do
                            for gy = gy0 - 1, gy0 + 1 do
                                local cell = geoGrid[string.format("%d_%d", gx, gy)]
                                if cell then
                                    for _, rec in ipairs(cell.floors) do
                                        local f = rec.t
                                        if math.abs((f.z or 0.0) - targetZ) <= 105.0 then
                                            local dx, dy = (f.cx or 0.0) - sl.X, (f.cy or 0.0) - sl.Y
                                            local d2 = dx * dx + dy * dy
                                            if d2 >= (80.0 * 80.0) and d2 < bestD2 then
                                                bestD2 = d2
                                                bestT = { X = f.cx, Y = f.cy, Z = f.z }
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    elseif #corrTiles > 0 then
                        for _, ct in ipairs(corrTiles) do
                            if math.abs((ct.Z or 0.0) - targetZ) <= 115.0 then
                                local dx, dy = (ct.X or 0.0) - sl.X, (ct.Y or 0.0) - sl.Y
                                local d2 = dx * dx + dy * dy
                                if d2 < bestD2 then
                                    bestD2 = d2
                                    bestT = ct
                                end
                            end
                        end
                    end
                    if bestT then
                        if pushUniqueTransition(tonumber(bestT.X) or sl.X, tonumber(bestT.Y) or sl.Y, tonumber(bestT.Z) or targetZ, sYaw, 280.0, "hub") then
                            cntHubs = cntHubs + 1
                        end
                    end
                end
                -- Snap BOTH base floor AND adjacent upper/lower connected floor (+230 / -230cm) around the staircase!
                snapStairFloor(sl.Z)
                snapStairFloor(sl.Z + 230.0)
                snapStairFloor(sl.Z - 230.0)
            end
        end
    end

    -- Build walkable fallback pool
    local primaryPool = {}
    local srcList = (#corrTiles >= 6) and corrTiles or allFloorTiles
    for _, t in ipairs(srcList) do
        local x, y, z = tonumber(t.X) or 0.0, tonumber(t.Y) or 0.0, tonumber(t.Z) or 0.0
        if not isTooCloseToStart(x, y, z) then
            primaryPool[#primaryPool + 1] = { X = x, Y = y, Z = z }
        end
    end
    if #primaryPool == 0 and #geoFloors > 0 then
        for _, gf in ipairs(geoFloors) do
            local x, y, z = tonumber(gf.cx) or 0.0, tonumber(gf.cy) or 0.0, tonumber(gf.z) or 0.0
            if not isTooCloseToStart(x, y, z) then
                primaryPool[#primaryPool + 1] = { X = x, Y = y, Z = z }
            end
        end
    end

    -- Source 3: O(N) Multi-Floor Exact Area-Border Plane Bridge Detector via GetTileLocationByTile/ArearIndex!
    -- Runs whenever MapArearState yielded 0 horizontal borders OR any multi-floor Z layer (1F/2F/B1F) still has 0 transitions!
    -- Uses 1-based TileIndex (1..areaTilesPerSide) + geoFloorOffX/Y center offset so borders align dead-on across EVERY floor!
    local floorZCounts = {}
    for _, gf in ipairs(geoFloors) do
        local zb = math.floor((tonumber(gf.z) or 0.0) / 100.0 + 0.5) * 100
        floorZCounts[zb] = (floorZCounts[zb] or 0) + 1
    end
    local missingFloorLayer = false
    for zb, cntF in pairs(floorZCounts) do
        if cntF >= 40 then
            local hasTpOnZ = false
            for _, tp in ipairs(transitionPoints) do
                if math.abs((tonumber(tp.Z) or 0.0) - zb) <= 115.0 then
                    hasTpOnZ = true
                    break
                end
            end
            if not hasTpOnZ then
                missingFloorLayer = true
                break
            end
        end
    end

    if ((cntMapCon + cntTile8) == 0 or missingFloorLayer) and Ctx.SafeIsValid(mgmRef) and (#geoFloors > 0 or #primaryPool > 0) then
        pcall(function()
            local getLocFn = mgmRef["GetTileLocationByTile/ArearIndex"]
            if not getLocFn then return end
            local function qTile(ax, ay, tx, ty)
                local outT = { X = 0.0, Y = 0.0, Z = 0.0 }
                local outB = { X = 0.0, Y = 0.0, Z = 0.0 }
                local okC, r1, _, r3 = pcall(function()
                    return getLocFn(mgmRef, { X = ax, Y = ay }, { X = tx, Y = ty }, 0, outT, outB, false)
                end)
                if not okC then
                    outT = { X = 0.0, Y = 0.0, Z = 0.0 }
                    outB = { X = 0.0, Y = 0.0, Z = 0.0 }
                    okC, r1, _, r3 = pcall(function()
                        return getLocFn(mgmRef, { X = ax, Y = ay }, { X = tx, Y = ty }, 0, outT, outB, { false })
                    end)
                end
                if okC and r3 ~= true then
                    local v = (type(outT) == "table" and outT.X ~= nil and (math.abs(outT.X) + math.abs(outT.Y) > 1.0)) and outT
                        or (type(r1) == "table" and r1.X ~= nil and (math.abs(r1.X) + math.abs(r1.Y) > 1.0) and r1)
                        or nil
                    if v then
                        -- Convert corner-pivoted GetTileLocation output to exact floor center matching geoFloors (cx, cy)!
                        return {
                            X = (tonumber(v.X) or 0.0) + geoFloorOffX,
                            Y = (tonumber(v.Y) or 0.0) + geoFloorOffY,
                            Z = tonumber(v.Z) or 0.0,
                        }
                    end
                end
                return nil
            end

            -- GetTileLocationByTile/ArearIndex uses 1-based TileIndex (1..areaTilesPerSide)!
            local maxIdx = math.max(2, areaTilesPerSide)
            local borders = {} -- { axis="X"|"Y", cA=num, cB=num, mid=num, yaw=0|90 }
            local function addBorderBetween(ax1, ay1, ax2, ay2)
                local bestPair, bestD = nil, 1e12
                local edges = { 1, maxIdx }
                for _, t1 in ipairs(edges) do
                    local p1 = (ax1 ~= ax2) and qTile(ax1, ay1, t1, 1) or qTile(ax1, ay1, 1, t1)
                    if p1 then
                        for _, t2 in ipairs(edges) do
                            local p2 = (ax1 ~= ax2) and qTile(ax2, ay2, t2, 1) or qTile(ax2, ay2, 1, t2)
                            if p2 then
                                local dx, dy = math.abs(p1.X - p2.X), math.abs(p1.Y - p2.Y)
                                local d = dx + dy
                                if d > 20.0 and d < bestD then
                                    bestD = d
                                    local isX = (dx >= dy)
                                    bestPair = {
                                        axis = isX and "X" or "Y",
                                        cA = isX and p1.X or p1.Y,
                                        cB = isX and p2.X or p2.Y,
                                        mid = isX and ((p1.X + p2.X) * 0.5) or ((p1.Y + p2.Y) * 0.5),
                                        yaw = isX and 0.0 or 90.0,
                                    }
                                end
                            end
                        end
                    end
                end
                if bestPair and bestD <= (areaTileCm * 5.0) then
                    borders[#borders + 1] = bestPair
                end
            end

            for idx = 0, 5 do
                addBorderBetween(idx, 0, idx + 1, 0)
                addBorderBetween(0, idx, 0, idx + 1)
            end

            if #borders > 0 then
                local floorSrc = {}
                if #geoFloors > 0 then
                    for _, gf in ipairs(geoFloors) do
                        floorSrc[#floorSrc + 1] = { X = gf.cx or 0.0, Y = gf.cy or 0.0, Z = gf.z or 0.0 }
                    end
                else
                    floorSrc = primaryPool
                end
                local band = math.max(70.0, areaTileCm * 0.55)
                local perpTol = math.max(85.0, areaTileCm * 0.65)
                for _, bd in ipairs(borders) do
                    local sideA, sideB = {}, {}
                    for _, ft in ipairs(floorSrc) do
                        local c = (bd.axis == "X") and ft.X or ft.Y
                        if math.abs(c - bd.cA) <= band then
                            sideA[#sideA + 1] = ft
                        elseif math.abs(c - bd.cB) <= band then
                            sideB[#sideB + 1] = ft
                        end
                    end
                    for _, ta in ipairs(sideA) do
                        local pa = (bd.axis == "X") and ta.Y or ta.X
                        for _, tb in ipairs(sideB) do
                            local pb = (bd.axis == "X") and tb.Y or tb.X
                            if math.abs(pa - pb) <= perpTol and math.abs(ta.Z - tb.Z) <= 115.0 then
                                local mx = (bd.axis == "X") and bd.mid or ((ta.X + tb.X) * 0.5)
                                local my = (bd.axis == "Y") and bd.mid or ((ta.Y + tb.Y) * 0.5)
                                local mz = (ta.Z + tb.Z) * 0.5
                                if pushUniqueTransition(mx, my, mz, bd.yaw, nil, "geo") then
                                    cntGeo = cntGeo + 1
                                end
                                break
                            end
                        end
                    end
                end
            end
        end)
    end

    if #transitionPoints == 0 and #primaryPool == 0 then return end

    -- Validate every candidate against REAL generated walls & floors using the O(1) 2D geo grid!
    --   1) Rejects walled-off MapConectionTileLocation candidates & open-room tiles (fixes Rainy Corridor 130->~35 real chokepoints!)
    --   2) Snaps EVERY surviving chokepoint (Hubs & flat doors) dead-center between left/right corridor walls (ZERO wall clipping!)
    --   3) Measures true corridor width (180cm vs 230cm) & sets exact doorway Yaw!
    local filteredTransitions = {}
    local rejectedBlocked, rejectedNoFloor, rejectedOpenRoom = 0, 0, 0
    local function gatherLocalGeo(x, y, z, radHoriz)
        local lFloors, lWalls = {}, {}
        local r2 = radHoriz * radHoriz
        if geoGrid then
            local gx0 = math.floor(x / geoCellCm)
            local gy0 = math.floor(y / geoCellCm)
            for gx = gx0 - 1, gx0 + 1 do
                for gy = gy0 - 1, gy0 + 1 do
                    local cell = geoGrid[string.format("%d_%d", gx, gy)]
                    if cell then
                        for _, rec in ipairs(cell.floors) do
                            local f = rec.t
                            if math.abs((f.z or 0.0) - z) <= 130.0 then
                                local dx, dy = (f.cx or 0.0) - x, (f.cy or 0.0) - y
                                if (dx * dx + dy * dy) <= r2 then lFloors[#lFloors + 1] = f end
                            end
                        end
                        for _, rec in ipairs(cell.walls) do
                            local w = rec.w
                            if math.abs((w.z or 0.0) - z) <= 130.0 then
                                local dx, dy = (w.cx or 0.0) - x, (w.cy or 0.0) - y
                                if (dx * dx + dy * dy) <= r2 then lWalls[#lWalls + 1] = w end
                            end
                        end
                    end
                end
            end
        else
            for _, f in ipairs(geoFloors) do
                if math.abs((f.z or 0.0) - z) <= 130.0 then
                    local dx, dy = (f.cx or 0.0) - x, (f.cy or 0.0) - y
                    if (dx * dx + dy * dy) <= r2 then lFloors[#lFloors + 1] = f end
                end
            end
            for _, w in ipairs((geo and geo.walls) or {}) do
                if math.abs((w.z or 0.0) - z) <= 130.0 then
                    local dx, dy = (w.cx or 0.0) - x, (w.cy or 0.0) - y
                    if (dx * dx + dy * dy) <= r2 then lWalls[#lWalls + 1] = w end
                end
            end
        end
        return lFloors, lWalls
    end

    local function hasFloorNear(lFloors, qx, qy, qz, tolR)
        local t2 = tolR * tolR
        for _, f in ipairs(lFloors) do
            if math.abs((f.z or 0.0) - qz) <= 85.0 then
                local dx, dy = (f.cx or 0.0) - qx, (f.cy or 0.0) - qy
                if (dx * dx + dy * dy) <= t2 then return true, f.z end
            end
        end
        return false, nil
    end

    local function isNearCorridorTile(qx, qy, qz, tolR)
        if #corrTiles == 0 then return true end
        local t2 = tolR * tolR
        for _, ct in ipairs(corrTiles) do
            if math.abs((ct.Z or 0.0) - qz) <= 120.0 then
                local dx, dy = (ct.X or 0.0) - qx, (ct.Y or 0.0) - qy
                if (dx * dx + dy * dy) <= t2 then return true end
            end
        end
        return false
    end

    for _, tp in ipairs(transitionPoints) do
        local x, y, z = tp.X, tp.Y, tp.Z
        local yDeg = tonumber(tp.yaw) or 0.0
        local lFloors, lWalls = gatherLocalGeo(x, y, z, 280.0)

        -- Snap Z gently to nearest floor under this doorway
        if #lFloors > 0 then
            local bestFZ, bestFD2 = nil, 150.0 * 150.0
            for _, f in ipairs(lFloors) do
                local dx, dy = (f.cx or 0.0) - x, (f.cy or 0.0) - y
                local d2 = dx * dx + dy * dy
                if d2 < bestFD2 then
                    bestFD2 = d2
                    bestFZ = f.z
                end
            end
            if bestFZ ~= nil then z = bestFZ end
        end

        local normYaw = math.abs(yDeg) % 180.0
        local isNS = (normYaw >= 45.0 and normYaw <= 135.0)
        local tx, ty = isNS and 0.0 or 1.0, isNS and 1.0 or 0.0 -- corridor travel direction
        local px, py = -ty, tx                                  -- doorway width direction

        local keep = true
        if not tp.fromHub then
            -- 1) Reject walled-off MapConection candidates where a wall blocks the travel axis!
            for _, w in ipairs(lWalls) do
                local alignTravel = math.abs((w.nx or 0.0) * tx + (w.ny or 0.0) * ty)
                if alignTravel >= 0.70 then
                    local dx, dy = (w.cx or 0.0) - x, (w.cy or 0.0) - y
                    local alongT = math.abs(dx * tx + dy * ty)
                    local acrossP = math.abs(dx * px + dy * py)
                    if alongT <= 62.0 and acrossP <= 78.0 then
                        keep = false
                        rejectedBlocked = rejectedBlocked + 1
                        break
                    end
                end
            end
            -- 2) Verify walkable floor on BOTH sides of the doorway!
            if keep and #lFloors > 0 then
                local step = math.max(85.0, areaTileCm * 0.52)
                local tol  = math.max(95.0, areaTileCm * 0.62)
                local okA = hasFloorNear(lFloors, x - tx * step, y - ty * step, z, tol)
                local okB = hasFloorNear(lFloors, x + tx * step, y + ty * step, z, tol)
                if not (okA and okB) then
                    keep = false
                    rejectedNoFloor = rejectedNoFloor + 1
                end
            end
        end

        if keep then
            -- 3) Measure framing side walls along doorway-width axis (NEVER ignore walls colliding at |s|<=32!)
            local function measureWallBounds(axX, axY, trX, trY)
                local negS, posS, embedded = nil, nil, false
                for _, w in ipairs(lWalls) do
                    local alignW = math.abs((w.nx or 0.0) * axX + (w.ny or 0.0) * axY)
                    if alignW >= 0.70 then
                        local dx, dy = (w.cx or 0.0) - x, (w.cy or 0.0) - y
                        local alongT = math.abs(dx * trX + dy * trY)
                        if alongT <= 115.0 then
                            local s = dx * axX + dy * axY
                            if math.abs(s) <= 32.0 and alongT <= 85.0 then
                                embedded = true
                            elseif s < -32.0 and s >= -210.0 then
                                if (not negS) or s > negS then negS = s end
                            elseif s > 32.0 and s <= 210.0 then
                                if (not posS) or s < posS then posS = s end
                            end
                        end
                    end
                end
                return negS, posS, embedded
            end

            local negS, posS, embedded = measureWallBounds(px, py, tx, ty)
            local usePx, usePy = px, py
            local corrW = tp.corridorW
            if (embedded or (not (negS and posS))) and tp.fromHub then
                -- Hub actor's rotation might have local X/Y swapped vs corridor axis -> check orthogonal walls too!
                local n2, p2, e2 = measureWallBounds(tx, ty, px, py)
                if (not e2) and n2 and p2 and (p2 - n2) >= 135.0 and (p2 - n2) <= 275.0 then
                    negS, posS, embedded = n2, p2, false
                    usePx, usePy = tx, ty
                    yDeg = (yDeg + 90.0) % 180.0
                end
            end

            if (not embedded) and negS and posS and (posS - negS) >= 135.0 and (posS - negS) <= 275.0 then
                -- Exact dead-center between left and right framing walls!
                local shift = (negS + posS) * 0.5
                x = x + usePx * shift
                y = y + usePy * shift
                corrW = posS - negS
            elseif not tp.fromHub then
                -- Non-Hub: reject if embedded inside a wall OR missing framing corridor walls!
                if embedded or (not (negS or posS)) or (not isNearCorridorTile(x, y, z, math.max(120.0, areaTileCm * 0.75))) then
                    keep = false
                    rejectedOpenRoom = rejectedOpenRoom + 1
                else
                    local minClr = math.max(88.0, areaTileCm * 0.48)
                    if negS and (-negS) < minClr then
                        local push = minClr + negS
                        x = x + usePx * push
                        y = y + usePy * push
                    elseif posS and posS < minClr then
                        local push = minClr - posS
                        x = x - usePx * push
                        y = y - usePy * push
                    end
                end
            else
                -- Hub with single nearby wall: enforce clean clearance so pumpkins never poke out!
                local minClr = 90.0
                if negS and (-negS) < minClr then
                    local push = minClr + negS
                    x = x + usePx * push
                    y = y + usePy * push
                elseif posS and posS < minClr then
                    local push = minClr - posS
                    x = x - usePx * push
                    y = y - usePy * push
                end
            end

            if keep then
                tp.X, tp.Y, tp.Z, tp.yaw = x, y, z, yDeg
                tp.corridorW = corrW or areaTileCm
                filteredTransitions[#filteredTransitions + 1] = tp
            end
        end
    end
    if #filteredTransitions > 0 then
        transitionPoints = filteredTransitions
    end

    -- Shuffle helper (Fisher-Yates)
    local function shuffleList(arr)
        for i = #arr, 2, -1 do
            local j = math.random(1, i)
            arr[i], arr[j] = arr[j], arr[i]
        end
    end

    -- Forest Village exact behavior: place STRICTLY at area-transition chokepoints (never scatter into random corridors!).
    -- reqCnt == 0 (Default/Auto): cover EVERY discovered area transition across the map (up to 80).
    -- reqCnt > 0: cap at min(reqCnt, #transitionPoints) so extra count never spills into random hallways!
    local hasTransitions = (#transitionPoints > 0)
    local targetTotal
    if hasTransitions then
        local capT = math.min(80, #transitionPoints)
        targetTotal = (reqCnt > 0) and math.min(reqCnt, capT) or math.max(capT, #existing)
    else
        local defaultFallback = math.min(20, #primaryPool)
        targetTotal = (reqCnt > 0) and reqCnt or math.max(defaultFallback, #existing)
    end
    local needed = math.max(0, targetTotal - #existing)
    if needed <= 0 then
        State.exploadMashSpawnDoneEpoch = myEpoch
        for _, em in ipairs(existing) do ApplyRangeOrOffToActor(em, "expload_mash", curLvl) end
        return
    end

    local picks = {}
    local usedLocs = {}
    for _, el in ipairs(existingLocs) do usedLocs[#usedLocs + 1] = el end

    local function pushPick(t)
        local rx = math.floor((t.X or 0.0) + 0.5)
        local ry = math.floor((t.Y or 0.0) + 0.5)
        local rz = math.floor(snapFloorZ(rx, ry, t.Z or 0.0) + 0.5)
        local cw = tonumber(t.corridorW) or areaTileCm
        -- User-requested ~1.38x pumpkin visual scale (1.10x on 180cm corridors, 1.25x on 230cm corridors!)
        local visScale = (cw <= 195.0) and 1.10 or 1.25
        local loc = { X = rx, Y = ry, Z = rz, yaw = tonumber(t.yaw) or 0.0, visScale = visScale, cw = cw }
        picks[#picks + 1] = loc
        usedLocs[#usedLocs + 1] = loc
    end

    -- Place at EVERY area-to-area transition chokepoint (200cm spacing so adjacent doorways never cancel each other!)
    if hasTransitions then
        shuffleList(transitionPoints)
        for _, tp in ipairs(transitionPoints) do
            if #picks >= needed then break end
            if not isTooCloseToList(usedLocs, tp.X, tp.Y, tp.Z, 200.0) then
                pushPick(tp)
            end
        end
    else
        -- Defensive fallback ONLY for non-standard maps with 0 detected area transitions
        local extraPool = {}
        local baseExtra = (#corrTiles >= 6) and corrTiles or ((#allFloorTiles > 0) and allFloorTiles or primaryPool)
        for _, t in ipairs(baseExtra) do
            local x, y, z = tonumber(t.X) or 0.0, tonumber(t.Y) or 0.0, tonumber(t.Z) or 0.0
            if not isTooCloseToStart(x, y, z) then
                extraPool[#extraPool + 1] = { X = x, Y = y, Z = z, yaw = 0.0 }
            end
        end
        shuffleList(extraPool)
        for _, minSpacing in ipairs({ 340.0, 200.0 }) do
            if #picks >= needed then break end
            for _, t in ipairs(extraPool) do
                if #picks >= needed then break end
                if not isTooCloseToList(usedLocs, t.X, t.Y, t.Z, minSpacing) then
                    pushPick(t)
                end
            end
        end
    end

    if #picks == 0 then
        State.exploadMashSpawnDoneEpoch = myEpoch
        return
    end

    local r = M.GetRangeScale()
    local batchSize = 5
    local waveMs = 40
    local lastStart = 1 + math.floor((#picks - 1) / batchSize) * batchSize
    for startI = 1, #picks, batchSize do
        local sI = startI
        local eI = math.min(#picks, startI + batchSize - 1)
        DelayOnGameThread(waveMs, function()
            if State.levelEpoch ~= myEpoch then return end
            local gsNow = Ctx.GetGameState()
            if not Ctx.SafeIsValid(gsNow) then
                if sI == lastStart then State.exploadMashSpawnDoneEpoch = myEpoch end
                return
            end
            for k = sI, eI do
                local loc = picks[k]
                -- Scaled pumpkin cluster (1.10x on 180cm corridors, 1.25x on 230cm corridors) with compensated trigger/damage bounds!
                local visSc = tonumber(loc.visScale) or 1.18
                local sp = SpawnActorClassAt(gsNow, EXPLOAD_MASH_PATH, loc, visSc, true)
                if Ctx.SafeIsValid(sp) then
                    pcall(function()
                        sp:SetActorHiddenInGame(false)
                        sp:SetActorEnableCollision(true)
                        if Ctx.SafeIsValid(sp.TriggerCollision) then
                            if sp.TriggerCollision.SetBoxExtent then
                                sp.TriggerCollision:SetBoxExtent({ X = 65.0, Y = 85.0, Z = 75.0 }, true)
                            end
                            sp.TriggerCollision:SetCollisionEnabled(1)
                            sp.TriggerCollision:SetGenerateOverlapEvents(true)
                        end
                        if Ctx.SafeIsValid(sp.DamageAreaCollision) then
                            sp.DamageAreaCollision:SetCollisionEnabled(1)
                            sp.DamageAreaCollision:SetGenerateOverlapEvents(true)
                        end
                    end)
                    -- Scale DamageAreaCollision by r / visSc so effective damage radius matches exact r regardless of visual fit scale!
                    pcall(function()
                        local dmgCol = sp.DamageAreaCollision
                        if Ctx.SafeIsValid(dmgCol) and dmgCol.GetUnscaledSphereRadius then
                            local baseR = tonumber(dmgCol:GetUnscaledSphereRadius()) or 300.0
                            State.exploadMashBaseRadius[sp:GetAddress()] = baseR
                            local wantUnscaled = baseR * (r / math.max(0.5, visSc))
                            dmgCol:SetSphereRadius(wantUnscaled, true)
                            if dmgCol.UpdateOverlaps then dmgCol:UpdateOverlaps(true) end
                        end
                        if sp.UpdateOverlaps then sp:UpdateOverlaps(true) end
                    end)
                    State.spawnedExploadMash[#State.spawnedExploadMash + 1] = {
                        actor = sp,
                        loc = loc,
                        yaw = loc.yaw or 0.0,
                        scale = visSc,
                    }
                    State.processedActors[sp:GetAddress()] = { epoch = myEpoch, scale = r, off = false, wide = false }
                    CacheExploadPod(sp, loc, r)
                end
            end
            if sI == lastStart then
                State.exploadMashSpawnDoneEpoch = myEpoch
            end
        end)
        waveMs = waveMs + 65
    end

    for _, em in ipairs(existing) do
        ApplyRangeOrOffToActor(em, "expload_mash", curLvl)
        CacheExploadPod(em, nil, r)
    end
    local sampleStr = {}
    for i = 1, math.min(3, #picks) do
        local p = picks[i]
        sampleStr[#sampleStr + 1] = string.format("(%.0f,%.0f,%.0f,y=%.0f)", p.X or 0, p.Y or 0, p.Z or 0, p.yaw or 0)
    end
    local zCnts = {}
    for _, p in ipairs(picks) do
        local zb = math.floor((tonumber(p.Z) or 0.0) / 50.0 + 0.5) * 50
        zCnts[zb] = (zCnts[zb] or 0) + 1
    end
    local zParts = {}
    for zb, zc in pairs(zCnts) do zParts[#zParts + 1] = string.format("%d:%d", zb, zc) end
    table.sort(zParts)
    LogAlwaysSafe("StageGimmick: ExploadMashroom placed %d new (existing=%d, transitions=%d[mapCon=%d,tile8=%d,hubs=%d,stair=%d,geo=%d; rejBlk=%d,rejFlr=%d,rejRm=%d], zLayers=[%s], lvl=%d, dmgScale=%.2fx, sample=%s)",
        #picks, #existing, #transitionPoints, cntMapCon, cntTile8, cntHubs, cntStair, cntGeo, rejectedBlocked, rejectedNoFloor, rejectedOpenRoom, table.concat(zParts, ","), curLvl, r, table.concat(sampleStr, " "))
    Ctx.Notify(T("[숲의 마을 기믹] 구역 폭발 버섯(호박) %d개 배치", #picks), 0)
end

-- Spawns persistent Map-Wide Glass Field / Spore Mushroom Area / Higanbana Vine right at stage start!
local function SpawnMapWideStartFields(gi, gs, myEpoch, attempt)
    if State.levelEpoch ~= myEpoch then return end
    if State.mapWideStartEpoch == myEpoch then return end
    if not Ctx.SafeIsValid(gi) then gi = Ctx.GetGameInstance() end
    if not M.CanRun(gi) then return end
    if not Ctx.SafeIsValid(gs) then gs = Ctx.GetGameState() end
    if not Ctx.SafeIsValid(gs) then return end

    local s = M.GetSettings()
    local wantGlassStart  = (ClampInt(s.globalGlass, 0, 2, 0) == 2) and (tonumber(s.enGlass) ~= 0)
    local wantMashStart   = (ClampInt(s.globalMashroom, 0, 2, 0) == 2) and (tonumber(s.enMashroom) ~= 0)
    local wantVineStart   = (ClampInt(s.globalVine, 0, 1, 0) >= 1) and (tonumber(s.enVine) ~= 0)
    local wantFogStart    = (ClampInt(s.enCustomFog, 0, 3, 0) == 3)
    local wantShinsiStart = (ClampInt(s.enShinsiFog, 0, 3, 0) == 3)
    if (not wantGlassStart) and (not wantMashStart) and (not wantVineStart) and (not wantFogStart) and (not wantShinsiStart) then
        State.mapWideStartEpoch = myEpoch
        return
    end

    local geo = CollectAllMapGeometry(gs)
    local floors = (geo and geo.floors) or {}
    if #floors == 0 then
        local tries = (attempt or 0) + 1
        if tries <= 4 then
            DelayOnGameThread(1200, function()
                SpawnMapWideStartFields(Ctx.GetGameInstance(), Ctx.GetGameState(), myEpoch, tries)
            end)
        end
        return
    end

    State.mapWideStartEpoch = myEpoch

    -- Compute exact map center snapped to nearest floor tile
    local sx, sy, sz = 0.0, 0.0, 0.0
    for _, t in ipairs(floors) do
        sx = sx + (t.cx or 0.0)
        sy = sy + (t.cy or 0.0)
        sz = sz + (t.z or 0.0)
    end
    local ax, ay, az = sx / #floors, sy / #floors, sz / #floors
    local bestT, bestD2 = floors[1], math.huge
    for _, t in ipairs(floors) do
        local dx, dy = (t.cx or 0.0) - ax, (t.cy or 0.0) - ay
        local d2 = dx * dx + dy * dy
        if d2 < bestD2 then
            bestD2 = d2
            bestT = t
        end
    end
    local centerLoc = { X = bestT.cx or ax, Y = bestT.cy or ay, Z = bestT.z or az }
    local fired = {}
    local allOk = true

    if wantGlassStart and #CountLiveActors("BP_Level7_GlassFeald_C") == 0 then
        local n = SpawnGlassSynced(gi, gs, centerLoc, nil, 1, 1)
        if n > 0 then fired[#fired + 1] = T("유리지대(상시)") else allOk = false end
    end
    if wantMashStart and #CountLiveActors("BP_Level8_MashroomArea_C") == 0 then
        local n = SpawnMashroomSynced(gi, gs, centerLoc, nil, 1, 1)
        if n > 0 then fired[#fired + 1] = T("포자버섯(상시)") else allOk = false end
    end
    if wantVineStart then
        local vineActive = false
        pcall(function() vineActive = (gs.Level_SC1_Vine == true) end)
        if not vineActive then
            local curLvl = tonumber(gi.CurrentLevel) or 0
            local vineLoc = GetActorLocSafe(GetLocalPawn(gi)) or centerLoc
            local okV = TriggerHigurashiVineAt(gi, gs, vineLoc, M.GetRangeScale(), curLvl)
            if okV then
                fired[#fired + 1] = T("피안화(상시)")
                -- On DLC 1-1, re-send Start/Stop_SC1Vine(true) after 2.8s for slower-loading initial Guests (safe no-op if already true)
                if curLvl == 16 and Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
                    DelayOnGameThread(2800, function()
                        if State.levelEpoch ~= myEpoch then return end
                        local gsNow = Ctx.GetGameState()
                        local vOn = false
                        pcall(function() if Ctx.SafeIsValid(gsNow) then vOn = (gsNow.Level_SC1_Vine == true) end end)
                        if vOn then
                            BroadcastGameStateCall(gsNow, "Start/Stop_SC1Vine", {}, { "true" })
                        end
                    end)
                end
            else
                allOk = false
            end
        end
    end
    if wantFogStart then
        if Fog.ActivateMapWide("normal", gi, gs, centerLoc, true, myEpoch) then
            fired[#fired + 1] = T("일반안개(상시)")
        else
            allOk = false
        end
    end
    if wantShinsiStart then
        if Fog.ActivateMapWide("shinsi", gi, gs, centerLoc, true, myEpoch) then
            fired[#fired + 1] = T("신자안개(상시)")
        else
            allOk = false
        end
    end

    if (not allOk) and ((attempt or 0) < 4) then
        -- Allow automatic catch-up retry if one of the start fields failed transiently!
        State.mapWideStartEpoch = -1
        local tries = (attempt or 0) + 1
        DelayOnGameThread(1500, function()
            SpawnMapWideStartFields(Ctx.GetGameInstance(), Ctx.GetGameState(), myEpoch, tries)
        end)
    end

    if #fired > 0 then
        LogAlwaysSafe("StageGimmick: Map-Wide start fields active (%s, center=%.0f,%.0f,%.0f)",
            table.concat(fired, ", "), centerLoc.X, centerLoc.Y, centerLoc.Z)
        Ctx.Notify(T("[맵 전역 기믹] ") .. table.concat(fired, ", "), 0)
    end
end

local function ScanStagePlacedGimmicks(gi)
    if not M.CanRun(gi) then return end
    local curLvl = tonumber(gi.CurrentLevel) or 0

    if curLvl == 8 then
        for _, p in ipairs(CountLiveActors("BP_Level5_GardianPit_C")) do ApplyRangeOrOffToActor(p, "pit", curLvl) end
    elseif curLvl == 5 then
        for _, m in ipairs(CountLiveActors("BP_Magatama_C")) do ApplyRangeOrOffToActor(m, "mag_rain", curLvl) end
    end
    if curLvl >= 4 then
        for _, a in ipairs(CountLiveActors("BP_RainCurseArea_C")) do ApplyRangeOrOffToActor(a, "rain", curLvl) end
        -- Pre-warm cross-stage Level 5 Gardian switch sound for Vanilla Guests so 1st Magatama plays with 0ms delay!
        if curLvl ~= 8 and tonumber(M.GetSettings().enGardian) == 2 and Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
            local nowW = os.clock()
            if (nowW - (tonumber(State.guestSoundPrewarmAt[SFX_L5_GARDIAN_PATH]) or -999.0)) >= 35.0 then
                PrewarmGuestSoundAsset(SFX_L5_GARDIAN_PATH, "sfxGardianObj", nil)
            end
        end
    end

    for _, a in ipairs(CountLiveActors("BP_Level7_GlassFeald_C")) do ApplyRangeOrOffToActor(a, "glass", curLvl) end
    for _, a in ipairs(CountLiveActors("BP_Level8_MashroomArea_C")) do ApplyRangeOrOffToActor(a, "mashroom", curLvl) end
    if curLvl == 11 then
        local rNow = M.GetRangeScale()
        for _, a in ipairs(CountLiveActors("BP_ExploadMashroom_C")) do
            ApplyRangeOrOffToActor(a, "expload_mash", curLvl)
            CacheExploadPod(a, nil, rNow)
        end
    end
    for _, a in ipairs(CountLiveActors("BP_Level4_Ghost_C")) do ApplyRangeOrOffToActor(a, "ghost", curLvl) end
    for _, a in ipairs(CountLiveActors("School_MagatamaBell_C")) do ApplyRangeOrOffToActor(a, "bell", curLvl) end
end

local function TriggerMagatamaGimmicks(gi, gs, magAmount, takerPawn, preCounts, myEpoch)
    if State.levelEpoch ~= myEpoch then return end
    if not M.CanRun(gi) then return end
    if not Ctx.SafeIsValid(gs) then gs = Ctx.GetGameState() end
    if not Ctx.SafeIsValid(gs) then return end

    local s = M.GetSettings()
    local curLvl = tonumber(gi.CurrentLevel) or 0
    local r = M.GetRangeScale()

    -- Resolve exact Magatama world position AND the actual player who took it (Host OR Remote Guest!)
    local now = os.clock()
    local magLoc = nil
    if State.lastMagLoc and (now - State.lastMagCapturedAt) < 1.5 then
        magLoc = State.lastMagLoc
    end
    local anchorPawn = Ctx.SafeIsValid(takerPawn) and takerPawn or nil
    if (not Ctx.SafeIsValid(anchorPawn)) and Ctx.SafeIsValid(State.lastMagTakerPS) and (now - State.lastMagCapturedAt) < 1.5 then
        anchorPawn = ResolvePawnFromPlayerState(State.lastMagTakerPS)
    end
    -- Cross-check closest live player pawn to magLoc in Multiplayer (guarantees Remote Guest takers never fall back to Host!)
    local localPawn = GetLocalPawn(gi)
    if magLoc and Ctx.IsMultiplayer(gi) then
        local needClosest = (not Ctx.SafeIsValid(anchorPawn))
        if (not needClosest) and Ctx.SafeIsValid(localPawn) and anchorPawn:GetAddress() == localPawn:GetAddress() then
            local ll = GetActorLocSafe(localPawn)
            if ll and DistSq2D(ll, magLoc) > (450.0 * 450.0) then
                needClosest = true
            end
        end
        if needClosest then
            local bestP, bestD2 = nil, 900.0 * 900.0
            local pcs = FindAllOf("SC2PlayerController")
            if type(pcs) == "table" then
                for _, pc in ipairs(pcs) do
                    if Ctx.SafeIsValid(pc) then
                        local p = nil
                        pcall(function() p = pc:K2_GetPawn() end)
                        if not Ctx.SafeIsValid(p) then pcall(function() p = pc.Pawn end) end
                        if IsActorAlive(p) then
                            local fn = ""
                            pcall(function() fn = p:GetFullName() end)
                            if type(fn) == "string" and (not fn:find("Snail", 1, true)) then
                                local pl = GetActorLocSafe(p)
                                if pl then
                                    local dz = math.abs((pl.Z or 0) - (magLoc.Z or 0))
                                    local d2 = DistSq2D(pl, magLoc) + dz * dz
                                    if d2 < bestD2 then
                                        bestD2 = d2
                                        bestP = p
                                    end
                                end
                            end
                        end
                    end
                end
            end
            if Ctx.SafeIsValid(bestP) then anchorPawn = bestP end
        end
    end
    if not Ctx.SafeIsValid(anchorPawn) or not magLoc then
        local ap, al = GetAnchorPlayerAndLoc(gi, gs, magLoc)
        if not Ctx.SafeIsValid(anchorPawn) then anchorPawn = ap end
        if not magLoc then magLoc = al end
    end
    if not magLoc then
        LogAlwaysSafe("StageGimmick WARN: AddMagatama(#%d) skipped - no anchor location", magAmount)
        return
    end

    local em = nil
    pcall(function() em = gs.EnemyManagerRef end)
    if not Ctx.SafeIsValid(em) then em = FindFirstOf("BP_EnemyManager_C") end

    local willVanillaTrigger = WillVanillaMagatamaTrigger(gi, magAmount)
    local liveGlassNow = #CountLiveActors("BP_Level7_GlassFeald_C")
    local liveMashNow  = #CountLiveActors("BP_Level8_MashroomArea_C")
    local liveBellNow  = #CountLiveActors("School_MagatamaBell_C")
    local vanillaGlassSpawned = (liveGlassNow > (preCounts.glass or 0))
    local vanillaMashSpawned  = (liveMashNow  > (preCounts.mash  or 0))
    local vanillaBellSpawned  = (liveBellNow  > (preCounts.bell  or 0))

    local fired = {}

    -- 1) Level 7 Glass Field (cross-stage enGlass==2 OR Map-Wide globalGlass>=1 with enGlass~=0 OR native Level 7 extra fieldSpawnCount)
    local wideGlass = IsKindMapWide("glass")
    local wantGlass = (s.enGlass == 2) or (wideGlass and s.enGlass ~= 0) or (curLvl == 10 and s.enGlass == 1 and s.fieldSpawnCount > 1)
    if wantGlass then
        local target = wideGlass and 1 or ClampInt(s.fieldSpawnCount, 1, 3, 1)
        local already = vanillaGlassSpawned and 1 or 0
        if wideGlass and liveGlassNow > 0 then already = 1 end
        local needed = math.max(0, target - already)
        if needed > 0 then
            local n = SpawnGlassSynced(gi, gs, magLoc, anchorPawn, needed, already + 1)
            if n > 0 then fired[#fired + 1] = wideGlass and T("유리지대(전역)") or T("유리지대x%d", n) end
        end
    end

    -- 2) Level 8 Mashroom Area (cross-stage enMashroom==2 OR Map-Wide globalMashroom>=1 with enMashroom~=0 OR native Level 8 extra fieldSpawnCount)
    local wideMash = IsKindMapWide("mashroom")
    local wantMash = (s.enMashroom == 2) or (wideMash and s.enMashroom ~= 0) or (curLvl == 11 and s.enMashroom == 1 and s.fieldSpawnCount > 1)
    if wantMash then
        local target = wideMash and 1 or ClampInt(s.fieldSpawnCount, 1, 3, 1)
        local already = vanillaMashSpawned and 1 or 0
        if wideMash and liveMashNow > 0 then already = 1 end
        local needed = math.max(0, target - already)
        if needed > 0 then
            local n = SpawnMashroomSynced(gi, gs, magLoc, anchorPawn, needed, already + 1)
            if n > 0 then fired[#fired + 1] = wideMash and T("포자버섯(전역)") or T("포자버섯x%d", n) end
        end
    end

    -- 3) Level 4 Ghost Scream:
    --    CRITICAL: BP_Level4_Ghost_C:ReceiveBeginPlay checks SC2_IsSharedCopy(self):
    --      - If false (normal SpawnActor on Host): teleports itself in front of HOST's GameInstance.PlayerPawn and calls SC2_SpawnOnOtherPCs0!
    --      - If true (spawned via ClientSC2Spawn): stays at the exact SpawnTransform and does NOT re-broadcast!
    --    Therefore, when a REMOTE GUEST picks up the Magatama, spawn via ClientSC2Spawn on ALL SC2PlayerControllers
    --    (including Host's localPC!) positioned directly in front of the Guest taker so it NEVER teleports to Host!
    local wideGhost = IsKindMapWide("ghost")
    local wantGhost = (s.enGhost == 2) or (wideGhost and s.enGhost ~= 0) or (curLvl == 7 and s.enGhost == 1 and s.fieldSpawnCount > 1)
    if wantGhost then
        local cnt = ClampInt(s.fieldSpawnCount, 1, 3, 1)
        local isRemoteTaker = false
        if Ctx.IsMultiplayer(gi) then
            if Ctx.SafeIsValid(anchorPawn) and Ctx.SafeIsValid(localPawn) then
                isRemoteTaker = (anchorPawn:GetAddress() ~= localPawn:GetAddress())
            elseif Ctx.SafeIsValid(localPawn) and magLoc then
                local ll = GetActorLocSafe(localPawn)
                if ll and DistSq2D(ll, magLoc) > (450.0 * 450.0) then
                    isRemoteTaker = true
                end
            end
        end
        local ghostCls = LoadAssetCached("/Game/BluePrints/Enemy/Level4_Ghost/BP_Level4_Ghost.BP_Level4_Ghost_C", nil)
        local function enqueueGhostSpawnToPC(pc, ghostXf, gLoc)
            if not IsActorAlive(pc) or not Ctx.SafeIsValid(ghostCls) then return end
            local isLoc = false
            pcall(function() isLoc = (pc:IsLocalController() == true) end)
            if isLoc then
                pcall(function() pc:ClientSC2Spawn(ghostCls, ghostXf, FName(""), {}, {}) end)
                return
            end
            if not GuestSync.IsPcReady(pc) then return end
            local pcAddr = pc:GetAddress()
            GuestSync.Prewarm(pc, gi, myEpoch)
            GuestSync.MarkFieldSeen(pc, "ghost", gLoc)
            local nowG = os.clock()
            local readyAt = State.guestPrewarmReadyAt[pcAddr] or 0.0
            local clsRef = ghostCls
            local pcRef = pc
            if nowG < readyAt then
                local waitMs = math.max(80, math.floor((readyAt - nowG) * 1000.0 + 40.0))
                DelayOnGameThread(waitMs, function()
                    if State.levelEpoch == myEpoch and IsActorAlive(pcRef) and Ctx.SafeIsValid(clsRef) then
                        EnqueueGuestRpc(pcRef, function(qpc)
                            if Ctx.SafeIsValid(clsRef) then
                                pcall(function() qpc:ClientSC2Spawn(clsRef, ghostXf, FName(""), {}, {}) end)
                            end
                        end, myEpoch, 1, false)
                    end
                end)
            else
                EnqueueGuestRpc(pcRef, function(qpc)
                    if Ctx.SafeIsValid(clsRef) then
                        pcall(function() qpc:ClientSC2Spawn(clsRef, ghostXf, FName(""), {}, {}) end)
                    end
                end, myEpoch, 1, false)
            end
        end
        local function spawnGhostInFrontOfPawn(targetP, numSpawns)
            if (not Ctx.SafeIsValid(ghostCls)) or (not Ctx.SafeIsValid(targetP)) then return 0 end
            local baseLoc = GetActorLocSafe(targetP)
            if not baseLoc then return 0 end
            local fx, fy = 1.0, 0.0
            pcall(function()
                if targetP.GetActorForwardVector then
                    local fv = targetP:GetActorForwardVector()
                    if fv then
                        local x2, y2 = tonumber(fv.X) or 0.0, tonumber(fv.Y) or 0.0
                        local len = math.sqrt(x2 * x2 + y2 * y2)
                        if len > 0.01 then fx, fy = x2 / len, y2 / len end
                    end
                end
            end)
            local pcs = FindAllOf("SC2PlayerController")
            local made = 0
            for i = 1, numSpawns do
                local gLoc = (i == 1)
                    and { X = (baseLoc.X or 0.0) + fx * 130.0, Y = (baseLoc.Y or 0.0) + fy * 130.0, Z = (baseLoc.Z or 0.0) }
                    or OffsetLoc(baseLoc, i)
                local dx = (baseLoc.X or 0.0) - gLoc.X
                local dy = (baseLoc.Y or 0.0) - gLoc.Y
                local yawHalf = math.atan(dy, dx) * 0.5
                local ghostXf = {
                    Rotation = { X = 0.0, Y = 0.0, Z = math.sin(yawHalf), W = math.cos(yawHalf) },
                    Translation = { X = gLoc.X, Y = gLoc.Y, Z = gLoc.Z },
                    Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
                }
                if type(pcs) == "table" then
                    for _, pc in ipairs(pcs) do
                        enqueueGhostSpawnToPC(pc, ghostXf, gLoc)
                    end
                end
                made = made + 1
            end
            return made
        end

        local spawned = 0
        if wideGhost and Ctx.IsMultiplayer(gi) then
            -- Map-Wide Multiplayer Ghost: spawn normal 1.0x Ghost in front of EVERY live non-Snail player across the map!
            local pcs = FindAllOf("SC2PlayerController")
            local seenP = {}
            if type(pcs) == "table" then
                for _, pc in ipairs(pcs) do
                    if IsActorAlive(pc) then
                        local p = nil
                        pcall(function() p = pc:K2_GetPawn() end)
                        if not Ctx.SafeIsValid(p) then pcall(function() p = pc.Pawn end) end
                        if IsActorAlive(p) then
                            local addr = p:GetAddress()
                            local fn = ""
                            pcall(function() fn = p:GetFullName() end)
                            if (not seenP[addr]) and type(fn) == "string" and (not fn:find("Snail", 1, true)) then
                                seenP[addr] = true
                                local perPlayer = (Ctx.SafeIsValid(anchorPawn) and addr == anchorPawn:GetAddress()) and cnt or 1
                                spawned = spawned + spawnGhostInFrontOfPawn(p, perPlayer)
                            end
                        end
                    end
                end
            end
        elseif isRemoteTaker then
            if Ctx.SafeIsValid(anchorPawn) then
                spawned = spawnGhostInFrontOfPawn(anchorPawn, cnt)
            elseif Ctx.SafeIsValid(ghostCls) then
                local pcs = FindAllOf("SC2PlayerController")
                for i = 1, cnt do
                    local gLoc = OffsetLoc(magLoc, i)
                    local ghostXf = {
                        Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
                        Translation = { X = gLoc.X, Y = gLoc.Y, Z = gLoc.Z },
                        Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
                    }
                    if type(pcs) == "table" then
                        for _, pc in ipairs(pcs) do
                            enqueueGhostSpawnToPC(pc, ghostXf, gLoc)
                        end
                    end
                    spawned = spawned + 1
                end
            end
        else
            ForEachRemoteGuestPC(function(pc) GuestSync.Prewarm(pc, gi, myEpoch) end)
            for i = 1, cnt do
                local pLoc = OffsetLoc(magLoc, i)
                -- Host/Solo taker: Spawn at 1.0x scale; ReceiveBeginPlay places in front of Host & calls SC2_SpawnOnOtherPCs0!
                local gObj = SpawnActorClassAt(gs or gi, "/Game/BluePrints/Enemy/Level4_Ghost/BP_Level4_Ghost.BP_Level4_Ghost_C", pLoc, 1.0, true)
                if Ctx.SafeIsValid(gObj) then
                    spawned = spawned + 1
                    local actualLoc = GetActorLocSafe(gObj) or pLoc
                    ForEachRemoteGuestPC(function(pc) GuestSync.MarkFieldSeen(pc, "ghost", actualLoc) end)
                end
            end
        end
        if spawned > 0 then fired[#fired + 1] = wideGhost and T("유령(전역)") or T("유령x%d", spawned) end
    end

    -- 4) Level 1 School Bell (non-replicated -> pre-warm + queued ClientSC2Spawn to vanilla guests; scale affects ONLY AreaCollision!)
    local wideBell = IsKindMapWide("bell")
    local wantBell = ((s.enBell == 2) or (wideBell and s.enBell ~= 0)) and (not vanillaBellSpawned)
    if wantBell then
        local guestBellScale = wideBell and MAP_WIDE_SCALE or r
        local bell = SpawnActorClassAt(gs or gi, "/Game/BluePrints/School_MagatamaBell.School_MagatamaBell_C", magLoc, 1.0, true)
        if Ctx.SafeIsValid(bell) then
            local bellCls = nil
            pcall(function() bellCls = bell:GetClass() end)
            if Ctx.SafeIsValid(bellCls) then
                local bellXf = {
                    Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
                    Translation = { X = magLoc.X or 0.0, Y = magLoc.Y or 0.0, Z = magLoc.Z or 0.0 },
                    Scale3D = { X = guestBellScale, Y = guestBellScale, Z = guestBellScale },
                }
                local clsRef = bellCls
                ForEachRemoteGuestPC(function(pc)
                    local pcAddr = pc:GetAddress()
                    GuestSync.Prewarm(pc, gi, myEpoch)
                    GuestSync.MarkFieldSeen(pc, "bell", magLoc)
                    local nowB = os.clock()
                    local readyAt = State.guestPrewarmReadyAt[pcAddr] or 0.0
                    local pcRef = pc
                    if nowB < readyAt then
                        local waitMs = math.max(80, math.floor((readyAt - nowB) * 1000.0 + 40.0))
                        DelayOnGameThread(waitMs, function()
                            if State.levelEpoch == myEpoch and IsActorAlive(pcRef) and Ctx.SafeIsValid(clsRef) then
                                EnqueueGuestRpc(pcRef, function(qpc)
                                    if Ctx.SafeIsValid(clsRef) then
                                        pcall(function() qpc:ClientSC2Spawn(clsRef, bellXf, FName(""), {}, {}) end)
                                    end
                                end, myEpoch, 1, false)
                            end
                        end)
                    else
                        EnqueueGuestRpc(pcRef, function(qpc)
                            if Ctx.SafeIsValid(clsRef) then
                                pcall(function() qpc:ClientSC2Spawn(clsRef, bellXf, FName(""), {}, {}) end)
                            end
                        end, myEpoch, 1, false)
                    end
                end)
            end
            ApplyRangeOrOffToActor(bell, "bell", curLvl)
            fired[#fired + 1] = wideBell and T("종소리(전역)") or T("종소리")
        end
    end

    -- 5) Level 2 Curse Rain + Magatama Rain-Leak (native BP_Magatama.RinuRainCollision + BP_RainCurseArea + SpawnRainBP)
    if s.enRain == 2 and (curLvl ~= 5 or not willVanillaTrigger) then
        local magActor = ResolvePickedMagatamaActor(magLoc)
        if ActivateLevel2RainAtMagatama(gi, gs, magActor, magLoc, r, curLvl) then
            fired[#fired + 1] = T("저주비")
        end
    end

    -- 6) Level 5 Mechanical Guardian (staggered 80ms after fields so all spawns don't pile on Frame 0!)
    -- Note: on Level 5 when willVanillaTrigger is true, BP_Magatama calls SpawnLevel5Gardians after 0.5s,
    -- which our SpawnLevel5Gardians hook already intercepts & adjusts. Handle all other cases here!
    local vanillaWillSpawnGardian = (curLvl == 8 and willVanillaTrigger)
    local wantGardian = (s.enGardian == 2 and not vanillaWillSpawnGardian)
        or (curLvl == 8 and s.enGardian == 1 and s.gardianCount > 0 and not vanillaWillSpawnGardian)
    if wantGardian and Ctx.SafeIsValid(em) then
        local existingCnt = #CountLiveActors("BP_Enemy_Level5Gardian_C")
        local desired = (s.gardianCount > 0) and s.gardianCount or 1
        local cap = (s.gardianMax > 0) and s.gardianMax or 999999
        local toSpawn = math.max(0, math.min(desired, cap - existingCnt))
        if toSpawn > 0 then
            fired[#fired + 1] = T("기계인형x%d", toSpawn)
            -- Play official Level 5 Guardian switch sound (normally inside BP_Magatama Level 5 branch, skipped on other stages!)
            PlayGlobal2DSound(gs, SFX_L5_GARDIAN_PATH, "sfxGardianObj")
            local emRef, gsRef, locRef = em, gs, magLoc
            DelayOnGameThread(80, function()
                if State.levelEpoch == myEpoch and Ctx.SafeIsValid(emRef) then
                    SpawnGardiansRandomNearby(emRef, gsRef, locRef, toSpawn, cap)
                end
            end)
        end
    end

    -- 7) Level 3 Shadow Timed Wave Endgame Rush (exact vanilla Level3_Alley_C:GetMagatama behavior!)
    --    Normal Level 3 spawning runs on the time-based Siren wave cycle in TickLevel3ShadowGimmick;
    --    collecting the final Magatama accelerates the Siren to trigger in 3 seconds!
    if NotifyLevel3ShadowMagatama(gi, gs, magAmount) then
        fired[#fired + 1] = T("그림자경고(3초후)")
    end

    -- 8) DLC 1-1 Higanbana Vine (staggered 130ms after fields so Magatama#1 never spikes CPU!)
    local wideVine = IsKindMapWide("vine")
    local vineAlreadyOn = false
    pcall(function() vineAlreadyOn = (gs.Level_SC1_Vine == true) end)
    local wantVine = (s.enVine == 2 and (curLvl ~= 16 or not willVanillaTrigger))
        or (wideVine and s.enVine ~= 0 and (not vineAlreadyOn))
    if wantVine then
        fired[#fired + 1] = wideVine and T("피안화(상시)") or T("덩굴")
        local gsRef, locRef = gs, magLoc
        DelayOnGameThread(130, function()
            if State.levelEpoch == myEpoch then
                TriggerHigurashiVineAt(Ctx.GetGameInstance(), gsRef, locRef, r, curLvl)
            end
        end)
    end

    -- 9) Custom Fog Gimmicks (Normal Fog & Shinshi Mist Fog — Local Zone or Map-Wide stacking on Magatama pickup!)
    local fogMode = ClampInt(s.enCustomFog, 0, 3, 0)
    if fogMode == 1 then
        local added = Fog.AddLocalZones("normal", gi, gs, magLoc, r, s.fieldSpawnCount, myEpoch)
        if added > 0 then
            fired[#fired + 1] = (added > 1) and T("일반안개x%d", added) or T("일반안개(지대)")
        end
    elseif fogMode == 2 then
        if Fog.ActivateMapWide("normal", gi, gs, magLoc, false, myEpoch) then
            fired[#fired + 1] = T("일반안개(전역)")
        end
    end

    local shinsiMode = ClampInt(s.enShinsiFog, 0, 3, 0)
    if shinsiMode == 1 then
        local added = Fog.AddLocalZones("shinsi", gi, gs, magLoc, r, s.fieldSpawnCount, myEpoch)
        if added > 0 then
            fired[#fired + 1] = (added > 1) and T("신자안개x%d", added) or T("신자안개(지대)")
        end
    elseif shinsiMode == 2 then
        if Fog.ActivateMapWide("shinsi", gi, gs, magLoc, false, myEpoch) then
            fired[#fired + 1] = T("신자안개(전역)")
        end
    end

    if #fired > 0 then
        local summary = table.concat(fired, ", ")
        LogAlwaysSafe("StageGimmick Magatama#%d (lvl=%d, multi=%s, scale=%d%%): %s",
            magAmount, curLvl, tostring(Ctx.IsMultiplayer(gi)), math.floor(r * 100 + 0.5), summary)
        Ctx.Notify(T("[스테이지 기믹] ") .. summary, 0)
    end
end

local MPC_FALLBACK_RADII = { "Radius_1", "Radius_2", "Radius_3", "Radius_4", "Radius_5" }
local MPC_FALLBACK_POS   = { "MaskPosition_1", "MaskPosition_2", "MaskPosition_3", "MaskPosition_4", "MaskPosition_5" }

local function ZeroAllFieldMpcs(gs, optEpoch, includeLoading)
    local kml = StaticFindObject("/Script/Engine.Default__KismetMaterialLibrary")
    if (not Ctx.SafeIsValid(kml)) or (not Ctx.SafeIsValid(gs)) then return end
    local zeroCol = { R = 0.0, G = 0.0, B = 0.0, A = 0.0 }
    for _, kind in ipairs({ "glass", "mashroom" }) do
        local mpc, list = EnsureKindMpc(kind)
        if not Ctx.SafeIsValid(mpc) then
            mpc = StaticFindObject((kind == "glass") and MPC_GLASS_PATH or MPC_MASHROOM_PATH)
        end
        if Ctx.SafeIsValid(mpc) then
            local sentAny = false
            if type(list) == "table" and #list > 0 then
                for _, rec in ipairs(list) do
                    pcall(function() kml:SetScalarParameterValue(gs, mpc, rec.fname, 0.0) end)
                    BroadcastMpcScalarToGuests(kml, mpc, kind, rec.nameStr, 0.0, true, optEpoch, includeLoading)
                    sentAny = true
                end
            end
            if not sentAny then
                for _, nm in ipairs(MPC_FALLBACK_RADII) do
                    pcall(function() kml:SetScalarParameterValue(gs, mpc, FName(nm), 0.0) end)
                    BroadcastMpcScalarToGuests(kml, mpc, kind, nm, 0.0, true, optEpoch, includeLoading)
                end
            end
            for _, pnm in ipairs(MPC_FALLBACK_POS) do
                pcall(function() kml:SetVectorParameterValue(gs, mpc, FName(pnm), zeroCol) end)
            end
        end
    end
    local mpcMain = StaticFindObject(MPC_MAIN_PATH)
    if Ctx.SafeIsValid(mpcMain) then
        pcall(function() kml:SetScalarParameterValue(gs, mpcMain, FName("SC1Vine"), 0.0) end)
        BroadcastMpcScalarToGuests(kml, mpcMain, "main", "SC1Vine", 0.0, true, optEpoch, includeLoading)
        pcall(function() kml:SetScalarParameterValue(gs, mpcMain, FName("MapGimic"), 0.0) end)
        BroadcastMpcScalarToGuests(kml, mpcMain, "main", "MapGimic", 0.0, true, optEpoch, includeLoading)
    end
end

local function StopAndDestroyFieldActor(a, kind)
    if not IsActorAlive(a) then return false end
    -- Stop timelines, light, Niagara & tick FIRST so nothing writes back into MPC or renders on the next frame!
    pcall(function() a:SetActorTickEnabled(false) end)
    pcall(function() if Ctx.SafeIsValid(a.Radius) then a.Radius:Stop() end end)
    pcall(function() if Ctx.SafeIsValid(a.Light) then a.Light:Stop() end end)
    pcall(function()
        if Ctx.SafeIsValid(a.PointLight) then
            a.PointLight:SetIntensity(0.0)
            a.PointLight:SetVisibility(false, true)
        end
    end)
    pcall(function()
        if Ctx.SafeIsValid(a.SphereCollision) then
            a.SphereCollision:SetCollisionEnabled(0)
        end
    end)
    if kind == "mashroom" then
        pcall(function()
            local ns = a.NS_Level8_MashroomArea
            if Ctx.SafeIsValid(ns) then
                if ns.DeactivateImmediate then ns:DeactivateImmediate() end
                ns:SetActive(false, true)
                ns:SetVisibility(false, true)
                ns:K2_DestroyComponent(ns)
            end
        end)
    end
    BroadcastActorEvent(a, "Despawn", {}, {}, -1, true)
    BroadcastActorEvent(a, "K2_DestroyActor", {}, {}, -1, true)
    pcall(function() if a.Despawn then a:Despawn() end end)
    if IsActorAlive(a) then
        DestroyActorSafe(a)
    end
    return true
end

local function SweepStrayReplicatedDecor()
    local removed = 0
    local allSmas = FindAllOf("StaticMeshActor")
    if type(allSmas) == "table" then
        for _, sma in ipairs(allSmas) do
            if IsActorAlive(sma) then
                local isRepDecor = false
                pcall(function()
                    if sma.bReplicates == true and sma.bAlwaysRelevant == true then
                        local smc = sma.StaticMeshComponent
                        if Ctx.SafeIsValid(smc) and Ctx.SafeIsValid(smc.StaticMesh) then
                            local mfn = smc.StaticMesh:GetFullName()
                            if type(mfn) == "string"
                                and (mfn:find("RomanCristal", 1, true)
                                    or mfn:find("Mashroom_Expload", 1, true)
                                    or mfn:find("Higanbana", 1, true)) then
                                isRepDecor = true
                            end
                        end
                    end
                end)
                if isRepDecor and DestroyDecorActorSynced(sma) then
                    removed = removed + 1
                end
            end
        end
    end
    return removed
end

local function CleanupAllSpawnedGimmicks(gi, gs, reason)
    if not Ctx then return end
    if not Ctx.SafeIsValid(gi) then gi = Ctx.GetGameInstance() end
    if not Ctx.SafeIsValid(gs) then gs = Ctx.GetGameState() end

    -- Strict safety guard: NEVER touch Normal MainGame / Vanilla Marathon (unless enabled) or Score Attack unless cleaning up live leftovers!
    local isCustom = Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentGameMode) == Ctx.GAMEMODE_CUSTOM)
    local isNormalEnabled = Ctx.SafeIsValid(gi)
        and (Ctx.GAMEMODE_MAIN ~= nil)
        and (tonumber(gi.CurrentGameMode) == Ctx.GAMEMODE_MAIN)
        and (tonumber(Ctx.Config and Ctx.Config.normalStageGimmickEnabled) == 1)
    local marModeClean = tonumber(Ctx.Config and Ctx.Config.marathonStageGimmickEnabled) or 0
    local isMarathonEnabled = Ctx.SafeIsValid(gi)
        and (Ctx.GAMEMODE_MARASON ~= nil)
        and (tonumber(gi.CurrentGameMode) == Ctx.GAMEMODE_MARASON)
        and (marModeClean == 1 or marModeClean == 2)
    local liveGlass = CountLiveActors("BP_Level7_GlassFeald_C")
    local liveMash  = CountLiveActors("BP_Level8_MashroomArea_C")
    local hasTracked = (#State.spawnedActors > 0)
        or (#State.allDecorActors > 0)
        or (#State.spawnedFieldRecords > 0)
        or (#State.spawnedExploadMash > 0)
        or (#State.removedVanillaExpload > 0)
        or (#liveGlass > 0)
        or (#liveMash > 0)
        or (#State.vineHisms > 0)
        or (#State.overlayMatHisms > 0)
        or (#State.guestVineFlowers > 0)
        or Ctx.SafeIsValid(State.decorHostActor)
        or (next(State.glassCrystalMap) ~= nil)
        or (next(State.glassFieldHisms) ~= nil)
        or (next(State.mashFieldHisms) ~= nil)
        or (next(State.mashVisualMap) ~= nil)
        or (next(State.mashForced) ~= nil)
        or (next(State.guestVineSpawnedLocs) ~= nil)
        or (next(State.mapSanForced) ~= nil)
        or (next(State.guestRainForced) ~= nil)
        or (next(State.guestRpcQueues) ~= nil)
        or (#State.activeRainZones > 0)
        or (State.rainForcedLocal == true)
        or (State.fogNormal ~= nil)
        or (State.fogShinsi ~= nil)
        or (State.heightFog ~= nil)
        or (State.l3Phase ~= "idle")
        or (#State.l3WaveShadows > 0)
        or (State.l3MapGimicCur > 0.001)
    if (not isCustom) and (not isNormalEnabled) and (not isMarathonEnabled) and (not hasTracked) then
        State.levelEpoch = State.levelEpoch + 1
        return
    end
    if Ctx.SafeIsValid(gi) and Ctx.IsMultiplayer(gi) and (not Ctx.IsRoomHost()) then
        State.levelEpoch = State.levelEpoch + 1
        return
    end

    State.levelEpoch = State.levelEpoch + 1
    local cleanEpoch = State.levelEpoch
    -- Drop stale stage gameplay/decor RPCs immediately while preserving epoch-immune (-1) teardown RPCs!
    GuestSync.PurgeNonCleanupQueues()
    local removed = 0

    -- Snapshot field records & Guest non-replicated vine locations before clearing!
    local savedFieldRecords = {}
    for _, frec in ipairs(State.spawnedFieldRecords) do
        savedFieldRecords[#savedFieldRecords + 1] = frec
    end
    local savedGuestVines = {}
    for pcAddr, locs in pairs(State.guestVineSpawnedLocs) do
        if type(locs) == "table" and #locs > 0 then
            local copy = {}
            for _, l in ipairs(locs) do copy[#copy + 1] = l end
            savedGuestVines[pcAddr] = copy
        end
    end

    -- 1. Destroy ALL dynamic Magatama-triggered field & effect actors on Host AND Vanilla Guests!
    for _, fa in ipairs(liveGlass) do
        local loc = GetActorLocSafe(fa)
        local cls = nil
        pcall(function() cls = fa:GetClass() end)
        if loc then savedFieldRecords[#savedFieldRecords + 1] = { cls = cls, loc = loc, kind = "glass" } end
        removed = removed + DestroyGlassCrystalsForField(fa:GetAddress())
        if StopAndDestroyFieldActor(fa, "glass") then removed = removed + 1 end
    end
    for _, ma in ipairs(liveMash) do
        local loc = GetActorLocSafe(ma)
        local cls = nil
        pcall(function() cls = ma:GetClass() end)
        if loc then savedFieldRecords[#savedFieldRecords + 1] = { cls = cls, loc = loc, kind = "mashroom" } end
        removed = removed + DestroyMashVisualsForField(ma:GetAddress())
        if StopAndDestroyFieldActor(ma, "mashroom") then removed = removed + 1 end
    end
    -- Replay Despawn + K2_DestroyActor for ALL recorded fields via epoch-immune (-1) hi-lane queue!
    local function replayGuestFieldDespawn(records)
        for _, frec in ipairs(records) do
            local fCls = Ctx.SafeIsValid(frec.cls) and frec.cls
                or StaticFindObject((frec.kind == "glass")
                    and "/Game/BluePrints/Interaction/BP_Level7_GlassFeald.BP_Level7_GlassFeald_C"
                    or  "/Game/BluePrints/Interaction/BP_Level8_MashroomArea.BP_Level8_MashroomArea_C")
            if Ctx.SafeIsValid(fCls) and frec.loc then
                local cRef, lRef = fCls, frec.loc
                ForEachRemoteGuestPC(function(pc)
                    EnqueueGuestRpc(pc, function(qpc)
                        if not Ctx.SafeIsValid(cRef) then return end
                        pcall(function() qpc:ClientRelayActorEvent(cRef, FName(""), lRef, FName("Despawn"), {}, {}) end)
                        pcall(function() qpc:ClientRelayActorEvent(cRef, FName(""), lRef, FName("K2_DestroyActor"), {}, {}) end)
                    end, -1, 2, false)
                end, true)
            end
        end
    end
    replayGuestFieldDespawn(savedFieldRecords)
    for _, ra in ipairs(CountLiveActors("BP_Rinu_MagatamaAmamori_C")) do
        pcall(function()
            if ra.StopEffect then ra:StopEffect() end
            if ra.DespawnActor then ra:DespawnActor() end
        end)
        if IsActorAlive(ra) then DestroyActorSafe(ra) end
        removed = removed + 1
    end
    for _, gh in ipairs(CountLiveActors("BP_Level4_Ghost_C")) do
        BroadcastActorEvent(gh, "K2_DestroyActor", {}, {}, -1, true)
        DestroyActorSafe(gh)
        removed = removed + 1
    end
    for _, bl in ipairs(CountLiveActors("School_MagatamaBell_C")) do
        pcall(function() if Ctx.SafeIsValid(bl.Audio) then bl.Audio:Stop() end end)
        BroadcastActorEvent(bl, "K2_DestroyActor", {}, {}, -1, true)
        DestroyActorSafe(bl)
        removed = removed + 1
    end

    -- 2. Destroy ALL mod-spawned actors (BP_RainCurseArea_C, BP_Higurashi_Vine_C, floor crystals, etc.)
    --    Never touches native map-placed Level 2 rain boxes or Level 16 vines!
    for _, rec in ipairs(State.spawnedActors) do
        local a = rec.actor
        if IsActorAlive(a) then
            pcall(function()
                if a.RainStop then a:RainStop() end
                if a.StopVine then a:StopVine() end
            end)
            if rec.nonRep then
                if Ctx.SafeIsValid(rec.cls) and rec.loc then
                    local cRef, lRef = rec.cls, rec.loc
                    ForEachRemoteGuestPC(function(pc)
                        EnqueueGuestRpc(pc, function(qpc)
                            if Ctx.SafeIsValid(cRef) then
                                pcall(function() qpc:ClientRelayActorEvent(cRef, FName(""), lRef, FName("K2_DestroyActor"), {}, {}) end)
                            end
                        end, -1, 1, false)
                    end, true)
                else
                    BroadcastActorEvent(a, "K2_DestroyActor", {}, {}, -1, true)
                end
            end
            DestroyActorSafe(a)
            removed = removed + 1
        end
    end
    -- Destroy EVERY tracked non-replicated BP_Higurashi_Vine_C spawned on Guests in LO lane (-1 epoch-immune)
    -- so Start/Stop_SC1Vine(false) + MPC=0 + clearGuestDebuffs in HI lane execute immediately (<100ms) first!
    if next(savedGuestVines) ~= nil then
        local vineCls = StaticFindObject("/Game/BluePrints/MapSpawnSet/BP_Higurashi_Vine.BP_Higurashi_Vine_C")
        if Ctx.SafeIsValid(vineCls) then
            local vClsRef = vineCls
            ForEachRemoteGuestPC(function(pc)
                local locs = savedGuestVines[pc:GetAddress()]
                if type(locs) == "table" and #locs > 0 then
                    for _, vLoc in ipairs(locs) do
                        local lRef = vLoc
                        EnqueueGuestRpc(pc, function(qpc)
                            if Ctx.SafeIsValid(vClsRef) then
                                pcall(function() qpc:ClientRelayActorEvent(vClsRef, FName(""), lRef, FName("K2_DestroyActor"), {}, {}) end)
                            end
                        end, -1, 1, true)
                    end
                    removed = removed + #locs
                end
            end, true)
        end
    end
    -- Destroy mod-spawned BP_ExploadMashroom_C on Guests via paced LO-lane epoch-immune queue (zero OutReliable burst!)
    if #State.spawnedExploadMash > 0 then
        local emCls = StaticFindObject(EXPLOAD_MASH_PATH)
        for _, rec in ipairs(State.spawnedExploadMash) do
            if IsActorAlive(rec.actor) then
                DestroyActorSafe(rec.actor)
                removed = removed + 1
            end
            if Ctx.SafeIsValid(emCls) and rec.loc then
                local cRef, lRef = emCls, rec.loc
                ForEachRemoteGuestPC(function(pc)
                    EnqueueGuestRpc(pc, function(qpc)
                        if Ctx.SafeIsValid(cRef) then
                            pcall(function() qpc:ClientRelayActorEvent(cRef, FName(""), lRef, FName("K2_DestroyActor"), {}, {}) end)
                        end
                    end, -1, 1, true)
                end, true)
            end
        end
    end
    removed = removed + DestroyAllVineHisms()
    ClearGlassOverlayMaterials()
    for fAddr in pairs(State.glassFieldHisms) do
        removed = removed + DestroyGlassCrystalsForField(fAddr)
    end
    for fAddr in pairs(State.glassCrystalMap) do
        removed = removed + DestroyGlassCrystalsForField(fAddr)
    end
    for fAddr in pairs(State.mashFieldHisms) do
        removed = removed + DestroyMashVisualsForField(fAddr)
    end
    for fAddr in pairs(State.mashVisualMap) do
        removed = removed + DestroyMashVisualsForField(fAddr)
    end
    -- Destroy EVERY tracked replicated StaticMeshActor (catches any orphaned async/backfill spawns!)
    for _, da in ipairs(State.allDecorActors) do
        if DestroyDecorActorSynced(da) then
            removed = removed + 1
        end
    end
    -- Stray safety sweep: catch any replicated bAlwaysRelevant RomanCristal / Mashroom_Expload / Higanbana StaticMeshActor
    -- left in PersistentLevel (vanilla map props are non-replicated sublevel actors, never touched!)
    removed = removed + SweepStrayReplicatedDecor()
    if IsActorAlive(State.decorHostActor) then
        -- Explicitly clear & destroy every attached HISM on decorHostActor before destroying the host actor!
        pcall(function()
            local hismCls = StaticFindObject("/Script/Engine.HierarchicalInstancedStaticMeshComponent")
            if Ctx.SafeIsValid(hismCls) then
                local comps = State.decorHostActor:K2_GetComponentsByClass(hismCls)
                if type(comps) == "table" then
                    for _, hc in ipairs(comps) do DestroyDecorHism(hc) end
                elseif comps then
                    comps:ForEach(function(_, elem)
                        local hc = nil
                        pcall(function() hc = elem:get() end)
                        DestroyDecorHism(hc or elem)
                    end)
                end
            end
        end)
        pcall(function() State.decorHostActor:SetActorHiddenInGame(true) end)
        DestroyActorSafe(State.decorHostActor)
        State.decorHostActor = nil
        removed = removed + 1
    end

    -- 3. Clear GameState dynamic arrays, Level 3 Shadow waves & SC1 Vine state so indices restart cleanly at 0
    if Ctx.SafeIsValid(gs) then
        pcall(function()
            local emC = gs.EnemyManagerRef
            if not Ctx.SafeIsValid(emC) then emC = FindFirstOf("BP_EnemyManager_C") end
            if Ctx.SafeIsValid(emC) and emC.DeactiveLevel3SpawnShadows then
                pcall(function() emC:DeactiveLevel3SpawnShadows() end)
            end
            if gs.Level7_SpawndGlassArea then ClearTArraySafe(gs.Level7_SpawndGlassArea) end
            if gs.Level8_SpawndMashroom then ClearTArraySafe(gs.Level8_SpawndMashroom) end
            if gs.Level_SC1_Vine == true and gs["Start/Stop_SC1Vine"] then
                State.inHook = true
                pcall(function() gs["Start/Stop_SC1Vine"](gs, false) end)
                State.inHook = false
            end
            BroadcastGameStateCall(gs, "Start/Stop_SC1Vine", {}, { "false" }, -1, true)
        end)
    end
    removed = removed + DespawnLevel3WaveShadows(gs, false)

    -- 4. Zero ALL dedicated MPC glass/mashroom scalar radii + vector positions & SC1Vine on Host & Vanilla Guests
    ZeroAllFieldMpcs(gs, -1, true)
    DarkSan.Reset(gs)
    removed = removed + Fog.Cleanup()

    -- 5. Reset player overlap arrays & debuff flags (Host + ALL remote Vanilla Guests)
    local function clearGuestDebuffs(pc)
        local gp, gps = nil, nil
        pcall(function() gp = pc:K2_GetPawn() end)
        if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
        pcall(function() gps = pc.PlayerState end)
        if Ctx.SafeIsValid(gp) then
            local pRef = gp
            EnqueueGuestRpc(pc, function(qpc)
                if IsActorAlive(pRef) then
                    pcall(function() qpc:ClientSC2Call(pRef, FName("CheckLevel7MashroomArea"), { pRef }, { "false" }) end)
                end
            end, -1, 1, false)
        end
        if Ctx.SafeIsValid(gps) then
            GuestSync.SetGuestBool(pc, gps, "InKegare_Rain", false, -1)
            GuestSync.SetGuestBool(pc, gps, "InKegare_Rain_RinuMagatama", false, -1)
            local cLvlNow = Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or 0) or 0
            if cLvlNow ~= 9 and cLvlNow ~= 13 then
                GuestSync.SetGuestBool(pc, gps, "InKegare_AllMap", false, -1)
            end
            GuestSync.SetGuestBool(pc, gps, "MapSANEffect", false, -1)
            GuestSync.SetGuestBool(pc, gps, "Level4_DarkSANEffect", false, -1)
        end
    end

    local pcs = FindAllOf("SC2PlayerController")
    if type(pcs) == "table" then
        for _, pc in ipairs(pcs) do
            if Ctx.SafeIsValid(pc) then
                local isLoc = false
                pcall(function() isLoc = pc:IsLocalController() == true end)
                if isLoc then
                    local pawn = nil
                    pcall(function() pawn = pc:K2_GetPawn() end)
                    if not Ctx.SafeIsValid(pawn) then pcall(function() pawn = pc.Pawn end) end
                    if Ctx.SafeIsValid(pawn) then
                        pcall(function()
                            if pawn.Overlapping_Level7GlassFeild then ClearTArraySafe(pawn.Overlapping_Level7GlassFeild) end
                            if pawn.Overlapping_Level8MashroomFeild then ClearTArraySafe(pawn.Overlapping_Level8MashroomFeild) end
                            if pawn.OverlapRainArea then ClearTArraySafe(pawn.OverlapRainArea) end
                            if pawn.OverlapRainArea_RinuMagatama then ClearTArraySafe(pawn.OverlapRainArea_RinuMagatama) end
                            if pawn.OverlapRainArea_ForRainEffect then ClearTArraySafe(pawn.OverlapRainArea_ForRainEffect) end
                            if pawn.CheckLevel7MashroomArea then
                                pcall(function() pawn:CheckLevel7MashroomArea(false, pawn) end)
                            end
                            if pawn.IsoverlapMashroom ~= nil then pawn.IsoverlapMashroom = false end
                            if pawn.IsCompasNoizing ~= nil then pawn.IsCompasNoizing = false end
                            if pawn.IsInRainEffectArea ~= nil then pawn.IsInRainEffectArea = false end
                            local ps = pawn.PlayerState
                            if Ctx.SafeIsValid(ps) then
                                if ps.InKegare_Rain ~= nil then ps.InKegare_Rain = false end
                                if ps.InKegare_Rain_RinuMagatama ~= nil then ps.InKegare_Rain_RinuMagatama = false end
                                local cLvlNow = Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or 0) or 0
                                if cLvlNow ~= 9 and cLvlNow ~= 13 and ps.InKegare_AllMap ~= nil then
                                    ps.InKegare_AllMap = false
                                end
                                if ps.MapSANEffect ~= nil then ps.MapSANEffect = false end
                                if ps.Level4_DarkSANEffect ~= nil then ps.Level4_DarkSANEffect = false end
                            end
                        end)
                    end
                else
                    clearGuestDebuffs(pc)
                end
            end
        end
    end

    -- Confirming delayed cleanup pulses (350ms & 1200ms) ONLY on end-of-stage / Base transitions!
    -- NEVER schedule delayed cleanup during StartLevel (otherwise +1200ms pulse destroys +1050ms Map-Wide start fields & zeros MPCs!)
    if reason ~= "StartLevel" and (#savedFieldRecords > 0 or removed > 0) then
        for _, dMs in ipairs({ 350, 1200 }) do
            DelayOnGameThread(dMs, function()
                if State.levelEpoch ~= cleanEpoch then return end
                if State.stageStartedEpoch == cleanEpoch or State.mapWideStartEpoch == cleanEpoch then return end
                local gsNow = Ctx.GetGameState()
                if Ctx.SafeIsValid(gsNow) then ZeroAllFieldMpcs(gsNow, -1, true) end
                if #savedFieldRecords > 0 then replayGuestFieldDespawn(savedFieldRecords) end
                SweepStrayReplicatedDecor()
                ForEachRemoteGuestPC(clearGuestDebuffs, true)
            end)
        end
    end

    -- 6. Reset transient state (preserve still-valid pawns in rainBpSpawned AND epoch-immune -1 cleanup RPCs!)
    State.lastMagTriggerAt = 0
    State.lastTriggeredMagCount = -1
    State.lastMagLoc = nil
    State.lastMagActor = nil
    State.lastMagTakerPS = nil
    State.lastMagCapturedAt = 0
    State.stageStartedEpoch = -1
    State.processedActors = {}
    State.knownGardians = {}
    State.knownShadows = {}
    State.lightBaseAtten = {}
    State.mpcLastGuestSend = {}
    State.mashForced = {}
    State.mashDiagLogged = false
    State.glassDiagLogged = false
    State.ghostEnforcedAddrs = {}
    State.trackedZones = { glass = {}, mashroom = {}, ghost = {}, bell = {}, rain = {} }
    State.rainBaseSpec = {}
    State.rainBoxCache = {}
    State.rainAreaForcedLocal = false
    State.rainAreaDiagLogged = false
    State.pcCache = { list = {}, at = 0, epoch = -1 }
    State.wideGlassStream = nil
    State.wideVineStream = nil
    State.vineTileClaimed = {}
    State.guestVineState = {}
    State.guestVineLastPumpAt = 0
    State.guestVineDecorSpawned = false
    State.guestVineSpawnedLocs = {}
    State.guestVineFlowers = {}
    State.guestPrewarmed = {}
    State.guestPrewarmReadyAt = {}
    State.guestInitialSynced = {}
    State.guestSeenFields = {}
    State.glassGuestEnforced = {}
    State.glassFieldBornAt = {}
    State.hostGlassRetryAt = 0
    State.mapSanForced = {}
    State.guestRainForced = {}
    State.darkSanL4SuppressedPCs = {}
    State.startGimmickCatchupAt = 0
    State.kuonCache = { list = {}, at = 0, epoch = -1 }
    State.activeRainZones = {}
    State.modSpawnedRainAreas = {}
    State.lastClearWeatherActive = false
    State.rainForcedLocal = false
    State.shinsiKegareLocal = false
    State.shinsiKegareGuests = {}
    State.guestLightState = {}
    State.spawnedActors = {}
    State.allDecorActors = {}
    State.spawnedFieldRecords = {}
    State.exploadMashPlacedEpoch = -1
    State.exploadMashSpawnDoneEpoch = -1
    -- Prune old (>90s) destroyed actor addresses while keeping recent ones alive until UE5 GC collects them!
    local nowPrune = os.clock()
    for dAddr, dAt in pairs(State.destroyedAddrs) do
        if (nowPrune - (tonumber(dAt) or 0)) > 90.0 then
            State.destroyedAddrs[dAddr] = nil
        end
    end
    if reason == "StartLevel" or reason == "RestartGameFromDeath" or reason == "AddMagatamaReset" then
        if #State.capturedTransitions > 0 then
            State.capturedTransitionsEpoch = State.levelEpoch
        end
    else
        State.capturedTransitions = {}
        State.capturedTransitionsEpoch = -1
        State.capturedAreaSpec = nil
    end
    State.mapWideStartEpoch = -1
    State.glassMapWideFilled = -1
    State.exploadMashBaseRadius = {}
    State.spawnedExploadMash = {}
    State.exploadMashSyncedPCs = {}
    State.exploadTriggered = {}
    State.exploadPodCache = {}
    State.nonCdoAddrs = {}
    State.cdoAddrs = {}
    GuestSync.PurgeNonCleanupQueues()
    State.removedVanillaExpload = {}
    State.decorHostActor = nil
    State.glassCrystalMap = {}
    State.glassFieldHisms = {}
    State.glassTileClaimed = {}
    State.mashFieldHisms = {}
    State.mashVisualMap = {}
    State.mashTileClaimed = {}
    State.lateJoinSynced = {}
    State.overlayMatHisms = {}
    State.glassOverlayChecked = false
    State.vineHisms = {}
    State.vineFullMapSpawned = false
    State.mapGeo = nil
    State.mapGeoEpoch = -1
    State.crystalDiagLogged = false
    State.vineDiagLogged = false
    State.kuonLastMoveAt = {}
    State.kuonLastDriveAt = 0
    State.kuonDiagLogged = false
    State.sfxSirenObj = nil
    State.sfxElecDownObj = nil
    State.sfxGardianObj = nil
    State.sfxVineObj = nil
    State.sfxGlassObj = nil
    State.sfxMashObj = nil
    State.guestSoundPrewarmAt = {}
    State.nsGlassObj = nil
    State.nsVineObj = nil
    State.glassOverlayMat = nil
    State.mashMeshObj = nil
    State.mashMatObj = nil
    State.vineMeshObj = nil
    State.mpcMainObj = nil
    State.mpcGlassObj = nil
    State.mpcMashroomObj = nil
    State.crystalMeshes = {}
    State.crystalDeferPending = false
    State.higanMeshes = {}
    ResetLevel3ShadowState()
    local liveRainBp = {}
    for addr, pObj in pairs(State.rainBpSpawned) do
        if Ctx.SafeIsValid(pObj) then liveRainBp[addr] = pObj end
    end
    State.rainBpSpawned = liveRainBp

    if removed > 0 then
        LogAlwaysSafe("StageGimmick Cleanup[%s]: destroyed %d leftover actors, reset MPC & overlap flags", tostring(reason or "reset"), removed)
    end
end

-- =============================================================================
-- 7b. Mid-Game Late-Joiner Active Stage Gimmick Sync (Single-Guest Targeted!)
--     Replays already-triggered Glass/Mushroom fields + MPC radii, Higanbana
--     SC1Vine, Rain Curse zones, Level 3 MapGimic, and replicated decor meshes
--     ONLY to the newly arrived Vanilla Guest without duplicating on others.
-- =============================================================================
function M.ResetGuestSyncForResync(pc)
    if not Ctx.SafeIsValid(pc) then return end
    local pcAddr = pc:GetAddress()
    if pcAddr then
        State.lateJoinSynced[pcAddr] = nil
        State.exploadMashSyncedPCs[pcAddr] = nil
        State.guestVineState[pcAddr] = nil
        State.guestPrewarmed[pcAddr] = nil
        State.guestPrewarmReadyAt[pcAddr] = nil
        State.guestInitialSynced[pcAddr] = nil
        State.guestSeenFields[pcAddr] = nil
        State.darkSanL4SuppressedPCs[pcAddr] = nil
        local pref = tostring(pcAddr) .. "_"
        for k in pairs(State.glassGuestEnforced) do
            if type(k) == "string" and k:sub(1, #pref) == pref then
                State.glassGuestEnforced[k] = nil
            end
        end
    end
    local gp = nil
    pcall(function() gp = pc:K2_GetPawn() end)
    if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
    if Ctx.SafeIsValid(gp) then
        State.mashForced[gp:GetAddress()] = nil
    end
end

function M.SyncActiveGimmicksToLateJoiner(pc, gs, gi, isRefresh)
    if not Ctx or not IsActorAlive(pc) then return false end
    if not Ctx.SafeIsValid(gi) then gi = Ctx.GetGameInstance() end
    if not M.CanRun(gi) then return false end
    if not Ctx.SafeIsValid(gs) then gs = Ctx.GetGameState() end
    if not Ctx.SafeIsValid(gs) then return false end

    local isLoc = false
    pcall(function() isLoc = (pc:IsLocalController() == true) end)
    if isLoc then return false end

    local pcAddr = pc:GetAddress()
    local myEpoch = State.levelEpoch
    local kml = StaticFindObject("/Script/Engine.Default__KismetMaterialLibrary")
    local mapOwner = GetMapLifetimeOwner(gs)
    local r = M.GetRangeScale()
    local diff = 1
    pcall(function() diff = tonumber(gi.CurrentDificulty) or 1 end)

    local function enqueueMpcRadiiToGuest(kind)
        if not Ctx.SafeIsValid(kml) then return 0 end
        local mpc, list = EnsureKindMpc(kind)
        if (not Ctx.SafeIsValid(mpc)) or type(list) ~= "table" then return 0 end
        local sent = 0
        for _, rec in ipairs(list) do
            local val = 0.0
            pcall(function() val = tonumber(kml:GetScalarParameterValue(gs, mpc, rec.fname)) or 0.0 end)
            if val > 1.0 then
                local pName, pValStr = rec.nameStr, string.format("%.2f", val)
                local mpcRef = mpc
                EnqueueGuestRpc(pc, function(qpc)
                    local gsNow = Ctx.GetGameState()
                    if Ctx.SafeIsValid(gsNow) and Ctx.SafeIsValid(kml) and Ctx.SafeIsValid(mpcRef) then
                        pcall(function()
                            qpc:ClientSC2Call(kml, FName("SetScalarParameterValue"), { gsNow, mpcRef }, { pName, pValStr })
                        end)
                    end
                end, myEpoch, 1, false)
                sent = sent + 1
            end
        end
        return sent
    end

    -- Refresh call (3.2s post-arrival): refresh lightweight MPC scalars + Glass collision pulse (beats 3s Radius timeline!)
    if isRefresh then
        local nG = enqueueMpcRadiiToGuest("glass")
        local nM = enqueueMpcRadiiToGuest("mashroom")
        local glassNow = CountLiveActors("BP_Level7_GlassFeald_C")
        if #glassNow > 0 then
            local wideG = IsKindMapWide("glass")
            local gScaleVal = wideG and MAP_WIDE_SCALE or r
            local gScaleStr = (wideG or math.abs(r - 1.0) > 0.01)
                and string.format("(X=%.3f,Y=%.3f,Z=%.3f)", gScaleVal, gScaleVal, gScaleVal) or nil
            for _, fa in ipairs(glassNow) do
                local loc = GetActorLocSafe(fa)
                local cls, clsName = nil, FName("")
                pcall(function()
                    cls = fa:GetClass()
                    if Ctx.SafeIsValid(cls) and cls.GetFName then clsName = cls:GetFName() end
                end)
                if loc and Ctx.SafeIsValid(cls) then
                    GuestSync.PulseGlassCollision(pc, cls, clsName, loc, gScaleStr, myEpoch)
                end
            end
        end
        local vineOnR = false
        pcall(function() vineOnR = (gs.Level_SC1_Vine == true) end)
        if Ctx.SafeIsValid(kml) then
            local mpcMain = LoadAssetCached(MPC_MAIN_PATH, "mpcMainObj", "MaterialParameterCollection")
            if Ctx.SafeIsValid(mpcMain) then
                if vineOnR then
                    EnqueueGuestRpc(pc, function(qpc)
                        pcall(function() qpc:ClientSC2Call(kml, FName("SetScalarParameterValue"), { gs, mpcMain }, { "SC1Vine", "1.00" }) end)
                    end, myEpoch, 1, false)
                end
                if State.l3MapGimicCur > 0.05 then
                    local vStr = string.format("%.2f", State.l3MapGimicCur)
                    EnqueueGuestRpc(pc, function(qpc)
                        pcall(function() qpc:ClientSC2Call(kml, FName("SetScalarParameterValue"), { gs, mpcMain }, { "MapGimic", vStr }) end)
                    end, myEpoch, 1, false)
                end
            end
        end
        if (nG + nM) > 0 or #glassNow > 0 or vineOnR or State.l3MapGimicCur > 0.05 then
            LogAlwaysSafe("StageGimmick: Late-joiner refresh MPC/Glass (glass=%d, mash=%d, vine=%s)", nG, nM, tostring(vineOnR))
            return true
        end
        return false
    end

    if State.lateJoinSynced[pcAddr] == myEpoch then return false end
    State.lateJoinSynced[pcAddr] = myEpoch
    State.guestInitialSynced[pcAddr] = myEpoch

    -- Pre-warm all enabled cross-stage classes/MPCs/sounds first!
    GuestSync.Prewarm(pc, gi, myEpoch)

    local syncedParts = {}

    -- Resolve Guest Pawn & clear stale mashForced entry so EnforceCrossStageZones re-applies Mushroom flag immediately!
    local guestPawn = nil
    local guestLoc = nil
    pcall(function()
        guestPawn = pc:K2_GetPawn()
        if not Ctx.SafeIsValid(guestPawn) then guestPawn = pc.Pawn end
        if IsActorAlive(guestPawn) then
            State.mashForced[guestPawn:GetAddress()] = nil
            guestLoc = GetActorLocSafe(guestPawn)
        end
    end)
    if not guestLoc then
        local _, al = GetAnchorPlayerAndLoc(gi, gs, State.lastMagLoc)
        guestLoc = al
    end

    -- Enqueue paced decor sync in LOW-priority lane so gameplay RPCs are NEVER starved!
    local function enqueueDecorActorsToGuest(actorMap, meshObj, matObj)
        if not Ctx.SafeIsValid(meshObj) or type(actorMap) ~= "table" then return 0 end
        local n = 0
        for _, list in pairs(actorMap) do
            if type(list) == "table" then
                for _, a in ipairs(list) do
                    if IsActorAlive(a) then
                        local aRef = a
                        EnqueueGuestRpc(pc, function(qpc)
                            if State.levelEpoch ~= myEpoch or (not IsActorAlive(aRef)) then return end
                            pcall(function()
                                qpc:ClientSC2Call(aRef, FName("SetMobility"), {}, { "Movable" })
                                qpc:ClientSC2Call(aRef, FName("SetActorEnableCollision"), {}, { "false" })
                                qpc:ClientSC2Call(aRef, FName("SetActorHiddenInGame"), {}, { "false" })
                                local smc = aRef.StaticMeshComponent
                                if Ctx.SafeIsValid(smc) then
                                    qpc:ClientSC2Call(smc, FName("SetStaticMesh"), { meshObj }, {})
                                    if Ctx.SafeIsValid(matObj) then
                                        qpc:ClientSC2Call(smc, FName("SetMaterial"), { matObj }, { "0" })
                                    end
                                    qpc:ClientSC2Call(smc, FName("SetVisibility"), {}, { "true", "true" })
                                end
                            end)
                        end, myEpoch, 5, true)
                        n = n + 1
                    end
                end
            end
        end
        return n
    end

    -- Backfill replicated decor StaticMeshActors ONLY if Host originally had 0 guests when field fired (strictly capped 10/24!)
    local pendingBackfill = { glass = 0, mashroom = 0 }
    local function backfillGuestDecorForField(kind, fieldRef, fAddr, centerLoc, radius, meshObj, matObj, baseScale, zRatio, perFieldCap, globalCap)
        if (not Ctx.SafeIsValid(meshObj)) or (not centerLoc) then return 0 end
        local mapTbl = (kind == "glass") and State.glassCrystalMap or State.mashVisualMap
        local existing = mapTbl[fAddr]
        if type(existing) == "table" then
            local live = {}
            for _, a in ipairs(existing) do if IsActorAlive(a) then live[#live + 1] = a end end
            mapTbl[fAddr] = (#live > 0) and live or nil
            if #live > 0 then return 0 end
        end
        local totalLive = pendingBackfill[kind] or 0
        for _, list in pairs(mapTbl) do
            if type(list) == "table" then
                for _, a in ipairs(list) do if IsActorAlive(a) then totalLive = totalLive + 1 end end
            end
        end
        local budget = math.min(perFieldCap, math.max(0, globalCap - totalLive))
        if budget <= 0 then return 0 end

        local geo = CollectAllMapGeometry(gs)
        local floors = geo.floors or {}
        if #floors == 0 then return 0 end
        local radSq = radius * radius
        local zTol = math.max(400.0, radius * 0.16)
        local near = {}
        for _, t in ipairs(floors) do
            local d2 = DistSq2D({ X = t.cx, Y = t.cy }, centerLoc)
            if d2 <= radSq and math.abs(t.z - centerLoc.Z) <= zTol then
                near[#near + 1] = { t = t, d2 = d2 }
            end
        end
        if #near == 0 then return 0 end
        table.sort(near, function(a, b) return a.d2 < b.d2 end)

        local smCls = StaticFindObject("/Script/Engine.StaticMeshActor")
        local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
        if (not Ctx.SafeIsValid(smCls)) or (not Ctx.SafeIsValid(gsStatics)) then return 0 end

        local picks = {}
        local step = math.max(1, math.floor(#near / budget))
        for idx = 1, #near, step do
            if #picks >= budget then break end
            picks[#picks + 1] = near[idx].t
        end
        pendingBackfill[kind] = (pendingBackfill[kind] or 0) + #picks
        local spawnedList = mapTbl[fAddr] or {}
        mapTbl[fAddr] = spawnedList
        local gMs = 80
        for startI = 1, #picks, 2 do
            local sI = startI
            local eI = math.min(#picks, startI + 1)
            DelayOnGameThread(gMs, function()
                if State.levelEpoch ~= myEpoch then return end
                if fieldRef ~= nil and (not IsActorAlive(fieldRef)) then return end
                for k = sI, eI do
                    local t = picks[k]
                    local mult = 0.88 + math.random() * 0.35
                    local sc = { X = baseScale * mult, Y = baseScale * mult, Z = baseScale * mult * zRatio }
                    local sp = { X = t.cx, Y = t.cy, Z = t.z - 3.0 }
                    local spawned = SpawnReplicatedDecorMesh(gs, smCls, gsStatics, mapOwner, meshObj, sp, math.random() * 6.283185, sc, myEpoch, matObj)
                    if Ctx.SafeIsValid(spawned) then
                        spawnedList[#spawnedList + 1] = spawned
                    end
                end
            end)
            gMs = gMs + 140
        end
        return #picks
    end

    -- Phase 1 (High-priority Core Gameplay State — ALWAYS drains ahead of decor streams!):
    -- 1) Active Level 7 Glass Fields + Collision Pulse + MPC radii
    local glassFields = CountLiveActors("BP_Level7_GlassFeald_C")
    local glassMeshes = (#glassFields > 0) and EnsureGlassCrystalMeshes() or {}
    local glassMesh1 = (#glassMeshes > 0) and glassMeshes[1].mesh or nil
    local rubyMat = (#glassFields > 0) and LoadAssetCached("/Game/Materials/Master/M_RomanGlassFeald_Inst.M_RomanGlassFeald_Inst", "glassOverlayMat") or nil
    if #glassFields > 0 then
        local wideG = IsKindMapWide("glass")
        local gScaleVal = wideG and MAP_WIDE_SCALE or r
        local needScale = wideG or (math.abs(r - 1.0) > 0.01)
        local gScaleStr = needScale and string.format("(X=%.3f,Y=%.3f,Z=%.3f)", gScaleVal, gScaleVal, gScaleVal) or nil
        local pcRefG = pc
        for _, fa in ipairs(glassFields) do
            local loc = GetActorLocSafe(fa)
            local cls = nil
            local clsName = FName("")
            pcall(function()
                cls = fa:GetClass()
                if Ctx.SafeIsValid(cls) and cls.GetFName then clsName = cls:GetFName() end
            end)
            if loc then
                if not GuestSync.HasSeenField(pc, "glass", loc) then
                    GuestSync.MarkFieldSeen(pc, "glass", loc)
                    local locStr = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", loc.X or 0, loc.Y or 0, loc.Z or 0)
                    EnqueueGuestRpc(pc, function(qpc)
                        local gsNow = Ctx.GetGameState()
                        if Ctx.SafeIsValid(gsNow) then
                            pcall(function() qpc:ClientSC2Call(gsNow, FName("SpawnMapGimick_Level7_Glass"), { gsNow }, { locStr }) end)
                        end
                    end, myEpoch, 1, false)
                end
                if Ctx.SafeIsValid(cls) then
                    local cRef, cnRef, lRef = cls, clsName, loc
                    DelayOnGameThread(280, function()
                        if State.levelEpoch == myEpoch and IsActorAlive(pcRefG) and Ctx.SafeIsValid(cRef) then
                            GuestSync.PulseGlassCollision(pcRefG, cRef, cnRef, lRef, gScaleStr, myEpoch)
                        end
                    end)
                end
            end
        end
        enqueueMpcRadiiToGuest("glass")
        syncedParts[#syncedParts + 1] = string.format("glass=%d", #glassFields)
    end

    -- 2) Active Level 8 Mushroom Areas + MPC radii (native spore mist + MPC only, no synthetic wall/floor mushroom blobs!)
    local mashFields = CountLiveActors("BP_Level8_MashroomArea_C")
    if #mashFields > 0 then
        for _, ma in ipairs(mashFields) do
            local loc = GetActorLocSafe(ma)
            if loc and (not GuestSync.HasSeenField(pc, "mash", loc)) then
                GuestSync.MarkFieldSeen(pc, "mash", loc)
                local locStr = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", loc.X or 0, loc.Y or 0, loc.Z or 0)
                EnqueueGuestRpc(pc, function(qpc)
                    local gsNow = Ctx.GetGameState()
                    if Ctx.SafeIsValid(gsNow) then
                        pcall(function() qpc:ClientSC2Call(gsNow, FName("SpawnMapGimick_Level8_Mashroom"), { gsNow }, { locStr }) end)
                    end
                end, myEpoch, 1, false)
            end
        end
        enqueueMpcRadiiToGuest("mashroom")
        syncedParts[#syncedParts + 1] = string.format("mash=%d", #mashFields)
    end

    -- 3) Active DLC 1-1 Higanbana Vine core flag + MPC + single tracked proximity vine stream + flowers
    local vineOn = false
    pcall(function() vineOn = (gs.Level_SC1_Vine == true) end)
    if vineOn then
        EnqueueGuestRpc(pc, function(qpc)
            local gsNow = Ctx.GetGameState()
            if Ctx.SafeIsValid(gsNow) then
                pcall(function() qpc:ClientSC2Call(gsNow, FName("Start/Stop_SC1Vine"), {}, { "true" }) end)
            end
        end, myEpoch, 1, false)
        if Ctx.SafeIsValid(kml) then
            local mpcMain = LoadAssetCached(MPC_MAIN_PATH, "mpcMainObj", "MaterialParameterCollection")
            if Ctx.SafeIsValid(mpcMain) then
                EnqueueGuestRpc(pc, function(qpc)
                    pcall(function() qpc:ClientSC2Call(kml, FName("SetScalarParameterValue"), { gs, mpcMain }, { "SC1Vine", "1.00" }) end)
                end, myEpoch, 1, false)
            end
        end
        if (tonumber(gi.CurrentLevel) or 0) ~= 16 then
            if not State.guestVineDecorSpawned then
                GuestSync.BackfillGuestVineFlowers(gi, gs, myEpoch)
            elseif #State.guestVineFlowers > 0 then
                local fMeshes = EnsureHiganbanaFlowerMeshes()
                local fMesh1 = (#fMeshes > 0) and fMeshes[1].mesh or nil
                if Ctx.SafeIsValid(fMesh1) then
                    enqueueDecorActorsToGuest({ State.guestVineFlowers }, fMesh1, nil)
                end
            end
            local existingV = State.guestVineState[pcAddr]
            if (not existingV) or existingV.epoch ~= myEpoch then
                State.guestVineState[pcAddr] = nil
                PumpGuestVineStream(gi, gs, pc, true)
            else
                PumpGuestVineStream(gi, gs, pc, false)
            end
        end
        syncedParts[#syncedParts + 1] = "vine"
    end

    -- 4) Active Level 4 Ghosts (deferred past NetGUID pre-warm so cross-stage ActorClass NEVER resolves NULL!)
    local ghosts = CountLiveActors("BP_Level4_Ghost_C")
    if #ghosts > 0 then
        local ghostCls = LoadAssetCached("/Game/BluePrints/Enemy/Level4_Ghost/BP_Level4_Ghost.BP_Level4_Ghost_C", nil)
        if Ctx.SafeIsValid(ghostCls) then
            local pendingG = {}
            for _, gh in ipairs(ghosts) do
                local loc = GetActorLocSafe(gh)
                if loc and (not GuestSync.HasSeenField(pc, "ghost", loc)) then
                    GuestSync.MarkFieldSeen(pc, "ghost", loc)
                    pendingG[#pendingG + 1] = loc
                end
            end
            if #pendingG > 0 then
                local pcRefGh, clsRefGh = pc, ghostCls
                DelayOnGameThread(320, function()
                    if State.levelEpoch ~= myEpoch or (not IsActorAlive(pcRefGh)) or (not Ctx.SafeIsValid(clsRefGh)) then return end
                    for _, loc in ipairs(pendingG) do
                        local xf = {
                            Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
                            Translation = { X = loc.X or 0.0, Y = loc.Y or 0.0, Z = loc.Z or 0.0 },
                            Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
                        }
                        EnqueueGuestRpc(pcRefGh, function(qpc)
                            if Ctx.SafeIsValid(clsRefGh) then
                                pcall(function() qpc:ClientSC2Spawn(clsRefGh, xf, FName(""), {}, {}) end)
                            end
                        end, myEpoch, 1, false)
                    end
                end)
                syncedParts[#syncedParts + 1] = string.format("ghost=%d", #pendingG)
            end
        end
    end

    -- 4b) Active Level 1 School Bells (pre-warmed + scaled)
    local bells = CountLiveActors("School_MagatamaBell_C")
    if #bells > 0 then
        local bellCls = LoadAssetCached("/Game/BluePrints/School_MagatamaBell.School_MagatamaBell_C", nil)
        if Ctx.SafeIsValid(bellCls) then
            local pendingB = {}
            for _, bl in ipairs(bells) do
                local loc = GetActorLocSafe(bl)
                if loc and (not GuestSync.HasSeenField(pc, "bell", loc)) then
                    GuestSync.MarkFieldSeen(pc, "bell", loc)
                    pendingB[#pendingB + 1] = loc
                end
            end
            if #pendingB > 0 then
                local wideB = IsKindMapWide("bell")
                local bScale = wideB and MAP_WIDE_SCALE or r
                local pcRefB, clsRefB = pc, bellCls
                DelayOnGameThread(320, function()
                    if State.levelEpoch ~= myEpoch or (not IsActorAlive(pcRefB)) or (not Ctx.SafeIsValid(clsRefB)) then return end
                    for _, loc in ipairs(pendingB) do
                        local xf = {
                            Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
                            Translation = { X = loc.X or 0.0, Y = loc.Y or 0.0, Z = loc.Z or 0.0 },
                            Scale3D = { X = bScale, Y = bScale, Z = bScale },
                        }
                        EnqueueGuestRpc(pcRefB, function(qpc)
                            if Ctx.SafeIsValid(clsRefB) then
                                pcall(function() qpc:ClientSC2Spawn(clsRefB, xf, FName(""), {}, {}) end)
                            end
                        end, myEpoch, 1, false)
                    end
                end)
                syncedParts[#syncedParts + 1] = string.format("bell=%d", #pendingB)
            end
        end
    end

    -- 5) Active Map-Placed RainCurseArea & Magatama Rain-Leak
    local rainAreas = CountLiveActors("BP_RainCurseArea_C")
    local queuedRainBp = false
    if #rainAreas > 0 or #State.activeRainZones > 0 then
        EnqueueGuestRpc(pc, function(qpc)
            local pawn = nil
            pcall(function() pawn = qpc:K2_GetPawn() end)
            if not Ctx.SafeIsValid(pawn) then pcall(function() pawn = qpc.Pawn end) end
            if IsActorAlive(pawn) then
                pcall(function() qpc:ClientSC2Call(pawn, FName("SpawnRainBP"), {}, {}) end)
                State.rainBpSpawned[pawn:GetAddress()] = pawn
            end
        end, myEpoch, 1, false)
        queuedRainBp = true
    end
    -- Cap RainCurseArea scaling RPCs to <= 32 in LO lane (stages like School can have 700+ BP_RainCurseArea_C tiles!)
    if #rainAreas > 0 and math.abs(r - 1.0) > 0.01 then
        local capRain = math.min(#rainAreas, 32)
        for ri = 1, capRain do
            local raRef = rainAreas[ri]
            EnqueueGuestRpc(pc, function(qpc)
                if not IsActorAlive(raRef) then return end
                pcall(function()
                    local ac = raRef.AreaCollision
                    if Ctx.SafeIsValid(ac) and ac.GetUnscaledBoxExtent then
                        local ext = ac:GetUnscaledBoxExtent()
                        if ext then
                            local str = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", ext.X or 200, ext.Y or 200, ext.Z or 200)
                            qpc:ClientSC2Call(ac, FName("SetBoxExtent"), {}, { str, "true" })
                        end
                    end
                    local rc = raRef.RainEffectCollision
                    if Ctx.SafeIsValid(rc) and rc.GetUnscaledSphereRadius then
                        local rad = tonumber(rc:GetUnscaledSphereRadius()) or 0
                        if rad > 10 then
                            qpc:ClientSC2Call(rc, FName("SetSphereRadius"), {}, { string.format("%.1f", rad), "true" })
                        end
                    end
                end)
            end, myEpoch, 2, true)
        end
    end
    if #State.activeRainZones > 0 then
        local cwActive = ClearWeather.IsActive(gsNow)
        local netLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
        for _, z in ipairs(State.activeRainZones) do
            local zRef = z
            if IsActorAlive(zRef.mag) then
                EnqueueGuestRpc(pc, function(qpc)
                    if not IsActorAlive(zRef.mag) then return end
                    pcall(function()
                        if Ctx.SafeIsValid(netLib) then
                            qpc:ClientSC2Call(netLib, FName("SC2_SetBoolByName"), { zRef.mag }, { "StartEffectMagatamaRain", "true" })
                        end
                        local rinuCol = zRef.mag.RinuRainCollision
                        if Ctx.SafeIsValid(rinuCol) then
                            qpc:ClientSC2Call(rinuCol, FName("SetSphereRadius"), {}, { string.format("%.1f", zRef.radius or 800.0), "true" })
                        end
                        if cwActive then
                            qpc:ClientSC2Call(zRef.mag, FName("CaltaRainStop"), {}, {})
                            if Ctx.SafeIsValid(rinuCol) then
                                qpc:ClientSC2Call(rinuCol, FName("SetCollisionEnabled"), {}, { "NoCollision" })
                            end
                        else
                            qpc:ClientSC2Call(zRef.mag, FName("CaltaRainRestart"), {}, {})
                        end
                    end)
                end, myEpoch, 2, false)
            end
        end
        if cwActive then
            for _, ra in ipairs(State.modSpawnedRainAreas) do
                if IsActorAlive(ra) then
                    local raRef = ra
                    EnqueueGuestRpc(pc, function(qpc)
                        if IsActorAlive(raRef) then
                            pcall(function() qpc:ClientSC2Call(raRef, FName("RainStop"), {}, {}) end)
                        end
                    end, myEpoch, 1, false)
                end
            end
        end
        syncedParts[#syncedParts + 1] = string.format("rain=%d", #State.activeRainZones)
    elseif queuedRainBp then
        syncedParts[#syncedParts + 1] = string.format("rainArea=%d", #rainAreas)
    end

    -- 6) Level 3 & Level 5 Sound pre-warm & MapGimic scalar
    local sCfg = M.GetSettings()
    if sCfg.enShadow == 2 or sCfg.enGardian == 2 then
        if sCfg.enShadow == 2 then
            PrewarmGuestSoundAsset(SFX_L3_SIREN_PATH, "sfxSirenObj", pc)
            PrewarmGuestSoundAsset(SFX_L3_END_PATH, "sfxElecDownObj", pc)
        end
        if sCfg.enGardian == 2 then
            PrewarmGuestSoundAsset(SFX_L5_GARDIAN_PATH, "sfxGardianObj", pc)
        end
    end
    if State.l3MapGimicCur > 0.05 and Ctx.SafeIsValid(kml) then
        local mpcMain = LoadAssetCached(MPC_MAIN_PATH, "mpcMainObj", "MaterialParameterCollection")
        if Ctx.SafeIsValid(mpcMain) then
            local vStr = string.format("%.2f", State.l3MapGimicCur)
            EnqueueGuestRpc(pc, function(qpc)
                pcall(function() qpc:ClientSC2Call(kml, FName("SetScalarParameterValue"), { gs, mpcMain }, { "MapGimic", vStr }) end)
            end, myEpoch, 1, false)
            syncedParts[#syncedParts + 1] = string.format("l3=%.2f", State.l3MapGimicCur)
        end
    end

    -- 7) Removed Level 8 vanilla pumpkins (when enExploadMash == 0 or trimmed)
    if #State.removedVanillaExpload > 0 then
        for _, rec in ipairs(State.removedVanillaExpload) do
            if Ctx.SafeIsValid(rec.cls) and rec.loc then
                local cRef, lRef = rec.cls, rec.loc
                EnqueueGuestRpc(pc, function(qpc)
                    pcall(function() qpc:ClientRelayActorEvent(cRef, FName(""), lRef, FName("K2_DestroyActor"), {}, {}) end)
                end, myEpoch, 1, false)
            end
        end
    end

    -- 7b) Level 4 Darkness SAN suppression for late-joiner when enDarkSan == 0 on Level 4
    if (tonumber(gi.CurrentLevel) or 0) == 7 and ClampInt(sCfg.enDarkSan, 0, 2, 1) == 0 then
        local l4 = State.darkSanL4Actor
        if not IsActorAlive(l4) then
            pcall(function() l4 = FindFirstOf("Level4_Reibyou_C") end)
            if IsActorAlive(l4) then
                State.darkSanL4Actor = l4
                State.darkSanL4Epoch = myEpoch
            end
        end
        if IsActorAlive(l4) then
            local gPs = nil
            pcall(function() gPs = pc.PlayerState end)
            DarkSan.SuppressLevel4Guest(pc, gPs, l4, myEpoch)
            State.darkSanL4SuppressedPCs[pcAddr] = myEpoch
            syncedParts[#syncedParts + 1] = "darkSan=OFF"
        end
    end

    -- 7c) Active Custom Fog Gimmicks (Normal Distance/Volumetric Fog & Shinshi Mist Fog)
    local fogSyncStr = Fog.SyncLateJoiner(pc, myEpoch)
    if fogSyncStr then
        syncedParts[#syncedParts + 1] = fogSyncStr
    end

    -- Phase 2 (+1000ms after arrival — lets UE5 ActorChannels settle completely before LOW-priority visual streams!):
    local pcRef = pc
    DelayOnGameThread(1000, function()
        if State.levelEpoch ~= myEpoch or (not IsActorAlive(pcRef)) then return end
        local gsNow = Ctx.GetGameState()
        if not Ctx.SafeIsValid(gsNow) then return end

        -- 2a) Unexploded Forest Village Exploding Mushrooms (pre-warm FNetGUIDCache first, then LOW-priority paced spawn!)
        if #State.spawnedExploadMash > 0 and State.exploadMashSpawnDoneEpoch == myEpoch and State.exploadMashSyncedPCs[pcAddr] ~= myEpoch then
            State.exploadMashSyncedPCs[pcAddr] = myEpoch
            local emCls = LoadAssetCached(EXPLOAD_MASH_PATH, nil)
            if Ctx.SafeIsValid(emCls) then
                local liveUnexploded = {}
                for _, rec in ipairs(State.spawnedExploadMash) do
                    if IsActorAlive(rec.actor) and rec.loc then
                        local addr = rec.actor:GetAddress()
                        local intact = (not State.exploadTriggered[addr])
                        if intact then
                            pcall(function() intact = IsUObjectLive(rec.actor.TriggerCollision) end)
                        end
                        if intact then liveUnexploded[#liveUnexploded + 1] = rec end
                    end
                end
                if #liveUnexploded > 0 then
                    EnqueueGuestRpc(pcRef, function(qpc)
                        pcall(function() qpc:ClientSC2Call(nil, FName("SC2_SetBoolVar"), { emCls }, {}) end)
                    end, myEpoch, 2, false)
                    DelayOnGameThread(350, function()
                        if State.levelEpoch ~= myEpoch or (not IsActorAlive(pcRef)) then return end
                        for _, rec in ipairs(liveUnexploded) do
                            local sc = rec.scale or 1.0
                            local yr = (tonumber(rec.yaw) or 0.0) * 0.017453292519943295
                            local xf = {
                                Rotation = { X = 0.0, Y = 0.0, Z = math.sin(yr * 0.5), W = math.cos(yr * 0.5) },
                                Translation = { X = rec.loc.X or 0, Y = rec.loc.Y or 0, Z = rec.loc.Z or 0 },
                                Scale3D = { X = sc, Y = sc, Z = sc },
                            }
                            EnqueueGuestRpc(pcRef, function(qpc)
                                pcall(function() qpc:ClientSC2Spawn(emCls, xf, FName(""), {}, {}) end)
                            end, myEpoch, 1, true)
                        end
                    end)
                end
            end
        end

        -- 2b) Existing Glass crystal decor (or capped 10/24 backfill if Host had 0 guests originally)
        local baseFieldR = ({ [0] = 1500.0, [1] = 2000.0, [2] = 2500.0, [3] = 3000.0 })[diff] or 2000.0
        local glassBackfillR = IsKindMapWide("glass") and MAP_WIDE_RADIUS or (baseFieldR * r)
        if #glassFields > 0 and Ctx.SafeIsValid(glassMesh1) then
            for _, fa in ipairs(glassFields) do
                if IsActorAlive(fa) then
                    local loc = GetActorLocSafe(fa)
                    if loc then
                        backfillGuestDecorForField("glass", fa, fa:GetAddress(), loc, glassBackfillR, glassMesh1, rubyMat, 8.4, 0.55, 10, 24)
                    end
                end
            end
            enqueueDecorActorsToGuest(State.glassCrystalMap, glassMesh1, rubyMat)
        end
    end)

    -- Single lightweight MPC + Glass collision confirm at 1600ms (beats guest Radius__UpdateFunc timeline without re-flooding decor!)
    if #glassFields > 0 or #mashFields > 0 then
        DelayOnGameThread(1600, function()
            if State.levelEpoch ~= myEpoch or (not IsActorAlive(pcRef)) then return end
            if #glassFields > 0 then enqueueMpcRadiiToGuest("glass") end
            if #mashFields > 0 then enqueueMpcRadiiToGuest("mashroom") end
        end)
    end

    if #syncedParts > 0 then
        LogAlwaysSafe("StageGimmick: Guest paced sync scheduled: %s", table.concat(syncedParts, ", "))
    end
    return #syncedParts > 0
end

-- Catches up initial party Guests once their LoadingGate opens (fixes missed stage-start Map-Wide / Expload / DarkSan gimmicks!)
function GuestSync.SyncReadyInitialGuests(gi, gs, myEpoch)
    if not Ctx.SafeIsValid(gi) or not Ctx.SafeIsValid(gs) then return end
    local sCfg = M.GetSettings()
    local curLvl = tonumber(gi.CurrentLevel) or 0
    local startFieldsReady = (State.mapWideStartEpoch == myEpoch) or ((os.clock() - (State.stageStartClock or 0)) >= 2.2)
    ForEachRemoteGuestPC(function(pc)
        local pcAddr = pc:GetAddress()
        -- 1) Always pre-warm cross-stage classes/MPCs/sounds as soon as Guest finishes loading!
        GuestSync.Prewarm(pc, gi, myEpoch)

        local gp = nil
        pcall(function() gp = pc:K2_GetPawn() end)
        if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
        if not IsActorAlive(gp) then return end

        -- 2) Level 4 enDarkSan==0 suppression for initial Guests when ready
        if curLvl == 7 and ClampInt(sCfg.enDarkSan, 0, 2, 1) == 0 and State.darkSanL4SuppressedPCs[pcAddr] ~= myEpoch then
            local l4 = State.darkSanL4Actor
            if not IsActorAlive(l4) then
                pcall(function() l4 = FindFirstOf("Level4_Reibyou_C") end)
                if IsActorAlive(l4) then
                    State.darkSanL4Actor = l4
                    State.darkSanL4Epoch = myEpoch
                end
            end
            if IsActorAlive(l4) then
                local gPs = nil
                pcall(function() gPs = pc.PlayerState end)
                DarkSan.SuppressLevel4Guest(pc, gPs, l4, myEpoch)
                State.darkSanL4SuppressedPCs[pcAddr] = myEpoch
            end
        end

        -- 3) Catch-up sync ALL active stage-start / early-Magatama gimmicks for initial party Guests!
        if startFieldsReady and State.guestInitialSynced[pcAddr] ~= myEpoch and State.lateJoinSynced[pcAddr] ~= myEpoch then
            State.guestInitialSynced[pcAddr] = myEpoch
            local didSync = M.SyncActiveGimmicksToLateJoiner(pc, gs, gi, false)
            if didSync then
                local pcRef = pc
                DelayOnGameThread(3200, function()
                    if State.levelEpoch == myEpoch and IsActorAlive(pcRef) then
                        M.SyncActiveGimmicksToLateJoiner(pcRef, Ctx.GetGameState(), Ctx.GetGameInstance(), true)
                    end
                end)
            end
        end
    end)
end

function M.OnLevelChange(gi, lvl, gm)
    CleanupAllSpawnedGimmicks(gi, Ctx and Ctx.GetGameState() or nil, "OnLevelChange")

    -- Returning to Base (2/3) or Title (0): always run a delayed MPC + stray decor sweep so Guests who finished streaming Base are 100% clean!
    if lvl == 0 or lvl == 2 or lvl == 3 then
        local baseEpoch = State.levelEpoch
        for _, dMs in ipairs({ 400, 1600 }) do
            DelayOnGameThread(dMs, function()
                if State.levelEpoch ~= baseEpoch then return end
                local gNow = Ctx and Ctx.GetGameInstance() or nil
                if Ctx.SafeIsValid(gNow) and Ctx.IsMultiplayer(gNow) and (not Ctx.IsRoomHost()) then return end
                local gsNow = Ctx and Ctx.GetGameState() or nil
                if Ctx.SafeIsValid(gsNow) then ZeroAllFieldMpcs(gsNow, -1, true) end
                SweepStrayReplicatedDecor()
            end)
        end
        return
    end

    -- Fix vanilla DLC 1-1 (Level 16) Higanbana view-angle frustum culling in ALL modes!
    if lvl == 16 then
        local vineEpoch = State.levelEpoch
        for _, dMs in ipairs({ 1500, 4500 }) do
            DelayOnGameThread(dMs, function()
                if State.levelEpoch ~= vineEpoch then return end
                for _, v in ipairs(CountLiveActors("BP_Higurashi_Vine_C")) do
                    FixVineActorBounds(v)
                end
            end)
        end
    end

    if Ctx and Ctx.SafeIsValid(gi) and M.CanRun(gi) then
        local myEpoch = State.levelEpoch
        DelayOnGameThread(1500, function()
            if State.levelEpoch ~= myEpoch then return end
            local g = Ctx.GetGameInstance()
            if M.CanRun(g) then
                ScanStagePlacedGimmicks(g)
                RefreshKnownEnemySnapshots()
            end
        end)
        DelayOnGameThread(4500, function()
            if State.levelEpoch ~= myEpoch then return end
            local g = Ctx.GetGameInstance()
            if M.CanRun(g) then
                ScanStagePlacedGimmicks(g)
                RefreshKnownEnemySnapshots()
            end
        end)
    end
end

function M.RegisterHooks()
    if not Ctx or not Ctx.RegisterHookOnce then return end

    -- Anti-deadlock hook wrapper: tracks State.hookDepth > 0 so LoadAsset() can NEVER execute inside any UE4SS hook!
    local function hookOnce(funcPath, cb)
        Ctx.RegisterHookOnce(funcPath, function(...)
            State.hookDepth = State.hookDepth + 1
            local ok, err = pcall(cb, ...)
            State.hookDepth = math.max(0, State.hookDepth - 1)
            if not ok then
                LogAlwaysSafe("StageGimmick WARN: hook %s error: %s", tostring(funcPath), tostring(err))
            end
        end)
    end

    -- 0. Capture exact picked-up BP_Magatama_C actor, world location & interacting PlayerState in Solo & Multiplayer
    local function captureMagLoc(selfP, arg1P, arg2P)
        local mag = nil
        pcall(function() mag = selfP:get() end)
        if Ctx.SafeIsValid(mag) then
            local loc = GetActorLocSafe(mag)
            if loc then
                State.lastMagLoc = loc
                State.lastMagActor = mag
                State.lastMagCapturedAt = os.clock()
            end
        end
        if arg2P ~= nil then
            local ps = nil
            pcall(function() ps = arg2P:get() end)
            if Ctx.SafeIsValid(ps) then
                State.lastMagTakerPS = ps
            end
        end
    end
    hookOnce("/Game/BluePrints/Interaction/BP_Magatama.BP_Magatama_C:Interact", captureMagLoc)
    hookOnce("/Game/BluePrints/Interaction/BP_Magatama.BP_Magatama_C:SC2_MagatamaTakenRun", captureMagLoc)
    -- Pre-cache RomanCristal meshes AFTER BP_Magatama ReceiveBeginPlay finishes (NEVER call LoadAsset inside ReceiveBeginPlay hook!)
    hookOnce("/Game/BluePrints/Interaction/BP_Magatama.BP_Magatama_C:ReceiveBeginPlay", function()
        if #State.crystalMeshes == 0 and (not State.crystalDeferPending) then
            State.crystalDeferPending = true
            local myEpoch = State.levelEpoch
            DelayOnGameThread(200, function()
                State.crystalDeferPending = false
                if State.levelEpoch == myEpoch and #State.crystalMeshes == 0 then
                    EnsureGlassCrystalMeshes()
                end
            end)
        end
    end)

    -- 1. Level 5 Mechanical Guardian Spawner (ON/OFF + exact 1..60 count & max cap!)
    hookOnce("/Game/BluePrints/Manager/BP_EnemyManager.BP_EnemyManager_C:SpawnLevel5Gardians",
        function(selfP, MagatamaLocationP, SpawnAmountP, SpawnAtPosP, SpawnByTrapP)
            if State.inHook then return end
            local gi = Ctx.GetGameInstance()
            if not M.CanRun(gi) then return end
            local s = M.GetSettings()
            local amt = 0
            pcall(function() amt = tonumber(SpawnAmountP:get()) or 0 end)
            if amt <= 0 then return end
            local spawnAtPos = false
            local spawnByTrap = false
            pcall(function() spawnAtPos = (SpawnAtPosP:get() == true) end)
            pcall(function() spawnByTrap = (SpawnByTrapP:get() == true) end)
            local em = nil
            pcall(function() em = selfP:get() end)
            local loc = nil
            pcall(function()
                local l = MagatamaLocationP:get()
                if l then loc = { X = tonumber(l.X) or 0, Y = tonumber(l.Y) or 0, Z = tonumber(l.Z) or 0 } end
            end)

            local knownSnap = {}
            for k, v in pairs(State.knownGardians) do knownSnap[k] = v end
            local existingCnt = 0
            for _ in pairs(knownSnap) do existingCnt = existingCnt + 1 end

            if tonumber(s.enGardian) == 0 then
                TrimNewActorsToLimit("BP_Enemy_Level5Gardian_C", knownSnap, 0)
                DelayOnGameThread(220, function()
                    TrimNewActorsToLimit("BP_Enemy_Level5Gardian_C", knownSnap, 0)
                    RefreshKnownEnemySnapshots()
                end)
                return
            end

            local desired = (s.gardianCount > 0) and s.gardianCount or amt
            local cap = (s.gardianMax > 0) and s.gardianMax or 999999
            local allowedNew = math.max(0, math.min(desired, cap - existingCnt))

            if allowedNew > amt and loc then
                local extra = allowedNew - amt
                local targetTotal = existingCnt + allowedNew
                State.inHook = true
                local okG, errG = pcall(function()
                    em:SpawnLevel5Gardians(loc, extra, spawnAtPos, spawnByTrap)
                end)
                State.inHook = false
                if not okG then
                    LogAlwaysSafe("StageGimmick WARN: SpawnLevel5Gardians extra failed: %s", tostring(errG))
                end
                if not spawnAtPos then
                    DelayOnGameThread(220, function()
                        if not Ctx.SafeIsValid(em) then return end
                        local nowLive = #CountLiveActors("BP_Enemy_Level5Gardian_C")
                        local deficit = math.min(targetTotal - nowLive, cap - nowLive)
                        if deficit > 0 then
                            State.inHook = true
                            pcall(function() em:SpawnLevel5Gardians(loc, deficit, true, false) end)
                            State.inHook = false
                        end
                        RefreshKnownEnemySnapshots()
                    end)
                end
                Ctx.Notify(T("[스테이지 기믹] 기계인형 출현 수 (%d -> %d마리)", amt, allowedNew), 0)
            elseif allowedNew < amt then
                TrimNewActorsToLimit("BP_Enemy_Level5Gardian_C", knownSnap, allowedNew)
                DelayOnGameThread(220, function()
                    TrimNewActorsToLimit("BP_Enemy_Level5Gardian_C", knownSnap, allowedNew)
                    RefreshKnownEnemySnapshots()
                end)
                Ctx.Notify(T("[스테이지 기믹] 기계인형 출현 수 (%d -> %d마리)", amt, allowedNew), 0)
            end
            DelayOnGameThread(320, RefreshKnownEnemySnapshots)
        end
    )

    -- 2. Level 3 Shadow Spawner (ON/OFF + exact 1..25 wave count override while keeping vanilla 8..15s cadence!)
    hookOnce("/Game/BluePrints/Manager/BP_EnemyManager.BP_EnemyManager_C:SpawnShadows",
        function(selfP, AmountP, SpawnMagStageP, Level3GimickP)
            if State.inHook then return end
            local gi = Ctx.GetGameInstance()
            if not M.CanRun(gi) then return end
            local isL3 = false
            pcall(function() isL3 = (Level3GimickP:get() == true) end)
            if not isL3 then return end
            local s = M.GetSettings()
            local amt = 0
            pcall(function() amt = tonumber(AmountP:get()) or 0 end)
            if amt <= 0 then return end
            local em = nil
            pcall(function() em = selfP:get() end)

            local knownSnap = {}
            for k, v in pairs(State.knownShadows) do knownSnap[k] = v end

            if tonumber(s.enShadow) == 0 then
                if Ctx.SafeIsValid(em) and em.DeactiveLevel3SpawnShadows then
                    pcall(function() em:DeactiveLevel3SpawnShadows() end)
                end
                DelayOnGameThread(50, function()
                    if Ctx.SafeIsValid(em) and em.DeactiveLevel3SpawnShadows then
                        pcall(function() em:DeactiveLevel3SpawnShadows() end)
                    end
                    TrimNewActorsToLimit("BP_Shadow_C", knownSnap, 0)
                end)
                DelayOnGameThread(280, function()
                    TrimNewActorsToLimit("BP_Shadow_C", knownSnap, 0)
                    RefreshKnownEnemySnapshots()
                end)
                return
            end

            local desired = (s.shadowCount > 0) and s.shadowCount or amt
            if desired ~= amt and Ctx.SafeIsValid(em) then
                local myEpoch = State.levelEpoch
                DelayOnGameThread(60, function()
                    if State.levelEpoch ~= myEpoch or not Ctx.SafeIsValid(em) then return end
                    pcall(function()
                        em.ShadowSpawnAmount = desired
                        if desired <= 1 and em.DeactiveLevel3SpawnShadows then
                            em:DeactiveLevel3SpawnShadows()
                        end
                    end)
                end)
                Ctx.Notify(T("[수국의 골목 기믹] 불결한 인간 파도 수량 (%d -> %d마리)", amt, desired), 0)
            end
            DelayOnGameThread(320, RefreshKnownEnemySnapshots)
        end
    )

    -- 3. Level 7 Glass Field & Level 8 Mushroom Area Range Scaling + Dedicated Host & Vanilla-Guest MPC Sync
    local function hookFieldClass(classPath, kind, expectedLvl)
        hookOnce(classPath .. ":Setup", function(selfP)
            local a = nil
            pcall(function() a = selfP:get() end)
            if IsActorAlive(a) then
                -- Record even vanilla-spawned Level 7/8 fields so CleanupAllSpawnedGimmicks ALWAYS despawns them on Guests!
                local loc = GetActorLocSafe(a)
                local cls = nil
                pcall(function() cls = a:GetClass() end)
                if loc then RecordFieldForCleanup(kind, cls, loc) end
                local gi = Ctx.GetGameInstance()
                if M.CanRun(gi) then
                    ApplyRangeOrOffToActor(a, kind, tonumber(gi.CurrentLevel) or expectedLvl)
                end
            end
        end)
        for _, fnName in ipairs({ "Radius__UpdateFunc", "Light__UpdateFunc" }) do
            hookOnce(classPath .. ":" .. fnName, function(selfP)
                local gi = Ctx.GetGameInstance()
                if not M.CanRun(gi) then return end
                local r = M.GetRangeScale()
                if (not IsKindMapWide(kind)) and math.abs(r - 1.0) <= 0.01 then return end
                local a = nil
                pcall(function() a = selfP:get() end)
                if Ctx.SafeIsValid(a) then
                    SyncFieldMpcAndLight(a, kind, r, false)
                end
            end)
        end
        for _, fnName in ipairs({ "Radius__FinishedFunc", "Light__FinishedFunc" }) do
            hookOnce(classPath .. ":" .. fnName, function(selfP)
                local gi = Ctx.GetGameInstance()
                if not M.CanRun(gi) then return end
                local r = M.GetRangeScale()
                local isWide = IsKindMapWide(kind)
                if (not isWide) and math.abs(r - 1.0) <= 0.01 then return end
                local a = nil
                pcall(function() a = selfP:get() end)
                if Ctx.SafeIsValid(a) then
                    if fnName == "Radius__FinishedFunc" then
                        local colScale = isWide and MAP_WIDE_SCALE or r
                        pcall(function()
                            if Ctx.SafeIsValid(a.SphereCollision) then
                                a.SphereCollision:SetRelativeScale3D({ X = colScale, Y = colScale, Z = colScale })
                                local curR = tonumber(a.SphereCollision:GetUnscaledSphereRadius()) or 1500.0
                                a.SphereCollision:SetSphereRadius(math.max(curR, 1500.0), true)
                            end
                            if a.UpdateOverlaps then a:UpdateOverlaps(true) end
                        end)
                    end
                    SyncFieldMpcAndLight(a, kind, r, true)
                end
            end)
        end
    end
    hookFieldClass("/Game/BluePrints/Interaction/BP_Level7_GlassFeald.BP_Level7_GlassFeald_C", "glass", 10)
    hookFieldClass("/Game/BluePrints/Interaction/BP_Level8_MashroomArea.BP_Level8_MashroomArea_C", "mashroom", 11)
    -- Clean up floor crystals & mushroom colonies whenever a field despawns (e.g. 6th field replaces 1st)
    hookOnce("/Game/BluePrints/Interaction/BP_Level7_GlassFeald.BP_Level7_GlassFeald_C:Despawn", function(selfP)
        local a = nil
        pcall(function() a = selfP:get() end)
        if Ctx.SafeIsValid(a) then
            local addr = a:GetAddress()
            if State.trackedZones and State.trackedZones.glass then State.trackedZones.glass[addr] = nil end
            DestroyGlassCrystalsForField(addr)
        end
    end)
    hookOnce("/Game/BluePrints/Interaction/BP_Level8_MashroomArea.BP_Level8_MashroomArea_C:Despawn", function(selfP)
        local a = nil
        pcall(function() a = selfP:get() end)
        if Ctx.SafeIsValid(a) then
            local addr = a:GetAddress()
            if State.trackedZones and State.trackedZones.mashroom then State.trackedZones.mashroom[addr] = nil end
            DestroyMashVisualsForField(addr)
        end
    end)

    -- 3b. Retry / Restart cleanup hooks (Shadow Corridor 2 retries in the same persistent UWorld!)
    -- NOTE: In Multiplayer, RestartGameFromDeath also fires when ONE player dies while teammates remain alive!
    -- Only clean up on RestartGameFromDeath if the stage actually wiped/reset (never kill active vines/fields mid-run!).
    hookOnce("/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:RestartGameFromDeath", function(selfP)
        local gs = nil
        pcall(function() gs = selfP:get() end)
        local myEpoch = State.levelEpoch
        DelayOnGameThread(180, function()
            if State.levelEpoch ~= myEpoch then return end
            local gi = Ctx.GetGameInstance()
            if not Ctx.SafeIsValid(gi) then return end
            local gsNow = Ctx.SafeIsValid(gs) and gs or Ctx.GetGameState()
            local shouldClean = false
            if Ctx.SafeIsValid(gsNow) then
                local mAmt = -1
                pcall(function() mAmt = tonumber(gsNow.MagatamaAmounts) or -1 end)
                if mAmt == 0 then shouldClean = true end
            end
            if not shouldClean then
                if not Ctx.IsMultiplayer(gi) then
                    local lp = GetLocalPawn(gi)
                    local life = 1
                    pcall(function()
                        if Ctx.SafeIsValid(lp) and Ctx.SafeIsValid(lp.PlayerState) then
                            life = tonumber(lp.PlayerState.Life) or 0
                        end
                    end)
                    if life <= 0 then shouldClean = true end
                else
                    local aliveSurvivors = 0
                    local pcs = FindAllOf("SC2PlayerController")
                    if type(pcs) == "table" then
                        for _, pc in ipairs(pcs) do
                            if Ctx.SafeIsValid(pc) then
                                local p = nil
                                pcall(function() p = pc:K2_GetPawn() end)
                                if not Ctx.SafeIsValid(p) then pcall(function() p = pc.Pawn end) end
                                if Ctx.SafeIsValid(p) then
                                    local fn = ""
                                    pcall(function() fn = p:GetFullName() end)
                                    if type(fn) == "string" and (not fn:find("Snail", 1, true)) then
                                        local ps = nil
                                        pcall(function() ps = pc.PlayerState end)
                                        local deadW = false
                                        local lf = 1
                                        pcall(function()
                                            if Ctx.SafeIsValid(ps) then
                                                deadW = (ps.IsDead_waitingRevive == true)
                                                lf = tonumber(ps.Life) or 0
                                            end
                                        end)
                                        if (not deadW) and lf > 0 then
                                            aliveSurvivors = aliveSurvivors + 1
                                        end
                                    end
                                end
                            end
                        end
                    end
                    if aliveSurvivors == 0 then shouldClean = true end
                end
            end
            if shouldClean then
                CleanupAllSpawnedGimmicks(gi, gsNow, "RestartGameFromDeath")
            end
        end)
    end)
    hookOnce("/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:StartLevel", function(selfP)
        local gs = nil
        pcall(function() gs = selfP:get() end)
        CleanupAllSpawnedGimmicks(Ctx.GetGameInstance(), gs, "StartLevel")
        State.stageStartClock = os.clock()
        State.stageStartedEpoch = State.levelEpoch
        local myEpoch = State.levelEpoch
        DelayOnGameThread(650, function()
            if State.levelEpoch == myEpoch then
                SpawnExploadMashroomsForStage(Ctx.GetGameInstance(), Ctx.GetGameState(), myEpoch, 0)
            end
        end)
        DelayOnGameThread(1050, function()
            if State.levelEpoch == myEpoch then
                SpawnMapWideStartFields(Ctx.GetGameInstance(), Ctx.GetGameState(), myEpoch, 0)
            end
        end)
    end)
    -- Snapshot exact area-to-area chokepoints BEFORE Set Staire Tiles AND BEFORE CleanupVals clears MapArearState!
    hookOnce("/Game/BluePrints/Manager/BP_MapGenerateManager.BP_MapGenerateManager_C:Set Staire Tiles / Around Tiles", function(selfP)
        local mgm = nil
        pcall(function() mgm = selfP:get() end)
        if Ctx.SafeIsValid(mgm) then
            local nCon, nT8, nSt, nAreas = CaptureAreaTransitionsFromMgm(mgm, true)
            if (nCon + nT8 + nSt) > 0 then
                LogAlwaysSafe("StageGimmick: Captured %d area chokepoints before SetStaire (areas=%d, mapCon=%d, tile8=%d, stair=%d)",
                    nCon + nT8 + nSt, nAreas, nCon, nT8, nSt)
            end
        end
    end)
    hookOnce("/Game/BluePrints/Manager/BP_MapGenerateManager.BP_MapGenerateManager_C:SetRefarenceVal", function(selfP)
        -- SetRefarenceVal fires once per map area (e.g. 25x on 5x5 maps); capture chokepoints ONCE per levelEpoch!
        if State.capturedTransitionsEpoch == State.levelEpoch and #State.capturedTransitions > 0 then
            return
        end
        local mgm = nil
        pcall(function() mgm = selfP:get() end)
        if Ctx.SafeIsValid(mgm) then
            local nCon, nT8, nSt, nAreas = CaptureAreaTransitionsFromMgm(mgm, true)
            if (nCon + nT8 + nSt) > 0 then
                LogAlwaysSafe("StageGimmick: Captured %d area chokepoints at SetRefarenceVal (areas=%d, mapCon=%d, tile8=%d, stair=%d)",
                    nCon + nT8 + nSt, nAreas, nCon, nT8, nSt)
            end
        end
    end)
    hookOnce("/Game/BluePrints/Manager/BP_MapGenerateManager.BP_MapGenerateManager_C:CleanupVals", function(selfP)
        local mgm = nil
        pcall(function() mgm = selfP:get() end)
        if Ctx.SafeIsValid(mgm) then
            -- Never wipe an already-populated SetRefarenceVal/SetStaire snapshot if CleanupVals sees areas==0!
            local nCon, nT8, nSt, nAreas = CaptureAreaTransitionsFromMgm(mgm, false)
            LogAlwaysSafe("StageGimmick: CleanupVals chokepoint snapshot (areas=%d, mapCon=%d, tile8=%d, stair=%d, totalCached=%d)",
                nAreas, nCon, nT8, nSt, #State.capturedTransitions)
        end
    end)
    -- Track native Host/Guest pumpkin explosions & guarantee exact vanilla 5-HP + EnumDamageType=6 (ClashDown knockback!) hit
    hookOnce("/Game/BluePrints/MapSpawnSet/Traps/BP_ExploadMashroom.BP_ExploadMashroom_C:Expload", function(selfP)
        local em = nil
        pcall(function() em = selfP:get() end)
        if not Ctx.SafeIsValid(em) then return end
        local addr = em:GetAddress()
        local already = State.exploadTriggered[addr]
        State.exploadTriggered[addr] = true
        State.exploadPodCache[addr] = nil

        local gi = Ctx.GetGameInstance()
        if not M.CanRun(gi) then return end
        local emLoc = GetActorLocSafe(em)
        if not emLoc then return end
        local dmgR = 250.0 * M.GetRangeScale()
        pcall(function()
            if Ctx.SafeIsValid(em.DamageAreaCollision) and em.DamageAreaCollision.GetScaledSphereRadius then
                local sr = tonumber(em.DamageAreaCollision:GetScaledSphereRadius()) or 0.0
                if sr > 80.0 then dmgR = sr end
            end
        end)
        local dmgR2 = dmgR * dmgR

        -- Pre-arm BOTH PlayerInDamageArea AND PlayerPawnRef right before BP_ExploadMashroom:Expload executes!
        -- (Without PlayerPawnRef, vanilla SC2_TraceReachesPlayer returns false and skips AddDamage(5.0, 6, ...)!)
        local lp = GetLocalPawn(gi)
        local lps = Ctx.SafeIsValid(lp) and lp.PlayerState or nil
        if not Ctx.SafeIsValid(lps) then
            for _, pc in ipairs(GetCachedPlayerControllers(2.5)) do
                if IsActorAlive(pc) then
                    local isLoc = false
                    pcall(function() isLoc = (pc:IsLocalController() == true) end)
                    if isLoc then
                        pcall(function() lps = pc.PlayerState end)
                        if not IsActorAlive(lp) then pcall(function() lp = pc:K2_GetPawn() end) end
                        break
                    end
                end
            end
        end
        local preHP, preLife = nil, nil
        if IsActorAlive(lp) and Ctx.SafeIsValid(lps) then
            pcall(function()
                preHP = tonumber(lps.Health)
                preLife = tonumber(lps.Life)
            end)
            local ploc = GetActorLocSafe(lp)
            if ploc and math.abs((ploc.Z or 0) - (emLoc.Z or 0)) <= 185.0 then
                local dx, dy = (ploc.X or 0) - (emLoc.X or 0), (ploc.Y or 0) - (emLoc.Y or 0)
                if (dx * dx + dy * dy) <= dmgR2 then
                    pcall(function()
                        em.PlayerInDamageArea = true
                        em.PlayerPawnRef = lp
                    end)
                end
            end
        end

        -- Snapshot remote Guests' Health/Life for Multiplayer fallback verification
        local guestSnaps = {}
        if Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
            for _, pc in ipairs(GetCachedPlayerControllers(2.5)) do
                if IsActorAlive(pc) then
                    local isLoc = false
                    pcall(function() isLoc = (pc:IsLocalController() == true) end)
                    if not isLoc then
                        local gp, gps = nil, nil
                        pcall(function() gp = pc:K2_GetPawn() end)
                        if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
                        pcall(function() gps = pc.PlayerState end)
                        if IsActorAlive(gp) and Ctx.SafeIsValid(gps) then
                            local gHP, gLife = nil, nil
                            pcall(function() gHP = tonumber(gps.Health); gLife = tonumber(gps.Life) end)
                            guestSnaps[#guestSnaps + 1] = { pc = pc, pawn = gp, ps = gps, preHP = gHP, preLife = gLife }
                        end
                    end
                end
            end
        end

        -- Verify right after explosion pops (+350ms if already popped, else +1250ms):
        -- if vanilla Expload dealt 0 damage while player remained inside dmgR, apply exact vanilla AddDamage(5.0, 6, ...)
        -- (5 HP + EnumDamageType::NewEnumerator6 = ClashDown knockback + CameraShake_Explode_Damage, ZERO double-damage!)
        if already == "dmgArmed" then return end
        State.exploadTriggered[addr] = "dmgArmed"
        local myEpoch = State.levelEpoch
        local locSnap = { X = emLoc.X or 0.0, Y = emLoc.Y or 0.0, Z = emLoc.Z or 0.0 }
        local emRef = em
        local dmgHandled = false

        local function verifyExploadDamage(forceAfterFuse)
            if dmgHandled or State.levelEpoch ~= myEpoch then return end
            local giNow = Ctx.GetGameInstance()
            if not M.CanRun(giNow) then return end
            if not forceAfterFuse then
                -- Only trigger early at +350ms if the pumpkin has ACTUALLY finished popping visually!
                local popped = (not IsActorAlive(emRef))
                if not popped then
                    pcall(function()
                        if not IsUObjectLive(emRef.TriggerCollision) then popped = true end
                        if (not popped) and Ctx.SafeIsValid(emRef.Mashroom_Expload) and emRef.Mashroom_Expload.IsVisible then
                            if emRef.Mashroom_Expload:IsVisible() == false then popped = true end
                        end
                    end)
                end
                if not popped then return end
            end
            dmgHandled = true

            -- Local Host / Solo damage check
            local lpNow = GetLocalPawn(giNow)
            local lpsNow = Ctx.SafeIsValid(lpNow) and lpNow.PlayerState or nil
            if not Ctx.SafeIsValid(lpsNow) then
                for _, pc in ipairs(GetCachedPlayerControllers(2.5)) do
                    if IsActorAlive(pc) then
                        local isLoc = false
                        pcall(function() isLoc = (pc:IsLocalController() == true) end)
                        if isLoc then
                            pcall(function() lpsNow = pc.PlayerState end)
                            if not IsActorAlive(lpNow) then pcall(function() lpNow = pc:K2_GetPawn() end) end
                            break
                        end
                    end
                end
            end
            if IsActorAlive(lpNow) and Ctx.SafeIsValid(lpsNow) and preHP ~= nil then
                local curHP, curLife, deadW, isSnail, hasFeather = preHP, preLife or 1, false, false, false
                pcall(function()
                    curHP = tonumber(lpsNow.Health) or preHP
                    curLife = tonumber(lpsNow.Life) or (preLife or 1)
                    deadW = (lpsNow.IsDead_waitingRevive == true)
                    hasFeather = (lpsNow.HasPassive_BlackFather == true)
                    local fn = lpNow:GetFullName()
                    isSnail = (type(fn) == "string" and fn:find("Snail", 1, true) ~= nil)
                end)
                local alreadyHurt = (curHP < preHP - 0.5) or (preLife ~= nil and curLife < preLife)
                local ploc = GetActorLocSafe(lpNow)
                local dZ = ploc and math.abs((ploc.Z or 0) - locSnap.Z) or 9999.0
                local d2 = ploc and (((ploc.X or 0) - locSnap.X) ^ 2 + ((ploc.Y or 0) - locSnap.Y) ^ 2) or 99999999.0
                local inRange = (dZ <= 185.0) and (d2 <= dmgR2)
                if (not alreadyHurt) and (not deadW) and (not isSnail) and inRange then
                    if hasFeather then
                        pcall(function() lpsNow:SubPassiveItemEndurance(20, 0.05) end)
                        LogAlwaysSafe("StageGimmick: ExploadMashroom blocked by BlackFeather (durability -0.05, HP=%.1f, dist=%.0f/%.0f)", curHP, math.sqrt(d2), dmgR)
                    else
                        local okD = pcall(function()
                            lpsNow:AddDamage(5.0, 6, false, locSnap, false, false, false, false)
                        end)
                        local afterHP = curHP
                        pcall(function() afterHP = tonumber(lpsNow.Health) or curHP end)
                        if (not okD) or (afterHP >= curHP - 0.01) then
                            pcall(function()
                                lpsNow:AddDamage(5.0, 6, false, locSnap, false, false, false, { false })
                            end)
                            pcall(function() afterHP = tonumber(lpsNow.Health) or afterHP end)
                        end
                        LogAlwaysSafe("StageGimmick: ExploadMashroom fallback dmg applied (5 dmg type=6, HP %.1f->%.1f, dist=%.0f/%.0f, ok=%s)",
                            curHP, afterHP, math.sqrt(d2), dmgR, tostring(okD))
                    end
                elseif inRange then
                    LogAlwaysSafe("StageGimmick: ExploadMashroom pop (vanillaHurt=%s, HP %.1f->%.1f, feather=%s, dist=%.0f/%.0f)",
                        tostring(alreadyHurt), preHP, curHP, tostring(hasFeather), math.sqrt(d2), dmgR)
                end
            end

            -- Remote Guests damage check (Host relays exact vanilla 5-HP + NewEnumerator6 ClashDown knockback ONLY if guest HP did not drop!)
            if #guestSnaps > 0 then
                local locStr = string.format("(X=%.1f,Y=%.1f,Z=%.1f)", locSnap.X, locSnap.Y, locSnap.Z)
                for _, gsRec in ipairs(guestSnaps) do
                    if IsActorAlive(gsRec.pc) and IsActorAlive(gsRec.pawn) and Ctx.SafeIsValid(gsRec.ps) and gsRec.preHP ~= nil then
                        local curHP, curLife, deadW, isSnail, hasFeather = gsRec.preHP, gsRec.preLife or 1, false, false, false
                        pcall(function()
                            curHP = tonumber(gsRec.ps.Health) or gsRec.preHP
                            curLife = tonumber(gsRec.ps.Life) or (gsRec.preLife or 1)
                            deadW = (gsRec.ps.IsDead_waitingRevive == true)
                            hasFeather = (gsRec.ps.HasPassive_BlackFather == true)
                            local fn = gsRec.pawn:GetFullName()
                            isSnail = (type(fn) == "string" and fn:find("Snail", 1, true) ~= nil)
                        end)
                        local alreadyHurt = (curHP < gsRec.preHP - 0.5) or (gsRec.preLife ~= nil and curLife < gsRec.preLife)
                        if (not alreadyHurt) and (not deadW) and (not isSnail) and (not hasFeather) then
                            local gloc = GetActorLocSafe(gsRec.pawn)
                            if gloc and math.abs((gloc.Z or 0) - locSnap.Z) <= 185.0 then
                                local dx, dy = (gloc.X or 0) - locSnap.X, (gloc.Y or 0) - locSnap.Y
                                if (dx * dx + dy * dy) <= dmgR2 then
                                    local psRef = gsRec.ps
                                    EnqueueGuestRpc(gsRec.pc, function(qpc)
                                        if Ctx.SafeIsValid(psRef) then
                                            pcall(function()
                                                qpc:ClientSC2Call(psRef, FName("AddDamage"), {}, {
                                                    "5.0", "NewEnumerator6", "false", locStr, "false", "false", "false"
                                                })
                                            end)
                                        end
                                    end, myEpoch, 1, false)
                                end
                            end
                        end
                    end
                end
            end
        end

        DelayOnGameThread(350, function() verifyExploadDamage(false) end)
        DelayOnGameThread(1250, function() verifyExploadDamage(true) end)
    end)
    hookOnce("/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:GoalLevel", function(selfP)
        local gs = nil
        pcall(function() gs = selfP:get() end)
        CleanupAllSpawnedGimmicks(Ctx.GetGameInstance(), gs or Ctx.GetGameState(), "GoalLevel")
    end)
    hookOnce("/Game/Resouce/GameInstance_ShadowCorridor2.GameInstance_ShadowCorridor2_C:LoadLevel_FromResultMenu", function(selfP)
        local gi = nil
        pcall(function() gi = selfP:get() end)
        CleanupAllSpawnedGimmicks(Ctx.SafeIsValid(gi) and gi or Ctx.GetGameInstance(), Ctx.GetGameState(), "LoadLevel_FromResultMenu")
    end)
    -- Override vanilla BTTask_SetPatrolPoint_GeneratedCorridor EnemyActor=NULL bug for Kuon & any enabled VineAI enemy category!
    hookOnce("/Game/BluePrints/Enemy/MainEnemy/Behavior/BTTask_SetPatrolPoint_GeneratedCorridor.BTTask_SetPatrolPoint_GeneratedCorridor_C:ReceiveExecuteAI",
        function(selfP, OwnerControllerP, ControlledPawnP)
            local gi = Ctx.GetGameInstance()
            if not M.CanRun(gi) then return end
            local pawn = nil
            pcall(function() pawn = ControlledPawnP:get() end)
            if not IsEnemyVineAiTarget(pawn) then return end
            local gs = Ctx.GetGameState()
            local vineOn = false
            pcall(function() vineOn = Ctx.SafeIsValid(gs) and (gs.Level_SC1_Vine == true) end)
            if not vineOn then return end
            local myEpoch = State.levelEpoch
            DelayOnGameThread(40, function()
                if State.levelEpoch == myEpoch then
                    DriveKuonDuringVineBloom(Ctx.GetGameInstance(), gs, true)
                end
            end)
        end
    )

    -- 3b. Track player hiding state (Host + remote Vanilla Guests) for Level 4 Darkness SAN exemption
    hookOnce("/Script/ShadowCorridor2.SC2HideBattleLibrary:SC2_HideSetOccupant", function(_, HidePointP, PlayerP, bInsideP)
        local hp, ps = nil, nil
        local inside = false
        pcall(function() hp = HidePointP:get() end)
        pcall(function() ps = PlayerP:get() end)
        pcall(function() inside = (bInsideP:get() == true) end)
        if Ctx.SafeIsValid(ps) then
            local addr = ps:GetAddress()
            if inside then
                State.darkSanHidingPs[addr] = GetActorLocSafe(hp) or true
            else
                State.darkSanHidingPs[addr] = nil
            end
        end
    end)

    -- 3c. Track remote Guest light toggles in real-time (SC2_SetPawnLights & SyncVar IsUsingLight/IsUsingSoulLight)
    --     so Level 4 Darkness SAN immediately stops the instant a Guest turns on their Lighter/HandLight/Candle/SoulLantern!
    hookOnce("/Script/ShadowCorridor2.SC2PlayerController:ServerSC2Call", DarkSan.HandleServerSC2Call)
    hookOnce("/Script/ShadowCorridor2.SC2PlayerController:ServerSC2Item", DarkSan.HandleServerSC2Item)

    -- 3d. Clear Weather ("맑은 하늘을 기원하다" BeClearWetherByCalta / StopRain) instant pause/resume for added Level 2 rain!
    local function onClearWeatherRpc(selfP)
        local myEp = State.levelEpoch
        DelayOnGameThread(60, function()
            if State.levelEpoch ~= myEp then return end
            local giNow = Ctx.GetGameInstance()
            if not M.CanRun(giNow) then return end
            local gsNow = Ctx.GetGameState()
            if not Ctx.SafeIsValid(gsNow) then return end
            local cwNow = ClearWeather.IsActive(gsNow)
            State.lastClearWeatherActive = cwNow
            ClearWeather.ApplyState(giNow, gsNow, cwNow, myEp)
        end)
    end
    hookOnce("/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:BeClearWetherByCalta", onClearWeatherRpc)
    hookOnce("/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:StopRain", onClearWeatherRpc)

    -- 4. Dynamic Actor BeginPlay/Setup hooks (Ghost, Bell, RainCurseArea, GardianPit, Vine)
    local dynamicHooks = {
        { "/Game/BluePrints/Enemy/Level4_Ghost/BP_Level4_Ghost.BP_Level4_Ghost_C:ReceiveBeginPlay",    "ghost" },
        { "/Game/BluePrints/School_MagatamaBell.School_MagatamaBell_C:ReceiveBeginPlay",               "bell" },
        { "/Game/BluePrints/MapSpawnSet/BP_RainCurseArea.BP_RainCurseArea_C:Setup",                    "rain" },
        { "/Game/BluePrints/MapSpawnSet/BP_Level5_GardianPit.BP_Level5_GardianPit_C:ReceiveBeginPlay", "pit" },
        { "/Game/BluePrints/MapSpawnSet/BP_Higurashi_Vine.BP_Higurashi_Vine_C:ReceiveBeginPlay",       "vine" },
    }
    for _, dh in ipairs(dynamicHooks) do
        local fpath, dkind = dh[1], dh[2]
        hookOnce(fpath, function(selfP)
            local a = nil
            pcall(function() a = selfP:get() end)
            if dkind == "vine" and Ctx.SafeIsValid(a) then
                -- Always fix DLC Higanbana view-angle frustum culling on native BP_Higurashi_Vine_C!
                FixVineActorBounds(a)
            end
            local gi = Ctx.GetGameInstance()
            if not M.CanRun(gi) then return end
            if Ctx.SafeIsValid(a) then
                if dkind == "rain" then
                    -- BP_RainCurseArea_C:Setup is a PRE-hook; defer 40ms so Setup(TileSize) finishes before we read/scale AreaCollision!
                    local aRef = a
                    local myEp = State.levelEpoch
                    DelayOnGameThread(40, function()
                        if State.levelEpoch ~= myEp or (not IsActorAlive(aRef)) then return end
                        local gi2 = Ctx.GetGameInstance()
                        if M.CanRun(gi2) then
                            ApplyRangeOrOffToActor(aRef, "rain", tonumber(gi2.CurrentLevel) or 0)
                        end
                    end)
                else
                    ApplyRangeOrOffToActor(a, dkind, tonumber(gi.CurrentLevel) or 0)
                end
            end
        end)
    end

    -- 5. DLC 1-1 Vine Start/Stop suppression when enVine == 0
    hookOnce("/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:Start/Stop_SC1Vine",
        function(selfP, StartStopP)
            if State.inHook then return end
            local gi = Ctx.GetGameInstance()
            if not M.CanRun(gi) then return end
            local starting = false
            pcall(function() starting = (StartStopP:get() == true) end)
            if not starting then
                if #State.vineHisms > 0 then DestroyAllVineHisms() end
                return
            end
            if starting and tonumber(M.GetSettings().enVine) == 0 then
                local gs = nil
                pcall(function() gs = selfP:get() end)
                if Ctx.SafeIsValid(gs) and gs["Start/Stop_SC1Vine"] then
                    State.inHook = true
                    pcall(function() gs["Start/Stop_SC1Vine"](gs, false) end)
                    State.inHook = false
                    BroadcastGameStateCall(gs, "Start/Stop_SC1Vine", {}, { "false" })
                end
            end
        end
    )

    -- 6. Magatama Pickup Trigger Engine (Solo + Multiplayer Host, works on ALL stages & ALL difficulties!)
    hookOnce("/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:AddMagatama",
        function(selfP, ResetP, DebugGetAllP)
            if State.inHook then return end
            local isReset = false
            pcall(function() isReset = (ResetP:get() == true) end)
            if isReset then
                local gsR = nil
                pcall(function() gsR = selfP:get() end)
                CleanupAllSpawnedGimmicks(Ctx.GetGameInstance(), gsR, "AddMagatamaReset")
                return
            end
            local gi = Ctx.GetGameInstance()
            if not M.CanRun(gi) then return end

            local gs = nil
            pcall(function() gs = selfP:get() end)
            if not Ctx.SafeIsValid(gs) then gs = Ctx.GetGameState() end
            if not Ctx.SafeIsValid(gs) then return end

            local magAmount = 0
            pcall(function() magAmount = tonumber(gs.MagatamaAmounts) or 0 end)
            -- Guard: never trigger overflow gimmicks above actual stage Magatama cap (respects Custom 1..25 Magatamas!)
            local curGm = tonumber(gi.CurrentGameMode) or 0
            if curGm ~= 1 then
                local diff = 1
                pcall(function() diff = tonumber(gi.CurrentDificulty) or 1 end)
                local maxReq = (diff == 0) and 3 or 5
                local spawnedCap = 0
                pcall(function()
                    local mgm = gs.MapGenerateManagerRef
                    if not Ctx.SafeIsValid(mgm) then mgm = FindFirstOf("BP_MapGenerateManager_C") end
                    if Ctx.SafeIsValid(mgm) then
                        spawnedCap = tonumber(mgm.SpawnedMagatamaAmount) or 0
                    end
                end)
                if curGm == Ctx.GAMEMODE_CUSTOM then
                    maxReq = math.max(maxReq, spawnedCap > 0 and spawnedCap or 25)
                elseif spawnedCap > maxReq then
                    maxReq = spawnedCap
                end
                if magAmount > maxReq then return end
            end
            local now = os.clock()
            -- Deduplicate only identical MagatamaAmounts within 0.35s (never drops rapid co-op pickups!)
            if magAmount == State.lastTriggeredMagCount and (now - State.lastMagTriggerAt) < 0.35 then
                return
            end
            State.lastTriggeredMagCount = magAmount
            State.lastMagTriggerAt = now

            -- Capture taker pawn (Host OR Guest!) before BP_Magatama finishes
            local takerPS = nil
            pcall(function() takerPS = gs.SC2_LastMagatamaTaker end)
            local takerPawn = ResolvePawnFromPlayerState(takerPS)

            -- Snapshot counts BEFORE BP_Magatama runs its own synchronous native gimmick sequence
            local preCounts = {
                glass = #CountLiveActors("BP_Level7_GlassFeald_C"),
                mash  = #CountLiveActors("BP_Level8_MashroomArea_C"),
                bell  = #CountLiveActors("School_MagatamaBell_C"),
            }
            local myEpoch = State.levelEpoch

            -- Execute 120ms later on GameThread so BP_Magatama finishes native spawns & exact location capture first!
            DelayOnGameThread(120, function()
                local curAmt = magAmount
                pcall(function() if Ctx.SafeIsValid(gs) then curAmt = tonumber(gs.MagatamaAmounts) or magAmount end end)
                if curAmt < magAmount then return end -- skip if duplicate late-join pickup was reverted
                local gNow = Ctx.GetGameInstance()
                TriggerMagatamaGimmicks(gNow, gs, magAmount, takerPawn, preCounts, myEpoch)
            end)
        end
    )
end

-- =============================================================================
-- 8. Stage Gimmick Editor UI (Custom Game Tab 8 + Normal LevelSelect Tab!)
-- =============================================================================
local function BuildGimmickTabContent(outer, cp, refs, H, isNormalTab)
    refs.isNormalTab = (isNormalTab == true)
    refs.stageGimmickCanvas = cp
    refs.stageGimmickControls = {}
    refs.sgToggleDials = {}
    refs.sgVineAiDials = {}

    local sbName = isNormalTab and "ScrollBox_NormalGimmickControls" or "ScrollBox_StageGimmickControls"
    local vbName = isNormalTab and "VerticalBox_NormalGimmick" or "VerticalBox_StageGimmick"
    local sb = H.ConstructUMG("/Script/UMG.ScrollBox", outer, sbName)
    local vb = H.ConstructUMG("/Script/UMG.VerticalBox", outer, vbName)
    if Ctx.SafeIsValid(vb) then
        if Ctx.SafeIsValid(sb) then
            sb:AddChild(vb)
            H.addCanvasChildTo(cp, sb, -760.0, -355.0, 745.0, 745.0)
            refs.scrollStageGimmickControls = sb
        else
            H.addCanvasChildTo(cp, vb, -760.0, -355.0, 745.0, 745.0)
        end

        if not isNormalTab then
            refs.dialSgStage = H.addDialTo(vb, refs.stageGimmickControls, "sgStage", T("현재 스테이지 (기본설정 연동)"), 6, 0, 0, 0.0)
        else
            refs.dialSgNormalEnable   = H.addDialTo(vb, refs.stageGimmickControls, "sgNormalEnable",   T("일반 스테이지 기믹 적용"), 0, 0, 1, 0.0)
            refs.dialSgMarathonEnable = H.addDialTo(vb, refs.stageGimmickControls, "sgMarathonEnable", T("바닐라 마라톤 기믹 적용"), 0, 0, 2, 3.0)
        end

        -- 10 individual stage gimmick switches (0=OFF, 1=기본, 2=추가)
        for i, def in ipairs(GIMMICK_DEFS) do
            local pad = (i == 1) and 8.0 or 3.0
            local d = H.addDialTo(vb, refs.stageGimmickControls, def.dialKey, T(def.label), 0, 0, def.maxVal, pad)
            refs.sgToggleDials[def.dialKey] = d
        end

        -- Custom fog gimmicks (0=OFF, 1=곡옥 지대, 2=곡옥 맵 전역, 3=시작부터 맵 전역)
        refs.dialSgCustomFog = H.addDialTo(vb, refs.stageGimmickControls, "sgCustomFog", T("자작 기믹: 일반 안개"),   0, 0, 3, 8.0)
        refs.dialSgShinsiFog = H.addDialTo(vb, refs.stageGimmickControls, "sgShinsiFog", T("자작 기믹: 신자의 안개"), 0, 0, 3, 3.0)

        -- Range scale, Map-Wide (5 zone gimmicks), & count tuning dials
        refs.dialSgRangeScale       = H.addDialTo(vb, refs.stageGimmickControls, "sgRangeScale",       T("기믹 범위 배율 (전체 적용)"),        0, 0, 11, 8.0)
        refs.dialSgGlobalBell       = H.addDialTo(vb, refs.stageGimmickControls, "sgGlobalBell",       T("1장 학사 맵 전역 (종소리)"),         0, 0, 1,  4.0)
        refs.dialSgGlobalGhost      = H.addDialTo(vb, refs.stageGimmickControls, "sgGlobalGhost",      T("4장 영혼 맵 전역 (유령 비명)"),      0, 0, 1,  3.0)
        refs.dialSgGlobalGlass      = H.addDialTo(vb, refs.stageGimmickControls, "sgGlobalGlass",      T("7장 유리 맵 전역 (유리 지대)"),      0, 0, 2,  3.0)
        refs.dialSgGlobalMashroom   = H.addDialTo(vb, refs.stageGimmickControls, "sgGlobalMashroom",   T("8장 숲 맵 전역 (포자 버섯)"),        0, 0, 2,  3.0)
        refs.dialSgGlobalVine       = H.addDialTo(vb, refs.stageGimmickControls, "sgGlobalVine",       T("DLC 피안화 맵 전역 (상시 발동)"),    0, 0, 1,  3.0)
        refs.dialSgGardianCnt       = H.addDialTo(vb, refs.stageGimmickControls, "sgGardianCnt",       T("기계인형 출현 수 (1회당)"),          0, 0, 60, 8.0)
        refs.dialSgGardianMax       = H.addDialTo(vb, refs.stageGimmickControls, "sgGardianMax",       T("기계인형 최대 유지 상한"),           0, 0, 60, 4.0)
        refs.dialSgShadowCnt        = H.addDialTo(vb, refs.stageGimmickControls, "sgShadowCnt",        T("그림자 출현 수 (1파도당)"),          0, 0, 25, 4.0)
        refs.dialSgFieldCnt         = H.addDialTo(vb, refs.stageGimmickControls, "sgFieldCnt",         T("지대형 동시 생성 (유리·버섯·유령)"), 0, 1, 3,  4.0)
        refs.dialSgExploadMashCnt   = H.addDialTo(vb, refs.stageGimmickControls, "sgExploadMashCnt",   T("폭발 버섯(호박) 배치 수"),           0, 0, 60, 4.0)

        -- Per-category Eternal Prowler (Kuon) AI overrides during Higanbana bloom (11 categories)
        for i, vdef in ipairs(VINE_AI_DEFS) do
            local pad = (i == 1) and 10.0 or 3.0
            local vd = H.addDialTo(vb, refs.stageGimmickControls, vdef.dialKey, T(vdef.label), 0, 0, 1, pad)
            refs.sgVineAiDials[vdef.dialKey] = vd
        end
        refs.btnSgVineAiToggleAll = H.addBtnTo(vb, refs.stageGimmickControls, "sgVineAiToggleAll", T("피안화 영원AI: 전체 개체 ON / 기본(쿠온만)"), 6.0)

        -- Quick action buttons
        refs.btnSgAllAdd     = H.addBtnTo(vb, refs.stageGimmickControls, "sgAllAdd",     T("곡옥 기믹 전체 추가 (모든 스테이지 발동)"), 10.0)
        refs.btnSgAllDefault = H.addBtnTo(vb, refs.stageGimmickControls, "sgAllDefault", T("모든 기믹 기본 설정 (해당 스테이지만)"),    4.0)
        refs.btnSgAllOff     = H.addBtnTo(vb, refs.stageGimmickControls, "sgAllOff",     T("모든 스테이지 기믹 끄기 (전체 OFF)"),       4.0)
        refs.btnSgReset      = H.addBtnTo(vb, refs.stageGimmickControls, "sgReset",      T("스테이지 기믹 전체 초기화"),                4.0)
    end

    H.makePanelBack(cp, isNormalTab and "Image_NormalGimmickBack" or "Image_StageGimmickBack")
    local hdrKey = isNormalTab
        and "일반 스테이지 기믹 (OFF · 기본 · 곡옥 추가 · 범위)"
        or  "커스텀 스테이지 기믹 (OFF · 기본 · 곡옥 추가 · 범위)"
    refs.sgHeaderText = H.makeText(isNormalTab and "TextBlock_NormalGimmick_Header" or "TextBlock_StageGimmick_Header", T(hdrKey), 21.0)
    if Ctx.SafeIsValid(refs.sgHeaderText) then
        H.addCanvasChildTo(cp, refs.sgHeaderText, 50.0, -328.0, 720.0, 44.0)
    end
    refs.sgSummaryText = H.makeText(isNormalTab and "TextBlock_NormalGimmick_Summary" or "TextBlock_StageGimmick_Summary", "", 16.0)
    if Ctx.SafeIsValid(refs.sgSummaryText) then
        H.addCanvasChildTo(cp, refs.sgSummaryText, 50.0, -274.0, 720.0, 175.0)
    end
    local sbInfo = H.ConstructUMG("/Script/UMG.ScrollBox", outer, isNormalTab and "ScrollBox_NormalGimmickInfo" or "ScrollBox_StageGimmickInfo")
    refs.sgDetailText = H.makeText(isNormalTab and "TextBlock_NormalGimmick_Detail" or "TextBlock_StageGimmick_Detail", "", 16.0)
    if Ctx.SafeIsValid(sbInfo) and Ctx.SafeIsValid(refs.sgDetailText) then
        sbInfo:AddChild(refs.sgDetailText)
        H.addCanvasChildTo(cp, sbInfo, 50.0, -86.0, 720.0, 460.0)
        refs.scrollStageGimmickInfo = sbInfo
    end
    return true
end

function M.BuildCustomTabWidgets(wcg, outer, sw, refs, H)
    local cp = H.ConstructUMG("/Script/UMG.CanvasPanel", outer, "CanvasPanel_StageGimmick")
    if not Ctx.SafeIsValid(cp) then return false end
    pcall(function() cp:SetVisibility(4) end) -- SelfHitTestInvisible
    sw:AddChild(cp)
    return BuildGimmickTabContent(outer, cp, refs, H, false)
end

function M.BuildNormalTabWidgets(wls, outer, sw, refs, H)
    local cp = H.ConstructUMG("/Script/UMG.CanvasPanel", outer, "CanvasPanel_NormalStageGimmick")
    if not Ctx.SafeIsValid(cp) then return false end
    pcall(function() cp:SetVisibility(4) end) -- SelfHitTestInvisible
    sw:AddChild(cp)
    return BuildGimmickTabContent(outer, cp, refs, H, true)
end

function M.SetupTabDials(refs, setupDial, setupBtn, selLvl)
    local s = M.GetSettings(refs)
    local normalEn = (Ctx and Ctx.Config and tonumber(Ctx.Config.normalStageGimmickEnabled) == 1) and 1 or 0
    local marEn = ClampInt(Ctx and Ctx.Config and Ctx.Config.marathonStageGimmickEnabled, 0, 2, 0)
    if Ctx.SafeIsValid(refs.dialSgStage) then
        setupDial(refs.dialSgStage, 0, selLvl or 4, T("현재 스테이지 (기본설정 연동)"))
    end
    if Ctx.SafeIsValid(refs.dialSgNormalEnable) then
        setupDial(refs.dialSgNormalEnable, normalEn, 4, T("일반 스테이지 기믹 적용"))
    end
    if Ctx.SafeIsValid(refs.dialSgMarathonEnable) then
        setupDial(refs.dialSgMarathonEnable, marEn, 4, T("바닐라 마라톤 기믹 적용"))
    end
    if refs.sgToggleDials then
        for _, def in ipairs(GIMMICK_DEFS) do
            setupDial(refs.sgToggleDials[def.dialKey], ClampInt(s[def.key], 0, def.maxVal, 1), 4, T(def.label))
        end
    end
    setupDial(refs.dialSgCustomFog,      ClampInt(s.enCustomFog, 0, 3, 0), 4, T("자작 기믹: 일반 안개"))
    setupDial(refs.dialSgShinsiFog,      ClampInt(s.enShinsiFog, 0, 3, 0), 4, T("자작 기믹: 신자의 안개"))
    setupDial(refs.dialSgRangeScale,     s.rangeScaleIdx,    4, T("기믹 범위 배율 (전체 적용)"))
    setupDial(refs.dialSgGlobalBell,     s.globalBell,       4, T("1장 학사 맵 전역 (종소리)"))
    setupDial(refs.dialSgGlobalGhost,    s.globalGhost,      4, T("4장 영혼 맵 전역 (유령 비명)"))
    setupDial(refs.dialSgGlobalGlass,    s.globalGlass,      4, T("7장 유리 맵 전역 (유리 지대)"))
    setupDial(refs.dialSgGlobalMashroom, s.globalMashroom,   4, T("8장 숲 맵 전역 (포자 버섯)"))
    setupDial(refs.dialSgGlobalVine,     s.globalVine,       4, T("DLC 피안화 맵 전역 (상시 발동)"))
    setupDial(refs.dialSgGardianCnt,     s.gardianCount,     4, T("기계인형 출현 수 (1회당)"))
    setupDial(refs.dialSgGardianMax,     s.gardianMax,       4, T("기계인형 최대 유지 상한"))
    setupDial(refs.dialSgShadowCnt,      s.shadowCount,      4, T("그림자 출현 수 (1파도당)"))
    setupDial(refs.dialSgFieldCnt,       s.fieldSpawnCount,  4, T("지대형 동시 생성 (유리·버섯·유령)"))
    setupDial(refs.dialSgExploadMashCnt, s.exploadMashCount, 4, T("폭발 버섯(호박) 배치 수"))
    if refs.sgVineAiDials then
        for _, vdef in ipairs(VINE_AI_DEFS) do
            setupDial(refs.sgVineAiDials[vdef.dialKey], ClampInt(s[vdef.key], 0, 1, vdef.default), 4, T(vdef.label))
        end
    end
    setupBtn(refs.btnSgVineAiToggleAll)
    setupBtn(refs.btnSgAllAdd)
    setupBtn(refs.btnSgAllDefault)
    setupBtn(refs.btnSgAllOff)
    setupBtn(refs.btnSgReset)
end

function M.RefreshTabLabels(refs, SetWidgetText)
    if not refs then return end
    local function setDialTitle(d, key)
        if Ctx.SafeIsValid(d) then
            local lbl = T(key)
            pcall(function() d.Text = FText(lbl) end)
            if Ctx.SafeIsValid(d.TextBlock_Title) then SetWidgetText(d.TextBlock_Title, lbl) end
        end
    end
    local function setBtnLabel(b, key)
        if Ctx.SafeIsValid(b) then
            pcall(function() b.Text = FText(T(key)); b:ResetText() end)
        end
    end
    setDialTitle(refs.dialSgStage,          "현재 스테이지 (기본설정 연동)")
    setDialTitle(refs.dialSgNormalEnable,   "일반 스테이지 기믹 적용")
    setDialTitle(refs.dialSgMarathonEnable, "바닐라 마라톤 기믹 적용")
    if refs.sgToggleDials then
        for _, def in ipairs(GIMMICK_DEFS) do
            setDialTitle(refs.sgToggleDials[def.dialKey], def.label)
        end
    end
    setDialTitle(refs.dialSgCustomFog,      "자작 기믹: 일반 안개")
    setDialTitle(refs.dialSgShinsiFog,      "자작 기믹: 신자의 안개")
    setDialTitle(refs.dialSgRangeScale,     "기믹 범위 배율 (전체 적용)")
    setDialTitle(refs.dialSgGlobalBell,     "1장 학사 맵 전역 (종소리)")
    setDialTitle(refs.dialSgGlobalGhost,    "4장 영혼 맵 전역 (유령 비명)")
    setDialTitle(refs.dialSgGlobalGlass,    "7장 유리 맵 전역 (유리 지대)")
    setDialTitle(refs.dialSgGlobalMashroom, "8장 숲 맵 전역 (포자 버섯)")
    setDialTitle(refs.dialSgGlobalVine,     "DLC 피안화 맵 전역 (상시 발동)")
    setDialTitle(refs.dialSgGardianCnt,     "기계인형 출현 수 (1회당)")
    setDialTitle(refs.dialSgGardianMax,     "기계인형 최대 유지 상한")
    setDialTitle(refs.dialSgShadowCnt,      "그림자 출현 수 (1파도당)")
    setDialTitle(refs.dialSgFieldCnt,       "지대형 동시 생성 (유리·버섯·유령)")
    setDialTitle(refs.dialSgExploadMashCnt, "폭발 버섯(호박) 배치 수")
    if refs.sgVineAiDials then
        for _, vdef in ipairs(VINE_AI_DEFS) do
            setDialTitle(refs.sgVineAiDials[vdef.dialKey], vdef.label)
        end
    end
    setBtnLabel(refs.btnSgVineAiToggleAll, "피안화 영원AI: 전체 개체 ON / 기본(쿠온만)")
    setBtnLabel(refs.btnSgAllAdd,     "곡옥 기믹 전체 추가 (모든 스테이지 발동)")
    setBtnLabel(refs.btnSgAllDefault, "모든 기믹 기본 설정 (해당 스테이지만)")
    setBtnLabel(refs.btnSgAllOff,     "모든 스테이지 기믹 끄기 (전체 OFF)")
    setBtnLabel(refs.btnSgReset,      "스테이지 기믹 전체 초기화")
    if Ctx.SafeIsValid(refs.sgHeaderText) then
        local hdrKey = refs.isNormalTab
            and "일반 스테이지 기믹 (OFF · 기본 · 곡옥 추가 · 범위)"
            or  "커스텀 스테이지 기믹 (OFF · 기본 · 곡옥 추가 · 범위)"
        SetWidgetText(refs.sgHeaderText, T(hdrKey))
    end
end

function M.FormatDialLabel(key, val)
    if key == "sgNormalEnable" then
        return (val == 1) and T("ON (일반 스테이지 적용)") or T("OFF (바닐라 원본 유지)")
    elseif key == "sgMarathonEnable" then
        if val == 1 then return T("ON (일반 기믹 설정 적용)")
        elseif val == 2 then return T("ON (커스텀 기믹 설정 적용)")
        else return T("OFF (바닐라 원본 유지)") end
    end
    local def = DIALKEY_TO_DEF[key]
    if def then
        if val == 0 then
            return T("OFF (끄기)")
        elseif val == 2 and def.maxVal >= 2 then
            if key == "sgShadow" then
                return T("추가 (전 스테이지 시간 주기)")
            elseif key == "sgDarkSan" then
                return T("추가 (전 스테이지 소등 시)")
            elseif key == "sgExploadMash" then
                return T("추가 (전 스테이지 구역 배치)")
            end
            return T("추가 (매 곡옥 발동)")
        else
            return T("기본 (해당 스테이지만)")
        end
    elseif key == "sgCustomFog" or key == "sgShinsiFog" then
        if val == 1 then return T("곡옥 지대 (지역 안개)")
        elseif val == 2 then return T("곡옥 발동 (맵 전역)")
        elseif val == 3 then return T("시작부터 맵 전역 (상시)")
        else return T("OFF (끄기)") end
    elseif key == "sgRangeScale" then
        return M.GetRangeScaleLabel(val)
    elseif key == "sgGlobalBell" or key == "sgGlobalGhost" then
        return (val >= 1) and T("ON (발동 시 맵 전역)") or T("OFF (범위 배율)")
    elseif key == "sgGlobalGlass" or key == "sgGlobalMashroom" then
        if val == 2 then return T("시작부터 맵 전역 (상시)")
        elseif val == 1 then return T("발동 시 맵 전역")
        else return T("OFF (범위 배율)") end
    elseif key == "sgGlobalVine" then
        return (val >= 1) and T("시작부터 맵 전역 (상시)") or T("OFF (곡옥 발동 시)")
    elseif key == "sgGardianCnt" then
        return (val <= 0) and T("기본 (원본 수량)") or T("%d 마리", val)
    elseif key == "sgGardianMax" then
        return (val <= 0) and T("무제한 (상한 없음)") or T("최대 %d 마리", val)
    elseif key == "sgShadowCnt" then
        return (val <= 0) and T("기본 (일반10 / 최종25)") or T("%d 마리", val)
    elseif key == "sgFieldCnt" then
        return (val <= 1) and T("1 개 (기본)") or T("%d 개 동시 생성", val)
    elseif key == "sgExploadMashCnt" then
        return (val <= 0) and T("기본 (모든 구역 경계)") or T("%d 개", val)
    elseif VINE_AI_BY_DIALKEY[key] then
        return (val >= 1) and T("ON (영원의 배회자 AI 적용)") or T("OFF (원본 AI 유지)")
    end
    return nil
end

function M.HandleDialChange(key, dialObj, val, refs)
    local isNormal = (refs and refs.isNormalTab == true)
    local s = M.GetSettings(isNormal)
    if key == "sgStage" then
        if refs and Ctx.SafeIsValid(refs.wcg) then
            pcall(function()
                local lv = tonumber(dialObj.LevelVal) or 4
                if Ctx.SafeIsValid(refs.wcg.UMG_ButtonDaialBase_Stage) then
                    refs.wcg.UMG_ButtonDaialBase_Stage.LevelVal = lv
                    refs.wcg.UMG_ButtonDaialBase_Stage:RefleshDaialText()
                end
            end)
        end
        return true, false
    elseif key == "sgNormalEnable" then
        if Ctx and Ctx.Config then
            Ctx.Config.normalStageGimmickEnabled = (ClampInt(val, 0, 1, 0) == 1) and 1 or 0
            Ctx.Notify(T("일반 스테이지 기믹 적용: %s",
                (Ctx.Config.normalStageGimmickEnabled == 1) and T("ON (일반 스테이지 적용)") or T("OFF (바닐라 원본 유지)")), 0)
        end
        return true, true
    elseif key == "sgMarathonEnable" then
        if Ctx and Ctx.Config then
            local mv = ClampInt(val, 0, 2, 0)
            Ctx.Config.marathonStageGimmickEnabled = mv
            Ctx.Notify(T("바닐라 마라톤 기믹 적용: %s", M.FormatDialLabel("sgMarathonEnable", mv)), 0)
        end
        return true, true
    end
    local handled = false
    local def = DIALKEY_TO_DEF[key]
    if def then
        s[def.key] = ClampInt(val, 0, def.maxVal, 1)
        handled = true
    elseif key == "sgCustomFog" then
        s.enCustomFog = ClampInt(val, 0, 3, 0)
        handled = true
    elseif key == "sgShinsiFog" then
        s.enShinsiFog = ClampInt(val, 0, 3, 0)
        handled = true
    elseif key == "sgRangeScale" then
        s.rangeScaleIdx = ClampInt(val, 0, 11, 3)
        handled = true
    elseif key == "sgGlobalBell" then
        s.globalBell = ClampInt(val, 0, 1, 0)
        handled = true
    elseif key == "sgGlobalGhost" then
        s.globalGhost = ClampInt(val, 0, 1, 0)
        handled = true
    elseif key == "sgGlobalGlass" then
        s.globalGlass = ClampInt(val, 0, 2, 0)
        handled = true
    elseif key == "sgGlobalMashroom" then
        s.globalMashroom = ClampInt(val, 0, 2, 0)
        handled = true
    elseif key == "sgGlobalVine" then
        s.globalVine = ClampInt(val, 0, 1, 0)
        handled = true
    elseif key == "sgGardianCnt" then
        s.gardianCount = ClampInt(val, 0, 60, 0)
        handled = true
    elseif key == "sgGardianMax" then
        s.gardianMax = ClampInt(val, 0, 60, 0)
        handled = true
    elseif key == "sgShadowCnt" then
        s.shadowCount = ClampInt(val, 0, 25, 0)
        handled = true
    elseif key == "sgFieldCnt" then
        s.fieldSpawnCount = ClampInt(val, 1, 3, 1)
        handled = true
    elseif key == "sgExploadMashCnt" then
        s.exploadMashCount = ClampInt(val, 0, 60, 0)
        handled = true
    elseif VINE_AI_BY_DIALKEY[key] then
        local vdef = VINE_AI_BY_DIALKEY[key]
        s[vdef.key] = ClampInt(val, 0, 1, vdef.default)
        State.kuonCache.at = 0
        State.kuonDiagLogged = false
        handled = true
    end
    if handled then
        -- Auto-enable Normal Stage Gimmicks when user edits any gimmick dial on Normal tab (only if Marathon toggle is also OFF!)
        if isNormal and Ctx and Ctx.Config
            and tonumber(Ctx.Config.normalStageGimmickEnabled) ~= 1
            and (tonumber(Ctx.Config.marathonStageGimmickEnabled) or 0) == 0
            and M.IsModified(true) then
            Ctx.Config.normalStageGimmickEnabled = 1
        end
        return true, true
    end
    return false, false
end

local function SyncAllTab8Dials(refs, s)
    if not refs then return end
    local function sync(d, v)
        if Ctx.SafeIsValid(d) then d.IntVal = v end
    end
    if Ctx.SafeIsValid(refs.dialSgNormalEnable) then
        local normalEn = (Ctx and Ctx.Config and tonumber(Ctx.Config.normalStageGimmickEnabled) == 1) and 1 or 0
        sync(refs.dialSgNormalEnable, normalEn)
    end
    if Ctx.SafeIsValid(refs.dialSgMarathonEnable) then
        local marEn = ClampInt(Ctx and Ctx.Config and Ctx.Config.marathonStageGimmickEnabled, 0, 2, 0)
        sync(refs.dialSgMarathonEnable, marEn)
    end
    if refs.sgToggleDials then
        for _, def in ipairs(GIMMICK_DEFS) do
            sync(refs.sgToggleDials[def.dialKey], ClampInt(s[def.key], 0, def.maxVal, 1))
        end
    end
    sync(refs.dialSgCustomFog,      ClampInt(s.enCustomFog, 0, 3, 0))
    sync(refs.dialSgShinsiFog,      ClampInt(s.enShinsiFog, 0, 3, 0))
    sync(refs.dialSgRangeScale,     s.rangeScaleIdx)
    sync(refs.dialSgGlobalBell,     s.globalBell)
    sync(refs.dialSgGlobalGhost,    s.globalGhost)
    sync(refs.dialSgGlobalGlass,    s.globalGlass)
    sync(refs.dialSgGlobalMashroom, s.globalMashroom)
    sync(refs.dialSgGlobalVine,     s.globalVine)
    sync(refs.dialSgGardianCnt,     s.gardianCount)
    sync(refs.dialSgGardianMax,     s.gardianMax)
    sync(refs.dialSgShadowCnt,      s.shadowCount)
    sync(refs.dialSgFieldCnt,       s.fieldSpawnCount)
    sync(refs.dialSgExploadMashCnt, s.exploadMashCount)
    if refs.sgVineAiDials then
        for _, vdef in ipairs(VINE_AI_DEFS) do
            sync(refs.sgVineAiDials[vdef.dialKey], ClampInt(s[vdef.key], 0, 1, vdef.default))
        end
    end
end

function M.SyncDialsFromSettings(refs)
    SyncAllTab8Dials(refs, M.GetSettings(refs))
end

function M.HandleButtonClick(key, refs)
    local isNormal = (refs and refs.isNormalTab == true)
    local function autoEnableNormalIfIdle()
        if isNormal and Ctx and Ctx.Config
            and tonumber(Ctx.Config.normalStageGimmickEnabled) ~= 1
            and (tonumber(Ctx.Config.marathonStageGimmickEnabled) or 0) == 0 then
            Ctx.Config.normalStageGimmickEnabled = 1
        end
    end
    if key == "sgAllAdd" then
        autoEnableNormalIfIdle()
        local s = M.SetAllGimmicksMode(2, isNormal)
        SyncAllTab8Dials(refs, s)
        Ctx.Notify(T("스테이지 기믹 %d종을 '추가 (전 스테이지 발동)'으로 설정했습니다.", #GIMMICK_DEFS), 0)
        return true
    elseif key == "sgAllDefault" or key == "sgAllOn" then
        local s = M.SetAllGimmicksMode(1, isNormal)
        SyncAllTab8Dials(refs, s)
        Ctx.Notify(T("모든 스테이지 기믹을 '기본 (해당 스테이지만)'으로 설정했습니다."), 0)
        return true
    elseif key == "sgAllOff" then
        autoEnableNormalIfIdle()
        local s = M.SetAllGimmicksMode(0, isNormal)
        SyncAllTab8Dials(refs, s)
        Ctx.Notify(T("모든 스테이지 기믹을 OFF로 설정했습니다."), 0)
        return true
    elseif key == "sgVineAiToggleAll" then
        local s = M.GetSettings(isNormal)
        local allOn = true
        for _, vdef in ipairs(VINE_AI_DEFS) do
            if ClampInt(s[vdef.key], 0, 1, vdef.default) == 0 then
                allOn = false
                break
            end
        end
        if allOn then
            for _, vdef in ipairs(VINE_AI_DEFS) do s[vdef.key] = vdef.default end
            Ctx.Notify(T("피안화 영원AI: 기본(영원의 배회자만)으로 복원했습니다."), 0)
        else
            autoEnableNormalIfIdle()
            for _, vdef in ipairs(VINE_AI_DEFS) do s[vdef.key] = 1 end
            Ctx.Notify(T("피안화 영원AI: 전체 %d종 개체에 적용했습니다.", #VINE_AI_DEFS), 0)
        end
        State.kuonCache.at = 0
        State.kuonDiagLogged = false
        if Ctx and type(Ctx.SaveConfig) == "function" then pcall(Ctx.SaveConfig) end
        SyncAllTab8Dials(refs, s)
        return true
    elseif key == "sgReset" then
        local def = M.ResetToDefaults(isNormal)
        SyncAllTab8Dials(refs, def)
        Ctx.Notify(T("스테이지 기믹 설정을 기본값으로 복원했습니다."), 0)
        return true
    end
    return false
end

function M.RefreshTabUI(refs, selLvl, SetWidgetText, FormatDialFn)
    if not refs or not Ctx.SafeIsValid(refs.stageGimmickCanvas) then return end
    local isNormal = (refs.isNormalTab == true)
    M.RefreshTabLabels(refs, SetWidgetText)
    SyncAllTab8Dials(refs, M.GetSettings(isNormal))
    if Ctx.SafeIsValid(refs.dialSgNormalEnable) then
        FormatDialFn(refs.dialSgNormalEnable)
    end
    if Ctx.SafeIsValid(refs.dialSgMarathonEnable) then
        FormatDialFn(refs.dialSgMarathonEnable)
    end
    if refs.sgToggleDials then
        for _, def in ipairs(GIMMICK_DEFS) do
            FormatDialFn(refs.sgToggleDials[def.dialKey])
        end
    end
    FormatDialFn(refs.dialSgCustomFog)
    FormatDialFn(refs.dialSgShinsiFog)
    FormatDialFn(refs.dialSgRangeScale)
    FormatDialFn(refs.dialSgGlobalBell)
    FormatDialFn(refs.dialSgGlobalGhost)
    FormatDialFn(refs.dialSgGlobalGlass)
    FormatDialFn(refs.dialSgGlobalMashroom)
    FormatDialFn(refs.dialSgGlobalVine)
    FormatDialFn(refs.dialSgGardianCnt)
    FormatDialFn(refs.dialSgGardianMax)
    FormatDialFn(refs.dialSgShadowCnt)
    FormatDialFn(refs.dialSgFieldCnt)
    FormatDialFn(refs.dialSgExploadMashCnt)
    if refs.sgVineAiDials then
        for _, vdef in ipairs(VINE_AI_DEFS) do
            FormatDialFn(refs.sgVineAiDials[vdef.dialKey])
        end
    end

    if Ctx.SafeIsValid(refs.dialSgStage) and selLvl then
        pcall(function()
            if tonumber(refs.dialSgStage.LevelVal) ~= selLvl then
                refs.dialSgStage.LevelVal = selLvl
                refs.dialSgStage:RefleshDaialText()
            end
        end)
    end

    local s = M.GetSettings(isNormal)
    local normalOn = (Ctx and Ctx.Config and tonumber(Ctx.Config.normalStageGimmickEnabled) == 1)
    local normalStatus = normalOn and T("ON (일반 스테이지 적용)") or T("OFF (바닐라 원본 유지)")
    local marVal = ClampInt(Ctx and Ctx.Config and Ctx.Config.marathonStageGimmickEnabled, 0, 2, 0)
    local marStatus = M.FormatDialLabel("sgMarathonEnable", marVal)

    local sumLines
    if isNormal then
        sumLines = {
            T("일반 스테이지 적용 상태: %s", normalStatus),
            T("바닐라 마라톤 적용 상태: %s", marStatus),
            T("일반 기믹 요약: %s", M.GetShortSummary(true)),
            T("적용 대상: 일반 스테이지 · 바닐라 마라톤 (커스텀 게임과 독립 / 스코어 어택·리더보드 제외)"),
            T("멀티플레이: 바닐라 게스트 판정 + 유리/버섯 바닥 셰이더(MPC) 자동 동기화"),
        }
    else
        local curDefs = LEVEL_TO_DEFS[selLvl]
        local curDef = LEVEL_TO_DEF[selLvl]
        local curStageTxt = curDef and T(curDef.stage) or Ctx.StageName(selLvl)
        local curGimmickTxt = T("고유 기믹 없음")
        if curDefs and #curDefs > 0 then
            local gParts = {}
            for _, d in ipairs(curDefs) do
                gParts[#gParts + 1] = T(d.short) .. " — " .. StateLabelShort(ClampInt(s[d.key], 0, d.maxVal, 1), d.maxVal)
            end
            curGimmickTxt = table.concat(gParts, " / ")
        end
        sumLines = {
            T("현재 선택 스테이지: %s (%s)", curStageTxt, curGimmickTxt),
            T("커스텀 기믹 요약: %s", M.GetShortSummary(false)),
            T("설정 의미: [OFF]=끄기 / [기본]=해당 스테이지만 / [추가]=모든 스테이지 발동·배치"),
            T("적용 대상: 커스텀 게임 전용 (일반 스테이지는 스테이지 선택 [스테이지 기믹] 탭에서 독립 설정)"),
            T("멀티플레이: 바닐라 게스트 판정 + 유리/버섯 바닥 셰이더(MPC) 자동 동기화"),
        }
    end
    SetWidgetText(refs.sgSummaryText, table.concat(sumLines, "\n"))

    local det = {}
    det[#det + 1] = T("[개별 스테이지 기믹 설정 현황]")
    for _, def in ipairs(GIMMICK_DEFS) do
        local isCur = (not isNormal) and (def.lvl == selLvl)
        local mark = isCur and "▶ " or "  "
        local st = StateLabelShort(ClampInt(s[def.key], 0, def.maxVal, 1), def.maxVal)
        det[#det + 1] = string.format("%s[%s] %s (%s)", mark, st, T(def.label), T(def.param))
    end
    det[#det + 1] = ""
    det[#det + 1] = T("[자작 안개 기믹]")
    det[#det + 1] = T(" · 일반 안개: ") .. M.FormatDialLabel("sgCustomFog", ClampInt(s.enCustomFog, 0, 3, 0))
    det[#det + 1] = T(" · 신자의 안개: ") .. M.FormatDialLabel("sgShinsiFog", ClampInt(s.enShinsiFog, 0, 3, 0))
    det[#det + 1] = ""
    det[#det + 1] = T("[범위 · 수량 설정]")
    det[#det + 1] = T(" · 기믹 범위 배율: ") .. M.GetRangeScaleLabel(s.rangeScaleIdx)
    local gwList = {}
    if ClampInt(s.globalBell, 0, 1, 0) >= 1 then gwList[#gwList + 1] = T("종소리(전역)") end
    if ClampInt(s.globalGhost, 0, 1, 0) >= 1 then gwList[#gwList + 1] = T("유령(전역)") end
    local gg = ClampInt(s.globalGlass, 0, 2, 0)
    if gg == 2 then gwList[#gwList + 1] = T("유리지대(상시)") elseif gg == 1 then gwList[#gwList + 1] = T("유리지대(전역)") end
    local gm = ClampInt(s.globalMashroom, 0, 2, 0)
    if gm == 2 then gwList[#gwList + 1] = T("포자버섯(상시)") elseif gm == 1 then gwList[#gwList + 1] = T("포자버섯(전역)") end
    if ClampInt(s.globalVine, 0, 1, 0) >= 1 then gwList[#gwList + 1] = T("피안화(상시)") end
    det[#det + 1] = T(" · 맵 전역 적용: ") .. ((#gwList > 0) and table.concat(gwList, ", ") or T("없음 (범위 배율 사용)"))
    det[#det + 1] = T(" · 기계인형 출현/상한: %s / %s",
        (s.gardianCount > 0) and T("%d 마리", s.gardianCount) or T("원본"),
        (s.gardianMax > 0) and T("최대 %d 마리", s.gardianMax) or T("무제한"))
    det[#det + 1] = T(" · 그림자 파도 수량: ") .. ((s.shadowCount > 0) and T("%d 마리", s.shadowCount) or T("원본(일반10/최종25)"))
    det[#det + 1] = T(" · 지대형 동시 생성: %d (유리·포자·유령)", s.fieldSpawnCount)
    det[#det + 1] = T(" · 폭발 버섯(호박) 배치: ") .. ((s.exploadMashCount > 0) and T("%d 개", s.exploadMashCount) or T("기본 (모든 구역 경계)"))
    local vaList = {}
    for _, vdef in ipairs(VINE_AI_DEFS) do
        if ClampInt(s[vdef.key], 0, 1, vdef.default) == 1 then
            vaList[#vaList + 1] = T(vdef.short)
        end
    end
    local vaTxt = (#vaList == #VINE_AI_DEFS) and T("전체 %d종", #VINE_AI_DEFS)
        or ((#vaList > 0) and table.concat(vaList, ", ") or T("없음 (전부 원본 AI)"))
    det[#det + 1] = T(" · 피안화 영원AI 대상: ") .. vaTxt
    if not isNormal then
        det[#det + 1] = T(" · 커스텀 배회자 9종 다이얼 상한: 60마리 확장 적용 중")
    else
        det[#det + 1] = T(" · 일반 스테이지 및 바닐라 마라톤(1=일반 설정 / 2=커스텀 설정)에 적용됩니다.")
    end
    SetWidgetText(refs.sgDetailText, table.concat(det, "\n"))
end

function M.UnlockCustomEnemyCaps(wcg, maxCount)
    if not Ctx or not Ctx.SafeIsValid(wcg) then return 0 end
    local cap = ClampInt(maxCount, 10, 60, 60)
    local updated = 0
    for _, propName in ipairs(CUSTOM_ENEMY_DIAL_NAMES) do
        pcall(function()
            local d = wcg[propName]
            if Ctx.SafeIsValid(d) then
                d.DaialIntMax = cap
                updated = updated + 1
            end
        end)
    end
    return updated
end

-- =============================================================================
-- 8b. Cross-Stage Zone Enforcement (Mushroom Stamina + Magatama Rain-Leak)
--     1) Mushroom Spore: PlayerState tick reads BP_Player.IsoverlapMashroom
--        (regen x0.5 Easy / x0.25 Normal / x0 Hard+). Deduplicates Guest RPCs
--        and keeps local Host NS_Level8_MashroomArea active in multiplayer.
--     2) Level 2 Magatama Rain-Leak: guarantees local Host overlap triggers
--        InKegare_Rain_RinuMagatama + BP_Rinu_MagatamaAmamori_C dripping FX.
-- =============================================================================
local function SetPawnMashroomFlag(pc, pawn, isLocal, inside)
    if isLocal then
        pcall(function() pawn:CheckLevel7MashroomArea(inside, pawn) end)
    elseif IsActorAlive(pc) and IsActorAlive(pawn) then
        local pRef = pawn
        local vStr = inside and "true" or "false"
        EnqueueGuestRpc(pc, function(qpc)
            if IsActorAlive(pRef) then
                pcall(function() qpc:ClientSC2Call(pRef, FName("CheckLevel7MashroomArea"), { pRef }, { vStr }) end)
            end
        end, State.levelEpoch, 1, false)
    end
end

local function EnforceCrossStageZones(gi)
    -- Strict post-StartLevel gate: NEVER fire Map-Wide start fields, DarkSan, Level3Shadow, or Guest sync
    -- during pre-StartLevel map generation / Marathon floor transitions (stale StageTimer > 0.5 used to fire 40s early!)
    if State.stageStartedEpoch ~= State.levelEpoch then
        return
    end

    -- 00) Catch-up guard: if slow map generation delayed StartLevel timers, launch start fields once >= 1.5s after StartLevel!
    local nowCatch = os.clock()
    if (State.stageStartClock or 0) == 0 then
        State.stageStartClock = nowCatch
    end
    local gsNow = Ctx.GetGameState()
    if ((nowCatch - State.stageStartClock) >= 1.5) and ((nowCatch - (State.startGimmickCatchupAt or 0)) >= 2.0) then
        if State.mapWideStartEpoch ~= State.levelEpoch or State.exploadMashPlacedEpoch ~= State.levelEpoch then
            State.startGimmickCatchupAt = nowCatch
            if Ctx.SafeIsValid(gsNow) then
                if State.exploadMashPlacedEpoch ~= State.levelEpoch then
                    SpawnExploadMashroomsForStage(gi, gsNow, State.levelEpoch, 0)
                end
                if State.mapWideStartEpoch ~= State.levelEpoch then
                    SpawnMapWideStartFields(gi, gsNow, State.levelEpoch, 0)
                end
            end
        end
    end

    -- 00b) Pre-warm & catch-up sync initial party Guests the instant their LoadingGate opens!
    if Ctx.SafeIsValid(gsNow) and Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
        GuestSync.SyncReadyInitialGuests(gi, gsNow, State.levelEpoch)
    end

    -- 0a) Proximity-stream Map-Wide Glass crystals & Higanbana vines smoothly as the player moves (O(1) grid, ZERO FindAllOf!)
    if State.wideGlassStream then
        PumpWideGlassStream(gi, false)
    end
    if State.wideVineStream then
        PumpWideVineStream(gi, false)
    end

    -- 0) Level 7 Glass Field Collision & Overlap Guarantee (Host native overlap + TArray fallback + 2-stage Guest pulse!)
    local glassAreas = GetTrackedLiveZones("glass")
    if #glassAreas > 0 then
        local wideGlass = IsKindMapWide("glass")
        local rGlass = M.GetRangeScale()
        local colScaleG = wideGlass and MAP_WIDE_SCALE or rGlass
        local scaleArgG = (wideGlass or math.abs(rGlass - 1.0) > 0.01)
            and string.format("(X=%.3f,Y=%.3f,Z=%.3f)", colScaleG, colScaleG, colScaleG) or nil
        local glassZones = {}
        for _, fa in ipairs(glassAreas) do
            local loc = GetActorLocSafe(fa)
            local fAddr = fa:GetAddress()
            if not State.glassFieldBornAt[fAddr] then
                State.glassFieldBornAt[fAddr] = nowCatch
            end
            local rad = 0
            pcall(function()
                if Ctx.SafeIsValid(fa.SphereCollision) then
                    rad = tonumber(fa.SphereCollision:GetScaledSphereRadius()) or 0
                    if wideGlass and rad < 40000.0 then
                        fa.SphereCollision:SetRelativeScale3D({ X = MAP_WIDE_SCALE, Y = MAP_WIDE_SCALE, Z = MAP_WIDE_SCALE })
                        local ur = tonumber(fa.SphereCollision:GetUnscaledSphereRadius()) or 1500.0
                        fa.SphereCollision:SetSphereRadius(math.max(ur, 1500.0), true)
                        rad = tonumber(fa.SphereCollision:GetScaledSphereRadius()) or MAP_WIDE_RADIUS
                        if fa.UpdateOverlaps then fa:UpdateOverlaps(true) end
                    elseif (not wideGlass) and math.abs(rGlass - 1.0) > 0.01 then
                        local ur = tonumber(fa.SphereCollision:GetUnscaledSphereRadius()) or 0
                        if ur > 50.0 and rad < (ur * rGlass * 0.85) then
                            fa.SphereCollision:SetRelativeScale3D({ X = rGlass, Y = rGlass, Z = rGlass })
                            fa.SphereCollision:SetSphereRadius(ur, true)
                            rad = tonumber(fa.SphereCollision:GetScaledSphereRadius()) or rad
                        end
                    end
                end
            end)
            if wideGlass then rad = math.max(rad, MAP_WIDE_RADIUS) end
            if loc and rad > 50.0 then
                local cls, clsName = nil, FName("")
                pcall(function()
                    cls = fa:GetClass()
                    if Ctx.SafeIsValid(cls) and cls.GetFName then clsName = cls:GetFName() end
                end)
                glassZones[#glassZones + 1] = {
                    actor = fa,
                    addr = fAddr,
                    bornAt = State.glassFieldBornAt[fAddr] or nowCatch,
                    cls = cls,
                    clsName = clsName,
                    loc = loc,
                    r2 = rad * rad,
                    rad = rad,
                }
            end
        end
        if #glassZones > 0 then
            local lp = GetLocalPawn(gi)
            if IsActorAlive(lp) then
                local fn = ""
                pcall(function() fn = lp:GetFullName() end)
                local deadW = false
                pcall(function()
                    if Ctx.SafeIsValid(lp.PlayerState) then deadW = (lp.PlayerState.IsDead_waitingRevive == true) end
                end)
                if (not deadW) and type(fn) == "string" and (not fn:find("Snail", 1, true)) then
                    local ploc = GetActorLocSafe(lp)
                    local hitGlass = nil
                    if ploc then
                        for _, z in ipairs(glassZones) do
                            local dx, dy, dz = ploc.X - z.loc.X, ploc.Y - z.loc.Y, ploc.Z - z.loc.Z
                            if (dx * dx + dy * dy + dz * dz) <= z.r2 then
                                hitGlass = z
                                break
                            end
                        end
                    end
                    if hitGlass then
                        local curOvCnt = 0
                        pcall(function() curOvCnt = CountTArraySafe(lp.Overlapping_Level7GlassFeild) end)
                        if curOvCnt == 0 and (nowCatch >= (State.hostGlassRetryAt or 0)) then
                            State.hostGlassRetryAt = nowCatch + 1.5
                            pcall(function()
                                local sp = hitGlass.actor.SphereCollision
                                if Ctx.SafeIsValid(sp) then
                                    if sp.SetGenerateOverlapEvents then sp:SetGenerateOverlapEvents(true) end
                                    sp:SetCollisionEnabled(1)
                                end
                                hitGlass.actor:SetActorEnableCollision(false)
                                hitGlass.actor:SetActorEnableCollision(true)
                                if hitGlass.actor.UpdateOverlaps then hitGlass.actor:UpdateOverlaps(true) end
                                if lp.UpdateOverlaps then lp:UpdateOverlaps(true) end
                                curOvCnt = CountTArraySafe(lp.Overlapping_Level7GlassFeild)
                                -- Direct UE4SS TArray assignment fallback (KismetArrayLibrary:Array_AddUnique is CustomThunk and no-ops from Lua!)
                                if curOvCnt == 0 then
                                    lp.Overlapping_Level7GlassFeild = { hitGlass.actor }
                                    curOvCnt = CountTArraySafe(lp.Overlapping_Level7GlassFeild)
                                end
                            end)
                            if (not State.glassDiagLogged) or curOvCnt > 0 then
                                State.glassDiagLogged = true
                                LogAlwaysSafe("StageGimmick: Glass overlap enforced (wide=%s, rad=%.0f, ovCnt=%d)",
                                    tostring(wideGlass), hitGlass.rad or 0, curOvCnt)
                            end
                        end
                    end
                end
            end

            -- Remote ready Guests: 2-stage collision pulse (Stage 1 >= 0.4s after spawn, Stage 2 >= 3.8s AFTER 3s Radius timeline!)
            if Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
                local pcsG = GetCachedPlayerControllers(2.5)
                if type(pcsG) == "table" then
                    for _, pc in ipairs(pcsG) do
                        if GuestSync.IsPcReady(pc) then
                            local gp = nil
                            pcall(function() gp = pc:K2_GetPawn() end)
                            if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
                            if IsActorAlive(gp) then
                                local gfn, gDead = "", false
                                pcall(function() gfn = gp:GetFullName() end)
                                pcall(function()
                                    if Ctx.SafeIsValid(gp.PlayerState) then gDead = (gp.PlayerState.IsDead_waitingRevive == true) end
                                end)
                                if (not gDead) and type(gfn) == "string" and (not gfn:find("Snail", 1, true)) then
                                    local gloc = GetActorLocSafe(gp)
                                    if gloc then
                                        local pcAddr = pc:GetAddress()
                                        for _, z in ipairs(glassZones) do
                                            local gKey = tostring(pcAddr) .. "_" .. tostring(z.addr)
                                            local gSt = State.glassGuestEnforced[gKey]
                                            local curStage = (type(gSt) == "table") and (gSt.stage or 0) or (gSt and 2 or 0)
                                            if curStage < 2 then
                                                local age = nowCatch - (z.bornAt or nowCatch)
                                                local wantStage = (curStage == 0 and age >= 0.4) and 1
                                                    or ((curStage < 2 and age >= 3.8) and 2 or 0)
                                                if wantStage > 0 then
                                                    local dx, dy, dz = gloc.X - z.loc.X, gloc.Y - z.loc.Y, gloc.Z - z.loc.Z
                                                    if (dx * dx + dy * dy + dz * dz) <= z.r2 then
                                                        State.glassGuestEnforced[gKey] = { stage = wantStage, at = nowCatch }
                                                        if Ctx.SafeIsValid(z.cls) then
                                                            GuestSync.PulseGlassCollision(pc, z.cls, z.clsName, z.loc, scaleArgG, State.levelEpoch)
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
                end
            end
        end
    end

    -- 0b) Unified Level 4 Ghost + Level 1 School Bell MapSANEffect Guarantee (Host + ready Vanilla Guests!)
    --     Both BP_Level4_Ghost_C and School_MagatamaBell_C drive PlayerState.MapSANEffect. Unifying them
    --     prevents Bell's OnAudioFinished from clearing Ghost's MapSANEffect and enforces Map-Wide on Guests!
    local liveGhosts = GetTrackedLiveZones("ghost")
    local liveBells  = GetTrackedLiveZones("bell")
    if #liveGhosts > 0 or #liveBells > 0 or next(State.mapSanForced) ~= nil then
        local wideGhost = IsKindMapWide("ghost")
        local wideBell  = IsKindMapWide("bell")
        local rSan = M.GetRangeScale()
        local sanZones = {}
        for _, gh in ipairs(liveGhosts) do
            local loc = GetActorLocSafe(gh)
            local rad = 0.0
            pcall(function()
                if Ctx.SafeIsValid(gh.Sphere) then
                    rad = tonumber(gh.Sphere:GetScaledSphereRadius()) or 0.0
                    if wideGhost and rad < 40000.0 then
                        gh.Sphere:SetRelativeScale3D({ X = MAP_WIDE_SCALE, Y = MAP_WIDE_SCALE, Z = MAP_WIDE_SCALE })
                        gh.Sphere:SetSphereRadius(MAP_WIDE_RADIUS, true)
                        rad = MAP_WIDE_RADIUS
                    end
                end
            end)
            if wideGhost then rad = math.max(rad, MAP_WIDE_RADIUS) end
            if rad <= 50.0 then rad = 900.0 * rSan end
            if loc then sanZones[#sanZones + 1] = { loc = loc, r2 = rad * rad, wide = wideGhost } end
        end
        for _, bl in ipairs(liveBells) do
            local loc = GetActorLocSafe(bl)
            local rad = 0.0
            pcall(function()
                if Ctx.SafeIsValid(bl.AreaCollision) then
                    rad = tonumber(bl.AreaCollision:GetScaledSphereRadius()) or 0.0
                    if wideBell and rad < 40000.0 then
                        bl.AreaCollision:SetRelativeScale3D({ X = MAP_WIDE_SCALE, Y = MAP_WIDE_SCALE, Z = MAP_WIDE_SCALE })
                        bl.AreaCollision:SetSphereRadius(MAP_WIDE_RADIUS, true)
                        rad = MAP_WIDE_RADIUS
                    end
                end
            end)
            if wideBell then rad = math.max(rad, MAP_WIDE_RADIUS) end
            if rad <= 50.0 then rad = 1200.0 * rSan end
            if loc then sanZones[#sanZones + 1] = { loc = loc, r2 = rad * rad, wide = wideBell } end
        end

        local isMultiSan = Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost()
        local seenSan = {}
        local pcsSan = GetCachedPlayerControllers(2.5)
        if type(pcsSan) == "table" then
            for _, pc in ipairs(pcsSan) do
                if IsActorAlive(pc) then
                    local isLoc = false
                    pcall(function() isLoc = (pc:IsLocalController() == true) end)
                    if isLoc or (isMultiSan and GuestSync.IsPcReady(pc)) then
                        local pawn, ps = nil, nil
                        pcall(function() pawn = pc:K2_GetPawn() end)
                        if not Ctx.SafeIsValid(pawn) then pcall(function() pawn = pc.Pawn end) end
                        pcall(function() ps = pc.PlayerState end)
                        if IsActorAlive(pawn) and Ctx.SafeIsValid(ps) then
                            local psAddr = ps:GetAddress()
                            seenSan[psAddr] = true
                            local pfn, isDead = "", false
                            pcall(function() pfn = pawn:GetFullName() end)
                            pcall(function() isDead = (ps.IsDead_waitingRevive == true) or (ps.IsDead == true) end)
                            local insideSan = false
                            if (#sanZones > 0) and (not isDead) and type(pfn) == "string" and (not pfn:find("Snail", 1, true)) then
                                local ploc = GetActorLocSafe(pawn)
                                if ploc then
                                    for _, z in ipairs(sanZones) do
                                        if z.wide then
                                            insideSan = true
                                            break
                                        end
                                        local dx, dy, dz = ploc.X - z.loc.X, ploc.Y - z.loc.Y, ploc.Z - z.loc.Z
                                        if (dx * dx + dy * dy + dz * dz) <= z.r2 then
                                            insideSan = true
                                            break
                                        end
                                    end
                                end
                            end
                            local rec = State.mapSanForced[psAddr]
                            if insideSan then
                                if isLoc then
                                    pcall(function()
                                        if ps.MapSANEffect ~= true then ps.MapSANEffect = true end
                                    end)
                                    State.mapSanForced[psAddr] = { pc = pc, ps = ps, isLocal = true, active = true }
                                elseif (not rec) or (not rec.active) then
                                    GuestSync.SetGuestBool(pc, ps, "MapSANEffect", true, State.levelEpoch)
                                    State.mapSanForced[psAddr] = { pc = pc, ps = ps, isLocal = false, active = true }
                                end
                            elseif rec and rec.active then
                                if isLoc then
                                    pcall(function() if ps.MapSANEffect ~= nil then ps.MapSANEffect = false end end)
                                else
                                    GuestSync.SetGuestBool(pc, ps, "MapSANEffect", false, State.levelEpoch)
                                end
                                State.mapSanForced[psAddr] = nil
                            end
                        end
                    end
                end
            end
        end
        for psAddr, rec in pairs(State.mapSanForced) do
            if not seenSan[psAddr] then
                if rec and rec.active and (not rec.isLocal) and IsActorAlive(rec.pc) and Ctx.SafeIsValid(rec.ps) then
                    GuestSync.SetGuestBool(rec.pc, rec.ps, "MapSANEffect", false, State.levelEpoch)
                end
                State.mapSanForced[psAddr] = nil
            end
        end
    end

    -- 1) Mushroom Spore Stamina & Local Spore Particle Enforcement (uses trackedZones + cached PCs -> ZERO FindAllOf!)
    local areas = GetTrackedLiveZones("mashroom")
    local hasForced = next(State.mashForced) ~= nil
    if #areas > 0 or hasForced then
        local wideMash = IsKindMapWide("mashroom")
        local rMash = M.GetRangeScale()
        local zones = {}
        for _, a in ipairs(areas) do
            local loc = GetActorLocSafe(a)
            local rad = 0
            pcall(function()
                if Ctx.SafeIsValid(a.SphereCollision) then
                    rad = tonumber(a.SphereCollision:GetScaledSphereRadius()) or 0
                    if wideMash and rad < 40000.0 then
                        a.SphereCollision:SetRelativeScale3D({ X = MAP_WIDE_SCALE, Y = MAP_WIDE_SCALE, Z = MAP_WIDE_SCALE })
                        local ur = tonumber(a.SphereCollision:GetUnscaledSphereRadius()) or 1500.0
                        a.SphereCollision:SetSphereRadius(math.max(ur, 1500.0), true)
                        rad = tonumber(a.SphereCollision:GetScaledSphereRadius()) or MAP_WIDE_RADIUS
                    elseif (not wideMash) and math.abs(rMash - 1.0) > 0.01 then
                        local ur = tonumber(a.SphereCollision:GetUnscaledSphereRadius()) or 0
                        if ur > 50.0 and rad < (ur * rMash * 0.85) then
                            a.SphereCollision:SetRelativeScale3D({ X = rMash, Y = rMash, Z = rMash })
                            a.SphereCollision:SetSphereRadius(ur, true)
                            rad = tonumber(a.SphereCollision:GetScaledSphereRadius()) or rad
                        end
                    end
                end
            end)
            if wideMash then rad = math.max(rad, MAP_WIDE_RADIUS) end
            if loc and rad > 50.0 then
                zones[#zones + 1] = { actor = a, loc = loc, r2 = rad * rad }
            end
        end

        local isMulti = Ctx.IsMultiplayer(gi)
        local now = os.clock()
        local seen = {}
        local pcs = GetCachedPlayerControllers(2.5)
        if type(pcs) == "table" then
            for _, pc in ipairs(pcs) do
                if IsActorAlive(pc) then
                    local isLocal = false
                    pcall(function() isLocal = pc:IsLocalController() == true end)
                    if isLocal or (isMulti and GuestSync.IsPcReady(pc)) then
                        local pawn = nil
                        pcall(function() pawn = pc:K2_GetPawn() end)
                        if not Ctx.SafeIsValid(pawn) then pcall(function() pawn = pc.Pawn end) end
                        local hasFlag = false
                        if IsActorAlive(pawn) then
                            pcall(function() hasFlag = (pawn.IsoverlapMashroom ~= nil) end)
                        end
                        if hasFlag then
                            local addr = pawn:GetAddress()
                            seen[addr] = true
                            local ploc = GetActorLocSafe(pawn)
                            local insideArea = nil
                            if ploc then
                                for _, z in ipairs(zones) do
                                    local dx, dy, dz = ploc.X - z.loc.X, ploc.Y - z.loc.Y, ploc.Z - z.loc.Z
                                    if (dx * dx + dy * dy + dz * dz) <= z.r2 then
                                        insideArea = z.actor
                                        break
                                    end
                                end
                            end
                            local rec = State.mashForced[addr]
                            if insideArea then
                                local flagOn = true
                                if isLocal then
                                    pcall(function() flagOn = (pawn.IsoverlapMashroom == true) end)
                                    -- Prevent remote guest proxy EndOverlap from turning off local Host spore FX
                                    pcall(function()
                                        if Ctx.SafeIsValid(insideArea) then
                                            insideArea.PlayerActorRef = pawn
                                            insideArea:SetActorTickEnabled(true)
                                            if Ctx.SafeIsValid(insideArea.NS_Level8_MashroomArea) then
                                                insideArea.NS_Level8_MashroomArea:SetActive(true, false)
                                            end
                                        end
                                    end)
                                end
                                if not rec then
                                    if isLocal and not State.mashDiagLogged then
                                        State.mashDiagLogged = true
                                        local diff = 1
                                        pcall(function() diff = tonumber(gi.CurrentDificulty) or 1 end)
                                        LogAlwaysSafe("StageGimmick: Mashroom overlap active (diff=%d, nativeFlag=%s, zones=%d)",
                                            diff, tostring(flagOn), #zones)
                                    end
                                    SetPawnMashroomFlag(pc, pawn, isLocal, true)
                                    State.mashForced[addr] = { confirmed = isLocal, at = now }
                                elseif isLocal and (not flagOn) then
                                    SetPawnMashroomFlag(pc, pawn, true, true)
                                elseif (not isLocal) and (not rec.confirmed) and ((now - rec.at) >= 0.4) then
                                    -- Single confirmation RPC for vanilla guests (no infinite Array_Add spam!)
                                    SetPawnMashroomFlag(pc, pawn, false, true)
                                    rec.confirmed = true
                                end
                            elseif rec then
                                SetPawnMashroomFlag(pc, pawn, isLocal, false)
                                State.mashForced[addr] = nil
                            end
                        end
                    end
                end
            end
        end
        for addr in pairs(State.mashForced) do
            if not seen[addr] then State.mashForced[addr] = nil end
        end
    end

    -- 2) Level 2 Magatama Rain-Leak overlap guarantee (Host + ready Vanilla Guests!)
    --    Respects Clear Weather ("맑은 하늘을 기원하다" / StopingRain / ClearWeaterTimer / StopRainTimer)!
    local clearWeatherNow = ClearWeather.IsActive(gsNow)
    if clearWeatherNow ~= State.lastClearWeatherActive then
        State.lastClearWeatherActive = clearWeatherNow
        ClearWeather.ApplyState(gi, gsNow, clearWeatherNow, State.levelEpoch)
    end
    if #State.activeRainZones > 0 or State.rainForcedLocal or next(State.guestRainForced) ~= nil then
        for i = #State.activeRainZones, 1, -1 do
            if not Ctx.SafeIsValid(State.activeRainZones[i].mag) then
                table.remove(State.activeRainZones, i)
            end
        end
        local magRainOn = (not clearWeatherNow) and (tonumber(M.GetSettings().enRain) ~= 0)
        if not magRainOn then
            -- Ensure no stray RinuRainBP dripping FX remains alive during Clear Weather
            for _, z in ipairs(State.activeRainZones) do
                pcall(function()
                    local rbp = z.mag.RinuRainBP
                    if Ctx.SafeIsValid(rbp) then
                        if rbp.StopEffect then rbp:StopEffect() end
                        if rbp.DespawnActor then rbp:DespawnActor() else DestroyActorSafe(rbp) end
                        z.mag.RinuRainBP = nil
                    end
                end)
            end
        end
        local localPawn = GetLocalPawn(gi)
        local ploc = magRainOn and GetActorLocSafe(localPawn) or nil
        local hitZone = nil
        if ploc then
            for _, z in ipairs(State.activeRainZones) do
                local dx, dy, dz = ploc.X - z.loc.X, ploc.Y - z.loc.Y, ploc.Z - z.loc.Z
                if (dx * dx + dy * dy + dz * dz) <= (z.radius * z.radius) then
                    hitZone = z
                    break
                end
            end
        end
        local localPS = nil
        if Ctx.SafeIsValid(localPawn) then
            pcall(function() localPS = localPawn.PlayerState end)
        end
        if hitZone and Ctx.SafeIsValid(localPS) then
            pcall(function()
                if localPS.InKegare_Rain_RinuMagatama ~= true then
                    localPS.InKegare_Rain_RinuMagatama = true
                    State.rainForcedLocal = true
                end
                if not Ctx.SafeIsValid(hitZone.mag.RinuRainBP) then
                    local bp = SpawnActorClassAt(hitZone.mag, "/Game/BluePrints/BP_Rinu_MagatamaAmamori.BP_Rinu_MagatamaAmamori_C", hitZone.loc, 1.0, true)
                    if Ctx.SafeIsValid(bp) then
                        hitZone.mag.RinuRainBP = bp
                        if bp.Setup then bp:Setup(hitZone.mag) end
                    end
                end
            end)
        elseif State.rainForcedLocal or ((not magRainOn) and Ctx.SafeIsValid(localPS)) then
            local needClear = State.rainForcedLocal
            if not needClear then
                pcall(function() needClear = (localPS.InKegare_Rain_RinuMagatama == true) end)
            end
            State.rainForcedLocal = false
            if needClear then
                pcall(function()
                    if Ctx.SafeIsValid(localPS) then
                        if not magRainOn then
                            localPS.InKegare_Rain_RinuMagatama = false
                        elseif Ctx.SafeIsValid(localPawn) then
                            local n = CountTArraySafe(localPawn.OverlapRainArea_RinuMagatama)
                            if n == 0 then
                                localPS.InKegare_Rain_RinuMagatama = false
                            end
                        end
                    end
                end)
            end
        end

        -- Remote ready Guests: enforce InKegare_Rain_RinuMagatama via SC2_SetBoolByName!
        if Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
            local pcsR = GetCachedPlayerControllers(2.5)
            if type(pcsR) == "table" then
                for _, pc in ipairs(pcsR) do
                    if GuestSync.IsPcReady(pc) then
                        local gp, gps = nil, nil
                        pcall(function() gp = pc:K2_GetPawn() end)
                        if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
                        pcall(function() gps = pc.PlayerState end)
                        if IsActorAlive(gp) and Ctx.SafeIsValid(gps) then
                            local psAddr = gps:GetAddress()
                            local gfn, gDead = "", false
                            pcall(function() gfn = gp:GetFullName() end)
                            pcall(function() gDead = (gps.IsDead == true) or (gps.IsDead_waitingRevive == true) end)
                            local inMagRain = false
                            if magRainOn and (#State.activeRainZones > 0) and (not gDead) and type(gfn) == "string" and (not gfn:find("Snail", 1, true)) then
                                local gloc = GetActorLocSafe(gp)
                                if gloc then
                                    for _, z in ipairs(State.activeRainZones) do
                                        local dx, dy, dz = gloc.X - z.loc.X, gloc.Y - z.loc.Y, gloc.Z - z.loc.Z
                                        if (dx * dx + dy * dy + dz * dz) <= (z.radius * z.radius) then
                                            inMagRain = true
                                            break
                                        end
                                    end
                                end
                            end
                            local rec = State.guestRainForced[psAddr]
                            if inMagRain then
                                if (not rec) or (not rec.mag) then
                                    GuestSync.SetGuestBool(pc, gps, "InKegare_Rain_RinuMagatama", true, State.levelEpoch)
                                    if not rec then
                                        rec = { pc = pc, ps = gps, rain = false, mag = true }
                                        State.guestRainForced[psAddr] = rec
                                    else
                                        rec.pc, rec.ps, rec.mag = pc, gps, true
                                    end
                                end
                            elseif rec and rec.mag then
                                GuestSync.SetGuestBool(pc, gps, "InKegare_Rain_RinuMagatama", false, State.levelEpoch)
                                rec.mag = false
                                if not rec.rain then State.guestRainForced[psAddr] = nil end
                            end
                        end
                    end
                end
            end
        end
    end

    -- 2b) Map-Placed & Mod-Spawned RainCurseArea (BP_RainCurseArea_C) overlap guarantee (Host + ready Vanilla Guests!)
    local rainZones = GetTrackedLiveZones("rain")
    if #rainZones > 0 or State.rainAreaForcedLocal or next(State.guestRainForced) ~= nil then
        local stopRain = clearWeatherNow
        local enRainOn = (not stopRain) and (tonumber(M.GetSettings().enRain) ~= 0)
        local activeRainBoxes = {}
        if enRainOn and #rainZones > 0 then
            for _, ra in ipairs(rainZones) do
                local rAddr = ra:GetAddress()
                local cached = State.rainBoxCache[rAddr]
                if cached == nil then
                    cached = false
                    pcall(function()
                        local ac = ra.AreaCollision
                        if Ctx.SafeIsValid(ac) and ac.GetCollisionEnabled and (tonumber(ac:GetCollisionEnabled()) or 0) ~= 0 then
                            local c = ac:K2_GetComponentLocation()
                            local e = ac:GetScaledBoxExtent()
                            if c and e then
                                cached = {
                                    ra = ra,
                                    ac = ac,
                                    ext = e,
                                    cx = tonumber(c.X) or 0.0,
                                    cy = tonumber(c.Y) or 0.0,
                                    cz = tonumber(c.Z) or 0.0,
                                    ex = math.max(tonumber(e.X) or 0.0, 10.0) + 18.0,
                                    ey = math.max(tonumber(e.Y) or 0.0, 10.0) + 18.0,
                                    ez = math.max(tonumber(e.Z) or 50.0, 115.0) + 35.0,
                                }
                            end
                        end
                    end)
                    State.rainBoxCache[rAddr] = cached
                end
                if type(cached) == "table" then
                    activeRainBoxes[#activeRainBoxes + 1] = cached
                end
            end
        end

        local localPawn = GetLocalPawn(gi)
        local localPS = nil
        if Ctx.SafeIsValid(localPawn) then
            pcall(function() localPS = localPawn.PlayerState end)
        end
        local canCurse = enRainOn and (#activeRainBoxes > 0) and Ctx.SafeIsValid(localPawn) and Ctx.SafeIsValid(localPS)
        if canCurse then
            local pfn, isDead = "", false
            pcall(function() pfn = localPawn:GetFullName() end)
            pcall(function() isDead = (localPS.IsDead == true) end)
            if isDead or (type(pfn) == "string" and pfn:find("Snail", 1, true)) then
                canCurse = false
            end
        end
        local hitRainBox = nil
        if canCurse then
            local ploc = GetActorLocSafe(localPawn)
            if ploc then
                for _, b in ipairs(activeRainBoxes) do
                    if math.abs(ploc.X - b.cx) <= b.ex
                        and math.abs(ploc.Y - b.cy) <= b.ey
                        and math.abs(ploc.Z - b.cz) <= b.ez then
                        hitRainBox = b
                        break
                    end
                end
            end
        end
        if hitRainBox and Ctx.SafeIsValid(localPS) then
            local nativeInRain = false
            pcall(function() nativeInRain = (localPS.InKegare_Rain == true) end)
            if not nativeInRain then
                pcall(function()
                    if Ctx.SafeIsValid(hitRainBox.ac) then
                        local prevCol = tonumber(hitRainBox.ac:GetCollisionEnabled()) or 1
                        hitRainBox.ac:SetCollisionEnabled(0)
                        hitRainBox.ac:SetCollisionEnabled(prevCol)
                        if hitRainBox.ac.UpdateOverlaps then hitRainBox.ac:UpdateOverlaps(true) end
                    end
                    localPS.InKegare_Rain = true
                    State.rainAreaForcedLocal = true
                    if (not Ctx.SafeIsValid(localPawn.RainBP)) and localPawn.SpawnRainBP then
                        localPawn:SpawnRainBP()
                    end
                end)
            end
            if not State.rainAreaDiagLogged then
                State.rainAreaDiagLogged = true
                local keg, yoh = -1, false
                pcall(function() keg = tonumber(localPS.KegareAmount) or -1 end)
                pcall(function() yoh = (localPS.HasPassive_Yohira == true) end)
                LogAlwaysSafe("StageGimmick: RainCurseArea diag (zones=%d, nativeInRain=%s, forced=%s, kegare=%.1f, yohira=%s, stopRain=%s, ext=%.0f/%.0f/%.0f)",
                    #rainZones, tostring(nativeInRain), tostring(not nativeInRain), keg, tostring(yoh), tostring(stopRain),
                    hitRainBox.ext and (tonumber(hitRainBox.ext.X) or 0) or 0,
                    hitRainBox.ext and (tonumber(hitRainBox.ext.Y) or 0) or 0,
                    hitRainBox.ext and (tonumber(hitRainBox.ext.Z) or 0) or 0)
            end
        elseif State.rainAreaForcedLocal then
            State.rainAreaForcedLocal = false
            pcall(function()
                if Ctx.SafeIsValid(localPS) and Ctx.SafeIsValid(localPawn) then
                    local n = CountTArraySafe(localPawn.OverlapRainArea)
                    if n == 0 then
                        localPS.InKegare_Rain = false
                    end
                end
            end)
        end

        -- Remote ready Guests: enforce InKegare_Rain & ensure RainBP visual is spawned!
        if Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
            local pcsR2 = GetCachedPlayerControllers(2.5)
            local needRainBp = false
            if type(pcsR2) == "table" then
                for _, pc in ipairs(pcsR2) do
                    if GuestSync.IsPcReady(pc) then
                        local gp, gps = nil, nil
                        pcall(function() gp = pc:K2_GetPawn() end)
                        if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
                        pcall(function() gps = pc.PlayerState end)
                        if IsActorAlive(gp) and Ctx.SafeIsValid(gps) then
                            local psAddr = gps:GetAddress()
                            local gfn, gDead = "", false
                            pcall(function() gfn = gp:GetFullName() end)
                            pcall(function() gDead = (gps.IsDead == true) or (gps.IsDead_waitingRevive == true) end)
                            local inBox = false
                            if enRainOn and (#activeRainBoxes > 0) and (not gDead) and type(gfn) == "string" and (not gfn:find("Snail", 1, true)) then
                                local gloc = GetActorLocSafe(gp)
                                if gloc then
                                    for _, b in ipairs(activeRainBoxes) do
                                        if math.abs(gloc.X - b.cx) <= b.ex
                                            and math.abs(gloc.Y - b.cy) <= b.ey
                                            and math.abs(gloc.Z - b.cz) <= b.ez then
                                            inBox = true
                                            break
                                        end
                                    end
                                end
                            end
                            local rec = State.guestRainForced[psAddr]
                            if inBox then
                                if not Ctx.SafeIsValid(State.rainBpSpawned[gp:GetAddress()]) then
                                    needRainBp = true
                                end
                                if (not rec) or (not rec.rain) then
                                    GuestSync.SetGuestBool(pc, gps, "InKegare_Rain", true, State.levelEpoch)
                                    if not rec then
                                        rec = { pc = pc, ps = gps, rain = true, mag = false }
                                        State.guestRainForced[psAddr] = rec
                                    else
                                        rec.pc, rec.ps, rec.rain = pc, gps, true
                                    end
                                end
                            elseif rec and rec.rain then
                                GuestSync.SetGuestBool(pc, gps, "InKegare_Rain", false, State.levelEpoch)
                                rec.rain = false
                                if not rec.mag then State.guestRainForced[psAddr] = nil end
                            end
                        end
                    end
                end
            end
            if needRainBp then EnsurePlayersRainVisualBP(gi) end
        end
    end

    -- 3) DLC 1-1 Higanbana Bloom: keep BP_Enemy_Kuon_C actively hunting + stream vines & backfill flowers for Guests!
    if Ctx.SafeIsValid(gsNow) then
        local vineOn = false
        pcall(function() vineOn = (gsNow.Level_SC1_Vine == true) end)
        if vineOn then
            DriveKuonDuringVineBloom(gi, gsNow, false)
            if (tonumber(gi.CurrentLevel) or 0) ~= 16 and HasRemoteGuests(gi) then
                if not State.guestVineDecorSpawned then
                    GuestSync.BackfillGuestVineFlowers(gi, gsNow, State.levelEpoch)
                end
                PumpGuestVineStream(gi, gsNow, nil, false)
            end
        end
    end

    -- 4) Level 3 (수국의 골목) Timed Shadow Wave & Siren Warning Engine
    TickLevel3ShadowGimmick(gi)

    -- 4b) Level 4 (영혼이 머무는 곳) Darkness SAN & Damage Engine (Host + Vanilla Guests!)
    DarkSan.Tick(gi)

    -- 4c) Custom Fog Gimmicks (Local Zone smooth distance weight + Guest sync)
    Fog.Tick(gi, gsNow, State.levelEpoch)

    -- 5) Forest Village Exploding Mushrooms (BP_ExploadMashroom_C):
    --    5a) Paced post-load spawn stream to ready Guests (pre-warms NetGUIDCache so non-Level-8 Guests ALWAYS see them!)
    local myEpoch = State.levelEpoch
    if #State.spawnedExploadMash > 0 and State.exploadMashSpawnDoneEpoch == myEpoch and Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost()
        and ((os.clock() - (State.stageStartClock or 0)) >= 2.2) then
        local emCls = nil
        ForEachRemoteGuestPC(function(pc)
            local pcAddr = pc:GetAddress()
            if State.exploadMashSyncedPCs[pcAddr] == myEpoch then return end
            local gp = nil
            pcall(function() gp = pc:K2_GetPawn() end)
            if not Ctx.SafeIsValid(gp) then pcall(function() gp = pc.Pawn end) end
            if not IsActorAlive(gp) then return end
            if not Ctx.SafeIsValid(emCls) then emCls = LoadAssetCached(EXPLOAD_MASH_PATH, nil) end
            if not Ctx.SafeIsValid(emCls) then return end

            local liveUnexploded = {}
            for _, rec in ipairs(State.spawnedExploadMash) do
                if IsActorAlive(rec.actor) and rec.loc then
                    local aAddr = rec.actor:GetAddress()
                    local intact = (not State.exploadTriggered[aAddr])
                    if intact then
                        pcall(function() intact = IsUObjectLive(rec.actor.TriggerCollision) end)
                    end
                    if intact then liveUnexploded[#liveUnexploded + 1] = rec end
                end
            end
            State.exploadMashSyncedPCs[pcAddr] = myEpoch
            if #liveUnexploded == 0 then return end

            local pcRef = pc
            local clsRef = emCls
            EnqueueGuestRpc(pcRef, function(qpc)
                pcall(function() qpc:ClientSC2Call(nil, FName("SC2_SetBoolVar"), { clsRef }, {}) end)
            end, myEpoch, 2)
            DelayOnGameThread(350, function()
                if State.levelEpoch ~= myEpoch or (not IsActorAlive(pcRef)) then return end
                for _, rec in ipairs(liveUnexploded) do
                    local sc = rec.scale or 1.0
                    local yr = (tonumber(rec.yaw) or 0.0) * 0.017453292519943295
                    local xf = {
                        Rotation = { X = 0.0, Y = 0.0, Z = math.sin(yr * 0.5), W = math.cos(yr * 0.5) },
                        Translation = { X = rec.loc.X or 0, Y = rec.loc.Y or 0, Z = rec.loc.Z or 0 },
                        Scale3D = { X = sc, Y = sc, Z = sc },
                    }
                    EnqueueGuestRpc(pcRef, function(qpc)
                        pcall(function() qpc:ClientSC2Spawn(clsRef, xf, FName(""), {}, {}) end)
                    end, myEpoch, 1, true)
                end
            end)
            LogAlwaysSafe("StageGimmick: Paced ExploadMashroom sync queued for ready Guest (%d pods)", #liveUnexploded)
        end)
    end

    --    5b) Host Proximity Explosion Guarantee (ZERO FindAllOf/GetActorLocation per tick — pure Lua check against cached static pods!)
    local isTimeStopped = false
    pcall(function() isTimeStopped = Ctx.SafeIsValid(gsNow) and (gsNow.IsStoppingTime == true) end)
    if (not isTimeStopped) and (tonumber(M.GetSettings().enExploadMash) ~= 0) and (next(State.exploadPodCache) ~= nil) then
        local playerLocs = {}
        local localPawnRef = GetLocalPawn(gi)
        local localPawnLoc = GetActorLocSafe(localPawnRef)
        local pcs = GetCachedPlayerControllers(2.5)
        if type(pcs) == "table" then
            for _, pc in ipairs(pcs) do
                if IsActorAlive(pc) then
                    local p = nil
                    pcall(function() p = pc:K2_GetPawn() end)
                    if not Ctx.SafeIsValid(p) then pcall(function() p = pc.Pawn end) end
                    if IsActorAlive(p) then
                        local pAddr = p:GetAddress()
                        local isSnail = false
                        if not State.nonCdoAddrs["P_" .. tostring(pAddr)] then
                            local fn = ""
                            pcall(function() fn = p:GetFullName() end)
                            if type(fn) == "string" and fn:find("Snail", 1, true) then
                                isSnail = true
                            else
                                State.nonCdoAddrs["P_" .. tostring(pAddr)] = true
                            end
                        end
                        if not isSnail then
                            local deadW, hasFeather = false, false
                            pcall(function()
                                local ps = p.PlayerState
                                if Ctx.SafeIsValid(ps) then
                                    deadW = (ps.IsDead_waitingRevive == true)
                                    hasFeather = (ps.HasPassive_BlackFather == true)
                                end
                            end)
                            -- Match vanilla BP_ExploadMashroom TriggerCollision: Black Feather players walk quietly without detonating pumpkins!
                            if (not deadW) and (not hasFeather) then
                                local pl = GetActorLocSafe(p)
                                if pl then playerLocs[#playerLocs + 1] = pl end
                            end
                        end
                    end
                end
            end
        end
        if #playerLocs > 0 then
            for addr, pod in pairs(State.exploadPodCache) do
                if State.exploadTriggered[addr] then
                    State.exploadPodCache[addr] = nil
                else
                    local hit = false
                    local px, py, pz, r2 = pod.x, pod.y, pod.z, pod.r2
                    for _, pl in ipairs(playerLocs) do
                        local dz = math.abs((pl.Z or 0.0) - pz)
                        if dz <= 165.0 then
                            local dx = (pl.X or 0.0) - px
                            local dy = (pl.Y or 0.0) - py
                            if (dx * dx + dy * dy) <= r2 then
                                hit = true
                                break
                            end
                        end
                    end
                    if hit then
                        State.exploadTriggered[addr] = true
                        State.exploadPodCache[addr] = nil
                        local em = pod.actor
                        if IsActorAlive(em) then
                            local tcOk = false
                            pcall(function() tcOk = IsUObjectLive(em.TriggerCollision) end)
                            if tcOk then
                                if localPawnLoc then
                                    local dxl = (localPawnLoc.X or 0) - px
                                    local dyl = (localPawnLoc.Y or 0) - py
                                    local dzl = (localPawnLoc.Z or 0) - pz
                                    if (dxl * dxl + dyl * dyl + dzl * dzl) <= pod.dmgR2 then
                                        pcall(function()
                                            em.PlayerInDamageArea = true
                                            em.PlayerPawnRef = localPawnRef
                                        end)
                                    end
                                end
                                pcall(function() if em.Expload then em:Expload() end end)
                                BroadcastActorEvent(em, "Expload", {}, {})
                            end
                        end
                    end
                end
            end
        end
    end
end

-- =============================================================================
-- 9. Init & Lightweight Watcher Loop
-- =============================================================================
function M.Init(ctx)
    Ctx = ctx
    if Ctx and Ctx.Config then
        Ctx.Config.customStageGimmick = M.NormalizeSettings(Ctx.Config.customStageGimmick, Ctx.Config.stageGimmickMode)
        Ctx.Config.normalStageGimmick = M.NormalizeSettings(Ctx.Config.normalStageGimmick)
    end

    -- Mid-stage Lua hot-reload support ONLY (never fires during normal floor transitions!)
    pcall(function()
        local giNow = Ctx and Ctx.GetGameInstance() or nil
        local gsNow = Ctx and Ctx.GetGameState() or nil
        if M.CanRun(giNow) and Ctx.SafeIsValid(gsNow) and ((tonumber(gsNow.StageTimer) or 0.0) > 1.0) and IsActorAlive(GetLocalPawn(giNow)) then
            State.stageStartedEpoch = State.levelEpoch
            State.stageStartClock = os.clock() - 5.0
            ScanStagePlacedGimmicks(giNow)
        end
    end)

    -- Game-thread-only zero-FindAllOf runtime loop (dynamic actors are tracked via Setup/BeginPlay hooks & OnLevelChange scans!)
    if type(LoopInGameThreadWithDelay) == "function" then
        LoopInGameThreadWithDelay(100, function() pcall(FlushGuestRpcQueues) end)
        LoopInGameThreadWithDelay(500, function()
            pcall(function()
                local gi = Ctx and Ctx.GetGameInstance() or nil
                if M.CanRun(gi) then EnforceCrossStageZones(gi) end
            end)
        end)
    end
end

return M
