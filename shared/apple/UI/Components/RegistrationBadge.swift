import SwiftUI

struct RegistrationBadge: View {
    let state: RegistrationState

    private var color: Color {
        switch state {
        case .ok: return .green
        case .progress: return .orange
        case .failed: return .red
        default: return .gray
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(state.label).font(.footnote).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(color.opacity(0.12), in: Capsule())
    }
}
