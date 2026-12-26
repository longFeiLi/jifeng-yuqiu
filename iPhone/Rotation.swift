import SwiftUI
import JavaScriptCore

enum DrawMode: String, Codable, CaseIterable {
    case singles, rotation, fixed = "fixed_team", ab = "ab_group", mixed = "mixed_match"
    var label: String {
        switch self {
        case .singles: return "单打轮转"
        case .rotation: return "多人轮转"
        case .fixed: return "固定搭档"
        case .ab: return "AB 对位赛"
        case .mixed: return "A+B 匹配赛"
        }
    }
}

struct DrawPlayer: Codable {
    var name, gender, group: String
}

// Mirrors the mini program's utils/relay.js, with plain lists for manual entry.
enum Relay {
    static func entries(_ text: String, pairs: Bool = false) -> [String] {
        let prefix = #"^\s*\d+[.．、)）]\s*"#
        let lines = text.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in:.whitespaces) }
        let numbered = lines.filter { $0.range(of:prefix,options:.regularExpression) != nil }
        return (numbered.isEmpty ? lines : numbered).flatMap { line -> [String] in
            let row = line.replacingOccurrences(of:prefix,with:"",options:.regularExpression)
                .replacingOccurrences(of:#"^【[^】]*】\s*"#,with:"",options:.regularExpression)
            if row.isEmpty || row.hasPrefix("#接龙") { return [] }
            return pairs ? [row] : row.components(separatedBy:CharacterSet(charactersIn:",，、;；"))
        }.map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
    }

    static func female(_ raw:String) -> Bool { raw.contains("🎀") || raw.hasSuffix(" 女") }
    static func clean(_ raw:String) -> String {
        raw.replacingOccurrences(of:"🌿",with:"").replacingOccurrences(of:"🎀",with:"")
            .replacingOccurrences(of:#"\s+[男女]$"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
            .trimmingCharacters(in:.whitespaces)
    }

    static func columns(_ text:String, mode:DrawMode) -> (String,String) {
        if mode == .ab || mode == .mixed {
            let headers = mode == .ab ? ["A组","A队","A","B组","B队","B"] : ["男生","男","A队男生","女生","女","B队女生"]
            var groups = ["",""]
            var index = 0
            var divided = false
            for line in text.split(whereSeparator: \.isNewline) {
                let key = line.uppercased().replacingOccurrences(of:#"[\s:：【】]"#,with:"",options:.regularExpression)
                if let position = headers.firstIndex(of:key), key.count > 1 || line.contains("：") || line.contains(":") {
                    index = position / 3
                    divided = true
                } else { groups[index] += String(line) + "\n" }
            }
            if divided {
                return (entries(groups[0]).joined(separator:"\n"),entries(groups[1]).joined(separator:"\n"))
            }
        }
        let rows = entries(text,pairs:mode == .fixed)
        if mode == .mixed {
            return (rows.filter { !female($0) }.map(clean).joined(separator:"\n"),
                    rows.filter(female).map(clean).joined(separator:"\n"))
        }
        return (rows.joined(separator:"\n"),"")
    }
}

struct DrawRules: Codable {
    var mode = DrawMode.rotation
    var courts = ["1"]
    var players = [DrawPlayer]()
    var rotationBatchCount: Int? = 2
    var fixedTeamScheduleType = "single"
    var avoidMaleVsFemale = true
    var preferMixedDoubles = true
    var preferNewPartner = true
    var preferNewOpponent = true

    static func parse(_ input: String) -> [String] {
        input.replacingOccurrences(of:"(?m)^[ \\t]*[0-9]+、[ \\t]*",with:"",options:.regularExpression)
            .components(separatedBy:CharacterSet(charactersIn:"\n\r,，、;；"))
            .map { $0.replacingOccurrences(of:"^\\s*[0-9]+[.．、)）]\\s*",with:"",options:.regularExpression).trimmingCharacters(in:.whitespaces) }
            .filter { !$0.isEmpty }
    }

    mutating func roster(_ first: String, _ second: String) throws {
        let a = Relay.entries(first), b = Relay.entries(second)
        var rows = [(String,String)]()
        switch mode {
        case .fixed:
            for line in Relay.entries(first,pairs:true) {
                let separators = CharacterSet(charactersIn:"/／+＋、,，")
                let pair = line.components(separatedBy:line.rangeOfCharacter(from:separators) == nil ? .whitespaces : separators)
                    .map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
                guard pair.count == 2 else { throw DrawError("每行填写一对固定搭档，用空格隔开") }
                rows += pair.map { ($0,"") }
            }
            if fixedTeamScheduleType == "group_knockout" {
                guard rows.count >= 8 else { throw DrawError("小组淘汰赛至少需要 4 队") }
                rotationBatchCount = nil
            }
        case .ab:
            guard a.count >= 2 && a.count == b.count else { throw DrawError("A、B 两组各至少 2 人，人数要相等") }
            rows = a.map{($0,"A")} + b.map{($0,"B")}
        case .mixed:
            guard min(a.count,b.count) >= 2 else { throw DrawError("混双至少需要 2 男 2 女") }
            rows = a.map{($0,"男")} + b.map{($0,"女")}
        default: rows = a.map{($0,"")}
        }
        let minimum = mode == .singles ? 2 : 4
        guard rows.count >= minimum else { throw DrawError("至少需要 \\(minimum) 人") }
        guard rows.count <= 100 else { throw DrawError("名单最多 100 人") }
        players = rows.map { raw, group in
            let name = Relay.clean(raw)
            let female = group == "女" || (group != "男" && Relay.female(raw))
            return DrawPlayer(name:name,gender:female ? "female":"male",group:group)
        }
        guard players.allSatisfy({ !$0.name.isEmpty }) else { throw DrawError("请补全姓名") }
        guard Set(players.map(\.name)).count == players.count else { throw DrawError("名单有重名，请加后缀区分") }
    }

    func schedule(source: String) throws -> [DrawMatch] {
        guard let context = JSContext() else { throw DrawError("排阵引擎未启动") }
        context.evaluateScript(source)
        let input = String(decoding:try JSONEncoder().encode(self),as:UTF8.self)
        let output = context.objectForKeyedSubscript("localSchedule")?.call(withArguments:[input])
        if let error = context.exception { throw DrawError(error.toString() ?? "排阵失败") }
        guard let json = output?.toString() else { throw DrawError("未生成对阵") }
        var matches = try JSONDecoder().decode([DrawMatch].self,from:Data(json.utf8))
        if mode == .fixed && fixedTeamScheduleType == "group_knockout" {
            matches.removeAll { !$0.stage.hasPrefix("group_") }
            let half = players.count / 4
            let rest = players.count / 2 - half
            let expected = half * (half-1)/2 + rest * (rest-1)/2
            guard matches.count == expected else {
                throw DrawError("小组赛超过排阵上限，请减少队伍")
            }
        }
        return matches
    }
}

struct DrawError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
struct DrawMatch: Codable {
    var round: Int
    var court: String
    var left,right: [Int]
    var stage: String
    var scores: [Int]?
    var finished: Bool?
    var started: Bool?
    var playing: Bool { !done && (started ?? score.contains(where: { $0 > 0 })) }
    var done: Bool { finished == true }
    var score: [Int] { scores ?? [0,0] }
    var winner: [Int] { score[0] > score[1] ? left : right }
    var phase: String {
        ["group_A":"A 组","group_B":"B 组","semifinal":"半决赛","final":"决赛","round_robin_2":"第二循环"][stage] ?? ""
    }
}
struct DrawRank {
    let ids:[Int]
    var played = 0, wins = 0, points = 0, lost = 0
    var net: Int { points-lost }
    var rate: Double { Double(wins)/Double(max(1,played)) }
}
struct DrawEvent: Codable, Identifiable {
    var id = UUID()
    var created = Date()
    var title: String
    var rules: DrawRules
    var matches: [DrawMatch]
    var complete: Bool { matches.allSatisfy(\.done) }
    func name(_ ids:[Int]) -> String { ids.map{ rules.players[$0].name }.joined(separator:" / ") }
    func standings(_ stage:String? = nil) -> [DrawRank] {
        let fixed = rules.mode == .fixed
        let units = stride(from:0,to:rules.players.count,by:fixed ? 2:1).map { fixed ? [$0,$0+1] : [$0] }
        let selected = matches.filter { stage == nil || $0.stage == stage }
        var ranks = units.compactMap { ids -> DrawRank? in
            var rank = DrawRank(ids:ids)
            for m in selected where m.done {
                let side = m.left.contains(ids[0]) ? 0 : 1
                if side == 1 && !m.right.contains(ids[0]) { continue }
                rank.played += 1
                rank.points += m.score[side]
                rank.lost += m.score[1-side]
                if m.score[side] > m.score[1-side] { rank.wins += 1 }
            }
            return stage != nil && rank.played == 0 ? nil : rank
        }
        ranks.sort {
            if $0.wins != $1.wins { return $0.wins > $1.wins }
            if $0.rate != $1.rate { return $0.rate > $1.rate }
            if $0.net != $1.net { return $0.net > $1.net }
            if $0.points != $1.points { return $0.points > $1.points }
            return $0.played > $1.played
        }
        return ranks
    }
    func canStart(_ match:DrawMatch) -> Bool {
        guard !match.done && !match.playing else { return false }
        let ids = Set(match.left + match.right)
        return !matches.contains { other in
            other.playing && (other.court == match.court || !ids.isDisjoint(with:other.left + other.right))
        }
    }
    mutating func advance() {
        guard complete, rules.mode == .fixed, rules.fixedTeamScheduleType == "group_knockout" else { return }
        let next = (matches.map(\.round).max() ?? 0)+1
        let semi = matches.filter { $0.stage == "semifinal" }
        if semi.isEmpty {
            let a = standings("group_A"), b = standings("group_B")
            guard a.count >= 2 && b.count >= 2 else { return }
            for i in 0...1 {
                matches.append(DrawMatch(round:next+i/rules.courts.count,court:rules.courts[i%rules.courts.count],left:a[i].ids,right:b[1-i].ids,stage:"semifinal"))
            }
        } else if semi.count == 2 && !matches.contains(where:{$0.stage=="final"}) {
            matches.append(DrawMatch(round:next,court:rules.courts[0],left:semi[0].winner,right:semi[1].winner,stage:"final"))
        }
    }
}

final class DrawStore: ObservableObject {
    @Published private(set) var events = [DrawEvent]()
    @Published var error: String?
    private let folder: URL
    init(folder:URL = URL.applicationSupportDirectory.appendingPathComponent("LocalRotations")) {
        self.folder = folder
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            var destination = folder
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try destination.setResourceValues(flags)
            for file in try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) where file.pathExtension == "draw" {
                do { events.append(try JSONDecoder().decode(DrawEvent.self,from:Data(contentsOf:file))) }
                catch { self.error = "部分轮转记录无法读取" }
            }
            events.sort { $0.created > $1.created }
        } catch { self.error = error.localizedDescription }
    }
    func url(_ id:UUID) -> URL { folder.appendingPathComponent(id.uuidString+".draw") }
    func save(_ event:DrawEvent) throws {
        try JSONEncoder().encode(event).write(to:url(event.id),options:.atomic)
        if let i = events.firstIndex(where:{$0.id == event.id}) { events[i] = event }
        else { events.insert(event,at:0) }
    }
    func delete(_ id:UUID) throws {
        try FileManager.default.removeItem(at:url(id))
        events.removeAll{$0.id == id}
    }
}

