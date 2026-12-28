-- =============================================================================
-- SC2_CustomMarathonMod - Multi-Language Localization (i18n)
-- Supported languages:
--   0 = Auto (tracks UE5 UKismetInternationalizationLibrary current culture)
--   1 = ko    (한국어)
--   2 = en    (English)
--   3 = ja    (日本語)
--   4 = zh-CN (简体中文)
--   5 = zh-TW (繁體中文)
-- =============================================================================

local M = {}

local ConfigRef = nil
local CachedIntlLib = nil
local CachedAutoLang = "ko"
local LastCultureCheckAt = -100.0

local MODE_TO_LANG = {
    [1] = "ko",
    [2] = "en",
    [3] = "ja",
    [4] = "zh-CN",
    [5] = "zh-TW",
}

local LANG_TO_IDX = {
    en = 1,
    ja = 2,
    ["zh-CN"] = 3,
    ["zh-TW"] = 4,
}

local function SafeIsValid(obj)
    if obj == nil then return false end
    local ok, res = pcall(function()
        return type(obj.IsValid) == "function" and obj:IsValid() == true
    end)
    return ok and res
end

local function ToLuaStr(v)
    if v == nil then return "" end
    if type(v) == "string" then return v end
    local ok, s = pcall(function()
        if type(v.ToString) == "function" then return v:ToString() end
        return tostring(v)
    end)
    return (ok and type(s) == "string") and s or ""
end

local function MapCultureToLang(culture)
    local c = ToLuaStr(culture):lower():gsub("_", "-")
    if c == "" then return nil end
    if c:sub(1, 2) == "ko" then return "ko" end
    if c:sub(1, 2) == "ja" or c:sub(1, 2) == "jp" then return "ja" end
    if c:sub(1, 2) == "zh" then
        if c:find("hant", 1, true) or c:find("-tw", 1, true) or c:find("-hk", 1, true) or c:find("-mo", 1, true) then
            return "zh-TW"
        end
        return "zh-CN"
    end
    return "en"
end

function M.RefreshGameCulture(force)
    local now = os.clock()
    if (not force) and (now - LastCultureCheckAt) < 1.5 then
        return CachedAutoLang
    end
    LastCultureCheckAt = now
    local detected = nil
    pcall(function()
        if not SafeIsValid(CachedIntlLib) then
            CachedIntlLib = StaticFindObject("/Script/Engine.Default__KismetInternationalizationLibrary")
        end
        if SafeIsValid(CachedIntlLib) then
            local c = ToLuaStr(CachedIntlLib:GetCurrentCulture())
            detected = MapCultureToLang(c)
            if not detected then
                local l = ToLuaStr(CachedIntlLib:GetCurrentLanguage())
                detected = MapCultureToLang(l)
            end
        end
    end)
    if detected then
        CachedAutoLang = detected
    end
    return CachedAutoLang
end

function M.Init(cfg)
    ConfigRef = cfg
    M.RefreshGameCulture(true)
end

function M.SetConfig(cfg)
    ConfigRef = cfg
end

function M.GetMode()
    local m = ConfigRef and math.floor((tonumber(ConfigRef.modLanguage) or 0) + 0.5) or 0
    if m < 0 or m > 5 then m = 0 end
    return m
end

function M.GetLang()
    local m = M.GetMode()
    if m == 0 then
        return M.RefreshGameCulture(false)
    end
    return MODE_TO_LANG[m] or "ko"
end

function M.GetApiTargetLang()
    return M.GetLang()
end

