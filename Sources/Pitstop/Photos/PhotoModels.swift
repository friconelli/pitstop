import Foundation
import Photos

/// Le categorie della pulizia foto, nell'ordine in cui compaiono.
enum PhotoCategory: String, CaseIterable, Identifiable {
    case duplicates, large, blurry, dark, screenshots

    var id: String { rawValue }

    var title: String {
        switch self {
        case .duplicates: return "Duplicati"
        case .large: return "File grandi"
        case .blurry: return "Sfocate"
        case .dark: return "Nere o buie"
        case .screenshots: return "Screenshot"
        }
    }

    var symbol: String {
        switch self {
        case .duplicates: return "square.on.square"
        case .large: return "externaldrive"
        case .blurry: return "drop"
        case .dark: return "moon"
        case .screenshots: return "camera.viewfinder"
        }
    }

    var explanation: String {
        switch self {
        case .duplicates:
            return "Foto uguali o quasi uguali, anche ridimensionate o ricompresse. In ogni gruppo resta la copia migliore (preferita, a risoluzione più alta, modificata più di recente). Sono preselezionate solo le copie identiche a quella da tenere, mai le preferite."
        case .large:
            return "Foto oltre 15 MB e video oltre 200 MB, dal più pesante. L'icona della nuvola indica gli originali che stanno solo su iCloud."
        case .blurry:
            return "Foto con pochissimo dettaglio rispetto al resto della libreria: probabilmente mosse o fuori fuoco. Screenshot e video sono esclusi. Controllale prima di eliminarle."
        case .dark:
            return "Foto quasi interamente nere, scattate per sbaglio o con l'obiettivo coperto. Screenshot e video sono esclusi."
        case .screenshots:
            return "Tutte le istantanee dello schermo salvate nella libreria, dalla più recente."
        }
    }
}

/// Soglie dell'analisi: prudenti, meglio una foto da buttare in meno che una buona segnalata.
enum PhotoRules {
    static let largePhotoBytes: Int64 = 15_000_000
    static let largeVideoBytes: Int64 = 200_000_000

    /// Lato lungo della miniatura usata per le misure (pixel), sempre esatto perché la nitidezza sia confrontabile.
    static let analysisSide: CGFloat = 256
    /// Nitidezza su una griglia di tessere: conta la zona più nitida, non la media.
    static let sharpnessTiles = 4
    /// Attesa massima per una miniatura, che con iCloud può dover essere scaricata.
    static let thumbnailTimeout: TimeInterval = 20
    static let concurrency = 6

    /// Nera: luminanza media sotto 18 su 255 e quasi nessuna variazione.
    static let darkLuma: Float = 18
    static let darkContrast: Float = 12

    /// Sfocata: la seconda tessera più nitida ha varianza del Laplaciano sotto il 12% della mediana della libreria, e comunque sotto 30.
    static let blurRelative: Float = 0.12
    static let blurAbsolute: Float = 30
    /// Sotto questo contrasto la foto è piatta (cielo, muro): il Laplaciano non dice niente.
    static let blurMinContrast: Float = 15

    /// dHash a 64 bit: fino a 6 bit diversi le foto sono candidate, da confermare con Vision.
    static let similarHamming = 6
    static let similarFeatureDistance: Float = 0.3
    /// Identica (preselezionabile): al massimo 2 bit, Vision quasi a zero e stesso peso in byte o stesso istante di scatto.
    static let identicalHamming = 2
    static let identicalFeatureDistance: Float = 0.08
    static let identicalTimeGap: TimeInterval = 0.05
    /// Sotto questo contrasto l'hash è rumore (immagini uniformi): niente confronto duplicati.
    static let hashMinContrast: Float = 6

    /// Oltre questo numero la griglia si ferma, e "Seleziona" prende solo le voci mostrate.
    static let gridLimit = 1500
}

/// Una voce della libreria, già misurata.
struct PhotoItem: Identifiable, Hashable {
    let id: String
    let isVideo: Bool
    let isScreenshot: Bool
    let isFavorite: Bool
    let width: Int
    let height: Int
    let created: Date?
    let modified: Date?
    let duration: TimeInterval
    /// Somma di tutte le risorse (originale, modifiche, video delle Live Photo); 0 se macOS non la dice.
    let bytes: Int64
    /// true se l'originale sta solo su iCloud; nil se non si riesce a saperlo.
    let cloudOnly: Bool?

    var pixels: Int { width * height }

    init(asset: PHAsset, metrics: PhotoMetrics?) {
        id = asset.localIdentifier
        isVideo = asset.mediaType == .video
        isScreenshot = asset.mediaSubtypes.contains(.photoScreenshot)
        isFavorite = asset.isFavorite
        width = asset.pixelWidth
        height = asset.pixelHeight
        created = asset.creationDate
        modified = asset.modificationDate
        duration = asset.duration
        bytes = metrics?.bytes ?? 0
        cloudOnly = metrics?.cloudOnly
    }
}

/// Un gruppo di duplicati: la prima voce è quella da tenere, le altre sono tutte vicine a lei (niente catene).
struct PhotoGroup: Identifiable {
    let items: [PhotoItem]
    /// Copie identiche alla voce da tenere: le sole che si possono preselezionare.
    let identicalIDs: Set<String>

    var id: String { items[0].id }
    var keep: PhotoItem { items[0] }
    /// true se tutte le copie sono identiche a quella da tenere.
    var identical: Bool { items.dropFirst().allSatisfy { identicalIDs.contains($0.id) } }
    var wastedBytes: Int64 { items.dropFirst().reduce(0) { $0 + $1.bytes } }

    /// Il gruppo senza le voci indicate; nil se resta una sola copia. Se sparisce la copia da tenere,
    /// le altre non sono più "identiche" a nessuno e non si preselezionano.
    func removing(_ ids: Set<String>) -> PhotoGroup? {
        guard items.contains(where: { ids.contains($0.id) }) else { return self }
        let left = items.filter { !ids.contains($0.id) }
        guard left.count > 1 else { return nil }
        return PhotoGroup(items: left, identicalIDs: ids.contains(keep.id) ? [] : identicalIDs.subtracting(ids))
    }
}

/// Misure di una voce, salvate in cache per localIdentifier + data di modifica.
struct PhotoMetrics: Codable {
    var modified: Double
    var bytes: Int64
    var cloudOnly: Bool?
    var luma: Float?
    var contrast: Float?
    var sharpness: Float?
    /// dHash come bit pattern (le plist non hanno interi senza segno).
    var hash: Int64?
    /// true se le misure vengono dalla miniatura provvisoria: alla prossima analisi si rifanno.
    var degraded: Bool?

    var dHash: UInt64? { hash.map { UInt64(bitPattern: $0) } }
}

/// Cache su disco in Application Support/Pitstop.
enum PhotoCache {
    /// Da aumentare quando cambia il modo di misurare, per buttare la cache vecchia.
    private static let version = 2

    private struct File: Codable {
        var version: Int
        var entries: [String: PhotoMetrics]
    }

    private static var url: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("Pitstop", isDirectory: true).appendingPathComponent("photo-analysis.plist")
    }

    static func load() -> [String: PhotoMetrics] {
        guard let url, let data = try? Data(contentsOf: url),
              let file = try? PropertyListDecoder().decode(File.self, from: data),
              file.version == version
        else { return [:] }
        return file.entries
    }

    static func save(_ entries: [String: PhotoMetrics]) {
        guard let url else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(File(version: version, entries: entries)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
