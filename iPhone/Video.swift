#if os(iOS)
import SwiftUI
import AVFoundation
import AVKit
import UniformTypeIdentifiers
import WatchConnectivity

struct MatchRef: Equatable {
    let event: UUID
    let index: Int
    var key: String { "\(event.uuidString)_\(index)" }
}

struct Clip: Identifiable {
    let id: String
    let url: URL
    let start, end: Date
    let match: MatchRef?

    static func folder() throws -> URL {
        let url = URL.applicationSupportDirectory.appendingPathComponent("MatchVideos",isDirectory:true)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        return url
    }
    static func destination(_ match:MatchRef?) throws -> URL {
        let name = "\(Int64(Date().timeIntervalSince1970*1000))_\(UUID().uuidString)"
        return try folder().appendingPathComponent(name + (match.map { "_"+$0.key } ?? "") + ".mov")
    }
    init?(_ url:URL) {
        let parts = url.deletingPathExtension().lastPathComponent.components(separatedBy:"_")
        guard !url.lastPathComponent.hasSuffix(".pending.mov"),url.pathExtension == "mov", parts.count >= 2, let ms = Double(parts[0]),
              let values = try? url.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey]),
              (values.fileSize ?? 0)>0 else { return nil }
        id = parts[1]
        self.url = url
        start = Date(timeIntervalSince1970:ms/1000)
        end = values.contentModificationDate ?? start
        if parts.count == 4, let event = UUID(uuidString:parts[2]),let i = Int(parts[3]) {
            match = MatchRef(event:event,index:i)
        } else { match = nil }
    }
}

@MainActor final class VideoLibrary: ObservableObject {
    static let shared = VideoLibrary()
    @Published var clips:[Clip] = []
    @Published var error = ""
    func reload() {
        do {
            clips = try FileManager.default.contentsOfDirectory(at:Clip.folder(),includingPropertiesForKeys:[.contentModificationDateKey,.fileSizeKey])
                .compactMap(Clip.init).sorted { $0.start > $1.start }
        } catch { self.error = error.localizedDescription }
    }
    func attach(_ clip:Clip,to match:MatchRef) {
        let stem = clip.url.deletingPathExtension().lastPathComponent
        do {
            try FileManager.default.moveItem(at:clip.url,to:clip.url.deletingLastPathComponent().appendingPathComponent(stem+"_"+match.key+".mov"))
            reload()
        } catch { self.error = error.localizedDescription }
    }
    func delete(_ clip:Clip) {
        do {
            try FileManager.default.removeItem(at:clip.url)
            UserDefaults.standard.removeObject(forKey:"review."+clip.id)
            reload()
        }
        catch { self.error = error.localizedDescription }
    }
}

private final class CaptureRig: @unchecked Sendable {
    let session = AVCaptureSession()
    let movie = AVCaptureMovieFileOutput()
    let queue = DispatchQueue(label:"Rally.video.capture")
    private var configured = false
    func prepare() throws {
        if !configured {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            session.sessionPreset = .hd1920x1080
            guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera,for:.video,position:.back),
                  let mic = AVCaptureDevice.default(for:.audio) else { throw CocoaError(.featureUnsupported) }
            let inputs = try [camera,mic].map { try AVCaptureDeviceInput(device:$0) }
            do {
                for input in inputs {
                    guard session.canAddInput(input) else { throw CocoaError(.featureUnsupported) }
                    session.addInput(input)
                }
                guard session.canAddOutput(movie) else { throw CocoaError(.featureUnsupported) }
                session.addOutput(movie)
                movie.minFreeDiskSpaceLimit = 150_000_000
                configured = true
            } catch {
                session.inputs.forEach { session.removeInput($0) }
                throw error
            }
        }
        session.startRunning()
        guard session.isRunning else { throw CocoaError(.featureUnsupported) }
    }
}

