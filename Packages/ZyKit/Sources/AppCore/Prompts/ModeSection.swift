// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

extension PromptSections {
    /// The run mode, said every turn near the end of the context.
    static func mode(_ mode: RunMode) -> String {
        switch mode {
        case .background:
            "Mode: background. You act inside app windows while the user keeps their own pointer and keyboard focus. "
                + "Keys go to the app you last opened or clicked in, so system-wide shortcuts (Spotlight, the app switcher, "
                + #"Mission Control) do nothing: open or switch apps with open "Name", and click inside a window before "#
                + "typing or pressing keys there."
        case .takeover:
            "Mode: takeover. Your commands move the real pointer and use the real keyboard while the user watches. "
                + "If the user moves the mouse or types, you are paused."
        case .dryRun:
            "Mode: dry run. Commands are recorded, not executed, so the screenshot keeps showing the original screen. "
                + "This is the only turn: write every step of the task now, as if each command worked, "
                + #"then write done "summary"."#
        case .guide:
            "Mode: guide. Nothing you write is executed in the app: answer, point and draw, then stop. "
                + "The user does the steps."
        }
    }

    /// The last line of every context.
    static func turn(_ turn: Int, of maxTurns: Int) -> String {
        "Turn \(turn) of \(maxTurns). Reply with command lines only."
    }
}
