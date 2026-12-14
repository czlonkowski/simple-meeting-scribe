import Foundation
import Observation
import SwiftUI
import AppKit
import AVFoundation

private let recordScreenKey = "recordScreenByDefault"
private let inputDeviceUIDKey = "preferredInputDeviceUID"
private let autoRecordCallsKey = "autoRecordCalls"
private let callLanguageKey = "callLanguage"
private let autoStopCallsKey = "autoStopCalls"
private let promptOnMeetingEndKey = "promptOnMeetingEnd"
private let defaultEngineKey = "defaultTranscriptionModel"
private let defaultLanguageKey = "defaultLanguage"
private let setupCompletedKey = "setupCompleted"

@MainActor
@Observable
final class AppState {
    static weak var shared: AppState?

    init() {
        Self.shared = self
        refreshInputDevices()
        deviceListObserver = AudioRecorder.observeDeviceListChanges { [weak self] in
            self?.refreshInputDevices()
        }
    }

    private var deviceListObserver: AnyObject?

    // MARK: – Settings
    /// Engine for the next recording. Each launch starts on the saved default
    /// (setup assistant or Settings); the Record card changes it for the
    /// session only. With no saved default, a cloud engine is used only when
    /// its key is set.
    var selectedModel: WhisperModel = SetupDefaults.initialEngine(
        stored: UserDefaults.standard.string(forKey: defaultEngineKey).flatMap(WhisperModel.init(rawValue:)),
        hasMAIKey: AppState.hasMAICredentials(),
        hasScribeKey: ScribeStore.loadAPIKey() != nil
    )
    /// Language for the next recording; each launch starts on the saved default.
    var defaultLanguage: TranscriptionLanguage =
        UserDefaults.standard.string(forKey: defaultLanguageKey).flatMap(TranscriptionLanguage.init(rawValue:)) ?? .english

    /// Saves the engine new launches start on, and uses it now.
    func setDefaultEngine(_ model: WhisperModel) {
        selectedModel = model
        UserDefaults.standard.set(model.rawValue, forKey: defaultEngineKey)
    }

    /// Saves the language new launches start on, and uses it now.
    func setDefaultLanguage(_ language: TranscriptionLanguage) {
        defaultLanguage = language
        UserDefaults.standard.set(language.rawValue, forKey: defaultLanguageKey)
    }

    static func hasMAICredentials() -> Bool {
        AzureSpeechStore.loadAPIKey() != nil
            && MAITranscribeEngine.transcribeURL(endpoint: AzureSpeechStore.loadEndpoint()) != nil
    }

    /// Shows the setup assistant over the main window.
    var isSetupPresented = false

    func completeSetup() {
        UserDefaults.standard.set(true, forKey: setupCompletedKey)
        isSetupPresented = false
    }
    var captureSystemAudio: Bool = true

    /// Record the meeting's browser window as screen video. Persisted across
    /// launches (unlike `captureSystemAudio`, which intentionally resets).
    var recordScreen: Bool = UserDefaults.standard.object(forKey: recordScreenKey) as? Bool ?? false

    func setRecordScreen(_ value: Bool) {
        recordScreen = value
        UserDefaults.standard.set(value, forKey: recordScreenKey)
    }

    /// Start recording on its own when a native call (WhatsApp, iPhone via
    /// Continuity, …) is detected, instead of only proposing it. Calls are
    /// answered fast and the proposal sheet is easy to miss.
    var autoRecordCalls: Bool = UserDefaults.standard.object(forKey: autoRecordCallsKey) as? Bool ?? true

    func setAutoRecordCalls(_ value: Bool) {
        autoRecordCalls = value
        UserDefaults.standard.set(value, forKey: autoRecordCallsKey)
    }

    /// Stop a call recording on its own when the call app hangs up.
    var autoStopCalls: Bool = UserDefaults.standard.object(forKey: autoStopCallsKey) as? Bool ?? true

    func setAutoStopCalls(_ value: Bool) {
        autoStopCalls = value
        UserDefaults.standard.set(value, forKey: autoStopCallsKey)
    }

    /// Ask with a notification whether to stop when a meeting looks over
    /// (the meeting app left the mic, or 3 minutes of silence).
    var promptOnMeetingEnd: Bool = UserDefaults.standard.object(forKey: promptOnMeetingEndKey) as? Bool ?? true

    func setPromptOnMeetingEnd(_ value: Bool) {
        promptOnMeetingEnd = value
        UserDefaults.standard.set(value, forKey: promptOnMeetingEndKey)
    }

    /// Transcription language for auto-recorded calls; switchable mid-recording.
    var callLanguage: TranscriptionLanguage =
        UserDefaults.standard.string(forKey: callLanguageKey).flatMap(TranscriptionLanguage.init(rawValue:)) ?? .polish

    func setCallLanguage(_ value: TranscriptionLanguage) {
        callLanguage = value
        UserDefaults.standard.set(value.rawValue, forKey: callLanguageKey)
    }

    /// Preferred microphone from Settings; nil follows the system default.
    /// Used whenever the device is connected. Persisted by UID so the choice
    /// survives reboots and re-plugging.
    var preferredInputDeviceUID: String? =
        UserDefaults.standard.string(forKey: inputDeviceUIDKey)
        // Key used by the first mic-picker build (2026-09-10); read it once
        // so an already-chosen mic carries over.
        ?? UserDefaults.standard.string(forKey: "selectedInputDeviceUID")

    func setPreferredInputDeviceUID(_ uid: String?) {
        preferredInputDeviceUID = uid
        UserDefaults.standard.set(uid, forKey: inputDeviceUIDKey)
    }

    /// One-off mic chosen on the record card. Lives only for this app run so
    /// a single swap never rewrites the Settings default.
    var sessionInputDeviceUID: String? = nil

    /// The mic the next recording will open (before the "is it connected"
    /// fallback inside AudioRecorder).
    var effectiveInputDeviceUID: String? {
        InputDeviceSelection.effectiveUID(sessionOverride: sessionInputDeviceUID,
                                          preferred: preferredInputDeviceUID)
    }

    /// Attached input devices for the mic picker. Refreshed by
    /// `refreshInputDevices()` and by the CoreAudio device-list listener.
    var availableInputDevices: [InputDevice] = []

    func refreshInputDevices() {
        availableInputDevices = AudioRecorder.availableInputDevices()
    }

    /// ElevenLabs API key for Scribe v2 (persisted in the macOS Keychain).
    var elevenLabsAPIKey: String = ScribeStore.loadAPIKey() ?? ""

    func setElevenLabsAPIKey(_ value: String) {
        elevenLabsAPIKey = value.trimmingCharacters(in: .whitespacesAndNewlines)
        ScribeStore.saveAPIKey(elevenLabsAPIKey)
    }

    /// Azure Speech key for MAI-Transcribe-2 (persisted in the macOS Keychain).
    var azureSpeechKey: String = AzureSpeechStore.loadAPIKey() ?? ""

    func setAzureSpeechKey(_ value: String) {
        azureSpeechKey = value.trimmingCharacters(in: .whitespacesAndNewlines)
        AzureSpeechStore.saveAPIKey(azureSpeechKey)
    }

    // MARK: – n8n webhook

    /// Webhook URL and auth header for "Send to n8n". Kept untrimmed while the
    /// user types (so "Bearer " keeps its space); trimmed when saved and sent.
    var webhookURL: String = WebhookStore.loadURL()
    var webhookHeaderName: String = WebhookStore.loadHeaderName()
    var webhookHeaderValue: String = WebhookStore.loadHeaderValue()
    /// Transcripts with a send in flight, to disable the button.
    var webhookSendingIDs: Set<String> = []

    var webhookConfig: WebhookConfig {
        WebhookConfig(url: webhookURL, headerName: webhookHeaderName, headerValue: webhookHeaderValue)
    }

    func setWebhookURL(_ value: String) {
        webhookURL = value
        WebhookStore.saveURL(value)
    }

    func setWebhookHeaderName(_ value: String) {
        webhookHeaderName = value
        WebhookStore.saveHeaderName(value)
    }

    func setWebhookHeaderValue(_ value: String) {
        webhookHeaderValue = value
        WebhookStore.saveHeaderValue(value)
    }

    /// POST one transcript. On 2xx, records when and what was sent.
    func sendToWebhook(documentID: String) async {
        guard !webhookSendingIDs.contains(documentID),
              var doc = transcripts.first(where: { $0.id == documentID }) else { return }
        webhookSendingIDs.insert(documentID)
        defer { webhookSendingIDs.remove(documentID) }

        // iPhone call: add the other side's number from the call history,
        // so n8n can find the person. Retried on every send until found.
        if doc.phoneCall == nil, PhoneCallLookup.isPhoneCall(doc) {
            let snapshot = doc
            let call = await Task.detached { PhoneCallLookup.lookup(for: snapshot) }.value
            if let call, let idx = transcripts.firstIndex(where: { $0.id == documentID }) {
                transcripts[idx].phoneCall = call
                try? TranscriptStore.shared.save(transcripts[idx], audioSource: nil)
                doc = transcripts[idx]
            }
        }

        let envelope = WebhookEnvelope.exported(doc)
        do {
            try await WebhookClient.send(envelope, config: webhookConfig)
        } catch is CancellationError {
            return
        } catch {
            lastError = error.localizedDescription
            return
        }
        guard let idx = transcripts.firstIndex(where: { $0.id == documentID }) else { return }
        transcripts[idx].webhookSentAt = envelope.sentAt
        transcripts[idx].webhookContentHash = envelope.transcript?.contentHash
        try? TranscriptStore.shared.save(transcripts[idx], audioSource: nil)
    }

    // MARK: – Automatic follow-ups (summary, webhook)

    /// Summarize each new transcript with the language's default model.
    var autoSummarize: Bool = SummaryStore.loadAutoSummarize()
    /// Send each new transcript to the webhook once it's ready.
    var autoSendToWebhook: Bool = WebhookStore.loadAutoSend()

    func setAutoSummarize(_ value: Bool) {
        autoSummarize = value
        SummaryStore.saveAutoSummarize(value)
    }

    func setAutoSendToWebhook(_ value: Bool) {
        autoSendToWebhook = value
        WebhookStore.saveAutoSend(value)
    }

    private var autoFollowUpQueue: [String] = []
    private var autoFollowUpTask: Task<Void, Never>?

    /// Queue the automatic summary and webhook send for a freshly saved
    /// transcript. Runs one transcript at a time, summary before send, so
    /// n8n gets the version with the summary.
    private func enqueueAutoFollowUp(for documentID: String) {
        guard autoSummarize || autoSendToWebhook else { return }
        guard !autoFollowUpQueue.contains(documentID) else { return }
        autoFollowUpQueue.append(documentID)
        guard autoFollowUpTask == nil else { return }
        autoFollowUpTask = Task { [weak self] in
            while let self, !self.autoFollowUpQueue.isEmpty {
                let id = self.autoFollowUpQueue.removeFirst()
                await self.runAutoFollowUp(for: id)
            }
            self?.autoFollowUpTask = nil
        }
    }

