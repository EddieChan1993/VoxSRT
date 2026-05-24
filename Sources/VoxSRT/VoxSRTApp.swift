import SwiftUI
import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    var backend: BackendService?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 后端独立运行，无需自动启动
    }

    func applicationWillTerminate(_ notification: Notification) {
        backend?.stop()
    }
}

@main
struct VoxSRTApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var backend = BackendService()

    var body: some Scene {
        WindowGroup("VoxSRT") {
            ContentView()
                .environmentObject(backend)
                .onAppear {
                    appDelegate.backend = backend
                }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
