//  EngineSoundApp.swift

import SwiftUI

@main
struct EngineSoundApp: App {
    @StateObject private var controller = EngineController()

    var body: some Scene {
        WindowGroup {
            ContentView(c: controller, s: controller.settings, sounds: controller.sounds)
        }
    }
}
