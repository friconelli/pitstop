import SwiftUI

struct Pill: View {
    let text: String
    var symbol: String? = nil
    let color: Color

    var body: some View {
        HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol)
            }
            Text(text)
        }
        .font(.caption2)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .overlay(Capsule().strokeBorder(Theme.hairline))
        .foregroundStyle(color == .orange ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
    }
}
