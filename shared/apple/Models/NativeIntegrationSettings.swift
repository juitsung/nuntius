import Foundation

/// Switches under More → iPhone Integration. Each one has its own UserDefaults key;
/// older versions don't have these keys, and a missing key always means on (backward compatible).
struct NativeIntegrationSettings: Equatable {
    /// Use the iPhone call screen (CallKit)
    var callKitEnabled = true
    /// Show calls in the Phone app's Recents (requires CallKit)
    var showInRecents = true
    /// Show contact names for incoming calls and call history (iOS Contacts)
    var contactNames = true

    enum Key {
        static let callKit = "redez.native.callKit"
        static let recents = "redez.native.recents"
        static let contacts = "redez.native.contactNames"
    }

    /// Whether calls are actually added to call history: with CallKit off they never appear in the Phone app
    var effectiveShowInRecents: Bool { callKitEnabled && showInRecents }

    static func load(from defaults: UserDefaults = .standard) -> NativeIntegrationSettings {
        func flag(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
        return NativeIntegrationSettings(callKitEnabled: flag(Key.callKit),
                                         showInRecents: flag(Key.recents),
                                         contactNames: flag(Key.contacts))
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(callKitEnabled, forKey: Key.callKit)
        defaults.set(showInRecents, forKey: Key.recents)
        defaults.set(contactNames, forKey: Key.contacts)
    }

    /// For the diagnostics log: lists the settings that differ from old
    func changes(from old: NativeIntegrationSettings) -> [String] {
        var out: [String] = []
        func add(_ name: String, _ a: Bool, _ b: Bool) { if a != b { out.append("\(name)=\(b ? "on" : "off")") } }
        add("nativeCallScreen", old.callKitEnabled, callKitEnabled)
        add("showInRecents", old.showInRecents, showInRecents)
        add("contactNames", old.contactNames, contactNames)
        return out
    }
}
