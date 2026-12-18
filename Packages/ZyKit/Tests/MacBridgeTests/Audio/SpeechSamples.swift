import AVFoundation
import Foundation
import Synchronization
import TestSupport

@testable import MacBridge

/// Synthesized speech for recognition tests: `say -o` into a temporary
/// folder (nothing is played aloud), English and Chinese.
enum SpeechSamples {
    struct Sample: Sendable {
        let locale: Locale
        let text: String
        /// Words that must be recognized; the first one is the first word.
        let words: [String]
        let voices: [String]
        let languageCode: String
    }

    static let english = Sample(
        locale: Locale(identifier: "en-US"), text: "Open Safari and search for weather in Tokyo",
        words: ["open", "safari", "search", "weather", "tokyo"], voices: ["Samantha", "Alex"], languageCode: "en_US")
    static let chinese = Sample(
        locale: Locale(identifier: "zh-CN"), text: "打开备忘录，新建一条笔记",
        words: ["打开", "备忘录", "笔记"], voices: ["Tingting", "Ting-Ting"], languageCode: "zh_CN")

    /// Why the sample cannot be made or recognized here, or nil.
    static func unavailable(_ sample: Sample) async -> String? {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/say") else { return "/usr/bin/say is missing" }
        guard let resolved = try? await SystemSpeechRecognizer.resolve(sample.locale) else {
            return "speech recognition does not support \(sample.locale.identifier)"
        }
        guard await SystemSpeechRecognizer.isInstalled(resolved) else {
            return "the \(resolved.identifier) speech model is not installed (tests never download it)"
        }
        return nil
    }

    /// Writes the sample to an AIFF file in a new temporary folder.
    static func synthesize(_ sample: Sample) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "zy-speech-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "sample.aiff")
        let voice = installedVoice(sample)
        var args = ["-o", url.path]
        if let voice { args += ["-v", voice] }
        args.append(sample.text)
        try run("/usr/bin/say", args)
        return url
    }

    /// A bilingual speaker: the Chinese runs of `text` in `chineseVoice`,
    /// the Latin runs (English words) in `englishVoice`, joined into one
    /// file in a new temporary folder.
    static func synthesizeMixed(_ text: String, chineseVoice: String, englishVoice: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "zy-speech-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            return try joinParts(text, in: dir, chineseVoice: chineseVoice, englishVoice: englishVoice)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    private static func joinParts(_ text: String, in dir: URL, chineseVoice: String, englishVoice: String) throws -> URL {
        var parts: [URL] = []
        for (i, piece) in runs(text).enumerated() {
            let url = dir.appending(path: "part\(i).wav")
            try run("/usr/bin/say", [
                "--file-format=WAVE", "--data-format=LEI16@22050", "-o", url.path,
                "-v", piece.latin ? englishVoice : chineseVoice, piece.text,
            ])
            parts.append(url)
        }
        let out = dir.appending(path: "sample.wav")
        let first = try AVAudioFile(forReading: parts[0])
        let writer = try AVAudioFile(
            forWriting: out, settings: first.fileFormat.settings, commonFormat: first.processingFormat.commonFormat,
            interleaved: first.processingFormat.isInterleaved)
        for url in parts {
            let file = try AVAudioFile(forReading: url)
            guard file.processingFormat == writer.processingFormat,
                let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
            else { throw CommandFailed(description: "say gave parts in different formats") }
            try file.read(into: buffer)
            try writer.write(from: buffer)
        }
        return out
    }

    /// `text` split into Chinese and Latin runs ("在 GitHub 上新建 issue" gives
    /// 在 / GitHub / 上新建 / issue). Spaces only separate runs.
    static func runs(_ text: String) -> [(text: String, latin: Bool)] {
        var out: [(text: String, latin: Bool)] = []
        for ch in text {
            if ch.isWhitespace {
                if let last = out.last, last.latin { out[out.count - 1].text.append(" ") }
                continue
            }
            let latin = ch.isASCII
            if let last = out.last, last.latin == latin {
                out[out.count - 1].text.append(ch)
            } else {
                out.append((String(ch), latin))
            }
        }
        return out.map { ($0.text.trimmingCharacters(in: .whitespaces), $0.latin) }.filter { !$0.text.isEmpty }
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    /// Every installed voice for the sample's language, each name once.
    static func installedVoices(_ sample: Sample) -> [String] {
        guard let list = try? output("/usr/bin/say", ["-v", "?"]) else { return [] }
        var forLanguage: [String] = []
        for line in list.split(separator: "\n") {
            guard let range = line.range(of: " " + sample.languageCode + " ") else { continue }
            let name = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            if !forLanguage.contains(name) { forLanguage.append(name) }
        }
        return forLanguage
    }

    /// A preferred voice when installed, otherwise any voice for the language.
    static func installedVoice(_ sample: Sample) -> String? {
        let forLanguage = installedVoices(sample)
        for preferred in sample.voices {
            if let match = forLanguage.first(where: { $0 == preferred || $0.hasPrefix(preferred + " (") }) {
                return match
            }
        }
        return forLanguage.first
    }

    /// The file as capture-format chunks of `chunk` seconds, converted the
    /// same way the microphone converts hardware audio.
    static func chunks(of url: URL, chunk: Double = 0.02) throws -> [AudioChunk] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard let converter = PCMConverter(toCaptureFrom: format) else { throw MicrophoneError.unsupportedFormat }
        let frames = AVAudioFrameCount(format.sampleRate * chunk)
        var out: [AudioChunk] = []
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { break }
            try file.read(into: buffer, frameCount: frames)
            if buffer.frameLength == 0 { break }
            let samples = converter.samples(buffer)
            if !samples.isEmpty { out.append(AudioChunk(samples: samples)) }
        }
        return out
    }

    struct CommandFailed: Error, CustomStringConvertible {
        let description: String
    }

    private static func run(_ path: String, _ args: [String]) throws {
        _ = try output(path, args)
    }

    private static func output(_ path: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CommandFailed(description: "\(path) exited \(p.terminationStatus)") }
        return String(decoding: data, as: UTF8.self)
    }
}

