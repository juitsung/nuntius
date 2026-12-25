# Architecture and technology choices

## 1. Technology choices

| Area | Choice | Why |
|---|---|---|
| Language / UI | Swift 5.9 + SwiftUI, iOS 17+ | iPhone 11 (A13) can be upgraded to iOS 18, and SwiftUI is all we need for a simple interface |
| SIP stack | **PJSIP 2.17 (pjsua C API)** | Lightweight, mature, and works well with older Asterisk chan_sip; dual-licensed under GPLv2 and a commercial license (Teluu). We build it ourselves with `scripts/build-pjsip.sh` into `Vendor/pjsip.xcframework`, then bridge it to Swift through a thin Objective-C wrapper (`RedezPjsua`) |
| System call integration | CallKit | Native incoming call screen, answering from the Lock Screen, Bluetooth/CarPlay, call history |
| Incoming calls in the background | Now: silent background audio (BackgroundKeepAlive). Production: Local Push Connectivity or PushKit | iOS suspends apps in the background, which drops the SIP connection. With a free Apple ID, the only option is to keep the app running by playing silent audio with UIBackgroundModes=audio (uses more battery and isn't suitable for the App Store). Once a paid account is available, we recommend Local Push Connectivity for local networks (NEAppPushProvider: on specified Wi‑Fi networks, a system extension keeps the SIP registration alive, wakes the app when an INVITE arrives, and calls CallKit), and PushKit plus a push gateway for connections from outside the network |
| QR scanning | AVFoundation `AVCaptureMetadataOutput` | No third-party packages needed |
| Sensitive data | Keychain | Extension passwords are never written to UserDefaults |

## 2. Layers

```
 SwiftUI Views ──► PhoneController (@MainActor, ObservableObject)
                        │            │
                        │            └─► CallKitManager ◄─► iOS call UI
                        ▼
                  SIPEngine (protocol)
                   ├─ PjsipSIPEngine      ← Production (Swift: state mapping, UUID management)
                   │     └─ RedezPjsua      ← Objective-C wrapper around the pjsua C API
                   │           └─ Vendor/pjsip.xcframework
                   └─ MockSIPEngine       ← SwiftUI previews
```

The UI only knows about `PhoneController`, and `PhoneController` only knows about the `SIPEngine` protocol.
Each call's UUID is also its CallKit call UUID, which prevents mix-ups. `PjsipSIPEngine` maintains the UUID ↔ pjsua call ID map.

### 2.1 PJSIP integration notes

- **Threads**: pjsua callbacks run on PJSIP's internal threads. `RedezPjsua` always switches to the main thread before notifying `SIPEngineDelegate`.
  Before calling pjsua from the main thread or a CallKit queue, it calls `pj_thread_register`.
- **Audio and CallKit**: at startup, `pjsua_set_no_snd_dev()` keeps the app from holding the audio device. The device is opened only on CallKit `didActivate`
  and closed on `didDeactivate`. Echo cancellation uses VPIO, which is built in to iOS CoreAudio.
- **Compatibility with older Asterisk**: only PCMU → PCMA → G.722 → GSM are enabled. ICE, STUN, SRTP, RTCP-mux, and video are off. The User-Agent is `Nuntius/0.1` (SIP tokens can't contain spaces).
- **Call control**: hold uses a re-INVITE (sendonly). Mute disconnects "microphone → call" at the conference bridge. DTMF uses RFC 2833.
- **Transport**: UDP and TCP. TLS will be available only after PJSIP is rebuilt with OpenSSL (for now, choosing TLS shows an error).
- **One call at a time**: if there's already a call, new incoming calls get 486 Busy Here (the UI handles only one call at a time).

## 3. QR code registration format v1

```
nuntius://provision?v=1&user=<extension>&pass=<password>&domain=<PBX>[&port=5060][&transport=udp|tcp|tls][&name=<display name>][&auth=<auth username>][&proxy=<outbound proxy>]
```

- Required: `user`, `pass`, `domain`
- `v` is there for future format upgrades
- Security: the QR code contains the password, so protect it like a password.

## 4. Features

### 4.1 Messages (SIP MESSAGE, RFC 3428)
- Basic sending and receiving is in place (`pjsua_im_send` / `on_pager2`, text/plain).
- The PBX must support relaying MESSAGE (Asterisk PJSIP `message_context`, or the FreePBX SMS/Chat module; 3CX doesn't support standard MESSAGE).
- Conversations and last-read times are stored on the device (`MessageStore`, up to 1,000 messages).

### 4.2 Registration switch
- "Register this extension" is stored in UserDefaults as `redez.registrationEnabled` (treated as on if missing; reset on sign-out).
- Turning it off: `engine.unregister()` (cancels BLF subscriptions first) → status "Disabled". Heartbeats, network changes, returning to the foreground, background keep-alive, the app-closed reminder, calling, and messaging are all skipped.
- Saving the account or scanning a QR code doesn't change the switch. When it's off, the app saves the settings without registering.

### 4.3 Extension status (BLF)
- Subscriptions: `RedezPjsua` creates one pjsua buddy per BLF extension (`subscribe_dlg_event`, RFC 4235 `Event: dialog`). SUBSCRIBE is sent only after registration succeeds (2xx). Subscriptions are canceled before signing out or switching accounts, and rebuilt after a network change once re-registration succeeds.
- Lights: `BLFState.fromDialogInfo` maps the dialog-info in each NOTIFY to idle, ringing, busy, offline, or unknown. While re-subscribing, pjsua first reports SENT/ACCEPTED (= unknown). If `PjsipSIPEngine` already has a status, it ignores this temporary state so the light doesn't flicker.
- **Periodic refresh**: the interval is stored in UserDefaults as `redez.blf.refreshInterval` (`BLFRefreshInterval`: 0 = off, 15, 30, 60, or 300 seconds; a missing or unrecognized value counts as 60 seconds). `PhoneController` uses a `Timer` (RunLoop `.common`, 10% tolerance) to trigger `refreshBLF(trigger:)`:
  - Conditions (`BLFRefreshPolicy`): registered, "Register this extension" is on, and there are BLF extensions. In the background, "Stay available in background" must also be on (otherwise the app gets suspended). A refresh is skipped if the last one was less than 3 seconds ago, so timer, manual, and return-to-foreground refreshes don't overlap.
  - It also refreshes once whenever the Extensions tab opens, the app returns to the foreground, or the interval changes. In the tab, pull down or tap ↻ in the toolbar to refresh right away (`refreshBLFAndWait` waits up to about 2 seconds for a NOTIFY).
  - `RedezPjsua.resubscribeBLF`: pjsua's public `pjsua_buddy_update_dlg_event` doesn't resend while the subscription is active. So we get the buddy's dialog/evsub through `pjsua_internal.h` (locking the same way as pjsua's `lock_buddy`: try-lock PJSUA → try-lock dialog) and send a refresh SUBSCRIBE within the existing dialog. Per RFC 6665, the PBX immediately replies with a NOTIFY containing the current state. If the subscription has been terminated (e.g., a 481 after the PBX restarts), or the first SUBSCRIBE still has no response after two refreshes in a row, the buddy is deleted and recreated. If the PBX explicitly rejects it (403/404/489), the app retries at most once every 5 minutes. It won't resend for the same extension within 5 seconds.
  - Subscription expiration: pjsua's first SUBSCRIBE always uses `PJSIP_DLG_EVENT_DEFAULT_EXPIRES` (600 seconds, set at compile time). SUBSCRIBEs sent by the periodic refresh carry `Expires: 300`, and pjsip's automatic renewals then keep using 300 seconds, so lost subscriptions are detected sooner. Asterisk chan_sip accepts values from `subminexpiry` (default 60) to `submaxexpiry` (default 3600).
  - "Last updated HH:mm:ss" = `PhoneController.blfLastUpdated`. It updates on every NOTIFY, even if the state hasn't changed (updates within 1 second are combined). It's cleared on sign-out, when registration is turned off, and on re-registration.
  - The diagnostics log records only interval changes, rebuilt subscriptions and send failures (repeats aren't logged; recovery is logged once), and why a subscription was terminated (logged once per extension for the same reason).

### 4.4 Voicemail (MWI)
- Subscription: `pjsua_acc_config.mwi_enabled` (`Event: message-summary`, RFC 3842, `mwi_expires` 3600 seconds). pjsua sends SUBSCRIBE automatically once registration succeeds. If the subscription is terminated, it's rebuilt automatically at each registration refresh (about every 2 minutes). `enable_unsolicited_mwi` is also on, so the app accepts unsolicited NOTIFYs sent by chan_sip `mailbox=`.
- Check now: pjsua has no public API for refreshing MWI. `RedezPjsua.checkVoicemail` gets the current settings with `pjsua_acc_get_config`, toggles only `mwi_expires` between 3600 and 3601, and calls `pjsua_acc_modify`. This forces pjsua to resend SUBSCRIBE (all other settings stay the same, so it doesn't re-register).
- Parsing: `VoicemailSummary.parse` (`Messages-Waiting`, `Message-Account`, `Voice-Message: new/old (urgent new/urgent old)`). `VoicemailStatus` states: unknown → checking → summary or unavailable. If there's already a summary when the subscription is terminated, the app only logs it and keeps the message count.
- Display: a voicemail button in the upper-right corner of the Keypad tab (red number; tap to call voicemail), a badge on the More tab, and the "More → Voicemail" screen. There's also an app icon badge (`setBadgeCount`) and a local notification when new messages come in (`VoicemailNotifier`; the first summary doesn't trigger one).
- Voicemail number: `SIPAccount.voicemail` (`VoicemailSettings`, default `*97`), QR code field `vm`.

### 4.5 iPhone integration
Settings: `NativeIntegrationSettings` (UserDefaults `redez.native.*`, all on by default). `PhoneController.updateNativeSettings` applies changes right away and writes them to the diagnostics log.

| Item | How it works | Free account |
|---|---|---|
| Native call screen | `CallKitManager`. Answering, hanging up, muting, and holding in the app always go through CallKit actions, the same path as the native screen. When off, `callKit = nil` and `AppCallAudio` activates audio itself, rings in the foreground, and sends a local notification in the background. If switched during a call, the change waits until the call ends | ✅ |
| Show in call history | `CXProviderConfiguration.includesCallsInRecents`; the provider is rebuilt when this changes | ✅ |
| Call back from the Phone app | `NSUserActivityTypes` (INStartCallIntent / INStartAudioCallIntent) + `.onContinueUserActivity` → `dialFromSystem` (waits up to 20 seconds for registration) | ✅ |
| Contact names | `ContactDirectory` loads a number cache in one pass (+886 ↔ leading 0). Custom BLF names take priority. Permission is requested only when the user turns this on | ✅ |
| Choose a contact on the Keypad tab | `CNContactPickerViewController` (no permission needed) | ✅ |
| Caller ID (Call Directory extension) | Requires an App Group to share data with the app | ❌ Requires a paid account |
| PushKit / Local Push Connectivity | Wakes the app for incoming calls in the background | ❌ Requires a paid account |
