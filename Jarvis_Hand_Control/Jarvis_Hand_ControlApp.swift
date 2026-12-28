import SwiftUI

@main
struct Jarvis_Hand_ControlApp: App {
    @StateObject private var coordinator = AppCoordinator()

    var body: some Scene {
        MenuBarExtra("Jarvis", systemImage: coordinator.icon) {
            PanelView(coordinator: coordinator)
        }
        .menuBarExtraStyle(.window)
    }
}
