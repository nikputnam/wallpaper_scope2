import Foundation
import Metal
import MetalKit

@MainActor
public final class Renderer: NSObject {
    public enum Error: Swift.Error {
        case noDevice
        case cannotAllocate(String)
    }

    // WW, HH and PADDING in ofApp.h.
    public static let width = 1280
    public static let height = 960
    public static let padding: Float = 30
    public static let displayCopies = 2

    /// The window content at 1:1, for sizing views.
    public static var canvasSize: CGSize {
        CGSize(
            width: CGFloat(displayCopies * width) + 2 * CGFloat(padding),
            height: CGFloat(height) + 2 * CGFloat(padding))
    }

    // RGBA8 rather than a float format on purpose: it is what the OF app's FBOs
    // used, and the 8-bit quantisation is part of how the feedback loop looks.
    static let offscreenFormat = MTLPixelFormat.rgba8Unorm

    public let device: MTLDevice
    public let parameters: Parameters

    /// Composited inputs; read by the symmetry pass.
    public private(set) var filter: MTLTexture
    /// The finished pattern; this is what gets displayed and grabbed.
    public private(set) var fbo: MTLTexture
    /// Last frame's pattern, fed back into the symmetry pass.
    public private(set) var feedback: MTLTexture

    private let queue: MTLCommandQueue
    private let shaders: ShaderLibrary
    private let testPattern: MTLTexture

