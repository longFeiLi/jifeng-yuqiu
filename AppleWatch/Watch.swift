import SwiftUI
import HealthKit
import WatchConnectivity

@MainActor final class WatchCamera:ObservableObject {
    static let shared = WatchCamera()
    @Published var state = "closed"
    @Published var waiting = false
    private var version = ""
    private var ticket = UUID()
    func request(_ action:String = "status") {
        let session = WCSession.default
        let id = UUID()
        ticket = id
        guard session.activationState == .activated, session.isReachable else {
            waiting = false
            state = "closed"
            return
        }
        if action != "status" { waiting = true }
        session.sendMessage(["action":action,"revision":version],replyHandler:{ response in
            Task { @MainActor in
                guard self.ticket == id else { return }
                self.state = response["camera"] as? String ?? "closed"
                self.version = response["revision"] as? String ?? ""
                self.waiting = false
            }
        },errorHandler:{ _ in
            Task { @MainActor in
                guard self.ticket == id else { return }
                self.waiting = false
                self.state = "closed"
            }
        })
    }
}

final class Recorder: NSObject, ObservableObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    private let health = Health()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var sensor: SwingSensor?
    @MainActor func stats(at now: Date, today: CourtStats?) -> CourtStats {
        var result = today ?? CourtStats()
        guard let start else { return result }
        let report = Report(start:start,end:now,beats:beats,burns:burns,strokes:sensor?.snapshot(stop:false))
        if today != nil { result.include(report,on:now) }
        else { result.include(report.total,motion:report.strokes != nil) }
        return result
    }
    func motionReady(at time: Date) -> Bool { sensor?.hasRecentSample(time) == true }
    private var beats = [Beat]()
    private var burns = [Burn]()
    private var recordingID = UUID()
    private var lastCheckpoint = Date.distantPast
    override init() {
        super.init()
        if let draft = try? Archive.read(Archive.draft()),
           (try? Archive.read(Archive.url(draft.game.id))) == nil {
            pending = draft
            retry = true
            message = "上次运动中断，可保存到最后暂存点"
        }
    }
    private var pending: Recording?
    @Published var retry = false
    @Published var busy = false
    @Published var start: Date?
    @Published var pulse: Double?
    @Published var calories: Double?
    @Published var message = ""
    @Published var last: Game?

    @MainActor func toggle(_ on: Bool) {
        guard !busy, on == (start == nil) else { return }
        busy = true
        if !on {
            message = "正在保存…"
            session?.stopActivity(with:Date())
            return
        }
        message = "正在准备…"
        Task {
            do {
                try await health.authorize(record:true)
                guard health.store.authorizationStatus(for:health.workout) == .sharingAuthorized else {
                    busy = false
                    message = "请允许写入体能训练"
                    return
                }
                let config = HKWorkoutConfiguration()
                config.activityType = .badminton
                config.locationType = .indoor
                let s = try HKWorkoutSession(healthStore:health.store,configuration:config)
                let b = s.associatedWorkoutBuilder()
                b.dataSource = HKLiveWorkoutDataSource(healthStore:health.store,workoutConfiguration:config)
                session = s
                builder = b
                s.delegate = self
                b.delegate = self
                beats = []
                burns = []
                let date = Date()
                s.startActivity(with:date)
                try await b.beginCollection(at:date)
                guard session === s else { return }
                recordingID = UUID()
                let motion = SwingSensor()
                sensor = motion
                motion.begin { [weak self, weak motion] in
                    DispatchQueue.main.async {
                        guard let self, let motion, self.sensor === motion else { return }
                        self.message = "动作采集异常，心率继续记录"
                    }
                }
                lastCheckpoint = date
                start = date
                last = nil
                message = "点击结束并保存完成本场训练"
                busy = false
            } catch { reset(error.localizedDescription) }
        }
    }

    @MainActor private func reset(_ text: String) {
        sensor = nil
        let old = session
        session = nil
        builder = nil
        old?.end()
        busy = false
        start = nil
        pulse = nil
        calories = nil
        message = text
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo state: HKWorkoutSessionState,
                        from old: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard session === workoutSession, let b = builder else { return }
            if state == .ended { interrupt(); return }
            guard state == .stopped else { return }
            busy = true
            guard let begin = start else { reset("记录未启动"); return }
            let shots = sensor?.snapshot(stop:true)?.filter { begin <= $0.time && $0.time < date }
            var saved: HKWorkout?
            do {
                try await b.endCollection(at:date)
                collect(b)
                let backup = Report(start:begin,end:date,beats:beats,burns:burns,strokes:shots)
                let game = Game(id:recordingID,start:begin,end:date,duration:date.timeIntervalSince(begin),energy:calories)
                try? Archive.save(Recording(game:game,report:backup),temporary:true)
                saved = try await b.finishWorkout()
            } catch {
                collect(b)
            }
            guard session === workoutSession else { return }
            var report = Report(start:begin,end:date,beats:beats,burns:burns,strokes:shots)
            if let saved { report = await health.enrich(report,from:saved) }
            guard session === workoutSession else { return }
            let game = Game(id:recordingID,start:begin,end:date,duration:date.timeIntervalSince(begin),energy:report.total.kcal ?? calories)
            pending = Recording(game:game,report:report)
            reset("正在保存…")
            persist()
        }
    }
    @MainActor private func interrupt() {
        if let begin = start {
            let now = Date()
            let game = Game(id:recordingID,start:begin,end:now,duration:now.timeIntervalSince(begin),energy:calories)
            pending = Recording(game:game,report:Report(start:begin,end:now,beats:beats,burns:burns,strokes:sensor?.snapshot(stop:true)))
            retry = true
        }
        reset("运动中断，请保存已有数据")
    }
    @MainActor func persist() {
        guard let recording = pending else { return }
        do {
            try Archive.save(recording)
            try? FileManager.default.removeItem(at:Archive.draft())
            last = recording.game
            pending = nil
            retry = false
            message = recording.report.healthID == nil ? "已存本地 · 健康写入未确认" : "已存手表和 Apple 健康"
            Transfer.shared.send()
        } catch {
            retry = true
            message = "本地写入失败，请重试"
        }
    }
    @MainActor private func collect(_ b: HKLiveWorkoutBuilder) {
        guard let begin = start else { return }
        if let stats = b.statistics(for:health.heart),
           let rate = stats.mostRecentQuantity()?.doubleValue(for:health.bpm),
           let time = stats.mostRecentQuantityDateInterval()?.start, time >= begin,
           beats.last.map({ $0.time < time }) ?? true {
            pulse = rate
            beats.append(Beat(time:time,bpm:rate))
        }
        if let value = b.statistics(for:health.energy)?.sumQuantity()?.doubleValue(for:.kilocalorie()) {
            let delta = value - (calories ?? 0)
            if delta < 0, let old = calories, old > 0 {
                burns = burns.map { Burn(start:$0.start,end:$0.end,kcal:$0.kcal * value / old) }
                calories = value
            } else if delta > 0 {
                burns.append(Burn(start:burns.last?.end ?? begin,end:b.endDate ?? Date(),kcal:delta))
                calories = value
            }
        }
    }
    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            if session === workoutSession { interrupt() }
        }
    }
    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        Task { @MainActor in
            guard builder === workoutBuilder else { return }
            collect(workoutBuilder)
            let now = Date()
            if let begin = start, !busy, now.timeIntervalSince(lastCheckpoint) >= 60 {
                let game = Game(id:recordingID,start:begin,end:now,duration:now.timeIntervalSince(begin),energy:calories)
                let draft = Recording(game:game,report:Report(start:begin,end:now,beats:beats,burns:burns,strokes:sensor?.snapshot(stop:false)))
                do {
                    try Archive.save(draft,temporary:true)
                    lastCheckpoint = now
                } catch { message = "暂存失败，仍在录制" }
            }
        }
    }
}

