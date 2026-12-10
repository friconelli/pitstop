import AppKit
import Foundation

@MainActor
final class NASStore: ObservableObject {
    enum Status: Equatable {
        case idle, connecting, connected
        case failed(String)
    }

    enum Job: Equatable {
        case none, sizes, largeFiles, duplicates, moving, emptying
    }

    struct Message: Identifiable {
        let id = UUID()
        let title: String
        let text: String
    }

    private static let defaults = UserDefaults.standard

    @Published var host: String { didSet { Self.defaults.set(host, forKey: "nas.host") } }
    @Published var user: String { didSet { Self.defaults.set(user, forKey: "nas.user") } }
    @Published var port: String { didSet { Self.defaults.set(port, forKey: "nas.port") } }

    @Published private(set) var status: Status = .idle
    @Published private(set) var info: NASInfo?
    @Published private(set) var volumes: [NASVolume] = []
    @Published private(set) var shares: [NASShare] = []

    @Published private(set) var job: Job = .none
    @Published private(set) var progress = ""
    @Published private(set) var stepDone = 0
    @Published private(set) var stepTotal = 0
    /// Da quando è partito il lavoro in corso.
    @Published private(set) var jobStarted: Date?
    /// Cartella condivisa che si sta misurando.
    @Published private(set) var measuring: String?

    /// Cartella condivisa in cui cercare; nil per tutte quelle leggibili.
    @Published var scope: String?
    @Published var largeMinMB = 500
    @Published var duplicateMinMB = 1

    @Published private(set) var largeFiles: [NASFile] = []
    @Published private(set) var largeSearched = false
    @Published var largeSelection: Set<String> = []

    @Published private(set) var duplicateGroups: [NASDuplicateGroup] = []
    @Published private(set) var duplicatesSearched = false
    @Published var duplicateSelection: Set<String> = []
    /// true se la ricerca è stata interrotta: i risultati sono parziali.
    @Published private(set) var largePartial = false
    @Published private(set) var duplicatesPartial = false
    /// Soglia usata dall'ultima ricerca di file grandi (il Picker può essere già cambiato).
    @Published private(set) var largeSearchedMinMB = 0

    @Published var message: Message?

    private var target: SSHTarget?
    private var task: Task<Void, Never>?
    /// Cambia a ogni connessione e disconnessione: un lavoro partito prima non scrive più i suoi risultati.
    private var generation = 0

    init() {
        host = Self.defaults.string(forKey: "nas.host") ?? ""
        user = Self.defaults.string(forKey: "nas.user") ?? ""
        port = Self.defaults.string(forKey: "nas.port") ?? ""
    }

    var isConnected: Bool { status == .connected }
    var isBusy: Bool { job != .none || status == .connecting }

    private var formTarget: SSHTarget {
        let trimmedPort = port.trimmingCharacters(in: .whitespaces)
        return SSHTarget(
            host: host.trimmingCharacters(in: .whitespaces),
            user: user.trimmingCharacters(in: .whitespaces),
            // Porta vuota: decide ssh (22 o quella di ~/.ssh/config). Una porta non numerica la fa scartare dalla validazione.
            port: trimmedPort.isEmpty ? nil : (Int(trimmedPort) ?? -1)
        )
    }

    /// Il comando per autorizzare la chiave sul NAS, con i dati inseriti.
    var copyIDCommand: String {
        let t = formTarget
        var parts = ["ssh-copy-id"]
        if let p = t.port, p > 0 { parts += ["-p", String(p)] }
        parts.append(t.host.isEmpty ? "utente@nas" : (t.user.isEmpty ? t.host : "\(t.user)@\(t.host)"))
        return parts.joined(separator: " ")
    }

    var accessibleShares: [NASShare] { shares.filter(\.accessible) }

    // MARK: - Connessione

