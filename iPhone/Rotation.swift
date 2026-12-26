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

private let courtTeal = Color(red:0,green:0.44,blue:0.44)
private let courtWash = LinearGradient(colors:[Color(red:0.82,green:0.95,blue:0.97),Color(red:1,green:0.94,blue:0.94)],startPoint:.top,endPoint:.bottom)
private let drawAction = LinearGradient(colors:[Color(red:0.14,green:0.08,blue:0.25),.indigo],startPoint:.leading,endPoint:.trailing)

extension DrawMode: Identifiable {
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .singles: "figure.badminton"
        case .rotation: "arrow.triangle.2.circlepath"
        case .fixed: "person.2.fill"
        case .ab: "arrow.left.arrow.right"
        case .mixed: "person.2.badge.plus"
        }
    }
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
    var accent: Color {
        switch self {
        case .rotation: courtTeal
        case .singles: .indigo
        case .fixed: Color(red:0.82,green:0.39,blue:0.08)
        case .ab: .blue
        case .mixed: .pink
        }
    }
}

private enum RotationRoute: Hashable {
    case history, event(UUID)
}

private struct RotationTile: View {
    let mode: DrawMode?
    var count = 0
    private var color: Color { mode?.accent ?? courtTeal }
    var body: some View {
        Color.clear.aspectRatio(1,contentMode:.fit)
            .overlay {
                VStack(alignment:.leading,spacing:6) {
                    HStack(alignment:.top) {
                        Image(systemName:mode?.symbol ?? "clock.arrow.circlepath")
                            .font(.system(size:25,weight:.semibold))
                            .foregroundStyle(color)
                            .frame(width:48,height:48)
                            .background(color.opacity(0.12),in:RoundedRectangle(cornerRadius:16))
                        Spacer()
                        Image(systemName:"arrow.up.right").font(.subheadline.bold())
                            .foregroundStyle(color.opacity(0.8))
                    }
                    Spacer(minLength:0)
                    Text(mode?.label ?? "我的球局").font(.title3.bold())
                        .lineLimit(1).minimumScaleFactor(0.72)
                    Text(mode?.summary ?? "已保存 \(count) 场球局")
                        .font(.subheadline).foregroundStyle(Color(red:0.28,green:0.36,blue:0.43))
                        .lineLimit(2).minimumScaleFactor(0.8)
                }.padding(16)
            }
            .background(LinearGradient(colors:[.white,color.opacity(0.065)],startPoint:.topLeading,endPoint:.bottomTrailing))
            .background(.white)
            .clipShape(RoundedRectangle(cornerRadius:24))
            .overlay { RoundedRectangle(cornerRadius:24).strokeBorder(.white,lineWidth:1.5) }
            .shadow(color:color.opacity(0.07),radius:9,y:5)
            .contentShape(Rectangle())
            .accessibilityElement(children:.combine)
    }
}

struct RotationHome: View {
    @StateObject private var store = DrawStore()
    @State private var path = [RotationRoute]()
    @State private var creating: DrawMode?
    @State private var removing: DrawEvent?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack(path:$path) {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    HStack {
                        Text("轮转").font(.largeTitle.bold())
                        Spacer()
                        Label("RALLY",systemImage:"figure.badminton")
                            .font(.headline).foregroundStyle(courtTeal)
                    }
                    Text("选择模式，新建球局").font(.subheadline.weight(.medium)).foregroundStyle(courtTeal)
                        .padding(.top,-12)
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:14),count:typeSize.isAccessibilitySize ? 1 : 2),spacing:14) {
                        ForEach(DrawMode.allCases,id:\.self) { mode in
                            Button { creating = mode } label: {
                                RotationTile(mode:mode)
                            }.buttonStyle(.plain)
                        }
                        NavigationLink(value:RotationRoute.history) {
                            RotationTile(mode:nil,count:store.events.count)
                        }.buttonStyle(.plain)
                    }
                }.padding(20).frame(maxWidth:560)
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
                    }.background(courtWash.ignoresSafeArea()).navigationTitle("我的球局")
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
        }.padding(16).background(.white.opacity(0.92),in:RoundedRectangle(cornerRadius:18))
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
                            Text(summary).font(.subheadline.bold()).foregroundStyle(courtTeal)
                        }
                        HStack {
                            PasteButton(payloadType:String.self) { values in
                                paste(values.joined(separator:"\n"))
                            }.tint(courtTeal).controlSize(.large)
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
                    }.padding(18).background(.white,in:RoundedRectangle(cornerRadius:22))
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
                    }.padding(18).background(.white,in:RoundedRectangle(cornerRadius:22))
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
            .background(courtWash.ignoresSafeArea()).navigationTitle(mode.label)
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
                .background(courtTeal.opacity(0.055),in:RoundedRectangle(cornerRadius:12))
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

