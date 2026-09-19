import simd

/// Mirrors `struct ConeVertexIn` in Shaders/Cone.metal.
public struct ConeVertex {
    public var position: SIMD4<Float>
    /// In pixels of the pattern texture.
    public var texCoord: SIMD2<Float>
}

/// The flared tube ("vessel") the pattern is wrapped around: port of
/// ofApp::initMesh() / updateMesh(). The pattern's cylindrical wrap in x is what
/// makes it close up seamlessly around the tube.
public enum ConeMesh {
    public static let sectors = 32
    public static let layers = 5

    /// Rings of `sectors + 1` vertices (the seam is doubled so the texture can wrap),
    /// stacked along +z and widening by `flare` per ring.
    public static func vertices(
        radius: Float, height: Float, flare: Float, textureSpan: Float, frameWidth: Float, frameHeight: Float
    ) -> [ConeVertex] {
        var vertices: [ConeVertex] = []
        for j in 0..<layers {
            for i in 0...sectors {
                let around = Float(i) / Float(sectors)
                let up = Float(j) / Float(layers)
                let angle: Float = around * 2 * .pi
                let r: Float = frameWidth * radius + Float(j) * 250 * flare
                let z: Float = up * 4.5 * frameHeight * height
                let position = SIMD4<Float>(r * cos(angle), r * sin(angle), z, 1)
                let texCoord = SIMD2<Float>(around * frameWidth, up * frameHeight * textureSpan)
                vertices.append(ConeVertex(position: position, texCoord: texCoord))
            }
        }
        return vertices
    }

    public static let indices: [UInt16] = {
        var indices: [UInt16] = []
        let ring = sectors + 1
        for j in 0..<(layers - 1) {
            for i in 0..<sectors {
                let a = UInt16(i + ring * j)
                let b = UInt16(i + ring * (j + 1))
                indices += [a, b, a + 1]
                indices += [a + 1, b, b + 1]
            }
        }
        return indices
    }()
}

/// Orientation of the `view` node the cone hangs from, with the OF app's spin and
/// mouse-drag behaviour.
public struct ConeOrientation: Equatable, Sendable {
    public var quaternion = simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))

    /// As left by ofApp::setup(). The OF code passes radians to rotateDeg(), so these
    /// are rotations of 1.57 and 1.05 *degrees*: the vessel starts out seen almost
    /// exactly end-on, down its axis.
    public init() {
        rotate(degrees: .pi / 2, about: SIMD3(1, 0, 0))
        rotate(degrees: .pi / 3, about: SIMD3(0, 1, 0))
    }

    /// ofNode::rotateDeg(): the new rotation is applied after the existing one, about a world axis.
    public mutating func rotate(degrees: Float, about axis: SIMD3<Float>) {
        quaternion = simd_quatf(angle: degrees * .pi / 180, axis: axis) * quaternion
    }

    /// One displayed frame of ofApp::draw(). Free-running, the node turns about the
    /// vertical by cos(0.045 t) degrees per frame, a slow swing back and forth of a
    /// few turns. While the mouse is down the orientation instead follows the pointer.
    ///
    /// `drag` is the pointer in the OF app's terms: -1...1 across the first copy of
    /// the pattern, y down.
    public mutating func advance(elapsed: Float, spin: Bool, drag: SIMD2<Float>?) {
        var spinX: Float = 0
        var spinY: Float = spin ? cos(elapsed * 0.045) : 0
        if let drag {
            quaternion = simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
            rotate(degrees: .pi / 2, about: SIMD3(1, 0, 0))
            spinX = 100 * drag.y
            spinY = 100 * drag.x
        }
        rotate(degrees: spinX, about: SIMD3(1, 0, 0))
        rotate(degrees: spinY, about: SIMD3(0, 1, 0))
    }
}

/// Mirrors `struct ConeUniforms` in Shaders/Cone.metal.
public struct ConeUniforms {
    public var modelView: simd_float4x4
    public var projection: simd_float4x4
    /// Eye space.
    public var normal: SIMD4<Float>
    public var light0Position: SIMD4<Float>
    public var light1Position: SIMD4<Float>
    public var light2Position: SIMD4<Float>
    public var light0Diffuse: SIMD4<Float>
    public var light1Diffuse: SIMD4<Float>
    public var light2Diffuse: SIMD4<Float>

    /// The scene of ofApp::draw(): an ofCamera with a 60 degree field of view, placed
    /// so that one world unit is one canvas pixel at z = 0 and the origin is the
    /// middle of the canvas (y up); three point lights in front; the mesh hanging
    /// from a node scaled to 0.15.
    ///
    /// The mesh was given no normals, so OpenGL lit every vertex with its default
    /// normal (0, 0, 1) turned with the model. And although a shiny ofMaterial was
    /// configured it was never begun, so there is no specular term: just the three
    /// diffuse lights and GL's default 0.2 ambient, multiplied into the texture.
    public init(orientation: ConeOrientation, coneRotation: Float, canvasSize: SIMD2<Float>, frameSize: SIMD2<Float>) {
        let distance = canvasSize.y / (2 * tan(Float.pi / 6))
        let view = Self.translation(SIMD3(0, 0, -distance))
        let node = simd_float4x4(orientation.quaternion) * Self.scale(0.15)
        // cone.setOrientation({0, 0, 360 * c14}): Euler degrees, so a turn about its own axis.
        let cone = simd_float4x4(simd_quatf(angle: coneRotation * 2 * .pi, axis: SIMD3(0, 0, 1)))

        modelView = view * node * cone
        projection = Self.perspective(
            fovY: .pi / 3, aspect: canvasSize.x / canvasSize.y, near: distance / 100, far: distance * 10)

        let n = modelView * SIMD4<Float>(0, 0, 1, 0)
        normal = SIMD4(simd_normalize(SIMD3(n.x, n.y, n.z)), 0)

        let (w, h) = (frameSize.x, frameSize.y)
        light0Position = view * SIMD4(w, h, 1500, 1)
        light1Position = view * SIMD4(0, h, 1500, 1)
        light2Position = view * SIMD4(w, 0, 1500, 1)
        light0Diffuse = SIMD4(0.85, 0.85, 0.55, 1)
        light1Diffuse = SIMD4(238.0 / 255, 57.0 / 255, 135.0 / 255, 1)
        light2Diffuse = SIMD4(19.0 / 255, 94.0 / 255, 77.0 / 255, 1)
    }

    static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(t, 1)
        return m
    }

    static func scale(_ s: Float) -> simd_float4x4 {
        simd_float4x4(diagonal: SIMD4(s, s, s, 1))
    }

    /// Right-handed, looking down -z, depth 0...1 as Metal wants it.
    static func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let y = 1 / tan(fovY / 2)
        return simd_float4x4(columns: (
            SIMD4(y / aspect, 0, 0, 0),
            SIMD4(0, y, 0, 0),
            SIMD4(0, 0, far / (near - far), -1),
            SIMD4(0, 0, near * far / (near - far), 0)
        ))
    }
}
