import Foundation

struct Project: Codable, Identifiable {
    let id: UUID
    var name: String
    var identifier: String
    let version: String
    var output: String
    var compress: Bool
    var identityID: String?
}
