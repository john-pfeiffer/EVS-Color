import EVSColorCore
import SwiftUI
import UniformTypeIdentifiers

/// The whole window: top bar, viewer, transport and media strip on the left, the
/// inspector on the right, and the layers that float above them.
struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var isDropTarget = false
    @State private var isFullScreen = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                TopBar(viewer: model.viewer, isFullScreen: isFullScreen)
                ViewerArea(viewer: model.viewer)
                // Present whenever the list holds a video, so stepping between clips
                // and stills does not resize the picture.
                if model.items.contains(where: { $0.kind == .video }) {
                    TransportBar(player: model.player)
                }
                MediaStrip()
            }
            InspectorView()
                .hairline(.leading)
        }
        .background(Theme.Palette.background)
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                    .strokeBorder(Theme.Palette.active, lineWidth: 2)
                    .padding(Theme.Space.x1)
                    .allowsHitTesting(false)
            }
        }
        .overlay(ModalLayer())
        .overlay(PopupLayer(center: PopupCenter.shared))
        .background(WindowChrome(barHeight: Theme.Size.topBar, isFullScreen: $isFullScreen))
        .ignoresSafeArea()
        .frame(minWidth: 940, minHeight: 600)
        .focusEffectDisabled()
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTarget) { providers in
            model.handleDrop(providers)
            return true
        }
    }
}

// MARK: - Top bar

/// The app's own title bar: what is open, and the few actions that apply to it.
/// Empty stretches of it move the window.
private struct TopBar: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var viewer: ViewerController
    let isFullScreen: Bool

    var body: some View {
        let item = model.selectedItem
        HStack(spacing: Theme.Space.x2) {
            if let item {
                Text(item.name)
                    .font(Theme.Typography.title)
                    .foregroundStyle(Theme.Palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if let camera = item.camera {
                    Text(camera)
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Palette.textQuiet)
                        .lineLimit(1)
                }
            } else {
                Text("EVS Color")
                    .font(Theme.Typography.title)
                    .foregroundStyle(Theme.Palette.textTertiary)
            }
            Spacer(minLength: Theme.Space.x3)

            // The readout keeps its width whatever the number, so the buttons stay put.
            Text(viewer.layout.hasImage ? "\(viewer.layout.zoomPercent)%" : "")
                .font(Theme.Typography.smallValue)
                .foregroundStyle(Theme.Palette.textQuiet)
                .frame(width: 44, alignment: .trailing)
            HStack(spacing: 2) {
                Button("Fit") {
                    viewer.zoomToFit()
                }
                .evsTooltip("Fit the picture in the window  ⌘0")
                Button("100%") {
                    viewer.zoomToActualSize()
                }
                .evsTooltip("One image pixel per screen pixel  ⌘1")
            }
            .buttonStyle(EVSButtonStyle(kind: .quiet, size: .small))
            .disabled(!viewer.layout.hasImage)

            EVSIconButton(
                systemName: "circle.lefthalf.filled", label: "Show original", isOn: model.showOriginal,
                tooltip: "Show the file before grading  (hold \\)"
            ) {
                model.showOriginal.toggle()
            }
            .disabled(item == nil)

            MenuAnchor(alignTrailing: true, minWidth: 220, items: { presetItems }) { open in
                Button(action: open) {
                    HStack(spacing: 6) {
                        Text("Presets")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(item == nil ? Theme.Palette.textDisabled : Theme.Palette.textQuiet)
                    }
                }
                .buttonStyle(EVSButtonStyle(kind: .quiet))
            }
            .disabled(item == nil)

            Button("Export") {
                model.showExport = true
            }
            .buttonStyle(EVSButtonStyle(kind: .primary, pressScale: true))
            .disabled(item == nil || model.exportJob != nil)
            .evsTooltip("Export the selected file  ⌘E")
        }
        .padding(.leading, isFullScreen ? Theme.Space.x4 : WindowChrome.buttonsWidth)
        .padding(.trailing, Theme.Space.x3)
        .frame(height: Theme.Size.topBar)
        .background(WindowDragArea())
        .hairline(.bottom)
    }

    private var presetItems: [EVSMenuItem] {
        var items: [EVSMenuItem] = []
        if model.presets.isEmpty {
            items.append(.caption("No presets yet"))
        } else {
            items.append(.caption("Apply a look"))
            for preset in model.presets {
                items.append(EVSMenuItem(
                    title: preset.name,
                    action: { model.applyPreset(preset) },
                    trailingIcon: "trash",
                    trailingLabel: "Delete \(preset.name)",
                    trailingAction: { model.deletePreset(preset) }))
            }
        }
        items.append(.separator)
        items.append(.action("Save current as preset…") {
            model.showPresetPrompt = true
        })
        return items
    }
}

