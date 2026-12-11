import Foundation

/// Streams replies from the Anthropic Messages API (`/v1/messages`).
///
/// Current Claude models always think and reject sampling parameters, so
/// neither `thinking` nor `temperature` is sent: depth is set with
/// `output_config.effort`, and `none` maps to `low` because thinking can't
/// be turned off. Thinking text is never displayed (it streams as
/// `thinking_delta`, which is ignored), but it counts against `max_tokens`.
struct AnthropicClient: CloudChatClient {
    static let apiVersion = "2026-10-21"

    let model: CloudModel
    let url: URL
    private let apiKey: String

    init(model: CloudModel, apiKey: String) throws {
        guard let url = model.chatURL else {
            throw CloudClientError.invalidEndpoint(model: model.displayName)
        }
        guard !apiKey.isEmpty else {
            throw CloudClientError.missingAPIKey(model: model.displayName, provider: .anthropic)
        }
        self.model = model
        self.url = url
        self.apiKey = apiKey
    }

    func stream(prompt: String,
                instructions: String,
                maxCompletionTokens: Int,
                reasoningEffort: ReasoningEffort?) -> AsyncThrowingStream<String, Error> {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        do {
            request.httpBody = try Self.requestBody(model: model, prompt: prompt,
                                                    instructions: instructions,
                                                    maxCompletionTokens: maxCompletionTokens,
                                                    reasoningEffort: reasoningEffort)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        return CloudTransport.stream(request, model: model) { line in
            try Self.parse(line: line)
        }
    }

    // MARK: - Request

    private struct MessagesRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }
        struct OutputConfig: Encodable {
            let effort: String
        }
        let model: String
        let maxTokens: Int
        let system: String
        let messages: [Message]
        let stream = true
        let outputConfig: OutputConfig?
    }

    /// `output_config.effort` for an effort; nil leaves the model default.
    static func effortValue(_ effort: ReasoningEffort) -> String? {
        switch effort {
        case .modelDefault: nil
        case .none, .low:   "low"
        case .medium:       "medium"
        case .high:         "high"
        }
    }

    static func requestBody(model: CloudModel,
                            prompt: String,
                            instructions: String,
                            maxCompletionTokens: Int,
                            reasoningEffort: ReasoningEffort? = nil) throws -> Data {
        let effort = effortValue(reasoningEffort ?? model.reasoningEffort)
        let body = MessagesRequest(
            model: model.deployment,
            maxTokens: maxCompletionTokens,
            system: instructions,
            messages: [.init(role: "user", content: prompt)],
            outputConfig: effort.map { .init(effort: $0) })
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try encoder.encode(body)
    }

    // MARK: - Server-sent events

    /// Parse one server-sent-events line. Only text deltas and the stop
    /// reason produce events; `event:` lines, pings, thinking deltas and
    /// block boundaries don't. An `error` event (e.g. `overloaded_error`
    /// after HTTP 200) throws.
    static func parse(line: String) throws -> [CloudStreamEvent] {
        guard let payload = CloudTransport.payload(of: line) else { return [] }

        struct Event: Decodable {
            struct Delta: Decodable {
                let type: String?
                let text: String?
                let stopReason: String?
            }
            struct StreamError: Decodable {
                let type: String?
                let message: String?
            }
            let type: String
            let delta: Delta?
            let error: StreamError?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let event = try? decoder.decode(Event.self, from: payload) else {
            throw CloudClientError.badResponse(.anthropic)
        }
        switch event.type {
        case "content_block_delta":
            guard event.delta?.type == "text_delta",
                  let text = event.delta?.text, !text.isEmpty else { return [] }
            return [.text(text)]
        case "message_delta":
            guard let reason = event.delta?.stopReason else { return [] }
            return [.finished(finish(reason))]
        case "error":
            switch event.error?.type {
            case "rate_limit_error":
                throw CloudClientError.rateLimited(.anthropic)
            case "overloaded_error":
                throw CloudClientError.server(.anthropic, status: 529,
                                              message: event.error?.message ?? "Overloaded")
            default:
                throw CloudClientError.server(.anthropic, status: 200, message: event.error?.message)
            }
        default:
            return []
        }
    }

    private static func finish(_ reason: String) -> CloudFinish {
        switch reason {
        case "end_turn", "stop_sequence":             .complete
        case "max_tokens", "model_context_window_exceeded": .outputLimit
        case "refusal":                                .refusal
        default:                                       .other(reason)
        }
    }
}
