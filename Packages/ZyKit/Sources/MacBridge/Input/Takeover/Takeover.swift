import AppCore
import Foundation

/// The input backend with takeover mode, and its hold watchdog.
public struct TakeoverInputBackend: Sendable {
    public let backend: MacInputBackend
    public let watchdog: HoldWatchdog
    /// Routes takeover key events to the target process.
    public let keys: KeyRoutingPoster
}

public enum Takeover {
    /// The app's input backend: background mode as `MacInputBackend` does
    /// it, plus takeover mode. Key events of takeover go through a
    /// `KeyRoutingPoster` around `input.poster`. `onAutoRelease` gets the
    /// names of what the watchdog let go after the hold limit.
    public static func makeBackend(
        _ input: InputEnvironment, takeover: TakeoverEnvironment = TakeoverEnvironment(),
        onAutoRelease: @escaping @Sendable ([String]) -> Void = { _ in }
    ) -> TakeoverInputBackend {
        var env = input
        let keys = KeyRoutingPoster(base: input.poster)
        env.poster = keys
        let link = TakeoverLink()
        let routed = env
        let backend = MacInputBackend(environment: env) { session in
            let path = TakeoverInput(session: session, env: routed, takeover: takeover, router: keys)
            link.path = path
            return path
        }
        let watchdog = HoldWatchdog(
            backend: backend, link: link, clock: env.clock, interval: takeover.watchInterval, onRelease: onAutoRelease)
        return TakeoverInputBackend(backend: backend, watchdog: watchdog, keys: keys)
    }
}
