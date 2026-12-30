import SwiftUI
import UniformTypeIdentifiers

@main
struct OpenSign: App {
    init() { try? Job.fm.removeItem(at: Job.base) }
    var body: some Scene { WindowGroup { Studio() } }
}

struct Studio: View {
    @State private var job = Job()
    @State private var password = ""
    @State private var kind = ""
    @State private var picking = false
    @State private var busy = false
    @State private var message = ""
    @State private var files: [URL] = []
    @State private var projects: [Project] = []
    @State private var active: Project?
    @State private var showing = false
    @State private var confirmSave = false
    @State private var confirmMismatch = false
    @State private var search = ""
    @State private var alphabetical = false
    @State private var selecting = false
    @State private var selected = Set<URL>()
    @State private var pending: [URL] = []
    @State private var discover = false
    @AppStorage("ruby") private var ruby = false
    @AppStorage("home") private var home = 0
    @State private var started = false
    @State private var page = 0
    @State private var rememberIdentity = false
    @State private var identities = IdentityVault.ids
    @State private var preferred = IdentityVault.preferred
    @State private var selectedIdentity: String?
    @State private var deletingID = ""
    @State private var forgetDefault = false
    @State private var restored = false
    @AppStorage("offerInstall") private var offerInstall = true
    @State private var installing = false
    @AppStorage("installNodes") private var nodeList = ""
    @State private var uploadTarget: URL?
    @Environment(\.colorScheme) var scheme
    let titles = ["项目","应用","文件","设置"]
    let icons = ["shippingbox.fill","tray.full.fill","folder.fill","gearshape.fill"]
    var accent: Color { ruby ? Color(red: 0.72, green: 0.14, blue: 0.32) : Color(red: 0.09, green: 0.48, blue: 0.38) }
    var paper: Color { scheme == .dark ? Color(.systemGroupedBackground) : Color(red: 0.957, green: 0.946, blue: 0.925) }

    func refresh() {
        do {
            projects = try Project.all()
            files = try Job.fm.contentsOfDirectory(at: Job.library, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "ipa" }
        } catch { message = error.localizedDescription }
    }
    func clear() {
        selectedIdentity = nil
        active = nil
        restored = false
        rememberIdentity = false
        let folder = job.folder
        Task.detached { try? Job.fm.removeItem(at: folder) }
        job = Job()
        password = ""
    }
    func storeChanges() {
        guard var item = active else { return }
        item.identityID = selectedIdentity ?? item.identityID
        item.name = job.name
        item.identifier = job.identifier
        item.output = job.output
        item.compress = job.compress
        do { try item.save(); refresh() } catch { message = error.localizedDescription }
    }
    func present(_ input: Job, _ item: Project) {
        active = item
        job = input
        if let id = item.identityID ?? preferred { loadIdentity(id) }
        job.output = item.output
        job.compress = item.compress
        page = 0
        showing = true
    }
    func loadIdentity(_ id: String) {
        do {
            var loaded = job
            password = try IdentityVault.restore(id, into: &loaded)
            job = loaded
            selectedIdentity = id
            restored = true
        } catch { message = "项目身份不可用，请重新选择。" + error.localizedDescription }
    }

    func saved(_ id: String) {
        identities = IdentityVault.ids
        preferred = id
        selectedIdentity = id
        restored = true
        rememberIdentity = false
        storeChanges()
    }

