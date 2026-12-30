import Darwin
import SwiftUI
import Network
import ZIPFoundation
import UIKit
import SafariServices

// 本地安装服务：在本机起一个 HTTP 服务（127.0.0.1:动态端口）托管已签名 IPA，
// manifest 默认走服务器 plist 端点生成（HTTPS，满足 itms-services 要求），
// 端点把 fetchurl 指回手机本地的 http://127.0.0.1:动态端口/app.ipa，
// IPA 本体不出手机。安装触发两种方式都给：直接 openURL itms-services，
// 以及 SFSafariViewController 打开服务器安装跳转页再跳 itms-services。
// 旧版用 WKWebView 跳 itms-services，WebView 不处理该 scheme，真机唤不起。
// 安装页填了自有 HTTPS 地址时，改走该地址反代本机端口的旧路子。

struct IPAMeta {
    var identifier = ""
    var version = "1.0"
    var title = ""
    var warning: String?
}

func readIPAMeta(_ url: URL) throws -> IPAMeta {
    let archive = try Archive(url: url, accessMode: .read)
    func contents(_ entry: Entry) throws -> Data {
        guard entry.uncompressedSize <= 16 * 1024 * 1024 else { throw Failure("安装信息过大") }
        var bytes = Data()
        let crc = try archive.extract(entry) { bytes.append($0) }
        guard crc == entry.checksum else { throw Failure("安装信息校验失败") }
        return bytes
    }
    for entry in archive {
        let parts = entry.path.split(separator: "/")
        guard parts.count == 3, parts[0] == "Payload",
              parts[1].hasSuffix(".app"), parts[2] == "Info.plist" else { continue }
        let data = try contents(entry)
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty
        else { throw Failure("无法读取 IPA 的 Bundle ID") }
        var meta = IPAMeta()
        meta.identifier = id
        meta.version = info["CFBundleVersion"] as? String ?? info["CFBundleShortVersionString"] as? String ?? "1"
        meta.title = info["CFBundleDisplayName"] as? String
            ?? info["CFBundleName"] as? String
            ?? url.deletingPathExtension().lastPathComponent
        let dir = Job.fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Job.fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? Job.fm.removeItem(at: dir) }
        let profile = dir.appendingPathComponent("embedded.mobileprovision")
        let xml = dir.appendingPathComponent("profile.plist")
        if let embedded = archive["Payload/" + String(parts[1]) + "/embedded.mobileprovision"] {
            try contents(embedded).write(to: profile, options: .completeFileProtection)
            if readProfile(profile.path,xml.path) == 1 {
                meta.warning = InstallPolicy.warning(try Job().plist(xml),identifier: id)
            } else { meta.warning = "无法读取内嵌描述文件，请重新签名。" }
        } else { meta.warning = "缺少内嵌描述文件，请重新签名。" }
        return meta
    }
    throw Failure("IPA 里找不到应用信息")
}

final class InstallServer: ObservableObject {
    static let shared = InstallServer()
    @Published var running = false
    @Published var port: UInt16 = 0
    @Published var status = "未启动"
    private var listener: NWListener?
    private var ipaURL: URL?
    private var meta = IPAMeta()
    // 用户自己的 HTTPS 地址（反代到本机端口时填），为空则用局域网 HTTP 地址
    @Published var node = InstallNodes.standard
    var httpsBase = ""
    private let queue = DispatchQueue(label: "opensign.install")

