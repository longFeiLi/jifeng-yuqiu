#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import AVKit
import AVFoundation

private let gold = Color(red:1,green:0.70,blue:0.22)
private let ice = Color(red:0.45,green:0.83,blue:1)
private let panel = Color(red:0.068,green:0.078,blue:0.096)
private let dim = Color(white:0.72)

private final class MatchLayer:UIView {
    override class var layerClass:AnyClass { AVPlayerLayer.self }
    var video:AVPlayerLayer { layer as! AVPlayerLayer }
}

private struct RealFootage:UIViewRepresentable {
    let player:AVPlayer
    func makeUIView(context:Context)->MatchLayer {
        let view = MatchLayer()
        view.video.player = player
        view.video.videoGravity = .resizeAspect
        return view
    }
    func updateUIView(_ view:MatchLayer,context:Context) {}
}

extension Clip {
    var analysisCache:URL { URL.cachesDirectory.appendingPathComponent("rally-v1-"+id+".plist") }
    var soloKey:String { "solo-v1-"+id }
    var headCache:URL { URL.cachesDirectory.appendingPathComponent("head-v2-"+id+".json") }
    var speedKey:String { "racket-v1-"+id }
    var cornerKey:String { "court-v1-"+id }
}

private func tick(_ t:Double)->String {
    let tenths = max(0,Int(t*10))
    return String(format:"%02d:%02d.%d",tenths/600,tenths/10%60,tenths%10)
}

