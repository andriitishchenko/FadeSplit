import AudioToolbox
import SQLite3
import XCTest

final class FadeSplitTests: XCTestCase {
    private var folder: URL!
    private var output: URL { folder.appending(path: "out") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    // MARK: Boundaries

    func testCutsAtFadeOutsOnly() {
        // The pause inside the second song is as deep as a gap, but the music returns louder at once.
        var pause = song(2, seconds: 200)
        for i in 2000..<2010 { pause[i] = -70 }
        let levels = song(1, seconds: 130) + gap + pause + gap + song(3, seconds: 150)
        let tracks = TrackFinder.tracks(in: levels)
        XCTAssertEqual(tracks.count, 3)
        XCTAssertEqual(Double(tracks[1].lowerBound) / 20, 131, accuracy: 0.5)
        XCTAssertEqual(Double(tracks[2].lowerBound) / 20, 332, accuracy: 0.5)
        XCTAssertEqual(tracks.last?.upperBound, levels.count)
    }

    func testNoTrackIsTooShort() {
        let levels = (0..<12).flatMap { song($0, seconds: 40) + gap }
        let tracks = TrackFinder.tracks(in: levels)
        XCTAssertGreaterThan(tracks.count, 1)
        XCTAssertTrue(tracks.dropLast().allSatisfy { $0.count >= TrackFinder.minTrack - 40 })
    }

    func testSilenceAndEmptyInputHaveNoTracks() {
        XCTAssertTrue(TrackFinder.tracks(in: []).isEmpty)
        XCTAssertTrue(TrackFinder.tracks(in: [Double](repeating: -100, count: 5000)).isEmpty)
        XCTAssertEqual(TrackFinder.tracks(in: [-10, -10]), [0..<2])
    }

    func testLongSilenceAnywhere() {
        let silence = [Double](repeating: -100, count: 5000)
        let levels = silence + song(1, seconds: 130) + silence + song(2, seconds: 130) + silence
        let tracks = TrackFinder.tracks(in: levels)
        XCTAssertEqual(tracks.map(\.lowerBound), [5000, 12600])
        XCTAssertEqual(Double(tracks[0].upperBound), 7600, accuracy: 5)
    }

    // MARK: Duplicates

    func testRecognisesCopyThatIsShiftedAndLouder() {
        let original = curve(1)
        XCTAssertTrue(DuplicateFinder.isSame(original, original.dropFirst(15).map { $0 + 2 }))
    }

    func testKeepsDifferentTracks() {
        var changed = curve(1)
        for i in 1000..<1300 { changed[i] = curve(2)[i] - 8 }
        XCTAssertFalse(DuplicateFinder.isSame(curve(1), curve(2)))
        XCTAssertFalse(DuplicateFinder.isSame(curve(1), changed), "one part differs")
        XCTAssertFalse(DuplicateFinder.isSame(curve(1), Array(curve(1).dropLast(100))), "5 seconds shorter")
        XCTAssertEqual(DuplicateFinder.duplicates(in: [curve(1), curve(2), curve(1), curve(2)]), [nil, nil, 0, 1])
    }

    func testVeryShortTracksAreNotDuplicatesByChance() {
        for count in [10, 30, 42] {
            for seed in 1...50 {
                let a = curve(seed).prefix(count), b = curve(seed + 100).prefix(count)
                XCTAssertFalse(DuplicateFinder.isSame(Array(a), Array(b)), "\(count) values, seed \(seed)")
            }
        }
    }

    // MARK: Whole sessions

    func testTogetherSkipsDuplicatesAcrossMixes() async throws {
        let mixes = [try mix("a", [1, 2]), try mix("b", [2, 3])]
        let events = try await split(mixes)
        XCTAssertEqual(files(), ["a_000.wav", "a_001.wav", "b_000.wav"])
        XCTAssertEqual(events, ["0: 2+0", "1: 1+1"])
        XCTAssertEqual(try rows("""
            SELECT a.source_id || a.position || b.source_id || b.position || (a.file IS NULL)
            FROM track a JOIN track b ON a.duplicate_of = b.id
            """), ["10011"])
        XCTAssertEqual(try rows("SELECT COUNT(*) FROM track WHERE file IS NOT NULL"), ["3"])
        XCTAssertEqual(try rows("SELECT finished_at IS NOT NULL FROM session"), ["1"])
    }

    func testKeepsDuplicatesWhenAsked() async throws {
        try await split([mix("a", [1, 2]), mix("b", [2, 3])], skipDuplicates: false)
        XCTAssertEqual(files(), ["a_000.wav", "a_001.wav", "b_000.wav", "b_001.wav"])
    }

    func testSharedNameNumbersAllTracksInOrder() async throws {
        try await split([mix("a", [1, 2]), mix("b", [3, 4])], name: " party ")
        XCTAssertEqual(files(), ["party_000.wav", "party_001.wav", "party_002.wav", "party_003.wav"])
        let first = try levels("party_002.wav"), third = song(3, seconds: 110)
        XCTAssertTrue(DuplicateFinder.isSame(DuplicateFinder.curve(first[...]), DuplicateFinder.curve(third[...])))
    }

    func testSeparateFolders() async throws {
        try await split([mix("a", [1, 2]), mix("b", [3])], layout: .separate, name: "ignored")
        XCTAssertEqual(files(), ["a_tracks/a_000.wav", "a_tracks/a_001.wav", "b_tracks/b_000.wav"])
    }

    func testEqualMixNamesGetDifferentTrackNames() async throws {
        try FileManager.default.createDirectory(at: folder.appending(path: "x"), withIntermediateDirectories: true)
        try await split([mix("a", [1]), mix("x/A", [2])])
        XCTAssertEqual(files(), ["A 2_000.wav", "a_000.wav"])
    }

    func testVeryLongNames() async throws {
        let long = String(repeating: "ы", count: 250)
        try await split([mix(long, [1])], layout: .separate)
        try await split([mix("a", [1])], name: long + long)
        XCTAssertEqual(files().count, 2)
    }

    func testWritingNeverReplacesAFileAndLeavesNoRemains() async throws {
        let url = output.appending(path: "x.wav")
        try Data("old".utf8).write(to: url)
        do {
            try await AudioSource(url: mix("a", [1])).write(from: 0, to: 5, number: 1, album: "a", to: url)
            XCTFail("must refuse")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: url), Data("old".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path(percentEncoded: false)), ["x.wav"])
    }

