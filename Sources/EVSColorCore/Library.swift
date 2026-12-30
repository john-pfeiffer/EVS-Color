import Foundation

/// Files the app keeps between launches: grades, presets and the LUT library. On a Mac
/// under ~/Library/Application Support/EVS Color.
public final class Library {
    public let root: URL
    public let lutFolder: URL

    /// The library in the place the system gives an application for its files.
    public convenience init() {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        self.init(root: base.appendingPathComponent("EVS Color", isDirectory: true))
    }

    public init(root: URL) {
        self.root = root
        lutFolder = root.appendingPathComponent("LUTs", isDirectory: true)
        try? FileManager.default.createDirectory(at: lutFolder, withIntermediateDirectories: true)
    }

    // MARK: JSON documents

    public func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    public func save<T: Encodable>(_ value: T, to name: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: root.appendingPathComponent(name), options: .atomic)
    }

    // MARK: LUT library

    public func lutNames() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: lutFolder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "cube" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public func lutURL(_ name: String) -> URL {
        lutFolder.appendingPathComponent(name + ".cube")
    }

    /// Checks that the file is a LUT the app can use, then copies it into the library.
    /// Returns the name it is listed under.
    @discardableResult
    public func importLUT(from url: URL) throws -> String {
        let name = url.deletingPathExtension().lastPathComponent
        let data = try Data(contentsOf: url)
        _ = try CubeLUT.parse(data, fallbackTitle: name)
        try data.write(to: lutURL(name), options: .atomic)
        return name
    }

    public func loadLUT(_ name: String) throws -> CubeLUT {
        try CubeLUT.parse(try Data(contentsOf: lutURL(name)), fallbackTitle: name)
    }

    public func removeLUT(_ name: String) {
        try? FileManager.default.removeItem(at: lutURL(name))
    }

    /// Puts looks that come with the app in the LUT library, each of them once: a look
    /// that was deleted afterwards stays deleted, and a LUT of the same name is left alone.
    public func addOnce(_ names: [String], cube: (String) -> CubeLUT?) {
        var added = Set(load([String].self, from: "added-looks.json") ?? [])
        let missing = names.filter { !added.contains($0) }
        guard !missing.isEmpty else { return }
        for name in missing {
            if !FileManager.default.fileExists(atPath: lutURL(name).path), let lut = cube(name) {
                try? Data(lut.cubeFileText().utf8).write(to: lutURL(name), options: .atomic)
            }
            added.insert(name)
        }
        save(added.sorted(), to: "added-looks.json")
    }
}
