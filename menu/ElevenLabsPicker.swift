import SwiftUI

struct ElevenLabsPicker: View {
    @ObservedObject var model: MenuModel
    let close: () -> Void
    @State private var key = ""
    @State private var saved = false
    @State private var listKey: String?
    @State private var confirmRemoval = false
    @State private var query = ""
    @State private var manual = false
    @State private var manualID = ""
    @State private var selected: ElevenLabsVoice?
    @State private var voices: [ElevenLabsVoice] = []
    @State private var load: Task<Void, Never>?
    @State private var message: String?
    @FocusState private var searchFocused: Bool

    private var hasKey: Bool {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return saved || model.hasActiveKey }
        return value.utf8.count <= 4096 && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private var voiceID: String {
        manual ? manualID.trimmingCharacters(in: .whitespacesAndNewlines) : selected?.id ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("ElevenLabs").font(.headline)
                Spacer()
                Button(manual ? "Browse voices" : "Enter ID manually") {
                    manual.toggle()
                    searchFocused = false
                    cancelLoad()
                }
                .buttonStyle(.link)
                .disabled(load != nil)
            }
            HStack {
                SecureField(saved ? "Using saved key" : model.hasActiveKey ? "Using current key" : "API key", text: $key)
                    .onSubmit { if !manual && hasKey && load == nil { submit(.browse) } }
                    .onChange(of: key) {
                        cancelLoad()
                        listKey = nil
                        voices = []
                        selected = nil
                        query = ""
                    }
                if !manual {
                    Button(voices.isEmpty ? "Load Voices" : "Refresh") { submit(.browse) }
                        .disabled(!hasKey || load != nil)
                }
            }
            HStack {
                Text(saved ? "API key saved in Keychain" : "New keys save to Keychain automatically.")
                    .foregroundStyle(.secondary)
                if saved {
                    Spacer()
                    Button("Forget Key") { confirmRemoval = true }
                        .buttonStyle(.link)
                        .disabled(load != nil)
                }
            }
            .font(.caption)
            if manual {
                TextField("Voice ID", text: $manualID)
                    .disabled(load != nil)
            }
            if load != nil {
                ProgressView().controlSize(.small)
            } else if let message {
                Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if !manual && !voices.isEmpty {
                results
            }
            Text("Search stays on this Mac. Using a voice sends replies to ElevenLabs and may incur charges.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel", action: close)
                Spacer()
                Button("Use ElevenLabs") { submit(.apply) }
                .buttonStyle(.borderedProminent)
                .disabled(!hasKey || load != nil || SpeechEngine.elevenLabs.select(voice: voiceID) == nil)
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.regular)
        .task {
            do { saved = try await ElevenLabsKeychain.shared.contains() }
            catch { message = error.localizedDescription }
        }
        .alert("Forget the ElevenLabs key?", isPresented: $confirmRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Forget Key", role: .destructive) { submit(.remove) }
        } message: {
            Text("This removes Inkfall’s saved key from Keychain. If ElevenLabs is active, playback switches to macOS.")
        }
        .onDisappear { cancelLoad() }
    }

    private var results: some View {
        let matches = voices.filter { $0.matches(query) }
        return VStack(alignment: .leading, spacing: 6) {
            TextField("Search by name, language, accent or ID", text: $query)
                .focused($searchFocused)
                .onChange(of: query) {
                    if let selected, !selected.matches(query) { self.selected = nil }
                }
            ScrollView {
                LazyVStack(spacing: 2) {
                    if matches.isEmpty {
                        Text("No matching voices").foregroundStyle(.secondary).padding()
                    }
                    ForEach(matches) { voice in
                        let chosen = selected?.id == voice.id
                        Button {
                            selected = voice
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(voice.name).fontWeight(.medium)
                                    Text(detail(voice)).foregroundStyle(.secondary).font(.caption)
                                }
                                .lineLimit(1)
                                Spacer()
                                if chosen { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }
                            .padding(7)
                            .background(chosen ? Color.accentColor.opacity(0.12) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(voice.id)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
            }
            .frame(height: 144)
        }
    }

    private func detail(_ voice: ElevenLabsVoice) -> String {
        let labels = ["language", "accent", "gender"].compactMap { voice.labels[$0] }
        return (labels + ["…\(voice.id.suffix(6))"]).joined(separator: " · ")
    }

    private func cancelLoad() {
        load?.cancel()
        load = nil
        message = nil
    }

    private enum Action { case browse, apply, remove }

    private func submit(_ action: Action) {
        cancelLoad()
        load = Task { @MainActor in
            let store = ElevenLabsKeychain.shared
            defer { if !Task.isCancelled { load = nil } }
            do {
                if action == .remove {
                    try await store.remove()
                    if model.cloud { model.useLocal() }
                    key = ""
                    saved = false
                    listKey = nil
                    selected = nil
                    voices = []
                    manualID = ""
                    return
                }
                let entered = key.trimmingCharacters(in: .whitespacesAndNewlines)
                var credential = listKey ?? entered
                if credential.isEmpty && saved { credential = try await store.load() }
                try Task.checkCancellation()
                // Keep the old item if the account rejects a replacement key.
                // Manual ID entry also works with a synthesis-only key.
                let list = action == .browse ? try await model.fetchVoices(key: credential) : nil
                try Task.checkCancellation()
                if !entered.isEmpty && listKey == nil {
                    try await store.save(entered)
                    model.didSaveKey(entered)
                    try Task.checkCancellation()
                    saved = true
                }
                if let list {
                    listKey = credential
                    voices = list
                    query = ""
                    let currentID = selected?.id ?? (model.cloud ? model.selection.voice : "")
                    selected = list.first { $0.id == currentID }
                    if list.isEmpty { message = "No voices available. Try entering a voice ID." }
                    else { searchFocused = true }
                } else {
                    model.useElevenLabs(voice: voiceID, key: credential, name: manual ? nil : selected?.name)
                    if model.cloud && model.error == nil { close() }
                }
            } catch {
                guard !Task.isCancelled else { return }
                selected = nil
                message = error.localizedDescription
            }
        }
    }
}
