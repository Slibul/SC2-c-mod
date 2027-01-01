/*
 * SC2_LobbyNative v111: Minimal, Patch-Resilient UE4SS C++ Mod Helper for Shadow Corridor 2 (UE 5.8.3)
 *
 * Uses runtime PE .text AOB scanning (zero hardcoded RVAs or fragile stack offsets -> survives Steam patches!)
 * Strictly operates on the Host's OWN EOS Lobby session, local MapSeed/CustomGame sync & local multi-language translation:
 *   - SC2Native_GetVersion()                                    -> int (111 if all AOBs resolved, 110/108/104/103/102 fallback, else 0)
 *   - SC2Native_SetAllowVersionMismatch(bAllow)                 -> bool (hooks UE5 FNetworkVersion::IsNetworkCompatibleOverride so different-version Guests can join with warning!)
 *   - SC2Native_PopVersionMismatch()                            -> (pendingCount, localVer, remoteVer, totalCount) (pops recorded version-mismatch handshake events for Host/Guest warning)
 *   - SC2Native_SetMaxLobbyPlayers(maxPlayers)                  -> bool (sets Host's NumPublicConnections 2..64 for new rooms)
 *   - SC2Native_SetLobbyMaxPlayers(subAddr, maxPlayers [,name]) -> bool (live-updates Host's open EOS Lobby NumPublicConnections 2..64 & optional SC2_ROOMNAME!)
 *   - SC2Native_SetDisableHostMigration(bDisable)               -> bool (sets EOS CreateLobby bDisableHostMigration=EOS_TRUE so Host quit/crash destroys lobby immediately)
 *   - SC2Native_SetPreventHostAutoLeave(bPrevent)               -> bool (prevents vanilla OnSessionParticipantLeft auto-closing Host's room when guests leave!)
 *   - SC2Native_SetFixCustomExport(bEnable)                     -> (ok, patchedCount) (fixes vanilla SC2_BroadcastLoadLevelStream ExportText_Internal DefaultValue=NULL -> PropertyValue at BOTH BaseWait & Guest Broadcast callsites so 6x6/false/0 Custom settings never drop!)
 *   - SC2Native_ClearHadGuestJoin(subAddr)                      -> bool (clears AOB-discovered SC2SessionSubsystem bHadGuestJoin offset safely across Steam patches!)
 *   - SC2Native_GetLobbyStatus(subAddr)                         -> (inSession, sessionState, isHost, memberCount, maxPublic, openPublic, bWaitingInRoom, memberIdsStr)
 *   - SC2Native_SetLobbyStarted(subAddr, val [, roomName])      -> bool (updates Host's SC2_STARTED=0/1 [& optional SC2_ROOMNAME] atomically via EOS UpdateSession, guards SessionState!)
 *   - SC2Native_SetLobbyRoomName(subAddr, roomName)             -> bool (updates Host's SC2_ROOMNAME live via EOS UpdateSession, guards SessionState!)
 *   - SC2Native_DestroyLobbySilent(subAddr)                     -> bool (calls EOS DestroySessionInternal without SC2_CLOSED / DestroyNamedNetDriver)
 *   - SC2Native_CloseLobbyNow(subAddr)                          -> bool (atomically sets SC2_CLOSED=1 + SC2_STARTED=1 and immediately calls DestroySessionInternal for instant shutdown cleanup!)
 *   - SC2Native_SetMultiplayerMapSeed(giAddr, seed, bDeadbody)  -> bool (locks SC2NetSubsystem +0x30/+0x34/+0x38 so 0-guest solo start uses identical Multi RNG!)
 *   - SC2Native_GetMultiplayerMapSeed(giAddr)                   -> (bHasSeed, seed, bDeadbody)
 *   - SC2Native_ExportCustomGameSetting(giAddr)                 -> string (UTF-8, exact native UE5 zero-omission FProperty::ExportText_Internal of CurrentCustomgameSeting)
 *   - SC2Native_TranslateAsync(utf8Text, targetLang)            -> (jobId, cachedSrcLang, cachedOut) (non-blocking WinHTTP worker + 256-entry cache; targetLang: ko/en/ja/zh-CN/zh-TW; jobId==0 on cache hit)
 *   - SC2Native_TranslateToKoAsync(utf8Text)                    -> (jobId, cachedSrcLang, cachedKo) (legacy alias -> targetLang="ko")
 *   - SC2Native_PollTranslation(jobId)                          -> (status, srcLang, translatedText) (status: 0=pending, 1=done, -1=error/none)
 *
 * Built with TCC x86_64 Windows:
 *   tcc -Wall -shared -o main.dll sc2_lobby_native.c -lkernel32
 */

#include <stdint.h>
#include <stddef.h>
#include <string.h>

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#ifndef CP_UTF8
#define CP_UTF8 65001
WINBASEAPI int WINAPI MultiByteToWideChar(UINT CodePage, DWORD dwFlags, LPCSTR lpMultiByteStr, int cbMultiByte, LPWSTR lpWideCharStr, int cchWideChar);
WINBASEAPI int WINAPI WideCharToMultiByte(UINT CodePage, DWORD dwFlags, LPCWSTR lpWideCharStr, int cchWideChar, LPSTR lpMultiByteStr, int cbMultiByte, LPCSTR lpDefaultChar, LPBOOL lpUsedDefaultChar);
#endif

#define ENAME_GAME_SESSION 0x11fU

/* ============================================================================
 * 1. Runtime PE .text AOB Scanner (Zero Hardcoded RVAs!)
 * ========================================================================== */
typedef struct {
    void* ptr;
    void* refCtrl;
} SharedPtr;

typedef struct {
    uint16_t* Data;
    int32_t   ArrayNum;
    int32_t   ArrayMax;
} UEFString;

typedef void*     (*Fn_GetGameInstance)(void* sub);
typedef void*     (*Fn_GetEOSSubsystem)(void* gi);
typedef SharedPtr*(*Fn_GetSessionInterface)(void* eos, SharedPtr* outPtr);
typedef uint32_t* (*Fn_FNameFromEName)(uint32_t* outFName, uint32_t ename);
typedef uint64_t* (*Fn_FNameFromWStr)(uint64_t* outFName, const uint16_t* wideStr);
typedef void*     (*Fn_FindPropertyByName)(void* ustruct, uint64_t fnameVal);
typedef void*     (*Fn_GetMapSeedSubsystem)(void* gi);
typedef void      (*Fn_ExportTextInternal)(void* prop, UEFString* outStr, const void* valPtr, int32_t bIsContainer, const void* defPtr, void* parent, int32_t portFlags, void* exportRoot);
typedef void*     (*Fn_GetNamedSession)(void* sessions, uint64_t sessionName);
typedef void*     (*Fn_GetSessionSettings)(void* sessions, uint64_t sessionName);
typedef uint8_t   (*Fn_UidEquals)(const void* a, const void* b);
typedef uint32_t  (*Fn_UidGetHash)(const void* uid);
typedef void*     (*Fn_CopySessionSettings)(void* dst, const void* src);
typedef void      (*Fn_SetIntSetting)(void* settings, uint64_t keyFName, const int32_t* val, uint8_t advType);
typedef void      (*Fn_SetStrSetting)(void* settings, uint64_t keyFName, const UEFString* val, uint8_t advType);
typedef uint8_t   (*Fn_UpdateSession)(void* sessions, uint64_t sessionName, void* settings, uint8_t bRefresh);
typedef void      (*Fn_ReleaseSharedRef)(void* refCtrl);
typedef void      (*Fn_FMemoryFree)(void* ptr);
typedef void*     (*Fn_OperatorNew)(size_t size);
typedef void      (*Fn_DestroyMap)(void* mapPtr);
typedef void      (*Fn_DestroySessionInternal)(void* sub);
typedef SharedPtr*(*Fn_GetIdentityInterface)(void* eos, SharedPtr* outPtr);
typedef SharedPtr*(*Fn_GetUniquePlayerId)(void* identity, SharedPtr* outPtr, int32_t localUserNum);
typedef void      (*Fn_QuerySetBool)(void* querySettings, uint64_t keyFName, const uint8_t* val, uint8_t cmpOp);
typedef void      (*Fn_QuerySetStr)(void* querySettings, uint64_t keyFName, const void* valFStr, uint8_t cmpOp);
typedef void      (*Fn_QuerySetInt)(void* querySettings, uint64_t keyFName, const int32_t* val, uint8_t cmpOp);
typedef uint8_t   (*Fn_FindSessions)(void* sessions, const void* searchingPlayerNetId, SharedPtr* searchSettingsRef);
typedef int32_t   (*Fn_SettingsGetInt)(const void* sessionSettings, uint64_t keyFName, int32_t defaultVal);
typedef int       (*Fn_OpusEncoderCtl)(void* opusEnc, int request, int value);
typedef int       (*Fn_OpusEncode)(void* opusEnc, const int16_t* pcm, int frameSize, uint8_t* outBuf, int maxDataBytes);
typedef void      (*Fn_SendVoice)(void* voiceSub, int32_t capturedBytes);
typedef void      (*Fn_ReportVoiceNoise)(void* voiceSub, float amp);
typedef float     (*Fn_GetVoiceAmp)(void* voiceCap);
typedef uint32_t  (*Fn_GetCaptureState)(void* voiceCap, uint32_t* outBytesAvail);
typedef void*     (*Fn_GetVoiceWorld)(void* voiceSub);
typedef void      (*Fn_RefreshVoiceHud)(void* voiceSub);
typedef short     (WINAPI *Fn_GetAsyncKeyState)(int vKey);
typedef HWND      (WINAPI *Fn_GetForegroundWindow)(void);
typedef DWORD     (WINAPI *Fn_GetWindowThreadProcessId)(HWND hWnd, LPDWORD lpdwProcessId);

static int                       g_ScanState = 0; /* 0=not scanned, 1=ok, -1=failed */
static int                       g_MapSyncReady = 0;
static int                       g_AntiGhostReady = 0;
static int                       g_AutoLeaveGuardReady = 0;
static int                       g_CustomExportFixReady = 0;
static int                       g_NetCompatReady = 0;
static int                       g_AllLobbiesReady = 0;
static int                       g_VoiceQualityReady = 0;
static int                       g_VoiceFilterReady = 0;
static int                       g_BaseTimeoutReady = 0;
static int                       g_BaseTimeoutPatched = 0;
static volatile int32_t          g_BaseTimeoutSec = 60;
static uint8_t*                  g_BaseTimeoutSiteAddr = NULL;
static uint8_t                   g_BaseTimeoutOrigBytes[30];
static volatile int32_t          g_VoiceQualityMode = 0;
static volatile int32_t          g_VoiceNoiseGate = 0;      /* 0=OFF, 1=Light, 2=Medium(default), 3=Strong */
static volatile int32_t          g_VoicePttMode = 0;        /* 0=Open Mic, 1=V-Key Push-to-Talk (Transceiver/T auto-opens!) */
static volatile int32_t          g_TransceiverActive = 0;
static volatile int32_t          g_LastVoiceGateOpen = 0;
static volatile DWORD            g_LastGateOpenTickMs = 0;
static DWORD                     g_GateHoldUntilMs = 0;
static DWORD                     g_PttHoldUntilMs = 0;
static float                     g_GateGain = 0.0f;
static float                     g_HpfPrevX = 0.0f;
static float                     g_HpfPrevY = 0.0f;
static int                       g_OpusCtlPatched = 0;
static int                       g_VoiceFilterPatched = 0;
static uint8_t*                  g_OpusCtlBlockAddr = NULL;
static uint8_t                   g_OpusCtlOrigBytes[74];
static Fn_OpusEncoderCtl         g_FnOpusEncoderCtl = NULL;
static uint8_t*                  g_VoiceRateInitPtr = NULL;
static int32_t*                  g_VoiceRateValPtr = NULL;
static uint8_t*                  g_OpusEncodeSiteAddr = NULL;
static uint8_t                   g_OpusEncodeOrigBytes[29];
static Fn_OpusEncode             g_FnOpusEncode = NULL;
static uint8_t*                  g_OpusEncodeStub = NULL;
static uint8_t*                  g_VoiceTickSiteAddr = NULL;
static uint8_t                   g_VoiceTickOrigBytes[32];
static uint8_t*                  g_VoicePreCapSiteAddr = NULL;
static uint8_t                   g_VoicePreCapOrigBytes[32];
static Fn_SendVoice              g_FnSendVoice = NULL;
static Fn_ReportVoiceNoise       g_FnReportVoiceNoise = NULL;
static Fn_GetVoiceWorld          g_FnGetVoiceWorld = NULL;
static Fn_RefreshVoiceHud        g_FnRefreshVoiceHud = NULL;
static uint32_t                  g_OffTransceiver = 0x249;
static uint32_t                  g_OffLocalTalking = 0;
static uint32_t                  g_OffLocalTalkTime = 0;
static uint32_t                  g_OffWorldTimeSec = 0;
static volatile int32_t          g_PttIconForced = 0;
static Fn_GetAsyncKeyState       g_FnGetAsyncKeyState = NULL;
static Fn_GetForegroundWindow    g_FnGetForegroundWindow = NULL;
static Fn_GetWindowThreadProcessId g_FnGetWindowThreadProcessId = NULL;
static Fn_OperatorNew            g_FnOperatorNew = NULL;
static void*                     g_SearchRefCtrlVtbl = NULL;
static void*                     g_SearchVtbl = NULL;
static void*                     g_QuerySettingsVtbl = NULL;
static Fn_QuerySetBool           g_FnQuerySetBool = NULL;
static Fn_QuerySetStr            g_FnQuerySetStr = NULL;
static Fn_QuerySetInt            g_FnQuerySetInt = NULL;
static Fn_SettingsGetInt         g_FnSettingsGetInt = NULL;
static uint64_t*                 g_BucketIdFNamePtr = NULL;
static void*                     g_BucketIdValPtr = NULL;
static uint64_t*                 g_SC2PublicFNamePtr = NULL;
static SharedPtr                 g_AllSearch = { NULL, NULL };
static SharedPtr                 g_AllSearchSess = { NULL, NULL };
static DWORD                     g_AllSearchStartTick = 0;
static uint32_t                  g_OffEosCurSearch = 0;       /* FOnlineSessionEOS::CurrentSessionSearch (0x2b8) */
static uint32_t                  g_OffEosPendingNum = 0;      /* FOnlineSessionEOS::PendingSearchResults.ArrayNum (0x2e0) */
static void**                    g_NetCompatDelegatePtr = NULL;   /* &FNetworkVersion::IsNetworkCompatibleOverride.DelegateInstance */
static uint32_t*                 g_NetCompatDelegateSize = NULL;  /* &FNetworkVersion::IsNetworkCompatibleOverride.DelegateSize */
static void*                     g_OrigNetCompatPtr = NULL;
static uint32_t                  g_OrigNetCompatSize = 0;
static int                       g_NetCompatOrigSaved = 0;
static volatile int32_t          g_AllowVersionMismatch = 0;
static volatile int32_t          g_VerMismatchPending = 0;
static volatile int32_t          g_VerMismatchTotal = 0;
static volatile uint32_t         g_VerMismatchLocal = 0;
static volatile uint32_t         g_VerMismatchRemote = 0;
static uint8_t*                  g_MaxPlayersImmAddr = NULL;
static uint8_t*                  g_HostMigDefaultImmAddr = NULL;
static uint8_t*                  g_AutoLeaveCmpImmAddr = NULL; /* legacy cmp eax, 1 -> 0x80 */
static uint8_t*                  g_HadGuestJoinImmAddr = NULL; /* new mov byte ptr [r+off], 1 -> 0 */
static uint8_t*                  g_CustomExportPatch1 = NULL;  /* SC2_BroadcastLoadLevelStream BaseWait ExportText DefaultValue=NULL -> r8 */
static uint8_t*                  g_CustomExportPatch2 = NULL;  /* SC2_BroadcastLoadLevelStream Guest Broadcast ExportText DefaultValue=NULL -> r8 */
static uint8_t                   g_CustomExportOrig1[5] = { 0x48, 0x89, 0x54, 0x24, 0x20 };
static uint8_t                   g_CustomExportOrig2[5] = { 0x48, 0x89, 0x5c, 0x24, 0x20 };
static uint32_t                  g_OffHadGuestJoin = 0;        /* runtime-discovered SC2SessionSubsystem::bHadGuestJoin offset (0x288 / 0x198) */
static uint32_t                  g_OffRoomGameStarted = 0;     /* runtime-discovered SC2SessionSubsystem::bRoomGameStarted offset (0x289 / bHadGuestJoin + 1) */
static uint32_t                  g_OffLeaveMatch = 0;          /* runtime-discovered SC2SessionSubsystem::bLeaveMatch offset (bHadGuestJoin + 2) */
static uint64_t*                 g_SC2RoomNameFNamePtr = NULL;
static uint64_t*                 g_SC2StartedFNamePtr = NULL;
static uint64_t*                 g_SC2ClosedFNamePtr = NULL;
static Fn_GetGameInstance        g_FnGetGI = NULL;
static Fn_GetEOSSubsystem        g_FnGetEOS = NULL;
static Fn_ReleaseSharedRef       g_FnReleaseRef = NULL;
static Fn_FNameFromEName         g_FnFName = NULL;
static Fn_FNameFromWStr          g_FnFNameWStr = NULL;
static Fn_FindPropertyByName     g_FnFindProp = NULL;
static Fn_GetMapSeedSubsystem    g_FnGetMapSeedSub = NULL;
static Fn_CopySessionSettings    g_FnCopySet = NULL;
static Fn_SetIntSetting          g_FnSetInt = NULL;
static Fn_SetStrSetting          g_FnSetStr = NULL;
static Fn_FMemoryFree            g_FnFree = NULL;
static Fn_DestroyMap             g_FnDestroyMap1 = NULL;
static Fn_DestroyMap             g_FnDestroyMap2 = NULL;
static Fn_DestroySessionInternal g_FnDestroySession = NULL;

static uint8_t* ResolveRel32(const uint8_t* insAddr, size_t insLen) {
    int32_t disp = 0;
    memcpy(&disp, insAddr + insLen - 4, 4);
    return (uint8_t*)(insAddr + insLen + (intptr_t)disp);
}

static int FindTextSection(uint8_t** outStart, size_t* outSize) {
    HMODULE hExe = GetModuleHandleA(NULL);
    if (!hExe) return 0;
    uint8_t* base = (uint8_t*)hExe;
    IMAGE_DOS_HEADER* dos = (IMAGE_DOS_HEADER*)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return 0;
    IMAGE_NT_HEADERS64* nt = (IMAGE_NT_HEADERS64*)(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE) return 0;
    IMAGE_SECTION_HEADER* sec = IMAGE_FIRST_SECTION(nt);
    for (WORD i = 0; i < nt->FileHeader.NumberOfSections; ++i) {
        if (memcmp(sec[i].Name, ".text", 5) == 0 && sec[i].Misc.VirtualSize > 0x10000) {
            *outStart = base + sec[i].VirtualAddress;
            *outSize  = (size_t)sec[i].Misc.VirtualSize;
            return 1;
        }
    }
    return 0;
}

