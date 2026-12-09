import AppKit
import SwiftUI

@main
enum Entry {
    static func main() {
        if CommandLine.arguments.contains("--report") { report() } else { PitstopApp.main() }
    }

    /// Analisi testuale da terminale: non chiude nulla.
    static func report() {
        let sampler = Sampler()
        _ = sampler.sample()
        sleep(3)
        let s = sampler.sample()
        let g = Analyzer.groups(s, apps: NSWorkspace.shared.runningApplications)
        if let b = s.battery { print("Batteria \(b.percent)% \(b.onAC ? "in carica" : "\(Int(b.dischargeWatts)) W") salute \(b.health)%") }
        print("CPU \(pct(s.cpu)) GPU \(pct(s.gpu)) RAM \(memText(s.memUsed)) swap \(memText(s.swap)) processi \(s.procs.count)")
        for f in Analyzer.findings(s, SlowInfo.load(s), g) {
            var n = ""
            if case .kill(let t) = f.fix { n = " pid \(t.map(\.pid))" }
            if case .kill(let t) = f.fix, f.safe, let only = UserDefaults.standard.string(forKey: "close"), t.contains(where: { String($0.pid) == only }) {
                print("CHIUDO \(only): \(Fixer.apply(f.fix) ?? "riuscito")")
            }
            print("\(f.safe ? "[x]" : f.actionable ? "[ ]" : " - ") \(f.title)\n      \(f.detail)\(n)")
        }
        for x in g.sorted(by: { $0.cpu > $1.cpu }).prefix(10) {
            print("\(pct(x.cpu))\tgpu \(pct(x.gpu))\t\(memText(x.memory))\t\(x.name)\t\(x.actionable ? (x.quits ? "esci" : "chiudi") : "protetto")")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// `-shot file.png` salva un'immagine della finestra (per i controlli).
    private static func findScroll(_ v: NSView) -> NSScrollView? {
        // La pagina è lo scroll più grande dentro il dettaglio (non la barra laterale).
        var all: [NSScrollView] = []
        func walk(_ v: NSView) { if let s = v as? NSScrollView { all.append(s) }; v.subviews.forEach(walk) }
        walk(v)
        return all.max { $0.frame.width < $1.frame.width }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        guard let path = UserDefaults.standard.string(forKey: "shot") else { return }
        let wait = UserDefaults.standard.double(forKey: "shotDelay")
        DispatchQueue.main.asyncAfter(deadline: .now() + (wait > 0 ? wait : 9)) {
            if UserDefaults.standard.bool(forKey: "shotScroll"),
               let scroll = NSApp.windows.first(where: { $0.frame.width > 600 })?.contentView.flatMap(Self.findScroll) {
                let y = (scroll.documentView?.frame.height ?? 0) * UserDefaults.standard.double(forKey: "shotScrollAt")
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            guard let v = NSApp.windows.first(where: { $0.frame.width > 600 })?.contentView?.superview,
                  let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }

    // Chiusa la finestra resta l'icona nella barra dei menu.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct PitstopApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var m = Monitor.shared

    var body: some Scene {
        Window("Pitstop", id: "main") { ContentView() }
            .defaultSize(width: 1120, height: 780)
            .commands {
                CommandGroup(after: .appInfo) {
                    Button("Controlla aggiornamenti…") { Task { await Updater.shared.check() } }
                }
            }
        MenuBarExtra {
            MenuView()
        } label: {
            let hot = m.findings.contains { $0.level == .high }
            Image(systemName: hot ? "exclamationmark.triangle" : "waveform.path.ecg")
            if let b = m.snap.battery, !b.onAC { Text("\(Int(b.dischargeWatts.rounded())) W") } else { Text(pct(m.snap.cpu)) }
        }
        .menuBarExtraStyle(.window)
    }
}
