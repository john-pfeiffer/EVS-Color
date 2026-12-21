import EVSColorCore
import SwiftUI

/// The column of controls on the right.
struct InspectorView: View {
    @EnvironmentObject private var model: AppModel

    static let width: CGFloat = 348
    /// Room kept free on the right for a scroll bar. With "always show scroll bars" the bar
    /// takes this space itself; the fixed content width keeps controls out from under it
    /// in either case.
    private static let scrollBarGutter: CGFloat = 16

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HistogramView(model: model.viewer.histogram)
                InputSection()
                LightSection()
                ColorSection()
                WheelsSection()
                LookSection()
                EffectsSection()
                MasksSection()
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .padding(.vertical, 10)
            .frame(width: Self.width - Self.scrollBarGutter, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(model.selectedItem == nil)
        .opacity(model.selectedItem == nil ? 0.5 : 1)
    }
}

/// A menu of the LUT library with "None"-style first entry and an import command.
private struct LUTPicker: View {
    @EnvironmentObject private var model: AppModel
    let noneTitle: String
    let selection: String?
    let onSelect: (String?) -> Void

    var body: some View {
        Menu {
            Button(noneTitle) { onSelect(nil) }
            if !model.lutNames.isEmpty {
                Divider()
                ForEach(model.lutNames, id: \.self) { name in
                    Button {
                        onSelect(name)
                    } label: {
                        if name == selection {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                }
            }
            Divider()
            Button("Import LUT…") {
                if let name = model.importLUTPanel().first {
                    onSelect(name)
                }
            }
            Button("Show LUT Folder") {
                model.revealLUTFolder()
            }
        } label: {
            Text(title).lineLimit(1).truncationMode(.middle)
        }
        .controlSize(.small)
    }

    private var title: String {
        guard let selection else { return noneTitle }
        return model.lutNames.contains(selection) ? selection : "\(selection) (missing)"
    }
}

private struct InputSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        InspectorSection("Input") {
            LabeledRow("Profile") {
                Picker("Profile", selection: model.binding(\.input.profile)) {
                    ForEach(InputProfile.allCases) { profile in
                        Text(profile.displayName).tag(profile)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }
            LabeledRow("Conversion") {
                LUTPicker(
                    noneTitle: model.grade.input.profile.isLog ? "Built-in" : "None",
                    selection: model.grade.input.conversion == .lut ? model.grade.input.conversionLUT : nil
                ) { name in
                    model.change { grade in
                        if let name {
                            grade.input.conversion = .lut
                            grade.input.conversionLUT = name
                        } else {
                            grade.input.conversion = .builtIn
                        }
                    }
                }
            }
            if model.grade.input.profile.isLog && model.grade.input.conversion == .builtIn {
                LabeledRow("Gamut") {
                    Picker("Gamut", selection: model.binding(\.input.gamut)) {
                        ForEach(InputGamut.allCases) { gamut in
                            Text(gamut.displayName).tag(gamut)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
            }
            if let camera = model.selectedItem?.camera {
                Text("Remembered for \(camera)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

private struct LightSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        InspectorSection("Light", onReset: {
            model.change { grade in
                let fresh = BasicSettings()
                grade.basic.exposure = fresh.exposure
                grade.basic.contrast = fresh.contrast
                grade.basic.highlights = fresh.highlights
                grade.basic.shadows = fresh.shadows
                grade.basic.whites = fresh.whites
                grade.basic.blacks = fresh.blacks
            }
        }) {
            GradeSlider(title: "Exposure", value: model.binding(\.basic.exposure), range: -5...5, decimals: 2)
            GradeSlider(title: "Contrast", value: model.binding(\.basic.contrast))
            GradeSlider(title: "Highlights", value: model.binding(\.basic.highlights))
            GradeSlider(title: "Shadows", value: model.binding(\.basic.shadows))
            GradeSlider(title: "Whites", value: model.binding(\.basic.whites))
            GradeSlider(title: "Blacks", value: model.binding(\.basic.blacks))
        }
    }
}

private struct ColorSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        InspectorSection("Colour", onReset: {
            model.change { grade in
                grade.basic.temperature = 0
                grade.basic.tint = 0
                grade.basic.saturation = 0
                grade.basic.vibrance = 0
            }
        }) {
            GradeSlider(title: "Temperature", value: model.binding(\.basic.temperature))
            GradeSlider(title: "Tint", value: model.binding(\.basic.tint))
            GradeSlider(title: "Saturation", value: model.binding(\.basic.saturation))
            GradeSlider(title: "Vibrance", value: model.binding(\.basic.vibrance))
        }
    }
}

private struct WheelsSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        InspectorSection("Colour Wheels", onReset: {
            model.change { $0.wheels = WheelSettings() }
        }) {
            HStack(alignment: .top, spacing: 0) {
                ColorWheelControl(title: "Shadows", wheel: model.binding(\.wheels.shadows))
                Spacer(minLength: 4)
                ColorWheelControl(title: "Midtones", wheel: model.binding(\.wheels.midtones))
                Spacer(minLength: 4)
                ColorWheelControl(title: "Highlights", wheel: model.binding(\.wheels.highlights))
            }
        }
    }
}

private struct LookSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        InspectorSection("Look", onReset: {
            model.change { $0.look = LookSettings() }
        }) {
            LabeledRow("LUT") {
                LUTPicker(noneTitle: "None", selection: model.grade.look.lut) { name in
                    model.change { $0.look.lut = name }
                }
            }
            GradeSlider(title: "Intensity", value: model.binding(\.look.intensity), range: 0...100, defaultValue: 100)
                .disabled(model.grade.look.lut == nil)
        }
    }
}

private struct EffectsSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        InspectorSection("Effects", onReset: {
            model.change { grade in
                grade.glow = GlowSettings()
                grade.blurVignette = BlurVignetteSettings()
                grade.vignette = VignetteSettings()
                grade.grain = GrainSettings()
            }
        }) {
            effectTitle("Glow")
            GradeSlider(title: "Amount", value: model.binding(\.glow.amount), range: 0...100)
            GradeSlider(title: "Threshold", value: model.binding(\.glow.threshold), range: 0...100, defaultValue: 60)
            GradeSlider(title: "Radius", value: model.binding(\.glow.radius), range: 0...100, defaultValue: 50)

            effectTitle("Blur Vignette")
            GradeSlider(title: "Amount", value: model.binding(\.blurVignette.amount), range: 0...100)
            GradeSlider(title: "Size", value: model.binding(\.blurVignette.size), range: 0...100, defaultValue: 50)
            GradeSlider(title: "Feather", value: model.binding(\.blurVignette.feather), range: 0...100, defaultValue: 50)

            effectTitle("Vignette")
            GradeSlider(title: "Amount", value: model.binding(\.vignette.amount))
            GradeSlider(title: "Size", value: model.binding(\.vignette.size), range: 0...100, defaultValue: 50)
            GradeSlider(title: "Feather", value: model.binding(\.vignette.feather), range: 0...100, defaultValue: 50)

            effectTitle("Grain")
            GradeSlider(title: "Amount", value: model.binding(\.grain.amount), range: 0...100)
            GradeSlider(title: "Size", value: model.binding(\.grain.size), range: 0...100, defaultValue: 30)
        }
    }

