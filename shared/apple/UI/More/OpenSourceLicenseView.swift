import SwiftUI

/// 開源授權資訊：原始碼網址、GPL 全文與第三方元件清單。
/// Open source information: source code URL, full GPL text and the third-party component list.
enum OpenSourceInfo {
    /// 著作權聲明（與 SOURCE.md、THIRD_PARTY_NOTICES.md 相同）/ Copyright notice (same as SOURCE.md and THIRD_PARTY_NOTICES.md)
    static let copyright = "Copyright (C) 2026 洪易科技股份有限公司"

    /// TODO: 公開專案後，換成真正的原始碼網址（只需改這裡）
    /// TODO: replace with the real source code URL once the project is published (only change it here)
    static let sourceCodeURL = URL(string: "https://example.com/TODO/nuntius")!

    /// 是否仍是暫用網址（畫面會顯示提醒）/ Still the placeholder? (the screen shows a reminder)
    static var isPlaceholderURL: Bool { sourceCodeURL.host == "example.com" }

    /// 一個第三方元件（欄位對應 ThirdPartyLicenses.json）/ One third-party component (mirrors ThirdPartyLicenses.json)
    struct Component: Decodable, Identifiable, Equatable {
        let name: String
        let version: String
        let license: String
        let url: String
        let notice: String
        var id: String { name }
    }

    /// GPL-2.0 全文（專案根目錄的 LICENSE）/ Full GPL-2.0 text (LICENSE in the repo root)
    static func gplText(in bundle: Bundle = .main) -> String? {
        guard let url = bundle.url(forResource: "LICENSE", withExtension: nil) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// App 內含的第三方元件；沒有打包資源時為空 / Bundled third-party components; empty if the resource is missing
    static func components(in bundle: Bundle = .main) -> [Component] {
        guard let url = bundle.url(forResource: "ThirdPartyLicenses", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Component].self, from: data)) ?? []
    }

    /// 例如「0.1.0 (1)」/ e.g. "0.1.0 (1)"
    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    static var statement: String {
        tr("本 App 以 GNU GPL 第 2 版或更新版本授權，您可以依該授權條款使用、修改及再散布。本 App 不提供任何擔保，詳見授權全文。",
           "This app is licensed under the GNU GPL, version 2 or later. You may use, modify and redistribute it under those terms. It comes with ABSOLUTELY NO WARRANTY; see the full license text.")
    }
}

/// 更多 → 關於 → 開源授權 / More → About → Open Source Licenses
struct OpenSourceLicenseView: View {
    private let components = OpenSourceInfo.components()

    var body: some View {
        List {
            Section {
                LabeledContent("Nuntius", value: OpenSourceInfo.appVersion)
                Text(verbatim: OpenSourceInfo.copyright).font(.subheadline)
                Text(OpenSourceInfo.statement).font(.subheadline)
                NavigationLink { LicenseTextView(title: "GNU GPL v2", text: OpenSourceInfo.gplText()) } label: {
                    Label(tr("GPL 授權全文", "Full GPL Text"), systemImage: "doc.text")
                }
            }

            Section {
                Link(destination: OpenSourceInfo.sourceCodeURL) {
                    Label(tr("取得原始碼", "Get the Source Code"), systemImage: "chevron.left.forwardslash.chevron.right")
                }
            } header: { Text(tr("原始碼", "Source Code")) } footer: {
                if OpenSourceInfo.isPlaceholderURL {
                    Text(tr("原始碼網址尚未設定。", "The source code URL has not been set yet."))
                }
            }

            Section {
                ForEach(components) { c in
                    NavigationLink { LicenseTextView(title: c.name, text: c.notice, url: URL(string: c.url)) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.name)
                            Text("\(c.version) · \(c.license)").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { Text(tr("第三方元件", "Third-Party Components")) }
        }
        .navigationTitle(tr("開源授權", "Open Source Licenses"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 可捲動的授權全文（授權條文維持原文，不翻譯）/ Scrollable license text (kept in its original language)
struct LicenseTextView: View {
    let title: String
    let text: String?
    var url: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let url { Link(url.absoluteString, destination: url).font(.footnote) }
                Text(text ?? tr("找不到授權文字檔。", "The license text is missing."))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
