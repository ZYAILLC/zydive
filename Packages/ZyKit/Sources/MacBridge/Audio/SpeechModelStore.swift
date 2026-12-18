import Foundation
import Speech

/// Whether the speech model for the speaking language can be used, for the
/// voice settings and the island. Before first use the model may need a
/// download; while it downloads the interface offers typing instead.
public enum SpeechModelState: Sendable, Equatable {
    /// Not looked up yet.
    case checking
    /// Speech recognition does not support this language.
    case unsupported
    /// Supported, needs a download before voice works.
    case notInstalled
    /// Downloading; `fraction` is 0...1 when known.
    case downloading(fraction: Double?)
    /// Ready to listen.
    case installed
    /// The download failed; offer to try again.
    case failed

    /// True when push-to-talk can recognize speech now.
    public var isReady: Bool { self == .installed }
}

/// What the system says about a language's model.
public enum SpeechAssetStatus: Sendable, Equatable {
    case unsupported
    case notInstalled
    case downloading
    case installed
}

/// Looks up and installs speech models. `SystemSpeechAssets` is the real
/// one (`AssetInventory`); tests use a fake.
public protocol SpeechAssetBackend: Sendable {
    func status(for locale: Locale) async -> SpeechAssetStatus

    /// Downloads and installs the model, reporting progress (0...1) on any
    /// thread. Returns once it is installed.
    func install(_ locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws
}

/// The state of the speech model for the current speaking language, as a
/// stream the interface can watch.
public actor SpeechModelStore {
    public private(set) var state: SpeechModelState = .checking
    public private(set) var locale: Locale?
    private let backend: any SpeechAssetBackend
    private var watchers: [Int: AsyncStream<SpeechModelState>.Continuation] = [:]
    private var lastWatcher = 0
    /// Bumped when the language changes, so a late answer about the old
    /// language is ignored.
    private var generation = 0
    private var download: Task<Void, Never>?

    public init(backend: any SpeechAssetBackend = SystemSpeechAssets()) {
        self.backend = backend
    }

    /// The current state first, then every change.
    public func updates() -> AsyncStream<SpeechModelState> {
        let (stream, continuation) = AsyncStream.makeStream(of: SpeechModelState.self)
        lastWatcher += 1
        let id = lastWatcher
        watchers[id] = continuation
        continuation.yield(state)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeWatcher(id) }
        }
        return stream
    }

    /// Looks up the model for `locale` (the speaking language). A download
    /// already running for the same language keeps going.
    @discardableResult
    public func refresh(_ locale: Locale) async -> SpeechModelState {
        if !sameLanguage(locale) {
            generation += 1
            download?.cancel()
            download = nil
            self.locale = locale
            set(.checking)
        } else if download != nil {
            return state
        }
        let generation = self.generation
        let status = await backend.status(for: locale)
        guard generation == self.generation, download == nil else { return state }
        switch status {
        case .unsupported: set(.unsupported)
        case .notInstalled: set(.notInstalled)
        case .downloading: set(.downloading(fraction: nil))
        case .installed: set(.installed)
        }
        return state
    }

    /// Downloads the model for `locale` unless it is installed or a download
    /// is running. Returns the state once the download ended.
    @discardableResult
    public func install(_ locale: Locale) async -> SpeechModelState {
        if !sameLanguage(locale) || state == .checking {
            await refresh(locale)
        }
        if let download {
            await download.value
            return state
        }
        switch state {
        case .installed, .unsupported:
            return state
        case .checking, .notInstalled, .downloading, .failed:
            break
        }
        let generation = self.generation
        let backend = self.backend
        set(.downloading(fraction: 0))
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            let store = self
            Task { await store?.progress(fraction, generation: generation) }
        }
        let task = Task { [weak self] in
            let ok: Bool
            do {
                try await backend.install(locale, progress: report)
                ok = true
            } catch {
                ok = false
            }
            await self?.downloaded(generation: generation, ok: ok)
        }
        download = task
        await task.value
        return state
    }

    private func progress(_ fraction: Double, generation: Int) {
        guard generation == self.generation, case .downloading(let current) = state else { return }
        let f = min(1, max(0, fraction))
        // Progress reports can arrive out of order; never move backwards.
        if let current, f <= current { return }
        set(.downloading(fraction: f))
    }

    private func downloaded(generation: Int, ok: Bool) {
        guard generation == self.generation else { return }
        download = nil
        set(ok ? .installed : .failed)
    }

    private func set(_ new: SpeechModelState) {
        guard new != state else { return }
        state = new
        for watcher in watchers.values { watcher.yield(new) }
    }

    private func removeWatcher(_ id: Int) {
        watchers[id] = nil
    }

    private func sameLanguage(_ other: Locale) -> Bool {
        locale?.identifier(.bcp47) == other.identifier(.bcp47)
    }
}

/// The system's speech models (`AssetInventory`).
public struct SystemSpeechAssets: SpeechAssetBackend {
    public init() {}

    public func status(for locale: Locale) async -> SpeechAssetStatus {
        guard let resolved = try? await SystemSpeechRecognizer.resolve(locale) else { return .unsupported }
        let transcriber = SpeechTranscriber(locale: resolved, preset: .progressiveTranscription)
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .unsupported: return .unsupported
        case .downloading: return .downloading
        case .installed: return .installed
        case .supported:
            return await SystemSpeechRecognizer.isInstalled(resolved) ? .installed : .notInstalled
        @unknown default: return .notInstalled
        }
    }

    public func install(_ locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        let resolved = try await SystemSpeechRecognizer.resolve(locale)
        try await Self.makeRoom(for: resolved)
        let transcriber = SpeechTranscriber(locale: resolved, preset: .progressiveTranscription)
        // nil: already installed (the request reserves it for this app).
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else {
            progress(1)
            return
        }
        let watcher = Task {
            while !Task.isCancelled {
                progress(request.progress.fractionCompleted)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { watcher.cancel() }
        try await request.downloadAndInstall()
        progress(1)
    }

    /// An app may reserve only a few languages. The user listens in one
    /// language at a time, so release this app's oldest other reservations
    /// when the limit is reached.
    static func makeRoom(for locale: Locale) async throws {
        let id = locale.identifier(.bcp47)
        let reserved = await AssetInventory.reservedLocales
        guard !reserved.contains(where: { $0.identifier(.bcp47) == id }) else { return }
        var count = reserved.count
        for other in reserved where count >= AssetInventory.maximumReservedLocales {
            if await AssetInventory.release(reservedLocale: other) { count -= 1 }
        }
    }
}
