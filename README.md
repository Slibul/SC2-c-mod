# SC2 Custom Marathon & Multiplayer Expansion Mod v2.0.2

그림자 복도 2 (**Shadow Corridor 2**, UE 5.8.3)용 UE4SS v4.0.0 기반 **커스텀 마라톤 · 스테이지 기믹 에디터 · 멀티플레이 확장 모드**입니다.

- **바닐라 게스트 100% 호환**: 멀티플레이 시 **호스트만 설치**해도 바닐라(미설치) 게스트와 함께 플레이할 수 있습니다.
- **리더보드·스코어 어택 안전**: 스코어 어택, 곡옥 챌린지, 바닐라 마라톤 및 리더보드에는 절대 개입하지 않습니다.
- **5개 언어 지원**: 한국어 · English · 日本語 · 简体中文 · 繁體中文 (게임 언어 자동 감지 또는 수동 전환).

---

## 빠른 설치 (EXE 설치 프로그램 — 추천)

1. **[Releases](https://github.com/Slibul/SC2-c-mod/releases)** 페이지에서 **`SC2_CustomMarathonMod_v2.0.2_Setup.exe`** 를 다운로드합니다.
2. EXE를 실행합니다.
   - Steam `ShadowCorridor2` 설치 경로를 자동으로 찾습니다(직접 찾아보기 가능).
   - **UE4SS v4.0.0**이 미설치된 경우 공식 `RE-UE4SS v4.0.0`을 자동 다운로드 및 설치합니다.
   - 기존 설정·기록(`Data\config.json`, `records.json`, `suspend.json`)을 자동으로 보존합니다.
3. **[설치]** 버튼을 누르고 게임을 실행합니다. (같은 EXE에서 **[제거]** 버튼으로 깔끔하게 삭제 가능)

### 수동 설치 (PowerShell)
UE4SS v4.0.0이 이미 설치된 환경에서는 아래 명령으로도 설치/제거할 수 있습니다.

```powershell
# 설치 (Steam 경로 자동 탐색)
powershell -ExecutionPolicy Bypass -File .\install.ps1

# 경로 직접 지정
powershell -ExecutionPolicy Bypass -File .\install.ps1 -GameRoot "C:\Program Files (x86)\Steam\steamapps\common\ShadowCorridor2"

# 제거
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
```

---

## 주요 기능 (v2.0.2)

### 1. 커스텀 마라톤 (Custom Game 네이티브 UI 탭)
- 지정 코스 / 랜덤 코스 / 무한 엔드리스(`F8` 정산 종료)
- 규칙 적용 방식(현재 커스텀 고정 / 층별 스테이지 프리셋 / 커스텀 슬롯 순환 / 점진 강화)
- 시드 규칙, 사망 규칙(즉시 종료 / 재도전 허용), 중단 저장·이어하기, 최고 기록 저장
- 멀티플레이 호스트용 Extra → Custom Game 탭 잠금 해제 및 멀티 협동 곡옥 기믹 지원

### 2. 스테이지 기믹 에디터 (커스텀 게임 · 일반 스테이지 독립 탭)
- **커스텀 게임 `[스테이지 기믹]` 탭**과 **스테이지 선택 화면 `[스테이지 기믹]` 탭**이 **완전히 독립된 설정**(`customStageGimmick` / `normalStageGimmick`)으로 분리 저장됩니다. (스코어 어택·챌린지·리더보드 제외)
- **9종 스테이지 기믹 개별 제어 (`OFF` / `기본` / `추가`)**:
  1. 1장 이계의 학사: 학교 종소리
  2. 2장 장마의 복도: 저주 비 · 우천수
  3. 3장 수국의 골목: 시간 주기 불결한 인간 파도 + 경고음(`Siren` / `Electoro_Down`)
  4. 4장 영혼이 머무는 곳: 유령 비명 (획득자 기준 발동)
  5. 5장 제사장: 기계인형 (출현 수·상한 최대 60)
  6. 7장 유리의 누각: 유리 지대 (붉은 크리스탈 HISM + 바닥 MPC 동기화)
  7. 8장 숲의 마을: 포자 버섯 지대 (원본 보라 포자 안개 + 바닥 MPC + 스테미나 저하 동기화)
  8. 8장 숲의 마을: 구역 폭발 버섯(호박) 배치 (모든 구역 경계 자동 배치 / 최대 60, 호스트·게스트 양쪽 폭발 보장)
  9. DLC 매미의 복도: 피안화 덩굴 전 맵 개화 + 영원의 배회자 추적
- 기믹 범위 배율(`25% ~ 300%`, 오브젝트 메시는 정상 `1.0x` 크기 유지), **맵 전역 설정**(1장 종소리 / 4장 유령 비명 / 7장 유리 지대(발동·상시) / 8장 포자 버섯(발동·상시)), 지대형 동시 생성(`1 ~ 3`), 커스텀 배회자 9종 상한 `60` 확장

### 3. 멀티플레이 확장 & 최적화 (호스트 전용, 바닐라 게스트 호환)
- 방 최대 인원 확장(`2 ~ 64인`, `SC2_LobbyNative` 네이티브 EOS 연동)
- 실시간 방제 인원수 표시 및 방제 자동 번역(내 방 영어·일본어 병기 + 방 목록 번역)
- 외국어 채팅 자동 번역
- 게임 중 중도 난입 지원 (로비 자동 재개방, 맵/시드/문/곡옥/활성 기믹 분산 동기화, 생존/달팽이/보스 관전 모드 선택)
- 실시간 현황 HUD(`F2`): 플레이어별 생존 상태·거리·장착 카루타·**인벤토리 표시** (바닐라 게스트는 패시브·나침반·광원 상태 확정 표시 및 사용/광원 획득 간접 추적, 모드 설치 게스트는 사용·패시브·광원 100% 실시간 동기화)
- 게스트 렉/통신 최적화, 로컬 저사양 경량 모드, 결과창 잠수 자동 스킵(`F6` 즉시 넘기기)

### 4. 단축키 (호스트/싱글)
| 키 | 기능 |
|---|---|
| `F1` | 관리자 모드 패널 열기/닫기 |
| `F2` | 대기실·생존·카루타·인벤토리 현황 HUD 토글 |
| `F3` | 중도 난입용 로비 수동 재개방 |
| `F4` | 공허/동기화 이탈 게스트 강제 재동기화 |
| `F5` | 전원 소집 / 끼임 탈출 |
| `F6` | 결과창 대기 즉시 넘기기 |
| `F7` | 로컬 조작 잠김 복구 |
| `F8` | 무한 엔드리스 마라톤 정산 종료 |

---

## 포함 파일 구성
```text
SC2-c-mod/
├── Mods/
│   ├── SC2_CustomMarathonMod/      # UE4SS Lua 모드 본체
│   └── SC2_LobbyNative/            # UE4SS C++ 네이티브 헬퍼 (소스 + main.dll)
├── installer/                      # 원클릭 GUI 설치 프로그램 소스 및 빌드 스크립트
├── install.ps1                     # PowerShell 설치 스크립트
├── uninstall.ps1                   # PowerShell 제거 스크립트
└── README.md
```

## 빌드 방법 (선택)
- **설치 EXE 빌드** (Windows 내장 .NET Framework 4.x `csc.exe` 사용, 추가 SDK 불필요):
  ```powershell
  powershell -ExecutionPolicy Bypass -File .\installer\build_installer.ps1
  ```
- **네이티브 DLL 빌드**: `Mods\SC2_LobbyNative\src\sc2_lobby_native.c` (TCC x86_64 Windows: `tcc -Wall -shared -o main.dll sc2_lobby_native.c -lkernel32`)
