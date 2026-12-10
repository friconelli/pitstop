import Photos
import SwiftUI

struct PhotosView: View {
    @ObservedObject var store: PhotoLibraryStore
    @State private var category: PhotoCategory = .duplicates
    @State private var preview: PhotoItem?
    @State private var showDeleteConfirm = false

    private let columns = [GridItem(.adaptive(minimum: 116, maximum: 170), spacing: 10)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(
                    symbol: "photo.on.rectangle.angled",
                    tint: Theme.orchid,
                    title: "Foto",
                    subtitle: "Cerca nella Libreria Foto, comprese le foto su iCloud, file grandi, foto venute male, screenshot e duplicati. Si elimina solo tramite Foto: le voci finiscono in «Eliminati di recente» per 30 giorni e l'eliminazione vale su tutti i dispositivi collegati a iCloud."
                ) {
                    if store.hasScanned {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(formatBytes(store.recoverableBytes))
                                .font(.title3.weight(.semibold))
                                .monospacedDigit()
                            Text("da rivedere")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if store.access.canRead {
                    if store.access == .limited { limitedNotice }
                    scanCard
                    if store.hasScanned {
                        summary
                        categoryContent
                    }
                } else {
                    accessCard
                }
            }
            .padding(28)
            .padding(.bottom, 70)
        }
        .overlay(alignment: .bottom) {
            if !store.selection.isEmpty { actionBar }
        }
        .buttonStyle(PitButton())
        .navigationTitle("Foto")
        .toolbar {
            ToolbarItem {
                Button { PhotoLibraryStore.openPhotosApp() } label: { Label("Apri Foto", systemImage: "photo") }
                    .help("Apri l'app Foto")
            }
        }
        .onAppear {
            store.refreshAccess()
            store.scanIfNeeded()
        }
        .sheet(item: $preview) { item in
            PhotoPreview(store: store, item: item)
        }
        .alert("Eliminare \(store.selection.count) elementi da Foto?", isPresented: $showDeleteConfirm) {
            Button("Elimina", role: .destructive) { store.deleteSelected() }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Selezionati: \(store.selectionBreakdown). Finiranno in «Eliminati di recente» nell'app Foto, dove restano 30 giorni. Con Foto di iCloud l'eliminazione vale su tutti i tuoi dispositivi. Spazio interessato: circa \(formatBytes(store.selectedBytes)). Foto potrebbe chiedere un'ulteriore conferma.")
        }
        .alert(store.messageTitle, isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.message ?? "")
        }
    }

    // MARK: - Accesso

    @ViewBuilder
    private var accessCard: some View {
        Card {
            switch store.access {
            case .missingUsageDescription:
                accessMessage(
                    symbol: "exclamationmark.triangle",
                    title: "Avvia Pitstop come app",
                    message: "Così, senza il suo Info.plist, macOS non concede l'accesso a Foto. Costruisci il pacchetto con Scripts/build_app.sh e aprilo da lì."
                ) { EmptyView() }
            case .notDetermined:
                accessMessage(
                    symbol: "photo.on.rectangle.angled",
                    title: "Serve l'accesso a Foto",
                    message: "Pitstop legge la Libreria Foto per misurare le foto e confrontarle. Niente lascia il Mac e niente viene eliminato senza che tu lo chieda."
                ) {
                    Button { store.requestAccess() } label: { Label("Consenti l'accesso", systemImage: "lock.open") }
                        .buttonStyle(PitButton(.primary))
                        .controlSize(.large)
                }
            case .denied, .restricted:
                accessMessage(
                    symbol: "lock",
                    title: store.access == .denied ? "Accesso a Foto negato" : "Accesso a Foto bloccato",
                    message: store.access == .denied
                        ? "Attiva Pitstop in Impostazioni di Sistema > Privacy e sicurezza > Foto, poi torna qui. Se era già attivo, dopo un aggiornamento di Pitstop macOS può non riconoscerlo più: togli Pitstop dall'elenco con «−» e riattivalo."
                        : "Un profilo di gestione o Tempo di utilizzo impedisce l'accesso a Foto. Controlla in Impostazioni di Sistema > Privacy e sicurezza > Foto."
                ) {
                    HStack {
                        Button { PhotoLibraryStore.openPrivacySettings() } label: { Label("Apri Impostazioni", systemImage: "gear") }
                            .buttonStyle(PitButton(.primary))
                            .controlSize(.large)
                        Button("Controlla di nuovo") { store.refreshAccess(); store.scanIfNeeded() }
                            .controlSize(.large)
                    }
                }
            case .limited, .authorized:
                EmptyView()
            }
        }
    }

    private func accessMessage<Actions: View>(
        symbol: String,
        title: String,
        message: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: 12) {
            EmptyStateView(symbol: symbol, title: title, message: message)
            actions()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    private var limitedNotice: some View {
        Card {
            HStack(spacing: 12) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text("Pitstop vede solo le foto che hai scelto. Per analizzare tutta la libreria concedi l'accesso completo.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Apri Impostazioni") { PhotoLibraryStore.openPrivacySettings() }
            }
        }
    }

    // MARK: - Analisi

    private var scanCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    if store.isScanning {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.phase).font(.callout.weight(.medium))
                            Text(store.total > 0 ? "\(store.done) di \(store.total)" : "…")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.hasScanned ? (store.interrupted ? "Analisi interrotta" : "Analisi completata") : "Libreria non ancora analizzata")
                                .font(.callout.weight(.medium))
                            Text(store.interrupted
                                 ? "I risultati riguardano solo le foto analizzate. Riprendendo, quelle già viste non si rianalizzano."
                                 : "La prima analisi può richiedere qualche minuto; le successive riusano i risultati salvati.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if store.isScanning {
                        Button { store.cancelScan() } label: { Label("Interrompi", systemImage: "stop.fill") }
                            .controlSize(.large)
                    } else {
                        Button { store.scan() } label: {
                            Label(store.hasScanned ? (store.interrupted ? "Riprendi" : "Analizza di nuovo") : "Analizza libreria", systemImage: "magnifyingglass")
                        }
                        .buttonStyle(PitButton(.primary))
                        .controlSize(.large)
                    }
                }
                if store.isScanning {
                    if store.total > 0 {
                        ProgressView(value: Double(store.done), total: Double(store.total))
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }
            }
        }
    }

    // MARK: - Riepilogo

    private var summary: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
            ForEach(PhotoCategory.allCases) { cat in
                Button { category = cat } label: {
                    Card(padding: 12, highlighted: category == cat) {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: cat.symbol)
                                .font(.system(size: 16))
                                .foregroundStyle(category == cat ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.secondary))
                            Text(cat.title)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.primary)
                            HStack {
                                Text(countText(cat))
                                Spacer(minLength: 4)
                                Text(formatBytes(store.bytes(cat))).monospacedDigit()
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func countText(_ cat: PhotoCategory) -> String {
        let n = store.count(cat)
        if cat == .duplicates { return n == 1 ? "1 gruppo" : "\(n) gruppi" }
        return n == 1 ? "1 elemento" : "\(n) elementi"
    }

    // MARK: - Contenuto

    @ViewBuilder
    private var categoryContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(category.title).font(.headline)
                    Text(category.explanation)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if store.count(category) > 0 {
                    Menu {
                        Button(selectAllTitle) {
                            store.selectAll(category)
                        }
                        Button("Deseleziona tutti") { store.deselectAll(category) }
                    } label: {
                        Text("Seleziona")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            if store.count(category) == 0 {
                Card {
                    EmptyStateView(symbol: "checkmark.seal", title: "Niente da segnalare", message: emptyMessage)
                        .padding(.vertical, 20)
                }
            } else if category == .duplicates {
                LazyVStack(spacing: 14) {
                    ForEach(store.groups) { group in groupCard(group) }
                }
            } else {
                let items = store.lists[category] ?? []
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(items.prefix(PhotoRules.gridLimit)) { item in tile(item, caption: caption(item)) }
                }
                if items.count > PhotoRules.gridLimit {
                    Text("Mostrati i primi \(PhotoRules.gridLimit) di \(items.count). Elimina questi e analizza di nuovo per vedere gli altri.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var selectAllTitle: String {
        if category == .duplicates { return "Seleziona le copie in tutti i gruppi" }
        return store.count(category) > PhotoRules.gridLimit
            ? "Seleziona i primi \(PhotoRules.gridLimit) (tranne i preferiti)"
            : "Seleziona tutti (tranne i preferiti)"
    }

    private var emptyMessage: String {
        switch category {
        case .duplicates: return "Nessuna foto doppia trovata."
        case .large: return "Nessuna foto oltre 15 MB e nessun video oltre 200 MB."
        case .blurry: return "Nessuna foto chiaramente sfocata."
        case .dark: return "Nessuna foto tutta nera."
        case .screenshots: return "Nessuno screenshot nella libreria."
        }
    }

    private func caption(_ item: PhotoItem) -> String {
        switch category {
        case .large: return item.bytes > 0 ? formatBytes(item.bytes) : "—"
        default:
            let date = item.created.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
            return item.bytes > 0 ? "\(date) · \(formatBytes(item.bytes))" : date
        }
    }

    private func tile(_ item: PhotoItem, caption: String?, keep: Bool = false, revealable: Bool = false) -> some View {
        PhotoTile(
            item: item,
            asset: store.assets[item.id],
            isSelected: store.selection.contains(item.id),
            caption: caption,
            keep: keep,
            toggle: { store.toggle(item.id) },
            preview: { preview = item },
            reveal: revealable ? { store.revealInFinder(item.id) } : nil
        )
    }

    private func groupCard(_ group: PhotoGroup) -> some View {
        Card(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("\(group.items.count) copie")
                        .font(.subheadline.weight(.semibold))
                    Text(group.identical ? "identiche" : "molto simili")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(Capsule().strokeBorder(Theme.hairline))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if group.wastedBytes > 0 {
                        Text("recuperabili \(formatBytes(group.wastedBytes))")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.tint)
                    }
                }
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(group.items) { item in
                        tile(item, caption: groupCaption(item), keep: item.id == group.keep.id, revealable: true)
                    }
                }
            }
        }
    }

    private func groupCaption(_ item: PhotoItem) -> String {
        var parts = ["\(item.width)×\(item.height)"]
        if item.bytes > 0 { parts.append(formatBytes(item.bytes)) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Azioni

    private var actionBar: some View {
        ActionBar {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(store.selection.count) selezionati").font(.caption).foregroundStyle(.secondary)
                Text(formatBytes(store.selectedBytes)).font(.headline.monospacedDigit())
                Text(store.selectionBreakdown)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if store.selectionEmptiesAGroup {
                Label("In un gruppo di duplicati sono selezionate tutte le copie: lasciane almeno una", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if store.isScanning {
                Label("Si elimina a analisi finita", systemImage: "hourglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Deseleziona") { store.clearSelection() }
            Button(role: .destructive) { showDeleteConfirm = true } label: { Label("Elimina da Foto", systemImage: "trash") }
                .buttonStyle(PitButton(.danger))
                .controlSize(.large)
                .disabled(!store.canDelete)
                .help("Le voci vanno in «Eliminati di recente» nell'app Foto")
        }
    }
}
