import SwiftUI

@main
struct PocketAppMain: App {
    @StateObject private var orchestrator = PocketOrchestrator()

    var body: some Scene {
        WindowGroup {
            ContentView(orchestrator: orchestrator)
                .preferredColorScheme(.dark)
                .onAppear {
                    orchestrator.start()
                }
        }
    }
}