@main struct RallyWatch: App {
    init() { Transfer.shared.connect() }
    @StateObject private var recorder = Recorder()
    @ObservedObject private var camera = WatchCamera.shared
    @State private var page = 0
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Group {
                if let start = recorder.start {
                    TimelineView(.periodic(from:start,by:1)) { context in
                        let stats = recorder.stats(at:context.date,today:nil)
                        TabView(selection:$page) {
                            WatchLiveMetrics(start:start,now:context.date,
                                             pulse:recorder.pulse,calories:recorder.calories,stats:stats).tag(0)
                            ScrollView { Dashboard(stats:stats,compact:true,showGoal:false) }.tag(1)
                            controls(active:true).tag(2)
                        }.tabViewStyle(.page(indexDisplayMode:.always))
                    }
                } else {
                    controls(active:false).frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }
            .onChange(of:recorder.start) { page = 0 }
            .onAppear { camera.request() }
            .onChange(of:phase) {
                if phase == .active {
                    camera.request()
                    if recorder.start == nil { Transfer.shared.send() }
                }
            }
        }
    }
    private func controls(active: Bool) -> some View {
        VStack(spacing:6) {
            if camera.state != "closed" && camera.state != "loading" {
                let rolling = camera.state == "recording"
                Button { camera.request(rolling ? "pause" : "record") } label: {
                    Label(rolling ? "暂停录像" : camera.state == "saving" ? "保存中" : "开始录像",
                          systemImage:rolling ? "pause.fill" : "video.fill")
                        .font(.system(size:14,weight:.semibold)).foregroundStyle(.white)
                }.tint(rolling ? .red : RallyPalette.blue)
                    .disabled(camera.waiting || !["ready","recording"].contains(camera.state))
            } else {
                Image("logo-jifeng").resizable().scaledToFit()
                    .frame(width:35,height:39).padding(4)
                    .background(.white,in:RoundedRectangle(cornerRadius:12))
                    .accessibilityLabel("疾风")
            }
            HStack(spacing:16) {
                if recorder.retry {
                    action("arrow.clockwise",label:"重试保存",color:.orange) { recorder.persist() }
                } else {
                    action(active ? "stop.fill" : "play.fill",label:active ? "结束并保存" : "开始训练",
                           color:active ? RallyPalette.red : RallyPalette.blue) { recorder.toggle(!active) }
                }
                if !active && !recorder.busy && !recorder.retry {
                    action("arrow.triangle.2.circlepath",label:"同步到手机",color:RallyPalette.watchCard) {
                        Transfer.shared.send(replay:true)
                    }
                }
            }
            if !active && !recorder.message.isEmpty {
                Text(recorder.message).font(.system(size:11)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
            }
        }
    }

    private func action(_ icon: String,label: String,color: Color,perform: @escaping () -> Void) -> some View {
        Button(action:perform) {
            VStack(spacing:5) {
                Group {
                    if recorder.busy { ProgressView().controlSize(.small) }
                    else { Image(systemName:icon).font(.system(size:18,weight:.semibold)) }
                }.frame(width:44,height:44).background(color.gradient,in:Circle())
                Text(label).font(.system(size:11,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }.frame(minWidth:56)
        }.buttonStyle(.plain).foregroundStyle(.white)
            .disabled(recorder.busy).accessibilityLabel(label)
    }
}

private struct WatchLiveMetrics: View {
    let start: Date?
    let now: Date
    let pulse: Double?
    let calories: Double?
    let stats: CourtStats
    private var duration: String {
        let seconds = start.map { max(0,Int(now.timeIntervalSince($0))) } ?? 0
        return seconds >= 3600
            ? String(format:"%d:%02d:%02d",seconds/3600,seconds/60%60,seconds%60)
            : String(format:"%02d:%02d",seconds/60,seconds%60)
    }
    private func number(_ value: Double?) -> String {
        value.map { String(Int($0.rounded())) } ?? "—"
    }
    var body: some View {
        VStack(spacing:5) {
            HStack(spacing:5) {
                metric("用时","timer",duration,"",RallyPalette.lightBlue)
                metric("心率","heart.fill",number(pulse),"次/分",RallyPalette.red)
            }
            HStack(spacing:5) {
                metric("热量","flame.fill",number(calories),"千卡",.orange)
                metric("估算杀球","figure.badminton",stats.swings == nil ? "—" : String(stats.smash),"次",RallyPalette.lightBlue)
            }
        }
    }
    private func metric(_ title: String,_ icon: String,_ value: String,_ unit: String,_ color: Color) -> some View {
        VStack(spacing:3) {
            HStack(spacing:3) {
                Image(systemName:icon).font(.system(size:11)).foregroundStyle(color)
                Text(title).font(.system(size:10,weight:.medium)).foregroundStyle(.white.opacity(0.85))
            }.lineLimit(1).minimumScaleFactor(0.75)
            Text(value).font(.system(size:23,weight:.semibold,design:.rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
            Text(unit.isEmpty ? (duration.count > 5 ? "时:分:秒" : "分:秒") : unit).font(.system(size:9)).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,maxHeight:.infinity).padding(.vertical,4)
            .background(RallyPalette.watchCard,in:RoundedRectangle(cornerRadius:13))
            .accessibilityElement(children:.ignore).accessibilityLabel("\(title) \(value) \(unit)")
    }
}

#if os(watchOS)
import CoreMotion
import WatchKit

final class SwingSensor {
    private let motion = CMMotionManager()
    private let queue = OperationQueue()
    private var detector = StrokeDetector()
    private var active = false
    private var values = [Stroke]()
    private let lock = NSLock()
    func begin(_ notify: @escaping () -> Void) {
        guard motion.isDeviceMotionAvailable else { notify(); return }
        queue.maxConcurrentOperationCount = 1
        active = true
        let device = WKInterfaceDevice.current()
        let direction = (device.wristLocation == .left ? -1.0 : 1.0) * (device.crownOrientation == .left ? -1.0 : 1.0)
        let origin = Date().addingTimeInterval(-ProcessInfo.processInfo.systemUptime)
        motion.deviceMotionUpdateInterval = StrokeDetector.sampleInterval
        motion.startDeviceMotionUpdates(to:queue) { [weak self] data, error in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard self.active else { return }
            guard let data, error == nil else { self.active = false; notify(); return }
            let a = data.userAcceleration, w = data.rotationRate, g = data.gravity
            self.received = true
            let frame = StrokeDetector.Frame(time:origin.addingTimeInterval(data.timestamp),
                g:sqrt(a.x*a.x+a.y*a.y+a.z*a.z),angular:sqrt(w.x*w.x+w.y*w.y+w.z*w.z),
                roll:w.x*direction,down:a.x*g.x+a.y*g.y+a.z*g.z)
            self.lastSample = frame.time
            if let shot = self.detector.ingest(frame) {
                self.values.append(shot)
            }
        }
    }
    private var received = false
    private var lastSample = Date.distantPast
    func hasRecentSample(_ now: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return now.timeIntervalSince(lastSample) < 4
    }
    func snapshot(stop: Bool) -> [Stroke]? {
        if stop { motion.stopDeviceMotionUpdates() }
        lock.lock()
        defer { lock.unlock() }
        if stop {
            active = false
            if let shot = detector.flush() { values.append(shot) }
        }
        return received ? values : nil
    }
}
#endif