    func connect() {
        task?.cancel()
        let target = formTarget
        if let error = target.validationError {
            status = .failed(error)
            return
        }
        resetResults()
        generation += 1
        let gen = generation
        status = .connecting
        task = Task {
            do {
                let lines = try await SSHClient.run(target, script: NASScripts.info)
                try Task.checkCancellation()
                guard gen == generation else { return }
                parseInfo(lines)
                self.target = target
                status = .connected
            } catch is CancellationError {
                if gen == generation, status == .connecting { status = .idle }
            } catch {
                if gen == generation { status = .failed(error.localizedDescription) }
            }
        }
    }

    /// Spostamenti e svuotamenti non si interrompono a metà.
    var canDisconnect: Bool { job != .moving && job != .emptying }

    func disconnect() {
        guard canDisconnect else { return }
        task?.cancel()
        task = nil
        generation += 1
        target = nil
        status = .idle
        end()
        measuring = nil
        resetResults()
    }

    /// Interrompe la misura o la ricerca in corso; spostamenti e svuotamenti si lasciano finire.
    func cancelJob() {
        guard job == .sizes || job == .largeFiles || job == .duplicates else { return }
        task?.cancel()
    }

    /// Rilegge volumi e cartelle senza toccare i risultati delle ricerche.
    func refresh() {
        guard isConnected, !isBusy, let target else { return }
        let gen = generation
        begin(.sizes, total: 0)
        progress = "Rileggo volumi e cartelle"
        task = Task {
            do {
                let lines = try await SSHClient.run(target, script: NASScripts.info)
                guard gen == generation else { return }
                parseInfo(lines)
                if let scope, !accessibleShares.contains(where: { $0.path == scope }) { self.scope = nil }
                end()
            } catch {
                guard gen == generation else { return }
                end()
                if !(error is CancellationError) { show("Aggiornamento non riuscito", error.localizedDescription) }
            }
        }
    }

    private func resetResults() {
        info = nil
        volumes = []
        shares = []
        largeFiles = []
        largeSelection = []
        largeSearched = false
        duplicateGroups = []
        duplicateSelection = []
        duplicatesSearched = false
        largePartial = false
        duplicatesPartial = false
        scope = nil
    }