    func open(_ item: Project) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let input = try await Task.detached { try item.open() }.value
                present(input, item)
            } catch { message = error.localizedDescription }
        }
    }
    func choose(_ ext: String) { kind = ext; picking = true }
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

    @MainActor private func install(_ file: URL, mode: QuickInstall.Mode = .direct) async {
        guard !installing else { return }
        installing = true
        defer { installing = false }
        do {
            try await QuickInstall().request(file, nodes: InstallNodes.parse(nodeList), mode: mode)
        } catch {
            Diagnostics.shared.log(error.localizedDescription)
            message = "IPA 已保留在应用页。" + error.localizedDescription
        }
    }

    @MainActor func process(_ url: URL?, allowIDMismatch: Bool = false) async {
        busy = true
        let input = job, type = kind, secret = password
        defer { busy = false }
        do {
            if let url {
                guard url.pathExtension.lowercased() == type else { throw Failure("请选择 ." + type + " 文件") }
                if type == "ipa" {
                    let (input, item) = try await Task.detached { try Project.create(url) }.value
                    refresh()
                    present(input, item)
                    return
                }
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
                let result = try await Task.detached { try input.sign(secret, allowIDMismatch: allowIDMismatch) }.value
                var canPresent = true
                if rememberIdentity {
                    do {
                        saved(try IdentityVault.save(input, password: secret))
                    } catch {
                        canPresent = false
                        message = "IPA 已保存到应用页，但未能记住身份。" + error.localizedDescription
                    }
                }
                storeChanges()
                showing = false
                clear()
                page = 1
                if canPresent && offerInstall { await install(result) }
            }
        } catch { message = error.localizedDescription }
    }

    @MainActor func saveIdentityNow() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let current = job, secret = password
        do {
            let id = try await Task.detached {
                guard current.expiration > Date(),
                      checkIdentity(current.key.path, current.profile.path, secret) == 1 else {
                    throw Failure("保存失败，请检查 P12 密码、有效期和描述文件中的证书。原默认身份未替换。")
                }
                return try IdentityVault.save(current, password: secret)
            }.value
            saved(id)
        } catch { message = error.localizedDescription }
    }

    func removeProfile() throws {
        for url in [job.profile, job.folder.appendingPathComponent("profile.plist")] {
            if Job.fm.fileExists(atPath: url.path) { try Job.fm.removeItem(at: url) }
        }
        job.detail = ""
        job.target = ""
        job.expiration = .distantPast
        restored = false
        rememberIdentity = false
    }

    var detail: some View {
        Form {
            Section("应用信息 · " + job.version) {
                TextField("显示名称", text: $job.name)
                TextField("Bundle ID", text: $job.identifier).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Section("输出文件名") {
                HStack {
                    TextField("文件名", text: $job.output).autocorrectionDisabled()
                    Text(".ipa").foregroundStyle(.secondary)
                }
                Picker("压缩", selection: $job.compress) {
                    Text("快速 · 不压缩").tag(false)
                    Text("标准压缩").tag(true)
                }.pickerStyle(.segmented)
            }
                    Section {
                        if !job.hasKey && job.detail.isEmpty && !identities.isEmpty {
                            Menu("选择已保存的身份") {
                                ForEach(identities, id: \.self) { id in
                                    Button(IdentityVault.title(id)) { loadIdentity(id) }
                                }
                            }
                        }
                        pick("签名证书", "p12", "key", job.hasKey)
                        SecureField("P12 密码（可为空）", text: Binding(get: { password }, set: {
                            password = $0
                            restored = false
                        }))
                        pick("描述文件", "mobileprovision", "doc.badge.gearshape", !job.detail.isEmpty)
                        if !job.detail.isEmpty { Text(job.detail).font(.footnote).textSelection(.enabled) }
                        if job.app != nil && !job.detail.isEmpty {
                            if !job.validIdentifier {
                                Label("请填写格式有效的 Bundle ID", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            } else if job.matchesProfile {
                                Label("Bundle ID 与描述文件匹配", systemImage: "checkmark.circle").foregroundStyle(.green)
                            } else {
                                Label("标识不匹配，强制签名后可能无法安装", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                                if !job.target.contains("*") {
                                    Button("使用 " + job.target) { job.identifier = job.target }
                                }
                            }
                        }
                        if restored {
                            Label("已使用本机保存的身份", systemImage: "lock.fill")
                        }
                        if job.hasKey && !job.detail.isEmpty {
                            if !restored {
                                Button("验证并另存为默认身份") {
                                    Task { await saveIdentityNow() }
                                }
                            }
                            if !restored { Toggle("签名成功后另存为默认身份", isOn: $rememberIdentity) }
                        }
                    } header: { Text("签名身份") } footer: {
                        if offerInstall { Text("安装节点会收到名称、标识、版本和本机回环地址。IPA 留在本机。") }
                        Text("选择立即保存或开启记住身份，会将 P12、密码和描述文件加密保存在本机。打开项目时自动载入，可在设置中删除。")
                    }
            if !job.detail.isEmpty {
                Button("仅更换描述文件，保留 P12") {
                    do { try removeProfile(); choose("mobileprovision") }
                    catch { message = error.localizedDescription }
                }
            }
            if job.hasKey || !job.detail.isEmpty {
                Button("更换身份（清空本次输入）", role: .destructive) {
                    for url in [job.key, job.profile, job.folder.appendingPathComponent("profile.plist")] {
                        if Job.fm.fileExists(atPath: url.path) {
                            do { try Job.fm.removeItem(at: url) } catch { message = error.localizedDescription }
                        }
                    }
                    rememberIdentity = false
                    restored = false
                    job.hasKey = false
                    job.detail = ""
                    job.target = ""
                    password = ""
                }
            }
        }
        .scrollContentBackground(.hidden).background(paper)
        .navigationTitle("项目详情").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(busy)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button("保存项目") {
                    if job.hasKey && !job.detail.isEmpty && !restored { confirmSave = true }
                    else { showing = false }
                }.buttonStyle(.bordered)
                    .confirmationDialog("同时加密保存签名身份并设为默认？", isPresented: $confirmSave, titleVisibility: .visible) {
                        Button("验证并保存项目和身份") {
                            Task {
                                await saveIdentityNow()
                                if restored { showing = false }
                            }
                        }
                        Button("仅保存项目，保留原身份关联") { showing = false }
                        Button("取消", role: .cancel) {}
                    }
                Button {
                    if job.matchesProfile { Task { await process(nil) } }
                    else { confirmMismatch = true }
                } label: {
                    Label(job.validIdentifier && !job.target.isEmpty && !job.matchesProfile ? "强制签名" : (offerInstall ? "签名并安装" : "签名并保存"),
                          systemImage: "signature").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent)
                 .disabled(!job.hasKey || !job.validIdentifier || job.target.isEmpty || job.name.isEmpty || job.output.isEmpty || busy)
                 .alert("保留当前 Bundle ID 强制签名？", isPresented: $confirmMismatch) {
                     Button("取消", role: .cancel) {}
                     Button("仍然签名") { Task { await process(nil, allowIDMismatch: true) } }
                 } message: {
                     Text("当前标识：" + job.identifier + "\n描述文件：" + job.target + "\n本次仅尝试签名和导出，iOS 可能拒绝安装或启动。")
                 }
            }.controlSize(.large).padding().background(.ultraThinMaterial)
        }
    }

    var rows: [URL] {
        let urls = page == 0 ? projects.map(\.folder) : files
        return urls.filter { search.isEmpty || title($0).localizedCaseInsensitiveContains(search) ||
            (item($0)?.identifier.localizedCaseInsensitiveContains(search) ?? false) }
        .sorted { a,b in
            if alphabetical { return title(a).localizedStandardCompare(title(b)) == .orderedAscending }
            return (a.created ?? .distantPast) > (b.created ?? .distantPast)
        }
    }
    func item(_ url: URL) -> Project? { projects.first { $0.folder == url } }
    func title(_ url: URL) -> String { item(url)?.name ?? url.deletingPathExtension().lastPathComponent }
    func finishSelection() { selected.removeAll(); selecting = false }

    @ViewBuilder func actions(_ url: URL) -> some View {
        if let project = item(url) {
            Button("项目详情", systemImage: "slider.horizontal.3") { open(project) }
            ShareLink(item: project.source) { Label("分享原始 IPA", systemImage: "square.and.arrow.up") }
        } else {
            Button("安装到本机", systemImage: "arrow.down.app") { Task { await install(url) } }
            Button("通过浏览器重试", systemImage: "safari") { Task { await install(url, mode: .safari) } }
            Button("上传安装…", systemImage: "icloud.and.arrow.up") { uploadTarget = url }
            Button("新建项目并重签", systemImage: "signature") {
                kind = "ipa"
                Task { await process(url) }
            }
            ShareLink(item: url) { Label("分享 IPA", systemImage: "square.and.arrow.up") }
        }
        Button("删除", systemImage: "trash", role: .destructive) { pending = [url] }
    }

    func row(_ url: URL) -> some View {
        let project = item(url)
        return HStack(spacing: 12) {
            Button {
                if selecting {
                    if !selected.insert(url).inserted { selected.remove(url) }
                } else if let project { open(project) }
                else { info = url }
            } label: {
                HStack(spacing: 12) {
                    if selecting { Image(systemName: selected.contains(url) ? "checkmark.circle.fill" : "circle") }
                    Image(systemName: project == nil ? "checkmark.seal.fill" : "cube.fill")
                        .font(.title2).frame(width: 46,height: 46).foregroundStyle(accent)
                        .background(accent.opacity(0.11),in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title(url)).font(.headline).lineLimit(2)
                        if let project {
                            Text(project.identifier).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text("v" + project.version).font(.caption2).foregroundStyle(accent)
                        } else {
                            Text(url.sizeLabel + " · " + (url.created?.formatted() ?? "")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if !selecting {
                if project != nil { Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
                else { Menu { actions(url) } label: { Image(systemName: "ellipsis.circle").frame(width: 36,height: 44) } }
            }
        }
        .padding(14).background(Color(.secondarySystemGroupedBackground),in: RoundedRectangle(cornerRadius: 20))
        .contextMenu { if !selecting { actions(url) } }
    }

    @State private var info: URL?
    var collection: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("搜索" + titles[page], text: $search).autocorrectionDisabled()
                    if !search.isEmpty { Button("清空") { search = "" } }
                }.padding(12).background(.thinMaterial,in: Capsule())
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label(search.isEmpty ? (page == 0 ? "新建第一个项目" : "还没有已签名应用") : "没有匹配项", systemImage: icons[page])
                    } description: {
                        Text(page == 0 ? "导入 IPA 后可随时回来编辑项目。" : "签名完成后，在这里分享或重新签名。")
                    } actions: {
                        Button("导入 IPA") { choose("ipa") }.buttonStyle(.borderedProminent)
                    }.padding(.top,50)
                }
                ForEach(rows,id: \.self) { url in row(url) }
            }.padding(.horizontal).padding(.vertical,10)
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if selecting { Button("全选") { selected = Set(rows) } }
                else {
                    Menu {
                        Button("选择",systemImage:"checkmark.circle") { selecting = true }
                        Picker("排序",selection:$alphabetical) {
                            Text("最新优先").tag(false)
                            Text("按名称").tag(true)
                        }
                    } label: { Image(systemName:"list.bullet").roundKey() }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if selecting { Button("完成") { finishSelection() } }
                else { Button { choose("ipa") } label: { Image(systemName:"plus").roundKey() }.accessibilityLabel("导入 IPA") }
            }
        }
    }

    var settings: some View {
        List {
            Section("外观与导航") {
                Toggle("酒红色强调色", isOn: $ruby)
                Picker("默认启动页", selection: $home) {
                    ForEach(0..<4,id: \.self) { i in Text(titles[i]).tag(i) }
                }
                LabeledContent("本地项目", value: String(projects.count))
                LabeledContent("已签名应用", value: String(files.count))
            }
            Section("签名与安装") {
                Toggle("签名后直接请求安装", isOn: $offerInstall)
                Text("直接安装仅向安装节点发送应用名称、标识、版本及回环地址。IPA 留在本机。").font(.footnote)
                NavigationLink("安装记录") { InstallHistory() }
            }
            Section("本机签名身份") {
                if identities.isEmpty { Text("请在项目详情中导入并保存身份。") }
                ForEach(identities, id: \.self) { id in
                    Menu {
                        Button("设为新项目默认") { IdentityVault.preferred = id; preferred = id }
                        Button("删除", role: .destructive) { deletingID = id; forgetDefault = true }
                    } label: {
                        Label(IdentityVault.title(id), systemImage: preferred == id ? "star.fill" : "key")
                    }
                }
            }
            .alert("删除此身份？关联项目需重新选择证书。", isPresented: $forgetDefault) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    do {
                        try IdentityVault.forget(deletingID)
                        identities = IdentityVault.ids
                        preferred = IdentityVault.preferred
                    } catch { message = error.localizedDescription }
                }
            }
                    Section("OpenSign · 0.5.2") {
                        Text("本地签名不保证可安装。请确认设备已获授权，且应用所需能力与描述文件一致。")
                        Text("临时文件在退出项目、签名成功或下次冷启动时清理。导出的 IPA 会保留至手动删除。")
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
        }.scrollContentBackground(.hidden)
    }
    var dock: some View {
        HStack(spacing: 9) {
            HStack(spacing: 0) {
                ForEach(0..<4,id: \.self) { i in
                    Button {
                        search = ""
                        page = i
                        refresh()
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: icons[i]).font(.system(size: 19))
                            Text(titles[i]).font(.caption2.bold())
                        }
                        .frame(maxWidth: .infinity,minHeight: 49)
                        .foregroundStyle(page == i ? accent : Color.primary)
                        .background(page == i ? accent.opacity(0.12) : Color.clear,in: Capsule())
                    }
                }
            }.padding(5).background(.regularMaterial,in: Capsule())
            Button { discover = true } label: {
                Image(systemName:"safari.fill").font(.title2).frame(width:58,height:58)
                    .background(.regularMaterial,in: Circle())
            }.accessibilityLabel("发现")
        }.padding(.horizontal,14).padding(.bottom,3).shadow(color:.black.opacity(0.09),radius:10,y:4)
    }

    var mainPage: some View {
        Group {
            switch page {
            case 2: FileShelf(folder: Job.library.appendingPathComponent("Files",isDirectory:true))
            case 3: settings
            default: collection
            }
        }
        .background(paper.ignoresSafeArea())
        .navigationTitle(selecting ? "已选 " + String(selected.count) : titles[page])
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if selecting {
                Button("删除所选（" + String(selected.count) + "）",role:.destructive) { pending = Array(selected) }
                    .buttonStyle(.bordered).disabled(selected.isEmpty).padding()
            } else { dock }
        }
        .navigationDestination(isPresented: $showing) { detail }
    }

    var body: some View {
        NavigationStack { mainPage }
        .tint(accent)
        .onAppear {
            if !started { page = (0..<4).contains(home) ? home : 0; started = true }
            refresh()
        }
        .onChange(of: showing) { _, visible in
            if !visible && active != nil { storeChanges(); clear() }
        }
        .onChange(of: page) { _, _ in search = ""; finishSelection() }
        .sheet(isPresented: $discover) {
            NavigationStack {
                List {
                    Section("使用指南") {
                        Text("1. 在项目页点 + 导入自己有权使用的 IPA。原包会保留在本机。")
                        Text("2. 在详情中编辑名称和标识，再选择 P12 与描述文件。")
                        Text("3. 点「签名并安装」，按系统提示确认。若没有弹窗，长按已签名应用选择「通过浏览器重试」。")
                    }
                    Link("OpenSign 开源仓库",destination: URL(string:"https://github.com/TongCore/OpenSign")!)
                }.navigationTitle("发现").toolbar { Button("完成") { discover = false } }
            }.presentationDetents([.medium,.large])
        }
        .sheet(isPresented: Binding(get: { info != nil }, set: { if !$0 { info = nil } })) {
            if let url = info {
                VStack(spacing: 20) {
                    Image(systemName:"checkmark.seal.fill").font(.largeTitle).foregroundStyle(accent)
                    Text(url.lastPathComponent).font(.headline)
                    Text(url.sizeLabel)
                    Text("本地签名输出 · 未验证安装状态").font(.footnote)
                    Button {
                        info = nil
                        Task {
                            try? await Task.sleep(nanoseconds: 400_000_000)
                            await install(url)
                        }
                    } label: {
                        Label("安装到本机",systemImage:"arrow.down.app.fill")
                    }.buttonStyle(.borderedProminent)
                    ShareLink(item:url) { Label("导出 IPA",systemImage:"square.and.arrow.up") }.buttonStyle(.bordered)
                }.padding().presentationDetents([.medium])
            }
        }
        .alert("上传完整 IPA？", isPresented: Binding(get: { uploadTarget != nil }, set: { if !$0 { uploadTarget = nil } }), presenting: uploadTarget) { file in
            Button("取消", role: .cancel) {}
            Button("确认上传") { Task { await install(file, mode: .upload) } }
        } message: { _ in
            Text("内嵌描述文件可能含设备信息。上传失败会依次尝试以下服务器，请确认全部可信。\n" + InstallNodes.parse(nodeList).joined(separator: "\n"))
        }
        .confirmationDialog("删除选中的 " + String(pending.count) + " 项？此操作无法撤销。",isPresented: Binding(get: { !pending.isEmpty },set: { if !$0 { pending = [] } }),titleVisibility:.visible,presenting:pending) { targets in
            Button("删除",role:.destructive) {
                for url in targets {
                    do { try Job.fm.removeItem(at:url) } catch { message = error.localizedDescription }
                }
                finishSelection()
                refresh()
            }
        }
        .disabled(busy || installing)
        .overlay { if busy || installing { ProgressView(installing ? "正在请求系统安装…" : "正在处理，请保持前台").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)) } }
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