    private func runAutoFollowUp(for documentID: String) async {
        if autoSummarize {
            await waitForSummarizerIdle()
            if let doc = transcripts.first(where: { $0.id == documentID }),
               doc.summary == nil, !doc.segments.isEmpty,
               canAutoSummarize(doc) {
                Log.summary.notice("auto-summary: \(documentID, privacy: .public)")
                summarize(transcriptID: documentID, isAutomatic: true)
                await waitForSummarizerIdle()
            }
        }
        if autoSendToWebhook, webhookConfig.isConfigured,
           transcripts.contains(where: { $0.id == documentID }) {
            await sendToWebhook(documentID: documentID)
        }
    }

    /// A summary that would start a multi-GB model download is left to the
    /// user; cloud models and downloaded local ones run unattended.
    private func canAutoSummarize(_ doc: TranscriptDocument) -> Bool {
        let model = doc.summaryModelOverride ?? defaultSummaryModel(for: doc.language)
        if case .local(let local) = model, !downloadedModelIDs.contains(local.repoID) {
            Log.summary.notice("auto-summary skipped: \(local.shortName, privacy: .public) is not downloaded")
            return false
        }
        return true
    }

    /// `summarizeTask` is cleared by a separate main-actor task after the run
    /// ends, so poll instead of awaiting it in a tight loop.
    private func waitForSummarizerIdle() async {
        while summarizeTask != nil {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    // MARK: – Meeting lookup (calendar context before summarizing)

    var meetingLookupEnabled: Bool = WebhookStore.loadLookupEnabled()
    var meetingLookupURL: String = WebhookStore.loadLookupURL()

    func setMeetingLookupEnabled(_ value: Bool) {
        meetingLookupEnabled = value
        WebhookStore.saveLookupEnabled(value)
    }

    func setMeetingLookupURL(_ value: String) {
        meetingLookupURL = value
        WebhookStore.saveLookupURL(value)
    }

    /// Lookup endpoint with the export webhook's auth header.
    var meetingLookupWebhookConfig: WebhookConfig {
        WebhookConfig(url: meetingLookupURL, headerName: webhookHeaderName, headerValue: webhookHeaderValue)
    }

    /// Config for a summarize run, or nil to skip the lookup. Automatic runs
    /// only retry failed lookups; a manual run always asks again.
    private func meetingLookupConfig(for doc: TranscriptDocument, isAutomatic: Bool) -> WebhookConfig? {
        let config = meetingLookupWebhookConfig
        guard meetingLookupEnabled, config.isConfigured else { return nil }
        if isAutomatic, let status = doc.calendarLookup?.status, status != .failed { return nil }
        return config
    }

    /// POST a `ping` event so the user can check URL and auth from Settings.
    func sendWebhookTest() async throws {
        try await WebhookClient.send(.ping(), config: webhookConfig)
    }

    /// Azure Speech resource endpoint for MAI-Transcribe-2 (UserDefaults).
    var azureSpeechEndpoint: String = AzureSpeechStore.loadEndpoint()

    func setAzureSpeechEndpoint(_ value: String) {
        azureSpeechEndpoint = value.trimmingCharacters(in: .whitespacesAndNewlines)
        AzureSpeechStore.saveEndpoint(azureSpeechEndpoint)
    }

    // MARK: – Dictionary (persisted via DictionaryStore)
    var languagePrimes: [String: String] = DictionaryStore.loadPrimes()
    var wordReplacements: [WordReplacement] = DictionaryStore.loadReplacements()

    func setPrime(_ text: String, for language: TranscriptionLanguage) {
        languagePrimes[language.rawValue] = text
        DictionaryStore.savePrimes(languagePrimes)
    }

    func addReplacement(_ entry: WordReplacement) {
        wordReplacements.append(entry)
        DictionaryStore.saveReplacements(wordReplacements)
    }

    func updateReplacement(_ entry: WordReplacement) {
        guard let idx = wordReplacements.firstIndex(where: { $0.id == entry.id }) else { return }
        wordReplacements[idx] = entry
        DictionaryStore.saveReplacements(wordReplacements)
    }

    func removeReplacements(withIDs ids: Set<UUID>) {
        wordReplacements.removeAll { ids.contains($0.id) }
        DictionaryStore.saveReplacements(wordReplacements)
    }

    // MARK: – Summary glossary (persisted via DictionaryStore)
    var glossaryTerms: [GlossaryTerm] = DictionaryStore.loadGlossary()

    func addGlossaryTerm(_ entry: GlossaryTerm) {
        glossaryTerms.append(entry)
        DictionaryStore.saveGlossary(glossaryTerms)
    }

    func updateGlossaryTerm(_ entry: GlossaryTerm) {
        guard let idx = glossaryTerms.firstIndex(where: { $0.id == entry.id }) else { return }
        glossaryTerms[idx] = entry
        DictionaryStore.saveGlossary(glossaryTerms)
    }

    func removeGlossaryTerms(withIDs ids: Set<UUID>) {
        glossaryTerms.removeAll { ids.contains($0.id) }
        DictionaryStore.saveGlossary(glossaryTerms)
    }

    // MARK: – Summarization settings (persisted via SummaryStore)
    var defaultModelEnglish: SummaryModel  = SummaryStore.loadDefaultModel(for: .english)
    var defaultModelPolish:  SummaryModel  = SummaryStore.loadDefaultModel(for: .polish)
    var cloudModels: [CloudModel]          = SummaryStore.loadCloudModels()
    var systemPromptEnglish: String        = SummaryStore.loadSystemPrompt(for: .english)
    var systemPromptPolish:  String        = SummaryStore.loadSystemPrompt(for: .polish)
    var downloadedModelIDs:  Set<String>   = SummaryStore.loadDownloadedIDs()

    /// User's display name. When non-empty, the `summarize` identification
    /// phase replaces the mic-stem placeholder `"You"` with this value on every
    /// run. The LLM does not need to infer it.
    var userDisplayName: String = SummaryStore.loadUserDisplayName()

    func setUserDisplayName(_ value: String) {
        userDisplayName = value.trimmingCharacters(in: .whitespacesAndNewlines)
        SummaryStore.saveUserDisplayName(userDisplayName)
    }

    func setDefaultModel(_ model: SummaryModel, for language: TranscriptionLanguage) {
        switch language {
        case .english: defaultModelEnglish = model
        case .polish:  defaultModelPolish = model
        }
        SummaryStore.saveDefaultModel(model, for: language)
    }

    func defaultSummaryModel(for language: TranscriptionLanguage) -> SummaryModel {
        language == .polish ? defaultModelPolish : defaultModelEnglish
    }

    /// Menu and picker label of a summary model.
    func displayName(for model: SummaryModel) -> String {
        switch model {
        case .local(let local): local.displayName
        case .cloud(let id):    cloudModel(id: id).map { "\($0.displayName) (\($0.provider.displayName))" } ?? "Removed cloud model"
        }
    }

    /// Compact label for the per-meeting model chip.
    func shortName(for model: SummaryModel) -> String {
        switch model {
        case .local(let local): local.shortName
        case .cloud(let id):    cloudModel(id: id)?.displayName ?? "Removed cloud model"
        }
    }

    /// Per-meeting summary model override. Pass `nil` to clear and fall back to
    /// the language default from Settings.
    func setSummaryModelOverride(_ model: SummaryModel?, for transcriptID: String) {
        guard let idx = transcripts.firstIndex(where: { $0.id == transcriptID }) else { return }
        var updated = transcripts[idx]
        updated.summaryModelOverride = model
        transcripts[idx] = updated
        try? TranscriptStore.shared.save(updated, audioSource: nil)
    }

    func setSystemPrompt(_ text: String, for language: TranscriptionLanguage) {
        switch language {
        case .english: systemPromptEnglish = text
        case .polish:  systemPromptPolish = text
        }
        SummaryStore.saveSystemPrompt(text, for: language)
    }

    // MARK: – Cloud models (persisted via SummaryStore + Keychain)

    func cloudModel(id: UUID) -> CloudModel? {
        cloudModels.first { $0.id == id }
    }

    /// Whether a key is stored for the account `model` would use: its Azure
    /// resource, or its provider.
    func hasAPIKey(for model: CloudModel) -> Bool {
        guard let account = model.keyAccount else { return false }
        return CloudAPIKeyStore.loadAPIKey(account: account) != nil
    }

    /// Add or update a cloud model. A non-empty `apiKey` becomes the key of
    /// the model's account (Azure resource or provider), shared by every
    /// model on it; an empty one keeps the stored key.
    func saveCloudModel(_ model: CloudModel, apiKey: String) {
        var cleaned = model
        cleaned.name = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.endpoint = model.provider.usesCustomEndpoint
            ? model.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        cleaned.deployment = model.deployment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.provider.supportedEfforts.contains(cleaned.reasoningEffort) {
            cleaned.reasoningEffort = cleaned.provider.defaultEffort
        }

        let previousAccount = cloudModel(id: cleaned.id)?.keyAccount
        if let idx = cloudModels.firstIndex(where: { $0.id == cleaned.id }) {
            cloudModels[idx] = cleaned
        } else {
            cloudModels.append(cleaned)
        }
        SummaryStore.saveCloudModels(cloudModels)

        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty, let account = cleaned.keyAccount {
            CloudAPIKeyStore.saveAPIKey(key, account: account)
        }
        if let previousAccount { deleteKeyIfUnused(previousAccount) }
    }

    /// Remove a cloud model. Settings defaults that used it fall back to the
    /// built-in local model; meetings that picked it ask for another model
    /// when summarized, so their transcript never goes to a service the user
    /// didn't choose. The key is deleted once no model uses it.
    func deleteCloudModel(id: UUID) {
        guard let idx = cloudModels.firstIndex(where: { $0.id == id }) else { return }
        let removed = cloudModels.remove(at: idx)
        SummaryStore.saveCloudModels(cloudModels)
        for language in TranscriptionLanguage.allCases
        where defaultSummaryModel(for: language) == .cloud(id) {
            setDefaultModel(.local(SummaryStore.defaultModel(for: language)), for: language)
        }
        if let account = removed.keyAccount { deleteKeyIfUnused(account) }
    }

    private func deleteKeyIfUnused(_ account: String) {
        guard !cloudModels.contains(where: { $0.keyAccount == account }) else { return }
        CloudAPIKeyStore.saveAPIKey("", account: account)
    }

    /// Send a tiny request with the editor's current values. An empty
    /// `apiKey` uses the stored key of the model's account.
    func testCloudModel(_ model: CloudModel, apiKey: String) async throws -> String {
        let typed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = typed.isEmpty
            ? model.keyAccount.flatMap { CloudAPIKeyStore.loadAPIKey(account: $0) } ?? ""
            : typed
        return try await CloudClients.make(model: model, apiKey: key).test()
    }

    /// The client for a cloud model, or the error explaining why it can't be
    /// used.
    private func cloudClient(for id: UUID) throws -> any CloudChatClient {
        guard let model = cloudModel(id: id) else {
            throw CloudClientError.modelRemoved
        }
        let key = model.keyAccount.flatMap { CloudAPIKeyStore.loadAPIKey(account: $0) } ?? ""
        return try CloudClients.make(model: model, apiKey: key)
    }

    // MARK: – Summarization runtime state
    enum ModelDownloadState: Equatable {
        case notDownloaded
        case downloading(fraction: Double)
        case downloaded
    }
    var modelDownloadStates: [LanguageModel: ModelDownloadState] = [:]
    private var downloadTasks: [LanguageModel: Task<Void, Error>] = [:]

    /// Where one summary run's passes go, resolved before the run starts.
    private enum SummaryBackend: Sendable {
        case local(LanguageModel)
        case cloud(any CloudChatClient)

        /// Recorded as the summary's model on the transcript.
        var shortName: String {
            switch self {
            case .local(let model):  model.shortName
            case .cloud(let client): client.model.shortName
            }
        }
    }

    enum SummarizationStage: Equatable {
        case idle
        case loadingModel(fraction: Double)
        // First pass — read transcript, propose names for placeholder speakers.
        case identifyingSpeakers
        case generatingSummary(text: String)
        // Summary is finalized at this point — carried forward so the UI keeps
        // it visible while the title pass runs.
        case generatingTitle(summary: String)
        case done
        case error(String)

        var isActive: Bool {
            switch self {
            case .idle, .done, .error: false
            default: true
            }
        }
    }
    var summarizationStage: SummarizationStage = .idle
    var summarizingTranscriptID: String?
    private let summaryEngine = SummarizationEngine()
    private var summarizeTask: Task<Void, Never>?
    private var idleUnloadTask: Task<Void, Never>?
    /// How long to keep the summarization model resident after the last use
    /// before dropping it. Keeps consecutive summaries fast while releasing
    /// 4–8 GB of unified memory when you walk away.
    private let idleUnloadAfterSeconds: UInt64 = 180

    func modelState(for model: LanguageModel) -> ModelDownloadState {
        if let state = modelDownloadStates[model] { return state }
        return downloadedModelIDs.contains(model.repoID) ? .downloaded : .notDownloaded
    }

    // MARK: – Model library actions

    func downloadModel(_ model: LanguageModel) {
        guard downloadTasks[model] == nil else {
            NSLog("Summary: downloadModel(%@) ignored — already in flight", model.shortName)
            return
        }
        NSLog("Summary: downloadModel(%@) started", model.shortName)
        modelDownloadStates[model] = .downloading(fraction: 0)

        downloadTasks[model] = Task { [weak self, summaryEngine] in
            defer {
                Task { @MainActor in
                    self?.downloadTasks[model] = nil
                }
            }
            do {
                try await summaryEngine.prefetch(model) { fraction in
                    NSLog("Summary: %@ progress %.3f", model.shortName, fraction)
                    Task { @MainActor in
                        self?.modelDownloadStates[model] = .downloading(fraction: fraction)
                    }
                }
                NSLog("Summary: prefetch(%@) returned ok", model.shortName)
                await MainActor.run {
                    self?.markDownloaded(model)
                }
            } catch is CancellationError {
                NSLog("Summary: prefetch(%@) cancelled", model.shortName)
                await MainActor.run {
                    self?.modelDownloadStates[model] = .notDownloaded
                }
            } catch {
                NSLog("Summary: prefetch(%@) error: %@", model.shortName, String(describing: error))
                await MainActor.run {
                    self?.modelDownloadStates[model] = .notDownloaded
                    self?.lastError = "Model download failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func cancelDownload(_ model: LanguageModel) {
        downloadTasks[model]?.cancel()
        downloadTasks[model] = nil
        modelDownloadStates[model] = .notDownloaded
    }

    func deleteModel(_ model: LanguageModel) {
        // Cancel active task first.
        downloadTasks[model]?.cancel()
        downloadTasks[model] = nil

        // Best-effort delete from the common HuggingFace cache locations.
        SummaryStore.deleteCachedFiles(for: model)

        downloadedModelIDs.remove(model.repoID)
        SummaryStore.saveDownloadedIDs(downloadedModelIDs)
        modelDownloadStates[model] = .notDownloaded
    }

    func unloadSummaryModel() async {
        await summaryEngine.unload()
    }

    private func markDownloaded(_ model: LanguageModel) {
        NSLog("Summary: markDownloaded(%@)", model.shortName)
        downloadedModelIDs.insert(model.repoID)
        SummaryStore.saveDownloadedIDs(downloadedModelIDs)
        modelDownloadStates[model] = .downloaded
    }

    // MARK: – Summarize a transcript

    /// Summarize a transcript.
    ///
    /// `customSummaryInstruction`, if non-empty, replaces the built-in
    /// "write 3–6 sentences…" user prompt for *just the summary pass*. The
    /// title pass always uses its default. This is the per-invocation override
    /// surfaced via the popover next to the Summarize/Regenerate button; the
    /// persistent system prompt in Settings is still applied on top as the
    /// `instructions:` for the ChatSession.
    func summarize(
        transcriptID: String,
        customSummaryInstruction: String? = nil,
        model: SummaryModel? = nil,
        useGlossary: Bool = true,
        inferSpeakerNames: Bool = true,
        isAutomatic: Bool = false
    ) {
        guard let doc = transcripts.first(where: { $0.id == transcriptID }) else { return }
        guard summarizeTask == nil else { return }
        let lookupConfig = meetingLookupConfig(for: doc, isAutomatic: isAutomatic)

        let language = doc.language
        let resolvedModel: SummaryModel = model
            ?? doc.summaryModelOverride
            ?? defaultSummaryModel(for: language)
        let backend: SummaryBackend
        switch resolvedModel {
        case .local(let local):
            backend = .local(local)
        case .cloud(let id):
            do {
                backend = .cloud(try cloudClient(for: id))
            } catch {
                // Surface in the summary card; the existing summary stays.
                summarizingTranscriptID = transcriptID
                summarizationStage = .error(error.localizedDescription)
                return
            }
        }
        let basePrompt = language == .polish ? systemPromptPolish : systemPromptEnglish
        let glossaryAppendix: String? = useGlossary
            ? SummaryPrompts.glossaryBlock(for: language, terms: glossaryTerms)
            : nil
        let systemPrompt: String = glossaryAppendix.map { basePrompt + "\n\n" + $0 } ?? basePrompt
        let initialFeed = TranscriptFormatter.renderPlainForLLM(doc)
        let configuredUserName = userDisplayName
        let currentTitle = doc.title
        // For imported files, sourceURL holds the original filename (see
        // `TranscriptionPipeline.importedFileName`). Expose it so the title
        // guard recognises an untouched "Filename.m4a" as auto-generated.
        let sourceFilename = (doc.sourceKind == .imported) ? doc.sourceURL : nil

        summarizingTranscriptID = transcriptID
        switch backend {
        case .local:
            // Keep the resident model for this run; re-armed when it ends.
            cancelIdleUnload()
            summarizationStage = .loadingModel(fraction: 0)
        case .cloud:
            summarizationStage = .identifyingSpeakers
        }

        summarizeTask = Task { [weak self, summaryEngine] in
            defer {
                Task { @MainActor in self?.summarizeTask = nil }
            }
            /// One streamed LLM pass on the run's backend.
            func streamPass(_ pass: SummaryPass, prompt: String) async throws -> AsyncThrowingStream<String, Error> {
                switch backend {
                case .local(let local):
                    try await summaryEngine.stream(
                        prompt: prompt,
                        instructions: systemPrompt,
                        maxTokens: pass.localMaxTokens,
                        temperature: pass.localTemperature,
                        disableThinking: local.usesThinkingMode
                    )
                case .cloud(let client):
                    client.stream(
                        prompt: prompt,
                        instructions: systemPrompt,
                        maxCompletionTokens: pass.cloudMaxCompletionTokens
                    )
                }
            }
            do {
                // Calendar event for this meeting, from the n8n lookup. A
                // failed lookup keeps whatever was found before.
                var calendarEvent = doc.calendarEvent
                if let lookupConfig {
                    let lookup = await MeetingLookup.lookup(doc, config: lookupConfig)
                    try Task.checkCancellation()
                    if lookup.status != .failed { calendarEvent = lookup.event }
                    await MainActor.run {
                        guard let self,
                              let idx = self.transcripts.firstIndex(where: { $0.id == transcriptID })
                        else { return }
                        let previous = self.transcripts[idx].calendarLookup
                        if lookup.status == .failed, previous?.status == .matched || previous?.status == CalendarLookup.Status.none {
                            return
                        }
                        self.transcripts[idx].calendarLookup = lookup
                        try? TranscriptStore.shared.save(self.transcripts[idx], audioSource: nil)
                    }
                }

                if case .local(let local) = backend {
                    try await summaryEngine.ensureLoaded(local) { fraction in
                        Task { @MainActor in
                            self?.summarizationStage = .loadingModel(fraction: fraction)
                        }
                    }
                    await MainActor.run { self?.markDownloaded(local) }
                }

                // --- Identification phase (runs before the summary pass so
                //     downstream prompts see real names instead of "Remote N") ---
                await MainActor.run {
                    self?.summarizationStage = .identifyingSpeakers
                }

                // 0) Move lines the diarizer filed under the wrong speaker.
                //    Cloud models only, and once per transcript: a regenerated
                //    summary must not re-correct corrected speakers.
                var workingDoc = doc
                var currentFeed = initialFeed
                if inferSpeakerNames,
                   case .cloud(let client) = backend,
                   doc.speakersCorrectedAt == nil,
                   SpeakerCorrection.isApplicable(to: doc) {
                    let outcome = try await SpeakerCorrection.run(doc: doc, client: client)
                    if outcome.succeededWindows > 0 {
                        let saved: TranscriptDocument? = await MainActor.run {
                            guard let self,
                                  let idx = self.transcripts.firstIndex(where: { $0.id == transcriptID })
                            else { return nil }
                            var updated = self.transcripts[idx]
                            // Only when the segments are still the ones that were corrected.
                            guard updated.segments.map(\.id) == outcome.segments.map(\.id) else { return nil }
                            updated.segments = outcome.segments
                            updated.speakersCorrectedAt = Date()
                            self.transcripts[idx] = updated
                            try? TranscriptStore.shared.save(updated, audioSource: nil)
                            return updated
                        }
                        if let saved {
                            workingDoc = saved
                            currentFeed = TranscriptFormatter.renderPlainForLLM(saved)
                        }
                    }
                }

                let defaultRemoteRegex = try! Regex<Substring>("^Remote(?: \\d+)?$")
                var workingSpeakers = workingDoc.speakers

                // 1) Deterministic: rename "You" → configured user display name.
                if !configuredUserName.isEmpty {
                    for i in workingSpeakers.indices where workingSpeakers[i].name == "You" {
                        workingSpeakers[i].name = configuredUserName
                    }
                }

                // 2) LLM inference for remote defaults (only when requested
                //    and there's actually something with a default name).
                let remoteToInfer = inferSpeakerNames
                    ? workingSpeakers.filter {
                        (try? defaultRemoteRegex.wholeMatch(in: $0.name)) != nil
                    }
                    : []
                if !remoteToInfer.isEmpty {
                    let participants = calendarEvent.flatMap {
                        CalendarPrompts.participantsBlock(for: language, event: $0,
                                                          labelCount: remoteToInfer.count)
                    }
                    let knownSpeakers = workingSpeakers
                        .map(\.name)
                        .filter { (try? defaultRemoteRegex.wholeMatch(in: $0)) == nil && $0 != "You" }
                    let identifyPrompt = SummaryPrompts.identifyInstruction(
                        for: language,
                        labels: remoteToInfer.map(\.name),
                        knownSpeakers: Array(Set(knownSpeakers)).sorted()
                    ) + (participants.map { "\n\n" + $0 } ?? "")
                      + "\n\nTranscript:\n" + currentFeed
                    let identifyStream = try await streamPass(.identifySpeakers, prompt: identifyPrompt)
                    var identifyRaw = ""
                    for try await chunk in identifyStream {
                        if Task.isCancelled { throw SummarizationError.cancelled }
                        identifyRaw += chunk
                    }
                    // A cancelled consumer ends the stream without an error.
                    try Task.checkCancellation()
                    let cleaned = SummaryPrompts.stripThinking(identifyRaw)
                    let inferred = SummaryPrompts.parseInferredNames(cleaned)
                    for i in workingSpeakers.indices {
                        let currentName = workingSpeakers[i].name
                        guard (try? defaultRemoteRegex.wholeMatch(in: currentName)) != nil,
                              let proposed = inferred[currentName],
                              !proposed.isEmpty,
                              proposed.lowercased() != "unknown"
                        else { continue }
                        workingSpeakers[i].name = proposed
                    }
                }

                // 3) Persist relabeled speakers immediately so the UI updates
                //    even if a later pass fails, then re-render the LLM feed.
                let feed: String = await MainActor.run {
                    guard let self,
                          let idx = self.transcripts.firstIndex(where: { $0.id == transcriptID })
                    else { return currentFeed }
                    if self.transcripts[idx].speakers != workingSpeakers {
                        var updated = self.transcripts[idx]
                        updated.speakers = workingSpeakers
                        self.transcripts[idx] = updated
                        try? TranscriptStore.shared.save(updated, audioSource: nil)
                        return TranscriptFormatter.renderPlainForLLM(updated)
                    }
                    return currentFeed
                }

                // --- Summary pass ---
                await MainActor.run {
                    self?.summarizationStage = .generatingSummary(text: "")
                }
                var summaryText = ""
                let summaryInstruction = customSummaryInstruction?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveSummaryInstruction: String =
                    (summaryInstruction?.isEmpty == false ? summaryInstruction! :
                        SummaryPrompts.summaryInstruction(for: language))
                let calendarContext = calendarEvent.map {
                    "\n\n" + CalendarPrompts.contextBlock(for: language, event: $0)
                } ?? ""
                let summaryPrompt =
                    effectiveSummaryInstruction
                    + calendarContext
                    + "\n\nTranscript:\n" + feed
                let summaryStream = try await streamPass(.summary, prompt: summaryPrompt)
                for try await chunk in summaryStream {
                    if Task.isCancelled { throw SummarizationError.cancelled }
                    summaryText += chunk
                    let visible = SummaryPrompts.stripThinking(summaryText)
                    await MainActor.run {
                        self?.summarizationStage = .generatingSummary(text: visible)
                    }
                }
                try Task.checkCancellation()

                // Freeze the finalized summary so the UI keeps it visible
                // during the next streaming passes.
                let finalizedSummary = SummaryPrompts
                    .stripThinking(summaryText)
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                // --- Title pass (short, one-line) ---
                await MainActor.run {
                    self?.summarizationStage = .generatingTitle(
                        summary: finalizedSummary)
                }
                var titleText = ""
                // Title from the just-generated summary, not the transcript:
                // the model is still hot, and a ≤600-token prompt prefills in
                // a blink where re-feeding an hour of transcript took as long
                // as the summary pass itself.
                let titlePrompt =
                    SummaryPrompts.titleInstruction(for: language)
                    + (calendarEvent.map { "\n" + CalendarPrompts.titleHint(for: language, event: $0) } ?? "")
                    + "\n\nSummary:\n"
                    + (finalizedSummary.isEmpty ? feed : finalizedSummary)
                let titleStream = try await streamPass(.title, prompt: titlePrompt)
                for try await chunk in titleStream {
                    if Task.isCancelled { throw SummarizationError.cancelled }
                    titleText += chunk
                }
                try Task.checkCancellation()

                let finalTitle = SummaryPrompts.sanitizeTitle(titleText)
                let modelShort = backend.shortName

                await MainActor.run {
                    guard let self else { return }
                    guard let idx = self.transcripts.firstIndex(where: { $0.id == transcriptID })
                    else { return }
                    var updated = self.transcripts[idx]
                    updated.summary = finalizedSummary
                    updated.summaryModelShortName = modelShort
                    updated.summaryGeneratedAt = Date()
                    // Replace the placeholder "Recording — <date>" / "Google Meet — <slug>"
                    // style titles but preserve anything the user has edited.
                    if !finalTitle.isEmpty,
                       SummaryPrompts.isPlaceholderTitle(currentTitle, sourceFilename: sourceFilename) {
                        updated.title = finalTitle
                    }
                    self.transcripts[idx] = updated
                    try? TranscriptStore.shared.save(updated, audioSource: nil)
                    self.summarizationStage = .done
                    self.summarizingTranscriptID = nil
                    if case .local = backend { self.scheduleIdleUnload() }
                }
            } catch is CancellationError {
                await MainActor.run {
                    self?.summarizationStage = .idle
                    self?.summarizingTranscriptID = nil
                }
            } catch {
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                Log.summary.error("summarize failed: \(msg, privacy: .public)")
                // Keep the transcript ID: the detail view shows the error only
                // on the meeting it belongs to.
                await MainActor.run {
                    self?.summarizationStage = .error(msg)
                }
            }
        }
    }

    func cancelSummarization() {
        summarizeTask?.cancel()
    }

    func dismissSummarizationError() {
        guard case .error = summarizationStage else { return }
        summarizationStage = .idle
        summarizingTranscriptID = nil
    }

    /// Arm a one-shot timer that drops the resident model if the user doesn't
    /// kick off another summary within `idleUnloadAfterSeconds`. Also releases
    /// MLX's allocator cache immediately so we're not sitting on multi-GB of
    /// reusable buffers between runs.
    private func scheduleIdleUnload() {
        idleUnloadTask?.cancel()
        let delay = idleUnloadAfterSeconds
        idleUnloadTask = Task { [weak self, summaryEngine] in
            await summaryEngine.releaseCaches()
            do {
                try await Task.sleep(nanoseconds: delay * 1_000_000_000)
            } catch {
                return // cancelled by a new summarize call
            }
            await summaryEngine.unload()
            await MainActor.run {
                self?.idleUnloadTask = nil
            }
        }
    }

    private func cancelIdleUnload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
    }

    // MARK: – Recording state
    /// Recording lifecycle only — transcription runs off on `processingJobs`
    /// so a new recording can start while a previous one is still being
    /// transcribed.
    enum RecordingState: Equatable {
        case idle
        case preparing
        case recording(startedAt: Date, meeting: DetectedMeeting?, language: TranscriptionLanguage)
        case stopping

        var isRecording: Bool { if case .recording = self { return true } else { return false } }
        /// True whenever the recorder itself is doing something (start, mid-record, stop).
        /// Does NOT reflect background transcription — see `isProcessing`.
        var isBusy: Bool { if case .idle = self { return false } else { return true } }
    }
    var recordingState: RecordingState = .idle {
        didSet { detector?.setPaused(recordingState.isBusy) }
    }
    var elapsedSeconds: Int = 0
    /// RMS of the mic stream (0–1ish).
    var currentMicRMS: Float = 0
    /// RMS of the system-audio stream (0–1ish). Stays 0 when system capture
    /// is disabled or no audio is playing through the captured display.
    var currentSystemRMS: Float = 0
    var isMicMuted: Bool = false
    /// Human-readable name of the default input device while recording
    /// (e.g. "MacBook Pro Microphone", "AirPods Pro"). Nil when not recording
    /// or when CoreAudio can't resolve the device.
    var currentInputDeviceName: String? = nil
    /// Live state of the screen-video capture for the current recording.
    var videoCaptureStatus: VideoCaptureStatus = .off
    /// Live health of system-audio capture. Surfaced while recording because a
    /// deaf SCStream is otherwise invisible — it keeps delivering silence at
    /// full rate and reports no error.
    var systemAudioStatus: SystemAudioStatus = .ok
    /// Live health of mic capture: a mic that stops delivering (e.g. AirPods
    /// reconfiguring system audio) is otherwise silent until the transcript.
    var micStatus: MicStatus = .ok

    // MARK: – Background processing queue
    /// One transcription job — either a freshly captured recording or an
    /// imported media file. Jobs run serially on a single background drain
    /// task so a new recording can begin as soon as the previous one stops.
    struct ProcessingJob: Identifiable, Equatable {
        enum Input: Equatable {
            /// Stems already on disk (from RecordingCoordinator).
            case liveStems(voiceURL: URL, systemURL: URL?, duration: TimeInterval,
                           videoURL: URL?, videoStartOffset: TimeInterval?)
            /// User-imported media; needs decode → mono 16kHz WAV first.
            case importFile(sourceURL: URL)
        }
        enum Stage: Equatable {
            case queued
            case running(progress: Double, stage: String)
            case failed(String)

            var isQueued: Bool { if case .queued = self { return true } else { return false } }
            var isRunning: Bool { if case .running = self { return true } else { return false } }
        }
        let id: UUID
        /// Short human label for the queue panel (meeting title, "Recording — hh:mm", or filename).
        let title: String
        let input: Input
        let language: TranscriptionLanguage
        let meeting: DetectedMeeting?
        let sourceKind: TranscriptDocument.SourceKind
        let importedName: String?
        /// When set, this job re-transcribes an existing document's stems and
        /// overwrites that document in place (preserving the id + title,
        /// clearing any now-stale summary).
        let replacingDocumentID: String?
        /// Forces a specific transcription model (local or cloud) for this
        /// job regardless of the user's global
        /// `selectedModel`. Used by Re-transcribe.
        let modelOverride: WhisperModel?
        var stage: Stage
        let createdAt: Date
    }

    var processingJobs: [ProcessingJob] = []
    private var processingTask: Task<Void, Never>?

    /// True when at least one job is queued or running.
    var isProcessing: Bool { !processingJobs.isEmpty }

    /// The job currently running (if any) — used by the UI to show a single
    /// progress line and the "+N queued" badge.
    var activeJob: ProcessingJob? {
        processingJobs.first(where: { $0.stage.isRunning })
    }

    var queuedJobCount: Int {
        processingJobs.filter { $0.stage.isQueued }.count
    }

    // MARK: – Meeting detection (sheet is item-driven off this)
    var detectedMeeting: DetectedMeeting? = nil
    var dismissedMeetingURLs: Set<String> = []

    // MARK: – Library
    var transcripts: [TranscriptDocument] = []
    var selectedTranscriptID: String? = nil
    /// Live recordings on disk without a transcript, as last scanned. Use
    /// `visiblePendingRecordings` for display.
    var pendingRecordings: [PendingRecording] = []
    /// Voice-stem filenames some in-app flow owns right now: the recording in
    /// progress, and every queued or running job for a new recording. Claimed
    /// at recording start (or on Transcribe) and released only after the
    /// transcript is in `transcripts` or the failure is recorded, so a stem is
    /// never shown as "not transcribed" while it is still on its way.
    private(set) var claimedStems: Set<String> = []
    /// Claimed stems the user chose to transcribe from the pending list. They
    /// stay listed (showing progress) until the transcript replaces them.
    private(set) var recoveringStems: Set<String> = []

    /// Pending recordings minus anything claimed or already transcribed.
    /// Filtered here rather than at scan time so a scan that raced with a
    /// recording or a save can't show a stem that is in flight.
    var visiblePendingRecordings: [PendingRecording] {
        let referenced = PendingRecordingStore.referencedVoiceFiles(in: transcripts)
        return pendingRecordings.filter {
            let stem = $0.voiceFileName
            return (!claimedStems.contains(stem) || recoveringStems.contains(stem))
                && !referenced.contains(stem)
        }
    }

    /// The queued or running job transcribing a pending recording, if any.
    func recoveryJob(for pending: PendingRecording) -> ProcessingJob? {
        processingJobs.first {
            if case .liveStems(let v, _, _, _, _) = $0.input {
                return v.lastPathComponent == pending.voiceFileName
            }
            return false
        }
    }
    var tagCatalog: [Tag] = []

    // MARK: – UI triggers
    var importPanelRequested: Bool = false
    var lastError: String? = nil

    /// Draft text of the current (or last) recording, shown on the Record tab
    /// and served by the `get_live_transcript` MCP tool.
    let liveTranscript = LiveTranscript()
    /// The Record tab's "Live transcript" switch. Not saved: every launch
    /// starts with it off, and only that switch turns it on.
    private(set) var liveTranscriptRequested = false
    private var liveTranscriber: LiveTranscriber?

    // Collaborators
    private var detector: MeetingDetector?
    private var callDetector: CallDetector?
    private var recorder: RecordingCoordinator?
    private var elapsedTimer: Timer?
    private var longRecordingAlert = LongRecordingAlert()
    private var meetingEndTracker = MeetingEndTracker()
    private var micLevels = LevelAccumulator()
    private var systemLevels = LevelAccumulator()
    /// Last logged "a meeting app uses the mic" state, to log changes only.
    private var loggedMeetingAppMic = false
    private var didBootstrap = false

    // MARK: – Bootstrap
    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        loadTagCatalog()
        await loadTranscripts()
        let setupCompleted = UserDefaults.standard.bool(forKey: setupCompletedKey)
        if SetupDefaults.shouldShowSetup(
            completed: setupCompleted,
            hasTranscripts: !transcripts.isEmpty,
            hasCloudKeys: Self.hasMAICredentials() || ScribeStore.loadAPIKey() != nil
        ) {
            isSetupPresented = true
        } else if !setupCompleted {
            // Set up before the assistant existed: never open it on its own.
            UserDefaults.standard.set(true, forKey: setupCompletedKey)
        }
        startMeetingDetection()
    }

    private func loadTagCatalog() {
        do {
            tagCatalog = try TagStore.shared.loadAll()
        } catch {
            lastError = "Could not load tags: \(error.localizedDescription)"
        }
    }

    func loadTranscripts() async {
        do {
            let rootURL = TranscriptStore.shared.rootURL
            let loaded = try await Task.detached(priority: .userInitiated) {
                try TranscriptStore.decodeAll(at: rootURL)
            }.value
            self.transcripts = loaded
        } catch {
            self.lastError = "Could not load transcripts: \(error.localizedDescription)"
        }
        await refreshPendingRecordings()
    }

    /// Rescan recordings/ for live recordings that have no transcript.
    func refreshPendingRecordings() async {
        let recordingsDir = TranscriptStore.shared.recordingsDir
        let referenced = PendingRecordingStore.referencedVoiceFiles(in: transcripts)
        pendingRecordings = await Task.detached(priority: .utility) {
            PendingRecordingStore.scan(recordingsDir: recordingsDir, referencedVoiceFiles: referenced)
        }.value
    }

    // MARK: – Meeting detection
    private func startMeetingDetection() {
        let det = MeetingDetector()
        det.onMeetingDetected = { [weak self] meeting in
            Task { @MainActor in
                guard let self else { return }
                if self.dismissedMeetingURLs.contains(meeting.url) { return }
                if self.recordingState.isBusy { return }
                self.detectedMeeting = meeting
            }
        }
        det.start()
        self.detector = det

        let calls = CallDetector()
        calls.onCallDetected = { [weak self] call in
            guard let self, !self.recordingState.isBusy else { return }
            if self.autoRecordCalls {
                Task { await self.startRecording(language: self.callLanguage, meeting: call) }
                LongRecordingNotifier.shared.postCallRecordingNotice(callName: call.title)
            } else {
                self.detectedMeeting = call
            }
        }
        calls.onCallEnded = { [weak self] platform in
            guard let self, self.autoStopCalls,
                  case .recording(_, let meeting?, _) = self.recordingState,
                  meeting.isCall, meeting.platform == platform else { return }
            Log.callDetection.notice("stopping recording: \(platform, privacy: .public) hung up")
            LongRecordingNotifier.shared.postCallEndedNotice(callName: meeting.title)
            Task { await self.stopRecording() }
        }
        calls.start()
        self.callDetector = calls

        LongRecordingNotifier.shared.onStopRequested = { [weak self] recordingStart in
            guard let self, case .recording(let startedAt, _, _) = self.recordingState,
                  startedAt == recordingStart else { return }
            Log.meetingEnd.notice("stopping recording: user confirmed the meeting ended")
            Task { await self.stopRecording() }
        }
    }

    func dismissDetectedMeeting() {
        if let url = detectedMeeting?.url {
            dismissedMeetingURLs.insert(url)
        }
        detectedMeeting = nil
    }

    // MARK: – Recording lifecycle
    /// Set while Sparkle quits the app to install an update, so a call that
    /// starts in that window is not auto-recorded and then cut.
    private(set) var isTerminatingForUpdate = false
    private var terminatingForUpdateReset: Task<Void, Never>?

    func beginTerminatingForUpdate() {
        isTerminatingForUpdate = true
        terminatingForUpdateReset?.cancel()
        // If the installer fails the app keeps running; recording must work again.
        terminatingForUpdateReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self?.isTerminatingForUpdate = false
        }
    }

    func startRecording(language: TranscriptionLanguage, meeting: DetectedMeeting?) async {
        guard case .idle = recordingState, !isTerminatingForUpdate else { return }
        // A recording started by hand in the middle of a call is still a call
        // recording: without the call, an iPhone call's remote side (played by
        // avconferenced) is recorded as silence.
        var meeting = meeting
        if meeting == nil, let call = callDetector?.activeCall() {
            Log.callDetection.notice("recording joins call in progress: \(call.platform, privacy: .public)")
            meeting = call
        }
        recordingState = .preparing
        currentMicRMS = 0
        currentSystemRMS = 0
        let coord = RecordingCoordinator()
        self.recorder = coord
        videoCaptureStatus = .off
        systemAudioStatus = .ok
        micStatus = .ok
        do {
            try await coord.start(
                captureSystemAudio: captureSystemAudio,
                recordScreen: recordScreen,
                meeting: meeting,
                inputDeviceUID: effectiveInputDeviceUID,
                onMicLevel: { [weak self] rms in
                    Task { @MainActor in
                        self?.currentMicRMS = rms
                        self?.micLevels.add(rms)
                    }
                },
                onSystemLevel: { [weak self] rms in
                    Task { @MainActor in
                        self?.currentSystemRMS = rms
                        self?.systemLevels.add(rms)
                    }
                },
                onInputDeviceChange: { [weak self, weak coord] in
                    Task { @MainActor in
                        self?.currentInputDeviceName = coord?.activeInputDeviceName()
                    }
                },
                onVideoStatus: { [weak self] status in
                    Task { @MainActor in self?.videoCaptureStatus = status }
                },
                onSystemAudioStatus: { [weak self] status in
                    Task { @MainActor in self?.systemAudioStatus = status }
                },
                onMicStatus: { [weak self] status in
                    Task { @MainActor in self?.micStatus = status }
                }
            )
            currentInputDeviceName = coord.activeInputDeviceName()
            let start = Date()
            if let voiceURL = coord.voiceURL {
                claimedStems.insert(voiceURL.lastPathComponent)
                // Written now so a crash mid-recording keeps the title and language.
                PendingRecordingStore.writeSidecar(RecordingSidecar(
                    title: jobTitle(for: meeting, startedAt: start),
                    language: language,
                    startedAt: start,
                    meetingTitle: meeting?.title,
                    meetingPlatform: meeting?.platform,
                    meetingURL: meeting?.url
                ), forVoiceURL: voiceURL)
            }
            recordingState = .recording(startedAt: start, meeting: meeting, language: language)
            elapsedSeconds = 0
            longRecordingAlert = LongRecordingAlert()
            meetingEndTracker = MeetingEndTracker()
            _ = micLevels.take()
            _ = systemLevels.take()
            loggedMeetingAppMic = false
            LongRecordingNotifier.shared.prepare()
            startElapsedTimer(from: start)
            if liveTranscriptRequested { startLiveTranscript(recordingStart: start) }
            if let url = meeting?.url { dismissedMeetingURLs.insert(url) }
            detectedMeeting = nil
        } catch {
            recordingState = .idle
            videoCaptureStatus = .off
            lastError = "Could not start recording: \(error.localizedDescription)"
        }
    }

    /// Turn on screen recording while a recording is already running.
    /// No-op when idle or when video is already being captured.
    func startScreenCaptureNow() async {
        guard case .recording(_, let meeting, _) = recordingState,
              let recorder else { return }
        if case .recording = videoCaptureStatus { return }
        await recorder.startVideo(meeting: meeting)
    }

    /// Language is only read when the recording stops, so it can change mid-call.
    func setRecordingLanguage(_ language: TranscriptionLanguage) {
        guard case .recording(let startedAt, let meeting, _) = recordingState else { return }
        recordingState = .recording(startedAt: startedAt, meeting: meeting, language: language)
        if let voiceURL = recorder?.voiceURL {
            PendingRecordingStore.updateSidecar(forVoiceURL: voiceURL) { $0.language = language }
        }
    }

    func setMicMuted(_ muted: Bool) {
        isMicMuted = muted
        recorder?.setMicMuted(muted)
    }

    // MARK: – Live transcript

    /// The Record tab switch. Works before and during a recording.
    func setLiveTranscript(_ on: Bool) {
        liveTranscriptRequested = on
        guard case .recording(let startedAt, _, _) = recordingState else { return }
        if on {
            startLiveTranscript(recordingStart: startedAt)
        } else {
            stopLiveTranscript()
        }
    }

    private func startLiveTranscript(recordingStart: Date) {
        guard liveTranscriber == nil, let recorder else { return }
        let transcriber = LiveTranscriber()
        liveTranscriber = transcriber
        liveTranscript.begin(recordingStart: recordingStart)
        let tap = recorder.liveTap
        let includeSystem = captureSystemAudio
        let replacements = wordReplacements
        let azure = liveAzureSettings()
        Task {
            do {
                try await transcriber.start(
                    tap: tap,
                    includeSystem: includeSystem,
                    recordingStart: recordingStart,
                    azure: azure,
                    onText: { [weak self] speaker, start, text in
                        self?.liveTranscript.append(speaker: speaker, start: start,
                                                    text: WordReplacementService.apply(replacements, to: text))
                    },
                    onPartial: { [weak self] speaker, text in
                        self?.liveTranscript.setPartial(text.map { WordReplacementService.apply(replacements, to: $0) },
                                                        for: speaker)
                    },
                    onEngine: { [weak self] engine in
                        self?.liveTranscript.setEngine(engine)
                    })
                if liveTranscriber === transcriber { liveTranscript.markRunning() }
            } catch {
                Log.live.error("live transcript failed to start: \(error.localizedDescription, privacy: .public)")
                guard liveTranscriber === transcriber else { return }
                liveTranscriber = nil
                liveTranscript.fail(error.localizedDescription)
                await transcriber.stop()
            }
        }
    }

    /// Azure Speech real-time settings for the live transcript, or nil when
    /// no Azure Speech key and endpoint are set (Parakeet on device is used).
    /// The locale follows the recording language at the moment it starts.
    private func liveAzureSettings() -> LiveTranscriber.AzureSettings? {
        let endpoint = azureSpeechEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = azureSpeechKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !endpoint.isEmpty, !key.isEmpty else { return nil }
        let language: TranscriptionLanguage
        if case .recording(_, _, let current) = recordingState { language = current } else { language = defaultLanguage }
        return .init(endpoint: endpoint,
                     key: key,
                     locale: AzureLiveStream.locale(for: language),
                     phrases: MAISegmenter.phraseHints(glossary: glossaryTerms, replacements: wordReplacements))
    }

    /// Ends live text for this recording. The last few seconds still arrive
    /// a moment later, while the stopped recording is already transcribing.
    private func stopLiveTranscript() {
        guard let transcriber = liveTranscriber else { return }
        liveTranscriber = nil
        liveTranscript.end()
        Task { await transcriber.stop() }
    }

    func stopRecording() async {
        guard case .recording(let startedAt, let meeting, let language) = recordingState else { return }
        recordingState = .stopping
        stopElapsedTimer()
        LongRecordingNotifier.shared.removeMeetingEndedPrompt()
        currentInputDeviceName = nil
        stopLiveTranscript()
        guard let recorder = recorder else { recordingState = .idle; return }
        defer { self.recorder = nil }
        do {
            let stems = try await recorder.stop()
            videoCaptureStatus = .off
            systemAudioStatus = .ok
            micStatus = .ok
            let duration = Date().timeIntervalSince(startedAt)
            PendingRecordingStore.updateSidecar(forVoiceURL: stems.voiceURL) {
                $0.videoStartOffset = stems.videoStartOffset
            }
            let job = ProcessingJob(
                id: UUID(),
                title: jobTitle(for: meeting, startedAt: startedAt),
                input: .liveStems(voiceURL: stems.voiceURL,
                                  systemURL: stems.systemURL,
                                  duration: duration,
                                  videoURL: stems.videoURL,
                                  videoStartOffset: stems.videoStartOffset),
                language: language,
                meeting: meeting,
                sourceKind: .live,
                importedName: nil,
                replacingDocumentID: nil,
                modelOverride: nil,
                stage: .queued,
                createdAt: Date()
            )
            enqueueJob(job)
            recordingState = .idle
        } catch {
            recordingState = .idle
            videoCaptureStatus = .off
            lastError = "Stop failed: \(error.localizedDescription)"
            // Whatever reached disk is now a pending recording.
            if let voiceURL = recorder.voiceURL {
                claimedStems.remove(voiceURL.lastPathComponent)
            }
            await refreshPendingRecordings()
        }
    }

    private func startElapsedTimer(from start: Date) {
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.recordingState.isRecording {
                    self.elapsedSeconds = Int(Date().timeIntervalSince(start))
                    if RecordingLimit.isReached(elapsedSeconds: self.elapsedSeconds) {
                        Log.recorder.notice("stopping recording: reached the \(RecordingLimit.maxSeconds, privacy: .public)s limit")
                        LongRecordingNotifier.shared.postRecordingLimitNotice()
                        Task { await self.stopRecording() }
                        return
                    }
                    if self.longRecordingAlert.check(elapsedSeconds: self.elapsedSeconds) {
                        LongRecordingNotifier.shared.postLongRecordingNotice(elapsedSeconds: self.elapsedSeconds)
                    }
                    self.checkMeetingEnd()
                }
            }
        }
    }

