import SwiftUI
import Charts
import UniformTypeIdentifiers

private let ink = RallyPalette.navy
private let coral = Color(red:0.82,green:0.14,blue:0.29)

func number(_ n: Double?) -> String { n.map { String(Int($0.rounded())) } ?? "—" }
func elapsed(_ t: Double) -> String {
    let s = Int(t)
    return String(format:"%02d:%02d:%02d",s/3600,s/60%60,s%60)
}
func clock(_ d: Date) -> String { d.formatted(.dateTime.hour(.twoDigits(amPM:.omitted)).minute()) }

@main struct RallyApp: App {
    init() {
        #if os(iOS)
        Transfer.shared.connect()
        #endif
    }
    var body: some Scene {
        WindowGroup {
            PhoneTabs().foregroundStyle(ink).tint(primaryBlue).preferredColorScheme(.light)
                .environment(\.locale,Locale(identifier:"zh_CN"))
                #if os(macOS)
                .frame(minWidth:410,idealWidth:470,minHeight:640,idealHeight:820)
                #endif
        }
    }
}

struct PhoneTabs: View {
    @State private var selection = 0
    var body: some View {
        TabView(selection:$selection) {
            History(openRecords:{ selection = 1 }).tag(0).tabItem { Label("今日",systemImage:"chart.bar.fill") }
            History(history:true).tag(1).tabItem { Label("记录",systemImage:"list.bullet.rectangle") }
            RotationHome().tag(2).tabItem { Label("轮转",systemImage:"arrow.triangle.2.circlepath") }
            BackupView().tag(3).tabItem { Label("导入导出",systemImage:"square.and.arrow.up.on.square") }
        }
    }
}

