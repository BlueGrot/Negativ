import Foundation
import CoreImage
import Vision

/// Reads the film edge in a scan: the printed edge text ("KODAK 400TX", "EASTMAN 5219",
/// "KODAK PORTRA 400", frame numbers like "31" and "31A"), to tell the film stock and the frame
/// number. The text is read in all four turns and mirrored too, since a strip may lie either way
/// round and either side up.
enum EdgeReader {
    struct Reading: Codable, Equatable {
        /// What the edge says the film is, if it names a known stock or kind of film.
        var stock: Stock?
        /// The frame number printed beside the picture ("31", or "31A" for a half step).
        var frameNumber: String?
        /// The edge text was readable only mirrored: the strip was scanned base side up.
        var mirrored: Bool?
        /// Everything recognised, for display and debugging.
        var text: [String] = []
    }

    struct Stock: Codable, Equatable {
        var label: String          // what was read, e.g. "Kodak 400TX"
        var mode: FilmMode
        var film: String?          // FilmProfile id for colour negatives, when known
    }

    /// Edge text -> stock, first match wins. Patterns run on upper-case text with look-alike
    /// letters folded to Latin and runs of spaces collapsed.
    private static let rules: [(String, Stock)] = [
        // Cine film (Candido, CineStill and other respools carry Eastman's edge print)
        (#"\b[57]219\b|\b500T\b|CINESTILL|\b800T\b"#, Stock(label: "Kodak Vision3 500T", mode: .colorNegative, film: "kodak-vision3-500t")),
        (#"\b[57]207\b|\b250D\b"#, Stock(label: "Kodak Vision3 250D", mode: .colorNegative, film: "kodak-vision3-250d")),
        (#"\b[57]203\b|\b50D\b"#, Stock(label: "Kodak Vision3 50D", mode: .colorNegative, film: "kodak-vision3-250d")),
        // Kodak and Fuji colour negative
        (#"PORTRA ?160|\b160 ?[NV]C\b"#, Stock(label: "Kodak Portra 160", mode: .colorNegative, film: "kodak-portra-160")),
        (#"PORTRA ?400|\b400 ?[NUV]C\b"#, Stock(label: "Kodak Portra 400", mode: .colorNegative, film: "kodak-portra-400")),
        (#"PORTRA ?800"#, Stock(label: "Kodak Portra 800", mode: .colorNegative, film: "kodak-portra-800")),
        (#"EKTAR"#, Stock(label: "Kodak Ektar 100", mode: .colorNegative, film: "kodak-ektar-100")),
        (#"\bGB ?200\b|GOLD ?200"#, Stock(label: "Kodak Gold 200", mode: .colorNegative, film: "kodak-gold-200")),
        (#"\bGC ?400\b|ULTRA ?MAX|\bUMAX\b"#, Stock(label: "Kodak UltraMax 400", mode: .colorNegative, film: "kodak-ultramax-400")),
        (#"COLOR ?PLUS"#, Stock(label: "Kodak ColorPlus 200", mode: .colorNegative, film: "kodak-colorplus-200")),
        (#"SUPERIA|X-?TRA|FUJI(FILM|COLOR)? ?400\b"#, Stock(label: "Fujifilm 400", mode: .colorNegative, film: "fujifilm-400")),
        // Black and white
        (#"\b400 ?TX\b|\bTX ?400\b|TRI-?X"#, Stock(label: "Kodak Tri-X 400", mode: .bwNegative, film: nil)),
        (#"\bTMY|\bTMX|\bTMZ|T-?MAX"#, Stock(label: "Kodak T-Max", mode: .bwNegative, film: nil)),
        (#"\bHP ?5|\bFP ?4|DELTA|PAN ?F|KENTMERE|ILFORD ?SFX"#, Stock(label: "Ilford black and white", mode: .bwNegative, film: nil)),
        (#"FOMAPAN|ACROS|\bAPX\b|ORTHO"#, Stock(label: "Black and white", mode: .bwNegative, film: nil)),
        // Slide
        (#"EKTACHROME|\bE ?100\b|PROVIA|VELVIA|\bRDP|\bRVP"#, Stock(label: "Slide film", mode: .positive, film: nil)),
    ]

    private static let fold: [Character: Character] = [
        "А": "A", "В": "B", "Е": "E", "К": "K", "М": "M", "Н": "H", "О": "O", "Р": "P", "С": "C",
        "Т": "T", "Х": "X", "У": "Y", "З": "3", "І": "I", "Ј": "J", "Ѕ": "S", "Г": "T",
    ]

    static func normalise(_ s: String) -> String {
        String(s.uppercased().map { fold[$0] ?? $0 })
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    static func stock(in text: String) -> Stock? {
        let t = normalise(text)
        for (pattern, stock) in rules where t.range(of: pattern, options: .regularExpression) != nil { return stock }
        return nil
    }

    /// A frame number on its own: "7", "31", "31A", "00" (Kodak prints 00/0/X/E near the start).
    static func frameNumber(in text: String) -> String? {
        let t = normalise(text).trimmingCharacters(in: CharacterSet(charactersIn: " .,•:;-→>/|\\'"))
        guard t.range(of: #"^\d{1,2}A?$"#, options: .regularExpression) != nil,
              let n = Int(t.filter(\.isNumber)), n <= 40 else { return nil }
        return t
    }

    /// The scan as the camera would show it (its own tone curve: printed edge text stands out
    /// more than in the linear decode used for inversion).
    static func displayImage(_ url: URL, maxDim: CGFloat) -> CIImage? {
        if Pipeline.isRaw(url), let raw = CIRAWFilter(imageURL: url) {
            let m = max(raw.nativeSize.width, raw.nativeSize.height)
            if m > maxDim { raw.scaleFactor = Float(maxDim / m) }
            if let out = raw.outputImage { return out }
        }
        guard var img = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }
        let m = max(img.extent.width, img.extent.height)
        if m > maxDim { img = Pipeline.lanczos(img, scale: maxDim / m) }
        return img
    }

    /// How orange the film itself is (median red over blue of the film, as the camera saw it):
    /// a colour negative's mask makes it 1.6 or more, black-and-white film and slides stay near 1.
    static func filmOrange(_ url: URL) -> Float? {
        guard let src = displayImage(url, maxDim: 400) else { return nil }
        let img = src.transformed(by: CGAffineTransform(translationX: -src.extent.minX, y: -src.extent.minY))
        let w = Int(img.extent.width), h = Int(img.extent.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        CIContext().render(img, toBitmap: &px, rowBytes: w * 4, bounds: img.extent, format: .RGBA8,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        var ratios: [Float] = []
        let white = (0..<(w * h)).map { Int(px[$0 * 4 + 1]) }.sorted()[w * h * 98 / 100]   // the light box
        for i in 0..<(w * h) {
            let r = Float(px[i * 4]), g = Float(px[i * 4 + 1]), b = Float(px[i * 4 + 2])
            // film: clearly below the bare light, clearly above the dark holder
            guard g < Float(white) * 0.85, g > 25, b > 4 else { continue }
            ratios.append(r / b)
        }
        guard ratios.count > w * h / 20 else { return nil }
        ratios.sort()
        return ratios[ratios.count / 2]
    }

    private struct Seen { var text: String; var mirrored: Bool; var centre: CGPoint; var confidence: Float }

    /// Reads the edge of a scan. `frameCentre`: the picture's centre in the scan as stored (unit
    /// coordinates, origin top-left), to pick the frame number printed beside it; default the middle.
    static func read(_ url: URL, frameCentre: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> Reading? {
        guard let src = displayImage(url, maxDim: 3000) else { return nil }
        let img = src.transformed(by: CGAffineTransform(translationX: -src.extent.minX, y: -src.extent.minY))
        let size = img.extent.size
        var seen: [Seen] = []
        for mirrored in [false, true] {
            for o: CGImagePropertyOrientation in [.up, .right, .down, .left] {
                let orientation: CGImagePropertyOrientation = mirrored
                    ? [.up: .upMirrored, .right: .rightMirrored, .down: .downMirrored, .left: .leftMirrored][o]!
                    : o
                let turned = img.oriented(orientation)
                let back = img.orientationTransform(for: orientation).inverted()
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = false
                req.minimumTextHeight = 0.004
                try? VNImageRequestHandler(ciImage: turned).perform([req])
                for r in req.results ?? [] {
                    guard let c = r.topCandidates(1).first, c.confidence > 0.3 else { continue }
                    let b = r.boundingBox, e = turned.extent
                    let p = CGPoint(x: e.minX + b.midX * e.width, y: e.minY + b.midY * e.height).applying(back)
                    seen.append(Seen(text: c.string, mirrored: mirrored,
                                     centre: CGPoint(x: p.x / size.width, y: 1 - p.y / size.height),
                                     confidence: c.confidence))
                }
            }
        }
        var reading = Reading(text: seen.map { String(format: "%@%@ @%.2f,%.2f", $0.mirrored ? "mirrored: " : "", $0.text, $0.centre.x, $0.centre.y) })

        // Stock: the most often matched across turns, mirrored or not
        var votes: [String: (Stock, Int, Int)] = [:]   // label -> stock, plain count, mirrored count
        for s in seen {
            guard let st = stock(in: s.text) else { continue }
            var v = votes[st.label] ?? (st, 0, 0)
            if s.mirrored { v.2 += 1 } else { v.1 += 1 }
            votes[st.label] = v
        }
        if let best = votes.values.max(by: { $0.1 + $0.2 < $1.1 + $1.2 }) {
            reading.stock = best.0
            // Brand names read the right way round in only one of the two
            let brand = seen.filter { normalise($0.text).range(of: #"KODAK|EASTMAN|FUJI|ILFORD"#, options: .regularExpression) != nil }
            let plain = brand.filter { !$0.mirrored }.count, mirror = brand.filter(\.mirrored).count
            if plain + mirror > 0, plain == 0 || mirror == 0 { reading.mirrored = mirror > 0 }
        }

        // Frame number: whole numbers (not the "A" half steps) nearest the picture's centre,
        // read in the scan's true sense when we know it
        let numbers = seen.filter { reading.mirrored == nil || $0.mirrored == reading.mirrored! }
            .compactMap { s -> (String, Double)? in
                guard let n = frameNumber(in: s.text), !n.hasSuffix("A") else { return nil }
                return (n, Double(hypot(s.centre.x - frameCentre.x, s.centre.y - frameCentre.y)))
            }
        // The half-step marks either side of the picture, nA and (n+1)A, put frame n+1 between
        // them; they are read more reliably than the big number (which can come out as part of it)
        let halves = seen.filter { reading.mirrored == nil || $0.mirrored == reading.mirrored! }
            .compactMap { s -> (Int, CGPoint)? in
                guard let n = frameNumber(in: s.text), n.hasSuffix("A"), let v = Int(n.dropLast()) else { return nil }
                return (v, s.centre)
            }
        outer: for a in halves {
            for b in halves where b.0 == a.0 + 1 {
                let ab = CGPoint(x: b.1.x - a.1.x, y: b.1.y - a.1.y)
                let t = ((frameCentre.x - a.1.x) * ab.x + (frameCentre.y - a.1.y) * ab.y) / max(ab.x * ab.x + ab.y * ab.y, 1e-6)
                if t > 0.1, t < 0.9 { reading.frameNumber = String(b.0); break outer }
            }
        }
        if reading.frameNumber == nil, let n = numbers.min(by: { $0.1 < $1.1 }), n.1 < 0.35 { reading.frameNumber = n.0 }
        return reading
    }
}
