// Portions derived from Freefall (MIT). See NOTICE.
import AVFoundation
import AudioToolbox
import Foundation

/// Converts PCM buffers from one format to another (rate, channels, sample
/// type). Keeps the converter's state between calls, so a stream of buffers
/// resamples without clicks at the joins.
///
/// Not thread-safe: use one converter from one thread (the microphone tap,
/// or under the recognizer's lock).
public final class PCMConverter {
    public let input: AVAudioFormat
    public let output: AVAudioFormat
    private let converter: AVAudioConverter

    /// - Parameter firstChannelOnly: take the first input channel and leave
    ///   the others out (the input with voice processing carries the cleaned
    ///   voice on the first of several channels).
    public init?(from input: AVAudioFormat, to output: AVAudioFormat, firstChannelOnly: Bool = false) {
        guard let c = AVAudioConverter(from: input, to: output) else { return nil }
        // A discrete microphone layout has no speaker positions for a mono
        // downmix. Core Audio may return full buffers of zeros in that case.
        // Take the first input channel there; standard layouts are mixed.
        if firstChannelOnly || Self.needsFirstChannelOnly(input), input.channelCount > 1, output.channelCount == 1 {
            c.channelMap = [0]
        } else if input.channelCount > 1, output.channelCount == 1 {
            // Without this the converter keeps only the first channel, and a
            // stereo source speaking on the right comes out silent.
            c.downmix = true
        }
        self.input = input
        self.output = output
        converter = c
    }

    /// To the microphone capture format (mono Int16 at `sampleRate`).
    public convenience init?(
        toCaptureFrom input: AVAudioFormat, sampleRate: Double = AudioChunk.captureSampleRate, firstChannelOnly: Bool = false
    ) {
        guard let out = AudioChunk.format(sampleRate: sampleRate) else { return nil }
        self.init(from: input, to: out, firstChannelOnly: firstChannelOnly)
    }

    /// True for multichannel input whose layout is "discrete, in order": the
    /// layout of many USB and aggregate microphones.
    static func needsFirstChannelOnly(_ format: AVAudioFormat) -> Bool {
        format.channelCount > 1
            && format.channelLayout?.layoutTag == (kAudioChannelLayoutTag_DiscreteInOrder | format.channelCount)
    }

    /// One buffer in the output format, or nil when nothing came out.
    public func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let ratio = output.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
        guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return nil }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard err == nil, out.frameLength > 0 else { return nil }
        return out
    }

    /// Mono Int16 samples (the output format must be mono Int16).
    public func samples(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        guard let out = convert(buffer), let p = out.int16ChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: p[0], count: Int(out.frameLength)))
    }
}

/// Microphone tap format choice.
public enum MicTap {
    /// The format the microphone tap is installed with: the input hardware's
    /// own. After a switch to another input device, the node's output format
    /// can still carry the output device's rate (44.1 kHz with the input at
    /// 48 kHz), and installTap then raises "format mismatch" and the mic
    /// never starts. `PCMConverter` resamples either way. The node's format
    /// stays the fallback when the hardware reports none.
    public static func tapFormat(hardware: AVAudioFormat, node: AVAudioFormat) -> AVAudioFormat {
        hardware.sampleRate > 0 && hardware.channelCount > 0 ? hardware : node
    }
}
