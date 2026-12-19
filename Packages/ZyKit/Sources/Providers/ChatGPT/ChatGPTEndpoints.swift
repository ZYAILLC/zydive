import AppCore
import Foundation

/// Where Sign in with ChatGPT talks to, and the constants of the flow.
///
/// Two services are involved and each is its own vendor for the provider
/// transport (so the consent gate, the address check and the no-redirect
/// rule apply to every request):
/// - the sign-in server (`issuer`): discovery, keys, token exchange,
///   refresh and revocation; it never receives user content;
/// - the model API (`apiBase`): the model list and Responses requests,
///   with the signed-in account's access token.
///
/// The production values come from the official documentation; tests point
/// both at a mock server on 127.0.0.1.
public struct ChatGPTEndpoints: Hashable, Sendable {
    /// The sign-in server. Every endpoint read from its discovery document
    /// must lie below this address, so tokens never go to another host.
    public let issuer: ServiceAddress
    /// The model API (`/models`, `/responses` below it).
    public let apiBase: ServiceAddress
    /// The `resource` parameter: the audience of the access token.
    public let resource: String

    public init(issuer: ServiceAddress, apiBase: ServiceAddress, resource: String = ChatGPTEndpoints.productionResource) {
        self.issuer = issuer
        self.apiBase = apiBase
        self.resource = resource
    }

    public static let productionResource = "https://api.openai.com/v1"

    /// `https://auth.openai.com` and `https://api.openai.com/v1`.
    public static let production: ChatGPTEndpoints = {
        // Constant addresses that pass the address rules.
        ChatGPTEndpoints(
            issuer: try! ServiceAddress("https://auth.openai.com"), apiBase: try! ServiceAddress(productionResource))
    }()

    /// The issuer exactly as the ID token and the callback's `iss` carry it.
    public var issuerString: String { issuer.normalized }

    // MARK: flow constants

    /// The client id of a first sign-in (dynamic registration). Never saved.
    public static let dynamicClientID = "dynamic_agent_client"
    /// Every scope the app asks for.
    public static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    /// The scope that lets requests use the ChatGPT plan.
    public static let planScope = "chatgpt.tokens.use.direct"
    /// Path of the loopback callback.
    public static let callbackPath = "/auth/callback"
    /// Where the user manages the plan's usage for apps ("Manage usage").
    public static let manageUsageURL = URL(string: "https://chatgpt.com/settings/usage")!

    // MARK: vendors

    /// Vendor id of the sign-in server.
    public static let signInVendorID = "chatgpt-signin"
    /// Vendor id of the model API used with the ChatGPT plan.
    public static let apiVendorID = "chatgpt"

    /// The sign-in server as a transport vendor: no key (it is a public
    /// client; the tokens it handles go in form bodies).
    public var signInVendor: VendorDescriptor {
        Self.descriptor(id: Self.signInVendorID, base: issuer, scheme: "none", required: false, models: nil)
    }

    /// The model API as a transport vendor: bearer access token, required.
    public var apiVendor: VendorDescriptor {
        Self.descriptor(id: Self.apiVendorID, base: apiBase, scheme: "bearer", required: true, models: "/models")
    }

    /// What the user agrees to when choosing the ChatGPT plan: contacting the
    /// sign-in server (no user content), and sending task content to the
    /// model API. The app records these after the user's answer to the
    /// consent notice; without them nothing is sent.
    public func consentScopes(task categories: Set<ConsentCategory> = ConsentCategory.task) -> [ConsentScope] {
        [
            ConsentScope(vendor: Self.signInVendorID, address: issuer, categories: []),
            ConsentScope(vendor: Self.apiVendorID, address: apiBase, categories: categories),
        ]
    }

    /// A vendor entry built from the same JSON the vendor table uses, so it
    /// carries no fields the table would not have.
    static func descriptor(id: String, base: ServiceAddress, scheme: String, required: Bool, models: String?)
        -> VendorDescriptor
    {
        let object: [String: Any] = [
            "id": id,
            "names": ["en": "ChatGPT", "zh-Hans": "ChatGPT"],
            "region": base.isOnThisMac ? "local" : "global",
            "protocol": "responses",
            "baseURL": base.normalized,
            "auth": ["scheme": scheme, "required": required],
            "modelsEndpoint": models ?? NSNull(),
            "visionHint": ["source": "modelList", "field": NSNull(), "models": [String]()],
            "coordinates": ["space": "pixels", "byModelPrefix": [String: String](), "measured": false],
            "thinking": [
                "minimum": NSNull(), "byModelPrefix": [String: String](), "canDisable": NSNull(),
                "note": "Whether the ChatGPT plan route accepts reasoning.effort is not documented: the model's lowest setting is sent, and left out after a refusal. Measured 2026-12-20 on gpt-6.1-terra: effort none and image detail original were accepted; the first text came after a median 1.55 s, against 2.18 s without the field.",
            ],
            "limits": ["imageURLs": false, "dataURIPrefix": true, "maxImageTokens": NSNull(), "tools": true],
            "docsURL": "https://developers.openai.com/siwc/token-sharing-open-source",
            "verified": false,
            "checkedOn": "2026-12-18",
        ]
        // Built from constants and an address that already passed the rules.
        let data = try! JSONSerialization.data(withJSONObject: object)
        return try! JSONDecoder().decode(VendorDescriptor.self, from: data)
    }
}
