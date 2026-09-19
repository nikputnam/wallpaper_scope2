import SwiftUI
import WallpaperScopeCore

/// The ofxGui panel: one control per entry in the Parameters spec tables.
struct ControlsView: View {
    @Bindable var model: AppModel
    private var parameters: Parameters { model.parameters }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Toggle("pause", isOn: binding(\.paused))
                    Spacer()
                    Button("Clear Feedback") { model.perform([.clearFeedback(opaque: false)]) }
                }
                Toggle("auto brightness", isOn: binding(\.autoBrightness))
                Picker("MIDI controls", selection: binding(\.controlMode)) {
                    Text("lattice").tag(ControlMode.lattice)
                    Text("input").tag(ControlMode.input)
                    Text("cone").tag(ControlMode.cone)
                }
                .pickerStyle(.segmented)
                Picker("camera", selection: $model.cameraID) {
                    Text("default").tag(String?.none)
                    ForEach(model.cameras) { Text($0.name).tag(String?.some($0.id)) }
                }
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
                Divider()
                ForEach(parameters.inputs.indices, id: \.self) { index in
                    DisclosureGroup("img\(index)") { layerControls(index) }
                }
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
                    ForEach(KeyMap.help, id: \.key) { entry in
                        GridRow {
                            Text(entry.key).monospaced()
                            Text(entry.action)
                        }
                    }
                }
                .foregroundStyle(.secondary)
            }
            .font(.caption)
            .controlSize(.small)
            .padding(10)
        }
        .frame(width: 240)
    }

    @ViewBuilder
    private func layerControls(_ index: Int) -> some View {
        let sliders: [(String, WritableKeyPath<InputLayer, Float>, ClosedRange<Float>)] = [
            ("angle", \.angle, InputLayer.angleRange),
            ("x", \.x, InputLayer.positionRange),
            ("y", \.y, InputLayer.positionRange),
            ("scale", \.scale, InputLayer.scaleRange),
            ("spotlight", \.spotlight, InputLayer.spotlightRange),
            ("spotlight margin", \.spotlightMargin, InputLayer.spotlightMarginRange),
        ]
        VStack(alignment: .leading, spacing: 6) {
            ForEach(sliders, id: \.0) { label, keyPath, range in
                let value = layerBinding(index, keyPath)
                VStack(alignment: .leading, spacing: 0) {
                    LabeledContent(label, value: value.wrappedValue.formatted(.number.precision(.significantDigits(3))))
                    Slider(value: value, in: range)
                }
            }
            Toggle("use camera", isOn: layerBinding(index, \.useCamera))
            Toggle("active", isOn: layerBinding(index, \.active))
        }
        .padding(.leading, 4)
    }

    private func layerBinding<Value>(_ index: Int, _ keyPath: WritableKeyPath<InputLayer, Value>) -> Binding<Value> {
        Binding(
            get: { parameters.inputs[index][keyPath: keyPath] },
            set: { parameters.inputs[index][keyPath: keyPath] = $0 })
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
