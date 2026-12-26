import Foundation
import CallKit
import AVFoundation
import UIKit

/// Connects SIP calls to the native iOS call UI (answering from the Lock Screen, Bluetooth headsets, Recents in the Phone app).
///
/// Keeping state in sync: answer, hang up, mute and hold in the app always go out as CallKit actions through CXCallController,
/// and CXProviderDelegate then passes them to the SIP engine. Whether the user acts in the app or on the native call screen,
/// both take the same path, so the two always match.
final class CallKitManager: NSObject, CXProviderDelegate {
    private let provider: CXProvider
    private let controller = CXCallController()
    private unowned let engine: SIPEngine

    init(engine: SIPEngine, includesCallsInRecents: Bool = true) {
        self.engine = engine
        // The app name on the native call screen comes from CFBundleDisplayName (Nuntius)
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.phoneNumber, .generic]
        config.includesCallsInRecents = includesCallsInRecents   // Shows up in the Phone app's Recents, where a tap calls back
        config.iconTemplateImageData = Self.iconTemplatePNG()
        // Ringtone: the app doesn't bundle a custom one, so the iOS default is used
        if Bundle.main.url(forResource: "Ringtone", withExtension: "caf") != nil {
            config.ringtoneSound = "Ringtone.caf"
        }
        provider = CXProvider(configuration: config)
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    /// Shuts down (called when CallKit is turned off or is about to be rebuilt with new settings)
    func invalidate() { provider.invalidate() }

    /// App icon at the bottom left of the native call screen: a monochrome template image (white on transparent) drawn from an SF Symbol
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
        // Digits only (including + * #) are treated as a phone number; anything else (e.g. a SIP URI) as a generic handle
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

    // MARK: Started by the app (in-app button → CallKit action → delegate → SIP engine)
    func startOutgoing(id: UUID, number: String, name: String?) {
        let action = CXStartCallAction(call: id, handle: Self.handle(number))
        action.contactIdentifier = name
        controller.request(CXTransaction(action: action)) { [weak self] err in
            if let err {
                DiagnosticsLog.log("⚠️ CallKit outgoing call failed: \(LogText.describe(err))")
                return
            }
            // Show the other party's name on the native screen and in Recents
            self?.provider.reportCall(with: id, updated: Self.callUpdate(number: number, name: name))
        }
    }

    func answer(id: UUID) {
        controller.request(CXTransaction(action: CXAnswerCallAction(call: id))) { err in
            if let err { DiagnosticsLog.log("⚠️ CallKit answer failed: \(LogText.describe(err))") }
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
            if let err { DiagnosticsLog.log("⚠️ CallKit hold failed: \(LogText.describe(err))") }
        }
    }

    // MARK: Reported by the SIP engine
    func reportIncoming(id: UUID, from number: String, name: String?) {
        provider.reportNewIncomingCall(with: id, update: Self.callUpdate(number: number, name: name)) { err in
            if let err { DiagnosticsLog.log("⚠️ CallKit incoming call report failed: \(LogText.describe(err))") }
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
