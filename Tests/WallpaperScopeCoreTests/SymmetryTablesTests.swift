import Testing
import simd

@testable import WallpaperScopeCore

/// Checks of the transcribed tables that do not involve the GPU: that they are
/// internally consistent, and that each one really is the group it claims to be.
extension SymmetryTables: CustomTestStringConvertible {
    public var testDescription: String { "\(family)" }
}

@Suite struct SymmetryTablesTests {
    static let families = [SymmetryTables.wallpaper, .hexagonal]

    func linearPart(_ m: simd_float3x3) -> simd_float2x2 {
        simd_float2x2(columns: (SIMD2(m.columns.0.x, m.columns.0.y), SIMD2(m.columns.1.x, m.columns.1.y)))
    }

    func translation(_ m: simd_float3x3) -> SIMD2<Float> { SIMD2(m.columns.2.x, m.columns.2.y) }

    func apply(_ m: simd_float3x3, _ p: SIMD2<Float>) -> SIMD2<Float> {
        let q = m * SIMD3(p.x, p.y, 1)
        return SIMD2(q.x, q.y)
    }

    func isClose(_ a: simd_float2x2, _ b: simd_float2x2, tolerance: Float = 1e-5) -> Bool {
        simd_length(a.columns.0 - b.columns.0) < tolerance && simd_length(a.columns.1 - b.columns.1) < tolerance
    }

    func isLatticeVector(_ v: SIMD2<Float>) -> Bool {
        simd_length(v - v.rounded(.toNearestOrEven)) < 1e-5
    }

    func matrices(_ tables: SymmetryTables, _ group: SymmetryGroup) -> [simd_float3x3] {
        let base = tables.index(of: group)! * tables.matricesPerGroup
        return Array(tables.tD[base..<base + tables.domainCount(group)])
    }

    /// Points spread over the unit cell, kept away from sector boundaries.
    var samplePoints: [SIMD2<Float>] {
        var generator = SystemRandomNumberGenerator()
        var points: [SIMD2<Float>] = []
        while points.count < 400 {
            let p = SIMD2(Float.random(in: 0..<1, using: &generator), Float.random(in: 0..<1, using: &generator))
            let boundaries: [Float] = [
                p.x - p.y, p.x + p.y - 1, p.x - 0.5, p.y - 0.5,
                p.y - 0.5 + p.x, p.y - 1.5 + p.x, p.y - p.x + 0.5, p.y - p.x - 0.5,
                // hexagonal family
                p.y - 1 + 2 * p.x, p.y - 1 + 0.5 * p.x, p.y - 0.5 + 0.5 * p.x, p.y - 2 + 2 * p.x,
            ]
            if boundaries.allSatisfy({ abs($0) > 0.02 }) { points.append(p) }
        }
        return points
    }

    @Test(arguments: families) func everyPointOfTheCellHasASector(tables: SymmetryTables) {
        for p in samplePoints {
            #expect((1..<tables.sectorsPlusOne).contains(tables.sector(p)), "\(p)")
        }
    }

    @Test(arguments: families) func inversesAreInverses(tables: SymmetryTables) {
        for group in tables.groups {
            let base = tables.index(of: group)! * tables.matricesPerGroup
            for d in 0..<tables.domainCount(group) {
                let product = tables.tD[base + d] * tables.tDinverse[base + d]
                #expect(isClose(linearPart(product), matrix_identity_float2x2), "\(group.label) domain \(d)")
                #expect(simd_length(translation(product)) < 1e-5, "\(group.label) domain \(d)")
            }
        }
    }

