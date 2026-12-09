import AppKit
import Combine
import SwiftUI
import UserNotifications

/// Una misura nel tempo, per il grafico.
struct Reading: Identifiable {
    let date: Date
    let watts: Double
    let onBattery: Bool
    let cpu, gpu, mem: Double
    var id: Date { date }
}

final class Monitor: ObservableObject {
    static let shared = Monitor()

    @Published var snap = Snapshot()
    @Published var groups: [Consumer] = []
    @Published var findings: [Finding] = []
    @Published var selected: Set<String> = []
    @Published var ready = false
    @Published var working = false
    @Published var result: String?
    @Published var history: [Reading] = []
    /// Pagina da aprire, chiesta da un consiglio ("disk", "ports", ...).
    @Published var navigate: String?

    private let queue = DispatchQueue(label: "pitstop.sampler", qos: .utility)
    private let sampler = Sampler()
    private var slow = SlowInfo()
    private var slowDate = Date.distantPast
    private var trash: (size: Int64?, date: Date) = (nil, .distantPast)
    private var timer: Timer?
    private var seen: Set<String> = []
    private var hotSince: [String: Date] = [:]
    private var notified: Set<String> = []
    private var samples = 0
    private var busy = false
    private var visible: Set<String> = []
    private var every = 0.0
    /// I feed si agganciano a Monitor.shared: non vanno toccati mentre Monitor si sta ancora creando.
    private var started = false

