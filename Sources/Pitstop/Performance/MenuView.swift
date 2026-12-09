import SwiftUI

struct MenuView: View {
    @ObservedObject var m = Monitor.shared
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
                Spacer()
                Button("Esci") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .buttonStyle(PitButton())
        .frame(width: 290)
        .onAppear { m.setVisible("menu", true) }
        .onDisappear { m.setVisible("menu", false) }
    }
    private func row(_ a: String, _ b: String) -> some View {
        HStack { Text(a).lineLimit(1); Spacer(); Text(b).monospacedDigit().foregroundStyle(.secondary) }
    }
}