// MARK: - Viewer

/// The picture, with the mask outline, messages and notices layered over it.
private struct ViewerArea: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var viewer: ViewerController

    var body: some View {
        ZStack {
            ViewerView(controller: viewer)
            MaskOverlayView(viewer: viewer)

            if let failure = viewer.failure {
                VStack(spacing: Theme.Space.x2) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28, weight: .regular))
                        .foregroundStyle(Theme.Palette.negative)
                    Text(failure)
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.Palette.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(Theme.Space.x8)
            } else if model.items.isEmpty {
                EmptyState()
            } else if model.isLoading {
                EVSSpinner()
                    .modifier(AppearsAfterDelay())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Palette.canvas)
        .overlay(alignment: .topLeading) {
            if model.showOriginal && viewer.layout.hasImage {
                Text("Original")
                    .font(Theme.Typography.smallStrong)
                    .foregroundStyle(Theme.Palette.textPrimary)
                    .padding(.horizontal, Theme.Space.x2)
                    .frame(height: 22)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .overlay(Capsule().strokeBorder(Theme.Palette.ring, lineWidth: 1))
                    .padding(Theme.Space.x3)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // Progress and its result share one place: the notice that an export has
            // finished appears where its progress was.
            Group {
                if let job = model.exportJob {
                    ExportProgressNotice(job: job)
                        .transition(.opacity)
                } else if let toast = model.toast {
                    ToastNotice(toast: toast)
                        .id(toast.id)
                        .transition(.opacity)
                }
            }
            .padding(Theme.Space.x4)
            .animation(Theme.Motion.exit, value: model.toast?.id)
            .animation(Theme.Motion.exit, value: model.exportJob != nil)
        }
        .clipped()
    }
}

private struct EmptyState: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: Theme.Space.x4) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(Theme.Palette.textDisabled)
            VStack(spacing: Theme.Space.x1) {
                Text("Drop photos or videos here")
                    .font(Theme.Typography.title)
                    .foregroundStyle(Theme.Palette.textSecondary)
                Text("F-Log and GoPro footage is recognised and converted for you.")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Palette.textQuiet)
                    .multilineTextAlignment(.center)
            }
            Button("Open…") {
                model.openPanel()
            }
            .buttonStyle(EVSButtonStyle(kind: .primary, size: .large, pressScale: true))
        }
        .padding(Theme.Space.x8)
    }
}

private struct ExportProgressNotice: View {
    @EnvironmentObject private var model: AppModel
    let job: ExportJob

    var body: some View {
        ToastContainer {
            VStack(alignment: .leading, spacing: Theme.Space.x2) {
                HStack(spacing: Theme.Space.x2) {
                    Text("Exporting \(job.name)")
                        .font(Theme.Typography.label)
                        .foregroundStyle(Theme.Palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: Theme.Space.x2)
                    Text("\(Int((job.progress * 100).rounded()))%")
                        .font(Theme.Typography.value)
                        .foregroundStyle(Theme.Palette.textTertiary)
                        .frame(width: 40, alignment: .trailing)
                }
                HStack(spacing: Theme.Space.x3) {
                    EVSProgressBar(fraction: job.progress)
                    Button("Cancel") {
                        model.cancelExport()
                    }
                    .buttonStyle(EVSButtonStyle(kind: .secondary, size: .small))
                }
            }
            .padding(.leading, Theme.Space.x3)
            .padding(.trailing, 6)
            .padding(.top, Theme.Space.x2)
            .padding(.bottom, 6)
            .frame(width: 340)
        }
    }
}

