import Foundation

/// How a colour negative film stock is printed: what training on pairs of that film's negatives and
/// reference pictures of the same scenes can change. Untrained stocks use the generic values.
///
/// A trained profile is a JSON file named `<id>.json` in `~/Library/Application Support/Negativ/Film
/// Profiles/` (written by the lab's `train_profile.py`); it replaces the built-in values for that id
/// the next time Negativ starts, no rebuild needed.
struct FilmProfile: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    /// Other names the same film is sold under.
    var alsoSoldAs: String = ""
    /// Light the film is balanced for: "daylight" or "tungsten".
    var light: String = "daylight"
    /// What the values were learned from; nil = not trained (generic values).
    var trainedOn: String? = nil

    /// Per-channel power on the levelled density (0 = thinnest, 1 = densest), before the paper:
    /// evens out layers whose curves bend differently (crossover).
    var gamma: [Float] = [1, 1, 1]
    /// Per print channel: weights of the negative's R, G, B and an offset (12 values, row by row),
    /// giving the exposure the paper gets.
    var mix: [Float] = FilmProfile.genericMix
    /// Paper curve: white, black, centre, width (density = white + (black - white) /
    /// (1 + exp(-(x - centre) / width))).
    var curve: [Float] = [0.12347, 2.57591, 1.37468, 0.48853]
    /// Highlight shoulder width (density).
    var shoulder: Float = 0.12
    /// How much of the mid-tones' green-magenta tint auto levels remove (1 = all).
    var tintStrength: Float = 1

    /// Learned from lab prints of 11 Fuji NPH400 frames in the BlueNeg dataset (Copyrighted by
    /// Tien-Tsin Wong); tested on frames and stocks it never saw.
    static let genericMix: [Float] = [-2.12276, 0.00485, -0.00314, 1.90624,
                                      0.00011, -2.02885, -0.00919, 1.92361,
                                      0.01334, 0.00395, -1.80658, 1.89273]

    var isTrained: Bool { trainedOn != nil }

    static let generic = FilmProfile(id: "generic", name: "Generic colour negative",
                                     trainedOn: "Lab prints of Fuji NPH400 (BlueNeg dataset, 11 frames)")

    /// The ten most common colour negative films, plus generic. Untrained until data is gathered.
    static let builtIn: [FilmProfile] = [
        generic,
        FilmProfile(id: "kodak-portra-160", name: "Kodak Portra 160"),
        FilmProfile(id: "kodak-portra-400", name: "Kodak Portra 400"),
        FilmProfile(id: "kodak-portra-800", name: "Kodak Portra 800"),
        FilmProfile(id: "kodak-ektar-100", name: "Kodak Ektar 100"),
        FilmProfile(id: "kodak-gold-200", name: "Kodak Gold 200"),
        FilmProfile(id: "kodak-ultramax-400", name: "Kodak UltraMax 400"),
        FilmProfile(id: "kodak-colorplus-200", name: "Kodak ColorPlus 200"),
        FilmProfile(id: "fujifilm-400", name: "Fujifilm 400", alsoSoldAs: "Superia X-TRA 400"),
        FilmProfile(id: "kodak-vision3-500t", name: "Kodak Vision3 500T", alsoSoldAs: "CineStill 800T, Candido 800",
                    light: "tungsten"),
        FilmProfile(id: "kodak-vision3-250d", name: "Kodak Vision3 250D / 50D", alsoSoldAs: "Daylight cine film respools"),
    ]
}

/// Built-in profiles, with trained ones from disk in their place.
enum FilmProfiles {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Negativ/Film Profiles", isDirectory: true)
    }

    static let all: [FilmProfile] = {
        var list = FilmProfile.builtIn
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let p = try? JSONDecoder().decode(FilmProfile.self, from: data),
                  p.gamma.count == 3, p.mix.count == 12, p.curve.count == 4 else {
                NSLog("Negativ: skipped film profile %@ (unreadable)", url.lastPathComponent)
                continue
            }
            if let i = list.firstIndex(where: { $0.id == p.id }) { list[i] = p } else { list.append(p) }
        }
        return list
    }()

    private static let papers: [String: Paper] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, Paper($0)) })

    static func profile(_ id: String) -> FilmProfile { all.first { $0.id == id } ?? all[0] }
    static func paper(_ id: String) -> Paper { papers[id] ?? papers["generic"]! }
}
