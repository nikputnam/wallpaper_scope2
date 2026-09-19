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
    private var testPattern: MTLTexture?

    private var pipelines: Pipelines
    private let wallpaperTables: TableBuffers
    private let hexagonalTables: TableBuffers

    /// Replaces the placeholder input; must be `width` x `height`.
    public var inputOverride: MTLTexture?
    /// Skips the symmetry pass and shows the composited input as it is.
    public var bypassSymmetry = false

    /// The group and lattice actually being drawn. These trail the sliders while
    /// the lattice is locked.
    public private(set) var activeGroup = SymmetryGroup.p1
    public private(set) var lattice = Lattice(e1: SIMD2(1, 0), e2: SIMD2(0, 1), origin: .zero)

    private var lockedLatticeType = LatticeType.oblique
    private let startTime = CFAbsoluteTimeGetCurrent()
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


        pipelines = try Pipelines(shaders)
        wallpaperTables = try TableBuffers(device, .wallpaper)
        hexagonalTables = try TableBuffers(device, .hexagonal)
        super.init()

        testPattern = makeTexture(
            rgba: TestPattern.pixels(width: Self.width, height: Self.height), width: Self.width, height: Self.height)
        updateLattice()
        clear(feedback)
    }

    /// Recompiles every shader from source. On failure the running pipelines are
    /// left untouched, so a typo while live-editing does not kill the output.
    public func reloadShaders() throws {
        pipelines = try Pipelines(shaders)
        displayPipelines.removeAll()
    }

    // MARK: Frame

    /// Encodes the offscreen part of a frame, ending with the pattern in `fbo`.
    public func encodeFrame(into commandBuffer: MTLCommandBuffer) {
        updateLattice()

        // Placeholder input: the test pattern stands in for the composited camera/images.
        encodePass(
            commandBuffer, label: "inputs", target: filter, pipeline: pipelines.copy,
            textures: [inputOverride ?? testPattern].compactMap { $0 })

        guard !bypassSymmetry else {
            encodePass(commandBuffer, label: "symmetry", target: fbo, pipeline: pipelines.copy, textures: [filter])
            return
        }

        // Two shaders cover the 17 groups: one for the hexagonal lattice, one for the rest.
        let hexagonal = activeGroup.latticeType == .hexagonal
        let tables = hexagonal ? hexagonalTables : wallpaperTables

        var uniforms = Uniforms(
            parameters: parameters, lattice: lattice, group: activeGroup,
            elapsed: Float(CFAbsoluteTimeGetCurrent() - startTime),
            width: Self.width, height: Self.height)
        encodePass(
            commandBuffer, label: "symmetry", target: fbo,
            pipeline: hexagonal ? pipelines.hexagonal : pipelines.wallpaper,
            textures: [filter, feedback]
        ) { encoder in
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            tables.bind(to: encoder)
        }
    }

    /// The lattice-lock logic from ofApp::update(). Unlocked, the lattice and group
    /// follow the sliders. Locked, the basis is frozen and the group may only change
    /// to one the frozen lattice can still carry.
    private func updateLattice() {
        let requested = SymmetryGroup(rawValue: parameters.symmetryID) ?? activeGroup
        if !parameters.latticeLock {
            lattice = Lattice.make(
                group: requested, scale: parameters.latticeScale,
                aspectRatio: parameters.latticeAspectRatio,
                rotation: parameters.latticeRotation, angle: parameters.latticeAngle,
                width: Float(Self.width), height: Float(Self.height))
            activeGroup = requested
            lockedLatticeType = requested.latticeType
        } else if requested != activeGroup,
            lockedLatticeType.compatibleTypes.contains(requested.latticeType)
        {
            activeGroup = requested
        }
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

    /// An RGBA8 texture (row 0 at the top) usable as `inputOverride`.
    public func makeTexture(rgba: [UInt8], width: Int, height: Int) -> MTLTexture? {
        precondition(rgba.count == width * height * 4)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        rgba.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                withBytes: bytes.baseAddress!, bytesPerRow: width * 4)
        }
        return texture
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

    private func clear(_ texture: MTLTexture) {
        guard let commandBuffer = queue.makeCommandBuffer() else { return }
        encodePass(commandBuffer, label: "clear", target: texture, pipeline: nil, textures: [])
        commandBuffer.commit()
    }

    /// One fullscreen pass into `target`. With no pipeline it only clears.
    private func encodePass(
        _ commandBuffer: MTLCommandBuffer, label: String, target: MTLTexture,
        pipeline: MTLRenderPipelineState?, textures: [MTLTexture],
        configure: (MTLRenderCommandEncoder) -> Void = { _ in }
    ) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        // ofClear(255, 255, 255, 0)
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 0)
        pass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = label
        if let pipeline {
            encoder.setRenderPipelineState(pipeline)
            for (index, texture) in textures.enumerated() {
                encoder.setFragmentTexture(texture, index: index)
            }
            configure(encoder)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
    }

    private func displayPipeline(for format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        if let pipeline = displayPipelines[format] { return pipeline }
        let pipeline = try Pipelines.make(pipelines.passes, fragment: "display_fragment", format: format)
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
}

// MARK: - Pipelines

/// Everything compiled from shader source, built as a unit so that a failed reload
/// leaves the previous set in place.
private struct Pipelines {
    let passes: MTLLibrary
    let copy: MTLRenderPipelineState
    let wallpaper: MTLRenderPipelineState
    let hexagonal: MTLRenderPipelineState

    @MainActor
    init(_ shaders: ShaderLibrary) throws {
        passes = try shaders.makeLibrary(file: "Passes.metal")
        copy = try Self.make(passes, fragment: "copy_fragment", format: Renderer.offscreenFormat)
        wallpaper = try Self.make(
            try shaders.makeLibrary(file: "Wallpaper.metal"),
            fragment: "wallpaper_fragment", format: Renderer.offscreenFormat)
        hexagonal = try Self.make(
            try shaders.makeLibrary(file: "Hexagonal.metal"),
            fragment: "hexagonal_fragment", format: Renderer.offscreenFormat)
    }

    static func make(_ library: MTLLibrary, fragment: String, format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = fragment
        descriptor.vertexFunction = try library.function(named: "fullscreen_vertex")
        descriptor.fragmentFunction = try library.function(named: fragment)
        descriptor.colorAttachments[0].pixelFormat = format
        return try library.device.makeRenderPipelineState(descriptor: descriptor)
    }
}

// MARK: - Symmetry table buffers

/// A SymmetryTables uploaded for a symmetry shader; buffer indices from 1 up match
/// the fragment function's arguments (the hexagonal one also takes color_region).
private struct TableBuffers {
    let buffers: [MTLBuffer]

    @MainActor
    init(_ device: MTLDevice, _ tables: SymmetryTables) throws {
        func make<T>(_ values: [T]) throws -> MTLBuffer {
            let length = MemoryLayout<T>.stride * values.count
            guard let buffer = values.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: length) })
            else { throw Renderer.Error.cannotAllocate("symmetry tables") }
            return buffer
        }
        buffers = [
            try make(tables.tD), try make(tables.tDinverse),
            try make(tables.sectors), try make(tables.domains), try make(tables.domain),
        ] + (tables.colorRegion.isEmpty ? [] : [try make(tables.colorRegion)])
    }

    func bind(to encoder: MTLRenderCommandEncoder) {
        for (offset, buffer) in buffers.enumerated() {
            encoder.setFragmentBuffer(buffer, offset: 0, index: 1 + offset)
        }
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
