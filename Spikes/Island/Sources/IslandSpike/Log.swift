import Foundation

/// One JSON object per line on stdout, flushed at once, so a driving script
/// can follow the app. Never put tokens, keys or screen content here.
enum Log {
    static func line(_ event: String, _ fields: [String: Any] = [:]) {
        var obj = fields
        obj["event"] = event
        obj["t"] = (Date().timeIntervalSince1970 * 1000).rounded() / 1000
        print(json(obj))
        fflush(stdout)
    }

    static func json(_ obj: Any, pretty: Bool = false) -> String {
        var opts: JSONSerialization.WritingOptions = [.sortedKeys]
        if pretty { opts.insert(.prettyPrinted) }
        guard JSONSerialization.isValidJSONObject(obj), let data = try? JSONSerialization.data(withJSONObject: obj, options: opts),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }

    static func rect(_ r: CGRect) -> [String: Double] {
        guard !r.isNull else { return [:] }
        return ["x": Double(r.minX), "y": Double(r.minY), "w": Double(r.width), "h": Double(r.height)]
    }
}
