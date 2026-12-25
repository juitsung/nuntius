# 架構與技術選型

## 1. 技術選型

| 項目 | 選擇 | 理由 |
|---|---|---|
| 語言 / UI | Swift 5.9 + SwiftUI，iOS 17+ | iPhone 11（A13）可升到 iOS 18，SwiftUI 足以做簡潔介面 |
| SIP 堆疊 | **PJSIP 2.17（pjsua C API）** | 輕量、成熟、與舊版 Asterisk chan_sip 相容性佳；GPLv2/商業雙授權（Teluu）。以 `scripts/build-pjsip.sh` 自行編譯成 `Vendor/pjsip.xcframework`，再以 Objective-C 薄包裝（`RedezPjsua`）橋接給 Swift |
| 系統通話整合 | CallKit | 原生來電畫面、鎖定畫面接聽、藍牙/CarPlay、通話紀錄 |
| 背景來電 | 目前：背景無聲音訊（BackgroundKeepAlive）；正式：Local Push Connectivity 或 PushKit | iOS 會暫停背景 App 而中斷 SIP 連線。免費 Apple ID 只能用 UIBackgroundModes=audio 播放無聲音訊維持 App 執行（較耗電、不適合上架）。取得付費帳號後，區網情境建議改用 Local Push Connectivity（NEAppPushProvider：在指定 Wi‑Fi 下由系統擴充維持 SIP 註冊，收到 INVITE 時喚醒 App 並呼叫 CallKit），外網情境用 PushKit + 推播閘道 |
| QR 掃描 | AVFoundation `AVCaptureMetadataOutput` | 不需第三方套件 |
| 機密資料 | Keychain | 分機密碼不落地到 UserDefaults |

## 2. 分層

```
 SwiftUI Views ──► PhoneController (@MainActor, ObservableObject)
                        │            │
                        │            └─► CallKitManager ◄─► iOS 通話介面
                        ▼
                  SIPEngine (protocol)
                   ├─ PjsipSIPEngine      ← 正式（Swift：狀態對應、UUID 管理）
                   │     └─ RedezPjsua      ← Objective-C 包裝 pjsua C API
                   │           └─ Vendor/pjsip.xcframework
                   └─ MockSIPEngine       ← SwiftUI 預覽
```

UI 只認 `PhoneController`；`PhoneController` 只認 `SIPEngine` 協定。
通話的 UUID 同時作為 CallKit 的 call UUID，避免對應錯亂；`PjsipSIPEngine` 維護 UUID ↔ pjsua call id 對照表。

### 2.1 PJSIP 整合重點

- **執行緒**：pjsua 回呼在 PJSIP 內部執行緒發生，`RedezPjsua` 一律轉到主執行緒再通知 `SIPEngineDelegate`；
  從主執行緒或 CallKit 佇列呼叫 pjsua 前會先 `pj_thread_register`。
- **音訊與 CallKit**：啟動時 `pjsua_set_no_snd_dev()` 不佔用音訊裝置；CallKit `didActivate` 時才開啟裝置，
  `didDeactivate` 時關閉。回音消除使用 iOS CoreAudio 內建的 VPIO。
- **舊 Asterisk 相容**：只開 PCMU → PCMA → G.722 → GSM；關閉 ICE、STUN、SRTP、RTCP-mux、視訊。User-Agent 為 `Nuntius/0.1`（SIP token 不可含空白）。
- **通話控制**：保留以 re-INVITE（sendonly）實作；靜音在會議橋層中斷「麥克風 → 通話」；DTMF 使用 RFC 2833。
- **傳輸**：UDP、TCP；TLS 需以 OpenSSL 重新建置 PJSIP 後才開放（目前選 TLS 會顯示錯誤）。
- **一次一通**：已有通話時，新來電回 486 Busy Here（UI 一次只處理一通）。

## 3. QR Code 註冊格式 v1

```
nuntius://provision?v=1&user=<分機>&pass=<密碼>&domain=<PBX>[&port=5060][&transport=udp|tcp|tls][&name=<顯示名>][&auth=<驗證帳號>][&proxy=<外撥代理>]
```

- 必填：`user`、`pass`、`domain`
- `v` 用於日後格式升級
- 安全性：QR 內含密碼，請當作密碼保管。

## 4. 功能

### 4.1 訊息（SIP MESSAGE, RFC 3428）
- 已實作基本收發（`pjsua_im_send` / `on_pager2`，text/plain）。
- PBX 需支援轉送 MESSAGE（Asterisk PJSIP `message_context`、FreePBX 的 SMS/Chat 模組、3CX 不支援標準 MESSAGE）。
- 對話與已讀時間存在本機（`MessageStore`，最多 1000 則）。

### 4.2 註冊開關
- 「註冊此分機」存在 UserDefaults `redez.registrationEnabled`（讀不到視為開啟；登出時重設）。
- 關閉：`engine.unregister()`（先取消 BLF 訂閱）→ 狀態「已停用」；心跳、網路變更、回到前景、背景保活、關閉提醒、撥號與訊息全部略過。
- 儲存帳號／掃 QR Code 不改變開關；關閉時只存檔不註冊。

