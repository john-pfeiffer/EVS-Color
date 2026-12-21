import SwiftUI

/// Play, frame step and scrub for the selected clip.
struct TransportBar: View {
    @ObservedObject var player: PlayerController

    var body: some View {
        HStack(spacing: 10) {
            Button {
                player.step(-1)
            } label: {
                Image(systemName: "backward.frame.fill")
            }
            .help("Previous frame (←)")

            Button {
                player.togglePlay()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 18)
            }
            .help("Play or pause (Space)")

            Button {
                player.step(1)
            } label: {
                Image(systemName: "forward.frame.fill")
            }
            .help("Next frame (→)")

            Text(player.timecode(player.currentTime))
                .font(.caption.monospacedDigit())

            Slider(
                value: Binding(get: { player.currentTime }, set: { player.seek(to: $0) }),
                in: 0...max(player.duration, 0.01)
            ) { editing in
                if editing {
                    player.beginScrub()
                } else {
                    player.endScrub()
                }
            }
            .controlSize(.small)

            Text(player.timecode(player.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .disabled(!player.isLoaded)
    }
}