static int ScanSC2Binary(void) {
    if (g_ScanState != 0) return g_ScanState > 0;

    uint8_t* textStart = NULL;
    size_t   textSize  = 0;
    if (!FindTextSection(&textStart, &textSize)) {
        g_ScanState = -1;
        return 0;
    }

    const uint8_t* textEnd = textStart + textSize;

    /* 1. Scan CreateLobbyInternal NumPublicConnections + SC2_ROOMNAME FName & FOnlineSessionSettings::Set(FString):
     *    Stack-displacement-independent (survives MSVC frame shifts across Steam patches!):
     *    +0x00: 41 b1 03 c7 45 [disp8] [imm8] 00 00 00 48 8d 4d [disp8] c7 45 [disp8] 01 01 00 00
     *    +0x24: 48 8b 15 [rel32]  -> &g_SC2_ROOMNAME_FName
     *    +0x36: e8 [rel32]        -> FOnlineSessionSettings::Set(FName, const FString&, uint8) */
    const uint8_t* cur = textStart;
    while (cur + 0x40 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x41, (size_t)(textEnd - cur - 0x40));
        if (!hit) break;
        if (hit[1] == 0xb1 && hit[2] == 0x03 && hit[3] == 0xc7 && hit[4] == 0x45 &&
            hit[7] == 0x00 && hit[8] == 0x00 && hit[9] == 0x00 &&
            hit[10] == 0x48 && hit[11] == 0x8d && hit[12] == 0x4d &&
            hit[14] == 0xc7 && hit[15] == 0x45 &&
            hit[17] == 0x01 && hit[18] == 0x01 && hit[19] == 0x00 && hit[20] == 0x00) {
            g_MaxPlayersImmAddr = (uint8_t*)(hit + 6);
            if (hit[0x24] == 0x48 && hit[0x25] == 0x8b && hit[0x26] == 0x15 && hit[0x36] == 0xe8) {
                g_SC2RoomNameFNamePtr = (uint64_t*)ResolveRel32(hit + 0x24, 7);
                g_FnSetStr            = (Fn_SetStrSetting)ResolveRel32(hit + 0x36, 5);
            }
            break;
        }
        cur = hit + 1;
    }

    /* 2. Scan DestroySessionInternal (checks mov byte ptr [rcx + 0x122], r14b) & extract GetGI/GetEOS/ReleaseRef/FName! */
    static const uint8_t p3Sig[29] = {
        0x40,0x55,0x53,0x56,0x57,0x41,0x56,0x41,0x57,0x48,0x8b,0xec,0x48,0x83,0xec,0x58,
        0x45,0x33,0xf6,0x48,0x8b,0xf9,0x44,0x88,0xb1,0x22,0x01,0x00,0x00
    };
    cur = textStart;
    while (cur + 0x90 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x40, (size_t)(textEnd - cur - 0x90));
        if (!hit) break;
        if (memcmp(hit, p3Sig, sizeof(p3Sig)) == 0) {
            g_FnDestroySession = (Fn_DestroySessionInternal)hit;
            if (hit[0x1d] == 0xe8 && hit[0x25] == 0xe8 && hit[0x56] == 0xe8 && hit[0x74] == 0xe8) {
                g_FnGetGI      = (Fn_GetGameInstance) ResolveRel32(hit + 0x1d, 5);
                g_FnGetEOS     = (Fn_GetEOSSubsystem) ResolveRel32(hit + 0x25, 5);
                g_FnReleaseRef = (Fn_ReleaseSharedRef)ResolveRel32(hit + 0x56, 5);
                g_FnFName      = (Fn_FNameFromEName)  ResolveRel32(hit + 0x74, 5);
            }
            break;
        }
        cur = hit + 1;
    }

    /* 3. Scan SC2_StartRoomGame update block (CopySet, &g_SC2_STARTED, SetInt, Free, DestroyMap1, DestroyMap2):
     *    Primary (patch-resilient, frame-independent):
     *    +0x00: ba 1f 01 00 00 48 8b 98 80 03 00 00 e8 [rel32]
     *    +0x35: e8 [rel32] CopySessionSettings
     *    +0x3a: 48 8b 15 [rel32] &g_SC2_STARTED
     *    +0x49: c7 44 24 [disp8] 01 00 00 00
     *    +0x55: e8 [rel32] SetInt
     *    +0x9a: e8 [rel32] FMemory::Free
     *    +0xa3: e8 [rel32] DestroyMap1
     *    +0xbd: e8 [rel32] DestroyMap2 */
    static const uint8_t p2bHead[13] = {
        0xba,0x1f,0x01,0x00,0x00,0x48,0x8b,0x98,0x80,0x03,0x00,0x00,0xe8
    };
    cur = textStart;
    while (cur + 0xd0 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0xba, (size_t)(textEnd - cur - 0xd0));
        if (!hit) break;
        if (memcmp(hit, p2bHead, sizeof(p2bHead)) == 0 &&
            hit[0x35] == 0xe8 &&
            hit[0x3a] == 0x48 && hit[0x3b] == 0x8b && hit[0x3c] == 0x15 &&
            hit[0x49] == 0xc7 && hit[0x4a] == 0x44 && hit[0x4b] == 0x24 &&
            hit[0x4d] == 0x01 && hit[0x4e] == 0x00 && hit[0x4f] == 0x00 && hit[0x50] == 0x00 &&
            hit[0x55] == 0xe8 && hit[0x9a] == 0xe8 && hit[0xa3] == 0xe8 && hit[0xbd] == 0xe8) {
            if (!g_FnFName) g_FnFName = (Fn_FNameFromEName)ResolveRel32(hit + 0x0c, 5);
            g_FnCopySet          = (Fn_CopySessionSettings)ResolveRel32(hit + 0x35, 5);
            g_SC2StartedFNamePtr = (uint64_t*)             ResolveRel32(hit + 0x3a, 7);
            g_FnSetInt           = (Fn_SetIntSetting)      ResolveRel32(hit + 0x55, 5);
            g_FnFree             = (Fn_FMemoryFree)        ResolveRel32(hit + 0x9a, 5);
            g_FnDestroyMap1      = (Fn_DestroyMap)         ResolveRel32(hit + 0xa3, 5);
            g_FnDestroyMap2      = (Fn_DestroyMap)         ResolveRel32(hit + 0xbd, 5);
            /* Scan immediately after UpdateSession cleanup for `mov byte ptr [reg + disp32], 1` (bRoomGameStarted = 0x289) */
            for (int k = 0xc2; k <= 0xec && (hit + k + 7) < textEnd; ++k) {
                if (hit[k] == 0xc6 && (hit[k + 1] & 0xf8) == 0x80 && hit[k + 6] == 0x01) {
                    uint32_t offVal = 0;
                    memcpy(&offVal, hit + k + 2, 4);
                    if (offVal >= 0x100 && offVal <= 0x400) {
                        g_OffRoomGameStarted = offVal;
                        break;
                    }
                }
            }
            break;
        }
        cur = hit + 1;
    }

    /* 3b. Legacy fallback for pre-patch SC2_StartRoomGame layout */
    if (!g_FnCopySet || !g_SC2StartedFNamePtr || !g_FnSetInt || !g_FnFree || !g_FnDestroyMap1 || !g_FnDestroyMap2) {
        static const uint8_t p2Head[16] = {
            0x48,0x89,0x6c,0x24,0x18,0x56,0x57,0x41,0x56,0x48,0x81,0xec,0x30,0x01,0x00,0x00
        };
        static const uint8_t p2EName[5] = { 0xba,0x1f,0x01,0x00,0x00 };
        cur = textStart;
        while (cur + 0x190 < textEnd) {
            const uint8_t* hit = (const uint8_t*)memchr(cur, 0x48, (size_t)(textEnd - cur - 0x190));
            if (!hit) break;
            if (memcmp(hit, p2Head, sizeof(p2Head)) == 0 &&
                hit[0x27] == 0xe8 && hit[0x2f] == 0xe8 && hit[0x69] == 0xe8 &&
                memcmp(hit + 0x97, p2EName, sizeof(p2EName)) == 0 &&
                hit[0xa3] == 0xe8 && hit[0xcd] == 0xe8 &&
                hit[0xd2] == 0x48 && hit[0xd3] == 0x8b && hit[0xd4] == 0x15 &&
                hit[0xee] == 0xe8 && hit[0x13c] == 0xe8 && hit[0x149] == 0xe8 && hit[0x16c] == 0xe8) {
                g_FnGetGI            = (Fn_GetGameInstance)    ResolveRel32(hit + 0x27,  5);
                g_FnGetEOS           = (Fn_GetEOSSubsystem)    ResolveRel32(hit + 0x2f,  5);
                g_FnReleaseRef       = (Fn_ReleaseSharedRef)   ResolveRel32(hit + 0x69,  5);
                g_FnFName            = (Fn_FNameFromEName)     ResolveRel32(hit + 0xa3,  5);
                g_FnCopySet          = (Fn_CopySessionSettings)ResolveRel32(hit + 0xcd,  5);
                g_SC2StartedFNamePtr = (uint64_t*)             ResolveRel32(hit + 0xd2,  7);
                g_FnSetInt           = (Fn_SetIntSetting)      ResolveRel32(hit + 0xee,  5);
                g_FnFree             = (Fn_FMemoryFree)        ResolveRel32(hit + 0x13c, 5);
                g_FnDestroyMap1      = (Fn_DestroyMap)         ResolveRel32(hit + 0x149, 5);
                g_FnDestroyMap2      = (Fn_DestroyMap)         ResolveRel32(hit + 0x16c, 5);
                break;
            }
            cur = hit + 1;
        }
    }

    /* 4. Scan SC2_BroadcastLoadLevelStream -> GetSC2NetSubsystem(UGameInstance*)
     *    Register-allocation-independent (survives MSVC regalloc changes across Steam patches!):
     *    +0x00: 48 8b [modrm] 28 02 00 00 48 85 c9 74 [rel8] e8 [rel32]
     *    +0x11: 48 85 c0 74 [rel8] 39 [modrm] 24 60 ... 0f 95 c1 ... 88 48 30 */
    cur = textStart;
    while (cur + 0x38 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x48, (size_t)(textEnd - cur - 0x38));
        if (!hit) break;
        if (hit[1] == 0x8b &&
            hit[3] == 0x28 && hit[4] == 0x02 && hit[5] == 0x00 && hit[6] == 0x00 &&
            hit[7] == 0x48 && hit[8] == 0x85 && hit[9] == 0xc9 && hit[10] == 0x74 &&
            hit[12] == 0xe8 &&
            hit[17] == 0x48 && hit[18] == 0x85 && hit[19] == 0xc0 && hit[20] == 0x74 &&
            hit[22] == 0x39 && hit[24] == 0x24 && hit[25] == 0x60) {
            int foundStore = 0;
            for (int k = 26; k <= 34; ++k) {
                if (hit[k] == 0x0f && hit[k + 1] == 0x95 && hit[k + 2] == 0xc1) {
                    for (int m = k + 3; m <= k + 8; ++m) {
                        if (hit[m] == 0x88 && hit[m + 1] == 0x48 && hit[m + 2] == 0x30) {
                            foundStore = 1;
                            break;
                        }
                    }
                    if (foundStore) break;
                }
            }
            if (foundStore) {
                g_FnGetMapSeedSub = (Fn_GetMapSeedSubsystem)ResolveRel32(hit + 12, 5);
                break;
            }
        }
        cur = hit + 1;
    }

    /* 5. Scan InvokeLoadLevelStream FindPropertyByName("Customgame") -> FName(wchar_t*) & UStruct::FindPropertyByName
     *    +0x00: 48 8d 15 [rel32]  (lea rdx, L"Customgame")
     *    +0x07: 48 8d 4d 00 e8 [rel32]  -> FName(const wchar_t*)
     *    +0x10: 49 8b cd 48 8b 10 e8 [rel32] -> UStruct::FindPropertyByName
     *    +0x1b: 48 8b d8 48 85 c0 */
    static const uint8_t p5Mid[5]   = { 0x48,0x8d,0x4d,0x00,0xe8 };
    static const uint8_t p5Call2[7] = { 0x49,0x8b,0xcd,0x48,0x8b,0x10,0xe8 };
    static const uint8_t p5Tail[6]  = { 0x48,0x8b,0xd8,0x48,0x85,0xc0 };
    cur = textStart + 7;
    while (cur + 0x20 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x48, (size_t)(textEnd - cur - 0x20));
        if (!hit) break;
        const uint8_t* base = hit - 7;
        if (memcmp(hit, p5Mid, sizeof(p5Mid)) == 0 &&
            base[0] == 0x48 && base[1] == 0x8d && base[2] == 0x15 &&
            memcmp(base + 0x10, p5Call2, sizeof(p5Call2)) == 0 &&
            memcmp(base + 0x1b, p5Tail, sizeof(p5Tail)) == 0) {
            g_FnFNameWStr = (Fn_FNameFromWStr)     ResolveRel32(base + 0x0b, 5);
            g_FnFindProp  = (Fn_FindPropertyByName)ResolveRel32(base + 0x16, 5);
            break;
        }
        cur = hit + 1;
    }

    /* 6. Scan FOnlineSessionEOS::CreateLobbySession default bEnableHostMigration ("HOSTMIGRATION") byte:
     *    +0x00: c6 44 24 30 [01|00]   mov byte ptr [rsp+0x30], 1
     *    +0x05: 48 8d 4c 24 40 e8 [rel32]
     *    +0x0f: 48 8d 4b 28 4c 8d 44 24 30 48 8b 10 e8 */
    static const uint8_t p6a[4]  = { 0xc6,0x44,0x24,0x30 };
    static const uint8_t p6b[6]  = { 0x48,0x8d,0x4c,0x24,0x40,0xe8 };
    static const uint8_t p6c[13] = { 0x48,0x8d,0x4b,0x28,0x4c,0x8d,0x44,0x24,0x30,0x48,0x8b,0x10,0xe8 };
    cur = textStart;
    while (cur + 0x24 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0xc6, (size_t)(textEnd - cur - 0x24));
        if (!hit) break;
        if (memcmp(hit, p6a, sizeof(p6a)) == 0 &&
            (hit[4] == 0x00 || hit[4] == 0x01) &&
            memcmp(hit + 5, p6b, sizeof(p6b)) == 0 &&
            memcmp(hit + 15, p6c, sizeof(p6c)) == 0) {
            g_HostMigDefaultImmAddr = (uint8_t*)(hit + 4);
            break;
        }
        cur = hit + 1;
    }

    /* 7. Scan SC2_LeaveLobby -> &g_SC2_CLOSED_FName:
     *    +0x00: 48 8d 4d b0 e8 [rel32]
     *    +0x09: 48 8b 15 [rel32] -> &g_SC2_CLOSED_FName
     *    +0x10: 4c 8d 44 24 30 41 b1 03 c7 44 24 30 01 00 00 00 48 8d 4d b0 e8 */
    static const uint8_t p7a[5]  = { 0x48,0x8d,0x4d,0xb0,0xe8 };
    static const uint8_t p7b[3]  = { 0x48,0x8b,0x15 };
    static const uint8_t p7c[21] = {
        0x4c,0x8d,0x44,0x24,0x30,0x41,0xb1,0x03,0xc7,0x44,0x24,0x30,
        0x01,0x00,0x00,0x00,0x48,0x8d,0x4d,0xb0,0xe8
    };
    cur = textStart;
    while (cur + 0x30 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x48, (size_t)(textEnd - cur - 0x30));
        if (!hit) break;
        if (memcmp(hit, p7a, sizeof(p7a)) == 0 &&
            memcmp(hit + 9, p7b, sizeof(p7b)) == 0 &&
            memcmp(hit + 16, p7c, sizeof(p7c)) == 0) {
            g_SC2ClosedFNamePtr = (uint64_t*)ResolveRel32(hit + 9, 7);
            break;
        }
        cur = hit + 1;
    }

    /* 8. Scan SC2SessionSubsystem bHadGuestJoin setter (memberCount > 1 -> mov byte ptr [sub+off], 1):
     *    Dynamically discovers bHadGuestJoin offset (0x288 on Steam patch / 0x198 on legacy) AND lets us
     *    prevent auto-leave with a single 1-byte immediate patch (0x01 -> 0x00) without touching control flow!
     *    8b [80..87] b8 00 00 00  2b [80..87] e4 00 00 00  [0..10B]  83 f8 01 7e [rel8]  [41?] c6 [80..87] [disp32] [00|01] */
    cur = textStart;
    while (cur + 0x30 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x8b, (size_t)(textEnd - cur - 0x30));
        if (!hit) break;
        if (hit[1] >= 0x80 && hit[1] <= 0x87 &&
            hit[2] == 0xb8 && hit[3] == 0x00 && hit[4] == 0x00 && hit[5] == 0x00 &&
            hit[6] == 0x2b && hit[7] >= 0x80 && hit[7] <= 0x87 &&
            hit[8] == 0xe4 && hit[9] == 0x00 && hit[10] == 0x00 && hit[11] == 0x00) {
            for (int k = 12; k <= 22; ++k) {
                if (hit[k] == 0x83 && hit[k + 1] == 0xf8 && hit[k + 2] == 0x01 && hit[k + 3] == 0x7e) {
                    int m = k + 5;
                    if (hit[m] == 0x41) m++;
                    if (hit[m] == 0xc6 && hit[m + 1] >= 0x80 && hit[m + 1] <= 0x87 &&
                        (hit[m + 6] == 0x00 || hit[m + 6] == 0x01)) {
                        uint32_t disp = 0;
                        memcpy(&disp, hit + m + 2, 4);
                        if (disp >= 0x100 && disp <= 0x600) {
                            g_HadGuestJoinImmAddr = (uint8_t*)(hit + m + 6);
                            g_OffHadGuestJoin     = disp;
                            g_OffLeaveMatch       = disp + 2;
                            break;
                        }
                    }
                }
            }
            if (g_HadGuestJoinImmAddr) break;
        }
        cur = hit + 1;
    }

    /* 8b. Legacy fallback for pre-patch OnSessionParticipantLeft (memberCount <= 1 cmp imm) */
    if (!g_HadGuestJoinImmAddr) {
        static const uint8_t p8a[9]  = { 0x44,0x38,0xaf,0x24,0x01,0x00,0x00,0x0f,0x84 };
        static const uint8_t p8b[9]  = { 0x44,0x38,0xae,0x98,0x01,0x00,0x00,0x0f,0x84 };
        static const uint8_t p8c[14] = {
            0x8b,0x87,0xb8,0x00,0x00,0x00,0x2b,0x87,0xe4,0x00,0x00,0x00,0x83,0xf8
        };
        cur = textStart;
        while (cur + 0x30 < textEnd) {
            const uint8_t* hit = (const uint8_t*)memchr(cur, 0x44, (size_t)(textEnd - cur - 0x30));
            if (!hit) break;
            if (memcmp(hit, p8a, sizeof(p8a)) == 0 &&
                memcmp(hit + 0x0d, p8b, sizeof(p8b)) == 0 &&
                memcmp(hit + 0x1a, p8c, sizeof(p8c)) == 0 &&
                (hit[0x28] == 0x01 || hit[0x28] == 0x80) &&
                hit[0x29] == 0x0f && hit[0x2a] == 0x8f) {
                g_AutoLeaveCmpImmAddr = (uint8_t*)(hit + 0x28);
                g_OffHadGuestJoin     = 0x198;
                g_OffLeaveMatch       = 0x19a;
                break;
            }
            cur = hit + 1;
        }
    }

    /* 9. Scan BOTH FStructProperty::ExportText_Internal callsites inside SC2_BroadcastLoadLevelStream!
     *    Vanilla passes DefaultValue=NULL (mov [rsp+0x20], rdx/rbx), causing FProperty::ExportText_Direct to call
     *    Identical(val, NULL) and OMIT all 0/false/default fields (6x6 MapAreaSize=0, SpawnGimick_*=false, Rain=0,
     *    TrapHole=0, Dificuly=0, 0.0 distances, etc.) on BOTH BaseWait Commit (Host!) and Guest Broadcast!
     *    Replacing those 5 bytes with `4c 89 44 24 20` (`mov [rsp+0x20], r8`, passing DefaultValue = PropertyValue)
     *    hits FProperty::ExportText_Direct's `PropertyValue == DefaultValue` fast-path -> 100% zero-omission export!
     *
     *    Site 1 (BaseWait deferral, zero-register-independent across MSVC builds):
     *      +0x00: 4c 8b 45 ??  4d 85 c0  74 ??  48 8b 01  45 33 c9
     *      +0x0f: 48 89 [rm] 24 38  89 [rm] 24 30  48 89 [rm] 24 28  [48 89 [rm] 24 20 | 4c 89 44 24 20]
     *      +0x22: 48 8d 54 24 ??  ff 90 e0 00 00 00 */
    cur = textStart;
    while (cur + 0x30 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x4c, (size_t)(textEnd - cur - 0x30));
        if (!hit) break;
        uint8_t zrm = hit[17];
        if (hit[1] == 0x8b && hit[2] == 0x45 &&
            hit[4] == 0x4d && hit[5] == 0x85 && hit[6] == 0xc0 &&
            hit[7] == 0x74 &&
            hit[9] == 0x48 && hit[10] == 0x8b && hit[11] == 0x01 &&
            hit[12] == 0x45 && hit[13] == 0x33 && hit[14] == 0xc9 &&
            hit[15] == 0x48 && hit[16] == 0x89 && ((zrm & 0xc7) == 0x44) && hit[18] == 0x24 && hit[19] == 0x38 &&
            hit[20] == 0x89 && hit[21] == zrm && hit[22] == 0x24 && hit[23] == 0x30 &&
            hit[24] == 0x48 && hit[25] == 0x89 && hit[26] == zrm && hit[27] == 0x24 && hit[28] == 0x28 &&
            ((hit[29] == 0x48 && hit[30] == 0x89 && hit[31] == zrm && hit[32] == 0x24 && hit[33] == 0x20) ||
             (hit[29] == 0x4c && hit[30] == 0x89 && hit[31] == 0x44 && hit[32] == 0x24 && hit[33] == 0x20)) &&
            hit[34] == 0x48 && hit[35] == 0x8d && hit[36] == 0x54 && hit[37] == 0x24 &&
            hit[39] == 0xff && hit[40] == 0x90 && hit[41] == 0xe0 && hit[42] == 0x00 && hit[43] == 0x00 && hit[44] == 0x00) {
            g_CustomExportPatch1 = (uint8_t*)(hit + 29);
            if (!(hit[29] == 0x4c && hit[30] == 0x89 && hit[31] == 0x44)) {
                memcpy(g_CustomExportOrig1, hit + 29, 5);
            }
            break;
        }
        cur = hit + 1;
    }

    /*    Site 2 (Broadcast to remote Guests, zero-register-independent: handles rbx/rsi/rdi/rdx across Steam updates!):
     *      +0x00: 48 8b 55 ??  48 85 d2  74 ??  49 8b 02  4c 8b c2
     *      +0x0f: 48 89 [rm] 24 38  48 8d 55 ??  89 [rm] 24 30  45 33 c9
     *      +0x1f: 48 89 [rm] 24 28  49 8b ca  [48 89 [rm] 24 20 | 4c 89 44 24 20]  ff 90 e0 00 00 00 */
    cur = textStart;
    while (cur + 0x34 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x48, (size_t)(textEnd - cur - 0x34));
        if (!hit) break;
        uint8_t zrm = hit[17];
        if (hit[1] == 0x8b && hit[2] == 0x55 &&
            hit[4] == 0x48 && hit[5] == 0x85 && hit[6] == 0xd2 &&
            hit[7] == 0x74 &&
            hit[9] == 0x49 && hit[10] == 0x8b && hit[11] == 0x02 &&
            hit[12] == 0x4c && hit[13] == 0x8b && hit[14] == 0xc2 &&
            hit[15] == 0x48 && hit[16] == 0x89 && ((zrm & 0xc7) == 0x44) && hit[18] == 0x24 && hit[19] == 0x38 &&
            hit[20] == 0x48 && hit[21] == 0x8d && hit[22] == 0x55 &&
            hit[24] == 0x89 && hit[25] == zrm && hit[26] == 0x24 && hit[27] == 0x30 &&
            hit[28] == 0x45 && hit[29] == 0x33 && hit[30] == 0xc9 &&
            hit[31] == 0x48 && hit[32] == 0x89 && hit[33] == zrm && hit[34] == 0x24 && hit[35] == 0x28 &&
            hit[36] == 0x49 && hit[37] == 0x8b && hit[38] == 0xca &&
            ((hit[39] == 0x48 && hit[40] == 0x89 && hit[41] == zrm && hit[42] == 0x24 && hit[43] == 0x20) ||
             (hit[39] == 0x4c && hit[40] == 0x89 && hit[41] == 0x44 && hit[42] == 0x24 && hit[43] == 0x20)) &&
            hit[44] == 0xff && hit[45] == 0x90 && hit[46] == 0xe0 && hit[47] == 0x00 && hit[48] == 0x00 && hit[49] == 0x00) {
            g_CustomExportPatch2 = (uint8_t*)(hit + 39);
            if (!(hit[39] == 0x4c && hit[40] == 0x89 && hit[41] == 0x44)) {
                memcpy(g_CustomExportOrig2, hit + 39, 5);
            }
            break;
        }
        cur = hit + 1;
    }

    /* 10. Scan FNetworkVersion::IsNetworkCompatible to locate UE5's official IsNetworkCompatibleOverride delegate:
     *    +0x00: 48 89 5c 24 08 57 48 83 ec 20  83 3d [rel32] 00  8b da 8b f9 74 3c
     *    +0x17: 48 8b 0d [rel32]  -> &IsNetworkCompatibleOverride.DelegateInstance
     *    +0x1e: 48 85 c9 74 30 48 8b 01 ff 50 30 84 c0 74 26
     *    +0x32: 39 0d [rel32]     -> &IsNetworkCompatibleOverride.DelegateSize (+8 from DelegateInstance)
     *    +0x4f: 48 ff 60 48 3b fb */
    cur = textStart;
    while (cur + 0x64 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x48, (size_t)(textEnd - cur - 0x64));
        if (!hit) break;
        if (hit[1] == 0x89 && hit[2] == 0x5c && hit[3] == 0x24 && hit[4] == 0x08 &&
            hit[5] == 0x57 && hit[6] == 0x48 && hit[7] == 0x83 && hit[8] == 0xec && hit[9] == 0x20 &&
            hit[0x0a] == 0x83 && hit[0x0b] == 0x3d && hit[0x10] == 0x00 &&
            hit[0x11] == 0x8b && hit[0x12] == 0xda && hit[0x13] == 0x8b && hit[0x14] == 0xf9 && hit[0x15] == 0x74 &&
            hit[0x17] == 0x48 && hit[0x18] == 0x8b && hit[0x19] == 0x0d &&
            hit[0x1e] == 0x48 && hit[0x1f] == 0x85 && hit[0x20] == 0xc9 && hit[0x21] == 0x74 &&
            hit[0x23] == 0x48 && hit[0x24] == 0x8b && hit[0x25] == 0x01 &&
            hit[0x26] == 0xff && hit[0x27] == 0x50 && hit[0x28] == 0x30 &&
            hit[0x29] == 0x84 && hit[0x2a] == 0xc0 && hit[0x2b] == 0x74 &&
            hit[0x32] == 0x39 && hit[0x33] == 0x0d &&
            hit[0x4f] == 0x48 && hit[0x50] == 0xff && hit[0x51] == 0x60 && hit[0x52] == 0x48 &&
            hit[0x53] == 0x3b && hit[0x54] == 0xfb) {
            void**    ptrAddr = (void**)ResolveRel32(hit + 0x17, 7);
            uint32_t* szAddr  = (uint32_t*)ResolveRel32(hit + 0x32, 6);
            if ((uint8_t*)szAddr == (uint8_t*)ptrAddr + 8) {
                g_NetCompatDelegatePtr  = ptrAddr;
                g_NetCompatDelegateSize = szAddr;
                g_NetCompatReady        = 1;
                break;
            }
        }
        cur = hit + 1;
    }

    /* 11a. Scan SC2SessionSubsystem::FindLobbiesInternal for independent read-only All-Lobbies EOS query:
     *    Anchor: b9 98 00 00 00 (mov ecx, 0x98) -> call operator new -> vtables -> MaxSearchResults=0x32 -> QuerySettings.Set(...) */
    cur = textStart;
    while (cur + 0x200 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0xb9, (size_t)(textEnd - cur - 0x200));
        if (!hit) break;
        if (hit[1] == 0x98 && hit[2] == 0x00 && hit[3] == 0x00 && hit[4] == 0x00) {
            /* Locate `e8 [rel32] 48 85 c0 0f 84` within +5..+24 */
            const uint8_t* callNew = NULL;
            for (size_t k = 5; k <= 20; ++k) {
                if (hit[k] == 0xe8 && hit[k + 5] == 0x48 && hit[k + 6] == 0x85 && hit[k + 7] == 0xc0 &&
                    hit[k + 8] == 0x0f && hit[k + 9] == 0x84) {
                    callNew = hit + k;
                    break;
                }
            }
            if (callNew) {
                const uint8_t* body = callNew + 14;
                if (body[0] == 0xc7 && body[1] == 0x40 && body[2] == 0x08 && body[3] == 0x01 &&
                    body[7] == 0x48 && body[8] == 0x8d && body[9] == 0x0d &&
                    body[14] == 0x48 && body[15] == 0x89 && body[16] == 0x08 &&
                    body[17] == 0x48 && body[18] == 0x8d && body[19] == 0x0d &&
                    body[24] == 0xc7 && body[25] == 0x40 && body[26] == 0x0c && body[27] == 0x01) {
                    void* fnNew       = (void*)ResolveRel32(callNew, 5);
                    void* vtblRefCtrl = (void*)ResolveRel32(body + 7, 7);
                    void* vtblSearch  = (void*)ResolveRel32(body + 17, 7);
                    void* vtblQuery   = NULL;
                    for (size_t k = 28; k <= 80; ++k) {
                        if (body[k] == 0x48 && body[k + 1] == 0x8d && body[k + 2] == 0x0d &&
                            body[k + 7] == 0x48 && body[k + 8] == 0x89 && body[k + 9] == 0x48 && body[k + 10] == 0x30) {
                            vtblQuery = (void*)ResolveRel32(body + k, 7);
                            break;
                        }
                    }
                    /* Find `c7 40 1c 32 00 00 00` (MaxSearchResults = 50) within +0x80..+0x160 */
                    const uint8_t* maxRes = NULL;
                    for (size_t k = 0x80; k <= 0x160; ++k) {
                        if (hit[k] == 0xc7 && hit[k + 1] == 0x40 && hit[k + 2] == 0x1c &&
                            hit[k + 3] == 0x32 && hit[k + 4] == 0x00 && hit[k + 5] == 0x00 && hit[k + 6] == 0x00) {
                            maxRes = hit + k;
                            break;
                        }
                    }
                    if (vtblQuery && maxRes) {
                        /* Verify `LOBBYSEARCH` wide literal right before maxRes */
                        int isLobbySearch = 0;
                        for (size_t back = 7; back <= 36; ++back) {
                            const uint8_t* p = maxRes - back;
                            if (p[0] == 0x48 && p[1] == 0x8d && p[2] == 0x15) {
                                const uint16_t* ws = (const uint16_t*)ResolveRel32(p, 7);
                                if (ws && ws[0] == 'L' && ws[1] == 'O' && ws[2] == 'B' && ws[3] == 'B' &&
                                    ws[4] == 'Y' && ws[5] == 'S' && ws[6] == 'E' && ws[7] == 'A' &&
                                    ws[8] == 'R' && ws[9] == 'C' && ws[10] == 'H' && ws[11] == 0) {
                                    isLobbySearch = 1;
                                    break;
                                }
                            }
                        }
                        if (isLobbySearch) {
                            /* Extract exact QuerySettings.Set calls + BucketId + SC2_STARTED/CLOSED/PUBLIC globals */
                            const uint8_t* q = maxRes + 7;
                            const uint8_t* qEnd = maxRes + 0xc0;
                            void* calls[6] = { NULL, NULL, NULL, NULL, NULL, NULL };
                            int nCalls = 0;
                            void* bucketVal = NULL;
                            uint64_t* rdxGlobals[5] = { NULL, NULL, NULL, NULL, NULL };
                            int nRdx = 0;
                            while (q + 7 < qEnd && nCalls < 6) {
                                if (q[0] == 0x4c && q[1] == 0x8d && q[2] == 0x05 && !bucketVal) {
                                    bucketVal = (void*)ResolveRel32(q, 7);
                                    q += 7;
                                    continue;
                                }
                                if (q[0] == 0x48 && q[1] == 0x8b && q[2] == 0x15 && nRdx < 5) {
                                    rdxGlobals[nRdx++] = (uint64_t*)ResolveRel32(q, 7);
                                    q += 7;
                                    continue;
                                }
                                if (q[0] == 0xe8) {
                                    calls[nCalls++] = (void*)ResolveRel32(q, 5);
                                    q += 5;
                                    continue;
                                }
                                q += 1;
                            }
                            /* calls[0]=FNameFromWStr, [1]=SetBool, [2]=SetStr, [3]=SetInt(STARTED), [4]=SetInt(CLOSED), [5]=SetInt(PUBLIC) */
                            if (nCalls >= 5 && calls[3] == calls[4] && bucketVal && nRdx >= 4) {
                                g_FnOperatorNew     = (Fn_OperatorNew)fnNew;
                                g_SearchRefCtrlVtbl = vtblRefCtrl;
                                g_SearchVtbl        = vtblSearch;
                                g_QuerySettingsVtbl = vtblQuery;
                                g_FnQuerySetBool    = (Fn_QuerySetBool)calls[1];
                                g_FnQuerySetStr     = (Fn_QuerySetStr)calls[2];
                                g_FnQuerySetInt     = (Fn_QuerySetInt)calls[3];
                                g_BucketIdValPtr    = bucketVal;
                                g_BucketIdFNamePtr  = rdxGlobals[0];
                                if (!g_SC2StartedFNamePtr) g_SC2StartedFNamePtr = rdxGlobals[1];
                                if (!g_SC2ClosedFNamePtr)  g_SC2ClosedFNamePtr  = rdxGlobals[2];
                                g_SC2PublicFNamePtr = rdxGlobals[3];
                                break;
                            }
                        }
                    }
                }
            }
        }
        cur = hit + 1;
    }

    /* 11b. Scan SC2 SettingsGetInt helper (reads Int32/Int64/Double/Bool EOS lobby attributes safely):
     *    40 53 48 83 ec 20 41 8b d8 e8 [rel32] 4c 8b c8 48 85 c0 75 08 8b c3 48 83 c4 20 5b c3
     *    0f b6 08 83 e9 01 74 ?? 83 e9 02 74 ?? 83 e9 02 74 ?? 83 f9 04 75 */
    cur = textStart;
    while (cur + 0x40 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x40, (size_t)(textEnd - cur - 0x40));
        if (!hit) break;
        if (hit[1] == 0x53 && hit[2] == 0x48 && hit[3] == 0x83 && hit[4] == 0xec && hit[5] == 0x20 &&
            hit[6] == 0x41 && hit[7] == 0x8b && hit[8] == 0xd8 && hit[9] == 0xe8 &&
            hit[14] == 0x4c && hit[15] == 0x8b && hit[16] == 0xc8 &&
            hit[17] == 0x48 && hit[18] == 0x85 && hit[19] == 0xc0 && hit[20] == 0x75 && hit[21] == 0x08 &&
            hit[22] == 0x8b && hit[23] == 0xc3 && hit[24] == 0x48 && hit[25] == 0x83 && hit[26] == 0xc4 &&
            hit[27] == 0x20 && hit[28] == 0x5b && hit[29] == 0xc3 &&
            hit[30] == 0x0f && hit[31] == 0xb6 && hit[32] == 0x08 &&
            hit[33] == 0x83 && hit[34] == 0xe9 && hit[35] == 0x01 && hit[36] == 0x74 &&
            hit[38] == 0x83 && hit[39] == 0xe9 && hit[40] == 0x02 && hit[41] == 0x74 &&
            hit[43] == 0x83 && hit[44] == 0xe9 && hit[45] == 0x02 && hit[46] == 0x74 &&
            hit[48] == 0x83 && hit[49] == 0xf9 && hit[50] == 0x04 && hit[51] == 0x75) {
            g_FnSettingsGetInt = (Fn_SettingsGetInt)hit;
            break;
        }
        cur = hit + 1;
    }

    /* 11c. Scan FOnlineSessionEOS::OnFindComplete lambda for CurrentSessionSearch (0x2b8) & PendingSearchResults.Num() (0x2e0):
     *    48 8b 88 [disp32]  48 85 c9  0f 84 ?? ?? ?? ??  83 3a 00  0f 85 ?? ?? ?? ??  c7 41 18 02 00 00 00
     *    Followed within +0x80..+0x110 by: 41 8b 87 [pendNumOff]  4d 8d 87 [pendNumOff+4] */
    cur = textStart + 7;
    while (cur + 0x130 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x48, (size_t)(textEnd - cur - 0x130));
        if (!hit) break;
        const uint8_t* base = hit - 7;
        if (hit[1] == 0x85 && hit[2] == 0xc9 && hit[3] == 0x0f && hit[4] == 0x84 &&
            base[0] == 0x48 && base[1] == 0x8b && base[2] == 0x88 &&
            base[0x10] == 0x83 && base[0x11] == 0x3a && base[0x12] == 0x00 &&
            base[0x13] == 0x0f && base[0x14] == 0x85 &&
            base[0x19] == 0xc7 && base[0x1a] == 0x41 && base[0x1b] == 0x18 &&
            base[0x1c] == 0x02 && base[0x1d] == 0x00 && base[0x1e] == 0x00 && base[0x1f] == 0x00) {
            uint32_t offCur = 0;
            memcpy(&offCur, base + 3, 4);
            uint32_t offPend = 0;
            for (size_t k = 0x80; k <= 0x110; ++k) {
                if (base[k] == 0x41 && base[k + 1] == 0x8b && base[k + 2] == 0x87 &&
                    base[k + 7] == 0x4d && base[k + 8] == 0x8d && base[k + 9] == 0x87) {
                    uint32_t d1 = 0, d2 = 0;
                    memcpy(&d1, base + k + 3, 4);
                    memcpy(&d2, base + k + 10, 4);
                    if (d2 == d1 + 4) {
                        offPend = d1;
                        break;
                    }
                }
            }
            if (offCur >= 0x100 && offCur <= 0x600 && offPend >= 0x100 && offPend <= 0x600) {
                g_OffEosCurSearch  = offCur;
                g_OffEosPendingNum = offPend;
                break;
            }
        }
        cur = hit + 1;
    }

    /* 11d. Scan FVoiceEncoderOpus::Init 74-byte opus_encoder_ctl block & UVOIPStatics::GetVoiceSampleRate cache:
     *   AOB1 (74B): 48 8b 4b 20  ba a6 0f 00 00  41 b8 01 00 00 00  e8 ?? ?? ?? ??  (OPUS_SET_VBR=1)
     *               48 8b 4b 20  45 33 c0  ba b4 0f 00 00  e8 ?? ?? ?? ??           (OPUS_SET_VBR_CONSTRAINT=0)
     *               48 8b 4b 20  ba aa 0f 00 00  41 b8 01 00 00 00  e8 ?? ?? ?? ??  (OPUS_SET_COMPLEXITY=1)
     *               48 8b 4b 20  45 33 c0  ba ac 0f 00 00  e8 ?? ?? ?? ??           (OPUS_SET_INBAND_FEC=0) */
    cur = textStart;
    while (cur + 74 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x48, (size_t)(textEnd - cur - 74));
        if (!hit) break;
        if (hit[1] == 0x8b && hit[2] == 0x4b && hit[3] == 0x20 &&
            hit[4] == 0xba && hit[5] == 0xa6 && hit[6] == 0x0f && hit[7] == 0x00 && hit[8] == 0x00 &&
            hit[9] == 0x41 && hit[10] == 0xb8 && hit[11] == 0x01 && hit[12] == 0x00 && hit[13] == 0x00 && hit[14] == 0x00 &&
            hit[15] == 0xe8 &&
            hit[20] == 0x48 && hit[21] == 0x8b && hit[22] == 0x4b && hit[23] == 0x20 &&
            hit[24] == 0x45 && hit[25] == 0x33 && hit[26] == 0xc0 &&
            hit[27] == 0xba && hit[28] == 0xb4 && hit[29] == 0x0f && hit[30] == 0x00 && hit[31] == 0x00 &&
            hit[32] == 0xe8 &&
            hit[37] == 0x48 && hit[38] == 0x8b && hit[39] == 0x4b && hit[40] == 0x20 &&
            hit[41] == 0xba && hit[42] == 0xaa && hit[43] == 0x0f && hit[44] == 0x00 && hit[45] == 0x00 &&
            hit[46] == 0x41 && hit[47] == 0xb8 && hit[48] == 0x01 && hit[49] == 0x00 && hit[50] == 0x00 && hit[51] == 0x00 &&
            hit[52] == 0xe8 &&
            hit[57] == 0x48 && hit[58] == 0x8b && hit[59] == 0x4b && hit[60] == 0x20 &&
            hit[61] == 0x45 && hit[62] == 0x33 && hit[63] == 0xc0 &&
            hit[64] == 0xba && hit[65] == 0xac && hit[66] == 0x0f && hit[67] == 0x00 && hit[68] == 0x00 &&
            hit[69] == 0xe8) {
            g_OpusCtlBlockAddr = (uint8_t*)hit;
            memcpy(g_OpusCtlOrigBytes, hit, 74);
            g_FnOpusEncoderCtl = (Fn_OpusEncoderCtl)ResolveRel32(hit + 15, 5);
            break;
        }
        cur = hit + 1;
    }

    /*   AOB2 (24B): UVOIPStatics::GetVoiceSampleRate cached init flag & int32 sample rate:
     *               48 83 ec 48  80 3d [dInit] 00  74 0b  8b 05 [dVal]  48 83 c4 48  c3 */
    cur = textStart;
    while (cur + 24 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x48, (size_t)(textEnd - cur - 24));
        if (!hit) break;
        if (hit[1] == 0x83 && hit[2] == 0xec && hit[3] == 0x48 &&
            hit[4] == 0x80 && hit[5] == 0x3d && hit[10] == 0x00 &&
            hit[11] == 0x74 && hit[12] == 0x0b &&
            hit[13] == 0x8b && hit[14] == 0x05 &&
            hit[19] == 0x48 && hit[20] == 0x83 && hit[21] == 0xc4 && hit[22] == 0x48 && hit[23] == 0xc3) {
            int32_t dInit = 0, dVal = 0;
            memcpy(&dInit, hit + 6, 4);
            memcpy(&dVal, hit + 15, 4);
            uint8_t* pInit = (uint8_t*)(hit + 11 + (intptr_t)dInit);
            int32_t* pVal  = (int32_t*)(hit + 19 + (intptr_t)dVal);
            if ((uintptr_t)pVal == (uintptr_t)pInit + 4) {
                g_VoiceRateInitPtr = pInit;
                g_VoiceRateValPtr  = pVal;
                break;
            }
        }
        cur = hit + 1;
    }

    if (g_OpusCtlBlockAddr && g_FnOpusEncoderCtl && g_VoiceRateInitPtr && g_VoiceRateValPtr) {
        g_VoiceQualityReady = 1;
    }

    /* 11e. Scan FVoiceEncoderOpus::Encode opus_encode callsite (29B) & USC2VoiceChatSubsystem loudness callsite (24B):
     *   AOB3 (29B): 45 8b 47 18  49 8b 4f 20  4c 63 cb  49 63 d6  4c 03 c8  49 03 d2  89 6c 24 20  e8 ?? ?? ?? ?? */
    cur = textStart;
    while (cur + 33 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x45, (size_t)(textEnd - cur - 33));
        if (!hit) break;
        if (hit[1] == 0x8b && hit[2] == 0x47 && hit[3] == 0x18 &&
            hit[4] == 0x49 && hit[5] == 0x8b && hit[6] == 0x4f && hit[7] == 0x20 &&
            hit[8] == 0x4c && hit[9] == 0x63 && hit[10] == 0xcb &&
            hit[11] == 0x49 && hit[12] == 0x63 && hit[13] == 0xd6 &&
            hit[14] == 0x4c && hit[15] == 0x03 && hit[16] == 0xc8 &&
            hit[17] == 0x49 && hit[18] == 0x03 && hit[19] == 0xd2 &&
            hit[20] == 0x89 && hit[21] == 0x6c && hit[22] == 0x24 && hit[23] == 0x20 &&
            hit[24] == 0xe8 && hit[29] == 0x85 && hit[30] == 0xc0 && hit[31] == 0x0f && hit[32] == 0x88) {
            g_OpusEncodeSiteAddr = (uint8_t*)hit;
            memcpy(g_OpusEncodeOrigBytes, hit, 29);
            g_FnOpusEncode = (Fn_OpusEncode)ResolveRel32(hit + 24, 5);
            break;
        }
        cur = hit + 1;
    }

    /*   AOB4 (32B): SendVoice + GetCurrentAmplitude + ReportVoiceNoiseToEnemies inside USC2VoiceChatSubsystem::Tick:
     *               48 8b cf  e8 ?? ?? ?? ??  48 8b 8f b8 01 00 00  48 8b 01  ff 50 60  0f 28 c8  48 8b cf  e8 ?? ?? ?? ?? */
    cur = textStart;
    while (cur + 32 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0x48, (size_t)(textEnd - cur - 32));
        if (!hit) break;
        if (hit[1] == 0x8b && hit[2] == 0xcf && hit[3] == 0xe8 &&
            hit[8] == 0x48 && hit[9] == 0x8b && hit[10] == 0x8f && hit[11] == 0xb8 && hit[12] == 0x01 && hit[13] == 0x00 && hit[14] == 0x00 &&
            hit[15] == 0x48 && hit[16] == 0x8b && hit[17] == 0x01 &&
            hit[18] == 0xff && hit[19] == 0x50 && hit[20] == 0x60 &&
            hit[21] == 0x0f && hit[22] == 0x28 && hit[23] == 0xc8 &&
            hit[24] == 0x48 && hit[25] == 0x8b && hit[26] == 0xcf &&
            hit[27] == 0xe8) {
            g_VoiceTickSiteAddr = (uint8_t*)hit;
            memcpy(g_VoiceTickOrigBytes, hit, 32);
            g_FnSendVoice = (Fn_SendVoice)ResolveRel32(hit + 3, 5);
            g_FnReportVoiceNoise = (Fn_ReportVoiceNoise)ResolveRel32(hit + 27, 5);
            /* Auto-discover USC2VoiceChatSubsystem::bTransceiver (+0x249), bIsLocalTalking (+0x238),
             * LocalLastTalkTime (+0x220), UWorld::TimeSeconds (+0x858), GetWorld & RefreshVoiceHud inside g_FnSendVoice */
            if (g_FnSendVoice) {
                const uint8_t* sv = (const uint8_t*)g_FnSendVoice;
                for (size_t k = 0x100; k < 0x260; ++k) {
                    if (sv[k] == 0x80 && sv[k + 1] == 0xbf && sv[k + 6] == 0x00 &&
                        sv[k + 7] == 0x75 && sv[k + 9] == 0x0f && sv[k + 10] == 0x57 &&
                        sv[k + 11] == 0xc0 && sv[k + 12] == 0x66 && sv[k + 13] == 0x0f && sv[k + 14] == 0x2f) {
                        uint32_t off = 0;
                        memcpy(&off, sv + k + 2, 4);
                        if (off >= 0x180 && off <= 0x400) {
                            g_OffTransceiver = off;
                        }
                        break;
                    }
                }
                for (size_t k = 0x100; k < 0x220; ++k) {
                    if (sv[k] == 0x48 && sv[k + 1] == 0x8b && sv[k + 2] == 0xcf && sv[k + 3] == 0xe8 &&
                        sv[k + 8] == 0x80 && sv[k + 9] == 0xbf && sv[k + 14] == 0x00 &&
                        sv[k + 15] == 0x48 && sv[k + 16] == 0x8b && sv[k + 17] == 0xd8 &&
                        sv[k + 18] == 0x48 && sv[k + 19] == 0x8b && sv[k + 20] == 0x88 &&
                        sv[k + 25] == 0x48 && sv[k + 26] == 0x89 && sv[k + 27] == 0x8f &&
                        sv[k + 32] == 0x75) {
                        uint32_t offTalk = 0, offWTime = 0, offLast = 0;
                        memcpy(&offTalk,  sv + k + 10, 4);
                        memcpy(&offWTime, sv + k + 21, 4);
                        memcpy(&offLast,  sv + k + 28, 4);
                        size_t jneEnd = k + 34 + (size_t)sv[k + 33];
                        if (offTalk >= 0x180 && offTalk <= 0x400 &&
                            offLast >= 0x180 && offLast <= 0x400 &&
                            offWTime >= 0x400 && offWTime <= 0x1200 &&
                            jneEnd >= k + 42 && jneEnd < 0x280 &&
                            sv[jneEnd - 8] == 0x48 && sv[jneEnd - 7] == 0x8b && sv[jneEnd - 6] == 0xcf && sv[jneEnd - 5] == 0xe8) {
                            g_FnGetVoiceWorld   = (Fn_GetVoiceWorld)ResolveRel32(sv + k + 3, 5);
                            g_FnRefreshVoiceHud = (Fn_RefreshVoiceHud)ResolveRel32(sv + jneEnd - 5, 5);
                            g_OffLocalTalking   = offTalk;
                            g_OffWorldTimeSec   = offWTime;
                            g_OffLocalTalkTime  = offLast;
                        }
                        break;
                    }
                }
            }
            /* Locate per-tick VoiceCapture->GetCaptureState block (32B) just before g_VoiceTickSiteAddr:
             *   48 8b 8f b8 01 00 00  44 89 74 24 70  48 85 c9  0f 84 ?? ?? ?? ??
             *   48 8b 01  48 8d 54 24 70  ff 50 38  83 f8 02 */
            if (hit > textStart + 0x180) {
                for (size_t back = 0x40; back <= 0x160; ++back) {
                    const uint8_t* pc = hit - back;
                    if (pc[0] == 0x48 && pc[1] == 0x8b && pc[2] == 0x8f &&
                        pc[3] == 0xb8 && pc[4] == 0x01 && pc[5] == 0x00 && pc[6] == 0x00 &&
                        pc[7] == 0x44 && pc[8] == 0x89 && pc[9] == 0x74 && pc[10] == 0x24 && pc[11] == 0x70 &&
                        pc[12] == 0x48 && pc[13] == 0x85 && pc[14] == 0xc9 &&
                        pc[15] == 0x0f && pc[16] == 0x84 &&
                        pc[21] == 0x48 && pc[22] == 0x8b && pc[23] == 0x01 &&
                        pc[24] == 0x48 && pc[25] == 0x8d && pc[26] == 0x54 && pc[27] == 0x24 && pc[28] == 0x70 &&
                        pc[29] == 0xff && pc[30] == 0x50 && pc[31] == 0x38 &&
                        pc[32] == 0x83 && pc[33] == 0xf8 && pc[34] == 0x02) {
                        g_VoicePreCapSiteAddr = (uint8_t*)pc;
                        memcpy(g_VoicePreCapOrigBytes, pc, 32);
                        break;
                    }
                }
            }
            break;
        }
        cur = hit + 1;
    }

    if (!g_FnGetAsyncKeyState) {
        HMODULE hUser32 = GetModuleHandleA("user32.dll");
        if (!hUser32) hUser32 = LoadLibraryA("user32.dll");
        if (hUser32) {
            g_FnGetAsyncKeyState = (Fn_GetAsyncKeyState)GetProcAddress(hUser32, "GetAsyncKeyState");
            g_FnGetForegroundWindow = (Fn_GetForegroundWindow)GetProcAddress(hUser32, "GetForegroundWindow");
            g_FnGetWindowThreadProcessId = (Fn_GetWindowThreadProcessId)GetProcAddress(hUser32, "GetWindowThreadProcessId");
        }
    }

    if (g_OpusEncodeSiteAddr && g_FnOpusEncode) {
        g_VoiceFilterReady = 1;
    }

    /* Base-Join Pending Player Timeout (default 60.0f) inside USC2SessionSubsystem:
     *   f3 0f 10 05 ?? ?? ?? ??  49 8d 56 10  f3 0f 10 1d ?? ?? ?? ??
     *   4c 8d 45 f7  f3 0f 11 44 24 28  49 8b cd  c6 44 24 20 00  e8 ?? ?? ?? ?? */
    cur = textStart;
    while (cur + 43 < textEnd) {
        const uint8_t* hit = (const uint8_t*)memchr(cur, 0xf3, (size_t)(textEnd - cur - 43));
        if (!hit) break;
        if (hit[1] == 0x0f && hit[2] == 0x10 && hit[3] == 0x05 &&
            hit[8] == 0x49 && hit[9] == 0x8d && hit[10] == 0x56 && hit[11] == 0x10 &&
            hit[12] == 0xf3 && hit[13] == 0x0f && hit[14] == 0x10 && hit[15] == 0x1d &&
            hit[20] == 0x4c && hit[21] == 0x8d && hit[22] == 0x45 && hit[23] == 0xf7 &&
            hit[24] == 0xf3 && hit[25] == 0x0f && hit[26] == 0x11 && hit[27] == 0x44 && hit[28] == 0x24 && hit[29] == 0x28 &&
            hit[30] == 0x49 && hit[31] == 0x8b && hit[32] == 0xcd &&
            hit[33] == 0xc6 && hit[34] == 0x44 && hit[35] == 0x24 && hit[36] == 0x20 && hit[37] == 0x00 &&
            hit[38] == 0xe8) {
            const uint8_t* pNeg1 = ResolveRel32(hit, 8);
            const uint8_t* pRate = ResolveRel32(hit + 12, 8);
            const uint8_t* modBase = (const uint8_t*)GetModuleHandleA(NULL);
            size_t modImgSize = 0;
            if (modBase) {
                const IMAGE_DOS_HEADER* dosH = (const IMAGE_DOS_HEADER*)modBase;
                const IMAGE_NT_HEADERS64* ntH = (const IMAGE_NT_HEADERS64*)(modBase + dosH->e_lfanew);
                modImgSize = (size_t)ntH->OptionalHeader.SizeOfImage;
            }
            if (modBase && modImgSize > 0x100000 &&
                pNeg1 >= modBase && pNeg1 + 4 <= modBase + modImgSize &&
                pRate >= modBase && pRate + 4 <= modBase + modImgSize) {
                float vNeg1 = 0.0f, vRate = 0.0f;
                memcpy(&vNeg1, pNeg1, 4);
                memcpy(&vRate, pRate, 4);
                if (vNeg1 > -1.5f && vNeg1 < -0.5f && vRate > 59.5f && vRate < 60.5f) {
                    g_BaseTimeoutSiteAddr = (uint8_t*)hit;
                    memcpy(g_BaseTimeoutOrigBytes, hit, 30);
                    g_BaseTimeoutReady = 1;
                    break;
                }
            }
        }
        cur = hit + 1;
    }

    if (g_FnGetMapSeedSub && g_FnFNameWStr && g_FnFindProp && g_FnFree) {
        g_MapSyncReady = 1;
    }
    if (g_HostMigDefaultImmAddr && g_SC2ClosedFNamePtr) {
        g_AntiGhostReady = 1;
    }
    if (g_HadGuestJoinImmAddr || g_AutoLeaveCmpImmAddr) {
        g_AutoLeaveGuardReady = 1;
    }
    if (g_OffRoomGameStarted == 0 && g_OffHadGuestJoin >= 0x100 && g_OffHadGuestJoin <= 0x400) {
        g_OffRoomGameStarted = g_OffHadGuestJoin + 1;
    }
    if (g_CustomExportPatch1 && g_CustomExportPatch2) {
        g_CustomExportFixReady = 1;
    }
    if (g_FnOperatorNew && g_SearchRefCtrlVtbl && g_SearchVtbl && g_QuerySettingsVtbl &&
        g_FnQuerySetBool && g_FnQuerySetStr && g_FnQuerySetInt && g_FnSettingsGetInt &&
        g_BucketIdFNamePtr && g_BucketIdValPtr && g_SC2PublicFNamePtr &&
        g_SC2StartedFNamePtr && g_SC2ClosedFNamePtr && g_FnFNameWStr) {
        g_AllLobbiesReady = 1;
    }

    if (g_MaxPlayersImmAddr && g_SC2RoomNameFNamePtr && g_FnSetStr &&
        g_FnGetGI && g_FnGetEOS && g_FnReleaseRef &&
        g_FnFName && g_FnCopySet && g_SC2StartedFNamePtr && g_FnSetInt &&
        g_FnFree && g_FnDestroyMap1 && g_FnDestroyMap2 && g_FnDestroySession) {
        OutputDebugStringA((g_MapSyncReady && g_AntiGhostReady && g_AutoLeaveGuardReady && g_CustomExportFixReady && g_NetCompatReady && g_AllLobbiesReady)
            ? "[SC2_LobbyNative] v113 Runtime AOB scan resolved ALL Lobby+MapSync+CustomExportFix+AntiGhost+AutoLeaveGuard+NetCompat+AllLobbies+Translator targets OK!\n"
            : "[SC2_LobbyNative] v113 Lobby AOB OK (partial extras)\n");
        g_ScanState = 1;
        return 1;
    }

    OutputDebugStringA("[SC2_LobbyNative] v113 Runtime AOB scan failed to resolve one or more targets!\n");
    g_ScanState = -1;
    return 0;
}

