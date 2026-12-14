import AppKit
import SwiftUI

/// Vista compatta: un pannello piccolo, sempre sopra le altre finestre e su tutte le scrivanie.
final class CompactPanel: NSObject, NSWindowDelegate {
    private var top: CGFloat?
    static let shared = CompactPanel()
    /// Apre la finestra principale; lo imposta una vista che ha accesso a `openWindow`.
    var openMain: (() -> Void)?

    private var panel: NSPanel?
    private static let key = "compactVisible"

    var isShown: Bool { panel?.isVisible ?? false }
    var isOnScreen: Bool { panel.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false }

    /// All'avvio riapre il pannello se era aperto all'uscita.
    func restore() {
        if UserDefaults.standard.bool(forKey: Self.key) { show() }
    }

    func toggle() { isShown ? hide() : show() }

    func show() {
        if panel == nil {
            let p = DraggablePanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 420),
                                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                                   backing: .buffered, defer: false)
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.hidesOnDeactivate = false
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.delegate = self
            let host = NSHostingView(rootView: CompactView())
            host.sizingOptions = [.minSize, .maxSize, .intrinsicContentSize]
            p.contentView = host
            p.setContentSize(host.fittingSize)
            if !p.setFrameUsingName("PitstopCompact"), let screen = NSScreen.main?.visibleFrame {
                // Prima volta: in alto a destra.
                p.setFrameTopLeftPoint(NSPoint(x: screen.maxX - 300 - 16, y: screen.maxY - 16))
            }
            p.setFrameAutosaveName("PitstopCompact")
            top = p.frame.maxY
            panel = p
        }
        panel?.orderFrontRegardless()
        Monitor.shared.setVisible("compatta", true)
        UserDefaults.standard.set(true, forKey: Self.key)
    }

    // L'altezza cambia con il contenuto: resta fermo il bordo in alto, non quello in basso.
    func windowDidResize(_ n: Notification) {
        guard let p = panel, let top, abs(p.frame.maxY - top) > 0.5 else { return }
        p.setFrameTopLeftPoint(NSPoint(x: p.frame.minX, y: top))
    }

    func windowDidMove(_ n: Notification) {
        if let p = panel { top = p.frame.maxY }
    }

    func hide() {
        panel?.orderOut(nil)
        Monitor.shared.setVisible("compatta", false)
        UserDefaults.standard.set(false, forKey: Self.key)
    }

    func showMain() {
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true || $0.title == "Pitstop" }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            openMain?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Pannello che si trascina da qualsiasi punto, pulsanti compresi. `isMovableByWindowBackground` qui non basta:
/// i gesti di SwiftUI (doppio clic) si prendono il mouse prima della finestra.
final class DraggablePanel: NSPanel {
    /// Dove si è premuto: mouse sullo schermo e origine della finestra.
    private var start: (mouse: NSPoint, origin: NSPoint)?
    private var dragging = false

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            start = (NSEvent.mouseLocation, frame.origin)
            dragging = false
        case .leftMouseDragged:
            guard let start else { break }
            let mouse = NSEvent.mouseLocation
            let dx = mouse.x - start.mouse.x, dy = mouse.y - start.mouse.y
            if !dragging {
                guard hypot(dx, dy) > 3 else { break }
                dragging = true
                cancelClick(event)
            }
            var origin = NSPoint(x: start.origin.x + dx, y: start.origin.y + dy)
            // Non finisce sotto la barra dei menu.
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
                origin.y = min(origin.y, screen.visibleFrame.maxY - frame.height)
            }
            setFrameOrigin(origin)
            return
        case .leftMouseUp:
            start = nil
            if dragging {
                dragging = false
                saveFrame(usingName: frameAutosaveName)
                return
            }
        default: break
        }
        super.sendEvent(event)
    }

    /// Rilascio fuori dal pannello: annulla il clic in corso senza premere il pulsante sotto il mouse.
    private func cancelClick(_ event: NSEvent) {
        if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000),
                                       modifierFlags: [], timestamp: event.timestamp, windowNumber: windowNumber,
                                       context: nil, eventNumber: event.eventNumber, clickCount: 1, pressure: 0) {
            super.sendEvent(up)
        }
    }
}

struct CompactView: View {
    @ObservedObject private var feed = Monitor.compactFeed
    private var m: Monitor { Monitor.shared }
    @State private var hovering = false

    private var toFix: [Finding] { m.findings.filter(\.selectable) }
    private var hot: Finding? { toFix.first { $0.level == .high } }

