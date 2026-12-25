# 舊版 Asterisk（chan_sip）對接說明

App 已預設成適合舊版 Asterisk 的設定：只用 G.711 (ulaw/alaw)、G.722、GSM 編碼，
並關閉 ICE、STUN、AVPF。PBX 那邊請確認下列項目。

## 1. 先確認版本與 SIP 通道

在 PBX 主機上執行：

```bash
asterisk -rx "core show version"
asterisk -rx "module show like chan_sip"
asterisk -rx "module show like pjsip"
asterisk -rx "sip show peers"        # chan_sip 時用
```

## 2. sip.conf 測試分機範例（chan_sip）

```ini
[general]
udpbindaddr=0.0.0.0:5060
srvlookup=no
; 訊息（SIP MESSAGE）需要 Asterisk 10 以上
accept_outofcall_message=yes
outofcall_message_context=messages

[1001]
type=friend
host=dynamic
secret=分機密碼
context=from-internal      ; 依您 PBX 實際的撥號 context
disallow=all
allow=ulaw
allow=alaw
allow=g722
allow=gsm
nat=force_rport,comedia    ; 很舊的版本寫 nat=yes
qualify=yes
directmedia=no             ; 很舊的版本寫 canreinvite=no
dtmfmode=rfc2833
```

修改後：`asterisk -rx "sip reload"`。

## 3. 訊息轉送 dialplan（extensions.conf，Asterisk 10+）

```ini
[messages]
exten => _X.,1,Set(TO=${CUT(MESSAGE(to),@,1)})
 same => n,MessageSend(sip:${EXTEN},${MESSAGE(from)})
 same => n,Hangup()
```

Asterisk 1.8 以前沒有 out-of-call MESSAGE，訊息功能將無法使用（通話不受影響）。

## 4. 常見問題

| 症狀 | 可能原因 |
|---|---|
| 一直「註冊中」 | iPhone 沒允許「區域網路」權限；手機不在同一網段（Wi‑Fi 訪客網路、VPN）；VM 網路用了 NAT 而非橋接；防火牆擋 UDP 5060 |
| 401/403 註冊失敗 | 帳號密碼錯，或分機有設 `permit/deny` 限制 IP |
| 撥出 488 Not Acceptable | codec 對不上：分機需 `allow=ulaw` 或 `alaw` |
| 接通但單向無聲 | RTP 埠（預設 10000–20000/UDP）被擋，或缺 `nat=force_rport,comedia` / `directmedia=no` |
| 通話約 30 秒斷線 | ACK 收不到，多半也是 NAT 設定問題 |

除錯：`asterisk -rvvv` 後執行 `sip set debug on`，再從手機註冊或撥號，查看輸出。

## 5. 分機狀態（BLF）與代接

App 的「分機狀態」分頁會對每個監看的分機送出 `SUBSCRIBE`（`Event: dialog`，RFC 4235），
PBX 依 dialplan 的 **hint** 回 `NOTIFY`（`application/dialog-info+xml`）。燈號對應：

| PBX 回報 | 燈號 |
|---|---|
| `<state>terminated</state>` 或沒有 `<dialog>` | 🟢 閒置 |
| `<state>early</state>`（`direction="recipient"`） | 🔴 紅燈閃爍：響鈴（可代接） |
| `<state>confirmed</state>`（含保留中） | 🔴 通話中 |
| 訂閱失敗（404、489 等）或尚未註冊 | ⚪ 灰燈：離線／未知（卡片上會顯示原因碼） |

註：chan_sip 的 dialog-info 對「分機未註冊（UNAVAILABLE）」多半也回 `terminated`，所以未上線的分機可能顯示成閒置。

### 5.1 sip.conf

```ini
[general]
allowsubscribe=yes          ; 允許 SUBSCRIBE（預設就是 yes；設成 no 會回 489 Bad Event）
subscribecontext=blf-hints  ; 訂閱時到哪個 context 找 hint（也可寫在各分機）
notifyringing=yes           ; 響鈴時也送 NOTIFY（沒開的話響鈴會顯示成閒置）
notifyhold=yes              ; 保留時送 NOTIFY
callcounter=yes             ; 追蹤通話數，才能回報「通話中」（舊版用 call-limit=10 / limitonpeers=yes）

[146]
type=friend
; …原本的設定…
subscribecontext=blf-hints  ; 若 [general] 沒設，可逐一設定
callcounter=yes             ; 或 call-limit=10
pickupgroup=1               ; 群組代接（*8）用；同組才能互相代接
callgroup=1
```

### 5.2 extensions.conf：hint 與代接