    private func effectTitle(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.top, 4)
    }
}

private struct MasksSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        InspectorSection("Masks") {
            HStack {
                Menu {
                    Button("Radial") { model.addMask(.radial) }
                    Button("Linear Gradient") { model.addMask(.linear) }
                    Button("Luminance Range") { model.addMask(.none) }
                } label: {
                    Label("Add Mask", systemImage: "plus")
                }
                .controlSize(.small)
                .fixedSize()
                Spacer()
                Toggle("Show", isOn: $model.showMaskOverlay)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .help("Tint the selected mask's area red in the viewer")
            }
            if model.grade.masks.isEmpty {
                Text("A mask limits an adjustment to part of the picture.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.grade.masks) { mask in
                MaskRow(mask: mask, isSelected: mask.id == model.selectedMaskID)
            }
            if let mask = model.selectedMask {
                Divider()
                MaskEditor(mask: mask)
            }
        }
    }
}

private struct MaskRow: View {
    @EnvironmentObject private var model: AppModel
    let mask: MaskLayer
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 6) {
            Toggle("Enabled", isOn: model.maskBinding(mask.id, \.enabled, fallback: true))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .controlSize(.small)
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
            Text(mask.name).font(.caption)
            Spacer()
            Button {
                model.removeMask(mask.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Delete this mask")
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 5).fill(isSelected ? Color.accentColor.opacity(0.25) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectedMaskID = isSelected ? nil : mask.id
        }
    }

    private var icon: String {
        switch mask.shape {
        case .radial: return "circle.dashed"
        case .linear: return "square.split.1x2"
        case .none: return "sun.max"
        }
    }
}

private struct MaskEditor: View {
    @EnvironmentObject private var model: AppModel
    let mask: MaskLayer

    var body: some View {
        let id = mask.id
        VStack(alignment: .leading, spacing: 8) {
            LabeledRow("Shape") {
                Picker("Shape", selection: model.maskBinding(id, \.shape, fallback: .radial)) {
                    ForEach(MaskShape.allCases) { shape in
                        Text(shape.displayName).tag(shape)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }
            if mask.shape != .none {
                Toggle("Invert", isOn: model.maskBinding(id, \.invert, fallback: false))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
            }
            if mask.shape == .radial {
                GradeSlider(title: "Feather", value: model.maskBinding(id, \.feather, fallback: 50), range: 0...100, defaultValue: 50)
            }
            Toggle("Limit to a brightness range", isOn: model.maskBinding(id, \.lumaEnabled, fallback: false))
                .toggleStyle(.checkbox)
                .controlSize(.small)
            if mask.lumaEnabled {
                GradeSlider(title: "From", value: model.maskBinding(id, \.lumaLow, fallback: 0), range: 0...100)
                GradeSlider(title: "To", value: model.maskBinding(id, \.lumaHigh, fallback: 100), range: 0...100, defaultValue: 100)
                GradeSlider(title: "Softness", value: model.maskBinding(id, \.lumaSoftness, fallback: 10), range: 0...50, defaultValue: 10)
            }
            Divider()
            GradeSlider(title: "Exposure", value: model.maskBinding(id, \.exposure, fallback: 0), range: -4...4, decimals: 2)
            GradeSlider(title: "Contrast", value: model.maskBinding(id, \.contrast, fallback: 0))
            GradeSlider(title: "Saturation", value: model.maskBinding(id, \.saturation, fallback: 0))
            GradeSlider(title: "Temperature", value: model.maskBinding(id, \.temperature, fallback: 0))
            GradeSlider(title: "Tint", value: model.maskBinding(id, \.tint, fallback: 0))
            GradeSlider(title: "Strength", value: model.maskBinding(id, \.strength, fallback: 100), range: 0...100, defaultValue: 100)
        }
    }
}
