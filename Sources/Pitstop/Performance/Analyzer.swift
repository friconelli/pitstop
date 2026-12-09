import AppKit
import IOKit.pwr_mgt

struct Target: Hashable { let pid: Int32; let start: UInt64 }

enum Fix {
    case kill([Target])          // chiusura di processi dell'utente
    case quit([pid_t])           // uscita normale: l'app può chiedere di salvare
    case shutdownSimulators
    case emptyTrash              // irreversibile: mai tra quelli di "Alleggerisci"
    case openURL(String)         // apre Impostazioni o simili
    case show(String)            // porta a una pagina di Pitstop
    case advice                  // solo informazione
}

struct Finding: Identifiable {
    enum Level: Int { case high, medium, info }
    let id: String
    let level: Level
    let symbol: String
    let title: String
    let detail: String
    let button: String
    let fix: Fix
    /// Scelto in automatico da "Alleggerisci": solo quando chiuderlo non fa perdere lavoro.
    var safe = false
    var actionable: Bool { if case .advice = fix { return false } else { return true } }
    /// Si può spuntare e chiudere insieme agli altri con "Alleggerisci".
    var selectable: Bool {
        switch fix {
        case .kill, .quit, .shutdownSimulators: return true
        default: return false
        }
    }
}

struct Consumer: Identifiable {
    let id: String
    let name: String
    let icon: NSImage?
    var procs: [Proc]
    var cpu = 0.0, gpu = 0.0
    var memory: UInt64 = 0
    let fix: Fix
    var actionable: Bool { if case .advice = fix { return false } else { return true } }
    var quits: Bool { if case .quit = fix { return true } else { return false } }
}

