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
        let view = PatternView(frame: .zero, device: renderer.device)
        view.renderer = renderer
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = Renderer.depthFormat
        view.clearDepth = 1
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        // MTKView holds its delegate weakly; AppModel owns the renderer.
        view.delegate = renderer
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {}
}

/// Holding the mouse down turns the vessel to follow the pointer, as in
/// ofApp::mousePressed/Dragged/Released.
final class PatternView: MTKView {
    weak var renderer: Renderer?

    override func mouseDown(with event: NSEvent) { drag(event) }
    override func mouseDragged(with event: NSEvent) { drag(event) }
    override func mouseUp(with event: NSEvent) { renderer?.coneDrag = nil }

    private func drag(_ event: NSEvent) {
        guard let renderer else { return }
        // Pointer position on the canvas, in the OF window's pixels (y down).
        let canvas = renderer.currentCanvasSize
        let fit = min(bounds.width / canvas.width, bounds.height / canvas.height)
        let point = convert(event.locationInWindow, from: nil)
        let x = (point.x - (bounds.width - fit * canvas.width) / 2) / fit
        let y = ((bounds.height - point.y) - (bounds.height - fit * canvas.height) / 2) / fit

        // dragXY in the OF app: measured against one pattern's size, not the window's.
        let (w, h) = (CGFloat(Renderer.width), CGFloat(Renderer.height))
        renderer.coneDrag = SIMD2(Float((2 * x - w) / w), Float((2 * y - h) / h))
    }
}
