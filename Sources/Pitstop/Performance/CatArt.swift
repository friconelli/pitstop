import AppKit

/// Gatto che corre per la barra dei menu: silhouette di profilo, galoppo
/// rotatorio in 8 fotogrammi (con fase di sospensione raccolta e distesa).
/// Disegno vettoriale a tinta unica, usato come immagine template.
enum CatArt {
    /// 16 fotogrammi: le 8 pose disegnate più quelle a metà strada, per un movimento fluido.
    static let frameCount = 16
    static let size = NSSize(width: 28, height: 18)
    static let frames: [NSImage] = (0..<frameCount).map { makeFrame(pose(at: CGFloat($0) * CGFloat(poses.count) / CGFloat(frameCount))) }

    /// Posa in un punto qualsiasi del ciclo (0..<8), interpolando fra le due pose vicine.
    private static func pose(at x: CGFloat) -> Pose {
        let i = Int(x) % poses.count, u = x - CGFloat(Int(x))
        let a = poses[i], b = poses[(i + 1) % poses.count]
        if u == 0 { return a }
        func l(_ p: CGFloat, _ q: CGFloat) -> CGFloat { p + (q - p) * u }
        let lift = l(a.lift ?? 0, b.lift ?? 0)
        return Pose(stretch: l(a.stretch, b.stretch), arch: l(a.arch, b.arch), tilt: l(a.tilt, b.tilt),
                    lift: lift == 0 ? nil : lift,
                    front: zip(a.front, b.front).map { (l($0.0, $1.0), l($0.1, $1.1)) },
                    hind: zip(a.hind, b.hind).map { (l($0.0, $1.0), l($0.1, $1.1), l($0.2, $1.2)) },
                    tail: l(a.tail, b.tail < a.tail ? b.tail + 8 : b.tail))
    }

    // MARK: - Pose

    /// Posa di un fotogramma. Gli angoli sono in gradi rispetto alla verticale
    /// verso il basso: positivi = in avanti (verso il muso), negativi = indietro.
    private struct Pose {
        var stretch: CGFloat        // distanza anca-spalla: corpo allungato o raccolto
        var arch: CGFloat           // curvatura della schiena (positiva = inarcata)
        var tilt: CGFloat           // inclinazione del corpo in gradi (positiva = muso su)
        var lift: CGFloat?          // nil = la zampa più bassa tocca terra; altrimenti altezza dal suolo
        var front: [(CGFloat, CGFloat)]           // anteriori: braccio, avambraccio
        var hind: [(CGFloat, CGFloat, CGFloat)]   // posteriori: coscia, tibia, piede
        var tail: CGFloat           // fase dell'onda della coda
    }

    // Ciclo: sospensione distesa → appoggio anteriori → spinta → sospensione
    // raccolta → appoggio posteriori → spinta → di nuovo distesa.
    private static let poses: [Pose] = [
        Pose(stretch: 11.0, arch: 0.4, tilt: 1, lift: 1.7,
             front: [(52, 62), (40, 52)], hind: [(-48, -78, -88), (-36, -70, -78)], tail: 0),
        Pose(stretch: 10.5, arch: 0.5, tilt: -3, lift: nil,
             front: [(28, 22), (46, 58)], hind: [(-30, -75, -60), (-44, -76, -86)], tail: 1),
        Pose(stretch: 9.5, arch: 0.8, tilt: -6, lift: nil,
             front: [(10, -2), (24, 14)], hind: [(-5, -85, -40), (-18, -88, -62)], tail: 2),
        Pose(stretch: 8.2, arch: 1.6, tilt: -4, lift: nil,
             front: [(-22, -30), (-4, -12)], hind: [(30, -40, 0), (18, -55, -15)], tail: 3),
        Pose(stretch: 7.6, arch: 2.1, tilt: 0, lift: 0.7,
             front: [(-34, -8), (-22, 4)], hind: [(40, -12, 22), (28, -20, 12)], tail: 4),
        Pose(stretch: 7.6, arch: 1.8, tilt: 4, lift: nil,
             front: [(-18, -64), (4, -52)], hind: [(36, -26, 10), (50, 0, 34)], tail: 5),
        Pose(stretch: 9.0, arch: 0.8, tilt: 6, lift: nil,
             front: [(36, 6), (46, 26)], hind: [(10, -46, 0), (26, -30, 6)], tail: 6),
        Pose(stretch: 10.4, arch: 0.5, tilt: 3, lift: nil,
             front: [(52, 50), (58, 64)], hind: [(-22, -56, -42), (-6, -46, -16)], tail: 7),
    ]

