import Foundation
import CryptoKit

public struct ChecksumPlugin: Sendable {
    public init() {}

    public func calculate(_ url: URL, progress: @Sendable (Double) -> Void) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let total = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        var hash = SHA256()
        var count: UInt64 = 0
        var last = -1
        while true {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty else { break }
            hash.update(data: chunk)
            count += UInt64(chunk.count)
            let percent = Int(Double(count) / Double(max(total, 1)) * 100)
            if percent != last {
                progress(Double(percent) / 100)
                last = percent
            }
        }
        guard total == count else { throw CocoaError(.fileReadCorruptFile) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func matches(_ expected: String, digest: String) -> Bool {
        let value = expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value.count == 64 && value == digest
    }
}