let primaryBlue = Color(red:0.145,green:0.388,blue:0.922)
let scoreRed = Color(red:1,green:0.255,blue:0.424)
let slate = Color(red:0.32,green:0.38,blue:0.46)
let courtWash = Color(red:0.957,green:0.969,blue:0.984)
let drawAction = LinearGradient(colors:[primaryBlue,Color(red:0.11,green:0.3,blue:0.84)],startPoint:.topLeading,endPoint:.bottomTrailing)

extension View {
    func courtPanel() -> some View {
        padding(15).background(.white,in:RoundedRectangle(cornerRadius:17))
            .shadow(color:.black.opacity(0.045),radius:6,y:3)
    }
    func compactTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}
struct ClubHeader: View {
    var category = "羽球训练"
    let title:String
    var body: some View {
        HStack(spacing:14) {
            Image("logo-jifeng").resizable().scaledToFit().frame(width:42,height:46).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:4) {
                Text("疾风俱乐部 · \(category)").font(.caption.bold()).foregroundStyle(primaryBlue)
                Text(title).font(.title3.bold())
            }
        }
    }
}

extension DrawMode: Identifiable {
    var id: String { rawValue }
    var defaultRounds: Int {
        switch self {
        case .singles: 4
        case .rotation: 2
        case .fixed: 0
        case .ab, .mixed: 1
        }
    }
    var summary: String {
        switch self {
        case .rotation: "4 人起 · 轮换搭档"
        case .singles: "2 人起 · 轮换对手"
        case .fixed: "2 队起 · 按队排名"
        case .ab: "每组 2 人起 · 对位"
        case .mixed: "男女各 2 人起"
        }
    }

}

