import SwiftUI

#if SWIFT_PACKAGE
    import InkfallCore
#endif

struct ElevenLabsPicker: View {
    var model: MenuModel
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
    @State private var pendingAction: PendingAction?
    @State private var message: String?
    @FocusState private var searchFocused: Bool
    @Environment(\.appearsActive) private var appearsActive

    private enum Action { case browse, apply, remove }

    private struct PendingAction: Equatable {
        let id = UUID()
        let kind: Action
    }

    private var isLoading: Bool { pendingAction != nil }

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
                .disabled(isLoading)
            }
            HStack {
                SecureField(
                    saved ? "Using saved key" : model.hasActiveKey ? "Using current key" : "API key", text: $key
                )
                .onSubmit { if !manual && hasKey && !isLoading { submit(.browse) } }
                .onChange(of: key) {
                    cancelLoad()
                    listKey = nil
                    voices = []
                    selected = nil
                    query = ""
                }
                if !manual {
                    Button(voices.isEmpty ? "Load Voices" : "Refresh") { submit(.browse) }
                        .disabled(!hasKey || isLoading)
                }
            }
            HStack {
                Text(saved ? "API key saved in Keychain" : "New keys save to Keychain automatically.")
                    .foregroundStyle(.secondary)
                if saved {
                    Spacer()
                    Button("Forget Key") {
                        model.preview.stop()
                        confirmRemoval = true
                    }
                    .buttonStyle(.link)
                    .disabled(isLoading)
                }
            }
            .font(.caption)
            if manual {
                TextField("Voice ID", text: $manualID)
                    .disabled(isLoading)
            }
            if isLoading {
                ProgressView().controlSize(.small)
            } else if let message {
                Text(message)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !manual && !voices.isEmpty {
                results
            }
            Text(
                model.speaking
                    ? "Previews are unavailable during reply playback. Using ElevenLabs may incur charges."
                    : "Previews play recorded samples. Using a voice sends replies to ElevenLabs and may incur charges."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel", role: .cancel) {
                    cancelLoad()
                    close()
                }
                Spacer()
                Button("Use ElevenLabs") { submit(.apply) }
                    .buttonStyle(.glassProminent)
                    .disabled(!hasKey || isLoading || SpeechEngine.elevenLabs.select(voice: voiceID) == nil)
            }
        }
        .pickerFieldStyle()
        .controlSize(.regular)
        .task {
            do { saved = try await ElevenLabsKeychain.shared.contains() } catch { message = error.localizedDescription }
        }
        .task(id: pendingAction) {
            guard let action = pendingAction else { return }
            await perform(action)
        }
        .alert("Forget the ElevenLabs key?", isPresented: $confirmRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Forget Key", role: .destructive) { submit(.remove) }
        } message: {
            Text("This removes Inkfall’s saved key from Keychain. If ElevenLabs is active, playback switches to macOS.")
        }
        .onDisappear { model.preview.stop() }
        .onChange(of: appearsActive) { _, active in
            if !active { model.preview.stop() }
        }
    }

    private var results: some View {
        let matches = voices.filter { $0.matches(query) }
        return VStack(alignment: .leading, spacing: 6) {
            TextField("Search by name, language, accent or ID", text: $query)
                .searchFieldBorder()
                .focused($searchFocused)
                .onChange(of: query) { _, newQuery in
                    if let selected, !selected.matches(newQuery) { self.selected = nil }
                    if let activeID = model.preview.activeID,
                        !voices.contains(where: { $0.id == activeID && $0.matches(newQuery) })
                    {
                        model.preview.stop()
                    }
                }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(matches) { voice in
                        VoiceRow(
                            voice: voice,
                            preview: model.preview,
                            isSelected: selected?.id == voice.id,
                            isReplyPlaying: model.speaking
                        ) {
                            if model.preview.activeID != voice.id { model.preview.stop() }
                            selected = voice
                        }
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .overlay {
                if matches.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .controlSize(.small)
                }
            }
            .frame(height: 144)
        }
    }

    private func cancelLoad() {
        model.preview.stop()
        pendingAction = nil
        message = nil
    }

    private func submit(_ kind: Action) {
        cancelLoad()
        pendingAction = PendingAction(kind: kind)
    }

    private func perform(_ action: PendingAction) async {
        let store = ElevenLabsKeychain.shared
        defer {
            if pendingAction == action { pendingAction = nil }
        }
        do {
            if action.kind == .remove {
                try await model.forgetElevenLabsKey { try await store.remove() }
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
            let list = action.kind == .browse ? try await model.fetchVoices(key: credential) : nil
            try Task.checkCancellation()
            if !entered.isEmpty && listKey == nil {
                if try await store.save(entered, compareSaved: model.usingElevenLabs && !model.hasActiveKey) {
                    model.didSaveKey(entered)
                }
                try Task.checkCancellation()
                saved = true
            }
            if let list {
                listKey = credential
                voices = list
                query = ""
                let currentID = selected?.id ?? (model.usingElevenLabs ? model.selection.voice : "")
                selected = list.first { $0.id == currentID }
                if list.isEmpty {
                    message = "No voices available. Try entering a voice ID."
                } else {
                    searchFocused = true
                }
            } else {
                model.useElevenLabs(voice: voiceID, key: credential, name: manual ? nil : selected?.name)
                if model.usingElevenLabs && model.error == nil { close() }
            }
        } catch {
            guard !Task.isCancelled else { return }
            selected = nil
            message = error.localizedDescription
        }
    }
}

