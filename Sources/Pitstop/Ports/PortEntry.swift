import Foundation
import AppKit
import UniformTypeIdentifiers

struct PortEntry: Identifiable, Hashable {
    let command: String
    let pid: Int32
    let user: String
    let proto: String
    let address: String
    let port: Int
    /// Con il PID identifica il processo anche se il numero viene riusato.
    let start: UInt64
    var id: String { "\(pid)-\(port)-\(proto)-\(start)" }
}

extension PortEntry {
    /// Listening on every interface or on a LAN address rather than loopback only.
    var isExposed: Bool {
        let host = address.components(separatedBy: "->").first ?? address
        let local = ["127.0.0.1:", "[::1]:", "localhost:"]
        return !local.contains { host.hasPrefix($0) }
    }

    var knownService: String? {
        Self.knownServices[port]
    }

    private static let knownServices: [Int: String] = [
        22: "SSH",
        53: "DNS",
        80: "HTTP",
        443: "HTTPS",
        1433: "SQL Server",
        3000: "Dev server (Node/Next)",
        3001: "Dev server",
        3306: "MySQL",
        4200: "Angular",
        4321: "Astro",
        5000: "Dev server / AirPlay",
        5173: "Vite",
        5353: "Bonjour (mDNS)",
        5432: "PostgreSQL",
        6379: "Redis",
        7000: "AirPlay",
        8000: "Dev server",
        8080: "HTTP alternativo",
        8888: "MAMP / Jupyter",
        8889: "MAMP MySQL",
        9000: "PHP-FPM",
        9200: "Elasticsearch",
        11211: "Memcached",
        27017: "MongoDB",
    ]
}

extension PortEntry {
    private static var iconCache: [Int32: NSImage] = [:]

    /// App icon when the process belongs to a GUI app, generic executable icon otherwise.
    var icon: NSImage {
        if let cached = Self.iconCache[pid] { return cached }
        let image = NSRunningApplication(processIdentifier: pid)?.icon
            ?? NSWorkspace.shared.icon(for: .unixExecutable)
        Self.iconCache[pid] = image
        return image
    }
}