private enum RotationRoute: Hashable {
    case history, event(UUID)
}

private let drawColumns = Array(repeating:GridItem(.flexible(minimum:0),spacing:12),count:2)

private struct RotationTile: View {
    let mode: DrawMode?
    var count = 0

    @ViewBuilder private var icon: some View {
        if let mode, mode != .singles {
            Image("mode-"+String(mode.rawValue.split(separator:"_")[0])).resizable()
        } else {
            Image(systemName:mode == nil ? "clock.arrow.circlepath" : "figure.badminton")
                .font(.title2.bold()).foregroundStyle(.white)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .background((mode == nil ? slate : Color.orange).gradient,in:RoundedRectangle(cornerRadius:12))
        }
    }
    var body: some View {
        Color.clear.aspectRatio(1,contentMode:.fit).overlay {
            VStack(alignment:.leading,spacing:4) {
                icon.frame(width:40,height:40)
                Spacer(minLength:0)
                Text(mode?.label ?? "我的球局").font(.headline.bold())
                Text(mode?.summary ?? "已保存 \(count) 场").font(.footnote).foregroundStyle(slate)
                HStack {
                    Text(mode == nil ? "查看记录" : "创建")
                    Spacer()
                    Image(systemName:"arrow.right")
                }.font(.footnote.bold()).foregroundStyle(primaryBlue)
            }.lineLimit(1).minimumScaleFactor(0.7).courtPanel()
        }.contentShape(Rectangle()).accessibilityElement(children:.combine)
    }
}
struct RotationHome: View {
    @StateObject private var store = DrawStore()
    @State private var path = [RotationRoute]()
    @State private var creating: DrawMode?
    @State private var removing: DrawEvent?


