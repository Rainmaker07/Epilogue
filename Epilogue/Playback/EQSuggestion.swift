import Foundation

/// Equalizer suggestions, from a song's genre or from its sound. Nothing is changed until you pick one.
enum EQSuggestion {
    /// Words in a genre's name and the preset that suits it. The first match wins, so the narrower ones come first.
    private static let rules: [(words: [String], preset: String)] = [
        (["classical", "orchestra", "opera", "baroque", "symphon", "score", "soundtrack"], "Classical"),
        (["ambient", "chill", "lounge", "new age", "easy listening", "downtempo", "sleep"], "Late Night"),
        (["hip hop", "hip-hop", "rap", "trap", "electro", "dance", "house", "techno", "trance", "drum", "dubstep",
          "reggae", "r&b", "funk", "disco"], "Bass Boost"),
        (["rock", "metal", "punk", "grunge", "hardcore", "alternative"], "Rock"),
        (["vocal", "singer", "folk", "acoustic", "jazz", "blues", "country", "soul", "gospel", "spoken", "pop"], "Vocal"),
    ]

    /// The preset for the first genre that's recognised.
    static func preset(forGenres genres: [String]) -> String? {
        for genre in genres {
            let name = genre.lowercased()
            if let rule = rules.first(where: { $0.words.contains(where: name.contains) }) { return rule.preset }
        }
        return nil
    }

    /// Roughly how loud each band is in a balanced recording, in dB against the middle ones.
    private static let typical: [Double] = [-1, 4, 4, 3, 2, 0, -2, -4, -7, -13]

    /// Half of the way from this song's balance back to a typical one, at most 6 dB per band.
    /// `energy` is the mean energy per band. Nil when there was next to nothing to hear.
    static func gains(fromEnergy energy: [Double]) -> [Float]? {
        guard energy.count == 10 else { return nil }
        let levels: [Double?] = energy.map { $0 > 1e-9 ? 10 * log10($0) : nil }
        // Measured against the middle bands, which nearly every recording has.
        var differences: [Double] = []
        for band in 1...8 {
            if let level = levels[band] { differences.append(level - typical[band]) }
        }
        guard differences.count >= 4 else { return nil }
        let middle = differences.reduce(0, +) / Double(differences.count)
        return (0..<10).map { band -> Float in
            guard let level = levels[band] else { return 0 }
            var gain = -(level - typical[band] - middle) / 2
            // The very lowest and highest can't be conjured up: only a little is added there.
            let most: Double = band == 0 || band == 9 ? 3 : 6
            gain = min(most, max(-6, gain))
            return Float((gain * 2).rounded() / 2)
        }
    }
}
