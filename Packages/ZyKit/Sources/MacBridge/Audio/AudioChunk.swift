// Portions derived from Freefall (MIT). See NOTICE.
import AVFoundation
import Foundation

/// A piece of microphone audio: mono 16-bit samples at `sampleRate`.
///
/// Audio stays in memory only. Chunks are handed from the microphone to the
/// recognizer and dropped when the recognition ends; nothing is written to
/// disk or sent anywhere.
public struct AudioChunk: Sendable, Equatable {
    /// The format the microphone delivers in: mono Int16 at 16 kHz. It equals
    /// what `SpeechAnalyzer.bestAvailableAudioFormat` reports for the
    /// transcriber (measured for English and Chinese); the recognizer converts
    /// once more when the analyzer asks for something else.
    public static let captureSampleRate: Double = 16_000

    public let samples: [Int16]
    public let sampleRate: Double

    public init(samples: [Int16], sampleRate: Double = AudioChunk.captureSampleRate) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    /// Length in seconds.
    public var duration: Double { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }

    /// Level in 0...1 for the listening animation and the silence check.
    public var level: Double { AudioLevel.level(samples) }

    /// The capture format as an `AVAudioFormat` (mono, interleaved Int16).
    public static func format(sampleRate: Double = captureSampleRate) -> AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)
    }

    /// The chunk as a PCM buffer in `format(sampleRate:)`.
    public func pcmBuffer() -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, let format = Self.format(sampleRate: sampleRate),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
            let out = buffer.int16ChannelData
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            if let base = src.baseAddress { out[0].update(from: base, count: samples.count) }
        }
        return buffer
    }
}

/// RMS level in 0...1 (dBFS -50...0 mapped linearly). Drives the listening
/// animation and decides whether anything was said at all.
public enum AudioLevel {
    public static func rms(_ s: [Int16]) -> Double {
        guard !s.isEmpty else { return 0 }
        var sum = 0.0
        for v in s {
            let f = Double(v) / 32768
            sum += f * f
        }
        return (sum / Double(s.count)).squareRoot()
    }

    public static func level(_ s: [Int16]) -> Double {
        let r = rms(s)
        guard r > 0 else { return 0 }
        let db = 20 * log10(r)
        return min(1, max(0, (db + 50) / 50))
    }
}
