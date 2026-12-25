import SwiftUI

/// 第一次開啟：只提供「掃描 QR Code」設定帳號。
/// First launch: scanning a QR code is the only way to set up an account.
struct WelcomeView: View {
    @EnvironmentObject var phone: PhoneController
    @State private var showScanner = false
    @State private var scanError: String?

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            Image(systemName: "phone.circle.fill")
                .font(.system(size: 96)).foregroundStyle(.green)
            Text("Nuntius").font(.largeTitle.bold())
            Text(tr("掃描 PBX 提供的 QR Code，即可自動完成分機註冊。", "Scan the QR code from your PBX to register your extension automatically."))
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Spacer()
            Button { scanError = nil; showScanner = true } label: {
                Label(tr("掃描 QR Code", "Scan QR Code"), systemImage: "qrcode.viewfinder")
                    .font(.title3.bold()).frame(maxWidth: .infinity).padding()
            }
            .buttonStyle(.borderedProminent).tint(.green)

            // 語言切換 / Language switch, available on first launch
            LanguageToggleButton()
            if let scanError { Text(scanError).foregroundStyle(.red).font(.footnote) }
        }
        .padding(32)
        .sheet(isPresented: $showScanner) {
            QRScannerSheet { code in
                showScanner = false
                do { phone.apply(try ProvisioningPayload.parse(code)) }
                catch { scanError = error.localizedDescription }
            }
        }
    }
}
