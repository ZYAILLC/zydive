// Portions derived from Freefall (MIT). See NOTICE.
import AVFoundation
import AudioToolbox
import Testing

@testable import MacBridge

/// Microphone format handling with synthetic buffers only: no audio device,
/// tap or permission prompt.
@Suite struct MicFormatTests {
    func format(_ rate: Double, _ channels: AVAudioChannelCount) throws -> AVAudioFormat {
        try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
    }

    func sine(_ format: AVAudioFormat, seconds: Double = 0.1, channel0Only: Bool = true) throws -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(format.sampleRate * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let data = try #require(buffer.floatChannelData)
        for ch in 0..<Int(format.channelCount) {
            for i in 0..<Int(frames) {
                data[ch][i] = ch == 0 ? 0.25 * sin(2 * .pi * 440 * Float(i) / Float(format.sampleRate)) : 0
            }
        }
        return buffer
    }

    // A 48 kHz USB mic with a 44.1 kHz output device: the tap must use the
    // input hardware's format, or installTap raises "format mismatch".
    @Test func theTapUsesTheInputHardwareFormat() throws {
        let hardware = try format(48_000, 1)
        let node = try format(44_100, 1)
        let tap = MicTap.tapFormat(hardware: hardware, node: node)
        #expect(tap.sampleRate == 48_000)
        #expect(tap == hardware)
    }

    @Test func theNodeFormatIsTheFallbackWhenTheHardwareReportsNone() throws {
        let node = try format(44_100, 1)
        #expect(MicTap.tapFormat(hardware: AVAudioFormat(), node: node) == node)
    }

    /// Whatever the hardware rate, the microphone delivers 16 kHz mono Int16
    /// with the signal intact.
    @Test(arguments: [22_050.0, 44_100.0, 48_000.0, 96_000.0])
    func hardwareRatesComeOutInTheCaptureFormat(_ rate: Double) throws {
        let hardware = try format(rate, 1)
        let converter = try #require(PCMConverter(toCaptureFrom: hardware))
        #expect(converter.output.sampleRate == AudioChunk.captureSampleRate)
        #expect(converter.output.channelCount == 1)
        #expect(converter.output.commonFormat == .pcmFormatInt16)
        let samples = converter.samples(try sine(hardware))
        // About 0.1 s at 16 kHz, less what the resampler holds back at the start.
        #expect(samples.count >= 1_300)
        #expect(AudioLevel.rms(samples) > 0.1)
    }

    /// Multichannel microphones with a "discrete, in order" layout: a plain
    /// mono downmix comes out as silence, so only the first channel is used.
    @Test(arguments: [3, 9])
    func discreteMicKeepsTheFirstInputChannel(_ channels: Int) throws {
        let tag = kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)
        let layout = try #require(AVAudioChannelLayout(layoutTag: tag))
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
        #expect(PCMConverter.needsFirstChannelOnly(format))
        let input = try sine(format)
        let samples = try #require(PCMConverter(toCaptureFrom: format)).samples(input)
        #expect(samples.count >= 1_300)
        #expect(AudioLevel.rms(samples) > 0.1)

        // The other channels do not contribute to a mono capture.
        let data = try #require(input.floatChannelData)
        for ch in 0..<channels {
            for i in 0..<Int(input.frameLength) { data[ch][i] = ch == 0 ? 0 : 0.25 }
        }
        let silent = try #require(PCMConverter(toCaptureFrom: format)).samples(input)
        #expect(!silent.isEmpty && AudioLevel.rms(silent) < 0.001)
    }

    @Test func stereoIsDownmixedNotCut() throws {
        let stereo = try format(48_000, 2)
        #expect(!PCMConverter.needsFirstChannelOnly(stereo))
        // Signal only on the right channel still reaches the mono capture.
        let buffer = try sine(stereo)
        let data = try #require(buffer.floatChannelData)
        for i in 0..<Int(buffer.frameLength) {
            data[1][i] = data[0][i]
            data[0][i] = 0
        }
        let samples = try #require(PCMConverter(toCaptureFrom: stereo)).samples(buffer)
        #expect(AudioLevel.rms(samples) > 0.05)
    }

    /// A stream converted buffer by buffer keeps its length: no samples are
    /// lost or invented at the joins.
    @Test func streamingConversionKeepsTheLength() throws {
        let hardware = try format(48_000, 1)
        let converter = try #require(PCMConverter(toCaptureFrom: hardware))
        var total = 0
        for _ in 0..<50 { total += converter.samples(try sine(hardware, seconds: 1024 / 48_000)).count }
        // 50 x 1024 frames at 48 kHz = 1.0667 s = 17067 samples at 16 kHz.
        #expect(abs(total - 17_067) < 64)
    }

    @Test func chunkBufferRoundTrip() throws {
        let chunk = AudioChunk(samples: [0, 1000, -1000, 32767, -32768])
        let buffer = try #require(chunk.pcmBuffer())
        #expect(buffer.format.sampleRate == AudioChunk.captureSampleRate)
        #expect(buffer.frameLength == 5)
        let p = try #require(buffer.int16ChannelData)
        #expect(Array(UnsafeBufferPointer(start: p[0], count: 5)) == chunk.samples)
        #expect(AudioChunk(samples: []).pcmBuffer() == nil)
        #expect(abs(AudioChunk(samples: Array(repeating: 0, count: 8_000)).duration - 0.5) < 1e-9)
    }

    @Test func levelMapsDecibelsLinearly() {
        #expect(AudioLevel.level([]) == 0)
        #expect(AudioLevel.level(Array(repeating: 0, count: 100)) == 0)
        // Full scale is 0 dBFS -> 1; -25 dBFS -> 0.5; -60 dBFS -> 0.
        #expect(abs(AudioLevel.level(Array(repeating: 32767, count: 100)) - 1) < 0.01)
        let minus25 = Int16(32768 * pow(10, -25.0 / 20))
        #expect(abs(AudioLevel.level(Array(repeating: minus25, count: 100)) - 0.5) < 0.01)
        #expect(AudioLevel.level(Array(repeating: 32, count: 100)) == 0)
    }
}
