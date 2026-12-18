import Foundation

/// Cuts microphone audio (mono PCM16 little-endian) into pieces of a fixed
/// length for the live socket: the documentation asks for 20–40 ms pieces.
/// Pieces given in other sizes are joined or split; a trailing odd byte
/// (half a sample) waits for the next piece.
struct GeminiPCMFramer: Sendable {
    let chunkBytes: Int
    private var buffer = Data()

    /// `milliseconds` of audio at `sampleRate` per piece (at least one sample).
    init(sampleRate: Int, milliseconds: Int) {
        chunkBytes = max(2, sampleRate * max(1, milliseconds) / 1000 * 2)
    }

    /// Bytes waiting for a full piece.
    var buffered: Int { buffer.count }

    /// Adds `audio` and returns every full piece now available, in order.
    mutating func append(_ audio: Data) -> [Data] {
        buffer.append(audio)
        var pieces: [Data] = []
        var start = buffer.startIndex
        while buffer.endIndex - start >= chunkBytes {
            pieces.append(Data(buffer[start..<(start + chunkBytes)]))
            start += chunkBytes
        }
        if start != buffer.startIndex { buffer = Data(buffer[start...]) }
        return pieces
    }

    /// The whole samples still waiting (when the microphone pauses), or nil.
    mutating func flush() -> Data? {
        let whole = buffer.count & ~1
        defer { buffer.removeAll(keepingCapacity: true) }
        return whole > 0 ? Data(buffer.prefix(whole)) : nil
    }

    mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }
}