### 4.3 分機狀態（BLF）
- 訂閱：每個 BLF 分機在 `RedezPjsua` 建一個 pjsua buddy（`subscribe_dlg_event`，RFC 4235 `Event: dialog`）；註冊成功（2xx）後才送 SUBSCRIBE，登出／換帳號前先取消，網路變更後於重新註冊成功時重建。
- 燈號：`BLFState.fromDialogInfo` 把 NOTIFY 的 dialog-info 對應成 閒置／響鈴／通話中／離線／未知。重新訂閱期間 pjsua 會先回報 SENT/ACCEPTED（＝未知），`PjsipSIPEngine` 已有燈號時略過這個暫時狀態，避免燈號閃爍。
- **定期更新**：間隔存在 UserDefaults `redez.blf.refreshInterval`（`BLFRefreshInterval`：0＝關閉、15、30、60、300 秒；讀不到或不認得的值視為 60 秒）。`PhoneController` 以 `Timer`（RunLoop `.common`、10% tolerance）觸發 `refreshBLF(trigger:)`：
  - 條件（`BLFRefreshPolicy`）：已註冊、「註冊此分機」開啟、有 BLF 分機；背景時需開啟「背景待機接聽來電」（否則 App 會被暫停）；距上次更新不到 3 秒略過，避免定時／手動／回到前景重疊。
  - 另外在開啟「分機狀態」分頁、App 回到前景、變更間隔時各更新一次；分頁可下拉或按工具列 ↻ 立即更新（`refreshBLFAndWait` 等 NOTIFY 最多約 2 秒）。
  - `RedezPjsua.resubscribeBLF`：pjsua 公開的 `pjsua_buddy_update_dlg_event` 在訂閱有效時不會重送，所以透過 `pjsua_internal.h` 取得 buddy 的 dialog／evsub（鎖的取法仿照 pjsua 的 `lock_buddy`：try-lock PJSUA → try-lock dialog），在原 dialog 內送出更新的 SUBSCRIBE；依 RFC 6665 PBX 會立即回一個帶目前狀態的 NOTIFY。訂閱已終止（例如 PBX 重開機後回 481）或第一次 SUBSCRIBE 連續兩次更新仍無回應時，刪除並重新建立 buddy；被 PBX 明確拒絕（403／404／489）者最多每 5 分鐘重試一次。同一分機 5 秒內不重送。
  - 訂閱期限：pjsua 第一次 SUBSCRIBE 固定用 `PJSIP_DLG_EVENT_DEFAULT_EXPIRES`（600 秒，編譯時決定）；定期更新送出的 SUBSCRIBE 帶 `Expires: 300`，之後 pjsip 自動續訂也沿用 300 秒，讓遺失的訂閱更快被發現。Asterisk chan_sip 接受 `subminexpiry`（預設 60）～`submaxexpiry`（預設 3600）之間的值。
  - 「最後更新 HH:mm:ss」＝`PhoneController.blfLastUpdated`：每收到 NOTIFY（含狀態未變）時更新（1 秒內合併一次）；登出、停用註冊、重新註冊時清除。
  - 診斷記錄只記：間隔變更、重建訂閱／送出失敗（相同內容不重複記，恢復時記一次「已恢復正常」）、訂閱終止原因（同一分機相同原因只記一次）。

### 4.4 語音信箱（MWI）
- 訂閱：`pjsua_acc_config.mwi_enabled`（`Event: message-summary`，RFC 3842，`mwi_expires` 3600 秒），註冊成功後 pjsua 自動送 SUBSCRIBE；訂閱終止後，每次註冊更新（約 2 分鐘）會自動重建。也開啟 `enable_unsolicited_mwi`，接受 chan_sip `mailbox=` 主動送來的 NOTIFY。
- 立即檢查：pjsua 沒有公開「更新 MWI」的 API，`RedezPjsua.checkVoicemail` 用 `pjsua_acc_get_config` 取得目前設定，只把 `mwi_expires` 在 3600／3601 間切換後 `pjsua_acc_modify`，pjsua 會強制重送 SUBSCRIBE（其他設定相同，不會重新註冊）。
- 解析：`VoicemailSummary.parse`（`Messages-Waiting`、`Message-Account`、`Voice-Message: 新/舊 (緊急新/緊急舊)`）。狀態 `VoicemailStatus`：未知 → 查詢中 → 摘要／無法取得。已有摘要時訂閱終止只記錄、保留留言數。
- 呈現：撥號畫面右上角信箱按鈕（紅色數字，點一下撥打信箱）、「更多」分頁徽章、「更多 → 語音信箱」畫面；App 圖示徽章（`setBadgeCount`）與新留言增加時的本機通知（`VoicemailNotifier`，第一次收到摘要不通知）。
- 信箱號碼：`SIPAccount.voicemail`（`VoicemailSettings`，預設 `*97`），QR Code 欄位 `vm`。

### 4.5 iPhone 原生整合
設定：`NativeIntegrationSettings`（UserDefaults `redez.native.*`，預設全開），由 `PhoneController.updateNativeSettings` 即時套用並寫入診斷記錄。

| 項目 | 做法 | 免費帳號 |
|---|---|---|
| 原生通話畫面 | `CallKitManager`；App 內接聽／掛斷／靜音／保留一律送 CallKit 動作，與原生畫面同一路徑。關閉時 `callKit = nil`，改由 `AppCallAudio` 自行啟用音訊、前景響鈴、背景送本機通知；通話中切換延到通話結束 | ✅ |
| 顯示在通話記錄 | `CXProviderConfiguration.includesCallsInRecents`，變更時重建 provider | ✅ |
| 從電話 App 回撥 | `NSUserActivityTypes`（INStartCallIntent / INStartAudioCallIntent）＋ `.onContinueUserActivity` → `dialFromSystem`（等註冊成功最多 20 秒） | ✅ |
| 聯絡人名稱 | `ContactDirectory` 一次載入號碼快取（+886 ↔ 0 開頭），BLF 自訂名稱優先；只在使用者開啟時要求權限 | ✅ |
| 撥號頁選聯絡人 | `CNContactPickerViewController`（不需權限） | ✅ |
| 來電辨識（Call Directory 擴充） | 需 App Group 與 App 共用資料 | ❌ 需付費帳號 |
| PushKit／Local Push Connectivity | 背景來電喚醒 | ❌ 需付費帳號 |
