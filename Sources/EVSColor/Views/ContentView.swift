import EVSColorCore
import SwiftUI
import UniformTypeIdentifiers

/// The whole window: top bar, viewer, transport and media strip on the left, the
/// inspector on the right, and the layers that float above them.
///
/// In focus mode (full screen) the picture has the whole screen. The inspector waits
/// off the right edge and the transport and strip off the bottom; each comes in over
/// the picture while the pointer is at its edge or over it. The panels are the same
/// views in both arrangements, so nothing in them is lost on the way in or out.
struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var inspectorReveal = EdgeReveal()
    @StateObject private var bottomReveal = EdgeReveal()
    @State private var isDropTarget = false
    @State private var barInset = WindowChrome.defaultInset

    var body: some View {
        let focus = model.isFocusMode
        // The transport is present whenever the list holds a video, so stepping between
        // clips and stills does not resize the picture.
        let hasVideo = model.items.contains { $0.kind == .video }
        let bottomHeight = MediaStrip.height + (hasVideo ? Theme.Size.bar : 0)
        let inspectorShown = !focus || inspectorReveal.isShown
        let bottomShown = !focus || bottomReveal.isShown
        ZStack {
            ViewerArea(
                viewer: model.viewer,
                // Notices stay clear of a panel that has come in over the picture.
                coveredBottom: focus && bottomShown ? bottomHeight : 0,
                coveredTrailing: focus && inspectorShown ? InspectorView.width : 0)
                .padding(.top, focus ? 0 : Theme.Size.bar)
                .padding(.trailing, focus ? 0 : InspectorView.width)
                .padding(.bottom, focus ? 0 : bottomHeight)

            // In focus mode the top of the screen belongs to the menu bar.
            TopBar(viewer: model.viewer, leadingInset: barInset)
                .padding(.trailing, InspectorView.width)
                .frame(maxHeight: .infinity, alignment: .top)
                .edgePanel(shown: !focus, edge: .top, distance: Theme.Size.bar)

            VStack(spacing: 0) {
                if hasVideo {
                    TransportBar(player: model.player)
                }
                MediaStrip()
            }
            .onHover { over in
                if focus {
                    bottomReveal.pointer(overPanel: over)
                }
            }
            .padding(.trailing, inspectorShown ? InspectorView.width : 0)
            .animation(inspectorShown ? Theme.Motion.enter : Theme.Motion.exit, value: inspectorShown)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .edgePanel(shown: bottomShown, edge: .bottom, distance: bottomHeight)

            InspectorView()
                .hairline(.leading)
                .onHover { over in
                    if focus {
                        inspectorReveal.pointer(overPanel: over)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .edgePanel(shown: inspectorShown, edge: .trailing, distance: InspectorView.width)

            if focus {
                EdgeZone(edge: .trailing) { inspectorReveal.pointer(overEdge: $0) }
                EdgeZone(edge: .bottom) { bottomReveal.pointer(overEdge: $0) }
            }
        }
        // While a dialog is open, nothing behind it can be clicked or reached with Tab,
        // and nothing behind it changes its look.
        .allowsHitTesting(!model.isModalOpen)
        .environment(\.isBehindModal, model.isModalOpen)
        .onChange(of: model.isModalOpen, initial: true) { _, open in
            model.viewer.isBehindModal = open
        }
        .onChange(of: focus) { _, _ in
            inspectorReveal.reset()
            bottomReveal.reset()
        }
        .onChange(of: inspectorReveal.isShown) { _, shown in
            model.isInspectorRevealed = shown
        }
        .panelBackground()
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: Theme.Radius.surface, style: .continuous)
                    .strokeBorder(Theme.Palette.active, lineWidth: 2)
                    .padding(Theme.Space.x1)
                    .allowsHitTesting(false)
            }
        }
        .overlay(ModalLayer())
        .overlay(PopupLayer(center: PopupCenter.shared))
        .background(WindowChrome(barHeight: Theme.Size.bar, leadingInset: $barInset, onFullScreen: { [model] in
            model.setFullScreen($0)
        }, onArranged: { [model] in
            model.viewer.drawNow(windowWillBe: $0)
        }, onSettled: { [model] in
            model.viewer.endTransition()
        }))
        .ignoresSafeArea()
        .frame(minWidth: 940, minHeight: 600)
        .focusEffectDisabled()
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTarget) { providers in
            model.handleDrop(providers)
            return true
        }
    }
}

// MARK: - Focus mode

