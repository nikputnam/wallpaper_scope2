import Foundation
import Testing
import simd

@testable import WallpaperScopeCore

@Suite struct LumaHistogramTests {
    @Test func thresholdsCutOffTenPercentAtEachEnd() {
        // 1000 samples: 50 in bin 10, 100 in bin 20, 700 in bin 100, 100 in bin 200, 50 in bin 250.
        var counts = [UInt32](repeating: 0, count: LumaHistogram.binCount + 1)
        counts[10] = 50
        counts[20] = 100
        counts[100] = 700
        counts[200] = 100
        counts[250] = 50
        let (low, high) = LumaHistogram.thresholds(counts: counts, sampleCount: 1000)
        // The scans stop one bin past the one that reaches 10%, as in the OF app.
        #expect(low == 21.0 / 256)
        #expect(high == 199.0 / 256)
    }

    @Test func samplesEveryThirtyFirstPixel() {
        let pixels = [UInt8](repeating: 255, count: 100 * 4)
        let counts = LumaHistogram.counts(rgba: pixels)
        #expect(counts.reduce(0, +) == UInt32(LumaHistogram.sampleCount(width: 10, height: 10)))
        // Pure white is 255/256 of full scale: bin 254 after float rounding, or 255.
        #expect(counts[254] + counts[255] == 4)
    }
}

@MainActor
@Suite struct FeedbackTests {
    let width = Renderer.width
    let height = Renderer.height

    func pixel(_ pixels: [UInt8], _ x: Int, _ y: Int) -> SIMD4<Float> {
        let i = (y * width + x) * 4
        return SIMD4(Float(pixels[i]), Float(pixels[i + 1]), Float(pixels[i + 2]), Float(pixels[i + 3]))
    }