    // MARK: - Geometria

    private static let groundY: CGFloat = 0.8
    private static let centerX: CGFloat = 14.2

    private static func dir(_ deg: CGFloat) -> CGVector {
        let r = deg * .pi / 180
        return CGVector(dx: sin(r), dy: -cos(r))
    }

    private static func add(_ p: CGPoint, _ v: CGVector, _ l: CGFloat) -> CGPoint {
        CGPoint(x: p.x + v.dx * l, y: p.y + v.dy * l)
    }

    /// Tubo affusolato: una catena di segmenti con raggio variabile, raccordati
    /// da cerchi. Ogni tratto è il guscio convesso di due cerchi.
    private static func tube(_ pts: [CGPoint], _ radii: [CGFloat]) -> NSBezierPath {
        let path = NSBezierPath()
        for i in 0..<pts.count {
            let r = radii[i]
            path.append(NSBezierPath(ovalIn: NSRect(x: pts[i].x - r, y: pts[i].y - r, width: 2 * r, height: 2 * r)))
        }
        for i in 0..<(pts.count - 1) {
            let a = pts[i], b = pts[i + 1], ra = radii[i], rb = radii[i + 1]
            let dx = b.x - a.x, dy = b.y - a.y
            let d = max(hypot(dx, dy), 0.001)
            let ux = dx / d, uy = dy / d
            // Tangenti esterne ai due cerchi.
            let s = (ra - rb) / d
            let c = sqrt(max(0, 1 - s * s))
            let n1 = CGVector(dx: ux * s - uy * c, dy: uy * s + ux * c)
            let n2 = CGVector(dx: ux * s + uy * c, dy: uy * s - ux * c)
            let q = NSBezierPath()
            q.move(to: CGPoint(x: a.x + n1.dx * ra, y: a.y + n1.dy * ra))
            q.line(to: CGPoint(x: b.x + n1.dx * rb, y: b.y + n1.dy * rb))
            q.line(to: CGPoint(x: b.x + n2.dx * rb, y: b.y + n2.dy * rb))
            q.line(to: CGPoint(x: a.x + n2.dx * ra, y: a.y + n2.dy * ra))
            q.close()
            path.append(q)
        }
        return path
    }