private struct DrawDetails: View {
    @ObservedObject var store:DrawStore
    let original:DrawEvent
    var event:DrawEvent { store.events.first(where:{$0.id == original.id}) ?? original }
    @State private var filter = 0
    @State private var issue:String?
    var body: some View {
        VStack {
            Text("\(event.rules.mode.label) · \(event.rules.players.count) 人 · 已完成 \(event.matches.filter(\.done).count)/\(event.matches.count) 局").font(.callout)
            Picker("查看",selection:$filter) {
                Text("全部").tag(0)
                Text("未完成").tag(1)
                Text("已完成").tag(2)
                Text("排名").tag(3)
            }.pickerStyle(.segmented).padding(.horizontal)
            List {
                if filter == 3 {
                    Section(event.rules.mode == .fixed ? "队伍排行" : "个人排行") {
                        ForEach(Array(event.standings().enumerated()),id:\.offset) { i,rank in
                            VStack(alignment:.leading,spacing:5) {
                                Text("\(i+1)   \(event.name(rank.ids))").font(.headline)
                                Text("\(rank.played) 场 · \(rank.wins) 胜 · 胜率 \(Int((rank.rate*100).rounded()))% · 净胜 \(rank.net) · 得分 \(rank.points)").font(.caption)
                            }
                        }
                    }
                } else {
                    let visible = event.matches.indices.filter { filter == 0 || event.matches[$0].done == (filter == 2) }
                    if visible.isEmpty { Text("暂无对应场次") }
                    ForEach(Set(visible.map{event.matches[$0].round}).sorted(),id:\.self) { round in
                        Section("第 \(round) 轮") {
                            ForEach(visible.filter{event.matches[$0].round == round},id:\.self) { i in
                                matchCard(i)
                            }
                            let active = Set(event.matches.filter{$0.round == round}.flatMap{$0.left + $0.right})
                            let rest = event.rules.players.indices.filter{!active.contains($0)}
                            if !rest.isEmpty { Text("轮空 · "+event.name(rest)).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }.background(courtWash.ignoresSafeArea()).navigationTitle(event.title)
        .alert("计分提示",isPresented:Binding(get:{issue != nil},set:{_ in issue = nil})) { Button("确定") {} } message:{Text(issue ?? "")}
    }
    func matchCard(_ i:Int) -> some View {
        let m = event.matches[i]
        let locked = (m.stage.hasPrefix("group_") && event.matches.contains{$0.stage=="semifinal"}) || (m.stage=="semifinal" && event.matches.contains{$0.stage=="final"})
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("\(m.court) 号场  ·  第 \(i+1) 局  \(m.phase)").font(.caption.bold())
                Spacer()
                if !locked { Button(m.done ? "修改比分":"完赛") { update(i,nil,0) } }
                else { Text("已晋级排阵").font(.caption) }
            }
            ForEach(0..<2,id:\.self) { side in
                HStack {
                    Text(event.name(side == 0 ? m.left : m.right)).frame(maxWidth:.infinity,alignment:.leading)
                    if !m.done { Button { update(i,side,-1) } label:{Image(systemName:"minus.circle").font(.title2)}.disabled(m.score[side]==0) }
                    Text(String(m.score[side])).font(.title2.bold().monospacedDigit()).frame(minWidth:36)
                    if !m.done { Button { update(i,side,1) } label:{Image(systemName:"plus.circle.fill").font(.title2)} }
                }
            }
        }.buttonStyle(.borderless).padding(.vertical,6)
    }
    func update(_ i:Int,_ side:Int?,_ delta:Int) {
        guard var next = store.events.first(where:{$0.id == event.id}) else { return }
        var m = next.matches[i]
        if let side {
            var score = m.score
            score[side] = max(0,score[side]+delta)
            m.scores = score
        } else {
            if !m.done && m.score[0] == m.score[1] { issue = "请先决出胜负"; return }
            m.finished = !m.done
        }
        next.matches[i] = m
        next.advance()
        do { try store.save(next) } catch { issue = error.localizedDescription }
    }
}