    private var status: (color: Color, text: String) {
        if !m.ready { return (.secondary, "Misuro…") }
        if hot != nil { return (.red, "Da sistemare") }
        if m.snap.cpu > 60 || m.snap.gpu > 60 || m.snap.pressure >= 4 { return (.orange, "Sotto sforzo") }
        return (Theme.accent, "Tranquillo")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            tiles
            chart
            divider
            active
            divider
            facts
            if !toFix.isEmpty { action }
        }
        .padding(14)
        .frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { CompactPanel.shared.showMain() }
        .contextMenu {
            Button("Apri Pitstop") { CompactPanel.shared.showMain() }
            Button("Chiudi la vista compatta") { CompactPanel.shared.hide() }
        }
    }

    private var divider: some View { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }

    // MARK: Intestazione

    private var header: some View {
        HStack(spacing: 7) {
            Circle().fill(status.color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(status.text).font(.system(size: 13, weight: .semibold))
                Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                Button { CompactPanel.shared.showMain() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .help("Apri Pitstop")
                Button { CompactPanel.shared.hide() } label: { Image(systemName: "xmark") }
                    .help("Chiudi la vista compatta")
            }
            .buttonStyle(ToolbarIcon())
            .opacity(hovering ? 1 : 0)
        }
    }

    private var subtitle: String {
        guard m.ready else { return "Pitstop" }
        if toFix.isEmpty { return "Niente da chiudere" }
        return "\(toFix.count) \(toFix.count == 1 ? "cosa da alleggerire" : "cose da alleggerire")"
    }

    // MARK: Riquadri

    private var tiles: some View {
        let s = m.snap
        let ram = Double(s.memUsed) / Double(max(1, s.memTotal))
        return Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                if let b = s.battery {
                    tile("Batteria", b.onAC ? "battery.100.bolt" : "battery.50", "\(b.percent)%",
                         b.onAC ? "in carica" : "\(Int(b.dischargeWatts.rounded())) W", Double(b.percent) / 100,
                         b.onAC ? .ok : Load(b.dischargeWatts, busy: 20, high: 35))
                } else {
                    tile("Alimentazione", "powerplug", "AC", "", 1, .ok)
                }
                tile("CPU", "cpu", pct(s.cpu), "", s.cpu / 100, Load(s.cpu))
            }
            GridRow {
                tile("GPU", "display", pct(s.gpu), "", s.gpu / 100, Load(s.gpu))
                tile("Memoria", "memorychip", memText(s.memUsed), "di \(Int((Double(s.memTotal) / 1_073_741_824).rounded())) GB", ram,
                     s.pressure >= 4 ? .high : s.pressure >= 2 ? .busy : .ok)
            }
        }
    }

    private func tile(_ name: String, _ symbol: String, _ value: String, _ note: String, _ fraction: Double, _ load: Load) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9))
                Text(name)
                Spacer(minLength: 2)
                if load != .ok { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(load.color) }
                else { Text(note).lineLimit(1) }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            Text(value).font(.system(size: 17, weight: .semibold)).monospacedDigit().lineLimit(1)
            Meter(fraction: fraction, color: load.color, height: 3)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: Andamento

    private var chart: some View {
        let h = Array(m.history.suffix(60))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Text("Ultimi minuti").foregroundStyle(.secondary)
                Spacer()
                legend("CPU", Series.cpu)
                legend("GPU", Series.gpu)
            }
            .font(.system(size: 10))
            ZStack {
                Spark(values: h.map(\.gpu), top: 100, color: Series.gpu)
                Spark(values: h.map(\.cpu), top: 100, color: Series.cpu)
            }
            .frame(height: 34)
            .padding(.vertical, 2)
            .background(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }
        }
    }

    private func legend(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 10, height: 2)
            Text(name).foregroundStyle(.secondary)
        }
    }

    // MARK: Più attivi

    private var active: some View {
        let top = Array(m.groups.sorted { $0.cpu > $1.cpu }.prefix(3))
        let peak = max(top.first?.cpu ?? 0, 25)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Più attivi").font(.system(size: 10)).foregroundStyle(.secondary)
            if !m.ready {
                Text("Misuro…").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach(top) { g in
                HStack(spacing: 7) {
                    Group {
                        if let i = g.icon { Image(nsImage: i).resizable() }
                        else { Image(systemName: g.actionable ? "terminal" : "lock").font(.system(size: 9)).foregroundStyle(.secondary) }
                    }
                    .frame(width: 14, height: 14)
                    Text(g.name).lineLimit(1).frame(width: 110, alignment: .leading)
                    Meter(fraction: g.cpu / peak, color: Theme.accent, height: 3)
                    Text(pct(g.cpu)).monospacedDigit().foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
                }
                .font(.system(size: 11))
            }
        }
    }

    // MARK: Dati veloci

    private var facts: some View {
        let s = m.snap
        let thermal: (String, Color) = {
            switch s.thermal {
            case .critical, .serious: return ("Caldo", .red)
            case .fair: return ("Tiepido", .orange)
            default: return ("Normale", .secondary)
            }
        }()
        return HStack(spacing: 0) {
            fact("internaldrive", formatBytes(s.diskFree), "liberi", .secondary)
            fact("clock", s.uptime > 0 ? ageText(s.uptime) : "–", "acceso", s.uptime > 14 * 86400 ? .orange : .secondary)
            fact("thermometer.medium", thermal.0, "temp.", thermal.1)
        }
    }

    private func fact(_ symbol: String, _ value: String, _ label: String, _ tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.system(size: 11, weight: .medium)).monospacedDigit().lineLimit(1)
                Text(label).font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Azione

    private var action: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let f = hot {
                Label(f.title, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
            Button { CompactPanel.shared.showMain() } label: {
                Text(toFix.count == 1 ? "Rivedi 1 elemento" : "Rivedi \(toFix.count) elementi").frame(maxWidth: .infinity)
            }
            .buttonStyle(PitButton(hot != nil ? .danger : .primary))
            .controlSize(.small)
        }
    }
}

/// Minigrafico a linea, senza assi.
struct Spark: View {
    let values: [Double]
    let top: Double
    let color: Color
    var body: some View {
        GeometryReader { g in
            let m = max(top, values.max() ?? 0, 1)
            Path { p in
                for (i, v) in values.enumerated() {
                    let pt = CGPoint(x: g.size.width * CGFloat(i) / CGFloat(max(1, values.count - 1)),
                                     y: g.size.height * (1 - CGFloat(v / m)))
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}
