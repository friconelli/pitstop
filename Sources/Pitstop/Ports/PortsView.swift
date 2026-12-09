import SwiftUI
import AppKit

enum ProtocolFilter: String, CaseIterable, Identifiable {
    case all = "Tutti"
    case tcp = "TCP"
    case udp = "UDP"

    var id: String { rawValue }
}

struct PortsView: View {
    @StateObject private var scanner = PortScanner()
    @State private var searchText = ""
    @State private var protocolFilter: ProtocolFilter = .all
    @State private var confirmTarget: PortEntry?

    private var filtered: [PortEntry] {
        scanner.entries.filter { entry in
            switch protocolFilter {
            case .all: break
            case .tcp: if entry.proto != "TCP" { return false }
            case .udp: if entry.proto != "UDP" { return false }
            }
            guard !searchText.isEmpty else { return true }
            return String(entry.port).contains(searchText)
                || entry.command.localizedCaseInsensitiveContains(searchText)
                || String(entry.pid).contains(searchText)
                || (entry.knownService?.localizedCaseInsensitiveContains(searchText) ?? false)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hero

                if filtered.isEmpty {
                    if scanner.entries.isEmpty && scanner.isScanning {
                        ProgressView("Analisi delle porte…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 60)
                    } else {
                        EmptyStateView(
                            symbol: "network.slash",
                            title: searchText.isEmpty ? "Nessuna porta in ascolto" : "Nessun risultato",
                            message: searchText.isEmpty ? nil : "Nessun processo corrisponde a “\(searchText)”."
                        )
                    }
                } else {
                    Card(padding: 0) {
                        LazyVStack(spacing: 0) {
                            ForEach(filtered) { entry in
                                if entry.id != filtered.first?.id { Divider() }
                                PortRow(entry: entry) {
                                    confirmTarget = entry
                                }
                            }
                        }
                    }
                }
            }
            .padding(24)
        }
        .buttonStyle(PitButton())
        .navigationTitle("Porte")
        .searchable(text: $searchText, placement: .toolbar, prompt: "Porta, processo o PID")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Protocollo", selection: $protocolFilter) {
                    ForEach(ProtocolFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            ToolbarItem {
                Button {
                    scanner.scan()
                } label: {
                    Label("Aggiorna", systemImage: "arrow.clockwise")
                }
                .help("Aggiorna ora")
            }
        }
        .onAppear {
            scanner.startAutoRefresh()
        }
        .onDisappear {
            scanner.stopAutoRefresh()
        }
        .alert(item: $confirmTarget) { entry in
            Alert(
                title: Text("Terminare \(entry.command) (PID \(String(entry.pid)))?"),
                message: Text("Il processo in ascolto sulla porta \(entry.port) verrà terminato."),
                primaryButton: .destructive(Text("Termina")) {
                    scanner.terminate(entry)
                },
                secondaryButton: .cancel()
            )
        }
    }

    // MARK: - Hero

    private var hero: some View {
        let tcp = scanner.entries.filter { $0.proto == "TCP" }.count
        let udp = scanner.entries.count - tcp
        let exposed = scanner.entries.filter { $0.proto == "TCP" && $0.isExposed }.count

        return HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    LiveDot()
                    Text("Aggiornamento automatico ogni 3 s")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text("\(scanner.entries.count)")
                    .font(.system(size: 30, weight: .semibold))
                    .monospacedDigit()
                Text("porte in ascolto")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 20)
            HStack(spacing: 12) {
                stat(value: tcp, label: "TCP", symbol: "arrow.left.arrow.right")
                stat(value: udp, label: "UDP", symbol: "dot.radiowaves.left.and.right")
                stat(value: exposed, label: "In rete", symbol: "globe")
            }
        }
        .padding(20)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.hairline))
    }

    private func stat(value: Int, label: String, symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.callout)
            Text("\(value)")
                .font(.title3.weight(.semibold))
                .monospacedDigit()
            Text(label)
                .font(.caption2.weight(.medium))
                .opacity(0.8)
        }
        .frame(width: 72, height: 72)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Row

private struct PortRow: View {
    let entry: PortEntry
    let onTerminate: () -> Void

    @State private var isHovering = false
    @State private var copied = false

    private var isOwnProcess: Bool { entry.user == NSUserName() }

    var body: some View {
        Group {
            HStack(spacing: 14) {
                Text(String(entry.port))
                    .font(.system(.body, design: .monospaced).weight(.medium))
                    .frame(minWidth: 72)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))

                Image(nsImage: entry.icon)
                    .resizable()
                    .frame(width: 20, height: 20)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(entry.command)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        if let service = entry.knownService {
                            Text(service)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    HStack(spacing: 6) {
                        Pill(text: entry.proto, color: .secondary)
                        if entry.isExposed {
                            Pill(text: "Esposta in rete", symbol: "globe", color: .orange)
                        } else {
                            Pill(text: "Solo locale", symbol: "lock.shield", color: .secondary)
                        }
                        Text("PID \(String(entry.pid)) · \(entry.user) · \(entry.address)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }

                Spacer(minLength: 8)

                actions
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isHovering ? Color.primary.opacity(0.04) : .clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
    }

    private var actions: some View {
        HStack(spacing: 6) {
            if entry.proto == "TCP" {
                Button {
                    if let url = URL(string: "http://localhost:\(entry.port)") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Image(systemName: "safari")
                }
                .help("Apri http://localhost:\(entry.port)")
                .buttonStyle(PitButton())
                .opacity(isHovering ? 1 : 0)
            }

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(String(entry.port), forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
            .help("Copia il numero di porta")
            .buttonStyle(PitButton())
            .opacity(isHovering || copied ? 1 : 0)

            if isOwnProcess {
                Button("Termina", action: onTerminate)
                    .controlSize(.small)
                    .opacity(isHovering ? 1 : 0.55)
            } else {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.tertiary)
                    .help("Processo di \(entry.user): servono i permessi di amministratore per terminarlo")
                    .frame(width: 90)
            }
        }
        .controlSize(.regular)
    }
}

private struct LiveDot: View {
    var body: some View { Circle().fill(Theme.accent).frame(width: 8, height: 8) }
}