    var body: some View {
        NavigationStack(path:$path) {
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    ClubHeader(category:"羽球轮转",title:"迎风上场，痛快打一局")
                    if let current = store.events.first(where:{ !$0.complete }) {
                        NavigationLink(value:RotationRoute.event(current.id)) {
                            HStack {
                                Circle().fill(.green).frame(width:8,height:8)
                                Text("正在进行").font(.caption.bold()).foregroundStyle(.green)
                                Text(current.title).font(.subheadline.bold()).lineLimit(1)
                                Spacer()
                                Text("进入计分").font(.footnote.bold()).foregroundStyle(primaryBlue)
                                Image(systemName:"chevron.right").font(.caption)
                            }.courtPanel()
                        }.buttonStyle(.plain)
                    }
                    HStack {
                        Text("创建球局").font(.title2.bold())
                        Spacer()
                        Text("选择赛制").font(.subheadline).foregroundStyle(slate)
                    }
                    LazyVGrid(columns:drawColumns,spacing:14) {
                        ForEach(DrawMode.allCases,id:\.self) { mode in
                            Button { creating = mode } label: {
                                RotationTile(mode:mode)
                            }.buttonStyle(.plain)
                        }
                        NavigationLink(value:RotationRoute.history) {
                            RotationTile(mode:nil,count:store.events.count)
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal,22).padding(.vertical,8).frame(maxWidth:560)
            }.background(courtWash.ignoresSafeArea())
            .navigationDestination(for:RotationRoute.self) { route in
                switch route {
                case .history:
                    ScrollView {
                        LazyVStack(spacing:12) {
                            if store.events.isEmpty {
                                ContentUnavailableView("还没有球局",systemImage:"calendar",description:Text("返回轮转页选择模式，生成对阵后即可在这里查看。"))
                            }
                            ForEach(store.events) { event in eventCard(event) }
                            Text("球局仅保存在本机，不参与训练记录的导入导出。")
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(20)
                    }.background(courtWash.ignoresSafeArea()).navigationTitle("我的球局").tint(primaryBlue)
                case .event(let id):
                    if let event = store.events.first(where:{$0.id == id}) {
                        DrawDetails(store:store,original:event)
                    }
                }
            }
            .sheet(item:$creating) { mode in
                DrawSetup(mode:mode) { event in
                    try store.save(event)
                    creating = nil
                    path.append(.event(event.id))
                }
            }
            .alert("删除这场轮转？",isPresented:Binding(get:{removing != nil},set:{if !$0 { removing = nil }}),presenting:removing) { event in
                Button("删除",role:.destructive) {
                    do { try store.delete(event.id) } catch { store.error = error.localizedDescription }
                }
                Button("取消",role:.cancel) {}
            } message: { event in Text("将永久删除「\(event.title)」的名单、对阵和比分。") }
            .alert("本地存储",isPresented:Binding(get:{store.error != nil},set:{_ in store.error = nil})) {
                Button("知道了") {}
            } message: { Text(store.error ?? "") }
        }
    }
    private func eventCard(_ event:DrawEvent) -> some View {
        let finished = event.matches.filter(\.done).count
        return HStack {
            NavigationLink(value:RotationRoute.event(event.id)) {
                VStack(alignment:.leading,spacing:7) {
                    Text(event.title).font(.headline)
                    Text("\(event.rules.mode.label) · \(event.rules.players.count) 人 · 已完成 \(finished)/\(event.matches.count) 局")
                        .font(.subheadline)
                    ProgressView(value:Double(finished),total:Double(max(1,event.matches.count)))
                    Text(event.created.formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button(role:.destructive) { removing = event } label: {
                Image(systemName:"trash").frame(width:44,height:44)
            }.accessibilityLabel("删除\(event.title)")
        }.courtPanel()
    }

}

private struct DrawSetup: View {
    let save: (DrawEvent) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var rules: DrawRules
    init(mode:DrawMode,save:@escaping (DrawEvent) throws -> Void) {
        self.save = save
        _rules = State(initialValue:DrawRules(mode:mode))
        _rounds = State(initialValue:mode.defaultRounds)
    }
    @State private var title = ""
    @State private var first = ""
    @State private var second = ""
    @State private var courts = "1"
    @State private var rounds: Int
    @State private var busy = false
    @State private var issue: String?
    private var mode: DrawMode { rules.mode }
    @FocusState private var editing: Bool
    @State private var expanded = false
    @State private var previous: [String]?
    private var split: Bool { mode == .ab || mode == .mixed }
    private var hint:String {
        switch mode {
        case .ab: "可用「A组」「B组」分行标记。两组人数相同，同一行互为对手。"
        case .mixed: "粘贴整段接龙，按 🌿 男、🎀 女分栏。未标记按男生处理，可手动调整。"
        case .fixed: "每行一队，例如 1. 小林🌿 + 阿南🎀，也支持空格或全角＋。"
        default: "每行一人，支持微信接龙。🌿 男、🎀 女，未标记按男生处理。"
        }
    }
    private var summary:String {
        let a = Relay.entries(first,pairs:mode == .fixed).count
        let b = Relay.entries(second).count
        if mode == .fixed { return "\(a) 队" }
        if split { return mode == .mixed ? "男 \(a) · 女 \(b)" : "A 组 \(a) · B 组 \(b)" }
        return "\(a) 人"
    }

    private func paste(_ text:String) {
        let (a,b) = Relay.columns(text,mode:mode)
        guard !a.isEmpty || !b.isEmpty else { issue = "没有识别到名单，请检查接龙内容"; return }
        previous = [first,second]
        first = a
        second = b
        editing = false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    VStack(alignment:.leading,spacing:14) {
                        HStack {
                            Label("接龙名单",systemImage:"person.2.fill").font(.headline)
                            Spacer()
                            Text(summary).font(.subheadline.bold()).foregroundStyle(primaryBlue)
                        }
                        HStack {
                            PasteButton(payloadType:String.self) { values in
                                paste(values.joined(separator:"\n"))
                            }.tint(primaryBlue).controlSize(.large)
                            Text(split ? "完整接龙并分栏" : "完整接龙").font(.subheadline)
                            Spacer()
                            if let previous {
                                Button("撤销") {
                                    first = previous[0]
                                    second = previous[1]
                                    self.previous = nil
                                }.font(.subheadline)
                            }
                        }
                        Text(hint).font(.subheadline).foregroundStyle(.secondary)
                        HStack(alignment:.top,spacing:10) {
                            names(mode == .ab ? "A 组" : mode == .mixed ? "男生" : mode == .fixed ? "搭档名单" : "参赛名单",$first)
                            if split { names(mode == .ab ? "B 组" : "女生",$second) }
                        }
                    }.courtPanel()
                    DisclosureGroup("球局设置",isExpanded:$expanded) {
                        VStack(alignment:.leading,spacing:14) {
                            TextField("球局名称（可选）",text:$title).focused($editing)
                            LabeledContent("场地编号") {
                                TextField("如 1、2、3",text:$courts).multilineTextAlignment(.trailing).focused($editing)
                            }
                            Text("1–6 块场地，多个编号用逗号隔开").font(.caption).foregroundStyle(.secondary)
                            if mode == .fixed {
                                Picker("赛制",selection:$rules.fixedTeamScheduleType) {
                                    Text("单循环").tag("single")
                                    Text("双循环").tag("double")
                                    Text("小组淘汰").tag("group_knockout")
                                }
                            }
                            if mode != .fixed || rules.fixedTeamScheduleType != "group_knockout" {
                                Stepper(rounds == 0 ? "完整赛制" : "轮数  \(rounds)",value:$rounds,in:(mode == .fixed ? 0:1)...50)
                            }
                            if mode == .rotation {
                                Toggle("避免男双对女双",isOn:$rules.avoidMaleVsFemale)
                                Toggle("优先混双",isOn:$rules.preferMixedDoubles)
                                Toggle("优先新搭档",isOn:$rules.preferNewPartner)
                                Toggle("优先新对手",isOn:$rules.preferNewOpponent)
                            }
                        }.padding(.top,14)
                    }.courtPanel()
                }.padding(.horizontal,18).padding(.vertical,10)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge:.bottom) {
                Button(action:generate) {
                    Label(busy ? "排阵中…" : "开始对局",systemImage:"play.fill")
                        .font(.headline).frame(maxWidth:.infinity).padding().foregroundStyle(.white)
                        .background(drawAction,in:RoundedRectangle(cornerRadius:18))
                }.buttonStyle(.plain).padding(.horizontal,18).padding(.vertical,8)
            }
            .background(courtWash.ignoresSafeArea()).navigationTitle(mode.label).compactTitle().tint(primaryBlue)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                if editing {
                    ToolbarItem(placement:.confirmationAction) { Button("完成") { editing = false } }
                }
            }
            .disabled(busy).interactiveDismissDisabled(busy)
            .alert("无法排阵",isPresented:Binding(get:{issue != nil},set:{_ in issue = nil})) {
                Button("修改") {}
            } message: { Text(issue ?? "") }
        }
        #if os(macOS)
        .frame(minWidth:410,minHeight:600)
        #endif
    }
    func names(_ label:String,_ binding:Binding<String>) -> some View {
        VStack(alignment:.leading) {
            Text(label).font(.subheadline.bold())
            TextEditor(text:binding).focused($editing).frame(height:180)
                .scrollContentBackground(.hidden).padding(6)
                .background(primaryBlue.opacity(0.055),in:RoundedRectangle(cornerRadius:12))
                .autocorrectionDisabled()
        }
    }
    func generate() {
        editing = false
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                var config = rules
                config.courts = DrawRules.parse(courts.replacingOccurrences(of:"、",with:","))
                guard (1...6).contains(config.courts.count), Set(config.courts).count == config.courts.count else { throw DrawError("请填 1–6 个不同的场地编号") }
                config.rotationBatchCount = rounds == 0 ? nil : rounds
                let autoSplit = split && second.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
                let (a,b) = autoSplit ? Relay.columns(first,mode:mode) : (first,second)
                try config.roster(a,b)
                guard let url = Bundle.main.url(forResource:"schedule",withExtension:"js",subdirectory:"Rotation") else { throw DrawError("缺少本地排阵文件") }
                let input = config
                let matches = try await Task.detached { try input.schedule(source:String(contentsOf:url,encoding:.utf8)) }.value
                guard !matches.isEmpty else { throw DrawError("没有生成对阵，请检查名单和场地") }
                let name = title.trimmingCharacters(in:.whitespacesAndNewlines)
                try save(DrawEvent(title:name.isEmpty ? mode.label : name,rules:config,matches:matches))
            } catch { issue = error.localizedDescription }
        }
    }
}

