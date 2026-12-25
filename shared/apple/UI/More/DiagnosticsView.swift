import SwiftUI
import UIKit

/// 更多 → 診斷記錄：顯示背景待機、註冊、網路與 App 啟動的記錄，可複製或分享給技術人員。
struct DiagnosticsView: View {
    @State private var text = ""
    @State private var loaded = false
    @State private var copied = false
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(tr("記錄會自動保留最近約 512 KB", "The most recent ~512 KB of log is kept")).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button(role: .destructive) { confirmClear = true } label: {
                    Label(tr("清除記錄", "Clear Log"), systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .controlSize(.small)
                .disabled(text.isEmpty)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    Text(text.isEmpty ? (loaded ? tr("目前沒有記錄。", "No log entries yet.") : tr("讀取中…", "Loading…")) : displayText)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    Color.clear.frame(height: 1).id("bottom")
                }
                .onChange(of: text) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .navigationTitle(tr("診斷記錄", "Diagnostics Log"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { reload() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel(tr("重新整理", "Refresh"))
                Button {
                    UIPasteboard.general.string = text
                    copied = true
                } label: { Image(systemName: "doc.on.doc") }
                    .accessibilityLabel(tr("複製", "Copy"))
                    .disabled(text.isEmpty)
                ShareLink(item: text, subject: Text(tr("Nuntius 診斷記錄", "Nuntius Diagnostics Log")),
                          preview: SharePreview(tr("Nuntius 診斷記錄", "Nuntius Diagnostics Log"))) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel(tr("分享", "Share"))
                .disabled(text.isEmpty)
                // 清除記錄（放在上方工具列；下方工具列會被分頁列遮住看不到）
                Button(role: .destructive) { confirmClear = true } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel(tr("清除記錄", "Clear Log"))
                .disabled(text.isEmpty)
            }
        }
        .alert(tr("已複製到剪貼簿", "Copied to clipboard"), isPresented: $copied) { Button(tr("好", "OK")) {} }
        .confirmationDialog(tr("確定要清除所有診斷記錄？", "Clear the entire diagnostics log?"), isPresented: $confirmClear, titleVisibility: .visible) {
            Button(tr("清除", "Clear"), role: .destructive) {
                DiagnosticsLog.shared.clear {
                    DiagnosticsLog.log("診斷記錄已由使用者清除")
                    reload()
                }
            }
        }
        .onAppear { reload() }
    }

    /// 畫面只顯示最後 1500 行（避免超長文字拖慢畫面）；複製與分享仍是完整內容
    private var displayText: String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 1500 else { return text }
        return tr("（僅顯示最後 1500 行，分享/複製為完整記錄）\n", "(Showing the last 1500 lines; share/copy includes the full log)\n") + lines.suffix(1500).joined(separator: "\n")
    }

    private func reload() {
        DiagnosticsLog.shared.readAll { content in
            text = content
            loaded = true
        }
    }
}
