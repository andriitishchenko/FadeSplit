import Accelerate

/// Recognises the same recording in different mixes by its loudness curve.
///
/// Copies are encoded anew in every mix, so their bytes never match. On 1043 tracks from 17 real mixes
/// different recordings correlated below 0.75 and copies above 0.85, with nothing in between.
enum DuplicateFinder {
    private static let minCorrelation: Float = 0.85
    private static let maxShift = 2 * Loudness.perSecond     // the cuts of two copies may differ this much
    private static let window = 10 * Loudness.perSecond
    private static let maxDifference: Float = 3              // dB, typical difference inside any window

    /// Loudness prepared for comparing: silence is evened out, because encoders treat it differently.
    static func curve(_ levels: ArraySlice<Double>) -> [Float] {
        levels.map { Float(max($0, -60)) }
    }

    /// For each curve, the index of the earlier one it repeats.
    static func duplicates(in curves: [[Float]]) -> [Int?] {
        var unique: [Int] = []
        return curves.indices.map { i in
            if let original = unique.first(where: { isSame(curves[$0], curves[i]) }) { return original }
            unique.append(i)
            return nil
        }
    }

    static func isSame(_ a: [Float], _ b: [Float]) -> Bool {
        guard abs(a.count - b.count) <= maxShift else { return false }
        var best: (correlation: Float, a: ArraySlice<Float>, b: ArraySlice<Float>) = (0, [], [])
        for shift in -maxShift...maxShift {
            let x = a.dropFirst(max(shift, 0)), y = b.dropFirst(max(-shift, 0)), count = min(x.count, y.count)
            // A shorter overlap can match by chance.
            guard count >= maxShift, max(x.count, y.count) - count <= maxShift else { continue }
            let value = correlation(x.prefix(count), y.prefix(count))
            if value > best.correlation { best = (value, x.prefix(count), y.prefix(count)) }
        }
        guard best.correlation >= minCorrelation else { return false }

        // Every part must match, not only the track as a whole. One copy may be louder overall.
        let difference = vDSP.subtract(best.a, best.b)
        let gain = median(difference[...])
        let distance = difference.map { abs($0 - gain) }
        return stride(from: 0, to: max(1, distance.count - window + 1), by: window / 2).allSatisfy {
            median(distance[$0..<min($0 + window, distance.count)]) <= maxDifference
        }
    }

    private static func correlation(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>) -> Float {
        let x = vDSP.add(-vDSP.mean(a), a), y = vDSP.add(-vDSP.mean(b), b)
        let scale = (vDSP.sumOfSquares(x) * vDSP.sumOfSquares(y)).squareRoot()
        return scale > 0 ? vDSP.dot(x, y) / scale : 0
    }

    private static func median(_ values: ArraySlice<Float>) -> Float {
        values.sorted()[values.count / 2]
    }
}
