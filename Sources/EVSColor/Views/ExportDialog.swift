import EVSColorCore
import EVSColorRender
import SwiftUI

/// Format choices for exporting the selected file. Return exports, Escape cancels.
struct ExportDialog: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x4) {
            DialogHeader(title: "Export", subtitle: model.selectedItem?.name)

            if model.selectedItem?.kind == .video {
                videoOptions
            } else {
                photoOptions
            }

            HStack(spacing: Theme.Space.x2) {
                Spacer()
                Button("Cancel") {
                    model.showExport = false
                }
                .evsButtonStyle(EVSButtonStyle(kind: .secondary, size: .large, pressScale: true))
                .keyboardShortcut(.cancelAction)
                Button("Export…") {
                    model.showExport = false
                    // Let the dialog go before the save panel opens.
                    DispatchQueue.main.async {
                        model.runExport()
                    }
                }
                .evsButtonStyle(EVSButtonStyle(kind: .primary, size: .large, pressScale: true))
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, Theme.Space.x2)
        }
    }

    @ViewBuilder private var videoOptions: some View {
        let isProRes = model.videoExport.codec == .proRes422HQ
        DialogField("Format") {
            EVSSegmentedControl(
                selection: $model.videoExport.codec,
                options: [
                    (value: VideoExportOptions.Codec.hevc10, title: "HEVC 10-bit"),
                    (value: VideoExportOptions.Codec.h264, title: "H.264"),
                    (value: VideoExportOptions.Codec.proRes422HQ, title: "ProRes 422 HQ"),
                ])
        }
        // ProRes has one container and one quality; the two choices stay in place and
        // show what will be used.
        DialogField("File type") {
            EVSSegmentedControl(
                selection: Binding(
                    get: { model.videoExport.effectiveContainer },
                    set: { model.videoExport.container = $0 }),
                options: VideoExportOptions.Container.allCases.map { (value: $0, title: "." + $0.fileExtension) })
        }
        .disabled(isProRes)
        DialogField("Quality") {
            EVSSegmentedControl(
                selection: $model.videoExport.quality,
                options: VideoExportOptions.Quality.allCases.map { (value: $0, title: $0.displayName) })
        }
        .disabled(isProRes)
        note(isProRes
             ? "ProRes is always written as a .mov at its own fixed quality. Files are large."
             : "The picture is written upright in Rec.709, with the original audio.")
    }

    @ViewBuilder private var photoOptions: some View {
        let lossy = model.photoFormat == .jpeg || model.photoFormat == .heic
        DialogField("Format") {
            EVSSegmentedControl(
                selection: $model.photoFormat,
                options: PhotoFormat.allCases.map { (value: $0, title: $0.displayName) })
        }
        DialogField("Quality") {
            HStack(spacing: Theme.Space.x3) {
                EVSSlider(value: $model.photoQuality, range: 0.5...1, accessibilityLabel: "Quality", onReset: {
                    model.photoQuality = 0.92
                })
                Text("\(Int((model.photoQuality * 100).rounded()))")
                    .font(Theme.Typography.value)
                    .foregroundStyle(lossy ? Theme.Palette.textPrimary : Theme.Palette.textDisabled)
                    .frame(width: 28, alignment: .trailing)
            }
            .frame(height: Theme.Size.control)
        }
        .disabled(!lossy)
        note(lossy
             ? "Exported at full resolution in sRGB, keeping the original's metadata."
             : "Exported at full resolution in sRGB without loss, keeping the original's metadata.")
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typography.body)
            .foregroundStyle(Theme.Palette.textQuiet)
            // Two lines are reserved, so the buttons do not move when the note changes.
            .lineLimit(2, reservesSpace: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A control in a dialog with its name above it.
private struct DialogField<Content: View>: View {
    let title: String
    private let content: () -> Content
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x2) {
            Text(title)
                .font(Theme.Typography.label)
                .foregroundStyle(isEnabled ? Theme.Palette.textTertiary : Theme.Palette.textDisabled)
            content()
        }
    }
}
