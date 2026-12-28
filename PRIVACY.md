# Nuntius Privacy Policy

Effective date: December 28, 2026
Publisher: Hong Yi Technology Co., Ltd. (洪易科技股份有限公司)
Contact: service@redeztech.com

[繁體中文版在下方](#nuntius-隱私權政策)

## Summary

Nuntius is a SIP phone app that connects to the phone system (PBX) your organization or service provider runs. We do not run a server for the app, and the app contains no advertising, analytics, or tracking software. Data the app uses stays on your device, except what it must send to your PBX to make calls and send messages.

## What the app sends, and to whom

**Your PBX.** To sign in, make calls and send messages, the app sends to the PBX address you enter: your extension and login name, an authentication response (not your password in readable form), phone numbers you call or that call you, message text, and the status of extensions. Call audio goes to the address your PBX arranges, which may be the PBX or the other party. Your PBX is operated by your organization or provider, not by us. They may log calls, record calls, or keep messages and voicemail under their own policies.

**Encryption.** This version of the app does not encrypt calls, messages, or sign-in traffic (it does not use TLS or SRTP). Anyone with access to the network between you and the PBX may be able to see or hear them. Use the app only on networks you trust, or through a VPN.

**STUN server (off by default).** If you or your setup QR code turn on STUN, the app contacts the STUN server you choose (the suggested one is run by Google) to learn your public IP address. That server sees your IP address.

**Apple.** If "Show in Recents" is on, calls also appear in the iPhone Phone app's history, which Apple's system handles.

We do not sell, share, or use your data for advertising, and we receive none of it ourselves.

## What the app stores on your device

- Your SIP password, in the iOS Keychain.
- Account and app settings, and the extension list.
- Messages (the latest 1,000).
- A diagnostics log (up to 512 KB) with phone numbers and extensions of calls and messages, connection events, network details such as interface and gateway addresses, app and iOS versions, and crash summaries from Apple's MetricKit. It does not contain your password or message text. It leaves the device only if you tap Copy or Share.
- Recent calls inside the app are kept in memory only and are cleared when the app closes.

Messages and the diagnostics log may be included in your iCloud or computer backups.

## Permissions

- **Microphone:** for call audio. The app does not record calls.
- **Camera:** only to scan a setup QR code. No photo or video is saved.
- **Contacts (optional):** to show caller names. Contacts are read on the device and never uploaded. You can turn this off.
- **Local network:** to reach a PBX on your local network.
- **Notifications:** local alerts for messages, voicemail, and calls. No push server is used.

The app does not use location, photos, Bluetooth, health data, or tracking.

## Apple Watch

The watch app gets data only from your iPhone: your extension and status, up to 60 extensions with names and status, speed dials, recent numbers, voicemail counts, the current call, and short previews of up to 5 unread conversations. It sends back only commands such as dial, answer, hang up, and mute. Your password is never sent to the watch. The watch never contacts the PBX.

## Setup QR codes

A setup QR code or link contains your SIP password in plain text. Treat it like a password and do not share it.

## Deleting your data

- **Sign Out and Delete Account** removes your account settings, password, messages, and diagnostics log from the device.
- You can also delete messages one by one, or clear the diagnostics log under Diagnostics.
- Deleting the app removes its files from the device.

Sign-out cannot delete calls shown in the iPhone Phone app's Recents (delete them there), data in earlier iCloud or computer backups, or data kept by your PBX, which must be deleted by its operator.

## Children

The app is meant for business phone users and is not directed to children under 13.

## Changes

We will post any change to this policy at this address and update the effective date.

## Contact

Questions about this policy: service@redeztech.com

---

# Nuntius 隱私權政策

生效日期：2026 年 12 月 28 日
發行者：洪易科技股份有限公司
聯絡方式：service@redeztech.com

## 摘要

Nuntius 是一款 SIP 電話 App，連線到您公司或服務業者架設的電話總機（PBX）。我們沒有為這個 App 架設伺服器，App 裡也沒有廣告、分析或追蹤軟體。除了打電話和傳訊息必須送到總機的內容，App 用到的資料都留在您的裝置上。

## App 會傳送什麼、傳給誰

**您的總機。** 為了登入、通話和傳訊息，App 會把以下資料傳到您輸入的總機位址：分機和登入名稱、驗證回應（不是可讀的密碼）、您撥打或來電的號碼、訊息內容，以及分機狀態。通話語音會送到總機安排的位址，可能是總機，也可能是對方。總機由您的公司或業者經營，不是我們。他們可能依自己的規定記錄通話、錄音，或保留訊息和語音信箱。

**加密。** 這個版本的 App 不會加密通話、訊息或登入資料（沒有使用 TLS 或 SRTP）。能接觸您和總機之間網路的人，可能看得到或聽得到內容。請只在信任的網路上使用，或透過 VPN 連線。

**STUN 伺服器（預設關閉）。** 如果您或設定用的 QR Code 開啟了 STUN，App 會連到您選的 STUN 伺服器（預設建議的是 Google 的伺服器）取得您的公開 IP 位址，該伺服器會看到您的 IP 位址。

**Apple。** 如果開啟「顯示在通話記錄」，通話也會出現在 iPhone「電話」App 的通話記錄中，由 Apple 系統處理。

我們不會出售或分享您的資料，也不會用於廣告，我們自己也不會收到這些資料。

## App 在裝置上儲存的資料

- SIP 密碼，存在 iOS 鑰匙圈。
- 帳號和 App 設定、分機清單。
- 訊息（最新 1,000 則）。
- 診斷記錄（最多 512 KB）：通話和訊息的電話號碼與分機、連線事件、網路資訊（例如網路介面和閘道位址）、App 和 iOS 版本，以及 Apple MetricKit 的當機摘要。不包含密碼和訊息內容。只有在您按「拷貝」或「分享」時才會離開裝置。
- App 內的最近通話只存在記憶體中，App 關閉後就會清除。

訊息和診斷記錄可能會包含在您的 iCloud 或電腦備份裡。

## 權限

- **麥克風：**通話語音使用。App 不會錄音。
- **相機：**只用來掃描設定用的 QR Code，不會儲存照片或影片。
- **聯絡人（選用）：**用來顯示來電者姓名。聯絡人只在裝置上讀取，不會上傳，可以關閉。
- **區域網路：**連線到區域網路裡的總機。
- **通知：**訊息、語音信箱和來電的本機通知，不使用推播伺服器。

App 不使用位置、照片、藍牙、健康資料，也不追蹤您。

## Apple Watch

手錶 App 只從您的 iPhone 取得資料：您的分機和狀態、最多 60 個分機的名稱與狀態、快速撥號、最近號碼、語音信箱數量、目前通話，以及最多 5 則未讀對話的簡短預覽。手錶只會回傳撥號、接聽、掛斷、靜音等指令。密碼永遠不會傳到手錶，手錶也不會直接連線到總機。

## 設定用的 QR Code

設定用的 QR Code 或連結裡含有明文的 SIP 密碼，請當成密碼保管，不要分享給別人。

## 刪除資料

- 「登出並刪除帳號」會刪除裝置上的帳號設定、密碼、訊息和診斷記錄。
- 您也可以逐則刪除訊息，或在「診斷」裡清除診斷記錄。
- 刪除 App 會移除它在裝置上的檔案。

登出無法刪除 iPhone「電話」App 通話記錄裡的通話（請在那裡自行刪除）、先前 iCloud 或電腦備份裡的資料，以及總機保留的資料（需要由總機的經營者刪除）。

## 兒童

本 App 是給企業電話使用者用的，不以 13 歲以下兒童為對象。

## 政策變更

如有變更，我們會在這個網址公布，並更新生效日期。

## 聯絡我們

對本政策有疑問，請寄信到：service@redeztech.com
