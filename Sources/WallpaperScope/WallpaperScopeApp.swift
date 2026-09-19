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
            width: Renderer.canvasSizeWithCone.width / 2 + 240,
            height: Renderer.canvasSizeWithCone.height / 2
        )
        .commands {
            CommandMenu("Grab") {
                Button("Grab Screen") { model.grabScreen() }
                    .keyboardShortcut("g")
                Divider()
                Button("Choose Grab Folder…") { model.chooseGrabFolder() }
                Button("Show Grab Folder") { NSWorkspace.shared.open(model.grabFolder) }
            }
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
    let midi = MidiInput()
    var message: String?

    /// The group being drawn, which trails the stepper while the lattice is locked.
    private(set) var activeGroup = SymmetryGroup.p1
    private(set) var cameras = Camera.devices
    var cameraID: String? {
        didSet { if cameraID != oldValue { startCamera() } }
    }

    private var keyMonitor: Any?

    /// Names this launch's grabs; the OF app's was rand() without a seed, hence
    /// always 1883872436.
    private let runID = UInt32.random(in: 1...UInt32(Int32.max))
    private static let grabFolderKey = "grabFolder"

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

        renderer?.beforeFrame = { [weak self] in self?.beforeFrame() }
        startCamera()
        if !midi.start() { print("midi: CoreMIDI unavailable") }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) == true } ? nil : event
        }
    }

    // MARK: Controls

    /// Once per displayed frame, before the renderer reads the parameters.
    private func beforeFrame() {
        for change in midi.drain() {
            perform(MidiMap.apply(control: change.control, value: change.value, to: parameters))
        }
        if let renderer, renderer.activeGroup != activeGroup { activeGroup = renderer.activeGroup }
    }

    /// Plain keys only, and not while typing into a text field.
    private func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
            !(event.window?.firstResponder is NSText),
            let key = event.charactersIgnoringModifiers?.lowercased().first,
            let actions = KeyMap.apply(key: key, to: parameters)
        else { return false }
        perform(actions)
        return true
    }

    func perform(_ actions: [ControlAction]) {
        for action in actions {
            switch action {
            case .clearFeedback(let opaque): renderer?.clearFeedback(opaque: opaque)
            case .copyPatternToFeedback: renderer?.copyPatternToFeedback()
            case .reloadShaders: reloadShaders()
            case .grabScreen: grabScreen()
            }
        }
    }

    // MARK: Camera

    private func startCamera() {
        print("camera access: \(Camera.authorization)")
        camera?.start(deviceID: cameraID) { state in
            print("camera: \(state)")
            Task { @MainActor [weak self] in
                guard let self else { return }
                cameras = Camera.devices
                switch state {
                case .denied:
                    message =
                        "No camera access, showing the test pattern instead. Allow it in System Settings > Privacy & Security > Camera."
                case .noDevice: message = "No camera found, showing the test pattern instead."
                case .failed(let reason): message = "Camera failed (\(reason)), showing the test pattern instead."
                case .idle, .running: break
                }
            }
        }
    }

    // MARK: Screen grabs

    /// Where grabs are saved: ~/Pictures/Wallpaper Scope unless another folder was chosen.
    var grabFolder: URL {
        if let path = UserDefaults.standard.string(forKey: Self.grabFolderKey) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        return (pictures ?? FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent("Wallpaper Scope", isDirectory: true)
    }

    func chooseGrabFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = grabFolder
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            UserDefaults.standard.set(url.path, forKey: Self.grabFolderKey)
        }
    }

    /// Saves the pattern and its lattice file. The pixels are taken now; encoding
    /// and writing happen off the main thread so the frame rate does not hitch.
    func grabScreen() {
        guard let renderer else { return }
        print("grabbing frame \(renderer.frameIndex)")
        let grab = renderer.grabScreen(runID: runID)
        let folder = grabFolder
        Task.detached(priority: .userInitiated) {
            let result = Result { try grab.write(to: folder) }
            await MainActor.run { [weak self] in
                switch result {
                case .success(let url):
                    print("grabbed \(url.path)")
                    self?.notify("Saved \(url.lastPathComponent) and its lattice file to \(folder.path)")
                case .failure(let error):
                    let text = "Could not save the grab to \(folder.path): \(error.localizedDescription)"
                    print(text)
                    self?.message = text
                }
            }
        }
    }

    /// A message that goes away by itself.
    private func notify(_ text: String) {
        message = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if self?.message == text { self?.message = nil }
        }
    }

    // MARK: Files

    /// Dropped files: images fill the input layers in order, and a lattice file
    /// saved with a screen grab restores and locks that grab's lattice.
    func open(_ urls: [URL]) -> Bool {
        guard let renderer else { return false }
        let lattices = urls.filter { LatticeFile.extensions.contains($0.pathExtension.lowercased()) }
        var rejected = renderer.loadImages(urls.filter { !lattices.contains($0) })
        for url in lattices {
            if let saved = LatticeFile(contentsOf: url) {
                renderer.lockLattice(saved)
            } else {
                rejected.append(url)
            }
        }
        message = rejected.isEmpty ? nil : "Could not use: " + rejected.map(\.lastPathComponent).joined(separator: ", ")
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
