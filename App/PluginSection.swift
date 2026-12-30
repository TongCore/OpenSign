import SwiftUI
import UniformTypeIdentifiers

struct PluginSection: View {
    let store: PluginStore
    @Binding var busy: Bool
    @State private var files: [URL] = []
    @State private var browsing = false
    @State private var picking = false
    @State private var feedback = ""
    @State private var removing: URL?
    @State private var notice = ""

    private func refresh() {
        do { files = try store.files() }
        catch { notice = error.localizedDescription }
    }

    @MainActor private func add(_ urls: [URL]) async {
        busy = true
        defer { busy = false }
        let failures = await store.importCopies(urls)
        let added = urls.count - failures.count
        feedback = added > 0 ? "已添加到项目 · " + String(added) + " 个文件" : ""
        refresh()
        if !failures.isEmpty { notice = failures.joined(separator: "\n") }
    }

    var body: some View {
        Section {
            HStack {
                Text("项目插件 · " + String(files.count)).font(.headline)
                Spacer()
                Menu {
                    Button("从插件库选择", systemImage: "puzzlepiece") { browsing = true }
                    Button("从文件添加", systemImage: "folder") { picking = true }
                } label: {
                    Label("添加插件", systemImage: "plus")
                }.buttonStyle(.borderless)
            }
            if !feedback.isEmpty { Label(feedback, systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.secondary) }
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
        .sheet(isPresented: $browsing, onDismiss: { refresh() }) {
            NavigationStack {
                PluginLibrary(destination: store)
            }
        }
        .pluginPicker($picking) { urls in
            Task { await add(urls) }
        }
        .alert("从项目中移除插件？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { file in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                do { try store.remove(file); feedback = ""; refresh() }
                catch { notice = error.localizedDescription }
            }
        } message: { file in Text(file.lastPathComponent + " 的原文件会保留。") }
        .alert("插件文件处理失败", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(notice) }
    }
}
