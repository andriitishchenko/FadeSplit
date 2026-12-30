import AudioToolbox
import Foundation

enum Loudness {
    static let rate = 8000        // analysis sample rate, Hz
    static let perSecond = 20     // loudness values per second
    static let floor = -100.0     // level used for digital silence

    /// RMS loudness of the file in dBFS, `perSecond` values per second. Progress is reported once per percent.
    static func read(_ url: URL, progress: (Double) -> Void) throws -> [Double] {
        let file = try AudioFile(reading: url)
        let total = max(1, Double(file.length) / file.format.mSampleRate * Double(perSecond))
        let channels = Int(file.format.mChannelsPerFrame), bytes = UInt32(channels * 4)
        let format = AudioStreamBasicDescription(
            mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: bytes, mFramesPerPacket: 1,
            mBytesPerFrame: bytes, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        try file.setClientFormat(format)

        let block = rate / perSecond, capacity = 64 * block
        var buffer = [Float](repeating: 0, count: capacity * channels)
        var levels: [Double] = [], energy = 0.0, filled = 0, percent = 0
        while true {
            let count = try file.read(into: &buffer, frames: capacity, format: format)
            if count == 0 { break }
            buffer.withUnsafeBufferPointer { samples in
                for i in 0..<count {
                    var sum: Float = 0
                    for channel in 0..<channels { sum += samples[i * channels + channel] }
                    // 16-bit steps, so that the noise far below them counts as silence.
                    let value = Double((sum / Float(channels) * 32768).rounded())
                    energy += value * value
                    filled += 1
                    if filled == block {
                        let power = energy / Double(block) / (32768 * 32768)
                        levels.append(power > 0 ? max(floor, 10 * log10(power)) : floor)
                        (energy, filled) = (0, 0)
                    }
                }
            }
            let reached = min(100, Int(Double(levels.count) / total * 100))
            if reached > percent {
                percent = reached
                progress(Double(percent) / 100)
            }
        }
        return levels
    }
}
