import AudioToolbox
@preconcurrency import AVFoundation

/// A mix in any format macOS can read. Tracks are cut out of it without quality loss.
struct AudioSource: Sendable {
    private enum Method: Sendable {
        case mp3(MP3File)               // whole MP3 frames are copied
        case passthrough                // AAC and Apple Lossless packets are copied to .m4a
        case pcm(AudioFileTypeID)       // samples are copied to a file of the same type
        case flac                       // FLAC, and formats that macOS can only read
    }

    let url: URL
    let duration: Double
    private let method: Method

    init(url: URL) throws {
        self.url = url
        let file = try AudioFile(reading: url)
        let format = file.format
        switch (file.type, format.mFormatID) {
        case (kAudioFileMP3Type, kAudioFormatMPEGLayer3):
            let mp3 = try MP3File(url: url)
            method = .mp3(mp3)
            duration = mp3.duration
            return
        case (_, kAudioFormatMPEG4AAC), (_, kAudioFormatMPEG4AAC_HE), (_, kAudioFormatMPEG4AAC_HE_V2),
             (_, kAudioFormatMPEG4AAC_LD), (_, kAudioFormatMPEG4AAC_ELD), (_, kAudioFormatAppleLossless):
            method = .passthrough
        case (kAudioFileMPEG4Type, kAudioFormatLinearPCM), (kAudioFileM4AType, kAudioFormatLinearPCM),
             (0x4D6F6F56, kAudioFormatLinearPCM):  // "MooV", QuickTime: macOS can only read it
            method = .pcm(kAudioFileWAVEType)
        case (let type, kAudioFormatLinearPCM):
            method = .pcm(type)
        default:
            method = .flac
        }
        duration = Double(file.length) / format.mSampleRate
    }

    var fileExtension: String {
        switch method {
        case .mp3: "mp3"
        case .passthrough: "m4a"
        case .pcm(kAudioFileWAVEType): "wav"
        case .pcm(let type): Self.pcmExtension(type, of: url)
        case .flac: "flac"
        }
    }

    /// The extension of the mix if it fits the file type, otherwise the usual one of the type.
    private static func pcmExtension(_ type: AudioFileTypeID, of url: URL) -> String {
        var type = type, list: Unmanaged<CFArray>?
        var size = UInt32(MemoryLayout.size(ofValue: list))
        let status = AudioFileGetGlobalInfo(kAudioFileGlobalInfo_ExtensionsForType,
                                            UInt32(MemoryLayout.size(ofValue: type)), &type, &size, &list)
        let known = status == noErr ? list?.takeRetainedValue() as? [String] ?? [] : []
        let own = url.pathExtension.lowercased()
        return known.contains(own) ? own : known.first ?? (own.isEmpty ? "wav" : own)
    }

    /// Writes the part between two times to a new file. MP3 and M4A also get the number and the album as tags.
    func write(from start: Double, to end: Double, number: Int, album: String, to output: URL) async throws {
        // Under a hidden name until it is complete: after quitting or a crash no half track looks finished.
        // Moving fails if a file with the final name exists, so nothing is ever replaced.
        let part = output.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).\(fileExtension)")
        do {
            switch method {
            case .mp3(let file):
                try file.track(from: start, to: end, number: number, album: album)
                    .write(to: part)
            case .passthrough:
                try await copyPackets(from: start, to: end, number: number, album: album, to: part)
            case .pcm(let type):
                try copySamples(from: start, to: end, to: part, type: type)
            case .flac:
                try copySamples(from: start, to: end, to: part, type: kAudioFileFLACType)
            }
            try FileManager.default.moveItem(at: part, to: output)
        } catch {
            try? FileManager.default.removeItem(at: part)
            throw error
        }
    }

    private func copyPackets(from start: Double, to end: Double, number: Int, album: String, to output: URL) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let composition = AVMutableComposition()
        guard let source = try await asset.loadTracks(withMediaType: .audio).first,
              let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
              let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
        else { throw SplitError("The audio could not be read.") }
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48000),
                                end: CMTime(seconds: end, preferredTimescale: 48000))
            .intersection(try await source.load(.timeRange))
        try track.insertTimeRange(range, of: source, at: .zero)

        let albumItem = AVMutableMetadataItem(), numberItem = AVMutableMetadataItem()
        albumItem.identifier = .iTunesMetadataAlbum
        albumItem.value = album as NSString
        numberItem.identifier = .iTunesMetadataTrackNumber
        numberItem.dataType = kCMMetadataBaseDataType_RawData as String
        numberItem.value = Data([0, 0, UInt8(number >> 8 & 255), UInt8(number & 255), 0, 0, 0, 0]) as NSData
        session.metadata = [albumItem, numberItem]
        session.outputURL = output
        session.outputFileType = .m4a
        await session.export()
        if session.status != .completed { throw session.error ?? SplitError("The track could not be written.") }
    }

    private func copySamples(from start: Double, to end: Double, to output: URL, type: AudioFileTypeID) throws {
        let source = try AudioFile(reading: url)
        var format = source.format
        let rate = format.mSampleRate, channels = format.mChannelsPerFrame
        if type == kAudioFileFLACType, format.mFormatID != kAudioFormatFLAC {
            format = AudioStreamBasicDescription()
            format.mSampleRate = rate
            format.mFormatID = kAudioFormatFLAC
            format.mFormatFlags = kAppleLosslessFormatFlag_24BitSourceData
            format.mChannelsPerFrame = channels
        }
        // The same samples in the byte order the file type can hold.
        if type == kAudioFileWAVEType, format.mFormatID == kAudioFormatLinearPCM {
            format.mFormatFlags &= ~kAudioFormatFlagIsBigEndian
            if format.mBitsPerChannel == 8, format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 {
                // 8-bit WAV has no sign, and the converter does not change it: 16 bits hold the same samples.
                format.mBitsPerChannel = 16
                format.mBytesPerFrame = 2 * channels
                format.mBytesPerPacket = 2 * channels
            }
        } else if type == kAudioFileAIFCType, format.mBitsPerChannel > 8 {
            format.mFormatFlags |= kAudioFormatFlagIsBigEndian
        }
        let target = try AudioFile(writing: output, type: type, format: format)
        // PCM goes through without loss; FLAC is unpacked to 32-bit integers, which hold every bit depth.
        let samples = format.mFormatID == kAudioFormatLinearPCM ? format : AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 4 * channels,
            mFramesPerPacket: 1, mBytesPerFrame: 4 * channels, mChannelsPerFrame: channels, mBitsPerChannel: 32,
            mReserved: 0)
        try source.setClientFormat(samples)
        try target.setClientFormat(samples)

        try source.seek(to: Int64((start * rate).rounded()))
        var left = Int((end * rate).rounded()) - Int((start * rate).rounded())
        let capacity = 65536
        var buffer = [UInt8](repeating: 0, count: capacity * Int(samples.mBytesPerFrame))
        while left > 0 {
            let count = try source.read(into: &buffer, frames: min(left, capacity), format: samples)
            if count == 0 { break }
            try target.write(&buffer, frames: count, format: samples)
            left -= count
        }
        try target.close()
    }
}

