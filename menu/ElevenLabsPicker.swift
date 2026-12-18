import SwiftUI

struct ElevenLabsPicker: View {
    @ObservedObject var model: MenuModel
    let close: () -> Void
    @State private var key = ""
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
        if value.isEmpty { return model.cloud }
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
            }
            HStack {
                SecureField(model.cloud ? "Using current key" : "API key", text: $key)
                    .onSubmit { if !manual && hasKey { fetch() } }
                    .onChange(of: key) {
                        cancelLoad()
                        voices = []
                        selected = nil
                        query = ""
                    }
                if !manual {
                    Button(voices.isEmpty ? "Load Voices" : "Refresh", action: fetch)
                        .disabled(!hasKey || load != nil)
                }
            }
            if manual {
                TextField("Voice ID", text: $manualID)
            } else if load != nil {
                ProgressView("Loading voices…").controlSize(.small)
            } else if let message {
                Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if !voices.isEmpty {
                results
            }
            Text("Loading voices uses your key. Search stays on this Mac. Using a voice sends replies to ElevenLabs and may incur charges.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel", action: close)
                Spacer()
                Button("Use ElevenLabs") {
                    model.useElevenLabs(voice: voiceID, key: key, name: manual ? nil : selected?.name)
                    if model.cloud && model.error == nil { close() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!hasKey || load != nil || SpeechEngine.elevenLabs.select(voice: voiceID) == nil)
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.regular)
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

    private func fetch() {
        cancelLoad()
        load = Task { @MainActor in
            do {
                let list = try await model.fetchVoices(key: key)
                guard !Task.isCancelled else { return }
                voices = list
                query = ""
                selected = list.first { $0.id == (selected?.id ?? (model.cloud ? model.selection.voice : "")) }
                if list.isEmpty { message = "No voices available. Try entering a voice ID." }
                else { searchFocused = true }
            } catch {
                guard !Task.isCancelled else { return }
                selected = nil
                message = error.localizedDescription
            }
            load = nil
        }
    }
}