    var lanAddress: String {
        var address = "127.0.0.1"
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return address }
        defer { freeifaddrs(interfaces) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let name = String(cString: current.pointee.ifa_name)
            if name == "en0", let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host,
                               socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    address = String(cString: host)
                }
            }
            cursor = current.pointee.ifa_next
        }
        return address
    }

    var baseURL: String {
        let custom = httpsBase.trimmingCharacters(in: .whitespaces)
        if custom.hasPrefix("https://") {
            return custom.hasSuffix("/") ? String(custom.dropLast()) : custom
        }
        return "http://127.0.0.1:" + String(port)
    }

    // 默认 manifest：服务器 plist 端点按参数生成，fetchurl 指回手机本地服务
    var manifestURL: String {
        let custom = httpsBase.trimmingCharacters(in: .whitespaces)
        if custom.hasPrefix("https://") {
            return baseURL + "/manifest.plist"
        }
        let fetch = "http://127.0.0.1:" + String(port == 0 ? 8765 : port) + "/app.ipa"
        let query = [
            "bundleid=" + Self.encodeQueryValue(meta.identifier),
            "name=" + Self.encodeQueryValue(meta.title),
            "version=" + Self.encodeQueryValue(meta.version),
            "fetchurl=" + Self.encodeQueryValue(fetch)
        ].joined(separator: "&")
        return node + "/plist/?" + query
    }

    private static func encodeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    var installLink: URL? { Self.itmsLink(manifest: manifestURL) }
    var safariInstallPage: URL? { Self.jumpPage(manifest: manifestURL, node: node) }

    static func itmsLink(manifest: String) -> URL? {
        InstallPolicy.link(manifest)
    }

    // 服务器安装跳转页：Safari 打开后自动跳 itms-services，页面留手动链接
    static func jumpPage(manifest: String, node: String) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encoded = manifest.addingPercentEncoding(withAllowedCharacters: allowed)
        else { return nil }
        return URL(string: node + "/plist/install?manifest=" + encoded)
    }

    func start(ipa: URL, meta: IPAMeta) {
        stop()
        ipaURL = ipa
        self.meta = meta
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            if !httpsBase.trimmingCharacters(in: .whitespaces).hasPrefix("https://") {
                params.requiredInterfaceType = .loopback
            }
            let local = params.requiredInterfaceType == .loopback
            let listener = try NWListener(using: params, on: local ? .any : 8765)
            self.listener = listener
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                DispatchQueue.main.async {
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        self.port = listener.port?.rawValue ?? 8765
                        self.running = true
                        self.status = "服务运行中：" + self.baseURL
                    case .failed(let error):
                        self.running = false
                        self.status = "服务启动失败：" + error.localizedDescription
                    case .cancelled:
                        self.running = false
                    default:
                        break
                    }
                }
            }
            listener.start(queue: queue)
        } catch {
            status = "服务启动失败：" + error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        running = false
        status = "已停止"
    }

    private func manifestData(host: String) -> Data {
        let base = httpsBase.hasPrefix("https://") ? baseURL : "http://" + host
        let manifest: [String: Any] = [
            "items": [[
                "assets": [[
                    "kind": "software-package",
                    "url": base + "/app.ipa"
                ]],
                "metadata": [
                    "bundle-identifier": meta.identifier,
                    "bundle-version": meta.version,
                    "kind": "software",
                    "title": meta.title
                ]
            ]]
        ]
        return (try? PropertyListSerialization.data(fromPropertyList: manifest, format: .xml, options: 0)) ?? Data()
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHeader(connection, buffer: Data())
    }

    private func receiveHeader(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let header = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
                self.respond(connection, header: header)
            } else if isComplete || error != nil || buffer.count > 65536 {
                connection.cancel()
            } else {
                self.receiveHeader(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, header: String) {
        let lines = header.split(separator: "\r\n")
        let path = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        var host = lanAddress + ":" + String(port)
        let head = header.hasPrefix("HEAD ")
        var byteRange: String?
        for line in lines.dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("host:") {
                host = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            }
            if lower.hasPrefix("range:") {
                byteRange = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            }
        }
        if path.hasPrefix("/manifest.plist") {
            let body = manifestData(host: host)
            send(connection, status: "200 OK", type: "text/xml; charset=utf-8", body: body)
        } else if path.hasPrefix("/app.ipa"), let ipaURL {
            sendFile(connection, url: ipaURL, requested: byteRange, head: head)
        } else if path == "/" {
            let body = Data("<html><body><a href=\"/manifest.plist\">manifest.plist</a></body></html>".utf8)
            send(connection, status: "200 OK", type: "text/html; charset=utf-8", body: body)
        } else {
            send(connection, status: "404 Not Found", type: "text/plain", body: Data("not found".utf8))
        }
    }

    private func send(_ connection: NWConnection, status: String, type: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func sendFile(_ connection: NWConnection, url: URL, requested: String?, head: Bool) {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let size = try? handle.seekToEnd() else {
            send(connection, status: "404 Not Found", type: "text/plain", body: Data())
            return
        }
        guard let span = InstallPolicy.bytes(requested, size: size) else {
            try? handle.close()
            let answer = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(size)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        let start = span.lowerBound, last = span.upperBound
        let length = last - start + 1
        let partial = requested != nil
        var header = "HTTP/1.1 \(partial ? "206 Partial Content" : "200 OK")\r\n"
        header += "Content-Type: application/octet-stream\r\n"
        header += "Content-Length: \(length)\r\nAccept-Ranges: bytes\r\n"
        if partial { header += "Content-Range: bytes \(start)-\(last)/\(size)\r\n" }
        header += "Connection: close\r\n\r\n"
        do { try handle.seek(toOffset: start) }
        catch { try? handle.close(); connection.cancel(); return }
        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            guard error == nil else { connection.cancel(); try? handle.close(); return }
            if head { try? handle.close(); connection.cancel(); return }
            self?.sendChunks(connection, handle: handle, remaining: length)
        })
    }

    private func sendChunks(_ connection: NWConnection, handle: FileHandle, remaining: UInt64) {
        guard remaining > 0 else {
            try? handle.close()
            connection.cancel()
            return
        }
        guard let chunk = try? handle.read(upToCount: Int(min(remaining, 262144))), !chunk.isEmpty else {
            try? handle.close()
            connection.cancel()
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard error == nil else { connection.cancel(); try? handle.close(); return }
            self?.sendChunks(connection, handle: handle, remaining: remaining - UInt64(chunk.count))
        })
    }
}

