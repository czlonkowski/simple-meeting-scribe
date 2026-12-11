import Foundation

/// How hard a cloud reasoning model thinks before answering. Shared by every
/// provider; each client maps it to its own request field
/// (`reasoning_effort`, OpenRouter's `reasoning.effort`, Anthropic's
/// `output_config.effort`). Raw values are persisted, so never rename them.
///
/// Reasoning models count reasoning against the output budget and think
/// before the first token, so `none` gives the fastest summaries.
/// `modelDefault` leaves the field out, for models that reject it.
enum ReasoningEffort: String, Codable, CaseIterable, Identifiable, Sendable {
    case modelDefault
    case none
    case low
    case medium
    case high

    var id: String { rawValue }

    /// Value of the OpenAI-style `reasoning_effort` field; nil omits it.
    var apiValue: String? { self == .modelDefault ? nil : rawValue }

    var displayName: String {
        switch self {
        case .modelDefault: "Model default (not sent)"
        case .none:         "None — fastest"
        case .low:          "Low"
        case .medium:       "Medium"
        case .high:         "High"
        }
    }
}
