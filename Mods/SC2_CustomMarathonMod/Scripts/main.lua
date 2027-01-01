-- =============================================================================
-- SC2_CustomMarathonMod: Native UMG + UE4SS Custom Marathon & Multiplayer Custom
-- Shadow Corridor 2 (UE 5.8.3)
-- =============================================================================

local Json = require("json_util")
local I18n = require("i18n")
local StagePresets = require("stage_presets")
local StagePresetsMulti = require("stage_presets_multi")
local MultiExpand = require("multi_expand")
local AdminMode = require("admin_mode")
local StageGimmickMod = require("stage_gimmick")
local SecurityShield = require("security_shield")
local KaguraChaos = require("kagura_chaos")

local MOD_NAME = "SC2_CustomMarathonMod"
local MOD_VERSION = "2.3.4"
local ENABLE_STAGE_TABLE_OVERRIDES = false -- Disabled: never modify DataTable_MapGenerate / DataTable_MapGenerate_Multi

local function T(key, ...)
    return I18n.T(key, ...)
end

local C = {} -- Consolidated constants & paths (keeps top-level locals well below Lua's 200 limit)
-- Resolve mod directory cleanly from this script's path
C.SCRIPT_DIR = debug.getinfo(1, "S").source:match("^@?(.*)[/\\][^/\\]+$") or "."
C.MOD_ROOT = C.SCRIPT_DIR:match("^(.*)[/\\][^/\\]+$") or C.SCRIPT_DIR
C.DATA_DIR = C.MOD_ROOT .. "\\Data"
C.CONFIG_PATH = C.DATA_DIR .. "\\config.json"
C.SUSPEND_PATH = C.DATA_DIR .. "\\suspend.json"
C.RECORDS_PATH = C.DATA_DIR .. "\\records.json"
C.STAGE_OVERRIDES_PATH = C.DATA_DIR .. "\\stage_overrides.json"
C.VANILLA_REF_PATH = C.DATA_DIR .. "\\vanilla_reference.json"
C.VANILLA_REF_MULTI_PATH = C.DATA_DIR .. "\\vanilla_reference_multi.json"

C.DT_SOLO_PATH  = "/Game/BluePrints/SouceData/DataTable/DataTable_MapGenerate.DataTable_MapGenerate"
C.DT_MULTI_PATH = "/Game/BluePrints/SouceData/DataTable/DataTable_MapGenerate_Multi.DataTable_MapGenerate_Multi"

pcall(function() os.execute('mkdir "' .. C.DATA_DIR .. '" >nul 2>nul') end)

local VerboseLogEnabled = false

local function LogAlways(fmt, ...)
    print(string.format("[%s] " .. fmt, MOD_NAME, ...))
end

local function Log(fmt, ...)
    if not VerboseLogEnabled then
        if type(fmt) ~= "string" then return end
        if not (fmt:find("ERROR", 1, true)
            or fmt:find("WARN", 1, true)
            or fmt:find("Failed", 1, true)
            or fmt:find("failed", 1, true)
            or fmt:find("error:", 1, true)) then
            return
        end
    end
    print(string.format("[%s] " .. fmt, MOD_NAME, ...))
end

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

Log("Initializing v%s (DataDir: %s)", MOD_VERSION, C.DATA_DIR)

-- =============================================================================
-- Constants & Enums (verified from Enum_Levels, Enum_Dificulty, Enum_GameMode)
-- =============================================================================
local GAMEMODE_MAIN = 0
local GAMEMODE_MAGATAMA = 1
local GAMEMODE_CUSTOM = 2
local GAMEMODE_MARASON = 3
local GAMEMODE_CHARANGE = 4

local LEVEL_TITLE = 0
local LEVEL_BASE1 = 2
local LEVEL_BASE2 = 3

C.STAGE_NAMES = {
    [4]  = "이계의 학사",
    [5]  = "장마의 복도",
    [6]  = "수국의 골목",
    [7]  = "영혼이 머무는 곳",
    [8]  = "제사장",
    [10] = "유리의 누각",
    [11] = "숲의 마을",
    [12] = "추억의 물밑",
    [15] = "Elshaddai",
    [16] = "매미의 복도 -영원-",
}

C.STAGE_DT_PREFIX = {
    [4]  = "Level1",
    [5]  = "Level2",
    [6]  = "Level3",
    [7]  = "Level4",
    [8]  = "Level5",
    [10] = "Level7",
    [11] = "Level8",
    [12] = "Level9",
    [15] = "Elshaddai",
    [16] = "DLC1-1",
}

C.DIFF_NAMES = {
    [0] = "초급",
    [1] = "중급",
    [2] = "상급",
    [3] = "시련",
}

C.DIFF_SUFFIX = {
    [0] = "E",
    [1] = "N",
    [2] = "H",
    [3] = "V",
}

C.VANILLA_8_COURSE = { 4, 5, 6, 7, 8, 10, 11, 12 }
C.ALL_9_COURSE = { 4, 5, 6, 7, 8, 10, 11, 12, 16 }
C.SHORT_4_COURSE = { 4, 5, 6, 7 }

C.MODE_LABELS = {
    [0] = "OFF (단판)",
    [1] = "지정 코스",
    [2] = "랜덤 코스",
    [3] = "무한 엔드리스",
}

C.RULE_LABELS = {
    [0] = "현재 커스텀 고정",
    [1] = "층별 스테이지 프리셋",
    [2] = "커스텀 슬롯 순환 (1-3)",
    [3] = "점진 강화 스케일링",
}

C.SEED_LABELS = {
    [0] = "매 층 랜덤",
    [1] = "시드 파생 (Seed-N)",
    [2] = "동일 시드 고정",
}

C.DEATH_LABELS = {
    [0] = "마라톤 정석 (즉시 종료)",
    [1] = "스테이지 재도전 허용",
}

C.MULTI_GIMMICK_LABELS = {
    [0] = "OFF (커스텀 설정 유지)",
    [1] = "협동 기믹 랜덤 혼합",
    [2] = "협동 기믹 최대 (최대 5개)",
}

C.MULTI_CARRY_LABELS = {
    [0] = "OFF (바닐라 게스트 호환)",
    [1] = "ON (전원 모드 설치 시)",
}

C.MULTI_EXPAND_LABELS = {
    [0] = "OFF (바닐라 스폰)",
    [1] = "ON (5인+끼임방지/난입동기화)",
}

C.LATE_JOIN_WARP_LABELS = {
    [0] = "시작 방 안전 배치",
    [1] = "호스트 위치로 합류 워프",
}

C.LATE_JOIN_LOBBY_LABELS = {
    [0] = "수동 (F3으로 방 다시 열기)",
    [1] = "자동 유지 (계속 방 목록 노출)",
}

C.MAX_LOBBY_VALUES = { [0] = 4, [1] = 8, [2] = 12, [3] = 16 }

local function ClampMaxLobbyPlayers(n)
    local v = math.floor((tonumber(n) or 4) + 0.5)
    if v < 2 then v = 2 elseif v > 64 then v = 64 end
    return v
end

local function FormatMaxLobbyLabel(n)
    local v = ClampMaxLobbyPlayers(n)
    if v == 4 then return T("4인 (바닐라)") end
    return T("%d인", v)
end

C.ROOM_TITLE_COUNT_LABELS = {
    [0] = "OFF (원본 방제 유지)",
    [1] = "ON (방제에 실시간 인원수 표시)",
}

C.ROOM_TITLE_TR_LABELS = {
    [0] = "OFF (방제 원문 유지)",
    [1] = "ON (내방 EN/JA + 목록 번역)",
}

C.CHAT_AUTO_TR_LABELS = {
    [0] = "OFF (원문 그대로)",
    [1] = "ON (외국어 채팅 자동번역)",
}

C.CUSTOM_PRESET_SRC_LABELS = {
    [0] = "자동 (멀티=멀티표 / 싱글=솔로표)",
    [1] = "항상 멀티 기준 (MapGenerate_Multi)",
    [2] = "항상 솔로 기준 (바닐라)",
}

C.GUEST_PERF_LABELS = {
    [0] = "OFF (바닐라 100Hz)",
    [1] = "균형 최적화 (30Hz·75m·100KB/s)",
    [2] = "저사양 게스트 최대 절약 (25Hz·55m)",
}

C.LOW_SPEC_PERF_LABELS = {
    [0] = "OFF (원본 화질)",
    [1] = "중간 절약 (타인 광원그림자/GI 끔)",
    [2] = "최대 절약 (초저사양·75% 스케일)",
}

C.VOICE_QUALITY_LABELS = {
    [0] = "OFF (바닐라 16kHz)",
    [1] = "HD 저렉 (48kHz·40k·DTX)",
    [2] = "경량 HD (24kHz·32k·DTX)",
}

C.VOICE_NOISE_GATE_LABELS = {
    [0] = "OFF (잡음 차단 끔)",
    [1] = "약 (팬·배경 소음 차단)",
    [2] = "중 (키보드·먼 말소리 차단)",
    [3] = "강 (주변 말소리 강력 차단)",
}

C.BLOCK_INSTAGE_JOIN_LABELS = {
    [0] = "OFF (게임 중 난입 허용)",
    [1] = "ON (거점에서만 난입 허용)",
}

C.VOICE_PTT_LABELS = {
    [0] = "OFF (상시 마이크)",
    [1] = "ON (V키 누르고 말하기)",
}

C.RESULT_AUTO_SKIP_VALS = { [0] = 0, [1] = 15, [2] = 30, [3] = 60 }
C.RESULT_AUTO_SKIP_LABELS = {
    [0] = "OFF (F6 수동)",
    [1] = "15초 후 자동 넘기기",
    [2] = "30초 후 자동 넘기기",
    [3] = "60초 후 자동 넘기기",
}
local function ResultAutoSkipSecToIdx(sec)
    sec = math.floor((tonumber(sec) or 30) + 0.5)
    if sec <= 0 then return 0
    elseif sec <= 15 then return 1
    elseif sec <= 30 then return 2
    else return 3 end
end

C.STAGE_OVERRIDE_LABELS = {
    [0] = "OFF (바닐라 복원)",
    [1] = "ON (싱글 전용 적용 / 멀티 미적용)",
}

C.STAGE_SCOPE_LABELS = {
    [0] = "공통 (싱글+멀티)",
    [1] = "싱글 전용 (MapGenerate)",
    [2] = "멀티 전용 (MapGenerate_Multi)",
}

-- Enum_Magatama_Floor multiplayer co-op gimmicks (UE 5.8.3 verified)
-- 4=Multi_Simbol, 5=Multi_DobbleRever, 6=Multi_PlasuerPlate, 7=Multi_CandleOrder, 8=Multi_BlindMask
C.MULTI_FLOOR_GIMMICKS = { 4, 5, 6, 7, 8 }
C.MULTI_FLOOR_LABELS = {
    [4] = "[멀티] 문양 맞추기",
    [5] = "[멀티] 동시 레버",
    [6] = "[멀티] 협동 발판",
    [7] = "[멀티] 촛불 순서",
    [8] = "[멀티] 눈가리개 가면",
}
C.MULTI_FLOOR_DESCS = {
    [4] = "멀티 협동 기믹 (Multi_Simbol): 방 안의 문양을 동료와 함께 맞추는 협동 곡옥 방입니다.",
    [5] = "멀티 협동 기믹 (Multi_DobbleRever): 동료와 동시에 레버를 당겨 여는 협동 곡옥 방입니다.",
    [6] = "멀티 협동 기믹 (Multi_PlasuerPlate): 동료와 발판을 밟아 작동시키는 협동 곡옥 방입니다.",
    [7] = "멀티 협동 기믹 (Multi_CandleOrder): 순서대로 촛불을 켜야 하는 협동 곡옥 방입니다.",
    [8] = "멀티 협동 기믹 (Multi_BlindMask): 눈가리개 가면 기믹이 배치되는 협동 곡옥 방입니다.",
}

-- Struct property names (exact GUID suffixes from CXXHeaderDump)
local P = {
    CG_MAP = "MapGenerateData_2_02A626F04188C55A9E310085EEE5FB43",
    CG_LVL = "Level_5_344D4EC040DC0301752C3C9025B38DDE",
    CG_DIFF = "Dificuly_9_7F158ABC484ED6C372B4F4B1D46F0F3A",
    CG_USE_S = "UseSeed_12_C63F91F64ED7264AA3A27799FDA16728",
    CG_SEED = "Seed_15_C86570C34A60EB0642A39580AC04680D",
    MG_AREA = "MapAreaSize_2_8A924C7644D52AA58057148D49DA186A",
    MG_RAIN = "RainAreaAmount_5_62DEFD8349338B824F2AC2B96684D65C",
    MG_LIGHT = "LightDistance_8_DB6840F842B4498DB7DCDF8FB7847D39",
    MG_HIDE = "HideObjectDistance_10_A0A5C285413E05D4DE2856BDC97DC968",
    MG_DEAD = "DeadBodyDistance_34_5DA95F7742DDD5B82AA8729A5FA7297A",
    MG_HOLE = "TrapHoleAmountByArea_62_4401DDFF408649EF506B8BACEBE56877",
    MG_SOUND = "TrapSoundDistance_60_1F64C310415A2EB09ED74AA4C5E75C89",
    MG_HAND = "TrapHandDistance_61_D4D732874A82FBFF4CC280938A1392BE",
    MG_BOX = "ItemBoxTrapProbability_12_F6C6E009470076724A7CAB871F759BBE",
    MG_WEB = "Bug_SpiderWebDistance_53_AF23C3424955442195E9E4AD673CDEB6",
    MG_MOTH = "Bug_HitomayuDistance_54_886285544A4694F19CDEA38179023DF2",
    MG_SNAIL = "Bug_SnailDistance_55_4DE29BE4423E29290B9E448F22D3B2CE",
    MG_SHOP = "SpawnGimick_ShopMirror_44_9B014EFD43377A0C02DE37BF8AA41952",
    MG_SPRING = "SpawnGimick_LifSpring_45_64CD124A401547EB09349FBB70CC4772",
    MG_CALTA = "SpawnGimick_OptionCalta_64_535C65954F8040A51B8F8C8ACB0C5F16",
    MG_DOLL = "SpawnGimick_KarakuriDoll_65_653883F8497A687695A8B39C34F0BD99",
    MG_CANDLE = "SpawnGimick_LifeCandle_66_AD09A4A84272BA66AFB5C3A14CEDAA8D",
    MG_TERU = "SpawnGimick_TeruTeru_49_479924AB4A331FE854AC6CB10105E4A8",
    MG_MAG = "MagatamaSetting_69_64931C6F4172D067C158ACBCAA84822B",
    MG_ENEMY = "MovableEnemies_21_4A386F2C48D3954C9336419BDB9E736C",
    MG_SHAD = "ShadowsAmount_27_51F4D58745D523DC4AC1128B811AA4B0",
    MG_TRAUMA = "TraumaSpawnTiming_63_69FD72BC4291B86362EDADBFFDDE2A65",
    MG_ITEMS = "ItemPribability_74_A5D3A57741F28AD73FD8279BF60877A0",
    MAG_DOOR = "Door_3_012B0F6A419573D90DAD3F9668AF39D7",
    MAG_FLOOR = "Floor_5_728DB47F464215E872AEBCB175DDBB50",
    MAG_ENEMY = "Enemy_8_6FC82C9341B2805FCF048CA06EDC46CB",
    MAG_MAG = "Magatama_11_864580D743E2356F1DEA879B6BF5F5B5",
    MP_PAUSED = "IsPaused_1_3E2685CB4BBEFBE66220049AD63A9FD3",
    MP_LEVEL = "Level_34_BBE3226D4597A318AF4C9C869EB25242",
    MP_DIFF = "Dificulty_37_E68893004FEF16B059372EBDEE177A7D",
    MP_TIME = "Time_43_E1A32B7A46463C93DE1785ACF6FE3246",
    MP_HP = "Health_4_E994A5484B5119E904756B9772894753",
    MP_LIFE = "Life_7_977C5BA243E5036642F3A9B4336765CA",
    MP_SOULS = "Souls_40_0D2A7309463A96CFEFDC1880CEB387BB",
    MP_INV_USE = "ItemInventry_Use_12_AEE133584C1648C0A9FDAFBFF49FB5BA",
    MP_INV_PAS = "ItemInventry_Passive_14_18C242BC4E4B9C551CDCECB8D2B2A7C4",
    MP_INV_LGT = "ItemInventry_Light_16_B52D8F9246087EC22B58D482A153FC94",
    MP_CALTA = "Calta_19_ED6584DD46A145F616BFBF884FA31126",
    MP_CALTA_L = "Calta_Locked_21_9A7CFC584E3BE6F3DB78CF8D64512B6F",
    MP_C_MAG = "Calta_MagatamaLife_Effected_28_FBC756224CA28EA9E7571693D49E8023",
    MP_C_KIZ = "Calta_Kizuna_Effected_29_A83BDBE947CC962627A183B65303417F",
    MP_C_CND = "Calta_CandleNotSubOnce_Effected_31_7EAEBC6E4F4D13F7FD399FAD6C7F3425",
    MP_C_AMA = "Calta_Amaterasu_Effected_45_12B5A6884BD90490F7F502BED46DC4C9",
    MP_HPMAX = "HealthMax_48_71A304C44D4104192AFD588CF05B22BF",
    MP_COFFE = "Coffe_51_169664364891F0E8FC225480A8ECE0E0",
    MP_LSTEEL = "Calta_LifeSteel_54_B5B2E6C143664E196091C982F606E0CB",
    MP_HOKEN = "Calta_Hoken_Souls_57_9D90F58448DC199818165C95EFB69483",
    INV_ITEM = "Item_2_6AF8120D4091BB0F911B839D20C8C143",
    INV_AMT = "Amount_5_EF3345C14A682E5A101B6B8A825B2B16",
    INV_END = "Endurance_8_E8F8A592448083827D7031B32D5E4227",
}
-- =============================================================================
-- Persistent State (Config, Records, Suspend, Active Run)
-- =============================================================================
local function DeepCopy(t)
    if type(t) ~= "table" then return t end
    local c = {}
    for k, v in pairs(t) do c[k] = DeepCopy(v) end
    return c
end

local function DefaultConfig()
    return {
        mode = 0,              -- 0=OFF, 1=Course, 2=Random, 3=Endless
        stageCount = 0,        -- 0=Course Length (or 8 for Random), 1..30
        ruleMode = 0,          -- 0=Fixed Custom, 1=Stage Preset, 2=Slot Cycle, 3=Escalating
        seedRule = 0,          -- 0=Random per floor, 1=Derived Seed-N, 2=Fixed Seed
        deathRule = 0,         -- 0=Permadeath, 1=Allow Floor Retry
        multiGimmickMode = 0,  -- 0=Keep Solo/Custom, 1=Mix Co-op Gimmicks, 2=Max Co-op Gimmicks (up to 5)
        multiCarryover = 0,    -- 0=OFF (vanilla guest safe), 1=ON (all players modded)
        multiExpandMode = 1,   -- 0=OFF, 1=ON (5+ player anti-clip + mid-game late-join map sync)
        lateJoinWarpMode = 1,  -- 0=Start Room, 1=Warp to Host after map loads
        lateJoinSpawnMode = 0, -- 0=Alive Spawn (default), 1=Snail/Spectator (Boss=Spectator), 2=Snail Only (Boss=Alive)
        lateJoinLobbyMode = 1, -- 0=Manual F3 reopen, 1=Auto reopen EOS lobby in-game for continuous late-join!
        blockInStageJoin = 1,  -- 1=ON (default: block late-join during active stages, reopen in Base), 0=OFF (allow mid-stage join)
        allowVersionMismatch = 0, -- 0=OFF (safe vanilla version check), 1=ON (allow different-version Guests with warning!)
        maxLobbyPlayers = 4,   -- Exact max player limit (2..64; default 4 vanilla, editable in config.json, Custom Tab 7, and F1 panel!)
        maxLobbyPlayersIdx = 0,-- Legacy fallback (0=4, 1=8, 2=12, 3=16)
        stageGimmickMode = 0,  -- legacy summary index (detailed settings live in customStageGimmick)
        normalStageGimmickEnabled = 0,   -- 0=OFF (vanilla), 1=ON (Normal MainGame uses normalStageGimmick; NEVER Score Attack!)
        marathonStageGimmickEnabled = 0, -- 0=OFF (vanilla), 1=ON (normalStageGimmick), 2=ON (customStageGimmick) in Vanilla Marathon!
        customStageGimmick = StageGimmickMod.DefaultSettings(),
        normalStageGimmick = StageGimmickMod.DefaultSettings(),
        showTooltips = 1,      -- 0=OFF, 1=ON (periodic non-intrusive tips; toggle in F1 Admin Mode or Custom Tab 7)
        modLanguage = 0,       -- 0=Auto (game culture), 1=ko, 2=en, 3=ja, 4=zh-CN, 5=zh-TW
        dynamicRoomTitleMode = 1, -- 0=OFF, 1=ON (auto-update EOS SC2_ROOMNAME with live player count)
        autoTranslateRoomTitle = 1, -- 0=OFF, 1=ON (Host room EN->JA order + Room List auto-translation)
        autoTranslateChat = 1,    -- 0=OFF, 1=ON (auto-translate incoming foreign text chat to active mod language)
        customPresetSource = 0,   -- 0=Auto (Multi=MapGenerate_Multi, Solo=MapGenerate), 1=Always Multi, 2=Always Solo
        guestPerfMode = 1,        -- 0=OFF, 1=Balanced (30Hz/75m cull/100KBps), 2=Max Savings (25Hz/55m cull)
        lowSpecPerfMode = 0,      -- 0=OFF, 1=Medium (cull remote light shadows + Low GI/Shadow), 2=Ultra (min quality + 75% scale)
        voiceQualityMode = 1,     -- 0=OFF (16kHz vanilla), 1=HD Low-Lag (48kHz/40kbps/Cplx6/DTX/FEC), 2=Light HD (24kHz/32kbps/Cplx5/DTX/FEC)
        voiceNoiseGate = 2,       -- 0=OFF, 1=Light, 2=Medium (default: cuts keyboard/distant voices + 100Hz HPF), 3=Strong
        voicePttMode = 0,         -- 0=OFF (Open Mic), 1=ON (Hold V key Push-to-Talk via Win32 GetAsyncKeyState)
        resultWaitAutoSkipSec = 30, -- 0=OFF (manual F6), 15/30/60s auto-release stuck Result/Story wait (anti-AFK/troll)
        verboseLog = 0,           -- 0=OFF (errors/warnings & manual F1 dump only), 1=ON (full debug trace)
        applyStageOverrides = 0, -- 0=OFF (disabled; vanilla DataTables untouched), 1=ON (legacy)
        stageOverrideScope = 0,  -- 0=Both (Solo+Multi), 1=Solo Only, 2=Multi Only
        course = DeepCopy(C.VANILLA_8_COURSE),
        presetCycleIdx = 0,
    }
end

local Config = DefaultConfig()
local StageOverrides = { solo = {}, multi = {} } -- separate Solo (DataTable_MapGenerate) and Multi (DataTable_MapGenerate_Multi) overrides!
local VanillaTableRows = { solo = {}, multi = {} } -- original row backups for lossless restore
local TableOverrideVersion = 1
local LastSyncedDtVersion = {} -- [dt:GetAddress()] = TableOverrideVersion
local LoopTickPending = false
local Records = {
    courseClears = 0,
    bestCourseTime = nil,
    endlessBestFloors = 0,
    endlessBestTime = nil,
}

local function NormalizeStageOverridesTable(raw)
    local out = { solo = {}, multi = {} }
    if type(raw) ~= "table" then return out end
    if type(raw.solo) == "table" or type(raw.multi) == "table" then
        if type(raw.solo) == "table" then
            for k, v in pairs(raw.solo) do
                if type(k) == "string" and type(v) == "table" then out.solo[k] = v end
            end
        end
        if type(raw.multi) == "table" then
            for k, v in pairs(raw.multi) do
                if type(k) == "string" and type(v) == "table" then out.multi[k] = v end
            end
        end
    else
        -- Migrate legacy flat stage_overrides.json into both solo & multi
        for k, v in pairs(raw) do
            if type(k) == "string" and k:sub(1, 1) ~= "_" and type(v) == "table" then
                out.solo[k] = DeepCopy(v)
                out.multi[k] = DeepCopy(v)
            end
        end
    end
    return out
end

local function SaveStageOverrides()
    TableOverrideVersion = TableOverrideVersion + 1
    local payload = Json.object({
        _guide = "인게임 [커스텀 게임 -> 일반] 탭에서 수정·저장하면 자동 기록됩니다. 직접 편집 후 [stage_overrides.json 다시 읽기] 클릭. 필드 예시: vanilla_reference.json / vanilla_reference_multi.json 참고.",
        solo = Json.object(StageOverrides.solo),
        multi = Json.object(StageOverrides.multi),
    })
    Json.write_file(C.STAGE_OVERRIDES_PATH, payload)
end

local function EnsureVanillaReferenceFile()
    local existing = io.open(C.VANILLA_REF_PATH, "r")
    if existing then
        existing:close()
    else
        pcall(function()
            local ref = Json.object({
                _guide = "바닐라 솔로 40개 스테이지 원본 프리셋 참고용 파일입니다. 원하는 스테이지 블록을 stage_overrides.json의 solo 또는 multi 안에 복사해 수정할 수 있습니다.",
                _field_names = Json.object({
                    MapAreaSize = "맵 구역 크기 (0=특대, 1=대형5x5, 2=중형4x4, 3=소형3x3)",
                    RainAreaAmount = "비 구역 수 (0~30)",
                    LightDistance = "광원 거리",
                    HideObjectDistance = "은신처 거리",
                    DeadBodyDistance = "시체 거리",
                    TrapHoleAmountByArea = "구역당 함정 구멍 수",
                    TrapSoundDistance = "소리 함정 거리",
                    TrapHandDistance = "손 함정 거리",
                    ItemBoxTrapProbability = "아이템 상자 함정 확률 (0.0~1.0)",
                    Bug_SpiderWebDistance = "거미줄 거리",
                    Bug_HitomayuDistance = "히토마유 거리",
                    Bug_SnailDistance = "달팽이 거리",
                    SpawnGimick_ShopMirror = "상점 거울 생성 (true/false)",
                    SpawnGimick_LifSpring = "생명의 샘 생성 (true/false)",
                    SpawnGimick_OptionCalta = "카루타 제단 생성 (true/false)",
                    SpawnGimick_KarakuriDoll = "카라쿠리 인형 생성 (true/false)",
                    SpawnGimick_LifeCandle = "생명의 촛불 생성 (true/false)",
                    SpawnGimick_TeruTeru = "테루테루 생성 (true/false)",
                    MagatamaSetting = "곡옥 방 배열 ({Door, Floor(4~8=멀티협동기믹), Enemy, Magatama})",
                    MovableEnemies = "배회자 ID 배열",
                    ShadowsAmount = "그림자 수",
                    TraumaSpawnTiming = "트라우마 출현 타이밍 (-1=없음)",
                    ItemPribability = "아이템 가중치 맵",
                }),
                presets = Json.object(StagePresets),
            })
            Json.write_file(C.VANILLA_REF_PATH, ref)
        end)
    end
    local existingM = io.open(C.VANILLA_REF_MULTI_PATH, "r")
    if existingM then
        existingM:close()
    else
        pcall(function()
            local refM = Json.object({
                _guide = "바닐라 멀티(UE 5.8.3 DataTable_MapGenerate_Multi) 40개 스테이지 원본 프리셋 참고용 파일입니다.",
                presets = Json.object(StagePresetsMulti),
            })
            Json.write_file(C.VANILLA_REF_MULTI_PATH, refM)
        end)
    end
end

local function LoadPersistentFiles()
I18n.Init(Config)
    local cfg = Json.read_file(C.CONFIG_PATH)
    if type(cfg) == "table" then
        Config.mode = tonumber(cfg.mode) or 0
        Config.stageCount = tonumber(cfg.stageCount) or 0
        Config.ruleMode = tonumber(cfg.ruleMode) or 0
        Config.seedRule = tonumber(cfg.seedRule) or 0
        Config.deathRule = tonumber(cfg.deathRule) or 0
        Config.multiGimmickMode = tonumber(cfg.multiGimmickMode) or 0
        Config.multiCarryover = tonumber(cfg.multiCarryover) or 0
        if cfg.multiExpandMode ~= nil then
            Config.multiExpandMode = tonumber(cfg.multiExpandMode) or 0
        end
        if cfg.lateJoinWarpMode ~= nil then
            Config.lateJoinWarpMode = tonumber(cfg.lateJoinWarpMode) or 0
        end
        if cfg.lateJoinSpawnMode ~= nil then
            local lsm = math.floor(tonumber(cfg.lateJoinSpawnMode) or 0)
            if lsm < 0 or lsm > 2 then lsm = 0 end
            Config.lateJoinSpawnMode = lsm
        end
        if cfg.lateJoinLobbyMode ~= nil then
            Config.lateJoinLobbyMode = tonumber(cfg.lateJoinLobbyMode) or 0
        end
        if cfg.blockInStageJoin ~= nil then
            Config.blockInStageJoin = (tonumber(cfg.blockInStageJoin) == 0) and 0 or 1
        end
        if cfg.allowVersionMismatch ~= nil then
            Config.allowVersionMismatch = (tonumber(cfg.allowVersionMismatch) == 1) and 1 or 0
        end
        if cfg.maxLobbyPlayers ~= nil then
            Config.maxLobbyPlayers = ClampMaxLobbyPlayers(cfg.maxLobbyPlayers)
        elseif cfg.maxLobbyPlayersIdx ~= nil then
            Config.maxLobbyPlayersIdx = tonumber(cfg.maxLobbyPlayersIdx) or 0
            Config.maxLobbyPlayers = ClampMaxLobbyPlayers(C.MAX_LOBBY_VALUES[Config.maxLobbyPlayersIdx] or 4)
        end
        if cfg.maxLobbyPlayersIdx ~= nil then
            Config.maxLobbyPlayersIdx = tonumber(cfg.maxLobbyPlayersIdx) or 0
        end
        if cfg.stageGimmickMode ~= nil then
            local sg = math.floor(tonumber(cfg.stageGimmickMode) or 0)
            if sg < 0 or sg > 3 then sg = 0 end
            Config.stageGimmickMode = sg
        end
        if cfg.normalStageGimmickEnabled ~= nil then
            Config.normalStageGimmickEnabled = (tonumber(cfg.normalStageGimmickEnabled) == 1) and 1 or 0
        end
        if cfg.marathonStageGimmickEnabled ~= nil then
            local mg = math.floor(tonumber(cfg.marathonStageGimmickEnabled) or 0)
            if mg < 0 or mg > 2 then mg = 0 end
            Config.marathonStageGimmickEnabled = mg
        end
        Config.customStageGimmick = StageGimmickMod.NormalizeSettings(cfg.customStageGimmick, cfg.stageGimmickMode)
        Config.normalStageGimmick = StageGimmickMod.NormalizeSettings(cfg.normalStageGimmick)
        if cfg.showTooltips ~= nil then
            Config.showTooltips = (tonumber(cfg.showTooltips) == 0) and 0 or 1
        end
        if cfg.modLanguage ~= nil then
            local ml = math.floor(tonumber(cfg.modLanguage) or 0)
            if ml < 0 or ml > 5 then ml = 0 end
            Config.modLanguage = ml
        end
        if cfg.dynamicRoomTitleMode ~= nil then
            Config.dynamicRoomTitleMode = tonumber(cfg.dynamicRoomTitleMode) or 0
        end
        if cfg.autoTranslateRoomTitle ~= nil then
            Config.autoTranslateRoomTitle = (tonumber(cfg.autoTranslateRoomTitle) == 0) and 0 or 1
        end
        if cfg.autoTranslateChat ~= nil then
            Config.autoTranslateChat = tonumber(cfg.autoTranslateChat) or 0
        end
        if cfg.customPresetSource ~= nil then
            local cps = tonumber(cfg.customPresetSource) or 0
            if cps < 0 or cps > 2 then cps = 0 end
            Config.customPresetSource = cps
        end
        if cfg.guestPerfMode ~= nil then
            local gp = tonumber(cfg.guestPerfMode) or 1
            if gp < 0 or gp > 2 then gp = 1 end
            Config.guestPerfMode = gp
        end
        if cfg.lowSpecPerfMode ~= nil then
            local lp = tonumber(cfg.lowSpecPerfMode) or 0
            if lp < 0 or lp > 2 then lp = 0 end
            Config.lowSpecPerfMode = lp
        end
        if cfg.voiceQualityMode ~= nil then
            local vq = tonumber(cfg.voiceQualityMode) or 1
            if vq < 0 or vq > 2 then vq = 1 end
            Config.voiceQualityMode = vq
        end
        if cfg.voiceNoiseGate ~= nil then
            local ng = tonumber(cfg.voiceNoiseGate) or 2
            if ng < 0 or ng > 3 then ng = 2 end
            Config.voiceNoiseGate = ng
        end
        if cfg.voicePttMode ~= nil then
            Config.voicePttMode = (tonumber(cfg.voicePttMode) == 1) and 1 or 0
        end
        if cfg.resultWaitAutoSkipSec ~= nil then
            local rs = math.floor((tonumber(cfg.resultWaitAutoSkipSec) or 30) + 0.5)
            if rs < 0 then rs = 0 elseif rs > 300 then rs = 300 end
            Config.resultWaitAutoSkipSec = rs
        end
        if cfg.verboseLog ~= nil then
            Config.verboseLog = (tonumber(cfg.verboseLog) == 1) and 1 or 0
        end
        VerboseLogEnabled = (Config.verboseLog == 1)
        if ENABLE_STAGE_TABLE_OVERRIDES then
            if cfg.applyStageOverrides ~= nil then
                Config.applyStageOverrides = tonumber(cfg.applyStageOverrides) or 0
            end
            if cfg.stageOverrideScope ~= nil then
                Config.stageOverrideScope = tonumber(cfg.stageOverrideScope) or 0
            end
        else
            Config.applyStageOverrides = 0
        end
        if type(cfg.course) == "table" then
            Config.course = {}
            for _, v in ipairs(cfg.course) do
                local n = tonumber(v)
                if n and C.STAGE_NAMES[n] then Config.course[#Config.course + 1] = n end
            end
        end
    end
    local rec = Json.read_file(C.RECORDS_PATH)
    if type(rec) == "table" then
        Records.courseClears = tonumber(rec.courseClears) or 0
        Records.bestCourseTime = tonumber(rec.bestCourseTime)
        Records.endlessBestFloors = tonumber(rec.endlessBestFloors) or 0
        Records.endlessBestTime = tonumber(rec.endlessBestTime)
    end
    if ENABLE_STAGE_TABLE_OVERRIDES then
        local ov = Json.read_file(C.STAGE_OVERRIDES_PATH)
        if type(ov) == "table" and (type(ov.solo) == "table" or type(ov.multi) == "table") then
            StageOverrides = NormalizeStageOverridesTable(ov)
        else
            StageOverrides = NormalizeStageOverridesTable(ov)
            SaveStageOverrides()
        end
        EnsureVanillaReferenceFile()
    else
        Config.applyStageOverrides = 0
        StageOverrides = { solo = {}, multi = {} }
    end
end

local function SaveConfig()
    Json.write_file(C.CONFIG_PATH, Config)
end

local function SaveRecords()
    Json.write_file(C.RECORDS_PATH, Records)
end

local function ReadSuspend()
    return Json.read_file(C.SUSPEND_PATH)
end

local function SaveSuspend(data)
    Json.write_file(C.SUSPEND_PATH, data)
end

local function ClearSuspend()
    os.remove(C.SUSPEND_PATH)
end

LoadPersistentFiles()
I18n.Init(Config)

-- Runtime state
local RT = {} -- Consolidated runtime state
RT.ActiveRun = nil
RT.VanillaPauseBackup = nil
RT.PendingApplyFloor = nil
RT.PendingRetryRestore = false
RT.PendingStartFromWCG = false
RT.PendingSingleTestFromWCG = false
RT.PendingPresetCaptureKey = nil
RT.PendingPresetCaptureLabel = nil
RT.LastFocusBtnAddr = nil
RT.LastWcgTabIndex = 0
RT.LastMagFloorVal = 0
RT.VanillaMagDiscText = nil
RT.LastUnlockedWlsAddr = nil
RT.LastWlsExtraIdx = 0
RT.LastWlsLsIdx = 0
RT.ActiveWLS = nil -- cached open Widget_LevelSelect_C + Normal Stage Gimmick tab refs
RT.WlsDialKeyByAddr = {}
RT.WlsBtnKeyByAddr  = {}
RT.LastWlsGimmickBtnPressed = false
RT.LastWlsFocusBtnAddr = nil
RT.ActiveOpt = nil -- cached open Widget_OptionMenu_C + Sound Settings injected voice dial refs
RT.OptDialKeyByAddr = {}
RT.LastOptDialStepAddr = nil
RT.LastOptDialStepAt = 0
RT.ActiveWCG = nil -- cached open Widget_CustomGame_C + child widget refs
RT.DialKeyByAddr = {}
RT.BtnKeyByAddr  = {}
RT.LastClickTime = 0
RT.LastTabBtnPressed = false
RT.LastStageTabBtnPressed = false
RT.HookedFunctions = {}
RT.ModOutdated = false
RT.LatestVersionTag = ""
RT.LastOutdatedNotifyAt = -999
RT.VerCheckSettled = false
RT.VerCheckRetryTriggered = false

-- =============================================================================
-- Formatting & Utility Helpers
-- =============================================================================
local function FormatTime(sec)
    sec = math.max(0, tonumber(sec) or 0)
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = math.floor(sec % 60)
    if h > 0 then
        return string.format("%02d:%02d:%02d", h, m, s)
    end
    return string.format("%02d:%02d", m, s)
end

local function StageName(lvl)
    if C.STAGE_NAMES[lvl] then return T(C.STAGE_NAMES[lvl]) end
    local extra = {
        [0]  = "타이틀",
        [1]  = "프롤로그",
        [2]  = "거점 1",
        [3]  = "거점 2",
        [9]  = "나락 (보스전)",
        [13] = "신주 (최종보스)",
        [14] = "몽현 (비밀의 방)",
        [17] = "DLC 1-2",
    }
    return extra[lvl] and T(extra[lvl]) or ("Stage " .. tostring(lvl))
end

local function DiffName(d)
    return C.DIFF_NAMES[d] and T(C.DIFF_NAMES[d]) or tostring(d)
end

local function SafeIsValidImpl(obj)
    return type(obj.IsValid) == "function" and obj:IsValid() == true
end

local function SafeIsValid(obj)
    if obj == nil then return false end
    local ok, res = pcall(SafeIsValidImpl, obj)
    return ok and res
end

local function IsNotCdoObject(obj)
    if not SafeIsValid(obj) then return false end
    local ok, fn = pcall(function() return obj:GetFullName() end)
    if (not ok) or type(fn) ~= "string" or fn == "" then return false end
    return not fn:find("Default__", 1, true)
end

local function FindLiveSingleton(className)
    local obj = FindFirstOf(className)
    if IsNotCdoObject(obj) then return obj end
    local all = FindAllOf(className)
    if type(all) == "table" then
        for _, cand in ipairs(all) do
            if IsNotCdoObject(cand) then return cand end
        end
    end
    return nil
end

local function GetGameInstance()
    if SafeIsValid(RT.CachedGI) then return RT.CachedGI end
    local gi = FindLiveSingleton("GameInstance_ShadowCorridor2_C")
    if SafeIsValid(gi) then
        RT.CachedGI = gi
        return gi
    end
    return nil
end

local function IsActorAliveFast(actor)
    if not SafeIsValid(actor) then return false end
    local ok, dying = pcall(function() return actor.bActorIsBeingDestroyed == true end)
    return not (ok and dying)
end

local function GetGameState()
    local now = os.clock()
    if RT.CachedGS and (now - (RT.CachedGSAt or 0)) < 1.5 and IsActorAliveFast(RT.CachedGS) then
        return RT.CachedGS
    end
    local gs = FindLiveSingleton("GameState_ShadowCorridor2_C")
    if SafeIsValid(gs) then
        RT.CachedGS = gs
        RT.CachedGSAt = now
        return gs
    end
    RT.CachedGS = nil
    return nil
end

local function GetUIManager()
    local gi = GetGameInstance()
    if gi and SafeIsValid(gi.UIManager) then return gi.UIManager end
    local now = os.clock()
    if RT.CachedUI and (now - (RT.CachedUIAt or 0)) < 1.5 and IsActorAliveFast(RT.CachedUI) then
        return RT.CachedUI
    end
    local ui = FindLiveSingleton("BP_UIMAnager_C")
    if SafeIsValid(ui) then
        RT.CachedUI = ui
        RT.CachedUIAt = now
        return ui
    end
    RT.CachedUI = nil
    return nil
end

local CachedNetLib = nil
local function IsMultiplayer(worldCtx)
    local res = false
    pcall(function()
        if not SafeIsValid(CachedNetLib) then
            CachedNetLib = StaticFindObject("/Script/ShadowCorridor2.Default__SC2NetLibrary")
        end
        local ctx = worldCtx
        if not SafeIsValid(ctx) then ctx = GetGameState() end
        if not SafeIsValid(ctx) then ctx = GetGameInstance() end
        if SafeIsValid(CachedNetLib) and SafeIsValid(ctx) then
            res = CachedNetLib:SC2_IsMultiplayer(ctx) == true
        end
        if not res then
            local sub = FindFirstOf("SC2SessionSubsystem")
            if SafeIsValid(sub) and sub:SC2_IsInLobby() == true then
                res = true
            end
        end
    end)
    return res
end

local function IsRoomHost()
    local gi = GetGameInstance()
    if not IsMultiplayer(gi) then
        return true
    end
    if MultiExpand and MultiExpand.IsLobbyRecycleHost and MultiExpand.IsLobbyRecycleHost() then
        return true
    end
    -- Fail-closed in multiplayer: Guest must NEVER pass IsRoomHost()!
    local isHost = false
    pcall(function()
        local sub = FindFirstOf("SC2SessionSubsystem")
        if SafeIsValid(sub) and sub:SC2_IsRoomHost() == true then
            isHost = true
        end
    end)
    if isHost then return true end
    -- Fallback if Host recycled/left EOS lobby while ListenServer is still alive: check UE Net Authority!
    pcall(function()
        local pcs = FindAllOf("SC2PlayerController")
        if type(pcs) == "table" then
            for _, pc in ipairs(pcs) do
                if SafeIsValid(pc) and pc:IsLocalController() == true then
                    if pc:HasAuthority() == true then
                        isHost = true
                    end
                    break
                end
            end
        end
    end)
    return isHost
end

-- Injects UE 5.8 co-op Magatama Floor gimmicks (4..8) into Struct_MapGenerateData.MagatamaSetting
-- Called BEFORE SC2_BroadcastLoadLevelStream exports CustomgameText so even vanilla guests receive them!
local function ApplyMultiMagatamaGimmicks(mgStruct, multiMode)
    if not mgStruct or not multiMode or multiMode <= 0 then return end
    pcall(function()
        local arr = mgStruct[P.MG_MAG]
        if not arr then return end
        local list = {}
        arr:ForEach(function(_, elem)
            local m = elem:get()
            list[#list + 1] = {
                Door = tonumber(m[P.MAG_DOOR]) or 0,
                Floor = tonumber(m[P.MAG_FLOOR]) or 0,
                Enemy = tonumber(m[P.MAG_ENEMY]) or 0,
                Magatama = tonumber(m[P.MAG_MAG]) or 0,
            }
        end)
        local n = #list
        if n == 0 then return end

        local targetCount
        if multiMode == 1 then
            targetCount = math.min(#C.MULTI_FLOOR_GIMMICKS, math.max(1, math.ceil(n / 2)))
        else
            targetCount = math.min(#C.MULTI_FLOOR_GIMMICKS, n)
        end

        -- Shuffle distinct co-op gimmick types (4..8) and target room indices
        local gimmicks = DeepCopy(C.MULTI_FLOOR_GIMMICKS)
        for i = #gimmicks, 2, -1 do
            local j = math.random(1, i)
            gimmicks[i], gimmicks[j] = gimmicks[j], gimmicks[i]
        end
        local idxs = {}
        for i = 1, n do idxs[i] = i end
        for i = n, 2, -1 do
            local j = math.random(1, i)
            idxs[i], idxs[j] = idxs[j], idxs[i]
        end

        for k = 1, targetCount do
            local slot = list[idxs[k]]
            slot.Floor = gimmicks[k]
            slot.Enemy = 0
        end

        local outArr = {}
        for i, m in ipairs(list) do
            outArr[i] = {
                [P.MAG_DOOR]  = m.Door,
                [P.MAG_FLOOR] = m.Floor,
                [P.MAG_ENEMY] = m.Enemy,
                [P.MAG_MAG]   = m.Magatama,
            }
        end
        mgStruct[P.MG_MAG] = outArr
        Log("Applied %d multiplayer co-op Magatama gimmicks (mode=%d, totalRooms=%d)", targetCount, multiMode, n)
    end)
end

local function Notify(msg, colorByte)
    pcall(function()
        local ui = GetUIManager()
        if ui and SafeIsValid(ui) then
            ui:DisplayNotifyText(FText(msg), colorByte or 0, false)
        end
    end)
end

local function SetWidgetText(tb, str)
    if not SafeIsValid(tb) then return end
    pcall(function()
        tb:SetText(FText(str))
    end)
end

local function SetTabColor(tb, isActive)
    if not SafeIsValid(tb) then return end
    pcall(function()
        -- Active = warm white (1,1,1,1), Inactive = dimmed gray (0.45,0.45,0.45,1)
        local c = isActive
            and { SpecifiedColor = { R = 1.0, G = 1.0, B = 1.0, A = 1.0 }, ColorUseRule = 0 }
            or  { SpecifiedColor = { R = 0.45, G = 0.45, B = 0.45, A = 1.0 }, ColorUseRule = 0 }
        tb:SetColorAndOpacity(c)
    end)
end

-- =============================================================================
-- Struct Serialization Helpers (MapGenerateData & MarasonPauseData)
-- =============================================================================
local function ReadByteArray(tarr)
    local out = {}
    if not tarr then return out end
    pcall(function()
        tarr:ForEach(function(_, elem)
            out[#out + 1] = tonumber(elem:get()) or 0
        end)
    end)
    return out
end

local function ReadInvArray(tarr)
    local out = {}
    if not tarr then return out end
    pcall(function()
        tarr:ForEach(function(_, elem)
            local s = elem:get()
            out[#out + 1] = {
                item = tonumber(s[P.INV_ITEM]) or 0,
                amount = tonumber(s[P.INV_AMT]) or 0,
                endurance = tonumber(s[P.INV_END]) or 0.0,
            }
        end)
    end)
    return out
end

local function WriteInvArray(structObj, propName, list)
    local tbl = {}
    for i, it in ipairs(list or {}) do
        tbl[i] = {
            [P.INV_ITEM] = tonumber(it.item) or 0,
            [P.INV_AMT]  = tonumber(it.amount) or 0,
            [P.INV_END]  = tonumber(it.endurance) or 0.0,
        }
    end
    structObj[propName] = tbl
end

local function ReadMagatamaArray(tarr)
    local out = {}
    if not tarr then return out end
    pcall(function()
        tarr:ForEach(function(_, elem)
            local s = elem:get()
            out[#out + 1] = {
                Door     = tonumber(s[P.MAG_DOOR]) or 0,
                Floor    = tonumber(s[P.MAG_FLOOR]) or 0,
                Enemy    = tonumber(s[P.MAG_ENEMY]) or 0,
                Magatama = tonumber(s[P.MAG_MAG]) or 0,
            }
        end)
    end)
    return out
end

local function ReadItemMap(tmap)
    local out = {}
    if not tmap then return out end
    pcall(function()
        tmap:ForEach(function(k, v)
            local ki = tonumber(k:get())
            local vi = tonumber(v:get())
            if ki ~= nil and vi ~= nil then
                out[tostring(ki)] = vi
            end
        end)
    end)
    return out
end

local function ReadMapGenerateData(mg)
    local d = {}
    pcall(function()
        d.MapAreaSize             = tonumber(mg[P.MG_AREA]) or 1
        d.RainAreaAmount          = tonumber(mg[P.MG_RAIN]) or 0
        d.LightDistance           = tonumber(mg[P.MG_LIGHT]) or 1200.0
        d.HideObjectDistance      = tonumber(mg[P.MG_HIDE]) or 2600.0
        d.DeadBodyDistance        = tonumber(mg[P.MG_DEAD]) or 3000.0
        d.TrapHoleAmountByArea    = tonumber(mg[P.MG_HOLE]) or 0
        d.TrapSoundDistance       = tonumber(mg[P.MG_SOUND]) or 0.0
        d.TrapHandDistance        = tonumber(mg[P.MG_HAND]) or 0.0
        d.ItemBoxTrapProbability  = tonumber(mg[P.MG_BOX]) or 0.0
        d.Bug_SpiderWebDistance   = tonumber(mg[P.MG_WEB]) or 0.0
        d.Bug_HitomayuDistance    = tonumber(mg[P.MG_MOTH]) or 0.0
        d.Bug_SnailDistance       = tonumber(mg[P.MG_SNAIL]) or 0.0
        d.SpawnGimick_ShopMirror  = mg[P.MG_SHOP] == true
        d.SpawnGimick_LifSpring   = mg[P.MG_SPRING] == true
        d.SpawnGimick_OptionCalta = mg[P.MG_CALTA] == true
        d.SpawnGimick_KarakuriDoll= mg[P.MG_DOLL] == true
        d.SpawnGimick_LifeCandle  = mg[P.MG_CANDLE] == true
        d.SpawnGimick_TeruTeru    = mg[P.MG_TERU] == true
        d.MagatamaSetting         = ReadMagatamaArray(mg[P.MG_MAG])
        d.MovableEnemies          = ReadByteArray(mg[P.MG_ENEMY])
        d.ShadowsAmount           = tonumber(mg[P.MG_SHAD]) or 0
        d.TraumaSpawnTiming       = tonumber(mg[P.MG_TRAUMA]) or 5
        d.ItemPribability         = ReadItemMap(mg[P.MG_ITEMS])
    end)
    return d
end

local function WriteMapGenerateData(mg, d, includeItems, allowEmptyItems)
    if not mg or not d then return end
    pcall(function()
        if d.MapAreaSize ~= nil then mg[P.MG_AREA] = tonumber(d.MapAreaSize) or 1 end
        if d.RainAreaAmount ~= nil then mg[P.MG_RAIN] = tonumber(d.RainAreaAmount) or 0 end
        if d.LightDistance ~= nil then mg[P.MG_LIGHT] = tonumber(d.LightDistance) or 0.0 end
        if d.HideObjectDistance ~= nil then mg[P.MG_HIDE] = tonumber(d.HideObjectDistance) or 0.0 end
        if d.DeadBodyDistance ~= nil then mg[P.MG_DEAD] = tonumber(d.DeadBodyDistance) or 0.0 end
        if d.TrapHoleAmountByArea ~= nil then mg[P.MG_HOLE] = tonumber(d.TrapHoleAmountByArea) or 0 end
        if d.TrapSoundDistance ~= nil then mg[P.MG_SOUND] = tonumber(d.TrapSoundDistance) or 0.0 end
        if d.TrapHandDistance ~= nil then mg[P.MG_HAND] = tonumber(d.TrapHandDistance) or 0.0 end
        if d.ItemBoxTrapProbability ~= nil then mg[P.MG_BOX] = tonumber(d.ItemBoxTrapProbability) or 0.0 end
        if d.Bug_SpiderWebDistance ~= nil then mg[P.MG_WEB] = tonumber(d.Bug_SpiderWebDistance) or 0.0 end
        if d.Bug_HitomayuDistance ~= nil then mg[P.MG_MOTH] = tonumber(d.Bug_HitomayuDistance) or 0.0 end
        if d.Bug_SnailDistance ~= nil then mg[P.MG_SNAIL] = tonumber(d.Bug_SnailDistance) or 0.0 end
        if d.SpawnGimick_ShopMirror ~= nil then mg[P.MG_SHOP] = d.SpawnGimick_ShopMirror == true end
        if d.SpawnGimick_LifSpring ~= nil then mg[P.MG_SPRING] = d.SpawnGimick_LifSpring == true end
        if d.SpawnGimick_OptionCalta ~= nil then mg[P.MG_CALTA] = d.SpawnGimick_OptionCalta == true end
        if d.SpawnGimick_KarakuriDoll ~= nil then mg[P.MG_DOLL] = d.SpawnGimick_KarakuriDoll == true end
        if d.SpawnGimick_LifeCandle ~= nil then mg[P.MG_CANDLE] = d.SpawnGimick_LifeCandle == true end
        if d.SpawnGimick_TeruTeru ~= nil then mg[P.MG_TERU] = d.SpawnGimick_TeruTeru == true end
        if d.ShadowsAmount ~= nil then mg[P.MG_SHAD] = tonumber(d.ShadowsAmount) or 0 end
        if d.TraumaSpawnTiming ~= nil then mg[P.MG_TRAUMA] = tonumber(d.TraumaSpawnTiming) or -1 end

        if type(d.MagatamaSetting) == "table" and (#d.MagatamaSetting > 0 or allowEmptyItems == true) then
            local mArr = {}
            for i, m in ipairs(d.MagatamaSetting) do
                mArr[i] = {
                    [P.MAG_DOOR]  = tonumber(m.Door) or 0,
                    [P.MAG_FLOOR] = tonumber(m.Floor) or 0,
                    [P.MAG_ENEMY] = tonumber(m.Enemy) or 0,
                    [P.MAG_MAG]   = tonumber(m.Magatama) or 0,
                }
            end
            mg[P.MG_MAG] = mArr
        end

        if type(d.MovableEnemies) == "table" then
            local eArr = {}
            for i, e in ipairs(d.MovableEnemies) do
                eArr[i] = tonumber(e) or 0
            end
            mg[P.MG_ENEMY] = eArr
        end

        if includeItems ~= false and type(d.ItemPribability) == "table" then
            local hasAny = false
            for _ in pairs(d.ItemPribability) do hasAny = true break end
            if hasAny or allowEmptyItems == true then
                local imap = mg[P.MG_ITEMS]
                if imap and type(imap.Empty) == "function" and type(imap.Add) == "function" then
                    pcall(function()
                        imap:Empty()
                        for k, v in pairs(d.ItemPribability) do
                            local ki = tonumber(k)
                            local vi = tonumber(v)
                            if ki ~= nil and vi ~= nil then
                                imap:Add(ki, vi)
                            end
                        end
                    end)
                end
            end
        end
    end)
end

local function ReadPauseData(mp)
    local d = {}
    pcall(function()
        d.isPaused    = mp[P.MP_PAUSED] == true
        d.level       = tonumber(mp[P.MP_LEVEL]) or 4
        d.difficulty  = tonumber(mp[P.MP_DIFF]) or 1
        d.time        = tonumber(mp[P.MP_TIME]) or 0.0
        d.health      = tonumber(mp[P.MP_HP]) or 100.0
        d.life        = tonumber(mp[P.MP_LIFE]) or 3
        d.souls       = tonumber(mp[P.MP_SOULS]) or 0
        d.invUse      = ReadInvArray(mp[P.MP_INV_USE])
        d.invPassive  = ReadInvArray(mp[P.MP_INV_PAS])
        d.invLight    = ReadInvArray(mp[P.MP_INV_LGT])
        d.calta       = ReadByteArray(mp[P.MP_CALTA])
        d.caltaLocked = ReadByteArray(mp[P.MP_CALTA_L])
        d.cMag        = mp[P.MP_C_MAG] == true
        d.cKiz        = mp[P.MP_C_KIZ] == true
        d.cCnd        = mp[P.MP_C_CND] == true
        d.cAma        = mp[P.MP_C_AMA] == true
        d.healthMax   = tonumber(mp[P.MP_HPMAX]) or 100.0
        d.coffe       = tonumber(mp[P.MP_COFFE]) or 0
        d.lifeSteel   = tonumber(mp[P.MP_LSTEEL]) or 0
        d.hokenSouls  = tonumber(mp[P.MP_HOKEN]) or 0
    end)
    return d
end

local function WritePauseData(mp, d)
    if not mp or not d then return end
    pcall(function()
        mp[P.MP_PAUSED] = d.isPaused == true
        mp[P.MP_LEVEL]  = tonumber(d.level) or 4
        mp[P.MP_DIFF]   = tonumber(d.difficulty) or 1
        mp[P.MP_TIME]   = tonumber(d.time) or 0.0
        mp[P.MP_HP]     = tonumber(d.health) or 100.0
        mp[P.MP_LIFE]   = tonumber(d.life) or 3
        mp[P.MP_SOULS]  = tonumber(d.souls) or 0
        WriteInvArray(mp, P.MP_INV_USE, d.invUse)
        WriteInvArray(mp, P.MP_INV_PAS, d.invPassive)
        WriteInvArray(mp, P.MP_INV_LGT, d.invLight)
        mp[P.MP_CALTA]   = d.calta or {}
        mp[P.MP_CALTA_L] = d.caltaLocked or {}
        mp[P.MP_C_MAG]   = d.cMag == true
        mp[P.MP_C_KIZ]   = d.cKiz == true
        mp[P.MP_C_CND]   = d.cCnd == true
        mp[P.MP_C_AMA]   = d.cAma == true
        mp[P.MP_HPMAX]   = tonumber(d.healthMax) or 100.0
        mp[P.MP_COFFE]   = tonumber(d.coffe) or 0
        mp[P.MP_LSTEEL]  = tonumber(d.lifeSteel) or 0
        mp[P.MP_HOKEN]   = tonumber(d.hokenSouls) or 0
    end)
end

-- =============================================================================
-- Normal Stage Preset Override System (Live UDataTable Patch + Lossless Restore)
-- =============================================================================
local function StagePresetKey(lvl, diff)
    return (C.STAGE_DT_PREFIX[lvl] or "Level1") .. "_" .. (C.DIFF_SUFFIX[diff] or "N")
end

local function FormatPresetKeyKorean(rowKey)
    local prefix, suf = tostring(rowKey):match("^(.+)_([ENHV])$")
    if not prefix or not suf then return tostring(rowKey) end
    local lvlName = prefix
    for lvl, p in pairs(C.STAGE_DT_PREFIX) do
        if p == prefix then lvlName = StageName(lvl); break end
    end
    local diffName = suf
    for d, s in pairs(C.DIFF_SUFFIX) do
        if s == suf then diffName = DiffName(d); break end
    end
    return string.format("%s[%s]", lvlName, diffName)
end

local function CountStageOverrides()
    local s, m = 0, 0
    for _ in pairs(StageOverrides.solo) do s = s + 1 end
    for _ in pairs(StageOverrides.multi) do m = m + 1 end
    return s + m, s, m
end

local function GetOverrideForBucket(rowKey, isMulti)
    local bucket = isMulti and StageOverrides.multi or StageOverrides.solo
    return bucket[rowKey]
end

local function SetOverrideByScope(rowKey, dataTbl, scope)
    scope = scope or Config.stageOverrideScope or 0
    if scope == 0 or scope == 1 then
        StageOverrides.solo[rowKey] = dataTbl and DeepCopy(dataTbl) or nil
    end
    if scope == 0 or scope == 2 then
        StageOverrides.multi[rowKey] = dataTbl and DeepCopy(dataTbl) or nil
    end
end

-- NEVER call LoadAsset() inside UE4SS hooks (StaticLoadObject deadlocks the Lua/hook mutex)!
-- Always use StaticFindObject for live tables + pre-extracted StagePresets/StagePresetsMulti tables!
local function FindMapGenerateTable(isMulti)
    local path = isMulti and C.DT_MULTI_PATH or C.DT_SOLO_PATH
    local dt = StaticFindObject(path)
    if SafeIsValid(dt) then return dt end
    return nil
end

local function SyncDataTableWithOverrides(dt, tag, inMultiSession)
    if not ENABLE_STAGE_TABLE_OVERRIDES then return 0, false end
    if not SafeIsValid(dt) then return 0, false end
    -- NEVER patch DataTable_MapGenerate_Multi or apply presets during Multiplayer (prevents vanilla guest/host desync!)
    local shouldApply = (Config.applyStageOverrides == 1) and (tag == "solo") and (not inMultiSession)
    local verKey = tostring(TableOverrideVersion) .. ":" .. (shouldApply and "1" or "0")
    local addr = dt:GetAddress()
    if LastSyncedDtVersion[addr] == verKey then
        return 0, false
    end
    local backups = VanillaTableRows[tag]
    if not backups then
        backups = {}
        VanillaTableRows[tag] = backups
    end
    local bucket = StageOverrides.solo
    local applied = 0
    local okSync = pcall(function()
        if shouldApply then
            -- Apply every saved Solo override (backing up original vanilla row on first touch)
            for rowKey, ovData in pairs(bucket) do
                if type(ovData) == "table" then
                    local row = dt:FindRow(rowKey)
                    if row then
                        if not backups[rowKey] then
                            backups[rowKey] = ReadMapGenerateData(row)
                        end
                        WriteMapGenerateData(row, ovData, true)
                        applied = applied + 1
                    end
                end
            end
            -- Restore any previously modified row whose override was removed
            for rowKey, origData in pairs(backups) do
                if bucket[rowKey] == nil then
                    local row = dt:FindRow(rowKey)
                    if row then
                        WriteMapGenerateData(row, origData, true)
                    end
                end
            end
        else
            -- OFF or Multiplayer: restore all previously modified rows back to exact vanilla values
            for rowKey, origData in pairs(backups) do
                local row = dt:FindRow(rowKey)
                if row then
                    WriteMapGenerateData(row, origData, true)
                end
            end
        end
    end)
    if okSync then
        LastSyncedDtVersion[addr] = verKey
    end
    return applied, true
end

local function SyncAllStageDataTables(optExtraDt)
    if not ENABLE_STAGE_TABLE_OVERRIDES then return end
    local inMulti = IsMultiplayer(GetGameInstance())
    local soloDt = FindMapGenerateTable(false)
    local multiDt = FindMapGenerateTable(true)
    local nSolo, didS = SyncDataTableWithOverrides(soloDt, "solo", inMulti)
    local nMulti, didM = SyncDataTableWithOverrides(multiDt, "multi", inMulti)
    if SafeIsValid(optExtraDt) then
        local fn = ""
        pcall(function() fn = optExtraDt:GetFullName() end)
        if fn ~= "" then
            if fn:find("Multi", 1, true) then
                if optExtraDt ~= multiDt then
                    local n2, d2 = SyncDataTableWithOverrides(optExtraDt, "multi", inMulti)
                    nMulti = nMulti + n2; didM = didM or d2
                end
            else
                if optExtraDt ~= soloDt then
                    local n2, d2 = SyncDataTableWithOverrides(optExtraDt, "solo", inMulti)
                    nSolo = nSolo + n2; didS = didS or d2
                end
            end
        end
    end
    if (didS or didM) and (nSolo > 0 or nMulti > 0 or inMulti) then
        Log("Synced stage preset overrides (v=%d, apply=%d, inMulti=%s, solo=%d, multi=%d)",
            TableOverrideVersion, Config.applyStageOverrides, tostring(inMulti), nSolo, nMulti)
    end
end

local function GetSelectedStageDiffFromWCG(wcg)
    local lvl, diff, useSeed, seed = 4, 1, false, ""
    pcall(function()
        if SafeIsValid(wcg.UMG_ButtonDaialBase_Stage) then
            lvl = tonumber(wcg.UMG_ButtonDaialBase_Stage.LevelVal) or 4
        end
        if SafeIsValid(wcg.UMG_ButtonDaialBase_Dificulty) then
            diff = tonumber(wcg.UMG_ButtonDaialBase_Dificulty.DificultVal) or 1
        end
        if SafeIsValid(wcg.UMG_ButtonDaialBase_Zahyou) then
            useSeed = wcg.UMG_ButtonDaialBase_Zahyou["On/OfVal"] == true
        end
        if wcg.SeedString then
            seed = wcg.SeedString:ToString()
        end
    end)
    return lvl, diff, useSeed, seed
end

-- Reads effective MapGenerateData table for (rowKey, isMultiView) for live display & inline quick edits
-- Zero LoadAsset calls: uses saved override -> live DataTable (if already loaded) -> pre-extracted StagePresetsMulti/StagePresets!
local function GetEffectiveStagePresetData(rowKey, isMultiView)
    if ENABLE_STAGE_TABLE_OVERRIDES then
        local ov = GetOverrideForBucket(rowKey, isMultiView)
        if Config.applyStageOverrides == 1 and type(ov) == "table" then
            return DeepCopy(ov), true
        end
    end
    local dt = FindMapGenerateTable(isMultiView)
    if SafeIsValid(dt) then
        local row = dt:FindRow(rowKey)
        if row then
            return ReadMapGenerateData(row), false
        end
    end
    if isMultiView and StagePresetsMulti[rowKey] then
        local d = DeepCopy(StagePresetsMulti[rowKey])
        -- DataTable_MapGenerate_Multi leaves ItemPribability empty (uses solo default weights)
        if (not d.ItemPribability or not next(d.ItemPribability)) and StagePresets[rowKey] and StagePresets[rowKey].ItemPribability then
            d.ItemPribability = DeepCopy(StagePresets[rowKey].ItemPribability)
        end
        return d, false
    end
    if StagePresets[rowKey] then
        return DeepCopy(StagePresets[rowKey]), false
    end
    return {
        MapAreaSize = 2, RainAreaAmount = 0, TrapHoleAmountByArea = 3,
        ShadowsAmount = 0, TraumaSpawnTiming = -1,
        MagatamaSetting = {}, MovableEnemies = {},
    }, false
end

local function CountCoopGimmicksInData(d)
    local c = 0
    if type(d) == "table" and type(d.MagatamaSetting) == "table" then
        for _, m in ipairs(d.MagatamaSetting) do
            local fl = tonumber(m.Floor) or 0
            if fl >= 4 and fl <= 8 then c = c + 1 end
        end
    end
    return c
end

local function SetCoopGimmickCountOnData(d, desiredCount)
    if type(d) ~= "table" or type(d.MagatamaSetting) ~= "table" then return end
    local mags = d.MagatamaSetting
    local n = #mags
    if n == 0 then return end
    -- Clear existing co-op floors first
    for i = 1, n do
        local fl = tonumber(mags[i].Floor) or 0
        if fl >= 4 and fl <= 8 then
            mags[i].Floor = 0
        end
    end
    local target = math.min(n, math.min(#C.MULTI_FLOOR_GIMMICKS, math.max(0, tonumber(desiredCount) or 0)))
    for k = 1, target do
        mags[k].Floor = C.MULTI_FLOOR_GIMMICKS[k]
        mags[k].Enemy = 0
    end
end

local function FormatMagatamaFloorListRow(rowWidget)
    if not SafeIsValid(rowWidget) then return end
    pcall(function()
        local fv = tonumber(rowWidget.Setting_Floor) or 0
        if fv >= 4 and C.MULTI_FLOOR_LABELS[fv] and SafeIsValid(rowWidget.TextBlock_Floor) then
            SetWidgetText(rowWidget.TextBlock_Floor, T(C.MULTI_FLOOR_LABELS[fv]))
        end
    end)
end

local function RefreshMagatamaListCoopLabels(wcg, syncFloorVal)
    if not SafeIsValid(wcg) then return end
    pcall(function()
        if RT.VanillaMagDiscText == nil and SafeIsValid(wcg.TextBlock_MagatamaDisc_Text) then
            local okTxt, origTxt = pcall(function() return wcg.TextBlock_MagatamaDisc_Text:GetText():ToString() end)
            if okTxt and type(origTxt) == "string" and origTxt ~= "" then
                RT.VanillaMagDiscText = origTxt
            end
        end
        if SafeIsValid(wcg.UMG_ButtonDaialBase_Magatama_Floor) then
            local fv = tonumber(wcg.UMG_ButtonDaialBase_Magatama_Floor.Magatama_FloorVal) or 0
            if syncFloorVal then
                RT.LastMagFloorVal = fv
            end
            if fv >= 4 and C.MULTI_FLOOR_LABELS[fv] and SafeIsValid(wcg.UMG_ButtonDaialBase_Magatama_Floor.TextBlock_InDaial) then
                SetWidgetText(wcg.UMG_ButtonDaialBase_Magatama_Floor.TextBlock_InDaial, T(C.MULTI_FLOOR_LABELS[fv]))
            end
        end
        local sb = wcg.ScrollBox_MagatamaList
        if SafeIsValid(sb) then
            local cnt = tonumber(sb:GetChildrenCount()) or 0
            for i = 0, cnt - 1 do
                FormatMagatamaFloorListRow(sb:GetChildAt(i))
            end
        end
    end)
end

local function ShouldUseMultiPreset(ctx)
    local srcMode = tonumber(Config.customPresetSource) or 0
    if srcMode == 1 then return true end
    if srcMode == 2 then return false end
    return IsMultiplayer(ctx or GetGameInstance())
end

-- Reads live UDataTable row first (reflects latest Steam patches), falling back to pre-extracted Lua tables.
-- When wantMulti is true, loads DataTable_MapGenerate_Multi and fills its empty ItemPribability from Solo defaults.
local function ReadVanillaPresetRow(key, wantMulti)
    local data = nil
    local usedMulti = false
    if wantMulti then
        local dtMulti = FindMapGenerateTable(true)
        if SafeIsValid(dtMulti) then
            local rowM = nil
            pcall(function() rowM = dtMulti:FindRow(key) end)
            if rowM then
                data = ReadMapGenerateData(rowM)
                usedMulti = true
            end
        end
        if (not data) and StagePresetsMulti[key] then
            data = DeepCopy(StagePresetsMulti[key])
            usedMulti = true
        end
        if data and (not data.ItemPribability or not next(data.ItemPribability)) then
            local soloFill = nil
            local dtSolo = FindMapGenerateTable(false)
            if SafeIsValid(dtSolo) then
                local rowS = nil
                pcall(function() rowS = dtSolo:FindRow(key) end)
                if rowS then
                    local sd = ReadMapGenerateData(rowS)
                    if sd and sd.ItemPribability and next(sd.ItemPribability) then
                        soloFill = sd.ItemPribability
                    end
                end
            end
            if (not soloFill) and StagePresets[key] and StagePresets[key].ItemPribability then
                soloFill = DeepCopy(StagePresets[key].ItemPribability)
            end
            if soloFill then
                data.ItemPribability = soloFill
            end
        end
    end
    if not data then
        local dtSolo = FindMapGenerateTable(false)
        if SafeIsValid(dtSolo) then
            local rowS = nil
            pcall(function() rowS = dtSolo:FindRow(key) end)
            if rowS then
                data = ReadMapGenerateData(rowS)
            end
        end
        if (not data) and StagePresets[key] then
            data = DeepCopy(StagePresets[key])
        end
    end
    return data, usedMulti
end

local function LoadNormalStagePresetIntoWCG(wcg, forceMultiVanilla, jumpToBaseTab, isAutoLoad)
    if not SafeIsValid(wcg) then return false end
    SyncAllStageDataTables()
    local lvl, diff, useSeed, seed = GetSelectedStageDiffFromWCG(wcg)
    local key = StagePresetKey(lvl, diff)
    local isMultiView = (Config.stageOverrideScope == 2) or (Config.stageOverrideScope == 0 and IsMultiplayer(wcg))
    local gi = GetGameInstance()
    if not SafeIsValid(gi) then return false end

    local srcLabel
    local dataToLoad = nil

    if forceMultiVanilla then
        local usedMulti = false
        dataToLoad, usedMulti = ReadVanillaPresetRow(key, true)
        srcLabel = T(usedMulti and "멀티 기준 (MapGenerate_Multi)" or "바닐라 솔로 (폴백)")
    else
        local savedOv = GetOverrideForBucket(key, isMultiView)
        if Config.applyStageOverrides == 1 and type(savedOv) == "table" then
            dataToLoad = DeepCopy(savedOv)
            srcLabel = T(isMultiView and "저장된 멀티 프리셋" or "저장된 솔로 프리셋")
        else
            dataToLoad = GetEffectiveStagePresetData(key, isMultiView)
            srcLabel = T(isMultiView and "멀티 기준 (MapGenerate_Multi)" or "바닐라 솔로")
        end
    end

    local okLoad, errLoad = pcall(function()
        if not dataToLoad then error("preset not found: " .. key) end
        WriteMapGenerateData(gi.CurrentCustomgameSeting[P.CG_MAP], dataToLoad, true)
        wcg:TransMapGenerateDataToUI(gi.CurrentCustomgameSeting[P.CG_MAP], lvl, diff, useSeed, seed)
        RefreshMagatamaListCoopLabels(wcg, false)
    end)

    if okLoad then
        local magCnt = (dataToLoad and dataToLoad.MagatamaSetting) and #dataToLoad.MagatamaSetting or 0
        local coopCnt = CountCoopGimmicksInData(dataToLoad)
        if jumpToBaseTab then
            pcall(function()
                wcg.WidgetSwitcher_CustomGame:SetActiveWidgetIndex(0)
                wcg:BndEvt__Widget_CustomGame_Button_Tab_BaseSetting_K2Node_ComponentBoundEvent_0_OnButtonClickedEvent__DelegateSignature()
                RT.LastWcgTabIndex = 0
            end)
        end
        if isAutoLoad then
            Notify(T("멀티 테이블 자동 적용: %s [%s] (곡옥 %d / 협동 %d)", StageName(lvl), DiffName(diff), magCnt, coopCnt), 0)
        else
            Notify(T("%s [%s] %s 불러옴 (곡옥 %d / 협동 %d)", StageName(lvl), DiffName(diff), srcLabel, magCnt, coopCnt), 0)
        end
        Log("Loaded preset into WCG UI: %s (%s, mags=%d, coop=%d, jump=%s, auto=%s)",
            key, srcLabel, magCnt, coopCnt, tostring(jumpToBaseTab == true), tostring(isAutoLoad == true))
        return true
    else
        if not isAutoLoad then
            Notify(T("프리셋 불러오기 실패: ") .. key, 0)
        end
        Log("ERROR LoadNormalStagePresetIntoWCG(%s): %s", key, tostring(errLoad))
        return false
    end
end

local function EnsureMultiPresetForAdminCustom(gi, lvl, diff)
    if not SafeIsValid(gi) or not gi.CurrentCustomgameSeting then return false end
    if not ShouldUseMultiPreset(gi) then return false end
    if RT.AutoMultiPresetMode == "multi" then return false end -- preserve Host's manual Tab 0~6 edits!
    local key = StagePresetKey(lvl, diff)
    local data, usedMulti = ReadVanillaPresetRow(key, true)
    if not data then return false end
    local ok = pcall(function()
        local cg = gi.CurrentCustomgameSeting
        WriteMapGenerateData(cg[P.CG_MAP], data, true)
        cg[P.CG_LVL] = lvl
        cg[P.CG_DIFF] = diff
    end)
    if ok then
        Log("AdminCustom: Auto-applied %s preset for %s (mags=%d, coop=%d)",
            usedMulti and "MapGenerate_Multi" or "SoloFallback",
            key, #(data.MagatamaSetting or {}), CountCoopGimmicksInData(data))
    end
    return ok
end

local function LaunchNormalStageTest(wcg)
    if not SafeIsValid(wcg) then return end
    local gi = GetGameInstance()
    if not SafeIsValid(gi) then return end
    SyncAllStageDataTables()

    local lvl, diff = GetSelectedStageDiffFromWCG(wcg)
    local rowKey = StagePresetKey(lvl, diff)
    local tag = string.format("%s [%s]", StageName(lvl), DiffName(diff))
    local isMulti = IsMultiplayer(gi)
    local activeOv = GetOverrideForBucket(rowKey, isMulti)
    local hasOverride = (Config.applyStageOverrides == 1) and (activeOv ~= nil)

    -- Ensure single-stage test is never hijacked by Custom Marathon mode
    RT.ActiveRun = nil
    RT.PendingApplyFloor = nil
    RT.PendingRetryRestore = false

    if not isMulti and hasOverride then
        -- Solo + Saved Normal Stage Override -> Launch REAL Normal Stage (GAMEMODE_MAIN = 0) using patched DataTable_MapGenerate!
        pcall(function()
            local ui = GetUIManager()
            if SafeIsValid(ui) and SafeIsValid(ui.LevelSelectMenu) then
                ui.LevelSelectMenu:RemoveFromParent()
            end
            wcg:RemoveFromParent()
            RT.ActiveWCG = nil
        end)
        Notify(T("일반 스테이지 테스트 시작 (싱글 MainGame): ") .. tag, 0)
        Log("Launching Solo Normal Stage test (GAMEMODE_MAIN): %s (%s)", rowKey, tag)
        gi:LoadLevelStream(lvl, diff, GAMEMODE_MAIN, false, gi.CurrentCustomgameSeting, false, false, false)
    else
        -- Multiplayer (preset auto-apply OFF) or Solo without override: test current Tab 0~6 UI settings directly!
        RT.PendingSingleTestFromWCG = true
        RT.PendingStartFromWCG = true
        Notify(T("현재 탭0~6 설정으로 미리 테스트 시작: ") .. tag, 0)
        Log("Launching single-stage UI preview test (multi=%s): %s", tostring(isMulti), rowKey)
        pcall(function()
            wcg:GameStart()
        end)
    end
end

local function BackupVanillaPauseData(gi)
    if RT.VanillaPauseBackup ~= nil or not SafeIsValid(gi) then return end
    RT.VanillaPauseBackup = ReadPauseData(gi.MarasonPauseData)
    Log("Backed up vanilla MarasonPauseData (isPaused=%s)", tostring(RT.VanillaPauseBackup.isPaused))
end

local function RestoreVanillaPauseData(gi)
    if RT.VanillaPauseBackup == nil or not SafeIsValid(gi) then return end
    WritePauseData(gi.MarasonPauseData, RT.VanillaPauseBackup)
    RT.VanillaPauseBackup = nil
    Log("Restored vanilla MarasonPauseData backup")
end

-- =============================================================================
-- Course Generation & Per-Floor Rule Computation
-- =============================================================================
math.randomseed(os.time())

local function GetAvailableStagePool(gi)
    local pool = DeepCopy(C.VANILLA_8_COURSE)
    if SafeIsValid(gi) and gi.ContainDLC1 == true then
        pool[#pool + 1] = 16
    end
    return pool
end

local function PickRandomStage(pool, avoidStage)
    if #pool == 0 then return 4 end
    if #pool == 1 then return pool[1] end
    for _ = 1, 10 do
        local pick = pool[math.random(1, #pool)]
        if pick ~= avoidStage then return pick end
    end
    return pool[1]
end

local function BuildStageSequence(mode, stageCount, courseList, gi)
    local pool = GetAvailableStagePool(gi)
    local baseCourse = (#courseList > 0) and courseList or pool
    local seq = {}

    if mode == 1 then
        -- Specified course: exact length when stageCount == 0, else repeat/slice to stageCount
        local target = (stageCount > 0) and stageCount or #baseCourse
        for i = 1, target do
            seq[i] = baseCourse[((i - 1) % #baseCourse) + 1]
        end
    elseif mode == 2 then
        -- Random course (shuffled bags without consecutive repeats)
        local target = (stageCount > 0) and stageCount or #pool
        local bag = {}
        local lastStage = nil
        for i = 1, target do
            if #bag == 0 then
                bag = DeepCopy(pool)
                for j = #bag, 2, -1 do
                    local k = math.random(1, j)
                    bag[j], bag[k] = bag[k], bag[j]
                end
                if #bag > 1 and bag[1] == lastStage then
                    bag[1], bag[2] = bag[2], bag[1]
                end
            end
            local st = table.remove(bag, 1)
            seq[i] = st
            lastStage = st
        end
    else
        -- Endless (mode == 3): seed initial floor, generate dynamically after
        if #courseList > 0 then
            seq[1] = courseList[1]
        else
            seq[1] = PickRandomStage(pool, nil)
        end
    end
    return seq
end

local function EnsureEndlessFloor(run, floorIdx, gi)
    if run.floors[floorIdx] then return run.floors[floorIdx] end
    local pool = GetAvailableStagePool(gi)
    local st
    if type(run.courseTemplate) == "table" and #run.courseTemplate > 0 then
        st = run.courseTemplate[((floorIdx - 1) % #run.courseTemplate) + 1]
    else
        local prev = run.floors[floorIdx - 1]
        st = PickRandomStage(pool, prev)
    end
    run.floors[floorIdx] = st
    return st
end

local function ComputeFloorSpec(run, floorIdx, gi)
    local level = EnsureEndlessFloor(run, floorIdx, gi)
    local diff = run.baseDifficulty or 1
    local mg = nil

    if run.ruleMode == 0 then
        -- 0: Fixed custom rules
        mg = DeepCopy(run.baseMapData)
    elseif run.ruleMode == 1 then
        -- 1: Stage preset per stage & difficulty (uses LIVE DataTable_MapGenerate_Multi in Multiplayer / Always Multi!)
        local key = StagePresetKey(level, diff)
        local wantMulti = ShouldUseMultiPreset(gi)
        local data = nil
        if wantMulti then
            data = ReadVanillaPresetRow(key, true)
        else
            data = GetEffectiveStagePresetData(key, false)
        end
        mg = data or DeepCopy(run.baseMapData)
    elseif run.ruleMode == 2 then
        -- 2: Cycle through GameInstance.CustomGameSettings[1..3]
        local slotApplied = false
        if SafeIsValid(gi) and gi.CustomGameSettings then
            local slotIdx = ((floorIdx - 1) % 3) + 1
            pcall(function()
                local slotSetting = gi.CustomGameSettings[slotIdx]
                if slotSetting then
                    mg = ReadMapGenerateData(slotSetting[P.CG_MAP])
                    local sDiff = tonumber(slotSetting[P.CG_DIFF])
                    if sDiff and sDiff >= 0 and sDiff <= 3 then
                        diff = sDiff
                    end
                    slotApplied = true
                end
            end)
        end
        if not slotApplied then
            mg = DeepCopy(run.baseMapData)
        end
    elseif run.ruleMode == 3 then
        -- 3: Escalating difficulty & threats every floor
        mg = DeepCopy(run.baseMapData)
        local step = floorIdx - 1
        if step > 0 and mg then
            -- Escalate difficulty every 3 floors (capped at VeryHard=3)
            diff = math.min(3, diff + math.floor(step / 3))
            -- Add +1 roaming enemy per floor (rotating existing types or core pool)
            local enemies = mg.MovableEnemies or {}
            local enemyPool = (#enemies > 0) and DeepCopy(enemies) or { 0, 1, 2, 3, 4, 5 }
            local cap = 60
            for k = 1, step do
                if #enemies < cap then
                    enemies[#enemies + 1] = enemyPool[((k - 1) % #enemyPool) + 1]
                end
            end
            mg.MovableEnemies = enemies

            -- Add +1 Magatama every 2 floors (up to 12 max)
            local mags = mg.MagatamaSetting or {}
            local extraMags = math.floor(step / 2)
            for k = 1, extraMags do
                if #mags < 12 then
                    local tpl = mags[((k - 1) % math.max(1, #mags)) + 1] or { Door = 0, Floor = 0, Enemy = 0, Magatama = 1 }
                    mags[#mags + 1] = DeepCopy(tpl)
                end
            end
            mg.MagatamaSetting = mags

            -- Modestly increase rain/shadows
            mg.ShadowsAmount = math.min(20, (mg.ShadowsAmount or 0) + math.floor(step / 2))
            mg.RainAreaAmount = math.min(25, (mg.RainAreaAmount or 0) + math.floor(step / 2))
        end
    end

    -- Seed rule
    local useSeed = false
    local seedStr = ""
    if run.seedRule == 1 then
        -- Derived seed per floor
        local baseS = (run.baseSeed and run.baseSeed ~= "") and run.baseSeed or tostring(run.runSeedId or 1000)
        useSeed = true
        seedStr = string.format("%s-F%d", baseS, floorIdx)
    elseif run.seedRule == 2 then
        -- Fixed seed
        if run.baseUseSeed and run.baseSeed and run.baseSeed ~= "" then
            useSeed = true
            seedStr = run.baseSeed
        end
    end

    return {
        floorIdx = floorIdx,
        level = level,
        difficulty = diff,
        useSeed = useSeed,
        seed = seedStr,
        mapData = mg,
    }
end

local function ApplyFloorSpecToGameInstance(gi, spec, includeItems)
    if not SafeIsValid(gi) or not spec then return end
    local cg = gi.CurrentCustomgameSeting
    if not cg then return end
    pcall(function()
        cg[P.CG_LVL] = spec.level
        cg[P.CG_DIFF] = spec.difficulty
        cg[P.CG_USE_S] = spec.useSeed == true
        cg[P.CG_SEED] = spec.seed or ""
        if spec.mapData then
            WriteMapGenerateData(cg[P.CG_MAP], spec.mapData, includeItems)
        end
    end)
end

-- =============================================================================
-- Native UMG Tab 7 (CanvasPanel_Marathon) Runtime Construction (UE 5.8 Safe, No Pak!)
-- =============================================================================
local function ConstructUMG(classPath, outer, nameStr)
    local cls = StaticFindObject(classPath)
    if not SafeIsValid(cls) then
        Log("ConstructUMG: class not found %s", tostring(classPath))
        return nil
    end
    local obj = nil
    local ok, err = pcall(function()
        obj = StaticConstructObject(cls, outer)
    end)
    if not ok then
        Log("ConstructUMG(%s) failed: %s", tostring(classPath), tostring(err))
    end
    if SafeIsValid(obj) then return obj end
    return nil
end

local function CreateUserWidget(wcg, classPath)
    local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local cls = StaticFindObject(classPath)
    if not SafeIsValid(wbl) or not SafeIsValid(cls) then return nil end
    local pc = nil
    pcall(function() pc = wcg:GetOwningPlayer() end)
    local widget = nil
    pcall(function()
        widget = wbl:Create(wcg, cls, pc)
    end)
    if SafeIsValid(widget) then return widget end
    return nil
end

local function GetWidgetLayoutLib()
    local lib = StaticFindObject("/Script/UMG.Default__WidgetLayoutLibrary")
    if SafeIsValid(lib) then return lib end
    return nil
end

local function BuildOrResolveMarathonWidgets(wcg)
    if not SafeIsValid(wcg) then return nil end
    local refs = { wcg = wcg, controls = {}, stageControls = {}, byName = {} }
    RT.DialKeyByAddr = {}
    RT.BtnKeyByAddr = {}

    local ok, err = pcall(function()
        local outer = wcg.WidgetTree
        if not SafeIsValid(outer) then outer = wcg end
        local layoutLib = GetWidgetLayoutLib()

        -- 1. Widen tab bar & add 8th tab ("마라톤") + 9th tab ("일반") to UniformGridPanel_0
        local sysBtn = wcg.Button_Tab_System
        local ug = SafeIsValid(sysBtn) and sysBtn:GetParent() or nil
        if SafeIsValid(ug) then
            -- Widen UniformGridPanel_0 & shift LB/RB icons so all 9 tabs fit cleanly inside 1920px
            if layoutLib then
                pcall(function()
                    local ugSlot = layoutLib:SlotAsCanvasSlot(ug)
                    if SafeIsValid(ugSlot) then
                        ugSlot:SetOffsets({ Left = 0.0, Top = 0.0, Right = 1440.0, Bottom = 60.02 })
                    end
                    if SafeIsValid(wcg.Widget_TabIcon) then
                        local rSlot = layoutLib:SlotAsCanvasSlot(wcg.Widget_TabIcon)
                        if SafeIsValid(rSlot) then
                            local o = rSlot:GetOffsets()
                            rSlot:SetOffsets({ Left = 725.0, Top = o.Top, Right = o.Right, Bottom = o.Bottom })
                        end
                    end
                    if SafeIsValid(wcg.Widget_TabIcon_1) then
                        local lSlot = layoutLib:SlotAsCanvasSlot(wcg.Widget_TabIcon_1)
                        if SafeIsValid(lSlot) then
                            local o = lSlot:GetOffsets()
                            lSlot:SetOffsets({ Left = -820.0, Top = o.Top, Right = o.Right, Bottom = o.Bottom })
                        end
                    end
                end)
            end

            local function ensureTab(colIdx, btnName, sbName, txtName, label)
                if ug:GetChildrenCount() > colIdx then
                    local tb = ug:GetChildAt(colIdx)
                    if SafeIsValid(tb) then
                        local sb = tb:GetChildAt(0)
                        local tt = SafeIsValid(sb) and sb:GetChildAt(0) or nil
                        return tb, tt
                    end
                end
                local tabBtn = ConstructUMG("/Script/UMG.Button", outer, btnName)
                local scaleBox = ConstructUMG("/Script/UMG.ScaleBox", outer, sbName)
                local tabTxt = ConstructUMG("/Script/UMG.TextBlock", outer, txtName)
                if SafeIsValid(tabBtn) and SafeIsValid(scaleBox) and SafeIsValid(tabTxt) then
                    pcall(function() tabBtn:SetStyle(sysBtn.WidgetStyle) end)
                    pcall(function() tabTxt:SetFont(wcg.TextBlock_Tab_System.Font) end)
                    SetWidgetText(tabTxt, label)
                    scaleBox:AddChild(tabTxt)
                    tabBtn:AddChild(scaleBox)
                    local ugSlot = ug:AddChildToUniformGrid(tabBtn, 0, colIdx)
                    if SafeIsValid(ugSlot) then
                        pcall(function()
                            ugSlot:SetHorizontalAlignment(2) -- HAlign_Center
                            ugSlot:SetVerticalAlignment(2)   -- VAlign_Center
                        end)
                    end
                    return tabBtn, tabTxt
                end
                return nil, nil
            end

            refs.tabButton, refs.tabText = ensureTab(7, "Button_Tab_Marathon", "ScaleBox_Tab_Marathon", "TextBlock_Tab_Marathon", T("마라톤"))
            refs.stageTabButton, refs.stageTabText = ensureTab(8, "Button_Tab_StageGimmick", "ScaleBox_Tab_StageGimmick", "TextBlock_Tab_StageGimmick", T("스테이지 기믹"))
            if SafeIsValid(refs.tabText) then
                SetWidgetText(refs.tabText, T("마라톤"))
            end
            if SafeIsValid(refs.stageTabText) then
                SetWidgetText(refs.stageTabText, T("스테이지 기믹"))
            end
        end

        -- 2. Rebuild Tab 7 (CanvasPanel_Marathon) & Tab 8 (CanvasPanel_NormalStage) cleanly
        local sw = wcg.WidgetSwitcher_CustomGame
        if not SafeIsValid(sw) then error("WidgetSwitcher_CustomGame invalid") end

        while sw:GetChildrenCount() >= 8 do
            pcall(function()
                local oldPanel = sw:GetWidgetAtIndex(sw:GetChildrenCount() - 1)
                if SafeIsValid(oldPanel) then oldPanel:RemoveFromParent() end
            end)
        end

        local function addCanvasChildTo(canvas, child, left, top, right, bottom)
            local cslot = canvas:AddChildToCanvas(child)
            if SafeIsValid(cslot) then
                pcall(function()
                    cslot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
                    cslot:SetAlignment({ X = 0.0, Y = 0.0 })
                    cslot:SetOffsets({ Left = left, Top = top, Right = right, Bottom = bottom })
                end)
            end
            return cslot
        end

        local dialClassPath = "/Game/Widget/GamePlay/UMG_ButtonDaialBase.UMG_ButtonDaialBase_C"
        local btnClassPath  = "/Game/Widget/GamePlay/UMG_ButtonBase.UMG_ButtonBase_C"

        local function addDialTo(vbTarget, ctrlList, key, label, daialType, minV, maxV, topPad)
            local d = CreateUserWidget(wcg, dialClassPath)
            if not SafeIsValid(d) then return nil end
            pcall(function()
                d.DaialType = daialType
                d.DaialIntMin = minV
                d.DaialIntMax = maxV
                d.Text = FText(label)
                if SafeIsValid(d.TextBlock_Title) then
                    SetWidgetText(d.TextBlock_Title, label)
                end
            end)
            local vslot = vbTarget:AddChildToVerticalBox(d)
            if SafeIsValid(vslot) then
                pcall(function()
                    vslot:SetHorizontalAlignment(2) -- HAlign_Center
                    vslot:SetPadding({ Left = 0.0, Top = topPad, Right = 0.0, Bottom = 0.0 })
                end)
            end
            ctrlList[#ctrlList + 1] = d
            RT.DialKeyByAddr[d:GetAddress()] = key
            return d
        end

        local function addBtnTo(vbTarget, ctrlList, key, label, topPad)
            local b = CreateUserWidget(wcg, btnClassPath)
            if not SafeIsValid(b) then return nil end
            pcall(function()
                b.Text = FText(label)
                b:ResetText()
            end)
            local vslot = vbTarget:AddChildToVerticalBox(b)
            if SafeIsValid(vslot) then
                pcall(function()
                    vslot:SetHorizontalAlignment(1) -- HAlign_Left
                    vslot:SetPadding({ Left = 0.0, Top = topPad, Right = 0.0, Bottom = 0.0 })
                end)
            end
            ctrlList[#ctrlList + 1] = b
            RT.BtnKeyByAddr[b:GetAddress()] = key
            return b
        end

        local function makeText(nameStr, initStr, fontSize)
            local tb = ConstructUMG("/Script/UMG.TextBlock", outer, nameStr)
            if not SafeIsValid(tb) then return nil end
            pcall(function()
                local refTb = wcg.TextBlock_MagatamaDisc_Text
                if not SafeIsValid(refTb) then refTb = wcg.TextBlock_Tab_BaseSetting end
                if SafeIsValid(refTb) then
                    -- Pass UScriptStruct directly (never inside a Lua table; UE4SS v4.0.0 crashes at +0x2d73ef on nested struct userdata in tables!)
                    tb:SetFont(refTb.Font)
                    pcall(function()
                        tb.Font.Size = fontSize
                        tb:SetFont(tb.Font)
                    end)
                end
                tb:SetColorAndOpacity({ SpecifiedColor = { R = 1.0, G = 1.0, B = 1.0, A = 1.0 }, ColorUseRule = 0 })
                tb:SetJustification(0) -- Left
                tb:SetAutoWrapText(true)
            end)
            SetWidgetText(tb, initStr)
            return tb
        end

        local function makePanelBack(canvas, nameStr)
            local imgBack = ConstructUMG("/Script/UMG.Image", outer, nameStr)
            if SafeIsValid(imgBack) then
                pcall(function()
                    if SafeIsValid(wcg.Image_MagatamaListBack) then
                        imgBack:SetBrush(wcg.Image_MagatamaListBack.Brush)
                    else
                        imgBack:SetColorAndOpacity({ R = 0.0, G = 0.0, B = 0.0, A = 0.5 })
                    end
                    imgBack:SetVisibility(3) -- HitTestInvisible: never block clicks/scrolls
                end)
                addCanvasChildTo(canvas, imgBack, 25.0, -345.0, 770.0, 735.0)
            end
        end

        -- === TAB 7: CanvasPanel_Marathon (13 Marathon + Multiplayer controls) ===
        local cp = ConstructUMG("/Script/UMG.CanvasPanel", outer, "CanvasPanel_Marathon")
        if not SafeIsValid(cp) then error("Failed to construct CanvasPanel_Marathon") end
        sw:AddChild(cp)
        refs.canvasPanel = cp

        local sbControls = ConstructUMG("/Script/UMG.ScrollBox", outer, "ScrollBox_MarathonControls")
        local vb = ConstructUMG("/Script/UMG.VerticalBox", outer, "VerticalBox_Marathon")
        if not SafeIsValid(vb) then error("Failed to construct VerticalBox_Marathon") end
        if SafeIsValid(sbControls) then
            sbControls:AddChild(vb)
            addCanvasChildTo(cp, sbControls, -760.0, -355.0, 745.0, 745.0)
            refs.scrollControls = sbControls
        else
            addCanvasChildTo(cp, vb, -760.0, -355.0, 745.0, 745.0)
        end
        refs.vbox = vb

        refs.dialModLanguage   = addDialTo(vb, refs.controls, "modLanguage",   T("모드 언어"),       0, 0, 5,  0.0)
        refs.dialMode          = addDialTo(vb, refs.controls, "mode",          T("마라톤 모드"),     0, 0, 3,  4.0)
        refs.dialStageCount    = addDialTo(vb, refs.controls, "stageCount",    T("목표 회랑 수"),    0, 0, 30, 4.0)
        refs.dialRuleMode      = addDialTo(vb, refs.controls, "ruleMode",      T("규칙 적용 방식"),  0, 0, 3,  4.0)
        refs.dialSeedRule      = addDialTo(vb, refs.controls, "seedRule",      T("시드 규칙"),       0, 0, 2,  4.0)
        refs.dialDeathRule     = addDialTo(vb, refs.controls, "deathRule",     T("사망 규칙"),       0, 0, 1,  4.0)
        refs.dialMultiGimmick  = addDialTo(vb, refs.controls, "multiGimmick",  T("멀티 협동 기믹"),  0, 0, 2,  6.0)
        refs.dialMultiCarry    = addDialTo(vb, refs.controls, "multiCarry",    T("멀티 마라톤 인계"), 0, 0, 1, 4.0)
        refs.dialMultiExpand   = addDialTo(vb, refs.controls, "multiExpand",   T("5인+ / 난입 지원"), 0, 0, 1, 4.0)
        refs.dialLateJoinLobby = addDialTo(vb, refs.controls, "lateJoinLobby", T("난입 로비 재개방"), 0, 0, 1, 4.0)
        refs.dialBlockInStage  = addDialTo(vb, refs.controls, "blockInStageJoin", T("게임 중 난입 불가"), 0, 0, 1, 4.0)
        refs.dialMaxLobby      = addDialTo(vb, refs.controls, "maxLobby",      T("방 최대 인원"),     0, 2, 64, 4.0)
        refs.dialRoomTitleCnt  = addDialTo(vb, refs.controls, "roomTitleCnt",  T("방제 인원수 표시"), 0, 0, 1, 4.0)
        refs.dialRoomTitleTr   = addDialTo(vb, refs.controls, "roomTitleTr",   T("방제 자동번역"),   0, 0, 1, 4.0)
        refs.dialChatAutoTr    = addDialTo(vb, refs.controls, "chatAutoTr",    T("채팅 자동번역"),   0, 0, 1, 4.0)
        refs.dialPresetSrc     = addDialTo(vb, refs.controls, "customPresetSrc",T("프리셋 불러오기 기준"), 0, 0, 2, 4.0)
        refs.dialGuestPerf     = addDialTo(vb, refs.controls, "guestPerfMode", T("게스트 렉/통신 최적화"), 0, 0, 2, 4.0)
        refs.dialLowSpecPerf   = addDialTo(vb, refs.controls, "lowSpecPerfMode",T("로컬 저사양 경량 모드"), 0, 0, 2, 4.0)
        refs.dialVoiceQuality  = addDialTo(vb, refs.controls, "voiceQualityMode",T("마이크 음질 (저렉 HD)"), 0, 0, 2, 4.0)
        refs.dialVoiceNoiseGate= addDialTo(vb, refs.controls, "voiceNoiseGate",  T("주변 잡음·말소리 차단"), 0, 0, 3, 4.0)
        refs.dialVoicePtt      = addDialTo(vb, refs.controls, "voicePttMode",    T("V키 누르고 말하기 (PTT)"), 0, 0, 1, 4.0)
        refs.dialResultAutoSkip= addDialTo(vb, refs.controls, "resultAutoSkip", T("결과창 잠수 자동 스킵"), 0, 0, 3, 4.0)
        refs.dialLateJoinWarp  = addDialTo(vb, refs.controls, "lateJoinWarp",  T("난입 합류 위치"),  0, 0, 1, 4.0)
        refs.dialLateJoinSpawn = addDialTo(vb, refs.controls, "lateJoinSpawn", T("중도 난입 모드"),  0, 0, 2, 4.0)
        refs.dialShowTooltips  = addDialTo(vb, refs.controls, "showTooltips",  T("주기적 툴팁 알림"), 0, 0, 1, 4.0)
        refs.btnLoadMultiDirect= addBtnTo(vb, refs.controls,  "loadMultiPre",  T("현재 스테이지 멀티 기준 프리셋 불러오기"), 8.0)
        refs.dialStagePick     = addDialTo(vb, refs.controls, "stagePick",     T("추가할 회랑"),     6, 0, 0,  10.0)
        refs.btnAddStage       = addBtnTo(vb, refs.controls,  "addStage",      T("선택한 회랑을 코스에 추가"), 8.0)
        refs.btnSubStage       = addBtnTo(vb, refs.controls,  "subStage",      T("코스 마지막 회랑 제거"), 4.0)
        refs.btnPreset         = addBtnTo(vb, refs.controls,  "preset",        T("코스 프리셋 순환 (기본 8종 / DLC 포함 / 비우기)"), 4.0)
        refs.btnStart          = addBtnTo(vb, refs.controls,  "start",         T("커스텀 마라톤 시작"), 10.0)
        refs.btnResume         = addBtnTo(vb, refs.controls,  "resume",        T("중단 데이터 이어서 시작하기"), 4.0)

        makePanelBack(cp, "Image_MarathonListBack")
        refs.headerText = makeText("TextBlock_Marathon_Header", T("커스텀 마라톤 설정 및 코스"), 22.0)
        if SafeIsValid(refs.headerText) then
            addCanvasChildTo(cp, refs.headerText, 50.0, -328.0, 720.0, 44.0)
        end
        refs.summaryText = makeText("TextBlock_Marathon_Summary", "", 16.0)
        if SafeIsValid(refs.summaryText) then
            addCanvasChildTo(cp, refs.summaryText, 50.0, -274.0, 720.0, 175.0)
        end
        local sbCourse = ConstructUMG("/Script/UMG.ScrollBox", outer, "ScrollBox_MarathonCourse")
        refs.courseListText = makeText("TextBlock_Marathon_CourseList", "", 17.0)
        if SafeIsValid(sbCourse) and SafeIsValid(refs.courseListText) then
            sbCourse:AddChild(refs.courseListText)
            addCanvasChildTo(cp, sbCourse, 50.0, -86.0, 720.0, 460.0)
            refs.scrollBox = sbCourse
        end

        -- === TAB 8: CanvasPanel_StageGimmick (Custom-Only Stage Gimmick Editor!) ===
        StageGimmickMod.BuildCustomTabWidgets(wcg, outer, sw, refs, {
            ConstructUMG = ConstructUMG,
            addCanvasChildTo = addCanvasChildTo,
            addDialTo = addDialTo,
            addBtnTo = addBtnTo,
            makeText = makeText,
            makePanelBack = makePanelBack,
        })
    end)

    if not ok or not SafeIsValid(refs.canvasPanel) or #refs.controls == 0 then
        Log("ERROR building runtime Tab 7/8 widgets: %s", tostring(err))
        return nil
    end
    return refs
end

local function FormatCustomDialLabel(dialObj)
    if not SafeIsValid(dialObj) then return end
    local addr = dialObj:GetAddress()
    local key = RT.DialKeyByAddr[addr] or RT.WlsDialKeyByAddr[addr] or RT.OptDialKeyByAddr[addr]
    if not key then return end
    local val = tonumber(dialObj.IntVal) or 0
    local label = nil

    if key == "modLanguage" then
        label = I18n.GetLanguageLabel(val)
    elseif key == "mode" then
        label = C.MODE_LABELS[val] and T(C.MODE_LABELS[val]) or tostring(val)
    elseif key == "stageCount" then
        if Config.mode == 3 then
            label = T("∞ (무한)")
        elseif val == 0 then
            if Config.mode == 2 then
                label = T("기본 (8개)")
            else
                label = T("코스 길이 (%d개)", math.max(1, #Config.course))
            end
        else
            label = T("%d 회랑", val)
        end
    elseif key == "ruleMode" then
        label = C.RULE_LABELS[val] and T(C.RULE_LABELS[val]) or tostring(val)
    elseif key == "seedRule" then
        label = C.SEED_LABELS[val] and T(C.SEED_LABELS[val]) or tostring(val)
    elseif key == "deathRule" then
        label = C.DEATH_LABELS[val] and T(C.DEATH_LABELS[val]) or tostring(val)
    elseif key == "multiGimmick" then
        label = C.MULTI_GIMMICK_LABELS[val] and T(C.MULTI_GIMMICK_LABELS[val]) or tostring(val)
    elseif key == "multiCarry" then
        label = C.MULTI_CARRY_LABELS[val] and T(C.MULTI_CARRY_LABELS[val]) or tostring(val)
    elseif key == "multiExpand" then
        label = C.MULTI_EXPAND_LABELS[val] and T(C.MULTI_EXPAND_LABELS[val]) or tostring(val)
    elseif key == "lateJoinLobby" then
        label = C.LATE_JOIN_LOBBY_LABELS[val] and T(C.LATE_JOIN_LOBBY_LABELS[val]) or tostring(val)
    elseif key == "blockInStageJoin" then
        label = C.BLOCK_INSTAGE_JOIN_LABELS[val] and T(C.BLOCK_INSTAGE_JOIN_LABELS[val]) or tostring(val)
    elseif key == "maxLobby" then
        label = FormatMaxLobbyLabel(val)
    elseif key == "roomTitleCnt" then
        label = C.ROOM_TITLE_COUNT_LABELS[val] and T(C.ROOM_TITLE_COUNT_LABELS[val]) or tostring(val)
    elseif key == "roomTitleTr" then
        label = C.ROOM_TITLE_TR_LABELS[val] and T(C.ROOM_TITLE_TR_LABELS[val]) or tostring(val)
    elseif key == "chatAutoTr" then
        label = C.CHAT_AUTO_TR_LABELS[val] and T(C.CHAT_AUTO_TR_LABELS[val]) or tostring(val)
    elseif key == "customPresetSrc" then
        label = C.CUSTOM_PRESET_SRC_LABELS[val] and T(C.CUSTOM_PRESET_SRC_LABELS[val]) or tostring(val)
    elseif key == "guestPerfMode" then
        label = C.GUEST_PERF_LABELS[val] and T(C.GUEST_PERF_LABELS[val]) or tostring(val)
    elseif key == "lowSpecPerfMode" then
        label = C.LOW_SPEC_PERF_LABELS[val] and T(C.LOW_SPEC_PERF_LABELS[val]) or tostring(val)
    elseif key == "voiceQualityMode" then
        label = C.VOICE_QUALITY_LABELS[val] and T(C.VOICE_QUALITY_LABELS[val]) or tostring(val)
    elseif key == "voiceNoiseGate" then
        label = C.VOICE_NOISE_GATE_LABELS[val] and T(C.VOICE_NOISE_GATE_LABELS[val]) or tostring(val)
    elseif key == "voicePttMode" then
        label = C.VOICE_PTT_LABELS[val] and T(C.VOICE_PTT_LABELS[val]) or tostring(val)
    elseif key == "resultAutoSkip" then
        label = C.RESULT_AUTO_SKIP_LABELS[val] and T(C.RESULT_AUTO_SKIP_LABELS[val]) or tostring(val)
    elseif key == "lateJoinWarp" then
        label = C.LATE_JOIN_WARP_LABELS[val] and T(C.LATE_JOIN_WARP_LABELS[val]) or tostring(val)
    elseif key == "lateJoinSpawn" then
        label = (MultiExpand and MultiExpand.GetLateJoinSpawnModeLabel and MultiExpand.GetLateJoinSpawnModeLabel(val)) or tostring(val)
    elseif key == "showTooltips" then
        label = T((val == 0) and "OFF (툴팁 끄기)" or "ON (가끔씩 팁 표시)")
    elseif key == "kaguraChaosMode" then
        label = T((val == 1) and "ON (우클릭·마우스4/5)" or "OFF")
    else
        label = StageGimmickMod.FormatDialLabel(key, val)
    end

    if label and SafeIsValid(dialObj.TextBlock_InDaial) then
        SetWidgetText(dialObj.TextBlock_InDaial, label)
    end
end

local function RefreshMarathonPanelUI(refs)
    if not refs or not SafeIsValid(refs.wcg) then return end

    -- Sync Tab 7 & Tab 8 static titles/button labels for live Mod Language switching!
    local function syncDialTitle(d, key)
        if SafeIsValid(d) then
            local lbl = T(key)
            pcall(function() d.Text = FText(lbl) end)
            if SafeIsValid(d.TextBlock_Title) then SetWidgetText(d.TextBlock_Title, lbl) end
        end
    end
    local function syncBtnText(b, key)
        if SafeIsValid(b) then
            pcall(function() b.Text = FText(T(key)); b:ResetText() end)
        end
    end
    if SafeIsValid(refs.tabText) then SetWidgetText(refs.tabText, T("마라톤")) end
    if SafeIsValid(refs.stageTabText) then SetWidgetText(refs.stageTabText, T("스테이지 기믹")) end
    if SafeIsValid(refs.headerText) then SetWidgetText(refs.headerText, T("커스텀 마라톤 설정 및 코스")) end
    syncDialTitle(refs.dialModLanguage,   "모드 언어")
    syncDialTitle(refs.dialMode,          "마라톤 모드")
    syncDialTitle(refs.dialStageCount,    "목표 회랑 수")
    syncDialTitle(refs.dialRuleMode,      "규칙 적용 방식")
    syncDialTitle(refs.dialSeedRule,      "시드 규칙")
    syncDialTitle(refs.dialDeathRule,     "사망 규칙")
    syncDialTitle(refs.dialMultiGimmick,  "멀티 협동 기믹")
    syncDialTitle(refs.dialMultiCarry,    "멀티 마라톤 인계")
    syncDialTitle(refs.dialMultiExpand,   "5인+ / 난입 지원")
    syncDialTitle(refs.dialLateJoinLobby, "난입 로비 재개방")
    syncDialTitle(refs.dialBlockInStage,  "게임 중 난입 불가")
    syncDialTitle(refs.dialMaxLobby,      "방 최대 인원")
    syncDialTitle(refs.dialRoomTitleCnt,  "방제 인원수 표시")
    syncDialTitle(refs.dialRoomTitleTr,   "방제 자동번역")
    syncDialTitle(refs.dialChatAutoTr,    "채팅 자동번역")
    syncDialTitle(refs.dialPresetSrc,     "프리셋 불러오기 기준")
    syncDialTitle(refs.dialGuestPerf,     "게스트 렉/통신 최적화")
    syncDialTitle(refs.dialLowSpecPerf,   "로컬 저사양 경량 모드")
    syncDialTitle(refs.dialVoiceQuality,  "마이크 음질 (저렉 HD)")
    syncDialTitle(refs.dialVoiceNoiseGate,"주변 잡음·말소리 차단")
    syncDialTitle(refs.dialVoicePtt,      "V키 누르고 말하기 (PTT)")
    syncDialTitle(refs.dialResultAutoSkip,"결과창 잠수 자동 스킵")
    syncDialTitle(refs.dialLateJoinWarp,  "난입 합류 위치")
    syncDialTitle(refs.dialLateJoinSpawn, "중도 난입 모드")
    syncDialTitle(refs.dialShowTooltips,  "주기적 툴팁 알림")
    syncDialTitle(refs.dialStagePick,     "추가할 회랑")
    syncBtnText(refs.btnLoadMultiDirect,  "현재 스테이지 멀티 기준 프리셋 불러오기")
    syncBtnText(refs.btnAddStage,         "선택한 회랑을 코스에 추가")
    syncBtnText(refs.btnSubStage,         "코스 마지막 회랑 제거")
    syncBtnText(refs.btnPreset,           "코스 프리셋 순환 (기본 8종 / DLC 포함 / 비우기)")
    syncBtnText(refs.btnStart,            "커스텀 마라톤 시작")

    -- Sync dial display texts
    FormatCustomDialLabel(refs.dialModLanguage)
    FormatCustomDialLabel(refs.dialMode)
    FormatCustomDialLabel(refs.dialStageCount)
    FormatCustomDialLabel(refs.dialRuleMode)
    FormatCustomDialLabel(refs.dialSeedRule)
    FormatCustomDialLabel(refs.dialDeathRule)
    FormatCustomDialLabel(refs.dialMultiGimmick)
    FormatCustomDialLabel(refs.dialMultiCarry)
    FormatCustomDialLabel(refs.dialMultiExpand)
    FormatCustomDialLabel(refs.dialLateJoinLobby)
    pcall(function()
        if SafeIsValid(refs.dialBlockInStage) then refs.dialBlockInStage.IntVal = Config.blockInStageJoin end
    end)
    FormatCustomDialLabel(refs.dialBlockInStage)
    FormatCustomDialLabel(refs.dialMaxLobby)
    FormatCustomDialLabel(refs.dialRoomTitleCnt)
    FormatCustomDialLabel(refs.dialRoomTitleTr)
    FormatCustomDialLabel(refs.dialChatAutoTr)
    FormatCustomDialLabel(refs.dialPresetSrc)
    FormatCustomDialLabel(refs.dialGuestPerf)
    FormatCustomDialLabel(refs.dialLowSpecPerf)
    pcall(function()
        if SafeIsValid(refs.dialVoiceQuality)   then refs.dialVoiceQuality.IntVal   = Config.voiceQualityMode end
        if SafeIsValid(refs.dialVoiceNoiseGate) then refs.dialVoiceNoiseGate.IntVal = Config.voiceNoiseGate end
        if SafeIsValid(refs.dialVoicePtt)       then refs.dialVoicePtt.IntVal       = Config.voicePttMode end
    end)
    FormatCustomDialLabel(refs.dialVoiceQuality)
    FormatCustomDialLabel(refs.dialVoiceNoiseGate)
    FormatCustomDialLabel(refs.dialVoicePtt)
    FormatCustomDialLabel(refs.dialResultAutoSkip)
    FormatCustomDialLabel(refs.dialLateJoinWarp)
    FormatCustomDialLabel(refs.dialLateJoinSpawn)
    FormatCustomDialLabel(refs.dialShowTooltips)

    -- Refresh Tab 8 ([스테이지 기믹]) live panel
    local selLvlTab8 = select(1, GetSelectedStageDiffFromWCG(refs.wcg))
    StageGimmickMod.RefreshTabUI(refs, selLvlTab8, SetWidgetText, FormatCustomDialLabel)

    -- Update Tab 8 ([일반]) live quick dials, action buttons & detailed live inspector (when enabled)
    local isMulti = IsMultiplayer(refs.wcg)
    local ovCount, soloCnt, multiCnt = 0, 0, 0
    if ENABLE_STAGE_TABLE_OVERRIDES then
    local selLvl, selDiff = GetSelectedStageDiffFromWCG(refs.wcg)
    local selKey = StagePresetKey(selLvl, selDiff)
    local selTag = string.format("%s [%s]", StageName(selLvl), DiffName(selDiff))
    local isMultiView = (Config.stageOverrideScope == 2) or (Config.stageOverrideScope == 0 and isMulti)
    local curData, isSavedHere = GetEffectiveStagePresetData(selKey, isMultiView)
    local hasSelOverride = (StageOverrides.solo[selKey] ~= nil) or (StageOverrides.multi[selKey] ~= nil)
    ovCount, soloCnt, multiCnt = CountStageOverrides()

    -- Sync inline quick-edit dials to selected stage's current live values
    pcall(function()
        local function syncQ(dial, v)
            if SafeIsValid(dial) then
                dial.IntVal = v
                FormatCustomDialLabel(dial)
            end
        end
        syncQ(refs.dialQuickArea,   math.max(0, math.min(3, tonumber(curData.MapAreaSize) or 2)))
        syncQ(refs.dialQuickRain,   math.max(0, math.min(30, tonumber(curData.RainAreaAmount) or 0)))
        syncQ(refs.dialQuickHole,   math.max(0, math.min(20, tonumber(curData.TrapHoleAmountByArea) or 0)))
        syncQ(refs.dialQuickShadow, math.max(0, math.min(20, tonumber(curData.ShadowsAmount) or 0)))
        syncQ(refs.dialQuickCoop,   math.max(0, math.min(5, CountCoopGimmicksInData(curData))))
    end)

    pcall(function()
        if SafeIsValid(refs.btnLoadPreset) then
            refs.btnLoadPreset.Text = FText("상세 편집 (탭0~6 불러오기): " .. selTag)
            refs.btnLoadPreset:ResetText()
        end
        if SafeIsValid(refs.btnLoadMultiPre) then
            refs.btnLoadMultiPre.Text = FText("멀티 원본 불러오기 (싱글 미리보기): " .. selTag)
            refs.btnLoadMultiPre:ResetText()
        end
        if SafeIsValid(refs.btnSavePreset) then
            refs.btnSavePreset.Text = FText("탭0~6 상세 설정 저장: " .. selTag)
            refs.btnSavePreset:ResetText()
        end
        if SafeIsValid(refs.btnTestNormal) then
            local activeBucketOv = GetOverrideForBucket(selKey, false)
            local tt = (not isMulti and Config.applyStageOverrides == 1 and activeBucketOv ~= nil)
                and ("일반 스테이지 바로 테스트 (싱글 MainGame): " .. selTag)
                or  ("현재 탭0~6 설정 바로 테스트: " .. selTag)
            refs.btnTestNormal.Text = FText(tt)
            refs.btnTestNormal:ResetText()
        end
        if SafeIsValid(refs.btnResetPreset) then
            local rt = hasSelOverride
                and ("선택 스테이지 바닐라 복원: " .. selTag)
                or  ("초기화 대상 없음: " .. selTag)
            refs.btnResetPreset.Text = FText(rt)
            refs.btnResetPreset:ResetText()
        end
    end)

    -- Tab 8 right summary & live inspector of selected stage settings
    if SafeIsValid(refs.stageSummaryText) then
        local stBadge = isSavedHere and "[재설정됨]" or (isMultiView and "[바닐라 멀티]" or "[바닐라 솔로]")
        local stSum = table.concat({
            string.format("선택: %s (%s)  %s", selTag, selKey, stBadge),
            string.format("적용: %s | 대상: %s | 저장: 솔로 %d / 멀티 %d",
                C.STAGE_OVERRIDE_LABELS[Config.applyStageOverrides] or "",
                C.STAGE_SCOPE_LABELS[Config.stageOverrideScope] or "",
                soloCnt, multiCnt),
            "※ 멀티플레이는 프리셋 자동 미적용 (바닐라 유지 / 싱글 전용 적용)",
            "전체 수정(59항목): [상세 편집] 클릭 -> 탭0~6 수정 -> [일반]에서 저장",
            "JSON 직접 편집: Data\\stage_overrides.json (참고: vanilla_reference.json)",
        }, "\n")
        SetWidgetText(refs.stageSummaryText, stSum)
    end

    if SafeIsValid(refs.stageListText) then
        local slines = {}
        local mCnt = type(curData.MagatamaSetting) == "table" and #curData.MagatamaSetting or 0
        local coopCnt = CountCoopGimmicksInData(curData)
        local enemies = type(curData.MovableEnemies) == "table" and curData.MovableEnemies or {}
        local eIds = {}
        for i = 1, math.min(#enemies, 10) do eIds[#eIds + 1] = tostring(enemies[i]) end
        if #enemies > 10 then eIds[#eIds + 1] = "..." end
        local function yn(b) return b and "O" or "X" end

        slines[#slines + 1] = string.format("[현재 스테이지 수치: %s]", selTag)
        slines[#slines + 1] = string.format(" - 구역 크기: %d  |  비 구역: %d  |  함정 구멍/구역: %d",
            tonumber(curData.MapAreaSize) or 0, tonumber(curData.RainAreaAmount) or 0, tonumber(curData.TrapHoleAmountByArea) or 0)
        slines[#slines + 1] = string.format(" - 곡옥 방: %d개 (멀티 협동 기믹: %d개)", mCnt, coopCnt)
        slines[#slines + 1] = string.format(" - 배회자: %d마리 (%s)  |  그림자: %d  |  트라우마: %d",
            #enemies, (#eIds > 0) and table.concat(eIds, ",") or "없음",
            tonumber(curData.ShadowsAmount) or 0, tonumber(curData.TraumaSpawnTiming) or -1)
        slines[#slines + 1] = string.format(" - 기믹: 거울(%s) 샘(%s) 카루타(%s) 인형(%s) 촛불(%s) 테루(%s)",
            yn(curData.SpawnGimick_ShopMirror), yn(curData.SpawnGimick_LifSpring),
            yn(curData.SpawnGimick_OptionCalta), yn(curData.SpawnGimick_KarakuriDoll),
            yn(curData.SpawnGimick_LifeCandle), yn(curData.SpawnGimick_TeruTeru))
        slines[#slines + 1] = ""
        slines[#slines + 1] = "[전체 스테이지 재설정 현황 (S=솔로 / M=멀티)]"
        local allLvls = { 4, 5, 6, 7, 8, 10, 11, 12, 15, 16 }
        for _, lv in ipairs(allLvls) do
            local marks = {}
            for df = 0, 3 do
                local k = StagePresetKey(lv, df)
                local hasS = StageOverrides.solo[k] ~= nil
                local hasM = StageOverrides.multi[k] ~= nil
                local tagSM = (hasS and hasM) and "SM" or (hasS and "S-" or (hasM and "-M" or "--"))
                marks[#marks + 1] = C.DIFF_SUFFIX[df] .. ":" .. tagSM
            end
            slines[#slines + 1] = string.format(" %-12s %s", StageName(lv), table.concat(marks, " "))
        end
        SetWidgetText(refs.stageListText, table.concat(slines, "\n"))
    end
    end

    -- Update Tab 0 GameStart button text so user clearly knows Marathon is ON/OFF
    pcall(function()
        local gsBtn = refs.wcg.UMG_ButtonBase_GameStart
        if SafeIsValid(gsBtn) then
            local txt = T((Config.mode > 0) and "커스텀 마라톤 시작" or "게임 시작")
            gsBtn.Text = FText(txt)
            gsBtn:ResetText()
        end
    end)

    -- Summary panel
    local susp = ReadSuspend()
    local suspLine = T("중단 데이터: 없음")
    if type(susp) == "table" and susp.floorIndex then
        local totalTxt = (susp.mode == 3) and "∞" or tostring(#(susp.floors or {}))
        suspLine = T(
            "중단 데이터: 제%d/%s회랑 (%s) | 누적 %s",
            susp.floorIndex, totalTxt, StageName(susp.currentLevel), FormatTime(susp.cumulativeTime)
        )
    end

    local recLine = T(
        "기록: 코스 완주 %d회 (최고 %s) | 무한 최고 %d회랑",
        Records.courseClears,
        Records.bestCourseTime and FormatTime(Records.bestCourseTime) or "--:--",
        Records.endlessBestFloors
    )

    local nativeTag = (MultiExpand and MultiExpand.HasNativeHelper and MultiExpand.HasNativeHelper())
        and T("네이티브 EOS 연동 OK (%d인)", ClampMaxLobbyPlayers(Config.maxLobbyPlayers))
        or  T("순수 Lua 모드")
    local carryLine = isMulti
        and (T("멀티(호스트전용): ") .. nativeTag .. T(" | F1:관리자 F2:HUD F3:방열기 F4:재동기 F5:소집 F6:결과넘기기"))
        or  (T("멀티 확장: ") .. nativeTag .. T(" | F1:관리자 F2:HUD F3:방열기 F4:재동기 F5:소집 F6:결과넘기기"))
    local sumParts = {
        T("모드: ") .. T(C.MODE_LABELS[Config.mode] or "") .. T("  |  규칙: ") .. T(C.RULE_LABELS[Config.ruleMode] or ""),
        T("시드: ") .. T(C.SEED_LABELS[Config.seedRule] or "") .. T("  |  사망: ") .. T(C.DEATH_LABELS[Config.deathRule] or ""),
        carryLine,
    }
    if ENABLE_STAGE_TABLE_OVERRIDES then
        sumParts[#sumParts + 1] = string.format(
            "일반 프리셋 변경: %s (%d개 저장됨 — [일반] 탭에서 편집)",
            C.STAGE_OVERRIDE_LABELS[Config.applyStageOverrides] or "",
            ovCount
        )
    end
    sumParts[#sumParts + 1] = suspLine
    sumParts[#sumParts + 1] = recLine
    SetWidgetText(refs.summaryText, table.concat(sumParts, "\n"))

    -- Update Resume button text
    if SafeIsValid(refs.btnResume) then
        pcall(function()
            local rtxt = (type(susp) == "table" and susp.floorIndex)
                and T("중단 데이터 이어서 시작 (제%d회랑 - %s)", susp.floorIndex, StageName(susp.currentLevel))
                or T("중단 데이터 없음 (이어하기 비활성)")
            refs.btnResume.Text = FText(rtxt)
            refs.btnResume:ResetText()
        end)
    end

    -- Course list text
    local lines = {}
    if Config.mode == 2 then
        lines[#lines + 1] = T("[랜덤 코스 모드]")
        local cnt = (Config.stageCount > 0) and Config.stageCount or 8
        lines[#lines + 1] = T("모든 개방 회랑에서 중복 없이 %d개 스테이지를 랜덤 배치합니다.", cnt)
        lines[#lines + 1] = ""
        lines[#lines + 1] = T("(아래 지정 코스는 '지정 코스' 또는 '무한 엔드리스' 루프에 사용됩니다)")
    elseif Config.mode == 3 then
        lines[#lines + 1] = T("[무한 엔드리스 모드]")
        if #Config.course > 0 then
            lines[#lines + 1] = T("지정 코스를 끝없이 순환합니다. (플레이 중 F8: 정산 종료)")
        else
            lines[#lines + 1] = T("코스가 비어 있어 매 층 랜덤 회랑이 무한 출현합니다. (F8: 정산 종료)")
        end
        lines[#lines + 1] = ""
    else
        lines[#lines + 1] = T("[지정 코스 목록 (%d개)]", #Config.course)
    end

    if #Config.course == 0 then
        lines[#lines + 1] = T("(코스 비어 있음 — 시작 시 기본 8스테이지 또는 랜덤 사용)")
    else
        for i, lvl in ipairs(Config.course) do
            lines[#lines + 1] = string.format("%2d. %s", i, StageName(lvl))
        end
    end

    if ENABLE_STAGE_TABLE_OVERRIDES and ovCount > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = string.format("[일반 스테이지 재설정: 솔로 %d개 / 멀티 %d개 — [일반] 탭 참고]", soloCnt, multiCnt)
    end
    SetWidgetText(refs.courseListText, table.concat(lines, "\n"))
end

local function RefreshNormalStageGimmickUI(wlsRefs)
    if not wlsRefs or not SafeIsValid(wlsRefs.wls) then return end
    if SafeIsValid(wlsRefs.gimmickTabText) then
        SetWidgetText(wlsRefs.gimmickTabText, T("스테이지 기믹"))
    end
    StageGimmickMod.RefreshTabUI(wlsRefs, nil, SetWidgetText, FormatCustomDialLabel)
end

local function SyncTabHighlightColors(refs, activeTabIdx)
    if not refs or not SafeIsValid(refs.wcg) then return end
    local wcg = refs.wcg
    local vanillaTabs = {
        [0] = wcg.TextBlock_Tab_BaseSetting,
        [1] = wcg.TextBlock_Tab_Magatama,
        [2] = wcg.TextBlock_Tab_Enemy,
        [3] = wcg.TextBlock_Tab_Syougai,
        [4] = wcg.TextBlock_Tab_SoulGimick,
        [5] = wcg.TextBlock_Tab_Item,
        [6] = wcg.TextBlock_Tab_System,
    }
    if activeTabIdx == 7 then
        for i = 0, 6 do SetTabColor(vanillaTabs[i], false) end
        SetTabColor(refs.tabText, true)
        SetTabColor(refs.stageTabText, false)
    elseif activeTabIdx == 8 then
        for i = 0, 6 do SetTabColor(vanillaTabs[i], false) end
        SetTabColor(refs.tabText, false)
        SetTabColor(refs.stageTabText, true)
    else
        SetTabColor(refs.tabText, false)
        SetTabColor(refs.stageTabText, false)
    end
end

local function BindTabControlsToUI(wcg, ctrlList)
    local ui = wcg.UIManager
    if not SafeIsValid(ui) then ui = GetUIManager() end
    if SafeIsValid(ui) and #ctrlList > 0 then
        local ok = pcall(function()
            ui:ResetButtons(ctrlList[1], ctrlList, -1)
        end)
        local count = 0
        pcall(function()
            ui.CurrentMenuButtons:ForEach(function() count = count + 1 end)
        end)
        if not ok or count == 0 then
            pcall(function()
                ui.CurrentMenuButtons = ctrlList
                ui.DefaultButton = ctrlList[1]
                ui.CurrentSelectButton = ctrlList[1]
                ctrlList[1]:OnHovered()
            end)
        end
    end
end

local function SwitchToMarathonTab(refs)
    if not refs or not SafeIsValid(refs.wcg) then return end
    local wcg = refs.wcg
    pcall(function()
        wcg.WidgetSwitcher_CustomGame:SetActiveWidgetIndex(7)
        BindTabControlsToUI(wcg, refs.controls)
        SyncTabHighlightColors(refs, 7)
        RT.LastWcgTabIndex = 7
        RefreshMarathonPanelUI(refs)
        Log("Switched to Tab 7 [마라톤]")
    end)
end

local function SwitchToStagePresetTab(refs)
    if not refs or not SafeIsValid(refs.wcg) or not SafeIsValid(refs.stageGimmickCanvas) then return end
    local wcg = refs.wcg
    pcall(function()
        local selLvl = select(1, GetSelectedStageDiffFromWCG(wcg))
        if SafeIsValid(refs.dialSgStage) then
            refs.dialSgStage.LevelVal = selLvl
            pcall(function() refs.dialSgStage:RefleshDaialText() end)
        end
        wcg.WidgetSwitcher_CustomGame:SetActiveWidgetIndex(8)
        BindTabControlsToUI(wcg, refs.stageGimmickControls)
        SyncTabHighlightColors(refs, 8)
        RT.LastWcgTabIndex = 8
        RefreshMarathonPanelUI(refs)
        Log("Switched to Tab 8 [스테이지 기믹]")
    end)
end

local function SetupMarathonTabWidgets(wcg)
    if RT.ModOutdated then
        if RT.NotifyOutdatedFn then RT.NotifyOutdatedFn(false) end
        return
    end
    local refs = BuildOrResolveMarathonWidgets(wcg)
    if not refs then return end
    RT.ActiveWCG = refs

    local ui = wcg.UIManager
    if not SafeIsValid(ui) then ui = GetUIManager() end

    pcall(function()
        local function setupDial(dial, intVal, levelVal, titleLabel)
            if not SafeIsValid(dial) then return end
            dial:Setup(ui, nil, intVal or 0, false, 0, 0, 0, 0, levelVal or 4, 0, 0, 0, 0, 1, 1, 0)
            if titleLabel and SafeIsValid(dial.TextBlock_Title) then
                SetWidgetText(dial.TextBlock_Title, titleLabel)
            end
        end
        local function setupBtn(btn)
            if not SafeIsValid(btn) then return end
            btn:Setup(ui)
            btn:ResetText()
        end

        setupDial(refs.dialModLanguage, Config.modLanguage, 4, T("모드 언어"))
        setupDial(refs.dialMode, Config.mode, 4, T("마라톤 모드"))
        setupDial(refs.dialStageCount, Config.stageCount, 4, T("목표 회랑 수"))
        setupDial(refs.dialRuleMode, Config.ruleMode, 4, T("규칙 적용 방식"))
        setupDial(refs.dialSeedRule, Config.seedRule, 4, T("시드 규칙"))
        setupDial(refs.dialDeathRule, Config.deathRule, 4, T("사망 규칙"))
        setupDial(refs.dialMultiGimmick, Config.multiGimmickMode, 4, T("멀티 협동 기믹"))
        setupDial(refs.dialMultiCarry, Config.multiCarryover, 4, T("멀티 마라톤 인계"))
        setupDial(refs.dialMultiExpand, Config.multiExpandMode, 4, T("5인+ / 난입 지원"))
        setupDial(refs.dialLateJoinLobby, Config.lateJoinLobbyMode, 4, T("난입 로비 재개방"))
        setupDial(refs.dialBlockInStage, Config.blockInStageJoin, 4, T("게임 중 난입 불가"))
        setupDial(refs.dialMaxLobby, ClampMaxLobbyPlayers(Config.maxLobbyPlayers), 4, T("방 최대 인원"))
        setupDial(refs.dialRoomTitleCnt, Config.dynamicRoomTitleMode, 4, T("방제 인원수 표시"))
        setupDial(refs.dialRoomTitleTr, Config.autoTranslateRoomTitle, 4, T("방제 자동번역"))
        setupDial(refs.dialChatAutoTr, Config.autoTranslateChat, 4, T("채팅 자동번역"))
        setupDial(refs.dialPresetSrc, Config.customPresetSource, 4, T("프리셋 불러오기 기준"))
        setupDial(refs.dialGuestPerf, Config.guestPerfMode, 4, T("게스트 렉/통신 최적화"))
        setupDial(refs.dialLowSpecPerf, Config.lowSpecPerfMode, 4, T("로컬 저사양 경량 모드"))
        setupDial(refs.dialVoiceQuality, Config.voiceQualityMode, 4, T("마이크 음질 (저렉 HD)"))
        setupDial(refs.dialVoiceNoiseGate, Config.voiceNoiseGate, 4, T("주변 잡음·말소리 차단"))
        setupDial(refs.dialVoicePtt, Config.voicePttMode, 4, T("V키 누르고 말하기 (PTT)"))
        setupDial(refs.dialResultAutoSkip, ResultAutoSkipSecToIdx(Config.resultWaitAutoSkipSec), 4, T("결과창 잠수 자동 스킵"))
        setupDial(refs.dialLateJoinWarp, Config.lateJoinWarpMode, 4, T("난입 합류 위치"))
        setupDial(refs.dialLateJoinSpawn, Config.lateJoinSpawnMode, 4, T("중도 난입 모드"))
        setupDial(refs.dialShowTooltips, Config.showTooltips, 4, T("주기적 툴팁 알림"))
        setupDial(refs.dialStagePick, 0, 4, T("추가할 회랑"))
        local selLvlTab8 = select(1, GetSelectedStageDiffFromWCG(wcg))
        StageGimmickMod.SetupTabDials(refs, setupDial, setupBtn, selLvlTab8)

        setupBtn(refs.btnLoadMultiDirect)
        setupBtn(refs.btnAddStage)
        setupBtn(refs.btnSubStage)
        setupBtn(refs.btnPreset)
        setupBtn(refs.btnStart)
        setupBtn(refs.btnResume)

        SyncTabHighlightColors(refs, 0)
        RT.LastWcgTabIndex = 0
        StageGimmickMod.UnlockCustomEnemyCaps(wcg, 60)
        RefreshMagatamaListCoopLabels(wcg, true)
        RefreshMarathonPanelUI(refs)
        Log("SetupMarathonTabWidgets complete (Tab7=%d, Tab8=%d runtime native UMG controls)", #refs.controls, #(refs.stageGimmickControls or {}))
    end)
end

-- =============================================================================
-- Custom Marathon Start / Resume / Transition / Finish Logic
-- =============================================================================
local function BeginNewCustomMarathonFromWCG(wcg, forceEnable)
    local gi = GetGameInstance()
    if not SafeIsValid(gi) then return end

    local runMode = Config.mode
    if runMode == 0 then
        if not forceEnable then return end
        runMode = 1
        Config.mode = 1
        SaveConfig()
    end

    -- Read UI base difficulty & seed from WCG before vanilla GameStart runs
    local baseDiff = 1
    local baseUseSeed = false
    local baseSeed = ""
    pcall(function()
        if SafeIsValid(wcg.UMG_ButtonDaialBase_Dificulty) then
            baseDiff = tonumber(wcg.UMG_ButtonDaialBase_Dificulty.DificultVal) or 1
        end
        if SafeIsValid(wcg.UMG_ButtonDaialBase_Zahyou) then
            baseUseSeed = wcg.UMG_ButtonDaialBase_Zahyou["On/OfVal"] == true
        end
        if wcg.SeedString then
            baseSeed = wcg.SeedString:ToString()
        end
    end)

    local floors = BuildStageSequence(runMode, Config.stageCount, Config.course, gi)
    RT.ActiveRun = {
        mode = runMode,
        ruleMode = Config.ruleMode,
        seedRule = Config.seedRule,
        deathRule = Config.deathRule,
        courseTemplate = DeepCopy(Config.course),
        floors = floors,
        floorIndex = 1,
        clearedCount = 0,
        cumulativeTime = 0.0,
        baseDifficulty = baseDiff,
        baseUseSeed = baseUseSeed,
        baseSeed = baseSeed,
        runSeedId = os.time() % 100000,
        baseMapData = nil, -- captured immediately when SetupGenerateMap / LoadLevelStream receives TransUIToMapGenerateData
        carryover = nil,
        floorStartCarryover = nil,
        transitioning = false,
        needsCaptureBase = true,
        awaitingLoad = true,
    }

    -- Clear old suspend when starting a fresh run
    ClearSuspend()
    BackupVanillaPauseData(gi)

    -- Point WCG's Stage / Seed dials to Floor 1 so vanilla GameStart loads the right first map!
    local floor1Lvl = floors[1]
    pcall(function()
        if SafeIsValid(wcg.UMG_ButtonDaialBase_Stage) then
            wcg.UMG_ButtonDaialBase_Stage.LevelVal = floor1Lvl
        end
        if Config.seedRule == 0 then
            if SafeIsValid(wcg.UMG_ButtonDaialBase_Zahyou) then
                wcg.UMG_ButtonDaialBase_Zahyou["On/OfVal"] = false
            end
        elseif Config.seedRule == 1 then
            if SafeIsValid(wcg.UMG_ButtonDaialBase_Zahyou) then
                wcg.UMG_ButtonDaialBase_Zahyou["On/OfVal"] = true
            end
            local baseS = (baseSeed ~= "") and baseSeed or tostring(RT.ActiveRun.runSeedId)
            wcg.SeedString = string.format("%s-F1", baseS)
        end
    end)

    Log("Starting Custom Marathon: mode=%d, rule=%d, floors=%d, floor1=%s",
        runMode, Config.ruleMode, #floors, StageName(floor1Lvl))
end

local function SyncGameStateSeedForCustomLoad(gi, useSeed, seedStr)
    pcall(function()
        local gs = GetGameState()
        if SafeIsValid(gs) then
            if useSeed and type(seedStr) == "string" and seedStr ~= "" then
                gs.SeedString = seedStr
            else
                gs.SeedString = "000000000"
            end
        end
    end)
end

local function ResumeSuspendedCustomMarathon(wcg)
    local susp = ReadSuspend()
    if type(susp) ~= "table" or not susp.floorIndex or not susp.carryover then
        Notify(T("저장된 커스텀 마라톤 중단 데이터가 없습니다."), 0)
        return
    end

    local gi = GetGameInstance()
    if not SafeIsValid(gi) then return end

    BackupVanillaPauseData(gi)

    RT.ActiveRun = {
        mode = tonumber(susp.mode) or 1,
        ruleMode = tonumber(susp.ruleMode) or 0,
        seedRule = tonumber(susp.seedRule) or 0,
        deathRule = tonumber(susp.deathRule) or 0,
        courseTemplate = susp.courseTemplate or DeepCopy(C.VANILLA_8_COURSE),
        floors = susp.floors or { tonumber(susp.currentLevel) or 4 },
        floorIndex = tonumber(susp.floorIndex) or 1,
        clearedCount = tonumber(susp.clearedCount) or 0,
        cumulativeTime = tonumber(susp.cumulativeTime) or 0.0,
        baseDifficulty = tonumber(susp.baseDifficulty) or 1,
        baseUseSeed = susp.baseUseSeed == true,
        baseSeed = susp.baseSeed or "",
        runSeedId = tonumber(susp.runSeedId) or 1000,
        baseMapData = susp.baseMapData,
        carryover = susp.carryover,
        floorStartCarryover = DeepCopy(susp.carryover),
        transitioning = false,
        needsCaptureBase = false,
    }

    local spec = ComputeFloorSpec(RT.ActiveRun, RT.ActiveRun.floorIndex, gi)
    RT.PendingApplyFloor = nil
    local overwriteItems = (RT.ActiveRun.ruleMode == 1 or RT.ActiveRun.ruleMode == 2)
    ApplyFloorSpecToGameInstance(gi, spec, overwriteItems)
    if IsMultiplayer(gi) and Config.multiGimmickMode > 0 then
        ApplyMultiMagatamaGimmicks(gi.CurrentCustomgameSeting[P.CG_MAP], Config.multiGimmickMode)
    end
    WritePauseData(gi.MarasonPauseData, RT.ActiveRun.carryover)

    Log("Resuming Custom Marathon at Floor %d (%s), cumulative=%.1fs",
        RT.ActiveRun.floorIndex, StageName(spec.level), RT.ActiveRun.cumulativeTime)

    -- Close menus and launch with IsMarasonContinu = true!
    pcall(function()
        local ui = GetUIManager()
        if SafeIsValid(ui) and SafeIsValid(ui.LevelSelectMenu) then
            ui.LevelSelectMenu:RemoveFromParent()
        end
        if SafeIsValid(wcg) then
            wcg:RemoveFromParent()
        end
        RT.ActiveWCG = nil
    end)

    local useCarry = (not IsMultiplayer(gi)) or (Config.multiCarryover == 1)
    SyncGameStateSeedForCustomLoad(gi, spec.useSeed == true, spec.seed or "")
    if MultiExpand and MultiExpand.CapturePendingCustomGame then
        MultiExpand.CapturePendingCustomGame(gi.CurrentCustomgameSeting, spec.level, spec.difficulty)
    end
    gi:LoadLevelStream(spec.level, spec.difficulty, GAMEMODE_CUSTOM, false, gi.CurrentCustomgameSeting, useCarry, false, false)
end

local function SaveCurrentSuspend(run, gi)
    if not run then return end
    local curLvl = run.floors[run.floorIndex] or 4
    local snap = {
        mode = run.mode,
        ruleMode = run.ruleMode,
        seedRule = run.seedRule,
        deathRule = run.deathRule,
        courseTemplate = run.courseTemplate,
        floors = run.floors,
        floorIndex = run.floorIndex,
        currentLevel = curLvl,
        clearedCount = run.clearedCount,
        cumulativeTime = run.cumulativeTime,
        baseDifficulty = run.baseDifficulty,
        baseUseSeed = run.baseUseSeed,
        baseSeed = run.baseSeed,
        runSeedId = run.runSeedId,
        baseMapData = run.baseMapData,
        carryover = run.carryover or run.floorStartCarryover,
    }
    if snap.carryover then
        SaveSuspend(snap)
        Log("Saved suspend checkpoint: Floor %d (%s), time=%.1fs", run.floorIndex, StageName(curLvl), run.cumulativeTime)
    end
end

local function FinishCustomMarathonVictory(run, gi, ui)
    local totalTime = run.cumulativeTime
    local cleared = run.clearedCount
    local isNewRecord = false

    if run.mode == 3 then
        if cleared > Records.endlessBestFloors then
            Records.endlessBestFloors = cleared
            Records.endlessBestTime = totalTime
            isNewRecord = true
        end
    else
        Records.courseClears = Records.courseClears + 1
        if Records.bestCourseTime == nil or totalTime < Records.bestCourseTime then
            Records.bestCourseTime = totalTime
            isNewRecord = true
        end
    end
    SaveRecords()
    ClearSuspend()
    RestoreVanillaPauseData(gi)

    local banner = (run.mode == 3)
        and T("커스텀 무한 마라톤 정산 (%d회랑 돌파!)", cleared)
        or  T("커스텀 마라톤 완주! (%d회랑 클리어)", cleared)

    RT.ActiveRun = nil
    RT.PendingApplyFloor = nil

    pcall(function()
        local clearData = {
            Clear_1_363D741442FB916A7F5837AAB05D3A5B = true,
            Time_4_DE42FD7C4DBE8CB0A68D8EA0855F8A76 = totalTime,
            ClearWithCalta_Hige_7_784464894B3E5CBA1615B1A617398A09 = false,
            ClearWithCalta_Syura_8_69F59DC54C57D63B69AEA5825C14A014 = false,
        }
        ui:DisplayMarasonResult(totalTime, isNewRecord, clearData)
        DelayOnGameThread(150, function()
            local resW = FindFirstOf("Widget_Marason_Result_C")
            if SafeIsValid(resW) and SafeIsValid(resW.TextBlock_612) then
                SetWidgetText(resW.TextBlock_612, banner)
            end
        end)
    end)
end

local function AdvanceToNextMarathonFloor(run)
    local gi = GetGameInstance()
    local ui = GetUIManager()
    if not SafeIsValid(gi) or not SafeIsValid(ui) then return end

    -- Check course completion (non-endless)
    if run.mode ~= 3 and run.floorIndex >= #run.floors then
        FinishCustomMarathonVictory(run, gi, ui)
        return
    end

    run.floorIndex = run.floorIndex + 1
    local nextSpec = ComputeFloorSpec(run, run.floorIndex, gi)
    RT.PendingApplyFloor = nextSpec
    SaveCurrentSuspend(run, gi)

    local totalTxt = (run.mode == 3) and "∞" or tostring(#run.floors)
    Notify(T("제%d/%s회랑 클리어! 다음: %s", run.clearedCount, totalTxt, StageName(nextSpec.level)), 0)

    DelayOnGameThread(1200, function()
        if RT.ActiveRun ~= run then return end
        local giNow = GetGameInstance()
        if not SafeIsValid(giNow) then return end
        local overwriteItems = (run.ruleMode == 1 or run.ruleMode == 2)
        ApplyFloorSpecToGameInstance(giNow, nextSpec, overwriteItems)
        RT.PendingApplyFloor = nil
        if IsMultiplayer(giNow) and Config.multiGimmickMode > 0 then
            ApplyMultiMagatamaGimmicks(giNow.CurrentCustomgameSeting[P.CG_MAP], Config.multiGimmickMode)
        end
        if run.carryover then
            WritePauseData(giNow.MarasonPauseData, run.carryover)
        end
        run.floorStartCarryover = DeepCopy(run.carryover)
        run.transitioning = false
        Log("Loading next floor %d: %s (diff=%d, rule=%d)",
            nextSpec.floorIdx, StageName(nextSpec.level), nextSpec.difficulty, run.ruleMode)
        local useCarry = (not IsMultiplayer(giNow)) or (Config.multiCarryover == 1)
        SyncGameStateSeedForCustomLoad(giNow, nextSpec.useSeed == true, nextSpec.seed or "")
        if MultiExpand and MultiExpand.CapturePendingCustomGame then
            MultiExpand.CapturePendingCustomGame(giNow.CurrentCustomgameSeting, nextSpec.level, nextSpec.difficulty)
        end
        giNow:LoadLevelStream(
            nextSpec.level,
            nextSpec.difficulty,
            GAMEMODE_CUSTOM,
            false,
            giNow.CurrentCustomgameSeting,
            useCarry,
            false,
            false
        )
    end)
end

local function UpdateInGameFloorBadge()
    if not RT.ActiveRun then return end
    pcall(function()
        local ui = GetUIManager()
        if not SafeIsValid(ui) or not SafeIsValid(ui.GamingUI) then return end
        local tb = ui.GamingUI.TextBlock_LevelName
        if not SafeIsValid(tb) then return end
        local curLvl = RT.ActiveRun.floors[RT.ActiveRun.floorIndex] or 4
        local badge
        if RT.ActiveRun.mode == 3 then
            badge = T("%s  [무한 %dF]", StageName(curLvl), RT.ActiveRun.floorIndex)
        else
            badge = T("%s  [마라톤 %d/%d]", StageName(curLvl), RT.ActiveRun.floorIndex, #RT.ActiveRun.floors)
        end
        if RT.ActiveRun.ruleMode == 3 and RT.ActiveRun.floorIndex > 1 then
            badge = badge .. T(" (강화 +%d)", RT.ActiveRun.floorIndex - 1)
        end
        SetWidgetText(tb, badge)
    end)
end

-- =============================================================================
-- Button / Dial Action Handlers on Tab 7
-- =============================================================================
local function HandleMarathonButtonClick(btnObj)
    local addr = btnObj:GetAddress()
    local key = RT.BtnKeyByAddr[addr]
    local isWlsBtn = false
    if not key then
        key = RT.WlsBtnKeyByAddr[addr]
        isWlsBtn = (key ~= nil)
    end
    if not key then return end
    local refs = isWlsBtn and RT.ActiveWLS or RT.ActiveWCG
    if not refs then return end
    if isWlsBtn then
        if not SafeIsValid(refs.wls) then return end
    else
        if not SafeIsValid(refs.wcg) then return end
    end

    -- Dedupe rapid double-fire (mouse BndEvt + OnClicked / keyboard)
    local now = os.clock()
    if now - RT.LastClickTime < 0.12 then return end
    RT.LastClickTime = now
    Log("Button clicked: key=%s (wls=%s)", tostring(key), tostring(isWlsBtn))

    local gi = GetGameInstance()

    if key == "addStage" then
        if #Config.course >= 30 then
            Notify(T("코스는 최대 30개 회랑까지 추가할 수 있습니다."), 0)
            return
        end
        local pick = 4
        pcall(function()
            if SafeIsValid(refs.dialStagePick) then
                pick = tonumber(refs.dialStagePick.LevelVal) or 4
            end
        end)
        if C.STAGE_NAMES[pick] then
            Config.course[#Config.course + 1] = pick
            SaveConfig()
            RefreshMarathonPanelUI(refs)
            Notify(T("코스 추가: %d. %s", #Config.course, StageName(pick)), 0)
        end

    elseif key == "subStage" then
        if #Config.course > 0 then
            local removed = table.remove(Config.course)
            SaveConfig()
            RefreshMarathonPanelUI(refs)
            Notify(T("코스 제거: ") .. StageName(removed), 0)
        end

    elseif key == "preset" then
        Config.presetCycleIdx = ((Config.presetCycleIdx or 0) + 1) % 4
        if Config.presetCycleIdx == 0 then
            Config.course = DeepCopy(C.VANILLA_8_COURSE)
            Notify(T("프리셋 적용: 기본 8스테이지 코스"), 0)
        elseif Config.presetCycleIdx == 1 then
            local hasDLC = SafeIsValid(gi) and gi.ContainDLC1 == true
            Config.course = DeepCopy(hasDLC and C.ALL_9_COURSE or C.VANILLA_8_COURSE)
            Notify(T(hasDLC and "프리셋 적용: 전체 9스테이지 (DLC 포함)" or "프리셋 적용: 기본 8스테이지 (DLC 미보유)"), 0)
        elseif Config.presetCycleIdx == 2 then
            Config.course = DeepCopy(C.SHORT_4_COURSE)
            Notify(T("프리셋 적용: 단축 4스테이지 코스"), 0)
        else
            Config.course = {}
            Notify(T("코스를 비웠습니다."), 0)
        end
        SaveConfig()
        RefreshMarathonPanelUI(refs)

    elseif key == "start" then
        -- Force enable Course mode if user left mode at OFF when explicitly pressing Start on Marathon tab
        if Config.mode == 0 then
            Config.mode = 1
            if SafeIsValid(refs.dialMode) then
                refs.dialMode.IntVal = 1
            end
            SaveConfig()
        end
        -- Prepare Floor 1 on WCG dials and mark pending start so TransUIToMapGenerateData finalizes pre-broadcast
        BeginNewCustomMarathonFromWCG(refs.wcg, true)
        RT.PendingStartFromWCG = true
        -- Trigger vanilla GameStart() so TransUIToMapGenerateData captures all 7 tabs cleanly!
        pcall(function()
            refs.wcg:GameStart()
        end)

    elseif key == "resume" then
        ResumeSuspendedCustomMarathon(refs.wcg)

    elseif key == "loadPreset" then
        LoadNormalStagePresetIntoWCG(refs.wcg, false, true)

    elseif key == "loadMultiPre" then
        LoadNormalStagePresetIntoWCG(refs.wcg, true, true)

    elseif key == "testNormal" then
        LaunchNormalStageTest(refs.wcg)

    elseif key == "savePreset" then
        local lvl, diff = GetSelectedStageDiffFromWCG(refs.wcg)
        local rowKey = StagePresetKey(lvl, diff)
        RT.PendingPresetCaptureKey = rowKey
        RT.PendingPresetCaptureLabel = string.format("%s [%s]", StageName(lvl), DiffName(diff))
        -- Invoke vanilla TransUIToMapGenerateData so our BP-Post hook captures the live Struct_CustomGameSetting cleanly!
        local outTbl = {}
        local okCall, errCall = pcall(function()
            refs.wcg:TransUIToMapGenerateData(outTbl)
        end)
        if not okCall and RT.PendingPresetCaptureKey and SafeIsValid(gi) and gi.CurrentCustomgameSeting then
            okCall, errCall = pcall(function()
                refs.wcg:TransUIToMapGenerateData(gi.CurrentCustomgameSeting)
            end)
        end
        if RT.PendingPresetCaptureKey then
            RT.PendingPresetCaptureKey = nil
            RT.PendingPresetCaptureLabel = nil
            Notify("일반 프리셋 저장 실패", 0)
            Log("ERROR calling TransUIToMapGenerateData for preset save (ok=%s): %s", tostring(okCall), tostring(errCall))
        end

    elseif key == "resetPreset" then
        local lvl, diff = GetSelectedStageDiffFromWCG(refs.wcg)
        local rowKey = StagePresetKey(lvl, diff)
        local lbl = string.format("%s [%s]", StageName(lvl), DiffName(diff))
        local hadAny = (StageOverrides.solo[rowKey] ~= nil) or (StageOverrides.multi[rowKey] ~= nil)
        if hadAny then
            SetOverrideByScope(rowKey, nil, Config.stageOverrideScope)
            SaveStageOverrides()
            SyncAllStageDataTables()
            RefreshMarathonPanelUI(refs)
            Notify("일반 프리셋 초기화 (바닐라 복원): " .. lbl, 0)
            Log("Reset stage preset override to vanilla: %s (scope=%d)", rowKey, Config.stageOverrideScope)
        else
            Notify("저장된 프리셋 없음: " .. lbl, 0)
        end

    elseif key == "resetAllPre" then
        local prevCnt = CountStageOverrides()
        StageOverrides = { solo = {}, multi = {} }
        SaveStageOverrides()
        SyncAllStageDataTables()
        RefreshMarathonPanelUI(refs)
        Notify(string.format("전체 일반 스테이지 바닐라 초기화 완료 (%d개 삭제)", prevCnt), 0)
        Log("Reset ALL normal stage preset overrides (%d cleared)", prevCnt)

    elseif StageGimmickMod.HandleButtonClick(key, refs) then
        if RT.ActiveWCG and SafeIsValid(RT.ActiveWCG.wcg) then RefreshMarathonPanelUI(RT.ActiveWCG) end
        if RT.ActiveWLS and SafeIsValid(RT.ActiveWLS.wls) then RefreshNormalStageGimmickUI(RT.ActiveWLS) end

    elseif key == "reloadJson" then
        local ov = Json.read_file(C.STAGE_OVERRIDES_PATH)
        if type(ov) == "table" then
            StageOverrides = NormalizeStageOverridesTable(ov)
            TableOverrideVersion = TableOverrideVersion + 1
            SyncAllStageDataTables()
            RefreshMarathonPanelUI(refs)
            local totalC, sC, mC = CountStageOverrides()
            Notify(string.format("stage_overrides.json 다시 읽기 완료 (솔로 %d / 멀티 %d)", sC, mC), 0)
            Log("Reloaded stage_overrides.json (total=%d, solo=%d, multi=%d)", totalC, sC, mC)
        else
            Notify("stage_overrides.json 읽기 실패 (JSON 문법 확인)", 0)
        end
    end
end

local function SyncDialToConfig(dialObj)
    if not SafeIsValid(dialObj) then return end
    local addr = dialObj:GetAddress()
    local key = RT.DialKeyByAddr[addr]
    local isWlsDial = false
    if not key then
        key = RT.WlsDialKeyByAddr[addr]
        isWlsDial = (key ~= nil)
    end
    if not key then
        key = RT.OptDialKeyByAddr[addr]
    end
    if not key then return end
    local val = tonumber(dialObj.IntVal) or 0
    local changed = false

    if key == "modLanguage" then
        local ml = math.floor(val + 0.5)
        if ml < 0 or ml > 5 then ml = 0 end
        Config.modLanguage = ml
        changed = true
        if MultiExpand and MultiExpand.OnModLanguageChanged then
            pcall(MultiExpand.OnModLanguageChanged)
        end
        if RT.ActiveWCG and SafeIsValid(RT.ActiveWCG.wcg) then
            RefreshMagatamaListCoopLabels(RT.ActiveWCG.wcg, false)
        end
        Notify(T("모드 언어: %s", I18n.GetLanguageLabel(ml)), 0)
    elseif key == "mode" then
        Config.mode = val; changed = true
    elseif key == "stageCount" then
        Config.stageCount = val; changed = true
    elseif key == "ruleMode" then
        Config.ruleMode = val; changed = true
    elseif key == "seedRule" then
        Config.seedRule = val; changed = true
    elseif key == "deathRule" then
        Config.deathRule = val; changed = true
    elseif key == "multiGimmick" then
        Config.multiGimmickMode = val; changed = true
    elseif key == "multiCarry" then
        Config.multiCarryover = val; changed = true
    elseif key == "multiExpand" then
        Config.multiExpandMode = val; changed = true
    elseif key == "lateJoinLobby" then
        Config.lateJoinLobbyMode = val; changed = true
    elseif key == "blockInStageJoin" then
        Config.blockInStageJoin = (val == 0) and 0 or 1; changed = true
        if MultiExpand and MultiExpand.ApplyBlockInStageJoin then
            MultiExpand.ApplyBlockInStageJoin(true)
        end
    elseif key == "maxLobby" then
        local maxP = ClampMaxLobbyPlayers(val)
        Config.maxLobbyPlayers = maxP
        changed = true
        local liveOk, curMem = false, 0
        if MultiExpand and MultiExpand.SetConfiguredMaxLobbyPlayers then
            maxP, liveOk, curMem = MultiExpand.SetConfiguredMaxLobbyPlayers(maxP, true)
        elseif MultiExpand and MultiExpand.ApplyMaxLobbyPlayers then
            MultiExpand.ApplyMaxLobbyPlayers(maxP, true)
        end
        if liveOk then
            if curMem > maxP then
                Notify(T("방 최대 인원 설정: %d인 (현재 %d명 접속 중 -> 인원 감소/다음 방에 완전 반영)", maxP, curMem), 0)
            else
                Notify(T("방 최대 인원 즉시 반영: %d인 (열린 EOS 방·방제 동시 갱신)", maxP), 0)
            end
        else
            Notify(T("방 최대 인원 설정: %d인 (다음 방 생성 시 적용)", maxP), 0)
        end
    elseif key == "roomTitleCnt" then
        Config.dynamicRoomTitleMode = val; changed = true
        if MultiExpand and MultiExpand.ForceSyncRoomTitleNow then
            pcall(MultiExpand.ForceSyncRoomTitleNow)
        end
    elseif key == "roomTitleTr" then
        Config.autoTranslateRoomTitle = (val == 0) and 0 or 1; changed = true
        if MultiExpand and MultiExpand.OnRoomTitleTranslateSettingChanged then
            pcall(MultiExpand.OnRoomTitleTranslateSettingChanged)
        end
        Notify(T("방제 자동번역: %s", Config.autoTranslateRoomTitle ~= 0 and "ON" or "OFF"), 0)
    elseif key == "chatAutoTr" then
        Config.autoTranslateChat = val; changed = true
    elseif key == "customPresetSrc" then
        Config.customPresetSource = val; changed = true
        RT.AutoMultiPresetMode = nil
        if RT.ActiveWCG and SafeIsValid(RT.ActiveWCG.wcg) then
            local wantM = ShouldUseMultiPreset(GetGameInstance())
            if wantM then
                if LoadNormalStagePresetIntoWCG(RT.ActiveWCG.wcg, true, false, false) then
                    RT.AutoMultiPresetMode = "multi"
                end
            end
        end
    elseif key == "guestPerfMode" then
        Config.guestPerfMode = val; changed = true
        if MultiExpand then
            if MultiExpand.OptimizeMultiplayerNetBandwidth then MultiExpand.OptimizeMultiplayerNetBandwidth(true) end
            if MultiExpand.OptimizeStageActorReplication then MultiExpand.OptimizeStageActorReplication(true) end
        end
        Notify(T("게스트 렉/통신 최적화: ") .. T(C.GUEST_PERF_LABELS[val] or tostring(val)), 0)
    elseif key == "lowSpecPerfMode" then
        Config.lowSpecPerfMode = val; changed = true
        if MultiExpand and MultiExpand.ApplyLocalLowSpecPerfMode then
            MultiExpand.ApplyLocalLowSpecPerfMode(true)
        end
        Notify(T("로컬 저사양 경량 모드: ") .. T(C.LOW_SPEC_PERF_LABELS[val] or tostring(val)), 0)
    elseif key == "voiceQualityMode" then
        Config.voiceQualityMode = val; changed = true
        if MultiExpand and MultiExpand.ApplyVoiceQualityMode then
            MultiExpand.ApplyVoiceQualityMode(true)
        end
        Notify(T("마이크 음질: ") .. T(C.VOICE_QUALITY_LABELS[val] or tostring(val)), 0)
    elseif key == "voiceNoiseGate" then
        Config.voiceNoiseGate = val; changed = true
        if MultiExpand and MultiExpand.ApplyVoiceFilterMode then
            MultiExpand.ApplyVoiceFilterMode()
        end
        Notify(T("주변 잡음·말소리 차단: ") .. T(C.VOICE_NOISE_GATE_LABELS[val] or tostring(val)), 0)
    elseif key == "voicePttMode" then
        Config.voicePttMode = (val == 1) and 1 or 0; changed = true
        if MultiExpand and MultiExpand.ApplyVoiceFilterMode then
            MultiExpand.ApplyVoiceFilterMode()
        end
        if Config.voicePttMode == 1 then
            Notify(T("V키 누르고 말하기: ON (게임 옵션 마이크는 상시/켜짐으로 두세요)"), 0)
        else
            Notify(T("V키 누르고 말하기: OFF (상시 마이크)"), 0)
        end
    elseif key == "resultAutoSkip" then
        local sec = C.RESULT_AUTO_SKIP_VALS[val]
        if sec == nil then sec = 30 end
        Config.resultWaitAutoSkipSec = sec
        changed = true
        Notify(T("결과창 잠수 자동 스킵: ") .. T(C.RESULT_AUTO_SKIP_LABELS[val] or tostring(sec)), 0)
    elseif key == "lateJoinWarp" then
        Config.lateJoinWarpMode = val; changed = true
    elseif key == "lateJoinSpawn" then
        Config.lateJoinSpawnMode = val; changed = true
        Notify(T("중도 난입 모드: ") .. ((MultiExpand and MultiExpand.GetLateJoinSpawnModeLabel and MultiExpand.GetLateJoinSpawnModeLabel(val)) or tostring(val)), 0)
    elseif key == "showTooltips" then
        Config.showTooltips = (val == 0) and 0 or 1; changed = true
        Notify(T("주기적 툴팁 알림: ") .. (Config.showTooltips ~= 0 and "ON" or "OFF"), 0)
    elseif key == "kaguraChaosMode" then
        if KaguraChaos and KaguraChaos.SetEnabled then
            KaguraChaos.SetEnabled(val == 1, false)
            local actual = KaguraChaos.IsEnabled() and 1 or 0
            pcall(function() dialObj.IntVal = actual end)
        end
        FormatCustomDialLabel(dialObj)
        return
    else
        local activeRefs = isWlsDial and RT.ActiveWLS or RT.ActiveWCG
        local handledSg, saveSg = StageGimmickMod.HandleDialChange(key, dialObj, val, activeRefs)
        if handledSg then
            if saveSg then
                SaveConfig()
            end
            FormatCustomDialLabel(dialObj)
            if RT.ActiveWCG and SafeIsValid(RT.ActiveWCG.wcg) then
                RefreshMarathonPanelUI(RT.ActiveWCG)
            end
            if RT.ActiveWLS and SafeIsValid(RT.ActiveWLS.wls) then
                RefreshNormalStageGimmickUI(RT.ActiveWLS)
            end
            return
        end
    end

    if changed then
        SaveConfig()
        FormatCustomDialLabel(dialObj)
        if RT.ActiveWCG then
            RefreshMarathonPanelUI(RT.ActiveWCG)
        end
        if RT.ActiveOpt and SafeIsValid(RT.ActiveOpt.opt) then
            pcall(function()
                if SafeIsValid(RT.ActiveOpt.dialVoicePtt) then
                    RT.ActiveOpt.dialVoicePtt.IntVal = Config.voicePttMode
                    FormatCustomDialLabel(RT.ActiveOpt.dialVoicePtt)
                end
                if SafeIsValid(RT.ActiveOpt.dialVoiceNoiseGate) then
                    RT.ActiveOpt.dialVoiceNoiseGate.IntVal = Config.voiceNoiseGate
                    FormatCustomDialLabel(RT.ActiveOpt.dialVoiceNoiseGate)
                end
                if SafeIsValid(RT.ActiveOpt.dialVoiceQuality) then
                    RT.ActiveOpt.dialVoiceQuality.IntVal = Config.voiceQualityMode
                    FormatCustomDialLabel(RT.ActiveOpt.dialVoiceQuality)
                end
            end)
        end
    end
end

-- =============================================================================
-- In-Game Sound Options (Widget_OptionMenu_C) Native Voice Dial Injection
-- Injects V-Key PTT, Background Noise/Voice Gate, and HD Voice Quality directly
-- into VerticalBox_SoundSettings with full mouse & keyboard/gamepad support!
-- =============================================================================
local OptSoundUI = {}

local function IsOptionVBoxActive(optMenu, vb)
    if not SafeIsValid(optMenu) or not SafeIsValid(vb) then return false end
    local sw = optMenu.WidgetSwitcher_148
    if not SafeIsValid(sw) then return false end
    local active = false
    pcall(function()
        local actW = sw:GetActiveWidget()
        if not SafeIsValid(actW) then return end
        local actAddr = actW:GetAddress()
        local cur = vb
        for _ = 1, 8 do
            if not SafeIsValid(cur) then break end
            if cur:GetAddress() == actAddr then
                active = true
                return
            end
            cur = cur:GetParent()
        end
    end)
    return active
end

function OptSoundUI.IsSoundTabActive(optMenu)
    return SafeIsValid(optMenu) and IsOptionVBoxActive(optMenu, optMenu.VerticalBox_SoundSettings)
end

function OptSoundUI.IsGameTabActive(optMenu)
    return SafeIsValid(optMenu) and IsOptionVBoxActive(optMenu, optMenu.VerticalBox_GameSettings)
end

function OptSoundUI.RefreshDials(refs)
    if not refs or not SafeIsValid(refs.opt) then return end
    local function syncOne(d, titleKey, cfgVal)
        if not SafeIsValid(d) then return end
        pcall(function()
            local lbl = T(titleKey)
            d.IntVal = cfgVal
            d.Text = FText(lbl)
            if SafeIsValid(d.TextBlock_Title) then SetWidgetText(d.TextBlock_Title, lbl) end
        end)
        FormatCustomDialLabel(d)
    end
    syncOne(refs.dialVoicePtt,       "V키 누르고 말하기 (PTT)", Config.voicePttMode)
    syncOne(refs.dialVoiceNoiseGate, "주변 잡음·말소리 차단",   Config.voiceNoiseGate)
    syncOne(refs.dialVoiceQuality,   "마이크 음질 (저렉 HD)",   Config.voiceQualityMode)
    if SafeIsValid(refs.dialKaguraChaos) then
        local canUse = KaguraChaos and KaguraChaos.CanUseInGameplayOptions and KaguraChaos.CanUseInGameplayOptions(GetGameInstance()) or false
        pcall(function() refs.dialKaguraChaos:SetVisibility(canUse and 0 or 2) end)
        local curOn = (KaguraChaos and KaguraChaos.IsEnabled and KaguraChaos.IsEnabled()) and 1 or 0
        syncOne(refs.dialKaguraChaos, "혼돈의 카구라 방울 모드", curOn)
    end
end

function OptSoundUI.SyncTabButtons(optMenu)
    if not SafeIsValid(optMenu) then return end
    local vb = nil
    if OptSoundUI.IsSoundTabActive(optMenu) then
        vb = optMenu.VerticalBox_SoundSettings
    elseif OptSoundUI.IsGameTabActive(optMenu) then
        vb = optMenu.VerticalBox_GameSettings
    else
        return
    end
    local ui = optMenu.UIManager
    if not SafeIsValid(ui) then ui = GetUIManager() end
    if not SafeIsValid(vb) or not SafeIsValid(ui) then return end
    pcall(function()
        local cnt = tonumber(vb:GetChildrenCount()) or 0
        if cnt <= 0 then return end
        local btns = {}
        local curSel = ui.CurrentSelectButton
        local curSelAddr = SafeIsValid(curSel) and curSel:GetAddress() or 0
        local keepSel = nil
        for i = 0, cnt - 1 do
            local ch = vb:GetChildAt(i)
            if SafeIsValid(ch) then
                local vis = 0
                pcall(function() vis = tonumber(ch:GetVisibility()) or 0 end)
                if vis ~= 1 and vis ~= 2 then -- not Collapsed / Hidden
                    btns[#btns + 1] = ch
                    if curSelAddr ~= 0 and ch:GetAddress() == curSelAddr then
                        keepSel = ch
                    end
                end
            end
        end
        if #btns > 0 then
            ui:ResetButtons(keepSel or btns[1], btns, -1)
        end
    end)
end

function OptSoundUI.StepDial(dial, isRight)
    if not SafeIsValid(dial) then return end
    local addr = dial:GetAddress()
    if not RT.OptDialKeyByAddr[addr] then return end
    local now = os.clock()
    if RT.LastOptDialStepAddr == addr and (now - (RT.LastOptDialStepAt or 0)) < 0.08 then
        return
    end
    RT.LastOptDialStepAddr = addr
    RT.LastOptDialStepAt = now

    local cur = tonumber(dial.IntVal) or 0
    local lo  = tonumber(dial.DaialIntMin) or 0
    local hi  = tonumber(dial.DaialIntMax) or 1
    local nxt = isRight and (cur + 1) or (cur - 1)
    if nxt > hi then nxt = lo elseif nxt < lo then nxt = hi end
    dial.IntVal = nxt
    pcall(function() dial:RefleshDaialText() end)
    FormatCustomDialLabel(dial)
    pcall(function()
        local snd = dial.Sound_Hover
        local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
        if SafeIsValid(snd) and SafeIsValid(gsStatics) then
            gsStatics:PlaySound2D(dial, snd, 1.0, 1.0, 0.0, nil, nil, true)
        end
    end)
    SyncDialToConfig(dial)
    DelayOnGameThread(10, function()
        if SafeIsValid(dial) then FormatCustomDialLabel(dial) end
    end)
end

function OptSoundUI.FlushAndSave()
    local refs = RT.ActiveOpt
    if not refs then return end
    local changed = false
    local vqChanged = false
    local vfChanged = false
    pcall(function()
        if SafeIsValid(refs.dialVoicePtt) then
            local v = (math.floor((tonumber(refs.dialVoicePtt.IntVal) or 0) + 0.5) == 1) and 1 or 0
            if Config.voicePttMode ~= v then
                Config.voicePttMode = v
                changed = true
                vfChanged = true
            end
        end
        if SafeIsValid(refs.dialVoiceNoiseGate) then
            local v = math.floor((tonumber(refs.dialVoiceNoiseGate.IntVal) or 2) + 0.5)
            if v < 0 then v = 0 elseif v > 3 then v = 3 end
            if Config.voiceNoiseGate ~= v then
                Config.voiceNoiseGate = v
                changed = true
                vfChanged = true
            end
        end
        if SafeIsValid(refs.dialVoiceQuality) then
            local v = math.floor((tonumber(refs.dialVoiceQuality.IntVal) or 1) + 0.5)
            if v < 0 then v = 0 elseif v > 2 then v = 2 end
            if Config.voiceQualityMode ~= v then
                Config.voiceQualityMode = v
                changed = true
                vqChanged = true
            end
        end
        if SafeIsValid(refs.dialKaguraChaos) and KaguraChaos and KaguraChaos.CanUseInGameplayOptions and KaguraChaos.CanUseInGameplayOptions(GetGameInstance()) then
            local wantK = (math.floor((tonumber(refs.dialKaguraChaos.IntVal) or 0) + 0.5) == 1)
            if KaguraChaos.IsEnabled() ~= wantK then
                KaguraChaos.SetEnabled(wantK, false)
            end
        end
    end)
    if changed then
        SaveConfig()
        if vfChanged and MultiExpand and MultiExpand.ApplyVoiceFilterMode then
            MultiExpand.ApplyVoiceFilterMode()
        end
        if vqChanged and MultiExpand and MultiExpand.ApplyVoiceQualityMode then
            MultiExpand.ApplyVoiceQualityMode(true)
        end
        if RT.ActiveWCG and SafeIsValid(RT.ActiveWCG.wcg) then
            RefreshMarathonPanelUI(RT.ActiveWCG)
        end
        Log("Flushed & saved Sound Options voice settings (ptt=%d, gate=%d, quality=%d)",
            Config.voicePttMode, Config.voiceNoiseGate, Config.voiceQualityMode)
    end
end

function OptSoundUI.Setup(optMenu)
    if RT.ModOutdated then return end
    if not SafeIsValid(optMenu) then return end
    local vb = optMenu.VerticalBox_SoundSettings
    local vbGame = optMenu.VerticalBox_GameSettings
    if not SafeIsValid(vb) and not SafeIsValid(vbGame) then return end
    local ui = optMenu.UIManager
    if not SafeIsValid(ui) then ui = GetUIManager() end
    local optAddr = optMenu:GetAddress()

    -- Compare by native UObject pointer address (UE4SS userdata proxies are NOT == across hook calls!)
    if RT.ActiveOpt and RT.ActiveOpt.optAddr == optAddr
        and SafeIsValid(RT.ActiveOpt.dialVoicePtt)
        and SafeIsValid(RT.ActiveOpt.dialVoiceNoiseGate)
        and SafeIsValid(RT.ActiveOpt.dialVoiceQuality)
        and ((not SafeIsValid(vbGame)) or SafeIsValid(RT.ActiveOpt.dialKaguraChaos)) then
        RT.ActiveOpt.opt = optMenu
        RT.OptDialKeyByAddr[RT.ActiveOpt.dialVoicePtt:GetAddress()]       = "voicePttMode"
        RT.OptDialKeyByAddr[RT.ActiveOpt.dialVoiceNoiseGate:GetAddress()] = "voiceNoiseGate"
        RT.OptDialKeyByAddr[RT.ActiveOpt.dialVoiceQuality:GetAddress()]   = "voiceQualityMode"
        if SafeIsValid(RT.ActiveOpt.dialKaguraChaos) then
            RT.OptDialKeyByAddr[RT.ActiveOpt.dialKaguraChaos:GetAddress()] = "kaguraChaosMode"
        end
        OptSoundUI.RefreshDials(RT.ActiveOpt)
        OptSoundUI.SyncTabButtons(optMenu)
        return
    end

    -- Clean up any previously injected dials on pooled Widget_OptionMenu_C (e.g. after Ctrl+R hot-reload)
    pcall(function()
        local vanillaAddrs = {}
        for _, propName in ipairs({
            "UMG_ButtonDaialBase_AimAsist_Item", "UMG_ButtonDaialBase_AimAsist_Shot",
            "UMG_ButtonDaialBase_BGM", "UMG_ButtonDaialBase_BGM_RandomStage",
            "UMG_ButtonDaialBase_Bloom", "UMG_ButtonDaialBase_Brightness",
            "UMG_ButtonDaialBase_ControllerVib", "UMG_ButtonDaialBase_CrouckType",
            "UMG_ButtonDaialBase_DeadBody", "UMG_ButtonDaialBase_Enviroment",
            "UMG_ButtonDaialBase_FishEye", "UMG_ButtonDaialBase_Footstep",
            "UMG_ButtonDaialBase_FPS", "UMG_ButtonDaialBase_HeadBob",
            "UMG_ButtonDaialBase_InventryDiscription", "UMG_ButtonDaialBase_InventryDisplayTime",
            "UMG_ButtonDaialBase_InvertX", "UMG_ButtonDaialBase_InvertY",
            "UMG_ButtonDaialBase_Language", "UMG_ButtonDaialBase_LightSwing",
            "UMG_ButtonDaialBase_LookCompas", "UMG_ButtonDaialBase_Master",
            "UMG_ButtonDaialBase_MotionBrur", "UMG_ButtonDaialBase_Raytracing",
            "UMG_ButtonDaialBase_Reflection", "UMG_ButtonDaialBase_Resolution",
            "UMG_ButtonDaialBase_Sensitive_Controller", "UMG_ButtonDaialBase_Sensitive_Mouse",
            "UMG_ButtonDaialBase_SFX", "UMG_ButtonDaialBase_Shadow",
            "UMG_ButtonDaialBase_SkipAfterResult", "UMG_ButtonDaialBase_SprintType",
            "UMG_ButtonDaialBase_Timer", "UMG_ButtonDaialBase_Voice",
            "UMG_ButtonDaialBase_WindowMode", "UMG_ButtonDaialBase_MicSensitive",
        }) do
            local vd = optMenu[propName]
            if SafeIsValid(vd) then
                vanillaAddrs[vd:GetAddress()] = true
            end
        end
        for _, targetVb in ipairs({ vb, vbGame }) do
            if SafeIsValid(targetVb) then
                local cnt = tonumber(targetVb:GetChildrenCount()) or 0
                local toRemove = {}
                for i = 0, cnt - 1 do
                    local ch = targetVb:GetChildAt(i)
                    if SafeIsValid(ch) and not vanillaAddrs[ch:GetAddress()] then
                        local cn = ""
                        pcall(function() cn = ch:GetClass():GetFName():ToString() end)
                        if cn == "UMG_ButtonDaialBase_C" then
                            toRemove[#toRemove + 1] = ch
                        end
                    end
                end
                for i = #toRemove, 1, -1 do
                    pcall(function() targetVb:RemoveChild(toRemove[i]) end)
                end
            end
        end
    end)

    RT.OptDialKeyByAddr = {}
    local dialClassPath = "/Game/Widget/GamePlay/UMG_ButtonDaialBase.UMG_ButtonDaialBase_C"

    local function readDialSlotStyle(refDialA, refDialB)
        local hA, pL, pT, pR, pB = 2, 0.0, 4.0, 0.0, 0.0
        pcall(function()
            local refDial = SafeIsValid(refDialA) and refDialA or refDialB
            if SafeIsValid(refDial) and SafeIsValid(refDial.Slot) then
                local sl = refDial.Slot
                if sl.HorizontalAlignment ~= nil then hA = tonumber(sl.HorizontalAlignment) or 2 end
                if sl.Padding then
                    pL = tonumber(sl.Padding.Left) or 0.0
                    pT = tonumber(sl.Padding.Top) or 4.0
                    pR = tonumber(sl.Padding.Right) or 0.0
                    pB = tonumber(sl.Padding.Bottom) or 0.0
                end
            end
        end)
        return hA, pL, pT, pR, pB
    end

    local function addOptDial(targetVb, hA, pL, pT, pR, pB, key, titleKey, minV, maxV, initVal)
        if not SafeIsValid(targetVb) then return nil end
        local d = CreateUserWidget(optMenu, dialClassPath)
        if not SafeIsValid(d) then return nil end
        local lbl = T(titleKey)
        pcall(function()
            d.DaialType = 0
            d.DaialIntMin = minV
            d.DaialIntMax = maxV
            d.Text = FText(lbl)
            if SafeIsValid(d.TextBlock_Title) then SetWidgetText(d.TextBlock_Title, lbl) end
        end)
        local vslot = targetVb:AddChildToVerticalBox(d)
        if SafeIsValid(vslot) then
            pcall(function()
                vslot:SetHorizontalAlignment(hA)
                vslot:SetPadding({ Left = pL, Top = pT, Right = pR, Bottom = pB })
            end)
        end
        RT.OptDialKeyByAddr[d:GetAddress()] = key
        pcall(function()
            d:Setup(ui, nil, initVal or 0, false, 0, 0, 0, 0, 4, 0, 0, 0, 0, 1, 1, 0)
            if SafeIsValid(d.TextBlock_Title) then SetWidgetText(d.TextBlock_Title, lbl) end
        end)
        FormatCustomDialLabel(d)
        return d
    end

    local sH, sL, sT, sR, sB = readDialSlotStyle(optMenu.UMG_ButtonDaialBase_MicSensitive, optMenu.UMG_ButtonDaialBase_Voice)
    local gH, gL, gT, gR, gB = readDialSlotStyle(optMenu.UMG_ButtonDaialBase_SkipAfterResult, optMenu.UMG_ButtonDaialBase_Timer)

    local kaguraInit = (KaguraChaos and KaguraChaos.IsEnabled and KaguraChaos.IsEnabled()) and 1 or 0
    local dialKagura = addOptDial(vbGame, gH, gL, gT, gR, gB, "kaguraChaosMode", "혼돈의 카구라 방울 모드", 0, 1, kaguraInit)
    if SafeIsValid(dialKagura) then
        local canUseK = KaguraChaos and KaguraChaos.CanUseInGameplayOptions and KaguraChaos.CanUseInGameplayOptions(GetGameInstance()) or false
        pcall(function() dialKagura:SetVisibility(canUseK and 0 or 2) end)
    end

    local refs = {
        opt = optMenu,
        optAddr = optAddr,
        dialVoicePtt       = addOptDial(vb, sH, sL, sT, sR, sB, "voicePttMode",    "V키 누르고 말하기 (PTT)", 0, 1, Config.voicePttMode),
        dialVoiceNoiseGate = addOptDial(vb, sH, sL, sT, sR, sB, "voiceNoiseGate",  "주변 잡음·말소리 차단",   0, 3, Config.voiceNoiseGate),
        dialVoiceQuality   = addOptDial(vb, sH, sL, sT, sR, sB, "voiceQualityMode","마이크 음질 (저렉 HD)",   0, 2, Config.voiceQualityMode),
        dialKaguraChaos    = dialKagura,
    }
    RT.ActiveOpt = refs
    OptSoundUI.SyncTabButtons(optMenu)
    DelayOnGameThread(40, function()
        if SafeIsValid(optMenu) then
            OptSoundUI.RefreshDials(refs)
            OptSoundUI.SyncTabButtons(optMenu)
        end
    end)
    Log("Injected Voice dials (Sound) + Chaos Kagura Bell dial (Gameplay, Hige Dandy gated) into Widget_OptionMenu!")
end

-- Widget_LevelSelect_C's vanilla DaialSelect / DisideButton / ScrollVertical interface events are empty stubs!
-- Step WLS dials cleanly in Lua (wrapping [DaialIntMin, DaialIntMax]) with 80ms dedup across keyboard + mouse arrows.
local function StepWlsDial(dial, isRight)
    if not SafeIsValid(dial) then return end
    local addr = dial:GetAddress()
    if not RT.WlsDialKeyByAddr[addr] then return end
    local now = os.clock()
    if RT.LastWlsDialStepAddr == addr and (now - (RT.LastWlsDialStepAt or 0)) < 0.08 then
        return
    end
    RT.LastWlsDialStepAddr = addr
    RT.LastWlsDialStepAt = now

    local cur = tonumber(dial.IntVal) or 0
    local lo  = tonumber(dial.DaialIntMin) or 0
    local hi  = tonumber(dial.DaialIntMax) or 1
    local nxt = isRight and (cur + 1) or (cur - 1)
    if nxt > hi then nxt = lo elseif nxt < lo then nxt = hi end
    dial.IntVal = nxt
    pcall(function() dial:RefleshDaialText() end)
    pcall(function()
        local snd = dial.Sound_Hover
        local gsStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics")
        if SafeIsValid(snd) and SafeIsValid(gsStatics) then
            gsStatics:PlaySound2D(dial, snd, 1.0, 1.0, 0.0, nil, nil, true)
        end
    end)
    SyncDialToConfig(dial)
end

-- =============================================================================
-- Safe Lazy Hook Registration (UE4SS v4.0.0 Native vs Blueprint-Post aware!)
-- NOTE: In UE4SS v4.0.0, RegisterHook on Blueprint (/Game/...) UFunctions ONLY
-- invokes argument #2 as a POST callback and ignores argument #3 completely!
-- Only Native (/Script/...) UFunctions support both (preFn, postFn).
-- =============================================================================
local HookErrorThrottle = {}
local function WrapHookCallback(funcPath, cb)
    if type(cb) ~= "function" then return cb end
    return function(...)
        local res = table.pack(pcall(cb, ...))
        if not res[1] then
            local now = os.clock()
            if (now - (HookErrorThrottle[funcPath] or 0)) >= 5.0 then
                HookErrorThrottle[funcPath] = now
                Log("WARN: Hook error [%s]: %s", tostring(funcPath), tostring(res[2]))
            end
            return
        end
        if res.n >= 2 then
            return table.unpack(res, 2, res.n)
        end
    end
end

local function RegisterHookOnce(funcPath, cbOrPre, optNativePost)
    local info = debug.getinfo(2, "Sl")
    local slotKey = info and (tostring(info.short_src or info.source) .. ":" .. tostring(info.currentline)) or tostring(cbOrPre)
    local existing = RT.HookedFunctions[funcPath]
    if existing then
        if type(existing) ~= "table" or existing.slots[slotKey] then
            return true
        end
        existing.slots[slotKey] = true
        if type(cbOrPre) == "function" then
            existing.pre[#existing.pre + 1] = WrapHookCallback(funcPath, cbOrPre)
        end
        if existing.isNative and type(optNativePost) == "function" then
            if existing.hasPost then
                existing.post[#existing.post + 1] = WrapHookCallback(funcPath .. ":post", optNativePost)
            else
                Log("WARN: Native hook %s registered post callback after pre-only hook (%s)", tostring(funcPath), tostring(slotKey))
            end
        end
        return true
    end

    local isNative = funcPath:sub(1, 8) == "/Script/"
    -- Always attach both pre+post dispatchers on /Script/ native hooks so later modules (e.g. SecurityShield)
    -- can safely register a post callback even if another module attached a pre-only callback first!
    local hasPost = isNative
    local entry = {
        isNative = isNative,
        hasPost = hasPost,
        slots = { [slotKey] = true },
        pre = {},
        post = {},
    }
    if type(cbOrPre) == "function" then
        entry.pre[1] = WrapHookCallback(funcPath, cbOrPre)
    end
    if isNative and type(optNativePost) == "function" then
        entry.post[1] = WrapHookCallback(funcPath .. ":post", optNativePost)
    end

    local function dispatchList(list, ...)
        local retVal = nil
        for i = 1, #list do
            local r = list[i](...)
            if r ~= nil then retVal = r end
        end
        if retVal ~= nil then return retVal end
    end

    local ok = pcall(function()
        if hasPost then
            RegisterHook(funcPath,
                function(...) return dispatchList(entry.pre, ...) end,
                function(...) return dispatchList(entry.post, ...) end
            )
        else
            RegisterHook(funcPath, function(...) return dispatchList(entry.pre, ...) end)
        end
    end)
    if ok then
        RT.HookedFunctions[funcPath] = entry
        Log("Hooked (%s): %s", isNative and "Native" or "BP-Post", funcPath)
        return true
    end
    return false
end

local function ForceSwitchLevelSelectToExtra(wls)
    if not SafeIsValid(wls) then return end
    local ok, err = pcall(function()
        if wls.IsOpningDificulty == true then
            pcall(function() wls["Open/CloseDificulty"](wls, false) end)
        end
        if SafeIsValid(wls.WidgetSwitcher_Level_Extra) then
            wls.WidgetSwitcher_Level_Extra:SetActiveWidgetIndex(1)
        end
        if SafeIsValid(wls.WidgetSwitcher_Extra) then
            wls.WidgetSwitcher_Extra:SetActiveWidgetIndex(0)
        end
        SetTabColor(wls.TextBlock_Tab_Extra, true)
        SetTabColor(wls.TextBlock_Tab_Story, false)
        SetTabColor(wls.TextBlock_Tab_DLC, false)
        wls.IsOpenMarasonPauseDataQuestion = false
        wls.IsOpenMagatamaCharengeMenu = false
        if SafeIsValid(wls.CanvasPanel_Marason_PasueDataQuestion) then
            wls.CanvasPanel_Marason_PasueDataQuestion:SetVisibility(2)
        end
        local ui = wls.UIManager
        if not SafeIsValid(ui) then ui = GetUIManager() end
        local extraBtns = {}
        for _, nm in ipairs({
            "UMG_ButtonBase_MagatamaCharenge",
            "UMG_ButtonBase_CustomGAme",
            "UMG_ButtonBase_Marason",
            "UMG_ButtonBase_SecretRoom",
        }) do
            local b = wls[nm]
            if SafeIsValid(b) and SafeIsValid(b:GetParent()) then
                extraBtns[#extraBtns + 1] = b
            end
        end
        local firstBtn = extraBtns[1]
        if SafeIsValid(ui) and SafeIsValid(firstBtn) then
            local okReset = pcall(function()
                ui:ResetButtons(firstBtn, extraBtns, -1)
            end)
            local count = 0
            pcall(function()
                ui.CurrentMenuButtons:ForEach(function() count = count + 1 end)
            end)
            if not okReset or count == 0 then
                pcall(function()
                    ui.CurrentMenuButtons = extraBtns
                    ui.DefaultButton = firstBtn
                    ui.CurrentSelectButton = firstBtn
                    firstBtn:OnHovered()
                end)
            end
        end
        pcall(function()
            if firstBtn == wls.UMG_ButtonBase_CustomGAme and wls.Hover_ExtraDiscription_CustomGame then
                wls:Hover_ExtraDiscription_CustomGame()
            elseif firstBtn == wls.UMG_ButtonBase_MagatamaCharenge and wls.Hover_ExtraDiscription_MagatamaCharenge then
                wls:Hover_ExtraDiscription_MagatamaCharenge()
            end
        end)
        RT.LastWlsExtraIdx = 1
        Log("ForceSwitchLevelSelectToExtra activated (fallback, buttons=%d)", #extraBtns)
    end)
    if not ok then
        Log("ERROR in ForceSwitchLevelSelectToExtra: %s", tostring(err))
    end
end

local function SyncWlsGimmickTabHighlight(wls, isGimmickActive)
    if not SafeIsValid(wls) then return end
    if isGimmickActive then
        SetTabColor(wls.TextBlock_Tab_Story, false)
        SetTabColor(wls.TextBlock_Tab_DLC, false)
        SetTabColor(wls.TextBlock_Tab_Extra, false)
    end
    if RT.ActiveWLS and RT.ActiveWLS.wls == wls and SafeIsValid(RT.ActiveWLS.gimmickTabText) then
        SetTabColor(RT.ActiveWLS.gimmickTabText, isGimmickActive == true)
    end
end

local function SwitchToNormalGimmickTab(wlsRefs)
    if not wlsRefs or not SafeIsValid(wlsRefs.wls) or not SafeIsValid(wlsRefs.stageGimmickCanvas) then return end
    local wls = wlsRefs.wls
    pcall(function()
        if wls.IsOpningDificulty == true then
            pcall(function() wls["Open/CloseDificulty"](wls, false) end)
        end
        wls.IsOpenMarasonMenu = false
        wls.IsOpenMarasonPauseDataQuestion = false
        wls.IsOpenMagatamaCharengeMenu = false
        if SafeIsValid(wls.CanvasPanel_Marason_PasueDataQuestion) then
            wls.CanvasPanel_Marason_PasueDataQuestion:SetVisibility(2)
        end
        if SafeIsValid(wls.WidgetSwitcher_Level_Extra) then
            wls.WidgetSwitcher_Level_Extra:SetActiveWidgetIndex(2)
        end
        local ui = wls.UIManager
        if not SafeIsValid(ui) then ui = GetUIManager() end
        if SafeIsValid(ui) then
            pcall(function() ui.CurrentMenuWidget = wls end)
        end
        BindTabControlsToUI(wls, wlsRefs.stageGimmickControls)
        SyncWlsGimmickTabHighlight(wls, true)
        RT.LastWlsExtraIdx = 2
        RefreshNormalStageGimmickUI(wlsRefs)
        Log("Switched Widget_LevelSelect to Tab [스테이지 기믹]")
    end)
end

local function SetupNormalStageGimmickTab(wls)
    if not SafeIsValid(wls) then return end
    local isMulti = IsMultiplayer(wls)
    if isMulti and (not IsRoomHost()) then return end

    if RT.ActiveWLS and RT.ActiveWLS.wls == wls and SafeIsValid(RT.ActiveWLS.stageGimmickCanvas)
        and SafeIsValid(RT.ActiveWLS.gimmickTabButton) and SafeIsValid(RT.ActiveWLS.gimmickTabButton:GetParent()) then
        RefreshNormalStageGimmickUI(RT.ActiveWLS)
        return
    end

    local wlsRefs = { wls = wls, isNormalTab = true }
    RT.WlsDialKeyByAddr = {}
    RT.WlsBtnKeyByAddr = {}

    local ok, err = pcall(function()
        local outer = wls.WidgetTree
        if not SafeIsValid(outer) then outer = wls end
        local layoutLib = GetWidgetLayoutLib()
        local storyBtn = wls.Button_Tab_Story
        local tabGrid = SafeIsValid(storyBtn) and storyBtn:GetParent() or nil
        if not SafeIsValid(tabGrid) then error("UniformGridPanel_0 not found on Widget_LevelSelect") end

        if layoutLib then
            pcall(function()
                local ugSlot = layoutLib:SlotAsCanvasSlot(tabGrid)
                if SafeIsValid(ugSlot) then
                    local o = ugSlot:GetOffsets()
                    ugSlot:SetOffsets({
                        Left = o.Left,
                        Top = o.Top,
                        Right = math.max(tonumber(o.Right) or 1220.0, 1220.0),
                        Bottom = o.Bottom,
                    })
                end
                if SafeIsValid(wls.Widget_TabIcon) then
                    local rSlot = layoutLib:SlotAsCanvasSlot(wls.Widget_TabIcon)
                    if SafeIsValid(rSlot) then
                        local o = rSlot:GetOffsets()
                        rSlot:SetOffsets({ Left = 580.0, Top = o.Top, Right = o.Right, Bottom = o.Bottom })
                    end
                end
                if SafeIsValid(wls.Widget_TabIcon_1) then
                    local lSlot = layoutLib:SlotAsCanvasSlot(wls.Widget_TabIcon_1)
                    if SafeIsValid(lSlot) then
                        local o = lSlot:GetOffsets()
                        lSlot:SetOffsets({ Left = -675.0, Top = o.Top, Right = o.Right, Bottom = o.Bottom })
                    end
                end
            end)
        end
        pcall(function() tabGrid:SetVisibility(4) end) -- SelfHitTestInvisible: buttons clickable, empty cells pass through
        if SafeIsValid(wls.CanvasPanel_Tab) then
            -- CRITICAL: ESlateVisibility::SelfHitTestInvisible (4), NEVER Visible (0)!
            -- Visible (0) makes the full-screen CanvasPanel_Tab overlay absorb all mouse clicks on stage panels below it!
            wls.CanvasPanel_Tab:SetVisibility(4)
        end

        -- Find existing gimmick tab button or append to next free UniformGrid column
        local tabBtn, tabTxt = nil, nil
        local existingCount = tonumber(tabGrid:GetChildrenCount()) or 0
        local maxCol = -1
        for i = 0, existingCount - 1 do
            local ch = tabGrid:GetChildAt(i)
            if SafeIsValid(ch) then
                local chName = ""
                pcall(function() chName = ch:GetFullName() end)
                local isVanilla = (SafeIsValid(wls.Button_Tab_Story) and ch:GetAddress() == wls.Button_Tab_Story:GetAddress())
                    or (SafeIsValid(wls.Button_Tab_DLC) and ch:GetAddress() == wls.Button_Tab_DLC:GetAddress())
                    or (SafeIsValid(wls.Button_Tab_Extra) and ch:GetAddress() == wls.Button_Tab_Extra:GetAddress())
                if not isVanilla then
                    tabBtn = ch
                    local sb = ch:GetChildAt(0)
                    tabTxt = SafeIsValid(sb) and sb:GetChildAt(0) or nil
                else
                    local slotC = nil
                    pcall(function()
                        if ch.Slot and ch.Slot.Column ~= nil then slotC = tonumber(ch.Slot.Column) end
                    end)
                    local cIdx = slotC or i
                    if cIdx > maxCol then maxCol = cIdx end
                end
            end
        end
        if not SafeIsValid(tabBtn) then
            local colIdx = maxCol + 1
            tabBtn = ConstructUMG("/Script/UMG.Button", outer, "Button_Tab_NormalGimmick")
            local scaleBox = ConstructUMG("/Script/UMG.ScaleBox", outer, "ScaleBox_Tab_NormalGimmick")
            tabTxt = ConstructUMG("/Script/UMG.TextBlock", outer, "TextBlock_Tab_NormalGimmick")
            if SafeIsValid(tabBtn) and SafeIsValid(scaleBox) and SafeIsValid(tabTxt) then
                pcall(function() tabBtn:SetStyle(storyBtn.WidgetStyle) end)
                if SafeIsValid(wls.TextBlock_Tab_Story) then
                    pcall(function() tabTxt:SetFont(wls.TextBlock_Tab_Story.Font) end)
                end
                SetWidgetText(tabTxt, T("스테이지 기믹"))
                scaleBox:AddChild(tabTxt)
                tabBtn:AddChild(scaleBox)
                local ugSlot = tabGrid:AddChildToUniformGrid(tabBtn, 0, colIdx)
                if SafeIsValid(ugSlot) then
                    pcall(function()
                        ugSlot:SetHorizontalAlignment(2)
                        ugSlot:SetVerticalAlignment(2)
                    end)
                end
            end
        elseif SafeIsValid(tabTxt) then
            SetWidgetText(tabTxt, T("스테이지 기믹"))
        end
        wlsRefs.gimmickTabButton = tabBtn
        wlsRefs.gimmickTabText = tabTxt
        SetTabColor(tabTxt, false)

        local sw = wls.WidgetSwitcher_Level_Extra
        if not SafeIsValid(sw) then error("WidgetSwitcher_Level_Extra not found") end
        while (tonumber(sw:GetChildrenCount()) or 0) >= 3 do
            pcall(function()
                local oldP = sw:GetWidgetAtIndex(sw:GetChildrenCount() - 1)
                if SafeIsValid(oldP) then oldP:RemoveFromParent() end
            end)
        end

        local function addCanvasChildTo(canvas, child, left, top, right, bottom)
            local cslot = canvas:AddChildToCanvas(child)
            if SafeIsValid(cslot) then
                pcall(function()
                    cslot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
                    cslot:SetAlignment({ X = 0.0, Y = 0.0 })
                    cslot:SetOffsets({ Left = left, Top = top, Right = right, Bottom = bottom })
                end)
            end
            return cslot
        end

        local dialClassPath = "/Game/Widget/GamePlay/UMG_ButtonDaialBase.UMG_ButtonDaialBase_C"
        local btnClassPath  = "/Game/Widget/GamePlay/UMG_ButtonBase.UMG_ButtonBase_C"

        local function addDialTo(vbTarget, ctrlList, key, label, daialType, minV, maxV, topPad)
            local d = CreateUserWidget(wls, dialClassPath)
            if not SafeIsValid(d) then return nil end
            pcall(function()
                d.DaialType = daialType
                d.DaialIntMin = minV
                d.DaialIntMax = maxV
                d.Text = FText(label)
                if SafeIsValid(d.TextBlock_Title) then SetWidgetText(d.TextBlock_Title, label) end
            end)
            local vslot = vbTarget:AddChildToVerticalBox(d)
            if SafeIsValid(vslot) then
                pcall(function()
                    vslot:SetHorizontalAlignment(2)
                    vslot:SetPadding({ Left = 0.0, Top = topPad, Right = 0.0, Bottom = 0.0 })
                end)
            end
            ctrlList[#ctrlList + 1] = d
            RT.WlsDialKeyByAddr[d:GetAddress()] = key
            return d
        end

        local function addBtnTo(vbTarget, ctrlList, key, label, topPad)
            local b = CreateUserWidget(wls, btnClassPath)
            if not SafeIsValid(b) then return nil end
            pcall(function()
                b.Text = FText(label)
                b:ResetText()
            end)
            local vslot = vbTarget:AddChildToVerticalBox(b)
            if SafeIsValid(vslot) then
                pcall(function()
                    vslot:SetHorizontalAlignment(1)
                    vslot:SetPadding({ Left = 0.0, Top = topPad, Right = 0.0, Bottom = 0.0 })
                end)
            end
            ctrlList[#ctrlList + 1] = b
            RT.WlsBtnKeyByAddr[b:GetAddress()] = key
            return b
        end

        local function makeText(nameStr, initStr, fontSize)
            local tb = ConstructUMG("/Script/UMG.TextBlock", outer, nameStr)
            if not SafeIsValid(tb) then return nil end
            pcall(function()
                local refTb = wls.TextBlock_Tab_Story
                if SafeIsValid(refTb) then
                    tb:SetFont(refTb.Font)
                    pcall(function()
                        tb.Font.Size = fontSize
                        tb:SetFont(tb.Font)
                    end)
                end
                tb:SetColorAndOpacity({ SpecifiedColor = { R = 1.0, G = 1.0, B = 1.0, A = 1.0 }, ColorUseRule = 0 })
                tb:SetJustification(0)
                tb:SetAutoWrapText(true)
            end)
            SetWidgetText(tb, initStr)
            return tb
        end

        local function makePanelBack(canvas, nameStr)
            local imgBack = ConstructUMG("/Script/UMG.Image", outer, nameStr)
            if SafeIsValid(imgBack) then
                pcall(function()
                    imgBack:SetColorAndOpacity({ R = 0.03, G = 0.03, B = 0.05, A = 0.72 })
                    imgBack:SetVisibility(3) -- HitTestInvisible: never block clicks/scrolls
                end)
                addCanvasChildTo(canvas, imgBack, 25.0, -345.0, 770.0, 735.0)
            end
        end

        StageGimmickMod.BuildNormalTabWidgets(wls, outer, sw, wlsRefs, {
            ConstructUMG = ConstructUMG,
            addCanvasChildTo = addCanvasChildTo,
            addDialTo = addDialTo,
            addBtnTo = addBtnTo,
            makeText = makeText,
            makePanelBack = makePanelBack,
        })

        local ui = wls.UIManager
        if not SafeIsValid(ui) then ui = GetUIManager() end
        local function setupDial(dial, intVal, levelVal, titleLabel)
            if not SafeIsValid(dial) then return end
            dial:Setup(ui, nil, intVal or 0, false, 0, 0, 0, 0, levelVal or 4, 0, 0, 0, 0, 1, 1, 0)
            if titleLabel and SafeIsValid(dial.TextBlock_Title) then SetWidgetText(dial.TextBlock_Title, titleLabel) end
        end
        local function setupBtn(btn)
            if not SafeIsValid(btn) then return end
            btn:Setup(ui)
            btn:ResetText()
        end
        StageGimmickMod.SetupTabDials(wlsRefs, setupDial, setupBtn, nil)
        RefreshNormalStageGimmickUI(wlsRefs)
        RT.ActiveWLS = wlsRefs
        Log("SetupNormalStageGimmickTab complete (%d runtime UMG controls)", #(wlsRefs.stageGimmickControls or {}))
    end)
    if not ok then
        Log("ERROR building Normal Stage Gimmick tab on Widget_LevelSelect: %s", tostring(err))
    end
end

local function ReadHostUnlockState(gi)
    local st = {
        storyUnlocked = { [1] = true }, -- Level 1 is always unlocked
        hasMagatama = false,
        hasCustom   = false,
        hasMarEasy  = false,
        hasMarNorm  = false,
        hasMarHard  = false,
        hasMarVHard = false,
        hasMarason  = false,
        hasSecret   = false,
        hasAnyExtra = false,
    }
    if not SafeIsValid(gi) then return st end
    pcall(function()
        for i = 2, 10 do
            if gi["Clear_Level" .. tostring(i - 1)] == true then
                st.storyUnlocked[i] = true
            end
        end
        local lcd = gi.LevelClearData
        if lcd and lcd.ForEach then
            local idx = 0
            lcd:ForEach(function(_, elem)
                idx = idx + 1
                local entry = elem and elem:get() or nil
                if entry and idx >= 1 and idx <= 9 then
                    if entry.Clear_Easy_4_80FE75DD44DFF7ECC1887F93C658CE80 == true
                        or entry.ClearNormal_3_6580130949A6A83BC47B64A4F0732AE1 == true
                        or entry.Clear_Hard_6_4B6072C84205C51BB6219FA2EAF3C979 == true
                        or entry.Clear_VeryHard_28_46F5E4084146483DC8472788D37E657B == true then
                        st.storyUnlocked[idx + 1] = true
                    end
                end
            end)
        end
        st.hasMagatama = (gi.Extra_MagatamaCharenge == true)
        st.hasCustom   = (gi.Extra_CustomGame == true)
        st.hasMarEasy  = (gi.Extra_Marason_Easy == true)
        st.hasMarNorm  = (gi.Extra_Marason_Normal == true)
        st.hasMarHard  = (gi.Extra_Marason_Hard == true)
        st.hasMarVHard = (gi.Extra_Marason_VeryHard == true)
        st.hasMarason  = st.hasMarEasy or st.hasMarNorm or st.hasMarHard or st.hasMarVHard
        st.hasSecret   = (gi["Clear100%"] == true)
        st.hasAnyExtra = st.hasMagatama or st.hasCustom or st.hasMarason or st.hasSecret
    end)
    return st
end

local function UnlockMultiplayerLevelSelect(wls)
    if RT.ModOutdated then
        if RT.NotifyOutdatedFn then RT.NotifyOutdatedFn(false) end
        return
    end
    if not SafeIsValid(wls) then return end
    local addr = wls:GetAddress()
    local isMulti = IsMultiplayer(wls)
    local isHost = IsRoomHost()
    RT.LastWlsExtraIdx = 0
    RT.LastWlsLsIdx = 0
    Log("Widget_LevelSelect:SetupUMG fired (isMulti=%s, isHost=%s)", tostring(isMulti), tostring(isHost))
    if isMulti and (not isHost) then return end

    if isMulti and isHost then
        RT.LastUnlockedWlsAddr = addr

        local ok, err = pcall(function()
            local gi = GetGameInstance()
            local unlock = ReadHostUnlockState(gi)

            local function syncVBoxButtons(vbox, specs)
                if not SafeIsValid(vbox) then return 0 end
                local needsReorder = false
                local keepList = {}
                for _, sp in ipairs(specs) do
                    local btn = wls[sp.prop]
                    if SafeIsValid(btn) then
                        if sp.unlocked then
                            keepList[#keepList + 1] = btn
                            local par = nil
                            pcall(function() par = btn:GetParent() end)
                            if not SafeIsValid(par) then
                                needsReorder = true
                            end
                        else
                            pcall(function() btn:RemoveFromParent() end)
                            pcall(function() btn:SetVisibility(2) end)
                        end
                    end
                end
                if needsReorder then
                    for _, btn in ipairs(keepList) do
                        pcall(function() btn:RemoveFromParent() end)
                    end
                    for _, btn in ipairs(keepList) do
                        pcall(function() vbox:AddChildToVerticalBox(btn) end)
                    end
                end
                for _, btn in ipairs(keepList) do
                    pcall(function() btn:SetVisibility(0) end)
                    pcall(function() btn:SetIsEnabled(true) end)
                end
                return #keepList
            end

            -- 1) Show ONLY Story stages the Host has actually unlocked (incl. unlocked Ch.6 & Ch.10 Bosses)
            local storySpecs = {}
            for i = 1, 10 do
                storySpecs[i] = { prop = "UMG_ButtonBase_Level" .. tostring(i), unlocked = unlock.storyUnlocked[i] == true }
            end
            local storyCnt = syncVBoxButtons(wls.VerticalBox_LevelSelect, storySpecs)

            -- 2) Show Extra tab ONLY if the Host has unlocked at least one Extra mode
            local tabGrid = nil
            if SafeIsValid(wls.Button_Tab_Story) then
                tabGrid = wls.Button_Tab_Story:GetParent()
            end
            local hasDlcTab = SafeIsValid(wls.Button_Tab_DLC) and SafeIsValid(wls.Button_Tab_DLC:GetParent())
            local extraCol = hasDlcTab and 2 or 1

            if SafeIsValid(wls.Button_Tab_Extra) then
                if unlock.hasAnyExtra then
                    local curParent = wls.Button_Tab_Extra:GetParent()
                    if not SafeIsValid(curParent) and SafeIsValid(tabGrid) then
                        local slot = tabGrid:AddChildToUniformGrid(wls.Button_Tab_Extra, 0, extraCol)
                        if SafeIsValid(slot) then
                            slot:SetHorizontalAlignment(2) -- HAlign_Center
                            slot:SetVerticalAlignment(2)   -- VAlign_Center
                        end
                    end
                    wls.Button_Tab_Extra:SetVisibility(0)
                    pcall(function() wls.Button_Tab_Extra:SetIsEnabled(true) end)
                else
                    pcall(function() wls.Button_Tab_Extra:RemoveFromParent() end)
                end
            end
            if SafeIsValid(wls.CanvasPanel_Tab) then
                -- SelfHitTestInvisible (4) if any extra/DLC tab is visible; Collapsed (2) if Story-only
                wls.CanvasPanel_Tab:SetVisibility((unlock.hasAnyExtra or hasDlcTab) and 4 or 2)
            end
            wls.DisplayExtraStageTab = unlock.hasAnyExtra

            -- 3) Show ONLY unlocked Extra modes (never expose locked SecretRoom/Gallery, CustomGame, Marathon, Magatama)
            local extraCnt = syncVBoxButtons(wls.VerticalBox_ExtraMenu, {
                { prop = "UMG_ButtonBase_MagatamaCharenge", unlocked = unlock.hasMagatama },
                { prop = "UMG_ButtonBase_CustomGAme",       unlocked = unlock.hasCustom },
                { prop = "UMG_ButtonBase_Marason",          unlocked = unlock.hasMarason },
                { prop = "UMG_ButtonBase_SecretRoom",       unlocked = unlock.hasSecret },
            })

            -- 4) Show Magatama Challenge courses ONLY if Extra_MagatamaCharenge is unlocked
            local magSpecs = {}
            for i = 1, 8 do
                magSpecs[i] = { prop = "UMG_ButtonBase_Magatama_" .. tostring(i), unlocked = unlock.hasMagatama }
            end
            local magCnt = syncVBoxButtons(wls.VerticalBox_MagatamaCharengeMenu, magSpecs)

            -- 5) Show ONLY unlocked Vanilla Marathon courses (Easy / Normal / Hard / VeryHard)
            local marCnt = syncVBoxButtons(wls.VerticalBox_MarasonMenu, {
                { prop = "UMG_ButtonBase_Marason_Couse1", unlocked = unlock.hasMarEasy },
                { prop = "UMG_ButtonBase_Marason_Couse2", unlocked = unlock.hasMarNorm },
                { prop = "UMG_ButtonBase_Marason_Couse3", unlocked = unlock.hasMarHard },
                { prop = "UMG_ButtonBase_Marason_Couse4", unlocked = unlock.hasMarVHard },
            })

            -- Refresh UIManager button list for Story tab so keyboard/gamepad navigation matches unlocked stages
            local ui = wls.UIManager
            if not SafeIsValid(ui) then ui = GetUIManager() end
            local curEx = 0
            local curLs = 0
            pcall(function()
                if SafeIsValid(wls.WidgetSwitcher_Level_Extra) then curEx = tonumber(wls.WidgetSwitcher_Level_Extra:GetActiveWidgetIndex()) or 0 end
                if SafeIsValid(wls.WidgetSwitcher_LevelSelect) then curLs = tonumber(wls.WidgetSwitcher_LevelSelect:GetActiveWidgetIndex()) or 0 end
            end)
            if SafeIsValid(ui) and curEx == 0 and curLs == 0 and SafeIsValid(wls.UMG_ButtonBase_Level1) then
                local storyBtns = {}
                for i = 1, 10 do
                    local b = wls["UMG_ButtonBase_Level" .. tostring(i)]
                    if SafeIsValid(b) and SafeIsValid(b:GetParent()) then
                        storyBtns[#storyBtns + 1] = b
                    end
                end
                if #storyBtns > 0 then
                    pcall(function() ui:ResetButtons(storyBtns[1], storyBtns, -1) end)
                end
            end

            Log("Synced Multiplayer LevelSelect by Host unlocks (story=%d/10, extra=%d/4, magatama=%d/8, marathon=%d/4, col=%d)",
                storyCnt, extraCnt, magCnt, marCnt, extraCol)
        end)
        if not ok then
            Log("ERROR syncing Multiplayer LevelSelect: %s", tostring(err))
        end
    end

    -- Add native [스테이지 기믹] tab on Widget_LevelSelect for BOTH Solo AND Multiplayer Host!
    SetupNormalStageGimmickTab(wls)
end

local function TryRegisterAllHooks()
    -- SecurityShield MUST register first so pre+post RPC firewall hooks attach ahead of all other hooks!
    SecurityShield.RegisterHooks()
    MultiExpand.RegisterHooks()
    AdminMode.RegisterHooks()
    StageGimmickMod.RegisterHooks()
    -- 0a. Native override: SC2_IsExtraTabAvailable -> true for Multiplayer Host ONLY when at least one Extra mode is unlocked!
    RegisterHookOnce("/Script/ShadowCorridor2.SC2LobbyWidget:SC2_IsExtraTabAvailable",
        function() end,
        function(self, WorldContextP)
            if RT.ModOutdated then return end
            local ctx = nil
            pcall(function() if WorldContextP then ctx = WorldContextP:get() end end)
            if IsMultiplayer(ctx) and IsRoomHost() then
                local unlock = ReadHostUnlockState(GetGameInstance())
                if unlock.hasAnyExtra then
                    return true
                end
            end
        end
    )

    -- 0c. Widget_OptionMenu_C: Inject V-Key PTT, Noise Gate & HD Voice dials into Sound Settings!
    local optBase = "/Game/Widget/GamePlay/Menu/Widget_OptionMenu.Widget_OptionMenu_C:"
    RegisterHookOnce(optBase .. "SetupUMG", function(self)
        local optMenu = self:get()
        if SafeIsValid(optMenu) then
            OptSoundUI.Setup(optMenu)
        end
    end)
    RegisterHookOnce(optBase .. "BndEvt__Widget_OptionMenu_Button_Tab_Game_K2Node_ComponentBoundEvent_0_OnButtonClickedEvent__DelegateSignature", function(self)
        local optMenu = self:get()
        if SafeIsValid(optMenu) then
            OptSoundUI.Setup(optMenu)
            DelayOnGameThread(30, function()
                if SafeIsValid(optMenu) then OptSoundUI.SyncTabButtons(optMenu) end
            end)
        end
    end)
    RegisterHookOnce(optBase .. "BndEvt__Widget_OptionMenu_Button_Tab_Sound_K2Node_ComponentBoundEvent_4_OnButtonClickedEvent__DelegateSignature", function(self)
        local optMenu = self:get()
        if SafeIsValid(optMenu) then
            OptSoundUI.Setup(optMenu)
            DelayOnGameThread(30, function()
                if SafeIsValid(optMenu) then OptSoundUI.SyncTabButtons(optMenu) end
            end)
        end
    end)
    for _, tabFn in ipairs({ "ChangeTabLeft", "ChangeTabRight" }) do
        RegisterHookOnce(optBase .. tabFn, function(self)
            local optMenu = self:get()
            if SafeIsValid(optMenu) then
                DelayOnGameThread(30, function()
                    if SafeIsValid(optMenu) and (OptSoundUI.IsSoundTabActive(optMenu) or OptSoundUI.IsGameTabActive(optMenu)) then
                        OptSoundUI.Setup(optMenu)
                        OptSoundUI.SyncTabButtons(optMenu)
                    end
                end)
            end
        end)
    end
    RegisterHookOnce(optBase .. "DaialSelect", function(self, CurrentDaialP, RightP)
        local dial = nil
        pcall(function() dial = CurrentDaialP and CurrentDaialP:get() or nil end)
        if SafeIsValid(dial) and RT.OptDialKeyByAddr[dial:GetAddress()] then
            local isRight = false
            pcall(function() isRight = RightP and (RightP:get() == true) or false end)
            OptSoundUI.StepDial(dial, isRight)
        end
    end)
    for _, closeFn in ipairs({ "CancelButton", "CloseUp", "ClosedByPauseButton" }) do
        RegisterHookOnce(optBase .. closeFn, function()
            OptSoundUI.FlushAndSave()
        end)
    end

    -- 0b. Widget_LevelSelect_C: SetupUMG + Extra tab click / Q-E fallback hooks (BP-Post)
    local wlsBase = "/Game/Widget/GamePlay/Menu/Widget_LevelSelect.Widget_LevelSelect_C:"
    RegisterHookOnce(wlsBase .. "SetupUMG", function(self)
        SyncAllStageDataTables()
        local wls = self:get()
        if SafeIsValid(wls) then
            UnlockMultiplayerLevelSelect(wls)
        end
    end)

    RegisterHookOnce(wlsBase .. "BndEvt__Widget_LevelSelect_Button_Tab_Extra_K2Node_ComponentBoundEvent_1_OnButtonClickedEvent__DelegateSignature", function(self)
        local wls = self:get()
        if not SafeIsValid(wls) then return end
        SyncWlsGimmickTabHighlight(wls, false)
        local curExtra = 0
        pcall(function() curExtra = tonumber(wls.WidgetSwitcher_Level_Extra:GetActiveWidgetIndex()) or 0 end)
        if IsMultiplayer(wls) and IsRoomHost() and curExtra ~= 1 then
            ForceSwitchLevelSelectToExtra(wls)
        else
            RT.LastWlsExtraIdx = curExtra
            if curExtra == 1 then
                Log("Button_Tab_Extra switched to Extra natively!")
            end
        end
    end)

    RegisterHookOnce(wlsBase .. "BndEvt__Widget_LevelSelect_Button_Tab_Story_K2Node_ComponentBoundEvent_0_OnButtonClickedEvent__DelegateSignature", function(self)
        local wls = self:get()
        if SafeIsValid(wls) then
            pcall(function()
                if SafeIsValid(wls.WidgetSwitcher_Level_Extra) and (tonumber(wls.WidgetSwitcher_Level_Extra:GetActiveWidgetIndex()) or 0) ~= 0 then
                    wls.WidgetSwitcher_Level_Extra:SetActiveWidgetIndex(0)
                end
            end)
            SyncWlsGimmickTabHighlight(wls, false)
        end
        RT.LastWlsExtraIdx = 0
        RT.LastWlsLsIdx = 0
    end)

    RegisterHookOnce(wlsBase .. "BndEvt__Widget_LevelSelect_Button_Tab_DLC_K2Node_ComponentBoundEvent_2_OnButtonClickedEvent__DelegateSignature", function(self)
        local wls = self:get()
        if SafeIsValid(wls) then
            pcall(function()
                if SafeIsValid(wls.WidgetSwitcher_Level_Extra) and (tonumber(wls.WidgetSwitcher_Level_Extra:GetActiveWidgetIndex()) or 0) ~= 0 then
                    wls.WidgetSwitcher_Level_Extra:SetActiveWidgetIndex(0)
                end
            end)
            SyncWlsGimmickTabHighlight(wls, false)
        end
        RT.LastWlsExtraIdx = 0
        RT.LastWlsLsIdx = 1
    end)

    -- Widget_LevelSelect_C vanilla DaialSelect / DisideButton / ScrollVertical are empty stubs; wire them for Tab [스테이지 기믹]!
    RegisterHookOnce(wlsBase .. "DaialSelect", function(self, DialP, RightP)
        local wls = self:get()
        if not RT.ActiveWLS or not SafeIsValid(wls) or RT.ActiveWLS.wls ~= wls then return end
        local dial = nil
        pcall(function() dial = DialP:get() end)
        if not SafeIsValid(dial) then return end
        local isRight = false
        pcall(function() isRight = (RightP:get() == true) end)
        StepWlsDial(dial, isRight)
    end)

    RegisterHookOnce(wlsBase .. "DisideButton", function(self, BtnP)
        local wls = self:get()
        if not RT.ActiveWLS or not SafeIsValid(wls) or RT.ActiveWLS.wls ~= wls then return end
        local btn = nil
        pcall(function() btn = BtnP:get() end)
        if SafeIsValid(btn) and RT.WlsBtnKeyByAddr[btn:GetAddress()] then
            HandleMarathonButtonClick(btn)
        end
    end)

    RegisterHookOnce(wlsBase .. "ScrollVertical", function(self, AxisParam)
        local wls = self:get()
        if not RT.ActiveWLS or not SafeIsValid(wls) or RT.ActiveWLS.wls ~= wls then return end
        pcall(function()
            local tabIdx = tonumber(wls.WidgetSwitcher_Level_Extra:GetActiveWidgetIndex()) or 0
            if tabIdx == 2 then
                local axis = tonumber(AxisParam:get()) or 0
                local rightSb = RT.ActiveWLS.scrollStageGimmickInfo
                local leftSb  = RT.ActiveWLS.scrollStageGimmickControls
                local targetSb = nil
                if SafeIsValid(rightSb) and rightSb:IsHovered() == true then
                    targetSb = rightSb
                elseif SafeIsValid(leftSb) then
                    targetSb = leftSb
                else
                    targetSb = rightSb
                end
                if SafeIsValid(targetSb) then
                    local cur = tonumber(targetSb:GetScrollOffset()) or 0
                    targetSb:SetScrollOffset(math.max(0, cur - axis * 55.0))
                end
            end
        end)
    end)

    RegisterHookOnce(wlsBase .. "ChangeTabRight", function(self)
        local wls = self:get()
        if not SafeIsValid(wls) then return end
        if wls.IsOpningDificulty == true or wls.IsOpenMarasonMenu == true or wls.IsOpenMagatamaCharengeMenu == true then return end
        local hasGimmickTab = (RT.ActiveWLS and RT.ActiveWLS.wls == wls and SafeIsValid(RT.ActiveWLS.stageGimmickCanvas))
        local hasExtraTab = SafeIsValid(wls.Button_Tab_Extra) and SafeIsValid(wls.Button_Tab_Extra:GetParent())
        local hasDlcTab = SafeIsValid(wls.Button_Tab_DLC) and SafeIsValid(wls.Button_Tab_DLC:GetParent())
        local prevExtra, prevLs = RT.LastWlsExtraIdx, RT.LastWlsLsIdx
        local curExtra, curLs = 0, 0
        pcall(function()
            curExtra = tonumber(wls.WidgetSwitcher_Level_Extra:GetActiveWidgetIndex()) or 0
            curLs = tonumber(wls.WidgetSwitcher_LevelSelect:GetActiveWidgetIndex()) or 0
        end)

        if hasGimmickTab and prevExtra == 2 then
            pcall(function()
                wls.WidgetSwitcher_Level_Extra:SetActiveWidgetIndex(0)
                wls:BndEvt__Widget_LevelSelect_Button_Tab_Story_K2Node_ComponentBoundEvent_0_OnButtonClickedEvent__DelegateSignature()
            end)
            SyncWlsGimmickTabHighlight(wls, false)
            RT.LastWlsExtraIdx = 0
            RT.LastWlsLsIdx = 0
            return
        elseif hasGimmickTab and prevExtra == 1 then
            SwitchToNormalGimmickTab(RT.ActiveWLS)
            return
        elseif hasGimmickTab and (not hasExtraTab) and prevExtra == 0 and prevLs == (hasDlcTab and 1 or 0) then
            SwitchToNormalGimmickTab(RT.ActiveWLS)
            return
        elseif IsMultiplayer(wls) and IsRoomHost() and curExtra ~= 1 and prevExtra == 0 then
            local lastNormalLs = hasDlcTab and 1 or 0
            if prevLs == lastNormalLs then
                ForceSwitchLevelSelectToExtra(wls)
                SyncWlsGimmickTabHighlight(wls, false)
                return
            end
        end
        SyncWlsGimmickTabHighlight(wls, curExtra == 2)
        RT.LastWlsExtraIdx = curExtra
        RT.LastWlsLsIdx = curLs
    end)

    RegisterHookOnce(wlsBase .. "ChangeTabLeft", function(self)
        local wls = self:get()
        if not SafeIsValid(wls) then return end
        if wls.IsOpningDificulty == true or wls.IsOpenMarasonMenu == true or wls.IsOpenMagatamaCharengeMenu == true then return end
        local hasGimmickTab = (RT.ActiveWLS and RT.ActiveWLS.wls == wls and SafeIsValid(RT.ActiveWLS.stageGimmickCanvas))
        local hasExtraTab = SafeIsValid(wls.Button_Tab_Extra) and SafeIsValid(wls.Button_Tab_Extra:GetParent())
        local hasDlcTab = SafeIsValid(wls.Button_Tab_DLC) and SafeIsValid(wls.Button_Tab_DLC:GetParent())
        local prevExtra, prevLs = RT.LastWlsExtraIdx, RT.LastWlsLsIdx
        local curExtra, curLs = 0, 0
        pcall(function()
            curExtra = tonumber(wls.WidgetSwitcher_Level_Extra:GetActiveWidgetIndex()) or 0
            curLs = tonumber(wls.WidgetSwitcher_LevelSelect:GetActiveWidgetIndex()) or 0
        end)

        if hasGimmickTab and prevExtra == 0 and prevLs == 0 then
            SwitchToNormalGimmickTab(RT.ActiveWLS)
            return
        elseif hasGimmickTab and prevExtra == 2 then
            SyncWlsGimmickTabHighlight(wls, false)
            if hasExtraTab then
                if IsMultiplayer(wls) and IsRoomHost() then
                    ForceSwitchLevelSelectToExtra(wls)
                else
                    pcall(function()
                        wls.WidgetSwitcher_Level_Extra:SetActiveWidgetIndex(1)
                        wls:BndEvt__Widget_LevelSelect_Button_Tab_Extra_K2Node_ComponentBoundEvent_1_OnButtonClickedEvent__DelegateSignature()
                    end)
                    RT.LastWlsExtraIdx = 1
                end
            elseif hasDlcTab then
                pcall(function()
                    wls.WidgetSwitcher_Level_Extra:SetActiveWidgetIndex(0)
                    wls:BndEvt__Widget_LevelSelect_Button_Tab_DLC_K2Node_ComponentBoundEvent_2_OnButtonClickedEvent__DelegateSignature()
                end)
                RT.LastWlsExtraIdx = 0
                RT.LastWlsLsIdx = 1
            else
                pcall(function()
                    wls.WidgetSwitcher_Level_Extra:SetActiveWidgetIndex(0)
                    wls:BndEvt__Widget_LevelSelect_Button_Tab_Story_K2Node_ComponentBoundEvent_0_OnButtonClickedEvent__DelegateSignature()
                end)
                RT.LastWlsExtraIdx = 0
                RT.LastWlsLsIdx = 0
            end
            return
        elseif IsMultiplayer(wls) and IsRoomHost() and curExtra ~= 1 and prevExtra == 0 and prevLs == 0 then
            ForceSwitchLevelSelectToExtra(wls)
            return
        end
        SyncWlsGimmickTabHighlight(wls, curExtra == 2)
        RT.LastWlsExtraIdx = curExtra
        RT.LastWlsLsIdx = curLs
    end)

    -- 0c. Native hook: SC2_PickMapGenerateTable (POST-only + version-gated -> zero redundant writes!)
    RegisterHookOnce("/Script/ShadowCorridor2.SC2MapGenLibrary:SC2_PickMapGenerateTable",
        function() end,
        function(self, WorldCtxP, TableP, RowNameP)
            SyncAllStageDataTables()
        end
    )

    -- 1. Widget_CustomGame_C hooks (ALL BP-Post)
    local wcgBase = "/Game/Widget/GamePlay/Menu/Widget_CustomGame.Widget_CustomGame_C:"
    RegisterHookOnce(wcgBase .. "SetupUMG", function(self)
        local wcg = self:get()
        if SafeIsValid(wcg) then
            RT.PendingStartFromWCG = false
            RT.LastWcgTabIndex = 0
            SetupMarathonTabWidgets(wcg)
            StageGimmickMod.UnlockCustomEnemyCaps(wcg, 60)
            local gi = GetGameInstance()
            local wantMulti = ShouldUseMultiPreset(gi)
            if wantMulti and RT.AutoMultiPresetMode ~= "multi" then
                if LoadNormalStagePresetIntoWCG(wcg, true, false, true) then
                    RT.AutoMultiPresetMode = "multi"
                end
                StageGimmickMod.UnlockCustomEnemyCaps(wcg, 60)
            elseif not wantMulti then
                RT.AutoMultiPresetMode = "solo"
            end
        end
    end)

    RegisterHookOnce(wcgBase .. "ChangeTabRight", function(self)
        local wcg = self:get()
        if not RT.ActiveWCG or not SafeIsValid(wcg) then return end
        local prevIdx = RT.LastWcgTabIndex
        if prevIdx == 6 then
            SwitchToMarathonTab(RT.ActiveWCG)
        elseif prevIdx == 7 then
            SwitchToStagePresetTab(RT.ActiveWCG)
        elseif prevIdx == 8 then
            pcall(function()
                wcg.WidgetSwitcher_CustomGame:SetActiveWidgetIndex(0)
                wcg:BndEvt__Widget_CustomGame_Button_Tab_BaseSetting_K2Node_ComponentBoundEvent_0_OnButtonClickedEvent__DelegateSignature()
                SyncTabHighlightColors(RT.ActiveWCG, 0)
                RT.LastWcgTabIndex = 0
            end)
        else
            local cur = tonumber(wcg.WidgetSwitcher_CustomGame:GetActiveWidgetIndex()) or 0
            RT.LastWcgTabIndex = cur
            SyncTabHighlightColors(RT.ActiveWCG, cur)
        end
    end)

    RegisterHookOnce(wcgBase .. "ChangeTabLeft", function(self)
        local wcg = self:get()
        if not RT.ActiveWCG or not SafeIsValid(wcg) then return end
        local prevIdx = RT.LastWcgTabIndex
        if prevIdx == 0 then
            SwitchToStagePresetTab(RT.ActiveWCG)
        elseif prevIdx == 8 then
            SwitchToMarathonTab(RT.ActiveWCG)
        elseif prevIdx == 7 then
            pcall(function()
                wcg.WidgetSwitcher_CustomGame:SetActiveWidgetIndex(6)
                wcg:BndEvt__Widget_CustomGame_Button_Tab_System_K2Node_ComponentBoundEvent_6_OnButtonClickedEvent__DelegateSignature()
                SyncTabHighlightColors(RT.ActiveWCG, 6)
                RT.LastWcgTabIndex = 6
            end)
        else
            local cur = tonumber(wcg.WidgetSwitcher_CustomGame:GetActiveWidgetIndex()) or 0
            RT.LastWcgTabIndex = cur
            SyncTabHighlightColors(RT.ActiveWCG, cur)
        end
    end)

    -- Sync Tab 7 highlight color & LastWcgTabIndex when any vanilla tab is clicked (BP-Post)
    local vanillaTabEvents = {
        { "BndEvt__Widget_CustomGame_Button_Tab_BaseSetting_K2Node_ComponentBoundEvent_0_OnButtonClickedEvent__DelegateSignature", 0 },
        { "BndEvt__Widget_CustomGame_Button_Tab_Magatama_K2Node_ComponentBoundEvent_3_OnButtonClickedEvent__DelegateSignature",    1 },
        { "BndEvt__Widget_CustomGame_Button_Tab_Enemy_K2Node_ComponentBoundEvent_1_OnButtonClickedEvent__DelegateSignature",       2 },
        { "BndEvt__Widget_CustomGame_Button_Tab_Syougai_K2Node_ComponentBoundEvent_5_OnButtonClickedEvent__DelegateSignature",     3 },
        { "BndEvt__Widget_CustomGame_Button_Tab_SoulGimick_K2Node_ComponentBoundEvent_4_OnButtonClickedEvent__DelegateSignature",  4 },
        { "BndEvt__Widget_CustomGame_Button_Tab_Item_K2Node_ComponentBoundEvent_2_OnButtonClickedEvent__DelegateSignature",        5 },
        { "BndEvt__Widget_CustomGame_Button_Tab_System_K2Node_ComponentBoundEvent_6_OnButtonClickedEvent__DelegateSignature",      6 },
    }
    for _, ev in ipairs(vanillaTabEvents) do
        local evName, tabIdx = ev[1], ev[2]
        RegisterHookOnce(wcgBase .. evName, function(self)
            local wcg = self:get()
            if RT.ActiveWCG then
                local cur = tabIdx
                pcall(function()
                    if SafeIsValid(wcg) and SafeIsValid(wcg.WidgetSwitcher_CustomGame) then
                        cur = tonumber(wcg.WidgetSwitcher_CustomGame:GetActiveWidgetIndex()) or tabIdx
                    end
                end)
                RT.LastWcgTabIndex = cur
                SyncTabHighlightColors(RT.ActiveWCG, cur)
            end
        end)
    end

    -- Scroll Controls or List on mouse wheel when Tab 7 or Tab 8 is active (BP-Post)
    RegisterHookOnce(wcgBase .. "ScrollVertical", function(self, AxisParam)
        local wcg = self:get()
        if not RT.ActiveWCG or not SafeIsValid(wcg) then return end
        pcall(function()
            local tabIdx = tonumber(wcg.WidgetSwitcher_CustomGame:GetActiveWidgetIndex()) or 0
            if tabIdx == 7 or tabIdx == 8 then
                local axis = tonumber(AxisParam:get()) or 0
                local rightSb = (tabIdx == 7) and RT.ActiveWCG.scrollBox or RT.ActiveWCG.scrollStageGimmickInfo
                local leftSb  = (tabIdx == 7) and RT.ActiveWCG.scrollControls or RT.ActiveWCG.scrollStageGimmickControls
                local targetSb = nil
                if SafeIsValid(rightSb) and rightSb:IsHovered() == true then
                    targetSb = rightSb
                elseif SafeIsValid(leftSb) then
                    targetSb = leftSb
                else
                    targetSb = rightSb
                end
                if SafeIsValid(targetSb) then
                    local cur = tonumber(targetSb:GetScrollOffset()) or 0
                    targetSb:SetScrollOffset(math.max(0, cur - axis * 55.0))
                end
            end
        end)
    end)

    RegisterHookOnce(wcgBase .. "CancelButton", function()
        RT.PendingStartFromWCG = false
        RT.PendingSingleTestFromWCG = false
        RT.LastWcgTabIndex = 0
        RT.ActiveWCG = nil
        if RT.ActiveRun and RT.ActiveRun.awaitingLoad then
            RT.ActiveRun = nil
            RT.PendingApplyFloor = nil
            RestoreVanillaPauseData(GetGameInstance())
        end
    end)

    -- TransUIToMapGenerateData runs INSIDE GameStart right BEFORE GameInstance:LoadLevelStream -> SC2_BroadcastLoadLevelStream!
    -- Also used to capture current Tab 0~6 settings when saving a Normal Stage Preset override!
    RegisterHookOnce(wcgBase .. "TransUIToMapGenerateData", function(self, CustomGameSettingP)
        local wcg = self:get()
        if not SafeIsValid(wcg) then return end

        -- Branch A: Saving current UI settings into Data\stage_overrides.json + live DataTables
        if RT.PendingPresetCaptureKey then
            local saveKey = RT.PendingPresetCaptureKey
            local saveLbl = RT.PendingPresetCaptureLabel or saveKey
            RT.PendingPresetCaptureKey = nil
            RT.PendingPresetCaptureLabel = nil
            local okCap, errCap = pcall(function()
                local cg = CustomGameSettingP:get()
                if not cg then error("CustomGameSettingP invalid") end
                local snap = ReadMapGenerateData(cg[P.CG_MAP])
                SetOverrideByScope(saveKey, snap, Config.stageOverrideScope)
                SaveStageOverrides()
                if Config.applyStageOverrides ~= 1 then
                    Config.applyStageOverrides = 1
                    SaveConfig()
                    if RT.ActiveWCG and SafeIsValid(RT.ActiveWCG.dialStageOverride) then
                        RT.ActiveWCG.dialStageOverride.IntVal = 1
                    end
                end
                SyncAllStageDataTables()
                if RT.ActiveWCG then
                    RefreshMarathonPanelUI(RT.ActiveWCG)
                end
                Notify(string.format("일반 프리셋 저장 완료: %s (%s)", saveLbl, C.STAGE_SCOPE_LABELS[Config.stageOverrideScope] or ""), 0)
                Log("Saved normal stage preset override: %s (scope=%d, area=%d, mags=%d, enemies=%d)",
                    saveKey, Config.stageOverrideScope, tonumber(snap.MapAreaSize) or 0, #(snap.MagatamaSetting or {}), #(snap.MovableEnemies or {}))
            end)
            if not okCap then
                Notify("일반 프리셋 저장 실패: " .. saveLbl, 0)
                Log("ERROR capturing stage preset override (%s): %s", saveKey, tostring(errCap))
            end
            return
        end

        local gi = GetGameInstance()
        if not SafeIsValid(gi) then return end

        local isGameStart = RT.PendingStartFromWCG
        if not isGameStart then
            pcall(function()
                local ui = wcg.UIManager
                if not SafeIsValid(ui) then ui = GetUIManager() end
                local gsBtn = wcg.UMG_ButtonBase_GameStart
                if SafeIsValid(gsBtn) then
                    local selBtn = SafeIsValid(ui) and ui.CurrentSelectButton or nil
                    if (SafeIsValid(selBtn) and selBtn:GetAddress() == gsBtn:GetAddress())
                        or (gsBtn:IsHovered() == true)
                        or (gsBtn:HasKeyboardFocus() == true) then
                        isGameStart = true
                    end
                end
            end)
        end
        if not isGameStart then
            -- Still capture latest UI CustomGameSetting (zero-omission) in case GameStart button focus didn't match!
            pcall(function()
                local cg = CustomGameSettingP and CustomGameSettingP:get() or nil
                if cg and MultiExpand and MultiExpand.CapturePendingCustomGame then
                    MultiExpand.CapturePendingCustomGame(cg)
                end
            end)
            return
        end
        RT.PendingStartFromWCG = false

        local isSingleTest = RT.PendingSingleTestFromWCG
        RT.PendingSingleTestFromWCG = false

        local isMulti = IsMultiplayer(gi)
        if not isSingleTest and Config.mode > 0 then
            if not RT.ActiveRun or not RT.ActiveRun.needsCaptureBase then
                BeginNewCustomMarathonFromWCG(wcg, false)
            end
        else
            RT.ActiveRun = nil
        end

        local okMut, errMut = pcall(function()
            local cg = CustomGameSettingP:get()
            if not cg then return end
            if RT.ActiveRun and RT.ActiveRun.needsCaptureBase then
                RT.ActiveRun.needsCaptureBase = false
                RT.ActiveRun.baseMapData = ReadMapGenerateData(cg[P.CG_MAP])
                local spec1 = ComputeFloorSpec(RT.ActiveRun, 1, gi)
                local overwriteItems = (RT.ActiveRun.ruleMode == 1 or RT.ActiveRun.ruleMode == 2)
                WriteMapGenerateData(cg[P.CG_MAP], spec1.mapData, overwriteItems)
                cg[P.CG_LVL] = spec1.level
                cg[P.CG_DIFF] = spec1.difficulty
                cg[P.CG_USE_S] = spec1.useSeed == true
                cg[P.CG_SEED] = spec1.seed or ""
                Log("Finalized Floor 1 spec pre-broadcast (lvl=%d, diff=%d, rule=%d, multi=%s)",
                    spec1.level, spec1.difficulty, RT.ActiveRun.ruleMode, tostring(isMulti))
            end
            if isMulti and Config.multiGimmickMode > 0 then
                ApplyMultiMagatamaGimmicks(cg[P.CG_MAP], Config.multiGimmickMode)
            end
            -- Capture final exact zero-omission CustomGameSetting BEFORE GameStart calls LoadLevelStream -> SC2_BroadcastLoadLevelStream!
            if MultiExpand and MultiExpand.CapturePendingCustomGame then
                MultiExpand.CapturePendingCustomGame(cg)
            end
        end)
        if not okMut then
            Log("TransUIToMapGenerateData post-hook error: %s", tostring(errMut))
        end
    end)

    -- Hook vanilla Tab 0 "Apply Preset" button (ApllyPriset) so it loads DataTable_MapGenerate_Multi in Multiplayer (or Always Multi mode)!
    local applyingMultiPreset = false
    RegisterHookOnce(wcgBase .. "ApllyPriset", function(self)
        if applyingMultiPreset then return end
        local wcg = self:get()
        local gi = GetGameInstance()
        if not SafeIsValid(wcg) or not SafeIsValid(gi) then return end
        StageGimmickMod.UnlockCustomEnemyCaps(wcg, 60)
        local wantMulti = ShouldUseMultiPreset(gi)
        if not wantMulti then return end
        applyingMultiPreset = true
        pcall(function()
            if LoadNormalStagePresetIntoWCG(wcg, true, false, false) then
                RT.AutoMultiPresetMode = "multi"
            end
        end)
        applyingMultiPreset = false
        StageGimmickMod.UnlockCustomEnemyCaps(wcg, 60)
    end)

    RegisterHookOnce(wcgBase .. "GameStart", function()
        RT.PendingStartFromWCG = false
        RT.ActiveWCG = nil
    end)

    RegisterHookOnce(wcgBase .. "AddMagatamaList", function(self)
        local wcg = self:get()
        if SafeIsValid(wcg) then
            RefreshMagatamaListCoopLabels(wcg, false)
        end
    end)

    RegisterHookOnce(wcgBase .. "TransMapGenerateDataToUI", function(self)
        local wcg = self:get()
        if SafeIsValid(wcg) then
            StageGimmickMod.UnlockCustomEnemyCaps(wcg, 60)
            RefreshMagatamaListCoopLabels(wcg, false)
        end
    end)

    -- 2. UMG_ButtonBase & UMG_ButtonDaialBase hooks (ALL BP-Post: hook OnClicked + all 3 mouse click BndEvt handlers!)
    local btnBase = "/Game/Widget/GamePlay/UMG_ButtonBase.UMG_ButtonBase_C:"
    local btnClickFuncs = {
        "OnClicked",
        "BndEvt__Button_Center_K2Node_ComponentBoundEvent_6_OnButtonClickedEvent__DelegateSignature",
        "BndEvt__Button_Center_Right_K2Node_ComponentBoundEvent_7_OnButtonClickedEvent__DelegateSignature",
        "BndEvt__Button_Left_K2Node_ComponentBoundEvent_8_OnButtonClickedEvent__DelegateSignature",
    }
    for _, fn in ipairs(btnClickFuncs) do
        RegisterHookOnce(btnBase .. fn, function(self)
            local btn = self:get()
            if SafeIsValid(btn) then
                HandleMarathonButtonClick(btn)
            end
        end)
    end

    -- DaialSelect fires ONLY on user input (mouse arrows or keyboard/gamepad Left/Right) -> safe to save Config!
    -- Also unlocks Enum_Magatama_Floor 4..8 (Multiplayer Co-op Gimmicks) on Tab 1's UMG_ButtonDaialBase_Magatama_Floor!
    RegisterHookOnce("/Game/Widget/GamePlay/UMG_ButtonDaialBase.UMG_ButtonDaialBase_C:DaialSelect", function(self, RightPlusP)
        local dial = self:get()
        if not SafeIsValid(dial) then return end
        local dAddr = dial:GetAddress()
        if RT.OptDialKeyByAddr[dAddr] then
            RT.LastOptDialStepAddr = dAddr
            RT.LastOptDialStepAt = os.clock()
            SyncDialToConfig(dial)
            FormatCustomDialLabel(dial)
            DelayOnGameThread(10, function()
                if SafeIsValid(dial) then FormatCustomDialLabel(dial) end
            end)
            return
        end
        if RT.DialKeyByAddr[dAddr] or RT.WlsDialKeyByAddr[dAddr] then
            SyncDialToConfig(dial)
            return
        end
        if RT.ActiveWCG and SafeIsValid(RT.ActiveWCG.wcg) and SafeIsValid(RT.ActiveWCG.wcg.UMG_ButtonDaialBase_Magatama_Floor)
            and dial:GetAddress() == RT.ActiveWCG.wcg.UMG_ButtonDaialBase_Magatama_Floor:GetAddress() then
            pcall(function()
                if RT.VanillaMagDiscText == nil and SafeIsValid(RT.ActiveWCG.wcg.TextBlock_MagatamaDisc_Text) then
                    local okTxt, origTxt = pcall(function() return RT.ActiveWCG.wcg.TextBlock_MagatamaDisc_Text:GetText():ToString() end)
                    if okTxt and type(origTxt) == "string" and origTxt ~= "" then
                        RT.VanillaMagDiscText = origTxt
                    end
                end
                local isRight = RightPlusP and (RightPlusP:get() == true)
                local nextVal = (RT.LastMagFloorVal + (isRight and 1 or -1)) % 9
                RT.LastMagFloorVal = nextVal
                dial.Magatama_FloorVal = nextVal
                if nextVal >= 4 and C.MULTI_FLOOR_LABELS[nextVal] then
                    if SafeIsValid(dial.TextBlock_InDaial) then
                        SetWidgetText(dial.TextBlock_InDaial, T(C.MULTI_FLOOR_LABELS[nextVal]))
                    end
                    if SafeIsValid(RT.ActiveWCG.wcg.TextBlock_MagatamaDisc_Text) and C.MULTI_FLOOR_DESCS[nextVal] then
                        SetWidgetText(RT.ActiveWCG.wcg.TextBlock_MagatamaDisc_Text, T(C.MULTI_FLOOR_DESCS[nextVal]))
                    end
                else
                    dial:RefleshDaialText()
                    if RT.VanillaMagDiscText and SafeIsValid(RT.ActiveWCG.wcg.TextBlock_MagatamaDisc_Text) then
                        SetWidgetText(RT.ActiveWCG.wcg.TextBlock_MagatamaDisc_Text, RT.VanillaMagDiscText)
                    end
                end
            end)
        end
    end)

    -- Direct mouse `<` / `>` click backup for WLS & Option Sound dials (deduped via 80ms guard)
    RegisterHookOnce("/Game/Widget/GamePlay/UMG_ButtonDaialBase.UMG_ButtonDaialBase_C:BndEvt__UMG_ButtonDaialBase_Button_Daial_Left-_K2Node_ComponentBoundEvent_18_OnButtonClickedEvent__DelegateSignature", function(self)
        local dial = self:get()
        if not SafeIsValid(dial) then return end
        local addr = dial:GetAddress()
        if RT.WlsDialKeyByAddr[addr] then
            StepWlsDial(dial, false)
        elseif RT.OptDialKeyByAddr[addr] then
            OptSoundUI.StepDial(dial, false)
        end
    end)
    RegisterHookOnce("/Game/Widget/GamePlay/UMG_ButtonDaialBase.UMG_ButtonDaialBase_C:BndEvt__UMG_ButtonDaialBase_Button_Daial_Right+_K2Node_ComponentBoundEvent_19_OnButtonClickedEvent__DelegateSignature", function(self)
        local dial = self:get()
        if not SafeIsValid(dial) then return end
        local addr = dial:GetAddress()
        if RT.WlsDialKeyByAddr[addr] then
            StepWlsDial(dial, true)
        elseif RT.OptDialKeyByAddr[addr] then
            OptSoundUI.StepDial(dial, true)
        end
    end)

    -- RefleshDaialText is display-only -> never mutates Config or LastMagFloorVal!
    RegisterHookOnce("/Game/Widget/GamePlay/UMG_ButtonDaialBase.UMG_ButtonDaialBase_C:RefleshDaialText", function(self)
        local dial = self:get()
        if not SafeIsValid(dial) then return end
        local dAddr = dial:GetAddress()
        if RT.DialKeyByAddr[dAddr] or RT.WlsDialKeyByAddr[dAddr] or RT.OptDialKeyByAddr[dAddr] then
            FormatCustomDialLabel(dial)
            return
        end
        if RT.ActiveWCG and SafeIsValid(RT.ActiveWCG.wcg) and SafeIsValid(RT.ActiveWCG.wcg.UMG_ButtonDaialBase_Magatama_Floor)
            and dial:GetAddress() == RT.ActiveWCG.wcg.UMG_ButtonDaialBase_Magatama_Floor:GetAddress() then
            pcall(function()
                local fv = tonumber(dial.Magatama_FloorVal) or 0
                if fv >= 4 and C.MULTI_FLOOR_LABELS[fv] and SafeIsValid(dial.TextBlock_InDaial) then
                    SetWidgetText(dial.TextBlock_InDaial, T(C.MULTI_FLOOR_LABELS[fv]))
                end
            end)
        end
    end)

    -- Format Multiplayer Co-op Floor names (4..8) inside Tab 1's Magatama list rows (AddMagatamaList & TransMapGenerateDataToUI)
    RegisterHookOnce("/Game/Widget/GamePlay/Widget_MagatamaSettingList.Widget_MagatamaSettingList_C:ApplyMagatamaSetting", function(self, IndexNumberP, SettingDoorP, SettingFloorP)
        local row = self:get()
        if SafeIsValid(row) then
            pcall(function()
                local paramFv = SettingFloorP and tonumber(SettingFloorP:get())
                if paramFv and paramFv >= 4 and paramFv <= 8 then
                    row.Setting_Floor = paramFv
                end
            end)
            FormatMagatamaFloorListRow(row)
        end
    end)

    -- 3. GameInstance hooks: LoadLevelStream & SetupGenerateMap (BP-Post)
    local giBase = "/Game/Resouce/GameInstance_ShadowCorridor2.GameInstance_ShadowCorridor2_C:"
    RegisterHookOnce(giBase .. "LoadLevelStream", function(self, LoadLevelP, DificultyP, GameModeP, ReviveToBaseP, CustomgameP, IsMarasonContinuP, LoadBlackP, DeadRestartP)
        local gi = self:get()
        if not SafeIsValid(gi) then return end
        SyncAllStageDataTables()
        local lvl = tonumber(LoadLevelP:get()) or 0
        local diff = tonumber(DificultyP:get()) or 1
        local gm = tonumber(GameModeP:get()) or 0
        local reviveToBase = ReviveToBaseP and (ReviveToBaseP:get() == true)
        local isMarason = IsMarasonContinuP and (IsMarasonContinuP:get() == true)
        local loadBlack = LoadBlackP and (LoadBlackP:get() == true)
        local isDeadRestart = DeadRestartP:get() == true
        if lvl == LEVEL_TITLE then
            RT.AutoMultiPresetMode = nil
        end
        MultiExpand.OnHostLoadLevelStream(gi, lvl, diff, gm, reviveToBase, isMarason, loadBlack, isDeadRestart)
        AdminMode.OnLevelChange(gi, lvl, gm)
        StageGimmickMod.OnLevelChange(gi, lvl, gm)
        KaguraChaos.OnLevelChange(gi, lvl, gm)

        if RT.ActiveRun then
            RT.ActiveRun.awaitingLoad = false
            if lvl == LEVEL_BASE1 or lvl == LEVEL_BASE2 or lvl == LEVEL_TITLE then
                -- Returning to Base or Title: keep suspend checkpoint intact, restore vanilla MarasonPauseData
                Log("Returning to Base/Title during Custom Marathon (suspend checkpoint preserved)")
                RestoreVanillaPauseData(gi)
                RT.ActiveRun = nil
                RT.PendingApplyFloor = nil
                RT.PendingRetryRestore = false
            elseif isDeadRestart and RT.ActiveRun.deathRule == 1 and gm == GAMEMODE_CUSTOM then
                -- Floor Retry allowed: restore floor-start carryover BEFORE async level finishes loading!
                if RT.ActiveRun.floorStartCarryover then
                    WritePauseData(gi.MarasonPauseData, RT.ActiveRun.floorStartCarryover)
                    gi["Is Marason Continu"] = true
                    Log("Applied floor-start carryover for retry")
                end
            end
        end
    end)

    RegisterHookOnce(giBase .. "SetupGenerateMap", function(self)
        local gi = self:get()
        if not RT.ActiveRun or not SafeIsValid(gi) then return end

        -- NEVER mutate CurrentCustomgameSeting post-broadcast in Multiplayer (would desync Host from Guests!)
        if IsMultiplayer(gi) then
            if RT.ActiveRun.needsCaptureBase or RT.PendingApplyFloor then
                Log("WARN: Skipping post-broadcast SetupGenerateMap mutation in Multiplayer to preserve Host-Guest map sync!")
                RT.ActiveRun.needsCaptureBase = false
                RT.PendingApplyFloor = nil
            end
            return
        end

        -- Solo-only safety fallback if Floor 1 wasn't already captured during TransUIToMapGenerateData
        if RT.ActiveRun.needsCaptureBase then
            RT.ActiveRun.needsCaptureBase = false
            RT.ActiveRun.baseMapData = ReadMapGenerateData(gi.CurrentCustomgameSeting[P.CG_MAP])
            local spec1 = ComputeFloorSpec(RT.ActiveRun, 1, gi)
            local overwriteItems = (RT.ActiveRun.ruleMode == 1 or RT.ActiveRun.ruleMode == 2)
            ApplyFloorSpecToGameInstance(gi, spec1, overwriteItems)
            Log("Fallback captured base CustomGame MapGenerateData (Solo, rule=%d)", RT.ActiveRun.ruleMode)
        elseif RT.PendingApplyFloor then
            local overwriteItems = (RT.ActiveRun.ruleMode == 1 or RT.ActiveRun.ruleMode == 2)
            ApplyFloorSpecToGameInstance(gi, RT.PendingApplyFloor, overwriteItems)
            RT.PendingApplyFloor = nil
        end
    end)

    -- 3b. Diagnostic log when BP_MapGenerateManager starts GenerateMap (only when verboseLog == 1)
    RegisterHookOnce("/Game/BluePrints/Manager/BP_MapGenerateManager.BP_MapGenerateManager_C:GenerateMap", function(self)
        if not VerboseLogEnabled then return end
        local mgm = self:get()
        local gi = GetGameInstance()
        if not SafeIsValid(mgm) or not SafeIsValid(gi) then return end
        pcall(function()
            local isMulti = IsMultiplayer(gi)
            local role = isMulti and (IsRoomHost() and "HOST" or "GUEST") or "SOLO"
            local lvl = tonumber(gi.CurrentLevel) or 0
            local gm = tonumber(gi.CurrentGameMode) or 0
            local mgmArea = tonumber(mgm["Map Area Size"]) or -1
            local mgmMags = -1
            pcall(function() mgmMags = mgm["Magatama Settings"]:GetArrayNum() end)
            local cgArea, cgMags, cgRain, cgHole, cgGim = -1, -1, -1, -1, -1
            if gm == GAMEMODE_CUSTOM and gi.CurrentCustomgameSeting then
                local md = gi.CurrentCustomgameSeting[P.CG_MAP]
                if md then
                    cgArea = tonumber(md[P.MG_AREA]) or -1
                    cgRain = tonumber(md[P.MG_RAIN]) or -1
                    cgHole = tonumber(md[P.MG_HOLE]) or -1
                    cgGim  = (md[P.MG_SHOP]   == true and 1  or 0)
                           + (md[P.MG_SPRING] == true and 2  or 0)
                           + (md[P.MG_CALTA]  == true and 4  or 0)
                           + (md[P.MG_DOLL]   == true and 8  or 0)
                           + (md[P.MG_CANDLE] == true and 16 or 0)
                           + (md[P.MG_TERU]   == true and 32 or 0)
                    pcall(function() cgMags = md[P.MG_MAG]:GetArrayNum() end)
                end
            end
            local initSeed = tonumber(mgm.InitialSeedForRef) or tonumber(mgm["Initial Seed"]) or 0
            local ns = MultiExpand.GetMapSeedDebugInfo and MultiExpand.GetMapSeedDebugInfo(gi) or { hasSeed = false, seed = 0, deadbody = false }
            Log("MapGen[%s]: lvl=%d gm=%d mgmArea=%d mgmMags=%d cgArea=%d cgMags=%d cgRain=%d cgHole=%d cgGim=0x%02X initSeed=%d netSub=(has=%s,seed=%d,dead=%s)",
                role, lvl, gm, mgmArea, mgmMags, cgArea, cgMags, cgRain, cgHole, cgGim < 0 and 0 or cgGim, initSeed, tostring(ns.hasSeed), ns.seed or 0, tostring(ns.deadbody))
        end)
    end)

    -- 4. GameState hooks: StartLevel (BP-Post), SC2_RunPrepareGoal (Native Pre), GoalLevel (BP-Post)
    local gsBase = "/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:"
    RegisterHookOnce(gsBase .. "StartLevel", function(self)
        local gs = self:get()
        local gi = GetGameInstance()
        if SafeIsValid(gs) then
            MultiExpand.OnHostStartLevel(gs, gi)
            -- Post-generation map verification log (only when verboseLog == 1)
            if VerboseLogEnabled and SafeIsValid(gi) then
                pcall(function()
                    local mgm = FindFirstOf("BP_MapGenerateManager_C")
                    if SafeIsValid(mgm) then
                        pcall(function() mgm:DebugMapHash() end)
                        local isMulti = IsMultiplayer(gi)
                        local role = isMulti and (IsRoomHost() and "HOST" or "GUEST") or "SOLO"
                        local lvl = tonumber(gi.CurrentLevel) or 0
                        local gm = tonumber(gi.CurrentGameMode) or 0
                        local mgmArea = tonumber(mgm["Map Area Size"]) or -1
                        local mgmMags = -1
                        pcall(function() mgmMags = mgm["Magatama Settings"]:GetArrayNum() end)
                        local spawnedMags = tonumber(mgm.SpawnedMagatamaAmount) or -1
                        local initSeed = tonumber(mgm.InitialSeedForRef) or tonumber(mgm["Initial Seed"]) or 0
                        local hashVal = tonumber(mgm.DebugHash) or 0
                        Log("MapDone[%s]: lvl=%d gm=%d area=%d mgmMags=%d spawnedMags=%d initSeed=%d hash=%d",
                            role, lvl, gm, mgmArea, mgmMags, spawnedMags, initSeed, hashVal)
                    end
                end)
            end
        end
        if not RT.ActiveRun or not SafeIsValid(gs) then return end

        -- Restore cumulative Marathon timer (vanilla CustomGame resets StageTimer to 0 on StartLevel)
        if RT.ActiveRun.floorIndex > 1 or RT.ActiveRun.cumulativeTime > 0 then
            gs.StageTimer = RT.ActiveRun.cumulativeTime
        end

        -- Snapshot floor-start carryover on Floor 1 too (so Pause Retire or Retry works cleanly)
        if SafeIsValid(gi) then
            pcall(function()
                gi["Set Marason Pause Data"](gi, false)
                local snap = ReadPauseData(gi.MarasonPauseData)
                snap.time = RT.ActiveRun.cumulativeTime
                RT.ActiveRun.floorStartCarryover = snap
                RT.ActiveRun.carryover = DeepCopy(snap)
                SaveCurrentSuspend(RT.ActiveRun, gi)
            end)
        end

        UpdateInGameFloorBadge()
    end)

    local function EnsureMultiMarathonCarryoverAlive(snap, gi)
        if type(snap) ~= "table" or not IsMultiplayer(gi) then return end
        if (tonumber(snap.life) or 0) <= 0 then
            snap.life = 1
            snap.health = math.max(tonumber(snap.health) or 0, tonumber(snap.healthMax) or 100.0)
            Log("Custom Marathon carryover revived eliminated local player for next floor (Life=1, HP=%.0f)", snap.health)
        end
    end

    local goalIntercepted = false
    local function InterceptGoalPreDisplay(gs, gi)
        RT.ActiveRun.transitioning = true
        goalIntercepted = true
        RT.ActiveRun.cumulativeTime = tonumber(gs.StageTimer) or RT.ActiveRun.cumulativeTime
        pcall(function()
            gi["Set Marason Pause Data"](gi, false)
            local snap = ReadPauseData(gi.MarasonPauseData)
            snap.time = RT.ActiveRun.cumulativeTime
            EnsureMultiMarathonCarryoverAlive(snap, gi)
            RT.ActiveRun.carryover = snap
        end)
        -- Temporarily switch CurrentGameMode to unused enum value (4 = CharangeGame)
        -- so GoalLevel runs all cleanup and exits cleanly before DisplayGoalResult with ZERO flash!
        gi.CurrentGameMode = GAMEMODE_CHARANGE
        Log("GoalLevel intercepted pre-result on Floor %d (cumulative=%.1fs)", RT.ActiveRun.floorIndex, RT.ActiveRun.cumulativeTime)
    end

    -- Native pre-hook on SC2_RunPrepareGoal (called inside GoalLevel BEFORE CurrentGameMode switch -> DisplayGoalResult)
    RegisterHookOnce("/Script/ShadowCorridor2.SC2RunStateLibrary:SC2_RunPrepareGoal", function()
        local gs = GetGameState()
        local gi = GetGameInstance()
        if not SafeIsValid(gs) or not SafeIsValid(gi) then return end
        if tonumber(gi.CurrentGameMode) ~= GAMEMODE_CUSTOM then return end
        if IsMultiplayer(gi) and not IsRoomHost() then return end
        if not RT.ActiveRun or RT.ActiveRun.transitioning then return end
        InterceptGoalPreDisplay(gs, gi)
    end)

    RegisterHookOnce(gsBase .. "GoalLevel", function(self)
        local gs = self:get()
        local gi = GetGameInstance()
        if not SafeIsValid(gs) or not SafeIsValid(gi) then return end

        -- Modded Guest in Multiplayer: snapshot own carryover data when multiCarryover is enabled, let Host drive travel
        if IsMultiplayer(gi) and not IsRoomHost() then
            if tonumber(gi.CurrentGameMode) == GAMEMODE_CUSTOM and Config.multiCarryover == 1 then
                pcall(function()
                    gi["Set Marason Pause Data"](gi, false)
                    local mp = gi.MarasonPauseData
                    if mp and (tonumber(mp[P.MP_LIFE]) or 0) <= 0 then
                        mp[P.MP_LIFE] = 1
                        mp[P.MP_HP] = math.max(tonumber(mp[P.MP_HP]) or 0, tonumber(mp[P.MP_HPMAX]) or 100.0)
                        Log("Multiplayer Guest carryover revived for next Custom Marathon floor (Life=1, HP=%.0f)", tonumber(mp[P.MP_HP]) or 100)
                    else
                        Log("Multiplayer Guest snapshotted MarasonPauseData for next Custom Marathon floor")
                    end
                end)
            end
            return
        end

        if not RT.ActiveRun then return end

        if goalIntercepted then
            goalIntercepted = false
            gi.CurrentGameMode = GAMEMODE_CUSTOM
            RT.ActiveRun.clearedCount = RT.ActiveRun.clearedCount + 1
            AdvanceToNextMarathonFloor(RT.ActiveRun)
        elseif not RT.ActiveRun.transitioning and tonumber(gi.CurrentGameMode) == GAMEMODE_CUSTOM then
            -- Fallback if native SC2_RunPrepareGoal pre-hook was bypassed: snapshot & dismiss GoalResult cleanly
            RT.ActiveRun.transitioning = true
            RT.ActiveRun.cumulativeTime = tonumber(gs.StageTimer) or RT.ActiveRun.cumulativeTime
            pcall(function()
                gi["Set Marason Pause Data"](gi, false)
                local snap = ReadPauseData(gi.MarasonPauseData)
                snap.time = RT.ActiveRun.cumulativeTime
                EnsureMultiMarathonCarryoverAlive(snap, gi)
                RT.ActiveRun.carryover = snap
            end)
            pcall(function()
                local gr = FindFirstOf("Widget_GoalResult_C")
                if SafeIsValid(gr) then gr:RemoveFromParent() end
            end)
            Log("GoalLevel post-fallback advancing Floor %d (cumulative=%.1fs)", RT.ActiveRun.floorIndex, RT.ActiveRun.cumulativeTime)
            RT.ActiveRun.clearedCount = RT.ActiveRun.clearedCount + 1
            AdvanceToNextMarathonFloor(RT.ActiveRun)
        end
    end)

    -- 5. Widget_GameUI: keep Custom Marathon floor badge visible after SetLevelName (BP-Post)
    RegisterHookOnce("/Game/Widget/GamePlay/MainGame/Widget_GameUI.Widget_GameUI_C:SetLevelName", function()
        if RT.ActiveRun then
            UpdateInGameFloorBadge()
        end
    end)

    -- 6. BP_UIMAnager: Death interception (Permadeath -> native Marathon Dead Result screen; Solo only, BP-Post)
    RegisterHookOnce("/Game/BluePrints/Manager/BP_UIMAnager.BP_UIMAnager_C:DisplayGameoverMenu", function(self)
        if not RT.ActiveRun then return end
        if RT.ActiveRun.deathRule ~= 0 then return end -- Allow retry mode keeps vanilla GameOver menu!
        local giCheck = GetGameInstance()
        if SafeIsValid(giCheck) and IsMultiplayer(giCheck) then return end -- Preserve multiplayer Snail revive / team wipe flow

        local ui = self:get()
        local gi = GetGameInstance()
        local gs = GetGameState()
        if not SafeIsValid(ui) or not SafeIsValid(gi) or not SafeIsValid(gs) then return end

        local deadTime = tonumber(gs.StageTimer) or RT.ActiveRun.cumulativeTime
        local deadLvl = tonumber(gi.CurrentLevel) or (RT.ActiveRun.floors[RT.ActiveRun.floorIndex] or 4)
        local deadMag = tonumber(gs.MagatamaAmounts) or 0
        local reachedFloor = RT.ActiveRun.floorIndex
        local totalTxt = (RT.ActiveRun.mode == 3) and "∞" or tostring(#RT.ActiveRun.floors)

        -- Update Endless personal best if surpassed
        if RT.ActiveRun.mode == 3 and RT.ActiveRun.clearedCount > Records.endlessBestFloors then
            Records.endlessBestFloors = RT.ActiveRun.clearedCount
            Records.endlessBestTime = deadTime
            SaveRecords()
        end

        ClearSuspend()
        RestoreVanillaPauseData(gi)
        RT.ActiveRun = nil
        RT.PendingApplyFloor = nil

        -- Replace GameOverRestartMenu with native Marathon Dead Result screen
        ExecuteInGameThread(function()
            pcall(function()
                local goMenu = FindFirstOf("Widget_GameOverRestartMenu_C")
                if SafeIsValid(goMenu) then
                    goMenu:RemoveFromParent()
                end
                ui:DisplayMarasonResult_Dead(deadTime, deadLvl, deadMag)
                DelayOnGameThread(150, function()
                    local deadW = FindFirstOf("Widget_Marason_Result_Dead_C")
                    if SafeIsValid(deadW) and SafeIsValid(deadW.TextBlock_612) then
                        SetWidgetText(
                            deadW.TextBlock_612,
                            T("커스텀 마라톤 종료 (도달: 제%d/%s회랑)", reachedFloor, totalTxt)
                        )
                    end
                end)
            end)
        end)
    end)
end

-- =============================================================================
-- Mouse Click Detection for Custom Tab 7/8 & LevelSelect Normal Gimmick Tab (40ms, Game Thread only!)
-- =============================================================================
LoopOnGameThread(40, function()
    if RT.ActiveWLS then
        if not SafeIsValid(RT.ActiveWLS.wls) or not RT.ActiveWLS.wls:IsInViewport() then
            RT.ActiveWLS = nil
            RT.LastWlsGimmickBtnPressed = false
            RT.LastWlsFocusBtnAddr = nil
        else
            if SafeIsValid(RT.ActiveWLS.gimmickTabButton) then
                local pressed = false
                pcall(function() pressed = RT.ActiveWLS.gimmickTabButton:IsPressed() == true end)
                if pressed and not RT.LastWlsGimmickBtnPressed then
                    SwitchToNormalGimmickTab(RT.ActiveWLS)
                end
                RT.LastWlsGimmickBtnPressed = pressed
            end
            pcall(function()
                local tabIdx = tonumber(RT.ActiveWLS.wls.WidgetSwitcher_Level_Extra:GetActiveWidgetIndex()) or 0
                if tabIdx == 2 and SafeIsValid(RT.ActiveWLS.scrollStageGimmickControls) then
                    local ui = RT.ActiveWLS.wls.UIManager
                    if not SafeIsValid(ui) then ui = GetUIManager() end
                    if SafeIsValid(ui) and SafeIsValid(ui.CurrentSelectButton) then
                        local addr = ui.CurrentSelectButton:GetAddress()
                        if addr ~= RT.LastWlsFocusBtnAddr and (RT.WlsDialKeyByAddr[addr] or RT.WlsBtnKeyByAddr[addr]) then
                            RT.LastWlsFocusBtnAddr = addr
                            RT.ActiveWLS.scrollStageGimmickControls:ScrollWidgetIntoView(ui.CurrentSelectButton, true, 0, 0)
                        end
                    end
                end
            end)
        end
    end

    if not RT.ActiveWCG then return end
    if not SafeIsValid(RT.ActiveWCG.wcg) or not RT.ActiveWCG.wcg:IsInViewport() then
        RT.ActiveWCG = nil
        RT.LastTabBtnPressed = false
        RT.LastStageTabBtnPressed = false
        return
    end
    if SafeIsValid(RT.ActiveWCG.tabButton) then
        local pressed = false
        pcall(function() pressed = RT.ActiveWCG.tabButton:IsPressed() == true end)
        if pressed and not RT.LastTabBtnPressed then
            SwitchToMarathonTab(RT.ActiveWCG)
        end
        RT.LastTabBtnPressed = pressed
    end
    if SafeIsValid(RT.ActiveWCG.stageTabButton) then
        local pressed = false
        pcall(function() pressed = RT.ActiveWCG.stageTabButton:IsPressed() == true end)
        if pressed and not RT.LastStageTabBtnPressed then
            SwitchToStagePresetTab(RT.ActiveWCG)
        end
        RT.LastStageTabBtnPressed = pressed
    end
    -- Auto-scroll left control ScrollBox when keyboard/gamepad focus moves on Tab 7 or Tab 8
    pcall(function()
        local tabIdx = tonumber(RT.ActiveWCG.wcg.WidgetSwitcher_CustomGame:GetActiveWidgetIndex()) or 0
        local sb = (tabIdx == 7) and RT.ActiveWCG.scrollControls or ((tabIdx == 8) and RT.ActiveWCG.scrollStageGimmickControls or nil)
        if SafeIsValid(sb) then
            local ui = RT.ActiveWCG.wcg.UIManager
            if not SafeIsValid(ui) then ui = GetUIManager() end
            if SafeIsValid(ui) and SafeIsValid(ui.CurrentSelectButton) then
                local addr = ui.CurrentSelectButton:GetAddress()
                if addr ~= RT.LastFocusBtnAddr and (RT.DialKeyByAddr[addr] or RT.BtnKeyByAddr[addr]) then
                    RT.LastFocusBtnAddr = addr
                    sb:ScrollWidgetIntoView(ui.CurrentSelectButton, true, 0, 0)
                end
            end
        end
    end)
end)

-- =============================================================================
-- Hotkey: F8 (Finish Endless Custom Marathon)
-- =============================================================================
pcall(function()
    RegisterKeyBind(Key.F8, function()
        ExecuteInGameThread(function()
            if RT.ModOutdated then
                if RT.NotifyOutdatedFn then RT.NotifyOutdatedFn(true) end
                return
            end
            if not RT.ActiveRun or RT.ActiveRun.mode ~= 3 or RT.ActiveRun.transitioning then return end
            local gs = GetGameState()
            local gi = GetGameInstance()
            local ui = GetUIManager()
            if not SafeIsValid(gs) or not SafeIsValid(gi) or not SafeIsValid(ui) then return end
            if IsMultiplayer(gi) and (not IsRoomHost()) then return end
            RT.ActiveRun.transitioning = true
            RT.ActiveRun.cumulativeTime = tonumber(gs.StageTimer) or RT.ActiveRun.cumulativeTime
            pcall(function()
                gs:StageTimerSet(false, false)
                if SafeIsValid(gs.EnemyManagerRef) then
                    gs.EnemyManagerRef:CheckTimer(false)
                    gs.EnemyManagerRef:DespawnAllEnemies()
                end
                if SafeIsValid(gi.PlayerPawn) then
                    gi.PlayerPawn["DisableControll/StopCamelaShake"](gi.PlayerPawn)
                end
            end)
            Log("F8 pressed: finishing Endless Custom Marathon (%d cleared, %.1fs)", RT.ActiveRun.clearedCount, RT.ActiveRun.cumulativeTime)
            FinishCustomMarathonVictory(RT.ActiveRun, gi, ui)
        end)
    end)
end)

-- =============================================================================
-- Dynamic Bootstrap (NotifyOnNewObject + ClientRestart + Immediate Hot-Reload Scan)
-- =============================================================================
local WATCH_CLASSES = {
    { "/Game/Resouce/GameInstance_ShadowCorridor2.GameInstance_ShadowCorridor2_C", "/Game/Resouce/GameInstance_ShadowCorridor2.GameInstance_ShadowCorridor2_C:SetupGenerateMap" },
    { "/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C",       "/Game/Resouce/GameState_ShadowCorridor2.GameState_ShadowCorridor2_C:GoalLevel" },
    { "/Game/BluePrints/Manager/BP_MapGenerateManager.BP_MapGenerateManager_C",    "/Game/BluePrints/Manager/BP_MapGenerateManager.BP_MapGenerateManager_C:GenerateMap" },
    { "/Game/BluePrints/Manager/BP_EnemyManager.BP_EnemyManager_C",                "/Game/BluePrints/Manager/BP_EnemyManager.BP_EnemyManager_C:SpawnLevel5Gardians" },
    { "/Game/BluePrints/Interaction/BP_Magatama.BP_Magatama_C",                    "/Game/BluePrints/Interaction/BP_Magatama.BP_Magatama_C:SC2_MagatamaTakenRun" },
    { "/Game/BluePrints/Interaction/BP_Level7_GlassFeald.BP_Level7_GlassFeald_C",  "/Game/BluePrints/Interaction/BP_Level7_GlassFeald.BP_Level7_GlassFeald_C:Setup" },
    { "/Game/BluePrints/Interaction/BP_Level8_MashroomArea.BP_Level8_MashroomArea_C", "/Game/BluePrints/Interaction/BP_Level8_MashroomArea.BP_Level8_MashroomArea_C:Setup" },
    { "/Game/BluePrints/MapSpawnSet/Traps/BP_ExploadMashroom.BP_ExploadMashroom_C", "/Game/BluePrints/MapSpawnSet/Traps/BP_ExploadMashroom.BP_ExploadMashroom_C:Expload" },
    { "/Game/BluePrints/Enemy/Level4_Ghost/BP_Level4_Ghost.BP_Level4_Ghost_C",     "/Game/BluePrints/Enemy/Level4_Ghost/BP_Level4_Ghost.BP_Level4_Ghost_C:ReceiveBeginPlay" },
    { "/Game/BluePrints/School_MagatamaBell.School_MagatamaBell_C",                "/Game/BluePrints/School_MagatamaBell.School_MagatamaBell_C:ReceiveBeginPlay" },
    { "/Game/BluePrints/MapSpawnSet/BP_RainCurseArea.BP_RainCurseArea_C",          "/Game/BluePrints/MapSpawnSet/BP_RainCurseArea.BP_RainCurseArea_C:Setup" },
    { "/Game/BluePrints/MapSpawnSet/BP_Level5_GardianPit.BP_Level5_GardianPit_C",  "/Game/BluePrints/MapSpawnSet/BP_Level5_GardianPit.BP_Level5_GardianPit_C:ReceiveBeginPlay" },
    { "/Game/BluePrints/MapSpawnSet/BP_Higurashi_Vine.BP_Higurashi_Vine_C",        "/Game/BluePrints/MapSpawnSet/BP_Higurashi_Vine.BP_Higurashi_Vine_C:ReceiveBeginPlay" },
    { "/Game/BluePrints/Enemy/MainEnemy/Behavior/BTTask_SetPatrolPoint_GeneratedCorridor.BTTask_SetPatrolPoint_GeneratedCorridor_C", "/Game/BluePrints/Enemy/MainEnemy/Behavior/BTTask_SetPatrolPoint_GeneratedCorridor.BTTask_SetPatrolPoint_GeneratedCorridor_C:ReceiveExecuteAI" },
    { "/Game/BluePrints/Manager/BP_UIMAnager.BP_UIMAnager_C",                      "/Game/BluePrints/Manager/BP_UIMAnager.BP_UIMAnager_C:DisplayGameoverMenu" },
    { "/Game/Widget/GamePlay/Menu/Widget_LevelSelect.Widget_LevelSelect_C",        "/Game/Widget/GamePlay/Menu/Widget_LevelSelect.Widget_LevelSelect_C:SetupUMG" },
    { "/Game/Widget/GamePlay/Menu/Widget_OptionMenu.Widget_OptionMenu_C",          "/Game/Widget/GamePlay/Menu/Widget_OptionMenu.Widget_OptionMenu_C:SetupUMG" },
    { "/Game/Widget/GamePlay/Menu/Widget_CustomGame.Widget_CustomGame_C",          "/Game/Widget/GamePlay/Menu/Widget_CustomGame.Widget_CustomGame_C:GameStart" },
    { "/Game/Widget/GamePlay/UMG_ButtonBase.UMG_ButtonBase_C",                     "/Game/Widget/GamePlay/UMG_ButtonBase.UMG_ButtonBase_C:OnClicked" },
    { "/Game/Widget/GamePlay/UMG_ButtonDaialBase.UMG_ButtonDaialBase_C",           "/Game/Widget/GamePlay/UMG_ButtonDaialBase.UMG_ButtonDaialBase_C:RefleshDaialText" },
    { "/Game/Widget/GamePlay/Widget_MagatamaSettingList.Widget_MagatamaSettingList_C", "/Game/Widget/GamePlay/Widget_MagatamaSettingList.Widget_MagatamaSettingList_C:ApplyMagatamaSetting" },
    { "/Game/Widget/GamePlay/MainGame/Widget_GameUI.Widget_GameUI_C",              "/Game/Widget/GamePlay/MainGame/Widget_GameUI.Widget_GameUI_C:SetLevelName" },
}

local HookScanQueued = false
local function QueueHookScan()
    if HookScanQueued then return end
    HookScanQueued = true
    ExecuteInGameThread(function()
        HookScanQueued = false
        TryRegisterAllHooks()
        SyncAllStageDataTables()
        local existingWls = FindFirstOf("Widget_LevelSelect_C")
        if SafeIsValid(existingWls) and existingWls:IsInViewport() then
            UnlockMultiplayerLevelSelect(existingWls)
        end
        local existingWcg = FindFirstOf("Widget_CustomGame_C")
        if SafeIsValid(existingWcg) and existingWcg:IsInViewport() and (not RT.ActiveWCG or RT.ActiveWCG.wcg ~= existingWcg) then
            SetupMarathonTabWidgets(existingWcg)
        end
        local existingOpt = FindFirstOf("Widget_OptionMenu_C")
        if SafeIsValid(existingOpt) and existingOpt:IsInViewport()
            and (not RT.ActiveOpt or RT.ActiveOpt.optAddr ~= existingOpt:GetAddress()) then
            OptSoundUI.Setup(existingOpt)
        end
    end)
end

for _, entry in ipairs(WATCH_CLASSES) do
    local clsPath, sentinelFunc = entry[1], entry[2]
    pcall(function()
        NotifyOnNewObject(clsPath, function()
            if RT.HookedFunctions[sentinelFunc] then return end
            QueueHookScan()
        end)
    end)
end

pcall(function()
    RegisterHook("/Script/Engine.PlayerController:ClientRestart", function()
        pcall(TryRegisterAllHooks)
        pcall(SyncAllStageDataTables)
    end)
end)

local function OnModLanguageChanged()
    I18n.RefreshGameCulture(true)
    if MultiExpand and MultiExpand.OnModLanguageChanged then
        pcall(MultiExpand.OnModLanguageChanged)
    end
    if RT.ActiveWCG and SafeIsValid(RT.ActiveWCG.wcg) then
        if SafeIsValid(RT.ActiveWCG.dialModLanguage) then
            pcall(function() RT.ActiveWCG.dialModLanguage.IntVal = Config.modLanguage end)
        end
        RefreshMagatamaListCoopLabels(RT.ActiveWCG.wcg, false)
        RefreshMarathonPanelUI(RT.ActiveWCG)
    end
    if RT.ActiveWLS and SafeIsValid(RT.ActiveWLS.wls) then
        RefreshNormalStageGimmickUI(RT.ActiveWLS)
    end
    if RT.ActiveOpt and SafeIsValid(RT.ActiveOpt.opt) then
        OptSoundUI.RefreshDials(RT.ActiveOpt)
    end
end

SecurityShield.Init({
    Log = Log,
    LogAlways = LogAlways,
    Notify = Notify,
    T = T,
    SafeIsValid = SafeIsValid,
    GetGameInstance = GetGameInstance,
    IsMultiplayer = IsMultiplayer,
    IsRoomHost = IsRoomHost,
    RegisterHookOnce = RegisterHookOnce,
    LEVEL_TITLE = LEVEL_TITLE,
    DATA_DIR = C.DATA_DIR,
})

-- =============================================================================
-- Mandatory Latest-Version Gate (disables outdated mod versions cleanly)
-- =============================================================================
local function IsModOutdated()
    return RT.ModOutdated == true
end

local function CompareSemVer(remoteStr, localStr)
    if type(remoteStr) ~= "string" or type(localStr) ~= "string" then return nil end
    local r1, r2, r3 = remoteStr:gsub("^[vV]", ""):match("^(%d+)%.(%d+)%.?(%d*)")
    local l1, l2, l3 = localStr:gsub("^[vV]", ""):match("^(%d+)%.(%d+)%.?(%d*)")
    if not r1 or not l1 then return nil end
    local rn1, rn2, rn3 = tonumber(r1) or 0, tonumber(r2) or 0, tonumber(r3) or 0
    local ln1, ln2, ln3 = tonumber(l1) or 0, tonumber(l2) or 0, tonumber(l3) or 0
    if rn1 ~= ln1 then return (rn1 > ln1) and 1 or -1 end
    if rn2 ~= ln2 then return (rn2 > ln2) and 1 or -1 end
    if rn3 ~= ln3 then return (rn3 > ln3) and 1 or -1 end
    return 0
end

local function NotifyOutdatedMod(force)
    if not RT.ModOutdated then return end
    local now = os.clock()
    local cd = force and 2.5 or 15.0
    if (now - RT.LastOutdatedNotifyAt) < cd then return end
    RT.LastOutdatedNotifyAt = now
    local latest = (RT.LatestVersionTag ~= "" and RT.LatestVersionTag) or "latest"
    Notify(T("[업데이트 필수] 구버전 모드(v%s)는 사용할 수 없습니다! 최신 버전(%s)을 설치해 주세요. (github.com/Slibul/SC2-c-mod/releases)", MOD_VERSION, latest), 0)
end
RT.NotifyOutdatedFn = NotifyOutdatedMod

local function ActivateOutdatedLockout(latestTag)
    if RT.ModOutdated then return end
    RT.ModOutdated = true
    RT.LatestVersionTag = tostring(latestTag or "")
    RT.VerCheckSettled = true
    Config.enabled = false
    Config.multiExpandMode = 0
    Config.normalStageGimmickEnabled = 0
    Config.marathonStageGimmickEnabled = 0

    -- Revert all SC2_LobbyNative runtime patches back to vanilla defaults
    pcall(function() if type(SC2Native_SetMaxLobbyPlayers) == "function" then SC2Native_SetMaxLobbyPlayers(4) end end)
    pcall(function() if type(SC2Native_SetBaseJoinTimeout) == "function" then SC2Native_SetBaseJoinTimeout(0) end end)
    pcall(function() if type(SC2Native_SetVoiceFilter) == "function" then SC2Native_SetVoiceFilter(0, 0) end end)
    pcall(function() if type(SC2Native_SetVoiceQuality) == "function" then SC2Native_SetVoiceQuality(0) end end)
    pcall(function() if type(SC2Native_SetFixCustomExport) == "function" then SC2Native_SetFixCustomExport(false) end end)
    pcall(function() if type(SC2Native_SetAllowVersionMismatch) == "function" then SC2Native_SetAllowVersionMismatch(false) end end)
    pcall(function() if type(SC2Native_SetDisableHostMigration) == "function" then SC2Native_SetDisableHostMigration(false) end end)
    pcall(function() if type(SC2Native_SetPreventHostAutoLeave) == "function" then SC2Native_SetPreventHostAutoLeave(false) end end)

    if AdminMode and AdminMode.DisableForOutdated then
        pcall(AdminMode.DisableForOutdated)
    end
    LogAlways("MOD LOCKED: Outdated version v%s detected (latest=%s). Update at https://github.com/Slibul/SC2-c-mod/releases", MOD_VERSION, RT.LatestVersionTag)
    NotifyOutdatedMod(true)
end

local function PollLatestVersionOnce()
    if RT.ModOutdated or RT.VerCheckSettled then return end
    if type(SC2Native_GetLatestVersion) ~= "function" then return end
    local ok, st, tag = pcall(SC2Native_GetLatestVersion)
    if not ok then return end
    st = tonumber(st) or 0
    if st == 0 and type(SC2Native_CheckLatestVersion) == "function" then
        pcall(SC2Native_CheckLatestVersion)
        return
    end
    if st == 2 and type(tag) == "string" and tag ~= "" then
        local cmp = CompareSemVer(tag, MOD_VERSION)
        if cmp == 1 then
            ActivateOutdatedLockout(tag)
        else
            RT.VerCheckSettled = true
            RT.LatestVersionTag = tag
            LogAlways("Version check OK: local=v%s, latest=%s", MOD_VERSION, tag)
        end
    elseif st == -1 then
        RT.VerCheckSettled = true
        Log("Version check unavailable (offline or network timeout)")
    end
end

local function TriggerVersionCheckRetry()
    if RT.ModOutdated or (RT.VerCheckSettled and RT.LatestVersionTag ~= "") then return end
    if RT.VerCheckRetryTriggered then return end
    RT.VerCheckRetryTriggered = true
    RT.VerCheckSettled = false
    if type(SC2Native_CheckLatestVersion) == "function" then
        pcall(SC2Native_CheckLatestVersion)
    end
end

-- Check immediately in case SC2_LobbyNative finished before Lua loaded
PollLatestVersionOnce()

MultiExpand.Init({
    Config = Config,
    SaveConfig = SaveConfig,
    P = P,
    Log = Log,
    LogAlways = LogAlways,
    IsVerboseLog = function() return VerboseLogEnabled end,
    Notify = Notify,
    T = T,
    GetLang = I18n.GetLang,
    GetTranslateTargetLang = I18n.GetApiTargetLang,
    SafeIsValid = SafeIsValid,
    GetGameInstance = GetGameInstance,
    GetGameState = GetGameState,
    IsMultiplayer = IsMultiplayer,
    IsRoomHost = IsRoomHost,
    StageName = StageName,
    ReadMapGenerateData = ReadMapGenerateData,
    WriteMapGenerateData = WriteMapGenerateData,
    RegisterHookOnce = RegisterHookOnce,
    IsModOutdated = IsModOutdated,
    NotifyOutdatedMod = NotifyOutdatedMod,
    TriggerVersionCheckRetry = TriggerVersionCheckRetry,
    LEVEL_BASE1 = LEVEL_BASE1,
    LEVEL_BASE2 = LEVEL_BASE2,
    LEVEL_TITLE = LEVEL_TITLE,
    GAMEMODE_CUSTOM = GAMEMODE_CUSTOM,
    SyncStageGimmicksToGuest = function(pc, gs, gi, isRefresh)
        return StageGimmickMod.SyncActiveGimmicksToLateJoiner(pc, gs, gi, isRefresh)
    end,
    IsKaguraChaosEnabled = function()
        return KaguraChaos and KaguraChaos.IsEnabled and KaguraChaos.IsEnabled() or false
    end,
})

StageGimmickMod.Init({
    Config = Config,
    SaveConfig = SaveConfig,
    Log = Log,
    LogAlways = LogAlways,
    Notify = Notify,
    T = T,
    SafeIsValid = SafeIsValid,
    GetGameInstance = GetGameInstance,
    GetGameState = GetGameState,
    IsMultiplayer = IsMultiplayer,
    IsRoomHost = IsRoomHost,
    StageName = StageName,
    RegisterHookOnce = RegisterHookOnce,
    IsModOutdated = IsModOutdated,
    GAMEMODE_MAIN = GAMEMODE_MAIN,
    GAMEMODE_CUSTOM = GAMEMODE_CUSTOM,
    GAMEMODE_MARASON = GAMEMODE_MARASON,
    IsGuestReadyForStageRpcs = MultiExpand.IsGuestReadyForStageRpcs,
})

AdminMode.Init({
    Config = Config,
    SaveConfig = SaveConfig,
    Log = Log,
    LogAlways = LogAlways,
    IsVerboseLog = function() return VerboseLogEnabled end,
    Notify = Notify,
    T = T,
    GetLang = I18n.GetLang,
    GetLanguageLabel = I18n.GetLanguageLabel,
    OnModLanguageChanged = OnModLanguageChanged,
    P = P,
    SafeIsValid = SafeIsValid,
    GetGameInstance = GetGameInstance,
    GetGameState = GetGameState,
    IsMultiplayer = IsMultiplayer,
    IsRoomHost = IsRoomHost,
    StageName = StageName,
    RegisterHookOnce = RegisterHookOnce,
    IsModOutdated = IsModOutdated,
    NotifyOutdatedMod = NotifyOutdatedMod,
    SyncGameStateSeedForCustomLoad = SyncGameStateSeedForCustomLoad,
    EnsureMultiPresetForAdminCustom = EnsureMultiPresetForAdminCustom,
    MultiExpand = MultiExpand,
    StageGimmick = StageGimmickMod,
    SecurityShield = SecurityShield,
    KaguraChaos = KaguraChaos,
    LEVEL_BASE1 = LEVEL_BASE1,
    LEVEL_BASE2 = LEVEL_BASE2,
    LEVEL_TITLE = LEVEL_TITLE,
    GAMEMODE_MAIN = GAMEMODE_MAIN,
    GAMEMODE_MAGATAMA = GAMEMODE_MAGATAMA,
    GAMEMODE_CUSTOM = GAMEMODE_CUSTOM,
    GAMEMODE_MARASON = GAMEMODE_MARASON,
    GAMEMODE_CHARANGE = GAMEMODE_CHARANGE,
})

KaguraChaos.Init({
    Log = Log,
    Notify = Notify,
    T = T,
    SafeIsValid = SafeIsValid,
    GetGameInstance = GetGameInstance,
    GetGameState = GetGameState,
    IsMultiplayer = IsMultiplayer,
    IsRoomHost = IsRoomHost,
    RegisterHookOnce = RegisterHookOnce,
    IsModOutdated = IsModOutdated,
    NotifyOutdatedMod = NotifyOutdatedMod,
    IsAdminPanelOpen = AdminMode.IsOpen,
    OnKaguraModeChanged = function(isOn)
        if AdminMode and AdminMode.RefreshPanelIfOpen then
            pcall(AdminMode.RefreshPanelIfOpen)
        end
        if RT.ActiveOpt and SafeIsValid(RT.ActiveOpt.opt) then
            pcall(OptSoundUI.RefreshDials, RT.ActiveOpt)
        end
    end,
    LEVEL_TITLE = LEVEL_TITLE,
    GAMEMODE_CHARANGE = GAMEMODE_CHARANGE,
})

-- Poll async GitHub latest-version check cleanly on Game Thread + periodic outdated notice on Title/Base
LoopOnGameThread(750, function()
    if not RT.VerCheckSettled then
        PollLatestVersionOnce()
    elseif RT.ModOutdated then
        local gi = GetGameInstance()
        local curLvl = SafeIsValid(gi) and (tonumber(gi.CurrentLevel) or 0) or 0
        if curLvl == LEVEL_TITLE or curLvl == LEVEL_BASE1 or curLvl == LEVEL_BASE2 then
            NotifyOutdatedMod(false)
        end
    elseif RT.LatestVersionTag == "" and (not RT.VerCheckRetryTriggered) then
        local gi = GetGameInstance()
        if SafeIsValid(gi) and IsMultiplayer(gi) then
            TriggerVersionCheckRetry()
        end
    end
end)

-- Immediate scan for UE4SS Ctrl+R hot-reload support
ExecuteInGameThread(function()
    TryRegisterAllHooks()
    local existingWls = FindFirstOf("Widget_LevelSelect_C")
    if SafeIsValid(existingWls) and existingWls:IsInViewport() then
        UnlockMultiplayerLevelSelect(existingWls)
    end
    local existingWcg = FindFirstOf("Widget_CustomGame_C")
    if SafeIsValid(existingWcg) and existingWcg:IsInViewport() then
        SetupMarathonTabWidgets(existingWcg)
    end
    local existingOpt = FindFirstOf("Widget_OptionMenu_C")
    if SafeIsValid(existingOpt) and existingOpt:IsInViewport() then
        OptSoundUI.Setup(existingOpt)
    end
end)

local _nVer = (MultiExpand and MultiExpand.GetNativeVersion) and MultiExpand.GetNativeVersion() or 0
local _cgOk, _cgSites = false, 0
if MultiExpand and MultiExpand.GetCustomExportFixState then
    _cgOk, _cgSites = MultiExpand.GetCustomExportFixState()
end
LogAlways("v%s Ready (verboseLog=%d, native=v%d, customExportFix=%d/2)", MOD_VERSION, Config.verboseLog, _nVer, _cgSites)
