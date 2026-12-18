import SwiftUI

#if SWIFT_PACKAGE
    import InkfallCore
#endif

struct InkfallMenu: View {
    var model: MenuModel
    @State private var editElevenLabs = false
    @State private var folderError = false
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuHeader(model: model)
            if let error = model.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 12)
            }
            Divider()
            if editElevenLabs {
                ElevenLabsPicker(model: model) { editElevenLabs = false }
                    .padding(.vertical, 14)
            } else {
                SettingsSection(
                    model: model,
                    onEditElevenLabs: { editElevenLabs = true },
                    onFolderError: { folderError = true }
                )
            }
            Divider()
            MenuFooter(model: model)
                .padding(.vertical, 14)
        }
        .padding(.horizontal, 18)
        .frame(width: 354)
        .onChange(of: appearsActive, initial: true) { _, active in
            if active { model.refreshAdapters() }
        }
        .alert("Couldn’t open the adapters folder.", isPresented: $folderError) {
            Button("OK") {}
        }
    }
}

private struct MenuHeader: View {
    var model: MenuModel

    private var statusColor: Color {
        guard model.ready else { return .secondary }
        return model.muted || model.usingFallback ? .orange : .green
    }

    var body: some View {
        MenuRow(
            icon: "waveform",
            title: "Inkfall",
            detail: model.status,
            header: true,
            statusColor: statusColor,
            isSpeaking: model.speaking
        ) {
            ConnectionControl(model: model)
        }
    }
}

private struct SettingsSection: View {
    @Bindable var model: MenuModel
    let onEditElevenLabs: () -> Void
    let onFolderError: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuRow(icon: "speaker.wave.2", title: "Voice", detail: model.selectedEngine) {
                VoiceMenu(model: model, onEditElevenLabs: onEditElevenLabs, onFolderError: onFolderError)
            }
            Divider().padding(.leading, 36)
            MenuRow(
                icon: "speaker.wave.1",
                title: "Fallback voice",
                detail: model.usingFallback ? "In use now" : "If playback fails"
            ) {
                FallbackVoiceMenu(model: model)
            }
            .help("Use a macOS voice when the preferred player fails. Reconnect to retry the preferred player.")
            if let range = model.selection.engine.speedRange {
                Divider().padding(.leading, 36)
                MenuRow(icon: "speedometer", title: "Speed", detail: "Speaking rate") {
                    SpeedPicker(model: model, range: range)
                }
            }
            if !model.selection.engine.options.isEmpty || model.selection.engine.supportsChunks {
                Divider().padding(.leading, 36)
                let detail =
                    model.selection.engine.supportsChunks
                    ? (model.mode == "stream" ? "Stream chunks" : "Whole lines") : "Adapter settings"
                MenuRow(icon: "slider.horizontal.3", title: "Options", detail: detail) {
                    AdapterOptionsMenu(model: model)
                }
            }
            Divider().padding(.leading, 36)
            let barge = model.usingFallback || model.selection.engine.supportsBargeIn
            MenuRow(
                icon: "waveform.badge.minus",
                title: "Barge-in",
                detail: barge ? "Stop speech on a new request" : "Unavailable for this voice"
            ) {
                Toggle("Barge-in", isOn: barge ? $model.bargeIn : .constant(false))
                    .toggleStyle(.switch)
                    .labelsVisibility(.hidden)
                    .disabled(!barge)
            }
            Divider().padding(.leading, 36)
            MenuRow(icon: "person.wave.2", title: "Voice barge-in", detail: model.voiceBargeInDetail) {
                Toggle("Voice barge-in", isOn: model.canUseVoiceBargeIn ? $model.voiceBargeIn : .constant(false))
                    .toggleStyle(.switch)
                    .labelsVisibility(.hidden)
                    .disabled(!model.canUseVoiceBargeIn)
                    .accessibilityHint("Early stops require verified headphones. Speakers use new requests.")
                    .help(
                        "Experimental, for this launch. Use Skydive’s speaking indicator with verified headphones. Speakers and unknown outputs wait for a new request."
                    )
            }
            Divider().padding(.leading, 36)
            MenuRow(icon: "link", title: "Auto-connect", detail: "Connect when Skydive opens") {
                Toggle("Auto-connect", isOn: $model.autoConnect)
                    .toggleStyle(.switch)
                    .labelsVisibility(.hidden)
                    .help("Also connect if one Skydive instance is already open.")
            }
            Divider().padding(.leading, 36)
            MenuRow(icon: "bell", title: "Notifications", detail: "Errors and voice fallback") {
                Toggle(
                    "Notifications",
                    isOn: Binding(
                        get: { model.alertsEnabled },
                        set: { enabled in Task { await model.setAlertsEnabled(enabled) } }
                    )
                )
                .toggleStyle(.switch)
                .labelsVisibility(.hidden)
                .disabled(model.requestingAlerts)
            }
            if !model.active {
                Label(
                    "Live capture uses LLDB and can pause or freeze Skydive.", systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)
            }
        }
    }
}

