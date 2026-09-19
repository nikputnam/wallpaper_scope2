import Foundation
import Metal
import Testing

@testable import WallpaperScopeCore

@Suite struct UniformsLayoutTests {
    // Sizes and offsets here are the MSL layout of the matching structs; Common.metal
    // and Passes.metal static_assert the same sizes from their side.
    @Test func uniformsMatchMetalLayout() {
        #expect(MemoryLayout<Uniforms>.stride == 144)
        #expect(MemoryLayout<Uniforms>.offset(of: \.unskew) == 0)
        #expect(MemoryLayout<Uniforms>.offset(of: \.skew) == 16)
        #expect(MemoryLayout<Uniforms>.offset(of: \.mouse) == 32)
        #expect(MemoryLayout<Uniforms>.offset(of: \.origin) == 40)
        #expect(MemoryLayout<Uniforms>.offset(of: \.e1) == 48)
        #expect(MemoryLayout<Uniforms>.offset(of: \.e2) == 56)
        #expect(MemoryLayout<Uniforms>.offset(of: \.width) == 64)
        #expect(MemoryLayout<Uniforms>.offset(of: \.weightRange) == 104)
        #expect(MemoryLayout<Uniforms>.offset(of: \.checkerboard) == 108)
        #expect(MemoryLayout<Uniforms>.offset(of: \.rangeMode) == 132)
    }

    @Test func displayUniformsMatchMetalLayout() {
        #expect(MemoryLayout<DisplayUniforms>.stride == 32)
        #expect(MemoryLayout<DisplayUniforms>.offset(of: \.imageSize) == 8)
        #expect(MemoryLayout<DisplayUniforms>.offset(of: \.canvasSize) == 16)
        #expect(MemoryLayout<DisplayUniforms>.offset(of: \.padding) == 24)
        #expect(MemoryLayout<DisplayUniforms>.offset(of: \.copies) == 28)
    }

    @Test func inputUniformsMatchMetalLayout() {
        #expect(MemoryLayout<InputUniforms>.stride == 56)
        #expect(MemoryLayout<InputUniforms>.offset(of: \.frameSize) == 8)
        #expect(MemoryLayout<InputUniforms>.offset(of: \.texScale) == 16)
        #expect(MemoryLayout<InputUniforms>.offset(of: \.texOrigin) == 24)
        #expect(MemoryLayout<InputUniforms>.offset(of: \.width) == 32)
        #expect(MemoryLayout<InputUniforms>.offset(of: \.w) == 52)
    }
}

@MainActor
@Suite struct ParametersTests {
    @Test func defaultsLieInsideTheirRanges() {
        let parameters = Parameters()
        for spec in Parameters.floatSpecs {
            #expect(spec.range.contains(parameters[keyPath: spec.keyPath]), "\(spec.label)")
        }
        for spec in Parameters.intSpecs {
            #expect(spec.range.contains(parameters[keyPath: spec.keyPath]), "\(spec.label)")
        }
    }

    @Test func normalizedSetSpansTheRange() throws {
        let parameters = Parameters()
        let scale = try #require(Parameters.floatSpecs.first { $0.label == "lattice scale" })
        parameters.set(scale, normalized: 0)
        #expect(parameters.latticeScale == 4)
        parameters.set(scale, normalized: 1)
        #expect(parameters.latticeScale == 600)
        parameters.set(scale, normalized: 2)
        #expect(parameters.latticeScale == 600)
    }

    @Test func firstInputIsTheCamera() {
        let parameters = Parameters()
        #expect(parameters.inputs.count == 3)
        #expect(parameters.inputs[0].useCamera && parameters.inputs[0].active)
        #expect(!parameters.inputs[1].active && !parameters.inputs[2].active)
    }
}

@MainActor
@Suite struct RenderTests {
    let width = Renderer.width
    let height = Renderer.height

    func pixel(_ pixels: [UInt8], _ x: Int, _ y: Int, rowWidth: Int) -> [UInt8] {
        let i = (y * rowWidth + x) * 4
        return Array(pixels[i..<i + 4])
    }

    @Test func shadersCompileFromBundledSource() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try ShaderLibrary(device: device, directory: ShaderLibrary.bundledDirectory)
            .makeLibrary(file: "Passes.metal")
        #expect(Set(library.functionNames) == ["fullscreen_vertex", "copy_fragment", "display_fragment"])

        let wallpaper = try ShaderLibrary(device: device, directory: ShaderLibrary.bundledDirectory)
            .makeLibrary(file: "Wallpaper.metal")
        #expect(wallpaper.functionNames.contains("wallpaper_fragment"))

        let hexagonal = try ShaderLibrary(device: device, directory: ShaderLibrary.bundledDirectory)
            .makeLibrary(file: "Hexagonal.metal")
        #expect(hexagonal.functionNames.contains("hexagonal_fragment"))
    }

    /// With pixel coordinates sampled at pixel centres, two copy passes must
    /// reproduce the input exactly: no flip, no half-pixel shift, no colour change.
    @Test func passthroughIsPixelExact() throws {
        let renderer = try Renderer(parameters: Parameters())
        renderer.bypassSymmetry = true
        renderer.inputOverride = renderer.makeTexture(
            rgba: TestPattern.pixels(width: width, height: height), width: width, height: height)
        let output = renderer.renderOffscreen()
        #expect(output == TestPattern.pixels(width: width, height: height))
    }

    @Test func displayShowsTwoCopiesOnWhite() throws {
        let parameters = Parameters()
        parameters.hideCone = true  // just the strip
        let renderer = try Renderer(parameters: parameters)
        renderer.bypassSymmetry = true
        renderer.inputOverride = renderer.makeTexture(
            rgba: TestPattern.pixels(width: width, height: height), width: width, height: height)
        // Canvas at 1:1, so display pixels map straight onto pattern pixels.
        let w = Int(Renderer.canvasSize.width)
        let h = Int(Renderer.canvasSize.height)
        let display = try renderer.renderDisplayOffscreen(width: w, height: h)
        let pattern = TestPattern.pixels(width: width, height: height)
        let pad = Int(Renderer.padding)

        #expect(pixel(display, 5, 5, rowWidth: w) == [255, 255, 255, 255])
        #expect(pixel(display, w - 5, h - 5, rowWidth: w) == [255, 255, 255, 255])
        for (x, y) in [(0, 0), (333, 77), (width - 1, height - 1)] {
            let expected = pixel(pattern, x, y, rowWidth: width)
            #expect(pixel(display, pad + x, pad + y, rowWidth: w) == expected)
            #expect(pixel(display, pad + width + x, pad + y, rowWidth: w) == expected)
        }

        if let path = ProcessInfo.processInfo.environment["WALLPAPER_SCOPE_SNAPSHOT_DIR"] {
            let half = try renderer.renderDisplayOffscreen(width: w / 2, height: h / 2 + 100)
            try PNGWriter.write(
                rgba: half, width: w / 2, height: h / 2 + 100,
                to: URL(fileURLWithPath: path).appendingPathComponent("phase0-display.png"))
        }
    }

    @Test func reloadKeepsRendering() throws {
        let renderer = try Renderer(parameters: Parameters())
        renderer.bypassSymmetry = true
        renderer.inputOverride = renderer.makeTexture(
            rgba: TestPattern.pixels(width: width, height: height), width: width, height: height)
        try renderer.reloadShaders()
        #expect(renderer.renderOffscreen() == TestPattern.pixels(width: width, height: height))
    }
}
