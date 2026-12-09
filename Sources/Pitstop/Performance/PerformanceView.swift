import Charts
import ServiceManagement
import SwiftUI

extension Finding.Level {
    var color: Color { self == .high ? .red : self == .medium ? .orange : .secondary }
}

/// Colori delle serie del grafico (validati per daltonismo, chiaro e scuro).
enum Series {
    static let cpu = Theme.accent
    static let gpu = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0, green: 0.659, blue: 0.533, alpha: 1)
            : NSColor(srgbRed: 0, green: 0.722, blue: 0.580, alpha: 1)
    })
}

/// Livello di uno dei quattro indicatori: decide colore e icona di stato.
enum Load {
    case ok, busy, high
    init(_ v: Double, busy: Double = 50, high: Double = 80) { self = v >= high ? .high : v >= busy ? .busy : .ok }
    var color: Color { self == .high ? .red : self == .busy ? .orange : Theme.accent }
}

struct Confirm: Identifiable {
    let id = UUID()
    var title = "Chiudo questi elementi?"
    var button = "Chiudi"
    let items: [(name: String, fix: Fix)]
}

struct PerformanceView: View {
    @ObservedObject private var feed = Monitor.windowFeed
    private var m: Monitor { Monitor.shared }
    @State private var sort = 0
    @State private var chart = 0
    @State private var hover: Date?
    @State private var confirm: Confirm?
    @State private var asking = false
    @State private var login = SMAppService.mainApp.status == .enabled

