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
