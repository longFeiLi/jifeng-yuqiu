import Foundation
@main struct RotationTests {
    static func main() throws {
        let relay = "#接龙\r\n周六羽毛球\n1. 【报名】小林🌿\n2、阿南🎀\n3.小王🌿\n4．小夏🎀\n请提前到场"
        var normal = DrawRules()
        try normal.roster(relay,"")
        assert(normal.players.map(\.name) == ["小林","阿南","小王","小夏"])
        assert(normal.players.map(\.gender) == ["male","female","male","female"])
        let mixed = Relay.columns(relay,mode:.mixed)
        assert(mixed.0 == "小林\n小王" && mixed.1 == "阿南\n小夏")
        var pairs = DrawRules(mode:.fixed)
        try pairs.roster("周六\n1. 张三🌿＋李四🎀\n2、王五 + 小夏🎀","")
        assert(pairs.players.map(\.name) == ["张三","李四","王五","小夏"])
        assert(pairs.players.last?.gender == "female")
        let ab = Relay.columns("A 组：\n1. 小林\n2. 小王\nB组\n1. 小夏\n2. 阿南",mode:.ab)
        assert(ab.0 == "小林\n小王" && ab.1 == "小夏\n阿南")
        do {
            try normal.roster("小林🌿,小林🎀,小夏,小王","")
            assertionFailure("重名未拦截")
        } catch is DrawError {}
        print("PASS 微信接龙、混双分栏、固定搭档、AB 分组、重名检查")
        let old = Data(#"{"round":1,"court":"1","left":[0],"right":[1],"stage":"","scores":[1,0]}"#.utf8)
        let existing = try JSONDecoder().decode(DrawMatch.self,from:old)
        assert(existing.playing)
        var live = DrawEvent(title:"场地测试",rules:normal,matches:[existing])
        let sameCourt = DrawMatch(round:2,court:"1",left:[2],right:[3],stage:"")
        let samePlayer = DrawMatch(round:2,court:"2",left:[1],right:[3],stage:"")
        let free = DrawMatch(round:2,court:"2",left:[2],right:[3],stage:"")
        assert(!live.canStart(sameCourt) && !live.canStart(samePlayer) && live.canStart(free))
        live.matches[0].finished = true
        assert(live.canStart(sameCourt) && live.canStart(samePlayer))
        live.matches[0].finished = false
        live.matches[0].scores = [0,0]
        live.matches[0].started = true
        let saved = try JSONEncoder().encode(live)
        let restoredGame = try JSONDecoder().decode(DrawEvent.self,from:saved)
        assert(restoredGame.matches[0].playing)
        print("PASS 旧比分、球员和场地冲突、完赛释放、开赛状态保存")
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
