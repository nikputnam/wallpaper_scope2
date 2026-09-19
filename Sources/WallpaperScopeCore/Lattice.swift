import simd

public enum LatticeType: Sendable, CaseIterable {
    case rhombic, oblique, rectangular, square, hexagonal

    /// Lattice types whose symmetry groups still fit a locked lattice of this type
    /// (latticeCompat in ofApp::setup): a group may be swapped in while the lattice
    /// is locked only if it needs no more symmetry than the lattice already has.
    public var compatibleTypes: Set<LatticeType> {
        switch self {
        case .hexagonal: return [.hexagonal, .rhombic, .oblique]
        case .square: return [.square, .rectangular, .rhombic, .oblique]
        case .rhombic: return [.rhombic, .oblique]
        case .rectangular: return [.rectangular, .oblique]
        case .oblique: return [.oblique]
        }
    }
}

/// The 17 wallpaper groups. Raw values are the symmetry_id used by the shaders.
public enum SymmetryGroup: Int, CaseIterable, Sendable {
    case cmm = 0, cm, p1, p2, pm, pg, pmm, pmg, pgg, p4, p4m, p4g, p3, p3m1, p31m, p6, p6m

    public var label: String { String(describing: self).uppercased() }

    public var latticeType: LatticeType {
        switch self {
        case .cmm, .cm: return .rhombic
        case .p1, .p2: return .oblique
        case .pm, .pg, .pmm, .pmg, .pgg: return .rectangular
        case .p4, .p4m, .p4g: return .square
        case .p3, .p3m1, .p31m, .p6, .p6m: return .hexagonal
        }
    }
}

/// Lattice basis in pixel space (origin top-left, y down).
public struct Lattice: Equatable, Sendable {
    public var e1: SIMD2<Float>
    public var e2: SIMD2<Float>
    public var origin: SIMD2<Float>

    public init(e1: SIMD2<Float>, e2: SIMD2<Float>, origin: SIMD2<Float>) {
        self.e1 = e1
        self.e2 = e2
        self.origin = origin
    }

    /// Lattice coordinates -> pixel offsets; its columns are e1 and e2.
    public var skew: simd_float2x2 { simd_float2x2(columns: (e1, e2)) }
    /// Pixel offsets -> lattice coordinates.
    public var unskew: simd_float2x2 { skew.inverse }

    /// Port of ofApp::getLattice(). Builds the basis for the group's lattice type,
    /// then rotates and rescales it slightly so that some lattice vector is exactly
    /// (width, 0): the pattern then closes up seamlessly around the cylinder.
    public static func make(
        group: SymmetryGroup, scale: Float, aspectRatio: Float, rotation: Float, angle: Float,
        width: Float, height: Float
    ) -> Lattice {
        var e1 = rotate(SIMD2(scale, 0), by: rotation - 0.5 * angle)
        var e2: SIMD2<Float>
        switch group.latticeType {
        case .rhombic: e2 = rotate(e1, by: angle)
        case .oblique: e2 = rotate(aspectRatio * e1, by: angle)
        case .rectangular: e2 = rotate(aspectRatio * e1, by: .pi / 2)
        case .square: e2 = rotate(e1, by: .pi / 2)
        case .hexagonal: e2 = rotate(e1, by: .pi / 3)
        }
        let origin = SIMD2<Float>(50 + width / 2, height / 2)

        let unskew = simd_float2x2(columns: (e1, e2)).inverse
        let wrapIJ = floor(unskew * SIMD2(width, 0))
        let closestWrap = wrapIJ.x * e1 + wrapIJ.y * e2
        let distance = simd_length(closestWrap)
        // The OF version divides by zero here when the cell is wider than the frame
        // (or the basis is degenerate); leave the basis uncorrected instead.
        guard distance > 0, distance.isFinite else {
            return Lattice(e1: e1, e2: e2, origin: origin)
        }

        let c = closestWrap.x / distance
        let s = closestWrap.y / distance
        // Rotation by -atan2(s, c): takes closestWrap onto the +x axis.
        let correction = simd_float2x2(columns: (SIMD2(c, -s), SIMD2(s, c)))
        let rescale = width / distance
        e1 = rescale * (correction * e1)
        e2 = rescale * (correction * e2)
        return Lattice(e1: e1, e2: e2, origin: origin)
    }

    /// glm::rotate for vec2: counter-clockwise in a y-up frame.
    static func rotate(_ v: SIMD2<Float>, by angle: Float) -> SIMD2<Float> {
        let c = cos(angle)
        let s = sin(angle)
        return SIMD2(v.x * c - v.y * s, v.x * s + v.y * c)
    }
}