private struct ToastNotice: View {
    @EnvironmentObject private var model: AppModel
    let toast: ToastMessage

    var body: some View {
        ToastContainer {
            HStack(spacing: Theme.Space.x2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(toast.title)
                        .font(Theme.Typography.label)
                        .foregroundStyle(Theme.Palette.textPrimary)
                        .lineLimit(1)
                    if !toast.detail.isEmpty {
                        Text(toast.detail)
                            .font(Theme.Typography.small)
                            .foregroundStyle(Theme.Palette.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: Theme.Space.x2)
                if let actionTitle = toast.actionTitle {
                    Button(actionTitle) {
                        model.performToastAction()
                    }
                    .buttonStyle(EVSButtonStyle(kind: .secondary, size: .small))
                }
                EVSIconButton(systemName: "xmark", label: "Dismiss", size: 24, glyphSize: 10) {
                    model.dismissToast()
                }
            }
            .padding(.leading, Theme.Space.x3)
            .padding(.trailing, 6)
            .padding(.vertical, Theme.Space.x2)
            .frame(width: 340)
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Dialogs

/// The dialog that is open, if any, over a dimmed window.
private struct ModalLayer: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            if model.showExport {
                DialogContainer(onDismiss: { model.showExport = false }) {
                    ExportDialog()
                }
                .transition(.opacity)
            }
            if model.showPresetPrompt {
                DialogContainer(width: 380, onDismiss: { model.showPresetPrompt = false }) {
                    PresetDialog()
                }
                .transition(.opacity)
            }
            if let alert = model.alert {
                DialogContainer(width: 380) {
                    AlertDialog(alert: alert)
                }
                .id(alert.id)
                .transition(.opacity)
            }
        }
        .animation(Theme.Motion.exit, value: model.showExport)
        .animation(Theme.Motion.exit, value: model.showPresetPrompt)
        .animation(Theme.Motion.exit, value: model.alert?.id)
    }
}

private struct PresetDialog: View {
    @EnvironmentObject private var model: AppModel
    @State private var name = ""

    var body: some View {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let replaces = model.presets.contains { $0.name == trimmed }
        VStack(alignment: .leading, spacing: Theme.Space.x4) {
            DialogHeader(title: "Save preset")
            Text("Saves the current look. Input settings stay with the footage and are not part of a preset.")
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.Palette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            EVSTextField(placeholder: "Name", text: $name, onSubmit: save)
            HStack(spacing: Theme.Space.x2) {
                Spacer()
                Button("Cancel") {
                    model.showPresetPrompt = false
                }
                .buttonStyle(EVSButtonStyle(kind: .secondary, size: .large, pressScale: true))
                .keyboardShortcut(.cancelAction)
                // The width is fixed so the button row does not move when the word changes.
                Button(replaces ? "Replace" : "Save", action: save)
                    .buttonStyle(EVSButtonStyle(kind: .primary, size: .large, pressScale: true, minWidth: 56))
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
    }

    private func save() {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        model.savePreset(named: name)
        model.showPresetPrompt = false
    }
}

private struct AlertDialog: View {
    @EnvironmentObject private var model: AppModel
    let alert: AlertMessage

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x4) {
            DialogHeader(title: alert.title)
            Text(alert.message)
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack {
                Spacer()
                Button("OK") {
                    model.alert = nil
                }
                .buttonStyle(EVSButtonStyle(kind: .primary, size: .large, pressScale: true, minWidth: 56))
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}