    private var passes: MTLLibrary
    private var copyPipeline: MTLRenderPipelineState
    private var displayPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]

    private var frameIndex = 0

    public init(parameters: Parameters, device: MTLDevice? = nil, shaderDirectory: URL? = nil) throws {
        guard let device = device ?? MTLCreateSystemDefaultDevice() else { throw Error.noDevice }
        guard let queue = device.makeCommandQueue() else { throw Error.cannotAllocate("command queue") }
        self.device = device
        self.queue = queue
        self.parameters = parameters
        shaders = ShaderLibrary(device: device, directory: shaderDirectory ?? ShaderLibrary.defaultDirectory)

        filter = try Self.makeTarget(device, label: "filter")
        fbo = try Self.makeTarget(device, label: "fbo")
        feedback = try Self.makeTarget(device, label: "feedback")

        guard let testPattern = TestPattern.makeTexture(device: device, width: Self.width, height: Self.height)
        else { throw Error.cannotAllocate("test pattern") }
        self.testPattern = testPattern

        passes = try shaders.makeLibrary(file: "Passes.metal")
        copyPipeline = try Self.makePipeline(device, passes, fragment: "copy_fragment", format: Self.offscreenFormat)
        super.init()
    }

    /// Recompiles every shader from source. On failure the running pipelines are
    /// left untouched, so a typo while live-editing does not kill the output.
    public func reloadShaders() throws {
        let passes = try shaders.makeLibrary(file: "Passes.metal")
        let copyPipeline = try Self.makePipeline(device, passes, fragment: "copy_fragment", format: Self.offscreenFormat)

        self.passes = passes
        self.copyPipeline = copyPipeline
        displayPipelines.removeAll()
    }

    // MARK: Frame

    /// Encodes the offscreen part of a frame, ending with the pattern in `fbo`.
    public func encodeFrame(into commandBuffer: MTLCommandBuffer) {
        // Placeholder input: the test pattern stands in for the composited camera/images.
        encodePass(commandBuffer, label: "inputs", target: filter, pipeline: copyPipeline, textures: [testPattern])
        // Placeholder for the symmetry pass.
        encodePass(commandBuffer, label: "symmetry", target: fbo, pipeline: copyPipeline, textures: [filter])
    }

    /// Encodes the presentation of `fbo` into an arbitrary colour attachment.
    public func encodeDisplay(
        into commandBuffer: MTLCommandBuffer, descriptor: MTLRenderPassDescriptor,
        size: SIMD2<Float>, format: MTLPixelFormat
    ) throws {
        let pipeline = try displayPipeline(for: format)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "display"

        var uniforms = DisplayUniforms(
            drawableSize: size,
            imageSize: SIMD2(Float(Self.width), Float(Self.height)),
            padding: Self.padding,
            copies: Int32(Self.displayCopies))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<DisplayUniforms>.stride, index: 0)
        encoder.setFragmentTexture(fbo, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// Renders one frame without a view and returns the pattern as RGBA8, row 0 at the top.
    public func renderOffscreen() -> [UInt8] {
        let commandBuffer = queue.makeCommandBuffer()!
        encodeFrame(into: commandBuffer)
        commandBuffer.commit()
        return readPixels(fbo)
    }

    /// Renders one frame and its presentation at the given size, as RGBA8.
    public func renderDisplayOffscreen(width: Int, height: Int) throws -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.offscreenFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let target = device.makeTexture(descriptor: descriptor) else {
            throw Error.cannotAllocate("display target")
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store

        let commandBuffer = queue.makeCommandBuffer()!
        encodeFrame(into: commandBuffer)
        try encodeDisplay(
            into: commandBuffer, descriptor: pass,
            size: SIMD2(Float(width), Float(height)), format: Self.offscreenFormat)
        commandBuffer.commit()
        return readPixels(target)
    }

    /// Copies a texture back to the CPU. Blocks until the GPU is done.
    public func readPixels(_ texture: MTLTexture) -> [UInt8] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: texture.pixelFormat, width: texture.width, height: texture.height, mipmapped: false)
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        let staging = device.makeTexture(descriptor: descriptor)!

        let commandBuffer = queue.makeCommandBuffer()!
        let blit = commandBuffer.makeBlitCommandEncoder()!
        blit.copy(from: texture, to: staging)
        if staging.storageMode == .managed {
            blit.synchronize(resource: staging)
        }
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        var pixels = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            staging.getBytes(
                bytes.baseAddress!, bytesPerRow: texture.width * 4,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return pixels
    }

    // MARK: Helpers

    private func encodePass(
        _ commandBuffer: MTLCommandBuffer, label: String, target: MTLTexture,
        pipeline: MTLRenderPipelineState, textures: [MTLTexture]
    ) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        // ofClear(255, 255, 255, 0)
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 0)
        pass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = label
        encoder.setRenderPipelineState(pipeline)
        for (index, texture) in textures.enumerated() {
            encoder.setFragmentTexture(texture, index: index)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func displayPipeline(for format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        if let pipeline = displayPipelines[format] { return pipeline }
        let pipeline = try Self.makePipeline(device, passes, fragment: "display_fragment", format: format)
        displayPipelines[format] = pipeline
        return pipeline
    }

    private static func makeTarget(_ device: MTLDevice, label: String) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: offscreenFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw Error.cannotAllocate(label)
        }
        texture.label = label
        return texture
    }

    private static func makePipeline(
        _ device: MTLDevice, _ library: MTLLibrary, fragment: String, format: MTLPixelFormat
    ) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = fragment
        descriptor.vertexFunction = try library.function(named: "fullscreen_vertex")
        descriptor.fragmentFunction = try library.function(named: fragment)
        descriptor.colorAttachments[0].pixelFormat = format
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }
}

// MARK: - MTKViewDelegate

extension Renderer: MTKViewDelegate {
    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        guard
            let descriptor = view.currentRenderPassDescriptor,
            let drawable = view.currentDrawable,
            let commandBuffer = queue.makeCommandBuffer()
        else { return }

        encodeFrame(into: commandBuffer)
        do {
            try encodeDisplay(
                into: commandBuffer, descriptor: descriptor,
                size: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
                format: view.colorPixelFormat)
        } catch {
            if frameIndex == 0 { FileHandle.standardError.write(Data("display pipeline: \(error)\n".utf8)) }
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        frameIndex += 1
    }
}
