import SwiftUI
import AVFoundation

/// 相機掃描 QR Code（AVFoundation）。沒有相機權限時說明如何到「設定」開啟。
/// Scans a QR code with the camera; explains how to enable access in Settings when it is denied.
struct QRScannerSheet: View {
    var onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        NavigationStack {
            Group {
                switch access {
                case .authorized:
                    if AVCaptureDevice.default(for: .video) == nil { noCamera } else { scanner }
                case .notDetermined:
                    Color.black.ignoresSafeArea()
                default:
                    denied
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("取消", "Cancel")) { dismiss() } } }
        }
        .task {
            guard access == .notDetermined else { return }
            _ = await AVCaptureDevice.requestAccess(for: .video)
            access = AVCaptureDevice.authorizationStatus(for: .video)
        }
    }

    private var scanner: some View {
        ZStack {
            QRScannerView(onCode: onCode).ignoresSafeArea()
            RoundedRectangle(cornerRadius: 24)
                .stroke(.white, lineWidth: 4)
                .frame(width: 260, height: 260)
            VStack {
                Spacer()
                Text(tr("將 QR Code 對準框內", "Point the QR code inside the frame"))
                    .padding().background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 40)
            }
        }
    }

    private var denied: some View {
        ContentUnavailableView {
            Label(tr("無法使用相機", "No Camera Access"), systemImage: "camera.fill")
        } description: {
            Text(tr("設定分機帳號需要用相機掃描 QR Code。請到 iPhone「設定 → Nuntius」開啟「相機」，再回來掃描。", "Setting up your extension requires scanning a QR code with the camera. In iPhone Settings → Nuntius, turn on Camera, then come back and scan."))
        } actions: {
            Button(tr("開啟「設定」", "Open Settings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var noCamera: some View {
        ContentUnavailableView(tr("找不到相機", "No Camera Found"), systemImage: "camera.fill",
                               description: Text(tr("這台裝置沒有可用的相機，無法掃描 QR Code。", "This device has no available camera, so it can’t scan QR codes.")))
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerVC {
        let vc = ScannerVC(); vc.onCode = onCode; return vc
    }
    func updateUIViewController(_ vc: ScannerVC, context: Context) {}

    final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Void)?
        private let session = AVCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?
        private var done = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            view.layer.addSublayer(layer)
            preview = layer
            DispatchQueue.global(qos: .userInitiated).async { [session] in session.startRunning() }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if session.isRunning { session.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard !done, let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
            done = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            session.stopRunning()
            onCode?(code)
        }
    }
}