private struct VoiceRow: View {
    let voice: ElevenLabsVoice
    var preview: ElevenLabsPreview
    let isSelected: Bool
    let isReplyPlaying: Bool
    let onSelect: () -> Void

    private var detail: String {
        let labels = ["language", "accent", "gender"].compactMap { voice.labels[$0] }
        return (labels + ["…\(voice.id.suffix(6))"]).joined(separator: " · ")
    }

    var body: some View {
        let active = preview.activeID == voice.id
        let unavailable = voice.previewURL == nil
        let action =
            unavailable
            ? "No preview available" : isReplyPlaying ? "Reply playing" : active ? "Stop preview" : "Preview"

        HStack(spacing: 6) {
            Button {
                preview.toggle(voice)
            } label: {
                Group {
                    if preview.state == .loading(voice.id) {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: active ? "stop.circle.fill" : "play.circle")
                            .font(.system(size: 19))
                            .foregroundStyle(active ? Color.accentColor : .secondary)
                            .contentTransition(.symbolEffect(.replace.magic(fallback: .replace)))
                    }
                }
                .frame(width: 28, height: 32)
                .contentShape(.rect)
            }
            .disabled(unavailable || isReplyPlaying)
            .help(action)
            .accessibilityLabel("\(action) · \(voice.name)")

            Button(action: onSelect) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(voice.name).fontWeight(.medium)
                        if preview.state == .failed(voice.id) {
                            Text("Preview unavailable · Retry with Play")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(detail)
                                .foregroundStyle(.secondary)
                                .font(.caption)
                        }
                    }
                    .lineLimit(1)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Color.accentColor)
                            .transition(.symbolEffect(.drawOn))
                    }
                }
                .contentShape(.rect)
            }
            .help(voice.id)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            isSelected ? Color.accentColor.opacity(0.12) : .clear,
            in: .rect(corners: .concentric(minimum: 6), isUniform: true)
        )
    }
}

extension View {
    @ViewBuilder
    fileprivate func pickerFieldStyle() -> some View {
        if #available(macOS 27.0, *) {
            textFieldStyle(.bordered)
                .textInputBorderShape(.roundedRectangle)
        } else {
            textFieldStyle(.roundedBorder)
        }
    }

    @ViewBuilder
    fileprivate func searchFieldBorder() -> some View {
        if #available(macOS 27.0, *) {
            textInputBorderShape(.capsule)
        } else {
            self
        }
    }
}
