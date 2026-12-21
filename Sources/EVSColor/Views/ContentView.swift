import EVSColorCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var isDropTarget = false
    @State private var presetName = ""

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ViewerArea(viewer: model.viewer)
                if model.selectedItem?.kind == .video {
                    Divider()
                    TransportBar(player: model.player)
                }
                Divider()
                MediaStrip()
            }
            Divider()
            InspectorView()
                .frame(width: InspectorView.width)
        }
        .frame(minWidth: 940, minHeight: 600)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ZoomControls(viewer: model.viewer)
                Toggle(isOn: $model.showOriginal) {
                    Label("Original", systemImage: "circle.lefthalf.filled")
                }
                .toggleStyle(.button)
                .help("Show the file before grading (hold \\)")
                .disabled(model.selectedItem == nil)

                presetMenu

                Button {
                    model.showExport = true
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help("Export the selected file (⌘E)")
                .disabled(model.selectedItem == nil || model.exportJob != nil)
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTarget) { providers in
            model.handleDrop(providers)
            return true
        }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $model.showExport) {
            ExportSheet().environmentObject(model)
        }
        .alert("Save Preset", isPresented: $model.showPresetPrompt) {
            TextField("Name", text: $presetName)
            Button("Save") {
                model.savePreset(named: presetName)
                presetName = ""
            }
            Button("Cancel", role: .cancel) {
                presetName = ""
            }
        } message: {
            Text("Saves the current look. Input settings are not part of a preset.")
        }
        .alert(
            model.alert?.title ?? "",
            isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } }),
            presenting: model.alert
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { alert in
            Text(alert.message)
        }
    }

    private var presetMenu: some View {
        Menu {
            if model.presets.isEmpty {
                Text("No presets yet")
            }
            ForEach(model.presets) { preset in
                Button(preset.name) {
                    model.applyPreset(preset)
                }
            }
            Divider()
            Button("Save Current as Preset…") {
                model.showPresetPrompt = true
            }
            if !model.presets.isEmpty {
                Menu("Delete Preset") {
                    ForEach(model.presets) { preset in
                        Button(preset.name) {
                            model.deletePreset(preset)
                        }
                    }
                }
            }
        } label: {
            Label("Presets", systemImage: "wand.and.stars")
        }
        .help("Apply or save a look")
        .disabled(model.selectedItem == nil)
    }
}

/// The picture, with the mask outline, messages and export progress layered over it.
private struct ViewerArea: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var viewer: ViewerController

    var body: some View {
        ZStack {
            ViewerView(controller: viewer)
            MaskOverlayView(viewer: viewer)

            if let failure = viewer.failure {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text(failure).multilineTextAlignment(.center)
                }
                .foregroundStyle(.secondary)
                .padding(40)
            } else if model.items.isEmpty {
                EmptyState()
            } else if model.isLoading {
                ProgressView().controlSize(.large)
            }

            if model.showOriginal && viewer.layout.hasImage {
                VStack {
                    HStack {
                        Text("Original")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.black.opacity(0.6)))
                            .foregroundStyle(.white)
                        Spacer()
                    }
                    Spacer()
                }
                .padding(10)
                .allowsHitTesting(false)
            }

            if let job = model.exportJob {
                ExportProgressPanel(job: job)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct EmptyState: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 44))
                .foregroundStyle(.tertiary)
            Text("Drop photos or videos here")
                .font(.title3)
                .foregroundStyle(.secondary)
            Button("Open…") {
                model.openPanel()
            }
            .controlSize(.large)
        }
    }
}

private struct ExportProgressPanel: View {
    @EnvironmentObject private var model: AppModel
    let job: ExportJob

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Exporting \(job.name)")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            // Drawn directly rather than with ProgressView, whose animation trails a fast export.
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(Color.accentColor)
                        .frame(width: max(geometry.size.height, geometry.size.width * min(max(job.progress, 0), 1)))
                }
            }
            .frame(height: 6)
            HStack {
                Text("\(Int((job.progress * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") {
                    model.cancelExport()
                }
            }
        }
        .padding(16)
        .frame(width: 320)
        .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial))
        .shadow(radius: 12)
    }
}

/// Fit / 100 % buttons and the current zoom.
private struct ZoomControls: View {
    @ObservedObject var viewer: ViewerController

    var body: some View {
        HStack(spacing: 4) {
            Button("Fit") {
                viewer.zoomToFit()
            }
            .help("Fit the picture in the window (⌘0)")
            Button("100%") {
                viewer.zoomToActualSize()
            }
            .help("One image pixel per screen pixel (⌘1)")
            Text("\(viewer.layout.zoomPercent)%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
        .disabled(!viewer.layout.hasImage)
    }
}
