import SwiftUI

/// Pulsanti di Pitstop: font di sistema, angoli morbidi, testo sempre bianco sui fondi colorati.
struct PitButton: ButtonStyle {
    enum Kind { case primary, normal, danger }
    var kind: Kind = .normal

    init(_ kind: Kind = .normal) { self.kind = kind }

    func makeBody(configuration: Configuration) -> some View {
        PitButtonBody(configuration: configuration, kind: kind)
    }

    private struct PitButtonBody: View {
        let configuration: Configuration
        let kind: Kind
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var size
        @State private var hovering = false

        private var metrics: (h: CGFloat, v: CGFloat, font: Font, radius: CGFloat) {
            switch size {
            case .mini, .small: return (8, 3, .system(size: 11, weight: .medium), 6)
            case .large, .extraLarge: return (14, 7, .system(size: 13, weight: .semibold), 8)
            default: return (11, 5, .system(size: 13, weight: .medium), 7)
            }
        }

        private var fill: Color {
            let pressed = configuration.isPressed
            // Disattivato: grigio pieno e testo secondario, leggibile senza sembrare cliccabile.
            if !enabled { return Color.primary.opacity(0.06) }
            switch kind {
            case .primary: return Theme.accent.opacity(pressed ? 0.8 : hovering ? 0.92 : 1)
            case .danger: return Color.red.opacity(pressed ? 0.75 : hovering ? 0.88 : 0.95)
            case .normal: return Color.primary.opacity(pressed ? 0.12 : hovering ? 0.08 : 0.04)
            }
        }

        var body: some View {
            let m = metrics
            configuration.label
                .font(m.font)
                .lineLimit(1)
                .foregroundStyle(!enabled ? AnyShapeStyle(Color.secondary) : kind == .normal ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Color.white))
                .padding(.horizontal, m.h)
                .padding(.vertical, m.v)
                .background(fill, in: RoundedRectangle(cornerRadius: m.radius, style: .continuous))
                .overlay {
                    if kind == .normal || !enabled {
                        RoundedRectangle(cornerRadius: m.radius, style: .continuous).strokeBorder(Color.primary.opacity(0.12))
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: m.radius, style: .continuous))
                                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// Icone della barra in alto: niente riquadro, solo un fondo leggero al passaggio del mouse.
struct ToolbarIcon: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ToolbarIconBody(configuration: configuration)
    }

    private struct ToolbarIconBody: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? Color.primary : Color.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.07 : 0),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.4)
                .onHover { hovering = $0 }
        }
    }
}
