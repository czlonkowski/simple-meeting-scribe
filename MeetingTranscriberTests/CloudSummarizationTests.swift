import XCTest
@testable import MeetingTranscriber

final class SummaryModelTests: XCTestCase {

    func testLocalRawValueIsTheLegacyRepoID() {
        let model = SummaryModel.local(.qwen3_5_4b_mlx_8bit)
        XCTAssertEqual(model.rawValue, "mlx-community/Qwen3.5-4B-8bit")
        XCTAssertEqual(SummaryModel(rawValue: model.rawValue), model)
    }

    func testCloudRawValueKeepsTheAzurePrefix() {
        let id = UUID()
        let model = SummaryModel.cloud(id)
        XCTAssertEqual(model.rawValue, "azure:\(id.uuidString)")
        XCTAssertEqual(SummaryModel(rawValue: model.rawValue), model)
    }

    func testUnknownRawValuesDoNotDecode() {
        XCTAssertNil(SummaryModel(rawValue: "mlx-community/removed-model"))
        XCTAssertNil(SummaryModel(rawValue: "azure:not-a-uuid"))
        XCTAssertNil(SummaryModel(rawValue: ""))
    }

    // MARK: - Transcript JSON compatibility

    private func documentJSON(override: String?) throws -> Data {
        let doc = TranscriptDocument(
            id: "t1", title: "T", date: Date(timeIntervalSince1970: 0),
            duration: 60, language: .polish, modelShortName: "whisper",
            sourceKind: .live, speakers: [], segments: [], audioFileName: nil)
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(doc)) as! [String: Any]
        object["summaryModelOverride"] = override
        return try JSONSerialization.data(withJSONObject: object)
    }

    func testLegacyLocalOverrideStillDecodes() throws {
        let data = try documentJSON(override: "mlx-community/gemma-4-12B-it-4bit")
        let doc = try JSONDecoder().decode(TranscriptDocument.self, from: data)
        XCTAssertEqual(doc.summaryModelOverride, .local(.gemma4_12b_it_mlx_4bit))
    }

    func testRemovedLocalOverrideDecodesAsNil() throws {
        let data = try documentJSON(override: "mlx-community/bielik-removed")
        let doc = try JSONDecoder().decode(TranscriptDocument.self, from: data)
        XCTAssertNil(doc.summaryModelOverride)
    }

    func testCloudOverrideRoundTripsThroughTranscriptJSON() throws {
        let id = UUID()
        var doc = try JSONDecoder().decode(TranscriptDocument.self, from: documentJSON(override: nil))
        doc.summaryModelOverride = .cloud(id)
        let decoded = try JSONDecoder().decode(TranscriptDocument.self, from: JSONEncoder().encode(doc))
        XCTAssertEqual(decoded.summaryModelOverride, .cloud(id))
    }
}

final class CloudModelAzureTests: XCTestCase {

    func testChatCompletionsURLFromResourceEndpoint() {
        XCTAssertEqual(
            CloudModel.chatCompletionsURL(endpoint: "https://my-resource.openai.azure.com/")?.absoluteString,
            "https://my-resource.openai.azure.com/openai/v1/chat/completions")
        XCTAssertEqual(
            CloudModel.chatCompletionsURL(endpoint: "  https://Res.OpenAI.Azure.com  ")?.absoluteString,
            "https://res.openai.azure.com/openai/v1/chat/completions")
    }

    func testChatCompletionsURLFromPortalTargetURI() {
        let target = "https://res.cognitiveservices.azure.com/openai/deployments/gpt54/chat/completions?api-version=2025-01-01-preview"
        XCTAssertEqual(
            CloudModel.chatCompletionsURL(endpoint: target)?.absoluteString,
            "https://res.cognitiveservices.azure.com/openai/v1/chat/completions")
        XCTAssertEqual(
            CloudModel.chatCompletionsURL(endpoint: "https://res.openai.azure.com/openai/v1/")?.absoluteString,
            "https://res.openai.azure.com/openai/v1/chat/completions")
    }

    func testNonHTTPSEndpointsAreRejected() {
        XCTAssertNil(CloudModel.chatCompletionsURL(endpoint: "http://res.openai.azure.com/"))
        XCTAssertNil(CloudModel.chatCompletionsURL(endpoint: "res.openai.azure.com"))
        XCTAssertNil(CloudModel.chatCompletionsURL(endpoint: ""))
        XCTAssertNil(CloudModel.resourceKey(endpoint: "http://res.openai.azure.com/"))
    }

