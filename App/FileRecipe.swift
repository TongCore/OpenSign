import Foundation
#if os(iOS)
import ChecksumKit
#endif

struct FileRecipe: Codable, Identifiable, Sendable {
    enum Step: String, Codable, Sendable {
        case name, type, size, sha256
        var label: String {
            switch self {
            case .name: return "文件名"
            case .type: return "扩展名"
            case .size: return "字节数"
            case .sha256: return "SHA-256"
            }
        }
    }
    let version: Int
    let name: String
    let steps: [Step]
    let expectedSHA256: String?
    var id: String { name }
    static let sample = FileRecipe(version: 1, name: "快速查看", steps: [.name, .size], expectedSHA256: nil)

    enum Issue: LocalizedError {
        case format, steps, digest, duplicate, limit
        var errorDescription: String? {
            switch self {
            case .format: return "请选择不超过 16 KiB 的 OpenSign v1 JSON 插件，名称限 1 至 40 字。"
            case .steps: return "仅支持 name、type、size、sha256，每项最多一次。"
            case .digest: return "预期摘要需要 64 位十六进制字符，并包含 sha256 步骤。"
            case .duplicate: return "已有同名插件，请先改名或移除旧插件。"
            case .limit: return "最多保存 32 个自定义插件。"
            }
        }
    }

    static func read(_ file: URL) throws -> FileRecipe {
        guard file.pathExtension.lowercased() == "json" else { throw Issue.format }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 16385) ?? Data()
        guard data.count <= 16384,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: ["name","version","steps","expectedSHA256"]),
              let name = object["name"] as? String, (1...40).contains(name.count),
              name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { throw Issue.format }
        guard let recipe = try? JSONDecoder().decode(Self.self, from: data),
              !recipe.steps.isEmpty, Set(recipe.steps).count == recipe.steps.count else { throw Issue.steps }
        guard recipe.version == 1 else { throw Issue.format }
        if let digest = recipe.expectedSHA256 {
            guard recipe.steps.contains(.sha256), digest.count == 64,
                  digest.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw Issue.digest }
        }
        return recipe
    }

    func run(_ file: URL, progress: @Sendable (Double) -> Void) throws -> String {
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
        var lines = [String]()
        for step in steps {
            try Task.checkCancellation()
            let value: String
            switch step {
            case .name: value = file.lastPathComponent
            case .type: value = file.pathExtension.isEmpty ? "无" : file.pathExtension
            case .size: value = size.stringValue
            case .sha256:
                let tool = ChecksumPlugin()
                let hash = try tool.calculate(file, progress: progress)
                if let expected = expectedSHA256 {
                    value = hash + (tool.matches(expected, digest: hash) ? "\n与插件给定的摘要一致" : "\n警告：与插件给定的摘要不一致")
                } else { value = hash }
            }
            lines.append(step.label + "\n" + value)
        }
        return lines.joined(separator: "\n\n")
    }
}

struct RecipeCatalog {
    var custom: [FileRecipe] = []
    var disabled: Set<String> = []
    var all: [FileRecipe] { [.sample] + custom }
    var active: [FileRecipe] { all.filter { !disabled.contains($0.id) } }

    mutating func install(_ item: FileRecipe) throws {
        guard custom.count < 32 else { throw FileRecipe.Issue.limit }
        guard !all.contains(where: { $0.name.localizedCaseInsensitiveCompare(item.name) == .orderedSame }) else {
            throw FileRecipe.Issue.duplicate
        }
        custom.append(item)
    }

    mutating func remove(_ id: String) {
        custom.removeAll { $0.id == id }
        disabled.remove(id)
    }
}
