import Foundation
import Testing
import simd

@testable import WallpaperScopeCore

@Suite struct ConeGeometryTests {
    @Test func meshIsAFlaredTubeOfRings() {
        let vertices = ConeMesh.vertices(
            radius: 1, height: 1, flare: 0.7, textureSpan: 0.7, frameWidth: 1280, frameHeight: 960)
        #expect(vertices.count == 5 * 33)
        #expect(ConeMesh.indices.count == 4 * 32 * 6)
        #expect(ConeMesh.indices.allSatisfy { Int($0) < vertices.count })

        // Base ring: radius WW, at z = 0. Top ring: 4 * 250 * 0.7 wider, 4/5 of 4.5 * HH up.
        let base = vertices[0].position
        #expect(abs(simd_length(SIMD2(base.x, base.y)) - 1280) < 1e-2 && base.z == 0)
        let top = vertices[4 * 33 + 8].position
        #expect(abs(simd_length(SIMD2(top.x, top.y)) - (1280 + 700)) < 1e-2)
        #expect(abs(top.z - 0.8 * 4.5 * 960) < 1e-2)

        // The seam is doubled so the texture runs 0...WW once round.
        #expect(vertices[0].texCoord.x == 0 && vertices[32].texCoord.x == 1280)
        #expect(simd_length(vertices[0].position - vertices[32].position) < 1e-2)
        #expect(abs(vertices[4 * 33].texCoord.y - 0.8 * 960 * 0.7) < 1e-3)
    }

    @Test func uniformsMatchMetalLayout() {
        #expect(MemoryLayout<ConeUniforms>.stride == 240)
        #expect(MemoryLayout<ConeUniforms>.offset(of: \.normal) == 128)
        #expect(MemoryLayout<ConeUniforms>.offset(of: \.light0Diffuse) == 192)
        #expect(MemoryLayout<ConeVertex>.stride == 32)
        #expect(MemoryLayout<ConeVertex>.offset(of: \.texCoord) == 16)
    }

    func angle(_ orientation: ConeOrientation) -> Float { orientation.quaternion.angle * 180 / .pi }

    /// The OF code's radians-as-degrees slip: the vessel starts a degree or two off end-on.
    @Test func startsAlmostEndOn() {
        let axis = ConeOrientation().quaternion.act(SIMD3<Float>(0, 0, 1))
        #expect(axis.z > 0.999)
        #expect(angle(ConeOrientation()) < 2.5)
    }

    /// ofNode::rotateDeg() turns about world axes, after what is already there.
    @Test func rotationsComposeAboutWorldAxes() {
        var orientation = ConeOrientation()
        orientation.quaternion = simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
        orientation.rotate(degrees: 90, about: SIMD3(1, 0, 0))  // z -> -y
        orientation.rotate(degrees: 90, about: SIMD3(0, 1, 0))  // -y is on the axis: unmoved
        let axis = orientation.quaternion.act(SIMD3<Float>(0, 0, 1))
        #expect(simd_length(axis - SIMD3(0, -1, 0)) < 1e-5)
    }

    @Test func spinsSlowlyAndFollowsTheMouse() {
        var orientation = ConeOrientation()
        let start = orientation
        orientation.advance(elapsed: 0, spin: true, drag: nil)  // cos(0) = 1 degree
        #expect(abs(angle(orientation) - angle(start)) < 1.1 && orientation != start)

        var still = ConeOrientation()
        still.advance(elapsed: 0, spin: false, drag: nil)
        #expect(simd_length(still.quaternion.vector - start.quaternion.vector) < 1e-6)

        // Dragging is absolute: the same pointer gives the same orientation however
        // long it is held, 100 degrees per unit.
        var dragged = ConeOrientation()
        for _ in 0..<5 { dragged.advance(elapsed: 3, spin: true, drag: SIMD2(0.5, 0)) }
        var expected = ConeOrientation()
        expected.quaternion = simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
        expected.rotate(degrees: .pi / 2, about: SIMD3(1, 0, 0))
        expected.rotate(degrees: 50, about: SIMD3(0, 1, 0))
        #expect(simd_length(dragged.quaternion.vector - expected.quaternion.vector) < 1e-5)
    }