struct InstallView: View {
    let url: URL
    @ObservedObject private var server = InstallServer.shared
    @AppStorage("installHTTPSBase") private var httpsBase = ""
    @AppStorage("installNodes") private var raw = ""
    @AppStorage("remoteMode") private var remote = false
    @State private var uploadedNode = ""
    @State private var ranking: [String] = []
    @State private var probeStatus = ""
    @State private var checking = false
    @State private var preparing = false
    @State private var meta: IPAMeta?
    @State private var errorText = ""
    @State private var safariPage: InstallLinkItem?
    @State private var uploadedManifest = ""
    @State private var installError = ""
    @State private var confirmUpload = false
    @State private var uploading = false
    @State private var uploadProgress = 0.0
    @State private var uploadError = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("应用") {
                    LabeledContent("文件", value: url.lastPathComponent)
                    if let meta {
                        LabeledContent("名称", value: meta.title)
                        LabeledContent("Bundle ID", value: meta.identifier)
                        LabeledContent("构建版本", value: meta.version)
                        if let warning = meta.warning {
                            Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        } else {
                            Text("请确认当前设备已获授权。系统会在安装时校验证书和权限。").font(.footnote)
                        }
                    }
                    if !errorText.isEmpty {
                        Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                Section {
                    Picker("安装方式", selection: $remote) {
                        Text("本机提供 IPA").tag(false)
                        Text("服务器托管").tag(true)
                    }.pickerStyle(.segmented).disabled(uploading)
                    if preparing { ProgressView("正在检查安装清单…") }
                    Text(probeStatus).font(.footnote)
                    Button("重新测速") { Task { await measure() } }.disabled(checking || uploading)
                    if !ranking.isEmpty {
                        Picker("优先节点", selection: $server.node) {
                            ForEach(ranking, id: \.self) { Text($0).tag($0) }
                        }.disabled(uploading)
                    }
                    if !installError.isEmpty { Text(installError).foregroundStyle(.orange) }
                }
                if !remote {
                Section {
                    LabeledContent("服务状态", value: server.status)
                    if server.running {
                        Text(server.manifestURL).font(.footnote).textSelection(.enabled)
                    }
                    TextField("HTTPS 地址（可选）", text: $httpsBase)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("本地安装服务")
                } footer: {
                    Text("默认安装向所选节点发送应用名称、标识和版本，故障时自动尝试其他已配置节点。IPA 仅在本机提供。自定义 HTTPS 反代会开启局域网访问，修改后请重启服务。请保持前台，等待系统确认。")
                }
                Section {
                    Button {
                        prepareLocal(safari: false)
                    } label: {
                        Label("安装到本机（直接）", systemImage: "arrow.down.app.fill")
                    }.disabled(!server.running || meta == nil || checking || (ranking.isEmpty && !httpsBase.hasPrefix("https://")))
                    Button {
                        prepareLocal(safari: true)
                    } label: {
                        Label("安装到本机（Safari）", systemImage: "safari.fill")
                    }.disabled(!server.running || meta == nil || checking || ranking.isEmpty)

                    if server.running {
                        Button("停止服务", role: .destructive) { server.stop() }
                    } else {
                        Button("启动服务") { startServer() }.disabled(meta == nil)
                    }
                }
                } else {
                Section {
                    Button {
                        confirmUpload = true
                    } label: {
                        Label(uploading ? "上传中…" : "上传安装", systemImage: "icloud.and.arrow.up.fill")
                    }.disabled(meta == nil || uploading || checking || ranking.isEmpty)
                    .alert("上传整个 IPA 到外部服务器？", isPresented: $confirmUpload) {
                        Button("取消", role: .cancel) {}
                        Button("确认上传") { uploadAndInstall() }
                    } message: {
                        Text("完整 IPA 和内嵌描述文件可能含设备信息。失败时会依次尝试以下节点，请确认全部可信。\n" + ordered.joined(separator: "\n"))
                    }
                    if uploading {
                        ProgressView(value: uploadProgress)
                    }
                    if !uploadedManifest.isEmpty {
                        Button {
                            if let link = InstallServer.itmsLink(manifest: uploadedManifest) {
                                openDirect(link)
                            }
                        } label: {
                            Label("上传包安装（直接）", systemImage: "arrow.down.app.fill")
                        }
                        Button {
                            if let page = InstallServer.jumpPage(manifest: uploadedManifest, node: uploadedNode) {
                                safariPage = InstallLinkItem(url: page)
                            }
                        } label: {
                            Label("上传包安装（Safari）", systemImage: "safari.fill")
                        }
                    }
                    if !uploadError.isEmpty {
                        Label(uploadError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                } footer: {
                    Text("可选的远程托管方式。无法核实服务器上的文件保留期限。")
                }
                }
            }
            .disabled(preparing)
            .task { await measure() }
            .onChange(of: remote) { _, value in
                if value { server.stop() } else { startServer() }
            }
            .onChange(of: server.status) { _, value in
                Diagnostics.shared.log(value.hasPrefix("服务运行中") ? "本机服务已启动" : value)
            }
            .navigationTitle("安装")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { endBackgroundTask(); server.stop(); dismiss() }.disabled(uploading || preparing)
                }
            }
            .interactiveDismissDisabled()
            .onAppear {
                guard meta == nil else { return }
                do {
                    let parsed = try readIPAMeta(url)
                    meta = parsed
                    server.httpsBase = httpsBase
                    if let warning = parsed.warning { Diagnostics.shared.log(warning) }
                    if !remote { server.start(ipa: url, meta: parsed) }
                } catch {
                    errorText = error.localizedDescription
                    Diagnostics.shared.log("读取 IPA 失败，请检查文件是否完整")
                }
            }
            .onChange(of: httpsBase) { _, value in
                server.stop()
                server.status = "已修改，请重新启动服务"
                server.httpsBase = value
            }
            .sheet(item: $safariPage) { item in
                SafariView(url: item.url)
                    .ignoresSafeArea()
            }
        }
    }

    private func prepareLocal(safari: Bool) {
        installError = ""
        preparing = true
        Task { @MainActor in
            defer { preparing = false }
            if !httpsBase.trimmingCharacters(in: .whitespaces).hasPrefix("https://") {
                let ready = await server.selectManifest(from: ordered)
                guard ready else {
                    installError = "无法取得有效清单，请重新测速或更换节点"
                    return
                }
            }
            guard server.running else { installError = "本地服务已停止"; return }
            if safari, let page = server.safariInstallPage {
                keepAlive()
                Diagnostics.shared.log("打开 Safari 安装页，等待系统确认")
                safariPage = InstallLinkItem(url: page)
            } else if let link = server.installLink { openDirect(link) }
        }
    }

    private var ordered: [String] {
        guard ranking.contains(server.node) else { return ranking }
        return [server.node] + ranking.filter { $0 != server.node }
    }

    @MainActor private func measure() async {
        checking = true
        defer { checking = false }
        probeStatus = "测速中…"
        let results = await InstallNodes.probe(InstallNodes.parse(raw))
        guard !Task.isCancelled else { return }
        ranking = results.filter { $0.1 >= 0 }.map { $0.0 }
        if let first = ranking.first { server.node = first }
        probeStatus = results.map { $0.0 + ($0.1 < 0 ? " 不可用" : " \($0.1) ms") }.joined(separator: "\n")
        if ranking.isEmpty {
            probeStatus += "\n请检查网络和设置中的 HTTPS 节点。"
            Diagnostics.shared.log("节点清单检测失败，请检查网络、TLS 和 /plist/ 接口")
        }
    }

    private func uploadAndInstall() {
        guard let meta else { return }
        uploading = true
        uploadedManifest = ""
        uploadError = ""
        let nodes = ordered
        Task { @MainActor in
            defer { uploading = false }
            for node in nodes {
                uploadProgress = 0
                var parts = URLComponents(string: node + "/plist/upload")
                parts?.queryItems = [URLQueryItem(name: "bundleid", value: meta.identifier),
                                     URLQueryItem(name: "name", value: meta.title),
                                     URLQueryItem(name: "version", value: meta.version)]
                guard let endpoint = parts?.url else { continue }
                var request = URLRequest(url: endpoint)
                request.httpMethod = "POST"
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                let delegate = UploadDelegate { progress in
                    DispatchQueue.main.async { uploadProgress = progress }
                }
                let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
                defer { session.finishTasksAndInvalidate() }
                do {
                    let (data, response) = try await session.upload(for: request, fromFile: url)
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(code),
                          let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let manifest = obj["manifest"] as? String,
                          manifest.hasPrefix(node + "/"), InstallPolicy.link(manifest) != nil else {
                        Diagnostics.shared.log(node + " 上传 HTTP \(code)，请检查大小限制和返回清单地址")
                        continue
                    }
                    uploadedNode = node
                    server.node = node
                    uploadedManifest = manifest
                    Diagnostics.shared.log(node + " 上传完成，等待系统确认")
                    if let page = InstallServer.jumpPage(manifest: manifest, node: node) {
                        safariPage = InstallLinkItem(url: page)
                    }
                    return
                } catch {
                    Diagnostics.shared.log(node + " 上传异常，错误码 \((error as NSError).code)")
                }
            }
            uploadError = "所有上传节点均失败，请查看设置中的安装诊断。"
        }
    }

    @State private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func keepAlive() {
        // 给系统留一点后台时间拉 manifest 和 IPA
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask { endBackgroundTask() }
    }

    private func openDirect(_ link: URL) {
        keepAlive()
        installError = ""
        Diagnostics.shared.log("请求 iOS 打开安装链接，最终结果请查看桌面")
        UIApplication.shared.open(link, options: [:]) { ok in
            if !ok {
                DispatchQueue.main.async {
                    Diagnostics.shared.log("系统拒绝打开链接，请尝试 Safari")
                    installError = "直接安装被系统拦了，试试 Safari 安装"
                }
            }
        }
    }

    private func startServer() {
        guard let meta else { return }
        server.httpsBase = httpsBase
        server.start(ipa: url, meta: meta)
    }
}