    func testResourceKeyIdentifiesTheResourceNotThePath() {
        let a = CloudModel.resourceKey(endpoint: "https://res.openai.azure.com/")
        let b = CloudModel.resourceKey(endpoint: "https://RES.openai.azure.com/openai/deployments/x/chat/completions")
        XCTAssertEqual(a, "https://res.openai.azure.com")
        XCTAssertEqual(a, b)
        XCTAssertEqual(CloudModel.resourceKey(endpoint: "https://gw.example.com:8443/x"),
                       "https://gw.example.com:8443")
    }

    func testDisplayNameFallsBackToDeployment() {
        var d = CloudModel(endpoint: "https://res.openai.azure.com/", deployment: "gpt6astra")
        XCTAssertEqual(d.displayName, "gpt6astra")
        d.name = "GPT-6 Astra"
        XCTAssertEqual(d.displayName, "GPT-6 Astra")
        XCTAssertEqual(d.shortName, "azure/gpt6astra")
    }
}

final class OpenAICompatibleClientTests: XCTestCase {

    private func body(effort: ReasoningEffort) throws -> [String: Any] {
        let d = CloudModel(endpoint: "https://res.openai.azure.com/", deployment: "gpt6astra",
                                reasoningEffort: effort)
        let data = try OpenAICompatibleClient.requestBody(model: d, prompt: "P", instructions: "S",
                                                     maxCompletionTokens: 16_000)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    func testRequestBodyUsesDeploymentAndCompletionCapWithoutTemperature() throws {
        let json = try body(effort: .none)
        XCTAssertEqual(json["model"] as? String, "gpt6astra")
        XCTAssertEqual(json["stream"] as? Bool, true)
        XCTAssertEqual(json["max_completion_tokens"] as? Int, 16_000)
        XCTAssertEqual(json["reasoning_effort"] as? String, "none")
        XCTAssertNil(json["temperature"])
        XCTAssertNil(json["max_tokens"])
        let messages = json["messages"] as? [[String: String]]
        XCTAssertEqual(messages?.map { $0["role"] }, ["system", "user"])
        XCTAssertEqual(messages?.map { $0["content"] }, ["S", "P"])
    }

    func testModelDefaultEffortOmitsTheField() throws {
        XCTAssertNil(try body(effort: .modelDefault)["reasoning_effort"])
        XCTAssertEqual(try body(effort: .high)["reasoning_effort"] as? String, "high")
    }

    func testInitRejectsBadEndpointAndMissingKey() {
        let bad = CloudModel(endpoint: "http://res", deployment: "x")
        XCTAssertThrowsError(try OpenAICompatibleClient(model: bad, apiKey: "k"))
        let good = CloudModel(endpoint: "https://res.openai.azure.com", deployment: "x")
        XCTAssertThrowsError(try OpenAICompatibleClient(model: good, apiKey: ""))
        XCTAssertNoThrow(try OpenAICompatibleClient(model: good, apiKey: "k"))
    }

    // MARK: - SSE lines as Azure sends them (captured 2026-09-18)

    func testMetadataChunksProduceNoEvents() throws {
        let promptFilter = #"data: {"choices":[],"created":0,"id":"","model":"","object":"","prompt_filter_results":[{"prompt_index":0,"content_filter_results":{"hate":{"filtered":false,"severity":"safe"}}}]}"#
        XCTAssertEqual(try OpenAICompatibleClient.parse(line: promptFilter), [])
        let roleOnly = #"data: {"choices":[{"content_filter_results":{},"delta":{"content":"","refusal":null,"role":"assistant"},"finish_reason":null,"index":0,"logprobs":null}],"object":"chat.completion.chunk","usage":null}"#
        XCTAssertEqual(try OpenAICompatibleClient.parse(line: roleOnly), [])
        let usage = #"data: {"choices":[],"id":"x","object":"chat.completion.chunk","usage":{"completion_tokens":9,"completion_tokens_details":{"reasoning_tokens":0}}}"#
        XCTAssertEqual(try OpenAICompatibleClient.parse(line: usage), [])
        XCTAssertEqual(try OpenAICompatibleClient.parse(line: "data: [DONE]"), [])
        XCTAssertEqual(try OpenAICompatibleClient.parse(line: ": keep-alive"), [])
    }

    func testDeltaWithBenignFilterAnnotationYieldsText() throws {
        let line = #"data: {"choices":[{"content_filter_result":{"error":{"code":"content_filter_error","message":"The contents are not filtered"}},"content_filter_results":{},"delta":{"content":" Budget"},"finish_reason":null,"index":0,"logprobs":null}],"object":"chat.completion.chunk","usage":null}"#
        XCTAssertEqual(try OpenAICompatibleClient.parse(line: line), [.text(" Budget")])
    }

    func testFinishReasonIsReported() throws {
        let line = #"data: {"choices":[{"content_filter_results":{},"delta":{},"finish_reason":"length","index":0,"logprobs":null}],"object":"chat.completion.chunk"}"#
        XCTAssertEqual(try OpenAICompatibleClient.parse(line: line), [.finished(.outputLimit)])
    }

    func testErrorObjectAndGarbageThrow() {
        XCTAssertThrowsError(try OpenAICompatibleClient.parse(line: #"data: {"error":{"message":"Server overloaded"}}"#))
        XCTAssertThrowsError(try OpenAICompatibleClient.parse(line: "data: {not json"))
    }
}

/// Opt-in round trip against a real Azure OpenAI deployment. Skipped unless
/// the variables are set (xcodebuild forwards `TEST_RUNNER_`-prefixed ones):
///
///     TEST_RUNNER_AZURE_OPENAI_ENDPOINT=https://<resource>.openai.azure.com/ \
///     TEST_RUNNER_AZURE_OPENAI_KEY=… TEST_RUNNER_AZURE_OPENAI_DEPLOYMENT=gpt6astra \
///       xcodebuild … test -only-testing:MeetingTranscriberTests/OpenAICompatibleClientLiveTests
final class OpenAICompatibleClientLiveTests: XCTestCase {

    private func client(effort: ReasoningEffort) throws -> OpenAICompatibleClient {
        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["AZURE_OPENAI_ENDPOINT"], !endpoint.isEmpty,
              let key = env["AZURE_OPENAI_KEY"], !key.isEmpty,
              let deployment = env["AZURE_OPENAI_DEPLOYMENT"], !deployment.isEmpty else {
            throw XCTSkip("Set AZURE_OPENAI_ENDPOINT, AZURE_OPENAI_KEY and AZURE_OPENAI_DEPLOYMENT to run live Azure OpenAI tests")
        }
        return try OpenAICompatibleClient(
            model: CloudModel(endpoint: endpoint, deployment: deployment, reasoningEffort: effort),
            apiKey: key)
    }

    func testStreamsAPolishTitleWithReasoningOff() async throws {
        var text = ""
        for try await chunk in try client(effort: .none).stream(
            prompt: "Napisz tytuł (maks. 6 słów) dla spotkania o cięciach budżetu na Q3 i wstrzymaniu rekrutacji.",
            instructions: "Odpowiadasz wyłącznie tytułem.",
            maxCompletionTokens: SummaryPass.title.cloudMaxCompletionTokens) {
            text += chunk
        }
        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func testTinyCapWithDefaultReasoningReportsTheLimit() async throws {
        let stream = try client(effort: .modelDefault).stream(
            prompt: "Explain why the sky is blue in detail.", instructions: "Be thorough.",
            maxCompletionTokens: 16)
        do {
            for try await _ in stream {}
            XCTFail("Expected the output limit to be reported")
        } catch let error as CloudClientError {
            guard case .outputLimitReached = error else { return XCTFail("Unexpected \(error)") }
        }
    }

    func testWrongKeyIsUnauthorized() async throws {
        let real = try client(effort: .none)
        let bad = try OpenAICompatibleClient(model: real.model, apiKey: "not-a-key")
        do {
            _ = try await bad.test()
            XCTFail("Expected unauthorized")
        } catch let error as CloudClientError {
            guard case .unauthorized = error else { return XCTFail("Unexpected \(error)") }
        }
    }
}

// MARK: - Providers

final class CloudModelProviderTests: XCTestCase {

    /// An entry saved before providers existed (no `provider` field).
    private let legacyJSON = #"[{"id":"5D4F1A2B-0000-4000-8000-000000000001","name":"Astra","endpoint":"https://res.openai.azure.com/","deployment":"gpt6astra","reasoningEffort":"none"}]"#

    func testLegacyEntryDecodesAsAzure() {
        let models = SummaryStore.decodeCloudModels(Data(legacyJSON.utf8))
        XCTAssertEqual(models.count, 1)
        XCTAssertEqual(models[0].provider, .azure)
        XCTAssertEqual(models[0].deployment, "gpt6astra")
        XCTAssertEqual(models[0].reasoningEffort, .none)
        XCTAssertEqual(models[0].shortName, "azure/gpt6astra")
        XCTAssertEqual(models[0].keyAccount, "azure-openai-key:https://res.openai.azure.com")
    }

    func testUnknownProviderSkipsOnlyThatEntry() {
        let json = #"[{"id":"5D4F1A2B-0000-4000-8000-000000000001","provider":"gemini","deployment":"x"},{"id":"5D4F1A2B-0000-4000-8000-000000000002","provider":"openai","deployment":"gpt-5.4"}]"#
        let models = SummaryStore.decodeCloudModels(Data(json.utf8))
        XCTAssertEqual(models.map(\.deployment), ["gpt-5.4"])
    }

    func testRoundTripKeepsProvider() throws {
        let model = CloudModel(provider: .anthropic, deployment: "claude-sonnet-5-5")
        let data = try JSONEncoder().encode([model])
        XCTAssertEqual(SummaryStore.decodeCloudModels(data), [model])
    }

    func testCloudPrefixIsAcceptedButAzurePrefixIsWritten() {
        let id = UUID()
        XCTAssertEqual(SummaryModel(rawValue: "cloud:\(id.uuidString)"), .cloud(id))
        XCTAssertEqual(SummaryModel.cloud(id).rawValue, "azure:\(id.uuidString)")
    }

    func testProvidersUseFixedURLsAndSharedKeys() {
        let openai = CloudModel(provider: .openai, endpoint: "https://evil.example.com", deployment: "gpt-5.4")
        XCTAssertEqual(openai.chatURL?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(openai.keyAccount, "openai-api-key")
        XCTAssertEqual(openai.shortName, "openai/gpt-5.4")
        let claude = CloudModel(provider: .anthropic, deployment: "claude-opus-5-5")
        XCTAssertEqual(claude.chatURL?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(claude.keyAccount, "anthropic-api-key")
        let router = CloudModel(provider: .openrouter, deployment: "anthropic/claude-sonnet-5.5")
        XCTAssertEqual(router.chatURL?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(router.keyAccount, "openrouter-api-key")
        XCTAssertEqual(router.shortName, "openrouter/anthropic/claude-sonnet-5.5")
    }

    func testNewModelsStartWithTheFastestSupportedEffort() {
        XCTAssertEqual(CloudModel(provider: .openai).reasoningEffort, .none)
        XCTAssertEqual(CloudModel(provider: .anthropic).reasoningEffort, .low)
        XCTAssertFalse(CloudProvider.anthropic.supportedEfforts.contains(.none))
    }

    func testFactoryPicksTheClientByProvider() throws {
        XCTAssertTrue(try CloudClients.make(model: CloudModel(provider: .anthropic, deployment: "m"), apiKey: "k") is AnthropicClient)
        XCTAssertTrue(try CloudClients.make(model: CloudModel(provider: .openrouter, deployment: "m"), apiKey: "k") is OpenAICompatibleClient)
        XCTAssertThrowsError(try CloudClients.make(model: CloudModel(provider: .openai, deployment: "m"), apiKey: ""))
    }

    func testErrorDetailReadsEveryProviderShape() {
        let anthropic = #"{"type":"error","error":{"type":"not_found_error","message":"model: x"}}"#
        XCTAssertEqual(CloudTransport.errorDetail(from: Data(anthropic.utf8)).code, "not_found_error")
        let openrouter = #"{"error":{"code":401,"message":"No auth credentials found"}}"#
        let detail = CloudTransport.errorDetail(from: Data(openrouter.utf8))
        XCTAssertEqual(detail.code, "401")
        XCTAssertEqual(detail.message, "No auth credentials found")
    }

    func testNotFoundMapsToModelNotFoundOutsideAzure() {
        let model = CloudModel(provider: .openai, deployment: "gpt-9")
        guard case .modelNotFound(.openai, "gpt-9") = CloudTransport.failure(status: 404, body: Data(), model: model) else {
            return XCTFail("Expected modelNotFound")
        }
    }
}

final class OpenRouterRequestTests: XCTestCase {

    private func body(effort: ReasoningEffort) throws -> [String: Any] {
        let model = CloudModel(provider: .openrouter, deployment: "openai/gpt-5.4", reasoningEffort: effort)
        let data = try OpenAICompatibleClient.requestBody(model: model, prompt: "P", instructions: "S",
                                                          maxCompletionTokens: 16_000)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    func testReasoningObjectAndPrivacyRouting() throws {
        let json = try body(effort: .low)
        XCTAssertEqual(json["model"] as? String, "openai/gpt-5.4")
        XCTAssertEqual(json["max_completion_tokens"] as? Int, 16_000)
        XCTAssertNil(json["reasoning_effort"])
        let reasoning = json["reasoning"] as? [String: Any]
        XCTAssertEqual(reasoning?["effort"] as? String, "low")
        XCTAssertEqual(reasoning?["exclude"] as? Bool, true)
        XCTAssertEqual((json["provider"] as? [String: Any])?["data_collection"] as? String, "deny")
    }

    func testModelDefaultOmitsReasoning() throws {
        XCTAssertNil(try body(effort: .modelDefault)["reasoning"])
    }

    func testMidStreamErrorThrows() {
        let line = #"data: {"id":"gen-1","object":"chat.completion.chunk","error":{"code":502,"message":"Upstream failed"},"choices":[{"index":0,"delta":{"content":""},"finish_reason":"error"}]}"#
        XCTAssertThrowsError(try OpenAICompatibleClient.parse(line: line, provider: .openrouter)) { error in
            guard case CloudClientError.server(.openrouter, 502, "Upstream failed") = error else {
                return XCTFail("Unexpected \(error)")
            }
        }
    }

    func testProcessingCommentIsIgnored() throws {
        XCTAssertEqual(try OpenAICompatibleClient.parse(line: ": OPENROUTER PROCESSING", provider: .openrouter), [])
    }
}

final class AnthropicClientTests: XCTestCase {

    private func body(effort: ReasoningEffort, override: ReasoningEffort? = nil) throws -> [String: Any] {
        let model = CloudModel(provider: .anthropic, deployment: "claude-sonnet-5-5", reasoningEffort: effort)
        let data = try AnthropicClient.requestBody(model: model, prompt: "P", instructions: "S",
                                                   maxCompletionTokens: 16_000, reasoningEffort: override)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    func testRequestBodyShape() throws {
        let json = try body(effort: .medium)
        XCTAssertEqual(json["model"] as? String, "claude-sonnet-5-5")
        XCTAssertEqual(json["max_tokens"] as? Int, 16_000)
        XCTAssertEqual(json["system"] as? String, "S")
        XCTAssertEqual(json["stream"] as? Bool, true)
        XCTAssertEqual((json["output_config"] as? [String: Any])?["effort"] as? String, "medium")
        let messages = json["messages"] as? [[String: String]]
        XCTAssertEqual(messages?.map { $0["role"] }, ["user"])
        XCTAssertEqual(messages?.map { $0["content"] }, ["P"])
        XCTAssertNil(json["temperature"])
        XCTAssertNil(json["thinking"])
    }

    func testEffortMapping() throws {
        XCTAssertNil(try body(effort: .modelDefault)["output_config"])
        // Thinking can't be turned off on current Claude models.
        XCTAssertEqual((try body(effort: .none)["output_config"] as? [String: Any])?["effort"] as? String, "low")
        XCTAssertEqual((try body(effort: .low, override: .high)["output_config"] as? [String: Any])?["effort"] as? String, "high")
    }

    func testTextDeltasAndThinkingDeltas() throws {
        XCTAssertEqual(try AnthropicClient.parse(line: "event: content_block_delta"), [])
        let text = #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hello"}}"#
        XCTAssertEqual(try AnthropicClient.parse(line: text), [.text("Hello")])
        let thinking = #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}"#
        XCTAssertEqual(try AnthropicClient.parse(line: thinking), [])
        XCTAssertEqual(try AnthropicClient.parse(line: #"data: {"type":"ping"}"#), [])
        XCTAssertEqual(try AnthropicClient.parse(line: #"data: {"type":"message_stop"}"#), [])
    }

    func testStopReasons() throws {
        func stop(_ reason: String) throws -> [CloudStreamEvent] {
            try AnthropicClient.parse(line: #"data: {"type":"message_delta","delta":{"stop_reason":"\#(reason)"},"usage":{"output_tokens":12}}"#)
        }
        XCTAssertEqual(try stop("end_turn"), [.finished(.complete)])
        XCTAssertEqual(try stop("max_tokens"), [.finished(.outputLimit)])
        XCTAssertEqual(try stop("refusal"), [.finished(.refusal)])
    }

    func testErrorEventThrows() {
        let line = #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#
        XCTAssertThrowsError(try AnthropicClient.parse(line: line))
        XCTAssertThrowsError(try AnthropicClient.parse(line: "data: {not json"))
    }
}
