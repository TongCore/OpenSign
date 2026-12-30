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
        let sample = try FileRecipe.read(URL(fileURLWithPath: "Examples/FileCheck.json"))
        let report = try sample.run(file) { _ in }
        precondition(report.contains(result) && report.contains("字节数\n3"))
        var catalog = RecipeCatalog()
        try catalog.install(sample)
        do { try catalog.install(sample); fatalError("duplicate accepted") } catch FileRecipe.Issue.duplicate {}
        catalog.disabled.insert(sample.id)
        precondition(catalog.active.count == 1)
        catalog.remove(sample.id)
        precondition(catalog.disabled.isEmpty && catalog.custom.isEmpty)
        let input = file.appendingPathExtension("json")
        defer { try? FileManager.default.removeItem(at: input) }
        for invalid in [#"{"version":1,"name":"test","steps":["shell"]}"#,
                        #"{"version":1,"name":"test","steps":["name","name"]}"#,
                        #"{"version":1,"name":"test","steps":["name"],"url":"https://example.org"}"#,
                        #"{"version":1,"name":"test","steps":["sha256"],"expectedSHA256":"bad"}"#,
                        String(repeating: "x", count: 16385)] {
            try Data(invalid.utf8).write(to: input)
            precondition((try? FileRecipe.read(input)) == nil)
        }
        try Data().write(to: file)
        let empty = try plugin.calculate(file) { _ in }
        precondition(empty == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }
}
