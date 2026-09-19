import Foundation
import Testing
import simd

@testable import WallpaperScopeCore

@MainActor
@Suite struct SymmetryRenderTests {
    let width = Renderer.width
    let height = Renderer.height

    /// A smooth image with no symmetry of its own that repeats exactly with the lattice.
    func latticePeriodicImage(_ lattice: Lattice) -> [UInt8] {
        let unskew = lattice.unskew
        var data = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let s = unskew * (SIMD2(Float(x) + 0.5, Float(y) + 0.5) - lattice.origin)
                let (a, b) = (2 * Float.pi * s.x, 2 * Float.pi * s.y)
                let i = (y * width + x) * 4
                data[i] = UInt8(255 * (0.5 + 0.4 * sin(a + 1) * cos(b + 0.3)))
                data[i + 1] = UInt8(255 * (0.5 + 0.4 * sin(b + 2)))
                data[i + 2] = UInt8(255 * (0.5 + 0.3 * sin(a + 2 * b + 0.5)))
            }
        }
        return data
    }

    func bilinear(_ pixels: [UInt8], at p: SIMD2<Float>) -> SIMD3<Float> {
        let q = p - 0.5
        let x0 = Int(floor(q.x))
        let y0 = Int(floor(q.y))
        let (fx, fy) = (q.x - Float(x0), q.y - Float(y0))
        func texel(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let i = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
            return SIMD3(Float(pixels[i]), Float(pixels[i + 1]), Float(pixels[i + 2]))
        }
        let top = texel(x0, y0) * (1 - fx) + texel(x0 + 1, y0) * fx
        let bottom = texel(x0, y0 + 1) * (1 - fx) + texel(x0 + 1, y0 + 1) * fx
        return top * (1 - fy) + bottom * fy
    }

    /// The defining property, tested end to end on the GPU: the output has the
    /// symmetry of the group. Infinite-range mode with a lattice-periodic input makes
    /// that exact (up to resampling), independent of the distance weighting.
    ///
    /// The symmetry operations used for the comparison come from the CPU tables, so
    /// this also checks the Swift and MSL sector lookups, the matrix packing and the
    /// buffer uploads against each other.
    @Test(arguments: SymmetryGroup.allCases)
    func outputIsInvariantUnderItsGroup(group: SymmetryGroup) throws {
        let tables = SymmetryTables.tables(for: group)
        let parameters = Parameters()
        parameters.symmetryID = group.rawValue
        parameters.infiniteRange = true
        parameters.latticeRange = 2
        // Small cells, so the 5x5 block of cells that gets sampled stays inside the frame.
        parameters.latticeScale = 60
        parameters.latticeAspectRatio = 0.8
        parameters.latticeAngle = 1.0
        parameters.latticeRotation = 0.35

        let renderer = try Renderer(parameters: parameters)
        _ = renderer.renderOffscreen()  // settles renderer.lattice
        let lattice = renderer.lattice
        renderer.inputOverride = renderer.makeTexture(
            rgba: latticePeriodicImage(lattice), width: width, height: height)
        let output = renderer.renderOffscreen()

        var generator = SystemRandomNumberGenerator()
        var worst: Float = 0
        var spread = SIMD3<Float>(repeating: 0)
        var first: SIMD3<Float>?
        for _ in 0..<300 {
            let pixel = SIMD2(
                Float(Int.random(in: 400..<900, using: &generator)) + 0.5,
                Float(Int.random(in: 300..<660, using: &generator)) + 0.5)
            let here = bilinear(output, at: pixel)
            spread = simd_max(spread, simd_abs(here - (first ?? here)))
            first = first ?? here

            let s = lattice.unskew * (pixel - lattice.origin)
            let cell = s - floor(s)
            let d0 = tables.domain(group, at: cell)
            for d1 in 0..<tables.domainCount(group) {
                let image = tables.transform(group, from: d0, to: d1) * SIMD3(cell.x, cell.y, 1)
                let there = lattice.origin + lattice.skew * (floor(s) + SIMD2(image.x, image.y))
                worst = max(worst, simd_reduce_max(simd_abs(bilinear(output, at: there) - here)))
            }
        }

        #expect(worst <= 6, "\(group.label): symmetric points differ by up to \(worst) of 255")
        // Guard against a trivially "symmetric" flat output.
        #expect(simd_reduce_max(spread) > 40, "\(group.label): output is nearly constant")
        // No error colours from the shader.
        let errorColour = stride(from: 0, to: output.count, by: 4).contains {
            let (r, g, b) = (output[$0], output[$0 + 1], output[$0 + 2])
            return (r == 255 && g == 255 && b == 0) || (r == 255 && g == 0 && b == 0)
        }
        #expect(!errorColour, "\(group.label): sector lookup failed somewhere")
    }

    /// Under the default finite-range weighting with no feedback, a P1 pattern with a
    /// single cell's worth of reach is just the (colour-processed) input.
    @Test func defaultParametersRenderAnOpaqueImage() throws {
        let renderer = try Renderer(parameters: Parameters())
        let output = renderer.renderOffscreen()
        let alphas = stride(from: 3, to: output.count, by: 4 * 997).map { output[$0] }
        #expect(alphas.allSatisfy { $0 == 255 })
    }

    /// Writes a contact sheet of every group for looking at. Opt-in via the environment.
    @Test func contactSheet() throws {
        guard let path = ProcessInfo.processInfo.environment["WALLPAPER_SCOPE_SNAPSHOT_DIR"] else { return }
        let groups = SymmetryGroup.allCases
        let (columns, rows, step) = (5, 4, 4)
        let (tileW, tileH) = (width / step, height / step)
        var sheet = [UInt8](repeating: 255, count: columns * tileW * rows * tileH * 4)

        for (index, group) in groups.enumerated() {
            let parameters = Parameters()
            parameters.symmetryID = group.rawValue
            parameters.latticeScale = 330
            parameters.latticeAspectRatio = 0.75
            parameters.latticeAngle = 1.15
            parameters.latticeRotation = 0.2
            parameters.weightRange = 1200
            let output = try Renderer(parameters: parameters).renderOffscreen()

            let (tileX, tileY) = (index % columns * tileW, index / columns * tileH)
            for y in 0..<tileH {
                for x in 0..<tileW {
                    let from = (y * step * width + x * step) * 4
                    let to = ((tileY + y) * columns * tileW + tileX + x) * 4
                    let border = x == 0 || y == 0
                    for c in 0..<3 { sheet[to + c] = border ? 255 : output[from + c] }
                }
            }
        }
        try PNGWriter.write(
            rgba: sheet, width: columns * tileW, height: rows * tileH,
            to: URL(fileURLWithPath: path).appendingPathComponent("groups.png"))
    }
}