@MainActor final class MatchCamera: NSObject, ObservableObject, AVCaptureFileOutputRecordingDelegate {
    static let shared = MatchCamera()
    fileprivate let rig = CaptureRig()
    @Published private(set) var state = "closed"
    @Published var issue = ""
    @Published var denied = false
    @Published var start = Date()
    @Published var count = 0
    private var match:MatchRef?
    private var screen:UUID?
    private var revision = UUID().uuidString
    private var target:URL?
    private var rotation:AVCaptureDevice.RotationCoordinator?
    var status:[String:String] { ["camera":state,"revision":revision] }
    private func change(_ value:String) {
        state = value
        revision = UUID().uuidString
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.activationState == .activated,session.isPaired,session.isWatchAppInstalled {
            try? session.updateApplicationContext(status)
            if session.isReachable && ["ready","recording","closed"].contains(value) {
                session.sendMessage(["cameraChanged":true],replyHandler:nil,errorHandler:nil)
            }
        }
    }
    func open(_ match:MatchRef?) async {
        guard screen == nil, target == nil else { return }
        let token = UUID()
        screen = token
        self.match = match
        count = 0
        issue = ""
        denied = false
        change("loading")
        for type in [AVMediaType.video,.audio] {
            let allowed = await AVCaptureDevice.requestAccess(for:type)
            guard screen == token else { return }
            if !allowed {
                denied = true
                issue = "请在设置中允许相机和麦克风，返回后重试。"
                change("closed")
                return
            }
        }
        let rig = rig
        let ok = await withCheckedContinuation { continuation in
            rig.queue.async {
                do { try rig.prepare(); continuation.resume(returning:true) }
                catch { continuation.resume(returning:false) }
            }
        }
        guard screen == token else { return }
        guard ok, let device = (rig.session.inputs.first as? AVCaptureDeviceInput)?.device else {
            issue = "无法启动相机或麦克风，请检查设备后重试。"
            change("closed")
            return
        }
        rotation = .init(device:device,previewLayer:nil)
        UIApplication.shared.isIdleTimerDisabled = true
        change("ready")
    }
    func close() {
        screen = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if state == "recording" { pause() }
        change("closed")
        let rig = rig
        rig.queue.async { rig.session.stopRunning() }
    }
    func command(_ action:String,version:String) {
        guard version == revision,screen != nil,UIApplication.shared.applicationState == .active else { return }
        if action == "pause" { pause() }
        if action == "record" { record() }
    }
    func record() {
        guard state == "ready",screen != nil,rig.session.isRunning,!rig.session.isInterrupted,
              let video = rig.movie.connection(with:.video),rig.movie.connection(with:.audio) != nil else { return }
        do {
            let url = try Clip.destination(match)
            if let bytes = try url.deletingLastPathComponent().resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity,
               bytes < rig.movie.minFreeDiskSpaceLimit {
                issue = "存储空间不足，请清理后再录制。"
                return
            }
            let angle = rotation?.videoRotationAngleForHorizonLevelCapture ?? 90
            if video.isVideoRotationAngleSupported(angle) { video.videoRotationAngle = angle }
            issue = ""
            target = url
            change("starting")
            rig.movie.startRecording(to:url.deletingPathExtension().appendingPathExtension("pending.mov"),recordingDelegate:self)
        } catch { issue = error.localizedDescription }
    }
    func pause() {
        guard state == "recording" else { return }
        change("saving")
        rig.movie.stopRecording()
    }
    nonisolated func fileOutput(_ output:AVCaptureFileOutput,didStartRecordingTo fileURL:URL,from connections:[AVCaptureConnection]) {
        Task { @MainActor in
            guard self.screen != nil,self.state == "starting" else { output.stopRecording(); return }
            self.start = Date()
            self.change("recording")
        }
    }
    nonisolated func fileOutput(_ output:AVCaptureFileOutput,didFinishRecordingTo fileURL:URL,from connections:[AVCaptureConnection],error:Error?) {
        let success = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        Task { @MainActor in
            guard let target = self.target else { return }
            self.target = nil
            if success {
                do {
                    try FileManager.default.moveItem(at:fileURL,to:target)
                    self.count += 1
                    VideoLibrary.shared.reload()
                } catch { self.issue = "保存失败 · "+error.localizedDescription }
            } else {
                try? FileManager.default.removeItem(at:fileURL)
                self.issue = "未能保存本段 · "+(error?.localizedDescription ?? "请检查存储空间")
            }
            if self.screen != nil { self.change("ready") }
        }
    }
}

private final class PreviewBox:UIView {
    override class var layerClass:AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview:AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}
private struct CameraPreview:UIViewRepresentable {
    let session:AVCaptureSession
    func makeUIView(context:Context) -> PreviewBox {
        let box = PreviewBox()
        box.preview.videoGravity = .resizeAspect
        box.preview.session = session
        return box
    }
    func updateUIView(_ view:PreviewBox,context:Context) {}
}