/* ============================================================================
 * 2. SC2 Native Engine Helpers
 * ========================================================================== */
static void DestroyCopiedSessionSettings(uint8_t* buf) {
    /* Exact match to SC2_StartRoomGame / ~FOnlineSessionSettings cleanup */
    void* p1 = *(void**)(buf + 0xc8);
    *(uint32_t*)(buf + 0xd0) = 0;
    if (p1) g_FnFree(p1);

    g_FnDestroyMap1(buf + 0x88);

    void* p2 = *(void**)(buf + 0x78);
    *(uint32_t*)(buf + 0x80) = 0;
    if (p2) g_FnFree(p2);

    g_FnDestroyMap2(buf + 0x38);

    void* p3 = *(void**)(buf + 0x20);
    if (p3) g_FnFree(p3);
}

static int DoSetMaxLobbyPlayers(int32_t maxPlayers) {
    if (!ScanSC2Binary()) return 0;
    if (maxPlayers < 2) maxPlayers = 2;
    if (maxPlayers > 64) maxPlayers = 64;

    DWORD oldProt = 0;
    if (!VirtualProtect(g_MaxPlayersImmAddr, 4, PAGE_EXECUTE_READWRITE, &oldProt)) {
        return 0;
    }
    *(uint32_t*)g_MaxPlayersImmAddr = (uint32_t)maxPlayers;
    DWORD dummy = 0;
    VirtualProtect(g_MaxPlayersImmAddr, 4, oldProt, &dummy);
    FlushInstructionCache(GetCurrentProcess(), g_MaxPlayersImmAddr, 4);
    return 1;
}

static int DoSetDisableHostMigration(int disable) {
    if (!ScanSC2Binary() || !g_HostMigDefaultImmAddr) return 0;

    DWORD oldProt = 0;
    if (!VirtualProtect(g_HostMigDefaultImmAddr, 1, PAGE_EXECUTE_READWRITE, &oldProt)) {
        return 0;
    }
    /* Byte is default bEnableHostMigration (1=migration enabled, 0=bDisableHostMigration=EOS_TRUE) */
    *g_HostMigDefaultImmAddr = disable ? 0 : 1;
    DWORD dummy = 0;
    VirtualProtect(g_HostMigDefaultImmAddr, 1, oldProt, &dummy);
    FlushInstructionCache(GetCurrentProcess(), g_HostMigDefaultImmAddr, 1);
    return 1;
}

static int DoSetPreventHostAutoLeave(int prevent) {
    if (!ScanSC2Binary()) return 0;
    if (g_HadGuestJoinImmAddr) {
        DWORD oldProt = 0;
        if (!VirtualProtect(g_HadGuestJoinImmAddr, 1, PAGE_EXECUTE_READWRITE, &oldProt)) {
            return 0;
        }
        /* RefreshRoomMembers: mov byte ptr [sub+bHadGuestJoin], 1 -> 0 so OnSessionParticipantLeft never auto-closes Host's room! */
        *g_HadGuestJoinImmAddr = prevent ? 0x00 : 0x01;
        DWORD dummy = 0;
        VirtualProtect(g_HadGuestJoinImmAddr, 1, oldProt, &dummy);
        FlushInstructionCache(GetCurrentProcess(), g_HadGuestJoinImmAddr, 1);
        return 1;
    }
    if (g_AutoLeaveCmpImmAddr) {
        DWORD oldProt = 0;
        if (!VirtualProtect(g_AutoLeaveCmpImmAddr, 1, PAGE_EXECUTE_READWRITE, &oldProt)) {
            return 0;
        }
        *g_AutoLeaveCmpImmAddr = prevent ? 0x80 : 0x01;
        DWORD dummy = 0;
        VirtualProtect(g_AutoLeaveCmpImmAddr, 1, oldProt, &dummy);
        FlushInstructionCache(GetCurrentProcess(), g_AutoLeaveCmpImmAddr, 1);
        return 1;
    }
    return 0;
}

static int Patch5Bytes(uint8_t* addr, const uint8_t bytes5[5]) {
    if (!addr) return 0;
    DWORD oldProt = 0;
    if (!VirtualProtect(addr, 5, PAGE_EXECUTE_READWRITE, &oldProt)) {
        return 0;
    }
    memcpy(addr, bytes5, 5);
    DWORD dummy = 0;
    VirtualProtect(addr, 5, oldProt, &dummy);
    FlushInstructionCache(GetCurrentProcess(), addr, 5);
    return 1;
}

static int DoSetFixCustomExport(int enable, int* outPatchedCount) {
    /* Patches BOTH FStructProperty::ExportText_Internal callsites in SC2_BroadcastLoadLevelStream:
     *   BaseWait deferral & Guest Broadcast: `mov qword ptr [rsp+0x20], rdx/rbx` (DefaultValue=NULL)
     *   -> `4c 89 44 24 20` (`mov qword ptr [rsp+0x20], r8`, DefaultValue=PropertyValue -> 0% field omission!) */
    static const uint8_t kPatchMovR8[5] = { 0x4c, 0x89, 0x44, 0x24, 0x20 };
    int count = 0;
    if (outPatchedCount) *outPatchedCount = 0;
    if (!ScanSC2Binary()) return 0;
    if (g_CustomExportPatch1 && Patch5Bytes(g_CustomExportPatch1, enable ? kPatchMovR8 : g_CustomExportOrig1)) {
        count++;
    }
    if (g_CustomExportPatch2 && Patch5Bytes(g_CustomExportPatch2, enable ? kPatchMovR8 : g_CustomExportOrig2)) {
        count++;
    }
    if (outPatchedCount) *outPatchedCount = count;
    return (count == 2) ? 1 : 0;
}

static void OnOpusEncoderInit(void* opusEnc) {
    if (!opusEnc || !g_FnOpusEncoderCtl) return;
    int32_t mode = g_VoiceQualityMode;
    g_FnOpusEncoderCtl(opusEnc, 4006 /* OPUS_SET_VBR */, 1);
    g_FnOpusEncoderCtl(opusEnc, 4020 /* OPUS_SET_VBR_CONSTRAINT */, 0);
    if (mode == 1) {
        /* Mode 1: HD Low-Lag (Discord-grade 48kHz / 40kbps VBR / Cplx 6 / DTX / FEC / Voice) */
        g_FnOpusEncoderCtl(opusEnc, 4010 /* OPUS_SET_COMPLEXITY */, 6);
        g_FnOpusEncoderCtl(opusEnc, 4002 /* OPUS_SET_BITRATE */, 40000);
        g_FnOpusEncoderCtl(opusEnc, 4012 /* OPUS_SET_INBAND_FEC */, 1);
        g_FnOpusEncoderCtl(opusEnc, 4014 /* OPUS_SET_PACKET_LOSS_PERC */, 5);
        g_FnOpusEncoderCtl(opusEnc, 4016 /* OPUS_SET_DTX */, 1);
        g_FnOpusEncoderCtl(opusEnc, 4024 /* OPUS_SET_SIGNAL */, 3001 /* OPUS_SIGNAL_VOICE */);
        g_FnOpusEncoderCtl(opusEnc, 4004 /* OPUS_SET_MAX_BANDWIDTH */, 1105 /* OPUS_BANDWIDTH_FULLBAND */);
    } else if (mode == 2) {
        /* Mode 2: Lightweight HD (24kHz / 32kbps VBR / Cplx 5 / DTX / FEC / Voice) */
        g_FnOpusEncoderCtl(opusEnc, 4010 /* OPUS_SET_COMPLEXITY */, 5);
        g_FnOpusEncoderCtl(opusEnc, 4002 /* OPUS_SET_BITRATE */, 32000);
        g_FnOpusEncoderCtl(opusEnc, 4012 /* OPUS_SET_INBAND_FEC */, 1);
        g_FnOpusEncoderCtl(opusEnc, 4014 /* OPUS_SET_PACKET_LOSS_PERC */, 5);
        g_FnOpusEncoderCtl(opusEnc, 4016 /* OPUS_SET_DTX */, 1);
        g_FnOpusEncoderCtl(opusEnc, 4024 /* OPUS_SET_SIGNAL */, 3001 /* OPUS_SIGNAL_VOICE */);
        g_FnOpusEncoderCtl(opusEnc, 4004 /* OPUS_SET_MAX_BANDWIDTH */, 1104 /* OPUS_BANDWIDTH_SUPERWIDEBAND */);
    } else {
        g_FnOpusEncoderCtl(opusEnc, 4010 /* OPUS_SET_COMPLEXITY */, 1);
        g_FnOpusEncoderCtl(opusEnc, 4012 /* OPUS_SET_INBAND_FEC */, 0);
    }
}

