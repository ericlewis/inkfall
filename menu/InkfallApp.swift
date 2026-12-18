import SwiftUI

@main
struct InkfallApp: App {
    // Start the workspace observer at launch, even if the menu never opens.
    @StateObject private var model = MenuModel()

    init() {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            let message = "Choose the Inkfall App scheme in Xcode or run ./menu.sh to build the app with its helpers.\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(EXIT_FAILURE)
        }
    }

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
