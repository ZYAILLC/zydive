// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Web addresses in an instant `open`. No DNS, network or app lookup.
enum InstantLinks {
    private static let scheme = InstantRegex(#"^[a-zA-Z][a-zA-Z0-9+.-]*:"#)
    // Never infer a web address from an absolute path or an application suffix.
    private static let domain = InstantRegex(
        #"^(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}$"#)

    /// The link `open` should use for `name`, or nil when it is an app or
    /// folder name. Explicit schemes are kept even when invalid (the plan step
    /// refuses them with the parser's reason), so the model never retries one.
    /// A bare name becomes an https link only when it parses as a host whose
    /// top-level domain is real: "budget.csv" and "Notes" stay names.
    static func link(_ name: String) -> String? {
        let host = name.prefix { $0 != "/" && $0 != "#" && $0 != "?" }
        let (domainPart, port): (Substring, Substring)
        if let colon = host.firstIndex(of: ":") {
            domainPart = host[..<colon]
            port = host[host.index(after: colon)...]
        } else {
            domainPart = host
            port = ""
        }
        let d = String(domainPart)
        let lower = d.lowercased()
        // Bundle identifiers and common local names such as Notes.app.
        var local = lower.hasPrefix("com.") || lower.hasPrefix("org.") || lower.hasPrefix("net.") || lower.hasPrefix("io.")
        local = local && d.filter { $0 == "." }.count >= 2
        local = local || [".app", ".exe", ".txt", ".md", ".pdf", ".docx", ".xlsx"].contains { lower.hasSuffix($0) }
        let tld = lower.split(separator: ".", omittingEmptySubsequences: false).last.map(String.init) ?? lower
        let real = InstantTLDs.all.contains(tld)
        let portOK = port.isEmpty || port.unicodeScalars.allSatisfy(Py.isDigit)
        if !local, real, d.unicodeScalars.allSatisfy(\.isASCII), domain.full(d) != nil, portOK {
            return "https://" + name
        }
        if scheme.search(name) != nil { return name }
        return nil
    }
}
