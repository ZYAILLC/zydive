// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Which links `open` accepts, as Freefall's `open_links.link_error` reads
/// them (with the parts of Python's `urllib.parse` and `ipaddress` it relies
/// on). A plain app or folder name (no `scheme:`) is left to the app
/// resolver. No DNS, network or app lookup happens here.
public enum LinkCheck {
    public static let refused = "open_scheme_refused: use an HTTP or HTTPS link or a mailto draft"
    public static let invalid = "open_invalid_url: check the address and encode spaces as %20"

    /// Why `open` refuses `name`, or nil.
    public static func error(_ name: String) -> String? { error(name.scalars) }

    static func error(_ raw: Scalars) -> String? {
        let name = Py.strip(raw)
        guard let colon = schemeEnd(name) else { return nil }
        let scheme = Py.lower(Array(name[..<colon])).string
        guard scheme == "http" || scheme == "https" || scheme == "mailto" else { return refused }
        if hasBadCharacter(name) || !Py.isPrintable(percentDecoded(name)) { return invalid }
        return urlOK(name, colon: colon, scheme: scheme) ? nil : invalid
    }

    /// `^[a-zA-Z][a-zA-Z0-9+.-]*:`: the index of the colon.
    private static func schemeEnd(_ s: Scalars) -> Int? {
        guard let f = s.first, Py.isASCIIAlpha(f) else { return nil }
        var i = 1
        while i < s.count, Py.isASCIIAlpha(s[i]) || Py.isASCIIDigit(s[i]) || s[i] == "+" || s[i] == "." || s[i] == "-" {
            i += 1
        }
        return i < s.count && s[i] == ":" ? i : nil
    }

    /// `[\s\\"<>]|%(?![0-9a-fA-F]{2})`.
    private static func hasBadCharacter(_ s: Scalars) -> Bool {
        for (i, c) in s.enumerated() {
            if Py.isSpace(c) || c == "\\" || c == "\"" || c == "<" || c == ">" { return true }
            if c == "%", !(i + 2 < s.count && Py.isASCIIHex(s[i + 1]) && Py.isASCIIHex(s[i + 2])) { return true }
        }
        return false
    }

    /// `urllib.parse.unquote` (UTF-8, errors="replace"): each run of ASCII
    /// characters has its %XX escapes decoded together; other characters stay.
    static func percentDecoded(_ s: Scalars) -> Scalars {
        guard s.contains("%") else { return s }
        var out: Scalars = []
        var i = 0
        while i < s.count {
            if s[i].value >= 0x80 {
                out.append(s[i])
                i += 1
                continue
            }
            var j = i
            while j < s.count, s[j].value < 0x80 { j += 1 }
            out += decodeRun(s[i..<j])
            i = j
        }
        return out
    }

    private static func decodeRun(_ run: ArraySlice<Unicode.Scalar>) -> Scalars {
        // Python splits on "%": the first piece stays; every later piece is a
        // byte when it starts with two hex digits, else "%" and the piece.
        let pieces = run.split(separator: "%", omittingEmptySubsequences: false)
        var bytes = pieces[0].map { UInt8($0.value) }
        for piece in pieces.dropFirst() {
            let b = piece.map { UInt8($0.value) }
            if b.count >= 2, let hi = hexValue(b[0]), let lo = hexValue(b[1]) {
                bytes.append(hi << 4 | lo)
                bytes += b[2...]
            } else {
                bytes.append(0x25)
                bytes += b
            }
        }
        return String(decoding: bytes, as: UTF8.self).scalars
    }

