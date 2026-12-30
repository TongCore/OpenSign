import SwiftUI
import UniformTypeIdentifiers

struct PluginSection: View {
    let store: PluginStore
    @Binding var busy: Bool
    @State private var files: [URL] = []
    @State private var picking = false
    @State private var removing: URL?
    @State private var notice = ""

    private func refresh() {
        do { files = try store.files() }
        catch { notice = error.localizedDescription }
    }

    @MainActor private func add(_ urls: [URL]) async {
        busy = true
        defer { busy = false }
        let target = store
        let failures = await Task.detached(priority: .userInitiated) {
            urls.compactMap { url -> String? in
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do { try target.add(url); return nil }
                catch { return url.lastPathComponent + " · " + error.localizedDescription }
            }
        }.value
        refresh()
        if !failures.isEmpty { notice = failures.joined(separator: "\n") }
    }

    var body: some View {
        Section {
            HStack {
                Text("项目插件 · " + String(files.count)).font(.headline)
                Spacer()
                Button { picking = true } label: {
                    Label("添加插件", systemImage: "plus")
                }.buttonStyle(.borderless)
            }
            if files.isEmpty {
                Text("可从“文件”一次选择多个 .dylib 文件。").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(files, id: \.self) { file in
                HStack(spacing: 12) {
                    Image(systemName: "puzzlepiece.fill").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(file.lastPathComponent).lineLimit(2).truncationMode(.middle)
                        Text(file.sizeLabel).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    ShareLink(item: file) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("分享插件")
                    Button(role: .destructive) { removing = file } label: {
                        Image(systemName: "minus.circle")
                    }.accessibilityLabel("移除插件")
                }.buttonStyle(.borderless)
            }
        } footer: {
            Text("仅在本项目保存副本，不加载插件，也不会写入导出的 IPA。")
        }
        .onAppear { refresh() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await add(urls) }
            case .failure(let error): notice = error.localizedDescription
            }
        }
        .alert("从项目中移除插件？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { file in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                do { try store.remove(file); refresh() }
                catch { notice = error.localizedDescription }
            }
        } message: { file in Text(file.lastPathComponent + " 的原文件会保留。") }
        .alert("插件文件处理失败", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(notice) }
    }
}
