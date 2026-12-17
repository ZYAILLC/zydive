// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// The prompt text, one section per file in this folder. Prompts are English
/// constants; tests lock the rendered text.
enum PromptSections {}

/// What changes the system prompt. Everything else goes into the per-turn
/// context (`ContextBuilder`), so the system prompt stays the same from turn
/// to turn and can be cached.
public struct PromptOptions: Hashable, Sendable {
    /// How the model writes coordinates.
    public var coordinates: CoordinateSpace
    /// This turn lists the front app's accessibility elements as `#N`.
    public var hasElements: Bool
    /// The overlay drawings are part of the screenshots.
    public var drawingsVisible: Bool
    /// BCP 47 code of the language the user speaks; "" when unknown.
    public var userLanguage: String

    public init(
        coordinates: CoordinateSpace = .pixels, hasElements: Bool = false, drawingsVisible: Bool = false,
        userLanguage: String = ""
    ) {
        self.coordinates = coordinates
        self.hasElements = hasElements
        self.drawingsVisible = drawingsVisible
        self.userLanguage = userLanguage
    }
}

/// The system prompt for the planning model.
public enum SystemPrompt {
    /// The prompt for a run mode: Guide mode teaches, every other mode acts
    /// (a dry run plans exactly like a real run; the context says nothing runs).
    public static func forMode(_ mode: RunMode, _ options: PromptOptions) -> String {
        mode == .guide ? guide(options) : execute(options)
    }

    /// The acting prompt: commands, overlay drawing, how to work, and the
    /// element commands when the turn has an element table.
    public static func execute(_ options: PromptOptions) -> String {
        var out = PromptSections.executeIntro
        out += PromptSections.executeCommands(options.coordinates)
        out += PromptSections.overlay
        out += PromptSections.workRules
        if options.hasElements {
            out += PromptSections.executeElements + PromptSections.drawOnElements
        }
        if options.drawingsVisible { out += PromptSections.drawingsVisible }
        out += PromptSections.language(options.userLanguage)
        return out
    }

    /// The teaching prompt (Guide mode): answer, point and draw, never act.
    public static func guide(_ options: PromptOptions) -> String {
        var out = PromptSections.guide(options.coordinates)
        if options.hasElements {
            out += PromptSections.guideElements + PromptSections.drawOnElements
        }
        if options.drawingsVisible { out += PromptSections.drawingsVisible }
        out += PromptSections.language(options.userLanguage)
        return out
    }
}
