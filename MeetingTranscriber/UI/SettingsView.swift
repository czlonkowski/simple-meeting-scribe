import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                GeneralSettingsView()
            }
            Tab("Dictionary", systemImage: "character.book.closed") {
                DictionarySettingsView()
            }
            Tab("Tags", systemImage: "tag") {
                TagsSettingsView()
            }
            Tab("Summary", systemImage: "sparkles") {
                SummarySettingsView()
            }
            Tab("Integrations", systemImage: "paperplane") {
                IntegrationsSettingsView()
            }
        }
        .scenePadding()
        .frame(minWidth: 620, minHeight: 520)
    }
}

// MARK: – Integrations

private struct IntegrationsSettingsView: View {
    @Environment(AppState.self) private var appState

    private enum TestState: Equatable {
        case idle, sending, ok, failed(String)
    }
    @State private var testState: TestState = .idle
    @State private var testTask: Task<Void, Never>?

    private var urlWarning: String? {
        let raw = appState.webhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, WebhookStore.validatedURL(raw) == nil else { return nil }
        return "Use an https:// URL (http only for localhost)"
    }

    private var lookupURLWarning: String? {
        let raw = appState.meetingLookupURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, WebhookStore.validatedURL(raw) == nil else { return nil }
        return "Use an https:// URL (http only for localhost)"
    }

