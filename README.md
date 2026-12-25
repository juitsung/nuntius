# Nuntius for iOS

Nuntius is a simple SIP softphone for iPhone. It connects to an Asterisk-based PBX and lets you make and receive calls, see extension status, check voicemail, and send text messages.

This repository contains the public, open-source edition of the iOS app.

## Features

- **Calls**: dial pad, incoming and outgoing calls, with native iPhone call screen (CallKit)
- **Recents**: call history
- **Extension status (BLF)**: see which extensions are idle, ringing, or busy, and tap to call
- **Voicemail**: new / old message count (MWI) and one-tap voicemail access
- **Messages**: chat with other extensions using SIP MESSAGE
- **QR code sign-in**: scan a QR code from your PBX administrator to set up your account
- **NAT / STUN** settings
- **Languages**: Traditional Chinese, Simplified Chinese, English

## Requirements

- iPhone with iOS 17 or later
- Xcode (latest version recommended)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- A SIP account on your PBX (provided as a QR code)

## Build

1. Clone this repository.
2. Build the PJSIP library with the included build script (see [SOURCE.md](SOURCE.md)). The prebuilt library is not included in this repository. You only need to do this once.
   ```
   ./ios/scripts/build-pjsip.sh
   ```
3. Copy the signing example and set your own Apple Developer Team ID:
   ```
   cp ios/Config/Signing.local.xcconfig.example ios/Config/Signing.local.xcconfig
   ```
4. Generate the Xcode project and open it:
   ```
   cd ios
   xcodegen generate
   open RedezPhone.xcodeproj
   ```
5. Select the `RedezPhone` scheme and run it on your iPhone.

More details are in [SOURCE.md](SOURCE.md). For usage notes see [ios/README.md](ios/README.md), and for PBX setup see [shared/docs/REDEZ_LEGACY.md](shared/docs/REDEZ_LEGACY.md) (both in Chinese).

## Account setup

Nuntius signs in by QR code only. Ask your PBX administrator for a provisioning QR code, then open the app and tap **Scan QR Code**. Provisioning links (`redez://provision…`) are also supported.

## License

Copyright (C) 2026 洪易科技股份有限公司 (Hong Yi Technology Co., Ltd.)

This program is free software: you can redistribute it and/or modify it under the terms of the **GNU General Public License, version 2 or (at your option) any later version**. See [LICENSE](LICENSE).

This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.

Nuntius uses [PJSIP](https://www.pjsip.org/) (GPL-2.0-or-later) and other third-party components. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Contributing

Source code: https://github.com/juitsung/nuntius

Bug reports and pull requests are welcome. Please open an issue first for larger changes.
