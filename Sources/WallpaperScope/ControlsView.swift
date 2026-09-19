import SwiftUI
import WallpaperScopeCore

/// The ofxGui panel: one control per entry in the Parameters spec tables.
struct ControlsView: View {
    let parameters: Parameters
    let clearFeedback: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Toggle("pause", isOn: binding(\.paused))
                    Spacer()
                    Button("Clear Feedback", action: clearFeedback)
                }
                Toggle("auto brightness", isOn: binding(\.autoBrightness))
                Divider()
                ForEach(Parameters.intSpecs, id: \.label) { spec in
                    let value = binding(spec.keyPath)
                    Stepper(value: value, in: spec.range) {
                        LabeledContent(spec.label, value: intText(spec, value.wrappedValue))
                    }
                }
                Divider()
                ForEach(Parameters.floatSpecs, id: \.label) { spec in
                    let value = binding(spec.keyPath)
                    VStack(alignment: .leading, spacing: 0) {
                        LabeledContent(spec.label, value: value.wrappedValue.formatted(.number.precision(.significantDigits(3))))
                        Slider(value: value, in: spec.range)
                    }
                }
                Divider()
                ForEach(Parameters.toggleSpecs, id: \.label) { spec in
                    Toggle(spec.label, isOn: binding(spec.keyPath))
                }
            }
            .font(.caption)
            .controlSize(.small)
            .padding(10)
        }
        .frame(width: 240)
    }

    private func binding<Value>(_ keyPath: ReferenceWritableKeyPath<Parameters, Value>) -> Binding<Value> {
        Binding(
            get: { parameters[keyPath: keyPath] },
            set: { parameters[keyPath: keyPath] = $0 })
    }

    private func intText(_ spec: Parameters.IntSpec, _ value: Int) -> String {
        if spec.keyPath == \Parameters.symmetryID, let group = SymmetryGroup(rawValue: value) {
            return "\(group.label) (\(value))"
        }
        return String(value)
    }
}
