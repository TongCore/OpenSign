import SwiftUI

extension InstallNodes {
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

struct InstallHistory: View {
    @ObservedObject var history = Diagnostics.shared
    var body: some View {
        List {
            Section("最近 50 条安装记录") {
                Button("清空记录", role: .destructive) { history.entries = [] }
                ForEach(history.entries.indices, id: \.self) { i in Text(history.entries[i]).font(.footnote) }
            }
        }.navigationTitle("安装记录")
    }
}
