import CoreGraphics
import Foundation
import ImageIO
import Testing
import simd

@testable import WallpaperScopeCore

@MainActor
@Suite struct ScreenGrabTests {
    func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("wallpaper-scope-\(UUID())/grabs")
    }

    @Test func sidecarHasTheOFLayout() throws {
        let parameters = Parameters()
        parameters.symmetryID = SymmetryGroup.p4g.rawValue
        let renderer = try Renderer(parameters: parameters)
        _ = renderer.renderOffscreen()
        let grab = renderer.grabScreen(runID: 42)

        #expect(grab.name == "output_42_1")
        let lines = grab.sidecar.split(separator: "\n").map(String.init)
        #expect(lines[0] == "#output_42_1")
        #expect(lines[1] == "symmetry\tP4G")
        #expect(lines[2].hasPrefix("e1\t") && lines[3].hasPrefix("e2\t"))
        #expect(lines[4] == "e1length\t200")
        #expect(lines[6] == "lattice_angle\t1.0472")
        #expect(lines[8...10] == ["WW\t1280", "HH\t960", "origin\t690\t480"])
    }

    /// The point of the pair of files: drop the text file back and get the lattice back.
    @Test func aGrabRestoresItsOwnLattice() throws {
        let parameters = Parameters()
        parameters.symmetryID = SymmetryGroup.p31m.rawValue
        parameters.latticeScale = 137
        parameters.latticeRotation = 0.4
        let renderer = try Renderer(parameters: parameters)
        let before = renderer.renderOffscreen()
        let lattice = renderer.lattice

        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let png = try renderer.grabScreen(runID: 7).write(to: directory)

        // The picture: plain RGB like the OF app's, same size, same colours.
        let source = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect([.none, .noneSkipLast, .noneSkipFirst].contains(decoded.alphaInfo))
        let image = try ImageLoader.load(png, frameWidth: Renderer.width, frameHeight: Renderer.height)
        #expect(image.imageSize == SIMD2(Float(Renderer.width), Float(Renderer.height)))
        let differing = stride(from: 0, to: before.count, by: 4 * 53).filter { i in
            (0..<3).contains { abs(Int(image.pixels[i + $0]) - Int(before[i + $0])) > 1 } || image.pixels[i + 3] != 255
        }.count
        #expect(differing == 0)

        // The lattice: a fresh renderer with different sliders, restored from the file.
        let restoredParameters = Parameters()
        restoredParameters.latticeScale = 300
        let restored = try Renderer(parameters: restoredParameters)
        let file = try #require(LatticeFile(contentsOf: png.deletingPathExtension().appendingPathExtension("txt")))
        restored.lockLattice(file)
        _ = restored.renderOffscreen()

        #expect(restored.activeGroup == .p31m)
        // %g keeps six significant digits.
        #expect(simd_length(restored.lattice.e1 - lattice.e1) < 1e-3)
        #expect(simd_length(restored.lattice.e2 - lattice.e2) < 1e-3)
    }

    /// Unlike the OF app, a grab taken with the lattice locked records the lattice
    /// in the picture, not the one the sliders have since moved to.
    @Test func lockedLatticeIsWhatGetsSaved() throws {
        let parameters = Parameters()
        let renderer = try Renderer(parameters: parameters)
        _ = renderer.renderOffscreen()
        let drawn = renderer.lattice

        parameters.latticeLock = true
        parameters.latticeScale = 33
        _ = renderer.renderOffscreen()
        let file = try #require(LatticeFile(text: renderer.grabScreen(runID: 1).sidecar))
        #expect(simd_length(file.e1 - drawn.e1) < 1e-3)
    }
}
