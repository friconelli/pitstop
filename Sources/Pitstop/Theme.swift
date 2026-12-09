import AppKit
import SwiftUI

enum Theme {
    // Stile neutro: grigi del sistema, bordi sottili, un solo colore di primo piano.
    /// L'unico colore dell'app: indaco, più luminoso in modalità scura.
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.47, green: 0.54, blue: 1.0, alpha: 1)
            : NSColor(srgbRed: 0.37, green: 0.42, blue: 0.82, alpha: 1)
    })
    static let accentDeep = accent
    static let tint = accent
    static let ink = Color.primary
    static let night = Color.secondary
    static let blue = Color.secondary
    static let violet = Color.secondary
    static let plum = Color.secondary
    static let indigo = Color.secondary
    static let orchid = Color.secondary
    static let slate = Color.secondary
    static let mauve = Color.secondary
    private static let flat = LinearGradient(colors: [Color.primary.opacity(0.06)], startPoint: .top, endPoint: .bottom)
    static let brandGradient = flat
    static let heroGradient = flat
    static let aiGradient = flat
    static let cardBackground = Color.primary.opacity(0.03)
    static let hairline = Color.primary.opacity(0.09)
    static let cardRadius: CGFloat = 10
}

extension SafetyLevel {
    var color: Color {
        switch self {
        case .safe: return .green
        case .caution: return .orange
        case .info: return .gray
        }
    }

    var symbol: String {
        switch self {
        case .safe: return "checkmark.shield.fill"
        case .caution: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }
}

extension CleanCategory {
    var symbol: String {
        switch id {
        case "caches": return "internaldrive"
        case "logs": return "doc.text"
        case "claude-scratch": return "sparkles"
        case "claude-edit-backups": return "clock.arrow.circlepath"
        case "claude-temp": return "wind"
        case "codex-temp": return "terminal"
        case "codex-images": return "photo.on.rectangle"
        case "ai-backup-files": return "doc.badge.clock"
        case "browser-history": return "clock"
        case "browser-cookies": return "lock.shield"
        case "mail-downloads": return "envelope"
        case "xcode-derived": return "hammer"
        case "xcode-archives": return "archivebox"
        case "sim-caches": return "iphone"
        case "sim-devices": return "iphone.gen3"
        case "npm", "yarn", "pnpm": return "shippingbox"
        case "homebrew": return "mug"
        case "cocoapods": return "leaf"
        default: return "folder"
        }
    }

    var tint: Color {
        switch id {
        case "caches": return Theme.accentDeep
        case "logs": return Theme.slate
        case "claude-scratch": return Theme.orchid
        case "claude-edit-backups": return Theme.plum
        case "claude-temp": return Theme.mauve
        case "codex-temp": return Theme.indigo
        case "codex-images": return Theme.night
        case "ai-backup-files": return Theme.slate
        case "browser-history", "browser-cookies": return Theme.indigo
        case "mail-downloads": return Theme.mauve
        case "xcode-derived", "xcode-archives": return Theme.night
        case "sim-caches", "sim-devices": return Theme.indigo
        case "npm": return Theme.plum
        case "yarn": return Theme.orchid
        case "pnpm": return Theme.mauve
        case "homebrew": return Theme.slate
        case "cocoapods": return Theme.accentDeep
        default: return Theme.tint
        }
    }
}

// MARK: - Building blocks

/// Icona monocromatica, senza riquadro.
struct IconTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 36

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.6, weight: .regular))
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
    }
}

struct SafetyBadge: View {
    let safety: SafetyLevel

    var body: some View {
        Label(safety.rawValue, systemImage: safety.symbol)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(Theme.hairline))
            .foregroundStyle(safety.color)
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 16
    var highlighted = false
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .fill(Theme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(highlighted ? Color.primary.opacity(0.22) : Theme.hairline)
            )
    }
}

/// Header shared by detail pages: icon tile, title, badge and explanation.
struct PageHeader<Accessory: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    var safety: SafetyLevel? = nil
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            IconTile(symbol: symbol, tint: tint, size: 48)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                    if let safety {
                        SafetyBadge(safety: safety)
                    }
                }
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            accessory
        }
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    var message: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
            if let message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

struct SelectionCheckbox: View {
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 18))
                .foregroundStyle(isOn ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Color.secondary.opacity(0.6)))
        }
        .buttonStyle(.plain)
    }
}

/// Floating bottom bar for the destructive "move to Trash" action.
struct ActionBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let bar = HStack(spacing: 12) { content }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

        bar
            .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline))
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }
}

extension View {
    /// Prominent button style: Liquid Glass on macOS 26, bordered prominent before.
}

// MARK: - Disk usage

struct DiskUsage {
    let total: Int64
    let available: Int64
    var used: Int64 { total - available }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }

    static func current() -> DiskUsage? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
        ]),
            let total = values.volumeTotalCapacity,
            let available = values.volumeAvailableCapacityForImportantUsage
        else { return nil }
        return DiskUsage(total: Int64(total), available: available)
    }
}

let relativeDateFormatter: RelativeDateTimeFormatter = {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    return formatter
}()
