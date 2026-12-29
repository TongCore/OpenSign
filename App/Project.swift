import Foundation

struct Project: Codable, Identifiable {
    static let base = Job.fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Projects")
    let id: UUID
    var name: String
    var identifier: String
    let version: String
    var output: String
    var compress: Bool
    var identityID: String?
    var folder: URL { Self.base.appendingPathComponent(id.uuidString) }
    var source: URL { folder.appendingPathComponent("Original.ipa") }

    static func all() throws -> [Project] {
        try Job.fm.createDirectory(at: base, withIntermediateDirectories: true)
        return try Job.fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil).compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("project.json")),
                  let item = try? JSONDecoder().decode(Project.self, from: data),
                  item.id.uuidString == dir.lastPathComponent else { return nil }
            return item
        }
    }

    func save() throws {
        try JSONEncoder().encode(self).write(to: folder.appendingPathComponent("project.json"), options: .atomic)
    }

    static func create(_ url: URL) throws -> (Job, Project) {
        var job = Job()
        var item = Project(id: UUID(), name: "", identifier: "", version: "", output: "", compress: true)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            try Job.fm.createDirectory(at: item.folder, withIntermediateDirectories: true)
            try Job.fm.copyItem(at: url, to: item.source)
            try job.load(item.source, kind: "ipa")
            item = Project(id: item.id, name: job.name, identifier: job.identifier, version: job.version,
                           output: job.identifier + "-signed", compress: true)
            try item.save()
            return (job, item)
        } catch {
            try? Job.fm.removeItem(at: item.folder)
            try? Job.fm.removeItem(at: job.folder)
            throw error
        }
    }

    func open() throws -> Job {
        var job = Job()
        do { try job.load(source, kind: "ipa") }
        catch { try? Job.fm.removeItem(at: job.folder); throw error }
        job.name = name
        job.identifier = identifier
        return job
    }
}
