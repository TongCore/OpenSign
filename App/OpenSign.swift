import SwiftUI
import UniformTypeIdentifiers

@main
struct OpenSign: App {
    init() { try? Job.fm.removeItem(at: Job.base) }
    var body: some Scene { WindowGroup { Studio().tint(.teal) } }
}

struct Studio: View {
    @State private var job = Job()
    @State private var password = ""
    @State private var kind = ""
    @State private var picking = false
    @State private var busy = false
    @State private var message = ""
    @State private var files: [URL] = []
    @State private var page = 0
    @State private var deleting: URL?

    func refresh() {
        files = ((try? Job.fm.contentsOfDirectory(at: Job.library, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension == "ipa" }
            .sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
    }

    func reset() {
        try? Job.fm.removeItem(at: job.folder)
        job = Job()
        password = ""
    }

    func pick(_ title: String, _ ext: String, _ icon: String, _ done: Bool) -> some View {
        Button {
            kind = ext
            picking = true
        } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Image(systemName: done ? "checkmark.circle.fill" : "plus.circle")
            }
        }.disabled(done)
    }

    @MainActor func process(_ url: URL?) async {
        busy = true
        let input = job, type = kind, secret = password
        defer { busy = false }
        do {
            if let url {
                guard url.pathExtension.lowercased() == type else { throw Failure("请选择 ." + type + " 文件") }
                job = try await Task.detached {
                    var copy = input
                    do { try copy.load(url, kind: type) }
                    catch {
                        let failed = type == "ipa" ? input.payload : (type == "p12" ? input.key : input.profile)
                        try? Job.fm.removeItem(at: failed)
                        throw error
                    }
                    return copy
                }.value
            } else {
                password = ""
                _ = try await Task.detached { try input.sign(secret) }.value
                reset()
                refresh()
                page = 1
            }
        } catch { message = error.localizedDescription }
    }

    var body: some View {
        TabView(selection: $page) {
            NavigationStack {
                Form {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            Image(systemName: "signature").font(.largeTitle)
                            Text(job.app == nil ? "新建签名" : job.name).font(.title.bold())
                            Text(job.app == nil ? "所有文件均在此设备上处理" : "版本 " + job.version)
                                .font(.subheadline)
                        }
                        .foregroundStyle(.white).padding(6)
                        .listRowBackground(LinearGradient(colors: [Color(red: 0.02, green: 0.38, blue: 0.34), .teal], startPoint: .leading, endPoint: .bottomTrailing))
                    }
                    Section("应用") {
                        pick("导入 IPA", "ipa", "shippingbox", job.app != nil)
                        if job.app != nil {
                            TextField("显示名称", text: $job.name)
                            TextField("Bundle ID", text: $job.identifier).textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                    }
                    Section {
                        pick("签名证书", "p12", "key", job.hasKey)
                        SecureField("P12 密码（可为空）", text: $password)
                        pick("描述文件", "mobileprovision", "doc.badge.gearshape", !job.detail.isEmpty)
                        if !job.detail.isEmpty { Text(job.detail).font(.footnote).textSelection(.enabled) }
                        if job.app != nil && !job.detail.isEmpty {
                            if job.matchesProfile {
                                Label("Bundle ID 与描述文件匹配", systemImage: "checkmark.circle").foregroundStyle(.green)
                            } else {
                                Label("Bundle ID 不匹配，请修改标识或更换描述文件", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                                if !job.target.contains("*") {
                                    Button("使用 " + job.target) { job.identifier = job.target }
                                }
                            }
                        }
                    } header: { Text("签名身份") } footer: {
                        Text("仅使用可信、获授权的应用和证书。成功或重置后清理临时文件。")
                    }
                    Button { Task { await process(nil) } } label: {
                        Label("签名并保存", systemImage: "checkmark.seal.fill").frame(maxWidth: .infinity).padding(6)
                    }.buttonStyle(.borderedProminent)
                        .disabled(job.app == nil || !job.hasKey || job.detail.isEmpty || job.name.isEmpty || !job.matchesProfile)
                }
                .navigationTitle("OpenSign")
                .toolbar { Button("重置") { reset() } }
            }.tabItem { Label("项目", systemImage: "cube") }.tag(0)
            NavigationStack {
                List(files, id: \.self) { file in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(file.lastPathComponent).font(.headline)
                        if let date = file.created { Text(date.formatted()).font(.caption).foregroundStyle(.secondary) }
                        ShareLink(item: file) { Label("导出 IPA", systemImage: "square.and.arrow.up") }
                    }.swipeActions { Button("删除", role: .destructive) { deleting = file } }
                }
                .overlay { if files.isEmpty { ContentUnavailableView("暂无签名记录", systemImage: "tray") } }
                .navigationTitle("已签名").onAppear { refresh() }
                .alert("删除本地 IPA？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                    Button("删除", role: .destructive) {
                        if let file = deleting {
                            do { try Job.fm.removeItem(at: file); refresh() }
                            catch { message = error.localizedDescription }
                        }
                    }
                    Button("取消", role: .cancel) {}
                }
            }.tabItem { Label("文件", systemImage: "folder") }.tag(1)
            NavigationStack {
                List {
                    Section("OpenSign · 0.1") {
                        Text("本地签名不保证可安装。请确认设备已获授权，且应用所需能力与描述文件一致。")
                        Text("临时文件在重置、签名成功或下次冷启动时清理。导出的 IPA 会保留至手动删除。")
                    }
                    Section("开源许可证") {
                        ForEach(["OpenSign · MIT","zsign · MIT","ZIPFoundation · MIT","OpenSSL · Apache 2.0"], id: \.self) { item in
                            NavigationLink(item) {
                                ScrollView {
                                    Text(Bundle.main.url(forResource: String(item.split(separator: " ")[0]), withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "—")
                                        .font(.footnote).padding().textSelection(.enabled)
                                }.navigationTitle(item)
                            }
                        }
                    }
                }.navigationTitle("关于")
            }.tabItem { Label("关于", systemImage: "info.circle") }.tag(2)
        }
        .disabled(busy)
        .overlay { if busy { ProgressView("正在处理，请保持前台").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)) } }
        .sheet(isPresented: $picking) {
            ImportPicker { url in
                picking = false
                guard let url else { return }
                Task {
                    defer {
                        // Only remove the picker’s temporary copy in our sandbox.
                        let temp = Job.fm.temporaryDirectory.resolvingSymlinksInPath().path
                        if url.resolvingSymlinksInPath().path.hasPrefix(temp + "/") {
                            try? Job.fm.removeItem(at: url)
                        }
                    }
                    await process(url)
                }
            }
        }
        .alert("处理失败", isPresented: Binding(get: { !message.isEmpty }, set: { if !$0 { message = "" } })) { Button("知道了") {} } message: { Text(message) }
    }
}

extension URL {
    var created: Date? { try? resourceValues(forKeys: [.creationDateKey]).creationDate }
}
