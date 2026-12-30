import Foundation

enum IconPolicy {
    static func candidates(info: [String: Any], files: [String]) -> [String] {
        let icons = info["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        var names = primary?["CFBundleIconFiles"] as? [String] ?? []
        names += info["CFBundleIconFiles"] as? [String] ?? []
        for value in [primary?["CFBundleIconName"], info["CFBundleIconName"], info["CFBundleIconFile"]] {
            if let value = value as? String { names.append(value) }
        }
        let roots = Set(names.map { ($0.lowercased() as NSString).deletingPathExtension })
        func score(_ file: String) -> Int {
            guard !file.contains("/"), file.lowercased().hasSuffix(".png") else { return 0 }
            let stem = String(file.lowercased().dropLast(4))
            let base = stem.components(separatedBy: "~")[0].components(separatedBy: "@")[0]
            let declared = roots.contains(base) || roots.contains(stem)
            guard declared || base.hasPrefix("appicon") || base == "icon" || base.hasPrefix("icon-") else { return 0 }
            var value = declared ? 100 : 30
            if base.contains("60") { value += 12 }
            if stem.contains("~ipad") { value -= 25 }
            if stem.contains("@3x") { value += 6 }
            if stem.contains("@2x") { value += 4 }
            return value
        }
        var ranked: [(file: String, priority: Int)] = []
        for file in files {
            let priority = score(file)
            if priority > 0 { ranked.append((file, priority)) }
        }
        ranked.sort { lhs, rhs in
            if lhs.priority == rhs.priority { return lhs.file < rhs.file }
            return lhs.priority > rhs.priority
        }
        return ranked.map { $0.file }
    }
}