    /// The `domain` table and the matrices must agree in the two ways the shader
    /// relies on. It sums over every d1, so the images of a point must fall in every
    /// domain exactly once; and intrainversion inverts by the parity of d0 + d1, so
    /// an image must land in a domain with the parity of the d1 it was made for.
    ///
    /// Deliberately not asserted: that the image lands in domain d1 itself. It does
    /// for nine groups, but in P4, P4M and P4G the original tables have the quarter
    /// turns labelled the other way round from the domain numbering (same parity),
    /// which has no visible effect.
    ///
    /// The parity half is only asserted where the original tables have it. In P3 it
    /// cannot hold (a group of odd order has no two-colouring), and in P3M1, P31M
    /// and P6 the domain numbering does not follow one, so intrainversion on those
    /// four gives a pattern without full colour symmetry, as it did in the OF app.
    @Test(arguments: families) func imagesCoverEveryDomainWithTheRightParity(tables: SymmetryTables) {
        for group in tables.groups {
            var notPermutation = 0
            var wrongParity = 0
            for p in samplePoints {
                let d0 = tables.domain(group, at: p)
                var landed = Set<Int>()
                for d1 in 0..<tables.domainCount(group) {
                    let q = apply(tables.transform(group, from: d0, to: d1), p)
                    let d = tables.domain(group, at: q - floor(q))
                    landed.insert(d)
                    if (d - d1) % 2 != 0 { wrongParity += 1 }
                }
                if landed.count != tables.domainCount(group) { notPermutation += 1 }
            }
            #expect(notPermutation == 0, "\(group.label)")
            if ![SymmetryGroup.p3, .p3m1, .p31m, .p6].contains(group) {
                #expect(wrongParity == 0, "\(group.label)")
            }
        }
    }

    /// Modulo lattice translations the matrices must form a group of the right
    /// order, with the right number of orientation-reversing elements and the right
    /// highest rotation order.
    @Test(arguments: families) func pointGroupsAreRight(tables: SymmetryTables) {
        let expected: [SymmetryGroup: (order: Int, reversing: Int, maxRotation: Int)] = [
            .cmm: (4, 2, 2), .cm: (2, 1, 1), .p1: (1, 0, 1), .p2: (2, 0, 2),
            .pm: (2, 1, 1), .pg: (2, 1, 1), .pmm: (4, 2, 2), .pmg: (4, 2, 2), .pgg: (4, 2, 2),
            .p4: (4, 0, 4), .p4m: (8, 4, 4), .p4g: (8, 4, 4),
            .p3: (3, 0, 3), .p3m1: (6, 3, 3), .p31m: (6, 3, 3), .p6: (6, 0, 6), .p6m: (12, 6, 6),
        ]
        for group in tables.groups {
            let elements = matrices(tables, group)
            let linear = elements.map(linearPart)
            let want = expected[group]!
            #expect(elements.count == want.order, "\(group.label)")
            #expect(linear.filter { $0.determinant < 0 }.count == want.reversing, "\(group.label)")

            for (i, a) in linear.enumerated() {
                for b in linear[(i + 1)...] {
                    #expect(!isClose(a, b), "\(group.label): repeated point-group element")
                }
            }

            // Closure, including translations: a * b must equal some element up to a lattice vector.
            for a in elements {
                for b in elements {
                    let product = a * b
                    let match = elements.contains {
                        isClose(linearPart($0), linearPart(product))
                            && isLatticeVector(translation(product) - translation($0))
                    }
                    #expect(match, "\(group.label): not closed")
                }
            }

            var maxRotation = 1
            for m in linear where m.determinant > 0 {
                var power = m
                var order = 1
                while !isClose(power, matrix_identity_float2x2) && order < 12 {
                    power = power * m
                    order += 1
                }
                maxRotation = max(maxRotation, order)
            }
            #expect(maxRotation == want.maxRotation, "\(group.label)")
        }
    }

    /// Squaring an orientation-reversing element gives a pure translation by twice
    /// its glide vector. Mirrors only: pm, pmm. Glides only: pg, pgg.
    @Test func mirrorsAndGlidesAreWhereTheyShouldBe() {
        let tables = SymmetryTables.wallpaper
        func isTrueGlide(_ m: simd_float3x3) -> Bool { !isLatticeVector(translation(m * m) / 2) }

        for group in [SymmetryGroup.pm, .pmm] {
            for m in matrices(tables, group) where linearPart(m).determinant < 0 {
                #expect(!isTrueGlide(m), "\(group.label) should have no glide among its representatives")
            }
        }
        for group in [SymmetryGroup.pg, .pgg] {
            for m in matrices(tables, group) where linearPart(m).determinant < 0 {
                #expect(isTrueGlide(m), "\(group.label) should have no mirror")
            }
        }
    }

    /// Each group's operations, moved from lattice coordinates into pixel space on a
    /// lattice of its own type, must be rigid motions. This is what ties e.g. CMM to
    /// a rhombic cell: swapping the axes is only an isometry when |e1| = |e2|.
    @Test(arguments: families) func operationsAreIsometriesOnTheirLattice(tables: SymmetryTables) {
        for group in tables.groups {
            let lattice = Lattice.make(
                group: group, scale: 173, aspectRatio: 0.62, rotation: 0.4, angle: 1.0,
                width: 1280, height: 960)
            for m in matrices(tables, group) {
                let pixel = lattice.skew * linearPart(m) * lattice.unskew
                #expect(isClose(pixel.transpose * pixel, matrix_identity_float2x2, tolerance: 1e-3), "\(group.label)")
            }
        }
    }
}

