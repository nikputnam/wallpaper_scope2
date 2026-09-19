import simd

/// The lookup tables that drive a symmetry shader, built on the CPU and uploaded as
/// buffers. (In the GLSL version these were const arrays in the shader, but MSL
/// cannot constant-initialise matrices from matrix products.)
///
/// How they fit together: the unit cell, in lattice coordinates, is cut into
/// triangular *sectors*. `domain` maps a group's sectors onto copies of its
/// fundamental domain, numbered from 0. `tD[d]` is the affine map (again in lattice
/// coordinates) carrying domain 0 onto domain d, and `tDinverse[d]` undoes it, so
/// `tD[d1] * tDinverse[d0]` carries a point in domain d0 to its mirror image in d1.
public struct SymmetryTables: Sendable {
    public enum Family: Sendable {
        /// wallpaper.frag: the 12 groups on rhombic, oblique, rectangular and square lattices.
        case wallpaper
    }

    public let family: Family
    /// Groups covered, in table order.
    public let groups: [SymmetryGroup]
    public let matricesPerGroup: Int
    public let sectorsPlusOne: Int

    /// Sector number (1-based; 0 = "no such sector") by the bit pattern built in `sectorBits`.
    public let sectors: [Int32]
    /// Number of fundamental-domain copies per unit cell, per group.
    public let domains: [Int32]
    /// Domain of each sector, `sectorsPlusOne` entries per group.
    public let domain: [Int32]
    public let tD: [simd_float3x3]
    public let tDinverse: [simd_float3x3]

    public func index(of group: SymmetryGroup) -> Int? { groups.firstIndex(of: group) }

    public func domainCount(_ group: SymmetryGroup) -> Int {
        Int(domains[index(of: group)!])
    }

    /// SECTOR(x, y) from the shader, for a point in the unit cell.
    public func sector(_ p: SIMD2<Float>) -> Int {
        Int(sectors[sectorBits(p)])
    }

    /// DOMAIN(g, s) from the shader.
    public func domain(_ group: SymmetryGroup, at p: SIMD2<Float>) -> Int {
        Int(domain[index(of: group)! * sectorsPlusOne + sector(p)])
    }

    /// tD[d1] * tDinverse[d0] for a group.
    public func transform(_ group: SymmetryGroup, from d0: Int, to d1: Int) -> simd_float3x3 {
        let base = index(of: group)! * matricesPerGroup
        return tD[base + d1] * tDinverse[base + d0]
    }

    func sectorBits(_ p: SIMD2<Float>) -> Int {
        let (x, y) = (p.x, p.y)
        switch family {
        case .wallpaper:
            let corner = (y < 0.5 - x) || (y > 1.5 - x) || (y < x - 0.5) || (y > x + 0.5)
            return (x < y ? 1 : 0) + (x + y < 1 ? 2 : 0) + (x < 0.5 ? 4 : 0) + (y < 0.5 ? 8 : 0)
                + (corner ? 16 : 0)
        }
    }
}

// MARK: - Matrix helpers

/// GLSL mat3(...) argument order: column-major.
private func mat3(
    _ a: Float, _ b: Float, _ c: Float, _ d: Float, _ e: Float, _ f: Float,
    _ g: Float, _ h: Float, _ i: Float
) -> simd_float3x3 {
    simd_float3x3(columns: (SIMD3(a, b, c), SIMD3(d, e, f), SIMD3(g, h, i)))
}

private func translate(_ x: Float, _ y: Float) -> simd_float3x3 {
    mat3(1, 0, 0, 0, 1, 0, x, y, 1)
}

private func padded(_ matrices: [simd_float3x3], to count: Int) -> [simd_float3x3] {
    precondition(matrices.count <= count)
    return matrices + Array(repeating: simd_float3x3(), count: count - matrices.count)
}

// MARK: - wallpaper.frag tables

