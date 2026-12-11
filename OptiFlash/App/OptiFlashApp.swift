import SwiftUI

@main
struct OptiFlashApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.settings)
                .environmentObject(model.events)
                .environmentObject(model.sessions)
                .environmentObject(model.camera)
                .environmentObject(model.benchmark)
                .preferredColorScheme(.light)
                .onChange(of: scenePhase) { _, phase in model.scenePhaseChanged(phase) }
        }
    }
}