private struct MenuFooter: View {
    var model: MenuModel

    var body: some View {
        let previewing = model.preview.activeID != nil
        HStack {
            Button(previewing ? "Stop Preview" : "Stop Speaking", systemImage: "stop.fill") {
                model.stopSpeaking()
            }
            .disabled(!previewing && (!model.ready || model.muted))
            .help(
                previewing
                    ? "Stop the sample and keep reply playback enabled." : "Silence this reply until the next request.")
            Spacer()
            Button("Quit Inkfall") {
                model.disconnect()
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}

private struct MenuRow<Control: View>: View {
    let icon: String
    let title: String
    let detail: String
    var header = false
    var statusColor: Color? = nil
    var isSpeaking = false
    @ContentBuilder let control: Control

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(header ? .system(size: 21, weight: .semibold) : .system(size: 16))
                .foregroundStyle(header ? Color(red: 0.96, green: 0.32, blue: 0.09) : .secondary)
                .symbolEffect(.variableColor.iterative, isActive: isSpeaking)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(header ? .system(size: 16, weight: .semibold) : .body.weight(.medium))
                HStack(spacing: 5) {
                    if let statusColor {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                    }
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 0)
            control
        }
        .frame(minHeight: header ? 66 : 58)
    }
}

private struct ConnectionControl: View {
    var model: MenuModel

    var body: some View {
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
            .buttonStyle(.glassProminent)
            .disabled(model.pids.isEmpty)
        }
    }
}

private struct AdapterOptionsMenu: View {
    var model: MenuModel

    var body: some View {
        Menu("Configure") {
            if model.selection.engine.supportsChunks {
                Toggle(
                    "Stream chunks",
                    isOn: Binding(
                        get: { model.mode == "stream" },
                        set: model.setStreaming
                    ))
            }
            ForEach(model.selection.engine.options) { option in
                Picker(
                    option.name,
                    selection: Binding(
                        get: { model.selection.settings[option.id] ?? "" },
                        set: { model.setOption(option.id, value: $0) }
                    )
                ) {
                    ForEach(option.choices) { value in
                        Text(value.name).tag(value.id)
                    }
                }
            }
        }
        .controlSize(.regular)
        .fixedSize()
    }
}

private struct FallbackVoiceMenu: View {
    var model: MenuModel