struct History: View {
    let openRecords: () -> Void
    init(history: Bool = false,openRecords:@escaping () -> Void = {}) {
        _history = State(initialValue:history)
        self.openRecords = openRecords
    }
    @State private var today = CourtStats()
    @State private var sessions = [UUID:CourtStats]()
    @State private var history = false
    @State private var query = ""
    @State private var courts = [UUID:String]()
    @State private var games = [Game]()
    @State private var error = ""
    @State private var loading = false
    @State private var refreshID = UUID()
    @Environment(\.scenePhase) private var phase
    #if os(macOS)
    @State private var since: Date?
    func simulate(_ on: Bool) {
        if on { since = Date() }
        else if let start = since {
            let length = max(1,Date().timeIntervalSince(start)*60)
            add(length)
            since = nil
        }
    }
    func add(_ length: Double) {
        let now = Date()
        let game = Game(id:UUID(),start:now.addingTimeInterval(-length),end:now,duration:length,energy:length/11.25)
        sessions[game.id] = CourtStats.single(Demo.report(game.start,game.end,[game]).total,motion:true)
        games.insert(game,at:0)
        today.include(Demo.report(game.start,game.end,[game]),on:now)
        history = false
    }
    #else
    func refresh() async {
        let token = UUID()
        refreshID = token
        loading = true
        defer { if refreshID == token { loading = false } }
        do {
            let summary = try await LocalSummary.load(Date())
            guard token == refreshID else { return }
            games = summary.games
            today = summary.today
            sessions = summary.sessions
            courts = Dictionary(uniqueKeysWithValues:games.map { ($0.id,Archive.court($0.id)) })
            error = ""
        } catch { if refreshID == token { self.error = error.localizedDescription } }
    }
    #endif
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    HStack {
                        ClubHeader(title:history ? "运动记录" : "今日训练")
                        Spacer()
                        #if os(iOS)
                        if loading { ProgressView() }
                        else { Button("刷新",systemImage:"arrow.clockwise"){ Task { await refresh() } }.labelStyle(.iconOnly).foregroundStyle(primaryBlue).frame(width:44,height:44).background(.white,in:Circle()) }
                        #endif
                    }
                    #if os(macOS)
                    VStack(alignment:.leading,spacing:12) {
                        Toggle("模拟手表开关",isOn:Binding(get:{since != nil},set:simulate)).toggleStyle(.switch).font(.headline)
                        if let since {
                            TimelineView(.periodic(from:since,by:1)) { context in
                                Text(elapsed(max(0,context.date.timeIntervalSince(since))*60)).font(.title.monospacedDigit())
                            }
                        }
                        Text("仅演示 · 1 秒模拟 1 分钟，关闭后生成一场，退出后清空。").font(.callout)
                        Button("生成 3 小时 9 分钟示例"){ add(11340) }.disabled(since != nil).buttonStyle(.borderedProminent)
                    }.courtPanel()
                    #endif
                    if !error.isEmpty { Text(error).foregroundStyle(coral) }
                    NavigationLink {
                        TrainingSummary(games:games)
                    } label: {
                        HStack {
                            Image(systemName:"chart.bar.xaxis").font(.title2).frame(width:44,height:44).background(.white.opacity(0.18),in:RoundedRectangle(cornerRadius:13))
                            VStack(alignment:.leading,spacing:5) {
                                Text("训练汇总").font(.headline)
                                let month = MonthTotal(games,date:Date())
                                Text("本月 \(month.count) 次  ·  \(elapsed(month.seconds))").font(.subheadline.monospacedDigit())
                            }
                            Spacer()
                            Image(systemName:"chevron.right")
                        }.padding(18).foregroundStyle(.white)
                         .background(drawAction,in:RoundedRectangle(cornerRadius:20))
                    }.buttonStyle(.plain)
                    if !history {
                        HStack {
                            Text(Date.now.formatted(.dateTime.month().day().weekday())).font(.headline)
                            Spacer()
                            Text("已记录 \(today.games) 场").foregroundStyle(primaryBlue)
                        }
                        Dashboard(stats:today)
                        if !games.isEmpty {
                            Button("查看运动记录",action:openRecords).buttonStyle(.borderedProminent).foregroundStyle(.white)
                        }
                    }
                    if games.isEmpty && !loading {
                        VStack(alignment:.leading,spacing:10) {
                            Label("暂无训练记录",systemImage:"applewatch").font(.headline).foregroundStyle(primaryBlue)
                            Text("在手表上开始训练，结束并保存后，记录会同步到这里。")
                            #if os(iOS)
                            Text("若未同步，可点手表上的同步按钮重传。").font(.footnote)
                            #endif
                        }.courtPanel()
                    }
                    if history {
                        #if os(iOS)
                        if !games.isEmpty { TextField("搜索场地或日期",text:$query).textFieldStyle(.roundedBorder) }
                        #endif
                        ForEach(games.filter { query.isEmpty || (courts[$0.id] ?? "").localizedStandardContains(query) || $0.start.formatted(date:.numeric,time:.omitted).contains(query) }) { game in
                            NavigationLink {
                                Details(game:game)
                            } label: {
                                VStack(alignment:.leading,spacing:12) {
                                    HStack {
                                        Text(game.start.formatted(date:.abbreviated,time:.shortened)).font(.headline)
                                        Spacer()
                                        Image(systemName:"chevron.right")
                                    }
                                    if let name = courts[game.id], !name.isEmpty { Text(name).foregroundStyle(primaryBlue) }
                                    HStack {
                                        Text(elapsed(game.duration)).font(.title2.bold().monospacedDigit()).foregroundStyle(primaryBlue)
                                        Spacer()
                                        Text(number(game.energy)+" 千卡")
                                    }
                                    if let stats = sessions[game.id] {
                                        HStack(spacing:12) {
                                            Label(stats.swings.map(String.init) ?? "—",systemImage:"tennis.racket")
                                                .accessibilityLabel("挥拍 \(stats.swings.map(String.init) ?? "无数据") 次")
                                            Label(stats.swings == nil ? "—" : String(stats.smash),systemImage:"figure.badminton")
                                                .foregroundStyle(coral)
                                                .accessibilityLabel("杀球 \(stats.swings == nil ? "无数据" : String(stats.smash)) 次")
                                            Spacer(minLength:0)
                                            Text(number(stats.fastest)+" km/h")
                                        }.font(.subheadline.monospacedDigit())
                                        Text("挥拍 · 杀球 · 最大拍速（估算）").font(.caption).foregroundStyle(.secondary)
                                    }

                                }.courtPanel()
                            }.buttonStyle(.plain)
                        }
                    }
                }.padding(20)
            }.background(courtWash.ignoresSafeArea())
            #if os(iOS)
            .task { await refresh() }
            .onReceive(NotificationCenter.default.publisher(for:.NSCalendarDayChanged)) { _ in Task { await refresh() } }
            .onReceive(NotificationCenter.default.publisher(for:Transfer.changed)) { note in
                if let message = note.object as? String { error = message }
                else { Task { await refresh() } }
            }
            .onChange(of:phase) { if phase == .active { Task { await refresh() } } }
            #endif
        }
    }
}

