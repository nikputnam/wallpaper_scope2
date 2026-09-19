import Foundation
import Observation

public enum ControlMode: Sendable, Hashable {
    case cone, lattice, input
}

/// One of the composited inputs (camera or still image); ImageInput in the OF app.
public struct InputLayer: Sendable, Equatable {
    public var opacity: Float = 1
    public var angle: Float = 0
    public var x: Float = 0
    public var y: Float = 0
    public var scale: Float = 0
    public var spotlight: Float = 1
    public var spotlightMargin: Float = 1
    public var useCamera = false
    public var active = false

    public init() {}

    public static let angleRange: ClosedRange<Float> = 0...(2 * .pi)
    public static let positionRange: ClosedRange<Float> = -1...1
    public static let scaleRange: ClosedRange<Float> = -3...3
    public static let spotlightRange: ClosedRange<Float> = 0.1...3
    public static let spotlightMarginRange: ClosedRange<Float> = 0.01...20
}

/// Every user-controllable value. The GUI, MIDI and keyboard all write here and the
/// renderer reads it once per frame. Names, defaults and ranges follow the ofxGui
/// panel in ofApp::setup().
@MainActor
@Observable
public final class Parameters {
    public var latticeScale: Float = 200
    public var latticeAspectRatio: Float = 1
    public var hueShift: Float = 0
    public var latticeRotation: Float = 0
    public var latticeAngle: Float = .pi / 3
    public var logSaturationBoost: Float = 0
    public var logBrightnessBoost: Float = 0
    public var valueB: Float = 1
    public var valueM: Float = 0
    public var weightRange: Float = 500
    public var logMix: Float = 0

    public var symmetryID = 2
    public var latticeRange = 2

    public var checkerboard = false
    public var intrainversion = false
    public var postCheckerboard = false
    public var postIntrainversion = false
    public var latticeLock = false
    public var infiniteRange = false

    public var paused = false
    public var spin = true
    public var hideCone = false
    public var autoBrightness = true
    public var controlMode = ControlMode.lattice

    // The 3D vessel, driven only from MIDI in cone mode (c10...c14 in ofApp.cpp).
    public var coneRadius: Float = 1
    public var coneHeight: Float = 1
    public var coneFlare: Float = 0.7
    public var coneTextureSpan: Float = 0.7
    public var coneRotation: Float = 0

    public var inputs: [InputLayer]

    public init() {
        inputs = Array(repeating: InputLayer(), count: 3)
        inputs[0].useCamera = true
        inputs[0].active = true
    }

    public struct FloatSpec {
        public let label: String
        public let range: ClosedRange<Float>
        public let keyPath: ReferenceWritableKeyPath<Parameters, Float>
    }

    public struct IntSpec {
        public let label: String
        public let range: ClosedRange<Int>
        public let keyPath: ReferenceWritableKeyPath<Parameters, Int>
    }

    public struct ToggleSpec {
        public let label: String
        public let keyPath: ReferenceWritableKeyPath<Parameters, Bool>
    }

    public static let floatSpecs: [FloatSpec] = [
        FloatSpec(label: "lattice scale", range: 4...600, keyPath: \.latticeScale),
        FloatSpec(label: "lattice aspect ratio", range: 0...1, keyPath: \.latticeAspectRatio),
        FloatSpec(label: "hue shift", range: -0.001...0.001, keyPath: \.hueShift),
        FloatSpec(label: "lattice rotation", range: 0...Float.pi, keyPath: \.latticeRotation),
        FloatSpec(label: "lattice angle", range: 0...Float.pi, keyPath: \.latticeAngle),
        FloatSpec(label: "log saturation boost", range: -3...3, keyPath: \.logSaturationBoost),
        FloatSpec(label: "log brightness boost", range: -0.7...0.7, keyPath: \.logBrightnessBoost),
        FloatSpec(label: "value_b", range: 0...1, keyPath: \.valueB),
        FloatSpec(label: "value_m", range: 0...1, keyPath: \.valueM),
        FloatSpec(label: "weight_range", range: 10...5000, keyPath: \.weightRange),
        FloatSpec(label: "log(mix)", range: -1...0, keyPath: \.logMix),
    ]

    public static let intSpecs: [IntSpec] = [
        IntSpec(label: "symmetry group", range: 0...16, keyPath: \.symmetryID),
        IntSpec(label: "lattice_range", range: 0...10, keyPath: \.latticeRange),
    ]

    public static let toggleSpecs: [ToggleSpec] = [
        ToggleSpec(label: "checker board", keyPath: \.checkerboard),
        ToggleSpec(label: "intrainversion", keyPath: \.intrainversion),
        ToggleSpec(label: "post checker board", keyPath: \.postCheckerboard),
        ToggleSpec(label: "post intrainversion", keyPath: \.postIntrainversion),
        ToggleSpec(label: "lattice lock", keyPath: \.latticeLock),
        ToggleSpec(label: "infinite range", keyPath: \.infiniteRange),
    ]

    /// Sets a float parameter from a normalised 0...1 controller position, over the
    /// range of its slider.
    public func setNormalized(_ keyPath: ReferenceWritableKeyPath<Parameters, Float>, _ t: Float) {
        guard let spec = Self.floatSpecs.first(where: { $0.keyPath == keyPath }) else {
            preconditionFailure("no slider range for \(keyPath)")
        }
        set(spec, normalized: t)
    }

    /// Sets a float parameter from a normalised 0...1 controller position.
    public func set(_ spec: FloatSpec, normalized t: Float) {
        let t = min(max(t, 0), 1)
        self[keyPath: spec.keyPath] = spec.range.lowerBound + t * (spec.range.upperBound - spec.range.lowerBound)
    }
}
