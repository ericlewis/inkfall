import SwiftUI

@main
struct InkfallApp: App {
    // Start the workspace observer at launch, even if the menu never opens.
    @StateObject private var model: MenuModel
    private let companion: SkydiveCompanion

    init() {
        let model = MenuModel()
        _model = StateObject(wrappedValue: model)
        companion = SkydiveCompanion(model: model)
    }

    var body: some Scene {
        MenuBarExtra {
            InkfallMenu(model: model, companion: companion)
        } label: {
            Label("Inkfall", systemImage: model.muted ? "speaker.slash" :
                model.ready ? "waveform.circle.fill" : "waveform.circle")
        }
        .menuBarExtraStyle(.window)
    }
}