struct Details: View {
    let game: Game
    @State private var report: Report?
    @State private var error = ""
    @State private var selected = 0
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                Text(game.start.formatted(date:.abbreviated,time:.shortened)+" – "+clock(game.end)).font(.headline)
                if let report {
                    #if os(iOS)
                    CourtName(game:game)
                    Text(report.healthID == nil ? "本地记录 · 健康写入未确认" : "已写入 Apple 健康").font(.caption).foregroundStyle(primaryBlue)
                    #endif
                    let hours = report.hours
                    let part = selected == 0 ? report.total : hours[selected-1]
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack {
                            ForEach(0...hours.count,id:\.self) { i in
                                Button(i == 0 ? "全场" : "第 \(i) 小时"){ selected = i }
                                    .buttonStyle(.plain).padding(.horizontal,14).padding(.vertical,9)
                                    .foregroundStyle(selected == i ? Color.white : ink)
                                    .background(selected == i ? primaryBlue : Color.white,in:Capsule())
                            }
                        }
                    }
                    let stats = CourtStats.single(part,motion:report.strokes != nil)
                    HStack {
                        Text(elapsed(stats.duration)).font(.title2.bold().monospacedDigit())
                        Spacer()
                        Text("平均拍速 " + number(stats.averageSpeed) + " km/h").font(.callout)
                    }.foregroundStyle(primaryBlue).courtPanel()
                    Dashboard(stats:stats,showGoal:false)
                    ChartPanel(report:report,part:part).id(selected)
                    Timeline(report:report,part:part).id(selected)
                    VStack(alignment:.leading,spacing:12) {
                        Text("逐小时对比").font(.headline)
                        Grid(alignment:.leading,horizontalSpacing:12,verticalSpacing:12) {
                            GridRow { Text("时段"); Text("均心率"); Text("挥拍"); Text("杀球"); Text("千卡") }.foregroundStyle(.secondary)
                            ForEach(hours) { h in
                                GridRow {
                                    Text(clock(h.start)+"–"+clock(h.end))
                                    Text(number(h.mean))
                                    Text(report.strokes == nil ? "—" : String(h.shots.count))
                                    Text(report.strokes == nil ? "—" : String(h.smashes))
                                    Text(number(h.kcal))
                                }
                            }
                        }.font(.callout.monospacedDigit()).minimumScaleFactor(0.7)
                    }.courtPanel()
                    Text("从开场起每 60 分钟分段，末段按实际时长。心率为样本算术平均值，单位为次/分。跨段活动能量按时间比例估算。— 表示无数据。").font(.footnote)
                } else if error.isEmpty { ProgressView() } else { Text(error) }
            }.padding(20)
        }.background(courtWash.ignoresSafeArea()).navigationTitle("单场分析").compactTitle()
        .task {
            #if os(macOS)
            report = Demo.report(game.start,game.end,[game])
            #else
            do { report = try Archive.read(Archive.url(game.id)).report }
            catch { self.error = error.localizedDescription }
            #endif
        }
    }
}

private func precise(_ date: Date) -> String {
    date.formatted(.dateTime.hour(.twoDigits(amPM:.omitted)).minute().second())
}