/// A thin wrapper around ExtAudioFile.
final class AudioFile {
    private var file: ExtAudioFileRef?
    let format: AudioStreamBasicDescription
    private(set) var type: AudioFileTypeID = 0
    private(set) var length: Int64 = 0

    init(reading url: URL) throws {
        var file: ExtAudioFileRef?
        let status = ExtAudioFileOpenURL(url as CFURL, &file)
        guard status == noErr, let file else {
            if status == -54 || status == -5000 { throw SplitError("There is no permission to read the file.") }
            throw SplitError("This is not an audio file that macOS can read.")
        }
        self.file = file
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        let formatStatus = ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &format)
        self.format = format
        try check(formatStatus)
        size = 8
        try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &length))
        size = 4
        try check(AudioFileGetProperty(audioFile(), kAudioFilePropertyFileFormat, &size, &type))
    }

    init(writing url: URL, type: AudioFileTypeID, format: AudioStreamBasicDescription) throws {
        self.type = type
        self.format = format
        var format = format
        try check(ExtAudioFileCreateWithURL(url as CFURL, type, &format, nil, 0, &file))
    }

    deinit {
        if let file { ExtAudioFileDispose(file) }
    }

    func setClientFormat(_ format: AudioStreamBasicDescription) throws {
        var format = format
        try check(ExtAudioFileSetProperty(file!, kExtAudioFileProperty_ClientDataFormat,
                                          UInt32(MemoryLayout.size(ofValue: format)), &format))
    }

    func seek(to frame: Int64) throws {
        try check(ExtAudioFileSeek(file!, frame))
    }

    /// Returns the number of frames read, 0 at the end.
    func read<T>(into buffer: inout [T], frames: Int, format: AudioStreamBasicDescription) throws -> Int {
        var count = UInt32(frames)
        try buffer.withUnsafeMutableBytes { memory in
            var list = bufferList(memory, frames, format)
            try check(ExtAudioFileRead(file!, &count, &list))
        }
        return Int(count)
    }

    func write<T>(_ buffer: inout [T], frames: Int, format: AudioStreamBasicDescription) throws {
        try buffer.withUnsafeMutableBytes { memory in
            var list = bufferList(memory, frames, format)
            try check(ExtAudioFileWrite(file!, UInt32(frames), &list))
        }
    }

    /// Finishes writing; unlike deinit, it reports errors.
    func close() throws {
        guard let file else { return }
        self.file = nil
        try check(ExtAudioFileDispose(file))
    }

    private func bufferList(_ memory: UnsafeMutableRawBufferPointer, _ frames: Int,
                            _ format: AudioStreamBasicDescription) -> AudioBufferList {
        AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: format.mChannelsPerFrame, mDataByteSize: UInt32(frames) * format.mBytesPerFrame,
            mData: memory.baseAddress))
    }

    private func audioFile() throws -> AudioFileID {
        var id: AudioFileID?
        var size = UInt32(MemoryLayout.size(ofValue: id))
        try check(ExtAudioFileGetProperty(file!, kExtAudioFileProperty_AudioFile, &size, &id))
        guard let id else { throw SplitError("The file could not be opened.") }
        return id
    }

    private func check(_ status: OSStatus) throws {
        if status != noErr { throw SplitError("The audio could not be processed (error \(status)).") }
    }
}
