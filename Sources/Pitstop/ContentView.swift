import SwiftUI

enum SidebarSelection: Hashable {
    case performance
    case maintenance
    case ports
    case overview
    case category(String)
    case diskMap
    case apps
    case largeFiles
    case startup
    case duplicates
    case photos
    case nas
    case docker
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

struct ContentView: View {
    @StateObject private var store = CleanupStore()
    @StateObject private var photos = PhotoLibraryStore()
    @StateObject private var nas = NASStore()
    @StateObject private var nasDiscovery = NASDiscovery()
    @ObservedObject private var maintenance = MaintenanceStore.shared
    @Environment(\.openWindow) private var openWindow
    @State private var diskScanned = false
    @State private var selection: SidebarSelection? = ContentView.launchSelection()

    /// `-section diskMap|apps|largeFiles|duplicates|photos|nas` opens that page at launch (used for checking screenshots).
    private static func launchSelection() -> SidebarSelection {
        page(UserDefaults.standard.string(forKey: "section"))
    }

    static func page(_ name: String?) -> SidebarSelection {
        switch name {
        case "diskMap": return .diskMap
        case "apps": return .apps
        case "largeFiles": return .largeFiles
        case "startup": return .startup
        case "duplicates": return .duplicates
        case "photos": return .photos
        case "nas": return .nas
        case "ports": return .ports
        case "maintenance": return .maintenance
        case "disk": return .overview
        case let s? where s.hasPrefix("cat:"): return .category(String(s.dropFirst(4)))
        default: return .performance
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: sidebarSelection) {
                Section {
                    sidebarRow("Prestazioni", symbol: "gauge.with.dots.needle.67percent")
                        .tag(SidebarSelection.performance)
                    sidebarRow("Manutenzione", symbol: "stethoscope") {
                        if maintenance.pending > 0 {
                            Text("\(maintenance.pending)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.orange)
                                .help("Cose da sistemare")
                        }
                    }
                    .tag(SidebarSelection.maintenance)
                    sidebarRow("Porte", symbol: "network")
                        .tag(SidebarSelection.ports)
                }
                Section("Disco") {
                    sidebarRow("Pulizia", symbol: "sparkles") {
                        if diskScanned && !store.scanningCategoryIDs.isEmpty {
                            ProgressView().controlSize(.mini)
                        } else if diskScanned {
                            Text(formatBytes(safeTotal))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tag(SidebarSelection.overview)
                    sidebarRow("Mappa dello spazio", symbol: "square.grid.2x2")
                        .tag(SidebarSelection.diskMap)
                    sidebarRow("File grandi e vecchi", symbol: "doc.badge.clock")
                        .tag(SidebarSelection.largeFiles)
                    sidebarRow("Duplicati", symbol: "doc.on.doc")
                        .tag(SidebarSelection.duplicates)
                    sidebarRow("Foto", symbol: "photo.on.rectangle.angled") {
                        if photos.isScanning { ProgressView().controlSize(.mini) }
                    }
                    .tag(SidebarSelection.photos)
                    sidebarRow("NAS", symbol: "server.rack") {
                        if nas.isBusy { ProgressView().controlSize(.mini) }
                    }
                    .tag(SidebarSelection.nas)
                }
                Section("Sistema") {
                    sidebarRow("App e resti", symbol: "app.badge.checkmark")
                        .tag(SidebarSelection.apps)
                    sidebarRow("Elementi di avvio", symbol: "power")
                        .tag(SidebarSelection.startup)
                    sidebarRow("Docker", symbol: "cube.box")
                        .tag(SidebarSelection.docker)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            detailView
                .frame(minWidth: 560, minHeight: 480)
        }
        .tint(Theme.tint)
        .buttonStyle(ToolbarIcon())
        .onAppear {
            CompactPanel.shared.openMain = { openWindow(id: "main") }
            Monitor.shared.setVisible("finestra", true)
            scanDiskIfNeeded()
            MaintenanceStore.shared.refreshIfStale()
        }
        .onDisappear { Monitor.shared.setVisible("finestra", false) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { CompactPanel.shared.toggle() } label: { Label("Vista compatta", systemImage: "pip") }
                    .help("Vista compatta, sempre in primo piano (⌘⇧K)")
            }
        }
        .onReceive(Monitor.shared.$navigate.compactMap { $0 }) { page in
            selection = ContentView.page(page)
            Monitor.shared.navigate = nil
        }
        .onChange(of: selection) { scanDiskIfNeeded() }
    }

    /// Misurare il disco costa energia: si fa solo quando serve, la prima volta.
    private func scanDiskIfNeeded() {
        switch selection {
        case .overview, .category, .docker:
            guard !diskScanned else { return }
            diskScanned = true
            store.scanAll()
            store.refreshDockerInfo()
        default: break
        }
    }

    /// Le categorie non hanno una voce propria: mentre se ne guarda una resta evidenziata "Pulizia".
    private var sidebarSelection: Binding<SidebarSelection?> {
        Binding(
            get: { if case .category = selection { return .overview } else { return selection } },
            set: { selection = $0 }
        )
    }

    private var safeTotal: Int64 {
        store.categories.filter { $0.safety == .safe }.reduce(0) { $0 + store.sizeFor($1) }
    }

    private func sidebarRow(_ title: String, symbol: String) -> some View {
        sidebarRow(title, symbol: symbol) { EmptyView() }
    }

    private func sidebarRow<Trailing: View>(
        _ title: String,
        symbol: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 8) {
            Label(title, systemImage: symbol)
                .lineLimit(1)
            Spacer(minLength: 4)
            trailing()
        }
    }

    @ViewBuilder
    private var detailView: some View {
        switch selection {
        case .none, .performance:
            PerformanceView()
        case .maintenance:
            MaintenanceView()
        case .ports:
            PortsView()
        case .overview:
            OverviewView(store: store, selection: $selection)
        case .category(let id):
            if let category = store.categories.first(where: { $0.id == id }) {
                CategoryDetailView(store: store, category: category)
                    .toolbar {
                        ToolbarItem(placement: .navigation) {
                            Button { selection = .overview } label: { Label("Pulizia", systemImage: "chevron.left") }
                                .help("Torna a Pulizia")
                        }
                    }
            }
        case .diskMap:
            DiskMapView()
        case .apps:
            AppsView()
        case .largeFiles:
            LargeFilesView()
        case .startup:
            StartupView()
        case .duplicates:
            DuplicatesView(store: store)
        case .photos:
            PhotosView(store: photos)
        case .nas:
            NASView(store: nas, discovery: nasDiscovery)
        case .docker:
            DockerView(store: store)
        }
    }
}