struct Timeline: View {
    let report: Report
    let part: Slice
    @State private var interval = 300
    @State private var index = 0
    @State private var smashesOnly = false
    var body: some View {
        let windows = report.windows(part,seconds:Double(interval))
        VStack(alignment:.leading,spacing:12) {
            Text("时段与逐拍明细").font(.headline)
            Picker("间隔",selection:$interval) {
                Text("1 分钟").tag(60)
                Text("5 分钟").tag(300)
                Text("15 分钟").tag(900)
            }.pickerStyle(.segmented).onChange(of:interval) { index = 0 }
            if !windows.isEmpty {
                let row = windows[min(index,windows.count-1)]
                HStack {
                    Button { index = max(0,index-1) } label: { Image(systemName:"chevron.left") }.disabled(index <= 0)
                    Spacer()
                    Picker("选择时间",selection:$index) {
                        ForEach(windows.indices,id:\.self) { i in
                            Text(precise(windows[i].start)+" – "+precise(windows[i].end)).tag(i)
                        }
                    }.labelsHidden().pickerStyle(.menu)
                    Spacer()
                    Button { index += 1 } label: { Image(systemName:"chevron.right") }.disabled(index >= windows.count-1)
                }
                Text("均心率 \(number(row.mean)) 次/分   ·   活动 \(number(row.kcal)) 千卡").font(.callout.bold())
                if report.strokes != nil {
                    Text("挥拍 \(row.shots.count)   杀球 \(row.smashes)   正手 \(row.forehands)   反手 \(row.shots.count-row.forehands)").font(.callout)
                    Toggle("只看杀球",isOn:$smashesOnly).toggleStyle(.switch)
                    let shots = row.shots.filter { !smashesOnly || $0.smash }
                    if shots.isEmpty { Text("本时段无匹配动作").foregroundStyle(.secondary) }
                    ForEach(shots) { shot in
                        ShotRow(report:report,shot:shot)
                    }
                    Text("心率取全场前后 10 秒内最近一次采样。千卡从开场累计至该时刻，按时间分摊，不能代表单拍消耗。").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.courtPanel()
    }
}

struct ShotRow: View {
    let report: Report
    let shot: Stroke
    var body: some View {
        let beat = report.closest(to:shot.time)
        let calories = report.burns.isEmpty ? nil : report.burns.reduce(0.0){ $0+$1.portion(report.start,shot.time) }
        Divider()
        HStack {
            Text(precise(shot.time)).monospacedDigit()
            Text(shot.name).foregroundStyle(shot.smash ? coral : primaryBlue).bold()
            Spacer()
            Text("拍速 "+number(shot.speed)+" km/h")
        }.font(.callout)
        HStack {
            Text("♥ "+number(beat?.bpm)+"  "+(beat.map { precise($0.time) } ?? "")).foregroundStyle(coral)
            Spacer()
            Text("累计 "+number(calories)+" 千卡")
        }.font(.caption)
    }
}

struct CourtName: View {
    let game: Game
    @State private var name = ""
    @State private var failed = false
    var body: some View {
        HStack {
            Image(systemName:"mappin.and.ellipse")
            TextField("场地备注（可选）",text:$name)
            if failed { Text("保存失败").foregroundStyle(coral) }
        }
        #if os(iOS)
        .onAppear { name = Archive.court(game.id) }
        .onChange(of:name) {
            do { try Archive.setCourt(game.id,name); failed = false }
            catch { failed = true }
        }
        #endif
    }
}

import WebKit

private struct ChartBucket: Encodable {
    let label: String
    let heart, swings, smash: Int?
    let energy: Double?

    init(_ s: Slice, motion: Bool) {
        label = clock(s.start) + " – " + clock(s.end)
        heart = s.mean.map { Int($0.rounded()) }
        swings = motion ? s.shots.count : nil
        smash = motion ? s.smashes : nil
        energy = s.kcal.map { ($0 * 10).rounded() / 10 }
    }
}

private struct ChartPanel: View {
    let report: Report
    let part: Slice
    @State private var interval = 5
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("训练节奏").font(.headline)
            Picker("图表间隔",selection:$interval) {
                ForEach([1,5,15],id:\.self) { Text("\($0) 分钟").tag($0) }
            }.pickerStyle(.segmented)
            if let html = chartHTML {
                OfflineChart(html:html).id(interval).frame(height:405)
            } else {
                Chart(part.beats) { b in
                    PointMark(x:.value("时间",b.time),y:.value("次/分",b.bpm)).foregroundStyle(coral)
                }.frame(height:160)
            }
            if part.beats.isEmpty { Text("未收到心率，请检查授权和佩戴情况。").font(.caption) }
        }.courtPanel()
    }
    private var chartHTML: String? {
        func asset(_ name: String, _ ext: String) -> String? {
            guard let url = Bundle.main.url(forResource:name,withExtension:ext,subdirectory:"Charts") else { return nil }
            return try? String(contentsOf:url,encoding:.utf8)
        }
        guard let template = asset("report","html"), let engine = asset("echarts.common.min","js") else { return nil }
        let rows = report.windows(part,seconds:Double(interval*60)).map { ChartBucket($0,motion:report.strokes != nil) }
        guard let data = try? JSONEncoder().encode(rows), let json = String(data:data,encoding:.utf8) else { return nil }
        return template.replacingOccurrences(of:"/*DATA*/[]",with:json)
            .replacingOccurrences(of:"/*ENGINE*/",with:engine)
    }
}

#if os(iOS)
private typealias ChartHost = UIViewRepresentable
#else
private typealias ChartHost = NSViewRepresentable
#endif
private struct OfflineChart: ChartHost {
    let html: String
    private func build() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame:.zero,configuration:config)
        #if os(iOS)
        view.scrollView.isScrollEnabled = false
        #endif
        view.loadHTMLString(html,baseURL:nil)
        return view
    }
    #if os(iOS)
    func makeUIView(context: Context) -> WKWebView { build() }
    func updateUIView(_ view: WKWebView, context: Context) {}
    #else
    func makeNSView(context: Context) -> WKWebView { build() }
    func updateNSView(_ view: WKWebView, context: Context) {}
    #endif
}

