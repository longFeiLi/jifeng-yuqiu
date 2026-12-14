import Foundation
let start = Date(timeIntervalSince1970:1700000000)
for seconds: Double in [1,3600,10800,11340] {
    let end = start.addingTimeInterval(seconds)
    let game = Game(id:UUID(),start:start,end:end,duration:seconds,energy:seconds/11.25)
    let report = Demo.report(start,end,[game])
    let r = Recording(game:game,report:report)
    let data = try JSONEncoder().encode(r)
    let read = try JSONDecoder().decode(Recording.self,from:data)
    assert(read.game.id == game.id)
    let hours = read.report.hours
    assert(hours.count == Int(ceil(seconds/3600)))
    assert(hours.flatMap{$0.beats}.count == report.total.beats.count)
    assert(abs(hours.reduce(0){ $0 + ($1.kcal ?? 0) } - game.energy!) < 0.0001)
    if seconds == 11340 { assert(hours.last!.end.timeIntervalSince(hours.last!.start) == 540) }
}
let t = start.addingTimeInterval(3600)
let r = Report(start:start,end:t.addingTimeInterval(60),beats:[Beat(time:t,bpm:153)],burns:[Burn(start:t.addingTimeInterval(-30),end:t.addingTimeInterval(30),kcal:8)])
assert(r.hours[0].mean == nil && r.hours[1].mean == 153 && r.hours[0].kcal == 4 && r.hours[1].kcal == 4)
print("PASS: segments, boundaries, no pulse, energy, Codable")

var detector = StrokeDetector()
func frame(_ offset: Double, _ g: Double, _ speed: Double, _ roll: Double) -> Stroke? {
    detector.ingest(.init(time:start.addingTimeInterval(offset),g:g,angular:speed,roll:roll,down:1))
}
assert(frame(0,0.1,2,0)==nil)
assert(frame(1,2,12,1)==nil)
assert(frame(1.02,4,20,2)==nil)
let smash = frame(1.2,0,0,0)!
assert(smash.forehand && smash.smash && abs(smash.speed-43.2)<0.01)
assert(frame(1.25,4,22,1)==nil && detector.flush()==nil)
assert(frame(2,2,10,-1)==nil && frame(2.03,2,11,-2)==nil)
let back = detector.flush()!
assert(!back.forehand && !back.smash)
let three = start.addingTimeInterval(10800)
let match = Game(id:UUID(),start:start,end:three,duration:10800,energy:960)
var demo = Demo.report(start,three,[match])
demo.healthID = UUID()
let full = demo.total
assert(full.shots.count == demo.hours.reduce(0){ $0+$1.shots.count })
assert(full.smashes == demo.windows(full,seconds:300).reduce(0){ $0+$1.smashes })
assert(demo.windows(full,seconds:60).count == 180)
assert(r.closest(to:t.addingTimeInterval(-10))?.bpm == 153)
assert(r.closest(to:t.addingTimeInterval(11)) == nil)
let data = try JSONEncoder().encode(Recording(game:match,report:demo))
let restored = try JSONDecoder().decode(Recording.self,from:data)
assert(restored.report.healthID == demo.healthID && restored.report.total.shots.count == full.shots.count)
print("PASS: swing detection, 3-hour alignment, nearest pulse, local recording")
for offset in [4.0,4.02] {
    _ = detector.ingest(.init(time:start.addingTimeInterval(offset),g:3,angular:14,roll:2,down:-1.5))
}
let high = detector.flush()!
assert(high.clear == true && !high.smash && high.overhead)
