import Foundation

/// Streams chat completions from an OpenAI-style endpoint: an Azure OpenAI
/// deployment over the v1 API (`<resource>/openai/v1/chat/completions`,
/// deployment name as `model`), OpenAI, or OpenRouter.
///
/// Temperature is never sent: gpt-5.5 and newer reject anything but the
/// default. Output is capped with `max_completion_tokens` (gpt-5.x rejects
/// `max_tokens`); OpenRouter reads the same field.
struct OpenAICompatibleClient: CloudChatClient {
    let model: CloudModel
    let url: URL
    private let apiKey: String

    init(model: CloudModel, apiKey: String) throws {
        precondition(model.provider != .anthropic, "Anthropic uses AnthropicClient")
        guard let url = model.chatURL else {
            throw CloudClientError.invalidEndpoint(model: model.displayName)
        }
        guard !apiKey.isEmpty else {
            throw CloudClientError.missingAPIKey(model: model.displayName, provider: model.provider)
        }
        self.model = model
        self.url = url
        self.apiKey = apiKey
    }

    func stream(prompt: String,
                instructions: String,
                maxCompletionTokens: Int,
                reasoningEffort: ReasoningEffort?) -> AsyncThrowingStream<String, Error> {
        let request: URLRequest
        do {
            request = try makeRequest(prompt: prompt, instructions: instructions,
                                      maxCompletionTokens: maxCompletionTokens,
                                      reasoningEffort: reasoningEffort)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        let provider = model.provider
        return CloudTransport.stream(request, model: model) { line in
            try Self.parse(line: line, provider: provider)
        }
    }

    // MARK: - Request

    private struct Message: Encodable {
        let role: String
        let content: String
    }

    /// Azure and OpenAI: reasoning as `reasoning_effort`.
    private struct ChatRequest: Encodable {
        let model: String
        let messages: [Message]
        let stream = true
        let maxCompletionTokens: Int
        let reasoningEffort: String?
    }

    /// OpenRouter: reasoning as a `reasoning` object, whose text is left out
    /// of the stream, and only providers that neither keep nor train on the
    /// prompt — the transcript is private.
    private struct OpenRouterRequest: Encodable {
        struct Reasoning: Encodable {
            let effort: String
            let exclude = true
        }
        struct Routing: Encodable {
            let dataCollection = "deny"
        }
        let model: String
        let messages: [Message]
        let stream = true
        let maxCompletionTokens: Int
        let reasoning: Reasoning?
        let provider = Routing()
    }

    static func requestBody(model: CloudModel,
                            prompt: String,
                            instructions: String,
                            maxCompletionTokens: Int,
                            reasoningEffort: ReasoningEffort? = nil) throws -> Data {
        let messages: [Message] = [.init(role: "system", content: instructions),
                                   .init(role: "user", content: prompt)]
        let effort = (reasoningEffort ?? model.reasoningEffort).apiValue
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        if model.provider == .openrouter {
            return try encoder.encode(OpenRouterRequest(
                model: model.deployment, messages: messages,
                maxCompletionTokens: maxCompletionTokens,
                reasoning: effort.map { .init(effort: $0) }))
        }
        return try encoder.encode(ChatRequest(
            model: model.deployment, messages: messages,
            maxCompletionTokens: maxCompletionTokens, reasoningEffort: effort))
    }

    private func makeRequest(prompt: String,
                             instructions: String,
                             maxCompletionTokens: Int,
                             reasoningEffort: ReasoningEffort?) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if model.provider == .azure {
            request.setValue(apiKey, forHTTPHeaderField: "api-key")
        } else {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try Self.requestBody(model: model, prompt: prompt,
                                                instructions: instructions,
                                                maxCompletionTokens: maxCompletionTokens,
                                                reasoningEffort: reasoningEffort)
        return request
    }

    // MARK: - Server-sent events

    /// Parse one server-sent-events line. Metadata chunks (prompt filter
    /// results, the trailing usage chunk, content-filter annotations on
    /// deltas, OpenRouter's processing comments) produce no events; an
    /// `error` object mid-stream throws (OpenRouter reports upstream failures
    /// that way after HTTP 200, with `finish_reason: "error"`).
    static func parse(line: String, provider: CloudProvider = .azure) throws -> [CloudStreamEvent] {
        guard let payload = CloudTransport.payload(of: line) else { return [] }

        struct Chunk: Decodable {
            struct Choice: Decodable {
                struct Delta: Decodable { let content: String? }
                let delta: Delta?
                let finishReason: String?
            }
            struct StreamError: Decodable {
                let code: LenientString?
                let message: String?
            }
            let choices: [Choice]?
            let error: StreamError?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let chunk = try? decoder.decode(Chunk.self, from: payload) else {
            throw CloudClientError.badResponse(provider)
        }
        if let error = chunk.error {
            let status = error.code.flatMap { Int($0.value) } ?? 200
            if status == 429 { throw CloudClientError.rateLimited(provider) }
            throw CloudClientError.server(provider, status: status, message: error.message)
        }
        var events: [CloudStreamEvent] = []
        for choice in chunk.choices ?? [] {
            if let content = choice.delta?.content, !content.isEmpty {
                events.append(.text(content))
            }
            if let reason = choice.finishReason {
                events.append(.finished(finish(reason)))
            }
        }
        return events
    }

    private static func finish(_ reason: String) -> CloudFinish {
        switch reason {
        case "stop":           .complete
        case "length":         .outputLimit
        case "content_filter": .contentFilter
        default:               .other(reason)
        }
    }
}
