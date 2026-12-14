import Foundation

struct Recording: Codable {
    let game: Game
    let report: Report
}

enum Archive {
    static func directory() throws -> URL {
        var folder = URL.applicationSupportDirectory.appendingPathComponent("RallyLocal",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        #if !os(macOS)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        #endif
        return folder
    }
    static func url(_ id: UUID) throws -> URL {
        try directory().appendingPathComponent(id.uuidString+".json")
    }
    static func draft() throws -> URL { try directory().appendingPathComponent("current.partial") }
    static func save(_ r: Recording, temporary: Bool = false) throws {
        let destination = try temporary ? draft() : url(r.game.id)
        let data = try JSONEncoder().encode(r)
        #if os(macOS)
        try data.write(to:destination,options:.atomic)
        #else
        try data.write(to:destination,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        #endif
    }
    static func read(_ file: URL) throws -> Recording {
        try JSONDecoder().decode(Recording.self,from:Data(contentsOf:file))
    }
    static func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at:directory(),includingPropertiesForKeys:nil).filter{$0.pathExtension == "json"}
    }
}

extension Archive {
    static func courtURL(_ id: UUID) throws -> URL {
        try directory().appendingPathComponent(id.uuidString+".court")
    }
    static func court(_ id: UUID) -> String {
        (try? String(contentsOf:courtURL(id),encoding:.utf8)) ?? ""
    }
    static func setCourt(_ id: UUID, _ name: String) throws {
        try name.write(to:courtURL(id),atomically:true,encoding:.utf8)
    }
}
