import EVSColorCore
import Foundation

/// Files the app keeps between launches, under ~/Library/Application Support/EVS Color.
final class Library {
    let root: URL
    let lutFolder: URL

    init() {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        root = base.appendingPathComponent("EVS Color", isDirectory: true)
        lutFolder = root.appendingPathComponent("LUTs", isDirectory: true)
        try? FileManager.default.createDirectory(at: lutFolder, withIntermediateDirectories: true)
    }

    // MARK: JSON documents

    func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func save<T: Encodable>(_ value: T, to name: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: root.appendingPathComponent(name), options: .atomic)
    }

    // MARK: LUT library

    func lutNames() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: lutFolder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "cube" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func lutURL(_ name: String) -> URL {
        lutFolder.appendingPathComponent(name + ".cube")
    }

    /// Checks that the file is a LUT the app can use, then copies it into the library.
    /// Returns the name it is listed under.
    func importLUT(from url: URL) throws -> String {
        let name = url.deletingPathExtension().lastPathComponent
        let data = try Data(contentsOf: url)
        _ = try CubeLUT.parse(data, fallbackTitle: name)
        try data.write(to: lutURL(name), options: .atomic)
        return name
    }

    func loadLUT(_ name: String) throws -> CubeLUT {
        try CubeLUT.parse(try Data(contentsOf: lutURL(name)), fallbackTitle: name)
    }

    func removeLUT(_ name: String) {
        try? FileManager.default.removeItem(at: lutURL(name))
    }
}
