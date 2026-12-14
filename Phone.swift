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
    @State private var query = ""
    @State private var courts = [UUID:String]()
    @State private var games = [Game]()
    @State private var error = ""
    @State private var loading = false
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
        games.insert(Game(id:UUID(),start:now.addingTimeInterval(-length),end:now,duration:length,energy:length/11.25),at:0)
    }
    #else
    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            games = try Archive.files().map { try Archive.read($0).game }.sorted { $0.start > $1.start }
            courts = Dictionary(uniqueKeysWithValues:games.map { ($0.id,Archive.court($0.id)) })
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    #endif
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Label("疾风羽球   /   RALLY",systemImage:"figure.badminton").font(.headline).foregroundStyle(teal)
                    HStack {
                        Text("运动记录").font(.largeTitle.bold())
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
                    if games.isEmpty && !loading {
                        VStack(alignment:.leading,spacing:10) {
                            Text("还没有可见的场次").font(.headline)
                            Text("打开手表上的开关，打完球后关闭。每次开关对应一条记录。")
                            #if os(iOS)
                            Text("已记录？请等待手表传输，或在手表上点重传。报表仅存本机。").font(.footnote)
                            #endif
                        }.card()
                    }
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
                }.padding(20)
            }.background(wash.ignoresSafeArea())
            #if os(iOS)
            .task { await refresh() }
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
                    HStack(spacing:15) {
                        ZStack {
                            Circle().stroke(.white,lineWidth:9)
                            Circle().trim(from:0,to:CGFloat(part.end.timeIntervalSince(part.start)/max(1,game.end.timeIntervalSince(game.start))))
                                .stroke(AngularGradient(colors:[.mint,.cyan,.indigo,.mint],center:.center),style:StrokeStyle(lineWidth:9,lineCap:.round)).rotationEffect(.degrees(-90))
                            VStack {
                                Text("时长").font(.caption)
                                Text(elapsed(selected == 0 ? game.duration : part.end.timeIntervalSince(part.start))).font(.headline.monospacedDigit())
                            }
                        }.frame(width:114,height:114)
                        VStack(alignment:.leading,spacing:7) {
                            Label("平均心率",systemImage:"heart.fill").foregroundStyle(coral)
                            Text(number(part.mean)+" 次/分").font(.title2.bold())
                            Text("最低 \(number(part.low)) · 最高 \(number(part.peak))").font(.callout)
                            Text("活动 \(number(selected == 0 ? game.energy ?? part.kcal : part.kcal)) 千卡").font(.callout)
                        }.frame(maxWidth:.infinity)
                    }.padding(.vertical,8)
                    if report.strokes != nil { StrokePanel(part:part) }
                    else { Text("未采集到手腕动作数据").card() }
                    VStack(alignment:.leading,spacing:12) {
                        Text("心率趋势   ·   \(clock(part.start)) – \(clock(part.end))").font(.headline)
                        if part.beats.isEmpty { Text("本时段未采集到心率，请检查手表权限及佩戴情况。") }
                        else {
                            Chart {
                                ForEach(part.shots.filter(\.smash)) { shot in
                                    RuleMark(x:.value("杀球",shot.time)).foregroundStyle(teal.opacity(0.35))
                                }
                                ForEach(part.beats) { beat in
                                PointMark(x:.value("时间",beat.time),y:.value("次/分",beat.bpm))
                                    .symbolSize(7).foregroundStyle(coral.opacity(0.76))
                                }
                            }.chartXScale(domain:part.start...part.end).chartXAxis { AxisMarks(values:.automatic(desiredCount:4)) { _ in
                                AxisValueLabel(format:.dateTime.hour().minute())
                            }}.frame(height:165)
                        }
                        if part.smashes > 0 { Text("红点为心率，绿色竖线为估计杀球时间").font(.caption) }
                    }.card()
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

struct StrokePanel: View {
    let part: Slice
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("击球分析  ·  估算").font(.headline)
            Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:14) {
                GridRow {
                    metric("挥拍",part.shots.count)
                    metric("杀球",part.smashes)
                    metric("最长连拍",part.longest)
                }
                GridRow {
                    metric("正手",part.forehands)
                    metric("反手",part.shots.count-part.forehands)
                    VStack(alignment:.leading) {
                        Text("最高 km/h").font(.caption)
                        Text(number(part.fastest)).font(.title2.bold()).foregroundStyle(teal)
                    }
                }
                GridRow {
                    metric("上手",part.overheads)
                    metric("下手",part.shots.count-part.overheads)
                    VStack(alignment:.leading) {
                        Text("均速 km/h").font(.caption)
                        Text(number(part.shots.isEmpty ? nil : part.shots.reduce(0){ $0+$1.speed } / Double(part.shots.count)))
                            .font(.title2.bold()).foregroundStyle(teal)
                    }
                }
            }
            Text("疑似高远球  \(part.shots.filter { $0.clear == true }.count) 次").font(.callout.bold()).foregroundStyle(teal)
            Text("拍速由腕部角速度估算，非球速。动作分类未校准，连拍按相邻挥拍间隔不超过 3 秒统计。").font(.caption).foregroundStyle(.secondary)
        }.card()
    }
    func metric(_ label: String, _ value: Int) -> some View {
        VStack(alignment:.leading) {
            Text(label).font(.caption)
            Text(String(value)).font(.title2.bold()).foregroundStyle(teal)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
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
