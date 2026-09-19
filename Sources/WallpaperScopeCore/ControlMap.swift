/// Things a key or MIDI button asks for that are not just a parameter change.
public enum ControlAction: Equatable, Sendable {
    case clearFeedback(opaque: Bool)
    /// Restart the loop from the pattern as displayed.
    case copyPatternToFeedback
    case grabScreen
    case reloadShaders
}

/// The MIDI controller layout: port of ofApp::handleMidiMessage(). Which controls
/// are live depends on the control mode (keys 1, 2, 3).
@MainActor
public enum MidiMap {
    /// Applies one control-change message. Buttons act on value 127 only, which is
    /// what the controller sends on press.
    public static func apply(control: Int, value: Int, to p: Parameters) -> [ControlAction] {
        let v = Float(value)
        let t = v / 127
        let pressed = value == 127

        switch p.controlMode {
        case .lattice:
            switch control {
            case 9: p.setNormalized(\.logMix, t)
            case 10: p.setNormalized(\.valueB, t)
            case 14: p.setNormalized(\.latticeScale, t)
            case 15: p.latticeRotation = t * .pi
            case 16: p.latticeAngle = t * .pi
            case 17: p.setNormalized(\.logSaturationBoost, t)
            case 18: p.setNormalized(\.logBrightnessBoost, t)
            case 21: p.setNormalized(\.valueM, t)
            // Runs to nearly 2, past the end of the slider, as it did in the OF app.
            case 20: p.latticeAspectRatio = v / 64

            case 8: p.inputs[0].angle = v / 128 * .pi
            case 19:
                let range = InputLayer.scaleRange
                p.inputs[0].scale = range.lowerBound + t * (range.upperBound - range.lowerBound)

            case 22:
                let group = Int(17 * (v / 129))
                if group != p.symmetryID {
                    p.symmetryID = group
                    return [.copyPatternToFeedback]
                }

            case 23 where pressed: p.checkerboard.toggle()
            case 24 where pressed: p.intrainversion.toggle()
            case 25 where pressed: p.postCheckerboard.toggle()
            case 26 where pressed: p.postIntrainversion.toggle()
            case 28 where pressed: p.autoBrightness.toggle()
            case 29 where pressed: return [.reloadShaders]
            case 30 where pressed: return [.grabScreen]
            case 31 where pressed: return [.clearFeedback(opaque: false)]
            default: break
            }

        case .cone:
            switch control {
            case 3: p.coneRadius = v / 128
            case 4: p.coneHeight = v / 128
            case 5: p.coneFlare = v / 123
            case 6: p.coneTextureSpan = v / 63
            case 7: p.coneRotation = v / 128
            default: break
            }

        case .input:
            break
        }
        return []
    }
}

/// Port of ofApp::keyPressed().
@MainActor
public enum KeyMap {
    public static let help: [(key: String, action: String)] = [
        ("space", "pause"), ("c", "clear feedback to white"), ("g", "grab screen"),
        ("1 / 2 / 3", "MIDI controls: lattice / input / cone"), ("s", "cone spin"), ("h", "hide cone"),
    ]

    /// Returns nil for keys that mean nothing here, so they can go on to the system.
    public static func apply(key: Character, to p: Parameters) -> [ControlAction]? {
        switch key {
        case " ": p.paused.toggle()
        case "1": p.controlMode = .lattice
        case "2": p.controlMode = .input
        case "3": p.controlMode = .cone
        case "s": p.spin.toggle()
        case "h": p.hideCone.toggle()
        case "c": return [.clearFeedback(opaque: true)]
        case "g": return [.grabScreen]
        default: return nil
        }
        return []
    }
}
