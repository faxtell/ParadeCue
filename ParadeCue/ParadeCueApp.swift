import SwiftUI

@main
@MainActor
struct ParadeCueApp: App {
    @StateObject private var controller = ShowController()
    var body: some Scene {
        WindowGroup { MainView(controller: controller).preferredColorScheme(.dark) }
    }
}
