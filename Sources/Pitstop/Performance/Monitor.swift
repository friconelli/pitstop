import AppKit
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

    private init() {
        tick()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.tick() }
        schedule()
    }

    /// Veloce solo mentre qualcuno guarda: un'app contro i consumi non deve consumare.
    func setVisible(_ who: String, _ on: Bool) {
        if on { visible.insert(who) } else { visible.remove(who) }
        schedule()
        if on { tick() }
    }

    private func schedule() {
        timer?.invalidate()
        // Finestra o menu aperti: 3 s. Solo la vista compatta: 5 s. Niente in vista: 30 s.
        let every = visible.subtracting(["compatta"]).isEmpty ? (visible.isEmpty ? 30.0 : 5.0) : 3.0
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = every / 5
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
