import AppKit
import Carbon
import Foundation
import TestSupport
import Testing

@testable import AppCore
@testable import MacBridge

/// Chinese input methods against the background Unicode key path: with
/// Pinyin, then Wubi, selected in Chinese mode, text typed into the input
/// fixture's keys-only field (accessibility cannot write it, so the
/// characters go as Unicode key events to the process) arrives exactly
/// once, not swallowed into a candidate window and not doubled.
///
/// Live: runs only with `ZY_LIVE_TESTS=1` (it switches the input source,
/// opens a window and posts input). The original input source is selected
/// again afterwards. An input method that is not enabled in System Settings
/// (Keyboard > Input Sources) is skipped with the reason printed.
extension BackgroundInputEndToEndTests {
    struct ChineseInputMethod: Sendable {
        let name: String
        /// Input source or input mode ids, any of which will do.
        let ids: [String]
        let text: String
    }

    static let pinyin = ChineseInputMethod(
        name: "Pinyin - Simplified", ids: ["com.apple.inputmethod.SCIM.ITABC"], text: "拼音输入：你好，世界 abc")
    static let wubi = ChineseInputMethod(
        name: "Wubi Xing", ids: ["com.apple.inputmethod.SCIM.WBX", "com.apple.inputmethod.SCIM.WBH"],
        text: "五笔输入：中文测试 xyz")

    @MainActor static func string(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let raw = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    @MainActor static func flag(_ source: TISInputSource, _ key: CFString) -> Bool {
        guard let raw = TISGetInputSourceProperty(source, key) else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(raw).takeUnretainedValue())
    }

    /// The enabled, selectable source or mode with one of `ids`.
    @MainActor static func enabledSource(_ ids: [String]) -> TISInputSource? {
        guard let list = TISCreateInputSourceList(nil, false)?.takeRetainedValue() else { return nil }
        for i in 0..<CFArrayGetCount(list) {
            let s = unsafeBitCast(CFArrayGetValueAtIndex(list, i), to: TISInputSource.self)
            let id = string(s, kTISPropertyInputSourceID)
            let mode = string(s, kTISPropertyInputModeID)
            guard ids.contains(where: { $0 == id || $0 == mode }), flag(s, kTISPropertyInputSourceIsSelectCapable)
            else { continue }
            return s
        }
        return nil
    }

    @MainActor static func currentID() -> String? {
        guard let s = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return string(s, kTISPropertyInputModeID) ?? string(s, kTISPropertyInputSourceID)
    }

    @Test(.enabled(if: BackgroundInputEndToEndTests.available)) @MainActor
    func chineseInputMethodsTypeThroughTheUnicodePathExactlyOnce() async throws {
        guard let original = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            Issue.record("the current input source cannot be read")
            return
        }
        defer { TISSelectInputSource(original) }
        for method in [Self.pinyin, Self.wubi] {
            guard let source = Self.enabledSource(method.ids) else {
                printSkipped(
                    "chineseInputMethodsTypeThroughTheUnicodePathExactlyOnce (\(method.name))",
                    reason: "\(method.name) is not enabled (System Settings > Keyboard > Input Sources)")
                continue
            }
            #expect(TISSelectInputSource(source) == noErr, "\(method.name) could not be selected")
            let selected = Self.currentID()
            #expect(selected.map { method.ids.contains($0) } == true, "\(method.name) is not in Chinese mode: \(selected ?? "?")")
            print("input source for \(method.name): \(selected ?? "?")")
            try await typeOnce(method.text)
        }
    }

    /// A fresh fixture; the text typed into its keys-only field; the field
    /// and the fixture's log show it once.
    func typeOnce(_ text: String) async throws {
        let fx = try await InputFixtureApp.launch(Self.rect)
        defer { fx.terminate() }
        let before = UserState.now
        let watch = TaggedEventWatch()
        defer { watch?.stop() }
        let stop = InputStopSignal()
        let poster = CountingPoster(stop: stop)
        let backend = backend(stop: stop, poster: poster)
        let keysOnly = try center(fx, "keys-only")
        var r = try await run(backend, try click(keysOnly), fx)
        #expect(r.ok, "\(r) at \(keysOnly): \(covering(keysOnly))")
        r = try await run(backend, .type(text), fx)
        #expect(r.ok && r.via == .events, "\(r)")
        #expect(await fx.waitFor { (fx.events("keys_text").last?["value"] as? String) == text })
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fx.value("keys-only") == text, "typed \(text), the field has \(fx.value("keys-only") ?? "nil")")
        expectUntouched(since: before, fx, poster: poster, watch: watch)
    }
}
