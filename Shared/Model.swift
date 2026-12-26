import Foundation

struct Beat: Identifiable, Codable {
    var id = UUID()
    let time: Date
    let bpm: Double
}

struct Burn: Codable {
    let start, end: Date
    let kcal: Double
    func portion(_ a: Date, _ b: Date) -> Double {
        if end <= start { return a <= start && start < b ? kcal : 0 }
        return kcal * max(0, min(end,b).timeIntervalSince(max(start,a))) / end.timeIntervalSince(start)
    }
}

struct Game: Identifiable, Codable {
    let id: UUID
    let start, end: Date
    let duration: TimeInterval
    let energy: Double?
}

struct Slice: Identifiable, Codable {
    let start, end: Date
    let beats: [Beat]
    let kcal: Double?
    var shots: [Stroke] = []
    var id: Date { start }
    var mean: Double? { beats.isEmpty ? nil : beats.reduce(0) { $0 + $1.bpm } / Double(beats.count) }
    var peak: Double? { beats.map(\.bpm).max() }
    var low: Double? { beats.map(\.bpm).min() }
}

struct Report: Codable {
    let start, end: Date
    var beats: [Beat]
    var burns: [Burn]
    var strokes: [Stroke]?
    var healthID: UUID?
    func slice(_ a: Date, _ b: Date) -> Slice {
        let samples = burns.filter { $0.start < b && ($0.end > a || $0.start >= a) }
        return Slice(start:a, end:b, beats:beats.filter { a <= $0.time && $0.time < b },
                     kcal:samples.isEmpty ? nil : samples.reduce(0) { $0 + $1.portion(a,b) }, shots:(strokes ?? []).filter { a <= $0.time && $0.time < b })
    }
    var total: Slice { slice(start,end) }
    var hours: [Slice] {
        var result = [Slice]()
        var a = start
        while a < end {
            let b = min(a.addingTimeInterval(3600),end)
            result.append(slice(a,b))
            a = b
        }
        return result
    }
}

#if os(macOS)
enum Demo {
    static func report(_ a: Date, _ b: Date, _ games: [Game]) -> Report {
        var beats = [Beat](), burns = [Burn]()
        for g in games {
            var t = g.start
            while t < g.end {
                let x = t.timeIntervalSince(g.start)/60
                let rate = 127 + 19*sin(x/5) + 11*cos(x/2) + 8*sin(x/0.6) + x/18
                let next = min(t.addingTimeInterval(5), g.end)
                if t >= a && t < b { beats.append(Beat(time:t,bpm:rate)) }
                burns.append(Burn(start:t,end:next,kcal:next.timeIntervalSince(t)/11.25))
                t = next
            }
        }
        var shots = [Stroke]()
        var t = a.addingTimeInterval(2)
        while t < b {
            let i = shots.count
            let smash = i % 23 == 2
            shots.append(Stroke(time:t,forehand:i % 3 != 1,overhead:smash || i % 2 == 0,
                                smash:smash,speed:smash ? 68 : Double(21+(i*7)%28),clear:!smash && i % 14 == 0))
            t = t.addingTimeInterval(i % 5 == 4 ? 75 : 1.6)
        }
        return Report(start:a,end:b,beats:beats.sorted{$0.time < $1.time},burns:burns,strokes:shots)
    }
}
#endif

struct Stroke: Identifiable, Codable {
    var id = UUID()
    let time: Date
    let forehand: Bool
    let overhead: Bool
    let smash: Bool
    let speed: Double
    var clear: Bool?
    // rad/s. Absent in recordings made before 1.0.1.
    var angularPeak: Double?
    var gatedAngularPeak: Double?
    var name: String {
        (forehand ? "正手" : "反手") + (smash ? "杀球" : clear == true ? "高远球" : overhead ? "上手" : "下手")
    }
}

// Peak picking over a short burst. Inputs in g, rad/s and seconds.
struct StrokeDetector {
    struct Frame {
        let time: Date
        let g, angular, roll, down: Double
    }
    private var first: Date?
    private var peak: Frame?
    private var previous = Date.distantPast
    private var lastQualified: Date?
    private var lastFrame = Date.distantPast
    private var armed = true
    private var quietSince: Date?
    // The acceleration gate identifies a swing, but the fastest rotation may
    // occur just before or after it. Keep only a short, contiguous neighborhood.
    private var frames = [Frame]()
    private var lead = [Frame]()
    private static let neighborhood = 0.040
    static let sampleInterval = 1.0 / 100
    static let radius = 0.60

