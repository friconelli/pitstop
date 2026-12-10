import AppKit
import SwiftUI

struct NASView: View {
    @ObservedObject var store: NASStore
    /// Vive in ContentView: la ricerca sopravvive al cambio di pagina.
    @ObservedObject var discovery: NASDiscovery
    @State private var tab: Tab = .overview
    @State private var shareToEmpty: NASShare?
    @State private var confirmMove = false
    @State private var showSetup = false

    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Panoramica"
        case large = "File grandi"
        case duplicates = "Duplicati"
        var id: String { rawValue }
    }

    private var selection: Set<String> {
        switch tab {
        case .overview: return []
        case .large: return store.largeSelection
        case .duplicates: return store.duplicateSelection
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(
                    symbol: "server.rack",
                    tint: Theme.slate,
                    title: "NAS",
                    subtitle: "Analizza un NAS Synology via SSH. Misure e ricerche girano sul NAS, quindi sono veloci anche su cartelle enormi. I file che togli finiscono nel cestino della loro cartella condivisa (#recycle), da svuotare quando sei sicuro."
                ) {
                    if store.isConnected, let total = totalSharesKB {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(formatBytes(total * 1024))
                                .font(.title3.weight(.semibold))
                                .monospacedDigit()
                            Text("nelle cartelle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                connectionCard

                if store.isConnected {
                    Picker("", selection: $tab) {
                        ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 360)

                    switch tab {
                    case .overview: overview
                    case .large: largeFilesSection
                    case .duplicates: duplicatesSection
                    }
                }
            }
            .padding(28)
            .padding(.bottom, 70)
        }
        .overlay(alignment: .bottom) {
            if store.isConnected && !selection.isEmpty { actionBar }
        }
        .buttonStyle(PitButton())
        .navigationTitle("NAS")
        .toolbar {
            if store.isConnected {
                ToolbarItem {
                    Button { store.refresh() } label: { Label("Aggiorna", systemImage: "arrow.clockwise") }
                        .help("Rileggi volumi e cartelle")
                        .disabled(store.isBusy)
                }
            }
        }
        .alert(item: $store.message) { message in
            Alert(title: Text(message.title), message: Text(message.text), dismissButton: .cancel(Text("OK")))
        }
        .alert(
            "Svuotare il cestino di «\(shareToEmpty?.name ?? "")»?",
            isPresented: Binding(get: { shareToEmpty != nil }, set: { if !$0 { shareToEmpty = nil } })
        ) {
            Button("Svuota", role: .destructive) {
                if let share = shareToEmpty { store.emptyRecycle(share) }
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text("Elimina definitivamente tutto quello che c'è nel #recycle della cartella (\(formatBytes((shareToEmpty?.recycleKB ?? 0) * 1024))). Non si può annullare. Se la cartella ha degli snapshot, lo spazio torna libero solo quando scadono.")
        }
        .alert("Spostare \(selection.count) file nel cestino del NAS?", isPresented: $confirmMove) {
            Button("Sposta", role: .destructive) {
                if tab == .large { store.moveLargeSelection() } else { store.moveDuplicateSelection() }
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text(moveMessage)
        }
    }

    private var totalSharesKB: Int64? {
        let sizes = store.shares.compactMap(\.sizeKB)
        return sizes.isEmpty ? nil : sizes.reduce(0, +)
    }

    private var moveMessage: String {
        var text = "Finiscono nel #recycle della loro cartella condivisa, con lo stesso percorso: si recuperano da File Station. Lo spazio si libera solo svuotando il cestino."
        let missing = store.sharesWithoutRecycle(selection)
        if !missing.isEmpty {
            text += "\n\nIn \(missing.joined(separator: ", ")) il Cestino di DSM non è attivo: Pitstop crea la cartella #recycle, che vedrai come una cartella normale finché non attivi il Cestino in DSM."
        }
        return text
    }

    // MARK: - Connessione

    @ViewBuilder
    private var connectionCard: some View {
        Card {
            if store.isConnected, let info = store.info {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Connesso a \(info.hostname)").font(.callout.weight(.medium))
                            Text(connectionDetails(info))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Disconnetti") { store.disconnect() }
                            .disabled(!store.canDisconnect)
                    }
                    if store.isBusy { jobRow }
                }
            } else {
                connectForm
            }
        }
    }

    private func connectionDetails(_ info: NASInfo) -> String {
        var parts: [String] = []
        if !info.user.isEmpty { parts.append("utente \(info.user)") }
        parts.append(info.dsmVersion.map { "DSM \($0)" } ?? "non sembra un Synology")
        parts.append("\(store.accessibleShares.count) cartelle leggibili")
        return parts.joined(separator: " · ")
    }

    private var jobRow: some View {
        HStack(spacing: 10) {
            if store.stepTotal > 0 {
                ProgressView(value: Double(min(store.stepDone, store.stepTotal)), total: Double(store.stepTotal))
                    .frame(maxWidth: 200)
                Text("\(store.stepDone) di \(store.stepTotal)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(store.progress)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let started = store.jobStarted {
                TimelineView(.periodic(from: started, by: 1)) { context in
                    Text(elapsed(since: started, now: context.date))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            if [.sizes, .largeFiles, .duplicates].contains(store.job) {
                Button { store.cancelJob() } label: { Label("Interrompi", systemImage: "stop.fill") }
                    .controlSize(.small)
            }
        }
    }

    private func elapsed(since start: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(start)))
        return s < 60 ? "\(s) s" : String(format: "%d:%02d min", s / 60, s % 60)
    }

    private var connectForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                field("Indirizzo", placeholder: "nas.local o 192.168.1.10", text: $store.host)
                field("Utente", placeholder: "admin", text: $store.user)
                    .frame(width: 140)
                field("Porta", placeholder: "22", text: $store.port)
                    .frame(width: 64)
            }
            HStack(spacing: 10) {
                switch store.status {
                case .connecting:
                    ProgressView().controlSize(.small)
                    Text("Mi collego…").font(.caption).foregroundStyle(.secondary)
                case .failed(let error):
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                default:
                    Text("Serve una chiave SSH autorizzata sul NAS: Pitstop non usa password.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button { store.connect() } label: { Label("Connetti", systemImage: "network") }
                    .buttonStyle(PitButton(.primary))
                    .controlSize(.large)
                    .disabled(store.status == .connecting || store.host.trimmingCharacters(in: .whitespaces).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
            Divider()
            discoveryList
            DisclosureGroup("Come preparare il NAS", isExpanded: $showSetup) {
                setupSteps.padding(.top, 8)
            }
            .font(.callout)
        }
    }

    // MARK: - Ricerca sulla rete

    private var discoveryList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("NAS sulla rete").font(.callout.weight(.medium))
                if discovery.isScanning {
                    ProgressView().controlSize(.small)
                    Text("Cerco…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { discovery.scan() } label: { Label("Cerca di nuovo", systemImage: "arrow.clockwise") }
                    .controlSize(.small)
                    .disabled(discovery.isScanning)
            }
            if discovery.permissionDenied {
                Label("Pitstop non può ancora usare la rete locale. Se macOS lo chiede, consenti l'accesso (oppure attivalo in Impostazioni di Sistema › Privacy e sicurezza › Rete locale): la ricerca riparte da sola.", systemImage: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if discovery.devices.isEmpty && discovery.hasScanned {
                Text("Nessun NAS trovato. Controlla di essere sulla stessa rete del NAS e che Pitstop possa usare la rete locale (Impostazioni di Sistema › Privacy e sicurezza › Rete locale).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(discovery.devices) { device in discoveredRow(device) }
        }
        .onAppear { if !discovery.hasScanned { discovery.scan() } }
    }

    private func discoveredRow(_ device: DiscoveredNAS) -> some View {
        let chosen = store.host.trimmingCharacters(in: .whitespaces) == device.address
        return HStack(spacing: 10) {
            Image(systemName: device.isDSM ? "server.rack" : "desktopcomputer")
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).lineLimit(1)
                Text(device.isDSM ? "\(device.address) · Synology" : device.address)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            switch device.sshOpen {
            case true?:
                Label("SSH attivo", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            case false?:
                Text("SSH spento")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("Attiva SSH in DSM › Pannello di controllo › Terminale e SNMP")
            case nil:
                ProgressView().controlSize(.mini)
            }
            Button(chosen ? "Scelto" : "Usa") {
                store.host = device.address
                if device.sshOpen == true, !store.user.trimmingCharacters(in: .whitespaces).isEmpty { store.connect() }
            }
            .controlSize(.small)
            .disabled(chosen && store.status == .connecting)
        }
        .padding(.vertical, 2)
    }

    private func field(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .onSubmit { store.connect() }
        }
    }

    private var setupSteps: some View {
        VStack(alignment: .leading, spacing: 8) {
            step(1, "In DSM › Pannello di controllo › Terminale e SNMP attiva il servizio SSH.")
            step(2, "In Pannello di controllo › Utente e gruppo › Avanzate attiva «Servizio home utente»: la chiave si salva nella home. Usa un account amministratore per vedere tutte le cartelle condivise.")
            VStack(alignment: .leading, spacing: 6) {
                step(3, "Dal Terminale del Mac autorizza la tua chiave (ti chiede la password una volta sola):")
                HStack(spacing: 8) {
                    Text(store.copyIDCommand)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    Button("Copia") { NASStore.copyToPasteboard(store.copyIDCommand) }
                        .controlSize(.small)
                }
                .padding(.leading, 22)
            }
            step(4, "Se SSH chiede ancora la password, sul NAS sistema i permessi della home: chmod 755 ~ && chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n).").monospacedDigit().frame(width: 14, alignment: .trailing)
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    // MARK: - Panoramica

    @ViewBuilder
    private var overview: some View {
        if !store.volumes.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Volumi").font(.headline)
                    ForEach(store.volumes) { volume in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(volume.name).font(.callout.weight(.medium))
                                Spacer()
                                Text("\(formatBytes(volume.freeKB * 1024)) liberi su \(formatBytes(volume.totalKB * 1024))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: volume.usedFraction)
                                .tint(volume.usedFraction > 0.9 ? .orange : Theme.accent)
                        }
                    }
                }
            }
        }

        Card(padding: 6) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Cartelle condivise").font(.headline)
                    Spacer()
                    if store.accessibleShares.contains(where: { $0.sizeKB == nil }) {
                        Button { store.measure() } label: { Label("Misura tutte", systemImage: "ruler") }
                            .controlSize(.small)
                            .disabled(store.isBusy)
                            .help("Calcola lo spazio di ogni cartella sul NAS: con molti file può richiedere parecchi minuti")
                    }
                    let recycle = store.shares.compactMap(\.recycleKB).reduce(0, +)
                    if recycle > 0 {
                        Text("\(formatBytes(recycle * 1024)) nei cestini")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.tint)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

                if store.shares.isEmpty {
                    EmptyStateView(symbol: "folder", title: "Nessuna cartella condivisa", message: "Non ho trovato cartelle in /volume1, /volume2… Il server potrebbe non essere un Synology.")
                        .padding(.vertical, 16)
                }
                ForEach(sortedShares) { share in shareRow(share) }
            }
        }

        Text("Le dimensioni si calcolano sul NAS e su cartelle con molti file (archivi, foto) possono richiedere parecchi minuti: puoi misurarne una alla volta e interrompere quando vuoi. Gli snapshot (Snapshot Replication) trattengono i file eliminati: con gli snapshot attivi lo spazio torna libero solo quando scadono quelli che contengono i file. Le dimensioni non contano gli snapshot.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var sortedShares: [NASShare] {
        store.shares.sorted { a, b in
            switch (a.sizeKB, b.sizeKB) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }

    private func shareRow(_ share: NASShare) -> some View {
        HStack(spacing: 12) {
            Image(systemName: share.accessible ? "folder" : "lock")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(share.name).lineLimit(1)
                Text(shareDetails(share))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if let recycle = share.recycleKB, recycle > 0 {
                Button { shareToEmpty = share } label: {
                    Label("Svuota \(formatBytes(recycle * 1024))", systemImage: "trash")
                }
                .controlSize(.small)
                .disabled(store.isBusy)
                .help("Svuota il cestino (#recycle) di questa cartella")
            }
            Group {
                if let size = share.sizeKB {
                    Text(formatBytes(size * 1024))
                } else if store.measuring == share.path {
                    ProgressView().controlSize(.mini)
                } else if share.accessible {
                    Button("Misura") { store.measure(share) }
                        .controlSize(.small)
                        .disabled(store.isBusy)
                } else {
                    Text("—")
                }
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(minWidth: 70, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .contextMenu {
            Button("Copia percorso") { NASStore.copyToPasteboard(share.path) }
        }
    }

    private func shareDetails(_ share: NASShare) -> String {
        var parts = [share.volume]
        if !share.accessible { parts.append("senza accesso per questo utente") }
        if !share.hasRecycle { parts.append("Cestino non attivo") }
        if let n = share.snapshots, n > 0 { parts.append(n == 1 ? "1 snapshot" : "\(n) snapshot") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Ricerche

    private func searchCard(
        title: String,
        explanation: String,
        sizes: [Int],
        minMB: Binding<Int>,
        action: @escaping () -> Void
    ) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.headline)
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Picker("Dove", selection: $store.scope) {
                        Text("Tutte le cartelle").tag(String?.none)
                        ForEach(store.accessibleShares) { share in
                            Text(share.name).tag(String?.some(share.path))
                        }
                    }
                    .frame(maxWidth: 260)
                    Picker("Oltre", selection: minMB) {
                        ForEach(sizes, id: \.self) { mb in
                            Text(sizeLabel(mb)).tag(mb)
                        }
                    }
                    .frame(maxWidth: 140)
                    Spacer()
                    Button(action: action) { Label("Cerca", systemImage: "magnifyingglass") }
                        .buttonStyle(PitButton(.primary))
                        .controlSize(.large)
                        .disabled(store.isBusy || store.accessibleShares.isEmpty)
                }
            }
        }
    }

    private func sizeLabel(_ mb: Int) -> String {
        mb >= 1000 ? "\(mb / 1000) GB" : "\(mb) MB"
    }

    @ViewBuilder
    private var largeFilesSection: some View {
        searchCard(
            title: "File grandi",
            explanation: "I file più pesanti, dal più grande. Esclusi cestini, snapshot, cartelle di sistema (@…) e i pacchetti da tenere interi: librerie Foto e Lightroom, immagini disco e backup di Time Machine, Hyper Backup, repository git.",
            sizes: [100, 500, 1000, 5000],
            minMB: $store.largeMinMB,
            action: store.findLargeFiles
        )
        if store.job == .largeFiles {
            EmptyView()
        } else if store.largeSearched {
            if store.largePartial { partialNotice }
            if store.largeFiles.isEmpty {
                Card {
                    EmptyStateView(symbol: "checkmark.seal", title: "Nessun file oltre \(sizeLabel(store.largeSearchedMinMB))")
                        .padding(.vertical, 16)
                }
            } else {
                Card(padding: 6) {
                    LazyVStack(spacing: 0) {
                        ForEach(store.largeFiles) { file in
                            fileRow(file, isSelected: store.largeSelection.contains(file.path), kept: false) {
                                store.toggleLarge(file.path)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var duplicatesSection: some View {
        searchCard(
            title: "Duplicati",
            explanation: "File con contenuto identico (stessa dimensione e stesso MD5), anche in cartelle condivise diverse. In ogni gruppo resta il più vecchio; le altre copie sono preselezionate. Gli hard link non contano; le copie fatte con «Clona» di File Station su Btrfs condividono già lo spazio, quindi toglierle libera poco. Con molti file il confronto può richiedere un po'.",
            sizes: [1, 10, 100],
            minMB: $store.duplicateMinMB,
            action: store.findDuplicates
        )
        if store.job == .duplicates {
            EmptyView()
        } else if store.duplicatesSearched {
            if store.duplicatesPartial { partialNotice }
            if store.duplicateGroups.isEmpty {
                Card {
                    EmptyStateView(symbol: "checkmark.seal", title: "Nessun duplicato")
                        .padding(.vertical, 16)
                }
            } else {
                LazyVStack(spacing: 14) {
                    ForEach(store.duplicateGroups) { group in duplicateCard(group) }
                }
            }
        }
    }

    private var partialNotice: some View {
        Label("Ricerca interrotta: i risultati sono parziali.", systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.orange)
    }

    private func duplicateCard(_ group: NASDuplicateGroup) -> some View {
        Card(padding: 6) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("\(group.files.count) copie").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("recuperabili \(formatBytes(group.wastedBytes))")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.tint)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                ForEach(group.files) { file in
                    let isSelected = store.duplicateSelection.contains(file.path)
                    fileRow(file, isSelected: isSelected, kept: !isSelected) { store.toggleDuplicate(file.path) }
                }
            }
        }
    }

    private func fileRow(_ file: NASFile, isSelected: Bool, kept: Bool, toggle: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            SelectionCheckbox(isOn: isSelected, action: toggle)
            Image(nsImage: NSWorkspace.shared.icon(for: .init(filenameExtension: (file.name as NSString).pathExtension) ?? .data))
                .resizable()
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).lineLimit(1)
                Text(file.folder)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if kept {
                Text("tenuto")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.green)
            }
            Text(file.modified.formatted(date: .abbreviated, time: .omitted))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Text(formatBytes(file.bytes))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 70, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Theme.tint.opacity(0.08) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .contextMenu {
            Button(isSelected ? "Deseleziona" : "Seleziona", action: toggle)
            Button("Copia percorso") { NASStore.copyToPasteboard(file.path) }
        }
        .help(file.path)
    }

    // MARK: - Azioni

    private var actionBar: some View {
        let bytes = tab == .large ? store.largeSelectedBytes : store.duplicateSelectedBytes
        let blocked = tab == .duplicates && !store.duplicatesKeepOnePerGroup
        return ActionBar {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(selection.count) file selezionati").font(.caption).foregroundStyle(.secondary)
                Text(formatBytes(bytes)).font(.headline.monospacedDigit())
            }
            if blocked {
                Label("In un gruppo sono selezionate tutte le copie: lasciane almeno una", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Spacer()
            Button("Deseleziona") {
                if tab == .large { store.largeSelection = [] } else { store.duplicateSelection = [] }
            }
            Button(role: .destructive) { confirmMove = true } label: {
                Label("Sposta nel cestino del NAS", systemImage: "trash")
            }
            .buttonStyle(PitButton(.danger))
            .controlSize(.large)
            .disabled(blocked || store.isBusy)
        }
    }
}
