import Foundation
import OSLog

/// Streams a single-turn reply from a cloud model. The summary passes and
/// `SpeakerCorrection` use it without knowing the provider.
protocol CloudChatClient: Sendable {
    var model: CloudModel { get }

    /// Stream the reply to `prompt` with the given system instructions.
    /// Cancelling the consuming loop cancels the request. `reasoningEffort`
    /// overrides the model's setting for this request.
    func stream(prompt: String,
                instructions: String,
                maxCompletionTokens: Int,
                reasoningEffort: ReasoningEffort?) -> AsyncThrowingStream<String, Error>
}

extension CloudChatClient {
    func stream(prompt: String,
                instructions: String,
                maxCompletionTokens: Int) -> AsyncThrowingStream<String, Error> {
        stream(prompt: prompt, instructions: instructions,
               maxCompletionTokens: maxCompletionTokens, reasoningEffort: nil)
    }

    /// Send one tiny request to check the key, model and endpoint, with the
    /// model's real reasoning effort. Returns the model reply.
    func test() async throws -> String {
        var reply = ""
        for try await chunk in stream(prompt: "Reply with the single word OK.",
                                      instructions: "You are a connectivity check.",
                                      maxCompletionTokens: 2_000) {
            reply += chunk
        }
        return reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum CloudClients {
    /// The client for `model`, or the error explaining why it can't be used.
    static func make(model: CloudModel, apiKey: String) throws -> any CloudChatClient {
        switch model.provider {
        case .azure, .openai, .openrouter:
            try OpenAICompatibleClient(model: model, apiKey: apiKey)
        case .anthropic:
            try AnthropicClient(model: model, apiKey: apiKey)
        }
    }
}

enum CloudClientError: LocalizedError {
    case invalidEndpoint(model: String)
    case missingAPIKey(model: String, provider: CloudProvider)
    case modelRemoved
    case unauthorized(CloudProvider)
    case modelNotFound(CloudProvider, String)
    case rateLimited(CloudProvider)
    case server(CloudProvider, status: Int, message: String?)
    case network(CloudProvider, underlying: Error)
    case contentFiltered(CloudProvider)
    case refused(CloudProvider)
    case outputLimitReached
    case emptyResponse
    case incompleteResponse(CloudProvider)
    case badResponse(CloudProvider)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let name):
            "The Azure endpoint of \(name) is not an https URL. Fix it in Settings → Summary."
        case .missingAPIKey(let name, let provider):
            provider == .azure
                ? "No API key is stored for the Azure resource of \(name). Add it in Settings → Summary."
                : "No \(provider.displayName) API key is stored. Add it to \(name) in Settings → Summary."
        case .modelRemoved:
            "The cloud model chosen for this meeting was removed from Settings. Pick another model below the Summarize button."
        case .unauthorized(let provider):
            "\(provider.displayName) rejected the API key. Check it in Settings → Summary."
        case .modelNotFound(let provider, let name):
            provider == .azure
                ? "Azure has no deployment named \"\(name)\" on this resource. Check the deployment name in Settings → Summary."
                : "\(provider.displayName) has no model \"\(name)\". Check the model id in Settings → Summary."
        case .rateLimited(let provider):
            "\(provider.displayName) is rate-limiting this model (HTTP 429). Try again in a minute."
        case .server(let provider, let status, let message):
            "\(provider.displayName) returned HTTP \(status)" + (message.map { ": \($0)" } ?? "")
        case .network(let provider, let underlying):
            "Could not reach \(provider.displayName): \(underlying.localizedDescription)"
        case .contentFiltered(let provider):
            "\(provider.displayName)'s content filter stopped the response."
        case .refused(let provider):
            "The \(provider.displayName) model declined this request. Try another model."
        case .outputLimitReached:
            "The model hit the output limit before finishing. Try a lower reasoning effort in Settings → Summary."
        case .emptyResponse:
            "The model returned no text."
        case .incompleteResponse(let provider):
            "The \(provider.displayName) response ended before the model finished."
        case .badResponse(let provider):
            "\(provider.displayName) returned an unexpected response."
        }
    }
}

/// One parsed server-sent-events line, normalized across providers.
enum CloudStreamEvent: Equatable {
    case text(String)
    case finished(CloudFinish)
}

/// Why the model stopped, normalized across providers.
enum CloudFinish: Equatable {
    case complete
    case outputLimit
    case contentFilter
    case refusal
    /// A reason this app doesn't know; treated as complete.
    case other(String)
}

