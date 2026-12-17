// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Links in requests the user speaks or types ("open example.com"), before
/// any model is asked. No DNS, network or app lookup happens here.
public enum InstantLink {
    /// The address `open <name>` should open, or nil when `name` is an app
    /// or folder name.
    ///
    /// A bare name becomes an https link only when it reads as a host whose
    /// top-level domain is real (the IANA root zone): "budget.csv", "Notes",
    /// "Safari.app" and bundle ids such as "com.apple.Notes" stay names. A
    /// name with an explicit scheme is returned as written, even an invalid
    /// one, so the link check refuses it instead of a model retrying it.
    public static func address(_ name: String) -> String? {
        let s = name.scalars
        let hostEnd = s.firstIndex { $0 == "/" || $0 == "#" || $0 == "?" } ?? s.count
        let host = s[..<hostEnd]
        let colon = host.firstIndex(of: ":")
        let domain = Array(host[..<(colon ?? host.endIndex)])
        let port = colon.map { Array(host[($0 + 1)...]) } ?? []
        let lowered = Py.lower(domain).string
        // Bundle identifiers and local file and app names keep their meaning.
        var local = ["com.", "org.", "net.", "io."].contains { lowered.hasPrefix($0) } && domain.filter { $0 == "." }.count >= 2
        local = local || [".app", ".exe", ".txt", ".md", ".pdf", ".docx", ".xlsx"].contains { lowered.hasSuffix($0) }
        let lastLabel = Py.lower(Array(domain.split(separator: ".", omittingEmptySubsequences: false).last ?? [])).string
        let real = TopLevelDomains.all.contains(lastLabel)
        if !local && real && isDomain(domain) && port.allSatisfy(Py.isDigit) {
            return "https://" + name
        }
        return OpenTarget.hasScheme(s) ? name : nil
    }

    /// `(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}`, ASCII,
    /// case-insensitive, matched whole.
    static func isDomain(_ d: Scalars) -> Bool {
        let labels = d.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last, (2...63).contains(tld.count),
            tld.allSatisfy(Py.isASCIIAlpha)
        else { return false }
        for label in labels.dropLast() {
            guard (1...63).contains(label.count), let f = label.first, let l = label.last,
                isAlnum(f), isAlnum(l), label.allSatisfy({ isAlnum($0) || $0 == "-" })
            else { return false }
        }
        return true
    }

    private static func isAlnum(_ c: Unicode.Scalar) -> Bool { Py.isASCIIAlpha(c) || Py.isASCIIDigit(c) }
}

/// The top-level domains of the IANA root zone (ASCII names, lowercase),
/// from the `tlds.txt` resource.
public enum TopLevelDomains {
    public static let all: Set<String> = load()

    static func load() -> Set<String> {
        guard let url = Bundle.module.url(forResource: "tlds", withExtension: "txt", subdirectory: "Resources"),
            let text = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        return Set(
            text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") })
    }
}
