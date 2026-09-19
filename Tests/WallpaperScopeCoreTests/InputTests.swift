import Foundation
import Metal
import Testing
import simd

@testable import WallpaperScopeCore

@MainActor
@Suite struct InputTests {
    let width = Renderer.width
    let height = Renderer.height
    var pattern: [UInt8] { TestPattern.pixels(width: width, height: height) }

    func pixel(_ pixels: [UInt8], _ x: Int, _ y: Int, rowWidth: Int? = nil) -> SIMD4<Float> {
        let i = (y * (rowWidth ?? width) + x) * 4
        return SIMD4(Float(pixels[i]), Float(pixels[i + 1]), Float(pixels[i + 2]), Float(pixels[i + 3]))
    }

    func close(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ tolerance: Float = 1.5) -> Bool {
        simd_reduce_max(simd_abs(a - b)) <= tolerance
    }

    /// A renderer showing just the composited inputs, with layer 0 a still of the test pattern.
    func makeRenderer(_ configure: (inout InputLayer) -> Void = { _ in }) throws -> Renderer {
        let parameters = Parameters()
        let renderer = try Renderer(parameters: parameters)
        renderer.bypassSymmetry = true
        renderer.setImage(
            LayerImage(pixels: pattern, imageSize: SIMD2(Float(width), Float(height))), layer: 0)
        configure(&parameters.inputs[0])
        return renderer
    }

    /// imadj's rotation matrix is the identity at angle = pi/2, not at 0.
    @Test func quarterPiTimesTwoIsTheIdentity() throws {
        let renderer = try makeRenderer { $0.angle = .pi / 2 }
        let output = renderer.renderOffscreen()
        let pattern = pattern
        for (x, y) in [(3, 3), (200, 300), (641, 481), (1270, 950)] {
            #expect(close(pixel(output, x, y), pixel(pattern, x, y)), "(\(x), \(y))")
        }
    }

    /// At the default angle of 0 the source is turned a quarter turn about its
    /// centre, and what that leaves uncovered is white.
    @Test func defaultAngleIsAQuarterTurn() throws {
        let renderer = try makeRenderer()
        let output = renderer.renderOffscreen()
        let pattern = pattern
        let centre = SIMD2<Float>(Float(width) / 2, Float(height) / 2)
        for (x, y) in [(400, 300), (700, 600), (900, 200)] {
            let d = SIMD2(Float(x) + 0.5, Float(y) + 0.5) - centre
            let source = SIMD2(-d.y, d.x) + centre  // rot * d
            #expect(close(pixel(output, x, y), pixel(pattern, Int(source.x), Int(source.y))), "(\(x), \(y))")
        }
        // (20, 480) would read from y = -140: outside the source.
        #expect(pixel(output, 20, 480) == SIMD4(255, 255, 255, 255))
    }

    @Test func scaleZoomsAboutTheCentre() throws {
        // scale slider s zooms in by e^s.
        let renderer = try makeRenderer {
            $0.angle = .pi / 2
            $0.scale = log(2)
        }
        let output = renderer.renderOffscreen()
        let pattern = pattern
        // Output (840, 580) is 200, 100 from the centre; it shows the source 100, 50 from the centre.
        #expect(close(pixel(output, 840, 580), pixel(pattern, 740, 530), 3))
    }

    /// Spotlight: opaque out to radius * width from the centre, then a linear fade
    /// over 100 * margin pixels. The pass is blended onto a cleared target, so alpha
    /// a arrives as a * a and colour c as c * a + (1 - a).
    @Test func spotlightFadesToTransparent() throws {
        let renderer = try makeRenderer {
            $0.angle = .pi / 2
            $0.spotlight = 0.25  // 320 px
            $0.spotlightMargin = 1  // 100 px
        }
        // Read `filter` itself: the returned fbo is one more blended pass downstream.
        _ = renderer.renderOffscreen()
        let output = renderer.readPixels(renderer.filter)
        let pattern = pattern

        #expect(close(pixel(output, 640 + 300, 480), pixel(pattern, 640 + 300, 480)))

        let halfway = pixel(output, 640 + 370, 480)  // r = 370.5: alpha just under one half
        let source = pixel(pattern, 640 + 370, 480)
        let a: Float = (-370.5 + 320 + 100) / 100
        let expected = SIMD4(
            source.x * a + 255 * (1 - a), source.y * a + 255 * (1 - a), source.z * a + 255 * (1 - a), 255 * a * a)
        #expect(close(halfway, expected, 2))

        #expect(pixel(output, 640 + 430, 480) == SIMD4(255, 255, 255, 0))
    }

    @Test func offsetMovesTheLayerAndLeavesTheRestClear() throws {
        let renderer = try makeRenderer {
            $0.angle = .pi / 2
            $0.x = 0.25  // 320 px
        }
        let output = renderer.renderOffscreen()
        #expect(pixel(output, 100, 480) == SIMD4(255, 255, 255, 0))
        #expect(close(pixel(output, 320 + 50, 480), pixel(pattern, 50, 480)))
    }