    var body: some View {
        Form {
            Section {
                TextField("Webhook URL", text: Binding(
                    get: { appState.webhookURL },
                    set: { appState.setWebhookURL($0); resetTest() }
                ), prompt: Text(verbatim: "https://n8n.example.com/webhook/…"))
                if let urlWarning {
                    Label(urlWarning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                TextField("Auth header name", text: Binding(
                    get: { appState.webhookHeaderName },
                    set: { appState.setWebhookHeaderName($0); resetTest() }
                ), prompt: Text(verbatim: WebhookStore.defaultHeaderName))
                SecureField("Auth header value", text: Binding(
                    get: { appState.webhookHeaderValue },
                    set: { appState.setWebhookHeaderValue($0); resetTest() }
                ), prompt: Text(verbatim: "Bearer …"))
                Toggle("Send new transcripts automatically", isOn: Binding(
                    get: { appState.autoSendToWebhook },
                    set: { appState.setAutoSendToWebhook($0) }
                ))
                .disabled(!appState.webhookConfig.isConfigured)
                HStack(spacing: Theme.space4) {
                    Button("Send test") {
                        startTest()
                    }
                    .buttonStyle(.pressable)
                    .disabled(!appState.webhookConfig.isConfigured || urlWarning != nil || testState == .sending)
                    testStatusView
                }
            } header: {
                Text("n8n webhook")
                    .font(Theme.sectionTitleFont)
            } footer: {
                Text("""
                    "Send to n8n" on a transcript POSTs JSON with the transcript, metadata, tags, \
                    speakers and summary. Deduplicate on transcript.id; contentHash changes when the \
                    content does. Automatic sending runs after the automatic summary, when that is on. \
                    Set the n8n Webhook node to respond immediately. The URL and \
                    header value are kept in the Keychain.
                    """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Look up the calendar event before summarizing", isOn: Binding(
                    get: { appState.meetingLookupEnabled },
                    set: { appState.setMeetingLookupEnabled($0) }
                ))
                TextField("Lookup webhook URL", text: Binding(
                    get: { appState.meetingLookupURL },
                    set: { appState.setMeetingLookupURL($0) }
                ), prompt: Text(verbatim: "https://n8n.example.com/webhook/…"))
                if let lookupURLWarning {
                    Label(lookupURLWarning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Meeting lookup")
                    .font(Theme.sectionTitleFont)
            } footer: {
                Text("""
                    Before each summary, POSTs the recording's start and end (event "meeting.lookup") and \
                    expects { "events": [...] } from your calendar. The matched event's title, attendees \
                    and description go to the speaker-naming and summary prompts. Uses the auth header \
                    above; waits at most 8 s and summarizes without it on failure.
                    """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var testStatusView: some View {
        switch testState {
        case .idle:
            EmptyView()
        case .sending:
            ProgressView().controlSize(.small)
        case .ok:
            Label("Webhook responded OK", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .lineLimit(3)
                .textSelection(.enabled)
        }
    }

    /// Editing the URL or header cancels a test in flight, so a result for
    /// the old settings never shows up next to the new ones.
    private func resetTest() {
        testTask?.cancel()
        testTask = nil
        testState = .idle
    }

    private func startTest() {
        testTask?.cancel()
        testState = .sending
        testTask = Task {
            let result: TestState
            do {
                try await appState.sendWebhookTest()
                result = .ok
            } catch {
                result = .failed(error.localizedDescription)
            }
            guard !Task.isCancelled else { return }
            testState = result
            testTask = nil
        }
    }
}

// MARK: – General

private struct GeneralSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    /// Shown when the selected cloud model has no key configured.
    private var missingKeyWarning: String? {
        switch appState.selectedModel {
        case .maiTranscribe2 where MAITranscribeEngine.transcribeURL(endpoint: appState.azureSpeechEndpoint) == nil:
            return "MAI-Transcribe-2 needs an Azure Speech endpoint (https://…)"
        case .maiTranscribe2 where appState.azureSpeechKey.isEmpty:
            return "MAI-Transcribe-2 needs an Azure Speech key"
        case .scribeV2 where appState.elevenLabsAPIKey.isEmpty:
            return "Scribe v2 needs an ElevenLabs API key"
        default:
            return nil
        }
    }

    var body: some View {
        @Bindable var state = appState

        Form {
            Section {
                Picker("Model", selection: Binding(
                    get: { appState.selectedModel },
                    set: { appState.setDefaultEngine($0) }
                )) {
                    ForEach(WhisperModel.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }
                Picker("Default language", selection: Binding(
                    get: { appState.defaultLanguage },
                    set: { appState.setDefaultLanguage($0) }
                )) {
                    ForEach(TranscriptionLanguage.allCases) { l in
                        Text("\(l.flag) \(l.displayName)").tag(l)
                    }
                }
                TextField("Azure Speech endpoint", text: Binding(
                    get: { appState.azureSpeechEndpoint },
                    set: { appState.setAzureSpeechEndpoint($0) }
                ), prompt: Text(verbatim: "https://<resource>.cognitiveservices.azure.com/"))
                SecureField("Azure Speech key", text: Binding(
                    get: { appState.azureSpeechKey },
                    set: { appState.setAzureSpeechKey($0) }
                ))
                SecureField("ElevenLabs API key", text: Binding(
                    get: { appState.elevenLabsAPIKey },
                    set: { appState.setElevenLabsAPIKey($0) }
                ))
                if let warning = missingKeyWarning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.caption)
                }
                Button("Run Setup Assistant…") {
                    openWindow(id: "main")
                    appState.isSetupPresented = true
                }
            } header: {
                Text("Transcription")
                    .font(Theme.sectionTitleFont)
            } footer: {
                Text("API keys are stored in the macOS Keychain. Cloud models upload the meeting audio: MAI-Transcribe-2 to your Azure Speech resource (in the EU, MAI-Transcribe is served from North Europe), Scribe v2 to ElevenLabs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Preferred microphone", selection: Binding(
                    get: { state.preferredInputDeviceUID ?? "" },
                    set: { state.setPreferredInputDeviceUID($0.isEmpty ? nil : $0) }
                )) {
                    Text("System Default").tag("")
                    if !state.availableInputDevices.isEmpty { Divider() }
                    ForEach(state.availableInputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                    if let uid = state.preferredInputDeviceUID, !uid.isEmpty,
                       !state.availableInputDevices.contains(where: { $0.uid == uid }) {
                        Divider()
                        Text("Not connected: \(uid)").tag(uid)
                    }
                }
                Toggle("Include system audio by default", isOn: $state.captureSystemAudio)
                Toggle("Record meeting screen by default", isOn: Binding(
                    get: { state.recordScreen },
                    set: { state.setRecordScreen($0) }
                ))
                Toggle("Record calls automatically", isOn: Binding(
                    get: { state.autoRecordCalls },
                    set: { state.setAutoRecordCalls($0) }
                ))
                .help("WhatsApp, iPhone calls answered on this Mac, Signal, Telegram, and native Zoom, Teams or Slack calls")
                Toggle("Stop when the call ends", isOn: Binding(
                    get: { state.autoStopCalls },
                    set: { state.setAutoStopCalls($0) }
                ))
                .help("WhatsApp and iPhone calls. Other call apps are stopped by hand.")
                Toggle("Ask to stop when a meeting ends", isOn: Binding(
                    get: { state.promptOnMeetingEnd },
                    set: { state.setPromptOnMeetingEnd($0) }
                ))
                .help("Google Meet, Teams, Zoom and other meetings: a notification with a Stop Recording button")
                Picker("Call language", selection: Binding(
                    get: { state.callLanguage },
                    set: { state.setCallLanguage($0) }
                )) {
                    ForEach(TranscriptionLanguage.allCases) { l in
                        Text("\(l.flag) \(l.displayName)").tag(l)
                    }
                }
            } header: {
                Text("Capture")
                    .font(Theme.sectionTitleFont)
            } footer: {
                Text("The preferred microphone is used whenever it is connected; otherwise recording follows the system default input. The mic menu on the Record screen overrides this for the current session only. Calls are detected when a call app uses the mic and speakers for a few seconds; with automatic recording off, you get a prompt instead. A WhatsApp or iPhone call recording stops by itself a few seconds after the call hangs up. For other meetings you get a notification with a Stop Recording button when the meeting app leaves the microphone or no one has spoken for 3 minutes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Transcripts folder") {
                    Button(TranscriptStore.shared.rootURL.path(percentEncoded: false)) {
                        NSWorkspace.shared.open(TranscriptStore.shared.rootURL)
                    }
                    .buttonStyle(.link)
                }
            } header: {
                Text("Storage")
                    .font(Theme.sectionTitleFont)
            }
            UpdateSettingsSection()
        }
        .formStyle(.grouped)
    }
}

private struct UpdateSettingsSection: View {
    @Environment(UpdateController.self) private var updates

    private var currentVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var body: some View {
        @Bindable var updates = updates

        Section {
            LabeledContent("Version", value: currentVersion)
            Toggle("Check for updates automatically", isOn: $updates.automaticallyChecksForUpdates)
            if let version = updates.pendingInstallVersion {
                Label("Version \(version) installs when the recording and transcription finish.", systemImage: "clock")
                    .foregroundStyle(.secondary)
            }
            Button("Check Now") { updates.checkForUpdates() }
                .disabled(!updates.canCheckForUpdates)
        } header: {
            Text("Updates")
                .font(Theme.sectionTitleFont)
        } footer: {
            Text(UpdateController.isEnabled
                 ? "Updates come from published GitHub Releases. Nothing installs during a recording or while transcripts are being made."
                 : "Updates are off in development builds.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!UpdateController.isEnabled)
    }
}

// MARK: – Dictionary

private struct DictionarySettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var language: TranscriptionLanguage = .english
    @State private var primeDraft: String = ""
    @State private var primeSavedHint: Bool = false

    // Replacement row editing
    @State private var selectedReplacementIDs: Set<UUID> = []
    @State private var newOriginal: String = ""
    @State private var newReplacement: String = ""

    var body: some View {
        Form {
            Section {
                Picker("Language", selection: $language) {
                    ForEach(TranscriptionLanguage.allCases) { l in
                        Text("\(l.flag) \(l.displayName)").tag(l)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                TextEditor(text: $primeDraft)
                    .font(.body)
                    .frame(minHeight: 80)
                    .padding(Theme.space3)
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radiusSmall)
                            .stroke(Color.primary.opacity(0.15))
                    )

                HStack {
                    Text("Style-primes Whisper for punctuation, casing, and diacritics. Also nudges it toward vocabulary it sees here — but don't rely on it for rare words; use Replacements below instead.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset to default") {
                        primeDraft = DictionaryStore.defaultPrimes[language.rawValue] ?? ""
                        appState.setPrime(primeDraft, for: language)
                        flashSaved()
                    }
                    .controlSize(.small)
                    .buttonStyle(.pressable)
                    Button(primeSavedHint ? "Saved ✓" : "Save prime") {
                        appState.setPrime(primeDraft, for: language)
                        flashSaved()
                    }
                    .controlSize(.small)
                    .buttonStyle(.pressable)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(primeDraft == appState.languagePrimes[language.rawValue])
                }
            } header: {
                Text("Prime")
                    .font(Theme.sectionTitleFont)
            }

            Section {
                Table(appState.wordReplacements, selection: $selectedReplacementIDs) {
                    TableColumn("") { entry in
                        Toggle("", isOn: Binding(
                            get: { entry.isEnabled },
                            set: { isOn in
                                var copy = entry
                                copy.isEnabled = isOn
                                appState.updateReplacement(copy)
                            }
                        ))
                        .labelsHidden()
                    }
                    .width(28)

                    TableColumn("Original (comma-separated)") { entry in
                        Text(entry.original).foregroundStyle(.primary)
                    }
                    TableColumn("Replacement") { entry in
                        Text(entry.replacement).foregroundStyle(.primary)
                    }
                }
                .frame(minHeight: 140)

                HStack(spacing: Theme.space4) {
                    TextField("Original, variants", text: $newOriginal)
                        .textFieldStyle(.roundedBorder)
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.tertiary)
                    TextField("Replacement", text: $newReplacement)
                        .textFieldStyle(.roundedBorder)
                    Button("Add") {
                        addReplacement()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.pressable)
                    .disabled(newOriginal.trimmingCharacters(in: .whitespaces).isEmpty ||
                              newReplacement.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button(role: .destructive) {
                        appState.removeReplacements(withIDs: selectedReplacementIDs)
                        selectedReplacementIDs.removeAll()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.pressable)
                    .disabled(selectedReplacementIDs.isEmpty)
                }
            } header: {
                Text("Replacements")
                    .font(Theme.sectionTitleFont)
            } footer: {
                Text("Applied case-insensitively after transcription with word-boundary matching. Comma-separate variants that should all map to the same replacement.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { loadPrime() }
        .onChange(of: language) { _, _ in loadPrime() }
    }

    private func loadPrime() {
        primeDraft = appState.languagePrimes[language.rawValue]
            ?? DictionaryStore.defaultPrimes[language.rawValue]
            ?? ""
    }

    private func addReplacement() {
        let original = newOriginal.trimmingCharacters(in: .whitespaces)
        let replacement = newReplacement.trimmingCharacters(in: .whitespaces)
        guard !original.isEmpty, !replacement.isEmpty else { return }
        appState.addReplacement(WordReplacement(original: original, replacement: replacement))
        newOriginal = ""
        newReplacement = ""
    }

    private func flashSaved() {
        primeSavedHint = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            primeSavedHint = false
        }
    }
}

// MARK: – Tags

private struct TagsSettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var newTagName: String = ""
    @State private var newTagColor: TagColor = .blue

    var body: some View {
        let usageCounts = appState.tagUsageCounts()

        Form {
            Section {
                if appState.tagCatalog.isEmpty {
                    Label("No tags yet", systemImage: "tag")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appState.tagCatalog) { tag in
                        TagSettingsRow(
                            tag: tag,
                            usageCount: usageCounts[tag.name] ?? 0
                        )
                    }
                }
            } header: {
                Text("Catalog")
                    .font(Theme.sectionTitleFont)
            }

            Section {
                HStack(spacing: Theme.space4) {
                    TextField("New tag", text: $newTagName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addTag)
                    TagColorMenu(color: newTagColor) { color in
                        newTagColor = color
                    }
                    Button("Add") {
                        addTag()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.pressable)
                    .disabled(!canAddTag)
                }
            } header: {
                Text("Add tag")
                    .font(Theme.sectionTitleFont)
            }
        }
        .formStyle(.grouped)
    }

    private var canAddTag: Bool {
        let name = TagStore.cleanName(newTagName)
        let key = TagStore.key(for: name)
        return !name.isEmpty &&
            !appState.tagCatalog.contains { TagStore.key(for: $0.name) == key }
    }

    private func addTag() {
        guard canAddTag else { return }
        appState.createTag(name: newTagName, color: newTagColor)
        newTagName = ""
    }
}

private struct TagSettingsRow: View {
    let tag: Tag
    let usageCount: Int

    @Environment(AppState.self) private var appState
    @State private var renameDraft: String

    init(tag: Tag, usageCount: Int) {
        self.tag = tag
        self.usageCount = usageCount
        _renameDraft = State(initialValue: tag.name)
    }

    var body: some View {
        HStack(spacing: 10) {
            TagColorMenu(color: tag.color) { color in
                appState.recolorTag(name: tag.name, to: color)
            }

            TextField("Tag name", text: $renameDraft)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)
                .onSubmit(commitRename)

            Button("Save") {
                commitRename()
            }
            .controlSize(.small)
            .buttonStyle(.pressable)
            .disabled(!canRename)

            Spacer()

            Text("\(usageCount) use\(usageCount == 1 ? "" : "s")")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button(role: .destructive) {
                appState.deleteTag(name: tag.name)
            } label: {
                Image(systemName: "trash")
            }
            .controlSize(.small)
            .buttonStyle(.pressable)
            .help("Delete tag and remove it from transcripts")
        }
        .onChange(of: tag.name) { _, newName in
            renameDraft = newName
        }
    }

    private var canRename: Bool {
        let name = TagStore.cleanName(renameDraft)
        let oldKey = TagStore.key(for: tag.name)
        let newKey = TagStore.key(for: name)
        guard !name.isEmpty, name != tag.name else { return false }
        return oldKey == newKey ||
            !appState.tagCatalog.contains { TagStore.key(for: $0.name) == newKey }
    }

    private func commitRename() {
        guard canRename else { return }
        appState.renameTag(tag.name, to: renameDraft)
    }
}

private struct TagColorMenu: View {
    let color: TagColor
    let onSelect: (TagColor) -> Void

    var body: some View {
        Menu {
            ForEach(TagColor.allCases, id: \.self) { option in
                Button {
                    onSelect(option)
                } label: {
                    HStack(spacing: Theme.space4) {
                        Image(systemName: "checkmark")
                            .opacity(option == color ? 1 : 0)
                        Circle()
                            .fill(option.swiftUIColor)
                            .frame(width: 10, height: 10)
                        Text(option.displayName)
                    }
                }
            }
        } label: {
            Circle()
                .fill(color.swiftUIColor)
                .frame(width: 18, height: 18)
                .overlay {
                    Circle()
                        .stroke(.secondary.opacity(0.35), lineWidth: 1)
                }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Change tag color")
    }
}

// MARK: – Summary

private struct SummarySettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var englishPromptDraft: String = ""
    @State private var polishPromptDraft: String = ""
    @State private var englishPromptSaved: Bool = false
    @State private var polishPromptSaved: Bool = false
    @State private var selectedGlossaryIDs: Set<UUID> = []
    @State private var newGlossaryTerm: String = ""
    @State private var newGlossaryDefinition: String = ""
    @State private var editingCloudModel: CloudModel?

    var body: some View {
        @Bindable var state = appState

        Form {
            Section {
                TextField("Your name", text: Binding(
                    get: { appState.userDisplayName },
                    set: { appState.setUserDisplayName($0) }
                ))
                .textFieldStyle(.roundedBorder)
            } header: {
                Text("Your name")
                    .font(Theme.sectionTitleFont)
            } footer: {
                Text("Used to deterministically replace the placeholder \"You\" speaker in transcripts when you summarize. Leave empty to keep \"You\" as-is.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                defaultModelPicker("English", language: .english)
                defaultModelPicker("Polish", language: .polish)
                Toggle("Summarize new transcripts automatically", isOn: Binding(
                    get: { appState.autoSummarize },
                    set: { appState.setAutoSummarize($0) }
                ))
            } header: {
                Text("Default model per language")
                    .font(Theme.sectionTitleFont)
            } footer: {
                Text("The matching model is used automatically based on the transcript's language. Automatic summaries skip local models that aren't downloaded yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                ForEach(LanguageModel.allCases) { model in
                    ModelLibraryRow(model: model)
                }
            } header: {
                Text("Model library")
                    .font(Theme.sectionTitleFont)
            } footer: {
                Text("Pre-download models so the first summary is instant. Files live under ~/Documents/huggingface/models/.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                ForEach(appState.cloudModels) { model in
                    CloudModelRow(model: model) {
                        editingCloudModel = model
                    }
                }
                Menu {
                    ForEach(CloudProvider.allCases) { provider in
                        Button(provider.displayName) {
                            editingCloudModel = CloudModel(provider: provider)
                        }
                    }
                } label: {
                    Label("Add Cloud Model…", systemImage: "plus")
                }
                .fixedSize()
            } header: {
                Text("Cloud models")
                    .font(Theme.sectionTitleFont)
            } footer: {
                Text("Azure OpenAI, OpenAI, Anthropic and OpenRouter. Summarizing with a cloud model sends the transcript to that service. Pick a model as a default above or per meeting next to the Summarize button. Keys are stored in the macOS Keychain, one per Azure resource or provider.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                VStack(alignment: .leading, spacing: Theme.space3) {
                    Text("English").font(.subheadline).foregroundStyle(.secondary)
                    TextEditor(text: $englishPromptDraft)
                        .font(.body)
                        .frame(minHeight: 64)
                        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall).stroke(Color.primary.opacity(0.15)))
                    HStack {
                        Spacer()
                        Button("Reset") {
                            englishPromptDraft = SummaryStore.defaultSystemPrompt(for: .english)
                            appState.setSystemPrompt(englishPromptDraft, for: .english)
                        }
                        .controlSize(.small)
                        .buttonStyle(.pressable)
                        Button(englishPromptSaved ? "Saved ✓" : "Save") {
                            appState.setSystemPrompt(englishPromptDraft, for: .english)
                            flash(\.englishPromptSaved)
                        }
                        .controlSize(.small)
                        .buttonStyle(.pressable)
                        .disabled(englishPromptDraft == appState.systemPromptEnglish)
                    }
                }
                VStack(alignment: .leading, spacing: Theme.space3) {
                    Text("Polish").font(.subheadline).foregroundStyle(.secondary)
                    TextEditor(text: $polishPromptDraft)
                        .font(.body)
                        .frame(minHeight: 64)
                        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall).stroke(Color.primary.opacity(0.15)))
                    HStack {
                        Spacer()
                        Button("Reset") {
                            polishPromptDraft = SummaryStore.defaultSystemPrompt(for: .polish)
                            appState.setSystemPrompt(polishPromptDraft, for: .polish)
                        }
                        .controlSize(.small)
                        .buttonStyle(.pressable)
                        Button(polishPromptSaved ? "Saved ✓" : "Save") {
                            appState.setSystemPrompt(polishPromptDraft, for: .polish)
                            flash(\.polishPromptSaved)
                        }
                        .controlSize(.small)
                        .buttonStyle(.pressable)
                        .disabled(polishPromptDraft == appState.systemPromptPolish)
                    }
                }
            } header: {
                Text("System prompts")
                    .font(Theme.sectionTitleFont)
            }

            Section {
                Table(appState.glossaryTerms, selection: $selectedGlossaryIDs) {
                    TableColumn("") { entry in
                        Toggle("", isOn: Binding(
                            get: { entry.isEnabled },
                            set: { isOn in
                                var copy = entry
                                copy.isEnabled = isOn
                                appState.updateGlossaryTerm(copy)
                            }
                        ))
                        .labelsHidden()
                    }
                    .width(28)

                    TableColumn("Term") { entry in
                        Text(entry.term).foregroundStyle(.primary)
                    }
                    TableColumn("Definition") { entry in
                        Text(entry.definition).foregroundStyle(.primary)
                    }
                }
                .frame(minHeight: 140)

                HStack(spacing: Theme.space4) {
                    TextField("Term", text: $newGlossaryTerm)
                        .textFieldStyle(.roundedBorder)
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.tertiary)
                    TextField("Short definition", text: $newGlossaryDefinition)
                        .textFieldStyle(.roundedBorder)
                    Button("Add") {
                        addGlossaryEntry()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.pressable)
                    .disabled(newGlossaryTerm.trimmingCharacters(in: .whitespaces).isEmpty ||
                              newGlossaryDefinition.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button(role: .destructive) {
                        appState.removeGlossaryTerms(withIDs: selectedGlossaryIDs)
                        selectedGlossaryIDs.removeAll()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.pressable)
                    .disabled(selectedGlossaryIDs.isEmpty)
                }
            } header: {
                Text("Glossary")
                    .font(Theme.sectionTitleFont)
            } footer: {
                Text("Domain terms with short definitions. When the per-summary toggle is on, enabled entries are injected into the LLM's system prompt so it interprets proper nouns and jargon correctly.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Unload current model") {
                    Task { await appState.unloadSummaryModel() }
                }
                .buttonStyle(.pressable)
                .help("Free the memory used by the currently resident summarization model.")
            } header: {
                Text("Runtime")
                    .font(Theme.sectionTitleFont)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            englishPromptDraft = appState.systemPromptEnglish
            polishPromptDraft  = appState.systemPromptPolish
        }
        .sheet(item: $editingCloudModel) { model in
            CloudModelEditor(model: model)
        }
    }

    /// Local models that support `language`, then every cloud model (they
    /// are multilingual).
    private func defaultModelPicker(_ title: String, language: TranscriptionLanguage) -> some View {
        Picker(title, selection: Binding(
            get: { appState.defaultSummaryModel(for: language) },
            set: { appState.setDefaultModel($0, for: language) }
        )) {
            ForEach(LanguageModel.allCases.filter { $0.supportedLanguages.contains(language) }) { m in
                Text(m.displayName).tag(SummaryModel.local(m))
            }
            if !appState.cloudModels.isEmpty {
                Divider()
                ForEach(appState.cloudModels) { m in
                    Text(appState.displayName(for: .cloud(m.id))).tag(SummaryModel.cloud(m.id))
                }
            }
        }
    }

    private func addGlossaryEntry() {
        let term = newGlossaryTerm.trimmingCharacters(in: .whitespaces)
        let definition = newGlossaryDefinition.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty, !definition.isEmpty else { return }
        appState.addGlossaryTerm(GlossaryTerm(term: term, definition: definition))
        newGlossaryTerm = ""
        newGlossaryDefinition = ""
    }

    private func flash(_ keyPath: ReferenceWritableKeyPath<SummarySettingsView, Bool>) {
        // Since this is a value-type view, we mutate state via the @State storage.
        // Trick: toggle via a Task that flips the matching @State.
        switch keyPath {
        case \SummarySettingsView.englishPromptSaved:
            englishPromptSaved = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                englishPromptSaved = false
            }
        case \SummarySettingsView.polishPromptSaved:
            polishPromptSaved = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                polishPromptSaved = false
            }
        default: break
        }
    }
}

private struct CloudModelRow: View {
    let model: CloudModel
    let edit: () -> Void
    @Environment(AppState.self) private var appState

    var body: some View {
        HStack(alignment: .center, spacing: Theme.space6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.displayName).font(.headline)
                Text("\(model.deployment) · \(model.hostLabel)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                Text("Reasoning: \(model.reasoningEffort.displayName)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            if !appState.hasAPIKey(for: model) {
                Label("No key", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.caption)
            }
            Button(action: edit) {
                Image(systemName: "pencil")
            }
            .controlSize(.small)
            .buttonStyle(.pressable)
            .help("Edit this model")
            Button(role: .destructive) {
                appState.deleteCloudModel(id: model.id)
            } label: {
                Image(systemName: "trash")
            }
            .controlSize(.small)
            .buttonStyle(.pressable)
            .help("Remove this model")
        }
        .padding(.vertical, Theme.space2)
    }
}

private struct ModelLibraryRow: View {
    let model: LanguageModel
    @Environment(AppState.self) private var appState

    var body: some View {
        HStack(alignment: .center, spacing: Theme.space6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.displayName).font(.headline)
                Text(model.repoID)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                Text(String(format: "~%.1f GB download · ~%.0f GB active",
                            model.approxDownloadGB, model.approxActiveMemoryGB))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer()

            switch appState.modelState(for: model) {
            case .notDownloaded:
                Button {
                    appState.downloadModel(model)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .controlSize(.small)
                .buttonStyle(.pressable)

            case .downloading(let fraction):
                VStack(alignment: .trailing, spacing: Theme.space2) {
                    ProgressView(value: fraction).frame(width: 120)
                    Text("\(Int(fraction * 100))%")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                Button {
                    appState.cancelDownload(model)
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .controlSize(.small)
                .buttonStyle(.pressable)

            case .downloaded:
                Label("Downloaded", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                Button(role: .destructive) {
                    appState.deleteModel(model)
                } label: {
                    Image(systemName: "trash")
                }
                .controlSize(.small)
                .buttonStyle(.pressable)
            }
        }
        .padding(.vertical, Theme.space2)
    }
}
