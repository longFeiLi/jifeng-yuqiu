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
    @State private var manualID:Int?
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
            apply(saved ?? result.0.court,to:result.0)

        } catch is CancellationError { }
        catch { self.error = "分析未完成 · "+error.localizedDescription }
    }
    private func apply(_ court:CourtMap?,to film:MatchFilm) {
        map = court
        let view = film.roster(court)
        self.film = view
        groups = view.exchanges(sounds:sounds,map:court)
        reports = (1...4).map { PlayerReport(id:$0,film:view,groups:groups) }
        manualID = nil
        calibrating = false
        points = []
    }
    private func jump(_ t:Double) {
        player.pause()
        player.seek(to:CMTime(seconds:max(0,t),preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
    }
    private func replay(_ t:Double) {
        jump(t-0.65)
        player.playImmediately(atRate:0.5)
        showList = false
        rosterOpen = false
    }
    var body:some View {
        GeometryReader { g in
            let portrait = g.size.height>g.size.width
            let width = min(max(g.size.width,g.size.height),min(g.size.width,g.size.height)*16/9)
            let height = width*9/16
            TimelineView(.periodic(from:.now,by:0.09)) { _ in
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
        .onDisappear { player.pause() }
        .fileExporter(isPresented:$exporting,document:export,contentType:.commaSeparatedText,defaultFilename:"疾风羽球回合解析") {
            if case .failure(let problem) = $0 { exportError = problem.localizedDescription }
        }
        .alert("导出失败",isPresented:Binding(get:{ !exportError.isEmpty },set:{ _ in exportError = "" })) { Button("好") {} } message: { Text(exportError) }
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
                Button { dismiss() } label: { Image(systemName:"xmark.circle.fill").font(.title3) }.accessibilityLabel("关闭")
                Text("疾风羽球").font(.headline.bold()).foregroundStyle(gold)
                Text("比赛复盘").foregroundStyle(dim)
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
                }.disabled(film == nil)
                Button {
                    player.pause()
                    export = CSVFile(Exchange.table(groups,map:map))
                    exporting = true
                } label: { Image(systemName:"square.and.arrow.up") }.disabled(groups.isEmpty).accessibilityLabel("导出回合明细")
                Button("数据明细") { player.pause(); details = true }.disabled(film == nil)
            }.font(.caption.bold()).frame(height:30).padding(.horizontal,8)
            HStack(spacing:6) {
                VStack(spacing:3) {
                    ZStack {
                        RealFootage(player:player)
                        if let film,!film.frames.isEmpty {
                            trace(film,time:t)
                        }
                    }.frame(width:w,height:w/aspect).clipped().contentShape(Rectangle())
                        .onTapGesture(coordinateSpace:.local) { p in
                            if calibrating,let film = raw {
                                points.append(CGPoint(x:p.x/w,y:p.y*aspect/w))
                                if points.count == 4 {
                                    if let court = CourtMap(points,usingNet:usingNet) {
                                        UserDefaults.standard.set(try? JSONEncoder().encode(court),forKey:clip.cornerKey)
                                        apply(court,to:film)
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
    private func trace(_ film:MatchFilm,time t:Double)->some View {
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
            if let ball = film.frames[i].ball { dot(ball,gold,3) }
            for p in film.frames[i].players {
                dot(p.foot,ice,2.5)
                let q = loc(CGPoint(x:p.shoulder.x,y:p.shoulder.y-p.height*0.8))
                ctx.draw(Text("P\(p.id)").font(.system(size:10,weight:.black)).foregroundColor(ice),at:q)
            }
        }.allowsHitTesting(false)
    }
    private func tip(_ hit:RallyHit?)->String {
        if calibrating { return "依次点选 · "+(usingNet ? ["远端左底角","远端右底角","右网柱底部","左网柱底部"] : ["远端左底角","远端右底角","近端右底角","近端左底角"])[min(points.count,3)] }
        guard let film else { return "正在读取画面。架固定机位、拍全两侧底线，便于判断站位。" }
        guard let hit,let person = hit.player else { return "蓝点为球员站位，金线为画面球路。点球员复盘查看四人动作。" }
        if let manualID,manualID != person.id { return "当前为 P\(person.id) 的击球。选中 P\(manualID) 的一拍可查看个人建议。" }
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
        return "P\(person.id) · 半速核对触球前的举拍和击球后还原。画面不足以判断动作优劣。"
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
                Text(rosterOpen ? "球员复盘" : "回合解析").font(.subheadline.bold()).foregroundStyle(gold)
                Spacer()
                Button(showList ? "返回":"目录 \(groups.count)") { rosterOpen = false; showList.toggle() }.foregroundStyle(ice)
            }
            if !error.isEmpty {
                Text(error).lineLimit(3)
                Button("重试") { retry += 1 }
            } else if let film {
                if groups.isEmpty && !rosterOpen {
                    Text("未识别到可靠的回合。可检查球路或校准场地后重试。").foregroundStyle(dim)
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
                    HStack(alignment:.firstTextBaseline) {
                        Text("\(group.hits.prefix { $0.time<=t }.count)").font(.system(size:32,weight:.heavy,design:.rounded)).foregroundStyle(gold)
                        Text("/ \(group.hits.count) 拍 · 估算").foregroundStyle(dim)
                    }
                    if let person = hit?.player {
                        Button {
                            manualID = manualID == person.id ? nil : person.id
                        } label: {
                            Text(manualID == person.id ? "我的球员 P\(person.id) ✓" : "设 P\(person.id) 为我").foregroundStyle(ice)
                        }
                        if let q = map?.floor(person.foot) {
                            Text(String(format:"站位 %.1f × %.1f 米",q.x,q.y)).monospacedDigit()
                        }
                    }
                    courtView(film.frames[film.index(t)]).frame(height:58)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing:5) {
                                ForEach(group.hits) { event in
                                    Button { replay(event.time) } label: {
                                        HStack(spacing:4) {
                                            Text(tick(event.time)).monospacedDigit()
                                            Text(event.player.map{"P\($0.id)"} ?? "?")
                                            Spacer(minLength:1)
                                            Text(event.kind)
                                        }.font(.system(size:11,weight:.medium)).lineLimit(1).minimumScaleFactor(0.7)
                                            .foregroundStyle(hit?.time == event.time ? gold : .white).padding(6)
                                            .background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:6))
                                    }.id(event.time)
                                }
                            }
                        }.onChange(of:hit?.time) { if let hit { proxy.scrollTo(hit.time,anchor:.center) } }
                    }
                } else {
                    Text(showList ? "选择回合半速回看" : "回合间隙").foregroundStyle(ice)
                    ScrollView {
                        LazyVStack(spacing:9) {
                            ForEach(groups) { item in
                                Button { replay(item.start) } label: {
                                    VStack(spacing:5) {
                                        HStack {
                                            Text("第 \(item.id) 回合")
                                            Spacer()
                                            Text("\(item.hits.count) 拍").foregroundStyle(gold)
                                        }
                                        HStack {
                                            Text(tick(item.start))
                                            Spacer()
                                            Text(item.mode)
                                        }.foregroundStyle(dim)
                                    }.padding(8).background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:7))
                                }.foregroundStyle(.white)
                            }
                        }
                    }
                }
                Text(map == nil ? "未校准 · 球路为二维估算" : "估算 · 原点为远端左角").font(.caption2).foregroundStyle(dim)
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
        Button { manualID = nil; replay(time) } label: {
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
                ctx.fill(Path(ellipseIn:CGRect(x:x-3,y:y-3,width:6,height:6)),with:.color(p.id == manualID ? gold:ice))
            }
        }
    }
}
#endif