private struct CameraScreen:View {
    let match:MatchRef?
    @ObservedObject private var camera = MatchCamera.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var finishing = false
    private var recording:Bool { camera.state == "recording" }
    var body:some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session:camera.rig.session)
            VStack(spacing:14) {
                HStack {
                    Label("现场收音",systemImage:"mic.fill").font(.caption)
                    Spacer()
                    if recording {
                        Circle().fill(.red).frame(width:10,height:10)
                        Text(camera.start,style:.timer).monospacedDigit().fixedSize()
                    } else { Text("已保存 \(camera.count) 段") }
                    Spacer()
                    Button("完成") {
                        if recording { finishing = true; camera.pause() }
                        else { dismiss() }
                    }.disabled(camera.state == "starting" || camera.state == "saving")
                }.padding().background(.black.opacity(0.65),in:Capsule())
                Spacer()
                if !camera.issue.isEmpty {
                    Text(camera.issue).multilineTextAlignment(.center)
                    if camera.denied {
                        Button("打开设置") { openURL(URL(string:UIApplication.openSettingsURLString)!) }
                    }
                    if camera.state == "closed" {
                        Button("重试") { camera.close(); Task { await camera.open(match) } }
                    }
                }
                Spacer()
                VStack(spacing:10) {
                    Text(recording ? "暂停并保存本段" : camera.state == "saving" ? "正在保存" : camera.count > 0 ? "录制下一段" : "开始录制")
                        .font(.headline)
                    Button { recording ? camera.pause() : camera.record() } label: {
                        ZStack {
                            Circle().stroke(.white,lineWidth:3).frame(width:78,height:78)
                            Circle().fill(.red).frame(width:66,height:66)
                            if recording { Image(systemName:"pause.fill").font(.title2) }
                        }
                    }.disabled(!recording && camera.state != "ready")
                        .accessibilityLabel(recording ? "暂停并保存" : "录制")
                    Label("保持此页打开，可用手表遥控",systemImage:"applewatch").font(.caption)
                }.padding().frame(maxWidth:.infinity).background(.black.opacity(0.65),in:RoundedRectangle(cornerRadius:24))
            }.padding(.horizontal,16)
        }.foregroundStyle(.white).tint(.white)
        .task { await camera.open(match) }
        .onChange(of:camera.state) {
            if finishing && camera.state == "ready" {
                finishing = false
                if camera.issue.isEmpty { dismiss() }
            }
        }
        .onDisappear { camera.close() }
        .onChange(of:phase) { if phase == .background { camera.close(); dismiss() } }
        .onReceive(NotificationCenter.default.publisher(for:AVCaptureSession.runtimeErrorNotification,object:camera.rig.session)) { _ in
            camera.close()
            camera.issue = "录制设备出错，请重试。"
        }
        .onReceive(NotificationCenter.default.publisher(for:AVCaptureSession.wasInterruptedNotification,object:camera.rig.session)) { _ in
            camera.close()
            camera.issue = "相机或收音已中断，请重试。"
        }
    }
}

