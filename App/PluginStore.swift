import Foundation

/// Project attachments live outside the signing workspace and are never loaded as code.
struct PluginStore {
    let project: URL
    private var folder: URL { project.appendingPathComponent("Plugins", isDirectory: true) }
    private let fm = FileManager.default

    enum Problem: LocalizedError {
        case invalid, duplicate, missing
        var errorDescription: String? {
            switch self {
            case .invalid: return "请选择非空的 .dylib 文件"
            case .duplicate: return "目标位置已有同名插件，请先移除或重命名文件"
            case .missing: return "项目已不存在"
            }
        }
    }

    func files() throws -> [URL] {
        guard fm.fileExists(atPath: folder.path) else { return [] }
        return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            .filter { $0.pathExtension.lowercased() == "dylib" && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func add(_ source: URL) throws {
        let name = source.lastPathComponent
        guard source.isFileURL, source.pathExtension.lowercased() == "dylib", !name.hasPrefix("."),
              !name.contains("/"), !name.contains("\\") else { throw Problem.invalid }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0 else { throw Problem.invalid }
        guard fm.fileExists(atPath: project.path) else { throw Problem.missing }
        if !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let destination = folder.appendingPathComponent(name)
        guard !fm.fileExists(atPath: destination.path) else { throw Problem.duplicate }
        let temp = folder.appendingPathComponent("." + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        try fm.copyItem(at: source, to: temp)
        try fm.moveItem(at: temp, to: destination)
    }

    func remove(_ file: URL) throws {
        guard try files().contains(file) else { throw Problem.invalid }
        try fm.removeItem(at: file)
    }
}
