import AppKit
import Photos
import Vision

// MARK: - Miniature

enum PhotoThumbnails {
    /// Gestore condiviso per la griglia e l'analisi.
    static let manager = PHCachingImageManager()

    struct Thumb {
        let image: CGImage
        /// true se Foto ha dato solo la versione provvisoria (scaduto il tempo o iCloud non raggiungibile).
        let degraded: Bool
    }

    /// Chiede una miniatura e restituisce un solo risultato: quello definitivo, o il provvisorio se scade il tempo.
    /// Con isNetworkAccessAllowed le foto che stanno solo su iCloud vengono scaricate in formato ridotto.
    /// Per le misure serve .exact: con .fast Foto può dare miniature di misura diversa da foto a foto.
    static func load(
        _ asset: PHAsset,
        side: CGFloat,
        resizeMode: PHImageRequestOptionsResizeMode = .fast,
        timeout: TimeInterval = PhotoRules.thumbnailTimeout
    ) async -> Thumb? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = resizeMode
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false
        options.version = .current

        let box = RequestBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Thumb?, Never>) in
                guard box.install(continuation) else { return }
                let id = manager.requestImage(
                    for: asset,
                    targetSize: CGSize(width: side, height: side),
                    contentMode: .aspectFit,
                    options: options
                ) { image, info in
                    // Con .opportunistic il callback arriva anche due volte: il provvisorio si tiene solo come riserva.
                    let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    if degraded {
                        if let cg { box.keepFallback(Thumb(image: cg, degraded: true)) }
                    } else {
                        box.finish(cg.map { Thumb(image: $0, degraded: false) })
                    }
                }
                box.setRequest(id)
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                    if box.finish(nil) { manager.cancelImageRequest(id) }
                }
            }
        } onCancel: {
            if box.finish(nil), let id = box.request { manager.cancelImageRequest(id) }
        }
    }

    /// Fa ripartire una sola volta la continuation, da qualunque thread arrivi il primo risultato.
    private final class RequestBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Thumb?, Never>?
        private var fallback: Thumb?
        private var done = false
        private var requestID: PHImageRequestID?

        var request: PHImageRequestID? { lock.withLock { requestID } }

        func setRequest(_ id: PHImageRequestID) { lock.withLock { requestID = id } }

        /// false se la richiesta è già stata annullata: la continuation riparte subito vuota.
        func install(_ c: CheckedContinuation<Thumb?, Never>) -> Bool {
            lock.lock()
            if done {
                lock.unlock()
                c.resume(returning: nil)
                return false
            }
            continuation = c
            lock.unlock()
            return true
        }

        func keepFallback(_ thumb: Thumb) { lock.withLock { if !done { fallback = thumb } } }

        /// Consegna il risultato (o la riserva se nil). Restituisce true solo alla prima chiamata.
        @discardableResult
        func finish(_ thumb: Thumb?) -> Bool {
            lock.lock()
            guard !done else { lock.unlock(); return false }
            done = true
            let c = continuation
            continuation = nil
            let value = thumb ?? fallback
            fallback = nil
            lock.unlock()
            c?.resume(returning: value)
            return true
        }
    }
}

// MARK: - Misure

enum PhotoAnalyzer {
    struct PixelStats {
        var luma: Float
        var contrast: Float
        var sharpness: Float?
        var hash: UInt64
    }

    /// Dimensione e disponibilità locale dalle PHAssetResource, lette via KVC solo se la proprietà esiste.
    static func resources(of asset: PHAsset) -> (bytes: Int64, cloudOnly: Bool?) {
        var total: Int64 = 0
        var cloudOnly: Bool?
        for resource in PHAssetResource.assetResources(for: asset) {
            total += number(resource, "fileSize")?.int64Value ?? 0
            if cloudOnly == nil, [.photo, .video].contains(resource.type),
               let local = number(resource, "locallyAvailable")?.boolValue {
                cloudOnly = !local
            }
        }
        return (total, cloudOnly)
    }

    private static func number(_ resource: PHAssetResource, _ key: String) -> NSNumber? {
        // value(forKey:) su una chiave che non esiste solleva un'eccezione Objective-C: prima si controlla.
        guard resource.responds(to: NSSelectorFromString(key)) else { return nil }
        return resource.value(forKey: key) as? NSNumber
    }