/// Whether a panel that waits off an edge of the screen is in view. It comes in when the
/// pointer reaches the edge and stays while the pointer is over it; a moment after the
/// pointer has left, it goes, unless something in it is still in use.
@MainActor
final class EdgeReveal: ObservableObject {
    @Published private(set) var isShown = false
    private var overEdge = false
    private var overPanel = false
    private var arriving: Task<Void, Never>?
    private var leaving: Task<Void, Never>?

    /// The pointer has to rest at the edge for a moment, so brushing past it does not
    /// bring the panel in, and a drag that runs into the edge is not a request for it.
    func pointer(overEdge: Bool) {
        self.overEdge = overEdge
        arriving?.cancel()
        arriving = nil
        guard overEdge, !isShown else {
            update()
            return
        }
        guard NSEvent.pressedMouseButtons == 0 else { return }
        arriving = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled, let self, self.overEdge else { return }
            self.update()
        }
    }

    func pointer(overPanel: Bool) {
        self.overPanel = overPanel
        update()
    }

    func reset() {
        arriving?.cancel()
        arriving = nil
        leaving?.cancel()
        leaving = nil
        overEdge = false
        overPanel = false
        if isShown {
            isShown = false
        }
    }

    private func update() {
        leaving?.cancel()
        leaving = nil
        if overEdge || overPanel {
            if !isShown {
                isShown = true
            }
            return
        }
        guard isShown else { return }
        leaving = Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled, let self else { return }
                if !self.isInUse {
                    self.isShown = false
                    return
                }
            }
        }
    }

    /// A drag that has wandered off the panel, a menu opened from it, a dialog, or
    /// keyboard focus on one of its controls: none of these should have it pulled away.
    private var isInUse: Bool {
        NSEvent.pressedMouseButtons != 0 || PopupCenter.shared.isMenuOpen
            || AppModel.shared.isModalOpen || KeyboardFocus.shared.isOnControl
    }
}

/// A thin strip along a screen edge that brings a panel in when the pointer reaches it.
/// In full screen the window's edge is the screen's, so the pointer cannot overshoot it.
private struct EdgeZone: View {
    let edge: Edge
    let onHover: (Bool) -> Void

    /// Deep enough to reach without pressing the pointer into the screen's edge, where
    /// the Dock or a second display may be waiting.
    private static let depth: CGFloat = 12

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .frame(width: edge == .trailing ? Self.depth : nil, height: edge == .bottom ? Self.depth : nil)
            .onHover(perform: onHover)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .trailing ? .trailing : .bottom)
    }
}

/// Slides a panel off its edge, fading as it goes, when it is not shown. Out of view, it
/// cannot be clicked or reached with Tab. With Reduce Motion on, it does not slide: it
/// stays where it belongs and only fades, in and out.
private struct EdgePanel: ViewModifier {
    let shown: Bool
    let edge: Edge
    let distance: CGFloat
    @Environment(\.isBehindModal) private var behindModal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let away = shown || reduceMotion ? 0 : distance
        let curve = shown ? Theme.Motion.enter : Theme.Motion.exit
        content
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
            .environment(\.isBehindModal, behindModal || !shown)
            .offset(
                x: edge == .trailing ? away : edge == .leading ? -away : 0,
                y: edge == .bottom ? away : edge == .top ? -away : 0)
            .animation(curve, value: shown)
            .opacity(shown ? 1 : 0)
            .animation(curve, value: shown)
    }
}

private extension View {
    func edgePanel(shown: Bool, edge: Edge, distance: CGFloat) -> some View {
        modifier(EdgePanel(shown: shown, edge: edge, distance: distance))
    }
}

// MARK: - Top bar

