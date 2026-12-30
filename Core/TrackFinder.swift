import Foundation

/// Finds the tracks of a mix by the fade-outs between them.
///
/// A boundary is a short, deep dip in loudness that follows a fade-out. Every dip gets a score,
/// then the best set of dips is chosen so that no track is shorter than `minTrack`.
enum TrackFinder {
    static let minTrack = 105 * Loudness.perSecond   // shortest track, about 2 minutes
    private static let minScore = 20.0               // how clear a fade-out must be
    private static let silence = -60.0               // quieter than this around a cut is left out of the tracks
    private static let abrupt = -35.0                // a dip louder than this is no fade-out: the next track starts at once
    private static let dipWindow = 6                 // a dip must stay quiet for this many values (0.3 s)
    private static let dipMinDepth = 12.0            // dB below the typical level, to be considered at all
    private static let dipSpacing = 5 * Loudness.perSecond  // only the deepest dip within this distance is kept

    /// Ranges of loudness values, one for each track. Empty if there is no sound.
    static func tracks(in levels: [Double]) -> [Range<Int>] {
        guard var start = levels.firstIndex(where: { $0 >= silence }),
              let last = levels.lastIndex(where: { $0 >= silence }) else { return [] }
        var tracks: [Range<Int>] = []
        for cut in chooseCuts(dips(in: levels), between: start, and: last + 1) {
            let quiet = silenceAround(cut, in: levels)
            // A pause longer than a track can hold several cuts; only the first one ends a track.
            if quiet.lowerBound > start { tracks.append(start..<quiet.lowerBound) }
            start = max(start, quiet.upperBound)
        }
        return tracks + [start..<levels.count]
    }

    private static func meanLevel(_ levels: [Double], _ start: Int, _ end: Int) -> Double {
        let start = max(start, 0), end = min(max(end, 0), levels.count)
        guard start < end else { return Loudness.floor }
        return 10 * log10(levels[start..<end].reduce(0) { $0 + pow(10, $1 / 10) } / Double(end - start))
    }

    private static func dips(in levels: [Double]) -> [(position: Int, score: Double)] {
        guard levels.count >= dipWindow else { return [] }
        let sound = levels.filter { $0 >= silence }.sorted()
        guard !sound.isEmpty else { return [] }
        let typical = sound[sound.count / 2], second = Loudness.perSecond
        let quiet = (0...(levels.count - dipWindow)).map { levels[$0..<($0 + dipWindow)].max()! }
        let order = quiet.indices.filter { quiet[$0] < typical - dipMinDepth }
            .sorted { (quiet[$0], $0) < (quiet[$1], $1) }
        var taken = [Bool](repeating: false, count: quiet.count)
        var dips: [(position: Int, score: Double)] = []
        for i in order where !taken[i] {
            for k in max(0, i - dipSpacing)..<min(quiet.count, i + dipSpacing) { taken[k] = true }
            let end = i + dipWindow, depth = typical - quiet[i]
            // Fade-out: the last second is much quieter than the seconds before it.
            let fade = meanLevel(levels, i - 10 * second, i - 4 * second) - meanLevel(levels, i - second, i)
            // A new track starts quieter than the old one ended. A pause before a
            // drop inside a song is the opposite: quiet before, loud after.
            let contrast = meanLevel(levels, i - 12 * second, i - 2 * second)
                - meanLevel(levels, end, end + 6 * second)
            dips.append((i, 0.5 * min(depth, 50) + min(max(fade, 0), 25) + min(max(contrast, -10), 10)))
        }
        return dips.sorted { $0.position < $1.position }
    }

    /// The dips with the best total score that are at least `minTrack` apart, also from both ends of the sound.
    private static func chooseCuts(_ dips: [(position: Int, score: Double)], between start: Int, and end: Int) -> [Int] {
        guard end - start >= 2 * minTrack else { return [] }
        let dips = dips.filter { $0.score > minScore && (start + minTrack)...(end - minTrack) ~= $0.position }
        var best: [(score: Double, last: Int?)] = [(0, nil)]  // best[k] uses the first k dips
        var links: [Int?] = [], allowed = 0  // how many dips are far enough before the current one
        for (k, dip) in dips.enumerated() {
            while dips[allowed].position <= dip.position - minTrack { allowed += 1 }
            links.append(best[allowed].last)
            let score = best[allowed].score + dip.score - minScore
            best.append(score > best[k].score ? (score, k) : best[k])
        }
        var cuts: [Int] = [], next = best.last?.last
        while let k = next {
            cuts.append(dips[k].position)
            next = links[k]
        }
        return cuts.reversed()
    }

    /// The silent range around a cut, or a single point if it is not silent.
    private static func silenceAround(_ cut: Int, in levels: [Double]) -> Range<Int> {
        let center = (cut..<(cut + dipWindow)).min { levels[$0] < levels[$1] }!
        var start = center, end = center
        if levels[center] > abrupt {
            // The dip is the quiet intro of the next track: cut where it begins.
            while start > 0, levels[start - 1] < levels[center] + 8 { start -= 1 }
            return start..<start
        }
        while start > 0, levels[start - 1] < silence { start -= 1 }
        while end < levels.count, levels[end] < silence { end += 1 }
        return start..<end
    }
}