static int DoSetVoiceQuality(int mode, int* outRate, int* outBitrate, int* outCplx) {
    if (mode < 0 || mode > 2) mode = 1;
    int rate = (mode == 1) ? 48000 : ((mode == 2) ? 24000 : 16000);
    int br   = (mode == 1) ? 40000 : ((mode == 2) ? 32000 : 20000);
    int cplx = (mode == 1) ? 6     : ((mode == 2) ? 5     : 1);
    if (outRate)    *outRate = rate;
    if (outBitrate) *outBitrate = br;
    if (outCplx)    *outCplx = cplx;

    if (!ScanSC2Binary() || !g_VoiceQualityReady) return 0;

    g_VoiceQualityMode = mode;

    /* 1. Update UVOIPStatics::GetVoiceSampleRate() cache (applies to Capture, Encoder, Decoder, SoundWave & Radio DSP) */
    *g_VoiceRateValPtr  = rate;
    *g_VoiceRateInitPtr = 1;

    /* 2. Patch (or restore for mode=0) the 74-byte opus_encoder_ctl block in FVoiceEncoderOpus::Init */
    uint8_t patch[74];
    if (mode == 0) {
        if (!g_OpusCtlPatched) return 1;
        memcpy(patch, g_OpusCtlOrigBytes, 74);
    } else {
        memset(patch, 0x90, 74);
        /* mov rcx, [rbx+0x20]; mov rax, imm64(&OnOpusEncoderInit); call rax */
        patch[0] = 0x48; patch[1] = 0x8b; patch[2] = 0x4b; patch[3] = 0x20;
        patch[4] = 0x48; patch[5] = 0xb8;
        uintptr_t fnAddr = (uintptr_t)&OnOpusEncoderInit;
        memcpy(patch + 6, &fnAddr, 8);
        patch[14] = 0xff; patch[15] = 0xd0;
    }

    DWORD oldProt = 0;
    if (!VirtualProtect(g_OpusCtlBlockAddr, 74, PAGE_EXECUTE_READWRITE, &oldProt)) {
        return 0;
    }
    memcpy(g_OpusCtlBlockAddr, patch, 74);
    DWORD dummy = 0;
    VirtualProtect(g_OpusCtlBlockAddr, 74, oldProt, &dummy);
    FlushInstructionCache(GetCurrentProcess(), g_OpusCtlBlockAddr, 74);
    g_OpusCtlPatched = (mode != 0) ? 1 : 0;
    return 1;
}

static int IsGameWindowForeground(void) {
    if (!g_FnGetForegroundWindow || !g_FnGetWindowThreadProcessId) return 1;
    HWND fg = g_FnGetForegroundWindow();
    if (!fg) return 0;
    DWORD pid = 0;
    g_FnGetWindowThreadProcessId(fg, &pid);
    return (pid == GetCurrentProcessId()) ? 1 : 0;
}

static int MyOpusEncode(void* opusEnc, const int16_t* pcm, int frameSize, uint8_t* outBuf, int maxDataBytes) {
    if (!g_FnOpusEncode) return 1;
    if (!opusEnc || !pcm || frameSize <= 0 || frameSize > 1920) {
        return g_FnOpusEncode(opusEnc, pcm, frameSize, outBuf, maxDataBytes);
    }

    int32_t pttMode = g_VoicePttMode;
    int32_t gateLvl = g_VoiceNoiseGate;
    DWORD nowMs = GetTickCount();

    /* 1. V-Key Push-to-Talk (VK_V = 0x56) with 180ms tail hold & foreground check.
     *    In-game Transceiver / Radio (hold T, or any rebound transceiver key) ALWAYS opens PTT automatically without needing V! */
    if (pttMode != 0) {
        int openByKey = (g_TransceiverActive != 0) ? 1 : 0;
        if (!openByKey && g_FnGetAsyncKeyState && IsGameWindowForeground()) {
            openByKey = ((g_FnGetAsyncKeyState(0x56 /* 'V' */) & 0x8000) != 0) ? 1 : 0;
        }
        if (openByKey) {
            g_PttHoldUntilMs = nowMs + 180;
        } else if ((int32_t)(nowMs - g_PttHoldUntilMs) > 0) {
            g_GateGain = 0.0f;
            g_HpfPrevX = 0.0f;
            g_HpfPrevY = 0.0f;
            g_LastVoiceGateOpen = 0;
            return 1; /* DTX silent frame -> 0 bytes transmitted, 0 CPU encode */
        }
    }

    /* 2. Pass through cleanly when Noise Gate is OFF */
    if (gateLvl <= 0) {
        g_LastVoiceGateOpen = 1;
        g_LastGateOpenTickMs = nowMs;
        return g_FnOpusEncode(opusEnc, pcm, frameSize, outBuf, maxDataBytes);
    }

    /* 3. Ultra-light 100 Hz 1st-order High-Pass Filter + Mean-Square energy (no sqrt, <0.03ms CPU) */
    float alpha = (frameSize >= 800) ? 0.987f : ((frameSize >= 400) ? 0.974f : 0.961f);
    float prevX = g_HpfPrevX;
    float prevY = g_HpfPrevY;
    float hpfBuf[1920];
    double sumSq = 0.0;
    for (int i = 0; i < frameSize; ++i) {
        float x = (float)pcm[i] * (1.0f / 32768.0f);
        float y = alpha * (prevY + x - prevX);
        prevX = x;
        prevY = y;
        hpfBuf[i] = y;
        sumSq += (double)(y * y);
    }
    g_HpfPrevX = prevX;
    g_HpfPrevY = prevY;

    float meanSq = (float)(sumSq / (double)frameSize);

    /* Dual-threshold hysteresis (squared RMS) + Hold time per strength level */
    float openSq, closeSq;
    DWORD holdMs;
    if (gateLvl == 1) {
        /* Light: cuts PC fan & subtle ambient hum (open=0.010, close=0.006) */
        openSq  = 0.010f * 0.010f;
        closeSq = 0.006f * 0.006f;
        holdMs  = 280;
    } else if (gateLvl >= 3) {
        /* Strong: aggressively blocks distant speech & loud keyboards (open=0.042, close=0.024) */
        openSq  = 0.042f * 0.042f;
        closeSq = 0.024f * 0.024f;
        holdMs  = 220;
    } else {
        /* Medium (Default): blocks keyboard clicks & background voices cleanly (open=0.022, close=0.012) */
        openSq  = 0.022f * 0.022f;
        closeSq = 0.012f * 0.012f;
        holdMs  = 250;
    }

    int isOpen = (g_GateGain > 0.5f) ? 1 : 0;
    if (meanSq >= openSq || (isOpen && meanSq >= closeSq)) {
        g_GateHoldUntilMs = nowMs + holdMs;
    }
    int wantOpen = ((int32_t)(nowMs - g_GateHoldUntilMs) <= 0) ? 1 : 0;

    if (!wantOpen && g_GateGain < 0.002f) {
        g_GateGain = 0.0f;
        g_LastVoiceGateOpen = 0;
        return 1; /* DTX silent frame -> 0 bytes sent, 0 background chatter leaked */
    }

    /* Smooth 8ms attack / 35ms release envelope (zero clicks/pops) */
    float stepUp   = (frameSize >= 800) ? 0.0026f : ((frameSize >= 400) ? 0.0052f : 0.0078f);
    float stepDown = (frameSize >= 800) ? 0.0006f : ((frameSize >= 400) ? 0.0012f : 0.0018f);
    float gain = g_GateGain;
    int16_t outPcm[1920];
    for (int i = 0; i < frameSize; ++i) {
        if (wantOpen) {
            gain += stepUp;
            if (gain > 1.0f) gain = 1.0f;
        } else {
            gain -= stepDown;
            if (gain < 0.0f) gain = 0.0f;
        }
        float v = hpfBuf[i] * gain * 32767.0f;
        if (v > 32767.0f) v = 32767.0f;
        else if (v < -32768.0f) v = -32768.0f;
        outPcm[i] = (int16_t)v;
    }
    g_GateGain = gain;

    if (!wantOpen && gain < 0.002f) {
        g_GateGain = 0.0f;
        g_LastVoiceGateOpen = 0;
        return 1;
    }

    g_LastVoiceGateOpen = 1;
    g_LastGateOpenTickMs = nowMs;
    return g_FnOpusEncode(opusEnc, outPcm, frameSize, outBuf, maxDataBytes);
}

static uint32_t OnVoicePreCapture(void* voiceSub, uint32_t* outBytesAvail) {
    if (outBytesAvail) *outBytesAvail = 0;
    if (!voiceSub) return 0;

    /* Runs on EVERY tick of USC2VoiceChatSubsystem::Tick — even when the room is completely silent!
     * Immediately lights up native HUD voice icon (Widget_VoiceChatState::Image_Voice) & SC2_IsPlayerTalking
     * while holding V in PTT mode, and clears it cleanly on release (mic-mute state respected by RefreshVoiceHud). */
    if (g_FnRefreshVoiceHud && g_OffLocalTalking != 0) {
        int vHeld = 0;
        if (g_VoicePttMode != 0 && g_FnGetAsyncKeyState && IsGameWindowForeground()) {
            vHeld = ((g_FnGetAsyncKeyState(0x56 /* 'V' */) & 0x8000) != 0) ? 1 : 0;
        }
        if (vHeld) {
            if (g_FnGetVoiceWorld && g_OffWorldTimeSec != 0 && g_OffLocalTalkTime != 0) {
                void* world = g_FnGetVoiceWorld(voiceSub);
                if (world) {
                    double wt = *(double*)((uint8_t*)world + g_OffWorldTimeSec);
                    *(double*)((uint8_t*)voiceSub + g_OffLocalTalkTime) = wt;
                }
            }
            ((uint8_t*)voiceSub)[g_OffLocalTalking] = 1;
            g_PttIconForced = 1;
            g_FnRefreshVoiceHud(voiceSub);
        } else if (g_PttIconForced) {
            DWORD nowMs = GetTickCount();
            int tailDone = (g_VoicePttMode == 0) || (g_LastVoiceGateOpen == 0) || ((int32_t)(nowMs - g_PttHoldUntilMs) > 0);
            if (tailDone) {
                g_PttIconForced = 0;
                int transOn = (((uint8_t*)voiceSub)[g_OffTransceiver] != 0) ? 1 : 0;
                if (!transOn) {
                    ((uint8_t*)voiceSub)[g_OffLocalTalking] = 0;
                    if (g_OffLocalTalkTime != 0) {
                        *(double*)((uint8_t*)voiceSub + g_OffLocalTalkTime) = -1.0;
                    }
                    g_FnRefreshVoiceHud(voiceSub);
                }
            }
        }
    }

    void* cap = *(void**)((uint8_t*)voiceSub + 0x1b8);
    if (!cap) return 0;
    void** vtbl = *(void***)cap;
    if (!vtbl || !vtbl[0x38 / 8]) return 0;
    return ((Fn_GetCaptureState)vtbl[0x38 / 8])(cap, outBytesAvail);
}

static void OnVoiceTick(void* voiceSub, int32_t capturedBytes) {
    if (!voiceSub) return;
    /* Read live USC2VoiceChatSubsystem::bTransceiver (+0x249) BEFORE encoding so holding T (Transceiver)
     * immediately opens PTT on the exact same tick without needing V (short-tap T Pin leaves bTransceiver=0!) */
    g_TransceiverActive = (((uint8_t*)voiceSub)[g_OffTransceiver] != 0) ? 1 : 0;

    if (g_FnSendVoice) {
        g_FnSendVoice(voiceSub, capturedBytes);
    }

    if (g_FnReportVoiceNoise) {
        float amp = 0.0f;
        int filterActive = (g_VoiceNoiseGate != 0 || g_VoicePttMode != 0) ? 1 : 0;
        DWORD nowMs = GetTickCount();
        int gateRecentlyOpen = (g_LastVoiceGateOpen != 0 && (nowMs - g_LastGateOpenTickMs) <= 250) ? 1 : 0;
        if (!filterActive || gateRecentlyOpen) {
            void* cap = *(void**)((uint8_t*)voiceSub + 0x1b8);
            if (cap) {
                void** vtbl = *(void***)cap;
                if (vtbl && vtbl[0x60 / 8]) {
                    amp = ((Fn_GetVoiceAmp)vtbl[0x60 / 8])(cap);
                }
            }
        }
        g_FnReportVoiceNoise(voiceSub, amp);
    }

    g_TransceiverActive = 0;
}

