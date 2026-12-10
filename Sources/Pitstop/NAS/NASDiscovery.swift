import Foundation
import Network

/// Un dispositivo trovato sulla rete locale che potrebbe essere un NAS.
struct DiscoveredNAS: Identifiable, Equatable {
    var name: String
    let address: String
    /// true se risponde l'interfaccia web di DSM (porte 5000/5001): quasi certamente un Synology.
    var isDSM: Bool
    /// nil finché la porta 22 non è stata provata.
    var sshOpen: Bool?

    var id: String { address }
}

/// Cerca i NAS sulla rete in due modi: Bonjour (condivisioni SMB/AFP, SSH) e, per chi non si annuncia,
/// una prova della porta di DSM su tutta la sottorete /24 del Mac. Poi controlla se SSH è attivo.
@MainActor
final class NASDiscovery: ObservableObject {
    @Published private(set) var devices: [DiscoveredNAS] = []
    @Published private(set) var isScanning = false
    @Published private(set) var hasScanned = false
    /// macOS ha negato (o non ha ancora concesso) l'accesso alla rete locale.
    @Published private(set) var permissionDenied = false

    /// Tipi Bonjour annunciati da DSM (e dagli altri NAS). Vanno elencati anche in NSBonjourServices dell'Info.plist.
    static let bonjourTypes = ["_smb._tcp", "_afpovertcp._tcp", "_ssh._tcp", "_sftp-ssh._tcp"]

    private var task: Task<Void, Never>?
    /// Ricerche ripetute da sole mentre si aspetta il permesso per la rete locale.
    private var permissionRetries = 0

    func scan() {
        task?.cancel()
        isScanning = false
        permissionRetries = 0
        run()
    }

    private func run() {
        guard !isScanning else { return }
        isScanning = true
        devices = []
        DeniedFlag.shared.reset()
        task = Task {
            let own = Set(Self.localPrefixes().map { "\($0.0).\($0.1)" } + ["127.0.0.1"])
            async let bonjour = Self.browseBonjour(seconds: 4)
            async let sweep = Self.sweepSubnet()
            let named = await bonjour.filter { !own.contains($0.key) }
            let candidates = await sweep

            // Una porta 5000 aperta non basta (ci risponde anche il Ricevitore AirPlay dei Mac): si chiede la pagina di DSM.
            var dsmHosts = Set<String>()
            await withTaskGroup(of: String?.self) { group in
                for address in candidates.union(named.keys) where !own.contains(address) {
                    group.addTask { await Self.looksLikeDSM(address) ? address : nil }
                }
                for await address in group { if let address { dsmHosts.insert(address) } }
            }

            var found: [String: DiscoveredNAS] = [:]
            for (address, name) in named {
                found[address] = DiscoveredNAS(name: name, address: address, isDSM: dsmHosts.contains(address))
            }
            for address in dsmHosts where found[address] == nil {
                found[address] = DiscoveredNAS(name: "NAS Synology", address: address, isDSM: true)
            }
            guard !Task.isCancelled else { return }
            devices = Self.sorted(Array(found.values))

            // SSH: una prova sola per indirizzo, in parallelo.
            await withTaskGroup(of: (String, Bool).self) { group in
                for device in found.values {
                    group.addTask { (device.address, await Self.isOpen(device.address, port: 22)) }
                }
                for await (address, open) in group {
                    guard let i = devices.firstIndex(where: { $0.address == address }) else { continue }
                    devices[i].sshOpen = open
                }
            }
            guard !Task.isCancelled else { return }
            devices = Self.sorted(devices)
            isScanning = false
            hasScanned = true
            permissionDenied = DeniedFlag.shared.isSet && devices.isEmpty

            // Alla prima ricerca macOS chiede il permesso e intanto blocca le connessioni: si riprova da soli per un minuto.
            if permissionDenied, permissionRetries < 15 {
                permissionRetries += 1
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { return }
                run()
            }
        }
    }

    func cancel() {
        task?.cancel()
        isScanning = false
    }

    // MARK: - DSM

    /// true se l'indirizzo risponde con la pagina di DSM su 5000 (HTTP) o 5001 (HTTPS).
    nonisolated static func looksLikeDSM(_ host: String) async -> Bool {
        for url in ["http://\(host):5000/", "https://\(host):5001/"] {
            guard let url = URL(string: url) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 2.5
            guard let (data, response) = try? await URLSession.shared.data(for: request, delegate: ProbeDelegate.shared),
                  let http = response as? HTTPURLResponse
            else { continue }
            if (http.value(forHTTPHeaderField: "Server") ?? "").localizedCaseInsensitiveContains("AirTunes") { continue }
            let location = http.value(forHTTPHeaderField: "Location") ?? ""
            let body = String(decoding: data.prefix(20_000), as: UTF8.self).lowercased()
            let markers = ["synology", "webman", "diskstation", ":5001"]
            if markers.contains(where: { body.contains($0) || location.lowercased().contains($0) }) { return true }
        }
        return false
    }

