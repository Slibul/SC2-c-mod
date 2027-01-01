-- =============================================================================
-- SC2_CustomMarathonMod - Leaderboard-Safe Solo & Multiplayer Host Admin Mode
-- Hotkey: F1 (Toggle Native UMG Admin Panel)
--
-- Strict Safety & Fair-Play Guards:
--   1. HARD-BLOCKED in Score Attack / Online Leaderboards (SC2_IsScoreAttack == true)
--   2. HARD-BLOCKED in Title Screen, Magatama Challenge (1), Vanilla Marathon (3), Challenge (4)
--   3. In Multiplayer, strictly Host-only (IsRoomHost() == true)
--   4. Zero cheat abilities (no god mode, infinite stamina/items, speed/noclip,
--      item/soul/magatama spawning, enemy AI pause/despawn, warp, debug view, or instant clear).
--   5. Zero permanent save/achievement/medal-unlock functions exposed.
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

-- ALL 17 real Enum_Levels maps verified from UE 5.8 GameInstance_ShadowCorridor2 LoadLevelStream!
-- supportsCustom = true for procedural corridor stages that have CustomGame generator configs.
local ALL_MAPS = {
    { lvl = 2,  baseVal = 0, supportsCustom = false, name = "거점 1 (Base1)" },
    { lvl = 2,  baseVal = 1, supportsCustom = false, name = "거점 2 (Base2)" },
    { lvl = 1,               supportsCustom = false, name = "프롤로그 (Prologue_Apart)" },
    { lvl = 4,               supportsCustom = true,  name = "1장: 이계의 학사 (Level1)" },
    { lvl = 5,               supportsCustom = true,  name = "2장: 장마의 복도 (Level2)" },
    { lvl = 6,               supportsCustom = true,  name = "3장: 수국의 골목 (Level3)" },
    { lvl = 7,               supportsCustom = true,  name = "4장: 영혼이 머무는 곳 (Level4)" },
    { lvl = 8,               supportsCustom = true,  name = "5장: 제사장 (Level5)" },
    { lvl = 9,               supportsCustom = false, name = "6장: 나락 보스전 (Level6)" },
    { lvl = 10,              supportsCustom = true,  name = "7장: 유리의 누각 (Level7)" },
    { lvl = 11,              supportsCustom = true,  name = "8장: 숲의 마을 (Level8)" },
    { lvl = 12,              supportsCustom = true,  name = "9장: 추억의 물밑 (Level9)" },
    { lvl = 13,              supportsCustom = false, name = "10장: 신주 최종보스 (Level10)" },
    { lvl = 14,              supportsCustom = false, name = "비밀의 방: 몽현 (YumeUtutu)" },
    { lvl = 15,              supportsCustom = true,  name = "콜라보: 엘샤다이 (ElShaddai)" },
    { lvl = 16,              supportsCustom = true,  name = "DLC 1-1: 매미의 복도 -영원-" },
    { lvl = 17,              supportsCustom = false, name = "DLC 1-2: 외전 2 (DLC1-2)" },
}

local MAP_DIFF_LABELS = { [0] = "초급", [1] = "중급", [2] = "상급", [3] = "시련" }
local MAP_MODE_OPTS = {
    { gm = 0, name = "일반 (MainGame)" },
    { gm = 2, name = "커스텀 (CustomGame)" },
}

-- Runtime admin UI selection state (zero cheat flags!)
local State = {
    mapIdx = 4,          -- default: 1장 이계의 학사 (ALL_MAPS)
    mapDiff = 1,         -- 0=초급, 1=중급, 2=상급, 3=시련
    mapModeIdx = 1,      -- 1=일반(0), 2=커스텀(2)
    kickTargetIdx = 1,   -- index into MultiExpand.GetKickableGuests()
    resyncTargetIdx = 0, -- 0=전체, 1..N=index into MultiExpand.GetKickableGuests()
}

-- Overlay widget refs
local Panel = nil          -- { rootWidget, buttons = { { btn, txt, key, wasPressed } }, infoText }
local PanelOpen = false
local Hud = nil            -- { rootWidget, border, titleTxt, bodyTxt } (F2 read-only live waiting-room + Calta HUD)
local HudEnabled = false
local HudHiddenByUi = false

-- =============================================================================
-- 0b. Stage Gimmick Delegation (owned by stage_gimmick.lua) & Periodic Tooltips
-- =============================================================================
local Tooltips = {
    nextTipAt = 0,
    lastLevel = -1,
    tipIdx = 0,
    LIST = {
        "[팁] F1 관리자 모드에서 방 최대 인원(2~64인), 중도 난입 모드, 커스텀 스테이지 기믹, 최적화를 조절할 수 있습니다.",
        "[팁] F2 키로 실시간 대기실 인원·생존 현황·장착 카루타 HUD를 켜고 끌 수 있습니다.",
        "[팁] F1 [중도 난입 모드]에서 중도 합류 유저를 생존 스폰 / 달팽이·보스전 관전 상태로 전환할 수 있습니다.",
        "[팁] 멀티에서 게스트가 공허에 빠지거나 맵이 어긋나면 F4(재동기화) 또는 F5(전원 안전 소집)을 사용하세요.",
        "[팁] 결과창에서 잠수 유저로 화면이 멈추면 F6으로 즉시 넘길 수 있습니다. (F1에서 자동 스킵 시간 변경 가능)",
        "[팁] 커스텀 게임 [스테이지 기믹] 탭에서 기계인형 출현 수와 유리·버섯·유령·종소리·비 범위를 자유롭게 수정할 수 있습니다.",
        "[팁] 이 툴팁 알림은 F1 관리자 모드 또는 커스텀 [마라톤] 탭에서 언제든 끌 수 있습니다.",
    },
}

function M.GetStageGimmickMode(gi)
    if Ctx and Ctx.StageGimmick and Ctx.StageGimmick.IsModified then
        return Ctx.StageGimmick.IsModified(gi) and 1 or 0
    end
    return 0
end

function M.GetStageGimmickModeLabel(gi)
    if Ctx and Ctx.StageGimmick and Ctx.StageGimmick.GetShortSummary then
        return Ctx.StageGimmick.GetShortSummary(gi)
    end
    return T("전체 ON")
end

function M.CycleStageGimmickMode(gi)
    if Ctx and Ctx.StageGimmick and Ctx.StageGimmick.ToggleCurrentOrAllFromAdmin then
        return Ctx.StageGimmick.ToggleCurrentOrAllFromAdmin(gi)
    end
    return T("전체 ON")
end

function M.IsTooltipsEnabled()
    if not Ctx or not Ctx.Config then return true end
    return tonumber(Ctx.Config.showTooltips) ~= 0
end

function M.ToggleTooltips()
    if not Ctx or not Ctx.Config then return true end
    local nextVal = (tonumber(Ctx.Config.showTooltips) == 0) and 1 or 0
    Ctx.Config.showTooltips = nextVal
    if type(Ctx.SaveConfig) == "function" then pcall(Ctx.SaveConfig) end
    if nextVal == 1 then
        Tooltips.nextTipAt = os.clock() + 45.0
    end
    return nextVal ~= 0
end

-- =============================================================================
-- 1. Leaderboard & Permission Guards
-- =============================================================================
local function IsScoreAttackActive(gi)
    if not Ctx.SafeIsValid(gi) then return false end
    local isSA = false
    pcall(function()
        local saLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2ScoreAttackSubsystem")
        if Ctx.SafeIsValid(saLib) then
            isSA = saLib:SC2_IsScoreAttack(gi) == true
        end
    end)
    return isSA
end

function M.CheckAdminEligibility(gi)
    if not Ctx.SafeIsValid(gi) then
        return false, T("GameInstance를 찾을 수 없습니다.")
    end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == Ctx.LEVEL_TITLE then
        return false, T("타이틀 화면에서는 관리자 모드를 사용할 수 없습니다.")
    end
    -- HARD BLOCK: Official Online Leaderboard (Score Attack)
    if IsScoreAttackActive(gi) then
        return false, T("리더보드(스코어 어택)에서는 관리자 모드를 사용할 수 없습니다.")
    end
    local curGm = tonumber(gi.CurrentGameMode) or 0
    local isMulti = Ctx.IsMultiplayer(gi)
    if isMulti then
        if not Ctx.IsRoomHost() then
            return false, T("멀티플레이 관리자 모드는 호스트만 사용할 수 있습니다.")
        end
        return true, T("멀티 호스트 관리자 허용")
    else
        -- In Base (2/3), always allow Solo admin (non-leaderboard)
        if curLvl == Ctx.LEVEL_BASE1 or curLvl == Ctx.LEVEL_BASE2 then
            return true, T("싱글 거점 관리자 허용")
        end
        -- Block extra ranked/challenge/vanilla marathon modes in Solo
        if curGm == Ctx.GAMEMODE_MAGATAMA or curGm == Ctx.GAMEMODE_MARASON or curGm == Ctx.GAMEMODE_CHARANGE or curGm >= 5 then
            return false, T("곡옥 챌린지·바닐라 마라톤·챌린지(기록 경쟁 모드)에서는 관리자 모드를 사용할 수 없습니다.")
        end
        return true, T("싱글 비리더보드 관리자 허용")
    end
end

-- =============================================================================
-- 2. Local Player / Pawn Helpers
-- =============================================================================
local function GetLocalPC()
    local list = FindAllOf("SC2PlayerController")
    if type(list) == "table" then
        for _, pc in ipairs(list) do
            if Ctx.SafeIsValid(pc) then
                local isLoc = false
                pcall(function() isLoc = pc:IsLocalController() == true end)
                if isLoc then return pc end
            end
        end
    end
    local pc2 = FindFirstOf("PlayerController")
    if Ctx.SafeIsValid(pc2) then return pc2 end
    return nil
end

local function GetLocalPawn(gi)
    local pc = GetLocalPC()
    local p = nil
    if Ctx.SafeIsValid(pc) then
        pcall(function() p = pc:K2_GetPawn() end)
        if not Ctx.SafeIsValid(p) then pcall(function() p = pc.Pawn end) end
    end
    if not Ctx.SafeIsValid(p) and Ctx.SafeIsValid(gi) then
        pcall(function() p = gi.PlayerPawn end)
    end
    if Ctx.SafeIsValid(p) then return p end
    return nil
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

-- =============================================================================
-- 3. Admin Action Handlers (Non-Cheat Room Management & Diagnostics Only)
-- =============================================================================

local function LoadSelectedAdminMap(gi)
    local entry = ALL_MAPS[State.mapIdx] or ALL_MAPS[4]
    if not entry or not Ctx.SafeIsValid(gi) then return false end
    local diff = State.mapDiff or 1
    local modeOpt = MAP_MODE_OPTS[State.mapModeIdx] or MAP_MODE_OPTS[1]
    local targetGm = modeOpt.gm
    -- Non-procedural maps (Base, Prologue, Bosses, Secret Room, DLC1-2) must load in MainGame (0)
    if not entry.supportsCustom then
        targetGm = Ctx.GAMEMODE_MAIN
    end

    if entry.baseVal ~= nil then
        pcall(function() gi.CurrentBase = entry.baseVal end)
    end

    if PanelOpen then
        M.ClosePanel()
    end

    -- Dismiss any stuck Result screen / story wait BEFORE force-loading a map so Widget_GoalResult never stays glued on screen!
    if Ctx.MultiExpand and Ctx.MultiExpand.DismissAllResultWidgetsAndStoryWaits then
        pcall(Ctx.MultiExpand.DismissAllResultWidgetsAndStoryWaits, Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost())
    end

    -- Auto-apply live DataTable_MapGenerate_Multi when launching CustomGame in Multiplayer (vanilla guest safe!)
    if targetGm == Ctx.GAMEMODE_CUSTOM and type(Ctx.EnsureMultiPresetForAdminCustom) == "function" then
        pcall(Ctx.EnsureMultiPresetForAdminCustom, gi, entry.lvl, diff)
    end

    -- Capture zero-omission CustomGameSetting when loading CustomGame via F1 Admin Panel!
    if targetGm == Ctx.GAMEMODE_CUSTOM and Ctx.MultiExpand and Ctx.MultiExpand.CapturePendingCustomGame then
        pcall(Ctx.MultiExpand.CapturePendingCustomGame, gi.CurrentCustomgameSeting, entry.lvl, diff)
    end

    -- Ensure GameState.SeedString matches target mode BEFORE LoadLevelStream -> SC2_BroadcastLoadLevelStream rolls Host Seed!
    if type(Ctx.SyncGameStateSeedForCustomLoad) == "function" then
        local useSeed, seedStr = false, ""
        if targetGm == Ctx.GAMEMODE_CUSTOM and Ctx.P and gi.CurrentCustomgameSeting then
            pcall(function()
                local cg = gi.CurrentCustomgameSeting
                useSeed = cg[Ctx.P.CG_USE_S] == true
                local raw = cg[Ctx.P.CG_SEED]
                if type(raw) == "string" then seedStr = raw
                elseif raw and type(raw.ToString) == "function" then seedStr = raw:ToString() end
            end)
        end
        Ctx.SyncGameStateSeedForCustomLoad(gi, useSeed, seedStr)
    end

    local ok, err = pcall(function()
        gi:LoadLevelStream(
            entry.lvl,
            diff,
            targetGm,
            false,
            gi.CurrentCustomgameSeting,
            false,
            false,
            false
        )
    end)
    if ok then
        local modeTxt = T((targetGm == Ctx.GAMEMODE_CUSTOM) and "커스텀" or "일반")
        Ctx.Notify(T("맵 로딩 시작: %s [%s / %s]", T(entry.name), T(MAP_DIFF_LABELS[diff] or "중급"), modeTxt), 0)
        Ctx.Log("AdminMode: Loading map '%s' (Enum_Levels=%d, baseVal=%s, diff=%d, gm=%d)",
            entry.name, entry.lvl, tostring(entry.baseVal), diff, targetGm)
        return true
    else
        Ctx.Log("AdminMode: ERROR LoadLevelStream(lvl=%d): %s", entry.lvl, tostring(err))
        Ctx.Notify(T("맵 로딩 실패 (UE4SS.log 확인)"), 0)
        return false
    end
