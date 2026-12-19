import AppCore
import Foundation

/// Speech to text with OpenAI's transcription endpoint (`/audio/transcriptions`),
/// for hold-to-talk when the user chose OpenAI recognition.
///
/// The model detects the spoken language by itself, so Chinese, English and
/// mixed sentences need no language setting. The request carries the
/// recording and the recognition hints (app names, the user's common words);
/// both need the user's agreement (`scope`), which the transport checks
/// before anything is sent. Nothing is kept: the recording is in memory only.
public struct OpenAITranscription: Sendable {
    /// The vendor whose API key is used.
    public static let vendorID = "openai"
    /// Measured on synthesized Chinese, English and mixed commands: the
    /// larger model got every Chinese sentence right where the mini model
    /// misheard words and answered in traditional characters.
    public static let defaultModel = "gpt-4o-transcribe"
    /// What a recording sends: the voice, and the hints from the user's own
    /// words.
    public static let carries: Set<ConsentCategory> = [.voice, .personalContext]
    /// Hints longer than this (in characters) are cut; the endpoint reads
    /// only the start of a long prompt anyway.
    static let promptLimit = 600

    public enum Failure: Error, Equatable, Sendable {
        /// The reply had no text field.
        case badReply
    }

    let vendor: VendorDescriptor
    let transport: ProviderTransport
    let model: String

    public init(vendor: VendorDescriptor, transport: ProviderTransport, model: String = Self.defaultModel) {
        self.vendor = vendor
        self.transport = transport
        self.model = model
    }

    /// What the user agrees to before the first recording goes to `vendor`.
    public static func scope(for vendor: VendorDescriptor) -> ConsentScope? {
        guard let base = vendor.baseURL else { return nil }
        return ConsentScope(vendor: vendor.id, address: base, categories: carries)
    }

    /// The text spoken in `wav` (a WAV file), or "" when nothing was said.
    /// Throws `ProviderError` for refused or failed requests.
    public func transcribe(wav: Data, hints: [String]) async throws -> String {
        let boundary = "speech-" + UUID().uuidString
        let body = Self.multipart(boundary: boundary, model: model, prompt: Self.prompt(hints), wav: wav)
        let request = ProviderRequest(
            path: "/audio/transcriptions", headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"],
            body: body, carries: Self.carries, timeout: 30)
        let response = try await transport.send(request, to: vendor)
        var data = Data()
        for try await chunk in response.body { data.append(chunk) }
        guard response.status == 200 else {
            throw ProviderError.http(status: response.status, headers: response.headers, body: data)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let text = object["text"] as? String
        else { throw Failure.badReply }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The hints as the endpoint's `prompt`: words that may come up, comma
    /// separated, cut at `promptLimit`; nil when there are none. It names no
    /// language, so the model still decides what was spoken.
    static func prompt(_ hints: [String]) -> String? {
        var out = ""
        for hint in hints {
            let word = hint.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            let next = out.isEmpty ? word : out + ", " + word
            if next.count > promptLimit { break }
            out = next
        }
        return out.isEmpty ? nil : out
    }

    static func multipart(boundary: String, model: String, prompt: String?, wav: Data) -> Data {
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", model)
        field("response_format", "json")
        if let prompt { field("prompt", prompt) }
        body.append(
            Data(
                "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n"
                    .utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }
}

extension OpenAITranscription {
    /// The transcription the user set up, or nil: an OpenAI key must be
    /// saved and the recording agreed to. Checked before each recording, so
    /// a key added or an agreement withdrawn counts at once.
    public static func ready(
        vendor: VendorDescriptor, consents: any ConsentChecking, keys: KeychainStore = KeychainStore(),
        wire: any NetworkWire = URLSessionWire()
    ) -> OpenAITranscription? {
        guard vendor.id == vendorID, let scope = scope(for: vendor), consents.check(scope).isGranted,
            (try? keys.hint(for: vendorID)) != nil
        else { return nil }
        return OpenAITranscription(vendor: vendor, transport: ProviderTransport(consents: consents, credentials: keys, wire: wire))
    }
}