/// A microphone that plays a file instead of opening a device: either all
/// at once the moment the key goes down (before any recognizer can be
/// ready), or paced like live speech.
final class FileMicrophone: MicrophoneSource {
    enum Pace: Sendable {
        case instant
        /// `speed` times real time.
        case live(speed: Double)
    }

    private struct State {
        var onAudio: (@Sendable (AudioChunk) -> Void)?
        var player: Task<Void, Never>?
    }

    private let chunks: [AudioChunk]
    private let pace: Pace
    private final class Flag: Sendable {
        let value = Mutex(false)
    }

    private let state = Mutex(State())
    private let done = Flag()

    init(chunks: [AudioChunk], pace: Pace) {
        self.chunks = chunks
        self.pace = pace
    }

    var authorization: MicAuthorization { .authorized }
    func requestAccess() async -> Bool { true }

    func start(_ onAudio: @escaping @Sendable (AudioChunk) -> Void) throws {
        state.withLock { $0.onAudio = onAudio }
        switch pace {
        case .instant:
            for chunk in chunks { onAudio(chunk) }
            done.value.withLock { $0 = true }
        case .live(let speed):
            let chunks = self.chunks
            let done = self.done
            let player = Task { [weak self] in
                for chunk in chunks {
                    if Task.isCancelled { return }
                    self?.deliver(chunk)
                    try? await Task.sleep(nanoseconds: UInt64(chunk.duration / speed * 1e9))
                }
                done.value.withLock { $0 = true }
            }
            state.withLock { $0.player = player }
        }
    }

    private func deliver(_ chunk: AudioChunk) {
        state.withLock { s in s.onAudio?(chunk) }
    }

    func stop() {
        let player = state.withLock { s -> Task<Void, Never>? in
            s.onAudio = nil
            return s.player
        }
        player?.cancel()
    }

    /// Waits until the whole file was played.
    func waitUntilPlayed() async {
        while !done.value.withLock({ $0 }) { try? await Task.sleep(nanoseconds: 5_000_000) }
    }
}