    var body: some View {
        Menu {
            fallbackChoice("Off", value: nil)
            fallbackChoice("System Default", value: "")
            Divider()
            ForEach(model.macVoiceGroups) { group in
                Menu(group.language) {
                    ForEach(group.voices) { voice in
                        fallbackChoice("\(voice.name) · \(voice.locale)", value: voice.name)
                    }
                }
            }
        } label: {
            Text(model.fallbackVoice.map { $0.isEmpty ? "System Default" : $0 } ?? "Off")
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .accessibilityLabel("Fallback voice")
        .controlSize(.regular)
        .frame(maxWidth: 162, alignment: .trailing)
    }

    private func fallbackChoice(_ title: String, value: String?) -> some View {
        Toggle(
            isOn: Binding(
                get: { model.fallbackVoice == value },
                set: { _ in model.setFallback(value) }
            )
        ) {
            Text(verbatim: title)
        }
    }
}

private struct VoiceMenu: View {
    var model: MenuModel
    let onEditElevenLabs: () -> Void
    let onFolderError: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        Menu {
            macVoiceChoices
            let bundled = model.additionalEngines.filter { $0.directory == nil }
            if !bundled.isEmpty {
                Section("Local Models") {
                    ForEach(bundled) { engine in
                        ForEach(engine.models) { variant in
                            Menu(variant.name) { voiceChoices(engine, modelID: variant.id) }
                        }
                    }
                }
            }
            let dropIns = model.additionalEngines.filter { $0.directory != nil }
            if !dropIns.isEmpty {
                Section("Drop-in Adapters") {
                    ForEach(dropIns) { engine in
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
            Button(model.usingElevenLabs ? "Change ElevenLabs Voice…" : "ElevenLabs…") {
                onEditElevenLabs()
            }
            Button("Open Adapters Folder…") {
                openAdaptersFolder()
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

    @ContentBuilder
    private var macVoiceChoices: some View {
        voiceToggle("System Default", engine: .say, voice: "") {
            model.macVoice = ""
        }
        Menu("Mac Voices") {
            ForEach(model.macVoiceGroups) { group in
                Menu(group.language) {
                    ForEach(group.voices) { voice in
                        voiceToggle("\(voice.name) · \(voice.locale)", engine: .say, voice: voice.name) {
                            model.macVoice = voice.name
                        }
                    }
                }
            }
        }
    }

    private func openAdaptersFolder() {
        do {
            try FileManager.default.createDirectory(at: AdapterCatalog.root, withIntermediateDirectories: true)
            openURL(AdapterCatalog.root) { accepted in
                if !accepted { onFolderError() }
            }
        } catch { onFolderError() }
    }

    private func select(_ engine: SpeechEngine, modelID: String?, voice: String? = nil) {
        let speed = model.selection.engine == engine ? model.selection.speed : nil
        model.useEngine(engine, model: modelID, voice: voice, speed: speed)
    }

    @ContentBuilder
    private func voiceChoices(_ engine: SpeechEngine, modelID: String?) -> some View {
        if engine.voices.isEmpty {
            voiceToggle("Use default voice", engine: engine, modelID: modelID, voice: "") {
                select(engine, modelID: modelID)
            }
        } else {
            ForEach(engine.voices) { voice in
                voiceToggle("\(voice.name) (\(voice.id))", engine: engine, modelID: modelID, voice: voice.id) {
                    select(engine, modelID: modelID, voice: voice.id)
                }
            }
        }
    }

    private func voiceToggle(
        _ title: String,
        engine: SpeechEngine,
        modelID: String? = nil,
        voice: String,
        action: @escaping () -> Void
    ) -> some View {
        Toggle(
            isOn: Binding(
                get: {
                    let selected = model.selection
                    return selected.engine == engine && selected.model == modelID && selected.voice == voice
                },
                set: { _ in action() }
            )
        ) {
            Text(verbatim: title)
        }
    }
}

private struct SpeedPicker: View {
    var model: MenuModel
    let range: ClosedRange<Double>

    var body: some View {
        let selection = model.selection
        let steps = Int((10 * range.lowerBound).rounded())...Int((10 * range.upperBound).rounded())
        Picker(
            "Speed",
            selection: Binding(
                get: { Int(((selection.speed ?? 1) * 10).rounded()) },
                set: { step in
                    model.useEngine(
                        selection.engine,
                        model: selection.model,
                        voice: selection.voice,
                        speed: Double(step) / 10
                    )
                }
            )
        ) {
            ForEach(steps, id: \.self) { step in
                Text("\(Double(step) / 10, format: .number.precision(.fractionLength(1)))×")
                    .tag(step)
            }
        }
        .labelsVisibility(.hidden)
        .controlSize(.regular)
        .fixedSize()
    }
}