extension SymmetryTablesTests {
    /// P3M1 and P31M have the same point group and differ only in how the mirrors
    /// sit on the lattice: along the long diagonals of the 60 degree cell in P3M1,
    /// along the shortest lattice vectors in P31M.
    @Test func p3m1AndP31mHaveTheirMirrorsTheRightWayRound() {
        let tables = SymmetryTables.hexagonal
        let long: [SIMD2<Float>] = [SIMD2(1, 1), SIMD2(2, -1), SIMD2(-1, 2)]
        let short: [SIMD2<Float>] = [SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, -1)]
        for (group, axes) in [(SymmetryGroup.p3m1, long), (.p31m, short)] {
            for m in matrices(tables, group) where linearPart(m).determinant < 0 {
                let fixesAnAxis = axes.contains { simd_length(linearPart(m) * $0 - $0) < 1e-5 }
                #expect(fixesAnAxis, "\(group.label)")
            }
        }
    }
}

@Suite struct LatticeTests {
    let width: Float = 1280
    let height: Float = 960

    func make(_ group: SymmetryGroup, scale: Float = 200, rotation: Float = 0.3) -> Lattice {
        Lattice.make(
            group: group, scale: scale, aspectRatio: 0.7, rotation: rotation, angle: 1.1,
            width: width, height: height)
    }

    @Test func basisHasTheShapeOfItsLatticeType() {
        for group in SymmetryGroup.allCases {
            let lattice = make(group)
            let (l1, l2) = (simd_length(lattice.e1), simd_length(lattice.e2))
            let cosine = simd_dot(lattice.e1, lattice.e2) / (l1 * l2)
            switch group.latticeType {
            case .rhombic:
                #expect(abs(l1 - l2) < 1e-2)
                #expect(abs(cosine - cos(1.1)) < 1e-4)
            case .oblique:
                #expect(abs(l2 / l1 - 0.7) < 1e-4)
                #expect(abs(cosine - cos(1.1)) < 1e-4)
            case .rectangular:
                #expect(abs(l2 / l1 - 0.7) < 1e-4)
                #expect(abs(cosine) < 1e-4)
            case .square:
                #expect(abs(l1 - l2) < 1e-2)
                #expect(abs(cosine) < 1e-4)
            case .hexagonal:
                #expect(abs(l1 - l2) < 1e-2)
                #expect(abs(cosine - 0.5) < 1e-4)
            }
        }
    }

    /// The point of the correction step: (width, 0) is a lattice vector, so the
    /// pattern is seamless across the cylindrical wrap.
    @Test func frameWidthIsALatticeVector() {
        for group in SymmetryGroup.allCases {
            for rotation: Float in [0, 0.3, 1.2, 2.9] {
                let lattice = make(group, rotation: rotation)
                let wrap = lattice.unskew * SIMD2(width, 0)
                #expect(simd_length(wrap - wrap.rounded(.toNearestOrEven)) < 1e-3, "\(group.label) rot \(rotation)")
                #expect(simd_length(wrap) > 0.5)
            }
        }
    }

    @Test func skewAndUnskewAreInverse() {
        let lattice = make(.p2)
        let product = lattice.skew * lattice.unskew
        #expect(simd_length(product.columns.0 - SIMD2(1, 0)) < 1e-5)
        #expect(simd_length(product.columns.1 - SIMD2(0, 1)) < 1e-5)
    }

    @Test func oversizedCellDoesNotProduceNaN() {
        // floor(unskew * (width, 0)) is (0, 0) here, which divided by zero in the OF app.
        let lattice = Lattice.make(
            group: .p4, scale: 5000, aspectRatio: 1, rotation: 0.2, angle: 1,
            width: width, height: height)
        #expect(lattice.e1.x.isFinite && lattice.e2.y.isFinite)
    }

    @Test func lockedLatticeCompatibility() {
        #expect(LatticeType.square.compatibleTypes.contains(.rectangular))
        #expect(!LatticeType.rectangular.compatibleTypes.contains(.square))
        #expect(LatticeType.oblique.compatibleTypes == [.oblique])
    }
}