private struct TrainingSummary: View {
    let games: [Game]
    @State private var date = Date()
    @State private var stats = CourtStats()
    @State private var error = false
    @State private var loading = true
    private var month: MonthTotal { MonthTotal(games,date:date) }
    private let accent = primaryBlue
    private var summary: String {
        "疾风羽球 · \(date.formatted(date:.abbreviated,time:.omitted))\n训练 \(stats.games) 次 · \(elapsed(stats.duration))\n本月 \(month.count) 次 · \(elapsed(month.seconds))\n平均心率 \(number(stats.mean)) BPM · \(number(stats.kcal)) 千卡\n估算挥拍 \(count(stats.swings ?? 0)) 次 · 高远球 \(count(stats.clear)) 次 · 杀球 \(count(stats.smash)) 次 · 最大连拍 \(count(stats.longest)) 次 · 最高估算拍速 \(number(stats.fastest)) km/h · 杀球最高拍速 \(number(stats.fastestSmash)) km/h · 杀球平均拍速 \(number(stats.averageSmashSpeed)) km/h"
    }
    private func count(_ n: Int) -> String { stats.swings == nil ? "—" : String(n) }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:22) {
                HStack {
                    DatePicker("日期",selection:$date,in:...Date(),displayedComponents:.date).labelsHidden()
                    Spacer()
                    if !loading && !error { ShareLink(item:summary) { Label("分享",systemImage:"square.and.arrow.up") } }
                }.tint(accent)
                if error { Text("无法读取运动记录，请返回刷新") }
                else if loading { ProgressView() }
                else {
                    header.courtPanel()
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:3),alignment:.leading,spacing:22) {
                        metric("最大连拍",count(stats.longest),"次")
                        metric("卡路里",number(stats.kcal),"千卡")
                        metric("平均心率",number(stats.mean),"BPM")
                        metric("挥拍",count(stats.swings ?? 0),"次")
                        metric("高远球",count(stats.clear),"次")
                        metric("杀球",count(stats.smash),"次")
                        metric("最大拍速",number(stats.fastest),"km/h")
                        metric("最高心率",number(stats.peak),"BPM")
                        metric("最低心率",number(stats.low),"BPM")
                        metric("平均拍速",number(stats.averageSpeed),"km/h")
                        metric("杀球峰值",number(stats.fastestSmash),"km/h")
                        metric("杀球均速",number(stats.averageSmashSpeed),"km/h")
                    }.courtPanel()
                    Text("拍速由持拍手腕角速度和假设的 0.60 米有效半径估算。杀球峰值和均速只统计识别为杀球的挥拍，不是羽毛球飞行速度。").font(.footnote).foregroundStyle(slate)
                    Text("表现指数").font(.title3.bold())
                    Radar(scores:stats.performance).frame(height:266).courtPanel()
                    DisclosureGroup("指数怎么算？") {
                        Text("五项均为自定义参考分，按完成比例计算，最高 100 分。爆发对应最大估算拍速 100 km/h，活跃对应每分钟 10 次挥拍，耐力对应训练 120 分钟，对抗对应最大连拍 20 次，进攻对应杀球占比 20%。缺少指标时不绘制多边形。").font(.footnote)
                    }.tint(accent)
                    Text("击球分布").font(.title3.bold())
                    distribution("正手","反手",stats.forehand)
                    distribution("上手球","下手球",stats.high)
                    Text("高远球 \(count(stats.clear)) 次   ·   杀球 \(count(stats.smash)) 次").font(.callout)
                    Text("动作和拍速为估算。— 表示无数据。").font(.footnote).foregroundStyle(.secondary)
                }
            }.padding(20)
        }.background(courtWash.ignoresSafeArea()).navigationTitle("训练汇总").compactTitle()
            .task(id:date) {
                loading = true
                error = false
                let day = date
                #if os(macOS)
                var value = CourtStats()
                for g in games { value.include(Demo.report(g.start,g.end,[g]),on:day) }
                stats = value
                #else
                do {
                    let result = try await LocalSummary.load(day)
                    guard !Task.isCancelled else { return }
                    stats = result.today
                } catch { if !Task.isCancelled { self.error = true } }
                #endif
                if !Task.isCancelled { loading = false }
            }
    }
    private var header: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                VStack(alignment:.leading) {
                    let seconds = Int(stats.duration)
                    HStack(alignment:.firstTextBaseline,spacing:6) {
                        Text("\(seconds/60)").font(.system(size:62,weight:.bold,design:.rounded))
                        Text("分")
                        Text("\(seconds%60)").font(.title.bold())
                        Text("秒")
                    }.lineLimit(1).minimumScaleFactor(0.5)
                    Text("\(stats.games) 次训练").foregroundStyle(.secondary)
                }
                Spacer()
                Image("logo-jifeng").resizable().scaledToFit().frame(width:66,height:74).accessibilityHidden(true)
            }
            Text("本月已训练 \(month.count) 次").font(.headline).foregroundStyle(accent).padding(.top,12)
            Text("本月累计 \(Int(month.seconds)/3600) 小时 \(Int(month.seconds)/60%60) 分").foregroundStyle(.secondary)
        }
    }
    private func metric(_ label:String,_ value:String,_ unit:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            HStack(alignment:.firstTextBaseline,spacing:4) {
                Text(value).font(.title2.bold())
                Text(unit).font(.caption)
            }
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading).lineLimit(1).minimumScaleFactor(0.65)
    }
    private func distribution(_ left:String,_ right:String,_ n:Int) -> some View {
        let total = stats.swings ?? 0
        return VStack(spacing:10) {
            HStack {
                Text("● \(left)  \(count(n))").foregroundStyle(primaryBlue)
                Spacer()
                Text("\(right)  \(count(total-n)) ●").foregroundStyle(coral)
            }.font(.callout)
            GeometryReader { geo in
                ZStack(alignment:.leading) {
                    Rectangle().fill(total > 0 ? coral : Color.gray.opacity(0.3))
                    Rectangle().fill(primaryBlue).frame(width:geo.size.width*CGFloat(n)/CGFloat(max(1,total)))
                }.clipShape(Capsule())
            }.frame(height:10)
        }
    }
}

