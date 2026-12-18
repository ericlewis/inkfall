import SwiftUI

struct InkfallMenu: View {
    @ObservedObject var model: MenuModel
    @State private var editCloud = false
    @State private var voiceID = ""
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("waveform", "Inkfall", model.status, header: true) {
                connection
            }
            if let error = model.error {
                Text(error).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 12)
            }
            Divider()
            row("speaker.wave.2", "Voice", model.selectedEngine) {
                voices
            }
            if editCloud { cloudForm.padding(.leading, 36).padding(.bottom, 14) }
            if let range = model.selection.engine.speedRange, let variant = model.selection.model {
                Divider().padding(.leading, 36)
                row("speedometer", "Speed", "Speaking rate") { ratePicker(range, variant) }
            }
            Divider().padding(.leading, 36)
            row("waveform.badge.minus", "Barge-in", "Stop speech on a new request") {
                Toggle("Barge-in", isOn: $model.bargeIn).labelsHidden()
            }
            Divider().padding(.leading, 36)
            row("link", "Auto-connect", "Connect when Skydive opens") {
                Toggle("Auto-connect", isOn: $model.autoConnect)
                    .labelsHidden()
                    .help("Also connect if one Skydive instance is already open.")
            }
            if !model.active {
                Label("Live capture uses LLDB and can pause or freeze Skydive.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 14)
            }
            Divider()
            HStack {
                Button { model.stopSpeaking() } label: {
                    Label("Stop Speaking", systemImage: "stop.fill")
                }
                .disabled(!model.ready || model.muted)
                .help("Silence this reply until the next request.")
                Spacer()
                Button("Quit Inkfall") {
                    model.disconnect()
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q")
            }
            .padding(.vertical, 14)
        }
        .toggleStyle(.switch)
        .padding(.horizontal, 18)
        .frame(width: 354)
    }

    private func row<Control: View>(_ icon: String, _ title: String, _ detail: String,
                                    header: Bool = false, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(header ? .system(size: 21, weight: .semibold) : .system(size: 16))
                .foregroundStyle(header ? Color(red: 0.96, green: 0.32, blue: 0.09) : .secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(header ? .system(size: 16, weight: .semibold) : .body.weight(.medium))
                HStack(spacing: 5) {
                    if header {
                        Circle().fill(model.ready ? model.muted ? Color.orange : .green : .secondary)
                            .frame(width: 6, height: 6)
                    }
                    Text(detail).foregroundStyle(.secondary).font(.caption)
                }
            }
            .fixedSize()
            Spacer(minLength: 0)
            control()
        }
        .frame(height: header ? 66 : 58)
    }


    @ViewBuilder private var connection: some View {
        if model.active {
            Button("Disconnect") { model.disconnect() }
        } else if model.pids.count > 1 {
            Menu("Connect") {
                ForEach(model.pids, id: \.self) { pid in
                    Button("Skydive \(String(pid))") { model.connect(pid: pid) }
                }
            }
            .fixedSize()
        } else {
            Button("Connect") {
                if let pid = model.pids.first { model.connect(pid: pid) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.pids.isEmpty)
        }
    }

    private var voices: some View {
        let groups = Dictionary(grouping: model.voices) { voice in
            let language = String(voice.locale.prefix(while: { $0 != "_" && $0 != "-" }))
            return Locale.current.localizedString(forLanguageCode: language)?.capitalized ?? language
        }
        return Menu {
            Button("System Default") { selectLocal("") }
            Menu("Mac Voices") {
                ForEach(groups.keys.sorted(), id: \.self) { language in
                    Menu(language) {
                        ForEach(groups[language] ?? []) { voice in
                            Button { selectLocal(voice.name) } label: {
                                voiceLabel("\(voice.name) · \(voice.locale)", engine: .say, voice: voice.name)
                            }
                        }
                    }
                }
            }
            if !model.localEngines.isEmpty {
                Section("Local Models") {
                    ForEach(model.localEngines) { engine in
                        ForEach(engine.models) { variant in
                            Menu(variant.name) {
                                ForEach(engine.voices) { voice in
                                    Button {
                                        let speed = model.selection.engine == engine ? model.selection.speed : nil
                                        model.useModel(engine, model: variant.id, voice: voice.id, speed: speed)
                                        editCloud = false
                                        key = ""
                                    } label: {
                                        voiceLabel("\(voice.name) (\(voice.id))", engine: engine,
                                                   modelID: variant.id, voice: voice.id)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Divider()
            Button(model.cloud ? "Change ElevenLabs Voice…" : "ElevenLabs…") {
                editCloud = true
            }
        } label: {
            Text(model.selectedVoice)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .accessibilityLabel("Voice")
        .help(model.selectedVoice)
        .controlSize(.regular)
        .frame(maxWidth: 162, alignment: .trailing)
    }

    @ViewBuilder private func voiceLabel(_ title: String, engine: SpeechEngine,
                                        modelID: String? = nil, voice: String) -> some View {
        let selected = model.selection
        if selected.engine == engine && selected.model == modelID && selected.voice == voice {
            Label(title, systemImage: "checkmark")
        } else { Text(title) }
    }

    private func ratePicker(_ range: ClosedRange<Double>, _ variant: String) -> some View {
        let selection = model.selection
        let steps = Int((10 * range.lowerBound).rounded())...Int((10 * range.upperBound).rounded())
        return Picker("Speed", selection: Binding(
            get: { Int(((selection.speed ?? 1) * 10).rounded()) },
            set: { step in
                model.useModel(selection.engine, model: variant, voice: selection.voice, speed: Double(step) / 10)
            }
        )) {
            ForEach(steps, id: \.self) { step in
                Text("\(Double(step) / 10, specifier: "%.1f")×").tag(step)
            }
        }
        .labelsHidden()
        .controlSize(.regular)
        .fixedSize()
    }

    private func selectLocal(_ voice: String) {
        model.localVoice = voice
        editCloud = false
        key = ""
    }

    private var cloudForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("ElevenLabs voice ID", text: $voiceID)
            SecureField("API key", text: $key)
            Text("ElevenLabs receives each line for speech. Charges may apply. The key stays in memory only.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { key = ""; editCloud = false }
                Button("Use ElevenLabs") {
                    model.useElevenLabs(voice: voiceID, key: key)
                    if model.cloud && model.error == nil { key = ""; editCloud = false }
                }
                .buttonStyle(.borderedProminent)
                .disabled(voiceID.isEmpty || key.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.regular)
    }
}
