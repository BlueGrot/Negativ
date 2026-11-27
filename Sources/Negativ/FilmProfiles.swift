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
    /// What the values were learned from; nil = not trained on photos.
    var trainedOn: String? = nil
    /// The datasheet an untrained stock's starting values were simulated from; nil = generic values.
    var fromDatasheet: String? = nil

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

    /// The ten most common colour negative films, plus generic. Until trained on photos, each starts
    /// from its datasheet: the lab's datasheet_profiles.py simulates test colours through the stock's
    /// spectral sensitivity and characteristic curves, and fits these values so its negatives print
    /// like Generic prints the film it was learned on (Pro 400H's datasheet stands in for NPH400).
    static let builtIn: [FilmProfile] = [
        generic,
        FilmProfile(id: "kodak-portra-160",
                    name: "Kodak Portra 160",
                    fromDatasheet: "Kodak datasheet E-4051",
                    gamma: [1.0087, 0.98782, 0.90937],
                    mix: [-2.0922, 0.13483, -0.043497, 1.8867, 0.01294, -2.2026, 0.25962, 1.8972, 0.036155, -0.0080657, -1.8123, 1.9204],
                    curve: [0.12347, 2.5759, 1.3747, 0.45279]),
        FilmProfile(id: "kodak-portra-400",
                    name: "Kodak Portra 400",
                    fromDatasheet: "Kodak datasheet E-4050",
                    gamma: [0.97963, 0.97748, 0.93704],
                    mix: [-2.1265, -0.022087, 0.0022491, 1.9192, 0.07096, -2.1886, 0.13333, 1.8981, 0.027144, 0.0054686, -1.8004, 1.9005],
                    curve: [0.12347, 2.5759, 1.3747, 0.45474]),
        FilmProfile(id: "kodak-portra-800",
                    name: "Kodak Portra 800",
                    fromDatasheet: "Kodak datasheet E-4040",
                    gamma: [1.011, 0.99669, 0.91658],
                    mix: [-2.1165, -0.070687, -0.035695, 1.9282, 0.014391, -2.1753, 0.07051, 1.9034, 0.00092262, 0.029262, -1.8272, 1.8884],
                    curve: [0.12347, 2.5759, 1.3747, 0.47599]),
        FilmProfile(id: "kodak-ektar-100",
                    name: "Kodak Ektar 100",
                    fromDatasheet: "Kodak datasheet E-4046",
                    gamma: [1.0192, 1.0123, 0.97924],
                    mix: [-2.0628, -0.058004, -0.01537, 1.9055, -0.010963, -2.1459, 0.17435, 1.9239, 0.012684, 0.0066526, -1.8315, 1.9],
                    curve: [0.12347, 2.5759, 1.3747, 0.50142]),
        FilmProfile(id: "kodak-gold-200",
                    name: "Kodak Gold 200",
                    trainedOn: "Lab prints of Kodak Gold 100 (BlueNeg dataset, 10 frames); closer to them than the datasheet start on 7 of 10 frames from rolls it never saw",
                    gamma: [1.0516, 0.98119, 1.1631],
                    mix: [-2.0899, -0.076113, 9.5936e-05, 1.9664, -0.030036, -2.0422, 0.11952, 1.8674, 0.0085225, 0.017572, -1.8224, 1.8689],
                    curve: [0.12347, 2.5759, 1.3747, 0.56639]),
        FilmProfile(id: "kodak-ultramax-400",
                    name: "Kodak UltraMax 400",
                    fromDatasheet: "Kodak datasheet E-7023",
                    gamma: [1.0222, 0.98468, 0.92544],
                    mix: [-2.1039, -0.072121, -0.013545, 1.9173, 0.012918, -2.116, 0.040979, 1.9014, 0.0017156, 0.0078769, -1.8181, 1.9012],
                    curve: [0.12347, 2.5759, 1.3747, 0.47715]),
        FilmProfile(id: "kodak-colorplus-200",
                    name: "Kodak ColorPlus 200",
                    fromDatasheet: "Kodak Gold 200's datasheet (ColorPlus 200 has none)",
                    gamma: [0.99435, 0.98119, 1.0016],
                    mix: [-2.0691, -0.076113, 9.5936e-05, 1.9438, -0.030036, -2.0844, 0.11952, 1.9, 0.0085225, 0.017572, -1.7839, 1.8862],
                    curve: [0.12347, 2.5759, 1.3747, 0.52561]),
        FilmProfile(id: "fujifilm-400",
                    name: "Fujifilm 400",
                    alsoSoldAs: "Superia X-TRA 400",
                    fromDatasheet: "Fujifilm datasheet AF3-151E",
                    gamma: [0.85424, 0.88577, 0.8598],
                    mix: [-2.2032, 0.04477, -0.021424, 1.8701, 0.088044, -2.1509, -0.058617, 1.9444, -0.0059401, 0.081224, -1.8607, 1.8514],
                    curve: [0.12347, 2.5759, 1.3747, 0.50747]),
        FilmProfile(id: "kodak-vision3-500t",
                    name: "Kodak Vision3 500T",
                    alsoSoldAs: "CineStill 800T, Candido 800",
                    light: "tungsten",
                    fromDatasheet: "Kodak datasheet H-1-5219",
                    gamma: [0.98646, 0.95989, 0.93636],
                    mix: [-2.1381, -0.064628, -0.017124, 1.9348, 0.087559, -2.1321, -0.023202, 1.9215, -0.033085, 0.12549, -1.882, 1.8685],
                    curve: [0.12347, 2.5759, 1.3747, 0.48877]),
        FilmProfile(id: "kodak-vision3-250d",
                    name: "Kodak Vision3 250D / 50D",
                    alsoSoldAs: "Daylight cine film respools",
                    fromDatasheet: "Kodak datasheet H-1-5207",
                    gamma: [1.0178, 0.95536, 0.94043],
                    mix: [-2.1001, -0.12024, -0.020992, 1.9311, 0.0054678, -2.1093, 0.021209, 1.9047, 0.0029065, -1.4933e-05, -1.8013, 1.8696],
                    curve: [0.12347, 2.5759, 1.3747, 0.49262]),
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