/// Shared HTTP + SSE plumbing of the cloud clients: retries before the first
/// token, status mapping, and the finish checks that keep a truncated reply
/// from being saved as complete.
enum CloudTransport {
    /// Retries for throttling and transient server errors. They only happen
    /// before the first token, so a retry never duplicates streamed text.
    /// 529 is Anthropic's "overloaded".
    static let maxRetries = 2
    static let retryableStatuses: Set<Int> = [429, 500, 502, 503, 504, 529]

    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        // Idle time between bytes: reasoning at high effort over a long
        // transcript can take minutes before the first token.
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 30 * 60
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    /// Wraps `run` in a cancellable stream.
    static func stream(_ request: URLRequest,
                       model: CloudModel,
                       parse: @escaping @Sendable (String) throws -> [CloudStreamEvent]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(request, model: model, parse: parse) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func run(_ request: URLRequest,
                    model: CloudModel,
                    parse: (String) throws -> [CloudStreamEvent],
                    onText: (String) -> Void) async throws {
        let provider = model.provider
        let label = model.shortName
        var attempt = 0
        while true {
            let bytes: URLSession.AsyncBytes
            let response: URLResponse
            do {
                (bytes, response) = try await session.bytes(for: request)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                throw CloudClientError.network(provider, underlying: error)
            }
            guard let http = response as? HTTPURLResponse else { throw CloudClientError.badResponse(provider) }

            guard http.statusCode == 200 else {
                let body = try await collect(bytes)
                Log.summary.error("cloud: \(label, privacy: .public) HTTP \(http.statusCode, privacy: .public) — \(String(data: body, encoding: .utf8) ?? "<binary>", privacy: .public)")
                if retryableStatuses.contains(http.statusCode), attempt < maxRetries {
                    attempt += 1
                    let delay = retryDelay(http, attempt: attempt)
                    Log.summary.notice("cloud: retry \(attempt, privacy: .public) in \(delay, privacy: .public)s")
                    try await Task.sleep(for: .seconds(delay))
                    continue
                }
                throw failure(status: http.statusCode, body: body, model: model)
            }

            var finish: CloudFinish?
            var producedText = false
            do {
                for try await line in bytes.lines {
                    for event in try parse(line) {
                        switch event {
                        case .text(let text):
                            producedText = true
                            onText(text)
                        case .finished(let reason):
                            finish = reason
                        }
                    }
                }
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as URLError {
                throw CloudClientError.network(provider, underlying: error)
            }
            try Task.checkCancellation()
            Log.summary.notice("cloud: \(label, privacy: .public) finished reason=\(String(describing: finish), privacy: .public)")

            switch finish {
            case .complete, .other:  break
            case .outputLimit:       throw CloudClientError.outputLimitReached
            case .contentFilter:     throw CloudClientError.contentFiltered(provider)
            case .refusal:           throw CloudClientError.refused(provider)
            case nil:                throw CloudClientError.incompleteResponse(provider)
            }
            if !producedText { throw CloudClientError.emptyResponse }
            return
        }
    }

    private static func collect(_ bytes: URLSession.AsyncBytes) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= 64 * 1024 { break }
        }
        return data
    }

    /// `Retry-After` when the server sends one (capped), exponential otherwise.
    private static func retryDelay(_ response: HTTPURLResponse, attempt: Int) -> Double {
        if let header = response.value(forHTTPHeaderField: "Retry-After"),
           let seconds = Double(header), seconds > 0 {
            return min(seconds, 30)
        }
        return pow(2, Double(attempt))
    }

    static func failure(status: Int, body: Data, model: CloudModel) -> CloudClientError {
        let detail = errorDetail(from: body)
        switch status {
        case 401, 403:
            return .unauthorized(model.provider)
        case 404 where model.provider != .azure || detail.code == "DeploymentNotFound":
            return .modelNotFound(model.provider, model.deployment)
        case 429:
            return .rateLimited(model.provider)
        default:
            return .server(model.provider, status: status, message: detail.message)
        }
    }

    /// Error code and message from the error bodies of all providers:
    /// `{"error":{"code","message"}}` (OpenAI, Azure; OpenRouter sends a
    /// numeric code) and `{"type":"error","error":{"type","message"}}`
    /// (Anthropic).
    static func errorDetail(from body: Data) -> (code: String?, message: String?) {
        struct Envelope: Decodable {
            struct Detail: Decodable {
                let code: LenientString?
                let type: String?
                let message: String?
            }
            let error: Detail?
        }
        guard let error = (try? JSONDecoder().decode(Envelope.self, from: body))?.error else {
            return (nil, nil)
        }
        return (error.code?.value ?? error.type, error.message)
    }

    /// The JSON payload of a `data:` line; nil for comments, `event:` lines,
    /// keep-alives and `[DONE]`.
    static func payload(of line: String) -> Data? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        guard payload != "[DONE]", !payload.isEmpty else { return nil }
        return Data(payload.utf8)
    }
}

/// A JSON string or number, read as a string.
struct LenientString: Decodable, Equatable {
    let value: String

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let string = try? c.decode(String.self) {
            value = string
        } else {
            value = String(try c.decode(Int.self))
        }
    }
}