    /// One world unit is one canvas pixel at z = 0, origin mid-canvas, y up.
    @Test func cameraMapsWorldUnitsToCanvasPixels() {
        let canvas = SIMD2<Float>(2620, 1980)
        let u = ConeUniforms(
            orientation: ConeOrientation(), coneRotation: 0, canvasSize: canvas, frameSize: SIMD2(1280, 960))
        let view = ConeUniforms.translation(SIMD3(0, 0, -canvas.y / (2 * tan(Float.pi / 6))))
        // A quarter of the canvas up and right of centre.
        let clip = u.projection * (view * SIMD4<Float>(655, 495, 0, 1))
        #expect(abs(clip.x / clip.w - 0.5) < 1e-4 && abs(clip.y / clip.w - 0.5) < 1e-4)
        #expect(clip.z / clip.w > 0 && clip.z / clip.w < 1)
    }
}

@MainActor
@Suite struct ConeRenderTests {
    func pixel(_ pixels: [UInt8], _ x: Int, _ y: Int, rowWidth: Int) -> [UInt8] {
        let i = (y * rowWidth + x) * 4
        return Array(pixels[i..<i + 4])
    }

    /// End-on, the vessel is a ring around the middle of the OF-sized canvas: open
    /// in the middle, pattern on its wall, white beyond.
    @Test func vesselIsARingAtTheCentreOfTheCanvas() throws {
        let renderer = try Renderer(parameters: Parameters())
        let (w, h) = (Int(Renderer.canvasSizeWithCone.width) / 2, Int(Renderer.canvasSizeWithCone.height) / 2)
        let display = try renderer.renderDisplayOffscreen(width: w, height: h)
        let (cx, cy) = (w / 2, h / 2)
        let white: [UInt8] = [255, 255, 255, 255]

        // Below centre is below the strip, so anything not white there is the vessel.
        // At half scale the wall spans roughly 96...210 px from the centre.
        #expect(pixel(display, cx, cy + 50, rowWidth: w) == white)  // through the open middle
        #expect(pixel(display, cx, cy + 150, rowWidth: w) != white)  // the wall
        #expect(pixel(display, cx, cy + 300, rowWidth: w) == white)  // outside
        #expect(pixel(display, cx + 150, cy + 100, rowWidth: w) != white)

        renderer.parameters.hideCone = true
        let strip = try renderer.renderDisplayOffscreen(
            width: Int(Renderer.canvasSize.width) / 2, height: Int(Renderer.canvasSize.height) / 2)
        #expect(pixel(strip, cx, 10, rowWidth: w) == white)
    }

    @Test func snapshots() throws {
        guard let path = ProcessInfo.processInfo.environment["WALLPAPER_SCOPE_SNAPSHOT_DIR"] else { return }
        let parameters = Parameters()
        parameters.symmetryID = SymmetryGroup.p6m.rawValue
        parameters.logMix = -0.35
        let renderer = try Renderer(parameters: parameters)
        for _ in 0..<40 { autoreleasepool { _ = renderer.renderOffscreen() } }
        let (w, h) = (Int(Renderer.canvasSizeWithCone.width) / 2, Int(Renderer.canvasSizeWithCone.height) / 2)

        try PNGWriter.write(
            rgba: try renderer.renderDisplayOffscreen(width: w, height: h), width: w, height: h,
            to: URL(fileURLWithPath: path).appendingPathComponent("cone-end-on.png"))

        renderer.coneOrientation.advance(elapsed: 0, spin: false, drag: SIMD2(0.55, -0.35))
        try PNGWriter.write(
            rgba: try renderer.renderDisplayOffscreen(width: w, height: h), width: w, height: h,
            to: URL(fileURLWithPath: path).appendingPathComponent("cone-dragged.png"))
    }
}
