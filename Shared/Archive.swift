import Foundation

struct Recording: Codable {
    let game: Game
    let report: Report
}

enum Archive {
    static func directory() throws -> URL {
        #if os(macOS)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("JifengTests-\(ProcessInfo.processInfo.processIdentifier)",isDirectory:true)
        #else
        var folder = URL.applicationSupportDirectory.appendingPathComponent("RallyLocal",isDirectory:true)
        #endif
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
    static func receive(_ file: URL, name: String?) throws -> UUID {
        let r = try read(file)
        guard name == r.game.id.uuidString+".json",
              r.game.start == r.report.start, r.game.end == r.report.end, r.game.start < r.game.end else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try save(r)
        let check = try read(url(r.game.id))
        guard check.game.id == r.game.id, check.report.beats.count == r.report.beats.count,
              check.report.strokes?.count == r.report.strokes?.count,
              check.report.burns.count == r.report.burns.count else { throw CocoaError(.fileReadCorruptFile) }
        return r.game.id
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

struct LocalSummary {
    var games = [Game]()
    var today = CourtStats()
    var latest: CourtStats?
    var sessions = [UUID:CourtStats]()
    static func load(_ date: Date) async throws -> LocalSummary {
        try await Task.detached(priority:.userInitiated) {
            var result = LocalSummary()
            var last = Date.distantPast
            for file in try Archive.files() {
                let recording = try Archive.read(file)
                result.games.append(recording.game)
                result.sessions[recording.game.id] = CourtStats.single(recording.report.total,motion:recording.report.strokes != nil)
                result.today.include(recording.report,on:date)
                if recording.game.end > last {
                    last = recording.game.end
                    result.latest = CourtStats.single(recording.report.total,motion:recording.report.strokes != nil)
                }
            }
            result.games.sort { $0.start > $1.start }
            return result
        }.value
    }
}
