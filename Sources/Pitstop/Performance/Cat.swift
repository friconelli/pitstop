import AppKit
import SwiftUI

/// Il gatto nella barra dei menu: corre piano quando il Mac è a riposo e sempre più veloce man mano
/// che la CPU lavora. Se qualcosa non va (CPU satura da un po', un problema grave, Mac caldo)
/// corre a scatti, così si nota con la coda dell'occhio.
final class CatRunner: NSObject, ObservableObject {
    static let shared = CatRunner()
    static let key = "menuCat"

    /// Il gatto ha un'icona di stato tutta sua, gestita da AppKit: l'etichetta SwiftUI di MenuBarExtra
    /// si ridisegna a ogni cambio di percentuale e faceva andare l'animazione a scatti.
    /// Gatto e numero stanno in un'unica immagine a larghezza fissa: niente spazio fra le due icone
    /// e niente spostamenti quando il numero cambia di cifre.
    private var item: NSStatusItem?
    private var popover: NSPopover?
    private(set) var frame = 0
    private var text = ""
    private var composed: [NSImage] = []
    /// CPU di tutto il Mac, media degli ultimi secondi.
    @Published private(set) var cpu = 0.0
    @Published private(set) var stuttering = false
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.key)
            restart()
        }
    }

    private var ticks: [UInt64]?
    private var sampler: Timer?
    private var step: Timer?
    private var busySince: Date?
    private var asleep = false

    private override init() {
        enabled = UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true
        super.init()
        let ws = NSWorkspace.shared.notificationCenter
        // A schermo spento nessuno guarda il gatto: si ferma e non consuma.
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.asleep = true
            self?.restart()
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.asleep = false
            self?.restart()
        }
        // L'icona si crea quando l'app ha finito di partire, non durante il calcolo della scena SwiftUI.
        DispatchQueue.main.async { self.restart() }
    }

    private func restart() {
        sampler?.invalidate()
        step?.invalidate()
        sampler = nil
        step = nil
        if !enabled, let i = item {
            NSStatusBar.system.removeStatusItem(i)
            item = nil
        }
        guard enabled else { return }
        if item == nil {
            let i = NSStatusBar.system.statusItem(withLength: Self.width)
            i.autosaveName = "PitstopCat"
            i.button?.imageScaling = .scaleNone
            i.button?.imagePosition = .imageOnly
            i.button?.setAccessibilityLabel("Gatto CPU")
            i.button?.target = self
            i.button?.action = #selector(openMenu)
            item = i
            refreshText()
        }
        guard !asleep else { return }
        ticks = cpuTicks()
        // Una lettura al secondo: è una sola chiamata al kernel, molto più leggera del campionamento completo di Monitor.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.sample() }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        sampler = t
        advance()
    }

    private func sample() {
        guard let now = cpuTicks() else { return }
        if let old = ticks { cpu = cpu * 0.5 + cpuBusy(from: old, to: now) * 0.5 }
        ticks = now
        busySince = cpu > 85 ? (busySince ?? Date()) : nil
        let m = Monitor.shared
        refreshText()
        stuttering = (busySince.map { -$0.timeIntervalSinceNow > 8 } ?? false)
            || m.findings.contains { $0.level == .high }
            || m.snap.thermal == .serious || m.snap.thermal == .critical
    }

    /// Un fotogramma avanti, poi si riprogramma: l'intervallo dipende dalla CPU in quel momento.
    private func advance() {
        var skip = 1
        var interval = Self.interval(cpu)
        if stuttering {
            // Passo irregolare: ogni tanto si inchioda, ogni tanto salta due fotogrammi.
            let r = Double.random(in: 0..<1)
            if r < 0.25 { interval += Double.random(in: 0.2...0.6) } else if r < 0.45 { skip = 3 }
        }
        frame = (frame + skip) % CatArt.frameCount
        if frame < composed.count { item?.button?.image = composed[frame] }
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in self?.advance() }
        t.tolerance = interval / 20
        RunLoop.main.add(t, forMode: .common)
        step = t
    }

    // MARK: - Immagine

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    private static let gap: CGFloat = 3
    private static let textWidth = ceil(("100%" as NSString).size(withAttributes: [.font: font]).width)
    private static let width = CatArt.size.width + gap + textWidth + 2

    /// CPU, oppure i watt quando il Mac va a batteria. Ricompone i fotogrammi solo se il testo cambia.
    private func refreshText() {
        let m = Monitor.shared
        let t = m.snap.battery.map { $0.onAC ? nil : "\(Int($0.dischargeWatts.rounded())) W" } ?? nil
        let new = t ?? pct(cpu)
        guard new != text || composed.isEmpty else { return }
        text = new
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.black]
        let str = text as NSString
        let size = str.size(withAttributes: attrs)
        composed = CatArt.frames.map { cat in
            let img = NSImage(size: NSSize(width: Self.width, height: CatArt.size.height), flipped: false) { r in
                cat.draw(in: NSRect(origin: .zero, size: CatArt.size))
                str.draw(at: NSPoint(x: CatArt.size.width + Self.gap, y: (r.height - size.height) / 2), withAttributes: attrs)
                return true
            }
            img.isTemplate = true
            return img
        }
        item?.button?.image = composed[frame]
        item?.button?.setAccessibilityLabel("Pitstop, CPU \(text)")
    }

    /// Clic sul gatto: lo stesso pannello che mostra l'icona classica.
    @objc private func openMenu() {
        guard let b = item?.button else { return }
        if let p = popover, p.isShown { p.performClose(nil); return }
        let p = popover ?? {
            let p = NSPopover()
            p.behavior = .transient
            p.animates = false
            p.contentViewController = NSHostingController(rootView: MenuView())
            return p
        }()
        popover = p
        NSApp.activate(ignoringOtherApps: true)
        p.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
    }

    /// Da 8 fotogrammi al secondo a riposo (un passo ogni 2 s) fino a 30 a CPU piena.
    static func interval(_ cpu: Double) -> Double {
        1 / (8 + 22 * (min(max(cpu, 0), 100) / 100).squareRoot())
    }
}

/// Etichetta classica della barra dei menu, usata quando il gatto è spento.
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