    private init() {
        tick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.tick() }
        schedule()
        // La finestra conta solo se si vede davvero: coperta da altre finestre, ridotta nel Dock
        // o su un'altra scrivania non serve misurare ogni 3 secondi.
        let nc = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSApplication.didBecomeActiveNotification,
                     NSApplication.didResignActiveNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.schedule() }
        }
        started = true
    }

    /// Veloce solo mentre qualcuno guarda: un'app contro i consumi non deve consumare.
    func setVisible(_ who: String, _ on: Bool) {
        if on { visible.insert(who) } else { visible.remove(who) }
        schedule()
        if on { tick() }
    }

    private func schedule() {
        if started { [Self.windowFeed, Self.menuFeed, Self.compactFeed].forEach { $0.catchUp() } }
        var who = visible
        if who.contains("finestra"), !mainWindowOnScreen { who.remove("finestra") }
        // Finestra o menu in primo piano: 3 s. Finestra visibile ma un'altra app attiva: 10 s.
        // Solo la vista compatta: 5 s. Niente in vista: 30 s.
        let next: Double
        if who.contains("menu") || (who.contains("finestra") && NSApp.isActive) { next = 3 }
        else if who.contains("finestra") { next = 10 }
        else if who.contains("compatta") { next = 5 }
        else { next = 30 }
        guard next != every || timer == nil else { return }
        every = next
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: next, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = next / 5
    }

    /// Feed per le viste: SwiftUI ricalcola anche le finestre coperte o chiuse, e la pagina Prestazioni
    /// (grafici ed elenchi) costa più della misura stessa. Ogni vista si aggiorna solo quando si vede.
    static let windowFeed = MonitorFeed { Monitor.shared.mainWindowOnScreen }
    static let menuFeed = MonitorFeed { Monitor.shared.visible.contains("menu") }
    static let compactFeed = MonitorFeed { CompactPanel.shared.isOnScreen }

    var mainWindowOnScreen: Bool {
        NSApp.windows.contains { w in
            !(w is NSPanel) && w.frame.width > 600 && w.isVisible && !w.isMiniaturized && w.occlusionState.contains(.visible)
        }
    }

    func tick() {
        guard !busy else { return }
        busy = true
        queue.async { [self] in
            let s = sampler.sample()
            if -slowDate.timeIntervalSinceNow > 30 {
                slow = SlowInfo.load(s)
                if -trash.date.timeIntervalSinceNow > 600 {
                    let out = runTool("/usr/bin/du", ["-sk", NSHomeDirectory() + "/.Trash"], timeout: 20)
                    trash = (out.flatMap { $0.split(separator: "\t").first }.flatMap { Int64($0) }.map { $0 * 1024 }, Date())
                }
                slow.trash = trash.size
                slowDate = Date()
            }
            let g = Analyzer.groups(s, apps: NSWorkspace.shared.runningApplications)
            let f = Analyzer.findings(s, slow, g)
            DispatchQueue.main.async { self.publish(s, g, f) }
        }
    }

    private func publish(_ s: Snapshot, _ g: [Consumer], _ f: [Finding]) {
        busy = false
        samples += 1
        snap = s
        groups = g
        findings = f
        ready = samples >= 2
        guard ready else { return }
        let ids = Set(f.map(\.id))
        for x in f where x.safe && x.selectable && seen.insert(x.id).inserted { selected.insert(x.id) }
        // Chi non è più "sicuro" non resta selezionato senza che l'utente lo veda.
        selected.formIntersection(ids)
        history.append(Reading(date: s.date, watts: s.battery?.dischargeWatts ?? 0, onBattery: !(s.battery?.onAC ?? true), cpu: s.cpu, gpu: s.gpu,
                               mem: Double(s.memUsed) / Double(s.memTotal) * 100))
        // Ultima mezz'ora.
        history.removeAll { -$0.date.timeIntervalSinceNow > 1800 }
        let hot = f.filter { $0.level == .high && $0.selectable }
        hotSince = hotSince.filter { k, _ in hot.contains { $0.id == k } }
        for x in hot {
            let since = hotSince[x.id] ?? Date()
            hotSince[x.id] = since
            if -since.timeIntervalSinceNow > 180, notified.insert(x.id).inserted { notify(x) }
        }
    }

    private func notify(_ f: Finding) {
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert]) { ok, _ in
            guard ok else { return }
            let n = UNMutableNotificationContent()
            n.title = f.title
            n.body = f.detail
            c.add(UNNotificationRequest(identifier: f.id, content: n, trigger: nil))
        }
    }

    func apply(_ items: [(name: String, fix: Fix)]) {
        guard !working, !items.isEmpty else { return }
        working = true
        result = nil
        let before = snap
        DispatchQueue.global(qos: .userInitiated).async {
            var failed: [String] = []
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: items.count) { i in
                if let e = Fixer.apply(items[i].fix) {
                    lock.lock(); failed.append("\(items[i].name): \(e)"); lock.unlock()
                }
            }
            DispatchQueue.main.async { self.tick() }
            Thread.sleep(forTimeInterval: 7) // due misure, per un confronto onesto
            DispatchQueue.main.async {
                let now = self.snap
                let done = items.count - failed.count
                self.result = (["\(done) \(done == 1 ? "chiuso" : "chiusi") su \(items.count) · CPU da \(pct(before.cpu)) a \(pct(now.cpu)) · GPU da \(pct(before.gpu)) a \(pct(now.gpu)) · RAM da \(memText(before.memUsed)) a \(memText(now.memUsed))"] + failed).joined(separator: "\n")
                self.working = false
                self.queue.async { self.slowDate = .distantPast }
            }
        }
    }
}

/// Inoltra i cambiamenti di Monitor a una vista solo mentre `live()` è vero;
/// se nel frattempo è cambiato qualcosa, la vista si aggiorna appena torna visibile.
final class MonitorFeed: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
    private let live: () -> Bool
    private var stale = false
    private var bag: AnyCancellable?

    init(live: @escaping () -> Bool) {
        self.live = live
        bag = Monitor.shared.objectWillChange.sink { [weak self] _ in self?.changed() }
    }

    private func changed() {
        if live() { objectWillChange.send() } else { stale = true }
    }

    func catchUp() {
        guard stale, live() else { return }
        stale = false
        objectWillChange.send()
    }
}
