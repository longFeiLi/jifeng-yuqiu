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
    private var samples = 0
    mutating func ingest(_ f: Frame) -> Stroke? {
        if let first, f.time.timeIntervalSince(first) >= 0.16 { return flush() }
        guard f.time.timeIntervalSince(previous) >= 0.36, f.g >= 1.35, f.angular >= 5 else { return nil }
        if first == nil { first = f.time }
        samples += 1
        if f.angular > (peak?.angular ?? 0) { peak = f }
        return nil
    }
    mutating func flush() -> Stroke? {
        defer { peak = nil; first = nil; samples = 0 }
        guard samples >= 2, let p = peak, p.angular >= 7 else { return nil }
        previous = p.time
        let clear = p.angular >= 12 && p.g >= 2.5 && p.down < -0.9
        let high = clear || p.down > -0.25
        return Stroke(time:p.time,forehand:p.roll >= 0,overhead:high,
                      smash:high && p.angular >= 16 && p.g >= 3 && p.down > 0.7,
                      speed:p.angular * 0.60 * 3.6,clear:clear)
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
