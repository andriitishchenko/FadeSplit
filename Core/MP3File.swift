import Foundation

/// An MP3 file seen as a list of frames, so that parts can be copied out without re-encoding.
struct MP3File: Sendable {
    private struct Header {
        let sampleRate: Int
        let samples: Int
        let size: Int
        let isVersion1: Bool
        let isMono: Bool
        /// Version, layer and sample rate: the same in all frames of one stream.
        let stream: UInt32

        init?(_ bits: UInt32) {
            let version = Int(bits >> 19 & 3), layer = bits >> 17 & 3
            let rateIndex = Int(bits >> 12 & 15), frequency = Int(bits >> 10 & 3)
            guard bits >> 21 == 0x7FF, version != 1, layer == 1,
                  1...14 ~= rateIndex, frequency != 3 else { return nil }
            isVersion1 = version == 3
            isMono = bits >> 6 & 3 == 3
            let divider = isVersion1 ? 1 : version == 2 ? 2 : 4
            sampleRate = [44100, 48000, 32000][frequency] / divider
            samples = isVersion1 ? 1152 : 576
            let rates = isVersion1
                ? [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
                : [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
            size = samples / 8 * rates[rateIndex] * 1000 / sampleRate + Int(bits >> 9 & 1)
            stream = bits & 0xFFFE_0C00
        }

        /// Where the data starts after the header and the side information.
        var dataOffset: Int { 4 + (isVersion1 ? (isMono ? 17 : 32) : (isMono ? 9 : 17)) }
    }

    private let data: Data
    private let offsets: [Int]
    private let ends: [Int]
    private let firstHeader: UInt32
    private let sampleRate: Int
    private let samplesPerFrame: Int
    /// Samples a decoder leaves out at the start (encoder delay).
    private let skippedSamples: Int

    init(url: URL) throws {
        data = try Data(contentsOf: url, options: .mappedIfSafe)
        var offsets: [Int] = [], ends: [Int] = []
        var stream: UInt32?, first: (bits: UInt32, header: Header)?, delay = 0
        data.withUnsafeBytes { bytes in
            func word(_ i: Int) -> UInt32 {
                i + 4 <= bytes.count ? UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self)) : 0
            }
            var i = 0
            while i + 10 <= bytes.count, word(i) >> 8 == 0x494433 {  // "ID3"
                i += 10 + bytes[(i + 6)..<(i + 10)].reduce(0) { $0 << 7 | Int($1 & 0x7F) }
            }
            var inSync = false
            while i + 4 <= bytes.count {
                let bits = word(i)
                guard let header = Header(bits), stream == nil || header.stream == stream,
                      i + header.size <= bytes.count,
                      // After a gap, a frame counts only if another one follows it.
                      inSync || Header(word(i + header.size))?.stream == header.stream
                else {
                    inSync = false
                    i += 1
                    continue
                }
                if first == nil {
                    first = (bits, header)
                    stream = header.stream
                    let tag = i + header.dataOffset
                    let isInfo = [0x58696E67, 0x496E666F].contains(word(tag))  // "Xing", "Info"
                    if isInfo || word(i + 36) == 0x56425249 {  // "VBRI"
                        if isInfo, tag + 144 <= i + header.size, word(tag + 4) & 15 == 15, word(tag + 120) != 0 {
                            // The decoder itself adds another 529 samples.
                            delay = (Int(bytes[tag + 141]) << 4 | Int(bytes[tag + 142]) >> 4) + 529
                        }
                        i += header.size
                        inSync = true
                        continue
                    }
                }
                offsets.append(i)
                i += header.size
                ends.append(i)
                inSync = true
            }
        }
        guard let first, !offsets.isEmpty else { throw SplitError("This is not an MP3 file.") }
        self.offsets = offsets
        self.ends = ends
        firstHeader = first.bits
        sampleRate = first.header.sampleRate
        samplesPerFrame = first.header.samples
        skippedSamples = delay
    }

    var duration: Double {
        Double(offsets.count * samplesPerFrame - skippedSamples) / Double(sampleRate)
    }

    /// The frames between two times as a complete MP3 file.
    func track(from start: Double, to end: Double, number: Int, album: String) throws -> Data {
        let first = frame(at: start), last = frame(at: end)
        guard first < last else { throw SplitError("The track is empty.") }
        var audio = Data(capacity: ends[last - 1] - offsets[first])
        var i = first
        while i < last {
            // Copy frames that lie next to each other in one go.
            var j = i
            while j + 1 < last, offsets[j + 1] == ends[j] { j += 1 }
            audio.append(data[offsets[i]..<ends[j]])
            i = j + 1
        }
        return Self.tag(number: number, album: album) + infoFrame(first..<last, audioSize: audio.count) + audio
    }

    private func frame(at time: Double) -> Int {
        let index = (time * Double(sampleRate) + Double(skippedSamples)) / Double(samplesPerFrame)
        return min(max(Int(index.rounded()), 0), offsets.count)
    }

    /// A silent first frame with the length and a seek table; players need it for variable bitrate.
    private func infoFrame(_ range: Range<Int>, audioSize: Int) -> Data {
        // Without CRC and padding, with the lowest bitrate the table fits in.
        let base = firstHeader & 0xFFFF_0DFF | 0x1_0000
        let (bits, header) = (1...14).lazy
            .compactMap { rate in Header(base | rate << 12).map { (base | rate << 12, $0) } }
            .first { $0.1.size >= $0.1.dataOffset + 116 }!
        var frame = Data(count: header.size)
        func put(_ value: UInt32, at i: Int) {
            for k in 0..<4 { frame[i + k] = UInt8(truncatingIfNeeded: value >> (24 - 8 * k)) }
        }
        let tag = header.dataOffset, total = header.size + audioSize
        put(bits, at: 0)
        put(0x58696E67, at: tag)  // "Xing"
        put(7, at: tag + 4)       // frame count, byte count and seek table follow
        put(UInt32(range.count), at: tag + 8)
        put(UInt32(total), at: tag + 12)
        for percent in 0..<100 {
            let position = header.size + offsets[range.lowerBound + range.count * percent / 100] - offsets[range.lowerBound]
            frame[tag + 16 + percent] = UInt8(min(255, position * 256 / total))
        }
        return frame
    }

    /// ID3v2.3 tag with the track number and the album.
    private static func tag(number: Int, album: String) -> Data {
        func bigEndian(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
        func text(_ id: String, _ value: String) -> Data {
            let body = Data([1, 0xFF, 0xFE]) + value.data(using: .utf16LittleEndian)!
            return Data(id.utf8) + bigEndian(body.count) + Data([0, 0]) + body
        }
        let frames = text("TALB", album) + text("TRCK", String(number))
        let size = [21, 14, 7, 0].map { UInt8(frames.count >> $0 & 0x7F) }
        return Data("ID3".utf8) + Data([3, 0, 0] + size) + frames
    }
}
