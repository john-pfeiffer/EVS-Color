import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Files opened from the Finder ("Open With", or dropped on the Dock icon).
    func application(_ application: NSApplication, open urls: [URL]) {
        AppModel.shared.addFiles(urls)
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.saveNow()
    }
}

/// The app's window, or the component gallery when launched with `-gallery <page>`.
private struct RootView: View {
    private let galleryPage = UserDefaults.standard.integer(forKey: "gallery")

    var body: some View {
        if galleryPage > 0 {
            GalleryView(page: galleryPage)
        } else {
            ContentView()
        }
    }
}

@main
struct EVSColorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var model = AppModel.shared

    var body: some Scene {
        Window("EVS Color", id: "main") {
            RootView()
                .environmentObject(model)
                .environmentObject(model.gradeChanges)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") {
                    model.openPanel()
                }
                .keyboardShortcut("o")
                Button("Import LUT…") {
                    _ = model.importLUTPanel()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                Divider()
                Button("Export…") {
                    model.showExport = true
                }
                .keyboardShortcut("e")
                .disabled(model.selectedItem == nil || model.exportJob != nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") {
                    model.undo()
                }
                .keyboardShortcut("z")
                .disabled(!model.canUndo)
                Button("Redo") {
                    model.redo()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedo)
            }
            CommandMenu("Grade") {
                Button("Copy Grade") {
                    model.copyGrade()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model.selectedItem == nil)
                // With several files selected in the strip, a paste goes onto all of them.
                let onto = model.alsoSelected.isEmpty ? "" : " onto \(model.selection.count) Files"
                Group {
                    Button("Paste All" + onto) {
                        model.paste(.all)
                    }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(model.selectedItem == nil || !model.hasClipboard)
                    Button("Paste Grade Only" + onto) {
                        model.paste(.grade)
                    }
                    .disabled(model.selectedItem == nil || !model.hasClipboard)
                    Button("Paste Effects Only" + onto) {
                        model.paste(.effects)
                    }
                    .disabled(model.selectedItem == nil || !model.hasClipboard)
                    Button("Paste Masks Only" + onto) {
                        model.paste(.masks)
                    }
                    .disabled(model.selectedItem == nil || !model.hasClipboard)
                }
                Button("Reset Grade") {
                    model.resetGrade()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.selectedItem == nil)
                Divider()
                Button("Select All Files") {
                    model.selectAll()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(model.items.count < 2)
                Divider()
                Button("Save as Preset…") {
                    model.showPresetPrompt = true
                }
                .disabled(model.selectedItem == nil)
                Menu("Apply Preset") {
                    ForEach(model.presets) { preset in
                        Button(preset.name) {
                            model.applyPreset(preset)
                        }
                    }
                }
                .disabled(model.selectedItem == nil || model.presets.isEmpty)
                Divider()
                Button(model.showOriginal ? "Show Graded" : "Show Original") {
                    model.showOriginal.toggle()
                }
                .keyboardShortcut("b")
                .disabled(model.selectedItem == nil)
            }
            CommandMenu("Playback") {
                Button("Play / Pause  (Space)") {
                    model.player.togglePlay()
                }
                Button("Next Frame  (→)") {
                    model.player.step(1)
                }
                Button("Previous Frame  (←)") {
                    model.player.step(-1)
                }
                Button("Go to Start") {
                    model.player.seek(to: 0)
                }
                Divider()
                Button("Start Speed Ramp Here  (I)") {
                    model.setSpeedMarker(.start)
                }
                .disabled(!model.player.isLoaded)
                Button("End Speed Ramp Here  (O)") {
                    model.setSpeedMarker(.end)
                }
                .disabled(!model.player.isLoaded)
            }
            CommandGroup(after: .toolbar) {
                Button("Zoom to Fit") {
                    model.viewer.zoomToFit()
                }
                .keyboardShortcut("0")
                Button("Actual Size") {
                    model.viewer.zoomToActualSize()
                }
                .keyboardShortcut("1")
                Button("Zoom In") {
                    model.viewer.zoom(by: 1.25)
                }
                .keyboardShortcut("=")
                Button("Zoom Out") {
                    model.viewer.zoom(by: 0.8)
                }
                .keyboardShortcut("-")
                Divider()
                // Full screen with only the picture. In full screen, this hides the
                // panels or brings them back.
                Toggle("Focus Mode", isOn: Binding(
                    get: { model.isFocusMode },
                    set: { _ in model.toggleFocusMode() }))
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                Divider()
            }
        }
    }
}
