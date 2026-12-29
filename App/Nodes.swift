import SwiftUI

struct InstallNodes {
    static let standard = "https://music.xn--1lqq7iexp1vp.com"
    static func parse(_ raw: String) -> [String] {
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [standard] }
        var list: [String] = []
        for line in raw.split(whereSeparator: { $0.isNewline }) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { continue }
            guard let parts = URLComponents(string: text), parts.scheme == "https",
                  let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
                  parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.path),
                  let origin = parts.url?.absoluteString else { return [] }
            let value = origin.hasSuffix("/") ? String(origin.dropLast()) : origin
            if !list.contains(value) { list.append(value) }
        }
        return list.count <= 8 ? list : []
    }

    static func probe(_ nodes: [String]) async -> [(String, Int)] {
        await withTaskGroup(of: (String, Int).self) { group in
            for node in nodes {
                group.addTask {
                    let start = ProcessInfo.processInfo.systemUptime
                    let path = "/plist/?bundleid=org.example.test&name=Test&version=1&fetchurl=http%3A%2F%2F127.0.0.1%3A8765%2Fapp.ipa"
                    guard let url = URL(string: node + path) else { return (node, -1) }
                    do {
                        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
                        let (data, reply) = try await URLSession.shared.data(for: request)
                        guard (reply as? HTTPURLResponse)?.statusCode == 200,
                              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                              let items = plist["items"] as? [[String: Any]], !items.isEmpty else { return (node, -1) }
                        return (node, Int(1000 * (ProcessInfo.processInfo.systemUptime - start)))
                    } catch { return (node, -1) }
                }
            }
            var results: [(String, Int)] = []
            for await item in group { results.append(item) }
            return results.sorted { $0.1 < $1.1 }
        }
    }
}

@MainActor final class Diagnostics: ObservableObject {
    static let shared = Diagnostics()
    @Published var entries = UserDefaults.standard.stringArray(forKey: "installEvents") ?? [] {
        didSet { UserDefaults.standard.set(entries, forKey: "installEvents") }
    }
    func log(_ event: String) {
        let date = Date().formatted(date: .numeric, time: .standard)
        entries = [date + " " + event] + entries.prefix(49)
    }
}

struct NodeSettings: View {
    @AppStorage("installNodes") var raw = ""
    @ObservedObject var history = Diagnostics.shared
    @State private var results = ""
    @State private var running = false
    var body: some View {
        Form {
            Section("可信服务 · 每行一个 HTTPS 根地址") {
                TextEditor(text: $raw).frame(minHeight: 100).textInputAutocapitalization(.never).autocorrectionDisabled()
                Text("最多 8 个。留空使用 " + InstallNodes.standard + "。自建服务需兼容 OpenSign /plist/ 接口。")
                if InstallNodes.parse(raw).isEmpty { Text("地址无效，请检查协议、路径及数量。").foregroundStyle(.red) }
                Button(running ? "检测中…" : "重新测速") {
                    running = true
                    Task {
                        let values = await InstallNodes.probe(InstallNodes.parse(raw))
                        results = values.map { $0.0 + ($0.1 < 0 ? " 无法获取清单" : "  \($0.1) ms") }.joined(separator: "\n")
                        running = false
                    }
                }.disabled(running || InstallNodes.parse(raw).isEmpty)
                Text(results)
            }.disabled(running)
            Section("最近 50 条安装记录") {
                Button("清空记录", role: .destructive) { history.entries = [] }
                ForEach(history.entries.indices, id: \.self) { i in Text(history.entries[i]).font(.footnote) }
            }
        }.navigationTitle("安装节点与诊断")
    }
}
