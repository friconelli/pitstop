import SwiftUI

/// Tagliando del Mac: batteria, aggiornamenti, backup, sicurezza e disco, con cosa fare.
final class MaintenanceStore: ObservableObject {
    static let shared = MaintenanceStore()
    @Published private(set) var checks: [MaintenanceCheck] = []
    @Published private(set) var loading = false
    @Published private(set) var updated: Date?

    /// Cose da fare o da sistemare subito: il numero accanto alla voce nella barra laterale.
    var pending: Int { checks.filter { $0.status <= .todo }.count }

    func refresh() {
        guard !loading else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let c = Maintenance.run()
            DispatchQueue.main.async {
                self.checks = c
                self.loading = false
                self.updated = Date()
            }
        }
    }

    /// Aggiorna solo se i dati sono vecchi: i controlli lanciano qualche comando di sistema.
    func refreshIfStale() {
        if updated.map({ -$0.timeIntervalSinceNow > 600 }) ?? true { refresh() }
    }
}

struct MaintenanceView: View {
    @ObservedObject private var store = MaintenanceStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(symbol: "stethoscope", tint: Theme.accent, title: "Manutenzione",
                           subtitle: summary) {
                    Button { store.refresh() } label: { Label("Ricontrolla", systemImage: "arrow.clockwise") }
                        .disabled(store.loading)
                }

                if store.checks.isEmpty {
                    Card { HStack { ProgressView().controlSize(.small); Text("Controllo il Mac…").foregroundStyle(.secondary) }.frame(maxWidth: .infinity).padding(.vertical, 40) }
                } else {
                    let todo = store.checks.filter { $0.status <= .todo }.sorted { $0.status < $1.status }
                    if !todo.isEmpty {
                        section("Da fare", symbol: "checklist", todo)
                    }
                    ForEach(MaintenanceCheck.Area.allCases, id: \.self) { area in
                        let rest = store.checks.filter { $0.area == area && $0.status > .todo }
                        if !rest.isEmpty { section(area.rawValue, symbol: area.symbol, rest) }
                    }
                }
            }
            .padding(28)
        }
        .buttonStyle(PitButton())
        .navigationTitle("Manutenzione")
        .onAppear { store.refreshIfStale() }
    }

    private var summary: String {
        if store.checks.isEmpty { return "Controllo di batteria, aggiornamenti, backup, sicurezza e disco." }
        switch store.pending {
        case 0: return "Tutto in ordine. Qui sotto lo stato di batteria, aggiornamenti, backup, sicurezza e disco, con qualche consiglio."
        case 1: return "C'è una cosa da sistemare. Sotto trovi anche lo stato del resto e qualche consiglio."
        default: return "Ci sono \(store.pending) cose da sistemare. Sotto trovi anche lo stato del resto e qualche consiglio."
        }
    }

    private func section(_ title: String, symbol: String, _ items: [MaintenanceCheck]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.headline)
            Card(padding: 6) {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, c in
                        if i > 0 { Divider().padding(.leading, 40) }
                        row(c)
                    }
                }
            }
        }
    }

    private func row(_ c: MaintenanceCheck) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon(c.status))
                .foregroundStyle(color(c.status))
                .font(.system(size: 15))
                .frame(width: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(c.title).font(.body.weight(.medium))
                Text(.init(c.detail)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !c.button.isEmpty {
                Button(c.button) { _ = Fixer.apply(c.fix) }.controlSize(.small)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    private func icon(_ s: MaintenanceCheck.Status) -> String {
        switch s {
        case .warn: return "exclamationmark.triangle.fill"
        case .todo: return "exclamationmark.circle.fill"
        case .info: return "lightbulb"
        case .ok: return "checkmark.circle.fill"
        }
    }

    private func color(_ s: MaintenanceCheck.Status) -> Color {
        switch s {
        case .warn: return .red
        case .todo: return .orange
        case .info: return .secondary
        case .ok: return .green
        }
    }
}