    func testNeverReplacesTracks() async throws {
        let mixes = [try mix("a", [1])]
        let old = output.appending(path: "a_007.mp3")
        try Data("old".utf8).write(to: old)
        do {
            try await split(mixes)
            XCTFail("must refuse")
        } catch {}
        XCTAssertEqual(files(), ["a_007.mp3"])
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
    }

    func testBrokenFileDoesNotStopTheOthers() async throws {
        let broken = folder.appending(path: "broken.mp3")
        try Data("not audio at all".utf8).write(to: broken)
        let events = try await split([broken, mix("a", [1])])
        XCTAssertEqual(events, ["0: failed", "1: 1+0"])
        XCTAssertEqual(files(), ["a_000.wav"])
        XCTAssertEqual(try rows("SELECT error IS NOT NULL FROM source ORDER BY id"), ["1", "0"])
    }

    func testPCMInTheOtherByteOrderIsKeptExactly() throws {
        let samples: [Int16] = (0..<16000).map { Int16(truncatingIfNeeded: $0 &* 7919) }
        func format(_ order: AudioFormatFlags) -> AudioStreamBasicDescription {
            AudioStreamBasicDescription(
                mSampleRate: 8000, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | order, mBytesPerPacket: 2,
                mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        }
        // macOS does not write these files itself: AIFF-C with little-endian samples, and QuickTime.
        let bytes = samples.withUnsafeBytes { Data($0) }
        for (name, data, result) in [("a.aifc", littleEndianAIFC(bytes), "aifc"), ("a.mov", quickTime(bytes), "wav"),
                                     ("b.mov", quickTime(bytes, bits: 8), "wav")] {
            let url = folder.appending(path: name), part = output.appending(path: "\(name).\(result)")
            try data.write(to: url)
            let source = try AudioSource(url: url)
            XCTAssertEqual(source.fileExtension, result)
            let written = expectation(description: name)
            Task {
                do { try await source.write(from: 0.5, to: 1.5, number: 1, album: "a", to: part) } catch { XCTFail("\(name): \(error)") }
                written.fulfill()
            }
            wait(for: [written], timeout: 10)
            let file = try AudioFile(reading: part)
            XCTAssertEqual(file.length, 8000)
            try file.setClientFormat(format(0))
            var read = [Int16](repeating: 0, count: 8000)
            XCTAssertEqual(try file.read(into: &read, frames: 8000, format: format(0)), 8000)
            // With 8 bits only the upper half of each sample is in the file.
            let expected = samples[4000..<12000].map { name == "b.mov" ? $0 & ~0xFF : $0 }
            XCTAssertEqual(read, expected, name)
        }
    }

    func testExtensionFitsTheFormat() throws {
        let format = AudioStreamBasicDescription(
            mSampleRate: 8000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | kAudioFormatFlagIsBigEndian,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        for (name, type, expected) in [("a", kAudioFileAIFFType, "aiff"), ("a.AIF", kAudioFileAIFFType, "aif"),
                                       ("a.wav", kAudioFileCAFType, "caf")] {
            let made = folder.appending(path: "made"), url = folder.appending(path: name)
            let file = try AudioFile(writing: made, type: type, format: format)
            var samples = [Int16](repeating: 1, count: 100)
            try file.write(&samples, frames: 100, format: format)
            try file.close()
            try FileManager.default.moveItem(at: made, to: url)
            XCTAssertEqual(try AudioSource(url: url).fileExtension, expected, name)
            try FileManager.default.removeItem(at: url)
        }
    }

    func testBadNamesAreRefused() async throws {
        for name in ["a/b", ".hidden"] {
            do {
                try await split([mix("a", [1])], name: name)
                XCTFail("must refuse \(name)")
            } catch {}
        }
        XCTAssertEqual(files(), [])
    }

    // MARK: MP3

    func testMP3FramesAreCopiedExactly() throws {
        // 1000 frames of 26.12 ms with a counter inside, a tag before them and garbage in the middle.
        var data = Data("ID3".utf8) + Data([3, 0, 0, 0, 0, 0, 4, 9, 9, 9, 9])
        for i in 0..<1000 {
            if i == 500 { data.append(Data(repeating: 0xFF, count: 37)) }
            data.append(Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 409) + withUnsafeBytes(of: UInt32(i).bigEndian) { Data($0) })
        }
        let url = folder.appending(path: "a.mp3")
        try data.write(to: url)
        let file = try MP3File(url: url)
        XCTAssertEqual(file.duration, 1000 * 1152 / 44100, accuracy: 0.001)

        let part = folder.appending(path: "part.mp3")
        let track = try file.track(from: 100 * 1152 / 44100, to: 600 * 1152 / 44100, number: 3, album: "Mix 🎧")
        try track.write(to: part)
        XCTAssertEqual(try MP3File(url: part).duration, 500 * 1152 / 44100, accuracy: 0.001)
        XCTAssertEqual(track.suffix(4), Data([0, 0, 2, 87]), "ends with frame 599")
        XCTAssertEqual(track.dropLast(499 * 417).suffix(4), Data([0, 0, 0, 100]), "starts with frame 100")
        XCTAssertEqual(try AudioFile(reading: part).length, 500 * 1152)
    }

    // MARK: MCP

    @MainActor
    func testMCPAnswersOldAndNewClients() throws {
        let server = MCPServer(model: SplitModel())
        let old = try send(server, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
        XCTAssertEqual((old["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")
        XCTAssertNil(server.reply(to: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)))
        let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}"#
        let new = try send(server, #"{"jsonrpc":"2.0","id":"d","method":"server/discover","params":{\#(meta)}}"#)
        XCTAssertEqual(new["id"] as? String, "d")
        XCTAssertNotNil((new["result"] as? [String: Any])?["supportedVersions"])
        XCTAssertEqual(try code(server, #"{"id":1,"method":"ping","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"1900-01-01"}}}"#), -32022)
        XCTAssertEqual(try code(server, "nonsense"), -32700)
        XCTAssertEqual(try code(server, "[1]"), -32600)
        let invalid = try send(server, #"{"id":7}"#)
        XCTAssertEqual(invalid["id"] as? Int, 7)
        XCTAssertEqual((invalid["error"] as? [String: Any])?["code"] as? Int, -32600)
        XCTAssertEqual(try code(server, #"{"id":1,"method":"unknown"}"#), -32601)
        XCTAssertEqual(try code(server, #"{"id":1,"method":"tools/call","params":{"name":"unknown"}}"#), -32602)
    }

    @MainActor
    func testMCPRefusesBadArguments() throws {
        let model = SplitModel(), server = MCPServer(model: model)
        for (tool, arguments) in [("add_mixes", #"{"paths":["/no/such/file"]}"#), ("add_mixes", #"{"paths":"x"}"#),
                                  ("remove_mix", #"{"id":"x"}"#), ("set_options", #"{"layout":"x","name":"changed"}"#),
                                  ("set_options", #"{"skip_duplicates":"no"}"#), ("split", #"{"output":"/"}"#),
                                  ("list_tracks", "{}")] {
            XCTAssertTrue(try call(server, tool, arguments).isError, tool + arguments)
        }
        XCTAssertEqual(model.name, "")
    }

    @MainActor
    func testMCPRetryAfterError() async throws {
        let model = SplitModel(), server = MCPServer(model: model)
        let paths = try [mix("a", [1, 2]), mix("b", [2])].map { "\"" + $0.path(percentEncoded: false) + "\"" }.joined(separator: ",")
        XCTAssertFalse(try call(server, "add_mixes", #"{"paths":[\#(paths)]}"#).isError)
        try Data().write(to: output.appending(path: "a_000.wav"))
        await model.split(to: output)
        XCTAssertNotNil(model.error)
        XCTAssertFalse(try call(server, "set_options", #"{"name":"new"}"#).isError)
        await model.split(to: output)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.progress, 1)
        XCTAssertEqual(files(), ["a_000.wav", "new_000.wav", "new_001.wav"])
        let tracks = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try call(server, "list_tracks", "{}").text.utf8)) as? [[String: Any]])
        XCTAssertEqual(tracks.count, 3)
        XCTAssertEqual(tracks[2]["duplicate_of"] as? [String: Int], ["mix": 0, "position": 1])
    }

    @MainActor
    func testMCPSplitChangesTheStateAtOnce() async throws {
        let model = SplitModel(), server = MCPServer(model: model)
        let path = try mix("a", [1]).path(percentEncoded: false), folder = output.path(percentEncoded: false)
        XCTAssertFalse(try call(server, "add_mixes", #"{"paths":["\#(path)"]}"#).isError)
        model.error = "old"
        XCTAssertFalse(try call(server, "split", #"{"output":"\#(folder)"}"#).isError)
        XCTAssertEqual(model.phase, .listening)
        XCTAssertNil(model.error)
        XCTAssertTrue(try call(server, "set_options", #"{"name":"late"}"#).isError)
        while model.isWorking { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.phase, .finished)
        XCTAssertEqual(files(), ["a_000.wav"])
        XCTAssertTrue(try call(server, "remove_mix", #"{"id":"\#(model.mixes[0].id.uuidString)"}"#).isError)
        XCTAssertEqual(model.mixes.count, 1)
    }

    @MainActor
    private func send(_ server: MCPServer, _ line: String) throws -> [String: Any] {
        let reply = try XCTUnwrap(server.reply(to: Data(line.utf8)))
        XCTAssertFalse(reply.contains(UInt8(ascii: "\n")))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: reply) as? [String: Any])
    }

    @MainActor
    private func code(_ server: MCPServer, _ line: String) throws -> Int? {
        (try send(server, line)["error"] as? [String: Any])?["code"] as? Int
    }

    @MainActor
    private func call(_ server: MCPServer, _ tool: String, _ arguments: String) throws -> (text: String, isError: Bool) {
        let reply = try send(server, #"{"id":1,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#)
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return (content[0]["text"] as? String ?? "", result["isError"] as? Bool ?? false)
    }

    // MARK: Helpers

    private func bigEndian<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }

    /// 16-bit mono at 8000 Hz.
    private func littleEndianAIFC(_ samples: Data) -> Data {
        func chunk(_ id: String, _ body: Data) -> Data { Data(id.utf8) + bigEndian(UInt32(body.count)) + body }
        let rate = Data([0x40, 0x0B, 0xFA, 0, 0, 0, 0, 0, 0, 0])  // 8000 as an 80-bit float
        let common = bigEndian(UInt16(1)) + bigEndian(UInt32(samples.count / 2)) + bigEndian(UInt16(16)) + rate
            + Data("sowt".utf8) + Data([0, 0])
        return chunk("FORM", Data("AIFC".utf8) + chunk("FVER", bigEndian(UInt32(0xA280_5140))) + chunk("COMM", common)
            + chunk("SSND", Data(count: 8) + samples))
    }

    /// Big-endian mono at 8000 Hz, from 16-bit little-endian samples.
    private func quickTime(_ samples: Data, bits: Int = 16) -> Data {
        func atom(_ id: String, _ body: Data...) -> Data {
            let body = body.reduce(Data(), +)
            return bigEndian(UInt32(body.count + 8)) + Data(id.utf8) + body
        }
        func words(_ values: UInt32...) -> Data { values.reduce(Data()) { $0 + bigEndian($1) } }
        let frames = UInt32(samples.count / 2), type = atom("ftyp", Data("qt  ".utf8), words(0), Data("qt  ".utf8))
        let matrix = words(0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000)
        var swapped = samples
        for i in stride(from: 0, to: swapped.count, by: 2) { swapped.swapAt(i, i + 1) }
        if bits == 8 { swapped = Data(stride(from: 0, to: swapped.count, by: 2).map { swapped[$0] }) }
        let sound = atom("twos", words(0, 1, 0, 0), bigEndian(UInt16(1)), bigEndian(UInt16(bits)), words(0, 8000 << 16))
        let table = atom("stbl", atom("stsd", words(0, 1), sound), atom("stts", words(0, 1, frames, 1)),
                         atom("stsc", words(0, 1, 1, frames, 1)), atom("stsz", words(0, UInt32(bits / 8), frames)),
                         atom("stco", words(0, 1, UInt32(type.count + 8))))
        let data = atom("dinf", atom("dref", words(0, 1), atom("url ", words(1))))
        let media = atom("mdia", atom("mdhd", words(0, 0, 0, 8000, frames, 0)),
                         atom("hdlr", words(0), Data("mhlrsoun".utf8), words(0, 0, 0), Data([0])),
                         atom("minf", atom("smhd", words(0, 0)), data, table))
        let track = atom("trak", atom("tkhd", words(7, 0, 0, 1, 0, frames, 0, 0, 0, 0x0100_0000), matrix, words(0, 0)), media)
        let movie = atom("moov", atom("mvhd", words(0, 0, 0, 8000, frames, 0x10000, 0x0100_0000, 0, 0), matrix,
                                      words(0, 0, 0, 0, 0, 0, 2)), track)
        return type + atom("mdat", swapped) + movie
    }

    /// Loudness of a made-up song that ends with a fade-out.
    private func song(_ seed: Int, seconds: Int) -> [Double] {
        var state = UInt64(seed + 1) &* 0x9E37_79B9_7F4A_7C15
        return (0..<(seconds * 20)).map { i in
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let left = Double(seconds * 20 - i)
            return -12 - Double(state >> 40) / Double(1 << 24) * 10 - max(0, 100 - left) * 0.4
        }
    }

    private let gap = [Double](repeating: -90, count: 20)

    private func curve(_ seed: Int) -> [Float] {
        DuplicateFinder.curve(song(seed, seconds: 120)[...])
    }

    /// A WAV file with 110-second songs.
    private func mix(_ name: String, _ songs: [Int]) throws -> URL {
        let url = folder.appending(path: name + ".wav")
        var format = AudioStreamBasicDescription(
            mSampleRate: 8000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2,
            mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        let levels = songs.map { song($0, seconds: 110) }.joined(separator: gap)
        var samples = levels.flatMap { level in
            (0..<400).map { Int16(32767 * pow(10, level / 20) * ($0 % 2 == 0 ? 1 : -1)) }
        }
        let file = try AudioFile(writing: url, type: kAudioFileWAVEType, format: format)
        try file.setClientFormat(format)
        format.mBytesPerFrame = 2
        try file.write(&samples, frames: samples.count, format: format)
        try file.close()
        return url
    }

    @discardableResult
    private func split(_ mixes: [URL], layout: SplitOptions.Layout = .together, name: String = "",
                       skipDuplicates: Bool = true) async throws -> [String] {
        let options = SplitOptions(layout: layout, name: name, skipDuplicates: skipDuplicates, output: output)
        let (events, continuation) = AsyncStream.makeStream(of: SplitEvent.self)
        try await SplitSession(sources: mixes, options: options, database: folder.appending(path: "s.sqlite"))
            .run { continuation.yield($0) }
        continuation.finish()
        var results: [String] = []
        for await event in events {
            switch event {
            case .exported(let source, let tracks, let skipped): results.append("\(source): \(tracks)+\(skipped)")
            case .failed(let source, _): results.append("\(source): failed")
            default: break
            }
        }
        return results.sorted()
    }

    private func levels(_ file: String) throws -> [Double] {
        try Loudness.read(output.appending(path: file)) { _ in }
    }

    private func files() -> [String] {
        (FileManager.default.enumerator(atPath: output.path(percentEncoded: false))!.allObjects as! [String])
            .filter { !URL(filePath: $0).pathExtension.isEmpty }.sorted()
    }

    private func rows(_ sql: String) throws -> [String] {
        var database: OpaquePointer?, statement: OpaquePointer?
        sqlite3_open(folder.appending(path: "s.sqlite").path(percentEncoded: false), &database)
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_prepare_v2(database, sql, -1, &statement, nil), SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW { rows.append(String(cString: sqlite3_column_text(statement, 0))) }
        return rows
    }
}