end

local function DumpDiagnosticsToLog(gi)
    pcall(function()
        local mgm = FindFirstOf("BP_MapGenerateManager_C")
        if Ctx.SafeIsValid(mgm) then mgm:DebugMapHash() end
    end)
    local curLvl = tonumber(gi.CurrentLevel) or 0
    local curGm = tonumber(gi.CurrentGameMode) or 0
    local isMulti = Ctx.IsMultiplayer(gi)
    local pawn = GetLocalPawn(gi)
    local locStr = "N/A"
    if Ctx.SafeIsValid(pawn) then
        pcall(function()
            local l = pawn:K2_GetActorLocation()
            locStr = string.format("(%.1f, %.1f, %.1f)", tonumber(l.X) or 0, tonumber(l.Y) or 0, tonumber(l.Z) or 0)
        end)
    end
    local seedVal, hashVal = 0, 0
    pcall(function()
        local mgm = FindFirstOf("BP_MapGenerateManager_C")
        if Ctx.SafeIsValid(mgm) then
            seedVal = tonumber(mgm.InitialSeedForRef) or tonumber(mgm["Initial Seed"]) or 0
            hashVal = tonumber(mgm.DebugHash) or 0
        end
    end)
    local logDump = Ctx.LogAlways or Ctx.Log
    logDump("========== [SC2 ADMIN DIAGNOSTIC DUMP] ==========")
    logDump("Mode=%s | Level=%d (%s) | GameMode=%d | ScoreAttack=%s",
        isMulti and "MULTI_HOST" or "SOLO", curLvl, Ctx.StageName(curLvl), curGm, tostring(IsScoreAttackActive(gi)))
    logDump("HostLoc=%s | Seed=%d | MapHash=%d", locStr, seedVal, hashVal)
    if Ctx.MultiExpand and Ctx.MultiExpand.GetDebugSnapshot then
        local snap = Ctx.MultiExpand.GetDebugSnapshot()
        logDump("Multi: Native=v%d (CustomFix=%d/2) | Lobby=%s (inLobby=%s wait=%s) | Title='%s' | Waiting=%d | Server=%d | EOS=%d/%d | LateTrack=%d",
            snap.nativeVer, snap.customExportSites or 0, tostring(snap.lobbyState), tostring(snap.inLobby), tostring(snap.isWaiting),
            tostring(snap.roomTitle), snap.waitingCount or 0, snap.serverPlayerCount or 1,
            snap.eosMemberCount, snap.maxLobbyPlayers, snap.lateJoinCount)
        if snap.netSeed then
            logDump("  NetSeed: has=%s seed=%d deadbody=%s | Sync: %s",
                tostring(snap.netSeed.hasSeed), snap.netSeed.seed or 0, tostring(snap.netSeed.deadbody),
                snap.activeStageSync and string.format("lvl=%d gm=%d flg=0x%X seed=%d cgLen=%d",
                    snap.activeStageSync.loadLevel, snap.activeStageSync.gameMode,
                    snap.activeStageSync.flags or 0, snap.activeStageSync.mapSeed, snap.activeStageSync.cgLen) or "none")
        end
        for idx, p in ipairs(snap.players or {}) do
            local roleTag = p.isHost and "[호스트]" or (p.isLocal and "[나]" or "[게스트]")
            logDump("  Calta[%d] %s %s (%d/%d): %s | Inv: %s",
                idx, roleTag, p.name, #(p.caltas or {}), p.slots or 0, tostring(p.caltaSummary), tostring(p.invSummary or "-"))
        end
        for idx, r in ipairs(snap.remotes) do
            logDump("  Remote[%d] %s: pawn=%s dist=%.0f z=%.0f void=%s late=%s",
                idx, r.name, tostring(r.hasPawn), r.dist, r.z, tostring(r.isVoid), tostring(r.isLate))
        end
    end
    logDump("=================================================")
end

-- =============================================================================
-- 4. Live Room & Sync Diagnostics Text Builder
-- =============================================================================
local function BuildTelemetryText()
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) then return T("GameInstance 없음") end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    local curGm = tonumber(gi.CurrentGameMode) or 0
    local isMulti = Ctx.IsMultiplayer(gi)
    local gmNames = { [0] = T("일반"), [1] = T("곡옥챌린지"), [2] = T("커스텀"), [3] = T("마라톤"), [4] = T("챌린지") }
    local lines = {}

    lines[#lines + 1] = T("[환경] %s  |  리더보드 보호: 안전(비리더보드)",
        T(isMulti and "멀티플레이 (호스트)" or "싱글플레이"))
    lines[#lines + 1] = T("레벨: %s (ID=%d)  |  모드: %s (%d)",
        Ctx.StageName(curLvl), curLvl, gmNames[curGm] or tostring(curGm), curGm)

    -- Map sync info (Seed & Hash only; no enemy ESP)
    local seedVal, hashVal = 0, 0
    local hasMgm = false
    pcall(function()
        local mgm = FindFirstOf("BP_MapGenerateManager_C")
        if Ctx.SafeIsValid(mgm) then
            hasMgm = true
            seedVal = tonumber(mgm.InitialSeedForRef) or tonumber(mgm["Initial Seed"]) or 0
            hashVal = tonumber(mgm.DebugHash) or 0
        end
    end)
    lines[#lines + 1] = T("[맵 동기화] 시드=%s | 맵 해시=%d | 커스텀 고유기믹=%s | 툴팁=%s",
        hasMgm and tostring(seedVal) or "-", hashVal,
        M.GetStageGimmickModeLabel(), M.IsTooltipsEnabled() and "ON" or "OFF")

    -- Multiplayer live diagnostics (waiting room headcount + every player's equipped Caltas!)
    if Ctx.MultiExpand and Ctx.MultiExpand.GetDebugSnapshot then
        local snap = Ctx.MultiExpand.GetDebugSnapshot()
        lines[#lines + 1] = ""
        local waitCnt = tonumber(snap.waitingCount) or 0
        local srvCnt = tonumber(snap.serverPlayerCount) or (1 + #(snap.remotes or {}))
        local lobbyTag = snap.lateJoinLocked and T("잠금됨(난입차단)")
            or (snap.lobbyFullClosed and T("만석(자동숨김·난입차단)")
            or ((snap.lobbyState == "open" or snap.isWaiting) and T("개방 중")
            or (snap.inLobby and T("진행중(비공개)") or T("미생성"))))
        local cgTag = snap.customExportFixed and T("네이티브(2/2)") or T("Lua폴백(%d/2)", snap.customExportSites or 0)
        lines[#lines + 1] = T("[멀티/대기실] Native=v%d | 커스텀동기화=%s | 로비=%s (%s)",
            snap.nativeVer, cgTag, lobbyTag, tostring(snap.lobbyState))
        lines[#lines + 1] = T("대기실 대기자: %d명  |  인게임 접속: %d명  |  EOS 로비: %d/%d명",
            waitCnt, srvCnt, snap.eosMemberCount, snap.maxLobbyPlayers)
        lines[#lines + 1] = T("난입 잠금: %s  |  중도 난입: %s  |  재입장 차단: %d명 (%s)",
            snap.lateJoinLocked and T("ON (잠금)") or (snap.lobbyFullClosed and T("ON (만석 자동차단)") or T("OFF (개방)")),
            tostring(snap.lateJoinSpawnModeLabel or T("생존 스폰 (기본)")),
            snap.blacklistCount or 0, tostring(snap.blacklistNames or T("없음")))
        local vmOn = snap.allowVersionMismatch == true
        local vmCnt = tonumber(snap.versionMismatchCount) or 0
        if vmOn or vmCnt > 0 then
            lines[#lines + 1] = T("★ 다른 버전 입장: %s  |  불일치 감지: %d회 (동기화·튕김 주의!)",
                vmOn and T("ON (위험)") or T("OFF (안전)"), vmCnt)
        end
        if Ctx.MultiExpand.GetActiveResultWaitSummary then
            local rw = Ctx.MultiExpand.GetActiveResultWaitSummary()
            local autoLbl = (rw.autoSkipSec and rw.autoSkipSec > 0) and T("%d초", rw.autoSkipSec) or "OFF"
            if rw.waitingForOthers then
                local unStr = (#rw.unreadyNames > 0) and table.concat(rw.unreadyNames, ", ") or T("없음")
                lines[#lines + 1] = T("★ 결과창 대기 중 (%.0f초 / 자동:%s) — 미확인: %s [F6 강제넘기기]",
                    rw.elapsed or 0, autoLbl, unStr)
            elseif rw.resultWidgetOpen then
                lines[#lines + 1] = T("결과창 표시 중 (%s / 자동스킵:%s — F6 즉시 넘기기)",
                    tostring(rw.resultWidgetClass), autoLbl)
            else
                lines[#lines + 1] = T("결과창 잠수 자동 스킵: %s  (F6 즉시 해제)", autoLbl)
            end
        end
        if waitCnt > 0 then
            lines[#lines + 1] = T("★ 대기실에 %d명 입장 대기 중! (자동 합류 / F3 즉시 합류)", waitCnt)
        end
        lines[#lines + 1] = T("방제: ") .. tostring(snap.roomTitle)
        if Ctx.MultiExpand and Ctx.MultiExpand.GetPublicLobbySummary then
            local pub = Ctx.MultiExpand.GetPublicLobbySummary()
            if pub and pub.hasData then
                local mins = math.floor((pub.ageSec or 0) / 60)
                local ageStr = (mins <= 0) and T("방금") or T("%d분 전", mins)
                if pub.isAllModes then
                    lines[#lines + 1] = T("전체 멀티(%s): %d방 · %d명 (공개대기 %d방·%d명 | 플레이중 %d방·%d명 | 비공개 %d방·%d명)",
                        ageStr, pub.totalRooms or 0, pub.totalPlayers or 0,
                        pub.pubWaitRooms or 0, pub.pubWaitPlayers or 0,
                        pub.pubPlayRooms or 0, pub.pubPlayPlayers or 0,
                        pub.privateRooms or 0, pub.privatePlayers or 0)
                else
                    lines[#lines + 1] = T("공개 로비(%s): %d개 방 · 총 %d명 (입장가능 %d개)",
                        ageStr, pub.roomCount or 0, pub.totalPlayers or 0, pub.openRooms or 0)
                end
            end
        end
        local trOn = (Ctx.Config == nil) or (Ctx.Config.autoTranslateChat ~= 0)
        local rtOn = (Ctx.Config == nil) or (Ctx.Config.autoTranslateRoomTitle ~= 0)
        local hasMultiTr = Ctx.MultiExpand.HasNativeMultiTranslator and Ctx.MultiExpand.HasNativeMultiTranslator() or false
        local hasTrNative = Ctx.MultiExpand.HasNativeTranslator and Ctx.MultiExpand.HasNativeTranslator() or false
        local trEngStr = hasMultiTr and T("준비됨 (Native v110+)")
            or (hasTrNative and T("준비됨 (Native v106+)") or T("게임 재시작 필요 (DLL 갱신)"))
        lines[#lines + 1] = T("채팅 자동번역: %s  |  방제 자동번역: %s  |  번역엔진: %s",
            trOn and "ON" or "OFF", rtOn and "ON" or "OFF", trEngStr)
        if snap.netSeed then
            lines[#lines + 1] = T("넷시드: Active=%s | Seed=%d | DeadbodyCalta=%s",
                tostring(snap.netSeed.hasSeed), snap.netSeed.seed or 0, tostring(snap.netSeed.deadbody))
        end
        if snap.activeStageSync then
            lines[#lines + 1] = T("동기화: Lvl=%d Diff=%d GM=%d Flg=0x%X Seed=%d CG=%dB (난입추적=%d)",
                snap.activeStageSync.loadLevel, snap.activeStageSync.difficulty, snap.activeStageSync.gameMode,
                snap.activeStageSync.flags or 0, snap.activeStageSync.mapSeed, snap.activeStageSync.cgLen, snap.lateJoinCount)
        end

        -- Every player's live survival status & equipped Caltas
        local players = snap.players or {}
        if #players > 0 then
            lines[#lines + 1] = ""
            lines[#lines + 1] = T("[플레이어 생존·장착 카루타 (%d명)]", #players)
            for idx, p in ipairs(players) do
                if idx <= 16 then
                    local roleTag = p.isHost and T("[호스트] ") or (p.isLocal and T("[나] ") or "")
                    local distTxt = (p.distM ~= nil) and string.format(" %dm", p.distM) or ""
                    local stTxt = T("[%s%s] 촛불%d 곡옥%d", tostring(p.statusTag or T("생존")), distTxt, p.life or 0, p.magatamas or 0)
                    local cntStr = (p.slots and p.slots > 0)
                        and string.format("(%d/%d)", #(p.caltas or {}), p.slots)
                        or T("(%d개)", #(p.caltas or {}))
                    lines[#lines + 1] = T("  %d. %s%s %s | 카루타%s: %s",
                        idx, roleTag, p.name, stTxt, cntStr, tostring(p.caltaSummary))
                    if (curLvl >= 4 or p.hasInvItems) and p.invSummary and p.invSummary ~= "" then
                        lines[#lines + 1] = T("    인벤: %s", tostring(p.invSummary))
                    end
                end
            end
        end

        if #snap.remotes == 0 then
            lines[#lines + 1] = T("접속 게스트 상태: 없음")
        else
            lines[#lines + 1] = T("접속 게스트 상태 (%d명):", #snap.remotes)
            for idx, r in ipairs(snap.remotes) do
                if idx <= 12 then
                    local tags = {}
                    if not r.hasPawn then tags[#tags + 1] = T("Pawn없음") end
                    if r.isVoid then tags[#tags + 1] = T("공허주의!") end
                    if r.isLate then tags[#tags + 1] = T("난입동기중") end
                    local tagStr = #tags > 0 and (" [" .. table.concat(tags, ",") .. "]") or ""
                    lines[#lines + 1] = T("  %d. %s (거리=%.0f, Z=%.0f)%s",
                        idx, r.name, r.dist, r.z, tagStr)
                end
            end
        end
    end

    if Ctx.SecurityShield and Ctx.SecurityShield.GetRecentBlocks then
        local blocks = Ctx.SecurityShield.GetRecentBlocks()
        if type(blocks) == "table" and #blocks > 0 then
            lines[#lines + 1] = ""
            lines[#lines + 1] = T("[보안 방어 차단 기록] 최근 %d건 (상세: Data\\security_blocks.log)", #blocks)
            local startI = math.max(1, #blocks - 5)
            for i = #blocks, startI, -1 do
                local b = blocks[i]
                local tgt = (b.target and b.target ~= "") and (" [" .. b.target .. "]") or ""
                local arg = (b.args and b.args ~= "") and (" " .. b.args) or ""
                lines[#lines + 1] = string.format("  [%s] %s | %s:%s%s%s (%s)",
                    tostring(b.time), tostring(b.sender), tostring(b.rpc), tostring(b.fn), tgt, arg, tostring(b.reason))
            end
        end
    end

    lines[#lines + 1] = ""
    lines[#lines + 1] = T("[단축키] F1:관리자  F2:현황HUD  F3:방열기  F4:재동기  F5:소집  F6:결과넘기기  F7:조작복구  F8:무한종료")
    return table.concat(lines, "\n")
end

-- =============================================================================
-- 5. Button Labels & Click Dispatch
-- =============================================================================
local function GetButtonLabel(key)
    if key == "modLang" then
        local lbl = (Ctx and Ctx.GetLanguageLabel) and Ctx.GetLanguageLabel() or "한국어"
        return T("[언어] 모드 언어: %s", lbl)
    elseif key == "roomTitleTr" then
        local on = (Ctx.Config == nil) or (Ctx.Config.autoTranslateRoomTitle ~= 0)
        return T("[방제] 자동번역 (내방 EN/JA + 목록): %s", on and "ON" or "OFF")
    elseif key == "mLateJoinMode" then
        local lbl = (Ctx.MultiExpand and Ctx.MultiExpand.GetLateJoinSpawnModeLabel and Ctx.MultiExpand.GetLateJoinSpawnModeLabel()) or T("생존 스폰 (기본)")
        return T("[방관리] 중도 난입 모드: ") .. lbl
    elseif key == "mVerMismatch" then
        local vmOn = Ctx.MultiExpand and Ctx.MultiExpand.IsVersionMismatchAllowed and Ctx.MultiExpand.IsVersionMismatchAllowed() or false
        return T("[방관리] 다른 버전 게스트 입장 (경고): ") .. (vmOn and T("ON (위험)") or T("OFF (안전)"))
    elseif key == "mStageGimmick" then
        local gi = Ctx.GetGameInstance()
        local isNorm = Ctx.StageGimmick and Ctx.StageGimmick.IsNormalTarget and Ctx.StageGimmick.IsNormalTarget(gi)
        local pfx = isNorm and T("[일반] 스테이지 고유 기믹: ") or T("[커스텀] 스테이지 고유 기믹: ")
        return pfx .. M.GetStageGimmickModeLabel(gi)
    elseif key == "mTooltips" then
        return T("[정보] 주기적 툴팁 알림: ") .. (M.IsTooltipsEnabled() and "ON" or "OFF")
    elseif key == "hudToggle" then
        return T("[정보] 실시간 대기실·카루타 HUD (F2): ") .. (HudEnabled and "ON" or "OFF")
    elseif key == "mAllLobbyScan" then
        local busy = Ctx.MultiExpand and Ctx.MultiExpand.GetPublicLobbySummary and Ctx.MultiExpand.GetPublicLobbySummary().nativeQueryActive
        return busy and T("[정보] 전체 멀티 방·인원 조회 중...") or T("[정보] 전체 멀티 방·인원 지금 조회 (대기+플레이중)")
    elseif key == "chatAutoTr" then
        local on = (Ctx.Config == nil) or (Ctx.Config.autoTranslateChat ~= 0)
        return T("[채팅] 외국어 자동번역: %s", on and "ON" or "OFF")
    elseif key == "mapPrev" then
        local mp = ALL_MAPS[State.mapIdx] or ALL_MAPS[4]
        return T("[맵 ◀] 이전 맵 (%d/%d): %s", State.mapIdx, #ALL_MAPS, T(mp.name))
    elseif key == "mapNext" then
        local mp = ALL_MAPS[State.mapIdx] or ALL_MAPS[4]
        return T("[맵 ▶] 다음 맵 (%d/%d): %s", State.mapIdx, #ALL_MAPS, T(mp.name))
    elseif key == "mapDiff" then
        return T("로딩 난이도: ") .. T(MAP_DIFF_LABELS[State.mapDiff] or "중급") .. T(" (클릭 순환)")
    elseif key == "mapMode" then
        local mo = MAP_MODE_OPTS[State.mapModeIdx] or MAP_MODE_OPTS[1]
        return T("로딩 모드: ") .. T(mo.name) .. T(" (클릭 순환)")
    elseif key == "mapLoad" then
        local mp = ALL_MAPS[State.mapIdx] or ALL_MAPS[4]
        return T("★ 선택한 맵 즉시 로딩: ") .. T(mp.name)
    elseif key == "dumpLog" then
        return T("진단 로그 덤프 (UE4SS.log 기록)")
    elseif key == "mMaxDown" then
        local curMax = (Ctx.MultiExpand and Ctx.MultiExpand.GetConfiguredMaxLobbyPlayers and Ctx.MultiExpand.GetConfiguredMaxLobbyPlayers()) or 4
        return T("[방관리] 최대 인원 감소 (-1) — 현재: %d인", curMax)
    elseif key == "mMaxUp" then
        local curMax = (Ctx.MultiExpand and Ctx.MultiExpand.GetConfiguredMaxLobbyPlayers and Ctx.MultiExpand.GetConfiguredMaxLobbyPlayers()) or 4
        return T("[방관리] 최대 인원 증가 (+1) — 현재: %d인", curMax)
    elseif key == "mGuestPerf" then
        local m = (Ctx.MultiExpand and Ctx.MultiExpand.GetGuestPerfMode and Ctx.MultiExpand.GetGuestPerfMode()) or 1
        local lbl = (m == 0 and "OFF") or (m == 1 and T("균형 (30Hz·75m)")) or T("최대 절약 (25Hz·55m)")
        return T("[최적화] 게스트 렉/통신 최적화: ") .. lbl
    elseif key == "mLowSpec" then
        local m = (Ctx.MultiExpand and Ctx.MultiExpand.GetLowSpecPerfMode and Ctx.MultiExpand.GetLowSpecPerfMode()) or 0
        local lbl = (m == 0 and T("OFF (원본)")) or (m == 1 and T("중간 (광원그림자/GI 끔)")) or T("최대 (초저사양·75%)")
        return T("[최적화] 로컬 저사양 경량 모드: ") .. lbl
    elseif key == "mBlockInStageJoin" then
        local on = (Ctx.MultiExpand and Ctx.MultiExpand.IsBlockInStageJoinEnabled and Ctx.MultiExpand.IsBlockInStageJoinEnabled()) == true
        return T("[방관리] 게임 중 난입 불가: ") .. (on and T("ON (거점만 허용)") or T("OFF (게임중 허용)"))
    elseif key == "mLockJoin" then
        local locked = Ctx.MultiExpand and Ctx.MultiExpand.IsLateJoinLocked and Ctx.MultiExpand.IsLateJoinLocked() or false
        return T("[방관리] 난입 일시잠금: ") .. (locked and T("ON (잠금됨)") or T("OFF (개방)"))
    elseif key == "mKickSel" then
        local guests = Ctx.MultiExpand and Ctx.MultiExpand.GetKickableGuests and Ctx.MultiExpand.GetKickableGuests() or {}
        if #guests == 0 then
            return T("[방관리] 강퇴 대상 선택: 접속 게스트 없음")
        end
        local idx = ((State.kickTargetIdx - 1) % #guests) + 1
        return T("[방관리] 강퇴 대상 (%d/%d): %s", idx, #guests, guests[idx].name)
    elseif key == "mKickDo" then
        local guests = Ctx.MultiExpand and Ctx.MultiExpand.GetKickableGuests and Ctx.MultiExpand.GetKickableGuests() or {}
        if #guests == 0 then return T("[방관리] 선택 게스트 강퇴 (대상 없음)") end
        local idx = ((State.kickTargetIdx - 1) % #guests) + 1
        return T("[방관리] 선택 게스트 강퇴 (Kick): ") .. guests[idx].name
    elseif key == "mBanDo" then
        local guests = Ctx.MultiExpand and Ctx.MultiExpand.GetKickableGuests and Ctx.MultiExpand.GetKickableGuests() or {}
        if #guests == 0 then return T("[방관리] 강퇴 + 재입장 차단 (대상 없음)") end
        local idx = ((State.kickTargetIdx - 1) % #guests) + 1
        return T("[방관리] 강퇴 + 재입장 차단 (Ban): ") .. guests[idx].name
    elseif key == "mBanClear" then
        local cnt = 0
        if Ctx.MultiExpand and Ctx.MultiExpand.GetBlacklistSummary then
            cnt = select(1, Ctx.MultiExpand.GetBlacklistSummary()) or 0
        end
        return T("[방관리] 재입장 차단 목록 초기화 (%d명)", cnt)
    elseif key == "mReopen" then
        return T("[멀티] 난입 로비 재개방 / 대기자 합류 (F3)")
    elseif key == "mResyncSel" then
        local guests = Ctx.MultiExpand and Ctx.MultiExpand.GetKickableGuests and Ctx.MultiExpand.GetKickableGuests() or {}
        if #guests == 0 then
            State.resyncTargetIdx = 0
            return T("[멀티] 맵 리프레시 대상: 접속 게스트 없음")
        end
        if State.resyncTargetIdx > #guests or State.resyncTargetIdx < 0 then
            State.resyncTargetIdx = 0
        end
        if State.resyncTargetIdx == 0 then
            return T("[멀티] 맵 리프레시 대상: 전체 (%d명)", #guests)
        end
        return T("[멀티] 맵 리프레시 대상 (%d/%d): %s", State.resyncTargetIdx, #guests, guests[State.resyncTargetIdx].name)
    elseif key == "mResync" then
        local guests = Ctx.MultiExpand and Ctx.MultiExpand.GetKickableGuests and Ctx.MultiExpand.GetKickableGuests() or {}
        if State.resyncTargetIdx > #guests or State.resyncTargetIdx < 0 then
            State.resyncTargetIdx = 0
        end
        if State.resyncTargetIdx >= 1 and guests[State.resyncTargetIdx] then
            return T("[멀티] 선택 게스트 맵 리프레시: %s", guests[State.resyncTargetIdx].name)
        end
        return T("[멀티] 게스트 맵·시드 재동기화 (전체 / F4)")
    elseif key == "mGather" then
        return T("[멀티] 전원 안전 소집 · 끼임 탈출 (F5)")
    elseif key == "mGiveLighter" then
        local giL = Ctx.GetGameInstance()
        if Ctx.IsMultiplayer(giL) then
            local guests = Ctx.MultiExpand and Ctx.MultiExpand.GetKickableGuests and Ctx.MultiExpand.GetKickableGuests() or {}
            if State.resyncTargetIdx > #guests or State.resyncTargetIdx < 0 then
                State.resyncTargetIdx = 0
            end
            if State.resyncTargetIdx >= 1 and guests[State.resyncTargetIdx] then
                return T("[멀티] 선택 게스트 라이터 지급: %s", guests[State.resyncTargetIdx].name)
            end
            return T("[멀티] 전원 라이터 지급 (마라톤/누락 복구)")
        end
        return T("[긴급] 라이터 지급 (누락 복구)")
    elseif key == "mKaguraChaos" then
        local on = (Ctx.KaguraChaos and Ctx.KaguraChaos.IsEnabled and Ctx.KaguraChaos.IsEnabled()) == true
        return T("[재미] 혼돈의 카구라 방울 모드: ") .. (on and T("ON (우클릭·마우스4/5)") or "OFF")
    elseif key == "mTitle" then
        return T("[멀티] EOS 방제 인원수 즉시 강제 갱신")
    elseif key == "mUnlock" then
        return T("[멀티] 전원 조작·충돌 복구 (호스트+게스트 / F7)")
    elseif key == "mSkipResult" then
        local rw = Ctx.MultiExpand and Ctx.MultiExpand.GetActiveResultWaitSummary and Ctx.MultiExpand.GetActiveResultWaitSummary() or nil
        if rw and rw.waitingForOthers and #(rw.unreadyNames or {}) > 0 then
            return T("[긴급] 결과창/대기 강제 넘기기 (F6) — 미확인 %d명", #rw.unreadyNames)
        end
        return T("[긴급] 결과창/스토리 대기 강제 넘기기 (F6)")
    elseif key == "mResultAuto" then
        local sec = (Ctx.MultiExpand and Ctx.MultiExpand.GetResultWaitAutoSkipSec and Ctx.MultiExpand.GetResultWaitAutoSkipSec()) or 30
        local lbl = (sec > 0) and T("%d초 후 자동 넘기기", sec) or T("OFF (F6 수동)")
        return T("[방관리] 결과창 잠수 자동 스킵: ") .. lbl
    elseif key == "close" then
        return T("관리자 창 닫기 (F1)")
    end
    return key
end

local function RefreshPanelUI()
    if not Panel or not Ctx.SafeIsValid(Panel.rootWidget) then return end
    if Ctx.SafeIsValid(Panel.headerText) then
        pcall(function()
            Panel.headerText:SetText(FText(T("SC2 관리자 모드 (F1 닫기) — 싱글 비리더보드 · 멀티 호스트 전용")))
        end)
    end
    for _, item in ipairs(Panel.buttons) do
        if Ctx.SafeIsValid(item.txt) then
            pcall(function() item.txt:SetText(FText(GetButtonLabel(item.key))) end)
        end
        if Ctx.SafeIsValid(item.btn) then
            local isOn = (item.key == "hudToggle" and HudEnabled)
                or (item.key == "mTooltips" and M.IsTooltipsEnabled())
                or (item.key == "mStageGimmick" and M.GetStageGimmickMode() > 0)
                or (item.key == "chatAutoTr" and ((Ctx.Config == nil) or (Ctx.Config.autoTranslateChat ~= 0)))
                or (item.key == "roomTitleTr" and ((Ctx.Config == nil) or (Ctx.Config.autoTranslateRoomTitle ~= 0)))
                or (item.key == "mLateJoinMode" and Ctx.MultiExpand and Ctx.MultiExpand.GetLateJoinSpawnMode and Ctx.MultiExpand.GetLateJoinSpawnMode() > 0)
                or (item.key == "mBlockInStageJoin" and Ctx.MultiExpand and Ctx.MultiExpand.IsBlockInStageJoinEnabled and Ctx.MultiExpand.IsBlockInStageJoinEnabled())
                or (item.key == "mLockJoin" and Ctx.MultiExpand and Ctx.MultiExpand.IsLateJoinLocked and Ctx.MultiExpand.IsLateJoinLocked())
                or (item.key == "mGuestPerf" and Ctx.MultiExpand and Ctx.MultiExpand.GetGuestPerfMode and Ctx.MultiExpand.GetGuestPerfMode() > 0)
                or (item.key == "mLowSpec" and Ctx.MultiExpand and Ctx.MultiExpand.GetLowSpecPerfMode and Ctx.MultiExpand.GetLowSpecPerfMode() > 0)
                or (item.key == "mResultAuto" and Ctx.MultiExpand and Ctx.MultiExpand.GetResultWaitAutoSkipSec and Ctx.MultiExpand.GetResultWaitAutoSkipSec() > 0)
                or (item.key == "mKaguraChaos" and Ctx.KaguraChaos and Ctx.KaguraChaos.IsEnabled and Ctx.KaguraChaos.IsEnabled())
            local isResultAlert = ((item.key == "mSkipResult") and Ctx.MultiExpand and Ctx.MultiExpand.GetActiveResultWaitSummary
                and Ctx.MultiExpand.GetActiveResultWaitSummary().active)
                or ((item.key == "mVerMismatch") and Ctx.MultiExpand and Ctx.MultiExpand.IsVersionMismatchAllowed
                and Ctx.MultiExpand.IsVersionMismatchAllowed())
            local bg = isResultAlert
                and { R = 0.62, G = 0.34, B = 0.08, A = 0.96 }
                or isOn
                and { R = 0.14, G = 0.45, B = 0.24, A = 0.92 }
                or (item.key == "mapLoad" or item.key == "mSkipResult" or item.key == "modLang")
                and { R = 0.16, G = 0.30, B = 0.48, A = 0.92 }
                or (item.key == "close" or item.key == "mKickDo" or item.key == "mBanDo")
                and { R = 0.42, G = 0.14, B = 0.14, A = 0.92 }
                or  { R = 0.15, G = 0.17, B = 0.22, A = 0.92 }
            pcall(function() item.btn:SetBackgroundColor(bg) end)
        end
    end
    if Ctx.SafeIsValid(Panel.infoText) then
        pcall(function() Panel.infoText:SetText(FText(BuildTelemetryText())) end)
    end
end

local function ExecuteAdminAction(key)
    local gi = Ctx.GetGameInstance()
    if key == "close" then
        M.ClosePanel()
        return
    end
    local allowed, reason = M.CheckAdminEligibility(gi)
    if not allowed then
        M.ClosePanel()
        Ctx.Notify(reason, 0)
        return
    end

    if key == "modLang" then
        if Ctx.Config then
            local nextL = ((math.floor(tonumber(Ctx.Config.modLanguage) or 0)) + 1) % 6
            Ctx.Config.modLanguage = nextL
            if type(Ctx.SaveConfig) == "function" then pcall(Ctx.SaveConfig) end
            if type(Ctx.OnModLanguageChanged) == "function" then pcall(Ctx.OnModLanguageChanged) end
            local lbl = (Ctx.GetLanguageLabel) and Ctx.GetLanguageLabel(nextL) or tostring(nextL)
            Ctx.Notify(T("모드 언어: %s", lbl), 0)
        end
    elseif key == "roomTitleTr" then
        if Ctx.Config then
            Ctx.Config.autoTranslateRoomTitle = (Ctx.Config.autoTranslateRoomTitle == 0) and 1 or 0
            if type(Ctx.SaveConfig) == "function" then pcall(Ctx.SaveConfig) end
            if Ctx.MultiExpand and Ctx.MultiExpand.OnRoomTitleTranslateSettingChanged then
                pcall(Ctx.MultiExpand.OnRoomTitleTranslateSettingChanged)
            end
            Ctx.Notify(T("방제 자동번역: %s", Ctx.Config.autoTranslateRoomTitle ~= 0 and "ON" or "OFF"), 0)
        end
    elseif key == "mLateJoinMode" then
        if Ctx.MultiExpand and Ctx.MultiExpand.CycleLateJoinSpawnMode then
            local m = Ctx.MultiExpand.CycleLateJoinSpawnMode()
            local lbl = Ctx.MultiExpand.GetLateJoinSpawnModeLabel and Ctx.MultiExpand.GetLateJoinSpawnModeLabel(m) or tostring(m)
            Ctx.Notify(T("중도 난입 모드: ") .. lbl, 0)
        end
    elseif key == "mVerMismatch" then
        if Ctx.MultiExpand and Ctx.MultiExpand.ToggleAllowVersionMismatch then
            Ctx.MultiExpand.ToggleAllowVersionMismatch()
        end
    elseif key == "mStageGimmick" then
        local msg = M.CycleStageGimmickMode(gi)
        local isNorm = Ctx.StageGimmick and Ctx.StageGimmick.IsNormalTarget and Ctx.StageGimmick.IsNormalTarget(gi)
        if isNorm then
            Ctx.Notify(T("일반 스테이지 기믹 — ") .. tostring(msg) .. T(" (상세: 스테이지 선택 [스테이지 기믹] 탭)"), 0)
        else
            Ctx.Notify(T("커스텀 스테이지 기믹 — ") .. tostring(msg) .. T(" (상세: 커스텀 [스테이지 기믹] 탭)"), 0)
        end
    elseif key == "mTooltips" then
        local on = M.ToggleTooltips()
        Ctx.Notify(T("주기적 툴팁 알림: ") .. (on and "ON" or "OFF"), 0)
    elseif key == "hudToggle" then
        M.ToggleLiveStatusHud()
    elseif key == "mAllLobbyScan" then
        local ok = Ctx.MultiExpand and Ctx.MultiExpand.RequestAllLobbiesRefresh and Ctx.MultiExpand.RequestAllLobbiesRefresh()
        if ok then
            Ctx.Notify(T("전체 멀티 방·인원 조회 시작 (대기 + 플레이중 + 비공개)..."), 0)
        else
            Ctx.Notify(T("EOS 로그인 후 또는 게임 재시작(SC2_LobbyNative v113) 후 전체 방 조회가 가능합니다."), 0)
        end
    elseif key == "chatAutoTr" then
        if Ctx.Config then
            Ctx.Config.autoTranslateChat = (Ctx.Config.autoTranslateChat == 0) and 1 or 0
            if type(Ctx.SaveConfig) == "function" then pcall(Ctx.SaveConfig) end
            Ctx.Notify(T("외국어 채팅 자동번역: %s", Ctx.Config.autoTranslateChat ~= 0 and "ON" or "OFF"), 0)
        end
    elseif key == "mapPrev" then
        State.mapIdx = ((State.mapIdx - 2) % #ALL_MAPS) + 1
    elseif key == "mapNext" then
        State.mapIdx = (State.mapIdx % #ALL_MAPS) + 1
    elseif key == "mapDiff" then
        State.mapDiff = (State.mapDiff + 1) % 4
    elseif key == "mapMode" then
        State.mapModeIdx = (State.mapModeIdx % #MAP_MODE_OPTS) + 1
    elseif key == "mapLoad" then
        LoadSelectedAdminMap(gi)
        return
    elseif key == "dumpLog" then
        DumpDiagnosticsToLog(gi)
        Ctx.Notify(T("진단 로그를 UE4SS.log에 기록했습니다."), 0)
    elseif key == "mMaxDown" or key == "mMaxUp" then
        if Ctx.MultiExpand and Ctx.MultiExpand.GetConfiguredMaxLobbyPlayers and Ctx.MultiExpand.SetConfiguredMaxLobbyPlayers then
            local curMax = Ctx.MultiExpand.GetConfiguredMaxLobbyPlayers()
            local delta = (key == "mMaxUp") and 1 or -1
            local target = curMax + delta
            if target < 2 then target = 2 elseif target > 64 then target = 64 end
            local appliedMax, liveOk, curMem = Ctx.MultiExpand.SetConfiguredMaxLobbyPlayers(target, true)
            if liveOk then
                if curMem > appliedMax then
                    Ctx.Notify(T("방 최대 인원: %d인 (현재 %d명 접속 중 — 인원 감소/다음 방 반영)", appliedMax, curMem), 0)
                else
                    Ctx.Notify(T("방 최대 인원 즉시 변경: %d인 (EOS 방·방제 즉시 갱신)", appliedMax), 0)
                end
            else
                Ctx.Notify(T("방 최대 인원 설정 저장: %d인 (방 생성/재개방 시 적용)", appliedMax), 0)
            end
        end
    elseif key == "mGuestPerf" then
        if Ctx.Config then
            local nextM = ((tonumber(Ctx.Config.guestPerfMode) or 1) + 1) % 3
            Ctx.Config.guestPerfMode = nextM
            if Ctx.SaveConfig then pcall(Ctx.SaveConfig) end
            if Ctx.MultiExpand then
                if Ctx.MultiExpand.OptimizeMultiplayerNetBandwidth then Ctx.MultiExpand.OptimizeMultiplayerNetBandwidth(true) end
                if Ctx.MultiExpand.OptimizeStageActorReplication then Ctx.MultiExpand.OptimizeStageActorReplication(true) end
            end
            local lbl = (nextM == 0 and T("OFF (바닐라)")) or (nextM == 1 and T("균형 (30Hz·75m·100KB/s)")) or T("최대 절약 (25Hz·55m·저사양 게스트용)")
            Ctx.Notify(T("게스트 렉/통신 최적화: ") .. lbl, 0)
        end
    elseif key == "mLowSpec" then
        if Ctx.Config then
            local nextM = ((tonumber(Ctx.Config.lowSpecPerfMode) or 0) + 1) % 3
            Ctx.Config.lowSpecPerfMode = nextM
            if Ctx.SaveConfig then pcall(Ctx.SaveConfig) end
            if Ctx.MultiExpand and Ctx.MultiExpand.ApplyLocalLowSpecPerfMode then
                Ctx.MultiExpand.ApplyLocalLowSpecPerfMode(true)
            end
            local lbl = (nextM == 0 and T("OFF (원본 화질 복원)")) or (nextM == 1 and T("중간 절약 (타인 광원그림자/GI 끔)")) or T("최대 절약 (초저사양·75% 스케일)")
            Ctx.Notify(T("로컬 저사양 경량 모드: ") .. lbl, 0)
        end
    elseif key == "mBlockInStageJoin" then
        if Ctx.MultiExpand and Ctx.MultiExpand.ToggleBlockInStageJoin then
            Ctx.MultiExpand.ToggleBlockInStageJoin()
        end
    elseif key == "mLockJoin" then
        if Ctx.MultiExpand and Ctx.MultiExpand.ToggleLateJoinLock then
            Ctx.MultiExpand.ToggleLateJoinLock()
        end
    elseif key == "mKickSel" then
        local guests = Ctx.MultiExpand and Ctx.MultiExpand.GetKickableGuests and Ctx.MultiExpand.GetKickableGuests() or {}
        if #guests > 0 then
            State.kickTargetIdx = (State.kickTargetIdx % #guests) + 1
        end
    elseif key == "mKickDo" or key == "mBanDo" then
        local guests = Ctx.MultiExpand and Ctx.MultiExpand.GetKickableGuests and Ctx.MultiExpand.GetKickableGuests() or {}
        if #guests == 0 then
            Ctx.Notify(T("현재 강퇴할 접속 게스트가 없습니다."), 0)
        else
            local idx = ((State.kickTargetIdx - 1) % #guests) + 1
            local target = guests[idx]
            if target and Ctx.MultiExpand and Ctx.MultiExpand.HostKickGuest then
                Ctx.MultiExpand.HostKickGuest(target.pc, nil, key == "mBanDo")
                State.kickTargetIdx = 1
            end
        end
    elseif key == "mBanClear" then
        if Ctx.MultiExpand and Ctx.MultiExpand.ClearSessionBlacklist then
            Ctx.MultiExpand.ClearSessionBlacklist()
        end
    elseif key == "mReopen" then
        if Ctx.MultiExpand and Ctx.MultiExpand.HostManualReopenOrPulseLobby then
            Ctx.MultiExpand.HostManualReopenOrPulseLobby()
        end
    elseif key == "mResyncSel" then
        local guests = Ctx.MultiExpand and Ctx.MultiExpand.GetKickableGuests and Ctx.MultiExpand.GetKickableGuests() or {}
        if #guests == 0 then
            State.resyncTargetIdx = 0
        else
            State.resyncTargetIdx = (State.resyncTargetIdx + 1) % (#guests + 1)
        end
    elseif key == "mResync" then
        if Ctx.MultiExpand and Ctx.MultiExpand.HostForceResyncVoidGuests then
            local guests = Ctx.MultiExpand.GetKickableGuests and Ctx.MultiExpand.GetKickableGuests() or {}
            if State.resyncTargetIdx > #guests or State.resyncTargetIdx < 0 then
                State.resyncTargetIdx = 0
            end
            if State.resyncTargetIdx >= 1 and guests[State.resyncTargetIdx] then
                Ctx.MultiExpand.HostForceResyncVoidGuests(guests[State.resyncTargetIdx].pc)
            else
                Ctx.MultiExpand.HostForceResyncVoidGuests()
            end
        end
    elseif key == "mGather" then
        if Ctx.MultiExpand and Ctx.MultiExpand.HostGatherAndUnstuckAll then
            Ctx.MultiExpand.HostGatherAndUnstuckAll()
        end
    elseif key == "mGiveLighter" then
        if Ctx.MultiExpand and Ctx.MultiExpand.HostGiveLighter then
            if Ctx.IsMultiplayer(gi) then
                local guests = Ctx.MultiExpand.GetKickableGuests and Ctx.MultiExpand.GetKickableGuests() or {}
                if State.resyncTargetIdx > #guests or State.resyncTargetIdx < 0 then
                    State.resyncTargetIdx = 0
                end
                if State.resyncTargetIdx >= 1 and guests[State.resyncTargetIdx] then
                    Ctx.MultiExpand.HostGiveLighter(guests[State.resyncTargetIdx].pc)
                else
                    Ctx.MultiExpand.HostGiveLighter(nil)
                end
            else
                Ctx.MultiExpand.HostGiveLighter(nil)
            end
        end
    elseif key == "mKaguraChaos" then
        if Ctx.KaguraChaos and Ctx.KaguraChaos.ToggleMode then
            Ctx.KaguraChaos.ToggleMode()
        end
    elseif key == "mTitle" then
        local ok = Ctx.MultiExpand and Ctx.MultiExpand.ForceSyncRoomTitleNow and Ctx.MultiExpand.ForceSyncRoomTitleNow()
        Ctx.Notify(T(ok and "EOS 방제 인원수 즉시 갱신 완료" or "현재 열린 호스트 EOS 로비가 없습니다."), 0)
    elseif key == "mUnlock" then
        if Ctx.MultiExpand then
            if Ctx.MultiExpand.LocalForcePlayableRecovery then
                Ctx.MultiExpand.LocalForcePlayableRecovery(true)
            end
            local n = Ctx.MultiExpand.UnlockAllRemotePlayability and Ctx.MultiExpand.UnlockAllRemotePlayability() or 0
            Ctx.Notify(T("호스트 + 게스트(%d명) 조작·충돌 복구 완료", n), 0)
        end
    elseif key == "mSkipResult" then
        M.ClosePanel()
        if Ctx.MultiExpand and Ctx.MultiExpand.HostForceReleaseResultWait then
            Ctx.MultiExpand.HostForceReleaseResultWait(false)
        end
        return
    elseif key == "mResultAuto" then
        if Ctx.MultiExpand and Ctx.MultiExpand.CycleResultWaitAutoSkipSec then
            local sec = Ctx.MultiExpand.CycleResultWaitAutoSkipSec()
            local lbl = (sec > 0) and T("%d초 후 자동 넘기기", sec) or T("OFF (F6 수동)")
            Ctx.Notify(T("결과창 잠수 자동 스킵: ") .. lbl, 0)
        end
    end
    RefreshPanelUI()
end

-- =============================================================================
-- 6. Native UMG Standalone Admin Overlay Construction (Zero Pak, UE 5.8.3 Safe!)
-- =============================================================================
local function FindLoadedKoreanFontTextBlock()
    local list = FindAllOf("TextBlock")
    if type(list) == "table" then
        for _, tb in ipairs(list) do
            if Ctx.SafeIsValid(tb) then
                local hasFont = false
                pcall(function()
                    if tb.Font and Ctx.SafeIsValid(tb.Font.FontObject) then
                        hasFont = true
                    end
                end)
                if hasFont then return tb end
            end
        end
    end
    return nil
end

local function ConstructObj(clsPath, outer)
    local cls = StaticFindObject(clsPath)
    if not Ctx.SafeIsValid(cls) then return nil end
    local obj = nil
    pcall(function() obj = StaticConstructObject(cls, outer) end)
    if Ctx.SafeIsValid(obj) then return obj end
    return nil
end

local function DestroyPanelWidget()
    if Panel and Ctx.SafeIsValid(Panel.rootWidget) then
        pcall(function() Panel.rootWidget:RemoveFromParent() end)
    end
    Panel = nil
end

local function BuildAdminOverlay(pc)
    DestroyPanelWidget()
    local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local uwCls = StaticFindObject("/Script/UMG.UserWidget")
    if not Ctx.SafeIsValid(wbl) or not Ctx.SafeIsValid(uwCls) or not Ctx.SafeIsValid(pc) then
        return nil
    end
    local uw = nil
    pcall(function() uw = wbl:Create(pc, uwCls, pc) end)
    if not Ctx.SafeIsValid(uw) then return nil end

    local wt = nil
    pcall(function() wt = uw.WidgetTree end)
    if not Ctx.SafeIsValid(wt) then
        wt = ConstructObj("/Script/UMG.WidgetTree", uw)
        if Ctx.SafeIsValid(wt) then
            pcall(function() uw.WidgetTree = wt end)
        end
    end
    if not Ctx.SafeIsValid(wt) then return nil end

    local rootCanvas = ConstructObj("/Script/UMG.CanvasPanel", wt)
    if not Ctx.SafeIsValid(rootCanvas) then return nil end
    pcall(function() wt.RootWidget = rootCanvas end)

    local refTb = FindLoadedKoreanFontTextBlock()

    local function styleText(tb, str, size, r, g, b)
        if not Ctx.SafeIsValid(tb) then return end
        pcall(function()
            if Ctx.SafeIsValid(refTb) then
                tb:SetFont(refTb.Font)
                pcall(function()
                    tb.Font.Size = size
                    tb:SetFont(tb.Font)
                end)
            end
            tb:SetColorAndOpacity({
                SpecifiedColor = { R = r or 1.0, G = g or 1.0, B = b or 1.0, A = 1.0 },
                ColorUseRule = 0,
            })
            tb:SetJustification(0)
            tb:SetAutoWrapText(true)
            tb:SetText(FText(str))
        end)
    end

    local function placeCanvas(child, left, top, width, height)
        local slot = rootCanvas:AddChildToCanvas(child)
        if Ctx.SafeIsValid(slot) then
            pcall(function()
                slot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
                slot:SetAlignment({ X = 0.0, Y = 0.0 })
                slot:SetOffsets({ Left = left, Top = top, Right = width, Bottom = height })
            end)
        end
        return slot
    end

    -- Semi-transparent dark backdrop panel (1260 x 760 centered)
    local bg = ConstructObj("/Script/UMG.Border", wt)
    if Ctx.SafeIsValid(bg) then
        pcall(function() bg:SetBrushColor({ R = 0.04, G = 0.05, B = 0.08, A = 0.88 }) end)
        placeCanvas(bg, -630.0, -380.0, 1260.0, 760.0)
    end

    -- Header bar
    local hdr = ConstructObj("/Script/UMG.TextBlock", wt)
    if Ctx.SafeIsValid(hdr) then
        styleText(hdr, T("SC2 관리자 모드 (F1 닫기) — 싱글 비리더보드 · 멀티 호스트 전용"), 20.0, 0.95, 0.85, 0.45)
        placeCanvas(hdr, -605.0, -365.0, 1210.0, 36.0)
    end

    -- Left ScrollBox with clickable admin action buttons
    local sb = ConstructObj("/Script/UMG.ScrollBox", wt)
    local vb = ConstructObj("/Script/UMG.VerticalBox", wt)
    if not Ctx.SafeIsValid(sb) or not Ctx.SafeIsValid(vb) then return nil end
    sb:AddChild(vb)
    placeCanvas(sb, -605.0, -320.0, 560.0, 680.0)

    local gi = Ctx.GetGameInstance()
    local isMulti = Ctx.IsMultiplayer(gi)

    local buttonKeys = {
        "mSkipResult",
        "modLang",
        "roomTitleTr",
        "chatAutoTr",
        "hudToggle",
        "mAllLobbyScan",
        "mTooltips",
        "mStageGimmick",
        "mKaguraChaos",
        "mLateJoinMode",
        "mVerMismatch",
        "mapPrev", "mapNext", "mapDiff", "mapMode", "mapLoad",
        "mMaxDown", "mMaxUp",
        "mGuestPerf", "mLowSpec",
    }
    if isMulti then
        local multiKeys = { "mResultAuto", "mBlockInStageJoin", "mLockJoin", "mKickSel", "mKickDo", "mBanDo", "mBanClear", "mReopen", "mResyncSel", "mResync", "mGiveLighter", "mGather", "mTitle", "mUnlock" }
        for _, mk in ipairs(multiKeys) do buttonKeys[#buttonKeys + 1] = mk end
    else
        buttonKeys[#buttonKeys + 1] = "mGiveLighter"
    end
    buttonKeys[#buttonKeys + 1] = "dumpLog"
    buttonKeys[#buttonKeys + 1] = "close"

    local buttons = {}
    for _, key in ipairs(buttonKeys) do
        local btn = ConstructObj("/Script/UMG.Button", wt)
        local txt = ConstructObj("/Script/UMG.TextBlock", wt)
        if Ctx.SafeIsValid(btn) and Ctx.SafeIsValid(txt) then
            styleText(txt, GetButtonLabel(key), 15.0, 0.96, 0.96, 0.98)
            local bslot = btn:AddChild(txt)
            if Ctx.SafeIsValid(bslot) then
                pcall(function()
                    bslot:SetHorizontalAlignment(1) -- HAlign_Left
                    bslot:SetVerticalAlignment(2)   -- VAlign_Center
                    bslot:SetPadding({ Left = 10.0, Top = 5.0, Right = 10.0, Bottom = 5.0 })
                end)
            end
            local vslot = vb:AddChildToVerticalBox(btn)
            if Ctx.SafeIsValid(vslot) then
                pcall(function()
                    vslot:SetHorizontalAlignment(0) -- HAlign_Fill
                    vslot:SetPadding({ Left = 2.0, Top = 3.0, Right = 8.0, Bottom = 3.0 })
                end)
            end
            buttons[#buttons + 1] = { btn = btn, txt = txt, key = key, wasPressed = false }
        end
    end

    -- Right live diagnostic panel
    local infoBg = ConstructObj("/Script/UMG.Border", wt)
    if Ctx.SafeIsValid(infoBg) then
        pcall(function() infoBg:SetBrushColor({ R = 0.08, G = 0.10, B = 0.14, A = 0.90 }) end)
        placeCanvas(infoBg, -25.0, -320.0, 630.0, 680.0)
    end
    local infoSb = ConstructObj("/Script/UMG.ScrollBox", wt)
    local infoTxt = ConstructObj("/Script/UMG.TextBlock", wt)
    if Ctx.SafeIsValid(infoSb) and Ctx.SafeIsValid(infoTxt) then
        styleText(infoTxt, BuildTelemetryText(), 15.0, 0.88, 0.94, 1.0)
        infoSb:AddChild(infoTxt)
        placeCanvas(infoSb, -12.0, -308.0, 604.0, 656.0)
    end

    Panel = {
        rootWidget = uw,
        headerText = hdr,
        buttons = buttons,
        infoText = infoTxt,
    }
    return Panel
end

-- =============================================================================
-- 6b. Lightweight Non-Blocking Read-Only Live HUD (F2) — Waiting Room + Caltas!
-- Works for BOTH Host and Guests in Base & Stage (100% read-only, HitTestInvisible).
-- =============================================================================
local function IsHudObscuredByMenu(curLvl)
    if PanelOpen then return true end
    local lvl = tonumber(curLvl) or 0
    local menus
    if lvl >= 4 then
        -- Inside playable stages, Base/Lobby widgets do not exist; check stage-only overlays (skipping Result widgets unless Goal active)
        local isGoal = false
        local gs = Ctx.GetGameState()
        if Ctx.SafeIsValid(gs) then
            pcall(function() isGoal = (gs.IsGoal == true) end)
        end
        menus = isGoal
            and { "Widget_GoalResult_C", "Widget_Marason_Result_C", "Widget_Marason_Result_Dead_C", "Widget_CaltaSetting_Optional_C" }
            or  { "Widget_CaltaSetting_Optional_C" }
    else
        menus = {
            "SC2LobbyWidget", "Widget_LevelSelect_C", "Widget_CustomGame_C",
            "Widget_CaltaSetting_C", "Widget_CaltaSetting_Optional_C",
            "Widget_GoalResult_C", "Widget_Marason_Result_C", "Widget_Marason_Result_Dead_C",
        }
    end
    for _, clsName in ipairs(menus) do
        local w = FindFirstOf(clsName)
        if Ctx.SafeIsValid(w) then
            local vis = false
            pcall(function() vis = w:IsInViewport() == true end)
            if vis then return true end
        end
    end
    return false
end

local function DestroyLiveHudWidget()
    if Hud and Ctx.SafeIsValid(Hud.rootWidget) then
        pcall(function() Hud.rootWidget:RemoveFromParent() end)
    end
    Hud = nil
end

local function BuildLiveHudText()
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) then return T("대기 중..."), "" end
    local snap = (Ctx.MultiExpand and Ctx.MultiExpand.GetWaitingRoomSnapshot)
        and Ctx.MultiExpand.GetWaitingRoomSnapshot()
        or nil
    if not snap then return T("멀티 현황"), T("데이터 없음") end

    local waitCnt = tonumber(snap.waitingCount) or 0
    local srvCnt = tonumber(snap.serverPlayerCount) or 1
    local eosCnt = tonumber(snap.eosMemberCount) or 0
    local maxP = tonumber(snap.maxLobbyPlayers) or 4
    local title = (waitCnt > 0)
        and T("★ 대기실 %d명 대기 중!  (F2 숨김 / F3 합류)", waitCnt)
        or (snap.isInStage and T("생존·진행·카루타·인벤 현황 — %s  (F2 숨김)", tostring(snap.stageName or T("스테이지")))
        or  T("멀티 대기실 · 생존 · 카루타 · 인벤 현황  (F2 숨김)"))

    local lines = {}
    if snap.isInStage then
        local tSec = math.max(0, math.floor(tonumber(snap.stageTimer) or 0))
        local timeStr = string.format("%02d:%02d", math.floor(tSec / 60), tSec % 60)
        local colM = tonumber(snap.stageCollectedMagatamas) or 0
        local totM = tonumber(snap.stageTotalMagatamas) or 0
        local magStr = (totM > 0)
            and T("%d/%d (남음 %d)", colM, totM, math.max(0, totM - colM))
            or  T("%d개", colM)
        local pTot = #(snap.players or {})
        lines[#lines + 1] = T("[진행] 곡옥 %s  |  시간 %s  |  생존 %d/%d명",
            magStr, timeStr, tonumber(snap.aliveCount) or 0, math.max(1, pTot))
    end

    if snap.isMulti or snap.inLobby then
        local lobbyTag = snap.lateJoinLocked and T("난입 잠금")
            or (snap.lobbyFullClosed and T("만석·자동숨김")
            or ((snap.lobbyState == "open" or snap.isWaiting) and T("목록 개방 중")
            or (snap.inLobby and T("진행중(비공개)") or T("로비 없음"))))
        if snap.roomTitle and snap.roomTitle ~= "-" then
            lines[#lines + 1] = T("방제: %s  [%s]", tostring(snap.roomTitle), lobbyTag)
        else
            lines[#lines + 1] = T("로비 상태: %s", lobbyTag)
        end
        local lockTag = snap.lateJoinLocked and T("잠금") or (snap.lobbyFullClosed and T("만석차단") or T("개방"))
        local ljModeTag = (Ctx.MultiExpand and Ctx.MultiExpand.GetLateJoinSpawnMode and Ctx.MultiExpand.GetLateJoinSpawnMode() > 0)
            and (T("  |  중도난입: ") .. tostring(Ctx.MultiExpand.GetLateJoinSpawnModeLabel()))
            or ""
        lines[#lines + 1] = T("대기실: %d명  |  인게임: %d명  |  EOS: %d/%d명  |  난입: %s%s",
            waitCnt, srvCnt, eosCnt, maxP, lockTag, ljModeTag)
        if snap.allowVersionMismatch or ((tonumber(snap.versionMismatchCount) or 0) > 0) then
            lines[#lines + 1] = T(">> [경고] 다른 버전 입장 허용 중 (불일치 %d회 · 동기화 오류 주의)",
                tonumber(snap.versionMismatchCount) or 0)
        end
        if waitCnt > 0 and not snap.lateJoinLocked then
            lines[#lines + 1] = T(">> 신규 대기자 %d명 합류 대기 중 (F3 즉시 합류)", waitCnt)
        end
        if Ctx.MultiExpand and Ctx.MultiExpand.GetActiveResultWaitSummary then
            local rw = Ctx.MultiExpand.GetActiveResultWaitSummary()
            if rw.waitingForOthers and #(rw.unreadyNames or {}) > 0 then
                lines[#lines + 1] = T(">> 결과창 미확인: %s (F6 강제넘기기)", table.concat(rw.unreadyNames, ", "))
            end
        end
    else
        lines[#lines + 1] = T("싱글플레이 (생존 · 카루타 · 인벤토리)")
    end

    if Ctx.MultiExpand and Ctx.MultiExpand.GetPublicLobbySummary then
        local pub = Ctx.MultiExpand.GetPublicLobbySummary()
        if pub and pub.hasData then
            local mins = math.floor((pub.ageSec or 0) / 60)
            local ageStr = (mins <= 0) and T("방금") or T("%d분 전", mins)
            if pub.isAllModes then
                lines[#lines + 1] = T("전체 멀티(%s): %d방 · %d명 (공개대기 %d방·%d명 | 플레이중 %d방·%d명 | 비공개 %d방·%d명)",
                    ageStr, pub.totalRooms or 0, pub.totalPlayers or 0,
                    pub.pubWaitRooms or 0, pub.pubWaitPlayers or 0,
                    pub.pubPlayRooms or 0, pub.pubPlayPlayers or 0,
                    pub.privateRooms or 0, pub.privatePlayers or 0)
            else
                lines[#lines + 1] = T("공개 로비(%s): %d개 방 · 총 %d명 (입장가능 %d개)",
                    ageStr, pub.roomCount or 0, pub.totalPlayers or 0, pub.openRooms or 0)
            end
        end
    end

    local players = snap.players or {}
    lines[#lines + 1] = T("--- 플레이어 생존 · 카루타 · 인벤토리 (%d명) ---", #players)
    if #players == 0 then
        lines[#lines + 1] = T("플레이어 정보 대기 중...")
    else
        for idx, p in ipairs(players) do
            if idx <= 16 then
                local tag = p.isHost and T("[호스트] ") or (p.isLocal and T("[나] ") or "")
                if snap.isInStage then
                    local distTxt = (p.distM ~= nil) and string.format("·%dm", p.distM) or ""
                    lines[#lines + 1] = T("%d. %s%s [%s%s] 촛불%d 곡옥%d | %s",
                        idx, tag, p.name, tostring(p.statusTag or T("생존")), distTxt,
                        tonumber(p.life) or 0, tonumber(p.magatamas) or 0, tostring(p.caltaSummary))
                else
                    local cntTag = (p.slots and p.slots > 0)
                        and string.format("(%d/%d)", #(p.caltas or {}), p.slots)
                        or string.format("(%d)", #(p.caltas or {}))
                    lines[#lines + 1] = string.format("%d. %s%s %s: %s",
                        idx, tag, p.name, cntTag, tostring(p.caltaSummary))
                end
                if (snap.isInStage or p.hasInvItems) and p.invSummary and p.invSummary ~= "" then
                    lines[#lines + 1] = T("   인벤: %s", tostring(p.invSummary))
                end
            end
        end
    end

    if Ctx.MultiExpand and Ctx.MultiExpand.GetRecentTranslatedChats then
        local chats = Ctx.MultiExpand.GetRecentTranslatedChats(90.0)
        if chats and #chats > 0 then
            lines[#lines + 1] = T("--- 최근 채팅 번역 ---")
            for i = math.max(1, #chats - 3), #chats do
                local c = chats[i]
                lines[#lines + 1] = string.format("%s: %s (%s)", c.speaker, c.ko, c.origShort or c.orig)
            end
        end
    end
    return title, table.concat(lines, "\n"), waitCnt > 0
end

local function EnsureLiveHudBuilt()
    if Hud and Ctx.SafeIsValid(Hud.rootWidget) and Hud.rootWidget:IsInViewport() == true then
        return true
    end
    DestroyLiveHudWidget()
    local pc = GetLocalPC()
    if not Ctx.SafeIsValid(pc) then return false end
    local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local uwCls = StaticFindObject("/Script/UMG.UserWidget")
    if not Ctx.SafeIsValid(wbl) or not Ctx.SafeIsValid(uwCls) then return false end
    local uw = nil
    pcall(function() uw = wbl:Create(pc, uwCls, pc) end)
    if not Ctx.SafeIsValid(uw) then return false end

    local wt = nil
    pcall(function() wt = uw.WidgetTree end)
    if not Ctx.SafeIsValid(wt) then
        wt = ConstructObj("/Script/UMG.WidgetTree", uw)
        if Ctx.SafeIsValid(wt) then pcall(function() uw.WidgetTree = wt end) end
    end
    if not Ctx.SafeIsValid(wt) then return false end

    local rootCanvas = ConstructObj("/Script/UMG.CanvasPanel", wt)
    if not Ctx.SafeIsValid(rootCanvas) then return false end
    pcall(function()
        wt.RootWidget = rootCanvas
        rootCanvas:SetVisibility(3) -- HitTestInvisible (never blocks clicks!)
    end)

    local refTb = FindLoadedKoreanFontTextBlock()
    local function styleHudText(tb, str, size, r, g, b)
        if not Ctx.SafeIsValid(tb) then return end
        pcall(function()
            if Ctx.SafeIsValid(refTb) then
                tb:SetFont(refTb.Font)
                pcall(function()
                    tb.Font.Size = size
                    tb:SetFont(tb.Font)
                end)
            end
            tb:SetColorAndOpacity({
                SpecifiedColor = { R = r or 1.0, G = g or 1.0, B = b or 1.0, A = 1.0 },
                ColorUseRule = 0,
            })
            tb:SetJustification(0)
            tb:SetAutoWrapText(true)
            tb:SetVisibility(3) -- HitTestInvisible
            tb:SetText(FText(str))
        end)
    end

    local sizeBox = ConstructObj("/Script/UMG.SizeBox", wt)
    local border = ConstructObj("/Script/UMG.Border", wt)
    local vb = ConstructObj("/Script/UMG.VerticalBox", wt)
    local titleTxt = ConstructObj("/Script/UMG.TextBlock", wt)
    local bodyTxt = ConstructObj("/Script/UMG.TextBlock", wt)
    if not Ctx.SafeIsValid(border) or not Ctx.SafeIsValid(vb) or not Ctx.SafeIsValid(titleTxt) or not Ctx.SafeIsValid(bodyTxt) then
        return false
    end

    pcall(function()
        border:SetBrushColor({ R = 0.03, G = 0.04, B = 0.07, A = 0.78 })
        border:SetPadding({ Left = 12.0, Top = 8.0, Right = 12.0, Bottom = 10.0 })
        border:SetVisibility(3) -- HitTestInvisible
        vb:SetVisibility(3)
    end)
    styleHudText(titleTxt, T("멀티 대기실 · 카루타 현황 (F2 숨김)"), 14.0, 0.98, 0.86, 0.42)
    styleHudText(bodyTxt, "", 12.5, 0.90, 0.95, 1.0)

    local s1 = vb:AddChildToVerticalBox(titleTxt)
    if Ctx.SafeIsValid(s1) then
        pcall(function() s1:SetPadding({ Left = 0.0, Top = 0.0, Right = 0.0, Bottom = 4.0 }) end)
    end
    vb:AddChildToVerticalBox(bodyTxt)
    border:AddChild(vb)

    local canvasChild = border
    if Ctx.SafeIsValid(sizeBox) then
        pcall(function()
            sizeBox:SetWidthOverride(660.0)
            sizeBox:SetMaxDesiredHeight(760.0)
            sizeBox:SetVisibility(3)
            sizeBox:AddChild(border)
        end)
        canvasChild = sizeBox
    end

    local slot = rootCanvas:AddChildToCanvas(canvasChild)
    if Ctx.SafeIsValid(slot) then
        pcall(function()
            slot:SetAnchors({ Minimum = { X = 1.0, Y = 0.0 }, Maximum = { X = 1.0, Y = 0.0 } })
            slot:SetAlignment({ X = 1.0, Y = 0.0 })
            slot:SetOffsets({ Left = -18.0, Top = 18.0, Right = 660.0, Bottom = 0.0 })
            slot:SetAutoSize(true)
        end)
    end

    pcall(function()
        uw:SetVisibility(3) -- HitTestInvisible
        uw:AddToViewport(30)
    end)

    Hud = {
        rootWidget = uw,
        border = border,
        titleTxt = titleTxt,
        bodyTxt = bodyTxt,
    }
    return true
end

local function RefreshLiveHud()
    if not HudEnabled then
        if Hud then DestroyLiveHudWidget() end
        return
    end
    local gi = Ctx.GetGameInstance()
    local curLvl = Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or 0) or 0
    if curLvl == Ctx.LEVEL_TITLE or IsHudObscuredByMenu(curLvl) then
        if Hud and Ctx.SafeIsValid(Hud.rootWidget) and not HudHiddenByUi then
            pcall(function() Hud.rootWidget:SetVisibility(2) end) -- Collapsed while menus are open
            HudHiddenByUi = true
        end
        return
    end
    if not EnsureLiveHudBuilt() then return end
    if HudHiddenByUi then
        pcall(function() Hud.rootWidget:SetVisibility(3) end) -- HitTestInvisible
        HudHiddenByUi = false
    end
    local titleStr, bodyStr, hasWaiting = BuildLiveHudText()
    -- Skip redundant UMG Slate SetText/layout invalidation when HUD text has not changed!
    if Hud.lastTitle == titleStr and Hud.lastBody == bodyStr and Hud.lastWait == hasWaiting then
        return
    end
    Hud.lastTitle, Hud.lastBody, Hud.lastWait = titleStr, bodyStr, hasWaiting
    pcall(function()
        Hud.titleTxt:SetText(FText(titleStr))
        Hud.bodyTxt:SetText(FText(bodyStr))
        if hasWaiting then
            Hud.titleTxt:SetColorAndOpacity({ SpecifiedColor = { R = 1.0, G = 0.72, B = 0.22, A = 1.0 }, ColorUseRule = 0 })
            Hud.border:SetBrushColor({ R = 0.14, G = 0.09, B = 0.03, A = 0.86 })
        else
            Hud.titleTxt:SetColorAndOpacity({ SpecifiedColor = { R = 0.96, G = 0.86, B = 0.46, A = 1.0 }, ColorUseRule = 0 })
            Hud.border:SetBrushColor({ R = 0.03, G = 0.04, B = 0.07, A = 0.78 })
        end
    end)
end

local LobbyBanner = nil

local function DestroyLobbyBannerWidget()
    if LobbyBanner and Ctx.SafeIsValid(LobbyBanner.rootWidget) then
        pcall(function() LobbyBanner.rootWidget:RemoveFromParent() end)
    end
    LobbyBanner = nil
end

local function EnsureLobbyBannerBuilt()
    if LobbyBanner and Ctx.SafeIsValid(LobbyBanner.rootWidget) and Ctx.SafeIsValid(LobbyBanner.txt) then
        return true
    end
    DestroyLobbyBannerWidget()
    local pc = GetLocalPC()
    if not Ctx.SafeIsValid(pc) then return false end
    local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local uwCls = StaticFindObject("/Script/UMG.UserWidget")
    if not Ctx.SafeIsValid(wbl) or not Ctx.SafeIsValid(uwCls) then return false end
    local uw = nil
    pcall(function() uw = wbl:Create(pc, uwCls, pc) end)
    if not Ctx.SafeIsValid(uw) then return false end

    local wt = nil
    pcall(function() wt = uw.WidgetTree end)
    if not Ctx.SafeIsValid(wt) then
        wt = ConstructObj("/Script/UMG.WidgetTree", uw)
        if Ctx.SafeIsValid(wt) then pcall(function() uw.WidgetTree = wt end) end
    end
    if not Ctx.SafeIsValid(wt) then return false end

    local rootCanvas = ConstructObj("/Script/UMG.CanvasPanel", wt)
    local border = ConstructObj("/Script/UMG.Border", wt)
    local txt = ConstructObj("/Script/UMG.TextBlock", wt)
    if not Ctx.SafeIsValid(rootCanvas) or not Ctx.SafeIsValid(border) or not Ctx.SafeIsValid(txt) then
        return false
    end

    local refTb = FindLoadedKoreanFontTextBlock()
    pcall(function()
        wt.RootWidget = rootCanvas
        rootCanvas:SetVisibility(3) -- HitTestInvisible
        border:SetBrushColor({ R = 0.04, G = 0.05, B = 0.09, A = 0.84 })
        border:SetPadding({ Left = 16.0, Top = 7.0, Right = 16.0, Bottom = 7.0 })
        border:SetVisibility(3)
        if Ctx.SafeIsValid(refTb) then
            txt:SetFont(refTb.Font)
            pcall(function()
                txt.Font.Size = 15.0
                txt:SetFont(txt.Font)
            end)
        end
        txt:SetColorAndOpacity({ SpecifiedColor = { R = 0.98, G = 0.88, B = 0.44, A = 1.0 }, ColorUseRule = 0 })
        txt:SetJustification(1) -- Center
        txt:SetVisibility(3)
        txt:SetText(FText(T("공개 방 인원 집계 중...")))
        border:AddChild(txt)
    end)

    local slot = rootCanvas:AddChildToCanvas(border)
    if Ctx.SafeIsValid(slot) then
        pcall(function()
            slot:SetAnchors({ Minimum = { X = 0.5, Y = 0.0 }, Maximum = { X = 0.5, Y = 0.0 } })
            slot:SetAlignment({ X = 0.5, Y = 0.0 })
            slot:SetOffsets({ Left = 0.0, Top = 16.0, Right = 0.0, Bottom = 0.0 })
            slot:SetAutoSize(true)
        end)
    end

    pcall(function()
        uw:SetVisibility(3) -- HitTestInvisible
        uw:AddToViewport(35)
    end)

    LobbyBanner = {
        rootWidget = uw,
        border = border,
        txt = txt,
        lastStr = "",
        hidden = false,
    }
    return true
end

local function RefreshPublicLobbyBanner(curLvl)
    if (tonumber(curLvl) or 0) >= 4 then
        if LobbyBanner and Ctx.SafeIsValid(LobbyBanner.rootWidget) and (not LobbyBanner.hidden) then
            pcall(function() LobbyBanner.rootWidget:SetVisibility(2) end)
            LobbyBanner.hidden = true
        end
        return
    end
    if not (Ctx and Ctx.MultiExpand and Ctx.MultiExpand.GetPublicLobbySummary) then return end
    local pub = Ctx.MultiExpand.GetPublicLobbySummary()
    if not pub or (not pub.isPublicListVisible) then
        if LobbyBanner and Ctx.SafeIsValid(LobbyBanner.rootWidget) and (not LobbyBanner.hidden) then
            pcall(function() LobbyBanner.rootWidget:SetVisibility(2) end) -- Collapsed
            LobbyBanner.hidden = true
        end
        return
    end
    if not EnsureLobbyBannerBuilt() then return end
    if LobbyBanner.hidden then
        pcall(function() LobbyBanner.rootWidget:SetVisibility(3) end) -- HitTestInvisible
        LobbyBanner.hidden = false
    end
    local msg
    if pub.searching and (not pub.isAllModes) then
        msg = T("전체 멀티 방·인원 집계 중...")
    elseif pub.hasData and pub.isAllModes then
        if (pub.totalRooms or 0) > 0 then
            msg = T("전체 멀티 %d방 · %d명 (공개대기 %d방·%d명 | 플레이중 %d방·%d명 | 비공개 %d방·%d명)",
                pub.totalRooms or 0, pub.totalPlayers or 0,
                pub.pubWaitRooms or 0, pub.pubWaitPlayers or 0,
                pub.pubPlayRooms or 0, pub.pubPlayPlayers or 0,
                pub.privateRooms or 0, pub.privatePlayers or 0)
        else
            msg = T("현재 열린 멀티 방 없음 (0명)")
        end
    elseif pub.hasData and (pub.roomCount or 0) > 0 then
        msg = T("공개 방 %d개 · 총 %d명 참여 중 (입장 가능 %d개 · 빈 자리 %d석)",
            pub.roomCount or 0, pub.totalPlayers or 0, pub.openRooms or 0, pub.openSlots or 0)
    elseif pub.hasData then
        msg = T("현재 열린 공개 방 없음 (0명)")
    else
        msg = T("공개 방 인원 집계 중...")
    end
    if LobbyBanner.lastStr == msg then return end
    LobbyBanner.lastStr = msg
    pcall(function()
        LobbyBanner.txt:SetText(FText(msg))
    end)
end

function M.IsOpen()
    return PanelOpen == true
end

function M.RefreshPanelIfOpen()
    if PanelOpen then RefreshPanelUI() end
end

function M.DisableForOutdated()
    if PanelOpen then M.ClosePanel() end
    HudEnabled = false
    DestroyLiveHudWidget()
    DestroyLobbyBannerWidget()
    if M.ForceDisableHigeFunMode then pcall(M.ForceDisableHigeFunMode) end
    if Ctx and Ctx.KaguraChaos and Ctx.KaguraChaos.ForceDisable then pcall(Ctx.KaguraChaos.ForceDisable) end
end

function M.ToggleLiveStatusHud()
    if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then
        if Ctx.NotifyOutdatedMod then Ctx.NotifyOutdatedMod(true) end
        return
    end
    local gi = Ctx.GetGameInstance()
    local curLvl = Ctx.SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or 0) or 0
    if curLvl == Ctx.LEVEL_TITLE then
        Ctx.Notify(T("거점 또는 스테이지 안에서 대기실·카루타 현황 HUD(F2)를 켤 수 있습니다."), 0)
        return
    end
    HudEnabled = not HudEnabled
    HudHiddenByUi = false
    if HudEnabled then
        RefreshLiveHud()
        Ctx.Notify(T("실시간 대기실·카루타 현황 HUD 켜짐 (F2로 숨김)"), 0)
        Ctx.Log("AdminMode: Live Multi Waiting/Calta HUD enabled (F2)")
    else
        DestroyLiveHudWidget()
        Ctx.Notify(T("실시간 대기실·카루타 현황 HUD 꺼짐 (F2)"), 0)
        Ctx.Log("AdminMode: Live Multi Waiting/Calta HUD disabled (F2)")
    end
end

function M.OpenPanel()
    local gi = Ctx.GetGameInstance()
    local allowed, reason = M.CheckAdminEligibility(gi)
    if not allowed then
        M.ClosePanel()
        Ctx.Notify(reason, 0)
        return
    end
    local pc = GetLocalPC()
    if not Ctx.SafeIsValid(pc) then return end

    local p = BuildAdminOverlay(pc)
    if not p or not Ctx.SafeIsValid(p.rootWidget) then
        Ctx.Notify(T("관리자 패널 생성 실패 (UE4SS.log 확인)"), 0)
        Ctx.Log("AdminMode: Failed to construct standalone UUserWidget overlay")
        return
    end

    pcall(function()
        p.rootWidget:AddToViewport(50)
        pc.bShowMouseCursor = true
        local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
        if Ctx.SafeIsValid(wbl) then
            wbl:SetInputMode_GameAndUIEx(pc, p.rootWidget, 0, false, false)
        end
    end)
    PanelOpen = true
    RefreshPanelUI()
    Ctx.Log("AdminMode: Opened Admin Panel overlay (F1)")
end

function M.ClosePanel()
    PanelOpen = false
    DestroyPanelWidget()
    local pc = GetLocalPC()
    if Ctx.SafeIsValid(pc) then
        pcall(function()
            pc.bShowMouseCursor = false
            local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
            if Ctx.SafeIsValid(wbl) then
                wbl:SetInputMode_GameOnly(pc, false)
            end
        end)
    end
    pcall(function()
        local ui = FindFirstOf("BP_UIMAnager_C")
        if Ctx.SafeIsValid(ui) then ui:SetInputModeToGame() end
    end)
end

function M.TogglePanel()
    if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then
        M.DisableForOutdated()
        if Ctx.NotifyOutdatedMod then Ctx.NotifyOutdatedMod(true) end
        return
    end
    if PanelOpen then
        M.ClosePanel()
    else
        M.OpenPanel()
    end
end

function M.OnLevelChange(gi, lvl, gm)
    -- Always close panel cleanly on level transition
    if PanelOpen then M.ClosePanel() end
    -- Destroy old viewport HUD cleanly so it rebuilds automatically in the new level if HudEnabled
    DestroyLiveHudWidget()
    DestroyLobbyBannerWidget()
    HudHiddenByUi = false
    Tooltips.lastLevel = tonumber(lvl) or -1
    Tooltips.nextTipAt = os.clock() + ((lvl == Ctx.LEVEL_BASE1 or lvl == Ctx.LEVEL_BASE2) and 25.0 or 45.0)
end

function M.RegisterHooks()
    if not Ctx or not Ctx.RegisterHookOnce then return end
    local function onScoreAttackStart()
        if PanelOpen then M.ClosePanel() end
        Ctx.Log("AdminMode: Score Attack started -> closed Admin Panel!")
    end
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2ScoreAttackSubsystem:SC2_StartScoreAttack", onScoreAttackStart)
    Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2ScoreAttackSubsystem:SC2_BeginScoreAttack", onScoreAttackStart)
end

-- =============================================================================
-- 6b. Fun Mode: Dandy Mustache (Calta_Explore_Hige) Fast Cooldown + Room Sync
--   - Hotkey: Number 9 (Host toggles -> syncs to all modded guests via ClientSC2Call)
--   - OFF (default): Vanilla 5.0s cooldown, 10% / 20% (Dark Blend) / 40% (+Caffeine)
--   - ON:            2.5s cooldown (0.0s when wearing Hibana's Mask: Men_Zouonna!),
--                    5% base / 10% (Dark Blend) / 20% (+Caffeine); good/bad & Yakumo intact
--   - Hard-blocked on Title Screen, Score Attack, Outdated Mod, and while typing in chat/inputs.
-- =============================================================================
local HigeFun = {
    enabled = false,
    lastAppliedKey = "",
    syncedGuestAddrs = {},
    lastLevel = 0,
    lastToggleAt = 0,
    lastMaskState = nil,
}

local function IsTextInputFocusedForKey9()
    local busy = false
    -- 1) Block if SC2 Text Chat menu widget is open/visible
    pcall(function()
        local sub = FindFirstOf("SC2TextChatSubsystem")
        if Ctx.SafeIsValid(sub) and Ctx.SafeIsValid(sub.Widget) then
            if sub.Widget:IsVisible() == true then
                busy = true
            end
        end
    end)
    if busy then return true end
    -- 2) Block if any UMG text box currently holds keyboard focus (chat, password, seed, etc.)
    for _, clsName in ipairs({ "EditableTextBox", "EditableText", "MultiLineEditableTextBox" }) do
        pcall(function()
            local list = FindAllOf(clsName)
            if type(list) == "table" then
                for _, w in ipairs(list) do
                    if Ctx.SafeIsValid(w) and (w:HasKeyboardFocus() == true or w:HasAnyUserFocus() == true) then
                        busy = true
                        break
                    end
                end
            end
        end)
        if busy then return true end
    end
    return false
end

local function IsLocalWearingHibanaMask(gi)
    -- Authoritative check 1: SC2Character.SC2_AccessoryId on local BP_Player pawn
    local accStr = ""
    pcall(function()
        if Ctx.SafeIsValid(gi) and Ctx.SafeIsValid(gi.PlayerPawn) then
            local id = gi.PlayerPawn.SC2_AccessoryId
            if id ~= nil then
                if type(id) == "userdata" and id.ToString then
                    accStr = tostring(id:ToString() or "")
                else
                    accStr = tostring(id)
                end
            end
        end
    end)
    if accStr == "Men_Zouonna" then return true end
    -- Authoritative check 2: SC2PlayerSkinLibrary:SC2_GetMyPlayerSkin(ctx, true) (bAccessory=true)
    local libStr = ""
    pcall(function()
        local skinLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2PlayerSkinLibrary")
        if Ctx.SafeIsValid(skinLib) and Ctx.SafeIsValid(gi) then
            local id = skinLib:SC2_GetMyPlayerSkin(gi, true)
            if id ~= nil then
                if type(id) == "userdata" and id.ToString then
                    libStr = tostring(id:ToString() or "")
                else
                    libStr = tostring(id)
                end
            end
        end
    end)
    if libStr == "Men_Zouonna" then return true end
    return false
end

local function ApplyLocalHigeFun(gi, forceClearCd)
    if type(SC2Native_SetHigeConfig) ~= "function" then return false, false end
    local bpExec = StaticFindObject("/Game/BluePrints/Player/BP_Player.BP_Player_C:ExecuteUbergraph_BP_Player")
    local higeFn = StaticFindObject("/Game/BluePrints/Player/PlayerState_ShadowCorridor2.PlayerState_ShadowCorridor2_C:Calta_HigeDandy")
    local bpAddr = Ctx.SafeIsValid(bpExec) and tonumber(bpExec:GetAddress()) or 0
    local hgAddr = Ctx.SafeIsValid(higeFn) and tonumber(higeFn:GetAddress()) or 0
    if bpAddr == 0 and hgAddr == 0 then return false, false end

    local isMask = HigeFun.enabled and IsLocalWearingHibanaMask(gi) or false
    local delayMs, basePm, caffePm, addictPm
    if HigeFun.enabled then
        delayMs = isMask and 0 or 2500
        basePm, caffePm, addictPm = 50, 100, 200   -- 5% base / 10% Dark Blending / 20% +Caffeine
    else
        delayMs = 5000
        basePm, caffePm, addictPm = 100, 200, 400  -- Vanilla 5.0s / 10% / 20% / 40%
    end

    local key = string.format("%d|%d|%d|%d", HigeFun.enabled and 1 or 0, delayMs, bpAddr, hgAddr)
    if key == HigeFun.lastAppliedKey and (not forceClearCd) then
        return true, isMask
    end

    local okD, okP = false, false
    pcall(function()
        okD, okP = SC2Native_SetHigeConfig(bpAddr, hgAddr, delayMs, basePm, caffePm, addictPm)
    end)
    if okD or okP then
        HigeFun.lastAppliedKey = key
        HigeFun.lastMaskState = isMask
        Ctx.Log("HigeFun: Applied enabled=%s delayMs=%d mask=%s prob=%d/%d/%d%% (okD=%s okP=%s)",
            tostring(HigeFun.enabled), delayMs, tostring(isMask),
            math.floor(basePm / 10), math.floor(caffePm / 10), math.floor(addictPm / 10),
            tostring(okD), tostring(okP))
    end
    if forceClearCd and HigeFun.enabled and Ctx.SafeIsValid(gi) and Ctx.SafeIsValid(gi.PlayerPawn) then
        -- Immediately release any leftover 5.0s DoOnce gate (EntryPoint 818 -> Temp_bool_IsClosed_Variable_15 = False)
        pcall(function() gi.PlayerPawn:ExecuteUbergraph_BP_Player(818) end)
    end
    return (okD and okP), isMask
end

local function BroadcastHigeFunToGuests(gi, notifyGuests, onlyUnsynced)
    if not (Ctx.SafeIsValid(gi) and Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost()) then return 0 end
    local sent = 0
    local argOn = HigeFun.enabled and "1" or "0"
    local argNotify = notifyGuests and "1" or "0"
    pcall(function()
        local pcs = FindAllOf("SC2PlayerController")
        if type(pcs) ~= "table" then return end
        for _, pc in ipairs(pcs) do
            if Ctx.SafeIsValid(pc) then
                local isLoc = false
                pcall(function() isLoc = pc:IsLocalController() == true end)
                if not isLoc then
                    local addr = 0
                    pcall(function() addr = tonumber(pc:GetAddress()) or 0 end)
                    if (not onlyUnsynced) or (addr ~= 0 and not HigeFun.syncedGuestAddrs[addr]) then
                        local ok = pcall(function()
                            pc:ClientSC2Call(nil, FName("SC2_ModHigeFastCD"), {}, { argOn, argNotify })
                        end)
                        if ok and addr ~= 0 then
                            HigeFun.syncedGuestAddrs[addr] = true
                            sent = sent + 1
                        end
                    end
                end
            end
        end
    end)
    return sent
end

local function NotifyHigeFunState(isMask, fromHostSync)
    if HigeFun.enabled then
        if isMask then
            Ctx.Notify(T(fromHostSync
                and "[호스트 동기화] 댄디한 수염 단축 ON (히바나의 가면: 0초 / 발동 5%·커피 적용)"
                or  "[9] 댄디한 수염 단축 ON (히바나의 가면: 0초 / 발동 5%·커피 적용)"), 0)
        else
            Ctx.Notify(T(fromHostSync
                and "[호스트 동기화] 댄디한 수염 단축 ON (2.5초·히바나의 가면 0초 / 발동 5%·커피 적용)"
                or  "[9] 댄디한 수염 단축 ON (2.5초·히바나의 가면 0초 / 발동 5%·커피 적용)"), 0)
        end
    else
        Ctx.Notify(T(fromHostSync
            and "[호스트 동기화] 댄디한 수염 단축 OFF (기본 5초 / 발동 10% 복원)"
            or  "[9] 댄디한 수염 단축 OFF (기본 5초 / 발동 10% 복원)"), 0)
    end
end

function M.ForceDisableHigeFunMode()
    if HigeFun.enabled or HigeFun.lastAppliedKey ~= "" then
        HigeFun.enabled = false
        HigeFun.syncedGuestAddrs = {}
        local gi = Ctx and Ctx.GetGameInstance and Ctx.GetGameInstance() or nil
        ApplyLocalHigeFun(gi, false)
    end
end

function M.ToggleHigeFunMode()
    if not Ctx then return end
    if Ctx.IsModOutdated and Ctx.IsModOutdated() then
        if Ctx.NotifyOutdatedMod then Ctx.NotifyOutdatedMod(true) end
        return
    end
    local now = os.clock()
    if (now - HigeFun.lastToggleAt) < 0.25 then return end
    local gi = Ctx.GetGameInstance()
    if not Ctx.SafeIsValid(gi) then return end
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == Ctx.LEVEL_TITLE then return end
    if IsScoreAttackActive(gi) then return end
    if IsTextInputFocusedForKey9() then return end

    if Ctx.IsMultiplayer(gi) and (not Ctx.IsRoomHost()) then
        HigeFun.lastToggleAt = now
        Ctx.Notify(T("[9] 댄디한 수염 단축은 멀티플레이에서 호스트만 변경할 수 있습니다."), 0)
        return
    end

    HigeFun.lastToggleAt = now
    HigeFun.enabled = not HigeFun.enabled
    HigeFun.syncedGuestAddrs = {}
    local _, isMask = ApplyLocalHigeFun(gi, HigeFun.enabled)
    BroadcastHigeFunToGuests(gi, true, false)
    NotifyHigeFunState(isMask, false)
end

local function TickHigeFunMonitor(gi)
    local curLvl = tonumber(gi.CurrentLevel) or 0
    if curLvl == Ctx.LEVEL_TITLE or IsScoreAttackActive(gi) then
        if HigeFun.enabled then
            HigeFun.enabled = false
            HigeFun.syncedGuestAddrs = {}
            ApplyLocalHigeFun(gi, false)
        end
        HigeFun.lastLevel = curLvl
        return
    end
    if curLvl ~= HigeFun.lastLevel then
        HigeFun.lastLevel = curLvl
        HigeFun.syncedGuestAddrs = {}
        HigeFun.lastAppliedKey = ""
    end
    if HigeFun.enabled then
        local prevMask = HigeFun.lastMaskState
        local _, isMask = ApplyLocalHigeFun(gi, false)
        if prevMask ~= nil and isMask ~= prevMask then
            Ctx.Notify(T(isMask
                and "[댄디한 수염] 히바나의 가면 착용 감지: 쿨타임 0초 적용 (발동 5%·커피 적용)"
                or  "[댄디한 수염] 히바나의 가면 해제: 쿨타임 2.5초 적용 (발동 5%·커피 적용)"), 0)
        end
        if Ctx.IsMultiplayer(gi) and Ctx.IsRoomHost() then
            BroadcastHigeFunToGuests(gi, false, true)
        end
    end
end

-- =============================================================================
-- 7. Background Poller (40ms Button Clicks + 600ms Guard & Telemetry Refresh)
-- =============================================================================
function M.Init(ctx)
    Ctx = ctx

    -- Guest-side Host->Guest sync receiver for Key 9 Dandy Mustache Fun Mode
    if Ctx.RegisterHookOnce then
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
                if fnStr ~= "SC2_ModHigeFastCD" then return end
                local pc = nil
                pcall(function() if self then pc = self:get() end end)
                if not Ctx.SafeIsValid(pc) then return end
                local isLoc = false
                pcall(function() isLoc = pc:IsLocalController() == true end)
                if (not isLoc) or Ctx.IsRoomHost() then return end

                local argOn, argNotify = "0", "0"
                pcall(function()
                    local arr = TextArgsP and TextArgsP:get()
                    if not arr then return end
                    local function elemToStr(v)
                        if v == nil then return "" end
                        if type(v) == "userdata" and v.ToString then
                            return tostring(v:ToString() or "")
                        end
                        return tostring(v)
                    end
                    if type(arr) == "table" then
                        if arr[1] ~= nil then argOn = elemToStr(arr[1]) end
                        if arr[2] ~= nil then argNotify = elemToStr(arr[2]) end
                    elseif arr.ForEach then
                        local k = 0
                        arr:ForEach(function(_, elem)
                            k = k + 1
                            local v = elem and elem:get() or nil
                            if k == 1 then argOn = elemToStr(v)
                            elseif k == 2 then argNotify = elemToStr(v) end
                        end)
                    end
                end)
                local wantOn = (argOn == "1")
                local wantNotify = (argNotify == "1")
                ExecuteInGameThread(function()
                    local gi = Ctx.GetGameInstance()
                    if not Ctx.SafeIsValid(gi) or IsScoreAttackActive(gi) then return end
                    local changed = (HigeFun.enabled ~= wantOn)
                    HigeFun.enabled = wantOn
                    local _, isMask = ApplyLocalHigeFun(gi, wantOn)
                    if wantNotify or changed then
                        NotifyHigeFunState(isMask, true)
                    end
                end)
            end
        )

        -- Immediate Hibana Mask detection when changing accessories at Wardrobe
        Ctx.RegisterHookOnce("/Script/ShadowCorridor2.SC2Character:SC2_ApplyPlayerSkin",
            function() end,
            function(self)
                if not HigeFun.enabled then return end
                ExecuteInGameThread(function()
                    local gi = Ctx.GetGameInstance()
                    if not Ctx.SafeIsValid(gi) or not HigeFun.enabled then return end
                    local prevMask = HigeFun.lastMaskState
                    local _, isMask = ApplyLocalHigeFun(gi, false)
                    if prevMask ~= nil and isMask ~= prevMask then
                        Ctx.Notify(T(isMask
                            and "[댄디한 수염] 히바나의 가면 착용 감지: 쿨타임 0초 적용 (발동 5%·커피 적용)"
                            or  "[댄디한 수염] 히바나의 가면 해제: 쿨타임 2.5초 적용 (발동 5%·커피 적용)"), 0)
                    end
                end)
            end
        )
    end

    -- 40ms clickable button edge-detect while Admin Panel is open (Game Thread only!)
    LoopOnGameThread(40, function()
        if not PanelOpen then return end
        if not Panel or not Ctx.SafeIsValid(Panel.rootWidget) then
            M.ClosePanel()
            return
        end
        for _, item in ipairs(Panel.buttons) do
            if Ctx.SafeIsValid(item.btn) then
                local pressed = false
                pcall(function() pressed = item.btn:IsPressed() == true end)
                if pressed and not item.wasPressed then
                    item.wasPressed = true
                    pcall(ExecuteAdminAction, item.key)
                    break
                elseif not pressed then
                    item.wasPressed = false
                end
            end
        end
    end)

    -- 600ms guard enforcement & throttled HUD/panel refresh (zero 20x/s FindFirstOf menu scans!)
    local lastHudRefreshAt = 0
    local lastPanelRefreshAt = 0
    LoopOnGameThread(600, function()
        if Ctx and Ctx.IsModOutdated and Ctx.IsModOutdated() then
            M.DisableForOutdated()
            return
        end
        local gi = Ctx.GetGameInstance()
        if not Ctx.SafeIsValid(gi) then return end
        local now = os.clock()
        -- Fun Mode: Dandy Mustache Fast CD monitor (mask swap + late-join guest sync + Title/ScoreAttack auto-reset)
        pcall(TickHigeFunMonitor, gi)
        -- Public Room List live total-player banner (auto-shows ONLY while Public Room List page is open!)
        pcall(RefreshPublicLobbyBanner, tonumber(gi.CurrentLevel) or 0)
        -- Read-only F2 Waiting Room & Calta HUD updates at 1.2s cadence (only mutates UMG on diff!)
        if HudEnabled and (now - lastHudRefreshAt) >= 1.2 then
            lastHudRefreshAt = now
            pcall(RefreshLiveHud)
        end
        -- Periodic non-intrusive helpful tooltips: check timer FIRST before touching ScoreAttack/FindFirstOf!
        if M.IsTooltipsEnabled() then
            local curLvl = tonumber(gi.CurrentLevel) or 0
            if curLvl ~= Tooltips.lastLevel then
                Tooltips.lastLevel = curLvl
                Tooltips.nextTipAt = now + ((curLvl == Ctx.LEVEL_BASE1 or curLvl == Ctx.LEVEL_BASE2) and 25.0 or 45.0)
            elseif curLvl ~= Ctx.LEVEL_TITLE then
                if Tooltips.nextTipAt == 0 then
                    Tooltips.nextTipAt = now + 25.0
                elseif now >= Tooltips.nextTipAt and (not IsScoreAttackActive(gi)) and (not IsHudObscuredByMenu(curLvl)) then
                    Tooltips.tipIdx = (Tooltips.tipIdx % #Tooltips.LIST) + 1
                    local isBase = (curLvl == Ctx.LEVEL_BASE1 or curLvl == Ctx.LEVEL_BASE2)
                    Tooltips.nextTipAt = now + (isBase and 180.0 or 240.0)
                    Ctx.Notify(T(Tooltips.LIST[Tooltips.tipIdx]), 0)
                end
            end
        end
        if PanelOpen and (now - lastPanelRefreshAt) >= 0.8 then
            lastPanelRefreshAt = now
            local allowed = M.CheckAdminEligibility(gi)
            if not allowed then
                M.ClosePanel()
                return
            end
            RefreshPanelUI()
        end
    end)

    -- F1 hotkey to toggle Admin Panel
    pcall(function()
        RegisterKeyBind(Key.F1, function()
            ExecuteInGameThread(function()
                pcall(M.TogglePanel)
            end)
        end)
    end)

    -- F2 hotkey: toggle lightweight read-only Waiting Room + Equipped Caltas HUD (Host & Guest, Base & Stage!)
    pcall(function()
        RegisterKeyBind(Key.F2, function()
            ExecuteInGameThread(function()
                pcall(M.ToggleLiveStatusHud)
            end)
        end)
    end)

    -- Number 9 hotkey: toggle Fun Dandy Mustache Fast Cooldown (2.5s / Hibana Mask 0s, 5% base + Coffee, Host->All sync)
    pcall(function()
        RegisterKeyBind(Key.NINE, function()
            ExecuteInGameThread(function()
                pcall(M.ToggleHigeFunMode)
            end)
        end)
    end)

    Ctx.Log("AdminMode: Initialized (F1 Admin Panel, F2 Waiting/Calta HUD, Key 9 Hige Fun CD; Host-only Admin in Multi)")
end

return M
