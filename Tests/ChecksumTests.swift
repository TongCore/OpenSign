import Foundation
@main struct ChecksumTests {
    static func main() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let plugin = ChecksumPlugin()
        try Data("abc".utf8).write(to: file)
        let result = try plugin.calculate(file) { _ in }
        precondition(plugin.matches(" BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD\n", digest: result))
        precondition(!plugin.matches(String(repeating: "0", count: 64), digest: result))
        try Data().write(to: file)
        let empty = try plugin.calculate(file) { _ in }
        precondition(empty == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }
}
