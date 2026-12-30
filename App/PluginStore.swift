import Foundation

/// Project attachments live outside the signing workspace and are never loaded as code.
struct PluginStore {
    let project: URL
    private var folder: URL { project.appendingPathComponent("Plugins", isDirectory: true) }
    private let fm = FileManager.default

    enum Problem: LocalizedError {
        case invalid, duplicate, missing, empty, incomplete
        var errorDescription: String? {
            switch self {
            case .empty: return "文件为空，请先在系统「文件」中下载完整文件。"
            case .incomplete: return "文件读取不完整，请下载到「我的 iPhone」后重试。"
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
        let attributes = try fm.attributesOfItem(atPath: source.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw Problem.invalid }
        guard fm.fileExists(atPath: project.path) else { throw Problem.missing }
        if !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let destination = folder.appendingPathComponent(name)
        guard !fm.fileExists(atPath: destination.path) else { throw Problem.duplicate }
        let temp = folder.appendingPathComponent("." + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        // Stream bytes into a fresh file, without inheriting provider flags or executable permissions.
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: temp)
        var count: UInt64 = 0
        do {
            while let bytes = try input.read(upToCount: 512 * 1024), !bytes.isEmpty {
                try output.write(contentsOf: bytes)
                count += UInt64(bytes.count)
            }
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
        guard count > 0 else { throw Problem.empty }
        if let size = attributes[.size] as? NSNumber, size.uint64Value > 0, size.uint64Value != count {
            throw Problem.incomplete
        }
        try fm.moveItem(at: temp, to: destination)
    }

    func remove(_ file: URL) throws {
        guard try files().contains(file) else { throw Problem.invalid }
        try fm.removeItem(at: file)
    }
}
