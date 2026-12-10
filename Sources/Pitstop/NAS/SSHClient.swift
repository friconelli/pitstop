import Foundation

/// Dove collegarsi. Accetta anche un alias di ~/.ssh/config: utente e porta vuoti lasciano decidere a ssh.
struct SSHTarget: Equatable {
    var host: String
    var user: String
    var port: Int?

    var destination: String { user.isEmpty ? host : "\(user)@\(host)" }

    /// Host e utente finiscono sulla riga di comando di ssh: niente spazi né trattini iniziali, che diventerebbero opzioni.
    var validationError: String? {
        let hostChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_:%[]"))
        let userChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_@\\"))
        if host.isEmpty { return "Indica l'indirizzo del NAS." }
        if host.hasPrefix("-") || host.unicodeScalars.contains(where: { !hostChars.contains($0) }) {
            return "L'indirizzo contiene caratteri non validi."
        }
        if user.hasPrefix("-") || user.unicodeScalars.contains(where: { !userChars.contains($0) }) {
            return "Il nome utente contiene caratteri non validi."
        }
        if let port, !(1...65535).contains(port) { return "La porta deve essere tra 1 e 65535." }
        return nil
    }
}

struct SSHError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    /// Traduce gli errori più comuni di ssh (codice 255) in cosa fare.
    static func from(status: Int32, stderr: String) -> SSHError {
        let s = stderr.lowercased()
        if s.contains("permission denied") || s.contains("too many authentication failures") {
            return SSHError(message: "Il NAS ha rifiutato l'accesso. Pitstop entra solo con una chiave SSH, non con la password: autorizzala con «ssh-copy-id» (vedi «Come preparare il NAS») e, se la chiave ha una passphrase, aggiungila al portachiavi con «ssh-add --apple-use-keychain».")
        }
        if s.contains("connection refused") {
            return SSHError(message: "Il NAS non accetta connessioni SSH su questa porta. Attiva SSH in DSM › Pannello di controllo › Terminale e SNMP e controlla la porta.")
        }
        if s.contains("could not resolve hostname") || s.contains("nodename nor servname") {
            return SSHError(message: "Indirizzo del NAS non trovato. Controlla il nome o usa l'indirizzo IP.")
        }
        if s.contains("timed out") || s.contains("no route to host") || s.contains("network is unreachable") || s.contains("host is down") {
            return SSHError(message: "Il NAS non risponde. Controlla che sia acceso e di essere sulla sua rete (o in VPN).")
        }
        if s.contains("host key verification failed") || s.contains("remote host identification has changed") {
            return SSHError(message: "La chiave del NAS non corrisponde a quella salvata in ~/.ssh/known_hosts. Se hai reinstallato DSM o l'indirizzo ora è di un altro dispositivo, togli la vecchia voce con «ssh-keygen -R indirizzo» e riprova.")
        }
        let last = stderr.split(whereSeparator: \.isNewline).last.map(String.init)?.trimmingCharacters(in: .whitespaces)
        if let last, !last.isEmpty { return SSHError(message: last) }
        return SSHError(message: status == 255 ? "Connessione SSH non riuscita." : "Il comando sul NAS è terminato con codice \(status).")
    }
}

/// ssh di sistema in modalità non interattiva: usa ~/.ssh/config, le chiavi e l'agent, mai una password.
enum SSHClient {
    /// Quoting per sh: l'intera stringa tra apici singoli.
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Esegue `script` con `sh -c` sul NAS e ne restituisce le righe di output man mano che arrivano.
    /// Gli argomenti arrivano allo script come $1, $2…; `input` va sul suo standard input.
    /// Interrompere il consumo dello stream (o il task) chiude ssh.
    static func lines(_ target: SSHTarget, script: String, args: [String] = [], input: String? = nil) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            if let error = target.validationError {
                continuation.finish(throwing: SSHError(message: error))
                return
            }
            let session = SSHSession(target: target, script: script, args: args, input: input)
            continuation.onTermination = { _ in session.terminate() }
            session.start(
                onLine: { continuation.yield($0) },
                onFinish: { error in continuation.finish(throwing: error) }
            )
        }
    }

    /// Come `lines`, ma aspetta la fine e restituisce tutto l'output.
    static func run(_ target: SSHTarget, script: String, args: [String] = [], input: String? = nil) async throws -> [String] {
        var result: [String] = []
        for try await line in lines(target, script: script, args: args, input: input) { result.append(line) }
        try Task.checkCancellation()
        return result
    }

    /// Opzioni comuni: niente prompt (BatchMode), timeout brevi, chiave del NAS accettata al primo collegamento e poi verificata.
    static func arguments(for target: SSHTarget, remoteCommand: String) -> [String] {
        var args = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=10",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=4",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "LogLevel=ERROR",
            "-T",
        ]
        if let port = target.port { args += ["-p", String(port)] }
        args += ["--", target.destination, remoteCommand]
        return args
    }
}

