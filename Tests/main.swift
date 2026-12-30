import Foundation

let manifest = "https://example.org/manifest?name=A%26B&fetchurl=http%3A%2F%2F127.0.0.1%3A8765%2Fapp.ipa"
let link = InstallPolicy.link(manifest)!
precondition(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.last?.value == manifest)
precondition(InstallPolicy.link("http://example.org/manifest") == nil)
precondition(InstallPolicy.bytes(nil, size: 10) == 0...9)
precondition(InstallPolicy.bytes("bytes=0-", size: 10) == 0...9)
precondition(InstallPolicy.bytes("bytes=-3", size: 10) == 7...9)
precondition(InstallPolicy.bytes("bytes=1-22", size: 10) == 1...9)
for invalid in ["bytes=9-8","bytes=10-","bytes=-0","bytes=0-1,3-5","bytes=xxx"] {
    precondition(InstallPolicy.bytes(invalid, size: 10) == nil)
}
var p: [String: Any] = ["ExpirationDate": Date.distantFuture, "Entitlements": ["application-identifier":"TEST.example.*"],"ProvisionedDevices":["fixture"]]
precondition(InstallPolicy.warning(p,identifier:"example.app") == nil)
precondition(InstallPolicy.warning(p,identifier:"examples.app") != nil)
p.removeValue(forKey:"ProvisionedDevices")
precondition(InstallPolicy.warning(p,identifier:"example.app") != nil)
p["ProvisionsAllDevices"] = true
precondition(InstallPolicy.warning(p,identifier:"example.app") == nil)
p["ExpirationDate"] = Date.distantPast
precondition(InstallPolicy.warning(p,identifier:"example.app") != nil)
print("Install policy checks passed")

precondition(InstallNodes.parse("") == [InstallNodes.standard])
precondition(InstallNodes.parse("https://one.example/\nhttps://one.example\nhttps://two.example:443") == ["https://one.example", "https://two.example:443"])
for bad in ["http://example.org", "https://a:b@example.org", "https://example.org/plist/", "https://example.org?q=1", "https://example.org:99999"] {
    precondition(InstallNodes.parse(bad).isEmpty)
}
let legacy = #"{"id":"12345678-1234-1234-1234-123456789ABC","name":"A","identifier":"org.test","version":"1","output":"test","compress":true}"#
var project = try JSONDecoder().decode(Project.self, from: Data(legacy.utf8))
precondition(project.identityID == nil)
project.identityID = UUID().uuidString
let restored = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
precondition(restored.identityID == project.identityID && restored.output == "test")
print("Node configuration and project migration checks passed")

func testPluginFiles() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let a = PluginStore(project: root.appendingPathComponent("A"))
    let b = PluginStore(project: root.appendingPathComponent("B"))
    for store in [a,b] { try fm.createDirectory(at: store.project, withIntermediateDirectories: true) }
    let file = root.appendingPathComponent("sample.dylib")
    try Data([1]).write(to: file)
    try a.add(file)
    do { try a.add(file); fatalError("duplicate") } catch PluginStore.Problem.duplicate {}
    do { try a.add(file.appendingPathExtension("txt")); fatalError("suffix") } catch PluginStore.Problem.invalid {}
    let copies = try PluginStore(project: a.project).files()
    let other = try b.files()
    precondition(copies.count == 1 && other.isEmpty)
    try a.remove(copies[0])
    let remaining = try a.files()
    precondition(remaining.isEmpty && fm.fileExists(atPath: file.path))
}
try testPluginFiles()

func testSharedCopies() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let library = PluginStore(project: root)
    let project = PluginStore(project: root.appendingPathComponent("Project"))
    try fm.createDirectory(at: project.project, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("test.DYLIB")
    try Data([42]).write(to: file)
    try library.add(file)
    let saved = try library.files()[0]
    try project.add(saved)
    try library.remove(saved)
    let copy = try project.files()[0]
    let data = try Data(contentsOf: copy)
    precondition(data == Data([42]))
    do { try library.remove(copy); fatalError("cross-store removal") } catch PluginStore.Problem.invalid {}
}
try testSharedCopies()

func testPickerCopies() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let store = PluginStore(project: root)
    for name in ["示例 (10).dylib", "Example.dylib"] {
        let picked = root.appendingPathComponent(name)
        try Data([12,34]).write(to: picked)
        try store.add(picked)
        try fm.removeItem(at: picked)
    }
    let saved = try store.files()
    precondition(saved.count == 2)
    for file in saved {
        let data = try Data(contentsOf: file)
        precondition(data == Data([12,34]))
    }
}
try testPickerCopies()

let iconInfo: [String: Any] = ["CFBundleIcons": ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["Logo60"]]]]
let iconFiles = ["icon.png", "Logo60@2x.png", "Logo60@3x.png", "Nested/Logo60.png", "Wallpaper.png"]
precondition(IconPolicy.candidates(info: iconInfo, files: iconFiles) == ["Logo60@3x.png", "Logo60@2x.png", "icon.png"])
precondition(IconPolicy.candidates(info: [:], files: ["Assets.car"]).isEmpty)
precondition(IconPolicy.candidates(info: ["CFBundleIconFile": "Old.png"], files: ["Old.png"]) == ["Old.png"])

func testStreamingPluginImport() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let store = PluginStore(project: root)
    let file = root.appendingPathComponent("multi.dylib")
    try Data().write(to: file)
    do { try store.add(file); fatalError("empty file") } catch PluginStore.Problem.empty {}
    let empty = try store.files()
    precondition(empty.isEmpty)
    let bytes = Data(repeating: 21, count: 1_050_007)
    try bytes.write(to: file)
    let link = root.appendingPathComponent("link.dylib")
    try fm.createSymbolicLink(at: link, withDestinationURL: file)
    do { try store.add(link); fatalError("symlink") } catch PluginStore.Problem.invalid {}
    try store.add(file)
    let saved = try store.files()
    let copy = try Data(contentsOf: saved[0])
    precondition(saved.count == 1 && copy == bytes)
}
try testStreamingPluginImport()
