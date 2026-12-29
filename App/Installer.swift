import Darwin
import SwiftUI
import Network
import ZIPFoundation
import UIKit

// 本地安装服务：在局域网起一个 HTTP 服务，托管已签名 IPA 和 manifest.plist，
// 再用 itms-services 链接唤起系统安装。
//
// 重要限制（iOS 系统规则，不是本工具能绕过的）：
// itms-services 的 manifest 地址必须是 HTTPS 且证书可信，纯 HTTP 的局域网地址
// 会被系统拒绝。所以本地 HTTP 只能用来验证服务和链接生成；真正能装通的路子是
// 把自己的 HTTPS 域名反向代理到本机这个端口（或把 IPA 与 manifest 放到自己的
// HTTPS 服务器），在安装页填入该 HTTPS 地址后再点安装。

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
        meta.version = info["CFBundleShortVersionString"] as? String ?? "1.0"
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
        return "http://" + lanAddress + ":" + String(port)
    }

    var manifestURL: String { baseURL + "/manifest.plist" }

    var installLink: URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=?")
        guard let encoded = manifestURL.addingPercentEncoding(withAllowedCharacters: allowed)
        else { return nil }
        return URL(string: "itms-services://?action=download-manifest&url=" + encoded)
    }

    func start(ipa: URL, meta: IPAMeta) {
        stop()
        ipaURL = ipa
        self.meta = meta
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: 8765)
            self.listener = listener
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.stateUpdateHandler = { [weak self] state in
                DispatchQueue.main.async {
                    guard let self else { return }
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
    @Environment(\.openURL) private var openURL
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
                    LabeledContent("服务状态", value: server.running ? "运行中" : "未运行")
                    if server.running {
                        Text(server.manifestURL).font(.footnote).textSelection(.enabled)
                    }
                    TextField("HTTPS 地址（可选）", text: $httpsBase)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("本地安装服务")
                } footer: {
                    Text("iOS 要求 itms-services 的 manifest 必须是 HTTPS 且证书可信，局域网 HTTP 地址会被系统拒绝，点安装大概率装不上。把自己的 HTTPS 域名反向代理到本机 8765 端口后，把 https://域名 填在上面，再点安装。安装下载期间请保持 OpenSign 在前台，服务停了下载就会断。")
                }
                Section {
                    Button {
                        guard let link = server.installLink else { return }
                        // 给系统留一点后台时间拉 manifest 和 IPA
                        var taskID: UIBackgroundTaskIdentifier = .invalid
                        taskID = UIApplication.shared.beginBackgroundTask {
                            UIApplication.shared.endBackgroundTask(taskID)
                        }
                        openURL(link)
                    } label: {
                        Label("安装到本机", systemImage: "arrow.down.app.fill")
                    }.disabled(!server.running || meta == nil)
                    if server.running {
                        Button("停止服务", role: .destructive) { server.stop() }
                    } else {
                        Button("启动服务") { startServer() }.disabled(meta == nil)
                    }
                }
            }
            .navigationTitle("安装")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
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
                server.httpsBase = value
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
