import EVSColorCore
import SwiftUI

/// Play, frame step and scrub for the selected clip.
struct TransportBar: View {
    @ObservedObject var player: PlayerController

    var body: some View {
        HStack(spacing: Theme.Space.x2) {
            HStack(spacing: Theme.Space.x1) {
                EVSIconButton(
                    systemName: "backward.frame.fill", label: "Previous frame", glyphSize: 12,
                    tooltip: "Previous frame  ←"
                ) {
                    player.step(-1)
                }
                // Play and pause share one button and one size, so nothing moves when
                // the glyph changes. The triangle sits a point to the right of centre,
                // where it looks centred.
                EVSIconButton(
                    systemName: player.isPlaying ? "pause.fill" : "play.fill",
                    label: player.isPlaying ? "Pause" : "Play",
                    glyphSize: 14,
                    glyphOffset: CGSize(width: player.isPlaying ? 0 : 1, height: 0),
                    tooltip: "Play or pause  Space"
                ) {
                    player.togglePlay()
                }
                EVSIconButton(
                    systemName: "forward.frame.fill", label: "Next frame", glyphSize: 12,
                    tooltip: "Next frame  →"
                ) {
                    player.step(1)
                }
            }

            // Fixed-width digits in a fixed-width box: the scrubber never changes length
            // while the time runs.
            Text(player.timecode(player.currentTime))
                .font(Theme.Typography.value)
                .foregroundStyle(player.isLoaded ? Theme.Palette.textPrimary : Theme.Palette.textDisabled)
                .frame(width: 64, alignment: .trailing)

            EVSSlider(
                value: Binding(get: { player.currentTime }, set: { player.seek(to: $0) }),
                range: 0...max(player.duration, 0.01),
                accessibilityLabel: "Position",
                onEditingChanged: { editing in
                    if editing {
                        player.beginScrub()
                    } else {
                        player.endScrub()
                    }
                })
                .overlay(SpeedMarkers(player: player))

            // The length only changes with the clip, so it takes the room it needs and
            // ends exactly at the bar's inset.
            Text(player.timecode(player.duration))
                .font(Theme.Typography.value)
                .foregroundStyle(player.isLoaded ? Theme.Palette.textQuiet : Theme.Palette.textDisabled)
                .lineLimit(1)
                .fixedSize()
        }
        // The buttons, which have a fill when hovered, sit eight points from the bar's
        // edges on every side; the timecode, which is text, sits sixteen from the end.
        .padding(.leading, Theme.Space.x2)
        .padding(.trailing, Theme.Space.x4)
        .frame(height: Theme.Size.bar)
        .panelBackground()
        .hairline(.top)
        .disabled(!player.isLoaded)
    }
}

/// The stretch of the clip that changes speed, shown above the scrubber's track as a
/// bracket: a line over the stretch and a marker at each end, which can be dragged.
private struct SpeedMarkers: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var gradeChanges: GradeChanges
    @ObservedObject var player: PlayerController

    /// The scrubber's handle is this far in from either end of the track at its limits.
    private static let inset: CGFloat = 6

    var body: some View {
        let speed = model.grade.speed
        if speed.enabled, speed.end > speed.start, player.isLoaded, player.duration > 0 {
            GeometryReader { proxy in
                let usable = max(proxy.size.width - Self.inset * 2, 1)
                let from = Self.inset + usable * part(speed.start)
                let to = Self.inset + usable * part(speed.end)
                ZStack(alignment: .topLeading) {
                    Capsule()
                        .fill(speed.isOn ? Theme.Palette.textQuiet : Theme.Palette.textDisabled)
                        .frame(width: max(to - from, 2), height: 2)
                        .offset(x: from, y: -9)
                        .allowsHitTesting(false)
                    SpeedMarkerHandle(marker: .start, x: from, usable: usable, player: player)
                    SpeedMarkerHandle(marker: .end, x: to, usable: usable, player: player)
                }
                .coordinateSpace(.named(SpeedMarkerHandle.space))
            }
        }
    }
}

extension SpeedMarkers {
    /// How far along the clip a moment is, 0…1.
    private func part(_ time: Double) -> CGFloat {
        CGFloat(min(max(time / player.duration, 0), 1))
    }
}

/// One end of the stretch. Dragging it shows the frame it is on.
private struct SpeedMarkerHandle: View {
    @EnvironmentObject private var model: AppModel
    let marker: SpeedMarker
    let x: CGFloat
    let usable: CGFloat
    let player: PlayerController
    @State private var hovering = false
    @State private var dragging = false

    static let space = "speed markers"
    /// Larger than the mark, and clear of the scrubber's handle below it.
    private static let target = CGSize(width: 14, height: 14)

    var body: some View {
        let lit = hovering || dragging
        RoundedRectangle(cornerRadius: 1, style: .continuous)
            .fill(lit ? Theme.Palette.active : Theme.Palette.textSecondary)
            .frame(width: lit ? 3 : 2, height: 9)
            .frame(width: Self.target.width, height: Self.target.height)
            .contentShape(Rectangle())
            .offset(x: x - Self.target.width / 2, y: -Self.target.height / 2 - 4)
            .onHover { hovering = $0 }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                .onChanged { gesture in
                    if !dragging {
                        dragging = true
                        model.beginInteraction()
                        player.beginScrub()
                    }
                    let along = Double((gesture.location.x - 6) / usable)
                    let time = along * player.duration
                    model.setSpeedMarker(marker, to: time, dragging: true)
                    // The frame the marker is on, to place it by.
                    let speed = model.grade.speed
                    player.seek(to: marker == .start ? speed.start : speed.end)
                }
                .onEnded { _ in
                    dragging = false
                    model.endInteraction()
                    player.endScrub()
                })
            .evsTooltip(marker == .start ? "Where the change of speed starts" : "Where the change of speed ends")
            .accessibilityElement()
            .accessibilityLabel(marker == .start ? "Start of the speed ramp" : "End of the speed ramp")
            .accessibilityValue(player.timecode(marker == .start ? model.grade.speed.start : model.grade.speed.end))
    }
}
