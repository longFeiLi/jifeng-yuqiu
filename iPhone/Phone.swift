import SwiftUI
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
    #if targetEnvironment(simulator)
    @State private var selection = ProcessInfo.processInfo.arguments.contains("-videoPreview") ? 3 : (ProcessInfo.processInfo.arguments.contains("-dataPreview") ? 4 : 0)
    #else
    @State private var selection = 0
    #endif
    var body: some View {
        TabView(selection:$selection) {
            History().tag(0).tabItem { Label("训练",systemImage:"calendar") }
            RotationHome().tag(2).tabItem { Label("轮转",systemImage:"arrow.triangle.2.circlepath") }
            #if os(iOS)
            VideoHome().tag(3).tabItem { Label("视频",systemImage:"video.fill") }
            #endif
            DataCenter().tag(4).tabItem { Label("数据中心",systemImage:"square.stack.3d.up.fill") }
        }
    }
}

struct History: View {
    @State private var today = CourtStats()
    @State private var sessions = [UUID:CourtStats]()
    @State private var showingSummary = false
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
                VStack(alignment:.leading,spacing:12) {
                    HStack {
                        ClubHeader(title:"今日训练")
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
                    TodayBoard(stats:today)
                    Button { showingSummary = true } label: {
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
                    if games.isEmpty && !loading {
                        VStack(alignment:.leading,spacing:10) {
                            Label("暂无训练记录",systemImage:"applewatch").font(.headline).foregroundStyle(primaryBlue)
                            Text("在手表上开始训练，结束并保存后，记录会同步到这里。")
                            #if os(iOS)
                            Text("若未同步，可点手表上的同步按钮重传。").font(.footnote)
                            #endif
                        }.courtPanel()
                    }
                }.padding(20)
            }.background(courtWash.ignoresSafeArea())
            .navigationDestination(isPresented:$showingSummary) {
                MonthlyHistory(games:games,sessions:sessions,courts:courts)
            }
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

private struct TodayBoard:View {
    let stats:CourtStats
    private func count(_ n:Int)->String { stats.swings == nil ? "—" : String(n) }
    private func value(_ label:String,_ n:String,_ unit:String = "",color:Color = ink)->some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).font(.caption).foregroundStyle(slate)
            HStack(alignment:.firstTextBaseline,spacing:3) {
                Text(n).font(.system(size:22,weight:.bold,design:.rounded)).foregroundStyle(color)
                if !unit.isEmpty { Text(unit).font(.caption2).foregroundStyle(slate) }
            }
        }.lineLimit(1).minimumScaleFactor(0.65).frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        VStack(spacing:14) {
            VStack(spacing:12) {
                HStack {
                    Text(Date.now.formatted(.dateTime.month().day().weekday())).font(.headline)
                    Spacer()
                    Text("今日 \(stats.games) 场").font(.caption.bold()).foregroundStyle(primaryBlue)
                        .padding(.horizontal,10).padding(.vertical,5).background(primaryBlue.opacity(0.09),in:Capsule())
                }
                HStack(spacing:20) {
                    ZStack {
                        Circle().stroke(primaryBlue.opacity(0.09),lineWidth:12)
                        Circle().trim(from:0,to:min(1,stats.duration/CourtStats.goal))
                            .stroke(AngularGradient(colors:[.cyan,primaryBlue,.indigo],center:.center),style:StrokeStyle(lineWidth:12,lineCap:.round))
                            .rotationEffect(.degrees(-90)).opacity(stats.duration > 0 ? 1 : 0)
                        VStack(spacing:3) {
                            Image(systemName:stats.percent >= 100 ? "medal.fill" : "figure.badminton").foregroundStyle(primaryBlue)
                            Text("\(stats.percent)%").font(.system(size:30,weight:.bold,design:.rounded))
                            Text("目标 60 分钟").font(.caption2).foregroundStyle(slate)
                        }
                    }.frame(width:114,height:114).padding(7)
                    VStack(alignment:.leading,spacing:12) {
                        value("训练时长",elapsed(stats.duration),color:primaryBlue)
                        value("活动消耗",number(stats.kcal),"千卡",color:.orange)
                    }
                }
                Divider()
                HStack {
                    value("平均心率",number(stats.mean),"BPM",color:coral)
                    value("最高心率",number(stats.peak),color:coral)
                    value("最低心率",number(stats.low),color:coral)
                }
            }.courtPanel()
            VStack(alignment:.leading,spacing:11) {
                HStack {
                    Label("击球统计",systemImage:"tennis.racket").font(.headline).foregroundStyle(primaryBlue)
                    Spacer()
                    Text("拍速为估算值").font(.caption).foregroundStyle(slate)
                }
                HStack {
                    value("挥拍",count(stats.swings ?? 0),"次")
                    value("杀球",count(stats.smash),"次")
                    value("最大连拍",count(stats.longest),"次")
                }
                Divider()
                HStack {
                    value("最大拍速",number(stats.fastest),"km/h")
                    value("杀球峰值",number(stats.fastestSmash),"km/h")
                    value("杀球均速",number(stats.averageSmashSpeed),"km/h")
                }
                Divider()
                HStack {
                    value("高远球",count(stats.clear))
                    value("正手",count(stats.forehand))
                    value("反手",count((stats.swings ?? 0)-stats.forehand))
                }
                HStack {
                    value("上手球",count(stats.high))
                    value("下手球",count((stats.swings ?? 0)-stats.high))
                    value("平均拍速",number(stats.averageSpeed),"km/h")
                }
                if stats.partialMotion { Text(stats.swings == nil ? "暂无动作采样" : "部分训练缺少动作采样").font(.caption).foregroundStyle(.orange) }
            }.courtPanel()
        }
    }
}

