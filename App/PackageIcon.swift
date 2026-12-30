import SwiftUI
import ImageIO
import ZIPFoundation

private actor IconReader {
    static let shared = IconReader()
    private let cache = NSCache<NSString, UIImage>()

    func load(_ url: URL) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let modified: Double = stamp?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let bytes: Int = stamp?.fileSize ?? 0
        let key = [url.path, String(modified), String(bytes)].joined(separator: "#") as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let archive = try? Archive(url: url, accessMode: .read) else { return nil }
        func read(_ entry: Entry) -> Data? {
            guard entry.uncompressedSize <= 8 * 1024 * 1024, entry.type == .file else { return nil }
            var data = Data()
            let extract: () throws -> UInt32 = {
                try archive.extract(entry) { chunk in
                    guard data.count + chunk.count <= 8 * 1024 * 1024 else { throw Failure("图标过大") }
                    data.append(chunk)
                }
            }
            guard let crc = try? extract(), crc == entry.checksum else { return nil }
            return data
        }
        var roots: [String: Entry] = [:]
        var prefix: String?
        for (index, entry) in archive.enumerated() {
            if Task.isCancelled || index >= 80000 { return nil }
            let parts = entry.path.split(separator: "/")
            guard parts.count == 3, parts[0] == "Payload", parts[1].hasSuffix(".app") else { continue }
            if parts[2] == "Info.plist" { prefix = String(entry.path.dropLast(10)) }
            if parts[2] == "Info.plist" || parts[2].lowercased().hasSuffix(".png") { roots[entry.path] = entry }
        }
        guard let prefix, let entry = roots[prefix + "Info.plist"], let data = read(entry),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        let files = roots.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        for file in IconPolicy.candidates(info: info, files: files).prefix(6) {
            guard !Task.isCancelled, let entry = roots[prefix + file], let bytes = read(entry),
                  let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { continue }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 192]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { continue }
            let image = UIImage(cgImage: thumbnail)
            cache.countLimit = 100
            cache.setObject(image, forKey: key)
            return image
        }
        return nil
    }
}

struct PackageIcon: View {
    let url: URL
    let name: String
    let size: CGFloat
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [.accentColor, .accentColor.opacity(0.68)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Text(String(name.prefix(1)).uppercased()).foregroundStyle(.white)
                    .font(.system(size: size * 0.47, weight: .semibold, design: .rounded))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            let result = await IconReader.shared.load(url)
            if !Task.isCancelled { image = result }
        }
    }
}
