import AppKit
import Observation

@MainActor @Observable
final class SplitModel {
    struct Mix: Identifiable {
        enum State {
            case waiting
            case analyzing(Double)
            case analyzed(tracks: Int)
            case done(tracks: Int, skipped: Int)
            case failed(String)
        }

        let id = UUID()
        let url: URL
        var state = State.waiting
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    enum Phase: Equatable {
        case ready, listening, matching
        case saving(done: Int, total: Int)
        case finished
    }

    var mixes: [Mix] = []
    var layout = SplitOptions.Layout.together
    var name = ""
    var skipDuplicates = true
    var error: String?
    private(set) var phase = Phase.ready
    /// The panel for the output folder is open.
    private(set) var isChoosing = false

    /// Every running copy of the app has its own database; each conversion starts it anew.
    private let database = FileManager.default.temporaryDirectory
        .appending(path: "FadeSplit-\(ProcessInfo.processInfo.processIdentifier).sqlite")

    var isWorking: Bool { phase != .ready && phase != .finished }
    var savedTracks: Int { mixes.reduce(0) { if case .done(let tracks, _) = $1.state { $0 + tracks } else { $0 } } }

    /// Progress of the whole conversion, 0 to 1. Listening takes about nine tenths of the time.
    var progress: Double {
        switch phase {
        case .ready: return 0
        case .listening:
            let heard = mixes.reduce(0.0) {
                switch $1.state {
                case .waiting: $0
                case .analyzing(let progress): $0 + progress
                case .analyzed, .done, .failed: $0 + 1
                }
            }
            return 0.9 * heard / Double(max(1, mixes.count))
        case .matching: return 0.9
        case .saving(let done, let total): return 0.9 + 0.1 * Double(done) / Double(max(1, total))
        case .finished: return 1
        }
    }

    func add(_ urls: [URL]) {
        guard !isWorking else { return }
        if phase == .finished {
            mixes = []
            phase = .ready
        }
        // Finder hands over the files in no useful order.
        for url in urls.sorted(using: KeyPathComparator(\.lastPathComponent, comparator: .localizedStandard))
        where !mixes.contains(where: { $0.url == url }) {
            mixes.append(Mix(url: url))
        }
    }

    func remove(_ mix: Mix) {
        mixes.removeAll { $0.id == mix.id }
    }

    /// The tracks of the last conversion.
    func tracks() throws -> [SessionDatabase.Entry] {
        guard !isWorking else { throw SplitError("A conversion is running.") }
        guard FileManager.default.fileExists(atPath: database.path(percentEncoded: false)) else {
            throw SplitError("Nothing has been split yet.")
        }
        return try SessionDatabase(existing: database).entries()
    }

    func chooseFolderAndSplit() {
        guard !isWorking, !isChoosing else { return }
        isChoosing = true
        error = nil
        Task {
            let output = await Self.chooseFolder()
            isChoosing = false
            if let output { await split(to: output) }
        }
    }

    /// Shown from the run loop: inside a task the panel would hold up all others of the main thread.
    private static func chooseFolder() async -> URL? {
        await withCheckedContinuation { answer in
            RunLoop.main.perform {
                MainActor.assumeIsolated { answer.resume(returning: runPanel()) }
            }
        }
    }

    private static func runPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "Choose a folder for the tracks"
        panel.prompt = "Split"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Converts all mixes.
    func split(to output: URL) async {
        guard begin() else { return }
        await convert(to: output)
    }

    /// Like `split`, but returns at once, with the phase already changed.
    func startSplit(to output: URL) {
        guard begin() else { return }
        Task { await convert(to: output) }
    }

    private func begin() -> Bool {
        guard !isWorking else { return false }
        phase = .listening
        error = nil
        for index in mixes.indices { mixes[index].state = .waiting }
        return true
    }

    private func convert(to output: URL) async {
        // Without this macOS slows the app down while its window is hidden.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Splitting mixes")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let options = SplitOptions(layout: layout, name: name, skipDuplicates: skipDuplicates, output: output)
        let sources = mixes.map(\.url)
        let scoped = sources.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        do {
            let session = SplitSession(sources: sources, options: options, database: database)
            let (events, continuation) = AsyncThrowingStream.makeStream(of: SplitEvent.self)
            Task.detached(priority: .userInitiated) {
                do {
                    try await session.run { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            for try await event in events { handle(event) }
            phase = .finished
        } catch {
            self.error = error.localizedDescription
            phase = .ready
        }
    }

    private func handle(_ event: SplitEvent) {
        switch event {
        case .analyzing(let source, let progress): mixes[source].state = .analyzing(progress)
        case .analyzed(let source, let tracks): mixes[source].state = .analyzed(tracks: tracks)
        case .failed(let source, let message): mixes[source].state = .failed(message)
        case .matching: phase = .matching
        case .exporting(let done, let total): phase = .saving(done: done, total: total)
        case .exported(let source, let tracks, let skipped):
            mixes[source].state = .done(tracks: tracks, skipped: skipped)
        }
    }
}
