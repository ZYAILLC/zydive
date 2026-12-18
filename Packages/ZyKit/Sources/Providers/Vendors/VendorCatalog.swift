import AppCore
import CryptoKit
import Foundation

/// The vendor table: every file in `Resources/vendors/`, checked when read.
public struct VendorCatalog: Sendable {
    /// Built-in vendors by id, the custom template included.
    public let vendors: [String: VendorDescriptor]

    /// The id of the template for addresses the user enters.
    public static let customTemplateID = "custom"
    /// Ids of vendors made from the template start with this.
    public static let customPrefix = "custom-"

    public struct Problem: Error, Hashable, Sendable, CustomStringConvertible {
        public var file: String
        public var reason: String
        public var description: String { "\(file): \(reason)" }
    }

    /// The table shipped with the app.
    public static func bundled() throws -> VendorCatalog {
        try load(folder: bundledFolder())
    }

    /// The `vendors` folder in this module's resources.
    static func bundledFolder() throws -> URL {
        guard let folder = Bundle.module.url(forResource: "vendors", withExtension: nil) else {
            throw Problem(file: "vendors", reason: "folder missing from the bundle")
        }
        return folder
    }

    /// Reads and checks every `<id>.json` in `folder`.
    public static func load(folder: URL) throws -> VendorCatalog {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var vendors: [String: VendorDescriptor] = [:]
        for file in files {
            let name = file.lastPathComponent
            let vendor: VendorDescriptor
            do {
                vendor = try JSONDecoder().decode(VendorDescriptor.self, from: Data(contentsOf: file))
            } catch {
                throw Problem(file: name, reason: "does not read: \(error)")
            }
            if let reason = problem(with: vendor, fileStem: file.deletingPathExtension().lastPathComponent) {
                throw Problem(file: name, reason: reason)
            }
            guard vendors[vendor.id] == nil else { throw Problem(file: name, reason: "duplicate id \(vendor.id)") }
            vendors[vendor.id] = vendor
        }
        guard let template = vendors[customTemplateID], template.isTemplate else {
            throw Problem(file: "\(customTemplateID).json", reason: "the custom template is missing")
        }
        return VendorCatalog(vendors: vendors)
    }

    /// Why `vendor` cannot be used, or nil.
    static func problem(with vendor: VendorDescriptor, fileStem: String) -> String? {
        if vendor.id != fileStem { return "id \(vendor.id) differs from the file name" }
        if !KeychainStore.isValidVendor(vendor.id) { return "id is not lowercase letters, digits and - _ ." }
        if vendor.id.hasPrefix(customPrefix) { return "built-in ids never start with \(customPrefix)" }
        if vendor.names.en.isEmpty || vendor.names.zhHans.isEmpty { return "a name is empty" }
        if vendor.isTemplate != (vendor.id == customTemplateID) { return "only the custom template has no base address" }
        if let base = vendor.baseURL, base.isOnThisMac != (vendor.region == .local) {
            return "region local must match a loopback base address"
        }
        if vendor.auth.scheme == .none && vendor.auth.required { return "a required key needs an auth scheme" }
        if let path = vendor.modelsEndpoint, !RequestPath.isAllowed(path) { return "modelsEndpoint is not a path" }
        if let docs = vendor.docsURL, docs.scheme != "https" { return "docsURL must be https" }
        if vendor.alternativeProtocols.contains(vendor.wireProtocol) { return "alternativeProtocols repeats protocol" }
        return nil
    }

    /// Built-in vendors (not the template), in a stable order.
    public var builtIn: [VendorDescriptor] {
        vendors.values.filter { !$0.isTemplate }.sorted { $0.id < $1.id }
    }

    public subscript(id: String) -> VendorDescriptor? { vendors[id] }

    public enum CustomProblem: Error, Hashable, Sendable {
        /// The address breaks the address rules (https unless on this Mac, ...).
        case address(ServiceAddress.Problem)
        /// The template does not offer this protocol.
        case unsupportedProtocol(WireProtocol)
    }

    /// A vendor at an address the user entered. Plain http is allowed only
    /// for `localhost`, `127.0.0.1` and `::1`. The id follows from the
    /// address and protocol, so a changed address is a new vendor: its own
    /// consent and its own key.
    public func custom(address raw: String, protocol wire: WireProtocol, name: String? = nil) throws(CustomProblem)
        -> VendorDescriptor
    {
        // `load` guarantees the template.
        var vendor = vendors[Self.customTemplateID]!
        let address: ServiceAddress
        do {
            address = try ServiceAddress(raw)
        } catch {
            throw .address(error)
        }
        guard wire == vendor.wireProtocol || vendor.alternativeProtocols.contains(wire) else {
            throw .unsupportedProtocol(wire)
        }
        vendor.id = Self.customID(address: address, protocol: wire)
        vendor.baseURL = address
        vendor.wireProtocol = wire
        vendor.alternativeProtocols = []
        vendor.region = .custom
        vendor.auth = VendorAuth(scheme: wire == .anthropicMessages ? .xAPIKey : .bearer, required: false)
        let shown = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = shown.isEmpty ? address.host : String(shown.prefix(64))
        vendor.names = VendorNames(en: label, zhHans: label)
        return vendor
    }

    /// An OpenAI-compatible server the user entered in Settings; nil when
    /// its address breaks the address rules.
    public func custom(_ endpoint: CustomEndpoint) -> VendorDescriptor? {
        guard var v = try? custom(address: endpoint.address, protocol: .chatCompletions, name: endpoint.name) else {
            return nil
        }
        // The user ticks whether its models see images.
        v.visionHint.source = endpoint.seesImages ? .installed : .user
        return v
    }

    /// The vendor `id` names: a built-in one, or a custom one whose
    /// `endpoint` (the address the choice was made with) gives this very id.
    /// Nil for the template, an unknown id, or an address that does not
    /// match the id (it changed since: another vendor).
    public func resolve(_ id: String, endpoint: String?) -> VendorDescriptor? {
        if let v = vendors[id] { return v.isTemplate ? nil : v }
        guard id.hasPrefix(Self.customPrefix), let endpoint,
            let v = try? custom(address: endpoint, protocol: .chatCompletions), v.id == id
        else { return nil }
        return v
    }

    /// `custom-` and 8 hex digits of the SHA-256 of the address and protocol.
    static func customID(address: ServiceAddress, protocol wire: WireProtocol) -> String {
        let digest = SHA256.hash(data: Data("\(address.normalized)|\(wire.rawValue)".utf8))
        return customPrefix + digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}

/// The part of a request address below the vendor's base address.
enum RequestPath {
    /// Starts with `/`, may carry a query, and has no fragment, white space,
    /// control characters or backslashes.
    static func isAllowed(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), path.utf8.count <= 2048 else { return false }
        return path.unicodeScalars.allSatisfy { s in
            s.value > 0x20 && s.value < 0x7F && s != "#" && s != "\\"
        }
    }
}
