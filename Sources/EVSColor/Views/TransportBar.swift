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
        .background(Theme.Palette.background)
        .hairline(.top)
        .disabled(!player.isLoaded)
    }
}
