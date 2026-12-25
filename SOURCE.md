# 原始碼與建置方式 / Source code and building

Nuntius 公開版是 iPhone 用的 SIP 網路電話。
The public edition of Nuntius is a SIP softphone for iPhone.

Copyright (C) 2026 洪易科技股份有限公司

本程式是自由軟體，以 GNU GPL 第 2 版或（依您的選擇）任何更新版本授權，不提供任何擔保。全文見 [LICENSE](LICENSE)，第三方元件見 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
This program is free software, licensed under the GNU GPL version 2 or (at your option) any later version, WITHOUT ANY WARRANTY. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## 取得原始碼 / Getting the source

- 網址 URL：`https://example.com/TODO/nuntius`（TODO：公開後更新 / update once published）
- 每個發布版本都有對應的標籤，例如 `ios-v0.1.0` / Every release has a matching tag, e.g. `ios-v0.1.0`
- PJSIP 2.17 的原始碼由建置腳本下載，上游未經修改：<https://github.com/pjsip/pjproject/tree/2.17>
  The build script downloads the unmodified PJSIP 2.17 source from upstream.

## 建置 / Building

需求 Requirements：Mac、Xcode（含 iOS SDK / with the iOS SDK）、[XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

```bash
cd ios
cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig
./scripts/build-pjsip.sh
xcodegen generate
open RedezPhone.xcodeproj
```

1. 在 `Signing.local.xcconfig` 填入您自己的 Team ID 與 bundle ID。只用模擬器時不必修改。
   Put your own Team ID and bundle ID in `Signing.local.xcconfig`. No changes are needed for the simulator.
2. `build-pjsip.sh` 下載並編譯 PJSIP，產生 `ios/Vendor/pjsip.xcframework`；只需執行一次。
   `build-pjsip.sh` downloads and compiles PJSIP into `ios/Vendor/pjsip.xcframework`; run it once.
3. 選擇 scheme「RedezPhone」後執行。/ Choose the `RedezPhone` scheme and run.

不簽章、只確認能否編譯 / Compile check without signing:

```bash
xcodebuild build -project RedezPhone.xcodeproj -scheme RedezPhone -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```