    mutating func ingest(_ f: Frame) -> Stroke? {
        guard f.time.timeIntervalSinceReferenceDate.isFinite, f.time > lastFrame,
              f.g.isFinite, f.g >= 0, f.angular.isFinite, f.angular >= 0,
              f.roll.isFinite, f.down.isFinite else { return nil }
        let gap = f.time.timeIntervalSince(lastFrame)
        lastFrame = f.time
        var completed: Stroke?
        if let first, f.time.timeIntervalSince(first) >= 0.16 || gap > 0.060 {
            completed = flush()
        }
        if gap > 0.25 { armed = true; quietSince = nil }
        if f.angular < 4 || f.g < 0.85 {
            if quietSince == nil { quietSince = f.time }
            if let quietSince, f.time.timeIntervalSince(quietSince) >= 0.04 { armed = true }
        } else { quietSince = nil }
        guard armed, f.time.timeIntervalSince(previous) >= 0.36 else {
            lead.removeAll(keepingCapacity:true)
            return completed
        }
        if first == nil {
            lead.removeAll { f.time.timeIntervalSince($0.time) > Self.neighborhood }
            guard f.g >= 1.35, f.angular >= 5 else {
                if f.angular >= 5 { lead.append(f) } else { lead.removeAll(keepingCapacity:true) }
                return completed
            }
            first = f.time
            frames = lead
            lead.removeAll(keepingCapacity:true)
        }
        frames.append(f)
        if f.g >= 1.35 && f.angular >= 5 {
            lastQualified = f.time
            if f.angular > (peak?.angular ?? 0) { peak = f }
        }
        return completed
    }
    mutating func flush() -> Stroke? {
        defer {
            peak = nil; first = nil; lastQualified = nil
            frames.removeAll(keepingCapacity:true)
            lead.removeAll(keepingCapacity:true)
        }
        // Keep the time support of the previous 50 Hz two-sample test, allowing timing jitter.
        guard let first, let lastQualified, lastQualified.timeIntervalSince(first) >= 0.015,
              let p = peak, p.angular >= 7 else { return nil }
        previous = p.time
        armed = false
        let clear = p.angular >= 12 && p.g >= 2.5 && p.down < -0.9
        let high = clear || p.down > -0.25
        let speedPeak = Self.speedPeak(frames,anchor:p)
        return Stroke(time:p.time,forehand:p.roll >= 0,overhead:high,
                      smash:high && p.angular >= 16 && p.g >= 3 && p.down > 0.7,
                      speed:speedPeak * Self.radius * 3.6,clear:clear,
                      angularPeak:speedPeak, gatedAngularPeak:p.angular)
    }

    private static func speedPeak(_ frames:[Frame],anchor:Frame) -> Double {
        guard let center = frames.firstIndex(where: { $0.time == anchor.time }) else { return anchor.angular }
        var best = anchor.angular
        for step in [-1,1] {
            var i = center + step
            while frames.indices.contains(i) {
                let f = frames[i]
                guard abs(f.time.timeIntervalSince(anchor.time)) <= neighborhood + 0.000001,
                      abs(f.time.timeIntervalSince(frames[i-step].time)) <= 0.030001,
                      f.angular >= 5 else { break }
                best = max(best,f.angular)
                i += step
            }
        }
        return best
    }
}

