import Foundation
import CryptoKit
import Security

/// One device-local default. Keep large provisioning profiles outside Keychain.
struct IdentityVault: Codable {
    let p12: Data
    let profile: Data
    let password: String

    static let file = Project.base.deletingLastPathComponent().appendingPathComponent("DefaultIdentity.sealed")
    static var exists: Bool { Job.fm.fileExists(atPath: file.path) }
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

    static func save(_ job: Job, password: String) throws {
        let identity = try IdentityVault(p12: Data(contentsOf: job.key), profile: Data(contentsOf: job.profile), password: password)
        let bytes = try JSONEncoder().encode(identity)
        guard let sealed = try AES.GCM.seal(bytes, using: key(create: true)).combined else {
            throw Failure("无法加密签名身份")
        }
        var destination = file
        try sealed.write(to: destination, options: [.atomic, .completeFileProtection])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try destination.setResourceValues(values)
    }

    static func restore(into job: inout Job) throws -> String {
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        let data = try AES.GCM.open(box, using: key(create: false))
        let saved = try JSONDecoder().decode(IdentityVault.self, from: data)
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

    static func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure("请解锁设备后再删除") }
        if exists { try Job.fm.removeItem(at: file) }
    }
}
