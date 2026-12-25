import Foundation
import CallKit
import AVFoundation
import UIKit

/// 把 SIP 通話接到 iOS 原生通話介面（鎖定畫面接聽、藍牙耳機、電話 App 的「最近通話」）。
///
/// 狀態同步原則：App 內的接聽／掛斷／靜音／保留一律透過 CXCallController 送出 CallKit 動作，
/// 再由 CXProviderDelegate 實際交給 SIP 引擎；這樣不論在 App 內或原生通話畫面操作，
/// 兩邊都走同一條路徑，畫面永遠一致。
final class CallKitManager: NSObject, CXProviderDelegate {
    private let provider: CXProvider
    private let controller = CXCallController()
    private unowned let engine: SIPEngine

    init(engine: SIPEngine, includesCallsInRecents: Bool = true) {
        self.engine = engine
        // 原生通話畫面顯示的 App 名稱取自 CFBundleDisplayName（Nuntius）
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.phoneNumber, .generic]
        config.includesCallsInRecents = includesCallsInRecents   // 出現在電話 App 的「最近通話」，可點一下回撥
        config.iconTemplateImageData = Self.iconTemplatePNG()
        // 鈴聲：App 內沒有附自訂鈴聲檔，使用 iOS 預設鈴聲
        if Bundle.main.url(forResource: "Ringtone", withExtension: "caf") != nil {
            config.ringtoneSound = "Ringtone.caf"
        }
        provider = CXProvider(configuration: config)
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    /// 停用（關閉 CallKit 或要以新設定重建時呼叫）
    func invalidate() { provider.invalidate() }

    /// 原生通話畫面左下角的 App 圖示：單色（白色、透明背景）樣板圖，以 SF Symbol 繪製
    static func iconTemplatePNG() -> Data? {
        let size = CGSize(width: 40, height: 40)
        let symbol = UIImage(systemName: "e.circle.fill",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .semibold))
        guard let symbol else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let tinted = symbol.withTintColor(.white, renderingMode: .alwaysOriginal)
            let s = tinted.size
            tinted.draw(in: CGRect(x: (size.width - s.width) / 2, y: (size.height - s.height) / 2,
                                   width: s.width, height: s.height))
        }
        return image.pngData()
    }

    private static func handle(_ number: String) -> CXHandle {
        // 純數字（含 + * #）視為電話號碼，其他（例如 SIP URI）視為一般代號
        let isPhone = !number.isEmpty && number.allSatisfy { $0.isNumber || "+*#".contains($0) }
        return CXHandle(type: isPhone ? .phoneNumber : .generic, value: number)
    }

    private static func callUpdate(number: String, name: String?) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = handle(number)
        update.localizedCallerName = name
        update.hasVideo = false
        update.supportsHolding = true
        update.supportsDTMF = true
        update.supportsGrouping = false
        update.supportsUngrouping = false
        return update
    }

    // MARK: 由 App 發起（App 內按鈕 → CallKit 動作 → delegate → SIP 引擎）
    func startOutgoing(id: UUID, number: String, name: String?) {
        let action = CXStartCallAction(call: id, handle: Self.handle(number))
        action.contactIdentifier = name
        controller.request(CXTransaction(action: action)) { [weak self] err in
            if let err {
                DiagnosticsLog.log("⚠️ CallKit 撥出失敗：\(err.localizedDescription)")
                return
            }
            // 原生畫面與「最近通話」顯示對方名稱
            self?.provider.reportCall(with: id, updated: Self.callUpdate(number: number, name: name))
        }
    }

    func answer(id: UUID) {
        controller.request(CXTransaction(action: CXAnswerCallAction(call: id))) { err in
            if let err { DiagnosticsLog.log("⚠️ CallKit 接聽失敗：\(err.localizedDescription)") }
        }
    }

    func end(id: UUID) {
        controller.request(CXTransaction(action: CXEndCallAction(call: id))) { _ in }
    }

    func setMuted(id: UUID, _ muted: Bool) {
        controller.request(CXTransaction(action: CXSetMutedCallAction(call: id, muted: muted))) { _ in }
    }

    func setHeld(id: UUID, _ held: Bool) {
        controller.request(CXTransaction(action: CXSetHeldCallAction(call: id, onHold: held))) { err in
            if let err { DiagnosticsLog.log("⚠️ CallKit 保留失敗：\(err.localizedDescription)") }
        }
    }

    // MARK: 由 SIP 引擎回報
    func reportIncoming(id: UUID, from number: String, name: String?) {
        provider.reportNewIncomingCall(with: id, update: Self.callUpdate(number: number, name: name)) { err in
            if let err { DiagnosticsLog.log("⚠️ CallKit 來電回報失敗：\(err.localizedDescription)") }
        }
    }

    func reportConnected(id: UUID) { provider.reportOutgoingCall(with: id, connectedAt: Date()) }

    func reportEnded(id: UUID, failed: Bool) {
        provider.reportCall(with: id, endedAt: Date(), reason: failed ? .failed : .remoteEnded)
    }

    // MARK: CXProviderDelegate
    func providerDidReset(_ provider: CXProvider) {}

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: Date())
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        do { try engine.answer(action.callUUID); action.fulfill() } catch { action.fail() }
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        try? engine.hangup(action.callUUID)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        engine.setMuted(action.isMuted, call: action.callUUID)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        do { try engine.setHeld(action.isOnHold, call: action.callUUID); action.fulfill() } catch { action.fail() }
    }

    func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        action.digits.forEach { engine.sendDTMF($0, call: action.callUUID) }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        engine.audioSessionActivated(true)
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        engine.audioSessionActivated(false)
    }
}