extension Slice {
    var smashes: Int { shots.filter(\.smash).count }
    var forehands: Int { shots.filter(\.forehand).count }
    var overheads: Int { shots.filter(\.overhead).count }
    var fastest: Double? { shots.map(\.speed).max() }
    var longest: Int {
        var best = 0, run = 0, previous = Date.distantPast
        for s in shots {
            run = s.time.timeIntervalSince(previous) <= 3 ? run + 1 : 1
            best = max(best,run)
            previous = s.time
        }
        return best
    }
}
extension Report {
    func closest(to time: Date) -> Beat? {
        var a = 0, b = beats.count
        while a < b {
            let m = (a+b)/2
            if beats[m].time < time { a = m+1 } else { b = m }
        }
        let nearest = beats[max(0,a-1)..<min(a+1,beats.count)].min {
            abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time))
        }
        guard let nearest, abs(nearest.time.timeIntervalSince(time)) <= 10 else { return nil }
        return nearest
    }
    func windows(_ part: Slice, seconds: Double) -> [Slice] {
        guard seconds > 0 else { return [] }
        var a = part.start, result = [Slice]()
        while a < part.end {
            let b = min(a.addingTimeInterval(seconds),part.end)
            result.append(slice(a,b))
            a = b
        }
        return result
    }
}

// The goal is shared by phone and watch. The ring fills once, the label can exceed 100%.
struct CourtStats {
    static let goal: TimeInterval = 3600
    var duration: TimeInterval = 0
    var percent: Int { Int(duration * 100 / Self.goal) }
    var games = 0
    var kcal: Double?
    var swings: Int?
    var fastest: Double?
    var fastestSmash: Double?
    private var smashSpeedSum = 0.0
    var averageSmashSpeed: Double? { smash > 0 ? smashSpeedSum / Double(smash) : nil }
    var forehand = 0, high = 0, smash = 0, clear = 0, longest = 0
    var partialMotion = false
    private var pulseSum = 0.0, pulseCount = 0
    var mean: Double? { pulseCount > 0 ? pulseSum / Double(pulseCount) : nil }
    var peak: Double?
    var low: Double?
    var averageSpeed: Double? {
        guard let swings, swings > 0 else { return nil }
        return speedSum / Double(swings)
    }
    private var speedSum = 0.0
    mutating func include(_ part: Slice, motion: Bool) {
        guard part.start < part.end else { return }
        duration += part.end.timeIntervalSince(part.start)
        games += 1
        if let energy = part.kcal { kcal = (kcal ?? 0) + energy }
        for beat in part.beats {
            pulseSum += beat.bpm
            pulseCount += 1
            peak = max(peak ?? beat.bpm,beat.bpm)
            low = min(low ?? beat.bpm,beat.bpm)
        }
        guard motion else { partialMotion = true; return }
        swings = (swings ?? 0) + part.shots.count
        for s in part.shots {
            fastest = max(fastest ?? 0,s.speed)
            speedSum += s.speed
            if s.forehand { forehand += 1 }
            if s.overhead { high += 1 }
            if s.smash {
                smash += 1
                fastestSmash = max(fastestSmash ?? 0,s.speed)
                smashSpeedSum += s.speed
            }
            if s.clear == true { clear += 1 }
        }
        longest = max(longest,part.longest)
    }
    mutating func include(_ report: Report, on date: Date, calendar: Calendar = .current) {
        guard let day = calendar.dateInterval(of:.day,for:date) else { return }
        let start = max(report.start,day.start), end = min(report.end,day.end)
        guard start < end else { return }
        include(report.slice(start,end),motion:report.strokes != nil)
    }
    static func single(_ slice: Slice, motion: Bool) -> Self {
        var value = Self()
        value.include(slice,motion:motion)
        return value
    }
}

extension Report {
    // Preserve the timing of actual samples and reconcile to the workout total.
    mutating func reconcileEnergy(samples: [Burn], total: Double?) {
        let source = samples.isEmpty ? burns : samples
        let sum = source.reduce(0.0) { $0 + $1.portion(start,end) }
        guard let total, total.isFinite, total >= 0 else {
            if sum > 0 { burns = source }
            return
        }
        if sum > 0 {
            burns = source.map { Burn(start:$0.start,end:$0.end,kcal:$0.kcal * total / sum) }
        } else if end > start {
            burns = [Burn(start:start,end:end,kcal:total)]
        }
    }
}

struct MonthTotal {
    var count = 0
    var seconds = 0.0
    init(_ games: [Game], date: Date, calendar: Calendar = .current) {
        guard let month = calendar.dateInterval(of:.month,for:date) else { return }
        for g in games {
            let duration = min(month.end,g.end).timeIntervalSince(max(month.start,g.start))
            if duration > 0 { count += 1; seconds += duration }
        }
    }
}

