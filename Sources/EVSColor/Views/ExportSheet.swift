import EVSColorRender
import SwiftUI

/// Format choices for exporting the selected file.
struct ExportSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export \(model.selectedItem?.name ?? "")")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)

            if model.selectedItem?.kind == .video {
                videoOptions
            } else {
                photoOptions
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Export…") {
                    dismiss()
                    // Let the sheet close before the save panel opens.
                    DispatchQueue.main.async {
                        model.runExport()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    @ViewBuilder private var videoOptions: some View {
        let isProRes = model.videoExport.codec == .proRes422HQ
        Picker("Format", selection: $model.videoExport.codec) {
            ForEach(VideoExportOptions.Codec.allCases) { codec in
                Text(codec.displayName).tag(codec)
            }
        }
        Picker("File type", selection: $model.videoExport.container) {
            ForEach(VideoExportOptions.Container.allCases) { container in
                Text("." + container.fileExtension).tag(container)
            }
        }
        .disabled(isProRes)
        Picker("Quality", selection: $model.videoExport.quality) {
            ForEach(VideoExportOptions.Quality.allCases) { quality in
                Text(quality.displayName).tag(quality)
            }
        }
        .disabled(isProRes)
        Text(isProRes
             ? "ProRes is always written as a .mov at its own fixed quality. Files are large."
             : "The picture is written upright in Rec.709, with the original audio.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var photoOptions: some View {
        let lossy = model.photoFormat == .jpeg || model.photoFormat == .heic
        Picker("Format", selection: $model.photoFormat) {
            ForEach(PhotoFormat.allCases) { format in
                Text(format.displayName).tag(format)
            }
        }
        HStack {
            Text("Quality")
            Slider(value: $model.photoQuality, in: 0.5...1)
            Text("\(Int((model.photoQuality * 100).rounded()))")
                .font(.body.monospacedDigit())
                .frame(width: 34, alignment: .trailing)
        }
        .disabled(!lossy)
        Text("Exported at full resolution in sRGB, keeping the original's metadata.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