    /// Divide un tracciato nei suoi sotto-tracciati, così le parti sovrapposte
    /// non si annullano a vicenda per la regola di riempimento.
    private static func pieces(_ p: NSBezierPath) -> [NSBezierPath] {
        var out: [NSBezierPath] = []
        var cur = NSBezierPath()
        var pts = [NSPoint](repeating: .zero, count: 3)
        for i in 0..<p.elementCount {
            switch p.element(at: i, associatedPoints: &pts) {
            case .moveTo:
                if !cur.isEmpty { out.append(cur) }
                cur = NSBezierPath(); cur.move(to: pts[0])
            case .lineTo: cur.line(to: pts[0])
            case .curveTo, .cubicCurveTo: cur.curve(to: pts[2], controlPoint1: pts[0], controlPoint2: pts[1])
            case .closePath: cur.close()
            default: break
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// Corpo in coordinate locali (origine al centro, x verso il muso).
    private static func bodyPath(_ s: CGFloat, _ arch: CGFloat) -> NSBezierPath {
        let h = -s / 2, c = s / 2
        let p = NSBezierPath()
        p.move(to: CGPoint(x: h - 2.9, y: 0.4))                                   // groppa
        p.curve(to: CGPoint(x: c + 0.6, y: 2.7),                                   // schiena
                controlPoint1: CGPoint(x: h - 2.6, y: 3.0 + arch),
                controlPoint2: CGPoint(x: c - 2.5, y: 2.6 + arch * 0.9))
        p.curve(to: CGPoint(x: c + 3.0, y: -0.6),                                  // petto
                controlPoint1: CGPoint(x: c + 2.6, y: 2.7),
                controlPoint2: CGPoint(x: c + 3.3, y: 1.0))
        p.curve(to: CGPoint(x: c - 1.0, y: -2.6),                                  // sotto il petto
                controlPoint1: CGPoint(x: c + 2.7, y: -2.2),
                controlPoint2: CGPoint(x: c + 0.8, y: -2.8))
        p.curve(to: CGPoint(x: h + 1.4, y: -1.9),                                  // pancia, vita sottile
                controlPoint1: CGPoint(x: c - 2.6, y: -1.7 + arch * 0.3),
                controlPoint2: CGPoint(x: h + 3.2, y: -0.9 + arch * 0.3))
        p.curve(to: CGPoint(x: h - 2.9, y: 0.4),                                   // coscia
                controlPoint1: CGPoint(x: h - 0.6, y: -2.9),
                controlPoint2: CGPoint(x: h - 3.3, y: -1.6))
        p.close()
        return p
    }

    /// Testa con orecchie e muso, centrata nell'origine, rivolta a destra.
    private static func headPath() -> NSBezierPath {
        let p = NSBezierPath()
        // Cranio + guance: una forma morbida un po' più larga in basso.
        p.move(to: CGPoint(x: -2.4, y: 0.2))
        p.curve(to: CGPoint(x: 0.6, y: 2.4),
                controlPoint1: CGPoint(x: -2.4, y: 1.8), controlPoint2: CGPoint(x: -0.9, y: 2.5))
        p.curve(to: CGPoint(x: 2.6, y: 0.6),
                controlPoint1: CGPoint(x: 1.8, y: 2.3), controlPoint2: CGPoint(x: 2.3, y: 1.6))
        // Muso: piccolo naso sporgente.
        p.curve(to: CGPoint(x: 3.5, y: -0.4),
                controlPoint1: CGPoint(x: 3.1, y: 0.4), controlPoint2: CGPoint(x: 3.5, y: 0.1))
        p.curve(to: CGPoint(x: 1.6, y: -1.9),
                controlPoint1: CGPoint(x: 3.5, y: -1.2), controlPoint2: CGPoint(x: 2.6, y: -1.9))
        p.curve(to: CGPoint(x: -2.4, y: 0.2),
                controlPoint1: CGPoint(x: -0.6, y: -2.1), controlPoint2: CGPoint(x: -2.4, y: -1.4))
        p.close()
        // Orecchio posteriore e anteriore: triangoli a lati leggermente curvi.
        for (bx, tip) in [(CGFloat(-1.9), CGPoint(x: -1.3, y: 4.6)), (CGFloat(0.0), CGPoint(x: 1.1, y: 4.8))] {
            let e = NSBezierPath()
            e.move(to: CGPoint(x: bx, y: 1.2))
            e.curve(to: tip, controlPoint1: CGPoint(x: bx - 0.1, y: 2.6), controlPoint2: CGPoint(x: tip.x - 0.3, y: tip.y - 0.9))
            e.curve(to: CGPoint(x: bx + 2.0, y: 1.6), controlPoint1: CGPoint(x: tip.x + 0.3, y: tip.y - 1.0), controlPoint2: CGPoint(x: bx + 1.8, y: 2.6))
            e.close()
            p.append(e)
        }
        return p
    }

    // MARK: - Disegno

    private static func makeFrame(_ pose: Pose) -> NSImage {
        let img = NSImage(size: size, flipped: false) { _ in
            draw(pose)
            return true
        }
        img.isTemplate = true
        return img
    }

    private static func draw(_ pose: Pose) {
        let s = 6.2 + (pose.stretch - 7.2) * 0.8
        let t = pose.tilt * .pi / 180
        // Trasformazione locale → mondo, prima senza traslazione verticale.
        func world(_ p: CGPoint, _ y0: CGFloat) -> CGPoint {
            CGPoint(x: centerX + p.x * cos(t) - p.y * sin(t),
                    y: y0 + p.x * sin(t) + p.y * cos(t))
        }

        // Catene delle zampe a partire dalle articolazioni.
        func frontLeg(_ y0: CGFloat, _ a: (CGFloat, CGFloat)) -> [CGPoint] {
            let sh = world(CGPoint(x: s / 2 - 0.5, y: -0.1), y0)
            let el = add(sh, dir(a.0), 3.0)
            let pw = add(el, dir(a.1), 2.8)
            return [sh, el, pw]
        }
        func hindLeg(_ y0: CGFloat, _ a: (CGFloat, CGFloat, CGFloat)) -> [CGPoint] {
            let hp = world(CGPoint(x: -s / 2 + 0.1, y: -0.2), y0)
            let kn = add(hp, dir(a.0), 2.7)
            let hk = add(kn, dir(a.1), 2.4)
            let pw = add(hk, dir(a.2), 1.7)
            return [hp, kn, hk, pw]
        }

        // Altezza del corpo: la zampa più bassa tocca terra (o resta sollevata).
        var minY = CGFloat.greatestFiniteMagnitude
        for a in pose.front { minY = min(minY, frontLeg(0, a).last!.y) }
        for a in pose.hind { minY = min(minY, hindLeg(0, a).last!.y) }
        let y0 = groundY + 0.65 - minY + (pose.lift ?? 0)

        // Ogni pezzo si riempie a parte: l'unione delle forme nere dà la silhouette.
        var shape: [NSBezierPath] = []

        // Zampe: coscia piena in alto, sottili verso la zampetta.
        for a in pose.front { shape.append(contentsOf: pieces(tube(frontLeg(y0, a), [1.45, 0.85, 0.72]))) }
        for a in pose.hind { shape.append(contentsOf: pieces(tube(hindLeg(y0, a), [2.3, 1.1, 0.62, 0.72]))) }

        // Corpo.
        let body = bodyPath(s, pose.arch)
        var rot = AffineTransform(rotationByRadians: t)
        rot.append(AffineTransform(translationByX: centerX, byY: y0))
        body.transform(using: rot)
        shape.append(contentsOf: pieces(body))

        // Testa protesa in avanti, quasi ferma: compensa metà inclinazione.
        let neck = world(CGPoint(x: s / 2 + 1.0, y: 1.2), y0)
        let head = CGPoint(x: neck.x + 2.0, y: neck.y + 1.3)
        shape.append(contentsOf: pieces(tube([neck, head], [2.1, 1.9])))
        var ht = AffineTransform(scale: 1.2)
        ht.append(AffineTransform(rotationByRadians: -t * 0.5))
        ht.append(AffineTransform(translationByX: head.x, byY: head.y))
        let hp = headPath()
        hp.transform(using: ht)
        shape.append(contentsOf: pieces(hp))

        // Coda: lungo arco che sale dietro la groppa; la punta ondeggia.
        let base = world(CGPoint(x: -s / 2 - 1.4, y: 1.6), y0)
        let ph = pose.tail / 8 * 2 * .pi
        let p1 = CGPoint(x: base.x - 2.4, y: base.y + 0.2 + 0.4 * sin(ph))
        let p2 = CGPoint(x: base.x - 4.6, y: base.y + 2.6 + 1.0 * sin(ph - 0.9))
        let p3 = CGPoint(x: base.x - 5.0 + 0.6 * cos(ph - 1.8), y: base.y + 5.0 + 1.0 * sin(ph - 1.8))
        var pts: [CGPoint] = []
        var radii: [CGFloat] = []
        let n = 12
        for k in 0...n {
            let u = CGFloat(k) / CGFloat(n), v = 1 - u
            let a = v * v * v, b = 3 * v * v * u, c = 3 * v * u * u, d = u * u * u
            pts.append(CGPoint(x: a * base.x + b * p1.x + c * p2.x + d * p3.x,
                               y: a * base.y + b * p1.y + c * p2.y + d * p3.y))
            radii.append(1.05 - 0.42 * u)
        }
        shape.append(contentsOf: pieces(tube(pts, radii)))

        NSColor.black.setFill()
        shape.forEach { $0.fill() }

        // Occhio ritagliato, a mandorla.
        if let ctx = NSGraphicsContext.current {
            ctx.saveGraphicsState()
            ctx.compositingOperation = .clear
            let eye = NSBezierPath(ovalIn: NSRect(x: 0.75, y: 0.15, width: 1.0, height: 1.1))
            eye.transform(using: ht)
            eye.fill()
            ctx.restoreGraphicsState()
        }
    }
}