/// The app's own title bar: what is open, and the few actions that apply to it.
/// Empty stretches of it move the window.
private struct TopBar: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var viewer: ViewerController
    let leadingInset: CGFloat

    var body: some View {
        HStack(spacing: Theme.Space.x2) {
            title
            Spacer(minLength: Theme.Space.x3)
            // The actions always keep their full size; a long name gives way instead.
            actions
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
        .padding(.leading, leadingInset)
        // The Export button is as far from the bar's end as from its top and bottom.
        .padding(.trailing, Theme.Space.x2)
        .frame(height: Theme.Size.bar)
        .background(WindowDragArea())
        .hairline(.bottom)
    }

    /// The file's name, with the camera after it while there is room for both.
    @ViewBuilder private var title: some View {
        if let item = model.selectedItem {
            let name = Text(item.name)
                .font(Theme.Typography.title)
                .foregroundStyle(Theme.Palette.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let camera = item.camera {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Theme.Space.x2) {
                        name
                        Text(camera)
                            .font(Theme.Typography.body)
                            .foregroundStyle(Theme.Palette.textQuiet)
                            .lineLimit(1)
                    }
                    name
                }
            } else {
                name
            }
        } else {
            Text("EVS Color")
                .font(Theme.Typography.title)
                .foregroundStyle(Theme.Palette.textTertiary)
        }
    }

    private var actions: some View {
        let item = model.selectedItem
        return HStack(spacing: Theme.Space.x2) {
            // The readout keeps its width whatever the number, so the buttons stay put.
            Text(viewer.layout.hasImage ? "\(viewer.layout.zoomPercent)%" : "")
                .font(Theme.Typography.smallValue)
                .foregroundStyle(Theme.Palette.textQuiet)
                .frame(width: 44, alignment: .trailing)
            HStack(spacing: Theme.Space.x1) {
                // Each button takes the style itself, so each tracks its own focus.
                Button("Fit") {
                    viewer.zoomToFit()
                }
                .evsButtonStyle(EVSButtonStyle(kind: .quiet, size: .small))
                .evsTooltip("Fit the picture in the window  ⌘0")
                Button("100%") {
                    viewer.zoomToActualSize()
                }
                .evsButtonStyle(EVSButtonStyle(kind: .quiet, size: .small))
                .evsTooltip("One image pixel per screen pixel  ⌘1")
            }
            .disabled(!viewer.layout.hasImage)

            EVSIconButton(
                systemName: "circle.lefthalf.filled", label: "Show original", isOn: model.showOriginal,
                tooltip: "Show the file before grading  (hold \\)"
            ) {
                model.showOriginal.toggle()
            }
            .disabled(item == nil)

            MenuAnchor(alignTrailing: true, minWidth: 220, items: { presetItems }) { open, isOpen in
                Button(action: open) {
                    HStack(spacing: Theme.Space.x1) {
                        Text("Presets")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(item == nil ? Theme.Palette.textDisabled : Theme.Palette.textQuiet)
                    }
                }
                .evsButtonStyle(EVSButtonStyle(kind: .quiet, isOpen: isOpen))
            }
            .disabled(item == nil)

            Button("Export") {
                model.showExport = true
            }
            .evsButtonStyle(EVSButtonStyle(kind: .primary, pressScale: true))
            .disabled(item == nil || model.exportJob != nil)
            .evsTooltip("Export the selected file  ⌘E")
        }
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
    var coveredBottom: CGFloat = 0
    var coveredTrailing: CGFloat = 0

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
                    .frame(height: 24)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .overlay(Capsule().strokeBorder(Theme.Palette.ring, lineWidth: 1))
                    .padding(Theme.Space.x4)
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
            .padding(.bottom, coveredBottom)
            .padding(.trailing, coveredTrailing)
            .animation(Theme.Motion.exit, value: model.toast?.id)
            .animation(Theme.Motion.exit, value: model.exportJob != nil)
            .animation(Theme.Motion.enter, value: coveredBottom)
            .animation(Theme.Motion.enter, value: coveredTrailing)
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
            .evsButtonStyle(EVSButtonStyle(kind: .primary, size: .large, pressScale: true))
        }
        .padding(Theme.Space.x8)
    }
}

private struct ExportProgressNotice: View {
    @EnvironmentObject private var model: AppModel
    let job: ExportJob

    var body: some View {
        EVSProgressNotice(message: "Exporting \(job.name)", fraction: job.progress) {
            model.cancelExport()
        }
    }
}

private struct ToastNotice: View {
    @EnvironmentObject private var model: AppModel
    let toast: ToastMessage

    var body: some View {
        EVSToast(
            message: toast.text,
            actionTitle: toast.actionTitle,
            onAction: { model.performToastAction() },
            onDismiss: { model.dismissToast() })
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
            Text("Saves the current look. Input and lens settings stay with the footage and are not part of a preset.")
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.Palette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            EVSTextField(placeholder: "Name", text: $name, onSubmit: save)
            HStack(spacing: Theme.Space.x2) {
                Spacer()
                Button("Cancel") {
                    model.showPresetPrompt = false
                }
                .evsButtonStyle(EVSButtonStyle(kind: .secondary, size: .large, pressScale: true))
                .keyboardShortcut(.cancelAction)
                // The width is fixed so the button row does not move when the word changes.
                Button(replaces ? "Replace" : "Save", action: save)
                    .evsButtonStyle(EVSButtonStyle(kind: .primary, size: .large, pressScale: true, minWidth: 56))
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
                .evsButtonStyle(EVSButtonStyle(kind: .primary, size: .large, pressScale: true, minWidth: 56))
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}
