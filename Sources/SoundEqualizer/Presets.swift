import Foundation

/// A 10-band preset. Gains are in dB for: 32, 64, 125, 250, 500, 1K, 2K, 4K, 8K, 16K Hz.
struct Preset: Identifiable, Hashable {
    let id: String
    let name: String
    let gains: [Float]

    static let customID = "custom"
    static let flatID = "flat"

    static let builtIn: [Preset] = [
        Preset(id: flatID, name: "Flat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        Preset(id: "bass-boost", name: "Bass Boost", gains: [6, 5, 4, 2, 0.5, 0, 0, 0, 0, 0]),
        Preset(id: "bass-reducer", name: "Bass Reducer", gains: [-6, -5, -4, -2, -0.5, 0, 0, 0, 0, 0]),
        Preset(id: "treble-boost", name: "Treble Boost", gains: [0, 0, 0, 0, 0, 0.5, 2, 4, 5, 6]),
        Preset(id: "treble-reducer", name: "Treble Reducer", gains: [0, 0, 0, 0, 0, -0.5, -2, -4, -5, -6]),
        Preset(id: "vocal", name: "Vocal Booster", gains: [-2, -2, -1, 0, 2, 3.5, 3.5, 2, 0, -1]),
        Preset(id: "spoken-word", name: "Spoken Word / Podcast", gains: [-4, -3, -1, 0, 2, 3.5, 3.5, 2.5, 1, 0]),
        Preset(id: "loudness", name: "Loudness", gains: [5, 4, 2, 0, -1, -1, 0, 1, 3, 4]),
        Preset(id: "laptop-speakers", name: "MacBook Speakers", gains: [-4, -1, 2, 2, 0, 0, 0, 1, 1.5, 1]),
        Preset(id: "rock", name: "Rock", gains: [4, 3, 2, 0, -1, -1, 0, 2, 3, 4]),
        Preset(id: "pop", name: "Pop", gains: [-1, 0, 2, 3, 3.5, 2, 0, -1, -1, -1]),
        Preset(id: "hip-hop", name: "Hip-Hop", gains: [5, 4.5, 1.5, 2, -1, -1, 1, -0.5, 1, 2]),
        Preset(id: "electronic", name: "Electronic", gains: [5, 4, 1, 0, -1, 1, 0, 1, 3, 4]),
        Preset(id: "jazz", name: "Jazz", gains: [3, 2, 1, 1.5, -1, -1, 0, 1, 2, 3]),
        Preset(id: "classical", name: "Classical", gains: [3, 2, 1, 0, 0, 0, 0, 1, 2, 3]),
        Preset(id: "acoustic", name: "Acoustic", gains: [3, 3, 2, 1, 1.5, 1, 2, 2.5, 2, 1]),
        // Speech clarity: cut rumble and boominess, lift presence (2–4 kHz) and consonants, tame hiss.
        Preset(id: "clear-voice", name: "Clear Voice", gains: [-6, -5, -3, -1.5, 0, 2, 4, 4.5, 2, -1]),
        Preset(id: "deep-bass", name: "Deep Bass", gains: [8, 6.5, 4, 1, -0.5, -1, 0, 0, 0, 0]),
        Preset(id: "movie", name: "Movie / Cinema", gains: [4, 3, 1, 0, -0.5, 1, 2.5, 2, 2, 2.5]),
        Preset(id: "gaming", name: "Gaming", gains: [3, 2.5, 0, -1, -1, 0.5, 2.5, 4, 3, 1.5]),
        Preset(id: "night", name: "Night Mode", gains: [-6, -4.5, -2, 0, 1, 2, 2, 0, -2, -3]),
        Preset(id: "headphones", name: "Headphones", gains: [2, 1.5, 0.5, 0, -0.5, 0, 1, 2, 1.5, 0]),
        Preset(id: "rnb", name: "R&B", gains: [4.5, 5, 2.5, -1, -1.5, 1, 1.5, 1.5, 2, 2.5]),
        Preset(id: "dance", name: "Dance", gains: [5, 4, 1.5, 0, 0, -1, -0.5, 1, 3, 3.5]),
        Preset(id: "piano", name: "Piano", gains: [1, 0.5, 0, 1.5, 2, 1, 2.5, 3, 2, 2.5]),
        Preset(id: "lounge", name: "Soft / Lounge", gains: [-2, -1, 0, 1, 2, 1.5, 0, -1, -2, -3]),
    ]

    /// 1-based position in the built-in list (shown next to the name), nil for Custom.
    static func number(of id: String) -> Int? {
        builtIn.firstIndex { $0.id == id }.map { $0 + 1 }
    }

    static func builtIn(id: String) -> Preset? {
        builtIn.first { $0.id == id }
    }
}