extension SymmetryTables {
    public static let wallpaper: SymmetryTables = {
        let id = matrix_identity_float3x3

        let transMhalf = translate(-0.5, -0.5)
        let transPhalf = translate(0.5, 0.5)
        let transMhalfX = translate(-0.5, 0)
        let transPhalfX = translate(0.5, 0)
        let transMhalfY = translate(0, -0.5)
        let transPhalfY = translate(0, 0.5)
        let reflectY = mat3(1, 0, 0, 0, -1, 0, 0, 0, 1)
        let reflectX = mat3(-1, 0, 0, 0, 1, 0, 0, 0, 1)
        let reflectSlash = mat3(0, 1, 0, 1, 0, 0, 0, 0, 1)

        let transM34Y = translate(0, -0.75)
        let transM14Y = translate(0, -0.25)
        let transP34Y = translate(0, 0.75)
        let transP14Y = translate(0, 0.25)
        let transP14X = translate(0.25, 0)
        let transM14X = translate(-0.25, 0)

        let reflectBSlash = transPhalf * reflectY * reflectSlash * reflectY * transMhalf
        let rot2 = transPhalf * reflectY * reflectX * transMhalf
        let rot14 = transPhalf * reflectX * reflectSlash * transMhalf
        let rot34 = transPhalf * reflectY * reflectSlash * transMhalf

        let mirrorX = transPhalfX * reflectX * transMhalfX
        let mirrorY = transPhalfY * reflectY * transMhalfY

        let glideX = transPhalfY * reflectY * transMhalf
        let unglideX = transPhalf * reflectY * transMhalfY

        let glideX34p = transP34Y * reflectY * transPhalfX * transM34Y
        let glideX34m = transP34Y * reflectY * transMhalfX * transM34Y
        let glideX14p = transP14Y * reflectY * transPhalfX * transM14Y
        let glideX14m = transP14Y * reflectY * transMhalfX * transM14Y

        let reflectBSlashQ =
            transP14Y * transP14X * reflectY * reflectSlash * reflectY * transM14X * transM14Y

        let groups: [SymmetryGroup] = [.cmm, .cm, .p1, .p2, .pm, .pg, .pmm, .pmg, .pgg, .p4, .p4m, .p4g]

        let tD: [[simd_float3x3]] = [
            /* cmm */ [id, reflectBSlash, reflectSlash * reflectBSlash, reflectSlash],
            /* cm  */ [id, reflectSlash],
            /* p1  */ [id],
            /* p2  */ [id, rot2],
            /* pm  */ [id, mirrorX],
            /* pg  */ [id, glideX],
            /* pmm */ [id, mirrorX, mirrorX * mirrorY, mirrorY],
            /* pmg */ [id, transMhalfY * rot2, transMhalfY * mirrorX, mirrorY],
            /* pgg */ [id, rot2, glideX14m, rot2 * glideX34p],
            /* p4  */ [id, rot34, rot2, rot14],
            /* p4m */
            [
                id, rot34 * reflectBSlash, rot34, rot2 * reflectSlash,
                rot2, rot14 * reflectBSlash, rot14, reflectSlash,
            ],
            /* p4g */
            [
                id, reflectBSlashQ, rot34, reflectBSlashQ * rot34,
                rot2, reflectBSlashQ * rot2, rot14, reflectBSlashQ * rot14,
            ],
        ]

        let tDinverse: [[simd_float3x3]] = [
            /* cmm */ [id, reflectBSlash, reflectSlash * reflectBSlash, reflectSlash],
            /* cm  */ [id, reflectSlash],
            /* p1  */ [id],
            /* p2  */ [id, rot2],
            /* pm  */ [id, mirrorX],
            /* pg  */ [id, unglideX],
            /* pmm */ [id, mirrorX, mirrorX * mirrorY, mirrorY],
            /* pmg */ [id, rot2 * transPhalfY, mirrorX * transPhalfY, mirrorY],
            /* pgg */ [id, rot2, glideX14p, glideX34m * rot2],
            /* p4  */ [id, rot14, rot2, rot34],
            /* p4m */
            [
                id, reflectBSlash * rot14, rot14, reflectSlash * rot2,
                rot2, reflectBSlash * rot34, rot34, reflectSlash,
            ],
            /* p4g */
            [
                id, reflectBSlashQ, rot14, rot14 * reflectBSlashQ,
                rot2, rot2 * reflectBSlashQ, rot34, rot34 * reflectBSlashQ,
            ],
        ]

        // Index 0 of each row is the "no sector" slot; then sectors 1...16.
        let domain: [[Int32]] = [
            /* cmm */ [0, 2, 2, 3, 3, 2, 1, 1, 2, 1, 1, 0, 0, 3, 0, 0, 3],
            /* cm  */ [0, 1, 1, 1, 1, 1, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 1],
            /* p1  */ [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
            /* p2  */ [0, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0],
            /* pm  */ [0, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0],
            /* pg  */ [0, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0],
            /* pmm */ [0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 0, 0, 0, 0],
            /* pmg */ [0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 0, 0, 0, 0],
            /* pgg */ [0, 2, 0, 0, 2, 3, 3, 1, 1, 1, 3, 3, 1, 0, 0, 2, 2],
            /* p4  */ [0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 0, 0, 0, 0],
            /* p4m */ [0, 2, 2, 1, 1, 3, 4, 4, 3, 5, 5, 6, 6, 0, 7, 7, 0],
            /* p4g */ [0, 2, 3, 3, 2, 4, 4, 5, 5, 7, 6, 6, 7, 1, 1, 0, 0],
        ]

        let matricesPerGroup = 8
        let sectorsPlusOne = 17
        precondition(tD.count == groups.count && tDinverse.count == groups.count)
        precondition(domain.allSatisfy { $0.count == sectorsPlusOne })

        return SymmetryTables(
            family: .wallpaper,
            groups: groups,
            matricesPerGroup: matricesPerGroup,
            sectorsPlusOne: sectorsPlusOne,
            sectors: [
                8, 7, 0, 0, 0, 9, 0, 12, 2, 0,  // 0 - 9
                3, 0, 0, 0, 13, 14, 5, 6, 0, 0,  // 10 - 19
                0, 10, 0, 11, 1, 0, 4, 0, 0, 0,  // 20 - 29
                16, 15,  // 30, 31
            ],
            domains: [4, 2, 1, 2, 2, 2, 4, 4, 4, 4, 8, 8],
            domain: domain.flatMap { $0 },
            tD: tD.flatMap { padded($0, to: matricesPerGroup) },
            tDinverse: tDinverse.flatMap { padded($0, to: matricesPerGroup) }
        )
    }()
}
