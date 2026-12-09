import SwiftUI

struct OverviewView: View {
    @ObservedObject var store: CleanupStore
    @Binding var selection: SidebarSelection?

    @State private var disk = DiskUsage.current()
    @State private var showSmartClean = false

    private var cleanup: [CleanCategory] { store.categories(in: .cleanup) }
    private var aiCategories: [CleanCategory] { sorted(store.categories(in: .ai)) }
    private var privacyCategories: [CleanCategory] { sorted(store.categories(in: .privacy)) }
    private var safeCategories: [CleanCategory] { sorted(cleanup.filter { $0.safety == .safe }) }
    private var cautionCategories: [CleanCategory] { sorted(cleanup.filter { $0.safety == .caution }) }

    private var safeTotal: Int64 {
        store.categories.filter { $0.safety == .safe }.reduce(0) { $0 + store.sizeFor($1) }
    }

    private var cautionTotal: Int64 {
        store.categories.filter { $0.safety == .caution }.reduce(0) { $0 + store.sizeFor($1) }
    }

    private var aiTotal: Int64 {
        aiCategories.reduce(0) { $0 + store.sizeFor($1) }
    }

    private var isScanning: Bool { !store.scanningCategoryIDs.isEmpty }

    private let columns = [GridItem(.adaptive(minimum: 220), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                hero

                aiBanner
                section("Creati dall'AI", subtitle: "Temporanei e backup di Claude Code e Codex", categories: aiCategories)
                section("Privacy", subtitle: "Cronologia, cookie e allegati: chiudi prima i browser", categories: privacyCategories)
                section("Sicuri da eliminare", subtitle: "Vengono rigenerati automaticamente", categories: safeCategories)
                section("Da valutare", subtitle: "Controlla il contenuto prima di eliminare", categories: cautionCategories)

                VStack(alignment: .leading, spacing: 12) {
                    sectionTitle("Strumenti", subtitle: "Analisi su richiesta")
                    LazyVGrid(columns: columns, spacing: 14) {
                        toolCard(
                            title: "Mappa dello spazio",
                            detail: "Vedi a blocchi cosa occupa più spazio ed entra nelle cartelle",
                            symbol: "square.grid.3x3.fill",
                            tint: Theme.indigo,
                            target: .diskMap
                        )
                        toolCard(
                            title: "App e resti",
                            detail: "Disinstalla un'app con i suoi file e trova i resti di quelle rimosse",
                            symbol: "app.badge.checkmark",
                            tint: Theme.plum,
                            target: .apps
                        )
                        toolCard(
                            title: "File grandi e vecchi",
                            detail: "I file pesanti che non apri da mesi, fuori dai tuoi progetti git",
                            symbol: "externaldrive.badge.clock",
                            tint: Theme.orchid,
                            target: .largeFiles
                        )
                        toolCard(
                            title: "File duplicati",
                            detail: "Trova copie identiche in Download, Scrivania e Documenti",
                            symbol: "doc.on.doc",
                            tint: Theme.plum,
                            target: .duplicates
                        )
                        toolCard(
                            title: "Docker",
                            detail: "Spazio occupato da immagini, container e volumi",
                            symbol: "cube.box",
                            tint: Theme.slate,
                            target: .docker
                        )
                    }
                }
            }
            .padding(28)
        }
        .buttonStyle(PitButton())
        .navigationTitle("Pulizia disco")
        .alert("Pulizia intelligente", isPresented: $showSmartClean) {
            Button("Sposta nel Cestino", role: .destructive) {
                store.smartClean()
                disk = DiskUsage.current()
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            let items = store.smartCleanItems()
            Text("Sposto nel Cestino \(items.count) elementi sicuri (circa \(formatBytes(DiskScanner.totalSize(of: items)))): cache, log, temporanei. Restano fuori tutto ciò che è da valutare, modificato di recente o dentro un repository git. Potrai recuperarli dal Cestino.")
        }
        .toolbar {
            ToolbarItem {
                Button {
                    store.scanAll()
                    disk = DiskUsage.current()
                } label: {
                    Label("Rianalizza tutto", systemImage: "arrow.clockwise")
                }
                .help("Rianalizza tutto")
                .disabled(isScanning)
            }
        }
    }

    // MARK: - Hero