```ini
[blf-hints]
exten => 146,hint,SIP/146
exten => 196,hint,SIP/196
exten => 198,hint,SIP/198
; 一次加一整段（Asterisk 1.8+ 支援 pattern hint 的版本才可用；不確定就逐一寫）
; exten => _1XX,hint,SIP/${EXTEN}

[from-internal]                         ; 分機撥號用的 context
include => blf-hints                    ; 若 subscribecontext 就是 from-internal，hint 直接寫在這裡也可以
; 指定代接：App 預設撥「** + 分機號」，例如 **196
exten => _**X.,1,Pickup(${EXTEN:2}@from-internal)
 same => n,Hangup()
```

群組代接代碼在 `features.conf`：

```ini
[general]
pickupexten = *8            ; Asterisk 12+ 寫在 [general]；舊版也在這裡
```

App 的代接代碼可在「更多 → 代接設定」修改（指定代接前綴、群組代接代碼），或用 QR Code 的 `pickup=`、`gpickup=` 佈建。
若 PBX 用 FreePBX，指定代接預設是 `**` + 分機號，群組代接 `*8`，與 App 預設相同。

修改後：

```bash
asterisk -rx "sip reload"
asterisk -rx "dialplan reload"
```

### 5.3 驗證

```bash
asterisk -rx "core show hints"         # 應列出 196@blf-hints: SIP/196  State:Idle  Watchers 1
asterisk -rx "sip show subscriptions"  # 應看到 App 分機（例如 146）訂閱 196、198，Type 為 dialog-info+xml
asterisk -rx "sip show inuse"          # callcounter／call-limit 是否生效
```

`Watchers` 為 0 或 `sip show subscriptions` 沒有資料：App 尚未訂閱成功，到「更多 → 診斷記錄」找 `BLF … 訂閱終止` 的原因碼：

| 原因 | 處理 |
|---|---|
| 404 Not Found | `subscribecontext` 內找不到該分機的 hint |
| 489 Bad Event | `allowsubscribe=no`，或 PBX 不支援 dialog 事件 |
| 401/403 | 驗證失敗，或分機的 `permit/deny` 擋住 |
| 一直灰燈、沒有原因 | PBX 沒有回應 SUBSCRIBE：用 `sip set debug peer 146` 看是否收到 |
| 響鈴時燈號仍是綠的 | 沒開 `notifyringing=yes` |
| 通話中燈號仍是綠的 | 沒開 `callcounter=yes`（或 `call-limit`） |
| 燈號偶爾停在舊狀態 | 開啟「更多 → 分機狀態（BLF）→ 自動更新」（預設 60 秒）：App 會定期在原訂閱內重送 SUBSCRIBE（`Expires: 300`），PBX 回 NOTIFY 帶目前狀態；PBX 重開機遺失的訂閱也會自動重建。`subminexpiry` 不可大於 300 |


## 6. 語音信箱（VoiceMail／MWI）

App 註冊成功後會送出 `SUBSCRIBE`（`Event: message-summary`）查詢留言數，也接受 PBX 主動送來的 `NOTIFY`。
撥號畫面右上角的信箱按鈕會顯示新留言數，點一下撥打信箱號碼（預設 `*97`，可在「更多 → 語音信箱」修改）。

### 6.1 sip.conf

```ini
[146]
; ...原本的分機設定...
mailbox=146@default        ; 對應 voicemail.conf 的信箱；沒有這行，PBX 不會回報留言數
subscribecontext=blf-hints ; 與 BLF 共用即可
```

`[general]` 需保留 `allowsubscribe=yes`（預設）。改完 `asterisk -rx "sip reload"`。

### 6.2 voicemail.conf 與 dialplan

```ini
; voicemail.conf
[default]
146 => 1234,分機146
```

```ini
; extensions.conf（分機所在的 context）
exten => *97,1,Answer()
 same => n,VoiceMailMain(${CALLERID(num)}@default)
 same => n,Hangup()

; 分機沒接時轉語音信箱（原本的撥號規則內）
exten => 146,1,Dial(SIP/146,20)
 same => n,VoiceMail(146@default,u)
 same => n,Hangup()
```

### 6.3 驗證

```bash
asterisk -rx "voicemail show users"      # 146 的 NewMsg 數量
asterisk -rx "sip show peer 146" | grep -i mailbox
asterisk -rx "sip show subscriptions"    # 應看到 146 的 Type 為 mwi（或 message-summary）
asterisk -rx "sip notify clear-mwi 146"  # 測試：PBX 主動送一次 NOTIFY（需 sip_notify.conf 有 clear-mwi）
```

App 畫面「更多 → 語音信箱」若顯示「無法取得留言狀態」，看原因：

| 原因 | 處理 |
|---|---|
| Not Found（404） | 分機沒有設定 `mailbox=`，或信箱不存在 |
| Bad Event（489） | `allowsubscribe=no`，或 PBX 不支援 message-summary |
| Forbidden（403） | 分機的 `permit/deny` 或驗證擋住 |
| 一直「查詢中」 | PBX 沒有回應：`sip set debug peer 146` 看是否收到 SUBSCRIBE |

即使訂閱被拒絕，仍可直接撥打信箱號碼收聽留言。