static int EnsureOpusEncodeStub(void) {
    if (g_OpusEncodeStub) return 1;
    uint8_t* stub = (uint8_t*)VirtualAlloc(NULL, 64, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
    if (!stub) return 0;
    memset(stub, 0x90, 64);
    /* sub rsp, 0x28; compute opus_encode args; call MyOpusEncode; add rsp, 0x28; ret */
    size_t k = 0;
    stub[k++] = 0x48; stub[k++] = 0x83; stub[k++] = 0xec; stub[k++] = 0x28; /* sub rsp, 0x28 */
    stub[k++] = 0x45; stub[k++] = 0x8b; stub[k++] = 0x47; stub[k++] = 0x18; /* mov r8d, [r15+0x18] */
    stub[k++] = 0x49; stub[k++] = 0x8b; stub[k++] = 0x4f; stub[k++] = 0x20; /* mov rcx, [r15+0x20] */
    stub[k++] = 0x4c; stub[k++] = 0x63; stub[k++] = 0xcb;                   /* movsxd r9, ebx */
    stub[k++] = 0x4c; stub[k++] = 0x03; stub[k++] = 0xc8;                   /* add r9, rax */
    stub[k++] = 0x49; stub[k++] = 0x63; stub[k++] = 0xd6;                   /* movsxd rdx, r14d */
    stub[k++] = 0x49; stub[k++] = 0x03; stub[k++] = 0xd2;                   /* add rdx, r10 */
    stub[k++] = 0x89; stub[k++] = 0x6c; stub[k++] = 0x24; stub[k++] = 0x20; /* mov [rsp+0x20], ebp */
    stub[k++] = 0x48; stub[k++] = 0xb8;                                     /* mov rax, imm64 */
    uintptr_t fnAddr = (uintptr_t)&MyOpusEncode;
    memcpy(stub + k, &fnAddr, 8); k += 8;
    stub[k++] = 0xff; stub[k++] = 0xd0;                                     /* call rax */
    stub[k++] = 0x48; stub[k++] = 0x83; stub[k++] = 0xc4; stub[k++] = 0x28; /* add rsp, 0x28 */
    stub[k++] = 0xc3;                                                       /* ret */
    FlushInstructionCache(GetCurrentProcess(), stub, 64);
    g_OpusEncodeStub = stub;
    return 1;
}

static int DoSetVoiceFilter(int noiseGate, int pttMode) {
    if (noiseGate < 0) noiseGate = 0;
    if (noiseGate > 3) noiseGate = 3;
    pttMode = (pttMode != 0) ? 1 : 0;

    if (!ScanSC2Binary() || !g_VoiceFilterReady) return 0;

    g_VoiceNoiseGate = noiseGate;
    g_VoicePttMode = pttMode;
    g_GateGain = 0.0f;
    g_HpfPrevX = 0.0f;
    g_HpfPrevY = 0.0f;
    if (pttMode == 0) g_PttIconForced = 0;

    int needPatch = (noiseGate != 0 || pttMode != 0) ? 1 : 0;
    if (!needPatch) {
        if (!g_VoiceFilterPatched) return 1;
        DWORD oldP = 0, dummy = 0;
        if (g_OpusEncodeSiteAddr && VirtualProtect(g_OpusEncodeSiteAddr, 29, PAGE_EXECUTE_READWRITE, &oldP)) {
            memcpy(g_OpusEncodeSiteAddr, g_OpusEncodeOrigBytes, 29);
            VirtualProtect(g_OpusEncodeSiteAddr, 29, oldP, &dummy);
            FlushInstructionCache(GetCurrentProcess(), g_OpusEncodeSiteAddr, 29);
        }
        if (g_VoiceTickSiteAddr && VirtualProtect(g_VoiceTickSiteAddr, 32, PAGE_EXECUTE_READWRITE, &oldP)) {
            memcpy(g_VoiceTickSiteAddr, g_VoiceTickOrigBytes, 32);
            VirtualProtect(g_VoiceTickSiteAddr, 32, oldP, &dummy);
            FlushInstructionCache(GetCurrentProcess(), g_VoiceTickSiteAddr, 32);
        }
        if (g_VoicePreCapSiteAddr && VirtualProtect(g_VoicePreCapSiteAddr, 32, PAGE_EXECUTE_READWRITE, &oldP)) {
            memcpy(g_VoicePreCapSiteAddr, g_VoicePreCapOrigBytes, 32);
            VirtualProtect(g_VoicePreCapSiteAddr, 32, oldP, &dummy);
            FlushInstructionCache(GetCurrentProcess(), g_VoicePreCapSiteAddr, 32);
        }
        g_VoiceFilterPatched = 0;
        return 1;
    }

    if (g_VoiceFilterPatched) return 1;
    if (!EnsureOpusEncodeStub()) return 0;

    /* 1. Patch 29-byte opus_encode site: mov r11, stub; call r11; 16x NOP */
    uint8_t pEnc[29];
    memset(pEnc, 0x90, 29);
    pEnc[0] = 0x49; pEnc[1] = 0xbb;
    uintptr_t stubAddr = (uintptr_t)g_OpusEncodeStub;
    memcpy(pEnc + 2, &stubAddr, 8);
    pEnc[10] = 0x41; pEnc[11] = 0xff; pEnc[12] = 0xd3;

    DWORD oldP = 0, dummy = 0;
    if (!VirtualProtect(g_OpusEncodeSiteAddr, 29, PAGE_EXECUTE_READWRITE, &oldP)) {
        return 0;
    }
    memcpy(g_OpusEncodeSiteAddr, pEnc, 29);
    VirtualProtect(g_OpusEncodeSiteAddr, 29, oldP, &dummy);
    FlushInstructionCache(GetCurrentProcess(), g_OpusEncodeSiteAddr, 29);

    /* 2. Patch 32-byte SendVoice+Loudness tick site: mov rcx, rdi; mov rax, &OnVoiceTick; call rax; 17x NOP */
    if (g_VoiceTickSiteAddr && g_FnSendVoice && g_FnReportVoiceNoise) {
        uint8_t pTick[32];
        memset(pTick, 0x90, 32);
        pTick[0] = 0x48; pTick[1] = 0x8b; pTick[2] = 0xcf; /* mov rcx, rdi (edx already holds capturedBytes!) */
        pTick[3] = 0x48; pTick[4] = 0xb8;                  /* mov rax, imm64 */
        uintptr_t tickFn = (uintptr_t)&OnVoiceTick;
        memcpy(pTick + 5, &tickFn, 8);
        pTick[13] = 0xff; pTick[14] = 0xd0;                /* call rax */
        if (VirtualProtect(g_VoiceTickSiteAddr, 32, PAGE_EXECUTE_READWRITE, &oldP)) {
            memcpy(g_VoiceTickSiteAddr, pTick, 32);
            VirtualProtect(g_VoiceTickSiteAddr, 32, oldP, &dummy);
            FlushInstructionCache(GetCurrentProcess(), g_VoiceTickSiteAddr, 32);
        }
    }

    /* 3. Patch 32-byte per-tick GetCaptureState site: mov rcx, rdi; lea rdx, [rsp+0x70]; mov rax, &OnVoicePreCapture; call rax; 12x NOP */
    if (g_VoicePreCapSiteAddr && g_FnRefreshVoiceHud && g_OffLocalTalking != 0) {
        uint8_t pPre[32];
        memset(pPre, 0x90, 32);
        pPre[0] = 0x48; pPre[1] = 0x8b; pPre[2] = 0xcf;                         /* mov rcx, rdi */
        pPre[3] = 0x48; pPre[4] = 0x8d; pPre[5] = 0x54; pPre[6] = 0x24; pPre[7] = 0x70; /* lea rdx, [rsp+0x70] */
        pPre[8] = 0x48; pPre[9] = 0xb8;                                          /* mov rax, imm64 */
        uintptr_t preFn = (uintptr_t)&OnVoicePreCapture;
        memcpy(pPre + 10, &preFn, 8);
        pPre[18] = 0xff; pPre[19] = 0xd0;                                        /* call rax */
        if (VirtualProtect(g_VoicePreCapSiteAddr, 32, PAGE_EXECUTE_READWRITE, &oldP)) {
            memcpy(g_VoicePreCapSiteAddr, pPre, 32);
            VirtualProtect(g_VoicePreCapSiteAddr, 32, oldP, &dummy);
            FlushInstructionCache(GetCurrentProcess(), g_VoicePreCapSiteAddr, 32);
        }
    }

    g_VoiceFilterPatched = 1;
    return 1;
}

static int DoSetBaseJoinTimeout(int seconds) {
    if (!ScanSC2Binary() || !g_BaseTimeoutReady || !g_BaseTimeoutSiteAddr) return 0;

    if (seconds <= 0 || seconds == 60) {
        g_BaseTimeoutSec = 60;
        if (!g_BaseTimeoutPatched) return 1;
        DWORD oldP = 0, dummy = 0;
        if (VirtualProtect(g_BaseTimeoutSiteAddr, 30, PAGE_EXECUTE_READWRITE, &oldP)) {
            memcpy(g_BaseTimeoutSiteAddr, g_BaseTimeoutOrigBytes, 30);
            VirtualProtect(g_BaseTimeoutSiteAddr, 30, oldP, &dummy);
            FlushInstructionCache(GetCurrentProcess(), g_BaseTimeoutSiteAddr, 30);
            g_BaseTimeoutPatched = 0;
            return 1;
        }
        return 0;
    }

    if (seconds < 15) seconds = 15;
    if (seconds > 600) seconds = 600;

    /* Inline 30B replacement for movss xmm0,[-1.0f]; lea rdx,[r14+0x10]; movss xmm3,[60.0f]; lea r8,[rbp-9]; movss [rsp+0x28],xmm0 */
    uint8_t p[30];
    memset(p, 0x90, 30);
    float fNeg1 = -1.0f;
    float fSec = (float)seconds;
    uint32_t uNeg1 = 0, uSec = 0;
    memcpy(&uNeg1, &fNeg1, 4);
    memcpy(&uSec, &fSec, 4);
    size_t k = 0;
    p[k++] = 0xb8; memcpy(p + k, &uNeg1, 4); k += 4;             /* mov eax, -1.0f */
    p[k++] = 0x89; p[k++] = 0x44; p[k++] = 0x24; p[k++] = 0x28;  /* mov [rsp+0x28], eax */
    p[k++] = 0x49; p[k++] = 0x8d; p[k++] = 0x56; p[k++] = 0x10;  /* lea rdx, [r14+0x10] */
    p[k++] = 0xb8; memcpy(p + k, &uSec, 4); k += 4;              /* mov eax, (float)seconds */
    p[k++] = 0x66; p[k++] = 0x0f; p[k++] = 0x6e; p[k++] = 0xd8;  /* movd xmm3, eax */
    p[k++] = 0x4c; p[k++] = 0x8d; p[k++] = 0x45; p[k++] = 0xf7;  /* lea r8, [rbp-9] */

    DWORD oldP = 0, dummy = 0;
    if (!VirtualProtect(g_BaseTimeoutSiteAddr, 30, PAGE_EXECUTE_READWRITE, &oldP)) {
        return 0;
    }
    memcpy(g_BaseTimeoutSiteAddr, p, 30);
    VirtualProtect(g_BaseTimeoutSiteAddr, 30, oldP, &dummy);
    FlushInstructionCache(GetCurrentProcess(), g_BaseTimeoutSiteAddr, 30);
    g_BaseTimeoutPatched = 1;
    g_BaseTimeoutSec = seconds;
    return 1;
}

static int DoClearHadGuestJoin(uintptr_t subAddr) {
    if (!ScanSC2Binary() || subAddr < 0x10000ULL || g_OffHadGuestJoin == 0) return 0;
    uint8_t* sub = (uint8_t*)subAddr;
    sub[g_OffHadGuestJoin] = 0;
    return 1;
}

static int DoSetRoomGameStarted(uintptr_t subAddr, int started) {
    if (!ScanSC2Binary() || subAddr < 0x10000ULL || g_OffRoomGameStarted == 0) return 0;
    uint8_t* sub = (uint8_t*)subAddr;
    sub[g_OffRoomGameStarted] = started ? 1 : 0;
    return 1;
}

static void ReleaseAllLobbiesSearch(void) {
    if (g_AllSearch.refCtrl && g_FnReleaseRef) {
        void* rc = g_AllSearch.refCtrl;
        g_AllSearch.ptr = NULL;
        g_AllSearch.refCtrl = NULL;
        g_FnReleaseRef(rc);
    } else {
        g_AllSearch.ptr = NULL;
        g_AllSearch.refCtrl = NULL;
    }
    if (g_AllSearchSess.refCtrl && g_FnReleaseRef) {
        void* rcS = g_AllSearchSess.refCtrl;
        g_AllSearchSess.ptr = NULL;
        g_AllSearchSess.refCtrl = NULL;
        g_FnReleaseRef(rcS);
    } else {
        g_AllSearchSess.ptr = NULL;
        g_AllSearchSess.refCtrl = NULL;
    }
    g_AllSearchStartTick = 0;
}

/* Starts an independent read-only EOS FindSessions query for ALL open multiplayer rooms
 * (Public Waiting + Public Playing + Private Waiting + Private Playing; excludes SC2_CLOSED=1).
 * NEVER touches SC2SessionSubsystem->SessionSearch or OnFindSessionsCompleteHandle!
 * Returns: 1=started, 2=already in progress, 0=failed/busy/not logged in. */
static int DoStartAllLobbiesQuery(uintptr_t subAddr) {
    if (!ScanSC2Binary() || !g_AllLobbiesReady || subAddr < 0x10000ULL) return 0;

    if (g_AllSearch.ptr) {
        uint8_t curSt = ((uint8_t*)g_AllSearch.ptr)[0x18];
        DWORD elapsed = (DWORD)(GetTickCount() - g_AllSearchStartTick);
        int pendingPop = 0;
        if (curSt == 2 && g_AllSearchSess.ptr && g_OffEosCurSearch && g_OffEosPendingNum) {
            uint8_t* sp = (uint8_t*)g_AllSearchSess.ptr;
            if (*(void**)(sp + g_OffEosCurSearch) == g_AllSearch.ptr &&
                *(int32_t*)(sp + g_OffEosPendingNum) > 0) {
                pendingPop = 1;
            }
        }
        if ((curSt == 0 || curSt == 1 || pendingPop) && elapsed < 12000U) {
            return 2;
        }
        ReleaseAllLobbiesSearch();
    }

    void* gi = g_FnGetGI((void*)subAddr);
    if (!gi) return 0;
    void* eos = g_FnGetEOS(gi);
    if (!eos) return 0;

    void** eosVtbl = *(void***)eos;
    SharedPtr spSess = { NULL, NULL };
    ((Fn_GetSessionInterface)(eosVtbl[0x20 / 8]))(eos, &spSess);
    if (!spSess.ptr) {
        if (spSess.refCtrl) g_FnReleaseRef(spSess.refCtrl);
        return 0;
    }

    /* Do not clobber an active vanilla EOS lobby search! */
    if (g_OffEosCurSearch && g_OffEosPendingNum) {
        uint8_t* sp = (uint8_t*)spSess.ptr;
        uint8_t* activeSearch = *(uint8_t**)(sp + g_OffEosCurSearch);
        int32_t  pendNum      = *(int32_t*)(sp + g_OffEosPendingNum);
        if (activeSearch && (activeSearch[0x18] == 1 || pendNum > 0)) {
            if (spSess.refCtrl) g_FnReleaseRef(spSess.refCtrl);
            return 0;
        }
    }

    SharedPtr spIdent = { NULL, NULL };
    ((Fn_GetIdentityInterface)(eosVtbl[0x80 / 8]))(eos, &spIdent);
    if (!spIdent.ptr) {
        if (spIdent.refCtrl) g_FnReleaseRef(spIdent.refCtrl);
        if (spSess.refCtrl)  g_FnReleaseRef(spSess.refCtrl);
        return 0;
    }

    SharedPtr spUid = { NULL, NULL };
    void** identVtbl = *(void***)spIdent.ptr;
    ((Fn_GetUniquePlayerId)(identVtbl[0x110 / 8]))(spIdent.ptr, &spUid, 0);
    if (!spUid.ptr) {
        if (spUid.refCtrl)   g_FnReleaseRef(spUid.refCtrl);
        if (spIdent.refCtrl) g_FnReleaseRef(spIdent.refCtrl);
        if (spSess.refCtrl)  g_FnReleaseRef(spSess.refCtrl);
        return 0;
    }

    uint8_t* blk = (uint8_t*)g_FnOperatorNew(0x98);
    if (!blk) {
        if (spUid.refCtrl)   g_FnReleaseRef(spUid.refCtrl);
        if (spIdent.refCtrl) g_FnReleaseRef(spIdent.refCtrl);
        if (spSess.refCtrl)  g_FnReleaseRef(spSess.refCtrl);
        return 0;
    }

    /* Exact match to FindLobbiesInternal TSharedRef<FOnlineSessionSearch> allocation (0x144d30268..0x144d302e8) */
    memset(blk, 0, 0x98);
    *(void**)(blk + 0x00)    = g_SearchRefCtrlVtbl;
    *(int32_t*)(blk + 0x08)  = 1; /* SharedReferenceCount */
    *(int32_t*)(blk + 0x0c)  = 1; /* WeakReferenceCount */
    *(void**)(blk + 0x10)    = g_SearchVtbl;
    *(int32_t*)(blk + 0x2c)  = 200; /* MaxSearchResults = 200 (EOS max) */
    *(void**)(blk + 0x30)    = g_QuerySettingsVtbl;
    *(uint32_t*)(blk + 0x64) = 0x80U;
    *(uint32_t*)(blk + 0x68) = 0xffffffffU;

    void* qs = (void*)(blk + 0x30);
    static const uint16_t kLobbySearch[] = { 'L','O','B','B','Y','S','E','A','R','C','H',0 };
    uint64_t fnLobby = 0;
    g_FnFNameWStr(&fnLobby, kLobbySearch);
    uint8_t bTrue = 1;
    g_FnQuerySetBool(qs, fnLobby, &bTrue, 0);
    g_FnQuerySetStr(qs, *g_BucketIdFNamePtr, g_BucketIdValPtr, 0);
    int32_t zero = 0;
    g_FnQuerySetInt(qs, *g_SC2ClosedFNamePtr, &zero, 0);

    SharedPtr callRef;
    callRef.ptr     = (void*)(blk + 0x10);
    callRef.refCtrl = (void*)blk;
    InterlockedIncrement((volatile LONG*)(blk + 0x08));

    void** sessVtbl = *(void***)spSess.ptr;
    uint8_t ok = ((Fn_FindSessions)(sessVtbl[0x178 / 8]))(spSess.ptr, spUid.ptr, &callRef);
    g_FnReleaseRef(callRef.refCtrl);

    if (spUid.refCtrl)   g_FnReleaseRef(spUid.refCtrl);
    if (spIdent.refCtrl) g_FnReleaseRef(spIdent.refCtrl);

    if (ok) {
        g_AllSearch.ptr      = (void*)(blk + 0x10);
        g_AllSearch.refCtrl  = (void*)blk;
        g_AllSearchSess      = spSess; /* transfer ownership so Poll can wait on PendingSearchResults */
        g_AllSearchStartTick = GetTickCount();
        return 1;
    }
    if (spSess.refCtrl) g_FnReleaseRef(spSess.refCtrl);
    g_FnReleaseRef(blk);
    return 0;
}

/* Polls the independent All-Lobbies EOS query.
 * Returns: 0=idle, 1=pending, 2=done (populates 10 aggregate counters, releases search), -1=failed/timeout.
 * Privacy: NEVER reads or exposes private room names, host names, or password hashes — aggregate counts only. */
static int DoPollAllLobbiesQuery(int32_t outStats[10]) {
    for (int k = 0; k < 10; ++k) outStats[k] = 0;
    if (!g_AllSearch.ptr) return 0;

    uint8_t* search = (uint8_t*)g_AllSearch.ptr;
    uint8_t st = search[0x18]; /* EOnlineAsyncTaskState: 0=NotStarted, 1=InProgress, 2=Done, 3=Failed */
    DWORD elapsed = (DWORD)(GetTickCount() - g_AllSearchStartTick);

    /* If another EOS search preempted CurrentSessionSearch before ours finished, fail cleanly so caller retries */
    if (g_AllSearchSess.ptr && g_OffEosCurSearch) {
        void* curSearch = *(void**)((uint8_t*)g_AllSearchSess.ptr + g_OffEosCurSearch);
        if (curSearch != g_AllSearch.ptr && st != 2) {
            ReleaseAllLobbiesSearch();
            return -1;
        }
    }

    if (st == 0 || st == 1) {
        if (elapsed >= 12000U) {
            ReleaseAllLobbiesSearch();
            return -1;
        }
        return 1;
    }
    if (st != 2) {
        ReleaseAllLobbiesSearch();
        return -1;
    }

    /* FOnlineSessionEOS sets SearchState=2 BEFORE async per-lobby AddSearchResultFromLobbyDetails completes!
     * Wait until PendingSearchResults.Num() drains to 0 so ALL lobbies' SessionSettings/OpenP are populated. */
    if (g_AllSearchSess.ptr && g_OffEosCurSearch && g_OffEosPendingNum) {
        uint8_t* sp = (uint8_t*)g_AllSearchSess.ptr;
        if (*(void**)(sp + g_OffEosCurSearch) == g_AllSearch.ptr) {
            int32_t pendNum = *(int32_t*)(sp + g_OffEosPendingNum);
            if (pendNum > 0) {
                if (elapsed >= 12000U) {
                    ReleaseAllLobbiesSearch();
                    return -1;
                }
                return 1;
            }
        }
    }

    uint8_t* arrData = *(uint8_t**)(search + 0x08);
    int32_t  arrNum  = *(int32_t*)(search + 0x10);
    if (arrNum < 0) arrNum = 0;
    if (arrNum > 256) arrNum = 256;

    if (arrData && arrNum > 0) {
        uint64_t fnClosed  = *g_SC2ClosedFNamePtr;
        uint64_t fnStarted = *g_SC2StartedFNamePtr;
        uint64_t fnPublic  = *g_SC2PublicFNamePtr;
        for (int32_t i = 0; i < arrNum; ++i) {
            uint8_t* entry = arrData + (size_t)i * 0x120;
            /* FOnlineSessionSettings is at entry+0x28; its TMap Settings is at +0x38 (entry+0x60), matching 0x144d1caa8! */
            const void* settingsMap = (const void*)(entry + 0x60);
            if (g_FnSettingsGetInt(settingsMap, fnClosed, 0) != 0) continue;

            int32_t maxP  = *(int32_t*)(entry + 0x30);
            int32_t openP = *(int32_t*)(entry + 0x114);
            if (maxP < 0) maxP = 0;
            if (maxP > 64) maxP = 64;
            int32_t numP = maxP - openP;
            if (numP > maxP) numP = maxP;
            if (numP < 0)    numP = 0;

            int32_t isStarted = g_FnSettingsGetInt(settingsMap, fnStarted, 0);
            int32_t isPublic  = g_FnSettingsGetInt(settingsMap, fnPublic, 1);
            if (isPublic != 0) {
                if (isStarted == 0) {
                    outStats[0] += 1;      /* pubWaitRooms */
                    outStats[1] += numP;   /* pubWaitPlayers */
                    if (numP < maxP) {
                        outStats[2] += 1;               /* pubOpenRooms */
                        outStats[3] += (maxP - numP);   /* pubOpenSlots */
                    }
                } else {
                    outStats[4] += 1;      /* pubPlayRooms */
                    outStats[5] += numP;   /* pubPlayPlayers */
                }
            } else {
                if (isStarted == 0) {
                    outStats[6] += 1;      /* privWaitRooms */
                    outStats[7] += numP;   /* privWaitPlayers */
                } else {
                    outStats[8] += 1;      /* privPlayRooms */
                    outStats[9] += numP;   /* privPlayPlayers */
                }
            }
        }
    }

    ReleaseAllLobbiesSearch();
    return 2;
}

/* ============================================================================
 * 2a. UE5 FNetworkVersion::IsNetworkCompatibleOverride (Zero .text patching!)
 * Allows different-version Guests through NMT_Hello when Host enables toggle,
 * recording exact (LocalVer, RemoteVer) hashes so Lua shows Host+Guest warnings.
 * ========================================================================== */
static uint64_t MyIsNetCompat_Noop(void* self) {
    (void)self;
    return 0;
}

static uint8_t MyIsNetCompat_IsSafe(void* self) {
    (void)self;
    return 1;
}

static uint8_t MyIsNetCompat_Execute(void* self, uint32_t localVer, uint32_t remoteVer) {
    (void)self;
    if (localVer == remoteVer) return 1;
    if (g_AllowVersionMismatch == 0) return 0;
    g_VerMismatchLocal  = localVer;
    g_VerMismatchRemote = remoteVer;
    g_VerMismatchPending = g_VerMismatchPending + 1;
    g_VerMismatchTotal   = g_VerMismatchTotal + 1;
    return 1;
}

static void* g_NetCompatVtbl[16] = {
    (void*)MyIsNetCompat_Noop,    /* +0x00 dtor */
    (void*)MyIsNetCompat_Noop,    /* +0x08 */
    (void*)MyIsNetCompat_Noop,    /* +0x10 */
    (void*)MyIsNetCompat_Noop,    /* +0x18 */
    (void*)MyIsNetCompat_Noop,    /* +0x20 */
    (void*)MyIsNetCompat_Noop,    /* +0x28 */
    (void*)MyIsNetCompat_IsSafe,  /* +0x30 IsSafeToExecute() */
    (void*)MyIsNetCompat_Noop,    /* +0x38 */
    (void*)MyIsNetCompat_Noop,    /* +0x40 */
    (void*)MyIsNetCompat_Execute, /* +0x48 Execute(uint32 LocalVer, uint32 RemoteVer) */
    (void*)MyIsNetCompat_Noop,
    (void*)MyIsNetCompat_Noop,
    (void*)MyIsNetCompat_Noop,
    (void*)MyIsNetCompat_Noop,
    (void*)MyIsNetCompat_Noop,
    (void*)MyIsNetCompat_Noop
};

typedef struct { void** vtbl; } NetCompatDelegateObj;
static NetCompatDelegateObj g_NetCompatObj = { g_NetCompatVtbl };

static int DoSetAllowVersionMismatch(int allow) {
    if (!ScanSC2Binary() || !g_NetCompatReady || !g_NetCompatDelegatePtr || !g_NetCompatDelegateSize) {
        return 0;
    }
    if (allow) {
        if (!g_NetCompatOrigSaved) {
            g_OrigNetCompatPtr   = *g_NetCompatDelegatePtr;
            g_OrigNetCompatSize  = *g_NetCompatDelegateSize;
            g_NetCompatOrigSaved = 1;
        }
        g_AllowVersionMismatch = 1;
        /* Write instance pointer BEFORE non-zero size so concurrent readers always see a valid vtable! */
        *g_NetCompatDelegatePtr  = (void*)&g_NetCompatObj;
        *g_NetCompatDelegateSize = 1;
    } else {
        g_AllowVersionMismatch = 0;
        if (g_NetCompatOrigSaved && *g_NetCompatDelegatePtr == (void*)&g_NetCompatObj) {
            /* Restore size FIRST, then pointer so UE5 ~TDelegate never touches &g_NetCompatObj on exit! */
            *g_NetCompatDelegateSize = g_OrigNetCompatSize;
            *g_NetCompatDelegatePtr  = g_OrigNetCompatPtr;
        }
    }
    return 1;
}

static void AppendHexU32(char* dst, size_t cap, size_t* pos, uint32_t val) {
    static const char kHex[] = "0123456789abcdef";
    if (*pos + 8 >= cap) return;
    for (int shift = 28; shift >= 0; shift -= 4) {
        dst[(*pos)++] = kHex[(val >> shift) & 0xfU];
    }
    dst[*pos] = '\0';
}

static int DoGetLobbyStatus(
    uintptr_t subAddr,
    int* outInSession,
    int32_t* outSessionState,
    int* outIsHost,
    int32_t* outMemberCount,
    int32_t* outMaxPublic,
    int32_t* outOpenPublic,
    int* outWaiting,
    char* outIdsBuf,
    size_t idsCap,
    size_t* outIdsLen)
{
    *outInSession    = 0;
    *outSessionState = 0;
    *outIsHost       = 0;
    *outMemberCount  = 0;
    *outMaxPublic    = 0;
    *outOpenPublic   = 0;
    *outWaiting      = 0;
    *outIdsLen       = 0;
    if (outIdsBuf && idsCap > 0) outIdsBuf[0] = '\0';

    if (!ScanSC2Binary() || subAddr < 0x10000ULL) return 0;
    uint8_t* sub = (uint8_t*)subAddr;
    *outWaiting = (sub[0xe9] != 0) ? 1 : 0;

    void* gi = g_FnGetGI(sub);
    if (!gi) return 1;
    void* eos = g_FnGetEOS(gi);
    if (!eos) return 1;

    SharedPtr sess = { NULL, NULL };
    void** eosVtbl = *(void***)eos;
    ((Fn_GetSessionInterface)(eosVtbl[0x20 / 8]))(eos, &sess);
    if (!sess.ptr) {
        if (sess.refCtrl) g_FnReleaseRef(sess.refCtrl);
        return 1;
    }

    uint32_t tmpName[2] = { 0, 0 };
    uint32_t* pName = g_FnFName(tmpName, ENAME_GAME_SESSION);
    uint64_t gameSessionFName = (uint64_t)(pName[0]);

    void** sessVtbl = *(void***)sess.ptr;
    uint8_t* namedSess = (uint8_t*)((Fn_GetNamedSession)(sessVtbl[0x20 / 8]))(sess.ptr, gameSessionFName);
    if (namedSess) {
        *outInSession    = 1;
        *outSessionState = *(int32_t*)(namedSess + 0x148);
        *outIsHost       = (namedSess[0x124] != 0) ? 1 : 0;
        *outMaxPublic    = *(int32_t*)(namedSess + 0x30);
        *outOpenPublic   = *(int32_t*)(namedSess + 0x114);

        int32_t arrayNum = *(int32_t*)(namedSess + 0xb8);
        int32_t numFree  = *(int32_t*)(namedSess + 0xe4);
        int32_t memCnt   = arrayNum - numFree;
        if (memCnt < 0) memCnt = 0;
        *outMemberCount  = memCnt;

        /* Walk SessionSettings.MemberSettings TSparseArray (namedSess + 0xb0, stride 0x68) for exact member UID hashes */
        uint8_t* dataPtr  = *(uint8_t**)(namedSess + 0xb0);
        uint32_t* secBits = *(uint32_t**)(namedSess + 0xd0);
        uint32_t* bits    = secBits ? secBits : (uint32_t*)(namedSess + 0xc0);
        int32_t numBits   = *(int32_t*)(namedSess + 0xd8);
        void* ownerUid    = *(void**)(namedSess + 0x08);
        size_t pos        = 0;

        if (outIdsBuf && idsCap >= 16 && dataPtr && arrayNum > 0 && numBits > 0) {
            int32_t limit = arrayNum;
            if (limit > numBits) limit = numBits;
            if (limit > 64) limit = 64;
            for (int32_t i = 0; i < limit; ++i) {
                if ((bits[i >> 5] & (1u << (i & 31))) == 0) continue;
                void* uid = *(void**)(dataPtr + (size_t)i * 0x68);
                if (!uid) continue;
                void** uidVtbl = *(void***)uid;
                if (!uidVtbl || !uidVtbl[0x40 / 8]) continue;
                uint32_t h = ((Fn_UidGetHash)(uidVtbl[0x40 / 8]))(uid);

                int isOwner = 0;
                if (ownerUid) {
                    if (uid == ownerUid) {
                        isOwner = 1;
                    } else {
                        void** ownVtbl = *(void***)ownerUid;
                        if (ownVtbl && ownVtbl[0]) {
                            isOwner = (((Fn_UidEquals)(ownVtbl[0]))(ownerUid, uid) != 0) ? 1 : 0;
                        }
                    }
                }

                if (pos > 0 && pos + 1 < idsCap) {
                    outIdsBuf[pos++] = ',';
                }
                if (isOwner && pos + 2 < idsCap) {
                    outIdsBuf[pos++] = 'H';
                    outIdsBuf[pos++] = ':';
                }
                AppendHexU32(outIdsBuf, idsCap, &pos, h);
            }
            *outIdsLen = pos;
        }
    }

    if (sess.refCtrl) g_FnReleaseRef(sess.refCtrl);
    return 1;
}

static int DoUpdateLobbySession(uintptr_t subAddr, int setStarted, int32_t startedVal, int setClosed, int32_t closedVal, int setMaxPublic, int32_t maxPublicVal, const char* utf8RoomName, size_t utf8Len) {
    if (!ScanSC2Binary() || subAddr < 0x10000ULL) return 0;
    if (!setStarted && !setClosed && !setMaxPublic && (!utf8RoomName || utf8Len == 0)) return 0;
    void* sub = (void*)subAddr;

    uint64_t sc2StartedFName = setStarted ? *g_SC2StartedFNamePtr : 0;
    if (setStarted && sc2StartedFName == 0) return 0;

    uint64_t sc2ClosedFName = (setClosed && g_SC2ClosedFNamePtr) ? *g_SC2ClosedFNamePtr : 0;
    if (setClosed && sc2ClosedFName == 0) return 0;

    uint64_t sc2RoomNameFName = (utf8RoomName && utf8Len > 0) ? *g_SC2RoomNameFNamePtr : 0;
    if (utf8RoomName && utf8Len > 0 && sc2RoomNameFName == 0) return 0;

    uint16_t wbuf[128];
    UEFString fstr = { NULL, 0, 0 };
    if (utf8RoomName && utf8Len > 0) {
        if (utf8Len > 380) utf8Len = 380;
        int wlen = MultiByteToWideChar(CP_UTF8, 0, utf8RoomName, (int)utf8Len, (LPWSTR)wbuf, 127);
        if (wlen <= 0) return 0;
        wbuf[wlen] = 0;
        fstr.Data     = wbuf;
        fstr.ArrayNum = wlen + 1;
        fstr.ArrayMax = wlen + 1;
    }

    void* gi = g_FnGetGI(sub);
    if (!gi) return 0;
    void* eos = g_FnGetEOS(gi);
    if (!eos) return 0;

    SharedPtr sess = { NULL, NULL };
    void** eosVtbl = *(void***)eos;
    ((Fn_GetSessionInterface)(eosVtbl[0x20 / 8]))(eos, &sess);
    if (!sess.ptr) {
        if (sess.refCtrl) g_FnReleaseRef(sess.refCtrl);
        return 0;
    }

    uint32_t tmpName[2] = { 0, 0 };
    uint32_t* pName = g_FnFName(tmpName, ENAME_GAME_SESSION);
    uint64_t gameSessionFName = (uint64_t)(pName[0]);

    void** sessVtbl = *(void***)sess.ptr;
    uint8_t* namedSess = (uint8_t*)((Fn_GetNamedSession)(sessVtbl[0x20 / 8]))(sess.ptr, gameSessionFName);
    if (!namedSess) {
        if (sess.refCtrl) g_FnReleaseRef(sess.refCtrl);
        return 0;
    }
    /* Refuse UpdateSession if not Host or while EOS CreateLobby (state=1) / Destroy (state=7) is in flight! */
    int32_t sessState = *(int32_t*)(namedSess + 0x148);
    if (namedSess[0x124] == 0 || sessState <= 1 || sessState >= 7) {
        if (sess.refCtrl) g_FnReleaseRef(sess.refCtrl);
        return 0;
    }

    void* origSettings = ((Fn_GetSessionSettings)(sessVtbl[0x380 / 8]))(sess.ptr, gameSessionFName);
    if (!origSettings) {
        if (sess.refCtrl) g_FnReleaseRef(sess.refCtrl);
        return 0;
    }

    uint8_t settingsBuf[0x180];
    memset(settingsBuf, 0, sizeof(settingsBuf));
    g_FnCopySet(settingsBuf, origSettings);

    if (setMaxPublic) {
        int32_t clamped = maxPublicVal;
        if (clamped < 2) clamped = 2;
        if (clamped > 64) clamped = 64;
        /* FOnlineSessionSettings::NumPublicConnections is at +0x08 (verified in CreateLobbyInternal & FNamedOnlineSession+0x30) */
        *(int32_t*)(settingsBuf + 0x08) = clamped;
    }
    int32_t vStart = (startedVal != 0) ? 1 : 0;
    if (setStarted) {
        g_FnSetInt(settingsBuf, sc2StartedFName, &vStart, 3 /* EOnlineDataAdvertisementType::ViaOnlineService */);
    }
    int32_t vClose = (closedVal != 0) ? 1 : 0;
    if (setClosed) {
        g_FnSetInt(settingsBuf, sc2ClosedFName, &vClose, 3 /* EOnlineDataAdvertisementType::ViaOnlineService */);
    }
    if (fstr.Data != NULL) {
        g_FnSetStr(settingsBuf, sc2RoomNameFName, &fstr, 3 /* EOnlineDataAdvertisementType::ViaOnlineService */);
    }

    uint8_t ok = ((Fn_UpdateSession)(sessVtbl[0x98 / 8]))(sess.ptr, gameSessionFName, settingsBuf, 1);

    DestroyCopiedSessionSettings(settingsBuf);
    if (sess.refCtrl) g_FnReleaseRef(sess.refCtrl);

    if (ok && setStarted) {
        *((uint8_t*)sub + 0xe9) = (vStart == 0 && !setClosed) ? 1 : 0;
        if (vStart != 0 && !setClosed && g_OffRoomGameStarted != 0) {
            *((uint8_t*)sub + g_OffRoomGameStarted) = 1;
        }
    }
    return ok != 0;
}

static int DoDestroyLobbySilent(uintptr_t subAddr) {
    if (!ScanSC2Binary() || subAddr < 0x10000ULL) return 0;
    uint8_t* sub = (uint8_t*)subAddr;

    sub[0xe9]  = 0; /* bWaitingInRoom */
    sub[0x120] = 0; /* bWasClientLeaving */
    sub[0x121] = 0; /* bWasHostLeaving */
    sub[0x122] = 0; /* bPendingDestroy */
    if (g_OffHadGuestJoin != 0) sub[g_OffHadGuestJoin] = 0;
    if (g_OffLeaveMatch != 0)   sub[g_OffLeaveMatch]   = 0;

    g_FnDestroySession(sub);
    return 1;
}

static int DoCloseLobbyNow(uintptr_t subAddr) {
    if (!ScanSC2Binary() || subAddr < 0x10000ULL) return 0;
    /* Atomically mark SC2_STARTED=1 & SC2_CLOSED=1 so room vanishes immediately, then leave/destroy lobby without 1.0s timer delay */
    if (g_SC2ClosedFNamePtr) {
        DoUpdateLobbySession(subAddr, 1, 1, 1, 1, 0, 0, NULL, 0);
    } else {
        DoUpdateLobbySession(subAddr, 1, 1, 0, 0, 0, 0, NULL, 0);
    }
    return DoDestroyLobbySilent(subAddr);
}

static int DoSetMultiplayerMapSeed(uintptr_t giAddr, int32_t seed, int bDeadbody) {
    if (!ScanSC2Binary() || !g_MapSyncReady || giAddr < 0x10000ULL) return 0;
    uint8_t* sub = (uint8_t*)g_FnGetMapSeedSub((void*)giAddr);
    if (!sub) return 0;
    *(int32_t*)(sub + 0x34) = seed;
    *(uint8_t*)(sub + 0x38) = bDeadbody ? 1 : 0;
    *(uint8_t*)(sub + 0x30) = 1;
    return 1;
}

static int DoGetMultiplayerMapSeed(uintptr_t giAddr, int* outHasSeed, int32_t* outSeed, int* outDeadbody) {
    *outHasSeed = 0;
    *outSeed = 0;
    *outDeadbody = 0;
    if (!ScanSC2Binary() || !g_MapSyncReady || giAddr < 0x10000ULL) return 0;
    uint8_t* sub = (uint8_t*)g_FnGetMapSeedSub((void*)giAddr);
    if (!sub) return 0;
    *outHasSeed  = (*(uint8_t*)(sub + 0x30) != 0) ? 1 : 0;
    *outSeed     = *(int32_t*)(sub + 0x34);
    *outDeadbody = (*(uint8_t*)(sub + 0x38) != 0) ? 1 : 0;
    return 1;
}

/* Exports GameInstance->CurrentCustomgameSeting using UE 5.8's own FProperty::ExportText_Internal (vtable +0xe0),
 * producing byte-identical text to SC2_BroadcastLoadLevelStream! Caller frees *outUtf8 via HeapFree. */
static int DoExportCustomGameSetting(uintptr_t giAddr, char** outUtf8, size_t* outLen) {
    *outUtf8 = NULL;
    *outLen = 0;
    if (!ScanSC2Binary() || !g_MapSyncReady || giAddr < 0x10000ULL) return 0;

    uint8_t* gi = (uint8_t*)giAddr;
    void* uclass = *(void**)(gi + 0x10); /* UObjectBase::ClassPrivate */
    if (!uclass) return 0;

    static const uint16_t kPropName[] = {
        'C','u','r','r','e','n','t','C','u','s','t','o','m','g','a','m','e','S','e','t','i','n','g',0
    };
    uint64_t fnameVal = 0;
    g_FnFNameWStr(&fnameVal, kPropName);
    if (fnameVal == 0) return 0;

    uint8_t* prop = (uint8_t*)g_FnFindProp(uclass, fnameVal);
    if (!prop) return 0;

    /* Verify FStructProperty (CASTCLASS bit 20, exact match to InvokeLoadLevelStream 0x4cecf8a) */
    uint8_t* fclass = *(uint8_t**)(prop + 0x08);
    if (!fclass) return 0;
    if (((*(uint32_t*)(fclass + 0x20)) & (1u << 20)) == 0) return 0;

    int32_t propOffset = *(int32_t*)(prop + 0x44); /* FProperty::Offset_Internal */
    if (propOffset <= 0 || propOffset > 0x10000) return 0;

    UEFString outFStr = { NULL, 0, 0 };
    void** propVtbl = *(void***)prop;
    /* Pass DefaultValue = PropertyValue (gi + propOffset) with bIsContainer=0 so FProperty::ExportText_Direct
     * skips Identical(val, NULL) and exports 100% of 0/false/default fields (6x6 MapAreaSize=0, false gimmicks, etc.)! */
    ((Fn_ExportTextInternal)(propVtbl[0xe0 / 8]))(
        prop, &outFStr, gi + propOffset, 0, gi + propOffset, NULL, 0, NULL
    );

    if (!outFStr.Data || outFStr.ArrayNum <= 1) {
        if (outFStr.Data) g_FnFree(outFStr.Data);
        return 0;
    }

    int wcharCount = outFStr.ArrayNum - 1; /* exclude NUL terminator */
    int utf8Bytes = WideCharToMultiByte(CP_UTF8, 0, (LPCWSTR)outFStr.Data, wcharCount, NULL, 0, NULL, NULL);
    if (utf8Bytes <= 0) {
        g_FnFree(outFStr.Data);
        return 0;
    }

    char* buf = (char*)HeapAlloc(GetProcessHeap(), 0, (size_t)utf8Bytes + 1);
    if (!buf) {
        g_FnFree(outFStr.Data);
        return 0;
    }

    int written = WideCharToMultiByte(CP_UTF8, 0, (LPCWSTR)outFStr.Data, wcharCount, buf, utf8Bytes, NULL, NULL);
    g_FnFree(outFStr.Data);
    if (written <= 0) {
        HeapFree(GetProcessHeap(), 0, buf);
        return 0;
    }

    buf[written] = '\0';
    *outUtf8 = buf;
    *outLen = (size_t)written;
    return 1;
}

/* ============================================================================
 * 2b. Non-Blocking Async WinHTTP Korean Translator (Dynamic winhttp.dll + Cache)
 * ========================================================================== */
typedef void* HINTERNET_WH;
typedef HINTERNET_WH (WINAPI *Fn_WinHttpOpen)(const uint16_t* ua, DWORD accessType, const uint16_t* proxy, const uint16_t* bypass, DWORD flags);
typedef BOOL         (WINAPI *Fn_WinHttpSetTimeouts)(HINTERNET_WH h, int resolveMs, int connectMs, int sendMs, int recvMs);
typedef HINTERNET_WH (WINAPI *Fn_WinHttpConnect)(HINTERNET_WH hSess, const uint16_t* host, uint16_t port, DWORD reserved);
typedef HINTERNET_WH (WINAPI *Fn_WinHttpOpenRequest)(HINTERNET_WH hConn, const uint16_t* verb, const uint16_t* path, const uint16_t* ver, const uint16_t* ref, const uint16_t** accept, DWORD flags);
typedef BOOL         (WINAPI *Fn_WinHttpSendRequest)(HINTERNET_WH hReq, const uint16_t* hdrs, DWORD hdrLen, void* opt, DWORD optLen, DWORD totalLen, uintptr_t ctx);
typedef BOOL         (WINAPI *Fn_WinHttpReceiveResponse)(HINTERNET_WH hReq, void* reserved);
typedef BOOL         (WINAPI *Fn_WinHttpQueryDataAvailable)(HINTERNET_WH hReq, DWORD* outAvail);
typedef BOOL         (WINAPI *Fn_WinHttpReadData)(HINTERNET_WH hReq, void* buf, DWORD toRead, DWORD* outRead);
typedef BOOL         (WINAPI *Fn_WinHttpCloseHandle)(HINTERNET_WH h);
typedef BOOL         (WINAPI *Fn_WinHttpSetOption)(HINTERNET_WH h, DWORD opt, LPVOID buf, DWORD len);
typedef BOOL         (WINAPI *Fn_WinHttpQueryHeaders)(HINTERNET_WH hReq, DWORD infoLevel, const uint16_t* name, LPVOID buf, LPDWORD bufLen, LPDWORD idx);

#define SC2_WINHTTP_ACCESS_AUTO            4U
#define SC2_WINHTTP_ACCESS_DEFAULT         0U
#define SC2_WINHTTP_FLAG_SECURE            0x00800000U
#define SC2_WINHTTP_OPT_DISABLE_FEATURE    63U
#define SC2_WINHTTP_DISABLE_REDIRECTS      0x00000002U
#define SC2_WINHTTP_QUERY_LOCATION         33U

static HMODULE                     g_hWinHttp = NULL;
static Fn_WinHttpOpen              pWinHttpOpen = NULL;
static Fn_WinHttpSetTimeouts       pWinHttpSetTimeouts = NULL;
static Fn_WinHttpConnect           pWinHttpConnect = NULL;
static Fn_WinHttpOpenRequest       pWinHttpOpenRequest = NULL;
static Fn_WinHttpSendRequest       pWinHttpSendRequest = NULL;
static Fn_WinHttpReceiveResponse   pWinHttpReceiveResponse = NULL;
static Fn_WinHttpQueryDataAvailable pWinHttpQueryAvail = NULL;
static Fn_WinHttpReadData          pWinHttpReadData = NULL;
static Fn_WinHttpCloseHandle       pWinHttpClose = NULL;
static Fn_WinHttpSetOption         pWinHttpSetOption = NULL;
static Fn_WinHttpQueryHeaders      pWinHttpQueryHeaders = NULL;
static int                         g_WinHttpLoaded = 0;

static int EnsureWinHttpLoaded(void) {
    if (g_WinHttpLoaded != 0) return g_WinHttpLoaded > 0;
    g_hWinHttp = LoadLibraryA("winhttp.dll");
    if (!g_hWinHttp) {
        g_WinHttpLoaded = -1;
        return 0;
    }
    pWinHttpOpen            = (Fn_WinHttpOpen)             GetProcAddress(g_hWinHttp, "WinHttpOpen");
    pWinHttpSetTimeouts     = (Fn_WinHttpSetTimeouts)      GetProcAddress(g_hWinHttp, "WinHttpSetTimeouts");
    pWinHttpConnect         = (Fn_WinHttpConnect)          GetProcAddress(g_hWinHttp, "WinHttpConnect");
    pWinHttpOpenRequest     = (Fn_WinHttpOpenRequest)      GetProcAddress(g_hWinHttp, "WinHttpOpenRequest");
    pWinHttpSendRequest     = (Fn_WinHttpSendRequest)      GetProcAddress(g_hWinHttp, "WinHttpSendRequest");
    pWinHttpReceiveResponse = (Fn_WinHttpReceiveResponse)  GetProcAddress(g_hWinHttp, "WinHttpReceiveResponse");
    pWinHttpQueryAvail      = (Fn_WinHttpQueryDataAvailable)GetProcAddress(g_hWinHttp, "WinHttpQueryDataAvailable");
    pWinHttpReadData        = (Fn_WinHttpReadData)         GetProcAddress(g_hWinHttp, "WinHttpReadData");
    pWinHttpClose           = (Fn_WinHttpCloseHandle)      GetProcAddress(g_hWinHttp, "WinHttpCloseHandle");
    pWinHttpSetOption       = (Fn_WinHttpSetOption)        GetProcAddress(g_hWinHttp, "WinHttpSetOption");
    pWinHttpQueryHeaders    = (Fn_WinHttpQueryHeaders)     GetProcAddress(g_hWinHttp, "WinHttpQueryHeaders");
    if (pWinHttpOpen && pWinHttpSetTimeouts && pWinHttpConnect && pWinHttpOpenRequest &&
        pWinHttpSendRequest && pWinHttpReceiveResponse && pWinHttpQueryAvail &&
        pWinHttpReadData && pWinHttpClose) {
        g_WinHttpLoaded = 1;
        return 1;
    }
    g_WinHttpLoaded = -1;
    return 0;
}

static uint64_t HashUtf8Fnv1a(const char* s, size_t len) {
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < len; ++i) {
        h ^= (uint8_t)s[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static void AppendUtf8Codepoint(char* out, size_t cap, size_t* pos, uint32_t cp) {
    if (cp <= 0x7FU) {
        if (*pos + 1 < cap) out[(*pos)++] = (char)cp;
    } else if (cp <= 0x7FFU) {
        if (*pos + 2 < cap) {
            out[(*pos)++] = (char)(0xC0U | (cp >> 6));
            out[(*pos)++] = (char)(0x80U | (cp & 0x3FU));
        }
    } else if (cp <= 0xFFFFU) {
        if (*pos + 3 < cap) {
            out[(*pos)++] = (char)(0xE0U | (cp >> 12));
            out[(*pos)++] = (char)(0x80U | ((cp >> 6) & 0x3FU));
            out[(*pos)++] = (char)(0x80U | (cp & 0x3FU));
        }
    } else if (cp <= 0x10FFFFU) {
        if (*pos + 4 < cap) {
            out[(*pos)++] = (char)(0xF0U | (cp >> 18));
            out[(*pos)++] = (char)(0x80U | ((cp >> 12) & 0x3FU));
            out[(*pos)++] = (char)(0x80U | ((cp >> 6) & 0x3FU));
            out[(*pos)++] = (char)(0x80U | (cp & 0x3FU));
        }
    }
    if (*pos < cap) out[*pos] = '\0';
}

static int HexDigitVal(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static int ParseHex4(const char* p, uint32_t* outVal) {
    uint32_t v = 0;
    for (int i = 0; i < 4; ++i) {
        int d = HexDigitVal(p[i]);
        if (d < 0) return 0;
        v = (v << 4) | (uint32_t)d;
    }
    *outVal = v;
    return 1;
}

/* Parses a JSON string literal starting at *pp == '"' and appends decoded UTF-8 into out/pos. Advances *pp past closing '"'. */
static int ParseJsonStringAppend(const char** pp, const char* end, char* out, size_t cap, size_t* pos) {
    const char* p = *pp;
    if (p >= end || *p != '"') return 0;
    p++;
    while (p < end) {
        char c = *p++;
        if (c == '"') {
            *pp = p;
            if (*pos < cap) out[*pos] = '\0';
            return 1;
        }
        if (c == '\\') {
            if (p >= end) return 0;
            char esc = *p++;
            switch (esc) {
                case '"':  if (*pos + 1 < cap) out[(*pos)++] = '"';  break;
                case '\\': if (*pos + 1 < cap) out[(*pos)++] = '\\'; break;
                case '/':  if (*pos + 1 < cap) out[(*pos)++] = '/';  break;
                case 'b':  if (*pos + 1 < cap) out[(*pos)++] = '\b'; break;
                case 'f':  if (*pos + 1 < cap) out[(*pos)++] = '\f'; break;
                case 'n':  if (*pos + 1 < cap) out[(*pos)++] = ' ';  break;
                case 'r':  break;
                case 't':  if (*pos + 1 < cap) out[(*pos)++] = ' ';  break;
                case 'u': {
                    uint32_t u1 = 0;
                    if (p + 4 <= end && ParseHex4(p, &u1)) {
                        p += 4;
                        if (u1 >= 0xD800U && u1 <= 0xDBFFU && p + 6 <= end && p[0] == '\\' && p[1] == 'u') {
                            uint32_t u2 = 0;
                            if (ParseHex4(p + 2, &u2) && u2 >= 0xDC00U && u2 <= 0xDFFFU) {
                                p += 6;
                                uint32_t cp = 0x10000U + (((u1 - 0xD800U) << 10) | (u2 - 0xDC00U));
                                AppendUtf8Codepoint(out, cap, pos, cp);
                                break;
                            }
                        }
                        AppendUtf8Codepoint(out, cap, pos, u1);
                    }
                    break;
                }
                default:
                    if (*pos + 1 < cap) out[(*pos)++] = esc;
                    break;
            }
        } else {
            if (*pos + 1 < cap) out[(*pos)++] = c;
        }
    }
    return 0;
}

static void SkipJsonString(const char** pp, const char* end) {
    const char* p = *pp;
    if (p >= end || *p != '"') return;
    p++;
    while (p < end) {
        char c = *p++;
        if (c == '\\') { if (p < end) p++; }
        else if (c == '"') break;
    }
    *pp = p;
}

static void DecodeHtmlEntitiesInPlace(char* s) {
    char* r = s;
    char* w = s;
    while (*r) {
        if (*r == '&') {
            if (strncmp(r, "&quot;", 6) == 0) { *w++ = '"'; r += 6; continue; }
            if (strncmp(r, "&apos;", 6) == 0) { *w++ = '\''; r += 6; continue; }
            if (strncmp(r, "&#39;", 5) == 0)  { *w++ = '\''; r += 5; continue; }
            if (strncmp(r, "&amp;", 5) == 0)  { *w++ = '&'; r += 5; continue; }
            if (strncmp(r, "&lt;", 4) == 0)   { *w++ = '<'; r += 4; continue; }
            if (strncmp(r, "&gt;", 4) == 0)   { *w++ = '>'; r += 4; continue; }
        }
        *w++ = *r++;
    }
    *w = '\0';
}

/* Finds a JSON object field value after "key": (skipping strings) inside [start, end). */
static const char* FindJsonKeyVal(const char* start, const char* end, const char* key) {
    size_t klen = strlen(key);
    const char* p = start;
    while (p < end) {
        if (*p == '"') {
            const char* ks = p + 1;
            const char* scan = p;
            SkipJsonString(&scan, end);
            const char* ke = (scan > ks) ? (scan - 1) : ks;
            p = scan;
            if ((size_t)(ke - ks) == klen && memcmp(ks, key, klen) == 0) {
                while (p < end && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) p++;
                if (p < end && *p == ':') {
                    p++;
                    while (p < end && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) p++;
                    return p;
                }
            }
        } else {
            p++;
        }
    }
    return NULL;
}

/* Parses MyMemory API JSON:
 *   {"responseData":{"translatedText":"...","detectedLanguage":"ja"},"responseStatus":200,...} */
static int ParseMyMemoryJson(const char* json, size_t jsonLen, const char* fallbackLang, char* outKo, size_t koCap, char* outLang, size_t langCap) {
    outKo[0] = '\0';
    outLang[0] = '\0';
    const char* end = json + jsonLen;

    /* 1. Verify responseStatus == 200 (accepts 200 or "200") */
    const char* stVal = FindJsonKeyVal(json, end, "responseStatus");
    if (!stVal) return 0;
    if (*stVal == '"') stVal++;
    int statusNum = 0;
    while (stVal < end && *stVal >= '0' && *stVal <= '9') {
        statusNum = statusNum * 10 + (*stVal - '0');
        stVal++;
    }
    if (statusNum != 200) return 0;

    /* 2. Locate responseData object */
    const char* rdVal = FindJsonKeyVal(json, end, "responseData");
    if (!rdVal || *rdVal != '{') return 0;

    /* 3. Extract translatedText */
    const char* trVal = FindJsonKeyVal(rdVal, end, "translatedText");
    if (!trVal || *trVal != '"') return 0;
    size_t koPos = 0;
    const char* tp = trVal;
    if (!ParseJsonStringAppend(&tp, end, outKo, koCap, &koPos) || koPos == 0) return 0;
    DecodeHtmlEntitiesInPlace(outKo);
    koPos = strlen(outKo);
    while (koPos > 0 && (outKo[koPos - 1] == ' ' || outKo[koPos - 1] == '\t' || outKo[koPos - 1] == '\r' || outKo[koPos - 1] == '\n')) {
        outKo[--koPos] = '\0';
    }
    if (koPos == 0) return 0;
    if (strncmp(outKo, "MYMEMORY WARNING", 16) == 0 ||
        strncmp(outKo, "PLEASE SELECT TWO", 17) == 0 ||
        strncmp(outKo, "INVALID LANGUAGE", 16) == 0) {
        outKo[0] = '\0';
        return 0;
    }

    /* 4. Extract detectedLanguage (optional; fallback to hint if explicit ja|ko was used) */
    const char* dlVal = FindJsonKeyVal(rdVal, end, "detectedLanguage");
    if (dlVal && *dlVal == '"') {
        size_t lpos = 0;
        const char* lp = dlVal;
        ParseJsonStringAppend(&lp, end, outLang, langCap, &lpos);
    }
    if (outLang[0] == '\0' && fallbackLang && fallbackLang[0]) {
        strncpy(outLang, fallbackLang, langCap - 1);
        outLang[langCap - 1] = '\0';
    }
    return 1;
}

/* Quick UTF-8 script scans for unambiguous source language hints */
static int ContainsHangul(const char* s) {
    const uint8_t* p = (const uint8_t*)s;
    while (*p) {
        if ((p[0] & 0xF0U) == 0xE0U && p[1] && p[2]) {
            uint32_t cp = (((uint32_t)(p[0] & 0x0FU)) << 12) |
                          (((uint32_t)(p[1] & 0x3FU)) << 6)  |
                          ((uint32_t)(p[2] & 0x3FU));
            if ((cp >= 0xAC00U && cp <= 0xD7A3U) || (cp >= 0x3131U && cp <= 0x318EU) || (cp >= 0x1100U && cp <= 0x11FFU)) {
                return 1;
            }
            p += 3;
        } else if ((p[0] & 0xE0U) == 0xC0U && p[1]) {
            p += 2;
        } else if ((p[0] & 0xF8U) == 0xF0U && p[1] && p[2] && p[3]) {
            p += 4;
        } else {
            p += 1;
        }
    }
    return 0;
}

static int ContainsJapaneseKana(const char* s) {
    const uint8_t* p = (const uint8_t*)s;
    while (*p) {
        if ((p[0] & 0xF0U) == 0xE0U && p[1] && p[2]) {
            uint32_t cp = (((uint32_t)(p[0] & 0x0FU)) << 12) |
                          (((uint32_t)(p[1] & 0x3FU)) << 6)  |
                          ((uint32_t)(p[2] & 0x3FU));
            if ((cp >= 0x3040U && cp <= 0x30FFU) || (cp >= 0x31F0U && cp <= 0x31FFU) || (cp >= 0xFF65U && cp <= 0xFF9FU)) {
                return 1;
            }
            p += 3;
        } else if ((p[0] & 0xE0U) == 0xC0U && p[1]) {
            p += 2;
        } else if ((p[0] & 0xF8U) == 0xF0U && p[1] && p[2] && p[3]) {
            p += 4;
        } else {
            p += 1;
        }
    }
    return 0;
}

static int IsPureAsciiWithLetters(const char* s) {
    int letters = 0;
    const uint8_t* p = (const uint8_t*)s;
    while (*p) {
        if (*p >= 0x80U) return 0;
        if ((*p >= 'A' && *p <= 'Z') || (*p >= 'a' && *p <= 'z')) letters++;
        p++;
    }
    return letters >= 2;
}

static void NormalizeTargetLang(const char* raw, char* out, size_t cap) {
    if (!out || cap < 8) return;
    if (!raw || !raw[0]) {
        strncpy(out, "ko", cap - 1); out[cap - 1] = '\0';
        return;
    }
    char lo[16];
    size_t n = 0;
    for (size_t i = 0; raw[i] && n + 1 < sizeof(lo); ++i) {
        char c = raw[i];
        if (c >= 'A' && c <= 'Z') c = (char)(c - 'A' + 'a');
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
            lo[n++] = (c == '_') ? '-' : c;
        }
    }
    lo[n] = '\0';
    if (strcmp(lo, "ko") == 0 || strncmp(lo, "ko-", 3) == 0) {
        strncpy(out, "ko", cap - 1);
    } else if (strcmp(lo, "en") == 0 || strncmp(lo, "en-", 3) == 0) {
        strncpy(out, "en", cap - 1);
    } else if (strcmp(lo, "ja") == 0 || strcmp(lo, "jp") == 0 || strncmp(lo, "ja-", 3) == 0) {
        strncpy(out, "ja", cap - 1);
    } else if (strcmp(lo, "zh-tw") == 0 || strcmp(lo, "zh-hk") == 0 || strcmp(lo, "zh-hant") == 0) {
        strncpy(out, "zh-TW", cap - 1);
    } else if (strcmp(lo, "zh") == 0 || strcmp(lo, "zh-cn") == 0 || strcmp(lo, "zh-hans") == 0 || strncmp(lo, "zh-", 3) == 0) {
        strncpy(out, "zh-CN", cap - 1);
    } else if (n >= 2) {
        strncpy(out, lo, cap - 1);
    } else {
        strncpy(out, "ko", cap - 1);
    }
    out[cap - 1] = '\0';
}

static uint64_t HashTranslateKey(const char* target, const char* orig, size_t origLen) {
    uint64_t h = 1469598103934665603ULL;
    for (size_t i = 0; target[i]; ++i) {
        h ^= (uint8_t)target[i];
        h *= 1099511628211ULL;
    }
    h ^= 0xFFU;
    h *= 1099511628211ULL;
    for (size_t i = 0; i < origLen; ++i) {
        h ^= (uint8_t)orig[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static int PerformTranslateToLang(const char* utf8Text, const char* targetLang, char* outText, size_t outCap, char* outSrcLang, size_t langCap) {
    outText[0] = '\0';
    outSrcLang[0] = '\0';
    if (!EnsureWinHttpLoaded() || !utf8Text || !utf8Text[0]) return 0;

    char normTarget[16];
    NormalizeTargetLang(targetLang, normTarget, sizeof(normTarget));

    int hasKo = ContainsHangul(utf8Text);
    int hasJa = ContainsJapaneseKana(utf8Text);
    const char* srcLang = "Autodetect";
    const char* fallbackLang = "auto";
    if (hasKo && !hasJa) {
        srcLang = "ko";
        fallbackLang = "ko";
    } else if (hasJa && !hasKo) {
        srcLang = "ja";
        fallbackLang = "ja";
    } else if (strcmp(normTarget, "en") != 0 && IsPureAsciiWithLetters(utf8Text)) {
        srcLang = "en";
        fallbackLang = "en";
    }

    /* Short-circuit when unambiguous detected source already matches target */
    if ((strcmp(srcLang, "ko") == 0 && strcmp(normTarget, "ko") == 0) ||
        (strcmp(srcLang, "ja") == 0 && strcmp(normTarget, "ja") == 0)) {
        strncpy(outText, utf8Text, outCap - 1); outText[outCap - 1] = '\0';
        strncpy(outSrcLang, srcLang, langCap - 1); outSrcLang[langCap - 1] = '\0';
        return 1;
    }

    char pairSuffix[64];
    size_t ps = 0;
    static const char kLp[] = "&langpair=";
    for (size_t i = 0; kLp[i] && ps + 1 < sizeof(pairSuffix); ++i) pairSuffix[ps++] = kLp[i];
    for (size_t i = 0; srcLang[i] && ps + 1 < sizeof(pairSuffix); ++i) pairSuffix[ps++] = srcLang[i];
    if (ps + 3 < sizeof(pairSuffix)) { pairSuffix[ps++] = '%'; pairSuffix[ps++] = '7'; pairSuffix[ps++] = 'C'; }
    for (size_t i = 0; normTarget[i] && ps + 1 < sizeof(pairSuffix); ++i) pairSuffix[ps++] = normTarget[i];
    pairSuffix[ps] = '\0';

    /* Build UTF-16 URL path with UTF-8 percent-encoding for MyMemory official REST API */
    static const char kPrefix[] = "/get?q=";
    static const char kHex[] = "0123456789ABCDEF";
    uint16_t wpath[2048];
    size_t wp = 0;
    for (size_t i = 0; kPrefix[i] && wp < 2000; ++i) {
        wpath[wp++] = (uint16_t)(uint8_t)kPrefix[i];
    }
    for (size_t i = 0; utf8Text[i] && wp + 48 < 2046; ++i) {
        uint8_t b = (uint8_t)utf8Text[i];
        if ((b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') ||
            (b >= '0' && b <= '9') || b == '-' || b == '_' || b == '.' || b == '~') {
            wpath[wp++] = (uint16_t)b;
        } else {
            wpath[wp++] = '%';
            wpath[wp++] = (uint16_t)kHex[(b >> 4) & 0xFU];
            wpath[wp++] = (uint16_t)kHex[b & 0xFU];
        }
    }
    for (size_t i = 0; pairSuffix[i] && wp + 1 < 2047; ++i) {
        wpath[wp++] = (uint16_t)(uint8_t)pairSuffix[i];
    }
    wpath[wp] = 0;

    static const uint16_t kUA[]   = { 'S','C','2','C','u','s','t','o','m','M','a','r','a','t','h','o','n','M','o','d','/','1','.','9',0 };
    static const uint16_t kHost[] = { 'a','p','i','.','m','y','m','e','m','o','r','y','.','t','r','a','n','s','l','a','t','e','d','.','n','e','t',0 };
    static const uint16_t kVerb[] = { 'G','E','T',0 };

    HINTERNET_WH hSess = pWinHttpOpen(kUA, SC2_WINHTTP_ACCESS_AUTO, NULL, NULL, 0);
    if (!hSess) {
        hSess = pWinHttpOpen(kUA, SC2_WINHTTP_ACCESS_DEFAULT, NULL, NULL, 0);
    }
    if (!hSess) return 0;

    pWinHttpSetTimeouts(hSess, 3500, 3500, 3500, 5000);

    int ok = 0;
    HINTERNET_WH hConn = pWinHttpConnect(hSess, kHost, 443, 0);
    if (hConn) {
        HINTERNET_WH hReq = pWinHttpOpenRequest(hConn, kVerb, wpath, NULL, NULL, NULL, SC2_WINHTTP_FLAG_SECURE);
        if (hReq) {
            if (pWinHttpSendRequest(hReq, NULL, 0, NULL, 0, 0, 0) &&
                pWinHttpReceiveResponse(hReq, NULL)) {
                char respBuf[16384];
                size_t total = 0;
                for (;;) {
                    DWORD avail = 0;
                    if (!pWinHttpQueryAvail(hReq, &avail) || avail == 0) break;
                    DWORD room = (DWORD)(sizeof(respBuf) - 1 - total);
                    if (room == 0) break;
                    if (avail > room) avail = room;
                    DWORD got = 0;
                    if (!pWinHttpReadData(hReq, respBuf + total, avail, &got) || got == 0) break;
                    total += (size_t)got;
                }
                respBuf[total] = '\0';
                if (total > 8) {
                    ok = ParseMyMemoryJson(respBuf, total, fallbackLang, outText, outCap, outSrcLang, langCap);
                }
            }
            pWinHttpClose(hReq);
        }
        pWinHttpClose(hConn);
    }
    pWinHttpClose(hSess);
    return ok;
}

#define TR_CACHE_SIZE 256
#define TR_JOB_SLOTS  48

typedef struct {
    uint64_t hash;
    char     target[16];
    char     orig[512];
    char     ko[768];
    char     lang[16];
    int      valid;
} TrCacheEntry;

typedef struct {
    int32_t  jobId;
    int      status; /* 0=empty, 1=pending, 2=done, 3=error */
    uint64_t hash;
    char     target[16];
    char     orig[512];
    char     ko[768];
    char     lang[16];
} TrJobSlot;

static CRITICAL_SECTION g_TrLock;
static int              g_TrInited = 0;
static volatile LONG    g_TrStop = 0;
static HANDLE           g_TrEvent = NULL;
static HANDLE           g_TrThread = NULL;
static int32_t          g_TrNextJobId = 1;
static int              g_TrCacheWriteIdx = 0;
static TrCacheEntry     g_TrCache[TR_CACHE_SIZE];
static TrJobSlot        g_TrJobs[TR_JOB_SLOTS];

static int TrCacheFindLocked(uint64_t h, const char* target, const char* orig, char* outLang, size_t langCap, char* outKo, size_t koCap) {
    for (int i = 0; i < TR_CACHE_SIZE; ++i) {
        if (g_TrCache[i].valid && g_TrCache[i].hash == h &&
            strcmp(g_TrCache[i].target, target) == 0 && strcmp(g_TrCache[i].orig, orig) == 0) {
            strncpy(outLang, g_TrCache[i].lang, langCap - 1); outLang[langCap - 1] = '\0';
            strncpy(outKo, g_TrCache[i].ko, koCap - 1);       outKo[koCap - 1] = '\0';
            return 1;
        }
    }
    return 0;
}

static void TrCachePutLocked(uint64_t h, const char* target, const char* orig, const char* lang, const char* ko) {
    int idx = g_TrCacheWriteIdx;
    g_TrCacheWriteIdx = (g_TrCacheWriteIdx + 1) % TR_CACHE_SIZE;
    g_TrCache[idx].hash = h;
    strncpy(g_TrCache[idx].target, target, sizeof(g_TrCache[idx].target) - 1);
    g_TrCache[idx].target[sizeof(g_TrCache[idx].target) - 1] = '\0';
    strncpy(g_TrCache[idx].orig, orig, sizeof(g_TrCache[idx].orig) - 1);
    g_TrCache[idx].orig[sizeof(g_TrCache[idx].orig) - 1] = '\0';
    strncpy(g_TrCache[idx].lang, lang, sizeof(g_TrCache[idx].lang) - 1);
    g_TrCache[idx].lang[sizeof(g_TrCache[idx].lang) - 1] = '\0';
    strncpy(g_TrCache[idx].ko, ko, sizeof(g_TrCache[idx].ko) - 1);
    g_TrCache[idx].ko[sizeof(g_TrCache[idx].ko) - 1] = '\0';
    g_TrCache[idx].valid = 1;
}

static DWORD WINAPI TrWorkerProc(LPVOID param) {
    (void)param;
    while (!g_TrStop) {
        int slotIdx = -1;
        int32_t jobId = 0;
        uint64_t hash = 0;
        char target[16];
        char orig[512];
        char ko[768];
        char lang[16];
        target[0] = '\0'; orig[0] = '\0'; ko[0] = '\0'; lang[0] = '\0';

        EnterCriticalSection(&g_TrLock);
        for (int i = 0; i < TR_JOB_SLOTS; ++i) {
            if (g_TrJobs[i].status == 1) {
                slotIdx = i;
                jobId = g_TrJobs[i].jobId;
                hash = g_TrJobs[i].hash;
                strncpy(target, g_TrJobs[i].target, sizeof(target) - 1);
                target[sizeof(target) - 1] = '\0';
                strncpy(orig, g_TrJobs[i].orig, sizeof(orig) - 1);
                orig[sizeof(orig) - 1] = '\0';
                break;
            }
        }
        LeaveCriticalSection(&g_TrLock);

        if (slotIdx < 0) {
            WaitForSingleObject(g_TrEvent, 250);
            continue;
        }

        int ok = 0;
        EnterCriticalSection(&g_TrLock);
        ok = TrCacheFindLocked(hash, target, orig, lang, sizeof(lang), ko, sizeof(ko));
        LeaveCriticalSection(&g_TrLock);

        if (!ok && !g_TrStop) {
            ok = PerformTranslateToLang(orig, target, ko, sizeof(ko), lang, sizeof(lang));
        }

        EnterCriticalSection(&g_TrLock);
        if (ok) {
            TrCachePutLocked(hash, target, orig, lang, ko);
        }
        if (g_TrJobs[slotIdx].jobId == jobId && g_TrJobs[slotIdx].status == 1) {
            if (ok) {
                strncpy(g_TrJobs[slotIdx].lang, lang, sizeof(g_TrJobs[slotIdx].lang) - 1);
                g_TrJobs[slotIdx].lang[sizeof(g_TrJobs[slotIdx].lang) - 1] = '\0';
                strncpy(g_TrJobs[slotIdx].ko, ko, sizeof(g_TrJobs[slotIdx].ko) - 1);
                g_TrJobs[slotIdx].ko[sizeof(g_TrJobs[slotIdx].ko) - 1] = '\0';
                g_TrJobs[slotIdx].status = 2;
            } else {
                g_TrJobs[slotIdx].status = 3;
            }
        }
        LeaveCriticalSection(&g_TrLock);
    }
    return 0;
}

static int EnsureTranslatorStarted(void) {
    if (g_TrInited) return g_TrThread != NULL;
    if (!EnsureWinHttpLoaded()) return 0;
    InitializeCriticalSection(&g_TrLock);
    memset(g_TrCache, 0, sizeof(g_TrCache));
    memset(g_TrJobs, 0, sizeof(g_TrJobs));
    g_TrStop = 0;
    g_TrEvent = CreateEventA(NULL, FALSE, FALSE, NULL);
    if (!g_TrEvent) {
        DeleteCriticalSection(&g_TrLock);
        return 0;
    }
    g_TrThread = CreateThread(NULL, 0, TrWorkerProc, NULL, 0, NULL);
    if (!g_TrThread) {
        CloseHandle(g_TrEvent);
        g_TrEvent = NULL;
        DeleteCriticalSection(&g_TrLock);
        return 0;
    }
    g_TrInited = 1;
    return 1;
}

static void StopTranslatorWorker(void) {
    if (!g_TrInited) return;
    g_TrStop = 1;
    if (g_TrEvent) SetEvent(g_TrEvent);
    if (g_TrThread) {
        WaitForSingleObject(g_TrThread, 1500);
        CloseHandle(g_TrThread);
        g_TrThread = NULL;
    }
    if (g_TrEvent) {
        CloseHandle(g_TrEvent);
        g_TrEvent = NULL;
    }
    DeleteCriticalSection(&g_TrLock);
    g_TrInited = 0;
}

/* Returns jobId: 0=cache hit (outLang/outKo populated), >0=queued async, -1=error */
static int32_t SubmitTranslateAsync(const char* orig, size_t len, const char* targetLang, char* outLang, size_t langCap, char* outKo, size_t koCap) {
    outLang[0] = '\0';
    outKo[0] = '\0';
    if (!orig || len == 0 || !EnsureTranslatorStarted()) return -1;
    if (len >= 510) len = 510;
    char clean[512];
    memcpy(clean, orig, len);
    clean[len] = '\0';

    char normTarget[16];
    NormalizeTargetLang(targetLang, normTarget, sizeof(normTarget));
    uint64_t h = HashTranslateKey(normTarget, clean, len);

    EnterCriticalSection(&g_TrLock);
    if (TrCacheFindLocked(h, normTarget, clean, outLang, langCap, outKo, koCap)) {
        LeaveCriticalSection(&g_TrLock);
        return 0;
    }
    /* Reuse identical in-flight job if already pending */
    for (int i = 0; i < TR_JOB_SLOTS; ++i) {
        if (g_TrJobs[i].status == 1 && g_TrJobs[i].hash == h &&
            strcmp(g_TrJobs[i].target, normTarget) == 0 && strcmp(g_TrJobs[i].orig, clean) == 0) {
            int32_t existingId = g_TrJobs[i].jobId;
            LeaveCriticalSection(&g_TrLock);
            return existingId;
        }
    }
    /* Find free slot (or reclaim oldest completed/error slot) */
    int freeIdx = -1;
    for (int i = 0; i < TR_JOB_SLOTS; ++i) {
        if (g_TrJobs[i].status == 0) { freeIdx = i; break; }
    }
    if (freeIdx < 0) {
        int32_t oldestId = 0x7FFFFFFF;
        for (int i = 0; i < TR_JOB_SLOTS; ++i) {
            if (g_TrJobs[i].status != 1 && g_TrJobs[i].jobId < oldestId) {
                oldestId = g_TrJobs[i].jobId;
                freeIdx = i;
            }
        }
    }
    if (freeIdx < 0) {
        LeaveCriticalSection(&g_TrLock);
        return -1;
    }
    int32_t newId = g_TrNextJobId++;
    if (g_TrNextJobId <= 0) g_TrNextJobId = 1;
    g_TrJobs[freeIdx].jobId = newId;
    g_TrJobs[freeIdx].status = 1;
    g_TrJobs[freeIdx].hash = h;
    strncpy(g_TrJobs[freeIdx].target, normTarget, sizeof(g_TrJobs[freeIdx].target) - 1);
    g_TrJobs[freeIdx].target[sizeof(g_TrJobs[freeIdx].target) - 1] = '\0';
    memcpy(g_TrJobs[freeIdx].orig, clean, len + 1);
    g_TrJobs[freeIdx].ko[0] = '\0';
    g_TrJobs[freeIdx].lang[0] = '\0';
    LeaveCriticalSection(&g_TrLock);

    SetEvent(g_TrEvent);
    return newId;
}

static int32_t SubmitTranslateToKoAsync(const char* orig, size_t len, char* outLang, size_t langCap, char* outKo, size_t koCap) {
    return SubmitTranslateAsync(orig, len, "ko", outLang, langCap, outKo, koCap);
}

/* Returns: 0=pending, 1=done (consumes slot), -1=error/missing */
static int PollTranslateJob(int32_t jobId, char* outLang, size_t langCap, char* outKo, size_t koCap) {
    outLang[0] = '\0';
    outKo[0] = '\0';
    if (!g_TrInited || jobId <= 0) return -1;

    EnterCriticalSection(&g_TrLock);
    for (int i = 0; i < TR_JOB_SLOTS; ++i) {
        if (g_TrJobs[i].jobId == jobId && g_TrJobs[i].status != 0) {
            int st = g_TrJobs[i].status;
            if (st == 1) {
                LeaveCriticalSection(&g_TrLock);
                return 0;
            }
            if (st == 2) {
                strncpy(outLang, g_TrJobs[i].lang, langCap - 1); outLang[langCap - 1] = '\0';
                strncpy(outKo, g_TrJobs[i].ko, koCap - 1);       outKo[koCap - 1] = '\0';
                g_TrJobs[i].status = 0;
                g_TrJobs[i].jobId = 0;
                LeaveCriticalSection(&g_TrLock);
                return 1;
            }
            g_TrJobs[i].status = 0;
            g_TrJobs[i].jobId = 0;
            LeaveCriticalSection(&g_TrLock);
            return -1;
        }
    }
    LeaveCriticalSection(&g_TrLock);
    return -1;
}

/* ============================================================================
 * 2c. Non-Blocking GitHub Latest-Release Version Check (Slibul/SC2-c-mod)
 * Primary: GitHub REST API /releases/latest ("tag_name")
 * Fallback: github.com /releases/latest Location redirect header (0 API limit)
 * ========================================================================== */
static volatile LONG g_VerStatus = 0;       /* 0=idle, 1=pending, 2=ok, -1=error */
static char          g_VerLatestTag[64];
static HANDLE        g_VerThread = NULL;

static int IsValidVersionTag(const char* s) {
    if (!s || !s[0]) return 0;
    int hasDigit = 0, hasDot = 0;
    for (size_t i = 0; s[i] && i < 32; ++i) {
        char c = s[i];
        if (c >= '0' && c <= '9') hasDigit = 1;
        else if (c == '.') hasDot = 1;
        else if (i == 0 && (c == 'v' || c == 'V')) continue;
        else if (c == '-' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) continue;
        else return 0;
    }
    return hasDigit && hasDot;
}

static int PerformLatestVersionCheck(char* outTag, size_t tagCap) {
    outTag[0] = '\0';
    if (!EnsureWinHttpLoaded()) return 0;

    static const uint16_t kUA[]       = { 'S','C','2','C','u','s','t','o','m','M','a','r','a','t','h','o','n','M','o','d','/','2','.','3','.','0',0 };
    static const uint16_t kVerb[]     = { 'G','E','T',0 };
    static const uint16_t kApiHost[]  = { 'a','p','i','.','g','i','t','h','u','b','.','c','o','m',0 };
    static const uint16_t kApiPath[]  = { '/','r','e','p','o','s','/','S','l','i','b','u','l','/','S','C','2','-','c','-','m','o','d','/','r','e','l','e','a','s','e','s','/','l','a','t','e','s','t',0 };
    static const uint16_t kApiHdr[]   = { 'A','c','c','e','p','t',':',' ','a','p','p','l','i','c','a','t','i','o','n','/','v','n','d','.','g','i','t','h','u','b','+','j','s','o','n','\r','\n',0 };
    static const uint16_t kWebHost[]  = { 'g','i','t','h','u','b','.','c','o','m',0 };
    static const uint16_t kWebPath[]  = { '/','S','l','i','b','u','l','/','S','C','2','-','c','-','m','o','d','/','r','e','l','e','a','s','e','s','/','l','a','t','e','s','t',0 };

    HINTERNET_WH hSess = pWinHttpOpen(kUA, SC2_WINHTTP_ACCESS_AUTO, NULL, NULL, 0);
    if (!hSess) hSess = pWinHttpOpen(kUA, SC2_WINHTTP_ACCESS_DEFAULT, NULL, NULL, 0);
    if (!hSess) return 0;
    pWinHttpSetTimeouts(hSess, 3000, 3000, 3000, 4000);

    int ok = 0;

    /* 1. Primary: GitHub REST API JSON "tag_name" */
    HINTERNET_WH hConn = pWinHttpConnect(hSess, kApiHost, 443, 0);
    if (hConn) {
        HINTERNET_WH hReq = pWinHttpOpenRequest(hConn, kVerb, kApiPath, NULL, NULL, NULL, SC2_WINHTTP_FLAG_SECURE);
        if (hReq) {
            if (pWinHttpSendRequest(hReq, kApiHdr, (DWORD)-1, NULL, 0, 0, 0) &&
                pWinHttpReceiveResponse(hReq, NULL)) {
                char respBuf[16384];
                size_t total = 0;
                while (total + 1 < sizeof(respBuf)) {
                    DWORD avail = 0;
                    if (!pWinHttpQueryAvail(hReq, &avail) || avail == 0) break;
                    DWORD room = (DWORD)(sizeof(respBuf) - 1 - total);
                    if (avail > room) avail = room;
                    DWORD got = 0;
                    if (!pWinHttpReadData(hReq, respBuf + total, avail, &got) || got == 0) break;
                    total += (size_t)got;
                    if (total >= 2048) break; /* tag_name is always near the start of GitHub release JSON */
                }
                respBuf[total] = '\0';
                if (total > 16) {
                    const char* tv = FindJsonKeyVal(respBuf, respBuf + total, "tag_name");
                    if (tv && *tv == '"') {
                        size_t pos = 0;
                        const char* p = tv;
                        if (ParseJsonStringAppend(&p, respBuf + total, outTag, tagCap, &pos) && IsValidVersionTag(outTag)) {
                            ok = 1;
                        } else {
                            outTag[0] = '\0';
                        }
                    }
                }
            }
            pWinHttpClose(hReq);
        }
        pWinHttpClose(hConn);
    }

    /* 2. Fallback (zero API rate limit): github.com /releases/latest -> HTTP 302 Location header */
    if (!ok && pWinHttpSetOption && pWinHttpQueryHeaders) {
        HINTERNET_WH hConn2 = pWinHttpConnect(hSess, kWebHost, 443, 0);
        if (hConn2) {
            HINTERNET_WH hReq2 = pWinHttpOpenRequest(hConn2, kVerb, kWebPath, NULL, NULL, NULL, SC2_WINHTTP_FLAG_SECURE);
            if (hReq2) {
                DWORD disRedir = SC2_WINHTTP_DISABLE_REDIRECTS;
                pWinHttpSetOption(hReq2, SC2_WINHTTP_OPT_DISABLE_FEATURE, &disRedir, sizeof(disRedir));
                if (pWinHttpSendRequest(hReq2, NULL, 0, NULL, 0, 0, 0) &&
                    pWinHttpReceiveResponse(hReq2, NULL)) {
                    uint16_t wLoc[512];
                    DWORD wBytes = sizeof(wLoc) - 2;
                    if (pWinHttpQueryHeaders(hReq2, SC2_WINHTTP_QUERY_LOCATION, NULL, wLoc, &wBytes, NULL) && wBytes >= 8) {
                        wLoc[wBytes / 2] = 0;
                        char locUtf8[512];
                        int nUtf8 = WideCharToMultiByte(CP_UTF8, 0, (LPCWSTR)wLoc, -1, locUtf8, (int)sizeof(locUtf8), NULL, NULL);
                        if (nUtf8 > 0) {
                            const char* tagPos = strstr(locUtf8, "/tag/");
                            if (tagPos) {
                                tagPos += 5;
                                size_t k = 0;
                                while (tagPos[k] && tagPos[k] != '?' && tagPos[k] != '#' && tagPos[k] != '/' && k + 1 < tagCap) {
                                    outTag[k] = tagPos[k];
                                    k++;
                                }
                                outTag[k] = '\0';
                                if (IsValidVersionTag(outTag)) {
                                    ok = 1;
                                } else {
                                    outTag[0] = '\0';
                                }
                            }
                        }
                    }
                }
                pWinHttpClose(hReq2);
            }
            pWinHttpClose(hConn2);
        }
    }

    pWinHttpClose(hSess);
    return ok;
}

static DWORD WINAPI VerCheckWorkerProc(LPVOID param) {
    (void)param;
    char tag[64];
    tag[0] = '\0';
    if (PerformLatestVersionCheck(tag, sizeof(tag))) {
        strncpy(g_VerLatestTag, tag, sizeof(g_VerLatestTag) - 1);
        g_VerLatestTag[sizeof(g_VerLatestTag) - 1] = '\0';
        InterlockedExchange(&g_VerStatus, 2);
    } else {
        InterlockedExchange(&g_VerStatus, -1);
    }
    return 0;
}

static int StartVersionCheckAsync(void) {
    LONG cur = InterlockedCompareExchange(&g_VerStatus, 1, 0);
    if (cur == 1) return 1;
    if (cur == 2) return 2;
    if (cur == -1) {
        if (InterlockedCompareExchange(&g_VerStatus, 1, -1) != -1) return (int)g_VerStatus;
    }
    if (g_VerThread) {
        CloseHandle(g_VerThread);
        g_VerThread = NULL;
    }
    g_VerThread = CreateThread(NULL, 0, VerCheckWorkerProc, NULL, 0, NULL);
    if (!g_VerThread) {
        InterlockedExchange(&g_VerStatus, -1);
        return -1;
    }
    return 1;
}

static void StopVersionCheckWorker(void) {
    if (g_VerThread) {
        WaitForSingleObject(g_VerThread, 1000);
        CloseHandle(g_VerThread);
        g_VerThread = NULL;
    }
}

/* ============================================================================
 * 3. UE4SS.dll Dynamic C++ Mod & LuaMadeSimple Bridge
 * ========================================================================== */
typedef struct {
    const char* ptr;
    uint64_t    pad;
    uint64_t    len;
    uint64_t    cap;
} MsvcStdString;

typedef struct {
    const char* data;
    uint64_t    len;
} MsvcStringView;

typedef int (*LuaFnCallback)(const void* luaObj);

typedef void*           (*Fn_CppUserModBase_Ctor)(void* self);
typedef void            (*Fn_CppUserModBase_Dtor)(void* self);
typedef void            (*OnLuaStart5Cb)(void* mod, void* lua, void* main_lua, void* async_lua, void* hook_lua);
typedef void            (*OnLuaStart6Cb)(void* mod, const void* modNameView, void* lua, void* main_lua, void* async_lua, void* hook_lua);
typedef void            (*Fn_RegisterOnLuaStart5)(void* self, OnLuaStart5Cb cb);
typedef void            (*Fn_RegisterOnLuaStart6)(void* self, OnLuaStart6Cb cb);
typedef void            (*Fn_Lua_RegisterFunction)(const void* luaObj, const MsvcStdString* name, const LuaFnCallback* fnPtr);
typedef int64_t         (*Fn_Lua_GetInteger)(const void* luaObj, int32_t stackIdx);
typedef uint8_t         (*Fn_Lua_GetBool)(const void* luaObj, int32_t stackIdx);
typedef uint8_t         (*Fn_Lua_IsBool)(const void* luaObj, int32_t stackIdx);
typedef MsvcStringView* (*Fn_Lua_GetString)(const void* luaObj, MsvcStringView* outView, int32_t stackIdx);
typedef uint8_t         (*Fn_Lua_IsString)(const void* luaObj, int32_t stackIdx);
typedef int32_t         (*Fn_Lua_GetStackSize)(const void* luaObj);
typedef void            (*Fn_Lua_SetInteger)(const void* luaObj, int64_t val);
typedef void            (*Fn_Lua_SetBool)(const void* luaObj, uint8_t val);
typedef void            (*Fn_Lua_SetString)(const void* luaObj, const char* str, uint64_t len);

static Fn_CppUserModBase_Ctor  pModCtor = NULL;
static Fn_CppUserModBase_Dtor  pModDtor = NULL;
static Fn_RegisterOnLuaStart5  pRegOnLuaStart5 = NULL;
static Fn_RegisterOnLuaStart6  pRegOnLuaStart6 = NULL;
static Fn_Lua_RegisterFunction pLuaRegFunc = NULL;
static Fn_Lua_GetInteger       pLuaGetInt = NULL;
static Fn_Lua_GetBool          pLuaGetBool = NULL;
static Fn_Lua_IsBool           pLuaIsBool = NULL;
static Fn_Lua_GetString        pLuaGetStr = NULL;
static Fn_Lua_IsString         pLuaIsStr = NULL;
static Fn_Lua_GetStackSize     pLuaGetStack = NULL;
static Fn_Lua_SetInteger       pLuaSetInt = NULL;
static Fn_Lua_SetBool          pLuaSetBool = NULL;
static Fn_Lua_SetString        pLuaSetStr = NULL;

static uint64_t g_ModStorage[0x400 / 8];
static int      g_ModConstructed = 0;

static int ResolveUE4SS(void) {
    HMODULE hUE = GetModuleHandleA("UE4SS.dll");
    if (!hUE) return 0;

    pModCtor        = (Fn_CppUserModBase_Ctor) GetProcAddress(hUE, "??0CppUserModBase@RC@@QEAA@XZ");
    pModDtor        = (Fn_CppUserModBase_Dtor) GetProcAddress(hUE, "??1CppUserModBase@RC@@UEAA@XZ");
    pRegOnLuaStart5 = (Fn_RegisterOnLuaStart5) GetProcAddress(hUE, "?register_on_lua_start@CppUserModBase@RC@@IEAAXP6AXPEAV12@AEAVLua@LuaMadeSimple@2@11PEAV342@@Z@Z");
    pRegOnLuaStart6 = (Fn_RegisterOnLuaStart6) GetProcAddress(hUE, "?register_on_lua_start@CppUserModBase@RC@@IEAAXP6AXPEAV12@UCStringView@2@AEAVLua@LuaMadeSimple@2@22PEAV452@@Z@Z");
    pLuaRegFunc     = (Fn_Lua_RegisterFunction)GetProcAddress(hUE, "?register_function@Lua@LuaMadeSimple@RC@@QEBAXAEBV?$basic_string@DU?$char_traits@D@std@@V?$allocator@D@2@@std@@AEBQ6AHAEBV123@@Z@Z");
    pLuaGetInt      = (Fn_Lua_GetInteger)      GetProcAddress(hUE, "?get_integer@Lua@LuaMadeSimple@RC@@QEBA_JH@Z");
    pLuaGetBool     = (Fn_Lua_GetBool)         GetProcAddress(hUE, "?get_bool@Lua@LuaMadeSimple@RC@@QEBA_NH@Z");
    pLuaIsBool      = (Fn_Lua_IsBool)          GetProcAddress(hUE, "?is_bool@Lua@LuaMadeSimple@RC@@QEBA_NH@Z");
    pLuaGetStr      = (Fn_Lua_GetString)       GetProcAddress(hUE, "?get_string@Lua@LuaMadeSimple@RC@@QEBA?AV?$basic_string_view@DU?$char_traits@D@std@@@std@@H@Z");
    pLuaIsStr       = (Fn_Lua_IsString)        GetProcAddress(hUE, "?is_string@Lua@LuaMadeSimple@RC@@QEBA_NH@Z");
    pLuaGetStack    = (Fn_Lua_GetStackSize)    GetProcAddress(hUE, "?get_stack_size@Lua@LuaMadeSimple@RC@@QEBAHXZ");
    pLuaSetInt      = (Fn_Lua_SetInteger)      GetProcAddress(hUE, "?set_integer@Lua@LuaMadeSimple@RC@@QEBAX_J@Z");
    pLuaSetBool     = (Fn_Lua_SetBool)         GetProcAddress(hUE, "?set_bool@Lua@LuaMadeSimple@RC@@QEBAX_N@Z");
    pLuaSetStr      = (Fn_Lua_SetString)       GetProcAddress(hUE, "?set_string@Lua@LuaMadeSimple@RC@@QEBAXPEBD_K@Z");

    return pModCtor && pModDtor && pRegOnLuaStart5 && pRegOnLuaStart6 &&
           pLuaRegFunc && pLuaGetInt && pLuaGetBool && pLuaIsBool &&
           pLuaGetStr && pLuaIsStr && pLuaGetStack &&
           pLuaSetInt && pLuaSetBool && pLuaSetStr;
}

static size_t PopLuaStringCopy(const void* lua, int32_t idx, char* outBuf, size_t maxBytes) {
    if (!outBuf || maxBytes < 2 || !pLuaIsStr(lua, idx)) return 0;
    MsvcStringView sv = { NULL, 0 };
    pLuaGetStr(lua, &sv, idx);
    if (!sv.data || sv.len == 0) return 0;
    size_t n = (size_t)sv.len;
    if (n > maxBytes - 1) n = maxBytes - 1;
    memcpy(outBuf, sv.data, n);
    outBuf[n] = '\0';
    return n;
}

static int Lua_GetVersion(const void* lua) {
    int64_t ver = 0;
    if (ScanSC2Binary()) {
        if (g_MapSyncReady && g_AntiGhostReady && g_AutoLeaveGuardReady && g_CustomExportFixReady && g_NetCompatReady && g_AllLobbiesReady && g_VoiceQualityReady && g_VoiceFilterReady && g_BaseTimeoutReady && g_VoicePreCapSiteAddr && g_FnRefreshVoiceHud && g_OffLocalTalking) ver = 122;
        else if (g_MapSyncReady && g_AntiGhostReady && g_AutoLeaveGuardReady && g_CustomExportFixReady && g_NetCompatReady && g_AllLobbiesReady && g_VoiceQualityReady && g_VoiceFilterReady && g_BaseTimeoutReady) ver = 119;
        else if (g_MapSyncReady && g_AntiGhostReady && g_AutoLeaveGuardReady && g_CustomExportFixReady && g_NetCompatReady && g_AllLobbiesReady && g_VoiceQualityReady && g_VoiceFilterReady) ver = 117;
        else if (g_MapSyncReady && g_AntiGhostReady && g_AutoLeaveGuardReady && g_CustomExportFixReady && g_NetCompatReady && g_AllLobbiesReady && g_VoiceQualityReady) ver = 115;
        else if (g_MapSyncReady && g_AntiGhostReady && g_AutoLeaveGuardReady && g_CustomExportFixReady && g_NetCompatReady && g_AllLobbiesReady) ver = 114;
        else if (g_MapSyncReady && g_AntiGhostReady && g_AutoLeaveGuardReady && g_CustomExportFixReady && g_NetCompatReady) ver = 112;
        else if (g_MapSyncReady && g_AntiGhostReady && g_AutoLeaveGuardReady && g_CustomExportFixReady) ver = 110;
        else if (g_MapSyncReady && g_AntiGhostReady && g_AutoLeaveGuardReady) ver = 108;
        else if (g_MapSyncReady && g_AntiGhostReady) ver = 104;
        else if (g_MapSyncReady) ver = 103;
        else ver = 102;
    }
    pLuaSetInt(lua, ver);
    return 1;
}

static int Lua_SetBaseJoinTimeout(const void* lua) {
    int sec = 180;
    if (pLuaGetStack(lua) >= 1) {
        sec = (int)pLuaGetInt(lua, 1);
    }
    int ok = DoSetBaseJoinTimeout(sec);
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    pLuaSetInt(lua, (int64_t)g_BaseTimeoutSec);
    return 2;
}

static int Lua_SetVoiceFilter(const void* lua) {
    int ng = 2;
    int ptt = 0;
    int32_t argc = pLuaGetStack(lua);
    if (argc >= 1) ng = (int)pLuaGetInt(lua, 1);
    if (argc >= 2) {
        if (pLuaIsBool(lua, 1)) ptt = pLuaGetBool(lua, 1) ? 1 : 0;
        else ptt = pLuaGetInt(lua, 1) != 0 ? 1 : 0;
    }
    int ok = DoSetVoiceFilter(ng, ptt);
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    pLuaSetInt(lua, (int64_t)g_VoiceNoiseGate);
    pLuaSetInt(lua, (int64_t)g_VoicePttMode);
    return 3;
}

static int Lua_SetVoiceQuality(const void* lua) {
    int mode = 1;
    if (pLuaGetStack(lua) >= 1) {
        mode = (int)pLuaGetInt(lua, 1);
    }
    int rate = 16000, br = 20000, cplx = 1;
    int ok = DoSetVoiceQuality(mode, &rate, &br, &cplx);
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    pLuaSetInt(lua, (int64_t)rate);
    pLuaSetInt(lua, (int64_t)br);
    pLuaSetInt(lua, (int64_t)cplx);
    return 4;
}

static int Lua_StartAllLobbiesQuery(const void* lua) {
    int res = 0;
    if (pLuaGetStack(lua) >= 1) {
        int64_t subAddr = pLuaGetInt(lua, 1);
        res = DoStartAllLobbiesQuery((uintptr_t)subAddr);
    }
    pLuaSetInt(lua, (int64_t)res);
    return 1;
}

static int Lua_PollAllLobbiesQuery(const void* lua) {
    int32_t stats[10];
    int st = DoPollAllLobbiesQuery(stats);
    pLuaSetInt(lua, (int64_t)st);
    for (int i = 0; i < 10; ++i) {
        pLuaSetInt(lua, (int64_t)stats[i]);
    }
    return 11;
}

static int Lua_SetAllowVersionMismatch(const void* lua) {
    int allow = 0;
    if (pLuaGetStack(lua) >= 1) {
        if (pLuaIsBool(lua, 1)) {
            allow = pLuaGetBool(lua, 1) ? 1 : 0;
        } else {
            allow = pLuaGetInt(lua, 1) != 0 ? 1 : 0;
        }
    }
    int ok = DoSetAllowVersionMismatch(allow);
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    return 1;
}

static int Lua_PopVersionMismatch(const void* lua) {
    int32_t pending = g_VerMismatchPending;
    g_VerMismatchPending = 0;
    uint32_t locV = g_VerMismatchLocal;
    uint32_t remV = g_VerMismatchRemote;
    int32_t total = g_VerMismatchTotal;
    pLuaSetInt(lua, (int64_t)pending);
    pLuaSetInt(lua, (int64_t)locV);
    pLuaSetInt(lua, (int64_t)remV);
    pLuaSetInt(lua, (int64_t)total);
    return 4;
}

static int Lua_SetMaxLobbyPlayers(const void* lua) {
    int ok = 0;
    if (pLuaGetStack(lua) >= 1) {
        int64_t n = pLuaGetInt(lua, 1);
        ok = DoSetMaxLobbyPlayers((int32_t)n);
    }
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    return 1;
}

static int Lua_SetDisableHostMigration(const void* lua) {
    int ok = 0;
    if (pLuaGetStack(lua) >= 1) {
        int disable = 0;
        if (pLuaIsBool(lua, 1)) {
            disable = pLuaGetBool(lua, 1) ? 1 : 0;
        } else {
            disable = pLuaGetInt(lua, 1) != 0 ? 1 : 0;
        }
        ok = DoSetDisableHostMigration(disable);
    }
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    return 1;
}

static int Lua_SetPreventHostAutoLeave(const void* lua) {
    int ok = 0;
    if (pLuaGetStack(lua) >= 1) {
        int prevent = 0;
        if (pLuaIsBool(lua, 1)) {
            prevent = pLuaGetBool(lua, 1) ? 1 : 0;
        } else {
            prevent = pLuaGetInt(lua, 1) != 0 ? 1 : 0;
        }
        ok = DoSetPreventHostAutoLeave(prevent);
    }
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    return 1;
}

static int Lua_SetFixCustomExport(const void* lua) {
    int enable = 1;
    if (pLuaGetStack(lua) >= 1) {
        if (pLuaIsBool(lua, 1)) {
            enable = pLuaGetBool(lua, 1) ? 1 : 0;
        } else {
            enable = pLuaGetInt(lua, 1) != 0 ? 1 : 0;
        }
    }
    int patchedCount = 0;
    int ok = DoSetFixCustomExport(enable, &patchedCount);
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    pLuaSetInt(lua, (int64_t)patchedCount);
    return 2;
}

static int Lua_ClearHadGuestJoin(const void* lua) {
    int ok = 0;
    if (pLuaGetStack(lua) >= 1) {
        int64_t subAddr = pLuaGetInt(lua, 1);
        ok = DoClearHadGuestJoin((uintptr_t)subAddr);
    }
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    return 1;
}

static int Lua_SetRoomGameStarted(const void* lua) {
    int ok = 0;
    int32_t argc = pLuaGetStack(lua);
    if (argc >= 1) {
        int64_t subAddr = pLuaGetInt(lua, 1);
        int started = 1;
        if (argc >= 2) {
            if (pLuaIsBool(lua, 1)) {
                started = pLuaGetBool(lua, 1) ? 1 : 0;
            } else {
                started = pLuaGetInt(lua, 1) != 0 ? 1 : 0;
            }
        }
        ok = DoSetRoomGameStarted((uintptr_t)subAddr, started);
    }
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    return 1;
}

static int Lua_GetLobbyStatus(const void* lua) {
    int inSession = 0, isHost = 0, bWaiting = 0;
    int32_t sessionState = 0, memberCount = 0, maxPublic = 0, openPublic = 0;
    char idsBuf[512];
    size_t idsLen = 0;
    idsBuf[0] = '\0';
    if (pLuaGetStack(lua) >= 1) {
        int64_t subAddr = pLuaGetInt(lua, 1);
        DoGetLobbyStatus(
            (uintptr_t)subAddr,
            &inSession, &sessionState, &isHost,
            &memberCount, &maxPublic, &openPublic, &bWaiting,
            idsBuf, sizeof(idsBuf), &idsLen
        );
    }
    pLuaSetBool(lua, (uint8_t)(inSession ? 1 : 0));
    pLuaSetInt(lua, (int64_t)sessionState);
    pLuaSetBool(lua, (uint8_t)(isHost ? 1 : 0));
    pLuaSetInt(lua, (int64_t)memberCount);
    pLuaSetInt(lua, (int64_t)maxPublic);
    pLuaSetInt(lua, (int64_t)openPublic);
    pLuaSetBool(lua, (uint8_t)(bWaiting ? 1 : 0));
    pLuaSetStr(lua, idsBuf, (uint64_t)idsLen);
    return 8;
}

static int Lua_SetLobbyStarted(const void* lua) {
    int ok = 0;
    int32_t argc = pLuaGetStack(lua);
    if (argc >= 2) {
        int64_t subAddr = pLuaGetInt(lua, 1);
        int64_t val     = pLuaGetInt(lua, 1);
        char nameBuf[384];
        size_t nameLen = 0;
        if (argc >= 3) {
            nameLen = PopLuaStringCopy(lua, 1, nameBuf, sizeof(nameBuf));
        }
        ok = DoUpdateLobbySession((uintptr_t)subAddr, 1, (int32_t)val, 0, 0, 0, 0, nameLen > 0 ? nameBuf : NULL, nameLen);
    }
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    return 1;
}

static int Lua_SetLobbyRoomName(const void* lua) {
    int ok = 0;
    if (pLuaGetStack(lua) >= 2 && pLuaIsStr(lua, 2)) {
        int64_t subAddr = pLuaGetInt(lua, 1);
        char nameBuf[384];
        size_t nameLen = PopLuaStringCopy(lua, 1, nameBuf, sizeof(nameBuf));
        if (nameLen > 0) {
            ok = DoUpdateLobbySession((uintptr_t)subAddr, 0, 0, 0, 0, 0, 0, nameBuf, nameLen);
        }
    }
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    return 1;
}

static int Lua_SetLobbyMaxPlayers(const void* lua) {
    int ok = 0;
    int32_t argc = pLuaGetStack(lua);
    if (argc >= 2) {
        int64_t subAddr = pLuaGetInt(lua, 1);
        int64_t maxP    = pLuaGetInt(lua, 1);
        char nameBuf[384];
        size_t nameLen = 0;
        if (argc >= 3) {
            nameLen = PopLuaStringCopy(lua, 1, nameBuf, sizeof(nameBuf));
        }
        DoSetMaxLobbyPlayers((int32_t)maxP);
        ok = DoUpdateLobbySession((uintptr_t)subAddr, 0, 0, 0, 0, 1, (int32_t)maxP, nameLen > 0 ? nameBuf : NULL, nameLen);
    }
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    return 1;
}

static int Lua_DestroyLobbySilent(const void* lua) {
    int ok = 0;
    if (pLuaGetStack(lua) >= 1) {
        int64_t subAddr = pLuaGetInt(lua, 1);
        ok = DoDestroyLobbySilent((uintptr_t)subAddr);
    }
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    return 1;
}

static int Lua_CloseLobbyNow(const void* lua) {
    int ok = 0;
    if (pLuaGetStack(lua) >= 1) {
        int64_t subAddr = pLuaGetInt(lua, 1);
        ok = DoCloseLobbyNow((uintptr_t)subAddr);
    }
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    return 1;
}

static int Lua_SetMultiplayerMapSeed(const void* lua) {
    int ok = 0;
    int32_t argc = pLuaGetStack(lua);
    if (argc >= 2) {
        int64_t giAddr = pLuaGetInt(lua, 1);
        int64_t seed   = pLuaGetInt(lua, 1);
        int bDead = 0;
        if (argc >= 3) {
            if (pLuaIsBool(lua, 1)) {
                bDead = pLuaGetBool(lua, 1) ? 1 : 0;
            } else {
                bDead = pLuaGetInt(lua, 1) != 0 ? 1 : 0;
            }
        }
        ok = DoSetMultiplayerMapSeed((uintptr_t)giAddr, (int32_t)seed, bDead);
    }
    pLuaSetBool(lua, (uint8_t)(ok ? 1 : 0));
    return 1;
}

static int Lua_GetMultiplayerMapSeed(const void* lua) {
    int hasSeed = 0;
    int32_t seed = 0;
    int deadbody = 0;
    if (pLuaGetStack(lua) >= 1) {
        int64_t giAddr = pLuaGetInt(lua, 1);
        DoGetMultiplayerMapSeed((uintptr_t)giAddr, &hasSeed, &seed, &deadbody);
    }
    pLuaSetBool(lua, (uint8_t)(hasSeed ? 1 : 0));
    pLuaSetInt(lua, (int64_t)seed);
    pLuaSetBool(lua, (uint8_t)(deadbody ? 1 : 0));
    return 3;
}

static int Lua_ExportCustomGameSetting(const void* lua) {
    char* utf8 = NULL;
    size_t len = 0;
    if (pLuaGetStack(lua) >= 1) {
        int64_t giAddr = pLuaGetInt(lua, 1);
        if (DoExportCustomGameSetting((uintptr_t)giAddr, &utf8, &len) && utf8 && len > 0) {
            pLuaSetStr(lua, utf8, (uint64_t)len);
            HeapFree(GetProcessHeap(), 0, utf8);
            return 1;
        }
    }
    if (utf8) HeapFree(GetProcessHeap(), 0, utf8);
    pLuaSetStr(lua, "", 0);
    return 1;
}

static int Lua_TranslateAsync(const void* lua) {
    char inBuf[512];
    char targetBuf[16];
    char lang[16];
    char outTxt[768];
    targetBuf[0] = '\0';
    lang[0] = '\0';
    outTxt[0] = '\0';
    int32_t jobId = -1;
    int32_t argc = pLuaGetStack(lua);
    if (argc >= 1) {
        size_t len = PopLuaStringCopy(lua, 1, inBuf, sizeof(inBuf));
        if (argc >= 2) {
            PopLuaStringCopy(lua, 1, targetBuf, sizeof(targetBuf));
        }
        if (len > 0) {
            jobId = SubmitTranslateAsync(inBuf, len, targetBuf[0] ? targetBuf : "ko", lang, sizeof(lang), outTxt, sizeof(outTxt));
        }
    }
    pLuaSetInt(lua, (int64_t)jobId);
    pLuaSetStr(lua, lang, (uint64_t)strlen(lang));
    pLuaSetStr(lua, outTxt, (uint64_t)strlen(outTxt));
    return 3;
}

static int Lua_TranslateToKoAsync(const void* lua) {
    char inBuf[512];
    char lang[16];
    char ko[768];
    lang[0] = '\0';
    ko[0] = '\0';
    int32_t jobId = -1;
    if (pLuaGetStack(lua) >= 1) {
        size_t len = PopLuaStringCopy(lua, 1, inBuf, sizeof(inBuf));
        if (len > 0) {
            jobId = SubmitTranslateToKoAsync(inBuf, len, lang, sizeof(lang), ko, sizeof(ko));
        }
    }
    pLuaSetInt(lua, (int64_t)jobId);
    pLuaSetStr(lua, lang, (uint64_t)strlen(lang));
    pLuaSetStr(lua, ko, (uint64_t)strlen(ko));
    return 3;
}

static int Lua_CheckLatestVersion(const void* lua) {
    int st = StartVersionCheckAsync();
    pLuaSetInt(lua, (int64_t)st);
    return 1;
}

static int Lua_GetLatestVersion(const void* lua) {
    LONG st = g_VerStatus;
    const char* tag = (st == 2) ? g_VerLatestTag : "";
    pLuaSetInt(lua, (int64_t)st);
    pLuaSetStr(lua, tag, (uint64_t)strlen(tag));
    return 2;
}

/* ============================================================================
 * Fun Mode Helper: Patch Calta_HigeDandy Cooldown (Delay float) & Activation
 * Probabilities (0.1 / 0.2 / 0.4 -> custom e.g. 0.05 / 0.10 / 0.20) in RAM.
 * Strictly validates UFunction::Script TArray via VirtualQuery + EX_EndOfScript
 * (0x53) + unique surrounding Kismet bytecode patterns (zero hardcoded offsets).
 * ========================================================================== */
static uintptr_t g_HigeDelayFnAddr   = 0;
static uint8_t*  g_HigeDelayData     = NULL;
static float*    g_HigeDelayFloatPtr = NULL;

static uintptr_t g_HigeProbFnAddr    = 0;
static uint8_t*  g_HigeProbData      = NULL;
static float*    g_HigePBasePtr      = NULL;
static float*    g_HigePCaffePtr     = NULL;
static float*    g_HigePAddictPtr    = NULL;

static int IsMemAccessOk(const void* addr, size_t len, int needWrite) {
    if (!addr || (uintptr_t)addr < 0x10000ULL || len == 0) return 0;
    uintptr_t cur = (uintptr_t)addr;
    uintptr_t end = cur + len;
    if (end < cur) return 0;
    while (cur < end) {
        MEMORY_BASIC_INFORMATION mbi;
        if (VirtualQuery((LPCVOID)cur, &mbi, sizeof(mbi)) != sizeof(mbi)) return 0;
        if (mbi.State != MEM_COMMIT) return 0;
        DWORD prot = mbi.Protect & 0xFF;
        if (mbi.Protect & (PAGE_GUARD | PAGE_NOACCESS)) return 0;
        if (needWrite) {
            if (prot != PAGE_READWRITE && prot != PAGE_WRITECOPY &&
                prot != PAGE_EXECUTE_READWRITE && prot != PAGE_EXECUTE_WRITECOPY) return 0;
        } else {
            if (prot != PAGE_READONLY && prot != PAGE_READWRITE && prot != PAGE_WRITECOPY &&
                prot != PAGE_EXECUTE_READ && prot != PAGE_EXECUTE_READWRITE && prot != PAGE_EXECUTE_WRITECOPY) return 0;
        }
        uintptr_t regionEnd = (uintptr_t)mbi.BaseAddress + mbi.RegionSize;
        if (regionEnd <= cur) return 0;
        cur = regionEnd;
    }
    return 1;
}

static float FabsF(float x) { return x < 0.0f ? -x : x; }

static int ResolveHigeDelayPtr(uintptr_t fnAddr) {
    if (!fnAddr) return 0;
    if (fnAddr == g_HigeDelayFnAddr && g_HigeDelayFloatPtr &&
        IsMemAccessOk(g_HigeDelayFloatPtr, sizeof(float), 1)) {
        return 1;
    }
    g_HigeDelayFnAddr = 0;
    g_HigeDelayData = NULL;
    g_HigeDelayFloatPtr = NULL;
    if (!IsMemAccessOk((const void*)fnAddr, 0xC0, 0)) return 0;

    /* LatentActionInfo UUID for Calta_HigeDandy Delay(5.0f) in ExecuteUbergraph_BP_Player = 1182452253 (0x467ACA1D) */
    static const uint8_t uuidPat[5] = { 0x1D, 0x1D, 0xCA, 0x7A, 0x46 };
    for (uintptr_t off = 0x38; off <= 0xB0; off += 8) {
        uint8_t* data = *(uint8_t* const*)(fnAddr + off);
        int32_t  num  = *(const int32_t*)(fnAddr + off + 8);
        int32_t  max  = *(const int32_t*)(fnAddr + off + 12);
        if (!data || (uintptr_t)data < 0x10000ULL) continue;
        if (num < 2000 || num > 500000 || max < num || max > num * 4 + 4096) continue;
        if (!IsMemAccessOk(data, (size_t)num, 1)) continue;
        if (data[num - 1] != 0x53) continue; /* EX_EndOfScript */

        for (int32_t i = 48; i <= num - 5; ++i) {
            if (memcmp(data + i, uuidPat, 5) != 0) continue;
            /* Scan backwards 6..48 bytes for EX_Self(0x17) EX_FloatConst(0x1E) <float> EX_StructConst(0x2F) */
            for (int32_t back = 7; back <= 48; ++back) {
                int32_t p = i - back;
                if (p < 0) break;
                if (data[p] == 0x17 && data[p + 1] == 0x1E && data[p + 6] == 0x2F) {
                    float curVal = 0.0f;
                    memcpy(&curVal, data + p + 2, sizeof(float));
                    if (curVal >= 0.0f && curVal <= 10.0f) {
                        g_HigeDelayFnAddr = fnAddr;
                        g_HigeDelayData = data;
                        g_HigeDelayFloatPtr = (float*)(data + p + 2);
                        return 1;
                    }
                }
            }
        }
    }
    return 0;
}

static int ResolveHigeProbPtrs(uintptr_t fnAddr) {
    if (!fnAddr) return 0;
    if (fnAddr == g_HigeProbFnAddr && g_HigePBasePtr && g_HigePCaffePtr && g_HigePAddictPtr &&
        IsMemAccessOk(g_HigePBasePtr, sizeof(float), 1) &&
        IsMemAccessOk(g_HigePCaffePtr, sizeof(float), 1) &&
        IsMemAccessOk(g_HigePAddictPtr, sizeof(float), 1)) {
        return 1;
    }
    g_HigeProbFnAddr = 0;
    g_HigeProbData = NULL;
    g_HigePBasePtr = NULL;
    g_HigePCaffePtr = NULL;
    g_HigePAddictPtr = NULL;
    if (!IsMemAccessOk((const void*)fnAddr, 0xC0, 0)) return 0;

    for (uintptr_t off = 0x38; off <= 0xB0; off += 8) {
        uint8_t* data = *(uint8_t* const*)(fnAddr + off);
        int32_t  num  = *(const int32_t*)(fnAddr + off + 8);
        int32_t  max  = *(const int32_t*)(fnAddr + off + 12);
        if (!data || (uintptr_t)data < 0x10000ULL) continue;
        if (num < 1000 || num > 100000 || max < num || max > num * 4 + 4096) continue;
        if (!IsMemAccessOk(data, (size_t)num, 1)) continue;
        if (data[num - 1] != 0x53) continue; /* EX_EndOfScript */

        /* Look for EX_ByteConst(42 = Calta_Explore_Caffe) surrounded by 0.4f, 0.2f (before) and 0.1f (after) */
        for (int32_t pos = 16; pos <= num - 8; ++pos) {
            if (data[pos] != 0x24 || data[pos + 1] != 0x2A) continue;
            float* pAddict = NULL;
            float* pCaffe  = NULL;
            float* pBase   = NULL;
            int32_t lo = (pos > 180) ? (pos - 180) : 0;
            for (int32_t j = lo; j <= pos - 5; ++j) {
                if (data[j] != 0x1E) continue;
                float v = 0.0f;
                memcpy(&v, data + j + 1, sizeof(float));
                if (!pAddict && (FabsF(v - 0.4f) < 0.002f || FabsF(v - 0.2f) < 0.002f)) {
                    pAddict = (float*)(data + j + 1);
                } else if (pAddict && !pCaffe) {
                    float a = 0.0f;
                    memcpy(&a, pAddict, sizeof(float));
                    if (FabsF(v - a * 0.5f) < 0.002f) {
                        pCaffe = (float*)(data + j + 1);
                    }
                }
            }
            if (!pAddict || !pCaffe) continue;
            float cVal = 0.0f;
            memcpy(&cVal, pCaffe, sizeof(float));
            int32_t hi = (pos + 140 < num - 5) ? (pos + 140) : (num - 5);
            for (int32_t j = pos + 2; j <= hi; ++j) {
                if (data[j] != 0x1E) continue;
                float v = 0.0f;
                memcpy(&v, data + j + 1, sizeof(float));
                if (FabsF(v - cVal * 0.5f) < 0.002f) {
                    pBase = (float*)(data + j + 1);
                    break;
                }
            }
            if (pBase) {
                g_HigeProbFnAddr = fnAddr;
                g_HigeProbData = data;
                g_HigePAddictPtr = pAddict;
                g_HigePCaffePtr = pCaffe;
                g_HigePBasePtr = pBase;
                return 1;
            }
        }
    }
    return 0;
}

static void RestoreHigeDefaults(void) {
    if (g_HigeDelayFloatPtr && IsMemAccessOk(g_HigeDelayFloatPtr, sizeof(float), 1)) {
        float d = 5.0f;
        memcpy(g_HigeDelayFloatPtr, &d, sizeof(float));
    }
    if (g_HigePBasePtr && g_HigePCaffePtr && g_HigePAddictPtr &&
        IsMemAccessOk(g_HigePBasePtr, sizeof(float), 1) &&
        IsMemAccessOk(g_HigePCaffePtr, sizeof(float), 1) &&
        IsMemAccessOk(g_HigePAddictPtr, sizeof(float), 1)) {
        float p1 = 0.1f, p2 = 0.2f, p4 = 0.4f;
        memcpy(g_HigePBasePtr,   &p1, sizeof(float));
        memcpy(g_HigePCaffePtr,  &p2, sizeof(float));
        memcpy(g_HigePAddictPtr, &p4, sizeof(float));
    }
    g_HigeDelayFnAddr = 0; g_HigeDelayData = NULL; g_HigeDelayFloatPtr = NULL;
    g_HigeProbFnAddr  = 0; g_HigeProbData  = NULL; g_HigePBasePtr = NULL; g_HigePCaffePtr = NULL; g_HigePAddictPtr = NULL;
}

/* SC2Native_SetHigeConfig(bpExecAddr, higeFnAddr, delayMs, basePermille, caffePermille, addictPermille) -> (okDelay, okProb) */
static int Lua_SetHigeConfig(const void* lua) {
    int okDelay = 0, okProb = 0;
    int32_t argc = pLuaGetStack(lua);
    if (argc >= 6) {
        uintptr_t bpExecAddr = (uintptr_t)pLuaGetInt(lua, 1);
        uintptr_t higeFnAddr = (uintptr_t)pLuaGetInt(lua, 1);
        int64_t   delayMs    = pLuaGetInt(lua, 1);
        int64_t   basePm     = pLuaGetInt(lua, 1);
        int64_t   caffePm    = pLuaGetInt(lua, 1);
        int64_t   addictPm   = pLuaGetInt(lua, 1);

        if (delayMs < 0) delayMs = 0;
        if (delayMs > 10000) delayMs = 10000;
        if (basePm < 0) basePm = 0;
        if (basePm > 1000) basePm = 1000;
        if (caffePm < 0) caffePm = 0;
        if (caffePm > 1000) caffePm = 1000;
        if (addictPm < 0) addictPm = 0;
        if (addictPm > 1000) addictPm = 1000;

        if (ResolveHigeDelayPtr(bpExecAddr)) {
            /* Use 0.001f (1ms < 1 frame) when delayMs == 0 so UE5 FDelayAction always fires cleanly on next frame */
            float dSec = (delayMs == 0) ? 0.001f : ((float)delayMs / 1000.0f);
            memcpy(g_HigeDelayFloatPtr, &dSec, sizeof(float));
            okDelay = 1;
        }
        if (ResolveHigeProbPtrs(higeFnAddr)) {
            float fBase   = (float)basePm   / 1000.0f;
            float fCaffe  = (float)caffePm  / 1000.0f;
            float fAddict = (float)addictPm / 1000.0f;
            memcpy(g_HigePBasePtr,   &fBase,   sizeof(float));
            memcpy(g_HigePCaffePtr,  &fCaffe,  sizeof(float));
            memcpy(g_HigePAddictPtr, &fAddict, sizeof(float));
            okProb = 1;
        }
    }
    pLuaSetBool(lua, (uint8_t)(okDelay ? 1 : 0));
    pLuaSetBool(lua, (uint8_t)(okProb  ? 1 : 0));
    return 2;
}

static int Lua_PollTranslation(const void* lua) {
    char lang[16];
    char ko[768];
    lang[0] = '\0';
    ko[0] = '\0';
    int st = -1;
    if (pLuaGetStack(lua) >= 1) {
        int64_t jobId = pLuaGetInt(lua, 1);
        st = PollTranslateJob((int32_t)jobId, lang, sizeof(lang), ko, sizeof(ko));
    }
    pLuaSetInt(lua, (int64_t)st);
    pLuaSetStr(lua, lang, (uint64_t)strlen(lang));
    pLuaSetStr(lua, ko, (uint64_t)strlen(ko));
    return 3;
}

static void RegOne(const void* lua, const char* name, LuaFnCallback fn) {
    if (!lua || !pLuaRegFunc) return;
    MsvcStdString s;
    s.ptr = name;
    s.pad = 0;
    s.len = (uint64_t)strlen(name);
    s.cap = (s.len >= 32) ? (s.len + 16) : 32;
    LuaFnCallback fnCopy = fn;
    pLuaRegFunc(lua, &s, &fnCopy);
}

static void RegisterAllLuaGlobals(const void* lua, const void* main_lua) {
    const void* target = lua ? lua : main_lua;
    if (!target) return;
    RegOne(target, "SC2Native_GetVersion",              Lua_GetVersion);
    RegOne(target, "SC2Native_SetBaseJoinTimeout",      Lua_SetBaseJoinTimeout);
    RegOne(target, "SC2Native_SetVoiceQuality",         Lua_SetVoiceQuality);
    RegOne(target, "SC2Native_SetVoiceFilter",          Lua_SetVoiceFilter);
    RegOne(target, "SC2Native_StartAllLobbiesQuery",    Lua_StartAllLobbiesQuery);
    RegOne(target, "SC2Native_PollAllLobbiesQuery",     Lua_PollAllLobbiesQuery);
    RegOne(target, "SC2Native_SetAllowVersionMismatch", Lua_SetAllowVersionMismatch);
    RegOne(target, "SC2Native_PopVersionMismatch",      Lua_PopVersionMismatch);
    RegOne(target, "SC2Native_SetMaxLobbyPlayers",      Lua_SetMaxLobbyPlayers);
    RegOne(target, "SC2Native_SetDisableHostMigration", Lua_SetDisableHostMigration);
    RegOne(target, "SC2Native_SetPreventHostAutoLeave", Lua_SetPreventHostAutoLeave);
    RegOne(target, "SC2Native_SetFixCustomExport",      Lua_SetFixCustomExport);
    RegOne(target, "SC2Native_ClearHadGuestJoin",       Lua_ClearHadGuestJoin);
    RegOne(target, "SC2Native_SetRoomGameStarted",      Lua_SetRoomGameStarted);
    RegOne(target, "SC2Native_GetLobbyStatus",          Lua_GetLobbyStatus);
    RegOne(target, "SC2Native_SetLobbyStarted",         Lua_SetLobbyStarted);
    RegOne(target, "SC2Native_SetLobbyRoomName",        Lua_SetLobbyRoomName);
    RegOne(target, "SC2Native_SetLobbyMaxPlayers",      Lua_SetLobbyMaxPlayers);
    RegOne(target, "SC2Native_DestroyLobbySilent",      Lua_DestroyLobbySilent);
    RegOne(target, "SC2Native_CloseLobbyNow",           Lua_CloseLobbyNow);
    RegOne(target, "SC2Native_SetMultiplayerMapSeed",   Lua_SetMultiplayerMapSeed);
    RegOne(target, "SC2Native_GetMultiplayerMapSeed",   Lua_GetMultiplayerMapSeed);
    RegOne(target, "SC2Native_ExportCustomGameSetting", Lua_ExportCustomGameSetting);
    RegOne(target, "SC2Native_TranslateAsync",          Lua_TranslateAsync);
    RegOne(target, "SC2Native_TranslateToKoAsync",      Lua_TranslateToKoAsync);
    RegOne(target, "SC2Native_PollTranslation",         Lua_PollTranslation);
    RegOne(target, "SC2Native_CheckLatestVersion",      Lua_CheckLatestVersion);
    RegOne(target, "SC2Native_GetLatestVersion",        Lua_GetLatestVersion);
    RegOne(target, "SC2Native_SetHigeConfig",           Lua_SetHigeConfig);
}

static void MyOnLuaStart5(void* mod, void* lua, void* main_lua, void* async_lua, void* hook_lua) {
    (void)mod; (void)async_lua; (void)hook_lua;
    RegisterAllLuaGlobals(lua, main_lua);
}

static void MyOnLuaStart6(void* mod, const void* modNameView, void* lua, void* main_lua, void* async_lua, void* hook_lua) {
    (void)mod; (void)modNameView; (void)async_lua; (void)hook_lua;
    RegisterAllLuaGlobals(lua, main_lua);
}

__declspec(dllexport) void* start_mod(void) {
    if (!ResolveUE4SS()) {
        OutputDebugStringA("[SC2_LobbyNative] Failed to resolve UE4SS.dll exports!\n");
        return NULL;
    }
    ScanSC2Binary();
    DoSetFixCustomExport(1, NULL);
    DoSetBaseJoinTimeout(180);
    DoSetVoiceQuality(1, NULL, NULL, NULL);
    DoSetVoiceFilter(2, 0);
    StartVersionCheckAsync();
    memset(g_ModStorage, 0, sizeof(g_ModStorage));
    pModCtor(g_ModStorage);
    g_ModConstructed = 1;
    pRegOnLuaStart5(g_ModStorage, MyOnLuaStart5);
    pRegOnLuaStart6(g_ModStorage, MyOnLuaStart6);
    OutputDebugStringA("[SC2_LobbyNative] v122 start_mod complete; CustomExportFix + BaseTimeout(180s) + HD Voice + V-PTT HUD Icon + HigeFun + LatestVersionCheck + NetCompat + AllLobbies registered!\n");
    return (void*)g_ModStorage;
}

__declspec(dllexport) void uninstall_mod(void* mod) {
    RestoreHigeDefaults();
    DoSetAllowVersionMismatch(0);
    DoSetBaseJoinTimeout(0);
    DoSetVoiceFilter(0, 0);
    DoSetVoiceQuality(0, NULL, NULL, NULL);
    if (g_OpusEncodeStub) {
        VirtualFree(g_OpusEncodeStub, 0, MEM_RELEASE);
        g_OpusEncodeStub = NULL;
    }
    ReleaseAllLobbiesSearch();
    StopVersionCheckWorker();
    StopTranslatorWorker();
    if (mod && g_ModConstructed && pModDtor) {
        DoSetMaxLobbyPlayers(4);
        DoSetDisableHostMigration(0);
        DoSetPreventHostAutoLeave(0);
        DoSetFixCustomExport(0, NULL);
        pModDtor(mod);
        g_ModConstructed = 0;
    }
}

BOOL WINAPI DllMain(HINSTANCE hInst, DWORD reason, LPVOID reserved) {
    (void)hInst; (void)reserved;
    if (reason == DLL_PROCESS_DETACH) {
        DoSetAllowVersionMismatch(0);
        DoSetBaseJoinTimeout(0);
        DoSetVoiceFilter(0, 0);
        DoSetVoiceQuality(0, NULL, NULL, NULL);
    }
    return TRUE;
}
