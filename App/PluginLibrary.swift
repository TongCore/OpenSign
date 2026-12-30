import SwiftUI
import UniformTypeIdentifiers

extension PluginStore {
    static var library: PluginStore {
        PluginStore(project: Project.base.deletingLastPathComponent())
    }

    func importCopies(_ urls: [URL]) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            urls.compactMap { url -> String? in
                defer {
                    let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                    if url.resolvingSymlinksInPath().path.hasPrefix(temporary.path + "/") {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do { try self.add(url); return nil }
                catch {
                    let reason = error.localizedDescription
                    let detail = error is PluginStore.Problem ? "" : "（错误码 \((error as NSError).code)）。请先下载到「我的 iPhone」后重试。"
                    return url.lastPathComponent + " · " + reason + detail
                }
            }
        }.value
    }
}

struct PluginLibrary: View {
    @AppStorage("enableChecksum") private var checksumEnabled = false
    var destination: PluginStore? = nil
    @State private var files: [URL] = []
    @State private var attached = Set<String>()
    @State private var selection = Set<URL>()
    @State private var query = ""
    @State private var picking = false
    @State private var feedback = ""
    @State private var removing: URL?
    @State private var errorText = ""
    @State private var working = false
    @Environment(\.dismiss) private var dismiss

    private var matches: [URL] {
        files.filter { query.isEmpty || $0.lastPathComponent.localizedCaseInsensitiveContains(query) }
    }

    private func refresh() {
        do {
            files = try PluginStore.library.files()
            attached = Set(try destination?.files().map { $0.lastPathComponent.lowercased() } ?? [])
            selection.formIntersection(files)
            selection = selection.filter { !attached.contains($0.lastPathComponent.lowercased()) }
        } catch { errorText = error.localizedDescription }
    }

    private func copy(_ urls: [URL], to target: PluginStore, closing: Bool) {
        errorText = ""
        let previous = Set(files)
        feedback = ""
        working = true
        Task { @MainActor in
            let failures = await target.importCopies(urls)
            working = false
            refresh()
            if !closing {
                query = ""
                let added = Set(files).subtracting(previous)
                if destination != nil {
                    selection.formUnion(added.filter { !attached.contains($0.lastPathComponent.lowercased()) })
                }
                if !added.isEmpty {
                    feedback = "已导入插件库 · " + String(added.count) + " 个文件"
                    if destination != nil && !selection.isEmpty { feedback += "。点下方「添加到项目」完成添加。" }
                }
            }
            if !failures.isEmpty { errorText = failures.joined(separator: "\n") }
            else if closing { dismiss() }
        }
    }

    private func row(_ file: URL) -> some View {
        let exists = attached.contains(file.lastPathComponent.lowercased())
        return HStack(spacing: 12) {
            Image(systemName: "puzzlepiece.fill").roundKey().foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(file.lastPathComponent).lineLimit(2).truncationMode(.middle)
                Text(file.sizeLabel + (exists ? " · 项目已有同名文件" : "")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if destination == nil {
                ShareLink(item: file) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("分享插件")
                Button(role: .destructive) { removing = file } label: {
                    Image(systemName: "minus.circle")
                }.accessibilityLabel("从库中删除")
            } else {
                Image(systemName: exists || selection.contains(file) ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint)
            }
        }.buttonStyle(.borderless).contentShape(Rectangle())
        .opacity(exists ? 0.5 : 1)
    }

    var body: some View {
        List {
            if destination == nil {
                NavigationLink { RecipeManager() } label: { Label("本地插件 · 导入与运行", systemImage: "play.circle.fill") }
                Section {
                    Toggle(isOn: $checksumEnabled) {
                        Label("SHA-256 文件校验", systemImage: "checkmark.shield")
                    }
                } header: { Text("内置插件") } footer: {
                    Text("启用后，点下方文件的校验按钮或在已签名 IPA 详情中运行。全程离线。")
                }
            }
            Section {
                if !errorText.isEmpty {
                    Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
                }
                if !feedback.isEmpty { Label(feedback, systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.secondary) }
                Button("导入 .dylib 文件", systemImage: "square.and.arrow.down") { picking = true }
            } footer: {
                Text("跨项目保存文件。添加到项目会复制一份，删除库中的文件不影响项目副本。不会加载或注入动态库。")
            }
            Section("动态库文件 · " + String(matches.count)) {
                if matches.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "还没有插件" : "没有匹配的插件", systemImage: "puzzlepiece")
                }
                ForEach(matches, id: \.self) { file in
                    if destination == nil {
                        VStack(alignment: .leading) {
                            row(file)
                            ChecksumTool(file: file).font(.footnote).buttonStyle(.borderless)
                            RecipeLauncher(file: file).font(.footnote).buttonStyle(.borderless)
                        }
                    }
                    else {
                        Button {
                            if !selection.insert(file).inserted { selection.remove(file) }
                        } label: { row(file) }
                        .buttonStyle(.plain)
                        .disabled(attached.contains(file.lastPathComponent.lowercased()))
                    }
                }
            }
        }
        .navigationTitle("插件库")
        .searchable(text: $query, prompt: "搜索插件名称")
        .onAppear { refresh() }
        .navigationBarBackButtonHidden(working)
        .interactiveDismissDisabled(working)
        .safeAreaInset(edge: .bottom) {
            if let destination {
                Button("添加到项目（" + String(selection.count) + "）") {
                    copy(Array(selection), to: destination, closing: true)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                 .disabled(selection.isEmpty).padding().frame(maxWidth: .infinity).background(.thinMaterial)
            }
        }
        .disabled(working)
        .overlay { if working { ProgressView("正在复制…").padding().background(.regularMaterial, in: Capsule()) } }
        .pluginPicker($picking) { urls in
            copy(urls, to: .library, closing: false)
        }
        .alert("从插件库删除？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { file in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                do { try PluginStore.library.remove(file); feedback = ""; refresh() }
                catch { errorText = error.localizedDescription }
            }
        } message: { file in Text(file.lastPathComponent + " 的项目副本会保留。") }
    }
}
