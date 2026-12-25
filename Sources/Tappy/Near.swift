import Foundation

/// Tells the person at the microphone from everyone else in the room by how
/// loud they are. Someone a few steps away, or a phone playing, arrives much
/// softer than the voice that said “Hey Tappy”.
enum Near {
    static let frame = 320   // 20 ms at 16 kHz
    /// How much softer still counts as the same person. People trail off at the end.
    static let range = 13.0

    static func levels(_ samples: [Float]) -> [Double] {
        stride(from: 0, to: samples.count - frame + 1, by: frame).map { at in
            var sum: Float = 0; for i in at..<at + frame { sum += samples[i] * samples[i] }
            return Double(20 * log10(max(3e-5, sqrt(sum / Float(frame)))))
        }
    }
    /// How loud the closest voice is, or nil when there's hardly any.
    static func voice(_ levels: [Double]) -> Double? {
        guard levels.count > 10 else { return nil }
        let sorted = levels.sorted(), room = sorted[levels.count / 10], top = sorted[Int(Double(levels.count - 1) * 0.98)]
        guard top > room + 9, top > -58 else { return nil }
        let loud = sorted.filter { $0 > top - 20 }
        return loud[Int(Double(loud.count - 1) * 0.8)]
    }
    /// Silences what's too soft to be them. Keeps a little on both sides, so
    /// soft first and last sounds stay.
    static func only(_ samples: [Float], voice: Double, range: Double = Near.range) -> [Float] {
        let levels = levels(samples); var keep = [Bool](repeating: false, count: levels.count)
        // One loud click isn't a voice: 60 ms have to be.
        var run = 0
        for (i, level) in levels.enumerated() {
            run = level > voice - range ? run + 1 : 0
            if run >= 3 { for j in max(0, i - 14)...min(levels.count - 1, i + 12) { keep[j] = true } }
        }
        var out = samples
        for (i, on) in keep.enumerated() where !on { for j in i * frame..<(i + 1) * frame { out[j] = 0 } }
        for j in levels.count * frame..<samples.count where keep.last != true { out[j] = 0 }
        // Nothing before or after them.
        guard let first = keep.firstIndex(of: true), let last = keep.lastIndex(of: true) else { return [] }
        // A single short word needs some silence around it to be recognized.
        let quiet = [Float](repeating: 0, count: 6400)
        return quiet + out[first * frame..<min(out.count, (last + 1) * frame)] + quiet
    }
}