struct InstallItem: Identifiable {
    let url: URL
    var id: String { url.path }
}

struct InstallLinkItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

// SFSafariViewController 打开服务器安装跳转页，页面再跳 itms-services。
// WKWebView 不处理 itms-services scheme，真机停在唤起页装不了，不要再用。
struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

final class UploadDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    let onProgress: (Double) -> Void
    init(onProgress: @escaping (Double) -> Void) { self.onProgress = onProgress }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        onProgress(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}


extension InstallServer {
    @MainActor func selectManifest(from nodes: [String]) async -> Bool {
        for node in nodes {
            self.node = node
            guard let url = URL(string: self.manifestURL) else { continue }
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
            if let (data, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
               let items = plist["items"] as? [[String: Any]],
               let assets = items.first?["assets"] as? [[String: Any]],
               assets.first?["url"] as? String == self.baseURL + "/app.ipa" {
                return true
            }
            Diagnostics.shared.log(node + " 清单请求失败或 IPA 地址不符")
        }
        return false
    }
}

/// Each request owns a separate loopback listener until iOS has had time to fetch the IPA.
@MainActor
final class QuickInstall {
    private let server = InstallServer()
    private var background: UIBackgroundTaskIdentifier = .invalid

    private func finish() {
        server.stop()
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
    }

