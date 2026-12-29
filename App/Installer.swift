import Darwin
import SwiftUI
import Network
import ZIPFoundation
import UIKit
import SafariServices

// 本地安装服务：在本机起一个 HTTP 服务（127.0.0.1:8765）托管已签名 IPA，
// manifest 默认走服务器 plist 端点生成（HTTPS，满足 itms-services 要求），
// 端点把 fetchurl 指回手机本地的 http://127.0.0.1:8765/app.ipa，
// IPA 本体不出手机。安装触发两种方式都给：直接 openURL itms-services，
// 以及 SFSafariViewController 打开服务器安装跳转页再跳 itms-services。
// 旧版用 WKWebView 跳 itms-services，WebView 不处理该 scheme，真机唤不起。
// 安装页填了自有 HTTPS 地址时，改走该地址反代本机端口的旧路子。

struct IPAMeta {
    var identifier = ""
    var version = "1.0"
    var title = ""
}

func readIPAMeta(_ url: URL) throws -> IPAMeta {
    let archive = try Archive(url: url, accessMode: .read)
    for entry in archive {
        let parts = entry.path.split(separator: "/")
        guard parts.count == 3, parts[0] == "Payload",
              parts[1].hasSuffix(".app"), parts[2] == "Info.plist" else { continue }
        var data = Data()
        _ = try archive.extract(entry) { data.append($0) }
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty
        else { throw Failure("无法读取 IPA 的 Bundle ID") }
        var meta = IPAMeta()
        meta.identifier = id
        meta.version = info["CFBundleVersion"] as? String ?? info["CFBundleShortVersionString"] as? String ?? "1"
        meta.title = info["CFBundleDisplayName"] as? String
            ?? info["CFBundleName"] as? String
            ?? url.deletingPathExtension().lastPathComponent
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
        return "https://music.xn--1lqq7iexp1vp.com/plist/?" + query
    }

    private static func encodeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    var installLink: URL? { Self.itmsLink(manifest: manifestURL) }
    var safariInstallPage: URL? { Self.jumpPage(manifest: manifestURL) }

    static func itmsLink(manifest: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=?")
        guard let encoded = manifest.addingPercentEncoding(withAllowedCharacters: allowed)
        else { return nil }
        return URL(string: "itms-services://?action=download-manifest&url=" + encoded)
    }

    // 服务器安装跳转页：Safari 打开后自动跳 itms-services，页面留手动链接
    static func jumpPage(manifest: String) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encoded = manifest.addingPercentEncoding(withAllowedCharacters: allowed)
        else { return nil }
        return URL(string: "https://music.xn--1lqq7iexp1vp.com/plist/install?manifest=" + encoded)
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
            let listener = try NWListener(using: params, on: 8765)
            self.listener = listener
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.stateUpdateHandler = { [weak self] state in
                DispatchQueue.main.async {
                    guard let self, self.listener === listener else { return }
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
        DispatchQueue.main.async { self.running = false }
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
        var rangeStart: UInt64 = 0
        var rangeEnd: UInt64?
        for line in lines.dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("host:") {
                host = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            }
            if lower.hasPrefix("range:") {
                // 形如 Range: bytes=123-456 或 bytes=123-
                let value = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                if value.hasPrefix("bytes=") {
                    let bounds = value.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
                    if bounds.count == 2 {
                        rangeStart = UInt64(bounds[0]) ?? 0
                        rangeEnd = UInt64(bounds[1])
                    }
                }
            }
        }
        if path.hasPrefix("/manifest.plist") {
            let body = manifestData(host: host)
            send(connection, status: "200 OK", type: "text/xml; charset=utf-8", body: body)
        } else if path.hasPrefix("/app.ipa"), let ipaURL {
            sendFile(connection, url: ipaURL, start: rangeStart, end: rangeEnd)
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

    private func sendFile(_ connection: NWConnection, url: URL, start: UInt64, end: UInt64?) {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64,
              start < size else {
            send(connection, status: "404 Not Found", type: "text/plain", body: Data("not found".utf8))
            return
        }
        let last = min(end ?? (size - 1), size - 1)
        guard last >= start else {
            try? handle.close()
            send(connection, status: "416 Range Not Satisfiable", type: "text/plain", body: Data())
            return
        }
        let length = last - start + 1
        let partial = start > 0 || last < size - 1
        var header = "HTTP/1.1 \(partial ? "206 Partial Content" : "200 OK")\r\n"
        header += "Content-Type: application/octet-stream\r\n"
        header += "Content-Length: \(length)\r\nAccept-Ranges: bytes\r\n"
        if partial { header += "Content-Range: bytes \(start)-\(last)/\(size)\r\n" }
        header += "Connection: close\r\n\r\n"
        try? handle.seek(toOffset: start)
        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            guard error == nil else { connection.cancel(); try? handle.close(); return }
            self?.sendChunks(connection, handle: handle, remaining: length)
        })
    }

    private func sendChunks(_ connection: NWConnection, handle: FileHandle, remaining: UInt64) {
        guard remaining > 0 else {
            try? handle.close()
            connection.cancel()
            return
        }
        let chunk = handle.readData(ofLength: Int(min(remaining, 262144)))
        guard !chunk.isEmpty else {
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
                        LabeledContent("版本", value: meta.version)
                    }
                    if !errorText.isEmpty {
                        Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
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
                    Text("默认安装向 music.xn--1lqq7iexp1vp.com 发送应用名称、标识和版本，IPA 仅在本机提供。自定义 HTTPS 反代会开启局域网访问，修改后请重启服务。请保持前台，等待系统确认。")
                }
                Section {
                    Button {
                        guard let link = server.installLink else { return }
                        openDirect(link)
                    } label: {
                        Label("安装到本机（直接）", systemImage: "arrow.down.app.fill")
                    }.disabled(!server.running || meta == nil)
                    Button {
                        guard let page = server.safariInstallPage else { return }
                        keepAlive()
                        safariPage = InstallLinkItem(url: page)
                    } label: {
                        Label("安装到本机（Safari）", systemImage: "safari.fill")
                    }.disabled(!server.running || meta == nil)
                    if !installError.isEmpty {
                        Label(installError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    if server.running {
                        Button("停止服务", role: .destructive) { server.stop() }
                    } else {
                        Button("启动服务") { startServer() }.disabled(meta == nil)
                    }
                }
                Section {
                    Button {
                        confirmUpload = true
                    } label: {
                        Label(uploading ? "上传中…" : "上传安装", systemImage: "icloud.and.arrow.up.fill")
                    }.disabled(meta == nil || uploading)
                    .alert("上传整个 IPA 到外部服务器？", isPresented: $confirmUpload) {
                        Button("取消", role: .cancel) {}
                        Button("确认上传") { uploadAndInstall() }
                    } message: {
                        Text("music.xn--1lqq7iexp1vp.com 将收到完整 IPA 和内嵌描述文件，可能包含设备信息。请仅在信任该服务器时继续。")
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
                            if let page = InstallServer.jumpPage(manifest: uploadedManifest) {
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
            .navigationTitle("安装")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { server.stop(); dismiss() }
                }
            }
            .interactiveDismissDisabled()
            .onAppear {
                do {
                    let parsed = try readIPAMeta(url)
                    meta = parsed
                    server.httpsBase = httpsBase
                    server.start(ipa: url, meta: parsed)
                } catch {
                    errorText = error.localizedDescription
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

    private func uploadAndInstall() {
        guard let meta else { return }
        uploading = true
        uploadProgress = 0
        uploadError = ""
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func enc(_ v: String) -> String { v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v }
        let query = "bundleid=\(enc(meta.identifier))&name=\(enc(meta.title))&version=\(enc(meta.version))"
        guard let endpoint = URL(string: "https://music.xn--1lqq7iexp1vp.com/plist/upload?" + query)
        else { uploading = false; return }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let delegate = UploadDelegate { progress in
            DispatchQueue.main.async { uploadProgress = progress }
        }
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        session.uploadTask(with: request, fromFile: url) { data, response, error in
            DispatchQueue.main.async {
                uploading = false
                if let error {
                    uploadError = "上传失败：" + error.localizedDescription
                    return
                }
                guard let data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let manifest = obj["manifest"] as? String,
                      let address = URL(string: manifest), address.scheme == "https",
                      address.host != nil else {
                    uploadError = "上传失败，服务器没返回安装清单"
                    return
                }
                uploadedManifest = manifest
                // 上传完默认走 Safari 跳转页，装不了再点上面的直接安装
                if let page = InstallServer.jumpPage(manifest: manifest) {
                    safariPage = InstallLinkItem(url: page)
                }
            }
        }.resume()
    }

    private func keepAlive() {
        // 给系统留一点后台时间拉 manifest 和 IPA
        var taskID: UIBackgroundTaskIdentifier = .invalid
        taskID = UIApplication.shared.beginBackgroundTask {
            UIApplication.shared.endBackgroundTask(taskID)
        }
    }

    private func openDirect(_ link: URL) {
        keepAlive()
        installError = ""
        UIApplication.shared.open(link, options: [:]) { ok in
            if !ok {
                DispatchQueue.main.async {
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
    let onProgress: (Double) -> Void
    init(onProgress: @escaping (Double) -> Void) { self.onProgress = onProgress }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        onProgress(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}
