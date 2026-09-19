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

    /// The strip of pattern copies with its border, at 1:1.
    public static var canvasSize: CGSize {
        CGSize(
            width: CGFloat(displayCopies * width) + 2 * CGFloat(padding),
            height: CGFloat(height) + 2 * CGFloat(padding))
    }

    /// The OF app's window: twice as tall as the strip, with the vessel drawn about
    /// its centre, half over the bottom of the pattern and half over the white below.
    public static var canvasSizeWithCone: CGSize {
        CGSize(width: canvasSize.width, height: 2 * CGFloat(height) + 2 * CGFloat(padding))
    }

    /// The layout being displayed: hiding the vessel gives its half of the window back.
    public var currentCanvasSize: CGSize {
        parameters.hideCone ? Self.canvasSize : Self.canvasSizeWithCone
    }

    public static let depthFormat = MTLPixelFormat.depth32Float

    /// The vessel's orientation. Advanced once per displayed frame.
    public var coneOrientation = ConeOrientation()
    /// The pointer while the mouse is down, in the OF app's terms: -1...1 across the
    /// first copy of the pattern, y down. The vessel follows it.
    public var coneDrag: SIMD2<Float>?

    private var coneVertices: MTLBuffer?
    private var coneIndices: MTLBuffer?
    private var coneShape: [Float] = []
    private var coneDepthState: MTLDepthStencilState?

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

    /// Called on the main thread at the start of every displayed frame, before
    /// anything is read from `parameters`: the place to apply queued MIDI.
    public var beforeFrame: (() -> Void)?
    /// Supplies the latest camera frame, if there is one. Layers set to use the
    /// camera show the test pattern until it does.
    public var cameraFrame: (() -> MTLTexture?)?
    /// Replaces the composited input layers outright; must be `width` x `height`.
    public var inputOverride: MTLTexture?
    /// Skips the symmetry pass and shows the composited input as it is.
    public var bypassSymmetry = false

    /// The group and lattice actually being drawn. These trail the sliders while
    /// the lattice is locked.
    public private(set) var activeGroup = SymmetryGroup.p1
    public private(set) var lattice = Lattice(e1: SIMD2(1, 0), e2: SIMD2(0, 1), origin: .zero)

    /// Still images loaded into the input layers, by layer index.
    private var layerImages: [Int: (texture: MTLTexture, imageSize: SIMD2<Float>)] = [:]

    private var lockedLatticeType = LatticeType.oblique
    private let startTime = CFAbsoluteTimeGetCurrent()
    private var displayPipelineCache: [MTLPixelFormat: (flat: MTLRenderPipelineState, cone: MTLRenderPipelineState)] = [:]

    private var reportedDisplayError = false

    /// Frames rendered (not counting paused ones); framenr in the OF app.
    public private(set) var frameIndex = 0

    /// Luma histogram of the latest frame and the auto-brightness levels cut from
    /// it, both written by the GPU.
    private let histogramBins: MTLBuffer
    private let lumaThresholds: MTLBuffer

    /// The auto-brightness levels used for the latest frame. Only meaningful once
    /// that frame has finished on the GPU.
    public var latestLumaThresholds: (low: Float, high: Float) {
        let values = lumaThresholds.contents().bindMemory(to: Float.self, capacity: 2)
        return (values[0], values[1])
    }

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

        guard
            let bins = device.makeBuffer(
                length: (LumaHistogram.binCount + 1) * MemoryLayout<UInt32>.stride, options: .storageModeShared),
            let thresholds = device.makeBuffer(length: 2 * MemoryLayout<Float>.stride, options: .storageModeShared)
        else { throw Error.cannotAllocate("histogram") }
        histogramBins = bins
        lumaThresholds = thresholds

        pipelines = try Pipelines(shaders)
        wallpaperTables = try TableBuffers(device, .wallpaper)
        hexagonalTables = try TableBuffers(device, .hexagonal)
        super.init()

        testPattern = makeTexture(
            rgba: TestPattern.pixels(width: Self.width, height: Self.height), width: Self.width, height: Self.height)
        updateLattice()
        clearFeedback()
    }

    /// Restarts the loop from the pattern as displayed (what the OF app did when the
    /// MIDI knob changed the symmetry group).
    public func copyPatternToFeedback() {
        guard let commandBuffer = queue.makeCommandBuffer() else { return }
        encodePass(commandBuffer, label: "feedback", target: feedback, pipeline: pipelines.copy, textures: [fbo])
        commandBuffer.commit()
    }

    /// Restores a saved lattice and freezes it. Port of the end of ofApp::loadLattice().
    public func lockLattice(_ saved: LatticeFile) {
        lattice = Lattice(e1: saved.e1, e2: saved.e2, origin: lattice.origin)
        activeGroup = saved.group
        lockedLatticeType = saved.group.latticeType
        parameters.symmetryID = saved.group.rawValue
        parameters.latticeLock = true
    }

    /// Empties the feedback loop. The OF app had two flavours: transparent (MIDI
    /// button) and opaque white ('c' key).
    public func clearFeedback(opaque: Bool = false) {
        guard let commandBuffer = queue.makeCommandBuffer() else { return }
        encodePass(
            commandBuffer, label: "clear feedback", target: feedback, pipeline: nil, textures: [],
            clearAlpha: opaque ? 1 : 0)
        commandBuffer.commit()
    }

    /// Recompiles every shader from source. On failure the running pipelines are
    /// left untouched, so a typo while live-editing does not kill the output.
    public func reloadShaders() throws {
        pipelines = try Pipelines(shaders)
        displayPipelineCache.removeAll()
    }

    // MARK: Frame

    /// Encodes the offscreen part of a frame, ending with the pattern in `fbo`.
    /// Port of ofApp::update().
    ///
    /// Every pass is alpha-blended onto its target, as every draw in the OF app was
    /// (see Pipelines); the clears are ofClear(255, 255, 255, 0).
    public func encodeFrame(into commandBuffer: MTLCommandBuffer) {
        updateLattice()
        guard !parameters.paused else { return }

        encodeInputs(commandBuffer)

        guard !bypassSymmetry else {
            encodePass(commandBuffer, label: "symmetry", target: fbo, pipeline: pipelines.copy, textures: [filter])
            return
        }

        var uniforms = Uniforms(
            parameters: parameters, lattice: lattice, group: activeGroup,
            elapsed: Float(CFAbsoluteTimeGetCurrent() - startTime),
            width: Self.width, height: Self.height)
        encodeSymmetryPass(commandBuffer, label: "symmetry", input: filter, uniforms: &uniforms, clear: true)

        // Feed the result back for the next frame. The very first frame goes back
        // as it is; every later one through the brightness levelling. (In the OF
        // app this was a frame counter that looks meant to alternate the two, but
        // in fact only ever took the plain branch once.)
        if frameIndex == 0 {
            encodePass(commandBuffer, label: "feedback", target: feedback, pipeline: pipelines.copy, textures: [fbo])
        } else {
            encodeLumaScaledFeedback(commandBuffer)
        }

        // The post effects are drawn over the finished pattern for display only:
        // the feedback above was taken before them. They run the symmetry shader
        // once more over the feedback image, reaching no further than the pixel's own cell.
        if parameters.postCheckerboard || parameters.postIntrainversion {
            var post = uniforms
            post.mixF = 0
            post.postCheckerboard = parameters.postCheckerboard ? 1 : 0
            post.postIntrainversion = parameters.postIntrainversion ? 1 : 0
            post.latticeRange = 0
            encodeSymmetryPass(commandBuffer, label: "post", input: feedback, uniforms: &post, clear: false)
        }

        frameIndex += 1
    }

    /// Composites the active input layers into `filter`, in order, each through
    /// imadj. Port of the ImageInput::draw() loop in ofApp::update().
    private func encodeInputs(_ commandBuffer: MTLCommandBuffer) {
        if let inputOverride {
            encodePass(commandBuffer, label: "inputs", target: filter, pipeline: pipelines.copy, textures: [inputOverride])
            return
        }

        let frameSize = SIMD2(Float(Self.width), Float(Self.height))
        let camera = cameraFrame?() ?? testPattern
        encodePass(commandBuffer, label: "inputs", target: filter, pipeline: pipelines.imadj, textures: []) { encoder in
            for (index, layer) in parameters.inputs.enumerated() where layer.active {
                let texture: MTLTexture
                let source: InputSource
                if layer.useCamera {
                    guard let camera else { continue }
                    texture = camera
                    source = .camera(
                        textureSize: SIMD2(Float(camera.width), Float(camera.height)), frameSize: frameSize)
                } else {
                    guard let image = layerImages[index] else { continue }
                    texture = image.texture
                    source = .image(imageSize: image.imageSize)
                }
                var uniforms = InputUniforms(
                    layer: layer, source: source, frameSize: frameSize, stretched: layer.useCamera)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<InputUniforms>.stride, index: 0)
                encoder.setFragmentTexture(texture, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        }
    }

    /// Puts a still image into an input layer and switches the layer over to it.
    public func setImage(_ image: LayerImage, layer index: Int) {
        guard parameters.inputs.indices.contains(index),
            let texture = makeTexture(rgba: image.pixels, width: Self.width, height: Self.height)
        else { return }
        layerImages[index] = (texture, image.imageSize)
        parameters.inputs[index].useCamera = false
        parameters.inputs[index].active = true
    }

    /// Loads dropped image files into the layers, first file to the first layer, as
    /// ofApp::dragEvent() did. Returns the files it could not use.
    @discardableResult
    public func loadImages(_ urls: [URL]) -> [URL] {
        var rejected: [URL] = []
        var index = 0
        for url in urls {
            guard index < parameters.inputs.count else { break }
            guard ImageLoader.supportedExtensions.contains(url.pathExtension.lowercased()),
                let image = try? ImageLoader.load(url, frameWidth: Self.width, frameHeight: Self.height)
            else {
                rejected.append(url)
                continue
            }
            setImage(image, layer: index)
            index += 1
        }
        return rejected
    }

    /// Two shaders cover the 17 groups: one for the hexagonal lattice, one for the rest.
    private func encodeSymmetryPass(
        _ commandBuffer: MTLCommandBuffer, label: String, input: MTLTexture,
        uniforms: inout Uniforms, clear: Bool
    ) {
        let hexagonal = activeGroup.latticeType == .hexagonal
        let tables = hexagonal ? hexagonalTables : wallpaperTables
        encodePass(
            commandBuffer, label: label, target: fbo,
            pipeline: hexagonal ? pipelines.hexagonal : pipelines.wallpaper,
            textures: [input, feedback], clear: clear
        ) { encoder in
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            tables.bind(to: encoder)
        }
    }

    /// feedback = fbo with its levels stretched so the darkest and brightest 10% of
    /// the frame clip: this is what keeps the loop from drifting to black or white.
    /// With auto-brightness off the stretch is still applied, over the full 0...1
    /// range, which is an S-curve rather than the identity (as in the OF app).
    private func encodeLumaScaledFeedback(_ commandBuffer: MTLCommandBuffer) {
        if parameters.autoBrightness {
            if let blit = commandBuffer.makeBlitCommandEncoder() {
                blit.fill(buffer: histogramBins, range: 0..<histogramBins.length, value: 0)
                blit.endEncoding()
            }
            if let compute = commandBuffer.makeComputeCommandEncoder() {
                compute.label = "luma histogram"
                var sampleCount = UInt32(LumaHistogram.sampleCount(width: Self.width, height: Self.height))

                compute.setComputePipelineState(pipelines.lumaHistogram)
                compute.setTexture(fbo, index: 0)
                compute.setBuffer(histogramBins, offset: 0, index: 0)
                let threads = pipelines.lumaHistogram.threadExecutionWidth
                compute.dispatchThreads(
                    MTLSize(width: Int(sampleCount), height: 1, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: threads, height: 1, depth: 1))

                compute.setComputePipelineState(pipelines.lumaThresholds)
                compute.setBuffer(histogramBins, offset: 0, index: 0)
                compute.setBuffer(lumaThresholds, offset: 0, index: 1)
                compute.setBytes(&sampleCount, length: MemoryLayout<UInt32>.stride, index: 2)
                compute.dispatchThreads(
                    MTLSize(width: 1, height: 1, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
                compute.endEncoding()
            }
        }

        encodePass(
            commandBuffer, label: "feedback", target: feedback, pipeline: pipelines.lumaScale, textures: [fbo]
        ) { [self] encoder in
            if parameters.autoBrightness {
                encoder.setFragmentBuffer(lumaThresholds, offset: 0, index: 0)
            } else {
                var fullRange: (Float, Float) = (0, 1)
                encoder.setFragmentBytes(&fullRange, length: 2 * MemoryLayout<Float>.stride, index: 0)
            }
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

    /// Encodes the presentation of `fbo` into an arbitrary colour attachment. The
    /// pass needs a `depthFormat` depth attachment, cleared to 1, for the vessel.
    public func encodeDisplay(
        into commandBuffer: MTLCommandBuffer, descriptor: MTLRenderPassDescriptor,
        size: SIMD2<Float>, format: MTLPixelFormat
    ) throws {
        let pipelines = try displayPipelines(for: format)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "display"

        let canvas = SIMD2(Float(currentCanvasSize.width), Float(currentCanvasSize.height))
        var uniforms = DisplayUniforms(
            drawableSize: size,
            imageSize: SIMD2(Float(Self.width), Float(Self.height)),
            canvasSize: canvas,
            padding: Self.padding,
            copies: Int32(Self.displayCopies))
        encoder.setRenderPipelineState(pipelines.flat)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<DisplayUniforms>.stride, index: 0)
        encoder.setFragmentTexture(fbo, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        if !parameters.hideCone {
            encodeCone(encoder, pipeline: pipelines.cone, drawableSize: size, canvasSize: canvas)
        }
        encoder.endEncoding()
    }

    private func encodeCone(
        _ encoder: MTLRenderCommandEncoder, pipeline: MTLRenderPipelineState,
        drawableSize: SIMD2<Float>, canvasSize: SIMD2<Float>
    ) {
        // The OF app rebuilt the mesh when a cone knob moved; same here.
        let shape = [parameters.coneRadius, parameters.coneHeight, parameters.coneFlare, parameters.coneTextureSpan]
        if shape != coneShape || coneVertices == nil {
            let vertices = ConeMesh.vertices(
                radius: shape[0], height: shape[1], flare: shape[2], textureSpan: shape[3],
                frameWidth: Float(Self.width), frameHeight: Float(Self.height))
            coneVertices = vertices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
            coneShape = shape
        }
        if coneIndices == nil {
            coneIndices = ConeMesh.indices.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count)
            }
            let depth = MTLDepthStencilDescriptor()
            depth.depthCompareFunction = .lessEqual
            depth.isDepthWriteEnabled = true
            coneDepthState = device.makeDepthStencilState(descriptor: depth)
        }
        guard let coneVertices, let coneIndices, let coneDepthState else { return }

        // The 3D scene covers the canvas, which sits aspect-fitted in the drawable.
        let fit = min(drawableSize.x / canvasSize.x, drawableSize.y / canvasSize.y)
        let origin = 0.5 * (drawableSize - fit * canvasSize)
        encoder.setViewport(
            MTLViewport(
                originX: Double(origin.x), originY: Double(origin.y),
                width: Double(fit * canvasSize.x), height: Double(fit * canvasSize.y), znear: 0, zfar: 1))

        var uniforms = ConeUniforms(
            orientation: coneOrientation, coneRotation: parameters.coneRotation,
            canvasSize: canvasSize, frameSize: SIMD2(Float(Self.width), Float(Self.height)))
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(coneDepthState)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(coneVertices, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ConeUniforms>.stride, index: 1)
        encoder.setFragmentTexture(fbo, index: 0)
        encoder.drawIndexedPrimitives(
            type: .triangle, indexCount: ConeMesh.indices.count, indexType: .uint16,
            indexBuffer: coneIndices, indexBufferOffset: 0)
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

        let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.depthFormat, width: width, height: height, mipmapped: false)
        depthDescriptor.usage = .renderTarget
        depthDescriptor.storageMode = .private
        guard let depth = device.makeTexture(descriptor: depthDescriptor) else {
            throw Error.cannotAllocate("display depth")
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare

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

    /// One fullscreen pass into `target`, which is first cleared to white with
    /// `clearAlpha` unless `clear` is false. With no pipeline it only clears.
    private func encodePass(
        _ commandBuffer: MTLCommandBuffer, label: String, target: MTLTexture,
        pipeline: MTLRenderPipelineState?, textures: [MTLTexture],
        clear: Bool = true, clearAlpha: Double = 0,
        configure: (MTLRenderCommandEncoder) -> Void = { _ in }
    ) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = clear ? .clear : .load
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: clearAlpha)
        pass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = label
        if let pipeline {
            encoder.setRenderPipelineState(pipeline)
            for (index, texture) in textures.enumerated() {
                encoder.setFragmentTexture(texture, index: index)
            }
            configure(encoder)
            // A pass given no textures does its own drawing in `configure`.
            if !textures.isEmpty {
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        }
        encoder.endEncoding()
    }

    /// The two pipelines that draw into the view, which depend on its pixel format.
    private func displayPipelines(
        for format: MTLPixelFormat
    ) throws -> (flat: MTLRenderPipelineState, cone: MTLRenderPipelineState) {
        if let cached = displayPipelineCache[format] { return cached }
        let made = (
            flat: try Pipelines.make(
                pipelines.passes, fragment: "display_fragment", format: format, blended: false,
                depthFormat: Self.depthFormat),
            cone: try Pipelines.make(
                pipelines.cone, vertex: "cone_vertex", fragment: "cone_fragment", format: format,
                depthFormat: Self.depthFormat)
        )
        displayPipelineCache[format] = made
        return made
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
    let imadj: MTLRenderPipelineState
    let lumaScale: MTLRenderPipelineState
    let lumaHistogram: MTLComputePipelineState
    let lumaThresholds: MTLComputePipelineState
    let cone: MTLLibrary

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

        imadj = try Self.make(
            try shaders.makeLibrary(file: "ImAdj.metal"), fragment: "imadj_fragment", format: Renderer.offscreenFormat)

        let luma = try shaders.makeLibrary(file: "LumaScale.metal")
        lumaScale = try Self.make(luma, fragment: "luma_scale_fragment", format: Renderer.offscreenFormat)
        lumaHistogram = try luma.device.makeComputePipelineState(function: try luma.function(named: "luma_histogram"))
        lumaThresholds = try luma.device.makeComputePipelineState(function: try luma.function(named: "luma_thresholds"))
        cone = try shaders.makeLibrary(file: "Cone.metal")
    }

    /// `blended` reproduces ofEnableAlphaBlending(), which the OF app left on for
    /// everything it drew: glBlendFunc(SRC_ALPHA, ONE_MINUS_SRC_ALPHA) on all four
    /// channels. Note what that does to alpha itself: drawn onto a cleared target,
    /// a becomes a * a. Partly transparent areas therefore fade a little more with
    /// every pass they go through, and the look of the feedback depends on it.
    static func make(
        _ library: MTLLibrary, vertex: String = "fullscreen_vertex", fragment: String,
        format: MTLPixelFormat, blended: Bool = true, depthFormat: MTLPixelFormat = .invalid
    ) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = fragment
        descriptor.depthAttachmentPixelFormat = depthFormat
        descriptor.vertexFunction = try library.function(named: vertex)
        descriptor.fragmentFunction = try library.function(named: fragment)
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = format
        if blended {
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .sourceAlpha
            attachment.sourceAlphaBlendFactor = .sourceAlpha
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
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
        beforeFrame?()
        guard
            let descriptor = view.currentRenderPassDescriptor,
            let drawable = view.currentDrawable,
            let commandBuffer = queue.makeCommandBuffer()
        else { return }

        encodeFrame(into: commandBuffer)
        coneOrientation.advance(
            elapsed: Float(CFAbsoluteTimeGetCurrent() - startTime), spin: parameters.spin, drag: coneDrag)
        do {
            try encodeDisplay(
                into: commandBuffer, descriptor: descriptor,
                size: SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height)),
                format: view.colorPixelFormat)
        } catch {
            if !reportedDisplayError {
                reportedDisplayError = true
                FileHandle.standardError.write(Data("display pipeline: \(error)\n".utf8))
            }
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
