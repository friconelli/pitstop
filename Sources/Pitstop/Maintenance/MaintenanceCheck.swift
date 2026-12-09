import AppKit
import IOKit

/// Un controllo di manutenzione: stato, spiegazione e, se c'è, cosa fare.
struct MaintenanceCheck: Identifiable {
    enum Status: Int, Comparable {
        case warn, todo, info, ok
        static func < (a: Status, b: Status) -> Bool { a.rawValue < b.rawValue }
    }
    enum Area: String, CaseIterable {
        case battery = "Batteria", updates = "Aggiornamenti", backup = "Backup", security = "Sicurezza", disk = "Disco", system = "Sistema"
        var symbol: String {
            switch self {
            case .battery: return "battery.75"
            case .updates: return "arrow.down.circle"
            case .backup: return "clock.arrow.circlepath"
            case .security: return "lock.shield"
            case .disk: return "internaldrive"
            case .system: return "desktopcomputer"
            }
        }
    }

    let id: String
    let area: Area
    let status: Status
    let title: String
    let detail: String
    var button = ""
    var fix: Fix = .advice
}

/// Dati sulla batteria letti dal registro di sistema, più di quelli che servono alle prestazioni.
struct BatteryDetails {
    var health = 0, cycles = 0, designCycles = 1000, percent = 0
    var temperature: Double?     // °C
    var adapterWatts: Int?
    var onAC = true
    var failure = false