// All series share elapsed seconds from the actual start, including across midnight.
struct SessionRhythm: Encodable {
    let duration: Double
    let heart: [[Double]]
    let swings: [[Double]]?
    let smashes: [[Double]]?
    let energy: [[Double]]

    init(_ report:Report) {
        let start = report.start
        let total = report.total
        duration = report.end.timeIntervalSince(start)
        heart = total.beats.map { [$0.time.timeIntervalSince(start),$0.bpm] }.sorted { $0[0] < $1[0] }
        let ordered = total.shots.sorted { $0.time < $1.time }
        swings = report.strokes == nil ? nil : ordered.map { [$0.time.timeIntervalSince(start),$0.speed] }
        smashes = report.strokes == nil ? nil : ordered.filter(\.smash).map { [$0.time.timeIntervalSince(start),$0.speed] }
        energy = Self.cumulative(report)
    }

    // Each burn contributes a constant rate only while its sample is active.
    // Sweep boundary changes once, so overlapping samples and rest gaps are preserved.
    private static func cumulative(_ report:Report) -> [[Double]] {
        var changes = [Date:(rate:Double,jump:Double)]()
        for burn in report.burns {
            if burn.start >= burn.end {
                if report.start <= burn.start && burn.start < report.end {
                    changes[burn.start,default:(0,0)].jump += burn.kcal
                }
                continue
            }
            let a = max(report.start,burn.start), b = min(report.end,burn.end)
            guard a < b else { continue }
            let rate = burn.kcal / burn.end.timeIntervalSince(burn.start)
            changes[a,default:(0,0)].rate += rate
            changes[b,default:(0,0)].rate -= rate
        }
        guard !changes.isEmpty else { return [] }
        changes[report.end,default:(0,0)].rate += 0
        var previous = report.start, rate = 0.0, sum = 0.0
        var points = [[0.0,0.0]]
        for time in changes.keys.sorted() {
            let delta = changes[time]!
            sum += rate * time.timeIntervalSince(previous)
            let t = time.timeIntervalSince(report.start)
            if time > previous { points.append([t,sum]) }
            if delta.jump != 0 { sum += delta.jump; points.append([t,sum]) }
            rate += delta.rate
            previous = time
        }
        return points
    }
}

#if !os(watchOS)
// A positive delay moves a watch event later in the video, never in the source recording.
struct ClipTimeline {
    let origin:Date
    let length:Double
    let shots:[Stroke]
    let beats:[Beat]
    let hasMotion:Bool
    let matched:Bool
    let delay:Double

    init(start:Date,length:Double,delay:Double,reports:[Report]) {
        let a = start.addingTimeInterval(-delay)
        let b = a.addingTimeInterval(length)
        self.origin = a
        self.length = length
        self.delay = delay
        let overlapping = reports.filter { $0.start < b && $0.end > a }
        matched = !overlapping.isEmpty
        hasMotion = overlapping.contains { $0.strokes != nil }
        let slices = overlapping.map { $0.slice(max(a,$0.start),min(b,$0.end)) }
        shots = slices.flatMap(\.shots).sorted { $0.time < $1.time }
        beats = slices.flatMap(\.beats).sorted { $0.time < $1.time }
    }
    func seconds(_ time:Date) -> Double { time.timeIntervalSince(origin) }
    func nearby(_ seconds:Double) -> Double? {
        let time = origin.addingTimeInterval(seconds)
        let nearest = beats.min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }
        guard let nearest,abs(nearest.time.timeIntervalSince(time)) <= 10 else { return nil }
        return nearest.bpm
    }
    func csv(marks:[Double],comparison:ImpactMatch? = nil) -> Data {
        let locale = Locale(identifier:"en_US_POSIX")
        func decimal(_ n:Double) -> String { String(format:"%.3f",locale:locale,n) }
        var rows = [(Double,String)]()
        for beat in beats { rows.append((seconds(beat.time),"心率,\(decimal(beat.bpm)),,")) }
        for shot in shots {
            rows.append((seconds(shot.time),"手表挥拍,,\(shot.name),\(decimal(shot.speed))"))
        }
        if let comparison {
            for (i,j) in comparison.paired {
                let shot = shots[i]
                rows.append((comparison.sounds[j],"估算本人击球,,\(shot.name),\(decimal(shot.speed))"))
            }
            for time in comparison.unpairedSounds { rows.append((time,"未匹配声响,,,")) }
        }
        for mark in marks { rows.append((mark,"手动击球,,,")) }
        var text = "\u{FEFF}视频秒,手表延后秒,来源,心率BPM,估算动作,估算拍速km/h\r\n"
        for (time,info) in rows.sorted(by:{ $0.0 < $1.0 }) {
            text += "\(decimal(time)),\(decimal(delay)),\(info)\r\n"
        }
        return Data(text.utf8)
    }
}
#endif

