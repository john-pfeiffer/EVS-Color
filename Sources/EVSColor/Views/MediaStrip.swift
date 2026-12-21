import AppKit
import SwiftUI

/// The open files, as thumbnails along the bottom of the window.
struct MediaStrip: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(spacing: 8) {
                ForEach(model.items) { item in
                    MediaCell(item: item, isSelected: item.id == model.selectedID)
                        .onTapGesture { model.select(item.id) }
                        .contextMenu {
                            Button("Show in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([item.url])
                            }
                            Button("Remove from List") {
                                model.remove(item.id)
                            }
                        }
                }
                Button {
                    model.openPanel()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "plus").font(.title3)
                        Text("Add").font(.caption)
                    }
                    .frame(width: 72, height: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .help("Open photos, videos or LUTs (⌘O)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .frame(height: 98)
    }
}

private struct MediaCell: View {
    let item: MediaItem
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 3) {
            ZStack(alignment: .bottomTrailing) {
                if let thumbnail = item.thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 96, height: 54)
                        .clipped()
                } else {
                    Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 96, height: 54)
                }
                if item.kind == .video {
                    Image(systemName: "video.fill")
                        .font(.system(size: 9))
                        .padding(3)
                        .background(Color.black.opacity(0.55))
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .padding(3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2))
            Text(item.name)
                .font(.caption2)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 96)
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
        .contentShape(Rectangle())
        .help(item.camera.map { "\(item.name) — \($0)" } ?? item.name)
    }
}
