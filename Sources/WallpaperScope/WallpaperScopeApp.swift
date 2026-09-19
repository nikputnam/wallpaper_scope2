import AppKit
import SwiftUI
import WallpaperScopeCore

@main
struct WallpaperScopeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Wallpaper Scope", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(
            width: Renderer.canvasSize.width / 2 + 240,
            height: Renderer.canvasSize.height / 2
        )
        .commands {
            CommandMenu("Shaders") {
                Button("Reload Shaders") { model.reloadShaders() }
                    .keyboardShortcut("r")
            }
        }
    }
}

/// A SwiftPM executable is not a bundled app, so without this it launches as a
/// background process: no Dock icon, no menu bar and no keyboard focus.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@MainActor
@Observable
final class AppModel {
    let parameters = Parameters()
    let renderer: Renderer?
    var message: String?

    init() {
        do {
            renderer = try Renderer(parameters: parameters)
        } catch {
            renderer = nil
            message = "Could not start the renderer: \(error)"
        }
    }

    func reloadShaders() {
        guard let renderer else { return }
        do {
            try renderer.reloadShaders()
            message = nil
            print("shaders reloaded")
        } catch {
            // The previous pipelines keep running.
            message = "Shader reload failed (still running the last good version):\n\(error)"
            print(message!)
        }
    }
}