struct VideoHome:View {
    var match:MatchRef? = nil
    @ObservedObject private var library = VideoLibrary.shared
    @State private var capture = false
    @State private var choosing = false
    private var clips:[Clip] { library.clips.filter { match == nil || $0.match == match } }
    var body:some View {
        Group {
            if match == nil { NavigationStack { content } }
            else { content.navigationTitle("对局视频").compactTitle() }
        }
    }
    private var content:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:16) {
                ClubHeader(category:"比赛回看",title:match.map { "第 \($0.index+1) 局视频" } ?? "视频")
                VStack(alignment:.leading,spacing:16) {
                    Label("分段录像",systemImage:"video.fill").font(.title2.bold())
                    Text("架好手机，用手表开始或暂停。每次暂停都会保存一段带声音的视频。")
                        .font(.subheadline).lineSpacing(4)
                    Button { capture = true } label: {
                        Label("打开相机",systemImage:"camera.fill").font(.headline).foregroundStyle(primaryBlue)
                            .frame(maxWidth:.infinity).padding(.vertical,13).background(.white,in:Capsule())
                    }
                }.foregroundStyle(.white).padding(20).background(drawAction,in:RoundedRectangle(cornerRadius:22))
                if let match {
                    Button("添加已录片段",systemImage:"plus.circle") { choosing = true }
                        .sheet(isPresented:$choosing) {
                            NavigationStack {
                                List {
                                    ForEach(library.clips.filter { $0.match == nil }) { clip in
                                        Button(clip.start.formatted(date:.abbreviated,time:.standard)) {
                                            library.attach(clip,to:match); choosing = false
                                        }
                                    }
                                }.navigationTitle("选择未关联片段").compactTitle()
                                .toolbar { Button("取消") { choosing = false } }
                            }
                        }.disabled(!library.clips.contains { $0.match == nil })
                }
                HStack {
                    Text(match == nil ? "本机视频" : "本局视频").font(.headline)
                    Spacer()
                    Text("\(clips.count) 段").foregroundStyle(slate)
                }
                if clips.isEmpty {
                    ContentUnavailableView("还没有视频",systemImage:"film",description:Text("录完后，可在这里回看或分享。"))
                }
                if !library.error.isEmpty { Text(library.error).foregroundStyle(.red) }
                ForEach(clips) { ClipRow(clip:$0) }
                Text("视频仅保存在本机，不包含在训练导出中。卸载前请单独分享保存。").font(.caption).foregroundStyle(slate)
            }.padding(18)
        }.background(courtWash.ignoresSafeArea())
        .onAppear { library.reload() }
        .fullScreenCover(isPresented:$capture) { CameraScreen(match:match) }
    }
}

struct GameClips:View {
    let game:Game
    @ObservedObject private var library = VideoLibrary.shared
    var body:some View {
        let clips = library.clips.filter { $0.start <= game.end && $0.end >= game.start }
        VStack(alignment:.leading,spacing:10) {
            if !clips.isEmpty {
                Text("本场视频 · \(clips.count) 段").font(.headline)
                ForEach(clips) { ClipRow(clip:$0) }
            }
        }.onAppear { library.reload() }
    }
}

private struct ClipRow:View {
    let clip:Clip
    @State private var remove = false
    @State private var review = false
    @State private var thumbnail:UIImage?
    @State private var duration = ""
    var body:some View {
        HStack(spacing:12) {
            Button { review = true } label: {
                HStack {
                    ZStack {
                        Color.black
                        if let thumbnail { Image(uiImage:thumbnail).resizable().scaledToFill() }
                        Image(systemName:"play.circle.fill").foregroundStyle(.white).font(.title2).shadow(radius:3)
                    }.frame(width:82,height:60).clipShape(RoundedRectangle(cornerRadius:10))
                    VStack(alignment:.leading,spacing:5) {
                        Text(clip.start.formatted(.dateTime.month().day().hour().minute().second())).font(.subheadline.bold())
                        Text((clip.match.map { "第 \($0.index+1) 局 · " } ?? "")+duration).font(.caption.monospacedDigit()).foregroundStyle(slate)
                    }
                }
            }.buttonStyle(.plain)
            Spacer()
            Menu {
                ShareLink(item:clip.url) { Label("分享视频",systemImage:"square.and.arrow.up") }
                Button("删除视频",systemImage:"trash",role:.destructive) { remove = true }
            } label: { Image(systemName:"ellipsis").frame(width:36,height:44) }
        }.courtPanel()
        .task(id:clip.url) {
            let asset = AVURLAsset(url:clip.url)
            if let time = try? await asset.load(.duration),time.seconds.isFinite { duration = elapsed(time.seconds) }
            if let tracks = try? await asset.loadTracks(withMediaType:.audio),tracks.isEmpty { duration += " · 无音轨" }
            let generator = AVAssetImageGenerator(asset:asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width:260,height:260)
            if let frame = try? await generator.image(at:.zero) { thumbnail = UIImage(cgImage:frame.image) }
        }
        .confirmationDialog("删除后无法恢复",isPresented:$remove,titleVisibility:.visible) {
            Button("删除视频",role:.destructive) { VideoLibrary.shared.delete(clip) }
        }
        .sheet(isPresented:$review) { ClipReview(clip:clip) }
    }
}