func ageText(_ s: Double) -> String {
    func f(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
    if s >= 86400 { return f(Int(s / 86400), "giorno", "giorni") }
    if s >= 3600 { return f(Int(s / 3600), "ora", "ore") }
    return f(max(1, Int(s / 60)), "minuto", "minuti")
}

func memText(_ b: UInt64) -> String {
    let gb = Double(b) / 1_073_741_824
    return gb >= 1 ? String(format: "%.1f GB", locale: Locale(identifier: "it_IT"), gb) : "\(b / 1_048_576) MB"
}

func pct(_ v: Double) -> String { "\(Int(v.rounded()))%" }

/// Informazioni lente da ottenere, aggiornate ogni 30 secondi.
struct SlowInfo {
    var launchdPids: Set<Int32>?
    var dockerIdle = false
    var assertions: [(pid: Int32, name: String, seconds: Double)] = []
    var timeMachine = false
    var trash: Int64?

    static func load(_ s: Snapshot) -> SlowInfo {
        var i = SlowInfo()
        if let out = runTool("/bin/launchctl", ["list"]) {
            i.launchdPids = Set(out.split(separator: "\n").compactMap { Int32($0.split(separator: "\t").first ?? "") })
        }
        if s.procs.contains(where: { $0.path.hasPrefix("/Applications/Docker.app/") }),
           let docker = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker"]
            .first(where: FileManager.default.isExecutableFile),
           let out = runTool(docker, ["ps", "-q"]) {
            i.dockerIdle = out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if let out = runTool("/usr/bin/tmutil", ["status"]) { i.timeMachine = out.contains("Running = 1") }
        var dict: Unmanaged<CFDictionary>?
        if IOPMCopyAssertionsByProcess(&dict) == kIOReturnSuccess,
           let d = dict?.takeRetainedValue() as? [NSNumber: [[String: Any]]] {
            for (pid, list) in d {
                for a in list {
                    let type = a["AssertType"] as? String ?? ""
                    guard ["PreventUserIdleSystemSleep", "NoIdleSleepAssertion", "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion", "PreventSystemSleep"].contains(type) else { continue }
                    let start = a["AssertStartWhen"] as? Date ?? Date()
                    i.assertions.append((pid.int32Value, a["AssertName"] as? String ?? type, -start.timeIntervalSinceNow))
                }
            }
        }
        return i
    }
}

enum Analyzer {
    static let runtimes: Set<String> = ["node", "npm", "bun", "deno", "python", "python3", "ruby", "php", "esbuild", "tsserver", "Python"]
    static let devHints = ["next", "vite", "webpack", "jest", "npm ", "pnpm", "yarn", "astro", "nuxt", "gulp", "parcel", "turbo", "http.server", " dev", "serve", "artisan", "rails"]
    static let browsers = ["Google Chrome.app", "Dia.app", "Arc.app", "Microsoft Edge.app", "Brave Browser.app"]
    static let neverQuit: Set<String> = ["com.apple.finder", Bundle.main.bundleIdentifier ?? "com.federicomancinelli.pitstop"]

    /// Accorciabile solo per le prove (PITSTOP_MIN_AGE).
    static let minAge = ProcessInfo.processInfo.environment["PITSTOP_MIN_AGE"].flatMap(Double.init) ?? 3600

    static func isRuntime(_ p: Proc) -> Bool {
        runtimes.contains(p.name) || p.name.hasPrefix("python3.") || p.name.hasPrefix("php8")
    }

    static func tree(_ root: Proc, _ kids: [Int32: [Proc]]) -> [Proc] {
        var out = [root], seen: Set<Int32> = [root.pid], i = 0
        while i < out.count {
            for k in kids[out[i].pid] ?? [] where seen.insert(k.pid).inserted { out.append(k) }
            i += 1
        }
        return out
    }

    static func project(_ p: Proc) -> String {
        guard let dir = workingDirectory(p.pid), dir != "/", dir != NSHomeDirectory() else { return p.name }
        return (dir as NSString).lastPathComponent
    }

    static func targets(_ procs: [Proc]) -> [Target] {
        procs.filter { $0.isMine && !$0.isSystem && $0.start > 0 && $0.pid > 1 && $0.pid != getpid() }
            .map { Target(pid: $0.pid, start: $0.start) }
    }

    /// Server di sviluppo il cui terminale non c'è più: figli di launchd, ma non avviati da launchd.
    static func orphans(_ s: Snapshot, _ slow: SlowInfo, _ kids: [Int32: [Proc]]) -> [(root: Proc, all: [Proc])] {
        guard let managed = slow.launchdPids else { return [] }
        return s.procs.filter { p in
            p.ppid == 1 && p.isMine && p.age > minAge && !managed.contains(p.pid) && isRuntime(p)
                && p.bundlePath == nil && !p.path.hasPrefix("/Applications/MAMP")
                && !p.args.contains("pm2") && !p.args.contains("God Daemon")
                && devHints.contains { p.args.contains($0) }
        }.map { ($0, tree($0, kids)) }
    }

    static func groups(_ s: Snapshot, apps: [NSRunningApplication]) -> [Consumer] {
        var byBundle: [String: NSRunningApplication] = [:]
        for a in apps where a.activationPolicy == .regular {
            if let p = a.bundleURL?.path, byBundle[p] == nil { byBundle[p] = a }
        }
        var buckets: [String: [Proc]] = [:]
        for p in s.procs {
            let key = p.bundlePath ?? (isRuntime(p) ? "pid:\(p.pid)" : "nome:\(p.isSystem):\(p.name)")
            buckets[key, default: []].append(p)
        }
        return buckets.map { key, procs in
            let app = byBundle[key]
            let name: String, fix: Fix
            if let app {
                name = app.localizedName ?? key
                fix = neverQuit.contains(app.bundleIdentifier ?? "") ? .advice : .quit([app.processIdentifier])
            } else if key.hasPrefix("pid:") {
                name = "\(procs[0].name) · \(project(procs[0]))"
                fix = targets(procs).isEmpty ? .advice : .kill(targets(procs))
            } else {
                name = key.hasPrefix("/") ? ((key as NSString).lastPathComponent as NSString).deletingPathExtension : procs[0].name
                let t = targets(procs)
                fix = t.isEmpty || key.hasSuffix("/Pitstop.app") ? .advice : .kill(t)
            }
            return Consumer(id: key, name: name, icon: app?.icon, procs: procs,
                         cpu: procs.reduce(0) { $0 + $1.cpu }, gpu: procs.reduce(0) { $0 + $1.gpu },
                         memory: procs.reduce(0) { $0 + $1.memory }, fix: fix)
        }
    }

    static func findings(_ s: Snapshot, _ slow: SlowInfo, _ groups: [Consumer]) -> [Finding] {
        var out: [Finding] = []
        let kids = Dictionary(grouping: s.procs, by: \.ppid)
        var used: Set<Int32> = []

        for o in orphans(s, slow, kids) {
            let cpu = o.all.reduce(0) { $0 + $1.cpu }, mem = o.all.reduce(0) { $0 + $1.memory }
            used.formUnion(o.all.map(\.pid))
            let hot = cpu >= 25
            out.append(Finding(id: "orfano:\(o.root.pid):\(o.root.start)", level: hot ? .high : .medium, symbol: "terminal",
                title: "Server di sviluppo dimenticato: \(project(o.root))",
                detail: "Acceso da \(ageText(o.root.age)), il terminale che l'ha avviato non c'è più. Usa \(pct(cpu)) di un core e \(memText(mem))."
                    + (hot ? "" : " Consuma poco: chiudilo se non ti serve."),
                button: "Chiudi", fix: .kill(targets(o.all)), safe: hot))
        }

        for p in s.procs where !used.contains(p.pid) && !p.isSystem && p.bundlePath == nil && p.pid != getpid() {
            // Bloccato: forte adesso e forte in media da quando è nato.
            guard p.cpu > 60, p.age > 3600, p.cpuTime / p.age > 0.5, p.start > 0 else { continue }
            out.append(Finding(id: "bloccato:\(p.pid):\(p.start)", level: .high, symbol: "flame",
                title: "Processo sotto sforzo da \(ageText(p.age)): \(isRuntime(p) ? project(p) : p.name)",
                detail: "Usa \(pct(p.cpu)) di un core. Potrebbe essere bloccato, oppure un lavoro lungo ancora in corso: controlla prima di chiuderlo.",
                button: "Chiudi", fix: .kill(targets([p]))))
        }

        for p in s.procs where p.isMine && p.cpu > 20 && p.age > 120 && p.args.contains("--type=renderer") && !p.args.contains("--extension-process") {
            guard let b = p.bundlePath.map({ ($0 as NSString).lastPathComponent }), browsers.contains(b) else { continue }
            out.append(Finding(id: "scheda:\(p.pid):\(p.start)", level: .medium, symbol: "safari",
                title: "Scheda pesante in \((b as NSString).deletingPathExtension)",
                detail: "Usa \(pct(p.cpu)) di un core, aperta da \(ageText(p.age)) (processo \(p.pid) nel Task Manager del browser). Chiudendola la pagina si interrompe: ricaricandola torna, ma perdi ciò che stavi scrivendo.",
                button: "Ferma scheda", fix: .kill(targets([p]))))
        }

        for g in groups where g.quits && !g.id.hasSuffix("/Docker.app") {
            var why: [String] = []
            if g.cpu > 50 { why.append("\(pct(g.cpu)) di un core") }
            if g.gpu > 20 { why.append("\(pct(g.gpu)) della GPU") }
            if g.memory > 4 << 30 { why.append("\(memText(g.memory)) di RAM") }
            guard !why.isEmpty else { continue }
            out.append(Finding(id: "app:\(g.id)", level: .medium, symbol: "app.dashed", title: "\(g.name) consuma molto",
                detail: "Sta usando " + why.joined(separator: ", ") + ". Esci dall'app se non ti serve: se hai modifiche da salvare te lo chiede.",
                button: "Esci", fix: g.fix))
        }

        if slow.dockerIdle, let d = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.docker.docker" }) {
            out.append(Finding(id: "docker", level: .medium, symbol: "cube.box", title: "Docker acceso senza container",
                detail: "La macchina virtuale occupa memoria ma non sta eseguendo niente.",
                button: "Esci da Docker", fix: .quit([d.processIdentifier])))
        }

        if s.procs.contains(where: { $0.name == "launchd_sim" }) {
            out.append(Finding(id: "simulatori", level: .medium, symbol: "iphone", title: "Simulatore iOS acceso",
                detail: "Un simulatore di Xcode sta girando in sottofondo.", button: "Spegni", fix: .shutdownSimulators))
        }

        if s.pressure >= 2 || s.swap > 6 << 30 {
            out.append(Finding(id: "ram", level: s.pressure >= 4 ? .high : .medium, symbol: "memorychip", title: "Memoria sotto pressione",
                detail: "\(memText(s.memUsed)) occupati su \(memText(s.memTotal)), più \(memText(s.swap)) sul disco. Si libera chiudendo le app in cima all'elenco RAM.",
                button: "", fix: .advice))
        }

        for (pid, list) in Dictionary(grouping: slow.assertions, by: \.pid) {
            guard let p = s.procs.first(where: { $0.pid == pid }), !p.isSystem, p.path != "/usr/bin/caffeinate",
                  let a = list.max(by: { $0.seconds < $1.seconds }), a.seconds > 3600 else { continue }
            let name = p.bundlePath.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? p.name
            out.append(Finding(id: "veglia:\(pid)", level: .info, symbol: "cup.and.saucer", title: "\(name) impedisce lo stop",
                detail: "Da \(ageText(a.seconds)) non lascia addormentare il Mac (“\(a.name)”).", button: "", fix: .advice))
        }

        if s.uptime > 14 * 86400 {
            out.append(Finding(id: "riavvio", level: .info, symbol: "arrow.clockwise", title: "Mac acceso da \(ageText(s.uptime))",
                detail: "Un riavvio chiude i processi rimasti indietro e svuota la memoria di scambio.", button: "", fix: .advice))
        }

        if s.diskTotal > 0, s.diskFree < 25 << 30 || Double(s.diskFree) / Double(s.diskTotal) < 0.1 {
            out.append(Finding(id: "disco", level: s.diskFree < 10 << 30 ? .high : .medium, symbol: "internaldrive",
                title: "Disco quasi pieno", detail: "Restano \(formatBytes(s.diskFree)) liberi. Con poco spazio macOS rallenta e la memoria di scambio non ha dove andare.",
                button: "Apri Pulizia", fix: .show("disk")))
        }

        switch s.thermal {
        case .serious, .critical:
            out.append(Finding(id: "caldo", level: .high, symbol: "thermometer.high", title: "Il Mac è molto caldo",
                detail: "macOS sta rallentando i processori per raffreddarlo. Chiudi ciò che consuma di più e lascia libere le prese d'aria.",
                button: "", fix: .advice))
        case .fair:
            out.append(Finding(id: "tiepido", level: .info, symbol: "thermometer.medium", title: "Il Mac si sta scaldando",
                detail: "Per ora nessun rallentamento. Se resta così a lungo, guarda chi consuma di più.", button: "", fix: .advice))
        default: break
        }

        if let b = s.battery {
            if !b.onAC, b.percent < 30, !s.lowPower {
                out.append(Finding(id: "risparmio", level: .medium, symbol: "battery.25", title: "Batteria al \(b.percent)%",
                    detail: "Attiva Risparmio energetico: abbassa luminosità e lavoro in sottofondo e allunga l'autonomia.",
                    button: "Impostazioni", fix: .openURL("x-apple.systempreferences:com.apple.Battery-Settings.extension")))
            }
            if b.health > 0, b.health < 80 {
                out.append(Finding(id: "salute", level: .info, symbol: "battery.0", title: "Batteria al \(b.health)% della capacità",
                    detail: "Sotto l'80% Apple considera la batteria da sostituire. In Impostazioni › Batteria trovi lo stato di salute.",
                    button: "Impostazioni", fix: .openURL("x-apple.systempreferences:com.apple.Battery-Settings.extension")))
            }
        }

        var tabs: [String: Int] = [:]
        for p in s.procs where p.isMine && p.args.contains("--type=renderer") && !p.args.contains("--extension-process") {
            if let b = p.bundlePath.map({ ($0 as NSString).lastPathComponent }), browsers.contains(b) {
                tabs[(b as NSString).deletingPathExtension, default: 0] += 1
            }
        }
        if let (browser, n) = tabs.max(by: { $0.value < $1.value }), n >= 30 {
            let mem = s.procs.filter { $0.bundlePath?.hasSuffix("/\(browser).app") == true }.reduce(0) { $0 + $1.memory }
            out.append(Finding(id: "schede", level: .info, symbol: "square.on.square", title: "Circa \(n) schede aperte in \(browser)",
                detail: "Insieme occupano \(memText(mem)). Ogni scheda tiene memoria anche se non la guardi: chiudi quelle che non servono.",
                button: "", fix: .advice))
        }

        let spotlight = s.procs.filter { ["mds_stores", "mdworker", "mdworker_shared", "mds"].contains($0.name) }.reduce(0) { $0 + $1.cpu }
        if spotlight > 40 {
            out.append(Finding(id: "spotlight", level: .info, symbol: "magnifyingglass", title: "Spotlight sta indicizzando",
                detail: "Usa \(pct(spotlight)) di un core per aggiornare la ricerca. È temporaneo: di solito finisce da solo in pochi minuti.",
                button: "", fix: .advice))
        }
        if slow.timeMachine {
            out.append(Finding(id: "timemachine", level: .info, symbol: "clock.arrow.circlepath", title: "Backup di Time Machine in corso",
                detail: "Può rallentare disco e CPU finché non finisce. Non interromperlo.", button: "", fix: .advice))
        }
        if let t = slow.trash, t > 2 << 30 {
            out.append(Finding(id: "cestino", level: .info, symbol: "trash", title: "Il Cestino occupa \(formatBytes(t))",
                detail: "Sono file che hai già scelto di eliminare. Svuotarlo è definitivo.", button: "Svuota", fix: .emptyTrash))
        }

        return out.sorted { ($0.level.rawValue, $0.id) < ($1.level.rawValue, $1.id) }
    }
}

enum Fixer {
    /// Restituisce nil se riuscito, altrimenti cosa non ha funzionato. Non va chiamato sul thread principale.
    static func apply(_ fix: Fix) -> String? {
        switch fix {
        case .advice: return nil
        case .kill(let targets):
            func alive() -> [Target] { targets.filter { $0.start > 0 && startTime($0.pid) == $0.start } }
            alive().forEach { kill($0.pid, SIGTERM) }
            if wait(4, until: { alive().isEmpty }) { return nil }
            alive().forEach { kill($0.pid, SIGKILL) }
            return wait(2, until: { alive().isEmpty }) ? nil : "un processo non si è chiuso"
        case .quit(let pids):
            let apps = pids.compactMap { NSRunningApplication(processIdentifier: $0) }
            apps.forEach { $0.terminate() }
            return wait(10, until: { apps.allSatisfy { kill($0.processIdentifier, 0) != 0 } })
                ? nil : "l'app è ancora aperta, forse chiede di salvare"
        case .shutdownSimulators:
            return runTool("/usr/bin/xcrun", ["simctl", "shutdown", "all"], timeout: 30) == nil ? "non sono riuscito a spegnere il simulatore" : nil
        case .emptyTrash:
            var err: NSDictionary?
            NSAppleScript(source: "tell application \"Finder\" to empty trash")?.executeAndReturnError(&err)
            return err == nil ? nil : "il Finder non ha svuotato il Cestino"
        case .openURL(let u):
            DispatchQueue.main.async { if let url = URL(string: u) { NSWorkspace.shared.open(url) } }
            return nil
        case .show(let page):
            DispatchQueue.main.async { Monitor.shared.navigate = page }
            return nil
        }
    }

    private static func wait(_ seconds: Double, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            usleep(200_000)
        }
        return done()
    }
}
