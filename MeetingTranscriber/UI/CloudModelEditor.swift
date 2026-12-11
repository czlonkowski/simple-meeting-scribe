import SwiftUI

/// Add/edit sheet for one cloud model (Settings → Summary): an Azure OpenAI
/// deployment or a model on OpenAI, Anthropic or OpenRouter. Changes apply
/// only on Save; Test sends a tiny request with the values as typed, before
/// saving.
struct CloudModelEditor: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var draft: CloudModel
    @State private var apiKey: String = ""
    @State private var testState: TestState = .idle

    private enum TestState: Equatable {
        case idle
        case running
        case passed(String)
        case failed(String)
    }

    init(model: CloudModel) {
        _draft = State(initialValue: model)
    }

    private var provider: CloudProvider { draft.provider }

    private var isNew: Bool {
        appState.cloudModel(id: draft.id) == nil
    }

    private var hasStoredKey: Bool {
        appState.hasAPIKey(for: draft)
    }

    private var endpointIsValid: Bool {
        draft.chatURL != nil
    }

    private var canSave: Bool {
        endpointIsValid
            && !draft.deployment.trimmingCharacters(in: .whitespaces).isEmpty
            && (hasStoredKey || !apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private var keyPrompt: String {
        guard hasStoredKey else { return "Required" }
        return provider == .azure ? "Saved for this resource" : "Saved for \(provider.displayName)"
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Provider", selection: $draft.provider) {
                        ForEach(CloudProvider.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    if provider.usesCustomEndpoint {
                        TextField("Endpoint", text: $draft.endpoint,
                                  prompt: Text(verbatim: "https://<resource>.openai.azure.com/"))
                    }
                    TextField(provider.modelFieldLabel, text: $draft.deployment,
                              prompt: Text(verbatim: provider.modelPlaceholder))
                    TextField("Display name", text: $draft.name, prompt: Text("Optional"))
                    SecureField("API key", text: $apiKey, prompt: Text(keyPrompt))
                    Picker("Reasoning effort", selection: $draft.reasoningEffort) {
                        ForEach(provider.supportedEfforts) { effort in
                            Text(effort.displayName).tag(effort)
                        }
                    }
                    if provider.usesCustomEndpoint && !draft.endpoint.isEmpty && !endpointIsValid {
                        Label("The endpoint must be an https URL.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .font(.caption)
                    }
                } header: {
                    Text(isNew ? "Add Cloud Model" : "Edit Cloud Model")
                        .font(Theme.sectionTitleFont)
                } footer: {
                    Text(provider.editorHelp)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            HStack(spacing: Theme.space4) {
                Button("Test") { runTest() }
                    .disabled(!canSave || testState == .running)
                testStatus
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    appState.saveCloudModel(draft, apiKey: apiKey)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
            .padding(Theme.space8)
        }
        .frame(width: 540)
        .onChange(of: draft) { testState = .idle }
        .onChange(of: apiKey) { testState = .idle }
        .onChange(of: draft.provider) { _, newProvider in
            // A key typed for one provider must not be saved for another.
            apiKey = ""
            if !newProvider.supportedEfforts.contains(draft.reasoningEffort) {
                draft.reasoningEffort = newProvider.defaultEffort
            }
        }
    }

    @ViewBuilder
    private var testStatus: some View {
        switch testState {
        case .idle:
            EmptyView()
        case .running:
            ProgressView().controlSize(.small)
        case .passed(let reply):
            Label("Works — replied “\(reply.prefix(40))”", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.caption)
                .lineLimit(1)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
                .lineLimit(3)
                .help(message)
        }
    }

    private func runTest() {
        testState = .running
        let model = draft
        let key = apiKey
        Task {
            do {
                let reply = try await appState.testCloudModel(model, apiKey: key)
                testState = .passed(reply)
            } catch {
                testState = .failed(error.localizedDescription)
            }
        }
    }
}
