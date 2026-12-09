import SwiftUI

struct MenuView: View {
    @ObservedObject private var feed = Monitor.menuFeed
    private var m: Monitor { Monitor.shared }
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let b = m.snap.battery {
                row(b.onAC ? "Alimentatore" : "Batteria", b.onAC ? "\(b.percent)%" : "\(b.percent)% · \(Int(b.dischargeWatts.rounded())) W")
            }
            row("CPU", pct(m.snap.cpu))
            row("GPU", pct(m.snap.gpu))
            row("RAM", "\(memText(m.snap.memUsed)) di \(memText(m.snap.memTotal))")
            Divider()
            Text("Consumano di più").font(.caption).foregroundStyle(.secondary)
            ForEach(m.groups.sorted { $0.cpu + $0.gpu > $1.cpu + $1.gpu }.prefix(4)) { row($0.name, pct($0.cpu)) }
            let hot = m.findings.filter { $0.level == .high }
            if !hot.isEmpty {
                Divider()
                ForEach(hot) { Label($0.title, systemImage: $0.symbol).foregroundStyle(.red) }
            }
            Divider()
            HStack {
                Button("Apri Pitstop") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button("Vista compatta") { CompactPanel.shared.toggle() }
                Spacer()
                Button("Esci") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .buttonStyle(PitButton())
        .frame(width: 290)
        .onAppear {
            m.setVisible("menu", true)
            if CompactPanel.shared.openMain == nil { CompactPanel.shared.openMain = { openWindow(id: "main") } }
        }
        .onDisappear { m.setVisible("menu", false) }
    }
    private func row(_ a: String, _ b: String) -> some View {
        HStack { Text(a).lineLimit(1); Spacer(); Text(b).monospacedDigit().foregroundStyle(.secondary) }
    }
}

/// Etichetta della barra dei menu: icona (triangolo se c'è un problema grave) più CPU, o watt in batteria.
struct MenuBarLabel: View {
    @ObservedObject private var m = Monitor.shared

    var body: some View {
        Image(systemName: m.findings.contains { $0.level == .high } ? "exclamationmark.triangle" : "waveform.path.ecg")
        if let b = m.snap.battery, !b.onAC {
            Text("\(Int(b.dischargeWatts.rounded())) W")
        } else {
            Text(pct(m.snap.cpu))
        }
    }
}
