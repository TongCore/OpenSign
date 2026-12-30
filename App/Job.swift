import Foundation
import ZIPFoundation

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Job {
    static let fm = FileManager.default
    static let base = fm.temporaryDirectory.appendingPathComponent("OpenSign")
    static let library = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    var folder = base.appendingPathComponent(UUID().uuidString)
    var app: URL?
    var name = ""
    var identifier = ""
    var output = ""
    var compress = true
    var version = ""
    var target = ""
    var detail = ""
    var expiration = Date.distantPast
    var hasKey = false
    var key: URL { folder.appendingPathComponent("identity.p12") }
    var profile: URL { folder.appendingPathComponent("embedded.mobileprovision") }
    var payload: URL { folder.appendingPathComponent("Payload") }

    func plist(_ url: URL) throws -> [String: Any] {
        guard let dict = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        else { throw Failure("无法读取属性列表") }
        return dict
    }

    mutating func load(_ source: URL, kind: String) throws {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let fm = Self.fm
        try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.complete])
        if kind == "p12" {
            try fm.copyItem(at: source, to: key)
            hasKey = true
            return
        }
        if kind == "mobileprovision" {
            try fm.copyItem(at: source, to: profile)
            let xml = folder.appendingPathComponent("profile.plist")
            guard readProfile(profile.path, xml.path) == 1 else { throw Failure("描述文件格式错误") }
            let p = try plist(xml)
            guard let e = p["Entitlements"] as? [String: Any],
                  let id = e["application-identifier"] as? String,
                  let date = p["ExpirationDate"] as? Date, date > Date()
            else { throw Failure("描述文件无效或已过期") }
            target = String(id.split(separator: ".").dropFirst().joined(separator: "."))
            guard !target.isEmpty else { throw Failure("描述文件缺少应用标识") }
            expiration = date
            detail = [p["Name"] as? String ?? "描述文件", id, date.formatted(date: .numeric, time: .omitted) + " 到期"].joined(separator: "\n")
            return
        }
        let zip = try Archive(url: source, accessMode: .read)
        var remaining: UInt64 = 4_294_967_296
        for (index, entry) in zip.enumerated() {
            let path = entry.path
            guard index < 80000 else { throw Failure("文件数量超限") }
            guard path.hasPrefix("Payload/") else { continue }
            guard !path.split(separator: "/").contains(".."), !path.split(separator: "/").contains("."),
                  !path.contains("//"), !path.contains("\0"),
                  !path.contains("\\"), entry.type != .symlink, entry.uncompressedSize <= remaining
            else { throw Failure("不支持此路径、符号链接或超过 4 GiB 的应用") }
            remaining -= entry.uncompressedSize
            let dest = folder.appendingPathComponent(path)
            guard dest.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/")
            else { throw Failure("不支持此路径") }
            if entry.type == .directory { continue }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !fm.fileExists(atPath: dest.path) else { throw Failure("压缩包有重复文件") }
            // Count actual bytes: a crafted archive must not bypass the total
            // limit by declaring a smaller uncompressed size than it streams.
            guard fm.createFile(atPath: dest.path, contents: nil) else { throw Failure("无法写入临时文件") }
            let handle = try FileHandle(forWritingTo: dest)
            var written: UInt64 = 0
            do {
                let crc = try zip.extract(entry) { chunk in
                    written += UInt64(chunk.count)
                    guard written <= entry.uncompressedSize else { throw Failure("压缩包条目大小与声明不符") }
                    try handle.write(contentsOf: chunk)
                }
                try handle.close()
                guard crc == entry.checksum, written == entry.uncompressedSize
                else { throw Failure("压缩包校验失败") }
            } catch {
                try? handle.close()
                throw error
            }
            if ["appex","app"].contains(dest.deletingLastPathComponent().pathExtension),
               dest.lastPathComponent == "Info.plist", path.split(separator: "/").count > 3 {
                throw Failure("暂不支持需要独立描述文件的扩展或嵌套应用")
            }
        }
        let apps = try fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
        guard apps.count == 1, let root = apps.first else { throw Failure("需要一个 Payload/*.app") }
        let info = try plist(root.appendingPathComponent("Info.plist"))
        guard let id = info["CFBundleIdentifier"] as? String,
              let exe = info["CFBundleExecutable"] as? String, !exe.contains("/"), !exe.isEmpty,
              ![".",".."].contains(exe) else { throw Failure("应用信息不完整") }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent(exe).path)
        app = root
        identifier = id
        name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? exe
        version = info["CFBundleShortVersionString"] as? String ?? "—"
    }

    var validIdentifier: Bool {
        identifier.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\z"#, options: .regularExpression) != nil
    }

    var matchesProfile: Bool {
        guard validIdentifier else { return false }
        return InstallPolicy.covers(target, id: identifier)
    }

    func sign(_ password: String, allowIDMismatch: Bool = false) throws -> URL {
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              output.utf8.count <= 190, !output.hasPrefix("."),
              output.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)) == nil
        else { throw Failure("请输入有效的输出文件名，不能包含路径分隔符") }
        guard let root = app, hasKey, expiration > Date(), validIdentifier, !target.isEmpty,
              matchesProfile || allowIDMismatch
        else { throw Failure("请检查 Bundle ID、证书和描述文件有效期") }
        let info = root.appendingPathComponent("Info.plist")
        var p = try plist(info)
        p["CFBundleDisplayName"] = name
        p["CFBundleIdentifier"] = identifier
        try PropertyListSerialization.data(fromPropertyList: p, format: .xml, options: 0).write(to: info, options: .atomic)
        let result = signPackage(root.path, key.path, profile.path, password)
        guard result == 0 else {
            throw Failure(result == 1 ? "请检查密码、证书有效期及描述文件中的证书列表" : "签名失败，请检查应用是否已加密或损坏")
        }
        let tmp = folder.appendingPathComponent(UUID().uuidString + ".ipa")
        try Self.fm.zipItem(at: payload, to: tmp, compressionMethod: compress ? .deflate : .none)
        let stem = output.trimmingCharacters(in: .whitespacesAndNewlines)
        var out = Self.library.appendingPathComponent(stem + ".ipa")
        if Self.fm.fileExists(atPath: out.path) {
            out = Self.library.appendingPathComponent(stem + "-" + String(UUID().uuidString.prefix(8)) + ".ipa")
        }
        try Self.fm.moveItem(at: tmp, to: out)
        return out
    }
}
