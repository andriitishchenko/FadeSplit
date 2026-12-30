import Foundation

struct SplitOptions: Sendable {
    enum Layout: String, Sendable {
        case together, separate
    }

    var layout: Layout
    /// Name of the tracks when they are all together; empty means the name of each mix.
    var name: String
    var skipDuplicates: Bool
    var output: URL
}

struct MixAnalysis: Sendable {
    struct Track: Sendable {
        let start: Double
        let end: Double
        let curve: [Float]
    }

    let duration: Double
    let tracks: [Track]
}

enum SplitEvent: Sendable {
    case analyzing(source: Int, progress: Double)
    case analyzed(source: Int, tracks: Int)
    case failed(source: Int, message: String)
    case matching
    case exporting(done: Int, total: Int)
    case exported(source: Int, tracks: Int, skipped: Int)
}

/// One conversion: finds the tracks of all mixes, leaves out the repeated ones and writes the rest.
struct SplitSession: Sendable {
    let sources: [URL]
    let options: SplitOptions
    let database: URL

    func run(onEvent: @escaping @Sendable (SplitEvent) -> Void) async throws {
        let names = mixNames()
        try checkOutput(names)
        let database = try SessionDatabase(url: database)
        try database.start(options, sources: sources)

        var files: [Int: AudioSource] = [:]
        try await withThrowingTaskGroup(of: (Int, Result<(AudioSource, MixAnalysis), any Error>).self) { group in
            var waiting = sources.enumerated().makeIterator()
            func startNext() {
                guard let (index, url) = waiting.next() else { return }
                group.addTask {
                    (index, Result { try Self.analyze(url) { onEvent(.analyzing(source: index, progress: $0)) } })
                }
            }
            for _ in 0..<max(1, ProcessInfo.processInfo.activeProcessorCount / 2) { startNext() }
            while let (index, result) = try await group.next() {
                switch result {
                case .success(let (file, analysis)):
                    try database.add(analysis, source: index)
                    files[index] = file
                    onEvent(.analyzed(source: index, tracks: analysis.tracks.count))
                case .failure(let error):
                    try database.setError(error.localizedDescription, source: index)
                    onEvent(.failed(source: index, message: error.localizedDescription))
                }
                startNext()
            }
        }

        if options.skipDuplicates {
            onEvent(.matching)
            try database.markDuplicates()
        }
        try await export(files, names: names, database: database, onEvent: onEvent)
        try database.finish()
    }

    private static func analyze(_ url: URL, progress: (Double) -> Void) throws -> (AudioSource, MixAnalysis) {
        let file = try AudioSource(url: url)
        let levels = try Loudness.read(url, progress: progress)
        let ranges = TrackFinder.tracks(in: levels)
        guard !ranges.isEmpty else { throw SplitError("The file has no sound.") }
        let second = Double(Loudness.perSecond)
        let tracks = ranges.map { range in
            // The loudness values stop at the last full step; the last track goes to the very end.
            MixAnalysis.Track(start: Double(range.lowerBound) / second,
                              end: range.upperBound == levels.count ? max(file.duration, Double(levels.count) / second)
                                  : Double(range.upperBound) / second,
                              curve: DuplicateFinder.curve(levels[range]))
        }
        return (file, MixAnalysis(duration: file.duration, tracks: tracks))
    }

    private func export(_ files: [Int: AudioSource], names: [String], database: SessionDatabase,
                        onEvent: (SplitEvent) -> Void) async throws {
        let tracks = try database.tracksToExport(), skipped = try database.duplicateCounts()
        // With a shared name the numbers go on from mix to mix, otherwise each mix starts from 0.
        let sequences = Dictionary(grouping: tracks) { sharedName == nil ? $0.source : 0 }.values
        var jobs = sequences.flatMap { sequence in
            let digits = max(3, String(sequence.count - 1).count)
            return sequence.enumerated().map { number, track in
                let name = sharedName ?? names[track.source], file = files[track.source]!
                let padding = String(repeating: "0", count: digits - String(number).count)
                let url = folder(for: names[track.source])
                    .appending(path: "\(name)_\(padding)\(number).\(file.fileExtension)")
                return (track: track, file: file, number: number + 1, name: name, url: url)
            }
        }.makeIterator()

        try await withThrowingTaskGroup(of: (Int64, URL).self) { group in
            func startNext() throws {
                guard let job = jobs.next() else { return }
                try FileManager.default.createDirectory(at: job.url.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                group.addTask {
                    try await job.file.write(from: job.track.start, to: job.track.end, number: job.number,
                                             album: job.name, to: job.url)
                    return (job.track.id, job.url)
                }
            }
            var done = 0
            onEvent(.exporting(done: done, total: tracks.count))
            for _ in 0..<4 { try startNext() }
            while let (id, url) = try await group.next() {
                try database.setFile(url, track: id)
                done += 1
                onEvent(.exporting(done: done, total: tracks.count))
                try startNext()
            }
        }
        let written = Dictionary(tracks.map { ($0.source, 1) }, uniquingKeysWith: +)
        for source in files.keys {
            onEvent(.exported(source: source, tracks: written[source] ?? 0, skipped: skipped[source] ?? 0))
        }
    }

    private var sharedName: String? {
        let name = Self.shortened(options.name.trimmingCharacters(in: .whitespacesAndNewlines))
        return options.layout == .together && !name.isEmpty ? name : nil
    }

    private func folder(for mix: String) -> URL {
        options.layout == .together ? options.output : options.output.appending(path: "\(mix)_tracks")
    }

    /// File names hold 255 bytes; this leaves room for the number and the extension.
    private static func shortened(_ name: String) -> String {
        var name = name
        while name.utf8.count > 230 { name.removeLast() }
        return name
    }

    /// File names of the mixes without extension; equal names from different folders get a number.
    private func mixNames() -> [String] {
        var used: Set<String> = []
        return sources.map { url in
            let base = Self.shortened(url.deletingPathExtension().lastPathComponent)
            var name = base, number = 2
            while !used.insert(name.lowercased()).inserted {
                name = "\(base) \(number)"
                number += 1
            }
            return name
        }
    }

    /// Tracks of an earlier conversion are never replaced or mixed with new ones.
    private func checkOutput(_ names: [String]) throws {
        if let sharedName, sharedName.contains("/") || sharedName.hasPrefix(".") {
            throw SplitError("The track name can’t contain “/” or start with a dot.")
        }
        for (folder, name) in sharedName.map({ [(options.output, $0)] }) ?? names.map({ (folder(for: $0), $0) }) {
            let prefix = name.lowercased() + "_"
            let old = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
            let isTaken = old.contains { file in
                let file = file.lowercased()
                guard file.hasPrefix(prefix) else { return false }
                let number = file.dropFirst(prefix.count).prefix { $0 != "." }
                return number.count >= 3 && number.allSatisfy(\.isNumber)
            }
            if isTaken {
                throw SplitError("“\(folder.lastPathComponent)” already has tracks named “\(name)”. Choose another folder.")
            }
        }
    }
}
