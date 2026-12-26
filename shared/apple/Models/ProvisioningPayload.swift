import Foundation

/// QR code registration data format (v1). Two forms are supported:
///
/// 1) URI:
///    nuntius://provision?v=1&user=1001&pass=secret&domain=pbx.example.com&port=5060&transport=udp&name=John%20Smith
///    (legacy redez:// and etxphone:// links use the same format and still work)
///
/// 2) JSON:
///    {"v":1,"user":"1001","pass":"secret","domain":"pbx.example.com","port":5060,"transport":"udp","name":"John Smith"}
///
/// Optional fields: auth (authentication username), proxy (outbound proxy), name, port, transport,
///          stun (STUN server; enabled if present, e.g. stun.l.google.com:19302), ice (1/0),
///          blf (extension status list: in a URI, `blf=196,198` or `blf=196:Reception,198:Warehouse`;
///               in JSON, a string, `["196","198"]`, `[196,198]` or `[{"number":"196","label":"Reception"}]`),
///          pickup (directed pickup prefix, `**` by default), gpickup (group pickup code, `*8` by default),
///          vm (voicemail number, `*97` by default)
struct ProvisioningPayload: Codable, Equatable {
    var v: Int = 1
    var user: String
    var pass: String
    var domain: String
    var port: Int?
    var transport: String?
    var name: String?
    var auth: String?
    var proxy: String?
    var stun: String?
    var ice: Bool?
    var blf: BLFList?
    var pickup: String?
    var gpickup: String?
    var vm: String?

    enum ParseError: LocalizedError, Equatable {
        case unrecognized, missingField(String), unsupportedVersion(Int)
        var errorDescription: String? {
            switch self {
            case .unrecognized: return tr("無法辨識的 QR Code", "Unrecognized QR code")
            case .missingField(let f): return tr("QR Code 缺少欄位：\(f)", "QR code is missing field: \(f)")
            case .unsupportedVersion(let v): return tr("不支援的版本：\(v)", "Unsupported version: \(v)")
            }
        }
    }

    /// Provisioning link schemes: nuntius:// is primary; redez:// and etxphone:// cover older links and printed QR codes and must keep working.
    static let scheme = "nuntius"
    static let legacySchemes: Set<String> = ["redez", "etxphone"]
    static let acceptedSchemes: Set<String> = legacySchemes.union([scheme])

    static func parse(_ raw: String) throws -> ProvisioningPayload {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload: ProvisioningPayload
        if text.hasPrefix("{") {
            guard let data = text.data(using: .utf8) else { throw ParseError.unrecognized }
            do { payload = try JSONDecoder().decode(ProvisioningPayload.self, from: data) }
            catch DecodingError.keyNotFound(let key, _) { throw ParseError.missingField(key.stringValue) }
            catch { throw ParseError.unrecognized }
        } else if let comps = URLComponents(string: text),
                  let scheme = comps.scheme?.lowercased(), acceptedSchemes.contains(scheme) {
            var q: [String: String] = [:]
            comps.queryItems?.forEach { q[$0.name] = $0.value }
            func req(_ k: String) throws -> String {
                guard let v = q[k], !v.isEmpty else { throw ParseError.missingField(k) }
                return v
            }
            payload = ProvisioningPayload(
                v: Int(q["v"] ?? "1") ?? 1,
                user: try req("user"), pass: try req("pass"), domain: try req("domain"),
                port: q["port"].flatMap(Int.init), transport: q["transport"],
                name: q["name"], auth: q["auth"], proxy: q["proxy"],
                stun: q["stun"], ice: q["ice"].map { ["1", "true", "yes"].contains($0.lowercased()) },
                blf: q["blf"].map { BLFList(entries: BLFEntry.parseList($0)) },
                pickup: q["pickup"], gpickup: q["gpickup"], vm: q["vm"])
        } else {
            throw ParseError.unrecognized
        }
        guard payload.v == 1 else { throw ParseError.unsupportedVersion(payload.v) }
        return payload
    }

    func makeAccount() -> SIPAccount {
        let t = SIPTransport(rawValue: (transport ?? "udp").lowercased()) ?? .udp
        var acc = SIPAccount(displayName: name ?? user, username: user, authUsername: auth,
                             domain: domain, port: port ?? t.defaultPort, transport: t, proxy: proxy)
        if stun != nil || ice != nil {
            var n = NATSettings.default
            if let stun, !stun.isEmpty { n.stunEnabled = true; n.stunServer = stun }
            if let ice { n.iceEnabled = ice }
            acc.nat = n
        }
        if let blf { acc.blfEntries = blf.entries }
        if pickup != nil || gpickup != nil {
            var ps = PickupSettings.default
            if let pickup { ps.directedPrefix = pickup }
            if let gpickup { ps.groupCode = gpickup }
            acc.pickup = ps
        }
        if let vm, !vm.trimmingCharacters(in: .whitespaces).isEmpty {
            acc.voicemail = VoicemailSettings(number: vm.trimmingCharacters(in: .whitespaces))
        }
        return acc
    }
}

/// BLF list in a QR code: accepts a comma-separated string, an array of strings/numbers, or an array of {number,label} objects.
struct BLFList: Codable, Equatable {
    var entries: [BLFEntry]

    init(entries: [BLFEntry]) { self.entries = BLFEntry.dedupe(entries) }

    private struct Item: Decodable {
        var number: String
        var label: String?
        enum CodingKeys: String, CodingKey { case number, label, name, ext }
        init(from decoder: Decoder) throws {
            if let c = try? decoder.singleValueContainer() {
                if let s = try? c.decode(String.self) { number = s; return }
                if let i = try? c.decode(Int.self) { number = String(i); return }
            }
            let k = try decoder.container(keyedBy: CodingKeys.self)
            if let s = try? k.decode(String.self, forKey: .number) { number = s }
            else if let i = try? k.decode(Int.self, forKey: .number) { number = String(i) }
            else if let s = try? k.decode(String.self, forKey: .ext) { number = s }
            else { number = String(try k.decode(Int.self, forKey: .ext)) }
            label = (try? k.decodeIfPresent(String.self, forKey: .label))
                ?? (try? k.decodeIfPresent(String.self, forKey: .name)) ?? nil
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            self.init(entries: BLFEntry.parseList(s))
        } else {
            let items = try c.decode([Item].self)
            self.init(entries: items.compactMap { item in
                let n = item.number.trimmingCharacters(in: .whitespaces)
                return n.isEmpty ? nil : BLFEntry(number: n, label: item.label)
            })
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(entries)
    }
}