private enum MatchFilter:String,CaseIterable {
    case all = "全部", pending = "未开赛", available = "可开赛", live = "进行中", done = "已结束"
    func includes(_ m:DrawMatch,in event:DrawEvent) -> Bool {
        switch self {
        case .all: true
        case .pending: !m.playing && !m.done
        case .available: event.canStart(m)
        case .live: m.playing
        case .done: m.done
        }
    }
}

private struct PlayerBadge:View {
    let player:DrawPlayer
    var selected = false
    var body:some View {
        let female = player.gender == "female"
        let color = female ? Color.pink : primaryBlue
        Text(String(player.name.prefix(1))).font(.subheadline.bold())
            .foregroundStyle(selected ? .white : color).frame(width:32,height:32)
            .background(selected ? color : color.opacity(0.11),in:Circle())
            .overlay(alignment:.bottomTrailing) {
                Text(selected ? "✓" : female ? "♀" : "♂").font(.system(size:10,weight:.bold))
                    .foregroundStyle(.white).frame(width:14,height:14).background(color,in:Circle()).offset(x:3,y:2)
            }.accessibilityHidden(true)
    }
}

private struct DrawDetails: View {
    @ObservedObject var store:DrawStore
    let original:DrawEvent
    var event:DrawEvent { store.events.first(where:{$0.id == original.id}) ?? original }
    @State private var tab = 1
    @State private var filter = MatchFilter.all
    @State private var selected = Set<Int>()
    @State private var expanded = false
    @State private var editing:ScoreTarget?
    @State private var issue:String?
    private struct ScoreTarget:Identifiable { let id:Int }
    private var progress:String { "\(event.matches.filter(\.done).count)/\(event.matches.count)" }
    var body:some View {
        VStack(spacing:10) {
            HStack(spacing:0) {
                ForEach(0..<3,id:\.self) { index in
                    Button { tab = index } label: {
                        VStack(spacing:8) {
                            Text(["报名信息 \(event.rules.players.count)","对局计分 \(progress)","比赛成绩"][index])
                                .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
                            Capsule().fill(tab == index ? scoreRed : .clear).frame(width:30,height:3)
                        }.padding(.top,12).frame(maxWidth:.infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(tab == index ? .isSelected : [])
                }
            }.background(.white)
            if tab == 1 { query.padding(.horizontal,12) }
            ScrollView {
                LazyVStack(spacing:12) {
                    if tab == 0 { roster }
                    else if tab == 2 { ranking }
                    else {
                        let visible = event.matches.indices.filter { index in
                            let match = event.matches[index]
                            return filter.includes(match,in:event) && (selected.isEmpty || !selected.isDisjoint(with:match.left + match.right))
                        }
                        if visible.isEmpty { Text("当前筛选没有对局").foregroundStyle(slate).padding() }
                        ForEach(visible,id:\.self) { i in matchCard(i) }
                    }
                }.padding(.horizontal,12).padding(.bottom,16)
            }.id(tab)
        }.background(courtWash.ignoresSafeArea()).navigationTitle(event.title).compactTitle().tint(primaryBlue)
        .sheet(item:$editing) { target in
            ScoreEditor(event:event,index:target.id) { scores,finished in
                try record(target.id,scores,finished)
                if finished { editing = nil }
                if finished && filter != .all { filter = .done }
            }
        }
        .alert("计分提示",isPresented:Binding(get:{issue != nil},set:{_ in issue = nil})) { Button("确定") {} } message:{Text(issue ?? "")}
    }

    private var query:some View {
        VStack(spacing:12) {
            HStack {
                Button { expanded.toggle() } label: {
                    Label("筛选",systemImage:"slider.horizontal.3").font(.subheadline.bold())
                }
                if !selected.isEmpty { Button("清除 \(selected.count)") { selected.removeAll() }.font(.caption) }
                Spacer()
                ProgressView(value:Double(event.matches.filter(\.done).count),total:Double(max(1,event.matches.count))).frame(maxWidth:110)
                Text(progress+" 场").font(.caption.bold()).foregroundStyle(slate)
            }
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:6) {
                    ForEach(MatchFilter.allCases,id:\.self) { option in
                        let count = event.matches.filter { option.includes($0,in:event) }.count
                        Button { filter = option } label: {
                            Text("\(option.rawValue) \(count)").font(.caption.bold()).padding(.horizontal,10).padding(.vertical,8)
                                .foregroundStyle(filter == option ? .white : primaryBlue)
                                .background(filter == option ? primaryBlue : primaryBlue.opacity(0.075),in:Capsule())
                        }.buttonStyle(.plain)
                    }
                }
            }
            if expanded {
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:16) {
                        ForEach(event.rules.players.indices,id:\.self) { id in
                            Button { toggle(id) } label: {
                                VStack {
                                    PlayerBadge(player:event.rules.players[id],selected:selected.contains(id))
                                    Text(event.rules.players[id].name).font(.caption)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }.courtPanel()
    }

    private func toggle(_ id:Int) {
        if !selected.insert(id).inserted { selected.remove(id) }
    }
    private var roster:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(event.rules.mode.label).font(.headline)
            Text("场地 \(event.rules.courts.joined(separator:"、")) · \(event.rules.players.count) 人").font(.subheadline).foregroundStyle(slate)
            ForEach(event.rules.players.indices,id:\.self) { i in
                let player = event.rules.players[i]
                HStack {
                    Text("\(i+1)").foregroundStyle(slate).frame(width:28)
                    PlayerBadge(player:player)
                    Text(player.name).bold()
                    Spacer()
                    Text(event.rules.mode == .fixed ? "第 \(i/2+1) 队" : player.group).foregroundStyle(primaryBlue)
                }.padding(8).background(courtWash,in:RoundedRectangle(cornerRadius:12))
            }
        }.courtPanel()
    }

    private var ranking:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("成绩排行").font(.title3.bold())
            Text("按胜局、胜率和净胜分排序").font(.caption).foregroundStyle(slate)
            HStack {
                Text("排名").frame(width:34)
                Text(event.rules.mode == .fixed ? "组合" : "球员")
                Spacer()
                Text("胜局").frame(width:40)
                Text("净胜分").frame(width:50)
            }.font(.caption.bold()).foregroundStyle(slate)
            ForEach(Array(event.standings().enumerated()),id:\.offset) { i,rank in
                Divider()
                HStack {
                    Text("\(i+1)").bold().frame(width:32,height:32)
                        .background(i < 3 && rank.played > 0 ? [Color.yellow,.gray,.orange][i].opacity(0.24) : courtWash,in:Circle())
                    VStack(alignment:.leading,spacing:5) {
                        ForEach(rank.ids,id:\.self) { id in
                            HStack {
                                PlayerBadge(player:event.rules.players[id])
                                Text(event.rules.players[id].name).font(.subheadline.bold())
                            }
                        }
                        Text("\(rank.played) 场 · 胜率 \(Int((rank.rate*100).rounded()))% · 得分 \(rank.points)").font(.caption2).foregroundStyle(slate)
                    }
                    Spacer()
                    Text("\(rank.wins)").bold().foregroundStyle(primaryBlue).frame(width:40)
                    Text("\(rank.net)").bold().frame(width:50)
                }
            }
        }.courtPanel()
    }

