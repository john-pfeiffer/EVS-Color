import AppKit
import SwiftUI

/// The open files, as thumbnails along the bottom of the window.
struct MediaStrip: View {
    @EnvironmentObject private var model: AppModel

    static let thumbnail = CGSize(width: 96, height: 54)
    /// The gap between a picture and its selection ring. The picture's radius plus
    /// this is the ring's radius.
    static let ringGap = Theme.Space.x1
    static let height: CGFloat = 100

    var body: some View {
        EVSScrollArea(axis: .horizontal) {
            HStack(alignment: .top, spacing: Theme.Space.x1) {
                ForEach(model.items) { item in
                    MediaCell(
                        item: item, isSelected: item.id == model.selectedID,
                        isAlsoSelected: model.alsoSelected.contains(item.id))
                }
                Button {
                    model.openPanel()
                } label: {
                    VStack(spacing: Theme.Space.x1) {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .medium))
                        Text("Add")
                            .font(Theme.Typography.small)
                    }
                }
                .evsButtonStyle(AddTileStyle())
                .padding(MediaStrip.ringGap)
                .evsTooltip("Open photos, videos or LUTs  ⌘O")
            }
            // With the ring's gap, the first picture is sixteen points from the left
            // and from the top of the strip.
            .padding(.horizontal, Theme.Space.x3)
            .padding(.top, Theme.Space.x3)
            .padding(.bottom, Theme.Space.x2)
        }
        .frame(height: Self.height)
        .panelBackground()
        .hairline(.top)
    }
}

/// The "Add" tile at the end of the strip.
private struct AddTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AddTileBody(configuration: configuration)
    }
}

private struct AddTileBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.buttonHasKeyboardFocus) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)
        configuration.label
            .foregroundStyle(hovering ? Theme.Palette.textPrimary : Theme.Palette.textTertiary)
            .frame(width: MediaStrip.thumbnail.width, height: MediaStrip.thumbnail.height)
            .background(shape.fill(configuration.isPressed ? Theme.Palette.surfaceBright : hovering ? Theme.Palette.surfaceRaised : Theme.Palette.surface))
            .overlay {
                if isFocused {
                    FocusRing(shape: shape)
                }
            }
            .contentShape(shape)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(Theme.Motion.quick, value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

private struct MediaCell: View {
    @EnvironmentObject private var model: AppModel
    let item: MediaItem
    /// The file on show.
    let isSelected: Bool
    /// Picked along with it, with ⌘ or ⇧.
    let isAlsoSelected: Bool
    @Environment(\.isBehindModal) private var behindModal
    @State private var hovering = false
    /// When the press that has been acted on began.
    @State private var handledPress: TimeInterval?
    @FocusState private var cellFocused: Bool
    @State private var removeFocused = false

    var body: some View {
        let size = MediaStrip.thumbnail
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.inner, style: .continuous)
        let ring = RoundedRectangle(cornerRadius: Theme.Radius.inner + MediaStrip.ringGap, style: .continuous)
        let removeFocus = $removeFocused
        VStack(spacing: Theme.Space.x1) {
            ZStack {
                if let thumbnail = item.thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size.width, height: size.height)
                        .clipped()
                } else {
                    Theme.Palette.surface
                        .frame(width: size.width, height: size.height)
                }
            }
            .clipShape(shape)
            // A faint inner line keeps a dark picture from melting into the panel.
            .overlay(shape.strokeBorder(Color.white.opacity(hovering && !isSelected ? 0.25 : 0.10), lineWidth: 1))
            .overlay(alignment: .bottomLeading) {
                if item.kind == .video {
                    Image(systemName: "play.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Color.black.opacity(0.6)))
                        .padding(Theme.Space.x1)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topTrailing) {
                Button {
                    model.remove(item.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color.white)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Color.black.opacity(0.65)))
                        // The target is larger than the mark, which sits four points
                        // in from the picture's corner like the play badge opposite.
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .evsButtonStyle(EVSBareButtonStyle(ring: Circle(), ringSize: CGSize(width: 16, height: 16)))
                // Shown for the pointer and for the keyboard alike.
                .opacity(hovering || cellFocused || removeFocused ? 1 : 0)
                .accessibilityLabel("Remove \(item.name) from the list")
            }
            .padding(MediaStrip.ringGap)
            // The selection ring follows the picture's corners at a constant distance.
            // A fainter one for files that are selected along with the one on show.
            .overlay(ring.strokeBorder(
                isSelected ? Theme.Palette.active : isAlsoSelected ? Theme.Palette.active.opacity(0.45) : Color.clear,
                lineWidth: 2))
            .overlay(FocusRingWhenFocused(shape: ring))
            Text(item.name)
                .font(Theme.Typography.small)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: size.width)
                .foregroundStyle(isSelected ? Theme.Palette.textPrimary : isAlsoSelected ? Theme.Palette.textSecondary : Theme.Palette.textTertiary)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // Chosen as the mouse button goes down, the way a selection is in Finder or
        // Photos. The remove button inside keeps its own click.
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in
            // Once for each press, and not again as the pointer moves with the button
            // held: with ⌘ down, a second time would take the file out again.
            let event = NSApp.currentEvent
            if let event, event.type == .leftMouseDown {
                guard event.timestamp != handledPress else { return }
                handledPress = event.timestamp
            } else if event?.type == .leftMouseDragged || event?.type == .leftMouseUp {
                return
            }
            model.click(item.id, modifiers: event?.modifierFlags ?? NSEvent.modifierFlags)
        })
        .onPreferenceChange(ButtonFocusWithin.self) { removeFocus.wrappedValue = $0 }
        .focusable(!behindModal, interactions: .activate)
        .focused($cellFocused)
        .onKeyPress(keys: [.space, .return]) { _ in
            model.click(item.id)
            return .handled
        }
        .tracksKeyboardFocus(cellFocused)
        .contextMenu {
            // Onto this file, or onto the whole selection when it is part of one.
            let count = model.pasteTargets(for: item.id).count
            let onto = count > 1 ? " onto \(count) Files" : ""
            Button("Copy Grade") {
                model.copyGrade(of: item.id)
            }
            Button("Paste All" + onto) {
                model.paste(.all, onto: item.id)
            }
            .disabled(!model.hasClipboard)
            Button("Paste Grade Only" + onto) {
                model.paste(.grade, onto: item.id)
            }
            .disabled(!model.hasClipboard)
            Button("Paste Effects Only" + onto) {
                model.paste(.effects, onto: item.id)
            }
            .disabled(!model.hasClipboard)
            Button("Paste Masks Only" + onto) {
                model.paste(.masks, onto: item.id)
            }
            .disabled(!model.hasClipboard)
            Divider()
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
            Button("Remove from List") {
                model.remove(item.id)
            }
        }
        .evsTooltip(item.camera.map { "\(item.name) · \($0)" } ?? item.name)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(isSelected || isAlsoSelected ? [.isButton, .isSelected] : .isButton)
    }
}