private struct MonthlyHistory:View {
    let games:[Game]
    let sessions:[UUID:CourtStats]
    let courts:[UUID:String]
    @State private var query = ""
    @State private var searching = false
    @State private var expanded = true
    @State private var month = Calendar.current.dateInterval(of:.month,for:Date())!.start
    @State private var day:Date?
    private var calendar:Calendar { .current }
    private var monthGames:[Game] {
        guard let range = calendar.dateInterval(of:.month,for:month) else { return [] }
        return games.filter { $0.start < range.end && $0.end > range.start }
    }
    private var filtered:[Game] {
        if !query.isEmpty {
            return games.filter { (courts[$0.id] ?? "").localizedStandardContains(query) || $0.start.formatted(date:.numeric,time:.omitted).contains(query) }
        }
        guard let day, let range = calendar.dateInterval(of:.day,for:day) else { return monthGames }
        return monthGames.filter { $0.start < range.end && $0.end > range.start }
    }
    private func move(_ step:Int) {
        if let next = calendar.date(byAdding:.month,value:step,to:month) {
            month = next
            day = nil
            query = ""
        }
    }
    private var calendarCard:some View {
        let total = MonthTotal(games,date:month)
        let days = calendar.range(of:.day,in:.month,for:month)?.count ?? 0
        let gap = (calendar.component(.weekday,from:month)+5)%7
        let inMonth = monthGames
        let dates = (0..<days).compactMap { calendar.date(byAdding:.day,value:$0,to:month) }
        let active = Set(dates.filter { date in
            let end = calendar.date(byAdding:.day,value:1,to:date) ?? date
            return inMonth.contains { $0.start < end && $0.end > date }
        })
        return VStack(spacing:0) {
            VStack(alignment:.leading,spacing:16) {
                HStack {
                    Text(month.formatted(.dateTime.year().month(.wide))).font(.title3.bold())
                    Spacer()
                    if !calendar.isDate(month,equalTo:Date(),toGranularity:.month) {
                        Button("本月") {
                            month = calendar.dateInterval(of:.month,for:Date())!.start
                            day = nil
                            query = ""
                        }.font(.subheadline.bold())
                    }
                    Button { move(-1) } label: { arrow("chevron.left") }.accessibilityLabel("上个月")
                    Button { move(1) } label: { arrow("chevron.right") }
                        .accessibilityLabel("下个月").disabled(calendar.isDate(month,equalTo:Date(),toGranularity:.month))
                        .opacity(calendar.isDate(month,equalTo:Date(),toGranularity:.month) ? 0.35 : 1)
                }
                HStack(spacing:8) {
                    metric("累计时长",elapsed(total.seconds),large:true)
                    Divider().overlay(.white.opacity(0.3)).frame(height:34)
                    metric("训练天数","\(active.count)")
                    metric("训练场次","\(total.count)")
                }
            }.padding(18).foregroundStyle(.white).tint(.white).background(drawAction)
            if expanded {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:0),count:7),spacing:3) {
                    ForEach(Array("一二三四五六日"),id:\.self) { d in
                        Text(String(d)).font(.caption).foregroundStyle(slate).padding(.bottom,5)
                    }
                    ForEach(0..<gap,id:\.self) { _ in Color.clear.frame(height:36) }
                    ForEach(dates,id:\.self) { date in
                        dateCell(date,trained:active.contains(date))
                    }
                }.padding(.horizontal,10).padding(.top,14)
            }
            Button {
                withAnimation(.easeInOut(duration:0.2)) { expanded.toggle() }
            } label: {
                Label(expanded ? "收起月历" : "展开月历",systemImage:expanded ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.medium)).foregroundStyle(slate).frame(maxWidth:.infinity,minHeight:38)
            }
        }.background(.white).clipShape(RoundedRectangle(cornerRadius:20))
    }
    private func arrow(_ name:String)->some View {
        Image(systemName:name).font(.subheadline.bold()).frame(width:34,height:34)
            .background(.white.opacity(0.16),in:Circle())
    }
    private func metric(_ title:String,_ value:String,large:Bool = false)->some View {
        VStack(spacing:5) {
            Text(value).font(.system(size:large ? 26 : 23,weight:.bold,design:.rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            Text(title).font(.caption).opacity(0.9)
        }.frame(minWidth:large ? 110 : 54,maxWidth:.infinity)
    }
    private func dateCell(_ date:Date,trained:Bool)->some View {
        let selected = day == date
        let today = calendar.isDateInToday(date)
        return Button {
            query = ""
            day = selected ? nil : date
        } label: {
            Text("\(calendar.component(.day,from:date))")
                .font(.subheadline.weight(trained || today ? .bold : .regular))
                .foregroundStyle(selected ? .white : trained || today ? primaryBlue : slate)
                .frame(width:36,height:36)
                .background(selected ? primaryBlue : .clear,in:Circle())
                .overlay(alignment:.bottom) {
                    if trained { Circle().fill(selected ? .white : primaryBlue).frame(width:4,height:4).padding(.bottom,3) }
                }
                .overlay { if today && !selected { Circle().stroke(primaryBlue.opacity(0.35)) } }
        }.disabled(!trained)
            .accessibilityLabel("\(date.formatted(date:.abbreviated,time:.omitted)) \(trained ? "有训练" : "无训练")")
    }
    var body:some View {
        let results = filtered
        ScrollView {
            LazyVStack(alignment:.leading,spacing:14) {
                if searching {
                    TextField("跨月搜索场地或日期",text:$query).textFieldStyle(.roundedBorder)
                }
                if query.isEmpty { calendarCard }
                HStack {
                    Text(!query.isEmpty ? "搜索结果" : day?.formatted(.dateTime.month().day()) ?? "当月记录").font(.headline)
                    Text("\(results.count) 场").font(.caption.bold()).foregroundStyle(primaryBlue)
                        .padding(.horizontal,9).padding(.vertical,4).background(primaryBlue.opacity(0.09),in:Capsule())
                    Spacer()
                    if let day,query.isEmpty {
                        NavigationLink("当天统计") { TrainingSummary(games:games,date:day) }
                        Button("整月") { self.day = nil }
                    }
                }.font(.subheadline).padding(.top,4)
                if results.isEmpty {
                    Text(query.isEmpty ? "当月暂无训练记录" : "没有匹配的训练记录")
                        .foregroundStyle(slate).frame(maxWidth:.infinity).padding(.vertical,26).courtPanel()
                }
                ForEach(results) { game in
                    NavigationLink { Details(game:game) } label: { row(game) }.buttonStyle(.plain)
                }
            }.padding(16)
        }.background(courtWash.ignoresSafeArea()).navigationTitle("训练汇总").compactTitle()
            .toolbar {
                Button {
                    searching.toggle()
                    query = ""
                } label: { Image(systemName:searching ? "xmark" : "magnifyingglass") }
                    .accessibilityLabel(searching ? "关闭搜索" : "搜索记录")
            }
    }
    private func row(_ game:Game)->some View {
        let stats = sessions[game.id]
        return VStack(alignment:.leading,spacing:12) {
            HStack(spacing:10) {
                Image(systemName:"figure.badminton").font(.title3).foregroundStyle(primaryBlue)
                    .frame(width:40,height:40).background(primaryBlue.opacity(0.09),in:Circle())
                VStack(alignment:.leading,spacing:3) {
                    Text(game.start.formatted(.dateTime.month().day().weekday())).font(.headline)
                    Text(clock(game.start)+" – "+clock(game.end)).font(.caption.monospacedDigit()).foregroundStyle(slate)
                }
                Spacer()
                Text(elapsed(game.duration)).font(.headline.monospacedDigit()).foregroundStyle(primaryBlue)
                Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(slate)
            }
            if let name = courts[game.id], !name.isEmpty { Label(name,systemImage:"mappin.and.ellipse").font(.subheadline).foregroundStyle(slate) }
            Divider()
            HStack(spacing:4) {
                stat("千卡",number(game.energy))
                stat("挥拍",stats?.swings.map(String.init) ?? "—")
                stat("杀球",stats?.swings == nil ? "—" : String(stats?.smash ?? 0))
                stat("拍速峰值",number(stats?.fastest)+" km/h")
            }
        }.courtPanel()
    }
    private func stat(_ title:String,_ value:String)->some View {
        VStack(spacing:4) {
            Text(value).font(.subheadline.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(.caption).foregroundStyle(slate)
        }.frame(maxWidth:.infinity)
    }
}

struct Details: View {
    let game: Game
    @State private var report: Report?
    @State private var error = ""
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                Text(game.start.formatted(date:.abbreviated,time:.shortened)+" – "+(Calendar.current.isDate(game.start,inSameDayAs:game.end) ? clock(game.end) : game.end.formatted(date:.abbreviated,time:.shortened))).font(.headline)
                if let report {
                    #if os(iOS)
                    CourtName(game:game)
                    Text(report.healthID == nil ? "本地记录 · 健康写入未确认" : "已写入 Apple 健康").font(.caption).foregroundStyle(primaryBlue)
                    #endif
                    let part = report.total
                    let stats = CourtStats.single(part,motion:report.strokes != nil)
                    ChartPanel(report:report)
                    HStack {
                        Text("全场统计").font(.headline)
                        Spacer()
                        Text("平均拍速 " + number(stats.averageSpeed) + " km/h").font(.subheadline).foregroundStyle(primaryBlue)
                    }
                    Dashboard(stats:stats,showGoal:false)
                    Timeline(report:report,part:part)
                    #if os(iOS)
                    GameClips(game:game)
                    #endif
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
    @State private var smashesOnly = false
    var body: some View {
        if report.strokes != nil {
            LazyVStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("全场逐拍明细").font(.headline)
                    Spacer()
                    Toggle("只看杀球",isOn:$smashesOnly).fixedSize().font(.subheadline)
                }
                Text("挥拍 \(part.shots.count)   杀球 \(part.smashes)   正手 \(part.forehands)   反手 \(part.shots.count-part.forehands)").font(.callout)
                Text("心率取前后 10 秒内最近的采样。千卡为开场至该拍的累计活动能量。").font(.caption).foregroundStyle(slate)
                let shots = smashesOnly ? part.shots.filter(\.smash) : part.shots
                if shots.isEmpty { Text(smashesOnly ? "全场未识别到杀球" : "全场未识别到挥拍").foregroundStyle(.secondary) }
                ForEach(shots) { shot in
                    ShotRow(report:report,shot:shot)
                }
            }.courtPanel()
        }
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

private struct ChartPanel: View {
    @State private var expanded = false
    let report: Report
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("全场运动节奏").font(.headline)
                #if os(iOS)
                Button { expanded = true } label: {
                    Image(systemName:"arrow.up.left.and.arrow.down.right").frame(width:36,height:36)
                }.accessibilityLabel("全屏查看运动节奏")
                #endif
                Spacer()
                Text(elapsed(report.end.timeIntervalSince(report.start))).font(.subheadline.bold().monospacedDigit()).foregroundStyle(primaryBlue)
            }
            if let html = chartHTML {
                OfflineChart(html:html).frame(height:620)
                    #if os(iOS)
                    .fullScreenCover(isPresented:$expanded) {
                        NavigationStack {
                            OfflineChart(html:html)
                                .padding(.horizontal,12)
                                .background(Color.white)
                                .navigationTitle("全场运动节奏")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    ToolbarItem(placement:.confirmationAction) {
                                        Button("完成") { expanded = false }
                                    }
                                }
                        }
                    }
                    #endif
            } else {
                Text("无法加载节奏图，请查看下方全场统计与逐拍明细。").font(.caption)
            }
            Text("竖线越密，挥拍越频繁。高度表示估算拍速，橙色只显示杀球。单指查看数据，双指缩放或平移时间轴，点顶部数字返回全场。")
                .font(.caption).foregroundStyle(slate)
        }.courtPanel()
    }
    private var chartHTML: String? {
        func asset(_ name: String, _ ext: String) -> String? {
            guard let url = Bundle.main.url(forResource:name,withExtension:ext,subdirectory:"Charts") else { return nil }
            return try? String(contentsOf:url,encoding:.utf8)
        }
        guard let template = asset("report","html"), let engine = asset("echarts.common.min","js"),
              let data = try? JSONEncoder().encode(SessionRhythm(report)),
              let json = String(data:data,encoding:.utf8) else { return nil }
        return template.replacingOccurrences(of:"/*DATA*/{}",with:json)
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
    @State var date:Date
    @State private var stats = CourtStats()
    @State private var error = false
    @State private var loading = true
    private var month: MonthTotal { MonthTotal(games,date:date) }
    private let accent = primaryBlue
    private var summary: String {
        "疾风羽球 · \(date.formatted(date:.abbreviated,time:.omitted))\n训练 \(stats.games) 次 · \(elapsed(stats.duration))\n当月 \(month.count) 次 · \(elapsed(month.seconds))\n平均心率 \(number(stats.mean)) BPM · \(number(stats.kcal)) 千卡\n估算挥拍 \(count(stats.swings ?? 0)) 次 · 高远球 \(count(stats.clear)) 次 · 杀球 \(count(stats.smash)) 次 · 最大连拍 \(count(stats.longest)) 次 · 最高估算拍速 \(number(stats.fastest)) km/h · 杀球最高拍速 \(number(stats.fastestSmash)) km/h · 杀球平均拍速 \(number(stats.averageSmashSpeed)) km/h"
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
                    Text("击球分布").font(.title3.bold())
                    distribution("正手","反手",stats.forehand)
                    distribution("上手球","下手球",stats.high)
                    Text("高远球 \(count(stats.clear)) 次   ·   杀球 \(count(stats.smash)) 次").font(.callout)
                    Text("动作和拍速为估算。— 表示无数据。").font(.footnote).foregroundStyle(.secondary)
                }
            }.padding(20)
        }.background(courtWash.ignoresSafeArea()).navigationTitle("当天统计").compactTitle()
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
            Text("当月累计 \(Int(month.seconds)/3600) 小时 \(Int(month.seconds)/60%60) 分").foregroundStyle(.secondary)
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

