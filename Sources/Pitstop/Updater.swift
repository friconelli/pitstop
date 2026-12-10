import SwiftUI
import AppKit

/// Updates from GitHub Releases: the latest release's `Pitstop.zip` replaces the running
/// app, which then relaunches. The download is checked (same bundle id, expected version)
/// before anything is replaced; the previous version goes to the Trash.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()
    /// Overridable with `-updateRepository owner/name` (forks, testing).
    static var repository: String { UserDefaults.standard.string(forKey: "updateRepository") ?? "friconelli/pitstop" }
    static let assetName = "Pitstop.zip"

    struct Release: Equatable {
        let version: String
        let notes: String
        let downloadURL: URL
        let pageURL: URL
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available
        case downloading
        case installing
        case failed(String)
    }

    private struct UpdateError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @Published private(set) var state = State.idle
    @Published private(set) var latest: Release?
    @Published private(set) var lastCheck: Date? = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date

    var autoCheck: Bool {
        get { UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "autoCheckUpdates")
            objectWillChange.send()
        }
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    var updateAvailable: Bool {
        latest.map { Self.isNewer($0.version, than: currentVersion) } ?? false
    }

    var isBusy: Bool { state == .checking || state == .downloading || state == .installing }

    private var timer: Timer?
    /// Versione per cui l'utente ha scelto "Più tardi": non la ripropone fino al prossimo avvio.
    private var postponed: String?

    /// Controlla a ogni avvio, poi ogni ora e al risveglio dal riposo, senza pulsanti nell'interfaccia.
    /// Nessun limite basato sull'ultimo controllo salvato: prima un controllo recente
    /// (anche di un'altra copia dell'app) faceva saltare quello all'avvio per ore.
    func start() {
        // Le build di prova che fanno solo uno screenshot non devono aprire la finestra.
        if UserDefaults.standard.string(forKey: "shot") != nil { return }
        checkIfEnabled()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in Updater.shared.checkIfEnabled() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                // Al risveglio la rete può non essere ancora pronta.
                try? await Task.sleep(for: .seconds(20))
                Updater.shared.checkIfEnabled()
            }
        }
    }

    func checkIfEnabled() {
        guard autoCheck else { return }
        Task { await check() }
    }

    func check() async {
        // Update already shown in the window: don't overwrite its state while the user decides.
        guard !isBusy, window == nil else { return }
        state = .checking
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 404 {
                // No release published yet.
                lastCheck = Date()
                state = .upToDate
                return
            }
            struct Payload: Decodable {
                struct Asset: Decodable { let name: String; let browser_download_url: URL }
                let tag_name: String
                let body: String?
                let html_url: URL
                let assets: [Asset]
            }
            let payload = try JSONDecoder().decode(Payload.self, from: data)
            guard let asset = payload.assets.first(where: { $0.name == Self.assetName }) else {
                throw UpdateError(message: "La release \(payload.tag_name) non contiene \(Self.assetName)")
            }
            latest = Release(
                version: payload.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV")),
                notes: payload.body ?? "",
                downloadURL: asset.browser_download_url,
                pageURL: payload.html_url
            )
            lastCheck = Date()
            UserDefaults.standard.set(lastCheck, forKey: "lastUpdateCheck")
            state = updateAvailable ? .available : .upToDate
            if updateAvailable { prompt() }
        } catch {
            state = .failed("Controllo non riuscito: \(error.localizedDescription)")
        }
    }

    func install() async {
        guard let latest, updateAvailable, !isBusy else { return }
        let fm = FileManager.default
        let current = Bundle.main.bundleURL
        guard current.pathExtension == "app" else {
            state = .failed("L'app non è in un pacchetto .app: aggiornamento non possibile da qui.")
            return
        }

        state = .downloading
        do {
            let (downloaded, _) = try await URLSession.shared.download(from: latest.downloadURL)
            state = .installing
            let work = fm.temporaryDirectory.appendingPathComponent("Pitstop-update-\(UUID().uuidString)")
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let zip = work.appendingPathComponent(Self.assetName)
            try fm.moveItem(at: downloaded, to: zip)
            try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])

            guard let app = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
                  let bundle = Bundle(url: app),
                  bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
                  bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == latest.version else {
                throw UpdateError(message: "Il pacchetto scaricato non è una versione valida di Pitstop.")
            }
            // Downloaded by the app itself it has no quarantine flag, but clear it in case.
            try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])

            _ = try fm.replaceItemAt(current, withItemAt: app, backupItemName: nil, options: [])
            try? fm.removeItem(at: work)
            relaunch(current)
        } catch {
            state = .failed("Aggiornamento non riuscito: \(error.localizedDescription)")
        }
    }

    private var window: NSWindow?

    /// Finestra con le novità: "Aggiorna e riavvia" oppure "Più tardi". Non blocca l'app e resta aperta finché non si sceglie.
    private func prompt() {
        guard let latest, latest.version != postponed, window == nil else { return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 240),
                         styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.level = .floating
        let host = NSHostingView(rootView: UpdatePromptView(release: latest, current: currentVersion))
        host.sizingOptions = [.minSize, .maxSize, .intrinsicContentSize]
        w.contentView = host
        w.setContentSize(host.fittingSize)
        w.center()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            Task { @MainActor in Updater.shared.later() }
        }
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// "Più tardi" o chiusura della finestra: la ripropone al prossimo avvio.
    func later() {
        guard let w = window else { return }
        window = nil
        postponed = latest?.version
        if w.isVisible { w.close() }
    }

    func confirm() {
        Task { await install() }
    }

    private func relaunch(_ app: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", app.path]
        try? process.run()
        NSApp.terminate(nil)
    }

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError(message: "\(URL(fileURLWithPath: tool).lastPathComponent) non riuscito")
        }
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

struct UpdatePromptView: View {
    let release: Updater.Release
    let current: String
    @ObservedObject private var updater = Updater.shared

    /// Le note della release sono in Markdown: grassetti e codice resi, righe mantenute.
    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    private var working: Bool { updater.state == .downloading || updater.state == .installing }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("È disponibile Pitstop \(release.version)").font(.system(size: 15, weight: .semibold))
                    Text("Hai la versione \(current)").font(.callout).foregroundStyle(.secondary)
                }
            }
            let notes = release.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !notes.isEmpty {
                ScrollView {
                    Text(Self.markdown(notes)).font(.callout).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                .frame(maxHeight: 140)
                .padding(10)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
            }
            if case .failed(let message) = updater.state {
                Label(message, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if working {
                    ProgressView().controlSize(.small)
                    Text(updater.state == .downloading ? "Scarico…" : "Installo…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Più tardi") { updater.later() }
                    .buttonStyle(PitButton())
                    .disabled(working)
                Button("Aggiorna e riavvia") { updater.confirm() }
                    .buttonStyle(PitButton(.primary))
                    .disabled(working)
            }
            .controlSize(.large)
        }
        .padding(20)
        .padding(.top, 8)
        .frame(width: 420)
        .tint(Theme.tint)
    }
}
