import SwiftUI
import Charts

private let ink = Color(red:0.08,green:0.18,blue:0.24)
private let teal = Color(red:0,green:0.44,blue:0.44)
private let coral = Color(red:0.86,green:0.2,blue:0.32)
private let wash = LinearGradient(colors:[Color(red:0.82,green:0.95,blue:0.97),Color(red:1,green:0.94,blue:0.94)],startPoint:.top,endPoint:.bottom)
extension View {
    func card() -> some View {
        padding(18).frame(maxWidth:.infinity,alignment:.leading)
            .background(.white.opacity(0.92),in:RoundedRectangle(cornerRadius:22))
    }
}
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
            History().foregroundStyle(ink).tint(teal).preferredColorScheme(.light)
                .environment(\.locale,Locale(identifier:"zh_CN"))
                #if os(macOS)
                .frame(minWidth:410,idealWidth:470,minHeight:640,idealHeight:820)
                #endif
        }
    }
}

struct History: View {
    @State private var today = CourtStats()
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
            courts = Dictionary(uniqueKeysWithValues:games.map { ($0.id,Archive.court($0.id)) })
            error = ""
        } catch { if refreshID == token { self.error = error.localizedDescription } }
    }
    #endif
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Label("疾风羽球   /   RALLY",systemImage:"figure.badminton").font(.headline).foregroundStyle(teal)
                    HStack {
                        Picker("报表",selection:$history) {
                            Text("今日数据").tag(false)
                            Text("运动记录").tag(true)
                        }.pickerStyle(.segmented)
                        Spacer()
                        #if os(iOS)
                        if loading { ProgressView() }
                        else { Button("刷新",systemImage:"arrow.clockwise"){ Task { await refresh() } } }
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
                    }.card()
                    #endif
                    if !error.isEmpty { Text(error).foregroundStyle(coral) }
                    if !history {
                        HStack {
                            Text(Date.now.formatted(.dateTime.month().day().weekday())).font(.headline)
                            Spacer()
                            Text("已记录 \(today.games) 场").foregroundStyle(teal)
                        }
                        Dashboard(stats:today)
                        if !games.isEmpty {
                            Button("查看运动记录"){ history = true }.buttonStyle(.borderedProminent)
                        }
                    }
                    if games.isEmpty && !loading {
                        VStack(alignment:.leading,spacing:10) {
                            Text("还没有可见的场次").font(.headline)
                            Text("打开手表上的开关，打完球后关闭。每次开关对应一条记录。")
                            #if os(iOS)
                            Text("已记录？请等待手表传输，或在手表上点重传。报表仅存本机。").font(.footnote)
                            #endif
                        }.card()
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
                                    if let name = courts[game.id], !name.isEmpty { Text(name).foregroundStyle(teal) }
                                    HStack {
                                        Text(elapsed(game.duration)).font(.title2.bold().monospacedDigit()).foregroundStyle(teal)
                                        Spacer()
                                        Text(number(game.energy)+" 千卡")
                                    }
                                }.card()
                            }.buttonStyle(.plain)
                        }
                    }
                }.padding(20)
            }.background(wash.ignoresSafeArea())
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
                    Text(report.healthID == nil ? "本地记录 · 健康写入未确认" : "已写入 Apple 健康").font(.caption).foregroundStyle(teal)
                    #endif
                    let hours = report.hours
                    let part = selected == 0 ? report.total : hours[selected-1]
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack {
                            ForEach(0...hours.count,id:\.self) { i in
                                Button(i == 0 ? "全场" : "第 \(i) 小时"){ selected = i }
                                    .buttonStyle(.plain).padding(.horizontal,14).padding(.vertical,9)
                                    .foregroundStyle(selected == i ? Color.white : ink)
                                    .background(selected == i ? teal : Color.white,in:Capsule())
                            }
                        }
                    }
                    let stats = CourtStats.single(part,motion:report.strokes != nil)
                    HStack {
                        Text(elapsed(stats.duration)).font(.title2.bold().monospacedDigit())
                        Spacer()
                        Text("平均拍速 " + number(stats.averageSpeed) + " km/h").font(.callout)
                    }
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
                    }.card()
                    Text("从开场起每 60 分钟分段，末段按实际时长。心率为样本算术平均值，单位为次/分。跨段活动能量按时间比例估算。— 表示无数据。").font(.footnote)
                } else if error.isEmpty { ProgressView() } else { Text(error) }
            }.padding(20)
        }.background(wash.ignoresSafeArea()).navigationTitle("单场分析")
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
        }.card()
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
            Text(shot.name).foregroundStyle(shot.smash ? coral : teal).bold()
            Spacer()
            Text(number(shot.speed)+" km/h")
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
        }.card()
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