    private var hero: some View {
        HStack(spacing: 28) {
            DiskRing(usage: disk)
                .frame(width: 120, height: 120)

            VStack(alignment: .leading, spacing: 6) {
                Text(isScanning ? "Analisi in corso…" : "Puoi liberare in sicurezza")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text(formatBytes(safeTotal))
                    .font(.system(size: 30, weight: .semibold))
                    .monospacedDigit()
                    
                    .animation(.default, value: safeTotal)
                Text("+ \(formatBytes(cautionTotal)) da valutare caso per caso")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button {
                        if let biggest = safeCategories.first {
                            selection = .category(biggest.id)
                        }
                    } label: {
                        Label("Inizia dal più grande", systemImage: "arrow.right.circle.fill")
                    }
                    .buttonStyle(PitButton(.primary))
                    .disabled(safeTotal == 0)

                    Button {
                        showSmartClean = true
                    } label: {
                        Label("Pulizia intelligente", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(PitButton())
                    .disabled(isScanning || store.smartCleanItems().isEmpty)

                    if isScanning {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.hairline))
    }

    // MARK: - Sections

    private func section(_ title: String, subtitle: String, categories: [CleanCategory]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(title, subtitle: subtitle)
            let visible = categories.filter { store.sizeFor($0) > 0 || store.scanningCategoryIDs.contains($0.id) }
            let clean = categories.filter { store.sizeFor($0) == 0 && !store.scanningCategoryIDs.contains($0.id) }
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(visible) { category in
                    CategoryCard(
                        category: category,
                        size: store.sizeFor(category),
                        isScanning: store.scanningCategoryIDs.contains(category.id)
                    ) {
                        selection = .category(category.id)
                    }
                }
            }
            if !clean.isEmpty {
                cleanRow(clean)
            }
        }
    }

    private var aiBanner: some View {
        HStack(spacing: 16) {
            Image(systemName: "sparkles").font(.title2).foregroundStyle(Theme.accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text("Liberati dai file dell'AI")
                    .font(.headline)
                Text("Temporanei, copie prima delle modifiche e backup lasciati da Claude Code e Codex. I tuoi progetti git non vengono mai toccati.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Text(formatBytes(aiTotal))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
        .padding(16)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.hairline))
    }

    private func cleanRow(_ categories: [CleanCategory]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(.green)
            Text("Già puliti:")
                .font(.callout.weight(.medium))
            FlowLayout(spacing: 6) {
                ForEach(categories) { category in
                    Button {
                        selection = .category(category.id)
                    } label: {
                        HStack(spacing: 5) {
                            IconTile(symbol: category.symbol, tint: category.tint, size: 16)
                            Text(category.title)
                        }
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func sectionTitle(_ title: String, subtitle: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func toolCard(title: String, detail: String, symbol: String, tint: Color, target: SidebarSelection) -> some View {
        HoverCard(action: { selection = target }) {
            HStack(spacing: 12) {
                IconTile(symbol: symbol, tint: tint, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func sorted(_ categories: [CleanCategory]) -> [CleanCategory] {
        categories.sorted { store.sizeFor($0) > store.sizeFor($1) }
    }
}

// MARK: - Components

private struct DiskRing: View {
    let usage: DiskUsage?

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.08), lineWidth: 8)
            Circle()
                .trim(from: 0, to: usage?.usedFraction ?? 0)
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 2) {
                if let usage {
                    Text(formatBytes(usage.available))
                        .font(.headline)
                        .monospacedDigit()
                    Text("liberi su \(formatBytes(usage.total))")
                        .font(.caption2)
                        .opacity(0.8)
                } else {
                    Image(systemName: "internaldrive")
                        .font(.title)
                }
            }
        }
    }
}

private struct CategoryCard: View {
    let category: CleanCategory
    let size: Int64
    let isScanning: Bool
    let action: () -> Void

    var body: some View {
        HoverCard(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    IconTile(symbol: category.symbol, tint: category.tint, size: 36)
                    Spacer()
                    SafetyBadge(safety: category.safety)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(category.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if isScanning {
                        ProgressView()
                            .controlSize(.small)
                            .frame(height: 30)
                    } else {
                        Text(formatBytes(size))
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(size == 0 ? .secondary : .primary)
                    }
                }
            }
        }
    }
}

/// Clickable card that lifts slightly on hover.
struct HoverCard<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: Content

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Card(highlighted: isHovering) { content }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
    }
}