    func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = min(max((x - e0) / (e1 - e0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Every OF draw was blended with (SRC_ALPHA, ONE_MINUS_SRC_ALPHA) on all four
    /// channels onto a target cleared to (1, 1, 1, 0). A half-transparent input
    /// should therefore come through each pass tinted towards white and with its
    /// alpha squared.
    @Test func passesBlendTheWayOpenFrameworksDid() throws {
        let renderer = try Renderer(parameters: Parameters())
        renderer.bypassSymmetry = true
        var input = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: input.count, by: 4) {
            (input[i], input[i + 1], input[i + 2], input[i + 3]) = (200, 100, 0, 128)
        }
        renderer.inputOverride = renderer.makeTexture(rgba: input, width: width, height: height)

        _ = renderer.renderOffscreen()
        func blend(_ c: SIMD4<Float>) -> SIMD4<Float> {
            let a = c.w
            return SIMD4(c.x * a + 1 - a, c.y * a + 1 - a, c.z * a + 1 - a, a * a)
        }
        let source = SIMD4<Float>(200, 100, 0, 128) / 255
        let inFilter = blend(source)
        let inFbo = blend(inFilter)

        let filter = pixel(renderer.readPixels(renderer.filter), 640, 480) / 255
        let fbo = pixel(renderer.readPixels(renderer.fbo), 640, 480) / 255
        #expect(simd_reduce_max(simd_abs(filter - inFilter)) < 1.5 / 255)
        #expect(simd_reduce_max(simd_abs(fbo - inFbo)) < 2.5 / 255)
    }

    @Test func gpuThresholdsMatchTheCPUReference() throws {
        let renderer = try Renderer(parameters: Parameters())
        _ = renderer.renderOffscreen()  // frame 0 feeds back unlevelled
        let output = renderer.renderOffscreen()

        let expected = LumaHistogram.thresholds(
            counts: LumaHistogram.counts(rgba: output),
            sampleCount: LumaHistogram.sampleCount(width: width, height: height))
        let actual = renderer.latestLumaThresholds
        #expect(actual.low == expected.low)
        #expect(actual.high == expected.high)
        #expect(actual.low > 0 && actual.high < 1 && actual.low < actual.high)
    }

    @Test func feedbackIsTheLevelledPattern() throws {
        let renderer = try Renderer(parameters: Parameters())
        _ = renderer.renderOffscreen()
        let output = renderer.renderOffscreen()
        let feedback = renderer.readPixels(renderer.feedback)
        let (low, high) = renderer.latestLumaThresholds

        for (x, y) in [(100, 100), (640, 480), (1000, 700), (333, 801)] {
            let o = pixel(output, x, y) / 255
            let f = pixel(feedback, x, y) / 255
            for c in 0..<3 {
                #expect(abs(f[c] - smoothstep(low, high, o[c])) < 2.5 / 255, "(\(x), \(y)) channel \(c)")
            }
            #expect(f.w == 1)
        }
    }

    @Test func firstFrameFeedsBackUnlevelled() throws {
        let renderer = try Renderer(parameters: Parameters())
        let output = renderer.renderOffscreen()
        #expect(renderer.readPixels(renderer.feedback) == output)
    }

    /// With mix turned up the previous frame takes part in the next one.
    @Test func feedbackChangesTheNextFrame() throws {
        func render(logMix: Float) throws -> [UInt8] {
            let parameters = Parameters()
            parameters.symmetryID = SymmetryGroup.p4m.rawValue
            parameters.logMix = logMix
            let renderer = try Renderer(parameters: parameters)
            for _ in 0..<4 { _ = renderer.renderOffscreen() }
            return renderer.renderOffscreen()
        }
        let without = try render(logMix: 0)
        let with = try render(logMix: -1)
        let differing = stride(from: 0, to: with.count, by: 4 * 101).filter {
            abs(Int(with[$0]) - Int(without[$0])) > 8
        }.count
        #expect(differing > 500)
    }

    @Test func pauseFreezesTheLoop() throws {
        let parameters = Parameters()
        parameters.logMix = -1
        let renderer = try Renderer(parameters: parameters)
        for _ in 0..<3 { _ = renderer.renderOffscreen() }
        let frame = renderer.frameIndex

        parameters.paused = true
        let frozen = renderer.renderOffscreen()
        #expect(renderer.renderOffscreen() == frozen)
        #expect(renderer.frameIndex == frame)

        parameters.paused = false
        #expect(renderer.renderOffscreen() != frozen)
    }

    @Test func clearFeedbackEmptiesTheLoop() throws {
        let renderer = try Renderer(parameters: Parameters())
        _ = renderer.renderOffscreen()
        renderer.clearFeedback()
        #expect(pixel(renderer.readPixels(renderer.feedback), 640, 480) == SIMD4(255, 255, 255, 0))
        renderer.clearFeedback(opaque: true)
        #expect(pixel(renderer.readPixels(renderer.feedback), 640, 480) == SIMD4(255, 255, 255, 255))
    }

    /// Post checkerboard inverts every other lattice cell of the displayed pattern.
    /// With a lattice-periodic input all cells start out alike, so a pixel and its
    /// neighbour one cell over must come out as negatives of each other.
    @Test func postCheckerboardInvertsAlternateCells() throws {
        let parameters = Parameters()
        parameters.symmetryID = SymmetryGroup.p1.rawValue
        parameters.infiniteRange = true
        // Big cells keep the gradients gentle: the levelling and the two value
        // curves steepen them a lot, and the comparison below has to resample.
        // (Samples falling outside the frame do not matter here: in P1 with a
        // periodic input every sample of a pixel has the same colour.)
        parameters.latticeScale = 180
        parameters.latticeAspectRatio = 0.8
        parameters.postCheckerboard = true
        let renderer = try Renderer(parameters: parameters)
        _ = renderer.renderOffscreen()
        let lattice = renderer.lattice
        renderer.inputOverride = renderer.makeTexture(
            rgba: SymmetryRenderTests().latticePeriodicImage(lattice), width: width, height: height)
        _ = renderer.renderOffscreen()
        let output = renderer.renderOffscreen()

        var worst: Float = 0
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let p = SIMD2(
                Float(Int.random(in: 400..<900, using: &generator)) + 0.5,
                Float(Int.random(in: 300..<660, using: &generator)) + 0.5)
            // Stay clear of cell edges, where the two samples could straddle differently.
            let s = lattice.unskew * (p - lattice.origin)
            let cell = s - floor(s)
            guard simd_reduce_min(cell) > 0.1, simd_reduce_max(cell) < 0.9 else { continue }

            let here = SymmetryRenderTests().bilinear(output, at: p)
            let there = SymmetryRenderTests().bilinear(output, at: p + lattice.e1)
            worst = max(worst, simd_reduce_max(simd_abs(here + there - 255)))
        }
        #expect(worst <= 8, "neighbouring cells are not negatives: off by \(worst)")

        // And the feedback must not have picked the effect up.
        let feedback = renderer.readPixels(renderer.feedback)
        let a = SymmetryRenderTests().bilinear(feedback, at: SIMD2(640.5, 480.5))
        let b = SymmetryRenderTests().bilinear(feedback, at: SIMD2(640.5, 480.5) + lattice.e1)
        #expect(simd_reduce_max(simd_abs(a - b)) <= 6)
    }

    /// The hexagonal three-colour counterchange only recolours what comes round the
    /// feedback loop, so it needs a few frames with mix turned up to show.
    @Test func hexagonalCounterchangeRuns() throws {
        func render(checkerboard: Bool) throws -> [UInt8] {
            let parameters = Parameters()
            parameters.symmetryID = SymmetryGroup.p6.rawValue
            parameters.logMix = -1
            parameters.checkerboard = checkerboard
            let renderer = try Renderer(parameters: parameters)
            for _ in 0..<4 { _ = renderer.renderOffscreen() }
            return renderer.renderOffscreen()
        }
        let plain = try render(checkerboard: false)
        let counterchanged = try render(checkerboard: true)
        let differing = stride(from: 0, to: plain.count, by: 4 * 101).filter {
            abs(Int(plain[$0]) - Int(counterchanged[$0])) > 8
        }.count
        #expect(differing > 500)
        let errorRed = stride(from: 0, to: counterchanged.count, by: 4).contains {
            counterchanged[$0] == 255 && counterchanged[$0 + 1] == 0 && counterchanged[$0 + 2] == 0
        }
        #expect(!errorRed)
    }

    /// Writes what the loop settles into after two seconds, for looking at. Opt-in.
    @Test func feedbackSnapshots() throws {
        guard let path = ProcessInfo.processInfo.environment["WALLPAPER_SCOPE_SNAPSHOT_DIR"] else { return }
        let cases: [(SymmetryGroup, Bool)] = [(.p4m, false), (.p6m, false), (.p6, true), (.pgg, false)]
        let step = 2
        let (tileW, tileH) = (width / step, height / step)
        var sheet = [UInt8](repeating: 255, count: 2 * tileW * 2 * tileH * 4)
        for (index, (group, checkerboard)) in cases.enumerated() {
            let parameters = Parameters()
            parameters.symmetryID = group.rawValue
            parameters.logMix = -0.35
            parameters.latticeScale = 260
            parameters.latticeRotation = 0.2
            parameters.checkerboard = checkerboard
            let renderer = try Renderer(parameters: parameters)
            for _ in 0..<120 { autoreleasepool { _ = renderer.renderOffscreen() } }
            let output = renderer.renderOffscreen()
            let (tileX, tileY) = (index % 2 * tileW, index / 2 * tileH)
            for y in 0..<tileH {
                for x in 0..<tileW {
                    let from = (y * step * width + x * step) * 4
                    let to = ((tileY + y) * 2 * tileW + tileX + x) * 4
                    for c in 0..<3 { sheet[to + c] = output[from + c] }
                }
            }
        }
        try PNGWriter.write(
            rgba: sheet, width: 2 * tileW, height: 2 * tileH,
            to: URL(fileURLWithPath: path).appendingPathComponent("feedback.png"))
    }
}
