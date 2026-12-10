import AppKit
import AVFoundation
import Photos

@MainActor
final class PhotoLibraryStore: ObservableObject {
    enum Access {
        /// Avviata dal binario senza Info.plist: chiedere l'accesso farebbe chiudere l'app.
        case missingUsageDescription
        case notDetermined, denied, restricted, limited, authorized

        var canRead: Bool { self == .authorized || self == .limited }
    }

    @Published private(set) var access: Access = PhotoLibraryStore.currentAccess()
    @Published private(set) var isScanning = false
    @Published private(set) var phase = ""
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var hasScanned = false
    @Published private(set) var interrupted = false
    @Published private(set) var lists: [PhotoCategory: [PhotoItem]] = [:]
    @Published private(set) var groups: [PhotoGroup] = []
    @Published var selection: Set<String> = []
    @Published var message: String?
    @Published private(set) var messageTitle = ""

    private(set) var assets: [String: PHAsset] = [:]
    private var scanTask: Task<Void, Never>?
    private var cancelling = false
    /// Voci tolte a mano dalla selezione: una nuova analisi non le preseleziona più.
    private var userDeselected = Set<String>()
    /// Voci eliminate mentre l'analisi era in corso: il risultato, letto prima, le conterrebbe ancora.
    private var deletedIDs = Set<String>()

    // MARK: - Accesso

