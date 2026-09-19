import Foundation

/// The text file saved next to each screen grab, which restores the grab's lattice
/// when dropped on the window. Port of ofApp::loadLattice().
///
/// Lines are whitespace-separated `key value...`; only `symmetry`, `e1` and `e2`
/// are read back, the rest is there for people.
public struct LatticeFile: Equatable, Sendable {
    public static let extensions: Set<String> = ["txt", "text"]

    public var group: SymmetryGroup
    public var e1: SIMD2<Float>
    public var e2: SIMD2<Float>

    public init(group: SymmetryGroup, e1: SIMD2<Float>, e2: SIMD2<Float>) {
        self.group = group
        self.e1 = e1
        self.e2 = e2
    }

    public init?(text: String) {
        var group: SymmetryGroup?
        var e1: SIMD2<Float>?
        var e2: SIMD2<Float>?

        for line in text.split(whereSeparator: \.isNewline) {
            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            func vector() -> SIMD2<Float>? {
                guard tokens.count >= 3, let x = Float(tokens[1]), let y = Float(tokens[2]) else { return nil }
                return SIMD2(x, y)
            }
            switch tokens.first {
            case "symmetry" where tokens.count >= 2:
                group = SymmetryGroup.allCases.first { $0.label == tokens[1] }
            case "e1": e1 = vector()
            case "e2": e2 = vector()
            default: break
            }
        }
        guard let group, let e1, let e2 else { return nil }
        self.init(group: group, e1: e1, e2: e2)
    }

    public init?(contentsOf url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        self.init(text: text)
    }
}