    /// Once a second while recording: ask whether to stop when the meeting
    /// looks over. Calls that stop on hang-up by themselves are left alone.
    private func checkMeetingEnd() {
        guard case .recording(let startedAt, let meeting, _) = recordingState else { return }
        let micRMS = isMicMuted ? 0 : micLevels.take()
        let systemRMS = systemLevels.take()
        if let meeting, meeting.isCall, autoStopCalls,
           CallApp.defaults.first(where: { $0.name == meeting.platform })?.hangUpIsDetectable == true {
            return
        }
        let appUsesMic = (callDetector?.latestClients ?? [])
            .contains { $0.isRunningInput && MeetingEndTracker.isMeetingApp($0) }
        if appUsesMic != loggedMeetingAppMic {
            loggedMeetingAppMic = appUsesMic
            Log.meetingEnd.notice("meeting app mic=\(appUsesMic, privacy: .public)")
        }
        guard let reason = meetingEndTracker.tick(meetingAppUsesMic: appUsesMic,
                                                  systemRMS: systemRMS,
                                                  micRMS: micRMS),
              promptOnMeetingEnd else { return }
        Log.meetingEnd.notice("meeting looks over: \(String(describing: reason), privacy: .public)")
        let name = meeting.map { $0.isCall ? $0.title : $0.platform } ?? "Meeting"
        LongRecordingNotifier.shared.postMeetingEndedPrompt(meetingName: name,
                                                            reason: reason,
                                                            recordingStart: startedAt)
    }

    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
    }

    // MARK: – Import path
    /// Enqueues an import job. Unlike recording, imports don't touch
    /// `recordingState` — they can be added to the queue while a recording is
    /// in progress or other jobs are processing.
    func importFile(url sourceURL: URL,
                    language: TranscriptionLanguage,
                    model: WhisperModel? = nil) async {
        let job = ProcessingJob(
            id: UUID(),
            title: sourceURL.lastPathComponent,
            input: .importFile(sourceURL: sourceURL),
            language: language,
            meeting: nil,
            sourceKind: .imported,
            importedName: sourceURL.lastPathComponent,
            replacingDocumentID: nil,
            modelOverride: model,
            stage: .queued,
            createdAt: Date()
        )
        enqueueJob(job)
    }

    // MARK: – Re-transcribe an existing document

    /// Enqueue a re-transcription of an existing document's stems with the
    /// given model. Preserves the title, clears the stale summary, and runs
    /// diarization fresh (speaker renames will be lost). No-op if the document
    /// has no voice stem on disk, or if a re-transcription is already in
    /// flight for this document.
    func retranscribe(documentID: String, with model: WhisperModel) {
        guard let doc = transcripts.first(where: { $0.id == documentID }) else { return }
        guard let voiceURL = TranscriptStore.shared.audioURL(for: doc) else {
            lastError = "Can't re-transcribe: audio file is missing."
            return
        }
        // Already queued or running? Leave it alone.
        if processingJobs.contains(where: { $0.replacingDocumentID == documentID }) { return }

        let systemURL = TranscriptStore.shared.systemAudioURL(for: doc)
        let job = ProcessingJob(
            id: UUID(),
            title: "\(doc.title) · \(model.shortName)",
            input: .liveStems(voiceURL: voiceURL,
                              systemURL: systemURL,
                              duration: doc.duration,
                              videoURL: TranscriptStore.shared.videoURL(for: doc),
                              videoStartOffset: doc.videoStartOffset),
            language: doc.language,
            meeting: nil,
            sourceKind: doc.sourceKind,
            importedName: doc.sourceKind == .imported ? doc.sourceURL : nil,
            replacingDocumentID: documentID,
            modelOverride: model,
            stage: .queued,
            createdAt: Date()
        )
        enqueueJob(job)
    }

    // MARK: – Processing queue

    private func enqueueJob(_ job: ProcessingJob) {
        processingJobs.append(job)
        startProcessingDrainIfNeeded()
    }

    private func startProcessingDrainIfNeeded() {
        guard processingTask == nil else { return }
        processingTask = Task { @MainActor [weak self] in
            while let self, let job = self.nextQueuedJob() {
                await self.processJob(job)
            }
            self?.processingTask = nil
        }
    }

    private func nextQueuedJob() -> ProcessingJob? {
        processingJobs.first(where: { $0.stage.isQueued })
    }

    private func updateJobStage(_ id: UUID, _ stage: ProcessingJob.Stage) {
        guard let idx = processingJobs.firstIndex(where: { $0.id == id }) else { return }
        processingJobs[idx].stage = stage
    }

    /// Run one job through decode (if needed) + WhisperKit + diarization.
    /// Runs on the main actor; the heavy work is performed inside
    /// `TranscriptionPipeline`, which uses its own actor-isolated engines, so
    /// the UI stays responsive.
    private func processJob(_ job: ProcessingJob) async {
        let jobID = job.id
        let language = job.language
        let meeting = job.meeting
        let sourceKind = job.sourceKind
        let importedName = job.importedName

        let voiceURL: URL
        let systemURL: URL?
        let duration: TimeInterval
        let progressOffset: Double

        let videoURL: URL?
        let videoStartOffset: TimeInterval?
        var recordingDate: Date? = nil   // imports only; live recordings use `date`

        // A new live recording (not a re-transcription) holds a claim on its
        // stem; release it once the outcome is visible either way. `defer`
        // so no exit path can leave the recording hidden until relaunch.
        var newRecordingVoiceURL: URL? = nil
        if case .liveStems(let v, _, _, _, _) = job.input, job.replacingDocumentID == nil {
            newRecordingVoiceURL = v
        }
        defer {
            if let newRecordingVoiceURL {
                claimedStems.remove(newRecordingVoiceURL.lastPathComponent)
                recoveringStems.remove(newRecordingVoiceURL.lastPathComponent)
            }
        }

        do {
            switch job.input {
            case .liveStems(let v, let s, let d, let video, let videoOffset):
                voiceURL = v
                systemURL = s
                duration = d
                videoURL = video
                videoStartOffset = videoOffset
                progressOffset = 0.0
            case .importFile(let src):
                updateJobStage(jobID, .running(progress: 0.0, stage: "Decoding audio"))
                let wavURL = try await MediaImporter.convertToMono16kWav(source: src) { [weak self] fraction in
                    Task { @MainActor in
                        self?.updateJobStage(jobID, .running(progress: fraction * 0.2,
                                                             stage: "Decoding audio"))
                    }
                }
                let dur = try await MediaImporter.duration(of: src)
                recordingDate = await MediaImporter.recordingDate(of: src)
                voiceURL = wavURL
                systemURL = nil
                duration = dur
                videoURL = nil
                videoStartOffset = nil
                progressOffset = 0.2
            }

            let model = job.modelOverride ?? selectedModel
            updateJobStage(jobID, .running(progress: progressOffset + 0.05,
                                           stage: model.isCloud ? "Preparing upload" : "Loading Whisper"))
            let pipeline = TranscriptionPipeline()
            let progress: (Double, String) -> Void = { [weak self] p, s in
                Task { @MainActor in
                    self?.updateJobStage(jobID, .running(
                        progress: progressOffset + (1.0 - progressOffset) * p,
                        stage: s))
                }
            }
            let prime = languagePrimes[language.rawValue] ?? ""
            let freshDoc = try await pipeline.run(voiceURL: voiceURL,
                                                  systemURL: systemURL,
                                                  duration: duration,
                                                  language: language,
                                                  model: model,
                                                  meeting: meeting,
                                                  sourceKind: sourceKind,
                                                  importedFileName: importedName,
                                                  initialPrompt: prime.isEmpty ? nil : prime,
                                                  wordReplacements: wordReplacements,
                                                  phraseHints: MAISegmenter.phraseHints(glossary: glossaryTerms,
                                                                                        replacements: wordReplacements),
                                                  progress: progress)

            // A call that rang or dropped without a conversation: no
            // transcript, no audio left behind.
            if let newRecordingVoiceURL, let meeting,
               EmptyCallFilter.isEmpty(isCall: meeting.isCall, duration: duration,
                                       segments: freshDoc.segments) {
                discardEmptyCall(meeting: meeting, duration: duration,
                                 words: EmptyCallFilter.wordCount(freshDoc.segments),
                                 files: [newRecordingVoiceURL, systemURL, videoURL].compactMap { $0 })
                processingJobs.removeAll { $0.id == jobID }
                return
            }

            // For re-transcription, preserve the existing document's identity
            // (id, title, date, audio filename, source) and overlay the fresh
            // transcription output (new model, segments, speakers, duration).
            // The stale summary is dropped — it was built against the old
            // segments and no longer matches.
            var docToSave: TranscriptDocument
            if let replaceID = job.replacingDocumentID,
               let existing = transcripts.first(where: { $0.id == replaceID }) {
                docToSave = Self.applyRetranscription(to: existing, from: freshDoc)
            } else {
                docToSave = freshDoc
                docToSave.recordedAt = recordingDate
                docToSave.recordingStartedAt = sourceKind == .live
                    ? MeetingLookup.startFromAudioFileName(voiceURL.lastPathComponent)
                    : recordingDate
            }
            if let videoURL {
                docToSave.videoFileName = videoURL.lastPathComponent
                docToSave.videoStartOffset = videoStartOffset
            }
            // Measure how much of the remote side actually made it into the
            // recording, so a capture that went deaf is labelled rather than
            // passed off as a complete meeting. Off the main actor: a
            // three-hour stem is ~350 MB to scan.
            if let systemURL {
                docToSave.systemAudioSilentFraction = await Task.detached(priority: .utility) {
                    SystemStemAnalyzer.silentFraction(of: systemURL)
                }.value
            }
            try TranscriptStore.shared.save(docToSave, audioSource: voiceURL)
            if let newRecordingVoiceURL {
                PendingRecordingStore.deleteSidecar(forVoiceURL: newRecordingVoiceURL)
            }
            await loadTranscripts()
            selectedTranscriptID = docToSave.id
            processingJobs.removeAll { $0.id == jobID }
            enqueueAutoFollowUp(for: docToSave.id)
            let savedID = docToSave.id
            Task { await self.compressRecording(documentID: savedID) }
        } catch {
            // Cloud-engine errors already carry actionable, self-contained
            // messages; prefixing them with "Transcription failed:" reads doubly framed.
            if error is ScribeEngine.ScribeError || error is MAITranscribeEngine.MAIError {
                lastError = error.localizedDescription
            } else {
                lastError = "Transcription failed: \(error.localizedDescription)"
            }
            // Drop the failed job from the queue so the drain continues.
            processingJobs.removeAll { $0.id == jobID }
            // The stems stay on disk as a pending recording, with the reason.
            if let newRecordingVoiceURL, let message = lastError {
                recordFailure(message, forVoiceURL: newRecordingVoiceURL,
                              language: language, meeting: meeting)
                await refreshPendingRecordings()
            }
        }
    }

    /// Delete the stems, video and sidecar of a call recording that held no
    /// conversation, and say so in place of the call's "Transcribing…" banner.
    private func discardEmptyCall(meeting: DetectedMeeting, duration: TimeInterval,
                                  words: Int, files: [URL]) {
        Log.pipeline.notice("discarding \(meeting.platform, privacy: .public) call without a conversation: \(Int(duration), privacy: .public)s, \(words, privacy: .public) words")
        if let voiceURL = files.first {
            PendingRecordingStore.deleteSidecar(forVoiceURL: voiceURL)
        }
        for file in files {
            try? FileManager.default.removeItem(at: file)
        }
        LongRecordingNotifier.shared.postEmptyCallDiscardedNotice(callName: meeting.title)
    }

    // MARK: – Pending (untranscribed) recordings

    /// Store a failed attempt's reason in the recording's sidecar, creating
    /// one for recordings made before sidecars existed.
    private func recordFailure(_ message: String, forVoiceURL voiceURL: URL,
                               language: TranscriptionLanguage, meeting: DetectedMeeting?) {
        var sidecar = PendingRecordingStore.readSidecar(forVoiceURL: voiceURL)
            ?? RecordingSidecar(
                title: meeting?.title ?? PendingRecording.fallbackTitle(
                    for: MeetingLookup.startFromAudioFileName(voiceURL.lastPathComponent) ?? Date()),
                language: language,
                startedAt: MeetingLookup.startFromAudioFileName(voiceURL.lastPathComponent) ?? Date(),
                meetingTitle: meeting?.title,
                meetingPlatform: meeting?.platform,
                meetingURL: meeting?.url
            )
        sidecar.lastError = message
        sidecar.lastErrorAt = Date()
        PendingRecordingStore.writeSidecar(sidecar, forVoiceURL: voiceURL)
    }

    /// Queue transcription of a recovered recording. Only ever called from
    /// the user's Transcribe action: recovered recordings never start on
    /// their own.
    func transcribePending(id: String, language: TranscriptionLanguage, model: WhisperModel? = nil) {
        guard let pending = visiblePendingRecordings.first(where: { $0.id == id }),
              !claimedStems.contains(pending.voiceFileName) else { return }
        // Claim synchronously so a double click can't queue it twice.
        claimedStems.insert(pending.voiceFileName)
        recoveringStems.insert(pending.voiceFileName)
        Task { await enqueueRecovered(pending, language: language, model: model) }
    }

    private func enqueueRecovered(_ pending: PendingRecording,
                                  language: TranscriptionLanguage,
                                  model: WhisperModel?) async {
        do {
            guard let stems = await Self.repairedStems(for: pending) else {
                throw WAVHeaderRepair.RepairError.noDataChunk
            }
            var videoURL: URL? = nil
            let offset = pending.sidecar?.videoStartOffset
            if let name = pending.videoFileName, offset != nil {
                let url = TranscriptStore.shared.recordingsDir.appendingPathComponent(name)
                if await ScreenRecorder.isPlayableVideo(url) { videoURL = url }
            }
            enqueueJob(ProcessingJob(
                id: UUID(),
                title: pending.title,
                input: .liveStems(voiceURL: stems.voice,
                                  systemURL: stems.system,
                                  duration: stems.duration,
                                  videoURL: videoURL,
                                  videoStartOffset: videoURL != nil ? offset : nil),
                language: language,
                meeting: pending.sidecar?.meeting,
                sourceKind: .live,
                importedName: nil,
                replacingDocumentID: nil,
                modelOverride: model,
                stage: .queued,
                createdAt: Date()
            ))
        } catch {
            claimedStems.remove(pending.voiceFileName)
            recoveringStems.remove(pending.voiceFileName)
            lastError = "Can't transcribe “\(pending.title)”: \(error.localizedDescription)"
        }
    }

    /// Fix the stems' headers (a crash mid-recording leaves them claiming zero
    /// samples) and measure the audio. Patches only the two size fields, in
    /// place and idempotently. Returns nil when the voice stem is unusable; a
    /// broken system stem is dropped rather than failing the recording.
    static func repairedStems(for pending: PendingRecording) async
        -> (voice: URL, system: URL?, duration: TimeInterval)? {
        let dir = TranscriptStore.shared.recordingsDir
        let voice = dir.appendingPathComponent(pending.voiceFileName)
        let system = pending.systemFileName.map { dir.appendingPathComponent($0) }
        return await Task.detached(priority: .userInitiated) {
            do {
                try WAVHeaderRepair.repairIfNeeded(at: voice)
                let file = try AVAudioFile(forReading: voice)
                let duration = Double(file.length) / file.fileFormat.sampleRate
                guard duration > 0 else { return nil }
                var usableSystem: URL? = nil
                if let system {
                    do {
                        try WAVHeaderRepair.repairIfNeeded(at: system)
                        usableSystem = system
                    } catch {
                        Log.recorder.error("recovered system stem unusable: \(error.localizedDescription, privacy: .public)")
                    }
                }
                return (voice, usableSystem, duration)
            } catch {
                Log.recorder.error("recovered voice stem unusable: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }.value
    }

    /// Delete a pending recording's stems, video and sidecar.
    func deletePendingRecording(id: String) {
        guard let pending = pendingRecordings.first(where: { $0.id == id }),
              !claimedStems.contains(pending.voiceFileName) else { return }
        PendingRecordingStore.delete(pending, in: TranscriptStore.shared.recordingsDir)
        pendingRecordings.removeAll { $0.id == id }
    }

    /// Build the document we'll save after re-transcribing `existing`. Keeps
    /// every "identity" field (id, title, date, stored audio, source) and
    /// everything the user may have edited, while adopting the fresh Whisper
    /// output (model, duration, speakers, segments). A handful of fields are
    /// `let`, so this has to be a field-by-field init rather than a mutation.
    private static func applyRetranscription(to existing: TranscriptDocument,
                                             from fresh: TranscriptDocument) -> TranscriptDocument {
        TranscriptDocument(
            id: existing.id,
            title: existing.title,
            date: existing.date,
            recordedAt: existing.recordedAt,
            duration: fresh.duration,
            language: fresh.language,
            modelShortName: fresh.modelShortName,
            sourceURL: existing.sourceURL,
            sourceKind: existing.sourceKind,
            tags: existing.tags,
            speakers: fresh.speakers,
            segments: fresh.segments,
            audioFileName: existing.audioFileName,
            videoFileName: existing.videoFileName,
            videoStartOffset: existing.videoStartOffset,
            summary: nil,
            summaryModelShortName: nil,
            summaryGeneratedAt: nil,
            webhookSentAt: existing.webhookSentAt,
            webhookContentHash: existing.webhookContentHash,
            recordingStartedAt: existing.recordingStartedAt,
            calendarLookup: existing.calendarLookup
        )
    }

    private func jobTitle(for meeting: DetectedMeeting?, startedAt: Date) -> String {
        if let meeting { return meeting.title }
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return "Recording — \(fmt.string(from: startedAt))"
    }

    // MARK: – Transcript deletion
    /// Remove the transcript from the library and delete all on-disk files
    /// (markdown, JSON, and paired WAV stems). If the deleted transcript was
    /// selected, clears the selection so the detail view returns to Record.
    func deleteTranscript(id: String) {
        guard let idx = transcripts.firstIndex(where: { $0.id == id }) else { return }
        let doc = transcripts[idx]
        TranscriptStore.shared.delete(doc)
        transcripts.remove(at: idx)
        if selectedTranscriptID == id {
            selectedTranscriptID = nil
        }
    }

    // MARK: – Recording files on disk

    /// Swap a transcribed recording's WAV stems for AAC copies. Runs after a
    /// successful transcription; any failure leaves the WAVs in use.
    func compressRecording(documentID: String) async {
        guard let doc = transcripts.first(where: { $0.id == documentID }),
              let voiceName = doc.audioFileName,
              RecordingCompressor.compressedName(for: voiceName) != nil else { return }
        let dir = TranscriptStore.shared.recordingsDir
        let result: RecordingCompressor.Result?
        do {
            result = try await Task.detached(priority: .utility) {
                try RecordingCompressor.compress(voiceFileName: voiceName, in: dir)
            }.value
        } catch {
            Log.recorder.error("compressing \(voiceName, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard let result else { return }
        // Commit only if nothing changed meanwhile: the transcript still
        // points at the same WAV, the WAV is still there (not deleted), and
        // no re-transcription is about to read it.
        guard let idx = transcripts.firstIndex(where: { $0.id == documentID }),
              transcripts[idx].audioFileName == voiceName,
              FileManager.default.fileExists(atPath: dir.appendingPathComponent(voiceName).path),
              !processingJobs.contains(where: { $0.replacingDocumentID == documentID }) else {
            result.discard()
            return
        }
        transcripts[idx].audioFileName = result.voiceFileName
        do {
            try TranscriptStore.shared.save(transcripts[idx], audioSource: nil)
        } catch {
            transcripts[idx].audioFileName = voiceName
            result.discard()
            Log.recorder.error("saving compressed \(voiceName, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        result.removeOriginals()
        Log.recorder.notice("compressed \(voiceName, privacy: .public) to \(result.voiceFileName, privacy: .public)")
    }

    /// Audio and video files of every transcribed recording, skipping any
    /// a queued or running re-transcription still needs.
    func transcribedRecordingFiles() -> [URL] {
        let busy = Set(processingJobs.compactMap(\.replacingDocumentID))
        let dir = TranscriptStore.shared.recordingsDir
        return transcripts
            .filter { !busy.contains($0.id) }
            .flatMap { TranscriptStore.recordingFiles(for: $0, in: dir) }
    }

    /// Bumped when recordings of existing transcripts are removed from disk,
    /// so an open transcript drops its now-missing player.
    private(set) var recordingFilesRevision = 0

    /// Permanently delete the recordings of every transcribed meeting. The
    /// transcripts, summaries and untranscribed recordings stay.
    func deleteTranscribedRecordings() async {
        let files = transcribedRecordingFiles()
        let failed = await Task.detached(priority: .userInitiated) {
            files.filter { (try? FileManager.default.removeItem(at: $0)) == nil }
        }.value
        recordingFilesRevision += 1
        Log.recorder.notice("deleted \(files.count - failed.count, privacy: .public) recording file(s) of transcribed meetings")
        if !failed.isEmpty {
            lastError = "Could not delete \(failed.count) recording file(s)."
        }
        await refreshPendingRecordings()
    }

    // MARK: – Transcript edits
    func renameTranscript(id: String, to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = transcripts.firstIndex(where: { $0.id == id }) else { return }
        transcripts[idx].title = trimmed
        try? TranscriptStore.shared.save(transcripts[idx], audioSource: nil)
    }

    /// Manually set (or clear, with nil) the recording date for a transcript.
    /// Re-sorts the list since `displayDate` drives ordering.
    func setRecordedAt(_ date: Date?, for id: String) {
        guard let idx = transcripts.firstIndex(where: { $0.id == id }) else { return }
        transcripts[idx].recordedAt = date
        try? TranscriptStore.shared.save(transcripts[idx], audioSource: nil)
        transcripts.sort { $0.displayDate > $1.displayDate }
    }

    func renameSpeaker(transcriptID: String, speakerID: Int, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let tIdx = transcripts.firstIndex(where: { $0.id == transcriptID }),
              let sIdx = transcripts[tIdx].speakers.firstIndex(where: { $0.id == speakerID }) else { return }
        transcripts[tIdx].speakers[sIdx].name = trimmed
        try? TranscriptStore.shared.save(transcripts[tIdx], audioSource: nil)
    }

    // MARK: – Tags
    func setTags(_ names: [String], for id: String) {
        guard let idx = transcripts.firstIndex(where: { $0.id == id }) else { return }
        let cleaned = dedupedTagNames(names)

        do {
            tagCatalog = try TagStore.shared.ensure(names: cleaned)
        } catch {
            lastError = "Could not update tags: \(error.localizedDescription)"
            return
        }

        let canonical = cleaned.map { canonicalTagName(for: $0) ?? $0 }
        guard transcripts[idx].tags != canonical else { return }
        transcripts[idx].tags = canonical
        try? TranscriptStore.shared.save(transcripts[idx], audioSource: nil)
    }

    func createTag(name: String, color: TagColor) {
        let cleaned = TagStore.cleanName(name)
        guard !cleaned.isEmpty else { return }
        let key = TagStore.key(for: cleaned)
        guard !tagCatalog.contains(where: { TagStore.key(for: $0.name) == key }) else { return }

        tagCatalog.append(Tag(name: cleaned, color: color))
        persistTagCatalog()
    }

    func recolorTag(name: String, to color: TagColor) {
        let key = TagStore.key(for: name)
        guard let idx = tagCatalog.firstIndex(where: { TagStore.key(for: $0.name) == key }) else { return }
        guard tagCatalog[idx].color != color else { return }
        tagCatalog[idx].color = color
        persistTagCatalog()
    }

    func renameTag(_ oldName: String, to newName: String) {
        let oldKey = TagStore.key(for: oldName)
        let cleanedNewName = TagStore.cleanName(newName)
        let newKey = TagStore.key(for: cleanedNewName)
        guard !oldKey.isEmpty, !newKey.isEmpty,
              let catalogIdx = tagCatalog.firstIndex(where: { TagStore.key(for: $0.name) == oldKey })
        else { return }

        if oldKey != newKey,
           tagCatalog.contains(where: { TagStore.key(for: $0.name) == newKey }) {
            lastError = "A tag named “\(cleanedNewName)” already exists."
            return
        }

        tagCatalog[catalogIdx].name = cleanedNewName
        persistTagCatalog()

        for idx in transcripts.indices {
            let renamed = transcripts[idx].tags.map { tagName in
                TagStore.key(for: tagName) == oldKey ? cleanedNewName : tagName
            }
            let deduped = dedupedTagNames(renamed)
            guard transcripts[idx].tags != deduped else { continue }
            transcripts[idx].tags = deduped
            try? TranscriptStore.shared.save(transcripts[idx], audioSource: nil)
        }
    }

    func deleteTag(name: String) {
        let key = TagStore.key(for: name)
        guard tagCatalog.contains(where: { TagStore.key(for: $0.name) == key }) else { return }
        tagCatalog.removeAll { TagStore.key(for: $0.name) == key }
        persistTagCatalog()

        for idx in transcripts.indices {
            let filtered = transcripts[idx].tags.filter { TagStore.key(for: $0) != key }
            guard transcripts[idx].tags != filtered else { continue }
            transcripts[idx].tags = filtered
            try? TranscriptStore.shared.save(transcripts[idx], audioSource: nil)
        }
    }

    func color(for name: String) -> TagColor {
        canonicalTag(for: name)?.color ?? .gray
    }

    func tagUsageCounts() -> [String: Int] {
        var counts: [String: Int] = [:]
        for doc in transcripts {
            for name in doc.tags {
                let canonical = canonicalTagName(for: name) ?? TagStore.cleanName(name)
                guard !canonical.isEmpty else { continue }
                counts[canonical, default: 0] += 1
            }
        }
        return counts
    }

    private func persistTagCatalog() {
        do {
            try TagStore.shared.save(tagCatalog)
            tagCatalog = try TagStore.shared.loadAll()
        } catch {
            lastError = "Could not save tags: \(error.localizedDescription)"
        }
    }

    private func dedupedTagNames(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for rawName in names {
            let name = TagStore.cleanName(rawName)
            guard !name.isEmpty else { continue }
            let key = TagStore.key(for: name)
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(name)
        }
        return result
    }

    private func canonicalTag(for name: String) -> Tag? {
        let key = TagStore.key(for: name)
        return tagCatalog.first(where: { TagStore.key(for: $0.name) == key })
    }

    private func canonicalTagName(for name: String) -> String? {
        canonicalTag(for: name)?.name
    }
}
