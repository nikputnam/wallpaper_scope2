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
    let camera: Camera?
    var message: String?

    init() {
        // Launched from a terminal, so the log should appear as it happens even when piped.
        setvbuf(stdout, nil, _IOLBF, 0)
        do {
            let renderer = try Renderer(parameters: parameters)
            let camera = Camera(device: renderer.device)
            renderer.cameraFrame = { camera.latestTexture() }
            self.renderer = renderer
            self.camera = camera
        } catch {
            renderer = nil
            camera = nil
            message = "Could not start the renderer: \(error)"
        }
        startCamera()
    }

    private func startCamera() {
        print("camera access: \(Camera.authorization)")
        camera?.start { state in
            print("camera: \(state)")
            Task { @MainActor [weak self] in
                switch state {
                case .denied:
                    self?.message =
                        "No camera access, showing the test pattern instead. Allow it in System Settings > Privacy & Security > Camera."
                case .noDevice: self?.message = "No camera found, showing the test pattern instead."
                case .failed(let reason): self?.message = "Camera failed (\(reason)), showing the test pattern instead."
                case .idle, .running: break
                }
            }
        }
    }

    /// Dropped files: images go to the input layers in order.
    func open(_ urls: [URL]) -> Bool {
        guard let renderer else { return false }
        let rejected = renderer.loadImages(urls)
        if !rejected.isEmpty {
            message = "Could not use: " + rejected.map(\.lastPathComponent).joined(separator: ", ")
        }
        return rejected.count < urls.count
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