private struct Radar: View {
    let scores:[Double?]
    private let labels = ["爆发","活跃","耐力","对抗","进攻"]
    var body: some View {
        GeometryReader { geo in
            let center = CGPoint(x:geo.size.width/2,y:geo.size.height/2)
            let radius = min(center.x-38,center.y-34)
            ZStack {
                ForEach(1...5,id:\.self) { ring in
                    Circle().stroke(slate.opacity(0.28),style:StrokeStyle(lineWidth:1,dash:[4,4]))
                        .frame(width:radius*2*CGFloat(ring)/5).position(center)
                }
                Path { path in
                    for i in 0..<5 { path.move(to:center); path.addLine(to:point(center,i,radius)) }
                }.stroke(slate.opacity(0.22))
                if scores.compactMap({$0}).count == 5 {
                    let polygon = Path { path in
                        path.addLines((0..<5).map { point(center,$0,radius*CGFloat(scores[$0] ?? 0)/100) })
                        path.closeSubpath()
                    }
                    polygon.fill(primaryBlue.opacity(0.2))
                    polygon.stroke(primaryBlue,lineWidth:2)
                } else { Text("暂无完整数据").font(.caption) }
                ForEach(0..<5,id:\.self) { i in
                    Text(labels[i]+"\n"+number(scores[i])).font(.caption.bold()).multilineTextAlignment(.center)
                        .position(point(center,i,radius+21))
                }
            }
        }
    }
    private func point(_ c:CGPoint,_ i:Int,_ r:CGFloat) -> CGPoint {
        let angle = CGFloat(i)*2*CGFloat.pi/5
        return CGPoint(x:c.x+r*sin(angle),y:c.y-r*cos(angle))
    }
}

