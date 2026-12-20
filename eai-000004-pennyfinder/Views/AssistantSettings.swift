import SwiftUI

/// The AI assistant's settings: the user's own Anthropic key, which model to use, and
/// whether it may read pages at the store. Shown in the Stores tab and from the assistant.
struct AssistantSettingsSection: View {
    @Environment(AppModel.self) private var model
    /// Shown in the sheet the assistant opens, which has its own title and is the way in.
    var inOwnSheet = false
    @AppStorage(AssistantModelChoice.settingKey) private var modelChoice = AssistantModelChoice.standard.rawValue
    @AppStorage(ShoppingAssistant.liveChecksKey) private var liveChecks = true
    /// The saved key with all but its end hidden. The key itself is never held in a view.
    @State private var saved = AssistantSettingsSection.savedMask()
    @State private var draft = ""
    @State private var problem: String?
    @State private var checking = false
    @State private var checkResult: ClaudeClient.KeyCheck?
    @State private var confirmingRemove = false

    static let consoleURL = URL(string: "https://console.anthropic.com/settings/keys")!

    /// What happens to the key and to what the user asks, in the one wording used for it.
    static let disclosure = "Your key is kept in this iPhone's Keychain and is sent only to Anthropic. When you ask the assistant, your request, what the app holds for your store and what it finds on the store's site for that request (item names, prices, stock, aisles, community reports and the items you track) go to Anthropic under your own account, and Anthropic bills that account for the use. Nothing is sent until you ask. Sample data never uses the key."

    private static func savedMask() -> String? {
        #if DEBUG
        if AssistantDebug.showsSavedKey { return "sk-ant-…demo" }
        #endif
        return APIKeyStore.read().map { APIKeyStore.masked($0) }
    }

    private var choice: AssistantModelChoice {
        AssistantModelChoice(rawValue: modelChoice) ?? .standard
    }

    var body: some View {
        Section {
            if let saved {
                LabeledContent {
                    Text(saved)
                        .monospaced()
                        .foregroundStyle(.secondary)
                } label: {
                    Label("Key saved", systemImage: "key.fill")
                }
                Button {
                    Task { await check() }
                } label: {
                    HStack {
                        Text("Check the key")
                        Spacer()
                        if checking { ProgressView() }
                    }
                }
                .disabled(checking)
                if let checkResult { checkLine(checkResult) }
                Button("Remove key", role: .destructive) { confirmingRemove = true }
            } else {
                SecureField("Anthropic API key", text: $draft)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(save)
                    .accessibilityLabel("Anthropic API key")
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Save key", action: save)
                    .disabled(APIKeyStore.clean(draft).isEmpty)
                Link(destination: Self.consoleURL) {
                    Label("Create a key in the Claude Console", systemImage: "arrow.up.right.square")
                }
            }
            // Not a `Picker`: its row showed the name and the note together, which broke
            // across two lines ("Claude Opus 5.5 ·" / "Recommended").
            NavigationLink {
                AssistantModelList(selection: $modelChoice)
            } label: {
                LabeledContent("Model", value: choice.name)
            }
            Toggle("Let it read the store's site", isOn: $liveChecks)
        } header: {
            // The sheet's own title already says "AI assistant".
            if !inOwnSheet { Text("AI assistant") }
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("Ask for a kind of item, or for the best things to check, and get a list to walk the store with.\(inOwnSheet ? "" : " Open it from the Deals tab.")")
                Text(Self.disclosure)
                Text("With the switch on, the assistant searches your store's own site for items the app's lists do not have, and the app then looks up where each item on the list is shelved. Up to \(ShoppingAssistant.pageLimit + ShoppingAssistant.placePageLimit) public pages per request, one at a time, the same way the app reads them itself. With it off, a list is made only from what the app already holds.")
            }
        }
        .confirmationDialog("Remove the saved key?", isPresented: $confirmingRemove, titleVisibility: .visible) {
            Button("Remove key", role: .destructive) {
                APIKeyStore.delete()
                saved = nil
                checkResult = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The key is deleted from this iPhone. It keeps working anywhere else you use it until you delete it in the Claude Console.")
        }
        .onChange(of: modelChoice) { checkResult = nil }
    }

    @ViewBuilder
    private func checkLine(_ result: ClaudeClient.KeyCheck) -> some View {
        switch result {
        case .works(let name):
            Label("The key works, and \(name) is available.", systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .modelUnavailable:
            Label("The key works, but \(choice.name) is not available to your account. Pick another model.", systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let why):
            Label(why, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func save() {
        problem = APIKeyStore.problem(with: draft)
        guard problem == nil else { return }
        guard APIKeyStore.save(draft) else {
            problem = "The key could not be saved to the Keychain. Unlock the phone and try again."
            return
        }
        // The typed key is not kept anywhere in the view once it is in the Keychain.
        draft = ""
        saved = Self.savedMask()
        checkResult = nil
    }

    private func check() async {
        guard let key = APIKeyStore.read() else {
            checkResult = .failed(ClaudeError.noKey.localizedDescription)
            return
        }
        checking = true
        checkResult = await ClaudeClient(apiKey: key, transport: model.assistant.transport).check(model: choice)
        checking = false
    }
}

/// The models to choose from, each with a line on what it is for.
private struct AssistantModelList: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: String

    var body: some View {
        List {
            Section {
                ForEach(AssistantModelChoice.allCases) { option in
                    Button {
                        selection = option.rawValue
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.name)
                                    .foregroundStyle(.primary)
                                Text(option.note)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            if option.rawValue == selection {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(option.rawValue == selection ? .isSelected : [])
                }
            } footer: {
                Text("Anthropic bills your account for what the model you pick uses.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Model")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The assistant's settings on their own, for opening from the assistant.
struct AssistantSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    #if DEBUG
    // `PF_ASSISTANT=models` opens the list of models, standing in for a tap on the row.
    @State private var showingModels = AssistantDebug.launchState == "models"
    @AppStorage(AssistantModelChoice.settingKey) private var modelChoice = AssistantModelChoice.standard.rawValue
    #endif

    var body: some View {
        NavigationStack {
            List {
                AssistantSettingsSection(inOwnSheet: true)
            }
            .listStyle(.insetGrouped)
            .navigationTitle("AI assistant")
            .navigationBarTitleDisplayMode(.inline)
            #if DEBUG
            .navigationDestination(isPresented: $showingModels) {
                AssistantModelList(selection: $modelChoice)
            }
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
