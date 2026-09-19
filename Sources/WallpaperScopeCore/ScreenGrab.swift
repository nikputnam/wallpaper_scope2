import Foundation

/// A saved frame: the pattern as a PNG, plus a text file describing its lattice
/// that can be dropped back on the window to restore it. Port of ofApp::grabScreen().
public struct ScreenGrab: Sendable {
    /// `output_<run>_<frame>`, shared by both files.
    public let name: String
    /// RGBA8, row 0 at the top, fully opaque.
    public let pixels: [UInt8]
    public let width: Int
    public let height: Int
    /// Contents of the lattice file; see LatticeFile for what is read back.
    public let sidecar: String

    /// Writes `<name>.png` and `<name>.txt` into `directory`, creating it if needed.
    /// Returns the PNG's location.
    @discardableResult
    public func write(to directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = directory.appendingPathComponent(name + ".png")
        try PNGWriter.write(rgba: pixels, width: width, height: height, opaque: true, to: png)
        try sidecar.write(to: directory.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
        return png
    }

    /// The lattice file in the OF app's layout, numbers as C++ streams print them.
    static func sidecar(
        name: String, group: SymmetryGroup, lattice: Lattice,
        scale: Float, rotation: Float, angle: Float, aspectRatio: Float, width: Int, height: Int
    ) -> String {
        func g(_ value: Float) -> String { String(format: "%g", value) }
        return [
            "#\(name)",
            "symmetry\t\(group.label)",
            "e1\t\(g(lattice.e1.x))\t\(g(lattice.e1.y))",
            "e2\t\(g(lattice.e2.x))\t\(g(lattice.e2.y))",
            "e1length\t\(g(scale))",
            "lattice_rotation\t\(g(rotation))",
            "lattice_angle\t\(g(angle))",
            "lattice_aspect_ratio\t\(g(aspectRatio))",
            "WW\t\(width)",
            "HH\t\(height)",
            "origin\t\(g(lattice.origin.x))\t\(g(lattice.origin.y))",
        ].joined(separator: "\n") + "\n"
    }
}

extension Renderer {
    /// Captures the pattern as displayed, post effects included. Blocks until the
    /// GPU has finished the frame in flight.
    ///
    /// The OF app read the FBO back as RGB, dropping alpha; by then the colour has
    /// already been blended over white, so the image is saved opaque.
    ///
    /// One deliberate difference: the OF app wrote the lattice the sliders described,
    /// which is not the lattice in the picture while the lattice is locked. This
    /// writes the one being drawn, so the file always restores its own grab.
    public func grabScreen(runID: UInt32) -> ScreenGrab {
        var pixels = readPixels(fbo)
        for i in stride(from: 3, to: pixels.count, by: 4) { pixels[i] = 255 }

        let name = "output_\(runID)_\(frameIndex)"
        return ScreenGrab(
            name: name, pixels: pixels, width: Self.width, height: Self.height,
            sidecar: ScreenGrab.sidecar(
                name: name, group: activeGroup, lattice: lattice,
                scale: parameters.latticeScale, rotation: parameters.latticeRotation,
                angle: parameters.latticeAngle, aspectRatio: parameters.latticeAspectRatio,
                width: Self.width, height: Self.height))
    }
}
