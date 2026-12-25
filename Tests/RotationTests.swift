import Foundation
@main struct RotationTests {
    static func main() throws {
        let source = try String(contentsOfFile:"iPhone/Rotation/schedule.js",encoding:.utf8)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DrawStore(folder:dir)
        for mode in DrawMode.allCases {
            for type in mode == .fixed ? ["single","double","group_knockout"] : ["single"] {
                var rules = DrawRules()
                rules.mode = mode
                rules.courts = ["6","8"]
                rules.fixedTeamScheduleType = type
                rules.rotationBatchCount = mode == .fixed ? nil : 2
                let roster = mode == .fixed ? "A B\nC D\nE F\nG H" : mode == .rotation ? "A,B,C,D,E,F,G,H" : "A,B,C,D"
                try rules.roster(roster,"E,F,G,H")
                let matches = try rules.schedule(source:source)
                assert(!matches.isEmpty)
                for m in matches {
                    assert(rules.courts.contains(m.court))
                    assert(m.left.count == (mode == .singles ? 1 : 2))
                    if mode == .ab { assert(m.left.map{$0+4} == m.right) }
                    if mode == .mixed {
                        for team in [m.left,m.right] { assert(team.filter{$0<4}.count==1) }
                    }
                }
                if mode == .fixed { assert(matches.count == (type=="single" ? 6 : type=="double" ? 12 : 2)) }
                var event = DrawEvent(title:"测试",rules:rules,matches:matches)
                try store.save(event)
                repeat {
                    for i in event.matches.indices where !event.matches[i].done {
                        event.matches[i].scores = [21,15]
                        event.matches[i].finished = true
                    }
                    event.advance()
                } while !event.complete
                if type=="group_knockout" { assert(event.matches.count == 5 && event.matches.last?.stage == "final") }
                assert(event.standings().first!.wins>0)
                try store.save(event)
                let restored = DrawStore(folder:dir)
                assert(restored.events.count == 1 && restored.events[0].complete)
                try store.delete(event.id)
                assert(DrawStore(folder:dir).events.isEmpty)
                print("PASS",mode.label,type,event.matches.count)
            }
        }
    }
}