    static func read() -> BatteryDetails? {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        func prop(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(svc, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
        func num(_ k: String) -> NSNumber? { prop(k) as? NSNumber }
        var b = BatteryDetails()
        b.percent = num("CurrentCapacity")?.intValue ?? 0
        b.cycles = num("CycleCount")?.intValue ?? 0
        if let d = num("DesignCycleCount9C")?.intValue, d > 0 { b.designCycles = d }
        b.onAC = num("ExternalConnected")?.boolValue ?? true
        if let d = num("DesignCapacity")?.doubleValue, let m = num("NominalChargeCapacity")?.doubleValue, d > 0 {
            b.health = Int((m / d * 100).rounded())
        }
        if let t = num("Temperature")?.doubleValue, t > 0 { b.temperature = t / 100 }
        if b.onAC, let a = prop("AdapterDetails") as? [String: Any], let w = (a["Watts"] as? NSNumber)?.intValue, w > 0 { b.adapterWatts = w }
        b.failure = (num("PermanentFailureStatus")?.intValue ?? 0) != 0
        return b
    }
}

enum Maintenance {
    private static let battery = "x-apple.systempreferences:com.apple.Battery-Settings.extension"
    private static let update = "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"
    private static let privacy = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
    private static let network = "x-apple.systempreferences:com.apple.Network-Settings.extension"
    private static let timeMachine = "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension"

    /// Tutti i controlli. Lancia qualche comando di sistema: va chiamato fuori dal thread principale.
    static func run() -> [MaintenanceCheck] {
        var out: [MaintenanceCheck] = []
        if let b = BatteryDetails.read() { out += batteryChecks(b) }
        out += updateChecks()
        out += backupChecks()
        out += securityChecks()
        out += diskChecks()
        out += systemChecks()
        return out
    }

    // MARK: - Batteria

    static func batteryChecks(_ b: BatteryDetails) -> [MaintenanceCheck] {
        var out: [MaintenanceCheck] = []
        let trend = BatteryHistory.record(health: b.health, cycles: b.cycles)

        if b.failure {
            out.append(.init(id: "batt-guasto", area: .battery, status: .warn, title: "La batteria segnala un guasto",
                detail: "Il controller della batteria ha registrato un errore permanente. Portala in assistenza: può spegnersi all'improvviso o gonfiarsi.",
                button: "Impostazioni", fix: .openURL(battery)))
        }
        if b.health > 0 {
            var detail = "Tiene \(theNumber(b.health))% della carica che teneva da nuova."
            if let t = trend { detail += " " + t }
            if b.health < 80 {
                out.append(.init(id: "batt-salute", area: .battery, status: .warn, title: "Batteria consumata: \(b.health)% della capacità",
                    detail: detail + " Sotto l'80% Apple consiglia la sostituzione: l'autonomia cala e il Mac può rallentare sotto sforzo.",
                    button: "Impostazioni", fix: .openURL(battery)))
            } else {
                out.append(.init(id: "batt-salute", area: .battery, status: .ok, title: "Salute della batteria: \(b.health)%", detail: detail))
            }
        }
        if b.cycles > 0 {
            let share = Double(b.cycles) / Double(b.designCycles)
            out.append(.init(id: "batt-cicli", area: .battery, status: share > 0.8 ? .todo : .ok,
                title: "\(b.cycles) cicli di ricarica su \(b.designCycles)",
                detail: share > 0.8
                    ? "È vicina al numero di cicli per cui è progettata: tieni d'occhio la salute e mettila in conto da sostituire."
                    : "Un ciclo è il 100% di carica consumato, anche in più volte. Ne ha davanti ancora molti."))
        }
        if let t = b.temperature {
            let hot = t >= 40
            out.append(.init(id: "batt-temp", area: .battery, status: hot ? .todo : .ok,
                title: "Batteria a \(Int(t.rounded())) °C",
                detail: hot
                    ? "Il calore è ciò che la consuma di più. Non lasciare il Mac al sole o sul letto, togli le custodie mentre carica e chiudi ciò che lo fa lavorare."
                    : "Temperatura nella norma (il calore è ciò che consuma di più una batteria)."))
        }
        if b.onAC, b.percent >= 95 {
            out.append(.init(id: "batt-carica", area: .battery, status: .info, title: "Sempre collegato alla corrente?",
                detail: "Va bene, ma restare al 100% a lungo la invecchia prima. Controlla che \"Ricarica ottimizzata\" sia attiva in Impostazioni › Batteria › Stato della batteria: macOS si ferma all'80% finché non serve il pieno.",
                button: "Impostazioni", fix: .openURL(battery)))
        }
        if let w = b.adapterWatts, w < 30 {
            out.append(.init(id: "batt-alimentatore", area: .battery, status: .info, title: "Alimentatore da \(w) W",
                detail: "Carica lentamente e sotto sforzo può non bastare: la batteria si scarica anche se è collegato. Usa quello originale del Mac."))
        }
        out.append(.init(id: "batt-abitudini", area: .battery, status: .info, title: "Buone abitudini",
            detail: "Non serve scaricarla fino a zero né \"calibrarla\". Se riponi il Mac per settimane lascialo intorno al 50%. Evita di usarlo sotto carico pesante mentre è molto caldo."))
        return out
    }

    // MARK: - Aggiornamenti

    static func updateChecks() -> [MaintenanceCheck] {
        guard let su = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.SoftwareUpdate.plist") as? [String: Any] else { return [] }
        var out: [MaintenanceCheck] = []
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        var pending: [String] = [], upgrades: [String] = []
        for u in su["RecommendedUpdates"] as? [[String: Any]] ?? [] {
            guard let n = u["Display Name"] as? String else { continue }
            let v = u["Display Version"] as? String ?? ""
            let name = v.isEmpty || n.contains(v) ? n : "\(n) \(v)"
            // Un macOS di versione maggiore è un salto facoltativo, non una correzione.
            if n.hasPrefix("macOS"), let m = Int(v.split(separator: ".").first ?? ""), m > major {
                upgrades.append(name)
            } else {
                pending.append(name)
            }
        }
        if !upgrades.isEmpty {
            out.append(.init(id: "agg-nuovo", area: .updates, status: .info, title: "Disponibile \(upgrades.joined(separator: ", "))",
                detail: "Una nuova versione di macOS è facoltativa: prima di passarci controlla che le app che usi per lavoro siano compatibili, e fai un backup.",
                button: "Dettagli", fix: .openURL(update)))
        }
        if pending.isEmpty {
            out.append(.init(id: "agg-mancanti", area: .updates, status: .ok, title: "Sistema aggiornato",
                detail: "macOS \(ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: "")), nessun aggiornamento in attesa."))
        } else {
            out.append(.init(id: "agg-mancanti", area: .updates, status: .todo,
                title: pending.count == 1 ? "Un aggiornamento da installare" : "\(pending.count) aggiornamenti da installare",
                detail: pending.joined(separator: ", ") + ". Contengono correzioni di sicurezza: installali quando puoi riavviare.",
                button: "Aggiorna", fix: .openURL(update)))
        }
        let security = (su["CriticalUpdateInstall"] as? Bool ?? true) && (su["ConfigDataInstall"] as? Bool ?? true)
        if !security {
            out.append(.init(id: "agg-sicurezza", area: .updates, status: .todo, title: "Risposte di sicurezza automatiche spente",
                detail: "Le correzioni urgenti di Apple non si installano da sole. Attiva \"Installa risposte di sicurezza e file di sistema\" in Aggiornamento Software › Aggiornamenti automatici.",
                button: "Impostazioni", fix: .openURL(update)))
        }
        if let last = su["LastSuccessfulDate"] as? Date, -last.timeIntervalSinceNow > 14 * 86400 {
            out.append(.init(id: "agg-controllo", area: .updates, status: .todo, title: "Nessun controllo degli aggiornamenti da \(ageText(-last.timeIntervalSinceNow))",
                detail: "macOS di solito controlla da solo ogni giorno. Aprendo Aggiornamento Software il controllo riparte.",
                button: "Controlla", fix: .openURL(update)))
        }
        return out
    }

    // MARK: - Backup

    static func backupChecks() -> [MaintenanceCheck] {
        let dests = run("/usr/bin/tmutil", ["destinationinfo"]) ?? ""
        if dests.contains("No destinations configured") || !dests.contains("Name") {
            return [.init(id: "backup", area: .backup, status: .todo, title: "Nessun backup di Time Machine",
                detail: "iCloud Drive sincronizza alcuni file ma non è un backup: se elimini qualcosa sparisce anche lì, e app e impostazioni non ci sono. Collega un disco esterno e attiva Time Machine.",
                button: "Time Machine", fix: .openURL(timeMachine))]
        }
        guard let last = lastBackup() else {
            return [.init(id: "backup", area: .backup, status: .info, title: "Time Machine è attivo",
                detail: "Non riesco a leggere la data dell'ultimo backup (il disco non è collegato, o Pitstop non ha accesso completo al disco). Controllala in Impostazioni.",
                button: "Time Machine", fix: .openURL(timeMachine))]
        }
        let age = -last.timeIntervalSinceNow
        if age > 14 * 86400 {
            return [.init(id: "backup", area: .backup, status: .todo, title: "Ultimo backup \(ageText(age)) fa",
                detail: "Collega il disco di Time Machine: tutto ciò che hai fatto da allora non è protetto.",
                button: "Time Machine", fix: .openURL(timeMachine))]
        }
        return [.init(id: "backup", area: .backup, status: .ok, title: "Ultimo backup \(ageText(age)) fa", detail: "Time Machine è attivo e aggiornato.")]
    }

    private static func lastBackup() -> Date? {
        if let tm = NSDictionary(contentsOfFile: "/Library/Preferences/com.apple.TimeMachine.plist") as? [String: Any],
           let d = (tm["Destinations"] as? [[String: Any]])?.compactMap({ ($0["SnapshotDates"] as? [Date])?.max() }).max() {
            return d
        }
        // Percorso come …/2026-12-01-123456.backup
        guard let path = run("/usr/bin/tmutil", ["latestbackup"], timeout: 8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let r = path.range(of: #"\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f.date(from: String(path[r]))
    }

    // MARK: - Sicurezza

    static func securityChecks() -> [MaintenanceCheck] {
        var out: [MaintenanceCheck] = []
        if let fv = run("/usr/bin/fdesetup", ["isactive"]) {
            let on = fv.contains("true")
            out.append(.init(id: "filevault", area: .security, status: on ? .ok : .todo, title: on ? "FileVault attivo" : "FileVault spento",
                detail: on ? "Il disco è cifrato: se perdi il Mac nessuno può leggere i tuoi file."
                    : "Il disco non è cifrato: chi prende il Mac può leggere i tuoi file anche senza la password. Attivalo in Privacy e sicurezza.",
                button: on ? "" : "Impostazioni", fix: on ? .advice : .openURL(privacy)))
        }
        if let fw = run("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"]) {
            let on = !fw.contains("disabled")
            out.append(.init(id: "firewall", area: .security, status: on ? .ok : .info, title: on ? "Firewall attivo" : "Firewall spento",
                detail: on ? "Blocca le connessioni in entrata non autorizzate."
                    : "Sulla rete di casa conta poco, ma sulle reti Wi-Fi pubbliche (bar, treni, alberghi) è meglio attivarlo: Impostazioni › Rete › Firewall.",
                button: on ? "" : "Impostazioni", fix: on ? .advice : .openURL(network)))
        }
        if let sip = run("/usr/bin/csrutil", ["status"]), sip.contains("disabled") {
            out.append(.init(id: "sip", area: .security, status: .warn, title: "Protezione dell'integrità di sistema spenta",
                detail: "SIP impedisce ai programmi di modificare macOS. Se non l'hai spenta tu di proposito, riattivala dalla modalità di recupero con `csrutil enable`."))
        }
        if let gk = run("/usr/sbin/spctl", ["--status"]), gk.contains("disabled") {
            out.append(.init(id: "gatekeeper", area: .security, status: .warn, title: "Gatekeeper spento",
                detail: "Il Mac apre qualunque app senza controllarne la provenienza. Riattivalo con `sudo spctl --master-enable`.",
                button: "Impostazioni", fix: .openURL(privacy)))
        }
        return out
    }

    // MARK: - Disco

    static func diskChecks() -> [MaintenanceCheck] {
        var out: [MaintenanceCheck] = []
        if let info = run("/usr/sbin/diskutil", ["info", "disk0"]),
           let line = info.split(separator: "\n").first(where: { $0.contains("SMART Status") }) {
            let state = line.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            let ok = state == "Verified"
            out.append(.init(id: "smart", area: .disk, status: ok ? .ok : .warn,
                title: ok ? "Disco interno in salute" : "Il disco interno segnala problemi (\(state))",
                detail: ok ? "Il controllo SMART non rileva guasti."
                    : "Fai subito un backup di ciò che ti serve e porta il Mac in assistenza: un disco che segnala errori può smettere di funzionare."))
        }
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if let v = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
           let free = v.volumeAvailableCapacityForImportantUsage, let total = v.volumeTotalCapacity, total > 0 {
            let share = Double(free) / Double(total)
            let low = free < 25 << 30 || share < 0.15
            out.append(.init(id: "spazio", area: .disk, status: low ? .todo : .ok,
                title: "\(formatBytes(free)) liberi su \(formatBytes(Int64(total)))",
                detail: low ? "macOS lavora meglio con almeno il 15% libero: serve per la memoria di scambio, gli aggiornamenti e le cache."
                    : "Spazio sufficiente per aggiornamenti e memoria di scambio.",
                button: low ? "Apri Pulizia" : "", fix: low ? .show("disk") : .advice))
        }
        let downloads = home.appendingPathComponent("Downloads")
        if let du = run("/usr/bin/du", ["-sk", downloads.path], timeout: 10),
           let kb = Int64(du.split(separator: "\t").first ?? ""), kb > 5 << 20 {
            out.append(.init(id: "download", area: .disk, status: .info, title: "Download occupa \(formatBytes(kb * 1024))",
                detail: "Installer, archivi e file già usati si accumulano lì. Dai un'occhiata ai più grandi.",
                button: "File grandi", fix: .show("largeFiles")))
        }
        return out
    }

    // MARK: - Sistema

    static func systemChecks() -> [MaintenanceCheck] {
        var out: [MaintenanceCheck] = []
        var boot = timeval(), size = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 {
            let up = Date().timeIntervalSince1970 - Double(boot.tv_sec)
            let long = up > 7 * 86400
            out.append(.init(id: "riavvio", area: .system, status: long ? .todo : .ok,
                title: long ? "Acceso da \(ageText(up)) senza riavvio" : "Riavviato \(ageText(up)) fa",
                detail: long ? "Un riavvio ogni settimana o due chiude i processi rimasti indietro, svuota la memoria di scambio e completa gli aggiornamenti in sospeso."
                    : "Bene: un riavvio ogni tanto tiene il sistema leggero."))
        }
        out.append(.init(id: "avvio", area: .system, status: .info, title: "Elementi di avvio",
            detail: "Ogni programma che parte da solo occupa memoria e allunga l'accensione. Ogni tanto controlla che servano ancora.",
            button: "Controlla", fix: .show("startup")))
        out.append(.init(id: "pulizia-fisica", area: .system, status: .info, title: "Pulizia fisica",
            detail: "Ogni qualche mese soffia via la polvere dalle prese d'aria e pulisci schermo e tastiera con un panno appena umido, a Mac spento. Meno polvere vuol dire ventole più silenziose e meno calore."))
        return out
    }

    // MARK: -

    /// Come `runTool`, ma restituisce l'output anche quando il comando esce con errore (tmutil lo fa spesso).
    private static func run(_ path: String, _ args: [String], timeout: Double = 5) -> String? {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.environment = ["LC_ALL": "C", "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        return String(decoding: data, as: UTF8.self)
    }
}

/// Articolo davanti a una percentuale: "l'88%", "il 92%".
func theNumber(_ n: Int) -> String {
    let s = String(n)
    return s.hasPrefix("8") || s == "1" || s == "11" || (s.hasPrefix("11") && s.count == 3) ? "l'\(s)" : "il \(s)"
}

/// Una lettura al giorno della salute della batteria, per stimare quanto cala nel tempo.
enum BatteryHistory {
    private static let key = "batteryHistory"

    /// Salva la lettura di oggi e restituisce una frase sull'andamento, se ci sono abbastanza dati.
    static func record(health: Int, cycles: Int) -> String? {
        guard health > 0 else { return nil }
        let d = UserDefaults.standard
        var list = d.array(forKey: key) as? [[String: Double]] ?? []
        let now = Date().timeIntervalSince1970
        if let last = list.last?["t"], now - last < 86400 {
            // Già registrata oggi.
        } else {
            list.append(["t": now, "h": Double(health), "c": Double(cycles)])
            d.set(Array(list.suffix(400)), forKey: key)
        }
        guard let first = list.first, let ft = first["t"], let fh = first["h"], let fc = first["c"] else { return nil }
        let days = (now - ft) / 86400
        guard days >= 60 else { return nil }
        let perYear = (fh - Double(health)) / days * 365
        let cyclesPerMonth = (Double(cycles) - fc) / days * 30
        var s = "Negli ultimi \(Int(days / 30)) mesi ha fatto circa \(Int(cyclesPerMonth.rounded())) cicli al mese"
        if perYear >= 1 {
            s += " e perde circa \(Int(perYear.rounded()))% all'anno"
            if health > 80 { s += ": a questo ritmo arriva all'80% fra circa \(max(1, Int((Double(health - 80) / perYear).rounded()))) anni" }
        }
        return s + "."
    }
}