private final class SSHSession: @unchecked Sendable {
    private static let ignoreSigpipe: Void = { signal(SIGPIPE, SIG_IGN) }()

    private let process = Process()
    private let input: String?
    private let lock = NSLock()
    private var cancelled = false
    private var started = false
    private var lineBuffer = Data()
    private var stdinPipe: Pipe?
    private var errorData = Data()

    init(target: SSHTarget, script: String, args: [String], input: String?) {
        self.input = input
        // Gli script che leggono dati dallo standard input sono brevi e non hanno il guardiano.
        let body = input == nil ? Self.guarded(script) : script
        let remote = (["sh", "-c", SSHClient.quote(body), "pitstop"] + args.map(SSHClient.quote)).joined(separator: " ")
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = SSHClient.arguments(for: target, remoteCommand: remote)
    }

    /// Senza terminale, sshd non ferma i comandi quando la connessione si chiude: un `du` lanciato da un'app
    /// chiusa continuerebbe per ore. Lo script gira in background e un guardiano legge lo standard input,
    /// che Pitstop tiene aperto: quando ssh si chiude (Interrompi, app chiusa o in crash) arriva la fine del
    /// file e il guardiano termina tutto il gruppo di processi della sessione.
    static func guarded(_ script: String) -> String {
        """
        __pitstop_main() {
        \(script)
        }
        exec 4<&0
        __pitstop_main "$@" </dev/null &
        __job=$!
        ( cat <&4 >/dev/null 2>&1; kill -TERM 0 ) >/dev/null 2>&1 &
        __watch=$!
        exec 4<&-
        wait "$__job"
        __status=$?
        kill "$__watch" 2>/dev/null
        exit "$__status"
        """
    }

    func start(onLine: @escaping (String) -> Void, onFinish: @escaping (Error?) -> Void) {
        _ = Self.ignoreSigpipe
        let out = Pipe(), err = Pipe()
        // Lo standard input è sempre una pipe: senza dati resta aperta finché ssh vive (vedi `guarded`).
        let inPipe = Pipe()
        stdinPipe = inPipe
        process.standardOutput = out
        process.standardError = err
        process.standardInput = inPipe

        // Si finisce quando ssh è uscito e le due pipe sono state lette fino in fondo.
        let group = DispatchGroup()
        group.enter(); group.enter(); group.enter()
        process.terminationHandler = { _ in group.leave() }

        lock.lock()
        if cancelled {
            lock.unlock()
            onFinish(CancellationError())
            return
        }
        do {
            try process.run()
            started = true
        } catch {
            lock.unlock()
            onFinish(SSHError(message: "Impossibile avviare ssh: \(error.localizedDescription)"))
            return
        }
        lock.unlock()

        out.fileHandleForReading.readabilityHandler = { [self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                if !lineBuffer.isEmpty { onLine(String(decoding: lineBuffer, as: UTF8.self)) }
                lineBuffer.removeAll()
                group.leave()
                return
            }
            lineBuffer.append(data)
            while let newline = lineBuffer.firstIndex(of: 0x0A) {
                let line = lineBuffer[lineBuffer.startIndex..<newline]
                onLine(String(decoding: line, as: UTF8.self))
                lineBuffer.removeSubrange(lineBuffer.startIndex...newline)
            }
        }
        err.fileHandleForReading.readabilityHandler = { [self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                group.leave()
                return
            }
            lock.lock()
            if errorData.count < 64_000 { errorData.append(data) }
            lock.unlock()
        }

        if let input {
            DispatchQueue.global(qos: .userInitiated).async {
                // Se ssh esce prima di leggere tutto, la scrittura fallisce (SIGPIPE è ignorato) e basta.
                try? inPipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                try? inPipe.fileHandleForWriting.close()
            }
        }

        group.notify(queue: .global(qos: .userInitiated)) { [self] in
            lock.lock()
            let wasCancelled = cancelled
            let stderr = String(decoding: errorData, as: UTF8.self)
            lock.unlock()
            if input == nil { try? stdinPipe?.fileHandleForWriting.close() }
            if wasCancelled {
                onFinish(CancellationError())
            } else if process.terminationStatus == 0 {
                onFinish(nil)
            } else {
                onFinish(SSHError.from(status: process.terminationStatus, stderr: stderr))
            }
        }
    }

    func terminate() {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return }
        cancelled = true
        if started && process.isRunning { process.terminate() }
    }
}