-- Dictionary: ENTRIES[koreanKey] = { en, ja, zh-CN, zh-TW }
local ENTRIES = {
    -- === Language Selector ===
    ["모드 언어"] = { "Mod Language", "MOD言語", "模组语言", "模組語言" },
    ["자동 (게임 언어)"] = { "Auto (Game Language)", "自動 (ゲーム言語)", "自动 (跟随游戏)", "自動 (跟隨遊戲)" },
    ["자동 (%s)"] = { "Auto (%s)", "自動 (%s)", "自动 (%s)", "自動 (%s)" },
    ["모드 언어: %s"] = { "Mod Language: %s", "MOD言語: %s", "模组语言: %s", "模組語言: %s" },
    ["[언어] 모드 언어: %s"] = { "[Lang] Mod Language: %s", "[言語] MOD言語: %s", "[语言] 模组语言: %s", "[語言] 模組語言: %s" },

    -- === Room Title Translation & Chat Translation ===
    ["방제 자동번역"] = { "Room Title Auto-Translate", "部屋名自動翻訳", "房名自动翻译", "房名自動翻譯" },
    ["OFF (방제 원문 유지)"] = { "OFF (Keep Original)", "OFF (原文のまま)", "OFF (保留原房名)", "OFF (保留原房名)" },
    ["ON (내방 EN/JA + 목록 번역)"] = { "ON (My Room EN/JA + Room List)", "ON (自部屋EN/JA + 一覧翻訳)", "ON (自房EN/JA + 列表翻译)", "ON (自房EN/JA + 列表翻譯)" },
    ["[방제] 자동번역 (내방 EN/JA + 목록): %s"] = { "[Title] Auto-Translate (EN/JA + List): %s", "[部屋名] 自動翻訳 (自部屋EN/JA + 一覧): %s", "[房名] 自动翻译 (自房EN/JA + 列表): %s", "[房名] 自動翻譯 (自房EN/JA + 列表): %s" },
    ["방제 자동번역: %s"] = { "Room Title Auto-Translate: %s", "部屋名自動翻訳: %s", "房名自动翻译: %s", "房名自動翻譯: %s" },
    ["채팅 자동번역"] = { "Chat Auto-Translate", "チャット自動翻訳", "聊天自动翻译", "聊天自動翻譯" },
    ["ON (외국어 채팅 자동번역)"] = { "ON (Auto-translate foreign chat)", "ON (外国語チャットを自動翻訳)", "ON (自动翻译外语聊天)", "ON (自動翻譯外語聊天)" },
    ["[채팅] 외국어 자동번역: %s"] = { "[Chat] Foreign Auto-Translate: %s", "[チャット] 外国語自動翻訳: %s", "[聊天] 外语自动翻译: %s", "[聊天] 外語自動翻譯: %s" },
    ["외국어 채팅 자동번역: %s"] = { "Foreign Chat Auto-Translate: %s", "外国語チャット自動翻訳: %s", "外语聊天自动翻译: %s", "外語聊天自動翻譯: %s" },
    ["채팅 자동번역: %s  |  방제 자동번역: %s  |  번역엔진: %s"] = {
        "Chat Auto-TR: %s  |  Room Title TR: %s  |  Engine: %s",
        "チャット翻訳: %s  |  部屋名翻訳: %s  |  エンジン: %s",
        "聊天翻译: %s  |  房名翻译: %s  |  翻译引擎: %s",
        "聊天翻譯: %s  |  房名翻譯: %s  |  翻譯引擎: %s",
    },
    ["준비됨 (Native v110+)"] = { "Ready (Native v110+)", "準備完了 (Native v110+)", "就绪 (Native v110+)", "就緒 (Native v110+)" },
    ["준비됨 (Native v106+)"] = { "Ready (Native v106+)", "準備完了 (Native v106+)", "就绪 (Native v106+)", "就緒 (Native v106+)" },
    ["게임 재시작 필요 (DLL 갱신)"] = { "Restart Required (DLL Update)", "ゲーム再起動が必要 (DLL更新)", "需重启游戏 (更新DLL)", "需重啟遊戲 (更新DLL)" },
    ["[번역]"] = { "[TR]", "[翻訳]", "[翻译]", "[翻譯]" },
    ["[번역] %s: %s (%s)"] = { "[TR] %s: %s (%s)", "[翻訳] %s: %s (%s)", "[翻译] %s: %s (%s)", "[翻譯] %s: %s (%s)" },

    -- === Stage Names & Difficulties ===
    ["타이틀"] = { "Title", "タイトル", "标题界面", "標題畫面" },
    ["프롤로그"] = { "Prologue", "プロローグ", "序章", "序章" },
    ["거점 1"] = { "Base 1", "拠点 1", "据点 1", "據點 1" },
    ["거점 2"] = { "Base 2", "拠点 2", "据点 2", "據點 2" },
    ["이계의 학사"] = { "Otherworldly Academy", "異界の学舎", "异界学舍", "異界學舍" },
    ["장마의 복도"] = { "Corridor of Rain", "梅雨の回廊", "梅雨回廊", "梅雨迴廊" },
    ["수국의 골목"] = { "Hydrangea Alley", "紫陽花の路地", "绣球花小巷", "繡球花小巷" },
    ["영혼이 머무는 곳"] = { "Resting Place of Souls", "霊魂の溜まり場", "灵魂聚集之地", "靈魂聚集之地" },
    ["제사장"] = { "Ritual Hall", "祭殿", "祭殿", "祭殿" },
    ["나락 (보스전)"] = { "Abyss (Boss)", "奈落 (ボス戦)", "奈落 (Boss战)", "奈落 (Boss戰)" },
    ["유리의 누각"] = { "Glass Pavilion", "硝子の楼閣", "玻璃楼阁", "玻璃樓閣" },
    ["숲의 마을"] = { "Forest Village", "樹海の集落", "树海村落", "樹海村落" },
    ["추억의 물밑"] = { "Beneath Memories", "追憶の水底", "追忆水底", "追憶水底" },
    ["신주 (최종보스)"] = { "Final Boss", "最終ボス", "最终Boss", "最終Boss" },
    ["몽현 (비밀의 방)"] = { "Dream & Reality", "夢現 (秘密の部屋)", "梦现 (秘密房间)", "夢現 (秘密房間)" },
    ["매미의 복도 -영원-"] = { "Cicada Corridor -Eternity-", "蜩の回廊 -永遠-", "蝉鸣回廊 -永远-", "蟬鳴迴廊 -永遠-" },
    ["초급"] = { "Novice", "初級", "初级", "初級" },
    ["중급"] = { "Intermediate", "中級", "中级", "中級" },
    ["상급"] = { "Advanced", "上級", "上级", "上級" },
    ["시련"] = { "Ordeal", "試練", "试炼", "試煉" },

    -- === Main.lua Tab 7 Marathon & Mod Settings ===
    ["마라톤"] = { "Marathon", "マラソン", "马拉松", "馬拉松" },
    ["스테이지 기믹"] = { "Stage Gimmick", "ステージギミック", "关卡机制", "關卡機制" },
    ["OFF (단판)"] = { "OFF (Single Stage)", "OFF (単発)", "OFF (单局)", "OFF (單局)" },
    ["지정 코스"] = { "Custom Course", "指定コース", "指定路线", "指定路線" },
    ["랜덤 코스"] = { "Random Course", "ランダムコース", "随机路线", "隨機路線" },
    ["무한 엔드리스"] = { "Endless Mode", "エンドレス", "无尽模式", "無盡模式" },
    ["현재 커스텀 고정"] = { "Fixed Custom Rules", "現在のカスタム固定", "固定当前自定义", "固定目前自訂" },
    ["층별 스테이지 프리셋"] = { "Per-Stage Vanilla Preset", "階層別ステージプリセット", "按关卡预设", "按關卡預設" },
    ["커스텀 슬롯 순환 (1-3)"] = { "Cycle Custom Slots (1-3)", "カスタムスロット循環 (1-3)", "循环自定义槽位 (1-3)", "循環自訂欄位 (1-3)" },
    ["점진 강화 스케일링"] = { "Escalating Difficulty", "段階強化スケーリング", "渐进强化难度", "漸進強化難度" },
    ["매 층 랜덤"] = { "Random Every Floor", "毎階層ランダム", "每层随机", "每層隨機" },
    ["시드 파생 (Seed-N)"] = { "Derived Seed (Seed-N)", "派生シード (Seed-N)", "派生种子 (Seed-N)", "派生種子 (Seed-N)" },
    ["동일 시드 고정"] = { "Fixed Same Seed", "同一シード固定", "固定同一种子", "固定同一種子" },
    ["마라톤 정석 (즉시 종료)"] = { "Permadeath (Classic)", "マラソン標準 (即終了)", "标准马拉松 (死亡结束)", "標準馬拉松 (死亡結束)" },
    ["스테이지 재도전 허용"] = { "Allow Floor Retry", "ステージ再挑戦許可", "允许重玩当前层", "允許重玩目前層" },
    ["OFF (커스텀 설정 유지)"] = { "OFF (Keep Custom)", "OFF (カスタム維持)", "OFF (保持自定义)", "OFF (保持自訂)" },
    ["협동 기믹 랜덤 혼합"] = { "Random Co-op Mix", "協力ギミックランダム混合", "随机混合协作机制", "隨機混合協作機制" },
    ["협동 기믹 최대 (최대 5개)"] = { "Max Co-op (Up to 5)", "協力ギミック最大 (最大5個)", "最大协作机制 (最多5个)", "最大協作機制 (最多5個)" },
    ["OFF (바닐라 게스트 호환)"] = { "OFF (Vanilla Guest Safe)", "OFF (バニラゲスト互換)", "OFF (兼容原版访客)", "OFF (相容原版訪客)" },
    ["ON (전원 모드 설치 시)"] = { "ON (All Modded Only)", "ON (全員MOD導入時)", "ON (需全员安装模组)", "ON (需全員安裝模組)" },
    ["OFF (바닐라 스폰)"] = { "OFF (Vanilla Spawn)", "OFF (バニラ出現)", "OFF (原版出生)", "OFF (原版出生)" },
    ["ON (5인+끼임방지/난입동기화)"] = { "ON (5P+ Unstuck / Late-Join Sync)", "ON (5人+挟まり防止/途中参加同期)", "ON (5人+防卡墙/中途加入同步)", "ON (5人+防卡牆/中途加入同步)" },
    ["시작 방 안전 배치"] = { "Safe Start Room", "開始部屋へ安全配置", "安全置于初始房间", "安全置於初始房間" },
    ["호스트 위치로 합류 워프"] = { "Warp to Host", "ホスト位置へ合流ワープ", "传送至房主位置", "傳送至房主位置" },
    ["수동 (F3으로 방 다시 열기)"] = { "Manual (Reopen with F3)", "手動 (F3で部屋再開放)", "手动 (按F3重开房间)", "手動 (按F3重開房間)" },
    ["자동 유지 (계속 방 목록 노출)"] = { "Auto Keep Open in Room List", "自動維持 (部屋一覧に継続表示)", "自动保持开放 (持续显示)", "自動保持開放 (持續顯示)" },
    ["4인 (바닐라)"] = { "4 Players (Vanilla)", "4人 (バニラ)", "4人 (原版)", "4人 (原版)" },
    ["%d인"] = { "%d Players", "%d人", "%d人", "%d人" },
    ["OFF (원본 방제 유지)"] = { "OFF (Keep Original Title)", "OFF (元の部屋名を維持)", "OFF (保留原房名)", "OFF (保留原房名)" },
    ["ON (방제에 실시간 인원수 표시)"] = { "ON (Show Live Player Count)", "ON (部屋名に人数を表示)", "ON (房名显示实时人数)", "ON (房名顯示即時人數)" },
    ["OFF (원문 그대로)"] = { "OFF (Original Only)", "OFF (原文のまま)", "OFF (保持原文)", "OFF (保持原文)" },
    ["자동 (멀티=멀티표 / 싱글=솔로표)"] = { "Auto (Multi=Multi / Solo=Solo)", "自動 (マルチ=マルチ表 / ソロ=ソロ表)", "自动 (多人=多人表 / 单人=单人表)", "自動 (多人=多人表 / 單人=單人表)" },
    ["항상 멀티 기준 (MapGenerate_Multi)"] = { "Always Multi (MapGenerate_Multi)", "常にマルチ基準 (MapGenerate_Multi)", "始终多人标准 (MapGenerate_Multi)", "始終多人標準 (MapGenerate_Multi)" },
    ["항상 솔로 기준 (바닐라)"] = { "Always Solo (Vanilla)", "常にソロ基準 (バニラ)", "始终单人标准 (原版)", "始終單人標準 (原版)" },
    ["OFF (바닐라 100Hz)"] = { "OFF (Vanilla 100Hz)", "OFF (バニラ 100Hz)", "OFF (原版 100Hz)", "OFF (原版 100Hz)" },
    ["균형 최적화 (30Hz·75m·100KB/s)"] = { "Balanced (30Hz / 75m / 100KB/s)", "バランス最適化 (30Hz・75m・100KB/s)", "均衡优化 (30Hz·75m·100KB/s)", "均衡優化 (30Hz·75m·100KB/s)" },
    ["저사양 게스트 최대 절약 (25Hz·55m)"] = { "Max Guest Savings (25Hz / 55m)", "低スペック向け最大節約 (25Hz・55m)", "低配访客最大省流 (25Hz·55m)", "低配訪客最大省流 (25Hz·55m)" },
    ["OFF (원본 화질)"] = { "OFF (Original Quality)", "OFF (元の画質)", "OFF (原画质)", "OFF (原畫質)" },
    ["중간 절약 (타인 광원그림자/GI 끔)"] = { "Medium (No Remote Shadows / GI)", "中節約 (他人の影/GIオフ)", "中等省配 (关闭他人阴影/GI)", "中等省配 (關閉他人陰影/GI)" },
    ["최대 절약 (초저사양·75% 스케일)"] = { "Ultra (Low Spec / 75% Scale)", "最大節約 (超低スペック・75%解像度)", "极限省配 (超低配·75%分辨率)", "極限省配 (超低配·75%解析度)" },
    ["OFF (F6 수동)"] = { "OFF (Manual F6)", "OFF (F6手動)", "OFF (F6手动)", "OFF (F6手動)" },
    ["15초 후 자동 넘기기"] = { "Auto-Skip after 15s", "15秒後に自動スキップ", "15秒后自动跳过", "15秒後自動跳過" },
    ["30초 후 자동 넘기기"] = { "Auto-Skip after 30s", "30秒後に自動スキップ", "30秒后自动跳过", "30秒後自動跳過" },
    ["60초 후 자동 넘기기"] = { "Auto-Skip after 60s", "60秒後に自動スキップ", "60秒后自动跳过", "60秒後自動跳過" },
    ["[멀티] 문양 맞추기"] = { "[Multi] Symbol Match", "[マルチ] 紋様合わせ", "[多人] 纹样配对", "[多人] 紋樣配對" },
    ["[멀티] 동시 레버"] = { "[Multi] Sync Levers", "[マルチ] 同時レバー", "[多人] 同步拉杆", "[多人] 同步拉桿" },
    ["[멀티] 협동 발판"] = { "[Multi] Co-op Pressure Plates", "[マルチ] 協力踏板", "[多人] 协作踏板", "[多人] 協作踏板" },
    ["[멀티] 촛불 순서"] = { "[Multi] Candle Order", "[マルチ] 蝋燭の順番", "[多人] 蜡烛顺序", "[多人] 蠟燭順序" },
    ["[멀티] 눈가리개 가면"] = { "[Multi] Blindfold Mask", "[マルチ] 目隠し仮面", "[多人] 蒙眼面具", "[多人] 蒙眼面具" },
    ["멀티 협동 기믹 (Multi_Simbol): 방 안의 문양을 동료와 함께 맞추는 협동 곡옥 방입니다."] = {
        "Co-op Gimmick (Multi_Simbol): Match symbols in the room together with teammates.",
        "協力ギミック (Multi_Simbol): 仲間と一緒に部屋の紋様を合わせる勾玉部屋です。",
        "多人协作机制 (Multi_Simbol): 与队友一起匹配房间纹样的勾玉房。",
        "多人協作機制 (Multi_Simbol): 與隊友一起配對房間紋樣的勾玉房。",
    },
    ["멀티 협동 기믹 (Multi_DobbleRever): 동료와 동시에 레버를 당겨 여는 협동 곡옥 방입니다."] = {
        "Co-op Gimmick (Multi_DobbleRever): Pull levers simultaneously with a teammate.",
        "協力ギミック (Multi_DobbleRever): 仲間と同時にレバーを引いて開ける勾玉部屋です。",
        "多人协作机制 (Multi_DobbleRever): 与队友同时拉下拉杆开启的勾玉房。",
        "多人協作機制 (Multi_DobbleRever): 與隊友同時拉下拉桿開啟的勾玉房。",
    },
    ["멀티 협동 기믹 (Multi_PlasuerPlate): 동료와 발판을 밟아 작동시키는 협동 곡옥 방입니다."] = {
        "Co-op Gimmick (Multi_PlasuerPlate): Step on pressure plates together with teammates.",
        "協力ギミック (Multi_PlasuerPlate): 仲間と踏板を踏んで作動させる勾玉部屋です。",
        "多人协作机制 (Multi_PlasuerPlate): 与队友一起踩下踏板激活的勾玉房。",
        "多人協作機制 (Multi_PlasuerPlate): 與隊友一起踩下踏板啟動的勾玉房。",
    },
    ["멀티 협동 기믹 (Multi_CandleOrder): 순서대로 촛불을 켜야 하는 협동 곡옥 방입니다."] = {
        "Co-op Gimmick (Multi_CandleOrder): Light candles in the correct order together.",
        "協力ギミック (Multi_CandleOrder): 順番通りに蝋燭を灯す協力勾玉部屋です。",
        "多人协作机制 (Multi_CandleOrder): 按正确顺序点亮蜡烛的协作勾玉房。",
        "多人協作機制 (Multi_CandleOrder): 按正確順序點亮蠟燭的協作勾玉房。",
    },
    ["멀티 협동 기믹 (Multi_BlindMask): 눈가리개 가면 기믹이 배치되는 협동 곡옥 방입니다."] = {
        "Co-op Gimmick (Multi_BlindMask): Features the Blindfold Mask co-op gimmick.",
        "協力ギミック (Multi_BlindMask): 目隠し仮面ギミックが配置される勾玉部屋です。",
        "多人协作机制 (Multi_BlindMask): 配置蒙眼面具机制的协作勾玉房。",
        "多人協作機制 (Multi_BlindMask): 配置蒙眼面具機制的協作勾玉房。",
    },
    ["멀티 기준 (MapGenerate_Multi)"] = { "Multi Preset (MapGenerate_Multi)", "マルチ基準 (MapGenerate_Multi)", "多人标准 (MapGenerate_Multi)", "多人標準 (MapGenerate_Multi)" },
    ["바닐라 솔로 (폴백)"] = { "Vanilla Solo (Fallback)", "バニラソロ (代替)", "原版单人 (备用)", "原版單人 (備用)" },
    ["저장된 멀티 프리셋"] = { "Saved Multi Preset", "保存済みマルチプリセット", "已保存多人预设", "已儲存多人預設" },
    ["저장된 솔로 프리셋"] = { "Saved Solo Preset", "保存済みソロプリセット", "已保存单人预设", "已儲存單人預設" },
    ["바닐라 솔로"] = { "Vanilla Solo", "バニラソロ", "原版单人", "原版單人" },
    ["%s [%s] %s 불러옴 (곡옥 %d / 협동 %d)"] = {
        "Loaded %s [%s] %s (Magatama %d / Co-op %d)",
        "%s [%s] %s を読込 (勾玉 %d / 協力 %d)",
        "已加载 %s [%s] %s (勾玉 %d / 协作 %d)",
        "已載入 %s [%s] %s (勾玉 %d / 協作 %d)",
    },
    ["프리셋 불러오기 실패: "] = { "Failed to load preset: ", "プリセット読込失敗: ", "加载预设失败: ", "載入預設失敗: " },
    ["일반 스테이지 테스트 시작 (싱글 MainGame): "] = { "Starting Normal Stage test (Solo): ", "通常ステージテスト開始 (ソロ): ", "开始普通关卡测试 (单人): ", "開始普通關卡測試 (單人): " },
    ["현재 탭0~6 설정으로 미리 테스트 시작: "] = { "Starting preview test with current Tab 0-6 settings: ", "現在のタブ0~6設定でテスト開始: ", "使用当前标签0-6设置开始预览测试: ", "使用目前分頁0-6設定開始預覽測試: " },
    ["마라톤 모드"] = { "Marathon Mode", "マラソンモード", "马拉松模式", "馬拉松模式" },
    ["목표 회랑 수"] = { "Target Floors", "目標回廊数", "目标回廊数", "目標迴廊數" },
    ["규칙 적용 방식"] = { "Rule Mode", "ルール適用方式", "规则应用方式", "規則套用方式" },
    ["시드 규칙"] = { "Seed Rule", "シード規則", "种子规则", "種子規則" },
    ["사망 규칙"] = { "Death Rule", "死亡規則", "死亡规则", "死亡規則" },
    ["멀티 협동 기믹"] = { "Multi Co-op Gimmick", "マルチ協力ギミック", "多人协作机制", "多人協作機制" },
    ["멀티 마라톤 인계"] = { "Multi Marathon Carryover", "マルチマラソン引継ぎ", "多人马拉松继承", "多人馬拉松繼承" },
    ["5인+ / 난입 지원"] = { "5P+ / Late-Join Support", "5人+ / 途中参加対応", "5人+ / 中途加入支持", "5人+ / 中途加入支援" },
    ["난입 로비 재개방"] = { "Late-Join Lobby Reopen", "途中参加ロビー再開放", "中途加入房间重开", "中途加入房間重開" },
    ["방 최대 인원"] = { "Max Room Players", "部屋最大人数", "房间最大人数", "房間最大人數" },
    ["방제 인원수 표시"] = { "Room Title Player Count", "部屋名に人数表示", "房名显示人数", "房名顯示人數" },
    ["프리셋 불러오기 기준"] = { "Preset Load Source", "プリセット読込基準", "预设加载基准", "預設載入基準" },
    ["게스트 렉/통신 최적화"] = { "Guest Lag / Net Optimization", "ゲスト負荷・通信最適化", "访客卡顿/网络优化", "訪客卡頓/網路優化" },
    ["로컬 저사양 경량 모드"] = { "Local Low-Spec Light Mode", "ローカル低スペック軽量モード", "本地低配轻量模式", "本地低配輕量模式" },
    ["결과창 잠수 자동 스킵"] = { "Result Screen AFK Auto-Skip", "リザルト放置自動スキップ", "结算界面挂机自动跳过", "結算畫面掛機自動跳過" },
    ["난입 합류 위치"] = { "Late-Join Spawn Position", "途中参加の合流位置", "中途加入合流位置", "中途加入合流位置" },
    ["중도 난입 모드"] = { "Mid-Game Late-Join Mode", "途中参加モード", "中途加入模式", "中途加入模式" },
    ["주기적 툴팁 알림"] = { "Periodic Tip Notifications", "定期ツールチップ通知", "定期提示通知", "定期提示通知" },
    ["현재 스테이지 멀티 기준 프리셋 불러오기"] = {
        "Load Current Stage Multi Preset",
        "現在ステージのマルチ基準プリセットを読込",
        "加载当前关卡的多人标准预设",
        "載入目前關卡的多人標準預設",
    },
    ["추가할 회랑"] = { "Floor to Add", "追加する回廊", "要添加的回廊", "要新增的迴廊" },
    ["선택한 회랑을 코스에 추가"] = { "Add Selected Floor to Course", "選択した回廊をコースに追加", "将所选回廊添加到路线", "將所選迴廊新增至路線" },
    ["코스 마지막 회랑 제거"] = { "Remove Last Floor from Course", "コース最後の回廊を削除", "移除路线最后一个回廊", "移除路線最後一個迴廊" },
    ["코스 프리셋 순환 (기본 8종 / DLC 포함 / 비우기)"] = {
        "Cycle Course Presets (8 Stages / +DLC / Clear)",
        "コースプリセット切替 (基本8種 / DLC含む / クリア)",
        "切换路线预设 (基础8关 / 含DLC / 清空)",
        "切換路線預設 (基礎8關 / 含DLC / 清空)",
    },
    ["커스텀 마라톤 시작"] = { "Start Custom Marathon", "カスタムマラソン開始", "开始自定义马拉松", "開始自訂馬拉松" },
    ["중단 데이터 이어서 시작하기"] = { "Resume Suspended Run", "中断データから再開", "继续上次中断的进度", "繼續上次中斷的進度" },
    ["커스텀 마라톤 설정 및 코스"] = { "Custom Marathon Settings & Course", "カスタムマラソン設定とコース", "自定义马拉松设置与路线", "自訂馬拉松設定與路線" },
    ["∞ (무한)"] = { "∞ (Endless)", "∞ (無限)", "∞ (无尽)", "∞ (無盡)" },
    ["기본 (8개)"] = { "Default (8)", "基本 (8個)", "默认 (8个)", "預設 (8個)" },
    ["코스 길이 (%d개)"] = { "Course Length (%d)", "コース長 (%d個)", "路线长度 (%d个)", "路線長度 (%d個)" },
    ["%d 회랑"] = { "%d Floors", "%d 回廊", "%d 个回廊", "%d 個迴廊" },
    ["OFF (툴팁 끄기)"] = { "OFF (Tips Disabled)", "OFF (ツールチップ無効)", "OFF (关闭提示)", "OFF (關閉提示)" },
    ["ON (가끔씩 팁 표시)"] = { "ON (Show Tips Occasionally)", "ON (時々ヒント表示)", "ON (偶尔显示提示)", "ON (偶爾顯示提示)" },
    ["없음"] = { "None", "なし", "无", "無" },
    ["게임 시작"] = { "Start Game", "ゲーム開始", "开始游戏", "開始遊戲" },
    ["중단 데이터: 없음"] = { "Suspend Save: None", "中断データ: なし", "中断存档: 无", "中斷存檔: 無" },
    ["중단 데이터: 제%d/%s회랑 (%s) | 누적 %s"] = {
        "Suspend Save: Floor %d/%s (%s) | Total %s",
        "中断データ: 第%d/%s回廊 (%s) | 累計 %s",
        "中断存档: 第%d/%s层 (%s) | 累计 %s",
        "中斷存檔: 第%d/%s層 (%s) | 累計 %s",
    },
    ["기록: 코스 완주 %d회 (최고 %s) | 무한 최고 %d회랑"] = {
        "Records: Course Clears %d (Best %s) | Endless Best %dF",
        "記録: コース踏破 %d回 (最速 %s) | 無限最高 %d回廊",
        "记录: 通关 %d次 (最快 %s) | 无尽最高 %d层",
        "記錄: 通關 %d次 (最快 %s) | 無盡最高 %d層",
    },
    ["네이티브 EOS 연동 OK (%d인)"] = { "Native EOS Bridge OK (%dP)", "ネイティブEOS連携OK (%d人)", "原生EOS桥接正常 (%d人)", "原生EOS橋接正常 (%d人)" },
    ["순수 Lua 모드"] = { "Pure Lua Mode", "純Luaモード", "纯Lua模式", "純Lua模式" },
    ["멀티(호스트전용): "] = { "Multi (Host Only): ", "マルチ(ホスト専用): ", "多人(仅房主): ", "多人(僅房主): " },
    [" | F1:관리자 F2:HUD F3:방열기 F4:재동기 F5:소집 F6:결과넘기기"] = {
        " | F1:Admin F2:HUD F3:Lobby F4:Resync F5:Gather F6:SkipResult",
        " | F1:管理 F2:HUD F3:部屋開放 F4:再同期 F5:集合 F6:結果スキップ",
        " | F1:管理 F2:HUD F3:重开房 F4:重同步 F5:集合 F6:跳过结算",
        " | F1:管理 F2:HUD F3:重開房 F4:重同步 F5:集合 F6:跳過結算",
    },
    ["멀티 확장: "] = { "Multi Expand: ", "マルチ拡張: ", "多人扩展: ", "多人擴充: " },
    ["모드: "] = { "Mode: ", "モード: ", "模式: ", "模式: " },
    ["  |  규칙: "] = { "  |  Rule: ", "  |  ルール: ", "  |  规则: ", "  |  規則: " },
    ["시드: "] = { "Seed: ", "シード: ", "种子: ", "種子: " },
    ["  |  사망: "] = { "  |  Death: ", "  |  死亡: ", "  |  死亡: ", "  |  死亡: " },
    ["중단 데이터 이어서 시작 (제%d회랑 - %s)"] = {
        "Resume Run (Floor %d - %s)",
        "中断から再開 (第%d回廊 - %s)",
        "继续中断进度 (第%d层 - %s)",
        "繼續中斷進度 (第%d層 - %s)",
    },
    ["중단 데이터 없음 (이어하기 비활성)"] = {
        "No Suspend Save (Resume Disabled)",
        "中断データなし (再開無効)",
        "无中断存档 (继续不可用)",
        "無中斷存檔 (繼續不可用)",
    },
    ["[랜덤 코스 모드]"] = { "[Random Course Mode]", "[ランダムコースモード]", "[随机路线模式]", "[隨機路線模式]" },
    ["모든 개방 회랑에서 중복 없이 %d개 스테이지를 랜덤 배치합니다."] = {
        "Randomly picks %d stages from unlocked corridors without repeats.",
        "解放済みの回廊から重複なしで%dステージをランダム配置します。",
        "从已解锁回廊中不重复随机排列 %d 个关卡。",
        "從已解鎖迴廊中不重複隨機排列 %d 個關卡。",
    },
    ["(아래 지정 코스는 '지정 코스' 또는 '무한 엔드리스' 루프에 사용됩니다)"] = {
        "(The list below is used for 'Custom Course' or 'Endless' loops)",
        "(下の指定コースは「指定コース」または「エンドレス」循環に使用)",
        "(下方路线用于「指定路线」或「无尽模式」循环)",
        "(下方路線用於「指定路線」或「無盡模式」循環)",
    },
    ["[무한 엔드리스 모드]"] = { "[Endless Mode]", "[エンドレスモード]", "[无尽模式]", "[無盡模式]" },
    ["지정 코스를 끝없이 순환합니다. (플레이 중 F8: 정산 종료)"] = {
        "Loops your course endlessly. (Press F8 in-game to finish & tally)",
        "指定コースを無限に循環します。(プレイ中 F8: 精算終了)",
        "无限循环指定路线。(游玩中按 F8 结算结束)",
        "無限循環指定路線。(遊玩中按 F8 結算結束)",
    },
    ["코스가 비어 있어 매 층 랜덤 회랑이 무한 출현합니다. (F8: 정산 종료)"] = {
        "Course is empty: infinite random stages will appear. (F8: Finish)",
        "コースが空のため毎階層ランダム回廊が出現します。(F8: 精算終了)",
        "路线为空，每层将无限随机出现回廊。(F8: 结算结束)",
        "路線為空，每層將無限隨機出現迴廊。(F8: 結算結束)",
    },
    ["[지정 코스 목록 (%d개)]"] = { "[Custom Course List (%d)]", "[指定コース一覧 (%d個)]", "[指定路线列表 (%d个)]", "[指定路線列表 (%d個)]" },
    ["(코스 비어 있음 — 시작 시 기본 8스테이지 또는 랜덤 사용)"] = {
        "(Course empty — uses default 8 stages or random on start)",
        "(コース空 — 開始時は基本8ステージまたはランダムを使用)",
        "(路线为空 — 开始时将使用默认8关或随机)",
        "(路線為空 — 開始時將使用預設8關或隨機)",
    },
    ["저장된 커스텀 마라톤 중단 데이터가 없습니다."] = {
        "No suspended Custom Marathon save found.",
        "保存されたカスタムマラソン中断データがありません。",
        "未找到已保存的自定义马拉松中断数据。",
        "未找到已儲存的自訂馬拉松中斷資料。",
    },
    ["커스텀 무한 마라톤 정산 (%d회랑 돌파!)"] = {
        "Custom Endless Marathon Cleared (%d Floors!)",
        "カスタム無限マラソン精算 (%d回廊突破!)",
        "自定义无尽马拉松结算 (突破 %d 层!)",
        "自訂無盡馬拉松結算 (突破 %d 層!)",
    },
    ["커스텀 마라톤 완주! (%d회랑 클리어)"] = {
        "Custom Marathon Complete! (%d Floors Cleared)",
        "カスタムマラソン完走! (%d回廊クリア)",
        "自定义马拉松通关! (完成 %d 层)",
        "自訂馬拉松通關! (完成 %d 層)",
    },
    ["제%d/%s회랑 클리어! 다음: %s"] = {
        "Floor %d/%s Cleared! Next: %s",
        "第%d/%s回廊クリア! 次: %s",
        "第%d/%s层通关! 下一关: %s",
        "第%d/%s層通關! 下一關: %s",
    },
    ["%s  [무한 %dF]"] = { "%s  [Endless %dF]", "%s  [無限 %dF]", "%s  [无尽 %dF]", "%s  [無盡 %dF]" },
    ["%s  [마라톤 %d/%d]"] = { "%s  [Marathon %d/%d]", "%s  [マラソン %d/%d]", "%s  [马拉松 %d/%d]", "%s  [馬拉松 %d/%d]" },
    [" (강화 +%d)"] = { " (Tier +%d)", " (強化 +%d)", " (强化 +%d)", " (強化 +%d)" },
    ["코스는 최대 30개 회랑까지 추가할 수 있습니다."] = {
        "Course supports up to 30 floors max.",
        "コースは最大30回廊まで追加できます。",
        "路线最多可添加 30 个回廊。",
        "路線最多可新增 30 個迴廊。",
    },
    ["코스 추가: %d. %s"] = { "Added to Course: %d. %s", "コース追加: %d. %s", "已添加路线: %d. %s", "已新增路線: %d. %s" },
    ["코스 제거: "] = { "Removed from Course: ", "コース削除: ", "已移除路线: ", "已移除路線: " },
    ["프리셋 적용: 기본 8스테이지 코스"] = { "Applied Preset: Default 8-Stage Course", "プリセット適用: 基本8ステージコース", "已应用预设: 默认8关路线", "已套用預設: 預設8關路線" },
    ["프리셋 적용: 전체 9스테이지 (DLC 포함)"] = { "Applied Preset: All 9 Stages (+DLC)", "プリセット適用: 全9ステージ (DLC含む)", "已应用预设: 全9关 (含DLC)", "已套用預設: 全9關 (含DLC)" },
    ["프리셋 적용: 기본 8스테이지 (DLC 미보유)"] = { "Applied Preset: Default 8 Stages (No DLC)", "プリセット適用: 基本8ステージ (DLC未所持)", "已应用预设: 默认8关 (未拥有DLC)", "已套用預設: 預設8關 (未擁有DLC)" },
    ["프리셋 적용: 단축 4스테이지 코스"] = { "Applied Preset: Short 4-Stage Course", "プリセット適用: 短縮4ステージコース", "已应用预设: 精简4关路线", "已套用預設: 精簡4關路線" },
    ["코스를 비웠습니다."] = { "Course cleared.", "コースを空にしました。", "已清空路线。", "已清空路線。" },
    ["방 최대 인원 설정: %d인 (현재 %d명 접속 중 -> 인원 감소/다음 방에 완전 반영)"] = {
        "Max Players set: %d (currently %d joined — applies on leave/next room)",
        "最大人数設定: %d人 (現在%d人参加中 — 退室/次回部屋で完全反映)",
        "房间最大人数设为: %d人 (当前%d人在线 — 离队/下局生效)",
        "房間最大人數設為: %d人 (目前%d人線上 — 離隊/下局生效)",
    },
    ["방 최대 인원 즉시 반영: %d인 (열린 EOS 방·방제 동시 갱신)"] = {
        "Max Players updated live: %d (EOS lobby & title synced)",
        "最大人数を即時反映: %d人 (EOS部屋・部屋名を同時更新)",
        "房间最大人数已即时更新: %d人 (同步更新EOS房间与房名)",
        "房間最大人數已即時更新: %d人 (同步更新EOS房間與房名)",
    },
    ["방 최대 인원 설정: %d인 (다음 방 생성 시 적용)"] = {
        "Max Players saved: %d (applies on next room create)",
        "最大人数設定: %d人 (次回の部屋作成時に適用)",
        "房间最大人数已保存: %d人 (下次建房生效)",
        "房間最大人數已儲存: %d人 (下次建房生效)",
    },
    ["게스트 렉/통신 최적화: "] = { "Guest Lag/Net Optimization: ", "ゲスト負荷・通信最適化: ", "访客卡顿/网络优化: ", "訪客卡頓/網路優化: " },
    ["로컬 저사양 경량 모드: "] = { "Local Low-Spec Light Mode: ", "ローカル低スペック軽量モード: ", "本地低配轻量模式: ", "本地低配輕量模式: " },
    ["결과창 잠수 자동 스킵: "] = { "Result AFK Auto-Skip: ", "リザルト放置自動スキップ: ", "结算挂机自动跳过: ", "結算掛機自動跳過: " },
    ["중도 난입 모드: "] = { "Mid-Game Late-Join Mode: ", "途中参加モード: ", "中途加入模式: ", "中途加入模式: " },
    ["주기적 툴팁 알림: "] = { "Periodic Tip Notifications: ", "定期ツールチップ通知: ", "定期提示通知: ", "定期提示通知: " },
    ["커스텀 마라톤 종료 (도달: 제%d/%s회랑)"] = {
        "Custom Marathon Ended (Reached Floor %d/%s)",
        "カスタムマラソン終了 (到達: 第%d/%s回廊)",
        "自定义马拉松结束 (到达第 %d/%s 层)",
        "自訂馬拉松結束 (到達第 %d/%s 層)",
    },

    -- === Admin Mode (admin_mode.lua) ===
    ["거점 1 (Base1)"] = { "Base 1 (Base1)", "拠点 1 (Base1)", "据点 1 (Base1)", "據點 1 (Base1)" },
    ["거점 2 (Base2)"] = { "Base 2 (Base2)", "拠点 2 (Base2)", "据点 2 (Base2)", "據點 2 (Base2)" },
    ["프롤로그 (Prologue_Apart)"] = { "Prologue (Prologue_Apart)", "プロローグ (Prologue_Apart)", "序章 (Prologue_Apart)", "序章 (Prologue_Apart)" },
    ["1장: 이계의 학사 (Level1)"] = { "Ch.1: Otherworldly Academy (Level1)", "1章: 異界の学舎 (Level1)", "第1章: 异界学舍 (Level1)", "第1章: 異界學舍 (Level1)" },
    ["2장: 장마의 복도 (Level2)"] = { "Ch.2: Corridor of Rain (Level2)", "2章: 梅雨の回廊 (Level2)", "第2章: 梅雨回廊 (Level2)", "第2章: 梅雨迴廊 (Level2)" },
    ["3장: 수국의 골목 (Level3)"] = { "Ch.3: Hydrangea Alley (Level3)", "3章: 紫陽花の路地 (Level3)", "第3章: 绣球花小巷 (Level3)", "第3章: 繡球花小巷 (Level3)" },
    ["4장: 영혼이 머무는 곳 (Level4)"] = { "Ch.4: Resting Place of Souls (Level4)", "4章: 霊魂の溜まり場 (Level4)", "第4章: 灵魂聚集之地 (Level4)", "第4章: 靈魂聚集之地 (Level4)" },
    ["5장: 제사장 (Level5)"] = { "Ch.5: Ritual Hall (Level5)", "5章: 祭殿 (Level5)", "第5章: 祭殿 (Level5)", "第5章: 祭殿 (Level5)" },
    ["6장: 나락 보스전 (Level6)"] = { "Ch.6: Abyss Boss (Level6)", "6章: 奈落ボス戦 (Level6)", "第6章: 奈落Boss战 (Level6)", "第6章: 奈落Boss戰 (Level6)" },
    ["7장: 유리의 누각 (Level7)"] = { "Ch.7: Glass Pavilion (Level7)", "7章: 硝子の楼閣 (Level7)", "第7章: 玻璃楼阁 (Level7)", "第7章: 玻璃樓閣 (Level7)" },
    ["8장: 숲의 마을 (Level8)"] = { "Ch.8: Forest Village (Level8)", "8章: 樹海の集落 (Level8)", "第8章: 树海村落 (Level8)", "第8章: 樹海村落 (Level8)" },
    ["9장: 추억의 물밑 (Level9)"] = { "Ch.9: Beneath Memories (Level9)", "9章: 追憶の水底 (Level9)", "第9章: 追忆水底 (Level9)", "第9章: 追憶水底 (Level9)" },
    ["10장: 신주 최종보스 (Level10)"] = { "Ch.10: Final Boss (Level10)", "10章: 最終ボス (Level10)", "第10章: 最终Boss (Level10)", "第10章: 最終Boss (Level10)" },
    ["비밀의 방: 몽현 (YumeUtutu)"] = { "Secret Room: Dream & Reality (YumeUtutu)", "秘密の部屋: 夢現 (YumeUtutu)", "秘密房间: 梦现 (YumeUtutu)", "秘密房間: 夢現 (YumeUtutu)" },
    ["콜라보: 엘샤다이 (ElShaddai)"] = { "Collab: El Shaddai (ElShaddai)", "コラボ: エルシャダイ (ElShaddai)", "联动: 幻境神界 (ElShaddai)", "聯動: 幻境神界 (ElShaddai)" },
    ["DLC 1-1: 매미의 복도 -영원-"] = { "DLC 1-1: Cicada Corridor -Eternity-", "DLC 1-1: 蜩の回廊 -永遠-", "DLC 1-1: 蝉鸣回廊 -永远-", "DLC 1-1: 蟬鳴迴廊 -永遠-" },
    ["DLC 1-2: 외전 2 (DLC1-2)"] = { "DLC 1-2: Side Story 2 (DLC1-2)", "DLC 1-2: 外伝 2 (DLC1-2)", "DLC 1-2: 外传 2 (DLC1-2)", "DLC 1-2: 外傳 2 (DLC1-2)" },
    ["일반 (MainGame)"] = { "Normal (MainGame)", "通常 (MainGame)", "普通 (MainGame)", "普通 (MainGame)" },
    ["커스텀 (CustomGame)"] = { "Custom (CustomGame)", "カスタム (CustomGame)", "自定义 (CustomGame)", "自訂 (CustomGame)" },
    ["[팁] F1 관리자 모드에서 방 최대 인원(2~64인), 중도 난입 모드, 커스텀 스테이지 기믹, 최적화를 조절할 수 있습니다."] = {
        "[Tip] Press F1 for Admin Mode: set max players (2-64), late-join mode, stage gimmicks, language, and optimization.",
        "[ヒント] F1管理モードで最大人数(2〜64人)、途中参加モード、ステージギミック、言語、最適化を調整できます。",
        "[提示] 按 F1 打开管理模式，可调整房间人数(2-64)、中途加入、关卡机制、语言与性能优化。",
        "[提示] 按 F1 開啟管理模式，可調整房間人數(2-64)、中途加入、關卡機制、語言與效能優化。",
    },
    ["[팁] F2 키로 실시간 대기실 인원·생존 현황·장착 카루타 HUD를 켜고 끌 수 있습니다."] = {
        "[Tip] Press F2 to toggle the live Waiting Room, Survival Status & Equipped Caltas HUD.",
        "[ヒント] F2キーでリアルタイム待機室人数・生存状況・装備カルタHUDを切替できます。",
        "[提示] 按 F2 可开关实时等待室人数、生存状态与装备歌牌 HUD。",
        "[提示] 按 F2 可開關即時等待室人數、生存狀態與裝備歌牌 HUD。",
    },
    ["[팁] F1 [중도 난입 모드]에서 중도 합류 유저를 생존 스폰 / 달팽이·보스전 관전 상태로 전환할 수 있습니다."] = {
        "[Tip] In F1 [Late-Join Mode], set mid-game joiners to Alive Spawn or Snail / Boss Spectator.",
        "[ヒント] F1 [途中参加モード] で途中参加者を生存スポーン / カタツムリ・ボス観戦に切替できます。",
        "[提示] 可在 F1 [中途加入模式] 中将中途加入者设为存活出生或蜗牛/Boss观战。",
        "[提示] 可在 F1 [中途加入模式] 中將中途加入者設為存活出生或蝸牛/Boss觀戰。",
    },
    ["[팁] 멀티에서 게스트가 공허에 빠지거나 맵이 어긋나면 F4(재동기화) 또는 F5(전원 안전 소집)을 사용하세요."] = {
        "[Tip] If guests fall into the void or desync in Multi, press F4 (Resync) or F5 (Safe Gather).",
        "[ヒント] マルチでゲストが奈落落下やマップズレした時は F4(再同期) または F5(全員集合) を使用してください。",
        "[提示] 多人模式下访客掉入虚空或地图错位时，请按 F4(重同步) 或 F5(全员安全集合)。",
        "[提示] 多人模式下訪客掉入虛空或地圖錯位時，請按 F4(重同步) 或 F5(全員安全集合)。",
    },
    ["[팁] 결과창에서 잠수 유저로 화면이 멈추면 F6으로 즉시 넘길 수 있습니다. (F1에서 자동 스킵 시간 변경 가능)"] = {
        "[Tip] If an AFK player stalls the Result screen, press F6 to skip immediately (auto-skip configurable in F1).",
        "[ヒント] リザルト画面が放置プレイヤーで止まったら F6 で即スキップできます。(F1で自動時間変更可)",
        "[提示] 若结算界面因挂机玩家卡住，按 F6 可立即跳过 (可在 F1 修改自动跳过时间)。",
        "[提示] 若結算畫面因掛機玩家卡住，按 F6 可立即跳過 (可在 F1 修改自動跳過時間)。",
    },
    ["[팁] 커스텀 게임 [스테이지 기믹] 탭에서 기계인형 출현 수와 유리·버섯·유령·종소리·비 범위를 자유롭게 수정할 수 있습니다."] = {
        "[Tip] In Custom Game [Stage Gimmick] tab, customize Mechanical Guardians and Glass/Mushroom/Ghost/Bell/Rain ranges.",
        "[ヒント] カスタムゲーム [ステージギミック] タブで機械人形数や硝子・胞子・幽霊・鐘・雨の範囲を自由に調整できます。",
        "[提示] 在自定义游戏 [关卡机制] 标签中可自由调整机械人偶数量及玻璃/蘑菇/幽灵/钟声/雨区范围。",
        "[提示] 在自訂遊戲 [關卡機制] 分頁中可自由調整機械人偶數量及玻璃/蘑菇/幽靈/鐘聲/雨區範圍。",
    },
    ["[팁] 이 툴팁 알림은 F1 관리자 모드 또는 커스텀 [마라톤] 탭에서 언제든 끌 수 있습니다."] = {
        "[Tip] You can disable these periodic tips anytime in F1 Admin Mode or Custom [Marathon] tab.",
        "[ヒント] このツールチップ通知は F1管理モード または カスタム [マラソン] タブでいつでもオフにできます。",
        "[提示] 随时可在 F1 管理模式或自定义 [马拉松] 标签中关闭此提示通知。",
        "[提示] 隨時可在 F1 管理模式或自訂 [馬拉松] 分頁中關閉此提示通知。",
    },
    ["전체 ON"] = { "All ON", "全てON", "全部开启", "全部開啟" },
    ["GameInstance를 찾을 수 없습니다."] = { "GameInstance not found.", "GameInstanceが見つかりません。", "未找到 GameInstance。", "未找到 GameInstance。" },
    ["타이틀 화면에서는 관리자 모드를 사용할 수 없습니다."] = {
        "Admin Mode cannot be used on the Title Screen.",
        "タイトル画面では管理モードを使用できません。",
        "标题界面无法使用管理模式。",
        "標題畫面無法使用管理模式。",
    },
    ["리더보드(스코어 어택)에서는 관리자 모드를 사용할 수 없습니다."] = {
        "Admin Mode is blocked in Leaderboard / Score Attack.",
        "リーダーボード(スコアアタック)では管理モードを使用できません。",
        "排行榜 (分数挑战) 中禁用管理模式。",
        "排行榜 (分數挑戰) 中禁用管理模式。",
    },
    ["멀티플레이 관리자 모드는 호스트만 사용할 수 있습니다."] = {
        "Multiplayer Admin Mode is Host-only.",
        "マルチプレイ管理モードはホストのみ使用できます。",
        "多人模式管理面板仅限房主使用。",
        "多人模式管理面板僅限房主使用。",
    },
    ["멀티 호스트 관리자 허용"] = { "Multi Host Admin Allowed", "マルチホスト管理許可", "允许房主管理", "允許房主管理" },
    ["싱글 거점 관리자 허용"] = { "Solo Base Admin Allowed", "ソロ拠点管理許可", "允许单人据点管理", "允許單人據點管理" },
    ["곡옥 챌린지·바닐라 마라톤·챌린지(기록 경쟁 모드)에서는 관리자 모드를 사용할 수 없습니다."] = {
        "Admin Mode is blocked in Magatama Challenge, Vanilla Marathon, and Challenge modes.",
        "勾玉チャレンジ・通常マラソン・チャレンジ(記録競争モード)では管理モードを使用できません。",
        "勾玉挑战、原版马拉松与挑战模式中禁用管理模式。",
        "勾玉挑戰、原版馬拉松與挑戰模式中禁用管理模式。",
    },
    ["싱글 비리더보드 관리자 허용"] = { "Solo Non-Leaderboard Admin Allowed", "ソロ非ランキング管理許可", "允许单人非排行管理", "允許單人非排行管理" },
    ["커스텀"] = { "Custom", "カスタム", "自定义", "自訂" },
    ["일반"] = { "Normal", "通常", "普通", "普通" },
    ["맵 로딩 시작: %s [%s / %s]"] = { "Loading Map: %s [%s / %s]", "マップ読込開始: %s [%s / %s]", "开始加载地图: %s [%s / %s]", "開始載入地圖: %s [%s / %s]" },
    ["맵 로딩 실패 (UE4SS.log 확인)"] = { "Map load failed (check UE4SS.log)", "マップ読込失敗 (UE4SS.log確認)", "地图加载失败 (请查看 UE4SS.log)", "地圖載入失敗 (請查看 UE4SS.log)" },
    ["[호스트]"] = { "[Host]", "[ホスト]", "[房主]", "[房主]" },
    ["[나]"] = { "[Me]", "[自分]", "[我]", "[我]" },
    ["[게스트]"] = { "[Guest]", "[ゲスト]", "[访客]", "[訪客]" },
    ["GameInstance 없음"] = { "No GameInstance", "GameInstanceなし", "无 GameInstance", "無 GameInstance" },
    ["곡옥챌린지"] = { "Magatama Challenge", "勾玉チャレンジ", "勾玉挑战", "勾玉挑戰" },
    ["챌린지"] = { "Challenge", "チャレンジ", "挑战", "挑戰" },
    ["[환경] %s  |  리더보드 보호: 안전(비리더보드)"] = {
        "[Env] %s  |  Leaderboard Guard: Safe (Non-Ranked)",
        "[環境] %s  |  リーダーボード保護: 安全(非ランキング)",
        "[环境] %s  |  排行榜保护: 安全(非排行)",
        "[環境] %s  |  排行榜保護: 安全(非排行)",
    },
    ["멀티플레이 (호스트)"] = { "Multiplayer (Host)", "マルチプレイ (ホスト)", "多人模式 (房主)", "多人模式 (房主)" },
    ["싱글플레이"] = { "Singleplayer", "シングルプレイ", "单人模式", "單人模式" },
    ["레벨: %s (ID=%d)  |  모드: %s (%d)"] = {
        "Level: %s (ID=%d)  |  Mode: %s (%d)",
        "レベル: %s (ID=%d)  |  モード: %s (%d)",
        "关卡: %s (ID=%d)  |  模式: %s (%d)",
        "關卡: %s (ID=%d)  |  模式: %s (%d)",
    },
    ["[맵 동기화] 시드=%s | 맵 해시=%d | 커스텀 고유기믹=%s | 툴팁=%s"] = {
        "[Map Sync] Seed=%s | Hash=%d | Custom Gimmick=%s | Tips=%s",
        "[マップ同期] シード=%s | ハッシュ=%d | カスタムギミック=%s | ツールチップ=%s",
        "[地图同步] 种子=%s | 哈希=%d | 自定义机制=%s | 提示=%s",
        "[地圖同步] 種子=%s | 雜湊=%d | 自訂機制=%s | 提示=%s",
    },
    ["잠금됨(난입차단)"] = { "Locked (Late-Join Blocked)", "ロック中(途中参加不可)", "已锁定(禁止加入)", "已鎖定(禁止加入)" },
    ["개방 중"] = { "Open", "開放中", "开放中", "開放中" },
    ["진행중(비공개)"] = { "In-Game (Private)", "進行中(非公開)", "进行中(私密)", "進行中(私密)" },
    ["미생성"] = { "Not Created", "未作成", "未创建", "未建立" },
    ["네이티브(2/2)"] = { "Native(2/2)", "ネイティブ(2/2)", "原生(2/2)", "原生(2/2)" },
    ["Lua폴백(%d/2)"] = { "Lua Fallback(%d/2)", "Lua代替(%d/2)", "Lua回退(%d/2)", "Lua回退(%d/2)" },
    ["[멀티/대기실] Native=v%d | 커스텀동기화=%s | 로비=%s (%s)"] = {
        "[Multi/Lobby] Native=v%d | CustomSync=%s | Lobby=%s (%s)",
        "[マルチ/待機室] Native=v%d | カスタム同期=%s | ロビー=%s (%s)",
        "[多人/等待室] Native=v%d | 自定义同步=%s | 房间=%s (%s)",
        "[多人/等待室] Native=v%d | 自訂同步=%s | 房間=%s (%s)",
    },
    ["대기실 대기자: %d명  |  인게임 접속: %d명  |  EOS 로비: %d/%d명"] = {
        "Waiting: %d  |  In-Game: %d  |  EOS Lobby: %d/%d",
        "待機中: %d人  |  ゲーム内: %d人  |  EOSロビー: %d/%d人",
        "等待中: %d人  |  游戏中: %d人  |  EOS大厅: %d/%d人",
        "等待中: %d人  |  遊戲中: %d人  |  EOS大廳: %d/%d人",
    },
    ["난입 잠금: %s  |  중도 난입: %s  |  재입장 차단: %d명 (%s)"] = {
        "Join Lock: %s  |  Late-Join: %s  |  Banned: %d (%s)",
        "参加ロック: %s  |  途中参加: %s  |  再参加禁止: %d人 (%s)",
        "加入锁定: %s  |  中途加入: %s  |  封禁名单: %d人 (%s)",
        "加入鎖定: %s  |  中途加入: %s  |  封禁名單: %d人 (%s)",
    },
    ["ON (잠금)"] = { "ON (Locked)", "ON (ロック)", "ON (锁定)", "ON (鎖定)" },
    ["OFF (개방)"] = { "OFF (Open)", "OFF (開放)", "OFF (开放)", "OFF (開放)" },
    ["생존 스폰 (기본)"] = { "Alive Spawn (Default)", "生存スポーン (基本)", "存活出生 (默认)", "存活出生 (預設)" },
    ["%d초"] = { "%ds", "%d秒", "%d秒", "%d秒" },
    ["★ 결과창 대기 중 (%.0f초 / 자동:%s) — 미확인: %s [F6 강제넘기기]"] = {
        "★ Waiting on Result (%.0fs / Auto:%s) — Unready: %s [F6 Force Skip]",
        "★ リザルト待機中 (%.0f秒 / 自動:%s) — 未確認: %s [F6 強制スキップ]",
        "★ 等待结算确认 (%.0f秒 / 自动:%s) — 未确认: %s [F6 强制跳过]",
        "★ 等待結算確認 (%.0f秒 / 自動:%s) — 未確認: %s [F6 強制跳過]",
    },
    ["결과창 표시 중 (%s / 자동스킵:%s — F6 즉시 넘기기)"] = {
        "Result Screen Open (%s / Auto-Skip:%s — F6 Skip Now)",
        "リザルト表示中 (%s / 自動スキップ:%s — F6 即スキップ)",
        "结算界面打开中 (%s / 自动跳过:%s — F6 立即跳过)",
        "結算畫面開啟中 (%s / 自動跳過:%s — F6 立即跳過)",
    },
    ["결과창 잠수 자동 스킵: %s  (F6 즉시 해제)"] = {
        "Result AFK Auto-Skip: %s  (F6 Skip Now)",
        "リザルト放置自動スキップ: %s  (F6 即解除)",
        "结算挂机自动跳过: %s  (F6 立即解除)",
        "結算掛機自動跳過: %s  (F6 立即解除)",
    },
    ["★ 대기실에 %d명 입장 대기 중! (자동 합류 / F3 즉시 합류)"] = {
        "★ %d player(s) waiting in Lobby! (Auto-Join / F3 Pull Now)",
        "★ 待機室に%d人が参加待機中! (自動合流 / F3 即合流)",
        "★ 等待室有 %d 名玩家待命! (自动加入 / F3 立即拉入)",
        "★ 等待室有 %d 名玩家待命! (自動加入 / F3 立即拉入)",
    },
    ["방제: "] = { "Room Title: ", "部屋名: ", "房名: ", "房名: " },
    ["넷시드: Active=%s | Seed=%d | DeadbodyCalta=%s"] = {
        "NetSeed: Active=%s | Seed=%d | DeadbodyCalta=%s",
        "ネットシード: Active=%s | Seed=%d | DeadbodyCalta=%s",
        "网络种子: Active=%s | Seed=%d | DeadbodyCalta=%s",
        "網路種子: Active=%s | Seed=%d | DeadbodyCalta=%s",
    },
    ["동기화: Lvl=%d Diff=%d GM=%d Flg=0x%X Seed=%d CG=%dB (난입추적=%d)"] = {
        "Sync: Lvl=%d Diff=%d GM=%d Flg=0x%X Seed=%d CG=%dB (LateTrack=%d)",
        "同期: Lvl=%d Diff=%d GM=%d Flg=0x%X Seed=%d CG=%dB (途中追跡=%d)",
        "同步: Lvl=%d Diff=%d GM=%d Flg=0x%X Seed=%d CG=%dB (中途追踪=%d)",
        "同步: Lvl=%d Diff=%d GM=%d Flg=0x%X Seed=%d CG=%dB (中途追蹤=%d)",
    },
    ["[플레이어 생존·장착 카루타 (%d명)]"] = {
        "[Players Status & Equipped Caltas (%d)]",
        "[プレイヤー生存・装備カルタ (%d人)]",
        "[玩家状态与装备歌牌 (%d人)]",
        "[玩家狀態與裝備歌牌 (%d人)]",
    },
    ["[호스트] "] = { "[Host] ", "[ホスト] ", "[房主] ", "[房主] " },
    ["[나] "] = { "[Me] ", "[自分] ", "[我] ", "[我] " },
    ["[%s%s] 촛불%d 곡옥%d"] = { "[%s%s] Life %d Mag %d", "[%s%s] 蝋燭%d 勾玉%d", "[%s%s] 蜡烛%d 勾玉%d", "[%s%s] 蠟燭%d 勾玉%d" },
    ["생존"] = { "Alive", "生存", "存活", "存活" },
    ["(%d개)"] = { "(%d)", "(%d個)", "(%d个)", "(%d個)" },
    ["  %d. %s%s %s | 카루타%s: %s"] = {
        "  %d. %s%s %s | Caltas%s: %s",
        "  %d. %s%s %s | カルタ%s: %s",
        "  %d. %s%s %s | 歌牌%s: %s",
        "  %d. %s%s %s | 歌牌%s: %s",
    },
    ["접속 게스트 상태: 없음"] = { "Connected Guests: None", "接続ゲスト状態: なし", "在线访客状态: 无", "線上訪客狀態: 無" },
    ["접속 게스트 상태 (%d명):"] = { "Connected Guests (%d):", "接続ゲスト状態 (%d人):", "在线访客状态 (%d人):", "線上訪客狀態 (%d人):" },
    ["Pawn없음"] = { "NoPawn", "Pawnなし", "无角色", "無角色" },
    ["공허주의!"] = { "VOID!", "奈落注意!", "虚空警告!", "虛空警告!" },
    ["난입동기중"] = { "LateSyncing", "途中同期中", "同步中", "同步中" },
    ["  %d. %s (거리=%.0f, Z=%.0f)%s"] = {
        "  %d. %s (Dist=%.0f, Z=%.0f)%s",
        "  %d. %s (距離=%.0f, Z=%.0f)%s",
        "  %d. %s (距离=%.0f, Z=%.0f)%s",
        "  %d. %s (距離=%.0f, Z=%.0f)%s",
    },
    ["[단축키] F1:관리자  F2:현황HUD  F3:방열기  F4:재동기  F5:소집  F6:결과넘기기  F7:조작복구  F8:무한종료"] = {
        "[Keys] F1:Admin  F2:HUD  F3:Lobby  F4:Resync  F5:Gather  F6:SkipResult  F7:Recover  F8:EndEndless",
        "[キー] F1:管理  F2:HUD  F3:部屋開放  F4:再同期  F5:集合  F6:結果スキップ  F7:操作復旧  F8:無限終了",
        "[快捷键] F1:管理  F2:HUD  F3:开房  F4:重同步  F5:集合  F6:跳过结算  F7:恢复操作  F8:结束无尽",
        "[快捷鍵] F1:管理  F2:HUD  F3:開房  F4:重同步  F5:集合  F6:跳過結算  F7:恢復操作  F8:結束無盡",
    },
    ["[방관리] 중도 난입 모드: "] = { "[Room] Late-Join Mode: ", "[部屋管理] 途中参加モード: ", "[房管] 中途加入模式: ", "[房管] 中途加入模式: " },
    ["[커스텀] 스테이지 고유 기믹: "] = { "[Custom] Stage Gimmicks: ", "[カスタム] ステージ固有ギミック: ", "[自定义] 关卡专属机制: ", "[自訂] 關卡專屬機制: " },
    ["[정보] 주기적 툴팁 알림: "] = { "[Info] Periodic Tips: ", "[情報] 定期ツールチップ通知: ", "[信息] 定期提示通知: ", "[資訊] 定期提示通知: " },
    ["[정보] 실시간 대기실·카루타 HUD (F2): "] = { "[Info] Live Lobby & Calta HUD (F2): ", "[情報] 待機室・カルタHUD (F2): ", "[信息] 实时大厅与歌牌 HUD (F2): ", "[資訊] 即時大廳與歌牌 HUD (F2): " },
    ["[맵 ◀] 이전 맵 (%d/%d): %s"] = { "[Map ◀] Prev Map (%d/%d): %s", "[マップ ◀] 前のマップ (%d/%d): %s", "[地图 ◀] 上一张 (%d/%d): %s", "[地圖 ◀] 上一張 (%d/%d): %s" },
    ["[맵 ▶] 다음 맵 (%d/%d): %s"] = { "[Map ▶] Next Map (%d/%d): %s", "[マップ ▶] 次のマップ (%d/%d): %s", "[地图 ▶] 下一张 (%d/%d): %s", "[地圖 ▶] 下一張 (%d/%d): %s" },
    ["로딩 난이도: "] = { "Load Difficulty: ", "読込難易度: ", "加载难度: ", "載入難度: " },
    [" (클릭 순환)"] = { " (Click to Cycle)", " (クリック切替)", " (点击切换)", " (點擊切換)" },
    ["로딩 모드: "] = { "Load Mode: ", "読込モード: ", "加载模式: ", "載入模式: " },
    ["★ 선택한 맵 즉시 로딩: "] = { "★ Load Selected Map Now: ", "★ 選択マップを即ロード: ", "★ 立即加载所选地图: ", "★ 立即載入所選地圖: " },
    ["진단 로그 덤프 (UE4SS.log 기록)"] = { "Dump Diagnostic Log (UE4SS.log)", "診断ログを出力 (UE4SS.log)", "导出诊断日志 (UE4SS.log)", "匯出診斷日誌 (UE4SS.log)" },
    ["[방관리] 최대 인원 감소 (-1) — 현재: %d인"] = {
        "[Room] Max Players (-1) — Current: %d",
        "[部屋管理] 最大人数減少 (-1) — 現在: %d人",
        "[房管] 最大人数减少 (-1) — 当前: %d人",
        "[房管] 最大人數減少 (-1) — 目前: %d人",
    },
    ["[방관리] 최대 인원 증가 (+1) — 현재: %d인"] = {
        "[Room] Max Players (+1) — Current: %d",
        "[部屋管理] 最大人数増加 (+1) — 現在: %d人",
        "[房管] 最大人数增加 (+1) — 当前: %d人",
        "[房管] 最大人數增加 (+1) — 目前: %d人",
    },
    ["균형 (30Hz·75m)"] = { "Balanced (30Hz/75m)", "バランス (30Hz・75m)", "均衡 (30Hz·75m)", "均衡 (30Hz·75m)" },
    ["최대 절약 (25Hz·55m)"] = { "Max Savings (25Hz/55m)", "最大節約 (25Hz・55m)", "最大省流 (25Hz·55m)", "最大省流 (25Hz·55m)" },
    ["[최적화] 게스트 렉/통신 최적화: "] = { "[Perf] Guest Net Optimization: ", "[最適化] ゲスト通信最適化: ", "[优化] 访客网络优化: ", "[優化] 訪客網路優化: " },
    ["OFF (원본)"] = { "OFF (Original)", "OFF (オリジナル)", "OFF (原画质)", "OFF (原畫質)" },
    ["중간 (광원그림자/GI 끔)"] = { "Medium (No Shadows/GI)", "中 (影/GIオフ)", "中等 (关阴影/GI)", "中等 (關陰影/GI)" },
    ["최대 (초저사양·75%)"] = { "Ultra (Low Spec 75%)", "最大 (超低スペック・75%)", "极限 (超低配·75%)", "極限 (超低配·75%)" },
    ["[최적화] 로컬 저사양 경량 모드: "] = { "[Perf] Local Low-Spec Mode: ", "[最適化] ローカル軽量モード: ", "[优化] 本地低配模式: ", "[優化] 本地低配模式: " },
    ["[방관리] 난입 일시잠금: "] = { "[Room] Late-Join Lock: ", "[部屋管理] 途中参加ロック: ", "[房管] 临时锁定加入: ", "[房管] 臨時鎖定加入: " },
    ["ON (잠금됨)"] = { "ON (Locked)", "ON (ロック中)", "ON (已锁定)", "ON (已鎖定)" },
    ["[방관리] 강퇴 대상 선택: 접속 게스트 없음"] = { "[Room] Kick Target: No Guests", "[部屋管理] キック対象: ゲストなし", "[房管] 踢人目标: 无在线访客", "[房管] 踢人目標: 無線上訪客" },
    ["[방관리] 강퇴 대상 (%d/%d): %s"] = { "[Room] Kick Target (%d/%d): %s", "[部屋管理] キック対象 (%d/%d): %s", "[房管] 踢人目标 (%d/%d): %s", "[房管] 踢人目標 (%d/%d): %s" },
    ["[방관리] 선택 게스트 강퇴 (대상 없음)"] = { "[Room] Kick Selected Guest (None)", "[部屋管理] 選択ゲストをキック (対象なし)", "[房管] 踢出所选访客 (无目标)", "[房管] 踢出所選訪客 (無目標)" },
    ["[방관리] 선택 게스트 강퇴 (Kick): "] = { "[Room] Kick Guest: ", "[部屋管理] ゲストをキック: ", "[房管] 踢出访客 (Kick): ", "[房管] 踢出訪客 (Kick): " },
    ["[방관리] 강퇴 + 재입장 차단 (대상 없음)"] = { "[Room] Kick + Ban (None)", "[部屋管理] キック+再参加禁止 (対象なし)", "[房管] 踢出并封禁 (无目标)", "[房管] 踢出並封禁 (無目標)" },
    ["[방관리] 강퇴 + 재입장 차단 (Ban): "] = { "[Room] Kick + Ban: ", "[部屋管理] キック+再参加禁止: ", "[房管] 踢出并封禁 (Ban): ", "[房管] 踢出並封禁 (Ban): " },
    ["[방관리] 재입장 차단 목록 초기화 (%d명)"] = { "[Room] Clear Ban List (%d)", "[部屋管理] 再参加禁止リスト初期化 (%d人)", "[房管] 清空封禁列表 (%d人)", "[房管] 清空封禁列表 (%d人)" },
    ["[멀티] 난입 로비 재개방 / 대기자 합류 (F3)"] = { "[Multi] Reopen Lobby / Pull Waiting (F3)", "[マルチ] 部屋再開放 / 待機者合流 (F3)", "[多人] 重开房间 / 拉入等待者 (F3)", "[多人] 重開房間 / 拉入等待者 (F3)" },
    ["[멀티] 게스트 맵·시드 재동기화 (F4)"] = { "[Multi] Resync Guest Map & Seed (F4)", "[マルチ] ゲストマップ・シード再同期 (F4)", "[多人] 重同步访客地图与种子 (F4)", "[多人] 重同步訪客地圖與種子 (F4)" },
    ["[멀티] 전원 안전 소집 · 끼임 탈출 (F5)"] = { "[Multi] Safe Gather & Unstuck All (F5)", "[マルチ] 全員安全集合・挟まり脱出 (F5)", "[多人] 全员安全集合 / 脱离卡死 (F5)", "[多人] 全員安全集合 / 脫離卡死 (F5)" },
    ["[멀티] EOS 방제 인원수 즉시 강제 갱신"] = { "[Multi] Force Sync EOS Room Title Now", "[マルチ] EOS部屋名・人数を即時更新", "[多人] 立即刷新EOS房名与人数", "[多人] 立即刷新EOS房名與人數" },
    ["[멀티] 전원 조작·충돌 복구 (호스트+게스트 / F7)"] = { "[Multi] Recover Input & Collision All (F7)", "[マルチ] 全員操作・衝突復旧 (F7)", "[多人] 恢复全员操作与碰撞 (F7)", "[多人] 恢復全員操作與碰撞 (F7)" },
    ["[긴급] 결과창/대기 강제 넘기기 (F6) — 미확인 %d명"] = {
        "[Urgent] Force Skip Result/Wait (F6) — %d Unready",
        "[緊急] リザルト/待機強制スキップ (F6) — 未確認%d人",
        "[紧急] 强制跳过结算/等待 (F6) — 未确认%d人",
        "[緊急] 強制跳過結算/等待 (F6) — 未確認%d人",
    },
    ["[긴급] 결과창/스토리 대기 강제 넘기기 (F6)"] = {
        "[Urgent] Force Skip Result/Story Wait (F6)",
        "[緊急] リザルト/ストーリー待機強制スキップ (F6)",
        "[紧急] 强制跳过结算/剧情等待 (F6)",
        "[緊急] 強制跳過結算/劇情等待 (F6)",
    },
    ["%d초 후 자동 넘기기"] = { "Auto-Skip after %ds", "%d秒後に自動スキップ", "%d秒后自动跳过", "%d秒後自動跳過" },
    ["[방관리] 결과창 잠수 자동 스킵: "] = { "[Room] Result AFK Auto-Skip: ", "[部屋管理] リザルト放置自動スキップ: ", "[房管] 结算挂机自动跳过: ", "[房管] 結算掛機自動跳過: " },
    ["관리자 창 닫기 (F1)"] = { "Close Admin Panel (F1)", "管理パネルを閉じる (F1)", "关闭管理面板 (F1)", "關閉管理面板 (F1)" },
    ["커스텀 스테이지 기믹 — "] = { "Custom Stage Gimmick — ", "カスタムステージギミック — ", "自定义关卡机制 — ", "自訂關卡機制 — " },
    [" (상세: 커스텀 [스테이지 기믹] 탭)"] = { " (Details: Custom [Stage Gimmick] tab)", " (詳細: カスタム [ステージギミック] タブ)", " (详情见自定义 [关卡机制] 标签)", " (詳情見自訂 [關卡機制] 分頁)" },
    ["진단 로그를 UE4SS.log에 기록했습니다."] = { "Diagnostic log written to UE4SS.log.", "診断ログをUE4SS.logに記録しました。", "已将诊断日志写入 UE4SS.log。", "已將診斷日誌寫入 UE4SS.log。" },
    ["방 최대 인원: %d인 (현재 %d명 접속 중 — 인원 감소/다음 방 반영)"] = {
        "Max Players: %d (currently %d online — applies on leave/next room)",
        "最大人数: %d人 (現在%d人参加中 — 退室/次回部屋反映)",
        "房间最大人数: %d人 (当前%d人在线 — 离队/下局生效)",
        "房間最大人數: %d人 (目前%d人線上 — 離隊/下局生效)",
    },
    ["방 최대 인원 즉시 변경: %d인 (EOS 방·방제 즉시 갱신)"] = {
        "Max Players changed live: %d (EOS lobby & title updated)",
        "最大人数を即時変更: %d人 (EOS部屋・部屋名を更新)",
        "房间最大人数已即时修改: %d人 (已更新EOS房间与房名)",
        "房間最大人數已即時修改: %d人 (已更新EOS房間與房名)",
    },
    ["방 최대 인원 설정 저장: %d인 (방 생성/재개방 시 적용)"] = {
        "Max Players saved: %d (applies on room create/reopen)",
        "最大人数設定を保存: %d人 (作成・再開放時に適用)",
        "房间最大人数已保存: %d人 (建房/重开时生效)",
        "房間最大人數已儲存: %d人 (建房/重開時生效)",
    },
    ["OFF (바닐라)"] = { "OFF (Vanilla)", "OFF (バニラ)", "OFF (原版)", "OFF (原版)" },
    ["균형 (30Hz·75m·100KB/s)"] = { "Balanced (30Hz/75m/100KB/s)", "バランス (30Hz・75m・100KB/s)", "均衡 (30Hz·75m·100KB/s)", "均衡 (30Hz·75m·100KB/s)" },
    ["최대 절약 (25Hz·55m·저사양 게스트용)"] = { "Max Savings (25Hz/55m Low-Spec)", "最大節約 (25Hz・55m 低スペック向け)", "最大省流 (25Hz·55m 低配访客)", "最大省流 (25Hz·55m 低配訪客)" },
    ["OFF (원본 화질 복원)"] = { "OFF (Original Quality Restored)", "OFF (元の画質に復元)", "OFF (恢复原画质)", "OFF (恢復原畫質)" },
    ["현재 강퇴할 접속 게스트가 없습니다."] = { "No connected guests to kick.", "キック可能な接続ゲストがいません。", "当前没有可踢出的在线访客。", "目前沒有可踢出的線上訪客。" },
    ["EOS 방제 인원수 즉시 갱신 완료"] = { "EOS room title & count synced.", "EOS部屋名・人数を即時更新しました。", "已立即更新EOS房名与人数。", "已立即更新EOS房名與人數。" },
    ["현재 열린 호스트 EOS 로비가 없습니다."] = { "No open Host EOS lobby active.", "開放中のホストEOSロビーがありません。", "当前没有开放的房主EOS大厅。", "目前沒有開放的房主EOS大廳。" },
    ["호스트 + 게스트(%d명) 조작·충돌 복구 완료"] = {
        "Recovered input & collision for Host + %d guest(s).",
        "ホスト + ゲスト(%d人)の操作・衝突を復旧しました。",
        "已恢复房主 + %d名访客的操作与碰撞。",
        "已恢復房主 + %d名訪客的操作與碰撞。",
    },
    ["SC2 관리자 모드 (F1 닫기) — 싱글 비리더보드 · 멀티 호스트 전용"] = {
        "SC2 Admin Mode (F1 Close) — Solo Non-Ranked & Multi Host Only",
        "SC2 管理モード (F1閉じる) — ソロ非ランキング・マルチホスト専用",
        "SC2 管理模式 (F1关闭) — 单人非排行 / 多人房主专用",
        "SC2 管理模式 (F1關閉) — 單人非排行 / 多人房主專用",
    },
    ["대기 중..."] = { "Waiting...", "待機中...", "等待中...", "等待中..." },
    ["멀티 현황"] = { "Multi Status", "マルチ状況", "多人状态", "多人狀態" },
    ["데이터 없음"] = { "No Data", "データなし", "无数据", "無資料" },
    ["★ 대기실 %d명 대기 중!  (F2 숨김 / F3 합류)"] = {
        "★ %d Waiting in Lobby!  (F2 Hide / F3 Pull)",
        "★ 待機室に%d人待機中!  (F2 非表示 / F3 合流)",
        "★ 等待室 %d 人待命!  (F2 隐藏 / F3 拉入)",
        "★ 等待室 %d 人待命!  (F2 隱藏 / F3 拉入)",
    },
    ["생존·진행·카루타 현황 — %s  (F2 숨김)"] = {
        "Status & Caltas — %s  (F2 Hide)",
        "生存・進行・カルタ状況 — %s  (F2 非表示)",
        "生存·进度·歌牌状态 — %s  (F2 隐藏)",
        "生存·進度·歌牌狀態 — %s  (F2 隱藏)",
    },
    ["스테이지"] = { "Stage", "ステージ", "关卡", "關卡" },
    ["멀티 대기실 · 생존 · 카루타 현황  (F2 숨김)"] = {
        "Lobby · Survival · Caltas HUD  (F2 Hide)",
        "マルチ待機室・生存・カルタ状況  (F2 非表示)",
        "多人等待室 · 生存 · 歌牌状态  (F2 隐藏)",
        "多人等待室 · 生存 · 歌牌狀態  (F2 隱藏)",
    },
    ["%d/%d (남음 %d)"] = { "%d/%d (%d left)", "%d/%d (残り%d)", "%d/%d (剩%d)", "%d/%d (剩%d)" },
    ["%d개"] = { "%d", "%d個", "%d个", "%d個" },
    ["[진행] 곡옥 %s  |  시간 %s  |  생존 %d/%d명"] = {
        "[Progress] Magatama %s  |  Time %s  |  Alive %d/%d",
        "[進行] 勾玉 %s  |  時間 %s  |  生存 %d/%d人",
        "[进度] 勾玉 %s  |  时间 %s  |  存活 %d/%d人",
        "[進度] 勾玉 %s  |  時間 %s  |  存活 %d/%d人",
    },
    ["난입 잠금"] = { "Join Locked", "参加ロック", "禁止加入", "禁止加入" },
    ["목록 개방 중"] = { "Listed & Open", "一覧に公開中", "列表中开放", "列表中開放" },
    ["로비 없음"] = { "No Lobby", "ロビーなし", "无房间", "無房間" },
    ["방제: %s  [%s]"] = { "Room: %s  [%s]", "部屋名: %s  [%s]", "房名: %s  [%s]", "房名: %s  [%s]" },
    ["로비 상태: %s"] = { "Lobby Status: %s", "ロビー状態: %s", "房间状态: %s", "房間狀態: %s" },
    ["잠금"] = { "Locked", "ロック", "锁定", "鎖定" },
    ["개방"] = { "Open", "開放", "开放", "開放" },
    ["  |  중도난입: "] = { "  |  Late-Join: ", "  |  途中参加: ", "  |  中途加入: ", "  |  中途加入: " },
    ["대기실: %d명  |  인게임: %d명  |  EOS: %d/%d명  |  난입: %s%s"] = {
        "Lobby: %d  |  In-Game: %d  |  EOS: %d/%d  |  Join: %s%s",
        "待機室: %d人  |  ゲーム内: %d人  |  EOS: %d/%d人  |  参加: %s%s",
        "等待室: %d人  |  游戏中: %d人  |  EOS: %d/%d人  |  加入: %s%s",
        "等待室: %d人  |  遊戲中: %d人  |  EOS: %d/%d人  |  加入: %s%s",
    },
    [">> 신규 대기자 %d명 합류 대기 중 (F3 즉시 합류)"] = {
        ">> %d new player(s) waiting to join (F3 Pull Now)",
        ">> 新規待機者 %d人が合流待ち (F3 即合流)",
        ">> %d 名新玩家等待加入 (F3 立即拉入)",
        ">> %d 名新玩家等待加入 (F3 立即拉入)",
    },
    [">> 결과창 미확인: %s (F6 강제넘기기)"] = {
        ">> Result Unready: %s (F6 Force Skip)",
        ">> リザルト未確認: %s (F6 強制スキップ)",
        ">> 结算未确认: %s (F6 强制跳过)",
        ">> 結算未確認: %s (F6 強制跳過)",
    },
    ["싱글플레이 (생존 · 장착 카루타)"] = { "Singleplayer (Status & Equipped Caltas)", "シングルプレイ (生存・装備カルタ)", "单人模式 (状态与装备歌牌)", "單人模式 (狀態與裝備歌牌)" },
    ["--- 플레이어 생존 · 카루타 (%d명) ---"] = {
        "--- Players · Status · Caltas (%d) ---",
        "--- プレイヤー生存・カルタ (%d人) ---",
        "--- 玩家状态 · 歌牌 (%d人) ---",
        "--- 玩家狀態 · 歌牌 (%d人) ---",
    },
    ["플레이어 정보 대기 중..."] = { "Waiting for player info...", "プレイヤー情報待機中...", "等待玩家信息...", "等待玩家資訊..." },
    ["%d. %s%s [%s%s] 촛불%d 곡옥%d | %s"] = {
        "%d. %s%s [%s%s] Life %d Mag %d | %s",
        "%d. %s%s [%s%s] 蝋燭%d 勾玉%d | %s",
        "%d. %s%s [%s%s] 蜡烛%d 勾玉%d | %s",
        "%d. %s%s [%s%s] 蠟燭%d 勾玉%d | %s",
    },
    ["--- 최근 채팅 번역 ---"] = { "--- Recent Translated Chat ---", "--- 最近のチャット翻訳 ---", "--- 最近聊天翻译 ---", "--- 最近聊天翻譯 ---" },
    ["멀티 대기실 · 카루타 현황 (F2 숨김)"] = { "Lobby & Calta HUD (F2 Hide)", "マルチ待機室・カルタ状況 (F2 非表示)", "多人大厅与歌牌状态 (F2 隐藏)", "多人大廳與歌牌狀態 (F2 隱藏)" },
    ["거점 또는 스테이지 안에서 대기실·카루타 현황 HUD(F2)를 켤 수 있습니다."] = {
        "Lobby & Calta HUD (F2) can be toggled in Base or Stages.",
        "拠点またはステージ内で待機室・カルタHUD(F2)を切替できます。",
        "可在据点或关卡内开启等待室与歌牌 HUD (F2)。",
        "可在據點或關卡內開啟等待室與歌牌 HUD (F2)。",
    },
    ["실시간 대기실·카루타 현황 HUD 켜짐 (F2로 숨김)"] = {
        "Live Lobby & Calta HUD ON (F2 to hide)",
        "待機室・カルタHUD オン (F2で非表示)",
        "实时等待室与歌牌 HUD 已开启 (按F2隐藏)",
        "即時等待室與歌牌 HUD 已開啟 (按F2隱藏)",
    },
    ["실시간 대기실·카루타 현황 HUD 꺼짐 (F2)"] = {
        "Live Lobby & Calta HUD OFF (F2)",
        "待機室・カルタHUD オフ (F2)",
        "实时等待室与歌牌 HUD 已关闭 (F2)",
        "即時等待室與歌牌 HUD 已關閉 (F2)",
    },
    ["관리자 패널 생성 실패 (UE4SS.log 확인)"] = {
        "Failed to create Admin Panel (check UE4SS.log)",
        "管理パネル生成失敗 (UE4SS.log確認)",
        "创建管理面板失败 (请查看 UE4SS.log)",
        "建立管理面板失敗 (請查看 UE4SS.log)",
    },

    -- === MultiExpand (multi_expand.lua) ===
    ["게스트"] = { "Guest", "ゲスト", "访客", "訪客" },
    ["달팽이/관전 (바람·나무 관전)"] = { "Snail / Spectator (Boss=Spectator)", "カタツムリ/観戦 (ボス観戦)", "蜗牛/观战 (Boss观战)", "蝸牛/觀戰 (Boss觀戰)" },
    ["달팽이 전용 (바람·나무 생존)"] = { "Snail Only (Boss=Alive)", "カタツムリ専用 (ボス生存)", "仅蜗牛 (Boss存活)", "僅蝸牛 (Boss存活)" },
    ["5인+ 스폰 끼임 보정: %d명 시작 방 안전 배치"] = {
        "5P+ Anti-Clip: Placed %d player(s) safely in Start Room",
        "5人+挟まり補正: %d人を開始部屋へ安全配置",
        "5人+防卡墙: 已将 %d 名玩家安全置于初始房间",
        "5人+防卡牆: 已將 %d 名玩家安全置於初始房間",
    },
    ["타이틀 화면에서는 조작 복구(F7)를 실행하지 않습니다."] = {
        "Input Recovery (F7) is disabled on the Title Screen.",
        "タイトル画面では操作復旧(F7)を実行できません。",
        "标题界面不执行操作恢复 (F7)。",
        "標題畫面不執行操作恢復 (F7)。",
    },
    ["숨는 중에는 조작 복구(F7)를 실행하지 않습니다. 먼저 은신처에서 나오세요."] = {
        "Cannot run Input Recovery (F7) while hiding. Exit hiding first.",
        "隠れている間は操作復旧(F7)を実行できません。先に出てください。",
        "躲藏时无法执行操作恢复 (F7)，请先离开躲藏点。",
        "躲藏時無法執行操作恢復 (F7)，請先離開躲藏點。",
    },
    ["로컬 조작·화면·입력 강제 복구 완료 (F7)"] = {
        "Local input, camera & movement recovered (F7).",
        "ローカル操作・画面・入力を強制復旧しました (F7)。",
        "本地操作、画面与输入已强制恢复 (F7)。",
        "本地操作、畫面與輸入已強制恢復 (F7)。",
    },
    ["난입 로비 개방 완료! '%s' (기존 인원 유지, 목록 노출 중)"] = {
        "Late-Join Lobby Opened! '%s' (Players kept, visible in list)",
        "途中参加ロビー開放完了! '%s' (参加中維持・一覧表示中)",
        "中途加入房间已重开! '%s' (保留原队员，列表可见)",
        "中途加入房間已重開! '%s' (保留原隊員，列表可見)",
    },
    ["SC2_LobbyNative 미로드 상태: 게스트(%d명) 접속 중에는 바닐라 퇴장 방지를 위해 재개방을 보류합니다."] = {
        "SC2_LobbyNative not loaded: holding reopen while %d guest(s) connected to avoid kicking them.",
        "SC2_LobbyNative未読込: ゲスト(%d人)の退室防止のため再開放を保留します。",
        "未加载 SC2_LobbyNative: 当前有 %d 名访客在线，为防掉线已暂缓重开。",
        "未載入 SC2_LobbyNative: 目前有 %d 名訪客線上，為防斷線已暫緩重開。",
    },
    ["난입 로비 개방 완료! 방 목록에 노출 중 (%s / F3)"] = {
        "Late-Join Lobby Open! Visible in Room List (%s / F3)",
        "途中参加ロビー開放完了! 部屋一覧に表示中 (%s / F3)",
        "中途加入房间已开放! 正在列表中显示 (%s / F3)",
        "中途加入房間已開放! 正在列表中顯示 (%s / F3)",
    },
    ["방"] = { "Room", "部屋", "房间", "房間" },
    ["난입 로비 개방 지연 (F3으로 재시도 가능)"] = {
        "Late-Join lobby reopen delayed (press F3 to retry).",
        "途中参加ロビー開放遅延 (F3で再試行可能)。",
        "中途加入房间开放延迟 (可按 F3 重试)。",
        "中途加入房間開放延遲 (可按 F3 重試)。",
    },
    ["신규 난입 대기자 %d명 입장! 2.5초 후 자동 합류 (F3: 즉시 합류)"] = {
        "%d new late-joiner(s) waiting! Auto-joining in 2.5s (F3: Now)",
        "新規途中参加者 %d人入室! 2.5秒後に自動合流 (F3: 即合流)",
        "%d 名新中途玩家进入! 2.5秒后自动合流 (F3: 立即合流)",
        "%d 名新中途玩家進入! 2.5秒後自動合流 (F3: 立即合流)",
    },
    ["신규 난입 대기자 %d명 입장! F3을 눌러 서버로 합류시키세요."] = {
        "%d new late-joiner(s) waiting! Press F3 to pull them in.",
        "新規途中参加者 %d人入室! F3を押して合流させてください。",
        "%d 名新中途玩家进入! 请按 F3 拉入游戏。",
        "%d 名新中途玩家進入! 請按 F3 拉入遊戲。",
    },
    ["난입 대기자 %d명 서버 합류 전송! (약 5.5초 후 자동 재개방)"] = {
        "Pulled %d waiting player(s) into match! (Auto-reopening in ~5.5s)",
        "途中参加待機者 %d人を合流送信! (約5.5秒後に自動再開放)",
        "已将 %d 名等待玩家拉入对局! (约5.5秒后自动重开)",
        "已將 %d 名等待玩家拉入對局! (約5.5秒後自動重開)",
    },
    ["혼자서 멀티 시작! '%s' 방이 목록에 개방 유지 중 (난입 자동 합류 / F3)"] = {
        "Started Solo Multi! '%s' stays open in Room List (Auto Late-Join / F3)",
        "ソロマルチ開始! '%s' は一覧に公開継続中 (途中参加自動合流 / F3)",
        "单人开始多人局! '%s' 仍在列表中保持开放 (自动中途合流 / F3)",
        "單人開始多人局! '%s' 仍在列表中保持開放 (自動中途合流 / F3)",
    },
    ["로비 대기 중 호스트(1인)이거나 거점/스테이지 안에서 F3을 사용할 수 있습니다."] = {
        "Use F3 while hosting solo in Lobby, or inside Base/Stages.",
        "ロビー待機ホスト(1人)または拠点/ステージ内でF3を使用できます。",
        "仅限房主在大厅单人等待时或据点/关卡内使用 F3。",
        "僅限房主在大廳單人等待時或據點/關卡內使用 F3。",
    },
    ["멀티플레이 호스트만 난입 로비 제어(F3)를 사용할 수 있습니다."] = {
        "Only Multiplayer Host can control Late-Join Lobby (F3).",
        "マルチホストのみ途中参加ロビー制御(F3)を使用できます。",
        "仅限多人房主控制中途加入房间 (F3)。",
        "僅限多人房主控制中途加入房間 (F3)。",
    },
    ["난입이 일시잠금 상태입니다. F1 관리자 [방관리]에서 잠금을 해제한 뒤 F3을 누르세요."] = {
        "Late-Join is locked. Unlock in F1 Admin [Room] before pressing F3.",
        "途中参加はロック中です。F1管理でロック解除してからF3を押してください。",
        "中途加入已锁定，请先在 F1 管理中解锁后再按 F3。",
        "中途加入已鎖定，請先在 F1 管理中解鎖後再按 F3。",
    },
    ["신규 대기자 %d명 즉시 합류 전송!"] = { "Pulled %d waiting player(s) in now!", "新規待機者 %d人を即時合流送信!", "已立即拉入 %d 名等待玩家!", "已立即拉入 %d 名等待玩家!" },
    ["'%s' 방이 이미 목록에 개방 노출 중 (%d/%d명 — 신규 대기자 대기 중)"] = {
        "'%s' is already open in Room List (%d/%d — waiting for joiners)",
        "'%s' は既に一覧に開放中 (%d/%d人 — 新規待機者待ち)",
        "'%s' 已在列表中开放 (%d/%d人 — 等待新玩家加入)",
        "'%s' 已在列表中開放 (%d/%d人 — 等待新玩家加入)",
    },
    ["난입 로비 재개방 시작... (약 1~2초 후 방 목록에 다시 표시됨)"] = {
        "Reopening Late-Join Lobby... (visible in ~1-2s)",
        "途中参加ロビー再開放中... (約1〜2秒後に一覧へ再表示)",
        "正在重开中途加入房间... (约1-2秒后重新显示)",
        "正在重開中途加入房間... (約1-2秒後重新顯示)",
    },
    ["난입 로비 재개방 처리 중입니다... ("] = {
        "Processing Late-Join Lobby reopen... (",
        "途中参加ロビー再開放を処理中... (",
        "正在处理中途加入房间重开... (",
        "正在處理中途加入房間重開... (",
    },
    ["중도 난입 %s 전환: %s"] = { "Late-Join switched to %s: %s", "途中参加を%sへ切替: %s", "中途加入切换为 %s: %s", "中途加入切換為 %s: %s" },
    ["관전(보스전)"] = { "Spectator (Boss)", "観戦(ボス戦)", "观战(Boss战)", "觀戰(Boss戰)" },
    ["달팽이"] = { "Snail", "カタツムリ", "蜗牛", "蝸牛" },
    ["%d초 자동넘김"] = { "Auto %ds", "%d秒自動", "%d秒自动", "%d秒自動" },
    ["수동"] = { "Manual", "手動", "手动", "手動" },
    ["결과창/대기 미확인: %s  (F6 즉시 넘기기 | %s)"] = {
        "Result/Wait Unready: %s  (F6 Skip Now | %s)",
        "リザルト/待機未確認: %s  (F6 即スキップ | %s)",
        "结算/等待未确认: %s  (F6 立即跳过 | %s)",
        "結算/等待未確認: %s  (F6 立即跳過 | %s)",
    },
    ["호스트에 의해 재입장이 차단된 방입니다."] = {
        "You are banned from rejoining this room by the Host.",
        "ホストにより再参加が禁止されている部屋です。",
        "房主已禁止您重新加入此房间。",
        "房主已禁止您重新加入此房間。",
    },
    ["중도 난입 감지 (%s) -> 맵/시드 동기화 준비 중..."] = {
        "Late-join detected (%s): preparing map/seed sync...",
        "途中参加検知 (%s): マップ/シード同期準備中...",
        "检测到中途加入 (%s): 准备同步地图/种子...",
        "偵測到中途加入 (%s): 準備同步地圖/種子...",
    },
    ["난입 동기화 전송 완료: %s (%s)"] = { "Late-join sync sent: %s (%s)", "途中参加同期を送信: %s (%s)", "已发送中途加入同步: %s (%s)", "已傳送中途加入同步: %s (%s)" },
    ["카루타#%d"] = { "Calta#%d", "カルタ#%d", "歌牌#%d", "歌牌#%d" },
    ["[치트]"] = { "[Cheat]", "[チート]", "[作弊]", "[作弊]" },
    ["[액션]"] = { "[Action]", "[アクション]", "[动作]", "[動作]" },
    ["플레이어"] = { "Player", "プレイヤー", "玩家", "玩家" },
    ["관전"] = { "Spectating", "観戦", "观战", "觀戰" },
    ["사망(부활대기)"] = { "Dead (Revive)", "死亡(蘇生待ち)", "死亡(待复活)", "死亡(待復活)" },
    ["로딩중"] = { "Loading", "読込中", "加载中", "載入中" },
    ["은신"] = { "Hiding", "隠密中", "躲藏", "躲藏" },
    ["멀티플레이 호스트만 난입 일시잠금을 사용할 수 있습니다."] = {
        "Only Multiplayer Host can toggle Late-Join Lock.",
        "マルチホストのみ途中参加ロックを使用できます。",
        "仅限多人房主切换临时锁定加入。",
        "僅限多人房主切換臨時鎖定加入。",
    },
    ["난입 일시잠금 ON — 신규 입장 차단 중 (기존 인원 유지)"] = {
        "Late-Join Lock ON — Blocking new joiners (current players kept)",
        "途中参加ロック ON — 新規入場を遮断中 (現在メンバー維持)",
        "临时锁定加入 ON — 已屏蔽新玩家 (保留现有队员)",
        "臨時鎖定加入 ON — 已屏蔽新玩家 (保留現有隊員)",
    },
    ["난입 일시잠금 OFF — 난입 로비 재개방 허용됨 (F3 즉시 개방)"] = {
        "Late-Join Lock OFF — Lobby reopen allowed (F3 open now)",
        "途中参加ロック OFF — ロビー再開放を許可 (F3で即開放)",
        "临时锁定加入 OFF — 允许重开房间 (F3 立即开放)",
        "臨時鎖定加入 OFF — 允許重開房間 (F3 立即開放)",
    },
    ["세션 재입장 차단 목록을 초기화했습니다."] = {
        "Session ban list cleared.",
        "セッション再参加禁止リストを初期化しました。",
        "已清空本局封禁名单。",
        "已清空本局封禁名單。",
    },
    ["호스트에 의해 추방 및 재입장 차단되었습니다."] = {
        "Kicked and banned from this room by the Host.",
        "ホストにより追放および再参加禁止されました。",
        "您已被房主踢出并禁止重新加入。",
        "您已被房主踢出並禁止重新加入。",
    },
    ["호스트에 의해 방에서 추방되었습니다."] = {
        "You were kicked from the room by the Host.",
        "ホストにより部屋から追放されました。",
        "您已被房主踢出房间。",
        "您已被房主踢出房間。",
    },
    ["강퇴 + 재입장 차단 완료: %s"] = { "Kicked + Banned: %s", "キック + 再参加禁止完了: %s", "已踢出并封禁: %s", "已踢出並封禁: %s" },
    ["게스트 강퇴 완료: %s"] = { "Guest Kicked: %s", "ゲストをキックしました: %s", "已踢出访客: %s", "已踢出訪客: %s" },
    ["거점 또는 스테이지 안에서만 팀원 소집·끼임 탈출(F5)을 사용할 수 있습니다."] = {
        "Use Safe Gather / Unstuck (F5) in Base or Stages only.",
        "拠点またはステージ内でのみ集合・挟まり脱出(F5)を使用できます。",
        "仅限在据点或关卡内使用全员集合/脱离卡死 (F5)。",
        "僅限在據點或關卡內使用全員集合/脫離卡死 (F5)。",
    },
    ["호스트만 팀원 안전 소집·끼임 탈출(F5)을 사용할 수 있습니다."] = {
        "Only Host can use Safe Gather / Unstuck (F5).",
        "ホストのみ全員安全集合・挟まり脱出(F5)を使用できます。",
        "仅限房主使用全员安全集合/脱离卡死 (F5)。",
        "僅限房主使用全員安全集合/脫離卡死 (F5)。",
    },
    ["소집할 원격 팀원이 없습니다."] = { "No remote teammates to gather.", "集合させるリモート仲間がいません。", "没有可集合的远程队友。", "沒有可集合的遠端隊友。" },
    ["팀원 안전 합류 · 끼임 탈출 · 조작 복구 완료 (%d명)"] = {
        "Safe Gather, Unstuck & Input Recovery complete (%d player(s)).",
        "仲間安全集合・挟まり脱出・操作復旧完了 (%d人)。",
        "队友安全集合、脱离卡死与操作恢复完成 (%d人)。",
        "隊友安全集合、脫離卡死與操作恢復完成 (%d人)。",
    },
    ["호스트만 게스트 맵 강제 재동기화(F4)를 사용할 수 있습니다."] = {
        "Only Host can force resync guest maps (F4).",
        "ホストのみゲストマップ強制再同期(F4)を使用できます。",
        "仅限房主强制重同步访客地图 (F4)。",
        "僅限房主強制重同步訪客地圖 (F4)。",
    },
    ["거점 또는 스테이지 안에서만 F4 재동기화를 사용할 수 있습니다."] = {
        "Use F4 Resync inside Base or Stages only.",
        "拠点またはステージ内でのみF4再同期を使用できます。",
        "仅限在据点或关卡内使用 F4 重同步。",
        "僅限在據點或關卡內使用 F4 重同步。",
    },
    ["재동기화할 원격 게스트가 없습니다."] = { "No remote guests to resync.", "再同期するリモートゲストがいません。", "没有可重同步的远程访客。", "沒有可重同步的遠端訪客。" },
    ["거점(로비) 맵·타이머·조작 강제 재동기화 전송 (%d명)"] = {
        "Sent Base map, timer & input resync (%d guest(s)).",
        "拠点マップ・タイマー・操作の強制再同期を送信 (%d人)。",
        "已发送据点地图、计时器与操作强制重同步 (%d人)。",
        "已傳送據點地圖、計時器與操作強制重同步 (%d人)。",
    },
    ["게스트 스테이지/시드/조작 강제 재동기화 전송 (%d명)"] = {
        "Sent stage, seed & input resync (%d guest(s)).",
        "ゲストへステージ/シード/操作の強制再同期を送信 (%d人)。",
        "已发送关卡、种子与操作强制重同步 (%d人)。",
        "已傳送關卡、種子與操作強制重同步 (%d人)。",
    },
    ["타이틀 화면에서는 결과창 강제 넘기기(F6)를 사용할 수 없습니다."] = {
        "Force Skip Result (F6) cannot be used on the Title Screen.",
        "タイトル画面ではリザルト強制スキップ(F6)を使用できません。",
        "标题界面无法使用强制跳过结算 (F6)。",
        "標題畫面無法使用強制跳過結算 (F6)。",
    },
    ["멀티플레이에서는 호스트만 결과창/대기 강제 넘기기(F6)를 사용할 수 있습니다."] = {
        "Only Host can force skip Result/Wait (F6) in Multiplayer.",
        "マルチプレイではホストのみリザルト強制スキップ(F6)を使用できます。",
        "多人模式下仅限房主强制跳过结算/等待 (F6)。",
        "多人模式下僅限房主強制跳過結算/等待 (F6)。",
    },
    ["[자동 %ds] "] = { "[Auto %ds] ", "[自動 %ds] ", "[自动 %ds] ", "[自動 %ds] " },
    ["%s결과창 대기 강제 해제! (미확인: %s)"] = {
        "%sForce-released Result wait! (Unready: %s)",
        "%sリザルト待機を強制解除! (未確認: %s)",
        "%s已强制解除结算等待! (未确认: %s)",
        "%s已強制解除結算等待! (未確認: %s)",
    },
    ["%s결과창/스토리 대기 강제 해제 실행 (F6)"] = {
        "%sForce-released Result/Story wait (F6).",
        "%sリザルト/ストーリー待機を強制解除 (F6)。",
        "%s已执行强制解除结算/剧情等待 (F6)。",
        "%s已執行強制解除結算/劇情等待 (F6)。",
    },
    ["난입 커스텀 맵/시드 동기화 전송: %s"] = {
        "Sent late-join Custom map/seed sync: %s",
        "途中参加カスタムマップ/シード同期送信: %s",
        "已发送中途加入自定义地图/种子同步: %s",
        "已傳送中途加入自訂地圖/種子同步: %s",
    },

    -- === Stage Gimmick (stage_gimmick.lua) ===
    ["1장 이계의 학사"] = { "Ch.1 Otherworldly Academy", "1章 異界の学舎", "第1章 异界学舍", "第1章 異界學舍" },
    ["1장 학사: 학교 종소리"] = { "Ch.1 Academy: School Bell", "1章 学舎: 学校のチャイム", "第1章 学舍: 学校钟声", "第1章 學舍: 學校鐘聲" },
    ["종소리"] = { "Bell", "チャイム", "钟声", "鐘聲" },
    ["범위 배율 · 곡옥 추가"] = { "Range Scale · Magatama Add", "範囲倍率・勾玉追加", "范围倍率 · 勾玉触发", "範圍倍率 · 勾玉觸發" },
    ["2장 장마의 복도"] = { "Ch.2 Corridor of Rain", "2章 梅雨の回廊", "第2章 梅雨回廊", "第2章 梅雨迴廊" },
    ["2장 장마: 저주 비·우천수"] = { "Ch.2 Rain: Cursed Rain Zone", "2章 梅雨: 呪いの雨・雨漏り", "第2章 梅雨: 诅咒雨区", "第2章 梅雨: 詛咒雨區" },
    ["저주비"] = { "Rain", "呪い雨", "诅咒雨", "詛咒雨" },
    ["3장 수국의 골목"] = { "Ch.3 Hydrangea Alley", "3章 紫陽花の路地", "第3章 绣球花小巷", "第3章 繡球花小巷" },
    ["3장 수국: 그림자 주기 난입"] = { "Ch.3 Alley: Timed Shadow Waves", "3章 紫陽花: 穢れた人間周期襲来", "第3章 绣球花: 定时暗影袭来", "第3章 繡球花: 定時暗影襲來" },
    ["그림자"] = { "Shadow", "影", "暗影", "暗影" },
    ["시간 주기+경고음 · 파도당 수량(1~25)"] = { "Timed + Siren · Count/Wave (1-25)", "周期+警報音・波毎数(1〜25)", "定时+警报音 · 每波数量(1-25)", "定時+警報音 · 每波數量(1-25)" },
    ["4장 영혼이 머무는 곳"] = { "Ch.4 Resting Place of Souls", "4章 霊魂の溜まり場", "第4章 灵魂聚集之地", "第4章 靈魂聚集之地" },
    ["4장 영혼: 유령 비명"] = { "Ch.4 Souls: Ghost Shriek", "4章 霊魂: 幽霊の叫び", "第4章 灵魂: 幽灵尖叫", "第4章 靈魂: 幽靈尖叫" },
    ["유령"] = { "Ghost", "幽霊", "幽灵", "幽靈" },
    ["범위 · 동시 생성 · 곡옥 추가"] = { "Range · Multi-Spawn · Magatama Add", "範囲・同時生成・勾玉追加", "范围 · 同时生成 · 勾玉触发", "範圍 · 同時生成 · 勾玉觸發" },
    ["5장 제사장"] = { "Ch.5 Ritual Hall", "5章 祭殿", "第5章 祭殿", "第5章 祭殿" },
    ["5장 제사장: 기계인형"] = { "Ch.5 Hall: Mechanical Guardians", "5章 祭殿: 機械人形", "第5章 祭殿: 机械人偶", "第5章 祭殿: 機械人偶" },
    ["기계인형"] = { "Guardian", "機械人形", "机械人偶", "機械人偶" },
    ["수량(60) · 상한(60) · 곡옥 추가"] = { "Count(60) · Cap(60) · Magatama Add", "数(60)・上限(60)・勾玉追加", "数量(60) · 上限(60) · 勾玉触发", "數量(60) · 上限(60) · 勾玉觸發" },
    ["7장 유리의 누각"] = { "Ch.7 Glass Pavilion", "7章 硝子の楼閣", "第7章 玻璃楼阁", "第7章 玻璃樓閣" },
    ["7장 유리: 유리 지대"] = { "Ch.7 Glass: Crystal Field", "7章 硝子: 硝子地帯", "第7章 玻璃: 结晶地带", "第7章 玻璃: 結晶地帶" },
    ["유리지대"] = { "Glass", "硝子地帯", "玻璃区", "玻璃區" },
    ["범위(판정+이펙트) · 동시 · 곡옥 추가"] = { "Range(Hit+FX) · Multi · Magatama Add", "範囲(判定+FX)・同時・勾玉追加", "范围(判定+特效) · 同时 · 勾玉触发", "範圍(判定+特效) · 同時 · 勾玉觸發" },
    ["8장 숲의 마을"] = { "Ch.8 Forest Village", "8章 樹海の集落", "第8章 树海村落", "第8章 樹海村落" },
    ["8장 숲: 포자 버섯 지대"] = { "Ch.8 Forest: Spore Mushroom Field", "8章 樹海: 胞子キノコ地帯", "第8章 树海: 孢子蘑菇区", "第8章 樹海: 孢子蘑菇區" },
    ["포자버섯"] = { "Mushroom", "胞子キノコ", "孢子蘑菇", "孢子蘑菇" },
    ["범위(판정+포자) · 동시 · 곡옥 추가"] = { "Range(Hit+Spores) · Multi · Magatama Add", "範囲(判定+胞子)・同時・勾玉追加", "范围(判定+孢子) · 同时 · 勾玉触发", "範圍(判定+孢子) · 同時 · 勾玉觸發" },
    ["8장 숲: 구역 폭발 버섯(호박)"] = { "Ch.8 Forest: Area Exploding Pods", "8章 樹海: エリア爆発キノコ", "第8章 树海: 区域爆炸蘑菇", "第8章 樹海: 區域爆炸蘑菇" },
    ["폭발버섯"] = { "ExplodePod", "爆発キノコ", "爆炸蘑菇", "爆炸蘑菇" },
    ["구역당 배치 · 수량(60) · 범위"] = { "Per-Area Placement · Count(60) · Range", "エリア毎配置・数(60)・範囲", "按区域布置 · 数量(60) · 范围", "按區域布置 · 數量(60) · 範圍" },
    ["DLC 매미의 복도"] = { "DLC Cicada Corridor", "DLC 蜩の回廊", "DLC 蝉鸣回廊", "DLC 蟬鳴迴廊" },
    ["DLC 매미: 피안화 덩굴"] = { "DLC Cicada: Higanbana Vines", "DLC 蜩: 彼岸花の蔓", "DLC 蝉鸣: 彼岸花藤蔓", "DLC 蟬鳴: 彼岸花藤蔓" },
    ["덩굴"] = { "Vines", "蔓", "藤蔓", "藤蔓" },
    ["100% (기본)"] = { "100% (Default)", "100% (基本)", "100% (默认)", "100% (預設)" },
    ["전체 OFF"] = { "All OFF", "全てOFF", "全部关闭", "全部關閉" },
    ["추가 %d"] = { "Add %d", "追加 %d", "附加 %d", "附加 %d" },
    ["기본"] = { "Default", "基本", "默认", "預設" },
    ["범위%d%%"] = { "Range %d%%", "範囲%d%%", "范围%d%%", "範圍%d%%" },
    ["인형%d"] = { "Doll %d", "人形%d", "人偶%d", "人偶%d" },
    ["상한%d"] = { "Cap %d", "上限%d", "上限%d", "上限%d" },
    ["그림자%d"] = { "Shadow %d", "影%d", "暗影%d", "暗影%d" },
    ["생성x%d"] = { "Spawn x%d", "生成x%d", "生成x%d", "生成x%d" },
    ["폭발버섯%d"] = { "Pods %d", "爆発茸%d", "爆炸菇%d", "爆炸菇%d" },
    ["추가"] = { "Add", "追加", "附加", "附加" },
    ["곡옥 스테이지 기믹: 전체 추가 (모든 스테이지 발동)"] = {
        "Magatama Stage Gimmicks: All ADD (triggers on all stages)",
        "勾玉ステージギミック: 全追加 (全ステージ発動)",
        "勾玉关卡机制: 全部附加 (所有关卡生效)",
        "勾玉關卡機制: 全部附加 (所有關卡生效)",
    },
    ["모든 스테이지 기믹: 전체 OFF"] = { "All Stage Gimmicks: ALL OFF", "全ステージギミック: 全てOFF", "所有关卡机制: 全部关闭", "所有關卡機制: 全部關閉" },
    ["모든 스테이지 기믹: 기본 (해당 스테이지만)"] = {
        "All Stage Gimmicks: Default (native stages only)",
        "全ステージギミック: 基本 (該当ステージのみ)",
        "所有关卡机制: 默认 (仅对应关卡)",
        "所有關卡機制: 預設 (僅對應關卡)",
    },
    ["[수국의 골목 기믹] 경고음 발동! 불결한 인간 출현 시작 (최대 %d마리)"] = {
        "[Hydrangea Alley Gimmick] Siren! Unclean Ones incoming (up to %d)",
        "[紫陽花の路地ギミック] 警報発動! 穢れた人間の出現開始 (最大%d体)",
        "[绣球花小巷机制] 警报拉响! 污秽之人开始出现 (最多%d只)",
        "[繡球花小巷機制] 警報拉響! 污穢之人開始出現 (最多%d隻)",
    },
    ["유리지대x%d"] = { "Glass x%d", "硝子地帯x%d", "玻璃区x%d", "玻璃區x%d" },
    ["포자버섯x%d"] = { "Mushroom x%d", "胞子キノコx%d", "孢子蘑菇x%d", "孢子蘑菇x%d" },
    ["유령x%d"] = { "Ghost x%d", "幽霊x%d", "幽灵x%d", "幽靈x%d" },
    ["기계인형x%d"] = { "Guardian x%d", "機械人形x%d", "机械人偶x%d", "機械人偶x%d" },
    ["그림자경고(3초후)"] = { "Shadow Siren (3s)", "影警報(3秒後)", "暗影警报(3秒后)", "暗影警報(3秒後)" },
    ["덩굴x%d"] = { "Vines x%d", "蔓x%d", "藤蔓x%d", "藤蔓x%d" },
    ["[스테이지 기믹] "] = { "[Stage Gimmick] ", "[ステージギミック] ", "[关卡机制] ", "[關卡機制] " },
    ["[스테이지 기믹] 기계인형 출현 수 (%d -> %d마리)"] = {
        "[Stage Gimmick] Mechanical Guardians (%d -> %d)",
        "[ステージギミック] 機械人形出現数 (%d -> %d体)",
        "[关卡机制] 机械人偶出现数 (%d -> %d只)",
        "[關卡機制] 機械人偶出現數 (%d -> %d隻)",
    },
    ["[수국의 골목 기믹] 불결한 인간 파도 수량 (%d -> %d마리)"] = {
        "[Hydrangea Alley] Shadow wave count (%d -> %d)",
        "[紫陽花の路地] 穢れた人間波数 (%d -> %d体)",
        "[绣球花小巷] 暗影波次数量 (%d -> %d只)",
        "[繡球花小巷] 暗影波次數量 (%d -> %d隻)",
    },
    ["[숲의 마을 기믹] 구역 폭발 버섯(호박) %d개로 조정"] = {
        "[Forest Village] Adjusted area exploding pods to %d",
        "[樹海の集落] エリア爆発キノコを%d個に調整",
        "[树海村落] 已将区域爆炸蘑菇调整为 %d 个",
        "[樹海村落] 已將區域爆炸蘑菇調整為 %d 個",
    },
    ["[숲의 마을 기믹] 구역 폭발 버섯(호박) %d개 배치"] = {
        "[Forest Village] Placed %d area exploding pods",
        "[樹海の集落] エリア爆発キノコを%d個配置",
        "[树海村落] 已布置 %d 个区域爆炸蘑菇",
        "[樹海村落] 已布置 %d 個區域爆炸蘑菇",
    },
    ["현재 스테이지 (기본설정 연동)"] = { "Current Stage (Synced w/ Base)", "現在ステージ (基本設定連動)", "当前关卡 (联动基础设置)", "目前關卡 (聯動基礎設定)" },
    ["기믹 범위 배율 (전체 적용)"] = { "Gimmick Range Scale (All)", "ギミック範囲倍率 (全体適用)", "机制范围倍率 (全局)", "機制範圍倍率 (全域)" },
    ["기계인형 출현 수 (1회당)"] = { "Guardians per Spawn", "機械人形出現数 (1回毎)", "机械人偶单次数量", "機械人偶單次數量" },
    ["기계인형 최대 유지 상한"] = { "Max Active Guardians Cap", "機械人形最大維持上限", "机械人偶最大上限", "機械人偶最大上限" },
    ["그림자 출현 수 (1파도당)"] = { "Shadows per Wave", "影出現数 (1波毎)", "每波暗影数量", "每波暗影數量" },
    ["지대형 동시 생성 (유리·버섯·유령)"] = { "Multi-Spawn Fields (Glass/Shroom/Ghost)", "地帯型同時生成 (硝子・胞子・幽霊)", "区域同时生成 (玻璃/蘑菇/幽灵)", "區域同時生成 (玻璃/蘑菇/幽靈)" },
    ["폭발 버섯(호박) 배치 수"] = { "Exploding Pods Count", "爆発キノコ配置数", "爆炸蘑菇数量", "爆炸蘑菇數量" },
    ["곡옥 기믹 전체 추가 (모든 스테이지 발동)"] = {
        "Set All Stage Gimmicks to ADD (Every Stage)",
        "全ステージギミック追加 (全ステージ発動)",
        "全部关卡机制设为附加 (全关卡生效)",
        "全部關卡機制設為附加 (全關卡生效)",
    },
    ["모든 기믹 기본 설정 (해당 스테이지만)"] = {
        "Set All Gimmicks to Default (Native Only)",
        "全ギミック基本設定 (該当ステージのみ)",
        "所有机制设为默认 (仅对应关卡)",
        "所有機制設為預設 (僅對應關卡)",
    },
    ["모든 스테이지 기믹 끄기 (전체 OFF)"] = {
        "Disable All Stage Gimmicks (ALL OFF)",
        "全ステージギミック無効化 (全てOFF)",
        "关闭所有关卡机制 (全部OFF)",
        "關閉所有關卡機制 (全部OFF)",
    },
    ["스테이지 기믹 전체 초기화"] = { "Reset All Stage Gimmicks", "ステージギミック全初期化", "重置所有关卡机制", "重設所有關卡機制" },
    ["커스텀 스테이지 기믹 (OFF · 기본 · 곡옥 추가 · 범위)"] = {
        "Custom Stage Gimmicks (OFF · Default · Add · Range)",
        "カスタムステージギミック (OFF・基本・勾玉追加・範囲)",
        "自定义关卡机制 (OFF · 默认 · 附加 · 范围)",
        "自訂關卡機制 (OFF · 預設 · 附加 · 範圍)",
    },
    ["OFF (끄기)"] = { "OFF (Disabled)", "OFF (無効)", "OFF (关闭)", "OFF (關閉)" },
    ["추가 (전 스테이지 시간 주기)"] = { "ADD (Timed on All Stages)", "追加 (全ステージ時間周期)", "附加 (全关卡定时)", "附加 (全關卡定時)" },
    ["추가 (전 스테이지 구역 배치)"] = { "ADD (Placed on All Stages)", "追加 (全ステージエリア配置)", "附加 (全关卡区域布置)", "附加 (全關卡區域布置)" },
    ["추가 (매 곡옥 발동)"] = { "ADD (Every Magatama)", "追加 (毎勾玉発動)", "附加 (每颗勾玉触发)", "附加 (每顆勾玉觸發)" },
    ["기본 (해당 스테이지만)"] = { "Default (Native Stage Only)", "基本 (該当ステージのみ)", "默认 (仅对应关卡)", "預設 (僅對應關卡)" },
    ["기본 (원본 수량)"] = { "Default (Vanilla Count)", "基本 (元の数量)", "默认 (原版数量)", "預設 (原版數量)" },
    ["%d 마리"] = { "%d", "%d 体", "%d 只", "%d 隻" },
    ["기본 (최대 6마리)"] = { "Default (Max 6)", "基本 (最大6体)", "默认 (最多6只)", "預設 (最多6隻)" },
    ["최대 %d 마리"] = { "Max %d", "最大 %d 体", "最多 %d 只", "最多 %d 隻" },
    ["기본 (일반10 / 최종25)"] = { "Default (10 / Final 25)", "基本 (通常10 / 最終25)", "默认 (普通10 / 最终25)", "預設 (普通10 / 最終25)" },
    ["1 개 (기본)"] = { "1 (Default)", "1 個 (基本)", "1 个 (默认)", "1 個 (預設)" },
    ["%d 개 동시 생성"] = { "%d Simultaneously", "%d 個同時生成", "同时生成 %d 个", "同時生成 %d 個" },
    ["기본 (구역당 1개)"] = { "Default (1 per Area)", "基本 (エリア毎1個)", "默认 (每区域1个)", "預設 (每區域1個)" },
    ["%d 개"] = { "%d", "%d 個", "%d 个", "%d 個" },
    ["곡옥 발동 기믹 8종을 '추가 (매 곡옥 발동)'으로 설정했습니다."] = {
        "Set all 8 stage gimmicks to ADD (triggers on every stage).",
        "8種のステージギミックを「追加 (毎勾玉発動)」に設定しました。",
        "已将8种关卡机制设为「附加 (全关卡生效)」。",
        "已將8種關卡機制設為「附加 (全關卡生效)」。",
    },
    ["스테이지 기믹 %d종을 '추가 (전 스테이지 발동)'으로 설정했습니다."] = {
        "Set all %d stage gimmicks to ADD (active on every stage).",
        "%d種のステージギミックを「追加 (全ステージ発動)」に設定しました。",
        "已将 %d 种关卡机制设为「附加 (全关卡生效)」。",
        "已將 %d 種關卡機制設為「附加 (全關卡生效)」。",
    },
    ["모든 스테이지 기믹을 '기본 (해당 스테이지만)'으로 설정했습니다."] = {
        "Set all stage gimmicks to Default (native stage only).",
        "全ステージギミックを「基本 (該当ステージのみ)」に設定しました。",
        "已将所有关卡机制设为「默认 (仅对应关卡)」。",
        "已將所有關卡機制設為「預設 (僅對應關卡)」。",
    },
    ["모든 스테이지 기믹을 OFF로 설정했습니다."] = {
        "Disabled all stage gimmicks (OFF).",
        "全ステージギミックをOFFに設定しました。",
        "已关闭所有关卡机制 (OFF)。",
        "已關閉所有關卡機制 (OFF)。",
    },
    ["커스텀 스테이지 기믹 설정을 기본값으로 복원했습니다."] = {
        "Reset Custom Stage Gimmick settings to defaults.",
        "カスタムステージギミック設定を初期値に戻しました。",
        "已将自定义关卡机制恢复为默认设置。",
        "已將自訂關卡機制恢復為預設設定。",
    },
    ["고유 기믹 없음"] = { "No Unique Gimmick", "固有ギミックなし", "无专属机制", "無專屬機制" },
    ["현재 선택 스테이지: %s (%s)"] = { "Selected Stage: %s (%s)", "選択中ステージ: %s (%s)", "当前所选关卡: %s (%s)", "目前所選關卡: %s (%s)" },
    ["전체 적용 요약: %s"] = { "Active Summary: %s", "全体適用概要: %s", "当前生效摘要: %s", "目前生效摘要: %s" },
    ["설정 의미: [OFF]=끄기 / [기본]=해당 스테이지만 / [추가]=모든 스테이지 매 곡옥 발동"] = {
        "Modes: [OFF]=Disabled / [Default]=Native stage only / [Add]=Every stage on Magatama",
        "意味: [OFF]=無効 / [基本]=該当ステージのみ / [追加]=全ステージ毎勾玉発動",
        "说明: [OFF]=关闭 / [默认]=仅原关卡 / [附加]=全关卡获取勾玉时触发",
        "說明: [OFF]=關閉 / [預設]=僅原關卡 / [附加]=全關卡取得勾玉時觸發",
    },
    ["설정 의미: [OFF]=끄기 / [기본]=해당 스테이지만 / [추가]=모든 스테이지 발동·배치"] = {
        "Modes: [OFF]=Disabled / [Default]=Native stage only / [Add]=Active/placed on all stages",
        "意味: [OFF]=無効 / [基本]=該当ステージのみ / [追加]=全ステージ発動・配置",
        "说明: [OFF]=关闭 / [默认]=仅原关卡 / [附加]=全关卡触发或布置",
        "說明: [OFF]=關閉 / [預設]=僅原關卡 / [附加]=全關卡觸發或布置",
    },
    ["적용 대상: 커스텀 게임 전용 (일반 스테이지·리더보드 미적용)"] = {
        "Scope: Custom Game ONLY (never affects Normal stages or Leaderboards)",
        "適用対象: カスタムゲーム専用 (通常ステージ・リーダーボード非適用)",
        "适用范围: 仅限自定义游戏 (不影响普通关卡与排行榜)",
        "適用範圍: 僅限自訂遊戲 (不影響普通關卡與排行榜)",
    },
    ["멀티플레이: 바닐라 게스트 판정 + 유리/버섯 바닥 셰이더(MPC) 자동 동기화"] = {
        "Multiplayer: Vanilla-guest collision + Glass/Mushroom floor shaders auto-synced",
        "マルチ: バニラゲスト判定 + 硝子/キノコ床シェーダー(MPC)自動同期",
        "多人模式: 兼容原版访客判定 + 自动同步玻璃/蘑菇地面材质(MPC)",
        "多人模式: 相容原版訪客判定 + 自動同步玻璃/蘑菇地面材質(MPC)",
    },
    ["[개별 스테이지 기믹 설정 현황]"] = { "[Per-Stage Gimmick Status]", "[個別ステージギミック状況]", "[各关卡机制状态]", "[各關卡機制狀態]" },
    ["[범위 · 수량 설정]"] = { "[Range & Count Settings]", "[範囲・数量設定]", "[范围与数量设置]", "[範圍與數量設定]" },
    [" · 기믹 범위 배율: "] = { " · Gimmick Range Scale: ", " · ギミック範囲倍率: ", " · 机制范围倍率: ", " · 機制範圍倍率: " },
    [" · 기계인형 출현/상한: %s / 최대 %d (상한 60)"] = {
        " · Guardians Spawn/Cap: %s / Max %d (Cap 60)",
        " · 機械人形出現/上限: %s / 最大%d体 (上限60)",
        " · 机械人偶数量/上限: %s / 最多%d只 (上限60)",
        " · 機械人偶數量/上限: %s / 最多%d隻 (上限60)",
    },
    ["원본"] = { "Vanilla", "オリジナル", "原版", "原版" },
    [" · 그림자 파도 수량: "] = { " · Shadow Wave Count: ", " · 影の波数量: ", " · 暗影每波数量: ", " · 暗影每波數量: " },
    ["원본(일반10/최종25)"] = { "Vanilla (10 / Final 25)", "オリジナル(通常10/最終25)", "原版(普通10/最终25)", "原版(普通10/最終25)" },
    [" · 지대형 동시 생성: %d (유리·포자·유령)"] = {
        " · Multi-Spawn Fields: %d (Glass/Mushroom/Ghost)",
        " · 地帯型同時生成: %d個 (硝子・胞子・幽霊)",
        " · 区域同时生成: %d个 (玻璃/蘑菇/幽灵)",
        " · 區域同時生成: %d個 (玻璃/蘑菇/幽靈)",
    },
    [" · 폭발 버섯(호박) 배치: "] = { " · Exploding Pods: ", " · 爆発キノコ配置: ", " · 爆炸蘑菇布置: ", " · 爆炸蘑菇布置: " },
    [" · 커스텀 배회자 9종 다이얼 상한: 60마리 확장 적용 중"] = {
        " · All 9 Custom Wanderer dial caps expanded to 60",
        " · カスタム徘徊者9種のダイヤル上限を60体に拡張中",
        " · 自定义9种徘徊者数量上限已扩展至 60",
        " · 自訂9種徘徊者數量上限已擴展至 60",
    },
    ["일반 스테이지 기믹 적용"] = {
        "Apply to Normal Stages",
        "通常ステージにギミック適用",
        "应用于普通关卡",
        "套用於一般關卡",
    },
    ["ON (일반 스테이지 적용)"] = {
        "ON (Active in Normal Stages)",
        "ON (通常ステージにも適用)",
        "ON (普通关卡生效)",
        "ON (一般關卡生效)",
    },
    ["OFF (커스텀만 적용)"] = {
        "OFF (Custom Game Only)",
        "OFF (カスタムのみ適用)",
        "OFF (仅自定义生效)",
        "OFF (僅自訂生效)",
    },
    ["일반 스테이지 기믹 적용: %s"] = {
        "Normal Stage Gimmicks: %s",
        "通常ステージギミック適用: %s",
        "普通关卡机制应用: %s",
        "一般關卡機制套用: %s",
    },
    ["일반 스테이지 기믹 (OFF · 기본 · 곡옥 추가 · 범위)"] = {
        "Normal Stage Gimmicks (OFF · Default · Add · Range)",
        "通常ステージギミック (OFF・基本・勾玉追加・範囲)",
        "普通关卡机制 (关 · 默认 · 勾玉追加 · 范围)",
        "一般關卡機制 (關 · 預設 · 勾玉追加 · 範圍)",
    },
    ["스테이지 기믹 설정을 기본값으로 복원했습니다."] = {
        "Stage Gimmick settings restored to defaults.",
        "ステージギミック設定を初期値に戻しました。",
        "已将关卡机制设置恢复为默认值。",
        "已將關卡機制設定恢復為預設值。",
    },
    ["일반 스테이지 적용 상태: %s"] = {
        "Normal Stages Status: %s",
        "通常ステージ適用状態: %s",
        "普通关卡应用状态: %s",
        "一般關卡套用狀態: %s",
    },
    ["적용 대상: 일반 스테이지 (솔로·멀티 호스트) / 스코어 어택·챌린지·리더보드 제외"] = {
        "Target: Normal Stages (Solo / Multi Host) — Score Attack / Challenges / Leaderboards excluded",
        "適用対象: 通常ステージ (ソロ・マルチホスト) / スコアアタック・チャレンジ・ランキング除外",
        "适用范围: 普通关卡 (单人/多人房主) — 不影响得分挑战、限时挑战与排行榜",
        "適用範圍: 一般關卡 (單人/多人房主) — 不影響分數挑戰、限時挑戰與排行榜",
    },
    ["전체 적용 요약: %s | 일반 스테이지: %s"] = {
        "Summary: %s | Normal Stages: %s",
        "全体要約: %s | 通常ステージ: %s",
        "总览: %s | 普通关卡: %s",
        "總覽: %s | 一般關卡: %s",
    },
    ["적용 대상: 커스텀 게임 + (ON 시) 일반 스테이지 (스코어 어택·리더보드 제외)"] = {
        "Target: Custom Game + Normal Stages (when ON) — Score Attack / Leaderboards excluded",
        "適用対象: カスタム + (ON時)通常ステージ (スコアアタック・ランキング除外)",
        "适用范围: 自定义游戏 + (开启时)普通关卡 (不影响得分挑战与排行榜)",
        "適用範圍: 自訂遊戲 + (開啟時)一般關卡 (不影響分數挑戰與排行榜)",
    },
    [" · 커스텀 게임 [스테이지 기믹] 탭과 동일한 설정을 공유합니다."] = {
        " · Shares the exact same settings with Custom Game [Stage Gimmicks] tab.",
        " · カスタムゲームの[ステージギミック]タブと設定を共有します。",
        " · 与自定义游戏的[关卡机制]标签页共享同一套设置。",
        " · 與自訂遊戲的[關卡機制]分頁共享同一套設定。",
    },
    ["OFF (바닐라 원본 유지)"] = {
        "OFF (Vanilla Default)",
        "OFF (バニラ原作維持)",
        "OFF (保持原版默认)",
        "OFF (保持原版預設)",
    },
    ["기본 (모든 구역 경계)"] = {
        "Default (Every Area Border)",
        "基本 (全エリア境界)",
        "默认 (全部区域交界)",
        "預設 (全部區域交界)",
    },
    ["일반 기믹 요약: %s"] = {
        "Normal Gimmicks Summary: %s",
        "通常ギミック要約: %s",
        "普通关卡机制总览: %s",
        "一般關卡機制總覽: %s",
    },
    ["적용 대상: 일반 스테이지 전용 (커스텀 게임과 완전히 독립 / 스코어 어택·리더보드 제외)"] = {
        "Target: Normal Stages Only (Independent from Custom Game / Score Attack & Leaderboards excluded)",
        "適用対象: 通常ステージ専用 (カスタムと完全独立 / スコアアタック・ランキング除外)",
        "适用范围: 仅限普通关卡 (与自定义游戏完全独立 / 不影响得分挑战与排行榜)",
        "適用範圍: 僅限一般關卡 (與自訂遊戲完全獨立 / 不影響分數挑戰與排行榜)",
    },
    ["커스텀 기믹 요약: %s"] = {
        "Custom Gimmicks Summary: %s",
        "カスタムギミック要約: %s",
        "自定义机制总览: %s",
        "自訂機制總覽: %s",
    },
    ["적용 대상: 커스텀 게임 전용 (일반 스테이지는 스테이지 선택 [스테이지 기믹] 탭에서 독립 설정)"] = {
        "Target: Custom Game Only (Configure Normal Stages independently in Level Select [Stage Gimmicks] tab)",
        "適用対象: カスタムゲーム専用 (通常ステージはステージ選択[ステージギミック]タブで独立設定)",
        "适用范围: 仅限自定义游戏 (普通关卡请在关卡选择[关卡机制]标签页独立配置)",
        "適用範圍: 僅限自訂遊戲 (一般關卡請在關卡選擇[關卡機制]分頁獨立設定)",
    },
    [" · 커스텀 게임과 완전히 독립된 일반 스테이지 전용 기믹 설정입니다."] = {
        " · Independent Normal Stage gimmick preset (never affects Custom Game settings).",
        " · カスタムゲームと完全に独立した通常ステージ専用ギミック設定です。",
        " · 完全独立于自定义游戏的普通关卡专用机制设置。",
        " · 完全獨立於自訂遊戲的一般關卡專用機制設定。",
    },
    ["[일반] 스테이지 고유 기믹: "] = {
        "[Normal] Stage Gimmicks: ",
        "[通常] ステージ固有ギミック: ",
        "[普通] 关卡固有机制: ",
        "[一般] 關卡固有機制: ",
    },
    ["일반 스테이지 기믹 — "] = {
        "Normal Stage Gimmicks — ",
        "通常ステージギミック — ",
        "普通关卡机制 — ",
        "一般關卡機制 — ",
    },
    [" (상세: 스테이지 선택 [스테이지 기믹] 탭)"] = {
        " (Details: Level Select [Stage Gimmicks] tab)",
        " (詳細: ステージ選択 [ステージギミック] タブ)",
        " (详情: 关卡选择 [关卡机制] 标签页)",
        " (詳情: 關卡選擇 [關卡機制] 分頁)",
    },
    ["전역%d"] = {
        "MapWide:%d",
        "全域%d",
        "全图%d",
        "全圖%d",
    },
    ["1장 학사 맵 전역 (종소리)"] = {
        "Ch.1 School Map-Wide (Bell)",
        "1章 学舎 マップ全域 (チャイム)",
        "1章 学舍 全图范围 (铃声)",
        "1章 學舍 全圖範圍 (鐘聲)",
    },
    ["4장 영혼 맵 전역 (유령 비명)"] = {
        "Ch.4 Spirit Map-Wide (Ghost Scream)",
        "4章 霊魂 マップ全域 (幽霊の叫び)",
        "4章 灵魂 全图范围 (幽灵尖叫)",
        "4章 靈魂 全圖範圍 (幽靈尖叫)",
    },
    ["7장 유리 맵 전역 (유리 지대)"] = {
        "Ch.7 Glass Map-Wide (Glass Field)",
        "7章 硝子 マップ全域 (硝子地帯)",
        "7章 玻璃 全图范围 (玻璃地带)",
        "7章 玻璃 全圖範圍 (玻璃地帶)",
    },
    ["8장 숲 맵 전역 (포자 버섯)"] = {
        "Ch.8 Forest Map-Wide (Spore Zone)",
        "8章 樹海 マップ全域 (胞子キノコ)",
        "8章 树海 全图范围 (孢子蘑菇)",
        "8章 樹海 全圖範圍 (孢子蘑菇)",
    },
    ["OFF (범위 배율)"] = {
        "OFF (Use Range Scale)",
        "OFF (範囲倍率を使用)",
        "OFF (使用范围倍率)",
        "OFF (使用範圍倍率)",
    },
    ["ON (발동 시 맵 전역)"] = {
        "ON (Map-Wide on Trigger)",
        "ON (発動時マップ全域)",
        "ON (触发时全图范围)",
        "ON (觸發時全圖範圍)",
    },
    ["발동 시 맵 전역"] = {
        "Map-Wide on Trigger",
        "発動時マップ全域",
        "触发时全图范围",
        "觸發時全圖範圍",
    },
    ["시작부터 맵 전역 (상시)"] = {
        "Map-Wide from Stage Start (Always)",
        "開始時からマップ全域 (常時)",
        "开局即全图范围 (常驻)",
        "開局即全圖範圍 (常駐)",
    },
    [" · 맵 전역 적용: "] = {
        " · Map-Wide Active: ",
        " · マップ全域適用: ",
        " · 全图范围启用: ",
        " · 全圖範圍啟用: ",
    },
    ["없음 (범위 배율 사용)"] = {
        "None (Using Range Scale)",
        "なし (範囲倍率を使用)",
        "无 (使用范围倍率)",
        "無 (使用範圍倍率)",
    },
    ["[맵 전역 기믹] "] = {
        "[Map-Wide Gimmick] ",
        "[マップ全域ギミック] ",
        "[全图范围机制] ",
        "[全圖範圍機制] ",
    },
    ["유리지대(상시)"] = {
        "Glass(Always)",
        "硝子地帯(常時)",
        "玻璃地带(常驻)",
        "玻璃地帶(常駐)",
    },
    ["포자버섯(상시)"] = {
        "Spore(Always)",
        "胞子キノコ(常時)",
        "孢子蘑菇(常驻)",
        "孢子蘑菇(常駐)",
    },
    ["종소리(전역)"] = {
        "Bell(MapWide)",
        "チャイム(全域)",
        "铃声(全图)",
        "鐘聲(全圖)",
    },
    ["유령(전역)"] = {
        "Ghost(MapWide)",
        "幽霊(全域)",
        "幽灵(全图)",
        "幽靈(全圖)",
    },
    ["유리지대(전역)"] = {
        "Glass(MapWide)",
        "硝子地帯(全域)",
        "玻璃地带(全图)",
        "玻璃地帶(全圖)",
    },
    ["포자버섯(전역)"] = {
        "Spore(MapWide)",
        "胞子キノコ(全域)",
        "孢子蘑菇(全图)",
        "孢子蘑菇(全圖)",
    },
    ["아이템#%d"] = {
        "Item #%d",
        "アイテム#%d",
        "道具#%d",
        "道具#%d",
    },
    ["[사용] "] = {
        "[Use] ",
        "[使用] ",
        "[消耗] ",
        "[消耗] ",
    },
    ["[패시브] "] = {
        "[Passive] ",
        "[パッシブ] ",
        "[被动] ",
        "[被動] ",
    },
    ["[광원] "] = {
        "[Light] ",
        "[光源] ",
        "[光源] ",
        "[光源] ",
    },
    ["[획득~] "] = {
        "[Picked~] ",
        "[拾得~] ",
        "[拾取~] ",
        "[拾取~] ",
    },
    ["나침반"] = {
        "Compass",
        "コンパス",
        "指南针",
        "指南針",
    },
    ["영혼등불"] = {
        "Soul Lantern",
        "魂のランタン",
        "灵魂提灯",
        "靈魂提燈",
    },
    ["광원ON"] = {
        "Light ON",
        "ライトON",
        "光源开",
        "光源開",
    },
    ["비어있음"] = {
        "Empty",
        "なし",
        "空",
        "空",
    },
    ["[패시브] 없음 (사용/광원: 바닐라 미동기)"] = {
        "[Passive] None (Use/Light: Vanilla unsynced)",
        "[パッシブ] なし (使用/光源: バニラ未同期)",
        "[被动] 无 (消耗/光源: 原版未同步)",
        "[被動] 無 (消耗/光源: 原版未同步)",
    },
    ["   인벤: %s"] = {
        "   Inv: %s",
        "   所持: %s",
        "   背包: %s",
        "   背包: %s",
    },
    ["    인벤: %s"] = {
        "    Inv: %s",
        "    所持: %s",
        "    背包: %s",
        "    背包: %s",
    },
    ["생존·진행·카루타·인벤 현황 — %s  (F2 숨김)"] = {
        "Live Status · Caltas · Inventory — %s  (F2 Hide)",
        "生存・進行・カルタ・所持品 — %s  (F2 非表示)",
        "实时状态·纸牌·背包 — %s  (F2 隐藏)",
        "即時狀態·紙牌·背包 — %s  (F2 隱藏)",
    },
    ["멀티 대기실 · 생존 · 카루타 · 인벤 현황  (F2 숨김)"] = {
        "Multi Lobby · Status · Caltas · Inventory  (F2 Hide)",
        "マルチ待機室・生存・カルタ・所持品  (F2 非表示)",
        "联机大厅·状态·纸牌·背包  (F2 隐藏)",
        "連線大廳·狀態·紙牌·背包  (F2 隱藏)",
    },
    ["--- 플레이어 생존 · 카루타 · 인벤토리 (%d명) ---"] = {
        "--- Players Status · Caltas · Inventory (%d) ---",
        "--- プレイヤー生存・カルタ・所持品 (%d人) ---",
        "--- 玩家状态·纸牌·背包 (%d人) ---",
        "--- 玩家狀態·紙牌·背包 (%d人) ---",
    },
    ["싱글플레이 (생존 · 카루타 · 인벤토리)"] = {
        "Singleplayer (Status · Caltas · Inventory)",
        "シングルプレイ (生存・カルタ・所持品)",
        "单人模式 (状态·纸牌·背包)",
        "單人模式 (狀態·紙牌·背包)",
    },
}