    func gradientCamera(_ renderer: Renderer, _ cw: Int, _ ch: Int) throws -> [UInt8] {
        var frame = [UInt8](repeating: 255, count: cw * ch * 4)
        for y in 0..<ch {
            for x in 0..<cw {
                let i = (y * cw + x) * 4
                (frame[i], frame[i + 1], frame[i + 2]) = (UInt8(x * 255 / cw), UInt8(y * 255 / ch), 60)
            }
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: cw, height: ch, mipmapped: false)
        descriptor.storageMode = .shared
        let texture = try #require(renderer.device.makeTexture(descriptor: descriptor))
        frame.withUnsafeBytes {
            texture.replace(
                region: MTLRegionMake2D(0, 0, cw, ch), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: cw * 4)
        }
        renderer.cameraFrame = { texture }
        return frame
    }

    /// 4:3 video, as the OF app had, fills the 4:3 frame exactly.
    @Test func fourByThreeCameraFillsTheFrame() throws {
        let parameters = Parameters()
        parameters.inputs[0].angle = .pi / 2
        let renderer = try Renderer(parameters: parameters)
        renderer.bypassSymmetry = true
        let frame = try gradientCamera(renderer, 640, 480)

        let output = renderer.renderOffscreen()
        for (x, y) in [(101, 201), (801, 301), (1201, 901)] {
            #expect(close(pixel(output, x, y), pixel(frame, x / 2, y / 2, rowWidth: 640), 2), "(\(x), \(y))")
        }
    }

    /// 16:9 video is centre-cropped to 4:3 rather than squashed: 1280 x 720 shows
    /// its middle 960 columns.
    @Test func wideCameraIsCroppedNotSquashed() throws {
        let parameters = Parameters()
        parameters.inputs[0].angle = .pi / 2
        let renderer = try Renderer(parameters: parameters)
        renderer.bypassSymmetry = true
        let frame = try gradientCamera(renderer, 1280, 720)

        let source = InputSource.camera(textureSize: SIMD2(1280, 720), frameSize: SIMD2(1280, 960))
        #expect(source.cropOrigin == SIMD2(160, 0))
        #expect(source.cropSize == SIMD2(960, 720))
        // 100 px of margin on a 640 wide source is 150 px on a 960 wide one.
        #expect(source.marginUnit == 150)

        let output = renderer.renderOffscreen()
        for (x, y) in [(100, 200), (800, 300), (1200, 900)] {
            let expected = pixel(frame, 160 + x * 3 / 4, y * 3 / 4, rowWidth: 1280)
            #expect(close(pixel(output, x, y), expected, 2), "(\(x), \(y))")
        }
    }

    /// Later layers are drawn over earlier ones, through their own spotlight.
    @Test func layersStackInOrder() throws {
        let renderer = try makeRenderer { $0.angle = .pi / 2 }
        let red = [UInt8](repeating: 0, count: width * height * 4).enumerated().map { i, _ in
            UInt8(i % 4 == 0 || i % 4 == 3 ? 255 : 0)
        }
        renderer.setImage(LayerImage(pixels: red, imageSize: SIMD2(Float(width), Float(height))), layer: 1)
        renderer.parameters.inputs[1].spotlight = 0.1  // 128 px
        renderer.parameters.inputs[1].spotlightMargin = 0.01

        let output = renderer.renderOffscreen()
        #expect(close(pixel(output, 640, 480), SIMD4(255, 0, 0, 255)))
        #expect(close(pixel(output, 640 + 300, 480), pixel(pattern, 640 + 300, 480)))
    }

    @Test func imageLoaderReproducesTheOFDragAndDrop() throws {
        // A 4 x 2 image: opaque red, then half-transparent blue.
        var source = [UInt8]()
        for _ in 0..<2 {
            source += [255, 0, 0, 255, 255, 0, 0, 255, 0, 0, 255, 128, 0, 0, 255, 128]
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wallpaper-scope-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try PNGWriter.write(rgba: source, width: 4, height: 2, to: url)

        let image = try ImageLoader.load(url, frameWidth: 8, frameHeight: 4)
        #expect(image.imageSize == SIMD2(4, 2))
        // Top-left, unscaled.
        #expect(close(pixel(image.pixels, 0, 0, rowWidth: 8), SIMD4(255, 0, 0, 255)))
        // Blue at half alpha over white, alpha squared: (127, 127, 255, 64).
        #expect(close(pixel(image.pixels, 3, 1, rowWidth: 8), SIMD4(127, 127, 255, 64), 2))
        // Beyond the image: the cleared FBO.
        #expect(pixel(image.pixels, 5, 1, rowWidth: 8) == SIMD4(255, 255, 255, 0))
        #expect(pixel(image.pixels, 1, 3, rowWidth: 8) == SIMD4(255, 255, 255, 0))
    }

    @Test func droppedFilesFillTheLayersInOrder() throws {
        let renderer = try Renderer(parameters: Parameters())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wallpaper-scope-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let image = directory.appendingPathComponent("a.png")
        try PNGWriter.write(rgba: [10, 20, 30, 255], width: 1, height: 1, to: image)
        let notes = directory.appendingPathComponent("notes.txt")
        try "hello".write(to: notes, atomically: true, encoding: .utf8)

        let rejected = renderer.loadImages([notes, image])
        #expect(rejected == [notes])
        #expect(!renderer.parameters.inputs[0].useCamera && renderer.parameters.inputs[0].active)
        #expect(!renderer.parameters.inputs[1].active)
    }
}
