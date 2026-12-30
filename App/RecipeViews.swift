import SwiftUI

extension RecipeCatalog: RawRepresentable {
    private struct Snapshot: Codable {
        let custom: [FileRecipe]
        let disabled: Set<String>
    }
    init?(rawValue: String) {
        guard let value = try? JSONDecoder().decode(Snapshot.self, from: Data(rawValue.utf8)) else { return nil }
        self.init(custom: value.custom, disabled: value.disabled)
    }
    var rawValue: String {
        guard let data = try? JSONEncoder().encode(Snapshot(custom: custom, disabled: disabled)) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

struct RecipeManager: View {
    @AppStorage("localRecipes.v1") private var catalog = RecipeCatalog()
    @State private var picking = false
    @State private var error = ""
    @State private var removing: FileRecipe?

    var body: some View {
        List {
            Section {
                Button("导入 JSON 插件", systemImage: "square.and.arrow.down") { picking = true }
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                RecipeLauncher(file: nil)
            } footer: {
                Text("插件只能读取所选文件的信息和摘要。启用后仍需手动运行，不联网、不修改文件。")
            }
            Section("已安装 · " + String(catalog.all.count)) {
                ForEach(catalog.all) { item in
                    Toggle(isOn: Binding(get: { !catalog.disabled.contains(item.id) }, set: { enabled in
                        var next = catalog
                        if enabled { next.disabled.remove(item.id) } else { next.disabled.insert(item.id) }
                        catalog = next
                    })) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: item.name).font(.headline)
                            Text(item.steps.map { $0.label }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            if item.expectedSHA256 != nil { Text("包含预期摘要").font(.caption) }
                        }
                    }
                    .swipeActions {
                        if item.id != FileRecipe.sample.id {
                            Button("删除", role: .destructive) { removing = item }
                        }
                    }
                }
            }
        }
        .navigationTitle("本地插件")
        .sheet(isPresented: $picking) {
            ImportPicker { file in
                picking = false
                guard let file else { return }
                defer {
                    let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/"
                    if file.resolvingSymlinksInPath().path.hasPrefix(tmp) { try? FileManager.default.removeItem(at: file) }
                }
                do {
                    var next = catalog
                    try next.install(FileRecipe.read(file))
                    catalog = next
                    error = ""
                } catch { self.error = error.localizedDescription }
            }
        }
        .alert("删除插件？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                var next = catalog
                next.remove(item.id)
                catalog = next
            }
        } message: { item in Text(verbatim: item.name) }
    }
}

struct RecipeLauncher: View {
    let file: URL?
    @AppStorage("localRecipes.v1") private var catalog = RecipeCatalog()
    @State private var selected: FileRecipe?

    var body: some View {
        Menu {
            ForEach(catalog.active) { recipe in
                Button { selected = recipe } label: { Text(verbatim: recipe.name) }
            }
        } label: {
            Label(catalog.active.isEmpty ? "暂无启用的插件" : "运行插件", systemImage: "play.circle")
        }
        .disabled(catalog.active.isEmpty)
        .sheet(item: $selected) { recipe in RecipePanel(recipe: recipe, file: file) }
    }
}

private struct RecipePanel: View {
    let recipe: FileRecipe
    let file: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var picked: URL?
    @State private var result = ""
    @State private var error = ""
    @State private var progress = 0.0
    @State private var running = false

    private func execute(_ url: URL) async {
        running = true
        defer {
            running = false
            if file == nil && url.resolvingSymlinksInPath().path.hasPrefix(FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/") {
                try? FileManager.default.removeItem(at: url)
            }
        }
        let tool = recipe
        let worker = Task.detached(priority: .userInitiated) {
            try tool.run(url) { value in
                Task { @MainActor in progress = value }
            }
        }
        do {
            result = try await withTaskCancellationHandler(operation: {
                try await worker.value
            }, onCancel: { worker.cancel() })
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("操作") {
                    Text(recipe.steps.map { $0.label }.joined(separator: " → "))
                    if file == nil && !running {
                        Button("选择文件并运行", systemImage: "doc") { picking = true }
                    }
                    if running { ProgressView(value: progress) }
                    if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                }
                if !result.isEmpty {
                    Section {
                        Text(verbatim: result).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                        ShareLink(item: result) { Label("分享结果", systemImage: "square.and.arrow.up") }
                    } header: { Text("运行结果") } footer: { Text("摘要一致不能证明来源可信或代码安全。") }
                }
            }
            .navigationTitle(recipe.name)
            .toolbar { Button(running ? "取消" : "完成") { dismiss() } }
            .sheet(isPresented: $picking) {
                ImportPicker { url in
                    picking = false
                    if let url { picked = url }
                }
            }
            .task(id: file ?? picked) {
                guard let url = file ?? picked else { return }
                result = ""
                error = ""
                progress = 0
                await execute(url)
            }
        }
    }
}
