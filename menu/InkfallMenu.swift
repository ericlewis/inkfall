import SwiftUI

struct InkfallMenu: View {
    @ObservedObject var model: MenuModel
    @ObservedObject var companion: SkydiveCompanion
    @ObservedObject private var preview: ElevenLabsPreview
    @State private var editCloud = false
    @State private var folderError = false

    init(model: MenuModel, companion: SkydiveCompanion) {
        self.model = model
        self.companion = companion
        self.preview = model.preview
    }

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
            if editCloud {
                ElevenLabsPicker(model: model, preview: preview) { editCloud = false }
                    .padding(.vertical, 14)
            } else {
                settings
            }
            Divider()
            footer.padding(.vertical, 14)
        }
        .toggleStyle(.switch)
        .padding(.horizontal, 18)
        .frame(width: 354)
        .onAppear { model.refreshAdapters() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            model.refreshAdapters()
        }
        .alert("Couldn’t open the adapters folder.", isPresented: $folderError) { Button("OK") {} }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("speaker.wave.2", "Voice", model.selectedEngine) { voices }
            Divider().padding(.leading, 36)
            row("speaker.wave.1", "Fallback voice", model.usingFallback ? "In use now" : "If playback fails") {
                fallbackVoices
            }
            .help("Use a macOS voice when the preferred player fails. Reconnect to retry the preferred player.")
            if let range = model.selection.engine.speedRange {
                Divider().padding(.leading, 36)
                row("speedometer", "Speed", "Speaking rate") { ratePicker(range) }
            }
            if !model.selection.engine.options.isEmpty || model.selection.engine.supportsChunks {
                Divider().padding(.leading, 36)
                let detail = model.selection.engine.supportsChunks
                    ? (model.mode == "stream" ? "Stream chunks" : "Whole lines") : "Adapter settings"
                row("slider.horizontal.3", "Options", detail) { adapterOptions }
            }
            Divider().padding(.leading, 36)
            let barge = model.usingFallback || model.selection.engine.supportsBargeIn
            row("waveform.badge.minus", "Barge-in", barge ? "Stop speech on a new request" : "Unavailable for this voice") {
                Toggle("Barge-in", isOn: barge ? $model.bargeIn : .constant(false))
                    .labelsHidden().disabled(!barge)
            }
            Divider().padding(.leading, 36)
            row("person.wave.2", "Voice barge-in", model.voiceDetail) {
                Toggle("Voice barge-in", isOn: model.canUseVoiceBargeIn ? $model.voiceBargeIn : .constant(false))
                    .labelsHidden().disabled(!model.canUseVoiceBargeIn)
                    .accessibilityHint("Early stops require verified headphones. Speakers use new requests.")
                    .help("Experimental, for this launch. Use Skydive’s speaking indicator with verified headphones. Speakers and unknown outputs wait for a new request.")
            }
            Divider().padding(.leading, 36)
            row("link", "Auto-connect", "Connect when Skydive opens") {
                Toggle("Auto-connect", isOn: $model.autoConnect)
                    .labelsHidden()
                    .help("Also connect if one Skydive instance is already open.")
            }
            Divider().padding(.leading, 36)
            row("waveform.circle", "Show beside Skydive", "Follow the input bar") {
                Toggle("Show beside Skydive", isOn: $companion.enabled)
                    .labelsHidden()
                    .help("Click the waveform to open Inkfall controls.")
            }
            Divider().padding(.leading, 36)
            row("bell", "Notifications", "Errors and voice fallback") {
                Toggle("Notifications", isOn: Binding(
                    get: { model.alertsEnabled },
                    set: { enabled in Task { await model.setAlertsEnabled(enabled) } }
                ))
                .labelsHidden().disabled(model.requestingAlerts)
            }
            if !model.active {
                Label("Live capture uses LLDB and can pause or freeze Skydive.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 14)
            }
        }
    }

    private var footer: some View {
        let previewing = preview.activeID != nil
        return HStack {
            Button { model.stopSpeaking() } label: {
                Label(previewing ? "Stop Preview" : "Stop Speaking", systemImage: "stop.fill")
            }
            .disabled(!previewing && (!model.ready || model.muted))
            .help(previewing ? "Stop the sample and keep reply playback enabled." : "Silence this reply until the next request.")
            Spacer()
            Button("Quit Inkfall") {
                model.disconnect()
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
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
                        Circle().fill(model.ready ? model.muted || model.usingFallback ? Color.orange : .green : .secondary)
                            .frame(width: 6, height: 6)
                    }
                    Text(detail).foregroundStyle(.secondary).font(.caption)
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 0)
            control()
        }
        .frame(minHeight: header ? 66 : 58)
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

    private var adapterOptions: some View {
        Menu("Configure") {
            if model.selection.engine.supportsChunks {
                Toggle("Stream chunks", isOn: Binding(
                    get: { model.mode == "stream" }, set: model.setStreaming))
            }
            ForEach(model.selection.engine.options) { option in
                Menu(option.name) {
                    ForEach(option.choices) { value in
                        Button { model.setOption(option.id, value: value.id) } label: {
                            if model.selection.settings[option.id] == value.id {
                                Label(value.name, systemImage: "checkmark")
                            } else { Text(value.name) }
                        }
                    }
                }
            }
        }
        .controlSize(.regular)
        .fixedSize()
    }

    private func select(_ engine: SpeechEngine, modelID: String?, voice: String) {
        let speed = model.selection.engine == engine ? model.selection.speed : nil
        model.useModel(engine, model: modelID, voice: voice, speed: speed)
    }

    @ViewBuilder private func voiceChoices(_ engine: SpeechEngine, modelID: String?) -> some View {
        if engine.voices.isEmpty {
            Button("Use default voice") { select(engine, modelID: modelID, voice: "") }
        } else {
            ForEach(engine.voices) { voice in
                Button { select(engine, modelID: modelID, voice: voice.id) } label: {
                    voiceLabel("\(voice.name) (\(voice.id))", engine: engine, modelID: modelID, voice: voice.id)
                }
            }
        }
    }

    @ViewBuilder private func macVoices(fallback: Bool) -> some View {
        let groups = Dictionary(grouping: model.voices) { voice in
            let language = String(voice.locale.prefix(while: { $0 != "_" && $0 != "-" }))
            return Locale.current.localizedString(forLanguageCode: language)?.capitalized ?? language
        }
        ForEach(groups.keys.sorted(), id: \.self) { language in
            Menu(language) {
                ForEach(groups[language] ?? []) { voice in
                    Button {
                        if fallback { model.setFallback(voice.name) }
                        else { selectLocal(voice.name) }
                    } label: {
                        let title = "\(voice.name) · \(voice.locale)"
                        if fallback {
                            if model.fallbackVoice == voice.name { Label(title, systemImage: "checkmark") }
                            else { Text(title) }
                        } else {
                            voiceLabel(title, engine: .say, voice: voice.name)
                        }
                    }
                }
            }
        }
    }

    private var fallbackVoices: some View {
        Menu {
            Button("Off") { model.setFallback(nil) }
            Button("System Default") { model.setFallback("") }
            Divider()
            macVoices(fallback: true)
        } label: {
            Text(model.fallbackVoice.map { $0.isEmpty ? "System Default" : $0 } ?? "Off")
                .lineLimit(1).truncationMode(.middle)
        }
        .accessibilityLabel("Fallback voice")
        .controlSize(.regular)
        .frame(maxWidth: 162, alignment: .trailing)
    }

    private var voices: some View {
        Menu {
            Button("System Default") { selectLocal("") }
            Menu("Mac Voices") { macVoices(fallback: false) }
            let local = model.localEngines.filter { $0.directory == nil }
            if !local.isEmpty {
                Section("Local Models") {
                    ForEach(local) { engine in
                        ForEach(engine.models) { variant in
                            Menu(variant.name) { voiceChoices(engine, modelID: variant.id) }
                        }
                    }
                }
            }
            let installed = model.localEngines.filter { $0.directory != nil }
            if !installed.isEmpty {
                Section("Drop-in Adapters") {
                    ForEach(installed) { engine in
                        Menu("\(engine.name) (\(engine.id))") {
                            if engine.models.isEmpty {
                                voiceChoices(engine, modelID: nil)
                            } else {
                                ForEach(engine.models) { variant in
                                    Menu(variant.name) { voiceChoices(engine, modelID: variant.id) }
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
            Button("Open Adapters Folder…") {
                do {
                    try FileManager.default.createDirectory(at: AdapterCatalog.root, withIntermediateDirectories: true)
                    folderError = !NSWorkspace.shared.open(AdapterCatalog.root)
                } catch { folderError = true }
            }
        } label: {
            Text(verbatim: model.selectedVoice)
                .lineLimit(nil)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        // Let the native menu bezel grow with a wrapped title.
        .buttonBorderShape(.roundedRectangle)
        .accessibilityLabel("Voice")
        .accessibilityValue(Text(verbatim: model.selectedVoice))
        .help(model.selectedVoice)
        .controlSize(.regular)
        .frame(maxWidth: 162, alignment: .trailing)
        .padding(.vertical, 8)
    }

    @ViewBuilder private func voiceLabel(_ title: String, engine: SpeechEngine,
                                        modelID: String? = nil, voice: String) -> some View {
        let selected = model.selection
        if selected.engine == engine && selected.model == modelID && selected.voice == voice {
            Label(title, systemImage: "checkmark")
        } else { Text(title) }
    }

    private func ratePicker(_ range: ClosedRange<Double>) -> some View {
        let selection = model.selection
        let steps = Int((10 * range.lowerBound).rounded())...Int((10 * range.upperBound).rounded())
        return Picker("Speed", selection: Binding(
            get: { Int(((selection.speed ?? 1) * 10).rounded()) },
            set: { step in
                model.useModel(selection.engine, model: selection.model, voice: selection.voice, speed: Double(step) / 10)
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
    }

}