    private func team(_ ids:[Int],right:Bool) -> some View {
        VStack(spacing:12) {
            ForEach(ids,id:\.self) { id in
                let player = event.rules.players[id]
                let badge = PlayerBadge(player:player,selected:selected.contains(id))
                Button { toggle(id) } label: {
                    HStack(spacing:7) {
                        if !right { badge }
                        Text(player.name).font(.subheadline.bold()).lineLimit(2).minimumScaleFactor(0.75)
                        if right { badge }
                    }.frame(maxWidth:.infinity,alignment:right ? .trailing : .leading)
                }.buttonStyle(.plain).accessibilityHint("筛选这位球友的对局")
            }
        }.frame(maxWidth:.infinity)
    }

    private func matchCard(_ i:Int) -> some View {
        let m = event.matches[i]
        let available = event.canStart(m)
        let stateColor = m.done ? slate : m.playing ? Color(red:0.06,green:0.49,blue:0.3) : available ? primaryBlue : .orange
        return VStack(spacing:12) {
            HStack {
                Text("第 \(i+1) 局").font(.headline)
                Text("·  \(m.court) 号场  \(m.phase)").font(.subheadline).foregroundStyle(slate)
                Spacer()
                #if os(iOS)
                NavigationLink {
                    VideoHome(match:MatchRef(event:event.id,index:i))
                } label: {
                    Image(systemName:"video.fill").foregroundStyle(primaryBlue).frame(width:36,height:36)
                }.accessibilityLabel("第 \(i+1) 局视频")
                #endif
                Text(m.done ? "已结束" : m.playing ? "进行中" : available ? "可开赛" : "等待")
                    .font(.caption.bold()).foregroundStyle(stateColor).padding(.horizontal,9).padding(.vertical,5)
                    .background(stateColor.opacity(0.1),in:Capsule())
            }
            HStack(spacing:6) {
                team(m.left,right:false)
                Button { editing = ScoreTarget(id:i) } label: {
                    VStack(spacing:4) {
                        HStack(spacing:4) {
                            Text("\(m.score[0])").foregroundStyle(scoreRed)
                            Text(":").foregroundStyle(slate.opacity(0.5))
                            Text("\(m.score[1])").foregroundStyle(primaryBlue)
                        }.font(.system(size:30,weight:.heavy,design:.rounded)).lineLimit(1).minimumScaleFactor(0.55)
                        Text("净胜 \(m.score[0]-m.score[1])").font(.caption).foregroundStyle(slate)
                    }.frame(width:94)
                }.buttonStyle(.plain).accessibilityHint("修改比分")
                team(m.right,right:true)
            }
            Divider()
            HStack {
                Text("第 \(m.round) 轮").font(.caption).foregroundStyle(slate)
                Spacer()
                if !m.playing && !m.done {
                    Button("开始比赛") {
                        do { try record(i,m.score,false) }
                        catch { issue = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).foregroundStyle(.white).disabled(!available)
                }
                Button(m.done ? "改比分":"计分") { editing = ScoreTarget(id:i) }
                    .buttonStyle(.bordered).foregroundStyle(primaryBlue)
            }.font(.subheadline.bold()).buttonBorderShape(.capsule)
        }.courtPanel()
    }

    private func record(_ i:Int,_ scores:[Int],_ finish:Bool) throws {
        var next = event
        guard finish || next.matches[i].playing || next.canStart(next.matches[i]) else { throw DrawError("球员或场地正在比赛中") }
        guard !finish || scores[0] != scores[1] else { throw DrawError("请先决出胜负") }
        next.matches[i].scores = scores
        next.matches[i].started = true
        next.matches[i].finished = finish
        next.advance()
        try store.save(next)
    }
}

private struct ScoreEditor:View {
    let event:DrawEvent
    let index:Int
    let save:([Int],Bool) throws -> Void
    @State private var fields:[String]
    @State private var issue:String?
    init(event:DrawEvent,index:Int,save:@escaping ([Int],Bool) throws -> Void) {
        self.event = event
        self.index = index
        self.save = save
        _fields = State(initialValue:event.matches[index].score.map { String($0) })
    }
    private var match:DrawMatch { event.matches[index] }
    var body:some View {
        ScrollView {
            VStack(spacing:20) {
                Text(match.done ? "修改总比分" : "记录总比分").font(.title2.bold())
                Text("第 \(match.round) 轮 · \(match.court) 号场  \(match.phase) · 净胜 \(match.score[0]-match.score[1])")
                    .font(.caption).foregroundStyle(slate)
                let active = Set(event.matches.filter{$0.round == match.round}.flatMap{$0.left+$0.right})
                let rest = event.rules.players.indices.filter{!active.contains($0)}
                if !rest.isEmpty { Text("轮空 · "+event.name(rest)).font(.caption).foregroundStyle(slate) }
                HStack {
                    side(0,scoreRed)
                    Text(":").font(.title.bold())
                    side(1,primaryBlue)
                }
                if (match.stage.hasPrefix("group_") && event.matches.contains(where:{$0.stage == "semifinal"})) ||
                    (match.stage == "semifinal" && event.matches.contains(where:{$0.stage == "final"})) {
                    Text("后续对阵已生成。修改比分只更新成绩，不会改变已排好的晋级名单。").font(.caption).foregroundStyle(.orange)
                }
                if match.playing {
                    Text("加减分自动保存，输入总比分后可直接完赛。").font(.caption).foregroundStyle(slate)
                }
                if let issue { Text(issue).font(.callout).foregroundStyle(.red) }
                HStack {
                    Button(match.playing ? "关闭" : "取消") { dismiss() }.buttonStyle(.bordered)
                    Button(match.done ? "保存修改" : "保存并结束本局") { submit(true) }.buttonStyle(.borderedProminent).foregroundStyle(.white)
                }.controlSize(.large).buttonBorderShape(.capsule)
            }.padding(22)
        }.presentationDetents([.medium,.large]).presentationDragIndicator(.visible).tint(primaryBlue)
        #if os(macOS)
        .frame(width:420,height:380)
        #endif
    }
    @Environment(\.dismiss) private var dismiss
    private func side(_ n:Int,_ color:Color) -> some View {
        VStack(spacing:12) {
            Text(event.name(n == 0 ? match.left : match.right)).font(.subheadline.bold()).lineLimit(2)
            TextField("0",text:$fields[n])
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .font(.system(size:40,weight:.heavy,design:.rounded)).foregroundStyle(color)
                .multilineTextAlignment(.center).padding(10).background(color.opacity(0.08),in:RoundedRectangle(cornerRadius:14))
            HStack {
                ForEach([-1,1],id:\.self) { delta in
                    Button {
                        guard let value = Int(fields[n]), (0...999).contains(value) else {
                            issue = "请先输入有效比分"
                            return
                        }
                        fields[n] = String(min(999,max(0,value+delta)))
                        if match.playing { submit(false) }
                    } label: {
                        Image(systemName:delta < 0 ? "minus.circle":"plus.circle.fill").font(.title).frame(width:44,height:44)
                    }.buttonStyle(.plain).foregroundStyle(color)
                }
            }
        }
    }
    private func submit(_ finish:Bool) {
        let scores = fields.compactMap(Int.init)
        guard scores.count == 2 && scores.allSatisfy({ (0...999).contains($0) }) else { issue = "请输入 0 到 999 的整数比分"; return }
        do { try save(scores,finish); issue = nil } catch { issue = error.localizedDescription }
    }
}