private struct TrainingBackup: Codable {
    var version = 1
    var recordings: [Recording]
    var courts: [String:String]
}

private struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents:data)
    }
}

private struct BackupView: View {
    private func backupRow(_ title:String,_ note:String,_ symbol:String) -> some View {
        HStack(spacing:12) {
            Image(systemName:symbol).font(.title3.bold()).foregroundStyle(primaryBlue)
                .frame(width:44,height:44).background(primaryBlue.opacity(0.09),in:RoundedRectangle(cornerRadius:12))
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.headline)
                Text(note).font(.caption).foregroundStyle(slate)
            }
            Spacer()
            Image(systemName:"chevron.right").font(.caption).foregroundStyle(slate)
        }.contentShape(Rectangle()).padding(.vertical,5)
    }

    @State private var importing = false
    @State private var exporting = false
    @State private var document = BackupDocument()
    @State private var message = ""
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    ClubHeader(title:"导入导出")
                    VStack(alignment:.leading,spacing:12) {
                        Button { importing = true } label: {
                            backupRow("导入训练记录","从 JSON 备份恢复，自动跳过重复场次","square.and.arrow.down")
                        }
                        Divider()
                        Button {
                            do {
                                let recordings = try Archive.files().map { try Archive.read($0) }
                                let courts = Dictionary(uniqueKeysWithValues:recordings.map { ($0.game.id.uuidString,Archive.court($0.game.id)) })
                                document = BackupDocument(data:try JSONEncoder().encode(TrainingBackup(recordings:recordings,courts:courts)))
                                exporting = true
                            } catch { message = "导出失败：" + error.localizedDescription }
                        } label: {
                            backupRow("导出全部记录","将训练记录保存为 JSON 文件","square.and.arrow.up")
                        }
                    }.buttonStyle(.plain).courtPanel()
                    if !message.isEmpty { Text(message).foregroundStyle(primaryBlue).courtPanel() }
                    VStack(alignment:.leading,spacing:10) {
                        Label("备份内容",systemImage:"info.circle").font(.headline).foregroundStyle(ink)
                        Text("心率、活动热量、逐拍识别、估算拍速和场地备注。轮转球局仅保存在本机。")
                        Text("导入不会写入 Apple 健康。备份包含个人健康数据，请妥善保存。")
                    }.font(.subheadline).foregroundStyle(slate).courtPanel()
                }.padding(20)
            }.background(courtWash.ignoresSafeArea())
            .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) { result in
                do {
                    let url = try result.get()
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    let data = try Data(contentsOf:url)
                    let backup: TrainingBackup
                    if let value = try? JSONDecoder().decode(TrainingBackup.self,from:data) { backup = value }
                    else { backup = TrainingBackup(recordings:[try JSONDecoder().decode(Recording.self,from:data)],courts:[:]) }
                    guard backup.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
                    for r in backup.recordings {
                        guard r.game.start < r.game.end, r.game.start == r.report.start,
                              r.game.end == r.report.end, r.game.duration.isFinite, r.game.duration > 0 else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                    }
                    var added = 0, skipped = 0
                    for r in backup.recordings {
                        if FileManager.default.fileExists(atPath:try Archive.url(r.game.id).path) { skipped += 1; continue }
                        try Archive.save(r)
                        added += 1
                        if let court = backup.courts[r.game.id.uuidString] { try Archive.setCourt(r.game.id,court) }
                    }
                    message = "已导入 \(added) 场，跳过重复 \(skipped) 场"
                    #if os(iOS)
                    NotificationCenter.default.post(name:Transfer.changed,object:nil)
                    #endif
                } catch { message = "导入未完成：" + error.localizedDescription }
            }
            .fileExporter(isPresented:$exporting,document:document,contentType:.json,defaultFilename:"疾风羽球训练备份") { result in
                switch result {
                case .success: message = "备份已导出"
                case .failure(let error): message = "导出失败：" + error.localizedDescription
                }
            }
        }
    }
}
