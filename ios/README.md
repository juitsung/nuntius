# Nuntius — iPhone SIP 網路電話

支援 iPhone 11 以上（iOS 17+）的 SIP 軟體電話，掃描 QR Code 即可註冊到 PBX。
模型、SIP 引擎與共用畫面在 [`shared/apple`](../shared/README.md)。

## 目前功能

| 功能 | 狀態 |
|---|---|
| QR Code 掃描註冊（唯一的帳號設定方式） | ✅ |
| SIP 註冊（UDP/TCP）、狀態燈號、重新註冊 | ✅（PJSIP） |
| 註冊開關（暫停／恢復註冊此分機，帳號保留） | ✅「更多 → 帳號 → 註冊此分機」或點撥號頁的註冊燈號；停用時不撥號、不背景待機、不提醒重新開啟 |
| TLS / SRTP 加密 | ⏳ 需以 OpenSSL 重新建置 PJSIP |
| 撥號盤、撥出/接聽/掛斷、靜音、擴音、保留、DTMF | ✅ |
| CallKit 原生來電介面、通話紀錄 | ✅ 來電顯示聯絡人／BLF 名稱、原生與 App 內靜音／保留／擴音同步、出現在電話 App「最近通話」可回撥 |
| iPhone 原生整合開關（更多 → iPhone 原生整合） | ✅ 原生通話畫面（關閉時改用 App 內畫面＋通知）、通話記錄、聯絡人名稱 |
| 撥號頁從聯絡人選號碼、通話紀錄顯示聯絡人名稱 | ✅ |
| 密碼存 Keychain | ✅ |
| 文字訊息（SIP MESSAGE） | ✅「更多 → 擴充功能 → 訊息」 |
| 分機狀態（BLF）：燈號顯示其他分機閒置／響鈴／通話中、一鍵撥號、指定代接／群組代接 | ✅ SIP dialog 事件訂閱（RFC 4235）；定期自動更新（關閉／15 秒／30 秒／60 秒（預設）／5 分鐘，「更多 → 分機狀態」設定）、下拉或按鈕立即更新、顯示「最後更新」時間；PBX 需開訂閱與 hint，見 [shared/docs/REDEZ_LEGACY.md](../shared/docs/REDEZ_LEGACY.md#5-分機狀態blf與代接) |
| 背景待機接聽來電 | ✅ 以背景無聲音訊維持註冊（免費 Apple ID 可用，「更多」頁可關閉） |
| 背景來電推播（PushKit / Local Push Connectivity） | ⏳ 需付費開發者帳號 |

## 介面語言

支援繁體中文、简体中文與英文（`shared/apple/Services/L10n.swift`）：

- 「更多 → 語言 → 介面語言」或歡迎畫面下方的 🌐 可切換，立即生效。「跟隨系統」依 iPhone 的系統偏好語言，中文以外一律顯示英文。
- 程式中的介面文字一律寫成 `tr("中文", "English")`；`RedezPjsua.m` 的錯誤訊息用 `RedezTr(@"中文", @"English")`。简体中文由繁體原文自動轉換（`SimplifiedChinese.swift`）。診斷記錄維持中文。單元測試固定以繁體中文執行。
- 系統權限說明在 `Resources/*.lproj/InfoPlist.strings`。

## 在 Mac 上建置

需求：Mac + Xcode 15 以上、iPhone 11 以上實機（模擬器無法測真正通話音訊）、Apple ID（免費帳號可裝到自己手機，7 天有效）。

```bash
brew install xcodegen
cd ios
cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig
./scripts/build-pjsip.sh   # 第一次（或升級 PJSIP 時）：下載並編譯 PJSIP，產生 Vendor/pjsip.xcframework
xcodegen generate          # 依 project.yml 產生 Nuntius.xcodeproj
open Nuntius.xcodeproj
```

1. `build-pjsip.sh` 會下載固定版本的 pjproject（預設 2.17，可用 `PJ_VERSION=… ./scripts/build-pjsip.sh` 更換），
   分別編譯實機 arm64 與模擬器 arm64/x86_64，合併後輸出 `Vendor/pjsip.xcframework`（約需 10–20 分鐘）。
   `Vendor/` 下的原始碼與產出不進 git，換電腦或清除後重跑即可。
2. 簽章：在 `Config/Signing.local.xcconfig` 填入您的 Team ID 與 bundle ID（此檔不提交）。
3. 接上 iPhone，選擇裝置後按 ▶︎ 執行。
4. iPhone 首次執行會詢問「區域網路」「麥克風」「相機」權限，都要允許，否則無法連到區網內的 PBX。

## 產生註冊 QR Code

```bash
pip3 install "qrcode[pil]"
python3 ../shared/tools/make_qr.py --user 1001 --pass 分機密碼 --domain pbx.example.com --name 測試分機
```

QR 內容格式：

```
nuntius://provision?v=1&user=1001&pass=分機密碼&domain=pbx.example.com&port=5060&transport=udp&name=測試分機
```

也接受 JSON：`{"v":1,"user":"1001","pass":"…","domain":"pbx.example.com"}`。

分機狀態（BLF）清單可一起佈建（選填）：URI 寫 `&blf=196,198`（或 `blf=196:櫃台,198:倉庫`），
JSON 寫 `"blf":["196","198"]`、`"blf":[196,198]` 或 `"blf":[{"number":"196","label":"櫃台"}]`；
代接代碼可帶 `pickup=**`（指定代接前綴）與 `gpickup=*8`（群組代接）。`make_qr.py` 對應 `--blf 196,198`。
語音信箱號碼可帶 `vm=*97`（預設 `*97`；`make_qr.py --vm 8500`），沒帶時保留手機上原本的設定。
QR Code 沒帶 `blf` 時，重新掃描不會清掉手機上已設定的 BLF 清單。
用 iPhone 內建相機掃 `nuntius://` 連結也會直接開啟 App 並套用。舊的 `redez://`、`etxphone://` 連結與已印出的 QR Code 格式相同，仍可使用；
要給舊版 App 掃描時，`make_qr.py` 加 `--legacy-scheme redez` 或 `--legacy-scheme etxphone`。

## 測試 PBX 的注意事項

- iPhone 與 PBX 虛擬機必須在同一網段可互通（VM 網路請設「橋接 Bridged」，不要用 NAT）。
- 先用 UDP 5060 測；若 PBX 有防火牆/fail2ban，請放行 iPhone 的 IP 與 RTP 埠範圍（Asterisk 預設 10000–20000）。
- App 只開 `ulaw (PCMU)`、`alaw (PCMA)`、`g722`、`gsm`（依此優先順序），PBX 分機至少要允許其中一種。
- 訊息功能：Asterisk/FreePBX 需在 PJSIP 端點設定 `message_context`（舊版 chan_sip 用 `accept_outofcall_message=yes` 與 `outofcall_message_context`）。

### NAT / STUN

- 「更多 → 帳號 → NAT 穿透」：STUN 開關與伺服器、ICE、自動修正 NAT 位址（rport）、keep-alive 間隔。
- **手機與 PBX 在同一區網時請關閉 STUN**（預設關閉），否則 PBX 會回不到手機。
- 從外網連回 PBX 時開啟 STUN，並在 PBX 端設定 `nat=force_rport,comedia`、`externip`/`localnet`，且路由器需轉送 SIP 5060 與 RTP 埠。
- QR Code 可帶 `stun=主機:埠號`（例如 `stun=stun.l.google.com:19302`）與 `ice=1`；`make_qr.py` 加 `--stun` 參數。

## 專案結構

```
Nuntius/
  App/        NuntiusApp（進入點）、PhoneController（中央狀態）
  Calls/      CallKitManager、AppCallAudio、BackgroundKeepAlive
  Services/   診斷記錄、简体中文轉換、關閉提醒
  UI/         撥號、更多、QR 掃描、聯絡人選擇
NuntiusTests/        單元測試
scripts/build-pjsip.sh  編譯 PJSIP 為 xcframework
docs/ARCHITECTURE.md    架構說明
../shared/apple/        模型、SIP 引擎（SIP/PJSUA 為 Objective-C 包裝）、儲存、共用畫面
../shared/tools/make_qr.py  QR 產生工具
```

## 授權

本專案以 GPL-2.0-or-later 授權，見 [LICENSE](../LICENSE)、[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) 與 [SOURCE.md](../SOURCE.md)。
App 內的「更多 → 關於 → 開源授權」顯示同一份 GPL 全文，元件清單在 `Nuntius/Resources/ThirdPartyLicenses.json`。
