import Foundation

/// A model the user can summarize with: one of the bundled local MLX models,
/// or a cloud model registered in Settings → Summary (Azure OpenAI, OpenAI,
/// Anthropic or OpenRouter — see `CloudModel`).
///
/// Persisted as a single string so existing settings and transcripts keep
/// decoding: a local model is its HuggingFace repo ID (the historic
/// `LanguageModel` raw value), a cloud model is `azure:<uuid>` whatever its
/// provider — the prefix dates from when Azure was the only one, and keeping
/// it lets older builds read newer transcripts. `cloud:<uuid>` is accepted
/// too but never written. Using the model's UUID rather than its name keeps
/// per-meeting choices attached when the model is edited later.
enum SummaryModel: RawRepresentable, Codable, Hashable, Sendable {
    case local(LanguageModel)
    case cloud(UUID)

    private static let cloudPrefix = "azure:"
    private static let acceptedCloudPrefixes = ["azure:", "cloud:"]

    init?(rawValue: String) {
        if let prefix = Self.acceptedCloudPrefixes.first(where: rawValue.hasPrefix) {
            guard let id = UUID(uuidString: String(rawValue.dropFirst(prefix.count)))
            else { return nil }
            self = .cloud(id)
        } else if let model = LanguageModel(rawValue: rawValue) {
            self = .local(model)
        } else {
            return nil
        }
    }

    var rawValue: String {
        switch self {
        case .local(let model): model.rawValue
        case .cloud(let id):    Self.cloudPrefix + id.uuidString
        }
    }

    var isCloud: Bool {
        if case .cloud = self { true } else { false }
    }
}
