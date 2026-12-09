import Foundation
import Darwin

final class PortScanner: ObservableObject {
    @Published var entries: [PortEntry] = []
    @Published var isScanning = false
    @Published var lastError: String?

    private var timer: Timer?

    func startAutoRefresh(interval: TimeInterval = 3) {
        stopAutoRefresh()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.scan()
        }
        scan()
    }

    func stopAutoRefresh() {
        timer?.invalidate()
        timer = nil
    }

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let tcpOutput = Self.runLsof(args: ["-nP", "+c", "0", "-iTCP", "-sTCP:LISTEN"])
            let udpOutput = Self.runLsof(args: ["-nP", "+c", "0", "-iUDP"])
            let parsed = Self.parse(tcpOutput, proto: "TCP") + Self.parse(udpOutput, proto: "UDP")
            let deduped = Self.dedupe(parsed)
            let sorted = deduped.sorted {
                $0.port == $1.port ? $0.command < $1.command : $0.port < $1.port
            }
            DispatchQueue.main.async {
                self?.entries = sorted
                self?.isScanning = false
            }
        }
    }

    func terminate(_ entry: PortEntry) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = Fixer.apply(.kill([Target(pid: entry.pid, start: entry.start)]))
            DispatchQueue.main.async { self?.scan() }
        }
    }

    private static func runLsof(args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = args

        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            return ""
        }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func parse(_ output: String, proto: String) -> [PortEntry] {
        var result: [PortEntry] = []
        let lines = output.split(separator: "\n").map(String.init)
        guard lines.count > 1 else { return result }

        for line in lines.dropFirst() {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 9 else { continue }

            // lsof escapes spaces in command names as "\x20"
            let command = parts[0].replacingOccurrences(of: "\\x20", with: " ")
            guard let pid = Int32(parts[1]) else { continue }
            let user = parts[2]
            let addressToken = parts[8]
            // "local->remote" is an outgoing connection, not a port open on this Mac
            guard !addressToken.contains("->") else { continue }

            guard let colonRange = addressToken.range(of: ":", options: .backwards) else { continue }
            let portString = addressToken[colonRange.upperBound...]
                .trimmingCharacters(in: CharacterSet(charactersIn: "()"))
            guard let port = Int(portString) else { continue }

            result.append(
                PortEntry(
                    command: command,
                    pid: pid,
                    user: user,
                    proto: proto,
                    address: addressToken,
                    port: port,
                    start: startTime(pid)
                )
            )
        }
        return result
    }

    private static func dedupe(_ entries: [PortEntry]) -> [PortEntry] {
        var seen = Set<String>()
        var out: [PortEntry] = []
        for entry in entries {
            let key = "\(entry.pid)-\(entry.port)-\(entry.proto)"
            if !seen.contains(key) {
                seen.insert(key)
                out.append(entry)
            }
        }
        return out
    }
}