    private func parseInfo(_ lines: [String]) {
        let previous = Dictionary(shares.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var hostname = "", whoami = "", dsm: String?
        var vols: [NASVolume] = []
        var found: [NASShare] = []
        for line in lines {
            let f = fields(line)
            switch f.first {
            case "HOST": hostname = f.count > 1 ? f[1] : ""
            case "WHOAMI": whoami = f.count > 1 ? f[1] : ""
            case "DSM": if f.count > 1, !f[1].isEmpty { dsm = f[1] }
            case "VOL":
                guard f.count >= 5, let total = Int64(f[2]), let used = Int64(f[3]), let free = Int64(f[4]) else { continue }
                vols.append(NASVolume(path: f[1], totalKB: total, usedKB: used, freeKB: free))
            case "SHARE":
                guard f.count >= 6, NASPath.isShare("\(f[1])/\(f[2])") else { continue }
                let snaps = Int(f[4]) ?? -1
                var share = NASShare(
                    volume: f[1], name: f[2], hasRecycle: f[3] == "1",
                    snapshots: snaps >= 0 ? snaps : nil, accessible: f[5] == "1"
                )
                // Le misure già fatte restano: rifarle può richiedere molti minuti.
                share.sizeKB = previous[share.path]?.sizeKB
                share.recycleKB = previous[share.path]?.recycleKB
                found.append(share)
            default: break
            }
        }
        info = NASInfo(hostname: hostname.isEmpty ? formTarget.host : hostname, user: whoami, dsmVersion: dsm)
        volumes = vols.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        shares = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Spazio delle cartelle

    /// Misura una cartella condivisa, o tutte quelle leggibili non ancora misurate se `share` è nil.
    /// `du` gira sul NAS, ma su cartelle con milioni di file può richiedere parecchi minuti: per questo è a richiesta.
    func measure(_ share: NASShare? = nil) {
        guard let target, !isBusy else { return }
        let paths: [String]
        if let share {
            paths = [share.path]
        } else {
            let pending = accessibleShares.filter { $0.sizeKB == nil }
            paths = (pending.isEmpty ? accessibleShares : pending).map(\.path)
        }
        guard !paths.isEmpty else { return }
        let gen = generation
        begin(.sizes, total: paths.count)
        task = Task {
            defer { if gen == generation { measuring = nil; end() } }
            await measureShares(paths, target: target, gen: gen)
        }
    }

    private func measureShares(_ paths: [String], target: SSHTarget, gen: Int) async {
        do {
            for try await line in SSHClient.lines(target, script: NASScripts.sizes, args: paths) {
                guard gen == generation else { return }
                let f = fields(line)
                switch f.first {
                case "PROGRESS" where f.count > 1:
                    measuring = f[1]
                    progress = "Misuro «\((f[1] as NSString).lastPathComponent)»"
                case "SIZE" where f.count >= 4:
                    stepDone += 1
                    guard let i = shares.firstIndex(where: { $0.path == f[1] }) else { continue }
                    shares[i].sizeKB = Int64(f[2])
                    shares[i].recycleKB = Int64(f[3])
                default: break
                }
            }
        } catch is CancellationError {
        } catch {
            if gen == generation { show("Misura non riuscita", error.localizedDescription) }
        }
    }

    // MARK: - Ricerche

    private var roots: [String] {
        if let scope, accessibleShares.contains(where: { $0.path == scope }) { return [scope] }
        return accessibleShares.map(\.path)
    }

    func findLargeFiles() {
        guard let target, !isBusy else { return }
        let roots = roots
        guard !roots.isEmpty else { return }
        let minMB = largeMinMB
        let minKB = minMB * 1000 * 1000 / 1024
        let gen = generation
        begin(.largeFiles, total: roots.count)
        task = Task {
            defer { if gen == generation { end() } }
            var found: [NASFile] = []
            var interrupted = false
            do {
                for try await line in SSHClient.lines(target, script: NASScripts.largeFiles, args: [String(minKB)] + roots) {
                    if line.hasPrefix("PROGRESS\t") {
                        stepDone = min(stepDone + 1, stepTotal)
                        progress = "Cerco in «\(line.dropFirst("PROGRESS\t".count))»"
                    } else if line.hasPrefix("FILE\t"), let file = parseFile(String(line.dropFirst("FILE\t".count))) {
                        found.append(file)
                    }
                }
                interrupted = Task.isCancelled
            } catch is CancellationError {
                interrupted = true
            } catch {
                if gen == generation { show("Ricerca non riuscita", error.localizedDescription) }
                return
            }
            guard gen == generation else { return }
            largeFiles = found.sorted { $0.bytes > $1.bytes }
            largeSelection = []
            largeSearched = true
            largeSearchedMinMB = minMB
            largePartial = interrupted
        }
    }

    func findDuplicates() {
        guard let target, !isBusy else { return }
        let roots = roots
        guard !roots.isEmpty else { return }
        let minKB = duplicateMinMB * 1000 * 1000 / 1024
        let gen = generation
        begin(.duplicates, total: 0)
        task = Task {
            defer { if gen == generation { end() } }
            var byKey: [String: [NASFile]] = [:]
            var seenInodes = Set<String>()
            var interrupted = false
            do {
                for try await line in SSHClient.lines(target, script: NASScripts.duplicates, args: [String(minKB)] + roots) {
                    if line.hasPrefix("PROGRESS\t") {
                        progress = String(line.dropFirst("PROGRESS\t".count))
                    } else if line.hasPrefix("TOTAL\t") {
                        stepTotal = Int(line.dropFirst("TOTAL\t".count)) ?? 0
                        progress = stepTotal == 0 ? "Nessun file con la stessa dimensione" : "Confronto il contenuto"
                    } else if line.hasPrefix("STEP\t") {
                        stepDone = Int(line.dropFirst("STEP\t".count)) ?? stepDone
                    } else if line.hasPrefix("DUP\t") {
                        // DUP <dimensione> <md5> <data> <device:inode> <percorso>
                        let f = line.split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
                        guard f.count == 6, let size = Int64(f[1]), let mtime = Double(f[3]), f[2].count == 32, f[5].hasPrefix("/") else { continue }
                        // Hard link: stesso file con più nomi, toglierne uno non libera niente.
                        guard seenInodes.insert(f[4]).inserted else { continue }
                        byKey["\(f[1])-\(f[2])", default: []].append(
                            NASFile(path: f[5], bytes: size, modified: Date(timeIntervalSince1970: mtime))
                        )
                    }
                }
                interrupted = Task.isCancelled
            } catch is CancellationError {
                interrupted = true
            } catch {
                if gen == generation { show("Ricerca non riuscita", error.localizedDescription) }
                return
            }
            guard gen == generation else { return }
            let groups = byKey.compactMap { key, files -> NASDuplicateGroup? in
                guard files.count > 1 else { return nil }
                let sorted = files.sorted { ($0.modified, $0.path) < ($1.modified, $1.path) }
                return NASDuplicateGroup(key: key, files: sorted)
            }
            duplicateGroups = groups.sorted { $0.wastedBytes > $1.wastedBytes }
            // Preselezionate tutte le copie tranne la più vecchia di ogni gruppo.
            duplicateSelection = Set(duplicateGroups.flatMap { $0.files.dropFirst().map(\.path) })
            duplicatesSearched = true
            duplicatesPartial = interrupted
        }
    }

    private func parseFile(_ text: String) -> NASFile? {
        let f = text.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard f.count == 3, let size = Int64(f[0]), let mtime = Double(f[1]), f[2].hasPrefix("/") else { return nil }
        return NASFile(path: f[2], bytes: size, modified: Date(timeIntervalSince1970: mtime))
    }

    // MARK: - Selezione

    func toggleLarge(_ path: String) {
        if largeSelection.contains(path) { largeSelection.remove(path) } else { largeSelection.insert(path) }
    }

    func toggleDuplicate(_ path: String) {
        if duplicateSelection.contains(path) { duplicateSelection.remove(path) } else { duplicateSelection.insert(path) }
    }

    var largeSelectedBytes: Int64 {
        largeFiles.filter { largeSelection.contains($0.path) }.reduce(0) { $0 + $1.bytes }
    }

    var duplicateSelectedBytes: Int64 {
        duplicateGroups.flatMap(\.files).filter { duplicateSelection.contains($0.path) }.reduce(0) { $0 + $1.bytes }
    }

    /// In ogni gruppo deve restare almeno una copia non selezionata.
    var duplicatesKeepOnePerGroup: Bool {
        duplicateGroups.allSatisfy { group in group.files.contains { !duplicateSelection.contains($0.path) } }
    }

    /// Cartelle condivise toccate dai percorsi in cui il Cestino di DSM non è attivo (#recycle assente).
    func sharesWithoutRecycle(_ paths: Set<String>) -> [String] {
        let roots = Set(paths.compactMap { NASPath.split($0)?.share })
        return shares.filter { roots.contains($0.path) && !$0.hasRecycle }.map(\.name).sorted()
    }

    // MARK: - Spostamento nel cestino

    func moveLargeSelection() { moveToRecycle(largeSelection) }

    func moveDuplicateSelection() {
        guard duplicatesKeepOnePerGroup else { return }
        moveToRecycle(duplicateSelection)
    }

    private func moveToRecycle(_ paths: Set<String>) {
        guard let target, !isBusy, !paths.isEmpty else { return }
        var input = ""
        var invalid = 0
        for path in paths.sorted() {
            guard let dest = NASPath.recycleDestination(for: path) else { invalid += 1; continue }
            input += "\(path)\t\(dest)\n"
        }
        guard !input.isEmpty else {
            show("Spostamento non riuscito", "Nessuno dei file selezionati si trova in una cartella condivisa.")
            return
        }
        let bytesByPath = Dictionary((largeFiles + duplicateGroups.flatMap(\.files)).map { ($0.path, $0.bytes) }, uniquingKeysWith: { a, _ in a })
        let gen = generation
        begin(.moving, total: paths.count)
        progress = "Sposto nel cestino del NAS"
        task = Task {
            defer { if gen == generation { end() } }
            var moved = Set<String>()
            var failures: [String] = []
            do {
                for try await line in SSHClient.lines(target, script: NASScripts.moveToRecycle, input: input) {
                    let f = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                    if f.first == "OK", f.count >= 2 {
                        moved.insert(f[1])
                        stepDone += 1
                    } else if f.first == "FAIL", f.count >= 3 {
                        failures.append("\((f[1] as NSString).lastPathComponent): \(f[2])")
                        stepDone += 1
                    }
                }
            } catch {
                failures.append(error.localizedDescription)
            }
            guard gen == generation else { return }
            applyMoved(moved, bytes: bytesByPath)
            let skipped = invalid + max(0, paths.count - invalid - moved.count - failures.count)
            if !failures.isEmpty || skipped > 0 {
                var text = "Spostati \(moved.count) file su \(paths.count)."
                if !failures.isEmpty { text += "\n\n" + failures.prefix(8).joined(separator: "\n") }
                if failures.count > 8 { text += "\n…e altri \(failures.count - 8)." }
                show("Alcuni file non sono stati spostati", text)
            }
        }
    }

    private func applyMoved(_ moved: Set<String>, bytes: [String: Int64]) {
        guard !moved.isEmpty else { return }
        largeFiles.removeAll { moved.contains($0.path) }
        largeSelection.subtract(moved)
        duplicateGroups = duplicateGroups.compactMap { group in
            var group = group
            group.files.removeAll { moved.contains($0.path) }
            return group.files.count > 1 ? group : nil
        }
        duplicateSelection = duplicateSelection.intersection(Set(duplicateGroups.flatMap { $0.files.map(\.path) }))
        // Lo spazio non si libera: i file sono solo passati nel #recycle della stessa cartella.
        for path in moved {
            guard let root = NASPath.split(path)?.share, let i = shares.firstIndex(where: { $0.path == root }) else { continue }
            shares[i].hasRecycle = true
            if let kb = shares[i].recycleKB { shares[i].recycleKB = kb + (bytes[path] ?? 0) / 1024 }
        }
    }

    // MARK: - Svuota cestino

    func emptyRecycle(_ share: NASShare) {
        guard let target, !isBusy, NASPath.isShare(share.path) else { return }
        let gen = generation
        begin(.emptying, total: 0)
        progress = "Svuoto il cestino di «\(share.name)»"
        task = Task {
            defer { if gen == generation { end() } }
            do {
                let lines = try await SSHClient.run(target, script: NASScripts.emptyRecycle, args: [share.path])
                guard gen == generation else { return }
                guard let line = lines.first(where: { $0.hasPrefix("LEFT\t") }) else { return }
                let f = fields(line)
                let leftKB = f.count > 1 ? Int64(f[1]) ?? 0 : 0
                let failed = f.count > 2 ? Int(f[2]) ?? 0 : 0
                if let i = shares.firstIndex(where: { $0.path == share.path }) {
                    let before = shares[i].recycleKB ?? 0
                    if let size = shares[i].sizeKB { shares[i].sizeKB = max(0, size - max(0, before - leftKB)) }
                    shares[i].recycleKB = leftKB
                }
                if failed > 0 {
                    show("Cestino svuotato in parte", "\(failed) elementi non sono stati eliminati, di solito perché appartengono a un altro utente. Svuota il cestino da File Station con un account amministratore.")
                }
            } catch is CancellationError {
            } catch {
                if gen == generation { show("Svuotamento non riuscito", error.localizedDescription) }
            }
        }
    }

    // MARK: - Utilità

    private func begin(_ job: Job, total: Int) {
        self.job = job
        jobStarted = Date()
        stepDone = 0
        stepTotal = total
        progress = ""
    }

    private func end() {
        job = .none
        jobStarted = nil
        progress = ""
        stepDone = 0
        stepTotal = 0
    }

    private func show(_ title: String, _ text: String) {
        message = Message(title: title, text: text)
    }

    private func fields(_ line: String) -> [String] {
        line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    }

    static func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
