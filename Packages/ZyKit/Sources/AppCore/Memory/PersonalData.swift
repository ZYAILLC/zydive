import Foundation

/// What the user set up that goes with a task: custom instructions and
/// memory for every turn, and every app's notes, of which each turn sends
/// only the notes of the app in front on that turn's screen.
///
/// All of it is context for the model and nothing else: no safety rule,
/// confirmation or mode reads it.
public struct PersonalContext: Hashable, Sendable {
    /// Custom instructions and memory. `appNotes` here is left empty: notes
    /// are chosen per turn from `notes`.
    public var preferences: UserPreferences
    public var notes: AppNotesBook

    public init(preferences: UserPreferences = .none, notes: AppNotesBook = .empty) {
        self.preferences = preferences
        self.notes = notes
    }

    public static let none = PersonalContext()
}

/// Memory, app notes and common words, kept in the private data folder.
public final class PersonalData: Sendable {
    public let memory: MemoryStore
    public let appNotes: AppNotesStore
    public let commonWords: CommonWordsStore

    /// `directory` nil keeps everything in this process only.
    public init(directory: DataDirectory?) {
        memory = MemoryStore(directory: directory)
        appNotes = AppNotesStore(directory: directory)
        commonWords = CommonWordsStore(directory: directory)
    }

    /// The context for a request made now under `settings`: the custom
    /// instructions, memory when it is on, and the app notes.
    public func context(settings: AppSettings) -> PersonalContext {
        let instructions = String(settings.customInstructions.prefix(AppSettings.customInstructionsLimit))
        let remembered = settings.memoryEnabled ? memory.contextLines() : []
        return PersonalContext(
            preferences: UserPreferences(customInstructions: instructions, memory: remembered),
            notes: appNotes.current)
    }

    /// Keeps a request the user just made, when memory may (see `MemoryPolicy`).
    /// Errors are left out: a request never fails because memory could not
    /// be written.
    @discardableResult
    public func remember(
        _ request: String, origin: RequestOrigin, mode: RunMode, settings: AppSettings, at now: Date = Date()
    ) -> Bool {
        (try? memory.record(
            request, origin: origin, mode: mode, enabled: settings.memoryEnabled,
            onboarding: !settings.onboardingDone, at: now)) ?? false
    }

    /// Reads every file again (after "delete all local data").
    public func reload() {
        memory.reload()
        appNotes.reload()
        commonWords.reload()
    }
}

extension TaskRequest {
    /// The preferences for one turn: the custom instructions and memory,
    /// and only the notes of `front`, the app in front on that turn's
    /// screen. Notes set on `preferences` itself are kept only when they
    /// name that app.
    public func preferences(forFront front: AppRef?) -> UserPreferences {
        var p = preferences
        if let notes = appNotes.notes(forFront: front) {
            p.appNotes = notes
        } else if let fixed = p.appNotes, let front,
            AppNotesBook.nameKey(fixed.app) == AppNotesBook.nameKey(front.name)
        {
            p.appNotes = fixed
        } else {
            p.appNotes = nil
        }
        return p
    }
}

/// Custom instructions as they are stored: at most
/// `AppSettings.customInstructionsLimit` characters.
public enum CustomInstructions {
    public static func clamp(_ text: String) -> String {
        text.count <= AppSettings.customInstructionsLimit ? text : String(text.prefix(AppSettings.customInstructionsLimit))
    }
}
