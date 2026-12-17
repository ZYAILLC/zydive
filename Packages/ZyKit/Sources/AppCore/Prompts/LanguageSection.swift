// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

extension PromptSections {
    /// The user's language, when known. Prompts stay English; the user's
    /// language only decides what `say`, `ask`, `plan`, `done`, `answer`
    /// and label text is written in.
    static func language(_ code: String) -> String {
        guard let name = languageName(code) else { return "" }
        return #"""

            Language: the user speaks \#(name). Read the task and what they say in \#(name). Command words stay in English exactly as listed above; text you type follows the task as the user said it, and say, ask, plan, done, answer and label text is in \#(name).

            """#
    }

    /// The English name of a BCP 47 language ("zh-Hans" -> "Chinese"); nil
    /// when the code is empty or unknown.
    static func languageName(_ code: String) -> String? {
        let trimmed = PlainText.line(code)
        guard !trimmed.isEmpty,
            let language = Locale.Language(identifier: trimmed).languageCode?.identifier,
            let name = Locale(identifier: "en_US_POSIX").localizedString(forLanguageCode: language),
            name.lowercased() != language.lowercased()
        else { return nil }
        return PlainText.note(name, limit: 40)
    }
}
