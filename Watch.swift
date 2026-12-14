import SwiftUI
import HealthKit

final class Recorder: NSObject, ObservableObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    private let health = Health()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var sensor: SwingSensor?
    @Published var shotCount: Int?
    @Published var smashCount = 0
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
    @Published var message = "开启后开始一场羽毛球运动"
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
                shotCount = nil
                smashCount = 0
                motion.begin { [weak self, weak motion] count, smashes in
                    DispatchQueue.main.async {
                        guard let self, let motion, self.sensor === motion else { return }
                        self.shotCount = count >= 0 ? count : nil
                        self.smashCount = smashes
                        if count < 0 { self.message = "动作采集异常，心率继续记录" }
                    }
                }
                lastCheckpoint = date
                start = date
                last = nil
                message = "关闭开关结束并保存"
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
            if delta > 0 {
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
    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(spacing:7) {
                    Toggle("羽毛球",isOn:Binding(get:{ recorder.start != nil },set:{ recorder.toggle($0) }))
                        .disabled(recorder.busy || recorder.retry).tint(.mint)
                    if let date = recorder.start {
                        Text(date,style:.timer).font(.title).monospacedDigit()
                        Label("\(recorder.pulse.map { String(Int($0)) } ?? "—") 次/分",systemImage:"heart.fill").foregroundStyle(.pink)
                        Text("\(recorder.calories.map { String(Int($0)) } ?? "—") 千卡")
                        if let count = recorder.shotCount {
                            Text("挥拍 \(count) · 杀球 \(recorder.smashCount)").font(.footnote).foregroundStyle(.mint)
                        } else { Text("暂无动作数据").font(.footnote) }
                    } else if let last = recorder.last {
                        Text("本场 \(Int(last.duration)/60) 分 \(Int(last.duration)%60) 秒")
                    }
                    if recorder.retry { Button("重试保存"){ recorder.persist() } }
                    else if recorder.start == nil && !recorder.busy {
                        Button("重传到手机"){ Transfer.shared.send(replay:true); recorder.message = "已请求重传，请检查手机连接" }
                    }
                    Text(recorder.message).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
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
    func begin(_ notify: @escaping (Int, Int) -> Void) {
        guard motion.isDeviceMotionAvailable else { return }
        queue.maxConcurrentOperationCount = 1
        active = true
        let device = WKInterfaceDevice.current()
        let direction = (device.wristLocation == .left ? -1.0 : 1.0) * (device.crownOrientation == .left ? -1.0 : 1.0)
        let origin = Date().addingTimeInterval(-ProcessInfo.processInfo.systemUptime)
        motion.deviceMotionUpdateInterval = 1.0 / 50
        motion.startDeviceMotionUpdates(to:queue) { [weak self] data, error in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard self.active else { return }
            guard let data, error == nil else { self.active = false; notify(-1,0); return }
            let a = data.userAcceleration, w = data.rotationRate, g = data.gravity
            if !self.received { self.received = true; notify(0,0) }
            let frame = StrokeDetector.Frame(time:origin.addingTimeInterval(data.timestamp),
                g:sqrt(a.x*a.x+a.y*a.y+a.z*a.z),angular:sqrt(w.x*w.x+w.y*w.y+w.z*w.z),
                roll:w.x*direction,down:a.x*g.x+a.y*g.y+a.z*g.z)
            if let shot = self.detector.ingest(frame) {
                self.values.append(shot)
                notify(self.values.count,self.values.filter(\.smash).count)
            }
        }
    }
    private var received = false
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