struct VideoExports:View {
    @ObservedObject private var library = VideoLibrary.shared
    var body:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:14) {
                Text("点视频查看同步数据并导出 CSV。点右侧菜单分享原视频。明细包含心率，请谨慎分享。")
                    .font(.subheadline).foregroundStyle(slate)
                if library.clips.isEmpty {
                    ContentUnavailableView("暂无本机视频",systemImage:"film")
                }
                ForEach(library.clips) { ClipRow(clip:$0) }
            }.padding()
        }.background(courtWash.ignoresSafeArea()).navigationTitle("视频与逐拍数据").compactTitle()
            .onAppear { library.reload() }
    }
}

private struct CSVFile:FileDocument {
    static var readableContentTypes:[UTType] { [.commaSeparatedText] }
    let data:Data
    init(_ data:Data = Data()) { self.data = data }
    init(configuration:ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration:WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents:data) }
}

struct TrainingTableExport<Label:View>:View {
    @ViewBuilder let label:()->Label
    @State private var csv = CSVFile()
    @State private var saving = false
    @State private var loading = false
    @State private var issue = ""
    var body:some View {
        Button {
            loading = true
            issue = ""
            Task {
                defer { loading = false }
                do {
                    let summary = try await LocalSummary.load(Date())
                    guard !summary.games.isEmpty else { issue = "暂无训练记录"; return }
                    var table = "\u{FEFF}训练ID,开始时间,结束时间,时长秒,千卡,平均心率BPM,估算挥拍,估算杀球,最高估算拍速km/h\r\n"
                    let date = ISO8601DateFormatter()
                    date.timeZone = .current
                    for game in summary.games {
                        guard let stats = summary.sessions[game.id] else { continue }
                        let row = [game.id.uuidString,date.string(from:game.start),date.string(from:game.end),
                                   String(Int(game.duration)),number(game.energy),number(stats.mean),
                                   stats.swings.map(String.init) ?? "",stats.swings == nil ? "" : String(stats.smash),number(stats.fastest)]
                        table += row.joined(separator:",")+"\r\n"
                    }
                    csv = CSVFile(Data(table.utf8))
                    saving = true
                } catch { issue = error.localizedDescription }
            }
        } label: { label() }.disabled(loading)
            .fileExporter(isPresented:$saving,document:csv,contentType:.commaSeparatedText,defaultFilename:"疾风羽球训练汇总") {
                if case .failure(let error) = $0 { issue = error.localizedDescription }
            }
        if loading { ProgressView() }
        if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
    }
}

private struct ReviewNotes:Codable {
    var delay = 0.0
    var marks:[Double] = []
}

private struct ClipReview:View {
    let clip:Clip
    @Environment(\.dismiss) private var dismiss
    @State private var player:AVPlayer
    @State private var notes:ReviewNotes
    @State private var reports:[Report] = []
    @State private var track:ClipTimeline?
    @State private var length = 0.0
    @State private var issue = ""
    @State private var csv = CSVFile()
    @State private var saving = false
    @State private var smashOnly = false

