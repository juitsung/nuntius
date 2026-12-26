# Nuntius — SIP softphone for iPhone

A SIP softphone for iPhone 11 and later (iOS 17+). Scan a QR code to register with your PBX.
The models, SIP engine, and shared screens are in [`shared/apple`](../shared/README.md).

## Current features

| Feature | Status |
|---|---|
| Register by scanning a QR code (the only way to set up an account) | ✅ |
| SIP registration (UDP/TCP), status light, re-register | ✅ (PJSIP) |
| Registration switch (pause or resume registration for this extension; the account is kept) | ✅ "More → Account → Register this extension", or tap the registration light on the Keypad tab. When off, the app doesn't place calls, stay available in the background, or remind you to reopen it |
| TLS / SRTP encryption | ⏳ Requires rebuilding PJSIP with OpenSSL |
| Dial pad, place/answer/hang up, mute, speaker, hold, DTMF | ✅ |
| Native CallKit incoming call screen, call history | ✅ Shows the contact or BLF name for incoming calls; keeps mute, hold, and speaker in sync between the native and in-app screens; calls appear in Recents in the Phone app, where you can call back |
| iPhone integration switches (More → iPhone Integration) | ✅ Native call screen (when off, uses the in-app screen plus notifications), call history, contact names |
| Pick a number from Contacts on the Keypad tab; show contact names in call history | ✅ |
| Password stored in Keychain | ✅ |
| Text messages (SIP MESSAGE) | ✅ "More → Extensions → Messages" |
| Extension status (BLF): lights show whether other extensions are idle, ringing, or busy; one-tap calling; directed and group pickup | ✅ SIP dialog event subscriptions (RFC 4235). Refreshes automatically (Off / 15 sec / 30 sec / 60 sec (default) / 5 min; set it in "More → Extension Status (BLF)"). Pull down or tap the button to refresh now. Shows the "Last updated" time. The PBX must have subscriptions and hints enabled; see [shared/docs/REDEZ_LEGACY.md](../shared/docs/REDEZ_LEGACY.md#5-extension-status-blf-and-call-pickup) |
| Answer incoming calls in the background | ✅ Stays registered by playing silent audio in the background (works with a free Apple ID; you can turn it off in the More tab) |
| Push notifications for incoming calls in the background (PushKit / Local Push Connectivity) | ⏳ Requires a paid developer account |

## App language

The app supports Traditional Chinese, Simplified Chinese, and English (`shared/apple/Services/L10n.swift`):

- Switch languages in "More → Language → App language" or with the 🌐 button at the bottom of the welcome screen. The change takes effect right away. "System default" follows the iPhone's preferred language; any language other than Chinese falls back to English.
- In code, always write UI text as `tr("<Traditional Chinese>", "<English>")`. For errors in `RedezPjsua.m`, use `RedezError(status, @"<Traditional Chinese>", @"<English>")` or `RedezSimpleError(...)`; for other text shown in the UI, use `RedezTr(...)`. Simplified Chinese is converted automatically from the Traditional Chinese text (`SimplifiedChinese.swift`). The diagnostics log is always in English, whatever the UI language: log fixed English strings, never `tr()` text (see `LogText.swift`). Unit tests always run in Traditional Chinese.
- System permission descriptions are in `Resources/*.lproj/InfoPlist.strings`.

## Building on a Mac

You'll need a Mac with Xcode 15 or later, a physical iPhone 11 or later (the simulator can't test real call audio), and an Apple ID (with a free account you can install the app on your own phone; it's valid for 7 days).

```bash
brew install xcodegen
cd ios
cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig
./scripts/build-pjsip.sh   # First time (or when upgrading PJSIP): downloads and builds PJSIP, creates Vendor/pjsip.xcframework
xcodegen generate          # Generates Nuntius.xcodeproj from project.yml
open Nuntius.xcodeproj
```

1. `build-pjsip.sh` downloads a pinned version of pjproject (2.17 by default; to use another, run `PJ_VERSION=… ./scripts/build-pjsip.sh`).
   It builds for device (arm64) and simulator (arm64/x86_64), then combines them into `Vendor/pjsip.xcframework`. This takes about 10–20 minutes.
   The source and build output under `Vendor/` are not checked in to git. If you switch computers or delete them, just run the script again.
2. Signing: enter your Team ID and bundle ID in `Config/Signing.local.xcconfig` (this file is not committed).
3. Connect your iPhone, select it as the destination, and press ▶︎ to run.
4. The first time you run the app, the iPhone asks for Local Network, Microphone, and Camera access. Allow all of them; otherwise, the app can't connect to a PBX on your local network.

## Generating a registration QR code

```bash
pip3 install "qrcode[pil]"
python3 ../shared/tools/make_qr.py --user 1001 --pass EXTENSION_PASSWORD --domain pbx.example.com --name Lobby
```

QR code format:

```
nuntius://provision?v=1&user=1001&pass=EXTENSION_PASSWORD&domain=pbx.example.com&port=5060&transport=udp&name=Lobby
```

JSON also works: `{"v":1,"user":"1001","pass":"…","domain":"pbx.example.com"}`.

You can also provision the extension status (BLF) list (optional). In a URI, use `&blf=196,198` (or `blf=196:Reception,198:Warehouse`).
In JSON, use `"blf":["196","198"]`, `"blf":[196,198]`, or `"blf":[{"number":"196","label":"Reception"}]`.
For pickup codes, add `pickup=**` (directed pickup prefix) and `gpickup=*8` (group pickup). The matching `make_qr.py` option for the BLF list is `--blf 196,198`.
To set the voicemail number, add `vm=*97` (default `*97`; `make_qr.py --vm 8500`). If it's left out, the phone keeps its current setting.
If the QR code has no `blf` field, scanning it again won't clear the BLF list already on the phone.
Scanning a `nuntius://` link with the iPhone's built-in Camera app also opens the app and applies the settings. Older `redez://` and `etxphone://` links and QR codes you've already printed use the same format and still work.
To make a QR code for an older version of the app, add `--legacy-scheme redez` or `--legacy-scheme etxphone` to `make_qr.py`.

## Tips for testing with a PBX

- The iPhone and the PBX virtual machine must be on the same subnet and able to reach each other (set the VM's network to Bridged, not NAT).
- Start with UDP 5060. If the PBX uses a firewall or fail2ban, allow the iPhone's IP address and the RTP port range (10000–20000 by default in Asterisk).
- The app only enables `ulaw (PCMU)`, `alaw (PCMA)`, `g722`, and `gsm`, in that order of preference. The PBX extension must allow at least one of them.
- Messaging: in Asterisk/FreePBX, set `message_context` on the PJSIP endpoint (for older chan_sip, use `accept_outofcall_message=yes` and `outofcall_message_context`).

### NAT / STUN

- "More → Account → NAT Traversal" has the STUN switch and server, ICE, automatic NAT address correction (rport), and the keep-alive interval.
- **Turn STUN off when the phone and the PBX are on the same local network** (it's off by default). Otherwise, the PBX can't reach the phone.
- When connecting to the PBX from outside the network, turn STUN on and set `nat=force_rport,comedia` and `externip`/`localnet` on the PBX. The router must also forward SIP port 5060 and the RTP ports.
- A QR code can include `stun=host:port` (e.g., `stun=stun.l.google.com:19302`) and `ice=1`. With `make_qr.py`, use the `--stun` option.

## Project structure

```
Nuntius/
  App/        NuntiusApp (entry point), PhoneController (central state)
  Calls/      CallKitManager, AppCallAudio, BackgroundKeepAlive
  Services/   Diagnostics log, Simplified Chinese conversion, app-closed reminder
  UI/         Keypad, More, QR scanner, contact picker
NuntiusTests/        Unit tests
scripts/build-pjsip.sh  Builds PJSIP as an xcframework
docs/ARCHITECTURE.md    Architecture overview
../shared/apple/        Models, SIP engine (SIP/PJSUA is the Objective-C wrapper), storage, shared screens
../shared/tools/make_qr.py  QR code generator
```

## License

This project is licensed under GPL-2.0-or-later. See [LICENSE](../LICENSE) and [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).
"More → About → Open Source Licenses" in the app shows the same full GPL text. The component list is in `Nuntius/Resources/ThirdPartyLicenses.json`.
