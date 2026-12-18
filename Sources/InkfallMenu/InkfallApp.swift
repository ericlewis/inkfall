import SwiftUI

public struct InkfallApp: App {
    @State private var model: MenuModel

    public init() {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            let message = "Choose the Inkfall App scheme in Xcode or run ./menu.sh to build the app with its helpers.\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(EXIT_FAILURE)
        }
        // Only a packaged app should observe Skydive or load a saved key.
        model = MenuModel()
    }

    private var menuBarSymbol: String {
        if model.muted { return "speaker.slash" }
        return model.ready ? "waveform.circle.fill" : "waveform.circle"
    }

    public var body: some Scene {
        MenuBarExtra("Inkfall", systemImage: menuBarSymbol) {
            InkfallMenu(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}
