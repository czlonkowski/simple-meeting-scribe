import Foundation

/// The cloud services a summary model can run on. Raw values are persisted
/// in `CloudModel` and become the prefix of the summary's model name, so
/// never rename them.
enum CloudProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case azure
    case openai
    case anthropic
    case openrouter

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .azure:      "Azure OpenAI"
        case .openai:     "OpenAI"
        case .anthropic:  "Anthropic"
        case .openrouter: "OpenRouter"
        }
    }

    /// Azure needs the user's resource endpoint; the others have a fixed
    /// API host, so their key is never sent anywhere else.
    var usesCustomEndpoint: Bool { self == .azure }

    /// Fixed chat endpoint of the providers without a custom endpoint.
    var fixedChatURL: URL? {
        switch self {
        case .azure:      nil
        case .openai:     URL(string: "https://api.openai.com/v1/chat/completions")
        case .anthropic:  URL(string: "https://api.anthropic.com/v1/messages")
        case .openrouter: URL(string: "https://openrouter.ai/api/v1/chat/completions")
        }
    }

    /// Keychain account of the provider-wide API key. Azure keys are stored
    /// per resource instead (see `CloudModel.keyAccount`).
    var keychainAccount: String? {
        switch self {
        case .azure:      nil
        case .openai:     "openai-api-key"
        case .anthropic:  "anthropic-api-key"
        case .openrouter: "openrouter-api-key"
        }
    }

    /// Label of the model field in the editor.
    var modelFieldLabel: String { self == .azure ? "Deployment" : "Model" }

    var modelPlaceholder: String {
        switch self {
        case .azure:      "gpt54"
        case .openai:     "gpt-5.4"
        case .anthropic:  "claude-sonnet-5-5"
        case .openrouter: "anthropic/claude-sonnet-5.5"
        }
    }

    /// Efforts the provider can honor. Current Claude models can't turn
    /// thinking off (`disabled` is a 400), so Anthropic offers no `none`.
    var supportedEfforts: [ReasoningEffort] {
        switch self {
        case .anthropic: [.modelDefault, .low, .medium, .high]
        case .azure, .openai, .openrouter: ReasoningEffort.allCases
        }
    }

    /// Effort a new model of this provider starts with: the fastest one.
    var defaultEffort: ReasoningEffort { self == .anthropic ? .low : .none }

    /// Footer of the editor: where to find the key and model id.
    var editorHelp: String {
        switch self {
        case .azure:
            "Endpoint and key come from the Azure portal → your resource → Keys and Endpoint; a deployment's Target URI works too. Deployment is the deployment name, not the model name. Deployments on the same resource share one key. Choose Model default for models without reasoning (e.g. gpt-4.1), which reject the setting."
        case .openai:
            "Key from platform.openai.com → API keys; all OpenAI models share it. Model is the API model id. Choose Model default for models without reasoning (e.g. gpt-4.1), which reject the setting."
        case .anthropic:
            "Key from platform.claude.com → API keys; all Anthropic models share it. Model is the API model id, e.g. claude-opus-5-5 or claude-haiku-5-5. Current Claude models always think; Low is the fastest."
        case .openrouter:
            "Key from openrouter.ai → Keys; all OpenRouter models share it. Model is the OpenRouter id (vendor/model). Requests ask OpenRouter to skip providers that keep or train on your data, so a model with no such provider fails."
        }
    }
}
