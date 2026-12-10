import AppKit
import Photos
import SwiftUI

/// Miniatura caricata quando la cella compare; le ultime restano in una cache piccola.
struct PhotoThumbnail: View {
    let asset: PHAsset?
    var side: CGFloat = 240
    var contentMode: ContentMode = .fill

    @State private var image: NSImage?
    @State private var failed = false

    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 600
        return cache
    }()

    private var key: NSString { "\(asset?.localIdentifier ?? "")-\(Int(side))" as NSString }

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if failed {
                Image(systemName: "photo")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(.tertiary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: key) {
            if let cached = Self.cache.object(forKey: key) {
                image = cached
                return
            }
            guard let asset, let thumb = await PhotoThumbnails.load(asset, side: side, timeout: 60) else {
                failed = !Task.isCancelled
                return
            }
            let loaded = NSImage(cgImage: thumb.image, size: .zero)
            if !thumb.degraded { Self.cache.setObject(loaded, forKey: key) }
            image = loaded
        }
    }
}

/// Casella della griglia: clic per selezionare, lente o menu contestuale per l'anteprima;
/// con `reveal`, ⌘-clic mostra il file nel Finder.
struct PhotoTile: View {
    let item: PhotoItem
    let asset: PHAsset?
    let isSelected: Bool
    var caption: String?
    var keep = false
    let toggle: () -> Void
    let preview: () -> Void
    var reveal: (() -> Void)?

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.primary.opacity(0.05)
                .aspectRatio(1, contentMode: .fit)
                .overlay { PhotoThumbnail(asset: asset) }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isSelected ? Theme.accent : Theme.hairline, lineWidth: isSelected ? 2.5 : 1)
                }
                .overlay(alignment: .topLeading) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18))
                        .foregroundStyle(isSelected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.white))
                        .background(Circle().fill(isSelected ? Color.white : Color.black.opacity(0.25)).padding(2))
                        .shadow(color: .black.opacity(0.3), radius: 2)
                        .padding(6)
                        .opacity(isSelected || hovering ? 1 : 0.7)
                }
                .overlay(alignment: .topTrailing) { badges.padding(6) }
                .overlay(alignment: .bottomTrailing) {
                    if hovering {
                        Button(action: preview) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(6)
                                .background(Circle().fill(Color.black.opacity(0.55)))
                        }
                        .buttonStyle(.plain)
                        .padding(6)
                        .help("Anteprima")
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if keep && !isSelected {
                        Text("da tenere")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.green.opacity(0.85)))
                            .padding(6)
                    }
                }

            if let caption {
                Text(caption)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let reveal, NSEvent.modifierFlags.contains(.command) { reveal() } else { toggle() }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button(isSelected ? "Deseleziona" : "Seleziona", action: toggle)
            Button("Anteprima", action: preview)
            if let reveal { Button("Mostra nel Finder", action: reveal) }
            Divider()
            Button("Apri Foto") { PhotoLibraryStore.openPhotosApp() }
        }
    }

    private var badges: some View {
        HStack(spacing: 4) {
            if item.isFavorite { badge("heart.fill") }
            if item.cloudOnly == true { badge("icloud") }
            if item.isVideo { badge("video.fill", text: formatDuration(item.duration)) }
        }
    }

    private func badge(_ symbol: String, text: String? = nil) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
            if let text { Text(text).monospacedDigit() }
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.black.opacity(0.5)))
    }
}

func formatDuration(_ seconds: TimeInterval) -> String {
    let s = Int(seconds.rounded())
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// Anteprima grande, con i dettagli che servono per decidere.
struct PhotoPreview: View {
    @ObservedObject var store: PhotoLibraryStore
    let item: PhotoItem
    @Environment(\.dismiss) private var dismiss

    private var isSelected: Bool { store.selection.contains(item.id) }

    var body: some View {
        VStack(spacing: 14) {
            PhotoThumbnail(asset: store.assets[item.id], side: 1400, contentMode: .fit)
                .frame(minWidth: 620, idealWidth: 760, minHeight: 440, idealHeight: 560)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(details).font(.callout)
                    Text(location).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Apri Foto") { PhotoLibraryStore.openPhotosApp() }
                Button(isSelected ? "Deseleziona" : "Seleziona") { store.toggle(item.id) }
                    .buttonStyle(PitButton(isSelected ? .normal : .primary))
                Button("Chiudi") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .buttonStyle(PitButton())
    }

    private var details: String {
        var parts: [String] = []
        if let date = item.created { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        parts.append("\(item.width) × \(item.height)")
        if item.bytes > 0 { parts.append(formatBytes(item.bytes)) }
        if item.isVideo { parts.append(formatDuration(item.duration)) }
        return parts.joined(separator: " · ")
    }

    private var location: String {
        var parts: [String] = []
        switch item.cloudOnly {
        case true?: parts.append("Originale solo su iCloud")
        case false?: parts.append("Originale su questo Mac")
        case nil: break
        }
        if item.isFavorite { parts.append("Preferita") }
        if item.isScreenshot { parts.append("Screenshot") }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}