    /// Luminanza, contrasto, nitidezza (varianza del Laplaciano per tessera) e dHash su una copia in scala di grigi.
    static func measure(_ image: CGImage) -> PixelStats? {
        // La nitidezza si confronta tra foto solo se la miniatura ha sempre lo stesso lato lungo.
        let fullSize = max(image.width, image.height) >= Int(PhotoRules.analysisSide) - 1
        let maxSide = Double(PhotoRules.analysisSide)
        let scale = min(1, maxSide / Double(max(image.width, image.height, 1)))
        let w = max(9, Int((Double(image.width) * scale).rounded()))
        let h = max(8, Int((Double(image.height) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let row = ctx.bytesPerRow
        let p = data.bindMemory(to: UInt8.self, capacity: row * h)

        var sum = 0.0, sumSq = 0.0
        for y in 0..<h {
            for x in 0..<w {
                let v = Double(p[y * row + x])
                sum += v
                sumSq += v * v
            }
        }
        let n = Double(w * h)
        let mean = sum / n
        let contrast = sqrt(max(0, sumSq / n - mean * mean))

        // Laplaciano 4-vicini per tessera: le foto sfocate hanno bordi morbidi e varianza bassa ovunque.
        // Conta la seconda tessera più nitida, così un ritratto con lo sfondo sfocato o un soggetto piccolo
        // su un fondo liscio non sembrano sfocati, e un solo punto di rumore non basta a salvare una foto mossa.
        var sharpness: Float?
        let tiles = PhotoRules.sharpnessTiles
        if fullSize, min(w, h) >= 64 {
            var ls = [Double](repeating: 0, count: tiles * tiles)
            var lsSq = ls, counts = ls
            for y in 1..<(h - 1) {
                let ty = min(tiles - 1, (y - 1) * tiles / (h - 2))
                for x in 1..<(w - 1) {
                    let c = y * row + x
                    let l = 4 * Double(p[c]) - Double(p[c - 1]) - Double(p[c + 1]) - Double(p[c - row]) - Double(p[c + row])
                    let t = ty * tiles + min(tiles - 1, (x - 1) * tiles / (w - 2))
                    ls[t] += l
                    lsSq[t] += l * l
                    counts[t] += 1
                }
            }
            let variances = (0..<(tiles * tiles)).compactMap { t -> Double? in
                guard counts[t] > 0 else { return nil }
                let lm = ls[t] / counts[t]
                return max(0, lsSq[t] / counts[t] - lm * lm)
            }.sorted(by: >)
            if variances.count >= 2 { sharpness = Float(variances[1]) }
        }

        // dHash: media a blocchi su 9×8, un bit per ogni coppia di blocchi vicini.
        var cells = [Double](repeating: 0, count: 72)
        for cy in 0..<8 {
            let y0 = cy * h / 8, y1 = max(y0 + 1, (cy + 1) * h / 8)
            for cx in 0..<9 {
                let x0 = cx * w / 9, x1 = max(x0 + 1, (cx + 1) * w / 9)
                var s = 0.0
                for y in y0..<y1 { for x in x0..<x1 { s += Double(p[y * row + x]) } }
                cells[cy * 9 + cx] = s / Double((y1 - y0) * (x1 - x0))
            }
        }
        var hash: UInt64 = 0
        for cy in 0..<8 {
            for cx in 0..<8 where cells[cy * 9 + cx] > cells[cy * 9 + cx + 1] {
                hash |= 1 << UInt64(cy * 8 + cx)
            }
        }
        return PixelStats(luma: Float(mean), contrast: Float(contrast), sharpness: sharpness, hash: hash)
    }

    static func featurePrint(_ image: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return request.results?.first
    }

    /// Misura una voce, riusando la cache quando data di modifica e misure complete ci sono già.
    static func analyze(_ asset: PHAsset, cached: PhotoMetrics?) async -> PhotoMetrics {
        let modified = asset.modificationDate?.timeIntervalSince1970 ?? 0
        if let cached, cached.modified == modified, cached.hash != nil, cached.degraded != true { return cached }

        var metrics: PhotoMetrics
        if let cached, cached.modified == modified {
            // Manca la miniatura definitiva (l'altra volta non era arrivata in tempo): si rifanno solo le misure.
            metrics = cached
        } else {
            let res = resources(of: asset)
            metrics = PhotoMetrics(modified: modified, bytes: res.bytes, cloudOnly: res.cloudOnly)
        }
        guard asset.mediaType == .image || asset.mediaType == .video, !Task.isCancelled,
              let thumb = await PhotoThumbnails.load(asset, side: PhotoRules.analysisSide, resizeMode: .exact),
              let stats = measure(thumb.image)
        else { return metrics }
        // La versione provvisoria (tempo scaduto, iCloud lento, analisi interrotta) si usa per ora
        // ma resta segnata: alla prossima analisi la foto si misura di nuovo.
        if metrics.hash != nil, metrics.degraded == true, thumb.degraded { return metrics }
        metrics.hash = Int64(bitPattern: stats.hash)
        metrics.luma = stats.luma
        metrics.contrast = stats.contrast
        // La versione provvisoria è troppo piccola per giudicare la nitidezza.
        metrics.sharpness = thumb.degraded ? nil : stats.sharpness
        metrics.degraded = thumb.degraded
        return metrics
    }
}

// MARK: - Scansione

struct PhotoScanResult {
    var assets: [String: PHAsset] = [:]
    var lists: [PhotoCategory: [PhotoItem]] = [:]
    var groups: [PhotoGroup] = []
    var cancelled = false
}

enum PhotoScan {
    typealias Progress = @Sendable (_ phase: String, _ done: Int, _ total: Int) -> Void

    static func run(progress: @escaping Progress) async -> PhotoScanResult {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let fetch = PHAsset.fetchAssets(with: options)
        var assets: [PHAsset] = []
        assets.reserveCapacity(fetch.count)
        fetch.enumerateObjects { asset, _, _ in
            if asset.mediaType == .image || asset.mediaType == .video { assets.append(asset) }
        }

        let cache = PhotoCache.load()
        let total = assets.count
        var metrics: [String: PhotoMetrics] = [:]
        metrics.reserveCapacity(total)
        progress("Analisi della libreria", 0, total)

        // Concorrenza limitata: al massimo PhotoRules.concurrency richieste a Foto alla volta.
        await withTaskGroup(of: (String, PhotoMetrics).self) { group in
            var next = 0, finished = 0
            func enqueue() {
                let asset = assets[next]
                let cached = cache[asset.localIdentifier]
                next += 1
                group.addTask { (asset.localIdentifier, await PhotoAnalyzer.analyze(asset, cached: cached)) }
            }
            while next < min(PhotoRules.concurrency, total) { enqueue() }
            for await (id, m) in group {
                metrics[id] = m
                finished += 1
                if finished % 20 == 0 || finished == total { progress("Analisi della libreria", finished, total) }
                if Task.isCancelled { group.cancelAll(); continue }
                if next < total { enqueue() }
            }
        }

        let cancelled = Task.isCancelled
        // Interrotta: si tiene anche la cache vecchia; completa: solo le voci che esistono ancora.
        PhotoCache.save(cancelled ? cache.merging(metrics) { $1 } : metrics)

        var result = PhotoScanResult(cancelled: cancelled)
        var items: [PhotoItem] = []
        items.reserveCapacity(metrics.count)
        for asset in assets {
            guard let m = metrics[asset.localIdentifier] else { continue }
            result.assets[asset.localIdentifier] = asset
            items.append(PhotoItem(asset: asset, metrics: m))
        }
        classify(items, metrics: metrics, into: &result)

        progress("Ricerca dei duplicati", 0, 0)
        result.groups = await duplicates(items, metrics: metrics, assets: result.assets, confirm: !cancelled, progress: progress)
        return result
    }

    private static func classify(_ items: [PhotoItem], metrics: [String: PhotoMetrics], into result: inout PhotoScanResult) {
        result.lists[.large] = items
            .filter { $0.bytes > ($0.isVideo ? PhotoRules.largeVideoBytes : PhotoRules.largePhotoBytes) }
            .sorted { $0.bytes > $1.bytes }
        result.lists[.screenshots] = items.filter(\.isScreenshot)

        let photos = items.filter { !$0.isVideo && !$0.isScreenshot }
        func isDark(_ m: PhotoMetrics) -> Bool {
            guard let luma = m.luma, let contrast = m.contrast else { return false }
            return luma < PhotoRules.darkLuma && contrast < PhotoRules.darkContrast
        }
        result.lists[.dark] = photos.filter { metrics[$0.id].map(isDark) ?? false }

        // Soglia relativa: una frazione della nitidezza tipica di questa libreria, mai sopra il limite assoluto.
        let candidates: [(PhotoItem, Float)] = photos.compactMap { item in
            guard let m = metrics[item.id], !isDark(m), let s = m.sharpness, let c = m.contrast,
                  c >= PhotoRules.blurMinContrast else { return nil }
            return (item, s)
        }
        let sorted = candidates.map(\.1).sorted()
        let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        let threshold = min(PhotoRules.blurAbsolute, median * PhotoRules.blurRelative)
        result.lists[.blurry] = candidates.count < 20 ? [] : candidates.filter { $0.1 < threshold }.map(\.0)
    }

    // MARK: Duplicati

    private struct Hashed {
        let index: Int
        let hash: UInt64
        let ratio: Double
        let isVideo: Bool
        let duration: Double
    }

    private static func duplicates(
        _ items: [PhotoItem],
        metrics: [String: PhotoMetrics],
        assets: [String: PHAsset],
        confirm: Bool,
        progress: @escaping Progress
    ) async -> [PhotoGroup] {
        let hashed: [Hashed] = items.enumerated().compactMap { index, item in
            guard let m = metrics[item.id], let hash = m.dHash, (m.contrast ?? 0) >= PhotoRules.hashMinContrast,
                  item.width > 0, item.height > 0 else { return nil }
            let ratio = Double(max(item.width, item.height)) / Double(min(item.width, item.height))
            return Hashed(index: index, hash: hash, ratio: ratio, isVideo: item.isVideo, duration: item.duration)
        }

        // Ricerca a blocchi: 64 bit in 7 blocchi (6 da 9 bit e 1 da 10). Due hash a distanza ≤ 6 hanno
        // almeno un blocco uguale, quindi nessuna coppia candidata sfugge e si confronta solo dentro i secchi.
        // Nel secchio le voci si ordinano per proporzioni e si confrontano solo quelle entro il 3%.
        let blocks: [(shift: UInt64, bits: UInt64)] = [(0, 9), (9, 9), (18, 9), (27, 9), (36, 9), (45, 9), (54, 10)]
        var seen = Set<Int>()
        var candidates: [(i: Int, j: Int, distance: Int)] = []
        let n = hashed.count
        for block in blocks {
            let mask = (UInt64(1) << block.bits) - 1
            var buckets: [UInt64: [Int]] = [:]
            for (i, h) in hashed.enumerated() {
                buckets[(h.hash >> block.shift) & mask, default: []].append(i)
            }
            for var members in buckets.values where members.count > 1 {
                members.sort { hashed[$0].ratio < hashed[$1].ratio }
                for a in 0..<(members.count - 1) {
                    let ha = hashed[members[a]]
                    for b in (a + 1)..<members.count {
                        let hb = hashed[members[b]]
                        guard (hb.ratio - ha.ratio) / hb.ratio < 0.03 else { break }
                        let distance = (ha.hash ^ hb.hash).nonzeroBitCount
                        guard distance <= PhotoRules.similarHamming,
                              ha.isVideo == hb.isVideo,
                              !ha.isVideo || abs(ha.duration - hb.duration) < 1
                        else { continue }
                        let i = min(members[a], members[b]), j = max(members[a], members[b])
                        guard seen.insert(i * n + j).inserted else { continue }
                        candidates.append((i, j, distance))
                    }
                }
                if Task.isCancelled { break }
            }
            if Task.isCancelled { break }
        }
        seen = []

        // Vision guarda il contenuto e non solo la luminosità: conferma tutte le coppie, anche le quasi identiche.
        var prints: [Int: VNFeaturePrintObservation] = [:]
        if confirm, !candidates.isEmpty {
            let involved = Array(Set(candidates.flatMap { [$0.i, $0.j] }))
            await withTaskGroup(of: (Int, VNFeaturePrintObservation?).self) { group in
                var next = 0, finished = 0
                func enqueue() {
                    let h = involved[next]
                    let asset = assets[items[hashed[h].index].id]
                    next += 1
                    group.addTask {
                        guard let asset, let thumb = await PhotoThumbnails.load(asset, side: PhotoRules.analysisSide) else { return (h, nil) }
                        return (h, PhotoAnalyzer.featurePrint(thumb.image))
                    }
                }
                while next < min(4, involved.count) { enqueue() }
                for await (h, print) in group {
                    if let print { prints[h] = print }
                    finished += 1
                    if finished % 10 == 0 || finished == involved.count { progress("Confronto delle foto simili", finished, involved.count) }
                    if Task.isCancelled { group.cancelAll(); continue }
                    if next < involved.count { enqueue() }
                }
            }
        }

        // Stesso scatto: stesso peso in byte (copia esatta) o stesso istante (copia esportata o reimportata).
        func sameShot(_ a: PhotoItem, _ b: PhotoItem) -> Bool {
            if a.bytes > 0, a.bytes == b.bytes { return true }
            guard let ca = a.created, let cb = b.created else { return false }
            return abs(ca.timeIntervalSince(cb)) < PhotoRules.identicalTimeGap
        }

        // Coppie accettate, con l'indicazione di quelle identiche (le sole preselezionabili).
        var links: [Int: [(other: Int, identical: Bool)]] = [:]
        for (i, j, distance) in candidates {
            var accepted = false, identical = false
            if let a = prints[i], let b = prints[j] {
                var vision: Float = 0
                if (try? a.computeDistance(&vision, to: b)) != nil, vision <= PhotoRules.similarFeatureDistance {
                    accepted = true
                    identical = distance <= PhotoRules.identicalHamming
                        && vision <= PhotoRules.identicalFeatureDistance
                        && sameShot(items[hashed[i].index], items[hashed[j].index])
                }
            } else {
                // Senza Vision (analisi interrotta o miniatura non arrivata) restano solo le quasi uguali, mai preselezionate.
                accepted = distance <= PhotoRules.identicalHamming
            }
            guard accepted else { continue }
            links[i, default: []].append((j, identical))
            links[j, default: []].append((i, identical))
        }

        // La migliore: preferita, poi risoluzione, poi modificata più di recente, poi più pesante.
        func better(_ a: PhotoItem, _ b: PhotoItem) -> Bool {
            if a.isFavorite != b.isFavorite { return a.isFavorite }
            if a.pixels != b.pixels { return a.pixels > b.pixels }
            let ma = a.modified ?? .distantPast, mb = b.modified ?? .distantPast
            if ma != mb { return ma > mb }
            if a.bytes != b.bytes { return a.bytes > b.bytes }
            return a.id < b.id
        }

        // Gruppi a stella attorno alla copia migliore: entra solo chi è vicino a lei, non a un altro membro.
        // Così una sequenza di scatti che cambiano poco alla volta non diventa un unico gruppo.
        let ordered = links.keys.sorted { better(items[hashed[$0].index], items[hashed[$1].index]) }
        var assigned = Set<Int>()
        var groups: [PhotoGroup] = []
        for centre in ordered where !assigned.contains(centre) {
            let free = (links[centre] ?? []).filter { !assigned.contains($0.other) }
            guard !free.isEmpty else { continue }
            assigned.insert(centre)
            for link in free { assigned.insert(link.other) }
            let keep = items[hashed[centre].index]
            let copies = free.map { items[hashed[$0.other].index] }.sorted(by: better)
            let identicalIDs = Set(free.filter(\.identical).map { items[hashed[$0.other].index].id })
            groups.append(PhotoGroup(items: [keep] + copies, identicalIDs: identicalIDs))
        }
        return groups.sorted { $0.wastedBytes > $1.wastedBytes }
    }
}