local LANG_NATIVE_NAMES = {
    ko = "한국어",
    en = "English",
    ja = "日本語",
    ["zh-CN"] = "简体中文",
    ["zh-TW"] = "繁體中文",
}

function M.T(key, ...)
    if type(key) ~= "string" then return tostring(key or "") end
    local lang = M.GetLang()
    local tmpl = key
    if lang ~= "ko" then
        local row = ENTRIES[key]
        if row then
            local idx = LANG_TO_IDX[lang]
            tmpl = (idx and row[idx]) or row[1] or key
        end
    end
    if select("#", ...) > 0 then
        local ok, res = pcall(string.format, tmpl, ...)
        if ok then return res end
        local ok2, res2 = pcall(string.format, key, ...)
        if ok2 then return res2 end
    end
    return tmpl
end

function M.GetLanguageLabel(modeVal)
    local m = (modeVal ~= nil) and math.floor((tonumber(modeVal) or 0) + 0.5) or M.GetMode()
    if m == 0 then
        local autoCode = M.RefreshGameCulture(false)
        return M.T("자동 (%s)", LANG_NATIVE_NAMES[autoCode] or autoCode)
    end
    local code = MODE_TO_LANG[m]
    return (code and LANG_NATIVE_NAMES[code]) or "한국어"
end

function M.GetEntriesForAudit()
    return ENTRIES
end

return M
