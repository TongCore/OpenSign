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
