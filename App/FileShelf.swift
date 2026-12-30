import SwiftUI

extension Image {
    func roundKey() -> some View {
        self.frame(width: 38,height: 38).background(.thinMaterial,in: Circle())
    }
}

extension URL {
    var sizeLabel: String {
        let bytes = (try? resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

struct FileShelf: View {
    let folder: URL
    @State private var pluginResult = ""
    @State private var savingPlugin = false
    @State private var files = [URL]()
    @State private var search = ""
    @State private var name = ""
    @State private var creating = false
    @State private var picking = false
    @State private var target: URL?
    @State private var errorText = ""
    @State private var hidden = false
    @State private var byDate = false

    func reload() {
        do {
            try Job.fm.createDirectory(at: folder, withIntermediateDirectories: true)
            files = try Job.fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],options: hidden ? [] : .skipsHiddenFiles)
                .sorted { a,b in
                    if byDate { return (a.created ?? .distantPast) > (b.created ?? .distantPast) }
                    return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
                }
        } catch { errorText = error.localizedDescription }
    }
    func add(_ source: URL?) {
        do {
            if let source {
                defer {
                    if source.resolvingSymlinksInPath().path.hasPrefix(Job.fm.temporaryDirectory.resolvingSymlinksInPath().path + "/") {
                        try? Job.fm.removeItem(at: source)
                    }
                }
                guard !["p12","pfx","mobileprovision","key","pem","sealed"].contains(source.pathExtension.lowercased()) else {
                    throw Failure("签名材料请在项目详情中临时导入")
                }
                try Job.fm.copyItem(at: source,to: folder.appendingPathComponent(source.lastPathComponent))
            } else {
                let part = name.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !part.isEmpty, !part.hasPrefix("."), !part.contains("/"), !part.contains("\0") else { throw Failure("请使用有效文件夹名") }
                try Job.fm.createDirectory(at: folder.appendingPathComponent(part),withIntermediateDirectories:false)
            }
            reload()
        } catch { errorText = error.localizedDescription }
    }
    var body: some View {
        List {
            if savingPlugin { ProgressView("正在保存到插件库…") }
            if !pluginResult.isEmpty { Text(pluginResult).font(.footnote) }
            if folder == Job.library.appendingPathComponent("Files", isDirectory: true) {
                NavigationLink { PluginLibrary() } label: { Label("插件库", systemImage: "puzzlepiece.fill") }
            }
            Section {
                ForEach(files.filter { search.isEmpty || $0.lastPathComponent.localizedCaseInsensitiveContains(search) },id: \.self) { url in
                    Group {
                        if url.hasDirectoryPath {
                            NavigationLink {
                                FileShelf(folder:url).navigationTitle(url.lastPathComponent)
                            } label: { Label(url.lastPathComponent,systemImage:"folder.fill") }
                        } else {
                            ShareLink(item:url) {
                                Label(url.lastPathComponent + " · " + url.sizeLabel,systemImage:"doc")
                            }
                        }
                    }.contextMenu {
                        if !url.hasDirectoryPath && url.pathExtension.lowercased() == "dylib" {
                            Button("保存到插件库", systemImage: "puzzlepiece.fill") {
                                savingPlugin = true
                                pluginResult = ""
                                Task {
                                    let failures = await PluginStore.library.importCopies([url])
                                    savingPlugin = false
                                    if let first = failures.first { errorText = first }
                                    else { pluginResult = "已保存到插件库 · " + url.lastPathComponent }
                                }
                            }.disabled(savingPlugin)
                        }
                    }.swipeActions { Button("删除",role:.destructive) { target = url } }
                }
            } header: { TextField("搜索文件",text:$search).textCase(nil).font(.body) }
            footer: { Text("这里保存手动导入的文件。已签名的 IPA 在「应用」中。") }
        }.scrollContentBackground(.hidden)
        .onAppear { reload() }
        .toolbar {
            ToolbarItem(placement:.topBarTrailing) {
                Menu {
                    Button("新建文件夹",systemImage:"folder.badge.plus") { name = ""; creating = true }
                    Button("导入文件",systemImage:"square.and.arrow.down") { picking = true }
                    Toggle("按时间排序",isOn:$byDate)
                    Toggle("显示隐藏文件",isOn:$hidden)
                } label: { Image(systemName:"ellipsis.circle").roundKey() }
            }
        }
        .onChange(of:hidden) { _,_ in reload() }
        .onChange(of:byDate) { _,_ in reload() }
        .sheet(isPresented:$picking) { ImportPicker { url in picking = false; if let url { add(url) } } }
        .alert("新建文件夹",isPresented:$creating) {
            TextField("名称",text:$name)
            Button("创建") { add(nil) }
            Button("取消",role:.cancel) {}
        }
        .alert("删除此项及其全部内容？",isPresented:Binding(get:{target != nil},set:{if !$0 {target = nil}}),presenting:target) { url in
            Button("删除",role:.destructive) {
                do { try Job.fm.removeItem(at:url); reload() } catch { errorText = error.localizedDescription }
            }
            Button("取消",role:.cancel) {}
        }
        .alert("文件操作失败",isPresented:Binding(get:{!errorText.isEmpty},set:{if !$0 {errorText = ""}})) { Button("好") {} } message: { Text(errorText) }
    }
}
