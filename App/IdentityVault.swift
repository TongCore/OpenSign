import Foundation
import CryptoKit
import Security

/// Device-local identities. Keep large provisioning profiles outside Keychain.
struct IdentityVault: Codable {
    let p12: Data
    let profile: Data
    let password: String

    static let file = Project.base.deletingLastPathComponent().appendingPathComponent("DefaultIdentity.sealed")
    let label: String?
    static var preferred: String? {
        get { UserDefaults.standard.string(forKey: "preferredIdentity") ?? (Job.fm.fileExists(atPath: file.path) ? "legacy" : nil) }
        set { UserDefaults.standard.set(newValue, forKey: "preferredIdentity") }
    }
    static func location(_ id: String) throws -> URL {
        if id == "legacy" { return file }
        guard UUID(uuidString: id) != nil else { throw Failure("身份编号无效") }
        return file.deletingLastPathComponent().appendingPathComponent(id + ".sealed")
    }
    static var ids: [String] {
        let names = (try? Job.fm.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)) ?? []
        return names.compactMap { name -> String? in
            if name == file.lastPathComponent { return "legacy" }
            guard name.hasSuffix(".sealed") else { return nil }
            return UUID(uuidString: String(name.dropLast(7)))?.uuidString
        }.sorted()
    }
    static func title(_ id: String) -> String {
        let name = (try? read(id).label) ?? (id == "legacy" ? "旧版身份" : "无法读取")
        return name + " · " + id.prefix(6)
    }
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "OpenSign.IdentityVault.v1",
         kSecAttrAccount as String: "default"]
    }

    private static func key(create: Bool) throws -> SymmetricKey {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        guard create, status == errSecItemNotFound else {
            throw Failure("无法读取本机钥匙串，请解锁设备或重新保存签名身份")
        }
        let key = SymmetricKey(size: .bits256)
        var item = query
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw Failure("本机钥匙串写入失败，签名身份没有保存")
        }
        return key
    }

    static func save(_ job: Job, password: String) throws -> String {
        let identity = try IdentityVault(p12: Data(contentsOf: job.key), profile: Data(contentsOf: job.profile), password: password, label: job.detail.replacingOccurrences(of: "\n", with: " · "))
        let bytes = try JSONEncoder().encode(identity)
        guard let sealed = try AES.GCM.seal(bytes, using: key(create: true)).combined else {
            throw Failure("无法加密签名身份")
        }
        let id = UUID().uuidString
        var destination = try location(id)
        try sealed.write(to: destination, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do { try destination.setResourceValues(values) }
        catch { try? Job.fm.removeItem(at: destination); throw error }
        preferred = id
        return id
    }

    static func read(_ id: String) throws -> IdentityVault {
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: location(id)))
        let data = try AES.GCM.open(box, using: key(create: false))
        return try JSONDecoder().decode(IdentityVault.self, from: data)
    }

    static func restore(_ id: String, into job: inout Job) throws -> String {
        let saved = try read(id)
        let temp = job.folder.appendingPathComponent(UUID().uuidString)
        defer { try? Job.fm.removeItem(at: temp) }
        do {
            try saved.profile.write(to: temp, options: .completeFileProtection)
            try job.load(temp, kind: "mobileprovision")
            try saved.p12.write(to: job.key, options: .completeFileProtection)
            job.hasKey = true
            return saved.password
        } catch {
            try? Job.fm.removeItem(at: job.key)
            try? Job.fm.removeItem(at: job.profile)
            job.detail = ""
            job.target = ""
            job.expiration = .distantPast
            throw error
        }
    }

    static func forget(_ id: String) throws {
        let wasDefault = preferred == id
        try Job.fm.removeItem(at: location(id))
        if wasDefault { preferred = ids.first }
    }
}
