// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import CoreGraphics
import Foundation

/// The indicator pointer: a small light version of the logo whose tip
/// marks a place (`point X Y`, `point #N`) or, in background mode, where
/// ZyDive is clicking. The system pointer never moves. It glides from where
/// it was (straight there with Reduce Motion), then fades after a while.
public struct DrawPointer: Equatable, Sendable {
    public enum Purpose: Equatable, Sendable {
        /// Pointing something out.
        case point
        /// A click ZyDive sends in the background: a ring pulses at the tip.
        case click
    }

    public var from: ScreenPoint
    public var to: ScreenPoint
    public var label: String?
    public var purpose: Purpose
    /// Session clock seconds when the move started.
    public var start: Double
    /// When it starts fading.
    public var until: Double

    public static let glide = 0.35
    public static let fadeOut = 0.6
    /// How long a pulse ring lasts.
    public static let pulse = 0.5

    public init(from: ScreenPoint?, to: ScreenPoint, label: String?, purpose: Purpose, start: Double, life: Double = DrawLimits.life) {
        self.from = from ?? to
        self.to = to
        self.label = label.flatMap { $0.isEmpty ? nil : $0 }
        self.purpose = purpose
        self.start = start
        self.until = start + Self.glide + life
    }

    /// Where the tip is at `t`: an ease-out glide from `from` to `to`.
    public func tip(at t: Double, reduceMotion: Bool) -> ScreenPoint {
        if reduceMotion { return to }
        let u = min(1, max(0, (t - start) / Self.glide))
        let k = 1 - pow(1 - u, 3)
        return ScreenPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k)
    }

    public func arrived(at t: Double, reduceMotion: Bool) -> Bool { reduceMotion || t >= start + Self.glide }

    public func opacity(at t: Double) -> Double {
        min(1, max(0, (until + Self.fadeOut - t) / Self.fadeOut))
    }

    /// 0...1 through the click pulse after arriving; nil when there is none.
    public func pulse(at t: Double, reduceMotion: Bool) -> Double? {
        guard purpose == .click else { return nil }
        let begin = reduceMotion ? start : start + Self.glide
        let u = (t - begin) / Self.pulse
        return u >= 0 && u <= 1 ? u : nil
    }

    public func gone(at t: Double) -> Bool { t > until + Self.fadeOut }

    /// Still moving or pulsing (the overlay redraws every frame until then).
    public func animating(at t: Double, reduceMotion: Bool) -> Bool {
        !arrived(at: t, reduceMotion: reduceMotion) || pulse(at: t, reduceMotion: reduceMotion) != nil || t > until
    }
}