    private static func hexValue(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: b - 0x30
        case 0x41...0x46: b - 0x41 + 10
        case 0x61...0x66: b - 0x61 + 10
        default: nil
        }
    }

    private static func firstIndex(_ s: ArraySlice<Unicode.Scalar>, of set: Set<Unicode.Scalar>) -> Int? {
        s.firstIndex(where: set.contains)
    }

    /// `urlsplit(name)` and `link_error`'s checks of its parts: false where
    /// Python answers "invalid" (or `urlsplit` raises).
    private static func urlOK(_ name: Scalars, colon: Int, scheme: String) -> Bool {
        let rest = name[(colon + 1)...]
        var netloc: ArraySlice<Unicode.Scalar> = []
        var url: ArraySlice<Unicode.Scalar>
        if rest.count >= 2, rest[rest.startIndex] == "/", rest[rest.startIndex + 1] == "/" {
            let after = rest[(rest.startIndex + 2)...]
            let end = firstIndex(after, of: ["/", "?", "#"]) ?? after.endIndex
            netloc = after[..<end]
            let open = netloc.contains("["), close = netloc.contains("]")
            if open != close || (open && !bracketedNetlocOK(Array(netloc))) { return false }
            url = after[end...]
        } else {
            url = rest
        }
        if let h = url.firstIndex(of: "#") { url = url[..<h] }
        var query: ArraySlice<Unicode.Scalar> = []
        if let q = url.firstIndex(of: "?") {
            query = url[(q + 1)...]
            url = url[..<q]
        }
        // _checknetloc: a non-ASCII netloc whose NFKC form gains a delimiter.
        if netloc.contains(where: { $0.value >= 0x80 }),
            netloc.contains(where: { !["@", ":", "#", "?"].contains($0) && Py.isNFKCURLDelimiter($0) })
        {
            return false
        }
        if scheme == "mailto" {
            // Only ordinary draft fields, never mail-client options.
            let afterScheme = name[7...]
            if afterScheme.starts(with: ["/", "/"]) || name.contains("#") || !mailtoPathOK(url) { return false }
            if query.isEmpty { return true }
            for field in query.split(separator: "&", omittingEmptySubsequences: false) {
                let key = Py.lower(Array(field.prefix { $0 != "=" })).string
                if (key != "subject" && key != "body") || !field.contains("=") { return false }
            }
            return true
        }
        return hostOK(Array(netloc))
    }

    /// `[^@/:,;?&%]+@[\w.-]+` matched whole.
    private static func mailtoPathOK(_ s: ArraySlice<Unicode.Scalar>) -> Bool {
        guard let at = s.firstIndex(of: "@"), at > s.startIndex else { return false }
        let local = s[..<at], domain = s[(at + 1)...]
        let refused: Set<Unicode.Scalar> = ["@", "/", ":", ",", ";", "?", "&", "%"]
        return !local.contains(where: refused.contains) && !domain.isEmpty
            && domain.allSatisfy { Py.isWord($0) || $0 == "." || $0 == "-" }
    }

    /// `not url.hostname or "@" in netloc or "%" in netloc or url.port == 0
    /// or netloc.endswith(":")`, with `url.port` raising on a bad port.
    private static func hostOK(_ netloc: Scalars) -> Bool {
        if netloc.contains("@") || netloc.contains("%") || netloc.last == ":" { return false }
        let hostname: ArraySlice<Unicode.Scalar>, port: ArraySlice<Unicode.Scalar>
        if let open = netloc.firstIndex(of: "[") {
            let bracketed = netloc[(open + 1)...]
            if let close = bracketed.firstIndex(of: "]") {
                hostname = bracketed[..<close]
                let after = bracketed[(close + 1)...]
                port = after.firstIndex(of: ":").map { after[($0 + 1)...] } ?? []
            } else {
                hostname = bracketed
                port = []
            }
        } else if let c = netloc.firstIndex(of: ":") {
            hostname = netloc[..<c]
            port = netloc[(c + 1)...]
        } else {
            hostname = netloc[...]
            port = []
        }
        if hostname.isEmpty { return false }
        if port.isEmpty { return true }
        // int() refuses more than 4,300 digits (sys.int_info.default_max_str_digits).
        if port.count > 4_300 || !port.allSatisfy(Py.isASCIIDigit) { return false }
        let digits = port.drop { $0 == "0" }
        let value = digits.count > 5 ? Int.max : (Int(String(String.UnicodeScalarView(digits))) ?? 0)
        return (1...65535).contains(value)
    }

    /// `_check_bracketed_netloc`.
    private static func bracketedNetlocOK(_ netloc: Scalars) -> Bool {
        let hostPort = netloc.lastIndex(of: "@").map { Array(netloc[($0 + 1)...]) } ?? netloc
        let hostname: Scalars
        if let open = hostPort.firstIndex(of: "[") {
            if open != 0 { return false }
            let bracketed = hostPort[(open + 1)...]
            if let close = bracketed.firstIndex(of: "]") {
                let port = bracketed[(close + 1)...]
                if !port.isEmpty, port.first != ":" { return false }
                hostname = Array(bracketed[..<close])
            } else {
                hostname = Array(bracketed)
            }
        } else {
            hostname = hostPort.firstIndex(of: ":").map { Array(hostPort[..<$0]) } ?? hostPort
        }
        // _check_bracketed_host: an IPvFuture, else an IPv6 address.
        if let f = hostname.first, f == "v" || f == "V" {
            let rest = hostname.dropFirst()
            let n = rest.prefix(while: Py.isASCIIHex).count
            let after = rest.dropFirst(n)
            return n > 0 && after.first == "." && after.count > 1 && !after.contains("\n")
        }
        return ipv4(hostname) == nil && ipv6(hostname)
    }

    /// `ipaddress.IPv4Address`: four decimal octets, no leading zeros.
    private static func ipv4(_ s: Scalars) -> UInt32? {
        let octets = s.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return nil }
        var acc: UInt32 = 0
        for o in octets {
            guard !o.isEmpty, o.count <= 3, o.allSatisfy(Py.isASCIIDigit), o.count == 1 || o.first != "0",
                let v = UInt32(String(String.UnicodeScalarView(o))), v <= 255
            else { return nil }
            acc = acc << 8 | v
        }
        return acc
    }

    /// `ipaddress.IPv6Address` (a scope id makes the netloc invalid anyway: it holds `%`).
    private static func ipv6(_ s: Scalars) -> Bool {
        if s.isEmpty || s.contains("%") { return false }
        var parts = s.split(separator: ":", omittingEmptySubsequences: false).map { Array($0) }
        if parts.count < 3 { return false }
        if let last = parts.last, last.contains(".") {
            guard let v4 = ipv4(last) else { return false }
            parts.removeLast()
            parts.append(String(v4 >> 16 & 0xFFFF, radix: 16).scalars)
            parts.append(String(v4 & 0xFFFF, radix: 16).scalars)
        }
        if parts.count > 9 { return false }
        var skip: Int?
        if parts.count > 2 {
            for i in 1..<(parts.count - 1) where parts[i].isEmpty {
                if skip != nil { return false }
                skip = i
            }
        }
        let hi: Int, lo: Int
        if let i = skip {
            var h = i, l = parts.count - i - 1
            if parts[0].isEmpty {
                h -= 1
                if h > 0 { return false }
            }
            if parts[parts.count - 1].isEmpty {
                l -= 1
                if l > 0 { return false }
            }
            if 8 < h + l + 1 { return false }
            (hi, lo) = (h, l)
        } else {
            if parts.count != 8 || parts[0].isEmpty || parts[7].isEmpty { return false }
            (hi, lo) = (8, 0)
        }
        func hextet(_ p: Scalars) -> Bool { !p.isEmpty && p.count <= 4 && p.allSatisfy(Py.isASCIIHex) }
        return parts[..<hi].allSatisfy(hextet) && parts[(parts.count - lo)...].allSatisfy(hextet)
    }
}