    /// Per la sola prova di DSM: niente redirect e certificato autofirmato accettato (non si invia nulla).
    private final class ProbeDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        static let shared = ProbeDelegate()

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }

    /// Si accende quando una connessione resta in attesa perché manca il permesso per la rete locale.
    private final class DeniedFlag: @unchecked Sendable {
        static let shared = DeniedFlag()
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
        func reset() { lock.lock(); value = false; lock.unlock() }
    }

    /// Prima i Synology, poi chi ha SSH, poi per nome.
    private static func sorted(_ list: [DiscoveredNAS]) -> [DiscoveredNAS] {
        list.sorted { a, b in
            if a.isDSM != b.isDSM { return a.isDSM }
            if (a.sshOpen ?? false) != (b.sshOpen ?? false) { return a.sshOpen ?? false }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    // MARK: - Bonjour

    /// Indirizzo IPv4 → nome annunciato, per i servizi trovati entro `seconds`.
    private static func browseBonjour(seconds: Double) async -> [String: String] {
        let browsers = bonjourTypes.map { NWBrowser(for: .bonjour(type: $0, domain: "local."), using: .tcp) }
        let collected = Collected()
        let queue = DispatchQueue(label: "pitstop.nas.bonjour")
        for browser in browsers {
            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    guard case let .service(name, _, _, _) = result.endpoint else { continue }
                    collected.addEndpoint(result.endpoint, name: name)
                }
            }
            browser.start(queue: queue)
        }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        browsers.forEach { $0.cancel() }

        // Ogni servizio si risolve aprendo una connessione e leggendo l'indirizzo remoto.
        var result: [String: String] = [:]
        await withTaskGroup(of: (String, String)?.self) { group in
            for (endpoint, name) in collected.endpoints {
                group.addTask {
                    guard let address = await resolve(endpoint) else { return nil }
                    return (address, name)
                }
            }
            for await pair in group {
                guard let (address, name) = pair else { continue }
                if result[address] == nil { result[address] = name }
            }
        }
        return result
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [NWEndpoint: String] = [:]

        func addEndpoint(_ endpoint: NWEndpoint, name: String) {
            lock.lock(); items[endpoint] = name; lock.unlock()
        }

        var endpoints: [(NWEndpoint, String)] {
            lock.lock(); defer { lock.unlock() }
            return items.map { ($0.key, $0.value) }
        }
    }

    private static func resolve(_ endpoint: NWEndpoint) async -> String? {
        await connect(to: endpoint, timeout: 3) { connection in
            guard case let .hostPort(host, _) = connection.currentPath?.remoteEndpoint else { return nil }
            return ipv4String(host)
        }
    }

    private static func ipv4String(_ host: NWEndpoint.Host) -> String? {
        switch host {
        case .ipv4(let address): return "\(address)".components(separatedBy: "%").first
        case .name(let name, _): return name
        default: return nil
        }
    }

    // MARK: - Sottorete

    /// Indirizzi della /24 del Mac che rispondono sulla porta di DSM (5000 o 5001).
    private static func sweepSubnet() async -> Set<String> {
        let prefixes = localPrefixes()
        guard !prefixes.isEmpty else { return [] }
        var hosts: [String] = []
        for (prefix, own) in prefixes {
            for i in 1...254 where i != own { hosts.append("\(prefix).\(i)") }
        }
        var found = Set<String>()
        await withTaskGroup(of: String?.self) { group in
            var next = 0
            func addNext() {
                guard next < hosts.count else { return }
                let host = hosts[next]
                next += 1
                group.addTask {
                    if await isOpen(host, port: 5000, timeout: 1.2) { return host }
                    if await isOpen(host, port: 5001, timeout: 1.2) { return host }
                    return nil
                }
            }
            // Al massimo 64 prove insieme, per non intasare la rete.
            for _ in 0..<64 { addNext() }
            for await host in group {
                if let host { found.insert(host) }
                addNext()
            }
        }
        return found
    }

    /// Le reti IPv4 private del Mac come "a.b.c" e l'ultimo numero del Mac stesso. Solo interfacce attive non loopback.
    private static func localPrefixes() -> [(String, Int)] {
        var result: [(String, Int)] = []
        var seen = Set<String>()
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            let flags = Int32(entry.ifa_flags)
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let parts = String(cString: host).split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4 else { continue }
            let isPrivate = parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168)
            let prefix = "\(parts[0]).\(parts[1]).\(parts[2])"
            guard isPrivate, seen.insert(prefix).inserted else { continue }
            result.append((prefix, parts[3]))
        }
        return result
    }

    // MARK: - Connessioni di prova

    static func isOpen(_ host: String, port: UInt16, timeout: Double = 2) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let ok: Bool? = await connect(to: .hostPort(host: NWEndpoint.Host(host), port: nwPort), timeout: timeout) { _ in true }
        return ok ?? false
    }

    /// Apre una connessione TCP (solo IPv4), chiama `onReady` quando è pronta e la chiude. nil se non si apre entro `timeout`.
    private static func connect<T>(to endpoint: NWEndpoint, timeout: Double, onReady: @escaping (NWConnection) -> T?) async -> T? {
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let connection = NWConnection(to: endpoint, using: parameters)
        let once = Once<T?>()
        return await withCheckedContinuation { continuation in
            let finish: (T?) -> Void = { value in
                guard once.claim() else { return }
                connection.cancel()
                continuation.resume(returning: value)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(onReady(connection))
                case .failed, .cancelled: finish(nil)
                case .waiting:
                    if connection.currentPath?.unsatisfiedReason == .localNetworkDenied { DeniedFlag.shared.set() }
                    finish(nil)
                default: break
                }
            }
            let queue = DispatchQueue(label: "pitstop.nas.probe")
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    private final class Once<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }
}