#if !os(watchOS)
// 5 ms windows of 16 kHz mono PCM. Require a sharp, broadband attack
// followed by a decay; suppress echoes before matching wrist events.
struct ImpactDetector {
    private var noise = 0.00001, highNoise = 0.00001
    private var onset:Double?
    private var loudest = 0.0
    private var previous = 0.0
    private var energy = 0.0, high = 0.0
    private var count = 0
    private var last = -1.0
    private(set) var times:[Double] = []

    mutating func consume(_ samples:UnsafeBufferPointer<Int16>,at start:Double) {
        for i in samples.indices {
            let sample = Double(samples[i])/32768
            let diff = sample-previous
            previous = sample
            energy += sample*sample
            high += diff*diff
            count += 1
            guard count == 80 else { continue }
            let t = start + Double(i)/16000
            let power = energy/80, treble = high/80
            count = 0; energy = 0; high = 0
            if let attack = onset {
                if t-attack < 0.025 { loudest = max(loudest,treble) }
                if t-attack >= 0.055 {
                    if treble < loudest*0.24 {
                        times.append(attack)
                        last = attack
                    }
                    onset = nil
                }
            } else if t-last > 0.16, power > max(0.00008,noise*6),
                      treble > max(0.00004,highNoise*12), treble > power*0.16 {
                onset = t
                loudest = treble
            }
            noise = 0.96*noise + 0.04*min(power,noise*12+0.00001)
            highNoise = 0.96*highNoise + 0.04*min(treble,highNoise*12+0.00001)
        }
    }
}

struct ImpactMatch {
    let sounds:[Double]
    let paired:[Int:Int] // watch index -> audio index
    var unpairedSounds:[Double] {
        let used = Set(paired.values)
        return sounds.indices.compactMap { used.contains($0) ? nil : sounds[$0] }
    }
    // Estimate a single stable clock offset only when several independent
    // strokes agree and the next competing peak is significantly weaker.
    static func offset(wrist:[Double],sounds:[Double]) -> Double? {
        guard wrist.count >= 5, sounds.count >= 5 else { return nil }
        var bins = Array(repeating:0,count:151)
        var lo = 0
        for t in wrist {
            while lo < sounds.count && sounds[lo] < t-1.5 { lo += 1 }
            for s in sounds[lo...] {
                if s > t+1.5 { break }
                let slot = Int(((s-t)*50).rounded())+75
                for j in max(0,slot-3)...min(150,slot+3) { bins[j] += 4-abs(j-slot) }
            }
        }
        guard let peak = bins.indices.max(by:{ bins[$0] < bins[$1] }) else { return nil }
        let rival = bins.indices.filter { abs($0-peak)>8 }.map { bins[$0] }.max() ?? 0
        guard bins[peak] >= max(14,wrist.count), Double(bins[peak]) > Double(rival)*1.5 else { return nil }
        return Double(peak-75)/50
    }
    init(wrist:[Double],sounds:[Double]) {
        self.sounds = sounds
        var pairs = [Int:Int](), used = Set<Int>()
        var edges = [(i:Int,j:Int,distance:Double)]()
        var j = 0
        for (i,t) in wrist.enumerated() {
            while j < sounds.count && sounds[j] < t-0.12 { j += 1 }
            for k in j..<sounds.count {
                if sounds[k] > t+0.12 { break }
                edges.append((i,k,abs(t-sounds[k])))
            }
        }
        for edge in edges.sorted(by:{ $0.distance < $1.distance }) where pairs[edge.i] == nil {
            if used.insert(edge.j).inserted { pairs[edge.i] = edge.j }
        }
        paired = pairs
    }
}
#endif
