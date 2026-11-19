import SwiftUI
import MultiSpeakerUI

@main
struct MultiSpeakerSyncApp: App {
    @State private var model: AppModel =
        CommandLine.arguments.contains("--simulated") ? .simulated() : .live()

    var body: some Scene {
        WindowGroup("MultiSpeaker Sync") {
            ContentView(model: model,
                        isSimulated: Binding(get: { model.isSimulated }, set: { setSimulated($0) }))
        }
        .defaultSize(width: 760, height: 560)
        .commands {
            // In the app menu (MultiSpeaker Sync › Modalità simulata), out of the toolbar.
            CommandGroup(after: .appInfo) {
                Toggle("Modalità simulata",
                       isOn: Binding(get: { model.isSimulated }, set: { setSimulated($0) }))
            }
        }
    }

    /// Stops the current model and replaces it with a live or simulated one.
    private func setSimulated(_ simulated: Bool) {
        guard simulated != model.isSimulated else { return }
        model.stop()
        model = simulated ? .simulated() : .live()
    }
}
