import Foundation

/// A cloud model registered in Settings → Summary: an Azure OpenAI deployment
/// or a model on OpenAI, Anthropic or OpenRouter. The API key is not part of
/// it: keys live in the Keychain (see `keyAccount`), per resource for Azure
/// and per provider for the others.
///
/// Persisted as JSON under the historic `Summary.AzureDeployments` key, so
/// entries saved before providers existed have no `provider` and decode as
/// Azure. The field names `endpoint` and `deployment` are part of that
/// format; `deployment` holds the model id for non-Azure providers.
struct CloudModel: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var provider: CloudProvider = .azure
    /// Label shown in pickers; falls back to the model id when empty.
    var name: String = ""
    /// Azure only: resource endpoint as shown in the Azure portal, e.g.
    /// `https://<resource>.openai.azure.com/`. Only the scheme and host are
    /// used, so a pasted Target URI works too.
    var endpoint: String = ""
    /// Azure deployment name, or the provider's model id. Sent as `model`.
    var deployment: String = ""
    var reasoningEffort: ReasoningEffort = .none

    init(id: UUID = UUID(),
         provider: CloudProvider = .azure,
         name: String = "",
         endpoint: String = "",
         deployment: String = "",
         reasoningEffort: ReasoningEffort? = nil) {
        self.id = id
        self.provider = provider
        self.name = name
        self.endpoint = endpoint
        self.deployment = deployment
        self.reasoningEffort = reasoningEffort ?? provider.defaultEffort
    }

    private enum CodingKeys: String, CodingKey {
        case id, provider, name, endpoint, deployment, reasoningEffort
    }

    /// Lenient so a saved list never fails to load as a whole: a missing
    /// field takes its default (a missing `provider` is Azure, as every entry
    /// saved before providers existed). An unknown provider or effort from a
    /// newer build still fails this entry.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        provider = try c.decodeIfPresent(CloudProvider.self, forKey: .provider) ?? .azure
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        endpoint = try c.decodeIfPresent(String.self, forKey: .endpoint) ?? ""
        deployment = try c.decodeIfPresent(String.self, forKey: .deployment) ?? ""
        reasoningEffort = try c.decodeIfPresent(ReasoningEffort.self, forKey: .reasoningEffort)
            ?? provider.defaultEffort
    }

    var displayName: String {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? deployment : label
    }

    /// Recorded as the summary's model on the transcript and sent to the
    /// webhook. `azure/<deployment>` is the historic format; keep it.
    var shortName: String { provider.rawValue + "/" + deployment }

    /// Keychain account of the key this model uses: the Azure resource's, or
    /// the provider's. Nil when an Azure endpoint isn't a valid https URL.
    var keyAccount: String? {
        if provider == .azure {
            return resourceKey.map { "azure-openai-key:" + $0 }
        }
        return provider.keychainAccount
    }

    /// Where chat requests go: the Azure resource's v1 chat-completions URL,
    /// or the provider's fixed endpoint.
    var chatURL: URL? {
        provider == .azure ? Self.chatCompletionsURL(endpoint: endpoint) : provider.fixedChatURL
    }

    /// Azure only: `https://<host>[:port]` of the endpoint — the identity of
    /// the Azure resource.
    var resourceKey: String? { Self.resourceKey(endpoint: endpoint) }

    /// Host shown in Settings next to the model id.
    var hostLabel: String {
        if provider == .azure {
            return URL(string: endpoint)?.host ?? endpoint
        }
        return provider.displayName
    }

    static func resourceKey(endpoint: String) -> String? {
        guard let components = httpsComponents(endpoint) else { return nil }
        let port = components.port.map { ":\($0)" } ?? ""
        return "https://\(components.host!)\(port)"
    }

    /// The v1 chat-completions URL of the endpoint's resource. The path is
    /// dropped so the portal's Target URI (`…/openai/deployments/<name>/…`)
    /// works as well as the bare resource endpoint. Nil for anything but an
    /// https URL.
    static func chatCompletionsURL(endpoint: String) -> URL? {
        guard var components = httpsComponents(endpoint) else { return nil }
        components.path = "/openai/v1/chat/completions"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private static func httpsComponents(_ endpoint: String) -> URLComponents? {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URLComponents(string: trimmed),
              parsed.scheme?.lowercased() == "https",
              let host = parsed.host?.lowercased(), !host.isEmpty
        else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = parsed.port
        return components
    }
}