    private static func currentAccess() -> Access {
        guard Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") != nil else { return .missingUsageDescription }
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .limited: return .limited
        case .authorized: return .authorized
        @unknown default: return .denied
        }
    }

    func refreshAccess() {
        access = Self.currentAccess()
    }

    func requestAccess() {
        guard access == .notDetermined else { return }
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in
            Task { @MainActor in
                self.refreshAccess()
                self.scanIfNeeded()
            }
        }
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openPhotosApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: - Analisi

    /// La prima volta parte da sola se l'accesso c'è già; le volte dopo la cache la rende veloce.
    func scanIfNeeded() {
        guard access.canRead, !hasScanned, !isScanning else { return }
        scan()
    }

    func scan() {
        guard access.canRead, !isScanning else { return }
        isScanning = true
        interrupted = false
        phase = "Lettura della libreria"
        done = 0
        total = 0
        scanTask = Task.detached(priority: .utility) { [self] in
            let result = await PhotoScan.run { phase, done, total in
                Task { @MainActor in
                    guard self.isScanning else { return }
                    if !self.cancelling { self.phase = phase }
                    self.done = done
                    self.total = total
                }
            }
            await MainActor.run { self.finish(result) }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        cancelling = true
        phase = "Interruzione…"
    }

    private func finish(_ result: PhotoScanResult) {
        assets = result.assets.filter { !deletedIDs.contains($0.key) }
        lists = result.lists.mapValues { $0.filter { !deletedIDs.contains($0.id) } }
        groups = result.groups.compactMap { $0.removing(deletedIDs) }
        deletedIDs = []
        // Restano le scelte fatte a mano sulle voci ancora presenti; si aggiunge la preselezione prudente:
        // solo le copie identiche alla migliore, mai le preferite né quelle deselezionate dall'utente.
        let present = Set(assets.keys)
        let preselected = groups.flatMap { group in
            group.items.dropFirst().filter { group.identicalIDs.contains($0.id) && !$0.isFavorite }.map(\.id)
        }
        selection = selection.intersection(present).union(preselected.filter { !userDeselected.contains($0) })
        hasScanned = true
        interrupted = result.cancelled
        isScanning = false
        cancelling = false
        scanTask = nil
        phase = ""
    }

    // MARK: - Riepilogo

    func items(in category: PhotoCategory) -> [PhotoItem] {
        category == .duplicates ? groups.flatMap { $0.items.dropFirst() } : lists[category] ?? []
    }

    func count(_ category: PhotoCategory) -> Int {
        category == .duplicates ? groups.count : lists[category]?.count ?? 0
    }

    /// Spazio che si libera eliminando tutta la categoria (per i duplicati, tutte le copie tranne la migliore).
    func bytes(_ category: PhotoCategory) -> Int64 {
        items(in: category).reduce(0) { $0 + $1.bytes }
    }

    var recoverableBytes: Int64 {
        var seen = Set<String>()
        return PhotoCategory.allCases.flatMap { items(in: $0) }
            .filter { seen.insert($0.id).inserted }
            .reduce(0) { $0 + $1.bytes }
    }

    private var allItems: [String: PhotoItem] {
        var map: [String: PhotoItem] = [:]
        for list in lists.values { for item in list { map[item.id] = item } }
        for group in groups { for item in group.items { map[item.id] = item } }
        return map
    }

    var selectedBytes: Int64 {
        let map = allItems
        return selection.reduce(0) { $0 + (map[$1]?.bytes ?? 0) }
    }

    // MARK: - Selezione

    func toggle(_ id: String) {
        if selection.contains(id) {
            selection.remove(id)
            userDeselected.insert(id)
        } else {
            selection.insert(id)
            userDeselected.remove(id)
        }
    }

    /// Voci che la griglia mostra: "Seleziona" non prende mai quelle che l'utente non può vedere.
    func visibleItems(in category: PhotoCategory) -> [PhotoItem] {
        category == .duplicates ? items(in: category) : Array(items(in: category).prefix(PhotoRules.gridLimit))
    }

    /// Seleziona le voci mostrate della categoria, tranne le preferite (e, nei duplicati, la copia da tenere).
    func selectAll(_ category: PhotoCategory) {
        let ids = visibleItems(in: category).filter { !$0.isFavorite }.map(\.id)
        selection.formUnion(ids)
        userDeselected.subtract(ids)
    }

    func deselectAll(_ category: PhotoCategory) {
        let ids = category == .duplicates ? groups.flatMap { $0.items.map(\.id) } : items(in: category).map(\.id)
        userDeselected.formUnion(selection.intersection(ids))
        selection.subtract(ids)
    }

    func clearSelection() {
        userDeselected.formUnion(selection)
        selection = []
    }

    /// Quante voci selezionate per categoria, es. "12 duplicati · 3 screenshot". Una voce può stare in più categorie.
    var selectionBreakdown: String {
        guard !selection.isEmpty else { return "" }
        return PhotoCategory.allCases.compactMap { category -> String? in
            let n = items(in: category).reduce(0) { $0 + (selection.contains($1.id) ? 1 : 0) }
            return n > 0 ? "\(n) \(category.title.lowercased())" : nil
        }
        .joined(separator: " · ")
    }

    /// Si elimina solo a analisi finita e se in ogni gruppo di duplicati resta almeno una copia.
    var canDelete: Bool { !selection.isEmpty && !isScanning && !selectionEmptiesAGroup }

    /// true se in qualche gruppo sono selezionate tutte le copie.
    var selectionEmptiesAGroup: Bool {
        groups.contains { group in group.items.allSatisfy { selection.contains($0.id) } }
    }

    // MARK: - Eliminazione

    /// Solo tramite PhotoKit: Foto chiede conferma, le voci vanno in "Eliminati di recente" e la modifica si sincronizza con iCloud.
    func deleteSelected() {
        guard canDelete else { return }
        let ids = Array(selection)
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard fetch.count > 0 else {
            removeDeleted(Set(ids))
            show("Le voci selezionate non sono più nella libreria Foto.", title: Self.deleteFailedTitle)
            return
        }
        PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(fetch)
        } completionHandler: { success, error in
            Task { @MainActor in
                if success {
                    self.removeDeleted(Set(ids))
                    return
                }
                // L'annullamento dalla conferma di sistema arriva come NSUserCancelledError o come PHPhotosError.
                if let error {
                    let ns = error as NSError
                    let cancelled = ns.code == NSUserCancelledError
                        || (ns.domain == PHPhotosErrorDomain && ns.code == PHPhotosError.userCancelled.rawValue)
                    if !cancelled { self.show("Foto non ha eliminato le voci: \(error.localizedDescription)", title: Self.deleteFailedTitle) }
                } else {
                    self.show("Foto non ha eliminato le voci.", title: Self.deleteFailedTitle)
                }
            }
        }
    }

    private func removeDeleted(_ ids: Set<String>) {
        for key in lists.keys { lists[key]?.removeAll { ids.contains($0.id) } }
        groups = groups.compactMap { $0.removing(ids) }
        for id in ids { assets[id] = nil }
        selection.subtract(ids)
        if isScanning { deletedIDs.formUnion(ids) }
    }

    private static let deleteFailedTitle = "Eliminazione non riuscita"

    private func show(_ text: String, title: String) {
        messageTitle = title
        message = text
    }

    // MARK: - Finder

    /// Mostra nel Finder il file originale dentro la libreria Foto. Solo se è già su questo Mac: niente download da iCloud.
    func revealInFinder(_ id: String) {
        guard let asset = assets[id] else { return }
        Task {
            if let url = await Self.localFileURL(asset) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                show("L'originale non è su questo Mac (sta solo su iCloud). Aprilo in Foto per scaricarlo, poi riprova.", title: "Impossibile mostrare nel Finder")
            }
        }
    }

    /// Percorso del file originale (non della versione modificata) nella libreria, o nil se non è in locale.
    private static func localFileURL(_ asset: PHAsset) async -> URL? {
        await withCheckedContinuation { continuation in
            if asset.mediaType == .video {
                let options = PHVideoRequestOptions()
                options.version = .original
                options.deliveryMode = .highQualityFormat
                options.isNetworkAccessAllowed = false
                PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { video, _, _ in
                    continuation.resume(returning: (video as? AVURLAsset)?.url)
                }
            } else {
                let options = PHContentEditingInputRequestOptions()
                options.isNetworkAccessAllowed = false
                // Dichiarando di saper leggere le modifiche, Foto passa l'originale invece della versione renderizzata.
                options.canHandleAdjustmentData = { _ in true }
                asset.requestContentEditingInput(with: options) { input, _ in
                    continuation.resume(returning: input?.fullSizeImageURL)
                }
            }
        }
    }
}
