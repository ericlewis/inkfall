import SwiftUI

@main
struct InkfallApp: App {
    // Start the workspace observer at launch, even if the menu never opens.
    @StateObject private var model = MenuModel()

    var body: some Scene {
        MenuBarExtra {
            InkfallMenu(model: model)
        } label: {
            Label("Inkfall", systemImage: model.muted ? "speaker.slash" :
                model.ready ? "waveform.circle.fill" : "waveform.circle")
        }
        .menuBarExtraStyle(.window)
    }
}