    func request(_ file: URL, nodes: [String]) async throws {
        var handedOff = false
        defer { if !handedOff { finish() } }
        guard !nodes.isEmpty else { throw Failure("请在设置中检查安装节点地址。") }
        let meta = try readIPAMeta(file)
        if let warning = meta.warning { Diagnostics.shared.log(warning) }
        server.start(ipa: file, meta: meta)
        for _ in 0..<100 {
            if server.running || server.status.hasPrefix("服务启动失败") { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard server.running else { throw Failure("本地安装服务启动失败，请重试。") }
        var ranked = nodes
        if nodes.count > 1 {
            let measured = await InstallNodes.probe(nodes)
            ranked = measured.filter { $0.1 >= 0 }.map { $0.0 }
        }
        guard await server.selectManifest(from: ranked), server.running,
              let link = server.installLink else {
            throw Failure("无法获取安装清单，请检查网络或安装节点。")
        }
        background = UIApplication.shared.beginBackgroundTask { [weak self] in
            self?.finish()
        }
        guard await UIApplication.shared.open(link, options: [:]) else {
            throw Failure("系统未打开安装链接，可长按应用选择高级安装并尝试 Safari。")
        }
        handedOff = true
        Diagnostics.shared.log("已向系统请求安装，请在桌面查看结果")
        Task { [self] in
            try? await Task.sleep(nanoseconds: 300_000_000_000)
            finish()
        }
    }
}