    init(clip:Clip) {
        self.clip = clip
        _player = State(initialValue:AVPlayer(url:clip.url))
        let data = UserDefaults.standard.data(forKey:"review."+clip.id) ?? Data()
        _notes = State(initialValue:(try? JSONDecoder().decode(ReviewNotes.self,from:data)) ?? ReviewNotes())
    }
    private func update() {
        track = ClipTimeline(start:clip.start,length:length,delay:notes.delay,reports:reports)
        if let data = try? JSONEncoder().encode(notes) { UserDefaults.standard.set(data,forKey:"review."+clip.id) }
    }
    private func load() async {
        do {
            let duration = try await AVURLAsset(url:clip.url).load(.duration)
            guard duration.seconds.isFinite,duration.seconds > 0 else { throw CocoaError(.fileReadCorruptFile) }
            length = duration.seconds
            let a = clip.start.addingTimeInterval(-30), b = clip.start.addingTimeInterval(length+30)
            reports = try await Task.detached {
                try Archive.files().compactMap { file -> Report? in
                    let report = try Archive.read(file).report
                    return report.start < b && report.end > a ? report : nil
                }
            }.value
            update()
        } catch { issue = "无法读取视频或训练数据："+error.localizedDescription }
    }
    private var position:Double {
        let t = player.currentTime().seconds
        return t.isFinite ? max(0,min(length,t)) : 0
    }
    private func seek(_ t:Double) {
        player.pause()
        player.seek(to:CMTime(seconds:t,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
    }
    private func mark() {
        player.pause()
        let t = position
        guard !notes.marks.contains(where:{ abs($0-t)<0.1 }) else { return }
        notes.marks.append(t)
        notes.marks.sort()
        update()
    }
    private func timestamp(_ seconds:Double)->String {
        elapsed(seconds)+String(format:".%01d",Int(seconds*10)%10)
    }
    var body:some View {
        NavigationStack {
            VStack(spacing:0) {
                VideoPlayer(player:player).frame(maxHeight:260).background(.black)
                if let track {
                    TimelineView(.periodic(from:.now,by:0.2)) { _ in
                        let t = position
                        let hits = track.shots.prefix { track.seconds($0.time) <= t }
                        HStack {
                            Text(timestamp(t))
                            Spacer()
                            Text("心率 "+number(track.nearby(t)))
                            Spacer()
                            Text("挥拍 "+(track.hasMotion ? "\(hits.count)" : "—"))
                            Spacer()
                            Text("杀球 "+(track.hasMotion ? "\(hits.filter(\.smash).count)" : "—"))
                        }.font(.caption.bold().monospacedDigit()).padding(12).background(.white)
                    }
                }
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:14) {
                        if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
                        if let track {
                            reviewControls(track)
                            events(track)
                        } else if issue.isEmpty { ProgressView() }
                    }.padding()
                }
            }.background(courtWash).navigationTitle("视频复盘").compactTitle()
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("导出 CSV") {
                        if let track {
                            player.pause()
                            csv = CSVFile(track.csv(marks:notes.marks))
                            saving = true
                        }
                    }.disabled(track == nil)
                }
            }
            .fileExporter(isPresented:$saving,document:csv,contentType:.commaSeparatedText,
                          defaultFilename:clip.url.deletingPathExtension().lastPathComponent) {
                if case .failure(let error) = $0 { issue = error.localizedDescription }
            }
        }.task { await load() }.onDisappear { player.pause() }
    }
    private func reviewControls(_ track:ClipTimeline)->some View {
        VStack(alignment:.leading,spacing:12) {
            if !track.matched {
                Text("未匹配到同时段训练。可先同步手表再打开，或手动标记击球。").foregroundStyle(slate)
            } else {
                Text("心率取附近 10 秒内最近的采样。挥拍和杀球按播放进度累计，空挥也可能计入。").foregroundStyle(slate)
            }
            if !reports.isEmpty {
                Stepper(value:Binding(get:{ notes.delay },set:{ notes.delay = ($0*10).rounded()/10; update() }),in:-30...30,step:0.1) {
                    Text("手表数据 "+String(format:"%+.1f 秒",notes.delay)).monospacedDigit()
                }
                HStack {
                    Text("正值让手表数据在视频中晚出现。").font(.caption)
                    Spacer()
                    Button("复位") { notes.delay = 0; update() }
                }
            }
            Divider()
            HStack {
                Text("手动击球 \(notes.marks.count) 次").bold()
                Spacer()
                Button("标记这一拍",systemImage:"plus.circle") { mark() }
            }
            if !notes.marks.isEmpty {
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack {
                        ForEach(notes.marks,id:\.self) { t in
                            HStack {
                                Button(timestamp(t)) { seek(t) }
                                Button { notes.marks.removeAll { $0 == t }; update() } label: {
                                    Image(systemName:"xmark.circle").accessibilityLabel("移除标记")
                                }
                            }.padding(8).background(courtWash,in:Capsule())
                        }
                    }
                }
            }
        }.font(.subheadline).courtPanel()
    }
    @ViewBuilder private func events(_ track:ClipTimeline)->some View {
        if track.hasMotion {
            let smashes = track.shots.filter(\.smash)
            Picker("手表识别",selection:$smashOnly) {
                Text("挥拍 \(track.shots.count)").tag(false)
                Text("杀球 \(smashes.count)").tag(true)
            }.pickerStyle(.segmented)
            ForEach(smashOnly ? smashes : track.shots) { shot in
                let t = track.seconds(shot.time)
                Button { seek(t) } label: {
                    HStack {
                        Image(systemName:"play.circle")
                        Text(timestamp(t)).monospacedDigit()
                        Text(shot.name)
                        Spacer()
                        Text(number(shot.speed)+" km/h")
                    }.font(.subheadline).foregroundStyle(shot.smash ? scoreRed : primaryBlue)
                }.courtPanel()
            }
        }
    }
}
#endif