    private var chosen: [Finding] { m.findings.filter { $0.selectable && m.selected.contains($0.id) } }
    private var toFix: [Finding] { m.findings.filter(\.selectable) }
    private var tips: [Finding] { m.findings.filter { !$0.selectable } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                status
                if let r = m.result { resultBanner(r) }
                tiles
                facts
                history
                section("Da sistemare", note: toFix.isEmpty ? nil : "spunta e premi Alleggerisci") { findings }
                if !tips.isEmpty { section("Consigli", note: nil) { advice } }
                section("Chi consuma", note: nil) { consumers }
                Toggle("Apri Pitstop all'accensione del Mac", isOn: $login)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .onChange(of: login) { _, on in
                        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                        login = SMAppService.mainApp.status == .enabled
                    }
            }
            .padding(24)
        }
        .tint(Theme.tint)
        .buttonStyle(PitButton())
        .navigationTitle("Prestazioni")
        .toolbar {
            ToolbarItem {
                Button { m.tick() } label: { Label("Analizza ora", systemImage: "arrow.clockwise") }
                    .help("Analizza ora")
            }
        }
        .alert(confirm?.title ?? "", isPresented: $asking, presenting: confirm) { c in
            Button(c.button, role: .destructive) { m.apply(c.items) }
            Button("Annulla", role: .cancel) {}
        } message: { c in Text(c.items.map(\.name).joined(separator: "\n")) }
    }

    private func ask(_ items: [(name: String, fix: Fix)]) {
        confirm = Confirm(items: items)
        asking = true
    }

    private func section<C: View>(_ title: String, note: String?, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
            }
            c()
        }
    }

    private func panel<C: View>(padding: CGFloat = 16, @ViewBuilder _ c: () -> C) -> some View {
        c()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.hairline))
    }

    // MARK: - Stato

    private var verdict: (symbol: String, color: Color, title: String, detail: String) {
        guard m.ready else { return ("hourglass", .secondary, "Sto misurando…", "Servono un paio di secondi.") }
        let s = m.snap
        let high = m.findings.filter { $0.level == .high && $0.selectable }
        let medium = m.findings.filter { $0.level == .medium && $0.selectable }
        var parts: [String] = []
        if let b = s.battery {
            parts.append(b.onAC ? "Batteria \(b.percent)%, in carica"
                : "Batteria \(b.percent)%, consumo \(Int(b.dischargeWatts.rounded())) W" + (b.minutes.map { ", circa \($0 / 60)h \($0 % 60)m" } ?? ""))
        }
        if !high.isEmpty {
            return ("exclamationmark.triangle.fill", .red,
                    high.count == 1 ? "C'è una cosa che sta consumando troppo" : "Ci sono \(high.count) cose che consumano troppo",
                    (parts + ["Le trovi spuntate qui sotto: premi Alleggerisci."]).joined(separator: " · "))
        }
        if s.cpu > 60 || s.gpu > 60 || s.pressure >= 4 {
            return ("flame.fill", .orange, "Il Mac sta lavorando molto", (parts + ["Guarda chi consuma di più."]).joined(separator: " · "))
        }
        if !medium.isEmpty {
            return ("checkmark.circle.fill", Theme.accent, "Tutto sotto controllo",
                    (parts + ["\(medium.count) \(medium.count == 1 ? "cosa si può" : "cose si possono") alleggerire."]).joined(separator: " · "))
        }
        return ("checkmark.circle.fill", Theme.accent, "Tutto tranquillo", (parts + ["Niente da chiudere."]).joined(separator: " · "))
    }

    private var status: some View {
        let v = verdict
        return panel(padding: 20) {
            HStack(spacing: 16) {
                Image(systemName: v.symbol)
                    .font(.system(size: 26))
                    .foregroundStyle(v.color)
                    .frame(width: 44, height: 44)
                    .background(v.color.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(v.title).font(.title3.weight(.semibold))
                    Text(v.detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if m.working { ProgressView().controlSize(.small) }
                Button { ask(chosen.map { ($0.title, $0.fix) }) } label: {
                    Label(chosen.isEmpty ? "Alleggerisci" : "Alleggerisci (\(chosen.count))", systemImage: "wind")
                }
                .buttonStyle(PitButton(.primary))
                .controlSize(.large)
                .disabled(chosen.isEmpty || m.working)
                .help(chosen.isEmpty ? "Spunta qui sotto ciò che vuoi chiudere" : "Chiude gli elementi spuntati")
            }
        }
    }

    private func resultBanner(_ r: String) -> some View {
        panel(padding: 12) {
            HStack(alignment: .top) {
                Label(r, systemImage: "checkmark.circle").font(.callout)
                Spacer()
                Button { m.result = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Nascondi")
            }
        }
    }

    // MARK: - Indicatori

    private var tiles: some View {
        let s = m.snap
        let ram = Double(s.memUsed) / Double(max(1, s.memTotal)) * 100
        return HStack(spacing: 12) {
            if let b = s.battery {
                tile(b.onAC ? "Batteria · in carica" : "Batteria", symbol: b.onAC ? "battery.100.bolt" : "battery.50",
                     value: "\(b.percent)%", fraction: Double(b.percent) / 100,
                     note: b.onAC ? "Salute \(b.health)% · \(b.cycles) cicli" : "\(Int(b.dischargeWatts.rounded())) W in uscita",
                     load: b.onAC ? .ok : Load(b.dischargeWatts, busy: 20, high: 35))
            }
            tile("CPU", symbol: "cpu", value: pct(s.cpu), fraction: s.cpu / 100, note: "media su tutti i core", load: Load(s.cpu))
            tile("GPU", symbol: "display", value: pct(s.gpu), fraction: s.gpu / 100, note: "scheda grafica", load: Load(s.gpu))
            tile("Memoria", symbol: "memorychip", value: memText(s.memUsed), fraction: ram / 100,
                 note: "di \(memText(s.memTotal))" + (s.swap > 1 << 30 ? " · \(memText(s.swap)) su disco" : ""),
                 load: s.pressure >= 4 ? .high : s.pressure >= 2 ? .busy : .ok)
        }
    }

    private func tile(_ title: String, symbol: String, value: String, fraction: Double, note: String, load: Load) -> some View {
        panel {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if load != .ok {
                        Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(load.color)
                            .accessibilityLabel(load == .high ? "Alto" : "Elevato")
                    }
                }
                Text(value).font(.system(size: 26, weight: .semibold)).monospacedDigit()
                Meter(fraction: fraction, color: load.color)
                Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Andamento

    private var history: some View {
        let data = m.history
        let onBattery = data.contains(where: \.onBattery)
        return section("Andamento", note: data.count < 3 ? "si riempie man mano" : span(data)) {
            panel {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Picker("Mostra", selection: $chart) {
                            Text("CPU e GPU").tag(0)
                            Text("Memoria").tag(1)
                            if onBattery { Text("Consumo").tag(2) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        Spacer()
                        if chart == 0 {
                            legend("CPU", Series.cpu)
                            legend("GPU", Series.gpu)
                        }
                    }
                    if data.count < 2 {
                        Text("Raccolgo le prime misure…").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        chartView(data, mode: chart == 2 && !onBattery ? 0 : chart)
                            .frame(height: 170)
                    }
                }
            }
        }
    }

    /// Un'etichetta ogni 1, 5 o 10 minuti, secondo quanto è lunga la storia.
    private func axisStep(_ data: [Reading]) -> Int {
        let minutes = -(data.first?.date.timeIntervalSinceNow ?? 0) / 60
        return minutes > 20 ? 10 : minutes > 5 ? 5 : 1
    }

    private func span(_ data: [Reading]) -> String {
        guard let first = data.first else { return "" }
        let age = -first.date.timeIntervalSinceNow
        return age < 120 ? "ultimo minuto" : "ultimi \(ageText(age))"
    }

    private func legend(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 12, height: 2)
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func chartView(_ data: [Reading], mode: Int) -> some View {
        let picked = hover.flatMap { h in data.min { abs($0.date.timeIntervalSince(h)) < abs($1.date.timeIntervalSince(h)) } }
        return Chart {
            ForEach(data) { r in
                switch mode {
                case 1:
                    AreaMark(x: .value("Ora", r.date), y: .value("Memoria", r.mem))
                        .foregroundStyle(Series.cpu.opacity(0.12))
                    LineMark(x: .value("Ora", r.date), y: .value("Memoria", r.mem))
                        .foregroundStyle(Series.cpu)
                case 2:
                    LineMark(x: .value("Ora", r.date), y: .value("Watt", r.onBattery ? r.watts : 0))
                        .foregroundStyle(Series.cpu)
                default:
                    LineMark(x: .value("Ora", r.date), y: .value("Uso", r.cpu), series: .value("Serie", "CPU"))
                        .foregroundStyle(Series.cpu)
                    LineMark(x: .value("Ora", r.date), y: .value("Uso", r.gpu), series: .value("Serie", "GPU"))
                        .foregroundStyle(Series.gpu)
                }
            }
            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .interpolationMethod(.monotone)
            if let p = picked {
                RuleMark(x: .value("Ora", p.date))
                    .foregroundStyle(Color.secondary.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        tooltip(p, mode: mode)
                    }
            }
        }
        .chartYScale(domain: 0...(mode == 2 ? max(40, (data.map(\.watts).max() ?? 0) * 1.1) : 100))
        .chartYAxis {
            AxisMarks(position: .leading, values: mode == 2 ? .automatic(desiredCount: 4) : .stride(by: 25)) { v in
                AxisGridLine().foregroundStyle(Theme.hairline)
                AxisValueLabel { if let d = v.as(Double.self) { Text(mode == 2 ? "\(Int(d)) W" : "\(Int(d))%") } }
            }
        }
        .chartXAxis {
            AxisMarks(preset: .aligned, values: .stride(by: .minute, count: axisStep(data))) { _ in
                AxisValueLabel(format: .dateTime.hour().minute())
            }
        }
        .chartXSelection(value: $hover)
        .accessibilityLabel(mode == 1 ? "Memoria nel tempo" : mode == 2 ? "Consumo in watt nel tempo" : "CPU e GPU nel tempo")
    }

    private func tooltip(_ r: Reading, mode: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(r.date, format: .dateTime.hour().minute().second()).font(.caption2).foregroundStyle(.secondary)
            switch mode {
            case 1: Text("Memoria \(pct(r.mem))")
            case 2: Text("\(Int(r.watts.rounded())) W")
            default:
                HStack(spacing: 6) { RoundedRectangle(cornerRadius: 1).fill(Series.cpu).frame(width: 8, height: 2); Text("CPU \(pct(r.cpu))") }
                HStack(spacing: 6) { RoundedRectangle(cornerRadius: 1).fill(Series.gpu).frame(width: 8, height: 2); Text("GPU \(pct(r.gpu))") }
            }
        }
        .font(.caption.monospacedDigit())
        .padding(8)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline))
    }

    // MARK: - Cosa ho trovato

    @ViewBuilder private var findings: some View {
        if !m.ready {
            panel { HStack { ProgressView().controlSize(.small); Text("Sto misurando…").foregroundStyle(.secondary) } }
        } else if toFix.isEmpty {
            panel { Label("Niente da chiudere: nessun processo sta sprecando risorse.", systemImage: "checkmark.circle").foregroundStyle(.secondary) }
        } else {
            panel(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(toFix) { f in
                        if f.id != toFix.first?.id { Divider() }
                        findingRow(f)
                    }
                }
            }
        }
    }

    private func findingRow(_ f: Finding) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("", isOn: Binding(get: { m.selected.contains(f.id) },
                                     set: { if $0 { m.selected.insert(f.id) } else { m.selected.remove(f.id) } }))
                .labelsHidden().accessibilityLabel(f.title)
            Image(systemName: f.symbol)
                .foregroundStyle(f.level == .info ? AnyShapeStyle(.secondary) : AnyShapeStyle(f.level.color))
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(f.title).fontWeight(.medium)
                Text(f.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if f.actionable {
                Button(f.button) { ask([(f.title, f.fix)]) }.disabled(m.working)
            }
        }
        .padding(14)
    }

    // MARK: - Consigli

    private func perform(_ f: Finding) {
        switch f.fix {
        case .emptyTrash:
            confirm = Confirm(title: "Svuotare il Cestino?", button: "Svuota",
                              items: [("I file nel Cestino verranno eliminati per sempre.", f.fix)])
            asking = true
        case .openURL, .show: _ = Fixer.apply(f.fix)
        default: ask([(f.title, f.fix)])
        }
    }

    private var advice: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], alignment: .leading, spacing: 12) {
            ForEach(tips) { f in
                panel(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: f.symbol)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(f.level == .info ? Theme.accent : f.level.color)
                                .frame(width: 26, height: 26)
                                .background((f.level == .info ? Theme.accent : f.level.color).opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                            Text(f.title).fontWeight(.medium).lineLimit(2)
                        }
                        Text(f.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if f.actionable {
                            Button(f.button) { perform(f) }.controlSize(.small).disabled(m.working)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
    }

    // MARK: - Dati veloci

    private var facts: some View {
        let s = m.snap
        let thermal: (String, Color) = {
            switch s.thermal {
            case .critical: return ("Critica", .red)
            case .serious: return ("Alta", .red)
            case .fair: return ("Tiepida", .orange)
            default: return ("Normale", .secondary)
            }
        }()
        let freeFraction = s.diskTotal > 0 ? Double(s.diskFree) / Double(s.diskTotal) : 1
        return panel(padding: 0) {
            HStack(spacing: 0) {
                fact("internaldrive", "Disco libero", formatBytes(s.diskFree), tint: freeFraction < 0.1 ? .orange : .secondary) {
                    m.navigate = "disk"
                }
                Divider()
                fact("clock", "Acceso da", s.uptime > 0 ? ageText(s.uptime) : "–", tint: s.uptime > 14 * 86400 ? .orange : .secondary)
                Divider()
                fact("thermometer.medium", "Temperatura", thermal.0, tint: thermal.1)
                Divider()
                fact("leaf", "Risparmio energetico", s.lowPower ? "Attivo" : "Spento", tint: s.lowPower ? Theme.accent : .secondary) {
                    _ = Fixer.apply(.openURL("x-apple.systempreferences:com.apple.Battery-Settings.extension"))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func fact(_ symbol: String, _ label: String, _ value: String, tint: Color, action: (() -> Void)? = nil) -> some View {
        let content = HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value).fontWeight(.medium).monospacedDigit()
            }
            Spacer(minLength: 0)
            if action != nil { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        return Group {
            if let action {
                Button(action: action) { content }.buttonStyle(.plain).help("Apri")
            } else {
                content
            }
        }
    }

    // MARK: - Chi consuma

    private var ranked: [Consumer] {
        let key: (Consumer) -> Double = {
            switch sort {
            case 1: return $0.gpu
            case 2: return Double($0.memory)
            default: return $0.cpu
            }
        }
        return Array(m.groups.sorted { key($0) > key($1) }.prefix(8))
    }

    private var consumers: some View {
        let rows = ranked
        let value: (Consumer) -> Double = { sort == 1 ? $0.gpu : sort == 2 ? Double($0.memory) : $0.cpu }
        let top = max(rows.map(value).max() ?? 0, sort == 2 ? 1 : 25)
        return panel {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Ordina per", selection: $sort) {
                    Text("CPU").tag(0); Text("GPU").tag(1); Text("Memoria").tag(2)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                ForEach(rows) { g in
                    HStack(spacing: 10) {
                        Group {
                            if let i = g.icon { Image(nsImage: i).resizable() }
                            else { Image(systemName: g.actionable ? "terminal" : "lock").foregroundStyle(.secondary) }
                        }
                        .frame(width: 18, height: 18)
                        Text(g.name).lineLimit(1).frame(width: 190, alignment: .leading)
                        Meter(fraction: value(g) / top, color: Theme.accent)
                        Text(sort == 2 ? memText(g.memory) : pct(value(g)))
                            .monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
                        Group {
                            if g.actionable {
                                Button(g.quits ? "Esci" : "Chiudi") { ask([(g.name, g.fix)]) }.controlSize(.small).disabled(m.working)
                            } else {
                                Text(g.id.hasSuffix("/Pitstop.app") ? "Questa app" : "Sistema").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        .frame(width: 64, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
                Text("CPU: 100% è un core pieno. Gli elementi di sistema sono protetti.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Barra di riempimento sottile con l'estremità arrotondata.
struct Meter: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(color).frame(width: max(fraction > 0 ? 4 : 0, g.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.4), value: fraction)
        .accessibilityHidden(true)
    }
}
