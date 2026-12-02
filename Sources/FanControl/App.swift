import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model?.restoreAuto() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct FanControlApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    private let model: AppModel
    init() { model = AppModel() }

    var body: some Scene {
        Window("FanControl", id: "main") {
            MainView()
                .environment(model)
                .onAppear { delegate.model = model }
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 720, height: 640)

        MenuBarExtra {
            MenuView().environment(model).onAppear { delegate.model = model }
        } label: {
            MenuLabel().environment(model)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuLabel: View {
    @Environment(AppModel.self) var model
    var body: some View {
        let t = model.temperature("cpu").map { "\(Int($0))°" } ?? ""
        let rpm = model.fans.first.map { "\(Int($0.actual))" } ?? ""
        HStack(spacing: 2) {
            Image(systemName: "fan")
            Text("\(t) \(rpm)").monospacedDigit()
        }
        .onAppear { model.refresh() }
    }
}