private struct DataCenter: View {
    private func dataValue(_ label:String,_ value:String)->some View {
        VStack(spacing:6) {
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption).opacity(0.9)
        }.frame(maxWidth:.infinity)
    }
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

    @State private var total = 0
    @State private var lastBackup = UserDefaults.standard.object(forKey:"lastTrainingBackup") as? Date
    #if os(iOS)
    @ObservedObject private var library = VideoLibrary.shared
    private var storage:String {
        let bytes = library.clips.reduce(Int64(0)) { sum, clip in
            sum + Int64((try? clip.url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)
        }
        return ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)
    }
    #endif
    private func refreshCounts() {
        total = (try? Archive.files().count) ?? 0
        #if os(iOS)
        library.reload()
        #endif
    }
    @State private var importing = false
    @State private var exporting = false
    @State private var document = BackupDocument()
    @State private var message = ""
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    ClubHeader(category:"本机资料",title:"数据中心")
                    #if os(iOS)
                    HStack {
                        dataValue("训练记录","\(total) 场")
                        dataValue("本机视频","\(library.clips.count) 段")
                        dataValue("视频占用",storage)
                    }.padding(.vertical,20).foregroundStyle(.white).background(drawAction,in:RoundedRectangle(cornerRadius:18))
                    Text("复盘与分享").font(.headline)
                    VStack(spacing:12) {
                        NavigationLink {
                            VideoExports()
                        } label: {
                            backupRow("视频击球分析","对比手表挥拍和击球声，分享视频或逐拍表","waveform")
                        }
                        Divider()
                        TrainingTableExport {
                            backupRow("导出训练表格","每场一行，适合用 Excel 或 Numbers 对比","tablecells")
                        }
                    }.buttonStyle(.plain).courtPanel()
                    Text("换机与恢复").font(.headline)
                    #endif
                    VStack(alignment:.leading,spacing:12) {
                        Button {
                            do {
                                let recordings = try Archive.files().map { try Archive.read($0) }
                                let courts = Dictionary(uniqueKeysWithValues:recordings.map { ($0.game.id.uuidString,Archive.court($0.game.id)) })
                                document = BackupDocument(data:try JSONEncoder().encode(TrainingBackup(recordings:recordings,courts:courts)))
                                exporting = true
                            } catch { message = "导出失败：" + error.localizedDescription }
                        } label: {
                            backupRow("备份训练记录",lastBackup.map { "上次导出 "+$0.formatted(date:.abbreviated,time:.shortened) } ?? "换机或卸载前，保存一份 JSON 文件","square.and.arrow.up")
                        }
                        Divider()
                        Button { importing = true } label: {
                            backupRow("从备份恢复","选择 JSON 文件，重复场次自动跳过","square.and.arrow.down")
                        }
                    }.buttonStyle(.plain).courtPanel()
                    if !message.isEmpty { Text(message).foregroundStyle(primaryBlue).courtPanel() }
                    VStack(alignment:.leading,spacing:10) {
                        Label("哪些需要单独保存？",systemImage:"info.circle").font(.headline).foregroundStyle(ink)
                        Text("备份包含训练数据和场地备注。视频请在复盘列表中单独分享保存。轮转球局、校时和标记仅保存在本机。")
                        Text("导入不会写入 Apple 健康。备份包含个人健康数据，请妥善保存。")
                    }.font(.subheadline).foregroundStyle(slate).courtPanel()
                }.padding(20)
            }.background(courtWash.ignoresSafeArea())
            .onAppear { refreshCounts() }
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
                    refreshCounts()
                    message = "已导入 \(added) 场，跳过重复 \(skipped) 场"
                    #if os(iOS)
                    NotificationCenter.default.post(name:Transfer.changed,object:nil)
                    #endif
                } catch { message = "导入未完成：" + error.localizedDescription }
            }
            .fileExporter(isPresented:$exporting,document:document,contentType:.json,defaultFilename:"疾风羽球训练备份") { result in
                switch result {
                case .success:
                    lastBackup = Date()
                    UserDefaults.standard.set(lastBackup,forKey:"lastTrainingBackup")
                    message = "备份已导出"
                case .failure(let error): message = "导出失败：" + error.localizedDescription
                }
            }
        }
    }
}