struct RallyStudio:View {
    let clip:Clip
    @Environment(\.dismiss) private var dismiss
    @State private var player:AVPlayer
    @State private var raw:MatchFilm?
    @State private var reports = [PlayerReport]()
    @State private var usingNet = true
    @State private var rosterOpen = false
    @State private var film:MatchFilm?
    @State private var groups = [Exchange]()
    @State private var sounds = [Double]()
    @State private var map:CourtMap?
    @State private var points = [CGPoint]()
    @State private var calibrating = false
    @State private var duration = 0.0
    @State private var aspect = 16.0/9
    @State private var progress = 0.0
    @State private var error = ""
    @State private var details = false
    @State private var showPaths = true
    @State private var showList = false
    @State private var retry = 0
    @State private var swapped = false
    @State private var exporting = false
    @State private var export = CSVFile()
    @State private var exportError = ""
    @State private var cutting:Int?
    @State private var result:Clip?
    @State private var revision = 0
    @State private var scanningHeads = false
    @State private var scanFailed = false
    @State private var frameRate = 30.0
    @State private var speeds = [String:Int]()
    private func cut(_ group:Exchange) {
        guard cutting == nil else { return }
        player.pause()
        cutting = group.id
        let range = group.cutRange(in:groups,duration:duration)
        Task {
            defer { cutting = nil }
            do {
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mov")
                defer { try? FileManager.default.removeItem(at:temp) }
                try await RallyCut.render(source:clip.url,range:range,to:temp)
                let length = try await AVURLAsset(url:temp).load(.duration).seconds
                let start = clip.start.addingTimeInterval(range.lowerBound)
                let id = (clip.hasCaptureTime ? "I-" : "U-")+"R"+String(group.id)+"-"+UUID().uuidString+"-"+String(length)
                let name = "\(Int64(start.timeIntervalSince1970*1000))_\(id)" + (clip.match.map { "_"+$0.key } ?? "")
                let target = try Clip.folder().appendingPathComponent(name+".mov")
                try FileManager.default.moveItem(at:temp,to:target)
                guard let saved = Clip(target) else { throw CocoaError(.fileReadCorruptFile) }
                VideoLibrary.shared.reload()
                result = saved
            } catch { exportError = error.localizedDescription }
        }
    }
    private func scissors(_ group:Exchange)->some View {
        Button { cut(group) } label: {
            Group {
                if cutting == group.id { ProgressView() }
                else { Image(systemName:"scissors").font(.system(size:14,weight:.semibold)).foregroundStyle(gold) }
            }.frame(width:29,height:29).background(gold.opacity(0.12),in:RoundedRectangle(cornerRadius:7))
                .frame(width:40,height:40).contentShape(Rectangle())
        }.disabled(cutting != nil).accessibilityLabel("剪出第\(group.id)回合")
    }
    private func ballLabel(_ hit:RallyHit)->String {
        let kind = hit.kind == "待确认" ? "击球" : hit.kind
        if let value = speeds[String(hit.time)] { return "\(kind) · 拍速 ≈\(value) km/h" }
        return kind+" · 拍速 —"
    }
    private func speed(_ hit:RallyHit)->String {
        if let value = speeds[String(hit.time)] { return "拍头 ≈\(value) km/h" }
        return scanningHeads ? "拍头识别中" : "拍头未识别"
    }
    private struct CachedHeads:Codable {
        let court:CourtMap
        let times:[Double]
        let speeds:[String:Int]
    }
    private func readHeads() async {
        guard let film,let map,!groups.isEmpty else { return }
        let hits = groups.flatMap(\.hits)
        let times = hits.map(\.time)
        let file = clip
        let generation = revision
        if let data = try? Data(contentsOf:file.headCache),
           let saved = try? JSONDecoder().decode(CachedHeads.self,from:data),saved.court == map,saved.times == times {
            speeds = saved.speeds
            scanningHeads = false
            return
        }
        scanningHeads = true
        scanFailed = false
        let scan = Task.detached(priority:.utility) {
            try await HeadScan.scan(file.url,film:film,hits:hits) { partial in
                Task { @MainActor in
                    if revision == generation && scanningHeads { speeds = partial }
                }
            }
        }
        do {
            let values = try await withTaskCancellationHandler(operation:{ try await scan.value },onCancel:{ scan.cancel() })
            guard !Task.isCancelled,generation == revision else { return }
            speeds = values
            let cache = CachedHeads(court:map,times:times,speeds:values)
            try? JSONEncoder().encode(cache).write(to:file.headCache,options:.atomic)
        } catch {
            guard !Task.isCancelled,generation == revision else { return }
            scanFailed = true
        }
        scanningHeads = false
    }
    init(clip:Clip) {
        self.clip = clip
        _player = State(initialValue:AVPlayer(url:clip.url))
    }
    private var time:Double {
        let t = player.currentTime().seconds
        return t.isFinite ? max(0,min(duration,t)) : 0
    }
    private func open() async {
        error = ""
        progress = 0
        do {
            let video = AVURLAsset(url:clip.url)
            let length = try await video.load(.duration).seconds
            guard length.isFinite,length>0,let first = try await video.loadTracks(withMediaType:.video).first else { throw CocoaError(.fileReadCorruptFile) }
            duration = length
            let fps = Double(try await first.load(.nominalFrameRate))
            frameRate = fps.isFinite && fps>0 ? min(60,max(24,fps)) : 30
            let transform = try await first.load(.preferredTransform)
            let size = try await first.load(.naturalSize).applying(transform)
            if size.height != 0 { aspect = abs(size.width/size.height) }
            let file = clip
            let scan = Task.detached(priority:.userInitiated) { () throws -> (MatchFilm,[Double]) in
                if let data = try? Data(contentsOf:file.analysisCache),
                   let result = try? PropertyListDecoder().decode(MatchFilm.self,from:data) {
                    return (result,(try? await AudioScan.scan(file)) ?? [])
                }
                guard let url = Bundle.main.url(forResource:"TrackNet",withExtension:"mlmodelc") else { throw CocoaError(.fileNoSuchFile) }
                let engine = try ShuttleScan(modelURL:url)
                let result = try await engine.read(url:file.url) { amount in
                    Task { @MainActor in progress = amount }
                }
                try Task.checkCancellation()
                if let cache = try? PropertyListEncoder().encode(result) { try? cache.write(to:file.analysisCache,options:.atomic) }
                return (result,(try? await AudioScan.scan(file)) ?? [])
            }
            let result = try await withTaskCancellationHandler(operation:{ try await scan.value },onCancel:{ scan.cancel() })
            try Task.checkCancellation()
            sounds = result.1
            let saved = UserDefaults.standard.data(forKey:clip.cornerKey).flatMap { try? JSONDecoder().decode(CourtMap.self,from:$0) }
            raw = result.0
            await apply(saved ?? result.0.court,to:result.0)

        } catch is CancellationError { }
        catch { self.error = "分析未完成 · "+error.localizedDescription }
    }
    private func apply(_ court:CourtMap?,to film:MatchFilm) async {
        let sounds = self.sounds
        let output = await Task.detached(priority:.userInitiated) {
            let view = film.roster(court)
            let groups = view.exchanges(sounds:sounds,map:court)
            return (view,groups,(1...4).map { PlayerReport(id:$0,film:view,groups:groups) })
        }.value
        guard !Task.isCancelled else { return }
        map = court
        (self.film,groups,reports) = output
        speeds = [:]
        scanningHeads = false
        scanFailed = false
        revision += 1
        calibrating = false
        points = []
    }
    private func jump(_ t:Double) {
        player.pause()
        player.seek(to:CMTime(seconds:max(0,t),preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
    }
    private func replay(_ t:Double) {
        jump(t-0.65)
        player.play()
        showList = false
        rosterOpen = false
    }
    var body:some View {
        GeometryReader { g in
            let portrait = g.size.height>g.size.width
            let width = min(max(g.size.width,g.size.height),min(g.size.width,g.size.height)*16/9)
            let height = width*9/16
            TimelineView(.periodic(from:.now,by:0.08)) { _ in
                board(time,width:width,height:height)
            }
            .frame(width:width,height:height)
            .rotationEffect(.degrees(portrait ? (swapped ? -90 : 90) : 0))
            .position(x:g.size.width/2,y:g.size.height/2)
        }.background(Color.black.ignoresSafeArea()).foregroundStyle(.white).tint(gold)
        .preferredColorScheme(.dark).statusBarHidden().persistentSystemOverlays(.hidden)
        .task(id:retry) {
            let previous = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            defer { UIApplication.shared.isIdleTimerDisabled = previous }
            await open()
        }
        .task(id:revision) { await readHeads() }
        .onDisappear { player.pause() }
        .fileExporter(isPresented:$exporting,document:export,contentType:.commaSeparatedText,defaultFilename:"疾风羽球回合解析") {
            if case .failure(let problem) = $0 { exportError = problem.localizedDescription }
        }
        .alert("导出失败",isPresented:Binding(get:{ !exportError.isEmpty },set:{ _ in exportError = "" })) { Button("好") {} } message: { Text(exportError) }
        .sheet(item:$result) { saved in
            VStack(spacing:20) {
                Label("已剪好，保存在「视频」",systemImage:"checkmark.circle.fill").foregroundStyle(gold).font(.headline)
                Text("时长 "+tick(saved.end.timeIntervalSince(saved.start))+" · 原片已保留")
                ShareLink(item:saved.url) { Label("分享或存储视频",systemImage:"square.and.arrow.up") }.buttonStyle(.borderedProminent)
                Button("返回目录") { result = nil; showList = true; rosterOpen = false }
            }.presentationDetents([.medium])
        }
        .sheet(isPresented:$details) {
            ClipReview(clip:clip,visualTimes:groups.flatMap { $0.hits.map(\.time) })
                .preferredColorScheme(.light).foregroundStyle(RallyPalette.navy).tint(primaryBlue)
        }
    }
    private func board(_ t:Double,width:CGFloat,height:CGFloat)->some View {
        let group = groups.first { t >= $0.start-0.75 && t <= $0.end+0.65 }
        let hit = group?.hits.last { $0.time <= t }
        let available = width*0.665
        let h = height-114
        let w = min(available,h*aspect)
        return VStack(spacing:4) {
            HStack(spacing:10) {
                Button { dismiss() } label: { Image(systemName:"xmark.circle.fill").font(.title3) }.disabled(cutting != nil).accessibilityLabel("关闭")
                Text("疾风羽球").font(.headline.bold()).foregroundStyle(gold)
                Text(cutting.map { "剪辑第\($0)回合…" } ?? "比赛复盘").foregroundStyle(dim)
                Spacer()
                Button { swapped.toggle() } label: { Image(systemName:"rotate.right") }.accessibilityLabel("翻转画面")
                Button { showPaths.toggle() } label: { Image(systemName:showPaths ? "eye" : "eye.slash") }.accessibilityLabel("球路显示")
                if calibrating {
                    Button(usingNet ? "半场标定" : "全场标定") { usingNet.toggle(); points = [] }
                } else {
                    Button(rosterOpen ? "返回比赛":"球员复盘") { rosterOpen.toggle(); showList = false }
                        .disabled(film == nil).foregroundStyle(ice)
                }
                Button(calibrating ? "取消" : "校准场地") {
                    player.pause()
                    points = []
                    calibrating.toggle()
                }.disabled(film == nil || cutting != nil)
                Button {
                    player.pause()
                    export = CSVFile(Exchange.table(groups,map:map))
                    exporting = true
                } label: { Image(systemName:"square.and.arrow.up") }.disabled(groups.isEmpty).accessibilityLabel("导出回合明细")
                Button("数据明细") { player.pause(); details = true }.disabled(film == nil || cutting != nil)
            }.font(.caption.bold()).frame(height:30).padding(.horizontal,8)
            HStack(spacing:6) {
                VStack(spacing:3) {
                    ZStack {
                        RealFootage(player:player)
                        if let film,!film.frames.isEmpty {
                            TimelineView(.animation(minimumInterval:1/frameRate,paused:player.rate == 0)) { _ in
                                let now = time
                                let current = groups.first { now >= $0.start-0.75 && now <= $0.end+0.65 }
                                ZStack {
                                    trace(film,time:now,hit:current?.hits.last { $0.time <= now })
                                    if !calibrating,showPaths,let group = current {
                                        Text("\(group.count(at:now)) 拍")
                                            .font(.system(size:14,weight:.bold,design:.rounded).monospacedDigit())
                                            .foregroundStyle(gold).padding(.horizontal,10).padding(.vertical,5)
                                            .background(.black.opacity(0.8),in:Capsule()).padding(8)
                                            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                                            .allowsHitTesting(false)
                                    }
                                }
                            }
                        }
                    }.frame(width:w,height:w/aspect).clipped().contentShape(Rectangle())
                        .onTapGesture(coordinateSpace:.local) { p in
                            if calibrating,let film = raw {
                                points.append(CGPoint(x:p.x/w,y:p.y*aspect/w))
                                if points.count == 4 {
                                    if let court = CourtMap(points,usingNet:usingNet) {
                                        UserDefaults.standard.set(try? JSONEncoder().encode(court),forKey:clip.cornerKey)
                                        UserDefaults.standard.removeObject(forKey:clip.speedKey)
                                        points = []
                                        calibrating = false
                                        Task { await apply(court,to:film) }
                                    } else { points = [] }
                                }
                            } else { playPause() }
                        }
                        .frame(width:available,height:h)
                    HStack(spacing:8) {
                        Button { playPause() } label: { Image(systemName:player.rate == 0 ? "play.fill":"pause.fill").frame(width:26,height:26) }
                        Text(tick(t)).monospacedDigit()
                        Slider(value:Binding(get:{ t },set:{ jump($0) }),in:0...max(0.1,duration))
                        Text(tick(duration)).foregroundStyle(dim).monospacedDigit()
                        Button { player.playImmediately(atRate:player.rate == 0.5 ? 1:0.5) } label: { Text(player.rate == 0.5 ? "1×":"½×").frame(width:26,height:26) }
                    }.font(.caption.bold()).padding(.horizontal,6).frame(height:26)
                    advice(hit).frame(width:available,height:42)
                }.frame(width:available)
                sidePanel(t,group:group,hit:hit)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).background(panel,in:RoundedRectangle(cornerRadius:10))
            }
        }.font(.caption)
    }
    private func playPause() {
        if player.rate == 0 {
            if time >= duration-0.04 { jump(0) }
            player.play()
        } else { player.pause() }
    }
    private func trace(_ film:MatchFilm,time t:Double,hit:RallyHit?)->some View {
        Canvas { ctx,size in
            func loc(_ p:CGPoint)->CGPoint { CGPoint(x:p.x*size.width,y:p.y*size.height) }
            func dot(_ p:CGPoint,_ color:Color,_ r:Double) {
                let q = loc(p)
                ctx.fill(Path(ellipseIn:CGRect(x:q.x-r,y:q.y-r,width:r*2,height:r*2)),with:.color(color))
            }
            if calibrating {
                for p in points { dot(p,gold,5) }
                return
            }
            guard showPaths else { return }
            let i = film.index(t)
            var path = Path()
            var last:CGPoint?
            var previous = -1.0
            for f in film.frames[max(0,i-60)...i] where t-f.time < 0.55 {
                guard let p = f.ball else { continue }
                if let q = last,f.time-previous<0.10,hypot(p.x-q.x,p.y-q.y)<0.28 { path.addLine(to:loc(p)) }
                else { path.move(to:loc(p)) }
                last = p
                previous = f.time
            }
            ctx.stroke(path,with:.color(gold.opacity(0.86)),lineWidth:1.6)
            for p in film.frames[i].players {
                dot(p.foot,ice,2.5)
                let q = loc(CGPoint(x:p.shoulder.x,y:p.shoulder.y-p.height*0.8))
                ctx.draw(Text("P\(p.id)").font(.system(size:10,weight:.black)).foregroundColor(ice),at:q)
            }
            if let ball = film.displayBall(at:i) {
                dot(ball,.black.opacity(0.65),4)
                dot(ball,gold,3)
                if let hit,t-hit.time <= 1.5 {
                    let label = ctx.resolve(Text(ballLabel(hit)).font(.system(size:11,weight:.bold).monospacedDigit()).foregroundColor(gold))
                    let width = min(size.width-4,label.measure(in:size).width+16)
                    let point = loc(ball)
                    let x = min(size.width-width/2-2,max(width/2+2,point.x))
                    let above = point.y-18
                    let below = above < 12 || (above < 45 && x-width/2 < 72)
                    let y = below ? max(point.y+18,x-width/2 < 72 ? 47 : 12) : above
                    let box = CGRect(x:x-width/2,y:y-10,width:width,height:20)
                    ctx.fill(Path(roundedRect:box,cornerRadius:10),with:.color(.black.opacity(0.84)))
                    ctx.draw(label,at:CGPoint(x:x,y:y))
                }
            }
        }.allowsHitTesting(false)
    }
    private func tip(_ hit:RallyHit?)->String {
        if calibrating { return "依次点选 · "+(usingNet ? ["远端左底角","远端右底角","右网柱底部","左网柱底部"] : ["远端左底角","远端右底角","近端右底角","近端左底角"])[min(points.count,3)] }
        guard let film else { return "正在读取画面。架固定机位、拍全两侧底线，便于判断站位。" }
        guard let hit,let person = hit.player else { return "蓝点为球员站位，金线为画面球路。点球员复盘查看四人动作。" }
        func sample(_ offset:Double)->Double? {
            let index = film.index(hit.time+offset)
            guard let p = film.frames[index].players.first(where:{ $0.id == person.id }),let wrist = p.hand else { return nil }
            return (wrist.y-p.shoulder.y)/p.height
        }
        if hit.point.y < person.shoulder.y {
            if let a = sample(-0.28),let b = sample(-0.38),min(a,b)>0.75 {
                return "P\(person.id) · 上手前右手仍接近腰部。若有准备时间，试着在移动中提前举拍。"
            }
            if let a = sample(-0.3),a < 0.35 { return "P\(person.id) · 这拍右手提前抬到肩附近。保留这个准备节奏，对比下一拍。" }
        }
        if let a = sample(0.45),let b = sample(0.6),min(a,b)>0.98 {
            return "P\(person.id) · 随挥后右手仍偏低。若回合继续，可更早把拍带回身前。"
        }
        if let p = map?.floor(person.foot),abs(p.y-6.7)<2.15 {
            return "P\(person.id) · 前场击球。回看触球后有没有及时收拍，给下一拍留出反应时间。"
        }
        return "P\(person.id) · 可用半速核对触球前的举拍和击球后还原。画面不足以判断动作优劣。"
    }
    private func advice(_ hit:RallyHit?)->some View {
        HStack(spacing:8) {
            Image(systemName:calibrating ? "viewfinder" : "lightbulb.fill").foregroundStyle(gold)
            Text(tip(hit)).font(.system(size:12,weight:.medium)).lineLimit(2).minimumScaleFactor(0.78)
            Spacer(minLength:0)
        }.padding(.horizontal,10).frame(maxHeight:.infinity).background(panel,in:RoundedRectangle(cornerRadius:8))
    }
    private func sidePanel(_ t:Double,group:Exchange?,hit:RallyHit?)->some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(showList ? "目录 · \(groups.count) 回合" : (rosterOpen ? "球员复盘" : "回合解析")).font(.subheadline.bold()).foregroundStyle(gold)
                Spacer()
                Button(showList ? "返回回放":"目录 · \(groups.count) 回合") { player.pause(); rosterOpen = false; showList.toggle() }.foregroundStyle(ice)
            }
            if !error.isEmpty {
                Text(error).lineLimit(3)
                Button("重试") { retry += 1 }
            } else if let film {
                if groups.isEmpty && !rosterOpen {
                    Text(map == nil ? "请先点「校准场地」圈定当前球场，再统计回合。" : "未识别到可靠的回合。可检查球路或校准场地后重试。").foregroundStyle(dim)
                }
                if !scanningHeads,!scanFailed,!showList,!rosterOpen,group == nil,
                   let fastest = speeds.max(by:{ $0.value < $1.value }),let stamp = Double(fastest.key) {
                    Button("回看最高估算拍速 · "+String(fastest.value)+" km/h") { jump(stamp+0.002) }.foregroundStyle(ice)
                }
                if scanFailed {
                    Button("拍头识别中断 · 重试") { revision += 1 }.foregroundStyle(ice)
                } else if scanningHeads {
                    Text("自动识别拍头中 · 可播放").font(.caption2).foregroundStyle(ice)
                }
                if rosterOpen {
                    ScrollView {
                        VStack(alignment:.leading,spacing:10) {
                            Text("按半场与衣着跟踪，交叉或换边可能换号。右手动作仅供参考。").font(.caption2).foregroundStyle(dim)
                            ForEach(reports) { r in
                                VStack(alignment:.leading,spacing:6) {
                                    HStack {
                                        Text(r.name).font(.caption.bold()).foregroundStyle(ice)
                                        Spacer()
                                        Text("\(r.hits.count) 拍").foregroundStyle(gold)
                                    }
                                    if let t = r.ready.first { cue("提前举拍",r.ready.count,t) }
                                    if let t = r.delayed.first { cue("检查准备",r.delayed.count,t) }
                                    if let t = r.low.first { cue("检查还原",r.low.count,t) }
                                    if let first = r.hits.first { cue("首拍回看",nil,first.time) }
                                    else { Text("暂无可靠触球").foregroundStyle(dim) }
                                }.padding(7).background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:8))
                            }
                            Text("击球人待确认 \(groups.flatMap(\.hits).filter { $0.player == nil }.count) 拍").foregroundStyle(dim)
                        }
                    }
                } else if let group,!showList {
                    HStack {
                        Text("第 \(group.id) 回合").font(.headline)
                        Spacer()
                        Text(group.mode).foregroundStyle(ice)
                    }
                    HStack {
                        VStack(alignment:.leading,spacing:5) {
                            Text(hit.map(speed) ?? "等待击球").foregroundStyle(gold).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
                            if let hit { Text(hit.kind).foregroundStyle(ice) }
                        }
                        Spacer(minLength:0)
                        scissors(group)
                    }
                    courtView(film.frames[film.index(t)]).frame(height:58)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing:5) {
                                ForEach(group.hits) { event in
                                    Button { jump(event.time+0.002) } label: {
                                        HStack(spacing:4) {
                                            Text(tick(event.time)).monospacedDigit()
                                            Text(event.player.map{"P\($0.id)"} ?? "?")
                                            Spacer(minLength:1)
                                            Text(event.kind)
                                            if let v = speeds[String(event.time)] { Text("\(v) km/h").foregroundStyle(ice) }
                                        }.font(.system(size:11,weight:.medium)).lineLimit(1).minimumScaleFactor(0.7)
                                            .foregroundStyle(hit?.time == event.time ? gold : .white).padding(6)
                                            .background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:6))
                                    }.id(event.time)
                                }
                            }
                        }.onChange(of:hit?.time) { if let hit { proxy.scrollTo(hit.time,anchor:.center) } }
                    }
                } else {
                    Text("本场估算拍数 · 剪刀另存").font(.caption2).foregroundStyle(dim)
                    ScrollView {
                        LazyVStack(spacing:4) {
                            ForEach(groups) { item in
                                HStack(spacing:5) {
                                    Button { replay(item.start) } label: {
                                        HStack(spacing:7) {
                                            Image(systemName:"play.fill").font(.caption2).foregroundStyle(gold)
                                            Text("第 \(item.id) 回合").bold()
                                            Spacer(minLength:2)
                                            Text("\(item.hits.count) 拍").bold().monospacedDigit().foregroundStyle(gold)
                                        }.lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal,9).frame(height:38)
                                            .background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:7))
                                    }.foregroundStyle(.white)
                                    scissors(item)
                                }
                            }
                        }
                    }
                }
                if !showList && group != nil { Text("拍头投影估算 · 不含纵深").font(.caption2).foregroundStyle(dim) }
            } else {
                Spacer()
                Text("\(Int(progress*100))%").font(.title.bold().monospacedDigit())
                ProgressView(value:progress)
                Text("本机逐帧分析中\n请保持此页打开").foregroundStyle(dim)
                Spacer()
            }
        }.padding(10)
    }
    private func cue(_ title:String,_ count:Int?,_ time:Double)->some View {
        Button { replay(time) } label: {
            HStack {
                Text(title+(count.map { " · \($0)" } ?? ""))
                Spacer()
                Text(tick(time)).monospacedDigit().foregroundStyle(gold)
            }.font(.caption2).foregroundStyle(.white)
        }
    }
    private func courtView(_ frame:RallyFrame)->some View {
        Canvas { ctx,size in
            guard let map else {
                ctx.draw(Text("点校准场地定位球员").font(.caption2).foregroundColor(ice),at:CGPoint(x:size.width/2,y:size.height/2))
                return
            }
            let scale = min((size.width-4)/13.4,(size.height-4)/6.1)
            let rect = CGRect(x:(size.width-scale*13.4)/2,y:2,width:13.4*scale,height:6.1*scale)
            ctx.fill(Path(rect),with:.color(ice.opacity(0.08)))
            var lines = Path(rect)
            for x in [0.76,4.72,6.7,8.68,12.64] {
                lines.move(to:CGPoint(x:rect.minX+x*scale,y:rect.minY))
                lines.addLine(to:CGPoint(x:rect.minX+x*scale,y:rect.maxY))
            }
            for y in [0.46,5.64] {
                lines.move(to:CGPoint(x:rect.minX,y:rect.minY+y*scale))
                lines.addLine(to:CGPoint(x:rect.maxX,y:rect.minY+y*scale))
            }
            ctx.stroke(lines,with:.color(ice.opacity(0.6)),lineWidth:0.8)
            for p in frame.players {
                guard let q = map.floor(p.foot) else { continue }
                let x = rect.minX+q.y*scale,y = rect.minY+q.x*scale
                ctx.fill(Path(ellipseIn:CGRect(x:x-3,y:y-3,width:6,height:6)),with:.color(ice))
            }
        }
    }
}
#endif
