import Foundation

enum InstallPolicy {
    static func covers(_ target: String, id: String) -> Bool {
        if target == "*" || target == id { return true }
        return target.hasSuffix(".*") && id.hasPrefix(String(target.dropLast()))
    }

    static func warning(_ profile: [String: Any], identifier: String, now: Date = Date()) -> String? {
        guard let date = profile["ExpirationDate"] as? Date, date > now else {
            return "描述文件已过期或缺少有效期，请更换后重新签名。"
        }
        guard let rights = profile["Entitlements"] as? [String: Any],
              let full = rights["application-identifier"] as? String,
              let dot = full.firstIndex(of: "."),
              covers(String(full[full.index(after: dot)...]), id: identifier) else {
            return "描述文件与 Bundle ID 不匹配。请更换描述文件或修改标识后重新签名。"
        }
        if profile["ProvisionsAllDevices"] as? Bool != true &&
            (profile["ProvisionedDevices"] as? [String] ?? []).isEmpty {
            return "描述文件未列出授权设备，可能是商店分发配置，无法用于此安装方式。"
        }
        return nil
    }

    static func link(_ manifest: String) -> URL? {
        guard let url = URL(string: manifest), url.scheme == "https", url.host != nil,
              let escaped = manifest.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "itms-services://?action=download-manifest&url=" + escaped)
    }

    static func bytes(_ value: String?, size: UInt64) -> ClosedRange<UInt64>? {
        guard size > 0 else { return nil }
        guard let value else { return 0...(size-1) }
        guard value.lowercased().hasPrefix("bytes=") else { return nil }
        let parts = value.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let suffix = UInt64(parts[1]), suffix > 0 else { return nil }
            return (size - min(size,suffix))...(size-1)
        }
        guard let start = UInt64(parts[0]), start < size else { return nil }
        if parts[1].isEmpty { return start...(size-1) }
        guard let end = UInt64(parts[1]), end >= start else { return nil }
        return start...min(size-1,end)
    }
}

struct InstallNodes {
    static let standard = "https://music.xn--1lqq7iexp1vp.com"
    static func parse(_ raw: String) -> [String] {
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [standard] }
        var list: [String] = []
        for line in raw.split(whereSeparator: { $0.isNewline }) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            guard let parts = URLComponents(string: text), parts.scheme == "https",
                  let host = parts.host, !host.isEmpty, (1...65535).contains(parts.port ?? 443), parts.user == nil, parts.password == nil,
                  parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.path),
                  let origin = parts.url?.absoluteString else { return [] }
            let value = origin.hasSuffix("/") ? String(origin.dropLast()) : origin
            if !list.contains(value) { list.append(value) }
        }
        return list.count <= 8 ? list : []
    }

}
