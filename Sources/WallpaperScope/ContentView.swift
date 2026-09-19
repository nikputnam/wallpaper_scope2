import MetalKit
import SwiftUI
import WallpaperScopeCore

struct ContentView: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            pattern
            Divider()
            ControlsView(model: model)
        }
        .frame(minWidth: 720, minHeight: 300)
    }

    private var pattern: some View {
        ZStack(alignment: .bottomLeading) {
            groupLabel
            if let renderer = model.renderer {
                MetalView(renderer: renderer)
                    .dropDestination(for: URL.self) { urls, _ in model.open(urls) }
            } else {
                Color.black
            }
            if let message = model.message {
                Text(message)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .background(.black.opacity(0.75))
                    .foregroundStyle(.white)
                    .padding(8)
            }
        }
    }
}

extension ContentView {
    /// ofDrawBitmapStringHighlight(symmetryGroupLabel[...], 20, 20)
    private var groupLabel: some View {
        Text(model.activeGroup.label)
            .font(.system(.body, design: .monospaced).bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.black)
            .foregroundStyle(.white)
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .zIndex(1)
            .allowsHitTesting(false)
    }
}

struct MetalView: NSViewRepresentable {
    let renderer: Renderer

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        // MTKView holds its delegate weakly; AppModel owns the renderer.
        view.delegate = renderer
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {}
}
